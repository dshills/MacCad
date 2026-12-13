import AppKit
import CryptoKit
import Foundation
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import SwiftUI
import XCTest
import simd
@testable import MacCad

final class PhaseTwoTests: XCTestCase {
    private func boundExpressions(_ expressions: [FeatureExpression], to manifest: PartManifest) throws -> [FeatureExpression] {
        try expressions.map {
            try .init(field: $0.field, formula: $0.formula.bindingParameters(to: manifest.parameterIDsByName))
        }
    }

    func testShopDrawingDetailDraftReconcilesSavedChangesWithoutDroppingLocalEdits() throws {
        let documentID = CADID(), bodyID = CADID()
        func selection(_ detail: ShopDrawingSettings.DetailView?, body: CADID) throws -> ShopDrawingLayoutDraft.SavedSelection {
            try .init(documentID: documentID, bodyID: body, layout: .init(bodyID: body, detailView: detail))
        }
        let original = try selection(nil, body: bodyID)
        let saved = try ShopDrawingSettings.DetailView(view: .right, centerX: 0.7, centerY: 0.25, magnification: .four)
        let updated = try selection(saved, body: bodyID)
        var draft = ShopDrawingLayoutDraft(layout: original.layout)
        XCTAssertNil(draft.detail.setting)
        draft.reconcile(from: original, to: updated, displayUnit: .inch)
        XCTAssertEqual(draft.detail.setting, saved)

        draft.detail.centerX = 0.15
        draft.detail.isEnabled = false
        XCTAssertNil(try draft.settings(for: bodyID).detailView)
        draft.detail.isEnabled = true
        draft.reconcile(from: updated, to: original, displayUnit: .mm)
        let changed = try XCTUnwrap(draft.settings(for: bodyID).detailView)
        XCTAssertEqual(changed.centerX, 0.15)
        XCTAssertEqual(changed.centerY, saved.centerY)
        XCTAssertEqual(changed.view, saved.view)
        XCTAssertEqual(changed.magnification, saved.magnification)

        let otherBodyID = CADID()
        let other = try selection(nil, body: otherBodyID)
        draft.reconcile(from: original, to: other, displayUnit: .mm)
        XCTAssertNil(try draft.settings(for: otherBodyID).detailView)
    }

    @MainActor func testManualChangesInvalidateTheMCPExplodedPreview() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 4)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let mcp = MacCadMCP(application: Application())
        let revision = document.part.package.manifest.revision
        let group: MacCadMCP.Object = ["name": "Lid", "direction": [3, 4, 0], "distanceMM": 10,
                                       "bodyIDs": [stock.id.description]]
        let preview = try mcp.explodedView(.init(values: ["action": "preview", "revision": revision, "groups": [group]]), in: document)
        let id = try XCTUnwrap(preview["previewID"] as? String)
        XCTAssertEqual(document.explodedPreviewOffsets[stock.id], SIMD3(6, 8, 0))
        let changed = try ExplodedViewLayout(groups: [
            .init(name: "Manual", bodyIDs: [stock.id], direction: SIMD3(0, 0, 1), distance: 12)
        ])
        document.updateExplodedDraft(changed)
        for action in ["apply", "cancel"] {
            XCTAssertThrowsError(try mcp.explodedView(.init(values: ["action": action, "previewID": id]), in: document))
        }
        XCTAssertEqual(document.explodedPreviewOffsets[stock.id], SIMD3(0, 0, 12))
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertNil(document.part.package.manifest.explodedView)
        document.closeExplodedEditor()
    }

    @MainActor func testExplosionFitsTravelInBothLensesAndViewportShapes() async throws {
        let (history, _, _) = try await makeStockHistory(size: Point2(24, 16), thickness: 8)
        let body = try firstBody(in: history)
        let travel = SIMD3<Double>(-130, 95, 82)
        for projection in Camera.Projection.allCases {
            for size in [CGSize(width: 1000, height: 600), CGSize(width: 600, height: 1000)] {
                var camera = Camera()
                camera.projection = projection
                let frame = try XCTUnwrap(camera.framedForExplosion([body], offsets: [body.id: travel], viewport: size))
                let matrix = frame.matrix(aspect: Float(size.width / size.height), relativeTo: frame.center)
                var reach: Float = 0
                for fraction in [0.0, 0.5, 1.0] {
                    for vertex in body.scene.mesh.vertices {
                        let world = body.scene.mesh.worldPoint(vertex.position) + fraction * travel
                        let clip = matrix * SIMD4(SIMD3<Float>(world - frame.center), 1)
                        XCTAssertGreaterThan(clip.w, 0)
                        XCTAssertTrue((0...1).contains(clip.z / clip.w))
                        reach = max(reach, max(abs(clip.x), abs(clip.y)) / clip.w)
                    }
                }
                XCTAssertEqual(reach, 0.9, accuracy: 1e-5)
            }
        }
    }

    @MainActor func testExplodedViewEditorSavesPresentationAndRestoresAssembledCamera() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 4)
        let profile = try Feature.rectSketch(Point2(25, 0), Point2(37, 12))
        let extrusion = Feature.extrude(profile.id, distance: 6)
        try await append([profile, extrusion], to: history)
        let offsetBody = try bodyFor(extrusion.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let assembled = document.part
        let originalCamera = document.camera
        document.selectBody(stock.id)

        XCTAssertEqual(CommandSearch.Command.matching("Exploded View", in: document).first, .explodedView)
        CommandSearch.Command.explodedView.run(in: document)
        XCTAssertNotNil(document.explodedEditorID)
        XCTAssertTrue(document.isShowingExplodedView)
        XCTAssertTrue(document.hasCloseableDraft)
        XCTAssertFalse(document.canPickInViewport)
        XCTAssertFalse(document.canFitSelection)
        XCTAssertFalse(document.canStartFeature)

        let group = try ExplodedViewLayout.Group(name: "Cover", bodyIDs: [offsetBody.id], direction: SIMD3(0, 0, 1), distance: 75)
        let layout = try ExplodedViewLayout(groups: [group])
        document.updateExplodedDraft(layout)
        XCTAssertEqual(document.explodedPreviewOffsets, [offsetBody.id: SIMD3(0, 0, 75)])
        XCTAssertNil(document.part.package.manifest.explodedView)
        XCTAssertTrue(document.saveExplodedView(layout), document.error ?? "")
        XCTAssertTrue(document.canShowExplodedDrawing)
        XCTAssertEqual(document.part.package.manifest.features, assembled.package.manifest.features)
        XCTAssertEqual(document.part.active, assembled.active)
        XCTAssertEqual(document.part.bodies.map { $0.scene.mesh.id }, assembled.bodies.map { $0.scene.mesh.id })

        document.closeExplodedEditor()
        XCTAssertEqual(document.camera, originalCamera)
        XCTAssertTrue(document.explodedPreviewOffsets.isEmpty)
        XCTAssertTrue(document.canPickInViewport)
        document.undo()
        XCTAssertNil(document.part.package.manifest.explodedView)
        document.redo()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Exploded Fixture.maccad")
        defer { reopened.cancelOperations() }
        let reopenedCamera = reopened.camera
        reopened.toggleSavedExplodedView()
        XCTAssertFalse(reopened.hasCloseableDraft)
        XCTAssertEqual(reopened.part.package.manifest.explodedView, layout)
        XCTAssertEqual(reopened.explodedPreviewOffsets, layout.offsets)
        let savedRevision = reopened.part.package.manifest.revision
        let travelCamera = reopened.camera
        reopened.scrubExplosion(0.4)
        reopened.fit()
        XCTAssertEqual(reopened.camera, travelCamera)
        XCTAssertEqual(reopened.explodedPreviewOffsets[offsetBody.id], SIMD3(0, 0, 30))
        reopened.playExplosion()
        XCTAssertTrue(reopened.explosionPlaying)
        reopened.scrubExplosion(0.25)
        XCTAssertFalse(reopened.explosionPlaying)
        XCTAssertEqual(reopened.explodedPreviewOffsets[offsetBody.id], SIMD3(0, 0, 18.75))
        XCTAssertEqual(reopened.part.package.manifest.revision, savedRevision)
        XCTAssertEqual(reopened.part.package.manifest.explodedView, layout)
        reopened.playExplosion()
        reopened.toggleSavedExplodedView()
        XCTAssertFalse(reopened.explosionPlaying)
        XCTAssertEqual(reopened.explodedFraction, 1)
        XCTAssertEqual(reopened.camera, reopenedCamera)
        let restored = try XCTUnwrap(reopened.part.bodies.first { $0.id == offsetBody.id })
        assertDistance(restored.scene.properties.minimum, offsetBody.scene.properties.minimum, accuracy: 1e-7)
        assertDistance(restored.scene.properties.maximum, offsetBody.scene.properties.maximum, accuracy: 1e-7)
    }

    @MainActor func testLinkedInstanceCommandPlacesCopiesAndEditsTheirSharedSource() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8, geometry: service)
        let spacing = try DocumentParameter(name: "fixture_spacing", kind: .length, formula: .init("55 mm", unit: .mm))
        try await setParameters([spacing], in: history)
        let support = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let frame = try await service.frame(of: support, on: stock.scene.solid)
        let delta = SIMD3<Double>(20, 15, 8) - frame.origin
        let hole = try HoleParameters(frame: frame, center: Point2(simd_dot(delta, frame.xDirection), simd_dot(delta, frame.yDirection)),
                                      diameter: 4, depth: .throughAll)
        let drill = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support)], to: history)
        let source = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest

        document.selectBody(stock.id)
        XCTAssertEqual(CommandSearch.Command.matching("Linked Instance", in: document).first, .modeling(.bodyInstance))
        document.beginCommand(.bodyInstance)
        XCTAssertEqual(document.command?.target, source.version)
        XCTAssertEqual(document.command?.bodyRoleTitle(.target), "Source")
        XCTAssertNotEqual(document.command?.translation, ["0", "0", "0"])
        await document.previewCommand { $0.translation = ["fixture_spacing", "0", "0"] }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, original)
        let first = try document.firstPreviewBody()
        XCTAssertNotEqual(first.id, stock.id)
        assertDistance(first.scene.properties.minimum, SIMD3(55, 0, 0), accuracy: 1e-7)
        document.applyPreview()
        XCTAssertEqual(document.linkedSource(of: first.id), source.version)

        document.selectBody(stock.id)
        document.beginCommand(.bodyInstance)
        await document.applyCommand { $0.translation = ["2 * fixture_spacing", "0", "0"] }
        let second = try XCTUnwrap(document.part.bodies.first { $0.id != stock.id && $0.id != first.id })
        let instanceIDs = Set([first.id, second.id])
        XCTAssertEqual(document.part.active[stock.id], source.version)

        document.editFeature(first.version.featureId)
        XCTAssertEqual(document.command?.kind, .bodyInstance)
        XCTAssertEqual(document.command?.translation[0], "fixture_spacing")
        await document.applyCommand { $0.translation = ["fixture_spacing", "3 mm", "0"] }
        let beforeEdit = document.part
        let placed = try XCTUnwrap(beforeEdit.bodies.first { $0.id == first.id })
        assertDistance(placed.scene.properties.minimum, SIMD3(55, 3, 0), accuracy: 1e-7)

        XCTAssertTrue(document.canEditSourceBeforeInstances(stock.id))
        document.editSourceBeforeInstances(stock.id)
        XCTAssertEqual(document.featureInsertion?.anchor, first.version.featureId)
        XCTAssertEqual(document.selectedBody, stock.id)
        document.beginCommand(.bodyScale)
        await document.applyCommand { $0.amount = "1.25" }
        let proposed = try XCTUnwrap(document.confirmation)
        XCTAssertTrue(proposed.downstreamProblems.isEmpty)
        XCTAssertEqual(document.part.package.manifest, beforeEdit.package.manifest)
        document.keepChange()
        let scaled = try XCTUnwrap(document.part.active[stock.id])
        XCTAssertNotEqual(scaled, source.version)
        let placedCopies = document.part.bodies.filter { instanceIDs.contains($0.id) }
        XCTAssertEqual(Set(placedCopies.map(\.id)), instanceIDs)
        for copy in placedCopies {
            XCTAssertEqual(document.linkedSource(of: copy.id), scaled)
            XCTAssertEqual(copy.scene.properties.volume, source.scene.properties.volume * pow(1.25, 3), accuracy: 1e-6)
        }
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, beforeEdit.package.manifest.features)
        XCTAssertEqual(document.part.package.manifest.bodies, beforeEdit.package.manifest.bodies)
        XCTAssertEqual(document.part.active, beforeEdit.active)
        document.redo()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Linked Fixture.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        let reopenedFirst = try XCTUnwrap(reopened.part.bodies.first { $0.id == first.id })
        assertDistance(reopenedFirst.scene.properties.minimum, SIMD3(50, -0.75, -1), accuracy: 1e-7)
        XCTAssertEqual(reopened.linkedSource(of: reopenedFirst.id), scaled)
        let drawing = try await ShopDrawingSheet.prepare(for: reopenedFirst, sectionPosition: .fraction(0.5),
                                                         in: reopened.part, geometry: service)
        let callout = try XCTUnwrap(drawing.holes.first)
        XCTAssertEqual(callout.id, drill.id)
        XCTAssertNil(callout.issue)
        XCTAssertEqual(callout.centers.count, 1)
        XCTAssertFalse(drawing.visibleEntries[.top, default: [:]].isEmpty)
    }

    @MainActor func testMakeInstanceIndependentCommandPreviewsCancelsAndCommitsOneEdit() async throws {
        let service = geometry
        let (history, stock, stockFeature) = try await makeStockHistory(size: Point2(40, 30), thickness: 8, geometry: service)
        let support = try await stock.topFace(at: 8, geometry: service)
        let worldCenter = SIMD3<Double>(20, 15, 8) - support.frame.origin
        let center = Point2(simd_dot(worldCenter, support.frame.xDirection), simd_dot(worldCenter, support.frame.yDirection))
        let hole = try await add(.hole(.init(frame: support.frame, center: center, diameter: 6, depth: .throughAll)),
                                 inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let drilled = BodyVersion(stock.id, hole.id)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(58, 0, 0))), inputs: [.target(drilled)], to: history)
        let placed = try bodyFor(link.id, in: history)
        let annotation = try ShopDrawingDimension(view: .top, kind: .fromLeft,
                                                  first: .init(featureID: hole.id, position: .seed))
        XCTAssertTrue(try history.saveShopDrawing(.init(bodyID: placed.id, dimensions: [annotation])))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest

        document.selectBody(stock.id)
        XCTAssertFalse(document.canMakeInstanceIndependent)
        document.selectBody(placed.id)
        XCTAssertTrue(document.canMakeInstanceIndependent)
        let action = try XCTUnwrap(CommandSearch.Command.matching("Make Independent", in: document).first)
        action.run(in: document)
        try await waitUntil(iterations: 400) { document.confirmation != nil || document.error != nil }
        XCTAssertNil(document.error)
        XCTAssertNotNil(document.confirmation)
        XCTAssertEqual(document.independentInstance, link.id)
        XCTAssertEqual(document.part.package.manifest, original)
        document.setReviewView(.current)
        document.setReviewView(.proposed)
        document.cancelEditing()
        XCTAssertNil(document.confirmation)
        XCTAssertNil(document.independentInstance)
        XCTAssertEqual(document.part.package.manifest, original)

        document.selectFeature(link.id)
        document.beginMakeInstanceIndependent()
        try await waitUntil(iterations: 400) { document.confirmation != nil || document.error != nil }
        XCTAssertNil(document.error)
        XCTAssertNotNil(document.confirmation)
        document.keepChange()
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.part.active[placed.id], placed.version)
        XCTAssertNil(document.linkedSource(of: placed.id))
        XCTAssertFalse(document.canMakeInstanceIndependent)
        XCTAssertEqual(document.selectedFeature, link.id)
        let originalStock = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == stockFeature.id })
        XCTAssertEqual(originalStock, original.features.first { $0.id == stockFeature.id })
        let newFeatures = document.part.package.manifest.features.filter { feature in
            !original.features.contains { $0.id == feature.id }
        }
        let independentExtrusion = try XCTUnwrap(newFeatures.first { $0.parameters.title == "Extrude" })
        let independentHole = try XCTUnwrap(newFeatures.first { $0.parameters.title == "Hole" })
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, original.features)
        XCTAssertEqual(document.linkedSource(of: placed.id), drilled)
        document.redo()
        await document.editFeatureAndApply(independentExtrusion.id) { $0.amount = "12 mm" }
        let rebuilt = try XCTUnwrap(document.part.versions[placed.version])
        XCTAssertEqual(rebuilt.scene.properties.maximum.z, 12, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.part.versions[stock.version]).scene.properties.maximum.z, 8, accuracy: 1e-7)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Independent Instance.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active, document.part.active)
        XCTAssertNil(reopened.linkedSource(of: placed.id))
        let settings = try XCTUnwrap(reopened.part.package.manifest.shopDrawings.first)
        let migrated = try XCTUnwrap(settings.dimensions.first)
        XCTAssertEqual(migrated.id, annotation.id)
        XCTAssertEqual(migrated.first.featureID, independentHole.id)
        let body = try XCTUnwrap(reopened.part.versions[placed.version])
        let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: settings.sectionPosition,
                                                       in: reopened.part, geometry: service)
        XCTAssertTrue(try ShopDrawingPDF.render(sheet, dimensions: settings.dimensions).issues.isEmpty)
    }

    @MainActor func testEditableSketchDXFRoundTripPreservesScaleAndMachinableOpenings() async throws {
        let directory = try temporaryFolder()
        let source = directory.appendingPathComponent("Plate Profile.dxf")
        let destination = directory.appendingPathComponent("Plate Export.dxf")
        let center = Point2(25.4, 12.7)
        var profile = try SketchDraft.rectangle(.zero, Point2(50.8, 25.4))
        profile.entities.append(.init(.circle(center: center, radius: 6.35)))
        try SketchDXF.encode(profile.entities.map(\.curve), unit: .inch).write(to: source)

        let document = try makeDocument(recoveryRoot: directory)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        let importOperation = try XCTUnwrap(document.importSketchDXF(source, plane: .xz))
        await importOperation.value
        XCTAssertNil(document.error)
        let imported = try XCTUnwrap(document.sketch)
        XCTAssertEqual(imported.frame, SketchFrame(.xz))
        XCTAssertEqual(imported.name, "Plate Profile")
        XCTAssertEqual(imported.draft.entities.count, 5)
        XCTAssertEqual(document.part.package.manifest, original, "The file opens as a draft until Finish Sketch.")

        let circle = try XCTUnwrap(imported.draft.entities.first { $0.curve.kind == .circle })
        document.editSketch { draft in
            let index = try XCTUnwrap(draft.entities.firstIndex { $0.id == circle.id })
            draft.entities[index].curve = .circle(center: center, radius: 5)
        }
        try await waitUntil { !document.isSolvingSketchDraft }
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.selectedFeature, imported.id)
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        document.redo()
        XCTAssertNotNil(document.part.sketches[imported.id])

        let (reopened, _) = try await saveAndReopenDocument(document, in: directory)
        defer { reopened.cancelOperations() }
        reopened.selectFeature(imported.id)
        let committed = reopened.part.package.manifest
        let exportOperation = try XCTUnwrap(reopened.exportSketchDXF(to: destination, unit: .cm))
        await exportOperation.value
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.part.package.manifest, committed)
        let bytes = try Data(contentsOf: destination)
        XCTAssertEqual(try SketchDXF.declaredUnit(in: bytes), .cm)
        let replayed = try SketchDXF.decode(bytes)
        let inside = try XCTUnwrap(replayed.entities.first { $0.curve.kind == .circle })
        XCTAssertEqual(try XCTUnwrap(inside.curve.radius), 5, accuracy: 1e-8)
        assertDistance(try XCTUnwrap(inside.curve.point(.center)), center, accuracy: 1e-8)

        reopened.editFeature(imported.id)
        reopened.editSketch { $0.entities.append(.init(.line(Point2(70, 0), Point2(70, 10)))) }
        try await waitUntil { !reopened.isSolvingSketchDraft }
        XCTAssertNil(reopened.exportSketchDXF(to: destination, unit: .mm))
        XCTAssertTrue(reopened.error?.contains("closed contours") == true)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        reopened.cancelSketchEditing()
        reopened.selectFeature(imported.id)
        reopened.beginCommand(.extrude) { $0.amount = "4 mm" }
        await reopened.previewAndAssert()
        XCTAssertEqual(try reopened.firstPreviewBody().scene.properties.volume, 4 * (50.8 * 25.4 - 25 * .pi), accuracy: 1e-6)
    }

    @MainActor func testCutKeepsTheLastValidPreviewWhenPickingADisjointTarget() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let (_, otherExtrusion) = try await makeStock(in: history, size: Point2(40, 30), origin: Point2(60, 0), thickness: 8)
        let other = try bodyFor(otherExtrusion.id, in: history)
        let profile = Feature.sketch(try .circle(center: Point2(15, 12), radius: 3), name: "Pocket Profile")
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.cut) { $0.amount = "8 mm" }
        document.setCommandBody(stock.version, for: .target)
        await document.previewAndAssert()
        let cut = try document.firstPreviewBody()
        XCTAssertEqual(cut.scene.properties.volume, 9_600 - 72 * .pi, accuracy: 1e-6)

        document.toggleBodyPicking(for: .target)
        XCTAssertNil(document.preview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version, other.version])
        document.cancelCommand()
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === cut.scene.solid)

        func pickTarget(_ body: EvaluatedBody) {
            document.toggleBodyPicking(for: .target)
            document.selectCurrent(.init(kind: .body, version: body.version, key: ""))
        }
        pickTarget(stock)
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === cut.scene.solid)

        pickTarget(other)
        await document.waitUntilIdle()
        XCTAssertNil(document.bodyPickRole)
        XCTAssertEqual(document.command?.target, other.version)
        XCTAssertNotNil(document.inputIssue)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === cut.scene.solid)
        XCTAssertEqual(document.part.package.manifest, original)

        pickTarget(stock)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the original target to recover.")
        document.applyPreview()
        XCTAssertEqual(document.part.active, [stock.id: cut.version, other.id: other.version])
        document.undo()
        XCTAssertEqual(document.part.active, [stock.id: stock.version, other.id: other.version])
    }

    @MainActor func testRetargetedFilletKeepsThePriorPreviewThroughEdgeRepair() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let (_, otherExtrusion) = try await makeStock(in: history, size: Point2(40, 30), origin: Point2(60, 0), thickness: 3)
        let other = try bodyFor(otherExtrusion.id, in: history)
        func topEdge(on body: EvaluatedBody, at height: Double) throws -> String {
            try body.edgeKey { points in
                points.count == 2 && points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - height) < 1e-8 }
            }
        }
        let stockEdge = try topEdge(on: stock, at: 8), otherEdge = try topEdge(on: other, at: 3)
        let fillet = try await add(.fillet(4), inputs: [.target(stock.version), .edge(stock.version, stockEdge)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.editFeature(fillet.id)
        await document.previewAndAssert()
        let rounded = try document.firstPreviewBody()

        document.toggleBodyPicking(for: .target)
        document.selectCurrent(.init(kind: .body, version: other.version, key: ""))
        XCTAssertEqual(document.command?.target, other.version)
        XCTAssertEqual(document.command?.replacingEdgeIndex, 0)
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.canPickInViewport)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version, other.version])

        document.selectCurrent(.init(kind: .edge, version: other.version, key: otherEdge))
        await document.waitUntilIdle()
        XCTAssertNil(document.command?.replacingEdgeIndex)
        XCTAssertEqual(document.command?.edgeSlots, [.init(body: other.version, key: otherEdge)])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.inputIssue)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === rounded.scene.solid)
        XCTAssertEqual(document.part.package.manifest, original)

        await document.changeAndAssertPreview { $0.amount = "1 mm" }
        let resized = try document.firstPreviewBody()
        XCTAssertEqual(resized.version, BodyVersion(other.id, fillet.id))
        document.applyPreview()
        XCTAssertEqual(document.part.active, [stock.id: stock.version, other.id: resized.version])
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(other.version), .edge(other.version, otherEdge)])
        document.undo()
        XCTAssertEqual(document.part.active, [stock.id: rounded.version, other.id: other.version])
    }

    @MainActor func testFilletKeepsTheLastValidPreviewWhenAddingAnotherFacePerimeter() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let bottom = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.fillet) { $0.amount = "5 mm" }
        document.beginFinishFaceEdgePicking(.outer)
        let topLookup = try XCTUnwrap(document.addFinishFaceEdges(top))
        await topLookup.value
        let topEdges = try XCTUnwrap(document.command?.edgeSlots)
        XCTAssertEqual(topEdges.count, 4)
        await document.previewAndAssert()
        let rounded = try document.firstPreviewBody()

        document.beginFinishFaceEdgePicking(.outer)
        XCTAssertNil(document.preview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        document.cancelCommand()
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === rounded.scene.solid)

        document.beginFinishFaceEdgePicking(.outer)
        let bottomLookup = try XCTUnwrap(document.addFinishFaceEdges(bottom))
        await bottomLookup.value
        await document.waitUntilIdle()
        XCTAssertNil(document.finishFaceEdgeScope)
        XCTAssertEqual(document.command?.edgeSlots.count, 8)
        XCTAssertNotNil(document.inputIssue)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === rounded.scene.solid)
        XCTAssertEqual(document.part.package.manifest, original)

        await document.changeAndAssertPreview { $0.amount = "2 mm" }
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.first?.id, stock.id)
        XCTAssertEqual(document.selectedRecord?.inputs.count, 9)
        document.undo()
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
    }

    @MainActor func testRevolveKeepsTheLastValidPreviewWhenAReplacementAxisCrossesItsProfile() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 6), thickness: 4, direction: .reverse)
        let profile = Feature.sketch(try .circle(center: Point2(10, 13), radius: 2), name: "Turning Profile")
        try await append(profile, to: history)
        func axis(at x: Double) throws -> String {
            try stock.edgeKey { points in
                points.count == 2 && points.allSatisfy { abs($0.x - x) < 1e-8 && abs($0.z) < 1e-8 }
            }
        }
        let outerAxis = try axis(at: 0), crossingAxis = try axis(at: 10)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.revolve) { $0.amount = "90 deg" }
        document.setRevolveAxisSource(.referenceEdge)
        document.setRevolveAxisEdge(stock.version, key: outerAxis)
        await document.previewAndAssert()
        let turned = try document.firstPreviewBody()
        XCTAssertEqual(turned.scene.properties.volume, 20 * .pi * .pi, accuracy: 1e-6)

        document.toggleRevolveAxisEdgePicking()
        XCTAssertNil(document.preview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        document.cancelCommand()
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === turned.scene.solid)

        document.toggleRevolveAxisEdgePicking()
        document.selectCurrent(.init(kind: .edge, version: stock.version, key: crossingAxis))
        await document.waitUntilIdle()
        XCTAssertFalse(document.isPickingRevolveAxisEdge)
        XCTAssertEqual(document.command?.revolveAxisEdge?.key, crossingAxis)
        XCTAssertNotNil(document.inputIssue)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === turned.scene.solid)
        XCTAssertEqual(document.part.package.manifest, original)

        document.toggleRevolveAxisEdgePicking()
        document.selectCurrent(.init(kind: .edge, version: stock.version, key: outerAxis))
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertEqual(document.selectedRecord?.inputs, [.profile(profile.id), .edge(stock.version, outerAxis)])
        XCTAssertEqual(document.part.active[stock.id], stock.version)
    }

    @MainActor func testSplitBodyKeepsTheLastValidResultWhileReplacingItsPlane() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(30, 20), thickness: 10)
        let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.bodySplit)
        await document.previewAndAssert()
        let halves = document.previewBodies
        XCTAssertEqual(halves.count, 2)
        for half in halves { XCTAssertEqual(half.scene.properties.volume, 3_000, accuracy: 1e-6) }

        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        XCTAssertNil(document.preview)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        document.cancelCommand()
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        for half in halves {
            XCTAssertTrue(document.previewBodies.contains { $0.scene.solid === half.scene.solid })
        }

        document.toggleModelPlaneFacePicking()
        document.selectCurrent(.init(kind: .face, version: stock.version, key: side))
        await document.waitUntilIdle()
        XCTAssertFalse(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.inputIssue)
        for half in halves {
            XCTAssertTrue(document.previewBodies.contains { $0.scene.solid === half.scene.solid })
        }
        XCTAssertEqual(document.part.package.manifest, original)

        document.setModelPlaneDatum(.yz)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 2)
        document.undo()
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
        XCTAssertEqual(document.part.package.manifest.features, original.features)
    }

    @MainActor func testPickingAlignmentReferencesDoesNotRebuildAnUnchangedPreview() async throws {
        let (history, moving, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 4)
        let profile = try Feature.rectSketch(Point2(25, 0), Point2(37, 12))
        let extrusion = Feature.extrude(profile.id, distance: 6)
        try await append([profile, extrusion], to: history)
        let fixed = try bodyFor(extrusion.id, in: history)
        let movingFace = try await moving.topFace(at: 4, geometry: geometry)
        let fixedFace = try await fixed.topFace(at: 6, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectBody(moving.id)
        document.beginAlignment(.faces)
        document.setAlignmentReference(movingFace.key, on: moving.version, role: .moving)
        document.setAlignmentReference(fixedFace.key, on: fixed.version, role: .fixed)
        await document.previewAndAssert()
        let settled = try XCTUnwrap(document.previewBodies.first { $0.id == moving.id })
        let authored = document.command

        document.toggleAlignmentReferencePicking(.moving)
        document.toggleAlignmentReferencePicking(.fixed)
        XCTAssertTrue(document.isPickingAlignmentReference(.fixed))
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.visibleGeometry.contains { $0.version == moving.version })
        document.cancelCommand()
        XCTAssertEqual(document.command, authored)
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first { $0.id == moving.id }?.scene.solid === settled.scene.solid)

        document.toggleAlignmentReferencePicking(.fixed)
        document.selectCurrent(.init(kind: .face, version: fixed.version, key: fixedFace.key))
        XCTAssertFalse(document.isPickingAlignmentReference(.fixed))
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first { $0.id == moving.id }?.scene.solid === settled.scene.solid)
    }

    @MainActor func testThreadReferencePickingRetainsLastValidPreviewUntilNewInputsSucceed() async throws {
        let history = makeHistory()
        var annulus = SketchDraft()
        try annulus.positionedCircle(center: .zero, radius: 5)
        try annulus.positionedCircle(center: .zero, radius: 2)
        let profile = Feature.sketch(annulus)
        try await append([profile, .extrude(profile.id, distance: 8)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        let stock = try document.firstBody()
        let baseline = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.thread)

        var walls: [Bool: String] = [:]
        for choice in document.threadWallChoices(on: stock.version) {
            document.setThreadReference(.wall, key: choice.key)
            await document.loadThreadRims(try XCTUnwrap(document.threadWallRequest))
            let rim = try XCTUnwrap(document.threadRimChoices.first)
            walls[rim.isInternal] = choice.key
        }
        let outer = try XCTUnwrap(walls[false]), inner = try XCTUnwrap(walls[true])
        document.setThreadReference(.wall, key: outer)
        await document.loadThreadRims(try XCTUnwrap(document.threadWallRequest))
        let start = try XCTUnwrap(document.threadRimChoices.max { $0.center.z < $1.center.z })
        document.setThreadReference(.rim, key: start.key)
        await document.previewAndAssert()
        let threaded = try document.firstPreviewBody()
        XCTAssertLessThan(threaded.scene.properties.volume, stock.scene.properties.volume)

        document.toggleThreadReferencePicking(.rim)
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.visibleGeometry.first?.scene.solid === stock.scene.solid)
        document.cancelCommand()
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threaded.scene.solid)

        document.toggleBodyPicking(for: .target)
        XCTAssertNil(document.preview)
        document.select(.init(kind: .body, version: stock.version, key: ""), additive: false, generation: document.viewportGeneration)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threaded.scene.solid)

        document.toggleThreadReferencePicking(.wall)
        document.select(.init(kind: .face, version: stock.version, key: inner), additive: false, generation: document.viewportGeneration)
        XCTAssertNil(document.threadReferencePick)
        XCTAssertEqual(document.command?.threadWall, inner)
        XCTAssertNil(document.command?.threadRim)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threaded.scene.solid)
        await document.loadThreadRims(try XCTUnwrap(document.threadWallRequest))
        let pilotRim = try XCTUnwrap(document.threadRimChoices.first)
        document.setThreadReference(.rim, key: pilotRim.key)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.inputIssue)
        XCTAssertTrue(document.visibleGeometry.first?.scene.solid === threaded.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.setThreadReference(.wall, key: outer)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threaded.scene.solid)
        XCTAssertFalse(document.canApplyPreview)
        await document.loadThreadRims(try XCTUnwrap(document.threadWallRequest))
        document.setThreadReference(.rim, key: start.key)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.visibleGeometry.first?.scene.solid === stock.scene.solid)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testLoftResultPreviewJoinsCutsAndReopensOnTheSameTarget() async throws {
        let service = geometry
        let (history, blank, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8, geometry: service)
        let cap = try await blank.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let frame = try await service.frame(of: cap, on: blank.scene.solid)
        let point = SIMD3<Double>(8, 8, 8) - frame.origin
        let drilling = try HoleParameters(frame: frame, center: Point2(simd_dot(point, frame.xDirection), simd_dot(point, frame.yDirection)),
                                          diameter: 4, depth: .blind(3))
        _ = try await add(.hole(drilling), inputs: [.target(blank.version), .face(blank.version, cap)], to: history)
        let stock = try firstBody(in: history)
        let lower = try await add(Feature.rectSketch(Point2(14, 9), Point2(26, 21), offset: 6), to: history)
        let upper = try await add(Feature.rectSketch(Point2(17, 12), Point2(23, 18), offset: 18), to: history)
        let detached = try await add(Feature.rectSketch(Point2(16, 11), Point2(24, 19), offset: 25), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let added = 10.0 / 3 * (121 + 66 + 36)
        let removed = 2.0 / 3 * (144 + 132 + 121)
        document.selectBody(stock.id)
        document.beginCommand(.loft)
        XCTAssertEqual(document.command?.mode, .newBody)
        await document.previewCommand {
            $0.mode = .join
            $0.loftProfiles = [lower.id, upper.id]
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), added, accuracy: 1e-7)
        let preview = try XCTUnwrap(document.preview?.result.bodies.first)
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(preview.scene.properties.maximum.z, 18, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, baseline)

        await document.previewCommand { $0.loftProfiles = [upper.id, detached.id] }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.preview?.result.bodies.first?.scene.mesh.id, preview.scene.mesh.id)
        XCTAssertEqual(document.part.package.manifest, baseline)

        await document.applyCommand { $0.loftProfiles = [lower.id, upper.id] }
        let joined = try document.firstBody()
        XCTAssertEqual(joined.id, stock.id)
        let joinedHole = try XCTUnwrap(BlueprintHolePath(from: stock.version, to: joined, in: document.part))
        let joinedCavityRetained = try await joinedHole.retainsCavity(using: service)
        XCTAssertTrue(joinedCavityRetained)
        let feature = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(feature.parameters.loftMode, .join)
        XCTAssertEqual(feature.inputs, [.target(stock.version), .profile(lower.id), .profile(upper.id)])

        document.editFeature(feature.id)
        XCTAssertEqual(document.command?.mode, .join)
        XCTAssertEqual(document.command?.target, stock.version)
        await document.previewCommand { $0.mode = .cut }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), removed, accuracy: 1e-7)
        document.applyPreview()
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters.loftMode, .join)
        document.redo()
        let replayed = try await saveAndReopenDocument(document, named: "Tapered Pocket.maccad", geometry: service).document
        XCTAssertEqual(replayed.part.package.manifest.features.last?.parameters.loftMode, .cut)
        let pocket = try replayed.firstBody()
        XCTAssertEqual(pocket.version, joined.version)
        XCTAssertEqual(pocket.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-7)
        XCTAssertEqual(pocket.scene.properties.maximum.z, 8, accuracy: 1e-7)
        let cutHole = try XCTUnwrap(BlueprintHolePath(from: stock.version, to: pocket, in: replayed.part))
        let cutCavityRetained = try await cutHole.retainsCavity(using: service)
        XCTAssertTrue(cutCavityRetained)
    }

    @MainActor func testMoveRotatePivotPreviewReopensWithNamedWorldCoordinatesAndRetainsHole() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(24, 16), origin: Point2(20, 10), thickness: 6, geometry: service)
        let point = try DocumentParameter(name: "pivot_x", kind: .length, formula: .init("25 mm", unit: .mm))
        try await setParameters([point], in: history)
        let support = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 6, geometry: service)
        let frame = try await service.frame(of: support, on: stock.scene.solid)
        let delta = SIMD3<Double>(32, 18, 6) - frame.origin
        let hole = try HoleParameters(frame: frame, center: Point2(simd_dot(delta, frame.xDirection), simd_dot(delta, frame.yDirection)),
                                      diameter: 4, depth: .throughAll)
        let drilling = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support)], to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        XCTAssertEqual(document.command?.transformPivot, .origin)
        document.setTransformPivot(.centroid)
        await document.previewCommand { $0.rotation = ["0", "0", "90"] }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let centroid = try XCTUnwrap(document.viewportTransformPivot)
        assertDistance(centroid.point, SIMD3(32, 18, 3), accuracy: 1e-8)
        let centered = try XCTUnwrap(document.preview?.result.bodies.first)
        assertDistance(centered.scene.properties.minimum, SIMD3(24, 6, 0), accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.setTransformPivot(.custom)
        let custom = try XCTUnwrap(document.command)
        let pivotX = try XCTUnwrap(ModelNumericInput(.pivot(0), for: custom, sketchSpace: .datum))
        let pivotY = try XCTUnwrap(ModelNumericInput(.pivot(1), for: custom, sketchSpace: .datum))
        await document.previewCommand { draft in
            pivotX.setText("pivot_x", in: &draft)
            pivotY.setText("10", in: &draft)
            draft.translation = ["3", "0", "0"]
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        assertDistance(try XCTUnwrap(document.viewportTransformPivot).point, SIMD3(25, 10, 0), accuracy: 1e-8)
        let valid = try XCTUnwrap(document.preview?.result.bodies.first)
        assertDistance(valid.scene.properties.minimum, SIMD3(12, 5, 0), accuracy: 1e-7)
        await document.previewCommand { pivotX.setText("100001", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.inputIssue?.fields.contains(.pivot(0)) == true, document.error ?? "")
        XCTAssertEqual(document.viewportTransformPivot?.title, "Preview pivot")
        XCTAssertEqual(document.preview?.result.bodies.first?.scene.mesh.id, valid.scene.mesh.id)
        await document.applyCommand { pivotX.setText("pivot_x", in: &$0) }
        let applied = try document.firstBody()
        XCTAssertEqual(applied.id, original.id)
        XCTAssertEqual(applied.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.part.bodies.first?.version, original.version)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Pivoted Flange.maccad", geometry: service).document
        let retained = try reopened.firstBody()
        let source = BodyVersion(stock.id, drilling.id)
        let path = try XCTUnwrap(BlueprintHolePath(from: source, to: retained, in: reopened.part))
        let verified = try await path.retainsCavity(using: service)
        XCTAssertTrue(verified)
        let circle = try XCTUnwrap(retained.scene.mesh.circularEdges.first {
            simd_distance(retained.scene.mesh.worldPoint($0.center), SIMD3(20, 17, 6)) < 1e-7
        })
        XCTAssertEqual(circle.radius, 2, accuracy: 1e-8)
        reopened.editFeature(applied.version.featureId)
        let draft = try XCTUnwrap(reopened.command)
        XCTAssertEqual(draft.transformPivot, .custom)
        let field = try XCTUnwrap(ModelNumericInput(.pivot(0), for: draft, sketchSpace: .datum))
        XCTAssertEqual(field.text(in: draft), "pivot_x")
    }

    @MainActor func testBulkBodyVisibilityUsesOneUndoAndPreservesAssemblyGeometry() async throws {
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let document = try await openSTEPDocument(at: source)
        await document.openSTEP(source).value
        document.assertCleanImport()
        let baseline = document.part.package.manifest
        let bodies = document.part.bodies, ids = Set(bodies.map(\.id))
        let importedAssembly = try XCTUnwrap(baseline.features.first?.id)
        let group = try XCTUnwrap(document.assemblyNavigator.groups[.init(importFeature: importedAssembly, path: [])])
        let filter = NavigatorFilter("carrier b")
        let matches = Set(ids.filter { filter.matchesAssembly(document.assemblyNavigator.labelsByBody[$0] ?? [], visibility: "Visible") })
        let firstGroupMatches = matches.intersection(group.bodies)
        XCTAssertEqual(ids.count, 6)
        XCTAssertEqual(group.bodies.count, 3)
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(firstGroupMatches.count, 1)
        let camera = document.camera

        document.setBodyVisibility(false, for: firstGroupMatches)
        let filtered = ids.subtracting(firstGroupMatches)
        XCTAssertEqual(Set(document.exportScope().visibleBodies.map(\.id)), filtered)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertFalse(document.canSetBodyVisibility(false, for: firstGroupMatches))
        document.setBodyVisibility(false, for: firstGroupMatches)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.setBodyVisibility(false, for: group.bodies)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids.subtracting(group.bodies))
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 2)
        document.undo()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), filtered)
        document.redo()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids.subtracting(group.bodies))
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        for body in document.part.bodies {
            let before = try XCTUnwrap(bodies.first { $0.version == body.version })
            XCTAssertTrue(body.scene.solid === before.scene.solid)
            XCTAssertEqual(body.scene.mesh.id, before.scene.mesh.id)
        }

        let unrelated = ids.subtracting(group.bodies)
        document.isolateBodies(unrelated)
        document.setAllBodiesVisible(true)
        XCTAssertTrue(document.showsBodyIsolation)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), unrelated)
        XCTAssertEqual(Set(document.exportScope().visibleBodies.map(\.id)), ids)
        document.exitBodyIsolation()
        document.setAllBodiesVisible(false)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertFalse(document.canSetAllBodiesVisible(false))
        document.undo()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids)

        document.setBodyVisibility(false, for: matches)
        let saved = try await saveAndReopenDocument(document, named: "Assembly Visibility.maccad").document
        XCTAssertEqual(Set(saved.visibleGeometry.map(\.id)), ids.subtracting(matches))
        XCTAssertEqual(saved.part.package.manifest.features, baseline.features)
    }

    @MainActor func testScaleBodyPreviewReopensWithNamedFactorAndKeepsItsBodyIdentity() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 12), origin: Point2(10, 4), thickness: 8, geometry: service)
        let ratio = try DocumentParameter(name: "size_ratio", kind: .number, formula: .init("1.5", unit: .mm))
        let pivotX = try DocumentParameter(name: "pivot_x", kind: .length, formula: .init("5 mm", unit: .mm))
        try await setParameters([ratio, pivotX], in: history)
        let support = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let frame = try await service.frame(of: support, on: stock.scene.solid)
        let local = SIMD3<Double>(20, 10, 8) - frame.origin
        let hole = try HoleParameters(frame: frame, center: Point2(simd_dot(local, frame.xDirection), simd_dot(local, frame.yDirection)),
                                      diameter: 4, depth: .throughAll)
        try await append(Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support)]), to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package)
        let baseline = document.part.package.manifest
        XCTAssertEqual(CommandSearch.Command.matching("Scale Body", in: document).first, .modeling(.bodyScale))
        document.beginCommand(.bodyScale)
        XCTAssertEqual(document.command?.transformPivot, .centroid)
        await document.previewAndAssert()
        let doubled = try XCTUnwrap(document.preview?.result.bodies.first)
        assertDistance(try XCTUnwrap(document.viewportTransformPivot).point, SIMD3(20, 10, 4), accuracy: 1e-8)
        XCTAssertEqual(doubled.scene.properties.volume, original.scene.properties.volume * 8, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.previewCommand { $0.amount = "1" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.inputIssue?.fields.contains(.amount) == true, document.error ?? "")
        XCTAssertEqual(document.preview?.result.bodies.first?.scene.mesh.id, doubled.scene.mesh.id)
        XCTAssertEqual(document.viewportTransformPivot?.title, "Preview pivot")

        document.setTransformPivot(.custom)
        let draft = try XCTUnwrap(document.command)
        let x = try XCTUnwrap(ModelNumericInput(.pivot(0), for: draft, sketchSpace: .datum))
        let factor = try XCTUnwrap(ModelNumericInput(.amount, for: draft, sketchSpace: .datum))
        XCTAssertEqual(factor.kind.parameterKind, .number)
        await document.applyCommand {
            factor.setText("size_ratio", in: &$0)
            x.setText("pivot_x", in: &$0)
        }
        let scaled = try document.firstBody()
        let feature = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(scaled.id, original.id)
        XCTAssertEqual(feature.inputs, [.target(original.version)])
        XCTAssertEqual(Set(feature.expressions.map(\.field)), [.amount, .pivot(0)])
        let path = try XCTUnwrap(BlueprintHolePath(from: original.version, to: scaled, in: document.part))
        XCTAssertEqual(path.lengthScale, 1.5)
        let retained = try await path.retainsCavity(using: service)
        XCTAssertTrue(retained)
        document.undo()
        XCTAssertEqual(document.part.active[original.id], original.version)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Scaled Body.maccad", geometry: service).document
        let replayed = try reopened.firstBody()
        XCTAssertEqual(replayed.version, scaled.version)
        assertDistance(replayed.scene.properties.minimum, SIMD3(12.5, 6, 0), accuracy: 1e-7)
        assertDistance(replayed.scene.properties.maximum, SIMD3(42.5, 24, 12), accuracy: 1e-7)
        XCTAssertEqual(replayed.scene.properties.volume, original.scene.properties.volume * 3.375, accuracy: 1e-6)
        XCTAssertTrue(replayed.scene.mesh.circularEdges.contains { abs($0.radius - 3) <= 1e-7 })
        reopened.editFeature(feature.id)
        XCTAssertEqual(reopened.command?.amount, "size_ratio")
    }

    @MainActor func testAppearancePresetUpdatesImportedBodyWithoutChangingExportColor() async throws {
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let document = try await openSTEPDocument(at: source)
        let body = try XCTUnwrap(document.part.bodies.first { $0.rgba != nil })
        let id = body.id
        let baseline = document.part.package.manifest
        let camera = document.camera

        XCTAssertEqual(document.bodyAppearance(for: id), .default)
        XCTAssertTrue(document.viewportAppearancePresets.isEmpty)
        document.selectBody(id)
        document.setBodyAppearance(.steel, for: id)
        XCTAssertEqual(document.viewportAppearancePresets, [id: .steel])
        XCTAssertEqual(document.focusedBody?.id, id)
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.setBodyAppearance(.steel, for: id)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)

        let current = try XCTUnwrap(document.part.versions[body.version])
        XCTAssertTrue(current.scene.solid === body.scene.solid)
        XCTAssertEqual(current.scene.mesh.id, body.scene.mesh.id)
        XCTAssertEqual(current.scene.properties.volume, body.scene.properties.volume)
        XCTAssertEqual(document.exportScope().bodies.first(where: { $0.id == id })?.item.rgba, body.rgba)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)

        document.setBodyAppearance(.default, for: id)
        XCTAssertTrue(document.viewportAppearancePresets.isEmpty)
        document.undo()
        XCTAssertEqual(document.bodyAppearance(for: id), .steel)
        document.redo()
        XCTAssertEqual(document.bodyAppearance(for: id), .default)
        document.setBodyAppearance(.aluminum, for: id)
        let reopened = try await saveAndReopenDocument(document, named: "Colored Assembly.maccad").document
        XCTAssertEqual(reopened.viewportAppearancePresets, [id: .aluminum])
        XCTAssertEqual(reopened.exportScope().bodies.first(where: { $0.id == id })?.item.rgba, body.rgba)
    }

    @MainActor func testVertexToEdgeDistanceUsesCompatibleSelectionAndSignedWitnesses() async throws {
        let service = geometry
        let (history, _, stock) = try await makeStockHistory(size: Point2(12, 8), thickness: 6, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(16, 2), Point2(25, 5)), to: history)
        let probe = try await add(Feature.extrude(profile.id, distance: 3), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let stockBody = try bodyFor(stock.id, in: document.part), probeBody = try bodyFor(probe.id, in: document.part)
        let mesh = stockBody.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].allSatisfy {
                let p = mesh.worldPoint($0)
                return abs(p.z - 6) < 1e-8 && abs(p.x - 12) < 1e-8
            }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        let edgePick = SceneDocument.Pick(kind: .edge, version: stockBody.version, key: key)
        let point = SIMD3<Double>(16, 2, 3), target = probeBody.scene.mesh
        let corner = try XCTUnwrap(target.corners.firstIndex { simd_distance(target.worldPoint($0), point) < 1e-8 })
        let vertex = SceneDocument.Pick(kind: .vertex, version: probeBody.version, key: "", meshOrdinal: UInt32(corner + 1))
        func reading() async throws -> MeasurementReading {
            try await waitForObservation("vertex-to-edge reading") {
                if case .reading(let result) = document.measurement { return result }
                return nil
            }
        }
        document.select(edgePick, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(CommandSearch.Command.matching("Measure Vertex to Edge", in: document).first, .measureVertexEdgeDistance)
        document.measureVertexEdgeDistance()
        XCTAssertEqual(document.picks, [edgePick])
        XCTAssertEqual(document.measurementPickKind, .vertex)
        document.select(vertex, additive: true, generation: document.viewportGeneration)
        let edgeFirst = try await reading()
        XCTAssertEqual(edgeFirst.magnitude, 5, accuracy: 1e-8)
        assertDistance(try XCTUnwrap(edgeFirst.span).delta, SIMD3(4, 0, -3), accuracy: 1e-8)

        document.select(vertex, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.measurementPickKind, .edge)
        document.select(edgePick, additive: true, generation: document.viewportGeneration)
        let vertexFirst = try await reading()
        assertDistance(try XCTUnwrap(vertexFirst.span).delta, SIMD3(-4, 0, 3), accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testRotateSketchCurvesTransportsNamedAnchorsAndRebuildsTheSameSolid() async throws {
        let history = makeHistory()
        let stockX = try DocumentParameter(name: "stock_x", kind: .length, formula: .init("7 mm", unit: .mm))
        let stockY = try DocumentParameter(name: "stock_y", kind: .length, formula: .init("4 mm", unit: .mm))
        let turn = try DocumentParameter(name: "quarter_turn", kind: .angle, formula: .init("90 deg", unit: .mm))
        try await setParameters([stockX, stockY, turn], in: history)
        var draft = SketchDraft()
        let lines = try draft.rectangle(Point2(7, -6), Point2(19, 2), dimensioned: true)
        let anchor = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let x = SketchDimensionField.coordinate(anchor.id, 0), y = SketchDimensionField.coordinate(anchor.id, 1)
        let profile = try Feature(.sketch(.init(frame: .init(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(x), formula: .init("stock_x", unit: .mm)),
                                                .init(field: .sketchDimension(y), formula: .init("stock_y - 1", unit: .cm))])
        try await append([profile, Feature.extrude(profile.id, distance: 6)], to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package)
        let baseline = document.part.package.manifest
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch)
        document.selectAllSketchCurves()
        XCTAssertEqual(CommandSearch.Command.matching("Rotate Sketch Curves", in: document).first, .sketchRotate)
        document.beginSketchRotation()
        document.toggleSketchPivotPicking()
        document.setSketchTransformPivot(Point2(2, 3))
        XCTAssertEqual(document.sketchTransformPivot, Point2(2, 3))
        document.setSketchTransformAmount("quarter_turn")
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        let preview = try XCTUnwrap(document.sketchMove?.preview)
        XCTAssertEqual(preview.source, Set(lines))
        XCTAssertEqual(preview.session.draft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(try preview.session.dimensionFormulas[x]?.references(), ["stock_y"])
        XCTAssertEqual(try preview.session.dimensionFormulas[y]?.references(), ["stock_x"])
        XCTAssertEqual(preview.session.draft.constraints.first { $0.id == anchor.id }?.value, .point(Point2(11, 8)))
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.toggleSketchPivotPicking()
        XCTAssertTrue(document.sketchMove?.pickingPivot == true)
        XCTAssertNil(document.sketchGeometryPreview, "The pivot picker snaps to the input sketch and must display it.")
        XCTAssertEqual(document.sketchMove?.preview?.session.draft, preview.session.draft)
        XCTAssertFalse(document.canApplySketchMove)
        document.cancelCommand()
        XCTAssertEqual(document.sketchGeometryPreview?.session.draft, preview.session.draft)
        XCTAssertTrue(document.canApplySketchMove, "Canceling a pivot pick restores the ready preview.")

        document.setSketchTransformAmount("45")
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchMove)
        XCTAssertTrue(document.error?.contains("90°") == true, document.error ?? "")
        XCTAssertEqual(document.sketchMove?.preview?.session.draft, preview.session.draft)
        document.setSketchTransformAmount("quarter_turn")
        document.previewSketchMove()
        await document.waitUntilIdle()
        document.applySketchMove()
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
        await document.finishSketchAndWait()

        func checkSolid(_ document: SceneDocument, y: Double) throws {
            let solid = try document.firstBody()
            XCTAssertEqual(solid.version, original.version)
            XCTAssertEqual(solid.scene.properties.volume, 576, accuracy: 1e-7)
            assertDistance(solid.scene.properties.minimum, SIMD3(3, y, 0), accuracy: 1e-7)
            assertDistance(solid.scene.properties.maximum, SIMD3(11, y + 12, 6), accuracy: 1e-7)
        }
        try checkSolid(document, y: 8)
        let reopened = try await saveAndReopenDocument(document, named: "Rotated Stock.maccad").document
        try checkSolid(reopened, y: 8)
        var changed = reopened.part.package.manifest
        let shiftedX = try DocumentParameter(name: "stock_x", kind: .length, formula: .init("9 mm", unit: .mm))
        changed.setParameters([shiftedX, stockY, turn])
        reopened.beginParameterEditing()
        reopened.previewParameterChanges(changed)
        await reopened.waitUntilIdle()
        XCTAssertTrue(reopened.canApplyParameterPreview(changed), reopened.error ?? "")
        reopened.applyParameterPreview(changed)
        try checkSolid(reopened, y: 10)
    }

    @MainActor func testAngledDimensionedSlotReplaysNamedBearingAndPreservesItsSolid() async throws {
        let history = makeHistory(), center = Point2(10, 12), span = 25.0, radius = 4.0, depth = 6.0
        func bearing(_ degrees: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "slot_bearing", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
        }
        var draft = SketchDraft()
        XCTAssertThrowsError(try draft.positionedSlot(firstCenter: center, centerDistance: span, radius: radius, angle: 0))
        XCTAssertTrue(draft.entities.isEmpty)
        let dimensions = try draft.positionedSlot(firstCenter: center, centerDistance: span, radius: radius, angle: 35 * .pi / 180)
        let angle = try XCTUnwrap(dimensions.angle)
        let sketch = try Feature(.sketch(.init(frame: .init(.xy), draft: draft)), inputs: [.datum(.xy)],
                                 expressions: [.init(field: .sketchDimension(.scalar(angle)), formula: .init("slot_bearing", unit: .mm))])
        let extrude = Feature.extrude(sketch.id, distance: depth)
        try await setParameters([bearing(35)], in: history)
        try await append([sketch, extrude], to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package)

        func check(_ document: SceneDocument, degrees: Double) throws {
            let solved = try XCTUnwrap(document.part.sketches[sketch.id]?.solution)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(solved.sketch.entities.map(\.id), draft.entities.map(\.id))
            let radians = degrees * .pi / 180
            let axis = Point2(cos(radians), sin(radians)), far = center + span * axis
            let outline = solved.sketch.entities.filter { !$0.construction }.map(\.curve)
            XCTAssertEqual(outline.count, 4)
            for (index, expected) in [(1, far), (3, center)] {
                guard case .arc(let cap, let r, _, let sweep) = outline[index] else { return XCTFail("Expected a slot cap") }
                XCTAssertLessThan(simd_distance(cap, expected), 1e-6)
                XCTAssertEqual(r, radius, accuracy: 1e-6)
                XCTAssertEqual(sweep, .pi, accuracy: 1e-6)
                let side = outline[index - 1]
                guard case .line(let start, let end) = side else { return XCTFail("Expected a straight slot side") }
                XCTAssertEqual(simd_length(end - start), span, accuracy: 1e-6)
                XCTAssertEqual(simd_dot(end - start, end - cap), 0, accuracy: 1e-5)
            }
            let solid = try document.firstBody()
            XCTAssertEqual(solid.version, original.version)
            XCTAssertEqual(solid.scene.properties.volume, (2 * radius * span + .pi * radius * radius) * depth, accuracy: 1e-5)
            assertDistance(solid.scene.properties.minimum,
                           SIMD3(min(center.x, far.x) - radius, min(center.y, far.y) - radius, 0), accuracy: 1e-6)
            assertDistance(solid.scene.properties.maximum,
                           SIMD3(max(center.x, far.x) + radius, max(center.y, far.y) + radius, depth), accuracy: 1e-6)
        }

        document.editFeature(sketch.id)
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned Slot", in: document).first, .dimensionedSlot)
        document.cancelSketchEditing()
        try check(document, degrees: 35)
        var changed = document.part.package.manifest
        changed.setParameters([try bearing(115)])
        document.beginParameterEditing()
        document.previewParameterChanges(changed)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyParameterPreview(changed), document.error ?? "")
        document.applyParameterPreview(changed)
        try check(document, degrees: 115)
        document.undo()
        try check(document, degrees: 35)
        document.redo()
        try check(document, degrees: 115)
        let reopened = try await saveAndReopenDocument(document, named: "Angled Slot.maccad").document
        try check(reopened, degrees: 115)
        XCTAssertEqual(reopened.part.package.manifest.features.first { $0.id == sketch.id }?.expressions,
                       try boundExpressions(sketch.expressions, to: history.current.package.manifest))
    }

    @MainActor func testScaleSketchCurvesPreservesNamedDimensionsAndReplaysSameBody() async throws {
        let history = makeHistory()
        let stockX = try DocumentParameter(name: "stock_x", kind: .length, formula: .init("7 mm", unit: .mm))
        let width = try DocumentParameter(name: "stock_width", kind: .length, formula: .init("12 mm", unit: .mm))
        let ratio = try DocumentParameter(name: "stock_scale", kind: .number, formula: .init("1.5", unit: .mm))
        try await setParameters([stockX, width, ratio], in: history)
        var draft = SketchDraft()
        let lines = try draft.rectangle(Point2(7, 4), Point2(19, 12), dimensioned: true)
        let firstLine = try XCTUnwrap(lines.first)
        let anchor = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let length = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs == [SketchRef(firstLine, .entity)] })
        let x = SketchDimensionField.coordinate(anchor.id, 0), span = SketchDimensionField.scalar(length.id)
        let profile = try Feature(.sketch(.init(frame: .init(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(x), formula: .init("stock_x", unit: .mm)),
                                                .init(field: .sketchDimension(span), formula: .init("stock_width", unit: .mm))])
        try await append([profile, .extrude(profile.id, distance: 6)], to: history)
        let original = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package)
        let baseline = document.part.package.manifest

        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch)
        document.selectAllSketchCurves()
        XCTAssertEqual(CommandSearch.Command.matching("Scale Sketch Curves", in: document).first, .sketchScale)
        document.beginSketchScale()
        document.toggleSketchPivotPicking()
        document.setSketchTransformPivot(Point2(2, 3))
        document.setSketchTransformAmount("stock_scale")
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        let preview = try XCTUnwrap(document.sketchMove?.preview)
        XCTAssertEqual(document.sketchTransformPivot, Point2(2, 3))
        XCTAssertEqual(preview.source, Set(lines))
        XCTAssertEqual(preview.session.draft.entities.map(\.id), before.draft.entities.map(\.id))
        XCTAssertEqual(try preview.session.dimensionFormulas[x]?.references(), ["stock_x"])
        XCTAssertEqual(try preview.session.dimensionFormulas[span]?.references(), ["stock_width"])
        XCTAssertEqual(preview.session.draft.constraints.first { $0.id == anchor.id }?.value, .point(Point2(9.5, 4.5)))
        XCTAssertEqual(preview.session.draft.constraints.first { $0.id == length.id }?.value, .scalar(18))
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.toggleSketchPivotPicking()
        XCTAssertNil(document.sketchGeometryPreview)
        let inputAnchor = try XCTUnwrap(before.draft.point(SketchRef(firstLine, .start)))
        document.setSketchTransformPivot(inputAnchor)
        XCTAssertEqual(document.sketchTransformPivot, inputAnchor)
        XCTAssertEqual(document.sketchGeometryPreview?.session.draft, preview.session.draft)
        XCTAssertFalse(document.canApplySketchMove, "A different pivot makes the restored preview stale.")
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        assertDistance(try XCTUnwrap(document.sketchGeometryPreview?.session.draft.point(SketchRef(firstLine, .start))),
                       inputAnchor, accuracy: SketchSolver.linearTolerance)

        document.toggleSketchPivotPicking()
        document.setSketchTransformPivot(Point2(2, 3))
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")

        document.setSketchTransformAmount("0")
        document.previewSketchMove()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplySketchMove)
        XCTAssertEqual(document.sketchMove?.preview?.session.draft, preview.session.draft)
        document.setSketchTransformAmount("stock_scale")
        document.previewSketchMove()
        await document.waitUntilIdle()
        document.applySketchMove()
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before.draft)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
        await document.finishSketchAndWait()

        let reopened = try await saveAndReopenDocument(document, named: "Scaled Stock.maccad").document
        let scaled = try reopened.firstBody()
        XCTAssertEqual(scaled.version, original.version)
        XCTAssertEqual(scaled.scene.properties.volume, 1296, accuracy: 1e-7)
        assertDistance(scaled.scene.properties.minimum, SIMD3(9.5, 4.5, 0), accuracy: 1e-7)
        assertDistance(scaled.scene.properties.maximum, SIMD3(27.5, 16.5, 6), accuracy: 1e-7)

        var changed = reopened.part.package.manifest
        let wider = try DocumentParameter(name: "stock_width", kind: .length, formula: .init("14 mm", unit: .mm))
        changed.setParameters([stockX, wider, ratio])
        reopened.beginParameterEditing()
        reopened.previewParameterChanges(changed)
        await reopened.waitUntilIdle()
        XCTAssertTrue(reopened.canApplyParameterPreview(changed), reopened.error ?? "")
        reopened.applyParameterPreview(changed)
        let replayed = try reopened.firstBody()
        XCTAssertEqual(replayed.version, original.version)
        XCTAssertEqual(replayed.scene.properties.volume, 1512, accuracy: 1e-7)
        assertDistance(replayed.scene.properties.maximum, SIMD3(30.5, 16.5, 6), accuracy: 1e-7)
    }

    @MainActor func testVertexToFaceDistancePreservesPreselectionAndPickOrder() async throws {
        let service = geometry
        let (history, _, stock) = try await makeStockHistory(size: Point2(12, 8), thickness: 6, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(16, 2), Point2(25, 5)), to: history)
        let probe = try await add(Feature.extrude(profile.id, distance: 3), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let stockBody = try bodyFor(stock.id, in: document.part)
        let probeBody = try bodyFor(probe.id, in: document.part)
        let faceKey = try await stockBody.planarFace(normal: SIMD3(1, 0, 0), offset: 12, geometry: service)
        let face = SceneDocument.Pick(kind: .face, version: stockBody.version, key: faceKey)
        let mesh = probeBody.scene.mesh
        let offset = try XCTUnwrap(mesh.corners.firstIndex { simd_distance(mesh.worldPoint($0), SIMD3(16, 2, 3)) < 1e-8 })
        let vertex = SceneDocument.Pick(kind: .vertex, version: probeBody.version, key: "", meshOrdinal: UInt32(offset + 1))

        func reading() async throws -> MeasurementReading {
            for _ in 0..<200 {
                if case .reading(let result) = document.measurement { return result }
                if case .failed(let message) = document.measurement { throw SketchError.invalid(message) }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw SketchError.invalid("The vertex-to-face reading did not complete.")
        }

        document.select(face, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(CommandSearch.Command.matching("Measure Vertex to Face", in: document).first, .measureVertexFaceDistance)
        document.measureVertexFaceDistance()
        XCTAssertEqual(document.distanceSource, .vertexFace)
        XCTAssertEqual(document.picks, [face])
        XCTAssertEqual(document.measurementPickKind, .vertex)
        document.select(vertex, additive: true, generation: document.viewportGeneration)
        let initial = try await reading()
        XCTAssertEqual(initial.magnitude, 4, accuracy: 1e-8)
        let initialSpan = try XCTUnwrap(initial.span)
        assertDistance(initialSpan.first, SIMD3(12, 2, 3), accuracy: 1e-8)
        assertDistance(initialSpan.delta, SIMD3(4, 0, 0), accuracy: 1e-8)

        document.select(vertex, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.measurementPickKind, .face)
        document.select(face, additive: true, generation: document.viewportGeneration)
        let reversed = try await reading()
        assertDistance(try XCTUnwrap(reversed.span).delta, SIMD3(-4, 0, 0), accuracy: 1e-8)
        document.select(face, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [vertex])
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testEdgeToFaceDistanceKeepsPreselectedFaceAndSignedPickOrder() async throws {
        let service = geometry
        let (history, _, firstExtrusion) = try await makeStockHistory(size: Point2(12, 8), thickness: 6, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(16, 0), Point2(25, 8)), to: history)
        let secondExtrusion = try await add(Feature.extrude(profile.id, distance: 6), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let a = try bodyFor(firstExtrusion.id, in: document.part), b = try bodyFor(secondExtrusion.id, in: document.part)
        let faceKey = try await a.planarFace(normal: SIMD3(1, 0, 0), offset: 12, geometry: service)
        let face = SceneDocument.Pick(kind: .face, version: a.version, key: faceKey)
        let mesh = b.scene.mesh

        func topEdge(atY y: Double) throws -> SceneDocument.Pick {
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].allSatisfy { position in
                    let point = mesh.worldPoint(position)
                    return abs(point.y - y) < 1e-8 && abs(point.z - 6) < 1e-8
                }
            })
            return .init(kind: .edge, version: b.version, key: "", meshOrdinal: edge.key)
        }

        func reading() async throws -> MeasurementReading {
            for _ in 0..<200 {
                if case .reading(let result) = document.measurement { return result }
                if case .failed(let message) = document.measurement { throw SketchError.invalid(message) }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw SketchError.invalid("The edge-to-face reading did not complete.")
        }

        let front = try topEdge(atY: 0), back = try topEdge(atY: 8)
        document.select(face, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(CommandSearch.Command.matching("Measure Edge to Face", in: document).first, .measureEdgeFaceDistance)
        document.measureEdgeFaceDistance()
        XCTAssertEqual(document.distanceSource, .edgeFace)
        XCTAssertEqual(document.picks, [face])
        XCTAssertEqual(document.measurementPickKind, .edge)
        document.select(front, additive: true, generation: document.viewportGeneration)
        let initial = try await reading()
        XCTAssertEqual(initial.magnitude, 4, accuracy: 1e-8)
        assertDistance(try XCTUnwrap(initial.span).delta, SIMD3(4, 0, 0), accuracy: 1e-8)

        document.select(back, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [face, back])
        let replaced = try await reading()
        assertDistance(try XCTUnwrap(replaced.span).second, SIMD3(16, 8, 6), accuracy: 1e-8)

        document.clearMeasurementSelection()
        document.select(front, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.measurementPickKind, .face)
        document.select(face, additive: true, generation: document.viewportGeneration)
        let reverse = try await reading()
        assertDistance(try XCTUnwrap(reverse.span).delta, SIMD3(-4, 0, 0), accuracy: 1e-8)

        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testEdgeDistanceKeepsPreselectionAndDoesNotChangeThePart() async throws {
        let service = geometry
        let (history, _, firstExtrusion) = try await makeStockHistory(size: Point2(12, 8), thickness: 6.35, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(16, 0), Point2(25, 8)), to: history)
        let secondExtrusion = try await add(Feature.extrude(profile.id, distance: 6.35), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest

        func topFrontEdge(on body: EvaluatedBody) throws -> DisplayMesh.Edge {
            let mesh = body.scene.mesh
            return try XCTUnwrap(mesh.edges.first { edge in
                edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].allSatisfy { local in
                    let point = mesh.worldPoint(local)
                    return abs(point.y) < 1e-7 && abs(point.z - 6.35) < 1e-7
                }
            })
        }

        let first = try bodyFor(firstExtrusion.id, in: document.part)
        let second = try bodyFor(secondExtrusion.id, in: document.part)
        let firstEdge = try topFrontEdge(on: first), secondEdge = try topFrontEdge(on: second)
        let a = SceneDocument.Pick(kind: .edge, version: first.version,
                                   key: try XCTUnwrap(first.scene.mesh.edgeReferences[firstEdge.key]))
        let b = SceneDocument.Pick(kind: .edge, version: second.version, key: "", meshOrdinal: secondEdge.key)
        document.select(a, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(CommandSearch.Command.matching("Measure Edge Distance", in: document).first, .measureEdgeDistance)
        document.measureEdgeDistance()
        XCTAssertEqual(document.distanceSource, .edges)
        XCTAssertEqual(document.measurementPickKind, .edge)
        XCTAssertEqual(document.picks, [a])

        let face = SceneDocument.Pick(kind: .face, version: first.version, key: "", meshOrdinal: 1)
        document.select(face, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [a])
        document.select(b, additive: true, generation: document.viewportGeneration)
        for _ in 0..<200 {
            if document.measurement != .ready && document.measurement != .working { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .reading(let reading) = document.measurement else {
            return XCTFail("Expected a distance reading, received \(document.measurement).")
        }
        XCTAssertEqual(reading.mode, .distance)
        XCTAssertEqual(reading.magnitude, 4, accuracy: 1e-8)
        let span = try XCTUnwrap(reading.span)
        XCTAssertLessThan(simd_distance(span.first, SIMD3(12, 0, 6.35)), 1e-8)
        XCTAssertLessThan(simd_distance(span.second, SIMD3(16, 0, 6.35)), 1e-8)
        document.setDistanceSource(.faces)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    func testParameterScrubbingPreservesAuthoringUnitsAndDependencies() throws {
        let locale = Locale(identifier: "en_US_POSIX")
        func value(_ formula: ParameterFormula, as kind: ParameterKind, parameters: [String: ParameterValue] = [:]) throws -> Double {
            try formula.evaluate(as: kind) { try XCTUnwrap(parameters[$0]) }
        }
        let explicit = try ParameterFormula("- .5in", unit: .cm, locale: locale)
        let twoInches = try explicit.adjusted(from: -12.7, to: 50.8, as: .length)
        XCTAssertEqual(twoInches.text, "2in")
        XCTAssertEqual(twoInches.lengthUnit, .cm)
        XCTAssertEqual(try value(twoInches, as: .length), 50.8)
        let implicit = try ParameterFormula("4", unit: .cm, locale: locale)
        let shortLength = try implicit.adjusted(from: 40, to: 12.5, as: .length)
        XCTAssertEqual(shortLength.text, "1.25")
        XCTAssertEqual(try value(shortLength, as: .length), 12.5)
        let angle = try ParameterFormula("+ 1.25e1°", unit: .mm, locale: locale)
        let quarterTurn = try angle.adjusted(from: value(angle, as: .angle), to: -.pi / 2, as: .angle)
        XCTAssertEqual(quarterTurn.text, "-90°")
        XCTAssertEqual(try value(quarterTurn, as: .angle), -.pi / 2)
        let tinyAngle = try ParameterFormula("0 rad", unit: .mm, locale: locale).adjusted(from: 0, to: 1e-9, as: .angle)
        XCTAssertEqual(tinyAngle.text, "0.000000001 rad")
        XCTAssertEqual(try value(tinyAngle, as: .angle), 1e-9)
        let computed = try ParameterFormula("beam2 / 2 + 1", unit: .cm, locale: locale)
        let adjustment = try computed.adjusted(from: 20, to: 17.5, as: .length)
        XCTAssertEqual(adjustment.text, "beam2 / 2 + 1 - 2.5 mm")
        XCTAssertEqual(adjustment.lengthUnit, .cm)
        XCTAssertEqual(try adjustment.references(), ["beam2"])
        XCTAssertEqual(try value(adjustment, as: .length, parameters: ["beam2": .init(kind: .length, value: 20)]), 17.5)
        XCTAssertEqual(try value(adjustment, as: .length, parameters: ["beam2": .init(kind: .length, value: 50)]), 32.5)
        XCTAssertEqual(try computed.adjusted(from: 20, to: 20, as: .length), computed)
        let ratio = try ParameterFormula("10 mm / 2 mm", unit: .mm, locale: locale)
        let count = try ratio.adjusted(from: 5, to: 7, as: .number)
        XCTAssertEqual(count.text, "10 mm / 2 mm + 2")
        XCTAssertEqual(try value(count, as: .number), 7)
        let maximum = try ParameterFormula("1" + String(repeating: " ", count: 4093) + "+2", unit: .mm, locale: locale)
        XCTAssertThrowsError(try maximum.adjusted(from: 3, to: 4, as: .number))
        XCTAssertThrowsError(try ratio.adjusted(from: 5, to: .infinity, as: .number))
    }

    func testCanceledSketchSolverThrowsInsteadOfReturningAnUnsolvedDraft() async throws {
        let entered = expectation(description: "Solver entered its first clock check")
        let release = DispatchSemaphore(value: 0)
        let solver = SketchSolver(now: {
            entered.fulfill()
            _ = release.wait(timeout: .now() + 5)
            return DispatchTime.now().uptimeNanoseconds
        })
        let request = Task.detached { try solver.solve(SketchDraft()) }
        await fulfillment(of: [entered], timeout: 2)
        request.cancel()
        release.signal()
        do {
            _ = try await request.value
            XCTFail("A canceled request must not return a sketch solution.")
        } catch is CancellationError {
            // The solve deadline still reports nonconvergence separately.
        }
    }

    @MainActor func testEscapeCancelsLiveSketchSolvesAndFinishingWithoutPublishingQueuedEdits() async throws {
        for finishing in [false, true] {
            let entered = expectation(description: "The first sketch edit has not finished solving")
            let release = DispatchSemaphore(value: 0), holdNext = OSAllocatedUnfairLock(initialState: true)
            let solver = SketchSolver(now: {
                let hold = holdNext.withLock { armed in
                    defer { armed = false }
                    return armed
                }
                if hold { entered.fulfill(); _ = release.wait(timeout: .now() + 5) }
                return DispatchTime.now().uptimeNanoseconds
            })
            let document = SceneDocument(geometry: geometry, recoveryRoot: try temporaryFolder(), sketchSolver: solver)
            var draft = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
            let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
            let session = document.showSketch(draft: draft)
            let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil })
            defer { controller.close() }
            let window = try XCTUnwrap(controller.window), gesture = UUID()
            func scrub(_ value: Double) {
                var constraint = width
                constraint.value = .scalar(value)
                document.replaceSketchConstraint(width.id, with: constraint, scrubbing: true, gesture: gesture)
            }
            scrub(63)
            await fulfillment(of: [entered], timeout: 2)
            scrub(65)
            document.applySketchDimension(width.id, edit: .scalar(70))
            if finishing { document.finishSketch() }
            XCTAssertTrue(document.isRebuildingSketch)
            let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
            window.sendEvent(escape)
            release.signal()
            XCTAssertFalse(document.isRebuildingSketch)
            XCTAssertEqual(document.sketch?.id, session.id)
            XCTAssertEqual(document.sketch?.draft, draft)
            XCTAssertFalse(document.canUndo)
            XCTAssertNil(document.error)
            scrub(75)
            XCTAssertFalse(document.isSolvingSketchDraft, "Late detents from a canceled gesture must be ignored.")
            document.applySketchDimension(width.id, edit: .scalar(66))
            try await waitUntil { !(document.isSolvingSketchDraft) }
            XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(66))
            XCTAssertEqual(document.part.package.manifest.revision, 0)
            document.undo()
            XCTAssertEqual(document.sketch?.draft, draft)
        }
    }

    @MainActor func testSketchUndoGroupsOneScrubAndCommitsOnlyTheFinalDraft() async throws {
        let document = try makeDocument()
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let session = document.showSketch(draft: draft)
        XCTAssertFalse(document.canUndo)
        func scrub(_ amount: Double, gesture: UUID) async throws {
            var constraint = width
            constraint.value = .scalar(amount)
            document.replaceSketchConstraint(width.id, with: constraint, scrubbing: true, gesture: gesture)
            try await waitUntil { document.canUndo }
            XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(amount))
        }
        let firstGesture = UUID()
        try await scrub(62, gesture: firstGesture)
        try await scrub(65, gesture: firstGesture)
        try await scrub(70, gesture: UUID())
        document.undo()
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(65))
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(document.canRedo)
        XCTAssertEqual(document.part.package.manifest.revision, 0)
        document.redo()
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(65))
        document.applySketchDimension(width.id, edit: .scalar(66))
        try await waitUntil { document.canUndo }
        XCTAssertFalse(document.canRedo)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.part.sketches[session.id]?.solution.sketch.constraints.first { $0.id == width.id }?.value, .scalar(66))
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
    }

    @MainActor func testLinkedSketchScrubsKeepTheirFormulasThroughUndoAndReplay() async throws {
        let history = makeHistory()
        func parameters(width: Int, x: Int, y: Int) throws -> [DocumentParameter] {
            try [DocumentParameter(name: "stock_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                 DocumentParameter(name: "anchor_x", kind: .length, formula: .init("\(x) mm", unit: .mm)),
                 DocumentParameter(name: "anchor_y", kind: .length, formula: .init("\(y) mm", unit: .mm))]
        }
        try await setParameters(parameters(width: 100, x: 6, y: 4), in: history)
        var draft = SketchDraft()
        let rectangle = try draft.positionedRectangle(anchor: Point2(6, -4), placement: .lowerLeft, width: 60, height: 40)
        let width = try XCTUnwrap(draft.constraints.first { $0.id == rectangle.width })
        let widthField = SketchDimensionField.scalar(rectangle.width)
        let xField = SketchDimensionField.coordinate(rectangle.anchor, 0)
        let yField = SketchDimensionField.coordinate(rectangle.anchor, 1)
        let widthFormula = try ParameterFormula("stock_width / 2 + 1", unit: .cm)
        let xFormula = try ParameterFormula("anchor_x", unit: .inch)
        let yFormula = try ParameterFormula("-anchor_y", unit: .mm)
        let adjustedWidth = try ParameterFormula("stock_width / 2 + 1 + 5 mm", unit: .cm)
        let adjustedX = try ParameterFormula("anchor_x - 5 mm", unit: .inch)
        let originalFormulas = [widthField: widthFormula, xField: xFormula, yField: yFormula]
        let profile = Feature.sketch(draft, expressions: originalFormulas.map { .init(field: .sketchDimension($0.key), formula: $0.value) })
        let stock = Feature.extrude(profile.id, distance: 8)
        try await append([profile, stock], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        let original = try document.firstBody()
        let committed = document.part.package.manifest
        document.editFeature(profile.id)
        XCTAssertFalse(document.canUndo)

        func checkDraft(width amount: Double, x: Double, widthBinding: ParameterFormula, xBinding: ParameterFormula,
                        file: StaticString = #filePath, line: UInt = #line) throws {
            let session = try XCTUnwrap(document.sketch, file: file, line: line)
            XCTAssertEqual(session.draft.constraints.first { $0.id == rectangle.width }?.value, .scalar(amount), file: file, line: line)
            XCTAssertEqual(session.draft.constraints.first { $0.id == rectangle.anchor }?.value, .point(Point2(x, -4)), file: file, line: line)
            let expected = try [widthField: widthBinding, xField: xBinding, yField: yFormula].mapValues {
                try $0.bindingParameters(to: committed.parameterIDsByName)
            }
            XCTAssertEqual(session.dimensionFormulas, expected, file: file, line: line)
        }

        let widthGesture = UUID()
        for (amount, binding) in [(62.0, try ParameterFormula("stock_width / 2 + 1 + 2 mm", unit: .cm)),
                                  (65, adjustedWidth), (60, widthFormula), (65, adjustedWidth)] {
            var replacement = width
            replacement.value = .scalar(amount)
            document.replaceSketchConstraint(width.id, with: replacement, scrubbing: true, gesture: widthGesture)
            try await waitUntil { !document.isSolvingSketchDraft }
            try checkDraft(width: amount, x: 6, widthBinding: binding, xBinding: xFormula)
        }
        let anchorGesture = UUID()
        for (x, binding) in [(3.0, try ParameterFormula("anchor_x - 3 mm", unit: .inch)), (1, adjustedX)] {
            document.scrubSketchCoordinate(rectangle.anchor, axis: 0, to: x, gesture: anchorGesture)
            try await waitUntil { !document.isSolvingSketchDraft }
            try checkDraft(width: 65, x: x, widthBinding: adjustedWidth, xBinding: binding)
        }
        XCTAssertEqual(document.part.package.manifest, committed)
        document.undo()
        try checkDraft(width: 65, x: 6, widthBinding: adjustedWidth, xBinding: xFormula)
        document.undo()
        try checkDraft(width: 60, x: 6, widthBinding: widthFormula, xBinding: xFormula)
        XCTAssertFalse(document.canUndo)
        document.redo()
        try checkDraft(width: 65, x: 6, widthBinding: adjustedWidth, xBinding: xFormula)
        document.redo()
        try checkDraft(width: 65, x: 1, widthBinding: adjustedWidth, xBinding: adjustedX)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")

        func checkBody(_ document: SceneDocument, width: Double, x: Double, y: Double) throws {
            let feature = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == profile.id })
            let bindings = Dictionary(uniqueKeysWithValues: feature.expressions.map { ($0.field, $0.formula) })
            let expected: [ModelInputError.Field: ParameterFormula] = [
                .sketchDimension(widthField): adjustedWidth, .sketchDimension(xField): adjustedX,
                .sketchDimension(yField): yFormula
            ]
            XCTAssertEqual(bindings, try expected.mapValues { try $0.bindingParameters(to: committed.parameterIDsByName) })
            let body = try document.firstBody()
            XCTAssertEqual(body.version, original.version)
            XCTAssertEqual(body.scene.properties.volume, width * 40 * 8, accuracy: 1e-4)
            assertDistance(body.scene.properties.minimum, SIMD3(x, y, 0), accuracy: 1e-6)
            assertDistance(body.scene.properties.maximum, SIMD3(x + width, y + 40, 8), accuracy: 1e-6)
        }
        try checkBody(document, width: 65, x: 1, y: -4)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Linked Sketch Scrubs.maccad")
        try checkBody(reopened, width: 65, x: 1, y: -4)
        var change = reopened.part.package.manifest
        change.setParameters(try parameters(width: 120, x: 12, y: 9))
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(change)
        XCTAssertTrue(reopened.canApplyParameterPreview(change), reopened.error ?? "")
        reopened.applyParameterPreview(change)
        try checkBody(reopened, width: 75, x: 7, y: -9)
    }

    @MainActor func testRejectedLinkedSketchScrubKeepsTheAcceptedFormulaAndGeometry() async throws {
        let history = makeHistory(), vertices = [Point2.zero, Point2(30, 0), Point2(15, 20)]
        let lines = vertices.indices.map { SketchEntity(.line(vertices[$0], vertices[($0 + 1) % vertices.count])) }
        let dimensions = zip(lines, [30.0, 25, 25]).map { line, length in
            SketchConstraint(.length, [SketchRef(line.id, .entity)], .scalar(length))
        }
        let joints = lines.indices.map { index in
            SketchConstraint(.coincident, [SketchRef(lines[index].id, .end), SketchRef(lines[(index + 1) % lines.count].id, .start)])
        }
        let start = SketchRef(lines[0].id, .start)
        let constraints = dimensions + joints + [.init(.horizontal, [.init(lines[0].id, .entity)]), .init(.fixPoint, [start], .point(.zero))]
        let width = dimensions[0], field = SketchDimensionField.scalar(width.id)
        let formula = try ParameterFormula("triangle_width", unit: .mm)
        let parameter = try DocumentParameter(name: "triangle_width", kind: .length, formula: .init("30 mm", unit: .mm))
        try await setParameters([parameter], in: history)
        let profile = Feature.sketch(.init(entities: lines, constraints: constraints), expressions: [.init(field: .sketchDimension(field), formula: formula)])
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.editFeature(profile.id)
        let initialDraft = try XCTUnwrap(document.sketch?.draft)
        let parameterIdentities = history.current.package.manifest.parameterIDsByName
        let gesture = UUID()
        func scrub(_ amount: Double) async throws {
            var replacement = width
            replacement.value = .scalar(amount)
            document.replaceSketchConstraint(width.id, with: replacement, scrubbing: true, gesture: gesture)
            try await waitUntil(iterations: 500) { !document.isSolvingSketchDraft }
        }
        try await scrub(32)
        let lastAccepted = try XCTUnwrap(document.sketch)
        XCTAssertEqual(lastAccepted.draft.constraints.first { $0.id == width.id }?.value, .scalar(32))
        XCTAssertEqual(lastAccepted.dimensionFormulas[field],
                       try ParameterFormula("triangle_width + 2 mm", unit: .mm).bindingParameters(to: parameterIdentities))
        try await scrub(55)
        XCTAssertNotNil(document.sketchEditFeedback.message(for: field))
        XCTAssertEqual(document.sketch?.draft, lastAccepted.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, lastAccepted.dimensionFormulas)

        try await scrub(34)
        XCTAssertNil(document.sketchEditFeedback.message(for: field))
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(34))
        XCTAssertEqual(document.sketch?.dimensionFormulas[field],
                       try ParameterFormula("triangle_width + 4 mm", unit: .mm).bindingParameters(to: parameterIdentities))
        document.undo()
        XCTAssertEqual(document.sketch?.draft, initialDraft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[field], try formula.bindingParameters(to: parameterIdentities))
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testSketchUndoRestoresDraggedGeometryAndRejectedEditsPreserveRedo() async throws {
        let document = try makeDocument()
        let line = SketchEntity(.line(.zero, Point2(20, 5))), draft = SketchDraft(entities: [line])
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let endpoint = SketchRef(line.id, .end), gesture = UUID()
        for position in [Point2(21, 6), Point2(23, 8)] {
            document.dragSketchPoint(endpoint, to: position, gesture: gesture)
            try await waitUntil { document.canUndo }
            let moved = try XCTUnwrap(document.sketch?.draft.entities.first?.curve.point(.end))
            assertXY(moved, position.x, position.y, accuracy: 1e-6)
        }
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertTrue(document.canRedo)
        document.editSketch { $0.constraints.append(.init(.length, [SketchRef(line.id, .entity)], .scalar(-1))) }
        try await waitUntil { document.rejectedSketchEdit != nil }
        XCTAssertNotNil(document.rejectedSketchEdit)
        XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertNil(document.rejectedSketchEdit)
        let restored = try XCTUnwrap(document.sketch?.draft.entities.first?.curve.point(.end))
        assertXY(restored, 23, 8, accuracy: 1e-6)
        document.cancelSketchEditing()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.part.package.manifest.revision, 0)
        XCTAssertFalse(document.canUndo)
        XCTAssertFalse(document.canRedo)
    }

    @MainActor func testRejectedDrivingDimensionMarksItsConstraintAndRetainsSolvedGeometry() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        var draft = SketchDraft()
        let sides = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let width = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .length })
        document.editSketch { $0.constraints[width].value = .scalar(-3) }
        try await waitUntil { document.rejectedSketchEdit != nil }
        let rejection = try XCTUnwrap(document.rejectedSketchEdit)
        XCTAssertEqual(rejection.constraints, [draft.constraints[width].id])
        XCTAssertEqual(rejection.entities, [sides[0]])
        XCTAssertEqual(document.sketch?.draft, draft)
        document.editSketch { $0.constraints[width].value = .scalar(65) }
        try await waitUntil { document.rejectedSketchEdit == nil }
        XCTAssertNil(document.rejectedSketchEdit)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.sketch?.draft.constraints[width].value, .scalar(65))
        XCTAssertEqual(document.part.package.manifest.revision, 0)
    }

    @MainActor func testFinishSketchAppliesPendingDimensionsAsOneAcceptedEdit() async throws {
        let document = try makeDocument()
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let anchor = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let session = document.showSketch(draft: draft)
        await document.finishSketchAndWait(applying: [width.id: .scalar(-3), anchor.id: .point(x: 3, y: -5)])
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.part.package.manifest.revision, 0)
        XCTAssertEqual(document.rejectedSketchEdit?.constraints, [width.id, anchor.id])
        await document.finishSketchAndWait(applying: [width.id: .scalar(65), anchor.id: .point(x: 3, y: -5)])
        XCTAssertNil(document.sketch)
        let saved = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch, document.error ?? "")
        XCTAssertEqual(saved.constraints.first { $0.id == width.id }?.value, .scalar(65))
        XCTAssertEqual(saved.constraints.first { $0.id == anchor.id }?.value, .point(Point2(3, -5)))
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
    }

    @MainActor func testFinishSketchKeepsTheDraftWhenAWidthScrubIsRejected() async throws {
        let history = makeHistory(), points = [Point2.zero, Point2(30, 0), Point2(15, 20)]
        let lines = points.indices.map { SketchEntity(.line(points[$0], points[($0 + 1) % points.count])) }
        let lengths = [30.0, 25, 25]
        let dimensions = zip(lines, lengths).map { line, length in
            SketchConstraint(.length, [SketchRef(line.id, .entity)], .scalar(length))
        }
        let joints = lines.indices.map { index in
            SketchConstraint(.coincident, [SketchRef(lines[index].id, .end), SketchRef(lines[(index + 1) % lines.count].id, .start)])
        }
        let constraints = dimensions + joints + [SketchConstraint(.horizontal, [SketchRef(lines[0].id, .entity)]),
            SketchConstraint(.fixPoint, [SketchRef(lines[0].id, .start)], .point(.zero))
        ]
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: lines, constraints: constraints))),
                              inputs: [.datum(.xy)])
        let stock = Feature.extrude(profile.id, distance: 8)
        try await append([profile, stock], to: history)
        var impossible = dimensions[0]
        impossible.value = .scalar(55)
        for acknowledgeRejection in [false, true] {
            let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
            let committed = document.part.package.manifest, body = try firstBody(in: document.part)
            document.editFeature(profile.id)
            document.replaceSketchConstraint(impossible.id, with: impossible, scrubbing: true)
            if acknowledgeRejection {
                try await waitUntil(iterations: 400) { document.rejectedSketchEdit != nil }
                XCTAssertEqual(document.rejectedSketchEdit?.constraints, [impossible.id])
            } else { document.applySketchDimension(dimensions[1].id, edit: .scalar(26)) }
            await document.finishSketchAndWait()
            XCTAssertEqual(document.sketch?.id, profile.id)
            XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == impossible.id }?.value, .scalar(30))
            XCTAssertEqual(document.rejectedSketchEdit?.constraints, [impossible.id])
            XCTAssertNotNil(document.error)
            XCTAssertEqual(document.part.package.manifest, committed)
            XCTAssertTrue(document.part.bodies.first?.scene.solid === body.scene.solid)
            let sideLength = acknowledgeRejection ? 25.0 : 26
            await document.finishSketchAndWait(applying: [dimensions[1].id: .scalar(27)])
            XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == dimensions[1].id }?.value, .scalar(sideLength))
            XCTAssertEqual(document.part.package.manifest, committed)
            var impossibleSide = dimensions[2]
            impossibleSide.value = .scalar(1)
            document.replaceSketchConstraint(impossibleSide.id, with: impossibleSide, scrubbing: true)
            try await waitUntil(iterations: 400) { document.rejectedSketchEdit?.constraints.contains(impossibleSide.id) == true }
            XCTAssertEqual(document.rejectedSketchEdit?.constraints, [impossible.id, impossibleSide.id])
            if acknowledgeRejection {
                document.clearRejectedSketchEdit(for: impossibleSide.id)
                XCTAssertEqual(document.rejectedSketchEdit?.constraints, [impossible.id])
                document.replaceSketchConstraint(impossible.id, with: dimensions[0], scrubbing: false)
            } else {
                await document.finishSketchAndWait(applying: [impossible.id: .scalar(20)])
                XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == impossible.id }?.value, .scalar(20))
                XCTAssertEqual(document.rejectedSketchEdit?.constraints, [impossibleSide.id])
                XCTAssertEqual(document.part.package.manifest, committed)
                document.clearRejectedSketchEdit(for: impossibleSide.id)
            }
            await document.finishSketchAndWait()
            XCTAssertNil(document.sketch)
            XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
            XCTAssertEqual(document.part.states[stock.id], .valid)
            let result = try firstBody(in: document.part)
            XCTAssertEqual(result.id, body.id)
            let semiperimeter = (20 + sideLength + 25) / 2
            let area = sqrt(semiperimeter * (semiperimeter - 20) * (semiperimeter - sideLength) * (semiperimeter - 25))
            XCTAssertEqual(result.scene.properties.volume, acknowledgeRejection ? 2_400 : 8 * area, accuracy: 1e-5)
            document.undo()
            XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 2_400, accuracy: 1e-8)
        }
    }

    @MainActor func testRejectedAnchorXSurvivesAnAcceptedYEdit() async throws {
        let document = try makeDocument(), guide = SketchEntity(.circle(center: .zero, radius: 5), construction: true)
        let circle = SketchEntity(.circle(center: Point2(8, 0), radius: 3))
        let anchor = SketchConstraint(.fixPoint, [SketchRef(circle.id, .center)], .point(Point2(8, 0)))
        let draft = SketchDraft(entities: [guide, circle], constraints: [
            SketchConstraint(.fixPoint, [SketchRef(guide.id, .center)], .point(.zero)),
            SketchConstraint(.radius, [SketchRef(guide.id, .entity)], .scalar(5)),
            anchor,
            SketchConstraint(.tangent, [SketchRef(guide.id, .entity), SketchRef(circle.id, .entity)])
        ])
        let session = document.showSketch(draft: draft)
        document.scrubSketchCoordinate(anchor.id, axis: 0, to: 2)
        document.applySketchDimension(anchor.id, edit: .point(x: nil, y: 1))
        await document.finishSketchAndWait(applying: [anchor.id: .point(x: nil, y: 2)])
        XCTAssertEqual(document.sketch?.id, session.id)
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == anchor.id }?.value, .point(Point2(8, 1)))
        XCTAssertNotNil(document.sketchEditFeedback.message(for: .coordinate(anchor.id, 0)))
        XCTAssertNil(document.sketchEditFeedback.message(for: .coordinate(anchor.id, 1)))
        XCTAssertEqual(document.part.package.manifest.revision, 0)
        document.clearRejectedSketchEdit(for: anchor.id, field: .coordinate(anchor.id, 1))
        XCTAssertNotNil(document.sketchEditFeedback.message(for: .coordinate(anchor.id, 0)))
        await document.finishSketchAndWait(applying: [anchor.id: .point(x: 9, y: 2)])
        XCTAssertNil(document.sketch)
        let saved = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch)
        XCTAssertEqual(saved.constraints.first { $0.id == anchor.id }?.value, .point(Point2(9, 2)))
        XCTAssertEqual(document.part.package.manifest.revision, 1)
    }

    @MainActor func testTypedSketchCoordinatesMergeWithQueuedScrubsOnApplyAndFinish() async throws {
        let document = try makeDocument()
        var draft = SketchDraft()
        let sides = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let anchor = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let session = document.showSketch(draft: draft)
        document.scrubSketchCoordinate(anchor.id, axis: 1, to: -2)
        document.applySketchDimension(anchor.id, edit: .point(x: 3, y: nil))
        func anchorValue() -> SketchConstraint.Value? { document.sketch?.draft.constraints.first { $0.id == anchor.id }?.value }
        let afterApply = SketchConstraint.Value.point(Point2(3, -2))
        try await waitUntil { anchorValue() == afterApply }
        XCTAssertEqual(anchorValue(), afterApply)
        XCTAssertEqual(document.part.package.manifest.revision, 0)
        document.scrubSketchCoordinate(anchor.id, axis: 0, to: 7)
        await document.finishSketchAndWait(applying: [anchor.id: .point(x: nil, y: -5)])
        XCTAssertNil(document.sketch)
        let saved = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch, document.error ?? "")
        XCTAssertEqual(saved.constraints.first { $0.id == anchor.id }?.value, .point(Point2(7, -5)))
        let placedAnchor = try XCTUnwrap(saved.point(SketchRef(sides[0], .start)))
        assertDistance(placedAnchor, Point2(7, -5), accuracy: 1e-5)
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
    }

    @MainActor func testFinishingSketchDrainsRapidEditsInOrderAndCancelClearsTheQueue() async throws {
        let document = try makeDocument()
        var draft = SketchDraft()
        let sides = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let anchor = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let circle = SketchEntity(.circle(center: Point2(12, 10), radius: 3)), center = SketchRef(circle.id, .center)
        let session = document.showSketch(draft: draft)
        document.editSketch { $0.entities.append(circle) }
        for value in [61.0, 62, 66] {
            var replacement = width
            replacement.value = .scalar(value)
            document.replaceSketchConstraint(width.id, with: replacement, scrubbing: true)
        }
        document.editSketch { draft in
            if let index = draft.entities.firstIndex(where: { $0.id == circle.id }) { draft.entities[index].construction = true }
        }
        document.dragSketchPoint(center, to: Point2(15, 10))
        document.dragSketchPoint(center, to: Point2(19, 15))
        document.dragSketchPoint(SketchRef(sides[0], .start), to: Point2(-10, 0))
        document.scrubSketchCoordinate(anchor.id, axis: 0, to: 1)
        document.scrubSketchCoordinate(anchor.id, axis: 0, to: 3)
        document.scrubSketchCoordinate(anchor.id, axis: 1, to: -2)
        document.scrubSketchCoordinate(anchor.id, axis: 1, to: -5)
        document.switchWorkspace(to: .solid)
        XCTAssertEqual(document.workspace, .solid)
        XCTAssertEqual(document.sketch?.id, session.id)
        XCTAssertFalse(document.dirty)
        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.workspace, .sketch)
        await document.finishSketchAndWait()
        let finished = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch, document.error ?? "")
        XCTAssertEqual(finished.entities.count, 5)
        XCTAssertEqual(finished.entities.last?.construction, true)
        XCTAssertEqual(finished.constraints.count, draft.constraints.count)
        XCTAssertEqual(finished.constraints.first { $0.id == width.id }?.value, .scalar(66))
        XCTAssertEqual(finished.constraints.first { $0.id == anchor.id }?.value, .point(Point2(3, -5)))
        let placedAnchor = try XCTUnwrap(finished.point(SketchRef(sides[0], .start)))
        XCTAssertLessThan(simd_distance(placedAnchor, Point2(3, -5)), 1e-5)
        let dragged = try XCTUnwrap(finished.point(center))
        assertXY(dragged, 19, 15, accuracy: 1e-5)
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.sketch?.id, session.id)
        document.editSketch { $0.delete(circle.id) }
        document.cancelEditing()
        document.editSelected()
        await document.finishSketchAndWait()
        XCTAssertEqual(document.part.sketches[session.id]?.solution.sketch.entities.last?.id, circle.id)
    }

    @MainActor func testSketchEscapeCancelsTheActiveInteractionAndPreservesTheDraft() async throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        let bottom = SketchEntity(.line(.zero, Point2(70, 0))), side = SketchEntity(.line(Point2(60, 0), Point2(60, 40)))
        let length = SketchConstraint(.length, [.init(bottom.id, .entity)], .scalar(70))
        let draft = SketchDraft(entities: [bottom, side], constraints: [length])
        let session = document.showSketch(draft: draft), tools = document.sketchTools
        tools.choose(.arc)
        tools.guides = [Point2(40, 10), Point2(50, 20)]
        tools.guideSnaps = [nil, nil]
        document.cancelCommand()
        XCTAssertEqual(tools.tool, .select)
        XCTAssertTrue(tools.guides.isEmpty)
        XCTAssertTrue(tools.guideSnaps.isEmpty)
        XCTAssertEqual(document.sketch?.draft, draft)
        let selected = SketchRef(side.id, .entity)
        tools.select(selected, additive: false)
        let drivingLength = try XCTUnwrap(draft.constraintChoices(for: [selected]).first { $0.kind == .length })
        tools.dimensionRequest = .init(choice: drivingLength, menu: UUID())
        document.cancelCommand()
        XCTAssertNil(tools.dimensionRequest)
        XCTAssertEqual(tools.selection, [selected])
        document.cancelCommand()
        XCTAssertTrue(tools.selection.isEmpty)
        tools.choose(.trim)
        let pending = try draft.previewTrim(bottom.id, near: Point2(65, 0))
        XCTAssertEqual(pending.releasedConstraints, [length])
        tools.pendingTrim = pending
        document.cancelCommand()
        XCTAssertNil(tools.pendingTrim)
        XCTAssertEqual(tools.tool, .trim)
        XCTAssertEqual(document.sketch?.draft, draft)
        document.switchWorkspace(to: .solid)
        XCTAssertFalse(document.showsSketchCanvas)
        document.cancelCommand()
        XCTAssertTrue(document.showsSketchCanvas)
        XCTAssertEqual(document.sketch?.id, session.id)
        XCTAssertEqual(tools.tool, .trim)
        document.finishSketch()
        XCTAssertTrue(document.isWorking)
        document.cancelCommand()
        XCTAssertFalse(document.isWorking)
        await Task.yield()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [session.id])
        XCTAssertTrue(document.canUndo)
    }

    @MainActor func testCommandSearchRespectsExactIntentAndQuickInsertPhrases() async throws {
        let (history, plate, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 8)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        typealias Command = CommandSearch.Command
        document.showCommandSearch()
        XCTAssertTrue(document.commandSearch)

        let unavailable = Command.search("  HoLe ", in: document)
        XCTAssertEqual(unavailable.rows.first?.command, .modeling(.hole))
        XCTAssertEqual(unavailable.rows.first?.prerequisite, "Select one planar face")
        XCTAssertNil(unavailable.defaultCommand)
        XCTAssertTrue(unavailable.enabled.contains(.measureCenterDistance))
        XCTAssertNil(Command.search("new hole", in: document).defaultCommand)
        XCTAssertEqual(Command.search("pitch chord", in: document).defaultCommand, .measureCenterDistance)
        XCTAssertNil(Command.search("   ", in: document).defaultCommand)

        let fillet = try XCTUnwrap(Command.search("  ADD   Fillet ", in: document).defaultCommand)
        XCTAssertEqual(fillet, .modeling(.fillet))
        fillet.run(in: document)
        XCTAssertEqual(document.command?.kind, .fillet)
        document.cancelCommand()

        let top = try await plate.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        document.selectCurrent(.init(kind: .face, version: plate.version, key: top))
        let hole = try XCTUnwrap(Command.search("add hole", in: document).defaultCommand)
        XCTAssertEqual(hole, .modeling(.hole))
        hole.run(in: document)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.kind, .hole)
    }

    @MainActor func testSketchCommandSearchUsesDraftToolsAndPreservesPendingInteractions() throws {
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        typealias Command = CommandSearch.Command
        XCTAssertTrue(document.canFindCommand)
        XCTAssertEqual(Command.matching("fillet", in: document), [.modeling(.fillet)])
        let bottom = SketchEntity(.line(.zero, Point2(70, 0))), side = SketchEntity(.line(Point2(60, 0), Point2(60, 40)))
        let length = SketchConstraint(.length, [.init(bottom.id, .entity)], .scalar(70))
        let draft = SketchDraft(entities: [bottom, side], constraints: [length])
        let session = SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft)
        document.showSketch(session)
        let tools = document.sketchTools, selected = SketchRef(side.id, .entity)
        tools.select(selected, additive: false)
        tools.choose(.trim)
        let trim = try draft.previewTrim(bottom.id, near: Point2(65, 0))
        tools.pendingTrim = trim
        document.showCommandSearch()
        XCTAssertTrue(document.commandSearch)
        XCTAssertEqual(Command.matching("fillet", in: document), [.sketchFillet])
        XCTAssertEqual(Command.matching("add fillet", in: document), [.sketchFillet])
        XCTAssertNotNil(Command.sketchFillet.prerequisite(in: document))
        XCTAssertNil(Command.search("add fillet", in: document).defaultCommand)
        XCTAssertEqual(Command.matching("circle", in: document), [.sketchTool(.circle)])
        XCTAssertEqual(Command.matching("Semicircle", in: document), [.dimensionedArc])
        XCTAssertFalse(Command.matching("LINE", in: document).contains(.sketchTool(.spline)))
        XCTAssertEqual(Command.search("new circle", in: document).defaultCommand, .sketchTool(.circle))
        document.cancelCommand()
        XCTAssertFalse(document.commandSearch)
        XCTAssertEqual(tools.tool, .trim)
        XCTAssertEqual(tools.pendingTrim?.releasedConstraints, trim.releasedConstraints)
        document.showCommandSearch()
        let circle = try XCTUnwrap(Command.matching("draw circle", in: document).first)
        circle.run(in: document)
        XCTAssertFalse(document.commandSearch)
        XCTAssertEqual(tools.tool, .circle)
        XCTAssertNil(tools.pendingTrim)
        XCTAssertNil(Command.sketchFillet.prerequisite(in: document))
        XCTAssertEqual(tools.selection, [selected])
        XCTAssertEqual(document.sketch?.id, session.id)
        XCTAssertEqual(document.sketch?.draft, draft)
        let drivingLength = try XCTUnwrap(draft.constraintChoices(for: [selected]).first { $0.kind == .length })
        tools.dimensionRequest = .init(choice: drivingLength, menu: UUID())
        XCTAssertFalse(document.canFindCommand)
        document.showCommandSearch()
        XCTAssertFalse(document.commandSearch)
        XCTAssertNotNil(tools.dimensionRequest)
        document.cancelCommand()
        XCTAssertNil(tools.dimensionRequest)
        XCTAssertTrue(document.canFindCommand)
        document.switchWorkspace(to: .solid)
        XCTAssertFalse(document.canFindCommand)
        XCTAssertTrue(Command.matching("", in: document).isEmpty)
        document.switchWorkspace(to: .sketch)
        XCTAssertTrue(document.canFindCommand)
        XCTAssertEqual(document.sketch?.draft, draft)
    }

    @MainActor func testFixedPointCanvasMarkKeepsItsAnchorAndLeavesPointHitsAvailable() throws {
        let center = Point2(12, 6), paper = Paper(size: CGSize(width: 420, height: 320), center: center, zoom: 1)
        var draft = SketchDraft()
        let circle = try draft.positionedCircle(center: center, radius: 3)
        let fixed = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let centerRef = SketchRef(circle, .center), point = paper.screen(center)
        let neighbor = CGPoint(x: point.x - 21, y: point.y - 15), neighborStart = paper.world(neighbor)
        draft.entities.append(SketchEntity(.line(neighborStart, neighborStart + Point2(-4, 0)), construction: true))
        let initial = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let mark = try XCTUnwrap(initial.first { $0.id == fixed.id })
        XCTAssertTrue(mark.fixedPoint)
        XCTAssertTrue(initial.contains { $0.kind == .radius })
        XCTAssertEqual(mark.path.boundingRect, CGRect(x: min(point.x, mark.labelPosition.x), y: min(point.y, mark.labelPosition.y),
                              width: abs(point.x - mark.labelPosition.x), height: abs(point.y - mark.labelPosition.y)))
        let size = SketchDimensionMark.relationMarkSize
        let marker = CGRect(x: mark.labelPosition.x - size.width / 2, y: mark.labelPosition.y - size.height / 2,
                            width: size.width, height: size.height)
        let reserved = marker.insetBy(dx: -8, dy: -8)
        XCTAssertFalse(reserved.contains(point))
        XCTAssertFalse(reserved.contains(neighbor))
        XCTAssertEqual(paper.pointHits([(centerRef, center)], at: point, preferOrigin: false).first?.0, centerRef)
        let tools = SketchTools(), previous = tools.focusRequest
        tools.focus(mark.id)
        XCTAssertEqual(tools.focusedConstraint, fixed.id)
        XCTAssertNotEqual(tools.focusRequest, previous)
        let emphasized = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: fixed.id)
        XCTAssertEqual(emphasized.first { $0.id == fixed.id }?.labelPosition, mark.labelPosition)
    }

    func testSketchAnnotationsRelocateWithoutCapturingPointsOrMovingClearLabels() throws {
        let center = Point2(12, 6), paper = Paper(size: CGSize(width: 420, height: 320), center: center, zoom: 1)
        let first = SketchEntity(.circle(center: center, radius: 3))
        let unchanged = SketchEntity(.circle(center: center + Point2(0, 23 / paper.scale), radius: 3))
        let radius = SketchConstraint(.radius, [.init(first.id, .entity)], .scalar(3))
        let otherRadius = SketchConstraint(.radius, [.init(unchanged.id, .entity)], .scalar(3))
        var draft = SketchDraft(entities: [first, unchanged], constraints: [radius, otherRadius])
        let before = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let oldPosition = try XCTUnwrap(before.first { $0.id == radius.id }).labelPosition
        let clearLabel = try XCTUnwrap(before.first { $0.id == otherRadius.id }).labelPosition
        let coveredCenter = paper.world(oldPosition), added = SketchEntity(.circle(center: coveredCenter, radius: 2))
        draft.entities.append(added)
        let marks = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let moved = try XCTUnwrap(marks.first { $0.id == radius.id })
        XCTAssertNotEqual(moved.labelPosition, oldPosition)
        let halo = Paper.pointHitRadius
        XCTAssertFalse(moved.labelFrame.insetBy(dx: -halo, dy: -halo).contains(oldPosition))
        XCTAssertTrue(moved.path.boundingRect.insetBy(dx: -0.01, dy: -0.01).contains(moved.labelPosition))
        XCTAssertEqual(marks.first { $0.id == otherRadius.id }?.labelPosition, clearLabel)
        let centerRef = SketchRef(added.id, .center)
        XCTAssertEqual(paper.pointHits([(centerRef, coveredCenter)], at: oldPosition, preferOrigin: false).first?.0, centerRef)
    }

    func testSketchAnnotationUsesNearestVisiblePlacementAtViewportEdge() throws {
        let paper = Paper(size: CGSize(width: 420, height: 320), center: .zero, zoom: 1)
        let center = CGPoint(x: 386, y: 125), circle = SketchEntity(.circle(center: paper.world(center), radius: 3))
        let radius = SketchConstraint(.radius, [.init(circle.id, .entity)], .scalar(3))
        let joint = paper.world(CGPoint(x: 80, y: 100)), first = SketchEntity(.line(joint, joint + Point2(5, 0)))
        let second = SketchEntity(.line(joint, joint + Point2(0, -5)))
        let coincide = SketchConstraint(.coincident, [.init(first.id, .start), .init(second.id, .start)])
        let draft = SketchDraft(entities: [circle, first, second], constraints: [radius, coincide])
        let marks = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let mark = try XCTUnwrap(marks.first { $0.id == radius.id })
        XCTAssertEqual(mark.labelFrame.maxX, paper.size.width - 4, accuracy: 1e-6)
        XCTAssertEqual(mark.labelPosition.y, center.y - sin(.pi / 5) * (3 * paper.scale + 46), accuracy: 1e-6)
        let halo = Paper.pointHitRadius
        XCTAssertFalse(mark.labelFrame.insetBy(dx: -halo, dy: -halo).contains(center))
        let relation = try XCTUnwrap(marks.first { $0.id == coincide.id })
        XCTAssertFalse(relation.labelFrame.insetBy(dx: -halo, dy: -halo).contains(paper.screen(joint)))
        XCTAssertTrue(relation.path.isEmpty)
    }

    func testSketchAnnotationsStayClearOfCompactCanvasControls() throws {
        let paper = Paper(size: CGSize(width: 420, height: 320), center: .zero, zoom: 1)
        let navigation = CGRect(x: 300, y: 10, width: 110, height: 46)
        let wrappedTools = CGRect(x: 52, y: 245, width: 316, height: 64)
        let overlays = [navigation, wrappedTools]
        let radius = 3.0
        let labelOffset = radius * paper.scale + 46
        let positions = [CGPoint(x: 378, y: 42), CGPoint(x: 210, y: 257), CGPoint(x: 150, y: 120)]
        let circles = positions.map { position in
            let center = CGPoint(x: position.x - cos(.pi / 5) * labelOffset,
                                 y: position.y + sin(.pi / 5) * labelOffset)
            return SketchEntity(.circle(center: paper.world(center), radius: radius))
        }
        let constraints = circles.map { SketchConstraint(.radius, [.init($0.id, .entity)], .scalar(radius)) }
        let draft = SketchDraft(entities: circles, constraints: constraints)

        let before = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil)
        let after = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: nil, avoiding: overlays)
        for (constraint, overlay) in zip(constraints, overlays) {
            let covered = try XCTUnwrap(before.first { $0.id == constraint.id })
            let relocated = try XCTUnwrap(after.first { $0.id == constraint.id })
            XCTAssertTrue(overlay.intersects(covered.labelFrame))
            XCTAssertFalse(overlays.contains { $0.insetBy(dx: -4, dy: -4).intersects(relocated.labelFrame) })
            XCTAssertTrue(relocated.path.boundingRect.insetBy(dx: -0.01, dy: -0.01).contains(relocated.labelPosition))

            let focused = SketchDimensionMark.layout(for: draft, in: paper, unit: .mm, active: constraint.id, avoiding: overlays)
            XCTAssertEqual(focused.first { $0.id == constraint.id }?.labelPosition, relocated.labelPosition)
        }
        let uncovered = constraints[2].id
        let original = try XCTUnwrap(before.first { $0.id == uncovered })
        XCTAssertEqual(after.first { $0.id == uncovered }?.labelPosition, original.labelPosition)
    }

    func testSketchSnapUsesVisibleScreenDistanceAndGivesOriginTheTie() throws {
        let paper = Paper(size: CGSize(width: 90, height: 90), center: .zero, zoom: 1)
        let point = SketchRef(CADID(), .start), offscreen = SketchRef(CADID(), .end)
        let handles: [(SketchRef, Point2)] = [(.origin, .zero), (point, Point2(8, 0)), (offscreen, Point2(46, 0))]
        XCTAssertEqual(paper.pointHits(handles, at: CGPoint(x: 49, y: 45), preferOrigin: true).map(\.0), [.origin, point])
        XCTAssertEqual(paper.pointHits(handles, at: CGPoint(x: 50, y: 45), preferOrigin: true).map(\.0), [point, .origin])
        XCTAssertTrue(paper.pointHits(handles, at: CGPoint(x: 89, y: 45), preferOrigin: true).isEmpty)
        XCTAssertTrue(paper.pointHits(handles, at: CGPoint(x: 45, y: 54), preferOrigin: true).isEmpty)
    }

    func testDrawingSnapRanksVisibleLineMidpointsWithExplicitPointHandles() {
        let paper = Paper(size: CGSize(width: 90, height: 90), center: .zero, zoom: 1)
        let line = SketchEntity(.line(Point2(12, -20), Point2(12, 20)), construction: true)
        let offscreen = SketchEntity(.line(Point2(46, -20), Point2(46, 20)))
        let handles = [(.origin, Point2.zero)] + line.pointHandles
        XCTAssertEqual(paper.drawingSnap(at: CGPoint(x: 51, y: 45), handles: handles, entities: [line])?.anchor, .point(.origin))
        XCTAssertEqual(paper.drawingSnap(at: CGPoint(x: 52, y: 45), handles: handles, entities: [line])?.anchor, .midpoint(line.id))
        XCTAssertNil(paper.drawingSnap(at: CGPoint(x: 89, y: 45), handles: handles, entities: [offscreen]))
        let center = SketchRef(CADID(), .center)
        XCTAssertEqual(paper.drawingSnap(at: CGPoint(x: 57, y: 45), handles: handles + [(center, Point2(12, 0))],
                                        entities: [line])?.anchor, .point(center))
    }

    @MainActor func testDrawnMidpointConstraintsFollowEditedGeometryAndReload() async throws {
        var draft = SketchDraft()
        let outline = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        try SketchTools.draw(.line, guides: [.zero, Point2(60, 40)],
                             snaps: [.point(.origin), .point(SketchRef(outline[2], .start))], in: &draft)
        let diagonal = try XCTUnwrap(draft.entities.last?.id)
        draft.entities[draft.entities.count - 1].construction = true
        try SketchTools.draw(.circle, guides: [Point2(29, 20), Point2(35, 20)], snaps: [.midpoint(diagonal), nil], in: &draft)
        let bore = try XCTUnwrap(draft.entities.last?.id), center = SketchRef(bore, .center)
        let midpoint = try XCTUnwrap(draft.constraints.last)
        XCTAssertEqual(midpoint.kind, .midpoint)
        XCTAssertEqual(midpoint.refs, [center, SketchRef(diagonal, .entity)])
        XCTAssertEqual(draft.point(center), Point2(30, 20))
        draft.constraints.append(SketchConstraint(.radius, [SketchRef(bore, .entity)], .scalar(5)))
        let width = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .length && $0.refs.first?.entityId == outline[0] })
        draft.constraints[width].value = .scalar(70)
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        let shifted = try XCTUnwrap(solved.sketch.point(center))
        assertXY(shifted, 35, 20, accuracy: 1e-6)
        let history = makeHistory()
        let profile = try await add(Feature.sketch(solved.sketch), to: history)
        try await append(Feature.extrude(profile.id, distance: 8), to: history)
        let manifest = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(history.current.package.manifest))
        let replay = try await history.prepareOpen(PartPackage(manifest: manifest))
        XCTAssertEqual(replay.sketches[profile.id]?.solution.sketch.constraints.first { $0.id == midpoint.id }, midpoint)
        let body = try firstBody(in: replay)
        XCTAssertEqual(body.scene.properties.volume, (2_800 - 25 * .pi) * 8, accuracy: 1e-6)
        var rectangleDraft = SketchDraft(entities: [SketchEntity(.line(Point2(20, 0), Point2(0, 20)), construction: true)])
        let guide = try XCTUnwrap(rectangleDraft.entities.first?.id)
        try SketchTools.draw(.rectangle, guides: [Point2(10, 10), .zero], snaps: [.midpoint(guide), .point(.origin)], in: &rectangleDraft)
        XCTAssertEqual(rectangleDraft.constraints.last?.kind, .coincident)
        XCTAssertEqual(rectangleDraft.constraints.dropLast().last?.kind, .midpoint)
        XCTAssertEqual(rectangleDraft.constraints.dropLast().last?.refs.last, SketchRef(guide, .entity))
    }

    func testSketchSelectionPrefersOriginAtConstructionCrossing() throws {
        let paper = Paper(size: CGSize(width: 180, height: 180), center: .zero, zoom: 1)
        let line = SketchEntity(.line(Point2(-20, 0), Point2(20, 0)), construction: true), center = Point2(7, 6)
        let circle = SketchEntity(.circle(center: center, radius: 2)), circleRef = SketchRef(circle.id, .center)
        let handles: [(SketchRef, Point2)] = [(.origin, .zero), (circleRef, center), (.init(line.id, .start), Point2(-20, 0)),
                                              (.init(line.id, .end), Point2(20, 0))]
        func pick(at screen: CGPoint) -> SketchRef? {
            paper.selectionHit(at: screen, handles: handles, entities: [line, circle])?.reference
        }
        let origin = paper.screen(.zero), originRef = try XCTUnwrap(pick(at: origin))
        XCTAssertEqual(originRef, .origin)
        XCTAssertEqual(pick(at: CGPoint(x: origin.x + 1, y: origin.y)), .origin)
        XCTAssertEqual(pick(at: CGPoint(x: origin.x + 2, y: origin.y)), SketchRef(line.id, .entity))
        XCTAssertNil(paper.pointDrag(at: origin, handles: handles, entities: [line, circle]))
        let selectedCenter = try XCTUnwrap(pick(at: paper.screen(center))), draft = SketchDraft(entities: [line, circle])
        let choice = try XCTUnwrap(draft.constraintChoices(for: [selectedCenter, originRef]).first { $0.kind == .concentric })
        XCTAssertEqual(choice.references, [circleRef, .origin])
    }

    func testSketchPickingUsesOnlyTheVisiblePartOfACurve() throws {
        let paper = Paper(size: CGSize(width: 90, height: 90), center: .zero, zoom: 1)
        let hidden = [
            SketchEntity(.line(Point2(-46, -12), Point2(-46, 15))),
            SketchEntity(.circle(center: Point2(-49, 0), radius: 3)),
            SketchEntity(.arc(center: Point2(-47, 0), radius: 4, startAngle: .pi / 2, sweep: .pi)),
            SketchEntity(.spline(start: Point2(-50, -4), control1: Point2(-46, -1),
                                 control2: Point2(-47, 3), end: Point2(-51, 12))),
        ]
        let cursor = paper.screen(Point2(-44, 0)), handles = hidden.flatMap(\.pointHandles)
        XCTAssertNil(paper.selectionHit(at: cursor, handles: handles, entities: hidden))
        XCTAssertNil(paper.closestCurve(at: cursor, entities: hidden))

        let crossing = SketchEntity(.line(Point2(-52, -2), Point2(-40, 10)))
        let pick = try XCTUnwrap(paper.closestCurve(at: cursor, entities: hidden + [crossing]))
        XCTAssertEqual(pick.id, crossing.id)
        assertXY(pick.point, -45, 5, accuracy: 1e-10)
        XCTAssertEqual(pick.distance, sqrt(26), accuracy: 1e-10)
        XCTAssertEqual(paper.selectionHit(at: cursor, handles: handles, entities: hidden + [crossing])?.reference,
                       SketchRef(crossing.id, .entity))
        XCTAssertNil(paper.closestCurve(at: paper.screen(Point2(-44, -4)), entities: [crossing]))

        let arcCursor = paper.screen(Point2(-44, 6))
        let roundCurves: [Curve] = [
            .arc(center: Point2(-47, 0), radius: 4, startAngle: .pi / 2, sweep: -.pi / 2),
            .circle(center: Point2(-47, 0), radius: 4),
        ]
        for curve in roundCurves {
            let hit = try XCTUnwrap(paper.closestCurve(at: arcCursor, entities: [SketchEntity(curve)]))
            assertXY(hit.point, -45, sqrt(12), accuracy: 1e-10)
        }
        let spline = SketchEntity(.spline(start: Point2(-52, -2), control1: Point2(-48, 2),
                                         control2: Point2(-44, 6), end: Point2(-40, 10)))
        let splineHit = try XCTUnwrap(paper.closestCurve(at: cursor, entities: [spline]))
        assertXY(splineHit.point, -45, 5, accuracy: 1e-10)
    }

    func testSketchMarqueeHitsActualCurveInDraftOrder() {
        let box = SketchSelectionBox(minimum: Point2(-1, -1), maximum: Point2(1, 1))
        let crossed = SketchEntity(.line(Point2(-2, 0), Point2(2, 0)))
        let remoteSegment = SketchEntity(.line(Point2(-4, 0), Point2(-2, 0)))
        let cornerTouch = SketchEntity(.line(Point2(-2, 0), Point2(0, 2)))
        let guide = SketchEntity(.line(Point2(-1, -1), Point2(1, 1)), construction: true)
        let surroundingRim = SketchEntity(.circle(center: .zero, radius: 2))
        let tangentRim = SketchEntity(.circle(center: Point2(2, 0), radius: 1))
        let clockwise = SketchEntity(.arc(center: Point2(-2, 0), radius: 2, startAngle: .pi / 2, sweep: -.pi))
        let counterclockwise = SketchEntity(.arc(center: Point2(-2, 0), radius: 2, startAngle: .pi / 2, sweep: .pi))
        let containedArc = SketchEntity(.arc(center: Point2(-2, 0), radius: 2, startAngle: .pi / 8, sweep: -.pi / 4))
        let overhangingArc = SketchEntity(.arc(center: .zero, radius: 1.1, startAngle: .pi / 6, sweep: -.pi / 3))
        let containedSpline = SketchEntity(.spline(start: Point2(-0.9, 0), control1: Point2(-0.3, 1.25),
                                                  control2: Point2(0.3, 1.25), end: Point2(0.9, 0)))
        let tangentSpline = SketchEntity(.spline(start: Point2(-2, 4), control1: Point2(-1, 0),
                                                control2: Point2(1, 0), end: Point2(2, 4)))
        let remoteSpline = SketchEntity(.spline(start: Point2(-2, 4), control1: Point2(-1, 0.1),
                                               control2: Point2(1, 0.1), end: Point2(2, 4)))
        let entities = [crossed, surroundingRim, containedSpline, remoteSegment, tangentSpline, counterclockwise,
                        clockwise, cornerTouch, remoteSpline, containedArc, overhangingArc, tangentRim, guide]
        func refs(_ curves: [SketchEntity]) -> [SketchRef] { curves.map { SketchRef($0.id, .entity) } }
        XCTAssertEqual(box.hits(in: entities, mode: .window), refs([containedSpline, containedArc, guide]))
        let crossing = refs([crossed, containedSpline, tangentSpline, clockwise, cornerTouch,
                             containedArc, overhangingArc, tangentRim, guide])
        XCTAssertEqual(box.hits(in: entities, mode: .crossing), crossing)
        let reversed = SketchSelectionBox(minimum: Point2(1, 1), maximum: Point2(-1, -1))
        XCTAssertEqual(reversed.hits(in: entities, mode: .crossing), crossing)
    }

    @MainActor func testSketchMarqueeReplacesAndTogglesSelectionWithoutEditingSketch() throws {
        let fullyInside = SketchEntity(.line(Point2(-0.5, -0.5), Point2(0.5, 0.5)))
        let crossesBox = SketchEntity(.line(Point2(-4, 0), Point2(4, 0)))
        let outside = SketchEntity(.line(Point2(5, 0), Point2(6, 0))), entities = [crossesBox, fullyInside, outside]
        let draft = SketchDraft(entities: entities), document = try makeDocument()
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let tools = document.sketchTools, baseline = document.part.package.manifest
        let insideCurve = SketchRef(fullyInside.id, .entity), insidePoint = SketchRef(fullyInside.id, .start)
        let crossingCurve = SketchRef(crossesBox.id, .entity), outsidePoint = SketchRef(outside.id, .end)
        let lowerLeft = Point2(-1, -1), upperRight = Point2(1, 1)
        XCTAssertFalse(document.canUndo)
        tools.select(outsidePoint, additive: false)
        tools.beginMarquee(at: lowerLeft, toggling: false)
        tools.updateMarquee(to: upperRight, in: entities)
        XCTAssertEqual(tools.marquee?.prospectiveSelection, [insideCurve])
        XCTAssertEqual(tools.selection, [outsidePoint])
        tools.finishMarquee()
        XCTAssertEqual(tools.selection, [insideCurve])
        tools.select(outsidePoint, additive: false)
        tools.select(insidePoint, additive: true)
        tools.select(crossingCurve, additive: true)
        tools.beginMarquee(at: upperRight, toggling: true)
        tools.updateMarquee(to: lowerLeft, in: entities)
        XCTAssertEqual(tools.marquee?.prospectiveSelection, [outsidePoint, insideCurve])
        XCTAssertEqual(tools.selection, [outsidePoint, insidePoint, crossingCurve])
        tools.finishMarquee()
        XCTAssertEqual(tools.selection, [outsidePoint, insideCurve])
        tools.beginMarquee(at: lowerLeft, toggling: false)
        tools.updateMarquee(to: upperRight, in: entities)
        tools.cancelInteraction()
        XCTAssertNil(tools.marquee)
        XCTAssertEqual(tools.selection, [outsidePoint, insideCurve])
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    func testSketchDragUsesTheSelectionHitAndPreservesTheGrabOffset() throws {
        let paper = Paper(size: CGSize(width: 90, height: 90), center: .zero, zoom: 1), center = Point2(0, 5)
        let circle = SketchEntity(.circle(center: center, radius: 12))
        let line = SketchEntity(.line(Point2(-20, 0), Point2(20, 0)))
        let otherLine = SketchEntity(.line(Point2(-20, -1.25), Point2(20, -1.25)))
        let centerRef = SketchRef(circle.id, .center), handles = [(centerRef, center)]
        let entities = [otherLine, line, circle], overLine = paper.screen(Point2(0, -0.25))
        XCTAssertEqual(paper.selectionHit(at: overLine, handles: handles, entities: entities)?.reference, SketchRef(otherLine.id, .entity))
        XCTAssertNil(paper.pointDrag(at: overLine, handles: handles, entities: entities))
        let nearerLine = paper.screen(Point2(0, 0.5))
        XCTAssertEqual(paper.selectionHit(at: nearerLine, handles: handles, entities: entities)?.reference, SketchRef(line.id, .entity))
        let grab = paper.screen(Point2(3, 5))
        XCTAssertEqual(paper.selectionHit(at: grab, handles: handles, entities: entities)?.reference, centerRef)
        let drag = try XCTUnwrap(paper.pointDrag(at: grab, handles: handles, entities: entities))
        XCTAssertEqual(drag.reference, centerRef)
        XCTAssertEqual(drag.target(at: grab, in: paper), center)
        XCTAssertEqual(drag.target(at: CGPoint(x: grab.x + 10, y: grab.y - 8), in: paper), center + Point2(10, 8))
    }

    @MainActor func testSketchDragFollowsExplicitSelectionAtCoincidentHandles() async throws {
        let paper = Paper(size: CGSize(width: 90, height: 90), center: .zero, zoom: 1), shared = Point2(10, 10)
        let lines = [SketchEntity(.line(shared, Point2(0, 10))), SketchEntity(.line(shared, Point2(10, 20)))]
            .sorted { $0.id < $1.id }
        let handles = lines.flatMap(\.pointHandles), ordinary = SketchRef(lines[0].id, .start), selected = SketchRef(lines[1].id, .start)
        let draft = SketchDraft(entities: lines), document = try makeDocument()
        document.showSketch(draft: draft)
        document.sketchTools.select(selected, additive: false)
        let grab = paper.screen(shared + Point2(0.25, 0.5))

        XCTAssertEqual(paper.selectionHit(at: grab, handles: handles, entities: lines)?.reference, ordinary)
        let drag = try XCTUnwrap(paper.pointDrag(at: grab, handles: handles, entities: lines,
                                                 selectedPoint: document.sketchTools.selection.last))
        XCTAssertEqual(drag.reference, selected)
        XCTAssertEqual(drag.target(at: grab, in: paper), shared)
        XCTAssertNil(paper.pointDrag(at: grab, handles: handles, entities: lines, selectedPoint: selected,
                                     lockedCurves: [lines[1].id]))

        let destination = drag.target(at: CGPoint(x: grab.x + 4, y: grab.y - 6), in: paper)
        document.dragSketchPoint(drag.reference, to: destination, gesture: drag.id)
        try await waitUntil { document.canUndo }
        let moved = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(moved.point(ordinary), shared)
        assertDistance(try XCTUnwrap(moved.point(selected)), destination)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)

        let separated = [lines[0], SketchEntity(.line(shared + Point2(3, 0), Point2(13, 20)), id: lines[1].id)]
        XCTAssertEqual(paper.pointDrag(at: grab, handles: separated.flatMap(\.pointHandles), entities: separated,
                                       selectedPoint: selected)?.reference, ordinary)
    }

    @MainActor func testSketchPointSelectionIdentifiesExactCoincidentEndpoints() async throws {
        let arc = SketchEntity(.arc(center: Point2(30, 30), radius: 10, startAngle: 0, sweep: .pi))
        let line = SketchEntity(.line(Point2(20, 30), Point2(40, 30)))
        let circle = SketchEntity(.circle(center: .zero, radius: 5))
        let start = SketchRef(arc.id, .start), end = SketchRef(arc.id, .end)
        let lineStart = SketchRef(line.id, .start), lineEnd = SketchRef(line.id, .end)
        XCTAssertEqual(arc.pointHandles.map(\.reference), [start, end, .init(arc.id, .center)])
        XCTAssertEqual(line.pointHandles.map(\.reference), [lineStart, lineEnd])
        XCTAssertEqual(circle.pointHandles.map(\.reference), [.init(circle.id, .center)])
        let draft = SketchDraft(entities: [arc, line], constraints: [.init(.fixPoint, [.init(arc.id, .center)], .point(Point2(30, 30))),
            .init(.radius, [.init(arc.id, .entity)], .scalar(10)),
            .init(.coincident, [start, lineEnd]), .init(.coincident, [end, lineStart])
        ])
        let document = try makeDocument(), session = document.showSketch(draft: draft), tools = document.sketchTools
        tools.select(lineEnd, additive: false)
        tools.select(start, additive: false)
        tools.select(end, additive: true)
        XCTAssertEqual(tools.selection, [start, end])
        let choice = try XCTUnwrap(draft.constraintChoices(for: tools.selection).first { $0.kind == .distance })
        let dimension = CADID()
        document.addSketchConstraint(choice, amount: 15, id: dimension)
        await document.finishSketchAndWait()
        let evaluated = try XCTUnwrap(document.part.sketches[session.id]?.solution, document.error ?? "No solved sketch")
        let value = try XCTUnwrap(evaluated.sketch.constraints.first { $0.id == dimension })
        XCTAssertEqual(value.refs, [start, end])
        XCTAssertEqual(value.value, .scalar(15))
        XCTAssertEqual(evaluated.degreesOfFreedom, 1)
        let a = try XCTUnwrap(evaluated.sketch.point(start)), b = try XCTUnwrap(evaluated.sketch.point(end))
        XCTAssertEqual(simd_distance(a, b), 15, accuracy: 1e-8)
    }

    @MainActor func testBracketWidthEditUndoRedoAndNativeReplay() async throws {
        let part = makeHistory()
        var profile = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let (first, opposite) = try XCTUnwrap(profile.dimensionedRectangleDiagonal)
        try profile.centeredCircle(between: first, and: opposite, radius: 5)
        let sketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(sketch.id)])
        try await append([sketch, extrusion], to: part)
        let initial = try firstBody(in: part)
        assertSolid(initial.scene.properties, volume: (60 * 40 - Double.pi * 25) * 8, volumeAccuracy: 0.01)
        XCTAssertFalse(initial.scene.mesh.edgeReferences.isEmpty)
        var candidate = part.current.package
        let index = try XCTUnwrap(profile.constraints.firstIndex { $0.kind == .length })
        profile.constraints[index].value = .scalar(65)
        candidate.manifest.features[0].parameters = .sketch(SketchParameters(frame: SketchFrame(.xy), draft: profile))
        try part.commit(try await part.prepare(candidate, editing: sketch.id))
        let edited = try firstBody(in: part)
        XCTAssertEqual(edited.id, initial.id)
        XCTAssertEqual(edited.scene.properties.maximum.x, 65, accuracy: 1e-5)
        XCTAssertEqual(edited.scene.properties.volume, (65 * 40 - Double.pi * 25) * 8, accuracy: 0.01)
        let circle = part.current.sketches[sketch.id]?.solution.sketch.entities.last?.curve
        let center = try XCTUnwrap(circle?.point(.center))
        assertXY(center, 32.5, 20, accuracy: 1e-5)
        let committed = part.current.package.manifest.revision
        part.undo()
        XCTAssertEqual(part.current.bodies.first?.id, initial.id)
        XCTAssertEqual(try firstBody(in: part).scene.properties.maximum.x, 60, accuracy: 1e-5)
        part.redo()
        XCTAssertEqual(try firstBody(in: part).scene.properties.maximum.x, 65, accuracy: 1e-5)
        XCTAssertGreaterThan(part.current.package.manifest.revision, committed)
        let file = try temporaryFolder().appendingPathComponent("Bracket.maccad")
        try await NativePackage.save(part.current.package, to: file)
        try await NativePackage.save(part.current.package, to: file)
        let replay = SceneDocument(geometry: geometry)
        await replay.openPart(file).value
        XCTAssertNil(replay.error)
        XCTAssertEqual(replay.part.package.manifest, part.current.package.manifest)
        XCTAssertEqual(replay.part.bodies.first?.id, initial.id)
        XCTAssertEqual(replay.part.bodies.first?.scene.mesh.edgeReferences, edited.scene.mesh.edgeReferences)
        XCTAssertFalse(replay.canUndo)
    }

    @MainActor func testFeatureHistoryMoveKeepsIndependentBranchesAndReferencesThroughReopen() async throws {
        let history = makeHistory()
        var stock = SketchDraft()
        try stock.rectangle(.zero, Point2(30, 20), dimensioned: true)
        let outline = Feature.sketch(stock, name: "Stock Outline")
        var separate = SketchDraft()
        try separate.rectangle(Point2(50, 0), Point2(60, 10), dimensioned: true)
        let separateOutline = Feature.sketch(separate, name: "Pad Outline")
        let extrusion = Feature.extrude(outline.id, distance: 8, name: "Stock Extrusion")
        let pad = Feature.extrude(separateOutline.id, distance: 4, name: "Independent Pad")
        try await append([outline, separateOutline, extrusion, pad], to: history)
        let stockBody = try bodyFor(extrusion.id, in: history)
        let topEdge = try stockBody.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-8 && abs($0.y) < 1e-8 }
        }
        let fillet = try await add(.fillet(1), inputs: [.target(stockBody.version), .edge(stockBody.version, topEdge)], name: "Round Stock", to: history)
        let original = history.current, originalManifest = original.package.manifest
        let bounds = try XCTUnwrap(originalManifest.featureMoveBounds(for: extrusion.id))
        XCTAssertEqual(bounds.currentIndex, 2)
        XCTAssertEqual(bounds.allowed, 1...3)
        XCTAssertEqual(bounds.lastProducer, outline.id)
        XCTAssertEqual(bounds.firstDependent, fillet.id)
        var rejected = originalManifest
        XCTAssertThrowsError(try rejected.moveFeature(extrusion.id, to: 0))
        XCTAssertEqual(rejected, originalManifest)
        XCTAssertThrowsError(try rejected.moveFeature(extrusion.id, to: 4))
        XCTAssertEqual(rejected, originalManifest)
        var dangling = originalManifest
        dangling.features.removeAll { $0.id == outline.id }
        let danglingBounds = try XCTUnwrap(dangling.featureMoveBounds(for: extrusion.id))
        XCTAssertEqual(danglingBounds.allowed, 0...2)
        XCTAssertNil(danglingBounds.lastProducer)
        try dangling.moveFeature(extrusion.id, to: 0)
        XCTAssertEqual(dangling.features.first?.inputs, [.profile(outline.id)])
        try dangling.validate()
        let move = try await history.prepareMove(extrusion.id, to: 3)
        let stale = try await history.prepareMove(extrusion.id, to: 1)
        let proposedOrder = [outline.id, separateOutline.id, pad.id, extrusion.id, fillet.id]
        XCTAssertTrue(move.downstreamProblems.isEmpty)
        XCTAssertEqual(move.result.package.manifest.features.map(\.id), proposedOrder)
        XCTAssertEqual(history.current.package.manifest, originalManifest)
        func verifyResult(_ part: PartEvaluation) throws {
            XCTAssertEqual(part.active, original.active)
            XCTAssertEqual(part.package.manifest.bodies, originalManifest.bodies)
            for feature in originalManifest.features {
                XCTAssertEqual(part.states[feature.id], .valid)
                let replayed = try XCTUnwrap(part.package.manifest.features.first { $0.id == feature.id })
                XCTAssertEqual(replayed.inputs, feature.inputs)
                XCTAssertEqual(replayed.outputs, feature.outputs)
            }
            for body in original.bodies {
                let restored = try XCTUnwrap(part.versions[body.version])
                XCTAssertEqual(restored.scene.properties.volume, body.scene.properties.volume, accuracy: 1e-6)
            }
        }
        try verifyResult(move.result)
        try history.commit(move)
        let committed = history.current.package.manifest
        XCTAssertThrowsError(try history.commit(stale))
        XCTAssertEqual(history.current.package.manifest, committed)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.features.map(\.id), originalManifest.features.map(\.id))
        try verifyResult(history.current)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.features.map(\.id), proposedOrder)
        try verifyResult(history.current)
        let reopened = try await roundTrip(history, named: "Reordered Branches.maccad")
        XCTAssertEqual(reopened.package.manifest.features.map(\.id), proposedOrder)
        try verifyResult(reopened)
    }

    @MainActor func testFeatureHistoryMoveReviewsNewAndChangedBodyConsumers() async throws {
        let history = makeHistory()
        var stock = SketchDraft()
        try stock.rectangle(.zero, Point2(30, 20))
        let outline = Feature.sketch(stock), extrusion = Feature.extrude(outline.id, distance: 8)
        try await append([outline, extrusion], to: history)
        let target = try XCTUnwrap(history.current.bodies.first?.version)
        let first = Feature(.transform(.init(translation: SIMD3(10, 0, 0))), inputs: [.target(target)], name: "Move East")
        let second = Feature(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(target)], name: "Move Farther East")
        let third = Feature(.transform(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(target)], name: "Move Farthest East")
        try await append(first, to: history)
        try await edit(history) { $0.manifest.features += [second, third] }
        let original = history.current
        XCTAssertEqual(original.states[first.id], .valid)
        XCTAssertEqual(original.states[second.id]?.title, "Blocked")
        XCTAssertEqual(original.blockingReference(for: third.id)?.featureID, first.id)
        XCTAssertEqual(original.active[target.bodyId], BodyVersion(target.bodyId, first.id))
        let move = try await history.prepareMove(second.id, to: 2)
        XCTAssertEqual(history.current.package.manifest, original.package.manifest)
        XCTAssertEqual(move.result.package.manifest.features.map(\.id), [outline.id, extrusion.id, second.id, first.id, third.id])
        XCTAssertEqual(move.result.states[second.id], .valid)
        XCTAssertEqual(move.result.active[target.bodyId], BodyVersion(target.bodyId, second.id))
        let moved = try XCTUnwrap(move.result.bodies.first)
        XCTAssertEqual(moved.scene.properties.minimum.x, 20, accuracy: 1e-7)
        XCTAssertEqual(move.downstreamProblems.map(\.id), [second.id, first.id, third.id])
        let reviewed = Dictionary(uniqueKeysWithValues: move.downstreamProblems.map { ($0.id, $0) })
        let newConsumer = try XCTUnwrap(reviewed[second.id])
        let bodyName = try XCTUnwrap(original.package.manifest.bodies.first { $0.id == target.bodyId }?.name)
        XCTAssertEqual(newConsumer.state, .valid)
        XCTAssertFalse(newConsumer.isFailure)
        XCTAssertEqual(newConsumer.message, "Now consumes \(bodyName) in the proposed order.")
        for blocked in [first.id, third.id] {
            XCTAssertEqual(reviewed[blocked]?.state.title, "Blocked")
            XCTAssertEqual(reviewed[blocked]?.isFailure, true)
            let cause = move.result.blockingReference(for: blocked)
            XCTAssertEqual(cause?.featureID, second.id)
            XCTAssertEqual(cause?.field, .target)
            XCTAssertEqual(cause?.reason, .consumedBody)
        }
        try history.commit(move)
        history.undo()
        XCTAssertEqual(history.current.active[target.bodyId], BodyVersion(target.bodyId, first.id))
        XCTAssertEqual(history.current.blockingReference(for: third.id)?.featureID, first.id)
        history.redo()
        XCTAssertEqual(history.current.active[target.bodyId], BodyVersion(target.bodyId, second.id))
        XCTAssertEqual(history.current.blockingReference(for: third.id)?.featureID, second.id)
    }

    @MainActor func testInterruptedRecoveryDiscardCleansOnlyTheMarkedSnapshotAfterTheLeaseEnds() async throws {
        let root = try temporaryFolder(), discardedID = CADID(), supersededID = CADID(), independentID = CADID()
        let files = FileManager.default
        var first = PartPackage(manifest: PartManifest(occt: geometry.version))
        first.manifest.revision = 1
        var discarded: RecoveryStore.Session? = .init(root: root, id: discardedID)
        var superseded: RecoveryStore.Session? = .init(root: root, id: supersededID)
        try await discarded?.snapshot(first, source: nil, generation: nil, epoch: 0)
        try await superseded?.snapshot(first, source: nil, generation: nil, epoch: 0)

        func interruptedDiscard(for id: CADID) throws -> (key: [String: String], catalog: URL, payload: URL) {
            let directory = root.appendingPathComponent(id.description, isDirectory: true)
            let catalog = directory.appendingPathComponent("entry.json")
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
            let item = try XCTUnwrap(record["item"] as? String)
            return (["session": id.description, "item": item], catalog,
                    directory.appendingPathComponent(item + ".maccad", isDirectory: true))
        }

        let ended = try interruptedDiscard(for: discardedID), old = try interruptedDiscard(for: supersededID)
        let marker = root.appendingPathComponent("discarded-\(UUID()).json")
        try JSONSerialization.data(withJSONObject: [ended.key, old.key]).write(to: marker)

        let held = await RecoveryStore.offers(in: root)
        XCTAssertTrue(held.isEmpty)
        XCTAssertTrue(files.fileExists(atPath: marker.path))
        XCTAssertTrue(files.fileExists(atPath: ended.catalog.path))
        XCTAssertTrue(files.fileExists(atPath: ended.payload.path))

        // Simulate termination after removing the first catalog. Leave the marked payload for replay.
        try files.removeItem(at: ended.catalog)
        discarded = nil
        let partiallyCleaned = await RecoveryStore.offers(in: root)
        XCTAssertTrue(partiallyCleaned.isEmpty)
        XCTAssertFalse(files.fileExists(atPath: ended.payload.path))
        XCTAssertTrue(files.fileExists(atPath: marker.path), "The other session still owns its lease.")
        XCTAssertTrue(files.fileExists(atPath: old.payload.path))

        // Simulate a later published catalog with the original payload still present.
        let oldCopy = root.appendingPathComponent("old-payload.maccad")
        try files.copyItem(at: old.payload, to: oldCopy)
        var newer = first
        newer.manifest.revision = 2
        try await superseded?.snapshot(newer, source: nil, generation: nil, epoch: 0)
        superseded = nil
        try files.moveItem(at: oldCopy, to: old.payload)
        try await RecoveryStore.Session(root: root, id: independentID).snapshot(first, source: nil, generation: nil, epoch: 0)

        let remaining = await RecoveryStore.offers(in: root)
        XCTAssertEqual(Set(remaining.map(\.id)), [supersededID, independentID])
        XCTAssertFalse(files.fileExists(atPath: marker.path))
        XCTAssertFalse(files.fileExists(atPath: old.payload.path))
        let successor = try XCTUnwrap(remaining.first { $0.id == supersededID })
        XCTAssertEqual(successor.entry.revision, 2)
        let claim = try RecoveryStore.claim(successor, in: root)
        let reopened = try await claim.load()
        XCTAssertEqual(reopened.manifest, newer.manifest)
    }

    @MainActor func testFeatureHistoryMoveReviewsRecoveryWithoutAConsumerChange() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 75, rowSpacing: 0)
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid))),
                                    inputs: [.target(stock.version)], to: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 12))), inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(pattern.id, in: history)

        let blocked = try await history.prepareMove(pattern.id, to: 3)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [pattern.id])
        XCTAssertEqual(blocked.downstreamProblems.first?.isFailure, true)
        XCTAssertEqual(blocked.result.blockingReference(for: pattern.id)?.featureID, move.id)
        try history.commit(blocked)

        let restored = try await history.prepareMove(pattern.id, to: 2)
        XCTAssertEqual(restored.downstreamProblems.map(\.id), [pattern.id])
        XCTAssertEqual(restored.downstreamProblems.first?.state, .valid)
        XCTAssertEqual(restored.downstreamProblems.first?.isFailure, false)
        XCTAssertEqual(restored.downstreamProblems.first?.message, "Evaluates successfully in the proposed order.")
        XCTAssertEqual(restored.result.active[copy.id], copy.version)
        XCTAssertEqual(restored.result.consumer(of: stock.version), move.id)
        XCTAssertEqual(history.current.consumer(of: stock.version), move.id)
        XCTAssertNil(history.current.active[copy.id])
    }

    @MainActor func testFeatureHistoryInsertionContinuesExactConsumerAndReopens() async throws {
        let history = makeHistory()
        var stock = SketchDraft()
        try stock.rectangle(.zero, Point2(30, 20), dimensioned: true)
        let outline = Feature.sketch(stock), extrusion = Feature.extrude(outline.id, distance: 8)
        try await append([outline, extrusion], to: history)
        let source = try firstBody(in: history)
        let topEdge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-8 && abs($0.y) < 1e-8 }
        }
        let lift = Feature(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(source.version)], name: "Lift Stock")
        let (layout, guide, _, _) = try await projectedMidpointCircle(from: source, edge: topEdge, offset: 10)
        var separate = SketchDraft()
        try separate.rectangle(Point2(50, 0), Point2(60, 10))
        let padOutline = Feature.sketch(separate), pad = Feature.extrude(padOutline.id, distance: 4)
        try await append([padOutline, pad, lift, layout], to: history)
        let original = history.current, liftedVersion = BodyVersion(source.id, lift.id)
        let lifted = try XCTUnwrap(original.versions[liftedVersion]), padBody = try bodyFor(pad.id, in: original)
        let prefix = try XCTUnwrap(original.historyPrefix(before: padOutline.id))
        XCTAssertEqual(prefix.package.manifest.features.map(\.id), [outline.id, extrusion.id])
        XCTAssertEqual(prefix.package.manifest.bodies.map(\.id), [source.id])
        XCTAssertEqual(prefix.active, [source.id: source.version])
        XCTAssertEqual(Set(prefix.versions.keys), [source.version])
        XCTAssertNil(prefix.states[lift.id])
        XCTAssertNil(prefix.sketches[layout.id])
        XCTAssertNil(original.historyPrefix(before: CADID()))
        XCTAssertEqual(original.active[source.id], liftedVersion)
        let historical = try XCTUnwrap(prefix.bodies.first)
        XCTAssertEqual(historical.scene.properties.volume, 30 * 20 * 8, accuracy: 1e-6)
        XCTAssertEqual(lifted.scene.properties.maximum.z - historical.scene.properties.maximum.z, 4, accuracy: 1e-6)
        let shift = Feature(.transform(.init(translation: SIMD3(10, 0, 0))), inputs: [.target(source.version)], name: "Shift Stock")
        let shiftedVersion = BodyVersion(source.id, shift.id)
        let forward = Feature(.transform(.init(translation: SIMD3(5, 0, 0))), inputs: [.target(liftedVersion)])
        do {
            _ = try await history.prepareInsertion(forward, before: padOutline.id, continuingBody: true)
            XCTFail("An inserted feature cannot target a version produced after its anchor.")
        } catch { XCTAssertEqual(history.current.package.manifest, original.package.manifest) }
        let withoutContinuation = try await history.prepareInsertion(shift, before: padOutline.id, continuingBody: false)
        XCTAssertNil(withoutContinuation.insertionContinuation)
        XCTAssertEqual(withoutContinuation.result.package.manifest.features.first { $0.id == lift.id }?.inputs, lift.inputs)
        XCTAssertEqual(withoutContinuation.result.active[source.id], shiftedVersion)
        XCTAssertEqual(withoutContinuation.downstreamProblems.map(\.id), [lift.id])
        XCTAssertEqual(withoutContinuation.result.blockingReference(for: lift.id),
                       BlockingReference(featureID: shift.id, field: .target, reason: .consumedBody))
        XCTAssertEqual(withoutContinuation.result.states[layout.id], .valid)
        XCTAssertEqual(withoutContinuation.result.active[padBody.id], padBody.version)
        let continued = try await history.prepareInsertion(shift, before: padOutline.id, continuingBody: true)
        XCTAssertEqual(continued.insertionContinuation, lift.id)
        XCTAssertTrue(continued.downstreamProblems.isEmpty)
        XCTAssertEqual(history.current.package.manifest, original.package.manifest)
        func verify(_ part: PartEvaluation) throws {
            XCTAssertEqual(part.package.manifest.features.map(\.id),
                           [outline.id, extrusion.id, shift.id, padOutline.id, pad.id, lift.id, layout.id])
            XCTAssertEqual(part.package.manifest.bodies, original.package.manifest.bodies)
            XCTAssertEqual(part.active, original.active)
            for feature in part.package.manifest.features { XCTAssertEqual(part.states[feature.id], .valid) }
            let rewiredLift = try XCTUnwrap(part.package.manifest.features.first { $0.id == lift.id })
            XCTAssertEqual(rewiredLift.inputs, [.target(shiftedVersion)])
            let unchangedLayout = try XCTUnwrap(part.package.manifest.features.first { $0.id == layout.id })
            XCTAssertEqual(unchangedLayout.projectedEdgeInputs, [.projectedEdge(source.version, topEdge, guide)])
            let originalStock = try XCTUnwrap(part.versions[source.version])
            XCTAssertTrue(originalStock.scene.mesh.edgeReferences.values.contains(topEdge))
            let rebuilt = try XCTUnwrap(part.versions[liftedVersion])
            XCTAssertEqual(rebuilt.scene.properties.minimum.x, lifted.scene.properties.minimum.x + 10, accuracy: 1e-6)
            XCTAssertEqual(rebuilt.scene.properties.minimum.z, lifted.scene.properties.minimum.z, accuracy: 1e-6)
            XCTAssertEqual(rebuilt.scene.properties.volume, lifted.scene.properties.volume, accuracy: 1e-6)
            let independent = try XCTUnwrap(part.versions[padBody.version])
            XCTAssertEqual(independent.scene.properties.minimum, padBody.scene.properties.minimum)
            XCTAssertEqual(independent.scene.properties.volume, padBody.scene.properties.volume, accuracy: 1e-6)
        }
        try verify(continued.result)
        try history.commit(continued)
        XCTAssertThrowsError(try history.commit(withoutContinuation))
        history.undo()
        XCTAssertEqual(history.current.package.manifest.features, original.package.manifest.features)
        XCTAssertNil(history.current.versions[shiftedVersion])
        XCTAssertEqual(try XCTUnwrap(history.current.versions[liftedVersion]).scene.properties.minimum.x,
                       lifted.scene.properties.minimum.x, accuracy: 1e-6)
        history.redo()
        try verify(history.current)
        let reopened = try await roundTrip(history, named: "Inserted Feature.maccad")
        XCTAssertEqual(reopened.package.manifest, history.current.package.manifest)
        try verify(reopened)
    }

    @MainActor func testFeatureHistoryInsertionKeepsExactEdgeAndFaceThroughRigidMove() async throws {
        let history = makeHistory()
        var outline = SketchDraft()
        try outline.rectangle(Point2(2, -3), Point2(32, 17), dimensioned: true)
        let sketch = Feature.sketch(outline), extrusion = Feature.extrude(sketch.id, distance: 8)
        try await append([sketch, extrusion], to: history)
        let stock = try firstBody(in: history)
        let topEdge = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-8 && abs($0.y + 3) < 1e-8 }
        }
        var wallKey: String?
        for ordinal in stock.scene.mesh.planarFaceKeys {
            let key = try XCTUnwrap(stock.scene.mesh.faceReferences[ordinal])
            let plane = try await geometry.plane(ofFace: key, on: stock.scene.solid)
            if plane.normal.y < -0.99 { wallKey = key }
        }
        let stockWall = try XCTUnwrap(wallKey)
        let (rounded, fillet) = try await addBody(.fillet(1), inputs: [.target(stock.version), .edge(stock.version, topEdge)], to: history)
        XCTAssertEqual(rounded.scene.properties.volume, 4800 - 30 * (1 - .pi / 4), accuracy: 1e-5)
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(11, 17, 6))),
                           inputs: [.target(stock.version)])
        let movedVersion = BodyVersion(stock.id, move.id)
        let continued = try await history.prepareInsertion(move, before: fillet.id, continuingBody: true)
        XCTAssertEqual(continued.insertionContinuation, fillet.id)
        XCTAssertTrue(continued.downstreamProblems.isEmpty, continued.downstreamProblems.map(\.message).joined(separator: "\n"))
        func verify(_ part: PartEvaluation) async throws {
            let savedFillet = try XCTUnwrap(part.package.manifest.features.first { $0.id == fillet.id })
            XCTAssertEqual(savedFillet.inputs, [.target(movedVersion), .edge(movedVersion, topEdge)])
            XCTAssertEqual(part.states[fillet.id], .valid)
            XCTAssertEqual(part.active[stock.id], rounded.version)
            let moved = try XCTUnwrap(part.versions[movedVersion])
            let canonicalEdge = try moved.edgeKey { points in
                points.count == 2 && points.allSatisfy { abs($0.x - 14) < 1e-8 && abs($0.z - 14) < 1e-8 }
            }
            XCTAssertNotEqual(canonicalEdge, topEdge)
            let endpoints = try await geometry.lineEndpoints(ofEdge: topEdge, on: moved.scene.solid)
            let expectedStart = SIMD3<Double>(14, 19, 14), expectedEnd = SIMD3<Double>(14, 49, 14)
            let ordered = [endpoints.start, endpoints.end].sorted { $0.y < $1.y }
            XCTAssertLessThan(simd_distance(ordered[0], expectedStart), 1e-7)
            XCTAssertLessThan(simd_distance(ordered[1], expectedEnd), 1e-7)
            let plane = try await geometry.plane(ofFace: stockWall, on: moved.scene.solid)
            XCTAssertEqual(plane.origin.x, 14, accuracy: 1e-7)
            XCTAssertLessThan(simd_distance(plane.normal, SIMD3(1, 0, 0)), 1e-7)
            let result = try XCTUnwrap(part.versions[rounded.version])
            XCTAssertEqual(result.scene.properties.volume, rounded.scene.properties.volume, accuracy: 1e-6)
            XCTAssertLessThan(simd_distance(result.scene.properties.minimum, SIMD3(-6, 19, 6)), 1e-6)
            XCTAssertLessThan(simd_distance(result.scene.properties.maximum, SIMD3(14, 49, 14)), 1e-6)
        }
        try await verify(continued.result)
        try history.commit(continued)
        history.undo()
        XCTAssertNil(history.current.versions[movedVersion])
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, fillet.inputs)
        history.redo()
        try await verify(history.current)
        let reopened = try await roundTrip(history, named: "Inserted Rigid Move.maccad")
        try await verify(reopened)
        let firstMove = try XCTUnwrap(reopened.versions[movedVersion])
        let firstMoveEdge = try firstMove.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.x - 14) < 1e-8 && abs($0.z - 14) < 1e-8 }
        }
        let secondMove = try await geometry.transform(firstMove.scene.solid, by: .init(translation: SIMD3(3, -2, 5)))
        for key in [topEdge, firstMoveEdge] {
            let endpoints = try await geometry.lineEndpoints(ofEdge: key, on: secondMove)
            let ordered = [endpoints.start, endpoints.end].sorted { $0.y < $1.y }
            XCTAssertLessThan(simd_distance(ordered[0], SIMD3(17, 17, 19)), 1e-7)
            XCTAssertLessThan(simd_distance(ordered[1], SIMD3(17, 47, 19)), 1e-7)
        }
        let mesh = try await geometry.mesh(for: secondMove)
        let preferredWall = mesh.preferredFaceReference(stockWall)
        XCTAssertNotEqual(preferredWall, stockWall)
        XCTAssertTrue(mesh.faceReferences.values.contains(preferredWall))
        let wall = try await geometry.plane(ofFace: preferredWall, on: secondMove)
        XCTAssertEqual(wall.origin.x, 17, accuracy: 1e-7)
        XCTAssertLessThan(simd_distance(wall.normal, SIMD3(1, 0, 0)), 1e-7)
    }

    @MainActor func testBlockingPathFollowsSuppressedAndDeletedInputsThroughReplay() async throws {
        let part = makeHistory()
        var stock = SketchDraft()
        try stock.rectangle(.zero, Point2(30, 20))
        let outline = Feature.sketch(stock, name: "Stock Outline")
        let extrusion = Feature.extrude(outline.id, distance: 8, name: "Stock Extrusion")
        try await append([outline, extrusion], to: part)
        let body = try firstBody(in: part)
        let raise = try await add(.transform(.init(translation: SIMD3(0, 0, 2))), inputs: [.target(body.version)], name: "Raise Stock", to: part)
        let offset = try await add(.transform(.init(translation: SIMD3(3, 0, 0))), inputs: [.target(BodyVersion(body.id, raise.id))],
                             name: "Offset Stock", to: part)
        var isolated = SketchDraft()
        try isolated.rectangle(Point2(50, 0), Point2(60, 10))
        let separateOutline = Feature.sketch(isolated), separateExtrusion = Feature.extrude(separateOutline.id, distance: 4)
        try await append([separateOutline, separateExtrusion], to: part)
        var package = part.current.package
        package.manifest.features[0].enabled = false
        let suppressed = try await part.prepare(package, deletingOrSuppressing: outline.id)
        XCTAssertEqual(suppressed.result.states[outline.id], .suppressed)
        let path = suppressed.result.blockingPath(for: offset.id)
        XCTAssertEqual(path.map(\.featureID), [raise.id, extrusion.id, outline.id])
        XCTAssertEqual(path.map(\.field), [.target, .target, .profile])
        XCTAssertEqual(path.map(\.reason), [.unavailableInput, .unavailableInput, .unavailableInput])
        XCTAssertEqual(suppressed.result.blockingPath(for: raise.id), Array(path.dropFirst()))
        XCTAssertEqual(suppressed.result.states[separateExtrusion.id], .valid)
        XCTAssertTrue(suppressed.result.blockingPath(for: separateExtrusion.id).isEmpty)
        XCTAssertTrue(part.current.blockingPath(for: offset.id).isEmpty, "Review must not alter the committed evaluation.")
        try part.commit(suppressed)
        part.undo()
        XCTAssertEqual(part.current.states[offset.id], .valid)
        XCTAssertTrue(part.current.blockingPath(for: offset.id).isEmpty)
        part.redo()
        XCTAssertEqual(part.current.blockingPath(for: offset.id), path)
        var withoutOutline = part.current.package
        withoutOutline.manifest.features.removeAll { $0.id == outline.id }
        try part.commit(try await part.prepare(withoutOutline, deletingOrSuppressing: outline.id))
        XCTAssertNil(part.current.states[outline.id])
        XCTAssertEqual(part.current.blockingPath(for: offset.id), path)
        let reopened = try await roundTrip(part, named: "Missing Stock Outline.maccad")
        XCTAssertNil(reopened.states[outline.id])
        XCTAssertEqual(reopened.blockingPath(for: offset.id), path)
        XCTAssertEqual(reopened.states[separateExtrusion.id], .valid)
    }

    @MainActor func testRetargetingAnEarlierMoveReviewsAChangedBlocker() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let profile = try await add(Feature.sketch(.circle(center: Point2(30, 20), radius: 6), name: "Pocket Outline"), to: history)
        let cut = try await add(Feature.extrude(profile.id, distance: 6, mode: .cut, extraInputs: [.target(stock.version)],
                                                name: "Pocket Cut"), to: history)
        let pocketed = try bodyFor(cut.id, in: history)
        let floor = try pocketed.edgeKey { points in points.count > 4 && points.allSatisfy { abs($0.z - 6) < 1e-4 } }
        let (_, transferExtrusion) = try await makeStock(in: history, size: Point2(20, 20), origin: Point2(84, 0), thickness: 8)
        let transfer = try bodyFor(transferExtrusion.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 12))), inputs: [.target(transfer.version)],
                                 name: "Raise Workpiece", to: history)
        let fillet = try await add(.fillet(0.4), inputs: [.target(pocketed.version), .edge(pocketed.version, floor)],
                                   name: "Pocket Floor Fillet", to: history)
        try await editFeature(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 5)) }
        let names = [stock.id: "Pocket Plate", transfer.id: "Transfer Block"]
        try await edit(history) { package in
            for index in package.manifest.bodies.indices {
                if let name = names[package.manifest.bodies[index].id] { package.manifest.bodies[index].name = name }
            }
        }

        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        let previousCause = BlockingReference(featureID: cut.id, field: .edges, reason: .missingReference)
        let proposedCause = BlockingReference(featureID: move.id, field: .target, reason: .consumedBody)
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")
        XCTAssertEqual(document.part.blockingReference(for: fillet.id), previousCause)

        document.editFeature(move.id)
        document.changeCommand { $0.translation[2] = "14 mm" }
        await document.previewAndAssert()
        XCTAssertTrue(try XCTUnwrap(document.preview).downstreamProblems.isEmpty,
                      "An unchanged issue on another body should not require review.")
        document.cancelEditing()

        func reviewRetargeting() async throws {
            document.editFeature(move.id)
            document.setCommandBody(pocketed.version, for: .target)
            await document.previewAndAssert()
            let preview = try XCTUnwrap(document.preview)
            XCTAssertEqual(preview.result.states[move.id], .valid)
            XCTAssertEqual(preview.result.states[fillet.id]?.title, "Blocked")
            XCTAssertEqual(preview.result.blockingReference(for: fillet.id), proposedCause)
            XCTAssertEqual(preview.result.active[transfer.id], transfer.version)
            document.applyPreview()

            let review = try XCTUnwrap(document.confirmation)
            XCTAssertEqual(review.downstreamProblems.map(\.id), [fillet.id])
            XCTAssertEqual(review.downstreamProblems.first?.message, preview.result.states[fillet.id]?.message)
            XCTAssertEqual(document.part.package.manifest, original)
            document.setReviewView(.current)
            XCTAssertEqual(document.displayPart.blockingReference(for: fillet.id), previousCause)
            document.setReviewView(.proposed)
            XCTAssertEqual(document.displayPart.blockingReference(for: fillet.id), proposedCause)
        }

        try await reviewRetargeting()
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)
        try await reviewRetargeting()
        document.keepChange()
        XCTAssertEqual(document.part.package.manifest.revision, original.revision + 1)
        XCTAssertEqual(document.part.blockingReference(for: fillet.id), proposedCause)
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, move.id))
        document.undo()
        XCTAssertEqual(document.part.blockingReference(for: fillet.id), previousCause)
        XCTAssertEqual(document.part.active[stock.id], pocketed.version)
        document.redo()
        XCTAssertEqual(document.part.blockingReference(for: fillet.id), proposedCause)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Reassigned Workpiece.maccad")
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.blockingReference(for: fillet.id), proposedCause)
        XCTAssertEqual(reopened.part.active, document.part.active)
    }

    @MainActor func testCutFilletBlockedReferenceCancelKeepUndoAndReplace() async throws {
        let part = makeHistory()
        var rectangle = SketchDraft()
        try rectangle.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let base = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: rectangle)), inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(base.id)])
        try await append([base, extrude], to: part)
        let target = try XCTUnwrap(part.current.bodies.first?.version)
        let pocket = SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 20), radius: 6))])
        let cutSketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: pocket)), inputs: [.datum(.xy)])
        let cut = Feature(.extrude(ExtrudeParameters(distance: 6, mode: .cut)), inputs: [.profile(cutSketch.id), .target(target)])
        try await append([cutSketch, cut], to: part)
        let cutVersion = BodyVersion(target.bodyId, cut.id), cutBody = try XCTUnwrap(part.current.versions[cutVersion])
        let circularFloor = try cutBody.edgeKey { points in points.count > 4 && points.allSatisfy { abs($0.z - 6) < 1e-4 } }
        let retained = try cutBody.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z) < 1e-4 && abs($0.y - 40) < 1e-4 }
        }
        let fillet = try await add(.fillet(0.4), inputs: [.target(cutVersion), .edge(cutVersion, circularFloor), .edge(cutVersion, retained)], to: part)
        var isolated = SketchDraft()
        try isolated.rectangle(Point2(90, 0), Point2(110, 20), dimensioned: true)
        let freeSketch = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: isolated)), inputs: [.datum(.xy)])
        let free = Feature(.extrude(ExtrudeParameters(distance: 6)), inputs: [.profile(freeSketch.id)])
        try await append([freeSketch, free], to: part)
        func candidate(_ height: Double) async throws -> PartHistory.Candidate {
            var package = part.current.package
            package.manifest.features[1].parameters = .extrude(ExtrudeParameters(distance: height))
            return try await part.prepare(package, editing: extrude.id)
        }
        let stable = try await candidate(10)
        XCTAssertTrue(stable.downstreamProblems.isEmpty)
        try part.commit(stable)
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        let oldRevision = part.current.package.manifest.revision
        let broken = try await candidate(5)
        XCTAssertEqual(part.current.package.manifest.revision, oldRevision, "Discarding a candidate is Cancel.")
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        XCTAssertEqual(broken.downstreamProblems.count, 1)
        try part.commit(broken)
        XCTAssertEqual(part.current.states[fillet.id]?.title, "Blocked")
        let missingEdge = part.current.blockingPath(for: fillet.id)
        XCTAssertEqual(missingEdge.map(\.featureID), [cut.id])
        XCTAssertEqual(missingEdge.map(\.field), [.edges])
        XCTAssertEqual(missingEdge.map(\.reason), [.missingReference])
        assertValid(part.current, cut.id, free.id)
        XCTAssertEqual(part.current.active[target.bodyId], cutVersion)
        XCTAssertEqual(part.current.upstreamFailures[cutVersion]?.map(\.id), [fillet.id])
        XCTAssertEqual(part.current.upstreamFailures.count, 1)
        part.undo()
        XCTAssertEqual(part.current.states[fillet.id], .valid)
        XCTAssertTrue(part.current.blockingPath(for: fillet.id).isEmpty)
        XCTAssertTrue(part.current.upstreamFailures.isEmpty)
        part.redo()
        XCTAssertEqual(part.current.states[fillet.id]?.title, "Blocked")
        XCTAssertEqual(part.current.blockingPath(for: fillet.id), missingEdge)
        let reduced = try XCTUnwrap(part.current.versions[cutVersion])
        let straightTop = try reduced.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 5) < 1e-4 && abs($0.y) < 1e-4 }
        }
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Two-edge Fillet.maccad")
        try await NativePackage.save(part.current.package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(document.part.blockingPath(for: fillet.id), missingEdge)
        document.editFeature(fillet.id)
        XCTAssertEqual(document.command?.edges, [circularFloor, retained])
        XCTAssertEqual(document.command?.replacingEdgeIndex, 0)
        document.select(nil, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.edges, [circularFloor, retained])
        XCTAssertEqual(document.command?.replacingEdgeIndex, 0)
        document.selectCommandEdge(retained, toggling: true)
        XCTAssertEqual(document.command?.edges, [circularFloor, retained])
        document.select(.init(kind: .edge, version: cutVersion, key: straightTop), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.edges, [straightTop, retained])
        XCTAssertNil(document.command?.replacingEdgeIndex)
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The repaired fillet should preview")
        document.applyPreview()
        XCTAssertEqual(document.part.states[fillet.id], .valid)
        XCTAssertTrue(document.part.blockingPath(for: fillet.id).isEmpty)
        XCTAssertEqual(document.part.states[free.id], .valid)
        XCTAssertTrue(document.part.upstreamFailures.isEmpty)
        document.undo()
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")
        XCTAssertEqual(document.part.upstreamFailures[cutVersion]?.map(\.id), [fillet.id])
    }

    @MainActor func testRetargetingBlockedFilletKeepsEachEdgeRepairSlot() async throws {
        let service = geometry
        let shape = try await service.box(width: 10, depth: 8, height: 2)
        let bytes = try await service.encodeBRep(shape)
        let shared = CADID()
        let first = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: shared, instancePath: ["Original"])
        let second = ImportedPart(bodyId: CADID(), partKey: "Shared Stock", payload: shared, instancePath: ["Replacement"])
        let outputs = [first, second].map {
            FeatureOutput($0.bodyId, .create, Provenance.imported(partKey: $0.partKey, instancePath: $0.instancePath, slot: $0.bodySlot))
        }
        let imported = Feature(.importSTEP("Shared Stock.step", [first, second]), inputs: [], outputs: outputs)
        var manifest = PartManifest(occt: service.version)
        manifest.features = [imported]
        manifest.bodies = [BodyRecord(id: first.bodyId, name: "Original"), BodyRecord(id: second.bodyId, name: "Replacement")]
        manifest.payloads = [PayloadRecord(path: first.payloadPath, bytes: bytes)]
        let history = makeHistory(geometry: service)
        history.open(try await history.prepareOpen(.init(manifest: manifest, geometry: [first.payloadPath: bytes])))
        let original = try XCTUnwrap(history.current.bodies.first { $0.id == first.bodyId })
        let alternative = try XCTUnwrap(history.current.bodies.first { $0.id == second.bodyId })
        let firstEdge = try original.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 2) < 1e-8 && abs($0.y) < 1e-8 }
        }
        let secondEdge = try original.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 2) < 1e-8 && abs($0.y - 8) < 1e-8 }
        }
        let keys = [firstEdge, secondEdge]
        XCTAssertTrue(keys.allSatisfy(alternative.scene.mesh.edgeReferences.values.contains))
        let earlier = try await add(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(original.version)],
                              name: "Move Original", enabled: false, to: history)
        let fillet = try await add(.fillet(0.3), inputs: [.target(original.version)] + keys.map { .edge(original.version, $0) }, to: history)
        try await edit(history, editing: earlier.id) { $0.manifest.features[1].enabled = true }
        XCTAssertEqual(history.current.states[fillet.id], .blocked("Move Original already consumed the target body version."))
        let consumed = history.current.blockingPath(for: fillet.id)
        XCTAssertEqual(consumed.map(\.featureID), [earlier.id])
        XCTAssertEqual(consumed.map(\.field), [.target])
        XCTAssertEqual(consumed.map(\.reason), [.consumedBody])
        XCTAssertEqual(history.current.states[earlier.id], .valid)
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Retarget Fillet.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = try await openDocument(at: file, geometry: service, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(document.part.blockingPath(for: fillet.id), consumed)
        document.editFeature(fillet.id)
        XCTAssertNil(document.edgeTarget(for: try XCTUnwrap(document.command)))
        document.select(nil, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.edges, keys)
        document.setCommandBody(alternative.version, for: .target)
        let retargeted = try XCTUnwrap(document.command)
        XCTAssertEqual(retargeted.edges, keys)
        XCTAssertEqual(retargeted.missingEdgeIndices(in: alternative), [0, 1])
        XCTAssertTrue(retargeted.resolvedEdgeKeys(in: alternative).isEmpty)
        XCTAssertEqual(retargeted.replacingEdgeIndex, 0)
        document.previewCommand()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.edges])
        let inspectionGeneration = document.viewportGeneration
        document.inspectCommandEdge(firstEdge, generation: inspectionGeneration)
        for _ in 0..<200 {
            if case .measured = document.edgeInspection?.reading { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .measured(let length, let centroid) = document.edgeInspection?.reading else {
            return XCTFail("Expected exact measurements for the candidate edge.")
        }
        XCTAssertEqual(length, 10, accuracy: 1e-9)
        XCTAssertLessThan(simd_distance(centroid, SIMD3(5, 0, 2)), 1e-9)
        XCTAssertEqual(document.edgeInspection?.pick.version, alternative.version)
        XCTAssertEqual(document.command, retargeted)
        XCTAssertTrue(document.viewportSubshapePicks.isEmpty)
        document.fitInspectedEdge()
        XCTAssertEqual(document.camera.center, SIMD3(5, 0, 2))
        let movedOriginal = BodyVersion(first.bodyId, earlier.id)
        document.inspectCommandEdge(secondEdge, generation: inspectionGeneration)
        document.setCommandBody(movedOriginal, for: .target)
        XCTAssertNil(document.edgeInspection)
        document.inspectCommandEdge(firstEdge, generation: inspectionGeneration)
        XCTAssertNil(document.edgeInspection, "A pick from the previous target must expire.")
        document.setCommandBody(alternative.version, for: .target)
        document.inspectCommandEdge(firstEdge, generation: document.viewportGeneration)
        XCTAssertNotNil(document.edgeInspection)
        document.selectCommandEdge(firstEdge, toggling: false)
        XCTAssertNil(document.edgeInspection)
        XCTAssertEqual(document.command?.edgeSlots.map(\.body), [alternative.version, original.version])
        XCTAssertEqual(document.command?.missingEdgeIndices(in: alternative), [1])
        XCTAssertEqual(document.command?.replacingEdgeIndex, 1)
        document.selectCommandEdge(firstEdge, toggling: true)
        XCTAssertEqual(document.command?.missingEdgeIndices(in: alternative), [1])
        document.selectCommandEdge(secondEdge, toggling: true)
        XCTAssertEqual(document.command?.edgeSlots.map(\.body), [alternative.version, alternative.version])
        XCTAssertNil(document.command?.replacingEdgeIndex)
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The two repaired edges should preview.")
        document.setCommandBody(movedOriginal, for: .target)
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.canPickInViewport)
        XCTAssertEqual(document.command?.replacingEdgeIndex, 0)
        document.setCommandBody(alternative.version, for: .target)
        XCTAssertNil(document.command?.replacingEdgeIndex)
        document.previewCommand()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Returning to the repaired target should restore its edges.")
        document.applyPreview()
        XCTAssertEqual(document.part.states[fillet.id], .valid)
        XCTAssertEqual(document.part.active[first.bodyId], BodyVersion(first.bodyId, earlier.id))
        let repairedInputs: [FeatureInput] = [.target(alternative.version)] + keys.map { .edge(alternative.version, $0) }
        XCTAssertEqual(document.part.package.manifest.features.last?.inputs, repairedInputs)
        document.undo()
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")
        XCTAssertEqual(document.part.package.manifest.features.last?.inputs, fillet.inputs)
    }

    @MainActor func testPlainBackgroundClickClearsPendingFilletAndChamferEdges() async throws {
        let history = makeHistory()
        var rectangle = try SketchDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let profile = try await add(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: rectangle)), inputs: [.datum(.xy)], to: history)
        try await append(Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(profile.id)]), to: history)
        let stock = try firstBody(in: history)
        let first = try stock.edgeKey { points in points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-4 && abs($0.y) < 1e-4 } }
        let second = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-4 && abs($0.y - 40) < 1e-4 }
        }
        let document = try await saveAndOpenDocument(history, named: "Stock.maccad", assertNoError: false)
        for kind in [ModelCommand.Kind.fillet, .chamfer] {
            document.beginCommand(kind)
            document.select(.init(kind: .edge, version: stock.version, key: first), additive: false,
                            generation: document.viewportGeneration)
            document.select(.init(kind: .edge, version: stock.version, key: second), additive: true,
                            generation: document.viewportGeneration)
            document.select(nil, additive: true, generation: document.viewportGeneration)
            XCTAssertEqual(document.command?.edges, [first, second])
            XCTAssertEqual(document.picks.map(\.key), [first, second])
            document.selectCurrent(nil)
            XCTAssertEqual(document.command?.edges, [])
            XCTAssertTrue(document.picks.isEmpty)
            XCTAssertEqual(document.command?.target, stock.version)
            document.previewCommand()
            XCTAssertEqual(document.inputIssue?.fields, [.edges])
            XCTAssertFalse(document.canApplyPreview)
            document.select(.init(kind: .edge, version: stock.version, key: first), additive: false,
                            generation: document.viewportGeneration)
            await document.waitUntilIdle()
            XCTAssertEqual(document.command?.edges, [first])
            XCTAssertNil(document.inputIssue)
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Reselected edge should preview")
            document.cancelEditing()
        }
    }

    @MainActor func testFaceEdgeSelectionAddsDistinctPersistentEdgesToFilletAndChamfer() async throws {
        let history = makeHistory()
        var draft = SketchDraft()
        _ = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        _ = try draft.positionedCircle(center: Point2(30, 20), radius: 5)
        let profile = Feature.sketch(draft)
        try await append([profile, .extrude(profile.id, distance: 8)], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: geometry)
        let document = try await saveAndOpenDocument(history, named: "Perforated Plate.maccad")

        document.beginCommand(.fillet)
        document.beginFinishFaceEdgePicking(.outer)
        let face = SceneDocument.Pick(kind: .face, version: stock.version, key: top)
        document.select(face, additive: false, generation: document.viewportGeneration)
        try await waitUntil { document.finishFaceEdgeScope == nil }
        let perimeter = try XCTUnwrap(document.command?.edges)
        XCTAssertEqual(perimeter.count, 4)
        await document.previewAndAssert()
        XCTAssertEqual(document.part.package.manifest.features.count, 2)
        document.cancelEditing()

        document.beginCommand(.chamfer)
        document.selectCommandEdge(try XCTUnwrap(perimeter.first), toggling: true)
        document.beginFinishFaceEdgePicking(.all)
        document.cancelCommand()
        XCTAssertEqual(document.command?.edges, Array(perimeter.prefix(1)))
        XCTAssertNil(document.finishFaceEdgeScope)

        document.beginFinishFaceEdgePicking(.all)
        let lookup = try XCTUnwrap(document.addFinishFaceEdges(top))
        await lookup.value
        let all = try XCTUnwrap(document.command?.edges)
        XCTAssertEqual(all.first, perimeter.first)
        XCTAssertEqual(Set(all).count, 5)
        XCTAssertTrue(Set(perimeter).isSubset(of: Set(all)))
        document.changeCommand { $0.amount = "1" }
        await document.previewAndAssert()
        document.applyPreview()
        let chamfer = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(chamfer.inputs, [.target(stock.version)] + all.map { .edge(stock.version, $0) })
        let finishedVersion = try XCTUnwrap(document.part.active[stock.id])
        let finished = try XCTUnwrap(document.part.versions[finishedVersion])
        let rimRemoved = (5 + 1.0 / 3) * Double.pi
        let perimeterRemoved = 100 - 4.0 / 3
        XCTAssertEqual(finished.scene.properties.volume, stock.scene.properties.volume - rimRemoved - perimeterRemoved, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], finished.version)
    }

    @MainActor func testBlueprintFinishCalloutsFollowEitherSplitHalf() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 36), thickness: 12)
        func topEdge(of body: EvaluatedBody, at y: Double) throws -> String {
            try body.edgeKey { points in
                points.count == 2 && points.allSatisfy { abs($0.y - y) < 1e-8 && abs($0.z - 12) < 1e-8 }
            }
        }
        let front = try topEdge(of: stock, at: 0)
        let (rounded, fillet) = try await addBody(.fillet(2), inputs: [.target(stock.version), .edge(stock.version, front)],
                                                name: "Front Fillet", to: history)
        let back = try topEdge(of: rounded, at: 36)
        let (finished, chamfer) = try await addBody(.chamfer(1.5), inputs: [.target(rounded.version), .edge(rounded.version, back)],
                                                  name: "Back Chamfer", to: history)
        let split = try await add(.bodySplit(.init(offset: 40)), inputs: [.target(finished.version), .datum(.yz)],
                                  name: "Split Plate", to: history)
        let positiveID = try XCTUnwrap(history.current.bodies.first { $0.id != stock.id }).id
        let size = CGSize(width: 800, height: 500)
        var camera = Camera()
        camera.fit(minimum: finished.scene.properties.minimum, maximum: finished.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let wide = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05, size: size, displayScale: 2))
        let rightPane = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.5, size: size, displayScale: 2))

        func checkLeaders(in part: PartEvaluation) async throws {
            let positive = try XCTUnwrap(part.bodies.first { $0.id == positiveID })
            for finish in [fillet, chamfer] {
                let isRound = finish.id == fillet.id
                let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == finish.id })
                func check(_ bodies: [EvaluatedBody], in view: BlueprintProjection, on expected: EvaluatedBody) async throws {
                    let source = try XCTUnwrap(BlueprintFaceCallout.Source(feature: record, bodies: bodies, in: part))
                    let result = try await source.verify(using: geometry)
                    let callout = try XCTUnwrap(result)
                    let label = try XCTUnwrap(callout.label(in: view, bodies: bodies, unit: .mm))
                    XCTAssertEqual(label.lines, [isRound ? "R 2 mm" : "Chamfer 1.5 mm"])
                    XCTAssertGreaterThanOrEqual(label.point.x, view.pane.minX + size.width / (2 * view.drawableSize.width))
                    let hit = try XCTUnwrap(view.pick(at: label.point, kind: .face, in: bodies))
                    XCTAssertEqual(hit.version, expected.version)
                    let pickedBody = try XCTUnwrap(bodies.first { $0.version == hit.version })
                    let face = try XCTUnwrap(hit.meshOrdinal)
                    XCTAssertEqual(pickedBody.scene.mesh.planarFaceKeys.contains(face), !isRound)
                    let (area, centroid) = try await geometry.measure(pickedBody.scene.solid, key: hit.key, kind: .area, meshOrdinal: face)
                    XCTAssertEqual(area, isRound ? 40 * .pi : 60 * sqrt(2), accuracy: 1e-7)
                    XCTAssertEqual(centroid.x, expected.id == positiveID ? 60 : 20, accuracy: 1e-7)
                    if !isRound {
                        let (_, normal) = try await geometry.plane(ofFace: hit.key, on: pickedBody.scene.solid, meshOrdinal: face)
                        assertDistance(normal, simd_normalize(SIMD3(0, 1, 1)), accuracy: 1e-8)
                    }
                    if expected.id == positiveID {
                        var capCamera = camera
                        capCamera.fit(minimum: positive.scene.properties.minimum, maximum: positive.scene.properties.maximum)
                        capCamera.angles = Camera.Orientation.left.angles
                        let capView = try XCTUnwrap(BlueprintProjection(camera: capCamera, split: 0.05, size: size, displayScale: 2))
                        let center = try XCTUnwrap(capView.projectedPoint(SIMD3(40, 18, 6)))
                        let cap = try XCTUnwrap(capView.pick(at: center, kind: .face, in: [positive]))
                        let (_, normal) = try await geometry.plane(ofFace: cap.key, on: positive.scene.solid, meshOrdinal: cap.meshOrdinal)
                        assertDistance(normal, SIMD3(-1, 0, 0), accuracy: 1e-8)
                        XCTAssertNil(callout.label(in: capView, bodies: [positive], unit: .mm))
                    }
                }
                try await check(part.bodies, in: rightPane, on: positive)
                if let negative = part.bodies.first(where: { $0.id == stock.id }) {
                    try await check([negative], in: wide, on: negative)
                }
            }
        }

        try await checkLeaders(in: history.current)
        try await edit(history, editing: split.id, checkDownstream: true) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == split.id })
            package.manifest.features[index].parameters = .bodySplit(try .init(offset: 40, result: .keepPositive))
        }
        XCTAssertEqual(history.current.bodies.map(\.id), [positiveID])
        try await checkLeaders(in: history.current)
        history.undo()
        XCTAssertEqual(Set(history.current.bodies.map(\.id)), [stock.id, positiveID])
        try await checkLeaders(in: history.current)
        let reopened = try await roundTrip(history, named: "Split Finish Plate.maccad")
        try await checkLeaders(in: reopened)
    }

    @MainActor func testBlueprintDraftCalloutsFollowTheTaperedWallAcrossSplitBody() async throws {
        let angle = Double.pi / 18
        for taperedExtrude in [false, true] {
            let history = makeHistory()
            let sketch = try await add(Feature.rectSketch(.zero, Point2(80, 36)), to: history)
            let extrusion = ExtrudeParameters(distance: 12, draftAngle: taperedExtrude ? angle : nil)
            let (stock, extrude) = try await addBody(.extrude(extrusion), inputs: [.profile(sketch.id)], to: history)
            let tapered: EvaluatedBody
            let feature: Feature
            if taperedExtrude {
                (tapered, feature) = (stock, extrude)
            } else {
                let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
                let front = try await stock.planarFace(normal: SIMD3(0, -1, 0), geometry: geometry)
                (tapered, feature) = try await addBody(.draft(.init(angle: angle)),
                    inputs: [.target(stock.version), .face(stock.version, top), .face(stock.version, front)], to: history)
            }
            try await add(.bodySplit(.init(offset: 40)), inputs: [.target(tapered.version), .datum(.yz)], to: history)
            let part = history.current
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == feature.id })
            let size = CGSize(width: 800, height: 500)
            var camera = Camera()
            camera.fit(minimum: tapered.scene.properties.minimum, maximum: tapered.scene.properties.maximum)
            camera.angles = Camera.Orientation.front.angles
            let wide = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05, size: size, displayScale: 2))
            for side in part.bodies {
                let bodies = [side]
                let source = try XCTUnwrap(BlueprintFaceCallout.Source(feature: record, bodies: bodies, in: part))
                let result = try await source.verify(using: geometry)
                let callout = try XCTUnwrap(result)
                let label = try XCTUnwrap(callout.label(in: wide, bodies: bodies, unit: .mm))
                XCTAssertEqual(label.lines, ["Draft 10°"])
                let hit = try XCTUnwrap(wide.pick(at: label.point, kind: .face, in: bodies))
                let (_, normal) = try await geometry.plane(ofFace: hit.key, on: side.scene.solid, meshOrdinal: hit.meshOrdinal)
                XCTAssertEqual(normal.x, 0, accuracy: 1e-8)
                XCTAssertEqual(normal.y, -cos(angle), accuracy: 1e-8)
                XCTAssertEqual(abs(normal.z), sin(angle), accuracy: 1e-8)
            }
        }
    }

    @MainActor func testBlueprintDraftLeaderTracksTheVisibleTaperedWall() async throws {
        let history = makeHistory()
        var profile = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let sketch = try await add(Feature.sketch(profile), to: history)
        try await append(Feature.extrude(sketch.id, distance: 18), to: history)
        let stock = try firstBody(in: history)
        var neutralKey: String?
        var wallKey: String?
        for ordinal in stock.scene.mesh.planarFaceKeys {
            let key = try XCTUnwrap(stock.scene.mesh.faceReferences[ordinal])
            let (_, normal) = try await geometry.plane(ofFace: key, on: stock.scene.solid)
            if normal.z > 0.99 { neutralKey = key }
            if normal.x > 0.99 { wallKey = key }
        }
        let neutral = try XCTUnwrap(neutralKey), wall = try XCTUnwrap(wallKey), angle = Double.pi / 12
        let (drafted, taper) = try await addBody(.draft(try DraftParameters(angle: angle)),
                            inputs: [.target(stock.version), .face(stock.version, neutral), .face(stock.version, wall)], to: history)
        let size = CGSize(width: 513, height: 409)
        var camera = Camera()
        camera.fit(minimum: drafted.scene.properties.minimum, maximum: drafted.scene.properties.maximum)
        camera.angles = Camera.Orientation.right.angles
        func lens(split: Double = 0.321) throws -> BlueprintProjection {
            try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        }
        func anchors(on body: EvaluatedBody) async throws -> BlueprintFaceAnchors {
            let path = try XCTUnwrap(BlueprintFacePath(from: drafted.version, to: body, in: history.current))
            return try await path.draftAnchors(walls: [wall], using: geometry)
        }
        func checkLeader(_ anchors: BlueprintFaceAnchors, on body: EvaluatedBody, in projection: BlueprintProjection,
                         normal expected: SIMD3<Double>) async throws -> CGPoint {
            let point = try XCTUnwrap(anchors.visiblePoint(in: projection, on: body.version, bodies: [body]))
            XCTAssertTrue(projection.pane.contains(point))
            let hit = try XCTUnwrap(projection.pick(at: point, kind: .face, in: [body]))
            XCTAssertEqual(hit.version, body.version)
            let (_, normal) = try await geometry.plane(ofFace: hit.key, on: body.scene.solid, meshOrdinal: hit.meshOrdinal)
            assertDistance(normal, expected, accuracy: 1e-8)
            return point
        }
        let initial = try await anchors(on: drafted)
        let facingRight = SIMD3(cos(angle), 0, -sin(angle))
        let anchor = try await checkLeader(initial, on: drafted, in: lens(), normal: facingRight)
        camera.projection = .perspective
        XCTAssertEqual(initial.visiblePoint(in: try lens(), on: drafted.version, bodies: [drafted]), anchor)
        XCTAssertNil(initial.visiblePoint(in: try lens(split: 0.95), on: drafted.version, bodies: [drafted]))
        camera.angles = Camera.Orientation.left.angles
        XCTAssertNil(initial.visiblePoint(in: try lens(), on: drafted.version, bodies: [drafted]))
        let move = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(90, 20, 10))
        try await append(Feature(.transform(move), inputs: [.target(drafted.version)]), to: history)
        let moved = try firstBody(in: history)
        camera.fit(minimum: moved.scene.properties.minimum, maximum: moved.scene.properties.maximum)
        camera.angles = Camera.Orientation.back.angles
        let facingBack = SIMD3(0, cos(angle), -sin(angle))
        _ = try await checkLeader(anchors(on: moved), on: moved, in: lens(), normal: facingBack)
        let notchSketch = try await add(Feature.rectSketch(Point2(45, 70), Point2(60, 85)), to: history)
        try await append(Feature.extrude(notchSketch.id, distance: 32, mode: .cut, extraInputs: [.target(moved.version)]), to: history)
        let trimmed = try firstBody(in: history)
        XCTAssertLessThan(trimmed.scene.properties.volume, moved.scene.properties.volume)
        _ = try await checkLeader(anchors(on: trimmed), on: trimmed, in: lens(), normal: facingBack)
    }

    @MainActor func testBlueprintExtrudeDraftLeaderTracksOuterWallAfterShellAndMove() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let angle = Double.pi / 20, distance = 24.0
        var outline = SketchDraft()
        try outline.positionedRoundedRectangle(lowerLeft: .zero, width: 52, height: 36, radius: 6)
        let profile = try await add(Feature.sketch(outline), to: history)
        let (blank, extrusion) = try await addBody(.extrude(.init(distance: distance, draftAngle: angle)),
                                                   inputs: [.profile(profile.id)], to: history)
        let up = SIMD3<Double>(0, 0, 1)
        let cap = try await blank.planarFace(normal: up, offset: distance, geometry: service)
        let base = try await blank.planarFace(normal: -up, offset: 0, geometry: service)
        let mesh = blank.scene.mesh
        let walls = Set(mesh.faceReferences.filter { $0.value != cap && $0.value != base }.keys)
        XCTAssertEqual(walls.count, 8)
        XCTAssertEqual(mesh.taperWallFaceKeys, walls)
        XCTAssertEqual(walls.intersection(mesh.planarFaceKeys).count, 4)
        let shell = try await add(.shell(try .init(thickness: 1.5, floorThickness: 2)),
                                  inputs: [.target(blank.version), .face(blank.version, cap)], to: history)
        let shelled = try firstBody(in: history)
        let move = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(85, 12, 3))
        let movedFeature = try await add(.transform(move), inputs: [.target(shelled.version)], to: history)
        let moved = try firstBody(in: history)
        let path = try XCTUnwrap(BlueprintFacePath(from: blank.version, to: moved, in: history.current))
        let anchors = try await path.extrudeDraftAnchors(using: service)
        let size = CGSize(width: 513, height: 409)
        var camera = Camera()
        camera.fit(minimum: moved.scene.properties.minimum, maximum: moved.scene.properties.maximum)
        camera.angles = Camera.Orientation.back.angles
        func projection(split: Double = 0.321) throws -> BlueprintProjection {
            try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        }
        let lens = try projection()
        let point = try XCTUnwrap(anchors.visiblePoint(in: lens, on: moved.version, bodies: [moved]))
        let face = try XCTUnwrap(lens.pick(at: point, kind: .face, in: [moved]))
        let (_, normal) = try await service.plane(ofFace: face.key, on: moved.scene.solid, meshOrdinal: face.meshOrdinal)
        assertDistance(normal, SIMD3(0, cos(angle), sin(angle)))
        XCTAssertNil(anchors.visiblePoint(in: try projection(split: 0.95), on: moved.version, bodies: [moved]))
        let bounds = moved.scene.properties
        let cover = try await service.box(width: bounds.maximum.x - bounds.minimum.x + 4,
                                          depth: 1, height: bounds.maximum.z - bounds.minimum.z + 4)
        let coverSolid = try await service.transform(cover, by: RigidTransform(
            translation: SIMD3(bounds.minimum.x - 2, bounds.maximum.y + 2, bounds.minimum.z - 2)))
        let coverScene = try await service.scene(for: coverSolid)
        let occluder = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: coverScene, rgba: nil)
        XCTAssertNil(anchors.visiblePoint(in: lens, on: moved.version, bodies: [moved, occluder]))
        camera.angles = Camera.Orientation.bottom.angles
        XCTAssertNil(anchors.visiblePoint(in: try projection(), on: moved.version, bodies: [moved]))

        try await editFeature(extrusion.id, in: history, checkDownstream: true) {
            $0.parameters = .extrude(.init(distance: distance, draftAngle: 0))
        }
        assertValid(history.current, extrusion.id, shell.id, movedFeature.id)
        let straight = try XCTUnwrap(history.current.versions[blank.version])
        XCTAssertTrue(straight.scene.mesh.taperWallFaceKeys.isEmpty)
    }

    @MainActor func testBlueprintPatternedExtrudeDraftLeadersUseOnlyPocketAndBossWalls() async throws {
        let service = geometry
        let angle = Double.pi / 15, radius = 4.0, depth = 8.0, stockHeight = 14.0
        let center = Point2(12, 12)
        let grid = CutPattern.rectangular(try .init(columns: 10, rows: 1, columnSpacing: 16, rowSpacing: 0))
        let ring = CutPattern.circular(try .init(count: 2, center: Point2(24, 17), sweep: 2 * .pi))
        let gridCenters = (0..<10).map { center + Point2(Double($0) * 16, 0) }
        let cases: [(mode: ExtrudeParameters.Mode, direction: ExtrudeParameters.Direction, offset: Double,
                     pattern: CutPattern, stockWidth: Double, centers: [Point2])] = [
            (.cut, .reverse, stockHeight, grid, 168, gridCenters),
            (.join, .normal, stockHeight - 2, ring, 48, [center, Point2(36, 22)])
        ]
        for sample in cases {
            let (history, stock, _) = try await makeStockHistory(size: Point2(sample.stockWidth, 34),
                                                                thickness: stockHeight, geometry: service)
            let profile = try await add(Feature.sketch(.circleDraft(center, radius: radius), offset: sample.offset), to: history)
            let settings = ExtrudeParameters(distance: depth, direction: sample.direction, mode: sample.mode,
                                             pattern: sample.pattern, draftAngle: angle)
            let (result, _) = try await addBody(.extrude(settings), inputs: [.profile(profile.id), .target(stock.version)], to: history)
            let mesh = result.scene.mesh
            let walls = mesh.taperWallFaceKeys
            XCTAssertEqual(walls.count, sample.centers.count, sample.mode.title)
            XCTAssertEqual(walls, Set(mesh.faceKeys).subtracting(mesh.planarFaceKeys), sample.mode.title)
            let overlap = stockHeight - sample.offset
            let span = depth - overlap
            let entryRadius = radius - overlap * tan(angle), endRadius = radius - depth * tan(angle)
            let expectedArea = .pi * (entryRadius + endRadius) * hypot(span, entryRadius - endRadius)
            var centroids: [UInt32: SIMD3<Double>] = [:]
            for wall in walls {
                let (area, centroid) = try await service.measure(result.scene.solid, key: "", kind: .area, meshOrdinal: wall)
                XCTAssertEqual(area, expectedArea, accuracy: 1e-7)
                centroids[wall] = centroid
            }
            let path = try XCTUnwrap(BlueprintFacePath(from: result.version, to: result, in: history.current))
            let anchors = try await path.extrudeDraftAnchors(using: service)
            let size = CGSize(width: 513, height: 409)
            let split = 0.62
            let pane = CGRect(x: size.width * split, y: 0, width: size.width * (1 - split), height: size.height)
            var camera = Camera()
            camera.angles = Camera.Orientation.top.angles
            // Frame each copy in the Blueprint pane to exercise walls outside an evenly sampled subset.
            for expected in sample.centers {
                let message = "\(sample.mode.title) wall at (\(expected.x), \(expected.y))"
                let wall = try XCTUnwrap(centroids.first {
                    hypot($0.value.x - expected.x, $0.value.y - expected.y) < 1e-7
                }, message)
                let padding = SIMD3(radius, radius, 2)
                camera.fit(minimum: wall.value - padding, maximum: wall.value + padding, viewport: size, region: pane)
                let top = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
                let point = try XCTUnwrap(anchors.visiblePoint(in: top, on: result.version, bodies: [result]), message)
                let hit = try XCTUnwrap(top.pick(at: point, kind: .face, in: [result]), message)
                XCTAssertEqual(hit.meshOrdinal, wall.key, message)
            }
            camera.angles = Camera.Orientation.bottom.angles
            let bottom = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
            XCTAssertNil(anchors.visiblePoint(in: bottom, on: result.version, bodies: [result]), sample.mode.title)
        }
    }

    @MainActor func testBlueprintTracksTaperedPocketWallsThroughJoinedPatternAndMirror() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(36, 24), thickness: 12, geometry: service)
        func taper(_ degrees: Int) throws -> DocumentParameter {
            try .init(name: "pocket_taper", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
        }
        try await setParameters([taper(10)], in: history)
        let outline = try await add(Feature.sketch(.circleDraft(Point2(12, 12), radius: 6), offset: 12), to: history)
        let (pocket, cut) = try await addBody(.extrude(.init(distance: 6, direction: .reverse, mode: .cut, draftAngle: .pi / 18)),
                                             inputs: [.profile(outline.id), .target(stock.version)], name: "Draft Pocket",
                                             expressions: [.init(field: .extrudeDraftAngle, formula: .init("pocket_taper", unit: .mm))], to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 36, rowSpacing: 0)
        let settings = try BodyPatternParameters(plane: .xy, pattern: .rectangular(grid), result: .joinSource)
        let (patterned, _) = try await addBody(.bodyPattern(settings), inputs: [.target(pocket.version)], name: "Join Pocket Tiles", to: history)
        let (joined, _) = try await addBody(.bodyMirror(.init(offset: 0, result: .joinSource)),
                                            inputs: [.target(patterned.version), .datum(.yz)], name: "Mirror Pocket Tiles", to: history)

        func label(on body: EvaluatedBody, in part: PartEvaluation) async throws -> BlueprintFaceCallout {
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == cut.id })
            let source = try XCTUnwrap(BlueprintFaceCallout.Source(feature: feature, bodies: [body], in: part))
            let result = try await source.verify(using: service)
            return try XCTUnwrap(result)
        }
        func projection(at x: Double) throws -> BlueprintProjection {
            let size = CGSize(width: 660, height: 460), split = 0.5
            let pane = CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
            let center = SIMD3(x, 12, 9), margin = SIMD3<Double>(6, 6, 3)
            var camera = Camera()
            camera.angles = Camera.Orientation.top.angles
            camera.fit(minimum: center - margin, maximum: center + margin, viewport: size, region: pane)
            return try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        }
        func verify(_ callout: BlueprintFaceCallout, on body: EvaluatedBody, x: Double, degrees: Int) async throws {
            let lens = try projection(at: x)
            let label = try XCTUnwrap(callout.label(in: lens, bodies: [body], unit: .mm), "Expected the pocket wall at X = \(x)")
            XCTAssertEqual(label.lines, ["Draft \(degrees)°"])
            let hit = try XCTUnwrap(lens.pick(at: label.point, kind: .face, in: [body]))
            XCTAssertEqual(hit.version, body.version)
            let face = try XCTUnwrap(hit.meshOrdinal)
            XCTAssertFalse(body.scene.mesh.planarFaceKeys.contains(face))
            let (_, center) = try await service.measure(body.scene.solid, key: "", kind: .area, meshOrdinal: face)
            XCTAssertEqual(center.x, x, accuracy: 1e-6)
            XCTAssertEqual(center.y, 12, accuracy: 1e-6)
        }
        let initial = try await label(on: joined, in: history.current)
        for x in [-48.0, -12, 12, 48] { try await verify(initial, on: joined, x: x, degrees: 10) }

        // Fill just one original pocket. The label must keep following verified walls elsewhere.
        let plug = try await add(Feature.sketch(.circleDraft(Point2(12, 12), radius: 7), offset: 5), to: history)
        let (filled, _) = try await addBody(.extrude(.init(distance: 7, mode: .join)),
                                            inputs: [.profile(plug.id), .target(joined.version)], name: "Fill Original Pocket", to: history)
        let remaining = try await label(on: filled, in: history.current)
        XCTAssertNil(remaining.label(in: try projection(at: 12), bodies: [filled], unit: .mm))
        try await verify(remaining, on: filled, x: -48, degrees: 10)
        try await setParameters([taper(14)], in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Joined Taper.maccad")
        let replayed = try firstBody(in: reopened)
        let replayedLabel = try await label(on: replayed, in: reopened)
        XCTAssertNil(replayedLabel.label(in: try projection(at: 12), bodies: [replayed], unit: .mm))
        try await verify(replayedLabel, on: replayed, x: -48, degrees: 14)
    }

    @MainActor func testBlueprintFinishLeadersUseVisibleIndependentCopiesAndTheirScale() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(26, 18), thickness: 8, geometry: service)
        let front = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y) < 1e-7 && abs($0.z - 8) < 1e-7 }
        }
        let (rounded, fillet) = try await addBody(.fillet(1.5), inputs: [.target(stock.version), .edge(stock.version, front)], to: history)
        let back = try rounded.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 18) < 1e-7 && abs($0.z - 8) < 1e-7 }
        }
        let (finished, chamfer) = try await addBody(.chamfer(2), inputs: [.target(rounded.version), .edge(rounded.version, back)], to: history)
        let mirror = try await add(.bodyMirror(.init(offset: 30)), inputs: [.target(finished.version), .datum(.yz)], to: history)
        let mirrored = try bodyFor(mirror.id, in: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 70, rowSpacing: 0)
        let copies = try BodyPatternParameters(plane: .xy, pattern: .rectangular(grid))
        let pattern = try await add(.bodyPattern(copies), inputs: [.target(mirrored.version)], to: history)
        let translated = try bodyFor(pattern.id, in: history)
        let scale = try await add(.bodyScale(.init(factor: 2, pivot: .custom(SIMD3(117, 0, 0)))),
                                  inputs: [.target(translated.version)], to: history)
        let enlarged = try bodyFor(scale.id, in: history)
        let bodies = [finished, mirrored, enlarged]
        let size = CGSize(width: 640, height: 440), split = 0.45
        let pane = CGRect(x: size.width * split, y: 0, width: size.width * (1 - split), height: size.height)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: enlarged.scene.properties.minimum, maximum: enlarged.scene.properties.maximum, viewport: size, region: pane)
        let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        for frontBody in [finished, mirrored] {
            let rightEdge = try XCTUnwrap(projection.projectedPoint(frontBody.scene.properties.maximum))
            XCTAssertLessThan(rightEdge.x, projection.pane.minX)
        }
        for (id, line, isRound) in [(fillet.id, "R 3 mm", true), (chamfer.id, "Chamfer 4 mm", false)] {
            let feature = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == id })
            let source = try XCTUnwrap(BlueprintFaceCallout.Source(feature: feature, bodies: bodies, in: history.current))
            let result = try await source.verify(using: service)
            let callout = try XCTUnwrap(result)
            let label = try XCTUnwrap(callout.label(in: projection, bodies: bodies, unit: .mm))
            let hit = try XCTUnwrap(projection.pick(at: label.point, kind: .face, in: bodies))
            XCTAssertEqual(hit.version, enlarged.version)
            XCTAssertEqual(label.lines, [line])
            let face = try XCTUnwrap(hit.meshOrdinal)
            XCTAssertEqual(enlarged.scene.mesh.planarFaceKeys.contains(face), !isRound)
            let (_, centroid) = try await service.measure(enlarged.scene.solid, key: "", kind: .area, meshOrdinal: face)
            XCTAssertGreaterThan(centroid.z, 12)
            XCTAssertEqual(centroid.y < 6, isRound)
        }
    }

    @MainActor func testBlueprintFilletLeaderUsesItsVisibleGeneratedFace() async throws {
        let history = makeHistory()
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let sketch = try await add(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)], to: history)
        try await append(Feature(.extrude(ExtrudeParameters(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        let stock = try firstBody(in: history)
        let edgeKey = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.z - 8) < 1e-4 && abs($0.y) < 1e-4 }
        }
        let (rounded, fillet) = try await addBody(.fillet(1.5), inputs: [.target(stock.version), .edge(stock.version, edgeKey)], to: history)
        let anchors = BlueprintFaceAnchors(mesh: rounded.scene.mesh, faces: rounded.scene.mesh.filletFaceKeys)
        XCTAssertFalse(rounded.scene.mesh.filletFaceKeys.isEmpty)
        var camera = Camera()
        camera.fit(minimum: rounded.scene.properties.minimum, maximum: rounded.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 513, height: 409), split = 0.321
        let blueprint = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        let anchor = try XCTUnwrap(anchors.visiblePoint(in: blueprint, on: rounded.version, bodies: [rounded]))
        XCTAssertTrue(blueprint.pane.contains(anchor))
        guard case .solid(let hit)? = ViewportPick.findSelection(point: SIMD2(Float(anchor.x), Float(size.height - anchor.y)),
                                                                size: size, camera: camera, bodies: [rounded],
                                                                kind: .face, split: split, drawableSize: blueprint.drawableSize,
                                                                radius: 0) else { return XCTFail("Expected a generated fillet face.") }
        XCTAssertEqual(hit.version, rounded.version)
        XCTAssertTrue(rounded.scene.mesh.filletFaceKeys.contains(try XCTUnwrap(hit.meshOrdinal)))
        camera.projection = .perspective
        let comparison = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        XCTAssertEqual(anchors.visiblePoint(in: comparison, on: rounded.version, bodies: [rounded]), anchor)
        let clipped = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.68, size: size, displayScale: 2))
        let clippedAnchor = try XCTUnwrap(anchors.visiblePoint(in: clipped, on: rounded.version, bodies: [rounded]))
        XCTAssertTrue(clipped.pane.contains(clippedAnchor))
        let clippedHit = try XCTUnwrap(clipped.pick(at: clippedAnchor, kind: .face, in: [rounded]))
        XCTAssertTrue(rounded.scene.mesh.filletFaceKeys.contains(try XCTUnwrap(clippedHit.meshOrdinal)))
        let narrow = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.95, size: size, displayScale: 2))
        XCTAssertNil(anchors.visiblePoint(in: narrow, on: rounded.version, bodies: [rounded]))
        let front = try await geometry.box(width: 64, depth: 44, height: 1)
        let cover = try await geometry.transform(front, by: RigidTransform(translation: SIMD3(-2, -2, 10)))
        let coverScene = try await geometry.scene(for: cover)
        let occluder = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: coverScene, rgba: nil)
        XCTAssertNil(anchors.visiblePoint(in: comparison, on: rounded.version, bodies: [rounded, occluder]))
        let move = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(90, 20, 10))
        try await append(Feature(.transform(move), inputs: [.target(rounded.version)]), to: history)
        let moved = try firstBody(in: history)
        XCTAssertNotNil(BlueprintRigidPlacement(from: rounded.version, to: moved.version, in: history.current))
        XCTAssertEqual(moved.scene.mesh.filletFaceKeys.count, rounded.scene.mesh.filletFaceKeys.count)
        XCTAssertEqual(moved.scene.properties.volume, rounded.scene.properties.volume, accuracy: 1e-8)
        camera.fit(minimum: moved.scene.properties.minimum, maximum: moved.scene.properties.maximum)
        let movedLens = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        let movedAnchors = BlueprintFaceAnchors(mesh: moved.scene.mesh, faces: moved.scene.mesh.filletFaceKeys)
        let movedAnchor = try XCTUnwrap(movedAnchors.visiblePoint(in: movedLens, on: moved.version, bodies: [moved]))
        let movedHit = try XCTUnwrap(movedLens.pick(at: movedAnchor, kind: .face, in: [moved]))
        XCTAssertEqual(movedHit.version, moved.version)
        XCTAssertTrue(moved.scene.mesh.filletFaceKeys.contains(try XCTUnwrap(movedHit.meshOrdinal)))
        var support: (String, SketchFrame)?
        for ordinal in moved.scene.mesh.planarFaceKeys {
            guard let key = moved.scene.mesh.faceReferences[ordinal] else { continue }
            let frame = try await geometry.frame(of: key, on: moved.scene.solid)
            if frame.normal.z > 0.9 { support = (key, frame); break }
        }
        let (key, frame) = try XCTUnwrap(support)
        let pocket = try HoleParameters(frame: frame, center: Point2(70, 50), diameter: 8, depth: .blind(4))
        try await append(Feature(.hole(pocket), inputs: [.target(moved.version), .face(moved.version, key)]), to: history)
        let cutBody = try firstBody(in: history)
        let afterCut = try XCTUnwrap(BlueprintFacePath(from: rounded.version, to: cutBody, in: history.current))
        let surviving = try await afterCut.filletAnchors(using: geometry)
        let retainedAnchor = try XCTUnwrap(surviving.visiblePoint(in: movedLens, on: cutBody.version, bodies: [cutBody]))
        let retainedPick = try XCTUnwrap(movedLens.pick(at: retainedAnchor, kind: .face, in: [cutBody]))
        XCTAssertEqual(retainedPick.version, cutBody.version)
        let retainedFace = try XCTUnwrap(retainedPick.meshOrdinal), originalFace = try XCTUnwrap(movedHit.meshOrdinal)
        let (retainedArea, _) = try await geometry.measure(cutBody.scene.solid, key: "", kind: .area, meshOrdinal: retainedFace)
        let (originalArea, _) = try await geometry.measure(moved.scene.solid, key: "", kind: .area, meshOrdinal: originalFace)
        XCTAssertEqual(retainedArea, originalArea, accuracy: 1e-8)
        let removal = try await add(Feature.rectSketch(Point2(87, 17), Point2(94, 82)), to: history)
        try await append(Feature.extrude(removal.id, distance: 20, mode: .cut, extraInputs: [.target(cutBody.version)]), to: history)
        let final = try firstBody(in: history)
        let afterRemoval = try XCTUnwrap(BlueprintFacePath(from: rounded.version, to: final, in: history.current))
        let removed = try await afterRemoval.filletAnchors(using: geometry)
        XCTAssertNil(removed.visiblePoint(in: movedLens, on: final.version, bodies: [final]))

        history.undo()
        try await append(Feature(.bodyScale(try .init(factor: 2, pivot: nil)), inputs: [.target(cutBody.version)]), to: history)
        let scaled = try firstBody(in: history)
        let path = try XCTUnwrap(BlueprintFacePath(from: rounded.version, to: scaled, in: history.current))
        XCTAssertEqual(path.lengthScale, 2)
        camera.fit(minimum: scaled.scene.properties.minimum, maximum: scaled.scene.properties.maximum)
        let scaledLens = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        let scaledAnchors = try await path.filletAnchors(using: geometry)
        XCTAssertNotNil(scaledAnchors.visiblePoint(in: scaledLens, on: scaled.version, bodies: [scaled]))
    }

    func testConstraintStatusDragAndResiduals() throws {
        let circle = SketchEntity(.circle(center: .zero, radius: 5))
        let line = SketchEntity(.line(.zero, Point2(6, 3)), construction: true)
        let center = SketchRef(circle.id, .center), start = SketchRef(line.id, .start), end = SketchRef(line.id, .end)
        let circleRef = SketchRef(circle.id, .entity), direction = SketchRef(line.id, .entity)
        let datum = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        var draft = SketchDraft(entities: [circle, line, datum])
        let solver = SketchSolver(), free = try solver.solve(draft)
        XCTAssertEqual(free.status, .underconstrained)
        XCTAssertEqual(free.degreesOfFreedom, 11)
        let drag = try solver.solve(draft, drag: SketchSolver.Drag(center, to: Point2(20, 17)))
        XCTAssertEqual(try XCTUnwrap(drag.sketch.point(center)).y, 17, accuracy: 1e-5)
        XCTAssertEqual(drag.degreesOfFreedom, free.degreesOfFreedom)
        draft.constraints = [.init(.coincident, [center, .origin]), .init(.radius, [circleRef], .scalar(8)),
            .init(.coincident, [start, center]), .init(.length, [direction], .scalar(10)),
            .init(.fixPoint, [SketchRef(datum.id, .start)], .point(.zero)),
            .init(.fixPoint, [SketchRef(datum.id, .end)], .point(Point2(10, 0))),
            .init(.angle, [SketchRef(datum.id, .entity), direction], .scalar(.pi / 3))
        ]
        let solved = try solver.solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.degreesOfFreedom, 0)
        XCTAssertLessThanOrEqual(solved.linearResidual, 1e-5)
        XCTAssertLessThanOrEqual(solved.angularResidual, 1e-6)
        XCTAssertEqual(try XCTUnwrap(solved.sketch.point(end)).y, 10 * sin(.pi / 3), accuracy: 1e-5)
        var redundant = solved.sketch
        redundant.constraints.append(.init(.radius, [circleRef], .scalar(8)))
        XCTAssertEqual(try solver.solve(redundant).status, .redundant)
        redundant.constraints[redundant.constraints.count - 1].value = .scalar(2)
        let rejected = try solver.solve(redundant)
        XCTAssertFalse(rejected.status.accepted)
        XCTAssertNil(rejected.degreesOfFreedom)
        XCTAssertEqual(rejected.sketch.entities, solved.sketch.entities)
    }

    func testDraggingConstrainedEndpointsToTheOppositeSide() throws {
        let solver = SketchSolver()
        let roles: [(SketchRef.Role, SketchRef.Role)] = [(.start, .end), (.end, .start)]
        let origin = Point2(90_000, -10_000)
        for (dragged, other) in roles {
            let freePoint = origin + Point2(10, 0)
            let line = SketchEntity(dragged == .start ? .line(freePoint, origin) : .line(origin, freePoint))
            let point = SketchRef(line.id, dragged), anchor = SketchRef(line.id, other)
            let draft = SketchDraft(entities: [line], constraints: [.init(.fixPoint, [anchor], .point(origin)),
                .init(.length, [.init(line.id, .entity)], .scalar(10))
            ])
            let destination = origin - Point2(10, 0), result = try solver.solve(draft, drag: .init(point, to: destination))
            XCTAssertEqual(result.status, .underconstrained)
            XCTAssertEqual(result.degreesOfFreedom, 1)
            assertDistance(try XCTUnwrap(result.sketch.point(point)), destination, accuracy: 1e-8)
            assertDistance(try XCTUnwrap(result.sketch.point(anchor)), origin, accuracy: 1e-8)
            XCTAssertEqual(result.sketch.constraints, draft.constraints)
            let rejected = try solver.solve(result.sketch, drag: .init(point, to: origin + Point2(9, 0)))
            XCTAssertFalse(rejected.status.accepted)
            XCTAssertEqual(rejected.sketch, result.sketch)
        }
        for sweep in [Double.pi / 4, -Double.pi / 4] {
            for (dragged, other) in roles {
                let start = dragged == .start ? Double.pi / 2 : Double.pi / 2 - sweep
                let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: start, sweep: sweep))
                let point = SketchRef(arc.id, dragged), opposite = SketchRef(arc.id, other)
                let draft = SketchDraft(entities: [arc], constraints: [.init(.fixPoint, [.init(arc.id, .center)], .point(.zero)),
                    .init(.radius, [.init(arc.id, .entity)], .scalar(10))
                ])
                let destination = Point2(0, -10), result = try solver.solve(draft, drag: .init(point, to: destination))
                XCTAssertEqual(result.status, .underconstrained)
                XCTAssertEqual(result.degreesOfFreedom, 2)
                XCTAssertEqual(result.sketch.constraints, draft.constraints)
                assertDistance(try XCTUnwrap(result.sketch.point(point)), destination, accuracy: 1e-8)
                assertDistance(try XCTUnwrap(result.sketch.point(opposite)), try XCTUnwrap(draft.point(opposite)), accuracy: 1e-8)
                guard case .arc(_, let radius, _, let solvedSweep) = result.sketch.entities[0].curve else {
                    return XCTFail("Expected the constrained arc.")
                }
                XCTAssertEqual(radius, 10, accuracy: 1e-8)
                XCTAssertEqual(solvedSweep, (sweep < 0 ? -1.25 : 1.25) * .pi, accuracy: 1e-8)
            }
        }
    }

    func testSketchPointerDragFindsNearbyFeasiblePointAtScreenPrecision() throws {
        let solver = SketchSolver(), anchor = Point2(90_000, -10_000)
        let line = SketchEntity(.line(anchor, anchor + Point2(40, 0)), construction: true)
        let start = SketchRef(line.id, .start), end = SketchRef(line.id, .end)
        let draft = SketchDraft(entities: [line], constraints: [.init(.fixPoint, [start], .point(anchor)),
            .init(.length, [.init(line.id, .entity)], .scalar(40))
        ])
        let cursor = anchor + Point2(-40.12, 0.06), tolerance = 0.25
        let exact = try solver.solve(draft, drag: .init(end, to: cursor))
        XCTAssertFalse(exact.status.accepted)
        XCTAssertEqual(exact.sketch, draft)
        let nearby = try solver.solve(draft, drag: .init(end, to: cursor, cursorTolerance: tolerance))
        XCTAssertEqual(nearby.status, .underconstrained)
        XCTAssertEqual(nearby.degreesOfFreedom, 1)
        XCTAssertEqual(nearby.sketch.constraints, draft.constraints)
        let nearbyStart = try XCTUnwrap(nearby.sketch.point(start)), nearbyEnd = try XCTUnwrap(nearby.sketch.point(end))
        XCTAssertLessThanOrEqual(simd_distance(nearbyEnd, cursor), tolerance)
        assertDistance(nearbyStart, anchor, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(nearbyStart, nearbyEnd), 40, accuracy: 1e-8)
        let impossible = try solver.solve(nearby.sketch, drag: .init(end, to: anchor + Point2(42, 0), cursorTolerance: tolerance))
        XCTAssertFalse(impossible.status.accepted)
        XCTAssertEqual(impossible.sketch, nearby.sketch)
        let circle = SketchEntity(.circle(center: anchor + Point2(40, 2), radius: 2))
        let center = SketchRef(circle.id, .center)
        let coupled = SketchDraft(entities: [line, circle], constraints: [.init(.fixPoint, [start], .point(anchor)),
            .init(.horizontal, [.init(line.id, .entity)]),
            .init(.length, [.init(line.id, .entity)], .scalar(40)),
            .init(.radius, [.init(circle.id, .entity)], .scalar(2)),
            .init(.tangent, [.init(line.id, .entity), .init(circle.id, .entity)])
        ])
        let coupledCursor = anchor + Point2(25, 2.18)
        let tangentDrag = try solver.solve(coupled, drag: .init(center, to: coupledCursor, cursorTolerance: tolerance))
        XCTAssertEqual(tangentDrag.status, .underconstrained)
        XCTAssertEqual(tangentDrag.degreesOfFreedom, 1)
        XCTAssertEqual(tangentDrag.sketch.constraints, coupled.constraints)
        let tangentCenter = try XCTUnwrap(tangentDrag.sketch.point(center))
        XCTAssertLessThanOrEqual(simd_distance(tangentCenter, coupledCursor), tolerance)
        XCTAssertEqual(tangentCenter.y, anchor.y + 2, accuracy: SketchSolver.linearTolerance)
    }

    func testDrivenArcChordCanLeaveSemicircleWithoutFlippingItsBranch() throws {
        let solver = SketchSolver(), origin = Point2(90_000, -10_000)
        for initialSweep in [Double.pi, -.pi, .pi + 0.01, -(.pi + 0.01)] {
            let arc = SketchEntity(.arc(center: origin, radius: 10, startAngle: 0.4, sweep: initialSweep))
            let start = SketchRef(arc.id, .start), end = SketchRef(arc.id, .end)
            var draft = SketchDraft(entities: [arc], constraints: [.init(.fixPoint, [.init(arc.id, .center)], .point(origin)),
                .init(.radius, [.init(arc.id, .entity)], .scalar(10))
            ])
            let choice = try XCTUnwrap(draft.constraintChoices(for: [end, start]).first { $0.kind == .distance })
            let chord = SketchConstraint(.distance, choice.references, .scalar(15))
            draft.constraints.append(chord)
            let shortened = try solver.solve(draft)
            XCTAssertEqual(shortened.status, .underconstrained)
            XCTAssertEqual(shortened.degreesOfFreedom, 1)
            guard case .arc(let center, let radius, _, let sweep) = shortened.sketch.entities.first?.curve else {
                return XCTFail("Expected a solved arc")
            }
            assertDistance(center, origin, accuracy: 1e-8)
            XCTAssertEqual(radius, 10, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(try XCTUnwrap(shortened.sketch.point(start)),
                                         try XCTUnwrap(shortened.sketch.point(end))), 15, accuracy: 1e-8)
            let minor = 2 * asin(0.75), expected = abs(initialSweep) > .pi ? 2 * .pi - minor : minor
            XCTAssertEqual(sweep, initialSweep < 0 ? -expected : expected, accuracy: 1e-8)
            var edited = shortened.sketch
            edited.constraints[2].value = .scalar(19.999999)
            let lengthened = try solver.solve(edited)
            XCTAssertEqual(lengthened.status, .underconstrained)
            XCTAssertEqual(lengthened.degreesOfFreedom, 1)
            let a = try XCTUnwrap(lengthened.sketch.point(start)), b = try XCTUnwrap(lengthened.sketch.point(end))
            XCTAssertEqual(simd_distance(a, b), 19.999999, accuracy: 1e-8)
            edited = lengthened.sketch
            edited.constraints[2].value = .scalar(21)
            let impossible = try solver.solve(edited)
            XCTAssertFalse(impossible.status.accepted)
            XCTAssertEqual(impossible.sketch.entities, lengthened.sketch.entities)
        }
    }

    func testDrivingAClosingLinePreservesTheCircularSegment() throws {
        let solver = SketchSolver(), center = Point2(300, -120)
        let cases: [(SketchConstraint.Kind, Double)] = [(.length, .pi), (.distance, -(.pi + 0.01))]
        for (kind, sweep) in cases {
            let arc = SketchEntity(.arc(center: center, radius: 10, startAngle: .pi / 2 - sweep / 2, sweep: sweep))
            let line = SketchEntity(.line(try XCTUnwrap(arc.curve.point(.end)), try XCTUnwrap(arc.curve.point(.start))))
            let arcStart = SketchRef(arc.id, .start), arcEnd = SketchRef(arc.id, .end)
            let lineStart = SketchRef(line.id, .start), lineEnd = SketchRef(line.id, .end)
            let lineEntity = SketchRef(line.id, .entity)
            var draft = SketchDraft(entities: [arc, line], constraints: [.init(.fixPoint, [.init(arc.id, .center)], .point(center)),
                .init(.radius, [.init(arc.id, .entity)], .scalar(10)),
                .init(.coincident, [arcEnd, lineStart]), .init(.coincident, [arcStart, lineEnd]),
                .init(.horizontal, [lineEntity])
            ])
            let choice = try XCTUnwrap(draft.constraintChoices(for: kind == .length ? [lineEntity] : [lineStart, lineEnd])
                .first { $0.kind == kind })
            let dimensionIndex = draft.constraints.count
            draft.constraints.append(.init(kind, choice.references, .scalar(15)))
            for target in [15.0, 19.9999, 2.0] {
                draft.constraints[dimensionIndex].value = .scalar(target)
                let solved = try solver.solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained)
                guard case .arc(let solvedCenter, let radius, let start, let solvedSweep) = solved.sketch.entities[0].curve else {
                    return XCTFail("Expected a circular segment.")
                }
                let minor = 2 * asin(target / 20), expected = sweep > 0 ? minor : -(2 * .pi - minor)
                XCTAssertEqual(solvedSweep, expected, accuracy: 1e-8)
                XCTAssertEqual(sin(start + solvedSweep / 2), 1, accuracy: 1e-8)
                XCTAssertEqual(radius, 10, accuracy: 1e-8)
                assertDistance(solvedCenter, center, accuracy: 1e-8)
                let a = try XCTUnwrap(solved.sketch.point(lineStart)), b = try XCTUnwrap(solved.sketch.point(lineEnd))
                XCTAssertEqual(a.y, b.y, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(a, b), target, accuracy: 1e-8)
                assertDistance(a, try XCTUnwrap(solved.sketch.point(arcEnd)), accuracy: 1e-8)
                assertDistance(b, try XCTUnwrap(solved.sketch.point(arcStart)), accuracy: 1e-8)
                draft = solved.sketch
            }
            let prior = draft.entities
            draft.constraints[dimensionIndex].value = .scalar(21)
            let impossible = try solver.solve(draft)
            XCTAssertFalse(impossible.status.accepted)
            XCTAssertEqual(impossible.sketch.entities, prior)
        }
    }

    func testIndependentSketchGroupsSolveAndPreserveAtomicEdits() throws {
        final class TestClock: @unchecked Sendable {
            private let lock = NSLock()
            private var time: UInt64 = 0
            func advance() -> UInt64 { lock.withLock { time += 10_000_000; return time } }
        }
        var draft = SketchDraft(), rectangles: [[CADID]] = []
        for index in 0..<100 {
            let corner = Point2(Double(index % 20) * 18, Double(index / 20) * 12)
            rectangles.append(try draft.rectangle(corner, corner + Point2(10, 7), dimensioned: true))
        }
        let solver = SketchSolver(), first = try solver.solve(draft)
        XCTAssertEqual(first.status, .fullyConstrained)
        XCTAssertEqual(first.degreesOfFreedom, 0)
        let bottom = SketchRef(rectangles[0][0], .entity)
        let width = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .length && $0.refs == [bottom] })
        draft.constraints[width].value = .scalar(11)
        let circle = SketchEntity(.circle(center: Point2(8, 9), radius: 3), construction: true)
        let center = SketchRef(circle.id, .center), destination = Point2(9, 10)
        draft.entities.append(circle)
        let edited = try solver.solve(draft, drag: .init(center, to: destination))
        XCTAssertEqual(edited.status, .underconstrained)
        XCTAssertEqual(edited.degreesOfFreedom, 3)
        XCTAssertLessThanOrEqual(edited.linearResidual, SketchSolver.linearTolerance)
        XCTAssertLessThanOrEqual(edited.angularResidual, SketchSolver.angularTolerance)
        XCTAssertEqual(try XCTUnwrap(edited.sketch.point(.init(rectangles[0][0], .end))).x, 11, accuracy: 1e-5)
        XCTAssertLessThanOrEqual(simd_distance(try XCTUnwrap(edited.sketch.point(center)), destination), 1e-5)
        XCTAssertEqual(Array(edited.sketch.entities.dropFirst(4).dropLast()), Array(first.sketch.entities.dropFirst(4)))
        var invalid = edited.sketch
        invalid.constraints[width].value = .scalar(12)
        let lastBottom = SketchRef(rectangles[99][0], .entity)
        invalid.constraints.append(.init(.length, [lastBottom], .scalar(5)))
        let rejected = try solver.solve(invalid)
        XCTAssertFalse(rejected.status.accepted)
        XCTAssertEqual(rejected.sketch, invalid, "A failed group must prevent solved changes in all other groups.")
        XCTAssertNil(rejected.degreesOfFreedom)
        let clock = TestClock()
        let expired = try SketchSolver(now: { clock.advance() }).solve(draft)
        XCTAssertEqual(expired.status, .nonconvergent)
        XCTAssertEqual(expired.sketch, draft, "The solve deadline is shared by the entire sketch.")
    }

    func testDimensionEditPropagatesThroughAConnectedProfileWithinTheSolveDeadline() throws {
        var draft = SketchDraft(), position = Point2.zero
        for index in 0..<140 {
            let horizontal = index.isMultiple(of: 2), end = position + (horizontal ? Point2(4, 0) : Point2(0, 3))
            let line = SketchEntity(.line(position, end)), start = SketchRef(line.id, .start)
            let entity = SketchRef(line.id, .entity)
            if let previous = draft.entities.last {
                draft.constraints.append(.init(.coincident, [.init(previous.id, .end), start]))
            } else { draft.constraints.append(.init(.fixPoint, [start], .point(position))) }
            draft.entities.append(line)
            draft.constraints.append(.init(horizontal ? .horizontal : .vertical, [entity]))
            draft.constraints.append(.init(.length, [entity], .scalar(horizontal ? 4 : 3)))
            position = end
        }
        let solver = SketchSolver(), original = try solver.solve(draft)
        XCTAssertEqual(original.status, .fullyConstrained)
        let firstLine = try XCTUnwrap(draft.entities.first), lastLine = try XCTUnwrap(draft.entities.last)
        let dimension = try XCTUnwrap(draft.constraints.firstIndex {
            $0.kind == .length && $0.refs == [SketchRef(firstLine.id, .entity)]
        })
        draft.constraints[dimension].value = .scalar(5)
        let edited = try solver.solve(draft)
        XCTAssertEqual(edited.status, .fullyConstrained)
        XCTAssertEqual(edited.degreesOfFreedom, 0)
        XCTAssertLessThanOrEqual(edited.linearResidual, SketchSolver.linearTolerance)
        XCTAssertLessThanOrEqual(edited.angularResidual, SketchSolver.angularTolerance)
        let start = try XCTUnwrap(edited.sketch.point(.init(firstLine.id, .start)))
        let first = try XCTUnwrap(edited.sketch.point(.init(firstLine.id, .end)))
        let last = try XCTUnwrap(edited.sketch.point(.init(lastLine.id, .end)))
        XCTAssertEqual(simd_length(start), 0, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(start, first), 5, accuracy: 1e-7)
        assertXY(last, position.x + 1, position.y, accuracy: 1e-6)
    }

    @MainActor func testDrawingPreviewFollowsMovedEndpointAndMidpointSnaps() throws {
        let tools = SketchTools()
        let rail = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        let oldDraft = SketchDraft(entities: [rail])
        var editedDraft = oldDraft
        let newEnd = Point2(10, 6)
        editedDraft.entities[0].curve = .line(.zero, newEnd)
        let end = SketchRef(rail.id, .end)

        tools.choose(.circle)
        tools.guides = [Point2(10, 0)]
        tools.guideSnaps = [.point(end)]
        XCTAssertEqual(tools.drawingPreviewGuides(in: oldDraft), [Point2(10, 0)])
        XCTAssertEqual(tools.drawingPreviewGuides(in: editedDraft), [newEnd])
        var circleDraft = editedDraft
        try SketchTools.draw(.circle, guides: tools.guides + [Point2(18, 12)], snaps: tools.guideSnaps + [nil], in: &circleDraft)
        let circle = try XCTUnwrap(circleDraft.entities.last)
        XCTAssertEqual(circle.curve, .circle(center: newEnd, radius: 10))
        XCTAssertEqual(circleDraft.constraints.last?.refs, [SketchRef(circle.id, .center), end])

        tools.choose(.line)
        let freeEnd = Point2(9, 11), newMidpoint = Point2(5, 3)
        tools.guides = [Point2(5, 0), freeEnd]
        tools.guideSnaps = [.midpoint(rail.id), nil]
        XCTAssertEqual(tools.drawingPreviewGuides(in: oldDraft), [Point2(5, 0), freeEnd])
        XCTAssertEqual(tools.drawingPreviewGuides(in: editedDraft), [newMidpoint, freeEnd])
        var lineDraft = editedDraft
        try SketchTools.draw(.line, guides: tools.guides, snaps: tools.guideSnaps, in: &lineDraft)
        let line = try XCTUnwrap(lineDraft.entities.last)
        XCTAssertEqual(line.curve, .line(newMidpoint, freeEnd))
        XCTAssertEqual(lineDraft.constraints.last?.kind, .midpoint)
        XCTAssertEqual(lineDraft.constraints.last?.refs, [SketchRef(line.id, .start), SketchRef(rail.id, .entity)])
    }

    func testOppositeRectangleCornersKeepBothSnapReferences() throws {
        let support = SketchEntity(.line(Point2(10, 0), Point2(0, 8)), construction: true)
        let start = SketchRef(support.id, .start), end = SketchRef(support.id, .end)
        var sketch = SketchDraft(entities: [support], constraints: [SketchConstraint(.fixPoint, [start], .point(Point2(10, 0))),
            SketchConstraint(.fixPoint, [end], .point(Point2(0, 8)))
        ])
        let rectangle = try sketch.rectangle(Point2(10, 0), Point2(0, 8), snapA: start, snapB: end)
        XCTAssertEqual(try SketchSolver().solve(sketch).degreesOfFreedom, 0)
        sketch.constraints[1].value = .point(Point2(-3, 12))
        let edited = try SketchSolver().solve(sketch)
        XCTAssertEqual(edited.status, .fullyConstrained)
        let opposite = try XCTUnwrap(edited.sketch.point(SketchRef(rectangle[3], .start)))
        assertXY(opposite, -3, 12, accuracy: 1e-5)
    }

    func testExtrudingAnalyticArcsPreservesShallowSweepsAndSeamCrossings() async throws {
        let frame = SketchFrame(.xy), radius = 2_000.0, sweep = 0.000002, folder = try temporaryFolder()
        let circularGeometry = try NSRegularExpression(
            pattern: #"\b(?:CIRCLE|CYLINDRICAL_SURFACE)\s*\(\s*'[^']*'\s*,\s*#\d+\s*,\s*([-+0-9.Ee]+)\s*\)"#
        )
        for sign in [1.0, -1.0] {
            let arc = Curve.arc(center: Point2(0, -radius), radius: radius, startAngle: .pi / 2 - sign * sweep / 2, sweep: sign * sweep)
            XCTAssertTrue(arc.isValid)
            let start = try XCTUnwrap(arc.point(.start)), end = try XCTUnwrap(arc.point(.end))
            let lowerStart = Point2(start.x, -1), lowerEnd = Point2(end.x, -1)
            let sketch = SketchDraft(entities: [SketchEntity(arc), SketchEntity(.line(end, lowerEnd)),
                                                SketchEntity(.line(lowerEnd, lowerStart)), SketchEntity(.line(lowerStart, start))])
            let solids = try await geometry.extrude(sketch, frame: frame, distance: 5)
            let body = try XCTUnwrap(solids.first?.solid)
            let properties = try await geometry.properties(of: body)
            XCTAssertEqual(solids.count, 1)
            XCTAssertEqual(properties.volume, 5 * abs(start.x - end.x), accuracy: 1e-8)
            XCTAssertEqual(properties.maximum.z, 5, accuracy: 1e-7)
            let url = folder.appendingPathComponent("Shallow \(sign).step")
            try await geometry.writeSTEP([.init(solid: body, name: "Shallow Arc")], to: url)
            let step = try String(contentsOf: url, encoding: .utf8)
            let radii = circularGeometry.matches(in: step, range: NSRange(step.startIndex..., in: step)).compactMap { match in
                Range(match.range(at: 1), in: step).flatMap { Double(step[$0]) }
            }
            XCTAssertGreaterThanOrEqual(radii.count, 3, "Expected the circular edges and cylindrical surface in STEP.")
            for exported in radii { XCTAssertEqual(exported, radius, accuracy: 1e-8) }
        }
        for sign in [1.0, -1.0] {
            let start = sign > 0 ? 2 * Double.pi - 0.3 : 0.3
            let arc = Curve.arc(center: .zero, radius: 12, startAngle: start, sweep: sign * 0.6)
            let a = try XCTUnwrap(arc.point(.start)), b = try XCTUnwrap(arc.point(.end))
            let sector = SketchDraft(entities: [SketchEntity(arc), SketchEntity(.line(b, .zero)), SketchEntity(.line(.zero, a))])
            let solids = try await geometry.extrude(sector, frame: frame, distance: 3)
            let body = try XCTUnwrap(solids.first?.solid)
            let properties = try await geometry.properties(of: body)
            XCTAssertEqual(properties.volume, 3 * 0.5 * 12 * 12 * 0.6, accuracy: 1e-7)
        }
    }

    @MainActor func testConnectedSplineToolKeepsCompletedSpansAndRebuildsTheExtrusion() async throws {
        let document = try makeDocument(), tools = document.sketchTools
        let start = Point2.zero, end = Point2(30, 0), joint = Point2(15, 15)
        let base = SketchEntity(.line(end, start))
        let baseStart = SketchRef(base.id, .start), baseEnd = SketchRef(base.id, .end)
        let session = document.showSketch(draft: .init(entities: [base], constraints: [
            .init(.fixPoint, [baseStart], .point(end)), .init(.fixPoint, [baseEnd], .point(start))
        ]))
        func place(_ point: Point2, snap: SketchSnap? = nil) { tools.placeSplinePoint(point, snap: snap, in: document) }
        tools.choose(.spline)
        place(start, snap: .point(baseEnd)); place(Point2(5, 12)); place(Point2(10, 15)); place(joint)
        try await waitUntil { !document.isSolvingSketchDraft }
        let firstDraft = try XCTUnwrap(document.sketch?.draft)
        tools.resolveCurveSpan(in: firstDraft)
        let first = try XCTUnwrap(firstDraft.entities.first(where: { $0.curve.kind == .spline }))
        let firstEnd = SketchRef(first.id, .end)
        XCTAssertEqual(tools.tool, .spline)
        XCTAssertEqual(tools.guides, [joint])
        XCTAssertEqual(tools.guideSnaps, [.point(firstEnd)])

        tools.usesTangentSplineJoin = true
        XCTAssertEqual(tools.constrainedSplineHandle(Point2(20, 19), in: firstDraft), Point2(20, 15))
        place(Point2(14, 15))
        XCTAssertEqual(tools.guides, [joint])
        XCTAssertTrue(document.error?.contains("along the tangent") == true)
        place(Point2(20, 19)); place(Point2(25, 12)); place(end, snap: .point(baseStart))
        try await waitUntil { !document.isSolvingSketchDraft }
        let closed = try XCTUnwrap(document.sketch?.draft)
        tools.resolveCurveSpan(in: closed)
        let second = try XCTUnwrap(closed.entities.last), secondStart = SketchRef(second.id, .start)
        let junction = closed.constraints.first { $0.kind == .tangentAtJoin }
        XCTAssertEqual(closed.entities.count, 3)
        XCTAssertEqual(second.curve.point(.control1), Point2(20, 15))
        XCTAssertEqual(junction?.refs, [firstEnd, secondStart])
        XCTAssertTrue(tools.guides.isEmpty, "The snap that closes the profile ends the chain.")

        place(Point2(38, 0)); place(Point2(40, 2))
        document.cancelCommand()
        XCTAssertEqual(tools.tool, .select)
        XCTAssertTrue(tools.guides.isEmpty)
        XCTAssertEqual(document.sketch?.draft, closed)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, firstDraft)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, closed)
        await document.finishSketchAndWait()
        document.selectFeature(session.id)
        document.beginCommand(.extrude)
        await document.previewAndAssert()
        document.applyPreview()
        await document.waitUntilIdle()
        let original = try document.firstBody()
        XCTAssertEqual(original.scene.properties.volume, 2_520, accuracy: 1e-6)

        document.editFeature(session.id)
        let handle = SketchRef(second.id, .control2)
        document.dragSketchPoint(handle, to: Point2(25, 8))
        try await waitUntil { !document.isSolvingSketchDraft }
        let edited = try XCTUnwrap(document.sketch?.draft)
        assertDistance(try XCTUnwrap(edited.point(handle)), Point2(25, 8))
        assertDistance(try XCTUnwrap(edited.point(firstEnd)), try XCTUnwrap(edited.point(secondStart)))
        XCTAssertEqual(edited.constraints.first { $0.kind == .tangentAtJoin }, junction)
        await document.finishSketchAndWait()
        let updated = try document.firstBody()
        XCTAssertEqual(updated.version, original.version)
        XCTAssertEqual(updated.scene.properties.volume, 2_400, accuracy: 1e-6)
        XCTAssertEqual(Set(updated.scene.mesh.faceReferences.values), Set(original.scene.mesh.faceReferences.values))
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 2_520, accuracy: 1e-6)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Connected Spline Profile.maccad").document
        XCTAssertEqual(try reopened.firstBody().version, original.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 2_400, accuracy: 1e-6)
        XCTAssertEqual(reopened.part.sketches[session.id]?.solution.sketch.constraints.first { $0.kind == .tangentAtJoin }, junction)
    }

    @MainActor func testTangentSplineContinuationUsesTheLiveEndpointDuringAnEdit() async throws {
        let document = try makeDocument(), tools = document.sketchTools
        defer { document.cancelOperations() }
        let oldEnd = Point2(30, 0), lastHandle = Point2(20, 0)
        let first = SketchEntity(.spline(start: .zero, control1: Point2(8, 3), control2: lastHandle, end: oldEnd))
        let firstEnd = SketchRef(first.id, .end)
        let endpoint = SketchConstraint(.fixPoint, [firstEnd], .point(oldEnd))
        let control = SketchConstraint(.fixPoint, [SketchRef(first.id, .control2)], .point(lastHandle))
        let draft = SketchDraft(entities: [first], constraints: [
            .init(.fixPoint, [SketchRef(first.id, .start)], .point(.zero)),
            .init(.fixPoint, [SketchRef(first.id, .control1)], .point(Point2(8, 3))),
            control, endpoint
        ])
        let session = document.showSketch(draft: draft)
        tools.choose(.spline)
        tools.placeSplinePoint(oldEnd, snap: .point(firstEnd), in: document)
        tools.usesTangentSplineJoin = true

        func moveSourceEnd(to point: Point2) async throws -> SketchDraft {
            document.replaceSketchConstraint(endpoint.id, with: .init(.fixPoint, [firstEnd], .point(point), id: endpoint.id), scrubbing: false)
            try await waitUntil { !document.isSolvingSketchDraft }
            let solved = try XCTUnwrap(document.sketch?.draft)
            assertDistance(try XCTUnwrap(solved.point(firstEnd)), point, accuracy: 1e-7)
            return solved
        }

        let movedEnd = Point2(32, 0)
        let moved = try await moveSourceEnd(to: movedEnd)
        assertDistance(try XCTUnwrap(tools.drawingPreviewGuides(in: moved).first), movedEnd, accuracy: 1e-7)
        tools.placeSplinePoint(movedEnd, snap: .point(firstEnd), in: document)
        XCTAssertEqual(tools.guides.count, 1)
        XCTAssertEqual(tools.guideSnaps, [.point(firstEnd)])
        XCTAssertTrue(document.error?.contains("first handle forward") == true)
        XCTAssertEqual(document.sketch?.draft, moved)

        func moveSourceHandle(to point: Point2) async throws {
            document.editSketch { draft in
                let index = try XCTUnwrap(draft.entities.firstIndex { $0.id == first.id })
                draft.entities[index].curve = .spline(start: .zero, control1: Point2(8, 3), control2: point, end: movedEnd)
                let anchor = try XCTUnwrap(draft.constraints.firstIndex { $0.id == control.id })
                draft.constraints[anchor].value = .point(point)
            }
            try await waitUntil { !document.isSolvingSketchDraft }
        }
        try await moveSourceHandle(to: movedEnd)
        let noTangent = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(noTangent.point(SketchRef(first.id, .control2)), noTangent.point(firstEnd))
        XCTAssertNil(tools.splineJoin(in: noTangent))
        tools.placeSplinePoint(Point2(40, 0), snap: nil, in: document)
        XCTAssertEqual(tools.guides.count, 1)
        XCTAssertTrue(document.error?.contains("no longer has a defined tangent") == true)
        XCTAssertEqual(document.sketch?.draft, noTangent)
        try await moveSourceHandle(to: lastHandle)

        let firstHandle = Point2(40, 0), secondHandle = Point2(44, 5)
        tools.placeSplinePoint(firstHandle, snap: nil, in: document)
        tools.placeSplinePoint(secondHandle, snap: nil, in: document)
        let tiltedEnd = Point2(32, 2)
        let tilted = try await moveSourceEnd(to: tiltedEnd)
        tools.refreshCurveStart(in: tilted)
        XCTAssertEqual(tools.guides.count, 3)
        assertDistance(try XCTUnwrap(tools.guides.first), tiltedEnd, accuracy: 1e-7)
        XCTAssertEqual(tools.guides.last, secondHandle)
        let outgoing = simd_normalize(tiltedEnd - lastHandle)
        let expectedHandle = tiltedEnd + simd_dot(firstHandle - tiltedEnd, outgoing) * outgoing
        let guides = tools.drawingPreviewGuides(in: tilted)
        XCTAssertEqual(guides.count, 3)
        assertDistance(guides[1], expectedHandle, accuracy: 1e-7)
        XCTAssertEqual(guides[2], secondHandle)

        let shiftedEnd = Point2(46, 2)
        let shifted = try await moveSourceEnd(to: shiftedEnd)
        let collapsed = tools.drawingPreviewGuides(in: shifted)
        assertDistance(try XCTUnwrap(collapsed.first), shiftedEnd, accuracy: 1e-7)
        assertDistance(try XCTUnwrap(collapsed.dropFirst().first), shiftedEnd, accuracy: 1e-7)
        tools.placeSplinePoint(Point2(50, 8), snap: nil, in: document)
        XCTAssertEqual(document.sketch?.draft, shifted)
        XCTAssertFalse(tools.placingCurveSpan)
        XCTAssertTrue(tools.usesTangentSplineJoin)
        XCTAssertEqual(tools.guideSnaps, [.point(firstEnd)])
        XCTAssertEqual(tools.guides.count, 1)
        assertDistance(try XCTUnwrap(tools.guides.first), shiftedEnd, accuracy: 1e-7)
        XCTAssertTrue(document.error?.contains("Place the first handle forward") == true)

        let replacementDirection = simd_normalize(shiftedEnd - lastHandle)
        let replacementHandle = shiftedEnd + 6 * replacementDirection
        tools.placeSplinePoint(replacementHandle, snap: nil, in: document)
        tools.placeSplinePoint(Point2(54, 8), snap: nil, in: document)
        tools.placeSplinePoint(Point2(59, 10), snap: nil, in: document)
        try await waitUntil { !document.isSolvingSketchDraft }
        let connected = try XCTUnwrap(document.sketch?.draft, document.error ?? "Expected the connected spline spans.")
        tools.resolveCurveSpan(in: connected)
        XCTAssertEqual(connected.entities.count, 2)
        let continuation = try XCTUnwrap(connected.entities.first { $0.id != first.id })
        assertDistance(try XCTUnwrap(continuation.curve.point(.start)), shiftedEnd, accuracy: 1e-7)
        assertDistance(try XCTUnwrap(continuation.curve.point(.control1)), replacementHandle, accuracy: 1e-7)
        let continuationStart = SketchRef(continuation.id, .start)
        let coincidence = try XCTUnwrap(connected.constraints.first { $0.kind == .coincident && $0.refs == [continuationStart, firstEnd] })
        let tangent = try XCTUnwrap(connected.constraints.first { $0.kind == .tangentAtJoin && $0.refs == [firstEnd, continuationStart] })
        document.undo()
        XCTAssertEqual(document.sketch?.draft, shifted)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, connected)
        await document.finishSketchAndWait()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Moved Spline Continuation.maccad")
        defer { reopened.cancelOperations() }
        let rebuilt = try XCTUnwrap(reopened.part.sketches[session.id]?.solution.sketch)
        XCTAssertEqual(rebuilt.entities.map(\.id), [first.id, continuation.id])
        XCTAssertTrue(rebuilt.constraints.contains(coincidence))
        XCTAssertTrue(rebuilt.constraints.contains(tangent))
    }

    @MainActor func testTangentJoinKeepsConnectedCubicSweepAfterHandleEdit() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let first = SketchEntity(.spline(start: .zero, control1: Point2(10, 0), control2: Point2(20, 3), end: Point2(30, 9)))
        let second = SketchEntity(.spline(start: Point2(30, 9), control1: Point2(40, 15), control2: Point2(50, 21), end: Point2(60, 21)))
        let refs = [SketchRef(first.id, .end), SketchRef(second.id, .start)]
        let fixed = [SketchRef(first.id, .start), SketchRef(first.id, .control1), refs[0],
                     SketchRef(second.id, .control2), SketchRef(second.id, .end)]
        var draft = SketchDraft(entities: [first, second], constraints: [.init(.coincident, refs)])
        for ref in fixed { draft.constraints.append(.init(.fixPoint, [ref], .point(try XCTUnwrap(draft.point(ref))))) }
        let curves = [SketchRef(first.id, .entity), SketchRef(second.id, .entity)]
        let choice = try XCTUnwrap(draft.constraintChoices(for: curves).first { $0.kind == .tangentAtJoin })
        XCTAssertEqual(choice.references, refs)
        let tangent = SketchConstraint(choice.kind, choice.references)
        draft.constraints.append(tangent)
        XCTAssertFalse(draft.constraintChoices(for: curves).contains { $0.kind == .tangentAtJoin })
        let path = Feature.sketch(draft)
        let sectionFrame = try SketchFrame.perpendicularToPath(first.curve, at: .start, in: frame)
        let section = Feature(.sketch(.init(frame: sectionFrame, draft: .circleDraft(.zero, radius: 1))),
                              inputs: [.pathNormal(path.id, first.id, .start)])
        let route = try SweepParameters.connectedPath(in: draft, startingAt: first.id, near: .zero)
        XCTAssertEqual(route, [first.id, second.id])
        let sweep = Feature(.sweep(try SweepParameters(pathEntityIds: route)), inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let original = try firstBody(in: history)
        let target = Point2(20, 5), control = SketchRef(first.id, .control2)
        let solution = try SketchSolver().solve(draft, drag: .init(control, to: target))
        XCTAssertTrue(solution.status.accepted)
        assertDistance(try XCTUnwrap(solution.sketch.point(control)), target)
        let tangents = try solution.sketch.entities.map { entity in
            try XCTUnwrap(entity.curve.tangentAwayFromEndpoint(entity.id == first.id ? .end : .start))
        }
        XCTAssertEqual(simd_dot(tangents[0], tangents[1]), -1, accuracy: 1e-10)
        try await edit(history, editing: path.id) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: solution.sketch)) }
        let updated = try firstBody(in: history)
        XCTAssertEqual(updated.version, original.version)
        XCTAssertGreaterThan(abs(updated.scene.properties.volume - original.scene.properties.volume), 0.01)
        let reopened = try await roundTrip(history, named: "Connected Spline Sweep.maccad")
        XCTAssertEqual(try firstBody(in: reopened).version, original.version)
        XCTAssertEqual(reopened.sketches[path.id]?.solution.sketch.constraints.last, tangent)
    }

    func testSplineTangentJoinSupportsReversedCurvesAndRejectsAnUndefinedHandle() throws {
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(4, 0), control2: Point2(7, 3), end: Point2(10, 3)))
        for curve in [Curve.line(.zero, Point2(-5, 0)), .arc(center: Point2(0, 5), radius: 5, startAngle: -.pi / 2, sweep: -.pi / 2)] {
            let predecessor = SketchEntity(curve), ends = [SketchRef(predecessor.id, .start), SketchRef(spline.id, .start)]
            var draft = SketchDraft(entities: [predecessor, spline], constraints: [.init(.coincident, ends)])
            let choice = try XCTUnwrap(draft.constraintChoices(for: ends).first { $0.kind == .tangentAtJoin })
            let join = SketchConstraint(choice.kind, choice.references)
            draft.constraints.append(try JSONDecoder().decode(SketchConstraint.self, from: JSONEncoder().encode(join)))
            let solution = try SketchSolver().solve(draft)
            XCTAssertTrue(solution.status.accepted)
            let tangents = try solution.sketch.entities.map { try XCTUnwrap($0.curve.tangentAwayFromEndpoint(.start)) }
            XCTAssertEqual(simd_dot(tangents[0], tangents[1]), -1, accuracy: 1e-10)

            draft.entities[1].curve = .spline(start: .zero, control1: .zero, control2: Point2(7, 3), end: Point2(10, 3))
            XCTAssertThrowsError(try SketchSolver().solve(draft)) {
                XCTAssertTrue($0.localizedDescription.contains("defined tangent"), $0.localizedDescription)
            }
        }
    }

    func testTangentArcConstructionPreservesDirectedMinorAndMajorSweeps() throws {
        let start = Point2(17, -23), direction = Point2(0.6, 0.8), left = Point2(-0.8, 0.6)
        for forward in [4.0, -4.0] {
            for side in [3.0, -3.0] {
                let end = start + forward * direction + side * left
                let curve = try Curve.tangentArc(from: start, toward: 5 * direction, to: end)
                guard case .arc(let center, let radius, _, let sweep) = curve else { return XCTFail("Expected a circular arc.") }
                XCTAssertTrue(curve.isValid)
                XCTAssertEqual(radius, 25.0 / 6, accuracy: 1e-12)
                XCTAssertEqual(sweep, 2 * atan2(side, forward), accuracy: 1e-12)
                assertDistance(center, start + (25 / (2 * side)) * left)
                assertDistance(try XCTUnwrap(curve.point(.start)), start)
                assertDistance(try XCTUnwrap(curve.point(.end)), end)
                assertDistance(try XCTUnwrap(curve.tangentAwayFromEndpoint(.start)), direction)
            }
        }
        XCTAssertThrowsError(try Curve.tangentArc(from: .zero, toward: Point2(1, 0), to: .zero))
        XCTAssertThrowsError(try Curve.tangentArc(from: .zero, toward: Point2(1, 0), to: Point2(-4, 0)))
        XCTAssertThrowsError(try Curve.tangentArc(from: .zero, toward: Point2(1, 0), to: Point2(10, 0.000001)))
    }

    func testTangentArcJoinChoiceAndRadiusReplayPreserveSignedBranch() throws {
        let first = SketchEntity(.arc(center: Point2(0, -6), radius: 10, startAngle: 3 * .pi / 2, sweep: .pi / 2))
        let second = SketchEntity(.arc(center: Point2(18, -6), radius: 8, startAngle: .pi, sweep: -asin(6.0 / 8)))
        let supports = [SketchRef(first.id, .entity), SketchRef(second.id, .entity)]
        let endpoints = [SketchRef(first.id, .end), SketchRef(second.id, .start)]
        let end = SketchRef(second.id, .end)
        let radius = SketchConstraint(.radius, [supports[1]], .scalar(8))
        var draft = SketchDraft(entities: [first, second], constraints: [
            .init(.lockCurve, [supports[0]]), radius, .init(.horizontalAlignment, [end, .origin])
        ])
        XCTAssertFalse(draft.constraintChoices(for: endpoints).contains { $0.kind == .tangentAtJoin })
        draft.constraints.append(.init(.coincident, endpoints))
        let choice = try XCTUnwrap(draft.constraintChoices(for: supports).first { $0.kind == .tangentAtJoin })
        XCTAssertEqual(choice.references, endpoints)
        let reversed = try XCTUnwrap(draft.constraintChoices(for: Array(endpoints.reversed())).first { $0.kind == .tangentAtJoin })
        XCTAssertEqual(reversed.references, Array(endpoints.reversed()))
        let join = SketchConstraint(choice.kind, choice.references)
        draft.constraints.append(join)
        XCTAssertFalse(draft.constraintChoices(for: supports).contains { $0.kind == .tangentAtJoin })
        let solver = SketchSolver(), solved = try solver.solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)

        var radiusEdit = radius
        radiusEdit.value = .scalar(10)
        var edited = solved.sketch
        edited.constraints[1] = radiusEdit
        let replayed = try solver.solve(edited)
        XCTAssertEqual(replayed.status, .fullyConstrained)
        XCTAssertEqual(replayed.sketch.constraints.last, join)
        let curves = replayed.sketch.entities.map(\.curve)
        guard case .arc(let center, let changedRadius, _, let sweep) = curves[1] else { return XCTFail("Expected an editable circular arc.") }
        XCTAssertEqual(changedRadius, 10, accuracy: SketchSolver.linearTolerance)
        XCTAssertEqual(sweep, -asin(0.6), accuracy: SketchSolver.angularTolerance)
        assertDistance(center, Point2(20, -6), accuracy: SketchSolver.linearTolerance)
        assertDistance(try XCTUnwrap(curves[1].point(.end)), Point2(12, 0), accuracy: SketchSolver.linearTolerance)
        assertDistance(try XCTUnwrap(curves[0].point(.end)), try XCTUnwrap(curves[1].point(.start)), accuracy: SketchSolver.linearTolerance)
        let outOfFirst = try XCTUnwrap(curves[0].tangentAwayFromEndpoint(.end))
        let intoSecond = try XCTUnwrap(curves[1].tangentAwayFromEndpoint(.start))
        XCTAssertEqual(simd_dot(outOfFirst, intoSecond), -1, accuracy: 1e-10)
    }

    @MainActor func testTangentArcToolRetriesAnInvalidEndAndClosesAnExtrudableChain() async throws {
        let document = try makeDocument(), tools = document.sketchTools
        let first = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi))
        let firstStart = SketchRef(first.id, .start), firstEnd = SketchRef(first.id, .end)
        let start = try XCTUnwrap(first.curve.point(.end)), close = try XCTUnwrap(first.curve.point(.start))
        let draft = SketchDraft(entities: [first]), session = document.showSketch(draft: draft)
        tools.choose(.arc)
        XCTAssertFalse(tools.usesTangentArcJoin)
        tools.placeArcPoint(start, snap: .point(firstEnd), in: document)
        tools.usesTangentArcJoin = true
        let continuation = -(try XCTUnwrap(first.curve.tangentAwayFromEndpoint(.end)))
        tools.placeArcPoint(start + 5 * continuation, snap: nil, in: document)
        try await waitUntil { !document.isSolvingSketchDraft }
        tools.resolveCurveSpan(in: draft)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(tools.guides, [start])
        XCTAssertTrue(tools.usesTangentArcJoin)

        let freeEnd = Point2(0, -10)
        let preview = try XCTUnwrap(tools.tangentArcPreview(to: freeEnd, in: draft))
        assertDistance(try XCTUnwrap(preview.point(.end)), freeEnd)
        tools.placeArcPoint(freeEnd, snap: nil, in: document)
        try await waitUntil { !document.isSolvingSketchDraft }
        let open = try XCTUnwrap(document.sketch?.draft)
        tools.resolveCurveSpan(in: open)
        XCTAssertEqual(open.entities.count, 2)
        let second = try XCTUnwrap(open.entities.last)
        let secondStart = SketchRef(second.id, .start), secondEnd = SketchRef(second.id, .end)
        let firstJoin = try XCTUnwrap(open.constraints.first { $0.kind == .tangentAtJoin })
        XCTAssertEqual(firstJoin.refs, [firstEnd, secondStart])
        XCTAssertEqual(tools.guideSnaps, [.point(secondEnd)])
        assertDistance(try XCTUnwrap(open.point(secondEnd)), freeEnd)
        XCTAssertEqual(try XCTUnwrap(second.curve.radius), try XCTUnwrap(preview.radius), accuracy: 1e-10)

        tools.placeArcPoint(close, snap: .point(firstStart), in: document)
        try await waitUntil { !document.isSolvingSketchDraft }
        let closed = try XCTUnwrap(document.sketch?.draft)
        tools.resolveCurveSpan(in: closed)
        XCTAssertEqual(closed.entities.count, 3)
        XCTAssertEqual(closed.constraints.filter { $0.kind == .coincident }.count, 3)
        XCTAssertEqual(closed.constraints.filter { $0.kind == .tangentAtJoin }.count, 2)
        XCTAssertTrue(tools.guides.isEmpty)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, open)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, closed)
        await document.finishSketchAndWait()
        document.selectFeature(session.id)
        document.beginCommand(.extrude) { $0.amount = "8 mm" }
        await document.applyAndWait()
        let solid = try document.firstBody()
        XCTAssertEqual(solid.scene.properties.volume, 800 * .pi, accuracy: 1e-6)
        let reopened = try await saveAndReopenDocument(document, named: "Tangent Arc Profile.maccad").document
        XCTAssertEqual(try reopened.firstBody().version, solid.version)
        let restored = try XCTUnwrap(reopened.part.sketches[session.id]?.solution.sketch)
        XCTAssertEqual(restored.entities.map(\.id), closed.entities.map(\.id))
        XCTAssertEqual(restored.constraints, closed.constraints)
    }

    @MainActor func testArcToolKeepsThreePointPlacementWithoutTangentMode() async throws {
        let document = try makeDocument(), tools = document.sketchTools
        let start = Point2(0, 0), through = Point2(5, 5), end = Point2(10, 0)
        document.showSketch()
        tools.choose(.arc)
        tools.placeArcPoint(start, snap: nil, in: document)
        tools.placeArcPoint(through, snap: nil, in: document)
        XCTAssertEqual(document.sketch?.draft.entities.count, 0)
        XCTAssertEqual(tools.guides, [start, through])
        tools.placeArcPoint(end, snap: nil, in: document)
        try await waitUntil { !document.isSolvingSketchDraft }
        let result = try XCTUnwrap(document.sketch?.draft)
        tools.resolveCurveSpan(in: result)
        XCTAssertEqual(result.entities.count, 1)
        XCTAssertTrue(result.constraints.isEmpty)
        XCTAssertTrue(tools.guides.isEmpty)
        let arc = try XCTUnwrap(result.entities.first?.curve)
        guard case .arc(let center, let radius, _, let sweep) = arc else { return XCTFail("Expected a three-point arc.") }
        assertDistance(center, Point2(5, 0))
        XCTAssertEqual(radius, 5, accuracy: 1e-10)
        XCTAssertEqual(sweep, -.pi, accuracy: 1e-10)
    }

    @MainActor func testSplineHandleEditPreservesTheClosedProfileThroughUndoAndReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy), start = Point2.zero, end = Point2(30, 0)
        let firstControl = Point2(10, 20), secondControl = Point2(20, 20)
        let spline = SketchEntity(.spline(start: start, control1: firstControl, control2: secondControl, end: end))
        let chord = SketchEntity(.line(end, start))
        let splineStart = SketchRef(spline.id, .start), splineEnd = SketchRef(spline.id, .end)
        let handle = SketchRef(spline.id, .control2)
        let chordStart = SketchRef(chord.id, .start), chordEnd = SketchRef(chord.id, .end)
        let constraints: [SketchConstraint] = [.init(.coincident, [splineStart, chordEnd]),.init(.coincident, [splineEnd, chordStart]),
            .init(.fixPoint, [chordStart], .point(end)),
            .init(.fixPoint, [chordEnd], .point(start)),
            .init(.fixPoint, [.init(spline.id, .control1)], .point(firstControl))
        ]
        let draft = SketchDraft(entities: [spline, chord], constraints: constraints), sketch = Feature.sketch(draft)
        let depth = 8.0, extrusion = Feature.extrude(sketch.id, distance: depth)
        try await append([sketch, extrusion], to: history)
        // The four X coordinates are equally spaced, so x(t) = 30t.
        // The integral of each interior cubic Bernstein basis function is 1/4.
        func volume(secondHeight: Double) -> Double { 30 * (firstControl.y + secondHeight) * depth / 4 }
        let before = try firstBody(in: history)
        XCTAssertEqual(before.scene.properties.volume, volume(secondHeight: secondControl.y), accuracy: 1e-7)
        let destination = Point2(secondControl.x, 12)
        let changed = try SketchSolver().solve(draft, drag: .init(handle, to: destination))
        XCTAssertEqual(changed.status, .underconstrained)
        XCTAssertEqual(changed.degreesOfFreedom, 2)
        XCTAssertEqual(try XCTUnwrap(changed.sketch.point(handle)).y, destination.y, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(changed.sketch.point(handle)).x, destination.x, accuracy: 1e-8)
        XCTAssertEqual(changed.sketch.point(splineStart), start)
        XCTAssertEqual(changed.sketch.point(splineEnd), end)
        XCTAssertEqual(changed.sketch.entities.last, chord)
        XCTAssertEqual(changed.sketch.constraints, constraints)
        try await edit(history, editing: sketch.id) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: changed.sketch)) }
        let edited = try firstBody(in: history), editedVolume = volume(secondHeight: destination.y)
        XCTAssertEqual(edited.version, before.version)
        assertSolid(edited.scene.properties, volume: editedVolume, volumeAccuracy: 1e-7)
        XCTAssertEqual(Set(edited.scene.mesh.faceReferences.values), Set(before.scene.mesh.faceReferences.values))
        history.undo()
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, volume(secondHeight: secondControl.y), accuracy: 1e-7)
        history.redo()
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, editedVolume, accuracy: 1e-7)
        let file = try temporaryFolder().appendingPathComponent("Editable Spline.maccad")
        let reopened = try await roundTrip(history, to: file)
        let restored = try firstBody(in: reopened)
        XCTAssertEqual(restored.version, edited.version)
        XCTAssertEqual(restored.scene.properties.volume, editedVolume, accuracy: 1e-7)
        XCTAssertEqual(restored.scene.mesh.faceReferences, edited.scene.mesh.faceReferences)
        guard case .sketch(let saved)? = reopened.package.manifest.features.first?.parameters else {
            return XCTFail("Expected the editable sketch to reopen.")
        }
        XCTAssertEqual(saved.entities, changed.sketch.entities)
        XCTAssertEqual(saved.constraints, changed.sketch.constraints)
        let step = file.deletingLastPathComponent().appendingPathComponent("Editable Spline.step")
        try await geometry.writeSTEP([.init(solid: restored.scene.solid, name: "Spline Profile")], to: step)
        XCTAssertTrue(try String(contentsOf: step, encoding: .utf8).contains("B_SPLINE_CURVE"))
        let imported = try await geometry.readSTEP(step)
        let stepProperties = try await geometry.properties(of: imported)
        XCTAssertEqual(stepProperties.volume, editedVolume, accuracy: 1e-6)
    }

    func testSplineExtremaDriveRevolutionAndObliqueExtrusion() async throws {
        let profile = [SketchEntity(.spline(start: .zero, control1: Point2(10, 20), control2: Point2(20, 20), end: Point2(30, 0))),
            SketchEntity(.line(Point2(30, 0), .zero))
        ]
        let axis = SketchEntity(.line(.zero, Point2(30, 0)), construction: true), frame = SketchFrame(.xy)
        let turned = try await geometry.revolve(SketchDraft(entities: profile + [axis]), frame: frame, axis: axis.id, angle: 2 * .pi)
        let turnedVolume = try await geometry.properties(of: XCTUnwrap(turned.first).solid).volume
        XCTAssertEqual(turnedVolume, 3600 * .pi, accuracy: 1e-6)
        let draft = SketchDraft(entities: profile)
        let endPlane = (origin: SIMD3<Double>(0, 0, 5), normal: simd_normalize(SIMD3<Double>(0, -0.25, 1)))
        let wedge = try await geometry.extrude(draft, frame: frame, to: endPlane, direction: 1, mode: .newBody, outputs: [])
        let wedgeVolume = try await geometry.properties(of: XCTUnwrap(wedge.first).solid).volume
        XCTAssertEqual(wedgeVolume, 1_950, accuracy: 1e-6)
        let crossing = (origin: SIMD3<Double>(0, 0, 2), normal: simd_normalize(SIMD3<Double>(0, 0.25, 1)))
        try await expectGeometryFailure("Expected rejection when the plane cuts through the interior of the profile.") { _ = try await geometry.extrude(draft, frame: frame, to: crossing, direction: 1, mode: .newBody, outputs: []) } verify: { XCTAssertTrue($0.fields.contains(.support)) }
    }

    func testExtrudeRejectsSplineProfilesThatCrossTheChordOrThemselves() async throws {
        let crossingChord = Curve.spline(start: .zero, control1: Point2(10, 12), control2: Point2(20, -12), end: Point2(30, 0))
        let crossingItself = Curve.spline(start: .zero, control1: Point2(18, 24), control2: Point2(-18, 24), end: Point2(6, 0))
        for curve in [crossingChord, crossingItself] {
            let spline = SketchEntity(curve), chord = SketchEntity(.line(try XCTUnwrap(curve.point(.end)), .zero))
            try await expectGeometryFailure("A closed profile with an interior spline crossing must not extrude.") {
                _ = try await geometry.extrude(SketchDraft(entities: [spline, chord]), frame: SketchFrame(.xy), distance: 8)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertTrue(failure.affectedSketchEntities.contains(spline.id.description), failure.message)
            }
        }
    }

    @MainActor func testThreePointArcBelowAngularToleranceExtrudesAndReopens() async throws {
        let directory = try temporaryFolder()
        let shorter = try Curve.through(Point2(-0.002, 0), Point2(0, 5e-11), Point2(0.002, 0))
        XCTAssertTrue(shorter.isValid)
        XCTAssertThrowsError(try Curve.through(Point2(-0.002, 0), .zero, Point2(0.002, 0)))
        for sign in [-1.0, 1.0] {
            let start = Point2(sign * 0.01, 0), end = Point2(-sign * 0.01, 0)
            let arc = try Curve.through(start, Point2(0, 1.25e-9), end)
            guard case .arc(_, let radius, _, let sweep) = arc else { return XCTFail("Expected a circular arc.") }
            XCTAssertTrue(arc.isValid)
            XCTAssertEqual(radius, 40_000, accuracy: 1e-7)
            XCTAssertEqual(sweep, sign * 5e-7, accuracy: 1e-14)
            let lowerStart = Point2(start.x, -1), lowerEnd = Point2(end.x, -1)
            let entities = [SketchEntity(arc), SketchEntity(.line(end, lowerEnd)),
                            SketchEntity(.line(lowerEnd, lowerStart)), SketchEntity(.line(lowerStart, start))]
            let joints = entities.indices.map { index in
                SketchConstraint(.coincident, [SketchRef(entities[index].id, .end),
                                               SketchRef(entities[(index + 1) % entities.count].id, .start)])
            }
            let draft = SketchDraft(entities: entities, constraints: joints), history = makeHistory()
            let sketch = Feature.sketch(draft), extrusion = Feature.extrude(sketch.id, distance: 3)
            try await append([sketch, extrusion], to: history)
            let body = try firstBody(in: history)
            XCTAssertEqual(body.scene.properties.volume, 0.06, accuracy: 1e-7)
            let reopened = try await roundTrip(history, in: directory, named: "Shallow Arc \(sign).maccad")
            let replayed = try firstBody(in: reopened)
            XCTAssertEqual(replayed.version, body.version)
            XCTAssertEqual(replayed.scene.properties.volume, 0.06, accuracy: 1e-7)
            let solvedArc = reopened.sketches[sketch.id]?.solution.sketch.entities.first?.curve
            guard case .arc(_, _, _, let replayedSweep)? = solvedArc else { return XCTFail("The sketch lost its analytic arc.") }
            XCTAssertEqual(replayedSweep.bitPattern, sweep.bitPattern)
            let step = directory.appendingPathComponent("Shallow Arc \(sign).step")
            try await geometry.writeSTEP([.init(solid: replayed.scene.solid, name: "Shallow Arc")], to: step)
            XCTAssertTrue(try String(contentsOf: step, encoding: .utf8).contains("CYLINDRICAL_SURFACE"))
        }
    }

    @MainActor func testCoCircularArcsWithSharedEndpointsSweepAndReplaySeparateFaces() async throws {
        let history = makeHistory()
        // One directed arc crosses the angle seam. Both are needed to close the disk.
        let arcs = [SketchEntity(.arc(center: .zero, radius: 2, startAngle: 0.3, sweep: .pi)),
                    SketchEntity(.arc(center: .zero, radius: 2, startAngle: 0.3, sweep: -.pi))]
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: arcs))), inputs: [.datum(.xy)])
        let extrusion = Feature.extrude(sketch.id, distance: 3)
        try await append([sketch, extrusion], to: history)
        XCTAssertEqual(history.current.bodies.count, 1)
        let body = try firstBody(in: history)
        XCTAssertEqual(body.scene.properties.volume, 12 * .pi, accuracy: 1e-7)
        let mesh = body.scene.mesh
        XCTAssertEqual(mesh.planarFaceKeys.count, 2)
        let sides = mesh.faceReferences.filter { !mesh.planarFaceKeys.contains($0.key) }
        XCTAssertEqual(sides.count, 2)
        XCTAssertEqual(Set(sides.values).count, 2)
        let reopened = try await roundTrip(history, named: "Co-circular sketch.maccad")
        let restored = try firstBody(in: reopened)
        XCTAssertEqual(restored.version, body.version)
        XCTAssertEqual(restored.scene.properties.volume, 12 * .pi, accuracy: 1e-7)
        XCTAssertEqual(Set(restored.scene.mesh.faceReferences.values), Set(mesh.faceReferences.values))
        guard case .sketch(let stored)? = reopened.package.manifest.features.first?.parameters else {
            return XCTFail("Expected the original sketch in the reopened part.")
        }
        XCTAssertEqual(stored.entities, arcs)
    }

    func testCoCircularProfileRejectsOverlapAndTouchingSeparateLoops() async throws {
        let frame = SketchFrame(.xy)
        let cases: [(Curve, Curve, String)] = [(.arc(center: .zero, radius: 2, startAngle: 0, sweep: .pi),
             .arc(center: .zero, radius: 2, startAngle: .pi / 2, sweep: .pi), "overlap"),
            (.arc(center: .zero, radius: 2, startAngle: .pi / 2, sweep: .pi / 2),
             .arc(center: .zero, radius: 2, startAngle: .pi / 2, sweep: -.pi / 2), "touch")
        ]
        for (first, second, problem) in cases {
            let arcs = [SketchEntity(first), SketchEntity(second)]
            let chords = try [first, second].map { curve in
                SketchEntity(.line(try XCTUnwrap(curve.point(.end)), try XCTUnwrap(curve.point(.start))))
            }
            try await expectGeometryFailure("Edges in separate loops cannot \(problem).") {
                _ = try await geometry.extrude(SketchDraft(entities: arcs + chords), frame: frame, distance: 3)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.affectedSketchEntities, Set(arcs.map { $0.id.description }))
                XCTAssertTrue(failure.message.contains(problem), failure.message)
            }
        }
    }

    func testAdjacentTangentArcsAllowACuspButRejectASecondIntersection() async throws {
        let frame = SketchFrame(.xy), first = SketchEntity(.arc(center: .zero, radius: 2, startAngle: 0, sweep: .pi / 2))
        func profile(with second: SketchEntity) throws -> SketchDraft {
            let end = try XCTUnwrap(second.curve.point(.end))
            return SketchDraft(entities: [first, second, SketchEntity(.line(end, Point2(3, 3))),
                                          SketchEntity(.line(Point2(3, 3), Point2(3, 0))),
                                          SketchEntity(.line(Point2(3, 0), Point2(2, 0)))])
        }
        let tangent = SketchEntity(.arc(center: Point2(0, 3), radius: 1, startAngle: -.pi / 2, sweep: .pi / 2))
        let solids = try await geometry.extrude(profile(with: tangent), frame: frame, distance: 3)
        XCTAssertEqual(solids.count, 1)
        let scene = try await geometry.scene(for: XCTUnwrap(solids.first?.solid))
        XCTAssertEqual(scene.properties.volume, 3 * (9 - 5 * .pi / 4), accuracy: 1e-7)
        XCTAssertEqual(Set(scene.mesh.faceReferences.values).count, 7)
        // The arcs still meet at (0, 2), but the displaced support also crosses
        // the first arc about 0.0013 mm away from that shared endpoint.
        let shift = 0.001, start = atan2(-1, -shift)
        let crossing = SketchEntity(.arc(center: Point2(shift, 3), radius: hypot(shift, 1), startAngle: start, sweep: -start))
        try await expectGeometryFailure("A second intersection away from the common endpoint must reject the profile.") {
            _ = try await geometry.extrude(profile(with: crossing), frame: frame, distance: 3)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .unsupportedTopology)
            XCTAssertEqual(failure.affectedSketchEntities, Set([first.id.description, crossing.id.description]))
        }
        let circles = [SketchEntity(.circle(center: .zero, radius: 2)), SketchEntity(.circle(center: Point2(0, 3), radius: 1))]
        try await expectGeometryFailure("Tangent contact between separate loops must reject the profile.") {
            _ = try await geometry.extrude(SketchDraft(entities: circles), frame: frame, distance: 3)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .unsupportedTopology)
            XCTAssertEqual(failure.affectedSketchEntities, Set(circles.map { $0.id.description }))
        }
    }

    func testAdjacentLineAndArcRejectASecondCrossingNearTheirJoint() async throws {
        let frame = SketchFrame(.xy)
        for (center, sign) in [(Point2.zero, 1.0), (Point2(18_000, -12_000), -1.0)] {
            let arc = SketchEntity(.arc(center: center, radius: 2, startAngle: sign > 0 ? 0 : .pi / 2, sweep: sign * .pi / 2))
            let joint = center + Point2(0, 2), corner = center + Point2(3, 0)
            for rise in [0.0, 8e-6, -8e-6] {
                let lineEnd = center + Point2(3, 2 + rise), line = SketchEntity(.line(joint, lineEnd))
                let sketch = SketchDraft(entities: [arc, line, SketchEntity(.line(lineEnd, corner)),
                                                    SketchEntity(.line(corner, center + Point2(2, 0)))])
                if rise >= 0 {
                    let solids = try await geometry.extrude(sketch, frame: frame, distance: 3)
                    XCTAssertEqual(solids.count, 1)
                    let properties = try await geometry.properties(of: XCTUnwrap(solids.first?.solid))
                    let expected = 3 * (6 - Double.pi + 1.5 * rise)
                    XCTAssertEqual(properties.volume, expected, accuracy: 1e-8)
                    continue
                }
                // The second intersection is 0.00001067 mm beyond the joint.
                try await expectGeometryFailure("An adjacent arc and line cannot cross again after their shared endpoint.") {
                    _ = try await geometry.extrude(sketch, frame: frame, distance: 3)
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .unsupportedTopology)
                    XCTAssertEqual(failure.affectedSketchEntities, Set([arc.id.description, line.id.description]))
                    XCTAssertTrue(failure.message.contains("cross"), failure.message)
                }
            }
        }
    }

    func testCurveHitDistanceUsesSignedArcSweepAndEndpoints() {
        let circle = Curve.circle(center: .zero, radius: 10)
        XCTAssertEqual(circle.distance(to: Point2(0, 12)), 2, accuracy: 1e-10)
        let clockwise = Curve.arc(center: .zero, radius: 10, startAngle: 0, sweep: -.pi / 2)
        XCTAssertEqual(clockwise.distance(to: Point2(0, -12)), 2, accuracy: 1e-10)
        XCTAssertEqual(clockwise.distance(to: Point2(-10, 0)), 10 * sqrt(2), accuracy: 1e-10)
        let throughZero = Curve.arc(center: .zero, radius: 10, startAngle: 7 * .pi / 4, sweep: .pi / 2)
        XCTAssertEqual(throughZero.distance(to: Point2(9, 0)), 1, accuracy: 1e-10)
        let segment = Curve.line(.zero, Point2(10, 0))
        XCTAssertEqual(segment.distance(to: Point2(12, 3)), sqrt(13), accuracy: 1e-10)
    }

    func testTrimmingTheMiddleOfALinePreservesTheOutsideEndpointsAndReferences() throws {
        let line = SketchEntity(.line(Point2(-10, 0), Point2(10, 0)), construction: true)
        let limits = [SketchEntity(.line(Point2(-3, -4), Point2(-3, 4))), SketchEntity(.line(Point2(4, -4), Point2(4, 4))),
                      SketchEntity(.line(Point2(0, 4), Point2(0, 7)))]
        let start = SketchConstraint(.fixPoint, [.init(line.id, .start)], .point(Point2(-10, 0)))
        let end = SketchConstraint(.fixPoint, [.init(line.id, .end)], .point(Point2(10, 0)))
        let length = SketchConstraint(.length, [.init(line.id, .entity)], .scalar(20))
        var draft = SketchDraft(entities: [line] + limits, constraints: [start, end, length])
        let trim = try draft.previewTrim(line.id, near: Point2(0, 0.05))
        XCTAssertEqual(trim.removed, .line(Point2(-3, 0), Point2(4, 0)))
        XCTAssertEqual(trim.releasedConstraints, [length])
        let original = draft
        XCTAssertThrowsError(try draft.applyTrim(trim))
        XCTAssertEqual(draft, original)
        let joints = try draft.applyTrim(trim, releasingConstraints: true)
        XCTAssertEqual(draft.entities[0].id, line.id)
        XCTAssertEqual(draft.entities[0].curve, .line(Point2(-10, 0), Point2(-3, 0)))
        XCTAssertEqual(draft.entities[1].curve, .line(Point2(4, 0), Point2(10, 0)))
        XCTAssertTrue(draft.entities.prefix(2).allSatisfy(\.construction))
        XCTAssertEqual(joints.map(\.kind), [.pointOnCurve, .pointOnCurve])
        XCTAssertEqual(joints.map(\.refs), [
            [.init(line.id, .end), .init(limits[0].id, .entity)],
            [.init(draft.entities[1].id, .start), .init(limits[1].id, .entity)]
        ])
        XCTAssertEqual(draft.constraints, [start, .init(.fixPoint, [.init(draft.entities[1].id, .end)], .point(Point2(10, 0)), id: end.id)])
        XCTAssertThrowsError(try draft.applyTrim(trim, releasingConstraints: true))
    }

    func testTrimPreservesPointOnCurveOnBothRetainedLineFragments() throws {
        let guide = SketchEntity(.line(Point2(-10, 0), Point2(10, 0)), construction: true)
        let cutters = [-4.0, 4.0].map { x in SketchEntity(.line(Point2(x, -5), Point2(x, 5)), construction: true) }
        let centers = [Point2(-7, 0), .zero, Point2(7, 0)]
        // The probe centers are on the guide but their circles do not intersect it.
        let probes = centers.map { SketchEntity(.circle(center: $0, radius: 30), construction: true) }
        let attachments = probes.map {
            SketchConstraint(.pointOnCurve, [.init($0.id, .center), .init(guide.id, .entity)])
        }
        let original = SketchDraft(entities: [guide] + cutters + probes, constraints: attachments)
        var draft = original
        let trim = try draft.previewTrim(guide.id, near: .zero)
        XCTAssertEqual(trim.retainedPointOnCurveCount, 2)
        XCTAssertEqual(trim.releasedConstraints, [attachments[1]])
        XCTAssertThrowsError(try draft.applyTrim(trim))
        XCTAssertEqual(draft, original)

        var changed = original
        changed.entities[5].curve = .circle(center: Point2(-8, 0), radius: 30)
        let beforeRejection = changed
        XCTAssertThrowsError(try changed.applyTrim(trim, releasingConstraints: true))
        XCTAssertEqual(changed, beforeRejection)

        let joints = try draft.applyTrim(trim, releasingConstraints: true)
        let right = draft.entities[1]
        XCTAssertEqual(draft.entities[0].id, guide.id)
        XCTAssertNotEqual(right.id, guide.id)
        XCTAssertEqual(draft.constraints, [attachments[0],
            .init(.pointOnCurve, [attachments[2].refs[0], .init(right.id, .entity)], id: attachments[2].id)])
        XCTAssertEqual(draft.point(attachments[0].refs[0]), centers[0])
        XCTAssertEqual(draft.point(attachments[2].refs[0]), centers[2])
        draft.constraints += joints
        XCTAssertTrue(try SketchSolver().solve(draft).status.accepted)
    }

    func testTrimPreservesPointOnCurveOnlyOnTheRetainedRoundSpan() throws {
        let circle = Curve.circle(center: .zero, radius: 10)
        let arc = Curve.arc(center: .zero, radius: 10, startAngle: .pi / 2, sweep: -.pi)
        let circleCutter = Curve.line(Point2(5, -12), Point2(5, 12))
        let arcCutter = Curve.circle(center: Point2(8, 0), radius: 6)
        for (guideCurve, cutterCurve, retainedPoint) in [(circle, circleCutter, Point2(-10, 0)), (arc, arcCutter, Point2(0, -10))] {
            let removedPoint = Point2(10, 0)
            let guide = SketchEntity(guideCurve, construction: true), cutter = SketchEntity(cutterCurve, construction: true)
            let kept = SketchEntity(.circle(center: retainedPoint, radius: 30), construction: true)
            let removed = SketchEntity(.circle(center: removedPoint, radius: 30), construction: true)
            let onKept = SketchConstraint(.pointOnCurve, [.init(kept.id, .center), .init(guide.id, .entity)])
            let onRemoved = SketchConstraint(.pointOnCurve, [.init(removed.id, .center), .init(guide.id, .entity)])
            var draft = SketchDraft(entities: [guide, cutter, kept, removed], constraints: [onKept, onRemoved])
            let trim = try draft.previewTrim(guide.id, near: removedPoint)
            XCTAssertEqual(trim.retainedPointOnCurveCount, 1)
            XCTAssertEqual(trim.releasedConstraints, [onRemoved])
            let joints = try draft.applyTrim(trim, releasingConstraints: true)
            let keptFragment = draft.entities[guideCurve.kind == .circle ? 0 : 1]
            XCTAssertEqual(keptFragment.curve.kind, .arc)
            XCTAssertEqual(draft.constraints, [
                .init(.pointOnCurve, [onKept.refs[0], .init(keptFragment.id, .entity)], id: onKept.id)
            ])
            XCTAssertEqual(draft.point(onKept.refs[0]), retainedPoint)
            draft.constraints += joints
            XCTAssertTrue(try SketchSolver().solve(draft).status.accepted)
        }
    }

    func testTrimHandlesCircleWrapAndSignedArcIntersections() throws {
        let circle = SketchEntity(.circle(center: .zero, radius: 10))
        let secant = SketchEntity(.line(Point2(0, -12), Point2(0, 12)))
        let radius = SketchConstraint(.radius, [.init(circle.id, .entity)], .scalar(10))
        let center = SketchConstraint(.fixPoint, [.init(circle.id, .center)], .point(.zero))
        var draft = SketchDraft(entities: [circle, secant], constraints: [radius, center])
        let trim = try draft.previewTrim(circle.id, near: Point2(10, 0))
        XCTAssertTrue(trim.releasedConstraints.isEmpty)
        try draft.applyTrim(trim)
        XCTAssertEqual(draft.entities[0].id, circle.id)
        XCTAssertEqual(draft.entities[0].curve, .arc(center: .zero, radius: 10, startAngle: .pi / 2, sweep: .pi))
        XCTAssertEqual(draft.constraints, [radius, center])
        let clockwise = SketchEntity(.arc(center: .zero, radius: 10, startAngle: .pi / 2, sweep: -.pi))
        let cutter = SketchEntity(.circle(center: Point2(8, 0), radius: 6))
        var arcs = SketchDraft(entities: [clockwise, cutter])
        XCTAssertThrowsError(try arcs.previewTrim(clockwise.id, near: Point2(8, 6)))
        let middle = try arcs.previewTrim(clockwise.id, near: Point2(10, 0))
        try arcs.applyTrim(middle)
        let firstEnd = try XCTUnwrap(arcs.entities[0].curve.point(.end))
        let secondStart = try XCTUnwrap(arcs.entities[1].curve.point(.start))
        XCTAssertLessThan(simd_distance(firstEnd, Point2(8, 6)), 1e-10)
        XCTAssertLessThan(simd_distance(secondStart, Point2(8, -6)), 1e-10)
        for entity in arcs.entities.prefix(2) {
            guard case .arc(_, _, _, let sweep) = entity.curve else { return XCTFail("Expected an arc.") }
            XCTAssertLessThan(sweep, 0)
        }
        let tangent = SketchEntity(.line(Point2(10, -12), Point2(10, 12)))
        XCTAssertThrowsError(try SketchDraft(entities: [circle, tangent]).previewTrim(circle.id, near: Point2(-10, 0)))
    }

    func testExtendLineUsesFiniteBoundariesAndKeepsItsIdentityAndCompatibleConstraints() throws {
        let source = SketchEntity(.line(Point2(-1, 0), Point2(4, 0)), construction: true)
        let misses = SketchEntity(.line(Point2(5, 1), Point2(5, 4)))
        let tangent = SketchEntity(.circle(center: Point2(6, 1), radius: 1))
        let right = SketchEntity(.line(Point2(8, 0), Point2(8, 4)), construction: true)
        let distant = SketchEntity(.line(Point2(12, -2), Point2(12, 2)))
        let spline = SketchEntity(.spline(start: Point2(-4, -6), control1: Point2(-4, -2), control2: Point2(-4, 2), end: Point2(-4, 6)))
        let start = SketchConstraint(.fixPoint, [.init(source.id, .start)], .point(Point2(-1, 0)))
        let length = SketchConstraint(.length, [.init(source.id, .entity)], .scalar(5))
        let horizontal = SketchConstraint(.horizontal, [.init(source.id, .entity)])
        let original = SketchDraft(entities: [source, distant, misses, tangent, right, spline],
                                   constraints: [start, length, horizontal])
        var draft = original
        let extensionAtEnd = try draft.previewExtend(source.id, endpoint: .end)
        XCTAssertEqual(extensionAtEnd.added, .line(Point2(4, 0), Point2(8, 0)))
        XCTAssertEqual(extensionAtEnd.boundaryEndpoint, .init(right.id, .start))
        XCTAssertEqual(extensionAtEnd.releasedConstraints, [length])
        XCTAssertThrowsError(try draft.applyExtend(extensionAtEnd))
        XCTAssertEqual(draft, original)
        let midpoint = SketchConstraint(.fixPoint, [.init(source.id, .entity)], .point(Point2(1.5, 0)))
        var anchoredAtMidpoint = original
        anchoredAtMidpoint.constraints = [start, midpoint, horizontal]
        let midpointExtension = try anchoredAtMidpoint.previewExtend(source.id, endpoint: .end)
        XCTAssertEqual(midpointExtension.releasedConstraints, [midpoint])
        _ = try anchoredAtMidpoint.applyExtend(midpointExtension, releasingConstraints: true)
        XCTAssertEqual(anchoredAtMidpoint.constraints, [start, horizontal])
        var tied = original
        tied.entities.append(SketchEntity(.line(Point2(8, -4), Point2(8, 0))))
        let tiedPlan = try tied.previewExtend(source.id, endpoint: .end)
        XCTAssertEqual(tiedPlan.added, extensionAtEnd.added)
        XCTAssertNil(tiedPlan.boundaryEndpoint)
        XCTAssertNil(tiedPlan.boundaryCurve)
        var changed = draft
        changed.delete(right.id)
        let before = changed
        XCTAssertThrowsError(try changed.applyExtend(extensionAtEnd, releasingConstraints: true))
        XCTAssertEqual(changed, before)
        let joints = try draft.applyExtend(extensionAtEnd, releasingConstraints: true)
        XCTAssertEqual(joints.map(\.kind), [.coincident])
        XCTAssertEqual(joints.first?.refs, [.init(source.id, .end), .init(right.id, .start)])
        XCTAssertEqual(draft.entities.first, SketchEntity(.line(Point2(-1, 0), Point2(8, 0)), construction: true, id: source.id))
        XCTAssertEqual(draft.constraints, [start, horizontal])
        let extensionAtStart = try draft.previewExtend(source.id, endpoint: .start)
        XCTAssertNil(extensionAtStart.boundaryEndpoint)
        XCTAssertNil(extensionAtStart.boundaryCurve)
        XCTAssertEqual(extensionAtStart.releasedConstraints, [start])
        XCTAssertTrue(try draft.applyExtend(extensionAtStart, releasingConstraints: true).isEmpty)
        XCTAssertEqual(draft.entities.first, SketchEntity(.line(Point2(-4, 0), Point2(8, 0)), construction: true, id: source.id))
        XCTAssertEqual(draft.constraints, [horizontal])
    }

    func testTrimAndExtendSuggestOnlyUnambiguousInteriorBoundaries() throws {
        let short = SketchEntity(.line(.zero, Point2(4, 0)))
        let long = SketchEntity(.line(.zero, Point2(16, 0)))
        let vertical = SketchEntity(.line(Point2(10, -4), Point2(10, 4)))
        let diagonal = SketchEntity(.line(Point2(8, -4), Point2(12, 4)))
        let spline = SketchEntity(.spline(start: Point2(10, -4), control1: Point2(10, -2),
                                         control2: Point2(10, 2), end: Point2(10, 4)))
        for cutters in [[vertical, diagonal], [spline]] {
            var toExtend = SketchDraft(entities: [short] + cutters)
            let plan = try toExtend.previewExtend(short.id, endpoint: .end)
            XCTAssertEqual(plan.added, .line(Point2(4, 0), Point2(10, 0)))
            XCTAssertNil(plan.boundaryEndpoint)
            XCTAssertNil(plan.boundaryCurve)
            XCTAssertTrue(try toExtend.applyExtend(plan).isEmpty)

            var toTrim = SketchDraft(entities: [long] + cutters)
            let trim = try toTrim.previewTrim(long.id, near: Point2(14, 0))
            XCTAssertEqual(trim.removed, .line(Point2(10, 0), Point2(16, 0)))
            XCTAssertTrue(try toTrim.applyTrim(trim).isEmpty)
        }
    }

    func testTrimAndExtendSuggestPointOnFiniteArcAndCircleInteriors() throws {
        let short = SketchEntity(.line(.zero, Point2(4, 0)))
        let long = SketchEntity(.line(.zero, Point2(10, 0)))
        let center = Point2(10, 0)
        for curve in [Curve.circle(center: center, radius: 2), .arc(center: center, radius: 2, startAngle: .pi * 0.75, sweep: .pi / 2)] {
            let cutter = SketchEntity(curve, construction: true), cutterRef = SketchRef(cutter.id, .entity)
            var toExtend = SketchDraft(entities: [short, cutter])
            let extensionPlan = try toExtend.previewExtend(short.id, endpoint: .end)
            XCTAssertNil(extensionPlan.boundaryEndpoint)
            XCTAssertEqual(extensionPlan.boundaryCurve, cutterRef)
            let extensionJoints = try toExtend.applyExtend(extensionPlan)
            XCTAssertEqual(extensionJoints.map(\.kind), [.pointOnCurve])
            XCTAssertEqual(extensionJoints.map(\.refs), [[.init(short.id, .end), cutterRef]])
            assertXY(try XCTUnwrap(toExtend.point(.init(short.id, .end))), 8, 0, accuracy: SketchSolver.linearTolerance)

            var toTrim = SketchDraft(entities: [long, cutter])
            let trim = try toTrim.previewTrim(long.id, near: Point2(9, 0))
            let trimJoints = try toTrim.applyTrim(trim)
            XCTAssertEqual(trimJoints.map(\.kind), [.pointOnCurve])
            XCTAssertEqual(trimJoints.map(\.refs), [[.init(long.id, .end), cutterRef]])
            assertXY(try XCTUnwrap(toTrim.point(.init(long.id, .end))), 8, 0, accuracy: SketchSolver.linearTolerance)
        }
    }

    @MainActor func testTrimAndExtendInteriorEndpointsFollowTheirCutterThroughEditAndReopen() async throws {
        enum Operation: String, CaseIterable { case trim = "Trim", extend = "Extend" }
        for operation in Operation.allCases {
            let document = try makeDocument()
            let source = SketchEntity(.line(.zero, Point2(operation == .trim ? 16 : 4, 0)))
            let cutter = SketchEntity(.line(Point2(10, -5), Point2(10, 5)), construction: true)
            let sourceWhole = SketchRef(source.id, .entity), sourceEnd = SketchRef(source.id, .end)
            let cutterWhole = SketchRef(cutter.id, .entity)
            let anchor = SketchConstraint(.fixPoint, [cutterWhole], .point(Point2(10, 0)))
            let original = SketchDraft(entities: [source, cutter], constraints: [
                .init(.fixPoint, [.init(source.id, .start)], .point(.zero)), .init(.horizontal, [sourceWhole]),
                anchor, .init(.vertical, [cutterWhole]), .init(.length, [cutterWhole], .scalar(10))
            ])
            let session = document.showSketch(draft: original)
            switch operation {
            case .trim:
                let trim = try original.previewTrim(source.id, near: Point2(14, 0))
                XCTAssertTrue(trim.releasedConstraints.isEmpty)
                document.trimSketch(trim, releasingConstraints: false)
            case .extend:
                let plan = try document.previewSketchExtension(at: sourceEnd)
                XCTAssertNil(plan.boundaryEndpoint)
                XCTAssertEqual(plan.boundaryCurve, cutterWhole)
                XCTAssertTrue(plan.releasedConstraints.isEmpty)
                document.extendSketch(plan, releasingConstraints: false)
            }
            try await waitUntil { document.sketch?.draft.constraints.contains(where: { $0.kind == .pointOnCurve }) == true }
            let joined = try XCTUnwrap(document.sketch?.draft, document.error ?? "")
            let attachment = try XCTUnwrap(joined.constraints.first { $0.kind == .pointOnCurve })
            XCTAssertEqual(attachment.refs, [sourceEnd, cutterWhole])
            assertXY(try XCTUnwrap(joined.point(sourceEnd)), 10, 0, accuracy: SketchSolver.linearTolerance)

            let movedAnchor = SketchConstraint(.fixPoint, anchor.refs, .point(Point2(13, 0)), id: anchor.id)
            document.replaceSketchConstraint(anchor.id, with: movedAnchor, scrubbing: false)
            try await waitUntil { document.sketch?.draft.constraints.contains(movedAnchor) == true }
            let edited = try XCTUnwrap(document.sketch?.draft, document.error ?? "")
            XCTAssertTrue(edited.constraints.contains(attachment))
            assertXY(try XCTUnwrap(edited.point(sourceEnd)), 13, 0, accuracy: SketchSolver.linearTolerance)
            document.undo()
            XCTAssertEqual(document.sketch?.draft, joined)
            document.redo()
            XCTAssertEqual(document.sketch?.draft, edited)

            await document.finishSketchAndWait()
            XCTAssertNil(document.sketch)
            let (reopened, _) = try await saveAndReopenDocument(document, named: "Associative \(operation.rawValue).maccad")
            let restored = try XCTUnwrap(reopened.part.sketches[session.id]?.solution)
            XCTAssertEqual(restored.status, .fullyConstrained)
            XCTAssertEqual(restored.sketch.constraints, edited.constraints)
            assertXY(try XCTUnwrap(restored.sketch.point(sourceEnd)), 13, 0, accuracy: SketchSolver.linearTolerance)
        }
    }

    func testExtendClockwiseArcInBothDirectionsKeepsItsSupportAndUntouchedEndpoint() throws {
        let source = SketchEntity(.arc(center: .zero, radius: 10, startAngle: .pi / 2, sweep: -.pi / 2))
        let endLimit = SketchEntity(.line(Point2(6, -8), Point2(9, -8)))
        let startLimit = SketchEntity(.line(Point2(-8, 6), Point2(-8, 8)))
        let center = SketchConstraint(.fixPoint, [.init(source.id, .center)], .point(.zero))
        let radius = SketchConstraint(.radius, [.init(source.id, .entity)], .scalar(10)), extensionAngle = atan2(8.0, 6.0)
        for (role, limit, contact) in [(SketchRef.Role.end, endLimit, Point2(6, -8)), (.start, startLimit, Point2(-8, 6))
        ] {
            var draft = SketchDraft(entities: [source, endLimit, startLimit], constraints: [center, radius])
            let extensionPlan = try draft.previewExtend(source.id, endpoint: role)
            XCTAssertEqual(extensionPlan.added.kind, .arc)
            assertDistance(try XCTUnwrap(extensionPlan.added.point(.start)), try XCTUnwrap(source.curve.point(role)), accuracy: 1e-10)
            assertDistance(try XCTUnwrap(extensionPlan.added.point(.end)), contact, accuracy: 1e-10)
            XCTAssertEqual(extensionPlan.boundaryEndpoint, .init(limit.id, .start))
            XCTAssertTrue(extensionPlan.releasedConstraints.isEmpty)
            let joins = try draft.applyExtend(extensionPlan)
            XCTAssertEqual(joins.first?.refs, [.init(source.id, role), .init(limit.id, .start)])
            let curve = try XCTUnwrap(draft.entities.first?.curve)
            guard case .arc(let arcCenter, let arcRadius, _, let sweep) = curve else {
                return XCTFail("Expected an analytic arc after extending its endpoint.")
            }
            XCTAssertEqual(arcCenter, .zero)
            XCTAssertEqual(arcRadius, 10)
            XCTAssertEqual(sweep, -.pi / 2 - extensionAngle, accuracy: 1e-12)
            assertDistance(try XCTUnwrap(curve.point(role)), contact, accuracy: 1e-10)
            let untouched: SketchRef.Role = role == .start ? .end : .start
            assertDistance(try XCTUnwrap(curve.point(untouched)), try XCTUnwrap(source.curve.point(untouched)), accuracy: 1e-10)
            XCTAssertEqual(draft.entities.first?.id, source.id)
            XCTAssertEqual(draft.constraints, [center, radius])
        }
    }

    func testExtendRefusesMissingAndAmbiguousContactsAndFullTurns() throws {
        let source = SketchEntity(.line(.zero, Point2(4, 0))), missed = SketchEntity(.line(Point2(5, 2), Point2(5, 4)))
        let tangent = SketchEntity(.circle(center: Point2(6, 1), radius: 1))
        let connected = SketchEntity(.line(Point2(4, 0), Point2(4, 4)))
        let overlapping = SketchEntity(.line(Point2(5, 0), Point2(7, 0)))
        let crossing = SketchEntity(.line(Point2(8, -3), Point2(8, 3)))
        for boundaries in [[missed], [tangent], [connected, crossing], [overlapping, crossing]] {
            let draft = SketchDraft(entities: [source] + boundaries)
            XCTAssertThrowsError(try draft.previewExtend(source.id, endpoint: .end))
        }
        XCTAssertThrowsError(try SketchDraft(entities: [tangent, crossing]).previewExtend(tangent.id, endpoint: .end))
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: 3 * .pi / 2))
        let fullTurnLimit = SketchEntity(.line(Point2(9, 0), Point2(12, 0)))
        let draft = SketchDraft(entities: [arc, fullTurnLimit])
        XCTAssertThrowsError(try draft.previewExtend(arc.id, endpoint: .end))
    }

    func testExtendArcStopsAtTheEndpointOfADisjointConcentricArc() throws {
        let source = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi / 4))
        let boundary = SketchEntity(.arc(center: .zero, radius: 10, startAngle: .pi / 2, sweep: .pi / 4))
        var draft = SketchDraft(entities: [source, boundary])
        let extensionPlan = try draft.previewExtend(source.id, endpoint: .end)
        XCTAssertEqual(extensionPlan.boundaryEndpoint, .init(boundary.id, .start))
        let joints = try draft.applyExtend(extensionPlan)
        XCTAssertEqual(joints.first?.refs, [.init(source.id, .end), .init(boundary.id, .start)])
        let extended = try XCTUnwrap(draft.entities.first?.curve)
        guard case .arc(_, _, _, let sweep) = extended else { return XCTFail("Expected the same circular support.") }
        XCTAssertEqual(sweep, .pi / 2, accuracy: 1e-12)
        let circle = SketchEntity(.circle(center: .zero, radius: 10))
        let overlap = SketchDraft(entities: [source, boundary, circle])
        XCTAssertThrowsError(try overlap.previewExtend(source.id, endpoint: .end))
    }

    @MainActor func testExtendedArcClosesAProfileForAnalyticExtrusionAndReopen() async throws {
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi / 2))
        let chord = SketchEntity(.line(Point2(-10, 0), Point2(10, 0)))
        var draft = SketchDraft(entities: [arc, chord])
        let extensionPlan = try draft.previewExtend(arc.id, endpoint: .end), joints = try draft.applyExtend(extensionPlan)
        XCTAssertEqual(joints.first?.refs, [.init(arc.id, .end), .init(chord.id, .start)])
        draft.constraints += joints
        draft = try SketchSolver().solve(draft).sketch
        XCTAssertEqual(draft.entities.map(\.id), [arc.id, chord.id])
        let history = makeHistory()
        let profile = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(profile.id, distance: 8), to: history)
        let original = try firstBody(in: history), expectedVolume = 400 * Double.pi
        XCTAssertEqual(original.scene.properties.volume, expectedVolume, accuracy: 1e-7)
        let reopened = try await roundTrip(history, named: "Extended Semicircle.maccad")
        let result = try firstBody(in: reopened)
        XCTAssertEqual(result.version, original.version)
        XCTAssertEqual(result.scene.properties.volume, expectedVolume, accuracy: 1e-7)
        XCTAssertEqual(reopened.sketches[profile.id]?.solution.sketch.entities.map(\.id), [arc.id, chord.id])
    }

    func testSketchFilletFitsBothSelectionOrdersWithoutReversingTheLines() throws {
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true), top = lines[2], left = lines[3]
        let oldJoin = try XCTUnwrap(source.constraints.first { $0.refs == [.init(top, .end), .init(left, .start)] })
        for reverse in [false, true] {
            let fillet = try source.filletCorner(between: reverse ? left : top, and: reverse ? top : left, radius: 5)
            XCTAssertTrue(fillet.releasedConstraints.isEmpty)
            XCTAssertEqual(fillet.draft.entities.filter { $0.id != fillet.arcID }.map(\.id), lines)
            XCTAssertTrue(fillet.draft.constraints.contains { $0.id == fillet.radiusConstraintID && $0.value == .scalar(5) })
            XCTAssertFalse(fillet.draft.constraints.contains { $0.id == oldJoin.id })
            for retained in source.constraints where retained.id != oldJoin.id {
                XCTAssertTrue(fillet.draft.constraints.contains(retained), "Lost \(retained.kind)")
            }
            let solved = try SketchSolver().solve(fillet.draft)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(solved.sketch.point(.init(top, .start)), Point2(60, 40))
            XCTAssertEqual(solved.sketch.point(.init(left, .end)), .zero)
            let arc = try XCTUnwrap(solved.sketch.entities.first { $0.id == fillet.arcID })
            guard case .arc(let center, let radius, _, let sweep) = arc.curve else { return XCTFail("Expected an analytic arc.") }
            assertDistance(center, Point2(5, 35), accuracy: 1e-8)
            XCTAssertEqual(radius, 5, accuracy: 1e-8)
            XCTAssertEqual(sweep, reverse ? -.pi / 2 : .pi / 2, accuracy: 1e-8)
            let topJoin = try XCTUnwrap(solved.sketch.point(.init(top, .end)))
            let leftJoin = try XCTUnwrap(solved.sketch.point(.init(left, .start)))
            assertDistance(topJoin, Point2(5, 40), accuracy: 1e-8)
            assertDistance(leftJoin, Point2(0, 35), accuracy: 1e-8)
            assertDistance(try XCTUnwrap(arc.curve.point(.start)), reverse ? leftJoin : topJoin, accuracy: 1e-8)
            assertDistance(try XCTUnwrap(arc.curve.point(.end)), reverse ? topJoin : leftJoin, accuracy: 1e-8)
            XCTAssertEqual(solved.sketch.constraints.filter { $0.kind == .tangentAtJoin }.count, 2)
            var oversized = solved.sketch
            let dimension = try XCTUnwrap(oversized.constraints.firstIndex { $0.id == fillet.radiusConstraintID })
            oversized.constraints[dimension].value = .scalar(45)
            XCTAssertFalse(try SketchSolver().solve(oversized).status.accepted,
                           "A larger radius must not reverse the retained line to fit the corner.")
        }
    }

    func testSketchFilletReportsLostDimensionsAndRejectsAnUnusableCorner() throws {
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true), bottom = lines[0], left = lines[3]
        let length = try XCTUnwrap(source.constraints.first { $0.kind == .length && $0.refs == [.init(bottom, .entity)] })
        let anchor = try XCTUnwrap(source.constraints.first { $0.kind == .fixPoint })
        let fillet = try source.filletCorner(between: left, and: bottom, radius: 5)
        XCTAssertEqual(Set(fillet.releasedConstraints.map(\.id)), [length.id, anchor.id])
        XCTAssertEqual(Set(source.constraints.map(\.id)).subtracting(fillet.draft.constraints.map(\.id)).count, 3,
                       "Only the reported constraints and the old join should be replaced.")
        XCTAssertTrue(try SketchSolver().solve(fillet.draft).status.accepted)
        let outgoing = SketchEntity(.line(.zero, Point2(10, 0))), incoming = SketchEntity(.line(Point2(0, 10), .zero))
        let collinear = SketchEntity(.line(Point2(-10, 0), .zero)), branch = SketchEntity(.line(.zero, Point2(-5, -5)))
        let crossing = SketchEntity(.line(Point2(1, 1), Point2(2, 2))), corner = SketchDraft(entities: [incoming, outgoing])
        XCTAssertThrowsError(try corner.filletCorner(between: incoming.id, and: outgoing.id, radius: 10))
        XCTAssertThrowsError(try corner.filletCorner(between: incoming.id, and: outgoing.id, radius: 0))
        XCTAssertThrowsError(try SketchDraft(entities: [collinear, outgoing])
            .filletCorner(between: collinear.id, and: outgoing.id, radius: 5))
        for obstacle in [branch, crossing] {
            let blocked = SketchDraft(entities: corner.entities + [obstacle])
            XCTAssertThrowsError(try blocked.filletCorner(between: incoming.id, and: outgoing.id, radius: 5))
        }
        let guide = SketchEntity(crossing.curve, construction: true)
        let guided = SketchDraft(entities: corner.entities + [guide])
        XCTAssertNoThrow(try guided.filletCorner(between: incoming.id, and: outgoing.id, radius: 5))
    }

    @MainActor func testNamedSketchFilletRadiusRebuildsTheSameExtrusionAndReopens() async throws {
        func radiusParameter(_ radius: Int) throws -> DocumentParameter {
            try .init(name: "corner_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))
        }
        let history = makeHistory()
        try await setParameters([try radiusParameter(5)], in: history)
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let fillet = try source.filletCorner(between: lines[2], and: lines[3], radius: 5)
        let binding = FeatureExpression(field: .sketchDimension(.scalar(fillet.radiusConstraintID)),
                                        formula: try .init("corner_radius", unit: .mm))
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: fillet.draft)),
                              inputs: [.datum(.xy)], expressions: [binding], to: history)
        try await append(Feature.extrude(profile.id, distance: 10), to: history)
        let expectedBindings = try boundExpressions([binding], to: history.current.package.manifest)
        let version = try XCTUnwrap(history.current.bodies.first?.version)
        func verify(_ part: PartEvaluation, radius: Double) throws {
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.version, version)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            let expectedVolume = 10 * (2400 - radius * radius * (1 - .pi / 4))
            XCTAssertEqual(body.scene.properties.volume, expectedVolume, accuracy: 1e-5)
            let solution = try XCTUnwrap(part.sketches[profile.id]?.solution)
            XCTAssertEqual(solution.status, .fullyConstrained)
            XCTAssertEqual(solution.sketch.entities.map(\.id), fillet.draft.entities.map(\.id))
            let arc = try XCTUnwrap(solution.sketch.entities.first { $0.id == fillet.arcID })
            guard case .arc(let center, let actualRadius, _, let sweep) = arc.curve else {
                return XCTFail("The fillet must remain an analytic arc.")
            }
            assertDistance(center, Point2(radius, 40 - radius), accuracy: 1e-7)
            XCTAssertEqual(actualRadius, radius, accuracy: 1e-8)
            XCTAssertEqual(sweep, .pi / 2, accuracy: 1e-8)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == profile.id }?.expressions, expectedBindings)
        }
        try verify(history.current, radius: 5)
        try await setParameters([try radiusParameter(8)], in: history)
        try verify(history.current, radius: 8)
        history.undo()
        try verify(history.current, radius: 5)
        history.redo()
        let reopened = try await roundTrip(history, named: "Rounded Sketch Corner.maccad")
        try verify(reopened, radius: 8)
    }

    func testSketchChamferSolvesEqualAndIndependentSetbacksInSelectionOrder() throws {
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let dimensions = source.constraints.filter { $0.kind == .length }
        XCTAssertEqual(dimensions.count, 2)
        let cases: [(first: Int, second: Int, a: Double, b: Double?, start: Point2, end: Point2)] = [
            (0, 1, 8, nil, Point2(52, 0), Point2(60, 8)),
            (1, 0, 5, 8, Point2(60, 5), Point2(52, 0))
        ]
        for entry in cases {
            let chamfer = try source.chamferCorner(between: lines[entry.first], and: lines[entry.second],
                                                   firstSetback: entry.a, secondSetback: entry.b)
            XCTAssertTrue(chamfer.releasedConstraints.isEmpty)
            let solution = try SketchSolver().solve(chamfer.draft)
            XCTAssertEqual(solution.status, .fullyConstrained)
            XCTAssertEqual(solution.degreesOfFreedom, 0)
            let solved = solution.sketch
            XCTAssertEqual(solved.entities.filter { !$0.construction }.map(\.id), lines + [chamfer.bevelID])
            XCTAssertEqual(solved.entities.filter(\.construction).count, 2)
            XCTAssertEqual(chamfer.removed.count, 2)
            XCTAssertEqual(solved.point(.init(lines[0], .start)), .zero)
            XCTAssertEqual(solved.point(.init(lines[1], .end)), Point2(60, 40))
            for before in dimensions {
                let retained = try XCTUnwrap(solved.constraints.first { $0.id == before.id })
                XCTAssertEqual(retained.kind, .distance)
                XCTAssertEqual(retained.value, before.value)
            }
            let first = try XCTUnwrap(solved.constraints.first { $0.id == chamfer.firstSetbackConstraintID })
            XCTAssertEqual(first.kind, .length)
            XCTAssertEqual(first.value, .scalar(entry.a))
            if let secondSetback = entry.b {
                let second = try XCTUnwrap(solved.constraints.first { $0.id == chamfer.secondSetbackConstraintID })
                XCTAssertEqual(second.kind, .length)
                XCTAssertEqual(second.value, .scalar(secondSetback))
            } else {
                XCTAssertNil(chamfer.secondSetbackConstraintID)
                XCTAssertEqual(solved.constraints.filter { $0.kind == .equalLength }.count, 1)
            }
            let start = try XCTUnwrap(solved.point(.init(chamfer.bevelID, .start)))
            let end = try XCTUnwrap(solved.point(.init(chamfer.bevelID, .end)))
            assertDistance(start, entry.start, accuracy: 1e-8)
            assertDistance(end, entry.end, accuracy: 1e-8)
        }
        let origin = try XCTUnwrap(source.constraints.first { $0.kind == .fixPoint })
        let atOrigin = try source.chamferCorner(between: lines[0], and: lines[3], firstSetback: 4)
        let solvedOrigin = try SketchSolver().solve(atOrigin.draft)
        XCTAssertEqual(solvedOrigin.status, .fullyConstrained)
        let retainedOrigin = try XCTUnwrap(solvedOrigin.sketch.constraints.first { $0.id == origin.id })
        XCTAssertEqual(retainedOrigin.value, .point(.zero))
        XCTAssertEqual(retainedOrigin.refs.first.flatMap { solvedOrigin.sketch.point($0) }, .zero)
    }

    func testSketchChamferRejectsOversizedBranchedAndCrossingCorners() throws {
        let first = SketchEntity(.line(Point2(0, 10), .zero)), second = SketchEntity(.line(.zero, Point2(10, 0)))
        let draft = SketchDraft(entities: [first, second])
        XCTAssertThrowsError(try draft.chamferCorner(between: first.id, and: second.id, firstSetback: 10))
        XCTAssertThrowsError(try draft.chamferCorner(between: first.id, and: second.id, firstSetback: 3, secondSetback: 0))
        let collinear = SketchEntity(.line(Point2(-10, 0), .zero))
        XCTAssertThrowsError(try SketchDraft(entities: [collinear, second])
            .chamferCorner(between: collinear.id, and: second.id, firstSetback: 3))
        let branch = SketchEntity(.line(.zero, Point2(-5, -5))), crossing = SketchEntity(.line(Point2(1, 1), Point2(2, 2)))
        for obstacle in [branch, crossing] {
            let blocked = SketchDraft(entities: [first, second, obstacle])
            XCTAssertThrowsError(try blocked.chamferCorner(between: first.id, and: second.id, firstSetback: 3))
        }
        let guide = SketchEntity(crossing.curve, construction: true)
        XCTAssertNoThrow(try SketchDraft(entities: [first, second, guide])
            .chamferCorner(between: first.id, and: second.id, firstSetback: 3))
    }

    @MainActor func testSketchChamferKeepsItsPreviousPreviewUntilTheSetbacksValidate() async throws {
        let history = makeHistory()
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let profile = Feature.sketch(source), stock = Feature.extrude(profile.id, distance: 10)
        try await edit(history) {
            $0.manifest.setParameters([.init(name: "setback_x", kind: .length, formula: try .init("8 mm", unit: .mm)),
            .init(name: "setback_y", kind: .length, formula: try .init("5 mm", unit: .mm))])
            $0.manifest.features = [profile, stock]
        }
        let blank = try firstBody(in: history)
        let move = try await add(.transform(.init(translation: SIMD3(10, 0, 0))), inputs: [.target(blank.version)], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let committed = document.part.package.manifest
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(.init(lines[1], .entity), additive: false)
        document.sketchTools.select(.init(lines[0], .entity), additive: true)
        document.beginSketchChamfer()
        XCTAssertEqual(document.sketchFillet?.first, lines[1])
        XCTAssertEqual(document.sketchFillet?.second, lines[0])
        document.setSketchChamferUsesTwoSetbacks(true)
        document.setSketchChamferSetbacks("setback_y", first: true)
        document.setSketchChamferSetbacks("setback_x", first: false)
        document.previewSketchFillet()
        for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        XCTAssertEqual(document.sketchFillet?.review?.downstreamProblems.map(\.id), [move.id])
        let settled = try XCTUnwrap(document.sketchGeometryPreview?.session.draft)
        document.setSketchChamferSetbacks("75 mm", first: false)
        XCTAssertFalse(document.canApplySketchFillet)
        document.previewSketchFillet()
        for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.error?.contains("smaller setbacks") == true, document.error ?? "")
        XCTAssertEqual(document.sketchGeometryPreview?.session.draft, settled)
        document.applySketchFillet()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.setSketchChamferSetbacks("setback_x", first: false)
        document.previewSketchFillet()
        for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        document.applySketchFillet()
        let chamfered = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(Set(document.sketch?.dimensionFormulas.values.map(\.text) ?? []), ["setback_x", "setback_y"])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, chamfered)
        document.finishSketch()
        for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [move.id])
        document.keepChange()
        let plate = try document.firstBody()
        XCTAssertEqual(plate.version.featureId, stock.id)
        XCTAssertEqual(plate.scene.properties.volume, 23_800, accuracy: 1e-6)
        XCTAssertEqual(document.part.states[move.id]?.title, "Blocked")
    }

    @MainActor func testNamedSketchChamferRebuildsTheOriginalPlateAndKeepsItsFaceReferences() async throws {
        func parameters(width: Int, first: Int, second: Int) throws -> [DocumentParameter] {
            try [("plate_width", width), ("setback_x", first), ("setback_y", second)].map { name, value in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }
        func link(_ dimension: CADID, to name: String) throws -> FeatureExpression {
            FeatureExpression(field: .sketchDimension(.scalar(dimension)), formula: try .init(name, unit: .mm))
        }
        let history = makeHistory()
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let width = try XCTUnwrap(source.constraints.first { $0.kind == .length && $0.refs == [.init(lines[0], .entity)] })
        let widthLink = try link(width.id, to: "plate_width")
        let frame = SketchFrame(.xy), profile = Feature.sketch(source, expressions: [widthLink])
        let stock = Feature.extrude(profile.id, distance: 10)
        try await edit(history) {
            $0.manifest.setParameters(try parameters(width: 60, first: 8, second: 5))
            $0.manifest.features = [profile, stock]
        }
        let blank = try firstBody(in: history)
        XCTAssertEqual(blank.scene.properties.volume, 24_000, accuracy: 1e-7)
        let chamfer = try source.chamferCorner(between: lines[0], and: lines[1], firstSetback: 8, secondSetback: 5)
        let second = try XCTUnwrap(chamfer.secondSetbackConstraintID)
        let bindings = try [widthLink, link(chamfer.firstSetbackConstraintID, to: "setback_x"), link(second, to: "setback_y")]
        try await edit(history, editing: profile.id, checkDownstream: true) {
            $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: chamfer.draft))
            $0.manifest.features[0].expressions = bindings
        }
        let initialBody = try firstBody(in: history)
        XCTAssertEqual(initialBody.version.featureId, blank.version.featureId)
        let initialKeys = Set(initialBody.scene.mesh.faceReferences.values)
        XCTAssertEqual(initialKeys.count, 7)
        func verify(_ evaluation: PartEvaluation, width: Double, first: Double, second: Double) throws {
            let body = try XCTUnwrap(evaluation.bodies.first)
            XCTAssertEqual(body.version, initialBody.version)
            assertSolid(body.scene.properties, volume: (width * 40 - first * second / 2) * 10, volumeAccuracy: 1e-4)
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), initialKeys)
            let sketch = try XCTUnwrap(evaluation.sketches[profile.id]?.solution)
            XCTAssertEqual(sketch.status, .fullyConstrained)
            let start = try XCTUnwrap(sketch.sketch.point(.init(chamfer.bevelID, .start)))
            let end = try XCTUnwrap(sketch.sketch.point(.init(chamfer.bevelID, .end)))
            assertDistance(start, Point2(width - first, 0), accuracy: SketchSolver.linearTolerance)
            assertDistance(end, Point2(width, second), accuracy: SketchSolver.linearTolerance)
        }
        try verify(history.current, width: 60, first: 8, second: 5)
        try await setParameters(try parameters(width: 70, first: 11, second: 9), in: history, checkDownstream: true)
        try verify(history.current, width: 70, first: 11, second: 9)
        history.undo()
        try verify(history.current, width: 60, first: 8, second: 5)
        history.undo()
        XCTAssertEqual(history.current.bodies.first?.version, blank.version)
        history.redo()
        try verify(history.current, width: 60, first: 8, second: 5)
        history.redo()
        try verify(history.current, width: 70, first: 11, second: 9)
        var invalid = history.current.package
        invalid.manifest.setParameters(try parameters(width: 70, first: 75, second: 9))
        let rejected = try await history.prepare(invalid)
        XCTAssertNotEqual(rejected.result.states[profile.id], .valid)
        XCTAssertNotEqual(rejected.result.states[stock.id], .valid)
        try verify(history.current, width: 70, first: 11, second: 9)
        let reopened = try await roundTrip(history, named: "Sketch Chamfer Plate.maccad")
        try verify(reopened, width: 70, first: 11, second: 9)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == profile.id }?.expressions,
                       try boundExpressions(bindings, to: history.current.package.manifest))
    }

    func testSketchMirrorReflectsAnalyticCurvesAndRemapsDirectedConstraints() throws {
        let axis = SketchEntity(.line(Point2(2, -4), Point2(2, 14)), construction: true)
        let line = SketchEntity(.line(Point2(7, 3), Point2(11, 3)))
        let next = SketchEntity(.line(Point2(11, 3), Point2(13, 5)))
        let circle = SketchEntity(.circle(center: Point2(8, 9), radius: 2), construction: true)
        let arc = SketchEntity(.arc(center: Point2(14, 10), radius: 3, startAngle: .pi / 4, sweep: .pi / 2))
        let spline = SketchEntity(.spline(start: Point2(6, 13), control1: Point2(8, 14), control2: Point2(10, 17), end: Point2(12, 16)))
        let angle = SketchConstraint(.angle, [.init(line.id, .entity), .init(next.id, .entity)], .scalar(.pi / 4))
        let joint = SketchConstraint(.coincident, [.init(line.id, .end), .init(next.id, .start)])
        let fixed = SketchConstraint(.fixPoint, [.init(line.id, .start)], .point(Point2(7, 3)))
        let horizontal = SketchConstraint(.horizontal, [.init(line.id, .entity)])
        let entities = [axis, line, next, circle, arc, spline], constraints = [angle, joint, fixed, horizontal]
        let original = SketchDraft(entities: entities, constraints: constraints)
        let mirror = try original.mirror(Set(entities.map(\.id)), across: axis.id)
        XCTAssertEqual(original, SketchDraft(entities: entities, constraints: constraints))
        XCTAssertEqual(Array(mirror.draft.entities.prefix(entities.count)), entities)
        XCTAssertEqual(Array(mirror.draft.constraints.prefix(constraints.count)), constraints)
        XCTAssertNil(mirror.entityIDs[axis.id])
        XCTAssertEqual(Set(mirror.entityIDs.keys), Set(entities.dropFirst().map(\.id)))
        XCTAssertTrue(Set(mirror.entityIDs.values).isDisjoint(with: Set(entities.map(\.id))))
        XCTAssertEqual(mirror.draft.entities.count, 11)
        func copy(_ source: SketchEntity) throws -> SketchEntity {
            let id = try XCTUnwrap(mirror.entityIDs[source.id])
            return try XCTUnwrap(mirror.draft.entities.first { $0.id == id })
        }
        func copiedConstraint(_ source: SketchConstraint) throws -> SketchConstraint {
            let id = try XCTUnwrap(mirror.constraintIDs[source.id])
            XCTAssertNotEqual(id, source.id)
            return try XCTUnwrap(mirror.draft.constraints.first { $0.id == id })
        }
        XCTAssertEqual(try copy(line).curve, .line(Point2(-3, 3), Point2(-7, 3)))
        XCTAssertEqual(try copy(circle).curve, .circle(center: Point2(-4, 9), radius: 2))
        XCTAssertTrue(try copy(circle).construction)
        guard case .arc(let center, let radius, _, let sweep) = try copy(arc).curve else {
            return XCTFail("The reflected arc should stay analytic.")
        }
        XCTAssertEqual(center, Point2(-10, 10))
        XCTAssertEqual(radius, 3)
        XCTAssertEqual(sweep, -.pi / 2, accuracy: 1e-12)
        for role: SketchRef.Role in [.start, .end] {
            let before = try XCTUnwrap(arc.curve.point(role)), after = try XCTUnwrap(copy(arc).curve.point(role))
            assertDistance(after, Point2(4 - before.x, before.y), accuracy: 1e-10)
        }
        XCTAssertEqual(try copy(spline).curve, .spline(start: Point2(-2, 13), control1: Point2(-4, 14),
                                                      control2: Point2(-6, 17), end: Point2(-8, 16)))
        let reflectedAngle = try copiedConstraint(angle)
        XCTAssertEqual(reflectedAngle.refs, [.init(try copy(line).id, .entity), .init(try copy(next).id, .entity)])
        guard case .scalar(let angleValue)? = reflectedAngle.value else { return XCTFail("Missing reflected angle.") }
        XCTAssertEqual(angleValue, 7 * .pi / 4, accuracy: 1e-12)
        XCTAssertEqual(try copiedConstraint(joint).refs, [.init(try copy(line).id, .end), .init(try copy(next).id, .start)])
        XCTAssertEqual(try copiedConstraint(fixed).value, .point(Point2(-3, 3)))
        XCTAssertEqual(try copiedConstraint(horizontal).kind, .horizontal)
        XCTAssertTrue(try SketchSolver().solve(mirror.draft).status.accepted)
    }

    func testSketchMirrorSwapsDiagonalIntentAndRejectsUnsupportedCopies() throws {
        let axis = SketchEntity(.line(.zero, Point2(6, 6)), construction: true)
        let oblique = SketchEntity(.line(.zero, Point2(5, 2)), construction: true)
        let line = SketchEntity(.line(Point2(5, 0), Point2(8, 0)))
        let circle = SketchEntity(.circle(center: Point2(8, 4), radius: 1))
        let horizontal = SketchConstraint(.horizontal, [.init(line.id, .entity)])
        let alignment = SketchConstraint(.verticalAlignment, [.init(line.id, .end), .init(circle.id, .center)])
        let draft = SketchDraft(entities: [axis, oblique, line, circle], constraints: [horizontal, alignment])
        let mirrored = try draft.mirror([line.id, circle.id], across: axis.id)
        let mirroredLine = try XCTUnwrap(mirrored.entityIDs[line.id])
        let start = try XCTUnwrap(mirrored.draft.point(.init(mirroredLine, .start)))
        let end = try XCTUnwrap(mirrored.draft.point(.init(mirroredLine, .end)))
        assertDistance(start, Point2(0, 5), accuracy: 1e-12)
        assertDistance(end, Point2(0, 8), accuracy: 1e-12)
        XCTAssertEqual(mirrored.draft.constraints.first { $0.id == mirrored.constraintIDs[horizontal.id] }?.kind, .vertical)
        XCTAssertEqual(mirrored.draft.constraints.first { $0.id == mirrored.constraintIDs[alignment.id] }?.kind, .horizontalAlignment)
        XCTAssertTrue(try SketchSolver().solve(mirrored.draft).status.accepted)
        XCTAssertThrowsError(try draft.mirror([line.id, circle.id], across: oblique.id))
        XCTAssertThrowsError(try draft.mirror([line.id], across: axis.id))
        XCTAssertThrowsError(try draft.mirror([axis.id], across: axis.id))
        let coincident = SketchEntity(.circle(center: Point2(3, 3), radius: 1))
        var symmetric = draft
        symmetric.entities.append(coincident)
        XCTAssertThrowsError(try symmetric.mirror([coincident.id], across: axis.id))
        let offsetAxis = SketchEntity(.line(Point2(4, 0), Point2(4, 12)), construction: true)
        let throughOrigin = SketchEntity(.line(.zero, Point2(0, 4)))
        let originJoint = SketchConstraint(.coincident, [.origin, .init(throughOrigin.id, .start)])
        let attached = SketchDraft(entities: [axis, offsetAxis, throughOrigin], constraints: [originJoint])
        XCTAssertThrowsError(try attached.mirror([throughOrigin.id], across: offsetAxis.id))
        let reflected = try attached.mirror([throughOrigin.id], across: axis.id)
        let joint = try XCTUnwrap(reflected.constraintIDs[originJoint.id])
        XCTAssertEqual(reflected.draft.constraints.first { $0.id == joint }?.refs.first, .origin)
    }

    func testSketchMirrorKeepsMixedUnitPointAndAngleFormulasEditable() throws {
        let axis = SketchEntity(.line(Point2(10, -3), Point2(13, 1)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(10, 5), radius: 2))
        let first = SketchEntity(.line(Point2(3, 8), Point2(7, 8)), construction: true)
        let second = SketchEntity(.line(Point2(7, 8), Point2(9, 10)), construction: true)
        let fixed = SketchConstraint(.fixPoint, [.init(circle.id, .center)], .point(Point2(10, 5)))
        let angle = SketchConstraint(.angle, [.init(first.id, .entity), .init(second.id, .entity)], .scalar(.pi / 4))
        let draft = SketchDraft(entities: [axis, circle, first, second], constraints: [fixed, angle])
        let locale = Locale(identifier: "en_US_POSIX")
        let original: [SketchDimensionField: ParameterFormula] = [
            .coordinate(fixed.id, 0): try .init("bore_x + 0.3", unit: .cm, locale: locale),
            .coordinate(fixed.id, 1): try .init("bore_y + 0.1", unit: .inch, locale: locale),
            .scalar(angle.id): try .init("bend", unit: .mm, locale: locale)
        ]
        let values: [String: ParameterValue] = ["bore_x": .init(kind: .length, value: 7), "bore_y": .init(kind: .length, value: 2.46),
                                                "bend": .init(kind: .angle, value: .pi / 4)]
        let mirror = try draft.mirror([circle.id, first.id, second.id], across: axis.id)
        let formulas = try mirror.dimensionFormulas(copying: original, from: draft, parameters: values)
        for (field, formula) in original { XCTAssertEqual(formulas[field], formula) }
        let mirroredPoint = try XCTUnwrap(mirror.constraintIDs[fixed.id])
        let mirroredAngle = try XCTUnwrap(mirror.constraintIDs[angle.id])
        let x = try XCTUnwrap(formulas[.coordinate(mirroredPoint, 0)])
        let y = try XCTUnwrap(formulas[.coordinate(mirroredPoint, 1)])
        let transformedAngle = try XCTUnwrap(formulas[.scalar(mirroredAngle)])
        XCTAssertEqual(try x.references(), ["bore_x", "bore_y"])
        XCTAssertEqual(try y.references(), ["bore_x", "bore_y"])
        XCTAssertEqual(try transformedAngle.references(), ["bend"])
        func verify(_ inputs: [String: ParameterValue], point: Point2, angle: Double) throws {
            func resolve(_ name: String) throws -> ParameterValue { try XCTUnwrap(inputs[name]) }
            XCTAssertEqual(try x.evaluate(as: .length, resolve: resolve), point.x, accuracy: 1e-9)
            XCTAssertEqual(try y.evaluate(as: .length, resolve: resolve), point.y, accuracy: 1e-9)
            XCTAssertEqual(try transformedAngle.evaluate(as: .angle, resolve: resolve), angle, accuracy: 1e-12)
        }
        try verify(values, point: Point2(17.68, -0.76), angle: 7 * .pi / 4)
        let edited = ["bore_x": ParameterValue(kind: .length, value: 9), "bore_y": ParameterValue(kind: .length, value: 3.46),
                      "bend": ParameterValue(kind: .angle, value: .pi / 3)]
        try verify(edited, point: Point2(18.08, 1.44), angle: 5 * .pi / 3)
    }

    @MainActor func testSketchMirrorNamedBoresRebuildExistingExtrusionThroughReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        func boreRadius(_ radius: Int) throws -> DocumentParameter {
            try DocumentParameter(name: "bore_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))
        }
        try await setParameters(try [boreRadius(3)], in: history)
        var draft = try SketchDraft.rectangle(Point2(-30, -20), Point2(30, 20))
        let axis = SketchEntity(.line(Point2(5, -18), Point2(5, 18)), construction: true)
        draft.entities.append(axis)
        let source = try draft.positionedCircle(center: Point2(17, 4), radius: 3)
        let radius = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == source })
        let formula = try ParameterFormula("bore_radius", unit: .mm)
        let formulas: [SketchDimensionField: ParameterFormula] = [.scalar(radius.id): formula]
        let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)],
                              expressions: [.init(field: .sketchDimension(.scalar(radius.id)), formula: formula)], to: history)
        try await append(Feature.extrude(profile.id, distance: 8), to: history)
        let original = try firstBody(in: history)
        func verify(_ evaluation: PartEvaluation, centers: [Double], radius: Double) throws -> EvaluatedBody {
            let body = try firstBody(in: evaluation)
            XCTAssertEqual(body.version, original.version)
            assertSolid(body.scene.properties, volume: (2_400 - Double(centers.count) * .pi * radius * radius) * 8, volumeAccuracy: 1e-7)
            let mesh = body.scene.mesh
            let topRims = mesh.circularEdges.filter { abs(mesh.worldPoint($0.center).z - 8) < 1e-9 }
            XCTAssertEqual(topRims.count, centers.count)
            for x in centers {
                let center = SIMD3(x, 4, 8)
                let rim = try XCTUnwrap(topRims.first { simd_distance(mesh.worldPoint($0.center), center) < 1e-9 })
                XCTAssertEqual(rim.radius, radius, accuracy: 1e-9)
            }
            return body
        }
        _ = try verify(history.current, centers: [17], radius: 3)
        let mirror = try draft.mirror([source], across: axis.id), mirroredCircle = try XCTUnwrap(mirror.entityIDs[source])
        let mirroredRadius = try XCTUnwrap(mirror.constraintIDs[radius.id])
        var mirrored = history.current.package
        let copied = try mirror.dimensionFormulas(copying: formulas, from: draft, parameters: mirrored.manifest.parameterValues())
        XCTAssertEqual(copied[.scalar(mirroredRadius)], formula)
        mirrored.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: mirror.draft))
        mirrored.manifest.features[0].expressions = copied.map { .init(field: .sketchDimension($0.key), formula: $0.value) }
        let mirroredCandidate = try await history.prepare(mirrored, editing: profile.id)
        XCTAssertTrue(mirroredCandidate.downstreamProblems.isEmpty)
        try history.commit(mirroredCandidate)
        let beforeResize = try verify(history.current, centers: [-7, 17], radius: 3)
        let expectedEdgeKeys = Set(beforeResize.scene.mesh.edgeReferences.values)
        try await setParameters(try [boreRadius(4)], in: history, checkDownstream: true)
        let enlargedBody = try verify(history.current, centers: [-7, 17], radius: 4)
        XCTAssertEqual(Set(enlargedBody.scene.mesh.edgeReferences.values), expectedEdgeKeys)
        history.undo()
        _ = try verify(history.current, centers: [-7, 17], radius: 3)
        history.redo()
        _ = try verify(history.current, centers: [-7, 17], radius: 4)
        let reopened = try await roundTrip(history, named: "Mirrored Bores.maccad")
        _ = try verify(reopened, centers: [-7, 17], radius: 4)
        let restored = try XCTUnwrap(reopened.sketches[profile.id]?.solution.sketch)
        XCTAssertEqual(Set(restored.entities.filter { $0.curve.kind == .circle }.map(\.id)), [source, mirroredCircle])
        XCTAssertEqual(restored.constraints.first { $0.id == mirroredRadius }?.value, .scalar(4))
    }

    @MainActor func testSketchOffsetUsesExactMitersForClockwiseConcaveOutline() async throws {
        let corners = [Point2(0, 0), Point2(0, 10), Point2(4, 10), Point2(4, 4), Point2(10, 4), Point2(10, 0)]
        let outline = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % corners.count])) }
        let construction = SketchEntity(.line(Point2(-12, 2), Point2(12, 2)), construction: true)
        let source = SketchDraft(entities: [construction] + outline)
        let cases: [(outward: Bool, corners: [Point2], area: Double)] = [
            (false, [Point2(1, 1), Point2(1, 9), Point2(3, 9), Point2(3, 3), Point2(9, 3), Point2(9, 1)], 36),
            (true, [Point2(-1, -1), Point2(-1, 11), Point2(5, 11), Point2(5, 5), Point2(11, 5), Point2(11, -1)], 44)
        ]
        let frame = SketchFrame(.xy)
        for sample in cases {
            let offset = try source.offsetOutline(from: outline[2].id, distance: 1, outward: sample.outward)
            XCTAssertEqual(offset.sourceIDs, Set(outline.map(\.id)))
            XCTAssertEqual(Array(offset.draft.entities.prefix(source.entities.count)), source.entities)
            XCTAssertTrue(offset.copiedIDs.isDisjoint(with: Set(source.entities.map(\.id))))
            let copies = offset.draft.entities.filter { offset.copiedIDs.contains($0.id) }
            XCTAssertEqual(copies.count, sample.corners.count)
            XCTAssertTrue(copies.allSatisfy { $0.curve.kind == .line && !$0.construction })
            let vertices = copies.compactMap { $0.curve.point(.start) }
            for point in sample.corners {
                XCTAssertTrue(vertices.contains { simd_distance($0, point) < 1e-9 }, "Missing miter at \(point)")
            }
            let solved = try SketchSolver().solve(offset.draft)
            XCTAssertTrue(solved.status.accepted)
            let solids = try await geometry.extrude(solved.sketch, frame: frame, distance: 8)
            XCTAssertEqual(solids.count, 1)
            let properties = try await geometry.properties(of: XCTUnwrap(solids.first?.solid))
            XCTAssertEqual(properties.volume, sample.area * 8, accuracy: 1e-7)
        }
    }

    @MainActor func testSketchOffsetKeepsTangentSlotCapsAnalyticInXZ() async throws {
        let centers = [Point2(-10, 0), Point2(10, 0)]
        var slot = SketchDraft()
        try slot.positionedSlot(firstCenter: centers[0], centerDistance: 20, radius: 4, axis: .horizontal)
        let source = try SketchSolver().solve(slot).sketch
        let seed = try XCTUnwrap(source.entities.first { $0.curve.kind == .arc })
        for outward in [false, true] {
            let offset = try source.offsetOutline(from: seed.id, distance: outward ? 2 : 1, outward: outward)
            let curves = offset.draft.entities.filter { offset.copiedIDs.contains($0.id) }.map(\.curve)
            let caps = curves.filter { $0.kind == .arc }
            XCTAssertEqual(offset.sourceIDs, Set(source.entities.filter { !$0.construction }.map(\.id)))
            XCTAssertEqual(Array(offset.draft.constraints.prefix(source.constraints.count)), source.constraints)
            XCTAssertEqual(curves.count, 4)
            XCTAssertEqual(caps.count, 2)
            let radius = outward ? 6.0 : 3.0
            for center in centers {
                let cap = try XCTUnwrap(caps.first { $0.point(.center).map { simd_distance($0, center) < 1e-9 } ?? false })
                guard case .arc(_, let r, _, let sweep) = cap else { return XCTFail("The copied cap must stay analytic.") }
                XCTAssertEqual(r, radius, accuracy: 1e-9)
                XCTAssertEqual(abs(sweep), .pi, accuracy: 1e-9)
            }
            let solved = try SketchSolver().solve(offset.draft)
            XCTAssertTrue(solved.status.accepted)
            let solids = try await geometry.extrude(solved.sketch, frame: SketchFrame(.xz), distance: 8)
            XCTAssertEqual(solids.count, 1)
            let properties = try await geometry.properties(of: XCTUnwrap(solids.first?.solid))
            let area = abs(40 * (radius - 4) + .pi * (radius * radius - 16))
            XCTAssertEqual(properties.volume, area * 8, accuracy: 1e-7)
            let largest = max(radius, 4)
            assertDistance(properties.minimum, SIMD3(-10 - largest, -8, -largest), accuracy: 1e-7)
            assertDistance(properties.maximum, SIMD3(10 + largest, 0, largest), accuracy: 1e-7)
        }
    }

    func testSketchOffsetInwardVerticalSlotAtLineArcSeam() throws {
        var slot = SketchDraft()
        try slot.positionedSlot(firstCenter: Point2(4, 7), centerDistance: 20, radius: 5, axis: .vertical)
        let seed = try XCTUnwrap(slot.entities.first)
        let offset = try slot.offsetOutline(from: seed.id, distance: 2, outward: false)
        let copied = offset.draft.entities.filter { offset.copiedIDs.contains($0.id) }.map(\.curve)
        let arcs = copied.filter { $0.kind == .arc }
        XCTAssertEqual(copied.count, 4)
        XCTAssertEqual(arcs.compactMap(\.radius), [3, 3])
        XCTAssertEqual(Set(arcs.compactMap { $0.point(.center) }), [Point2(4, 7), Point2(4, 27)])
        XCTAssertTrue(try SketchSolver().solve(offset.draft).status.accepted)
    }

    func testSketchOffsetRejectsOpenBranchedNontangentAndCollapsingOutlines() throws {
        let openLine = SketchEntity(.line(.zero, Point2(10, 0)))
        XCTAssertThrowsError(try SketchDraft(entities: [openLine]).offsetOutline(from: openLine.id, distance: 1, outward: true))
        let branch = SketchEntity(.line(.zero, Point2(-4, -4)))
        var rectangle = SketchDraft(entities: [branch])
        try rectangle.rectangle(.zero, Point2(4, 10))
        let seed = rectangle.entities[1].id
        XCTAssertThrowsError(try rectangle.offsetOutline(from: seed, distance: 1, outward: true))
        rectangle.delete(branch.id)
        XCTAssertThrowsError(try rectangle.offsetOutline(from: seed, distance: 2, outward: false))
        let arc = SketchEntity(.arc(center: .zero, radius: 6, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(-6, 0), Point2(6, 0))), nontangent = SketchDraft(entities: [arc, chord])
        XCTAssertThrowsError(try nontangent.offsetOutline(from: chord.id, distance: 1, outward: true))
        let circle = SketchEntity(.circle(center: .zero, radius: 10))
        let obstacle = SketchEntity(.circle(center: Point2(14, 0), radius: 2))
        let circles = SketchDraft(entities: [circle, obstacle])
        XCTAssertThrowsError(try circles.offsetOutline(from: circle.id, distance: 10, outward: false))
        XCTAssertThrowsError(try circles.offsetOutline(from: circle.id, distance: 2, outward: true))
        XCTAssertThrowsError(try circles.offsetOutline(from: circle.id, distance: 5, outward: true))
    }

    @MainActor func testLinkedSlotOffsetRebuildsFromNamedDimensionsAndReopens() async throws {
        func parameters(span: Int, wall: Int) throws -> [DocumentParameter] {
            try [("slot_span", span), ("wall_width", wall)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        var slot = SketchDraft()
        let origin = Point2(4, 7), radius = 5.0, depth = 8.0
        let dimensions = try slot.positionedSlot(firstCenter: origin, centerDistance: 20, radius: radius, axis: .vertical)
        let source = try SketchSolver().solve(slot).sketch
        let seed = try XCTUnwrap(source.entities.first { $0.curve.kind == .arc })
        let offset = try source.linkedOffsetOutline(from: seed.id, distance: 2, outward: false)
        let link = try XCTUnwrap(offset.draft.outlineOffsets.first), outputIDs = Set(link.outputIDs)
        XCTAssertEqual(Set(link.sourceIDs), Set(source.entities.filter { !$0.construction }.map(\.id)))
        XCTAssertEqual(outputIDs, offset.copiedIDs)
        XCTAssertEqual(outputIDs.count, 4)
        let history = makeHistory()
        let expressions = [FeatureExpression(field: .sketchDimension(.scalar(dimensions.centerDistance)),
                              formula: try .init("slot_span", unit: .mm)),
            FeatureExpression(field: .sketchDimension(.outlineOffset(link.id)), formula: try .init("wall_width", unit: .mm))
        ]
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xz), draft: offset.draft)),
                              inputs: [.datum(.xz)], expressions: expressions)
        let extrusion = Feature.extrude(profile.id, distance: depth)
        try await edit(history, editing: profile.id) {
            $0.manifest.setParameters(try parameters(span: 20, wall: 2))
            $0.manifest.features.append(profile)
        }
        try await append(extrusion, to: history)
        let version = try XCTUnwrap(history.current.bodies.first?.version)
        let expectedBindings = try boundExpressions(expressions, to: history.current.package.manifest)
        func verify(_ part: PartEvaluation, span: Double, wall: Double) throws {
            let actual = try XCTUnwrap(part.sketches[profile.id]?.solution)
            let actualLink = try XCTUnwrap(actual.sketch.outlineOffsets.first)
            XCTAssertEqual(actual.status, .fullyConstrained)
            XCTAssertEqual(actual.degreesOfFreedom, 0)
            XCTAssertEqual(actualLink.id, link.id)
            XCTAssertEqual(actualLink.sourceIDs, link.sourceIDs)
            XCTAssertEqual(actualLink.outputIDs, link.outputIDs)
            XCTAssertEqual(actualLink.distance, wall, accuracy: 1e-12)
            XCTAssertEqual(Set(actual.sketch.entities.map(\.id)), Set(offset.draft.entities.map(\.id)))
            XCTAssertEqual(actual.sketch.constraints.map(\.id), source.constraints.map(\.id))
            let innerRadius = radius - wall
            let caps = actual.sketch.entities.filter { outputIDs.contains($0.id) && $0.curve.kind == .arc }
            XCTAssertEqual(caps.count, 2)
            for expected in [origin, origin + Point2(0, span)] {
                let cap = try XCTUnwrap(caps.first { $0.curve.point(.center).map { simd_distance($0, expected) < 1e-8 } ?? false })
                guard case .arc(_, let actualRadius, _, let sweep) = cap.curve else {
                    return XCTFail("The linked cap must remain a circular arc.")
                }
                XCTAssertEqual(actualRadius, innerRadius, accuracy: 1e-9)
                XCTAssertEqual(abs(sweep), .pi, accuracy: 1e-9)
            }
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.version, version)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            let area = 2 * span * wall + .pi * (radius * radius - innerRadius * innerRadius)
            XCTAssertEqual(body.scene.properties.volume, area * depth, accuracy: 1e-7)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == profile.id })
            XCTAssertEqual(record.expressions, expectedBindings)
            guard case .sketch(let stored) = record.parameters else { return XCTFail("Expected a sketch feature.") }
            XCTAssertEqual(stored.draft.outlineOffsets, [actualLink])
            XCTAssertEqual(stored.entities, actual.sketch.entities)
        }
        try verify(history.current, span: 20, wall: 2)
        try await setParameters(try parameters(span: 28, wall: 3), in: history, checkDownstream: true)
        try verify(history.current, span: 28, wall: 3)
        var collapsed = history.current.package
        collapsed.manifest.setParameters(try parameters(span: 28, wall: 5))
        let failed = try await history.prepare(collapsed)
        XCTAssertNil(failed.result.sketches[profile.id])
        XCTAssertTrue(failed.downstreamProblems.contains { $0.id == extrusion.id })
        try verify(history.current, span: 28, wall: 3)
        history.undo()
        try verify(history.current, span: 20, wall: 2)
        history.redo()
        let file = try temporaryFolder().appendingPathComponent("Linked Slot Offset.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try verify(try await history.prepareOpen(NativePackage.open(file)), span: 28, wall: 3)
    }

    func testLinkedOutlineOffsetRetainsIDsOnEditAndCanBecomeIndependent() throws {
        var source = SketchDraft()
        let lines = try source.rectangle(.zero, Point2(30, 20), dimensioned: true), seed = try XCTUnwrap(lines.first)
        let linked = try source.linkedOffsetOutline(from: seed, distance: 2, outward: false)
        let link = try XCTUnwrap(linked.draft.outlineOffsets.first)
        let edited = try linked.draft.editingOutlineOffset(link.id, distance: 3, outward: true)
        let editedLink = try XCTUnwrap(edited.draft.outlineOffsets.first)
        XCTAssertEqual(editedLink.id, link.id)
        XCTAssertEqual(editedLink.sourceIDs, link.sourceIDs)
        XCTAssertEqual(editedLink.outputIDs, link.outputIDs)
        XCTAssertEqual(edited.copiedIDs, linked.copiedIDs)
        let solution = try SketchSolver().solve(edited.draft)
        XCTAssertEqual(solution.status, .fullyConstrained)
        let outputIDs = edited.copiedIDs
        let copied = solution.sketch.entities.filter { outputIDs.contains($0.id) }
        let starts = copied.compactMap { $0.curve.point(.start) }
        for corner in [Point2(-3, -3), Point2(33, -3), Point2(33, 23), Point2(-3, 23)] {
            XCTAssertTrue(starts.contains { simd_distance($0, corner) < 1e-8 }, "Missing miter at \(corner)")
        }
        let generated = try XCTUnwrap(editedLink.outputIDs.first)
        var constrained = solution.sketch
        constrained.constraints.append(SketchConstraint(.horizontal, [.init(generated, .entity)]))
        XCTAssertThrowsError(try SketchSolver().solve(constrained))
        var independent = solution.sketch
        independent.makeOutlineOffsetIndependent(link.id)
        XCTAssertTrue(independent.outlineOffsets.isEmpty)
        XCTAssertEqual(independent.entities.filter { outputIDs.contains($0.id) }, copied)
        let width = try XCTUnwrap(independent.constraints.firstIndex { $0.kind == .length && $0.refs == [.init(seed, .entity)] })
        independent.constraints[width].value = .scalar(31)
        let resized = try SketchSolver().solve(independent)
        XCTAssertTrue(resized.status.accepted)
        XCTAssertEqual(resized.sketch.entities.filter { outputIDs.contains($0.id) }, copied)
        let end = try XCTUnwrap(resized.sketch.point(.init(seed, .end)))
        assertDistance(end, Point2(31, 0), accuracy: 1e-8)
    }

    func testLinkedOutlineOffsetsReplayInDependencyOrder() throws {
        var source = SketchDraft()
        let circle = try source.positionedCircle(center: .zero, radius: 12)
        let firstDraft = try source.linkedOffsetOutline(from: circle, distance: 2, outward: false).draft
        let first = try XCTUnwrap(firstDraft.outlineOffsets.first), firstCircle = try XCTUnwrap(first.outputIDs.first)
        let chain = try firstDraft.linkedOffsetOutline(from: firstCircle, distance: 1, outward: false).draft
        let second = try XCTUnwrap(chain.outlineOffsets.last), secondCircle = try XCTUnwrap(second.outputIDs.first)
        XCTAssertEqual(second.sourceIDs, [firstCircle])
        let edited = try chain.editingOutlineOffset(first.id, distance: 3, outward: false).draft
        let solved = try SketchSolver().solve(edited)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.outlineOffsets.map(\.id), [first.id, second.id])
        XCTAssertEqual(solved.sketch.entities.first { $0.id == firstCircle }?.curve.radius, 9)
        XCTAssertEqual(solved.sketch.entities.first { $0.id == secondCircle }?.curve.radius, 8)
        var reversed = solved.sketch
        reversed.outlineOffsets.reverse()
        XCTAssertThrowsError(try SketchSolver().solve(reversed))
        var detached = solved.sketch
        detached.makeOutlineOffsetIndependent(first.id)
        let sourceRadius = try XCTUnwrap(detached.constraints.firstIndex { $0.kind == .radius })
        detached.constraints[sourceRadius].value = .scalar(13)
        let replayed = try SketchSolver().solve(detached).sketch
        XCTAssertEqual(replayed.outlineOffsets, [second])
        XCTAssertEqual(replayed.entities.first { $0.id == circle }?.curve.radius, 13)
        XCTAssertEqual(replayed.entities.first { $0.id == firstCircle }?.curve.radius, 9)
        XCTAssertEqual(replayed.entities.first { $0.id == secondCircle }?.curve.radius, 8)
    }

    @MainActor func testSketchOffsetCircleKeepsNamedRadiusAndDistanceThroughRecomputeAndReopen() async throws {
        func parameters(radius: Int, offset: Int, x: Int) throws -> [DocumentParameter] {
            try [("base_radius", radius), ("wall_width", offset), ("center_x", x)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        let frame = SketchFrame(.xy)
        for outward in [false, true] {
            let history = makeHistory()
            try await setParameters(try parameters(radius: 10, offset: 2, x: 3), in: history)
            var source = SketchDraft()
            let circle = try source.positionedCircle(center: Point2(3, -5), radius: 10)
            let fixed = try XCTUnwrap(source.constraints.first { $0.kind == .fixPoint })
            let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius })
            let initial: [SketchDimensionField: ParameterFormula] = [.coordinate(fixed.id, 0): try .init("center_x", unit: .mm),
                .scalar(radius.id): try .init("base_radius", unit: .mm)
            ]
            let preview = try source.offsetOutline(from: circle, distance: 2, outward: outward)
            let copy = try XCTUnwrap(preview.copiedIDs.first)
            XCTAssertEqual(preview.sourceIDs, [circle])
            XCTAssertEqual(preview.copiedIDs.count, 1)
            let distance = try ParameterFormula("wall_width", unit: .mm)
            let formulas = try preview.dimensionFormulas(copying: initial, from: source, distance: 2,
                                                        distanceFormula: distance, outward: outward,
                                                        parameters: history.current.package.manifest.parameterValues())
            XCTAssertEqual(formulas.count, 4)
            let copiedRadius = try XCTUnwrap(preview.draft.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == copy })
            let combined = try XCTUnwrap(formulas[.scalar(copiedRadius.id)])
            XCTAssertEqual(try combined.references(), ["base_radius", "wall_width"])
            let sketch = try await add(.sketch(.init(frame: frame, draft: preview.draft)), inputs: [.datum(.xy)],
                                 expressions: formulas.map { .init(field: .sketchDimension($0.key), formula: $0.value) }, to: history)
            try await append(Feature.extrude(sketch.id, distance: 8), to: history)
            let original = try firstBody(in: history)
            func verify(_ result: PartEvaluation, a: Double, b: Double, x: Double) throws {
                let body = try XCTUnwrap(result.bodies.first)
                XCTAssertEqual(body.version, original.version)
                assertSolid(body.scene.properties, volume: .pi * abs(a * a - b * b) * 8, volumeAccuracy: 1e-7)
                let draft = try XCTUnwrap(result.sketches[sketch.id]?.solution.sketch)
                for (id, radius) in [(circle, a), (copy, b)] {
                    let entity = try XCTUnwrap(draft.entities.first { $0.id == id })
                    guard case .circle(let center, let actualRadius) = entity.curve else { return XCTFail("Missing analytic circle.") }
                    XCTAssertEqual(center, Point2(x, -5))
                    XCTAssertEqual(actualRadius, radius, accuracy: 1e-9)
                }
            }
            let oldCopy = outward ? 12.0 : 8.0, newCopy = outward ? 15.0 : 9.0
            try verify(history.current, a: 10, b: oldCopy, x: 3)
            try await setParameters(try parameters(radius: 12, offset: 3, x: 5), in: history)
            try verify(history.current, a: 12, b: newCopy, x: 5)
            history.undo()
            try verify(history.current, a: 10, b: oldCopy, x: 3)
            history.redo()
            let reopened = try await roundTrip(history, named: "Offset Circle Walls.maccad")
            try verify(reopened, a: 12, b: newCopy, x: 5)
        }
    }

    func testSplineTrimKeepsAnalyticPolesAndFindsSmallCircularIntersections() throws {
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(0, 16), control2: Point2(24, 16), end: Point2(24, 0)))
        let line = SketchEntity(.line(Point2(12, 8), Point2(12, 14)))
        let fixed = SketchConstraint(.fixPoint, [SketchRef(spline.id, .control1)], .point(Point2(0, 16)))
        var draft = SketchDraft(entities: [spline, line], constraints: [fixed])
        let original = draft, trim = try draft.previewTrim(spline.id, near: Point2(3.75, 9))
        XCTAssertEqual(trim.releasedConstraints, [fixed])
        XCTAssertThrowsError(try draft.applyTrim(trim))
        XCTAssertEqual(draft, original)
        try draft.applyTrim(trim, releasingConstraints: true)
        let kept = draft.entities[0]
        XCTAssertEqual(kept.id, spline.id)
        XCTAssertEqual(kept.curve.kind, .spline)
        let expectedPoints: [(SketchRef.Role, Point2)] = [(.start, Point2(12, 12)), (.control1, Point2(18, 12)),
            (.control2, Point2(24, 8)), (.end, Point2(24, 0))
        ]
        for (role, expected) in expectedPoints { assertDistance(try XCTUnwrap(kept.curve.point(role)), expected, accuracy: 1e-8) }
        let tangent = SketchEntity(.circle(center: Point2(12, 18), radius: 6))
        let touched = try SketchDraft(entities: [spline, tangent]).previewTrim(spline.id, near: Point2(3.75, 9))
        assertDistance(try XCTUnwrap(touched.removed.point(.end)), Point2(12, 12), accuracy: 1e-8)
        let span = SketchEntity(.spline(start: Point2(-40_000, 0), control1: Point2(-20_000, 0),
                                       control2: Point2(20_000, 0), end: Point2(40_000, 0)))
        let circle = SketchEntity(.circle(center: .zero, radius: 0.001))
        let middle = try SketchDraft(entities: [span, circle]).previewTrim(span.id, near: .zero)
        XCTAssertEqual(try XCTUnwrap(middle.removed.point(.start)).x, -0.001, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(middle.removed.point(.end)).x, 0.001, accuracy: 1e-8)
    }

    func testSplineToSplineTrimPreservesExactPolesAndReviewsConstraints() throws {
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(0, 16),
                                         control2: Point2(24, 16), end: Point2(24, 0)), construction: true)
        let cutter = SketchEntity(.spline(start: Point2(8, 4), control1: Point2(14, 8), control2: Point2(10, 16), end: Point2(16, 20)))
        let start = SketchConstraint(.fixPoint, [.init(spline.id, .start)], .point(.zero))
        let control = SketchConstraint(.fixPoint, [.init(spline.id, .control1)], .point(Point2(0, 16)))
        let end = SketchConstraint(.fixPoint, [.init(spline.id, .end)], .point(Point2(24, 0)))
        var draft = SketchDraft(entities: [spline, cutter], constraints: [start, control, end])
        let original = draft, trim = try draft.previewTrim(spline.id, near: Point2(3.75, 9))
        XCTAssertEqual(trim.releasedConstraints, [start, control])
        XCTAssertThrowsError(try draft.applyTrim(trim))
        XCTAssertEqual(draft, original)
        XCTAssertTrue(try draft.applyTrim(trim, releasingConstraints: true).isEmpty)
        XCTAssertEqual(draft.entities.count, 2)
        XCTAssertEqual(draft.entities[0].id, spline.id)
        XCTAssertTrue(draft.entities[0].construction)
        XCTAssertEqual(draft.entities[1], cutter)
        XCTAssertEqual(draft.constraints, [end])
        // Splitting the symmetric arch at t = 1/2 gives these de Casteljau poles.
        let poles: [(SketchRef.Role, Point2, Point2)] = [(.start, .zero, Point2(12, 12)), (.control1, Point2(0, 8), Point2(18, 12)),
            (.control2, Point2(6, 12), Point2(24, 8)),
            (.end, Point2(12, 12), Point2(24, 0))
        ]
        for (role, removed, kept) in poles {
            assertDistance(try XCTUnwrap(trim.removed.point(role)), removed, accuracy: 1e-7)
            assertDistance(try XCTUnwrap(draft.entities[0].curve.point(role)), kept, accuracy: 1e-7)
        }
    }

    func testSplineToSplineTrimFindsThreeCrossingsWithAReversedTranslatedCutter() throws {
        let origin = Point2(89_000, -91_000)
        func at(_ x: Double, _ y: Double) -> Point2 { origin + Point2(x, y) }
        let curve = SketchEntity(.spline(start: at(0, 0), control1: at(16, 8), control2: at(32, 8), end: at(48, 0)))
        // With both X coordinates linear in t, the height difference is
        // 96 (t - 1/4)(t - 1/2)(t - 3/4). Author the cutter back to front.
        let cutter = SketchEntity(.spline(start: at(48, 9), control1: at(32, -5), control2: at(16, 21), end: at(0, -9)))
        let endpoint = SketchConstraint(.fixPoint, [.init(curve.id, .end)], .point(at(48, 0)))
        let draft = SketchDraft(entities: [curve, cutter], constraints: [endpoint])
        for (cursor, start, end) in [(at(18, 5.625), at(12, 4.5), at(24, 6)), (at(30, 5.625), at(24, 6), at(36, 4.5))] {
            let trim = try draft.previewTrim(curve.id, near: cursor)
            var edited = draft
            try edited.applyTrim(trim)
            XCTAssertEqual(edited.entities.count, 3)
            XCTAssertEqual(edited.entities[0].id, curve.id)
            XCTAssertEqual(edited.entities[2], cutter)
            XCTAssertEqual(edited.constraints, [.init(.fixPoint, [.init(edited.entities[1].id, .end)], .point(at(48, 0)), id: endpoint.id)])
            assertDistance(try XCTUnwrap(trim.removed.point(.start)), start, accuracy: 1e-7)
            assertDistance(try XCTUnwrap(trim.removed.point(.end)), end, accuracy: 1e-7)
            assertDistance(try XCTUnwrap(edited.entities[0].curve.point(.end)), start, accuracy: 1e-7)
            assertDistance(try XCTUnwrap(edited.entities[1].curve.point(.start)), end, accuracy: 1e-7)
        }
    }

    func testSplineToSplineTrimDistinguishesTangencyFromASmallGap() throws {
        let arch = SketchEntity(.spline(start: .zero, control1: Point2(4, 4), control2: Point2(8, 4), end: Point2(12, 0)))
        func cutter(offset: Double) -> SketchEntity {
            SketchEntity(.spline(start: Point2(0, 6 + offset), control1: Point2(4, 2 + offset),
                                 control2: Point2(8, 2 + offset), end: Point2(12, 6 + offset)))
        }
        let cursor = Point2(3, 2.25), touching = SketchDraft(entities: [arch, cutter(offset: 0)])
        let trim = try touching.previewTrim(arch.id, near: cursor)
        assertDistance(try XCTUnwrap(trim.removed.point(.end)), Point2(6, 3), accuracy: 1e-7)
        let separated = SketchDraft(entities: [arch, cutter(offset: 0.000001)])
        XCTAssertThrowsError(try separated.previewTrim(arch.id, near: cursor)) { error in
            XCTAssertEqual(error as? SketchError, .invalid("The curve needs an intersection between its endpoints to trim."))
        }
    }

    func testSplineToSplineTrimKeepsTwoNearbyCrossingsSeparate() throws {
        let origin = Point2(89_000, -91_000)
        func at(_ x: Double, _ y: Double) -> Point2 { origin + Point2(x, y) }
        let arch = SketchEntity(.spline(start: at(0, 0), control1: at(4, 4), control2: at(8, 4), end: at(12, 0)))
        // The stored cutter is a slight inward shift from the tangent curve.
        let shift = -24 * 0.0001 * 0.0001, start = at(0, 6 + shift)
        let cutter = SketchEntity(.spline(start: start, control1: at(4, 2 + shift), control2: at(8, 2 + shift), end: at(12, 6 + shift)))
        let storedShift = start.y - at(0, 6).y, halfWidth = 12 * sqrt(-storedShift / 24)
        let trim = try SketchDraft(entities: [arch, cutter]).previewTrim(arch.id, near: at(6, 3))
        XCTAssertEqual(try XCTUnwrap(trim.removed.point(.start)).x, origin.x + 6 - halfWidth, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(trim.removed.point(.end)).x, origin.x + 6 + halfWidth, accuracy: 1e-7)
    }

    func testSplineToSplineTrimResolvesACrossingWithMatchingTangentsAndCurvature() throws {
        let placements: [(Point2) -> Point2] = [{ $0 }, {
            // These coefficients preserve the exact control-point relationships in binary.
            Point2(80_000 + 3 * $0.x - 4 * $0.y, -85_000 + 4 * $0.x + 3 * $0.y)
        }]
        for place in placements {
            let arch = SketchEntity(.spline(start: place(.zero), control1: place(Point2(4, 4)),
                                           control2: place(Point2(8, 4)), end: place(Point2(12, 0))))
            // Before placement, the height difference is 16 (t - 3/8)^3.
            let cutter = SketchEntity(.spline(start: place(Point2(0, -0.84375)), control1: place(Point2(4, 5.40625)),
                                            control2: place(Point2(8, 1.65625)), end: place(Point2(12, 3.90625))))
            let trim = try SketchDraft(entities: [arch, cutter]).previewTrim(arch.id, near: place(Point2(3, 2.25)))
            assertDistance(try XCTUnwrap(trim.removed.point(.end)), place(Point2(4.5, 2.8125)), accuracy: 1e-7)
        }
    }

    func testSplineToSplineTrimIgnoresSharedEndpointsAndRejectsOverlaps() throws {
        let arch = SketchEntity(.spline(start: .zero, control1: Point2(4, 4), control2: Point2(8, 4), end: Point2(12, 0)))
        let adjoining = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(16, -3), control2: Point2(20, -3), end: Point2(24, 0)))
        let sharedEnd = SketchDraft(entities: [arch, adjoining])
        XCTAssertThrowsError(try sharedEnd.previewTrim(arch.id, near: Point2(3, 2.25))) { error in
            XCTAssertEqual(error as? SketchError, .invalid("The curve needs an intersection between its endpoints to trim."))
        }
        let crossing = SketchEntity(.spline(start: .zero, control1: Point2(4, 0), control2: Point2(8, 4), end: Point2(12, 12)))
        let sharedStart = SketchDraft(entities: [arch, crossing])
        let trim = try sharedStart.previewTrim(arch.id, near: Point2(3, 2.25))
        XCTAssertEqual(trim.removed.point(.start), .zero)
        assertDistance(try XCTUnwrap(trim.removed.point(.end)), Point2(6, 3), accuracy: 1e-7)
        let reversed = SketchEntity(.spline(start: Point2(12, 0), control1: Point2(8, 4), control2: Point2(4, 4), end: .zero))
        let subspan = SketchEntity(.spline(start: Point2(6, 3), control1: Point2(8, 3), control2: Point2(10, 2), end: Point2(12, 0)))
        for overlapping in [reversed, subspan] {
            let draft = SketchDraft(entities: [arch, overlapping])
            XCTAssertThrowsError(try draft.previewTrim(arch.id, near: Point2(3, 2.25))) { error in
                guard case .invalid(let message)? = error as? SketchError else {
                    return XCTFail("Expected a typed overlap diagnosis, got \(error).")
                }
                XCTAssertTrue(message.localizedCaseInsensitiveContains("overlap"), message)
            }
        }
    }

    @MainActor func testSplineToSplineTrimClosesAnEditableLensForExtrusion() async throws {
        let upper = SketchEntity(.spline(start: Point2(-20, 0), control1: Point2(-20.0 / 3, 18),
                                         control2: Point2(20.0 / 3, 18), end: Point2(20, 0)))
        let lower = SketchEntity(.spline(start: Point2(-20, 9), control1: Point2(-20.0 / 3, -1),
                                         control2: Point2(20.0 / 3, -1), end: Point2(20, 9)))
        let fixed = SketchConstraint(.fixPoint, [SketchRef(upper.id, .control1)], .point(Point2(-20.0 / 3, 18)))
        var draft = SketchDraft(entities: [upper, lower], constraints: [fixed])
        let tails = [(upper.id, Point2(18, 2.565)), (upper.id, Point2(-18, 2.565)),
                     (lower.id, Point2(-18, 7.575)), (lower.id, Point2(18, 7.575))]
        let planned = try draft.trimPlan(for: upper.id).preview(near: tails[0].1)
        var changed = draft
        changed.delete(lower.id)
        let before = changed
        XCTAssertThrowsError(try changed.applyTrim(planned, releasingConstraints: true)) { error in
            XCTAssertEqual(error as? SketchError, .invalid("The sketch changed. Choose the span to trim again."))
        }
        XCTAssertEqual(changed, before)
        for (id, tail) in tails {
            let trim = try draft.trimPlan(for: id).preview(near: tail)
            if draft.constraints.contains(fixed) { XCTAssertEqual(trim.releasedConstraints, [fixed]) }
            let joins = try draft.applyTrim(trim, releasingConstraints: true)
            draft.constraints += joins
            draft = try SketchSolver().solve(draft).sketch
        }
        XCTAssertEqual(draft.entities.map(\.id), [upper.id, lower.id])
        XCTAssertEqual(draft.constraints.map(\.kind), [.coincident, .coincident])
        let span = sqrt(4.0 / 7.0), crossingHeight = 81.0 / 14
        for (role, sign) in [(SketchRef.Role.start, -1.0), (.end, 1.0)] {
            let expected = Point2(sign * 20 * span, crossingHeight)
            for entity in draft.entities { assertDistance(try XCTUnwrap(entity.curve.point(role)), expected, accuracy: 1e-7) }
        }
        let history = makeHistory()
        let profile = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(profile.id, distance: 8), to: history)
        let body = try firstBody(in: history)
        // Integrating the difference of the two quadratic heights gives 8 * span.
        let volume = 40 * 8 * 8 * span
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-6)
        let reopened = try await roundTrip(history, named: "Trimmed Spline Lens.maccad")
        XCTAssertEqual(reopened.bodies.first?.version, body.version)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, volume, accuracy: 1e-6)
    }

    func testTrimDistinguishesAnOffsetTangentFromANearbySecant() throws {
        let center = Point2(-22_520, 25_982), radius = 10_000.0
        let circle = SketchEntity(.circle(center: center, radius: radius))
        let a = Point2(-1_688, 22_858), b = Point2(-47_944, 57_550), tangent = SketchEntity(.line(a, b))
        let contact = Point2(-16_520, 33_982), farSide = center - Point2(radius, 0)
        let exact = SketchDraft(entities: [circle, tangent])
        XCTAssertThrowsError(try exact.previewTrim(circle.id, near: farSide))
        let tangentSpan = try exact.previewTrim(tangent.id, near: a), cut = try XCTUnwrap(tangentSpan.removed.point(.end))
        assertDistance(cut, contact, accuracy: 1e-9)
        let shift = Point2(0, 1.0 / 134_217_728), outside = SketchEntity(.line(a + shift, b + shift))
        XCTAssertThrowsError(try SketchDraft(entities: [circle, outside]).previewTrim(circle.id, near: farSide))
        let gap = shift.y * 0.8, chord = 2 * sqrt(gap * (2 * radius - gap))
        for curve in [Curve.line(a - shift, b - shift), .line(b - shift, a - shift)] {
            var crossing = SketchDraft(entities: [circle, SketchEntity(curve)])
            let trim = try crossing.previewTrim(circle.id, near: farSide)
            try crossing.applyTrim(trim)
            let span = crossing.entities[0].curve
            XCTAssertEqual(span.radius, radius)
            let start = try XCTUnwrap(span.point(.start)), end = try XCTUnwrap(span.point(.end))
            XCTAssertEqual(simd_distance(start, end), chord, accuracy: SketchSolver.linearTolerance)
        }
    }

    @MainActor func testTrimAnOverhangJoinsTheCornerAndExtrudesTheClosedProfile() async throws {
        let bottom = SketchEntity(.line(.zero, Point2(70, 0))), right = SketchEntity(.line(Point2(60, 0), Point2(60, 40)))
        let top = SketchEntity(.line(Point2(60, 40), Point2(0, 40))), left = SketchEntity(.line(Point2(0, 40), .zero))
        let alignment = SketchConstraint(.horizontal, [.init(bottom.id, .entity)])
        let length = SketchConstraint(.length, [.init(bottom.id, .entity)], .scalar(70))
        let draft = SketchDraft(entities: [bottom, right, top, left], constraints: [alignment, length])
        let folder = try temporaryFolder(), document = try makeDocument(recoveryRoot: folder)
        let session = document.showSketch(draft: draft), trim = try draft.previewTrim(bottom.id, near: Point2(66, 0))
        document.trimSketch(trim, releasingConstraints: false)
        try await waitUntil(iterations: 100) { document.error != nil }
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertNotNil(document.error)
        document.trimSketch(trim, releasingConstraints: true)
        await document.finishSketchAndWait()
        let solved = try XCTUnwrap(document.part.sketches[session.id]?.solution.sketch, document.error ?? "")
        XCTAssertEqual(solved.entities.first?.id, bottom.id)
        XCTAssertEqual(solved.entities.first?.curve, .line(.zero, Point2(60, 0)))
        XCTAssertFalse(solved.constraints.contains(length))
        XCTAssertTrue(solved.constraints.contains(alignment))
        XCTAssertEqual(solved.constraints.first(where: { $0.kind == .coincident })?.refs, [.init(bottom.id, .end), .init(right.id, .start)])
        document.beginCommand(.extrude)
        await document.applyAndWait()
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 19_200, accuracy: 1e-6)
        let file = folder.appendingPathComponent("Trimmed Plate.maccad")
        await document.saveAndAssert(to: file)
        let reopened = try await openDocument(at: file, recoveryRoot: folder, assertNoError: false)
        XCTAssertEqual(reopened.part.sketches[session.id]?.solution.sketch, solved)
        XCTAssertEqual(try firstBody(in: reopened.part).scene.properties.volume, 19_200, accuracy: 1e-6)
    }

    func testTangentAndConcentricConstraintsPreserveTheirAnalyticGeometry() throws {
        let solver = SketchSolver(), baseline = SketchEntity(.line(Point2(-10, 0), Point2(10, 0)), construction: true)
        let hub = SketchEntity(.circle(center: Point2(0, 1), radius: 6), construction: true)
        let circle = SketchEntity(.circle(center: Point2(7, -1), radius: 2))
        let line = SketchRef(baseline.id, .entity), circleRef = SketchRef(circle.id, .entity)
        let hubRef = SketchRef(hub.id, .entity), circleCenter = SketchRef(circle.id, .center)
        let lineConstraints = [SketchConstraint(.fixPoint, [SketchRef(baseline.id, .start)], .point(Point2(-10, 0))),
            SketchConstraint(.fixPoint, [SketchRef(baseline.id, .end)], .point(Point2(10, 0))),
            SketchConstraint(.radius, [circleRef], .scalar(2))
        ]
        let tangent = try solver.solve(SketchDraft(entities: [baseline, circle], constraints: lineConstraints + [
            SketchConstraint(.tangent, [circleRef, line])
        ]))
        XCTAssertEqual(tangent.degreesOfFreedom, 1)
        let start = try XCTUnwrap(tangent.sketch.point(SketchRef(baseline.id, .start)))
        let end = try XCTUnwrap(tangent.sketch.point(SketchRef(baseline.id, .end))), direction = simd_normalize(end - start)
        let offset = try XCTUnwrap(tangent.sketch.point(circleCenter)) - start
        let radius = try XCTUnwrap(tangent.sketch.entities.last?.curve.radius)
        XCTAssertEqual(direction.x * offset.y - direction.y * offset.x, -radius, accuracy: 1e-5)
        XCTAssertLessThanOrEqual(tangent.linearResidual, SketchSolver.linearTolerance)
        let hubConstraints = [SketchConstraint(.concentric, [hubRef, .origin]), SketchConstraint(.radius, [hubRef], .scalar(6)),
            SketchConstraint(.radius, [circleRef], .scalar(2))
        ]
        for (kind, spacing) in [(SketchConstraint.Kind.tangent, 8.0), (.tangentInside, 4.0)] {
            let solution = try solver.solve(SketchDraft(entities: [hub, circle], constraints: hubConstraints + [
                SketchConstraint(kind, [hubRef, circleRef])
            ]))
            XCTAssertEqual(solution.degreesOfFreedom, 1)
            XCTAssertEqual(simd_length(try XCTUnwrap(solution.sketch.point(circleCenter))), spacing, accuracy: 1e-5)
        }
        let concentric = try solver.solve(SketchDraft(entities: [hub, circle], constraints: hubConstraints + [
            SketchConstraint(.concentric, [hubRef, circleCenter])
        ]))
        XCTAssertEqual(concentric.degreesOfFreedom, 0)
        XCTAssertLessThanOrEqual(simd_length(try XCTUnwrap(concentric.sketch.point(circleCenter))), 1e-5)
    }

    func testDrivingRadiusKeepsAClosedProfileAtTheSupportedLimits() throws {
        for start in [0.0, .pi] { for sweep in [Double.pi, -.pi] { try checkDrivingRadiusRoundTrip(start: start, sweep: sweep) } }
    }

    private func checkDrivingRadiusRoundTrip(start: Double, sweep: Double) throws {
        let initialRadius = 0.001001
        let arc = SketchEntity(.arc(center: .zero, radius: initialRadius, startAngle: start, sweep: sweep))
        let arcStart = SketchRef(arc.id, .start), arcEnd = SketchRef(arc.id, .end)
        let chord = SketchEntity(.line(try XCTUnwrap(arc.curve.point(.end)), try XCTUnwrap(arc.curve.point(.start))))
        let chordStart = SketchRef(chord.id, .start), chordEnd = SketchRef(chord.id, .end), guideCenter = Point2(10, 2)
        let guide = SketchEntity(.circle(center: guideCenter, radius: initialRadius), construction: true)
        let radius = SketchConstraint(.radius, [.init(arc.id, .entity)], .scalar(initialRadius))
        let draft = SketchDraft(entities: [arc, chord, guide], constraints: [radius,
            .init(.fixPoint, [.init(arc.id, .center)], .point(.zero)),
            .init(.horizontal, [.init(chord.id, .entity)]),
            .init(.coincident, [arcEnd, chordStart]),
            .init(.coincident, [arcStart, chordEnd]),
            .init(.equalRadius, [.init(arc.id, .entity), .init(guide.id, .entity)]),
            .init(.fixPoint, [.init(guide.id, .center)], .point(guideCenter))
        ])
        let solver = SketchSolver()
        var current = try solver.solve(draft)
        let limit = SketchCoordinateSpace.worldLimit
        for target in [limit, 0.001, limit, 0.001] {
            XCTAssertEqual(current.status, .underconstrained)
            var edited = current.sketch
            edited.constraints[0].value = .scalar(target)
            let solved = try solver.solve(edited)
            XCTAssertEqual(solved.status, .underconstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 1)
            XCTAssertEqual(solved.sketch.constraints, edited.constraints)
            XCTAssertEqual(solved.sketch.entities[0].curve.radius, target)
            XCTAssertEqual(solved.sketch.entities[2].curve.radius, target)
            guard case .arc(let center, _, _, let solvedSweep) = solved.sketch.entities[0].curve else {
                return XCTFail("Expected the resized semicircle.")
            }
            XCTAssertEqual(simd_length(center), 0, accuracy: SketchSolver.linearTolerance)
            XCTAssertEqual(solvedSweep, sweep, accuracy: SketchSolver.angularTolerance)
            let solvedGuideCenter = try XCTUnwrap(solved.sketch.point(.init(guide.id, .center)))
            assertDistance(solvedGuideCenter, guideCenter, accuracy: SketchSolver.linearTolerance)
            for (first, second) in [(arcEnd, chordStart), (arcStart, chordEnd)] {
                let a = try XCTUnwrap(solved.sketch.point(first)), b = try XCTUnwrap(solved.sketch.point(second))
                XCTAssertLessThanOrEqual(simd_distance(a, b), SketchSolver.linearTolerance)
                XCTAssertTrue(SketchCoordinateSpace.datum.contains(b))
            }
            var reopened = solved.sketch
            let encoded = try JSONEncoder().encode(solved.sketch.entities)
            reopened.entities = try JSONDecoder().decode([SketchEntity].self, from: encoded)
            current = try solver.solve(reopened)
        }
        XCTAssertEqual(current.status, .underconstrained)
        var unsupported = current.sketch
        unsupported.constraints[0].value = .scalar(limit.nextUp)
        XCTAssertThrowsError(try solver.solve(unsupported))
    }

    func testInternalTangencyAcceptsCloseDistinctRadiiAndPreservesDirection() throws {
        let solver = SketchSolver(), center = Point2(90_000, 200)
        let guide = SketchEntity(.circle(center: center, radius: 10), construction: true), start = center + Point2(0.1, 0)
        let profiles: [(Curve, Int)] = [(.circle(center: start, radius: 9.9), 1),
                                         (.arc(center: start, radius: 9.9, startAngle: .pi, sweep: -.pi), 3)]
        for (curve, expectedDOF) in profiles {
            let profile = SketchEntity(curve)
            let guideRef = SketchRef(guide.id, .entity), profileRef = SketchRef(profile.id, .entity)
            let guideCenter = SketchRef(guide.id, .center), profileCenter = SketchRef(profile.id, .center)
            let tangent = SketchConstraint(.tangentInside, [guideRef, profileRef])
            let radius = SketchConstraint(.radius, [profileRef], .scalar(9.9))
            let initial = SketchDraft(entities: [guide, profile], constraints: [
                .init(.fixPoint, [guideCenter], .point(center)), .init(.radius, [guideRef], .scalar(10)), radius, tangent
            ])
            var solved = try solver.solve(initial)
            for next in [9.999991, 9.999999, 10.000001, 10.000000001] {
                var edited = solved.sketch
                edited.constraints[2].value = .scalar(next)
                solved = try solver.solve(edited)
                XCTAssertEqual(solved.status, .underconstrained)
                XCTAssertEqual(solved.degreesOfFreedom, expectedDOF)
                XCTAssertEqual(solved.sketch.constraints, edited.constraints)
                XCTAssertEqual(try XCTUnwrap(solved.sketch.entities[0].curve.radius), 10, accuracy: 1e-12)
                XCTAssertEqual(try XCTUnwrap(solved.sketch.entities[1].curve.radius), next, accuracy: 1e-12)
                let separation = try XCTUnwrap(solved.sketch.point(profileCenter)) - XCTUnwrap(solved.sketch.point(guideCenter))
                XCTAssertGreaterThan(separation.x, 0)
                XCTAssertEqual(separation.y, 0, accuracy: 1e-12)
                XCTAssertEqual(simd_length(separation), abs(10 - next), accuracy: 4e-11)
            }
            var menuDraft = solved.sketch
            menuDraft.constraints.removeLast()
            XCTAssertTrue(menuDraft.constraintChoices(for: [guideRef, profileRef]).contains { $0.kind == .tangentInside })
            var equalRadii = solved.sketch
            equalRadii.constraints[2].value = .scalar(10)
            XCTAssertThrowsError(try solver.solve(equalRadii))
            var sameCenter = solved.sketch
            sameCenter.constraints += [.init(.concentric, [guideRef, profileRef])]
            XCTAssertThrowsError(try solver.solve(sameCenter))
            var equalRadiusRelation = solved.sketch
            equalRadiusRelation.constraints.remove(at: 2)
            equalRadiusRelation.constraints += [.init(.equalRadius, [guideRef, profileRef])]
            XCTAssertThrowsError(try solver.solve(equalRadiusRelation))
        }
    }

    func testInternalTangencyCanChangeEnclosingCurveWhenAnArcRadiusIsFixedByItsPoints() throws {
        let solver = SketchSolver()
        for anchor in [Point2.zero, Point2(90_000, -10_000)] {
            let guide = SketchEntity(.arc(center: anchor, radius: 5, startAngle: 0, sweep: .pi / 2), construction: true)
            let circle = SketchEntity(.circle(center: anchor + Point2(5, 0), radius: 10))
            let guideRef = SketchRef(guide.id, .entity), circleRef = SketchRef(circle.id, .entity)
            let guideCenter = SketchRef(guide.id, .center), circleCenter = SketchRef(circle.id, .center)
            let endpoint: SketchRef.Role = anchor == .zero ? .start : .end
            let guidePoint = try XCTUnwrap(guide.curve.point(endpoint))
            let centerPin: SketchConstraint = anchor == .zero ? .init(.concentric, [guideRef, .origin])
                : .init(.fixPoint, [guideCenter], .point(anchor))
            let pair = anchor == .zero ? [guideRef, circleRef] : [circleRef, guideRef]
            let draft = SketchDraft(entities: [guide, circle], constraints: [
                centerPin, .init(.fixPoint, [.init(guide.id, endpoint)], .point(guidePoint)),
                .init(.radius, [circleRef], .scalar(10)), .init(.tangentInside, pair)
            ])
            var solved = try solver.solve(draft)
            XCTAssertEqual(solved.status, .underconstrained)
            for target in [8.0, 2.0, 3.0, 10.0] {
                var edited = solved.sketch
                edited.constraints[2].value = .scalar(target)
                solved = try solver.solve(edited)
                XCTAssertEqual(solved.status, .underconstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 2)
                XCTAssertEqual(solved.sketch.constraints, edited.constraints)
                XCTAssertEqual(solved.sketch.entities[1].curve.radius, target)
                XCTAssertEqual(try XCTUnwrap(solved.sketch.entities[0].curve.radius), 5, accuracy: 1e-8)
                let center = try XCTUnwrap(solved.sketch.point(guideCenter))
                let point = try XCTUnwrap(solved.sketch.point(.init(guide.id, endpoint)))
                assertDistance(center, anchor, accuracy: 1e-8)
                assertDistance(point, guidePoint, accuracy: 1e-8)
                let separation = try XCTUnwrap(solved.sketch.point(circleCenter)) - center
                assertXY(separation, abs(target - 5), 0, accuracy: 1e-8)
            }
            var coincidentSupports = solved.sketch
            coincidentSupports.constraints[2].value = .scalar(5)
            XCTAssertThrowsError(try solver.solve(coincidentSupports))
        }
    }

    func testInternalTangencyFromEqualSizeCurvesKeepsOrChangesTheEnclosingBranchAfterCenterEdits() throws {
        let solver = SketchSolver(), guide = SketchEntity(.circle(center: .zero, radius: 5), construction: true)
        let guideRef = SketchRef(guide.id, .entity), initialCenter = Point2(2, 0)
        let curves: [(Curve, Int)] = [(.circle(center: initialCenter, radius: 5), 0),
            (.arc(center: initialCenter, radius: 5, startAngle: .pi, sweep: -.pi), 2)
        ]
        for (curve, remainingFreedom) in curves {
            let profile = SketchEntity(curve), profileRef = SketchRef(profile.id, .entity)
            let center = SketchRef(profile.id, .center)
            var draft = SketchDraft(entities: [guide, profile], constraints: [.init(.concentric, [guideRef, .origin]),
                .init(.radius, [guideRef], .scalar(5)),
                .init(.fixPoint, [center], .point(initialCenter))
            ])
            let choice = try XCTUnwrap(draft.constraintChoices(for: [guideRef, profileRef]).first { $0.kind == .tangentInside })
            draft.constraints.append(.init(choice.kind, choice.references))
            // Keep the guide on the outside while possible, then keep the new
            // enclosure when both orientations are feasible again.
            for (x, radius) in [(2.0, 3.0), (3.0, 2.0), (8.0, 13.0), (3.0, 8.0)] {
                draft.constraints[2].value = .point(Point2(x, 0))
                let solved = try solver.solve(draft)
                XCTAssertEqual(solved.degreesOfFreedom, remainingFreedom)
                XCTAssertEqual(solved.sketch.constraints, draft.constraints)
                XCTAssertEqual(try XCTUnwrap(solved.sketch.entities[1].curve.radius), radius, accuracy: 1e-8)
                let location = try XCTUnwrap(solved.sketch.point(center))
                assertDistance(location, Point2(x, 0), accuracy: 1e-8)
                XCTAssertLessThanOrEqual(solved.linearResidual, SketchSolver.linearTolerance)
                draft = solved.sketch
            }
            draft.constraints[2].value = .point(.zero)
            XCTAssertThrowsError(try solver.solve(draft))
        }
    }

    func testLineTangencyKeepsThePriorSideAndCanCrossWhenAnEditRequiresIt() throws {
        let solver = SketchSolver(), baseline = SketchEntity(.line(.zero, Point2(60, 0)), construction: true)
        let line = SketchRef(baseline.id, .entity)
        let pins = [SketchConstraint(.fixPoint, [.init(baseline.id, .start)], .point(.zero)),
            SketchConstraint(.fixPoint, [.init(baseline.id, .end)], .point(Point2(60, 0)))
        ]
        let initialCenter = Point2(30, 5)
        let curves: [Curve] = [.circle(center: initialCenter, radius: 5),
                               .arc(center: initialCenter, radius: 5, startAngle: .pi, sweep: -.pi)]
        for curve in curves {
            let entity = SketchEntity(curve), round = SketchRef(entity.id, .entity)
            let center = SketchRef(entity.id, .center), tangent = SketchConstraint(.tangent, [round, line])
            let fixedCenter = SketchConstraint(.fixPoint, [center], .point(initialCenter))
            let input = SketchDraft(entities: [baseline, entity], constraints: pins + [tangent, fixedCenter])
            let initial = try solver.solve(input)
            var edited = initial.sketch
            edited.constraints[3].value = .point(Point2(30, 8))
            let sameSide = try solver.solve(edited)
            XCTAssertEqual(sameSide.status, curve.kind == .arc ? .underconstrained : .fullyConstrained)
            XCTAssertEqual(try XCTUnwrap(sameSide.sketch.point(center)).y, 8, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(sameSide.sketch.entities.last?.curve.radius), 8, accuracy: 1e-6)
            edited = sameSide.sketch
            edited.constraints[3].value = .point(Point2(30, -8))
            let crossed = try solver.solve(edited)
            XCTAssertEqual(crossed.status, sameSide.status)
            XCTAssertEqual(crossed.sketch.constraints, edited.constraints)
            XCTAssertEqual(try XCTUnwrap(crossed.sketch.point(center)).y, -8, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(crossed.sketch.entities.last?.curve.radius), 8, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(crossed.linearResidual, SketchSolver.linearTolerance)
            if case .arc(_, _, let start, let sweep) = crossed.sketch.entities.last?.curve {
                XCTAssertEqual(start, .pi, accuracy: 1e-10)
                XCTAssertEqual(sweep, -.pi, accuracy: 1e-10)
            }
            var impossible = crossed.sketch
            impossible.constraints[3].value = .point(Point2(30, 0))
            let rejected = try solver.solve(impossible)
            XCTAssertFalse(rejected.status.accepted)
            XCTAssertEqual(rejected.sketch.entities, crossed.sketch.entities)
            let radius = SketchConstraint(.radius, [round], .scalar(5))
            let draggable = SketchDraft(entities: [baseline, entity], constraints: pins + [tangent, radius])
            let dragged = try solver.solve(draggable, drag: .init(center, to: Point2(35, -5)))
            XCTAssertTrue(dragged.status.accepted)
            let draggedCenter = try XCTUnwrap(dragged.sketch.point(center))
            assertXY(draggedCenter, 35, -5, accuracy: 1e-6)
            XCTAssertEqual(dragged.sketch.constraints, draggable.constraints)
            let badDrag = try solver.solve(dragged.sketch, drag: .init(center, to: Point2(35, -3)))
            XCTAssertFalse(badDrag.status.accepted)
            XCTAssertEqual(badDrag.sketch, dragged.sketch)
        }
    }

    func testConstraintChoicesFollowSelectionAndNormalizeDuplicateReferences() throws {
        let line = SketchEntity(.line(.zero, Point2(10, 0))), vertical = SketchEntity(.line(Point2(10, 0), Point2(10, 4)))
        let circle = SketchEntity(.circle(center: Point2(3, 3), radius: 5))
        let arc = SketchEntity(.arc(center: Point2(9, 4), radius: 5, startAngle: 0, sweep: .pi))
        var sketch = SketchDraft(entities: [line, vertical, circle, arc])
        let straight = SketchRef(line.id, .entity), upright = SketchRef(vertical.id, .entity)
        let round = SketchRef(circle.id, .entity), roundArc = SketchRef(arc.id, .entity)
        let center = SketchRef(circle.id, .center), end = SketchRef(arc.id, .end)
        let unary = sketch.constraintChoices(for: [straight])
        XCTAssertEqual(Set(unary.map(\.kind)), [.horizontal, .vertical, .length, .fixPoint])
        XCTAssertEqual(unary.first { $0.kind == .length }?.currentValue, .scalar(10))
        XCTAssertEqual(unary.first { $0.kind == .fixPoint }?.currentValue, .point(Point2(5, 0)))
        XCTAssertEqual(sketch.constraintChoices(for: [round]).map(\.kind), [.radius])
        XCTAssertEqual(sketch.constraintChoices(for: [round, straight]).map(\.kind), [.tangent])
        XCTAssertEqual(Set(sketch.constraintChoices(for: [roundArc, round]).map(\.kind)),
                       [.equalRadius, .concentric, .tangent, .tangentInside])
        XCTAssertEqual(sketch.constraintChoices(for: [straight, end]).first { $0.kind == .midpoint }?.references, [end, straight])
        XCTAssertEqual(sketch.constraintChoices(for: [center]).first?.currentValue, .point(Point2(3, 3)))
        XCTAssertTrue(sketch.constraintChoices(for: [.origin]).isEmpty)
        XCTAssertTrue(sketch.constraintChoices(for: [straight, straight]).isEmpty)
        let reverseAngle = sketch.constraintChoices(for: [upright, straight]).first { $0.kind == .angle }
        XCTAssertEqual(reverseAngle?.references, [upright, straight])
        XCTAssertEqual(reverseAngle?.currentValue, .scalar(3 * .pi / 2))
        sketch.constraints = [.init(.concentric, [round, roundArc]), .init(.angle, [straight, upright], .scalar(.pi / 2)),
                              .init(.fixPoint, [straight], .point(Point2(5, 0)))]
        XCTAssertFalse(sketch.constraintChoices(for: [.init(arc.id, .center), center]).contains { $0.kind == .concentric })
        XCTAssertFalse(sketch.constraintChoices(for: [upright, straight]).contains { $0.kind == .angle })
        XCTAssertFalse(sketch.constraintChoices(for: [straight]).contains { $0.kind == .fixPoint })
    }

    func testPointOnCurveChoicesNormalizeReferencesAndHideDuplicates() throws {
        let line = SketchEntity(.line(.zero, Point2(10, 0)))
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi / 2))
        let circle = SketchEntity(.circle(center: Point2(5, 2), radius: 1))
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(3, 3), control2: Point2(7, 3), end: Point2(10, 0)))
        let draft = SketchDraft(entities: [line, arc, circle, spline])
        for entity in [line, arc, circle] {
            let support = SketchRef(entity.id, .entity)
            let point = entity.id == circle.id ? SketchRef(line.id, .start) : SketchRef(circle.id, .center)
            for reference in [point, .origin] {
                let refs = [reference, support]
                for selection in [refs, Array(refs.reversed())] {
                    let choice = try XCTUnwrap(draft.constraintChoices(for: selection).first { $0.kind == .pointOnCurve })
                    XCTAssertEqual(choice.references, refs)
                    XCTAssertNil(choice.currentValue)
                }
                var constrained = draft
                constrained.constraints.append(.init(.pointOnCurve, refs))
                for selection in [refs, Array(refs.reversed())] {
                    XCTAssertFalse(constrained.constraintChoices(for: selection).contains { $0.kind == .pointOnCurve })
                }
            }
        }
        let circlePoint = SketchRef(circle.id, .center)
        for unsupported in [SketchRef(circle.id, .entity), SketchRef(spline.id, .entity), SketchRef(line.id, .start)] {
            XCTAssertFalse(draft.constraintChoices(for: [circlePoint, unsupported]).contains { $0.kind == .pointOnCurve })
        }
    }

    func testProjectedSketchDimensionChoicesUseSelectionOrderAndRejectDuplicateAxes() throws {
        let line = SketchEntity(.line(Point2(6, 2), Point2(-3, 9)))
        let start = SketchRef(line.id, .start), end = SketchRef(line.id, .end), entity = SketchRef(line.id, .entity)
        let draft = SketchDraft(entities: [line])
        let axes: [(SketchConstraint.Kind, SketchConstraint.Kind, Double, Double)] = [
            (.horizontalDistance, .verticalAlignment, -9, 6),
            (.verticalDistance, .horizontalAlignment, 7, 2)
        ]
        for (dimension, alignment, delta, originDelta) in axes {
            for (refs, value) in [([start, end], delta), ([end, start], -delta), ([.origin, start], originDelta)] {
                let choice = try XCTUnwrap(draft.constraintChoices(for: refs).first { $0.kind == dimension })
                XCTAssertEqual(choice.references, refs)
                XCTAssertEqual(choice.currentValue, .scalar(value))
            }
            let dimensioned = SketchDraft(entities: [line], constraints: [.init(dimension, [start, end], .scalar(delta))])
            let other = dimension == .horizontalDistance ? SketchConstraint.Kind.verticalDistance : .horizontalDistance
            for refs in [[start, end], [end, start]] {
                let choices = dimensioned.constraintChoices(for: refs).map(\.kind)
                XCTAssertFalse(choices.contains(dimension))
                XCTAssertFalse(choices.contains(alignment))
                XCTAssertTrue(choices.contains(other))
            }
            let aligned = SketchDraft(entities: [line], constraints: [.init(alignment, [start, end])])
            XCTAssertFalse(aligned.constraintChoices(for: [end, start]).contains { $0.kind == dimension })
            XCTAssertFalse(draft.constraintChoices(for: [start, entity]).contains { $0.kind == dimension })
            XCTAssertFalse(draft.constraintChoices(for: [start, start]).contains { $0.kind == dimension })
            let invalid = SketchConstraint(dimension, [start, entity], .scalar(1))
            XCTAssertThrowsError(try JSONDecoder().decode(SketchConstraint.self, from: JSONEncoder().encode(invalid)))
        }
    }

    func testProjectedSketchDimensionsDriveOneCoordinateAndAcceptExactZero() throws {
        let circle = SketchEntity(.circle(center: Point2(-8, 4), radius: 2))
        let center = SketchRef(circle.id, .center), curve = SketchRef(circle.id, .entity)
        let solver = SketchSolver(), tolerance = SketchSolver.linearTolerance
        var draft = SketchDraft(entities: [circle], constraints: [
            .init(.radius, [curve], .scalar(2)),
            .init(.horizontalDistance, [.origin, center], .scalar(0))
        ])
        let horizontal = try solver.solve(draft)
        XCTAssertEqual(horizontal.status, .underconstrained)
        XCTAssertEqual(horizontal.degreesOfFreedom, 1)
        assertXY(try XCTUnwrap(horizontal.sketch.point(center)), 0, 4, accuracy: tolerance)
        let dragged = try solver.solve(horizontal.sketch, drag: .init(center, to: Point2(0, -3)))
        XCTAssertTrue(dragged.status.accepted)
        assertXY(try XCTUnwrap(dragged.sketch.point(center)), 0, -3, accuracy: tolerance)
        let conflict = try solver.solve(dragged.sketch, drag: .init(center, to: Point2(1, -3)))
        XCTAssertFalse(conflict.status.accepted)
        XCTAssertEqual(conflict.sketch, dragged.sketch)

        draft = dragged.sketch
        draft.constraints.append(.init(.verticalDistance, [center, .origin], .scalar(2)))
        let both = try solver.solve(draft)
        XCTAssertEqual(both.status, .fullyConstrained)
        XCTAssertEqual(both.degreesOfFreedom, 0)
        assertXY(try XCTUnwrap(both.sketch.point(center)), 0, -2, accuracy: tolerance)
        draft.constraints[2].value = .scalar(-200_000.001)
        XCTAssertThrowsError(try solver.solve(draft))
    }

    func testProjectedSketchDimensionsCanEditAnArcEndpointAtItsXExtremum() throws {
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: .pi / 2))
        let start = SketchRef(arc.id, .start), center = SketchRef(arc.id, .center)
        let offset = SketchConstraint(.horizontalDistance, [.origin, start], .scalar(10))
        let fixed: [SketchConstraint] = [.init(.fixPoint, [center], .point(.zero)),
                                         .init(.radius, [.init(arc.id, .entity)], .scalar(10))]
        let solver = SketchSolver(), tolerance = SketchSolver.linearTolerance
        let extreme = try solver.solve(.init(entities: [arc], constraints: fixed + [offset]))
        XCTAssertEqual(extreme.status, .underconstrained)
        XCTAssertEqual(extreme.degreesOfFreedom, 1)
        assertXY(try XCTUnwrap(extreme.sketch.point(start)), 10, 0, accuracy: tolerance)

        var edit = extreme.sketch
        edit.constraints[2].value = .scalar(8)
        let moved = try solver.solve(edit)
        XCTAssertEqual(moved.status, .underconstrained)
        XCTAssertEqual(moved.degreesOfFreedom, 1)
        let endpoint = try XCTUnwrap(moved.sketch.point(start))
        XCTAssertEqual(endpoint.x, 8, accuracy: tolerance)
        XCTAssertEqual(abs(endpoint.y), 6, accuracy: tolerance)
        guard case .arc(let solvedCenter, let radius, _, let sweep) = moved.sketch.entities[0].curve else {
            return XCTFail("The driving dimension must preserve the analytic arc.")
        }
        assertXY(solvedCenter, 0, 0, accuracy: tolerance)
        XCTAssertEqual(radius, 10, accuracy: tolerance)
        XCTAssertGreaterThan(sweep, 0)

        let vertical = SketchConstraint(.verticalDistance, [.origin, start], .scalar(endpoint.y))
        edit = moved.sketch
        edit.constraints[2] = vertical
        let signed = try solver.solve(edit)
        XCTAssertEqual(signed.status, .underconstrained)
        edit = signed.sketch
        edit.constraints[2].value = .scalar(endpoint.y.sign == .minus ? -8 : 8)
        let movedAgain = try solver.solve(edit)
        XCTAssertEqual(movedAgain.status, .underconstrained)
        let next = try XCTUnwrap(movedAgain.sketch.point(start))
        assertXY(next, 6, endpoint.y.sign == .minus ? -8 : 8, accuracy: tolerance)

        edit = movedAgain.sketch
        edit.constraints[2].value = .scalar(11)
        XCTAssertFalse(try solver.solve(edit).status.accepted)
    }

    func testProjectedSketchDimensionsPreserveNamedFormulasAcrossTransforms() throws {
        let circle = SketchEntity(.circle(center: Point2(-6, 8), radius: 2))
        let vertical = SketchEntity(.line(Point2(0, -15), Point2(0, 15)), construction: true)
        let diagonal = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        let oblique = SketchEntity(.line(.zero, Point2(10, 4)), construction: true)
        let center = SketchRef(circle.id, .center)
        let x = SketchConstraint(.horizontalDistance, [.origin, center], .scalar(-6))
        let y = SketchConstraint(.verticalDistance, [.origin, center], .scalar(8))
        let draft = SketchDraft(entities: [circle, vertical, diagonal, oblique], constraints: [x, y])
        let xField = SketchDimensionField.scalar(x.id), yField = SketchDimensionField.scalar(y.id)
        let formulas: [SketchDimensionField: ParameterFormula] = [xField: try .init("offset_x", unit: .mm),
                                                                 yField: try .init("offset_y", unit: .mm)]
        let parameters = ["offset_x": ParameterValue(kind: .length, value: -6), "offset_y": .init(kind: .length, value: 8)]
        let rotated = try draft.rotating([circle.id], by: .pi / 2, around: .zero)
        XCTAssertEqual(rotated.draft.constraints, [
            .init(.verticalDistance, [.origin, center], .scalar(-6), id: x.id),
            .init(.horizontalDistance, [center, .origin], .scalar(8), id: y.id)
        ])
        XCTAssertEqual(try rotated.transportingRotationFormulas(formulas, from: draft, parameters: parameters), formulas)
        XCTAssertTrue(try SketchSolver().solve(rotated.draft).status.accepted)

        for (axis, xKind, yKind, reverseX) in [(vertical, SketchConstraint.Kind.horizontalDistance, SketchConstraint.Kind.verticalDistance, true),
                                               (diagonal, .verticalDistance, .horizontalDistance, false)] {
            let mirror = try draft.mirror([circle.id], across: axis.id)
            let reflected = SketchRef(try XCTUnwrap(mirror.entityIDs[circle.id]), .center)
            let remappedX = try XCTUnwrap(mirror.constraintIDs[x.id]), remappedY = try XCTUnwrap(mirror.constraintIDs[y.id])
            XCTAssertEqual(mirror.draft.constraints.first { $0.id == remappedX },
                           .init(xKind, reverseX ? [reflected, .origin] : [.origin, reflected], .scalar(-6), id: remappedX))
            XCTAssertEqual(mirror.draft.constraints.first { $0.id == remappedY },
                           .init(yKind, [.origin, reflected], .scalar(8), id: remappedY))
            let copied = try mirror.dimensionFormulas(copying: formulas, from: draft, parameters: parameters)
            XCTAssertEqual(copied[.scalar(remappedX)], formulas[xField])
            XCTAssertEqual(copied[.scalar(remappedY)], formulas[yField])
            XCTAssertTrue(try SketchSolver().solve(mirror.draft).status.accepted)
        }
        XCTAssertThrowsError(try draft.rotating([circle.id], by: .pi / 4, around: .zero))
        XCTAssertThrowsError(try draft.mirror([circle.id], across: oblique.id))

        let scaled = try draft.scaling([circle.id], by: 0.5, around: .zero)
        XCTAssertEqual(scaled.draft.constraints.map(\.value), [.scalar(-3), .scalar(4)])
        let carried = try scaled.transportingScaleFormulas(formulas, from: draft, parameters: parameters)
        for (field, value, name) in [(xField, -3.0, "offset_x"), (yField, 4.0, "offset_y")] {
            let formula = try XCTUnwrap(carried[field])
            XCTAssertEqual(try formula.references(), [name])
            XCTAssertEqual(try formula.evaluate(as: .length) { try XCTUnwrap(parameters[$0]) }, value, accuracy: 1e-12)
        }
    }

    @MainActor func testProjectedSketchDimensionsReplayThroughZeroAndReopenTheSameExtrusion() async throws {
        let history = makeHistory(), radius = 2.0, depth = 8.0
        func parameters(_ x: Int, _ y: Int) throws -> [DocumentParameter] {
            try [DocumentParameter(name: "hole_dx", kind: .length, formula: .init("\(x) mm", unit: .mm)),
                 DocumentParameter(name: "hole_dy", kind: .length, formula: .init("\(y) mm", unit: .mm))]
        }
        try await setParameters(parameters(-7, 4), in: history)
        let circle = SketchEntity(.circle(center: Point2(-7, 4), radius: radius))
        let center = SketchRef(circle.id, .center)
        let sketch = Feature.sketch(.init(entities: [circle], constraints: [.init(.radius, [.init(circle.id, .entity)], .scalar(radius))]))
        try await append(sketch, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.editFeature(sketch.id)
        let x = SketchConstraint(.horizontalDistance, [.origin, center], .scalar(-7))
        let y = SketchConstraint(.verticalDistance, [center, .origin], .scalar(-4))
        for (constraint, amount, formula) in [(x, -7.0, "hole_dx"), (y, -4.0, "-hole_dy")] {
            let draft = try XCTUnwrap(document.sketch?.draft)
            let choice = try XCTUnwrap(draft.constraintChoices(for: constraint.refs).first { $0.kind == constraint.kind })
            document.addSketchConstraint(choice, amount: amount, id: constraint.id, formula: try .init(formula, unit: .mm))
            try await waitUntil { document.sketch?.draft.constraints.contains(constraint) == true }
        }
        await document.finishSketchAndWait()
        document.selectFeature(sketch.id)
        document.beginCommand(.extrude) { $0.amount = "8 mm" }
        await document.applyAndWait()
        let original = try document.firstBody()

        func check(_ document: SceneDocument, x xValue: Double, y yValue: Double) throws {
            let solution = try XCTUnwrap(document.part.sketches[sketch.id]?.solution)
            XCTAssertEqual(solution.status, .fullyConstrained)
            XCTAssertEqual(solution.degreesOfFreedom, 0)
            let solved = solution.sketch
            for (constraint, value) in [(x, xValue), (y, -yValue)] {
                let replayed = try XCTUnwrap(solved.constraints.first { $0.id == constraint.id })
                XCTAssertEqual(replayed.kind, constraint.kind)
                XCTAssertEqual(replayed.refs, constraint.refs)
                XCTAssertEqual(replayed.value, .scalar(value))
            }
            assertXY(try XCTUnwrap(solved.point(center)), xValue, yValue, accuracy: SketchSolver.linearTolerance)
            let body = try document.firstBody()
            XCTAssertEqual(body.version, original.version)
            XCTAssertEqual(body.scene.properties.volume, .pi * radius * radius * depth, accuracy: 1e-6)
            assertDistance(body.scene.properties.minimum, SIMD3(xValue - radius, yValue - radius, 0), accuracy: 1e-6)
            assertDistance(body.scene.properties.maximum, SIMD3(xValue + radius, yValue + radius, depth), accuracy: 1e-6)
        }
        func update(_ document: SceneDocument, x: Int, y: Int) async throws {
            var candidate = document.part.package.manifest
            candidate.setParameters(try parameters(x, y))
            document.beginParameterEditing()
            document.previewParameterChanges(candidate)
            await document.waitUntilIdle()
            XCTAssertTrue(document.canApplyParameterPreview(candidate), document.error ?? "")
            document.applyParameterPreview(candidate)
            try check(document, x: Double(x), y: Double(y))
        }
        try check(document, x: -7, y: 4)
        try await update(document, x: 0, y: -6)
        document.undo()
        try check(document, x: -7, y: 4)
        document.redo()
        try check(document, x: 0, y: -6)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Projected Sketch Dimensions.maccad")
        try check(reopened, x: 0, y: -6)
        try await update(reopened, x: 9, y: 0)
    }

    func testSymmetricPointChoicesAcceptAxisInAnyOrderAndRejectInvalidReferences() throws {
        let guide = SketchEntity(.line(Point2(0, -2), Point2(0, 2)), construction: true)
        let span = SketchEntity(.line(Point2(-3, 4), Point2(3, 4)))
        let circle = SketchEntity(.circle(center: Point2(-3, 1), radius: 1))
        let axis = SketchRef(guide.id, .entity), center = SketchRef(circle.id, .center)
        let first = SketchRef(span.id, .start), second = SketchRef(span.id, .end)
        let draft = SketchDraft(entities: [guide, span, circle])
        let canonical = [first, second, axis]
        let orders = [[first, second, axis], [first, axis, second], [axis, first, second],
                      [second, first, axis], [second, axis, first], [axis, second, first]]
        for (index, order) in orders.enumerated() {
            let choice = try XCTUnwrap(draft.constraintChoices(for: order).first { $0.kind == .symmetricPoints })
            XCTAssertEqual(choice.references, index < 3 ? canonical : [second, first, axis])
            XCTAssertNil(choice.currentValue)
        }
        let origin = try XCTUnwrap(draft.constraintChoices(for: [axis, center, .origin]).first { $0.kind == .symmetricPoints })
        XCTAssertEqual(origin.references, [center, .origin, axis])
        let symmetry = SketchConstraint(.symmetricPoints, canonical)
        var constrained = draft
        constrained.constraints = [symmetry]
        for order in orders {
            XCTAssertFalse(constrained.constraintChoices(for: order).contains { $0.kind == .symmetricPoints })
        }
        for invalid in [[first, first, axis], [first, second, SketchRef(circle.id, .entity)],
                        [first, SketchRef(guide.id, .start), axis], [first, .origin, SketchRef(guide.id, .end)]] {
            XCTAssertFalse(draft.constraintChoices(for: invalid).contains { $0.kind == .symmetricPoints })
        }
        let bytes = try JSONEncoder().encode(symmetry)
        XCTAssertEqual(try JSONDecoder().decode(SketchConstraint.self, from: bytes), symmetry)
        let malformed = SketchConstraint(.symmetricPoints, [first, SketchRef(guide.id, .start), axis])
        XCTAssertThrowsError(try JSONDecoder().decode(SketchConstraint.self, from: JSONEncoder().encode(malformed)))
    }

    func testSymmetricPointsFollowAnObliqueSupportingLineThroughDrag() throws {
        let origin = Point2(3, -4), tangent = Point2(0.6, 0.8), limit = origin + 5 * tangent
        func reflected(_ point: Point2) -> Point2 {
            let offset = point - origin
            return origin + 2 * simd_dot(offset, tangent) * tangent - offset
        }
        let a = origin + 12 * tangent + 3 * Point2(-0.8, 0.6)
        let first = SketchEntity(.circle(center: a, radius: 1), construction: true)
        let second = SketchEntity(.circle(center: reflected(a), radius: 2), construction: true)
        let firstCenter = SketchRef(first.id, .center), secondCenter = SketchRef(second.id, .center)
        let solver = SketchSolver(), tolerance = SketchSolver.linearTolerance
        for (start, end) in [(origin, limit), (limit, origin)] {
            let guide = SketchEntity(.line(start, end), construction: true)
            let axis = SketchRef(guide.id, .entity)
            let draft = SketchDraft(entities: [guide, first, second], constraints: [
                .init(.fixPoint, [.init(guide.id, .start)], .point(start)), .init(.fixPoint, [.init(guide.id, .end)], .point(end)),
                .init(.radius, [.init(first.id, .entity)], .scalar(1)), .init(.radius, [.init(second.id, .entity)], .scalar(2)),
                .init(.horizontalDistance, [.origin, firstCenter], .scalar(a.x)),
                .init(.symmetricPoints, [firstCenter, secondCenter, axis])
            ])
            let solved = try solver.solve(draft)
            XCTAssertEqual(solved.status, .underconstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 1)
            let target = a + Point2(0, 5)
            let dragged = try solver.solve(solved.sketch, drag: .init(firstCenter, to: target))
            XCTAssertTrue(dragged.status.accepted)
            assertDistance(try XCTUnwrap(dragged.sketch.point(firstCenter)), target, accuracy: tolerance)
            assertDistance(try XCTUnwrap(dragged.sketch.point(secondCenter)), reflected(target), accuracy: tolerance)
            let midpoint = (target + reflected(target)) * 0.5
            XCTAssertGreaterThan(simd_dot(midpoint - origin, tangent), 5)

            let onAxis = origin + ((a.x - origin.x) / tangent.x) * tangent
            let coincident = try solver.solve(dragged.sketch, drag: .init(firstCenter, to: onAxis))
            XCTAssertTrue(coincident.status.accepted)
            XCTAssertEqual(coincident.degreesOfFreedom, 1)
            for reference in [firstCenter, secondCenter] {
                assertDistance(try XCTUnwrap(coincident.sketch.point(reference)), onAxis, accuracy: tolerance)
            }

            let rejected = try solver.solve(coincident.sketch, drag: .init(firstCenter, to: onAxis + Point2(1, 0)))
            XCTAssertFalse(rejected.status.accepted)
            XCTAssertEqual(rejected.sketch, coincident.sketch)
        }
    }

    @MainActor func testSymmetricPointsReplayNamedAxisEditsAndReopenBothExtrusions() async throws {
        let history = makeHistory(), height = 8.0
        func axisParameter(_ value: Int) throws -> DocumentParameter {
            try .init(name: "axis_x", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([axisParameter(2)], in: history)
        let guide = SketchEntity(.line(Point2(2, 0), Point2(2, 12)), construction: true)
        let fixedCircle = SketchEntity(.circle(center: Point2(-7, 5), radius: 2))
        let reflectedCircle = SketchEntity(.circle(center: Point2(11, 5), radius: 3))
        let axis = SketchRef(guide.id, .entity), start = SketchRef(guide.id, .start)
        let first = SketchRef(fixedCircle.id, .center), second = SketchRef(reflectedCircle.id, .center)
        let offset = SketchConstraint(.horizontalDistance, [.origin, start], .scalar(2))
        let draft = SketchDraft(entities: [guide, fixedCircle, reflectedCircle], constraints: [
            offset, .init(.horizontalAlignment, [.origin, start]), .init(.vertical, [axis]), .init(.length, [axis], .scalar(12)),
            .init(.fixPoint, [first], .point(Point2(-7, 5))), .init(.radius, [.init(fixedCircle.id, .entity)], .scalar(2)),
            .init(.radius, [.init(reflectedCircle.id, .entity)], .scalar(3))
        ])
        let expression = try FeatureExpression(field: .sketchDimension(.scalar(offset.id)), formula: .init("axis_x", unit: .mm))
        let sketch = Feature.sketch(draft, expressions: [expression])
        try await append(sketch, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.editFeature(sketch.id)
        let working = try XCTUnwrap(document.sketch?.draft)
        let choice = try XCTUnwrap(working.constraintChoices(for: [first, axis, second]).first { $0.kind == .symmetricPoints })
        let symmetric = SketchConstraint(.symmetricPoints, [first, second, axis])
        document.addSketchConstraint(choice, amount: nil, id: symmetric.id, formula: nil)
        try await waitUntil { document.sketch?.draft.constraints.contains(symmetric) == true }
        await document.finishSketchAndWait()
        document.selectFeature(sketch.id)
        document.beginCommand(.extrude) { $0.amount = "8 mm" }
        await document.applyAndWait()
        let original = document.part.bodies.sorted { $0.scene.properties.volume < $1.scene.properties.volume }
        XCTAssertEqual(original.count, 2)

        func check(_ document: SceneDocument, at axisX: Double) throws {
            let solved = try XCTUnwrap(document.part.sketches[sketch.id]?.solution)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertTrue(solved.sketch.constraints.contains(symmetric))
            assertXY(try XCTUnwrap(solved.sketch.point(start)), axisX, 0)
            assertXY(try XCTUnwrap(solved.sketch.point(first)), -7, 5)
            let reflectedX = 2 * axisX + 7
            assertXY(try XCTUnwrap(solved.sketch.point(second)), reflectedX, 5)
            let bodies = document.part.bodies.sorted { $0.scene.properties.volume < $1.scene.properties.volume }
            XCTAssertEqual(bodies.map(\.version), original.map(\.version))
            for (body, fixture) in zip(bodies, [(x: -7.0, radius: 2.0), (x: reflectedX, radius: 3.0)]) {
                XCTAssertEqual(body.scene.properties.volume, .pi * fixture.radius * fixture.radius * height, accuracy: 1e-6)
                assertDistance(body.scene.properties.minimum, SIMD3(fixture.x - fixture.radius, 5 - fixture.radius, 0), accuracy: 1e-6)
                assertDistance(body.scene.properties.maximum, SIMD3(fixture.x + fixture.radius, 5 + fixture.radius, height), accuracy: 1e-6)
            }
        }
        func changeAxis(_ document: SceneDocument, to value: Int) async throws {
            var candidate = document.part.package.manifest
            candidate.setParameters(try [axisParameter(value)])
            document.beginParameterEditing()
            await document.previewParametersAndWait(candidate)
            XCTAssertTrue(document.canApplyParameterPreview(candidate), document.error ?? "")
            document.applyParameterPreview(candidate)
            try check(document, at: Double(value))
        }
        try check(document, at: 2)
        try await changeAxis(document, to: 4)
        document.undo()
        try check(document, at: 2)
        document.redo()
        try check(document, at: 4)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Symmetric Sketch Points.maccad")
        try check(reopened, at: 4)
        try await changeAxis(reopened, to: -1)
    }

    func testPointOnCurveSolvesAndSlidesAlongFiniteGeometry() throws {
        let arcCenter = Point2(30, 30), circleCenter = Point2(-20, 12), radius = 6.0
        func radialPoint(_ center: Point2, at angle: Double, distance: Double = 6) -> Point2 {
            center + Point2(cos(angle), sin(angle)) * distance
        }
        let supportCurves: [(curve: Curve, freePoint: Point2, landed: Point2, targets: [Point2], outside: Point2?)] = [
            (.line(.zero, Point2(10, 0)), Point2(5, 2), Point2(5, 0), [Point2(10, 0), Point2(7, 0), .zero], Point2(-2, 0)),
            (.arc(center: arcCenter, radius: radius, startAngle: 0.2, sweep: -0.8),
             radialPoint(arcCenter, at: -0.2, distance: 7), radialPoint(arcCenter, at: -0.2),
             [radialPoint(arcCenter, at: -0.6), radialPoint(arcCenter, at: -0.4), radialPoint(arcCenter, at: 0.2)],
             radialPoint(arcCenter, at: 0.5)),
            (.circle(center: circleCenter, radius: radius), radialPoint(circleCenter, at: 0.2, distance: 8),
             radialPoint(circleCenter, at: 0.2), [radialPoint(circleCenter, at: -0.2), radialPoint(circleCenter, at: .pi)], nil)
        ]
        let solver = SketchSolver(), accuracy = SketchSolver.linearTolerance
        for fixture in supportCurves {
            let support = SketchEntity(fixture.curve, construction: true)
            let probe = SketchEntity(.circle(center: fixture.freePoint, radius: 1), construction: true)
            let probeCenter = SketchRef(probe.id, .center)
            let supportRef = SketchRef(support.id, .entity)
            let supportConstraints: [SketchConstraint]
            if case .line(let start, let end) = fixture.curve {
                supportConstraints = [.init(.fixPoint, [.init(support.id, .start)], .point(start)),
                                      .init(.fixPoint, [.init(support.id, .end)], .point(end))]
            } else {
                supportConstraints = [.init(.lockCurve, [supportRef])]
            }
            var draft = SketchDraft(entities: [support, probe], constraints: supportConstraints + [
                .init(.radius, [.init(probe.id, .entity)], .scalar(1))
            ])
            XCTAssertEqual(try solver.solve(draft).degreesOfFreedom, 2)
            draft.constraints.append(.init(.pointOnCurve, [probeCenter, supportRef]))
            var solved = try solver.solve(draft)
            XCTAssertEqual(solved.status, .underconstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 1)
            XCTAssertLessThanOrEqual(solved.linearResidual, accuracy)
            let onCurve = try XCTUnwrap(solved.sketch.point(probeCenter))
            assertXY(onCurve, fixture.landed.x, fixture.landed.y, accuracy: accuracy)

            for target in fixture.targets {
                solved = try solver.solve(solved.sketch, drag: .init(probeCenter, to: target))
                XCTAssertEqual(solved.status, .underconstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 1)
                XCTAssertLessThanOrEqual(solved.linearResidual, accuracy)
                let moved = try XCTUnwrap(solved.sketch.point(probeCenter))
                assertXY(moved, target.x, target.y, accuracy: accuracy)
            }
            if let outside = fixture.outside {
                let rejected = try solver.solve(solved.sketch, drag: .init(probeCenter, to: outside))
                XCTAssertFalse(rejected.status.accepted)
                XCTAssertEqual(rejected.sketch, solved.sketch)
            }
        }
    }

    func testPointOnCurveFindsAValidBranchFromConcentricGeometry() throws {
        let solver = SketchSolver(), accuracy = SketchSolver.linearTolerance
        let circle = SketchEntity(.circle(center: .zero, radius: 6), construction: true)
        let circleRef = SketchRef(circle.id, .entity)
        let originDraft = SketchDraft(entities: [circle], constraints: [
            .init(.radius, [circleRef], .scalar(6)), .init(.pointOnCurve, [.origin, circleRef])
        ])
        let movedCircle = try solver.solve(originDraft)
        XCTAssertEqual(movedCircle.status, .underconstrained)
        XCTAssertEqual(movedCircle.degreesOfFreedom, 1)
        let circleCenter = try XCTUnwrap(movedCircle.sketch.point(.init(circle.id, .center)))
        XCTAssertEqual(simd_length(circleCenter), 6, accuracy: accuracy)

        let arcCenter = Point2(17, -11)
        let arc = SketchEntity(.arc(center: arcCenter, radius: 6, startAngle: 0.2, sweep: -0.8), construction: true)
        let point = SketchEntity(.circle(center: arcCenter, radius: 1), construction: true)
        let arcRef = SketchRef(arc.id, .entity), pointRef = SketchRef(point.id, .center)
        let arcDraft = SketchDraft(entities: [arc, point], constraints: [
            .init(.lockCurve, [arcRef]), .init(.radius, [.init(point.id, .entity)], .scalar(1)),
            .init(.pointOnCurve, [pointRef, arcRef])
        ])
        let movedPoint = try solver.solve(arcDraft)
        XCTAssertEqual(movedPoint.status, .underconstrained)
        XCTAssertEqual(movedPoint.degreesOfFreedom, 1)
        let offset = try XCTUnwrap(movedPoint.sketch.point(pointRef)) - arcCenter
        XCTAssertEqual(simd_length(offset), 6, accuracy: accuracy)
        let angle = atan2(offset.y, offset.x)
        XCTAssertGreaterThanOrEqual(angle, -0.6 - accuracy / 6)
        XCTAssertLessThanOrEqual(angle, 0.2 + accuracy / 6)
    }

    @MainActor func testPointOnCurveRejectedEditPreservesTheSketchAndNativeReplay() async throws {
        let document = try makeDocument()
        let guide = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        let profile = SketchEntity(.circle(center: Point2(5, 2), radius: 2))
        let center = SketchRef(profile.id, .center), support = SketchRef(guide.id, .entity)
        let draft = SketchDraft(entities: [guide, profile], constraints: [
            .init(.fixPoint, [.init(guide.id, .start)], .point(.zero)),
            .init(.fixPoint, [.init(guide.id, .end)], .point(Point2(10, 0))),
            .init(.radius, [.init(profile.id, .entity)], .scalar(2))
        ])
        let session = document.showSketch(draft: draft)
        let choice = try XCTUnwrap(draft.constraintChoices(for: [support, center]).first { $0.kind == .pointOnCurve })
        let id = CADID(), constraint = SketchConstraint(.pointOnCurve, [center, support], id: id)
        document.addSketchConstraint(choice, amount: nil, id: id)
        try await waitUntil { document.sketch?.draft.constraints.contains(constraint) == true }
        let accepted = try XCTUnwrap(document.sketch?.draft)
        assertXY(try XCTUnwrap(accepted.point(center)), 5, 0, accuracy: SketchSolver.linearTolerance)
        document.editSketch { $0.constraints.append(.init(.fixPoint, [center], .point(Point2(12, 0)))) }
        try await waitUntil { document.rejectedSketchEdit != nil }
        XCTAssertEqual(document.sketch?.draft, accepted)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertFalse(document.sketch?.draft.constraints.contains(constraint) == true)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, accepted)

        let group = try accepted.clipboardGeometry(for: [guide.id, profile.id])
        let payload = try JSONDecoder().decode(SketchClipboardGeometry.self, from: JSONEncoder().encode(group))
        let offset = Point2(20, 15)
        let paste = try SketchDraft().pasting(payload, at: offset)
        let pastedCenter = SketchRef(try XCTUnwrap(paste.entityIDs[profile.id]), .center)
        let pastedSupport = SketchRef(try XCTUnwrap(paste.entityIDs[guide.id]), .entity)
        let pastedConstraint = try XCTUnwrap(paste.draft.constraints.first { $0.kind == .pointOnCurve })
        XCTAssertEqual(pastedConstraint.id, paste.constraintIDs[id])
        XCTAssertNotEqual(pastedConstraint.id, id)
        XCTAssertEqual(pastedConstraint.refs, [pastedCenter, pastedSupport])
        let pasted = try SketchSolver().solve(paste.draft)
        XCTAssertTrue(pasted.status.accepted)
        assertXY(try XCTUnwrap(pasted.sketch.point(pastedCenter)), 25, 15, accuracy: SketchSolver.linearTolerance)

        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        document.selectFeature(session.id)
        document.beginCommand(.extrude) { $0.amount = "8 mm" }
        await document.applyAndWait()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Point on Curve.maccad")
        let sketch = try XCTUnwrap(reopened.part.sketches[session.id]?.solution)
        XCTAssertEqual(sketch.sketch.constraints.last, constraint)
        XCTAssertEqual(sketch.degreesOfFreedom, 1)
        assertXY(try XCTUnwrap(sketch.sketch.point(center)), 5, 0, accuracy: SketchSolver.linearTolerance)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 32 * .pi, accuracy: 1e-6)
    }

    @MainActor func testQueuedConstraintMenuRechecksDuplicateBeforePublishing() async throws {
        let document = try makeDocument(), first = SketchEntity(.circle(center: .zero, radius: 10), construction: true)
        let second = SketchEntity(.circle(center: Point2(19, 8), radius: 5))
        let left = SketchRef(first.id, .entity), right = SketchRef(second.id, .entity)
        let draft = SketchDraft(entities: [first, second], constraints: [.init(.fixPoint, [.init(first.id, .center)], .point(.zero)),
            .init(.radius, [left], .scalar(10)),
            .init(.radius, [right], .scalar(5))
        ])
        let choice = try XCTUnwrap(draft.constraintChoices(for: [left, right]).first { $0.kind == .tangent })
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let firstRequest = CADID()
        document.addSketchConstraint(choice, amount: nil, id: firstRequest)
        document.addSketchConstraint(choice, amount: nil, id: CADID())
        try await waitUntil { document.error != nil }
        let solved = try XCTUnwrap(document.sketch)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(solved.draft.constraints.filter { $0.kind == .tangent }.map(\.id), [firstRequest])
        XCTAssertEqual(solved.degreesOfFreedom, 1)
        let center = try XCTUnwrap(solved.draft.point(.init(second.id, .center)))
        XCTAssertEqual(simd_distance(.zero, center), 15, accuracy: SketchSolver.linearTolerance)
        XCTAssertFalse(document.dirty)
    }

    func testZoomKeepsTheCursorAnchoredDuringProjectionChanges() {
        let size = CGSize(width: 800, height: 540), anchor = CGPoint(x: 610, y: 155)
        let ndc = SIMD2(Float(2 * anchor.x / size.width - 1), Float(2 * anchor.y / size.height - 1))
        let aspect = Float(size.width / size.height)
        for progress: Float in [0, 0.5, 1] {
            var camera = Camera()
            camera.interpolateProjection(to: .perspective, from: 0, progress: progress)
            let before = camera.matrix(aspect: aspect)
            let worldPoints = [Float(0.1), 0.4, 0.85].map { before.inverse * SIMD4(ndc.x, ndc.y, $0, 1) }
            camera.zoom(0.35, anchoredAt: anchor, in: size)
            let after = camera.matrix(aspect: aspect)
            for world in worldPoints {
                let point = after * (world / world.w)
                XCTAssertEqual(point.x / point.w, ndc.x, accuracy: 1e-5)
                XCTAssertEqual(point.y / point.w, ndc.y, accuracy: 1e-5)
            }
        }
    }

    @MainActor func testCloseZoomKeepsTheSurfaceUnderThePointerInEitherPane() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let placement = SIMD3<Double>(90_000, 91_000, 92_000)
        try await append(Feature(.transform(.init(translation: placement)), inputs: [.target(stock.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let viewport = try DrawableViewport(document: document)
        let size = CGSize(width: 801, height: 541), drawable = CGSize(width: 1601, height: 1083)
        let aspect = Float(drawable.width / drawable.height)
        viewport.frame.size = size
        viewport.drawableSize = drawable
        document.camera.projection = .perspective
        let initial = document.camera, revision = document.part.package.manifest.revision
        let surface = placement + SIMD3<Double>(57, 3, 10)
        for isBlueprint in [false, true] {
            document.camera = initial
            let split = isBlueprint ? 0.2 : 0.8, projection: Camera.Projection? = isBlueprint ? .orthographic : nil
            viewport.update(increasedContrast: false, light: false, blueprintSplit: split)
            func screenPoint() throws -> CGPoint {
                let camera = document.camera
                let matrix = camera.matrix(aspect: aspect, projection: projection, relativeTo: camera.center)
                return try XCTUnwrap(camera.screenPoint(surface, matrix: matrix, size: size))
            }
            let screen = try screenPoint(), anchor = CGPoint(x: screen.x, y: size.height - screen.y)
            let divider = try XCTUnwrap(ViewportDivider(split, drawableWidth: Int(drawable.width)))
            XCTAssertEqual(divider.isBlueprint(atX: Double(anchor.x), width: Double(size.width)), isBlueprint)
            for _ in 0..<12 { viewport.zoom(0.25, atViewportPoint: anchor) }
            XCTAssertEqual(document.camera.scale, 0.08, accuracy: 1e-6)
            let result = try screenPoint()
            assertXY(result, screen.x, screen.y, accuracy: 0.002)
            guard case .solid(let hit)? = ViewportPick.findSelection(
                point: SIMD2(Float(anchor.x), Float(anchor.y)), size: size, camera: document.camera,
                bodies: document.visibleGeometry, kind: .body, split: split, drawableSize: drawable, radius: 0
            ) else { return XCTFail("The zoomed surface must still be pickable.") }
            assertDistance(try XCTUnwrap(hit.location), surface, accuracy: 1e-4)
            let axialShift = simd_dot(document.camera.center - initial.center, SIMD3<Double>(initial.eyeDirection))
            if isBlueprint { XCTAssertEqual(axialShift, 0, accuracy: 1e-5) }
            else { XCTAssertGreaterThan(axialShift, 20) }
            viewport.zoom(log(document.camera.scale / initial.scale), atViewportPoint: anchor)
            XCTAssertEqual(document.camera.scale, initial.scale, accuracy: 1e-6)
            let restored = try screenPoint()
            assertXY(restored, screen.x, screen.y, accuracy: 0.002)
        }
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertFalse(document.canUndo)
        document.cancelOperations()
    }

    func testProjectionKeepsTheFocusPlaneStillAndPreservesDepthOrder() {
        var camera = Camera()
        camera.angles = Camera.Orientation.right.angles
        camera.fit(minimum: SIMD3(100, 30, -10), maximum: SIMD3(140, 60, 10))
        let focus = SIMD4<Float>(0, 8, 4, 1), foreground = focus + SIMD4(10, 0, 0, 0)
        let background = focus - SIMD4(10, 0, 0, 0)
        for aspect: Float in [0.6, 1, 1.8] {
            let orthographic = camera.matrix(aspect: aspect, relativeTo: camera.center), fixed = orthographic * focus
            var prior = fixed.x
            for progress: Float in [0, 0.25, 0.5, 0.75, 1] {
                camera.interpolateProjection(to: .perspective, from: 0, progress: progress)
                let transform = camera.matrix(aspect: aspect, relativeTo: camera.center), focused = transform * focus
                let near = transform * foreground, far = transform * background
                XCTAssertEqual(focused.w, 1, accuracy: 1e-6)
                assertXY(focused, fixed.x, fixed.y, accuracy: 1e-6)
                XCTAssertGreaterThanOrEqual(near.x / near.w, prior)
                XCTAssertGreaterThanOrEqual(near.z / near.w, 0)
                XCTAssertLessThan(near.z / near.w, far.z / far.w)
                XCTAssertLessThanOrEqual(far.z / far.w, 1)
                let local = transform.inverse * near
                XCTAssertLessThan(simd_distance(local / local.w, foreground), 1e-4)
                prior = near.x / near.w
            }
            camera.projection = .orthographic
        }
    }

    @MainActor func testChangingProjectionReversesFromTheCurrentLensAndRestoresTheSavedSketchView() async throws {
        let document = SceneDocument(geometry: geometry)
        document.camera.interpolateProjection(to: .perspective, from: 0, progress: 0.4)
        let start = document.camera.perspectiveAmount
        document.setProjection(.orthographic)
        XCTAssertEqual(document.camera.projection, .orthographic)
        XCTAssertEqual(document.camera.perspectiveAmount, start)
        try await waitUntil(iterations: 100) { document.camera.perspectiveAmount == 0 }
        XCTAssertEqual(document.camera.perspectiveAmount, 0)
        document.setProjection(.perspective)
        document.beginSketch()
        XCTAssertEqual(document.camera.perspectiveAmount, 1)
        document.switchWorkspace(to: .solid)
        document.setProjection(.orthographic)
        document.cancelEditing()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(document.camera.projection, .perspective)
        XCTAssertEqual(document.camera.perspectiveAmount, 1)
        document.setProjection(.orthographic, animated: false)
        XCTAssertEqual(document.camera.projection, .orthographic)
        XCTAssertEqual(document.camera.perspectiveAmount, 0)
        XCTAssertFalse(document.canUndo)
        XCTAssertFalse(document.dirty)
    }

    func testIsometricScaleAndOrientationCubeFollowTheCamera() {
        var camera = Camera()
        let axes: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        let lengths = axes.map { simd_length(camera.projectedOffset($0)) }
        XCTAssertTrue(lengths.allSatisfy { abs($0 - sqrt(2.0 / 3.0)) < 1e-6 })
        XCTAssertEqual(Set(ViewCubeFace.visibleFaces(camera: camera, size: 76).map(\.orientation)), [.right, .front, .top])
        for orientation in Camera.Orientation.allCases where orientation != .isometric {
            camera.angles = orientation.angles
            XCTAssertEqual(camera.standardOrientation, orientation)
            XCTAssertEqual(ViewCubeFace.visibleFaces(camera: camera, size: 76).map(\.orientation), [orientation])
        }
    }

    func testCameraTurnTakesTheShortPathAcrossTheYawSeam() {
        let start = SIMD2<Float>(170 * .pi / 180, 0), destination = SIMD2<Float>(-170 * .pi / 180, .pi / 6)
        XCTAssertEqual(Camera.turn(from: start, to: destination, progress: 0), start)
        let midpoint = Camera.turn(from: start, to: destination, progress: 0.5)
        assertXY(midpoint, .pi, .pi / 12, accuracy: 1e-6)
        XCTAssertEqual(Camera.turn(from: start, to: destination, progress: 1), destination)
    }

    @MainActor func testSketchNavigationConsumesHandledInputAndForwardsUnrelatedEvents() throws {
        final class InputWindow: NSWindow {
            var forwarded: [NSEvent.EventType] = []
            override var isKeyWindow: Bool { true }
            override func sendEvent(_ event: NSEvent) { forwarded.append(event.type) }
        }

        let window = InputWindow(contentRect: CGRect(x: 100, y: 100, width: 360, height: 240), styleMask: [.titled],
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = SketchNavigationInput.EventSurface(frame: CGRect(x: 20, y: 20, width: 160, height: 120))
        let editor = NSTextView(frame: CGRect(x: 200, y: 20, width: 120, height: 30))
        window.contentView?.addSubview(canvas)
        window.contentView?.addSubview(editor)
        window.orderFrontRegardless()
        defer { canvas.stopMonitoring(); window.close() }

        var pans: [CGSize] = []
        var deletes = 0
        var optionStates: [Bool] = []
        canvas.pan = { pans.append($0) }
        canvas.deleteSelection = { deletes += 1; return true }
        canvas.optionChanged = { optionStates.append($0) }
        let inside = CGPoint(x: 60, y: 60), outside = CGPoint(x: 260, y: 90)
        func pointer(_ kind: NSEvent.EventType, at point: CGPoint) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                       clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
        }
        func deleteKey() throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: inside, modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "\u{7f}",
                                                      charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51))
            NSApp.sendEvent(event)
        }

        try pointer(.rightMouseDown, at: inside)
        try pointer(.rightMouseDragged, at: outside)
        try pointer(.rightMouseUp, at: outside)
        XCTAssertEqual(pans, [CGSize(width: 200, height: -30)])
        XCTAssertTrue(window.forwarded.isEmpty)
        try pointer(.rightMouseDown, at: outside)
        XCTAssertEqual(window.forwarded, [.rightMouseDown])

        XCTAssertTrue(window.makeFirstResponder(nil))
        try deleteKey()
        XCTAssertEqual(deletes, 1)
        XCTAssertEqual(window.forwarded, [.rightMouseDown])
        XCTAssertTrue(window.makeFirstResponder(editor))
        try deleteKey()
        XCTAssertEqual(deletes, 1)

        for flags: NSEvent.ModifierFlags in [.option, []] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .flagsChanged, location: inside, modifierFlags: flags,
                                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 58))
            NSApp.sendEvent(event)
        }
        XCTAssertEqual(optionStates, [true, false])
    }

    @MainActor func testNativeSketchCanvasMenuOpensOnClickOrFocusedKeyboardWithoutTakingAValueField() throws {
        final class InputWindow: NSWindow {
            override var isKeyWindow: Bool { true }
        }

        let window = InputWindow(contentRect: CGRect(x: 100, y: 100, width: 360, height: 240), styleMask: [.titled],
                                 backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = SketchNavigationInput.EventSurface(frame: CGRect(x: 20, y: 20, width: 160, height: 120))
        let editor = NSTextView(frame: CGRect(x: 200, y: 20, width: 120, height: 30))
        window.contentView?.addSubview(canvas)
        window.contentView?.addSubview(editor)
        window.orderFrontRegardless()
        defer { canvas.stopMonitoring(); window.close() }

        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(window.firstResponder is NSText)
        var menus: [[String]] = [], pans: [CGSize] = []
        canvas.pan = { pans.append($0) }
        canvas.sketchContextMenu = {
            let menu = NSMenu()
            menu.addItem(NSMenuItem(title: "Offset Outline", action: nil, keyEquivalent: ""))
            return menu
        }
        canvas.presentContextMenu = { menu, _ in menus.append(menu.items.map(\.title)) }
        let inside = CGPoint(x: 60, y: 60), end = CGPoint(x: 90, y: 90)
        func pointer(_ kind: NSEvent.EventType, at point: CGPoint) throws -> NSEvent? {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                                       clickCount: 1, pressure: 1))
            return canvas.handleNavigation(event)
        }
        func keyboardMenu() throws -> NSEvent? {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: inside, modifierFlags: .shift, timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, characters: "\u{f70d}",
                                                      charactersIgnoringModifiers: "\u{f70d}", isARepeat: false, keyCode: 109))
            return canvas.handleNavigation(event)
        }

        _ = try pointer(.rightMouseDown, at: inside)
        _ = try pointer(.rightMouseDragged, at: end)
        _ = try pointer(.rightMouseUp, at: end)
        XCTAssertEqual(pans, [CGSize(width: 30, height: -30)])
        XCTAssertTrue(menus.isEmpty)

        _ = try pointer(.rightMouseDown, at: inside)
        XCTAssertTrue(menus.isEmpty)
        _ = try pointer(.rightMouseUp, at: inside)
        XCTAssertEqual(menus, [["Offset Outline"]])

        _ = try pointer(.leftMouseDown, at: inside)
        _ = try pointer(.leftMouseUp, at: inside)
        XCTAssertNil(try keyboardMenu())
        XCTAssertEqual(menus, [["Offset Outline"], ["Offset Outline"]])
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertNotNil(try keyboardMenu())
        XCTAssertEqual(menus.count, 2)
    }

    func testSketchPanAndPinchKeepWorldCoordinatesStable() {
        let paper = Paper(size: CGSize(width: 750, height: 550), center: Point2(-20, 6), zoom: 2.4)
        let target = Point2(5.25, -1.75), screen = paper.screen(target)
        let dragged = paper.panned(by: CGSize(width: 147, height: -33))
        XCTAssertEqual(dragged.screen(target).x, screen.x + 147, accuracy: 1e-8)
        XCTAssertEqual(dragged.screen(target).y, screen.y - 33, accuracy: 1e-8)
        for factor in [0.25, 3.0, 100_000] {
            let changed = paper.magnified(by: factor, around: screen)
            XCTAssertEqual(changed.screen(target).x, screen.x, accuracy: 1e-8)
            XCTAssertEqual(changed.screen(target).y, screen.y, accuracy: 1e-8)
        }
    }

    func testSketchFitUsesTheCanvasAspectAndExactCurveExtrema() throws {
        let origin = Point2(80_000, -35_000)
        let rectangle = SketchDraft(entities: [SketchEntity(.line(origin, origin + Point2(800, 0))),
            SketchEntity(.line(origin + Point2(800, 0), origin + Point2(800, 20)))
        ])
        let bounds = try XCTUnwrap(Paper.Bounds(draft: rectangle)), framing = Paper.Framing.fitted(bounds)
        for size in [CGSize(width: 1_100, height: 400), CGSize(width: 400, height: 750)] {
            let paper = framing.paper(in: size), left = paper.screen(bounds.minimum).x
            let right = paper.screen(bounds.maximum).x
            XCTAssertGreaterThanOrEqual(left, 50)
            XCTAssertLessThanOrEqual(right, size.width - 50)
            XCTAssertGreaterThan(right - left, size.width * 0.7)
            XCTAssertEqual(paper.center, origin + Point2(400, 10))
        }
        let radius = 30.0
        for (start, sweep) in [(-0.13, 0.40), (0.27, -0.40)] {
            let curved = SketchDraft(entities: [SketchEntity(.arc(center: origin, radius: radius, startAngle: start, sweep: sweep))])
            let arc = try XCTUnwrap(Paper.Bounds(draft: curved))
            XCTAssertEqual(arc.maximum.x, origin.x + radius, accuracy: 1e-9)
            XCTAssertEqual(arc.minimum.x, origin.x + radius * cos(0.27), accuracy: 1e-9)
        }
        let limit = SketchCoordinateSpace.planarFace.coordinateLimit
        let extremes = SketchDraft(entities: [SketchEntity(.line(Point2(-limit, -limit), Point2(limit, limit)))
        ], coordinateSpace: .planarFace)
        let maximumBounds = try XCTUnwrap(Paper.Bounds(draft: extremes))
        let maximum = Paper.Framing.fitted(maximumBounds).paper(in: CGSize(width: 500, height: 400))
        XCTAssertGreaterThan(maximum.screen(maximumBounds.minimum).x, 50)
        XCTAssertGreaterThan(maximum.screen(maximumBounds.maximum).y, 50)
        XCTAssertLessThan(maximum.screen(maximumBounds.minimum).y, 350)
    }

    func testSketchPasteRevealFitsOnlyCompletelyOffscreenBounds() throws {
        let size = CGSize(width: 540, height: 600), paper = Paper.Framing.initial.paper(in: size)
        let viewport = CGRect(origin: .zero, size: size)
        let existing = SketchEntity(.line(Point2(-10, 0), Point2(15, 0)))
        var incoming = SketchDraft()
        let pastedIDs = try incoming.rectangle(Point2(80, 36), Point2(104, 50))
        let proposed = SketchDraft(entities: [existing] + incoming.entities)
        let selected = pastedIDs.map { SketchRef($0, .entity) }
        let pastedBounds = try XCTUnwrap(Paper.Bounds(draft: proposed, selection: selected))
        XCTAssertEqual(pastedBounds.minimum, Point2(80, 36))
        XCTAssertGreaterThan(paper.screenRect(pastedBounds).minX, size.width)

        let reveal = try XCTUnwrap(paper.framingToReveal(pastedBounds))
        XCTAssertEqual(reveal, .fitted(pastedBounds))
        let revealed = reveal.paper(in: size)
        XCTAssertTrue(viewport.insetBy(dx: 40, dy: 40).contains(revealed.screenRect(pastedBounds)))
        XCTAssertEqual(revealed.center, Point2(92, 43))

        let fitAll = Paper.Framing.fitted(try XCTUnwrap(Paper.Bounds(draft: proposed))).paper(in: size)
        XCTAssertTrue(viewport.contains(fitAll.screen(Point2(-10, 0))))
        XCTAssertTrue(viewport.contains(fitAll.screenRect(pastedBounds)))

        let partial = Paper.Bounds(minimum: Point2(70, 36), maximum: Point2(94, 50))
        XCTAssertTrue(viewport.intersects(paper.screenRect(partial)))
        XCTAssertFalse(viewport.contains(paper.screenRect(partial)))
        XCTAssertNil(paper.framingToReveal(partial))

        let visibleLine = Paper.Bounds(minimum: Point2(20, 36), maximum: Point2(45, 36))
        XCTAssertEqual(paper.screenRect(visibleLine).height, 0)
        XCTAssertNil(paper.framingToReveal(visibleLine))
        let offscreenLine = Paper.Bounds(minimum: Point2(80, 36), maximum: Point2(104, 36))
        XCTAssertEqual(paper.framingToReveal(offscreenLine), .fitted(offscreenLine))
    }

    @MainActor func testSketchFitSelectionTargetsTheSelectedCurveOrHandle() throws {
        let center = Point2(700, 16), circle = SketchEntity(.circle(center: center, radius: 2))
        let draft = SketchDraft(entities: [SketchEntity(.line(.zero, Point2(800, 0))), circle])
        let document = try makeDocument()
        document.showSketch(SketchSession(name: "Wide sketch", frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let revision = document.part.package.manifest.revision
        XCTAssertFalse(document.canFitSelection)
        document.sketchTools.selection = [SketchRef(circle.id, .entity)]
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        guard case .selection(let curve, _) = document.sketchFitRequest else { return XCTFail("Fit Selection should frame the sketch curve") }
        XCTAssertEqual(curve.minimum, Point2(698, 14))
        XCTAssertEqual(curve.maximum, Point2(702, 18))
        document.sketchTools.selection = [SketchRef(circle.id, .center)]
        document.fitSelection()
        guard case .selection(let point, _) = document.sketchFitRequest else { return XCTFail("Fit Selection should center the sketch handle") }
        XCTAssertEqual(point.minimum, center)
        XCTAssertEqual(point.maximum, center)
        XCTAssertEqual(document.sketchTools.selection, [SketchRef(circle.id, .center)])
        document.fit()
        guard case .all = document.sketchFitRequest else { return XCTFail("Fit All should frame the active sketch") }
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    func testSketchCurveDrawingTracksTheAnalyticPickAtHighZoom() {
        let radius = 25.0, angle = Double.pi / 512, center = radius * Point2(cos(angle), sin(angle))
        let paper = Paper(size: CGSize(width: 800, height: 600), center: center, zoom: 6_000)
        let crop = CGRect(origin: .zero, size: paper.size).insetBy(dx: -3.01, dy: -3.01)
        XCTAssertGreaterThan(radius * paper.scale * (1 - cos(angle)), 8)
        let curves: [Curve] = [.circle(center: .zero, radius: radius),
            .arc(center: .zero, radius: radius, startAngle: 0.08, sweep: -0.16),
        ]
        for curve in curves {
            let spans = paper.curveSpans(for: curve)
            let vertices = spans.flatMap { $0 }
            XCTAssertFalse(vertices.isEmpty)
            XCTAssertLessThan(vertices.count, 16)
            XCTAssertTrue(vertices.allSatisfy(crop.contains))
            for span in spans {
                for (a, b) in zip(span, span.dropFirst()) {
                    let midpoint = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    XCTAssertLessThanOrEqual(curve.distance(to: paper.world(midpoint)) * paper.scale, 0.25001)
                }
            }
        }
        let strip = Paper(size: CGSize(width: 800, height: 100), center: .zero, zoom: 90)
        let strips = strip.curveSpans(for: .circle(center: .zero, radius: 2))
        XCTAssertTrue(strips.contains { span in span.allSatisfy { $0.x < 400 } })
        XCTAssertTrue(strips.contains { span in span.allSatisfy { $0.x > 400 } })
        for span in strips { XCTAssertTrue(span.allSatisfy { $0.x < 400 } || span.allSatisfy { $0.x > 400 }) }
    }

    @MainActor func testFitSelectionFramesAThousandthMillimeterStepInOneWideBody() async throws {
        let geometry = geometry, history = makeHistory(), far = 90_000.0, inset = far - 0.001
        let points = [Point2.zero, Point2(far, 0), Point2(far, 20), Point2(inset, 20), Point2(inset, 10), Point2(0, 10)]
        let draft = SketchDraft(entities: points.indices.map { index in
            SketchEntity(.line(points[index], points[(index + 1) % points.count]))
        })
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: 8), to: history)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: directory, assertNoError: false)
        let body = try XCTUnwrap(document.visibleGeometry.first)
        let mesh = body.scene.mesh, original = document.camera, revision = document.part.package.manifest.revision
        XCTAssertFalse(document.canFitSelection)
        XCTAssertGreaterThan(original.radius, 40_000)
        document.measure()
        document.setMeasurementMode(.distance)
        for (index, x) in [inset, far].enumerated() {
            let point = SIMD3<Double>(x, 20, 8)
            let offset = try XCTUnwrap(mesh.corners.firstIndex { simd_distance(mesh.worldPoint($0), point) < 1e-8 })
            let ordinal = UInt32(offset + 1)
            let pick = SceneDocument.Pick(kind: .vertex, version: body.version,
                                          key: mesh.vertexReferences[ordinal] ?? "", meshOrdinal: ordinal)
            document.select(pick, additive: index != 0, generation: document.viewportGeneration)
        }
        XCTAssertEqual(document.picks.count, 2)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        assertVector(document.camera.center, SIMD3((inset + far) / 2, 20, 8), accuracy: 1e-8)
        XCTAssertLessThan(document.camera.radius, 0.002)
        XCTAssertEqual(document.camera.angles, original.angles)
        XCTAssertEqual(document.picks.count, 2)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        document.fit()
        XCTAssertEqual(document.camera.center, original.center)
        XCTAssertEqual(document.camera.radius, original.radius)
    }

    @MainActor func testFitAndPointerInputInSketchTargetTheCanvasAndKeepSolidCamera() throws {
        let document = SceneDocument(geometry: geometry), viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 800, height: 600)
        XCTAssertTrue(viewport.acceptsFirstResponder)
        XCTAssertNotNil(viewport.hitTest(CGPoint(x: 400, y: 300)))
        document.camera.angles = Camera.Orientation.back.angles
        document.camera.fit(minimum: SIMD3(0, 0, 0), maximum: SIMD3(26, 10, 3))
        let solidCamera = document.camera
        document.sketchDatum = .xz
        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.sketch?.support, .datum(.xz))
        XCTAssertFalse(viewport.acceptsFirstResponder)
        XCTAssertNil(viewport.hitTest(CGPoint(x: 400, y: 300)))
        let prior = document.sketchFitRequest
        document.fit()
        XCTAssertNotEqual(document.sketchFitRequest, prior)
        XCTAssertEqual(document.camera.center, solidCamera.center)
        XCTAssertEqual(document.camera.radius, solidCamera.radius)
        XCTAssertEqual(document.camera.angles, solidCamera.angles)
        XCTAssertFalse(document.dirty)
        let session = document.sketch?.id, sketchFit = document.sketchFitRequest
        document.switchWorkspace(to: .solid)
        XCTAssertTrue(viewport.acceptsFirstResponder)
        XCTAssertNotNil(viewport.hitTest(CGPoint(x: 400, y: 300)))
        XCTAssertFalse(document.canPickInViewport)
        document.orient(.front, animated: false)
        document.fit()
        XCTAssertEqual(document.sketchFitRequest, sketchFit)
        XCTAssertEqual(document.camera.angles, Camera.Orientation.front.angles)
        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.sketch?.id, session)
        XCTAssertFalse(viewport.acceptsFirstResponder)
        document.cancelEditing()
        XCTAssertEqual(document.camera.center, solidCamera.center)
        XCTAssertEqual(document.camera.angles, solidCamera.angles)
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(viewport.acceptsFirstResponder)
    }

    func testTrackpadComparisonStartsOnlyWithAnInwardEdgeGesture() {
        func start(at x: CGFloat, pan: Bool = false, zoom: Bool = false, canCompare: Bool = true) -> ViewportScrollMode {
            ViewportScrollMode.begin(atX: x, width: 1000, pan: pan, zoom: zoom, canCompare: canCompare)
        }
        func step(_ state: ViewportScrollMode, dx: CGFloat, dy: CGFloat) -> ViewportScrollMode {
            guard case .pendingComparison(let prior) = state else { return state }
            return ViewportScrollMode.edgeIntent(CGPoint(x: prior.x + dx, y: prior.y + dy), pan: false, zoom: false)
        }
        let edge = start(at: 980)
        XCTAssertEqual(edge, .pendingComparison(.zero))
        XCTAssertEqual(start(at: 900), .orbit)
        XCTAssertEqual(start(at: 980, canCompare: false), .orbit)
        let jitter = step(edge, dx: 0.5, dy: 1)
        XCTAssertEqual(jitter, .pendingComparison(CGPoint(x: 0.5, y: 1)))
        XCTAssertEqual(step(jitter, dx: -6, dy: 0), .comparison)
        XCTAssertEqual(step(jitter, dx: 6, dy: 0), .orbit)
        XCTAssertEqual(step(jitter, dx: -2, dy: 9), .orbit)
        XCTAssertEqual(start(at: 980, pan: true), .pan)
        XCTAssertEqual(start(at: 980, zoom: true), .zoom)
        XCTAssertEqual(ViewportScrollMode.movedDivider(1, by: -250, width: 1000), 0.75, accuracy: 1e-10)
        XCTAssertEqual(ViewportScrollMode.movedDivider(0.75, by: 400, width: 1000), 1, accuracy: 1e-10)
        XCTAssertEqual(ViewportScrollMode.zoomAmount(for: 1, precise: false), 0.08)
        XCTAssertEqual(ViewportScrollMode.zoomAmount(for: 500, precise: true), 0.25)
        XCTAssertEqual(ViewportScrollMode.zoomAmount(for: -500, precise: true), -0.25)
    }

    func testCoincidentDistanceAngularWrapAndArcEncoding() throws {
        let a = SketchEntity(.line(.zero, Point2(0, 6))), b = SketchEntity(.line(.zero, Point2(8, 0)))
        let startA = SketchRef(a.id, .start), startB = SketchRef(b.id, .start)
        let distance = SketchConstraint(.distance, [startA, startB], .scalar(4)), shapes = [a, b]
        let initial = SketchDraft(entities: shapes, constraints: [distance]), solver = SketchSolver()
        let separated = try solver.solve(initial)
        XCTAssertTrue(separated.status.accepted)
        XCTAssertEqual(simd_distance(try XCTUnwrap(separated.sketch.point(startA)), try XCTUnwrap(separated.sketch.point(startB))),
                       4, accuracy: 1e-5)
        let rotated = try solver.solve(SketchDraft(entities: shapes, constraints: [
            .init(.horizontal, [SketchRef(a.id, .entity)]), .init(.vertical, [SketchRef(b.id, .entity)])
        ]))
        XCTAssertTrue(rotated.status.accepted)
        XCTAssertLessThanOrEqual(rotated.angularResidual, 1e-6)
        let arc = SketchEntity(.arc(center: .zero, radius: 8, startAngle: -1e-16, sweep: .pi))
        let decoded = try JSONDecoder().decode(SketchEntity.self, from: JSONEncoder().encode(arc))
        XCTAssertEqual(decoded.curve, .arc(center: .zero, radius: 8, startAngle: 0, sweep: .pi))
    }

    func testPointDistanceFoldsAValidStraightJointAndMaintainsItsBranch() throws {
        let solver = SketchSolver()
        let cases: [(Point2, Double, Double)] = [(.zero, 1, 0), (Point2(150, -50), -1, 0), (Point2(90_000, -10_000), 1, -0.001)]
        for (anchor, direction, initialBend) in cases {
            let hinge = anchor + Point2(10 * direction, 0)
            let tip = hinge + 10 * Point2(cos(initialBend) * direction, sin(initialBend))
            let base = SketchEntity(.line(anchor, hinge)), link = SketchEntity(.line(hinge, tip))
            let closure = SketchEntity(.line(tip, anchor)), pin = SketchRef(base.id, .start), end = SketchRef(link.id, .end)
            let baseRef = SketchRef(base.id, .entity), linkRef = SketchRef(link.id, .entity)
            let draft = SketchDraft(entities: [base, link, closure], constraints: [
                .init(.fixPoint, [pin], .point(anchor)), .init(.horizontal, [baseRef]),
                .init(.length, [baseRef], .scalar(10)), .init(.length, [linkRef], .scalar(10)),
                .init(.coincident, [.init(base.id, .end), .init(link.id, .start)]),
                .init(.coincident, [end, .init(closure.id, .start)]),
                .init(.coincident, [pin, .init(closure.id, .end)])
            ])
            let initial = try solver.solve(draft)
            XCTAssertEqual(initial.status, .underconstrained)
            XCTAssertEqual(initial.degreesOfFreedom, 1)
            let anchorRef: SketchRef = anchor == .zero ? .origin : pin
            let choice = try XCTUnwrap(initial.sketch.constraintChoices(for: [end, anchorRef]).first { $0.kind == .distance })
            for references in [choice.references, Array(choice.references.reversed())] {
                var edited = initial.sketch
                let dimension = edited.constraints.count
                edited.constraints.append(.init(.distance, references, .scalar(19.9999)))
                var side: FloatingPointSign? = initialBend == 0 ? nil : initialBend.sign
                for target in [19.9999, 15.0, 3.0, 19.9999] {
                    edited.constraints[dimension].value = .scalar(target)
                    let solved = try solver.solve(edited)
                    XCTAssertEqual(solved.status, .fullyConstrained)
                    XCTAssertEqual(solved.degreesOfFreedom, 0)
                    XCTAssertEqual(solved.sketch.constraints, edited.constraints)
                    let pivot = try XCTUnwrap(solved.sketch.point(.init(base.id, .end)))
                    let point = try XCTUnwrap(solved.sketch.point(end)), expectedX = direction * target * target / 20
                    let expectedY = sqrt(target * target - expectedX * expectedX)
                    XCTAssertEqual(pivot.x - anchor.x, 10 * direction, accuracy: 1e-5)
                    XCTAssertEqual(point.x - anchor.x, expectedX, accuracy: 1e-5)
                    XCTAssertEqual(abs(point.y - anchor.y), expectedY, accuracy: 1e-7)
                    XCTAssertEqual(simd_distance(point, anchor), target, accuracy: SketchSolver.linearTolerance)
                    assertDistance(try XCTUnwrap(solved.sketch.point(.init(closure.id, .start))), point, accuracy: 1e-8)
                    let bend = (point.y - anchor.y).sign
                    if let side { XCTAssertEqual(bend, side) }
                    side = bend
                    edited = solved.sketch
                }
                let prior = edited.entities
                edited.constraints[dimension].value = .scalar(21)
                let impossible = try solver.solve(edited)
                XCTAssertFalse(impossible.status.accepted)
                XCTAssertEqual(impossible.sketch.entities, prior)
            }
        }
    }

    func testPointDistanceChangesBranchesWhenAGuideRequiresIt() throws {
        let base = SketchEntity(.line(.zero, Point2(10, 0))), initialDistance = 19.9999
        let x = initialDistance * initialDistance / 20, y = -sqrt(initialDistance * initialDistance - x * x)
        let arm = SketchEntity(.line(Point2(10, 0), Point2(x, y))), guideStart = Point2(-5, 2)
        let guideEnd = Point2(x + sqrt(9 - (2 - y) * (2 - y)), 2)
        let guide = SketchEntity(.line(guideStart, guideEnd), construction: true)
        let baseRef = SketchRef(base.id, .entity), armRef = SketchRef(arm.id, .entity)
        let tip = SketchRef(arm.id, .end), stop = SketchRef(guide.id, .end)
        let draft = SketchDraft(entities: [base, arm, guide], constraints: [
            .init(.fixPoint, [SketchRef(base.id, .start)], .point(.zero)),
            .init(.horizontal, [baseRef]),
            .init(.length, [baseRef], .scalar(10)), .init(.length, [armRef], .scalar(10)),
            .init(.coincident, [.init(base.id, .end), .init(arm.id, .start)]),
            .init(.fixPoint, [.init(guide.id, .start)], .point(guideStart)),
            .init(.horizontal, [.init(guide.id, .entity)]),
            .init(.distance, [tip, stop], .scalar(3)),
            .init(.distance, [.origin, tip], .scalar(initialDistance))
        ])
        let solver = SketchSolver(), prior = try solver.solve(draft)
        XCTAssertEqual(prior.status, .fullyConstrained)
        XCTAssertLessThan(try XCTUnwrap(prior.sketch.point(tip)).y, 0)
        var edited = prior.sketch
        edited.constraints[8].value = .scalar(19.8)
        let solved = try solver.solve(edited)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.degreesOfFreedom, 0)
        let point = try XCTUnwrap(solved.sketch.point(tip))
        XCTAssertGreaterThan(point.y, 0)
        XCTAssertEqual(simd_length(point), 19.8, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(point, try XCTUnwrap(solved.sketch.point(stop))), 3, accuracy: 1e-8)
    }

    func testMinimumWidthEditBuildsASolidFarFromTheSketchOrigin() async throws {
        let offset = Point2(90_000, 200)
        var draft = try SketchDraft.rectangle(offset, offset + Point2(8, 10), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .length })
        draft.constraints[width].value = .scalar(0.001)
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.degreesOfFreedom, 0)
        XCTAssertLessThanOrEqual(solved.linearResidual, SketchSolver.linearTolerance)
        let first = try XCTUnwrap(solved.sketch.entities.first?.curve)
        let start = try XCTUnwrap(first.point(.start)), end = try XCTUnwrap(first.point(.end))
        XCTAssertEqual(simd_distance(start, end), 0.001, accuracy: 1e-9)
        XCTAssertTrue(Curve.line(Point2(1_000, 0), Point2(1_000.001, 0)).isValid)
        XCTAssertFalse(Curve.line(Point2(0, 90_000), Point2(0.000999999, 90_000)).isValid)
        let bodies = try await geometry.extrude(solved.sketch, frame: SketchFrame(.xy), distance: 10)
        let solid = try XCTUnwrap(bodies.first?.solid)
        let measured = try await geometry.properties(of: solid)
        XCTAssertEqual(bodies.count, 1)
        assertSolid(measured, volume: 0.1, volumeAccuracy: 1e-7)
        XCTAssertEqual(measured.minimum.x, offset.x, accuracy: 1e-8)
    }

    func testMinimumAlignedLengthMovesTheWholeJoinedSide() throws {
        let solver = SketchSolver(), minimum = SketchConstraint.linearDimensionRange.lowerBound
        let cases: [(Point2, Point2, Int)] = [(.zero, Point2(0.00101, 2_000), 1), (Point2(3_000, 1_000), Point2(1, 100), 1),
            (.zero, Point2(0.001001, 8), 0)
        ]
        for (anchor, size, axis) in cases {
            var draft = SketchDraft()
            let lines = try draft.rectangle(anchor, anchor + size, dimensioned: true)
            let dimension = try XCTUnwrap(draft.constraints.firstIndex {
                $0.kind == .length && $0.refs == [SketchRef(lines[axis], .entity)]
            })
            let initial = try solver.solve(draft)
            XCTAssertEqual(initial.status, .fullyConstrained)
            draft = initial.sketch
            draft.constraints[dimension].value = .scalar(minimum)
            let solved = try solver.solve(draft)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(solved.sketch.constraints, draft.constraints)
            for edge in lines.indices {
                let start = try XCTUnwrap(solved.sketch.point(.init(lines[edge], .start)))
                let end = try XCTUnwrap(solved.sketch.point(.init(lines[edge], .end)))
                let next = try XCTUnwrap(solved.sketch.point(.init(lines[(edge + 1) % lines.count], .start)))
                let expected = edge % 2 == axis ? minimum : size[1 - axis]
                XCTAssertEqual(simd_distance(start, end), expected, accuracy: 1e-9)
                assertDistance(end, next, accuracy: 1e-9)
            }
            let savedAnchor = try XCTUnwrap(solved.sketch.point(.init(lines[0], .start)))
            assertDistance(savedAnchor, anchor, accuracy: 1e-9)
        }
    }

    func testRectangleDiagonalDrivesTheExactWidthWithoutFlippingSides() throws {
        let solver = SketchSolver()
        let cases: [(Point2, Double, Double)] = [(.zero, 1, 40), (Point2(90_000, -10_000), -1, 5_000)]
        for (anchor, direction, height) in cases {
            var draft = SketchDraft()
            let sides = try draft.rectangle(anchor, anchor + Point2(60, height), dimensioned: true)
            if direction < 0 {
                for index in draft.entities.indices {
                    guard case .line(let a, let b) = draft.entities[index].curve else { return XCTFail("Expected a side.") }
                    draft.entities[index].curve = .line(Point2(2 * anchor.x - a.x, a.y), Point2(2 * anchor.x - b.x, b.y))
                }
            }
            let widthDimension = SketchRef(sides[0], .entity)
            draft.constraints.removeAll { $0.kind == .length && $0.refs == [widthDimension] }
            let corner: SketchRef = anchor == .zero ? .origin : SketchRef(sides[0], .start)
            let opposite = SketchRef(sides[2], .start), selected = direction > 0 ? [corner, opposite] : [opposite, corner]
            let distanceIndex = draft.constraints.count
            draft.constraints.append(.init(.distance, selected, .scalar(hypot(60, height))))
            var current = try solver.solve(draft)
            XCTAssertEqual(current.status, .fullyConstrained)
            for width in [0.01, 18.0, 0.001, 0.01] {
                let diagonal = hypot(width, height)
                var edited = current.sketch
                edited.constraints[distanceIndex].value = .scalar(diagonal)
                current = try solver.solve(edited)
                XCTAssertEqual(current.status, .fullyConstrained)
                XCTAssertEqual(current.degreesOfFreedom, 0)
                XCTAssertEqual(current.sketch.constraints, edited.constraints)
                let end = try XCTUnwrap(current.sketch.point(opposite)), widthPrecision = height == 40 ? 1e-9 : 5e-7
                XCTAssertEqual(end.x - anchor.x, direction * width, accuracy: widthPrecision)
                XCTAssertEqual(end.y - anchor.y, height, accuracy: 1e-9)
                XCTAssertEqual(simd_distance(anchor, end), diagonal, accuracy: 1e-9)
                for index in sides.indices {
                    let next = sides[(index + 1) % sides.count]
                    let a = try XCTUnwrap(current.sketch.point(.init(sides[index], .end)))
                    let b = try XCTUnwrap(current.sketch.point(.init(next, .start)))
                    assertDistance(a, b, accuracy: 1e-9)
                }
            }
            var impossible = current.sketch
            impossible.constraints[distanceIndex].value = .scalar(height)
            XCTAssertThrowsError(try solver.solve(impossible))
        }
    }

    func testMinimumConstructionAxisWorksAtAnOffsetButAShortAxisIsRejected() async throws {
        let start = Point2(1_000, 0), end = Point2(1_000.001, 0), axis = SketchEntity(.line(start, end), construction: true)
        var draft = SketchDraft(entities: [axis])
        try draft.rectangle(Point2(1_000, 2), Point2(1_003, 4))
        let bodies = try await geometry.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let shape = try XCTUnwrap(bodies.first?.solid)
        let measured = try await geometry.properties(of: shape)
        XCTAssertEqual(bodies.count, 1)
        XCTAssertEqual(measured.volume, 36 * .pi, accuracy: 1e-8)
        draft.entities[0].curve = .line(start, Point2(1_000.00099, 0))
        try await expectGeometryFailure("The construction axis is genuinely below the minimum.") { _ = try await geometry.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi) } verify: { XCTAssertEqual($0.fields, [.axis]) }
    }

    func testSmallConstrainedLineIsIndependentOfDistantGeometry() throws {
        let small = SketchEntity(.line(.zero, Point2(0.01, 0)))
        let distant = SketchEntity(.line(Point2(99_999, 0), Point2(100_000, 0)))
        let line = SketchRef(small.id, .entity), start = SketchRef(small.id, .start)
        let sketch = SketchDraft(entities: [small, distant], constraints: [.init(.fixPoint, [start], .point(.zero)),
            .init(.horizontal, [line]), .init(.length, [line], .scalar(0.01))
        ])
        XCTAssertEqual(try SketchSolver().solve(sketch).status, .underconstrained)
    }

    func testThreeCoincidentCentersCanSeedAnEquilateralTriangle() throws {
        let entities = (0..<3).map { _ in SketchEntity(.circle(center: .zero, radius: 1)) }
        let centers = entities.map { SketchRef($0.id, .center) }
        let constraints = centers.indices.map {
            SketchConstraint(.distance, [centers[$0], centers[($0 + 1) % centers.count]], .scalar(5))
        }
        let result = try SketchSolver().solve(SketchDraft(entities: entities, constraints: constraints))
        XCTAssertTrue(result.status.accepted)
        XCTAssertLessThanOrEqual(result.linearResidual, 1e-5)
    }

    func testPlanarFrameNormalizesANonUnitNormal() throws {
        let frame = try SketchFrame.planar(origin: SIMD3(0, 0, 1), normal: SIMD3(0, 0, 2), preserving: nil)
        XCTAssertEqual(frame.origin, SIMD3(0, 0, 1))
        XCTAssertEqual(simd_length(frame.normal), 1, accuracy: 1e-10)
    }

    func testPackageSaveDoesNotReplaceAnUnrelatedDirectory() async throws {
        let file = try temporaryFolder().appendingPathComponent("Existing.maccad", isDirectory: true)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let unrelated = file.appendingPathComponent("Keep Me.txt"), contents = Data("User's existing contents".utf8)
        try contents.write(to: unrelated)
        let new = PartPackage(manifest: PartManifest(occt: "8.0.2"))
        do {
            try await NativePackage.save(new, to: file)
            XCTFail("Save must not replace an unrelated directory")
        } catch { XCTAssertEqual(try Data(contentsOf: unrelated), contents) }
        let packageURL = file.deletingLastPathComponent().appendingPathComponent("Actual.maccad")
        try await NativePackage.save(new, to: packageURL)
        let notes = packageURL.appendingPathComponent("Notes.txt")
        try contents.write(to: notes)
        do {
            try await NativePackage.save(new, to: packageURL)
            XCTFail("An otherwise valid destination with unrecognized user files must remain intact")
        } catch { XCTAssertEqual(try Data(contentsOf: notes), contents) }
    }

    @MainActor func testOpeningTheSameRevisionInvalidatesItsOldCandidate() async throws {
        let history = makeHistory(), base = history.current
        var changed = base.package
        changed.manifest.displayLengthUnit = .inch
        let candidate = try await history.prepare(changed)
        history.open(base)
        XCTAssertThrowsError(try history.commit(candidate))
        XCTAssertEqual(history.current.package.manifest.displayLengthUnit, .mm)
        XCTAssertFalse(history.canUndo)
    }

    @MainActor func testSharedCurvePairReferencesEachLongitudinalEdgeByItsSketchEndpoints() async throws {
        let frame = SketchFrame(.xy), arc = SketchEntity(.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi))
        let chord = SketchEntity(.line(Point2(5, 0), Point2(-5, 0))), history = makeHistory()
        let profile = try await add(.sketch(.init(frame: frame, draft: SketchDraft(entities: [arc, chord]))), inputs: [.datum(.xy)], to: history)
        let extrude = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        let original = try firstBody(in: history), solid = original.scene.solid, mesh = original.scene.mesh
        let longitudinal = try mesh.edges.compactMap { edge -> (key: String, x: Double)? in
            let endpoints = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            guard endpoints.contains(where: { $0.z < 1e-5 }), endpoints.contains(where: { $0.z > 7.99 }) else { return nil }
            return (try XCTUnwrap(mesh.edgeReferences[edge.key]), try XCTUnwrap(endpoints.first).x)
        }.sorted { $0.x < $1.x }
        XCTAssertEqual(longitudinal.count, 2)
        XCTAssertEqual(Set(longitudinal.map(\.key)).count, 2)
        for edge in longitudinal {
            let (length, location) = try await geometry.measure(solid, key: edge.key, kind: .length)
            XCTAssertEqual(length, 8, accuracy: 1e-8)
            XCTAssertEqual(location.x, edge.x, accuracy: 1e-8)
        }
        let entities = [arc.id, chord.id].sorted().map { "\"\($0)\"" }.joined(separator: ",")
        let legacy = "[\"profile\",\"lateral\",[\(entities)]]"
        let absoluteLegacyKey = "shape/" + SHA256.hash(data: Data(legacy.utf8)).map { String(format: "%02x", $0) }.joined()
        try await assertGeometryFailure("The legacy ambiguous key must never bind to one endpoint.") { _ = try await geometry.measure(solid, key: absoluteLegacyKey, kind: .length) } verify: { XCTAssertEqual($0.kind, .reference) }
        let selected = try XCTUnwrap(longitudinal.first)
        let chamfer = try await add(.chamfer(0.4), inputs: [.target(original.version), .edge(original.version, selected.key)], to: history)
        try await edit(history, editing: profile.id, checkDownstream: true) {
            let largerArc = SketchEntity(.arc(center: .zero, radius: 6, startAngle: 0, sweep: .pi), id: arc.id)
            let largerChord = SketchEntity(.line(Point2(6, 0), Point2(-6, 0)), id: chord.id)
            $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: SketchDraft(entities: [largerChord, largerArc])))
        }
        let reopened = try await roundTrip(history, named: "Reordered Arc.maccad")
        XCTAssertEqual(reopened.states[chamfer.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, chamfer.inputs)
        let replayed = try XCTUnwrap(reopened.versions[original.version])
        for (edge, expected) in zip(longitudinal, [-6.0, 6.0]) {
            let (length, location) = try await geometry.measure(replayed.scene.solid, key: edge.key, kind: .length)
            XCTAssertEqual(length, 8, accuracy: 1e-8)
            XCTAssertEqual(location.x, expected, accuracy: 1e-8)
        }
        let beveled = try firstBody(in: reopened)
        XCTAssertLessThan(beveled.scene.properties.volume, replayed.scene.properties.volume)
    }

    func testAVisibleForegroundFaceOccludesAnotherTargetBody() async throws {
        var square = try SketchDraft.rectangle(.zero, Point2(20, 20))
        func body(at z: Double, thickness: Double = 5) async throws -> EvaluatedBody {
            let frame = SketchFrame(origin: SIMD3(0, 0, z), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let models = try await geometry.extrude(square, frame: frame, distance: thickness)
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()),
                                 scene: try await geometry.scene(for: XCTUnwrap(models.first?.solid)))
        }
        let back = try await body(at: 0)
        let front = try await body(at: 10)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: .zero, maximum: SIMD3(20, 20, 15))
        let point = SIMD2<Float>(120, 120), size = CGSize(width: 240, height: 240)
        XCTAssertNil(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front], kind: .face, target: back.version))
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front],
                                         kind: .face, target: nil)?.version, front.version)
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front],
                                         kind: .body, target: nil)?.version, front.version)
        XCTAssertNil(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, front], kind: .body, target: back.version))
        let coincident = try await body(at: 10)
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [front, coincident],
                                         kind: .body, target: nil)?.version, coincident.version)
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [coincident, front],
                                         kind: .body, target: nil)?.version, front.version)
        let cover = try await body(at: 5.001, thickness: 0.001)
        XCTAssertNil(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, cover], kind: .face, target: back.version))
        XCTAssertEqual(ViewportPick.find(point: point, size: size, camera: camera, bodies: [back, cover],
                                         kind: .face, target: nil)?.version, cover.version)
    }

    @MainActor func testPickingTheAssemblyFixtureAndADenseSolid() async throws {
        let document = try await openSTEPDocument(at: fixtures.appendingPathComponent("Performance/plates-100-v1.step"))
        XCTAssertEqual(document.part.visibleBodies.count, 100)
        let size = CGSize(width: 1440, height: 900), clock = ContinuousClock()
        func measure(_ name: String, bodies: [EvaluatedBody], camera: Camera, points: [(SIMD3<Double>, BodyVersion)]) {
            var times: [Double] = []
            for (location, version) in points {
                let point = camera.screenPoint(location, in: size), start = clock.now
                let pick = ViewportPick.find(point: point, size: size, camera: camera, bodies: bodies, kind: nil, target: nil)
                let duration = start.duration(to: clock.now).components
                times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
                XCTAssertEqual(pick?.version, version)
                XCTAssertEqual(pick?.kind, .face)
            }
            let triangles = bodies.reduce(0) { $0 + $1.scene.mesh.faceKeys.count }
            print("Pick benchmark \(name) triangles=\(triangles) median ms=\(times.sorted()[times.count / 2])")
        }
        var camera = document.camera
        camera.angles = Camera.Orientation.top.angles
        let assembly = document.part.visibleBodies
        measure("plates-100", bodies: assembly, camera: camera, points: assembly.prefix(24).map { body in
            let p = body.scene.properties
            return (SIMD3((p.minimum.x + p.maximum.x) / 2, (p.minimum.y + p.maximum.y) / 2, p.maximum.z), body.version)
        })
        let viewport = try DrawableViewport(document: document)
        viewport.update(increasedContrast: false, light: false)
        let uploads = viewport.meshUploadCount
        XCTAssertEqual(uploads, 1)
        var updates: [Double] = []
        for body in assembly.prefix(24) {
            document.selectBody(body.id)
            let start = clock.now
            viewport.update(increasedContrast: false, light: false)
            let duration = start.duration(to: clock.now).components
            updates.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
        }
        print("Selection update benchmark plates-100 median ms=\(updates.sorted()[updates.count / 2])")
        let imported = try XCTUnwrap(document.part.package.manifest.features.first { $0.outputs.count == assembly.count })
        var groupUpdates: [Double] = []
        for body in assembly.prefix(12) {
            document.selectFeature(imported.id)
            let start = clock.now
            viewport.update(increasedContrast: false, light: false)
            let elapsed = start.duration(to: clock.now).components
            groupUpdates.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            XCTAssertEqual(viewport.highlightedBodyIndices, IndexSet(assembly.indices))
            document.selectBody(body.id)
            viewport.update(increasedContrast: false, light: false)
            XCTAssertEqual(viewport.highlightedBodyIndices.count, 1)
        }
        print("Group selection benchmark plates-100 median ms=\(groupUpdates.sorted()[groupUpdates.count / 2])")
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        document.beginCommand(.boolean)
        document.setCommandBody(assembly.last?.version, for: .target)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploads, "Role colors reuse the input buffers.")
        document.cancelEditing()
        document.toggleBodyVisibility(assembly[0].id)
        await document.waitUntilIdle()
        XCTAssertFalse(document.isWorking)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploads + 1, "Changing visibility updates the displayed mesh list.")
        let axis = SketchEntity(.line(Point2(0, -30), Point2(0, 30)), construction: true)
        let profile = SketchDraft(entities: [SketchEntity(.arc(center: .zero, radius: 25, startAngle: -.pi / 2, sweep: .pi)),
            SketchEntity(.line(Point2(0, 25), Point2(0, -25))), axis
        ])
        let solids = try await geometry.revolve(profile, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let solid = try XCTUnwrap(solids.first?.solid)
        let properties = try await geometry.properties(of: solid)
        let mesh = try await geometry.mesh(for: solid, linear: 0.003, angular: 0.035)
        XCTAssertGreaterThan(mesh.faceKeys.count, 10_000)
        let dense = EvaluatedBody(version: BodyVersion(CADID(), CADID()),
                                  scene: SolidScene(solid: solid, properties: properties, mesh: mesh))
        camera.fit(minimum: properties.minimum, maximum: properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        measure("dense sphere", bodies: [dense], camera: camera, points: (0..<24).map { index in
            let x = Double(index % 6) * 3 - 7.5, y = Double(index / 6) * 2.5 - 3.75
            return (SIMD3(x, y, sqrt(25 * 25 - x * x - y * y)), dense.version)
        })
    }

    func testLinePickingFindsVisibleFragmentsBesideCoveringBodies() async throws {
        let target = try await boxPlate(from: .zero, to: Point2(100, 40), start: 0, thickness: 1)
        let cover = try await boxPlate(from: Point2(0, -5), to: Point2(50, 5), start: 2, thickness: 2)
        let farCover = try await boxPlate(from: Point2(51, -5), to: Point2(100, 5), start: 2, thickness: 2)
        let bridge = try await boxPlate(from: Point2(49, -6), to: Point2(52, 6), start: 2, thickness: 2)
        var camera = Camera()
        camera.fit(minimum: SIMD3(0, -6, 0), maximum: SIMD3(100, 40, 4))
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 640, height: 640), boundary = camera.screenPoint(SIMD3<Float>(50, 0, 1), in: size)
        let bodies = [target, cover, farCover]
        func pick(_ displacement: Float, from bodies: [EvaluatedBody]) -> SceneDocument.Pick? {
            ViewportPick.find(point: boundary + SIMD2(displacement, 0), size: size, camera: camera, bodies: bodies,
                              kind: .edge, target: target.version, persistentEdgesOnly: true)
        }
        let edge = try XCTUnwrap(pick(-3, from: [target]))
        XCTAssertEqual(pick(1, from: bodies), edge)
        XCTAssertEqual(pick(-3, from: bodies), edge)
        XCTAssertEqual(pick(-7.99, from: bodies), edge)
        XCTAssertNil(pick(-8.01, from: bodies))
        XCTAssertNil(pick(-3, from: bodies + [bridge]))
        let reference = ViewportSketchPath.Reference(profile: CADID(), entity: CADID(), isAxis: false)
        let path = ViewportSketchPath(reference: reference, points: [SIMD3(0, 0, 1.5), SIMD3(100, 0, 1.5)])
        let drawnSketch = ViewportPick.findSelection(point: boundary + SIMD2(-3, 0), size: size, camera: camera, bodies: bodies,
                                                     sketches: [path], sketchesOnly: true)
        XCTAssertEqual(drawnSketch, .sketch(reference))
    }

    func testFaceOnlyToolsCanPickTheVisibleSilhouetteWithinEightPoints() async throws {
        let body = try await boxPlate(from: .zero, to: Point2(100, 80), start: 0, thickness: 10)
        let minimum = body.scene.properties.minimum, maximum = body.scene.properties.maximum
        var camera = Camera()
        camera.fit(minimum: minimum, maximum: maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 512, height: 512)
        let rim = SIMD3<Float>(Float(maximum.x), Float((minimum.y + maximum.y) / 2), Float(maximum.z))
        func pick(_ offset: Float, kind: SceneDocument.Pick.Kind? = nil) -> SceneDocument.Pick? {
            let x = camera.screenPoint(rim, in: size).x
            return ViewportPick.find(point: SIMD2(x + offset, 256), size: size, camera: camera, bodies: [body],
                                     kind: kind, target: nil, planarFacesOnly: kind == .face)
        }
        for projection in Camera.Projection.allCases {
            camera.projection = projection
            let location = try XCTUnwrap(pick(7.9, kind: .face)?.location)
            XCTAssertEqual(location.x, maximum.x, accuracy: 0.0001)
            XCTAssertEqual(location.z, maximum.z, accuracy: 0.0001)
            XCTAssertNil(pick(8.1, kind: .face))
            XCTAssertEqual(pick(-0.9)?.kind, .edge)
            XCTAssertEqual(pick(-1.1)?.kind, .face)
        }
    }

    func testFilteredFacePickingFindsAnOpeningInsideAProjectedTriangle() async throws {
        let target = try await boxPlate(from: .zero, to: Point2(100, 40), start: 0, thickness: 1)
        // The aperture is wholly inside one triangle of the target's top face.
        let covers = try await [boxPlate(from: .zero, to: Point2(60, 40), start: 2, thickness: 2),
                                boxPlate(from: Point2(61, 0), to: Point2(100, 40), start: 2.2, thickness: 3.8),
                                boxPlate(from: Point2(60, 0), to: Point2(61, 8), start: 2.4, thickness: 5.6),
                                boxPlate(from: Point2(60, 9), to: Point2(61, 40), start: 2.6, thickness: 7.4)]
        let bodies = [target] + covers, plane = ViewportSection(axis: .z, offset: 3, keepPositive: false)
        var caps: [ViewportSectionGeometry.Slice] = []
        for cover in covers {
            let section = try await geometry.section(of: cover.scene.solid, origin: plane.origin, normal: plane.normal)
            caps.append(.init(body: cover.version, surface: try XCTUnwrap(section)))
        }
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: SIMD3(100, 40, 10))
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 640, height: 640), opening = camera.screenPoint(SIMD3<Float>(60.5, 8.5, 1), in: size)
        let side = camera.screenPoint(SIMD3<Float>(60, 8.5, 1), in: size)
        let corner = camera.screenPoint(SIMD3<Float>(60, 8, 1), in: size)
        func pick(_ point: SIMD2<Float>, from models: [EvaluatedBody], clipped: Bool = false) -> SceneDocument.Pick? {
            ViewportPick.find(point: point, size: size, camera: camera, bodies: models, kind: .face, target: target.version,
                              split: clipped ? 0.5 : nil, section: clipped ? plane : nil,
                              sectionSurfaces: clipped ? caps : [], planarFacesOnly: true)
        }
        func useLocation(_ hit: SceneDocument.Pick?, _ expected: SIMD3<Double>, tolerance: Double = 1e-5) throws {
            let location = try XCTUnwrap(hit?.location)
            assertDistance(location, expected, accuracy: tolerance)
        }
        for clipped in [false, true] {
            let face = try XCTUnwrap(pick(opening, from: bodies, clipped: clipped))
            let beside = pick(side + SIMD2(-3, 0), from: bodies, clipped: clipped)
            let diagonal = pick(corner + SIMD2(-3, -3), from: bodies, clipped: clipped)
            XCTAssertEqual(beside, face)
            XCTAssertEqual(diagonal, face)
            try useLocation(beside, SIMD3(60, 8.5, 1))
            try useLocation(diagonal, SIMD3(60, 8, 1))
            XCTAssertEqual(pick(side + SIMD2(-7.99, 0), from: bodies, clipped: clipped), face)
            XCTAssertNil(pick(side + SIMD2(-8.01, 0), from: bodies, clipped: clipped))
        }
        let plug = try await boxPlate(from: Point2(59, 7), to: Point2(62, 10), start: 3, thickness: 6)
        XCTAssertNil(pick(opening, from: bodies + [plug]))
        let ramp = SketchDraft.polygon([.zero, Point2(100, 0), Point2(0, 2.5)])
        let wedge = try await geometry.extrude(ramp, frame: SketchFrame(.xz), start: -40, distance: 40)
        let wedgeScene = try await geometry.scene(for: XCTUnwrap(wedge.first?.solid))
        let slopedCover = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: wedgeScene)
        let front = pick(side + SIMD2(1, 0), from: [target, slopedCover])
        let crossing = pick(side + SIMD2(-3, 0), from: [target, slopedCover])
        XCTAssertNotNil(front)
        XCTAssertEqual(crossing, front)
        try useLocation(crossing, SIMD3(60, 8.5, 1), tolerance: 0.02)
    }

    @MainActor func testDatumPickUsesVisiblePlaneInteriorOutlineAndEightPointRadius() async throws {
        let size = CGSize(width: 512, height: 512)
        let datums = DatumPlane.allCases.map { ViewportDatum(plane: $0, halfWidth: 10) }
        let solid = try await geometry.box(width: 8, depth: 8, height: 5)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await geometry.scene(for: solid))
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        for lens in Camera.Projection.allCases {
            camera.projection = lens
            let corner = camera.screenPoint(SIMD3<Float>(10, 6, 0), in: size)
            XCTAssertEqual(ViewportPick.findSelection(point: corner + SIMD2(7.9, 0), size: size, camera: camera,
                                                       bodies: [], datums: datums, kind: .face), .datum(.xy))
            XCTAssertNil(ViewportPick.findSelection(point: corner + SIMD2(8.1, 0), size: size, camera: camera,
                                                     bodies: [], datums: datums, kind: .face))
            let exposed = camera.screenPoint(SIMD3<Float>(-6, -6, 0), in: size)
            XCTAssertEqual(ViewportPick.findSelection(point: exposed, size: size, camera: camera, bodies: [body],
                                                       datums: datums, kind: .face), .datum(.xy))
            XCTAssertNil(ViewportPick.findSelection(point: exposed, size: size, camera: camera, bodies: [body],
                                                     datums: datums, kind: .edge))
            let cursor = camera.screenPoint(SIMD3<Float>(4, 4, 0), in: size)
            guard case .solid(let visible)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                          bodies: [body], datums: datums, kind: .face) else {
                return XCTFail("The solid face should occlude the datum plane.")
            }
            XCTAssertEqual(visible.version, body.version)
            XCTAssertEqual(try XCTUnwrap(visible.location).z, 5, accuracy: 1e-4)
        }
        camera.projection = .orthographic
        let edgeOn = camera.screenPoint(SIMD3<Float>(5, 0, 0), in: size)
        XCTAssertEqual(ViewportPick.findSelection(point: edgeOn, size: size, camera: camera, bodies: [],
                                                   datums: datums, kind: .face), .datum(.xz))
    }

    @MainActor func testCancelSketchRestoresTheCommittedSelectionAfterSolidInspection() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let profile = Feature.sketch(draft), extrusion = Feature.extrude(profile.id, distance: 8)
        try await append([profile, extrusion], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let body = try firstBody(in: document.part), revision = document.part.package.manifest.revision
        document.orient(.right, animated: false)
        let camera = document.camera
        document.selectFeature(profile.id)
        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.sketch?.id, profile.id)
        document.switchWorkspace(to: .solid)
        document.selectBody(body.id)
        document.orient(.top, animated: false)
        document.switchWorkspace(to: .sketch)
        document.cancelSketchEditing()
        XCTAssertEqual(document.selectedFeature, profile.id)
        XCTAssertNil(document.selectedBody)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.camera, camera)
        let mesh = body.scene.mesh
        let key = try XCTUnwrap(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let face = SceneDocument.Pick(kind: .face, version: body.version, key: key)
        document.selectCurrent(face)
        document.beginSketch(onFace: true)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.support, .face(body.version, key), document.error ?? "")
        document.switchWorkspace(to: .solid)
        document.selectFeature(extrusion.id)
        document.switchWorkspace(to: .sketch)
        document.cancelSketchEditing()
        XCTAssertNil(document.selectedFeature)
        XCTAssertEqual(document.selectedBody, body.id)
        XCTAssertEqual(document.picks, [face])
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        var newDraft = try SketchDraft.rectangle(Point2(10, 10), Point2(20, 20))
        let newSketch = SketchSession(frame: frame, support: .datum(.xy), draft: newDraft)
        document.showSketch(newSketch)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")
        XCTAssertEqual(document.selectedFeature, newSketch.id)
        XCTAssertNil(document.selectedBody)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.camera, camera)
    }

    @MainActor func testPickingSketchSupportKeepsTheCameraAndPersistsTheDatum() async throws {
        let folder = try temporaryFolder(), document = try makeDocument(recoveryRoot: folder)
        document.orient(.right, animated: false)
        let size = CGSize(width: 512, height: 512), camera = document.camera.matrix(aspect: 1)
        let orientation = document.camera.angles, idleGeneration = document.viewportGeneration
        document.chooseSketchPlane()
        document.orient(.top, animated: false)
        document.selectSketchSupport(.datum(.xy), generation: idleGeneration)
        XCTAssertNil(document.sketch)
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), camera)
        XCTAssertFalse(document.editing)
        XCTAssertFalse(document.canUndo)
        document.chooseSketchPlane()
        let clip = document.camera.matrix(aspect: 1) * SIMD4<Float>(0, 7, 7, 1)
        let cursor = SIMD2(clip.x / clip.w + 1, clip.y / clip.w + 1) * 256
        let support = try XCTUnwrap(ViewportPick.findSelection(point: cursor, size: size, camera: document.camera,
                                                               bodies: [], datums: document.sketchSupportDatums, kind: .face))
        XCTAssertEqual(support, .datum(.yz))
        document.selectSketchSupport(support, generation: document.viewportGeneration)
        XCTAssertEqual(document.sketch?.frame, SketchFrame(.yz))
        XCTAssertFalse(document.isChoosingSketchPlane)
        document.editSketch { try $0.rectangle(.zero, Point2(20, 12)) }
        document.finishSketch()
        try await waitUntil { !(document.editing) }
        XCTAssertFalse(document.editing, document.error ?? "")
        XCTAssertEqual(document.camera.angles, orientation)
        let feature = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(feature.inputs, [.datum(.yz)])
        document.beginCommand(.extrude)
        await document.applyCommand { $0.amount = "6" }
        try await reopenSaved(document, in: folder, named: "YZ support.maccad")
        XCTAssertEqual(document.part.states[feature.id], .valid)
        let body = try firstBody(in: document.part)
        XCTAssertEqual(body.scene.properties.maximum, SIMD3<Double>(6, 20, 12))
        XCTAssertEqual(body.scene.properties.volume, 1440, accuracy: 1e-6)
        document.orient(.right, animated: false)
        document.chooseSketchPlane()
        let facePoint = document.camera.matrix(aspect: 1) * SIMD4<Float>(6, 10, 6, 1)
        let faceCursor = SIMD2(facePoint.x / facePoint.w + 1, facePoint.y / facePoint.w + 1) * 256
        let face = try XCTUnwrap(ViewportPick.findSelection(point: faceCursor, size: size, camera: document.camera,
                                                            bodies: [body], datums: document.sketchSupportDatums,
                                                            kind: .face, planarFacesOnly: true))
        guard case .solid(let pickedFace) = face else { return XCTFail("Expected the visible extruded face.") }
        document.selectSketchSupport(face, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.support, .face(body.version, pickedFace.key))
        XCTAssertFalse(document.isChoosingSketchPlane)
        document.cancelEditing()
        XCTAssertFalse(document.canUndo)
    }

    func testSolidViewportSketchPathsRespectDepthAndTakePrecedenceOverEdges() async throws {
        let solid = try await geometry.box(width: 30, depth: 20, height: 5)
        let scene = try await geometry.scene(for: solid)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        let reference = ViewportSketchPath.Reference(profile: CADID(), entity: CADID(), isAxis: false)
        let size = CGSize(width: 512, height: 512)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        for progress: Float in [0, 0.5, 1] {
            camera.interpolateProjection(to: .perspective, from: 0, progress: progress)
            let centerOfEdge = SIMD3<Float>(0, 10, 5), clip = camera.matrix(aspect: 1) * SIMD4(centerOfEdge, 1)
            let cursor = SIMD2(clip.x / clip.w + 1, clip.y / clip.w + 1) * 256
            let onEdge = ViewportSketchPath(reference: reference, points: [SIMD3(0, 5, 5), SIMD3(0, 15, 5)])
            let hit = ViewportPick.findSelection(point: cursor, size: size, camera: camera, bodies: [body], sketches: [onEdge])
            XCTAssertEqual(hit, .sketch(reference))
            let hidden = ViewportSketchPath(reference: reference, points: [SIMD3(15, 4, 0), SIMD3(15, 16, 0)])
            XCTAssertNil(ViewportPick.findSelection(point: SIMD2(256, 256), size: size, camera: camera, bodies: [body],
                                                    sketches: [hidden], sketchesOnly: true))
            XCTAssertNil(ViewportPick.findSelection(point: cursor + SIMD2<Float>(8.2, 0), size: size, camera: camera,
                                                    bodies: [], sketches: [onEdge], sketchesOnly: true))
        }
    }

    @MainActor func testNearFullRevolveKeepsRepresentableCapsAndRejectsCollapsedEdits() async throws {
        let frame = SketchFrame(.xy), axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        var section = SketchDraft(entities: [axis])
        try section.rectangle(Point2(10, 0), Point2(30, 10))
        let turn = 2 * Double.pi, partial = turn - 2e-12, collapsed = turn - 8e-13
        for sign in [-1.0, 1.0] {
            let partialOutputs = try await geometry.revolve(section, frame: frame, axis: axis.id, angle: sign * partial)
            let swept = try XCTUnwrap(partialOutputs.first), keys = try XCTUnwrap(swept.sweepCaps)
            XCTAssertNotEqual(keys.start, keys.end)
            let start = try await geometry.frame(of: keys.start, on: swept.solid)
            let end = try await geometry.frame(of: keys.end, on: swept.solid)
            XCTAssertEqual(start.normal.z, sign, accuracy: 1e-8)
            XCTAssertEqual(end.normal.z, -sign, accuracy: 1e-8)
            let properties = try await geometry.properties(of: swept.solid)
            XCTAssertEqual(properties.volume, 4_000 * partial, accuracy: 2e-10)
            let fullOutputs = try await geometry.revolve(section, frame: frame, axis: axis.id, angle: sign * turn)
            let full = try XCTUnwrap(fullOutputs.first)
            XCTAssertNil(full.sweepCaps)
            let fullProperties = try await geometry.properties(of: full.solid)
            XCTAssertEqual(fullProperties.volume, 4_000 * turn, accuracy: 2e-10)
        }
        let history = makeHistory(), profile = Feature.sketch(section)
        let sweep = Feature(.revolve(.init(angle: partial, axisEntityId: axis.id)), inputs: [.profile(profile.id)])
        try await append([profile, sweep], to: history)
        let original = try firstBody(in: history)
        let output = try XCTUnwrap(history.current.package.manifest.features[1].outputs.first)
        let originalCaps = try XCTUnwrap(output.sweepCaps)
        let support = try await geometry.frame(of: originalCaps.start, on: original.scene.solid)
        var detail = try SketchDraft.rectangle(Point2(15, 2), Point2(20, 5))
        let dependent = try await add(.sketch(.init(frame: support, draft: detail)), inputs: [.face(original.version, originalCaps.start)], to: history)
        let committed = history.current.package
        for sign in [-1.0, 1.0] {
            var edit = committed
            edit.manifest.features[1].parameters = .revolve(.init(angle: sign * collapsed, axisEntityId: axis.id))
            try await assertGeometryFailure("A collapsed partial sweep must fail before publication.") {
                _ = try await history.prepare(edit, editing: sweep.id)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .invalidInput)
                XCTAssertEqual(failure.fields, [.amount])
                XCTAssertTrue(failure.message.contains("separate end faces"))
            }
            XCTAssertEqual(history.current.package.manifest, committed.manifest)
            XCTAssertEqual(history.current.states[dependent.id], .valid)
            XCTAssertTrue(history.current.bodies.first?.scene.solid === original.scene.solid)
        }
        let file = try temporaryFolder().appendingPathComponent("Partial turn.maccad")
        try await NativePackage.save(committed, to: file)
        let replayed = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(replayed.bodies.first?.version, original.version)
        XCTAssertEqual(replayed.package.manifest.features[1].outputs.first?.sweepCaps, originalCaps)
        XCTAssertEqual(replayed.states[dependent.id], .valid)
    }

    @MainActor func testRevolveNewBodyAllowsContactAndRejectsOverlappingOutputs() async throws {
        let frame = SketchFrame(.xy), axis = SketchEntity(.line(Point2(0, -5), Point2(0, 15)), construction: true)
        var symmetric = SketchDraft(entities: [axis])
        try symmetric.rectangle(Point2(10, 0), Point2(20, 10))
        try symmetric.rectangle(Point2(-20, 0), Point2(-10, 10))
        // Quarter turns are separate. Half turns share faces, but have disjoint interiors.
        for angle in [Double.pi / 2, Double.pi] {
            let outputs = try await geometry.revolve(symmetric, frame: frame, axis: axis.id, angle: angle)
            XCTAssertEqual(outputs.count, 2)
            XCTAssertEqual(Set(outputs.map(\.profileKey)).count, 2)
            for output in outputs {
                let measured = try await geometry.properties(of: output.solid)
                XCTAssertEqual(measured.volume, 1_500 * angle, accuracy: 1e-6)
            }
        }
        // Even overlapping world bounds can enclose separate radial bands.
        var bands = SketchDraft(entities: [axis])
        try bands.rectangle(Point2(10, 0), Point2(20, 10))
        try bands.rectangle(Point2(30, 0), Point2(35, 10))
        let disjoint = try await geometry.revolve(bands, frame: frame, axis: axis.id, angle: 2 * Double.pi)
        XCTAssertEqual(disjoint.count, 2)
        for angle in [3 * Double.pi / 2, 2 * Double.pi] {
            try await assertGeometryFailure("Positive-volume overlap must reject the whole New Body sweep.") {
                _ = try await geometry.revolve(symmetric, frame: frame, axis: axis.id, angle: angle)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology)
                XCTAssertEqual(failure.fields, [.profile])
                XCTAssertTrue(failure.message.contains("overlap"))
            }
        }
        let tools = try await geometry.revolve(symmetric, frame: frame, axis: axis.id, angle: 2 * Double.pi, mode: .join, outputs: [])
        XCTAssertEqual(tools.count, 2)
        let history = makeHistory()
        let sketch = try await add(.sketch(.init(frame: frame, draft: symmetric)), inputs: [.datum(.xy)], to: history)
        let feature = try await add(.revolve(.init(angle: .pi / 2, axisEntityId: axis.id)), inputs: [.profile(sketch.id)], to: history)
        let committed = history.current.package.manifest, committedBodies = history.current.bodies.map(\.id)
        var overlapping = history.current.package
        overlapping.manifest.features[1].parameters = .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id))
        try await assertGeometryFailure("An invalid edit must be rejected before it can be applied.") { _ = try await history.prepare(overlapping, editing: feature.id) } verify: { XCTAssertEqual($0.kind, .unsupportedTopology) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertEqual(history.current.bodies.map(\.id), committedBodies)
        // Older manifests with this geometry retain their identities, but fail normal replay.
        let replayed = try await history.prepareOpen(overlapping)
        guard case .failed(let message)? = replayed.states[feature.id] else {
            return XCTFail("Expected an older overlapping sweep to fail during replay.")
        }
        XCTAssertTrue(message.contains("overlap"))
        XCTAssertTrue(replayed.bodies.isEmpty)
        XCTAssertEqual(replayed.package.manifest.bodies.map(\.id), committedBodies)
    }

    func testRevolveFindsThinOverlapAboveHalfTurnWithoutFillingSectionHoles() async throws {
        let rotation = 0.7, tilt = 0.9
        let remote = SketchFrame(origin: SIMD3(69_000, 23_456, -22_222), xDirection: SIMD3(cos(rotation), sin(rotation), 0),
                                 yDirection: SIMD3(-sin(rotation) * cos(tilt), cos(rotation) * cos(tilt), sin(tilt)))
        let axis = SketchEntity(.line(Point2(3, -5), Point2(3, 15)), construction: true)
        var mirrored = SketchDraft(entities: [axis])
        try mirrored.rectangle(Point2(13, 0), Point2(23, 10))
        try mirrored.rectangle(Point2(-17, 0), Point2(-7, 10))
        var hollow = SketchDraft(entities: [axis])
        try hollow.positionedCircle(center: Point2(18, 5), radius: 4)
        try hollow.positionedCircle(center: Point2(18, 5), radius: 2)
        try hollow.positionedCircle(center: Point2(-12, 5), radius: 1)
        let beyondHalfTurn = Double.pi + 1e-8
        for frame in [SketchFrame(.xy), remote] {
            for sign in [-1.0, 1.0] {
                let touching = try await geometry.revolve(mirrored, frame: frame, axis: axis.id, angle: sign * .pi)
                XCTAssertEqual(touching.count, 2)
                for body in touching {
                    let volume = try await geometry.properties(of: body.solid).volume
                    XCTAssertEqual(volume, 1_500 * .pi, accuracy: 1e-6)
                }
                // The two 1e-8-rad overlap wedges each have 0.000015 mm³ of common volume.
                try await expectGeometryFailure("Positive-volume overlap must reject both New Body outputs.") {
                    _ = try await geometry.revolve(mirrored, frame: frame, axis: axis.id, angle: sign * beyondHalfTurn)
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .unsupportedTopology)
                    XCTAssertEqual(failure.fields, [.profile])
                    XCTAssertTrue(failure.message.contains("overlap"), failure.message)
                }
                let separate = try await geometry.revolve(hollow, frame: frame, axis: axis.id, angle: sign * beyondHalfTurn)
                var volumes: [Double] = []
                for body in separate { volumes.append(try await geometry.properties(of: body.solid).volume) }
                XCTAssertEqual(volumes.count, 2)
                for (actual, factor) in zip(volumes.sorted(), [15.0, 180.0]) {
                    XCTAssertEqual(actual, factor * .pi * beyondHalfTurn, accuracy: 1e-6)
                }
            }
        }
    }

    @MainActor func testHistoricalExtrudeFittingUsesEarlierSketchesWhilePreviewIncludesLaterVisibleSketches() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        var profileDraft = try SketchDraft.rectangle(.zero, Point2(10, 6))
        let profile = try await add(.sketch(.init(frame: frame, draft: profileDraft)), inputs: [.datum(.xy)], to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        var laterDraft = try SketchDraft.rectangle(Point2(90, 0), Point2(110, 6))
        let later = try await add(.sketch(.init(frame: frame, draft: laterDraft)), inputs: [.datum(.xy)], to: history)
        let document = try await saveAndOpenDocument(history, named: "Historical Input Overlays.maccad", assertNoError: false)
        func displayedProfiles() -> Set<CADID> { Set(document.viewportSketches.map(\.reference.profile)) }
        XCTAssertEqual(displayedProfiles(), [later.id])
        document.editFeature(extrusion.id)
        XCTAssertEqual(document.command?.profile, profile.id)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(displayedProfiles(), [profile.id])
        document.fit()
        XCTAssertEqual(document.camera.center, SIMD3(5, 3, 0))
        await document.previewAndAssert()
        XCTAssertEqual(displayedProfiles(), [later.id])
        document.showCommandInputs()
        XCTAssertEqual(displayedProfiles(), [profile.id])
        document.cancelEditing()
        XCTAssertEqual(displayedProfiles(), [later.id])
        XCTAssertFalse(document.dirty)
    }

    @MainActor func testViewportSketchSelectionDrivesExtrudeAndRevolve() async throws {
        let history = makeHistory()
        var section = SketchDraft()
        let edges = try section.rectangle(.zero, Point2(12, 6))
        let firstAxis = SketchEntity(.line(Point2(-3, -2), Point2(-3, 8)), construction: true)
        let secondAxis = SketchEntity(.line(Point2(-8, -2), Point2(-8, 8)), construction: true)
        section.entities += [firstAxis, secondAxis]
        let profile = try await add(Feature.sketch(section), to: history)
        let other = try await add(Feature.rectSketch(Point2(20, 0), Point2(28, 9)), to: history)
        let folder = try temporaryFolder(), file = folder.appendingPathComponent("Viewport profiles.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: folder, assertNoError: false)
        let outline = try XCTUnwrap(document.viewportSketches.first { $0.reference.entity == edges[0] }?.reference)
        XCTAssertEqual(document.viewportSketches.count, 8)
        document.selectSketchPath(outline, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.selectedFeature, profile.id)
        document.selectSketchPath(outline, additive: true, generation: document.viewportGeneration)
        XCTAssertNil(document.selectedFeature)
        XCTAssertFalse(document.canUndo)
        document.beginCommand(.extrude)
        XCTAssertEqual(document.command?.profile, other.id)
        document.selectSketchPath(outline, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.profile, profile.id)
        await document.applyAndWait()
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 576, accuracy: 1e-6)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == profile.id })
        document.undo()
        document.beginCommand(.revolve)
        XCTAssertEqual(document.command?.axis, firstAxis.id)
        let axis = try XCTUnwrap(document.viewportSketches.first { $0.reference.entity == secondAxis.id }?.reference)
        XCTAssertTrue(axis.isAxis)
        document.selectSketchPath(axis, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.axis, secondAxis.id)
        await document.applyAndWait()
        let turned = try firstBody(in: document.part)
        XCTAssertEqual(turned.scene.properties.volume, 2016 * .pi, accuracy: 1e-5)
        let mesh = turned.scene.mesh
        let faceKeys = mesh.planarFaceKeys.sorted().compactMap { mesh.faceReferences[$0] }
        XCTAssertEqual(faceKeys.count, 2, "Planar face keys \(mesh.planarFaceKeys), persistent faces \(mesh.faceReferences.keys.sorted())")
        let firstFace = SceneDocument.Pick(kind: .face, version: turned.version, key: try XCTUnwrap(faceKeys.first))
        let secondFace = SceneDocument.Pick(kind: .face, version: turned.version, key: try XCTUnwrap(faceKeys.last))
        document.selectCurrent(firstFace)
        XCTAssertTrue(document.canSketchOnFace)
        XCTAssertTrue(document.canBegin(.hole))
        document.select(secondFace, additive: true, generation: document.viewportGeneration)
        XCTAssertFalse(document.canSketchOnFace)
        XCTAssertFalse(document.canBegin(.hole))
        document.beginSketch(onFace: true)
        document.beginCommand(.hole)
        XCTAssertFalse(document.editing)
        document.select(secondFace, additive: true, generation: document.viewportGeneration)
        document.beginSketch(onFace: true)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.support, .face(turned.version, firstFace.key))
        document.cancelEditing()
        XCTAssertEqual(document.picks, [firstFace])
        let frame = try await geometry.frame(of: firstFace.key, on: turned.scene.solid)
        let farFrame = try await geometry.frame(of: secondFace.key, on: turned.scene.solid)
        XCTAssertEqual(frame.normal.y, frame.origin.y > 3 ? 1 : -1, accuracy: 1e-8)
        XCTAssertEqual(farFrame.normal.y, farFrame.origin.y > 3 ? 1 : -1, accuracy: 1e-8)
        let onAnnulus = SIMD3<Double>(5, frame.origin.y, 0)
        document.selectCurrent(.init(kind: .face, version: turned.version, key: firstFace.key, location: onAnnulus))
        await document.beginCommandAndWait(.hole)
        await document.applyCommand { $0.hole?.diameter = "2"; $0.hole?.depthKind = .throughAll }
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 2010 * .pi, accuracy: 1e-5)
        await document.saveAndAssert(to: file)
        let replay = try await openDocument(at: file, recoveryRoot: folder)
        XCTAssertEqual(replay.part.package.manifest.features.last?.inputs.last, .face(turned.version, firstFace.key))
        XCTAssertEqual(replay.part.bodies.first?.id, turned.id)
        XCTAssertEqual(try firstBody(in: replay.part).scene.properties.volume, 2010 * .pi, accuracy: 1e-5)
    }

    @MainActor func testSolidViewportSketchCurvesStayOnTheirAnalyticPickInBothLenses() throws {
        let size = CGSize(width: 1_000, height: 800), aspect: Float = 1.25, frame = SketchFrame(.xy)
        let center = Point2(49_000, -32_000), radius = 1_000.0, angle = Double.pi / 64
        let normal = Point2(cos(angle), sin(angle)), focus = frame.world(center + radius * normal)
        var camera = Camera()
        camera.fit(minimum: focus - SIMD3(repeating: 2), maximum: focus + SIMD3(repeating: 2))
        camera.angles = SIMD2(-.pi / 2, .pi / 3)
        camera.projection = .perspective
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: aspect, comparesBlueprint: true)
        let reference = ViewportSketchPath.Reference(profile: CADID(), entity: CADID(), isAxis: false)
        let curves: [Curve] = [.circle(center: center, radius: radius),
                               .arc(center: center, radius: radius, startAngle: angle + .pi / 128, sweep: -.pi)]
        for curve in curves {
            let sketch = ViewportSketch(reference: reference, curve: curve, frame: frame)
            let paths = [sketch.tessellated(in: projection)]
            let oldPath = ViewportSketchPath(reference: reference, points: curve.points.map(frame.world))
            XCTAssertFalse(paths[0].spans.isEmpty)
            XCTAssertLessThan(paths[0].spans.flatMap { $0 }.count, 256, "Cull the distant part of the sketch.")
            for (split, lens) in [(0.75, Camera.Projection.perspective), (0.25, .orthographic)] {
                func pick(_ world: SIMD3<Double>, paths: [ViewportSketchPath], radius: Double) throws -> ViewportPick.Selection? {
                    let matrix = camera.matrix(aspect: aspect, projection: lens, relativeTo: camera.center)
                    let screen = try XCTUnwrap(camera.screenPoint(world, matrix: matrix, size: size))
                    return ViewportPick.findSelection(point: SIMD2(Float(screen.x), Float(size.height - screen.y)),
                                                      size: size, camera: camera, bodies: [], sketches: paths,
                                                      sketchesOnly: true, split: split, radius: radius)
                }
                XCTAssertNil(try pick(focus, paths: [oldPath], radius: 8))
                XCTAssertEqual(try pick(focus, paths: paths, radius: 0.25), .sketch(reference))
                XCTAssertNil(try pick(frame.world(center + (radius - 0.2) * normal), paths: paths, radius: 8))
            }
        }
    }

    @MainActor func testOrthographicOrbitKeepsCachedCircleOnItsAnalyticCurve() async throws {
        let history = makeHistory()
        let radius = 32.0
        try await add(Feature.sketch(try .circle(center: .zero, radius: radius)), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(x: 120, y: 120, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        defer { window.close() }
        window.orderFrontRegardless()

        document.orient(.front, animated: false)
        viewport.requestQualificationFrame()
        let edgeOn = try XCTUnwrap(viewport.sketchPaths.first)
        let uploads = viewport.sketchPathUploadCount
        XCTAssertGreaterThan(uploads, 0)

        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        func pointer(_ type: CGEventType, y: Double, delta: Int64 = 0) throws -> NSEvent {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: source, mouseType: type,
                                               mouseCursorPosition: CGPoint(x: 450, y: y), mouseButton: .left))
            event.flags = []
            event.setIntegerValueField(.mouseEventDeltaY, value: delta)
            return try XCTUnwrap(NSEvent(cgEvent: event))
        }
        viewport.mouseDown(with: try pointer(.leftMouseDown, y: 338))
        viewport.mouseDragged(with: try pointer(.leftMouseDragged, y: 350, delta: 12))
        viewport.mouseUp(with: try pointer(.leftMouseUp, y: 350))
        XCTAssertEqual(document.camera.angles.y, 0.108, accuracy: 1e-6)
        viewport.requestQualificationFrame()
        let tilted = try XCTUnwrap(viewport.sketchPaths.first)
        XCTAssertEqual(viewport.sketchPathUploadCount, uploads, "Orbit should reuse the uploaded sketch path.")
        XCTAssertEqual(tilted.spans, edgeOn.spans)

        let camera = document.camera
        let size = viewport.bounds.size
        let aspect = Float(viewport.drawableSize.width / viewport.drawableSize.height)
        let matrix = camera.matrix(aspect: aspect, relativeTo: camera.center)
        for angle in [Double.pi / 4, 0.37 * .pi, 1.31 * .pi] {
            let world = SIMD3(radius * cos(angle), radius * sin(angle), 0)
            let screen = try XCTUnwrap(camera.screenPoint(world, matrix: matrix, size: size))
            let cursor = SIMD2(Float(screen.x), Float(size.height - screen.y))
            let pick = ViewportPick.findSelection(point: cursor, size: size, camera: camera, bodies: [],
                                                  sketches: [tilted], sketchesOnly: true, radius: 0.5)
            XCTAssertEqual(pick, .sketch(tilted.reference), "The rendered path must follow the tilted circle.")
        }

        document.camera.projection = .perspective
        viewport.requestQualificationFrame()
        XCTAssertGreaterThan(viewport.sketchPathUploadCount, uploads, "A change of lens must refresh the sketch path.")

        document.orient(.top, animated: false)
        document.camera.pan(horizontal: -2 * Float(size.width), vertical: 0, viewport: size)
        document.camera.projection = .orthographic
        viewport.requestQualificationFrame()
        let culled = try XCTUnwrap(viewport.sketchPaths.first)
        let culledUploads = viewport.sketchPathUploadCount
        XCTAssertTrue(culled.hasCulledSpans)
        XCTAssertTrue(culled.spans.isEmpty)

        document.camera.pan(horizontal: 2 * Float(size.width), vertical: 0, viewport: size)
        viewport.requestQualificationFrame()
        let visible = try XCTUnwrap(viewport.sketchPaths.first)
        XCTAssertGreaterThan(viewport.sketchPathUploadCount, culledUploads, "A culled path must refresh after a pan.")
        XCTAssertFalse(visible.hasCulledSpans)
        XCTAssertFalse(visible.spans.isEmpty)
    }

    @MainActor func testCanvasPartActionsUseTheCreatingFeatureAndKeepTheSourceSketchOnDelete() async throws {
        let history = makeHistory()
        let profile = try Feature.rectSketch(.zero, Point2(36, 24), name: "Stock Profile")
        let base = Feature.extrude(profile.id, distance: 8, name: "Stock Base")
        try await append([profile, base], to: history)
        let original = try bodyFor(base.id, in: history)
        let move = Feature(.transform(.init(translation: SIMD3(4, 0, 6))), inputs: [.target(original.version)], name: "Raise Stock")
        try await append(move, to: history)
        let moved = try bodyFor(move.id, in: history)
        let top = try await moved.topFace(at: 14, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let face = SceneDocument.Pick(kind: .face, version: moved.version, key: top.key)
        func target() throws -> SceneDocument.CanvasPartTarget {
            try XCTUnwrap(document.canvasPartTarget(for: moved.version, face: face, generation: document.viewportGeneration))
        }

        let toEdit = try target()
        XCTAssertEqual(toEdit.version, moved.version)
        XCTAssertEqual(toEdit.baseFeatureName, "Stock Base")
        XCTAssertEqual(toEdit.createdBodyCount, 1)
        XCTAssertTrue(document.runCanvasPartAction(.editBaseFeature, on: toEdit))
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.id, base.id)
        XCTAssertEqual(document.command?.profile, profile.id)
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, baseline)

        let toSketch = try target()
        XCTAssertEqual(toSketch.face, face)
        XCTAssertTrue(document.runCanvasPartAction(.sketchOnFace, on: toSketch))
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.support, .face(moved.version, top.key), document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.sketch?.frame.origin.z), 14, accuracy: 1e-6)
        document.cancelSketchEditing()
        XCTAssertEqual(document.part.package.manifest, baseline)

        let toDelete = try target()
        XCTAssertFalse(document.runCanvasPartAction(.deleteBaseFeature, on: toDelete))
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.runCanvasPartAction(.deleteBaseFeature, on: toDelete, confirmingDeletion: true))
        await document.waitUntilIdle()
        let review = try XCTUnwrap(document.confirmation, document.error ?? "")
        XCTAssertEqual(review.downstreamProblems.map(\.id), [move.id])
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.keepChange()
        XCTAssertNil(document.part.states[base.id])
        XCTAssertEqual(document.part.states[profile.id], .valid)
        XCTAssertNil(document.part.active[moved.id])
        document.undo()
        XCTAssertEqual(document.part.states[base.id], .valid)
        XCTAssertEqual(document.part.states[move.id], .valid)
        XCTAssertEqual(document.part.active[moved.id], moved.version)
    }

    @MainActor func testCanvasPartViewActionsAreTransientAndRejectStaleContext() async throws {
        let history = makeHistory()
        let (first, _) = try await makeStock(in: history, thickness: 4)
        let (_, secondFeature) = try await makeStock(in: history, origin: Point2(80, 0), thickness: 5)
        let second = try bodyFor(secondFeature.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let ids = Set([first.id, second.id])

        document.selectBody(first.id)
        let stale = try XCTUnwrap(document.selectedCanvasPartTarget)
        document.selectBody(second.id)
        XCTAssertFalse(document.runCanvasPartAction(.hidePart, on: stale))
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids)

        let beforeMeasure = try XCTUnwrap(document.selectedCanvasPartTarget)
        document.measureMassProperties()
        XCTAssertNil(document.selectedCanvasPartTarget)
        XCTAssertFalse(document.runCanvasPartAction(.hidePart, on: beforeMeasure))
        document.finishMeasurement()
        let visiblePart = try XCTUnwrap(document.canvasPartTarget(for: first.version, generation: document.viewportGeneration))
        XCTAssertTrue(document.runCanvasPartAction(.hidePart, on: visiblePart))
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        XCTAssertNil(document.canvasPartTarget(for: first.version, generation: document.viewportGeneration))
        XCTAssertTrue(document.canRestoreCanvasParts)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)

        document.restoreCanvasParts()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids)
        XCTAssertFalse(document.canRestoreCanvasParts)
        let toIsolate = try XCTUnwrap(document.canvasPartTarget(for: second.version, generation: document.viewportGeneration))
        XCTAssertTrue(document.runCanvasPartAction(.isolatePart, on: toIsolate))
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        XCTAssertTrue(document.showsBodyIsolation)
        document.exitBodyIsolation()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)

        let beforeReplacement = try XCTUnwrap(document.canvasPartTarget(for: first.version, generation: document.viewportGeneration))
        await document.openCopy(history.current.package).value
        XCTAssertNotEqual(document.part.package.manifest.documentId, baseline.documentId)
        XCTAssertFalse(document.runCanvasPartAction(.hidePart, on: beforeReplacement))
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), ids)
    }

    @MainActor func testCanvasPartActionsRejectRetainedFallbackGeometry() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let edge = try stock.edgeKey { $0.count == 2 && $0.allSatisfy { abs($0.z - 8) < 1e-6 } }
        let fillet = try await add(.fillet(0.5), inputs: [.target(stock.version), .edge(stock.version, edge)], to: history)
        var broken = history.current.package
        let index = try XCTUnwrap(broken.manifest.features.firstIndex { $0.id == fillet.id })
        broken.manifest.features[index].inputs[1] = .edge(stock.version, "unavailable-edge")
        let document = try await openDocument(copyOf: broken, assertNoError: false)
        defer { document.cancelOperations() }

        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        XCTAssertEqual(document.part.upstreamFailures[stock.version]?.map(\.id), [fillet.id])
        document.selectBody(stock.id)
        XCTAssertNil(document.selectedCanvasPartTarget)
        XCTAssertNil(document.canvasPartTarget(for: stock.version, generation: document.viewportGeneration))
    }

    @MainActor func testCanvasSketchActionsUseTheCurrentWholeCurveSelectionAndDraftUndo() async throws {
        let history = makeHistory()
        let circle = SketchEntity(.circle(center: Point2(12, 4), radius: 3))
        let axis = SketchEntity(.line(Point2(0, -12), Point2(0, 12)), construction: true)
        let profile = Feature.sketch(SketchDraft(entities: [circle, axis]))
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(profile.id)
        let before = try XCTUnwrap(document.sketch?.draft)

        document.sketchTools.replaceSelection([circle.wholeReference])
        let stale = try XCTUnwrap(document.canvasSketchTarget)
        XCTAssertEqual(stale.count, 1)
        XCTAssertTrue(stale.actions.contains(.offsetOutline))
        XCTAssertTrue(stale.actions.contains(.mirror))
        XCTAssertTrue(stale.actions.contains(.rectangularPattern))
        XCTAssertTrue(stale.actions.contains(.circularPattern))

        document.sketchTools.replaceSelection([.init(axis.id, .start)])
        XCTAssertNil(document.canvasSketchTarget)
        XCTAssertFalse(document.runCanvasSketchAction(.delete, on: stale))
        XCTAssertEqual(document.sketch?.draft, before)

        document.sketchTools.replaceSelection([circle.wholeReference])
        let forMirror = try XCTUnwrap(document.canvasSketchTarget)
        XCTAssertTrue(document.runCanvasSketchAction(.mirror, on: forMirror))
        XCTAssertEqual(document.sketchMirror?.selection, Set([circle.id]))
        XCTAssertEqual(document.sketchMirror?.axis, axis.id)
        XCTAssertNil(document.canvasSketchTarget)
        document.cancelCommand()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)

        let forDeletion = try XCTUnwrap(document.canvasSketchTarget)
        XCTAssertTrue(document.runCanvasSketchAction(.delete, on: forDeletion))
        _ = try await waitForObservation("canvas curve deletion", timeout: .seconds(5)) {
            guard !document.isSolvingSketchDraft, let draft = document.sketch?.draft,
                  !draft.entities.contains(where: { $0.id == circle.id }) else { return nil as Bool? }
            return true
        }
        XCTAssertEqual(document.sketch?.draft.entities.map(\.id), [axis.id])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.runCanvasSketchAction(.delete, on: forDeletion))
    }

    @MainActor func testPositionOnlyPointerDragsOrbitAndPanTheBlueprintViewport() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let sketch = Feature.sketch(try .circle(center: .zero, radius: 16))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let body = try firstBody(in: document.part)
        let cache = try await ViewportDetailCache().refining([body], to: .fine, using: service)
        let refinements = try XCTUnwrap(cache).meshes
        XCTAssertNotNil(refinements[body.scene.mesh.id])

        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(x: 120, y: 120, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        defer { window.close() }
        window.orderFrontRegardless()

        document.orient(.front, animated: false)
        let originalManifest = document.part.package.manifest
        func update() { viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, refinements: refinements) }
        update()
        let uploads = viewport.meshUploadCount
        XCTAssertEqual(uploads, 1)
        let originalSelection = document.picks

        func pointer(_ type: NSEvent.EventType, at point: CGPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }

        let start = viewport.convert(CGPoint(x: viewport.bounds.midX, y: viewport.bounds.midY), to: nil)
        let first = CGPoint(x: start.x + 32, y: start.y + 16)
        let second = CGPoint(x: first.x + 20, y: first.y - 25)
        var expectedCamera = document.camera
        viewport.mouseDown(with: try pointer(.leftMouseDown, at: start))
        let firstDrag = try pointer(.leftMouseDragged, at: first)
        XCTAssertEqual(firstDrag.deltaX, 0)
        XCTAssertEqual(firstDrag.deltaY, 0)
        expectedCamera.orbit(horizontal: 32, vertical: -16)
        viewport.mouseDragged(with: firstDrag)
        XCTAssertEqual(document.camera, expectedCamera)

        expectedCamera.orbit(horizontal: 20, vertical: 25)
        viewport.mouseDragged(with: try pointer(.leftMouseDragged, at: second))
        viewport.mouseUp(with: try pointer(.leftMouseUp, at: second))
        XCTAssertEqual(document.camera, expectedCamera)
        XCTAssertEqual(document.picks, originalSelection, "Releasing an orbit must not pick under the initial pointer.")
        viewport.mouseDragged(with: try pointer(.leftMouseDragged, at: start))
        XCTAssertEqual(document.camera, expectedCamera, "A position-only event needs an active pointer gesture.")

        let panEnd = CGPoint(x: start.x - 18, y: start.y + 11)
        viewport.mouseDown(with: try pointer(.leftMouseDown, at: start, flags: .shift))
        expectedCamera.pan(horizontal: -18, vertical: -11, viewport: viewport.bounds.size)
        viewport.mouseDragged(with: try pointer(.leftMouseDragged, at: panEnd, flags: .shift))
        viewport.mouseUp(with: try pointer(.leftMouseUp, at: panEnd, flags: .shift))
        XCTAssertEqual(document.camera, expectedCamera)
        XCTAssertEqual(document.picks, originalSelection)
        update()
        XCTAssertEqual(viewport.meshUploadCount, uploads)

        viewport.rightMouseDown(with: try pointer(.rightMouseDown, at: start))
        let rightDrag = try pointer(.rightMouseDragged, at: first)
        XCTAssertEqual(rightDrag.deltaX, 0)
        XCTAssertEqual(rightDrag.deltaY, 0)
        expectedCamera.pan(horizontal: 32, vertical: -16, viewport: viewport.bounds.size)
        viewport.rightMouseDragged(with: rightDrag)
        viewport.rightMouseUp(with: try pointer(.rightMouseUp, at: first))
        XCTAssertEqual(document.camera, expectedCamera, "Right drag must pan even when AppKit supplies only pointer locations.")

        func middle(_ type: CGEventType, at point: CGPoint) throws -> NSEvent {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center))
            event.setIntegerValueField(.mouseEventDeltaX, value: 0)
            event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            return try XCTUnwrap(NSEvent(cgEvent: event))
        }
        let middleDown = try middle(.otherMouseDown, at: second)
        let middleDrag = try middle(.otherMouseDragged, at: panEnd)
        XCTAssertEqual(middleDown.buttonNumber, 2)
        viewport.otherMouseDown(with: middleDown)
        expectedCamera.pan(horizontal: Float(middleDrag.locationInWindow.x - middleDown.locationInWindow.x),
                           vertical: Float(middleDown.locationInWindow.y - middleDrag.locationInWindow.y), viewport: viewport.bounds.size)
        viewport.otherMouseDragged(with: middleDrag)
        viewport.otherMouseUp(with: try middle(.otherMouseUp, at: panEnd))
        XCTAssertEqual(document.camera, expectedCamera, "Middle drag must also pan from pointer locations.")
        XCTAssertEqual(document.picks, originalSelection, "A navigation-button gesture must not change the selection.")

        let inactiveDrag = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .rightMouseDragged,
                                                mouseCursorPosition: first, mouseButton: .right))
        inactiveDrag.setIntegerValueField(.mouseEventDeltaX, value: 20)
        viewport.rightMouseDragged(with: try XCTUnwrap(NSEvent(cgEvent: inactiveDrag)))
        XCTAssertEqual(document.camera, expectedCamera, "A late drag event after mouse-up must leave the view intact.")
        update()
        XCTAssertEqual(viewport.meshUploadCount, uploads)

        let lens = document.camera.matrix(aspect: Float(viewport.drawableSize.width / viewport.drawableSize.height),
                                          relativeTo: document.camera.center)
        let bounds = body.scene.properties
        let center = (bounds.minimum + bounds.maximum) / 2
        let point = try XCTUnwrap(document.camera.screenPoint(center, matrix: lens, size: viewport.bounds.size))
        let pick = viewport.convert(CGPoint(x: point.x, y: viewport.isFlipped ? point.y : viewport.bounds.height - point.y), to: nil)
        viewport.mouseDown(with: try pointer(.leftMouseDown, at: pick))
        viewport.mouseUp(with: try pointer(.leftMouseUp, at: pick))
        XCTAssertEqual(document.picks.first?.version, body.version, "A fresh click still picks the visible body.")
        XCTAssertEqual(document.camera, expectedCamera)
        XCTAssertEqual(document.part.package.manifest, originalManifest)
        XCTAssertEqual(document.visibleGeometry.first?.scene.mesh.id, body.scene.mesh.id)
    }

    @MainActor func testNativeSolidCanvasMenuUsesVisibleFaceAndKeyboardSelectionWithoutBreakingPan() async throws {
        let history = makeHistory()
        let (back, _) = try await makeStock(in: history, thickness: 5)
        let (_, frontBase) = try await makeStock(in: history, thickness: 12)
        let front = try bodyFor(frontBase.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.orient(.top, animated: false)
        document.selectBody(back.id)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 800, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        window.orderFrontRegardless()
        defer { window.close() }
        XCTAssertTrue(window.makeFirstResponder(viewport))
        viewport.requestQualificationFrame()
        let camera = document.camera
        let local = CGPoint(x: viewport.bounds.midX, y: viewport.bounds.midY)
        let center = viewport.convert(local, to: nil)
        let end = CGPoint(x: center.x + 34, y: center.y - 19)
        let faceItem = SceneDocument.CanvasPartAction.sketchOnFace.title
        let editItem = SceneDocument.CanvasPartAction.editBaseFeature.title
        var menus: [[String]] = [], hidesFromMenu = false, dispatchedHide = false
        viewport.presentCanvasPartMenu = { menu, _ in
            menus.append(menu.items.filter(\.isEnabled).map(\.title))
            if hidesFromMenu, let item = menu.items.first(where: { $0.title == SceneDocument.CanvasPartAction.hidePart.title }),
               let action = item.action {
                dispatchedHide = NSApp.sendAction(action, to: item.target, from: item)
            }
        }

        func pointer(_ kind: NSEvent.EventType, at point: CGPoint, count: Int = 1) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: count, pressure: 1))
        }
        viewport.rightMouseDown(with: try pointer(.rightMouseDown, at: center))
        XCTAssertTrue(menus.isEmpty)
        viewport.rightMouseUp(with: try pointer(.rightMouseUp, at: center))
        XCTAssertEqual(menus.count, 1)
        XCTAssertTrue(try XCTUnwrap(menus.last).contains(faceItem))
        XCTAssertEqual(document.selectedBody, back.id, "Opening the menu does not replace the current selection.")

        let keyboard = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: center, modifierFlags: .shift,
                                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                      characters: "\u{f70d}", charactersIgnoringModifiers: "\u{f70d}",
                                                      isARepeat: false, keyCode: 109))
        viewport.keyDown(with: keyboard)
        XCTAssertEqual(menus.count, 2)
        XCTAssertTrue(try XCTUnwrap(menus.last).contains(editItem))
        XCTAssertFalse(try XCTUnwrap(menus.last).contains(faceItem), "Keyboard actions use the selected body and its selected face, if any.")

        viewport.rightMouseDown(with: try pointer(.rightMouseDown, at: center))
        let drag = try pointer(.rightMouseDragged, at: end)
        XCTAssertEqual(drag.deltaX, 0)
        XCTAssertEqual(drag.deltaY, 0)
        viewport.rightMouseDragged(with: drag)
        viewport.rightMouseUp(with: try pointer(.rightMouseUp, at: end))
        XCTAssertEqual(menus.count, 2)
        var panned = camera
        panned.pan(horizontal: 34, vertical: 19, viewport: viewport.bounds.size)
        XCTAssertEqual(document.camera, panned)
        XCTAssertEqual(document.selectedBody, back.id)

        document.camera = camera
        let section = ViewportSection(axis: .z, offset: 9, keepPositive: false)
        let cap = try await geometry.section(of: front.scene.solid, origin: section.origin, normal: section.normal)
        let sectionGeometry = ViewportSectionGeometry(surfaces: [.init(body: front.version, surface: try XCTUnwrap(cap))])
        let clippedPane = CGPoint(x: center.x + 40, y: center.y)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: section)
        viewport.rightMouseDown(with: try pointer(.rightMouseDown, at: clippedPane))
        viewport.rightMouseUp(with: try pointer(.rightMouseUp, at: clippedPane))
        XCTAssertEqual(menus.count, 2, "The unfinished section never exposes a part action through a missing cap.")
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: section, sectionGeometry: sectionGeometry)
        hidesFromMenu = true
        viewport.rightMouseDown(with: try pointer(.rightMouseDown, at: clippedPane))
        viewport.rightMouseUp(with: try pointer(.rightMouseUp, at: clippedPane))
        XCTAssertEqual(menus.count, 3)
        XCTAssertTrue(try XCTUnwrap(menus.last).contains(editItem))
        XCTAssertFalse(try XCTUnwrap(menus.last).contains(faceItem), "A cut cap supports part actions, never a persistent face sketch.")
        XCTAssertTrue(dispatchedHide)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [back.id], "The menu acts on the cap body even when the background part is selected.")
        document.restoreCanvasParts()

        viewport.requestQualificationFrame()
        viewport.mouseDown(with: try pointer(.leftMouseDown, at: center, count: 2))
        viewport.mouseUp(with: try pointer(.leftMouseUp, at: center, count: 2))
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.id, frontBase.id, "A double click edits the frontmost body at the pointer.")
        XCTAssertEqual(document.part.active[front.id], front.version)
    }

    @MainActor func testEditingNewBodyExposesTheAlternativeProfileBehindTheCommittedSolid() async throws {
        let history = makeHistory()
        func addProfile(_ start: Point2, _ end: Point2) async throws -> Feature {
            let feature = try await add(Feature.rectSketch(start, end), to: history)
            return feature
        }
        let separate = try await addProfile(Point2(-30, 0), Point2(-15, 20))
        let stock = try await add(Feature.extrude(separate.id, distance: 5), to: history)
        let primary = try await addProfile(.zero, Point2(60, 40))
        let alternative = try await addProfile(Point2(18, 12), Point2(38, 28))
        let extrusion = try await add(Feature.extrude(primary.id, distance: 8), to: history)
        let document = try await saveAndOpenDocument(history, named: "Overlapping Profiles.maccad", assertNoError: false)
        document.orient(.top, animated: false)
        let committed = document.visibleGeometry, revision = document.part.package.manifest.revision
        XCTAssertEqual(committed.map(\.version.featureId), [stock.id, extrusion.id])
        document.editFeature(extrusion.id)
        let editor = try XCTUnwrap(document.command)
        XCTAssertEqual(editor.mode, .newBody)
        XCTAssertEqual(editor.profile, primary.id)
        XCTAssertEqual(document.visibleGeometry.map(\.version.featureId), [stock.id])
        let size = CGSize(width: 512, height: 512), camera = document.camera
        let cursor = try XCTUnwrap(camera.screenPoint(SIMD3(28, 12, 0),
                                                       matrix: camera.matrix(aspect: 1, relativeTo: camera.center), size: size))
        let point = SIMD2(Float(cursor.x), Float(size.height - cursor.y))
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: 1, comparesBlueprint: false)
        let paths = document.viewportSketches.filter { document.profileAvailableInViewport($0.reference.profile, for: editor) }
            .map { $0.tessellated(in: projection) }
        func profileHit(among bodies: [EvaluatedBody]) -> ViewportPick.Selection? {
            ViewportPick.findSelection(point: point, size: size, camera: camera, bodies: bodies, sketches: paths, sketchesOnly: true)
        }
        XCTAssertNil(profileHit(among: committed), "The original sweep blocks the sketch behind it.")
        guard case .sketch(let hit)? = profileHit(among: document.visibleGeometry) else {
            return XCTFail("The input view should expose the alternative profile.")
        }
        XCTAssertEqual(hit.profile, alternative.id)
        document.selectSketchPath(hit, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.profile, alternative.id)
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a preview from the selected profile.")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 2_560, accuracy: 1e-6)
        document.showCommandInputs()
        XCTAssertEqual(document.visibleGeometry.map(\.version.featureId), [stock.id])
        XCTAssertTrue(document.previewBodies.isEmpty)
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.visibleGeometry.map(\.version), committed.map(\.version))
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.last).scene.properties.volume, 19_200, accuracy: 1e-6)
    }

    @MainActor func testAmbiguousTopologyCanBeInspectedButDoesNotBecomeAModelingInput() async throws {
        let (history, target, _) = try await makeStockHistory(thickness: 10)
        let profile = try await add(Feature.rectSketch(Point2(28, -5), Point2(32, 45)), to: history)
        try await append(Feature.extrude(profile.id, distance: 4, mode: .cut, extraInputs: [.target(target.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let body = try XCTUnwrap(document.visibleGeometry.first)
        let revision = document.part.package.manifest.revision, size = CGSize(width: 600, height: 600)
        var camera = document.camera
        camera.angles = Camera.Orientation.bottom.angles
        func face(atX x: Double) throws -> SceneDocument.Pick {
            try XCTUnwrap(ViewportPick.find(point: camera.screenPoint(SIMD3(x, 20, 0), in: size), size: size, camera: camera,
                                          bodies: [body], kind: .face, target: nil))
        }
        let left = try face(atX: 14), right = try face(atX: 46)
        XCTAssertTrue(left.key.isEmpty && right.key.isEmpty)
        XCTAssertNotEqual(left.meshOrdinal, right.meshOrdinal)
        document.selectCurrent(left)
        document.selectCurrent(right, additive: true)
        XCTAssertEqual(document.picks, [left, right])
        document.selectCurrent(right, additive: true)
        XCTAssertEqual(document.picks, [left])
        XCTAssertNil(document.error)
        XCTAssertFalse(document.canSketchOnFace)
        XCTAssertFalse(document.canBegin(.hole))
        document.fitSelection()
        XCTAssertLessThan(simd_distance(document.camera.center, SIMD3(14, 20, 0)), 1e-7)
        document.measure()
        try await waitUntil { if case .reading = document.measurement { true } else { false } }
        guard case .reading(let reading) = document.measurement else { return XCTFail("Expected an area reading.") }
        XCTAssertEqual(reading.mode, .area)
        XCTAssertEqual(reading.magnitude, 1_120, accuracy: 1e-8)
        document.finishMeasurement()
        XCTAssertEqual(document.picks, [left])
        camera.angles = Camera.Orientation.front.angles
        let edgePoint = camera.screenPoint(SIMD3(14, 0, 0), in: size)
        let edge = try XCTUnwrap(ViewportPick.find(point: edgePoint, size: size, camera: camera, bodies: [body],
                                                 kind: .edge, target: body.version))
        XCTAssertTrue(edge.key.isEmpty)
        XCTAssertNil(ViewportPick.find(point: edgePoint, size: size, camera: camera, bodies: [body],
                                       kind: .edge, target: body.version, persistentEdgesOnly: true))
        document.selectCurrent(edge)
        document.beginCommand(.chamfer)
        XCTAssertEqual(document.command?.edges, [])
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    @MainActor func testFitAllFramesTheRetainedSectionAndTheFullBlueprintComparison() async throws {
        let history = makeHistory()
        let stock = try await add(Feature.sketch(.polygon([.zero, Point2(60, 0), Point2(60, 60)])), to: history)
        try await append(Feature.extrude(stock.id, distance: 10), to: history)
        let remote = try await add(Feature.rectSketch(Point2(800, 0), Point2(812, 12)), to: history)
        try await append(Feature.extrude(remote.id, distance: 10), to: history)
        let circleFeature = try await add(Feature.sketch(try .circle(center: Point2(40, 55), radius: 12)), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        XCTAssertEqual(document.visibleGeometry.count, 2)
        XCTAssertEqual(document.viewportSketches.count, 1)
        let viewport = try DrawableViewport(document: document)
        let uncut = document.camera, revision = document.part.package.manifest.revision
        let local = try XCTUnwrap(document.visibleGeometry.first)
        func select(_ kind: SceneDocument.Pick.Kind, _ key: String) {
            document.selectCurrent(.init(kind: kind, version: local.version, key: key))
        }
        func checkCenter(_ expected: SIMD3<Double>) { assertVector(document.camera.center, expected, accuracy: 1e-7) }
        document.selectFeature(circleFeature.id)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        checkCenter(SIMD3(40, 55, 0))
        XCTAssertEqual(document.camera.radius, sqrt(288), accuracy: 1e-5)
        var plane = ViewportSection(axis: .x, offset: 10, keepPositive: false)
        viewport.update(increasedContrast: false, light: false, section: plane)
        XCTAssertFalse(document.canFitSelection, "The section cuts the entire selected circle away.")
        document.fit()
        for axis in 0..<3 { XCTAssertEqual(document.camera.center[axis], 5, accuracy: 1e-7) }
        XCTAssertEqual(document.camera.radius, sqrt(300) / 2, accuracy: 1e-6)
        document.selectBody(local.id)
        document.fitSelection()
        checkCenter(SIMD3(5, 5, 5))
        let mesh = local.scene.mesh
        let top = try await local.topFace(at: 10, geometry: geometry).key
        select(.face, top)
        document.fitSelection()
        checkCenter(SIMD3(5, 5, 10))
        let diagonal = try local.edgeKey { points in
            points.contains { simd_distance($0, SIMD3(0, 0, 10)) < 1e-7 }
                && points.contains { simd_distance($0, SIMD3(60, 60, 10)) < 1e-7 }
        }
        select(.edge, diagonal)
        document.fitSelection()
        checkCenter(SIMD3(5, 5, 10))
        let corner = try XCTUnwrap(mesh.corners.firstIndex { simd_distance(mesh.worldPoint($0), SIMD3(60, 60, 10)) < 1e-7 })
        select(.vertex, try XCTUnwrap(mesh.vertexReferences[UInt32(corner + 1)]))
        XCTAssertFalse(document.canFitSelection)
        let clipped = document.camera
        document.fitSelection()
        XCTAssertEqual(document.camera, clipped)
        plane.offset = 34
        viewport.update(increasedContrast: false, light: false, section: plane)
        document.selectFeature(circleFeature.id)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        checkCenter(SIMD3(31, 55, 0))
        XCTAssertEqual(document.camera.radius, sqrt(468) / 2, accuracy: 1e-6)
        document.fit()
        assertXY(document.camera.center, 17, (55 + sqrt(108)) / 2, accuracy: 1e-7)
        plane.offset = 100
        plane.keepPositive = true
        viewport.update(increasedContrast: false, light: false, section: plane)
        document.fit()
        XCTAssertEqual(document.camera.center.x, 806, accuracy: 1e-7)
        XCTAssertEqual(document.camera.radius, sqrt(388) / 2, accuracy: 1e-6)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.5, section: plane)
        document.fitSelection()
        checkCenter(SIMD3(40, 55, 0))
        document.fit()
        XCTAssertEqual(document.camera, uncut)
        let cut = ViewportSection(axis: .x, offset: 30, keepPositive: false)
        let cap = try await geometry.section(of: local.scene.solid, origin: cut.origin, normal: cut.normal)
        let surface = try XCTUnwrap(cap)
        let size = CGSize(width: 900, height: 560), pane = CGRect(x: 567, y: 0, width: 333, height: 560)
        let controls = CGRect(x: 579, y: 40, width: 305, height: 260)
        let region = ViewportSection.framingRegion(in: pane, avoiding: controls)
        XCTAssertFalse(region.intersects(controls))
        let picks = document.picks
        document.fitSectionCut(.init(body: local.version, surface: surface), plane: cut, viewport: size, region: region)
        let camera = document.camera
        XCTAssertEqual(camera.standardOrientation, .right)
        let matrix = camera.matrix(aspect: Float(size.width / size.height), projection: .orthographic, relativeTo: camera.center)
        let projected = try XCTUnwrap(camera.screenPoint(SIMD3(30, 15, 5), matrix: matrix, size: size))
        assertXY(projected, region.midX, region.midY, accuracy: 1e-4)
        XCTAssertTrue(surface.mesh.vertices.allSatisfy { vertex in
            camera.screenPoint(surface.mesh.worldPoint(vertex.position), matrix: matrix, size: size).map(region.contains) == true
        })
        XCTAssertEqual(document.picks, picks)
        XCTAssertEqual(document.selectedFeature, circleFeature.id)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    @MainActor func testHoleOmissionPicksUseTheRayThroughTheMarkerAndRespectSectionCaps() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 24), thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry)
        let coverProfile = try await add(Feature.rectSketch(Point2(30.04, 12), Point2(39.5, 20), offset: 9), to: history)
        let coverFeature = try await add(Feature.extrude(coverProfile.id, distance: 4), to: history)
        let cover = try bodyFor(coverFeature.id, in: history.current)
        let seed = SIMD3<Double>(22, 16, 8) - top.frame.origin
        let localCenter = Point2(simd_dot(seed, top.frame.xDirection), simd_dot(seed, top.frame.yDirection))
        let pattern = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 8, rowSpacing: 0)
        let hole = try HoleParameters(frame: top.frame, center: localCenter, diameter: 2, depth: .throughAll,
                                      pattern: .rectangular(pattern))
        let holeFeature = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        defer { document.cancelOperations() }
        document.editFeature(holeFeature.id)
        document.toggleHoleOmissionPicking()
        XCTAssertTrue(document.isPickingHoleOmissions)
        let size = CGSize(width: 880, height: 560), viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        defer { window.close() }
        viewport.drawableSize = size
        document.orient(.top, animated: false)
        let plane = ViewportSection(axis: .z, offset: 11, keepPositive: false)
        let cap = try await geometry.section(of: cover.scene.solid, origin: plane.origin, normal: plane.normal)
        let slices = ViewportSectionGeometry(surfaces: [.init(body: cover.version, surface: try XCTUnwrap(cap))])
        let adjacent = HolePatternPosition.rectangular(row: 1, column: 2)
        let behindCover = HolePatternPosition.rectangular(row: 1, column: 3)
        let outsideStock = HolePatternPosition.rectangular(row: 1, column: 4)

        func screen(_ point: SIMD3<Double>) throws -> CGPoint {
            let camera = document.camera
            let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
            return try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: size))
        }
        func click(_ point: SIMD3<Double>, split: Double? = nil, section: ViewportSection? = nil,
                   sectionGeometry: ViewportSectionGeometry? = nil) throws {
            viewport.update(increasedContrast: false, light: false, blueprintSplit: split,
                            section: section, sectionGeometry: sectionGeometry)
            let screenPoint = try screen(point)
            let local = CGPoint(x: screenPoint.x, y: viewport.isFlipped ? screenPoint.y : size.height - screenPoint.y)
            let location = viewport.convert(local, to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
            }
            viewport.mouseDown(with: try event(.leftMouseDown))
            viewport.mouseUp(with: try event(.leftMouseUp))
        }

        let marker = try screen(SIMD3(30, 16, 8)), coverEdge = try screen(SIMD3(30.04, 16, 13))
        XCTAssertGreaterThan(coverEdge.x - marker.x, 0)
        XCTAssertLessThan(coverEdge.x - marker.x, 1)
        try click(SIMD3(30, 16, 8))
        XCTAssertEqual(document.command?.hole?.omittedPositions, [adjacent], "A nearby cover must not block an uncovered marker.")
        try click(SIMD3(38, 16, 8))
        XCTAssertFalse(document.command?.hole?.omittedPositions.contains(behindCover) == true)
        try click(SIMD3(38, 16, 8), split: 0.5, section: plane, sectionGeometry: slices)
        XCTAssertFalse(document.command?.hole?.omittedPositions.contains(behindCover) == true, "A section cap blocks a marker behind it.")
        try click(SIMD3(46, 16, 8), split: 0.5, section: plane, sectionGeometry: slices)
        XCTAssertEqual(document.command?.hole?.omittedPositions, [adjacent, outsideStock])
        document.cancelCommand()
        XCTAssertTrue(document.command?.hole?.omittedPositions.isEmpty == true, "Escape restores the starting omissions.")
    }

    @MainActor func testSectionPickingUsesItsLensAndTreatsTheCapAsOcclusion() async throws {
        let solid = try await geometry.box(width: 100, depth: 80, height: 10)
        let scene = try await geometry.scene(for: solid)
        let body = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene, rgba: nil)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 512, height: 512), plane = ViewportSection(axis: .z, offset: 5, keepPositive: false)
        let slice = try await geometry.section(of: solid, origin: plane.origin, normal: plane.normal)
        let cap = try XCTUnwrap(slice), surfaces = [ViewportSectionGeometry.Slice(body: body.version, surface: cap)]
        func pick(_ x: Float, _ caps: [ViewportSectionGeometry.Slice], kind: SceneDocument.Pick.Kind = .face) -> SceneDocument.Pick? {
            ViewportPick.find(point: SIMD2(x, 256), size: size, camera: camera, bodies: [body],
                              kind: kind, target: nil, split: 0.5, section: plane, sectionSurfaces: caps)
        }
        XCTAssertEqual(try XCTUnwrap(pick(220, surfaces)?.location).z, 10, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(pick(292, [])?.location).z, 0, accuracy: 1e-4)
        XCTAssertNil(pick(292, surfaces))
        let selected = try XCTUnwrap(pick(292, surfaces, kind: .body))
        XCTAssertEqual(selected.version, body.version)
        XCTAssertEqual(selected.kind, .body)
        XCTAssertTrue(selected.key.isEmpty)
        XCTAssertEqual(try XCTUnwrap(selected.location).z, 5, accuracy: 1e-5)
        let document = SceneDocument(geometry: geometry), viewport = try DrawableViewport(document: document)
        viewport.frame.size = size
        viewport.drawableSize = size
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.51, section: plane)
        XCTAssertTrue(viewport.sectionAllowsPicking(atX: 260), "The shaded lens remains interactive.")
        XCTAssertFalse(viewport.sectionAllowsPicking(atX: 261), "Use the same rounded pixel boundary as Metal.")
        XCTAssertFalse(viewport.sectionAllowsPicking(atX: 292), "Defer picks through the cap while it is absent.")
        viewport.update(increasedContrast: false, light: false, section: plane)
        XCTAssertFalse(viewport.sectionAllowsPicking(atX: 220), "The single lens is sectioned throughout.")
        viewport.update(increasedContrast: false, light: false, section: plane, sectionGeometry: .init(surfaces: surfaces))
        XCTAssertTrue(viewport.sectionAllowsPicking(atX: 220))
        var movedPlane = plane
        movedPlane.offset = 14
        viewport.update(increasedContrast: false, light: false, section: movedPlane)
        XCTAssertFalse(viewport.sectionAllowsPicking(atX: 220))
        viewport.update(increasedContrast: false, light: false, section: movedPlane, sectionGeometry: .init(surfaces: []))
        XCTAssertTrue(viewport.sectionAllowsPicking(atX: 220), "An empty section is complete.")
    }

    @MainActor func testRevolveRepairsAMissingAxisAndReturnsToTheSameDraft() async throws {
        for editingExisting in [true, false] {
            let history = makeHistory(), frame = SketchFrame(.xy)
            let removed = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
            var profileDraft = SketchDraft(entities: editingExisting ? [removed] : [])
            try profileDraft.rectangle(Point2(10, 0), Point2(20, 10))
            let profile = try await add(.sketch(.init(frame: frame, draft: profileDraft)), inputs: [.datum(.xy)], to: history)
            let existing = Feature(.revolve(.init(angle: .pi / 6, axisEntityId: removed.id)), inputs: [.profile(profile.id)])
            var originalBody: CADID?
            if editingExisting {
                try await append(existing, to: history)
                originalBody = try XCTUnwrap(history.current.bodies.first?.id)
                var package = history.current.package
                profileDraft.entities.removeAll { $0.id == removed.id }
                package.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: profileDraft))
                let missing = try await history.prepare(package, editing: profile.id)
                XCTAssertEqual(missing.downstreamProblems.map(\.id), [existing.id])
                try history.commit(missing)
            }
            let document = try await openDocument(copyOf: history.current.package, geometry: geometry, assertNoError: false)
            if editingExisting {
                XCTAssertEqual(document.part.states[existing.id]?.title, "Blocked")
                document.editFeature(existing.id)
                XCTAssertEqual(document.inputIssue?.fields, [.axis])
            } else {
                document.selectFeature(profile.id)
                XCTAssertTrue(document.canBegin(.revolve))
                document.beginCommand(.revolve)
            }
            XCTAssertEqual(document.command?.profile, profile.id)
            XCTAssertEqual(document.command?.axis, editingExisting ? removed.id : nil)
            XCTAssertTrue(document.canEditCommandProfile)
            let angle = (editingExisting ? 72.125 : 108.125) / 180 * Double.pi, text = ModelCommand.angleText(angle)
            document.changeCommand { $0.amount = text }
            document.previewCommand()
            XCTAssertEqual(document.inputIssue?.fields, [.axis])
            XCTAssertTrue(document.profileIssues.isEmpty)
            let draft = try XCTUnwrap(document.command), revision = document.part.package.manifest.revision
            document.editCommandProfile()
            XCTAssertEqual(document.sketch?.id, profile.id)
            XCTAssertNil(document.command)
            document.cancelSketchEditing()
            XCTAssertEqual(document.command, draft)
            XCTAssertEqual(document.inputIssue?.fields, [.axis])
            XCTAssertEqual(document.part.package.manifest.revision, revision)
            document.editCommandProfile()
            let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
            document.editSketch { $0.entities.append(axis) }
            await document.finishSketchAndWait()
            XCTAssertNil(document.sketch)
            XCTAssertEqual(document.command, draft)
            XCTAssertTrue(document.canEditCommandProfile)
            XCTAssertEqual(document.axes(in: profile.id).map(\.id), [axis.id])
            XCTAssertNil(document.preview)
            document.selectSketchPath(.init(profile: profile.id, entity: axis.id, isAxis: true),
                                      additive: false, generation: document.viewportGeneration)
            XCTAssertEqual(document.command?.axis, axis.id)
            XCTAssertEqual(document.command?.amount, text)
            XCTAssertTrue(document.canEditCommandProfile)
            await document.applyAndWait()
            XCTAssertEqual(document.part.states[draft.id], .valid)
            let body = try firstBody(in: document.part)
            XCTAssertEqual(body.scene.properties.volume, 1_500 * angle, accuracy: 1e-6)
            if let originalBody { XCTAssertEqual(body.id, originalBody) }
            document.undo()
            XCTAssertEqual(document.part.states[draft.id]?.title, editingExisting ? "Blocked" : nil)
            XCTAssertEqual(document.axes(in: profile.id).map(\.id), [axis.id])
        }
    }

    @MainActor func testEditProfileRestoresTheFailedExtrudeDraftAfterCancelAndFinish() async throws {
        let history = makeHistory(), corners = [Point2.zero, Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let segments = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % corners.count])) }
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: Array(segments.dropLast())))),
                              inputs: [.datum(.xy)], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.beginCommand(.extrude) { $0.amount = Dimensions.format(12.125, unit: .mm) + " mm"; $0.direction = .symmetric }
        let draft = try XCTUnwrap(document.command), revision = document.part.package.manifest.revision
        await document.previewAndWait()
        let originalError = try XCTUnwrap(document.error), openEndpoints = document.profileIssues
        XCTAssertFalse(openEndpoints.isEmpty)
        XCTAssertNil(document.preview)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.id, profile.id)
        XCTAssertEqual(document.profileIssues, openEndpoints)
        XCTAssertNil(document.command)
        document.cancelSketchEditing()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.command, draft)
        XCTAssertEqual(document.error, originalError)
        XCTAssertEqual(document.profileIssues, openEndpoints)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        document.editCommandProfile()
        document.editSketch { $0.entities.append(segments[3]) }
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.workspace, .solid)
        XCTAssertEqual(document.command, draft)
        XCTAssertNil(document.error)
        XCTAssertTrue(document.profileIssues.isEmpty)
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.part.package.manifest.revision, revision + 1)
        await document.previewAndWait()
        let body = try XCTUnwrap(document.preview?.result.bodies.first, document.error ?? "")
        XCTAssertEqual(body.scene.properties.volume, 29_100, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.minimum.z, -6.0625, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, revision + 2)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(document.part.sketches[profile.id]?.solution.sketch.entities.count, 4)
    }

    @MainActor func testReopenedFailedExtrusionShowsItsProfileCurvesAndRepairsInPlace() async throws {
        let history = makeHistory()
        let corners = [Point2(120, 40), Point2(180, 40), Point2(180, 80), Point2(120, 80)]
        let segments = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % corners.count])) }
        let frame = SketchFrame(.xy)
        let profile = try await add(.sketch(.init(frame: frame, draft: SketchDraft(entities: segments))),
                                    inputs: [.datum(.xy)], to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        let original = try firstBody(in: history)
        let nearby = try await add(Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: Point2(10, 10), radius: 4))])),
                                   to: history)
        var damaged = history.current.package
        damaged.manifest.sketchVisibility[profile.id.description] = false
        damaged.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: SketchDraft(entities: [segments[1], segments[0], segments[2]])))
        let failed = try await history.prepare(damaged, editing: profile.id)
        XCTAssertEqual(failed.downstreamProblems.map(\.id), [extrusion.id])
        try history.commit(failed)
        let document = try await saveAndOpenDocument(history, named: "Failed Profile.maccad", assertNoError: false)
        defer { document.cancelOperations() }
        let revision = document.part.package.manifest.revision
        let affected: Set<String> = [segments[0].id.description, segments[2].id.description]
        XCTAssertEqual(document.part.states[extrusion.id]?.title, "Failed")
        XCTAssertFalse(document.part.sketchVisible(profile.id))
        document.selectFeature(extrusion.id)
        XCTAssertEqual(document.viewportProfileDiagnostic.sketch, profile.id)
        XCTAssertEqual(document.viewportProfileDiagnostic.curves, affected)
        XCTAssertEqual(document.viewportSketches.filter { $0.reference.profile == profile.id }.count, 3)
        XCTAssertTrue(document.canFitSelection)
        document.fitSelection()
        XCTAssertEqual(document.camera.center, SIMD3(150, 60, 0))
        document.selectFeature(nearby.id)
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty)
        XCTAssertFalse(document.viewportSketches.contains { $0.reference.profile == profile.id })
        XCTAssertEqual(document.part.package.manifest.revision, revision)

        document.editFeature(extrusion.id)
        let issue = try XCTUnwrap(document.inputIssue)
        XCTAssertEqual(issue.fields, [.profile])
        XCTAssertEqual(document.profileIssues, affected)
        XCTAssertNil(document.preview)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.id, profile.id)
        XCTAssertEqual(document.profileIssues, affected)
        XCTAssertEqual(document.error, issue.message)
        document.cancelSketchEditing()
        XCTAssertEqual(document.inputIssue, issue)
        XCTAssertEqual(document.profileIssues, affected)

        document.editCommandProfile()
        let originalDraft = try XCTUnwrap(document.sketch?.draft)
        let committed = document.part.package.manifest
        let proposal = try XCTUnwrap(document.sketchClosingEdgeProposal)
        XCTAssertEqual(Set([proposal.first, proposal.second]),
                       [SketchRef(segments[0].id, .start), SketchRef(segments[2].id, .end)])
        XCTAssertEqual(Set([proposal.start, proposal.end]), [corners[0], corners[3]])
        XCTAssertFalse(document.canUndo)
        for cancel in [true, false] {
            document.previewSketchClosingEdge()
            await document.waitUntilIdle()
            XCTAssertFalse(document.isPreparingSketchClosingEdge)
            XCTAssertTrue(document.sketchClosingEdgeReady, document.error ?? "")
            XCTAssertEqual(document.sketch?.draft, originalDraft)
            XCTAssertEqual(document.part.package.manifest, committed)
            XCTAssertEqual(document.part.states[extrusion.id]?.title, "Failed")
            XCTAssertFalse(document.canUndo)
            if cancel {
                document.cancelSketchClosingEdge()
                XCTAssertFalse(document.sketchClosingEdgeReady)
                XCTAssertEqual(document.sketch?.draft, originalDraft)
                XCTAssertEqual(document.part.package.manifest, committed)
            }
        }
        try await captureClosingEdgeIfRequested(document)
        document.applySketchClosingEdge()
        let repairedDraft = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(repairedDraft.entities.count, 4)
        let oldIDs = Set(originalDraft.entities.map(\.id))
        let newLine = try XCTUnwrap(repairedDraft.entities.first { !oldIDs.contains($0.id) })
        guard case .line(let start, let end) = newLine.curve else { return XCTFail("Expected one new line.") }
        XCTAssertEqual(Set([start, end]), [corners[0], corners[3]])
        XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.part.package.manifest, committed)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, originalDraft)
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, repairedDraft)
        XCTAssertEqual(document.part.package.manifest, committed)
        await document.finishSketchAndWait()
        XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.command?.id, extrusion.id)
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty)
        XCTAssertEqual(document.part.states[extrusion.id], .valid)
        let repaired = try document.firstBody()
        XCTAssertEqual(repaired.version.featureId, extrusion.id)
        XCTAssertNotEqual(repaired.id, original.id)
        XCTAssertNil(document.part.active[original.id])
        XCTAssertEqual(repaired.scene.properties.volume, 19_200, accuracy: 1e-7)
        assertBounds(repaired.scene.properties, min: SIMD3(120, 40, 0), max: SIMD3(180, 80, 8), accuracy: 1e-8)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest.revision, revision + 1)
        XCTAssertFalse(document.part.sketchVisible(profile.id))
        document.undo()
        document.selectFeature(extrusion.id)
        XCTAssertEqual(document.viewportProfileDiagnostic.curves, affected)
        document.redo()
        XCTAssertTrue(document.viewportProfileDiagnostic.curves.isEmpty)
        XCTAssertEqual(try document.firstBody().id, repaired.id)
        let reopened = try await saveAndReopenDocument(document, named: "Repaired Profile.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.states[extrusion.id], .valid)
        XCTAssertEqual(try reopened.firstBody().id, repaired.id)
        XCTAssertFalse(reopened.part.sketchVisible(profile.id))
        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [repaired.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let output = try temporaryFolder().appendingPathComponent("Repaired Plate.stl")
        let export = try XCTUnwrap(reopened.exportSelection(job, to: output), reopened.error ?? "")
        await export.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: output)
        XCTAssertEqual(mesh.signedVolume, 19_200, accuracy: 1e-7)
        assertDistance(mesh.bounds.minimum, SIMD3<Double>(120, 40, 0))
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(180, 80, 8))
    }

    @MainActor func testClosingEdgeCancelsAnInFlightNativeCheckAndRepairsAStandaloneSketch() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(6))
        let document = try makeDocument(geometry: gate.geometry)
        defer {
            gate.signal()
            document.cancelOperations()
        }
        document.beginSketch(plane: .xy)
        let id = try XCTUnwrap(document.sketch?.id)
        let segments = [SketchEntity(.line(.zero, Point2(20, 0))), SketchEntity(.line(Point2(20, 0), Point2(0, 15)))]
        document.editSketch { $0.entities = segments }
        try await waitUntil { !document.isSolvingSketchDraft && document.sketchClosingEdgeProposal != nil }
        let initial = try XCTUnwrap(document.sketch?.draft)
        let committed = document.part.package.manifest

        gate.arm()
        document.previewSketchClosingEdge()
        _ = try await waitForObservation("temporary OCCT closing-edge proof", timeout: .seconds(4)) {
            gate.isEntered ? true : nil
        }
        XCTAssertTrue(document.isPreparingSketchClosingEdge)
        document.cancelCommand()
        gate.signal()
        _ = try await waitForObservation("retired closing-edge proof", timeout: .seconds(4)) {
            !gate.geometry.isWorkerBusy && !document.isWorking ? true : nil
        }
        XCTAssertFalse(document.sketchClosingEdgeReady)
        XCTAssertEqual(document.sketch?.draft, initial)
        XCTAssertEqual(document.part.package.manifest, committed)

        document.previewSketchClosingEdge()
        await document.waitUntilIdle()
        XCTAssertTrue(document.sketchClosingEdgeReady, document.error ?? "")
        document.applySketchClosingEdge()
        let solved = try XCTUnwrap(document.sketch?.draft)
        XCTAssertEqual(try SketchRegions.find(in: solved).first?.area, 150)
        await document.finishSketchAndWait()
        XCTAssertEqual(document.part.states[id], .valid)
        XCTAssertTrue(document.part.bodies.isEmpty)
    }

    @MainActor private func captureClosingEdgeIfRequested(_ document: SceneDocument) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_CLOSING_EDGE_SCREENSHOT"] else { return }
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

    @MainActor func testEditProfilePreservesAValidExtrusionDraft() async throws {
        let rectangle = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let profile = Feature.sketch(rectangle), history = makeHistory()
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.beginCommand(.extrude) { $0.amount = "(1 in - 115 mm / 100) / 2"; $0.direction = .symmetric }
        let draft = try XCTUnwrap(document.command), revision = document.part.package.manifest.revision
        XCTAssertTrue(document.canEditCommandProfile)
        await document.previewAndAssert()
        let original = try document.firstPreviewBody()
        XCTAssertEqual(original.scene.properties.volume, 29_100, accuracy: 1e-6)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.id, profile.id)
        XCTAssertNil(document.command)
        XCTAssertNil(document.preview)
        document.cancelSketchEditing()
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.command, draft)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        XCTAssertEqual(document.part.package.manifest.revision, revision)

        await document.changeAndWait { $0.amount = "0 mm" }
        let rejected = try XCTUnwrap(document.error)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.id, profile.id)
        document.cancelSketchEditing()
        XCTAssertFalse(document.isWorking)
        XCTAssertEqual(document.command?.amount, "0 mm")
        XCTAssertEqual(document.error, rejected)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === original.scene.solid)
        XCTAssertEqual(document.part.package.manifest.revision, revision)

        await document.changeAndAssertPreview { $0.amount = draft.amount }
        document.editCommandProfile()
        let circle = SketchEntity(.circle(center: Point2(30, 20), radius: 2))
        document.editSketch { $0.entities.append(circle) }
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")
        XCTAssertEqual(document.command, draft)
        XCTAssertNil(document.preview)
        XCTAssertEqual(document.part.package.manifest.revision, revision + 1)
        await document.previewAndWait()
        let body = try XCTUnwrap(document.preview?.result.bodies.first, document.error ?? "")
        XCTAssertEqual(body.scene.properties.volume, (2_400 - 4 * .pi) * 12.125, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.minimum.z, -6.0625, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, revision + 2)
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertTrue(document.part.sketches[profile.id]?.solution.sketch.entities.contains { $0.id == circle.id } == true)
    }

    @MainActor func testEditProfileWaitsForDownstreamReviewBeforeResumingTheCommand() async throws {
        let history = makeHistory(), corners = [Point2.zero, Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let segments = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % corners.count])) }
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: segments))),
                              inputs: [.datum(.xy)], to: history)
        let stock = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        let body = try firstBody(in: history)
        let outside = SketchDraft(entities: [SketchEntity(.circle(center: Point2(90, 50), radius: 2))])
        let cutter = try await add(Feature.sketch(outside), to: history)
        let cut = try await add(.extrude(.init(distance: 3, mode: .cut)), inputs: [.profile(profile.id), .target(body.version)], to: history)
        var damaged = history.current.package
        damaged.manifest.features[0].parameters =
            .sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: Array(segments.dropLast()))))
        damaged.manifest.features[3].inputs[0] = .profile(cutter.id)
        let document = try await openDocument(copyOf: damaged, assertNoError: false)
        XCTAssertEqual(document.part.states[cut.id]?.title, "Blocked")
        let revision = document.part.package.manifest.revision
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        let draft = try XCTUnwrap(document.command)
        await document.previewAndWait()
        let initialError = try XCTUnwrap(document.error)
        XCTAssertFalse(document.profileIssues.isEmpty)
        for keep in [false, true] {
            document.editCommandProfile()
            document.editSketch { $0.entities.append(segments[3]) }
            await document.finishSketchAndWait()
            let review = try XCTUnwrap(document.confirmation, document.error ?? "")
            XCTAssertEqual(review.downstreamProblems.map(\.id), [cut.id])
            XCTAssertEqual(review.result.states[cut.id]?.title, "Failed")
            XCTAssertNil(document.command)
            XCTAssertEqual(document.sketch?.id, profile.id)
            XCTAssertEqual(document.part.package.manifest.revision, revision)
            if keep { document.keepChange() }
            else { document.cancelCommand() }
            XCTAssertNil(document.confirmation)
            XCTAssertNil(document.sketch)
            XCTAssertNil(document.preview)
            XCTAssertEqual(document.command, draft)
            XCTAssertEqual(document.part.package.manifest.revision, revision + (keep ? 1 : 0))
            XCTAssertEqual(document.error, keep ? nil : initialError)
        }
    }

    @MainActor func testOpenProfileSaveAndStrictPackageRejection() async throws {
        let part = makeHistory(), line = SketchDraft(entities: [SketchEntity(.line(.zero, Point2(5, 0)))])
        let feature = try await add(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: line)), inputs: [.datum(.xy)], to: part)
        let file = try temporaryFolder().appendingPathComponent("Open Sketch.maccad")
        try await NativePackage.save(part.current.package, to: file)
        let replay = try await NativePackage.open(file)
        XCTAssertEqual(replay.manifest.features, [feature])
        let extrude = Feature.extrude(feature.id, distance: 8), committed = part.current.package.manifest
        try await assertGeometryFailure("An open sketch cannot be extruded.") {
            try await append(extrude, to: part)
        } verify: { failure in
            XCTAssertEqual(failure.affectedSketchEntities, Set(line.entities.map { $0.id.description }))
            XCTAssertTrue(failure.message.contains("open endpoints"))
            XCTAssertEqual(part.current.package.manifest, committed)
        }
        let manifest = file.appendingPathComponent("manifest.json"), data = try Data(contentsOf: manifest)
        let duplicateKey = Data("{\"revision\":0,".utf8) + Data(data.dropFirst())
        try duplicateKey.write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("Expected duplicate key rejection")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Duplicate")) }
    }

    @MainActor func testProjectFaceBoundaryRejectsCoincidentCapsAndAcceptsDisjointBoundary() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var outline = SketchDraft()
        try outline.rectangle(.zero, Point2(60, 40), dimensioned: true)
        try outline.positionedCircle(center: Point2(30, 20), radius: 5)
        let plateSketch = Feature.sketch(outline), plateSweep = Feature.extrude(plateSketch.id, distance: 8)
        let otherSketch = try Feature.rectSketch(Point2(100, 0), Point2(120, 10))
        let otherSweep = Feature.extrude(otherSketch.id, distance: 4)
        try await append([plateSketch, plateSweep, otherSketch, otherSweep], to: history)
        let plate = try bodyFor(plateSweep.id, in: history), other = try bodyFor(otherSweep.id, in: history)
        let top = try await plate.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let bottom = try await plate.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let disjoint = try await other.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        XCTAssertNotEqual(top, bottom)

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let manifest = document.part.package.manifest
        document.showSketch(.init(name: "Projected Caps", frame: SketchFrame(.xy), support: .datum(.xy), planeOffset: .init(value: 12)))
        XCTAssertFalse(document.canUndo)
        document.beginSketchProjection(faceBoundary: true)
        document.previewSketchProjection(.init(kind: .face, version: plate.version, key: top), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.viewportSketchProjections.count, 5, document.error ?? "")
        document.applySketchProjection()
        let original = try XCTUnwrap(document.sketch)
        XCTAssertEqual(original.projectedEdges.count, 5)
        XCTAssertEqual(original.draft.entities.compactMap { $0.curve.radius }, [5])

        document.beginSketchProjection(faceBoundary: true)
        document.previewSketchProjection(.init(kind: .face, version: plate.version, key: bottom), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertTrue(document.error?.contains("coincides with another projected curve") == true, document.error ?? "No diagnostic")
        XCTAssertNil(document.sketchEdgeProjection?.solution)
        XCTAssertTrue(document.viewportSketchProjections.isEmpty)
        document.applySketchProjection()
        XCTAssertEqual(document.sketch?.draft, original.draft)
        XCTAssertEqual(document.sketch?.projectedEdges, original.projectedEdges)
        XCTAssertEqual(document.part.package.manifest, manifest)
        document.cancelSketchProjection()
        document.undo()
        XCTAssertTrue(document.sketch?.draft.entities.isEmpty == true)
        XCTAssertTrue(document.sketch?.projectedEdges.isEmpty == true)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, original.draft)
        XCTAssertEqual(document.sketch?.projectedEdges, original.projectedEdges)

        document.beginSketchProjection(faceBoundary: true)
        document.previewSketchProjection(.init(kind: .face, version: other.version, key: disjoint), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.viewportSketchProjections.count, 4, document.error ?? "")
        document.applySketchProjection()
        let updated = try XCTUnwrap(document.sketch)
        XCTAssertEqual(updated.draft.entities.count, 9)
        XCTAssertEqual(Array(updated.projectedEdges.prefix(5)), original.projectedEdges)
        XCTAssertEqual(updated.projectedEdges.count, 9)
        let selected = original.projectedEntities
        document.beginSketchProjection(replacing: selected, faceBoundary: true)
        document.previewSketchProjection(.init(kind: .face, version: other.version, key: disjoint), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertNil(document.sketchEdgeProjection?.solution)
        document.applySketchProjection()
        XCTAssertEqual(document.sketch?.projectedEdges, updated.projectedEdges)
        document.previewSketchProjection(.init(kind: .face, version: plate.version, key: bottom), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.viewportSketchProjections.count, 5, document.error ?? "")
        document.applySketchProjection()
        let replaced = try XCTUnwrap(document.sketch)
        XCTAssertEqual(replaced.draft, updated.draft)
        XCTAssertEqual(replaced.projectedEntities, updated.projectedEntities)
        XCTAssertEqual(replaced.projectedEdges.suffix(4), updated.projectedEdges.suffix(4))
        XCTAssertNotEqual(replaced.projectedEdges.prefix(5), updated.projectedEdges.prefix(5))
        document.undo()
        XCTAssertEqual(document.sketch?.projectedEdges, updated.projectedEdges)
        document.redo()
        document.makeSketchProjectionsIndependent(selected)
        for _ in 0..<250 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(10)) }
        let detached = try XCTUnwrap(document.sketch)
        XCTAssertEqual(detached.projectedEdges, Array(updated.projectedEdges.suffix(4)))
        XCTAssertEqual(detached.worldProjectedEdgeIDs, detached.projectedEntities)
        XCTAssertEqual(detached.draft.entities, updated.draft.entities)
        XCTAssertTrue(detached.draft.constraints.allSatisfy { !$0.anchorsProjectedCurve(in: selected) })
        document.undo()
        XCTAssertEqual(document.sketch?.projectedEdges, replaced.projectedEdges)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")
        let reopened = try await saveAndReopenDocument(document, geometry: service).document
        history.open(try await history.prepareOpen(reopened.part.package))
        XCTAssertEqual(history.current.sketches[updated.id]?.solution.sketch, updated.draft)
        let sweep = try await add(Feature.extrude(updated.id, distance: 3), to: history)
        let bodies = history.current.bodies.filter { $0.version.featureId == sweep.id }
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(bodies.reduce(0) { $0 + $1.scene.properties.volume }, (2_600 - 25 * .pi) * 3, accuracy: 1e-6)
    }

    @MainActor func testProjectedConstructionEdgeDrivesAMidpointThroughResizeAndReopen() async throws {
        let history = makeHistory()
        var rectangle = SketchDraft()
        let sides = try rectangle.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let stockSketch = Feature.sketch(rectangle), stock = Feature.extrude(stockSketch.id, distance: 8)
        try await append([stockSketch, stock], to: history)
        let source = try firstBody(in: history)
        let sourceEdge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 40) < 1e-6 && abs($0.z - 8) < 1e-6 }
        }
        let (layout, guide, circle, fixes) = try await projectedMidpointCircle(from: source, edge: sourceEdge, offset: 10)
        let pin = Feature.extrude(layout.id, distance: 3)
        try await append([layout, pin], to: history)
        let pinBody = try bodyFor(pin.id, in: history)
        let firstDraft = try XCTUnwrap(history.current.sketches[layout.id]?.solution.sketch)
        let firstLine = try XCTUnwrap(firstDraft.entities.first { $0.id == guide }?.curve)
        func assertLayout(in result: PartEvaluation, width: Double) throws {
            let saved = try XCTUnwrap(result.package.manifest.features.first { $0.id == layout.id })
            XCTAssertEqual(saved.projectedEdgeInputs, [.projectedEdge(source.version, sourceEdge, guide)])
            guard case .sketch(let persisted) = saved.parameters else { return XCTFail("Expected the linked sketch.") }
            let solved = try XCTUnwrap(result.sketches[layout.id]?.solution)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(Set(SketchProjection.fixedConstraints(for: guide, in: solved.sketch)), fixes)
            let projected = try XCTUnwrap(solved.sketch.entities.first { $0.id == guide })
            XCTAssertTrue(projected.construction)
            for role in [SketchRef.Role.start, .end] {
                let original = try XCTUnwrap(firstLine.point(role)), endpoint = try XCTUnwrap(projected.curve.point(role))
                assertXY(endpoint, original.x < 30 ? 0 : width, 40, accuracy: 1e-5)
                let lock = try XCTUnwrap(persisted.constraints.first { fixes.contains($0.id) && $0.refs == [SketchRef(guide, role)] })
                guard case .point(let fixed)? = lock.value else { return XCTFail("Expected a saved endpoint position.") }
                assertXY(fixed, endpoint.x, endpoint.y, accuracy: 1e-5)
            }
            let center = try XCTUnwrap(solved.sketch.entities.first { $0.id == circle }?.curve.point(.center))
            assertXY(center, width / 2, 40, accuracy: 1e-5)
            let rebuilt = try XCTUnwrap(result.versions[pinBody.version])
            XCTAssertEqual(rebuilt.scene.properties.minimum.x, width / 2 - 2, accuracy: 1e-5)
            XCTAssertEqual(rebuilt.scene.properties.minimum.z, 10, accuracy: 1e-5)
            XCTAssertEqual(rebuilt.scene.properties.volume, 12 * .pi, accuracy: 1e-6)
        }
        try assertLayout(in: history.current, width: 60)
        let widthDimension = try XCTUnwrap(rectangle.constraints.firstIndex {
            $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)]
        })
        rectangle.constraints[widthDimension].value = .scalar(80)
        try await edit(history, editing: stockSketch.id, checkDownstream: true) { $0.manifest.features[0].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: rectangle)) }
        try assertLayout(in: history.current, width: 80)
        history.undo()
        try assertLayout(in: history.current, width: 60)
        history.redo()
        try assertLayout(in: history.current, width: 80)
        let reopened = try await roundTrip(history, named: "Projected Midpoint.maccad")
        try assertLayout(in: reopened, width: 80)
        var forwardReference = reopened.package.manifest
        forwardReference.features[2].inputs[1] = .projectedEdge(pinBody.version, sourceEdge, guide)
        XCTAssertThrowsError(try forwardReference.validate())
        var duplicateLink = reopened.package.manifest
        duplicateLink.features[2].inputs.append(.projectedEdge(source.version, sourceEdge, guide))
        XCTAssertThrowsError(try duplicateLink.validate())
    }

    @MainActor func testShowProjectedEdgeSourcePreservesTheNativeDraftAndEditsTheAuthoringSketch() async throws {
        let history = makeHistory()
        var base = SketchDraft()
        let sides = try base.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let width = try XCTUnwrap(base.constraints.first { $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)] })
        let profile = Feature.sketch(base, name: "Stock Profile")
        let stock = Feature.extrude(profile.id, distance: 8, name: "Stock Extrusion")
        try await append([profile, stock], to: history)
        let original = try bodyFor(stock.id, in: history)
        let registered = Feature(.transform(.init(translation: SIMD3(12, 0, 0))), inputs: [.target(original.version)], name: "Register Stock")
        try await append(registered, to: history)
        let source = try bodyFor(registered.id, in: history)
        let edge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 40) < 1e-6 && abs($0.z - 8) < 1e-6 }
        }
        let (rawLayout, guide, circle, _) = try await projectedMidpointCircle(from: source, edge: edge, offset: 10)
        var layout = rawLayout
        layout.name = "Linked Pin Layout"
        let pin = Feature.extrude(layout.id, distance: 3, name: "Locator Pin")
        let moved = Feature(.transform(.init(translation: SIMD3(65, 0, 0))), inputs: [.target(source.version)], name: "Later Stock Move")
        try await append([layout, pin, moved], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let saved = document.part.package.manifest, camera = document.camera
        let pinID = try bodyFor(pin.id, in: history).id
        document.editFeature(layout.id)
        await document.waitUntilIdle()
        let session = try XCTUnwrap(document.sketch)
        let reference = try XCTUnwrap(document.sketchProjectionSources(for: session)[guide])
        XCTAssertEqual(reference.featureName, "Register Stock")
        XCTAssertEqual(reference.sketch?.id, profile.id)
        XCTAssertEqual(reference.sketch?.name, "Stock Profile")
        let selection = SketchRef(circle, .entity)
        document.sketchTools.select(selection, additive: false)

        document.sketchTools.guides = [.zero]
        document.showSketchProjectionSource(guide)
        document.finishSketch(editingSourceOf: guide)
        XCTAssertTrue(document.showsSketchCanvas)
        XCTAssertNil(document.sketchProjectionVisit)
        XCTAssertFalse(document.isWorking)
        document.sketchTools.guides = []

        let returnCamera = document.camera
        document.showSketchProjectionSource(guide)
        XCTAssertEqual(document.workspace, .solid)
        XCTAssertEqual(document.part.active[source.id]?.featureId, moved.id)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [source.version])
        XCTAssertEqual(document.visibleGeometry.first?.scene.properties.minimum.x, 12)
        XCTAssertEqual(document.viewportSubshapePicks, [reference.pick])
        XCTAssertEqual(reference.pick.key, edge)
        XCTAssertNotNil(reference.pick.meshOrdinal)
        XCTAssertFalse(document.canPickInViewport)

        let renderer = try ViewportRenderer()
        try renderer.setMeshes(document.visibleGeometry.map(\.scene.mesh), light: false)
        func viewportImage() async throws -> CGImage {
            try await renderer.captureViewport(width: 640, height: 420, camera: document.camera, framing: nil,
                                               blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background,
                                               contourWidth: 1)
        }
        let unmarked = try await viewportImage()
        try renderer.setSelection(document.viewportSubshapePicks, in: document.visibleGeometry, light: false, increasedContrast: false)
        let marked = try await viewportImage()
        let plainPixels = try XCTUnwrap(unmarked.dataProvider?.data) as Data
        let highlightedPixels = try XCTUnwrap(marked.dataProvider?.data) as Data
        XCTAssertGreaterThan(zip(plainPixels, highlightedPixels).filter { abs(Int($0.0) - Int($0.1)) > 12 }.count, 100)

        document.switchWorkspace(to: .sketch)
        XCTAssertEqual(document.camera, returnCamera)
        document.showSketchProjectionSource(guide)
        document.orient(.bottom, animated: false)
        document.cancelCommand()
        XCTAssertEqual(document.camera, returnCamera)
        XCTAssertEqual(document.sketch?.draft, session.draft)
        XCTAssertTrue(document.sketchTools.selection.contains(selection))
        XCTAssertEqual(document.part.package.manifest, saved)

        document.finishSketch(editingSourceOf: guide)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.id, profile.id, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, saved)
        XCTAssertFalse(document.canUndo)
        func assertPin(at x: Double) throws {
            let downstream = try bodyFor(pin.id, in: document.part)
            XCTAssertEqual(downstream.id, pinID)
            XCTAssertEqual(downstream.scene.properties.minimum.x, x - 2, accuracy: 1e-5)
            XCTAssertEqual(document.part.states[layout.id], .valid)
        }
        try assertPin(at: 42)
        await document.finishSketchAndWait(applying: [width.id: .scalar(80)])
        try assertPin(at: 52)
        XCTAssertEqual(document.camera, camera)
        document.undo(); try assertPin(at: 42)
        document.redo(); try assertPin(at: 52)
        try await reopenSaved(document, named: "Linked Source.maccad")
        try assertPin(at: 52)
    }

    @MainActor func testEditingProjectionSourceCommitsPendingDestinationDimensionsFirst() async throws {
        let history = makeHistory()
        let profile = try Feature.rectSketch(.zero, Point2(60, 40), dimensioned: true)
        let stock = Feature.extrude(profile.id, distance: 8)
        try await append([profile, stock], to: history)
        let source = try bodyFor(stock.id, in: history)
        let edge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 40) < 1e-6 && abs($0.z - 8) < 1e-6 }
        }
        let (layout, guide, circle, _) = try await projectedMidpointCircle(from: source, edge: edge, offset: 10)
        let pin = Feature.extrude(layout.id, distance: 3)
        try await append([layout, pin], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.editFeature(layout.id)
        await document.waitUntilIdle()
        let radius = try XCTUnwrap(document.sketch?.draft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)] })
        document.finishSketch(applying: [radius.id: .scalar(3)], editingSourceOf: guide)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketch?.id, profile.id, document.error ?? "")
        XCTAssertEqual(try bodyFor(pin.id, in: document.part).scene.properties.volume, 27 * .pi, accuracy: 1e-6)
        document.cancelSketchEditing()
        document.undo()
        XCTAssertEqual(try bodyFor(pin.id, in: document.part).scene.properties.volume, 12 * .pi, accuracy: 1e-6)
    }

    @MainActor func testEditingThreeVertexPlaneRefreshesItsLinkedProjectionBeforeFinish() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 20), thickness: 20, geometry: service)
        let mesh = stock.scene.mesh
        func vertexKey(at point: SIMD3<Double>) throws -> String {
            let ordinal = try XCTUnwrap(mesh.vertexReferences.keys.first {
                simd_distance(mesh.worldPoint(mesh.corners[Int($0) - 1]), point) < 1e-7
            })
            return try XCTUnwrap(mesh.vertexReferences[ordinal])
        }
        let origin = SIMD3<Double>(0, 0, 20)
        let initialVertices = [origin, SIMD3(60, 0, 20), SIMD3(0, 20, 20)]
        let supports: [FeatureInput] = try initialVertices.map { .vertex(stock.version, try vertexKey(at: $0)) }
        let tiltedCorner = try vertexKey(at: SIMD3(0, 20, 0))
        let collapsedCorner = try vertexKey(at: .zero)
        let tiltedSupports = Array(supports.prefix(2)) + [.vertex(stock.version, tiltedCorner)]
        let edge = try stock.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.x - 60) < 1e-7 && abs($0.z - 20) < 1e-7 }
        }
        let projected = try await projectedMidpointCircle(from: stock, edge: edge, offset: 20)
        guard case .sketch(let initial) = projected.feature.parameters else { return XCTFail("Expected a projected sketch.") }
        let link = FeatureInput.projectedEdge(stock.version, edge, projected.guide)
        let frame = SketchFrame(origin: origin, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let lift = try ParameterFormula("projection_lift", unit: .mm)
        let liftExpression = FeatureExpression(field: .planeOffset, formula: lift)
        try await setParameters([.init(name: "projection_lift", kind: .length, formula: .init("2 mm", unit: .mm))], in: history)
        let layout = Feature(.sketch(.init(frame: frame, draft: initial.draft, planeOffset: 2)),
                             inputs: supports + [link], name: "Tilted Projection Layout", expressions: [liftExpression])
        try await append(layout, to: history)
        let expectedLift = try lift.bindingParameters(to: history.current.package.manifest.parameterIDsByName)
        let expectedLiftExpression = FeatureExpression(field: .planeOffset, formula: expectedLift)

        let projectedConstraintIDs = Set(initial.draft.constraints.map(\.id))
        let midpoint = try XCTUnwrap(initial.draft.constraints.first { $0.kind == .midpoint })
        func check(_ draft: SketchDraft, status: SketchSolution.Status?, degrees: Int?, projectedLength: Double) throws {
            XCTAssertEqual(status, .fullyConstrained)
            XCTAssertEqual(degrees, 0)
            XCTAssertEqual(Set(draft.constraints.map(\.id)), projectedConstraintIDs)
            XCTAssertEqual(draft.constraints.first { $0.id == midpoint.id }, midpoint)
            XCTAssertEqual(Set(SketchProjection.fixedConstraints(for: projected.guide, in: draft)), projected.fixConstraints)
            let line = try XCTUnwrap(draft.entities.first { $0.id == projected.guide })
            XCTAssertTrue(line.construction)
            let start = try XCTUnwrap(line.curve.point(.start)), end = try XCTUnwrap(line.curve.point(.end))
            XCTAssertEqual(start.x, 60, accuracy: 1e-7)
            XCTAssertEqual(end.x, 60, accuracy: 1e-7)
            XCTAssertEqual(min(start.y, end.y), 0, accuracy: 1e-7)
            XCTAssertEqual(max(start.y, end.y), projectedLength, accuracy: 1e-7)
            let circle = try XCTUnwrap(draft.entities.first { $0.id == projected.circle })
            assertXY(try XCTUnwrap(circle.curve.point(.center)), 60, projectedLength / 2, accuracy: SketchSolver.linearTolerance)
            XCTAssertEqual(try XCTUnwrap(circle.curve.radius), 2, accuracy: 1e-7)
        }
        let original = try XCTUnwrap(history.current.sketches[layout.id]?.solution)
        try check(original.sketch, status: original.status, degrees: original.degreesOfFreedom, projectedLength: 20)

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectFeature(layout.id)
        document.editVertexPlane()
        await document.waitUntilIdle()
        let committed = document.part.package.manifest
        document.setVertexPlaneKey(collapsedCorner, for: .planeSide)
        await document.waitUntilIdle()
        XCTAssertTrue(document.vertexPlane?.ready == true)
        document.openVertexPlaneSketch()
        await document.waitUntilIdle()
        XCTAssertNil(document.sketch)
        XCTAssertTrue(document.vertexPlane?.ready == true)
        XCTAssertTrue(document.error?.contains("Projected Edge 1: The edge projects to less than 0.001 mm") == true)
        XCTAssertEqual(document.profileIssues, [projected.guide.description])
        XCTAssertEqual(document.part.package.manifest, committed)

        document.setVertexPlaneKey(tiltedCorner, for: .planeSide)
        await document.waitUntilIdle()
        XCTAssertTrue(document.vertexPlane?.ready == true, document.error ?? "No valid tilted plane preview.")
        document.openVertexPlaneSketch()
        await document.waitUntilIdle()
        let opened = try XCTUnwrap(document.sketch)
        XCTAssertTrue(document.profileIssues.isEmpty)
        let expectedLength = 20 / sqrt(2.0)
        assertDistance(opened.frame.yDirection, SIMD3(0, 1 / sqrt(2.0), -1 / sqrt(2.0)), accuracy: 1e-7)
        XCTAssertEqual(opened.supports, tiltedSupports)
        XCTAssertEqual(opened.projectedEdges, [link])
        XCTAssertEqual(opened.planeOffset.value, 2)
        XCTAssertEqual(opened.planeOffset.formula, expectedLift)
        try check(opened.draft, status: opened.status, degrees: opened.degreesOfFreedom, projectedLength: expectedLength)

        func checkCommitted(_ part: PartEvaluation) throws {
            XCTAssertEqual(part.states[layout.id], .valid)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == layout.id })
            XCTAssertEqual(saved.inputs, tiltedSupports + [link])
            XCTAssertEqual(saved.expressions, [expectedLiftExpression])
            let solved = try XCTUnwrap(part.sketches[layout.id]?.solution)
            try check(solved.sketch, status: solved.status, degrees: solved.degreesOfFreedom, projectedLength: expectedLength)
        }
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "The tilted sketch did not finish.")
        try checkCommitted(document.part)
        try await reopenSaved(document, named: "Tilted Projection Layout.maccad")
        try checkCommitted(document.part)
    }

    @MainActor func testCollapsedOrMissingProjectionBlocksDependentsAndCanBeReplaced() async throws {
        let history = makeHistory()
        var rectangle = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let stockSketch = Feature.sketch(rectangle), stock = Feature.extrude(stockSketch.id, distance: 8)
        try await append([stockSketch, stock], to: history)
        let stockVersion = try XCTUnwrap(history.current.bodies.first?.version), shift = SIMD3<Double>(10, 20, 0)
        let (source, move) = try await addBody(.transform(.init(translation: shift)), inputs: [.target(stockVersion)], to: history)
        let sourceEdge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 60) < 1e-6 && abs($0.z - 8) < 1e-6 }
        }
        let (layout, guide, circle, fixes) = try await projectedMidpointCircle(from: source, edge: sourceEdge, offset: 20)
        let pin = Feature.extrude(layout.id, distance: 3)
        try await append([layout, pin], to: history)
        let prior = history.current.package.manifest, previousPin = try bodyFor(pin.id, in: history)
        let candidate = try await prepareEdit(history, editing: move.id) { $0.manifest.features[2].parameters = .transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: shift)) }
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [layout.id, pin.id])
        XCTAssertEqual(candidate.result.states[layout.id]?.title, "Blocked")
        XCTAssertEqual(candidate.result.states[pin.id]?.title, "Blocked")
        XCTAssertTrue(candidate.result.blockedInput(for: layout.id)?.fields.contains(.edges) == true)
        XCTAssertEqual(history.current.package.manifest, prior)
        XCTAssertTrue(history.current.versions[previousPin.version]?.scene.solid === previousPin.scene.solid)
        try history.commit(candidate)
        let turned = try XCTUnwrap(history.current.versions[source.version])
        let replacement = try turned.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.x - 10) < 1e-6 && abs($0.z) < 1e-6 }
        }
        try await edit(history, editing: layout.id) { $0.manifest.features[3].inputs[1] = .projectedEdge(source.version, replacement, guide) }
        let solved = try XCTUnwrap(history.current.sketches[layout.id]?.solution.sketch)
        XCTAssertEqual(Set(SketchProjection.fixedConstraints(for: guide, in: solved)), fixes)
        let center = try XCTUnwrap(solved.entities.first { $0.id == circle }?.curve.point(.center))
        assertXY(center, 10, 40, accuracy: 1e-5)
        XCTAssertEqual(history.current.states[pin.id], .valid)
        XCTAssertEqual(history.current.active[previousPin.id], previousPin.version)
        var suppressed = history.current.package
        suppressed.manifest.features[2].enabled = false
        let missing = try await history.prepare(suppressed, deletingOrSuppressing: move.id)
        XCTAssertEqual(missing.downstreamProblems.map(\.id), [layout.id, pin.id])
        XCTAssertEqual(missing.result.states[layout.id]?.title, "Blocked")
        XCTAssertTrue(missing.result.blockedInput(for: layout.id)?.fields.contains(.edges) == true)
        XCTAssertEqual(history.current.states[layout.id], .valid)
        guard case .sketch(var independent) = suppressed.manifest.features[3].parameters else { return XCTFail("Expected the linked sketch.") }
        var draft = independent.draft
        SketchProjection.makeIndependent(guide, in: &draft)
        independent.constraints = draft.constraints
        suppressed.manifest.features[3].parameters = .sketch(independent)
        suppressed.manifest.features[3].inputs.removeLast()
        try history.commit(try await history.prepare(suppressed, editing: layout.id))
        XCTAssertEqual(history.current.states[pin.id], .valid)
        let independentCenter = try XCTUnwrap(history.current.sketches[layout.id]?.solution.sketch.entities.last?.curve.point(.center))
        assertXY(independentCenter, center.x, center.y, accuracy: 1e-5)
    }

    @MainActor func testReplacingUnavailableSketchSupportKeepsMissingProjectionRepairable() async throws {
        let service = geometry
        let (history, source, sourceExtrusion) = try await makeStockHistory(thickness: 8, geometry: service)
        let sourceFace = try await source.topFace(at: 8, geometry: service)
        let sourceEdge = try source.edgeKey { points in
            points.count == 2 && points.allSatisfy { abs($0.y - 40) < 1e-7 && abs($0.z - 8) < 1e-7 }
        }
        let outline = try await add(Feature.rectSketch(.zero, Point2(70, 50)), to: history)
        let spareExtrusion = try await add(Feature.extrude(outline.id, distance: 8, name: "Replacement Support Pad"), to: history)
        let spare = try bodyFor(spareExtrusion.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 6))), inputs: [.target(spare.version)],
                                 name: "Raise Replacement Pad", to: history)
        let movedSpare = try bodyFor(move.id, in: history)
        let spareFace = try await movedSpare.topFace(at: 14, geometry: service)

        let projected = try await projectedMidpointCircle(from: source, edge: sourceEdge, offset: 8)
        guard case .sketch(let initial) = projected.feature.parameters else { return XCTFail("Expected a projected sketch.") }
        let link = FeatureInput.projectedEdge(source.version, sourceEdge, projected.guide)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 8)
        let layout = Feature(.sketch(.init(frame: frame, draft: initial.draft)),
                             inputs: [.face(source.version, sourceFace.key), link], name: "Sketch with Missing Support and Link")
        let pin = Feature.extrude(layout.id, distance: 3, name: "Projection Pin")
        try await append([layout, pin], to: history)
        let original = try XCTUnwrap(history.current.sketches[layout.id]?.solution.sketch)
        let originalBody = try bodyFor(pin.id, in: history)
        let blocked = try await prepareFeatureEdit(sourceExtrusion.id, in: history, deletingOrSuppressing: sourceExtrusion.id) {
            $0.enabled = false
        }
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [layout.id, pin.id])
        assertBlocked(blocked.result, feature: layout.id, fields: [.support], downstream: [pin.id])
        try history.commit(blocked)

        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        defer { document.cancelOperations() }
        document.editFeature(layout.id)
        XCTAssertNotNil(document.faceRepair)
        document.selectReplacementSupport(.body(movedSpare.version))
        document.selectReplacementFace(spareFace.key)
        await document.waitUntilIdle()
        XCTAssertEqual(try XCTUnwrap(document.faceRepair?.frame).origin.z, 14, accuracy: 1e-7)
        document.continueFaceRepair()
        await document.waitUntilIdle()

        let repair = try XCTUnwrap(document.sketch, document.error ?? "Expected the sketch reference repair editor.")
        let newSupport = FeatureInput.face(movedSpare.version, spareFace.key)
        XCTAssertEqual(repair.supports, [newSupport])
        XCTAssertEqual(repair.projectedEdges, [link])
        XCTAssertEqual(repair.draft.entities, original.entities)
        XCTAssertEqual(repair.draft.constraints, original.constraints)
        XCTAssertNil(repair.status)
        XCTAssertNil(repair.degreesOfFreedom)
        XCTAssertEqual(document.error, "Projected Edge 1: The source body is unavailable. Choose a replacement edge.")

        document.makeSketchProjectionIndependent(projected.guide)
        try await waitUntil { !document.isSolvingSketchDraft }
        XCTAssertFalse(document.isSolvingSketchDraft)
        let detached = try XCTUnwrap(document.sketch)
        XCTAssertTrue(detached.projectedEdges.isEmpty)
        XCTAssertEqual(detached.status, .underconstrained)
        XCTAssertEqual(detached.draft.entities, original.entities)
        XCTAssertEqual(detached.draft.constraints, original.constraints.filter { !projected.fixConstraints.contains($0.id) })
        XCTAssertNil(document.error)
        await document.finishSketchAndWait()

        XCTAssertNil(document.sketch, document.error ?? "The repaired sketch did not finish.")
        assertValid(document.part, layout.id, pin.id)
        let saved = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.inputs, [newSupport])
        let solved = try XCTUnwrap(document.part.sketches[layout.id])
        XCTAssertEqual(solved.frame.origin.z, 14, accuracy: 1e-7)
        XCTAssertEqual(solved.solution.sketch.entities, original.entities)
        let rebuilt = try bodyFor(pin.id, in: document.part)
        XCTAssertEqual(rebuilt.version, originalBody.version)
        XCTAssertEqual(rebuilt.scene.properties.minimum.z, 14, accuracy: 1e-7)
        XCTAssertEqual(rebuilt.scene.properties.volume, 12 * .pi, accuracy: 1e-6)
    }

    @MainActor func testProjectedBoreDrivesConcentricEqualRadiusGeometryThroughResizeAndReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let bore = SketchEntity(.circle(center: Point2(10, 12), radius: 3))
        let stockOutline = SketchEntity(.circle(center: Point2(10, 12), radius: 22))
        var stockDraft = SketchDraft(entities: [stockOutline, bore])
        let stockSketch = Feature.sketch(stockDraft), ring = Feature.extrude(stockSketch.id, distance: 8)
        try await append([stockSketch, ring], to: history)
        let source = try firstBody(in: history), mesh = source.scene.mesh
        let rim = try XCTUnwrap(mesh.circularEdges.first { abs($0.radius - 3) < 1e-8 && abs(mesh.worldPoint($0.center).z - 8) < 1e-8 })
        let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
        XCTAssertEqual(mesh.edges.first { $0.key == rim.key }?.isCircular, true)
        let exact = try await geometry.projectionGeometry(ofEdge: key, on: source.scene.solid)
        let project = try SketchProjection.curve(exact, in: frame.placed(atSketchOffset: 12), coordinateSpace: .datum)
        XCTAssertEqual(project, bore.curve)
        XCTAssertThrowsError(try SketchProjection.curve(exact, in: SketchFrame(.xz), coordinateSpace: .datum)) {
            XCTAssertEqual(($0 as? GeometryFailure)?.kind, .reference)
        }
        let guide = CADID(), pinProfile = SketchEntity(.circle(center: Point2(11, 11), radius: 2))
        var draft = SketchDraft(entities: [pinProfile])
        try SketchProjection.add(project, id: guide, to: &draft)
        let references = [SketchRef(pinProfile.id, .entity), SketchRef(guide, .entity)]
        draft.constraints += [.init(.concentric, references), .init(.equalRadius, references)]
        let anchor = try XCTUnwrap(SketchProjection.fixedConstraints(for: guide, in: draft).first)
        let layout = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: 12)),
                             inputs: [.datum(.xy), .projectedEdge(source.version, key, guide)])
        let pin = Feature.extrude(layout.id, distance: 6)
        try await append([layout, pin], to: history)
        let output = try bodyFor(pin.id, in: history).version
        func check(_ result: PartEvaluation, center: Point2, radius: Double) throws {
            let solved = try XCTUnwrap(result.sketches[layout.id]?.solution)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(SketchProjection.fixedConstraints(for: guide, in: solved.sketch), [anchor])
            let guideCurve = try XCTUnwrap(solved.sketch.entities.first { $0.id == guide }?.curve)
            XCTAssertEqual(guideCurve, .circle(center: center, radius: radius))
            let pinCurve = try XCTUnwrap(solved.sketch.entities.first { $0.id == pinProfile.id }?.curve)
            let pinCenter = try XCTUnwrap(pinCurve.point(.center))
            XCTAssertLessThan(simd_distance(pinCenter, center), 1e-7)
            XCTAssertEqual(try XCTUnwrap(pinCurve.radius), radius, accuracy: 1e-7)
            let body = try XCTUnwrap(result.versions[output])
            XCTAssertEqual(body.scene.properties.volume, 6 * .pi * radius * radius, accuracy: 1e-5)
            XCTAssertEqual(body.scene.properties.minimum.z, 12, accuracy: 1e-6)
        }
        try check(history.current, center: Point2(10, 12), radius: 3)
        let moved = Point2(15, 18)
        stockDraft.entities[1].curve = .circle(center: moved, radius: 5)
        try await edit(history, editing: stockSketch.id, checkDownstream: true) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: stockDraft)) }
        try check(history.current, center: moved, radius: 5)
        let reopened = try await roundTrip(history, named: "Projected Bore.maccad")
        try check(reopened, center: moved, radius: 5)
        var detachedLock = reopened.package.manifest
        detachedLock.features[2].inputs.removeLast()
        XCTAssertThrowsError(try detachedLock.validate())
    }

    @MainActor func testProjectedArcKeepsTheExactTrimAcrossOpposingFramesAndResistsDrag() async throws {
        let center = Point2(11, 7), original = Curve.arc(center: center, radius: 9, startAngle: 0.2, sweep: 1.25 * .pi)
        let arcStart = try XCTUnwrap(original.point(.start)), arcEnd = try XCTUnwrap(original.point(.end))
        let section = SketchDraft(entities: [.init(original), .init(.line(arcEnd, arcStart))])
        let extruded = try await geometry.extrude(section, frame: SketchFrame(.xy), distance: 8)
        let solid = try XCTUnwrap(extruded.first?.solid)
        let mesh = try await geometry.mesh(for: solid)
        let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 8) < 1e-8 })
        let exact = try await geometry.projectionGeometry(ofEdge: XCTUnwrap(mesh.edgeReferences[rim.key]), on: solid)
        guard case .circle(_, _, _, let radius, let sweep, false) = exact else { return XCTFail("Expected a trimmed circle.") }
        XCTAssertEqual(radius, 9, accuracy: 1e-8)
        XCTAssertEqual(abs(sweep), 1.25 * .pi, accuracy: 1e-8)
        let forward = try SketchFrame(.xy).placed(atSketchOffset: 12)
        let backward = SketchFrame(origin: forward.origin, xDirection: forward.xDirection, yDirection: -forward.yDirection)
        let first = try SketchProjection.curve(exact, in: forward, coordinateSpace: .datum)
        let second = try SketchProjection.curve(exact, in: backward, coordinateSpace: .datum)
        guard case .arc(_, _, _, let forwardSweep) = first, case .arc(_, _, _, let backwardSweep) = second else {
            return XCTFail("Both projections must retain the analytic arc.")
        }
        XCTAssertEqual(forwardSweep, -backwardSweep, accuracy: 1e-10)
        for role in [SketchRef.Role.start, .end] {
            let a = try XCTUnwrap(first.point(role)), b = try XCTUnwrap(second.point(role))
            XCTAssertLessThan(simd_distance(a, Point2(b.x, -b.y)), 1e-8)
        }
        let guide = CADID(), start = try XCTUnwrap(first.point(.start))
        let follower = SketchEntity(.line(start + Point2(0.5, 0.5), start + Point2(6, 1)))
        var layout = SketchDraft(entities: [follower])
        try SketchProjection.add(first, id: guide, to: &layout)
        layout.constraints += [.init(.coincident, [.init(guide, .start), .init(follower.id, .start)]),
            .init(.horizontal, [.init(follower.id, .entity)]),
            .init(.length, [.init(follower.id, .entity)], .scalar(5))
        ]
        let solved = try SketchSolver().solve(layout)
        XCTAssertEqual(solved.degreesOfFreedom, 0)
        XCTAssertEqual(solved.sketch.entities.first { $0.id == guide }?.curve, first)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(solved.sketch.point(.init(follower.id, .start))), start), 1e-8)
        let dragged = try SketchSolver().solve(solved.sketch, drag: .init(.init(guide, .start), to: start + Point2(1, 0)))
        XCTAssertFalse(dragged.status.accepted)
        XCTAssertEqual(dragged.sketch.entities.first { $0.id == guide }?.curve, first)
        XCTAssertThrowsError(try SketchProjection.update(.circle(center: center, radius: 9), entity: guide, in: &layout))
    }

    func testProjectedSplineKeepsExactWorldPolesThroughPlacementAndSTEP() async throws {
        let draft = SketchDraft(entities: [
            SketchEntity(.spline(start: .zero, control1: Point2(10, 19), control2: Point2(20, 8), end: Point2(30, 0))),
            SketchEntity(.line(Point2(30, 0), .zero))
        ])
        let extruded = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let original = try XCTUnwrap(extruded.first?.solid)
        let placement = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(40, 6, -2))
        let solid = try await geometry.transform(original, by: placement)
        let world: [SIMD3<Double>] = [SIMD3(40, 6, 6), SIMD3(21, 16, 6), SIMD3(32, 26, 6), SIMD3(40, 36, 6)]
        let oblique = SketchFrame(origin: SIMD3(3, -4, 2), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 0.6, 0.8))
        let roles: [SketchRef.Role] = [.start, .control1, .control2, .end]
        func verify(_ body: Solid, poles: [SIMD3<Double>]) async throws -> GeometryService.ProjectableEdge {
            let mesh = try await geometry.mesh(for: body)
            XCTAssertEqual(mesh.edges.filter(\.isSpline).count, 2)
            let rim = try XCTUnwrap(mesh.edges.first { edge in
                edge.isSpline && mesh.edgePoints[edge.points].allSatisfy { abs(mesh.worldPoint($0).z - 6) < 1e-7 }
            })
            XCTAssertTrue(rim.isProjectable)
            let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
            let exact = try await geometry.projectionGeometry(ofEdge: key, on: body)
            guard case .spline(let start, let control1, let control2, let end) = exact else {
                throw SketchError.invalid("Expected a polynomial spline edge.")
            }
            let expected = simd_distance(start, poles[0]) < 1e-7 ? poles : Array(poles.reversed())
            for (actual, pole) in zip([start, control1, control2, end], expected) { assertDistance(actual, pole, accuracy: 1e-7) }
            let projected = try SketchProjection.curve(exact, in: oblique, coordinateSpace: .planarFace)
            XCTAssertEqual(projected.kind, .spline)
            for (role, pole) in zip(roles, expected) {
                let apparent = Point2(pole.x - 3, 0.6 * (pole.y + 4) + 0.8 * (pole.z - 2))
                assertDistance(try XCTUnwrap(projected.point(role)), apparent, accuracy: 1e-7)
            }
            return exact
        }
        let exact = try await verify(solid, poles: world)
        XCTAssertThrowsError(try SketchProjection.curve(exact, in: SketchFrame(.xz), coordinateSpace: .datum)) {
            let failure = $0 as? GeometryFailure
            XCTAssertEqual(failure?.kind, .reference)
            XCTAssertEqual(failure?.fields, [.edges])
        }
        let file = try temporaryFolder().appendingPathComponent("Projectable Spline.step")
        try await geometry.writeSTEP(solid, to: file)
        let imported = try await geometry.importSTEP(file)
        XCTAssertTrue(imported.skipped.isEmpty)
        XCTAssertEqual(imported.solids.count, 1)
        let payload = try XCTUnwrap(imported.solids.first?.payload)
        _ = try await verify(geometry.decodeBRep(payload, requiringSingleSolid: true), poles: world)
        // The spline's X coordinate is linear in its parameter. A cut at X = 15
        // retains the [0, 1/2] curve, whose poles follow from de Casteljau.
        let tool = try await geometry.box(width: 16, depth: 40, height: 12)
        let right = try await geometry.transform(tool, by: .init(translation: SIMD3(15, -1, -1)))
        let trimmed = try await geometry.cut(original, with: [right])
        let placedTrim = try await geometry.transform(trimmed, by: placement)
        let trimmedPoles: [SIMD3<Double>] = [SIMD3(40, 6, 6), SIMD3(30.5, 11, 6), SIMD3(28.5, 16, 6), SIMD3(29.875, 21, 6)]
        _ = try await verify(placedTrim, poles: trimmedPoles)
    }

    @MainActor func testProjectedSplineDrivesAControlPointConstraintThroughResizeAndReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        let spline = SketchEntity(.spline(start: .zero, control1: Point2(10, 18), control2: Point2(20, 12), end: Point2(30, 0)))
        var section = SketchDraft(entities: [spline, SketchEntity(.line(Point2(30, 0), .zero))])
        let profile = Feature.sketch(section), stock = Feature.extrude(profile.id, distance: 8)
        try await append([profile, stock], to: history)
        let source = try firstBody(in: history), mesh = source.scene.mesh
        let rim = try XCTUnwrap(mesh.edges.first { edge in
            edge.isSpline && mesh.edgePoints[edge.points].allSatisfy { abs(mesh.worldPoint($0).z - 8) < 1e-7 }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[rim.key])
        let exact = try await geometry.projectionGeometry(ofEdge: key, on: source.scene.solid)
        let initial = try SketchProjection.curve(exact, in: frame.placed(atSketchOffset: 12), coordinateSpace: .datum)
        let reversed = try XCTUnwrap(initial.point(.start)).x > 15, guide = CADID()
        let center = try XCTUnwrap(initial.point(.control1)), follower = SketchEntity(.circle(center: center, radius: 2))
        var layout = SketchDraft(entities: [follower])
        try SketchProjection.add(initial, id: guide, to: &layout)
        let sourceLock = try XCTUnwrap(layout.constraints.first { $0.kind == .lockCurve })
        let coincidence = SketchConstraint(.coincident, [SketchRef(guide, .control1), SketchRef(follower.id, .center)])
        let radius = SketchConstraint(.radius, [SketchRef(follower.id, .entity)], .scalar(2))
        layout.constraints += [coincidence, radius]
        let link = FeatureInput.projectedEdge(source.version, key, guide)
        let linked = Feature(.sketch(.init(frame: frame, draft: layout, planeOffset: 12)), inputs: [.datum(.xy), link])
        let pin = Feature.extrude(linked.id, distance: 6)
        try await append([linked, pin], to: history)
        let output = try bodyFor(pin.id, in: history).version
        let roles: [SketchRef.Role] = [.start, .control1, .control2, .end]
        func verify(_ result: PartEvaluation, firstY: Double, secondY: Double) throws -> SketchDraft {
            let record = try XCTUnwrap(result.package.manifest.features.first { $0.id == linked.id })
            XCTAssertEqual(record.projectedEdgeInputs, [link])
            let solved = try XCTUnwrap(result.sketches[linked.id]?.solution)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            let guideEntity = try XCTUnwrap(solved.sketch.entities.first { $0.id == guide })
            XCTAssertTrue(guideEntity.construction)
            XCTAssertEqual(guideEntity.curve.kind, .spline)
            XCTAssertEqual(solved.sketch.constraints, [sourceLock, coincidence, radius])
            let expected = [Point2.zero, Point2(10, firstY), Point2(20, secondY), Point2(30, 0)]
            let oriented = reversed ? Array(expected.reversed()) : expected
            for (role, pole) in zip(roles, oriented) {
                assertDistance(try XCTUnwrap(guideEntity.curve.point(role)), pole, accuracy: 1e-8)
            }
            let center = try XCTUnwrap(solved.sketch.point(SketchRef(follower.id, .center)))
            assertDistance(center, oriented[1], accuracy: 1e-8)
            let body = try XCTUnwrap(result.versions[output])
            assertXY(body.scene.properties.minimum, center.x - 2, center.y - 2, accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.volume, 24 * .pi, accuracy: 1e-6)
            return solved.sketch
        }
        _ = try verify(history.current, firstY: 18, secondY: 12)
        section.entities[0].curve = .spline(start: .zero, control1: Point2(10, 24), control2: Point2(20, 17), end: Point2(30, 0))
        try await edit(history, editing: profile.id, checkDownstream: true) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: section)) }
        _ = try verify(history.current, firstY: 24, secondY: 17)
        history.undo()
        _ = try verify(history.current, firstY: 18, secondY: 12)
        history.redo()
        let reopened = try await roundTrip(history, named: "Linked Spline.maccad")
        var solved = try verify(reopened, firstY: 24, secondY: 17)
        let handle = SketchRef(guide, .control1), position = try XCTUnwrap(solved.point(handle))
        let drag = SketchSolver.Drag(handle, to: position + Point2(0, 1))
        let locked = try SketchSolver().solve(solved, drag: drag)
        XCTAssertFalse(locked.status.accepted)
        XCTAssertEqual(locked.sketch, solved)
        SketchProjection.makeIndependent(guide, in: &solved)
        XCTAssertEqual(solved.constraints, [coincidence, radius])
        XCTAssertEqual(solved.point(handle), position)
        let unlinked = try SketchSolver().solve(solved, drag: drag)
        XCTAssertTrue(unlinked.status.accepted)
        let dragged = try XCTUnwrap(unlinked.sketch.point(handle))
        let newCenter = try XCTUnwrap(unlinked.sketch.point(SketchRef(follower.id, .center)))
        assertDistance(dragged, drag.position, accuracy: 1e-8)
        assertDistance(dragged, newCenter, accuracy: 1e-8)
    }

    func testProjectedSplineRejectsTheMultiSpanRimWithoutHidingTheCubicRim() async throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/trimmed-spline-profile.brep")
        let solid = try await geometry.decodeBRep(Data(contentsOf: fixture), requiringSingleSolid: true)
        let mesh = try await geometry.mesh(for: solid)
        let rims = mesh.edges.filter { edge in
            edge.points.count > 5 && mesh.edgePoints[edge.points].allSatisfy { abs(mesh.worldPoint($0).z) < 1e-7 }
        }
        XCTAssertEqual(rims.count, 2)
        let cubic = try XCTUnwrap(rims.first(where: \.isSpline))
        XCTAssertTrue(cubic.isProjectable)
        let multiSpan = try XCTUnwrap(rims.first { !$0.isSpline })
        XCTAssertFalse(multiSpan.isProjectable)
        try await expectGeometryFailure("A B-spline crossing an interior knot should stay unavailable for a single-cubic projection.") {
            _ = try await geometry.projectionGeometry(ofEdge: "", on: solid, meshOrdinal: multiSpan.key)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .unsupportedTopology)
            XCTAssertEqual(failure.fields, [.edges])
        }
    }

    @MainActor private func projectedMidpointCircle(from body: EvaluatedBody, edge: String, offset: Double) async throws
        -> (feature: Feature, guide: CADID, circle: CADID, fixConstraints: Set<CADID>) {
        let endpoints = try await geometry.lineEndpoints(ofEdge: edge, on: body.scene.solid)
        let frame = SketchFrame(.xy)
        let curve = try SketchProjection.curve(start: endpoints.start, end: endpoints.end,
                                               in: frame.placed(atSketchOffset: offset), coordinateSpace: .datum)
        let start = try XCTUnwrap(curve.point(.start)), end = try XCTUnwrap(curve.point(.end)), guide = CADID()
        var draft = SketchDraft()
        try SketchProjection.add(curve, id: guide, to: &draft)
        let circle = SketchEntity(.circle(center: (start + end) / 2, radius: 2))
        draft.entities.append(circle)
        draft.constraints.append(SketchConstraint(.midpoint, [SketchRef(circle.id, .center), SketchRef(guide, .entity)]))
        draft.constraints.append(SketchConstraint(.radius, [SketchRef(circle.id, .entity)], .scalar(2)))
        let feature = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: offset)),
                              inputs: [.datum(.xy), .projectedEdge(body.version, edge, guide)])
        let fixes = Set(SketchProjection.fixedConstraints(for: guide, in: draft))
        XCTAssertEqual(fixes.count, 2)
        return (feature, guide, circle.id, fixes)
    }

}
