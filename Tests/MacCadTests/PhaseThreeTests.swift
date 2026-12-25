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

final class PhaseThreePartATests: XCTestCase {
    @MainActor func testParameterRenamePreservesLinkedGeometryAndShowsDownstreamUses() async throws {
        let history = makeHistory()
        let stock = try DocumentParameter(name: "stock_width", kind: .length, formula: .init("20 mm", unit: .mm))
        let wall = try DocumentParameter(name: "wall", kind: .length, formula: .init("stock_width / 4", unit: .mm))
        try await setParameters([stock, wall], in: history)
        let draft = try SketchDraft.rectangle(.zero, Point2(20, 10), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let profile = try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(.scalar(width.id)), formula: .init("stock_width", unit: .mm))])
        try await append(profile, to: history)
        let extrude = try await add(Feature.extrude(profile.id, distance: 6, expressions: [.init(field: .amount, formula: .init("wall + 1 mm", unit: .mm))]), to: history)
        let stockBody = try firstBody(in: history)
        let move = try await add(.transform(.init(translation: SIMD3(3, 0, 0))), inputs: [.target(stockBody.version)], to: history)
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory, assertNoError: false)
        let body = try firstBody(in: document.part), original = document.part.package.manifest
        let usage = try XCTUnwrap(original.parameterUsage()["stock_width"])
        XCTAssertEqual(usage.parameters, ["wall"])
        XCTAssertEqual(usage.features.map(\.id), [profile.id, extrude.id, move.id])
        XCTAssertEqual(usage.features.map(\.isLinked), [true, true, false])
        var renamed = original
        try renamed.renameParameter("stock_width", to: "part_width")
        XCTAssertNil(try renamed.parameterUsage()["stock_width"])
        XCTAssertEqual(try renamed.parameterUsage()["part_width"], usage)
        var failure: String?
        document.applyParameterChanges(renamed, onReady: {}, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertNil(failure)
        let actual = document.part.package.manifest
        XCTAssertEqual(actual.revision, original.revision + 1)
        XCTAssertEqual(try actual.parameterValues()["part_width"]?.value, 20)
        XCTAssertEqual(actual.features[0].expressions.first?.formula.text, "part_width")
        XCTAssertEqual(actual.features[1].expressions.first?.formula.text, "wall + 1 mm")
        XCTAssertEqual(actual.parameters?.last?.formula.text, "part_width / 4")
        let unchangedBody = try firstBody(in: document.part)
        XCTAssertEqual(unchangedBody.id, body.id); XCTAssertEqual(unchangedBody.scene.mesh.id, body.scene.mesh.id)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.parameters, original.parameters)
        XCTAssertEqual(document.part.package.manifest.features[0].expressions, original.features[0].expressions)
        document.redo()
        let file = directory.appendingPathComponent("Renamed Parameters.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(try reopened.part.package.manifest.parameterUsage()["part_width"], usage)
        XCTAssertEqual(reopened.part.bodies.first?.id, body.id)
        XCTAssertEqual(try firstBody(in: reopened.part).scene.properties.volume, 1200, accuracy: 1e-6)
    }

    @MainActor func testSketchExtendPicksOnlyEditableLineAndArcEndpoints() async throws {
        let line = SketchEntity(.line(.zero, Point2(4, 0)))
        let spline = SketchEntity(.spline(start: Point2(4, 0.05), control1: Point2(5, 1),
                                         control2: Point2(6, 1), end: Point2(7, 2)))
        let projected = SketchEntity(.line(Point2(4, -2), Point2(4, -0.05)))
        let boundary = SketchEntity(.line(Point2(10, -4), Point2(10, 4)), construction: true)
        let source = SketchRef(line.id, .end), projectedEnd = SketchRef(projected.id, .end)
        let draft = SketchDraft(entities: [line, spline, projected, boundary])
        let session = SketchSession(frame: SketchFrame(.xy), support: .datum(.xy),
                                    projectedEdges: [.projectedEdge(BodyVersion(CADID(), CADID()), "projected", projected.id)],
                                    draft: draft)
        let plane = Paper(size: CGSize(width: 900, height: 900), center: .zero, zoom: 1)
        let cursor = plane.screen(Point2(4, 0)), handles = draft.entities.flatMap(\.pointHandles)
        XCTAssertEqual(session.extensionSources, [line.id, boundary.id])
        XCTAssertEqual(try plane.extensionEndpoint(at: cursor, handles: handles, sources: session.extensionSources,
                                                  selected: nil), source)
        let picked = try plane.extensionEndpoint(at: cursor, handles: handles, sources: session.extensionSources,
                                                selected: projectedEnd)
        XCTAssertEqual(picked, source)

        let document = try makeDocument()
        document.showSketch(session)
        document.sketchTools.choose(.extend)
        try document.stageSketchExtension(at: picked)
        let preview = try XCTUnwrap(document.sketchTools.pendingExtend)
        XCTAssertEqual(preview.added, .line(Point2(4, 0), Point2(10, 0)))
        XCTAssertEqual(preview.boundaryCurve, SketchRef(boundary.id, .entity))
        document.extendSketch(preview, releasingConstraints: false)
        try await waitUntil { !document.isSolvingSketchDraft }
        XCTAssertNil(document.error)
        XCTAssertEqual(document.sketch?.draft.entities.first?.curve, .line(.zero, Point2(10, 0)))
        XCTAssertEqual(document.sketch?.draft.entities.dropFirst().map(\.curve), draft.entities.dropFirst().map(\.curve))
        XCTAssertTrue(document.sketch?.draft.constraints.contains(where: {
            $0.kind == .pointOnCurve && $0.refs == [source, SketchRef(boundary.id, .entity)]
        }) == true)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)

        let arc = SketchEntity(.arc(center: Point2(3.2, 0), radius: 1, startAngle: 0, sweep: .pi / 2))
        let arcStart = SketchRef(arc.id, .start), tiedCursor = plane.screen(Point2(4.1, 0))
        let tiedHandles = line.pointHandles + arc.pointHandles
        XCTAssertThrowsError(try plane.extensionEndpoint(at: tiedCursor, handles: tiedHandles,
                                                        sources: [line.id, arc.id], selected: nil))
        XCTAssertEqual(try plane.extensionEndpoint(at: tiedCursor, handles: tiedHandles,
                                                  sources: [line.id, arc.id], selected: arcStart), arcStart)
    }

    @MainActor func testSketchExtendPreviewCancelsAndAppliesAsOneUndoStep() async throws {
        let document = try makeDocument(), line = SketchEntity(.line(.zero, Point2(12, 0)))
        let boundary = SketchEntity(.line(Point2(20, 0), Point2(20, 8)))
        let length = SketchConstraint(.length, [SketchRef(line.id, .entity)], .scalar(12))
        let fixed = SketchConstraint(.fixPoint, [SketchRef(line.id, .start)], .point(.zero))
        let draft = SketchDraft(entities: [line, boundary], constraints: [fixed, length])
        let field = SketchDimensionField.scalar(length.id), formula = try ParameterFormula("12 mm", unit: .mm)
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft, dimensionFormulas: [field: formula]))
        XCTAssertEqual(CommandSearch.Command.matching("extend", in: document).first, .sketchTool(.extend))
        document.sketchTools.choose(.extend)
        let endpoint = SketchRef(line.id, .end)
        try document.stageSketchExtension(at: endpoint)
        XCTAssertEqual(document.sketchTools.pendingExtend?.releasedConstraints, [length])
        XCTAssertEqual(document.sketch?.draft, draft); XCTAssertFalse(document.canUndo)
        document.cancelCommand()
        XCTAssertNil(document.sketchTools.pendingExtend); XCTAssertEqual(document.sketchTools.tool, .extend)
        XCTAssertEqual(document.sketch?.draft, draft)

        try document.stageSketchExtension(at: endpoint)
        let previousReview = try XCTUnwrap(document.sketchTools.pendingExtend)
        let otherCurve = SketchEntity(.circle(center: Point2(80, 80), radius: 5), construction: true)
        document.editSketch { $0.entities.append(otherCurve) }
        try await waitUntil { !document.isSolvingSketchDraft }
        let changed = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(try changed.previewExtend(line.id, endpoint: .end), previousReview)
        XCTAssertNil(document.sketchTools.pendingExtend)
        document.confirmSketchExtension(previousReview)
        XCTAssertFalse(document.isSolvingSketchDraft); XCTAssertEqual(document.sketch?.draft, changed)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)

        try document.stageSketchExtension(at: endpoint)
        document.confirmSketchExtension(try XCTUnwrap(document.sketchTools.pendingExtend))
        await document.waitUntilSketchSolved()
        XCTAssertNil(document.error); XCTAssertNil(document.sketchTools.pendingExtend)
        let solved = try XCTUnwrap(document.sketch?.draft.entities.first { $0.id == line.id })
        let newEnd = try XCTUnwrap(solved.curve.point(.end))
        assertDistance(newEnd, Point2(20, 0), accuracy: 1e-8)
        XCTAssertNil(document.sketch?.dimensionFormulas[field])
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == fixed.id }, fixed)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[field], formula); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft.entities.first { $0.id == line.id }, solved)
    }

    @MainActor func testSketchTrimRetiresAStagedReviewWhenItsCutterMovesAndReplaysTheFreshJoint() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let source = SketchEntity(.line(.zero, Point2(16, 0)))
        let cutter = SketchEntity(.line(Point2(10, -5), Point2(10, 5)), construction: true)
        let sourceWhole = SketchRef(source.id, .entity), sourceEnd = SketchRef(source.id, .end)
        let cutterWhole = SketchRef(cutter.id, .entity), cutterStart = SketchRef(cutter.id, .start)
        let length = SketchConstraint(.length, [sourceWhole], .scalar(16))
        let anchor = SketchConstraint(.fixPoint, [cutterWhole], .point(Point2(10, 0)))
        let horizontal = SketchConstraint(.horizontal, [sourceWhole])
        let fixed = SketchConstraint(.fixPoint, [.init(source.id, .start)], .point(.zero))
        let draft = SketchDraft(entities: [source, cutter], constraints: [
            fixed, horizontal, length, anchor, .init(.vertical, [cutterWhole]), .init(.length, [cutterWhole], .scalar(10))
        ])
        let lengthField = SketchDimensionField.scalar(length.id), cutterField = SketchDimensionField.coordinate(anchor.id, 0)
        let lengthFormula = try ParameterFormula("untrimmed_length", unit: .mm)
        let cutterFormula = try ParameterFormula("trim_cutter_x", unit: .mm)
        func parameters(cutterX: Int) throws -> [DocumentParameter] {
            try [.init(name: "untrimmed_length", kind: .length, formula: .init("16 mm", unit: .mm)),
                 .init(name: "trim_cutter_x", kind: .length, formula: .init("\(cutterX) mm", unit: .mm))]
        }
        try await setParameters(parameters(cutterX: 10), in: history)
        let layout = Feature.sketch(draft, name: "Trim Cutter Review", expressions: [
            .init(field: .sketchDimension(lengthField), formula: lengthFormula),
            .init(field: .sketchDimension(cutterField), formula: cutterFormula)
        ])
        try await append(layout, to: history)
        let trimFixture = history.current.package
        let document = try await openDocument(copyOf: trimFixture, geometry: service)
        defer { document.cancelOperations() }
        document.editFeature(layout.id)
        document.sketchTools.choose(.trim)
        let original = try XCTUnwrap(document.sketch?.draft)

        func stageTrim(removingFrom x: Double) throws -> SketchTrim {
            let current = try XCTUnwrap(document.sketch?.draft)
            let trim = try current.previewTrim(source.id, near: Point2(15, 0))
            XCTAssertEqual(trim.releasedConstraints, [length])
            assertXY(try XCTUnwrap(trim.removed.point(.start)), x, 0, accuracy: SketchSolver.linearTolerance)
            assertXY(try XCTUnwrap(trim.removed.point(.end)), 16, 0, accuracy: SketchSolver.linearTolerance)
            document.stageSketchTrim(trim, from: current)
            return trim
        }
        let first = try stageTrim(removingFrom: 10)
        document.editSketch { $0.constraints.append(.init(.horizontal, [sourceWhole])) }
        try await waitUntil { !document.isSolvingSketchDraft }
        XCTAssertNotNil(document.rejectedSketchEdit); XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.sketchTools.pendingTrim, first); XCTAssertFalse(document.canUndo)

        document.scrubSketchCoordinate(anchor.id, axis: 0, to: 12)
        try await waitUntil { !document.isSolvingSketchDraft }
        let moved = try XCTUnwrap(document.sketch)
        XCTAssertNil(document.sketchTools.pendingTrim)
        assertXY(try XCTUnwrap(moved.draft.point(cutterStart)), 12, -5, accuracy: SketchSolver.linearTolerance)
        assertXY(try XCTUnwrap(moved.draft.point(sourceEnd)), 16, 0, accuracy: SketchSolver.linearTolerance)
        XCTAssertEqual(moved.draft.constraints.first { $0.id == length.id }, length)
        XCTAssertEqual(moved.dimensionFormulas[lengthField], try lengthFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        let movedFormula = try XCTUnwrap(moved.dimensionFormulas[cutterField])
        XCTAssertNotEqual(movedFormula, cutterFormula)
        document.stageSketchTrim(first, from: original)
        document.confirmSketchTrim(first)
        XCTAssertNil(document.sketchTools.pendingTrim); XCTAssertFalse(document.isSolvingSketchDraft)
        XCTAssertEqual(document.sketch?.draft, moved.draft)

        _ = try stageTrim(removingFrom: 12)
        document.undo()
        XCTAssertNil(document.sketchTools.pendingTrim); XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.sketch?.dimensionFormulas[cutterField], try cutterFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        document.redo()
        XCTAssertEqual(document.sketch?.draft, moved.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[cutterField], movedFormula)
        let canceled = try stageTrim(removingFrom: 12)
        document.cancelCommand()
        XCTAssertNil(document.sketchTools.pendingTrim); XCTAssertEqual(document.sketch?.draft, moved.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, moved.dimensionFormulas)
        let fresh = try stageTrim(removingFrom: 12)
        XCTAssertEqual(fresh, canceled)
        document.confirmSketchTrim(fresh)
        try await waitUntil { !document.isSolvingSketchDraft }
        let trimmed = try XCTUnwrap(document.sketch)
        XCTAssertNil(trimmed.dimensionFormulas[lengthField])
        XCTAssertEqual(trimmed.dimensionFormulas[cutterField], movedFormula)
        let attachment = try XCTUnwrap(trimmed.draft.constraints.first { $0.kind == .pointOnCurve })
        XCTAssertEqual(attachment.refs, [sourceEnd, cutterWhole])
        assertXY(try XCTUnwrap(trimmed.draft.point(sourceEnd)), 12, 0, accuracy: SketchSolver.linearTolerance)

        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "The trimmed sketch did not finish.")
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Trim Cutter Review.maccad")
        defer { reopened.cancelOperations() }
        let restored = try XCTUnwrap(reopened.part.sketches[layout.id]?.solution.sketch)
        XCTAssertTrue(restored.constraints.contains(attachment))
        assertXY(try XCTUnwrap(restored.point(sourceEnd)), 12, 0, accuracy: SketchSolver.linearTolerance)

        var manifest = reopened.part.package.manifest
        manifest.setParameters(try parameters(cutterX: 12))
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(manifest)
        XCTAssertTrue(reopened.canApplyParameterPreview(manifest), reopened.error ?? "")
        reopened.applyParameterPreview(manifest)
        let replayed = try XCTUnwrap(reopened.part.sketches[layout.id]?.solution.sketch)
        XCTAssertTrue(replayed.constraints.contains(attachment))
        assertXY(try XCTUnwrap(replayed.point(cutterStart)), 14, -5, accuracy: SketchSolver.linearTolerance)
        assertXY(try XCTUnwrap(replayed.point(sourceEnd)), 14, 0, accuracy: SketchSolver.linearTolerance)
    }

    @MainActor func testFeatureMoveReviewCanReturnCancelAndApplyOneHistoryEdit() async throws {
        let history = makeHistory()
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)], name: "Stock Profile")
        let extrusion = Feature.extrude(profile.id, distance: 8, name: "Stock Extrusion")
        try await append([profile, extrusion], to: history)
        let stock = try firstBody(in: history)
        let earlier = Feature(.transform(.init(translation: SIMD3(3, 0, 0))), inputs: [.target(stock.version)], name: "First Move")
        let later = Feature(.transform(.init(translation: SIMD3(0, 4, 0))), inputs: [.target(stock.version)], name: "Second Move")
        try await append(earlier, to: history)
        var package = history.current.package
        package.manifest.features.append(later)
        let document = try await openDocument(copyOf: package, assertNoError: false)
        document.selectFeature(later.id)
        let baseline = document.part.package.manifest
        XCTAssertTrue(document.canMoveSelectedFeature)
        XCTAssertEqual(CommandSearch.Command.matching("move feature in history", in: document).first, .featureMove)
        document.beginFeatureMove()
        XCTAssertFalse(document.canUndo); XCTAssertFalse(document.canPickInViewport)
        document.setFeatureMoveDestination(1)
        XCTAssertNil(document.featureMove?.destination, "The move cannot precede its target extrusion.")
        document.setFeatureMoveDestination(2)
        document.previewFeatureMove()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canReturnToEditorFromReview); XCTAssertEqual(document.part.package.manifest, baseline)
        let affected = try XCTUnwrap(document.confirmation?.downstreamProblems)
        XCTAssertEqual(affected.map(\.id), [later.id, earlier.id])
        XCTAssertEqual(affected.map(\.isFailure), [false, true])
        XCTAssertEqual(document.displayPart.blockingReference(for: earlier.id)?.featureID, later.id)
        XCTAssertEqual(document.visibleGeometry.first?.version, BodyVersion(stock.id, later.id))
        document.setReviewView(.current)
        XCTAssertEqual(document.visibleGeometry.first?.version, BodyVersion(stock.id, earlier.id))
        document.returnToEditorFromReview()
        XCTAssertEqual(document.featureMove?.destination, 2); XCTAssertNil(document.confirmation)
        XCTAssertNil(document.preview)
        document.previewFeatureMove()
        await document.waitUntilIdle()
        XCTAssertNotNil(document.confirmation)
        document.cancelEditing()
        XCTAssertNil(document.featureMove); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
        document.beginFeatureMove()
        document.setFeatureMoveDestination(2)
        document.previewFeatureMove()
        await document.waitUntilIdle()
        document.keepChange()
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [profile.id, extrusion.id, later.id, earlier.id])
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, later.id))
        XCTAssertEqual(document.selectedFeature, later.id)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), baseline.features.map(\.id))
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, earlier.id))
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, later.id))
    }

    @MainActor func testFeatureInsertionAuthorsHoleOnHistoricalBodyAndReviewsFullReplay() async throws {
        let history = makeHistory()
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(40, 25)))),
                              inputs: [.datum(.xy)], name: "Stock Profile")
        let extrusion = Feature.extrude(profile.id, distance: 12, name: "Stock")
        try await append([profile, extrusion], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 12, geometry: geometry)
        let move = try await add(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(stock.version)], name: "Move Stock", to: history)
        let padProfile = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                              draft: try SketchDraft.rectangle(Point2(200, 0), Point2(220, 10)))),
                                 inputs: [.datum(.xy)], name: "Remote Profile")
        let pad = Feature.extrude(padProfile.id, distance: 3, name: "Remote Pad")
        try await append([padProfile, pad], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let baseline = document.part.package.manifest, movedVersion = BodyVersion(stock.id, move.id)
        document.selectFeature(move.id)
        XCTAssertEqual(CommandSearch.Command.matching("insert before", in: document).first, .featureInsert)
        document.beginFeatureInsertion()
        XCTAssertEqual(document.visibleGeometry.first?.version, stock.version)
        XCTAssertEqual(document.camera.center.x, 20, accuracy: 1e-6); XCTAssertTrue(document.canStartFeature)
        XCTAssertFalse(document.canUndo)
        document.cancelEditing()
        XCTAssertEqual(document.selectedFeature, move.id)
        XCTAssertEqual(document.visibleGeometry.first?.version, movedVersion)
        document.beginFeatureInsertion()
        document.selectFace(stock, key: top)
        XCTAssertTrue(document.canBegin(.hole))
        await document.beginCommandAndWait(.hole)
        let hole = try XCTUnwrap(document.command?.id)
        await document.previewCommand { $0.hole?.diameter = "4 mm"; $0.hole?.depthKind = .throughAll }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.preview?.insertionContinuation, move.id)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.confirmation?.downstreamProblems.count, 0)
        XCTAssertEqual(document.visibleGeometry.first?.version, movedVersion)
        let proposed = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(proposed.scene.properties.minimum.x, 20, accuracy: 1e-6)
        XCTAssertEqual(proposed.scene.properties.volume, 12000 - 48 * .pi, accuracy: 1e-6)
        XCTAssertEqual(document.camera.center.x, 120, accuracy: 1e-6); XCTAssertTrue(document.canFitContinuation())
        document.fitContinuation()
        XCTAssertEqual(document.camera.center.x, 40, accuracy: 1e-6)
        document.setReviewView(.current)
        XCTAssertEqual(document.camera.center.x, 40, accuracy: 1e-6)
        let current = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(current.scene.properties.volume, 12000, accuracy: 1e-6)
        document.keepChange()
        XCTAssertNil(document.featureInsertion); XCTAssertEqual(document.selectedFeature, hole)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [profile.id, extrusion.id, hole, move.id, padProfile.id, pad.id])
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == move.id }?.inputs,
                       [.target(BodyVersion(stock.id, hole))])
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], movedVersion)
    }

    @MainActor func testSketchFilletPreviewKeepsTheDraftAndAppliesOneUndoableCorner() async throws {
        var draft = SketchDraft()
        let lines = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true), history = makeHistory()
        let feature = try await add(Feature.sketch(draft), to: history)
        var package = history.current.package
        package.manifest.setParameters([.init(name: "corner_radius", kind: .length, formula: try ParameterFormula("5 mm", unit: .mm))])
        let document = try await openDocument(copyOf: package, assertNoError: false)
        document.editFeature(feature.id)
        let before = try XCTUnwrap(document.sketch?.draft)
        document.beginSketchFillet()
        document.pickSketchFilletLine(lines[0])
        document.pickSketchFilletLine(lines[1])
        document.previewSketchFillet()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        XCTAssertEqual(document.sketchFillet?.review?.releasedConstraints.map(\.kind), [.length, .length])
        XCTAssertEqual(document.sketchGeometryPreview?.session.degreesOfFreedom, 2)
        XCTAssertEqual(document.sketch?.degreesOfFreedom, 0)
        document.cancelCommand()
        document.beginSketchFillet()
        document.pickSketchFilletLine(lines[2])
        document.pickSketchFilletLine(lines[3])
        document.setSketchFilletRadius("corner_radius")
        document.previewSketchFillet()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)
        let preview = try XCTUnwrap(document.sketchFillet?.review)
        XCTAssertTrue(preview.releasedConstraints.isEmpty); XCTAssertEqual(preview.removed.count, 2)
        XCTAssertEqual(preview.preview.session.degreesOfFreedom, 0)
        document.setSketchFilletRadius("45 mm")
        XCTAssertFalse(document.canApplySketchFillet)
        document.previewSketchFillet()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchFillet)
        XCTAssertTrue(document.error?.contains("smaller radius") == true, document.error ?? "")
        document.cancelCommand()
        XCTAssertNil(document.sketchFillet); XCTAssertEqual(document.sketch?.draft, before)
        document.beginSketchFillet()
        document.pickSketchFilletLine(lines[2])
        document.pickSketchFilletLine(lines[3])
        document.setSketchFilletRadius("corner_radius")
        document.previewSketchFillet()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        let newID = try XCTUnwrap(document.sketchFillet?.review?.preview.created.first)
        document.applySketchFillet()
        XCTAssertNil(document.sketchFillet)
        XCTAssertEqual(document.sketch?.draft.entities.map(\.id), lines + [newID])
        XCTAssertEqual(document.sketch?.dimensionFormulas.values.map(\.text), ["corner_radius"])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, newID)
        XCTAssertEqual(document.sketch?.degreesOfFreedom, 0)
    }

    @MainActor func testSketchMirrorPreviewChecksExistingSolidAndUndoKeepsCopiedIdentity() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(30, 20))
        let axis = SketchEntity(.line(Point2(15, 0), Point2(15, 20)), construction: true)
        let invalidAxis = SketchEntity(.line(Point2(4.5, 0), Point2(4.5, 20)), construction: true)
        draft.entities += [axis, invalidAxis]
        let hole = try draft.positionedCircle(center: Point2(8, 10), radius: 3)
        let sketch = Feature.sketch(draft), extrude = Feature.extrude(sketch.id, distance: 8)
        try await append([sketch, extrude], to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.editFeature(sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(.init(hole, .entity), additive: false)
        XCTAssertEqual(CommandSearch.Command.matching("mirror sketch", in: document).first, .sketchMirror)
        document.beginSketchMirror()
        document.chooseSketchMirrorAxis(invalidAxis.id)
        XCTAssertTrue(document.sketchPreviewIsQueued)
        _ = try await waitForObservation("automatic Mirror checks the existing extrusion", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertFalse(document.canApplySketchMirror)
        XCTAssertTrue(document.error?.contains("Extrude") == true, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)
        document.chooseSketchMirrorAxis(axis.id)
        let ready = try await waitForObservation("automatic Mirror recovers on the valid axis", timeout: .seconds(5)) {
            document.canApplySketchMirror ? document.sketchMirror?.preview : nil
        }
        XCTAssertEqual(ready.rebuiltBodyCount, 1); XCTAssertFalse(document.sketchPreviewIsQueued)
        XCTAssertTrue(document.canApplySketchMirror, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)
        document.cancelCommand()
        XCTAssertNil(document.sketchMirror); XCTAssertFalse(document.canUndo)
        document.beginSketchMirror()
        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await document.waitUntilIdle()
        let preview = try XCTUnwrap(document.sketchMirror?.preview), copy = try XCTUnwrap(preview.created.first)
        document.applySketchMirror()
        XCTAssertNil(document.sketchMirror); XCTAssertEqual(document.sketchTools.selection, [.init(copy, .entity)])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertTrue(document.sketch?.draft.entities.contains { $0.id == copy } == true)
        await document.finishSketchAndWait()
        let updated = try document.firstBody()
        XCTAssertEqual(updated.version, original.version)
        XCTAssertEqual(updated.scene.properties.volume, (600 - 18 * .pi) * 8, accuracy: 1e-7)
    }

    @MainActor func testModelFieldAndSketchScrubResolveSavedAliasesByIdentity() async throws {
        let (history, _, extrusion) = try await makeStockHistory(thickness: 5)
        let source = try ParameterFormula("stock_depth", unit: .mm)
        try await edit(history) { package in
            package.manifest.setParameters([.init(name: "stock_depth", kind: .length, formula: try .init("5 mm", unit: .mm))])
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == extrusion.id })
            package.manifest.features[index].expressions = [.init(field: .amount, formula: source)]
        }
        let oldFeature = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == extrusion.id })
        let bound = try XCTUnwrap(oldFeature.expressions.first?.formula)
        let originalID = try XCTUnwrap(bound.parameterBindings?["stock_depth"])
        try await edit(history) { package in
            try package.manifest.renameParameter("stock_depth", to: "fixture_depth")
            package.manifest.setParameters((package.manifest.parameters ?? []) + [
                .init(name: "stock_depth", kind: .length, formula: try .init("2 mm", unit: .mm))
            ])
        }
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let model = try XCTUnwrap(document.modelDraft(for: oldFeature))
        XCTAssertEqual(try model.dimensionValue(.amount, unit: .mm), 5, accuracy: 1e-9)
        let manifest = document.part.package.manifest, values = try manifest.parameterResolution()
        let scrubbed = try SketchDimensionInput(value: 5, formula: bound)
            .scrubbed(to: 6, kind: .length, parameters: values.values, namesByID: manifest.parameterNamesByID)
        XCTAssertEqual(scrubbed.value, 6, accuracy: 1e-9)
        XCTAssertEqual(scrubbed.formula?.parameterBindings, ["stock_depth": originalID])
    }

    @MainActor func testSketchPasteKeepsInternalConstraintsAndSameDocumentFormulas() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        func setParameters(on document: SceneDocument, width: Int, origin: Int) async throws {
            let parameters = try [("stock_width", width), ("stock_origin", origin)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
            document.applyParameters(parameters, onReady: {}, onError: { XCTFail($0) })
            await document.waitUntilIdle()
        }
        let document = try makeDocument(geometry: service)
        try await setParameters(on: document, width: 24, origin: 7)
        let baseline = document.part.package.manifest, originalAnchor = Point2(7, -6)
        var original = SketchDraft()
        let rectangleIDs = try original.rectangle(originalAnchor, Point2(31, 8), dimensioned: true)
        let first = try XCTUnwrap(rectangleIDs.first)
        let fixed = try XCTUnwrap(original.constraints.first { $0.kind == .fixPoint })
        let width = try XCTUnwrap(original.constraints.first { $0.kind == .length && $0.refs.first?.entityId == first })
        let guide = SketchEntity(.line(Point2(31, -6), Point2(37, -10)), construction: true)
        let external = SketchConstraint(.coincident, [.init(first, .end), .init(guide.id, .start)])
        original.entities.append(guide)
        original.constraints.append(external)
        let widthFormula = try ParameterFormula("stock_width", unit: .mm)
        let originFormula = try ParameterFormula("stock_origin", unit: .mm)
        let originalFormulas: [SketchDimensionField: ParameterFormula] = [
            .scalar(width.id): widthFormula, .coordinate(fixed.id, 0): originFormula
        ]
        document.showSketch(.init(frame: frame, support: .datum(.xy), draft: original, dimensionFormulas: originalFormulas))
        for id in rectangleIDs.reversed() { document.sketchTools.select(.init(id, .entity), additive: true) }
        let payload = try document.copySketchCurves()
        XCTAssertEqual(payload.geometry.entities.map(\.id), rectangleIDs)
        XCTAssertEqual(payload.geometry.anchor, originalAnchor)
        let internalIDs = Set(original.constraints.map(\.id)).subtracting([external.id])
        XCTAssertEqual(Set(payload.geometry.constraints.map(\.id)), internalIDs)
        let captured = try originalFormulas.mapValues { try $0.bindingParameters(to: baseline.parameterIDsByName) }
        XCTAssertEqual(payload.dimensionFormulas, captured); XCTAssertFalse(document.canUndo)
        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: originalAnchor)
        await document.waitUntilIdle()
        XCTAssertNil(document.sketchPaste?.preview); XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketch?.draft, original)
        document.cancelSketchPaste()
        let target = Point2(80, 36)
        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: target)
        await document.waitUntilIdle()
        let preview = try XCTUnwrap(document.sketchPaste?.preview, document.error ?? "Expected a paste preview")
        XCTAssertEqual(document.sketch?.draft, original); XCTAssertEqual(document.part.package.manifest, baseline)
        func checkCopy(in draft: SketchDraft, ownedBy ids: Set<CADID>, at anchor: Point2) throws -> (fixed: CADID, width: CADID) {
            let lines = draft.entities.filter { ids.contains($0.id) }
            XCTAssertEqual(lines.count, 4); XCTAssertTrue(ids.isDisjoint(with: rectangleIDs))
            let firstLine = try XCTUnwrap(lines.first)
            let references = draft.constraints.filter { constraint in
                constraint.refs.contains { $0.entityId.map(ids.contains) == true }
            }
            XCTAssertEqual(references.count, internalIDs.count)
            XCTAssertTrue(internalIDs.isDisjoint(with: references.map(\.id)))
            XCTAssertTrue(references.flatMap(\.refs).allSatisfy { $0.entityId.map(ids.contains) == true })
            let start = try XCTUnwrap(firstLine.curve.point(.start)), end = try XCTUnwrap(firstLine.curve.point(.end))
            assertDistance(start, anchor, accuracy: 1e-8)
            assertDistance(end, anchor + Point2(24, 0), accuracy: 1e-8)
            let fixedCorner = try XCTUnwrap(references.first { $0.kind == .fixPoint })
            let fixedWidth = try XCTUnwrap(references.first { $0.kind == .length && $0.refs.first?.entityId == firstLine.id })
            XCTAssertEqual(fixedCorner.value, .point(anchor)); XCTAssertEqual(fixedWidth.value, .scalar(24))
            return (fixedCorner.id, fixedWidth.id)
        }
        let copy = try checkCopy(in: preview.session.draft, ownedBy: preview.created, at: target)
        document.applySketchPaste()
        XCTAssertNil(document.sketchPaste)
        let pasted = try XCTUnwrap(document.sketch?.draft), formulas = try XCTUnwrap(document.sketch?.dimensionFormulas)
        XCTAssertEqual(formulas[.scalar(copy.width)], captured[.scalar(width.id)])
        let movedOrigin = try XCTUnwrap(formulas[.coordinate(copy.fixed, 0)])
        XCTAssertEqual(try movedOrigin.references(), ["stock_origin"])
        let newX = try movedOrigin.evaluate(as: .length) { name in try XCTUnwrap(document.parameterValues[name]) }
        XCTAssertEqual(newX, target.x, accuracy: 1e-8); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertFalse(document.canUndo); XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.sketch?.dimensionFormulas, originalFormulas)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, pasted); XCTAssertEqual(document.sketch?.dimensionFormulas, formulas)
        let other = try makeDocument(geometry: service)
        try await setParameters(on: other, width: 40, origin: 30)
        other.showSketch(.init(frame: frame, support: .datum(.xy)))
        let foreignTarget = Point2(16, 30)
        other.beginSketchPaste(payload)
        other.placeSketchPaste(at: foreignTarget)
        await other.waitUntilIdle()
        let foreign = try XCTUnwrap(other.sketchPaste?.preview, other.error ?? "Expected a paste preview")
        _ = try checkCopy(in: foreign.session.draft, ownedBy: foreign.created, at: foreignTarget)
        XCTAssertTrue(foreign.created.isDisjoint(with: preview.created))
        other.applySketchPaste()
        XCTAssertEqual(other.sketch?.dimensionFormulas, [:])
        XCTAssertEqual(other.sketch?.draft, foreign.session.draft)
    }

    @MainActor func testSketchPasteAnchorsLinkedCoordinatesAfterParameterChanges() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        func origin(_ value: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "stock_origin", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([origin(7)], in: history)

        let originalAnchor = Point2(7, -6), guideOffset = Point2(30, 18)
        var original = SketchDraft()
        let outline = try original.rectangle(originalAnchor, Point2(31, 8), dimensioned: true)
        let first = try XCTUnwrap(outline.first)
        let anchor = try XCTUnwrap(original.constraints.first { $0.kind == .fixPoint })
        XCTAssertEqual(anchor.refs, [SketchRef(first, .start)])
        let guide = SketchEntity(.line(Point2(35, 12), Point2(39, 12)), construction: true)
        let guideRef = SketchRef(guide.id, .entity)
        let guideFix = SketchConstraint(.fixPoint, [guideRef], .point(originalAnchor + guideOffset))
        original.entities.append(guide)
        original.constraints += [guideFix, SketchConstraint(.horizontal, [guideRef]),
                                 SketchConstraint(.length, [guideRef], .scalar(4))]
        let sourceExpressions = try [
            FeatureExpression(field: .sketchDimension(.coordinate(anchor.id, 0)), formula: .init("stock_origin", unit: .mm)),
            FeatureExpression(field: .sketchDimension(.coordinate(guideFix.id, 0)), formula: .init("stock_origin + 30 mm", unit: .mm))
        ]
        let source = Feature(.sketch(.init(frame: frame, draft: original)), inputs: [.datum(.xy)], name: "Linked Paste Source",
                             expressions: sourceExpressions)
        try await append(source, to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.editFeature(source.id)
        await document.waitUntilIdle()
        for id in [guide.id] + Array(outline.reversed()) { document.sketchTools.select(.init(id, .entity), additive: true) }
        let payload = try document.copySketchCurves()
        assertDistance(payload.geometry.anchor, originalAnchor)
        XCTAssertEqual(payload.geometry.entities.first?.id, first)
        let provenance = try XCTUnwrap(document.part.package.manifest.parameterIdentity(named: "stock_origin"))
        XCTAssertEqual(payload.dimensionFormulas[.coordinate(anchor.id, 0)]?.parameterBindings, ["stock_origin": provenance])
        document.cancelSketchEditing()

        var renamed = document.part.package.manifest
        try renamed.renameParameter("stock_origin", to: "fixture_origin")
        renamed.setParameters((renamed.parameters ?? []) + [try origin(30)])
        document.applyParameterChanges(renamed, onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.package.manifest.parameterIdentity(named: "fixture_origin"), provenance)
        XCTAssertNotEqual(document.part.package.manifest.parameterIdentity(named: "stock_origin"), provenance)

        func editOrigin(_ value: Int) async throws {
            let fixture = try DocumentParameter(name: "fixture_origin", kind: .length, formula: .init("\(value) mm", unit: .mm))
            document.applyParameters([fixture, try origin(30)], onReady: {}, onError: { XCTFail($0) })
            await document.waitUntilIdle()
            let sourceDraft = try XCTUnwrap(document.part.sketches[source.id]?.solution.sketch)
            let expected = Point2(Double(value), originalAnchor.y)
            assertDistance(try XCTUnwrap(sourceDraft.point(.init(first, .start))), expected)
            assertDistance(try XCTUnwrap(sourceDraft.fixPointLocation(guideRef)), expected + guideOffset)
        }

        try await editOrigin(12)
        let baseline = document.part.package.manifest
        document.beginSketch()
        let target = Point2(80, 36)
        document.beginSketchPaste(payload)
        document.setSketchPasteCoordinate("80 mm", axis: 0)
        document.setSketchPasteCoordinate("36 mm", axis: 1)
        document.previewSketchPaste()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPaste, document.error ?? "Expected a linked paste preview.")
        let preview = try XCTUnwrap(document.sketchPaste?.preview), pasted = preview.session.draft
        let pastedFirst = try XCTUnwrap(pasted.entities.first { !$0.construction && preview.created.contains($0.id) })
        let pastedGuide = try XCTUnwrap(pasted.entities.first { $0.construction && preview.created.contains($0.id) })
        let pastedAnchorRef = SketchRef(pastedFirst.id, .start), pastedGuideRef = SketchRef(pastedGuide.id, .entity)

        func checkPlacement(_ draft: SketchDraft, anchor: Point2, file: StaticString = #filePath, line: UInt = #line) throws {
            assertDistance(try XCTUnwrap(draft.point(pastedAnchorRef), file: file, line: line), anchor, file: file, line: line)
            let end = SketchRef(pastedFirst.id, .end)
            assertDistance(try XCTUnwrap(draft.point(end), file: file, line: line), anchor + Point2(24, 0), file: file, line: line)
            assertDistance(try XCTUnwrap(draft.fixPointLocation(pastedGuideRef), file: file, line: line), anchor + guideOffset,
                           file: file, line: line)
        }

        try checkPlacement(pasted, anchor: target)
        document.applySketchPaste()
        XCTAssertNil(document.sketchPaste); XCTAssertEqual(document.part.package.manifest, baseline)
        try checkPlacement(XCTUnwrap(document.sketch?.draft), anchor: target)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        let pastedID = preview.session.id
        let committed = try XCTUnwrap(document.part.sketches[pastedID]?.solution.sketch)
        try checkPlacement(committed, anchor: target)
        let saved = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == pastedID })
        for ref in [pastedAnchorRef, pastedGuideRef] {
            let fixed = try XCTUnwrap(committed.constraints.first { $0.kind == .fixPoint && $0.refs == [ref] })
            let field = ModelInputError.Field.sketchDimension(.coordinate(fixed.id, 0))
            let expression = try XCTUnwrap(saved.expressions.first { $0.field == field })
            XCTAssertEqual(try expression.formula.references(), ["fixture_origin"])
            XCTAssertEqual(expression.formula.parameterBindings, ["fixture_origin": provenance])
        }

        try await editOrigin(13)
        let replayed = try XCTUnwrap(document.part.sketches[pastedID]?.solution.sketch)
        try checkPlacement(replayed, anchor: Point2(81, 36))
    }

    @MainActor func testSketchPasteChecksDuplicatesAfterNamedRadiusSolves() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func radius(_ value: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "bore_radius", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([radius(4)], in: history)
        var sourceDraft = SketchDraft()
        let sourceCircle = try sourceDraft.positionedCircle(center: Point2(10, 10), radius: 4)
        let drivingRadius = try XCTUnwrap(sourceDraft.constraints.first { $0.kind == .radius })
        let formula = try ParameterFormula("bore_radius", unit: .mm)
        let source = Feature.sketch(sourceDraft, name: "Duplicate Paste Source",
                                    expressions: [.init(field: .sketchDimension(.scalar(drivingRadius.id)), formula: formula)])

        let duplicateCenter = Point2(80, 36), concentricCenter = Point2(40, 36)
        var destinationDraft = SketchDraft()
        try destinationDraft.positionedCircle(center: duplicateCenter, radius: 6)
        try destinationDraft.positionedCircle(center: concentricCenter, radius: 4)
        let destination = Feature.sketch(destinationDraft, name: "Duplicate Paste Destination")
        try await append([source, destination], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.editFeature(source.id)
        await document.waitUntilIdle()
        document.sketchTools.select(SketchRef(sourceCircle, .entity), additive: false)
        let payload = try document.copySketchCurves()
        XCTAssertEqual(payload.geometry.entities.first?.curve.radius, 4)
        XCTAssertEqual(payload.dimensionFormulas[.scalar(drivingRadius.id)], try formula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        document.cancelSketchEditing()

        document.applyParameters([try radius(6)], onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        let revisedSource = try XCTUnwrap(document.part.sketches[source.id]?.solution.sketch.entities.first)
        XCTAssertEqual(try XCTUnwrap(revisedSource.curve.radius), 6, accuracy: 1e-8)
        let baseline = document.part.package.manifest
        document.editFeature(destination.id)
        await document.waitUntilIdle()
        let baselineDraft = try XCTUnwrap(document.sketch?.draft)
        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: duplicateCenter)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchPaste); XCTAssertNil(document.sketchPaste?.preview)
        XCTAssertTrue(document.error?.contains("coincide") == true, document.error ?? "Expected a duplicate-curve error.")
        XCTAssertEqual(document.sketch?.draft, baselineDraft)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.placeSketchPaste(at: concentricCenter)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPaste, document.error ?? "Expected the resized circle to be distinct.")
        let preview = try XCTUnwrap(document.sketchPaste?.preview), pastedID = try XCTUnwrap(preview.created.first)
        XCTAssertEqual(preview.created.count, 1)
        func checkCircles(_ draft: SketchDraft, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(draft.entities.count, 3, file: file, line: line)
            let pasted = try XCTUnwrap(draft.entities.first { $0.id == pastedID }, file: file, line: line)
            XCTAssertTrue(pasted.curve.coincidesWithWholeCurve(.circle(center: concentricCenter, radius: 6)), file: file, line: line)
            XCTAssertTrue(draft.entities.contains { $0.curve.coincidesWithWholeCurve(.circle(center: concentricCenter, radius: 4)) },
                          file: file, line: line)
        }
        try checkCircles(preview.session.draft)
        document.applySketchPaste()
        try checkCircles(XCTUnwrap(document.sketch?.draft))
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        let saved = try XCTUnwrap(document.part.sketches[destination.id]?.solution.sketch)
        try checkCircles(saved)
        let pastedRadius = try XCTUnwrap(saved.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(pastedID, .entity)] })
        let feature = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == destination.id })
        let field = ModelInputError.Field.sketchDimension(.scalar(pastedRadius.id))
        XCTAssertEqual(feature.expressions.first { $0.field == field }?.formula, try formula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
    }

    @MainActor func testSketchPasteRequestsRevealOnlyForTheFirstSuccessfulCoordinatePreview() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        var draft = SketchDraft()
        let origin = Point2(7, -6), curves = try draft.rectangle(origin, Point2(31, 8), dimensioned: true)
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        for id in curves { document.sketchTools.select(.init(id, .entity), additive: true) }
        let payload = try document.copySketchCurves(), initialFit = document.sketchFitRequest

        func previewAtX(_ x: String, y: String) async {
            document.setSketchPasteCoordinate(x, axis: 0)
            document.setSketchPasteCoordinate(y, axis: 1)
            document.previewSketchPaste()
            await document.waitUntilIdle()
        }

        document.beginSketchPaste(payload)
        await previewAtX("7", y: "-6")
        XCTAssertFalse(document.canApplySketchPaste); XCTAssertEqual(document.sketchFitRequest, initialFit)

        await previewAtX("80", y: "36")
        XCTAssertTrue(document.canApplySketchPaste, document.error ?? "")
        guard case .reveal(let bounds, _) = document.sketchFitRequest else {
            return XCTFail("The first successful coordinate preview should request a reveal.")
        }
        assertDistance(bounds.minimum, Point2(80, 36))
        assertDistance(bounds.maximum, Point2(104, 50))
        let firstReveal = document.sketchFitRequest

        await previewAtX("120", y: "36")
        XCTAssertTrue(document.canApplySketchPaste); XCTAssertEqual(document.sketchFitRequest, firstReveal)
        document.cancelSketchPaste()

        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: Point2(45, 30))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPaste); XCTAssertEqual(document.sketchFitRequest, firstReveal)
        await previewAtX("120", y: "36")
        XCTAssertTrue(document.canApplySketchPaste); XCTAssertEqual(document.sketchFitRequest, firstReveal)
    }

    @MainActor func testSketchMoveRetainsFormulasLinkedOutlineAndExtrudedBodyThroughReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let parameters = try [("stock_width", 60), ("stock_x", 7), ("stock_y", -6), ("wall_width", 3)].map { name, value in
            try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters(parameters, in: history)
        var draft = SketchDraft()
        let originalAnchor = Point2(7, -6), lines = try draft.rectangle(originalAnchor, Point2(67, 34), dimensioned: true)
        let seed = try XCTUnwrap(lines.first)
        let fixed = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs.first?.entityId == seed })
        let guide = SketchEntity(.line(Point2(-15, 0), Point2(-15, 10)), construction: true)
        draft.entities.append(guide)
        draft = try draft.linkedOffsetOutline(from: seed, distance: 3, outward: false).draft
        let link = try XCTUnwrap(draft.outlineOffsets.first), widthFormula = try ParameterFormula("stock_width", unit: .mm)
        let wallFormula = try ParameterFormula("wall_width", unit: .mm)
        let xField = SketchDimensionField.coordinate(fixed.id, 0), yField = SketchDimensionField.coordinate(fixed.id, 1)
        let profile = try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(.scalar(width.id)), formula: widthFormula),
                                                .init(field: .sketchDimension(xField), formula: .init("stock_x", unit: .mm)),
                                                .init(field: .sketchDimension(yField), formula: .init("stock_y", unit: .mm)),
                                                .init(field: .sketchDimension(.outlineOffset(link.id)), formula: wallFormula)])
        let extrusion = Feature.extrude(profile.id, distance: 8)
        try await append([profile, extrusion], to: history)
        let originalBody = try firstBody(in: history)
        XCTAssertEqual(originalBody.scene.properties.volume, 4512, accuracy: 1e-7)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch)
        for id in lines { document.sketchTools.select(.init(id, .entity), additive: true) }
        XCTAssertTrue(document.canBeginSketchMove)
        document.beginSketchMove()
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        document.setSketchMoveCoordinate("-9 mm", axis: 1)
        await document.previewSketchMoveAndAssert()
        let preview = try XCTUnwrap(document.sketchMove?.preview)
        XCTAssertEqual(document.sketchMove?.volumeChanges.isEmpty, true)
        XCTAssertEqual(preview.source, Set(lines + link.outputIDs)); XCTAssertTrue(preview.created.isEmpty)
        XCTAssertEqual(document.sketch?.draft, before.draft); XCTAssertEqual(document.part.package.manifest, baseline)
        let shift = Point2(18, -9), movedAnchor = originalAnchor + shift
        func checkDraft(_ moved: SketchDraft) throws {
            XCTAssertEqual(moved.entities.map(\.id), before.draft.entities.map(\.id))
            XCTAssertEqual(moved.constraints.map(\.id), before.draft.constraints.map(\.id))
            XCTAssertEqual(moved.constraints.map(\.refs), before.draft.constraints.map(\.refs))
            XCTAssertEqual(moved.outlineOffsets, before.draft.outlineOffsets)
            XCTAssertEqual(moved.entities.first { $0.id == guide.id }, guide)
            let fixedCorner = try XCTUnwrap(moved.constraints.first { $0.id == fixed.id })
            XCTAssertEqual(fixedCorner.value, .point(movedAnchor))
            for id in lines + link.outputIDs {
                let source = try XCTUnwrap(before.draft.entities.first { $0.id == id })
                let result = try XCTUnwrap(moved.entities.first { $0.id == id })
                for role in [SketchRef.Role.start, .end] {
                    let previousPoint = try XCTUnwrap(source.curve.point(role))
                    let movedPoint = try XCTUnwrap(result.curve.point(role))
                    assertDistance(movedPoint, previousPoint + shift, accuracy: 1e-8)
                }
            }
        }
        try checkDraft(preview.session.draft)
        XCTAssertEqual(preview.session.dimensionFormulas[.scalar(width.id)], try widthFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        XCTAssertEqual(preview.session.dimensionFormulas[.outlineOffset(link.id)], try wallFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        for (field, name, expected) in [(xField, "stock_x", movedAnchor.x), (yField, "stock_y", movedAnchor.y)] {
            let formula = try XCTUnwrap(preview.session.dimensionFormulas[field])
            XCTAssertEqual(try formula.references(), [name])
            let coordinate = try formula.evaluate(as: .length) { try XCTUnwrap(document.parameterValues[$0]) }
            XCTAssertEqual(coordinate, expected, accuracy: 1e-8)
        }
        document.setSketchMoveCoordinate("150000 mm", axis: 0)
        XCTAssertFalse(document.canApplySketchMove)
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchMove)
        XCTAssertEqual(document.sketchMove?.preview?.session.draft, preview.session.draft)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        await document.previewSketchMoveAndAssert()
        document.applySketchMove()
        XCTAssertNil(document.sketchMove)
        XCTAssertEqual(Set(document.sketchTools.selection.compactMap(\.entityId)), Set(lines))
        XCTAssertTrue(document.canUndo); XCTAssertEqual(document.part.package.manifest, baseline)
        document.undo()
        XCTAssertFalse(document.canUndo); XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, before.dimensionFormulas)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, preview.session.dimensionFormulas)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")
        func checkSolid(_ part: PartEvaluation) throws {
            let sketch = try XCTUnwrap(part.sketches[profile.id])
            try checkDraft(sketch.solution.sketch)
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.version, originalBody.version)
            XCTAssertEqual(body.scene.properties.volume, originalBody.scene.properties.volume, accuracy: 1e-7)
            let worldShift = SIMD3(shift.x, shift.y, 0)
            for (actual, original) in [(body.scene.properties.minimum, originalBody.scene.properties.minimum),
                                       (body.scene.properties.maximum, originalBody.scene.properties.maximum)] {
                assertDistance(actual, original + worldShift, accuracy: 1e-7)
            }
        }
        try checkSolid(document.part)
        document.undo()
        XCTAssertEqual(document.part.bodies.first?.scene.properties.minimum, originalBody.scene.properties.minimum)
        document.redo()
        try checkSolid(document.part)
        let file = try temporaryFolder().appendingPathComponent("Moved Outline.maccad")
        try await NativePackage.save(document.part.package, to: file)
        try checkSolid(try await history.prepareOpen(NativePackage.open(file)))
    }

    func testSketchRotationTransportsExactCurvesAndRelativeConstraints() throws {
        let pivot = Point2(5, 2), angle = -Double.pi / 3, line = SketchEntity(.line(pivot, Point2(9, 2)))
        let guide = SketchEntity(.line(Point2(2, -4), Point2(2, -1)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(17, 12), radius: 2))
        let arc = SketchEntity(.arc(center: Point2(-7, 9), radius: 3, startAngle: 0.25, sweep: -1.2))
        let spline = SketchEntity(.spline(start: Point2(8, -8), control1: Point2(10, -7),
                                         control2: Point2(10, -4), end: Point2(13, -5)))
        let anchor = SketchConstraint(.fixPoint, [.init(line.id, .start)], .point(pivot))
        let fixedCircle = SketchConstraint(.fixPoint, [.init(circle.id, .center)], .point(Point2(17, 12)))
        let angleConstraint = SketchConstraint(.angle, [.init(line.id, .entity), .init(guide.id, .entity)], .scalar(.pi / 2))
        let radius = SketchConstraint(.radius, [.init(arc.id, .entity)], .scalar(3))
        let draft = SketchDraft(entities: [line, guide, circle, arc, spline], constraints: [anchor, fixedCircle, angleConstraint, radius])
        let selected = Set(draft.entities.map(\.id)), result = try draft.rotating(selected, by: angle, around: pivot)
        let rotation = try XCTUnwrap(result.rotation), solver = SketchSolver()
        let baseline = try solver.solve(draft), solved = try solver.solve(result.draft)
        XCTAssertTrue(baseline.status.accepted); XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.degreesOfFreedom, baseline.degreesOfFreedom); XCTAssertEqual(result.moved, selected)
        XCTAssertTrue(result.derived.isEmpty)
        XCTAssertEqual(result.translatedFixedConstraints, [anchor.id, fixedCircle.id])
        XCTAssertEqual(result.draft.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(result.draft.entities.map(\.construction), draft.entities.map(\.construction))
        XCTAssertEqual(result.draft.constraints.map(\.id), draft.constraints.map(\.id))
        XCTAssertEqual(result.draft.constraints[0], anchor)
        XCTAssertEqual(result.draft.constraints[2], angleConstraint)
        XCTAssertEqual(result.draft.constraints[3], radius)

        func expected(_ point: Point2) -> Point2 {
            let delta = point - pivot
            return pivot + Point2(cos(angle) * delta.x - sin(angle) * delta.y, sin(angle) * delta.x + cos(angle) * delta.y)
        }
        for (source, target) in zip(draft.entities, result.draft.entities) {
            XCTAssertEqual(source.curve.kind, target.curve.kind)
            XCTAssertEqual(source.curve.radius, target.curve.radius)
            for role in [SketchRef.Role.start, .end, .center, .control1, .control2] {
                guard let original = source.curve.point(role) else { continue }
                let transformed = try XCTUnwrap(target.curve.point(role))
                assertDistance(transformed, expected(original), accuracy: 1e-9)
                assertDistance(transformed, rotation.x * original.x + rotation.y * original.y + rotation.translation, accuracy: 1e-9)
            }
        }
        guard case .arc(_, _, _, let sweep) = result.draft.entities[3].curve else { return XCTFail("Expected a rotated circular arc.") }
        XCTAssertEqual(sweep, -1.2)
        XCTAssertEqual(result.draft.constraints[1].value, .point(expected(Point2(17, 12))))
    }

    func testSketchRotationSwapsAxesAndReplaysLinkedGeometry() throws {
        let origin = Point2(3, 4)
        var draft = SketchDraft()
        let ids = try draft.rectangle(origin, Point2(13, 10), dimensioned: true), seed = try XCTUnwrap(ids.first)
        draft = try draft.linkedOffsetOutline(from: seed, distance: 1, outward: false).draft
        let outline = try XCTUnwrap(draft.outlineOffsets.first)
        let pattern = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 25, rowSpacing: 0)
        draft = try draft.settingRectangularPattern(pattern)
        let patternCopy = try XCTUnwrap(pattern.outputID(sourceID: seed, row: 0, column: 1))

        let rotated = try draft.rotating(Set(ids), by: -.pi / 2, around: origin)
        let rotation = try XCTUnwrap(rotated.rotation)
        XCTAssertEqual(rotation.x, Point2(0, -1)); XCTAssertEqual(rotation.y, Point2(1, 0))
        XCTAssertEqual(rotation.translation, Point2(-1, 7))
        XCTAssertEqual(rotated.moved, Set(ids + outline.outputIDs + [patternCopy]))
        XCTAssertEqual(rotated.derived, Set(outline.outputIDs + [patternCopy]))
        XCTAssertEqual(rotated.draft.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(rotated.draft.outlineOffsets, [outline])
        XCTAssertEqual(rotated.draft.rectangularPatterns, [pattern])
        for (source, target) in zip(draft.constraints, rotated.draft.constraints) {
            XCTAssertEqual(source.id, target.id); XCTAssertEqual(source.refs, target.refs)
            XCTAssertEqual(source.value, target.value)
            switch source.kind {
            case .horizontal: XCTAssertEqual(target.kind, .vertical)
            case .vertical: XCTAssertEqual(target.kind, .horizontal)
            default: XCTAssertEqual(target.kind, source.kind)
            }
        }
        let solved = try SketchSolver().solve(rotated.draft)
        XCTAssertTrue(solved.status.accepted); XCTAssertEqual(solved.degreesOfFreedom, 0)
        func curve(_ id: CADID, in draft: SketchDraft) throws -> Curve {
            try XCTUnwrap(draft.entities.first { $0.id == id }?.curve)
        }
        for id in ids + outline.outputIDs {
            for role in [SketchRef.Role.start, .end] {
                let a = try XCTUnwrap(try curve(id, in: draft).point(role))
                let b = try XCTUnwrap(try curve(id, in: solved.sketch).point(role))
                assertDistance(b, Point2(a.y - 1, 7 - a.x), accuracy: 1e-8)
            }
        }
        let rotatedSeed = try curve(seed, in: solved.sketch)
        XCTAssertEqual(try curve(patternCopy, in: solved.sketch), rotatedSeed.translated(by: Point2(25, 0)))
    }

    func testSketchRotationRejectsUntransportableConstraintsAndDirectProjectionEdits() throws {
        let first = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        let second = SketchEntity(.line(Point2(3, 0), Point2(3, 4)), construction: true)
        let horizontal = SketchConstraint(.horizontal, [.init(first.id, .entity)])
        let alignment = SketchConstraint(.horizontalAlignment, [.init(first.id, .start), .init(second.id, .start)])
        let origin = SketchConstraint(.coincident, [.init(first.id, .start), .origin])
        let draft = SketchDraft(entities: [first, second], constraints: [horizontal, alignment, origin])
        let selected = Set(draft.entities.map(\.id))
        func reject(_ angle: Double, pivot: Point2 = .zero, ids: Set<CADID>? = nil,
                    projected: Set<CADID> = [], contains message: String) {
            XCTAssertThrowsError(try draft.rotating(ids ?? selected, by: angle, around: pivot, excludingProjected: projected)) {
                XCTAssertTrue($0.localizedDescription.contains(message), $0.localizedDescription)
            }
        }
        reject(.pi / 6, contains: "90°")
        reject(.pi / 2, pivot: Point2(1, 1), contains: "origin")
        reject(.pi / 2, ids: [first.id], contains: "outside the selection")
        reject(.pi / 2, projected: [first.id], contains: "projected edge independent")
        reject(.pi / 2, pivot: Point2(100_001, 0), contains: "pivot exceeds")
        reject(.infinity, contains: "finite rotation angle")
        reject(2 * .pi, contains: "whole turn")
        let rotated = try draft.rotating(selected, by: .pi / 2, around: .zero)
        XCTAssertEqual(rotated.draft.constraints.map(\.kind), [.vertical, .verticalAlignment, .coincident])
        XCTAssertTrue(try SketchSolver().solve(rotated.draft).status.accepted)
    }

    func testUniformSketchScalePreservesAnalyticCurvesAndDrivingFormulas() throws {
        let pivot = Point2(5, 2), factor = 2.5, line = SketchEntity(.line(pivot, Point2(9, 2)))
        let guide = SketchEntity(.line(Point2(2, -4), Point2(2, -1)), construction: true)
        let center = Point2(17, 12), arcCenter = Point2(-7, 9)
        let circle = SketchEntity(.circle(center: center, radius: 2))
        let arc = SketchEntity(.arc(center: arcCenter, radius: 3, startAngle: 0.25, sweep: -1.2))
        let spline = SketchEntity(.spline(start: Point2(8, -8), control1: Point2(10, -7),
                                         control2: Point2(10, -4), end: Point2(13, -5)))
        let anchor = SketchConstraint(.fixPoint, [.init(line.id, .start)], .point(pivot))
        let fixedCircle = SketchConstraint(.fixPoint, [.init(circle.id, .center)], .point(center))
        let angle = SketchConstraint(.angle, [.init(line.id, .entity), .init(guide.id, .entity)], .scalar(.pi / 2))
        let width = SketchConstraint(.length, [.init(line.id, .entity)], .scalar(4))
        let radius = SketchConstraint(.radius, [.init(arc.id, .entity)], .scalar(3))
        let centerGap = simd_distance(center, arcCenter)
        let gap = SketchConstraint(.distance, [.init(circle.id, .center), .init(arc.id, .center)], .scalar(centerGap))
        let draft = SketchDraft(entities: [line, guide, circle, arc, spline], constraints: [anchor, fixedCircle, angle, width, radius, gap])
        let selected = Set(draft.entities.map(\.id)), result = try draft.scaling(selected, by: factor, around: pivot)
        func scaled(_ point: Point2) -> Point2 { pivot + factor * (point - pivot) }

        XCTAssertEqual(result.moved, selected); XCTAssertTrue(result.derived.isEmpty)
        XCTAssertEqual(result.translatedFixedConstraints, [anchor.id, fixedCircle.id])
        XCTAssertEqual(result.scaledLinearConstraints, [width.id, radius.id, gap.id])
        XCTAssertEqual(result.draft.entities.map(\.id), draft.entities.map(\.id))
        XCTAssertEqual(result.draft.entities.map(\.construction), draft.entities.map(\.construction))
        XCTAssertEqual(result.draft.constraints.map(\.id), draft.constraints.map(\.id))
        XCTAssertEqual(result.draft.constraints.map(\.kind), draft.constraints.map(\.kind))
        XCTAssertEqual(result.draft.constraints.map(\.refs), draft.constraints.map(\.refs))
        XCTAssertEqual(result.draft.constraints.map(\.value), [.point(pivot), .point(scaled(center)), angle.value,
                                                              .scalar(10), .scalar(7.5), .scalar(centerGap * factor)])
        for (source, target) in zip(draft.entities, result.draft.entities) {
            XCTAssertEqual(source.curve.kind, target.curve.kind)
            XCTAssertEqual(source.curve.radius.map { $0 * factor }, target.curve.radius)
            for role in [SketchRef.Role.start, .end, .center, .control1, .control2] {
                guard let point = source.curve.point(role) else { continue }
                assertDistance(try XCTUnwrap(target.curve.point(role)), scaled(point), accuracy: 1e-10)
            }
        }
        guard case .arc(_, _, let start, let sweep) = result.draft.entities[3].curve else {
            return XCTFail("Expected a scaled circular arc.")
        }
        XCTAssertEqual(start, 0.25); XCTAssertEqual(sweep, -1.2)
        let solver = SketchSolver(), baseline = try solver.solve(draft), solved = try solver.solve(result.draft)
        XCTAssertTrue(baseline.status.accepted); XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.degreesOfFreedom, baseline.degreesOfFreedom)

        let x = SketchDimensionField.coordinate(fixedCircle.id, 0)
        let pivotX = SketchDimensionField.coordinate(anchor.id, 0), length = SketchDimensionField.scalar(width.id)
        let toolRadius = SketchDimensionField.scalar(radius.id), orientation = SketchDimensionField.scalar(angle.id)
        let originals = try [x: ParameterFormula("clearance + 0.5", unit: .cm, locale: .init(identifier: "en_US_POSIX")),
                             pivotX: .init("reference_x", unit: .mm), length: .init("stock_width + 0.1", unit: .cm, locale: .init(identifier: "en_US_POSIX")),
                             toolRadius: .init("tool_diameter / 2", unit: .mm), orientation: .init("bearing", unit: .mm)]
        let values: [String: ParameterValue] = ["clearance": .init(kind: .length, value: 12), "reference_x": .init(kind: .length, value: 5),
                                                "stock_width": .init(kind: .length, value: 3), "tool_diameter": .init(kind: .length, value: 6),
                                                "bearing": .init(kind: .angle, value: .pi / 2)]
        let formulas = try result.transportingScaleFormulas(originals, from: draft, parameters: values)
        XCTAssertEqual(formulas[orientation], originals[orientation])
        XCTAssertNil(formulas[.coordinate(fixedCircle.id, 1)])
        var edited = values
        edited["clearance"] = .init(kind: .length, value: 20)
        edited["reference_x"] = .init(kind: .length, value: 6)
        edited["stock_width"] = .init(kind: .length, value: 5)
        edited["tool_diameter"] = .init(kind: .length, value: 10)
        for (field, name, current, proposed) in [(x, "clearance", 35.0, 55.0), (pivotX, "reference_x", 5, 7.5),
                                                 (length, "stock_width", 10, 15), (toolRadius, "tool_diameter", 7.5, 12.5)] {
            let formula = try XCTUnwrap(formulas[field])
            XCTAssertEqual(try formula.references(), [name])
            XCTAssertEqual(try formula.evaluate(as: .length, resolve: values.resolve), current, accuracy: 1e-10)
            XCTAssertEqual(try formula.evaluate(as: .length, resolve: edited.resolve), proposed, accuracy: 1e-10)
        }
    }

    func testUniformSketchScaleRebuildsLinkedCurvesWithTheirAuthoredDimensions() throws {
        let pivot = Point2(3, 4), axis = SketchEntity(.line(Point2(-8, 0), Point2(-8, 20)), construction: true)
        var draft = SketchDraft(entities: [axis], constraints: [
            .init(.fixPoint, [.init(axis.id, .start)], .point(Point2(-8, 0))),
            .init(.fixPoint, [.init(axis.id, .end)], .point(Point2(-8, 20)))
        ])
        let ids = try draft.rectangle(pivot, Point2(13, 10), dimensioned: true), seed = try XCTUnwrap(ids.first)
        draft = try draft.linkedOffsetOutline(from: seed, distance: 1, outward: false).draft
        let outline = try XCTUnwrap(draft.outlineOffsets.first)
        let pattern = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 25, rowSpacing: 0)
        draft = try draft.settingRectangularPattern(pattern)
        let patternCopy = try XCTUnwrap(pattern.outputID(sourceID: seed, row: 0, column: 1))
        let mirror = try SketchMirrorLink(sourceIDs: [seed], axisID: axis.id)
        draft = try draft.settingSketchMirror(mirror)
        let mirrorCopy = try XCTUnwrap(mirror.outputID(sourceID: seed))

        let scaled = try draft.scaling(Set(ids), by: 2, around: pivot)
        let derived = Set(outline.outputIDs + [patternCopy, mirrorCopy])
        XCTAssertEqual(scaled.moved, Set(ids).union(derived)); XCTAssertEqual(scaled.derived, derived)
        XCTAssertEqual(scaled.draft.outlineOffsets, [outline])
        XCTAssertEqual(scaled.draft.rectangularPatterns, [pattern])
        XCTAssertEqual(scaled.draft.mirrorLinks, [mirror])
        XCTAssertEqual(scaled.draft.entities.map(\.id), draft.entities.map(\.id))
        let solved = try SketchSolver().solve(scaled.draft)
        XCTAssertTrue(solved.status.accepted); XCTAssertEqual(solved.degreesOfFreedom, 0)
        let curves = Dictionary(uniqueKeysWithValues: solved.sketch.entities.map { ($0.id, $0.curve) })
        let offset = try XCTUnwrap(outline.outputIDs.first)
        let expected: [(CADID, Point2, Point2)] = [
            (seed, pivot, Point2(23, 4)), (offset, Point2(4, 5), Point2(22, 5)),
            (patternCopy, Point2(28, 4), Point2(48, 4)), (mirrorCopy, Point2(-19, 4), Point2(-39, 4))
        ]
        for (id, start, end) in expected {
            guard case .line(let actualStart, let actualEnd)? = curves[id] else { return XCTFail("Expected a solved line for \(id).") }
            assertDistance(actualStart, start, accuracy: 1e-10)
            assertDistance(actualEnd, end, accuracy: 1e-10)
        }
        XCTAssertThrowsError(try draft.scaling([patternCopy], by: 2, around: pivot))
        XCTAssertThrowsError(try draft.scaling([mirrorCopy], by: 2, around: pivot))
        XCTAssertThrowsError(try draft.scaling(Set(outline.outputIDs), by: 2, around: pivot))
        XCTAssertThrowsError(try draft.scaling(Set(ids), by: 0.1, around: pivot))
    }

    func testUniformSketchScaleRejectsUnsupportedFactorsAndReferences() throws {
        let a = SketchEntity(.line(.zero, Point2(10, 0))), b = SketchEntity(.line(Point2(2, 0), Point2(2, 4)))
        let alignment = SketchConstraint(.horizontalAlignment, [.init(a.id, .start), .init(b.id, .start)])
        let origin = SketchConstraint(.coincident, [.init(a.id, .start), .origin])
        let draft = SketchDraft(entities: [a, b], constraints: [alignment, origin]), selected: Set<CADID> = [a.id, b.id]
        func reject(_ factor: Double, pivot: Point2 = .zero, ids: Set<CADID>? = nil,
                    projected: Set<CADID> = [], contains message: String) {
            XCTAssertThrowsError(try draft.scaling(ids ?? selected, by: factor, around: pivot, excludingProjected: projected)) {
                XCTAssertTrue($0.localizedDescription.contains(message), $0.localizedDescription)
            }
        }
        for factor in [0, -2, 1, .infinity, .nan] { reject(factor, contains: "positive scale factor") }
        reject(2, pivot: Point2(1, 1), contains: "origin")
        reject(2, ids: [a.id], contains: "outside the selection")
        reject(2, projected: [a.id], contains: "projected edge independent")
        reject(2, pivot: Point2(100_001, 0), contains: "pivot exceeds")
        reject(1e-6, contains: "coordinate or size limits")
        let scaled = try draft.scaling(selected, by: 2, around: .zero)
        XCTAssertEqual(scaled.draft.constraints, draft.constraints)
        XCTAssertTrue(try SketchSolver().solve(scaled.draft).status.accepted)

        let circle = SketchEntity(.circle(center: Point2(30_000, 0), radius: 30_000))
        let nearBoundary = SketchDraft(entities: [circle])
        XCTAssertThrowsError(try nearBoundary.scaling([circle.id], by: 2, around: .zero))
    }

    @MainActor func testSketchMoveReportsDownstreamHoleVolumeChangeBeforeApply() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        let lines = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let profile = Feature.sketch(draft), extrusion = Feature.extrude(profile.id, distance: 8)
        try await append([profile, extrusion], to: history)
        let stock = try firstBody(in: history), end = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let frame = try await service.frame(of: end, on: stock.scene.solid)
        let fromOrigin = SIMD3<Double>(30, 25, 8) - frame.origin
        let center = Point2(simd_dot(fromOrigin, frame.xDirection), simd_dot(fromOrigin, frame.yDirection))
        let hole = try await add(.hole(try .init(frame: frame, center: center, diameter: 8, depth: .blind(4))),
                           inputs: [.target(stock.version), .face(stock.version, end)], to: history)
        let original = try firstBody(in: history)
        let originalVolume = 60 * 40 * 8 - 64 * Double.pi, circularCap = 16 * acos(3.0 / 4) - 3 * sqrt(7.0)
        let newVolume = originalVolume + 4 * circularCap
        XCTAssertEqual(original.scene.properties.volume, originalVolume, accuracy: 1e-7)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch?.draft)
        for id in lines { document.sketchTools.select(.init(id, .entity), additive: true) }
        document.beginSketchMove()
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        document.setSketchMoveCoordinate("-12 mm", axis: 1)
        await document.previewSketchMoveAndAssert()
        let report = try XCTUnwrap(document.sketchMove?.volumeChanges), change = try XCTUnwrap(report.first)
        XCTAssertEqual(report.count, 1); XCTAssertEqual(change.id, original.id)
        XCTAssertEqual(change.name, document.bodyDisplayNames.label(for: original.id))
        XCTAssertEqual(change.current, originalVolume, accuracy: 1e-7)
        XCTAssertEqual(change.proposed, newVolume, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertEqual(document.part.bodies.first?.version, original.version); XCTAssertFalse(document.canUndo)
        document.applySketchMove()
        await document.finishSketchAndWait()
        let moved = try document.firstBody()
        XCTAssertEqual(document.part.states[hole.id], .valid); XCTAssertEqual(moved.version, original.version)
        XCTAssertEqual(moved.scene.properties.volume, newVolume, accuracy: 1e-7)
    }

    @MainActor func testSketchMoveExplainsOriginAndUnselectedConstraintWithoutEditingDraft() async throws {
        let anchored = SketchEntity(.line(.zero, Point2(15, 0)), construction: true)
        let connected = SketchEntity(.line(Point2(15, 0), Point2(25, 10)), construction: true)
        let constraints = [SketchConstraint(.coincident, [.init(anchored.id, .start), .origin]),
            SketchConstraint(.coincident, [.init(anchored.id, .end), .init(connected.id, .start)])
        ]
        let draft = SketchDraft(entities: [anchored, connected], constraints: constraints), document = try makeDocument()
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let baseline = document.part.package.manifest
        func rejected(_ ids: [CADID], hint: String) async {
            document.sketchTools.clearSelection()
            for id in ids { document.sketchTools.select(.init(id, .entity), additive: true) }
            document.beginSketchMove()
            document.setSketchMoveCoordinate("5 mm", axis: 0)
            document.previewSketchMove()
            await document.waitUntilIdle()
            XCTAssertFalse(document.canApplySketchMove)
            XCTAssertTrue(document.error?.localizedCaseInsensitiveContains(hint) == true, document.error ?? "No move error")
            XCTAssertEqual(document.sketch?.draft, draft); XCTAssertEqual(document.part.package.manifest, baseline)
            XCTAssertFalse(document.canUndo)
            document.cancelCommand()
            XCTAssertNil(document.sketchMove); XCTAssertEqual(document.sketch?.draft, draft)
        }
        await rejected([connected.id], hint: "select")
        await rejected([anchored.id, connected.id], hint: "origin")
    }

    @MainActor func testSketchOutlinePreviewsAClosedWallAndRejectsStaleOrCollapsedInput() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(30, 20))
        let boundary = try XCTUnwrap(draft.entities.first?.id)
        let sketch = Feature.sketch(draft), extrude = Feature.extrude(sketch.id, distance: 8)
        try await append([sketch, extrude], to: history)
        let original = try firstBody(in: history), document = try makeDocument()
        var package = history.current.package
        package.manifest.setParameters([.init(name: "wall_width", kind: .length, formula: try ParameterFormula("2 mm", unit: .mm))])
        await document.openCopy(package).value
        defer { document.cancelOperations() }
        document.editFeature(sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(.init(boundary, .entity), additive: false)
        XCTAssertEqual(CommandSearch.Command.matching("offset outline", in: document).first, .sketchOutline)
        document.beginSketchOutline()
        XCTAssertEqual(document.sketchOutline?.boundary, boundary)
        XCTAssertEqual(document.sketchOutline?.linked, true); XCTAssertTrue(document.sketchPreviewIsQueued)
        XCTAssertFalse(document.canApplySketchOutline)
        let previous = try await waitForObservation("automatic Offset Outline produces the default wall", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }
        XCTAssertEqual(previous.rebuiltBodyCount, 1); XCTAssertEqual(previous.source.count, 4)
        XCTAssertEqual(document.sketch?.draft, before)
        document.setSketchOutlineDistance("11 mm")
        XCTAssertFalse(document.canApplySketchOutline)
        XCTAssertEqual(document.sketchOutline?.preview?.session.draft, previous.session.draft)
        document.applySketchOutline()
        XCTAssertEqual(document.sketch?.draft, before)
        _ = try await waitForObservation("automatic Offset Outline rejects a collapsed wall", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertFalse(document.canApplySketchOutline); XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketchOutline?.preview?.created, previous.created)
        XCTAssertEqual(document.sketchOutline?.preview?.session.draft, previous.session.draft)
        let otherSeed = try XCTUnwrap(before.entities.first { $0.id != boundary })
        document.setSketchOutlineBoundary(otherSeed.id)
        XCTAssertNil(document.sketchOutline?.preview)
        document.cancelCommand()
        XCTAssertNil(document.sketchOutline); XCTAssertFalse(document.canUndo)
        document.beginSketchOutline()
        document.setSketchOutlineDistance("wall_width")
        document.previewSketchOutline()
        await document.waitUntilIdle()
        let copies = try XCTUnwrap(document.sketchOutline?.preview?.created)
        XCTAssertEqual(copies.count, 4)
        document.applySketchOutline()
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(Set(document.sketch?.draft.entities.map(\.id) ?? []).subtracting(before.entities.map(\.id)), copies)
        let link = try XCTUnwrap(document.sketch?.draft.outlineOffsets.first)
        XCTAssertEqual(Set(link.outputIDs), copies)
        XCTAssertEqual(document.sketch?.dimensionFormulas[.outlineOffset(link.id)]?.text, "wall_width")
        document.editSketchOutline(link.id)
        XCTAssertEqual(document.sketchOutline?.distance, "wall_width"); XCTAssertTrue(document.sketchPreviewIsQueued)
        document.setSketchOutlineDistance("wall_width + 1 mm")
        let proposedLink = try await waitForObservation("automatic Offset Outline checks the edited link", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }
        document.setSketchOutlineDistance("11 mm")
        document.previewSketchOutline()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchOutline)
        XCTAssertEqual(document.sketchOutline?.preview?.session.draft, proposedLink.session.draft)
        XCTAssertEqual(document.sketch?.draft.outlineOffsets.first, link)
        document.setSketchOutlineDistance("wall_width + 1 mm")
        document.previewSketchOutline()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchOutline, document.error ?? "")
        document.applySketchOutline()
        let edited = try XCTUnwrap(document.sketch?.draft.outlineOffsets.first)
        XCTAssertEqual(edited.outputIDs, link.outputIDs); XCTAssertEqual(edited.distance, 3)
        let linkedDraft = try XCTUnwrap(document.sketch?.draft)
        document.makeSketchOutlineIndependent(link.id)
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.draft.outlineOffsets, [])
        XCTAssertNil(document.sketch?.dimensionFormulas[.outlineOffset(link.id)])
        XCTAssertEqual(document.sketch?.draft.entities, linkedDraft.entities)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, linkedDraft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[.outlineOffset(link.id)]?.text, "wall_width + 1 mm")
        await document.finishSketchAndWait()
        let body = try document.firstBody()
        XCTAssertEqual(body.version, original.version)
        let wallVolume = Double((600 - 24 * 14) * 8)
        XCTAssertEqual(body.scene.properties.volume, wallVolume, accuracy: 1e-7)
        try await reopenSaved(document, named: "Automatic Outline.maccad")
        let reopened = try document.firstBody()
        XCTAssertEqual(reopened.version, original.version)
        XCTAssertEqual(reopened.scene.properties.volume, wallVolume, accuracy: 1e-7)
        XCTAssertEqual(document.part.sketches[sketch.id]?.solution.sketch.outlineOffsets.first, edited)
    }

    @MainActor func testAutomaticSketchOutlineSupersedesABlockedWorkerAndAppliesOnlyLatestPreview() async throws {
        let history = makeHistory(), gate = QualificationGate(resources: testResources, holdTimeout: .seconds(15))
        let draft = try SketchDraft.rectangle(.zero, Point2(30, 20)), boundary = try XCTUnwrap(draft.entities.first?.id)
        let sketch = Feature.sketch(draft), extrude = Feature.extrude(sketch.id, distance: 8)
        try await append([sketch, extrude], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        document.editFeature(sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        document.sketchTools.select(.init(boundary, .entity), additive: false)
        document.beginSketchOutline()
        let previous = try await waitForObservation("initial Offset Outline preview", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }
        XCTAssertEqual(previous.session.draft.outlineOffsets.first?.distance, 2)
        XCTAssertTrue(document.canShowSketchSolidPreview)
        document.camera.angles = Camera.Orientation.top.angles
        let returnCamera = document.camera, selection = document.sketchTools.selection
        document.toggleSketchSolidPreview()
        XCTAssertTrue(document.isShowingSketchSolidPreview); XCTAssertTrue(document.sketchSolidPreviewIsCurrent)
        XCTAssertFalse(document.showsSketchCanvas); XCTAssertNotEqual(document.camera, returnCamera)
        XCTAssertEqual(document.visibleGeometry.count, 1)
        let firstPreviewBody = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(firstPreviewBody.scene.properties.volume, 1_472, accuracy: 1e-7)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 4_800, accuracy: 1e-7)

        gate.arm()
        document.setSketchOutlineDistance("4 mm")
        _ = try await waitForObservation("obsolete Offset Outline reaches the OCCT worker", timeout: .seconds(5)) {
            gate.isEntered && document.isWorking ? true : nil
        }
        XCTAssertTrue(gate.geometry.isWorkerBusy); XCTAssertTrue(document.canChangeAutomaticSketchPreviewInputs)
        document.setSketchOutlineDistance("5 mm")
        document.setSketchOutlineDistance("3 mm")
        XCTAssertEqual(document.sketchOutline?.distance, "3 mm"); XCTAssertTrue(document.sketchPreviewIsQueued)
        XCTAssertFalse(document.canApplySketchOutline); XCTAssertTrue(document.isShowingSketchSolidPreview)
        XCTAssertFalse(document.sketchSolidPreviewIsCurrent)
        XCTAssertTrue(document.visibleGeometry.first?.scene.solid === firstPreviewBody.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 1_472, accuracy: 1e-7)
        XCTAssertEqual(document.sketchOutline?.preview?.session.draft, previous.session.draft)
        document.applySketchOutline()
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertEqual(document.part.package.manifest, baseline)
        _ = try await waitForObservation("latest Offset Outline request starts while OCCT is held", timeout: .seconds(5)) {
            document.isWorking && !document.sketchPreviewIsQueued ? true : nil
        }
        XCTAssertTrue(gate.geometry.isWorkerBusy)
        gate.signal()
        let accepted = try await waitForObservation("first applicable Offset Outline after supersession", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }
        XCTAssertEqual(accepted.session.draft.outlineOffsets.first?.distance, 3)
        XCTAssertEqual(accepted.rebuiltBodyCount, 1); XCTAssertTrue(document.isShowingSketchSolidPreview)
        XCTAssertTrue(document.sketchSolidPreviewIsCurrent)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 2_112, accuracy: 1e-7)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 4_800, accuracy: 1e-7)
        document.cancelCommand()
        XCTAssertFalse(document.isShowingSketchSolidPreview); XCTAssertTrue(document.showsSketchCanvas)
        XCTAssertEqual(document.camera, returnCamera); XCTAssertEqual(document.sketchTools.selection, selection)
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertEqual(document.part.package.manifest, baseline)
        document.applySketchOutline()
        XCTAssertEqual(document.sketch?.draft, accepted.session.draft)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testAutomaticSketchOutlineTimeoutRetainsPreviewAndAllowsManualRetry() async throws {
        let history = makeHistory(), gate = QualificationGate(resources: testResources, holdTimeout: .seconds(15))
        let draft = try SketchDraft.rectangle(.zero, Point2(30, 20)), boundary = try XCTUnwrap(draft.entities.first?.id)
        let sketch = Feature.sketch(draft), extrude = Feature.extrude(sketch.id, distance: 8)
        try await append([sketch, extrude], to: history)
        let document = SceneDocument(geometry: gate.geometry, recoveryRoot: try temporaryFolder(), automaticSketchPreviewTimeout: .seconds(2))
        defer { gate.signal(); document.cancelOperations() }
        await document.openCopy(history.current.package).value
        document.editFeature(sketch.id)
        let before = try XCTUnwrap(document.sketch?.draft), baseline = document.part.package.manifest
        document.sketchTools.select(.init(boundary, .entity), additive: false)
        document.beginSketchOutline()
        let previous = try await waitForObservation("initial Offset Outline preview before timeout", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }

        gate.arm()
        document.setSketchOutlineDistance("3 mm")
        _ = try await waitForObservation("Offset Outline reaches the blocked OCCT worker", timeout: .seconds(5)) {
            gate.isEntered && document.isWorking ? true : nil
        }
        let message = try await waitForObservation("Offset Outline times out while OCCT is held", timeout: .seconds(5)) {
            document.isWorking ? nil : document.error
        }
        XCTAssertTrue(gate.geometry.isWorkerBusy)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("timed out"), message)
        XCTAssertTrue(document.canPreviewSketchOutline); XCTAssertFalse(document.canApplySketchOutline)
        XCTAssertFalse(document.sketchPreviewIsQueued)
        XCTAssertEqual(document.sketchOutline?.preview?.session.draft, previous.session.draft)
        XCTAssertEqual(document.sketch?.draft, before); XCTAssertEqual(document.part.package.manifest, baseline)

        gate.signal()
        document.previewSketchOutline()
        XCTAssertTrue(document.isWorking)
        let retried = try await waitForObservation("manual Offset Outline retry accepts the exact input", timeout: .seconds(5)) {
            document.canApplySketchOutline ? document.sketchOutline?.preview : nil
        }
        XCTAssertEqual(retried.session.draft.outlineOffsets.first?.distance, 3); XCTAssertNil(document.error)
        document.cancelCommand()
        XCTAssertNil(document.sketchOutline); XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testLinkedSketchMirrorReplaysNamedAxisAndSourceIntoOneThroughCut() async throws {
        let history = makeHistory(), outline = try Feature.rectSketch(.zero, Point2(60, 40), name: "Plate Outline")
        let stock = Feature.extrude(outline.id, distance: 10, name: "Stock Plate")
        try await append([outline, stock], to: history)
        let target = try firstBody(in: history).version, seedCenter = Point2(12, 15)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2.5)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius })
        let start = Point2(30, 0), end = Point2(30, 40), axis = SketchEntity(.line(start, end), construction: true)
        let anchor = SketchConstraint(.fixPoint, [SketchRef(axis.id, .start)], .point(start))
        let secondAnchor = SketchConstraint(.fixPoint, [SketchRef(axis.id, .end)], .point(end))
        source.entities.append(axis)
        source.constraints += [anchor, secondAnchor]
        let link = try SketchMirrorLink(sourceIDs: [seed], axisID: axis.id), copyID = try XCTUnwrap(link.outputIDs.first)
        let bindings: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("seed_radius", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(anchor.id, 0)), formula: .init("symmetry_x", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(secondAnchor.id, 0)), formula: .init("symmetry_x", unit: .mm))
        ]
        let linked = try source.settingSketchMirror(link)
        let layout = Feature.sketch(linked, name: "Symmetric Cut Layout", expressions: bindings)
        let cut = Feature.extrude(layout.id, distance: 10, mode: .cut, extent: .throughAll, extraInputs: [.target(target)], name: "Symmetric Through Cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)
        func parameters(axisX: Double, radius: Double) throws -> [DocumentParameter] {
            try [.init(name: "symmetry_x", kind: .length, formula: .init("\(axisX) mm", unit: .mm)),
                .init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))
            ]
        }
        func check(_ part: PartEvaluation, axisX: Double, radius: Double, wallKeys: [String]? = nil) async throws -> [String] {
            assertValid(part, layout.id, cut.id)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let solved = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(solved.sketch.constraints.count, source.constraints.count)
            XCTAssertEqual(solved.sketch.mirrorLinks, [link])
            let body = try XCTUnwrap(part.versions[resultVersion])
            assertSolid(body.scene.properties, volume: 24_000 - 2 * .pi * radius * radius * 10, volumeAccuracy: 1e-6)
            let mesh = body.scene.mesh
            let topRims = mesh.circularEdges.filter { abs(mesh.worldPoint($0.center).z - 10) < 1e-8 }
            XCTAssertEqual(topRims.count, 2)
            let centers = [seedCenter, Point2(2 * axisX - seedCenter.x, seedCenter.y)]
            let walls = Set(mesh.faceKeys).subtracting(mesh.planarFaceKeys)
            XCTAssertEqual(walls.count, 2)
            var matchingWalls: [String] = []
            for (index, id) in [seed, copyID].enumerated() {
                let center = centers[index]
                let circle = try XCTUnwrap(solved.sketch.entities.first { $0.id == id })
                guard case .circle(let actual, let r) = circle.curve else { throw SketchError.invalid("Expected an analytic circle.") }
                assertDistance(actual, center, accuracy: 1e-8)
                XCTAssertEqual(r, radius, accuracy: 1e-8)
                let top = SIMD3(center.x, center.y, 10)
                let rim = try XCTUnwrap(topRims.first { simd_distance(mesh.worldPoint($0.center), top) < 1e-8 })
                XCTAssertEqual(rim.radius, radius, accuracy: 1e-8)
                let expectedWall = SIMD3(center.x, center.y, 5)
                var found: String?
                for ordinal in walls {
                    let key = try XCTUnwrap(mesh.faceReferences[ordinal])
                    let (area, centroid) = try await geometry.measure(body.scene.solid, key: key, kind: .area)
                    if simd_distance(centroid, expectedWall) < 1e-7 {
                        XCTAssertEqual(area, 2 * .pi * radius * 10, accuracy: 1e-6)
                        found = key
                        break
                    }
                }
                let key = try XCTUnwrap(found)
                if let wallKeys {
                    let (_, centroid) = try await geometry.measure(body.scene.solid, key: wallKeys[index], kind: .area)
                    assertDistance(centroid, expectedWall, accuracy: 1e-7)
                }
                matchingWalls.append(key)
            }
            return matchingWalls
        }
        var package = history.current.package
        package.manifest.setParameters(try parameters(axisX: 30, radius: 2.5))
        package.manifest.features += [layout, cut]
        try history.commit(try await history.prepare(package, editing: cut.id))
        let wallKeys = try await check(history.current, axisX: 30, radius: 2.5)
        package = history.current.package
        package.manifest.setParameters(try parameters(axisX: 32, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        _ = try await check(history.current, axisX: 32, radius: 3, wallKeys: wallKeys)
        history.undo()
        _ = try await check(history.current, axisX: 30, radius: 2.5, wallKeys: wallKeys)
        history.redo()
        _ = try await check(history.current, axisX: 32, radius: 3, wallKeys: wallKeys)
        let accepted = history.current.package.manifest
        package = history.current.package
        package.manifest.setParameters(try parameters(axisX: seedCenter.x, radius: 3))
        do {
            _ = try await history.prepare(package, editing: layout.id)
            XCTFail("A linked reflection coincident with its seed should be rejected.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("coincide"), error.localizedDescription) }
        XCTAssertEqual(history.current.package.manifest, accepted)
        let file = try temporaryFolder().appendingPathComponent("Linked Mirror.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        _ = try await check(reopened, axisX: 32, radius: 3, wallKeys: wallKeys)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, try capturedTestExpressions(bindings, in: reopened.package.manifest))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file.appendingPathComponent("manifest.json")))
                                 as? [String: Any])
        var features = try XCTUnwrap(json["features"] as? [[String: Any]])
        var savedParameters = try XCTUnwrap(features[2]["parameters"] as? [String: Any])
        var links = try XCTUnwrap(savedParameters["mirrorLinks"] as? [[String: Any]])
        XCTAssertEqual(links.first?["id"] as? String, link.id.description)
        XCTAssertEqual(links.first?["sourceIDs"] as? [String], [seed.description])
        XCTAssertEqual(links.first?["axisID"] as? String, axis.id.description)
        XCTAssertEqual((savedParameters["entities"] as? [Any])?.count, 2)
        links[0]["axisID"] = seed.description
        savedParameters["mirrorLinks"] = links
        features[2]["parameters"] = savedParameters
        var malformed = json
        malformed["features"] = features
        XCTAssertThrowsError(try JSONDecoder().decode(PartManifest.self, from: JSONSerialization.data(withJSONObject: malformed)))
    }

    func testLinkedSketchMirrorReflectsExactLinesArcsAndSplinesWithoutAddingDegreesOfFreedom() throws {
        let axis = SketchEntity(.line(Point2(2, -4), Point2(12, 6)), construction: true)
        let line = SketchEntity(.line(Point2(0, 10), Point2(4, 11)))
        let arc = SketchEntity(.arc(center: Point2(1, 8), radius: 2, startAngle: .pi / 6, sweep: -.pi / 5))
        let spline = SketchEntity(.spline(start: Point2(0, 13), control1: Point2(1, 14),
                                          control2: Point2(3, 12), end: Point2(4, 15)), construction: true)
        let curves = [line, arc, spline], source = SketchDraft(entities: [axis] + curves)
        let link = try SketchMirrorLink(sourceIDs: curves.map(\.id), axisID: axis.id), solver = SketchSolver()
        let linked = try solver.solve(source.settingSketchMirror(link))
        XCTAssertTrue(linked.status.accepted)
        XCTAssertEqual(linked.degreesOfFreedom, try solver.solve(source).degreesOfFreedom)
        XCTAssertEqual(linked.sketch.entities.count, 7)
        XCTAssertEqual(linked.sketch.linkedMirrorEntities, link.outputIDs)
        for entity in curves {
            let id = try XCTUnwrap(link.outputID(sourceID: entity.id))
            let copy = try XCTUnwrap(linked.sketch.entities.first { $0.id == id })
            XCTAssertEqual(copy.curve.kind, entity.curve.kind); XCTAssertEqual(copy.construction, entity.construction)
            for role: SketchRef.Role in [.center, .start, .end, .control1, .control2] {
                guard let point = entity.curve.point(role) else { continue }
                let actual = try XCTUnwrap(copy.curve.point(role))
                assertDistance(actual, Point2(point.y + 6, point.x - 6), accuracy: 1e-8)
            }
            if case .arc(_, let radius, _, let sweep) = copy.curve {
                XCTAssertEqual(radius, 2); XCTAssertEqual(sweep, .pi / 5, accuracy: 1e-12)
            }
        }
    }

    func testLinkedSketchMirrorSharesPatternReplayAndSupportsDeletionAndDetachment() throws {
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(12, 0), radius: 2)
        let start = Point2(0, -8), end = Point2(0, 8), axis = SketchEntity(.line(start, end), construction: true)
        source.entities.append(axis)
        source.constraints += [SketchConstraint(.fixPoint, [SketchRef(axis.id, .start)], .point(start)),
                               SketchConstraint(.fixPoint, [SketchRef(axis.id, .end)], .point(end))]
        let mirror = try SketchMirrorLink(sourceIDs: [seed], axisID: axis.id)
        let columns = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 12, rowSpacing: 0)
        let mixed = try source.settingRectangularPattern(columns).settingSketchMirror(mirror), solver = SketchSolver()
        let linked = try solver.solve(mixed)
        XCTAssertEqual(linked.degreesOfFreedom, 0); XCTAssertEqual(linked.sketch.entities.count, 4)
        XCTAssertEqual(linked.sketch.linkedGeneratedEntities, columns.outputIDs.union(mirror.outputIDs))
        let patternCopy = try XCTUnwrap(columns.outputIDs.first)
        let nested = try SketchMirrorLink(sourceIDs: [patternCopy], axisID: axis.id)
        XCTAssertThrowsError(try mixed.settingSketchMirror(nested))
        let copy = try XCTUnwrap(mirror.outputIDs.first)
        var withoutAxis = linked.sketch
        let removal = withoutAxis.delete([axis.id])
        XCTAssertEqual(removal.entityIDs, [axis.id, copy]); XCTAssertEqual(removal.mirrorIDs, [mirror.id])
        XCTAssertTrue(withoutAxis.mirrorLinks.isEmpty); XCTAssertEqual(withoutAxis.rectangularPatterns, [columns])
        var withoutSeed = linked.sketch
        let dependentCopies = withoutSeed.delete([seed])
        XCTAssertEqual(dependentCopies.entityIDs, [seed, patternCopy, copy])
        XCTAssertEqual(dependentCopies.patternIDs, [columns.id])
        XCTAssertEqual(dependentCopies.mirrorIDs, [mirror.id]); XCTAssertEqual(withoutSeed.entities, [axis])
        var detached = linked.sketch
        detached.makeSketchMirrorIndependent(mirror.id)
        let independent = try solver.solve(detached)
        XCTAssertEqual(independent.degreesOfFreedom, 3)
        XCTAssertEqual(independent.sketch.entities, linked.sketch.entities)
        XCTAssertTrue(independent.sketch.mirrorLinks.isEmpty)
        XCTAssertEqual(independent.sketch.linkedGeneratedEntities, columns.outputIDs)
    }

    @MainActor func testLinkedSketchMirrorKeepsLastValidPreviewAndUndoRestoresItsLink() async throws {
        let document = try makeDocument()
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(12, 0), radius: 2)
        let axis = SketchEntity(.line(Point2(0, -8), Point2(0, 8)), construction: true)
        let coincidentAxis = SketchEntity(.line(Point2(12, -8), Point2(12, 8)), construction: true)
        source.entities += [axis, coincidentAxis]
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(SketchRef(seed, .entity), additive: false)
        document.beginSketchMirror()
        document.setSketchMirrorLinked(true)
        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMirror, document.error ?? "Expected a linked mirror preview.")
        let valid = try XCTUnwrap(document.sketchMirror?.preview?.session.draft)
        let link = try XCTUnwrap(valid.mirrorLinks.first)
        document.chooseSketchMirrorAxis(coincidentAxis.id)
        document.previewSketchMirror()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchMirror); XCTAssertEqual(document.sketchMirror?.previewIsCurrent, false)
        XCTAssertEqual(document.sketchMirror?.preview?.session.draft, valid)
        XCTAssertTrue(document.error?.contains("coincide") == true)
        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMirror, document.error ?? "Expected the corrected linked mirror preview.")
        document.applySketchMirror()
        let applied = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(applied.mirrorLinks, [link])
        document.undo()
        XCTAssertEqual(document.sketch?.draft.mirrorLinks, [])
        document.redo()
        XCTAssertEqual(document.sketch?.draft, applied)
        document.editSketchMirror(link.id)
        document.cancelCommand()
        XCTAssertNil(document.sketchMirror); XCTAssertEqual(document.sketch?.draft, applied)
        document.cancelSketchEditing()
    }

    func testRectangularSketchPatternGridAnglePreservesSignedSpacingAndOrientation() throws {
        let edge = SketchEntity(.line(Point2(7, 7), Point2(11, 7)))
        let arc = SketchEntity(.arc(center: Point2(11, 8), radius: 1, startAngle: -.pi / 2, sweep: .pi))
        let anchor = SketchEntity(.point(Point2(7, 8)), construction: true)
        let draft = SketchDraft(entities: [edge, arc, anchor]), id = CADID()
        func pattern(_ angle: Double) throws -> SketchRectangularPattern {
            try SketchRectangularPattern(id: id, sourceIDs: draft.entities.map(\.id), columns: 3, rows: 2,
                                         columnSpacing: -10, rowSpacing: 5, angle: angle)
        }
        let base = try pattern(0), rotated = try pattern(atan2(4.0, 3.0))
        let first = try draft.settingRectangularPattern(base), result = try first.settingRectangularPattern(rotated)
        XCTAssertEqual(base.activeOutputIDs, rotated.activeOutputIDs)
        XCTAssertEqual(result.entities.prefix(3).map(\.curve), draft.entities.map(\.curve))
        // The columns advance by (−6, −8), rows by (−4, 3).
        let delta = Point2(-16, -13)
        assertDistance(rotated.offset(row: 1, column: 2), delta, accuracy: 1e-10)
        let copyID = try XCTUnwrap(rotated.outputID(sourceID: arc.id, row: 1, column: 2))
        let copy = try XCTUnwrap(result.entities.first { $0.id == copyID })
        guard case .arc(let center, let radius, let start, let sweep) = copy.curve else { return XCTFail("Missing arc.") }
        assertDistance(center, Point2(11, 8) + delta, accuracy: 1e-10)
        XCTAssertEqual(radius, 1); XCTAssertEqual(start, -.pi / 2)
        XCTAssertEqual(sweep, .pi)
        let quarter = try pattern(-.pi / 2), turned = try result.settingRectangularPattern(quarter)
        for source in draft.entities {
            let output = try XCTUnwrap(base.outputID(sourceID: source.id, row: 1, column: 1))
            let moved = try XCTUnwrap(turned.entities.first { $0.id == output })
            XCTAssertEqual(moved.curve, source.curve.translated(by: Point2(5, 10)))
            XCTAssertEqual(moved.construction, source.construction)
        }
        for angle in [-2 * Double.pi, 2 * Double.pi] {
            XCTAssertEqual(try first.settingRectangularPattern(pattern(angle)).entities, first.entities)
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder(), legacy = try encoder.encode(base)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("angle"))
        XCTAssertEqual(try decoder.decode(SketchRectangularPattern.self, from: legacy), base)
        XCTAssertEqual(try decoder.decode(SketchRectangularPattern.self, from: encoder.encode(rotated)), rotated)
        for angle in [-7.0, 7, .infinity, .nan] { XCTAssertThrowsError(try pattern(angle)) }
        var conflict = first
        conflict.entities.append(SketchEntity(edge.curve.translated(by: Point2(0, 10))))
        XCTAssertThrowsError(try conflict.settingRectangularPattern(quarter)) { error in
            XCTAssertTrue(error.localizedDescription.contains("column 2, row 1"))
        }
        XCTAssertEqual(conflict.rectangularPatterns, [base])
    }

    @MainActor func testRectangularSketchPatternGridAngleSurvivesZeroAndNativeInsertion() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 60), thickness: 5)
        func parameter(_ angle: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "grid_turn", kind: .angle, formula: .init("\(angle) deg", unit: .mm))
        }
        try await setParameters([parameter(90)], in: history)
        var draft = SketchDraft()
        let seed = try draft.positionedCircle(center: Point2(15, 15), radius: 2)
        let fixed = try draft.positionedCircle(center: Point2(45, 45), radius: 2)
        let driven = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 10, rowSpacing: 0)
        let literal = try SketchRectangularPattern(sourceIDs: [fixed], columns: 2, rows: 1, columnSpacing: 10,
                                                   rowSpacing: 0, angle: -.pi / 2)
        let field = ModelInputError.Field.sketchDimension(.pattern(driven.id, .gridAngle))
        let sketch = try Feature.sketch(draft.settingRectangularPatterns([driven, literal]),
                                        expressions: [.init(field: field, formula: .init("grid_turn", unit: .mm))])
        let cut = Feature.extrude(sketch.id, distance: 5, mode: .cut, extent: .throughAll, extraInputs: [.target(stock.version)])
        try await append([sketch, cut], to: history)
        func check(_ part: PartEvaluation, layout: CADID, copies: [CADID], first: Point2) throws {
            let solved = try XCTUnwrap(part.sketches[layout]).solution
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.sketch.rectangularPatterns.flatMap(\.activeOutputIDs), copies)
            for (id, expected) in zip(copies, [first, Point2(45, 35)]) {
                guard case .circle(let center, _)? = solved.sketch.entities.first(where: { $0.id == id })?.curve else {
                    return XCTFail("Missing a linked circle.")
                }
                assertDistance(center, expected, accuracy: 1e-8)
            }
            let body = try firstBody(in: part)
            XCTAssertEqual(body.scene.properties.volume, 18_000 - 80 * .pi, accuracy: 1e-6)
        }
        let ids = driven.activeOutputIDs + literal.activeOutputIDs
        try check(history.current, layout: sketch.id, copies: ids, first: Point2(15, 25))
        try await setParameters([parameter(0)], in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Turned grid.maccad")
        try check(saved, layout: sketch.id, copies: ids, first: Point2(25, 15))
        let destination = makeHistory()
        try destination.commit(await destination.prepareNativeInsertion(saved, selection: .all))
        let inserted = try XCTUnwrap(destination.current.package.manifest.features.first { !$0.expressions.isEmpty })
        guard case .sketch(let layout) = inserted.parameters else { return XCTFail("Lost grid formula.") }
        let grid = try XCTUnwrap(layout.rectangularPatterns.first)
        XCTAssertEqual(inserted.expressions.first?.field, .sketchDimension(.pattern(grid.id, .gridAngle)))
        XCTAssertNotEqual(grid.id, driven.id)
        let copiedIDs = layout.rectangularPatterns.flatMap(\.activeOutputIDs)
        XCTAssertEqual(copiedIDs.count, 2); XCTAssertTrue(Set(ids).isDisjoint(with: copiedIDs))
        try await setParameters([parameter(-90)], in: destination, checkDownstream: true)
        try check(destination.current, layout: inserted.id, copies: copiedIDs, first: Point2(15, 5))
    }

    @MainActor func testRectangularSketchPatternReplaysNamedCountsAndSpacingIntoOneThroughCut() async throws {
        let history = makeHistory(), outline = try Feature.rectSketch(.zero, Point2(60, 40), name: "Stock outline")
        let stock = Feature.extrude(outline.id, distance: 10, name: "Stock")
        try await append([outline, stock], to: history)
        let target = try firstBody(in: history).version, seedCenter = Point2(35, 27), rowStep = -14.0
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(seed, .entity)] })
        let pattern = try SketchRectangularPattern(sourceIDs: [seed], columns: 3, rows: 2, columnSpacing: -14, rowSpacing: rowStep)
        let patterned = try source.settingRectangularPattern(pattern)
        let bindings: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("seed_radius", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .columns)), formula: .init("grid_columns", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .columnSpacing)), formula: .init("grid_step", unit: .mm))
        ]
        let layout = Feature.sketch(patterned, name: "Grid layout", expressions: bindings)
        let cut = Feature.extrude(layout.id, distance: 10, mode: .cut, extent: .throughAll, extraInputs: [.target(target)], name: "Grid cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)
        var package = history.current.package
        func parameters(columns: String, pitch: Double, radius: Double) throws -> [DocumentParameter] {
            try [.init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                .init(name: "grid_columns", kind: .number, formula: .init(columns, unit: .mm)),
                .init(name: "grid_step", kind: .length, formula: .init("\(pitch) mm", unit: .mm))
            ]
        }
        package.manifest.setParameters(try parameters(columns: "3", pitch: -14, radius: 2))
        package.manifest.features += [layout, cut]
        try history.commit(try await history.prepare(package, editing: cut.id))
        func check(_ part: PartEvaluation, columns: Int, pitch: Double, radius: Double) throws {
            assertValid(part, layout.id, cut.id)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let result = try XCTUnwrap(part.versions[resultVersion])
            let expectedVolume = 24_000 - Double(2 * columns) * .pi * radius * radius * 10
            XCTAssertEqual(result.scene.properties.volume, expectedVolume, accuracy: 1e-6)
            let sketch = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(sketch.degreesOfFreedom, 0); XCTAssertEqual(sketch.sketch.entities.count, 2 * columns)
            let activePattern = try XCTUnwrap(sketch.sketch.rectangularPatterns.first)
            XCTAssertEqual(activePattern.id, pattern.id); XCTAssertEqual(activePattern.columns, columns)
            XCTAssertEqual(activePattern.columnSpacing, pitch)
            let entities = Dictionary(uniqueKeysWithValues: sketch.sketch.entities.map { ($0.id, $0.curve) })
            for row in 0..<2 {
                for column in 0..<columns {
                    let id = row == 0 && column == 0 ? seed
                        : try XCTUnwrap(pattern.outputID(sourceID: seed, row: row, column: column))
                    let curve = try XCTUnwrap(entities[id])
                    guard case .circle(let center, let solvedRadius) = curve else {
                        return XCTFail("Expected an analytic circle for every grid position.")
                    }
                    XCTAssertEqual(center.x, seedCenter.x + Double(column) * pitch, accuracy: 1e-8)
                    XCTAssertEqual(center.y, seedCenter.y + Double(row) * rowStep, accuracy: 1e-8)
                    XCTAssertEqual(solvedRadius, radius, accuracy: 1e-8)
                }
            }
        }
        try check(history.current, columns: 3, pitch: -14, radius: 2)
        package = history.current.package
        package.manifest.setParameters(try parameters(columns: "2", pitch: -12, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        try check(history.current, columns: 2, pitch: -12, radius: 3)
        package = history.current.package
        package.manifest.setParameters(try parameters(columns: "0.3 mm / 0.1 mm", pitch: -10, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        try check(history.current, columns: 3, pitch: -10, radius: 3)
        history.undo()
        try check(history.current, columns: 2, pitch: -12, radius: 3)
        history.redo()
        try check(history.current, columns: 3, pitch: -10, radius: 3)
        let beforeRejectedEdit = history.current.package.manifest
        package = history.current.package
        package.manifest.setParameters(try parameters(columns: "2.5", pitch: -10, radius: 3))
        try await assertFailure(SketchError.self, "A fractional sketch pattern count should be rejected.") {
            _ = try await history.prepare(package, editing: layout.id)
        } verify: { error in XCTAssertTrue(error.localizedDescription.contains("Grid layout")); XCTAssertTrue(error.localizedDescription.contains("whole number")) }
        XCTAssertEqual(history.current.package.manifest, beforeRejectedEdit)
        let file = try temporaryFolder().appendingPathComponent("Editable Sketch Grid.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try check(reopened, columns: 3, pitch: -10, radius: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, try capturedTestExpressions(bindings, in: reopened.package.manifest))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file.appendingPathComponent("manifest.json")))
        let manifest = try XCTUnwrap(json as? [String: Any])
        let features = try XCTUnwrap(manifest["features"] as? [[String: Any]])
        let parameters = try XCTUnwrap(features[2]["parameters"] as? [String: Any])
        let links = try XCTUnwrap(parameters["rectangularPatterns"] as? [[String: Any]])
        XCTAssertEqual(links.first?["id"] as? String, pattern.id.description)
        XCTAssertEqual(links.first?["sourceIDs"] as? [String], [seed.description])
        XCTAssertEqual(links.first?["columns"] as? Int, 3)
        XCTAssertEqual(links.first?["columnSpacing"] as? Double, -10)
    }

    func testRectangularSketchPatternFollowsSolvedOutlinesWithoutAddingDegreesOfFreedom() throws {
        let authoredCircle = Point2(0, 0)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: authoredCircle, radius: 5)
        let construction = SketchEntity(.spline(start: Point2(0, 8), control1: Point2(1, 7),
                                                control2: Point2(3, 9), end: Point2(4, 8)), construction: true)
        source.entities.append(construction)
        let offset = try source.linkedOffsetOutline(from: seed, distance: 2, outward: false).draft
        let outline = try XCTUnwrap(offset.outlineOffsets.first), inset = try XCTUnwrap(outline.outputIDs.first)
        let crossing = try SketchRectangularPattern(sourceIDs: [inset], columns: 2, rows: 1, columnSpacing: 4, rowSpacing: 0)
        XCTAssertThrowsError(try offset.settingRectangularPattern(crossing)) { error in
            XCTAssertTrue(error.localizedDescription.contains("linked offset outline"))
        }
        let pattern = try SketchRectangularPattern(sourceIDs: [inset, construction.id], columns: 2, rows: 1,
                                                   columnSpacing: -10, rowSpacing: 0)
        var draft = try offset.settingRectangularPattern(pattern)
        let solver = SketchSolver(), baseline = try solver.solve(offset), solved = try solver.solve(draft)
        XCTAssertTrue(solved.status.accepted); XCTAssertEqual(solved.degreesOfFreedom, baseline.degreesOfFreedom)
        let circleCopy = try XCTUnwrap(pattern.outputID(sourceID: inset, row: 0, column: 1))
        let splineCopy = try XCTUnwrap(pattern.outputID(sourceID: construction.id, row: 0, column: 1))
        XCTAssertEqual(solved.sketch.linkedPatternEntities, [circleCopy, splineCopy])
        let copiedSpline = try XCTUnwrap(solved.sketch.entities.first { $0.id == splineCopy })
        XCTAssertTrue(copiedSpline.construction)
        XCTAssertEqual(copiedSpline.curve, construction.curve.translated(by: Point2(-10, 0)))
        XCTAssertTrue(solved.sketch.constraintChoices(for: [.init(circleCopy, .entity)]).isEmpty)
        let radiusIndex = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .radius && $0.refs.first?.entityId == seed })
        draft.constraints[radiusIndex].value = .scalar(6)
        let changed = try solver.solve(draft)
        guard case .circle(let center, let radius)? = changed.sketch.entities.first(where: { $0.id == circleCopy })?.curve else {
            return XCTFail("Expected the same derived circle to follow the revised offset.")
        }
        XCTAssertEqual(center.x, -10, accuracy: 1e-8); XCTAssertEqual(center.y, 0, accuracy: 1e-8)
        XCTAssertEqual(radius, 4, accuracy: 1e-8); XCTAssertEqual(changed.degreesOfFreedom, baseline.degreesOfFreedom)
        var removingOutput = changed.sketch
        let removal = removingOutput.delete([circleCopy])
        XCTAssertEqual(removal.patternIDs, [pattern.id]); XCTAssertEqual(removal.entityIDs, [circleCopy, splineCopy])
        XCTAssertEqual(removingOutput.outlineOffsets, [outline])
        XCTAssertTrue(removingOutput.rectangularPatterns.isEmpty)
        var removingSource = changed.sketch
        let cascade = removingSource.delete([seed])
        XCTAssertEqual(cascade.patternIDs, [pattern.id]); XCTAssertEqual(cascade.outlineIDs, [outline.id])
        XCTAssertEqual(cascade.entityIDs, [seed, inset, circleCopy, splineCopy])
        XCTAssertEqual(removingSource.entities, [construction])
    }

    func testRectangularSketchPatternRejectsDuplicateGeometryAndGeneratedSources() throws {
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: .zero, radius: 2)
        _ = try source.positionedCircle(center: Point2(10, 0), radius: 2)
        let duplicate = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 10, rowSpacing: 0)
        XCTAssertThrowsError(try source.settingRectangularPattern(duplicate))
        XCTAssertTrue(source.rectangularPatterns.isEmpty)
        let valid = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: -10, rowSpacing: 0)
        let patterned = try source.settingRectangularPattern(valid), copy = try XCTUnwrap(valid.outputIDs.first)
        let nested = try SketchRectangularPattern(sourceIDs: [copy], columns: 2, rows: 1, columnSpacing: -10, rowSpacing: 0)
        XCTAssertThrowsError(try patterned.settingRectangularPattern(nested))
        XCTAssertEqual(patterned.rectangularPatterns, [valid])
    }

    @MainActor func testRectangularSketchPatternPreviewKeepsLastGoodGridAndUndoRestoresItsLink() async throws {
        let document = try makeDocument()
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(8, 8), radius: 2)
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(.init(seed, .entity), additive: false)
        document.beginSketchPattern()
        XCTAssertTrue(document.sketchPreviewIsQueued)
        let initial = try await waitForObservation("automatic default 2 × 2 sketch grid", timeout: .seconds(5)) {
            document.canApplySketchPattern ? document.sketchPattern?.preview : nil
        }
        XCTAssertEqual(initial.rebuiltBodyCount, 0)
        let lastGood = initial.session.draft, link = try XCTUnwrap(lastGood.rectangularPatterns.first)
        XCTAssertEqual(lastGood.entities.count, 4); XCTAssertEqual(document.sketch?.draft, source)
        document.setSketchPatternField(.columnSpacing, text: "0")
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, lastGood)
        _ = try await waitForObservation("automatic sketch grid rejects zero spacing", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.previewIsCurrent, false); XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, lastGood)
        document.applySketchPattern()
        XCTAssertEqual(document.sketch?.draft, source); XCTAssertFalse(document.canUndo)
        document.setSketchPatternField(.columnSpacing, text: "20 mm")
        document.setSketchPatternField(.columns, text: "3")
        document.setSketchPatternField(.gridAngle, text: "-90 deg")
        let revisedPreview = try await waitForObservation("automatic sketch grid uses the final counts and spacing", timeout: .seconds(5)) {
            document.canApplySketchPattern ? document.sketchPattern?.preview : nil
        }
        let revised = revisedPreview.session.draft, revisedLink = try XCTUnwrap(revised.rectangularPatterns.first)
        XCTAssertEqual(revised.entities.count, 6); XCTAssertEqual(revisedLink.id, link.id)
        XCTAssertEqual(revisedLink.columnSpacing, 20); XCTAssertEqual(revisedLink.angle, -.pi / 2, accuracy: 1e-10)
        XCTAssertTrue(link.outputIDs.isSubset(of: revisedLink.outputIDs))
        document.applySketchPattern()
        XCTAssertNil(document.sketchPattern); XCTAssertEqual(document.sketch?.draft, revised)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, source); XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, revised)
        document.editSketchPattern(revisedLink.id)
        document.setSketchPatternField(.rows, text: "1")
        document.previewSketchPattern()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected a 3 × 1 grid.")
        let reedited = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        XCTAssertEqual(reedited.rectangularPatterns.first?.id, revisedLink.id)
        XCTAssertEqual(reedited.rectangularPatterns.first?.angle, revisedLink.angle)
        XCTAssertEqual(reedited.entities.count, 3)
        document.setSketchPatternField(.gridAngle, text: "-361 deg")
        document.previewSketchPattern()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, reedited)
        document.cancelCommand()
        XCTAssertNil(document.sketchPattern); XCTAssertEqual(document.sketch?.draft, revised)
        document.cancelSketchEditing()
    }

    @MainActor func testCircularSketchPatternReplaysNamedOrbitIntoOneThroughCut() async throws {
        let history = makeHistory(), outline = try Feature.rectSketch(.zero, Point2(80, 80), name: "Plate Outline")
        let stock = Feature.extrude(outline.id, distance: 10, name: "Stock Plate")
        try await append([outline, stock], to: history)
        let target = try firstBody(in: history).version, seedCenter = Point2(60, 40), orbitCenter = Point2(40, 40)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2.5)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(seed, .entity)] })
        let pattern = try SketchCircularPattern(sourceIDs: [seed], count: 6, center: orbitCenter, sweep: 2 * .pi)
        let bindings: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("seed_radius", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .instances)), formula: .init("radial_positions", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .centerX)), formula: .init("orbit_x", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .centerY)), formula: .init("orbit_y", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .sweep)), formula: .init("orbit_sweep", unit: .mm))
        ]
        let patterned = try source.settingCircularPattern(pattern)
        let layout = Feature.sketch(patterned, name: "Radial Cut Layout", expressions: bindings)
        let cut = Feature.extrude(layout.id, distance: 10, mode: .cut, extent: .throughAll, extraInputs: [.target(target)], name: "Radial Through Cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)
        func parameters(count: Int, center: Point2, degrees: Double, radius: Double) throws -> [DocumentParameter] {
            try [.init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                .init(name: "radial_positions", kind: .number, formula: .init("\(count)", unit: .mm)),
                .init(name: "orbit_x", kind: .length, formula: .init("\(center.x) mm", unit: .mm)),
                .init(name: "orbit_y", kind: .length, formula: .init("\(center.y) mm", unit: .mm)),
                .init(name: "orbit_sweep", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
            ]
        }
        func check(_ part: PartEvaluation, count: Int, center: Point2, sweep: Double, step: Double, radius: Double) throws {
            assertValid(part, layout.id, cut.id)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let body = try XCTUnwrap(part.versions[resultVersion])
            assertSolid(body.scene.properties, volume: 64_000 - Double(count) * .pi * radius * radius * 10, volumeAccuracy: 1e-6)
            let solution = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(solution.degreesOfFreedom, 0)
            let activePattern = try XCTUnwrap(solution.sketch.circularPatterns.first)
            XCTAssertEqual(activePattern.id, pattern.id); XCTAssertEqual(activePattern.count, count)
            XCTAssertEqual(activePattern.center, center); XCTAssertEqual(activePattern.sweep, sweep, accuracy: 1e-12)
            XCTAssertEqual(solution.sketch.entities.count, count)
            let entities = Dictionary(uniqueKeysWithValues: solution.sketch.entities.map { ($0.id, $0.curve) })
            let mesh = body.scene.mesh
            let topRims = mesh.circularEdges.filter { abs(($0.center + mesh.origin).z - 10) < 1e-8 }
            XCTAssertEqual(topRims.count, count)
            let radial = seedCenter - center
            for instance in 0..<count {
                let id = instance == 0 ? seed : try XCTUnwrap(pattern.outputID(sourceID: seed, instance: instance))
                guard case .circle(let localCenter, let actualRadius)? = entities[id] else {
                    return XCTFail("Expected an analytic circle with its original instance identity at position \(instance).")
                }
                let angle = Double(instance) * step
                let rotated = center + Point2(radial.x * cos(angle) - radial.y * sin(angle),
                                               radial.x * sin(angle) + radial.y * cos(angle))
                assertDistance(localCenter, rotated, accuracy: 1e-8)
                XCTAssertEqual(actualRadius, radius, accuracy: 1e-8)
                let top = SIMD3(rotated.x, rotated.y, 10)
                let rim = try XCTUnwrap(topRims.first { simd_distance($0.center + mesh.origin, top) < 1e-8 })
                XCTAssertEqual(rim.radius, radius, accuracy: 1e-8)
            }
        }
        try await edit(history, editing: cut.id) {
            $0.manifest.setParameters(try parameters(count: 6, center: orbitCenter, degrees: 360, radius: 2.5))
            $0.manifest.features += [layout, cut]
        }
        try check(history.current, count: 6, center: orbitCenter, sweep: 2 * .pi, step: .pi / 3, radius: 2.5)
        let movedCenter = Point2(42, 38)
        try await edit(history, editing: layout.id) {
            $0.manifest.setParameters(try parameters(count: 4, center: movedCenter, degrees: -225, radius: 3))
        }
        try check(history.current, count: 4, center: movedCenter, sweep: -5 * .pi / 4, step: -5 * .pi / 12, radius: 3)
        let finalCenter = Point2(39, 41)
        try await edit(history, editing: layout.id) {
            $0.manifest.setParameters(try parameters(count: 6, center: finalCenter, degrees: -360, radius: 3))
        }
        history.undo()
        try check(history.current, count: 4, center: movedCenter, sweep: -5 * .pi / 4, step: -5 * .pi / 12, radius: 3)
        history.redo()
        try check(history.current, count: 6, center: finalCenter, sweep: -2 * .pi, step: -.pi / 3, radius: 3)
        let native = try temporaryFolder().appendingPathComponent("Editable Radial Sketch.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try check(reopened, count: 6, center: finalCenter, sweep: -2 * .pi, step: -.pi / 3, radius: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, try capturedTestExpressions(bindings, in: reopened.package.manifest))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: native.appendingPathComponent("manifest.json"))) as? [String: Any])
        let features = try XCTUnwrap(manifest["features"] as? [[String: Any]])
        let savedParameters = try XCTUnwrap(features[2]["parameters"] as? [String: Any])
        let links = try XCTUnwrap(savedParameters["circularPatterns"] as? [[String: Any]])
        XCTAssertEqual(links.first?["id"] as? String, pattern.id.description)
        XCTAssertEqual(links.first?["sourceIDs"] as? [String], [seed.description])
        XCTAssertEqual(links.first?["count"] as? Int, 6)
        XCTAssertEqual(links.first?["center"] as? [Double], [finalCenter.x, finalCenter.y])
        XCTAssertEqual((savedParameters["entities"] as? [Any])?.count, 1)
    }

}

final class PhaseThreePartBTests: XCTestCase {
    func testCircularSketchPatternRotatesExactArcsLinesAndSplinesAcrossSignedPartialSweep() throws {
        let center = Point2(3, 5)
        let arc = SketchEntity(.arc(center: Point2(13, 5), radius: 2, startAngle: .pi / 6, sweep: -.pi / 5))
        let line = SketchEntity(.line(Point2(12, 8), Point2(17, 9)), construction: true)
        let spline = SketchEntity(.spline(start: Point2(12, 10), control1: Point2(13, 12),
                                          control2: Point2(16, 11), end: Point2(18, 12)), construction: true)
        let source = SketchDraft(entities: [arc, line, spline])
        let layout = try SketchCircularPattern(sourceIDs: source.entities.map(\.id), count: 3, center: center, sweep: -.pi / 2)
        let patterned = try source.settingCircularPattern(layout), solver = SketchSolver()
        let solution = try solver.solve(patterned)
        XCTAssertTrue(solution.status.accepted)
        XCTAssertEqual(solution.degreesOfFreedom, try solver.solve(source).degreesOfFreedom)
        XCTAssertEqual(solution.sketch.entities.count, 9)
        XCTAssertNil(layout.outputID(sourceID: arc.id, instance: 0))
        XCTAssertNil(layout.outputID(sourceID: arc.id, instance: 3))
        for (instance, angle) in [(1, -Double.pi / 4), (2, -Double.pi / 2)] {
            for entity in source.entities {
                let id = try XCTUnwrap(layout.outputID(sourceID: entity.id, instance: instance))
                let copy = try XCTUnwrap(solution.sketch.entities.first { $0.id == id })
                XCTAssertEqual(copy.curve.kind, entity.curve.kind)
                XCTAssertEqual(copy.construction, entity.construction)
                for role: SketchRef.Role in [.center, .start, .end, .control1, .control2] {
                    guard let point = entity.curve.point(role) else { continue }
                    let delta = point - center
                    let expected = center + Point2(delta.x * cos(angle) - delta.y * sin(angle),
                                                   delta.x * sin(angle) + delta.y * cos(angle))
                    assertDistance(try XCTUnwrap(copy.curve.point(role)), expected, accuracy: 1e-8)
                }
                if case .arc(_, let radius, _, let sweep) = copy.curve {
                    XCTAssertEqual(radius, 2); XCTAssertEqual(sweep, -.pi / 5, accuracy: 1e-12)
                }
            }
        }
    }

    func testCircularSketchPatternFullTurnMixedGridAndIndependentCopies() throws {
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(12, 0), radius: 1)
        let columns = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 12, rowSpacing: 0)
        let grid = try source.settingRectangularPattern(columns)
        let orbit = try SketchCircularPattern(sourceIDs: [seed], count: 4, center: .zero, sweep: 2 * .pi)
        let mixed = try grid.settingCircularPattern(orbit), solver = SketchSolver(), linked = try solver.solve(mixed)
        XCTAssertEqual(linked.degreesOfFreedom, 0); XCTAssertEqual(linked.sketch.entities.count, 5)
        XCTAssertEqual(linked.sketch.linkedPatternEntities, columns.outputIDs.union(orbit.outputIDs))
        for (offset, expected) in [Point2(0, 12), Point2(-12, 0), Point2(0, -12)].enumerated() {
            let id = try XCTUnwrap(orbit.outputID(sourceID: seed, instance: offset + 1))
            let center = try XCTUnwrap(linked.sketch.point(SketchRef(id, .center)))
            assertDistance(center, expected, accuracy: 1e-8)
        }
        let coincident = try SketchCircularPattern(sourceIDs: [seed], count: 2, center: Point2(12, 0), sweep: .pi)
        XCTAssertThrowsError(try source.settingCircularPattern(coincident))
        let crossesKinds = try SketchCircularPattern(sourceIDs: [seed], count: 2, center: Point2(18, 0), sweep: .pi)
        XCTAssertThrowsError(try grid.settingCircularPattern(crossesKinds))
        let copy = try XCTUnwrap(orbit.outputID(sourceID: seed, instance: 1))
        let nested = try SketchCircularPattern(sourceIDs: [copy], count: 2, center: Point2(-20, -20), sweep: .pi)
        XCTAssertThrowsError(try mixed.settingCircularPattern(nested))
        var deleted = linked.sketch
        let removal = deleted.delete([copy])
        XCTAssertEqual(removal.patternIDs, [orbit.id]); XCTAssertEqual(removal.entityIDs, orbit.outputIDs)
        XCTAssertEqual(deleted.rectangularPatterns, [columns]); XCTAssertTrue(deleted.circularPatterns.isEmpty)
        var released = linked.sketch
        released.makeCircularPatternIndependent(orbit.id)
        let independent = try solver.solve(released)
        XCTAssertEqual(independent.degreesOfFreedom, 9)
        XCTAssertEqual(independent.sketch.entities, linked.sketch.entities)
        XCTAssertEqual(independent.sketch.linkedPatternEntities, columns.outputIDs)
        XCTAssertEqual(independent.sketch.rectangularPatterns, [columns])
        XCTAssertTrue(independent.sketch.circularPatterns.isEmpty)
    }

    @MainActor func testCircularSketchPatternRejectsCoincidentHalfTurnAndRetainsQuarterTurn() async throws {
        let document = try makeDocument()
        let line = SketchEntity(.line(Point2(-100, 0), Point2(100, 0)), construction: true)
        let source = SketchDraft(entities: [line])
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(.init(line.id, .entity), additive: false)
        document.beginSketchCircularPattern()
        document.setSketchPatternField(.instances, text: "2")
        document.setSketchPatternField(.sweep, text: "90 deg")
        document.previewSketchPattern()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected the distinct quarter-turn copy.")
        let accepted = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        let pattern = try XCTUnwrap(accepted.circularPatterns.first)
        let copy = try XCTUnwrap(pattern.outputID(sourceID: line.id, instance: 1))
        assertDistance(try XCTUnwrap(accepted.point(SketchRef(copy, .end))), Point2(0, 100), accuracy: 1e-12)

        for sweep in ["180 deg", "-180 deg"] {
            document.setSketchPatternField(.sweep, text: sweep)
            document.previewSketchPattern()
            await document.waitUntilIdle()
            XCTAssertFalse(document.canApplySketchPattern)
            XCTAssertTrue(document.error?.contains("instance 2 coincides") == true, document.error ?? "")
            XCTAssertEqual(document.sketchPattern?.preview?.session.draft, accepted)
            document.applySketchPattern()
            XCTAssertEqual(document.sketch?.draft, source)
        }

        document.setSketchPatternField(.sweep, text: "-90 deg")
        document.previewSketchPattern()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected the clockwise quarter-turn copy.")
        document.applySketchPattern()
        let applied = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(applied.entities.map(\.id), [line.id, copy])
        assertDistance(try XCTUnwrap(applied.point(SketchRef(copy, .end))), Point2(0, -100), accuracy: 1e-12)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, source)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, applied)
        document.cancelSketchEditing()
    }

    @MainActor func testCircularSketchPatternCenterPickingAndLastValidPreview() async throws {
        let document = try makeDocument(), seedCenter = Point2(30, 20)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2)
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(.init(seed, .entity), additive: false)
        document.beginSketchCircularPattern()
        XCTAssertTrue(document.sketchPreviewIsQueued)
        document.toggleSketchPatternCenterPicking()
        XCTAssertFalse(document.sketchPreviewIsQueued); XCTAssertFalse(document.canPreviewSketchPattern)
        XCTAssertFalse(document.canApplySketchPattern)
        document.cancelCommand()
        XCTAssertNotNil(document.sketchPattern, "Escape should cancel center picking before the whole pattern.")
        document.toggleSketchPatternCenterPicking()
        let center = Point2(10, 20)
        document.setSketchPatternCenter(center)
        document.setSketchPatternField(.instances, text: "4")
        document.setSketchPatternField(.sweep, text: "-180 deg")
        let initial = try await waitForObservation("automatic circular sketch pattern after picking a center", timeout: .seconds(5)) {
            document.canApplySketchPattern ? document.sketchPattern?.preview : nil
        }
        let accepted = initial.session.draft, orbit = try XCTUnwrap(accepted.circularPatterns.first)
        XCTAssertEqual(orbit.center, center); XCTAssertEqual(orbit.count, 4)
        XCTAssertEqual(orbit.sweep, -.pi, accuracy: 1e-12)
        let last = try XCTUnwrap(orbit.outputID(sourceID: seed, instance: 3))
        assertDistance(try XCTUnwrap(accepted.point(SketchRef(last, .center))), Point2(-10, 20), accuracy: 1e-8)
        XCTAssertEqual(document.sketch?.draft, source)
        document.toggleSketchPatternCenterPicking()
        document.setSketchPatternCenter(seedCenter)
        _ = try await waitForObservation("automatic circular sketch pattern rejects a coincident center", timeout: .seconds(5)) {
            document.error
        }
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, accepted); XCTAssertNotNil(document.error)
        document.applySketchPattern()
        XCTAssertEqual(document.sketch?.draft, source)
        document.toggleSketchPatternCenterPicking()
        document.setSketchPatternCenter(center)
        let corrected = try await waitForObservation("automatic circular sketch pattern recovers after center repair", timeout: .seconds(5)) {
            document.canApplySketchPattern ? document.sketchPattern?.preview : nil
        }
        XCTAssertEqual(corrected.session.draft, accepted)
        document.applySketchPattern()
        XCTAssertNil(document.sketchPattern); XCTAssertEqual(document.sketch?.draft, accepted)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, source)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, accepted)
        document.cancelSketchEditing()
    }

    @MainActor func testBulkSketchDeletionRemovesChainedOffsetsAndProjectedGuideInOneUndo() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let profile = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(Point2(100, 0), Point2(110, 5)))),
                              inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(profile.id, distance: 4), to: history)
        var package = history.current.package
        let parameters = try [("wall", 2), ("relief", 3), ("guide_length", 10), ("spare_radius", 5)].map { name, value in
            try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        package.manifest.setParameters(parameters)
        let document = try await openDocument(copyOf: package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        var authored = SketchDraft()
        let source = try authored.rectangle(.zero, Point2(60, 40), dimensioned: true), seed = try XCTUnwrap(source.first)
        let spare = try authored.positionedCircle(center: Point2(85, 25), radius: 5)
        let radius = try XCTUnwrap(authored.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == spare })
        var draft = authored
        let guide = SketchEntity(.line(Point2(80, 0), Point2(90, 0)), construction: true)
        let length = SketchConstraint(.length, [.init(guide.id, .entity)], .scalar(10))
        let horizontal = SketchConstraint(.horizontal, [.init(guide.id, .entity)])
        draft.entities.append(guide)
        draft.constraints += [length, horizontal]
        draft = try draft.linkedOffsetOutline(from: seed, distance: 2, outward: false).draft
        let first = try XCTUnwrap(draft.outlineOffsets.last), generated = try XCTUnwrap(first.outputIDs.first)
        draft = try draft.linkedOffsetOutline(from: generated, distance: 3, outward: false).draft
        let second = try XCTUnwrap(draft.outlineOffsets.last), body = try document.firstBody(), mesh = body.scene.mesh
        let frontEdge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.count == 2 && points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 4) < 1e-8 }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[frontEdge.key])
        let endpoints = try await service.lineEndpoints(ofEdge: key, on: body.scene.solid)
        let projection = try SketchProjection.curve(start: endpoints.start, end: endpoints.end, in: frame, coordinateSpace: .datum)
        let projected = CADID()
        try SketchProjection.add(projection, id: projected, to: &draft)
        let projectedInput = FeatureInput.projectedEdge(body.version, key, projected)
        let anchorIDs = SketchProjection.fixedConstraints(for: projected, in: draft)
        let outputs = Set(first.outputIDs + second.outputIDs), links: Set<CADID> = [first.id, second.id]
        let sourcePlan = draft.deletion(for: [seed])
        XCTAssertEqual(sourcePlan.entityIDs, outputs.union([seed])); XCTAssertEqual(sourcePlan.outlineIDs, links)
        XCTAssertTrue(sourcePlan.entityIDs.isDisjoint(with: source.dropFirst()))
        let picked: Set<CADID> = [generated, guide.id, projected], plan = draft.deletion(for: picked)
        XCTAssertEqual(plan.entityIDs, outputs.union(picked)); XCTAssertEqual(plan.outlineIDs, links)
        XCTAssertEqual(plan.constraintIDs, Set(anchorIDs).union([length.id, horizontal.id]))
        var direct = draft
        XCTAssertEqual(direct.delete(picked), plan); XCTAssertEqual(direct, authored)
        let spareFormula = try ParameterFormula("spare_radius", unit: .mm)
        let formulas: [SketchDimensionField: ParameterFormula] = [.outlineOffset(first.id): try .init("wall", unit: .mm),
            .outlineOffset(second.id): try .init("relief", unit: .mm),
            .scalar(length.id): try .init("guide_length", unit: .mm),
            .scalar(radius.id): spareFormula
        ]
        let captured = try formulas.mapValues { try $0.bindingParameters(to: baseline.parameterIDsByName) }
        document.showSketch(.init(frame: frame, support: .datum(.xy), projectedEdges: [projectedInput],
                                  draft: draft, dimensionFormulas: captured))
        document.sketchTools.select(.origin, additive: false)
        document.sketchTools.select(.init(guide.id, .start), additive: true)
        XCTAssertNil(document.sketchSelectionDeletion)
        document.deleteSelectedSketchCurves()
        XCTAssertFalse(document.isSolvingSketchDraft); XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertFalse(document.canUndo)
        for id in [generated, guide.id, projected] { document.sketchTools.select(.init(id, .entity), additive: true) }
        XCTAssertEqual(document.sketchSelectionDeletion, plan)
        document.deleteSelectedSketchCurves()
        await document.waitUntilSketchSolved()
        XCTAssertFalse(document.isSolvingSketchDraft); XCTAssertEqual(document.sketch?.draft, authored)
        XCTAssertEqual(document.sketch?.dimensionFormulas,
                       [.scalar(radius.id): try spareFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName)])
        XCTAssertEqual(document.sketch?.projectedEdges, []); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertFalse(document.canUndo); XCTAssertTrue(document.canRedo)
        XCTAssertEqual(document.sketch?.draft, draft); XCTAssertEqual(document.sketch?.dimensionFormulas, captured)
        XCTAssertEqual(document.sketch?.projectedEdges, [projectedInput])
        document.redo()
        XCTAssertEqual(document.sketch?.draft, authored)
        XCTAssertEqual(document.sketch?.dimensionFormulas,
                       [.scalar(radius.id): try spareFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName)])
        XCTAssertEqual(document.sketch?.projectedEdges, []); XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor func testLinkedSketchDimensionsSurviveDraftUndoAndUpdateAnExtrusion() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        func parameters(width: Int, diameter: Int, center: Int) throws -> [DocumentParameter] {
            try [("stock_width", width), ("bore", diameter), ("bore_x", center)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        var failure: String?
        document.applyParameters(try parameters(width: 60, diameter: 10, center: 20), onReady: {}, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertNil(failure)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let circle = try draft.positionedCircle(center: Point2(20, 20), radius: 5)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let radius = try XCTUnwrap(draft.constraints.first { $0.kind == .radius })
        let center = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint && $0.refs.first?.entityId == circle })
        let session = SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft)
        let widthField = SketchDimensionField.scalar(width.id)
        func input(_ text: String) throws -> SketchDimensionInput {
            try .init(text, kind: .length, unit: document.unit, parameters: document.parameterValues)
        }
        document.showSketch(session)
        let widthInput = try input("stock_width")
        document.applySketchDimension(width.id, edit: .scalar(widthInput.value, formula: widthInput.formula))
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertNil(document.sketch?.dimensionFormulas[widthField])
        document.redo()
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)
        var scrubbed = width
        scrubbed.value = .scalar(80)
        document.replaceSketchConstraint(width.id, with: scrubbed, scrubbing: true)
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(80))
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], try input("stock_width + 20 mm").formula)
        document.undo()
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(60))
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)
        let radiusInput = try input("bore").asRadius(), centerInput = try input("bore_x")
        document.finishSketch(applying: [radius.id: .scalar(radiusInput.value, formula: radiusInput.formula),
            center.id: .point(x: centerInput.value, y: nil, xFormula: centerInput.formula)
        ])
        await document.waitUntilIdle()
        XCTAssertNil(document.sketch, document.error ?? "Expected the linked sketch to finish.")
        XCTAssertEqual(document.selectedRecord?.expressions.count, 3)
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "stock_width / 6" }
        let initialBody = try firstBody(in: document.part), oldRevision = document.part.package.manifest.revision
        document.applyParameters(try parameters(width: -3, diameter: 14, center: 30),
                                 onReady: { XCTFail("An invalid linked width committed.") }, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertTrue(failure?.contains("driving dimension range") == true)
        XCTAssertEqual(document.part.package.manifest.revision, oldRevision)
        failure = nil
        document.applyParameters(try parameters(width: 72, diameter: 14, center: 30), onReady: {}, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertNil(failure); XCTAssertEqual(document.part.package.manifest.revision, oldRevision + 1)
        let revised = try firstBody(in: document.part)
        XCTAssertEqual(revised.id, initialBody.id)
        XCTAssertEqual(revised.scene.properties.maximum.x, 72, accuracy: 1e-7)
        XCTAssertEqual(revised.scene.properties.maximum.z, 12, accuracy: 1e-7)
        XCTAssertEqual(revised.scene.properties.volume, (72 * 40 - 49 * .pi) * 12, accuracy: 1e-5)
        let solution = try XCTUnwrap(document.part.sketches[session.id]?.solution)
        guard case .circle(let solvedCenter, let solvedRadius)? = solution.sketch.entities.first(where: { $0.id == circle })?.curve
        else { return XCTFail("Expected the positioned circle to survive the recompute.") }
        assertXY(solvedCenter, 30, 20, accuracy: 1e-8)
        XCTAssertEqual(solvedRadius, 7, accuracy: 1e-8)
        document.undo()
        let undone = try firstBody(in: document.part)
        XCTAssertEqual(undone.id, initialBody.id)
        XCTAssertEqual(undone.scene.properties.maximum, initialBody.scene.properties.maximum)
        XCTAssertEqual(undone.scene.properties.volume, initialBody.scene.properties.volume, accuracy: 1e-7)
        document.redo()
        let file = directory.appendingPathComponent("Linked Sketch.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(reopened.part.bodies.first?.id, initialBody.id)
        XCTAssertEqual(try firstBody(in: reopened.part).scene.properties.volume, revised.scene.properties.volume, accuracy: 1e-6)
        reopened.editFeature(session.id)
        XCTAssertEqual(reopened.sketch?.dimensionFormulas[.scalar(radius.id)]?.text, "(bore) / 2")
        XCTAssertEqual(reopened.sketch?.dimensionFormulas[.coordinate(center.id, 0)]?.text, "bore_x")
        reopened.editSketch { $0.delete(circle) }
        await reopened.waitUntilSketchSolved()
        let linkedWidth = try XCTUnwrap(widthInput.formula).bindingParameters(to: reopened.part.package.manifest.parameterIDsByName)
        XCTAssertEqual(reopened.sketch?.dimensionFormulas, [widthField: linkedWidth])
    }

    @MainActor func testNamedParametersRecomputeLinkedFeaturesAndSurviveNativeReplay() async throws {
        let history = makeHistory()
        let profile = try await add(try Feature.rectSketch(.zero, Point2(20, 10)), to: history)
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory, assertNoError: false)
        func parameter(_ name: String, _ text: String) throws -> DocumentParameter {
            try .init(name: name, kind: .length, formula: .init(text, unit: .mm))
        }
        let initial = try [parameter("stock", "8 mm"), parameter("wall", "stock / 2")]
        var failure: String?
        document.applyParameters(initial, onReady: {}, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertNil(failure)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "wall + 1 mm" }
        let feature = try XCTUnwrap(document.selectedRecord), body = try firstBody(in: document.part)
        XCTAssertEqual(feature.expressions.map(\.formula.text), ["wall + 1 mm"])
        XCTAssertEqual(body.scene.properties.volume, 1_000, accuracy: 1e-8)
        let invalid = try [parameter("stock", "wall"), parameter("wall", "stock")]
        let baseline = document.part.package.manifest.revision, installed = document.documentParameters
        document.applyParameters(invalid, onReady: { XCTFail("Accepted cycle.") }, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertTrue(failure?.contains("stock → wall → stock") == true)
        XCTAssertEqual(document.part.package.manifest.revision, baseline)
        failure = nil
        document.applyParameters(try [parameter("stock", "16 mm"), initial[1]], onReady: {}, onError: { failure = $0 })
        await document.waitUntilIdle()
        XCTAssertNil(failure); XCTAssertEqual(document.part.package.manifest.revision, baseline + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 1_800, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.documentParameters, installed)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 1_000, accuracy: 1e-8)
        document.redo()
        let file = directory.appendingPathComponent("Linked Stock.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(reopened.part.bodies.first?.id, body.id)
        XCTAssertEqual(try firstBody(in: reopened.part).scene.properties.volume, 1_800, accuracy: 1e-8)
        reopened.editFeature(feature.id)
        XCTAssertEqual(reopened.command?.amount, "wall + 1 mm")
    }

    @MainActor func testParameterPreviewComparesAndCommitsOnlyTheLatestDraft() async throws {
        let history = makeHistory()
        let profile = try await add(try Feature.rectSketch(.zero, Point2(20, 10)), to: history)
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory, assertNoError: false)
        func parameter(_ value: Double) throws -> DocumentParameter {
            try .init(name: "stock", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        document.applyParameters(try [parameter(8)], onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "stock" }
        let baseline = document.part.package.manifest, body = try firstBody(in: document.part)
        func draft(_ value: Double) throws -> PartManifest {
            var manifest = document.part.package.manifest
            manifest.setParameters(try [parameter(value)])
            return manifest
        }
        let first = try draft(12), latest = try draft(18)
        document.beginParameterEditing()
        document.previewParameterChanges(first)
        document.parameterDraftChanged(latest)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 3_600, accuracy: 1e-8)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integer: 0))
        document.setReviewView(.current)
        XCTAssertFalse(document.showsUncommittedGeometry)
        XCTAssertTrue(document.changedBodyIndices(in: document.visibleGeometry).isEmpty)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 1_600, accuracy: 1e-8)
        document.setReviewView(.proposed)
        document.applyParameterPreview(first)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.parameterDraftChanged(nil)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 3_600, accuracy: 1e-8)
        document.cancelEditing()
        XCTAssertFalse(document.isEditingParameters); XCTAssertEqual(document.part.package.manifest, baseline)
        document.beginParameterEditing()
        await document.previewParametersAndWait(latest)
        let file = directory.appendingPathComponent("Committed Stock.maccad")
        await document.saveAndAssert(to: file, asCopy: true)
        XCTAssertNotEqual(document.part.package.manifest.documentId, baseline.documentId)
        let savedPart = try await NativePackage.open(file)
        XCTAssertEqual(try savedPart.manifest.parameterValues()["stock"]?.value, 8)
        let reboundDraft = try draft(18)
        document.parameterDraftChanged(reboundDraft)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyParameterPreview(reboundDraft)
        XCTAssertFalse(document.isEditingParameters)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 3_600, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.parameterValues["stock"]?.value, 8)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 1_600, accuracy: 1e-8)
    }

    @MainActor func testParameterScrubStartsProposedPreviewAndCommitsLatestLinkedValue() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let stock = DocumentParameter(name: "stock", kind: .length, formula: try .init("8 mm", unit: .mm))
        let linked = try ParameterFormula("stock / 2 + 1 mm", unit: .mm)
        func height(_ formula: ParameterFormula) -> DocumentParameter { .init(name: "height", kind: .length, formula: formula) }
        let extrusion = Feature.extrude(profile.id, distance: 5, expressions: [FeatureExpression(field: .amount, formula: try .init("height", unit: .mm))])
        try await edit(history, editing: extrusion.id) {
            $0.manifest.features = [profile, extrusion]
            $0.manifest.setParameters([stock, height(linked)])
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest, body = try document.firstBody()
        let originalHeight = try XCTUnwrap(document.parameterValues["height"]?.value)
        XCTAssertEqual(originalHeight, 5); XCTAssertFalse(document.canUndo)
        func draft(_ formula: ParameterFormula) -> PartManifest {
            var manifest = baseline
            manifest.setParameters([stock, height(formula)])
            return manifest
        }
        func scrubDraft(_ value: Double) throws -> PartManifest {
            draft(try linked.adjusted(from: originalHeight, to: value, as: .length))
        }
        func visibleVolume() throws -> Double { try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume }
        let first = try scrubDraft(7)
        document.beginParameterEditing()
        document.previewParameterScrub(first)
        XCTAssertTrue(document.isWorking); XCTAssertEqual(document.reviewView, .proposed)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyParameterPreview(first), document.error ?? "")
        XCTAssertEqual(try visibleVolume(), 1_400, accuracy: 1e-8)
        let verified = try XCTUnwrap(document.visibleGeometry.first).scene.solid
        document.previewParameterScrub(try scrubDraft(8))
        XCTAssertFalse(document.canApplyParameterPreview(first))
        document.previewParameterScrub(first)
        XCTAssertFalse(document.isWorking); XCTAssertTrue(document.canApplyParameterPreview(first))
        XCTAssertTrue(document.visibleGeometry.first?.scene.solid === verified)
        document.setReviewView(.current)
        let latestFormula = try linked.adjusted(from: originalHeight, to: 11, as: .length), latest = draft(latestFormula)
        document.previewParameterScrub(try scrubDraft(8))
        document.previewParameterScrub(try scrubDraft(9))
        document.previewParameterScrub(latest)
        XCTAssertEqual(document.reviewView, .proposed); XCTAssertFalse(document.canApplyPreview)
        document.applyParameterPreview(first)
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyParameterPreview(latest), document.error ?? "")
        XCTAssertFalse(document.canApplyParameterPreview(first))
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.previewParameterScrub(nil)
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.previewParameterScrub(draft(try .init("missing_height", unit: .mm)))
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("missing_height") == true); XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.applyParameterPreview(latest)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.previewParameterScrub(latest)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyParameterPreview(latest), document.error ?? "")
        document.applyParameterPreview(latest)
        XCTAssertFalse(document.isEditingParameters)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(document.parameterValues["height"]?.value, 11)
        let retained = try latestFormula.bindingParameters(to: document.part.package.manifest.parameterIDsByName)
        XCTAssertEqual(document.documentParameters, [stock, height(retained)])
        XCTAssertEqual(try latestFormula.references(), ["stock"])
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.undo()
        XCTAssertFalse(document.canUndo); XCTAssertTrue(document.canRedo)
        XCTAssertEqual(document.documentParameters, baseline.parameters ?? [])
        XCTAssertEqual(try visibleVolume(), 1_000, accuracy: 1e-8)
        document.redo()
        XCTAssertEqual(document.documentParameters, [stock, height(retained)])
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
    }

    @MainActor func testSelectAllSketchCurvesReplacesPointsWithoutEditingTheDraft() async throws {
        let history = makeHistory()
        var draft = try SketchDraft.rectangle(.zero, Point2(40, 20))
        draft.entities.append(SketchEntity(.line(Point2(60, -4), Point2(60, 24)), construction: true))
        let profile = try await add(Feature.sketch(draft), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let committed = document.part.package.manifest
        XCTAssertFalse(document.canSelectAllSketchCurves)
        document.editFeature(profile.id)
        let opened = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(SketchRef(opened.entities[0].id, .start), additive: false)
        XCTAssertTrue(document.canSelectAllSketchCurves)
        document.selectAllSketchCurves()
        XCTAssertEqual(document.sketchTools.selection, opened.entities.map { SketchRef($0.id, .entity) })
        XCTAssertTrue(document.canBeginSketchMirror); XCTAssertEqual(document.sketch?.draft, opened)
        XCTAssertEqual(document.part.package.manifest, committed); XCTAssertFalse(document.canUndo)
        document.sketchTools.choose(.line)
        XCTAssertFalse(document.canSelectAllSketchCurves)
    }

    @MainActor func testBlueprintOverallDimensionsUseVisibleSelectionAndExactStandardViewBounds() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let stockProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(Point2(124, -43), Point2(184, -3)))),
                                   inputs: [.datum(.xy)])
        let padProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(Point2(200, -23), Point2(210, 7)))),
                                 inputs: [.datum(.xy)])
        let stock = Feature.extrude(stockProfile.id, distance: 8), pad = Feature.extrude(padProfile.id, distance: 12)
        try await append([stockProfile, stock, padProfile, pad], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        let stockID = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == stock.id }?.id)
        let padID = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == pad.id }?.id)
        XCTAssertEqual(Set(document.blueprintDimensionBodies.map(\.id)), [stockID, padID])
        let bounds = try XCTUnwrap(BlueprintDimensions(bounds: document.blueprintDimensionBodies.map(\.scene.properties)))
        XCTAssertEqual(bounds.extent(.x), 86, accuracy: 1e-8); XCTAssertEqual(bounds.extent(.y), 50, accuracy: 1e-8)
        XCTAssertEqual(bounds.extent(.z), 12, accuracy: 1e-8); XCTAssertNil(BlueprintDimensions(bounds: []))
        document.selectBody(stockID)
        XCTAssertEqual(document.blueprintDimensionBodies.map(\.id), [stockID])
        let selected = try XCTUnwrap(BlueprintDimensions(bounds: document.blueprintDimensionBodies.map(\.scene.properties)))
        XCTAssertEqual(selected.extent(.x), 60, accuracy: 1e-8)
        XCTAssertEqual(selected.extent(.y), 40, accuracy: 1e-8)
        XCTAssertEqual(selected.extent(.z), 8, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, baseline)
        for view in [Camera.Orientation.front, .back] { XCTAssertEqual(BlueprintDimensions.axes(for: view), [.x, .z]) }
        for view in [Camera.Orientation.left, .right] { XCTAssertEqual(BlueprintDimensions.axes(for: view), [.y, .z]) }
        for view in [Camera.Orientation.top, .bottom] { XCTAssertEqual(BlueprintDimensions.axes(for: view), [.x, .y]) }
        XCTAssertEqual(BlueprintDimensions.axes(for: .isometric), [.x, .y, .z])
        XCTAssertEqual(BlueprintDimensions.axes(for: nil), [.x, .y, .z])
        let size = CGSize(width: 800, height: 420)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        camera.pan(horizontal: 150, vertical: 0, viewport: size)
        let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.42, size: size, displayScale: 2))
        let layout = try XCTUnwrap(bounds.layout(in: projection, available: projection.pane))
        XCTAssertEqual(layout.horizontal.axis, .x); XCTAssertEqual(layout.vertical.axis, .y)
        func project(_ point: SIMD3<Double>) -> CGPoint {
            let matrix = camera.matrix(aspect: Float(size.width / size.height), projection: .orthographic, relativeTo: camera.center)
            let clip = matrix * SIMD4(SIMD3<Float>(point - camera.center), 1)
            return CGPoint(x: (CGFloat(clip.x / clip.w) + 1) * size.width / 2, y: (1 - CGFloat(clip.y / clip.w)) * size.height / 2)
        }
        let lowerLeft = project(SIMD3(124, -43, 0)), lowerRight = project(SIMD3(210, -43, 0))
        let upperRight = project(SIMD3(210, 7, 12))
        XCTAssertEqual(layout.horizontal.startWitness.x, lowerLeft.x, accuracy: 0.01)
        XCTAssertEqual(layout.horizontal.endWitness.x, lowerRight.x, accuracy: 0.01)
        XCTAssertEqual(layout.horizontal.startWitness.y, lowerLeft.y, accuracy: 0.01)
        XCTAssertEqual(layout.vertical.startWitness.y, upperRight.y, accuracy: 0.01)
        XCTAssertEqual(layout.vertical.endWitness.y, lowerRight.y, accuracy: 0.01)
        XCTAssertEqual(layout.vertical.endWitness.x, lowerRight.x, accuracy: 0.01)
        XCTAssertTrue(projection.pane.contains(layout.horizontal.label))
        XCTAssertTrue(projection.pane.contains(layout.vertical.label))
        let clipped = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.79, size: size, displayScale: 2))
        XCTAssertNil(bounds.layout(in: clipped, available: clipped.pane))
        camera.angles = Camera.Orientation.isometric.angles
        let isometric = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.42, size: size, displayScale: 2))
        XCTAssertNil(bounds.layout(in: isometric, available: isometric.pane))
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.toggleBodyVisibility(stockID)
        await document.waitUntilIdle()
        XCTAssertEqual(document.selectedBody, stockID); XCTAssertTrue(document.blueprintDimensionBodies.isEmpty)
        document.select(nil, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.blueprintDimensionBodies.map(\.id), [padID])
    }

    @MainActor func testSectionAlignsToAnImportedObliqueFaceAndPreservesTheSolid() async throws {
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(30, 20), radius: 5)))
        let sweep = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let pitch = 0.38, turn = simd_quatd(angle: pitch, axis: SIMD3(0, 1, 0))
        let translation = SIMD3<Double>(99_880, -85_000, 70_000)
        func world(_ local: SIMD3<Double>) -> SIMD3<Double> { translation + turn.act(local) }
        let rotated = try await geometry.transform(XCTUnwrap(sweep.first?.solid),
                                                   by: .init(rotation: SIMD3(0, pitch, 0), translation: translation))
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Tilted Bore.step")
        try await geometry.writeSTEP(rotated, to: file)
        let document = try await openSTEPDocument(at: file, recoveryRoot: directory)
        let body = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected an imported solid.")
        let revision = document.part.package.manifest.revision, top = turn.act(SIMD3(0, 0, 1))
        var topFace: UInt32?
        for ordinal in body.scene.mesh.planarFaceKeys {
            let plane = try await geometry.plane(ofFace: "", on: body.scene.solid, meshOrdinal: ordinal)
            if simd_dot(plane.normal, top) > 0.99 { topFace = ordinal; break }
        }
        let pick = SceneDocument.Pick(kind: .face, version: body.version, key: "", meshOrdinal: try XCTUnwrap(topFace))
        document.selectCurrent(pick)
        let aligned = try await document.sectionAligned(to: pick)
        var section = try XCTUnwrap(aligned)
        XCTAssertNil(section.axis); XCTAssertEqual(section.offset, 0)
        XCTAssertEqual(simd_dot(section.normal, top), -1, accuracy: 1e-12)
        XCTAssertEqual(section.coordinate(of: world(SIMD3(10, 20, 8))), 0, accuracy: 1e-8)
        section.offset = 4
        let bounds = body.scene.properties
        XCTAssertTrue(section.intersects(bounds))
        let upper = world(SIMD3(10, 20, 8)), lower = world(SIMD3(10, 20, 0)), middle = world(SIMD3(10, 20, 4))
        XCTAssertFalse(section.retains(upper - translation, relativeTo: translation))
        XCTAssertTrue(section.retains(lower - translation, relativeTo: translation))
        let crossing = try XCTUnwrap(section.intersection(from: upper - translation, to: lower - translation, relativeTo: translation))
        XCTAssertLessThan(simd_distance(crossing, middle), 1e-8)
        // A tangent shift gives the same plane, even with a point beyond the modeling envelope.
        let farReference = section.plane.reference + 10_000 * turn.act(SIMD3(1, 0, 0))
        let reanchored = ViewportSection(plane: .face(origin: farReference, inward: section.normal), offset: 4)
        XCTAssertGreaterThan(reanchored.origin.x, 100_000)
        let sample = reanchored.sampleOrigin(in: bounds)
        XCTAssertLessThanOrEqual(sample.x, 100_000); XCTAssertEqual(section.coordinate(of: sample), 4, accuracy: 1e-8)
        let cut = try await geometry.section(of: body.scene.solid, origin: sample, normal: reanchored.normal)
        let cap = try XCTUnwrap(cut)
        XCTAssertEqual(cap.area, 60 * 40 - 25 * .pi, accuracy: 1e-6)
        XCTAssertTrue(cap.mesh.vertices.allSatisfy { abs(section.coordinate(of: cap.mesh.worldPoint($0.position)) - 4) < 1e-8 })
        document.lookAtSection(section, animated: false)
        let camera = document.camera
        XCTAssertEqual(simd_dot(SIMD3<Double>(camera.eyeDirection), top), 1, accuracy: 1e-6)
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(middle - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256, size = CGSize(width: 512, height: 512)
        let slices = [ViewportSectionGeometry.Slice(body: body.version, surface: cap)]
        XCTAssertNil(ViewportPick.find(point: cursor, size: size, camera: camera, bodies: [body], kind: .face,
                                       target: nil, section: section, sectionSurfaces: slices))
        let hit = try XCTUnwrap(ViewportPick.find(point: cursor, size: size, camera: camera, bodies: [body], kind: .body,
                                                 target: nil, section: section, sectionSurfaces: slices))
        XCTAssertEqual(hit.version, body.version)
        XCTAssertEqual(section.coordinate(of: try XCTUnwrap(hit.location)), 4, accuracy: 1e-7)
        section.keepPositive = false
        XCTAssertFalse(section.retains(lower, relativeTo: .zero))
        XCTAssertTrue(section.retains(upper, relativeTo: .zero))
        document.lookAtSection(section, animated: false)
        XCTAssertEqual(simd_dot(SIMD3<Double>(document.camera.eyeDirection), top), -1, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.revision, revision); XCTAssertEqual(document.picks, [pick])
        document.selectCurrent(nil)
        let stale = try await document.sectionAligned(to: pick)
        XCTAssertNil(stale)
    }

    @MainActor func testDiameterMeasuresBoresAndTrimmedArcsAfterSTEPImport() async throws {
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(30, 20), radius: 5)))
        // The circle at the outside edge opens into a semicircular notch.
        let notch = SketchDraft(entities: [SketchEntity(.circle(center: Point2(60, 20), radius: 3))])
        let stockSweep = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let notchSweep = try await geometry.extrude(notch, frame: SketchFrame(.xy), distance: 8)
        let solid = try await geometry.cut(XCTUnwrap(stockSweep.first?.solid), with: [XCTUnwrap(notchSweep.first?.solid)])
        let directory = try temporaryFolder(), step = directory.appendingPathComponent("Bore and Notch.step")
        try await geometry.writeSTEP(solid, to: step)
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(step).value
        let body = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected the imported solid.")
        let mesh = body.scene.mesh, revision = document.part.package.manifest.revision
        func edge(length: Double) async throws -> SceneDocument.Pick {
            for edge in mesh.edges {
                let key = mesh.edgeReferences[edge.key] ?? ""
                let (result, _) = try await geometry.measure(body.scene.solid, key: key, kind: .length, meshOrdinal: edge.key)
                if abs(result - length) < 1e-7 { return .init(kind: .edge, version: body.version, key: key, meshOrdinal: edge.key) }
            }
            return try XCTUnwrap(nil, "No edge has length \(length).")
        }
        func face(area: Double) async throws -> SceneDocument.Pick {
            for ordinal in Set(mesh.faceKeys) {
                let (result, _) = try await geometry.measure(body.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                if abs(result - area) < 1e-7 { return .init(kind: .face, version: body.version, key: "", meshOrdinal: ordinal) }
            }
            return try XCTUnwrap(nil, "No face has area \(area).")
        }
        func measure(_ pick: SceneDocument.Pick) async throws -> MeasurementState {
            document.select(pick, additive: false, generation: document.viewportGeneration)
            let state = await document.waitForMeasurement()
            if state == .ready || state == .working { return try XCTUnwrap(nil, "Measurement did not publish.") }
            return state
        }
        let rim = try await edge(length: 10 * .pi), arc = try await edge(length: 3 * .pi)
        let wall = try await face(area: 10 * .pi * 8), plane = try await face(area: 60 * 8)
        let line = try await edge(length: 60)
        func topEdge(radius: Double, usesPersistentKey: Bool) throws -> SceneDocument.Pick {
            let circle = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - radius) < 1e-8 && abs(mesh.worldPoint($0.center).z - 8) < 1e-8
            })
            let key = usesPersistentKey ? try XCTUnwrap(mesh.edgeReferences[circle.key]) : ""
            return .init(kind: .edge, version: body.version, key: key, meshOrdinal: usesPersistentKey ? nil : circle.key)
        }
        func blueprintDiameter(_ pick: SceneDocument.Pick, source: GeometryService.DiameterSource,
                               expected: Double) async throws -> (BlueprintDiameterCallout, UInt32) {
            let selection = try XCTUnwrap(BlueprintDiameterSelection(pick: pick, body: body))
            XCTAssertEqual(selection.source, source)
            let result = await selection.callout(using: geometry), callout = try XCTUnwrap(result)
            XCTAssertEqual(callout.diameter, expected, accuracy: 1e-8)
            return (callout, selection.ordinal)
        }
        let topRim = try topEdge(radius: 5, usesPersistentKey: true)
        let topArc = try topEdge(radius: 3, usesPersistentKey: false)
        let (rimCallout, rimOrdinal) = try await blueprintDiameter(topRim, source: .edge, expected: 10)
        let (arcCallout, arcOrdinal) = try await blueprintDiameter(topArc, source: .edge, expected: 6)
        _ = try await blueprintDiameter(wall, source: .face, expected: 10)
        let notchWall = try await face(area: 3 * .pi * 8)
        let (wallCallout, wallOrdinal) = try await blueprintDiameter(notchWall, source: .face, expected: 6)
        XCTAssertNil(BlueprintDiameterSelection(pick: plane, body: body))
        XCTAssertNil(BlueprintDiameterSelection(pick: line, body: body))
        let stale = SceneDocument.Pick(kind: .edge, version: BodyVersion(body.id, CADID()), key: topRim.key)
        XCTAssertNil(BlueprintDiameterSelection(pick: stale, body: body))
        var camera = Camera()
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 800, height: 600)
        let top = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        func checkLeader(_ callout: BlueprintDiameterCallout, ordinal: UInt32, kind: SceneDocument.Pick.Kind,
                         in projection: BlueprintProjection) throws {
            let anchor = try XCTUnwrap(callout.visiblePoint(in: projection, on: body.version, bodies: [body]))
            XCTAssertTrue(projection.pane.contains(anchor))
            let hit = try XCTUnwrap(projection.pick(at: anchor, kind: kind, in: [body], radius: kind == .edge ? 0.05 : 0))
            XCTAssertEqual(hit.version, body.version); XCTAssertEqual(hit.meshOrdinal, ordinal)
        }
        try checkLeader(rimCallout, ordinal: rimOrdinal, kind: .edge, in: top)
        try checkLeader(arcCallout, ordinal: arcOrdinal, kind: .edge, in: top)
        let narrow = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.8, size: size, displayScale: 2))
        XCTAssertNil(rimCallout.visiblePoint(in: narrow, on: body.version, bodies: [body]))
        XCTAssertNil(rimCallout.visiblePoint(in: top, on: body.version, bodies: []))
        let cover = try await geometry.box(width: 14, depth: 14, height: 1)
        let raised = try await geometry.transform(cover, by: .init(translation: SIMD3(23, 13, 10)))
        let occluder = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await geometry.scene(for: raised))
        XCTAssertNil(rimCallout.visiblePoint(in: top, on: body.version, bodies: [body, occluder]))
        camera.angles = Camera.Orientation.right.angles
        let side = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        try checkLeader(wallCallout, ordinal: wallOrdinal, kind: .face, in: side)
        document.measure()
        document.setMeasurementMode(.diameter)
        XCTAssertEqual(document.measurementPickKind, .edge)
        let rimReading = try await measure(rim)
        XCTAssertEqual(rimReading, .reading(.init(mode: .diameter, magnitude: 10)))
        let arcReading = try await measure(arc)
        XCTAssertEqual(arcReading, .reading(.init(mode: .diameter, magnitude: 6)))
        let lineReading = try await measure(line)
        XCTAssertEqual(lineReading, .failed("Select a circular edge to measure its diameter."))
        document.setDiameterSource(.face)
        XCTAssertEqual(document.measurementPickKind, .face); XCTAssertTrue(document.picks.isEmpty)
        let wallReading = try await measure(wall)
        XCTAssertEqual(wallReading, rimReading)
        let planeReading = try await measure(plane)
        XCTAssertEqual(planeReading, .failed("Select a cylindrical or spherical face to measure its diameter."))
        document.setMeasurementMode(.automatic)
        guard case .reading(let area) = try await measure(wall) else { return XCTFail("Expected automatic area.") }
        XCTAssertEqual(area.mode, .area); XCTAssertEqual(area.magnitude, 10 * .pi * 8, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        guard case .reading(let diameter) = wallReading else { return XCTFail("Expected diameter.") }
        XCTAssertEqual(diameter.formatted(in: .inch, locale: Locale(identifier: "en_US_POSIX")), "0.393701 in")
    }

    func testBlueprintCalloutsSolveAgainWhenPendingAnchorsArrive() {
        let pinned = CADID(), selected = CADID(), meshes = [UUID()]
        func signature(_ resolved: Set<CADID>) -> BlueprintCalloutSignature {
            BlueprintCalloutSignature(requests: [selected, pinned], isResolved: { resolved.contains($0) }, meshes: meshes, unit: .mm)
        }
        XCTAssertNotEqual(signature([pinned]), signature([pinned, selected]))
        XCTAssertEqual(signature([pinned]), signature([pinned]))
    }

    @MainActor
    func testPinnedBlueprintDiameterUsesTheCurrentExactReferenceAndRejectsStaleOrdinals() async throws {
        let history = makeHistory(geometry: geometry)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(7, 3), radius: 5)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)

        let original = try XCTUnwrap(history.current.bodies.first), mesh = original.scene.mesh
        let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 8) < 1e-8 })
        let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
        let pick = SceneDocument.Pick(kind: .edge, version: original.version, key: "", meshOrdinal: rim.key)
        let selection = try XCTUnwrap(BlueprintDiameterSelection(pick: pick, body: original))
        let persistent = BlueprintDiameterReference(selection)
        let ordinalOnly = BlueprintDiameterReference(bodyID: original.id, source: .edge,
                                                      reference: .ordinal(rim.key, mesh: mesh.id))
        XCTAssertEqual(persistent.reference, .key(key))
        XCTAssertEqual(persistent.resolve(in: [original])?.ordinal, rim.key)
        XCTAssertEqual(ordinalOnly.resolve(in: [original])?.ordinal, rim.key)
        XCTAssertNil(persistent.resolve(in: []))
        let otherBody = EvaluatedBody(version: BodyVersion(CADID(), original.version.featureId), scene: original.scene)
        XCTAssertNil(persistent.resolve(in: [otherBody])); XCTAssertNil(ordinalOnly.resolve(in: [otherBody]))

        let remeshed = EvaluatedBody(version: original.version, scene: try await geometry.scene(for: original.scene.solid))
        XCTAssertNotEqual(remeshed.scene.mesh.id, mesh.id)
        XCTAssertTrue(remeshed.scene.mesh.circularEdges.contains { $0.key == rim.key })
        XCTAssertEqual(persistent.resolve(in: [remeshed])?.ordinal, rim.key)
        XCTAssertNil(ordinalOnly.resolve(in: [remeshed]))

        let translation = SIMD3<Double>(10, 15, 5)
        let move = Feature(.transform(.init(translation: translation)), inputs: [.target(original.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first)
        let resolved = try XCTUnwrap(persistent.resolve(in: [moved]))
        XCTAssertEqual(resolved.body.version, BodyVersion(original.id, move.id))
        let movedMesh = resolved.body.scene.mesh
        let movedRim = try XCTUnwrap(movedMesh.circularEdges.first { $0.key == resolved.ordinal })
        XCTAssertLessThan(simd_distance(movedMesh.worldPoint(movedRim.center), mesh.worldPoint(rim.center) + translation), 1e-8)
        let displayed = await resolved.callout(using: geometry)
        XCTAssertEqual(try XCTUnwrap(displayed).diameter, 10, accuracy: 1e-8)
        XCTAssertNil(ordinalOnly.resolve(in: [moved]))
    }

    @MainActor func testDistanceKeepsOnlyUnchangedVisibleEndpointsAcrossDocumentEdits() async throws {
        let history = makeHistory()
        for x in [0.0, 30.0, 60.0] {
            let profile = try await add(Feature.rectSketch(Point2(x, 0), Point2(x + 10, 10)), to: history)
            try await append(Feature.extrude(profile.id, distance: 2), to: history)
        }
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let original = try firstBody(in: document.part)
        document.selectBody(original.id)
        document.beginCommand(.transform)
        await document.applyCommand { $0.translation[0] = "3 mm" }
        let bodies = document.part.bodies
        func endpoint(_ body: EvaluatedBody) -> SceneDocument.Pick {
            .init(kind: .vertex, version: body.version, key: body.scene.mesh.vertexReferences[1] ?? "", meshOrdinal: 1)
        }
        let a = endpoint(bodies[0]), b = endpoint(bodies[1])
        document.measure()
        document.setMeasurementMode(.distance)
        document.selectCurrent(a)
        document.select(b, additive: true, generation: document.viewportGeneration)
        await document.waitForMeasurement()
        guard case .reading(let reading) = document.measurement else { return XCTFail("Expected a distance reading.") }
        XCTAssertEqual(reading.mode, .distance); XCTAssertGreaterThan(reading.magnitude, 0)
        document.select(nil, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [a, b]); XCTAssertEqual(document.measurement, .reading(reading))
        let other = bodies[2].id, staleGeneration = document.viewportGeneration
        document.toggleBodyVisibility(other)
        await document.waitUntilIdle()
        XCTAssertNotEqual(document.viewportGeneration, staleGeneration)
        document.select(endpoint(bodies[2]), additive: true, generation: staleGeneration)
        XCTAssertEqual(document.picks, [a, b]); XCTAssertEqual(document.measurement, .reading(reading))
        XCTAssertEqual(document.renameBody(other, to: "Reference plate"), "Reference plate")
        await document.waitUntilIdle()
        XCTAssertEqual(document.measurement, .reading(reading))
        document.toggleBodyVisibility(bodies[0].id)
        await document.waitUntilIdle()
        XCTAssertEqual(document.picks, [b]); XCTAssertEqual(document.measurement, .ready)
        document.undo()
        XCTAssertEqual(document.picks, [b], "Showing the body again must not restore a dropped endpoint.")
        document.select(a, additive: true, generation: document.viewportGeneration)
        document.undo() // Rename
        document.undo() // Visibility of the unrelated body
        XCTAssertEqual(document.picks, [b, a])
        document.undo() // Move / Rotate
        XCTAssertEqual(document.part.bodies.first?.version, original.version); XCTAssertEqual(document.picks, [b])
        XCTAssertEqual(document.measurement, .ready)
    }

    @MainActor func testFaceDistanceMeasuresTrimmedSupportsAndRejectsInvalidReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func extrude(_ draft: SketchDraft, height: Double) async throws -> EvaluatedBody {
            let profile = Feature.sketch(draft), extrusion = Feature.extrude(profile.id, distance: height)
            try await append([profile, extrusion], to: history)
            return try bodyFor(extrusion.id, in: history)
        }
        let plate = try await extrude(SketchDraft.rectangle(.zero, Point2(10, 10)), height: 4)
        let offset = try await extrude(SketchDraft.rectangle(Point2(13, 12), Point2(19, 18)), height: 7)
        let cylinder = try await extrude(SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 5), radius: 4))]), height: 8)
        let plateSolid = plate.scene.solid, offsetSolid = offset.scene.solid
        let top = try await plate.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let bottom = try await plate.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let right = try await plate.planarFace(normal: SIMD3(1, 0, 0), geometry: service)
        let offsetTop = try await offset.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let offsetOrdinal = try XCTUnwrap(offset.scene.mesh.faceReferences.first { $0.value == offsetTop }?.key)
        let curvedOrdinal = try XCTUnwrap(Set(cylinder.scene.mesh.faceKeys).subtracting(cylinder.scene.mesh.planarFaceKeys).first)
        let thickness = try await service.faceDistance(plateSolid, key: bottom, to: plateSolid, targetKey: top)
        XCTAssertEqual(thickness.distance, 4, accuracy: 1e-8)
        assertDistance(thickness.secondPoint - thickness.firstPoint, SIMD3(0, 0, 4), accuracy: 1e-8)
        let contact = try await service.faceDistance(plateSolid, key: top, to: plateSolid, targetKey: right)
        XCTAssertEqual(contact.distance, 0, accuracy: 1e-8)
        assertDistance(contact.firstPoint, contact.secondPoint, accuracy: 1e-7)
        let gap = try await service.faceDistance(plateSolid, key: top, to: offsetSolid, targetKey: "", targetMeshOrdinal: offsetOrdinal)
        XCTAssertEqual(gap.distance, sqrt(22), accuracy: 1e-8)
        assertDistance(gap.firstPoint, SIMD3(10, 10, 4), accuracy: 1e-8)
        assertDistance(gap.secondPoint, SIMD3(13, 12, 7), accuracy: 1e-8)
        let reversed = try await service.faceDistance(offsetSolid, key: offsetTop, to: plateSolid, targetKey: top)
        XCTAssertEqual(reversed.distance, gap.distance, accuracy: 1e-8)
        assertDistance(reversed.firstPoint, gap.secondPoint, accuracy: 1e-8)
        assertDistance(reversed.secondPoint, gap.firstPoint, accuracy: 1e-8)
        let curvedGap = try await service.faceDistance(plateSolid, key: right,
                                                        to: cylinder.scene.solid, targetKey: "", targetMeshOrdinal: curvedOrdinal)
        XCTAssertEqual(curvedGap.distance, 16, accuracy: 1e-7)
        assertDistance(curvedGap.secondPoint - curvedGap.firstPoint, SIMD3(16, 0, 0), accuracy: 1e-7)
        let plateOrdinal = try XCTUnwrap(plate.scene.mesh.faceReferences.first { $0.value == top }?.key)
        try await assertGeometryFailure("Selecting the same face through a second reference should fail.") {
            _ = try await service.faceDistance(plateSolid, key: top, to: plateSolid, targetKey: "", targetMeshOrdinal: plateOrdinal)
        } verify: { failure in XCTAssertEqual(failure.kind, .invalidInput) }
        try await assertGeometryFailure("A missing face must fail.") {
            _ = try await service.faceDistance(plateSolid, key: top, to: offsetSolid, targetKey: "unavailable-face")
        } verify: { failure in XCTAssertEqual(failure.kind, .reference) }
    }

    @MainActor func testEdgeDistanceUsesFiniteTrimsAndPreservesWorldWitnessOrder() async throws {
        let service = geometry, origin = SIMD3<Double>(74_000, -51_000, 32_000)
        func box(_ width: Double, _ depth: Double, _ height: Double, at location: SIMD3<Double>) async throws -> SolidScene {
            let solid = try await service.box(width: width, depth: depth, height: height)
            return try await service.scene(for: service.transform(solid, by: .init(translation: location)))
        }
        func straightEdge(_ scene: SolidScene, from start: SIMD3<Double>, to end: SIMD3<Double>) throws -> UInt32 {
            try XCTUnwrap(scene.mesh.edges.first { edge in
                guard edge.isStraight, let first = scene.mesh.edgePoints[edge.points].first,
                      let last = scene.mesh.edgePoints[edge.points].last else { return false }
                let a = scene.mesh.worldPoint(first), b = scene.mesh.worldPoint(last)
                return min(simd_distance(a, start) + simd_distance(b, end),
                           simd_distance(a, end) + simd_distance(b, start)) < 1e-7
            }?.key, "No straight edge joins \(start) and \(end).")
        }
        func topRoundEdge(_ scene: SolidScene, radius: Double) throws -> UInt32 {
            try XCTUnwrap(scene.mesh.circularEdges.first {
                abs($0.radius - radius) < 1e-7 && abs(scene.mesh.worldPoint($0.center).z - 4) < 1e-7
            }?.key)
        }

        let rectangle = try SketchDraft.rectangle(.zero, Point2(10, 8))
        let prisms = try await service.extrude(rectangle, frame: SketchFrame(.xy), distance: 4)
        let first = try await service.scene(for: service.transform(XCTUnwrap(prisms.first?.solid), by: .init(translation: origin)))
        let second = try await box(6, 4, 7, at: origin + SIMD3(13, 2, 0))
        let firstEnd = origin + SIMD3(10, 0, 4), secondStart = origin + SIMD3(13, 2, 7)
        let firstOrdinal = try straightEdge(first, from: origin + SIMD3(0, 0, 4), to: firstEnd)
        let firstKey = try XCTUnwrap(first.mesh.edgeReferences[firstOrdinal])
        let secondOrdinal = try straightEdge(second, from: secondStart, to: origin + SIMD3(19, 2, 7))
        let gap = try await service.edgeDistance(first.solid, key: firstKey,
                                                 to: second.solid, targetKey: "", targetMeshOrdinal: secondOrdinal)
        XCTAssertEqual(gap.distance, sqrt(22), accuracy: 1e-8)
        assertDistance(gap.firstPoint, firstEnd, accuracy: 1e-8)
        assertDistance(gap.secondPoint, secondStart, accuracy: 1e-8)
        let reverse = try await service.edgeDistance(second.solid, key: "", meshOrdinal: secondOrdinal,
                                                     to: first.solid, targetKey: firstKey)
        XCTAssertEqual(reverse.distance, gap.distance, accuracy: 1e-8)
        assertDistance(reverse.firstPoint, gap.secondPoint, accuracy: 1e-8)
        assertDistance(reverse.secondPoint, gap.firstPoint, accuracy: 1e-8)

        let adjacent = try straightEdge(first, from: firstEnd, to: origin + SIMD3(10, 8, 4))
        let endpoint = try await service.edgeDistance(first.solid, key: firstKey,
                                                      to: first.solid, targetKey: "", targetMeshOrdinal: adjacent)
        XCTAssertEqual(endpoint.distance, 0)
        assertDistance(endpoint.firstPoint, firstEnd, accuracy: 1e-8)
        assertDistance(endpoint.secondPoint, firstEnd, accuracy: 1e-8)
        let crossing = try await box(2, 6, 4, at: origin + SIMD3(5, -3, 0))
        let crossed = try straightEdge(crossing, from: origin + SIMD3(5, -3, 4), to: origin + SIMD3(5, 3, 4))
        let interior = try await service.edgeDistance(first.solid, key: firstKey,
                                                      to: crossing.solid, targetKey: "", targetMeshOrdinal: crossed)
        XCTAssertEqual(interior.distance, 0)
        assertDistance(interior.firstPoint, origin + SIMD3(5, 0, 4), accuracy: 1e-8)
        assertDistance(interior.secondPoint, interior.firstPoint, accuracy: 1e-8)

        let arc = SketchEntity(.arc(center: .zero, radius: 4, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(-4, 0), Point2(4, 0)))
        let halfDisk = try await service.extrude(SketchDraft(entities: [arc, chord]), frame: SketchFrame(.xy), distance: 4)
        let imported = try await roundTripSTEP(try XCTUnwrap(halfDisk.first?.solid), geometry: service)
        let trimmed = try await service.scene(for: imported), trimOrdinal = try topRoundEdge(trimmed, radius: 4)
        let below = try await box(1, 1, 4, at: SIMD3(0, -6, 0))
        let belowOrdinal = try straightEdge(below, from: SIMD3(0, -6, 4), to: SIMD3(1, -6, 4))
        let arcGap = try await service.edgeDistance(trimmed.solid, key: "", meshOrdinal: trimOrdinal,
                                                    to: below.solid, targetKey: "", targetMeshOrdinal: belowOrdinal)
        XCTAssertEqual(arcGap.distance, sqrt(45), accuracy: 1e-7)
        assertDistance(arcGap.firstPoint, SIMD3(4, 0, 4), accuracy: 1e-7)
        assertDistance(arcGap.secondPoint, SIMD3(1, -6, 4), accuracy: 1e-7)

        let disks = try await service.extrude(.circleDraft(Point2(0, 10), radius: 2), frame: SketchFrame(.xy), distance: 4)
        let periodic = try await service.scene(for: XCTUnwrap(disks.first?.solid))
        let periodicOrdinal = try topRoundEdge(periodic, radius: 2)
        let curveGap = try await service.edgeDistance(trimmed.solid, key: "", meshOrdinal: trimOrdinal,
                                                      to: periodic.solid, targetKey: "", targetMeshOrdinal: periodicOrdinal)
        XCTAssertEqual(curveGap.distance, 4, accuracy: 1e-7)
        assertDistance(curveGap.firstPoint, SIMD3(0, 4, 4), accuracy: 1e-7)
        assertDistance(curveGap.secondPoint, SIMD3(0, 8, 4), accuracy: 1e-7)

        try await assertGeometryFailure("Selecting the same edge through another reference should fail.") {
            _ = try await service.edgeDistance(first.solid, key: firstKey,
                                               to: first.solid, targetKey: "", targetMeshOrdinal: firstOrdinal)
        } verify: { failure in XCTAssertEqual(failure.kind, .invalidInput) }
        let coincident = try await service.edgeDistance(first.solid, key: firstKey,
                                                        to: first.solid, targetKey: "", targetMeshOrdinal: firstOrdinal,
                                                        distinctOccurrences: true)
        XCTAssertEqual(coincident.distance, 0)
        assertDistance(coincident.firstPoint, coincident.secondPoint, accuracy: 1e-8)
        try await assertGeometryFailure("A missing edge must fail.") {
            _ = try await service.edgeDistance(first.solid, key: firstKey, to: second.solid, targetKey: "unavailable-edge")
        } verify: { failure in XCTAssertEqual(failure.kind, .reference) }
    }

    @MainActor func testMixedDistanceLetsViewportReplaceAndRemoveEitherEndpoint() async throws {
        let history = makeHistory(geometry: geometry), stock = try Feature.rectSketch(.zero, Point2(24, 16))
        try await append([stock, .extrude(stock.id, distance: 8)], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry, assertNoError: false)
        let body = try document.firstBody(), baseline = document.part.package.manifest
        var camera = document.camera
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 800, height: 600)

        @discardableResult
        func click(_ world: SIMD3<Double>, kind: SceneDocument.Pick.Kind, shift: Bool = false) throws -> SceneDocument.Pick {
            let hit = ViewportPick.findSelection(point: camera.screenPoint(world, in: size), size: size, camera: camera,
                                                 bodies: [body], kind: document.measurementPickKind,
                                                 additionalKind: document.additionalMeasurementViewportPickKind)
            guard case .solid(let pick)? = hit else { return try XCTUnwrap(nil, "Expected a \(kind) at \(world)") }
            XCTAssertEqual(pick.kind, kind)
            document.select(pick, additive: shift, generation: document.viewportGeneration)
            return pick
        }

        document.measureVertexEdgeDistance()
        try click(SIMD3(0, 0, 8), kind: .vertex)
        let edge = try click(SIMD3(12, 16, 8), kind: .edge, shift: true)
        let corner = try click(SIMD3(24, 0, 8), kind: .vertex, shift: true)
        XCTAssertEqual(document.picks, [corner, edge])
        try click(SIMD3(12, 16, 8), kind: .edge, shift: true)
        XCTAssertEqual(document.picks, [corner]); XCTAssertEqual(document.measurementPickKind, .edge)

        document.setDistanceSource(.vertexFace)
        let face = try click(SIMD3(12, 8, 8), kind: .face, shift: true)
        try click(SIMD3(24, 0, 8), kind: .vertex, shift: true)
        XCTAssertEqual(document.picks, [face])
        let differentCorner = try click(SIMD3(0, 16, 8), kind: .vertex, shift: true)
        XCTAssertEqual(document.picks, [face, differentCorner])

        document.setDistanceSource(.edgeFace)
        try click(SIMD3(12, 16, 8), kind: .edge, shift: true)
        XCTAssertEqual(document.picks, [face, edge])
        let otherEdge = try click(SIMD3(12, 0, 8), kind: .edge, shift: true)
        XCTAssertEqual(document.picks, [face, otherEdge])
        try click(SIMD3(12, 8, 8), kind: .face, shift: true)
        XCTAssertEqual(document.picks, [otherEdge]); XCTAssertNil(document.additionalMeasurementViewportPickKind)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testVertexEdgeDistanceUsesFiniteTrimsAndReturnsOrderedWorldWitnesses() async throws {
        let service = geometry, origin = SIMD3<Double>(74_000, -51_000, 32_000)
        func place(_ solid: Solid, at offset: SIMD3<Double> = .zero) async throws -> SolidScene {
            try await service.scene(for: service.transform(solid, by: .init(translation: origin + offset)))
        }
        func vertex(in scene: SolidScene, at offset: SIMD3<Double>) throws -> UInt32 {
            let index = try XCTUnwrap(scene.mesh.corners.firstIndex {
                simd_distance(scene.mesh.worldPoint($0), origin + offset) < 1e-8
            })
            return UInt32(index + 1)
        }

        let rectangle = try SketchDraft.rectangle(.zero, Point2(10, 8))
        let prisms = try await service.extrude(rectangle, frame: SketchFrame(.xy), distance: 4)
        let stock = try await place(XCTUnwrap(prisms.first?.solid))
        let start = SIMD3<Double>(0, 0, 4), end = SIMD3<Double>(10, 0, 4)
        let line = try XCTUnwrap(stock.mesh.edges.first { edge in
            guard edge.isStraight, let first = stock.mesh.edgePoints[edge.points].first,
                  let last = stock.mesh.edgePoints[edge.points].last else { return false }
            let a = stock.mesh.worldPoint(first) - origin, b = stock.mesh.worldPoint(last) - origin
            return min(simd_distance(a, start) + simd_distance(b, end),
                       simd_distance(a, end) + simd_distance(b, start)) < 1e-7
        }?.key)
        let lineKey = try XCTUnwrap(stock.mesh.edgeReferences[line])

        let arc = SketchEntity(.arc(center: .zero, radius: 4, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(-4, 0), Point2(4, 0)))
        let halfDisks = try await service.extrude(SketchDraft(entities: [arc, chord]), frame: SketchFrame(.xy), distance: 4)
        let imported = try await roundTripSTEP(try XCTUnwrap(halfDisks.first?.solid), geometry: service)
        let halfDisk = try await place(imported)
        let topArc = try XCTUnwrap(halfDisk.mesh.circularEdges.first {
            abs($0.radius - 4) < 1e-7 && abs(halfDisk.mesh.worldPoint($0.center).z - origin.z - 4) < 1e-7
        }?.key)

        let box = try await service.box(width: 1, depth: 1, height: 1)
        func checkGap(from probe: SIMD3<Double>, to target: SolidScene, key: String, ordinal: UInt32? = nil,
                      expectedClosest: SIMD3<Double>, expectedDistance: Double,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
            let body = try await place(box, at: probe)
            let reading = try await service.vertexEdgeDistance(body.solid, vertexKey: "", vertexMeshOrdinal: vertex(in: body, at: probe),
                                                               to: target.solid, edgeKey: key, edgeMeshOrdinal: ordinal)
            XCTAssertEqual(reading.distance, expectedDistance, accuracy: 1e-7, file: file, line: line)
            assertDistance(reading.vertexPoint, origin + probe, accuracy: 1e-7, file: file, line: line)
            assertDistance(reading.edgePoint, origin + expectedClosest, accuracy: 1e-7, file: file, line: line)
        }

        try await checkGap(from: SIMD3(5, -3, 8), to: stock, key: lineKey, expectedClosest: SIMD3(5, 0, 4), expectedDistance: 5)
        try await checkGap(from: SIMD3(13, -3, 8), to: stock, key: lineKey, expectedClosest: end, expectedDistance: sqrt(34))
        let lineContact = SIMD3<Double>(5, 0, 4)
        try await checkGap(from: lineContact, to: stock, key: lineKey, expectedClosest: lineContact, expectedDistance: 0)

        let arcContact = SIMD3<Double>(0, 4, 4)
        try await checkGap(from: SIMD3(0, 7, 8), to: halfDisk, key: "", ordinal: topArc,
                           expectedClosest: arcContact, expectedDistance: 5)
        try await checkGap(from: SIMD3(3, -4, 4), to: halfDisk, key: "", ordinal: topArc,
                           expectedClosest: SIMD3(4, 0, 4), expectedDistance: sqrt(17))
        try await checkGap(from: arcContact, to: halfDisk, key: "", ordinal: topArc, expectedClosest: arcContact, expectedDistance: 0)

        let corner = try vertex(in: stock, at: end), cornerKey = try XCTUnwrap(stock.mesh.vertexReferences[corner])
        let endpoint = try await service.vertexEdgeDistance(stock.solid, vertexKey: cornerKey, to: stock.solid, edgeKey: lineKey)
        XCTAssertEqual(endpoint.distance, 0)
        assertDistance(endpoint.vertexPoint, origin + end, accuracy: 1e-8)
        assertDistance(endpoint.edgePoint, endpoint.vertexPoint, accuracy: 1e-8)

        try await assertGeometryFailure("A stale vertex name should fail even with a valid snapshot ordinal.") {
            _ = try await service.vertexEdgeDistance(stock.solid, vertexKey: "stale-vertex", vertexMeshOrdinal: corner,
                                                     to: stock.solid, edgeKey: lineKey)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference); XCTAssertTrue(failure.message.contains("selected vertex"))
        }
        try await assertGeometryFailure("A stale edge name should fail even with a valid snapshot ordinal.") {
            _ = try await service.vertexEdgeDistance(stock.solid, vertexKey: cornerKey,
                                                     to: stock.solid, edgeKey: "stale-edge", edgeMeshOrdinal: line)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.edges])
        }
    }

    @MainActor func testVertexFaceDistanceUsesOpeningsAndCurvedTrims() async throws {
        let service = geometry, origin = SIMD3<Double>(74_000, -51_000, 32_000)
        let annulus = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 6)),
                                             SketchEntity(.circle(center: .zero, radius: 3))])
        let rings = try await service.extrude(annulus, frame: SketchFrame(.xy), distance: 8)
        let imported = try await roundTripSTEP(try XCTUnwrap(rings.first?.solid), geometry: service)
        let ring = try await service.scene(for: service.transform(imported, by: .init(translation: origin)))
        var top: UInt32?, outerWall: UInt32?
        for ordinal in Set(ring.mesh.faceKeys) {
            if ring.mesh.planarFaceKeys.contains(ordinal) {
                let (_, centroid) = try await service.measure(ring.solid, key: "", kind: .area, meshOrdinal: ordinal)
                if abs(centroid.z - origin.z - 8) < 1e-8 { top = ordinal }
            } else {
                let diameter = try await service.diameter(of: ring.solid, key: "", source: .face, meshOrdinal: ordinal)
                if abs(diameter - 12) < 1e-8 { outerWall = ordinal }
            }
        }
        let topFace = try XCTUnwrap(top), cylindricalFace = try XCTUnwrap(outerWall)

        let box = try await service.box(width: 1, depth: 1, height: 1)
        func measure(at offset: SIMD3<Double>, to face: UInt32, vertexKey: String? = nil) async throws
            -> (distance: Double, vertexPoint: SIMD3<Double>, facePoint: SIMD3<Double>) {
            let probe = try await service.scene(for: service.transform(box, by: .init(translation: origin + offset)))
            let corner = try XCTUnwrap(probe.mesh.corners.firstIndex {
                simd_distance(probe.mesh.worldPoint($0), origin + offset) < 1e-8
            })
            return try await service.vertexFaceDistance(probe.solid, vertexKey: vertexKey ?? "", vertexMeshOrdinal: UInt32(corner + 1),
                                                        to: ring.solid, faceKey: "", faceMeshOrdinal: face)
        }

        let overOpening = try await measure(at: SIMD3(1, 0, 8), to: topFace)
        XCTAssertEqual(overOpening.distance, 2, accuracy: 1e-8)
        assertDistance(overOpening.vertexPoint, origin + SIMD3(1, 0, 8), accuracy: 1e-8)
        assertDistance(overOpening.facePoint, origin + SIMD3(3, 0, 8), accuracy: 1e-8)

        let contact = try await measure(at: SIMD3(4, 0, 8), to: topFace)
        XCTAssertEqual(contact.distance, 0)
        assertDistance(contact.vertexPoint, contact.facePoint, accuracy: 1e-8)

        let radial = try await measure(at: SIMD3(10, 0, 6), to: cylindricalFace)
        XCTAssertEqual(radial.distance, 4, accuracy: 1e-8)
        assertDistance(radial.facePoint, origin + SIMD3(6, 0, 6), accuracy: 1e-8)

        let pastCylinder = try await measure(at: SIMD3(10, 0, 11), to: cylindricalFace)
        XCTAssertEqual(pastCylinder.distance, 5, accuracy: 1e-8)
        assertDistance(pastCylinder.facePoint, origin + SIMD3(6, 0, 8), accuracy: 1e-8)

        try await assertGeometryFailure("A stale persistent vertex must fail instead of using an ordinal.") {
            _ = try await measure(at: SIMD3(1, 0, 8), to: topFace, vertexKey: "missing-vertex")
        } verify: { failure in XCTAssertEqual(failure.kind, .reference) }
    }

    @MainActor func testEdgeFaceDistanceUsesFiniteTrimsAndFindsInteriorContact() async throws {
        let service = geometry, origin = SIMD3<Double>(74_000, -51_000, 32_000)
        func place(_ solid: Solid, at offset: SIMD3<Double>) async throws -> SolidScene {
            try await service.scene(for: service.transform(solid, by: .init(translation: origin + offset)))
        }
        func edge(_ scene: SolidScene, from start: SIMD3<Double>, to end: SIMD3<Double>) throws -> UInt32 {
            try XCTUnwrap(scene.mesh.edges.first { candidate in
                guard candidate.isStraight, let first = scene.mesh.edgePoints[candidate.points].first,
                      let last = scene.mesh.edgePoints[candidate.points].last else { return false }
                let a = scene.mesh.worldPoint(first), b = scene.mesh.worldPoint(last)
                return min(simd_distance(a, start) + simd_distance(b, end),
                           simd_distance(a, end) + simd_distance(b, start)) < 1e-7
            }?.key)
        }
        let profile = try SketchDraft.rectangle(.zero, Point2(10, 8))
        let extruded = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 4)
        let finiteEdge = try await place(XCTUnwrap(extruded.first?.solid), at: .zero)
        let edgeEnd = origin + SIMD3(10, 0, 4)
        let ordinal = try edge(finiteEdge, from: origin + SIMD3(0, 0, 4), to: edgeEnd)
        let key = try XCTUnwrap(finiteEdge.mesh.edgeReferences[ordinal])

        let faceBody = try await place(service.box(width: 6, depth: 4, height: 7), at: SIMD3(13, 2, 0))
        func upperFaceOrdinal(_ scene: SolidScene, height: Double) async throws -> UInt32 {
            for index in scene.mesh.planarFaceKeys {
                let (_, centroid) = try await service.measure(scene.solid, key: "", kind: .area, meshOrdinal: index)
                if abs(centroid.z - height) < 1e-7 { return index }
            }
            return try XCTUnwrap(nil as UInt32?, "Expected a planar face at Z \(height).")
        }
        let top = try await upperFaceOrdinal(faceBody, height: origin.z + 7)
        let gap = try await service.edgeFaceDistance(finiteEdge.solid, edgeKey: key,
                                                        to: faceBody.solid, faceKey: "", faceMeshOrdinal: top)
        XCTAssertEqual(gap.distance, sqrt(22), accuracy: 1e-8)
        assertDistance(gap.edgePoint, edgeEnd, accuracy: 1e-8)
        assertDistance(gap.facePoint, origin + SIMD3(13, 2, 7), accuracy: 1e-8)

        let crossing = try await place(service.box(width: 2, depth: 2, height: 8), at: SIMD3(14, 3, 3))
        let vertical = try edge(crossing, from: origin + SIMD3(14, 3, 3), to: origin + SIMD3(14, 3, 11))
        let interior = try await service.edgeFaceDistance(crossing.solid, edgeKey: "", edgeMeshOrdinal: vertical,
                                                             to: faceBody.solid, faceKey: "", faceMeshOrdinal: top)
        XCTAssertEqual(interior.distance, 0)
        assertDistance(interior.edgePoint, origin + SIMD3(14, 3, 7), accuracy: 1e-8)
        assertDistance(interior.facePoint, interior.edgePoint, accuracy: 1e-8)

        let coplanar = try await place(service.box(width: 12, depth: 1, height: 7), at: SIMD3(10, 4, 0))
        let horizontal = try edge(coplanar, from: origin + SIMD3(10, 4, 7), to: origin + SIMD3(22, 4, 7))
        let overlap = try await service.edgeFaceDistance(coplanar.solid, edgeKey: "", edgeMeshOrdinal: horizontal,
                                                            to: faceBody.solid, faceKey: "", faceMeshOrdinal: top)
        XCTAssertEqual(overlap.distance, 0)
        XCTAssertTrue((origin.x + 13 - 1e-7...origin.x + 19 + 1e-7).contains(overlap.edgePoint.x))
        XCTAssertEqual(overlap.edgePoint.y, origin.y + 4, accuracy: 1e-8)
        XCTAssertEqual(overlap.edgePoint.z, origin.z + 7, accuracy: 1e-8)
        assertDistance(overlap.facePoint, overlap.edgePoint, accuracy: 1e-8)

        let annulus = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 6)),
                                              SketchEntity(.circle(center: .zero, radius: 3))])
        let rings = try await service.extrude(annulus, frame: SketchFrame(.xy), distance: 4)
        let ring = try await place(XCTUnwrap(rings.first?.solid), at: .zero)
        let ringTop = try await upperFaceOrdinal(ring, height: origin.z + 4)
        let overHole = try await place(service.box(width: 1, depth: 1, height: 4), at: .zero)
        let overHoleEdge = try edge(overHole, from: origin + SIMD3(0, 0, 4), to: origin + SIMD3(1, 0, 4))
        let holeGap = try await service.edgeFaceDistance(overHole.solid, edgeKey: "", edgeMeshOrdinal: overHoleEdge,
                                                            to: ring.solid, faceKey: "", faceMeshOrdinal: ringTop)
        XCTAssertEqual(holeGap.distance, 2, accuracy: 1e-8)
        assertDistance(holeGap.edgePoint, origin + SIMD3(1, 0, 4), accuracy: 1e-8)
        assertDistance(holeGap.facePoint, origin + SIMD3(3, 0, 4), accuracy: 1e-8)

        try await assertGeometryFailure("A missing edge must identify the edge selection.") {
            _ = try await service.edgeFaceDistance(finiteEdge.solid, edgeKey: "missing-edge",
                                                     to: faceBody.solid, faceKey: "", faceMeshOrdinal: top)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.edges])
        }
        try await assertGeometryFailure("A missing face must identify the face selection.") {
            _ = try await service.edgeFaceDistance(finiteEdge.solid, edgeKey: key, to: faceBody.solid, faceKey: "missing-face")
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.faces])
        }
    }

    @MainActor func testEdgeFaceDistanceUsesAnImportedArcAndTrimmedCylinder() async throws {
        let service = geometry, arc = SketchEntity(.arc(center: .zero, radius: 4, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(-4, 0), Point2(4, 0)))
        let halfDisks = try await service.extrude(SketchDraft(entities: [arc, chord]), frame: SketchFrame(.xy), distance: 8)
        let imported = try await roundTripSTEP(try XCTUnwrap(halfDisks.first?.solid), geometry: service)
        let scene = try await service.scene(for: imported)
        let upperArc = try XCTUnwrap(scene.mesh.circularEdges.first {
            abs($0.radius - 4) < 1e-7 && abs(scene.mesh.worldPoint($0.center).z - 8) < 1e-7
        })
        let disks = try await service.extrude(.circleDraft(Point2(0, -10), radius: 2), frame: SketchFrame(.xy), distance: 4)
        let cylinder = try await service.scene(for: XCTUnwrap(disks.first?.solid))
        let curvedFace = try XCTUnwrap(Set(cylinder.mesh.faceKeys).subtracting(cylinder.mesh.planarFaceKeys).first)
        let gap = try await service.edgeFaceDistance(scene.solid, edgeKey: "", edgeMeshOrdinal: upperArc.key,
                                                       to: cylinder.solid, faceKey: "", faceMeshOrdinal: curvedFace)
        XCTAssertEqual(gap.distance, hypot(sqrt(116) - 2, 4), accuracy: 1e-7)
        XCTAssertEqual(abs(gap.edgePoint.x), 4, accuracy: 1e-7); XCTAssertEqual(gap.edgePoint.y, 0, accuracy: 1e-7)
        XCTAssertEqual(gap.edgePoint.z, 8, accuracy: 1e-7)
        let center = SIMD3<Double>(0, -10, 4), radial = SIMD3<Double>(gap.edgePoint.x, gap.edgePoint.y + 10, 0)
        assertDistance(gap.facePoint, center + 2 * simd_normalize(radial), accuracy: 1e-7)
    }

    @MainActor func testFaceDistanceKeepsPreselectedFacesAndLeavesDocumentHistoryIntact() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let draft = try SketchDraft.rectangle(.zero, Point2(12, 8))
        let profile = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(profile.id, distance: 6.35), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let original = document.part.package.manifest, body = try document.firstBody()
        let bottom = try await body.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let top = try await body.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let first = SceneDocument.Pick(kind: .face, version: body.version, key: bottom)
        let second = SceneDocument.Pick(kind: .face, version: body.version, key: top)
        let vertex = SceneDocument.Pick(kind: .vertex, version: body.version, key: "", meshOrdinal: 1)
        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        document.measureFaceDistance()
        XCTAssertEqual(document.measurementMode, .distance); XCTAssertEqual(document.distanceSource, .faces)
        XCTAssertEqual(document.measurementPickKind, .face); XCTAssertEqual(document.picks, [first, second])
        document.select(vertex, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [first, second])
        await document.waitForMeasurement()
        guard case .reading(let reading) = document.measurement else {
            return XCTFail("Expected a face distance, received \(document.measurement).")
        }
        XCTAssertEqual(reading.mode, .distance); XCTAssertEqual(reading.magnitude, 6.35, accuracy: 1e-8)
        XCTAssertEqual(reading.formatted(in: .inch, locale: Locale(identifier: "en_US_POSIX")), "0.25 in")
        let span = try XCTUnwrap(reading.span)
        assertDistance(span.delta, SIMD3(0, 0, 6.35), accuracy: 1e-8)
        document.setDistanceSource(.vertices)
        XCTAssertEqual(document.distanceSource, .vertices); XCTAssertEqual(document.measurementPickKind, .vertex)
        XCTAssertTrue(document.picks.isEmpty); XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.part.package.manifest, original); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testCenterDistanceUsesAnalyticRimsAcrossPlacedBodiesWithoutChangingHistory() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let stock = try Feature.rectSketch(.zero, Point2(60, 40)), blank = Feature.extrude(stock.id, distance: 8)
        try await append([stock, blank], to: history)
        let blankVersion = try XCTUnwrap(history.current.bodies.first?.version)
        let notch = SketchDraft(entities: [SketchEntity(.circle(center: Point2(60, 20), radius: 3))])
        let notchSketch = Feature.sketch(notch)
        let pocket = Feature.extrude(notchSketch.id, distance: 8, mode: .cut, extraInputs: [.target(blankVersion)])
        try await append([notchSketch, pocket], to: history)
        let disk = SketchDraft.circleDraft(.zero, radius: 2), diskSketch = Feature.sketch(disk)
        let diskSolid = Feature.extrude(diskSketch.id, distance: 4)
        try await append([diskSketch, diskSolid], to: history)
        let diskVersion = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == diskSolid.id }?.version)
        let placement = RigidTransform(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(72, 38, 20))
        let move = try await add(.transform(placement), inputs: [.target(diskVersion)], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let baseline = document.part.package.manifest
        let plate = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == pocket.id })
        let placedDisk = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == move.id })
        func roundEdge(on body: EvaluatedBody, axis: Int, coordinate: Double, length expected: Double)
            async throws -> (ordinal: UInt32, centroid: SIMD3<Double>) {
            for edge in body.scene.mesh.edges where edge.isCircular {
                let (length, centroid) = try await service.measure(body.scene.solid, key: "", kind: .length, meshOrdinal: edge.key)
                if abs(length - expected) < 1e-7, abs(centroid[axis] - coordinate) < 1e-7 { return (edge.key, centroid) }
            }
            return try XCTUnwrap(nil, "No matching circular edge at \(coordinate).")
        }
        let arc = try await roundEdge(on: plate, axis: 2, coordinate: 8, length: 3 * .pi)
        let rim = try await roundEdge(on: placedDisk, axis: 1, coordinate: 34, length: 4 * .pi)
        let arcKey = try XCTUnwrap(plate.scene.mesh.edgeReferences[arc.ordinal])
        let arcCenter = try await service.circularEdgeCenter(plate.scene.solid, key: arcKey)
        let rimCenter = try await service.circularEdgeCenter(placedDisk.scene.solid, key: "", meshOrdinal: rim.ordinal)
        assertDistance(arcCenter, SIMD3(60, 20, 8), accuracy: 1e-8)
        assertDistance(rimCenter, SIMD3(72, 34, 20), accuracy: 1e-8)
        XCTAssertEqual(arcCenter.x - arc.centroid.x, 6 / .pi, accuracy: 1e-8)
        let line = try XCTUnwrap(plate.scene.mesh.edges.first(where: \.isStraight))
        try await assertGeometryFailure("A straight edge has no circle center.") {
            _ = try await service.circularEdgeCenter(plate.scene.solid, key: "", meshOrdinal: line.key)
        } verify: { failure in XCTAssertEqual(failure.kind, .invalidInput); XCTAssertTrue(failure.message.localizedCaseInsensitiveContains("circular")) }
        let first = SceneDocument.Pick(kind: .edge, version: plate.version, key: arcKey)
        let second = SceneDocument.Pick(kind: .edge, version: placedDisk.version, key: "", meshOrdinal: rim.ordinal)
        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        let commands = CommandSearch.Command.matching("measure center distance", in: document)
        XCTAssertTrue(commands.contains(.measureCenterDistance))
        CommandSearch.Command.measureCenterDistance.run(in: document)
        XCTAssertEqual(document.measurementMode, .distance); XCTAssertEqual(document.distanceSource, .circleCenters)
        XCTAssertEqual(document.measurementPickKind, .edge); XCTAssertEqual(document.picks, [first, second])
        func currentReading() async throws -> MeasurementReading {
            let state = await document.waitForMeasurement()
            if case .reading(let result) = state { return result }
            return try XCTUnwrap(nil, "Expected center distance, received \(state).")
        }
        let reading = try await currentReading(), span = try XCTUnwrap(reading.span)
        XCTAssertEqual(reading.mode, .distance); XCTAssertEqual(reading.magnitude, 22, accuracy: 1e-8)
        XCTAssertEqual(reading.formatted(in: .cm, locale: Locale(identifier: "en_US_POSIX")), "2.2 cm")
        assertDistance(span.first, arcCenter, accuracy: 1e-8)
        assertDistance(span.second, rimCenter, accuracy: 1e-8)
        assertDistance(span.delta, SIMD3(12, 14, 12), accuracy: 1e-8)
        let straight = SceneDocument.Pick(kind: .edge, version: plate.version, key: "", meshOrdinal: line.key)
        document.select(straight, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [first, second]); XCTAssertEqual(document.measurement, .reading(reading))
        document.select(second, additive: false, generation: document.viewportGeneration)
        document.select(first, additive: true, generation: document.viewportGeneration)
        let reverse = try await currentReading()
        XCTAssertEqual(reverse.magnitude, reading.magnitude, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(reverse.span).delta, -span.delta)
        document.finishMeasurement()
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)
    }

    func testPitchCircleFitsAnUnevenTiltedPatternAndRejectsIncompatibleCenters() throws {
        let center = SIMD3<Double>(82_000, -53_000, 24_000), x = simd_normalize(SIMD3<Double>(1, 2, 0))
        let normal = simd_normalize(SIMD3<Double>(2, -1, 2)), y = simd_cross(normal, x), angles = [0.1, 0.6, 1.4, 3.2, 4.1]
        let samples = angles.enumerated().map { index, angle in
            let radial = 22 * (cos(angle) * x + sin(angle) * y)
            return PitchCircleMeasurement.Sample(center: center + radial, normal: index.isMultiple(of: 2) ? normal : -normal)
        }
        for ordered in [samples, Array(samples.reversed())] {
            let fit = try PitchCircleMeasurement(samples: ordered)
            XCTAssertEqual(fit.diameter, 44, accuracy: 1e-8)
            assertDistance(fit.center, center, accuracy: 1e-8)
            XCTAssertEqual(abs(simd_dot(fit.normal, normal)), 1, accuracy: 1e-12)
            XCTAssertEqual(fit.centers.map { simd_distance($0, center) }.max() ?? 0, 22, accuracy: 1e-8)
            XCTAssertLessThan(fit.maximumDeviation, 1e-8)
        }
        let firstThree = Array(samples.prefix(3))
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: Array(firstThree.prefix(2))))
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [samples[0]]))
        let collinear = [-2.0, 0, 2].map { PitchCircleMeasurement.Sample(center: center + $0 * x, normal: normal) }
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: collinear))
        let outOfPlane = PitchCircleMeasurement.Sample(center: samples[3].center + 0.01 * normal, normal: normal)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [outOfPlane]))
        let tilted = PitchCircleMeasurement.Sample(center: samples[3].center, normal: y)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [tilted]))
        let offCircle = PitchCircleMeasurement.Sample(center: center, normal: normal)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [offCircle]))
    }

    @MainActor func testPitchCircleMeasuresAPlacedSTEPFlangeAndRecoversFromAnExtraRim() async throws {
        let service = geometry, directory = try temporaryFolder(), outer = SketchEntity(.circle(center: .zero, radius: 32))
        let bore = SketchEntity(.circle(center: .zero, radius: 9))
        let boltCenters = [Point2(22, 0), Point2(0, 22), Point2(-22, 0), Point2(0, -22)]
        let holes = boltCenters.map { SketchEntity(.circle(center: $0, radius: 2.5)) }
        let section = SketchDraft(entities: [outer, bore] + holes)
        let formed = try await service.extrude(section, frame: SketchFrame(.xy), distance: 14)
        let blank = try XCTUnwrap(formed.first?.solid)
        let placement = RigidTransform(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(80, 40, 10))
        let placed = try await service.transform(blank, by: placement)
        let step = directory.appendingPathComponent("Placed Pitch Flange.step")
        try await service.writeSTEP(placed, to: step)
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let baseline = document.part.package.manifest, undoAfterImport = document.canUndo
        let flange = try XCTUnwrap(document.part.bodies.first, document.error ?? "Missing imported flange.")
        let mesh = flange.scene.mesh, center = SIMD3<Double>(80, 26, 10)
        let expected = [SIMD3<Double>(102, 26, 10), SIMD3(80, 26, 32), SIMD3(58, 26, 10), SIMD3(80, 26, -12)]
        func pick(center expected: SIMD3<Double>, usesOrdinal: Bool = false) async throws -> SceneDocument.Pick {
            for edge in mesh.edges where edge.isCircular {
                let key = usesOrdinal ? "" : mesh.edgeReferences[edge.key] ?? ""
                let sample = try await service.circularEdgePlane(flange.scene.solid, key: key, meshOrdinal: edge.key)
                if simd_distance(sample.center, expected) < 1e-7 {
                    XCTAssertEqual(abs(sample.normal.y), 1, accuracy: 1e-10)
                    return .init(kind: .edge, version: flange.version, key: key, meshOrdinal: edge.key)
                }
            }
            return try XCTUnwrap(nil, "No circular rim at \(expected).")
        }
        let first = try await pick(center: expected[0])
        let second = try await pick(center: expected[1], usesOrdinal: true)
        let third = try await pick(center: expected[2]), fourth = try await pick(center: expected[3])
        let extra = try await pick(center: center)
        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        document.measurePitchCircle()
        XCTAssertEqual(document.measurementMode, .pitchCircle); XCTAssertEqual(document.measurementPickKind, .edge)
        XCTAssertEqual(document.picks, [first, second])
        func settledMeasurement() async throws -> MeasurementState {
            let state = await document.waitForMeasurement()
            if state == .ready || state == .working { return try XCTUnwrap(nil, "Pitch-circle measurement did not publish.") }
            return state
        }
        document.select(third, additive: true, generation: document.viewportGeneration)
        guard case .pitchCircle(let triangle) = try await settledMeasurement() else {
            return XCTFail("Three bolt rims did not yield a pitch circle.")
        }
        XCTAssertEqual(triangle.diameter, 44, accuracy: 1e-7)
        document.select(fourth, additive: true, generation: document.viewportGeneration)
        guard case .pitchCircle(let circle) = try await settledMeasurement() else {
            return XCTFail("Four bolt rims did not validate the pitch circle.")
        }
        XCTAssertEqual(circle.diameter, 44, accuracy: 1e-7)
        assertDistance(circle.center, center, accuracy: 1e-7)
        XCTAssertEqual(circle.centers.count, expected.count)
        for (actual, target) in zip(circle.centers, expected) { assertDistance(actual, target, accuracy: 1e-7) }
        XCTAssertLessThan(circle.maximumDeviation, 1e-7)
        let seam = try XCTUnwrap(mesh.edges.first { !$0.isCircular })
        let straight = SceneDocument.Pick(kind: .edge, version: flange.version, key: "", meshOrdinal: seam.key)
        document.select(straight, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [first, second, third, fourth])
        XCTAssertEqual(document.measurement, .pitchCircle(circle))
        document.select(extra, additive: true, generation: document.viewportGeneration)
        guard case .failed(let message) = try await settledMeasurement() else {
            return XCTFail("A concentric bore on the same face must not validate as another bolt rim.")
        }
        XCTAssertTrue(message.contains("Rim 5"), message); XCTAssertEqual(document.picks.last, extra)
        document.select(extra, additive: true, generation: document.viewportGeneration)
        let repaired = try await settledMeasurement()
        XCTAssertEqual(repaired, .pitchCircle(circle))
        document.finishMeasurement()
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertEqual(document.canUndo, undoAfterImport)
    }

    @MainActor func testPitchCircleKeepsTheFirstOutlierIdentifiedWhenAddingValidRims() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(56, 36), origin: Point2(-18, -18), thickness: 6)
        let centers = [Point2(-10, 0), Point2(0, 10), Point2(10, 0), Point2(30, 0), Point2(0, -10)]
        let holes = centers.map { SketchEntity(.circle(center: $0, radius: 1.5)) }
        let profile = try await add(Feature.sketch(SketchDraft(entities: holes)), to: history)
        try await append(.extrude(profile.id, distance: 6, mode: .cut, extraInputs: [.target(stock.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let plate = try firstBody(in: document.part), baseline = document.part.package.manifest
        let picks = try centers.map { center in
            SceneDocument.Pick(kind: .edge, version: plate.version, key: try plate.holeRim(center: center, height: 6, radius: 1.5))
        }

        func settled() async throws -> MeasurementState {
            try await waitUntil { document.measurement != .ready && document.measurement != .working }
            return document.measurement
        }
        document.measurePitchCircle()
        for pick in picks.prefix(3) { document.selectCurrent(pick, additive: true) }
        guard case .pitchCircle(let original) = try await settled() else { return XCTFail("The first three rims should fit.") }
        XCTAssertEqual(original.diameter, 20, accuracy: 1e-8)

        for pick in picks.dropFirst(3) {
            document.selectCurrent(pick, additive: true)
            guard case .failed(let message) = try await settled() else { return XCTFail("Rim 4 is outside the pitch circle.") }
            XCTAssertTrue(message.contains("Rim 4"), message); XCTAssertNil(document.viewportPitchCircle)
        }
        XCTAssertEqual(document.picks, picks)
        document.selectCurrent(picks[3], additive: true)
        guard case .pitchCircle(let repaired) = try await settled() else { return XCTFail("Removing Rim 4 should restore the reading.") }
        XCTAssertEqual(document.picks, [picks[0], picks[1], picks[2], picks[4]])
        XCTAssertEqual(repaired.diameter, original.diameter, accuracy: 1e-8)
        assertDistance(repaired.center, SIMD3(0, 0, 6), accuracy: 1e-8)
        let expectedCenters = [SIMD3<Double>(-10, 0, 6), SIMD3(0, 10, 6), SIMD3(10, 0, 6), SIMD3(0, -10, 6)]
        XCTAssertEqual(repaired.centers.count, expectedCenters.count)
        for (actual, expected) in zip(repaired.centers, expectedCenters) { assertDistance(actual, expected, accuracy: 1e-8) }
        XCTAssertEqual(document.viewportPitchCircle, repaired)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testViewportMeasureFiltersAnalyticGeometryBeforeRankingPicks() async throws {
        var rounded = SketchDraft()
        _ = try rounded.positionedRoundedRectangle(lowerLeft: .zero, width: 40, height: 24, radius: 5)
        let frame = SketchFrame(.xy), prisms = try await geometry.extrude(rounded, frame: frame, distance: 4)
        let plates = try await geometry.extrude(.circleDraft(.zero, radius: 10), frame: frame, distance: 16)
        let flangeScene = try await geometry.scene(for: XCTUnwrap(prisms.first?.solid))
        let cylinderScene = try await geometry.scene(for: XCTUnwrap(plates.first?.solid))
        let flange = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: flangeScene)
        let cylinder = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: cylinderScene)
        let document = try makeDocument()
        document.measure()
        let size = CGSize(width: 640, height: 480)

        func pick(_ point: SIMD3<Double>, on body: EvaluatedBody, from orientation: Camera.Orientation,
                  filtered: Bool = true) -> SceneDocument.Pick? {
            var camera = Camera()
            camera.angles = orientation.angles
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            let clip = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
                * SIMD4(SIMD3<Float>(point - camera.center), 1)
            let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * SIMD2(Float(size.width / 2), Float(size.height / 2))
            guard case .solid(let hit)? = ViewportPick.findSelection(
                point: cursor, size: size, camera: camera, bodies: [body], kind: document.measurementPickKind,
                analyticFilter: filtered ? document.measurementAnalyticFilter : nil
            ) else { return nil }
            return hit
        }

        let mesh = flange.scene.mesh, nearArc = SIMD3<Double>(35 + 5 * sin(0.1), 5 - 5 * cos(0.1), 4)
        document.setMeasurementMode(.angle)
        document.setAngleSource(.edges)
        let unrestrictedArc = try XCTUnwrap(pick(nearArc, on: flange, from: .top, filtered: false)?.meshOrdinal)
        XCTAssertTrue(mesh.edges.contains { $0.key == unrestrictedArc && $0.isCircular })
        let straight = try XCTUnwrap(pick(nearArc, on: flange, from: .top)?.meshOrdinal)
        XCTAssertTrue(mesh.edges.contains { $0.key == straight && $0.isStraight })

        document.setMeasurementMode(.diameter)
        document.setDiameterSource(.edge)
        let nearLine = SIMD3(34.55, 0.0, 4.0)
        let unrestrictedLine = try XCTUnwrap(pick(nearLine, on: flange, from: .top, filtered: false)?.meshOrdinal)
        XCTAssertTrue(mesh.edges.contains { $0.key == unrestrictedLine && $0.isStraight })
        let arc = try XCTUnwrap(pick(nearLine, on: flange, from: .top)?.meshOrdinal)
        XCTAssertTrue(mesh.edges.contains { $0.key == arc && $0.isCircular })

        let cylindricalPoint = SIMD3<Double>(0, -10, 8), capCenter = SIMD3<Double>(0, 0, 16)
        document.setDiameterSource(.face)
        let round = try XCTUnwrap(pick(cylindricalPoint, on: cylinder, from: .front)?.meshOrdinal)
        XCTAssertTrue(cylinder.scene.mesh.cylindricalFaceKeys.contains(round))
        XCTAssertNotNil(pick(capCenter, on: cylinder, from: .top, filtered: false))
        XCTAssertNil(pick(capCenter, on: cylinder, from: .top))

        document.setMeasurementMode(.angle)
        document.setAngleSource(.faces)
        let planar = try XCTUnwrap(pick(capCenter, on: cylinder, from: .top)?.meshOrdinal)
        XCTAssertTrue(cylinder.scene.mesh.planarFaceKeys.contains(planar))
        XCTAssertNotNil(pick(cylindricalPoint, on: cylinder, from: .front, filtered: false))
        XCTAssertNil(pick(cylindricalPoint, on: cylinder, from: .front))
    }

    @MainActor func testAngleMeasuresFaceNormalsAndUndirectedEdgesAcrossRotatedBodies() async throws {
        let history = makeHistory()
        var stock = try SketchDraft.rectangle(.zero, Point2(60, 40))
        stock.entities.append(SketchEntity(.circle(center: Point2(15, 15), radius: 4)))
        for draft in [stock, try SketchDraft.rectangle(.zero, Point2(10, 20))] {
            let sketch = try await add(Feature.sketch(draft), to: history)
            try await append(Feature.extrude(sketch.id, distance: 8), to: history)
        }
        let block = try XCTUnwrap(history.current.bodies.last), angle = Double.pi / 6
        let transform = RigidTransform(rotation: SIMD3(0, 0, angle), translation: SIMD3(80, 0, 0))
        try await append(Feature(.transform(transform), inputs: [.target(block.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let plate = try document.firstBody(), turned = try XCTUnwrap(document.part.bodies.last)
        let baseline = document.part.package.manifest, direction = SIMD3(cos(angle), sin(angle), 0)
        let locale = Locale(identifier: "en_US_POSIX")
        func face(on body: EvaluatedBody, normal: SIMD3<Double>) async throws -> SceneDocument.Pick {
            for ordinal in body.scene.mesh.planarFaceKeys {
                let plane = try await geometry.plane(ofFace: "", on: body.scene.solid, meshOrdinal: ordinal)
                if simd_distance(plane.normal, normal) < 1e-8 {
                    return .init(kind: .face, version: body.version, key: "", meshOrdinal: ordinal)
                }
            }
            return try XCTUnwrap(nil, "Missing planar face with normal \(normal)")
        }
        func edge(on body: EvaluatedBody, direction: SIMD3<Double>) throws -> SceneDocument.Pick {
            let mesh = body.scene.mesh
            let match = try XCTUnwrap(mesh.edges.first { edge in
                guard edge.points.count == 2 else { return false }
                let delta = mesh.edgePoints[edge.points.upperBound - 1] - mesh.edgePoints[edge.points.lowerBound]
                return abs(simd_dot(simd_normalize(delta), direction)) > 1 - 1e-8
            })
            return .init(kind: .edge, version: body.version, key: "", meshOrdinal: match.key)
        }
        func measure(_ first: SceneDocument.Pick, _ second: SceneDocument.Pick) async throws -> MeasurementState {
            document.select(first, additive: false, generation: document.viewportGeneration)
            document.select(second, additive: true, generation: document.viewportGeneration)
            let state = await document.waitForMeasurement()
            if state == .ready || state == .working { return try XCTUnwrap(nil, "No angle measurement was published") }
            return state
        }
        let plateLeft = try await face(on: plate, normal: SIMD3(-1, 0, 0))
        let turnedRight = try await face(on: turned, normal: direction)
        let match = CommandSearch.Command.matching("measure angle", in: document)
        XCTAssertTrue(match.contains(.measureAngle))
        CommandSearch.Command.measureAngle.run(in: document)
        XCTAssertEqual(document.measurementPickKind, .face)
        guard case .reading(let normals) = try await measure(plateLeft, turnedRight) else {
            return XCTFail("The angle between the planar normals was unavailable")
        }
        XCTAssertEqual(normals.magnitude, 5 * .pi / 6, accuracy: 1e-9)
        XCTAssertEqual(normals.formatted(in: .inch, locale: locale), "150°")
        let wall = try XCTUnwrap(Set(plate.scene.mesh.faceKeys).subtracting(plate.scene.mesh.planarFaceKeys).first)
        let curvedFace = SceneDocument.Pick(kind: .face, version: plate.version, key: "", meshOrdinal: wall)
        guard case .failed(let faceError) = try await measure(plateLeft, curvedFace) else {
            return XCTFail("A curved face should be rejected")
        }
        XCTAssertTrue(faceError.localizedCaseInsensitiveContains("planar"))
        document.setAngleSource(.edges)
        XCTAssertEqual(document.measurementPickKind, .edge); XCTAssertTrue(document.picks.isEmpty)
        let plateEdge = try edge(on: plate, direction: SIMD3(1, 0, 0))
        let turnedEdge = try edge(on: turned, direction: direction)
        guard case .reading(let lines) = try await measure(turnedEdge, plateEdge) else {
            return XCTFail("The angle between the straight edges was unavailable")
        }
        XCTAssertEqual(lines.magnitude, angle, accuracy: 1e-9)
        XCTAssertEqual(lines.formatted(in: .mm, locale: locale), "30°")
        let rim = try XCTUnwrap(plate.scene.mesh.circularEdges.first)
        let curvedEdge = SceneDocument.Pick(kind: .edge, version: plate.version, key: "", meshOrdinal: rim.key)
        guard case .failed(let edgeError) = try await measure(plateEdge, curvedEdge) else {
            return XCTFail("A circular edge should be rejected")
        }
        XCTAssertTrue(edgeError.localizedCaseInsensitiveContains("straight"))
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)
    }

    @MainActor func testAngleFiltersIncompatiblePreselectionOnEntryAndSourceChange() async throws {
        let service = geometry, directory = try temporaryFolder()
        var profile = try SketchDraft.rectangle(.zero, Point2(20, 14))
        profile.entities.append(SketchEntity(.circle(center: Point2(6, 6), radius: 2.5)))
        let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 6)
        let solid = try XCTUnwrap(solids.first?.solid)
        let step = directory.appendingPathComponent("Angle Preselection.step")
        try await service.writeSTEP(solid, to: step)
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let plate = try XCTUnwrap(document.part.bodies.first, document.error ?? "Missing imported plate.")
        let mesh = plate.scene.mesh, original = document.part.package.manifest, couldUndo = document.canUndo

        func face(normal direction: SIMD3<Double>) async throws -> SceneDocument.Pick {
            for ordinal in mesh.planarFaceKeys {
                let plane = try await service.plane(ofFace: "", on: plate.scene.solid, meshOrdinal: ordinal)
                if simd_distance(plane.normal, direction) < 1e-8 {
                    return .init(kind: .face, version: plate.version, key: "", meshOrdinal: ordinal)
                }
            }
            return try XCTUnwrap(nil, "Missing planar STEP face with normal \(direction).")
        }
        func edge(along direction: SIMD3<Double>) async throws -> SceneDocument.Pick {
            for edge in mesh.edges where edge.isStraight && edge.role != .seam {
                let axis = try await service.lineDirection(ofEdge: "", on: plate.scene.solid, meshOrdinal: edge.key)
                if abs(simd_dot(axis, direction)) > 1 - 1e-8 {
                    return .init(kind: .edge, version: plate.version, key: "", meshOrdinal: edge.key)
                }
            }
            return try XCTUnwrap(nil, "Missing straight STEP edge along \(direction).")
        }
        func expectRightAngle() async throws {
            let reading = try await document.waitForMeasurementReading()
            XCTAssertEqual(reading.mode, .angle); XCTAssertEqual(reading.magnitude, .pi / 2, accuracy: 1e-8)
        }

        let top = try await face(normal: SIMD3(0, 0, 1)), front = try await face(normal: SIMD3(0, -1, 0))
        let cylinder = SceneDocument.Pick(kind: .face, version: plate.version, key: "",
                                          meshOrdinal: try XCTUnwrap(mesh.cylindricalFaceKeys.first))
        document.selectCurrent(top)
        document.selectCurrent(cylinder, additive: true)
        document.selectCurrent(front, additive: true)
        CommandSearch.Command.measureAngle.run(in: document)
        XCTAssertEqual(document.measurementMode, .angle); XCTAssertEqual(document.picks, [top, front])
        try await expectRightAngle()

        let lineY = try await edge(along: SIMD3(0, 1, 0)), lineX = try await edge(along: SIMD3(1, 0, 0))
        let rim = SceneDocument.Pick(kind: .edge, version: plate.version, key: "",
                                     meshOrdinal: try XCTUnwrap(mesh.circularEdges.first?.key))
        document.picks = [lineY, rim, top, lineX]
        document.setAngleSource(.edges)
        XCTAssertEqual(document.picks, [lineY, lineX])
        try await expectRightAngle()

        document.finishMeasurement()
        document.selectCurrent(rim)
        document.selectCurrent(lineX, additive: true)
        CommandSearch.Command.measureAngle.run(in: document)
        XCTAssertEqual(document.angleSource, .edges); XCTAssertEqual(document.picks, [lineX])
        XCTAssertEqual(document.measurement, .ready)
        document.selectCurrent(lineY, additive: true)
        try await expectRightAngle()
        XCTAssertEqual(document.part.package.manifest, original); XCTAssertEqual(document.canUndo, couldUndo)
    }

    @MainActor func testCanceledMeasurementCannotReplaceTheCurrentReading() async throws {
        let entered = expectation(description: "Edge measurement entered OCCT"), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let shouldHold = hold.withLock { armed in
                defer { armed = false }
                return armed
            }
            if shouldHold { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let document = try makeDocument(geometry: service)
        await document.openPart(fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")).value
        let body = try firstBody(in: document.part), edge = try XCTUnwrap(body.scene.mesh.edgeReferences.values.first)
        document.measure()
        document.setMeasurementMode(.length)
        hold.withLock { $0 = true }
        document.selectEdge(body, key: edge)
        await fulfillment(of: [entered], timeout: 4)
        document.setMeasurementMode(.volume)
        let expected = MeasurementState.reading(.init(mode: .volume, magnitude: body.scene.properties.volume))
        try await waitUntil { document.measurement == expected }
        XCTAssertEqual(document.measurement, expected)
        release.signal()
        try await waitUntil { !service.isWorkerBusy }
        XCTAssertFalse(service.isWorkerBusy); XCTAssertEqual(document.measurement, expected)
    }

    @MainActor func testMassPropertiesFollowsBodySelectionAndNeverPublishesGeometry() async throws {
        let entered = expectation(description: "Mass properties entered the geometry worker")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let shouldHold = hold.withLock { armed in
                defer { armed = false }
                return armed
            }
            if shouldHold { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let history = makeHistory(geometry: service)
        for (start, end, depth) in [(Point2.zero, Point2(8, 4), 6.0), (Point2(20, 0), Point2(25, 10), 2.0)] {
            let outline = try Feature.rectSketch(start, end), extrusion = Feature.extrude(outline.id, distance: depth)
            try await append([outline, extrusion], to: history)
        }
        let front = try firstBody(in: history), rear = try XCTUnwrap(history.current.bodies.last)
        var package = history.current.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == rear.id })
        package.manifest.bodies[hiddenIndex].visible = false
        let document = try await openDocument(copyOf: package, geometry: service, assertNoError: false)
        let original = document.part.package.manifest
        document.selectBody(front.id)
        hold.withLock { $0 = true }
        document.measureMassProperties()
        XCTAssertEqual(document.measurementPickKind, .body)
        await fulfillment(of: [entered], timeout: 4)
        XCTAssertEqual(document.measurement, .working)
        document.selectBody(rear.id)
        document.setMeasurementMode(.volume)
        let expected = MeasurementState.reading(.init(mode: .volume, magnitude: rear.scene.properties.volume))
        try await waitUntil { document.measurement == expected }
        XCTAssertEqual(document.measurement, expected)
        release.signal()
        try await waitUntil { !service.isWorkerBusy }
        XCTAssertEqual(document.measurement, expected)
        func reading() async throws -> BodyMassProperties { try await document.waitForMassProperties() }
        document.measureMassProperties()
        let hidden = try await reading()
        XCTAssertEqual(hidden.volume, 100, accuracy: 1e-8)
        assertDistance(hidden.centroid, SIMD3(22.5, 5, 1), accuracy: 1e-8)
        XCTAssertNil(document.viewportMassCentroid)
        let visible = SceneDocument.Pick(kind: .body, version: front.version, key: "")
        document.select(visible, additive: false, generation: document.viewportGeneration)
        let shown = try await reading()
        XCTAssertEqual(shown.volume, 192, accuracy: 1e-8)
        let center = try XCTUnwrap(document.viewportMassCentroid)
        assertDistance(center, SIMD3(4, 2, 3), accuracy: 1e-8)
        document.massDensityText = "2700"
        XCTAssertEqual(document.measurement, .massProperties(shown))
        document.finishMeasurement()
        XCTAssertNil(document.viewportMassCentroid); XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testPreviewReportsDisjointOutputsWithoutCountingExistingStock() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 5)
        var outlines = SketchDraft()
        try outlines.rectangle(Point2(20, 0), Point2(30, 5))
        try outlines.rectangle(Point2(40, 0), Point2(45, 3))
        let profile = try await add(Feature.sketch(outlines), to: history)
        let document = try await saveAndOpenDocument(history, named: "Disjoint Results.maccad", assertNoError: false)
        document.selectFeature(profile.id)
        let viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        document.beginCommand(.extrude)
        await document.previewAndAssert()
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
        XCTAssertEqual(document.inspectedBodies.map(\.version), outputs); XCTAssertNil(document.selectedBody)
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
        await document.previewCommand { $0.amount = "10" }
        XCTAssertEqual(document.previewBodies.map(\.version), outputs)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integersIn: 1...2))
        document.cancelEditing()
        document.selectBody(stock.id)
        XCTAssertEqual(document.inspectedBodies.map(\.id), [stock.id]); XCTAssertNil(document.selectedFeature)
        XCTAssertEqual(document.exportScope().initialSelection, [stock.id])
        let other = try XCTUnwrap(document.part.versions[outputs[0]])
        let stockFace = try XCTUnwrap(stock.scene.mesh.faceReferences.values.first)
        let otherFace = try XCTUnwrap(other.scene.mesh.faceReferences.values.first)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: stockFace))
        document.select(.init(kind: .face, version: other.version, key: otherFace), additive: true, generation: document.viewportGeneration)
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
        XCTAssertEqual(draft.text(for: second), "Stock"); XCTAssertNil(draft.submission(for: first, selected: second))
        XCTAssertNil(draft.submission(for: second, selected: second))
        draft.update(second)
        XCTAssertEqual(draft.text(for: second), "Stock"); XCTAssertNil(draft.submission(for: first, selected: second))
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

    @MainActor func testFeatureAndBodyRenamesEachCommitOnceAndSkipUnchangedNames() async throws {
        let document = try makeDocument()
        await document.openPart(fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")).value
        let original = document.part.package.manifest, feature = try XCTUnwrap(original.features.last)
        let body = try firstBody(in: document.part)
        let bodyName = try XCTUnwrap(original.bodies.first { $0.id == body.id }?.name)
        document.selectFeature(feature.id)
        XCTAssertNil(document.renameSelected("  ")); XCTAssertFalse(document.isWorking)
        XCTAssertEqual(document.renameSelected("  \(feature.name)\n"), feature.name); XCTAssertNil(document.error)
        XCTAssertFalse(document.canUndo); XCTAssertEqual(document.part.package.manifest.revision, original.revision)
        XCTAssertEqual(document.renameSelected("  Entry Radius  "), "Entry Radius")
        await document.waitUntilIdle()
        XCTAssertEqual(document.selectedRecord?.name, "Entry Radius")
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.renameSelected("Entry Radius"), "Entry Radius"); XCTAssertFalse(document.isWorking)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        document.selectBody(body.id)
        XCTAssertNil(document.renameBody(body.id, to: String(repeating: "界", count: 129)))
        XCTAssertEqual(document.renameBody(body.id, to: " \(bodyName) "), bodyName)
        XCTAssertFalse(document.isWorking); XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.renameBody(body.id, to: "  Pocket Plate  "), "Pocket Plate")
        await document.waitUntilIdle()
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
        XCTAssertEqual(document.selectedBodyName, "Pocket Plate"); XCTAssertFalse(document.canRedo)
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

}

final class PhaseThreePartCTests: XCTestCase {
    @MainActor func testDuplicateHiddenCuttersKeepTheirLabelsAcrossBooleanRoleFilters() async throws {
        let history = makeHistory()
        for (start, end) in [(Point2.zero, Point2(60, 40)), (Point2(8, 5), Point2(14, 11)), (Point2(30, 10), Point2(38, 16))] {
            try await makeStock(in: history, size: end - start, origin: start, thickness: 8)
        }
        let bodies = history.current.bodies.map(\.version)
        XCTAssertEqual(bodies.count, 3)
        let stock = bodies[0], first = bodies[1], second = bodies[2]
        var package = history.current.package
        package.manifest.bodies = [BodyRecord(id: stock.bodyId, name: "Stock"),
                                   BodyRecord(id: first.bodyId, name: "Cutter", visible: false),
                                   BodyRecord(id: second.bodyId, name: "Cutter", visible: false)]
        let document = try await openDocument(copyOf: package, assertNoError: false)
        let names = document.bodyDisplayNames, firstLabel = names.label(for: first.bodyId, includingVisibility: true)
        let secondLabel = names.label(for: second.bodyId, includingVisibility: true)
        XCTAssertEqual(firstLabel, "Cutter (1 of 2) (hidden)")
        XCTAssertEqual(secondLabel, "Cutter (2 of 2) (hidden)")
        document.selectBody(stock.bodyId)
        document.beginCommand(.boolean) { $0.operation = .cut }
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
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the selected hidden tool to preview.")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 18_816, accuracy: 1e-6)
        let alternate = try XCTUnwrap(tools.first { names.label(for: $0.bodyId, includingVisibility: true) == firstLabel })
        document.setCommandBody(alternate, for: .tool)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.tool, first)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the other hidden tool to preview.")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 18_912, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["Stock", "Cutter", "Cutter"])
        XCTAssertEqual(document.exportScope().bodies.map(\.item.name), ["Stock", "Cutter", "Cutter"])
        document.setCommandBody(first, for: .target)
        XCTAssertNil(document.command?.tool); XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.tool])
        XCTAssertEqual(document.inputIssue?.message, "Select a tool body.")
        document.cancelEditing()
    }

    @MainActor func testBooleanIntersectKeepsToolAndReplaysItsFaceThroughAnUpstreamEdit() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func addStock(_ lower: Point2, _ upper: Point2, height: Double) async throws -> EvaluatedBody {
            let profile = try Feature.rectSketch(lower, upper), solid = Feature.extrude(profile.id, distance: height)
            try await append([profile, solid], to: history)
            return try bodyFor(solid.id, in: history)
        }
        let stock = try await addStock(.zero, Point2(10, 10), height: 10)
        let tool = try await addStock(Point2(4, -3), Point2(12, 8), height: 8)
        let unrelated = try await addStock(Point2(25, 0), Point2(35, 10), height: 10), folder = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: folder, assertNoError: false)
        document.selectBody(stock.id)
        document.beginCommand(.boolean)
        document.setCommandBody(tool.version, for: .tool)
        await document.previewCommand { $0.operation = .intersect; $0.keepBooleanTool = true }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.id, stock.id); XCTAssertEqual(preview.scene.properties.volume, 384, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 616, accuracy: 1e-7)
        XCTAssertEqual(document.removedBodyCount, 0)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, unrelated.id])
        XCTAssertEqual(document.displayPart.active[tool.id], tool.version)
        document.setCommandBody(unrelated.version, for: .tool)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.tool])
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, unrelated.id])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        document.setCommandBody(tool.version, for: .tool)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let intersection = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(intersection.parameters, .boolean(.intersect, keepTool: true))
        XCTAssertEqual(document.part.active[tool.id], tool.version)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, tool.id, unrelated.id])
        document.editSelected()
        XCTAssertEqual(document.command?.operation, .intersect)
        XCTAssertEqual(document.command?.keepBooleanTool, true); XCTAssertEqual(document.command?.tool, tool.version)
        document.cancelEditing()
        try await history.reopen(document.part.package)
        let result = try XCTUnwrap(history.current.versions[preview.version])
        let cap = try await result.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let capFrame = try await service.frame(of: cap, on: result.scene.solid)
        let downstream = try await add(.sketch(.init(frame: capFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                 inputs: [.face(result.version, cap)], to: history)
        XCTAssertNil(history.current.consumer(of: tool.version))
        let laterUse = try await add(.transform(.init(translation: SIMD3(0, 20, 0))), inputs: [.target(tool.version)], to: history)
        XCTAssertTrue(history.current.bodies(before: laterUse.id).contains { $0.version == tool.version })
        XCTAssertEqual(history.current.consumer(of: tool.version), laterUse.id)
        var revised = history.current.package
        let toolIndex = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == tool.version.featureId })
        revised.manifest.features[toolIndex].parameters = .extrude(.init(distance: 6))
        let edit = try await history.prepare(revised, editing: tool.version.featureId)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        let updated = try XCTUnwrap(history.current.versions[result.version])
        XCTAssertEqual(updated.scene.properties.volume, 288, accuracy: 1e-7)
        let updatedCap = try await service.plane(ofFace: cap, on: updated.scene.solid)
        XCTAssertEqual(updatedCap.origin.z, 6, accuracy: 1e-7)
        XCTAssertEqual(history.current.states[downstream.id], .valid)
        history.undo()
        XCTAssertEqual(history.current.versions[result.version]?.scene.properties.volume, result.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[result.version]?.scene.properties.volume, updated.scene.properties.volume)
        let reopened = try await roundTrip(history, in: folder, named: "Reusable Boolean Tool.maccad")
        XCTAssertEqual(reopened.active[stock.id], result.version)
        XCTAssertEqual(reopened.active[tool.id], BodyVersion(tool.id, laterUse.id))
        XCTAssertEqual(reopened.states[downstream.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == intersection.id }?.parameters,
                       .boolean(.intersect, keepTool: true))
        var consume = history.current.package
        let booleanIndex = try XCTUnwrap(consume.manifest.features.firstIndex { $0.id == intersection.id })
        consume.manifest.features[booleanIndex].parameters = .boolean(.intersect)
        let consumePreview = try await history.prepare(consume, editing: intersection.id)
        XCTAssertEqual(consumePreview.downstreamProblems.map(\.id), [laterUse.id])
        XCTAssertNil(consumePreview.result.active[tool.id])
        XCTAssertEqual(consumePreview.result.consumer(of: tool.version), intersection.id)
        XCTAssertEqual(consumePreview.result.active[stock.id], result.version)
    }

    func testBooleanIntersectAcceptsContainmentAndRejectsContactAndDisjointCells() async throws {
        let service = geometry, stock = try await service.box(width: 10, depth: 10, height: 10)
        let tool = try await service.box(width: 3, depth: 4, height: 5)
        let inside = try await service.transform(tool, by: .init(translation: SIMD3(1, 1, 1)))
        for (target, operand) in [(stock, inside), (inside, stock), (inside, inside)] {
            let intersection = try await service.intersect(target, with: operand)
            let properties = try await service.properties(of: intersection)
            assertSolid(properties, volume: 60, volumeAccuracy: 1e-8)
        }
        for x in [10.0, 11] {
            let separated = try await service.transform(tool, by: .init(translation: SIMD3(x, 0, 0)))
            try await expectGeometryFailure("Intersect should require solid overlap.") {
                _ = try await service.intersect(stock, with: separated)
            } verify: { failure in XCTAssertEqual(failure.kind, .noMaterialEffect); XCTAssertEqual(failure.fields, [.tool]) }
        }
        let points = [Point2(0, 0), Point2(10, 0), Point2(10, 10), Point2(7, 10),
                      Point2(7, 3), Point2(3, 3), Point2(3, 10), Point2(0, 10)]
        let entities = points.indices.map { index in SketchEntity(.line(points[index], points[(index + 1) % points.count])) }
        let profile = SketchDraft(entities: entities)
        let section = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 5)
        let uShape = try XCTUnwrap(section.first?.solid)
        let blank = try await service.box(width: 12, depth: 2, height: 3)
        let bridge = try await service.transform(blank, by: .init(translation: SIMD3(-1, 5, 1)))
        try await expectGeometryFailure("One Boolean target must produce a single body.") {
            _ = try await service.intersect(uShape, with: bridge)
        } verify: { failure in XCTAssertEqual(failure.kind, .multipleResults) }
    }

    @MainActor func testMultiToolBooleanCutReplaysAndRepairsEachToolWithAtomicConsumption() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func makeBody(_ name: String, _ lower: Point2, _ upper: Point2, depth: Double) async throws -> BodyVersion {
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(lower, upper))),
                                  inputs: [.datum(.xy)])
            let form = Feature.extrude(outline.id, distance: depth, name: name)
            try await append([outline, form], to: history)
            return try bodyFor(form.id, in: history).version
        }
        let stock = try await makeBody("Stock", .zero, Point2(10, 10), depth: 10)
        let first = try await makeBody("Through Cutter", Point2(1, 1), Point2(3, 3), depth: 10)
        let second = try await makeBody("Blind Cutter", Point2(6, 6), Point2(8, 9), depth: 6)
        let replacement = try await makeBody("Shallow Cutter", Point2(6, 6), Point2(8, 9), depth: 4)
        let inputs = [FeatureInput.target(stock), .tool(first), .tool(second)]
        let cut = try await add(.boolean(.cut, keepTool: true), inputs: inputs, to: history)
        let cutVersion = BodyVersion(stock.bodyId, cut.id)
        let cutIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == cut.id })
        let initial = try XCTUnwrap(history.current.versions[cutVersion])
        let floor = try await initial.planarFace(normal: SIMD3(0, 0, -1), offset: -6, geometry: service)
        func checkKeptTools(_ part: PartEvaluation, depth: Double) async throws {
            XCTAssertEqual(part.states[cut.id], .valid)
            XCTAssertEqual(part.package.manifest.features[cutIndex].inputs, inputs)
            XCTAssertEqual(part.active[stock.bodyId], cutVersion); XCTAssertEqual(part.active[first.bodyId], first)
            XCTAssertEqual(part.active[second.bodyId], second)
            XCTAssertEqual(part.active[replacement.bodyId], replacement); XCTAssertNil(part.consumer(of: first))
            XCTAssertNil(part.consumer(of: second))
            let body = try XCTUnwrap(part.versions[cutVersion])
            XCTAssertEqual(body.scene.properties.volume, 960 - 6 * depth, accuracy: 1e-7)
            let plane = try await service.plane(ofFace: floor, on: body.scene.solid)
            XCTAssertEqual(plane.origin.z, depth, accuracy: 1e-7)
        }
        try await checkKeptTools(history.current, depth: 6)
        var revised = history.current.package
        let producerIndex = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == second.featureId })
        revised.manifest.features[producerIndex].parameters = .extrude(.init(distance: 8))
        try history.commit(try await history.prepare(revised, editing: second.featureId))
        try await checkKeptTools(history.current, depth: 8)
        history.undo()
        try await checkKeptTools(history.current, depth: 6)
        history.redo()
        try await checkKeptTools(history.current, depth: 8)
        let file = try temporaryFolder().appendingPathComponent("Two Boolean Cutters.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let archive = try await NativePackage.open(file)
        try await checkKeptTools(try await history.prepareOpen(archive), depth: 8)
        XCTAssertEqual(archive.manifest.features[cutIndex].inputs, inputs)
        let invalidInputs: [[FeatureInput]] = [[.target(stock)], [.target(stock), .tool(first), .tool(first)],
                                               [.target(stock), .tool(stock)], [.target(stock), .tool(first), .datum(.xy)]]
        for invalid in invalidInputs {
            var manifest = archive.manifest
            manifest.features[cutIndex].inputs = invalid
            XCTAssertThrowsError(try manifest.validate())
        }
        var suppressed = history.current.package
        suppressed.manifest.features[producerIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: second.featureId)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [cut.id])
        XCTAssertEqual(blocked.result.blockedInput(for: cut.id)?.fields, [.tool])
        XCTAssertEqual(blocked.result.blockedInputIndex(for: cut.id), 1)
        XCTAssertEqual(blocked.result.blockingReference(for: cut.id)?.featureID, second.featureId)
        XCTAssertEqual(blocked.result.active[stock.bodyId], stock)
        XCTAssertEqual(blocked.result.active[first.bodyId], first)
        try history.commit(blocked)
        try await edit(history, editing: cut.id) { $0.manifest.features[cutIndex].inputs[2] = .tool(replacement) }
        XCTAssertEqual(history.current.active[stock.bodyId], cutVersion)
        XCTAssertEqual(history.current.package.manifest.features[cutIndex].inputs, [.target(stock), .tool(first), .tool(replacement)])
        let repaired = try XCTUnwrap(history.current.versions[cutVersion])
        XCTAssertEqual(repaired.scene.properties.volume, 936, accuracy: 1e-7)
        let movedFirst = Feature(.transform(.init(translation: SIMD3(12, 0, 0))), inputs: [.target(first)])
        let movedReplacement = Feature(.transform(.init(translation: SIMD3(0, 12, 0))), inputs: [.target(replacement)])
        try await append([movedFirst, movedReplacement], to: history)
        var consume = history.current.package
        consume.manifest.features[cutIndex].parameters = .boolean(.cut)
        let consumed = try await history.prepare(consume, editing: cut.id)
        XCTAssertEqual(consumed.downstreamProblems.map(\.id), [movedFirst.id, movedReplacement.id])
        try history.commit(consumed)
        func checkConsumedTools(_ part: PartEvaluation) {
            XCTAssertEqual(part.consumer(of: first), cut.id); XCTAssertEqual(part.consumer(of: replacement), cut.id)
            XCTAssertNil(part.active[first.bodyId]); XCTAssertNil(part.active[replacement.bodyId])
            XCTAssertEqual(part.bodies(before: movedFirst.id).map(\.version), [cutVersion])
        }
        checkConsumedTools(history.current)
        history.undo()
        XCTAssertEqual(history.current.consumer(of: first), movedFirst.id)
        XCTAssertEqual(history.current.consumer(of: replacement), movedReplacement.id)
        history.redo()
        checkConsumedTools(history.current)
    }

    @MainActor func testMultiToolBooleanViewportPickingRestoresBothToolsAndPreviewOnEscape() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        for (lower, upper, height) in [(Point2.zero, Point2(10, 10), 10.0), (Point2(1, 1), Point2(3, 3), 10),
                                       (Point2(6, 6), Point2(8, 9), 6)] {
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(lower, upper))),
                                  inputs: [.datum(.xy)])
            let form = Feature.extrude(outline.id, distance: height)
            try await append([outline, form], to: history)
        }
        let versions = history.current.bodies.map(\.version)
        XCTAssertEqual(versions.count, 3)
        let target = versions[0], first = versions[1], second = versions[2]
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectBody(target.bodyId)
        document.beginCommand(.boolean)
        document.changeCommand { $0.operation = .cut }
        document.setCommandBody(nil, for: .tool)
        XCTAssertEqual(document.command?.booleanTools, [])
        func pick(_ version: BodyVersion) {
            document.select(.init(kind: .body, version: version, key: ""), additive: false, generation: document.viewportGeneration)
        }
        document.toggleBooleanToolPicking()
        XCTAssertTrue(document.isPickingBooleanTools)
        pick(first)
        pick(second)
        XCTAssertEqual(document.command?.booleanTools, [first, second]); XCTAssertTrue(document.isPickingBooleanTools)
        document.toggleBooleanToolPicking()
        XCTAssertFalse(document.isPickingBooleanTools)
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Both cutters should preview together.")
        let settled = try document.firstPreviewBody()
        XCTAssertEqual(settled.scene.properties.volume, 924, accuracy: 1e-7)
        XCTAssertEqual(document.removedBodyCount, 2)
        document.toggleBooleanToolPicking()
        XCTAssertTrue(document.isPickingBooleanTools)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.version)), Set(versions))
        pick(first)
        XCTAssertEqual(document.command?.booleanTools, [second])
        document.cancelCommand()
        XCTAssertFalse(document.isWorking); XCTAssertFalse(document.isPickingBooleanTools)
        XCTAssertEqual(document.command?.booleanTools, [first, second])
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Escape should restore the settled two-tool preview.")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)

        document.toggleBooleanToolPicking()
        pick(second)
        pick(second)
        document.toggleBooleanToolPicking()
        XCTAssertFalse(document.isWorking); XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(target), .tool(first), .tool(second)])
        XCTAssertEqual(document.part.bodies.map(\.id), [target.bodyId])
    }

    @MainActor func testBooleanShowInputsRevealsOnlyTheHistoricalHiddenOperands() async throws {
        let history = makeHistory()
        func operand(size: Point2, origin: Point2 = .zero, thickness: Double) async throws -> EvaluatedBody {
            let (_, feature) = try await makeStock(in: history, size: size, origin: origin, thickness: thickness)
            return try bodyFor(feature.id, in: history)
        }
        let stock = try await operand(size: Point2(40, 24), thickness: 10)
        let left = try await operand(size: Point2(8, 6), origin: Point2(4, 5), thickness: 13)
        let right = try await operand(size: Point2(6, 8), origin: Point2(22, 10), thickness: 13)
        let unrelated = try await operand(size: Point2(6, 6), origin: Point2(500, 0), thickness: 12)
        let inputs: [FeatureInput] = [.target(stock.version), .tool(left.version), .tool(right.version)]
        let boolean = try await add(.boolean(.cut, keepTool: true), inputs: inputs, name: "Cut Two Openings", to: history)
        let moved = try await add(.transform(.init(translation: SIMD3(80, 0, 20))), inputs: [.target(left.version)],
                                  name: "Move Left Cutter After Cut", to: history)
        let result = BodyVersion(stock.id, boolean.id), movedLeft = BodyVersion(left.id, moved.id)
        var package = history.current.package
        package.manifest.bodies = [
            BodyRecord(id: stock.id, name: "Stock", visible: false),
            BodyRecord(id: left.id, name: "Left Cutter", visible: false),
            BodyRecord(id: right.id, name: "Right Cutter", visible: false),
            BodyRecord(id: unrelated.id, name: "Fixture", visible: false)
        ]
        let document = try await openDocument(copyOf: package), baseline = document.part.package.manifest
        let operands = [stock.version, left.version, right.version]
        XCTAssertTrue(document.visibleGeometry.isEmpty); XCTAssertEqual(document.part.active[left.id], movedLeft)
        document.editFeature(boolean.id)
        XCTAssertEqual(document.visibleGeometry.map(\.version), operands)

        await document.previewAndAssert()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [result])
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 8640, accuracy: 1e-7)
        document.showCommandInputs()
        XCTAssertEqual(document.visibleGeometry.map(\.version), operands)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.orient(.top, animated: false)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(20, 12, 6.5), accuracy: 1e-9)

        await document.previewAndAssert()
        let settled = try document.firstPreviewBody()
        XCTAssertTrue(document.canPickBody(for: .tool))
        document.toggleBooleanToolPicking()
        XCTAssertTrue(document.isPickingBooleanTools)
        let camera = document.camera, size = CGSize(width: 512, height: 512), point = SIMD3<Double>(8, 8, 13)
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(point - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        guard case .solid(let pick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                   bodies: document.visibleGeometry, kind: .body)
        else { return XCTFail("The viewport did not pick the historical Left Cutter.") }
        XCTAssertEqual(pick.version, left.version)
        document.selectCurrent(pick)
        XCTAssertEqual(document.command?.booleanTools, [right.version])
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version, right.version])
        document.cancelCommand()
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.command?.booleanTools, [left.version, right.version])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)

        document.toggleBooleanToolPicking()
        document.selectCurrent(pick)
        document.toggleBooleanToolPicking()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 9120, accuracy: 1e-7)
        document.applyPreview()
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(stock.version), .tool(right.version)])
        XCTAssertEqual(document.part.active[left.id], movedLeft); XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.part.package.manifest.bodies, baseline.bodies)
    }

    func testMultiToolBooleanUnionCombinesAnOverlappingChainInOneTarget() async throws {
        let service = geometry, stock = try await service.box(width: 10, depth: 10, height: 10)
        let seed = try await service.box(width: 6, depth: 10, height: 10)
        let far = try await service.transform(seed, by: .init(translation: SIMD3(12, 0, 0)))
        let bridge = try await service.transform(seed, by: .init(translation: SIMD3(8, 0, 0)))
        let detached = try await service.transform(seed, by: .init(translation: SIMD3(28, 0, 0)))
        let joined = try await service.cut(stock, with: [far, bridge], joining: true)
        let properties = try await service.properties(of: joined)
        assertSolid(properties, volume: 1_800, volumeAccuracy: 1e-7)
        XCTAssertEqual(properties.maximum.x, 18, accuracy: 1e-7)
        try await expectGeometryFailure("Every tool must contribute to one connected result.") {
            _ = try await service.cut(stock, with: [bridge, detached], joining: true)
        } verify: { failure in XCTAssertEqual(failure.kind, .multipleResults) }
    }

    func testMultiToolBooleanIntersectionKeepsOnlyTheSolidCommonToEveryTool() async throws {
        let service = geometry
        let points = [Point2(0, 0), Point2(10, 0), Point2(10, 10), Point2(7, 10),
                      Point2(7, 3), Point2(3, 3), Point2(3, 10), Point2(0, 10)]
        let profile = SketchDraft(entities: points.indices.map { index in
            SketchEntity(.line(points[index], points[(index + 1) % points.count]))
        })
        let extruded = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 5)
        let stock = try XCTUnwrap(extruded.first?.solid)
        let crossing = try await service.box(width: 12, depth: 2, height: 3)
        let bridge = try await service.transform(crossing, by: .init(translation: SIMD3(-1, 5, 1)))
        let pad = try await service.box(width: 1, depth: 4, height: 4)
        let left = try await service.transform(pad, by: .init(translation: SIMD3(1, 4, 0.5)))
        let right = try await service.transform(pad, by: .init(translation: SIMD3(8, 4, 0.5)))
        // The bridge crosses both arms of the U. A later tool can still leave one solid.
        try await expectGeometryFailure("The first tool alone should have two separate results.") {
            _ = try await service.intersect(stock, with: bridge)
        } verify: { failure in XCTAssertEqual(failure.kind, .multipleResults) }
        for tools in [[bridge, left], [left, bridge]] {
            let intersection = try await service.intersect(stock, with: tools)
            let properties = try await service.properties(of: intersection)
            assertSolid(properties, volume: 6, volumeAccuracy: 1e-7)
            XCTAssertEqual(properties.minimum.y, 5, accuracy: 1e-7)
            XCTAssertEqual(properties.maximum.y, 7, accuracy: 1e-7)
        }
        try await expectGeometryFailure("Separate overlaps with the target are insufficient for a common volume.") {
            _ = try await service.intersect(stock, with: [left, right])
        } verify: { failure in XCTAssertEqual(failure.kind, .noMaterialEffect); XCTAssertEqual(failure.fields, [.tool]) }
    }

    @MainActor func testViewportBodyRolesSelectBooleanOperandsBeforeTheFeatureAndUndo() async throws {
        let history = makeHistory()
        for (x, height) in [(0.0, 5.0), (5, 5), (12, 8)] {
            let draft = try SketchDraft.rectangle(Point2(x, 0), Point2(x + 10, 10))
            let sketch = try await add(Feature.sketch(draft), to: history)
            try await append(Feature.extrude(sketch.id, distance: height), to: history)
        }
        let bodies = history.current.bodies
        XCTAssertEqual(bodies.count, 3)
        let left = bodies[0].version, right = bodies[1].version, hidden = bodies[2].version
        var package = history.current.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == hidden.bodyId })
        package.manifest.bodies[hiddenIndex].visible = false
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Overlapping Bodies.maccad")
        try await NativePackage.save(package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        document.orient(.top, animated: false)
        let size = CGSize(width: 512, height: 512)
        func pick(atX x: Float, kind: SceneDocument.Pick.Kind) -> SceneDocument.Pick? {
            let clip = document.camera.matrix(aspect: 1) * SIMD4(x, 5, 5, 1)
            let point = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            return ViewportPick.find(point: point, size: size, camera: document.camera,
                                     bodies: document.visibleGeometry, kind: kind, target: nil)
        }
        let leftFace = try XCTUnwrap(pick(atX: 2, kind: .face)), rightFace = try XCTUnwrap(pick(atX: 13, kind: .face))
        XCTAssertEqual(leftFace.version, left); XCTAssertEqual(rightFace.version, right)
        document.selectCurrent(rightFace)
        document.select(leftFace, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.selectedBody, left.bodyId)
        document.select(leftFace, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [rightFace]); XCTAssertEqual(document.selectedBody, right.bodyId)
        document.beginCommand(.transform)
        XCTAssertEqual(document.command?.target, right)
        document.cancelEditing()
        document.select(rightFace, additive: true, generation: document.viewportGeneration)
        XCTAssertTrue(document.picks.isEmpty); XCTAssertNil(document.selectedBody)
        document.beginCommand(.boolean) { $0.operation = .cut }
        func clickBody(_ x: Float) { document.selectCurrent(pick(atX: x, kind: .body)) }
        let stale = document.viewportGeneration
        document.toggleBodyPicking(for: .target)
        XCTAssertEqual(document.bodyPickRole, .target)
        let pickGeneration = document.viewportGeneration, draft = document.command
        document.cancelCommand()
        XCTAssertNil(document.bodyPickRole); XCTAssertEqual(document.command, draft)
        XCTAssertNotEqual(document.viewportGeneration, pickGeneration)
        document.toggleBodyPicking(for: .target)
        document.select(.init(kind: .body, version: right, key: ""), additive: false, generation: stale)
        XCTAssertEqual(document.command?.target, left)
        clickBody(13)
        XCTAssertEqual(document.command?.target, right); XCTAssertNil(document.command?.tool)
        XCTAssertNil(document.bodyPickRole); XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        document.toggleBodyPicking(for: .tool)
        clickBody(13)
        XCTAssertEqual(document.inputIssue?.fields, [.tool]); XCTAssertNil(document.command?.tool)
        clickBody(2)
        XCTAssertNil(document.inputIssue); XCTAssertEqual(document.command?.tool, left)
        XCTAssertNil(document.bodyPickRole)
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The Boolean should preview")
        XCTAssertEqual(document.removedBodyCount, 1)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integer: 0))
        document.applyPreview()
        let boolean = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(boolean.inputs, [.target(right), .tool(left)]); XCTAssertNil(document.part.active[left.bodyId])
        XCTAssertEqual(document.part.active[hidden.bodyId], hidden)
        XCTAssertEqual(try XCTUnwrap(document.part.visibleBodies.first).scene.properties.volume, 250, accuracy: 1e-6)
        document.editFeature(boolean.id)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        document.cancelEditing()
        document.undo()
        XCTAssertEqual(document.part.visibleBodies.map(\.version), [left, right])
        document.beginCommand(.boolean) { $0.operation = .cut }
        document.setCommandBody(right, for: .target)
        document.setCommandBody(hidden, for: .tool)
        await document.previewAndAssert()
        XCTAssertEqual(document.removedBodyCount, 1)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [left.bodyId, right.bodyId])
        document.cancelEditing()
        document.selectBody(left.bodyId)
        document.beginCommand(.transform)
        document.toggleBodyPicking(for: .target)
        document.select(.init(kind: .body, version: hidden, key: ""), additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.target, left)
        document.setCommandBody(hidden, for: .target)
        XCTAssertEqual(document.command?.target, hidden); XCTAssertNil(document.bodyPickRole)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        await document.previewCommand { $0.translation[2] = "5" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.visibleGeometry.map(\.id), [left.bodyId, right.bodyId, hidden.bodyId])
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integer: 2))
        document.applyPreview()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [left, right])
        XCTAssertEqual(document.part.package.manifest.bodies.first { $0.id == hidden.bodyId }?.visible, false)
        let applied = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(document.selectedFeature, applied.id); XCTAssertNil(document.selectedBody)
        XCTAssertEqual(document.focusedBody?.id, hidden.bodyId)
        XCTAssertEqual(document.inspectedBodies.map(\.id), [hidden.bodyId])
        let magnitude = try XCTUnwrap(document.focusedBody?.scene.properties.volume)
        XCTAssertEqual(magnitude, 800, accuracy: 1e-6)
        document.measure()
        let volume = MeasurementState.reading(.init(mode: .volume, magnitude: magnitude))
        try await waitUntil { document.measurement == volume }
        XCTAssertEqual(document.measurement, volume)
        document.beginCommand(.transform)
        XCTAssertEqual(document.command?.target, document.part.active[hidden.bodyId])
        document.cancelEditing()
        document.undo()
        XCTAssertNil(document.selectedFeature); XCTAssertEqual(document.part.active[hidden.bodyId], hidden)
    }

    @MainActor func testCandidateReusesIndependentGeometryAndChecksThatTargetsAreStillActive() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        func stock(_ start: Point2) async throws -> (Feature, EvaluatedBody) {
            let sketch = try await add(Feature.rectSketch(start, start + Point2(10, 10)), to: history)
            let extrusion = try await add(Feature.extrude(sketch.id, distance: 8), to: history)
            return (extrusion, try XCTUnwrap(history.current.bodies.last))
        }
        let (extrusion, first) = try await stock(.zero)
        let (_, independent) = try await stock(Point2(28, 0))
        let earlier = Feature(.transform(.init(translation: SIMD3(0, 0, 3))), inputs: [.target(first.version)], enabled: false)
        let later = Feature(.transform(.init(translation: SIMD3(2, 0, 0))), inputs: [.target(first.version)])
        try await append([earlier, later], to: history)
        let initial = history.current
        XCTAssertTrue(initial.versions[independent.version]?.scene.solid === independent.scene.solid)
        var modified = initial.package
        let stockIndex = try XCTUnwrap(modified.manifest.features.firstIndex { $0.id == extrusion.id })
        modified.manifest.features[stockIndex].parameters = .extrude(.init(distance: 11))
        let resized = try await history.prepare(modified, editing: extrusion.id)
        XCTAssertTrue(resized.downstreamProblems.isEmpty)
        XCTAssertTrue(resized.result.versions[independent.version]?.scene.solid === independent.scene.solid)
        let moved = BodyVersion(first.id, later.id), rebuilt = try XCTUnwrap(resized.result.versions[moved])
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
        let rename = try await prepareEdit(history) { $0.manifest.features[enableIndex].name = "Stock offset" }
        XCTAssertTrue(rename.downstreamProblems.isEmpty)
        XCTAssertEqual(rename.result.states[later.id], .blocked("Stock offset already consumed the target body version."))
        try history.commit(rename)
        let invalidCut = Feature(.boolean(.cut), inputs: [.target(independent.version), .tool(first.version)])
        try await assertGeometryFailure("A previously consumed tool version cannot be reused.") {
            try await append(invalidCut, to: history)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.tool])
            XCTAssertEqual(failure.message, "Stock offset already consumed the tool body version.")
        }
    }

    @MainActor func testColoredSTEPUnionChamferTransformAndSTL() async throws {
        let service = geometry, directory = try temporaryFolder(), step = directory.appendingPathComponent("Colors.step")
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let moved = try await service.transform(stock, by: .init(translation: SIMD3(5, 0, 0)))
        let red = [0.8, 0.1, 0.1, 1.0]
        try await service.writeSTEP([.init(solid: stock, name: "Red stock", rgba: red),
            .init(solid: moved, name: "Blue tool", rgba: [0.1, 0.1, 0.8, 1])
        ], to: step)
        let document = try await openSTEPDocument(at: step, geometry: service, recoveryRoot: directory)
        XCTAssertNil(document.error); XCTAssertEqual(document.part.bodies.count, 2)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["Red stock", "Blue tool"])
        let target = try firstBody(in: document.part), tool = try XCTUnwrap(document.part.bodies.last)
        XCTAssertEqual(tool.scene.properties.minimum.x, 5, accuracy: 1e-6)
        let color = try XCTUnwrap(target.rgba)
        for (value, expected) in zip(color, red) { XCTAssertEqual(value, expected, accuracy: 0.002) }
        document.selectBody(target.id)
        document.beginCommand(.boolean)
        await document.previewCommand { $0.tool = tool.version }
        XCTAssertNil(document.error); XCTAssertNotNil(document.preview)
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 1)
        let union = try firstBody(in: document.part)
        XCTAssertEqual(union.id, target.id); XCTAssertEqual(union.rgba, target.rgba)
        XCTAssertEqual(union.scene.properties.volume, 1500, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.bodies.count, 2)
        document.redo()
        let edge = try XCTUnwrap(union.scene.mesh.edgeReferences.sorted(by: { $0.key < $1.key }).first?.value)
        document.beginCommand(.chamfer)
        await document.previewCommand { $0.edges = [edge] }
        XCTAssertNil(document.error)
        document.applyPreview()
        let chamfer = try firstBody(in: document.part)
        XCTAssertLessThan(chamfer.scene.properties.volume, 1500)
        document.beginCommand(.transform)
        await document.previewCommand { $0.rotation = ["90", "0", "90"]; $0.translation = ["20", "5", "0"] }
        XCTAssertNil(document.error)
        document.applyPreview()
        let transformed = try firstBody(in: document.part)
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
        let parsed = try BinarySTL(contentsOf: stl)
        XCTAssertEqual(parsed.facets.count, 12)
        for facet in parsed.facets { XCTAssertGreaterThan(simd_dot(facet.normal, simd_cross(facet.b - facet.a, facet.c - facet.a)), 0) }
        XCTAssertEqual(parsed.signedVolume, pow(25.4, 3), accuracy: 0.005)
        XCTAssertEqual(SIMD3<Float>(parsed.bounds.minimum), .zero)
        XCTAssertEqual(SIMD3<Float>(parsed.bounds.maximum), SIMD3(repeating: 25.4))
    }

    @MainActor func testSaveConflictCopyAndRecoveryLease() async throws {
        let directory = try temporaryFolder(), native = directory.appendingPathComponent("Base.maccad")
        let copy = directory.appendingPathComponent("Copy.maccad")
        var package = PartPackage(manifest: PartManifest(occt: geometry.version))
        _ = try await NativePackage.save(package, to: native)
        let first = try makeDocument(recoveryRoot: directory), second = try makeDocument(recoveryRoot: directory)
        await first.openPart(native).value
        await second.openPart(native).value
        second.setUnits(.cm)
        await second.waitUntilIdle()
        await second.saveAndAssert(to: native)
        first.setUnits(.inch)
        await first.waitUntilIdle()
        let rejected = await first.savePart(to: native).value
        XCTAssertFalse(rejected); XCTAssertTrue(first.saveConflict)
        XCTAssertTrue(first.dirty)
        let sameLocationCopy = await first.savePart(to: native, asCopy: true).value
        XCTAssertFalse(sameLocationCopy); XCTAssertFalse(first.saveConflict)
        XCTAssertTrue(first.error?.contains("different location") == true)
        await first.saveAndAssert(to: copy, asCopy: true)
        XCTAssertFalse(first.dirty); XCTAssertEqual(first.url, copy)
        XCTAssertNotEqual(first.part.package.manifest.documentId, package.manifest.documentId)
        XCTAssertTrue(first.canUndo)
        first.undo()
        XCTAssertEqual(first.part.package.manifest.displayLengthUnit, .mm); XCTAssertEqual(first.url, copy)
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
        let newerDisk = try await NativePackage.open(native), offers = await RecoveryStore.offers(in: root)
        let offer = try XCTUnwrap(offers.first)
        XCTAssertTrue(offer.divergent)
        let claim = try RecoveryStore.claim(offer, in: root), recovered = try await claim.load()
        XCTAssertEqual(recovered.manifest, package.manifest)
        XCTAssertLessThan(recovered.manifest.revision, newerDisk.manifest.revision)
        XCTAssertEqual(newerDisk.manifest.displayLengthUnit, .cm)
        let claimedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(claimedOffers.isEmpty)
        let restored = try await openDocument(copyOf: recovered, claim: claim, recoveryRoot: root, assertNoError: false)
        XCTAssertTrue(restored.dirty)
        XCTAssertNotEqual(restored.part.package.manifest.documentId, recovered.manifest.documentId)
        let discarded = await restored.discardRecovery()
        XCTAssertTrue(discarded)
        let removedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(removedOffers.isEmpty)
    }

    @MainActor func testRevertClearsTheNewerRecoverySnapshotFromTheSameWindow() async throws {
        let directory = try temporaryFolder(), native = directory.appendingPathComponent("Stock.maccad")
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        let (history, _, extrusion) = try await makeStockHistory(size: Point2(10, 8), thickness: 6)
        let committed = history.current.package, bodyID = try XCTUnwrap(history.current.bodies.first?.id)
        let generation = try await NativePackage.save(committed, to: native), otherSessionID = CADID()
        weak var closedWindow: SceneDocument?
        do {
            let document = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .milliseconds(50))
            closedWindow = document
            await document.openPart(native).value
            XCTAssertFalse(document.dirty)
            await document.editFeatureAndApply(extrusion.id) { $0.amount = "9 mm" }
            document.setUnits(.cm)
            await document.waitUntilIdle()
            document.undo()
            XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
            XCTAssertTrue(document.canRedo)
            let discarded = document.part.package
            XCTAssertGreaterThan(discarded.manifest.revision, committed.manifest.revision)
            XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 720, accuracy: 1e-6)
            try await waitUntil(iterations: 500, interval: .milliseconds(20)) {
                document.recoveryStatus == "Recovery snapshot saved"
            }
            guard document.recoveryStatus == "Recovery snapshot saved" else {
                return XCTFail(document.recoveryStatus ?? "The dirty window did not write its recovery snapshot.")
            }
            let index = try await waitForRecoveryIndex(in: recovery, matching: discarded.manifest)
            let session = index.deletingLastPathComponent()
            // The live window holds its session lease, so the recovery picker
            // will not offer this snapshot until the window releases it.
            let activeOffers = await RecoveryStore.offers(in: recovery)
            XCTAssertTrue(activeOffers.isEmpty)
            let sessions = try FileManager.default.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
            XCTAssertEqual(sessions.count, 1)
            let entry = try JSONDecoder().decode(RecoveryStore.Entry.self, from: Data(contentsOf: index))
            XCTAssertEqual(entry.documentId, committed.manifest.documentId); XCTAssertEqual(entry.source, native)
            XCTAssertEqual(entry.generation, generation); XCTAssertEqual(entry.revision, discarded.manifest.revision)
            let snapshots = try FileManager.default.contentsOfDirectory(at: session, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "maccad" }
            XCTAssertEqual(snapshots.count, 1)
            let snapshotURL = try XCTUnwrap(snapshots.first), snapshot = try await NativePackage.open(snapshotURL)
            XCTAssertEqual(snapshot.manifest, discarded.manifest)
            // An ended session for the same file must survive this window's Revert.
            var otherSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: otherSessionID)
            try await otherSession?.snapshot(discarded, source: native, generation: generation, epoch: 0)
            otherSession = nil
            await document.openPart(native, replacing: true).value
            XCTAssertNil(document.error); XCTAssertNil(document.recoveryStatus)
            XCTAssertEqual(document.url, native); XCTAssertFalse(document.dirty)
            XCTAssertFalse(document.canUndo); XCTAssertFalse(document.canRedo)
            var restored = document.part.package.manifest
            XCTAssertGreaterThan(restored.revision, discarded.manifest.revision)
            restored.revision = committed.manifest.revision
            XCTAssertEqual(restored, committed.manifest)
            let stock = try firstBody(in: document.part)
            XCTAssertEqual(stock.id, bodyID); XCTAssertEqual(stock.scene.properties.volume, 480, accuracy: 1e-6)
            XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path))
            document.cancelOperations()
        }
        XCTAssertNil(closedWindow)
        let offers = await RecoveryStore.offers(in: recovery)
        XCTAssertEqual(offers.map(\.id), [otherSessionID])
        let onDisk = try await NativePackage.load(native)
        XCTAssertEqual(onDisk.generation, generation); XCTAssertEqual(onDisk.package.manifest, committed.manifest)
    }

    @MainActor func testAbortedQuitPreservesRecoveryAndResumesTheSameDirtyRevision() async throws {
        let directory = try temporaryFolder()
        let recovery = directory.appendingPathComponent("Recovery", isDirectory: true), originalID = CADID()
        var original = PartPackage(manifest: PartManifest(occt: geometry.version))
        original.manifest.revision = 10
        original.manifest.displayLengthUnit = .inch
        var originalSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
        try await originalSession?.snapshot(original, source: nil, generation: nil, epoch: 1)
        originalSession = nil
        let offers = await RecoveryStore.offers(in: recovery)
        let originalOffer = try XCTUnwrap(offers.first), claim = try RecoveryStore.claim(originalOffer, in: recovery)
        let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
        let originalBytes = try Data(contentsOf: originalIndex)
        let restored = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .seconds(2))
        let sibling = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .seconds(2))
        await restored.openCopy(original, claim: claim).value
        sibling.setUnits(.cm)
        await sibling.waitUntilIdle()
        XCTAssertTrue(restored.dirty); XCTAssertTrue(sibling.dirty)
        let restoredIndex = try await waitForRecoveryIndex(in: recovery, matching: restored.part.package.manifest)
        let restoredBytes = try Data(contentsOf: restoredIndex)
        let siblingIndex = try await waitForRecoveryIndex(in: recovery, matching: sibling.part.package.manifest)
        let siblingBytes = try Data(contentsOf: siblingIndex)
        restored.setUnits(.cm)
        await restored.waitUntilIdle()
        let dirty = restored.part.package.manifest
        XCTAssertEqual(dirty.displayLengthUnit, .cm); XCTAssertTrue(restored.beginCloseFinalization())
        XCTAssertTrue(sibling.beginCloseFinalization())
        let restoredDiscards = try await restored.prepareRecoveryForQuit()
        let siblingDiscards = try await sibling.prepareRecoveryForQuit()
        XCTAssertEqual(restoredDiscards.count, 2); XCTAssertEqual(siblingDiscards.count, 1)
        do {
            try await RecoveryStore.commitQuitDiscards(restoredDiscards + siblingDiscards, in: directory)
            XCTFail("Expected the recovery commit to reject a destination outside the prepared root.")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteInvalidFileName) }
        XCTAssertEqual(try Data(contentsOf: restoredIndex), restoredBytes)
        XCTAssertEqual(try Data(contentsOf: siblingIndex), siblingBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        restored.abortCloseFinalization()
        sibling.abortCloseFinalization()
        XCTAssertTrue(restored.canUndo); XCTAssertFalse(restored.fileFinalizing)
        let stillClaimed = try await claim.load()
        XCTAssertEqual(stillClaimed.manifest, original.manifest)
        let rescheduledIndex = try await waitForRecoveryIndex(in: recovery, matching: dirty)
        XCTAssertEqual(rescheduledIndex, restoredIndex); XCTAssertEqual(restored.part.package.manifest, dirty)
        XCTAssertTrue(restored.beginCloseFinalization()); XCTAssertTrue(sibling.beginCloseFinalization())
        let committedRestored = try await restored.prepareRecoveryForQuit()
        let committedSibling = try await sibling.prepareRecoveryForQuit()
        let snapshots = try FileManager.default.contentsOfDirectory(at: rescheduledIndex.deletingLastPathComponent(),
                                                                     includingPropertiesForKeys: nil)
        let snapshot = try await NativePackage.open(XCTUnwrap(snapshots.first { $0.pathExtension == "maccad" }))
        XCTAssertEqual(snapshot.manifest, dirty)
        try await RecoveryStore.commitQuitDiscards(committedRestored + committedSibling, in: recovery)
        for index in [restoredIndex, siblingIndex, originalIndex] { XCTAssertFalse(FileManager.default.fileExists(atPath: index.path)) }
    }

    @MainActor func testRejectedCloseAndRevertPreserveLiveRecoveryAndItsOriginalClaim() async throws {
        let directory = try temporaryFolder(), recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
        let native = directory.appendingPathComponent("Restored.maccad", isDirectory: true), originalID = CADID()
        var original = PartPackage(manifest: PartManifest(occt: geometry.version))
        original.manifest.revision = 10
        original.manifest.displayLengthUnit = .inch
        var originalSession: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
        try await originalSession?.snapshot(original, source: nil, generation: nil, epoch: 1)
        originalSession = nil
        let offers = await RecoveryStore.offers(in: recovery)
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: recovery)
        let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
        let originalBytes = try Data(contentsOf: originalIndex)
        let document = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .milliseconds(50))
        await document.openCopy(original, claim: claim).value
        let recovered = document.part.package.manifest
        let liveIndex = try await waitForRecoveryIndex(in: recovery, matching: recovered)
        let liveBytes = try Data(contentsOf: liveIndex), files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: recovery.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path) }
        XCTAssertTrue(document.beginCloseFinalization())
        let discarded = await document.discardRecovery()
        XCTAssertFalse(discarded)
        document.abortCloseFinalization()
        XCTAssertTrue(document.dirty); XCTAssertEqual(try Data(contentsOf: liveIndex), liveBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        await document.saveAndAssert(to: native)
        XCTAssertFalse(document.dirty)
        XCTAssertTrue(document.recoveryStatus?.contains("Recovery cleanup failed") == true)
        let savedPackage = try await NativePackage.open(native)
        XCTAssertEqual(savedPackage.manifest, recovered); XCTAssertEqual(try Data(contentsOf: liveIndex), liveBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        document.setUnits(.cm)
        await document.waitUntilIdle()
        document.setUnits(.m)
        await document.waitUntilIdle()
        document.undo()
        let edited = document.part.package.manifest
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo)
        let editedIndex = try await waitForRecoveryIndex(in: recovery, matching: edited)
        XCTAssertEqual(editedIndex, liveIndex)
        let editedBytes = try Data(contentsOf: editedIndex)
        await document.openPart(native, replacing: true).value
        XCTAssertNotNil(document.error); XCTAssertEqual(document.part.package.manifest, edited)
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo); XCTAssertEqual(try Data(contentsOf: liveIndex), editedBytes)
        XCTAssertEqual(try Data(contentsOf: originalIndex), originalBytes)
        let stillClaimed = try await claim.load()
        XCTAssertEqual(stillClaimed.manifest, original.manifest)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path)
        await document.openPart(native, replacing: true).value
        XCTAssertNil(document.error); XCTAssertFalse(document.dirty)
        XCTAssertFalse(document.canUndo); XCTAssertFalse(document.canRedo)
        XCTAssertGreaterThan(document.part.package.manifest.revision, edited.revision)
        XCTAssertEqual(document.unit, .inch); XCTAssertFalse(files.fileExists(atPath: liveIndex.path))
        XCTAssertFalse(files.fileExists(atPath: originalIndex.path))
    }

    @MainActor func testSaveRecoveryCleanupRetainsANewerSnapshotAndFencesOlderWrites() async throws {
        let root = try temporaryFolder(), originalID = CADID()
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

    @MainActor func testSavedRecoveryRetriesForCleanOpenAndClosingWindows() async throws {
        let files = FileManager.default
        for close in [false, true] {
            let directory = try temporaryFolder()
            let recovery = directory.appendingPathComponent("Recovery", isDirectory: true)
            let native = directory.appendingPathComponent("Saved.maccad", isDirectory: true), originalID = CADID()
            var original = PartPackage(manifest: PartManifest(occt: geometry.version))
            original.manifest.revision = 7
            original.manifest.displayLengthUnit = .inch
            var session: RecoveryStore.Session? = RecoveryStore.Session(root: recovery, id: originalID)
            try await session?.snapshot(original, source: nil, generation: nil, epoch: 1)
            session = nil
            let offers = await RecoveryStore.offers(in: recovery)
            let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: recovery)
            let originalIndex = recovery.appendingPathComponent(originalID.description).appendingPathComponent("entry.json")
            let document = SceneDocument(geometry: geometry, recoveryRoot: recovery, recoveryDelay: .milliseconds(50))
            await document.openCopy(original, claim: claim).value
            let liveIndex = try await waitForRecoveryIndex(in: recovery, matching: document.part.package.manifest)
            try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: recovery.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path) }
            await document.saveAndAssert(to: native)
            XCTAssertFalse(document.dirty); XCTAssertTrue(document.hasPendingSaveRecovery)
            let manifest = native.appendingPathComponent("manifest.json"), savedBytes = try Data(contentsOf: manifest)
            XCTAssertTrue(files.fileExists(atPath: liveIndex.path))
            XCTAssertTrue(files.fileExists(atPath: originalIndex.path))
            if close {
                XCTAssertTrue(document.beginCloseFinalization())
                await document.finishPendingSaveRecovery()
                XCTAssertTrue(document.hasPendingSaveRecovery); XCTAssertFalse(document.dirty)
            }
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recovery.path)
            if close {
                await document.finishPendingSaveRecovery()
            } else {
                try await waitUntil(iterations: 1000) { !document.hasPendingSaveRecovery }
            }
            XCTAssertFalse(document.hasPendingSaveRecovery); XCTAssertNil(document.recoveryStatus)
            XCTAssertFalse(document.dirty); XCTAssertFalse(files.fileExists(atPath: liveIndex.path))
            XCTAssertFalse(files.fileExists(atPath: originalIndex.path))
            XCTAssertEqual(try Data(contentsOf: manifest), savedBytes)
        }
    }

    @MainActor func testSaveDestinationIsClaimedUntilItBindsOrTheSaveStops() async throws {
        let directory = try temporaryFolder()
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
        let document = try await openDocument(at: original, recoveryRoot: directory, assertNoError: false)
        let originalLocation = NativeDocumentLocation(original), destinationLocation = NativeDocumentLocation(destination)
        XCTAssertTrue(document.ownsNativeLocation(originalLocation))
        XCTAssertFalse(document.ownsNativeLocation(destinationLocation))
        let replacing = document.savePart(to: destination, asCopy: true)
        // A Finder Open event after the Save panel returns must find this window,
        // even while the existing destination still has its previous generation.
        XCTAssertTrue(document.ownsNativeLocation(destinationLocation))
        XCTAssertTrue(document.ownsNativeLocation(originalLocation)); XCTAssertEqual(document.url, original)
        let replaced = await replacing.value
        XCTAssertTrue(replaced, document.error ?? ""); XCTAssertEqual(document.url, destination)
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
        let invalidLocation = NativeDocumentLocation(invalid), failing = document.savePart(to: invalid, asCopy: true)
        XCTAssertTrue(document.ownsNativeLocation(invalidLocation))
        let didSaveInvalid = await failing.value
        XCTAssertFalse(didSaveInvalid); XCTAssertFalse(document.ownsNativeLocation(invalidLocation))
        XCTAssertEqual(try Data(contentsOf: invalid), originalBytes); XCTAssertEqual(document.url, destination)
        XCTAssertTrue(document.ownsNativeLocation(NativeDocumentLocation(renamed)))
    }

    @MainActor func testSaveCopyRejectsAnAliasOfTheBoundDocument() async throws {
        let directory = try temporaryFolder(), real = directory.appendingPathComponent("Real", isDirectory: true)
        let alias = directory.appendingPathComponent("Alias", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
        let original = real.appendingPathComponent("Base.maccad", isDirectory: true)
        let aliasOfOriginal = alias.appendingPathComponent("Base.maccad", isDirectory: true)
        let distinct = alias.appendingPathComponent("Separate.maccad", isDirectory: true)
        let initial = PartPackage(manifest: PartManifest(occt: geometry.version))
        let originalGeneration = try await NativePackage.save(initial, to: original)
        let document = try await openDocument(at: original, recoveryRoot: directory, assertNoError: false)
        document.setUnits(.cm)
        await document.waitUntilIdle()
        let aliasedCopy = await document.savePart(to: aliasOfOriginal, asCopy: true).value
        XCTAssertFalse(aliasedCopy); XCTAssertTrue(document.error?.contains("different location") == true)
        let differentCase = real.appendingPathComponent("base.maccad", isDirectory: true)
        if FileManager.default.fileExists(atPath: differentCase.path) {
            let caseAliasedCopy = await document.savePart(to: differentCase, asCopy: true).value
            XCTAssertFalse(caseAliasedCopy); XCTAssertTrue(document.error?.contains("different location") == true)
        }
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.url, original)
        XCTAssertEqual(document.part.package.manifest.documentId, initial.manifest.documentId)
        let preserved = try await NativePackage.load(original)
        XCTAssertEqual(preserved.generation, originalGeneration)
        XCTAssertEqual(preserved.package.manifest, initial.manifest)
        await document.saveAndAssert(to: aliasOfOriginal)
        XCTAssertFalse(document.dirty)
        let updated = try await NativePackage.load(original)
        XCTAssertEqual(updated.package.manifest.documentId, initial.manifest.documentId)
        XCTAssertEqual(updated.package.manifest.displayLengthUnit, .cm)
        document.setUnits(.inch)
        await document.waitUntilIdle()
        await document.saveAndAssert(to: distinct, asCopy: true)
        XCTAssertEqual(document.url, distinct); XCTAssertFalse(document.dirty)
        let atSource = try await NativePackage.load(original), atCopy = try await NativePackage.load(distinct)
        XCTAssertEqual(atSource.generation, updated.generation)
        XCTAssertNotEqual(atCopy.package.manifest.documentId, initial.manifest.documentId)
        XCTAssertEqual(atCopy.package.manifest.displayLengthUnit, .inch)
    }

    @MainActor func testCoincidentSTEPOccurrencesRetainTheirOwnStylesThroughRoundTrip() async throws {
        let directory = try temporaryFolder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        var contents = try String(contentsOf: fixture, encoding: .utf8)
        let commonPlacement = [("#20 = CARTESIAN_POINT('',(20.,-7.,0.));", "#20 = CARTESIAN_POINT('',(-6.,4.,3.));"),
            ("#24 = CARTESIAN_POINT('',(52.,15.,-2.));", "#24 = CARTESIAN_POINT('',(-6.,4.,3.));"),
            ("#26 = DIRECTION('',(0.,1.,0.));", "#26 = DIRECTION('',(1.,0.,-0.));")
        ]
        for (original, replacement) in commonPlacement {
            contents.replaceSubrange(try XCTUnwrap(contents.range(of: original)), with: replacement)
        }
        let source = directory.appendingPathComponent("Coincident Colored Occurrences.step")
        try Data(contents.utf8).write(to: source)
        let expected = [
            ExpectedBody(name: "Definition Red", volume: 160, minimum: SIMD3(-6, 4, 3), maximum: SIMD3(4, 12, 5), rgba: [1, 0, 0, 1]),
            ExpectedBody(name: "Override Blue", volume: 160, minimum: SIMD3(-6, 4, 3), maximum: SIMD3(4, 12, 5), rgba: [0, 0, 1, 1]),
            ExpectedBody(name: "Override Green", volume: 160, minimum: SIMD3(-6, 4, 3), maximum: SIMD3(4, 12, 5), rgba: [0, 1, 0, 1])
        ]
        func checkBodies(in document: SceneDocument) throws { try assertBodies(in: document, matching: expected, boundsAccuracy: 0) }
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
        try checkBodies(in: document)
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .importSTEP(_, let instances) = feature.parameters else { return XCTFail("Expected a STEP import feature.") }
        XCTAssertEqual(Set(instances.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(instances.map(\.instancePath)).count, 3)
        let destination = directory.appendingPathComponent("Exported Occurrences.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        let reopened = try await openSTEPDocument(at: destination, recoveryRoot: directory)
        try checkBodies(in: reopened)
    }

    @MainActor func testNestedSTEPOccurrenceStylesFollowTheirOwnAssemblyPath() async throws {
        let directory = try temporaryFolder()
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let expectedColors = [[1.0, 0, 0, 1], [0.0, 0, 1, 1], [0.0, 1, 0, 1]]
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
        document.assertCleanImport()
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
        let reopened = try await openSTEPDocument(at: destination, recoveryRoot: directory)
        reopened.assertCleanImport()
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
        let localized = try await geometry.importSTEP(faceStyle)
        XCTAssertTrue(localized.skipped.isEmpty)
        XCTAssertEqual(localized.solids.map(\.rgba), [expectedColors[0], expectedColors[0], expectedColors[2]].map(Optional.some))
    }

    @MainActor func testAssemblyNavigatorKeepsNamedOccurrencesSeparateAcrossImportsAndReopen() async throws {
        let directory = try temporaryFolder()
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        let features = document.part.package.manifest.features
        XCTAssertEqual(features.count, 2)
        let active = Set(document.part.active.keys)
        XCTAssertEqual(active.count, 6)
        let navigator = AssemblyNavigator(features: features, activeBodies: active)
        let rows = navigator.rows(matching: active, collapsed: [])
        XCTAssertEqual(rows.compactMap(\.title), [
            "colored-nested-occurrences.step (1)", "Stock Run", "Carrier A", "Carrier B", "Carrier C",
            "colored-nested-occurrences.step (2)", "Stock Run", "Carrier A", "Carrier B", "Carrier C"
        ])
        guard case .importSTEP(_, let first) = features.first?.parameters,
              case .importSTEP(_, let second) = features.last?.parameters else {
            return XCTFail("Expected two independent imports.")
        }
        XCTAssertEqual(first.map(\.instanceNames), ["Carrier A", "Carrier B", "Carrier C"].map { ["Stock Run", $0, "Stock Child"] })
        XCTAssertEqual(first.map(\.instancePath), second.map(\.instancePath))
        XCTAssertTrue(Set(first.map(\.bodyId)).isDisjoint(with: second.map(\.bodyId)))
        let filter = NavigatorFilter("carrier b")
        let hits = Set(active.filter {
            filter.matchesAssembly((navigator.labelsByBody[$0] ?? []) + ["Bracket"], visibility: "Visible")
        })
        XCTAssertEqual(hits, [first[1].bodyId, second[1].bodyId])
        let hidden = NavigatorFilter("carrier b hidden")
        let branchNames = try XCTUnwrap(navigator.labelsByBody[first[1].bodyId])
        XCTAssertTrue(hidden.matchesAssembly(branchNames, visibility: "Hidden"))
        XCTAssertFalse(hidden.matchesAssembly(branchNames, visibility: "Visible"))
        let filtered = navigator.rows(matching: hits, collapsed: [])
        XCTAssertEqual(filtered.compactMap(\.title), ["colored-nested-occurrences.step (1)", "Stock Run", "Carrier B",
                                                       "colored-nested-occurrences.step (2)", "Stock Run", "Carrier B"])
        let groupID = AssemblyNavigator.GroupID(importFeature: features[0].id, path: Array(first[1].instancePath.prefix(2)))
        let carrier = try XCTUnwrap(navigator.groups[groupID])
        XCTAssertEqual(carrier.bodies, [first[1].bodyId])
        XCTAssertFalse(navigator.rows(matching: active, collapsed: [groupID]).contains { $0.id == .body(first[1].bodyId) })
        let manifest = document.part.package.manifest
        document.isolateBodies(carrier.bodies)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [first[1].bodyId])
        XCTAssertEqual(document.selectedBody, first[1].bodyId)
        XCTAssertEqual(document.exportScope().visible.count, 6)
        XCTAssertEqual(document.part.package.manifest, manifest)
        document.exitBodyIsolation()
        let repeatedChecklist = ExportBodyChecklist(scope: document.exportScope())
        XCTAssertEqual(repeatedChecklist.scope.bodies.first { $0.id == first[1].bodyId }?.assemblyPath,
                       ["colored-nested-occurrences.step (1)", "Stock Run", "Carrier B"])
        XCTAssertEqual(repeatedChecklist.scope.bodies.first { $0.id == second[1].bodyId }?.assemblyPath,
                       ["colored-nested-occurrences.step (2)", "Stock Run", "Carrier B"])
        func checkDrawingBodies() {
            let choices = ShopDrawingBodyOption.options(in: document, retaining: nil)
            XCTAssertEqual(Set(choices.map(\.name)).count, 6); XCTAssertTrue(choices.allSatisfy(\.isAvailable))
            XCTAssertEqual(choices.filter { $0.matches("carrier b") }.map(\.id), [first[1].bodyId, second[1].bodyId])
            XCTAssertEqual(choices.filter { $0.matches("step (2)") }.map(\.id), second.map(\.bodyId))
            XCTAssertEqual(choices.filter { $0.matches("stock child (5 of 6)") }.map(\.id), [second[1].bodyId])
            XCTAssertTrue(choices.filter { $0.matches("carrier z") }.isEmpty)
        }
        checkDrawingBodies()
        let file = directory.appendingPathComponent("Named Assemblies.maccad")
        await document.saveAndAssert(to: file)
        await document.openPart(file).value
        XCTAssertEqual(document.part.package.manifest.features, features)
        checkDrawingBodies()
        let reopened = AssemblyNavigator(features: document.part.package.manifest.features, activeBodies: Set(document.part.active.keys))
        XCTAssertEqual(reopened.rows(matching: active, collapsed: []).map(\.id), rows.map(\.id))
        let afterConsumption = active.subtracting([first[1].bodyId])
        let activeTree = AssemblyNavigator(features: features, activeBodies: afterConsumption)
        XCTAssertNil(activeTree.groups[groupID])
        XCTAssertTrue(activeTree.rows(matching: afterConsumption, collapsed: []).contains { $0.id == .body(second[1].bodyId) })
        let encoded = try JSONEncoder().encode(first[0])
        var malformed = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        malformed["instanceNames"] = ["Name without the rest of the path"]
        let invalid = try JSONSerialization.data(withJSONObject: malformed)
        XCTAssertThrowsError(try JSONDecoder().decode(ImportedPart.self, from: invalid))
        let legacy = ImportedPart(bodyId: first[0].bodyId, partKey: first[0].partKey, payload: CADID(), instancePath: first[0].instancePath)
        let oldFeature = Feature(.importSTEP("Legacy.step", [legacy]), inputs: [])
        let oldNavigator = AssemblyNavigator(features: [oldFeature], activeBodies: [legacy.bodyId])
        let oldRows = oldNavigator.rows(matching: [legacy.bodyId], collapsed: [])
        XCTAssertEqual(oldRows.compactMap(\.title), ["Legacy.step", "Assembly 1", "Assembly 1"])
        XCTAssertEqual(oldRows.last?.id, .body(legacy.bodyId))
    }

    @MainActor func testUniformAssemblyOccurrenceColorsOverrideStockDefinitionAndSurviveReopening() async throws {
        let directory = try temporaryFolder()
        let source = fixtures.appendingPathComponent("Exchange/colored-assembly-occurrences.step")
        let expected = [(13.0, [1.0, 0, 0, 1]), (25.0, [0.0, 0, 1, 1]), (37.0, [0.0, 1, 0, 1]), (49.0, [1.0, 1, 0, 1])]
        func check(_ document: SceneDocument) throws {
            document.assertCleanImport()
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
        let imported = try await openSTEPDocument(at: source, recoveryRoot: directory)
        try check(imported)
        let (savedDocument, _) = try await saveAndReopenDocument(imported, in: directory, named: "Assembly Colors.maccad")
        try check(savedDocument)
        let exchange = directory.appendingPathComponent("Assembly Colors Export.step")
        await savedDocument.exportSTEP(to: exchange)?.value
        XCTAssertEqual(savedDocument.exportedName, exchange.path)
        let reopened = try await openSTEPDocument(at: exchange, recoveryRoot: directory)
        try check(reopened)
    }

    @MainActor func testColoredEmbeddedSTEPOccurrencesRoundTrip() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let expected = [
            ExpectedBody(name: "Definition Red", volume: 160, minimum: SIMD3(-6, 4, 3), maximum: SIMD3(4, 12, 5), rgba: [1, 0, 0, 1]),
            ExpectedBody(name: "Override Blue", volume: 160, minimum: SIMD3(20, -7, 0), maximum: SIMD3(30, 1, 2), rgba: [0, 0, 1, 1]),
            ExpectedBody(name: "Override Green", volume: 160, minimum: SIMD3(44, 15, -2), maximum: SIMD3(52, 25, 0), rgba: [0, 1, 0, 1])
        ]
        func checkBodies(in document: SceneDocument) throws { try assertBodies(in: document, matching: expected) }
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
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
        let reopened = try await openSTEPDocument(at: destination, recoveryRoot: directory)
        try checkBodies(in: reopened)
    }

    @MainActor func testMultibodySTEPSolidColorsSurviveNativeSaveAndSTEPReexport() async throws {
        let directory = try temporaryFolder()
        let input = fixtures.appendingPathComponent("Exchange/colored-multibody.step"), red = [1.0, 0, 0, 1]
        let blue = [0.0, 0, 1, 1], green = [0.0, 1, 0, 1]
        let expected = [(SIMD3<Double>(100, 0, 0), "Source Colors", red as [Double]?),
            (SIMD3<Double>(120, 0, 0), "Source Colors", blue),
            (SIMD3<Double>(140, 0, 0), "Source Colors", nil),
            (SIMD3<Double>(200, 10, 0), "Occurrence Green", green),
            (SIMD3<Double>(220, 10, 0), "Occurrence Green", green), (SIMD3<Double>(240, 10, 0), "Occurrence Green", green)
        ].map { ExpectedBody(name: $0.1, volume: 120, minimum: $0.0, maximum: $0.0 + SIMD3(4, 5, 6), rgba: $0.2, expectNilRGBA: $0.2 == nil) }
        func checkBodies(in document: SceneDocument) throws { try assertBodies(in: document, matching: expected, sortedByX: true) }
        let document = try await openSTEPDocument(at: input, recoveryRoot: directory)
        try checkBodies(in: document)
        let imported = document.part.package.manifest, feature = try XCTUnwrap(imported.features.first)
        guard case .importSTEP(_, let solids) = feature.parameters else { return XCTFail("Expected a STEP import feature.") }
        XCTAssertEqual(Set(solids.map(\.partKey)).count, 1); XCTAssertEqual(Set(solids.map(\.instancePath)).count, 2)
        XCTAssertEqual(solids.filter { $0.rgba == nil }.count, 1)
        let (reopened, _) = try await saveAndReopenDocument(document, in: directory, named: "Multibody.maccad")
        XCTAssertEqual(reopened.part.package.manifest, imported)
        try checkBodies(in: reopened)
        let exported = directory.appendingPathComponent("Multibody.step")
        await reopened.exportSTEP(to: exported)?.value
        XCTAssertEqual(reopened.exportedName, exported.path)
        let roundTrip = try await openSTEPDocument(at: exported, recoveryRoot: directory)
        try checkBodies(in: roundTrip)
    }

    @MainActor func testSTEPExportPreservesCoincidentBodiesSharingOneNativePayload() async throws {
        let directory = try temporaryFolder(), box = try await geometry.box(width: 10, depth: 8, height: 2)
        let placed = try await geometry.transform(box, by: .init(translation: SIMD3(13, -6, 4)))
        let bytes = try await geometry.encodeBRep(placed), payloadID = CADID()
        let first = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: payloadID, instancePath: ["First"], rgba: [1, 0, 0, 1])
        let second = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: payloadID,
                                  instancePath: ["Second"], rgba: [0, 0, 1, 1])
        let outputs = [first, second].map { part in
            FeatureOutput(part.bodyId, .create, Provenance.imported(partKey: part.partKey,
                                                                    instancePath: part.instancePath, slot: part.bodySlot))
        }
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [Feature(.importSTEP("Coincident Parts.step", [first, second]), inputs: [], outputs: outputs)]
        manifest.bodies = [BodyRecord(id: first.bodyId, name: "Stock A"), BodyRecord(id: second.bodyId, name: "Stock B")]
        manifest.payloads = [PayloadRecord(path: first.payloadPath, bytes: bytes)]
        let native = directory.appendingPathComponent("Coincident Stock.maccad", isDirectory: true)
        try await NativePackage.save(PartPackage(manifest: manifest, geometry: [first.payloadPath: bytes]), to: native)
        let minimum = SIMD3(13.0, -6, 4), maximum = SIMD3(23.0, 2, 6)
        let expected = [ExpectedBody(name: "Stock A", volume: 160, minimum: minimum, maximum: maximum, rgba: [1, 0, 0, 1]),
            ExpectedBody(name: "Stock B", volume: 160, minimum: minimum, maximum: maximum, rgba: [0, 0, 1, 1])
        ]
        func checkBodies(in document: SceneDocument) throws { try assertBodies(in: document, matching: expected) }
        let document = try await openDocument(at: native, recoveryRoot: directory, assertNoError: false)
        try checkBodies(in: document)
        XCTAssertEqual(document.part.package.manifest.payloads.count, 1)
        XCTAssertEqual(Set(document.part.bodies.map(\.id)), [first.bodyId, second.bodyId])
        let bodies = document.part.bodies
        XCTAssertTrue(bodies.first?.scene.solid === bodies.last?.scene.solid)
        let stockA = try XCTUnwrap(bodies.first { $0.id == first.bodyId })
        let stockB = try XCTUnwrap(bodies.first { $0.id == second.bodyId })
        let face = try XCTUnwrap(stockA.scene.mesh.planarFaceKeys.sorted().first)
        let faceA = SceneDocument.Pick(kind: .face, version: stockA.version,
                                       key: stockA.scene.mesh.faceReferences[face] ?? "", meshOrdinal: face)
        let faceB = SceneDocument.Pick(kind: .face, version: stockB.version,
                                       key: stockB.scene.mesh.faceReferences[face] ?? "", meshOrdinal: face)
        document.measureFaceDistance()
        document.selectBody(stockA.id)
        document.select(faceA, additive: true, generation: document.viewportGeneration)
        document.selectBody(stockB.id)
        XCTAssertEqual(document.focusedBody?.id, stockB.id); XCTAssertEqual(document.picks, [faceA])
        document.select(faceB, additive: true, generation: document.viewportGeneration)
        await document.waitForMeasurement()
        guard case .reading(let reading) = document.measurement else {
            return XCTFail("Expected a distance between the two body occurrences, received \(document.measurement).")
        }
        XCTAssertEqual(document.picks, [faceA, faceB]); XCTAssertEqual(reading.magnitude, 0)
        let span = try XCTUnwrap(reading.span)
        assertDistance(span.first, span.second, accuracy: 1e-8)
        document.selectBody(stockA.id)
        XCTAssertEqual(document.measurement, .reading(reading)); XCTAssertEqual(document.picks, [faceA, faceB])
        XCTAssertFalse(document.canUndo)
        document.finishMeasurement()
        let destination = directory.appendingPathComponent("Coincident Stock.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        XCTAssertEqual(document.part.package.manifest, manifest)
        let reopened = try await openSTEPDocument(at: destination, recoveryRoot: directory)
        try checkBodies(in: reopened)
        XCTAssertEqual(Set(reopened.part.bodies.map(\.id)).count, 2)
    }

    @MainActor func testDeletingOneImportKeepsTheSharedPayloadUntilTheLastReferenceIsRemoved() async throws {
        let directory = try temporaryFolder(), stock = try await geometry.box(width: 10, depth: 8, height: 2)
        let offcut = try await geometry.box(width: 3, depth: 2, height: 1)
        let shared = try await geometry.encodeBRep(stock), unique = try await geometry.encodeBRep(offcut)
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
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [deleted, retained]
        manifest.bodies = [BodyRecord(id: first.bodyId, name: "Stock A"), BodyRecord(id: second.bodyId, name: "Stock B"),
                           BodyRecord(id: third.bodyId, name: "Offcut")]
        let expected = PayloadRecord(path: first.payloadPath, bytes: shared)
        manifest.payloads = [expected, PayloadRecord(path: third.payloadPath, bytes: unique)]
        let native = directory.appendingPathComponent("Shared Imports.maccad", isDirectory: true)
        try await NativePackage.save(.init(manifest: manifest, geometry: [first.payloadPath: shared, third.payloadPath: unique]),
                                     to: native)
        let document = try await openDocument(at: native, recoveryRoot: directory)
        XCTAssertEqual(document.part.states[retained.id], .suppressed)
        XCTAssertEqual(Set(document.part.bodies.map(\.id)), [first.bodyId, third.bodyId])
        document.selectFeature(deleted.id)
        document.deleteSelected()
        await document.waitUntilIdle()
        XCTAssertNil(document.error); XCTAssertEqual(document.part.package.manifest.features, [retained])
        XCTAssertEqual(document.part.package.manifest.payloads, [expected])
        XCTAssertEqual(document.part.package.geometry, [second.payloadPath: shared]); XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, manifest.features)
        XCTAssertEqual(document.part.package.manifest.payloads, manifest.payloads)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features, [retained])
        XCTAssertEqual(document.part.package.geometry, [second.payloadPath: shared])
        await document.saveAndAssert(to: native)
        let reopened = try await openDocument(at: native, recoveryRoot: directory)
        XCTAssertEqual(reopened.part.states[retained.id], .suppressed)
        reopened.selectFeature(retained.id)
        reopened.toggleSuppressed()
        await reopened.waitUntilIdle()
        XCTAssertEqual(reopened.part.states[retained.id], .valid)
        let body = try firstBody(in: reopened.part)
        XCTAssertEqual(body.id, second.bodyId); XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
        reopened.deleteSelected()
        await reopened.waitUntilIdle()
        XCTAssertNil(reopened.error); XCTAssertTrue(reopened.part.package.manifest.features.isEmpty)
        XCTAssertTrue(reopened.part.package.manifest.bodies.isEmpty)
        XCTAssertTrue(reopened.part.package.manifest.payloads.isEmpty)
        XCTAssertTrue(reopened.part.package.geometry.isEmpty)
    }

    @MainActor func testSTEPExportsLongUnicodeAndLiteralEscapeTextAsExactBodyNames() async throws {
        let service = geometry, directory = try temporaryFolder()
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
        let frozenBodies = bodies, destination = directory.appendingPathComponent("Body Names.step")
        try await STEPDestination.write(to: destination) { try await service.writeSTEP(frozenBodies, to: $0) }
        let document = try await openSTEPDocument(at: destination, geometry: service, recoveryRoot: directory)
        document.assertCleanImport()
        let records = document.part.package.manifest.bodies
        XCTAssertEqual(Set(records.map(\.name)), Set(names))
        for (index, name) in names.enumerated() {
            let id = try XCTUnwrap(records.first(where: { $0.name == name })?.id)
            let body = try XCTUnwrap(document.part.bodies.first { $0.id == id })
            XCTAssertEqual(body.scene.properties.minimum.x, Double(index) * 20, accuracy: 1e-6)
            XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6)
        }
        let exported = try Data(contentsOf: destination)
        try await assertGeometryFailure("A null character would silently truncate a STEP body name.") {
            try await STEPDestination.write(to: destination) {
            try await service.writeSTEP([.init(solid: stock, name: "Left\0Right")], to: $0)
            }
        } verify: { error in XCTAssertEqual(error.kind, .invalidInput) }
        XCTAssertEqual(try Data(contentsOf: destination), exported)
    }

    @MainActor func testSTEPNamesPreserveArrowPrefixesAndFallBackToTheDefinition() async throws {
        let directory = try temporaryFolder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let template = try await geometry.importSTEP(fixture)
        let definition = try XCTUnwrap(template.solids.first?.partKey), explicitLinkName = "=>[\(definition)]"
        var input = try String(contentsOf: fixture, encoding: .utf8)
        let substitutions = [("PRODUCT('Shared Plate','Shared Plate'", "PRODUCT('=> Shared Plate','=> Shared Plate'"),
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
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
        try checkNames(in: document)
        let destination = directory.appendingPathComponent("Round Trip.step")
        await document.exportSTEP(to: destination)?.value
        XCTAssertEqual(document.exportedName, destination.path)
        let reopened = try await openSTEPDocument(at: destination, recoveryRoot: directory)
        try checkNames(in: reopened)
    }

    @MainActor func testEmbeddedInstancesInchesAndPartialImport() async throws {
        let grid = try await geometry.importSTEP(fixtures.appendingPathComponent("Performance/plates-100-v1.step"))
        XCTAssertEqual(grid.solids.count, 100); XCTAssertTrue(grid.skipped.isEmpty)
        XCTAssertEqual(Set(grid.solids.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(grid.solids.map(\.instancePath)).count, 100)
        var faceCount = 0
        for (index, item) in grid.solids.enumerated() {
            let row = index / 10, col = index % 10
            XCTAssertEqual(item.name, "Plate-r\(row)-c\(col)")
            let solid = try await geometry.decodeBRep(item.payload), scene = try await geometry.scene(for: solid)
            XCTAssertEqual(scene.properties.volume, 200, accuracy: 1e-6)
            assertXY(scene.properties.minimum, Double(col * 15), Double(row * 15), accuracy: 1e-6)
            for key in scene.mesh.faceReferences.values { _ = try await geometry.frame(of: key, on: solid) }
            faceCount += scene.mesh.faceReferences.count
        }
        XCTAssertEqual(faceCount, 600)
        let inches = try await geometry.importSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step"))
        let plate = try XCTUnwrap(inches.solids.first)
        XCTAssertEqual(plate.sourceUnit, "in"); XCTAssertEqual(plate.scale, 25.4)
        let solid = try await geometry.decodeBRep(plate.payload)
        let properties = try await geometry.properties(of: solid)
        XCTAssertEqual(properties.maximum.x, 25.4, accuracy: 1e-6)
        let doc = try makeDocument(), partial = fixtures.appendingPathComponent("Exchange/solid-and-surface.step")
        let opening = doc.openSTEP(partial, asNewDocument: true)
        XCTAssertFalse(doc.canDuplicate)
        await opening.value
        XCTAssertEqual(doc.validImportCount, 1); XCTAssertEqual(doc.importIssues.count, 1)
        XCTAssertTrue(doc.importIssues.first?.contains("Open Surface") == true)
        XCTAssertFalse(doc.canDuplicate, "Open STEP has not published any committed part.")
        doc.resolveImport(accept: false)
        XCTAssertTrue(doc.part.bodies.isEmpty); XCTAssertFalse(doc.canDuplicate)
        await doc.openSTEP(partial, asNewDocument: true).value
        doc.resolveImport(accept: true)
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.part.bodies.count, 1); XCTAssertEqual(doc.part.package.manifest.features.count, 1)
        XCTAssertTrue(doc.canDuplicate)
        await doc.openSTEP(partial).value
        XCTAssertTrue(doc.canDuplicate, "Import STEP keeps the previously committed part available.")
        doc.resolveImport(accept: false)
        doc.undo()
        XCTAssertTrue(doc.part.bodies.isEmpty)
        XCTAssertTrue(doc.canDuplicate, "Undo after a published import can produce an intentional empty part.")
    }

    @MainActor func testAP214ExternalComponentsAreReportedWithoutLoadingTheirFiles() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Exchange/partial-external.step")
        let missing = "missing-maccad-sibling.step", document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 1)
        XCTAssertEqual(document.importIssues, [missing + " (external reference)"])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.resolveImport(accept: false)
        XCTAssertTrue(document.part.bodies.isEmpty); XCTAssertFalse(document.dirty)
        let readable = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let existingTarget = directory.appendingPathComponent("Has Real External Target.step")
        let sourceText = try String(contentsOf: source, encoding: .utf8)
        let stepName = readable.path.replacingOccurrences(of: "'", with: "''")
        let existingText = sourceText.replacingOccurrences(of: missing, with: stepName)
        XCTAssertNotEqual(existingText, sourceText)
        try Data(existingText.utf8).write(to: existingTarget)
        await document.openSTEP(existingTarget).value
        XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 1)
        XCTAssertEqual(document.importIssues, [readable.path + " (external reference)"])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.resolveImport(accept: true)
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate"])
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 508, accuracy: 1e-6)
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
        document.assertCleanImport()
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate"])
    }

    @MainActor func testZeroSolidSTEPExplainsExternalReferencesAndPreservesTheOpenPart() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Exchange/external-only.step")
        let text = try String(contentsOf: source, encoding: .utf8), missing = "missing-maccad-sibling.step"
        let withoutPlaceholder = text.replacingOccurrences(of: "#906 = SHAPE_DEFINITION_REPRESENTATION(#904,#905);",
                                                           with: "#906 = SHAPE_DEFINITION_REPRESENTATION(#904,$);")
        let longName = String(repeating: "零", count: 150) + ".step"
        let cases = [("External placeholder", text, missing), ("External without placeholder", withoutPlaceholder, missing),
            ("Long external name", text.replacingOccurrences(of: missing, with: longName), "零")
        ]
        XCTAssertNotEqual(withoutPlaceholder, text)
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let original = document.part.package.manifest, stock = try firstBody(in: document.part)
        for (name, contents, expected) in cases {
            let file = directory.appendingPathComponent(name + ".step")
            try Data(contents.utf8).write(to: file)
            await document.openSTEP(file).value
            let error = try XCTUnwrap(document.error, name)
            XCTAssertTrue(error.contains(expected), name); XCTAssertTrue(error.contains("external reference"), name)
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
        XCTAssertEqual(document.part.package.manifest, original); XCTAssertTrue(document.canUndo)
    }

    @MainActor func testSTEPReportsExternalChildrenForEveryReusedAssemblyOccurrence() async throws {
        let directory = try temporaryFolder()
        let nested = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let external = fixtures.appendingPathComponent("Exchange/partial-external.step")
        var assembly = try String(contentsOf: nested, encoding: .utf8)
        let schema = try XCTUnwrap(assembly.range(of: "FILE_SCHEMA("))
        let headerEnd = try XCTUnwrap(assembly.range(of: "ENDSEC;\nDATA;"))
        assembly.replaceSubrange(schema.lowerBound..<headerEnd.lowerBound,
                                 with: "FILE_SCHEMA(('AUTOMOTIVE_DESIGN { 1 0 10303 214 1 1 1 1 }'));\n")
        assembly = assembly.replacingOccurrences(of: "'ap242_managed_model_based_3d_engineering',2013", with: "'automotive_design',2000")
        let declarations = try String(contentsOf: external, encoding: .utf8)
        let first = try XCTUnwrap(declarations.range(of: "#901 = "))
        let last = try XCTUnwrap(declarations.range(of: "ENDSEC;\nEND-ISO-10303-21;"))
        let documentReference = declarations[first.lowerBound..<last.lowerBound]
            .replacingOccurrences(of: "#905 = SHAPE_REPRESENTATION('',(#11),#345);", with: "#905 = SHAPE_REPRESENTATION('',(#11),#45);")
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
        let document = try makeDocument(recoveryRoot: directory)
        let expected = ["Carrier A", "Carrier B", "Carrier C"].map {
            "\($0) / Carrier Mount [missing-maccad-sibling.step] (external reference)"
        }
        for accept in [false, true] {
            await document.openSTEP(source).value
            XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 3)
            XCTAssertEqual(document.importIssues, expected); XCTAssertTrue(document.part.bodies.isEmpty)
            document.resolveImport(accept: accept)
            if !accept { XCTAssertTrue(document.part.bodies.isEmpty) }
        }
        await document.waitUntilIdle()
        XCTAssertEqual(document.part.bodies.count, 3)
        XCTAssertEqual(document.part.package.manifest.features.count, 1)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
    }

    @MainActor func testSTEPUntransferredProductRequiresPartialImportConfirmation() async throws {
        let directory = try temporaryFolder(), fixture = fixtures.appendingPathComponent("Exchange/solid-and-surface.step")
        let original = try String(contentsOf: fixture, encoding: .utf8)
        let unlinked = original.replacingOccurrences(of: "#351 = SHAPE_DEFINITION_REPRESENTATION(#352,#358);",
                                                     with: "#351 = SHAPE_DEFINITION_REPRESENTATION(#352,$);")
        XCTAssertNotEqual(unlinked, original)
        let input = directory.appendingPathComponent("Unlinked Product.step")
        try Data(unlinked.utf8).write(to: input)
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let previous = document.part.package.manifest, previousBody = try firstBody(in: document.part)
        for accept in [false, true] {
            await document.openSTEP(input).value
            XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 1)
            XCTAssertEqual(document.importIssues, ["Open Surface (unresolved geometry)"])
            XCTAssertEqual(document.part.package.manifest, previous)
            document.resolveImport(accept: accept)
            if accept { break }
            XCTAssertEqual(document.part.package.manifest, previous)
            XCTAssertEqual(document.part.bodies.map(\.id), [previousBody.id])
        }
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.features.count, previous.features.count + 1)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate", "Plate"])
        XCTAssertTrue(document.part.bodies.first?.scene.solid === previousBody.scene.solid)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, previous.features)
        XCTAssertEqual(document.part.bodies.map(\.id), [previousBody.id])
    }

    @MainActor func testMissingEmbeddedSTEPOccurrencesRequirePartialImportConfirmation() async throws {
        let directory = try temporaryFolder()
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
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let originalManifest = document.part.package.manifest
        let expected = ["Carrier A", "Carrier B", "Carrier C"].map { "\($0) / Missing Screw (unresolved geometry)" }
        for accept in [false, true] {
            await document.openSTEP(source).value
            XCTAssertNil(document.error); XCTAssertEqual(document.validImportCount, 3)
            XCTAssertEqual(document.importIssues, expected)
            XCTAssertEqual(document.part.package.manifest, originalManifest)
            document.resolveImport(accept: accept)
            if !accept {
                XCTAssertTrue(document.importIssues.isEmpty)
                XCTAssertEqual(document.part.package.manifest, originalManifest)
            }
        }
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.features.count, originalManifest.features.count + 1)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["One inch plate", "Stock Child", "Stock Child", "Stock Child"])
        let restoredSolids = Array(document.part.bodies.dropFirst())
        XCTAssertEqual(restoredSolids.count, 3)
        for solid in restoredSolids { XCTAssertEqual(solid.scene.properties.volume, 160, accuracy: 1e-6) }
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, originalManifest.features)
        XCTAssertEqual(document.part.package.manifest.bodies, originalManifest.bodies)
    }

    @MainActor func testMixedSTEPSourceUnitsFollowEachDefinitionThroughSaveAndReopen() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Mixed Units.maccad")
        let document = try makeDocument(recoveryRoot: directory)
        let expected: [String: (unit: String, scale: Double, width: Double, volume: Double)] = [
            "One inch plate": ("in", 25.4, 25.4, 508),
            "Definition Red": ("mm", 1, 10, 160),
            "Override Blue": ("mm", 1, 10, 160),
            "Override Green": ("mm", 1, 8, 160),
        ]
        func check(_ document: SceneDocument) throws {
            document.assertCleanImport()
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
        await document.saveAndAssert(to: destination)
        let reopened = try await openDocument(at: destination, recoveryRoot: directory, assertNoError: false)
        try check(reopened)
    }

    @MainActor func testSTEPAssemblyTranslationRequiresItsOwnLengthUnit() async throws {
        let directory = try temporaryFolder()
        let fixture = fixtures.appendingPathComponent("Exchange/colored-occurrences.step")
        let text = try String(contentsOf: fixture, encoding: .utf8)
        let millimeter = "#28 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.MILLI.,.METRE.) );"
        let centimeter = "#28 = ( LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.CENTI.,.METRE.) );"
        let mixed = text.replacingOccurrences(of: millimeter, with: centimeter)
        let missing = text.replacingOccurrences(of: "(#28,#29,#30)) REPRESENTATION_CONTEXT", with: "(#29,#30)) REPRESENTATION_CONTEXT")
        XCTAssertNotEqual(mixed, text); XCTAssertNotEqual(missing, text)
        let mixedFile = directory.appendingPathComponent("Centimeter Placements.step")
        let missingFile = directory.appendingPathComponent("Missing Placement Unit.step")
        try Data(mixed.utf8).write(to: mixedFile)
        try Data(missing.utf8).write(to: missingFile)
        let expected = ["Definition Red": SIMD3(-60.0, 40, 30), "Override Blue": SIMD3(200.0, -70, 0),
                        "Override Green": SIMD3(512.0, 150, -20)]
        func check(_ document: SceneDocument, bounds: [String: SIMD3<Double>]) throws {
            document.assertCleanImport()
            XCTAssertEqual(document.part.bodies.count, bounds.count)
            let records = document.part.package.manifest.bodies
            for (name, minimum) in bounds {
                let id = try XCTUnwrap(records.first { $0.name == name }?.id, name)
                let body = try XCTUnwrap(document.part.bodies.first { $0.id == id }, name)
                assertVector(body.scene.properties.minimum, minimum, accuracy: 1e-6, name)
                XCTAssertEqual(body.scene.properties.volume, 160, accuracy: 1e-6, name)
            }
            let feature = try XCTUnwrap(document.part.package.manifest.features.first)
            guard case .importSTEP(_, let parts) = feature.parameters else { return XCTFail("Expected a STEP import.") }
            XCTAssertTrue(parts.allSatisfy { $0.sourceUnit == "mm" && $0.millimetersPerSourceUnit == 1 })
        }
        let document = try await openSTEPDocument(at: mixedFile, recoveryRoot: directory)
        try check(document, bounds: expected)
        let initial = document.part.package.manifest
        await document.openSTEP(missingFile).value
        XCTAssertTrue(document.error?.contains("source length unit for assembly placement Definition Red") == true)
        XCTAssertEqual(document.part.package.manifest, initial); XCTAssertTrue(document.importIssues.isEmpty)
        XCTAssertTrue(document.canUndo)
        let rotated = missing.replacingOccurrences(of: "(-6.,4.,3.)", with: "(0.,0.,0.)")
            .replacingOccurrences(of: "(20.,-7.,0.)", with: "(0.,0.,0.)")
            .replacingOccurrences(of: "(52.,15.,-2.)", with: "(0.,0.,0.)")
        let rotatedFile = directory.appendingPathComponent("Rotation Without Translation.step")
        try Data(rotated.utf8).write(to: rotatedFile)
        let rotationOnly = try await openSTEPDocument(at: rotatedFile, recoveryRoot: directory)
        try check(rotationOnly, bounds: ["Definition Red": .zero, "Override Blue": .zero, "Override Green": SIMD3(-8, 0, 0)])
    }

}

final class PhaseThreePartDTests: XCTestCase {
    func testScaledSTEPMappedSolidRetainsEvaluatedBoundsAtTheModelingLimit() async throws {
        let directory = try temporaryFolder()
        let source = try String(contentsOf: fixtures.appendingPathComponent("Exchange/colored-occurrences.step"), encoding: .utf8)
        let sourceProduct = try XCTUnwrap(source.range(of: "#33 = SHAPE_DEFINITION_REPRESENTATION"))
        let plate = try XCTUnwrap(source.range(of: "#40 = ADVANCED_BREP_SHAPE_REPRESENTATION"))
        let originalOccurrences = try XCTUnwrap(source.range(of: "#376 = CONTEXT_DEPENDENT_SHAPE_REPRESENTATION"))
        // Reuse the same 10 × 8 × 2 mm plate through two geometric mappings.
        let root = source[..<sourceProduct.lowerBound].replacingOccurrences(of: "(#11,#15,#19,#23),#27", with: "(#11,#501,#502),#27")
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
        let imported = try await geometry.importSTEP(legalFile)
        XCTAssertTrue(imported.skipped.isEmpty); XCTAssertEqual(imported.solids.count, 2)
        XCTAssertEqual(Set(imported.solids.map(\.name)), ["Half Scale", "Full Scale"])
        XCTAssertTrue(imported.solids.allSatisfy { $0.sourceUnit == "mm" && $0.scale == 1 })
        var evaluated: [(solid: Solid, properties: SolidProperties)] = []
        for body in imported.solids {
            let solid = try await geometry.decodeBRep(body.payload, requiringSingleSolid: true)
            evaluated.append((solid, try await geometry.properties(of: solid)))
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
        try await geometry.writeSTEP([.init(solid: scaled.solid, name: "Half Scale")], to: exported)
        let readBack = try await geometry.importSTEP(exported)
        XCTAssertTrue(readBack.skipped.isEmpty); XCTAssertEqual(readBack.solids.count, 1)
        let body = try XCTUnwrap(readBack.solids.first)
        let restored = try await geometry.decodeBRep(body.payload, requiringSingleSolid: true)
        let properties = try await geometry.properties(of: restored)
        XCTAssertEqual(properties.minimum, scaled.properties.minimum)
        XCTAssertEqual(properties.maximum, scaled.properties.maximum)
        XCTAssertEqual(properties.volume, scaled.properties.volume, accuracy: 1e-8)
        let outsideFile = directory.appendingPathComponent("Scaled Outside Plate.step")
        let outside = legal.replacingOccurrences(of: "(199990.,4.,3.)", with: "(199992.,4.,3.)")
        try Data(outside.utf8).write(to: outsideFile)
        let partial = try await geometry.importSTEP(outsideFile)
        XCTAssertEqual(partial.solids.map(\.name), ["Full Scale"])
        XCTAssertEqual(partial.skipped, ["Half Scale (invalid solid)"])
        let unnamedFile = directory.appendingPathComponent("Unnamed Outside Plate.step")
        let unnamed = outside.replacingOccurrences(of: "'Half Scale'", with: "''")
        try Data(unnamed.utf8).write(to: unnamedFile)
        let unnamedPartial = try await geometry.importSTEP(unnamedFile)
        XCTAssertEqual(unnamedPartial.solids.map(\.name), ["Full Scale"])
        XCTAssertEqual(unnamedPartial.skipped, ["STEP item 1 (invalid solid)"])
        let coincidentFile = directory.appendingPathComponent("Coincident Mapped Plates.step")
        let coincident = legal.replacingOccurrences(of: "'Full Scale',#503,#505", with: #"'\X2\00C9\X0\chelle',#503,#504"#)
        try Data(coincident.utf8).write(to: coincidentFile)
        let colocated = try await geometry.importSTEP(coincidentFile)
        XCTAssertTrue(colocated.skipped.isEmpty)
        XCTAssertEqual(Set(colocated.solids.map(\.name)), ["Half Scale", "Échelle"])
        XCTAssertEqual(Set(colocated.solids.map(\.instancePath)).count, 2)
    }

    @MainActor func testRecognizedSTEPUnitsPreserveMillimeterGeometryAndSourceMetadata() async throws {
        let directory = try temporaryFolder(), fixture = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let original = try String(contentsOf: fixture, encoding: .utf8)
        let inchUnit = "CONVERSION_BASED_UNIT('INCH',#348) LENGTH_UNIT() NAMED_UNIT(\n  #347)"
        let cases: [(unit: String, scale: Double, source: String)] = [
            ("dm", 100, original.replacingOccurrences(of: inchUnit, with: "LENGTH_UNIT() NAMED_UNIT(*) SI_UNIT(.DECI.,.METRE.)")),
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
                XCTAssertNil(document.error, item.unit); XCTAssertTrue(document.importIssues.isEmpty, item.unit)
                XCTAssertEqual(document.unit, .mm); XCTAssertEqual(document.part.bodies.count, 1, item.unit)
                let body = try XCTUnwrap(document.part.bodies.first, item.unit), properties = body.scene.properties
                XCTAssertEqual(properties.maximum.x - properties.minimum.x, item.scale, accuracy: 1e-7, item.unit)
                XCTAssertEqual(properties.volume, expectedVolume, accuracy: max(1e-12, expectedVolume * 1e-8), item.unit)
                let feature = try XCTUnwrap(document.part.package.manifest.features.first, item.unit)
                guard case .importSTEP(_, let imports) = feature.parameters else { return XCTFail("Expected a STEP import.") }
                let imported = try XCTUnwrap(imports.first, item.unit)
                XCTAssertEqual(imported.sourceUnit, item.unit)
                XCTAssertEqual(imported.millimetersPerSourceUnit, item.scale)
            }
            let document = try await openSTEPDocument(at: input, recoveryRoot: directory)
            try check(document)
            await document.saveAndAssert(to: native)
            let reopened = try await openDocument(at: native, recoveryRoot: directory, assertNoError: false)
            try check(reopened)
        }
    }

    @MainActor func testUnresolvedSTEPSourceUnitsPreserveTheLoadedModel() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let valid = try String(contentsOf: source, encoding: .utf8), unitContext = "((#346,#350,#351))"
        let cases = ["Conflicting": valid.replacingOccurrences(of: unitContext, with: "((#346,#349,#350,#351))"),
            "Missing": valid.replacingOccurrences(of: unitContext, with: "((#350,#351))"),
            "Inconsistent": valid.replacingOccurrences(of: "25.4,#349", with: "30.,#349"),
            "Inconsistent Yard": valid.replacingOccurrences(of: "'INCH'", with: "'YARD'"),
        ]
        let document = try await openSTEPDocument(at: source, recoveryRoot: directory)
        XCTAssertNil(document.error)
        let initial = document.part.package.manifest, originalBody = try firstBody(in: document.part)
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

    @MainActor func testFixed25FeaturePlate() async throws {
        let path = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        if ProcessInfo.processInfo.environment["MACCAD_WRITE_FIXTURE"] == "1" {
            let package = try await generatePlateFixture()
            _ = try await NativePackage.save(package, to: path, expecting: .absent)
        }
        let package = try await NativePackage.open(path)
        let replay = try await PartEvaluator(geometry: geometry).evaluate(package)
        XCTAssertEqual(replay.package.manifest.features.count, 25)
        XCTAssertEqual(replay.states.values.filter { $0 == .valid }.count, 25)
        let plate = try firstBody(in: replay)
        assertVector(plate.scene.properties.maximum, SIMD3(100, 80, 10), accuracy: 1e-6)
        let volume = 80_000 - 110 * Double.pi * 4 - 100 * (1 - Double.pi / 4)
        XCTAssertEqual(plate.scene.properties.volume, volume, accuracy: 0.01)
    }

    @MainActor private func generatePlateFixture() async throws -> PartPackage {
        let part = makeHistory()
        var sequence = 0
        func id() throws -> CADID {
            sequence += 1
            let token = String(format: "4a1248ae-4d49-48ee-af98-%012d", sequence)
            return try JSONDecoder().decode(CADID.self, from: Data("\"\(token)\"".utf8))
        }
        func sketch(_ entities: [SketchEntity], name: String) async throws -> CADID {
            let feature = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: entities))),
                                  inputs: [.datum(.xy)], name: name, id: try id(), to: part)
            return feature.id
        }
        let points: [Point2] = [.zero, Point2(100, 0), Point2(100, 80), Point2(0, 80)]
        let outline = try (0..<4).map { index in SketchEntity(.line(points[index], points[(index + 1) % 4]), id: try id()) }
        let profile = try await sketch(outline, name: "Plate Sketch")
        try await add(.extrude(.init(distance: 10)), inputs: [.profile(profile)], id: try id(), to: part)
        let centers = [(15, 15), (35, 15), (55, 15), (75, 15), (15, 35), (35, 35), (55, 35), (75, 35), (15, 55), (35, 55), (55, 55)]
        for (index, center) in centers.enumerated() {
            let circle = SketchEntity(.circle(center: Point2(Double(center.0), Double(center.1)), radius: 2), id: try id())
            let profile = try await sketch([circle], name: "Hole \(index + 1) Sketch")
            let body = try XCTUnwrap(part.current.bodies.first?.version)
            try await add(.extrude(.init(distance: 10, mode: .cut)), inputs: [.profile(profile), .target(body)],
                              name: "Hole \(index + 1)", id: try id(), to: part)
        }
        let body = try firstBody(in: part), mesh = body.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.allSatisfy { abs($0.y) < 1e-5 && abs($0.z - 10) < 1e-5 }
                && abs((points.first?.x ?? 0) - (points.last?.x ?? 0)) > 99
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        try await append(Feature(.fillet(1), inputs: [.target(body.version), .edge(body.version, key)], id: try id()), to: part)
        var package = part.current.package
        let documentId = try id(), bodyId = try id(), originalBody = body.id.description
        let encoded = try JSONEncoder().encode(package.manifest)
        let remapped = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: originalBody, with: bodyId.description)
        package.manifest = try JSONDecoder().decode(PartManifest.self, from: Data(remapped.utf8))
        package.manifest.reidentify(documentId)
        return package
    }

    @MainActor func testCloseMenuRequiresAnActiveDocument() {
        let application = Application()
        let close = NSMenuItem(title: "Close", action: #selector(Application.closeDocument), keyEquivalent: "w")
        close.target = application
        XCTAssertFalse(application.validateMenuItem(close))
        application.closeDocument()
    }

    @MainActor func testFirstSaveAndCopyPermissionFailuresPreserveTheWorkingDocument() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let directory = try temporaryFolder(), locked = directory.appendingPathComponent("Read Only")
        let manager = FileManager.default
        try manager.createDirectory(at: locked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o500])
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory)
        defer { document.cancelOperations() }
        document.setUnits(.cm)
        await document.waitUntilIdle()
        document.selectBody(stock.id)
        document.beginCommand(.transform)
        await document.previewCommand { $0.translation = ["1 cm", "0", "0"] }
        let committed = document.part.package.manifest, previewSolid = try document.firstPreviewBody().scene.solid
        let rejectedURL = locked.appendingPathComponent("Rejected.maccad")
        let failedFirst = await document.savePart(to: rejectedURL).value
        XCTAssertFalse(failedFirst)
        XCTAssertEqual(document.saveLocationFailure, "MacCad can’t write to this folder."); XCTAssertNil(document.url)
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(try document.firstPreviewBody().scene.solid === previewSolid)
        XCTAssertEqual(document.part.package.manifest, committed)

        let first = directory.appendingPathComponent("First.maccad")
        await document.saveAndAssert(to: first)
        let savedFirst = try await NativePackage.load(first)
        XCTAssertEqual(savedFirst.package.manifest, committed); XCTAssertTrue(document.canApplyPreview)
        document.cancelEditing()
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.selectBody(stock.id)
        document.beginCommand(.transform)
        await document.previewCommand { $0.translation = ["1 cm", "0", "0"] }
        let revised = document.part.package.manifest
        let failedCopy = await document.savePart(to: rejectedURL, asCopy: true).value
        XCTAssertFalse(failedCopy); XCTAssertEqual(document.saveLocationFailure, "MacCad can’t write to this folder.")
        XCTAssertEqual(document.url, first); XCTAssertEqual(document.part.package.manifest, revised)
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canApplyPreview)
        XCTAssertFalse(manager.fileExists(atPath: rejectedURL.path))
        let unchangedFirst = try await NativePackage.load(first)
        XCTAssertEqual(unchangedFirst.generation, savedFirst.generation)

        let sameLocation = await document.savePart(to: first, asCopy: true).value
        XCTAssertFalse(sameLocation); XCTAssertNil(document.saveLocationFailure)
        XCTAssertTrue(document.error?.contains("different location") == true)
        let copy = directory.appendingPathComponent("Retry.maccad")
        await document.saveAndAssert(to: copy, asCopy: true)
        await document.waitUntilIdle()
        XCTAssertNotEqual(document.part.package.manifest.documentId, committed.documentId)
        XCTAssertEqual(document.url, copy); XCTAssertTrue(document.canApplyPreview)
        let savedCopy = try await NativePackage.open(copy)
        XCTAssertEqual(savedCopy.manifest, document.part.package.manifest)
        XCTAssertEqual(savedCopy.manifest.features, committed.features)
        document.cancelEditing()
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.unit, .cm)
    }

    @MainActor func testSaveWithActivePreviewAndFailedReload() async throws {
        let directory = try temporaryFolder(), doc = try makeDocument(recoveryRoot: directory)
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let destination = directory.appendingPathComponent("Preview.maccad")
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination).value
        doc.setUnits(.inch)
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.dirty)
        let committed = doc.part.package.manifest
        doc.selectBody(try XCTUnwrap(doc.part.bodies.first?.id))
        doc.beginCommand(.transform)
        await doc.previewCommand { $0.translation = ["1", "0", "0"] }
        XCTAssertNotNil(doc.preview)
        XCTAssertEqual(try XCTUnwrap(doc.preview?.result.bodies.first).scene.properties.minimum.x, 25.4, accuracy: 1e-6)
        XCTAssertTrue(doc.canDuplicate); XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: true))
        let saving = doc.savePart(to: destination)
        XCTAssertTrue(doc.saving); XCTAssertTrue(doc.canDuplicate)
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        let saved = await saving.value
        XCTAssertTrue(saved); XCTAssertNotNil(doc.preview)
        XCTAssertFalse(doc.dirty); XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        let other = try await openDocument(at: destination, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(other.part.package.manifest, committed)
        XCTAssertEqual(try firstBody(in: other.part).scene.properties.minimum.x, 0, accuracy: 1e-6)
        doc.cancelEditing()
        doc.setUnits(.m)
        await doc.waitUntilIdle()
        let dirty = doc.part.package.manifest
        try Data("invalid".utf8).write(to: destination.appendingPathComponent("manifest.json"))
        await doc.openPart(destination, replacing: true).value
        XCTAssertNotNil(doc.error); XCTAssertEqual(doc.part.package.manifest, dirty)
        XCTAssertTrue(doc.dirty); XCTAssertTrue(doc.canUndo)
        XCTAssertTrue(doc.canDuplicate)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination, replacing: true).value
        XCTAssertNil(doc.error); XCTAssertFalse(doc.dirty)
        XCTAssertFalse(doc.canUndo); XCTAssertGreaterThan(doc.part.package.manifest.revision, dirty.revision)
        XCTAssertEqual(doc.unit, .mm); XCTAssertTrue(doc.beginCloseFinalization())
        XCTAssertFalse(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
        doc.abortCloseFinalization()
        XCTAssertTrue(DocumentWindow.canRequestClose(doc, hasAttachedSheet: false))
    }

    @MainActor func testDuplicateWaitsForNativeContentsAndCopiesIndependentHistory() async throws {
        let directory = try temporaryFolder(), original = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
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
            if shouldHold { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let source = try makeDocument(geometry: service, recoveryRoot: directory)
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
        XCTAssertTrue(source.isWorking); XCTAssertTrue(source.part.bodies.isEmpty)
        XCTAssertFalse(source.canDuplicate)
        release.signal()
        await open.value
        XCTAssertNil(source.error); XCTAssertTrue(source.canDuplicate)
        XCTAssertEqual(source.part.bodies.count, 1)
        source.setUnits(.cm)
        await source.waitUntilIdle()
        XCTAssertTrue(source.canUndo)
        let copy = try makeDocument(geometry: service, recoveryRoot: directory)
        let preparing = copy.openCopy(source.part.package)
        XCTAssertFalse(copy.canDuplicate)
        await preparing.value
        XCTAssertTrue(copy.canDuplicate); XCTAssertEqual(copy.part.bodies.count, 1)
        XCTAssertNotEqual(copy.part.package.manifest.documentId, source.part.package.manifest.documentId)
        XCTAssertNil(copy.url); XCTAssertFalse(copy.canUndo)
        XCTAssertFalse(copy.canRedo)
        source.undo()
        XCTAssertEqual(source.unit, .mm); XCTAssertEqual(copy.unit, .cm)
    }

    @MainActor func testWorkingInAWindowAfterItsFirstOpenFailsRestoresDocumentActions() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        await document.openPart(directory.appendingPathComponent("Missing.maccad")).value
        XCTAssertNotNil(document.error)
        XCTAssertFalse(document.canManageComponents); XCTAssertFalse(document.canRequestSaveOrExport)
        document.setUnits(.cm)
        await document.waitUntilIdle()
        XCTAssertNil(document.error); XCTAssertEqual(document.unit, .cm)
        XCTAssertTrue(document.canManageComponents); XCTAssertTrue(document.canRequestSaveOrExport)
        XCTAssertTrue(document.canInsertReusablePart); XCTAssertTrue(document.canDuplicate)

        let declined = try makeDocument(recoveryRoot: directory)
        await declined.openSTEP(fixtures.appendingPathComponent("Exchange/solid-and-surface.step"), asNewDocument: true).value
        declined.resolveImport(accept: false)
        XCTAssertFalse(declined.canManageComponents)
        await declined.saveAndAssert(to: directory.appendingPathComponent("Blank.maccad"))
        XCTAssertTrue(declined.canManageComponents); XCTAssertTrue(declined.canRequestSaveOrExport)
    }

    @MainActor func testSaveACopyLetsARunningImportFinish() async throws {
        let directory = try temporaryFolder(), copy = directory.appendingPathComponent("Copy.maccad")
        let entered = expectation(description: "The import rebuild reaches OCCT"), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let index = calls.withLock { count -> Int in
                defer { count += 1 }
                return count
            }
            // The STEP reader runs first. The candidate is then rebuilt from the current identity.
            if index == 1 { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        let importing = document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step"))
        await fulfillment(of: [entered], timeout: 4)
        let saving = document.savePart(to: copy, asCopy: true)
        try await waitUntil(iterations: 400) { FileManager.default.fileExists(atPath: copy.path) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(document.saving); XCTAssertTrue(document.isWorking)
        release.signal()
        await importing.value
        let saved = await saving.value
        XCTAssertTrue(saved, document.error ?? ""); XCTAssertNil(document.error)
        XCTAssertEqual(document.part.bodies.count, 1); XCTAssertEqual(document.url, copy)
        XCTAssertTrue(document.dirty, "The copy was captured before the import landed.")
        let onDisk = try await NativePackage.open(copy)
        XCTAssertTrue(onDisk.manifest.features.isEmpty)
        XCTAssertEqual(document.part.package.manifest.documentId, onDisk.manifest.documentId)
    }

    @MainActor func testReviewExportNameKeepsADottedFileStem() async throws {
        let document = try makeDocument(), controller = makeDocumentWindow(document)
        defer { controller.close(); document.cancelOperations() }
        XCTAssertEqual(controller.suggestedFileStem, "Untitled")
        try await document.saveAndAssert(to: temporaryFolder().appendingPathComponent("Bracket v1.2.maccad"))
        XCTAssertEqual(controller.suggestedFileStem, "Bracket v1.2")
    }

    @MainActor func testSaveConflictAndReloadRefusalAfterExternalImportedPayloadChange() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        let destination = directory.appendingPathComponent("Imported.maccad")
        let copy = directory.appendingPathComponent("Recovered Import.maccad")
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        await document.saveAndAssert(to: destination)
        let generation = try XCTUnwrap(document.fileGeneration)
        let manifestURL = destination.appendingPathComponent("manifest.json")
        let savedManifest = try Data(contentsOf: manifestURL), savedUnit = document.unit
        let payload = try XCTUnwrap(document.part.package.manifest.payloads.first)
        let original = try XCTUnwrap(document.part.package.geometry[payload.path])
        document.setUnits(.cm)
        await document.waitUntilIdle()
        XCTAssertTrue(document.dirty)
        let editedModel = document.part.package.manifest, editedBody = try firstBody(in: document.part)
        let recovery = directory.appendingPathComponent("Other Recovery", isDirectory: true)
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: recovery)
        try await session?.snapshot(document.part.package, source: destination, generation: generation, epoch: 1)
        session = nil
        let intactOffers = await RecoveryStore.offers(in: recovery)
        XCTAssertEqual(intactOffers.count, 1); XCTAssertEqual(intactOffers.first?.divergent, false)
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
        XCTAssertFalse(savedOverChange); XCTAssertTrue(document.saveConflict)
        XCTAssertNil(document.saveLocationFailure); XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo); XCTAssertEqual(document.part.package.manifest, editedModel)
        XCTAssertEqual(try Data(contentsOf: manifestURL), savedManifest)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted)
        await document.openPart(destination, replacing: true).value
        XCTAssertTrue(document.error?.contains("digest") == true); XCTAssertEqual(document.url, destination)
        XCTAssertEqual(document.part.package.manifest, editedModel)
        XCTAssertEqual(document.part.package.geometry[payload.path], original)
        XCTAssertEqual(document.part.bodies.first?.version, editedBody.version)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted); XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.unit, savedUnit)
        XCTAssertEqual(document.part.bodies.first?.version, editedBody.version)
        document.redo()
        XCTAssertEqual(document.unit, .cm)
        await document.saveAndAssert(to: copy, asCopy: true)
        XCTAssertFalse(document.dirty); XCTAssertEqual(document.url, copy)
        let reopened = try await openDocument(at: copy, recoveryRoot: directory)
        XCTAssertEqual(reopened.unit, .cm)
        XCTAssertNotEqual(reopened.part.package.manifest.documentId, editedModel.documentId)
        XCTAssertEqual(reopened.part.bodies.first?.version, editedBody.version)
        XCTAssertEqual(reopened.part.package.geometry[payload.path], original)
        XCTAssertEqual(try Data(contentsOf: manifestURL), savedManifest)
        XCTAssertEqual(try Data(contentsOf: payloadURL), corrupted)
    }

    @MainActor func testSaveRejectsExternalPayloadEditAfterDestinationValidation() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        let package = document.part.package, payload = try XCTUnwrap(package.manifest.payloads.first)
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

    @MainActor func testSavePreservesUnfamiliarFilesAddedAfterDestinationValidation() async throws {
        let directory = try temporaryFolder(), original = PartPackage(manifest: PartManifest(occt: geometry.version))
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
        let directory = try temporaryFolder(), stock = try await geometry.box(width: 8, depth: 6, height: 4)
        let bytes = try await geometry.encodeBRep(stock)
        let body = CADID(), imported = ImportedPart(bodyId: body, partKey: "stock", payload: CADID())
        let output = FeatureOutput(body, .create, Provenance.imported(partKey: "stock", instancePath: [], slot: 0))
        var manifest = PartManifest(occt: geometry.version)
        manifest.features = [Feature(.importSTEP("Stock.step", [imported]), inputs: [], outputs: [output])]
        manifest.bodies = [BodyRecord(id: body, name: "Stock")]
        manifest.payloads = [PayloadRecord(path: imported.payloadPath, bytes: bytes)]
        let original = PartPackage(manifest: manifest, geometry: [imported.payloadPath: bytes])
        manifest.revision = 1
        let captured = PartPackage(manifest: manifest, geometry: original.geometry)
        let scenarios: [(name: String, path: String, timing: NativePackage.WriteStage)] = [("Manifest", "manifest.json", .staged),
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
                    } else { modified[modified.startIndex] ^= 0xff }
                    XCTAssertNotEqual(modified, stagedBytes); XCTAssertEqual(modified.count, stagedBytes.count)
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
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)), ["Manifest.maccad", "Geometry.maccad"])
    }

    @MainActor func testReloadRejectsUndecodableRequiredGeometryEvenWhenImportIsSuppressed() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Imported.maccad")
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        await document.saveAndAssert(to: destination)
        let original = try await NativePackage.open(destination)
        let payload = try XCTUnwrap(original.manifest.payloads.first), invalidBytes = Data("Invalid B-rep\n".utf8)
        var invalid = original
        invalid.manifest.payloads = [PayloadRecord(path: payload.path, bytes: invalidBytes)]
        invalid.geometry[payload.path] = invalidBytes
        document.setUnits(.cm)
        await document.waitUntilIdle()
        let editedModel = document.part.package.manifest, originalBody = try XCTUnwrap(document.part.bodies.first?.version)
        XCTAssertTrue(document.dirty)
        for enabled in [true, false] {
            invalid.manifest.features[0].enabled = enabled
            try await NativePackage.save(invalid, to: destination)
            let packageOnDisk = try await NativePackage.open(destination)
            XCTAssertEqual(packageOnDisk.geometry[payload.path], invalidBytes)
            await document.openPart(destination, replacing: true).value
            XCTAssertTrue(document.error?.contains(payload.path) == true); XCTAssertEqual(document.url, destination)
            XCTAssertEqual(document.part.package.manifest, editedModel)
            XCTAssertEqual(document.part.bodies.first?.version, originalBody); XCTAssertTrue(document.dirty)
            XCTAssertTrue(document.canUndo)
        }
        document.undo()
        XCTAssertEqual(document.unit, original.manifest.displayLengthUnit)
        XCTAssertEqual(document.part.bodies.first?.version, originalBody)
        document.redo()
        XCTAssertEqual(document.unit, .cm)
    }

    @MainActor func testNativeOpenAndReloadRejectMultibodyImportedPayloads() async throws {
        let directory = try temporaryFolder(), source = directory.appendingPathComponent("Two Solids.step")
        let left = try await geometry.box(width: 4, depth: 5, height: 6)
        let right = try await geometry.transform(left, by: .init(translation: SIMD3(20, 0, 0)))
        try await geometry.writeSTEP([.init(solid: left, name: "Left"), .init(solid: right, name: "Right")], to: source)
        let aggregate = try await geometry.readSTEP(source), aggregateBytes = try await geometry.encodeBRep(aggregate)
        let genericReplay = try await geometry.decodeBRep(aggregateBytes)
        let aggregateScene = try await geometry.scene(for: genericReplay)
        XCTAssertEqual(aggregateScene.properties.solidCount, 2)
        XCTAssertEqual(aggregateScene.properties.volume, 240, accuracy: 1e-6)
        let destination = directory.appendingPathComponent("Imported.maccad", isDirectory: true)
        let document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step")).value
        await document.saveAndAssert(to: destination)
        let original = try await NativePackage.open(destination)
        let payload = try XCTUnwrap(original.manifest.payloads.first), originalBody = try firstBody(in: document.part)
        XCTAssertEqual(originalBody.scene.properties.solidCount, 1)
        var invalid = original
        invalid.manifest.payloads = [PayloadRecord(path: payload.path, bytes: aggregateBytes)]
        invalid.geometry[payload.path] = aggregateBytes
        document.setUnits(.cm)
        await document.waitUntilIdle()
        document.setUnits(.m)
        await document.waitUntilIdle()
        document.undo()
        let edited = document.part.package.manifest
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.canRedo)
        for enabled in [true, false] {
            invalid.manifest.features[0].enabled = enabled
            try await NativePackage.save(invalid, to: destination)
            let onDisk = try await NativePackage.open(destination)
            XCTAssertEqual(onDisk.geometry[payload.path], aggregateBytes)
            let newWindow = try makeDocument(recoveryRoot: directory), empty = newWindow.part.package.manifest
            await newWindow.openPart(destination).value
            XCTAssertTrue(newWindow.error?.contains("exactly one solid") == true)
            XCTAssertEqual(newWindow.part.package.manifest, empty); XCTAssertNil(newWindow.url)
            await document.openPart(destination, replacing: true).value
            XCTAssertTrue(document.error?.contains("exactly one solid") == true)
            XCTAssertEqual(document.url, destination); XCTAssertEqual(document.part.package.manifest, edited)
            XCTAssertTrue(document.part.bodies.first?.scene.solid === originalBody.scene.solid)
            XCTAssertEqual(document.part.package.geometry[payload.path], original.geometry[payload.path])
            XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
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
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent("Exchange/legacy-wrapped-solid.brep"))
        let legacy = try await geometry.decodeBRep(bytes)
        let imported = try await geometry.decodeBRep(bytes, requiringSingleSolid: true)
        let legacyScene = try await geometry.scene(for: legacy), scene = try await geometry.scene(for: imported)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        func keys(_ type: String, count: Int) -> Set<String> {
            Set((0..<count).map { ordinal in
                let source = "[\"import\",\"\(digest)\",\"\(type)\",\(ordinal)]"
                let hash = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
                return "shape/\(hash)"
            })
        }
        assertSolid(scene.properties, volume: 120, volumeAccuracy: 1e-6)
        let minimum = SIMD3(20.0, 43, 7), maximum = SIMD3(25.0, 47, 13)
        assertBounds(scene.properties, min: minimum, max: maximum, accuracy: 1e-6)
        XCTAssertEqual(scene.mesh.faceReferences, legacyScene.mesh.faceReferences)
        XCTAssertEqual(scene.mesh.edgeReferences, legacyScene.mesh.edgeReferences)
        XCTAssertEqual(scene.mesh.vertexReferences, legacyScene.mesh.vertexReferences)
        XCTAssertEqual(Set(scene.mesh.faceReferences.values), keys("face", count: 6))
        XCTAssertEqual(Set(scene.mesh.edgeReferences.values), keys("edge", count: 12))
        XCTAssertEqual(Set(scene.mesh.vertexReferences.values), keys("vertex", count: 8))
    }

    @MainActor func testHistoricalEditorFramesOffscreenInputsAndReplayedResult() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let edge = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 8) < 1e-8 }
        }
        let finish = try await add(.chamfer(1), inputs: [.target(stock.version), .edge(stock.version, edge)], to: history)
        let finished = try firstBody(in: history)
        let move = RigidTransform(rotation: .zero, translation: SIMD3(1000, 0, 0))
        let (placed, placement) = try await addBody(.transform(move), inputs: [.target(finished.version)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        let input = stock.scene.properties, result = placed.scene.properties

        document.camera.fit(minimum: input.minimum, maximum: input.maximum)
        document.camera.zoom(-0.4, anchoredAt: CGPoint(x: 200, y: 150), in: CGSize(width: 400, height: 300))
        let closeUp = document.camera
        document.selectFeature(finish.id)
        document.editSelected()
        XCTAssertEqual(document.camera, closeUp, "Editing a visible input should preserve its close-up.")
        document.cancelEditing()

        document.fit()
        document.setProjection(.perspective, animated: false)
        let saved = document.camera
        XCTAssertFalse(saved.mayShow(minimum: input.minimum, maximum: input.maximum, aspect: 1))
        document.editSelected()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        XCTAssertEqual(document.camera.projection, .perspective); XCTAssertEqual(document.camera.angles, saved.angles)
        XCTAssertTrue(document.camera.mayShow(minimum: input.minimum, maximum: input.maximum, aspect: 1))
        await document.previewAndAssert()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [placed.version])
        XCTAssertEqual(document.camera, saved)
        document.showCommandInputs()
        XCTAssertTrue(document.camera.mayShow(minimum: input.minimum, maximum: input.maximum, aspect: 1))
        document.cancelEditing()
        XCTAssertEqual(document.camera, saved); XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)

        document.editSelected()
        document.changeCommand { $0.amount = "2 mm" }
        await document.previewAndAssert()
        XCTAssertTrue(document.camera.mayShow(minimum: result.minimum, maximum: result.maximum, aspect: 1))
        await document.applyAndWait()
        XCTAssertEqual(document.part.active[stock.id], placed.version)
        XCTAssertEqual(document.part.states[placement.id], .valid)
        XCTAssertLessThan(try document.firstBody().scene.properties.volume, result.volume)
        XCTAssertTrue(document.canUndo)
    }

    @MainActor func testFitSelectionFollowsCommandEdgesAndRetargetedPreview() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        for (first, last) in [(Point2.zero, Point2(60, 40)), (Point2(100, 20), Point2(120, 30))] {
            let sketch = try await add(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(first, last))), inputs: [.datum(.xy)], to: history)
            try await append(Feature.extrude(sketch.id, distance: 10), to: history)
        }
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let bodies = document.visibleGeometry, stock = try XCTUnwrap(bodies.first), second = try XCTUnwrap(bodies.last)
        let committed = document.part.package.manifest, mesh = stock.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.contains(SIMD3(0, 0, 10)) && points.contains(SIMD3(60, 0, 10))
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        document.beginCommand(.chamfer)
        document.selectCommandEdge(key, toggling: false)
        XCTAssertTrue(document.picks.isEmpty); XCTAssertEqual(document.viewportSubshapePicks.map(\.key), [key])
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(30, 0, 10), accuracy: 1e-9)
        document.cancelEditing()
        document.selectBody(stock.id)
        let beforeMove = document.camera
        document.beginCommand(.transform)
        document.setCommandBody(second.version, for: .target)
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(110, 25, 5), accuracy: 1e-9)
        await document.previewCommand { $0.translation[0] = "1000" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the move to preview.")
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(1110, 25, 5), accuracy: 1e-9)
        let viewport = try DrawableViewport(document: document)
        let section = ViewportSection(axis: .x, offset: 500, keepPositive: false)
        viewport.update(increasedContrast: false, light: false, section: section)
        XCTAssertFalse(document.canFitSelection, "The selected result lies on the clipped side.")
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(1110, 25, 5), accuracy: 1e-9)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: section)
        XCTAssertTrue(document.canFitSelection, "The shaded pane still shows the result.")
        document.showCommandInputs()
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(110, 25, 5), accuracy: 1e-9)
        XCTAssertEqual(document.command?.target, second.version)
        XCTAssertEqual(document.command?.translation[0], "1000")
        document.cancelEditing()
        XCTAssertEqual(document.camera, beforeMove, "Cancel should return to the committed view before the Move preview.")
        XCTAssertEqual(document.selectedBody, stock.id); XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testPreviewOfConsumedToolReportsAndFramesItsAffectedBody() async throws {
        let history = makeHistory()
        func addBody(_ a: Point2, _ b: Point2, height: Double) async throws -> EvaluatedBody {
            let profile = try Feature.rectSketch(a, b), sweep = Feature.extrude(profile.id, distance: height)
            try await append([profile, sweep], to: history)
            return try bodyFor(sweep.id, in: history)
        }
        let stock = try await addBody(.zero, Point2(60, 40), height: 10)
        let tool = try await addBody(Point2(15, 10), Point2(45, 30), height: 7)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(tool.version)], to: history)
        let moved = BodyVersion(tool.id, move.id)
        let pocket = try await add(.boolean(.cut), inputs: [.target(stock.version), .tool(moved)], to: history)
        let unrelated = try await addBody(Point2(1000, 0), Point2(1010, 10), height: 5)
        let result = BodyVersion(stock.id, pocket.id)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let original = document.part.package.manifest
        func previewMove() async {
            await document.editFeatureAndPreview(move.id) { $0.translation[2] = "5" }
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the tool move to preview.")
        }
        await previewMove()
        XCTAssertEqual(document.previewBodies.map(\.version), [moved])
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 4200, accuracy: 1e-6)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [result, unrelated.version])
        XCTAssertEqual(document.previewViewportBodies.map(\.version), [result])
        XCTAssertEqual(try XCTUnwrap(document.previewViewportBodies.first).scene.properties.volume, 21_000, accuracy: 1e-6)
        XCTAssertEqual(document.removedBodyCount, 0); XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        assertDistance(document.camera.center, SIMD3(30, 20, 5), accuracy: 1e-9)
        XCTAssertEqual(document.part.package.manifest, original)
        document.applyPreview()
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 21_000, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 20_400, accuracy: 1e-6)
        document.toggleBodyVisibility(stock.id)
        await document.waitUntilIdle()
        await previewMove()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [unrelated.version])
        XCTAssertTrue(document.previewViewportBodies.isEmpty); XCTAssertFalse(document.canFitSelection)
        document.cancelEditing()
        XCTAssertEqual(document.visibleGeometry.map(\.version), [unrelated.version])
        XCTAssertEqual(try XCTUnwrap(document.part.versions[result]).scene.properties.volume, 20_400, accuracy: 1e-6)
    }

    @MainActor func testDownstreamReviewFitsTheAffectedGeometryAndRestoresFramingOnCancel() async throws {
        let history = makeHistory(), profile = try Feature.rectSketch(.zero, Point2(60, 40))
        let sweep = Feature.extrude(profile.id, distance: 8)
        try await append([profile, sweep], to: history)
        let stock = try firstBody(in: history)
        let pocketDraft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 20), radius: 5))])
        let pocket = Feature.sketch(pocketDraft)
        let cut = Feature.extrude(pocket.id, distance: 2, mode: .cut, extraInputs: [.target(stock.version)])
        try await append([pocket, cut], to: history)
        let remote = Feature.sketch(try SketchDraft.rectangle(Point2(200, 0), Point2(230, 20)))
        let remoteSweep = Feature.extrude(remote.id, distance: 5)
        try await append([remote, remoteSweep], to: history)
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory, assertNoError: false)
        document.orient(.top, animated: false)
        document.setProjection(.perspective, animated: false)
        let framing = document.camera.matrix(aspect: 1), committed = document.part.package.manifest
        await document.editFeatureAndApply(sweep.id) { $0.direction = .reverse }
        let proposed = try XCTUnwrap(document.confirmation?.result.package.manifest)
        XCTAssertEqual(document.reviewFitView(for: cut.id), .proposed)
        document.fitReviewGeometry(for: cut.id)
        XCTAssertEqual(document.reviewView, .proposed); XCTAssertEqual(document.camera.center, SIMD3(30, 20, -4))
        XCTAssertEqual(document.camera.projection, .perspective); XCTAssertEqual(document.selectedFeature, sweep.id)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertEqual(document.confirmation?.result.package.manifest, proposed)
        let above = ViewportSection(axis: .z, offset: 2, keepPositive: true)
        XCTAssertEqual(document.reviewFitView(for: cut.id, section: above), .current)
        document.fitReviewGeometry(for: cut.id, section: above)
        XCTAssertEqual(document.reviewView, .current); XCTAssertEqual(document.camera.center, SIMD3(30, 20, 5))
        let below = ViewportSection(axis: .z, offset: -2, keepPositive: false)
        XCTAssertEqual(document.reviewFitView(for: cut.id, section: below), .proposed)
        document.fitReviewGeometry(for: cut.id, section: below)
        XCTAssertEqual(document.reviewView, .proposed); XCTAssertEqual(document.camera.center, SIMD3(30, 20, -5))
        let absent = ViewportSection(axis: .z, offset: 20, keepPositive: true)
        XCTAssertNil(document.reviewFitView(for: cut.id, section: absent))
        let clippedFraming = document.camera
        document.fitReviewGeometry(for: cut.id, section: absent)
        XCTAssertEqual(document.camera, clippedFraming)
        let copy = directory.appendingPathComponent("Review then Edit.maccad")
        await document.saveAndAssert(to: copy, asCopy: true)
        let rebound = document.part.package.manifest
        XCTAssertNotEqual(rebound.documentId, committed.documentId)
        XCTAssertEqual(rebound.features, committed.features); XCTAssertTrue(document.canReturnToEditorFromReview)
        document.returnToEditorFromReview()
        XCTAssertNil(document.confirmation); XCTAssertEqual(document.command?.direction, .reverse)
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        XCTAssertEqual(document.preview?.result.package.manifest.documentId, rebound.documentId)
        XCTAssertTrue(document.canApplyPreview); XCTAssertEqual(document.part.package.manifest, rebound)
        document.applyPreview()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [cut.id])
        document.fitReviewGeometry(for: cut.id)
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        document.selectFeature(profile.id)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canReturnToEditorFromReview); XCTAssertFalse(document.canFitSelection)
        XCTAssertEqual(document.visibleGeometry.map(\.version.featureId), [remoteSweep.id])
        XCTAssertEqual(document.reviewFitView(for: cut.id), .current)
        XCTAssertNil(document.reviewFitView(for: remoteSweep.id), "Only affected rows can focus geometry.")
        document.fitReviewGeometry(for: cut.id)
        XCTAssertEqual(document.reviewView, .current); XCTAssertEqual(document.camera.center, SIMD3(30, 20, 4))
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        XCTAssertEqual(document.part.package.manifest, rebound); XCTAssertFalse(document.canUndo)
        document.toggleBodyVisibility(stock.id)
        await document.waitUntilIdle()
        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertNotNil(document.confirmation)
        XCTAssertNil(document.reviewFitView(for: cut.id), "Review does not reveal hidden bodies.")
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
    }

    @MainActor func testDownstreamReviewFitsTheProposedProfileGapWithoutCommitting() async throws {
        let history = makeHistory(), corners = [Point2(100, 15), Point2(160, 15), Point2(160, 55), Point2(100, 55)]
        let lines = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % corners.count])) }
        let layout = Feature.sketch(SketchDraft(entities: [lines[1], lines[0], lines[2], lines[3]]))
        let extrusion = Feature.extrude(layout.id, distance: 8)
        let remote = try Feature.rectSketch(Point2(300, 0), Point2(325, 20))
        let remoteExtrude = Feature.extrude(remote.id, distance: 12)
        try await append([layout, extrusion, remote, remoteExtrude], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.orient(.top, animated: false)
        let committed = document.part.package.manifest, camera = document.camera
        let stock = try bodyFor(extrusion.id, in: document.part)
        let unaffected = try bodyFor(remoteExtrude.id, in: document.part)
        XCTAssertFalse(document.part.sketchVisible(layout.id))
        document.editFeature(layout.id)
        document.editSketch { $0.entities.removeAll { $0.id == lines[3].id } }
        await document.finishSketchAndWait()
        let candidate = try XCTUnwrap(document.confirmation)
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [extrusion.id])
        XCTAssertEqual(document.visibleGeometry.map(\.id), [unaffected.id])
        XCTAssertEqual(document.reviewFitView(for: extrusion.id), .current)
        XCTAssertTrue(document.hasReviewProfileIssue(for: extrusion.id))
        XCTAssertFalse(document.hasReviewProfileIssue(for: remoteExtrude.id))
        XCTAssertTrue(document.canFitReviewProfileIssue(for: extrusion.id))
        let above = ViewportSection(axis: .z, offset: 1, keepPositive: true)
        XCTAssertFalse(document.canFitReviewProfileIssue(for: extrusion.id, section: above))

        document.setReviewView(.current)
        let before = document.camera
        document.fitReviewProfileIssue(for: extrusion.id, section: above)
        XCTAssertEqual(document.camera, before); XCTAssertEqual(document.reviewView, .current)
        document.fitReviewProfileIssue(for: extrusion.id)
        let affected: Set<String> = [lines[0].id.description, lines[2].id.description]
        XCTAssertEqual(document.reviewView, .proposed); XCTAssertEqual(document.camera.center, SIMD3(130, 35, 0))
        XCTAssertEqual(document.viewportProfileDiagnostic.sketch, layout.id)
        XCTAssertEqual(document.viewportProfileDiagnostic.curves, affected)
        XCTAssertEqual(document.viewportSketches.filter { $0.reference.profile == layout.id }.count, 3)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertEqual(document.confirmation?.result.package.manifest, candidate.result.package.manifest)
        XCTAssertEqual(document.selectedFeature, layout.id)

        document.setReviewView(.current)
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, unaffected.id])
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == layout.id })
        document.setReviewView(.proposed)
        XCTAssertEqual(document.viewportProfileDiagnostic.curves, affected)
        document.fitReviewGeometry(for: extrusion.id)
        XCTAssertEqual(document.reviewView, .current)
        document.setReviewView(.proposed)
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty)
        document.fitReviewProfileIssue(for: extrusion.id)
        document.returnToEditorFromReview()
        XCTAssertEqual(document.sketch?.draft.entities.count, 3); XCTAssertEqual(document.profileIssues, affected)
        XCTAssertEqual(document.error, candidate.result.states[extrusion.id]?.message)
        XCTAssertNil(document.confirmation)
        document.cancelSketchEditing()
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty); XCTAssertEqual(document.camera, camera)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testDownstreamReviewComparesGeometryAndKeepsTheCommittedRevisionOnDisk() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let document = try await openDocument(at: source, recoveryRoot: directory, assertNoError: false)
        let original = document.part.package.manifest, profile = try XCTUnwrap(original.features.first)
        let body = try firstBody(in: document.part)
        let dependents = original.features.filter {
            if case .sketch = $0.parameters { return false }
            return true
        }.map(\.id)
        document.editFeature(profile.id)
        let line = try XCTUnwrap(document.sketch?.draft.entities.first?.id)
        document.editSketch { $0.delete(line) }
        await document.finishSketchAndWait()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), dependents)
        XCTAssertEqual(document.confirmation?.downstreamProblems.first?.state.title, "Failed")
        XCTAssertNotNil(document.sketch); XCTAssertFalse(document.showsSketchCanvas)
        XCTAssertTrue(document.showsUncommittedGeometry); XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.removedBodyCount, 1); XCTAssertNil(document.legacyViewportScene)
        XCTAssertFalse(document.canPickInViewport)
        document.setReviewView(.current)
        XCTAssertFalse(document.showsUncommittedGeometry); XCTAssertEqual(document.removedBodyCount, 0)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])
        let draft = try XCTUnwrap(document.sketch?.draft)
        XCTAssertTrue(document.canReturnToEditorFromReview)
        document.returnToEditorFromReview()
        XCTAssertNil(document.confirmation); XCTAssertTrue(document.showsSketchCanvas)
        XCTAssertEqual(document.sketch?.draft, draft); XCTAssertEqual(document.part.package.manifest, original)
        document.undo()
        XCTAssertEqual(document.sketch?.draft.entities.count, 4)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, draft)
        await document.finishSketchAndWait()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), dependents)
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, original); XCTAssertFalse(document.canUndo)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        let suppressed = try XCTUnwrap(document.confirmation)
        XCTAssertEqual(document.reviewView, .proposed)
        XCTAssertEqual(suppressed.downstreamProblems.map(\.id), dependents)
        XCTAssertTrue(suppressed.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        XCTAssertEqual(document.part.states[profile.id], .valid)
        document.cancelEditing()
        document.deleteSelected()
        await document.waitUntilIdle()
        document.setReviewView(.current)
        let copy = directory.appendingPathComponent("Before deleting the stock.maccad")
        await document.saveAndAssert(to: copy, asCopy: true)
        let committed = try await NativePackage.open(copy)
        XCTAssertEqual(committed.manifest.features, original.features)
        XCTAssertNotEqual(committed.manifest.documentId, original.documentId)
        XCTAssertEqual(document.reviewView, .current)
        XCTAssertEqual(document.confirmation?.result.package.manifest.documentId, committed.manifest.documentId)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])
        document.keepChange()
        XCTAssertNil(document.confirmation); XCTAssertNil(document.part.states[profile.id])
        XCTAssertTrue(document.visibleGeometry.isEmpty); XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, original.features)
        XCTAssertEqual(document.part.package.manifest.documentId, committed.manifest.documentId)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [body.version])
    }

    func testMovePivotWireRejectsInvalidCombinationsAndKeepsLegacyOrigin() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = RigidTransform(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(1, 2, 3))
        let oldData = try encoder.encode(legacy)
        let oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertNil(oldWire["pivot"]); XCTAssertEqual(try decoder.decode(RigidTransform.self, from: oldData), legacy)
        let alignedData = try encoder.encode(RigidTransform(faceAlignment: .init()))
        let alignedWire = try XCTUnwrap(JSONSerialization.jsonObject(with: alignedData) as? [String: Any])
        func decode(_ pivot: Any, with base: [String: Any] = oldWire) throws -> RigidTransform {
            var object = base
            object["pivot"] = pivot
            return try decoder.decode(RigidTransform.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let valid = try decode(["kind": "custom", "point": [1.0, 2.0, -3.0]])
        XCTAssertEqual(valid.pivot, .custom(SIMD3(1, 2, -3)))
        XCTAssertEqual(try decoder.decode(RigidTransform.self, from: encoder.encode(valid)), valid)
        XCTAssertEqual(try decode(["kind": "bodyCentroid"]).pivot, .bodyCentroid)
        for invalid: Any in [NSNull(), ["kind": "unknown"], ["kind": "custom"],
                             ["kind": "custom", "point": [1, 2]], ["kind": "custom", "point": [1, 2, 3, 4]],
                             ["kind": "custom", "point": [0, 0, 100_001]],
                             ["kind": "bodyCentroid", "point": [0, 0, 0]]] {
            XCTAssertThrowsError(try decode(invalid))
        }
        XCTAssertThrowsError(try decode(["kind": "bodyCentroid"], with: alignedWire))
    }

    @MainActor func testSolidCustomPivotReplaysNamedCoordinatesAndExactAxisOrder() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 7), origin: Point2(11, -9), thickness: 4)
        let angles = SIMD3<Double>(0.37, -0.58, 0.91), translation = SIMD3<Double>(5, -7, 3)
        let firstPivot = SIMD3<Double>(-7, 8, 11), editedPivot = SIMD3<Double>(9, -4, 15)
        let names = ["pivot_x", "pivot_y", "pivot_z"]
        func parameters(_ pivot: SIMD3<Double>) throws -> [DocumentParameter] {
            try (0..<3).map { .init(name: names[$0], kind: .length, formula: try .init("\(pivot[$0]) mm", unit: .mm)) }
        }
        try await setParameters(parameters(firstPivot), in: history)
        let expressions = try (0..<3).map { FeatureExpression(field: .pivot($0), formula: try ParameterFormula(names[$0], unit: .mm)) }
        let move = try await add(.transform(.init(rotation: angles, translation: translation, pivot: .custom(firstPivot))),
                                 inputs: [.target(stock.version)], expressions: expressions, to: history)
        let version = BodyVersion(stock.id, move.id)

        // Independently compose the three signed world rotations in the documented order.
        func rotate(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let afterX = SIMD3(p.x, cos(angles.x) * p.y - sin(angles.x) * p.z, sin(angles.x) * p.y + cos(angles.x) * p.z)
            let afterY = SIMD3(cos(angles.y) * afterX.x + sin(angles.y) * afterX.z, afterX.y,
                               -sin(angles.y) * afterX.x + cos(angles.y) * afterX.z)
            return SIMD3(cos(angles.z) * afterY.x - sin(angles.z) * afterY.y,
                         sin(angles.z) * afterY.x + cos(angles.z) * afterY.y, afterY.z)
        }
        func check(_ part: PartEvaluation, pivot: SIMD3<Double>) throws {
            assertValid(part, move.id)
            XCTAssertEqual(part.active, [stock.id: version])
            let stored = try XCTUnwrap(part.package.manifest.features.first(where: { $0.id == move.id }))
            guard case .transform(let transform) = stored.parameters else { return XCTFail("Expected a saved move.") }
            XCTAssertEqual(transform.pivot, .custom(pivot))
            XCTAssertEqual(stored.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            let placed = try XCTUnwrap(part.versions[version]), pose = try XCTUnwrap(part.resolvedAxisMoves[move.id])
            XCTAssertEqual(pose.pivot, pivot)
            assertDistance(pose.rotation.act(pivot) + pose.translation, pivot + translation, accuracy: 1e-8)
            for axis in [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] {
                assertDistance(pose.rotation.act(axis), rotate(axis), accuracy: 1e-8)
            }
            let points = [11.0, 23.0].flatMap { x in
                [-9.0, -2.0].flatMap { y in
                    [0.0, 4.0].map { z in pivot + rotate(SIMD3(x, y, z) - pivot) + translation }
                }
            }
            let low = points.reduce(SIMD3<Double>(repeating: .infinity)) { simd_min($0, $1) }
            let high = points.reduce(SIMD3<Double>(repeating: -.infinity)) { simd_max($0, $1) }
            assertDistance(placed.scene.properties.minimum, low, accuracy: 1e-8)
            assertDistance(placed.scene.properties.maximum, high, accuracy: 1e-8)
            XCTAssertEqual(placed.scene.properties.volume, 336, accuracy: 1e-7)
        }
        try check(history.current, pivot: firstPivot)
        try await setParameters(parameters(editedPivot), in: history)
        try check(history.current, pivot: editedPivot)
        history.undo()
        try check(history.current, pivot: firstPivot)
        history.redo()
        try check(try await roundTrip(history), pivot: editedPivot)

        let boundary = try await service.extrude(try .rectangle(Point2(99_990, 99_990), Point2(100_000, 100_000)),
                                                 frame: SketchFrame(.xy), distance: 10)
        let rotated = try await service.transform(try XCTUnwrap(boundary.first?.solid),
                                                  by: RigidTransform(rotation: SIMD3(0, 0, .pi / 2),
                                                                     pivot: .custom(SIMD3(99_995, 99_995, 0))))
        let bounds = try await service.properties(of: rotated)
        XCTAssertEqual(bounds.minimum, SIMD3(99_990, 99_990, 0))
        XCTAssertEqual(bounds.maximum, SIMD3(100_000, 100_000, 10))
    }

    @MainActor func testSolidCentroidPivotRecomputesAsymmetricStockAndKeepsItsCap() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = try SketchDraft.rectangle(.zero, Point2(10, 8))
        try draft.rectangle(Point2(1, 1), Point2(4, 3))
        let profile = try await add(Feature.sketch(draft), to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 4), to: history)
        let stock = try bodyFor(extrusion.id, in: history)
        let key = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let offset = SIMD3<Double>(3, -7, 2)
        let move = try await add(.transform(.init(rotation: SIMD3(.pi / 2, 0, 0), translation: offset, pivot: .bodyCentroid)),
                                 inputs: [.target(stock.version)], to: history)
        let version = BodyVersion(stock.id, move.id), moved = try XCTUnwrap(history.current.versions[version])
        let frame = try await service.frame(of: key, on: moved.scene.solid)
        let attached = try await add(.sketch(.init(frame: frame, draft: try .rectangle(.zero, Point2(2, 1)))),
                                     inputs: [.face(version, key)], to: history)
        func check(_ part: PartEvaluation, height: Double) async throws {
            assertValid(part, move.id, attached.id)
            XCTAssertEqual(part.active, [stock.id: version])
            let expected = SIMD3(385.0 / 74, 308.0 / 74, height / 2)
            let pose = try XCTUnwrap(part.resolvedAxisMoves[move.id])
            assertDistance(pose.pivot, expected, accuracy: 1e-8)
            assertDistance(pose.rotation.act(expected) + pose.translation, expected + offset, accuracy: 1e-8)
            let moved = try XCTUnwrap(part.versions[version])
            let properties = try await service.massProperties(of: moved.scene.solid)
            assertDistance(properties.centroid, expected + offset, accuracy: 1e-8)
            XCTAssertEqual(properties.volume, 74 * height, accuracy: 1e-7)
            let cap = try await service.frame(of: key, on: moved.scene.solid)
            XCTAssertEqual(cap.origin.y, expected.y - height / 2 + offset.y, accuracy: 1e-8)
            let support = try XCTUnwrap(part.sketches[attached.id]).supportFrame
            XCTAssertEqual(support.origin.y, cap.origin.y, accuracy: 1e-8)
            XCTAssertEqual(part.historyPrefix(before: attached.id)?.resolvedAxisMoves[move.id]?.pivot, pose.pivot)
            XCTAssertNil(part.historyPrefix(before: move.id)?.resolvedAxisMoves[move.id])
        }
        try await check(history.current, height: 4)
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 10)) }
        try await check(history.current, height: 10)
        let rotatedHandle = try XCTUnwrap(history.current.versions[version]?.scene.solid)
        try await edit(history) { $0.manifest.displayLengthUnit = .inch }
        XCTAssertTrue(history.current.versions[version]?.scene.solid === rotatedHandle)
        try await check(history.current, height: 10)
        history.undo()
        history.undo()
        try await check(history.current, height: 4)
        history.redo()
        try await check(try await roundTrip(history), height: 10)
    }

    @MainActor func testBodyScaleKeepsImportedCylinderAnalyticAndMapped() async throws {
        let service = geometry, history = makeHistory(geometry: service), center = Point2(12, -2)
        let source = try await service.extrude(try .circle(center: center, radius: 4), frame: SketchFrame(.xy),
                                               start: 3, distance: 10)
        let rgba = [0.2, 0.4, 0.8, 1.0]
        let (input, _) = try await addImportedBody(try XCTUnwrap(source.first?.solid), name: "Cylinder", rgba: rgba, to: history)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: input.bodyId))
        let original = try firstBody(in: history)
        let cap = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 13, geometry: service)
        let rim = try XCTUnwrap(original.scene.mesh.circularEdges.first {
            abs(original.scene.mesh.worldPoint($0.center).z - 13) < 1e-7
        })
        let rimKey = try XCTUnwrap(original.scene.mesh.edgeReferences[rim.key]), pivot = SIMD3<Double>(2, 3, -4)
        let pivotX = try DocumentParameter(name: "scale_pivot_x", kind: .length, formula: .init("2 mm", unit: .mm))
        try await setParameters([pivotX], in: history)
        let expression = FeatureExpression(field: .pivot(0), formula: try .init("scale_pivot_x", unit: .mm))
        let scale = try await add(.bodyScale(.init(factor: 1.5, pivot: .custom(pivot))), inputs: [.target(input)],
                                  expressions: [expression], to: history)
        let version = BodyVersion(input.bodyId, scale.id)

        func check(_ part: PartEvaluation, x: Double) async throws -> Solid {
            assertValid(part, scale.id)
            XCTAssertEqual(part.active, [input.bodyId: version])
            XCTAssertEqual(part.resolvedBodyScalePivots[scale.id], SIMD3(x, 3, -4))
            let record = try XCTUnwrap(part.package.manifest.bodies.first)
            XCTAssertEqual(record.id, original.id); XCTAssertEqual(record.name, "Cylinder")
            XCTAssertEqual(record.appearance, .steel)
            let scaled = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(scaled.rgba, rgba)
            let centerX = x + 1.5 * (center.x - x)
            assertSolid(scaled.scene.properties, volume: 540 * .pi,
                        min: SIMD3(centerX - 6, -10.5, 6.5), max: SIMD3(centerX + 6, 1.5, 21.5))
            let capFrame = try await service.frame(of: cap, on: scaled.scene.solid)
            XCTAssertEqual(capFrame.origin.z, 21.5, accuracy: 1e-8)
            let rimCenter = try await service.circularEdgeCenter(scaled.scene.solid, key: rimKey)
            assertDistance(rimCenter, SIMD3(centerX, -4.5, 21.5), accuracy: 1e-8)
            let (length, _) = try await service.measure(scaled.scene.solid, key: rimKey, kind: .length)
            XCTAssertEqual(length, 12 * .pi, accuracy: 1e-8)
            return scaled.scene.solid
        }

        _ = try await check(history.current, x: 2)
        try await setParameters([.init(name: "scale_pivot_x", kind: .length, formula: .init("6 mm", unit: .mm))], in: history)
        let reopened = try await roundTrip(history, named: "Scaled Cylinder.maccad")
        let solid = try await check(reopened, x: 6)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == scale.id })
        XCTAssertEqual(saved.parameters, .bodyScale(try .init(factor: 1.5, pivot: .custom(SIMD3(6, 3, -4)))))
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([expression], in: reopened.package.manifest))
        let exported = try await roundTripSTEP(solid, geometry: service)
        let exportedScene = try await service.scene(for: exported)
        XCTAssertEqual(exportedScene.mesh.circularEdges.count, 2)
        for edge in exportedScene.mesh.circularEdges { XCTAssertEqual(edge.radius, 6, accuracy: 1e-8) }
        XCTAssertEqual(exportedScene.properties.volume, 540 * .pi, accuracy: 1e-6)
    }

    @MainActor func testBodyScaleCentroidReplaysNamedFactorAndCapSketch() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(12, 7), origin: Point2(-3, 10),
                                                                     thickness: 4, geometry: service)
        func factor(_ text: String) throws -> DocumentParameter {
            try .init(name: "body_factor", kind: .number, formula: .init(text, unit: .mm))
        }
        try await setParameters([factor("2.5")], in: history)
        let expression = FeatureExpression(field: .amount, formula: try .init("body_factor", unit: .mm))
        let scale = try await add(.bodyScale(.init(factor: 2.5, pivot: .bodyCentroid)), inputs: [.target(stock.version)],
                                  expressions: [expression], to: history)
        let version = BodyVersion(stock.id, scale.id)
        let cap = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let scaled = try XCTUnwrap(history.current.versions[version])
        let frame = try await service.frame(of: cap, on: scaled.scene.solid)
        let sketch = try await add(.sketch(.init(frame: frame, draft: try .rectangle(.zero, Point2(2, 1)))),
                                   inputs: [.face(version, cap)], to: history)

        func check(_ part: PartEvaluation, height: Double, scaleFactor: Double) async throws {
            assertValid(part, scale.id, sketch.id)
            XCTAssertEqual(part.active, [stock.id: version])
            let pivot = SIMD3(3.0, 13.5, height / 2)
            assertDistance(try XCTUnwrap(part.resolvedBodyScalePivots[scale.id]), pivot, accuracy: 1e-8)
            XCTAssertNil(part.historyPrefix(before: scale.id)?.resolvedBodyScalePivots[scale.id])
            XCTAssertEqual(part.historyPrefix(before: sketch.id)?.resolvedBodyScalePivots[scale.id], part.resolvedBodyScalePivots[scale.id])
            let half = scaleFactor * SIMD3(6.0, 3.5, height / 2), scaled = try XCTUnwrap(part.versions[version])
            assertSolid(scaled.scene.properties, volume: 84 * height * pow(scaleFactor, 3), min: pivot - half, max: pivot + half)
            let support = try XCTUnwrap(part.sketches[sketch.id]).supportFrame
            XCTAssertEqual(support.origin.z, pivot.z + half.z, accuracy: 1e-8)
        }
        try await check(history.current, height: 4, scaleFactor: 2.5)
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 8)) }
        try await check(history.current, height: 8, scaleFactor: 2.5)
        try await setParameters([factor("1.5")], in: history, checkDownstream: true)
        try await check(history.current, height: 8, scaleFactor: 1.5)
        history.undo()
        try await check(history.current, height: 8, scaleFactor: 2.5)
        history.redo()
        try await check(try await roundTrip(history, named: "Centroid Scale.maccad"), height: 8, scaleFactor: 1.5)
        let baseline = history.current.package.manifest
        do {
            try await setParameters([factor("1")], in: history)
            XCTFail("A named identity scale should be rejected.")
        } catch let failure as SketchError {
            XCTAssertTrue(failure.localizedDescription.contains(scale.name))
            XCTAssertTrue(failure.localizedDescription.contains("scale factor other than 1"))
        }
        XCTAssertEqual(history.current.package.manifest, baseline)
    }

    @MainActor func testBodyScaleInsertionRetainsDownstreamEdgeAndRejectsEnvelopeOverflow() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 18), thickness: 4)
        let key = try stock.edgeKey { points in
            points.count > 1 && points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 4) < 1e-8 }
        }
        let fillet = try await add(.fillet(0.25), inputs: [.target(stock.version), .edge(stock.version, key)], to: history)
        let scale = Feature(.bodyScale(try .init(factor: 2)), inputs: [.target(stock.version)])
        let version = BodyVersion(stock.id, scale.id)
        let result = try await history.prepareInsertion(scale, before: fillet.id, continuingBody: true)
        XCTAssertEqual(result.insertionContinuation, fillet.id); XCTAssertTrue(result.downstreamProblems.isEmpty)
        assertValid(result.result, scale.id, fillet.id)
        let scaled = try XCTUnwrap(result.result.versions[version])
        assertSolid(scaled.scene.properties, volume: 6912, min: .zero, max: SIMD3(24, 36, 8))
        XCTAssertEqual(result.result.package.manifest.features.first { $0.id == fillet.id }?.inputs,
                       [.target(version), .edge(version, key)])
        let active = BodyVersion(stock.id, fillet.id)
        XCTAssertEqual(result.result.active, [stock.id: active])
        try history.commit(result)

        let before = history.current.package.manifest, handle = try firstBody(in: history).scene.solid
        let oversized = Feature(.bodyScale(try .init(factor: 100_000)), inputs: [.target(active)])
        do {
            try await append(oversized, to: history)
            XCTFail("The scale should exceed the modeling envelope.")
        } catch let failure as GeometryFailure { XCTAssertEqual(failure.fields, [.amount]) }
        XCTAssertEqual(history.current.package.manifest, before)
        XCTAssertTrue(try firstBody(in: history).scene.solid === handle)
        let invalidFactors: [Double] = [0, -1, 1, .infinity, .nan]
        for factor in invalidFactors { XCTAssertThrowsError(try BodyScaleParameters(factor: factor)) }
        XCTAssertThrowsError(try BodyScaleParameters(factor: 2, pivot: .custom(SIMD3(100_001, 0, 0))))
    }

    @MainActor func testFaceAlignmentRepositionsAnExactFaceThroughStationaryEditsAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let movingOutline = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                                   draft: try SketchDraft.rectangle(Point2(-16, 5), Point2(-10, 9)))),
                                    inputs: [.datum(.xy)])
        let movingExtrusion = Feature.extrude(movingOutline.id, distance: 3)
        var stationaryDraft = try SketchDraft.rectangle(.zero, Point2(24, 16))
        try stationaryDraft.rectangle(Point2(3, 2), Point2(5, 4))
        let stationaryOutline = Feature.sketch(stationaryDraft)
        let stationaryExtrusion = Feature.extrude(stationaryOutline.id, distance: 2)
        for feature in [movingOutline, movingExtrusion, stationaryOutline, stationaryExtrusion] {
            try await append(feature, to: history)
        }
        let moving = try bodyFor(movingExtrusion.id, in: history)
        let base = try bodyFor(stationaryExtrusion.id, in: history)
        let xTilt = Double.pi / 5, yTilt = -Double.pi / 9, angles = SIMD3(xTilt, yTilt, 0.0)
        let initialTranslation = SIMD3<Double>(30, 20, 11)
        let editedTranslation = initialTranslation + SIMD3<Double>(7, -3, 12)
        let fixtureMove = try await add(.transform(.init(rotation: angles, translation: initialTranslation)),
                                  inputs: [.target(base.version)], to: history)
        let fixedVersion = BodyVersion(base.id, fixtureMove.id)
        let fixed = try XCTUnwrap(history.current.versions[fixedVersion])
        func tilt(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let y = cos(xTilt) * p.y - sin(xTilt) * p.z, z = sin(xTilt) * p.y + cos(xTilt) * p.z
            return SIMD3(cos(yTilt) * p.x + sin(yTilt) * z, y, -sin(yTilt) * p.x + cos(yTilt) * z)
        }
        let movingNormal = SIMD3<Double>(0, 0, 1), fixedNormal = tilt(movingNormal)
        let movingCentroid = SIMD3<Double>(-13, 7, 3)
        let fixedTrimCentroid = (384 * SIMD3<Double>(12, 8, 2) - 4 * SIMD3<Double>(4, 3, 2)) / 380
        let movingFace = try await moving.planarFace(normal: movingNormal, geometry: service)
        let fixedFace = try await fixed.planarFace(normal: fixedNormal, geometry: service)
        let inputs: [FeatureInput] = [.target(moving.version), .face(moving.version, movingFace), .face(fixedVersion, fixedFace)]
        let gapExpression = FeatureExpression(field: .alignmentGap, formula: try ParameterFormula("fixture_gap", unit: .mm))
        let twistExpression = FeatureExpression(field: .alignmentTwist, formula: try ParameterFormula("fixture_twist", unit: .mm))
        let alignment = Feature(.transform(.init(faceAlignment: try .init(gap: 3, twist: .pi / 6, normalRelation: .opposed))),
                                inputs: inputs, expressions: [gapExpression, twistExpression])
        let alignedVersion = BodyVersion(moving.id, alignment.id)
        func parameters(gap: Int, degrees: Int) throws -> [DocumentParameter] {
            [try .init(name: "fixture_gap", kind: .length, formula: .init("\(gap) mm", unit: .mm)),
             try .init(name: "fixture_twist", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }
        try await edit(history, editing: alignment.id) {
            $0.manifest.setParameters(try parameters(gap: 3, degrees: 30))
            $0.manifest.features.append(alignment)
        }
        let aligned = try XCTUnwrap(history.current.versions[alignedVersion])
        let attachmentFrame = try await service.frame(of: movingFace, on: aligned.scene.solid)
        let attached = try await add(.sketch(.init(frame: attachmentFrame, draft: try SketchDraft.rectangle(.zero, Point2(2, 1)))),
                               inputs: [.face(alignedVersion, movingFace)], to: history)
        // Two Rodrigues rotations independently predict the pose on oblique input faces.
        func expectedDirection(_ vector: SIMD3<Double>, twist: Double) -> SIMD3<Double> {
            let cross = simd_cross(movingNormal, -fixedNormal), first = vector + simd_cross(cross, vector)
                + simd_cross(cross, simd_cross(cross, vector)) / (1 - simd_dot(movingNormal, fixedNormal))
            let alongAxis = simd_dot(fixedNormal, first) * fixedNormal
            return alongAxis + cos(twist) * (first - alongAxis) + sin(twist) * simd_cross(fixedNormal, first)
        }
        func check(_ part: PartEvaluation, fixedTranslation: SIMD3<Double>, gap: Double, twist: Double) async throws {
            assertValid(part, alignment.id, attached.id)
            XCTAssertEqual(part.active, [moving.id: alignedVersion, base.id: fixedVersion])
            let alignRecord = try XCTUnwrap(part.package.manifest.features.first { $0.id == alignment.id })
            XCTAssertEqual(alignRecord.inputs, inputs)
            XCTAssertEqual(Set(alignRecord.expressions.map(\.field)), [.alignmentGap, .alignmentTwist])
            guard case .transform(let transform) = alignRecord.parameters,
                  let saved = transform.faceAlignment else { return XCTFail("Expected a saved face alignment.") }
            XCTAssertEqual(saved.gap, gap, accuracy: 1e-10); XCTAssertEqual(saved.twist, twist, accuracy: 1e-10)
            let pose = try XCTUnwrap(part.resolvedFaceMoves[alignment.id])
            let predictedFixedCenter = tilt(fixedTrimCentroid) + fixedTranslation
            let predictedMovingCenter = predictedFixedCenter + gap * fixedNormal
            assertDistance(pose.rotation.act(movingCentroid) + pose.translation, predictedMovingCenter, accuracy: 1e-8)
            let blueprint = try XCTUnwrap(BlueprintRigidPlacement(from: moving.version, to: alignedVersion, in: part))
            let originalFrame = SketchFrame(origin: movingCentroid, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let placedFrame = blueprint.frame(originalFrame)
            assertDistance(placedFrame.origin, predictedMovingCenter, accuracy: 1e-8)
            for axis: SIMD3<Double> in [SIMD3(1, 0, 0), SIMD3(0, 1, 0), movingNormal] {
                assertDistance(pose.rotation.act(axis), expectedDirection(axis, twist: twist), accuracy: 1e-8)
                assertDistance(blueprint.direction(axis), expectedDirection(axis, twist: twist), accuracy: 1e-8)
            }
            let movingBody = try XCTUnwrap(part.versions[alignedVersion])
            let fixedBody = try XCTUnwrap(part.versions[fixedVersion])
            XCTAssertEqual(movingBody.scene.properties.volume, 72, accuracy: 1e-7)
            XCTAssertEqual(fixedBody.scene.properties.volume, 760, accuracy: 1e-7)
            let movingMesh = moving.scene.mesh, alignedMesh = movingBody.scene.mesh
            let alignedCorners = alignedMesh.corners.map { alignedMesh.worldPoint($0) }
            for original in movingMesh.corners.map({ movingMesh.worldPoint($0) }) {
                let expected = predictedMovingCenter + expectedDirection(original - movingCentroid, twist: twist)
                XCTAssertTrue(alignedCorners.contains { simd_distance($0, expected) < 1e-8 }, "Missing corner at \(expected).")
            }
            let (_, movingPoint) = try await service.measure(movingBody.scene.solid, key: movingFace, kind: .area)
            let (fixedArea, fixedPoint) = try await service.measure(fixedBody.scene.solid, key: fixedFace, kind: .area)
            XCTAssertEqual(fixedArea, 380, accuracy: 1e-8)
            assertDistance(fixedPoint, predictedFixedCenter, accuracy: 1e-8)
            assertDistance(movingPoint - fixedPoint, gap * fixedNormal, accuracy: 1e-8)
            let support = try XCTUnwrap(part.sketches[attached.id]?.supportFrame)
            assertDistance(support.normal, -fixedNormal, accuracy: 1e-8)
            XCTAssertEqual(simd_dot(support.origin - movingPoint, fixedNormal), 0, accuracy: 1e-8)
        }
        try await check(history.current, fixedTranslation: initialTranslation, gap: 3, twist: .pi / 6)
        var edited = history.current.package
        let fixedIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == fixtureMove.id })
        edited.manifest.features[fixedIndex].parameters = .transform(.init(rotation: angles, translation: editedTranslation))
        edited.manifest.setParameters(try parameters(gap: 6, degrees: -45))
        let candidate = try await history.prepare(edited, editing: fixtureMove.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try await check(history.current, fixedTranslation: editedTranslation, gap: 6, twist: -.pi / 4)
        history.undo()
        try await check(history.current, fixedTranslation: initialTranslation, gap: 3, twist: .pi / 6)
        history.redo()
        try await check(history.current, fixedTranslation: editedTranslation, gap: 6, twist: -.pi / 4)
        let reopened = try await roundTrip(history, named: "Face Alignment.maccad")
        try await check(reopened, fixedTranslation: editedTranslation, gap: 6, twist: -.pi / 4)
        var suppressed = history.current.package
        suppressed.manifest.features[fixedIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: fixtureMove.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [alignment.id, attached.id])
        assertBlocked(blocked.result, feature: alignment.id, fields: [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: alignment.id)?.featureID, fixtureMove.id)
        XCTAssertEqual(blocked.result.states[attached.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.active, [moving.id: moving.version, base.id: base.version])
    }

    @MainActor func testFaceAlignmentUsesAStableHalfTurnAndSupportsMatchingNormals() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let first = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(4, 2)))),
                            inputs: [.datum(.xy)])
        let second = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(Point2(9, 8), Point2(17, 14)))),
                             inputs: [.datum(.xy)])
        let movingExtrusion = Feature.extrude(first.id, distance: 3)
        let fixedExtrusion = Feature.extrude(second.id, distance: 5)
        try await append([first, movingExtrusion, second, fixedExtrusion], to: history)
        let moving = try bodyFor(movingExtrusion.id, in: history), fixed = try bodyFor(fixedExtrusion.id, in: history)
        let normal = SIMD3<Double>(0, 0, 1)
        let movingFace = try await moving.planarFace(normal: normal, geometry: service)
        let fixedFace = try await fixed.planarFace(normal: normal, geometry: service)
        let move = try await add(.transform(.init(faceAlignment: try .init(gap: 0, twist: 0, normalRelation: .opposed))),
                           inputs: [.target(moving.version), .face(moving.version, movingFace), .face(fixed.version, fixedFace)], to: history)
        let centroid = SIMD3<Double>(2, 1, 3), reference = SIMD3<Double>(13, 11, 5), probe = SIMD3<Double>(1, 2, 3)
        func check(direction: SIMD3<Double>, center: SIMD3<Double>) throws {
            let pose = try XCTUnwrap(history.current.resolvedFaceMoves[move.id])
            XCTAssertEqual(history.current.states[move.id], .valid)
            assertDistance(pose.rotation.act(probe), direction, accuracy: 1e-8)
            assertDistance(pose.rotation.act(centroid) + pose.translation, center, accuracy: 1e-8)
            XCTAssertEqual(history.current.active[moving.id], BodyVersion(moving.id, move.id))
            XCTAssertEqual(history.current.active[fixed.id], fixed.version)
        }
        try check(direction: SIMD3(1, -2, -3), center: reference)
        try await editFeature(move.id, in: history) {
            $0.parameters = .transform(.init(faceAlignment: try .init(gap: -2, twist: 0, normalRelation: .same)))
        }
        try check(direction: probe, center: reference - 2 * normal)
    }

    @MainActor func testCircularEdgeAlignmentReplaysOffsetAndTwistWithStableRims() async throws {
        let service = geometry, history = makeHistory(geometry: service), xy = SketchFrame(.xy)
        func sketch(_ draft: SketchDraft) -> Feature { Feature(.sketch(.init(frame: xy, draft: draft)), inputs: [.datum(.xy)]) }
        var shaft = SketchDraft()
        try shaft.positionedCircle(center: .zero, radius: 4)
        let shaftSketch = sketch(shaft), shaftStock = Feature.extrude(shaftSketch.id, distance: 18)
        let blockSketch = sketch(try SketchDraft.rectangle(Point2(-15, -13), Point2(15, 13)))
        let blockStock = Feature.extrude(blockSketch.id, distance: 10)
        try await append([shaftSketch, shaftStock, blockSketch, blockStock], to: history)
        let shaftBody = try bodyFor(shaftStock.id, in: history), blockBody = try bodyFor(blockStock.id, in: history)
        var witness = SketchDraft()
        try witness.positionedCircle(center: Point2(2, 0), radius: 0.7)
        let witnessSketch = sketch(witness)
        let witnessCut = Feature.extrude(witnessSketch.id, distance: 2, mode: .cut, extraInputs: [.target(shaftBody.version)])
        let parked = Feature(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(-41, -9, 7))),
                             inputs: [.target(BodyVersion(shaftBody.id, witnessCut.id))])
        var bore = SketchDraft()
        try bore.positionedCircle(center: Point2(2, 3), radius: 5)
        let boreSketch = sketch(bore)
        let boreCut = Feature.extrude(boreSketch.id, distance: 10, mode: .cut, extent: .throughAll, extraInputs: [.target(blockBody.version)])
        let fixedPose = Feature(.transform(.init(translation: SIMD3(4, 1, 2))),
                                inputs: [.target(BodyVersion(blockBody.id, boreCut.id))])
        try await append([witnessSketch, witnessCut, parked, boreSketch, boreCut, fixedPose], to: history)
        let moving = try XCTUnwrap(history.current.versions[BodyVersion(shaftBody.id, parked.id)])
        let fixed = try XCTUnwrap(history.current.versions[BodyVersion(blockBody.id, fixedPose.id)])
        func rim(_ body: EvaluatedBody, at center: SIMD3<Double>, radius: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - radius) < 1e-8 && simd_distance(mesh.worldPoint($0.center), center) < 1e-8
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let movingCenter = SIMD3<Double>(-23, -9, 7), fixedCenter = SIMD3<Double>(6, 4, 12)
        let clockingCenter = SIMD3<Double>(-41, -9, 5), movingRim = try rim(moving, at: movingCenter, radius: 4)
        let fixedRim = try rim(fixed, at: fixedCenter, radius: 5)
        let clockingRim = try rim(moving, at: clockingCenter, radius: 0.7)
        let movingNormal = try await service.circularEdgePlane(moving.scene.solid, key: movingRim).normal
        let fixedNormal = try await service.circularEdgePlane(fixed.scene.solid, key: fixedRim).normal
        assertDistance(movingNormal, SIMD3(1, 0, 0), accuracy: 1e-8)
        assertDistance(fixedNormal, SIMD3(0, 0, -1), accuracy: 1e-8)
        let references: [FeatureInput] = [.target(moving.version), .edge(moving.version, movingRim), .edge(fixed.version, fixedRim)]
        let expressions: [FeatureExpression] = [.init(field: .alignmentGap, formula: try .init("rim_offset", unit: .mm)),
            .init(field: .alignmentTwist, formula: try .init("rim_twist", unit: .mm)),
        ]
        func parameters(offset: Int, degrees: Int) throws -> [DocumentParameter] {
            [try .init(name: "rim_offset", kind: .length, formula: .init("\(offset) mm", unit: .mm)),
             try .init(name: "rim_twist", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }
        let alignment = Feature(.transform(.init(faceAlignment: try .init(normalRelation: .same, referenceKind: .circularEdge))),
                                inputs: references, name: "Align Shaft and Bore", expressions: expressions)
        try await edit(history, editing: alignment.id) {
            $0.manifest.setParameters(try parameters(offset: 3, degrees: 30))
            $0.manifest.features.append(alignment)
        }
        let placedVersion = BodyVersion(shaftBody.id, alignment.id)
        let placed = try XCTUnwrap(history.current.versions[placedVersion])
        let farCap = try await moving.planarFace(normal: -movingNormal, offset: 41, geometry: service)
        let attachment = try await service.frame(of: farCap, on: placed.scene.solid)
        let support = try await add(.sketch(.init(frame: attachment, draft: try SketchDraft.rectangle(Point2(-1, -1), Point2(1, 1)))),
                              inputs: [.face(placedVersion, farCap)], to: history)
        func check(_ part: PartEvaluation, fixedShift: SIMD3<Double>, offset: Double, twist: Double, same: Bool) async throws {
            XCTAssertEqual(part.active, [shaftBody.id: placedVersion, blockBody.id: fixed.version])
            assertValid(part, alignment.id, support.id)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == alignment.id })
            XCTAssertEqual(saved.inputs, references)
            XCTAssertEqual(saved.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            guard case .transform(let transform) = saved.parameters, let values = transform.faceAlignment else {
                return XCTFail("Expected persisted circular edge placement.")
            }
            XCTAssertEqual(values.referenceKind, .circularEdge); XCTAssertEqual(values.gap, offset, accuracy: 1e-10)
            XCTAssertEqual(values.twist, twist, accuracy: 1e-10)
            let result = try XCTUnwrap(part.versions[placedVersion])
            let fixedResult = try XCTUnwrap(part.versions[fixed.version])
            let nose = try await service.circularEdgePlane(result.scene.solid, key: movingRim)
            let bore = try await service.circularEdgePlane(fixedResult.scene.solid, key: fixedRim)
            let clocking = try await service.circularEdgePlane(result.scene.solid, key: clockingRim)
            let expectedCenter = fixedCenter + fixedShift + offset * fixedNormal
            let expectedNormal = same ? fixedNormal : -fixedNormal
            assertDistance(bore.center, fixedCenter + fixedShift, accuracy: 1e-8)
            assertDistance(nose.center, expectedCenter, accuracy: 1e-8)
            assertDistance(nose.normal, expectedNormal, accuracy: 1e-8)
            let afterQuarterTurn = SIMD3<Double>(same ? -2 : 2, 0, same ? 18 : -18)
            let expectedClocking = expectedCenter + SIMD3(
                afterQuarterTurn.x * cos(twist), -afterQuarterTurn.x * sin(twist), afterQuarterTurn.z
            )
            assertDistance(clocking.center, expectedClocking, accuracy: 1e-8)
            XCTAssertEqual(result.scene.properties.volume, moving.scene.properties.volume, accuracy: 1e-7)
            XCTAssertEqual(fixedResult.scene.properties.volume, fixed.scene.properties.volume, accuracy: 1e-7)
            let cap = try await service.plane(ofFace: farCap, on: result.scene.solid)
            assertDistance(cap.normal, -expectedNormal, accuracy: 1e-8)
            let frame = try XCTUnwrap(part.sketches[support.id]?.supportFrame)
            let expectedBackCenter = expectedCenter - 18 * expectedNormal
            XCTAssertEqual(simd_dot(frame.origin - expectedBackCenter, expectedNormal), 0, accuracy: 1e-8)
            XCTAssertEqual(abs(simd_dot(frame.normal, expectedNormal)), 1, accuracy: 1e-8)
        }
        try await check(history.current, fixedShift: .zero, offset: 3, twist: .pi / 6, same: true)
        do {
            let guideHistory = makeHistory(geometry: service)
            guideHistory.open(history.current)
            // The committed far cap is at Z27. An opposed preview at Z−2 leaves this +Z extrusion without an end face.
            let start = try Feature.rectSketch(Point2(5, 3), Point2(7, 5), offset: 26)
            let capLimited = Feature.extrude(start.id, distance: 1, extent: .toFace, extraInputs: [.face(placedVersion, farCap)])
            try await append([start, capLimited], to: guideHistory)
            let guideDocument = try await openDocument(copyOf: guideHistory.current.package, geometry: service)
            defer { guideDocument.cancelOperations() }
            let before = guideDocument.part.package.manifest
            func checkGuides(at center: SIMD3<Double>, pointing normal: SIMD3<Double>,
                             file: StaticString = #filePath, line: UInt = #line) throws {
                let axes = guideDocument.circularAlignmentGuides
                XCTAssertEqual(axes.map(\.role), [.moving, .fixed], file: file, line: line)
                let shaftAxis = try XCTUnwrap(axes.first { $0.role == .moving }, file: file, line: line)
                let boreAxis = try XCTUnwrap(axes.first { $0.role == .fixed }, file: file, line: line)
                assertDistance(shaftAxis.center, center, accuracy: 1e-8, file: file, line: line)
                assertDistance(shaftAxis.normal, normal, accuracy: 1e-8, file: file, line: line)
                assertDistance(boreAxis.center, fixedCenter, accuracy: 1e-8, file: file, line: line)
                assertDistance(boreAxis.normal, fixedNormal, accuracy: 1e-8, file: file, line: line)
                XCTAssertEqual(shaftAxis.radius, 4, accuracy: 1e-8, file: file, line: line)
                XCTAssertEqual(boreAxis.radius, 5, accuracy: 1e-8, file: file, line: line)
            }

            guideDocument.editFeature(alignment.id)
            try checkGuides(at: movingCenter, pointing: movingNormal)
            await guideDocument.previewAndAssert()
            let committedCenter = fixedCenter + 3 * fixedNormal
            try checkGuides(at: committedCenter, pointing: fixedNormal)

            guideDocument.toggleAlignmentReferencePicking(.fixed)
            XCTAssertTrue(guideDocument.isPickingAlignmentReference(.fixed))
            try checkGuides(at: movingCenter, pointing: movingNormal)
            guideDocument.toggleAlignmentReferencePicking(.fixed)
            await guideDocument.waitUntilIdle()
            XCTAssertFalse(guideDocument.isPickingAlignmentReference(.fixed))
            try checkGuides(at: committedCenter, pointing: fixedNormal)

            await guideDocument.previewCommand { $0.alignmentNormalRelation = .opposed; $0.alignmentGap = "-4 mm" }
            XCTAssertTrue(guideDocument.canApplyPreview, guideDocument.error ?? "")
            let proposedCenter = fixedCenter - 4 * fixedNormal
            try checkGuides(at: proposedCenter, pointing: -fixedNormal)

            await guideDocument.previewCommand { $0.alignmentNormalRelation = .same; $0.alignmentGap = "100001 mm" }
            XCTAssertEqual(guideDocument.inputIssue?.fields, [.alignmentGap])
            XCTAssertFalse(guideDocument.canApplyPreview)
            try checkGuides(at: proposedCenter, pointing: -fixedNormal)

            await guideDocument.previewCommand { $0.alignmentNormalRelation = .opposed; $0.alignmentGap = "-4 mm" }
            guideDocument.applyPreview()
            XCTAssertTrue(try XCTUnwrap(guideDocument.confirmation).downstreamProblems.contains { $0.id == capLimited.id })
            try checkGuides(at: proposedCenter, pointing: -fixedNormal)
            guideDocument.setReviewView(.current)
            XCTAssertTrue(guideDocument.visibleGeometry.contains { $0.version == placedVersion })
            let currentShaft = try XCTUnwrap(guideDocument.visibleGeometry.first { $0.version == placedVersion })
            let currentRim = try await service.circularEdgePlane(currentShaft.scene.solid, key: movingRim)
            assertDistance(currentRim.center, committedCenter, accuracy: 1e-8)
            XCTAssertTrue(guideDocument.circularAlignmentGuides.isEmpty)
            guideDocument.setReviewView(.proposed)
            XCTAssertTrue(guideDocument.visibleGeometry.contains { $0.version == placedVersion })
            try checkGuides(at: proposedCenter, pointing: -fixedNormal)
            XCTAssertEqual(guideDocument.part.package.manifest, before)
        }
        var revised = history.current.package
        let newShift = SIMD3<Double>(7, -2, 4)
        let fixedIndex = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == fixedPose.id })
        revised.manifest.features[fixedIndex].parameters = .transform(.init(translation: SIMD3(4, 1, 2) + newShift))
        let alignmentIndex = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == alignment.id })
        revised.manifest.features[alignmentIndex].parameters = .transform(.init(faceAlignment: try .init(referenceKind: .circularEdge)))
        revised.manifest.setParameters(try parameters(offset: -2, degrees: -45))
        try history.commit(try await history.prepare(revised, editing: fixedPose.id))
        try await check(history.current, fixedShift: newShift, offset: -2, twist: -.pi / 4, same: false)
        history.undo()
        try await check(history.current, fixedShift: .zero, offset: 3, twist: .pi / 6, same: true)
        history.redo()
        let reopened = try await roundTrip(history, named: "Circular Edge Alignment.maccad")
        try await check(reopened, fixedShift: newShift, offset: -2, twist: -.pi / 4, same: false)
        let laterMove = try await add(.transform(.init(translation: SIMD3(500, 0, 0))),
                                      inputs: [.target(fixed.version)], name: "Move Fixture After Alignment", to: history)
        let laterFixed = BodyVersion(fixed.id, laterMove.id)
        do {
            let laterDocument = try await openDocument(copyOf: history.current.package, geometry: service)
            defer { laterDocument.cancelOperations() }
            laterDocument.editFeature(alignment.id)
            await laterDocument.previewAndAssert()
            XCTAssertTrue(laterDocument.visibleGeometry.contains { $0.version == laterFixed })
            XCTAssertEqual(laterDocument.circularAlignmentGuides.map(\.role), [.moving])
        }
        var missing = history.current.package
        missing.manifest.features[alignmentIndex].inputs[2] = .edge(fixed.version, "unavailable-rim")
        for index in missing.manifest.bodies.indices { missing.manifest.bodies[index].visible = false }
        let blocked = try await history.prepare(missing)
        XCTAssertEqual(blocked.result.blockedInput(for: alignment.id)?.fields, [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: alignment.id)?.featureID, fixedPose.id)
        XCTAssertEqual(blocked.result.states[support.id]?.title, "Blocked")

        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Hidden Fixture Rim.maccad")
        _ = try await NativePackage.save(blocked.result.package, to: file)
        let document = try await openDocument(at: file)
        XCTAssertTrue(document.visibleGeometry.isEmpty); XCTAssertEqual(document.part.active[fixed.id], laterFixed)
        document.editFeature(alignment.id)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        XCTAssertTrue(document.isPickingAlignmentReference(.fixed))
        XCTAssertEqual(Set(document.visibleGeometry.map(\.version)), [moving.version, fixed.version])
        XCTAssertTrue(document.canPickAlignmentReferenceInViewport(.moving))
        let choices = try XCTUnwrap(document.circularAlignmentPickEdges)
        XCTAssertEqual(Set(choices.map(\.body)), [fixed.version])
        XCTAssertTrue(choices.contains(.init(body: fixed.version, key: fixedRim)))
        XCTAssertTrue(document.canFitAlignmentChoices)
        document.orient(.top, animated: false)
        document.fitAlignmentChoices()
        assertDistance(document.camera.center, SIMD3(11, -1, 11), accuracy: 1e-9)
        let camera = document.camera, size = CGSize(width: 512, height: 512)
        let world = fixedCenter + newShift + SIMD3<Double>(5, 0, 0)
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(world - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        guard case .solid(let fixedPick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                       bodies: document.visibleGeometry, kind: .edge,
                                                                       persistentEdgesOnly: true, circularEdgesOnly: true,
                                                                       allowedEdges: choices)
        else { return XCTFail("The viewport did not pick the historical fixture rim.") }
        XCTAssertEqual(fixedPick.key, fixedRim)
        document.selectCurrent(fixedPick)
        await document.previewAndAssert()
        XCTAssertEqual(document.circularAlignmentGuides.map(\.role), [.moving])
        document.applyPreview()
        XCTAssertEqual(document.selectedRecord?.inputs, references)
        XCTAssertEqual(document.selectedRecord?.expressions, try capturedTestExpressions(expressions, in: document.part.package.manifest))
        XCTAssertEqual(document.part.active[shaftBody.id], placedVersion)
        XCTAssertEqual(document.part.active[fixed.id], laterFixed)
        assertValid(document.part, alignment.id, support.id, laterMove.id)
        document.undo()
        assertBlocked(document.part, feature: alignment.id, fields: [.support])
        document.redo()
        try await reopenSaved(document, in: directory, named: "Repaired Hidden Fixture Rim.maccad")
        assertValid(document.part, alignment.id, support.id, laterMove.id)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        let alignedRim = try XCTUnwrap(document.part.versions[placedVersion])
        let nose = try await service.circularEdgePlane(alignedRim.scene.solid, key: movingRim)
        assertDistance(nose.center, fixedCenter + newShift - 2 * fixedNormal, accuracy: 1e-8)
    }

    @MainActor func testMoveRotateModeRoundTripKeepsMovingBody() async throws {
        let service = geometry
        let (history, block, _) = try await makeStockHistory(size: Point2(12, 9), thickness: 8, geometry: service)
        let profile = try await add(Feature.sketch(.circle(center: Point2(35, 0), radius: 4, positioned: true)), to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 12, name: "Alignment Shaft"), to: history)
        let cylinder = try bodyFor(extrusion.id, in: history)
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid))),
                                    inputs: [.target(cylinder.version)], name: "Shaft Copies", to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(copies.count, 2)
        let anotherShaft = try XCTUnwrap(copies.last)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let before = document.part, baseline = before.package.manifest

        document.selectCurrent(nil)
        XCTAssertTrue(document.focusedBodies.isEmpty)
        document.beginAlignment(.circularEdges)
        XCTAssertEqual(document.command?.transformMode, .circularEdges)
        XCTAssertEqual(document.command?.target, cylinder.version)
        let mesh = try XCTUnwrap(before.versions[cylinder.version]).scene.mesh
        let rim = try XCTUnwrap(mesh.circularEdges.compactMap { mesh.edgeReferences[$0.key] }.first)
        document.setAlignmentReference(rim, on: cylinder.version, role: .moving)
        XCTAssertNotNil(document.command?.alignmentMovingReference)
        document.toggleAlignmentReferencePicking(.fixed)
        XCTAssertTrue(document.isPickingAlignmentReference(.fixed))
        document.setTransformMode(.axes)
        XCTAssertFalse(document.isPickingAlignmentReference(.fixed))
        XCTAssertNil(document.command?.alignmentMovingReference)
        XCTAssertEqual(document.command?.target, cylinder.version)
        document.cancelCommand()

        document.selectBody(anotherShaft.id)
        document.beginAlignment(.circularEdges)
        XCTAssertEqual(document.command?.target, anotherShaft.version)
        document.cancelCommand()

        document.selectBody(block.id)
        document.beginAlignment(.circularEdges)
        XCTAssertEqual(document.command?.target, block.version)
        XCTAssertFalse(document.canPickAlignmentReferenceInViewport(.moving))
        document.cancelCommand()

        document.selectFeature(pattern.id)
        XCTAssertEqual(Set(document.focusedBodies.map(\.id)), Set(copies.map(\.id)))
        document.beginAlignment(.circularEdges)
        XCTAssertEqual(document.command?.transformMode, .circularEdges); XCTAssertNil(document.command?.target)
        document.cancelCommand()

        document.selectBody(block.id)
        await document.beginCommandAndWait(.transform)
        let move = try XCTUnwrap(document.command?.id), movedVersion = BodyVersion(block.id, move)
        let shift = SIMD3<Double>(5, 0, 0)
        func checkMoved(_ part: PartEvaluation, file: StaticString = #filePath, line: UInt = #line) throws {
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == move }, file: file, line: line)
            XCTAssertEqual(record.inputs, [.target(block.version)], file: file, line: line)
            XCTAssertEqual(part.active[block.id], movedVersion, file: file, line: line)
            let moved = try XCTUnwrap(part.versions[movedVersion], file: file, line: line)
            assertBoundsDistance(moved.scene.properties, min: block.scene.properties.minimum + shift, max: block.scene.properties.maximum + shift, accuracy: 1e-8, file: file, line: line)
            for shaft in [cylinder] + copies {
                XCTAssertEqual(part.active[shaft.id], shaft.version, file: file, line: line)
                let original = try XCTUnwrap(before.versions[shaft.version], file: file, line: line)
                XCTAssertTrue(part.versions[shaft.version]?.scene.solid === original.scene.solid, file: file, line: line)
            }
        }

        await document.previewCommand { $0.translation[0] = "5 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Move / Rotate preview.")
        let originalPreview = try XCTUnwrap(document.preview?.result)
        try checkMoved(originalPreview)
        document.setTransformMode(.circularEdges)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.target, block.version); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.preview?.result.versions[movedVersion]?.scene.solid === originalPreview.versions[movedVersion]?.scene.solid)

        document.setTransformMode(.axes)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.target, block.version)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the restored Move / Rotate preview.")
        XCTAssertEqual(document.part.package.manifest, baseline)
        try checkMoved(XCTUnwrap(document.preview?.result))
        document.applyPreview()
        try checkMoved(document.part)
    }

    @MainActor func testMoveScrubKeepsExactOffsetsThroughPreviewApplyAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 8)
        let original = RigidTransform(rotation: SIMD3(0.000000003, -0.000000007, 0.1234567891),
                                      translation: SIMD3(0.000499, -0.000249, 1.234567891))
        let move = try await add(.transform(original), inputs: [.target(stock.version)], to: history)
        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let directory = try temporaryFolder(), url = directory.appendingPathComponent("Precision Move.maccad")
        try await NativePackage.save(package, to: url)
        let document = try await openDocument(at: url, recoveryRoot: directory, assertNoError: false)
        func parameters(in manifest: PartManifest) throws -> RigidTransform {
            guard case .transform(let transform) = try XCTUnwrap(manifest.features.first { $0.id == move.id }).parameters else {
                throw GeometryFailure(.invalidShape, "Expected a Move / Rotate feature.")
            }
            return transform
        }
        document.editFeature(move.id)
        let editor = try XCTUnwrap(document.command)
        XCTAssertEqual(try Dimensions.length(editor.translation[0], unit: .m), 0)
        let initialX = try editor.dimensionValue(.translation(0), unit: .m)
        XCTAssertEqual(initialX.bitPattern, original.translation.x.bitPattern)
        await document.previewAndWait()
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
        await document.waitUntilIdle()
        let edited = try XCTUnwrap(document.command)
        XCTAssertEqual(try Dimensions.length(edited.translation[0], unit: .m), 1)
        let candidate = try XCTUnwrap(document.preview)
        var expected = original
        expected.translation.x = distance
        XCTAssertEqual(try parameters(in: candidate.result.package.manifest), expected)
        XCTAssertEqual(try parameters(in: document.part.package.manifest), original)
        document.applyPreview()
        XCTAssertEqual(try parameters(in: document.part.package.manifest), expected)
        XCTAssertEqual(document.part.bodies.first?.id, stock.id); XCTAssertEqual(document.unit, .m)
        await document.saveAndAssert(to: url)
        let reopened = try await NativePackage.open(url)
        XCTAssertEqual(reopened.manifest.displayLengthUnit, .m)
        XCTAssertEqual(try parameters(in: reopened.manifest).translation.x.bitPattern, distance.bitPattern)
    }

    func testWideSketchLengthAndDistanceScrubByOneMillimeter() throws {
        let line = SketchEntity(.line(Point2(-60_000, 0), Point2(60_000, 0)), construction: true)
        let start = SketchRef(line.id, .start), end = SketchRef(line.id, .end), solver = SketchSolver()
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
                let solved = try solver.solve(edited), a = try XCTUnwrap(solved.sketch.point(start))
                let b = try XCTUnwrap(solved.sketch.point(end))
                XCTAssertEqual(simd_distance(a, b), amount, accuracy: 1e-5)
            }
        }
        XCTAssertEqual(SketchConstraint.Kind.radius.scrubBounds, 0.001...100_000)
        XCTAssertEqual(SketchConstraint.Kind.angle.scrubBounds, 1e-6...(2 * .pi - 1e-6))
    }

    func testScrubbedDimensionsKeepExactHolePatternAndSweepValues() throws {
        let unit = LengthUnit.m, target = BodyVersion(CADID(), CADID())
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
        XCTAssertEqual(drilled.center, original.center); XCTAssertEqual(drilled.depth, original.depth)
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

    func testDimensionScrubReversesCoarseAndFineStepsAtTheLimit() throws {
        let original = 9.123456789, bounds = 1...10.0
        var drag = DimensionDrag(value: original)
        func move(_ detents: Double, _ modifiers: NSEvent.ModifierFlags) -> Double? {
            drag.update(distance: detents * DimensionDrag.detent, step: 1, bounds: bounds, integral: false, modifiers: modifiers)
        }
        XCTAssertEqual(move(1, [.option]), original + 0.1); XCTAssertEqual(move(2, [.shift]), 10)
        XCTAssertEqual(move(1, [.shift]), original + 0.1)
        XCTAssertEqual(try XCTUnwrap(move(0, [.option])).bitPattern, original.bitPattern)
    }

    @MainActor func testLinkedDraftAngleScrubReturnsToItsFormulaAfterHittingEitherLimit() async throws {
        for direction in [-1.0, 1.0] {
            let history = makeHistory()
            let sketch = try await add(Feature.rectSketch(.zero, Point2(60, 40)), to: history)
            let initialDegrees = direction * 28, initialAngle = initialDegrees * .pi / 180
            try await setParameters([DocumentParameter(name: "wall_angle", kind: .angle,
                                                        formula: .init("\(Int(initialDegrees)) deg", unit: .mm))], in: history)
            let expression = try ParameterFormula("wall_angle", unit: .mm)
            let feature = try await add(.extrude(.init(distance: 8, draftAngle: initialAngle)), inputs: [.profile(sketch.id)],
                                        name: "Tapered Blank", expressions: [.init(field: .extrudeDraftAngle, formula: expression)], to: history)
            let document = try await openDocument(copyOf: history.current.package)
            defer { document.cancelOperations() }
            let original = document.part.package.manifest, stock = try document.firstBody()
            document.editFeature(feature.id)
            let command = try XCTUnwrap(document.command)
            let input = try XCTUnwrap(document.numericInput(.extrudeDraftAngle, for: command))
            let draggedValue = try XCTUnwrap(input.value(in: command, unit: document.unit))
            var drag = DimensionDrag(value: draggedValue)

            func update(_ detents: Double, expectedDegrees: Double) async throws -> Feature {
                let position = direction * detents * DimensionDrag.detent
                let next = try XCTUnwrap(drag.update(distance: position, step: input.step, bounds: input.bounds(at: draggedValue),
                                                     integral: false, modifiers: []))
                XCTAssertEqual(next * 180 / .pi, direction * expectedDegrees, accuracy: 1e-10)
                document.scrubCommand(input, to: next, gesture: drag.gesture)
                await document.waitUntilIdle()
                XCTAssertTrue(document.canApplyPreview, document.error ?? "")
                XCTAssertEqual(document.part.package.manifest, original)
                let preview = try XCTUnwrap(document.preview?.result.package.manifest.features.first { $0.id == feature.id })
                guard case .extrude(let parameters) = preview.parameters else {
                    throw GeometryFailure(.invalidShape, "Expected a tapered extrusion preview.")
                }
                XCTAssertEqual(try XCTUnwrap(parameters.draftAngle) * 180 / .pi, direction * expectedDegrees, accuracy: 1e-10)
                return preview
            }

            let limited = try await update(8, expectedDegrees: 30)
            let originalExpression = try capturedTestExpressions([.init(field: .extrudeDraftAngle, formula: expression)], in: original)
            XCTAssertNotEqual(limited.expressions, originalExpression)
            XCTAssertNil(drag.update(distance: direction * 4 * DimensionDrag.detent, step: input.step,
                                     bounds: input.bounds(at: draggedValue), integral: false, modifiers: []))
            _ = try await update(1, expectedDegrees: 29)
            let restored = try await update(0, expectedDegrees: 28)
            XCTAssertEqual(restored.expressions, originalExpression)
            let previewBody = try document.firstPreviewBody()
            XCTAssertEqual(previewBody.id, stock.id)
            XCTAssertEqual(previewBody.scene.properties.volume, stock.scene.properties.volume, accuracy: 1e-7)
        }
    }

}

final class PhaseThreeTests: XCTestCase {
    @MainActor func testLinkedSolidScrubKeepsOneAdjustmentAndReplaysThroughReopen() async throws {
        let history = makeHistory(), profile = try await add(Feature.rectSketch(.zero, Point2(20, 10)), to: history)
        func height(_ text: String) throws -> DocumentParameter {
            try .init(name: "nominal_height", kind: .length, formula: .init(text, unit: .mm))
        }
        try await setParameters([height("16 mm")], in: history)
        let source = try ParameterFormula("nominal_height / 2 + 1", unit: .cm)
        let adjusted = try ParameterFormula("nominal_height / 2 + 1 + 3 mm", unit: .cm)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 18,
                                                     expressions: [.init(field: .amount, formula: source)]), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        let original = document.part.package.manifest, body = try document.firstBody()
        XCTAssertEqual(document.unit, .mm)
        document.editFeature(extrusion.id)
        let command = try XCTUnwrap(document.command)
        let input = try XCTUnwrap(document.numericInput(.amount, for: command))
        let gesture = UUID()

        func scrub(_ value: Double, gesture: UUID) async {
            document.scrubCommand(input, to: value, gesture: gesture)
            await document.waitUntilIdle()
        }
        func checkPreview(_ depth: Double, _ formula: ParameterFormula, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertTrue(document.canApplyPreview, document.error ?? "", file: file, line: line)
            let record = try XCTUnwrap(document.preview?.result.package.manifest.features.first { $0.id == extrusion.id }, file: file, line: line)
            XCTAssertEqual(record.expressions, try capturedTestExpressions([.init(field: .amount, formula: formula)], in: document.part.package.manifest), file: file, line: line)
            XCTAssertEqual(try document.firstPreviewBody().scene.properties.maximum.z, depth, accuracy: 1e-7, file: file, line: line)
        }
        await scrub(19, gesture: gesture)
        try checkPreview(19, ParameterFormula("nominal_height / 2 + 1 + 1 mm", unit: .cm))
        await scrub(21, gesture: gesture)
        try checkPreview(21, adjusted)
        await scrub(18, gesture: gesture)
        try checkPreview(18, source)
        XCTAssertEqual(document.command?.amount, source.localized())

        await scrub(21, gesture: gesture)
        await scrub(0, gesture: gesture)
        XCTAssertEqual(document.inputIssue?.fields, [.amount]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.maximum.z, 21, accuracy: 1e-7)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, original)
        document.cancelCommand()
        XCTAssertNil(document.preview); XCTAssertNil(document.command)
        XCTAssertEqual(document.part.package.manifest, original)

        document.editFeature(extrusion.id)
        let nextGesture = UUID()
        await scrub(20, gesture: nextGesture)
        await scrub(21, gesture: nextGesture)
        try checkPreview(21, adjusted)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        let committed = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == extrusion.id })
        XCTAssertEqual(committed.expressions, try capturedTestExpressions([.init(field: .amount, formula: adjusted)], in: document.part.package.manifest))
        XCTAssertEqual(try document.firstBody().id, body.id)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == extrusion.id }?.expressions,
                       try capturedTestExpressions([.init(field: .amount, formula: source)], in: document.part.package.manifest))
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 18, accuracy: 1e-7)
        document.redo()
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 21, accuracy: 1e-7)

        let (reopened, _) = try await saveAndReopenDocument(document, named: "Scrubbed Extrusion.maccad")
        var edited = reopened.part.package.manifest
        edited.setParameters(try [height("20 mm")])
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(edited)
        XCTAssertTrue(reopened.canApplyParameterPreview(edited), reopened.error ?? "")
        reopened.applyParameterPreview(edited)
        let replayed = try reopened.firstBody()
        XCTAssertEqual(replayed.id, body.id); XCTAssertEqual(replayed.scene.properties.maximum.z, 23, accuracy: 1e-7)
        XCTAssertEqual(reopened.part.package.manifest.features.first { $0.id == extrusion.id }?.expressions,
                       try capturedTestExpressions([.init(field: .amount, formula: adjusted)], in: reopened.part.package.manifest))
    }

    @MainActor func testLinkedHoleScrubKeepsDiameterAndWholePatternCountAssociative() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        func parameters(diameter: String, columns: String) throws -> [DocumentParameter] {
            try [.init(name: "bore_size", kind: .length, formula: .init(diameter, unit: .mm)),
                 .init(name: "pattern_columns", kind: .number, formula: .init(columns, unit: .mm))]
        }
        try await setParameters(parameters(diameter: "3 mm", columns: "2"), in: history)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 10, rowSpacing: 0))
        let hole = try HoleParameters(frame: top.frame, center: Point2(12, 20), diameter: 4, depth: .throughAll, pattern: pattern)
        let (body, feature) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                               expressions: [.init(field: .diameter, formula: .init("bore_size + (1 / 10)", unit: .cm)),
                                                             .init(field: .columns, formula: .init("pattern_columns", unit: .mm))],
                                               to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.editFeature(feature.id)
        let command = try XCTUnwrap(document.command)
        let diameter = try XCTUnwrap(document.numericInput(.diameter, for: command))
        let columns = try XCTUnwrap(document.numericInput(.columns, for: command))
        let diameterGesture = UUID()
        document.scrubCommand(diameter, to: 5, gesture: diameterGesture)
        await document.waitUntilIdle()
        document.scrubCommand(diameter, to: 6, gesture: diameterGesture)
        await document.waitUntilIdle()
        let countGesture = UUID()
        document.scrubCommand(columns, to: 3, gesture: countGesture)
        await document.waitUntilIdle()
        document.scrubCommand(columns, to: 4, gesture: countGesture)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()

        let adjustedDiameter = try ParameterFormula("bore_size + (1 / 10) + 2 mm", unit: .cm)
        let adjustedColumns = try ParameterFormula("pattern_columns + 2", unit: .mm)
        func check(_ document: SceneDocument, diameter: Double, columns: Int) throws {
            let record = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == feature.id })
            XCTAssertEqual(record.expressions.first { $0.field == .diameter }?.formula, try adjustedDiameter.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
            XCTAssertEqual(record.expressions.first { $0.field == .columns }?.formula, try adjustedColumns.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
            assertValid(document.part, feature.id)
            let result = try document.firstBody()
            XCTAssertEqual(result.id, body.id)
            let removed = Double(columns) * .pi * pow(diameter / 2, 2) * 10
            XCTAssertEqual(result.scene.properties.volume, 24_000 - removed, accuracy: 1e-6)
        }
        try check(document, diameter: 6, columns: 4)
        var edited = document.part.package.manifest
        edited.setParameters(try parameters(diameter: "5 mm", columns: "3"))
        document.beginParameterEditing()
        await document.previewParametersAndWait(edited)
        XCTAssertTrue(document.canApplyParameterPreview(edited), document.error ?? "")
        document.applyParameterPreview(edited)
        try check(document, diameter: 8, columns: 5)
    }

    @MainActor func testApplyingAnUnchangedModelPreviewPreservesTheRevisionAndRedo() async throws {
        let history = makeHistory(), profile = try await add(Feature.rectSketch(.zero, Point2(20, 10)), to: history)
        let nominal = try DocumentParameter(name: "plate_height", kind: .length, formula: .init("8 mm", unit: .mm))
        try await setParameters([nominal], in: history)
        let expression = try FeatureExpression(field: .amount, formula: .init("plate_height", unit: .mm))
        let extrusion = try await add(Feature.extrude(profile.id, distance: 8, name: "Linked Extrusion", expressions: [expression]),
                                      to: history)
        let document = try await saveAndOpenDocument(history, named: "Unchanged Preview.maccad")
        defer { document.cancelOperations() }
        let original = document.part.package.manifest, originalBody = try document.firstBody()

        document.editFeature(extrusion.id)
        await document.applyAndWait()
        XCTAssertNil(document.command); XCTAssertEqual(document.selectedFeature, extrusion.id)
        XCTAssertEqual(document.part.package.manifest.revision, original.revision); XCTAssertFalse(document.dirty)
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(try document.firstBody().scene.solid === originalBody.scene.solid)

        document.editFeature(extrusion.id)
        let input = try XCTUnwrap(document.numericInput(.amount, for: XCTUnwrap(document.command)))
        document.scrubCommand(input, to: 11, gesture: UUID())
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 11, accuracy: 1e-7)
        document.undo()
        let afterUndo = document.part.package.manifest
        XCTAssertTrue(document.canRedo); XCTAssertFalse(document.canUndo)

        document.editFeature(extrusion.id)
        let gesture = UUID()
        document.scrubCommand(input, to: 9, gesture: gesture)
        await document.waitUntilIdle()
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.maximum.z, 9, accuracy: 1e-7)
        document.scrubCommand(input, to: 8, gesture: gesture)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview); XCTAssertEqual(document.preview?.result.package.manifest, afterUndo)
        document.applyPreview()
        XCTAssertNil(document.command); XCTAssertEqual(document.part.package.manifest.revision, afterUndo.revision)
        XCTAssertFalse(document.canUndo); XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.revision, afterUndo.revision + 1)
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.z, 11, accuracy: 1e-7)
        let edited = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == extrusion.id })
        XCTAssertEqual(edited.expressions, try capturedTestExpressions([.init(field: .amount, formula: try .init("plate_height + 3 mm", unit: .mm))], in: document.part.package.manifest))
    }

    @MainActor func testLivePreviewCoalescesDraftsAndCannotApplyAnObsoleteSolid() async throws {
        let directory = try temporaryFolder()
        let (history, _, extrusion) = try await makeStockHistory(size: Point2(10, 10), thickness: 8)
        let committed = history.current.package.manifest
        let destination = directory.appendingPathComponent("Live Preview.maccad")
        try await NativePackage.save(history.current.package, to: destination)
        let entered = expectation(description: "The first scrub sample reaches OCCT"), release = DispatchSemaphore(value: 0)
        let reversing = expectation(description: "The reversing scrub reaches OCCT"), resume = DispatchSemaphore(value: 0)
        defer { release.signal(); resume.signal() }
        let calls = OSAllocatedUnfairLock(initialState: Optional<Int>.none)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let index = calls.withLock { value -> Int? in
                guard let count = value else { return nil }
                value = count + 1
                return count
            }
            if index == 0 { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
            if index == 6 { reversing.fulfill(); _ = resume.wait(timeout: .now() + 10) }
        })
        let document = try await openDocument(at: destination, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.editFeature(extrusion.id)
        await document.previewAndAssert()
        calls.withLock { $0 = 0 }
        document.changeCommand(livePreview: true) { $0.amount = "9" }
        await fulfillment(of: [entered], timeout: 4)
        for amount in ["10", "11", "12"] { document.changeCommand(livePreview: true) { $0.amount = amount } }
        XCTAssertTrue(document.isPreviewing); XCTAssertEqual(document.command?.amount, "12")
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 8, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)
        await document.saveAndAssert(to: destination)
        let onDisk = try await NativePackage.open(destination)
        XCTAssertEqual(onDisk.manifest, committed)
        release.signal()
        await document.waitUntilIdle()
        // Each of the two evaluated drafts runs one sweep, one property check
        // and one tessellation. The middle drafts never enter the kernel.
        XCTAssertEqual(calls.withLock { $0 }, 6)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 12, accuracy: 1e-6)
        document.changeCommand(livePreview: true) { $0.amount = "0" }
        await document.waitUntilIdle()
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.maximum.z, 12, accuracy: 1e-6)
        XCTAssertEqual(calls.withLock { $0 }, 6, "Invalid input must be rejected before scheduling an OCCT job.")
        XCTAssertNotNil(document.error); XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)
        document.changeCommand(livePreview: true) { $0.amount = "13" }
        await fulfillment(of: [reversing], timeout: 4)
        document.changeCommand(livePreview: true) { $0.amount = "14" }
        document.changeCommand(livePreview: true) { $0.amount = "13" }
        XCTAssertFalse(document.canApplyPreview)
        resume.signal()
        await document.waitUntilIdle()
        XCTAssertEqual(calls.withLock { $0 }, 9, "Returning to the in-flight depth should use just one sweep, property query and mesh.")
        XCTAssertTrue(document.canApplyPreview); XCTAssertNil(document.inputIssue)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.maximum.z, 13, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.maximum.z, 8, accuracy: 1e-6)
    }

    @MainActor func testKernelRejectedPreviewRetainsTheLastGoodSolidWithoutEnablingApply() async throws {
        let (history, _, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 8)
        let entered = expectation(description: "The intermediate move reaches the geometry worker")
        let latestEntered = expectation(description: "The newest move reaches the geometry worker")
        let release = DispatchSemaphore(value: 0), releaseLatest = DispatchSemaphore(value: 0)
        defer { release.signal(); releaseLatest.signal() }
        let calls = OSAllocatedUnfairLock(initialState: Optional<Int>.none)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let index = calls.withLock { count -> Int? in
                guard let index = count else { return nil }
                count = index + 1
                return index
            }
            if index == 0 {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            } else if index == 3 {
                // OCCT has finished the intermediate transform, properties, and mesh.
                latestEntered.fulfill()
                _ = releaseLatest.wait(timeout: .now() + 10)
            }
        })
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        let committed = document.part.package.manifest
        document.beginCommand(.transform)
        await document.previewCommand { $0.translation[0] = "5 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected Move / Rotate to preview.")
        let previous = try document.firstPreviewBody()
        XCTAssertEqual(previous.scene.properties.minimum.x, 5, accuracy: 1e-6)
        calls.withLock { $0 = 0 }
        document.changeCommand(livePreview: true) { $0.translation[0] = "6 mm" }
        await fulfillment(of: [entered], timeout: 4)
        document.changeCommand(livePreview: true) { $0.translation[0] = "99999 mm" }
        XCTAssertTrue(document.isPreviewing); XCTAssertFalse(document.canApplyPreview)
        release.signal()
        await fulfillment(of: [latestEntered], timeout: 4)
        let transient = try document.firstPreviewBody()
        XCTAssertEqual(transient.scene.properties.minimum.x, 6, accuracy: 1e-6)
        XCTAssertFalse(document.canApplyPreview)
        releaseLatest.signal()
        await document.waitUntilIdle()
        let rejected = try XCTUnwrap(document.inputIssue)
        XCTAssertNotNil(document.error)
        XCTAssertTrue(rejected.fields.isEmpty, "The resulting solid exceeds the envelope without a uniquely offending field.")
        XCTAssertEqual(document.command?.translation[0], "99999 mm")
        XCTAssertTrue(document.displayPart.bodies.first?.scene.solid === previous.scene.solid,
                      "A superseded calculation must never replace the last accepted preview.")
        XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)
        await document.changeAndWait { $0.translation[0] = "7 mm" }
        XCTAssertNil(document.inputIssue)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the corrected preview.")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.minimum.x, 0, accuracy: 1e-6)
    }

    @MainActor func testCanceledPreviewStaysOutOfTheReplacementCommandAndOtherDocument() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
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
            if first { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        let peer = try makeDocument(geometry: service, recoveryRoot: directory)
        await document.openPart(source).value
        await peer.openPart(peerFile).value
        let formerID = document.part.package.manifest.documentId, baseline = peer.part.package.manifest.revision
        calls.withLock { $0 = 0 }
        document.beginCommand(.transform)
        document.changeCommand(livePreview: true) { $0.translation[0] = "90" }
        await fulfillment(of: [entered], timeout: 4)
        document.cancelEditing()
        XCTAssertFalse(document.editing); XCTAssertNil(document.preview)
        XCTAssertTrue(service.isWorkerBusy)
        document.beginCommand(.transform)
        document.changeCommand(livePreview: true) { $0.translation[0] = "7" }
        peer.setUnits(.inch)
        await peer.waitUntilIdle()
        XCTAssertEqual(peer.part.package.manifest.revision, baseline + 1)
        XCTAssertTrue(service.isWorkerBusy, "Metadata-only work should complete while the canceled job is still running.")
        let copy = directory.appendingPathComponent("Rebound.maccad")
        await document.saveAndAssert(to: copy, asCopy: true)
        XCTAssertNotEqual(document.part.package.manifest.documentId, formerID)
        XCTAssertFalse(document.canApplyPreview)
        release.signal()
        await document.waitUntilIdle()
        XCTAssertEqual(calls.withLock { $0 }, 4)
        XCTAssertEqual(document.preview?.result.package.manifest.documentId, document.part.package.manifest.documentId)
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.minimum.x, 7, accuracy: 1e-6)
        XCTAssertEqual(try firstBody(in: peer.part).scene.properties.minimum.x, 0, accuracy: 1e-6)
        peer.undo()
        XCTAssertEqual(peer.unit, .mm)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.minimum.x, 7, accuracy: 1e-6)
    }

    func testStagedFailureAndFileLimits() async throws {
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Stable.maccad")
        let initial = PartPackage(manifest: PartManifest(occt: geometry.version))
        let observed = try await NativePackage.save(initial, to: file)
        var edited = initial
        edited.manifest.revision = 1
        do {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(observed)) { stage in
                if stage == .beforeReplacement { throw POSIXError(.ENOSPC) }
            }
            XCTFail("The injected pre-replacement error must propagate.")
        } catch let error as POSIXError { XCTAssertEqual(error.code, .ENOSPC) }
        let preserved = try await NativePackage.load(file)
        XCTAssertEqual(preserved.generation, observed); XCTAssertEqual(preserved.package.manifest, initial.manifest)
        let allocated = try FileHandle(forWritingTo: file.appendingPathComponent("manifest.json"))
        try allocated.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try allocated.close()
        do {
            _ = try await NativePackage.open(file)
            XCTFail("An oversized manifest must be rejected before parsing.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("32 MiB")) }
        let cube = try await geometry.box(width: 1, depth: 1, height: 1)
        let payload = try await geometry.encodeBRep(cube)
        let body = CADID(), record = ImportedPart(bodyId: body, partKey: "stock", payload: CADID())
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

    @MainActor func testBodyDensityIsUndoableAndNewCopiesKeepIndependentValuesOnReplay() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(12, 8), thickness: 6)
        let revision = history.current.package.manifest.revision
        XCTAssertThrowsError(try history.setBodyDensity(.nan, for: [stock.id]))
        XCTAssertFalse(try history.setBodyDensity(2700, for: [stock.id, CADID()]))
        XCTAssertEqual(history.current.package.manifest.revision, revision)
        XCTAssertTrue(try history.setBodyDensity(2700, for: [stock.id]))
        XCTAssertFalse(try history.setBodyDensity(2700, for: [stock.id]))
        XCTAssertEqual(history.current.package.manifest.revision, revision + 1)
        XCTAssertTrue(history.current.versions[stock.version]?.scene.solid === stock.scene.solid)
        let grid = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 25, rowSpacing: 0))
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: grid)),
                                    inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(pattern.id, in: history)
        func density(_ id: CADID, in result: PartEvaluation) -> Double? {
            result.package.manifest.bodies.first { $0.id == id }?.densityKgM3
        }
        XCTAssertEqual(density(copy.id, in: history.current), 2700)
        XCTAssertTrue(try history.setBodyDensity(7800, for: [copy.id]))
        XCTAssertTrue(try history.setBodyDensity(nil, for: [stock.id, copy.id]))
        XCTAssertTrue(history.current.package.manifest.bodies.allSatisfy { $0.densityKgM3 == nil })
        history.undo()
        XCTAssertTrue(try history.setBodyAppearance(.copper, for: [stock.id, copy.id]))
        try await editFeature(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 9)) }
        let replayed = try await roundTrip(history)
        XCTAssertEqual(density(stock.id, in: replayed), 2700); XCTAssertEqual(density(copy.id, in: replayed), 7800)
    }

    func testBodyDensityRejectsInvalidRecords() throws {
        let record = BodyRecord(id: CADID(), name: "Stock"), encoder = JSONEncoder()
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(record)) as? [String: Any])
        for invalid in [0, -1, NSNull(), true, "2700"] as [Any] {
            wire["densityKgM3"] = invalid
            let data = try JSONSerialization.data(withJSONObject: wire)
            XCTAssertThrowsError(try JSONDecoder().decode(BodyRecord.self, from: data))
        }
    }

    func testBodyAppearanceWireIsOptionalAndStrict() throws {
        let record = BodyRecord(id: CADID(), name: "Stock", visible: false)
        let encoder = JSONEncoder(), decoder = JSONDecoder(), oldData = try encoder.encode(record)
        let oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertEqual(Set(oldWire.keys), ["id", "name", "visible"])
        XCTAssertEqual(try decoder.decode(BodyRecord.self, from: oldData), record)
        for preset in BodyAppearancePreset.allCases where preset != .default {
            var finished = record
            finished.appearance = preset
            let data = try encoder.encode(finished)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(wire["appearance"] as? String, preset.rawValue)
            XCTAssertEqual(try decoder.decode(BodyRecord.self, from: data), finished)
        }
        let finish = try BodyFinish(hex: "#ff0080", metallic: 0, roughness: 1)
        for pattern in BodyFinish.Texture.allCases {
            let custom = try BodyFinish(hex: "#ff0080", metallic: 0, roughness: 1, texture: pattern, grainScale: 2)
            XCTAssertEqual(try decoder.decode(BodyFinish.self, from: encoder.encode(custom)), custom)
        }
        XCTAssertThrowsError(try BodyFinish(hex: "#ff0080", metallic: 0, roughness: 1, grainScale: 2))
        XCTAssertThrowsError(try BodyFinish(hex: "#ff0080", metallic: 0, roughness: 1, texture: .turned, grainScale: 0))
        XCTAssertEqual(finish.hex, "#FF0080"); XCTAssertEqual(finish.rgb, SIMD3<Float>(1, 0, 128.0 / 255))
        XCTAssertThrowsError(try BodyFinish(hex: "#FF0080", metallic: .nan, roughness: 1))
        for invalid in ["chrome", "Steel", "custom", 2, NSNull(),
                        ["hex": "#12345g", "metallic": 1, "roughness": 0.1],
                        ["hex": "#ABCDE0", "metallic": 1, "roughness": 0],
                        ["hex": "#ABCDE0", "metallic": -1, "roughness": 1],
                        ["hex": "#ABCDE0", "metallic": 0.5, "roughness": 0.6, "extra": true]] as [Any] {
            var wire = oldWire
            wire["appearance"] = invalid
            let data = try JSONSerialization.data(withJSONObject: wire)
            XCTAssertThrowsError(try decoder.decode(BodyRecord.self, from: data))
        }
    }

    @MainActor func testBodyAppearanceHistoryReusesGeometryAndSurvivesReplay() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let color = [0.2, 0.4, 0.8, 1.0], box = try await geometry.box(width: 4, depth: 6, height: 10)
        let (importedVersion, _) = try await addImportedBody(box, name: "Colored Import", rgba: color, to: history)
        let before = history.current, revision = before.package.manifest.revision
        let originalStock = try XCTUnwrap(before.versions[stock.version])
        let originalImport = try XCTUnwrap(before.versions[importedVersion])
        func appearance(of id: CADID, in evaluation: PartEvaluation) -> BodyAppearancePreset? {
            evaluation.package.manifest.bodies.first(where: { $0.id == id })?.appearance
        }

        XCTAssertFalse(try history.setBodyAppearance(.steel, for: CADID()))
        XCTAssertFalse(try history.setBodyAppearance(.default, for: stock.id))
        XCTAssertEqual(history.current.package.manifest.revision, revision)
        XCTAssertTrue(try history.setBodyAppearance(.steel, for: stock.id))
        XCTAssertFalse(try history.setBodyAppearance(.steel, for: stock.id))
        XCTAssertEqual(history.current.package.manifest.revision, revision + 1)
        XCTAssertEqual(history.current.package.manifest.features, before.package.manifest.features)
        let finishedStock = try XCTUnwrap(history.current.versions[stock.version])
        XCTAssertTrue(finishedStock.scene.solid === originalStock.scene.solid)
        XCTAssertEqual(finishedStock.scene.mesh.id, originalStock.scene.mesh.id)
        XCTAssertEqual(finishedStock.scene.properties.volume, originalStock.scene.properties.volume)
        XCTAssertEqual(appearance(of: originalImport.id, in: history.current), .default)
        history.undo()
        XCTAssertEqual(appearance(of: stock.id, in: history.current), .default)
        history.redo()
        XCTAssertEqual(appearance(of: stock.id, in: history.current), .steel)

        let custom = BodyAppearancePreset.custom(try BodyFinish(hex: "#2299BE", metallic: 0.61, roughness: 0.23))
        XCTAssertTrue(try history.setBodyAppearance(custom, for: originalImport.id))
        XCTAssertEqual(history.current.versions[importedVersion]?.rgba, color)
        XCTAssertTrue(history.current.versions[importedVersion]?.scene.solid === originalImport.scene.solid)
        try await editFeature(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 12)) }
        let replayed = try await roundTrip(history)
        XCTAssertEqual(replayed.active[stock.id], stock.version)
        XCTAssertEqual(replayed.versions[stock.version]?.scene.properties.maximum.z, 12)
        XCTAssertEqual(appearance(of: stock.id, in: replayed), .steel)
        XCTAssertEqual(appearance(of: originalImport.id, in: replayed), custom)
        XCTAssertEqual(replayed.versions[importedVersion]?.rgba, color)
        XCTAssertTrue(try history.setBodyAppearance(.default, for: originalImport.id))
        XCTAssertEqual(appearance(of: originalImport.id, in: history.current), .default)
        XCTAssertEqual(history.current.versions[importedVersion]?.rgba, color)
    }

    @MainActor func testBodyIsolationPreservesSavedVisibilityAndExportScope() async throws {
        let directory = try temporaryFolder(), input = directory.appendingPathComponent("Isolation Source.step")
        let box = try await geometry.box(width: 3, depth: 4, height: 5)
        let distant = try await geometry.transform(box, by: .init(translation: SIMD3(40, 0, 0)))
        let hidden = try await geometry.transform(box, by: .init(translation: SIMD3(90, 0, 0)))
        try await geometry.writeSTEP([.init(solid: box, name: "Local"), .init(solid: distant, name: "Distant"),
                                     .init(solid: hidden, name: "Saved hidden")], to: input)
        let document = try await openSTEPDocument(at: input, recoveryRoot: directory)
        var package = document.part.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.name == "Saved hidden" })
        package.manifest.bodies[hiddenIndex].visible = false
        let file = directory.appendingPathComponent("Isolation.maccad")
        try await NativePackage.save(package, to: file)
        await document.openPart(file).value
        let records = document.part.package.manifest.bodies
        let first = try XCTUnwrap(records.first { $0.name == "Local" })
        let second = try XCTUnwrap(records.first { $0.name == "Distant" })
        let body = try XCTUnwrap(document.part.bodies.first { $0.id == first.id })
        let baseline = document.camera, revision = document.part.package.manifest.revision
        XCTAssertFalse(document.canIsolateSelection)
        document.selectBody(records[hiddenIndex].id)
        XCTAssertFalse(document.canIsolateSelection)
        document.selectBody(second.id)
        let generation = document.viewportGeneration
        document.isolateSelection()
        XCTAssertTrue(document.showsBodyIsolation); XCTAssertNotEqual(document.viewportGeneration, generation)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        XCTAssertGreaterThan(document.camera.center.x, 40)
        XCTAssertEqual(document.part.package.manifest.bodies, records); XCTAssertFalse(document.canUndo)
        let edge = try XCTUnwrap(body.scene.mesh.edgeReferences.values.first)
        document.selectCurrent(.init(kind: .edge, version: body.version, key: edge))
        XCTAssertTrue(document.picks.isEmpty); XCTAssertEqual(document.selectedBody, second.id)
        document.chooseExport(.step)
        let scope = try XCTUnwrap(document.exportRequest?.scope)
        XCTAssertEqual(Set(scope.visible.map(\.name)), ["Local", "Distant"])
        XCTAssertEqual(scope.initialSelection, [second.id])
        document.exportRequest = nil
        document.beginCommand(.transform)
        XCTAssertFalse(document.showsBodyIsolation)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])
        document.cancelEditing()
        XCTAssertTrue(document.showsBodyIsolation); XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        document.selectBody(first.id)
        document.isolateSelection()
        XCTAssertEqual(document.visibleGeometry.map(\.id), [first.id])
        document.exitBodyIsolation()
        XCTAssertEqual(document.camera, baseline); XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])
        document.isolateSelection()
        document.toggleBodyVisibility(first.id)
        await document.waitUntilIdle()
        XCTAssertFalse(document.showsBodyIsolation); XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        document.undo()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])
    }

    @MainActor func testIsolatedAssemblyExportFreezesOneOccurrenceForSTEPAndSTL() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        await document.openSTEP(source).value
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        guard case .importSTEP(_, let occurrences) = feature.parameters else { return XCTFail("Expected STEP geometry.") }
        let branch = try XCTUnwrap(occurrences.first { $0.instanceNames.contains("Carrier B") })
        let originalBody = try XCTUnwrap(document.part.bodies.first { $0.id == branch.bodyId })
        let revision = document.part.package.manifest.revision
        document.isolateBodies([branch.bodyId])
        document.chooseExport(.step)
        let request = try XCTUnwrap(document.exportRequest)
        XCTAssertEqual(request.scope.visible.count, 3)
        XCTAssertEqual(request.scope.isolatedBodies.map(\.id), [branch.bodyId])
        XCTAssertEqual(request.scope.initialSelection, [branch.bodyId])
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        var checklist = ExportBodyChecklist(scope: request.scope)
        checklist.query = "carrier b"
        XCTAssertEqual(checklist.matching.map(\.id), [branch.bodyId])
        XCTAssertEqual(checklist.matching.first?.assemblyPath.last, "Carrier B")
        let frozen = request.scope.isolatedBodies.map(\.item)
        document.exportRequest = nil
        document.exitBodyIsolation()
        document.beginCommand(.transform)
        await document.applyCommand { $0.translation[0] = "50" }
        XCTAssertTrue(document.exportScope().isolatedBodies.isEmpty)
        let translated = try XCTUnwrap(document.part.bodies.first { $0.id == branch.bodyId })
        XCTAssertEqual(translated.scene.properties.minimum.x, originalBody.scene.properties.minimum.x + 50, accuracy: 1e-6)
        let step = directory.appendingPathComponent("Isolated Carrier.step")
        let stepWrite = try XCTUnwrap(document.exportGeometry(frozen, format: .step, to: step))
        await stepWrite.value
        XCTAssertNil(document.error)
        let imported = try await geometry.importSTEP(step)
        XCTAssertEqual(imported.solids.count, 1)
        let roundTrip = try XCTUnwrap(imported.solids.first)
        XCTAssertEqual(roundTrip.name, "Stock Child"); XCTAssertEqual(roundTrip.rgba, [0, 0, 1, 1])
        let reopened = try await geometry.decodeBRep(roundTrip.payload)
        let bounds = try await geometry.properties(of: reopened)
        XCTAssertEqual(bounds.minimum, originalBody.scene.properties.minimum)
        XCTAssertEqual(bounds.maximum, originalBody.scene.properties.maximum)
        XCTAssertEqual(bounds.volume, 160, accuracy: 1e-6)
        let stl = directory.appendingPathComponent("Isolated Carrier.stl")
        let stlWrite = try XCTUnwrap(document.exportGeometry(frozen, format: .stl, to: stl))
        await stlWrite.value
        XCTAssertNil(document.error)
        let bytes = try Data(contentsOf: stl)
        guard bytes.count == 84 + 12 * 50 else { return XCTFail("Expected one closed box in the STL.") }
        let corners = bytes.withUnsafeBytes { bytes in
            (0..<12).flatMap { facet in
                (0..<3).map { vertex -> SIMD3<Double> in
                    let base = 84 + facet * 50 + 12 + vertex * 12
                    func axis(_ offset: Int) -> Double {
                        let bits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: base + offset, as: UInt32.self))
                        return Double(Float(bitPattern: bits))
                    }
                    return SIMD3(axis(0), axis(4), axis(8))
                }
            }
        }
        let minimum = corners.reduce(originalBody.scene.properties.maximum, simd_min)
        let maximum = corners.reduce(originalBody.scene.properties.minimum, simd_max)
        for axis in 0..<3 {
            XCTAssertEqual(minimum[axis], originalBody.scene.properties.minimum[axis], accuracy: 1e-6)
            XCTAssertEqual(maximum[axis], originalBody.scene.properties.maximum[axis], accuracy: 1e-6)
        }
    }

    @MainActor func testExportScopeFreezesExactlyTheChosenHiddenBodiesForSTEPAndSTL() async throws {
        let directory = try temporaryFolder(), input = directory.appendingPathComponent("Source.step")
        let box = try await geometry.box(width: 3, depth: 4, height: 5)
        let layout: [(String, Double)] = [("Visible reference", -20), ("Hidden A", 0), ("Hidden B", 12), ("Hidden reference", 30)]
        var imported: [GeometryService.ExchangeBody] = []
        for (name, position) in layout {
            let solid = try await geometry.transform(box, by: .init(translation: SIMD3(position, 0, 0)))
            imported.append(.init(solid: solid, name: name))
        }
        try await geometry.writeSTEP(imported, to: input)
        let document = try await openSTEPDocument(at: input, recoveryRoot: directory)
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
        var checklist = ExportBodyChecklist(scope: request.scope)
        checklist.query = "hidden B"
        XCTAssertEqual(checklist.matching.map(\.id), [second.id])
        XCTAssertEqual(checklist.selectedCountOutside(Set(checklist.matching.map(\.id))), 1)
        checklist.setSelection(Set(checklist.matching.map(\.id)), included: true)
        checklist.query = "reference"
        let references = Set(checklist.matching.map(\.id))
        XCTAssertEqual(references.count, 2)
        checklist.setSelection(references, included: true)
        checklist.setSelection(references, included: false)
        checklist.selectedOnly = true
        XCTAssertTrue(checklist.matching.isEmpty); XCTAssertEqual(checklist.selected, [first.id, second.id])
        XCTAssertEqual(checklist.selectedCountOutside(Set(checklist.matching.map(\.id))), 2)
        checklist.reviewSelection()
        XCTAssertEqual(checklist.query, ""); XCTAssertTrue(checklist.selectedOnly)
        XCTAssertEqual(checklist.matching.map(\.label), ["Hidden A", "Hidden B"])
        XCTAssertEqual(checklist.selectedCountOutside(Set(checklist.matching.map(\.id))), 0)
        XCTAssertEqual(checklist.chosen.reduce(0) { $0 + $1.properties.volume }, 120, accuracy: 1e-6)
        let frozen = checklist.chosen.map(\.item)
        XCTAssertEqual(Set(frozen.map(\.name)), ["Hidden A", "Hidden B"])
        XCTAssertTrue(request.scope.chosen([]).isEmpty); XCTAssertEqual(document.selectedBody, first.id)
        XCTAssertEqual(document.part.visibleBodies.count, 1)
        document.exportRequest = nil
        document.beginCommand(.transform)
        await document.applyCommand { $0.translation[0] = "50" }
        let moved = try XCTUnwrap(document.part.bodies.first { $0.id == first.id })
        XCTAssertEqual(moved.scene.properties.minimum.x, 50, accuracy: 1e-6)
        let step = directory.appendingPathComponent("Chosen.step")
        let stepExport = try XCTUnwrap(document.exportGeometry(frozen, format: .step, to: step))
        await stepExport.value
        XCTAssertNil(document.error)
        let reopened = try await geometry.importSTEP(step)
        XCTAssertEqual(Set(reopened.solids.map(\.name)), ["Hidden A", "Hidden B"])
        XCTAssertEqual(reopened.solids.count, 2)
        for (name, position) in layout where name == "Hidden A" || name == "Hidden B" {
            let restored = try XCTUnwrap(reopened.solids.first { $0.name == name })
            let solid = try await geometry.decodeBRep(restored.payload)
            let properties = try await geometry.properties(of: solid)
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
        XCTAssertEqual(coordinates.count, 72); XCTAssertEqual(coordinates.min(), 0)
        XCTAssertEqual(coordinates.max(), 15)
    }

    @MainActor func testReloadBlocksSaveAndSaveACopyUntilValidationFinishes() async throws {
        let directory = try temporaryFolder(), original = directory.appendingPathComponent("Original.maccad")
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
            if shouldHold { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let document = try await openDocument(at: original, geometry: service, recoveryRoot: directory, assertNoError: false)
        let saved = try await NativePackage.load(original)
        document.setUnits(.inch)
        await document.waitUntilIdle()
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canSave)
        hold.withLock { $0 = true }
        let reload = document.openPart(original, replacing: true)
        XCTAssertFalse(document.canSave)
        await fulfillment(of: [entered], timeout: 4)
        let overwrote = await document.savePart(to: original).value
        let copied = await document.savePart(to: copy, asCopy: true).value
        XCTAssertFalse(overwrote); XCTAssertFalse(copied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        release.signal()
        await reload.value
        XCTAssertNil(document.error); XCTAssertTrue(document.canSave)
        XCTAssertFalse(document.dirty); XCTAssertEqual(document.unit, saved.package.manifest.displayLengthUnit)
        XCTAssertEqual(document.url, original)
        let onDisk = try await NativePackage.load(original)
        XCTAssertEqual(onDisk.generation, saved.generation)
        XCTAssertEqual(onDisk.package.manifest, saved.package.manifest)
    }

    @MainActor func testCancelSTEPImportReturnsToIdleWhileTheGeometryReaderIsStillRunning() async throws {
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let reached = expectation(description: "STEP reader entered the geometry worker")
        let release = DispatchSemaphore(value: 0)
        let held = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                   didRelease: nil, willRun: {
            reached.fulfill()
            _ = release.wait(timeout: .now() + 5)
        })
        let document = SceneDocument(geometry: held), before = document.part.package.manifest
        let importing = document.openSTEP(source)
        await fulfillment(of: [reached], timeout: 3)
        XCTAssertTrue(document.importingSTEP); XCTAssertTrue(held.isWorkerBusy)
        XCTAssertFalse(document.isPreviewing)
        document.cancelCommand()
        XCTAssertFalse(document.importingSTEP); XCTAssertFalse(document.editing)
        XCTAssertTrue(held.isWorkerBusy)
        release.signal()
        await importing.value
        XCTAssertEqual(document.part.package.manifest, before); XCTAssertNil(document.error)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testCancelExportAcknowledgesWhileTheGeometryWriterIsStillRunning() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Existing.step")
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
        let document = try makeDocument(geometry: held, recoveryRoot: directory)
        let bodies = [GeometryService.ExchangeBody(solid: stock, name: "Stock")]
        let export = try XCTUnwrap(document.exportGeometry(bodies, format: .step, to: destination))
        await fulfillment(of: [reached], timeout: 3)
        XCTAssertEqual(document.exportProgress, .writing); XCTAssertTrue(held.isWorkerBusy)
        document.cancelExport()
        XCTAssertEqual(document.exportProgress, .canceling); XCTAssertTrue(held.isWorkerBusy)
        XCTAssertNil(document.exportGeometry(bodies, format: .step, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        release.signal()
        await export.value
        XCTAssertNil(document.exportProgress); XCTAssertNil(document.exportedName)
        XCTAssertNil(document.error); XCTAssertEqual(try Data(contentsOf: destination), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Existing.step"])
    }

    @MainActor func testCancelExportAfterReplacementPublishesSuccessAndKeepsNewBytes() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Existing.step")
        let previous = Data("previous STEP bytes".utf8)
        try previous.write(to: destination)
        let stock = try await geometry.box(width: 8, depth: 6, height: 4)
        let document = try makeDocument(recoveryRoot: directory)
        let installed = expectation(description: "STEP replacement completed before publication")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let export = try XCTUnwrap(document.exportGeometry([.init(solid: stock, name: "Stock")], format: .step, to: destination) {
            installed.fulfill()
            for await _ in release.stream { break }
        })
        await fulfillment(of: [installed], timeout: 5)
        let replacement = try Data(contentsOf: destination)
        XCTAssertNotEqual(replacement, previous); XCTAssertNil(document.exportedName)
        document.cancelExport()
        XCTAssertEqual(document.exportProgress, .canceling); XCTAssertTrue(export.isCancelled)
        release.continuation.finish()
        await export.value
        XCTAssertNil(document.exportProgress); XCTAssertNil(document.error)
        XCTAssertEqual(document.exportedName, destination.path)
        XCTAssertEqual(try Data(contentsOf: destination), replacement)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["Existing.step"])
        let reimported = try await geometry.importSTEP(destination)
        XCTAssertEqual(reimported.solids.map(\.name), ["Stock"])
    }

    func testStagedExportsPreserveFilesCreatedOrChangedAtTheDestination() async throws {
        let service = geometry, folder = try temporaryFolder()
        let original = Data("earlier bytes".utf8), concurrent = Data("unexpected external file".utf8)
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

    func testStagedExportPreservesExistingFileChangedDuringFinalValidation() async throws {
        let folder = try temporaryFolder(), destination = folder.appendingPathComponent("Existing.step")
        let original = Data("existing export".utf8), replacement = Data("new export".utf8)
        let external = Data("external replacement".utf8)
        try original.write(to: destination)
        do {
            try await STEPDestination.write(to: destination, beforeReplacement: {
                try external.write(to: destination, options: .atomic)
            }, afterReplacement: {
                XCTFail("The newer destination must survive final validation.")
            }) { stage in
                try replacement.write(to: stage)
            }
            XCTFail("Expected the externally changed destination to stop installation.")
        } catch is STEPDestination.DestinationChanged {}
        XCTAssertEqual(try Data(contentsOf: destination), external)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    func testStagedExportPreservesExistingFileCanceledDuringFinalValidation() async throws {
        let folder = try temporaryFolder(), destination = folder.appendingPathComponent("Existing.stl")
        let original = Data("earlier export".utf8), replacement = Data("canceled export".utf8)
        try original.write(to: destination)
        let writing = Task {
            try await STEPDestination.write(to: destination, beforeReplacement: {
                withUnsafeCurrentTask { $0?.cancel() }
            }, afterReplacement: {
                XCTFail("An export canceled during final validation must not install.")
            }) { stage in
                try replacement.write(to: stage)
            }
        }
        do {
            try await writing.value
            XCTFail("Expected cancellation before installation.")
        } catch is CancellationError {}
        XCTAssertTrue(writing.isCancelled); XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    func testShopDrawingPDFExportValidatesAtCoordinatedReplacement() async throws {
        let folder = try temporaryFolder(), destination = folder.appendingPathComponent("Drawing.pdf")

        func makePDF(_ side: CGFloat) throws -> Data {
            let bytes = NSMutableData(), consumer = try XCTUnwrap(CGDataConsumer(data: bytes as CFMutableData))
            var rect = CGRect(x: 0, y: 0, width: side, height: side)
            let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &rect, nil))
            context.beginPDFPage(nil)
            context.endPDFPage()
            context.closePDF()
            return bytes as Data
        }

        let earlier = try makePDF(80), updated = try makePDF(100), external = try makePDF(120)
        try earlier.write(to: destination)
        for reason in [ShopDrawingExportTicket.Interruption.drawingChanged, .closed] {
            let ticket = ShopDrawingExportTicket()
            do {
                try await STEPDestination.write(to: destination, beforeReplacement: { try ticket.validate() }) { stage in
                    try updated.write(to: stage)
                    ticket.stop(reason)
                }
                XCTFail("An obsolete drawing was written to the destination.")
            } catch let error as ShopDrawingExportTicket.Interruption {
                XCTAssertEqual(error, reason)
            }
            XCTAssertEqual(try Data(contentsOf: destination), earlier)
        }

        let ticket = ShopDrawingExportTicket(), staged = AsyncStream<Void>.makeStream()
        let writing = Task {
            defer { staged.continuation.finish() }
            try await STEPDestination.write(to: destination, beforeReplacement: { try ticket.validate() }) { stage in
                try updated.write(to: stage)
                staged.continuation.yield()
                try await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in staged.stream {
            ticket.stop(.canceled)
            writing.cancel()
            break
        }
        do {
            try await writing.value
            XCTFail("Cancel must preserve the earlier drawing.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), earlier)

        let replacement = ShopDrawingExportTicket()
        do {
            try await STEPDestination.write(to: destination, beforeReplacement: { try replacement.validate() }) { stage in
                try updated.write(to: stage)
                try external.write(to: destination, options: .atomic)
            }
            XCTFail("PDF export must not overwrite an externally changed destination.")
        } catch is STEPDestination.DestinationChanged {}
        XCTAssertEqual(try Data(contentsOf: destination), external)

        try await STEPDestination.write(to: destination, beforeReplacement: { try replacement.validate() },
                                        afterReplacement: { replacement.stop(.canceled) }) { stage in
            try updated.write(to: stage)
        }
        XCTAssertEqual(try Data(contentsOf: destination), updated)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [destination.lastPathComponent])
    }

    func testCancelSTLReplacementPreservesPreviousBytes() async throws {
        let service = geometry, file = try temporaryFolder().appendingPathComponent("Existing.stl")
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
        for await _ in signal.stream { writing.cancel(); break }
        signal.continuation.finish()
        do {
            try await writing.value
            XCTFail("Cancel must prevent replacement.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: file), previous)
    }

    func testRepeatedSTEPImportRespectsTheRemainingDocumentGeometryBudget() async throws {
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let baseline = try await geometry.importSTEP(source), plate = try XCTUnwrap(baseline.solids.first)
        let size = plate.payload.count, maximum = ImportedGeometryBudget.maximumPayloadBytes
        func record(size: Int, purpose: PayloadRecord.Purpose) throws -> PayloadRecord {
            let folder = purpose == .importedBRep ? "geometry" : "cache"
            let cacheKey: Any = purpose == .derivedBRep ? "disposable-cache" : NSNull()
            let declaration: [String: Any] = ["path": "\(folder)/\(CADID()).brep", "lengthBytes": size,
                "sha256": String(repeating: "a", count: 64), "purpose": purpose.rawValue, "cacheKey": cacheKey
            ]
            return try JSONDecoder().decode(PayloadRecord.self, from: JSONSerialization.data(withJSONObject: declaration))
        }
        let cache = try record(size: ImportedGeometryBudget.maximumRequiredBytes + 1, purpose: .derivedBRep)
        var payloads = try [maximum, maximum, maximum, maximum - size].map { try record(size: $0, purpose: .importedBRep) }
        payloads.append(cache)
        let initiallyAvailable = try ImportedGeometryBudget(payloads: payloads)
        let allowed = try await geometry.importSTEP(source, budget: initiallyAvailable)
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
        try await expectGeometryFailure("The next otherwise valid STEP import must exceed the combined document limit.") {
            _ = try await geometry.importSTEP(source, budget: depleted)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .file); XCTAssertTrue(failure.message.contains("1 GiB"))
        }
    }

    func testNativePayloadBudgetsAndCacheFallback() async throws {
        let directory = try temporaryFolder(), source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let file = directory.appendingPathComponent("Budgets.maccad")
        try FileManager.default.copyItem(at: source, to: file)
        let manifest = file.appendingPathComponent("manifest.json"), contents = try Data(contentsOf: manifest)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let payload: [String: Any] = ["path": "cache/00000000-0000-4000-8000-000000000001.brep",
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
        XCTAssertEqual(evaluation.bodies.count, 1); XCTAssertTrue(reopened.geometry.isEmpty)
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

    @MainActor func testSTLPrecisionFailurePreservesExistingDestination() async throws {
        let directory = try temporaryFolder(), destination = directory.appendingPathComponent("Thin Stock.stl")
        let document = try makeDocument(recoveryRoot: directory)
        let thin = try await geometry.box(width: 0.001, depth: 10, height: 10)
        let moved = try await geometry.transform(thin, by: .init(translation: SIMD3(90_000, 0, 0)))
        let properties = try await geometry.properties(of: moved)
        XCTAssertEqual(properties.volume, 0.1, accuracy: 1e-8)
        XCTAssertEqual(Float(properties.minimum.x), Float(properties.maximum.x))
        let originalBody = GeometryService.ExchangeBody(solid: thin, name: "Thin Stock")
        let initialExport = try XCTUnwrap(document.exportGeometry([originalBody], format: .stl, to: destination))
        await initialExport.value
        XCTAssertNil(document.error); XCTAssertEqual(document.exportedName, destination.path)
        let previous = try Data(contentsOf: destination)
        XCTAssertEqual(previous.count, 84 + 12 * 50)
        guard previous.count >= 84 else { return }
        XCTAssertEqual(previous.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }, 12)
        let translated = GeometryService.ExchangeBody(solid: moved, name: "Translated Thin Stock")
        let failedExport = try XCTUnwrap(document.exportGeometry([originalBody, translated], format: .stl, to: destination))
        await failedExport.value
        XCTAssertTrue(document.error?.contains("STL precision") == true)
        XCTAssertTrue(document.error?.contains("Export as STEP") == true); XCTAssertNil(document.exportedName)
        XCTAssertEqual(try Data(contentsOf: destination), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [destination.lastPathComponent])
        let step = directory.appendingPathComponent("Translated Thin Stock.step")
        let exactExport = try XCTUnwrap(document.exportGeometry([translated], format: .step, to: step))
        await exactExport.value
        XCTAssertNil(document.error); XCTAssertEqual(document.exportedName, step.path)
    }

    func testSTLRejectsATriangleThatReversesDuringWorldCoordinateRounding() async throws {
        let service = geometry, a = Point2.zero, b = Point2(0.001953125, 0.0048828125)
        let c = Point2(0.0048828125, 0.0126953125)
        let draft = SketchDraft(entities: [SketchEntity(.line(a, b)), SketchEntity(.line(b, c)), SketchEntity(.line(c, a))])
        let sweep = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 2)
        let prism = try XCTUnwrap(sweep.first?.solid)
        let moved = try await service.transform(prism, by: .init(translation: SIMD3(90_000, 90_000, 0)))
        let destination = try temporaryFolder().appendingPathComponent("Triangular Sliver.stl")
        try await expectGeometryFailure("World coordinate rounding reverses both caps of this prism.") {
            try await STEPDestination.write(to: destination) { staged in
            try await service.writeSTL([.init(solid: moved, name: "Triangular Sliver")], to: staged)
            }
        } verify: { failure in
            XCTAssertEqual(failure.kind, .invalidShape); XCTAssertTrue(failure.message.contains("STL precision"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testFineSTLReducesVolumeErrorOnABowedHollowTransition() async throws {
        let service = geometry, plane = SketchFrame(.xy)
        var hex = SketchDraft()
        try hex.positionedRegularPolygon(center: Point2(46, 0), radius: 12 / cos(.pi / 6), sides: 6, angle: .pi / 6)
        let circle = SketchDraft.circleDraft(Point2(46, 0), radius: 12)
        let guide = SketchDraft(entities: [SketchEntity(.spline(start: Point2(58, 0), control1: Point2(66, 28),
                                                               control2: Point2(66, 56), end: Point2(58, 84)))])
        let body = try await service.loft([(CADID(), hex, plane), (CADID(), circle, plane.offsetAlongNormal(by: 84))],
                                          id: CADID(), wallThickness: 2, rail: (guide, SketchFrame(.xz)))
        let exact = try await service.properties(of: body).volume, standard = try await service.verifiedSTL(for: body)
        let fine = try await service.verifiedSTL(for: body, quality: .fine)
        XCTAssertGreaterThan(fine.triangleCount, standard.triangleCount)
        XCTAssertLessThan(abs(fine.volume - exact), abs(standard.volume - exact))
        XCTAssertEqual(fine.volume, exact, accuracy: exact * 0.002)
        let repeated = try await service.verifiedSTL(for: body, quality: .standard)
        XCTAssertEqual(repeated.bytes, standard.bytes, "A Fine export must leave the standard triangulation unchanged.")
    }

    func testSTLExportsOutwardFacetsOfAFullTurnSphere() async throws {
        let axis = SketchEntity(.line(Point2(-8, 0), Point2(8, 0)), construction: true)
        let diameter = SketchEntity(.line(Point2(-5, 0), Point2(5, 0)))
        let arc = SketchEntity(.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi))
        let draft = SketchDraft(entities: [axis, diameter, arc])
        let sweep = try await geometry.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let sphere = try XCTUnwrap(sweep.first?.solid)
        let destination = try temporaryFolder().appendingPathComponent("Sphere.stl")
        try await geometry.writeSTL([.init(solid: sphere, name: "Sphere")], to: destination)
        let exact = try await geometry.properties(of: sphere), stl = try BinarySTL(contentsOf: destination)
        XCTAssertGreaterThan(stl.facets.count, 12)
        for facet in stl.facets {
            let cross = simd_cross(facet.b - facet.a, facet.c - facet.a)
            XCTAssertGreaterThan(simd_dot(facet.normal, cross), 0); XCTAssertGreaterThan(simd_dot(facet.a, cross), 0)
        }
        XCTAssertEqual(stl.signedVolume, exact.volume, accuracy: exact.volume * 0.05)
    }

    func testSTLResolvesInteriorCurvatureOfANURBSSphere() async throws {
        let service = geometry, source = fixtures.appendingPathComponent("Exchange/nurbs-unit-sphere.brep")
        let sphere = try await service.decodeBRep(Data(contentsOf: source), requiringSingleSolid: true)
        let destination = try temporaryFolder().appendingPathComponent("NURBS Sphere.stl")
        try await STEPDestination.write(to: destination) { staged in
            try await service.writeSTL([.init(solid: sphere, name: "NURBS Sphere")], to: staged)
        }
        let stl = try BinarySTL(contentsOf: destination)
        XCTAssertGreaterThan(stl.facets.count, 0)
        func isOnMeridianSeam(_ point: SIMD3<Double>) -> Bool { abs(point.y) < 1e-6 && point.x >= -1e-6 }
        var maximumAngle = 0.0, interiorSamples = 0
        for facet in stl.facets {
            for (start, end) in [(facet.a, facet.b), (facet.b, facet.c), (facet.c, facet.a)]
                where !(isOnMeridianSeam(start) && isOnMeridianSeam(end)) {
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
        var draft = try SketchDraft.rectangle(.zero, Point2(65, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(32.5, 20), radius: 5)))
        let sweep = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let moved = try await geometry.transform(XCTUnwrap(sweep.first?.solid),
                                               by: .init(rotation: SIMD3(0, 0, Double.pi / 2), translation: SIMD3(30, 0, 0)))
        let destination = try temporaryFolder().appendingPathComponent("Bracket.stl")
        try await geometry.writeSTL([.init(solid: moved, name: "Bracket")], to: destination)
        let exact = try await geometry.properties(of: moved)
        XCTAssertEqual(try BinarySTL(contentsOf: destination).signedVolume, exact.volume, accuracy: 5)
    }

    @MainActor func testNativeResponsivenessDriver() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MACCAD_NATIVE_RESPONSE_ROOT"] else {
            throw XCTSkip("Run the native input observation procedure in Tests/Acceptance/Phase-3.md.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let plate = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(100)), held = gate.geometry
        defer { gate.signal() }
        let first = try makeDocument(geometry: held, recoveryRoot: root), second = try makeDocument(recoveryRoot: root)
        let firstFrames = ViewportPresentations(), secondFrames = ViewportPresentations()
        first.qualificationPresentations = firstFrames
        second.qualificationPresentations = secondFrames
        await first.openPart(plate).value
        XCTAssertNil(first.error); XCTAssertEqual(first.part.states.count, 25)
        XCTAssertTrue(first.part.states.values.allSatisfy { $0 == .valid })
        XCTAssertEqual(first.part.visibleBodies.count, 1)
        var controlPlate = first.part.package
        controlPlate.manifest.features = Array(controlPlate.manifest.features.prefix(2))
        await second.openCopy(controlPlate).value
        XCTAssertNil(second.error); XCTAssertEqual(second.part.visibleBodies.count, 1)
        let original = first.part.package.manifest
        let originalGeometry = try XCTUnwrap(first.part.visibleBodies.first?.scene.solid)
        let working = makeDocumentWindow(first), controls = makeDocumentWindow(second)
        defer { working.close(); controls.close() }
        let workingWindow = try XCTUnwrap(working.window), controlWindow = try XCTUnwrap(controls.window)
        workingWindow.title = "MacCad Responsiveness — Cancel Preparation"
        controlWindow.title = "MacCad Responsiveness — Hide Body"
        working.showWindow(nil); controls.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        workingWindow.makeKeyAndOrderFront(nil)
        let clock = ContinuousClock()
        // Establish a drawable in each newly created hosted window.
        _ = try await waitForObservation("initial recompute window", timeout: .seconds(8)) {
            if let frame = firstFrames.first(for: first.viewportGeneration) { return frame }
            first.solidViewport?.requestQualificationFrame(); return nil as TimeInterval?
        }
        workingWindow.orderOut(nil)
        controlWindow.makeKeyAndOrderFront(nil)
        _ = try await waitForObservation("initial control window", timeout: .seconds(8)) {
            if let frame = secondFrames.first(for: second.viewportGeneration) { return frame }
            second.solidViewport?.requestQualificationFrame(); return nil as TimeInterval?
        }
        let priorControlGeneration = second.viewportGeneration
        struct PointerPress { let timestamp: TimeInterval, dispatch: TimeInterval, workerBusy: Bool }
        struct Timing: Encodable {
            let queueMilliseconds: Double, presentedMilliseconds: Double
            let workerBusyAtPress: Bool, workerBusyAtAcknowledgment: Bool
        }
        struct Report: Encodable {
            let hideBody: Timing, cancelPreparation: Timing
            let completedGeometryRequestsBeforeHold: Int, requestsObservedFrame: Bool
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
            let queue = (press.dispatch - press.timestamp) * 1_000, elapsed = (presented - press.timestamp) * 1_000
            XCTAssertGreaterThanOrEqual(queue, 0, "The pointer and Metal presentation must use the same host clock.")
            XCTAssertGreaterThanOrEqual(presented, press.dispatch); XCTAssertLessThanOrEqual(elapsed, 250)
            XCTAssertTrue(press.workerBusy); XCTAssertTrue(held.isWorkerBusy)
            return Timing(queueMilliseconds: queue, presentedMilliseconds: elapsed, workerBusyAtPress: press.workerBusy,
                          workerBusyAtAcknowledgment: held.isWorkerBusy)
        }
        let requestsBeforeHold = 5
        gate.arm(after: requestsBeforeHold)
        let recompute = first.openPart(plate)
        _ = try await waitForObservation("background recompute", timeout: .seconds(8)) {
            gate.isEntered && first.isWorking ? true : nil
        }
        let interactionDeadline = clock.now.advanced(by: .seconds(85))
        try Data().write(to: root.appendingPathComponent("hide-body-ready"), options: .withoutOverwriting)
        let hidden = try await waitForObservation("Hide Body pointer click and frame", until: interactionDeadline) {
            guard second.part.visibleBodies.isEmpty, second.viewportGeneration != priorControlGeneration else { return nil as TimeInterval? }
            if let frame = secondFrames.first(for: second.viewportGeneration) { return frame }
            second.solidViewport?.requestQualificationFrame(); return nil
        }
        let hidePress = try XCTUnwrap(presses[controlWindow.windowNumber], "Use a pointer click on the native Hide Body button.")
        let hideTiming = measure(hidePress, presented: hidden)
        XCTAssertTrue(first.isWorking); XCTAssertFalse(first.canUndo); XCTAssertTrue(second.canUndo)
        let priorCancelGeneration = first.viewportGeneration
        controlWindow.orderOut(nil); workingWindow.center(); workingWindow.makeKeyAndOrderFront(nil)
        try Data().write(to: root.appendingPathComponent("cancel-ready"), options: .withoutOverwriting)
        let canceled = try await waitForObservation("Cancel pointer click and frame", until: interactionDeadline) {
            guard !first.isWorking, first.viewportGeneration != priorCancelGeneration else { return nil as TimeInterval? }
            if let frame = firstFrames.first(for: first.viewportGeneration) { return frame }
            first.solidViewport?.requestQualificationFrame(); return nil
        }
        let cancelPress = try XCTUnwrap(presses[workingWindow.windowNumber], "Use a pointer click on the native Cancel button.")
        let cancelTiming = measure(cancelPress, presented: canceled)
        gate.signal()
        await recompute.value
        XCTAssertEqual(first.part.package.manifest, original)
        XCTAssertTrue(first.part.visibleBodies.first?.scene.solid === originalGeometry)
        XCTAssertTrue(second.part.visibleBodies.isEmpty)
        let report = Report(hideBody: hideTiming, cancelPreparation: cancelTiming,
                            completedGeometryRequestsBeforeHold: requestsBeforeHold, requestsObservedFrame: true)
        try JSONEncoder().encode(report).write(to: root.appendingPathComponent("report.json"), options: .withoutOverwriting)
    }

    @MainActor func testCommittedQuitDiscardHidesTheExactCatalogIfCleanupCannotFinish() async throws {
        let root = try temporaryFolder(), id = CADID()
        var package = PartPackage(manifest: PartManifest(occt: geometry.version))
        package.manifest.revision = 1
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: root, id: id)
        try await session?.snapshot(package, source: nil, generation: nil, epoch: 0)
        session = nil
        let available = await RecoveryStore.offers(in: root), staleOffer = try XCTUnwrap(available.first)
        var claim: RecoveryStore.Claim? = try RecoveryStore.claim(staleOffer, in: root)
        let directory = root.appendingPathComponent(id.description, isDirectory: true)
        let catalog = directory.appendingPathComponent("entry.json"), original = try Data(contentsOf: catalog)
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

    @MainActor func testRecoveryOffersRemoveInterruptedPayloadsAndEndedSessions() async throws {
        let root = try temporaryFolder(), id = CADID(), clearedID = CADID(), damagedID = CADID()
        let files = FileManager.default
        var package = PartPackage(manifest: PartManifest(occt: geometry.version))
        package.manifest.revision = 1
        try await RecoveryStore.Session(root: root, id: id).snapshot(package, source: nil, generation: nil, epoch: 0)
        let directory = root.appendingPathComponent(id.description, isDirectory: true)
        let intact = Set(try files.contentsOfDirectory(atPath: directory.path))
        let payload = try XCTUnwrap(intact.first { $0.hasSuffix(".maccad") })
        let orphan = directory.appendingPathComponent("\(UUID().uuidString).maccad", isDirectory: true)
        try files.copyItem(at: directory.appendingPathComponent(payload), to: orphan)
        try files.createDirectory(at: directory.appendingPathComponent(".maccad-\(UUID().uuidString)/package"),
                                  withIntermediateDirectories: true)
        let damaged = root.appendingPathComponent(damagedID.description, isDirectory: true)
        try files.copyItem(at: directory, to: damaged)
        try Data("{".utf8).write(to: damaged.appendingPathComponent("entry.json"))
        let damagedNames = Set(try files.contentsOfDirectory(atPath: damaged.path))
        var cleared: RecoveryStore.Session? = RecoveryStore.Session(root: root, id: clearedID)
        try await cleared?.snapshot(package, source: nil, generation: nil, epoch: 0)
        _ = try await cleared?.clear(through: 1, epoch: 1)
        let ended = root.appendingPathComponent(clearedID.description, isDirectory: true)
        let live = await RecoveryStore.offers(in: root)
        XCTAssertEqual(live.map(\.id), [id])
        XCTAssertTrue(files.fileExists(atPath: ended.path), "A live session keeps its directory and lock.")
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: directory.path)), intact)
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: damaged.path)), damagedNames)
        cleared = nil
        let offers = await RecoveryStore.offers(in: root)
        XCTAssertEqual(offers.map(\.id), [id])
        XCTAssertFalse(files.fileExists(atPath: ended.path))
    }

    func testExclusiveInstallWithoutVolumeSupportStillRefusesAnExistingDestination() throws {
        let folder = try temporaryFolder(), files = FileManager.default, bytes = Data("staged".utf8)
        func install(_ source: URL, at target: URL) -> Int32 {
            installExclusively(source.path, at: target.path, flaggedRename: { _, _, _ in errno = ENOTSUP; return -1 })
        }
        let file = folder.appendingPathComponent("Staged.stl"), output = folder.appendingPathComponent("Output.stl")
        try bytes.write(to: file)
        XCTAssertEqual(install(file, at: output), 0)
        XCTAssertEqual(try Data(contentsOf: output), bytes); XCTAssertFalse(files.fileExists(atPath: file.path))
        try Data("newer".utf8).write(to: file)
        XCTAssertEqual(install(file, at: output), EEXIST)
        XCTAssertEqual(try Data(contentsOf: output), bytes); XCTAssertTrue(files.fileExists(atPath: file.path))

        let raced = folder.appendingPathComponent("Concurrent.stl")
        let competitor = Data("other writer".utf8)
        let status = installExclusively(file.path, at: raced.path, linkFile: { source, target in
            // The competing writer wins at the last possible moment.
            do { try competitor.write(to: raced, options: .withoutOverwriting) }
            catch { XCTFail("Destination was already claimed: \(error)") }
            return Darwin.link(source, target)
        }, flaggedRename: { _, _, _ in errno = ENOTSUP; return -1 })
        XCTAssertEqual(status, EEXIST)
        XCTAssertEqual(try Data(contentsOf: raced), competitor)
        XCTAssertEqual(try Data(contentsOf: file), Data("newer".utf8))

        let stage = folder.appendingPathComponent("package"), package = folder.appendingPathComponent("Part.maccad")
        for destination in [package, folder.appendingPathComponent("Other.maccad")] {
            try files.createDirectory(at: stage, withIntermediateDirectories: false)
            try bytes.write(to: stage.appendingPathComponent("manifest.json"))
            XCTAssertEqual(install(stage, at: destination), 0)
            XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("manifest.json")), bytes)
        }
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        XCTAssertEqual(install(stage, at: package), EEXIST)
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("manifest.json")), bytes)
        XCTAssertTrue(files.fileExists(atPath: stage.path))
    }

    @MainActor func testSavingKeepsFinderMetadataOnTheReplacedPackage() async throws {
        let file = try temporaryFolder().appendingPathComponent("Tagged.maccad"), files = FileManager.default
        var package = PartPackage(manifest: PartManifest(occt: geometry.version))
        let first = try await NativePackage.save(package, to: file, expecting: .absent)
        let name = "com.apple.metadata:_kMDItemUserTags", created = Date(timeIntervalSince1970: 1_500_000_000)
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
        let stored = tags.withUnsafeBytes { setxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
        XCTAssertEqual(stored, 0)
        try files.setAttributes([.posixPermissions: 0o750, .creationDate: created], ofItemAtPath: file.path)
        package.manifest.revision += 1
        let second = try await NativePackage.save(package, to: file, expecting: .matching(first))
        XCTAssertNotEqual(second.inode, first.inode)
        var kept = Data(count: tags.count + 1)
        let count = kept.withUnsafeMutableBytes { getxattr(file.path, name, $0.baseAddress, $0.count, 0, 0) }
        XCTAssertEqual(count, tags.count); XCTAssertEqual(kept.prefix(max(0, count)), tags)
        let attributes = try files.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o750)
        XCTAssertEqual(attributes[.creationDate] as? Date, created)
        let reopened = try await NativePackage.load(file)
        XCTAssertEqual(reopened.generation, second); XCTAssertEqual(reopened.package.manifest, package.manifest)
    }

    @MainActor func testMalformedDiscardMarkerPreservesIndependentRecoverySnapshots() async throws {
        let root = try temporaryFolder(), discardedID = CADID(), recoverableID = CADID()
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
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("discarded-\(UUID()).json"), withDestinationURL: target)
        let offers = await RecoveryStore.offers(in: root)
        XCTAssertEqual(offers.map(\.id), [recoverableID])
        let claim = try RecoveryStore.claim(XCTUnwrap(offers.first), in: root), loaded = try await claim.load()
        XCTAssertEqual(loaded.manifest, recoverable.manifest)
        XCTAssertThrowsError(try RecoveryStore.claim(discardedOffer, in: root)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }

    @MainActor func testNativeExchangeCancellationDriver() async throws {
        guard let directory = ProcessInfo.processInfo.environment["MACCAD_NATIVE_EXCHANGE_ROOT"] else {
            throw XCTSkip("Run the native exchange observation procedure in Tests/Acceptance/Phase-3.md.")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let plate = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let source = fixtures.appendingPathComponent("Exchange/inch-plate.step")
        let destination = root.appendingPathComponent("Existing.step"), previousBytes = try Data(contentsOf: source)
        try previousBytes.write(to: destination, options: .withoutOverwriting)
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(175)), held = gate.geometry
        defer { gate.signal() }
        struct Redraw { let status: ExchangeProgressStatus, timestamp: TimeInterval, workerBusy: Bool }
        struct Press { let timestamp: TimeInterval, dispatched: TimeInterval, workerBusy: Bool }
        struct Timing: Encodable {
            let queueMilliseconds: Double, appKitRedrawMilliseconds: Double
            let workerBusyAtPress: Bool, workerBusyAtRedraw: Bool
        }
        struct Report: Encodable { let cancelImport: Timing, cancelExport: Timing }
        func mark(_ file: String) throws { try Data().write(to: root.appendingPathComponent(file), options: .withoutOverwriting) }
        func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path) }
        func measure(_ press: Press, _ redraw: Redraw) -> Timing {
            let queue = (press.dispatched - press.timestamp) * 1_000, elapsed = (redraw.timestamp - press.timestamp) * 1_000
            XCTAssertGreaterThanOrEqual(queue, 0); XCTAssertGreaterThanOrEqual(redraw.timestamp, press.dispatched)
            XCTAssertLessThanOrEqual(elapsed, 250); XCTAssertTrue(press.workerBusy); XCTAssertTrue(redraw.workerBusy)
            return Timing(queueMilliseconds: queue, appKitRedrawMilliseconds: elapsed,
                          workerBusyAtPress: press.workerBusy, workerBusyAtRedraw: redraw.workerBusy)
        }
        let document = try await openDocument(at: plate, geometry: held, recoveryRoot: root)
        let original = document.part.package.manifest
        let originalGeometry = try XCTUnwrap(document.part.visibleBodies.first?.scene.solid)
        var lastRedraw: Redraw?
        document.observeExchangeRedraw = { status, timestamp in
            if lastRedraw?.status != status { lastRedraw = Redraw(status: status, timestamp: timestamp, workerBusy: held.isWorkerBusy) }
        }
        let controller = makeDocumentWindow(document), window = try XCTUnwrap(controller.window)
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
        _ = try await waitForObservation("initial progress draw", timeout: .seconds(8)) { lastRedraw?.status == idle ? lastRedraw : nil }
        gate.arm()
        let importing = document.openSTEP(source)
        _ = try await waitForObservation("import progress and held reader", timeout: .seconds(8)) {
            gate.isEntered && lastRedraw?.status.importing == true ? lastRedraw : nil
        }
        try mark("cancel-import-ready")
        let canceledImport = try await waitForObservation("redraw after Cancel Import pointer press") {
            guard let press, let lastRedraw, lastRedraw.status == idle,
                  lastRedraw.timestamp >= press.dispatched else { return nil as Redraw? }
            return lastRedraw
        }
        let importTiming = measure(try XCTUnwrap(press), canceledImport)
        XCTAssertFalse(document.editing); XCTAssertEqual(document.part.package.manifest, original)
        try mark("cancel-import-observed")
        _ = try await waitForObservation("observe idle before moving to export") { exists("start-export") ? true : nil }
        gate.signal()
        await importing.value
        XCTAssertEqual(document.part.package.manifest, original)
        press = nil
        gate.arm()
        let exporting = try XCTUnwrap(document.exportSTEP(to: destination))
        _ = try await waitForObservation("export progress and held writer", timeout: .seconds(8)) {
            gate.isEntered && lastRedraw?.status.export == .writing ? lastRedraw : nil
        }
        try mark("cancel-export-ready")
        let canceledExport = try await waitForObservation("redraw after Cancel Export pointer press") {
            guard let press, let lastRedraw, lastRedraw.status.export == .canceling,
                  lastRedraw.timestamp >= press.dispatched else { return nil as Redraw? }
            return lastRedraw
        }
        let exportTiming = measure(try XCTUnwrap(press), canceledExport)
        XCTAssertEqual(try Data(contentsOf: destination), previousBytes)
        try mark("cancel-export-observed")
        _ = try await waitForObservation("observe canceling export before releasing writer") { exists("finish-check") ? true : nil }
        gate.signal()
        await exporting.value
        XCTAssertEqual(try Data(contentsOf: destination), previousBytes)
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertTrue(document.part.visibleBodies.first?.scene.solid === originalGeometry)
        XCTAssertNil(document.error); XCTAssertNil(document.exportedName)
        XCTAssertNil(document.exportProgress); XCTAssertFalse(document.canUndo)
        let report = Report(cancelImport: importTiming, cancelExport: exportTiming)
        try JSONEncoder().encode(report).write(to: root.appendingPathComponent("report.json"), options: .withoutOverwriting)
    }

    @MainActor func testFileInterruptionDriver() async throws {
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
        let file = root.appendingPathComponent("Test.maccad"), recovery = root.appendingPathComponent("Recovery")
        let ready = root.appendingPathComponent("ready"), before = try await NativePackage.load(file)
        if env["MACCAD_FILE_DRIVER_VERIFY"] == "1" {
            let revision: UInt64 = phase == "afterReplacement" ? 26 : 25
            XCTAssertEqual(before.package.manifest.revision, revision)
            XCTAssertEqual(before.package.manifest.features.count, 25)
            if phase == "catalog" {
                let offers = await RecoveryStore.offers(in: recovery), offer = try XCTUnwrap(offers.first)
                XCTAssertEqual(offers.count, 1)
                let claim = try RecoveryStore.claim(offer, in: recovery), published = try await claim.load()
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
            let session = RecoveryStore.Session(root: recovery) { entry in if entry.revision == 26 { try pause() } }
            try await session.snapshot(before.package, source: nil, generation: nil, epoch: 1)
            try await session.snapshot(edited, source: nil, generation: nil, epoch: 1)
        } else {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(before.generation)) { stage in
                if stage.rawValue == phase { try pause() }
            }
        }
        XCTFail("The transaction driver did not terminate this process at \(phase).")
    }

    @MainActor private func checkSaveDuringPreview(in root: URL, role: String) async throws {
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
        let saved = root.appendingPathComponent("writer.ready"), reopened = root.appendingPathComponent("reader.reopened")
        let preserved = root.appendingPathComponent("writer.preserved")
        func checkGeometry(_ part: PartEvaluation, bodyID: CADID, translatedBy translation: Double) throws {
            XCTAssertEqual(part.bodies.count, 1)
            let body = try firstBody(in: part)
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
            XCTAssertNil(document.error); XCTAssertNil(document.preview)
            XCTAssertFalse(document.dirty); XCTAssertFalse(document.canUndo)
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
        XCTAssertNil(document.error); XCTAssertFalse(document.dirty)
        XCTAssertEqual(document.part.package.manifest.revision, 25)
        let bodyID = try XCTUnwrap(document.part.bodies.first?.id)
        func movePreview(_ millimeters: Int) async throws -> PartHistory.Candidate {
            document.selectBody(bodyID)
            document.beginCommand(.transform)
            await document.previewCommand { $0.translation[0] = "\(millimeters) mm" }
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Move / Rotate preview.")
            return try XCTUnwrap(document.preview)
        }
        _ = try await movePreview(7)
        document.applyPreview()
        XCTAssertTrue(document.dirty)
        let committed = document.part.package.manifest
        XCTAssertEqual(committed.revision, 26); XCTAssertEqual(committed.features.count, 26)
        try checkGeometry(document.part, bodyID: bodyID, translatedBy: 7)
        let preview = try await movePreview(19)
        XCTAssertEqual(preview.result.package.manifest.features.count, 27)
        try checkGeometry(preview.result, bodyID: bodyID, translatedBy: 26)
        let previewSolid = try XCTUnwrap(preview.result.bodies.first?.scene.solid)
        func checkPreview() throws {
            XCTAssertTrue(document.canApplyPreview); XCTAssertFalse(document.dirty)
            XCTAssertEqual(document.part.package.manifest, committed)
            let retained = try XCTUnwrap(document.preview)
            XCTAssertEqual(retained.result.package.manifest, preview.result.package.manifest)
            XCTAssertTrue(retained.result.bodies.first?.scene.solid === previewSolid)
            try checkGeometry(retained.result, bodyID: bodyID, translatedBy: 26)
        }
        await document.saveAndAssert(to: source)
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

    @MainActor private func checkConcurrentSave(in root: URL, role: String) async throws {
        guard ["first", "second"].contains(role) else { throw CocoaError(.fileReadCorruptFile) }
        let pid = ProcessInfo.processInfo.processIdentifier
        try Data(String(pid).utf8).write(to: root.appendingPathComponent(role + ".pid"), options: .atomic)
        let service = geometry, source = root.appendingPathComponent("Test.maccad", isDirectory: true)
        let copy = root.appendingPathComponent("Recovered.maccad", isDirectory: true)
        let recovery = root.appendingPathComponent("Recovery", isDirectory: true)
        let document = SceneDocument(geometry: service, recoveryRoot: recovery, recoveryDelay: .seconds(60))
        let offset: Double = role == "first" ? 7 : -9, peerOffset: Double = role == "first" ? -9 : 7
        await document.openPart(source).value
        XCTAssertNil(document.error); XCTAssertFalse(document.dirty)
        let original = document.part.package.manifest
        XCTAssertEqual(original.revision, 25); XCTAssertEqual(original.features.count, 25)
        let stock = try firstBody(in: document.part), before = stock.scene.properties
        let generation = try XCTUnwrap(document.fileGeneration)
        func checkGeometry(_ part: PartEvaluation, movedBy movement: Double) throws {
            XCTAssertEqual(part.bodies.count, 1)
            let body = try firstBody(in: part)
            XCTAssertEqual(body.id, stock.id)
            let measured = body.scene.properties
            XCTAssertEqual(measured.volume, before.volume, accuracy: 1e-6)
            XCTAssertEqual(measured.minimum.x, before.minimum.x + movement, accuracy: 1e-6)
            XCTAssertEqual(measured.maximum.x, before.maximum.x + movement, accuracy: 1e-6)
        }
        document.selectBody(stock.id)
        document.beginCommand(.transform)
        await document.applyCommand { $0.translation[0] = "\(offset) mm" }
        let edited = document.part.package.manifest
        XCTAssertEqual(edited.revision, original.revision + 1); XCTAssertTrue(document.dirty)
        XCTAssertTrue(document.canUndo)
        try checkGeometry(document.part, movedBy: offset)
        let generationEncoder = JSONEncoder()
        generationEncoder.outputFormatting = .sortedKeys
        try generationEncoder.encode(generation).write(to: root.appendingPathComponent(role + ".ready"), options: .atomic)
        try await waitForFileDriverMarker(root.appendingPathComponent("save"))
        let saved = await document.savePart(to: source).value, installed = try await NativePackage.load(source)
        XCTAssertEqual(installed.package.manifest.documentId, original.documentId)
        XCTAssertEqual(installed.package.manifest.revision, edited.revision)
        XCTAssertNotEqual(installed.generation, generation)
        if saved {
            XCTAssertFalse(document.dirty); XCTAssertFalse(document.saveConflict)
            XCTAssertTrue(document.canUndo); XCTAssertEqual(installed.package.manifest, edited)
            print("Save race \(role) process \(pid) won with \(offset) mm displacement and source ID \(original.documentId).")
            try Data("won".utf8).write(to: root.appendingPathComponent(role + ".result"), options: .atomic)
            return
        }
        XCTAssertTrue(document.saveConflict); XCTAssertNil(document.saveLocationFailure)
        XCTAssertTrue(document.dirty); XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.url, source); XCTAssertEqual(document.fileGeneration, generation)
        XCTAssertEqual(document.part.package.manifest, edited)
        try checkGeometry(document.part, movedBy: offset)
        let manifestURL = source.appendingPathComponent("manifest.json"), winnerBytes = try Data(contentsOf: manifestURL)
        let winner = try await openDocument(at: source, geometry: service, recoveryRoot: recovery)
        try checkGeometry(winner.part, movedBy: peerOffset)
        await document.saveAndAssert(to: copy, asCopy: true)
        XCTAssertFalse(document.dirty); XCTAssertEqual(document.url, copy)
        XCTAssertTrue(document.canUndo)
        let copyID = document.part.package.manifest.documentId
        XCTAssertNotEqual(copyID, original.documentId); XCTAssertEqual(try Data(contentsOf: manifestURL), winnerBytes)
        document.undo()
        try checkGeometry(document.part, movedBy: 0)
        XCTAssertEqual(document.url, copy); XCTAssertEqual(document.part.package.manifest.documentId, copyID)
        document.redo()
        try checkGeometry(document.part, movedBy: offset)
        let reopened = try await openDocument(at: copy, geometry: service, recoveryRoot: recovery)
        XCTAssertFalse(reopened.dirty); XCTAssertEqual(reopened.part.package.manifest.documentId, copyID)
        XCTAssertEqual(reopened.part.package.manifest.revision, edited.revision)
        try checkGeometry(reopened.part, movedBy: offset)
        print("Save race \(role) process \(pid) retained its \(offset) mm edit and saved it as \(copyID).")
        try Data("copied".utf8).write(to: root.appendingPathComponent(role + ".result"), options: .atomic)
    }

    private func waitForFileDriverMarker(_ url: URL, isolation: isolated (any Actor)? = #isolation) async throws {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(30))
        while !FileManager.default.fileExists(atPath: url.path) {
            guard clock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

}

func capturedTestExpressions(_ expressions: [FeatureExpression], in manifest: PartManifest) throws -> [FeatureExpression] {
    try expressions.map { .init(field: $0.field, formula: try $0.formula.bindingParameters(to: manifest.parameterIDsByName)) }
}

extension XCTestCase {
    @MainActor fileprivate func waitForRecoveryIndex(in root: URL, matching manifest: PartManifest) async throws -> URL {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(10))
        while clock.now < deadline {
            let sessions = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            for session in sessions where UUID(uuidString: session.lastPathComponent) != nil {
                let index = session.appendingPathComponent("entry.json")
                if let data = try? Data(contentsOf: index), let entry = try? JSONDecoder().decode(RecoveryStore.Entry.self, from: data),
                   entry.documentId == manifest.documentId, entry.revision == manifest.revision {
                    return index
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadNoSuchFile)
    }

    func sweepSection(radius: Double = 3, center: Point2 = .zero, datum: DatumPlane = .yz) -> Feature {
        let draft = SketchDraft.circleDraft(center, radius: radius)
        return Feature(.sketch(.init(frame: SketchFrame(datum), draft: draft)), inputs: [.datum(datum)])
    }

    func sweepPath(_ entities: [SketchEntity]) -> Feature {
        let draft = SketchDraft(entities: entities)
        return Feature.sketch(draft)
    }

    func persistentVertex(on body: EvaluatedBody, at world: SIMD3<Double>) throws -> FeatureInput {
        let mesh = body.scene.mesh
        let ordinal = try XCTUnwrap(mesh.vertexReferences.keys.first {
            simd_distance(mesh.worldPoint(mesh.corners[Int($0) - 1]), world) < 1e-5
        }, "Expected a persistent model vertex at \(world).")
        return .vertex(body.version, try XCTUnwrap(mesh.vertexReferences[ordinal]))
    }
}
