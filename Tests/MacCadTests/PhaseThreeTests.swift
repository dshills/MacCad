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
    func testNavigatorFilterMatchesNamesAndStatesAcrossWords() {
        XCTAssertTrue(NavigatorFilter("  ").matches("Any feature"))
        XCTAssertFalse(NavigatorFilter("  ").isActive)
        XCTAssertTrue(NavigatorFilter("FInish blocked").matches("Corner Finish", "Fillet", "Blocked"))
        XCTAssertFalse(NavigatorFilter("finish valid").matches("Corner Finish", "Fillet", "Blocked"))
        XCTAssertTrue(NavigatorFilter("plate 02 hidden").matches("Plate-r06-c02", "Hidden"))
        XCTAssertFalse(NavigatorFilter("plate 02 hidden").matches("Plate-r06-c02", "Visible"))
        XCTAssertTrue(NavigatorFilter("alesage").matches("Alésage"))
    }

    @MainActor
    func testFeatureReferencesFollowExactProducersAndKeepDanglingInputsVisible() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let stockLayout = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(30, 20)))),
                                  inputs: [.datum(.xy)], name: "Layout")
        try await append(stockLayout, to: history)
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stockLayout.id)], name: "Form")
        try await append(extrusion, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let pocketLayout = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(5, 5), Point2(12, 12)))),
                                   inputs: [.datum(.xy)], name: "Layout")
        try await append(pocketLayout, to: history)
        let cut = Feature(.extrude(.init(distance: 5, mode: .cut)),
                          inputs: [.profile(pocketLayout.id), .target(original.version)], name: "Form")
        try await append(cut, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        let move = Feature(.transform(.init(translation: SIMD3(1, 0, 0))), inputs: [.target(result.version)])
        try await append(move, to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let revision = document.part.package.manifest.revision

        let references = FeatureReferences(cut, in: document.part)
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
        XCTAssertEqual(profileReferences.dependents.map(\.id), [cut.id])
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.revision, revision)

        document.deleteSelected()
        for _ in 0..<200 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        let review = try XCTUnwrap(document.confirmation, document.error ?? "")
        XCTAssertEqual(review.downstreamProblems.map(\.id), [cut.id, move.id])
        document.keepChange()
        let broken = FeatureReferences(cut, in: document.part)
        XCTAssertTrue(broken.inputs[0].missingProducer)
        XCTAssertNil(broken.inputs[0].producer)
        XCTAssertEqual(broken.inputs[1].producer?.id, extrusion.id)
        XCTAssertEqual(broken.dependents.first?.feature.state?.title, "Blocked")

        document.undo()
        let restored = FeatureReferences(cut, in: document.part)
        XCTAssertEqual(restored.inputs[0].producer?.id, pocketLayout.id)
        XCTAssertEqual(restored.dependents.first?.feature.state, .valid)
        XCTAssertEqual(document.part.active[original.id]?.featureId, move.id)
    }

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
    func testDifferentExtrusionContoursReuseOneSketchThroughNamedEditsAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockOutline = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(-5, -5), Point2(45, 30)))),
                                   inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stockOutline.id)])
        for feature in [stockOutline, stock] { try await append(feature, to: history) }
        let originalStock = try XCTUnwrap(history.current.bodies.first)

        var draft = SketchDraft()
        let outline = try draft.rectangle(Point2(4, 4), Point2(24, 24), dimensioned: true)
        let bore = try draft.positionedCircle(center: Point2(14, 14), radius: 3)
        let cutter = try draft.positionedCircle(center: Point2(35, 14), radius: 2)
        draft.entities.append(SketchEntity(.line(Point2(0, 28), Point2(40, 28))))
        let boreDimension = try XCTUnwrap(draft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(bore, .entity)] })
        let formula = try ParameterFormula("bore_radius", unit: .mm)
        let layout = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)],
                             expressions: [.init(field: .sketchDimension(.scalar(boreDimension.id)), formula: formula)])
        let plate = Feature(.extrude(.init(distance: 5, startOffset: 12, profileCurveIDs: outline + [bore])),
                            inputs: [.profile(layout.id)])
        let cut = Feature(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll, profileCurveIDs: [cutter])),
                          inputs: [.profile(layout.id), .target(originalStock.version)])
        func radius(_ value: String) throws -> DocumentParameter {
            .init(name: "bore_radius", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }

        var package = history.current.package
        package.manifest.setParameters(try [radius("3 mm")])
        package.manifest.features += [layout, plate, cut]
        let setup = try await history.prepare(package, editing: cut.id)
        XCTAssertEqual(setup.result.states[plate.id], .valid)
        try history.commit(setup)
        let originalPlate = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == plate.id })
        let cutStock = BodyVersion(originalStock.id, cut.id)
        let cutResult = try XCTUnwrap(history.current.versions[cutStock])
        let stockVolume = 14_000 - 32 * Double.pi
        let plateVolume = (400 - 9 * Double.pi) * 5
        XCTAssertEqual(cutResult.scene.properties.volume, stockVolume, accuracy: 1e-7)
        XCTAssertEqual(originalPlate.scene.properties.volume, plateVolume, accuracy: 1e-7)

        let cap = try await planarFace(on: originalPlate, normal: SIMD3(0, 0, 1), offset: 17, with: service)
        let capFrame = try await service.frame(of: cap, on: originalPlate.scene.solid)
        let attachment = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(Point2(5, 5), Point2(6, 6)))),
                                 inputs: [.face(originalPlate.version, cap)])
        try await append(attachment, to: history)

        var revised = history.current.package
        revised.manifest.setParameters(try [radius("4 mm")])
        let update = try await history.prepare(revised, editing: layout.id)
        XCTAssertTrue(update.downstreamProblems.isEmpty, update.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(update)
        let revisedPlateVolume = (400 - 16 * Double.pi) * 5
        let active = [originalPlate.id: originalPlate.version, originalStock.id: cutStock]
        func check(_ part: PartEvaluation, expectedPlate: Double) async throws {
            XCTAssertEqual(part.active, active)
            XCTAssertEqual(part.states[attachment.id], .valid)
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

        let file = try folder().appendingPathComponent("Shared Profile.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await check(reopened, expectedPlate: revisedPlateVolume)
        for (feature, expected) in [(plate, Set(outline + [bore])), (cut, Set([cutter]))] {
            let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == feature.id })
            guard case .extrude(let parameters) = restored.parameters else { return XCTFail("Expected an extrusion.") }
            XCTAssertEqual(restored.inputs.first, .profile(layout.id))
            XCTAssertEqual(Set(try XCTUnwrap(parameters.profileCurveIDs)), expected)
        }
    }

    @MainActor
    func testExtrusionContourPickerRepairsADeletedNestedBoundary() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        let outline = try draft.rectangle(Point2(2, 2), Point2(22, 18))
        let bore = try draft.positionedCircle(center: Point2(12, 10), radius: 2)
        let spare = try draft.positionedCircle(center: Point2(32, 10), radius: 3)
        let open = SketchEntity(.line(Point2(2, 26), Point2(30, 26)))
        draft.entities.append(open)
        let layout = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        try await append(layout, to: history)
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectFeature(layout.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "6 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])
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
        await waitForWorker(document)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.scene.properties.volume, (320 - 4 * .pi) * 6, accuracy: 1e-7)
        document.applyPreview()
        let extrusion = try XCTUnwrap(document.selectedRecord)
        let original = try XCTUnwrap(document.part.bodies.first)
        let cap = try await planarFace(on: original, normal: SIMD3(0, 0, 1), offset: 6, with: service)

        history.open(try await history.prepareOpen(document.part.package))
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
        document.selectFeature(extrusion.id)
        document.editSelected()
        XCTAssertTrue(document.hasUnavailableProfileContours)
        document.clearProfileContours()
        let replacement = try XCTUnwrap(document.profileContourOptions.first { Set($0.entities) == Set(outline) })
        document.toggleProfileContour(replacement.id)
        XCTAssertFalse(document.hasUnavailableProfileContours)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let repaired = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(repaired.version, original.version)
        XCTAssertEqual(repaired.scene.properties.volume, 1_920, accuracy: 1e-7)
        let recoveredCap = try await service.plane(ofFace: cap, on: repaired.scene.solid)
        XCTAssertEqual(recoveredCap.origin.z, 6, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.part.states[extrusion.id]?.title, "Blocked")
        document.redo()
        XCTAssertEqual(document.part.states[extrusion.id], .valid)
    }

    @MainActor
    func testRectangularJoinPatternKeepsARepeatedBossAndItsHoleEditable() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockOutline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(60, 40)))),
                                   inputs: [.datum(.xy)])
        let base = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stockOutline.id)])
        try await append(stockOutline, to: history)
        try await append(base, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        var profile = SketchDraft()
        try profile.positionedCircle(center: Point2(12, 9), radius: 3)
        let boss = Feature(.sketch(.init(frame: frame, draft: profile)), inputs: [.datum(.xy)], name: "Boss Profile")
        try await append(boss, to: history)
        func columnPitch(_ text: String) throws -> DocumentParameter {
            .init(name: "boss_pitch", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }

        var setup = history.current.package
        setup.manifest.setParameters(try [columnPitch("15 mm")])
        let directory = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(setup).value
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
        XCTAssertEqual(layout.pattern, .rectangular(try RectangularCutPattern(columns: 3, rows: 2,
                                                                              columnSpacing: 15, rowSpacing: 12)))
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        let addition = 324 * Double.pi
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(preview.scene.properties.volume, 19_200 + addition, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), addition, accuracy: 1e-7)
        XCTAssertNil(document.previewRemovedVolume)

        document.changeCommand { $0.columnSpacing = "100" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        XCTAssertNil(document.previewAddedVolume)
        document.changeCommand { $0.columnSpacing = "boss_pitch" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let joined = try XCTUnwrap(document.selectedRecord)
        let version = BodyVersion(stock.id, joined.id)
        document.editSelected()
        XCTAssertEqual(document.command?.mode, .join)
        XCTAssertEqual(document.command?.columnSpacing, "boss_pitch")
        document.cancelEditing()

        history.open(try await history.prepareOpen(document.part.package))
        let joinedBody = try XCTUnwrap(history.current.versions[version])
        let mesh = joinedBody.scene.mesh
        let center = SIMD3<Double>(27, 21, 14)
        var cap: String?
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let (_, centroid) = try await service.measure(joinedBody.scene.solid, key: key, kind: .area)
            if simd_distance(center, centroid) < 1e-7 {
                cap = key
                break
            }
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
        XCTAssertEqual(simd_distance(resolvedHole.origin, shiftedCenter), 0, accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.versions[drilledVersion]?.scene.properties.volume, original.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[drilledVersion]?.scene.properties.volume, updated.scene.properties.volume)

        let file = directory.appendingPathComponent("Drilled Boss Array.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active[stock.id], drilledVersion)
        XCTAssertEqual(reopened.states[hole.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, hole.inputs)
        let restored = try XCTUnwrap(reopened.holeLayoutFrames[hole.id])
        XCTAssertEqual(simd_distance(restored.origin, shiftedCenter), 0, accuracy: 1e-7)
    }

    @MainActor
    func testExtrusionStartOffsetMovesSymmetricStockCapsAndShellTogether() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let profile = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(40, 30)))),
                              inputs: [.datum(.xy)])
        func elevation(_ text: String) throws -> DocumentParameter {
            .init(name: "elevation", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters(try [elevation("5 mm")])
        setup.manifest.features = [profile]
        try history.commit(try await history.prepare(setup, editing: profile.id))
        let directory = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        XCTAssertTrue(document.viewportExtrusionStartGuide.isEmpty)
        document.setUsesStartOffset(true)
        document.changeCommand {
            $0.startOffset = "elevation"
            $0.direction = .symmetric
            $0.amount = "12"
        }
        XCTAssertEqual(document.viewportExtrusionStartGuide.count, 4)
        XCTAssertTrue(document.viewportExtrusionStartGuide.allSatisfy { $0.frame.origin.z == 5 })
        document.setUsesStartOffset(false)
        XCTAssertTrue(document.viewportExtrusionStartGuide.isEmpty)
        document.setUsesStartOffset(true)
        XCTAssertEqual(document.command?.startOffset, "elevation")
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let solid = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(solid.scene.properties.minimum.z, -1, accuracy: 1e-7)
        XCTAssertEqual(solid.scene.properties.maximum.z, 11, accuracy: 1e-7)
        document.changeCommand { $0.startOffset = "100001" }
        await waitForWorker(document)
        XCTAssertEqual(document.inputIssue?.fields, [.startOffset])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === solid.scene.solid)
        document.changeCommand { $0.startOffset = "elevation" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let extrusion = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(extrusion.expressions, [.init(field: .startOffset, formula: try ParameterFormula("elevation", unit: .mm))])
        document.editSelected()
        XCTAssertEqual(document.command?.usesStartOffset, true)
        XCTAssertEqual(document.command?.startOffset, "elevation")
        document.cancelEditing()

        history.open(try await history.prepareOpen(document.part.package))
        let stock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id })
        let cap = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let capFrame = try await service.frame(of: cap, on: stock.scene.solid)
        let attached = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(stock.version, cap)])
        let shell = try Feature(.shell(.init(thickness: 2)), inputs: [.target(stock.version), .face(stock.version, cap)])
        try await append(attached, to: history)
        try await append(shell, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(original.id, stock.id)
        XCTAssertEqual(original.scene.properties.volume, 5_040, accuracy: 1e-6)
        let floor = try await planarFace(on: original, normal: SIMD3(0, 0, 1), offset: 1, with: service)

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

        let native = directory.appendingPathComponent("Raised Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(reopened.active[original.id], original.version)
        XCTAssertEqual(reopened.states[attached.id], .valid)
        let restored = try XCTUnwrap(reopened.versions[original.version])
        let restoredFloor = try await service.plane(ofFace: floor, on: restored.scene.solid)
        XCTAssertEqual(restoredFloor.origin.z, -11, accuracy: 1e-7)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == extrusion.id })
        XCTAssertEqual(saved.parameters, .extrude(.init(distance: 12, direction: .symmetric, startOffset: -7)))
        XCTAssertEqual(saved.expressions, extrusion.expressions)
    }

    @MainActor
    func testProjectFaceBoundaryMakesAnEditableLinkedPlateWithItsOpening() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var sourceDraft = SketchDraft()
        let sides = try sourceDraft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let circle = try sourceDraft.positionedCircle(center: Point2(30, 20), radius: 5)
        let sourceSketch = Feature(.sketch(.init(frame: frame, draft: sourceDraft)), inputs: [.datum(.xy)])
        let sourceSweep = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sourceSketch.id)])
        try await append(sourceSketch, to: history)
        try await append(sourceSweep, to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let cap = try await planarFace(on: source, normal: SIMD3(0, 0, 1), offset: 8, with: service)
        let side = try await planarFace(on: source, normal: SIMD3(0, -1, 0), with: service)

        let directory = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        document.showSketch(.init(name: "Matching Plate", frame: frame, support: .datum(.xy),
                                  planeOffset: .init(value: 12)))
        XCTAssertTrue(document.canProjectSketchFaceBoundary)
        document.beginSketchProjection(faceBoundary: true)
        XCTAssertEqual(document.sketchEdgeProjection?.construction, false)
        document.previewSketchProjection(.init(kind: .face, version: source.version, key: side),
                                         generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertTrue(document.error?.contains("parallel") == true)
        XCTAssertTrue(document.viewportSketchProjections.isEmpty)
        XCTAssertTrue(document.sketch?.draft.entities.isEmpty == true)
        XCTAssertTrue(document.sketch?.projectedEdges.isEmpty == true)

        let options = document.sketchProjectionFaceOptions(for: source.version)
        let pick = try XCTUnwrap(options.first { $0.key == cap })
        document.previewSketchProjection(pick, generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertEqual(document.viewportSketchProjections.count, 5, document.error ?? "")
        XCTAssertEqual(document.viewportSketchProjections.compactMap { $0.curve.radius }, [5])
        XCTAssertTrue(document.viewportSketchProjections.flatMap(\.extentPoints).allSatisfy { abs($0.z - 12) < 1e-8 })
        document.setSketchProjectionConstruction(true)
        document.applySketchProjection()
        let guides = try XCTUnwrap(document.sketch)
        XCTAssertEqual(guides.projectedEdges.count, 5)
        XCTAssertTrue(guides.draft.entities.allSatisfy(\.construction))
        XCTAssertEqual(guides.degreesOfFreedom, 0)
        document.undo()
        XCTAssertTrue(document.sketch?.draft.entities.isEmpty == true)
        XCTAssertTrue(document.sketch?.projectedEdges.isEmpty == true)
        document.redo()
        XCTAssertEqual(document.sketch?.projectedEdges, guides.projectedEdges)
        document.editSketch { draft in
            for index in draft.entities.indices { draft.entities[index].construction = false }
        }
        for _ in 0..<250 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(10)) }
        let plate = try XCTUnwrap(document.sketch)
        XCTAssertTrue(plate.draft.entities.allSatisfy { !$0.construction }, document.error ?? "")
        XCTAssertEqual(plate.projectedEdges, guides.projectedEdges)

        document.beginSketchProjection(faceBoundary: true)
        document.previewSketchProjection(pick, generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertTrue(document.error?.contains("already linked") == true)
        XCTAssertNil(document.sketchEdgeProjection?.solution)
        document.cancelSketchProjection()
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertNil(document.sketch, document.error ?? "")

        history.open(try await history.prepareOpen(document.part.package))
        let sweep = Feature(.extrude(.init(distance: 3)), inputs: [.profile(plate.id)])
        try await append(sweep, to: history)
        let result = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == sweep.id })
        XCTAssertEqual(result.scene.properties.volume, (2400 - 25 * .pi) * 3, accuracy: 1e-6)
        XCTAssertEqual(result.scene.properties.minimum.z, 12, accuracy: 1e-7)

        let width = try XCTUnwrap(sourceDraft.constraints.firstIndex {
            $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)]
        })
        let radius = try XCTUnwrap(sourceDraft.constraints.firstIndex {
            $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)]
        })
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

        let native = directory.appendingPathComponent("Linked Face Boundary.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(reopened.active[result.id], result.version)
        let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == plate.id })
        XCTAssertEqual(restored.projectedEdgeInputs, plate.projectedEdges)
        let restoredSketch = try XCTUnwrap(reopened.sketches[plate.id]?.solution.sketch)
        XCTAssertTrue(restoredSketch.entities.allSatisfy { !$0.construction })
        XCTAssertEqual(restoredSketch.entities.map(\.id), plate.draft.entities.map(\.id))
        let restoredBody = try XCTUnwrap(reopened.versions[result.version])
        XCTAssertEqual(restoredBody.scene.properties.volume, updated.scene.properties.volume, accuracy: 1e-6)
    }

    @MainActor
    func testThinWallExtrudeReplaysAnEditedArcPathAndNamedThickness() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let line = CADID()
        let arc = CADID()
        func path(_ length: Double) -> SketchDraft {
            SketchDraft(entities: [
                SketchEntity(.line(.zero, Point2(length, 0)), id: line),
                SketchEntity(.arc(center: Point2(length, 10), radius: 10, startAngle: 3 * .pi / 2, sweep: .pi / 2),
                             id: arc)
            ])
        }
        func wall(_ value: String) throws -> DocumentParameter {
            .init(name: "wall_thickness", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }
        let sketch = Feature(.sketch(.init(frame: frame, draft: path(20))), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 8, direction: .symmetric, thinWallThickness: 2)),
                                inputs: [.profile(sketch.id)],
                                expressions: [.init(field: .thinWallThickness,
                                                    formula: try ParameterFormula("wall_thickness", unit: .mm))])
        var setup = history.current.package
        setup.manifest.setParameters(try [wall("2 mm")])
        setup.manifest.features = [sketch, extrusion]
        try history.commit(try await history.prepare(setup, editing: extrusion.id))
        let original = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(original.scene.properties.volume, (20 + 5 * .pi) * 16, accuracy: 1e-7)
        XCTAssertEqual(original.scene.properties.minimum.z, -4, accuracy: 1e-7)
        let cap = try await planarFace(on: original, normal: SIMD3(0, 0, 1), offset: 4, with: geometry)
        let capFrame = try await geometry.frame(of: cap, on: original.scene.solid)
        let attachment = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                                 inputs: [.face(original.version, cap)])
        try await append(attachment, to: history)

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

        let native = try folder().appendingPathComponent("Curved Rib.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(reopened.active[original.id], original.version)
        XCTAssertEqual(reopened.states[attachment.id], .valid)
        let reopenedBody = try XCTUnwrap(reopened.versions[original.version])
        XCTAssertEqual(reopenedBody.scene.properties.volume, expectedVolume, accuracy: 1e-7)
        let reopenedCap = try await geometry.plane(ofFace: cap, on: reopenedBody.scene.solid)
        XCTAssertEqual(reopenedCap.origin.z, 4, accuracy: 1e-7)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == extrusion.id }?.expressions, extrusion.expressions)
    }

    func testThinWallDerivesMiteredAndCircularProfilesAndRejectsBranches() async throws {
        let lead = SketchEntity(.line(.zero, Point2(20, 0)))
        let end = SketchEntity(.line(Point2(20, 10), Point2(20, 0)))
        let branch = SketchEntity(.line(Point2(20, 0), Point2(32, 0)))
        let construction = SketchEntity(branch.curve, construction: true)
        let path = SketchDraft(entities: [lead, end, construction])
        let section = try path.thinWallProfile(thickness: 2)
        let wider = try path.thinWallProfile(thickness: 3)
        XCTAssertEqual(Set(section.entities.map(\.id)), Set(wider.entities.map(\.id)))
        let miter = try await geometry.extrude(section, frame: SketchFrame(.xy), distance: 7)
        XCTAssertEqual(miter.count, 1)
        let miterScene = try await geometry.scene(for: XCTUnwrap(miter.first).solid)
        XCTAssertEqual(miterScene.properties.volume, 420, accuracy: 1e-7)

        let circle = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 12))])
        let annulus = try circle.thinWallProfile(thickness: 2)
        XCTAssertEqual(annulus.entities.compactMap { $0.curve.radius }.sorted(), [11, 13])
        let ring = try await geometry.extrude(annulus, frame: SketchFrame(.xy), distance: 5)
        XCTAssertEqual(ring.count, 1)
        let ringScene = try await geometry.scene(for: XCTUnwrap(ring.first).solid)
        XCTAssertEqual(ringScene.properties.volume, 240 * .pi, accuracy: 1e-7)
        XCTAssertThrowsError(try circle.thinWallProfile(thickness: 24))
        XCTAssertThrowsError(try SketchDraft(entities: [lead, end, branch]).thinWallProfile(thickness: 2))
    }

    @MainActor
    func testThinWallThroughCutRepeatsWithTheExistingRectangularPattern() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let stockLayout = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(60, 40)))),
                                  inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stockLayout.id)])
        try await append(stockLayout, to: history)
        try await append(stock, to: history)
        let body = try XCTUnwrap(history.current.bodies.first)
        let centerline = SketchDraft(entities: [SketchEntity(.line(Point2(12, 10), Point2(42, 10)))])
        let path = Feature(.sketch(.init(frame: frame, draft: centerline, planeOffset: 8)), inputs: [.datum(.xy)])
        try await append(path, to: history)
        let grid = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 12)
        let cut = Feature(.extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .throughAll,
                                         pattern: .rectangular(grid), thinWallThickness: 3)),
                          inputs: [.profile(path.id), .target(body.version)])
        try await append(cut, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(result.id, body.id)
        XCTAssertEqual(result.version.featureId, cut.id)
        XCTAssertEqual(result.scene.properties.volume, 17_760, accuracy: 1e-7)
    }

    @MainActor
    func testBodyPatternKeepsSourceAndRestoresNamedCopyAfterCountChanges() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(4, 2)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 3)), inputs: [.profile(sketch.id)]), to: history)
        let seed = try XCTUnwrap(history.current.bodies.first)

        func definitions(rows: Int, spacing: Int) throws -> [DocumentParameter] {
            [
                .init(name: "row_count", kind: .number, formula: try ParameterFormula("\(rows)", unit: .mm)),
                .init(name: "row_pitch", kind: .length, formula: try ParameterFormula("\(spacing) mm", unit: .mm))
            ]
        }
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -15, rowSpacing: 11)
        let pattern = Feature(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid))), inputs: [.target(seed.version)],
                              expressions: [.init(field: .rows, formula: try ParameterFormula("row_count", unit: .mm)),
                                            .init(field: .rowSpacing, formula: try ParameterFormula("row_pitch", unit: .mm))])
        var setup = history.current.package
        setup.manifest.setParameters(try definitions(rows: 2, spacing: 11))
        setup.manifest.features.append(pattern)
        try history.commit(try await history.prepare(setup, editing: pattern.id))
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        XCTAssertEqual(copies.map { $0.scene.properties.minimum }, [SIMD3(-15, 0, 0), SIMD3(0, 11, 0), SIMD3(-15, 11, 0)])
        let namedCopy = try XCTUnwrap(copies.last)
        let preservedCopy = try XCTUnwrap(copies.first)

        let seedMove = Feature(.transform(.init(translation: SIMD3(0, 0, 2))), inputs: [.target(seed.version)])
        try await append(seedMove, to: history)
        XCTAssertEqual(history.current.bodies(before: seedMove.id).first?.version, seed.version)
        XCTAssertEqual(history.current.active[seed.id]?.featureId, seedMove.id)
        XCTAssertTrue(history.current.versions[preservedCopy.version]?.scene.solid === preservedCopy.scene.solid)

        let copyMove = Feature(.transform(.init(translation: SIMD3(0, 0, 6))), inputs: [.target(namedCopy.version)])
        try await append(copyMove, to: history)
        var smaller = history.current.package
        let nameIndex = try XCTUnwrap(smaller.manifest.bodies.firstIndex { $0.id == namedCopy.id })
        let reserved = BodyRecord(id: namedCopy.id, name: "Rear fixture", visible: false)
        smaller.manifest.bodies[nameIndex] = reserved
        smaller.manifest.setParameters(try definitions(rows: 1, spacing: 17))
        let reduced = try await history.prepare(smaller)
        XCTAssertEqual(reduced.downstreamProblems.map(\.id), [copyMove.id])
        XCTAssertEqual(Set(reduced.result.active.keys), [seed.id, preservedCopy.id])
        XCTAssertTrue(reduced.result.package.manifest.bodies.contains(reserved))
        try history.commit(reduced)

        var larger = history.current.package
        larger.manifest.setParameters(try definitions(rows: 2, spacing: 17))
        let expanded = try await history.prepare(larger)
        XCTAssertEqual(expanded.result.states[copyMove.id], .valid)
        XCTAssertEqual(expanded.result.active[namedCopy.id]?.featureId, copyMove.id)
        XCTAssertEqual(expanded.result.versions[namedCopy.version]?.scene.properties.minimum, SIMD3(-15, 17, 0))
        XCTAssertTrue(expanded.result.package.manifest.bodies.contains(reserved))
        XCTAssertFalse(expanded.result.visibleBodies.contains { $0.id == namedCopy.id })
    }

    @MainActor
    func testCircularBodyPatternsUseSignedDatumAxesAndKeepImportedColorAfterReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let box = try await service.box(width: 4, depth: 2, height: 3)
        let color = [0.2, 0.4, 0.8, 1.0]
        let source = ImportedPart(bodyId: CADID(), partKey: "Carton", payload: CADID(), rgba: color)
        let payload = try await service.encodeBRep(box)
        let sourceKey = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Carton.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, sourceKey)])
        var setup = history.current.package
        setup.manifest.features.append(imported)
        setup.manifest.bodies.append(BodyRecord(id: source.bodyId, name: "Carton"))
        setup.manifest.payloads.append(PayloadRecord(path: source.payloadPath, bytes: payload))
        setup.geometry[source.payloadPath] = payload
        try history.commit(try await history.prepare(setup, editing: imported.id))
        let seed = BodyVersion(source.bodyId, imported.id)

        let center = Point2(10, 4)
        let positive = try CircularCutPattern(count: 3, center: center, sweep: .pi)
        let negative = try CircularCutPattern(count: 3, center: center, sweep: -.pi)
        let xy = Feature(.bodyPattern(try .init(plane: .xy, pattern: .circular(positive))), inputs: [.target(seed)])
        let xz = Feature(.bodyPattern(try .init(plane: .xz, pattern: .circular(negative))), inputs: [.target(seed)])
        try await append(xy, to: history)
        try await append(xz, to: history)

        let url = try folder().appendingPathComponent("Circular Body Patterns.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let replay = try await history.prepareOpen(NativePackage.open(url))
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

    @MainActor
    func testFaceBodyPatternsFollowAnObliqueSupportThroughEditReopenAndSuppression() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let color = [0.15, 0.5, 0.7, 1.0]
        let source = ImportedPart(bodyId: CADID(), partKey: "Clamp", payload: CADID(), rgba: color)
        let box = try await service.box(width: 4, depth: 3, height: 5)
        let sourceOrigin = SIMD3<Double>(11, -9, 1)
        let movedBox = try await service.transform(box, by: .init(translation: sourceOrigin))
        let bytes = try await service.encodeBRep(movedBox)
        let importedKey = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Clamp.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, importedKey)])
        let seed = BodyVersion(source.bodyId, imported.id)
        var setup = history.current.package
        setup.manifest.features.append(imported)
        setup.manifest.bodies.append(BodyRecord(id: source.bodyId, name: "Clamp"))
        setup.manifest.payloads.append(PayloadRecord(path: source.payloadPath, bytes: bytes))
        setup.geometry[source.payloadPath] = bytes
        try history.commit(try await history.prepare(setup, editing: imported.id))

        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(8, 6)))),
                              inputs: [.datum(.xy)])
        let flange = Feature(.extrude(.init(distance: 2)), inputs: [.profile(drawing.id)])
        for feature in [drawing, flange] { try await append(feature, to: history) }
        let unposed = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == flange.id })
        let initialPose = RigidTransform(rotation: SIMD3(.pi / 6, -.pi / 8, 0), translation: SIMD3(42, 17, 13))
        let movedPose = RigidTransform(rotation: SIMD3(-2 * .pi / 3, .pi / 7, 0), translation: SIMD3(49, 15, 11))
        let move = Feature(.transform(initialPose), inputs: [.target(unposed.version)])
        try await append(move, to: history)
        let support = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == move.id })

        // Apply the fixture's chosen X rotation, then Y, independently of the geometry service.
        func rotatedSupportPoint(_ p: SIMD3<Double>, pose: RigidTransform) -> SIMD3<Double> {
            let sx = sin(pose.rotation.x), cx = cos(pose.rotation.x)
            let sy = sin(pose.rotation.y), cy = cos(pose.rotation.y)
            let y = cx * p.y - sx * p.z, z = sx * p.y + cx * p.z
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
        let faceKey = try await planarFace(on: support, normal: initial.normal, with: service)
        let frame = try await service.patternFaceFrame(of: faceKey, on: support.scene.solid)
        XCTAssertEqual(simd_distance(frame.origin, initial.origin), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(frame.xDirection, initial.xDirection), 0, accuracy: 1e-8)
        let inputs: [FeatureInput] = [.target(seed), .face(support.version, faceKey)]

        let center = Point2(6, -4)
        let fan = try CircularCutPattern(count: 4, center: center, sweep: -3 * .pi / 2)
        let circle = Feature(.bodyPattern(try .init(faceFrame: frame, pattern: .circular(fan))), inputs: inputs)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -13, rowSpacing: 7)
        let expression = FeatureExpression(field: .rowSpacing, formula: try ParameterFormula("face_pitch", unit: .mm))
        let rectangular = Feature(.bodyPattern(try .init(faceFrame: frame, pattern: .rectangular(grid))),
                                  inputs: inputs, expressions: [expression])
        func pitch(_ value: Int) throws -> [DocumentParameter] {
            [.init(name: "face_pitch", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))]
        }
        var operations = history.current.package
        operations.manifest.setParameters(try pitch(7))
        operations.manifest.features += [circle, rectangular]
        try history.commit(try await history.prepare(operations, editing: rectangular.id))
        let circularCopies = history.current.bodies.filter { $0.version.featureId == circle.id }.map(\.version)
        let rectangularCopies = history.current.bodies.filter { $0.version.featureId == rectangular.id }.map(\.version)
        XCTAssertEqual(circularCopies.count, 3)
        XCTAssertEqual(rectangularCopies.count, 3)
        let named = BodyRecord(id: try XCTUnwrap(circularCopies.last).bodyId, name: "End clamp", visible: false)

        let sourceCorners = [0.0, 4].flatMap { x in
            [0.0, 3].flatMap { y in [0.0, 5].map { z in sourceOrigin + SIMD3(x, y, z) } }
        }
        func checkBody(_ result: PartEvaluation, _ version: BodyVersion, corners: [SIMD3<Double>]) throws {
            XCTAssertEqual(result.active[version.bodyId], version)
            let body = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(body.rgba, color)
            XCTAssertEqual(body.scene.properties.volume, 60, accuracy: 1e-7)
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
                XCTAssertEqual(simd_distance(axes.origin, expected.origin), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(axes.xDirection, expected.xDirection), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(axes.yDirection, expected.yDirection), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(axes.normal, expected.normal), 0, accuracy: 1e-8)
                XCTAssertEqual(result.package.manifest.features.first { $0.id == id }?.inputs, inputs)
            }
            let pivot = expected.world(center)
            let axis = expected.normal
            for (position, version) in circularCopies.enumerated() {
                let angle = -Double(position + 1) * .pi / 2
                // Rodrigues' rotation formula around the actual face normal through the local center.
                let corners = sourceCorners.map { point in
                    let delta = point - pivot
                    let parallel = simd_dot(axis, delta) * axis
                    return pivot + parallel + cos(angle) * (delta - parallel) + sin(angle) * simd_cross(axis, delta)
                }
                try checkBody(result, version, corners: corners)
            }
            let columnStep = -13 * expected.xDirection
            let rowStep = row * expected.yDirection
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

        let native = try folder().appendingPathComponent("Pattern on Flange.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try check(reopened, expected: moved, row: 9)
        XCTAssertTrue(reopened.package.manifest.bodies.contains(named))
        let patterned = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == rectangular.id })
        XCTAssertEqual(patterned.expressions, [expression])
        guard case .bodyPattern(let saved) = patterned.parameters else { return XCTFail("Expected a face-based pattern.") }
        XCTAssertNil(saved.plane)
        XCTAssertNotNil(saved.faceFrame)

        var suppressed = history.current.package
        suppressed.manifest.features[moveIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: move.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [circle.id, rectangular.id])
        for id in [circle.id, rectangular.id] {
            XCTAssertEqual(blocked.result.states[id]?.title, "Blocked")
            XCTAssertEqual(blocked.result.blockedInput(for: id)?.fields, [.support])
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

    func testClearanceDistinguishesGapContactAndInterferenceWithoutChangingOperands() async throws {
        let service = geometry
        let stock = try await service.box(width: 4, depth: 2, height: 3)
        let first = try await service.transform(stock, by: .init(translation: SIMD3(99_900, -200, 10)))
        let separated = try await service.transform(stock, by: .init(translation: SIMD3(99_907, -200, 10)))
        let touching = try await service.transform(stock, by: .init(translation: SIMD3(99_904, -200, 10)))
        let overlapping = try await service.transform(stock, by: .init(translation: SIMD3(99_903, -200, 10)))
        let originalFirst = try await service.encodeBRep(first)
        let originalSecond = try await service.encodeBRep(overlapping)

        let gap = try await service.clearance(between: first, and: separated)
        XCTAssertEqual(gap.distance, 3, accuracy: 1e-9)
        XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(gap.firstPoint.x, 99_904, accuracy: 1e-9)
        XCTAssertEqual(gap.secondPoint.x, 99_907, accuracy: 1e-9)
        XCTAssertEqual(simd_length(gap.secondPoint - gap.firstPoint), gap.distance, accuracy: 1e-9)
        XCTAssertNil(gap.overlapMesh)

        let contact = try await service.clearance(between: first, and: touching)
        XCTAssertEqual(contact.distance, 0)
        XCTAssertEqual(contact.overlapVolume, 0)
        XCTAssertEqual(contact.firstPoint.x, 99_904, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(simd_length(contact.secondPoint - contact.firstPoint), 1e-7)
        XCTAssertNil(contact.overlapMesh)

        let interference = try await service.clearance(between: first, and: overlapping)
        XCTAssertEqual(interference.distance, 0)
        XCTAssertEqual(interference.overlapVolume, 6, accuracy: 1e-8)
        let mesh = try XCTUnwrap(interference.overlapMesh)
        XCTAssertFalse(mesh.indices.isEmpty)
        let x = mesh.corners.map { mesh.worldPoint($0).x }
        XCTAssertEqual(try XCTUnwrap(x.min()), 99_903, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(x.max()), 99_904, accuracy: 1e-8)
        let checkedFirst = try await service.encodeBRep(first)
        let checkedSecond = try await service.encodeBRep(overlapping)
        XCTAssertEqual(checkedFirst, originalFirst)
        XCTAssertEqual(checkedSecond, originalSecond)
    }

    func testClearanceIncludesEveryDisconnectedInterferenceRegion() async throws {
        let service = geometry
        let outline = [Point2(0, 0), Point2(8, 0), Point2(8, 6), Point2(6, 6),
                       Point2(6, 2), Point2(2, 2), Point2(2, 6), Point2(0, 6)]
        var draft = SketchDraft()
        for index in outline.indices {
            draft.entities.append(SketchEntity(.line(outline[index], outline[(index + 1) % outline.count])))
        }
        let bodies = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 3)
        XCTAssertEqual(bodies.count, 1)
        let bracket = try XCTUnwrap(bodies.first)
        let crossbar = try await service.box(width: 10, depth: 2, height: 3)
        let bar = try await service.transform(crossbar, by: .init(translation: SIMD3(-1, 3, 0)))
        let clearance = try await service.clearance(between: bracket.solid, and: bar)

        XCTAssertEqual(clearance.distance, 0)
        XCTAssertEqual(clearance.overlapVolume, 24, accuracy: 1e-8)
        let mesh = try XCTUnwrap(clearance.overlapMesh)
        let positions = mesh.corners.map { mesh.worldPoint($0).x }
        XCTAssertTrue(positions.contains { abs($0) < 1e-8 })
        XCTAssertTrue(positions.contains { abs($0 - 8) < 1e-8 })
        XCTAssertFalse(positions.contains { $0 > 2 + 1e-8 && $0 < 6 - 1e-8 })
    }

    @MainActor
    func testInterferenceSelectionRefreshesWithoutPublishingARevision() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        for x in [0.0, 8, 24] {
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                               draft: try rectangle(Point2(x, 0), Point2(x + 10, 10)))),
                                  inputs: [.datum(.xy)])
            try await append(profile, to: history)
            try await append(Feature(.extrude(.init(distance: 5)), inputs: [.profile(profile.id)]), to: history)
        }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let original = document.part.package.manifest
        let bodies = document.part.bodies
        func reading() async throws -> BodyClearance {
            for _ in 0..<200 {
                if case .clearance(let result) = document.measurement { return result }
                if case .failed(let message) = document.measurement { throw SketchError.invalid(message) }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw SketchError.invalid("Expected an interference reading.")
        }
        document.measure()
        document.setMeasurementMode(.clearance)
        document.select(.init(kind: .body, version: bodies[0].version, key: ""), additive: false,
                        generation: document.viewportGeneration)
        document.select(.init(kind: .body, version: bodies[1].version, key: ""), additive: true,
                        generation: document.viewportGeneration)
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
        XCTAssertEqual(gap.distance, 14, accuracy: 1e-8)
        XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(document.part.package.manifest, original)

        document.toggleBodyVisibility(bodies[2].id)
        await waitForWorker(document)
        XCTAssertNil(document.viewportClearance)
        guard case .clearance(let hiddenResult) = document.measurement else {
            return XCTFail("Expected the exact reading to remain available for a hidden named body.")
        }
        XCTAssertEqual(hiddenResult, gap)
        document.finishMeasurement()
        XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.clearanceBodies, ClearanceBodyPair())
    }

    @MainActor
    func testMirrorDatumOffsetKeepsTheOriginalAndNamedCopyThroughReopenAndSTL() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let source = ImportedPart(bodyId: CADID(), partKey: "Fixture", payload: CADID(), rgba: [0.2, 0.4, 0.8, 1])
        let box = try await service.box(width: 4, depth: 2, height: 3)
        let payload = try await service.encodeBRep(box)
        let sourceKey = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Fixture.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, sourceKey)])
        let seed = BodyVersion(source.bodyId, imported.id)
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("mirror_offset", unit: .mm))
        let mirror = Feature(.bodyMirror(try .init(offset: -7)), inputs: [.target(seed), .datum(.yz)],
                             expressions: [expression])
        func offset(_ value: Int) throws -> DocumentParameter {
            .init(name: "mirror_offset", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.features += [imported, mirror]
        setup.manifest.bodies.append(BodyRecord(id: source.bodyId, name: "Original fixture"))
        setup.manifest.payloads.append(PayloadRecord(path: source.payloadPath, bytes: payload))
        setup.manifest.setParameters(try [offset(-7)])
        setup.geometry[source.payloadPath] = payload
        try history.commit(try await history.prepare(setup, editing: mirror.id))

        let copy = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == mirror.id })
        XCTAssertEqual(copy.scene.properties.minimum, SIMD3(-18, 0, 0))
        XCTAssertEqual(copy.scene.properties.maximum, SIMD3(-14, 2, 3))
        XCTAssertEqual(history.current.active[seed.bodyId], seed)
        var outsideFace: String?
        for key in copy.scene.mesh.faceReferences.values {
            let face = try await service.plane(ofFace: key, on: copy.scene.solid)
            if face.normal.x < -0.99 { outsideFace = key; break }
        }
        let faceKey = try XCTUnwrap(outsideFace)

        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.bodies.firstIndex { $0.id == copy.id })
        let namedCopy = BodyRecord(id: copy.id, name: "Mirrored fixture", visible: false)
        edit.manifest.bodies[index] = namedCopy
        edit.manifest.setParameters(try [offset(-12)])
        try history.commit(try await history.prepare(edit))
        let directory = try folder()
        let native = directory.appendingPathComponent("Mirror.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let replay = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(replay.active, [seed.bodyId: seed, copy.id: copy.version])
        XCTAssertEqual(replay.visibleBodies.map(\.version), [seed])
        XCTAssertTrue(replay.package.manifest.bodies.contains(namedCopy))
        let savedFeature = try XCTUnwrap(replay.package.manifest.features.first { $0.id == mirror.id })
        XCTAssertEqual(savedFeature.outputs.map(\.provenanceKey), ["mirror/\(seed.bodyId)"])
        XCTAssertEqual(savedFeature.expressions, [expression])
        let reopenedCopy = try XCTUnwrap(replay.versions[copy.version])
        XCTAssertEqual(reopenedCopy.rgba, source.rgba)
        XCTAssertEqual(reopenedCopy.scene.properties.minimum, SIMD3(-28, 0, 0))
        XCTAssertEqual(reopenedCopy.scene.properties.maximum, SIMD3(-24, 2, 3))
        XCTAssertEqual(reopenedCopy.scene.properties.volume, 24, accuracy: 1e-9)
        let outside = try await service.plane(ofFace: faceKey, on: reopenedCopy.scene.solid)
        XCTAssertEqual(outside.origin.x, -28, accuracy: 1e-9)
        XCTAssertEqual(outside.normal.x, -1, accuracy: 1e-9)

        let stl = directory.appendingPathComponent("Mirrored fixture.stl")
        try await service.writeSTL([.init(solid: reopenedCopy.scene.solid, name: namedCopy.name)], to: stl)
        let bytes = try Data(contentsOf: stl)
        guard bytes.count == 84 + 12 * 50 else { return XCTFail("Expected twelve complete facets for the mirrored box.") }
        let center = SIMD3<Double>(-26, 1, 1.5)
        var volume = 0.0
        for facet in stride(from: 84, to: bytes.count, by: 50) {
            func vector(_ index: Int) -> SIMD3<Double> {
                let start = facet + 12 * index
                let values = (0..<3).map { axis in
                    bytes.withUnsafeBytes { Double(Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                        fromByteOffset: start + 4 * axis, as: UInt32.self)))) }
                }
                return SIMD3(values)
            }
            let normal = vector(0), a = vector(1), b = vector(2), c = vector(3)
            let cross = simd_cross(b - a, c - a)
            XCTAssertGreaterThan(simd_dot(normal, cross), 0)
            XCTAssertGreaterThan(simd_dot(a - center, cross), 0)
            volume += simd_dot(a - center, cross) / 6
        }
        XCTAssertEqual(volume, 24, accuracy: 1e-9)
    }

    @MainActor
    func testMirrorFaceFollowsItsUpstreamRotationWithoutChangingTheCopyID() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let sourceSketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(4, 2)))),
                                   inputs: [.datum(.xy)])
        let planeSketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(2, 2)))),
                                  inputs: [.datum(.xy)])
        let source = Feature(.extrude(.init(distance: 3)), inputs: [.profile(sourceSketch.id)])
        let support = Feature(.extrude(.init(distance: 3)), inputs: [.profile(planeSketch.id)])
        for feature in [sourceSketch, source, planeSketch, support] { try await append(feature, to: history) }
        let seed = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == source.id })
        let supportBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == support.id })
        let move = Feature(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(supportBody.version)])
        try await append(move, to: history)
        let planeBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == move.id })
        var planeKey: String?
        for key in planeBody.scene.mesh.faceReferences.values {
            let face = try await service.plane(ofFace: key, on: planeBody.scene.solid)
            if face.normal.x > 0.99 { planeKey = key; break }
        }
        let key = try XCTUnwrap(planeKey)
        let mirror = Feature(.bodyMirror(try .init(offset: 3)), inputs: [.target(seed.version), .face(planeBody.version, key)])
        try await append(mirror, to: history)
        let copy = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == mirror.id })
        XCTAssertEqual(copy.scene.properties.minimum, SIMD3(46, 0, 0))
        XCTAssertEqual(copy.scene.properties.maximum, SIMD3(50, 2, 3))

        var edit = history.current.package
        let moveIndex = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == move.id })
        edit.manifest.features[moveIndex].parameters = .transform(.init(rotation: SIMD3(0, 0, .pi / 2),
                                                                       translation: SIMD3(20, 0, 0)))
        let prepared = try await history.prepare(edit, editing: move.id)
        XCTAssertTrue(prepared.downstreamProblems.isEmpty)
        try history.commit(prepared)
        let result = history.current
        XCTAssertEqual(result.states[mirror.id], .valid)
        XCTAssertEqual(result.active[seed.id], seed.version)
        XCTAssertEqual(result.active[planeBody.id], planeBody.version)
        XCTAssertEqual(result.active[copy.id], copy.version)
        let rotatedCopy = try XCTUnwrap(result.versions[copy.version])
        XCTAssertEqual(rotatedCopy.scene.properties.minimum, SIMD3(0, 8, 0))
        XCTAssertEqual(rotatedCopy.scene.properties.maximum, SIMD3(4, 10, 3))
        XCTAssertEqual(rotatedCopy.scene.properties.volume, 24, accuracy: 1e-9)
    }

    @MainActor
    func testJoinedMirrorKeepsSourceReferencesAndAnIndependentSupportThroughNamedEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        let sides = try draft.rectangle(.zero, Point2(36, 26), dimensioned: true)
        try draft.positionedCircle(center: Point2(13, 8), radius: 3)
        let widthDimension = try XCTUnwrap(draft.constraints.first {
            $0.kind == .length && $0.refs == [SketchRef(sides[0], .entity)]
        })
        let width = FeatureExpression(field: .sketchDimension(.scalar(widthDimension.id)),
                                      formula: try .init("half_width", unit: .mm))
        let outline = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], expressions: [width])
        let stock = Feature(.extrude(.init(distance: 12)), inputs: [.profile(outline.id)])
        let supportOutline = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(-2, 38), Point2(0, 44)))),
                                     inputs: [.datum(.xy)])
        let support = Feature(.extrude(.init(distance: 3)), inputs: [.profile(supportOutline.id)])
        func parameters(width: Int, offset: Int) throws -> [DocumentParameter] {
            try [("half_width", width), ("mirror_offset", offset)].map { name, value in
                .init(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }
        var setup = history.current.package
        setup.manifest.features = [outline, stock, supportOutline, support]
        setup.manifest.setParameters(try parameters(width: 36, offset: 0))
        try history.commit(try await history.prepare(setup))
        let half = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let guide = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == support.id })
        let plane = try await planarFace(on: guide, normal: SIMD3(1, 0, 0), offset: 0, with: service)
        let outside = try await planarFace(on: half, normal: SIMD3(1, 0, 0), offset: 36, with: service)
        let top = try await planarFace(on: half, normal: SIMD3(0, 0, 1), offset: 12, with: service)
        let offset = FeatureExpression(field: .amount, formula: try .init("mirror_offset", unit: .mm))
        let mirror = Feature(.bodyMirror(try .init(offset: 0, result: .joinSource)),
                             inputs: [.target(half.version), .face(guide.version, plane)], expressions: [offset])
        try await append(mirror, to: history)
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
            let solid = body.scene.solid
            let span = 2 * (width - offset)
            let capArea = span * 26 - 18 * .pi
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, capArea * 12, accuracy: 1e-5)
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
        let sourceRim = try rim(on: half, x: 13)
        let joinedSourceRim = try rim(on: flush, x: 13)
        let reflectedRim = try rim(on: flush, x: -13)
        let originalCenter = try await service.circularEdgeCenter(flush.scene.solid, key: sourceRim)
        XCTAssertEqual(simd_distance(originalCenter, SIMD3(13, 8, 12)), 0, accuracy: 1e-8)
        XCTAssertNotEqual(reflectedRim, joinedSourceRim)
        let capFrame = try await service.frame(of: top, on: flush.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 2)))),
                              inputs: [.face(joinedVersion, top)], name: "Joined cap reference")
        try await append(witness, to: history)

        var edited = history.current.package
        edited.manifest.setParameters(try parameters(width: 40, offset: 3))
        let candidate = try await history.prepare(edited)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        let overlap = try await check(history.current, width: 40, offset: 3)
        XCTAssertEqual(history.current.states[witness.id], .valid)
        XCTAssertEqual(try rim(on: overlap, x: 13), joinedSourceRim)
        XCTAssertEqual(try rim(on: overlap, x: -7), reflectedRim)
        history.undo()
        let undone = try await check(history.current, width: 36, offset: 0)
        XCTAssertEqual(try rim(on: undone, x: -13), reflectedRim)
        history.redo()
        _ = try await check(history.current, width: 40, offset: 3)

        let directory = try folder()
        let file = directory.appendingPathComponent("Joined Mirror.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        let replay = try await check(reopened, width: 40, offset: 3)
        XCTAssertEqual(reopened.states[witness.id], .valid)
        XCTAssertEqual(try rim(on: replay, x: -7), reflectedRim)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == mirror.id })
        XCTAssertEqual(saved.parameters, .bodyMirror(try .init(offset: 3, result: .joinSource)))
        XCTAssertEqual(saved.outputs, [FeatureOutput(half.id, .update, "target/\(half.id)")])
        XCTAssertEqual(saved.expressions, [offset])

        let step = directory.appendingPathComponent("Joined Mirror.step")
        try await service.writeSTEP([.init(solid: replay.scene.solid, name: "Joined Mirror")], to: step)
        let imported = try await service.readSTEP(step)
        let exchanged = try await service.scene(for: imported)
        XCTAssertEqual(exchanged.properties.volume, replay.scene.properties.volume, accuracy: 1e-5)
        XCTAssertEqual(exchanged.mesh.planarFaceKeys.count, 6)
    }

    @MainActor
    func testMirrorResultModeRestoresCopyAndKeepsPreviousPreviewForInvalidJoin() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(36, 26)))), inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 12)), inputs: [.profile(outline.id)])
        for feature in [outline, stock] { try await append(feature, to: history) }
        let half = try XCTUnwrap(history.current.bodies.first)
        let mirror = Feature(.bodyMirror(try .init(offset: 0)), inputs: [.target(half.version), .datum(.yz)])
        try await append(mirror, to: history)
        let copy = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == mirror.id })
        var named = history.current.package
        let copyIndex = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == copy.id })
        let namedCopy = BodyRecord(id: copy.id, name: "Spare reflected half", visible: false)
        named.manifest.bodies[copyIndex] = namedCopy
        var sourceRecord = try XCTUnwrap(named.manifest.bodies.first { $0.id == half.id })
        sourceRecord.name = "Original stock"
        let sourceIndex = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == half.id })
        named.manifest.bodies[sourceIndex] = sourceRecord

        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(named).value
        document.selectFeature(mirror.id)
        document.editSelected()
        XCTAssertEqual(document.command?.mirrorResult, .newBody)
        document.changeCommand { $0.mirrorResult = .joinSource }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let version = BodyVersion(half.id, mirror.id)
        let valid = try XCTUnwrap(document.previewBodies.first { $0.version == version })
        let fullVolume = 2 * 36.0 * 26.0 * 12.0
        XCTAssertEqual(valid.scene.properties.volume, fullVolume, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), fullVolume / 2, accuracy: 1e-7)

        for bad in ["-2 mm", "18 mm"] {
            document.changeCommand { $0.amount = bad }
            await waitForWorker(document)
            XCTAssertFalse(document.canApplyPreview)
            XCTAssertNotNil(document.error)
            XCTAssertTrue(document.previewBodies.first { $0.version == version }?.scene.solid === valid.scene.solid)
        }
        document.changeCommand { $0.amount = "0 mm" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        await waitForWorker(document)
        XCTAssertEqual(document.part.active, [half.id: version])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(sourceRecord))
        XCTAssertTrue(document.part.package.manifest.bodies.contains(namedCopy))
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == mirror.id }?.outputs, [
            FeatureOutput(copy.id, .create, "mirror/\(half.id)"),
            FeatureOutput(half.id, .update, "target/\(half.id)")
        ])
        document.undo()
        XCTAssertEqual(document.part.active, [half.id: half.version, copy.id: copy.version])
        document.redo()
        XCTAssertEqual(document.part.active, [half.id: version])

        document.selectFeature(mirror.id)
        document.editSelected()
        XCTAssertEqual(document.command?.mirrorResult, .joinSource)
        document.changeCommand { $0.mirrorResult = .newBody }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        await waitForWorker(document)
        XCTAssertEqual(document.part.active, [half.id: half.version, copy.id: copy.version])
        XCTAssertEqual(document.part.visibleBodies.map(\.id), [half.id])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(namedCopy))
    }

    @MainActor
    func testJoinedTilePatternPreservesCapAndBoresThroughPitchEditsAndExchange() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(20, 16), dimensioned: true)
        try draft.positionedCircle(center: Point2(10, 8), radius: 3)
        let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)])
        func pitchParameter(_ pitch: Int) throws -> DocumentParameter {
            .init(name: "tile_pitch", kind: .length, formula: try .init("\(pitch) mm", unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.features = [profile, stock]
        setup.manifest.setParameters(try [pitchParameter(20)])
        try history.commit(try await history.prepare(setup))
        let tile = try XCTUnwrap(history.current.bodies.first)
        let top = try await planarFace(on: tile, normal: SIMD3(0, 0, 1), offset: 8, with: service)
        let layout = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pitch = FeatureExpression(field: .columnSpacing, formula: try .init("tile_pitch", unit: .mm))
        let feature = Feature(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(layout), result: .joinSource)),
                              inputs: [.target(tile.version)], expressions: [pitch])
        try await append(feature, to: history)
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
            let length = 20 + 3 * pitch
            let area = 16 * length - 36 * .pi
            XCTAssertEqual(joined.scene.properties.solidCount, 1)
            XCTAssertEqual(joined.scene.properties.volume, area * 8, accuracy: 1e-6)
            XCTAssertEqual(joined.scene.properties.maximum.x, length, accuracy: 1e-8)
            XCTAssertEqual(joined.scene.mesh.planarFaceKeys.count, 6)
            XCTAssertEqual(joined.scene.mesh.circularEdges.count, 8)
            let (capArea, _) = try await service.measure(joined.scene.solid, key: top, kind: .area)
            XCTAssertEqual(capArea, area, accuracy: 1e-6)
            return joined
        }

        let flush = try await check(history.current, pitch: 20)
        let originalRim = try XCTUnwrap(tile.scene.mesh.circularEdges.first {
            abs(tile.scene.mesh.worldPoint($0.center).z - 8) < 1e-8
        })
        let originalRimKey = try XCTUnwrap(tile.scene.mesh.edgeReferences[originalRim.key])
        let retainedCenter = try await service.circularEdgeCenter(flush.scene.solid, key: originalRimKey)
        XCTAssertEqual(simd_distance(retainedCenter, SIMD3(10, 8, 8)), 0, accuracy: 1e-8)
        let rims = try rimKeys(on: flush, pitch: 20)
        XCTAssertEqual(Set(rims).count, 4)
        let capFrame = try await service.frame(of: top, on: flush.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 2)))),
                              inputs: [.face(joinedVersion, top)], name: "Joined cap reference")
        try await append(witness, to: history)

        var edited = history.current.package
        edited.manifest.setParameters(try [pitchParameter(18)])
        let candidate = try await history.prepare(edited)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        let overlap = try await check(history.current, pitch: 18)
        XCTAssertEqual(history.current.states[witness.id], .valid)
        XCTAssertEqual(try rimKeys(on: overlap, pitch: 18), rims)
        history.undo()
        let undone = try await check(history.current, pitch: 20)
        XCTAssertEqual(try rimKeys(on: undone, pitch: 20), rims)
        history.redo()
        _ = try await check(history.current, pitch: 18)

        let directory = try folder()
        let file = directory.appendingPathComponent("Joined Tile Pattern.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        let replay = try await check(reopened, pitch: 18)
        XCTAssertEqual(reopened.states[witness.id], .valid)
        XCTAssertEqual(try rimKeys(on: replay, pitch: 18), rims)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == feature.id })
        let editedLayout = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 18, rowSpacing: 0)
        XCTAssertEqual(saved.parameters, .bodyPattern(try .init(plane: .xy, pattern: .rectangular(editedLayout), result: .joinSource)))
        XCTAssertEqual(saved.outputs, [FeatureOutput(tile.id, .update, "target/\(tile.id)")])
        XCTAssertEqual(saved.expressions, [pitch])
        let step = directory.appendingPathComponent("Joined Tile Pattern.step")
        try await service.writeSTEP([.init(solid: replay.scene.solid, name: "Perforated strip")], to: step)
        let imported = try await service.readSTEP(step)
        let exchanged = try await service.scene(for: imported)
        XCTAssertEqual(exchanged.properties.volume, replay.scene.properties.volume, accuracy: 1e-6)
        XCTAssertEqual(exchanged.mesh.planarFaceKeys.count, 6)
        XCTAssertEqual(exchanged.mesh.circularEdges.count, 8)
    }

    @MainActor
    func testJoinedCircularBodyPatternConnectsQuadrantsAndRetainsItsFaceSupport() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var quarter = try rectangle(.zero, Point2(8, 8))
        try quarter.positionedCircle(center: Point2(4, 4), radius: 1)
        let profile = Feature(.sketch(.init(frame: frame, draft: quarter)), inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 4)), inputs: [.profile(profile.id)])
        let guideProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(-1, -1), Point2(1, 1)))),
                                   inputs: [.datum(.xy)])
        let guide = Feature(.extrude(.init(distance: 2, direction: .reverse)), inputs: [.profile(guideProfile.id)])
        for feature in [profile, stock, guideProfile, guide] { try await append(feature, to: history) }
        let seed = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let guideBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == guide.id })
        let guideTop = try await planarFace(on: guideBody, normal: SIMD3(0, 0, 1), offset: 0, with: service)
        let supportFrame = try await service.patternFaceFrame(of: guideTop, on: guideBody.scene.solid)
        let ring = try CircularCutPattern(count: 4, center: .zero, sweep: -2 * .pi)
        let feature = Feature(.bodyPattern(try .init(faceFrame: supportFrame, pattern: .circular(ring), result: .joinSource)),
                              inputs: [.target(seed.version), .face(guideBody.version, guideTop)])
        try await append(feature, to: history)
        let version = BodyVersion(seed.id, feature.id)
        XCTAssertEqual(history.current.active, [seed.id: version, guideBody.id: guideBody.version])
        let joined = try XCTUnwrap(history.current.versions[version])
        XCTAssertEqual(joined.scene.properties.solidCount, 1)
        XCTAssertEqual(joined.scene.properties.volume, (16 * 16 - 4 * .pi) * 4, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(joined.scene.properties.minimum, SIMD3(-8, -8, 0)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(joined.scene.properties.maximum, SIMD3(8, 8, 4)), 0, accuracy: 1e-8)
        XCTAssertEqual(joined.scene.mesh.planarFaceKeys.count, 6)
        let mesh = joined.scene.mesh
        let centers = mesh.circularEdges.map { mesh.worldPoint($0.center) }
        for expected in [SIMD3<Double>(4, 4, 4), SIMD3(4, -4, 4), SIMD3(-4, -4, 4), SIMD3(-4, 4, 4)] {
            XCTAssertTrue(centers.contains { simd_distance($0, expected) < 1e-8 })
        }
    }

    @MainActor
    func testBodyPatternResultModeRetainsPreviousPreviewAndRestoresNamedCopy() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 16)))),
                              inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)])
        for feature in [profile, stock] { try await append(feature, to: history) }
        let tile = try XCTUnwrap(history.current.bodies.first)
        let layout = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pattern = Feature(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(layout))), inputs: [.target(tile.version)])
        try await append(pattern, to: history)
        let copies = history.current.bodies.filter { $0.version.featureId == pattern.id }
        let copy = try XCTUnwrap(copies.last)
        var named = history.current.package
        let index = try XCTUnwrap(named.manifest.bodies.firstIndex { $0.id == copy.id })
        let record = BodyRecord(id: copy.id, name: "Spare tile", visible: false)
        named.manifest.bodies[index] = record
        let independent = history.current.active

        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(named).value
        document.selectFeature(pattern.id)
        document.editSelected()
        XCTAssertEqual(document.command?.patternResult, .newBody)
        document.changeCommand { $0.patternResult = .joinSource }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let version = BodyVersion(tile.id, pattern.id)
        let valid = try XCTUnwrap(document.previewBodies.first { $0.version == version })
        XCTAssertEqual(valid.scene.properties.volume, 7680, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), 5120, accuracy: 1e-7)

        document.changeCommand { $0.columnSpacing = "22 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.error)
        XCTAssertTrue(document.previewBodies.first { $0.version == version }?.scene.solid === valid.scene.solid)
        document.changeCommand { $0.columnSpacing = "20 mm" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        await waitForWorker(document)
        XCTAssertEqual(document.part.active, [tile.id: version])
        XCTAssertTrue(document.part.package.manifest.bodies.contains(record))
        document.undo()
        XCTAssertEqual(document.part.active, independent)
        document.redo()
        XCTAssertEqual(document.part.active, [tile.id: version])

        document.selectFeature(pattern.id)
        document.editSelected()
        XCTAssertEqual(document.command?.patternResult, .joinSource)
        document.changeCommand { $0.patternResult = .newBody }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        await waitForWorker(document)
        XCTAssertEqual(document.part.active, independent)
        XCTAssertTrue(document.part.package.manifest.bodies.contains(record))
        XCTAssertFalse(document.part.visibleBodies.contains { $0.id == copy.id })
    }

    @MainActor
    func testCutToFacePatternFollowsTheIndependentSupport() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(30, 20)))),
                                   inputs: [.datum(.xy)])
        let stopProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(50, 0), Point2(54, 4)))),
                                  inputs: [.datum(.xy)])
        let pocketProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(5, 5), Point2(8, 8)))),
                                    inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(stockProfile.id)])
        let stop = Feature(.extrude(.init(distance: 4)), inputs: [.profile(stopProfile.id)])
        for feature in [stockProfile, stock, stopProfile, stop, pocketProfile] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let support = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stop.id })
        let end = try await planarFace(on: support, normal: SIMD3(0, 0, 1), with: service)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 10, rowSpacing: 0))
        let pocket = Feature(.extrude(.init(distance: 8, mode: .cut, extent: .toFace, pattern: pattern)),
                             inputs: [.profile(pocketProfile.id), .target(target.version), .face(support.version, end)])
        try await append(pocket, to: history)

        let pocketVersion = BodyVersion(target.id, pocket.id)
        XCTAssertEqual(history.current.active, [target.id: pocketVersion, support.id: support.version])
        XCTAssertEqual(history.current.patternCutDiagnostics[pocket.id]?.positionsWithoutMaterial, [])
        let initial = try XCTUnwrap(history.current.versions[pocketVersion])
        XCTAssertEqual(initial.scene.properties.volume, 6_000 - 2 * 9 * 4, accuracy: 1e-7)

        var raised = history.current.package
        let stopIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == stop.id })
        raised.manifest.features[stopIndex].parameters = .extrude(.init(distance: 6))
        let candidate = try await history.prepare(raised, editing: stop.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        let deeper = try XCTUnwrap(history.current.versions[pocketVersion])
        XCTAssertEqual(deeper.scene.properties.volume, 6_000 - 2 * 9 * 6, accuracy: 1e-7)
        XCTAssertEqual(history.current.active, [target.id: pocketVersion, support.id: support.version])

        history.undo()
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === initial.scene.solid)
        history.redo()
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === deeper.scene.solid)

        var suppressSupport = history.current.package
        suppressSupport.manifest.features[stopIndex].enabled = false
        let blocked = try await history.prepare(suppressSupport, deletingOrSuppressing: stop.id)
        XCTAssertEqual(blocked.result.active[target.id], target.version)
        XCTAssertEqual(blocked.result.geometryFailures[pocket.id]?.kind, .reference)
        XCTAssertEqual(blocked.result.blockedInput(for: pocket.id)?.fields, [.support])
        XCTAssertTrue(blocked.downstreamProblems.contains { $0.id == pocket.id })
        XCTAssertTrue(history.current.versions[pocketVersion]?.scene.solid === deeper.scene.solid)
    }

    @MainActor
    func testRectangularReverseJoinToAnObliqueFaceKeepsTheLastValidPreview() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(30, 20)))),
                                   inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 4, direction: .reverse)), inputs: [.profile(stockProfile.id)])
        for feature in [stockProfile, stock] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first)
        let stop = try await makeObliquePatternStop(intercept: -4, in: history, using: service)
        let rib = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(4, 4), Point2(6, 8)))),
                          inputs: [.datum(.xy)])
        try await append(rib, to: history)

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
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
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid two-rib preview.")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.id, target.id)
        XCTAssertEqual(preview.scene.properties.volume, 2_464, accuracy: 1e-7)
        XCTAssertEqual(preview.scene.properties.minimum.z, -10, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), 64, accuracy: 1e-7)

        // The seed still reaches the stop. The second rib starts on the far side of it.
        document.changeCommand { $0.columnSpacing = "-14 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        let issue = try XCTUnwrap(document.inputIssue?.message)
        XCTAssertTrue(issue.localizedCaseInsensitiveContains("column 2"), issue)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.changeCommand { $0.columnSpacing = "6 mm" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the repaired preview to apply.")
        document.applyPreview()
        let join = try XCTUnwrap(document.selectedRecord)
        let joinedVersion = BodyVersion(target.id, join.id)
        let joined = try XCTUnwrap(document.part.versions[joinedVersion])
        XCTAssertEqual(document.part.active, [target.id: joinedVersion, stop.body.id: stop.body.version])
        let outward = simd_normalize(SIMD3<Double>(-0.5, 0, -1))
        let caps = try await patternCaps(on: joined, normal: outward, using: service)
        XCTAssertEqual(caps.count, 2)
        for (cap, x) in zip(caps, [5.0, 11.0]) {
            XCTAssertEqual(cap.center.x, x, accuracy: 1e-8)
            XCTAssertEqual(cap.center.y, 6, accuracy: 1e-8)
            XCTAssertEqual(cap.center.z, -4 - x / 2, accuracy: 1e-8)
            XCTAssertEqual(cap.area, 8 * sqrt(1.25), accuracy: 1e-8)
        }
    }

    @MainActor
    func testCircularCutToAnObliqueFaceKeepsTheCopiedFloorThroughReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(30, 28)))),
                                   inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 16)), inputs: [.profile(stockProfile.id)])
        for feature in [stockProfile, stock] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first)
        let stop = try await makeObliquePatternStop(intercept: 12, in: history, using: service)

        var draft = SketchDraft()
        let radius = 1.5
        try draft.positionedCircle(center: Point2(14, 12), radius: radius)
        let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let pattern = CutPattern.circular(try .init(count: 3, center: Point2(10, 12), sweep: -.pi / 2))
        let cut = Feature(.extrude(.init(distance: 8, mode: .cut, extent: .toFace, pattern: pattern)),
                          inputs: [.profile(profile.id), .target(target.version), .face(stop.body.version, stop.key)])
        try await append(cut, to: history)
        let cutVersion = BodyVersion(target.id, cut.id)
        let active = [target.id: cutVersion, stop.body.id: stop.body.version]
        XCTAssertEqual(history.current.active, active)
        XCTAssertEqual(history.current.patternCutDiagnostics[cut.id]?.positionsWithoutMaterial, [])
        let initial = try XCTUnwrap(history.current.versions[cutVersion])
        let outward = simd_normalize(SIMD3<Double>(-0.5, 0, -1))
        let floors = try await patternCaps(on: initial, normal: outward, using: service)
        XCTAssertEqual(floors.count, 3)
        let arcOffset = 4 / sqrt(2.0)
        let centers = [Point2(10, 8), Point2(10 + arcOffset, 12 - arcOffset), Point2(14, 12)]
        let footprint = .pi * radius * radius
        let expectedDepths = centers.map { 12 - $0.x / 2 }
        let initialVolume = 13_440 - footprint * expectedDepths.reduce(0, +)
        XCTAssertEqual(initial.scene.properties.volume, initialVolume, accuracy: 1e-7)
        for ((floor, center), depth) in zip(zip(floors, centers), expectedDepths) {
            XCTAssertEqual(simd_distance(floor.center, SIMD3(center.x, center.y, depth)), 0, accuracy: 1e-8)
            XCTAssertEqual(floor.area, footprint * sqrt(1.25), accuracy: 1e-8)
        }

        let copiedFloor = try XCTUnwrap(floors.first)
        let attachmentFrame = try await service.frame(of: copiedFloor.key, on: initial.scene.solid)
        let attached = Feature(.sketch(.init(frame: attachmentFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(cutVersion, copiedFloor.key)])
        try await append(attached, to: history)
        var raised = history.current.package
        let moveIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == stop.move.id })
        guard case .transform(let tilt) = stop.move.parameters else { return XCTFail("Expected the rotated stop.") }
        raised.manifest.features[moveIndex].parameters = .transform(.init(rotation: tilt.rotation,
                                                                          translation: tilt.translation + SIMD3(0, 0, 2)))
        let edit = try await history.prepare(raised, editing: stop.move.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        XCTAssertEqual(history.current.active, active)
        let rebuilt = try XCTUnwrap(history.current.versions[cutVersion])
        let raisedVolume = initialVolume - 6 * footprint
        XCTAssertEqual(rebuilt.scene.properties.volume, raisedVolume, accuracy: 1e-7)
        let rebuiltFloor = try await service.plane(ofFace: copiedFloor.key, on: rebuilt.scene.solid)
        XCTAssertEqual(simd_distance(rebuiltFloor.normal, outward), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(rebuiltFloor.origin - SIMD3(10, 8, 9), outward), 0, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.versions[cutVersion]?.scene.properties.volume, initial.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[cutVersion]?.scene.properties.volume, rebuilt.scene.properties.volume)

        let file = try folder().appendingPathComponent("Angled Pocket Array.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active, active)
        XCTAssertEqual(reopened.states[attached.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, attached.inputs)
        let reopenedCut = try XCTUnwrap(reopened.versions[cutVersion])
        XCTAssertEqual(reopenedCut.scene.properties.volume, raisedVolume, accuracy: 1e-7)
        let replayedFrame = try XCTUnwrap(reopened.sketches[attached.id]?.frame)
        XCTAssertEqual(simd_dot(replayedFrame.origin - SIMD3(10, 8, 9), outward), 0, accuracy: 1e-8)
    }

    @MainActor
    private func makeObliquePatternStop(intercept: Double, in history: PartHistory, using service: GeometryService)
        async throws -> (move: Feature, body: EvaluatedBody, key: String) {
        let outline = try rectangle(Point2(60, 0), Point2(64, 4))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: outline)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 2)), inputs: [.profile(profile.id)])
        for feature in [profile, extrusion] { try await append(feature, to: history) }
        let stock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id })
        let angle = atan(0.5)
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, intercept - 2 / cos(angle)))
        let move = Feature(.transform(tilt), inputs: [.target(stock.version)])
        try await append(move, to: history)
        let stop = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        let face = try await planarFace(on: stop, normal: SIMD3(sin(angle), 0, cos(angle)), with: service)
        return (move, stop, face)
    }

    private func patternCaps(on body: EvaluatedBody, normal: SIMD3<Double>, using service: GeometryService)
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

    @MainActor
    func testReverseJoinAndSameTargetCutToFaceKeepTheTargetIdentity() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stockProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(20, 10)))),
                                   inputs: [.datum(.xy)])
        let stopProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(30, 0), Point2(34, 4)))),
                                  inputs: [.datum(.xy)])
        let ribProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(4, 4), Point2(6, 8)))),
                                 inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8, direction: .reverse)), inputs: [.profile(stockProfile.id)])
        let stop = Feature(.extrude(.init(distance: 12, direction: .reverse)), inputs: [.profile(stopProfile.id)])
        for feature in [stockProfile, stock, stopProfile, stop, ribProfile] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let support = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stop.id })
        let normal = SIMD3<Double>(0, 0, -1)
        let stopFace = try await planarFace(on: support, normal: normal, with: service)

        let join = Feature(.extrude(.init(distance: 8, direction: .reverse, mode: .join, extent: .toFace)),
                           inputs: [.profile(ribProfile.id), .target(target.version), .face(support.version, stopFace)])
        try await append(join, to: history)
        let joinedVersion = BodyVersion(target.id, join.id)
        let joined = try XCTUnwrap(history.current.versions[joinedVersion])
        XCTAssertEqual(joined.scene.properties.volume, 1_600 + 8 * 4, accuracy: 1e-7)
        XCTAssertEqual(joined.scene.properties.minimum.z, -12, accuracy: 1e-8)
        let ownFace = try await planarFace(on: joined, normal: normal, offset: 12, with: service)

        let cut = Feature(.extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .toFace)),
                          inputs: [.profile(ribProfile.id), .target(joinedVersion), .face(joinedVersion, ownFace)])
        try await append(cut, to: history)
        let cutVersion = BodyVersion(target.id, cut.id)
        XCTAssertEqual(history.current.active, [target.id: cutVersion, support.id: support.version])
        let result = try XCTUnwrap(history.current.versions[cutVersion])
        XCTAssertEqual(result.scene.properties.volume, 1_600 - 8 * 8, accuracy: 1e-7)
        XCTAssertEqual(result.scene.properties.minimum.z, -8, accuracy: 1e-8)
    }

    @MainActor
    func testObliqueExtrudeToFaceKeepsExactCapReferencesThroughEditAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stopProfile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(30, 0), Point2(34, 4)))),
                                  inputs: [.datum(.xy)])
        let stop = Feature(.extrude(.init(distance: 2)), inputs: [.profile(stopProfile.id)])
        try await append(stopProfile, to: history)
        try await append(stop, to: history)
        let supportStock = try XCTUnwrap(history.current.bodies.first)
        let tilt = RigidTransform(rotation: SIMD3(0, -.pi / 4, 0), translation: SIMD3(0, 0, 4 - 2 * sqrt(2)))
        let move = Feature(.transform(tilt), inputs: [.target(supportStock.version)])
        try await append(move, to: history)
        let support = try XCTUnwrap(history.current.bodies.first)
        let normal = simd_normalize(SIMD3<Double>(-1, 0, 1))
        let stopFace = try await planarFace(on: support, normal: normal, with: service)
        let tangent = try await planarFace(on: support, normal: SIMD3(0, 1, 0), with: service)

        var draft = try rectangle(.zero, Point2(8, 6))
        draft.entities.append(SketchEntity(.circle(center: Point2(2, 3), radius: 1)))
        try draft.rectangle(Point2(12, 0), Point2(14, 3))
        let profile = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)

        let end = FeatureInput.face(support.version, stopFace)
        let rejected = [
            Feature(.extrude(.init(distance: 8, direction: .reverse, extent: .toFace)), inputs: [.profile(profile.id), end]),
            Feature(.extrude(.init(distance: 8, extent: .toFace)),
                    inputs: [.profile(profile.id), .face(support.version, tangent)])
        ]
        let baseline = history.current.package.manifest
        for feature in rejected {
            do {
                try await append(feature, to: history)
                XCTFail("The invalid termination should fail.")
            } catch let error as GeometryFailure {
                XCTAssertTrue(error.fields.contains(.support), error.message)
            }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertTrue(history.current.bodies.first?.scene.solid === support.scene.solid)
        }

        let sweep = Feature(.extrude(.init(distance: 8, extent: .toFace)), inputs: [.profile(profile.id), end])
        try await append(sweep, to: history)
        let outputs = history.current.bodies.filter { $0.version.featureId == sweep.id }
        XCTAssertEqual(outputs.count, 2)
        let web = try XCTUnwrap(outputs.first { $0.scene.properties.minimum.x < 1 })
        let tab = try XCTUnwrap(outputs.first { $0.id != web.id })
        XCTAssertEqual(web.scene.properties.volume, 384 - 6 * .pi, accuracy: 1e-7)
        XCTAssertEqual(tab.scene.properties.volume, 102, accuracy: 1e-7)
        XCTAssertEqual(history.current.active[support.id], support.version)

        let cap = try await planarFace(on: web, normal: normal, offset: 4 / sqrt(2), with: service)
        let capFrame = try await service.frame(of: cap, on: web.scene.solid)
        let attached = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                               inputs: [.face(web.version, cap)])
        try await append(attached, to: history)

        var crossing = history.current.package
        let moveIndex = try XCTUnwrap(crossing.manifest.features.firstIndex { $0.id == move.id })
        crossing.manifest.features[moveIndex].parameters = .transform(.init(rotation: tilt.rotation,
                                                                            translation: tilt.translation - SIMD3(0, 0, 5)))
        let rejectedCrossing = try await history.prepare(crossing, editing: move.id)
        XCTAssertEqual(rejectedCrossing.result.geometryFailures[sweep.id]?.fields, [.support])
        XCTAssertNil(rejectedCrossing.result.active[web.id])
        XCTAssertNil(rejectedCrossing.result.active[tab.id])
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
        XCTAssertEqual(simd_dot(try XCTUnwrap(history.current.sketches[attached.id]).frame.origin, normal),
                       6 / sqrt(2), accuracy: 1e-8)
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
        var oblique = history.current.package
        oblique.manifest.features[sweepIndex].parameters = sweep.parameters
        oblique.manifest.features[sweepIndex].inputs = sweep.inputs
        try history.commit(try await history.prepare(oblique, editing: sweep.id))

        let native = try folder().appendingPathComponent("Oblique Termination.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(reopened.active, active)
        XCTAssertEqual(reopened.states[attached.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == sweep.id }?.inputs, sweep.inputs)
        let reopenedWeb = try XCTUnwrap(reopened.versions[web.version])
        let reopenedCap = try await service.plane(ofFace: cap, on: reopenedWeb.scene.solid)
        XCTAssertEqual(simd_dot(reopenedCap.origin, normal), 6 / sqrt(2), accuracy: 1e-8)
        XCTAssertEqual(simd_distance(reopenedCap.normal, normal), 0, accuracy: 1e-8)
    }

    private func planarFace(on body: EvaluatedBody, normal: SIMD3<Double>, offset: Double? = nil,
                            with service: GeometryService) async throws -> String {
        let mesh = body.scene.mesh
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: body.scene.solid)
            guard simd_distance(plane.normal, normal) < 1e-8 else { continue }
            if let offset, abs(simd_dot(plane.origin, normal) - offset) >= 1e-8 { continue }
            return key
        }
        return try XCTUnwrap(nil, "No face matches the expected plane.")
    }

    @MainActor
    func testExtrudeToFaceCommandRepairsAnUnavailableEndFace() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        func profile(from start: Point2, to end: Point2) throws -> Feature {
            try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: rectangle(start, end))), inputs: [.datum(.xy)])
        }
        let firstOutline = try profile(from: Point2(30, 0), to: Point2(40, 10))
        let secondOutline = try profile(from: Point2(50, 0), to: Point2(60, 10))
        let firstStop = Feature(.extrude(.init(distance: 10)), inputs: [.profile(firstOutline.id)])
        let secondStop = Feature(.extrude(.init(distance: 15)), inputs: [.profile(secondOutline.id)])
        let rib = try profile(from: .zero, to: Point2(10, 5))
        for feature in [firstOutline, firstStop, secondOutline, secondStop, rib] {
            try await append(feature, to: history)
        }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        let authoredStop = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == firstStop.id })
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
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(draft.endFace, .face(first.version, firstCap))
        let firstResult = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(firstResult.scene.properties.volume, 500, accuracy: 1e-6)
        document.applyPreview()
        let produced = try XCTUnwrap(document.selectedFeature)
        let id = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == produced }).id

        document.selectFeature(firstStop.id)
        document.toggleSuppressed()
        await waitForWorker(document)
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [produced])
        document.keepChange()
        document.selectFeature(produced)
        XCTAssertEqual(document.sweepEndFaceLabel(document.selectedRecord?.inputs.last, before: produced), "Unavailable end face")
        document.editSelected()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.canPreviewCommand)
        document.select(.init(kind: .face, version: second.version, key: secondCap), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingModelPlaneFace)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let repaired = try XCTUnwrap(document.part.bodies.first { $0.id == id })
        XCTAssertEqual(repaired.scene.properties.volume, 750, accuracy: 1e-6)
        XCTAssertEqual(document.selectedRecord?.inputs.last, .face(second.version, secondCap))
    }

    @MainActor
    func testShellDiscoversOpeningsAndHollowsARotatedImportedPrism() async throws {
        let service = geometry
        let directory = try folder()
        let step = directory.appendingPathComponent("Rotated Enclosure Blank.step")
        let blank = try await service.box(width: 50, depth: 30, height: 10)
        let turn = simd_quatd(angle: 0.31, axis: SIMD3(0, 0, 1)) * simd_quatd(angle: 0.36, axis: SIMD3(0, 1, 0))
        let translation = SIMD3<Double>(80, -40, 12)
        let moved = try await service.transform(blank, by: .init(rotation: SIMD3(0, 0.36, 0.31), translation: translation))
        try await service.writeSTEP(moved, to: step)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let stock = try XCTUnwrap(document.part.bodies.first, document.error ?? "")
        let normal = turn.act(SIMD3(0, 0, 1))
        XCTAssertNil(document.part.shellOpenings(for: stock.version).end)
        let cap = try await planarFace(on: stock, normal: normal, with: service)
        let authored = document.part.package.manifest
        document.select(.init(kind: .face, version: stock.version, key: cap), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertTrue(document.canBegin(.shell))
        document.beginCommand(.shell)
        for _ in 0..<250 where document.isCheckingShellOpenings { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(document.isCheckingShellOpenings)
        XCTAssertNil(document.shellOpeningIssue)
        let choices = document.shellOpeningChoices(for: stock.version)
        XCTAssertEqual(choices.count, 6)
        XCTAssertTrue(choices.allSatisfy { $0.label.hasPrefix("Face ") && $0.area != nil })
        XCTAssertEqual(document.command?.shellOpening, cap)
        XCTAssertTrue(document.canLookAtShellOpening)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(simd_distance(SIMD3<Double>(document.camera.eyeDirection), normal), 0, accuracy: 1e-6)

        document.changeCommand {
            $0.amount = "2"
            $0.setIndependentShellFloor(true, unit: .mm)
            $0.shellFloorThickness = "3"
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let result = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(result.scene.properties.volume, 6_628, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(result.scene.properties.minimum, stock.scene.properties.minimum), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(result.scene.properties.maximum, stock.scene.properties.maximum), 0, accuracy: 1e-8)
        let floorHeight = simd_dot(translation + normal * 3, normal)
        let floor = try await planarFace(on: result, normal: normal, offset: floorHeight, with: service)
        let (floorArea, _) = try await service.measure(result.scene.solid, key: floor, kind: .area)
        XCTAssertEqual(floorArea, 46 * 26, accuracy: 1e-7)
        document.changeCommand { $0.shellFloorThickness = "11" }
        await waitForWorker(document)
        XCTAssertEqual(document.inputIssue?.fields, [.floorThickness])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === result.scene.solid)
        XCTAssertTrue(document.canLookAtShellOpening)
        XCTAssertEqual(document.part.package.manifest, authored)
        document.changeCommand { $0.shellFloorThickness = "3" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let shell = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(shell.inputs, [.target(stock.version), .face(stock.version, cap)])
        let resultVersion = BodyVersion(stock.id, shell.id)
        XCTAssertEqual(document.part.active[stock.id], resultVersion)
        document.undo()
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], resultVersion)

        let native = directory.appendingPathComponent("Imported Enclosure.maccad")
        try await NativePackage.save(document.part.package, to: native)
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let replayed = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(replayed.active[stock.id], resultVersion)
        let rebuilt = try XCTUnwrap(replayed.versions[resultVersion])
        XCTAssertEqual(rebuilt.scene.properties.volume, 6_628, accuracy: 1e-6)
        let reopenedFloor = try await service.plane(ofFace: floor, on: rebuilt.scene.solid)
        XCTAssertEqual(simd_dot(reopenedFloor.origin, normal), floorHeight, accuracy: 1e-7)
        let rejected = try await service.shellFaceOpenings(of: rebuilt.scene.solid)
        XCTAssertTrue(rejected.isEmpty, "An already open enclosure is not prism stock.")
    }

    @MainActor
    func testShellOfAMovedCylinderKeepsItsFloorReferenceThroughReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(7, 3), radius: 18)
        let sketch = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 12)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let move = Feature(.transform(.init(translation: SIMD3(10, 15, 5))), inputs: [.target(stock.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        XCTAssertNil(history.current.shellOpenings(for: moved.version).start)
        let openings = try await service.shellFaceOpenings(of: moved.scene.solid)
        XCTAssertEqual(openings.count, 2)
        let cap = try await planarFace(on: moved, normal: SIMD3(0, 0, 1), offset: 17, with: service)
        let shell = try Feature(.shell(.init(thickness: 2, floorThickness: 3)),
                                inputs: [.target(moved.version), .face(moved.version, cap)])
        try await append(shell, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        let volume = (18 * 18 * 12 - 16 * 16 * 9) * Double.pi
        XCTAssertEqual(result.scene.properties.volume, volume, accuracy: 1e-6)
        let floor = try await planarFace(on: result, normal: SIMD3(0, 0, 1), offset: 8, with: service)
        let floorFrame = try await service.frame(of: floor, on: result.scene.solid)
        let floorSketch = Feature(.sketch(.init(frame: floorFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                                  inputs: [.face(result.version, floor)])
        try await append(floorSketch, to: history)

        var changed = history.current.package
        let index = try XCTUnwrap(changed.manifest.features.firstIndex { $0.id == move.id })
        changed.manifest.features[index].parameters = .transform(.init(translation: SIMD3(10, 15, 12)))
        let edit = try await history.prepare(changed, editing: move.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        let updated = try XCTUnwrap(history.current.versions[result.version])
        XCTAssertEqual(updated.scene.properties.volume, volume, accuracy: 1e-6)
        XCTAssertEqual(history.current.active[stock.id], result.version)
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 15)
        history.undo()
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 8)
        history.redo()
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 15)
        let replayed = try await history.prepareOpen(history.current.package)
        XCTAssertEqual(replayed.states[floorSketch.id], .valid)
        XCTAssertEqual(replayed.sketches[floorSketch.id]?.frame.origin.z, 15)
    }

    @MainActor
    func testShellCommandKeepsThePriorPreviewWhenThicknessCollapsesTheCavity() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 20)), inputs: [.profile(profile.id)])
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        var package = history.current.package
        package.manifest.bodies[0].visible = false
        await document.openCopy(package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        let caps = document.part.shellOpenings(for: stock.version)
        let start = try XCTUnwrap(caps.start)
        let end = try XCTUnwrap(caps.end)
        let baseline = document.part.package.manifest

        document.selectBody(stock.id)
        document.beginCommand(.shell)
        XCTAssertEqual(document.command?.shellOpening, end)
        XCTAssertTrue(document.canLookAtShellOpening)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .top)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 10))
        document.changeCommand { $0.amount = "2 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let first = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(first.scene.properties.volume, 11_712, accuracy: 1e-6)

        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.canPreviewCommand)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        let pick = SceneDocument.Pick(kind: .face, version: stock.version, key: start)
        document.select(pick, additive: false, generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertEqual(document.command?.shellOpening, start)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let switched = try XCTUnwrap(document.previewBodies.first)

        document.changeCommand {
            $0.amount = "20 mm"
            $0.shellOpening = end
        }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === switched.scene.solid)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .bottom, "Face the opening shown by the previous preview.")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === switched.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.changeCommand {
            $0.amount = "3 mm"
            $0.shellOpening = start
        }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertEqual(document.part.active[stock.id]?.featureId, document.selectedFeature)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 16_788, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.package.manifest.bodies, baseline.bodies)
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
        XCTAssertTrue(document.part.visibleBodies.isEmpty)
    }

    @MainActor
    func testShellCommandEditsIndependentFloorAndKeepsTheLastValidPreview() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(40, 25)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        try await append(Feature(.extrude(.init(distance: 12)), inputs: [.profile(profile.id)]), to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        document.selectBody(stock.id)
        document.beginCommand(.shell)
        XCTAssertFalse(try XCTUnwrap(document.command).hasIndependentShellFloor)
        let opening = document.command?.shellOpening

        document.changeCommand { command in
            command.amount = "2 mm"
            command.setIndependentShellFloor(true, unit: .mm)
        }
        XCTAssertEqual(try document.command?.dimensionValue(.floorThickness, unit: .mm), 2)
        document.changeCommand { $0.shellFloorThickness = "4 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.scene.properties.volume, 5_952, accuracy: 1e-6)

        document.changeCommand { $0.shellFloorThickness = "12 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.floorThickness])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)

        document.changeCommand { $0.setIndependentShellFloor(false, unit: .mm) }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 4_440, accuracy: 1e-6)

        document.changeCommand {
            $0.setIndependentShellFloor(true, unit: .mm)
            $0.shellFloorThickness = "4 mm"
        }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let record = try XCTUnwrap(document.selectedRecord)
        let draft = try XCTUnwrap(document.modelDraft(for: record))
        XCTAssertEqual(draft.shellOpening, opening)
        XCTAssertTrue(draft.hasIndependentShellFloor)
        XCTAssertEqual(try draft.dimensionValue(.amount, unit: .mm), 2)
        XCTAssertEqual(try draft.dimensionValue(.floorThickness, unit: .mm), 4)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).id, stock.id)
    }

    @MainActor
    func testHolePitchCircleConvertsTheSeedAndKeepsItsLastValidPreview() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(profile.id)]), to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        let face = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), offset: 10, with: geometry)
        let seed = SIMD3<Double>(32, 15, 10)
        document.select(.init(kind: .face, version: stock.version, key: face, location: seed),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        await waitForWorker(document)
        document.changeCommand {
            $0.setPatternKind(.circular, unit: .mm)
            $0.circularCount = "4"
            $0.circularCenterX = "20"
            $0.circularCenterY = "15"
            $0.hole?.diameter = "4"
            $0.hole?.depthKind = .throughAll
            $0.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        }
        var command = try XCTUnwrap(document.command)
        XCTAssertTrue(command.usesPitchCircle)
        XCTAssertEqual(try command.hole?.pitchCircle(unit: .mm).diameter, 24)
        XCTAssertEqual(try command.hole?.pitchCircle(unit: .mm).seedAngle, 0)
        let initialGuide = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(initialGuide.centers.first, Point2(32, 15))
        XCTAssertEqual(initialGuide.centers.count, 4)

        try command.placeHole(at: SIMD3(28, 21, 10), unit: .mm)
        let pickedPitch = try XCTUnwrap(command.hole?.pitchCircle(unit: .mm))
        XCTAssertEqual(pickedPitch.diameter, 20, accuracy: 1e-8)
        XCTAssertEqual(pickedPitch.seedAngle, atan2(6.0, 8.0), accuracy: 1e-8)
        command.setPatternKind(.rectangular, unit: .mm)
        XCTAssertFalse(command.usesPitchCircle)
        let convertedSeed = try XCTUnwrap(command.hole?.cartesianCenter(unit: .mm))
        XCTAssertEqual(simd_distance(convertedSeed, Point2(28, 21)), 0, accuracy: 1e-8)

        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let valid = try XCTUnwrap(document.previewBodies.first)
        document.changeCommand { $0.hole?.pitchDiameter = "0 mm" }
        await waitForWorker(document)
        XCTAssertEqual(document.inputIssue?.fields, [.pitchDiameter])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === valid.scene.solid)

        document.changeCommand {
            $0.hole?.pitchDiameter = "20 mm"
            $0.hole?.seedAngle = "90 deg"
        }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let feature = try XCTUnwrap(document.selectedRecord)
        let edited = try XCTUnwrap(document.modelDraft(for: feature))
        XCTAssertTrue(edited.usesPitchCircle)
        let ring = try XCTUnwrap(edited.holePlacementGuide(unit: .mm))
        XCTAssertEqual(simd_distance(try XCTUnwrap(ring.centers.first), Point2(20, 25)), 0, accuracy: 1e-8)
        let result = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(result.scene.properties.volume, 24_000 - 160 * .pi, accuracy: 1e-6)
    }

    @MainActor
    func testLoftCommandKeepsTheLastValidPreviewWhileEditingSectionOrder() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let stations: [(offset: Double, radius: Double)] = [(0, 10), (15, 6), (30, 8)]
        let sketches = stations.map { station in
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: station.radius))])
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: station.offset)),
                           inputs: [.datum(.xy)])
        }
        for sketch in sketches { try await append(sketch, to: history) }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value

        document.beginCommand(.loft)
        document.setLoftProfile(sketches[0].id, at: 0)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let twoSections = try XCTUnwrap(document.previewBodies.first)

        document.addLoftSection()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertFalse(document.canOrderLoftSectionsByPlane)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === twoSections.scene.solid)
        document.setLoftProfile(sketches[0].id, at: 1)
        XCTAssertNil(document.command?.editingProfile)
        document.setLoftProfile(sketches[1].id, at: 1)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertFalse(document.canOrderLoftSectionsByPlane)
        let threeSections = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(threeSections.scene.properties.volume, 1720 * .pi, accuracy: 1e-6)

        document.moveLoftSection(1, by: -1)
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sketches[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threeSections.scene.solid)
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, -15, 15])
        XCTAssertTrue(document.canOrderLoftSectionsByPlane)

        document.orderLoftSectionsByPlane()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, 15, 30])
        XCTAssertEqual(document.command?.editingProfile, sketches[1].id)
        XCTAssertTrue(document.canReverseLoftSections)
        document.reverseLoftSections()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, -15, -30])
        XCTAssertEqual(document.command?.editingProfile, sketches[1].id)
        XCTAssertEqual(document.previewBodies.first?.scene.properties.volume ?? 0,
                       threeSections.scene.properties.volume, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 1)
        document.editSelected()
        XCTAssertEqual(document.command?.loftProfiles, sketches.reversed().map { Optional($0.id) })
    }

    @MainActor
    func testSweepCommandTracesViewportPathAndKeepsTheValidTubePreview() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let circle = SketchEntity(.circle(center: .zero, radius: 4))
        let section = Feature(.sketch(.init(frame: SketchFrame(.yz), draft: SketchDraft(entities: [circle]))),
                              inputs: [.datum(.yz)])
        let lead = SketchEntity(.line(.zero, Point2(20, 0)))
        let bend = SketchEntity(.arc(center: Point2(20, 10), radius: 10, startAngle: 3 * .pi / 2, sweep: .pi / 2))
        let end = SketchEntity(.line(Point2(30, 28), Point2(30, 10)))
        let path = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: [end, bend, lead]))),
                           inputs: [.datum(.xy)])
        for feature in [section, path] { try await append(feature, to: history) }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value

        document.beginCommand(.sweep)
        document.focusSweepReference(.path)
        let start = ViewportSketchPath.Reference(profile: path.id, entity: lead.id, isAxis: false)
        document.selectSketchPath(start, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.sweep.pathEntities, [lead.id])
        document.setSweepRoute(.connected)
        let route = [lead.id, bend.id, end.id]
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(Set(document.viewportSweepPath.map(\.entity)), Set(route))
        document.changeCommand {
            $0.sweep.hollow = true
            $0.amount = "2 mm"
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let tube = try XCTUnwrap(document.previewBodies.first)
        let routeLength = 38 + 5 * Double.pi
        let sectionArea = 12 * Double.pi
        XCTAssertEqual(tube.scene.properties.volume, routeLength * sectionArea, accuracy: 1e-6)

        document.changeCommand { $0.amount = "4 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === tube.scene.solid)
        document.changeCommand { $0.amount = "2 mm" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let finalPreview = try XCTUnwrap(document.previewBodies.first)
        document.applyPreview()
        XCTAssertEqual(document.part.active[finalPreview.id], finalPreview.version)
        document.editSelected()
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(document.command?.sweep.hollow, true)
        XCTAssertEqual(document.command?.editingProfile, path.id)
    }

    @MainActor
    func testPathPlanePickerCreatesSectionAndSeedsSweepFromItsAuthoredEndpoint() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let segment = SketchEntity(.line(Point2(3, 4), Point2(15, 20)))
        let unrelated = SketchEntity(.line(Point2(40, 10), Point2(55, 10)))
        let frame = SketchFrame(.xy)
        let path = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [segment]))), inputs: [.datum(.xy)])
        let secondPath = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [unrelated]))), inputs: [.datum(.xy)])
        for feature in [path, secondPath] { try await append(feature, to: history) }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value

        document.chooseSketchPlane()
        XCTAssertTrue(document.isChoosingSketchPlane)
        document.choosePathPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let pick = ViewportSketchPath.Reference(profile: path.id, entity: segment.id, isAxis: false)
        document.selectPathPlaneSegment(pick, generation: document.viewportGeneration)
        let start = try XCTUnwrap(document.viewportPathPlane)
        XCTAssertEqual(start.frame.origin, SIMD3(3, 4, 0))
        document.setPathPlaneEndpoint(.end)
        let end = try XCTUnwrap(document.viewportPathPlane)
        XCTAssertEqual(end.frame.origin, SIMD3(15, 20, 0))
        XCTAssertEqual(simd_distance(end.frame.normal, -start.frame.normal), 0, accuracy: 1e-9)
        document.lookAtPathPlane(animated: false)
        XCTAssertEqual(simd_distance(SIMD3<Double>(document.camera.eyeDirection), end.frame.normal), 0, accuracy: 1e-6)
        document.openPathPlaneSketch()
        let support = FeatureInput.pathNormal(path.id, segment.id, .end)
        XCTAssertEqual(document.sketch?.support, support)
        XCTAssertEqual(document.sketch?.draft.coordinateSpace, .planarFace)
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        document.editSketch { $0.entities.append(circle) }
        await waitForWorker(document)
        document.finishSketch()
        await waitForWorker(document)
        let section = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(section.inputs, [support])

        XCTAssertEqual(CommandSearch.Command.matching("  SwEeP ", in: document).first, .modeling(.sweep))
        XCTAssertEqual(CommandSearch.Command.matching("tangent endpoint", in: document).first, .pathSketch)
        document.beginCommand(.sweep)
        XCTAssertEqual(document.command?.profile, section.id)
        XCTAssertEqual(document.command?.sweep.pathSketch, path.id)
        XCTAssertEqual(document.command?.sweep.pathEntities, [segment.id])
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.scene.properties.volume, 80 * .pi, accuracy: 1e-6)
        document.cancelEditing()

        document.selectFeature(section.id)
        document.replaceSketchPathPlane()
        document.setPathPlanePath(secondPath.id)
        document.openPathPlaneSketch()
        XCTAssertEqual(document.sketch?.draft.entities, [circle])
        document.cancelSketchEditing()
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == section.id }?.inputs, [support])
    }

    @MainActor
    func testMidplanePickerRejectsNonparallelFacesAndRetainsBothReferencesInSketchEditing() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(profile.id)])
        for feature in [profile, extrusion] { try await append(feature, to: history) }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        let start = try await planarFace(on: stock, normal: SIMD3(0, 0, -1), with: geometry)
        let end = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), with: geometry)
        let side = try await planarFace(on: stock, normal: SIMD3(1, 0, 0), with: geometry)

        document.chooseSketchPlane()
        document.chooseMidplane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let first = SceneDocument.Pick(kind: .face, version: stock.version, key: start)
        document.selectMidplaneFace(first, generation: document.viewportGeneration)
        XCTAssertEqual(document.midplane?.focus, .second)
        document.setMidplaneFace(side, for: .second)
        await waitForWorker(document)
        XCTAssertNil(document.viewportMidplane)
        XCTAssertNotNil(document.error)
        document.setMidplaneFace(end, for: .second)
        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertEqual(document.viewportSubshapePicks.count, 2)
        XCTAssertEqual(try XCTUnwrap(document.midplane?.spacing), 10, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(document.viewportMidplane).frame.origin.z, 5, accuracy: 1e-8)

        let supports: [FeatureInput] = [.face(stock.version, start), .face(stock.version, end)]
        document.openMidplaneSketch()
        XCTAssertEqual(document.sketch?.supports, supports)
        XCTAssertNil(document.sketch?.supportOutline)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: .zero, radius: 2))) }
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertEqual(document.selectedRecord?.inputs, supports)

        document.beginCommand(.extrude)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.cancelSketchEditing()
        document.cancelEditing()
    }

    @MainActor
    func testThreeVertexSketchPickerPreservesLastValidPreviewUntilAllSlotsAreValid() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)])
        for feature in [outline, stock] { try await append(feature, to: history) }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let body = try XCTUnwrap(document.part.bodies.first)
        let supports = try [SIMD3<Double>.zero, SIMD3(20, 0, 10), SIMD3(0, 10, 0)].map {
            try persistentVertex(on: body, at: $0)
        }
        let picks: [SceneDocument.Pick] = supports.compactMap { input in
            guard case .vertex(let version, let key) = input else { return nil }
            return SceneDocument.Pick(kind: .vertex, version: version, key: key)
        }
        XCTAssertEqual(picks.count, 3)
        let origin = try XCTUnwrap(picks.first)
        let planeSide = try XCTUnwrap(picks.last)

        document.chooseSketchPlane()
        document.chooseVertexPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        for pick in picks { document.selectVertexPlanePoint(pick, generation: document.viewportGeneration) }
        await waitForWorker(document)
        XCTAssertNil(document.error)
        let validGuide = try XCTUnwrap(document.viewportVertexPlane)
        XCTAssertEqual(document.viewportSubshapePicks.count, 3)
        XCTAssertEqual(validGuide.frame.xDirection.z, 1 / sqrt(5.0), accuracy: 1e-8)

        document.selectVertexPlanePoint(origin, generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertEqual(document.vertexPlane?.focus, .planeSide)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.viewportVertexPlane, validGuide)
        document.openVertexPlaneSketch()
        XCTAssertNil(document.sketch)

        document.selectVertexPlanePoint(planeSide, generation: document.viewportGeneration)
        await waitForWorker(document)
        document.openVertexPlaneSketch()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: Point2(4, 5), radius: 2))) }
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertEqual(document.selectedRecord?.inputs, supports)
        document.editSelected()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.cancelSketchEditing()
    }

    @MainActor
    func testAnglePlaneKeepsTheValidGuideAndPreservesItsLinkedAngleInSketchEditing() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(profile.id)])
        for feature in [profile, extrusion] { try await append(feature, to: history) }
        let formula = try ParameterFormula("-45 deg", unit: .mm)
        var package = history.current.package
        package.manifest.setParameters([DocumentParameter(name: "tilt", kind: .angle, formula: formula)])
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        let top = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), with: geometry)

        document.chooseSketchPlane()
        document.chooseAngledPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let face = SceneDocument.Pick(kind: .face, version: stock.version, key: top)
        document.selectAngledPlaneSupport(face, generation: document.viewportGeneration)
        await waitForWorker(document)
        XCTAssertEqual(document.angledPlane?.picking, .edge)
        XCTAssertEqual(document.angledPlaneEdgeKeys.count, 4)
        let edge = try XCTUnwrap(document.angledPlaneEdgeKeys.sorted().first)
        let hinge = SceneDocument.Pick(kind: .edge, version: stock.version, key: edge)
        document.selectAngledPlaneSupport(hinge, generation: document.viewportGeneration)
        await waitForWorker(document)

        document.setAngledPlaneAngle("tilt")
        let valid = try XCTUnwrap(document.viewportAngledPlane)
        XCTAssertEqual(valid.frame.origin.z, 10, accuracy: 1e-8)
        XCTAssertEqual(valid.frame.normal.z, cos(.pi / 4), accuracy: 1e-8)
        document.setAngledPlaneAngle("181 deg")
        XCTAssertNotNil(document.angledPlane?.angleIssue)
        XCTAssertEqual(document.viewportAngledPlane, valid)
        document.openAngledPlaneSketch()
        XCTAssertNil(document.sketch)

        document.setAngledPlaneAngle("tilt")
        document.openAngledPlaneSketch()
        let references: [FeatureInput] = [.face(stock.version, top), .edge(stock.version, edge)]
        XCTAssertEqual(document.sketch?.supports, references)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: .zero, radius: 2))) }
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertEqual(document.selectedRecord?.inputs, references)
        XCTAssertEqual(document.selectedRecord?.expressions.first { $0.field == .planeAngle }?.formula.text, "tilt")
        document.editSelected()
        XCTAssertEqual(document.sketch?.planeAngle?.value, -.pi / 4)
        XCTAssertEqual(document.sketch?.supports, references)
        document.cancelSketchEditing()
    }

    @MainActor
    func testViewportPicksVisibleFeatureEdgesAndOffersSmoothJoinsInEdgeMode() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 4))])
        let section = Feature(.sketch(.init(frame: SketchFrame(.yz), draft: draft)), inputs: [.datum(.yz)])
        let first = SketchEntity(.line(.zero, Point2(10, 0)))
        let second = SketchEntity(.line(Point2(10, 0), Point2(20, 0)))
        let path = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: [first, second]))),
                           inputs: [.datum(.xy)])
        let parameters = try SweepParameters(pathEntityIds: [first.id, second.id])
        let tube = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [section, path, tube] { try await append(feature, to: history) }

        let body = try XCTUnwrap(history.current.bodies.first)
        let mesh = body.scene.mesh
        let join = try XCTUnwrap(mesh.edges.first { $0.role == .tangent })
        let tangentPoint = try XCTUnwrap(mesh.edgePoints[join.points].map(mesh.worldPoint)
            .first { $0.z > 0 && abs($0.y) > 1.2 && abs($0.y) < 2.8 })
        let seam = try XCTUnwrap(mesh.edges.first { $0.role == .seam })
        let seamStart = mesh.worldPoint(mesh.edgePoints[seam.points.lowerBound])
        let seamEnd = mesh.worldPoint(mesh.edgePoints[seam.points.upperBound - 1])
        let seamPoint = (seamStart + seamEnd) / 2

        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        let size = CGSize(width: 512, height: 512)
        func pick(_ world: SIMD3<Double>, kind: SceneDocument.Pick.Kind? = nil, tangents: Bool = false) -> SceneDocument.Pick? {
            let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(world - camera.center), 1)
            let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            guard case .solid(let pick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                      bodies: [body], kind: kind, showsTangentEdges: tangents)
            else { return nil }
            return pick
        }

        XCTAssertEqual(pick(tangentPoint)?.kind, .face)
        XCTAssertEqual(pick(tangentPoint, tangents: true)?.kind, .edge)
        XCTAssertEqual(pick(tangentPoint, kind: .edge)?.key, mesh.edgeReferences[join.key])
        XCTAssertEqual(pick(seamPoint)?.kind, .face)
        XCTAssertNil(pick(seamPoint, kind: .edge, tangents: true))
        XCTAssertEqual(pick(SIMD3(0, 1.9, 3.52), kind: .edge)?.kind, .edge)
    }

    @MainActor
    func testHoleSketchCentersKeepSurvivingFaceReferencesThroughReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(65, 45)))),
                              inputs: [.datum(.xy)])
        let plate = Feature(.extrude(.init(distance: 22)), inputs: [.profile(outline.id)])
        try await append(outline, to: history)
        try await append(plate, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let entry = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let bottom = try XCTUnwrap(history.current.shellOpenings(for: stock.version).start)
        let entryFrame = try await service.frame(of: entry, on: stock.scene.solid)

        var draft = SketchDraft()
        let first = SketchEntity(.arc(center: Point2(18, 13), radius: 2, startAngle: 0, sweep: .pi / 2),
                                 construction: true)
        let unused = SketchEntity(.line(Point2(2, 2), Point2(3, 5)))
        draft.entities = [first, unused]
        let second = try draft.positionedCircle(center: Point2(41, 31), radius: 1)
        let fixedCenter = try XCTUnwrap(draft.constraints.first {
            $0.kind == .fixPoint && $0.refs == [SketchRef(second, .center)]
        })
        let centerX = try FeatureExpression(field: .sketchDimension(.coordinate(fixedCenter.id, 0)),
                                            formula: .init("layout_x", unit: .mm))
        let layout = Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: 30)),
                             inputs: [.datum(.xy)], expressions: [centerX])
        func layoutX(_ value: Int) throws -> DocumentParameter {
            .init(name: "layout_x", kind: .length, formula: try .init("\(value) mm", unit: .mm))
        }
        func parameters(_ centers: [CADID], depth: HoleParameters.Depth = .blind(8)) throws -> Feature.Parameters {
            .hole(try .init(frame: entryFrame, center: .zero, diameter: 6, depth: depth,
                            entrance: .counterbore(diameter: 10, depth: 2), sketchCenters: centers))
        }
        let drill = Feature(try parameters([first.id, second]),
                            inputs: [.target(stock.version), .face(stock.version, entry), .profile(layout.id)])
        let version = BodyVersion(stock.id, drill.id)
        var setup = history.current.package
        setup.manifest.setParameters(try [layoutX(41)])
        setup.manifest.features += [layout, drill]
        try history.commit(try await history.prepare(setup, editing: drill.id))
        let holeIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == drill.id })

        func drillBody(_ part: PartEvaluation, count: Int, depth: Double = 8) throws -> EvaluatedBody {
            XCTAssertEqual(part.active, [stock.id: version])
            XCTAssertEqual(part.states[drill.id], .valid)
            let result = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(result.scene.properties.solidCount, 1)
            let removed = Double(count) * .pi * (50 + 9 * (depth - 2))
            XCTAssertEqual(result.scene.properties.volume, 65 * 45 * 22 - removed, accuracy: 1e-6)
            return result
        }
        func rim(on body: EvaluatedBody, at center: SIMD3<Double>) throws -> String {
            let mesh = body.scene.mesh
            let outer = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 5) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
            })
            return try XCTUnwrap(mesh.edgeReferences[outer.key])
        }
        let initial = try drillBody(history.current, count: 2)
        _ = try rim(on: initial, at: SIMD3(18, 13, 22))
        let retainedRim = try rim(on: initial, at: SIMD3(41, 31, 22))
        var floor: String?
        let initialMesh = initial.scene.mesh
        for key in initialMesh.planarFaceKeys.compactMap({ initialMesh.faceReferences[$0] }) {
            let (area, center) = try await service.measure(initial.scene.solid, key: key, kind: .area)
            if abs(area - 9 * .pi) < 1e-6 && simd_distance(center, SIMD3(41, 31, 14)) < 1e-7 {
                floor = key
            }
        }
        let floorKey = try XCTUnwrap(floor, "The selected circle should drill a flat floor at Z = 14 mm.")

        var toFace = history.current.package
        toFace.manifest.features[holeIndex].parameters = try parameters([first.id, second], depth: .toFace)
        toFace.manifest.features[holeIndex].inputs.insert(.face(stock.version, bottom), at: 2)
        let throughStock = try await history.prepare(toFace, editing: drill.id)
        _ = try drillBody(throughStock.result, count: 2, depth: 22)

        let witnessFrame = try await service.frame(of: floorKey, on: initial.scene.solid)
        let witness = Feature(.sketch(.init(frame: witnessFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(version, floorKey)])
        try await append(witness, to: history)
        func check(_ part: PartEvaluation, count: Int, centerX: Double) async throws {
            let body = try drillBody(part, count: count)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(try rim(on: body, at: SIMD3(centerX, 31, 22)), retainedRim)
            let (area, center) = try await service.measure(body.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(area, 9 * .pi, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(center, SIMD3(centerX, 31, 14)), 0, accuracy: 1e-7)
        }

        var moved = history.current.package
        moved.manifest.setParameters(try [layoutX(34)])
        let move = try await history.prepare(moved)
        XCTAssertTrue(move.downstreamProblems.isEmpty)
        try history.commit(move)
        try await check(history.current, count: 2, centerX: 34)

        var single = history.current.package
        single.manifest.features[holeIndex].parameters = try parameters([second])
        let removeFirst = try await history.prepare(single, editing: drill.id)
        XCTAssertTrue(removeFirst.downstreamProblems.isEmpty)
        try history.commit(removeFirst)
        try await check(history.current, count: 1, centerX: 34)
        history.undo()
        try await check(history.current, count: 2, centerX: 34)
        history.undo()
        try await check(history.current, count: 2, centerX: 41)
        history.redo()
        history.redo()
        try await check(history.current, count: 1, centerX: 34)

        let native = try folder().appendingPathComponent("Irregular Counterbores.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try await check(reopened, count: 1, centerX: 34)
        let saved = reopened.package.manifest.features[holeIndex]
        XCTAssertEqual(saved.inputs, drill.inputs)
        XCTAssertEqual(saved.parameters, try parameters([second]))

        for invalidCenter in [CADID(), unused.id] {
            var invalid = history.current.package
            invalid.manifest.features[holeIndex].parameters = try parameters([second, invalidCenter])
            do {
                _ = try await history.prepare(invalid, editing: drill.id)
                XCTFail("Expected an unavailable sketch center to block the hole.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .reference)
                XCTAssertEqual(failure.fields, [.profile])
                XCTAssertEqual(failure.inputIndex, 1)
                XCTAssertEqual(failure.affectedSketchEntities, [invalidCenter.description])
                XCTAssertEqual(failure.blockingReference?.featureID, layout.id)
            }
        }
        var offFace = history.current.package
        offFace.manifest.setParameters(try [layoutX(70)])
        let invalidMove = try await history.prepare(offFace)
        let failure = try XCTUnwrap(invalidMove.result.geometryFailures[drill.id])
        XCTAssertEqual(failure.kind, .invalidInput)
        XCTAssertEqual(failure.fields, [.profile])
        XCTAssertEqual(failure.inputIndex, 0)
        XCTAssertEqual(failure.affectedSketchEntities, [second.description])
        try await check(history.current, count: 1, centerX: 34)
    }

    @MainActor
    func testShellFloorKeepsItsSketchAndThroughHoleAcrossEditsAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(30, 20)))),
                             inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let opening = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("wall", unit: .mm))
        let shell = Feature(.shell(try ShellParameters(thickness: 2)),
                            inputs: [.target(source.version), .face(source.version, opening)],
                            expressions: [expression])
        func wall(_ thickness: Int) throws -> DocumentParameter {
            .init(name: "wall", kind: .length, formula: try ParameterFormula("\(thickness) mm", unit: .mm))
        }
        func shellVolume(height: Double, thickness: Double) -> Double {
            600 * height - (30 - 2 * thickness) * (20 - 2 * thickness) * (height - thickness)
        }

        let record = BodyRecord(id: source.id, name: "Enclosure")
        var setup = history.current.package
        setup.manifest.bodies = [record]
        setup.manifest.setParameters(try [wall(2)])
        setup.manifest.features.append(shell)
        try history.commit(try await history.prepare(setup, editing: shell.id))

        let shellVersion = BodyVersion(source.id, shell.id)
        let initial = try XCTUnwrap(history.current.versions[shellVersion])
        XCTAssertEqual(history.current.active, [source.id: shellVersion])
        XCTAssertEqual(initial.scene.properties.solidCount, 1)
        XCTAssertEqual(simd_length(initial.scene.properties.minimum), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(initial.scene.properties.maximum, SIMD3(30, 20, 10)), 0, accuracy: 1e-8)
        XCTAssertEqual(initial.scene.properties.volume, shellVolume(height: 10, thickness: 2), accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.active, [source.id: source.version])
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, 6_000, accuracy: 1e-7)
        history.redo()
        XCTAssertEqual(history.current.active, [source.id: shellVersion])
        XCTAssertTrue(history.current.bodies.first?.scene.solid === initial.scene.solid)

        let mesh = initial.scene.mesh
        var floorMatch: (key: String, frame: SketchFrame)?
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let frame = try await service.frame(of: key, on: initial.scene.solid)
            if frame.normal.z > 0.99, abs(frame.origin.z - 2) < 1e-8 {
                XCTAssertNil(floorMatch, "The flat cavity floor should be one identifiable face.")
                floorMatch = (key, frame)
            }
        }
        let floor = try XCTUnwrap(floorMatch)
        let support = FeatureInput.face(shellVersion, floor.key)
        let floorDraft = try rectangle(Point2(12, 8), Point2(18, 12))
        let floorSketch = Feature(.sketch(.init(frame: floor.frame, draft: floorDraft)), inputs: [support])
        let drill = Feature(.hole(try .init(frame: floor.frame, center: Point2(15, 10), diameter: 2, depth: .throughAll)),
                            inputs: [.target(shellVersion), support])
        try await append(floorSketch, to: history)
        try await append(drill, to: history)
        let drilledVersion = BodyVersion(source.id, drill.id)
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])

        var taller = history.current.package
        let extrusionIndex = try XCTUnwrap(taller.manifest.features.firstIndex { $0.id == extrusion.id })
        taller.manifest.features[extrusionIndex].parameters = .extrude(.init(distance: 12))
        let raised = try await history.prepare(taller, editing: extrusion.id)
        XCTAssertTrue(raised.downstreamProblems.isEmpty, raised.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(raised)
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])
        let raisedDrill = try XCTUnwrap(history.current.versions[drilledVersion])
        XCTAssertEqual(raisedDrill.scene.properties.maximum.z, 12, accuracy: 1e-8)
        XCTAssertEqual(raisedDrill.scene.properties.volume, shellVolume(height: 12, thickness: 2) - 2 * .pi, accuracy: 1e-6)

        var thicker = history.current.package
        thicker.manifest.setParameters(try [wall(3)])
        let widened = try await history.prepare(thicker)
        XCTAssertTrue(widened.downstreamProblems.isEmpty, widened.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(widened)
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[floorSketch.id]).frame.origin.z, 3, accuracy: 1e-8)

        let native = try folder().appendingPathComponent("Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let replay = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(replay.active, [source.id: drilledVersion])
        XCTAssertEqual(replay.package.manifest.bodies, [record])
        for feature in [extrusion, shell, floorSketch, drill] {
            XCTAssertEqual(replay.states[feature.id], .valid)
        }
        let savedShell = try XCTUnwrap(replay.package.manifest.features.first { $0.id == shell.id })
        XCTAssertEqual(savedShell.expressions, [expression])
        XCTAssertEqual(savedShell.inputs, shell.inputs)
        XCTAssertEqual(savedShell.outputs, [FeatureOutput(source.id, .update, "target/\(source.id)")])
        let reopenedShell = try XCTUnwrap(replay.versions[shellVersion])
        let reopenedFloor = try await service.frame(of: floor.key, on: reopenedShell.scene.solid)
        XCTAssertEqual(reopenedFloor.origin.z, 3, accuracy: 1e-8)
        XCTAssertEqual(reopenedFloor.normal.z, 1, accuracy: 1e-8)
        let reopenedDrill = try XCTUnwrap(replay.versions[drilledVersion])
        XCTAssertEqual(reopenedDrill.scene.properties.volume, shellVolume(height: 12, thickness: 3) - 3 * .pi, accuracy: 1e-6)
    }

    func testLegacyShellParametersKeepTheFloorLinkedToTheWall() throws {
        let legacy = Data(#"{"thickness":2}"#.utf8)
        let parameters = try JSONDecoder().decode(ShellParameters.self, from: legacy)
        XCTAssertEqual(parameters.thickness, 2)
        XCTAssertNil(parameters.floorThickness)
        XCTAssertEqual(parameters.effectiveFloorThickness, 2)

        let encoded = try JSONEncoder().encode(parameters)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Double])
        XCTAssertEqual(object, ["thickness": 2])
        for floor in [0, -1, Double.infinity] {
            XCTAssertThrowsError(try ShellParameters(thickness: 2, floorThickness: floor)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.floorThickness])
            }
        }
    }

    @MainActor
    func testShellIndependentFloorKeepsBothCapOrientationsThroughNamedEditsAndReopen() async throws {
        let service = geometry
        let height = 12.0
        let expressions = [
            FeatureExpression(field: .amount, formula: try ParameterFormula("wall", unit: .mm)),
            FeatureExpression(field: .floorThickness, formula: try ParameterFormula("floor", unit: .mm))
        ]
        func length(_ name: String, _ millimeters: Int) throws -> DocumentParameter {
            .init(name: name, kind: .length, formula: try ParameterFormula("\(millimeters) mm", unit: .mm))
        }

        for opensAtStart in [false, true] {
            let history = PartHistory(evaluator: PartEvaluator(geometry: service))
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(40, 30)))),
                                  inputs: [.datum(.xy)])
            let stock = Feature(.extrude(.init(distance: height)), inputs: [.profile(outline.id)])
            try await append(outline, to: history)
            try await append(stock, to: history)
            let source = try XCTUnwrap(history.current.bodies.first)
            let openings = history.current.shellOpenings(for: source.version)
            let cap = try XCTUnwrap(opensAtStart ? openings.start : openings.end)
            let shell = Feature(.shell(try .init(thickness: 2, floorThickness: 5)),
                                inputs: [.target(source.version), .face(source.version, cap)], expressions: expressions)
            var setup = history.current.package
            setup.manifest.setParameters(try [length("wall", 2), length("floor", 5)])
            setup.manifest.features.append(shell)
            try history.commit(try await history.prepare(setup, editing: shell.id))

            let version = BodyVersion(source.id, shell.id)
            let normal = SIMD3<Double>(0, 0, opensAtStart ? -1 : 1)
            let initial = try XCTUnwrap(history.current.versions[version])
            let floorKey = try await planarFace(on: initial, normal: normal, offset: opensAtStart ? 5 - height : 5,
                                                 with: service)
            func check(_ part: PartEvaluation, wall: Double, floor: Double) async throws {
                XCTAssertEqual(part.active, [source.id: version])
                XCTAssertEqual(part.states[shell.id], .valid)
                let body = try XCTUnwrap(part.versions[version])
                let properties = body.scene.properties
                let cavityArea = (40 - 2 * wall) * (30 - 2 * wall)
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(simd_length(properties.minimum), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(properties.maximum, SIMD3(40, 30, height)), 0, accuracy: 1e-8)
                XCTAssertEqual(properties.volume, 1_200 * height - cavityArea * (height - floor), accuracy: 1e-7)
                let floorPlane = try await service.plane(ofFace: floorKey, on: body.scene.solid)
                XCTAssertEqual(simd_distance(floorPlane.normal, normal), 0, accuracy: 1e-8)
                XCTAssertEqual(floorPlane.origin.z, opensAtStart ? height - floor : floor, accuracy: 1e-8)
                let (floorArea, _) = try await service.measure(body.scene.solid, key: floorKey, kind: .area)
                XCTAssertEqual(floorArea, cavityArea, accuracy: 1e-7)
            }
            try await check(history.current, wall: 2, floor: 5)

            var edit = history.current.package
            edit.manifest.setParameters(try [length("wall", 13), length("floor", 5)])
            try history.commit(try await history.prepare(edit))
            try await check(history.current, wall: 13, floor: 5)

            edit = history.current.package
            edit.manifest.setParameters(try [length("wall", 13), length("floor", 4)])
            try history.commit(try await history.prepare(edit))
            try await check(history.current, wall: 13, floor: 4)
            history.undo()
            try await check(history.current, wall: 13, floor: 5)
            history.redo()
            try await check(history.current, wall: 13, floor: 4)

            let native = try folder().appendingPathComponent("Independent Floor.maccad")
            try await NativePackage.save(history.current.package, to: native)
            let reopened = try await history.prepareOpen(NativePackage.open(native))
            let savedShell = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == shell.id })
            XCTAssertEqual(savedShell.inputs, shell.inputs)
            XCTAssertEqual(savedShell.expressions, expressions)
            XCTAssertEqual(savedShell.parameters, .shell(try .init(thickness: 13, floorThickness: 4)))
            try await check(reopened, wall: 13, floor: 4)
        }
    }

    @MainActor
    func testShellOffsetsFourUnequalRoundedCornersFromTheStartCap() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let draft = SketchDraft(entities: [
            .init(.line(Point2(3, 0), Point2(26, 0))),
            .init(.arc(center: Point2(26, 4), radius: 4, startAngle: 3 * .pi / 2, sweep: .pi / 2)),
            .init(.line(Point2(30, 4), Point2(30, 15))),
            .init(.arc(center: Point2(25, 15), radius: 5, startAngle: 0, sweep: .pi / 2)),
            .init(.line(Point2(25, 20), Point2(6, 20))),
            .init(.arc(center: Point2(6, 14), radius: 6, startAngle: .pi / 2, sweep: .pi / 2)),
            .init(.line(Point2(0, 14), Point2(0, 3))),
            .init(.arc(center: Point2(3, 3), radius: 3, startAngle: .pi, sweep: .pi / 2))
        ])
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 10)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let opening = try XCTUnwrap(history.current.shellOpenings(for: source.version).start)
        let inputs = [FeatureInput.target(source.version), .face(source.version, opening)]
        let baseline = history.current.package.manifest
        let tooThick = Feature(.shell(try ShellParameters(thickness: 3)), inputs: inputs)
        do {
            try await append(tooThick, to: history)
            XCTFail("The inset collapses the smallest corner radius.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .invalidInput)
            XCTAssertEqual(error.fields, [.amount])
        }
        XCTAssertEqual(history.current.package.manifest, baseline)
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)

        let shell = Feature(.shell(try ShellParameters(thickness: 2, floorThickness: 4)), inputs: inputs)
        try await append(shell, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        let cornerFraction = 1 - Double.pi / 4
        let exteriorArea = 600 - cornerFraction * (9 + 16 + 25 + 36)
        let interiorArea = 26 * 16 - cornerFraction * (1 + 4 + 9 + 16)
        XCTAssertEqual(result.version, BodyVersion(source.id, shell.id))
        XCTAssertEqual(result.scene.properties.solidCount, 1)
        XCTAssertEqual(simd_length(result.scene.properties.minimum), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(result.scene.properties.maximum, SIMD3(30, 20, 10)), 0, accuracy: 1e-8)
        XCTAssertEqual(source.scene.properties.volume, 10 * exteriorArea, accuracy: 1e-7)
        XCTAssertEqual(result.scene.properties.volume, 10 * exteriorArea - 6 * interiorArea, accuracy: 1e-7)
        let mesh = result.scene.mesh
        var floorCount = 0
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: result.scene.solid)
            if abs(plane.origin.z - 6) < 1e-8, plane.normal.z < -0.99 { floorCount += 1 }
        }
        XCTAssertEqual(floorCount, 1, "The start cap opens toward negative Z and leaves a floor at Z = 6.")
    }

    @MainActor
    func testCircularShellKeepsItsBoreAndFloorHoleAfterStockEditsAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let center = Point2(7, -4)
        let originalRadius = 10.0
        let editedRadius = 12.0
        let originalDepth = 14.0
        let editedDepth = 16.0
        let thickness = 2.0
        let outline = SketchEntity(.circle(center: center, radius: originalRadius))
        let draft = SketchDraft(entities: [outline])
        let sketch = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: originalDepth)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let shell = Feature(.shell(try .init(thickness: thickness)), inputs: [.target(source.version), .face(source.version, cap)])
        try await append(shell, to: history)
        let shellVersion = BodyVersion(source.id, shell.id)
        let firstShell = try XCTUnwrap(history.current.versions[shellVersion])
        let mesh = firstShell.scene.mesh

        var openingKey: String?
        var floorKey: String?
        for ordinal in mesh.planarFaceKeys {
            let key = try XCTUnwrap(mesh.faceReferences[ordinal])
            let plane = try await service.plane(ofFace: key, on: firstShell.scene.solid)
            guard plane.normal.z > 0.99 else { continue }
            if abs(plane.origin.z - originalDepth) <= 1e-8 { openingKey = key }
            if abs(plane.origin.z - thickness) <= 1e-8 { floorKey = key }
        }
        let opening = try XCTUnwrap(openingKey)
        let floor = try XCTUnwrap(floorKey)
        let (openingArea, _) = try await service.measure(firstShell.scene.solid, key: opening, kind: .area)
        XCTAssertEqual(openingArea, .pi * (originalRadius * originalRadius - pow(originalRadius - thickness, 2)), accuracy: 1e-7)

        var boreKey: String?
        for (ordinal, key) in mesh.faceReferences where !mesh.planarFaceKeys.contains(ordinal) {
            let diameter = try await service.diameter(of: firstShell.scene.solid, key: key, source: .face)
            if abs(diameter - 2 * (originalRadius - thickness)) <= 1e-8 { boreKey = key }
        }
        let bore = try XCTUnwrap(boreKey)

        func expectedVolume(radius: Double, depth: Double) -> Double {
            .pi * (radius * radius * depth - pow(radius - thickness, 2) * (depth - thickness))
        }

        func assertShell(_ result: PartEvaluation, radius: Double, depth: Double) async throws {
            let body = try XCTUnwrap(result.versions[shellVersion])
            let properties = body.scene.properties
            XCTAssertEqual(body.id, source.id)
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(simd_distance(properties.minimum, SIMD3(center.x - radius, center.y - radius, 0)), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(properties.maximum, SIMD3(center.x + radius, center.y + radius, depth)), 0, accuracy: 1e-7)
            XCTAssertEqual(properties.volume, expectedVolume(radius: radius, depth: depth), accuracy: 1e-6)
            let plane = try await service.plane(ofFace: floor, on: body.scene.solid)
            XCTAssertEqual(plane.origin.z, thickness, accuracy: 1e-8)
            XCTAssertEqual(plane.normal.z, 1, accuracy: 1e-8)
            let (floorArea, _) = try await service.measure(body.scene.solid, key: floor, kind: .area)
            XCTAssertEqual(floorArea, .pi * pow(radius - thickness, 2), accuracy: 1e-7)
            let diameter = try await service.diameter(of: body.scene.solid, key: bore, source: .face)
            XCTAssertEqual(diameter, 2 * (radius - thickness), accuracy: 1e-8)
        }

        try await assertShell(history.current, radius: originalRadius, depth: originalDepth)
        let floorFrame = try await service.frame(of: floor, on: firstShell.scene.solid)
        let drill = Feature(.hole(try .init(frame: floorFrame, center: center, diameter: 3, depth: .throughAll)),
                            inputs: [.target(shellVersion), .face(shellVersion, floor)])
        try await append(drill, to: history)
        let drilledVersion = BodyVersion(source.id, drill.id)

        func assertDrilled(_ result: PartEvaluation, radius: Double, depth: Double) throws {
            XCTAssertEqual(result.active, [source.id: drilledVersion])
            for feature in [sketch, extrusion, shell, drill] { XCTAssertEqual(result.states[feature.id], .valid) }
            let body = try XCTUnwrap(result.versions[drilledVersion])
            let holeVolume = Double.pi * pow(1.5, 2) * thickness
            XCTAssertEqual(body.scene.properties.volume, expectedVolume(radius: radius, depth: depth) - holeVolume, accuracy: 1e-6)
        }

        try assertDrilled(history.current, radius: originalRadius, depth: originalDepth)
        var resized = history.current.package
        var enlargedDraft = draft
        enlargedDraft.entities[0].curve = .circle(center: center, radius: editedRadius)
        let sketchIndex = try XCTUnwrap(resized.manifest.features.firstIndex { $0.id == sketch.id })
        resized.manifest.features[sketchIndex].parameters = .sketch(.init(frame: frame, draft: enlargedDraft))
        let candidate = try await history.prepare(resized, editing: sketch.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try assertDrilled(history.current, radius: editedRadius, depth: originalDepth)

        var taller = history.current.package
        let extrusionIndex = try XCTUnwrap(taller.manifest.features.firstIndex { $0.id == extrusion.id })
        taller.manifest.features[extrusionIndex].parameters = .extrude(.init(distance: editedDepth))
        let tallerCandidate = try await history.prepare(taller, editing: extrusion.id)
        XCTAssertTrue(tallerCandidate.downstreamProblems.isEmpty)
        try history.commit(tallerCandidate)
        history.undo()
        try assertDrilled(history.current, radius: editedRadius, depth: originalDepth)
        history.redo()
        try assertDrilled(history.current, radius: editedRadius, depth: editedDepth)

        let file = try folder().appendingPathComponent("Circular Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await assertShell(reopened, radius: editedRadius, depth: editedDepth)
        try assertDrilled(reopened, radius: editedRadius, depth: editedDepth)
    }

    @MainActor
    func testObroundShellKeepsTheRotatedOutlineAndRejectsItsCollapsedCavity() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let radius = 6.0
        let centerDistance = 24.0
        let depth = 14.0
        let thickness = 2.0
        let angle = Double.pi / 7
        let direction = Point2(cos(angle), sin(angle))
        let offset = radius * Point2(-direction.y, direction.x)
        let first = Point2(-4, 3)
        let second = first + centerDistance * direction
        let draft = SketchDraft(entities: [
            .init(.line(first - offset, second - offset)),
            .init(.arc(center: second, radius: radius, startAngle: angle - .pi / 2, sweep: .pi)),
            .init(.line(second + offset, first + offset)),
            .init(.arc(center: first, radius: radius, startAngle: angle + .pi / 2, sweep: .pi))
        ])
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: depth)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).start)
        let inputs: [FeatureInput] = [.target(source.version), .face(source.version, cap)]

        let before = history.current.package.manifest
        let collapse = Feature(.shell(try .init(thickness: radius)), inputs: inputs)
        do {
            try await append(collapse, to: history)
            XCTFail("A wall equal to the end radius consumes the cavity.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .invalidInput)
            XCTAssertEqual(error.fields, [.amount])
        }
        XCTAssertEqual(history.current.package.manifest, before)
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)

        let shell = Feature(.shell(try .init(thickness: thickness)), inputs: inputs)
        try await append(shell, to: history)
        let result = try XCTUnwrap(history.current.bodies.first)
        let properties = result.scene.properties
        let sourceBounds = source.scene.properties
        func obroundArea(_ radius: Double) -> Double { 2 * radius * centerDistance + .pi * radius * radius }
        let exterior = obroundArea(radius)
        let interior = obroundArea(radius - thickness)
        XCTAssertEqual(result.version, BodyVersion(source.id, shell.id))
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(simd_distance(properties.minimum, sourceBounds.minimum), 0, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(properties.maximum, sourceBounds.maximum), 0, accuracy: 1e-7)
        XCTAssertEqual(properties.volume, depth * exterior - (depth - thickness) * interior, accuracy: 1e-6)

        for (height, area) in [(depth / 2, exterior - interior), (depth - thickness / 2, exterior)] {
            let section = try await service.section(of: result.scene.solid, origin: SIMD3(0, 0, height), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
        }
        let mesh = result.scene.mesh
        var floorCount = 0
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: result.scene.solid)
            if abs(plane.origin.z - (depth - thickness)) < 1e-8, plane.normal.z < -0.99 {
                let (area, _) = try await service.measure(result.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, interior, accuracy: 1e-6)
                floorCount += 1
            }
        }
        XCTAssertEqual(floorCount, 1, "The start-cap cavity leaves one obround floor below the opposite cap.")
    }

    @MainActor
    func testShellRejectsAnAnnularExtrusionWithoutReplacingTheSource() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let draft = SketchDraft(entities: [
            .init(.circle(center: .zero, radius: 12)),
            .init(.circle(center: .zero, radius: 5))
        ])
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 14)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let before = history.current.package.manifest
        let shell = Feature(.shell(try .init(thickness: 2)), inputs: [.target(source.version), .face(source.version, cap)])
        do {
            try await append(shell, to: history)
            XCTFail("A cap with an inner loop cannot be opened as a single shell cavity.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .unsupportedTopology)
            XCTAssertEqual(error.fields, [.target])
        }
        XCTAssertEqual(history.current.package.manifest, before)
        XCTAssertEqual(history.current.active, [source.id: source.version])
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
    }

    @MainActor
    func testShellRejectsInvalidThicknessAndSideFaceWithoutChangingTheSolid() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(30, 20)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let baseline = history.current.package.manifest

        for thickness in [0, -1, Double.infinity] {
            XCTAssertThrowsError(try ShellParameters(thickness: thickness)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.amount])
            }
        }

        let openings = history.current.shellOpenings(for: source.version)
        let start = try XCTUnwrap(openings.start)
        let end = try XCTUnwrap(openings.end)
        let mesh = source.scene.mesh
        let side = try XCTUnwrap(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }.first { $0 != start && $0 != end })
        let invalid: [(face: String, wall: Double, floor: Double?, kind: GeometryFailure.Kind, field: ModelInputError.Field)] = [
            (end, 8, nil, .invalidInput, .amount),
            (end, 2, 8, .invalidInput, .floorThickness),
            (side, 2, nil, .unsupportedTopology, .support)
        ]
        for input in invalid {
            let shell = Feature(.shell(try ShellParameters(thickness: input.wall, floorThickness: input.floor)),
                                inputs: [.target(source.version), .face(source.version, input.face)])
            do {
                try await append(shell, to: history)
                XCTFail("Expected the invalid Shell request to fail.")
            } catch let error as GeometryFailure {
                XCTAssertEqual(error.kind, input.kind)
                XCTAssertEqual(error.fields, [input.field])
            }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertEqual(history.current.active, [source.id: source.version])
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }

        let valid = Feature(.shell(try ShellParameters(thickness: 2)),
                            inputs: [.target(source.version), .face(source.version, end)])
        try await append(valid, to: history)
        XCTAssertEqual(history.current.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(history.current.active, [source.id: BodyVersion(source.id, valid.id)])
        XCTAssertEqual(try XCTUnwrap(history.current.bodies.first).scene.properties.volume, 2_304, accuracy: 1e-7)
    }

    @MainActor
    func testDraftFacesTapersBoxAndKeepsNeutralHoleThroughEditsAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let width = 40.0, depth = 30.0
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(width, depth)))),
                             inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 15)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let down = SIMD3<Double>(0, 0, -1)
        let neutral = try await planarFace(on: source, normal: down, offset: 0, with: service)
        let ordinals = try await service.draftWallOrdinals(of: source.scene.solid, neutral: neutral)
        XCTAssertEqual(ordinals.count, 4)
        let walls = try ordinals.map { try XCTUnwrap(source.scene.mesh.faceReferences[$0]) }
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("taper", unit: .mm))
        let draft = Feature(.draft(try DraftParameters(angle: .pi / 36)),
                            inputs: [.target(source.version), .face(source.version, neutral)] + walls.map { .face(source.version, $0) },
                            expressions: [expression])
        let draftVersion = BodyVersion(source.id, draft.id)

        func taper(_ degrees: Int) throws -> DocumentParameter {
            .init(name: "taper", kind: .angle, formula: try ParameterFormula("\(degrees) deg", unit: .mm))
        }

        func verifyDraft(_ result: PartEvaluation, height: Double, angle: Double) async throws -> Double {
            let drafted = try XCTUnwrap(result.versions[draftVersion])
            let slope = tan(angle)
            let volume = (width * depth * height) - ((width + depth) * slope * height * height)
                + (4.0 / 3.0) * slope * slope * height * height * height
            XCTAssertEqual(drafted.id, source.id)
            XCTAssertEqual(drafted.scene.properties.solidCount, 1)
            XCTAssertEqual(drafted.scene.properties.volume, volume, accuracy: 1e-6)
            let neutralKey = try await planarFace(on: drafted, normal: down, offset: 0, with: service)
            XCTAssertEqual(neutralKey, neutral)
            let (neutralArea, _) = try await service.measure(drafted.scene.solid, key: neutralKey, kind: .area)
            XCTAssertEqual(neutralArea, width * depth, accuracy: 1e-7)
            let farCap = try await planarFace(on: drafted, normal: -down, offset: height, with: service)
            let (farArea, _) = try await service.measure(drafted.scene.solid, key: farCap, kind: .area)
            XCTAssertEqual(farArea, (width - 2 * slope * height) * (depth - 2 * slope * height), accuracy: 1e-7)
            return volume
        }

        var setup = history.current.package
        setup.manifest.setParameters(try [taper(5)])
        setup.manifest.features.append(draft)
        try history.commit(try await history.prepare(setup, editing: draft.id))
        XCTAssertEqual(history.current.active, [source.id: draftVersion])
        let initialVolume = try await verifyDraft(history.current, height: 15, angle: .pi / 36)

        let drafted = try XCTUnwrap(history.current.versions[draftVersion])
        let frame = try await service.frame(of: neutral, on: drafted.scene.solid)
        let towardCenter = SIMD3(width / 2, depth / 2, 0) - frame.origin
        let center = Point2(simd_dot(towardCenter, frame.xDirection), simd_dot(towardCenter, frame.yDirection))
        let hole = Feature(.hole(try .init(frame: frame, center: center, diameter: 2, depth: .throughAll)),
                           inputs: [.target(draftVersion), .face(draftVersion, neutral)])
        try await append(hole, to: history)
        let holeVersion = BodyVersion(source.id, hole.id)

        func verifyHole(_ result: PartEvaluation, draftVolume: Double, height: Double) throws {
            XCTAssertEqual(result.active, [source.id: holeVersion])
            XCTAssertEqual(result.states[draft.id], .valid)
            XCTAssertEqual(result.states[hole.id], .valid)
            let drilled = try XCTUnwrap(result.versions[holeVersion])
            XCTAssertEqual(drilled.scene.properties.volume, draftVolume - .pi * height, accuracy: 1e-6)
            XCTAssertEqual(result.package.manifest.features.first { $0.id == hole.id }?.inputs, hole.inputs)
        }

        try verifyHole(history.current, draftVolume: initialVolume, height: 15)
        var taller = history.current.package
        let extrusionIndex = try XCTUnwrap(taller.manifest.features.firstIndex { $0.id == extrusion.id })
        taller.manifest.features[extrusionIndex].parameters = .extrude(.init(distance: 20))
        let raised = try await history.prepare(taller, editing: extrusion.id)
        XCTAssertTrue(raised.downstreamProblems.isEmpty)
        try history.commit(raised)
        let raisedVolume = try await verifyDraft(history.current, height: 20, angle: .pi / 36)
        try verifyHole(history.current, draftVolume: raisedVolume, height: 20)

        var widened = history.current.package
        widened.manifest.setParameters(try [taper(-7)])
        let expanded = try await history.prepare(widened)
        XCTAssertTrue(expanded.downstreamProblems.isEmpty)
        try history.commit(expanded)
        let expandedVolume = try await verifyDraft(history.current, height: 20, angle: -.pi * 7 / 180)
        try verifyHole(history.current, draftVolume: expandedVolume, height: 20)
        history.undo()
        try verifyHole(history.current, draftVolume: raisedVolume, height: 20)
        history.redo()
        try verifyHole(history.current, draftVolume: expandedVolume, height: 20)

        let url = try folder().appendingPathComponent("Drafted Box.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        let reopenedVolume = try await verifyDraft(reopened, height: 20, angle: -.pi * 7 / 180)
        try verifyHole(reopened, draftVolume: reopenedVolume, height: 20)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == draft.id })
        XCTAssertEqual(saved.inputs, draft.inputs)
        XCTAssertEqual(saved.expressions, [expression])
        XCTAssertEqual(saved.outputs, [FeatureOutput(source.id, .update, "target/\(source.id)")])
    }

    @MainActor
    func testDraftFacesTapersCylinderAndRejectsInvalidInputsWithoutReplacingSource() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let radius = 6.0, height = 18.0
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: Point2(7, 4), radius: radius))])
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: height)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let baseline = history.current.package.manifest
        let up = SIMD3<Double>(0, 0, 1)
        let neutral = try await planarFace(on: source, normal: up, offset: height, with: service)
        let bottom = try await planarFace(on: source, normal: -up, offset: 0, with: service)
        let ordinals = try await service.draftWallOrdinals(of: source.scene.solid, neutral: neutral)
        XCTAssertEqual(ordinals.count, 1)
        let ordinal = try XCTUnwrap(ordinals.first)
        let wall = try XCTUnwrap(source.scene.mesh.faceReferences[ordinal])
        XCTAssertFalse(source.scene.mesh.planarFaceKeys.contains(ordinal))

        for angle in [0, Double.pi / 4, -Double.pi / 4, Double.infinity] {
            XCTAssertThrowsError(try DraftParameters(angle: angle)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.amount])
            }
        }
        let angle = Double.pi / 36
        let invalid: [(walls: [String], angle: Double)] = [([bottom], angle), ([wall, wall], angle), ([wall], .pi / 7)]
        for input in invalid {
            do {
                _ = try await service.draft(source.scene.solid, neutral: neutral, walls: input.walls, angle: input.angle, id: CADID())
                XCTFail("Expected the invalid draft to fail.")
            } catch let error as GeometryFailure {
                XCTAssertFalse(error.message.isEmpty)
            }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }

        let draft = Feature(.draft(try DraftParameters(angle: angle)),
                            inputs: [.target(source.version), .face(source.version, neutral), .face(source.version, wall)])
        try await append(draft, to: history)
        XCTAssertEqual(history.current.active, [source.id: BodyVersion(source.id, draft.id)])
        let tapered = try XCTUnwrap(history.current.bodies.first)
        let farRadius = radius - height * tan(angle)
        let frustumVolume = .pi * height / 3 * (radius * radius + radius * farRadius + farRadius * farRadius)
        XCTAssertEqual(tapered.scene.properties.solidCount, 1)
        XCTAssertEqual(tapered.scene.properties.volume, frustumVolume, accuracy: 1e-6)
        let base = try await planarFace(on: tapered, normal: up, offset: height, with: service)
        let end = try await planarFace(on: tapered, normal: -up, offset: 0, with: service)
        let (baseArea, _) = try await service.measure(tapered.scene.solid, key: base, kind: .area)
        let (endArea, _) = try await service.measure(tapered.scene.solid, key: end, kind: .area)
        XCTAssertEqual(base, neutral)
        XCTAssertEqual(baseArea, .pi * radius * radius, accuracy: 1e-7)
        XCTAssertEqual(endArea, .pi * farRadius * farRadius, accuracy: 1e-7)

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        defer { document.cancelOperations() }
        await document.openCopy(PartPackage(manifest: baseline)).value
        document.selectBody(source.id)
        document.beginCommand(.draft)
        document.toggleModelPlaneFacePicking()
        document.select(.init(kind: .face, version: source.version, key: neutral),
                        additive: false, generation: document.viewportGeneration)
        for _ in 0..<300 where document.command?.draftNeutral == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(document.command?.draftWallChoices, [wall])
        document.toggleDraftWallPicking()
        document.select(.init(kind: .face, version: source.version, key: wall),
                        additive: false, generation: document.viewportGeneration)
        document.toggleDraftWallPicking()
        document.changeCommand { $0.amount = "5" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid taper.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, frustumVolume, accuracy: 1e-6)

        document.toggleDraftWallPicking()
        document.toggleDraftWall(wall)
        XCTAssertEqual(document.command?.draftWalls, [])
        XCTAssertNil(document.preview)
        document.cancelCommand()
        await waitForWorker(document)
        XCTAssertEqual(document.command?.draftWalls, [wall])
        XCTAssertTrue(document.canApplyPreview)
        document.changeCommand { $0.amount = "25" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, frustumVolume, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
    }

    @MainActor
    func testSplitRetainsBothEditableBodiesAndTheirCapReferencesAfterReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let source = ImportedPart(bodyId: CADID(), partKey: "Stock", payload: CADID(), rgba: [0.2, 0.4, 0.8, 1])
        let solid = try await service.box(width: 60, depth: 40, height: 8)
        let payload = try await service.encodeBRep(solid)
        let provenance = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Stock.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, provenance)])
        let seed = BodyVersion(source.bodyId, imported.id)
        let original = BodyRecord(id: source.bodyId, name: "Stock")
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("parting_line", unit: .mm))
        let split = Feature(.bodySplit(try .init(offset: 25)), inputs: [.target(seed), .datum(.yz)],
                            expressions: [expression])
        func offset(_ value: Int) throws -> DocumentParameter {
            .init(name: "parting_line", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.features = [imported]
        setup.manifest.bodies = [original]
        setup.manifest.payloads = [PayloadRecord(path: source.payloadPath, bytes: payload)]
        setup.manifest.setParameters(try [offset(25)])
        setup.geometry[source.payloadPath] = payload
        try history.commit(try await history.prepare(setup, editing: imported.id))
        try await append(split, to: history)

        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == seed.bodyId })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.id != seed.bodyId })
        let active = [negative.id: negative.version, positive.id: positive.version]
        XCTAssertEqual(negative.version, BodyVersion(seed.bodyId, split.id))
        XCTAssertEqual(positive.version.featureId, split.id)
        XCTAssertEqual(history.current.active, active)
        XCTAssertEqual(negative.rgba, source.rgba)
        XCTAssertEqual(positive.rgba, source.rgba)
        XCTAssertEqual(negative.scene.properties.solidCount, 1)
        XCTAssertEqual(positive.scene.properties.solidCount, 1)
        XCTAssertEqual(negative.scene.properties.volume, 8_000, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.volume, 11_200, accuracy: 1e-8)
        XCTAssertEqual(negative.scene.properties.maximum.x, 25, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.minimum.x, 25, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.active, [seed.bodyId: seed])
        history.redo()
        XCTAssertEqual(history.current.active, active)

        var caps: [Feature] = []
        for (body, outward) in [(negative, 1.0), (positive, -1.0)] {
            let mesh = body.scene.mesh
            for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
                let frame = try await service.frame(of: key, on: body.scene.solid)
                guard frame.normal.x * outward > 0.99, abs(frame.origin.x - 25) < 1e-8 else { continue }
                let draft = try rectangle(Point2(1, 1), Point2(2, 2))
                let cap = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.face(body.version, key)])
                try await append(cap, to: history)
                caps.append(cap)
                break
            }
        }
        XCTAssertEqual(caps.count, 2)

        let namedPositive = BodyRecord(id: positive.id, name: "Positive half", visible: false)
        var edit = history.current.package
        let copyIndex = try XCTUnwrap(edit.manifest.bodies.firstIndex { $0.id == positive.id })
        edit.manifest.bodies[copyIndex] = namedPositive
        edit.manifest.setParameters(try [offset(35)])
        let candidate = try await history.prepare(edit)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)

        let file = try folder().appendingPathComponent("Split Stock.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active, active)
        XCTAssertEqual(reopened.visibleBodies.map(\.id), [original.id])
        XCTAssertTrue(reopened.package.manifest.bodies.contains(original))
        XCTAssertTrue(reopened.package.manifest.bodies.contains(namedPositive))
        let rebuiltNegative = try XCTUnwrap(reopened.versions[negative.version])
        let rebuiltPositive = try XCTUnwrap(reopened.versions[positive.version])
        XCTAssertEqual(rebuiltNegative.rgba, source.rgba)
        XCTAssertEqual(rebuiltPositive.rgba, source.rgba)
        XCTAssertEqual(rebuiltNegative.scene.properties.volume, 11_200, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.volume, 8_000, accuracy: 1e-8)
        for cap in caps {
            XCTAssertEqual(reopened.states[cap.id], .valid)
            let frame = try XCTUnwrap(reopened.sketches[cap.id]?.frame)
            XCTAssertEqual(frame.origin.x, 35, accuracy: 1e-8)
        }
        let record = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == split.id })
        XCTAssertEqual(record.expressions, [expression])
        XCTAssertEqual(Set(record.outputs.map(\.bodyId)), Set([negative.id, positive.id]))
        XCTAssertEqual(record.outputs.first { $0.bodyId == negative.id }?.disposition, .update)
        XCTAssertEqual(record.outputs.first { $0.bodyId == positive.id }?.disposition, .create)
    }

    @MainActor
    func testSplitFaceFollowsUpstreamRotationAndKeepsTheSupportBodyActive() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(40, 30)))),
                              inputs: [.datum(.xy)])
        let supportProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(4, 4)))),
                                     inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 3)), inputs: [.profile(profile.id)])
        let support = Feature(.extrude(.init(distance: 3)), inputs: [.profile(supportProfile.id)])
        for feature in [profile, stock, supportProfile, support] { try await append(feature, to: history) }
        let source = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let planeStock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == support.id })
        let move = Feature(.transform(.init(translation: SIMD3(15, 0, 0))), inputs: [.target(planeStock.version)])
        try await append(move, to: history)
        let planeBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == move.id })
        var faceKey: String?
        for key in planeBody.scene.mesh.faceReferences.values {
            let face = try await service.plane(ofFace: key, on: planeBody.scene.solid)
            if face.normal.x > 0.99 { faceKey = key; break }
        }
        let key = try XCTUnwrap(faceKey)
        let split = Feature(.bodySplit(try .init(offset: 3)), inputs: [.target(source.version), .face(planeBody.version, key)])
        try await append(split, to: history)
        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == source.id })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == split.id && $0.id != source.id })
        XCTAssertEqual(negative.scene.properties.maximum.x, 22, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.minimum.x, 22, accuracy: 1e-8)

        var edit = history.current.package
        let moveIndex = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == move.id })
        edit.manifest.features[moveIndex].parameters = .transform(.init(rotation: SIMD3(0, 0, .pi / 2),
                                                                       translation: SIMD3(15, 0, 0)))
        let candidate = try await history.prepare(edit, editing: move.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)

        XCTAssertEqual(history.current.active, [negative.id: negative.version, positive.id: positive.version,
                                                planeBody.id: planeBody.version])
        let rebuiltNegative = try XCTUnwrap(history.current.versions[negative.version])
        let rebuiltPositive = try XCTUnwrap(history.current.versions[positive.version])
        XCTAssertEqual(rebuiltNegative.scene.properties.maximum.y, 7, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.minimum.y, 7, accuracy: 1e-8)
        XCTAssertEqual(rebuiltNegative.scene.properties.volume, 840, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.volume, 2_760, accuracy: 1e-8)
    }

    @MainActor
    func testSplitMissTangentAndDisconnectedSideLeaveTheOriginalRevisionIntact() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let outline = [Point2.zero, Point2(10, 0), Point2(10, 10), Point2(7, 10), Point2(7, 3),
                       Point2(3, 3), Point2(3, 10), Point2(0, 10)]
        let draft = SketchDraft(entities: outline.indices.map { index in
            SketchEntity(.line(outline[index], outline[(index + 1) % outline.count]))
        })
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 2)), inputs: [.profile(sketch.id)]), to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let baseline = history.current.package.manifest
        let invalid: [(DatumPlane, Double, GeometryFailure.Kind)] = [(.yz, 11, .noMaterialEffect),
                                                                   (.yz, 10, .noMaterialEffect),
                                                                   (.xz, -5, .multipleResults)]
        for (plane, offset, expected) in invalid {
            let split = Feature(.bodySplit(try .init(offset: offset)), inputs: [.target(source.version), .datum(plane)])
            do {
                try await append(split, to: history)
                XCTFail("Expected the split at \(offset) mm on the \(plane.rawValue) datum to fail.")
            } catch let error as GeometryFailure {
                XCTAssertEqual(error.kind, expected)
                XCTAssertEqual(error.fields, [.amount])
            }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertEqual(history.current.active, [source.id: source.version])
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }

        let valid = Feature(.bodySplit(try .init(offset: -1)), inputs: [.target(source.version), .datum(.xz)])
        try await append(valid, to: history)
        XCTAssertEqual(history.current.package.manifest.revision, baseline.revision + 1)
        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == source.id })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.id != source.id })
        XCTAssertEqual(negative.scene.properties.minimum.y, 1, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.maximum.y, 1, accuracy: 1e-8)
        XCTAssertEqual(negative.scene.properties.volume + positive.scene.properties.volume,
                       source.scene.properties.volume, accuracy: 1e-8)
    }

    @MainActor
    func testSplitCommandResumesFacePreviewAndAppliesOnlyAValidOffset() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)]), to: history)
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let source = try XCTUnwrap(document.part.bodies.first)
        let baseline = document.part.package.manifest
        document.selectBody(source.id)
        document.beginCommand(.bodySplit)
        let defaultDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(defaultDraft.solidPlaneDatum, .yz)
        XCTAssertEqual(defaultDraft.target, source.version)
        XCTAssertEqual(try defaultDraft.dimensionValue(.amount, unit: document.unit), 30, accuracy: 1e-8)

        document.setModelPlaneDatum(.xz)
        XCTAssertTrue(document.canCenterSplitPlane)
        document.centerSplitPlane()
        let centered = try XCTUnwrap(document.command)
        XCTAssertEqual(centered.solidPlaneDatum, .xz)
        XCTAssertEqual(try centered.dimensionValue(.amount, unit: document.unit), -20, accuracy: 1e-8)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let centeredNegative = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertEqual(centeredNegative.scene.properties.minimum.y, 20, accuracy: 1e-8)
        XCTAssertEqual(centeredNegative.scene.properties.volume, 9_600, accuracy: 1e-8)

        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        document.previewCommand()
        document.changeCommand(livePreview: true) {
            $0.amount = "-20 mm"
            $0.dimensionWasTyped(.amount)
        }
        XCTAssertTrue(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.previewViewportBodies.isEmpty)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [source.version])
        let mesh = source.scene.mesh
        var supportKey: String?
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let face = try await service.plane(ofFace: key, on: source.scene.solid)
            if face.normal.x > 0.99 { supportKey = key; break }
        }
        let key = try XCTUnwrap(supportKey)
        document.select(.init(kind: .face, version: source.version, key: key), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingModelPlaneFace)
        XCTAssertFalse(document.canCenterSplitPlane)
        let plane = FeatureInput.face(source.version, mesh.preferredFaceReference(key))
        XCTAssertEqual(document.command?.solidPlane, plane)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let accepted = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertEqual(accepted.scene.properties.maximum.x, 40, accuracy: 1e-8)
        XCTAssertEqual(document.removedBodyCount, 0)

        document.changeCommand {
            $0.amount = "0 mm"
            $0.dimensionWasTyped(.amount)
        }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let retained = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertTrue(retained.scene.solid === accepted.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.changeCommand {
            $0.amount = "-35 mm"
            $0.dimensionWasTyped(.amount)
        }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integersIn: 0..<2))
        document.applyPreview()
        XCTAssertNil(document.command)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(source.version), plane])
        let active = document.part.active
        XCTAssertEqual(Set(document.inspectedBodies.map(\.version)), Set(active.values))
        let appliedNegative = try XCTUnwrap(document.part.bodies.first { $0.id == source.id })
        XCTAssertEqual(appliedNegative.scene.properties.maximum.x, 25, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.part.active, [source.id: source.version])
        document.redo()
        XCTAssertEqual(document.part.active, active)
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

    @MainActor
    func testDistanceAngleChamferKeepsTheBevelAngleThroughDihedralEdits() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let depth = 20.0
        let distance = 3.0
        func outline(run: Double) -> [Curve] {
            let points = [Point2.zero, Point2(8 + run, 0), Point2(8, 8), Point2(0, 8), .zero]
            return zip(points, points.dropFirst()).map { .line($0, $1) }
        }
        var draft = SketchDraft(entities: outline(run: 4).map { SketchEntity($0) })
        let frame = SketchFrame(.xz)
        let sketch = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xz)])
        let extrusion = Feature(.extrude(.init(distance: depth)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), with: service)
        let mesh = stock.scene.mesh
        let boundary = try XCTUnwrap(mesh.edges.first { edge in
            !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.x - 8) < 1e-8 && abs($0.z - 8) < 1e-8
            }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[boundary.key])
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top), .edge(stock.version, key)]
        let formula = try ParameterFormula("bevel_angle", unit: .mm)
        let expressions = [FeatureExpression(field: .chamferAngle, formula: formula)]
        let feature = Feature(.distanceAngleChamfer(try .init(distance: distance, angle: .pi / 6)),
                              inputs: inputs, expressions: expressions)
        let version = BodyVersion(stock.id, feature.id)

        func angleParameter(_ degrees: Int) throws -> DocumentParameter {
            try .init(name: "bevel_angle", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
        }
        func check(_ part: PartEvaluation, run: Double, angle: Double) async throws {
            // The wedge wall moves outward by run/8 for each millimeter of drop.
            // The run of the bevel is consequently distance + drop * run/8.
            let drop = distance * tan(angle) / (1 - run / 8 * tan(angle))
            let body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(part.states[feature.id], .valid)
            XCTAssertEqual(body.id, stock.id)
            XCTAssertEqual(body.scene.properties.volume,
                           (8 + run / 2) * 8 * depth - distance * drop * depth / 2, accuracy: 1e-7)
            let placements = body.scene.mesh.corners.map(body.scene.mesh.worldPoint)
            for y in [-depth, 0.0] {
                let topPoint = SIMD3(8 - distance, y, 8)
                let sidePoint = SIMD3(8 + drop * run / 8, y, 8 - drop)
                XCTAssertTrue(placements.contains { simd_distance($0, topPoint) < 1e-8 })
                XCTAssertTrue(placements.contains { simd_distance($0, sidePoint) < 1e-8 })
            }
            let normal = SIMD3(sin(angle), 0, cos(angle))
            _ = try await planarFace(on: body, normal: normal, with: service)
            let saved = try XCTUnwrap(part.package.manifest.features.last)
            XCTAssertEqual(saved.inputs, inputs)
            XCTAssertEqual(saved.expressions, expressions)
            guard case .distanceAngleChamfer(let parameters) = saved.parameters else {
                return XCTFail("Expected a distance-and-angle chamfer.")
            }
            XCTAssertEqual(parameters.angle, angle, accuracy: 1e-10)
        }

        var package = history.current.package
        package.manifest.setParameters([try angleParameter(30)])
        package.manifest.features.append(feature)
        try history.commit(try await history.prepare(package, editing: feature.id))
        try await check(history.current, run: 4, angle: .pi / 6)

        var edited = history.current.package
        edited.manifest.setParameters([try angleParameter(45)])
        try history.commit(try await history.prepare(edited))
        try await check(history.current, run: 4, angle: .pi / 4)

        for (index, curve) in outline(run: 0).enumerated() { draft.entities[index].curve = curve }
        var squared = history.current.package
        squared.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft))
        let changed = try await history.prepare(squared, editing: sketch.id)
        XCTAssertTrue(changed.downstreamProblems.isEmpty)
        try history.commit(changed)
        try await check(history.current, run: 0, angle: .pi / 4)
        history.undo()
        try await check(history.current, run: 4, angle: .pi / 4)
        history.redo()
        let file = try folder().appendingPathComponent("Distance Angle Chamfer.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try await check(try await history.prepareOpen(NativePackage.open(file)), run: 0, angle: .pi / 4)

        let saved = try XCTUnwrap(history.current.package.manifest.features.last)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        var values = try XCTUnwrap(wire["parameters"] as? [String: Any])
        values["otherDistance"] = 1
        wire["parameters"] = values
        let malformed = try JSONSerialization.data(withJSONObject: wire)
        XCTAssertThrowsError(try JSONDecoder().decode(Feature.self, from: malformed))
    }

    @MainActor
    func testTwoDistanceChamferResolvesItsReferenceSideAndReplaysNamedSetbacks() async throws {
        let geometry = self.geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 12)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), with: geometry)
        let front = try await planarFace(on: stock, normal: SIMD3(0, -1, 0), with: geometry)
        let bottom = try await planarFace(on: stock, normal: SIMD3(0, 0, -1), with: geometry)
        let mesh = stock.scene.mesh
        func topEdge(at y: Double) throws -> String {
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                    abs($0.y - y) < 1e-8 && abs($0.z - 8) < 1e-8
                }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let edge = try topEdge(at: 0)
        let backEdge = try topEdge(at: 12)
        let single = try await geometry.chamferReferenceFaces(on: stock.scene.solid, edges: [edge])
        XCTAssertEqual(Set(single.compactMap { mesh.faceReferences[$0] }), [top, front])
        let common = try await geometry.chamferReferenceFaces(on: stock.scene.solid, edges: [edge, backEdge])
        XCTAssertEqual(common.compactMap { mesh.faceReferences[$0] }, [top])

        do {
            _ = try await geometry.chamfer(stock.scene.solid, edges: [edge], referenceFace: bottom,
                                           distance: 3, otherDistance: 1)
            XCTFail("A face that does not touch the selected edge must be rejected.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.support])
        }

        func check(_ body: EvaluatedBody, topDistance: Double, frontDistance: Double) {
            let mesh = body.scene.mesh
            let points = mesh.corners.map(mesh.worldPoint)
            for x in [0.0, 20] {
                let alongTop = SIMD3(x, topDistance, 8)
                let alongFront = SIMD3(x, 0, 8 - frontDistance)
                XCTAssertTrue(points.contains { simd_distance($0, alongTop) < 1e-8 })
                XCTAssertTrue(points.contains { simd_distance($0, alongFront) < 1e-8 })
            }
            XCTAssertEqual(body.scene.properties.volume, 1920 - 10 * topDistance * frontDistance, accuracy: 1e-8)
            XCTAssertEqual(body.id, stock.id)
        }

        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top), .edge(stock.version, edge)]
        let expressions = [
            FeatureExpression(field: .amount, formula: try ParameterFormula("top_setback", unit: .mm)),
            FeatureExpression(field: .otherChamferDistance, formula: try ParameterFormula("side_setback", unit: .mm))
        ]
        let bevel = Feature(.twoDistanceChamfer(try .init(distance: 3, otherDistance: 1)),
                            inputs: inputs, expressions: expressions)
        let version = BodyVersion(stock.id, bevel.id)
        func parameters(side: Int) throws -> [DocumentParameter] {
            [try .init(name: "top_setback", kind: .length, formula: .init("3 mm", unit: .mm)),
             try .init(name: "side_setback", kind: .length, formula: .init("\(side) mm", unit: .mm))]
        }
        var package = history.current.package
        package.manifest.setParameters(try parameters(side: 1))
        package.manifest.features.append(bevel)
        try history.commit(try await history.prepare(package, editing: bevel.id))
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 1)

        var reversed = history.current.package
        let index = try XCTUnwrap(reversed.manifest.features.firstIndex { $0.id == bevel.id })
        reversed.manifest.features[index].inputs[1] = .face(stock.version, front)
        let proposed = try await history.prepare(reversed, editing: bevel.id)
        check(try XCTUnwrap(proposed.result.versions[version]), topDistance: 1, frontDistance: 3)

        var unchecked = history.current.package
        unchecked.manifest.features[index].inputs[1] = .face(stock.version, bottom)
        let blocked = try await history.prepare(unchecked)
        XCTAssertEqual(blocked.result.states[bevel.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.blockedInput(for: bevel.id)?.fields, [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: bevel.id)?.featureID, stock.version.featureId)

        var edited = history.current.package
        edited.manifest.setParameters(try parameters(side: 2))
        try history.commit(try await history.prepare(edited))
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 2)
        history.undo()
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 1)
        history.redo()
        let file = try folder().appendingPathComponent("Two Distance Chamfer.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        check(try XCTUnwrap(reopened.versions[version]), topDistance: 3, frontDistance: 2)
        let record = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(record.inputs, inputs)
        XCTAssertEqual(record.expressions, expressions)
        XCTAssertTrue(record.requiresExplicitTangentEdges)
        XCTAssertEqual(record.parameters, .twoDistanceChamfer(try .init(distance: 3, otherDistance: 2)))
    }

    @MainActor
    func testVariableFilletKeepsItsOrientedRadiiThroughPreviewAndReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 16)), inputs: [.profile(outline.id)])

        func radius(_ name: String, _ value: Int) throws -> DocumentParameter {
            try .init(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        var package = history.current.package
        package.manifest.features = [outline, extrusion]
        package.manifest.setParameters([try radius("fillet_start", 2), try radius("fillet_end", 6)])
        try history.commit(try await history.prepare(package, editing: extrusion.id))
        let stock = try XCTUnwrap(history.current.bodies.first)
        let mesh = stock.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.y) < 1e-8 && abs($0.z - 16) < 1e-8
            }
        })
        let edgeKey = try XCTUnwrap(mesh.edgeReferences[edge.key])
        let endpoints = try await service.variableFilletEndpoints(on: stock.scene.solid, edge: edgeKey)
        let ordered = [endpoints.start, endpoints.end].sorted { $0.point.x < $1.point.x }
        let left = ordered[0], right = ordered[1]
        XCTAssertEqual(simd_distance(left.point, SIMD3(0, 0, 16)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(right.point, SIMD3(60, 0, 16)), 0, accuracy: 1e-8)
        XCTAssertNotEqual(left.key, right.key)
        let bottom = try await planarFace(on: stock, normal: SIMD3(0, 0, -1), with: service)

        // A perpendicular section loses the same square-minus-quarter-circle area at each local radius.
        func check(_ body: EvaluatedBody, height: Double, leftRadius: Double, rightRadius: Double) async throws {
            let properties = body.scene.properties
            let areaFactor = 1 - Double.pi / 4
            let radiusIntegral = 20 * (leftRadius * leftRadius + leftRadius * rightRadius + rightRadius * rightRadius)
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, 60 * 40 * height - areaFactor * radiusIntegral, accuracy: 1e-3)
            XCTAssertEqual(simd_distance(properties.minimum, .zero), 0, accuracy: 2e-7)
            XCTAssertEqual(simd_distance(properties.maximum, SIMD3(60, 40, height)), 0, accuracy: 2e-7)
            let solid = body.scene.solid
            let leftCap = try await planarFace(on: body, normal: SIMD3(-1, 0, 0), offset: 0, with: service)
            let rightCap = try await planarFace(on: body, normal: SIMD3(1, 0, 0), offset: 60, with: service)
            let (leftArea, _) = try await service.measure(solid, key: leftCap, kind: .area)
            let (rightArea, _) = try await service.measure(solid, key: rightCap, kind: .area)
            XCTAssertEqual(leftArea, 40 * height - areaFactor * leftRadius * leftRadius, accuracy: 1e-4)
            XCTAssertEqual(rightArea, 40 * height - areaFactor * rightRadius * rightRadius, accuracy: 1e-4)
            let quarterRadius = 0.75 * leftRadius + 0.25 * rightRadius
            let quarter = try await service.section(of: solid, origin: SIMD3(15, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(quarter).area, 40 * height - areaFactor * quarterRadius * quarterRadius, accuracy: 1e-4)
        }

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.selectCommandEdge(edgeKey, toggling: false)
        document.setVariableFillet(true)
        for _ in 0..<200 where document.variableFilletContour?.edgeCount != 1 || document.command?.filletStartVertex == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(document.variableFilletContour?.edgeCount, 1)
        if document.command?.filletStartVertex != left.key { document.swapVariableFilletEnds() }
        XCTAssertEqual(document.command?.filletStartVertex, left.key)
        XCTAssertEqual(document.command?.filletEndVertex, right.key)
        document.changeCommand {
            $0.amount = "fillet_start"
            $0.filletEndRadius = "fillet_end"
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let initial = try XCTUnwrap(document.previewBodies.first)
        try await check(initial, height: 16, leftRadius: 2, rightRadius: 6)

        document.swapVariableFilletEnds()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let reversed = try XCTUnwrap(document.previewBodies.first)
        try await check(reversed, height: 16, leftRadius: 6, rightRadius: 2)
        document.changeCommand { $0.filletEndRadius = "-1 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.filletEndRadius])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === reversed.scene.solid)
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        document.changeCommand { $0.filletEndRadius = "fillet_end" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let feature = try XCTUnwrap(document.selectedRecord)
        let version = BodyVersion(stock.id, feature.id)
        let inputs: [FeatureInput] = [.target(stock.version), .edge(stock.version, edgeKey)]
        XCTAssertEqual(feature.inputs, inputs)
        XCTAssertEqual(feature.expressions.map(\.field), [.amount, .filletEndRadius])
        XCTAssertEqual(feature.parameters, .variableFillet(try .init(startRadius: 2, endRadius: 6,
                                                                      startVertexKey: right.key, endVertexKey: left.key)))
        history.open(try await history.prepareOpen(document.part.package))
        let applied = try XCTUnwrap(history.current.versions[version])
        let retainedBottom = try await planarFace(on: applied, normal: SIMD3(0, 0, -1), with: service)
        let surviving = try await service.survivingFaceKeys([bottom], through: [applied.scene.solid])
        XCTAssertEqual(surviving, [retainedBottom])

        var edited = history.current.package
        edited.manifest.setParameters([try radius("fillet_start", 3), try radius("fillet_end", 5)])
        try edited.manifest.renameParameter("fillet_end", to: "outside_radius")
        let stockIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == extrusion.id })
        edited.manifest.features[stockIndex].parameters = .extrude(.init(distance: 18))
        let updated = try await history.prepare(edited, editing: extrusion.id)
        XCTAssertTrue(updated.downstreamProblems.isEmpty, updated.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(updated)
        let updatedBody = try XCTUnwrap(history.current.versions[version])
        try await check(updatedBody, height: 18, leftRadius: 5, rightRadius: 3)
        let updatedBottom = try await planarFace(on: updatedBody, normal: SIMD3(0, 0, -1), with: service)
        XCTAssertEqual(updatedBottom, retainedBottom)

        history.undo()
        try await check(try XCTUnwrap(history.current.versions[version]), height: 16, leftRadius: 6, rightRadius: 2)
        history.redo()
        let file = try folder().appendingPathComponent("Variable Radius Fillet.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active, [stock.id: version])
        let reopenedBody = try XCTUnwrap(reopened.versions[version])
        try await check(reopenedBody, height: 18, leftRadius: 5, rightRadius: 3)
        let reopenedBottom = try await planarFace(on: reopenedBody, normal: SIMD3(0, 0, -1), with: service)
        XCTAssertEqual(reopenedBottom, retainedBottom)
        let saved = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(saved.inputs, inputs)
        XCTAssertEqual(saved.expressions.map(\.formula.text), ["fillet_start", "outside_radius"])
        XCTAssertEqual(saved.parameters, .variableFillet(try .init(startRadius: 3, endRadius: 5,
                                                                    startVertexKey: right.key, endVertexKey: left.key)))

        var broken = reopened.package
        let currentStock = try XCTUnwrap(reopened.versions[stock.version])
        let otherVertex = try XCTUnwrap(currentStock.scene.mesh.vertexReferences.first { ordinal, _ in
            let point = currentStock.scene.mesh.worldPoint(currentStock.scene.mesh.corners[Int(ordinal) - 1])
            return abs(point.z) < 1e-8
        })
        let featureIndex = try XCTUnwrap(broken.manifest.features.firstIndex { $0.id == feature.id })
        broken.manifest.features[featureIndex].parameters = .variableFillet(try .init(startRadius: 3, endRadius: 5,
                                                                                     startVertexKey: right.key,
                                                                                     endVertexKey: otherVertex.value))
        let blocked = try await history.prepare(broken)
        XCTAssertEqual(blocked.result.states[feature.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.blockedInput(for: feature.id)?.fields, [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: feature.id)?.featureID, extrusion.id)
    }

    @MainActor
    func testVariableFilletTapersAcrossAnOpenTangentChain() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let outline = SketchDraft(entities: [
            SketchEntity(.line(.zero, Point2(50, 0))),
            SketchEntity(.arc(center: Point2(50, 10), radius: 10, startAngle: -.pi / 2, sweep: .pi / 2)),
            SketchEntity(.line(Point2(60, 10), Point2(60, 40))),
            SketchEntity(.line(Point2(60, 40), Point2(0, 40))),
            SketchEntity(.line(Point2(0, 40), .zero))
        ])
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: outline)), inputs: [.datum(.xy)])
        let thickness = FeatureExpression(field: .amount, formula: try .init("stock_thickness", unit: .mm))
        let extrusion = Feature(.extrude(.init(distance: 16)), inputs: [.profile(profile.id)], expressions: [thickness])
        func parameters(height: Int, start: Int, end: Int) throws -> [DocumentParameter] {
            try [("stock_thickness", height), ("lip_start", start), ("lip_end", end)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        var package = history.current.package
        package.manifest.features = [profile, extrusion]
        package.manifest.setParameters(try parameters(height: 16, start: 2, end: 5))
        try history.commit(try await history.prepare(package, editing: extrusion.id))
        let stock = try XCTUnwrap(history.current.bodies.first)
        let mesh = stock.scene.mesh
        let topEdges = mesh.edges.filter { edge in
            !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy { abs($0.z - 16) < 1e-8 }
        }
        let arc = try XCTUnwrap(topEdges.first(where: \.isCircular))
        let line = try XCTUnwrap(topEdges.first { edge in
            edge.isStraight && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy { abs($0.y) < 1e-8 }
        })
        let arcKey = try XCTUnwrap(mesh.edgeReferences[arc.key])
        let lineKey = try XCTUnwrap(mesh.edgeReferences[line.key])
        let arcContour = try await service.variableFilletContour(on: stock.scene.solid, edge: arcKey)
        let lineContour = try await service.variableFilletContour(on: stock.scene.solid, edge: lineKey)
        XCTAssertEqual(arcContour.edgeCount, 3)
        XCTAssertEqual(lineContour.edgeCount, 3)
        let endpoints = [arcContour.start, arcContour.end].sorted { $0.point.x < $1.point.x }
        let start = endpoints[0], end = endpoints[1]
        XCTAssertEqual([lineContour.start, lineContour.end].sorted { $0.point.x < $1.point.x }, endpoints)
        XCTAssertEqual(simd_distance(start.point, SIMD3(0, 0, 16)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(end.point, SIMD3(60, 40, 16)), 0, accuracy: 1e-8)

        // A section normal to the lip loses a square minus a quarter circle at the local radius.
        let areaFactor = 1 - Double.pi / 4
        let arcLength = 5 * Double.pi
        let chainLength = 80 + arcLength
        let sections: [(origin: SIMD3<Double>, normal: SIMD3<Double>, width: Double, distance: Double)] = [
            (SIMD3(25, 0, 0), SIMD3(1, 0, 0), 40, 25),
            (SIMD3(50, 10, 0), simd_normalize(SIMD3<Double>(1, 1, 0)), 30 * sqrt(2.0) + 10, 50 + arcLength / 2),
            (SIMD3(0, 25, 0), SIMD3(0, 1, 0), 60, 65 + arcLength)
        ]
        func check(_ body: EvaluatedBody, height: Double, first: Double, last: Double) async throws {
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(simd_distance(body.scene.properties.minimum, .zero), 0, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(body.scene.properties.maximum, SIMD3(60, 40, height)), 0, accuracy: 1e-6)
            for section in sections {
                let profile = try await service.section(of: body.scene.solid, origin: section.origin, normal: section.normal)
                let radius = first + (last - first) * section.distance / chainLength
                XCTAssertEqual(try XCTUnwrap(profile).area, section.width * height - areaFactor * radius * radius, accuracy: 0.002)
            }
            for (normal, offset, width, radius) in [
                (SIMD3<Double>(-1, 0, 0), 0.0, 40.0, first), (SIMD3<Double>(0, 1, 0), 40.0, 60.0, last)
            ] {
                let cap = try await planarFace(on: body, normal: normal, offset: offset, with: service)
                let (area, _) = try await service.measure(body.scene.solid, key: cap, kind: .area)
                XCTAssertEqual(area, width * height - areaFactor * radius * radius, accuracy: 0.001)
            }
        }

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.setVariableFillet(true)
        document.selectCommandEdge(arcKey, toggling: false)
        for _ in 0..<200 where document.orientedVariableFilletEndpoints == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        if document.command?.filletStartVertex != start.key { document.swapVariableFilletEnds() }
        for seed in [lineKey, arcKey] {
            document.selectCommandEdge(seed, toggling: false)
            for _ in 0..<200 where document.orientedVariableFilletEndpoints == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(document.orientedVariableFilletEndpoints?.start.key, start.key)
            XCTAssertEqual(document.orientedVariableFilletEndpoints?.end.key, end.key)
        }
        document.changeCommand {
            $0.amount = "lip_start"
            $0.filletEndRadius = "lip_end"
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let fillet = try XCTUnwrap(document.selectedRecord)
        let expressions = [
            FeatureExpression(field: .amount, formula: try .init("lip_start", unit: .mm)),
            FeatureExpression(field: .filletEndRadius, formula: try .init("lip_end", unit: .mm))
        ]
        let inputs: [FeatureInput] = [.target(stock.version), .edge(stock.version, arcKey)]
        XCTAssertEqual(fillet.inputs, inputs)
        XCTAssertEqual(fillet.expressions, expressions)
        history.open(try await history.prepareOpen(document.part.package))
        let version = BodyVersion(stock.id, fillet.id)
        let result = try XCTUnwrap(history.current.versions[version])
        try await check(result, height: 16, first: 2, last: 5)

        var edited = history.current.package
        edited.manifest.setParameters(try parameters(height: 18, start: 3, end: 4))
        let replay = try await history.prepare(edited, editing: extrusion.id)
        XCTAssertTrue(replay.downstreamProblems.isEmpty, replay.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(replay)
        try await check(try XCTUnwrap(history.current.versions[version]), height: 18, first: 3, last: 4)
        history.undo()
        XCTAssertTrue(history.current.versions[version]?.scene.solid === result.scene.solid)
        history.redo()
        let file = try folder().appendingPathComponent("Variable Lip.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.active, [stock.id: version])
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, inputs)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, expressions)
        try await check(try XCTUnwrap(reopened.versions[version]), height: 18, first: 3, last: 4)

        let disk = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 10))])
        let cylinder = try await service.extrude(disk, frame: SketchFrame(.xy), distance: 16)[0].solid
        let cylinderMesh = try await service.scene(for: cylinder).mesh
        let rim = try XCTUnwrap(cylinderMesh.edges.first(where: \.isCircular))
        let rimKey = try XCTUnwrap(cylinderMesh.edgeReferences[rim.key])
        do {
            _ = try await service.variableFilletContour(on: cylinder, edge: rimKey)
            XCTFail("A closed rim has no distinct ends for a variable radius.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .unsupportedTopology)
            XCTAssertEqual(failure.fields, [.edges])
        }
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
    func testRevolveContoursShareAnAxisForStockAndGrooveThroughReplay() async throws {
        let service = geometry
        let evaluator = PartEvaluator(geometry: service)
        let history = PartHistory(evaluator: evaluator)
        let frame = SketchFrame(.xy)
        var draft = SketchDraft()
        let shaft = try draft.rectangle(.zero, Point2(50, 12), dimensioned: true)
        let groove = try draft.rectangle(Point2(20, 9), Point2(25, 14), dimensioned: true)
        let axis = SketchEntity(.line(Point2(-5, 0), Point2(55, 0)), construction: true)
        let guide = SketchEntity(.line(Point2(-2, 17), Point2(52, 17)))
        draft.entities += [axis, guide]
        let width = try XCTUnwrap(draft.constraints.first {
            $0.kind == .length && $0.refs == [SketchRef(groove[0], .entity)]
        })
        func grooveWidth(_ value: String) throws -> DocumentParameter {
            .init(name: "groove_width", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }
        let layout = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], name: "Turning Layout",
                             expressions: [.init(field: .sketchDimension(.scalar(width.id)),
                                                 formula: try ParameterFormula("groove_width", unit: .mm))])
        var initial = history.current.package
        initial.manifest.setParameters(try [grooveWidth("5 mm")])
        initial.manifest.features.append(layout)
        try history.commit(try await history.prepare(initial, editing: layout.id))

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectFeature(layout.id)
        document.beginCommand(.revolve)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertTrue(document.part.bodies.isEmpty)

        document.setUsesSelectedContours(true)
        XCTAssertEqual(document.command?.axis, axis.id)
        XCTAssertEqual(Set(document.profileContourOptions.map { Set($0.entities) }), Set([Set(shaft), Set(groove)]))
        document.toggleProfileContourPicking()
        XCTAssertTrue(document.isPickingProfileContour)
        document.selectSketchPath(.init(profile: layout.id, entity: axis.id, isAxis: true), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.profileCurveIDs, [])
        document.selectSketchPath(.init(profile: layout.id, entity: shaft[1], isAxis: false), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(shaft))
        XCTAssertEqual(document.command?.axis, axis.id)
        document.toggleProfileContourPicking()
        await waitForWorker(document)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 7_200 * .pi, accuracy: 1e-7)
        document.applyPreview()
        let turning = try XCTUnwrap(document.selectedRecord)
        let stock = try XCTUnwrap(document.part.bodies.first)

        document.selectFeature(layout.id)
        document.beginCommand(.revolve)
        document.changeCommand {
            $0.mode = .cut
            $0.target = stock.version
        }
        document.setUsesSelectedContours(true)
        let grooveOption = try XCTUnwrap(document.profileContourOptions.first { Set($0.entities) == Set(groove) })
        document.toggleProfileContour(grooveOption.id)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let before = document.part.package.manifest.revision
        let groovePreview = try XCTUnwrap(document.previewBodies.first)
        let initialVolume = 6_885 * Double.pi
        XCTAssertEqual(groovePreview.id, stock.id)
        XCTAssertEqual(groovePreview.scene.properties.volume, initialVolume, accuracy: 1e-7)

        document.changeCommand { $0.axis = CADID() }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.axis])
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, initialVolume, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest.revision, before)
        document.changeCommand { $0.axis = axis.id }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let cut = try XCTUnwrap(document.selectedRecord)
        let cutBody = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(cutBody.id, stock.id)

        history.open(try await history.prepareOpen(document.part.package))
        let end = try await planarFace(on: cutBody, normal: SIMD3(1, 0, 0), offset: 50, with: service)
        let endFrame = try await service.frame(of: end, on: cutBody.scene.solid)
        let witness = Feature(.sketch(.init(frame: endFrame, draft: try rectangle(Point2(2, 2), Point2(3, 3)))),
                              inputs: [.face(cutBody.version, end)])
        try await append(witness, to: history)
        var edited = history.current.package
        edited.manifest.setParameters(try [grooveWidth("7 mm")])
        let update = try await history.prepare(edited, editing: layout.id)
        XCTAssertTrue(update.downstreamProblems.isEmpty, update.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(update)
        let updatedVolume = 6_759 * Double.pi

        func check(_ result: PartEvaluation, expected: Double) async throws {
            XCTAssertEqual(result.active, [stock.id: cutBody.version])
            XCTAssertEqual(result.states[witness.id], .valid)
            let uncut = try XCTUnwrap(result.versions[stock.version])
            XCTAssertEqual(uncut.scene.properties.volume, 7_200 * .pi, accuracy: 1e-7)
            let grooved = try XCTUnwrap(result.versions[cutBody.version])
            XCTAssertEqual(grooved.scene.properties.volume, expected, accuracy: 1e-7)
            XCTAssertEqual(grooved.scene.properties.solidCount, 1)
            let face = try await service.plane(ofFace: end, on: grooved.scene.solid)
            XCTAssertEqual(face.origin.x, 50, accuracy: 1e-8)
        }
        try await check(history.current, expected: updatedVolume)
        history.undo()
        try await check(history.current, expected: initialVolume)
        history.redo()
        try await check(history.current, expected: updatedVolume)

        let file = try folder().appendingPathComponent("Shared Turning Layout.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let saved = try await NativePackage.open(file)
        let reopened = try await evaluator.evaluate(saved)
        try await check(reopened, expected: updatedVolume)
        for (record, ids) in [(turning, shaft), (cut, groove)] {
            let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == record.id })
            guard case .revolve(let parameters) = restored.parameters else { return XCTFail("Expected a revolve.") }
            XCTAssertEqual(restored.inputs.first, .profile(layout.id))
            XCTAssertEqual(parameters.axisEntityId, axis.id)
            XCTAssertEqual(Set(try XCTUnwrap(parameters.profileCurveIDs)), Set(ids))
        }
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

    @MainActor
    func testRectangularRevolvedGroovesReplayNamedPitchAndKeepTheirRimReferences() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(Point2(-30, -20), Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(outline.id)])
        try await append(outline, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        var groove = try rectangle(Point2(-14, 6), Point2(-12, 9))
        let axis = SketchEntity(.line(Point2(-18, 4), Point2(-18, 11)), construction: true)
        groove.entities.append(axis)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xz), draft: groove)), inputs: [.datum(.xz)])
        try await append(profile, to: history)
        func pitch(_ text: String) throws -> DocumentParameter {
            .init(name: "groove_pitch", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters(try [pitch("18 mm")])
        let directory = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openCopy(setup).value
        document.selectFeature(profile.id)
        document.beginCommand(.revolve)
        document.changeCommand {
            $0.axis = axis.id
            $0.mode = .cut
            $0.amount = "360"
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "3"
            $0.patternRows = "1"
            $0.columnSpacing = "groove_pitch"
        }
        document.setCommandBody(stock.version, for: .target)
        let layout = try XCTUnwrap(document.viewportSketchPatternLayout)
        XCTAssertEqual(layout.frame, SketchFrame(.xz))
        XCTAssertEqual(layout.entities.filter(\.construction).map(\.id), [axis.id])
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 120 * .pi, accuracy: 1e-6)
        document.changeCommand { $0.columnSpacing = "0" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        document.changeCommand { $0.columnSpacing = "groove_pitch" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let revolve = try XCTUnwrap(document.selectedRecord)
        let version = BodyVersion(stock.id, revolve.id)
        document.editSelected()
        XCTAssertEqual(document.command?.axis, axis.id)
        XCTAssertEqual(document.command?.columnSpacing, "groove_pitch")
        document.cancelEditing()

        func rimKeys(in result: PartEvaluation, pitch: Double) throws -> [String] {
            XCTAssertEqual(result.active[stock.id], version)
            XCTAssertEqual(result.states[revolve.id], .valid)
            XCTAssertEqual(result.patternCutDiagnostics[revolve.id]?.positionsWithoutMaterial, [])
            let body = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, 19_200 - 120 * .pi, accuracy: 1e-6)
            let mesh = body.scene.mesh
            return try (0..<3).map { position in
                let center = SIMD3(-18 + Double(position) * pitch, 0, 8)
                let rim = try XCTUnwrap(mesh.circularEdges.first {
                    abs($0.radius - 6) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                })
                return try XCTUnwrap(mesh.edgeReferences[rim.key])
            }
        }

        history.open(try await history.prepareOpen(document.part.package))
        let rims = try rimKeys(in: history.current, pitch: 18)
        XCTAssertEqual(Set(rims).count, 3)
        var revised = history.current.package
        revised.manifest.setParameters(try [pitch("16 mm")])
        let edit = try await history.prepare(revised)
        XCTAssertTrue(edit.downstreamProblems.isEmpty)
        try history.commit(edit)
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 16), rims)
        history.undo()
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 18), rims)
        history.redo()
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 16), rims)
        let saved = directory.appendingPathComponent("Revolved Grooves.maccad")
        try await NativePackage.save(history.current.package, to: saved)
        let reopened = try await history.prepareOpen(NativePackage.open(saved))
        XCTAssertEqual(try rimKeys(in: reopened, pitch: 16), rims)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, revolve.expressions)
    }

    @MainActor
    func testRevolvedCircularJoinAndCutRotateTheToolAxisAtEveryPosition() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let history = PartHistory(evaluator: evaluator)
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(-20, -20), Point2(20, 20)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 8, direction: .symmetric)), inputs: [.profile(outline.id)])
        try await append(outline, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        var tool = try rectangle(Point2(14, 0), Point2(22, 2))
        let axis = SketchEntity(.line(Point2(9, 0), Point2(24, 0)), construction: true)
        tool.entities.append(axis)
        let profile = Feature(.sketch(.init(frame: frame, draft: tool)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let clockwise = try CircularCutPattern(count: 3, center: .zero, sweep: -.pi)
        let grid = try RectangularCutPattern(columns: 1, rows: 3, columnSpacing: 0, rowSpacing: 7)
        let radialDirections: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(-1, 0, 0)]
        let cases: [(mode: ExtrudeParameters.Mode, pattern: CutPattern, volumeDelta: Double,
                     rims: [(center: SIMD3<Double>, axis: SIMD3<Double>)])] = [
            (.join, .circular(clockwise), 24 * .pi, radialDirections.map { (22 * $0, $0) }),
            (.cut, .circular(clockwise), -72 * .pi, radialDirections.map { (20 * $0, $0) }),
            (.join, .rectangular(grid), 24 * .pi,
             [0.0, 7.0, 14.0].map { (SIMD3(22, $0, 0), SIMD3(1, 0, 0)) })
        ]
        for (mode, pattern, volumeDelta, expectedRims) in cases {
            let feature = Feature(.revolve(.init(angle: 2 * .pi, mode: mode, axisEntityId: axis.id, pattern: pattern)),
                                  inputs: [.profile(profile.id), .target(stock.version)])
            var package = history.current.package
            package.manifest.features.append(feature)
            let result = try await evaluator.evaluate(package)
            XCTAssertEqual(result.states[feature.id], .valid)
            XCTAssertEqual(result.active[stock.id], BodyVersion(stock.id, feature.id))
            let body = try XCTUnwrap(result.bodies.first)
            XCTAssertEqual(result.bodies.count, 1)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, 12_800 + volumeDelta, accuracy: 1e-6)
            let mesh = body.scene.mesh
            for (center, direction) in expectedRims {
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs($0.radius - 2) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                        && abs(abs(simd_dot($0.normal, direction)) - 1) < 1e-7
                }, "Missing radius-2 rim centered at \(center) with axis \(direction).")
            }
        }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let legacy = RevolveParameters(angle: 2 * .pi, mode: .newBody, axisEntityId: axis.id)
        let legacyData = try encoder.encode(legacy)
        XCTAssertFalse(try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any]).keys.contains("pattern"))
        XCTAssertEqual(try decoder.decode(RevolveParameters.self, from: legacyData), legacy)
        let invalid = RevolveParameters(angle: 2 * .pi, mode: .newBody, axisEntityId: axis.id, pattern: .circular(clockwise))
        XCTAssertThrowsError(try decoder.decode(RevolveParameters.self, from: encoder.encode(invalid)))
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
    func testWallThicknessReadsTheFirstMaterialSpanAtThePickedPoint() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func shell(_ draft: SketchDraft, wall: Double, floor: Double) async throws -> EvaluatedBody {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            let extrude = Feature(.extrude(.init(distance: 16)), inputs: [.profile(sketch.id)])
            try await append(sketch, to: history)
            try await append(extrude, to: history)
            let stock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrude.id })
            let cap = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
            let hollow = Feature(.shell(try .init(thickness: wall, floorThickness: floor)),
                                 inputs: [.target(stock.version), .face(stock.version, cap)])
            try await append(hollow, to: history)
            return try XCTUnwrap(history.current.versions[BodyVersion(stock.id, hollow.id)])
        }

        let enclosure = try await shell(rectangle(.zero, Point2(60, 40)), wall: 2, floor: 4)
        let enclosureSolid = enclosure.scene.solid
        let outside = try await planarFace(on: enclosure, normal: SIMD3(0, -1, 0), offset: 0, with: service)
        let inside = try await planarFace(on: enclosure, normal: SIMD3(0, 1, 0), offset: 2, with: service)
        let floor = try await planarFace(on: enclosure, normal: SIMD3(0, 0, 1), offset: 4, with: service)
        let exteriorPick = SIMD3<Double>(20, 0, 9)
        let interiorPick = SIMD3<Double>(20, 2, 9)

        func check(_ span: (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>),
                   from first: SIMD3<Double>, to second: SIMD3<Double>, line: UInt = #line) {
            XCTAssertEqual(span.distance, simd_distance(first, second), accuracy: 1e-7, line: line)
            XCTAssertEqual(simd_distance(span.firstPoint, first), 0, accuracy: 1e-7, line: line)
            XCTAssertEqual(simd_distance(span.secondPoint, second), 0, accuracy: 1e-7, line: line)
        }

        check(try await service.wallThickness(of: enclosureSolid, faceKey: outside, at: exteriorPick),
              from: exteriorPick, to: interiorPick)
        check(try await service.wallThickness(of: enclosureSolid, faceKey: inside, at: interiorPick),
              from: interiorPick, to: exteriorPick)
        check(try await service.wallThickness(of: enclosureSolid, faceKey: floor, at: SIMD3(20, 12, 4)),
              from: SIMD3(20, 12, 4), to: SIMD3(20, 12, 0))

        for badPoint in [SIMD3<Double>(0, 0, 9), SIMD3<Double>(-1, 0, 9)] {
            do {
                _ = try await service.wallThickness(of: enclosureSolid, faceKey: outside, at: badPoint)
                XCTFail("A boundary or out-of-trim point cannot start a wall measurement.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .invalidInput)
            }
        }

        let center = Point2(78, 20)
        let disk = SketchDraft(entities: [SketchEntity(.circle(center: center, radius: 10))])
        let cup = try await shell(disk, wall: 3, floor: 5)
        let cupMesh = cup.scene.mesh
        var innerCylinder: String?
        for (ordinal, key) in cupMesh.faceReferences where !cupMesh.planarFaceKeys.contains(ordinal) {
            let diameter = try await service.diameter(of: cup.scene.solid, key: key, source: .face)
            if abs(diameter - 14) < 1e-7 { innerCylinder = key }
        }
        let bore = try XCTUnwrap(innerCylinder)
        let atAxis = SIMD3<Double>(center.x, center.y, 9)
        let radiusDirection = simd_normalize(SIMD3<Double>(3, 2, 0))
        // A triangulated bore wall produces a chord point inside the supporting cylinder.
        check(try await service.wallThickness(of: cup.scene.solid, faceKey: bore, at: atAxis + 6.99 * radiusDirection),
              from: atAxis + 7 * radiusDirection, to: atAxis + 10 * radiusDirection)

        let angle = 0.37
        let turn = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1))
        let shift = SIMD3<Double>(100, -20, 6)
        let movedCup = try await service.transform(cup.scene.solid, by: .init(rotation: SIMD3(0, 0, angle), translation: shift))
        let movedMesh = try await service.scene(for: movedCup).mesh
        var movedBore: UInt32?
        for ordinal in Set(movedMesh.faceKeys).subtracting(movedMesh.planarFaceKeys) {
            let diameter = try await service.diameter(of: movedCup, key: "", source: .face, meshOrdinal: ordinal)
            if abs(diameter - 14) < 1e-7 { movedBore = ordinal }
        }
        func moved(_ point: SIMD3<Double>) -> SIMD3<Double> { turn.act(point) + shift }
        check(try await service.wallThickness(of: movedCup, faceKey: "", meshOrdinal: XCTUnwrap(movedBore),
                                               at: moved(atAxis + 6.99 * radiusDirection)),
              from: moved(atAxis + 7 * radiusDirection), to: moved(atAxis + 10 * radiusDirection))

        let directory = try folder()
        let step = directory.appendingPathComponent("Wall Thickness Enclosure.step")
        try await service.writeSTEP(enclosureSolid, to: step)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let imported = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected the imported shell.")
        var outsideOrdinal: UInt32?
        for ordinal in imported.scene.mesh.planarFaceKeys {
            let plane = try await service.plane(ofFace: "", on: imported.scene.solid, meshOrdinal: ordinal)
            if simd_distance(plane.normal, SIMD3(0, -1, 0)) < 1e-7 && abs(plane.origin.y) < 1e-7 {
                outsideOrdinal = ordinal
            }
        }
        let ordinal = try XCTUnwrap(outsideOrdinal)
        let manifest = document.part.package.manifest
        document.measureWallThickness()
        XCTAssertEqual(document.measurementPickKind, .face)

        func reading(at point: SIMD3<Double>) async throws -> MeasurementReading {
            document.select(.init(kind: .face, version: imported.version, key: "", location: point, meshOrdinal: ordinal),
                            additive: false, generation: document.viewportGeneration)
            for _ in 0..<200 {
                if case .reading(let result) = document.measurement { return result }
                if case .failed(let reason) = document.measurement { return try XCTUnwrap(nil, reason) }
                try await Task.sleep(for: .milliseconds(5))
            }
            return try XCTUnwrap(nil, "Wall thickness did not publish.")
        }

        let firstReading = try await reading(at: exteriorPick)
        let firstSpan = try XCTUnwrap(firstReading.span)
        XCTAssertEqual(firstReading.mode, .wallThickness)
        check((firstReading.magnitude, firstSpan.first, firstSpan.second), from: exteriorPick, to: interiorPick)

        // The point is the only change. Below the cavity the same face spans the full stock.
        let solidFloorPick = SIMD3<Double>(20, 0, 1)
        let secondReading = try await reading(at: solidFloorPick)
        let secondSpan = try XCTUnwrap(secondReading.span)
        XCTAssertEqual(secondReading.mode, .wallThickness)
        check((secondReading.magnitude, secondSpan.first, secondSpan.second), from: solidFloorPick, to: SIMD3(20, 40, 1))
        document.finishMeasurement()
        XCTAssertNil(document.measurementMode)
        XCTAssertEqual(document.part.package.manifest, manifest)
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
    func testSketchOffsetEditorQueuesWithSketchEditsAndPreviewsItsWorldPlacement() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let base = SketchFrame(.xy)
        let profile = Feature(.sketch(.init(frame: base, draft: try rectangle(.zero, Point2(10, 6)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 4)), inputs: [.profile(profile.id)])
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let original = try XCTUnwrap(document.part.bodies.first)
        let construction = SketchEntity(.line(.zero, Point2(2, 2)), construction: true)

        document.selectFeature(profile.id)
        document.editSelected()
        document.editSketch { $0.entities.append(construction) }
        document.setSketchPlaneOffset(.init(value: 12))
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.sketch?.placedFrame?.origin, SIMD3(0, 0, 12))
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, construction.id)
        XCTAssertTrue(document.part.bodies.first?.scene.solid === original.scene.solid)

        document.switchWorkspace(to: .solid)
        let placement = document.viewportSketches.filter { $0.reference.profile == profile.id }
        XCTAssertEqual(placement.count, 4)
        XCTAssertTrue(placement.allSatisfy { $0.frame.origin == SIMD3(0, 0, 12) })
        document.switchWorkspace(to: .sketch)
        document.undo()
        XCTAssertEqual(document.sketch?.planeOffset.value, 0)
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, construction.id)
        document.redo()
        XCTAssertEqual(document.sketch?.planeOffset.value, 12)

        document.finishSketch(planeOffset: .init(value: -3))
        await waitForWorker(document)
        XCTAssertNil(document.sketch, document.error ?? "")
        let rebuilt = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(rebuilt.version, original.version)
        XCTAssertEqual(rebuilt.scene.properties.minimum.z, -3, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.maximum.z, 1, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-8)
        document.undo()
        XCTAssertTrue(document.part.bodies.first?.scene.solid === original.scene.solid)
    }

    @MainActor
    func testSketchPlaneOffsetUsesSignedDatumNormalsAndKeepsTheLegacyZeroFormat() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let cases: [(datum: DatumPlane, offset: Double, origin: SIMD3<Double>,
                     minimum: SIMD3<Double>, maximum: SIMD3<Double>)] = [
            (.xy, -8, SIMD3(0, 0, -8), SIMD3(0, 0, -8), SIMD3(6, 4, -5)),
            (.xz, 6, SIMD3(0, -6, 0), SIMD3(0, -9, 0), SIMD3(6, -6, 4)),
            (.yz, -10, SIMD3(-10, 0, 0), SIMD3(-10, 0, 0), SIMD3(-7, 6, 4))
        ]
        for example in cases {
            let support = SketchFrame(example.datum)
            let draft = try rectangle(.zero, Point2(6, 4))
            let parameters = SketchParameters(frame: support, draft: draft, planeOffset: example.offset)
            let profile = Feature(.sketch(parameters), inputs: [.datum(example.datum)])
            try await append(profile, to: history)
            let extrusion = Feature(.extrude(.init(distance: 3)), inputs: [.profile(profile.id)])
            try await append(extrusion, to: history)

            let sketch = try XCTUnwrap(history.current.sketches[profile.id])
            XCTAssertEqual(sketch.supportFrame, support)
            XCTAssertEqual(sketch.frame.origin, example.origin)
            XCTAssertEqual(sketch.frame.xDirection, support.xDirection)
            XCTAssertEqual(sketch.frame.yDirection, support.yDirection)
            let solid = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id })
            XCTAssertEqual(simd_distance(solid.scene.properties.minimum, example.minimum), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(solid.scene.properties.maximum, example.maximum), 0, accuracy: 1e-8)
            XCTAssertEqual(solid.scene.properties.volume, 72, accuracy: 1e-8)
        }

        let legacy = SketchParameters(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(6, 4)))
        let bytes = try JSONEncoder().encode(legacy)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(object["planeOffset"])
        XCTAssertEqual(try JSONDecoder().decode(SketchParameters.self, from: bytes), legacy)
        object["planeOffset"] = 0
        let explicitZero = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(SketchParameters.self, from: explicitZero), legacy)
        object["planeOffset"] = 100_001
        let invalid = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(SketchParameters.self, from: invalid))
    }

    @MainActor
    func testNamedSketchPlaneOffsetMovesTheSolidAndItsCapReferenceThroughReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func standOff(_ text: String) throws -> DocumentParameter {
            try .init(name: "stand_off", kind: .length, formula: .init(text, unit: .mm))
        }
        var package = history.current.package
        package.manifest.setParameters(try [standOff("12 mm")])
        try history.commit(try await history.prepare(package))

        let base = SketchFrame(.xy)
        let profile = try Feature(
            .sketch(.init(frame: base, draft: rectangle(.zero, Point2(6, 4)))),
            inputs: [.datum(.xy)], name: "Raised outline",
            expressions: [.init(field: .planeOffset, formula: .init("stand_off / 2", unit: .mm))]
        )
        try await append(profile, to: history)
        let extrusion = Feature(.extrude(.init(distance: 4)), inputs: [.profile(profile.id)])
        try await append(extrusion, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let top = try XCTUnwrap(history.current.shellOpenings(for: original.version).end)
        let topFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: topFrame, draft: try rectangle(Point2(1, 1), Point2(3, 2)))),
                              inputs: [.face(original.version, top)])
        try await append(witness, to: history)
        let originalManifest = history.current.package.manifest
        XCTAssertEqual(history.current.sketches[profile.id]?.frame.origin, SIMD3(0, 0, 6))
        XCTAssertEqual(history.current.sketches[witness.id]?.frame.origin, SIMD3(0, 0, 10))

        var invalid = history.current.package
        invalid.manifest.setParameters(try [standOff("250000 mm")])
        do {
            _ = try await history.prepare(invalid)
            XCTFail("Expected a parameter above the sketch plane offset range to fail.")
        } catch let error as SketchError {
            XCTAssertTrue(error.localizedDescription.contains("Raised outline: Enter a sketch plane offset"))
        }
        XCTAssertEqual(history.current.package.manifest, originalManifest)

        var moved = history.current.package
        moved.manifest.setParameters(try [standOff("-10 mm")])
        try moved.manifest.renameParameter("stand_off", to: "profile_height")
        let candidate = try await history.prepare(moved)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)

        func checkMovedPart(_ part: PartEvaluation) throws {
            let placed = try XCTUnwrap(part.sketches[profile.id])
            XCTAssertEqual(placed.supportFrame, base)
            XCTAssertEqual(placed.frame.origin, SIMD3(0, 0, -5))
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.version, original.version)
            XCTAssertEqual(body.scene.properties.minimum.z, -5, accuracy: 1e-8)
            XCTAssertEqual(body.scene.properties.maximum.z, -1, accuracy: 1e-8)
            XCTAssertEqual(body.scene.properties.volume, 96, accuracy: 1e-8)
            XCTAssertEqual(part.sketches[witness.id]?.frame.origin, SIMD3(0, 0, -1))
            let manifest = part.package.manifest
            let record = try XCTUnwrap(manifest.features.first { $0.id == profile.id })
            guard case .sketch(let sketch) = record.parameters else { return XCTFail("Expected the saved sketch.") }
            XCTAssertEqual(sketch.frame, base)
            XCTAssertEqual(sketch.planeOffset, -5)
            XCTAssertEqual(record.expressions.map(\.field), [.planeOffset])
            XCTAssertEqual(record.expressions.first?.formula.text, "profile_height / 2")
            XCTAssertEqual(manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(try manifest.parameterUsage()["profile_height"]?.features.map(\.id),
                           [profile.id, extrusion.id, witness.id])
        }
        try checkMovedPart(history.current)
        history.undo()
        XCTAssertEqual(history.current.sketches[profile.id]?.frame.origin, SIMD3(0, 0, 6))
        XCTAssertEqual(history.current.sketches[witness.id]?.frame.origin, SIMD3(0, 0, 10))
        XCTAssertEqual(history.current.bodies.first?.version, original.version)
        XCTAssertEqual(history.current.package.manifest.parameters, originalManifest.parameters)
        history.redo()
        try checkMovedPart(history.current)

        let file = try folder().appendingPathComponent("Named Offset.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try checkMovedPart(try await history.prepareOpen(NativePackage.open(file)))
    }

    @MainActor
    func testRectangularLoftReplaysEditedProfileAndCapSketchThroughUndoAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let base = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(20, 10)))),
                           inputs: [.datum(.xy)], name: "Inlet")
        let end = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(12, 8), Point2(22, 14)), planeOffset: 10)),
                          inputs: [.datum(.xy)], name: "Outlet")
        let loft = Feature(.loft, inputs: [.profile(base.id), .profile(end.id)])
        for feature in [base, end, loft] { try await append(feature, to: history) }

        let original = try XCTUnwrap(history.current.bodies.first)
        let down = SIMD3<Double>(0, 0, -1)
        let up = SIMD3<Double>(0, 0, 1)
        let bottom = try await planarFace(on: original, normal: down, offset: 0, with: service)
        let top = try await planarFace(on: original, normal: up, offset: 10, with: service)
        XCTAssertNotEqual(bottom, top)
        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, top)])
        try await append(witness, to: history)

        func check(_ part: PartEvaluation, maximum: SIMD3<Double>, volume: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.states[loft.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let body = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(simd_length(body.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(body.scene.properties.maximum, maximum), 0, accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, maximum.z, accuracy: 1e-8)
            let inlet = try await service.plane(ofFace: bottom, on: body.scene.solid)
            let outlet = try await service.plane(ofFace: top, on: body.scene.solid)
            XCTAssertEqual(simd_distance(inlet.normal, down), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(outlet.normal, up), 0, accuracy: 1e-8)
            XCTAssertEqual(outlet.origin.z, maximum.z, accuracy: 1e-8)
        }

        let originalBounds = SIMD3<Double>(22, 14, 10)
        // The area is quadratic in height, so Simpson's rule is exact.
        let originalVolume = 3700.0 / 3
        try await check(history.current, maximum: originalBounds, volume: originalVolume)

        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == end.id })
        edit.manifest.features[index].parameters = .sketch(.init(
            frame: frame, draft: try rectangle(Point2(11, 7), Point2(23, 13)), planeOffset: 15
        ))
        let rebuilt = try await history.prepare(edit, editing: end.id)
        XCTAssertTrue(rebuilt.downstreamProblems.isEmpty, rebuilt.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(rebuilt)
        let newBounds = SIMD3<Double>(23, 13, 15)
        let newVolume = 1960.0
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

        let file = try folder().appendingPathComponent("Rectangular Loft.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == loft.id }?.inputs, reversedInputs)
        try await check(reopened, maximum: newBounds, volume: newVolume)
    }

    @MainActor
    func testAlignedRectangularLoftReplaysMultipleOffsetSectionsAndKeepsItsCaps() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let up = SIMD3<Double>(0, 0, 1)
        let angle = Double.pi / 7
        let initial: [(height: Double, width: Double, depth: Double, center: Point2)] = [
            (0, 30, 16, Point2(-3, 2)),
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
        var package = history.current.package
        package.manifest.setParameters(try [throatHeight(8)])
        package.manifest.features.append(contentsOf: sketches + [loft])
        try history.commit(try await history.prepare(package, editing: loft.id))
        let original = try XCTUnwrap(history.current.bodies.first)
        let inlet = try await planarFace(on: original, normal: -up, offset: 0, with: service)
        let outlet = try await planarFace(on: original, normal: up, offset: 30, with: service)
        let outletFrame = try await service.frame(of: outlet, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: outletFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, outlet)])
        try await append(witness, to: history)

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
            XCTAssertEqual(part.states[loft.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(try XCTUnwrap(part.sketches[sketches[1].id]).frame.origin.z, throat, accuracy: 1e-8)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, 30, accuracy: 1e-8)
            let body = try XCTUnwrap(part.versions[original.version])
            let shape = body.scene.solid
            let mesh = body.scene.mesh
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, expectedVolume(throat: throat), accuracy: 1e-6)
            XCTAssertEqual(mesh.planarFaceKeys.count, 14)
            XCTAssertEqual(Set(mesh.faceReferences.values), Set(original.scene.mesh.faceReferences.values))

            for (key, station, normal) in [(inlet, initial[0], -up), (outlet, initial[3], up)] {
                let plane = try await service.plane(ofFace: key, on: shape)
                XCTAssertEqual(simd_distance(plane.normal, normal), 0, accuracy: 1e-8)
                XCTAssertEqual(plane.origin.z, station.height, accuracy: 1e-8)
                let (area, center) = try await service.measure(shape, key: key, kind: .area)
                XCTAssertEqual(area, station.width * station.depth, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(center, SIMD3(station.center.x, station.center.y, station.height)), 0, accuracy: 1e-8)
            }

            // The three midpoint sections have interpolated dimensions of 26×14, 18×16, and 13×15.
            let midpoints = [(throat / 2, 364.0), ((throat + 18) / 2, 288.0), (24, 195.0)]
            for (height, area) in midpoints {
                let section = try await service.section(of: shape, origin: SIMD3(0, 0, height), normal: up)
                XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
            }
        }

        try await check(history.current, throat: 8)
        var edit = history.current.package
        edit.manifest.setParameters(try [throatHeight(12)])
        let moved = try await history.prepare(edit, editing: sketches[1].id)
        XCTAssertTrue(moved.downstreamProblems.isEmpty)
        try history.commit(moved)
        try await check(history.current, throat: 12)
        history.undo()
        try await check(history.current, throat: 8)
        history.redo()

        var reversed = history.current.package
        let loftIndex = try XCTUnwrap(reversed.manifest.features.firstIndex { $0.id == loft.id })
        reversed.manifest.features[loftIndex].inputs.reverse()
        let reordered = try await history.prepare(reversed, editing: loft.id)
        XCTAssertTrue(reordered.downstreamProblems.isEmpty)
        try history.commit(reordered)
        try await check(history.current, throat: 12)

        let directory = try folder()
        let native = directory.appendingPathComponent("Multi-section Rectangular Loft.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let saved = try await NativePackage.open(native)
        let reopened = try await PartEvaluator(geometry: service).evaluate(saved)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == loft.id }?.inputs,
                       Array(loft.inputs.reversed()))
        try await check(reopened, throat: 12)
        let result = try XCTUnwrap(reopened.versions[original.version]).scene.solid
        let step = directory.appendingPathComponent("Multi-section Rectangular Loft.step")
        try await service.writeSTEP(result, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, expectedVolume(throat: 12), accuracy: 1e-6)
    }

    func testEightRectangularLoftSectionsKeepDistinctWallsAndReportTheMisalignedSection() async throws {
        let service = geometry
        let sharedEdges = (0..<4).map { _ in CADID() }
        let sectionIDs = (0..<8).map { _ in CADID() }
        let featureID = CADID()
        let angle = Double.pi / 4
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
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, 16 * 8 * 21, accuracy: 1e-6)
        }

        var misaligned = sections
        misaligned[4].draft = alignedLoftRectangle(center: Point2(4, 0), width: 16, depth: 8,
                                                   angle: angle + .pi / 13, edgeIDs: sharedEdges)
        do {
            _ = try await service.loft(misaligned, id: featureID)
            XCTFail("Accepted a rectangle whose sides do not align with the other sections.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertEqual(failure.inputIndex, 4)
        }
        var outOfOrder = sections
        outOfOrder.swapAt(2, 3)
        do {
            _ = try await service.loft(outOfOrder, id: featureID)
            XCTFail("Accepted rectangular sections whose planes backtrack.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertEqual(failure.inputIndex, 3)
        }

        // A 2 µm outline can appear axis-aligned within the join tolerance even when its
        // slightly rotated side directions make a millimeter-scale station fail in that basis.
        let shallowAngle = 0.001
        let tapered = [(0.002, 0.002), (16.0, 8.0), (16.0, 8.0)].enumerated().map { index, size in
            let profile = alignedLoftRectangle(center: .zero, width: size.0, depth: size.1,
                                                angle: shallowAngle, edgeIDs: sharedEdges)
            let frame = SketchFrame(.xy).offsetAlongNormal(by: Double(index * 3))
            return (id: sectionIDs[index], draft: profile, frame: frame)
        }
        let fineInlet = try await service.loft(tapered, id: featureID)
        let fineProperties = try await service.properties(of: fineInlet)
        XCTAssertEqual(fineProperties.solidCount, 1)
        let middleArea = 8.001 * 4.001
        let taperVolume = (0.002 * 0.002 + 4 * middleArea + 128) / 2
        XCTAssertEqual(fineProperties.volume, taperVolume + 384, accuracy: 1e-6)
    }

    private func alignedLoftRectangle(center: Point2, width: Double, depth: Double, angle: Double,
                                      edgeIDs: [CADID]) -> SketchDraft {
        let x = Point2(cos(angle), sin(angle)) * (width / 2)
        let y = Point2(-sin(angle), cos(angle)) * (depth / 2)
        let corners = [center - x - y, center + x - y, center + x + y, center - x + y]
        return SketchDraft(entities: corners.indices.map { side in
            SketchEntity(.line(corners[side], corners[(side + 1) % corners.count]), id: edgeIDs[side])
        })
    }

    @MainActor
    func testCircularLoftBuildsExactCylinderAndFrustumInDescendingSectionOrder() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let center = Point2(3, -2)
        let frame = SketchFrame(.xy)
        let stations: [(offset: Double, radius: Double)] = [(20, 4), (12, 4), (0, 8)]
        let sections = stations.map { station in
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: center, radius: station.radius))])
            return Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: station.offset)), inputs: [.datum(.xy)])
        }
        let loft = Feature(.loft, inputs: sections.map { .profile($0.id) })
        for feature in sections + [loft] { try await append(feature, to: history) }

        XCTAssertEqual(history.current.bodies.count, 1)
        let body = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(body.version.featureId, loft.id)
        XCTAssertEqual(body.scene.properties.volume, 576 * .pi, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(body.scene.properties.minimum, SIMD3(-5, -10, 0)), 0, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(body.scene.properties.maximum, SIMD3(11, 6, 20)), 0, accuracy: 1e-7)
        for (height, radius) in [(6.0, 6.0), (16.0, 4.0)] {
            let section = try await service.section(of: body.scene.solid, origin: SIMD3(0, 0, height), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(section).area, .pi * radius * radius, accuracy: 1e-6)
        }
    }

    func testCircularLoftPreservesShallowTaperBetweenNearlyEqualRadii() async throws {
        let service = geometry
        let outerRadius = 10.0000001
        let stations: [(height: Double, radius: Double)] = [(20, 10), (10, 10), (0, outerRadius)]
        let sections = stations.map { station in
            let frame = SketchFrame(origin: SIMD3(0, 0, station.height), xDirection: SIMD3(1, 0, 0),
                                    yDirection: SIMD3(0, 1, 0))
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: station.radius))])
            return (id: CADID(), draft: draft, frame: frame)
        }
        let solid = try await service.loft(sections, id: CADID())
        let properties = try await service.properties(of: solid)
        let taperSum = 100 + 10 * outerRadius + outerRadius * outerRadius
        let expected = (1000 + 10 * taperSum / 3) * Double.pi
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(properties.volume, expected, accuracy: 1e-7)
    }

    func testHollowEccentricRoundLoftPreservesExactRimsAndOpenEndsInEitherDirection() async throws {
        let service = geometry
        let up = SIMD3<Double>(0, 0, 1)
        let stations: [(center: Point2, height: Double, radius: Double)] = [
            (Point2(-3, 1), 0, 7), (Point2(5, -2), 12, 5), (Point2(8, 4), 23, 4)
        ]
        let sections = stations.map { station in
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: station.center, radius: station.radius))])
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
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, 220 * .pi, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(properties.minimum, filledProperties.minimum), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(properties.maximum, filledProperties.maximum), 0, accuracy: 1e-8)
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
                XCTAssertEqual(simd_distance(centroid, center), 0, accuracy: 1e-8)
                let coversCenter = try await service.contains(center, onPlanarFace: key, of: body)
                let coversWall = try await service.contains(center + SIMD3(station.radius - 0.5, 0, 0),
                                                            onPlanarFace: key, of: body)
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
        do {
            _ = try await service.loft(sections, id: id, wallThickness: 4)
            XCTFail("Accepted a wall that consumes the final circular opening.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.amount])
            XCTAssertEqual(failure.inputIndex, 2)
        }

        let step = try folder().appendingPathComponent("Open Reducer.step")
        try await service.writeSTEP(reverse, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, 220 * .pi, accuracy: 1e-6)
        let importedMesh = try await service.mesh(for: imported)
        XCTAssertEqual(importedMesh.circularEdges.count, 6)
    }

    @MainActor
    func testHollowRectangularLoftKeepsAValidPreviewAndReplaysNamedThickness() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let up = SIMD3<Double>(0, 0, 1)
        let stations: [(name: String, center: Point2, height: Double, width: Double, depth: Double)] = [
            ("Inlet", .zero, 0, 40, 24), ("Shoulder", Point2(6, -3), 20, 26, 18),
            ("Outlet", Point2(10, 4), 42, 18, 12)
        ]
        let sketches = try stations.map { station in
            let half = Point2(station.width / 2, station.depth / 2)
            let draft = try rectangle(station.center - half, station.center + half)
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: station.height)),
                           inputs: [.datum(.xy)], name: station.name)
        }
        func ductWall(_ expression: String) throws -> DocumentParameter {
            .init(name: "duct_wall", kind: .length, formula: try ParameterFormula(expression, unit: .mm))
        }
        var package = history.current.package
        package.manifest.features = sketches
        package.manifest.setParameters(try [ductWall("2 mm")])
        try history.commit(try await history.prepare(package))

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.beginCommand(.loft)
        document.setLoftProfile(sketches[0].id, at: 0)
        document.addLoftSection()
        document.setLoftProfile(sketches[1].id, at: 1)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let filled = try XCTUnwrap(document.previewBodies.first)
        let bottom = try await planarFace(on: filled, normal: -up, offset: 0, with: service)
        let top = try await planarFace(on: filled, normal: up, offset: 42, with: service)
        let outerKeys = Set(filled.scene.mesh.faceReferences.values)

        document.changeCommand {
            $0.loftHollow = true
            $0.amount = "duct_wall"
        }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let hollowPreview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(hollowPreview.scene.properties.volume, 6_904, accuracy: 1e-7)
        document.changeCommand { $0.amount = "6 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sketches[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === hollowPreview.scene.solid)
        XCTAssertTrue(document.part.bodies.isEmpty)

        document.changeCommand { $0.amount = "duct_wall" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let loft = try XCTUnwrap(document.selectedRecord)
        let original = try XCTUnwrap(document.part.bodies.first)
        XCTAssertTrue(try XCTUnwrap(document.modelDraft(for: loft)).loftHollow)
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")
        history.open(try await history.prepareOpen(document.part.package))

        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witnessDraft = try rectangle(Point2(17, 6), Point2(18, 7))
        let witness = Feature(.sketch(.init(frame: capFrame, draft: witnessDraft)), inputs: [.face(original.version, top)])
        try await append(witness, to: history)
        let hollowKeys = Set(original.scene.mesh.faceReferences.values)
        XCTAssertTrue(outerKeys.isSubset(of: hollowKeys))
        XCTAssertEqual(hollowKeys.subtracting(outerKeys).count, 8)

        func check(_ part: PartEvaluation, thickness: Double, volume: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.states[loft.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            let body = try XCTUnwrap(part.versions[original.version])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(body.scene.properties.minimum, filled.scene.properties.minimum), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(body.scene.properties.maximum, filled.scene.properties.maximum), 0, accuracy: 1e-8)
            XCTAssertEqual(body.scene.mesh.planarFaceKeys.count, 18)
            XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), hollowKeys)
            for (key, station) in [(bottom, stations[0]), (top, stations[2])] {
                let center = SIMD3(station.center.x, station.center.y, station.height)
                let (area, centroid) = try await service.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, 2 * thickness * (station.width + station.depth - 2 * thickness), accuracy: 1e-7)
                XCTAssertEqual(simd_distance(centroid, center), 0, accuracy: 1e-8)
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
        var changed = history.current.package
        changed.manifest.setParameters(try [ductWall("3 mm")])
        try changed.manifest.renameParameter("duct_wall", to: "transition_wall")
        let edited = try await history.prepare(changed)
        XCTAssertTrue(edited.downstreamProblems.isEmpty)
        try history.commit(edited)
        try await check(history.current, thickness: 3, volume: 9_852)
        history.undo()
        try await check(history.current, thickness: 2, volume: 6_904)
        history.redo()
        try await check(history.current, thickness: 3, volume: 9_852)

        let file = try folder().appendingPathComponent("Hollow Rectangular Transition.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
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

    func testMixedLoftKeepsExactRoundStationsAndStableWallsWhenReversed() async throws {
        let service = geometry
        let up = SIMD3<Double>(0, 0, 1)
        let frame = SketchFrame(.xy)
        let rectangle = alignedLoftRectangle(center: .zero, width: 60, depth: 40, angle: .pi / 7,
                                             edgeIDs: (0..<4).map { _ in CADID() })
        let circles: [(center: Point2, height: Double, radius: Double)] = [
            (Point2(4, -2), 18, 15), (Point2(7, 4), 36, 9)
        ]
        var sections = [(id: CADID(), draft: rectangle, frame: frame)]
        sections += circles.map { station in
            (id: CADID(), draft: SketchDraft(entities: [SketchEntity(.circle(center: station.center, radius: station.radius))]),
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
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, expectedVolume, accuracy: 0.002)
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
                    XCTAssertEqual(simd_distance(centroid, SIMD3(7, 4, 36)), 0, accuracy: 1e-7)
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

        let step = try folder().appendingPathComponent("Mixed Transition.step")
        try await service.writeSTEP(reverse, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, expectedVolume, accuracy: 0.005)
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

    @MainActor
    func testHollowMixedLoftReplaysNamedDimensionsAndPreservesItsEditableOpenEnds() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let up = SIMD3<Double>(0, 0, 1)
        let frame = SketchFrame(.xy)
        let inlet = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(-30, -20), Point2(30, 20)))),
                            inputs: [.datum(.xy)], name: "Rectangular Inlet")
        var outletDraft = SketchDraft()
        let circle = try outletDraft.positionedCircle(center: Point2(4, -2), radius: 15)
        let radius = try XCTUnwrap(outletDraft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)] })
        let outlet = try Feature(.sketch(.init(frame: frame, draft: outletDraft, planeOffset: 36)), inputs: [.datum(.xy)],
                                 name: "Round Outlet", expressions: [
                                    .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("outlet_radius", unit: .mm)),
                                    .init(field: .planeOffset, formula: .init("outlet_height", unit: .mm))
                                 ])
        func parameters(radius: Int, height: Int, wall: Int) throws -> [DocumentParameter] {
            try [("outlet_radius", radius), ("outlet_height", height), ("duct_wall", wall)].map { name, length in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(length) mm", unit: .mm))
            }
        }
        var setup = history.current.package
        setup.manifest.features = [inlet, outlet]
        setup.manifest.setParameters(try parameters(radius: 15, height: 36, wall: 2))
        try history.commit(try await history.prepare(setup))
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.beginCommand(.loft)
        document.setLoftProfile(inlet.id, at: 0)
        document.setLoftProfile(outlet.id, at: 1)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let filled = try XCTUnwrap(document.previewBodies.first)
        let bottom = try await planarFace(on: filled, normal: -up, offset: 0, with: service)
        let top = try await planarFace(on: filled, normal: up, offset: 36, with: service)
        XCTAssertEqual(filled.scene.properties.volume, mixedLoftSpanVolume(width: 60, depth: 40, radius: 15, height: 36),
                       accuracy: 0.002)

        document.setLoftHollow(true)
        document.changeCommand { $0.amount = "duct_wall" }
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let settled = try XCTUnwrap(document.previewBodies.first)
        document.changeCommand { $0.amount = "15 mm" }
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.inputIssue?.subshapeKey, outlet.id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)
        XCTAssertTrue(document.part.bodies.isEmpty)

        document.changeCommand { $0.amount = "duct_wall" }
        await waitForWorker(document)
        document.reverseLoftSections()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let loft = try XCTUnwrap(document.selectedRecord)
        let original = try XCTUnwrap(document.part.bodies.first)
        let wallKeys = Set(original.scene.mesh.faceReferences.values)
        XCTAssertTrue(Set(filled.scene.mesh.faceReferences.values).isSubset(of: wallKeys))
        XCTAssertEqual(wallKeys, Set(settled.scene.mesh.faceReferences.values))
        XCTAssertEqual(loft.inputs, [.profile(outlet.id), .profile(inlet.id)])
        XCTAssertEqual(loft.expressions.first?.formula.text, "duct_wall")

        history.open(try await history.prepareOpen(document.part.package))
        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(original.version, top)])
        try await append(witness, to: history)

        func check(_ result: PartEvaluation, radius: Double, height: Double, wall: Double) async throws {
            XCTAssertEqual(result.active, [original.id: original.version])
            XCTAssertEqual(result.states[loft.id], .valid)
            XCTAssertEqual(result.states[witness.id], .valid)
            XCTAssertEqual(try XCTUnwrap(result.sketches[witness.id]).frame.origin.z, height, accuracy: 1e-7)
            let body = try XCTUnwrap(result.versions[original.version])
            let solid = body.scene.solid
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
        var revised = history.current.package
        revised.manifest.setParameters(try parameters(radius: 12, height: 42, wall: 3))
        let edit = try await history.prepare(revised)
        XCTAssertTrue(edit.downstreamProblems.isEmpty)
        try history.commit(edit)
        try await check(history.current, radius: 12, height: 42, wall: 3)
        history.undo()
        try await check(history.current, radius: 15, height: 36, wall: 2)
        history.redo()
        try await check(history.current, radius: 12, height: 42, wall: 3)
        let file = try folder().appendingPathComponent("Mixed Open Loft.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await check(reopened, radius: 12, height: 42, wall: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == loft.id })
        XCTAssertEqual(saved.parameters, .hollowLoft(wallThickness: 3))
        XCTAssertEqual(saved.inputs, [.profile(outlet.id), .profile(inlet.id)])
        XCTAssertEqual(saved.expressions.first?.formula.text, "duct_wall")
    }

    @MainActor
    func testOffsetCircularLoftKeepsExactRimsAndSupportsThroughCenterEditAndExchange() async throws {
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

        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let initial = [Station(center: Point2(14, -6), height: 23, radius: 3),
                       Station(center: Point2(7, -3), height: 15, radius: 3),
                       Station(center: Point2(7, -3), height: 7, radius: 5),
                       Station(center: Point2(-3, 4), height: 0, radius: 8)]
        let circleIDs = initial.map { _ in CADID() }
        let sketches = zip(initial, circleIDs).map { station, id in
            Feature(station.sketch(circleID: id), inputs: [.datum(.xy)])
        }
        let loft = Feature(.loft, inputs: sketches.map { .profile($0.id) })
        for feature in sketches + [loft] { try await append(feature, to: history) }

        let original = try XCTUnwrap(history.current.bodies.first)
        func rim(at station: Station, in mesh: DisplayMesh, accuracy: Double = 1e-8) throws -> DisplayMesh.CircularEdge {
            try XCTUnwrap(mesh.circularEdges.first {
                simd_distance(mesh.worldPoint($0.center), station.worldCenter) < accuracy
            })
        }
        let originalRimKeys = try initial.map { station in
            let mesh = original.scene.mesh
            let circle = try rim(at: station, in: mesh)
            return try XCTUnwrap(mesh.edgeReferences[circle.key])
        }
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await planarFace(on: original, normal: up, offset: 23, with: service)
        let bottom = try await planarFace(on: original, normal: -up, offset: 0, with: service)
        let capFrame = try await service.frame(of: top, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, top)])
        try await append(witness, to: history)

        func expectedVolume(_ stations: [Station]) -> Double {
            zip(stations, stations.dropFirst()).reduce(0) { volume, pair in
                let (first, second) = pair
                let a = first.radius, b = second.radius
                return volume + .pi * abs(second.height - first.height) * (a * a + a * b + b * b) / 3
            }
        }

        func check(_ part: PartEvaluation, stations: [Station]) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.states[loft.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let body = try XCTUnwrap(part.versions[original.version])
            let solid = body.scene.solid
            let mesh = body.scene.mesh
            XCTAssertEqual(body.scene.properties.volume, expectedVolume(stations), accuracy: 1e-6)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(Set(mesh.faceReferences.values), Set(original.scene.mesh.faceReferences.values))
            XCTAssertEqual(mesh.circularEdges.count, stations.count)
            XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, stations.count - 1)
            for (station, originalKey) in zip(stations, originalRimKeys) {
                let circle = try rim(at: station, in: mesh)
                let key = try XCTUnwrap(mesh.edgeReferences[circle.key])
                XCTAssertEqual(key, originalKey)
                XCTAssertNotEqual(mesh.edges.first { $0.key == circle.key }?.role, .seam)
                let diameter = try await service.diameter(of: solid, key: key, source: .edge)
                XCTAssertEqual(diameter, 2 * station.radius, accuracy: 1e-8)
            }
            for (key, station, normal) in [(top, stations[0], up), (bottom, stations[3], -up)] {
                let plane = try await service.plane(ofFace: key, on: solid)
                XCTAssertEqual(simd_distance(plane.normal, normal), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(plane.origin - station.worldCenter, normal), 0, accuracy: 1e-8)
                let (area, center) = try await service.measure(solid, key: key, kind: .area)
                XCTAssertEqual(area, .pi * station.radius * station.radius, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(center, station.worldCenter), 0, accuracy: 1e-8)
            }
            let section = try await service.section(of: solid, origin: SIMD3(0, 0, 3.5), normal: up)
            XCTAssertEqual(try XCTUnwrap(section).area, .pi * 6.5 * 6.5, accuracy: 1e-5)
        }

        try await check(history.current, stations: initial)
        var changed = initial
        changed[0] = Station(center: initial[1].center, height: initial[0].height, radius: 4)
        var edit = history.current.package
        let firstIndex = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == sketches[0].id })
        edit.manifest.features[firstIndex].parameters = changed[0].sketch(circleID: circleIDs[0])
        let candidate = try await history.prepare(edit, editing: sketches[0].id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try await check(history.current, stations: changed)
        history.undo()
        try await check(history.current, stations: initial)
        history.redo()

        var reversed = history.current.package
        let loftIndex = try XCTUnwrap(reversed.manifest.features.firstIndex { $0.id == loft.id })
        reversed.manifest.features[loftIndex].inputs.reverse()
        let ordered = try await history.prepare(reversed, editing: loft.id)
        XCTAssertTrue(ordered.downstreamProblems.isEmpty)
        try history.commit(ordered)

        let directory = try folder()
        let native = directory.appendingPathComponent("Eccentric Loft.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try await check(reopened, stations: changed)
        let solid = try XCTUnwrap(reopened.versions[original.version]).scene.solid
        let step = directory.appendingPathComponent("Eccentric Loft.step")
        try await service.writeSTEP(solid, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, expectedVolume(changed), accuracy: 1e-6)
        let importedMesh = try await service.mesh(for: imported)
        XCTAssertEqual(importedMesh.edges.filter { $0.role == .seam }.count, changed.count - 1)
        for station in changed {
            let circle = try rim(at: station, in: importedMesh, accuracy: 1e-7)
            XCTAssertEqual(circle.radius, station.radius, accuracy: 1e-7)
        }
    }

    @MainActor
    func testOffsetCircularLoftHandlesShallowTravelAndExactEnvelope() async throws {
        func section(_ x: Double, _ y: Double, _ z: Double, radius: Double)
            -> (id: CADID, draft: SketchDraft, frame: SketchFrame) {
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(x, y), radius: radius))])
            let frame = SketchFrame(.xy).offsetAlongNormal(by: z)
            return (CADID(), draft, frame)
        }

        let service = geometry
        let shallow = try await service.loft([
            section(40_000, 79_900, 48_000, radius: 100),
            section(20_000, 50_100, 48_000.01, radius: 20)
        ], id: CADID())
        let shallowProperties = try await service.properties(of: shallow)
        let depth = 48_000.01 - 48_000.0
        let expectedVolume = Double.pi * depth * 12_400 / 3
        XCTAssertEqual(shallowProperties.volume, expectedVolume, accuracy: 1e-6)

        let step = try folder().appendingPathComponent("Shallow Eccentric Loft.step")
        try await service.writeSTEP(shallow, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, expectedVolume, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(importedProperties.minimum, shallowProperties.minimum), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(importedProperties.maximum, shallowProperties.maximum), 0, accuracy: 1e-6)

        let pose = RigidTransform(rotation: SIMD3(0.15, 0.37, -0.19), translation: SIMD3(-10_000, -60_000, -40_000))
        let moved = try await service.transform(imported, by: pose)
        let movedProperties = try await service.properties(of: moved)
        XCTAssertEqual(movedProperties.solidCount, 1)
        XCTAssertEqual(movedProperties.volume, expectedVolume, accuracy: 1e-6)

        let end = section(99_990, 0, 1, radius: 4)
        let touching = try await service.loft([section(99_998, 0, 0, radius: 2), end], id: CADID())
        let touchingProperties = try await service.properties(of: touching)
        XCTAssertEqual(touchingProperties.maximum.x, 100_000)
        XCTAssertEqual(touchingProperties.volume, .pi * 28 / 3, accuracy: 1e-7)
        do {
            _ = try await service.loft([section(99_998.000001, 0, 0, radius: 2), end], id: CADID())
            XCTFail("The start rim extends past the modeling envelope.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape)
            XCTAssertEqual(failure.message, "The shape exceeds the modeling envelope.")
        }
    }

    @MainActor
    func testTrimmedOffsetCircularLoftMeasuresActualVolumeAfterSTEPImport() async throws {
        let service = geometry
        let frame = SketchFrame(.xy)
        let height = 14.0
        let startRadius = 10.0, endRadius = 7.0
        let start = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: startRadius))])
        let end = SketchDraft(entities: [SketchEntity(.circle(center: Point2(6, 0), radius: endRadius))])
        let loft = try await service.loft([(CADID(), start, frame), (CADID(), end, frame.offsetAlongNormal(by: height))],
                                          id: CADID())

        // Opening only the positive-Y half between two planes leaves both cap rims intact.
        let openingStart = 4.0, openingHeight = 6.0
        let opening = try rectangle(Point2(-20, 0), Point2(25, 20))
        let tools = try await service.extrude(opening, frame: frame, start: openingStart, distance: openingHeight)
        let tool = try XCTUnwrap(tools.first?.solid)
        let trimmed = try await service.cut(loft, with: [tool])

        func radius(at z: Double) -> Double {
            startRadius + (endRadius - startRadius) * z / height
        }
        func volume(depth: Double, from a: Double, to b: Double) -> Double {
            .pi * depth * (a * a + a * b + b * b) / 3
        }
        let fullVolume = volume(depth: height, from: startRadius, to: endRadius)
        let openingVolume = volume(depth: openingHeight, from: radius(at: openingStart),
                                   to: radius(at: openingStart + openingHeight)) / 2
        let expectedVolume = fullVolume - openingVolume
        let trimmedProperties = try await service.properties(of: trimmed)
        XCTAssertEqual(trimmedProperties.solidCount, 1)
        XCTAssertEqual(trimmedProperties.volume, expectedVolume, accuracy: 1e-6)

        let step = try folder().appendingPathComponent("Trimmed Eccentric Loft.step")
        try await service.writeSTEP(trimmed, to: step)
        let imported = try await service.readSTEP(step)
        let importedProperties = try await service.properties(of: imported)
        XCTAssertEqual(importedProperties.solidCount, 1)
        XCTAssertEqual(importedProperties.volume, expectedVolume, accuracy: 1e-6)
        let mesh = try await service.mesh(for: imported)
        for (z, expectedRadius) in [(0.0, startRadius), (height, endRadius)] {
            let rim = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - z) < 1e-8 })
            XCTAssertEqual(rim.radius, expectedRadius, accuracy: 1e-8)
        }
    }

    @MainActor
    func testLoftRejectsInvalidSectionEditsWithoutReplacingTheCommittedSolid() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        func circle(_ height: Double, datum: DatumPlane = .xy) -> Feature {
            let draft = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 4))])
            return Feature(.sketch(.init(frame: SketchFrame(datum), draft: draft, planeOffset: height)), inputs: [.datum(datum)])
        }
        let base = circle(0)
        let middle = circle(5)
        let top = circle(10)
        let coincident = circle(0)
        let tilted = circle(10, datum: .xz)
        let corners = [Point2.zero, Point2(8, 0), Point2(4, 5)]
        let triangle = SketchDraft(entities: corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]))
        })
        let unsupported = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: triangle, planeOffset: 10)),
                                  inputs: [.datum(.xy)])
        let loft = Feature(.loft, inputs: [.profile(base.id), .profile(top.id)])
        for feature in [base, middle, top, coincident, tilted, unsupported, loft] {
            try await append(feature, to: history)
        }
        let original = history.current.package.manifest
        let body = try XCTUnwrap(history.current.bodies.first)
        let loftIndex = try XCTUnwrap(original.features.firstIndex { $0.id == loft.id })

        let invalidSections: [(label: String, features: [Feature])] = [
            ("one section", [base]),
            ("duplicate section", [base, base]),
            ("coincident planes", [base, coincident]),
            ("nonparallel planes", [base, tilted]),
            ("unsupported triangle section", [base, unsupported]),
            ("backtracking section order", [base, top, middle])
        ]
        for test in invalidSections {
            var edit = history.current.package
            edit.manifest.features[loftIndex].inputs = test.features.map { .profile($0.id) }
            do {
                _ = try await history.prepare(edit, editing: loft.id)
                XCTFail("Accepted \(test.label).")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.fields, [.profile], test.label)
            }
            XCTAssertEqual(history.current.package.manifest, original, test.label)
            XCTAssertEqual(history.current.active[body.id], body.version, test.label)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid, test.label)
        }
    }

    @MainActor
    func testSweepBuildsExactStraightAndTangentSolidsFromReversedSegments() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let section = sweepSection()
        let segments = sweepElbow()
        let path = sweepPath(segments)
        try await append(section, to: history)
        try await append(path, to: history)

        let inputs: [FeatureInput] = [.profile(section.id), .profile(path.id)]
        let straight = try SweepParameters(pathEntityIds: [segments[0].id])
        let sweep = Feature(.sweep(straight), inputs: inputs)
        try await append(sweep, to: history)
        let cylinder = try XCTUnwrap(history.current.bodies.first)
        let circleArea = 9 * Double.pi
        XCTAssertEqual(cylinder.scene.properties.solidCount, 1)
        XCTAssertEqual(cylinder.scene.properties.volume, circleArea * 12, accuracy: 1e-7)
        XCTAssertEqual(cylinder.scene.properties.minimum.x, 0, accuracy: 1e-8)
        XCTAssertEqual(cylinder.scene.properties.maximum.x, 12, accuracy: 1e-8)

        let route = try SweepParameters(pathEntityIds: segments.map(\.id))
        var routed = history.current.package
        let index = try XCTUnwrap(routed.manifest.features.firstIndex { $0.id == sweep.id })
        routed.manifest.features[index].parameters = .sweep(route)
        try history.commit(try await history.prepare(routed, editing: sweep.id))
        let elbow = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(elbow.version, cylinder.version)
        XCTAssertEqual(elbow.scene.properties.solidCount, 1)
        let pathLength = 27 + 10 * Double.pi
        XCTAssertEqual(elbow.scene.properties.volume, circleArea * pathLength, accuracy: 1e-7)
        XCTAssertEqual(Set(elbow.scene.mesh.faceKeys).count, 5)
        XCTAssertEqual(elbow.scene.mesh.planarFaceKeys.count, 2)

        let diagonal = 20 / sqrt(2.0)
        let bendCenter = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let planeNormal = simd_normalize(SIMD3<Double>(1, 1, 0))
        let slice = try await service.section(of: elbow.scene.solid, origin: bendCenter, normal: planeNormal)
        XCTAssertEqual(try XCTUnwrap(slice).area, circleArea, accuracy: 1e-6)
        let joint = SIMD3<Double>(12, 0, 0)
        let rim = try XCTUnwrap(elbow.scene.mesh.circularEdges.first {
            simd_distance(elbow.scene.mesh.worldPoint($0.center), joint) < 1e-8
        })
        XCTAssertEqual(rim.radius, 3, accuracy: 1e-8)
        XCTAssertNotNil(elbow.scene.mesh.edgeReferences[rim.key])
    }

    @MainActor
    func testRectangularSweepKeepsExactSolidAndHollowSectionsThroughReplay() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let segments = sweepElbow()
        let path = sweepPath(segments)
        let support = FeatureInput.pathNormal(path.id, segments[0].id, .end)
        let sectionFrame = try SketchFrame.perpendicularToPath(segments[0].curve, at: .end, in: SketchFrame(.xy))
        var sectionDraft = SketchDraft(coordinateSpace: .planarFace)
        let sides = try sectionDraft.rectangle(Point2(-3, -5), Point2(3, 5), dimensioned: true)
        let anchor = try XCTUnwrap(sectionDraft.constraints.first { $0.kind == .fixPoint })
        let width = try XCTUnwrap(sectionDraft.constraints.first {
            $0.kind == .length && $0.refs == [SketchRef(sides[1], .entity)]
        })
        let section = Feature(.sketch(.init(frame: sectionFrame, draft: sectionDraft)), inputs: [support], expressions: [
            .init(field: .sketchDimension(.scalar(width.id)), formula: try .init("duct_width", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(anchor.id, 1)), formula: try .init("0 mm - duct_width / 2", unit: .mm))
        ])
        let pathIDs = segments.map(\.id)
        let sweep = Feature(.sweep(try .init(pathEntityIds: pathIDs)),
                            inputs: [.profile(section.id), .profile(path.id)])
        func parameters(width: Double, wall: Double) throws -> [DocumentParameter] {
            try [
                .init(name: "duct_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                .init(name: "duct_wall", kind: .length, formula: .init("\(wall) mm", unit: .mm))
            ]
        }
        var setup = history.current.package
        setup.manifest.setParameters(try parameters(width: 10, wall: 1))
        setup.manifest.features = [path, section, sweep]
        try history.commit(try await history.prepare(setup))
        let original = try XCTUnwrap(history.current.bodies.first)
        let startNormal = SIMD3<Double>(-1, 0, 0)
        let endNormal = SIMD3<Double>(0, 1, 0)
        let startCap = try await planarFace(on: original, normal: startNormal, offset: 0, with: service)
        let endCap = try await planarFace(on: original, normal: endNormal, offset: 35, with: service)
        let baseLength = 27 + 10 * Double.pi
        XCTAssertEqual(original.scene.properties.solidCount, 1)
        XCTAssertEqual(original.scene.properties.volume, 60 * baseLength, accuracy: 1e-6)
        let diagonal = 20 / sqrt(2.0)
        let bendCenter = SIMD3<Double>(12 + diagonal, 20 - diagonal, 0)
        let bendNormal = simd_normalize(SIMD3<Double>(1, 1, 0))
        let solidSlice = try await service.section(of: original.scene.solid, origin: bendCenter, normal: bendNormal)
        XCTAssertEqual(try XCTUnwrap(solidSlice).area, 60, accuracy: 1e-6)
        let solidRadii = original.scene.mesh.circularEdges.map(\.radius).sorted()
        XCTAssertEqual(solidRadii.count, 4)
        for (radius, expected) in zip(solidRadii, [15.0, 15, 25, 25]) {
            XCTAssertEqual(radius, expected, accuracy: 1e-8)
        }

        let wallFormula = try ParameterFormula("duct_wall", unit: .mm)
        let sweepIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == sweep.id })
        var hollow = history.current.package
        hollow.manifest.features[sweepIndex].parameters = .sweep(try .init(pathEntityIds: pathIDs, wallThickness: 1))
        hollow.manifest.features[sweepIndex].expressions = [.init(field: .amount, formula: wallFormula)]
        try history.commit(try await history.prepare(hollow, editing: sweep.id))
        let duct = try XCTUnwrap(history.current.versions[original.version])
        let capFrame = try await service.frame(of: endCap, on: duct.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, endCap)])
        try await append(witness, to: history)
        let hollowKeys = Set(duct.scene.mesh.faceReferences.values)

        func check(_ part: PartEvaluation, width: Double, wall: Double, tail: Double) async throws -> EvaluatedBody {
            XCTAssertEqual(part.states[sweep.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(part.sketches[section.id]?.solution.degreesOfFreedom, 0)
            let result = try XCTUnwrap(part.versions[original.version])
            let ring = 6 * width - (6 - 2 * wall) * (width - 2 * wall)
            XCTAssertEqual(result.scene.properties.solidCount, 1)
            XCTAssertEqual(result.scene.properties.volume, ring * (baseLength + tail), accuracy: 1e-6)
            XCTAssertEqual(Set(result.scene.mesh.faceReferences.values), hollowKeys)
            let slice = try await service.section(of: result.scene.solid, origin: bendCenter, normal: bendNormal)
            XCTAssertEqual(try XCTUnwrap(slice).area, ring, accuracy: 1e-6)
            let radii = result.scene.mesh.circularEdges.map(\.radius).sorted()
            let innerAcross = width / 2 - wall
            let bends = [20 - width / 2, 20 - innerAcross, 20 + innerAcross, 20 + width / 2].flatMap { [$0, $0] }
            XCTAssertEqual(radii.count, bends.count)
            for (radius, expected) in zip(radii, bends) {
                XCTAssertEqual(radius, expected, accuracy: 1e-8)
            }
            let endCenter = SIMD3<Double>(32, 35 + tail, 0)
            for (key, center, normal) in [(startCap, .zero, startNormal), (endCap, endCenter, endNormal)] {
                let plane = try await service.plane(ofFace: key, on: result.scene.solid)
                XCTAssertEqual(simd_distance(plane.normal, normal), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(plane.origin - center, normal), 0, accuracy: 1e-8)
                let (area, centroid) = try await service.measure(result.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, ring, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(centroid, center), 0, accuracy: 1e-7)
                let boreClosed = try await service.contains(center, onPlanarFace: key, of: result.scene.solid)
                let wallExists = try await service.contains(center + SIMD3<Double>(0, 0, 2.9),
                                                            onPlanarFace: key, of: result.scene.solid)
                XCTAssertFalse(boreClosed)
                XCTAssertTrue(wallExists)
            }
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.y, 35 + tail, accuracy: 1e-8)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            XCTAssertEqual(saved.parameters, .sweep(try .init(pathEntityIds: pathIDs, wallThickness: wall)))
            XCTAssertEqual(saved.expressions.first?.formula, wallFormula)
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
        do {
            _ = try await history.prepare(collapsed, editing: sweep.id)
            XCTFail("A 3 mm wall closed the 6 mm duct.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.fields, [.amount])
        }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[original.version]?.scene.solid === updated.scene.solid)

        let directory = try folder()
        let file = directory.appendingPathComponent("Rectangular Duct.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        let replayed = try await check(reopened, width: 12, wall: 1.5, tail: 8)
        let step = directory.appendingPathComponent("Rectangular Duct.step")
        try await service.writeSTEP([.init(solid: replayed.scene.solid, name: "Rectangular Duct")], to: step)
        let imported = try await service.readSTEP(step)
        let exchanged = try await service.scene(for: imported)
        XCTAssertEqual(exchanged.properties.solidCount, 1)
        XCTAssertEqual(exchanged.properties.volume, replayed.scene.properties.volume, accuracy: 1e-5)
        let stepSlice = try await service.section(of: imported, origin: bendCenter, normal: bendNormal)
        XCTAssertEqual(try XCTUnwrap(stepSlice).area, 45, accuracy: 1e-6)
    }

    @MainActor
    func testRotatedRectangularSweepCarriesAnOpenSectionAlongACubicPath() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let pathFrame = SketchFrame(.xy)
        let segment = SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, 4),
                                          end: Point2(36, 12)))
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
        for feature in [path, section, sweep] { try await append(feature, to: history) }
        let body = try XCTUnwrap(history.current.bodies.first)
        let slope = 2.0 / 3.0
        let length = 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
        let ring = 60 - 8.5 * 4.5
        XCTAssertEqual(body.scene.properties.solidCount, 1)
        XCTAssertEqual(body.scene.properties.volume, ring * length, accuracy: 1e-4)
        let start = try await planarFace(on: body, normal: SIMD3(-1, 0, 0), offset: 0, with: service)
        let endNormal = simd_normalize(SIMD3<Double>(36, 24, 0))
        let endCenter = SIMD3<Double>(36, 12, 7)
        let end = try await planarFace(on: body, normal: endNormal, offset: simd_dot(endCenter, endNormal), with: service)
        for (key, center) in [(start, frame.origin), (end, endCenter)] {
            let face = try await service.measure(body.scene.solid, key: key, kind: .area)
            XCTAssertEqual(face.0, ring, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(face.1, center), 0, accuracy: 1e-6)
            let containsCenter = try await service.contains(center, onPlanarFace: key, of: body.scene.solid)
            XCTAssertFalse(containsCenter)
        }
        let cornerWall = try await service.contains(frame.world(rotate(Point2(2.8, 4.8))),
                                                     onPlanarFace: start, of: body.scene.solid)
        XCTAssertTrue(cornerWall)
    }

    @MainActor
    func testDisplayMeshClassifiesBoxEdgesAndCylinderSeamsWithoutChangingMeasurement() async throws {
        let service = geometry
        let box = try await service.box(width: 10, depth: 8, height: 6)
        let boxMesh = try await service.mesh(for: box)
        XCTAssertEqual(boxMesh.edges.count, 12)
        XCTAssertEqual(Set(boxMesh.edges.map(\.key)), Set(UInt32(1)...12))
        XCTAssertTrue(boxMesh.edges.allSatisfy { $0.role == .feature })
        XCTAssertEqual(boxMesh.cornerRoles, Array(repeating: .feature, count: 8))

        let corners = [Point2.zero, Point2(8, 0), Point2(16, 0.0008), Point2(16, 6), Point2(0, 6)]
        let lines = zip(corners, corners.dropFirst() + [corners[0]]).map { SketchEntity(.line($0.0, $0.1)) }
        let shallowDraft = SketchDraft(entities: lines)
        let shallowSolids = try await service.extrude(shallowDraft, frame: SketchFrame(.xy), distance: 6)
        let shallow = try XCTUnwrap(shallowSolids.first?.solid)
        let shallowMesh = try await service.mesh(for: shallow)
        let crease = try XCTUnwrap(shallowMesh.edges.first { edge in
            shallowMesh.edgePoints[edge.points].allSatisfy { point in
                let world = shallowMesh.worldPoint(point)
                return abs(world.x - 8) < 1e-8 && abs(world.y) < 1e-8
            }
        })
        XCTAssertEqual(crease.role, .feature)

        let draft = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 3))])
        let extrusions = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 9)
        let cylinder = try XCTUnwrap(extrusions.first?.solid)
        let mesh = try await service.mesh(for: cylinder)
        let seam = try XCTUnwrap(mesh.edges.first { $0.role == .seam })
        XCTAssertEqual(mesh.edges.count, 3)
        XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, 1)
        XCTAssertEqual(mesh.cornerRoles, [.feature, .feature])
        XCTAssertGreaterThanOrEqual(seam.points.count, 2)
        let seamMeasure = try await service.measure(cylinder, key: "", kind: .length, meshOrdinal: seam.key)
        XCTAssertEqual(seamMeasure.0, 9, accuracy: 1e-8)
        XCTAssertEqual(mesh.circularEdges.count, 2)
        for rim in mesh.circularEdges {
            let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
            XCTAssertEqual(edge.role, .feature)
            let reference = try XCTUnwrap(mesh.edgeReferences[edge.key])
            let diameter = try await service.diameter(of: cylinder, key: reference, source: .edge)
            XCTAssertEqual(diameter, 6, accuracy: 1e-8)
        }

        let section = try await service.section(of: cylinder, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        let cut = try XCTUnwrap(section)
        XCTAssertEqual(cut.area, 9 * .pi, accuracy: 1e-6)
        XCTAssertFalse(cut.mesh.edges.isEmpty)
        XCTAssertTrue(cut.mesh.edges.allSatisfy { $0.role == .feature })
    }

    @MainActor
    func testSweepMeshDistinguishesNamedTangentRimsFromCapEdgesAndPeriodicSeams() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let section = sweepSection()
        let segments = sweepElbow()
        let path = sweepPath(segments)
        let route = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(route), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [section, path, sweep] { try await append(feature, to: history) }
        let body = try XCTUnwrap(history.current.bodies.first)

        func check(_ mesh: DisplayMesh, solid: Solid, start: SIMD3<Double>, joint: SIMD3<Double>) async throws {
            XCTAssertEqual(mesh.edges.filter { $0.role == .feature }.count, 2)
            XCTAssertEqual(mesh.edges.filter { $0.role == .tangent }.count, 2)
            XCTAssertEqual(mesh.edges.filter { $0.role == .seam }.count, 3)
            XCTAssertEqual(Set(mesh.edges.map(\.key)).count, mesh.edges.count)
            XCTAssertEqual(mesh.cornerRoles.count, mesh.corners.count)
            XCTAssertEqual(mesh.cornerRoles.filter { $0 == .feature }.count, 2)
            XCTAssertEqual(mesh.cornerRoles.filter { $0 == .tangent }.count, 2)
            func undirected(_ first: UInt32, _ second: UInt32) -> SIMD2<UInt32> {
                SIMD2(min(first, second), max(first, second))
            }
            var triangleEdges: Set<SIMD2<UInt32>> = []
            for offset in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.indices[offset]
                let b = mesh.indices[offset + 1]
                let c = mesh.indices[offset + 2]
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
                let rim = try XCTUnwrap(mesh.circularEdges.first {
                    simd_distance(mesh.worldPoint($0.center), center) < 1e-8
                })
                let edge = try XCTUnwrap(mesh.edges.first { $0.key == rim.key })
                XCTAssertEqual(edge.role, role)
                let reference = try XCTUnwrap(mesh.edgeReferences[edge.key])
                let reading = try await service.measure(solid, key: reference, kind: .length)
                XCTAssertEqual(reading.0, 6 * .pi, accuracy: 1e-8)
                XCTAssertLessThan(simd_distance(reading.1, center), 1e-8)
            }
        }

        try await check(body.scene.mesh, solid: body.scene.solid, start: .zero, joint: SIMD3(12, 0, 0))

        let shift = SIMD3<Double>(13, -7, 8)
        let transform = RigidTransform(rotation: SIMD3(0, 0, .pi / 2), translation: shift)
        let moved = try await service.transform(body.scene.solid, by: transform)
        let movedMesh = try await service.mesh(for: moved)
        try await check(movedMesh, solid: moved, start: shift, joint: shift + SIMD3(0, 12, 0))
    }

    @MainActor
    func testSingleArcSweepPlacesItsCapsAtBothPathEndpoints() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let section = sweepSection()
        let bend = SketchEntity(.arc(center: Point2(0, 20), radius: 20, startAngle: 0, sweep: -Double.pi / 2))
        let path = sweepPath([bend])
        let parameters = try SweepParameters(pathEntityIds: [bend.id])
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [section, path, sweep] { try await append(feature, to: history) }

        let elbow = try XCTUnwrap(history.current.bodies.first)
        let circleArea = 9 * Double.pi
        let bendLength = 10 * Double.pi
        XCTAssertEqual(elbow.scene.properties.solidCount, 1)
        XCTAssertEqual(elbow.scene.properties.volume, circleArea * bendLength, accuracy: 1e-7)
        XCTAssertEqual(elbow.scene.mesh.planarFaceKeys.count, 2)
        let start = try await planarFace(on: elbow, normal: SIMD3(-1, 0, 0), offset: 0, with: service)
        let end = try await planarFace(on: elbow, normal: SIMD3(0, 1, 0), offset: 20, with: service)
        XCTAssertNotEqual(start, end)
        let lastFace = try await service.measure(elbow.scene.solid, key: end, kind: .area)
        XCTAssertEqual(lastFace.0, circleArea, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(lastFace.1, SIMD3(20, 20, 0)), 0, accuracy: 1e-8)
    }

    @MainActor
    func testSplineSweepFromEndKeepsCapsAndBoreThroughPathEditAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let basis = SketchFrame(.xy)
        let offset = 7.0
        let segmentID = CADID()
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
        let start = try SketchFrame.perpendicularToPath(segment(height: 12).curve, at: .end,
                                                         in: basis.offsetAlongNormal(by: offset))
        let section = Feature(.sketch(.init(frame: start, draft: SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 3))]))),
                              inputs: [support])
        let solid = try SweepParameters(pathEntityIds: [segmentID])
        let tube = try SweepParameters(pathEntityIds: [segmentID], wallThickness: 1)
        let sweep = Feature(.sweep(solid), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [path, section, sweep] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first)
        let pathIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == path.id })
        let sweepIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == sweep.id })
        let farNormal = SIMD3<Double>(-1, 0, 0)
        let nearNormal = simd_normalize(SIMD3<Double>(36, 24, 0))
        let startKey = try await planarFace(on: original, normal: nearNormal, offset: simd_dot(nearNormal, start.origin), with: service)
        let endKey = try await planarFace(on: original, normal: farNormal, offset: 0, with: service)
        XCTAssertNotEqual(startKey, endKey)
        let capFrame = try await service.frame(of: startKey, on: original.scene.solid)
        let witness = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                              inputs: [.face(original.version, startKey)])
        try await append(witness, to: history)

        func check(_ part: PartEvaluation, height: Double, hollow: Bool) async throws {
            XCTAssertEqual(part.states[section.id], .valid)
            XCTAssertEqual(part.states[sweep.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(part.active[original.id], original.version)
            let body = try XCTUnwrap(part.versions[original.version])
            let placed = try XCTUnwrap(part.sketches[section.id])
            let outAtStart = simd_normalize(SIMD3<Double>(36, 2 * height, 0))
            let centerAtStart = SIMD3<Double>(36, height, offset)
            XCTAssertEqual(simd_distance(placed.frame.origin, centerAtStart), 0, accuracy: 1e-9)
            XCTAssertEqual(simd_distance(placed.frame.normal, -outAtStart), 0, accuracy: 1e-9)
            let area = (hollow ? 5.0 : 9.0) * Double.pi
            let slope = 2 * height / 36
            let length = 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, area * length, accuracy: 1e-4)
            let rimRadii = body.scene.mesh.circularEdges.map(\.radius).sorted()
            XCTAssertEqual(rimRadii.count, hollow ? 4 : 2)
            for (actual, expected) in zip(rimRadii, hollow ? [2.0, 2, 3, 3] : [3.0, 3]) {
                XCTAssertEqual(actual, expected, accuracy: 1e-9)
            }
            for (key, center, normal) in [(startKey, centerAtStart, outAtStart),
                                          (endKey, SIMD3<Double>(0, 0, offset), farNormal)] {
                let face = try await service.plane(ofFace: key, on: body.scene.solid)
                XCTAssertEqual(simd_distance(face.normal, normal), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_dot(face.origin - center, normal), 0, accuracy: 1e-8)
                let (faceArea, centroid) = try await service.measure(body.scene.solid, key: key, kind: .area)
                XCTAssertEqual(faceArea, area, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(centroid, center), 0, accuracy: 1e-7)
                let includesCenter = try await service.contains(center, onPlanarFace: key, of: body.scene.solid)
                let includesWall = try await service.contains(center + SIMD3<Double>(0, 0, 2.5),
                                                              onPlanarFace: key, of: body.scene.solid)
                XCTAssertEqual(includesCenter, !hollow)
                XCTAssertTrue(includesWall)
            }
        }

        try await check(history.current, height: 12, hollow: false)
        var hollow = history.current.package
        hollow.manifest.features[sweepIndex].parameters = .sweep(tube)
        try history.commit(try await history.prepare(hollow, editing: sweep.id))
        try await check(history.current, height: 12, hollow: true)

        var edited = history.current.package
        edited.manifest.features[pathIndex].parameters = pathDefinition(height: 18)
        let candidate = try await history.prepare(edited, editing: path.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        try await check(history.current, height: 18, hollow: true)
        history.undo()
        try await check(history.current, height: 12, hollow: true)
        history.redo()

        let url = try folder().appendingPathComponent("Spline Sweep.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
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
            XCTAssertEqual(simd_distance(frame.normal, normal), 0, accuracy: 1e-9)
        }
    }

    @MainActor
    func testSplineSweepAcceptsTangentMixedPathAndRejectsKinkOrTightBend() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let basis = SketchFrame(.xy)
        let line = SketchEntity(.line(.zero, Point2(-10, 0)))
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
        for feature in [path, section, sweep] { try await append(feature, to: history) }
        let body = try XCTUnwrap(history.current.bodies.first)
        let slope = 2.0 / 3.0
        let length = 10 + 18 * (sqrt(1 + slope * slope) + asinh(slope) / slope)
        XCTAssertEqual(body.scene.properties.volume, 9 * .pi * length, accuracy: 1e-4)

        let kink = SketchEntity(.line(.zero, Point2(-10, 1)), id: line.id)
        let tight = SketchEntity(.spline(start: .zero, control1: Point2(12, 0), control2: Point2(24, 100), end: Point2(36, 300)),
                                 id: spline.id)
        let committed = history.current.package.manifest
        let pathIndex = try XCTUnwrap(committed.features.firstIndex { $0.id == path.id })
        for (entities, field) in [([spline, kink], ModelInputError.Field.path), ([tight, line], .profile)] {
            var edited = history.current.package
            edited.manifest.features[pathIndex].parameters = .sketch(.init(frame: basis, draft: SketchDraft(entities: entities)))
            do {
                _ = try await history.prepare(edited, editing: sweep.id)
                XCTFail("Accepted a path that is invalid for the section radius or tangent.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.fields, [field], failure.message)
            }
            XCTAssertEqual(history.current.package.manifest, committed)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid)
        }
    }

    @MainActor
    func testHollowSweepReplaysSourceEditsAndNamedThicknessWithOriginalCap() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let section = sweepSection()
        let segments = sweepElbow()
        let path = sweepPath(segments)
        func wall(_ thickness: String) throws -> DocumentParameter {
            try .init(name: "tube_wall", kind: .length, formula: .init(thickness, unit: .mm))
        }
        var package = history.current.package
        package.manifest.setParameters(try [wall("1 mm")])
        try history.commit(try await history.prepare(package))
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id), wallThickness: 1)
        let formula = try ParameterFormula("tube_wall", unit: .mm)
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)],
                            expressions: [.init(field: .amount, formula: formula)])
        for feature in [section, path, sweep] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first)
        let normal = SIMD3<Double>(0, 1, 0)
        let cap = try await planarFace(on: original, normal: normal, offset: 35, with: service)
        let frame = try await service.frame(of: cap, on: original.scene.solid)
        let draft = try rectangle(.zero, Point2(2, 1))
        let witness = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.face(original.version, cap)])
        try await append(witness, to: history)

        func check(_ part: PartEvaluation, radius: Double, thickness: Double, extraLength: Double) async throws {
            XCTAssertEqual(part.active, [original.id: original.version])
            XCTAssertEqual(part.states[sweep.id], .valid)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            let storedSweep = try XCTUnwrap(part.package.manifest.features.first { $0.id == sweep.id })
            guard case .sweep(let definition) = storedSweep.parameters else {
                return XCTFail("Expected a saved sweep.")
            }
            XCTAssertEqual(definition.pathEntityIds, parameters.pathEntityIds)
            XCTAssertEqual(definition.wallThickness, thickness)
            XCTAssertEqual(storedSweep.expressions.first?.formula, formula)
            let body = try XCTUnwrap(part.versions[original.version])
            let bore = radius - thickness
            let ringArea = Double.pi * (radius * radius - bore * bore)
            let length = 27 + 10 * Double.pi + extraLength
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, ringArea * length, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.y, 35 + extraLength, accuracy: 1e-8)
            let face = try await service.measure(body.scene.solid, key: cap, kind: .area)
            XCTAssertEqual(face.0, ringArea, accuracy: 1e-7)
            let plane = try await service.plane(ofFace: cap, on: body.scene.solid)
            XCTAssertEqual(simd_distance(plane.normal, normal), 0, accuracy: 1e-8)
            XCTAssertEqual(plane.origin.y, 35 + extraLength, accuracy: 1e-8)
        }
        try await check(history.current, radius: 3, thickness: 1, extraLength: 0)

        var thicker = history.current.package
        thicker.manifest.setParameters(try [wall("1.5 mm")])
        try history.commit(try await history.prepare(thicker, editing: sweep.id))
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

        let file = try folder().appendingPathComponent("Hollow Sweep.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await check(reopened, radius: 4, thickness: 1.5, extraLength: 8)
    }

    @MainActor
    func testSweepRejectsInvalidGeometryWithoutReplacingTheCommittedSolid() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let section = sweepSection()
        let segments = sweepElbow()
        let path = sweepPath(segments)
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [section, path, sweep] { try await append(feature, to: history) }
        let original = history.current.package.manifest
        let body = try XCTUnwrap(history.current.bodies.first)
        let sectionIndex = try XCTUnwrap(original.features.firstIndex { $0.id == section.id })
        let pathIndex = try XCTUnwrap(original.features.firstIndex { $0.id == path.id })
        let sweepIndex = try XCTUnwrap(original.features.firstIndex { $0.id == sweep.id })

        let disconnected = [segments[0], SketchEntity(.line(Point2(13, 0), Point2(25, 0)))]
        let corner = [segments[0], SketchEntity(.line(Point2(12, 0), Point2(12, 20)))]
        let crossingRoute = [
            SketchEntity(.line(.zero, Point2(20, 0))),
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
            do {
                _ = try await history.prepare(edit, editing: sweep.id)
                XCTFail("Accepted \(test.label).")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.fields, [test.field], "\(test.label): \(failure.message)")
            }
            XCTAssertEqual(history.current.package.manifest, original, test.label)
            XCTAssertTrue(history.current.versions[body.version]?.scene.solid === body.scene.solid, test.label)
        }
    }

    @MainActor
    func testSweepBlocksOnDeletedPathEntityAndRepairsWithNewReference() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let section = sweepSection()
        let segments = sweepElbow()
        let path = sweepPath(segments)
        let parameters = try SweepParameters(pathEntityIds: segments.map(\.id))
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        for feature in [section, path, sweep] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first)
        let records = history.current.package.manifest.bodies
        var updated = history.current.package
        let pathIndex = try XCTUnwrap(updated.manifest.features.firstIndex { $0.id == path.id })
        let replacement = SketchEntity(segments[1].curve)
        let replacementRoute = [segments[0], replacement, segments[2]]
        updated.manifest.features[pathIndex].parameters = sweepPath(replacementRoute).parameters
        let blocked = try await history.prepare(updated, editing: path.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [sweep.id])
        XCTAssertEqual(blocked.result.states[sweep.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.blockedInput(for: sweep.id)?.fields, [.path])
        XCTAssertNil(blocked.result.active[original.id])
        XCTAssertEqual(blocked.result.package.manifest.bodies, records)
        try history.commit(blocked)

        let file = try folder().appendingPathComponent("Blocked Sweep.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        XCTAssertEqual(reopened.states[sweep.id], blocked.result.states[sweep.id])
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == sweep.id }?.parameters, .sweep(parameters))
        var repair = history.current.package
        let sweepIndex = try XCTUnwrap(repair.manifest.features.firstIndex { $0.id == sweep.id })
        let restored = try SweepParameters(pathEntityIds: replacementRoute.map(\.id))
        repair.manifest.features[sweepIndex].parameters = .sweep(restored)
        try history.commit(try await history.prepare(repair, editing: sweep.id))
        let repaired = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(repaired.version, original.version)
        XCTAssertEqual(repaired.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.blockedInput(for: sweep.id)?.fields, [.path])
        history.redo()
        XCTAssertEqual(history.current.active[original.id], original.version)
    }

    func testConnectedSweepDiscoversPathOrderAndRejectsBranches() throws {
        let segments = sweepElbow()
        let draft = SketchDraft(entities: Array(segments.reversed()))
        let route = try SweepParameters.connectedPath(in: draft, startingAt: segments[0].id, near: .zero)
        XCTAssertEqual(route, segments.map(\.id))

        let branch = SketchEntity(.line(Point2(12, 0), Point2(17, 0)))
        let fork = SketchDraft(entities: segments + [branch])
        XCTAssertThrowsError(try SweepParameters.connectedPath(in: fork, startingAt: segments[0].id, near: .zero)) {
            XCTAssertEqual(($0 as? ModelInputError)?.fields, [.path])
        }
    }

    @MainActor
    func testPathNormalSketchUsesTheChosenArcEndpointAndSignedOffset() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let arc = SketchEntity(.arc(center: Point2(6, 9), radius: 10, startAngle: Double.pi / 2, sweep: -Double.pi / 2))
        let basis = SketchFrame(.xz)
        let path = Feature(.sketch(.init(frame: basis, draft: SketchDraft(entities: [arc]), planeOffset: 7)),
                           inputs: [.datum(.xz)])
        try await append(path, to: history)
        let evaluatedPath = try XCTUnwrap(history.current.sketches[path.id])
        let cases: [(endpoint: SketchPathEndpoint, offset: Double, position: SIMD3<Double>, normal: SIMD3<Double>)] = [
            (.start, -3, SIMD3(6, -7, 19), SIMD3(1, 0, 0)),
            (.end, 4, SIMD3(16, -7, 9), SIMD3(0, 0, 1))
        ]
        for example in cases {
            let frame = try SketchFrame.perpendicularToPath(arc.curve, at: example.endpoint, in: evaluatedPath.frame)
            let circle = SketchEntity(.circle(center: .zero, radius: 2))
            let input = FeatureInput.pathNormal(path.id, arc.id, example.endpoint)
            let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), planeOffset: example.offset)),
                                  inputs: [input])
            try await append(section, to: history)
            let result = try XCTUnwrap(history.current.sketches[section.id])
            XCTAssertEqual(simd_distance(result.supportFrame.origin, example.position), 0, accuracy: 1e-9)
            XCTAssertEqual(simd_distance(result.supportFrame.normal, example.normal), 0, accuracy: 1e-9)
            XCTAssertEqual(result.supportFrame.xDirection, basis.normal)
            let placed = example.position + example.offset * example.normal
            XCTAssertEqual(simd_distance(result.frame.world(.zero), placed), 0, accuracy: 1e-9)
            XCTAssertEqual(result.solution.sketch.entities, [circle])

            let data = try JSONEncoder().encode(input)
            let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
            XCTAssertEqual(wire, ["role": "support", "kind": "pathNormal", "featureId": path.id.description,
                                  "entityId": arc.id.description, "endpoint": example.endpoint.rawValue])
            XCTAssertEqual(try JSONDecoder().decode(FeatureInput.self, from: data), input)
        }
    }

    @MainActor
    func testPathNormalSectionFollowsEditedSlantedLineAndRebuildsTheSameSweep() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let line = SketchEntity(.line(Point2(7, -5), Point2(19, 11)))
        let basis = SketchFrame(.xy)
        let path = Feature(.sketch(.init(frame: basis, draft: SketchDraft(entities: [line]), planeOffset: 5)),
                           inputs: [.datum(.xy)])
        let frame = try SketchFrame.perpendicularToPath(line.curve, at: .start, in: basis.offsetAlongNormal(by: 5))
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        let support = FeatureInput.pathNormal(path.id, line.id, .start)
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]))), inputs: [support])
        let sweep = Feature(.sweep(try SweepParameters(pathEntityIds: [line.id])),
                            inputs: [.profile(section.id), .profile(path.id)])
        for feature in [path, section, sweep] { try await append(feature, to: history) }
        let body = try XCTUnwrap(history.current.bodies.first)
        let area = 4 * Double.pi

        func check(_ part: PartEvaluation, origin: SIMD3<Double>, normal: SIMD3<Double>, length: Double) throws {
            XCTAssertEqual(part.active[body.id], body.version)
            XCTAssertEqual(part.states[section.id], .valid)
            XCTAssertEqual(part.states[sweep.id], .valid)
            XCTAssertEqual(part.package.manifest.features.first { $0.id == section.id }?.inputs, [support])
            let placed = try XCTUnwrap(part.sketches[section.id])
            XCTAssertEqual(simd_distance(placed.frame.world(.zero), origin), 0, accuracy: 1e-9)
            XCTAssertEqual(simd_distance(placed.frame.normal, normal), 0, accuracy: 1e-9)
            XCTAssertEqual(placed.solution.sketch.entities, [circle])
            let swept = try XCTUnwrap(part.versions[body.version])
            XCTAssertEqual(swept.scene.properties.volume, area * length, accuracy: 1e-7)
        }

        let firstOrigin = SIMD3<Double>(7, -5, 5)
        let firstNormal = SIMD3<Double>(0.6, 0.8, 0)
        try check(history.current, origin: firstOrigin, normal: firstNormal, length: 20)

        let updated = SketchEntity(.line(Point2(21, 9), Point2(13, 24)), id: line.id)
        var modified = history.current.package
        let pathIndex = try XCTUnwrap(modified.manifest.features.firstIndex { $0.id == path.id })
        modified.manifest.features[pathIndex].parameters = .sketch(.init(frame: basis,
            draft: SketchDraft(entities: [updated]), planeOffset: 9))
        let candidate = try await history.prepare(modified, editing: path.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)

        let secondOrigin = SIMD3<Double>(21, 9, 9)
        let secondNormal = SIMD3<Double>(-8.0 / 17, 15.0 / 17, 0)
        try check(history.current, origin: secondOrigin, normal: secondNormal, length: 17)
        history.undo()
        try check(history.current, origin: firstOrigin, normal: firstNormal, length: 20)
        history.redo()
        try check(history.current, origin: secondOrigin, normal: secondNormal, length: 17)

        let url = try folder().appendingPathComponent("Path Normal Sweep.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        try check(reopened, origin: secondOrigin, normal: secondNormal, length: 17)
    }

    @MainActor
    func testLostPathNormalSupportStaysBlockedUntilExplicitlyReplaced() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let original = SketchEntity(.line(.zero, Point2(10, 0)))
        let substitute = SketchEntity(.line(Point2(5, 3), Point2(5, 14)))
        let path = sweepPath([original, substitute])
        let support = FeatureInput.pathNormal(path.id, original.id, .start)
        let frame = try SketchFrame.perpendicularToPath(original.curve, at: .start, in: SketchFrame(.xy))
        let circle = SketchEntity(.circle(center: Point2(1, 2), radius: 2))
        let section = Feature(.sketch(.init(frame: frame, draft: SketchDraft(entities: [circle]), planeOffset: 3)),
                              inputs: [support])
        let solid = Feature(.extrude(.init(distance: 6)), inputs: [.profile(section.id)])
        for feature in [path, section, solid] { try await append(feature, to: history) }
        let originalBody = try XCTUnwrap(history.current.bodies.first)
        let pathIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == path.id })
        let sectionIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == section.id })

        func checkBlocked(_ part: PartEvaluation) {
            XCTAssertEqual(part.states[section.id]?.title, "Blocked")
            XCTAssertEqual(part.blockedInput(for: section.id)?.fields, [.support])
            XCTAssertEqual(part.states[solid.id]?.title, "Blocked")
            XCTAssertEqual(part.package.manifest.features[sectionIndex].inputs, [support])
            XCTAssertNil(part.active[originalBody.id])
        }

        var converted = history.current.package
        let construction = SketchEntity(original.curve, construction: true, id: original.id)
        converted.manifest.features[pathIndex].parameters = sweepPath([construction, substitute]).parameters
        let ineligible = try await history.prepare(converted, editing: path.id)
        checkBlocked(ineligible.result)
        XCTAssertEqual(history.current.active[originalBody.id], originalBody.version)

        var deleted = history.current.package
        deleted.manifest.features[pathIndex].parameters = sweepPath([substitute]).parameters
        let blocked = try await history.prepare(deleted, editing: path.id)
        XCTAssertEqual(Set(blocked.downstreamProblems.map(\.id)), Set([section.id, solid.id]))
        checkBlocked(blocked.result)
        try history.commit(blocked)

        let url = try folder().appendingPathComponent("Missing Path Normal Support.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        checkBlocked(reopened)

        var repaired = history.current.package
        let replacement = FeatureInput.pathNormal(path.id, substitute.id, .end)
        repaired.manifest.features[sectionIndex].inputs = [replacement]
        try history.commit(try await history.prepare(repaired, editing: section.id))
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

    private func sweepSection(radius: Double = 3, center: Point2 = .zero, datum: DatumPlane = .yz) -> Feature {
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: center, radius: radius))])
        return Feature(.sketch(.init(frame: SketchFrame(datum), draft: draft)), inputs: [.datum(datum)])
    }

    private func sweepPath(_ entities: [SketchEntity]) -> Feature {
        let draft = SketchDraft(entities: entities)
        return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
    }

    private func sweepElbow() -> [SketchEntity] {
        [
            SketchEntity(.line(Point2(12, 0), .zero)),
            SketchEntity(.arc(center: Point2(12, 20), radius: 20, startAngle: 0, sweep: -Double.pi / 2)),
            SketchEntity(.line(Point2(32, 35), Point2(32, 20)))
        ]
    }

    private func namedHinges(on face: String, in body: EvaluatedBody,
                             with service: GeometryService) async throws -> [(key: String, hinge: SketchHinge)] {
        let ordinals = try await service.hingeEdgeOrdinals(on: face, of: body.scene.solid)
        var hinges: [(String, SketchHinge)] = []
        for ordinal in ordinals {
            let key = try XCTUnwrap(body.scene.mesh.edgeReferences[ordinal])
            let hinge = try await service.faceHinge(face: face, edge: key, on: body.scene.solid)
            hinges.append((key, hinge))
        }
        return hinges
    }

    @MainActor
    func testAngledSketchHingesUseExactDirectedFaceEdges() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let drawing = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(10, 8)))), inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 6)), inputs: [.profile(drawing.id)])
        let circle = sweepSection(datum: .xy)
        let cylinder = Feature(.extrude(.init(distance: 4)), inputs: [.profile(circle.id)])
        for feature in [drawing, stock, circle, cylinder] { try await append(feature, to: history) }
        let box = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stock.id })
        let round = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == cylinder.id })
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await planarFace(on: box, normal: up, with: service)
        let bottom = try await planarFace(on: box, normal: -up, with: service)
        let topHinges = try await namedHinges(on: top, in: box, with: service)
        XCTAssertEqual(topHinges.count, 4)
        XCTAssertEqual(Set(topHinges.map(\.key)).count, 4)
        let front = try XCTUnwrap(topHinges.first { abs($0.hinge.start.y) < 1e-8 && abs($0.hinge.end.y) < 1e-8 })
        let direction = simd_normalize(front.hinge.end - front.hinge.start)
        XCTAssertEqual(simd_distance(front.hinge.start, front.hinge.end), 10, accuracy: 1e-8)
        XCTAssertEqual(front.hinge.normal, up)
        XCTAssertEqual(front.hinge.start.z, 6, accuracy: 1e-8)
        XCTAssertEqual(front.hinge.end.z, 6, accuracy: 1e-8)
        let quadrant = try front.hinge.frame(angle: Double.pi / 2)
        XCTAssertEqual(simd_distance(quadrant.origin, front.hinge.start), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(quadrant.xDirection, direction), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(quadrant.normal, simd_cross(direction, up)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(quadrant.yDirection, up), 0, accuracy: 1e-8)
        let negative = try front.hinge.frame(angle: -Double.pi / 2)
        XCTAssertEqual(simd_distance(negative.normal, -quadrant.normal), 0, accuracy: 1e-8)

        let bottomHinges = try await namedHinges(on: bottom, in: box, with: service)
        let bottomKey = try XCTUnwrap(bottomHinges.first?.key)
        do {
            _ = try await service.faceHinge(face: top, edge: bottomKey, on: box.scene.solid)
            XCTFail("An edge from the opposite cap was accepted as a hinge.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.edges])
        }

        let cylinderTop = try await planarFace(on: round, normal: up, with: service)
        let roundOrdinals = try await service.hingeEdgeOrdinals(on: cylinderTop, of: round.scene.solid)
        XCTAssertTrue(roundOrdinals.isEmpty)
        let mesh = round.scene.mesh
        let circleOnCap = try XCTUnwrap(mesh.circularEdges.first { abs(mesh.worldPoint($0.center).z - 4) < 1e-8 })
        let rim = try XCTUnwrap(mesh.edgeReferences[circleOnCap.key])
        do {
            _ = try await service.faceHinge(face: cylinderTop, edge: rim, on: round.scene.solid)
            XCTFail("A circular cap boundary was accepted as a straight hinge.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
            XCTAssertEqual(failure.fields, [.edges])
        }

        let translation = SIMD3<Double>(4, -3, 2)
        let move = Feature(.transform(.init(rotation: SIMD3(0, 0, Double.pi / 2), translation: translation)),
                           inputs: [.target(box.version)])
        try await append(move, to: history)
        let moved = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == move.id })
        let movedTop = try await planarFace(on: moved, normal: up, with: service)
        let movedHinges = try await namedHinges(on: movedTop, in: moved, with: service)
        func transformed(_ point: SIMD3<Double>) -> SIMD3<Double> { SIMD3(-point.y, point.x, point.z) + translation }
        let expectedStart = transformed(front.hinge.start)
        let expectedEnd = transformed(front.hinge.end)
        XCTAssertTrue(movedHinges.contains {
            simd_distance($0.hinge.start, expectedStart) < 1e-8 && simd_distance($0.hinge.end, expectedEnd) < 1e-8
        })
    }

    @MainActor
    func testNamedPlaneAngleRebuildsWhenTheHingeMovesAndSurvivesReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func parameters(height: Int, angle: Int) throws -> [DocumentParameter] {
            [
                .init(name: "rise", kind: .length, formula: try ParameterFormula("\(height) mm", unit: .mm)),
                .init(name: "hinge_angle", kind: .angle, formula: try ParameterFormula("\(angle) deg", unit: .mm))
            ]
        }
        var setup = history.current.package
        setup.manifest.setParameters(try parameters(height: 10, angle: 30))
        try history.commit(try await history.prepare(setup))
        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(16, 10)))),
                              inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(drawing.id)],
                            expressions: [.init(field: .amount, formula: try ParameterFormula("rise", unit: .mm))])
        for feature in [drawing, stock] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first)
        let up = SIMD3<Double>(0, 0, 1)
        let cap = try await planarFace(on: original, normal: up, with: service)
        let hinges = try await namedHinges(on: cap, in: original, with: service)
        let source = try XCTUnwrap(hinges.first)
        let direction = simd_normalize(source.hinge.end - source.hinge.start)
        let profile = try rectangle(Point2(1, 2), Point2(4, 6))
        let normalOffset = -1.25
        let initialAngle = Double.pi / 6
        let frame = try source.hinge.frame(angle: 0)
        let inputs: [FeatureInput] = [.face(original.version, cap), .edge(original.version, source.key)]
        let expression = FeatureExpression(field: .planeAngle, formula: try ParameterFormula("hinge_angle", unit: .mm))
        let section = Feature(.sketch(.init(frame: frame, draft: profile, planeOffset: normalOffset, planeAngle: initialAngle)),
                              inputs: inputs, expressions: [expression])
        let tab = Feature(.extrude(.init(distance: 2)), inputs: [.profile(section.id)])
        for feature in [section, tab] { try await append(feature, to: history) }
        let tabVersion = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == tab.id }).version

        func check(_ part: PartEvaluation, height: Double, angle: Double) async throws {
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == section.id })
            XCTAssertTrue(record.isAngledSketch)
            XCTAssertEqual(record.inputs, inputs)
            XCTAssertEqual(record.expressions, [expression])
            guard case .sketch(let persisted) = record.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(try XCTUnwrap(persisted.planeAngle), angle, accuracy: 1e-9)
            XCTAssertEqual(persisted.planeOffset, normalOffset)
            let placed = try XCTUnwrap(part.sketches[section.id])
            let expectedOrigin = SIMD3(source.hinge.start.x, source.hinge.start.y, height)
            let expectedNormal = cos(angle) * up + sin(angle) * simd_cross(direction, up)
            let expectedPlacement = expectedOrigin + normalOffset * expectedNormal
            XCTAssertEqual(simd_distance(placed.supportFrame.origin, expectedOrigin), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.supportFrame.xDirection, direction), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.supportFrame.normal, expectedNormal), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.frame.origin, expectedPlacement), 0, accuracy: 1e-8)
            XCTAssertEqual(placed.solution.sketch.entities, profile.entities)
            XCTAssertEqual(part.active[tabVersion.bodyId], tabVersion)
            let body = try XCTUnwrap(part.versions[tabVersion])
            XCTAssertEqual(body.scene.properties.volume, 24, accuracy: 1e-7)
            _ = try await planarFace(on: body, normal: expectedNormal,
                                     offset: simd_dot(expectedPlacement, expectedNormal) + 2, with: service)
        }

        try await check(history.current, height: 10, angle: initialAngle)
        var revised = history.current.package
        revised.manifest.setParameters(try parameters(height: 17, angle: 30))
        let moved = try await history.prepare(revised)
        XCTAssertTrue(moved.downstreamProblems.isEmpty)
        try history.commit(moved)
        try await check(history.current, height: 17, angle: initialAngle)
        revised = history.current.package
        revised.manifest.setParameters(try parameters(height: 17, angle: -45))
        let rotated = try await history.prepare(revised)
        XCTAssertTrue(rotated.downstreamProblems.isEmpty)
        try history.commit(rotated)
        try await check(history.current, height: 17, angle: -Double.pi / 4)
        history.undo()
        try await check(history.current, height: 17, angle: initialAngle)
        history.redo()
        try await check(history.current, height: 17, angle: -Double.pi / 4)

        let file = try folder().appendingPathComponent("Named Angled Sketch.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try await check(try await history.prepareOpen(NativePackage.open(file)), height: 17, angle: -Double.pi / 4)
    }

    @MainActor
    func testUnavailableAngledSketchSupportBlocksUntilBothReferencesAreRepaired() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(12, 8)))),
                              inputs: [.datum(.xy)])
        let first = Feature(.extrude(.init(distance: 5)), inputs: [.profile(drawing.id)])
        let spare = Feature(.extrude(.init(distance: 13)), inputs: [.profile(drawing.id)])
        for feature in [drawing, first, spare] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == first.id })
        let backup = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == spare.id })
        let up = SIMD3<Double>(0, 0, 1)
        let cap = try await planarFace(on: original, normal: up, with: service)
        let spareCap = try await planarFace(on: backup, normal: up, with: service)
        let named = try await namedHinges(on: cap, in: original, with: service)
        let spareHinges = try await namedHinges(on: spareCap, in: backup, with: service)
        let source = try XCTUnwrap(named.first)
        let replacement = try XCTUnwrap(spareHinges.first)
        let authoredAngle = Double.pi / 3
        let frame = try source.hinge.frame(angle: authoredAngle)
        let draft = try rectangle(Point2(1, 1), Point2(4, 3))
        let inputs: [FeatureInput] = [.face(original.version, cap), .edge(original.version, source.key)]
        let angled = Feature(.sketch(.init(frame: frame, draft: draft, planeAngle: authoredAngle)), inputs: inputs)
        let extrude = Feature(.extrude(.init(distance: 2)), inputs: [.profile(angled.id)])
        for feature in [angled, extrude] { try await append(feature, to: history) }
        let output = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrude.id }).version
        let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == angled.id })

        func checkBlocked(_ part: PartEvaluation) {
            XCTAssertEqual(part.states[angled.id]?.title, "Blocked")
            XCTAssertEqual(part.blockedInput(for: angled.id)?.fields, [.support])
            XCTAssertEqual(part.states[extrude.id]?.title, "Blocked")
            XCTAssertEqual(part.package.manifest.features[index].inputs, inputs)
            XCTAssertNil(part.active[output.bodyId])
        }

        var suppressed = history.current.package
        let firstIndex = try XCTUnwrap(suppressed.manifest.features.firstIndex { $0.id == first.id })
        suppressed.manifest.features[firstIndex].enabled = false
        let plan = try await history.prepare(suppressed, deletingOrSuppressing: first.id)
        XCTAssertEqual(plan.downstreamProblems.map(\.id), [angled.id, extrude.id])
        checkBlocked(plan.result)
        XCTAssertEqual(history.current.active[output.bodyId], output)
        try history.commit(plan)

        let file = try folder().appendingPathComponent("Missing Hinge.maccad")
        try await NativePackage.save(history.current.package, to: file)
        checkBlocked(try await history.prepareOpen(NativePackage.open(file)))

        var repaired = history.current.package
        let newInputs: [FeatureInput] = [.face(backup.version, spareCap), .edge(backup.version, replacement.key)]
        repaired.manifest.features[index].inputs = newInputs
        try history.commit(try await history.prepare(repaired, editing: angled.id))
        let moved = try XCTUnwrap(history.current.sketches[angled.id])
        let expected = try replacement.hinge.frame(angle: authoredAngle)
        XCTAssertEqual(simd_distance(moved.supportFrame.origin, expected.origin), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(moved.supportFrame.normal, expected.normal), 0, accuracy: 1e-8)
        XCTAssertEqual(moved.solution.sketch.entities, draft.entities)
        XCTAssertEqual(history.current.package.manifest.features[index].inputs, newInputs)
        XCTAssertEqual(history.current.active[output.bodyId], output)
        history.undo()
        checkBlocked(history.current)
        history.redo()
        XCTAssertEqual(history.current.active[output.bodyId], output)
    }

    @MainActor
    func testMidplaneBetweenOpposingCapsPreservesSavedAxesAndRejectsInvalidPairs() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 8)))),
                              inputs: [.datum(.xy)])
        let first = Feature(.extrude(.init(distance: 10)), inputs: [.profile(drawing.id)])
        let other = Feature(.extrude(.init(distance: 10)), inputs: [.profile(drawing.id)])
        for feature in [drawing, first, other] { try await append(feature, to: history) }
        let body = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == first.id })
        let otherBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == other.id })
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await planarFace(on: body, normal: up, with: service)
        let bottom = try await planarFace(on: body, normal: -up, with: service)
        let side = try await planarFace(on: body, normal: SIMD3(-1, 0, 0), with: service)
        let coplanar = try await planarFace(on: otherBody, normal: up, with: service)

        let midplane = try await service.midplane(first: top, on: body.scene.solid, second: bottom, on: body.scene.solid)
        XCTAssertEqual(midplane.spacing, 10, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(midplane.frame.origin, SIMD3(0, 0, 5)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(midplane.frame.normal, up), 0, accuracy: 1e-8)
        let reversed = try await service.midplane(first: bottom, on: body.scene.solid, second: top, on: body.scene.solid)
        XCTAssertEqual(simd_distance(reversed.frame.origin, midplane.frame.origin), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(reversed.frame.normal, -up), 0, accuracy: 1e-8)

        let saved = SketchFrame(origin: SIMD3(8, 3, 0), xDirection: SIMD3(0, 1, 0), yDirection: SIMD3(-1, 0, 0))
        let preserved = try await service.midplane(first: bottom, on: body.scene.solid, second: top,
                                                    on: body.scene.solid, preserving: saved)
        XCTAssertEqual(simd_distance(preserved.frame.origin, SIMD3(8, 3, 5)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(preserved.frame.xDirection, saved.xDirection), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(preserved.frame.yDirection, saved.yDirection), 0, accuracy: 1e-8)

        for (key, solid) in [(side, body.scene.solid), (top, body.scene.solid), (coplanar, otherBody.scene.solid)] {
            do {
                _ = try await service.midplane(first: top, on: body.scene.solid, second: key, on: solid)
                XCTFail("Accepted a nonparallel or coincident midplane pair.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .reference)
                XCTAssertEqual(failure.fields, [.support])
            }
        }
    }

    @MainActor
    func testMidplaneFollowsBothObliqueSupportsAndPreservesTheDownstreamBody() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 8)))),
                              inputs: [.datum(.xy)])
        let first = Feature(.extrude(.init(distance: 10)), inputs: [.profile(drawing.id)])
        let second = Feature(.extrude(.init(distance: 4)), inputs: [.profile(drawing.id)])
        for feature in [drawing, first, second] { try await append(feature, to: history) }
        let firstStock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == first.id })
        let secondStock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == second.id })

        let angle = Double.pi / 6
        let x = SIMD3<Double>(1, 0, 0)
        let y = SIMD3<Double>(0, cos(angle), sin(angle))
        let normal = simd_cross(x, y)
        let rotation = SIMD3(angle, 0, 0)
        let firstTranslation = 50 * x + 17 * y + 2 * normal
        let secondTranslation = -50 * x - 9 * y + 38 * normal
        let firstMove = Feature(.transform(.init(rotation: rotation, translation: firstTranslation)),
                                inputs: [.target(firstStock.version)])
        let secondMove = Feature(.transform(.init(rotation: rotation, translation: secondTranslation)),
                                 inputs: [.target(secondStock.version)])
        for feature in [firstMove, secondMove] { try await append(feature, to: history) }
        let firstBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == firstMove.id })
        let secondBody = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == secondMove.id })
        let face1 = try await planarFace(on: firstBody, normal: normal, offset: 12, with: service)
        let face2 = try await planarFace(on: secondBody, normal: -normal, offset: -38, with: service)
        let analytic = try await service.midplane(first: face1, on: firstBody.scene.solid, second: face2, on: secondBody.scene.solid)
        XCTAssertEqual(analytic.spacing, 26, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(analytic.frame.origin, normal), 25, accuracy: 1e-8)

        let inPlaneOrigin = 5 * x + 8 * y
        let saved = SketchFrame(origin: inPlaneOrigin + 25 * normal, xDirection: y, yDirection: -x)
        let offset = -2.5
        let profile = try rectangle(Point2(1, 2), Point2(4, 6))
        let inputs: [FeatureInput] = [.face(firstBody.version, face1), .face(secondBody.version, face2)]
        let midplane = Feature(.sketch(.init(frame: saved, draft: profile, planeOffset: offset)), inputs: inputs)
        XCTAssertTrue(midplane.isMidplaneSketch)
        let downstream = Feature(.extrude(.init(distance: 2)), inputs: [.profile(midplane.id)])
        try await append(midplane, to: history)
        try await append(downstream, to: history)
        let version = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == downstream.id }).version

        func check(_ part: PartEvaluation, height: Double) async throws {
            XCTAssertEqual(part.active[version.bodyId], version)
            XCTAssertEqual(part.states[midplane.id], .valid)
            XCTAssertEqual(part.states[downstream.id], .valid)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == midplane.id })
            XCTAssertTrue(record.isMidplaneSketch)
            XCTAssertEqual(record.inputs, inputs)
            guard case .sketch(let parameters) = record.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(parameters.frame, saved)
            XCTAssertEqual(parameters.planeOffset, offset)
            let placed = try XCTUnwrap(part.sketches[midplane.id])
            let expectedSupport = inPlaneOrigin + height * normal
            let expectedPlacement = expectedSupport + offset * normal
            XCTAssertEqual(simd_distance(placed.supportFrame.origin, expectedSupport), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.supportFrame.xDirection, saved.xDirection), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.supportFrame.yDirection, saved.yDirection), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(placed.frame.origin, expectedPlacement), 0, accuracy: 1e-8)
            XCTAssertEqual(placed.solution.sketch.entities, profile.entities)
            let body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(body.scene.properties.volume, 24, accuracy: 1e-7)
            _ = try await planarFace(on: body, normal: normal, offset: height + offset + 2, with: service)
        }

        func move(_ feature: Feature, to translation: SIMD3<Double>) async throws {
            var modified = history.current.package
            let index = try XCTUnwrap(modified.manifest.features.firstIndex { $0.id == feature.id })
            modified.manifest.features[index].parameters = .transform(.init(rotation: rotation, translation: translation))
            let candidate = try await history.prepare(modified, editing: feature.id)
            XCTAssertTrue(candidate.downstreamProblems.isEmpty)
            try history.commit(candidate)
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

        let file = try folder().appendingPathComponent("Oblique Midplane.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try await check(try await history.prepareOpen(NativePackage.open(file)), height: 27)
    }

    @MainActor
    func testUnavailableMidplaneSupportStaysBlockedUntilThePairIsRepaired() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let drawing = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 16)))),
                              inputs: [.datum(.xy)])
        let first = Feature(.extrude(.init(distance: 4)), inputs: [.profile(drawing.id)])
        let second = Feature(.extrude(.init(distance: 10)), inputs: [.profile(drawing.id)])
        let spare = Feature(.extrude(.init(distance: 18)), inputs: [.profile(drawing.id)])
        for feature in [drawing, first, second, spare] { try await append(feature, to: history) }

        func top(_ feature: Feature) async throws -> FeatureInput {
            let body = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == feature.id })
            let key = try await planarFace(on: body, normal: SIMD3(0, 0, 1), with: service)
            return .face(body.version, key)
        }

        let anchor = try await top(first)
        let removed = try await top(second)
        let replacement = try await top(spare)
        let inputs = [anchor, removed]
        let support = SketchFrame(.xy).offsetAlongNormal(by: 7)
        let profile = try rectangle(Point2(2, 4), Point2(6, 10))
        let middle = Feature(.sketch(.init(frame: support, draft: profile, planeOffset: -1.25)), inputs: inputs)
        let downstream = Feature(.extrude(.init(distance: 1)), inputs: [.profile(middle.id)])
        try await append(middle, to: history)
        try await append(downstream, to: history)
        let version = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == downstream.id }).version
        let middleIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == middle.id })

        func checkBlocked(_ part: PartEvaluation) {
            XCTAssertEqual(part.states[middle.id]?.title, "Blocked")
            XCTAssertEqual(part.blockedInput(for: middle.id)?.fields, [.support])
            XCTAssertEqual(part.states[downstream.id]?.title, "Blocked")
            XCTAssertEqual(part.package.manifest.features[middleIndex].inputs, inputs)
            XCTAssertNil(part.active[version.bodyId])
        }

        var suppressed = history.current.package
        let secondIndex = try XCTUnwrap(suppressed.manifest.features.firstIndex { $0.id == second.id })
        suppressed.manifest.features[secondIndex].enabled = false
        let candidate = try await history.prepare(suppressed, deletingOrSuppressing: second.id)
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [middle.id, downstream.id])
        checkBlocked(candidate.result)
        XCTAssertEqual(history.current.active[version.bodyId], version)
        try history.commit(candidate)

        let file = try folder().appendingPathComponent("Missing Midplane Support.maccad")
        try await NativePackage.save(history.current.package, to: file)
        checkBlocked(try await history.prepareOpen(NativePackage.open(file)))

        var repaired = history.current.package
        repaired.manifest.features[middleIndex].inputs = [anchor, replacement]
        try history.commit(try await history.prepare(repaired, editing: middle.id))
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

    private func persistentVertex(on body: EvaluatedBody, at world: SIMD3<Double>) throws -> FeatureInput {
        let mesh = body.scene.mesh
        let ordinal = try XCTUnwrap(mesh.vertexReferences.keys.first {
            simd_distance(mesh.worldPoint(mesh.corners[Int($0) - 1]), world) < 1e-5
        }, "Expected a persistent model vertex at \(world).")
        return .vertex(body.version, try XCTUnwrap(mesh.vertexReferences[ordinal]))
    }

    @MainActor
    func testThreeVertexSketchReplaysAnObliquePlaneAndNamedOffsetThroughHistoryAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)])
        for feature in [outline, stock] { try await append(feature, to: history) }
        let original = try XCTUnwrap(history.current.bodies.first)

        func offsetParameter(_ offset: Double) throws -> DocumentParameter {
            try .init(name: "stand_off", kind: .length, formula: .init("\(offset) mm", unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters(try [offsetParameter(2)])
        try history.commit(try await history.prepare(setup))

        let origin = SIMD3<Double>(30, 0, 0)
        let xCorner = SIMD3<Double>(0, 0, 10)
        let sideCorner = SIMD3<Double>(30, 20, 0)
        let supports = try [origin, xCorner, sideCorner].map { try persistentVertex(on: original, at: $0) }
        let initialFrame = SketchFrame(origin: origin, xDirection: simd_normalize(xCorner - origin),
                                       yDirection: SIMD3(0, 1, 0))
        let profile = try rectangle(Point2(-6, 4), Point2(-2, 10))
        let expression = FeatureExpression(field: .planeOffset, formula: try ParameterFormula("stand_off", unit: .mm))
        let placed = Feature(.sketch(.init(frame: initialFrame, draft: profile, planeOffset: 2)),
                             inputs: supports, expressions: [expression])
        let extrusion = Feature(.extrude(.init(distance: 3)), inputs: [.profile(placed.id)])
        for feature in [placed, extrusion] { try await append(feature, to: history) }
        let result = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id }).version

        func check(_ part: PartEvaluation, height: Double, offset: Double) async throws {
            XCTAssertEqual(part.states[placed.id], .valid)
            XCTAssertEqual(part.states[extrusion.id], .valid)
            XCTAssertEqual(part.active[result.bodyId], result)
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == placed.id })
            XCTAssertTrue(saved.isThreeVertexSketch)
            XCTAssertEqual(saved.inputs, supports)
            XCTAssertEqual(saved.expressions, [expression])
            guard case .sketch(let parameters) = saved.parameters else { return XCTFail("Expected a sketch.") }
            XCTAssertEqual(parameters.frame, initialFrame)
            XCTAssertEqual(parameters.planeOffset, offset)

            let evaluated = try XCTUnwrap(part.sketches[placed.id])
            let x = simd_normalize(SIMD3(-30, 0, height))
            let y = SIMD3<Double>(0, 1, 0)
            let normal = simd_cross(x, y)
            let position = origin + offset * normal
            XCTAssertEqual(evaluated.supportFrame.origin, origin)
            XCTAssertEqual(simd_distance(evaluated.supportFrame.xDirection, x), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(evaluated.supportFrame.yDirection, y), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(evaluated.frame.origin, position), 0, accuracy: 1e-8)
            XCTAssertEqual(evaluated.solution.sketch.entities, profile.entities)

            let body = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(body.scene.properties.volume, 72, accuracy: 1e-7)
            _ = try await planarFace(on: body, normal: normal, offset: simd_dot(position, normal) + 3, with: service)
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

        let file = try folder().appendingPathComponent("Three Vertex Plane.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try await check(try await history.prepareOpen(NativePackage.open(file)), height: 18, offset: -1.5)
        let manifest = try Data(contentsOf: file.appendingPathComponent("manifest.json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let features = try XCTUnwrap(json["features"] as? [[String: Any]])
        let inputs = try XCTUnwrap(features[2]["inputs"] as? [[String: String]])
        XCTAssertEqual(inputs.map { $0["role"] }, ["vertex", "vertex", "vertex"])
        XCTAssertEqual(inputs.map { $0["subshapeType"] }, ["vertex", "vertex", "vertex"])
    }

    @MainActor
    func testThreeVertexSketchRejectsInvalidInputsAndRepairsOnlyTheUnavailableSlot() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let history = PartHistory(evaluator: evaluator)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let first = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)])
        let second = Feature(.extrude(.init(distance: 16)), inputs: [.profile(outline.id)])
        for feature in [outline, first, second] { try await append(feature, to: history) }
        let stock = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == first.id })
        let spare = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == second.id })
        let origin = try persistentVertex(on: stock, at: .zero)
        let x = try persistentVertex(on: stock, at: SIMD3(0, 0, 10))
        let side = try persistentVertex(on: spare, at: SIMD3(30, 20, 16))
        let collinear = try persistentVertex(on: spare, at: SIMD3(0, 0, 16))
        let coincident = try persistentVertex(on: spare, at: .zero)
        for (invalid, invalidIndex) in [([origin, x, collinear], 2), ([origin, coincident, side], 1)] {
            do {
                _ = try await evaluator.vertexSketchFrame(supports: invalid, in: history.current)
                XCTFail("Expected the vertex geometry to be rejected.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .reference)
                XCTAssertEqual(failure.fields, [.vertices])
                XCTAssertEqual(failure.inputIndex, invalidIndex)
            }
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
        let profile = try rectangle(Point2(1, 2), Point2(5, 8))
        let sketch = Feature(.sketch(.init(frame: supportFrame, draft: profile)), inputs: originalInputs)
        let extrusion = Feature(.extrude(.init(distance: 2)), inputs: [.profile(sketch.id)])
        for feature in [sketch, extrusion] { try await append(feature, to: history) }
        let result = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id }).version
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
        let file = try folder().appendingPathComponent("Missing Plane Side.maccad")
        try await NativePackage.save(history.current.package, to: file)
        checkBlocked(try await history.prepareOpen(NativePackage.open(file)))

        var repaired = history.current.package
        let replacement = try persistentVertex(on: stock, at: SIMD3(0, 20, 0))
        repaired.manifest.features[sketchIndex].inputs[2] = replacement
        try history.commit(try await history.prepare(repaired, editing: sketch.id))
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

    @MainActor
    func testFaceSketchPlaneOffsetUsesTheUpdatedSupportNormal() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let stockProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 16)))),
                                   inputs: [.datum(.xy)])
        try await append(stockProfile, to: history)
        let stock = Feature(.extrude(.init(distance: 5)), inputs: [.profile(stockProfile.id)])
        try await append(stock, to: history)
        let seed = try XCTUnwrap(history.current.bodies.first)
        let transform = Feature(.transform(.init()), inputs: [.target(seed.version)])
        try await append(transform, to: history)
        let movedStock = try XCTUnwrap(history.current.bodies.first)
        var cap: (String, SketchFrame)?
        let mesh = movedStock.scene.mesh
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let frame = try await service.frame(of: key, on: movedStock.scene.solid)
            if frame.normal.z > 0.99 { cap = (key, frame); break }
        }
        let (face, support) = try XCTUnwrap(cap)
        let offset = -2.0
        let shelf = Feature(.sketch(.init(frame: support, draft: try rectangle(.zero, Point2(4, 2)), planeOffset: offset)),
                            inputs: [.face(movedStock.version, face)])
        try await append(shelf, to: history)
        let sweep = Feature(.extrude(.init(distance: 2)), inputs: [.profile(shelf.id)])
        try await append(sweep, to: history)
        let first = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == sweep.id })
        XCTAssertEqual(history.current.sketches[shelf.id]?.frame.origin, SIMD3(0, 0, 3))
        XCTAssertEqual(first.scene.properties.minimum.z, 3, accuracy: 1e-8)
        XCTAssertEqual(first.scene.properties.maximum.z, 5, accuracy: 1e-8)

        let angle = Double.pi / 3
        let translation = SIMD3<Double>(13, 17, 19)
        let normal = SIMD3(0, -sin(angle), cos(angle))
        let y = SIMD3(0, cos(angle), sin(angle))
        let pointOnSupport = translation + 5 * normal
        let expectedSupport = support.origin - simd_dot(support.origin - pointOnSupport, normal) * normal
        let expectedOrigin = expectedSupport + offset * normal
        let expectedMinimum = expectedOrigin + SIMD3(0, 2 * normal.y, 0)
        let expectedMaximum = expectedOrigin + SIMD3(4, 2 * y.y, 2 * y.z + 2 * normal.z)
        var changed = history.current.package
        let index = try XCTUnwrap(changed.manifest.features.firstIndex { $0.id == transform.id })
        changed.manifest.features[index].parameters = .transform(.init(rotation: SIMD3(angle, 0, 0), translation: translation))
        let candidate = try await history.prepare(changed, editing: transform.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)

        func checkRotatedPart(_ part: PartEvaluation) throws {
            let evaluation = try XCTUnwrap(part.sketches[shelf.id])
            XCTAssertEqual(simd_distance(evaluation.supportFrame.origin, expectedSupport), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(evaluation.frame.origin, expectedOrigin), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(evaluation.frame.normal, normal), 0, accuracy: 1e-8)
            let body = try XCTUnwrap(part.bodies.first { $0.id == first.id })
            XCTAssertEqual(body.version, first.version)
            XCTAssertEqual(body.scene.properties.volume, 16, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(body.scene.properties.minimum, expectedMinimum), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(body.scene.properties.maximum, expectedMaximum), 0, accuracy: 1e-8)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == shelf.id })
            guard case .sketch(let sketch) = record.parameters else { return XCTFail("Expected an offset sketch.") }
            XCTAssertEqual(record.inputs, shelf.inputs)
            XCTAssertEqual(sketch.frame, support)
            XCTAssertEqual(sketch.planeOffset, offset)
        }
        try checkRotatedPart(history.current)
        let file = try folder().appendingPathComponent("Rotated Offset.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try checkRotatedPart(try await history.prepareOpen(NativePackage.open(file)))
    }

    @MainActor
    func testParameterRenamePreservesLinkedGeometryAndShowsDownstreamUses() async throws {
        let geometry = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let stock = try DocumentParameter(name: "stock_width", kind: .length, formula: .init("20 mm", unit: .mm))
        let wall = try DocumentParameter(name: "wall", kind: .length, formula: .init("stock_width / 4", unit: .mm))
        var package = history.current.package
        package.manifest.setParameters([stock, wall])
        try history.commit(try await history.prepare(package))

        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(20, 10), dimensioned: true)
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length })
        let profile = try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(.scalar(width.id)), formula: .init("stock_width", unit: .mm))])
        try await append(profile, to: history)
        let extrude = try Feature(.extrude(.init(distance: 6)), inputs: [.profile(profile.id)],
                                  expressions: [.init(field: .amount, formula: .init("wall + 1 mm", unit: .mm))])
        try await append(extrude, to: history)
        let stockBody = try XCTUnwrap(history.current.bodies.first)
        let move = Feature(.transform(.init(translation: SIMD3(3, 0, 0))), inputs: [.target(stockBody.version)])
        try await append(move, to: history)
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openCopy(history.current.package).value
        let body = try XCTUnwrap(document.part.bodies.first)
        let original = document.part.package.manifest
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
        await waitForWorker(document)
        XCTAssertNil(failure)
        let actual = document.part.package.manifest
        XCTAssertEqual(actual.revision, original.revision + 1)
        XCTAssertEqual(try actual.parameterValues()["part_width"]?.value, 20)
        XCTAssertEqual(actual.features[0].expressions.first?.formula.text, "part_width")
        XCTAssertEqual(actual.features[1].expressions.first?.formula.text, "wall + 1 mm")
        XCTAssertEqual(actual.parameters?.last?.formula.text, "part_width / 4")
        let unchangedBody = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(unchangedBody.id, body.id)
        XCTAssertEqual(unchangedBody.scene.mesh.id, body.scene.mesh.id)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.parameters, original.parameters)
        XCTAssertEqual(document.part.package.manifest.features[0].expressions, original.features[0].expressions)
        document.redo()

        let file = directory.appendingPathComponent("Renamed Parameters.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await reopened.openPart(file).value
        XCTAssertEqual(try reopened.part.package.manifest.parameterUsage()["part_width"], usage)
        XCTAssertEqual(reopened.part.bodies.first?.id, body.id)
        XCTAssertEqual(try XCTUnwrap(reopened.part.bodies.first).scene.properties.volume, 1200, accuracy: 1e-6)
    }

    @MainActor
    func testSketchExtendPreviewCancelsAndAppliesAsOneUndoStep() async throws {
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        let line = SketchEntity(.line(.zero, Point2(12, 0)))
        let boundary = SketchEntity(.line(Point2(20, 0), Point2(20, 8)))
        let length = SketchConstraint(.length, [SketchRef(line.id, .entity)], .scalar(12))
        let fixed = SketchConstraint(.fixPoint, [SketchRef(line.id, .start)], .point(.zero))
        let draft = SketchDraft(entities: [line, boundary], constraints: [fixed, length])
        let field = SketchDimensionField.scalar(length.id)
        let formula = try ParameterFormula("12 mm", unit: .mm)
        document.showSketch(SketchSession(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft,
                                          dimensionFormulas: [field: formula]))
        XCTAssertEqual(CommandSearch.Command.matching("extend", in: document).first, .sketchTool(.extend))
        document.sketchTools.choose(.extend)
        let endpoint = SketchRef(line.id, .end)
        try document.stageSketchExtension(at: endpoint)
        XCTAssertEqual(document.sketchTools.pendingExtend?.releasedConstraints, [length])
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertFalse(document.canUndo)

        document.cancelCommand()
        XCTAssertNil(document.sketchTools.pendingExtend)
        XCTAssertEqual(document.sketchTools.tool, .extend)
        XCTAssertEqual(document.sketch?.draft, draft)

        try document.stageSketchExtension(at: endpoint)
        document.extendSketch(try XCTUnwrap(document.sketchTools.pendingExtend), releasingConstraints: true)
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(document.error)
        XCTAssertNil(document.sketchTools.pendingExtend)
        let solved = try XCTUnwrap(document.sketch?.draft.entities.first { $0.id == line.id })
        let newEnd = try XCTUnwrap(solved.curve.point(.end))
        XCTAssertEqual(simd_distance(newEnd, Point2(20, 0)), 0, accuracy: 1e-8)
        XCTAssertNil(document.sketch?.dimensionFormulas[field])
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == fixed.id }, fixed)

        document.undo()
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[field], formula)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft.entities.first { $0.id == line.id }, solved)
    }

    @MainActor
    func testFeatureMoveReviewCanReturnCancelAndApplyOneHistoryEdit() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(30, 20)))),
                              inputs: [.datum(.xy)], name: "Stock Profile")
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)], name: "Stock Extrusion")
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let earlier = Feature(.transform(.init(translation: SIMD3(3, 0, 0))), inputs: [.target(stock.version)],
                              name: "First Move")
        let later = Feature(.transform(.init(translation: SIMD3(0, 4, 0))), inputs: [.target(stock.version)],
                            name: "Second Move")
        try await append(earlier, to: history)
        var package = history.current.package
        package.manifest.features.append(later)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(package).value
        document.selectFeature(later.id)
        let baseline = document.part.package.manifest

        XCTAssertTrue(document.canMoveSelectedFeature)
        XCTAssertEqual(CommandSearch.Command.matching("move feature in history", in: document).first, .featureMove)
        document.beginFeatureMove()
        XCTAssertFalse(document.canUndo)
        XCTAssertFalse(document.canPickInViewport)
        document.setFeatureMoveDestination(1)
        XCTAssertNil(document.featureMove?.destination, "The move cannot precede its target extrusion.")
        document.setFeatureMoveDestination(2)
        document.previewFeatureMove()
        await waitForWorker(document)
        XCTAssertTrue(document.canReturnToEditorFromReview)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [earlier.id])
        XCTAssertEqual(document.displayPart.blockingReference(for: earlier.id)?.featureID, later.id)
        XCTAssertEqual(document.visibleGeometry.first?.version, BodyVersion(stock.id, later.id))

        document.setReviewView(.current)
        XCTAssertEqual(document.visibleGeometry.first?.version, BodyVersion(stock.id, earlier.id))
        document.returnToEditorFromReview()
        XCTAssertEqual(document.featureMove?.destination, 2)
        XCTAssertNil(document.confirmation)
        XCTAssertNil(document.preview)
        document.previewFeatureMove()
        await waitForWorker(document)
        XCTAssertNotNil(document.confirmation)
        document.cancelEditing()
        XCTAssertNil(document.featureMove)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)

        document.beginFeatureMove()
        document.setFeatureMoveDestination(2)
        document.previewFeatureMove()
        await waitForWorker(document)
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

    @MainActor
    func testFeatureInsertionAuthorsHoleOnHistoricalBodyAndReviewsFullReplay() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(40, 25)))),
                              inputs: [.datum(.xy)], name: "Stock Profile")
        let extrusion = Feature(.extrude(.init(distance: 12)), inputs: [.profile(profile.id)], name: "Stock")
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await planarFace(on: stock, normal: SIMD3(0, 0, 1), offset: 12, with: geometry)
        let move = Feature(.transform(.init(translation: SIMD3(20, 0, 0))), inputs: [.target(stock.version)],
                           name: "Move Stock")
        try await append(move, to: history)
        let padProfile = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                              draft: try rectangle(Point2(200, 0), Point2(220, 10)))),
                                 inputs: [.datum(.xy)], name: "Remote Profile")
        let pad = Feature(.extrude(.init(distance: 3)), inputs: [.profile(padProfile.id)], name: "Remote Pad")
        try await append(padProfile, to: history)
        try await append(pad, to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        let movedVersion = BodyVersion(stock.id, move.id)

        document.selectFeature(move.id)
        XCTAssertEqual(CommandSearch.Command.matching("insert before", in: document).first, .featureInsert)
        document.beginFeatureInsertion()
        XCTAssertEqual(document.visibleGeometry.first?.version, stock.version)
        XCTAssertEqual(document.camera.center.x, 20, accuracy: 1e-6)
        XCTAssertTrue(document.canStartFeature)
        XCTAssertFalse(document.canUndo)
        document.cancelEditing()
        XCTAssertEqual(document.selectedFeature, move.id)
        XCTAssertEqual(document.visibleGeometry.first?.version, movedVersion)

        document.beginFeatureInsertion()
        document.select(.init(kind: .face, version: stock.version, key: top), additive: false,
                        generation: document.viewportGeneration)
        XCTAssertTrue(document.canBegin(.hole))
        document.beginCommand(.hole)
        await waitForWorker(document)
        let hole = try XCTUnwrap(document.command?.id)
        document.changeCommand {
            $0.hole?.diameter = "4 mm"
            $0.hole?.depthKind = .throughAll
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.preview?.insertionContinuation, move.id)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.confirmation?.downstreamProblems.count, 0)
        XCTAssertEqual(document.visibleGeometry.first?.version, movedVersion)
        let proposed = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(proposed.scene.properties.minimum.x, 20, accuracy: 1e-6)
        XCTAssertEqual(proposed.scene.properties.volume, 12000 - 48 * .pi, accuracy: 1e-6)
        XCTAssertEqual(document.camera.center.x, 120, accuracy: 1e-6)
        XCTAssertTrue(document.canFitContinuation())
        document.fitContinuation()
        XCTAssertEqual(document.camera.center.x, 40, accuracy: 1e-6)
        document.setReviewView(.current)
        XCTAssertEqual(document.camera.center.x, 40, accuracy: 1e-6)
        let current = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(current.scene.properties.volume, 12000, accuracy: 1e-6)
        document.keepChange()
        XCTAssertNil(document.featureInsertion)
        XCTAssertEqual(document.selectedFeature, hole)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [profile.id, extrusion.id, hole, move.id, padProfile.id, pad.id])
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == move.id }?.inputs,
                       [.target(BodyVersion(stock.id, hole))])
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.redo()
        XCTAssertEqual(document.part.active[stock.id], movedVersion)
    }

    @MainActor
    func testSketchFilletPreviewKeepsTheDraftAndAppliesOneUndoableCorner() async throws {
        var draft = SketchDraft()
        let lines = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let feature = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(feature, to: history)
        var package = history.current.package
        package.manifest.setParameters([.init(name: "corner_radius", kind: .length,
                                              formula: try ParameterFormula("5 mm", unit: .mm))])
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(package).value
        document.selectFeature(feature.id)
        document.editSelected()
        let before = try XCTUnwrap(document.sketch?.draft)

        document.beginSketchFillet()
        document.pickSketchFilletLine(lines[0])
        document.pickSketchFilletLine(lines[1])
        document.previewSketchFillet()
        await waitForWorker(document)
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
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)
        let preview = try XCTUnwrap(document.sketchFillet?.review)
        XCTAssertTrue(preview.releasedConstraints.isEmpty)
        XCTAssertEqual(preview.removed.count, 2)
        XCTAssertEqual(preview.preview.session.degreesOfFreedom, 0)

        document.setSketchFilletRadius("45 mm")
        XCTAssertFalse(document.canApplySketchFillet)
        document.previewSketchFillet()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchFillet)
        XCTAssertTrue(document.error?.contains("smaller radius") == true, document.error ?? "")
        document.cancelCommand()
        XCTAssertNil(document.sketchFillet)
        XCTAssertEqual(document.sketch?.draft, before)

        document.beginSketchFillet()
        document.pickSketchFilletLine(lines[2])
        document.pickSketchFilletLine(lines[3])
        document.setSketchFilletRadius("corner_radius")
        document.previewSketchFillet()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchFillet, document.error ?? "")
        let newID = try XCTUnwrap(document.sketchFillet?.review?.preview.created.first)
        document.applySketchFillet()
        XCTAssertNil(document.sketchFillet)
        XCTAssertEqual(document.sketch?.draft.entities.map(\.id), lines + [newID])
        XCTAssertEqual(document.sketch?.dimensionFormulas.values.map(\.text), ["corner_radius"])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, newID)
        XCTAssertEqual(document.sketch?.degreesOfFreedom, 0)
    }

    @MainActor
    func testSketchMirrorPreviewChecksExistingSolidAndUndoKeepsCopiedIdentity() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(30, 20))
        let axis = SketchEntity(.line(Point2(15, 0), Point2(15, 20)), construction: true)
        let invalidAxis = SketchEntity(.line(Point2(4.5, 0), Point2(4.5, 20)), construction: true)
        draft.entities += [axis, invalidAxis]
        let hole = try draft.positionedCircle(center: Point2(8, 10), radius: 3)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrude, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectFeature(sketch.id)
        document.editSelected()
        let before = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(.init(hole, .entity), additive: false)
        XCTAssertEqual(CommandSearch.Command.matching("mirror sketch", in: document).first, .sketchMirror)
        document.beginSketchMirror()
        document.chooseSketchMirrorAxis(invalidAxis.id)
        document.previewSketchMirror()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchMirror)
        XCTAssertTrue(document.error?.contains("Extrude") == true, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)

        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchMirror, document.error ?? "")
        XCTAssertEqual(document.sketch?.draft, before)
        document.cancelCommand()
        XCTAssertNil(document.sketchMirror)
        XCTAssertFalse(document.canUndo)

        document.beginSketchMirror()
        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await waitForWorker(document)
        let preview = try XCTUnwrap(document.sketchMirror?.preview)
        let copy = try XCTUnwrap(preview.created.first)
        document.applySketchMirror()
        XCTAssertNil(document.sketchMirror)
        XCTAssertEqual(document.sketchTools.selection, [.init(copy, .entity)])
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertTrue(document.sketch?.draft.entities.contains { $0.id == copy } == true)
        document.finishSketch()
        await waitForWorker(document)
        let updated = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(updated.version, original.version)
        XCTAssertEqual(updated.scene.properties.volume, (600 - 18 * .pi) * 8, accuracy: 1e-7)
    }

    @MainActor
    func testSketchPasteKeepsInternalConstraintsAndSameDocumentFormulas() async throws {
        let service = geometry
        let frame = SketchFrame(.xy)
        func setParameters(on document: SceneDocument, width: Int, origin: Int) async throws {
            let parameters = try [("stock_width", width), ("stock_origin", origin)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
            document.applyParameters(parameters, onReady: {}, onError: { XCTFail($0) })
            await waitForWorker(document)
        }
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        try await setParameters(on: document, width: 24, origin: 7)
        let baseline = document.part.package.manifest
        let originalAnchor = Point2(7, -6)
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
        XCTAssertEqual(payload.dimensionFormulas, originalFormulas)
        XCTAssertFalse(document.canUndo)

        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: originalAnchor)
        await waitForWorker(document)
        XCTAssertNil(document.sketchPaste?.preview)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketch?.draft, original)
        document.cancelSketchPaste()

        let target = Point2(80, 36)
        document.beginSketchPaste(payload)
        document.placeSketchPaste(at: target)
        await waitForWorker(document)
        let preview = try XCTUnwrap(document.sketchPaste?.preview, document.error ?? "Expected a paste preview")
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.part.package.manifest, baseline)

        func checkCopy(in draft: SketchDraft, ownedBy ids: Set<CADID>, at anchor: Point2) throws -> (fixed: CADID, width: CADID) {
            let lines = draft.entities.filter { ids.contains($0.id) }
            XCTAssertEqual(lines.count, 4)
            XCTAssertTrue(ids.isDisjoint(with: rectangleIDs))
            let firstLine = try XCTUnwrap(lines.first)
            let references = draft.constraints.filter { constraint in
                constraint.refs.contains { $0.entityId.map(ids.contains) == true }
            }
            XCTAssertEqual(references.count, internalIDs.count)
            XCTAssertTrue(internalIDs.isDisjoint(with: references.map(\.id)))
            XCTAssertTrue(references.flatMap(\.refs).allSatisfy { $0.entityId.map(ids.contains) == true })
            let start = try XCTUnwrap(firstLine.curve.point(.start))
            let end = try XCTUnwrap(firstLine.curve.point(.end))
            XCTAssertEqual(simd_distance(start, anchor), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(end, anchor + Point2(24, 0)), 0, accuracy: 1e-8)
            let fixedCorner = try XCTUnwrap(references.first { $0.kind == .fixPoint })
            let fixedWidth = try XCTUnwrap(references.first { $0.kind == .length && $0.refs.first?.entityId == firstLine.id })
            XCTAssertEqual(fixedCorner.value, .point(anchor))
            XCTAssertEqual(fixedWidth.value, .scalar(24))
            return (fixedCorner.id, fixedWidth.id)
        }

        let copy = try checkCopy(in: preview.session.draft, ownedBy: preview.created, at: target)
        document.applySketchPaste()
        XCTAssertNil(document.sketchPaste)
        let pasted = try XCTUnwrap(document.sketch?.draft)
        let formulas = try XCTUnwrap(document.sketch?.dimensionFormulas)
        XCTAssertEqual(formulas[.scalar(copy.width)], widthFormula)
        let movedOrigin = try XCTUnwrap(formulas[.coordinate(copy.fixed, 0)])
        XCTAssertEqual(try movedOrigin.references(), ["stock_origin"])
        let newX = try movedOrigin.evaluate(as: .length) { name in try XCTUnwrap(document.parameterValues[name]) }
        XCTAssertEqual(newX, target.x, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.sketch?.draft, original)
        XCTAssertEqual(document.sketch?.dimensionFormulas, originalFormulas)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, pasted)
        XCTAssertEqual(document.sketch?.dimensionFormulas, formulas)

        let other = SceneDocument(geometry: service, recoveryRoot: try folder())
        try await setParameters(on: other, width: 40, origin: 30)
        other.showSketch(.init(frame: frame, support: .datum(.xy)))
        let foreignTarget = Point2(16, 30)
        other.beginSketchPaste(payload)
        other.placeSketchPaste(at: foreignTarget)
        await waitForWorker(other)
        let foreign = try XCTUnwrap(other.sketchPaste?.preview, other.error ?? "Expected a paste preview")
        _ = try checkCopy(in: foreign.session.draft, ownedBy: foreign.created, at: foreignTarget)
        XCTAssertTrue(foreign.created.isDisjoint(with: preview.created))
        other.applySketchPaste()
        XCTAssertEqual(other.sketch?.dimensionFormulas, [:])
        XCTAssertEqual(other.sketch?.draft, foreign.session.draft)
    }

    @MainActor
    func testSketchMoveRetainsFormulasLinkedOutlineAndExtrudedBodyThroughReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let parameters = try [("stock_width", 60), ("stock_x", 7), ("stock_y", -6), ("wall_width", 3)].map { name, value in
            try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        var package = history.current.package
        package.manifest.setParameters(parameters)
        try history.commit(try await history.prepare(package))

        var draft = SketchDraft()
        let originalAnchor = Point2(7, -6)
        let lines = try draft.rectangle(originalAnchor, Point2(67, 34), dimensioned: true)
        let seed = try XCTUnwrap(lines.first)
        let fixed = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint })
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs.first?.entityId == seed })
        let guide = SketchEntity(.line(Point2(-15, 0), Point2(-15, 10)), construction: true)
        draft.entities.append(guide)
        draft = try draft.linkedOffsetOutline(from: seed, distance: 3, outward: false).draft
        let link = try XCTUnwrap(draft.outlineOffsets.first)
        let widthFormula = try ParameterFormula("stock_width", unit: .mm)
        let wallFormula = try ParameterFormula("wall_width", unit: .mm)
        let xField = SketchDimensionField.coordinate(fixed.id, 0)
        let yField = SketchDimensionField.coordinate(fixed.id, 1)
        let profile = try Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                                  expressions: [.init(field: .sketchDimension(.scalar(width.id)), formula: widthFormula),
                                                .init(field: .sketchDimension(xField), formula: .init("stock_x", unit: .mm)),
                                                .init(field: .sketchDimension(yField), formula: .init("stock_y", unit: .mm)),
                                                .init(field: .sketchDimension(.outlineOffset(link.id)), formula: wallFormula)])
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)])
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let originalBody = try XCTUnwrap(history.current.bodies.first)
        XCTAssertEqual(originalBody.scene.properties.volume, 4512, accuracy: 1e-7)
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        document.selectFeature(profile.id)
        document.editSelected()
        let before = try XCTUnwrap(document.sketch)
        for id in lines { document.sketchTools.select(.init(id, .entity), additive: true) }

        XCTAssertTrue(document.canBeginSketchMove)
        document.beginSketchMove()
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        document.setSketchMoveCoordinate("-9 mm", axis: 1)
        document.previewSketchMove()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        let preview = try XCTUnwrap(document.sketchMove?.preview)
        XCTAssertEqual(document.sketchMove?.volumeChanges.isEmpty, true)
        XCTAssertEqual(preview.source, Set(lines + link.outputIDs))
        XCTAssertTrue(preview.created.isEmpty)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertEqual(document.part.package.manifest, baseline)

        let shift = Point2(18, -9)
        let movedAnchor = originalAnchor + shift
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
                    XCTAssertEqual(simd_distance(movedPoint, previousPoint + shift), 0, accuracy: 1e-8)
                }
            }
        }
        try checkDraft(preview.session.draft)
        XCTAssertEqual(preview.session.dimensionFormulas[.scalar(width.id)], widthFormula)
        XCTAssertEqual(preview.session.dimensionFormulas[.outlineOffset(link.id)], wallFormula)
        for (field, name, expected) in [(xField, "stock_x", movedAnchor.x), (yField, "stock_y", movedAnchor.y)] {
            let formula = try XCTUnwrap(preview.session.dimensionFormulas[field])
            XCTAssertEqual(try formula.references(), [name])
            let coordinate = try formula.evaluate(as: .length) { try XCTUnwrap(document.parameterValues[$0]) }
            XCTAssertEqual(coordinate, expected, accuracy: 1e-8)
        }

        document.setSketchMoveCoordinate("150000 mm", axis: 0)
        XCTAssertFalse(document.canApplySketchMove)
        document.previewSketchMove()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchMove)
        XCTAssertEqual(document.sketchMove?.preview?.session.draft, preview.session.draft)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        document.previewSketchMove()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        document.applySketchMove()
        XCTAssertNil(document.sketchMove)
        XCTAssertEqual(Set(document.sketchTools.selection.compactMap(\.entityId)), Set(lines))
        XCTAssertTrue(document.canUndo)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.sketch?.draft, before.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, before.dimensionFormulas)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, preview.session.draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, preview.session.dimensionFormulas)
        document.finishSketch()
        await waitForWorker(document)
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
                XCTAssertEqual(simd_distance(actual, original + worldShift), 0, accuracy: 1e-7)
            }
        }
        try checkSolid(document.part)
        document.undo()
        XCTAssertEqual(document.part.bodies.first?.scene.properties.minimum, originalBody.scene.properties.minimum)
        document.redo()
        try checkSolid(document.part)
        let file = try folder().appendingPathComponent("Moved Outline.maccad")
        try await NativePackage.save(document.part.package, to: file)
        try checkSolid(try await history.prepareOpen(NativePackage.open(file)))
    }

    @MainActor
    func testSketchMoveReportsDownstreamHoleVolumeChangeBeforeApply() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        var draft = SketchDraft()
        let lines = try draft.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        let extrusion = Feature(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)])
        try await append(profile, to: history)
        try await append(extrusion, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let end = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let frame = try await service.frame(of: end, on: stock.scene.solid)
        let fromOrigin = SIMD3<Double>(30, 25, 8) - frame.origin
        let center = Point2(simd_dot(fromOrigin, frame.xDirection), simd_dot(fromOrigin, frame.yDirection))
        let hole = Feature(.hole(try .init(frame: frame, center: center, diameter: 8, depth: .blind(4))),
                           inputs: [.target(stock.version), .face(stock.version, end)])
        try await append(hole, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let originalVolume = 60 * 40 * 8 - 64 * Double.pi
        let circularCap = 16 * acos(3.0 / 4) - 3 * sqrt(7.0)
        let newVolume = originalVolume + 4 * circularCap
        XCTAssertEqual(original.scene.properties.volume, originalVolume, accuracy: 1e-7)

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        document.selectFeature(profile.id)
        document.editSelected()
        let before = try XCTUnwrap(document.sketch?.draft)
        for id in lines { document.sketchTools.select(.init(id, .entity), additive: true) }
        document.beginSketchMove()
        document.setSketchMoveCoordinate("18 mm", axis: 0)
        document.setSketchMoveCoordinate("-12 mm", axis: 1)
        document.previewSketchMove()
        await waitForWorker(document)

        XCTAssertTrue(document.canApplySketchMove, document.error ?? "")
        let report = try XCTUnwrap(document.sketchMove?.volumeChanges)
        let change = try XCTUnwrap(report.first)
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(change.id, original.id)
        XCTAssertEqual(change.name, document.bodyDisplayNames.label(for: original.id))
        XCTAssertEqual(change.current, originalVolume, accuracy: 1e-7)
        XCTAssertEqual(change.proposed, newVolume, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertEqual(document.part.bodies.first?.version, original.version)
        XCTAssertFalse(document.canUndo)

        document.applySketchMove()
        document.finishSketch()
        await waitForWorker(document)
        let moved = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(document.part.states[hole.id], .valid)
        XCTAssertEqual(moved.version, original.version)
        XCTAssertEqual(moved.scene.properties.volume, newVolume, accuracy: 1e-7)
    }

    @MainActor
    func testSketchMoveExplainsOriginAndUnselectedConstraintWithoutEditingDraft() async throws {
        let anchored = SketchEntity(.line(.zero, Point2(15, 0)), construction: true)
        let connected = SketchEntity(.line(Point2(15, 0), Point2(25, 10)), construction: true)
        let constraints = [
            SketchConstraint(.coincident, [.init(anchored.id, .start), .origin]),
            SketchConstraint(.coincident, [.init(anchored.id, .end), .init(connected.id, .start)])
        ]
        let draft = SketchDraft(entities: [anchored, connected], constraints: constraints)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: draft))
        let baseline = document.part.package.manifest

        func rejected(_ ids: [CADID], hint: String) async {
            document.sketchTools.clearSelection()
            for id in ids { document.sketchTools.select(.init(id, .entity), additive: true) }
            document.beginSketchMove()
            document.setSketchMoveCoordinate("5 mm", axis: 0)
            document.previewSketchMove()
            await waitForWorker(document)
            XCTAssertFalse(document.canApplySketchMove)
            XCTAssertTrue(document.error?.localizedCaseInsensitiveContains(hint) == true, document.error ?? "No move error")
            XCTAssertEqual(document.sketch?.draft, draft)
            XCTAssertEqual(document.part.package.manifest, baseline)
            XCTAssertFalse(document.canUndo)
            document.cancelCommand()
            XCTAssertNil(document.sketchMove)
            XCTAssertEqual(document.sketch?.draft, draft)
        }
        await rejected([connected.id], hint: "select")
        await rejected([anchored.id, connected.id], hint: "origin")
    }

    @MainActor
    func testSketchOutlinePreviewsAClosedWallAndRejectsStaleOrCollapsedInput() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(30, 20))
        let boundary = try XCTUnwrap(draft.entities.first?.id)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrude, to: history)
        let original = try XCTUnwrap(history.current.bodies.first)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        var package = history.current.package
        package.manifest.setParameters([.init(name: "wall_width", kind: .length,
                                              formula: try ParameterFormula("2 mm", unit: .mm))])
        await document.openCopy(package).value
        document.selectFeature(sketch.id)
        document.editSelected()
        let before = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(.init(boundary, .entity), additive: false)
        XCTAssertEqual(CommandSearch.Command.matching("offset outline", in: document).first, .sketchOutline)

        document.beginSketchOutline()
        XCTAssertEqual(document.sketchOutline?.boundary, boundary)
        XCTAssertEqual(document.sketchOutline?.linked, true)
        document.previewSketchOutline()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchOutline, document.error ?? "")
        XCTAssertEqual(document.sketchOutline?.preview?.source.count, 4)
        XCTAssertEqual(document.sketch?.draft, before)
        document.setSketchOutlineDistance("11 mm")
        XCTAssertFalse(document.canApplySketchOutline)
        document.applySketchOutline()
        XCTAssertEqual(document.sketch?.draft, before)
        document.previewSketchOutline()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchOutline)
        XCTAssertNotNil(document.error)
        document.cancelCommand()
        XCTAssertNil(document.sketchOutline)
        XCTAssertFalse(document.canUndo)

        document.beginSketchOutline()
        document.setSketchOutlineDistance("wall_width")
        document.previewSketchOutline()
        await waitForWorker(document)
        let copies = try XCTUnwrap(document.sketchOutline?.preview?.created)
        XCTAssertEqual(copies.count, 4)
        document.applySketchOutline()
        document.undo()
        XCTAssertEqual(document.sketch?.draft, before)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(Set(document.sketch?.draft.entities.map(\.id) ?? []).subtracting(before.entities.map(\.id)), copies)

        let link = try XCTUnwrap(document.sketch?.draft.outlineOffsets.first)
        XCTAssertEqual(Set(link.outputIDs), copies)
        XCTAssertEqual(document.sketch?.dimensionFormulas[.outlineOffset(link.id)]?.text, "wall_width")
        document.editSketchOutline(link.id)
        XCTAssertEqual(document.sketchOutline?.distance, "wall_width")
        document.setSketchOutlineDistance("wall_width + 1 mm")
        document.previewSketchOutline()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchOutline, document.error ?? "")
        document.applySketchOutline()
        let edited = try XCTUnwrap(document.sketch?.draft.outlineOffsets.first)
        XCTAssertEqual(edited.outputIDs, link.outputIDs)
        XCTAssertEqual(edited.distance, 3)
        let linkedDraft = try XCTUnwrap(document.sketch?.draft)

        document.makeSketchOutlineIndependent(link.id)
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.sketch?.draft.outlineOffsets, [])
        XCTAssertNil(document.sketch?.dimensionFormulas[.outlineOffset(link.id)])
        XCTAssertEqual(document.sketch?.draft.entities, linkedDraft.entities)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, linkedDraft)
        XCTAssertEqual(document.sketch?.dimensionFormulas[.outlineOffset(link.id)]?.text, "wall_width + 1 mm")

        document.finishSketch()
        await waitForWorker(document)
        let body = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(body.version, original.version)
        XCTAssertEqual(body.scene.properties.volume, (600 - 24 * 14) * 8, accuracy: 1e-7)
    }

    @MainActor
    func testLinkedSketchMirrorReplaysNamedAxisAndSourceIntoOneThroughCut() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)], name: "Plate Outline")
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)], name: "Stock Plate")
        for feature in [outline, stock] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first).version

        let seedCenter = Point2(12, 15)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2.5)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius })
        let start = Point2(30, 0), end = Point2(30, 40)
        let axis = SketchEntity(.line(start, end), construction: true)
        let anchor = SketchConstraint(.fixPoint, [SketchRef(axis.id, .start)], .point(start))
        let secondAnchor = SketchConstraint(.fixPoint, [SketchRef(axis.id, .end)], .point(end))
        source.entities.append(axis)
        source.constraints += [anchor, secondAnchor]
        let link = try SketchMirrorLink(sourceIDs: [seed], axisID: axis.id)
        let copyID = try XCTUnwrap(link.outputIDs.first)
        let bindings: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("seed_radius", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(anchor.id, 0)), formula: .init("symmetry_x", unit: .mm)),
            .init(field: .sketchDimension(.coordinate(secondAnchor.id, 0)), formula: .init("symmetry_x", unit: .mm))
        ]
        let linked = try source.settingSketchMirror(link)
        let layout = Feature(.sketch(.init(frame: frame, draft: linked)), inputs: [.datum(.xy)],
                             name: "Symmetric Cut Layout", expressions: bindings)
        let cut = Feature(.extrude(.init(distance: 10, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(layout.id), .target(target)], name: "Symmetric Through Cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)

        func parameters(axisX: Double, radius: Double) throws -> [DocumentParameter] {
            try [
                .init(name: "symmetry_x", kind: .length, formula: .init("\(axisX) mm", unit: .mm)),
                .init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))
            ]
        }

        func check(_ part: PartEvaluation, axisX: Double, radius: Double, wallKeys: [String]? = nil) async throws -> [String] {
            XCTAssertEqual(part.states[layout.id], .valid)
            XCTAssertEqual(part.states[cut.id], .valid)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let solved = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            XCTAssertEqual(solved.sketch.constraints.count, source.constraints.count)
            XCTAssertEqual(solved.sketch.mirrorLinks, [link])
            let body = try XCTUnwrap(part.versions[resultVersion])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, 24_000 - 2 * .pi * radius * radius * 10, accuracy: 1e-6)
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
                XCTAssertEqual(simd_distance(actual, center), 0, accuracy: 1e-8)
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
                    XCTAssertEqual(simd_distance(centroid, expectedWall), 0, accuracy: 1e-7)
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
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("coincide"), error.localizedDescription)
        }
        XCTAssertEqual(history.current.package.manifest, accepted)

        let file = try folder().appendingPathComponent("Linked Mirror.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        _ = try await check(reopened, axisX: 32, radius: 3, wallKeys: wallKeys)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, bindings)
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
        let curves = [line, arc, spline]
        let source = SketchDraft(entities: [axis] + curves)
        let link = try SketchMirrorLink(sourceIDs: curves.map(\.id), axisID: axis.id)
        let solver = SketchSolver()
        let linked = try solver.solve(source.settingSketchMirror(link))
        XCTAssertTrue(linked.status.accepted)
        XCTAssertEqual(linked.degreesOfFreedom, try solver.solve(source).degreesOfFreedom)
        XCTAssertEqual(linked.sketch.entities.count, 7)
        XCTAssertEqual(linked.sketch.linkedMirrorEntities, link.outputIDs)

        for entity in curves {
            let id = try XCTUnwrap(link.outputID(sourceID: entity.id))
            let copy = try XCTUnwrap(linked.sketch.entities.first { $0.id == id })
            XCTAssertEqual(copy.curve.kind, entity.curve.kind)
            XCTAssertEqual(copy.construction, entity.construction)
            for role: SketchRef.Role in [.center, .start, .end, .control1, .control2] {
                guard let point = entity.curve.point(role) else { continue }
                let actual = try XCTUnwrap(copy.curve.point(role))
                XCTAssertEqual(simd_distance(actual, Point2(point.y + 6, point.x - 6)), 0, accuracy: 1e-8)
            }
            if case .arc(_, let radius, _, let sweep) = copy.curve {
                XCTAssertEqual(radius, 2)
                XCTAssertEqual(sweep, .pi / 5, accuracy: 1e-12)
            }
        }
    }

    func testLinkedSketchMirrorSharesPatternReplayAndSupportsDeletionAndDetachment() throws {
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(12, 0), radius: 2)
        let start = Point2(0, -8), end = Point2(0, 8)
        let axis = SketchEntity(.line(start, end), construction: true)
        source.entities.append(axis)
        source.constraints += [SketchConstraint(.fixPoint, [SketchRef(axis.id, .start)], .point(start)),
                               SketchConstraint(.fixPoint, [SketchRef(axis.id, .end)], .point(end))]
        let mirror = try SketchMirrorLink(sourceIDs: [seed], axisID: axis.id)
        let columns = try SketchRectangularPattern(sourceIDs: [seed], columns: 2, rows: 1, columnSpacing: 12, rowSpacing: 0)
        let mixed = try source.settingRectangularPattern(columns).settingSketchMirror(mirror)
        let solver = SketchSolver()
        let linked = try solver.solve(mixed)
        XCTAssertEqual(linked.degreesOfFreedom, 0)
        XCTAssertEqual(linked.sketch.entities.count, 4)
        XCTAssertEqual(linked.sketch.linkedGeneratedEntities, columns.outputIDs.union(mirror.outputIDs))
        let patternCopy = try XCTUnwrap(columns.outputIDs.first)
        let nested = try SketchMirrorLink(sourceIDs: [patternCopy], axisID: axis.id)
        XCTAssertThrowsError(try mixed.settingSketchMirror(nested))

        let copy = try XCTUnwrap(mirror.outputIDs.first)
        var withoutAxis = linked.sketch
        let removal = withoutAxis.delete([axis.id])
        XCTAssertEqual(removal.entityIDs, [axis.id, copy])
        XCTAssertEqual(removal.mirrorIDs, [mirror.id])
        XCTAssertTrue(withoutAxis.mirrorLinks.isEmpty)
        XCTAssertEqual(withoutAxis.rectangularPatterns, [columns])

        var withoutSeed = linked.sketch
        let dependentCopies = withoutSeed.delete([seed])
        XCTAssertEqual(dependentCopies.entityIDs, [seed, patternCopy, copy])
        XCTAssertEqual(dependentCopies.patternIDs, [columns.id])
        XCTAssertEqual(dependentCopies.mirrorIDs, [mirror.id])
        XCTAssertEqual(withoutSeed.entities, [axis])

        var detached = linked.sketch
        detached.makeSketchMirrorIndependent(mirror.id)
        let independent = try solver.solve(detached)
        XCTAssertEqual(independent.degreesOfFreedom, 3)
        XCTAssertEqual(independent.sketch.entities, linked.sketch.entities)
        XCTAssertTrue(independent.sketch.mirrorLinks.isEmpty)
        XCTAssertEqual(independent.sketch.linkedGeneratedEntities, columns.outputIDs)
    }

    @MainActor
    func testLinkedSketchMirrorKeepsLastValidPreviewAndUndoRestoresItsLink() async throws {
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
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
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchMirror, document.error ?? "Expected a linked mirror preview.")
        let valid = try XCTUnwrap(document.sketchMirror?.preview?.session.draft)
        let link = try XCTUnwrap(valid.mirrorLinks.first)

        document.chooseSketchMirrorAxis(coincidentAxis.id)
        document.previewSketchMirror()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchMirror)
        XCTAssertEqual(document.sketchMirror?.previewIsCurrent, false)
        XCTAssertEqual(document.sketchMirror?.preview?.session.draft, valid)
        XCTAssertTrue(document.error?.contains("coincide") == true)
        document.chooseSketchMirrorAxis(axis.id)
        document.previewSketchMirror()
        await waitForWorker(document)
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
        XCTAssertNil(document.sketchMirror)
        XCTAssertEqual(document.sketch?.draft, applied)
        document.cancelSketchEditing()
    }

    @MainActor
    func testRectangularSketchPatternReplaysNamedCountsAndSpacingIntoOneThroughCut() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)], name: "Stock outline")
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)], name: "Stock")
        for feature in [outline, stock] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first).version

        let seedCenter = Point2(35, 27)
        let rowStep = -14.0
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2)
        let radius = try XCTUnwrap(source.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(seed, .entity)] })
        let pattern = try SketchRectangularPattern(sourceIDs: [seed], columns: 3, rows: 2,
                                                   columnSpacing: -14, rowSpacing: rowStep)
        let patterned = try source.settingRectangularPattern(pattern)
        let bindings: [FeatureExpression] = try [
            .init(field: .sketchDimension(.scalar(radius.id)), formula: .init("seed_radius", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .columns)), formula: .init("grid_columns", unit: .mm)),
            .init(field: .sketchDimension(.pattern(pattern.id, .columnSpacing)), formula: .init("grid_step", unit: .mm))
        ]
        let layout = Feature(.sketch(.init(frame: frame, draft: patterned)), inputs: [.datum(.xy)],
                             name: "Grid layout", expressions: bindings)
        let cut = Feature(.extrude(.init(distance: 10, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(layout.id), .target(target)], name: "Grid cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)
        var package = history.current.package
        func parameters(columns: String, pitch: Double, radius: Double) throws -> [DocumentParameter] {
            try [
                .init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                .init(name: "grid_columns", kind: .number, formula: .init(columns, unit: .mm)),
                .init(name: "grid_step", kind: .length, formula: .init("\(pitch) mm", unit: .mm))
            ]
        }
        package.manifest.setParameters(try parameters(columns: "3", pitch: -14, radius: 2))
        package.manifest.features += [layout, cut]
        try history.commit(try await history.prepare(package, editing: cut.id))

        func check(_ part: PartEvaluation, columns: Int, pitch: Double, radius: Double) throws {
            XCTAssertEqual(part.states[layout.id], .valid)
            XCTAssertEqual(part.states[cut.id], .valid)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let result = try XCTUnwrap(part.versions[resultVersion])
            let expectedVolume = 24_000 - Double(2 * columns) * .pi * radius * radius * 10
            XCTAssertEqual(result.scene.properties.volume, expectedVolume, accuracy: 1e-6)
            let sketch = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(sketch.degreesOfFreedom, 0)
            XCTAssertEqual(sketch.sketch.entities.count, 2 * columns)
            let activePattern = try XCTUnwrap(sketch.sketch.rectangularPatterns.first)
            XCTAssertEqual(activePattern.id, pattern.id)
            XCTAssertEqual(activePattern.columns, columns)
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
        package.manifest.setParameters(try parameters(columns: "3", pitch: -10, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        try check(history.current, columns: 3, pitch: -10, radius: 3)
        history.undo()
        try check(history.current, columns: 2, pitch: -12, radius: 3)
        history.redo()
        try check(history.current, columns: 3, pitch: -10, radius: 3)

        let beforeRejectedEdit = history.current.package.manifest
        package = history.current.package
        package.manifest.setParameters(try parameters(columns: "2.5", pitch: -10, radius: 3))
        do {
            _ = try await history.prepare(package, editing: layout.id)
            XCTFail("A fractional sketch pattern count should be rejected.")
        } catch let error as SketchError {
            XCTAssertTrue(error.localizedDescription.contains("Grid layout"))
            XCTAssertTrue(error.localizedDescription.contains("whole number"))
        }
        XCTAssertEqual(history.current.package.manifest, beforeRejectedEdit)

        let file = try folder().appendingPathComponent("Editable Sketch Grid.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try check(reopened, columns: 3, pitch: -10, radius: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, bindings)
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
        let outline = try XCTUnwrap(offset.outlineOffsets.first)
        let inset = try XCTUnwrap(outline.outputIDs.first)
        let crossing = try SketchRectangularPattern(sourceIDs: [inset], columns: 2, rows: 1,
                                                    columnSpacing: 4, rowSpacing: 0)
        XCTAssertThrowsError(try offset.settingRectangularPattern(crossing)) { error in
            XCTAssertTrue(error.localizedDescription.contains("linked offset outline"))
        }
        let pattern = try SketchRectangularPattern(sourceIDs: [inset, construction.id], columns: 2, rows: 1,
                                                   columnSpacing: -10, rowSpacing: 0)
        var draft = try offset.settingRectangularPattern(pattern)
        let solver = SketchSolver()
        let baseline = try solver.solve(offset)
        let solved = try solver.solve(draft)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.degreesOfFreedom, baseline.degreesOfFreedom)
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
        XCTAssertEqual(center.x, -10, accuracy: 1e-8)
        XCTAssertEqual(center.y, 0, accuracy: 1e-8)
        XCTAssertEqual(radius, 4, accuracy: 1e-8)
        XCTAssertEqual(changed.degreesOfFreedom, baseline.degreesOfFreedom)

        var removingOutput = changed.sketch
        let removal = removingOutput.delete([circleCopy])
        XCTAssertEqual(removal.patternIDs, [pattern.id])
        XCTAssertEqual(removal.entityIDs, [circleCopy, splineCopy])
        XCTAssertEqual(removingOutput.outlineOffsets, [outline])
        XCTAssertTrue(removingOutput.rectangularPatterns.isEmpty)

        var removingSource = changed.sketch
        let cascade = removingSource.delete([seed])
        XCTAssertEqual(cascade.patternIDs, [pattern.id])
        XCTAssertEqual(cascade.outlineIDs, [outline.id])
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
        let patterned = try source.settingRectangularPattern(valid)
        let copy = try XCTUnwrap(valid.outputIDs.first)
        let nested = try SketchRectangularPattern(sourceIDs: [copy], columns: 2, rows: 1, columnSpacing: -10, rowSpacing: 0)
        XCTAssertThrowsError(try patterned.settingRectangularPattern(nested))
        XCTAssertEqual(patterned.rectangularPatterns, [valid])
    }

    @MainActor
    func testRectangularSketchPatternPreviewKeepsLastGoodGridAndUndoRestoresItsLink() async throws {
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: Point2(8, 8), radius: 2)
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(.init(seed, .entity), additive: false)
        document.beginSketchPattern()
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected the default 2 × 2 grid.")
        let lastGood = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        let link = try XCTUnwrap(lastGood.rectangularPatterns.first)
        XCTAssertEqual(lastGood.entities.count, 4)
        XCTAssertEqual(document.sketch?.draft, source)

        document.setSketchPatternField(.columnSpacing, text: "0")
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.previewIsCurrent, false)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, lastGood)
        document.applySketchPattern()
        XCTAssertEqual(document.sketch?.draft, source)
        XCTAssertFalse(document.canUndo)

        document.setSketchPatternField(.columnSpacing, text: "20 mm")
        document.setSketchPatternField(.columns, text: "3")
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected a 3 × 2 grid.")
        let revised = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        let revisedLink = try XCTUnwrap(revised.rectangularPatterns.first)
        XCTAssertEqual(revised.entities.count, 6)
        XCTAssertEqual(revisedLink.id, link.id)
        XCTAssertTrue(link.outputIDs.isSubset(of: revisedLink.outputIDs))
        document.applySketchPattern()
        XCTAssertNil(document.sketchPattern)
        XCTAssertEqual(document.sketch?.draft, revised)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, source)
        XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, revised)

        document.editSketchPattern(revisedLink.id)
        document.setSketchPatternField(.rows, text: "1")
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected a 3 × 1 grid.")
        let reedited = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        XCTAssertEqual(reedited.rectangularPatterns.first?.id, revisedLink.id)
        XCTAssertEqual(reedited.entities.count, 3)
        document.cancelCommand()
        XCTAssertNil(document.sketchPattern)
        XCTAssertEqual(document.sketch?.draft, revised)
        document.cancelSketchEditing()
    }

    @MainActor
    func testCircularSketchPatternReplaysNamedOrbitIntoOneThroughCut() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let frame = SketchFrame(.xy)
        let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(80, 80)))),
                              inputs: [.datum(.xy)], name: "Plate Outline")
        let stock = Feature(.extrude(.init(distance: 10)), inputs: [.profile(outline.id)], name: "Stock Plate")
        for feature in [outline, stock] { try await append(feature, to: history) }
        let target = try XCTUnwrap(history.current.bodies.first).version

        let seedCenter = Point2(60, 40)
        let orbitCenter = Point2(40, 40)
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
        let layout = Feature(.sketch(.init(frame: frame, draft: patterned)), inputs: [.datum(.xy)],
                             name: "Radial Cut Layout", expressions: bindings)
        let cut = Feature(.extrude(.init(distance: 10, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(layout.id), .target(target)], name: "Radial Through Cut")
        let resultVersion = BodyVersion(target.bodyId, cut.id)

        func parameters(count: Int, center: Point2, degrees: Double, radius: Double) throws -> [DocumentParameter] {
            try [
                .init(name: "seed_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                .init(name: "radial_positions", kind: .number, formula: .init("\(count)", unit: .mm)),
                .init(name: "orbit_x", kind: .length, formula: .init("\(center.x) mm", unit: .mm)),
                .init(name: "orbit_y", kind: .length, formula: .init("\(center.y) mm", unit: .mm)),
                .init(name: "orbit_sweep", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
            ]
        }

        func check(_ part: PartEvaluation, count: Int, center: Point2, sweep: Double, step: Double, radius: Double) throws {
            XCTAssertEqual(part.states[layout.id], .valid)
            XCTAssertEqual(part.states[cut.id], .valid)
            XCTAssertEqual(part.active[target.bodyId], resultVersion)
            let body = try XCTUnwrap(part.versions[resultVersion])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            XCTAssertEqual(body.scene.properties.volume, 64_000 - Double(count) * .pi * radius * radius * 10, accuracy: 1e-6)
            let solution = try XCTUnwrap(part.sketches[layout.id]).solution
            XCTAssertEqual(solution.degreesOfFreedom, 0)
            let activePattern = try XCTUnwrap(solution.sketch.circularPatterns.first)
            XCTAssertEqual(activePattern.id, pattern.id)
            XCTAssertEqual(activePattern.count, count)
            XCTAssertEqual(activePattern.center, center)
            XCTAssertEqual(activePattern.sweep, sweep, accuracy: 1e-12)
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
                XCTAssertEqual(simd_distance(localCenter, rotated), 0, accuracy: 1e-8)
                XCTAssertEqual(actualRadius, radius, accuracy: 1e-8)
                let top = SIMD3(rotated.x, rotated.y, 10)
                let rim = try XCTUnwrap(topRims.first { simd_distance($0.center + mesh.origin, top) < 1e-8 })
                XCTAssertEqual(rim.radius, radius, accuracy: 1e-8)
            }
        }

        var package = history.current.package
        package.manifest.setParameters(try parameters(count: 6, center: orbitCenter, degrees: 360, radius: 2.5))
        package.manifest.features += [layout, cut]
        try history.commit(try await history.prepare(package, editing: cut.id))
        try check(history.current, count: 6, center: orbitCenter, sweep: 2 * .pi, step: .pi / 3, radius: 2.5)

        let movedCenter = Point2(42, 38)
        package = history.current.package
        package.manifest.setParameters(try parameters(count: 4, center: movedCenter, degrees: -225, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        try check(history.current, count: 4, center: movedCenter, sweep: -5 * .pi / 4, step: -5 * .pi / 12, radius: 3)

        let finalCenter = Point2(39, 41)
        package = history.current.package
        package.manifest.setParameters(try parameters(count: 6, center: finalCenter, degrees: -360, radius: 3))
        try history.commit(try await history.prepare(package, editing: layout.id))
        history.undo()
        try check(history.current, count: 4, center: movedCenter, sweep: -5 * .pi / 4, step: -5 * .pi / 12, radius: 3)
        history.redo()
        try check(history.current, count: 6, center: finalCenter, sweep: -2 * .pi, step: -.pi / 3, radius: 3)

        let native = try folder().appendingPathComponent("Editable Radial Sketch.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try check(reopened, count: 6, center: finalCenter, sweep: -2 * .pi, step: -.pi / 3, radius: 3)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == layout.id })
        XCTAssertEqual(saved.expressions, bindings)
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

    func testCircularSketchPatternRotatesExactArcsLinesAndSplinesAcrossSignedPartialSweep() throws {
        let center = Point2(3, 5)
        let arc = SketchEntity(.arc(center: Point2(13, 5), radius: 2, startAngle: .pi / 6, sweep: -.pi / 5))
        let line = SketchEntity(.line(Point2(12, 8), Point2(17, 9)), construction: true)
        let spline = SketchEntity(.spline(start: Point2(12, 10), control1: Point2(13, 12),
                                          control2: Point2(16, 11), end: Point2(18, 12)), construction: true)
        let source = SketchDraft(entities: [arc, line, spline])
        let layout = try SketchCircularPattern(sourceIDs: source.entities.map(\.id), count: 3, center: center, sweep: -.pi / 2)
        let patterned = try source.settingCircularPattern(layout)
        let solver = SketchSolver()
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
                    XCTAssertEqual(simd_distance(try XCTUnwrap(copy.curve.point(role)), expected), 0, accuracy: 1e-8)
                }
                if case .arc(_, let radius, _, let sweep) = copy.curve {
                    XCTAssertEqual(radius, 2)
                    XCTAssertEqual(sweep, -.pi / 5, accuracy: 1e-12)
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
        let mixed = try grid.settingCircularPattern(orbit)
        let solver = SketchSolver()
        let linked = try solver.solve(mixed)
        XCTAssertEqual(linked.degreesOfFreedom, 0)
        XCTAssertEqual(linked.sketch.entities.count, 5)
        XCTAssertEqual(linked.sketch.linkedPatternEntities, columns.outputIDs.union(orbit.outputIDs))
        for (offset, expected) in [Point2(0, 12), Point2(-12, 0), Point2(0, -12)].enumerated() {
            let id = try XCTUnwrap(orbit.outputID(sourceID: seed, instance: offset + 1))
            let center = try XCTUnwrap(linked.sketch.point(SketchRef(id, .center)))
            XCTAssertEqual(simd_distance(center, expected), 0, accuracy: 1e-8)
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
        XCTAssertEqual(removal.patternIDs, [orbit.id])
        XCTAssertEqual(removal.entityIDs, orbit.outputIDs)
        XCTAssertEqual(deleted.rectangularPatterns, [columns])
        XCTAssertTrue(deleted.circularPatterns.isEmpty)

        var released = linked.sketch
        released.makeCircularPatternIndependent(orbit.id)
        let independent = try solver.solve(released)
        XCTAssertEqual(independent.degreesOfFreedom, 9)
        XCTAssertEqual(independent.sketch.entities, linked.sketch.entities)
        XCTAssertEqual(independent.sketch.linkedPatternEntities, columns.outputIDs)
        XCTAssertEqual(independent.sketch.rectangularPatterns, [columns])
        XCTAssertTrue(independent.sketch.circularPatterns.isEmpty)
    }

    @MainActor
    func testCircularSketchPatternCenterPickingAndLastValidPreview() async throws {
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        let seedCenter = Point2(30, 20)
        var source = SketchDraft()
        let seed = try source.positionedCircle(center: seedCenter, radius: 2)
        document.showSketch(.init(frame: SketchFrame(.xy), support: .datum(.xy), draft: source))
        document.sketchTools.select(.init(seed, .entity), additive: false)
        document.beginSketchCircularPattern()
        document.toggleSketchPatternCenterPicking()
        document.cancelCommand()
        XCTAssertNotNil(document.sketchPattern, "Escape should cancel center picking before the whole pattern.")
        document.toggleSketchPatternCenterPicking()
        let center = Point2(10, 20)
        document.setSketchPatternCenter(center)
        document.setSketchPatternField(.instances, text: "4")
        document.setSketchPatternField(.sweep, text: "-180 deg")
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchPattern, document.error ?? "Expected a clockwise half turn.")
        let accepted = try XCTUnwrap(document.sketchPattern?.preview?.session.draft)
        let orbit = try XCTUnwrap(accepted.circularPatterns.first)
        XCTAssertEqual(orbit.center, center)
        XCTAssertEqual(orbit.count, 4)
        XCTAssertEqual(orbit.sweep, -.pi, accuracy: 1e-12)
        let last = try XCTUnwrap(orbit.outputID(sourceID: seed, instance: 3))
        XCTAssertEqual(simd_distance(try XCTUnwrap(accepted.point(SketchRef(last, .center))), Point2(-10, 20)), 0, accuracy: 1e-8)
        XCTAssertEqual(document.sketch?.draft, source)

        document.toggleSketchPatternCenterPicking()
        document.setSketchPatternCenter(seedCenter)
        await waitForWorker(document)
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertFalse(document.canApplySketchPattern)
        XCTAssertEqual(document.sketchPattern?.preview?.session.draft, accepted)
        XCTAssertNotNil(document.error)
        document.applySketchPattern()
        XCTAssertEqual(document.sketch?.draft, source)

        document.toggleSketchPatternCenterPicking()
        document.setSketchPatternCenter(center)
        await waitForWorker(document)
        document.previewSketchPattern()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplySketchPattern)
        document.applySketchPattern()
        XCTAssertNil(document.sketchPattern)
        XCTAssertEqual(document.sketch?.draft, accepted)
        document.undo()
        XCTAssertEqual(document.sketch?.draft, source)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, accepted)
        document.cancelSketchEditing()
    }

    @MainActor
    func testBulkSketchDeletionRemovesChainedOffsetsAndProjectedGuideInOneUndo() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let profile = Feature(.sketch(.init(frame: frame, draft: try rectangle(Point2(100, 0), Point2(110, 5)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        try await append(Feature(.extrude(.init(distance: 4)), inputs: [.profile(profile.id)]), to: history)
        var package = history.current.package
        let parameters = try [("wall", 2), ("relief", 3), ("guide_length", 10), ("spare_radius", 5)].map { name, value in
            try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        package.manifest.setParameters(parameters)
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(package).value
        let baseline = document.part.package.manifest

        var authored = SketchDraft()
        let source = try authored.rectangle(.zero, Point2(60, 40), dimensioned: true)
        let seed = try XCTUnwrap(source.first)
        let spare = try authored.positionedCircle(center: Point2(85, 25), radius: 5)
        let radius = try XCTUnwrap(authored.constraints.first { $0.kind == .radius && $0.refs.first?.entityId == spare })
        var draft = authored
        let guide = SketchEntity(.line(Point2(80, 0), Point2(90, 0)), construction: true)
        let length = SketchConstraint(.length, [.init(guide.id, .entity)], .scalar(10))
        let horizontal = SketchConstraint(.horizontal, [.init(guide.id, .entity)])
        draft.entities.append(guide)
        draft.constraints += [length, horizontal]
        draft = try draft.linkedOffsetOutline(from: seed, distance: 2, outward: false).draft
        let first = try XCTUnwrap(draft.outlineOffsets.last)
        let generated = try XCTUnwrap(first.outputIDs.first)
        draft = try draft.linkedOffsetOutline(from: generated, distance: 3, outward: false).draft
        let second = try XCTUnwrap(draft.outlineOffsets.last)

        let body = try XCTUnwrap(document.part.bodies.first)
        let mesh = body.scene.mesh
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
        let outputs = Set(first.outputIDs + second.outputIDs)
        let links: Set<CADID> = [first.id, second.id]

        let sourcePlan = draft.deletion(for: [seed])
        XCTAssertEqual(sourcePlan.entityIDs, outputs.union([seed]))
        XCTAssertEqual(sourcePlan.outlineIDs, links)
        XCTAssertTrue(sourcePlan.entityIDs.isDisjoint(with: source.dropFirst()))
        let picked: Set<CADID> = [generated, guide.id, projected]
        let plan = draft.deletion(for: picked)
        XCTAssertEqual(plan.entityIDs, outputs.union(picked))
        XCTAssertEqual(plan.outlineIDs, links)
        XCTAssertEqual(plan.constraintIDs, Set(anchorIDs).union([length.id, horizontal.id]))
        var direct = draft
        XCTAssertEqual(direct.delete(picked), plan)
        XCTAssertEqual(direct, authored)

        let spareFormula = try ParameterFormula("spare_radius", unit: .mm)
        let formulas: [SketchDimensionField: ParameterFormula] = [
            .outlineOffset(first.id): try .init("wall", unit: .mm),
            .outlineOffset(second.id): try .init("relief", unit: .mm),
            .scalar(length.id): try .init("guide_length", unit: .mm),
            .scalar(radius.id): spareFormula
        ]
        document.showSketch(.init(frame: frame, support: .datum(.xy), projectedEdges: [projectedInput],
                                  draft: draft, dimensionFormulas: formulas))
        document.sketchTools.select(.origin, additive: false)
        document.sketchTools.select(.init(guide.id, .start), additive: true)
        XCTAssertNil(document.sketchSelectionDeletion)
        document.deleteSelectedSketchCurves()
        XCTAssertFalse(document.isSolvingSketchDraft)
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertFalse(document.canUndo)

        for id in [generated, guide.id, projected] { document.sketchTools.select(.init(id, .entity), additive: true) }
        XCTAssertEqual(document.sketchSelectionDeletion, plan)
        document.deleteSelectedSketchCurves()
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(document.isSolvingSketchDraft)
        XCTAssertEqual(document.sketch?.draft, authored)
        XCTAssertEqual(document.sketch?.dimensionFormulas, [.scalar(radius.id): spareFormula])
        XCTAssertEqual(document.sketch?.projectedEdges, [])
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertTrue(document.canUndo)

        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(document.canRedo)
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.sketch?.dimensionFormulas, formulas)
        XCTAssertEqual(document.sketch?.projectedEdges, [projectedInput])
        document.redo()
        XCTAssertEqual(document.sketch?.draft, authored)
        XCTAssertEqual(document.sketch?.dimensionFormulas, [.scalar(radius.id): spareFormula])
        XCTAssertEqual(document.sketch?.projectedEdges, [])
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor
    func testLinkedSketchDimensionsSurviveDraftUndoAndUpdateAnExtrusion() async throws {
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        func parameters(width: Int, diameter: Int, center: Int) throws -> [DocumentParameter] {
            try [("stock_width", width), ("bore", diameter), ("bore_x", center)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        var failure: String?
        document.applyParameters(try parameters(width: 60, diameter: 10, center: 20), onReady: {}, onError: { failure = $0 })
        await waitForWorker(document)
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
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertNil(document.sketch?.dimensionFormulas[widthField])
        document.redo()
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)
        var scrubbed = width
        scrubbed.value = .scalar(80)
        document.replaceSketchConstraint(width.id, with: scrubbed, scrubbing: true)
        for _ in 0..<200 where document.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.sketch?.draft.constraints.first { $0.id == width.id }?.value, .scalar(60))
        XCTAssertEqual(document.sketch?.dimensionFormulas[widthField], widthInput.formula)

        let radiusInput = try input("bore").asRadius()
        let centerInput = try input("bore_x")
        document.finishSketch(applying: [
            radius.id: .scalar(radiusInput.value, formula: radiusInput.formula),
            center.id: .point(x: centerInput.value, y: nil, xFormula: centerInput.formula)
        ])
        await waitForWorker(document)
        XCTAssertNil(document.sketch, document.error ?? "Expected the linked sketch to finish.")
        XCTAssertEqual(document.selectedRecord?.expressions.count, 3)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "stock_width / 6" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let initialBody = try XCTUnwrap(document.part.bodies.first)

        let oldRevision = document.part.package.manifest.revision
        document.applyParameters(try parameters(width: -3, diameter: 14, center: 30),
                                 onReady: { XCTFail("An invalid linked width committed.") }, onError: { failure = $0 })
        await waitForWorker(document)
        XCTAssertTrue(failure?.contains("driving dimension range") == true)
        XCTAssertEqual(document.part.package.manifest.revision, oldRevision)
        failure = nil
        document.applyParameters(try parameters(width: 72, diameter: 14, center: 30), onReady: {}, onError: { failure = $0 })
        await waitForWorker(document)
        XCTAssertNil(failure)
        XCTAssertEqual(document.part.package.manifest.revision, oldRevision + 1)
        let revised = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(revised.id, initialBody.id)
        XCTAssertEqual(revised.scene.properties.maximum.x, 72, accuracy: 1e-7)
        XCTAssertEqual(revised.scene.properties.maximum.z, 12, accuracy: 1e-7)
        XCTAssertEqual(revised.scene.properties.volume, (72 * 40 - 49 * .pi) * 12, accuracy: 1e-5)
        let solution = try XCTUnwrap(document.part.sketches[session.id]?.solution)
        guard case .circle(let solvedCenter, let solvedRadius)? = solution.sketch.entities.first(where: { $0.id == circle })?.curve
        else { return XCTFail("Expected the positioned circle to survive the recompute.") }
        XCTAssertEqual(solvedCenter.x, 30, accuracy: 1e-8)
        XCTAssertEqual(solvedCenter.y, 20, accuracy: 1e-8)
        XCTAssertEqual(solvedRadius, 7, accuracy: 1e-8)
        document.undo()
        let undone = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(undone.id, initialBody.id)
        XCTAssertEqual(undone.scene.properties.maximum, initialBody.scene.properties.maximum)
        XCTAssertEqual(undone.scene.properties.volume, initialBody.scene.properties.volume, accuracy: 1e-7)
        document.redo()

        let file = directory.appendingPathComponent("Linked Sketch.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await reopened.openPart(file).value
        XCTAssertEqual(reopened.part.bodies.first?.id, initialBody.id)
        XCTAssertEqual(try XCTUnwrap(reopened.part.bodies.first).scene.properties.volume,
                       revised.scene.properties.volume, accuracy: 1e-6)
        reopened.selectFeature(session.id)
        reopened.editSelected()
        XCTAssertEqual(reopened.sketch?.dimensionFormulas[.scalar(radius.id)]?.text, "(bore) / 2")
        XCTAssertEqual(reopened.sketch?.dimensionFormulas[.coordinate(center.id, 0)]?.text, "bore_x")
        reopened.editSketch { $0.delete(circle) }
        for _ in 0..<200 where reopened.isSolvingSketchDraft { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(reopened.sketch?.dimensionFormulas, [widthField: try XCTUnwrap(widthInput.formula)])
    }

    @MainActor
    func testNamedParametersRecomputeLinkedFeaturesAndSurviveNativeReplay() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openCopy(history.current.package).value

        func parameter(_ name: String, _ text: String) throws -> DocumentParameter {
            try .init(name: name, kind: .length, formula: .init(text, unit: .mm))
        }
        let initial = try [parameter("stock", "8 mm"), parameter("wall", "stock / 2")]
        var failure: String?
        document.applyParameters(initial, onReady: {}, onError: { failure = $0 })
        await waitForWorker(document)
        XCTAssertNil(failure)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "wall + 1 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let feature = try XCTUnwrap(document.selectedRecord)
        let body = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(feature.expressions.map(\.formula.text), ["wall + 1 mm"])
        XCTAssertEqual(body.scene.properties.volume, 1_000, accuracy: 1e-8)

        let invalid = try [parameter("stock", "wall"), parameter("wall", "stock")]
        let baseline = document.part.package.manifest.revision
        document.applyParameters(invalid, onReady: { XCTFail("Accepted cycle.") }, onError: { failure = $0 })
        await waitForWorker(document)
        XCTAssertTrue(failure?.contains("stock → wall → stock") == true)
        XCTAssertEqual(document.part.package.manifest.revision, baseline)
        failure = nil
        document.applyParameters(try [parameter("stock", "16 mm"), initial[1]], onReady: {}, onError: { failure = $0 })
        await waitForWorker(document)
        XCTAssertNil(failure)
        XCTAssertEqual(document.part.package.manifest.revision, baseline + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 1_800, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.documentParameters, initial)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 1_000, accuracy: 1e-8)
        document.redo()
        let file = directory.appendingPathComponent("Linked Stock.maccad")
        try await NativePackage.save(document.part.package, to: file)
        let reopened = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await reopened.openPart(file).value
        XCTAssertEqual(reopened.part.bodies.first?.id, body.id)
        XCTAssertEqual(try XCTUnwrap(reopened.part.bodies.first).scene.properties.volume, 1_800, accuracy: 1e-8)
        reopened.selectFeature(feature.id)
        reopened.editSelected()
        XCTAssertEqual(reopened.command?.amount, "wall + 1 mm")
    }

    @MainActor
    func testParameterPreviewComparesAndCommitsOnlyTheLatestDraft() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let directory = try folder()
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openCopy(history.current.package).value

        func parameter(_ value: Double) throws -> DocumentParameter {
            try .init(name: "stock", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        document.applyParameters(try [parameter(8)], onReady: {}, onError: { XCTFail($0) })
        await waitForWorker(document)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "stock" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()

        let baseline = document.part.package.manifest
        let body = try XCTUnwrap(document.part.bodies.first)
        func draft(_ value: Double) throws -> PartManifest {
            var manifest = document.part.package.manifest
            manifest.setParameters(try [parameter(value)])
            return manifest
        }
        let first = try draft(12)
        let latest = try draft(18)
        document.beginParameterEditing()
        document.previewParameterChanges(first)
        document.parameterDraftChanged(latest)
        await waitForWorker(document)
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
        XCTAssertFalse(document.isEditingParameters)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.beginParameterEditing()
        document.previewParameterChanges(latest)
        await waitForWorker(document)
        let file = directory.appendingPathComponent("Committed Stock.maccad")
        let saved = await document.savePart(to: file, asCopy: true).value
        XCTAssertTrue(saved)
        XCTAssertNotEqual(document.part.package.manifest.documentId, baseline.documentId)
        let savedPart = try await NativePackage.open(file)
        XCTAssertEqual(try savedPart.manifest.parameterValues()["stock"]?.value, 8)
        let reboundDraft = try draft(18)
        document.parameterDraftChanged(reboundDraft)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyParameterPreview(reboundDraft)
        XCTAssertFalse(document.isEditingParameters)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 3_600, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.parameterValues["stock"]?.value, 8)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.volume, 1_600, accuracy: 1e-8)
    }

    @MainActor
    func testParameterScrubStartsProposedPreviewAndCommitsLatestLinkedValue() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let stock = DocumentParameter(name: "stock", kind: .length, formula: try .init("8 mm", unit: .mm))
        let linked = try ParameterFormula("stock / 2 + 1 mm", unit: .mm)
        func height(_ formula: ParameterFormula) -> DocumentParameter {
            .init(name: "height", kind: .length, formula: formula)
        }
        let extrusion = Feature(.extrude(.init(distance: 5)), inputs: [.profile(profile.id)],
                                 expressions: [FeatureExpression(field: .amount, formula: try .init("height", unit: .mm))])
        var setup = history.current.package
        setup.manifest.features = [profile, extrusion]
        setup.manifest.setParameters([stock, height(linked)])
        try history.commit(try await history.prepare(setup, editing: extrusion.id))

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        let body = try XCTUnwrap(document.part.bodies.first)
        let originalHeight = try XCTUnwrap(document.parameterValues["height"]?.value)
        XCTAssertEqual(originalHeight, 5)
        XCTAssertFalse(document.canUndo)
        func draft(_ formula: ParameterFormula) -> PartManifest {
            var manifest = baseline
            manifest.setParameters([stock, height(formula)])
            return manifest
        }
        func scrubDraft(_ value: Double) throws -> PartManifest {
            draft(try linked.adjusted(from: originalHeight, to: value, as: .length))
        }
        func visibleVolume() throws -> Double {
            try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume
        }

        let first = try scrubDraft(7)
        document.beginParameterEditing()
        document.previewParameterScrub(first)
        XCTAssertTrue(document.isWorking)
        XCTAssertEqual(document.reviewView, .proposed)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyParameterPreview(first), document.error ?? "")
        XCTAssertEqual(try visibleVolume(), 1_400, accuracy: 1e-8)

        document.setReviewView(.current)
        let latestFormula = try linked.adjusted(from: originalHeight, to: 11, as: .length)
        let latest = draft(latestFormula)
        document.previewParameterScrub(try scrubDraft(8))
        document.previewParameterScrub(try scrubDraft(9))
        document.previewParameterScrub(latest)
        XCTAssertEqual(document.reviewView, .proposed)
        XCTAssertFalse(document.canApplyPreview)
        document.applyParameterPreview(first)
        XCTAssertEqual(document.part.package.manifest, baseline)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyParameterPreview(latest), document.error ?? "")
        XCTAssertFalse(document.canApplyParameterPreview(first))
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)

        document.previewParameterScrub(nil)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.previewParameterScrub(draft(try .init("missing_height", unit: .mm)))
        await waitForWorker(document)
        XCTAssertTrue(document.error?.contains("missing_height") == true)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
        document.applyParameterPreview(latest)
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.previewParameterScrub(latest)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyParameterPreview(latest), document.error ?? "")
        document.applyParameterPreview(latest)
        XCTAssertFalse(document.isEditingParameters)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.bodies.first?.id, body.id)
        XCTAssertEqual(document.parameterValues["height"]?.value, 11)
        XCTAssertEqual(document.documentParameters, [stock, height(latestFormula)])
        XCTAssertEqual(try latestFormula.references(), ["stock"])
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)

        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertTrue(document.canRedo)
        XCTAssertEqual(document.documentParameters, [stock, height(linked)])
        XCTAssertEqual(try visibleVolume(), 1_000, accuracy: 1e-8)
        document.redo()
        XCTAssertEqual(document.documentParameters, [stock, height(latestFormula)])
        XCTAssertEqual(try visibleVolume(), 2_200, accuracy: 1e-8)
    }

    @MainActor
    func testSelectAllSketchCurvesReplacesPointsWithoutEditingTheDraft() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var draft = try rectangle(.zero, Point2(40, 20))
        draft.entities.append(SketchEntity(.line(Point2(60, -4), Point2(60, 24)), construction: true))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let committed = document.part.package.manifest
        XCTAssertFalse(document.canSelectAllSketchCurves)
        document.selectFeature(profile.id)
        document.editSelected()
        let opened = try XCTUnwrap(document.sketch?.draft)
        document.sketchTools.select(SketchRef(opened.entities[0].id, .start), additive: false)
        XCTAssertTrue(document.canSelectAllSketchCurves)
        document.selectAllSketchCurves()
        XCTAssertEqual(document.sketchTools.selection, opened.entities.map { SketchRef($0.id, .entity) })
        XCTAssertTrue(document.canBeginSketchMirror)
        XCTAssertEqual(document.sketch?.draft, opened)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertFalse(document.canUndo)
        document.sketchTools.choose(.line)
        XCTAssertFalse(document.canSelectAllSketchCurves)
    }

    @MainActor
    func testBlueprintOverallDimensionsUseVisibleSelectionAndExactStandardViewBounds() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let stockProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(Point2(124, -43), Point2(184, -3)))),
                                   inputs: [.datum(.xy)])
        let padProfile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(Point2(200, -23), Point2(210, 7)))),
                                 inputs: [.datum(.xy)])
        let stock = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stockProfile.id)])
        let pad = Feature(.extrude(.init(distance: 12)), inputs: [.profile(padProfile.id)])
        for feature in [stockProfile, stock, padProfile, pad] { try await append(feature, to: history) }

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        let stockID = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == stock.id }?.id)
        let padID = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == pad.id }?.id)
        XCTAssertEqual(Set(document.blueprintDimensionBodies.map(\.id)), [stockID, padID])
        let bounds = try XCTUnwrap(BlueprintDimensions(bounds: document.blueprintDimensionBodies.map(\.scene.properties)))
        XCTAssertEqual(bounds.extent(.x), 86, accuracy: 1e-8)
        XCTAssertEqual(bounds.extent(.y), 50, accuracy: 1e-8)
        XCTAssertEqual(bounds.extent(.z), 12, accuracy: 1e-8)
        XCTAssertNil(BlueprintDimensions(bounds: []))

        document.selectBody(stockID)
        XCTAssertEqual(document.blueprintDimensionBodies.map(\.id), [stockID])
        let selected = try XCTUnwrap(BlueprintDimensions(bounds: document.blueprintDimensionBodies.map(\.scene.properties)))
        XCTAssertEqual(selected.extent(.x), 60, accuracy: 1e-8)
        XCTAssertEqual(selected.extent(.y), 40, accuracy: 1e-8)
        XCTAssertEqual(selected.extent(.z), 8, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, baseline)

        for view in [Camera.Orientation.front, .back] {
            XCTAssertEqual(BlueprintDimensions.axes(for: view), [.x, .z])
        }
        for view in [Camera.Orientation.left, .right] {
            XCTAssertEqual(BlueprintDimensions.axes(for: view), [.y, .z])
        }
        for view in [Camera.Orientation.top, .bottom] {
            XCTAssertEqual(BlueprintDimensions.axes(for: view), [.x, .y])
        }
        XCTAssertEqual(BlueprintDimensions.axes(for: .isometric), [.x, .y, .z])
        XCTAssertEqual(BlueprintDimensions.axes(for: nil), [.x, .y, .z])

        let size = CGSize(width: 800, height: 420)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: bounds.minimum, maximum: bounds.maximum)
        camera.pan(horizontal: 150, vertical: 0, viewport: size)
        let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.42, size: size, displayScale: 2))
        let layout = try XCTUnwrap(bounds.layout(in: projection, available: projection.pane))
        XCTAssertEqual(layout.horizontal.axis, .x)
        XCTAssertEqual(layout.vertical.axis, .y)

        func project(_ point: SIMD3<Double>) -> CGPoint {
            let matrix = camera.matrix(aspect: Float(size.width / size.height), projection: .orthographic, relativeTo: camera.center)
            let clip = matrix * SIMD4(SIMD3<Float>(point - camera.center), 1)
            return CGPoint(x: (CGFloat(clip.x / clip.w) + 1) * size.width / 2,
                           y: (1 - CGFloat(clip.y / clip.w)) * size.height / 2)
        }
        let lowerLeft = project(SIMD3(124, -43, 0))
        let lowerRight = project(SIMD3(210, -43, 0))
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
        await waitForWorker(document)
        XCTAssertEqual(document.selectedBody, stockID)
        XCTAssertTrue(document.blueprintDimensionBodies.isEmpty)
        document.select(nil, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.blueprintDimensionBodies.map(\.id), [padID])
    }

    @MainActor
    func testSectionAlignsToAnImportedObliqueFaceAndPreservesTheSolid() async throws {
        var draft = try rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(30, 20), radius: 5)))
        let sweep = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let pitch = 0.38
        let turn = simd_quatd(angle: pitch, axis: SIMD3(0, 1, 0))
        let translation = SIMD3<Double>(99_880, -85_000, 70_000)
        func world(_ local: SIMD3<Double>) -> SIMD3<Double> { translation + turn.act(local) }
        let rotated = try await geometry.transform(XCTUnwrap(sweep.first?.solid),
                                                   by: .init(rotation: SIMD3(0, pitch, 0), translation: translation))
        let directory = try folder()
        let file = directory.appendingPathComponent("Tilted Bore.step")
        try await geometry.writeSTEP(rotated, to: file)
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(file).value
        let body = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected an imported solid.")
        let revision = document.part.package.manifest.revision
        let top = turn.act(SIMD3(0, 0, 1))
        var topFace: UInt32?
        for ordinal in body.scene.mesh.planarFaceKeys {
            let plane = try await geometry.plane(ofFace: "", on: body.scene.solid, meshOrdinal: ordinal)
            if simd_dot(plane.normal, top) > 0.99 { topFace = ordinal; break }
        }
        let pick = SceneDocument.Pick(kind: .face, version: body.version, key: "", meshOrdinal: try XCTUnwrap(topFace))
        document.select(pick, additive: false, generation: document.viewportGeneration)
        let aligned = try await document.sectionAligned(to: pick)
        var section = try XCTUnwrap(aligned)
        XCTAssertNil(section.axis)
        XCTAssertEqual(section.offset, 0)
        XCTAssertEqual(simd_dot(section.normal, top), -1, accuracy: 1e-12)
        XCTAssertEqual(section.coordinate(of: world(SIMD3(10, 20, 8))), 0, accuracy: 1e-8)
        section.offset = 4
        let bounds = body.scene.properties
        XCTAssertTrue(section.intersects(bounds))
        let upper = world(SIMD3(10, 20, 8))
        let lower = world(SIMD3(10, 20, 0))
        let middle = world(SIMD3(10, 20, 4))
        XCTAssertFalse(section.retains(upper - translation, relativeTo: translation))
        XCTAssertTrue(section.retains(lower - translation, relativeTo: translation))
        let crossing = try XCTUnwrap(section.intersection(from: upper - translation, to: lower - translation,
                                                          relativeTo: translation))
        XCTAssertLessThan(simd_distance(crossing, middle), 1e-8)

        // A tangent shift gives the same plane, even with a point beyond the modeling envelope.
        let farReference = section.plane.reference + 10_000 * turn.act(SIMD3(1, 0, 0))
        let reanchored = ViewportSection(plane: .face(origin: farReference, inward: section.normal), offset: 4)
        XCTAssertGreaterThan(reanchored.origin.x, 100_000)
        let sample = reanchored.sampleOrigin(in: bounds)
        XCTAssertLessThanOrEqual(sample.x, 100_000)
        XCTAssertEqual(section.coordinate(of: sample), 4, accuracy: 1e-8)
        let cut = try await geometry.section(of: body.scene.solid, origin: sample, normal: reanchored.normal)
        let cap = try XCTUnwrap(cut)
        XCTAssertEqual(cap.area, 60 * 40 - 25 * .pi, accuracy: 1e-6)
        XCTAssertTrue(cap.mesh.vertices.allSatisfy {
            abs(section.coordinate(of: cap.mesh.worldPoint($0.position)) - 4) < 1e-8
        })

        document.lookAtSection(section, animated: false)
        let camera = document.camera
        XCTAssertEqual(simd_dot(SIMD3<Double>(camera.eyeDirection), top), 1, accuracy: 1e-6)
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(middle - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        let size = CGSize(width: 512, height: 512)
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
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.picks, [pick])

        document.select(nil, additive: false, generation: document.viewportGeneration)
        let stale = try await document.sectionAligned(to: pick)
        XCTAssertNil(stale)
    }

    @MainActor
    func testDiameterMeasuresBoresAndTrimmedArcsAfterSTEPImport() async throws {
        var draft = try rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(30, 20), radius: 5)))
        // The circle at the outside edge opens into a semicircular notch.
        let notch = SketchDraft(entities: [SketchEntity(.circle(center: Point2(60, 20), radius: 3))])
        let stockSweep = try await geometry.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let notchSweep = try await geometry.extrude(notch, frame: SketchFrame(.xy), distance: 8)
        let solid = try await geometry.cut(XCTUnwrap(stockSweep.first?.solid), with: [XCTUnwrap(notchSweep.first?.solid)])
        let directory = try folder()
        let step = directory.appendingPathComponent("Bore and Notch.step")
        try await geometry.writeSTEP(solid, to: step)
        let document = SceneDocument(geometry: geometry, recoveryRoot: directory)
        await document.openSTEP(step).value
        let body = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected the imported solid.")
        let mesh = body.scene.mesh
        let revision = document.part.package.manifest.revision

        func edge(length: Double) async throws -> SceneDocument.Pick {
            for edge in mesh.edges {
                let key = mesh.edgeReferences[edge.key] ?? ""
                let (result, _) = try await geometry.measure(body.scene.solid, key: key, kind: .length, meshOrdinal: edge.key)
                if abs(result - length) < 1e-7 {
                    return .init(kind: .edge, version: body.version, key: key, meshOrdinal: edge.key)
                }
            }
            return try XCTUnwrap(nil, "No edge has length \(length).")
        }

        func face(area: Double) async throws -> SceneDocument.Pick {
            for ordinal in Set(mesh.faceKeys) {
                let (result, _) = try await geometry.measure(body.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                if abs(result - area) < 1e-7 {
                    return .init(kind: .face, version: body.version, key: "", meshOrdinal: ordinal)
                }
            }
            return try XCTUnwrap(nil, "No face has area \(area).")
        }

        func measure(_ pick: SceneDocument.Pick) async throws -> MeasurementState {
            document.select(pick, additive: false, generation: document.viewportGeneration)
            for _ in 0..<200 {
                switch document.measurement {
                case .reading, .clearance, .massProperties, .pitchCircle, .failed: return document.measurement
                case .ready, .working: try await Task.sleep(for: .milliseconds(5))
                }
            }
            return try XCTUnwrap(nil, "Measurement did not publish.")
        }

        let rim = try await edge(length: 10 * .pi)
        let arc = try await edge(length: 3 * .pi)
        let wall = try await face(area: 10 * .pi * 8)
        let plane = try await face(area: 60 * 8)
        document.measure()
        document.setMeasurementMode(.diameter)
        XCTAssertEqual(document.measurementPickKind, .edge)
        let rimReading = try await measure(rim)
        XCTAssertEqual(rimReading, .reading(.init(mode: .diameter, magnitude: 10)))
        let arcReading = try await measure(arc)
        XCTAssertEqual(arcReading, .reading(.init(mode: .diameter, magnitude: 6)))
        let lineReading = try await measure(edge(length: 60))
        XCTAssertEqual(lineReading, .failed("Select a circular edge to measure its diameter."))

        document.setDiameterSource(.face)
        XCTAssertEqual(document.measurementPickKind, .face)
        XCTAssertTrue(document.picks.isEmpty)
        let wallReading = try await measure(wall)
        XCTAssertEqual(wallReading, rimReading)
        let planeReading = try await measure(plane)
        XCTAssertEqual(planeReading, .failed("Select a cylindrical face to measure its diameter."))
        document.setMeasurementMode(.automatic)
        guard case .reading(let area) = try await measure(wall) else { return XCTFail("Expected automatic area.") }
        XCTAssertEqual(area.mode, .area)
        XCTAssertEqual(area.magnitude, 10 * .pi * 8, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        guard case .reading(let diameter) = wallReading else { return XCTFail("Expected diameter.") }
        XCTAssertEqual(diameter.formatted(in: .inch, locale: Locale(identifier: "en_US_POSIX")), "0.393701 in")
    }

    @MainActor
    func testDistanceKeepsOnlyUnchangedVisibleEndpointsAcrossDocumentEdits() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        for x in [0.0, 30.0, 60.0] {
            let draft = try rectangle(Point2(x, 0), Point2(x + 10, 10))
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(profile, to: history)
            try await append(Feature(.extrude(.init(distance: 2)), inputs: [.profile(profile.id)]), to: history)
        }
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let original = try XCTUnwrap(document.part.bodies.first)
        document.selectBody(original.id)
        document.beginCommand(.transform)
        document.changeCommand { $0.translation[0] = "3 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the Move / Rotate preview.")
        document.applyPreview()

        let bodies = document.part.bodies
        func endpoint(_ body: EvaluatedBody) -> SceneDocument.Pick {
            .init(kind: .vertex, version: body.version, key: body.scene.mesh.vertexReferences[1] ?? "", meshOrdinal: 1)
        }
        let a = endpoint(bodies[0]), b = endpoint(bodies[1])
        document.measure()
        document.setMeasurementMode(.distance)
        document.select(a, additive: false, generation: document.viewportGeneration)
        document.select(b, additive: true, generation: document.viewportGeneration)
        for _ in 0..<200 {
            if case .reading = document.measurement { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        guard case .reading(let reading) = document.measurement else { return XCTFail("Expected a distance reading.") }
        XCTAssertEqual(reading.mode, .distance)
        XCTAssertGreaterThan(reading.magnitude, 0)

        document.select(nil, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [a, b])
        XCTAssertEqual(document.measurement, .reading(reading))

        let other = bodies[2].id
        let staleGeneration = document.viewportGeneration
        document.toggleBodyVisibility(other)
        await waitForWorker(document)
        XCTAssertNotEqual(document.viewportGeneration, staleGeneration)
        document.select(endpoint(bodies[2]), additive: true, generation: staleGeneration)
        XCTAssertEqual(document.picks, [a, b])
        XCTAssertEqual(document.measurement, .reading(reading))
        XCTAssertEqual(document.renameBody(other, to: "Reference plate"), "Reference plate")
        await waitForWorker(document)
        XCTAssertEqual(document.measurement, .reading(reading))

        document.toggleBodyVisibility(bodies[0].id)
        await waitForWorker(document)
        XCTAssertEqual(document.picks, [b])
        XCTAssertEqual(document.measurement, .ready)
        document.undo()
        XCTAssertEqual(document.picks, [b], "Showing the body again must not restore a dropped endpoint.")
        document.select(a, additive: true, generation: document.viewportGeneration)
        document.undo() // Rename
        document.undo() // Visibility of the unrelated body
        XCTAssertEqual(document.picks, [b, a])
        document.undo() // Move / Rotate
        XCTAssertEqual(document.part.bodies.first?.version, original.version)
        XCTAssertEqual(document.picks, [b])
        XCTAssertEqual(document.measurement, .ready)
    }

    @MainActor
    func testFaceDistanceMeasuresTrimmedSupportsAndRejectsInvalidReferences() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func extrude(_ draft: SketchDraft, height: Double) async throws -> EvaluatedBody {
            let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            let extrusion = Feature(.extrude(.init(distance: height)), inputs: [.profile(profile.id)])
            try await append(profile, to: history)
            try await append(extrusion, to: history)
            return try XCTUnwrap(history.current.bodies.first { $0.version.featureId == extrusion.id })
        }

        let plate = try await extrude(rectangle(.zero, Point2(10, 10)), height: 4)
        let offset = try await extrude(rectangle(Point2(13, 12), Point2(19, 18)), height: 7)
        let cylinder = try await extrude(SketchDraft(entities: [SketchEntity(.circle(center: Point2(30, 5), radius: 4))]),
                                        height: 8)
        let plateSolid = plate.scene.solid, offsetSolid = offset.scene.solid
        let top = try await planarFace(on: plate, normal: SIMD3(0, 0, 1), with: service)
        let bottom = try await planarFace(on: plate, normal: SIMD3(0, 0, -1), with: service)
        let right = try await planarFace(on: plate, normal: SIMD3(1, 0, 0), with: service)
        let offsetTop = try await planarFace(on: offset, normal: SIMD3(0, 0, 1), with: service)
        let offsetOrdinal = try XCTUnwrap(offset.scene.mesh.faceReferences.first { $0.value == offsetTop }?.key)
        let curvedOrdinal = try XCTUnwrap(Set(cylinder.scene.mesh.faceKeys).subtracting(cylinder.scene.mesh.planarFaceKeys).first)

        let thickness = try await service.faceDistance(plateSolid, key: bottom, to: plateSolid, targetKey: top)
        XCTAssertEqual(thickness.distance, 4, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(thickness.secondPoint - thickness.firstPoint, SIMD3(0, 0, 4)), 0, accuracy: 1e-8)
        let contact = try await service.faceDistance(plateSolid, key: top, to: plateSolid, targetKey: right)
        XCTAssertEqual(contact.distance, 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(contact.firstPoint, contact.secondPoint), 0, accuracy: 1e-7)

        let gap = try await service.faceDistance(plateSolid, key: top, to: offsetSolid, targetKey: "", targetMeshOrdinal: offsetOrdinal)
        XCTAssertEqual(gap.distance, sqrt(22), accuracy: 1e-8)
        XCTAssertEqual(simd_distance(gap.firstPoint, SIMD3(10, 10, 4)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(gap.secondPoint, SIMD3(13, 12, 7)), 0, accuracy: 1e-8)
        let reversed = try await service.faceDistance(offsetSolid, key: offsetTop, to: plateSolid, targetKey: top)
        XCTAssertEqual(reversed.distance, gap.distance, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(reversed.firstPoint, gap.secondPoint), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(reversed.secondPoint, gap.firstPoint), 0, accuracy: 1e-8)

        let curvedGap = try await service.faceDistance(plateSolid, key: right,
                                                        to: cylinder.scene.solid, targetKey: "", targetMeshOrdinal: curvedOrdinal)
        XCTAssertEqual(curvedGap.distance, 16, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(curvedGap.secondPoint - curvedGap.firstPoint, SIMD3(16, 0, 0)), 0, accuracy: 1e-7)

        let plateOrdinal = try XCTUnwrap(plate.scene.mesh.faceReferences.first { $0.value == top }?.key)
        do {
            _ = try await service.faceDistance(plateSolid, key: top, to: plateSolid, targetKey: "", targetMeshOrdinal: plateOrdinal)
            XCTFail("Selecting the same face through a second reference should fail.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
        }
        do {
            _ = try await service.faceDistance(plateSolid, key: top, to: offsetSolid, targetKey: "unavailable-face")
            XCTFail("A missing face must fail.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .reference)
        }
    }

    @MainActor
    func testFaceDistanceKeepsPreselectedFacesAndLeavesDocumentHistoryIntact() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let draft = try rectangle(.zero, Point2(12, 8))
        let profile = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        try await append(Feature(.extrude(.init(distance: 6.35)), inputs: [.profile(profile.id)]), to: history)

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let original = document.part.package.manifest
        let body = try XCTUnwrap(document.part.bodies.first)
        let bottom = try await planarFace(on: body, normal: SIMD3(0, 0, -1), with: service)
        let top = try await planarFace(on: body, normal: SIMD3(0, 0, 1), with: service)
        let first = SceneDocument.Pick(kind: .face, version: body.version, key: bottom)
        let second = SceneDocument.Pick(kind: .face, version: body.version, key: top)
        let vertex = SceneDocument.Pick(kind: .vertex, version: body.version, key: "", meshOrdinal: 1)

        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        document.measureFaceDistance()
        XCTAssertEqual(document.measurementMode, .distance)
        XCTAssertEqual(document.distanceSource, .faces)
        XCTAssertEqual(document.measurementPickKind, .face)
        XCTAssertEqual(document.picks, [first, second])
        document.select(vertex, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [first, second])

        for _ in 0..<200 {
            switch document.measurement {
            case .reading, .failed, .clearance, .massProperties, .pitchCircle: break
            case .ready, .working:
                try await Task.sleep(for: .milliseconds(5))
                continue
            }
            break
        }
        guard case .reading(let reading) = document.measurement else {
            return XCTFail("Expected a face distance, received \(document.measurement).")
        }
        XCTAssertEqual(reading.mode, .distance)
        XCTAssertEqual(reading.magnitude, 6.35, accuracy: 1e-8)
        XCTAssertEqual(reading.formatted(in: .inch, locale: Locale(identifier: "en_US_POSIX")), "0.25 in")
        let span = try XCTUnwrap(reading.span)
        XCTAssertEqual(simd_distance(span.delta, SIMD3(0, 0, 6.35)), 0, accuracy: 1e-8)

        document.setDistanceSource(.vertices)
        XCTAssertEqual(document.distanceSource, .vertices)
        XCTAssertEqual(document.measurementPickKind, .vertex)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor
    func testCenterDistanceUsesAnalyticRimsAcrossPlacedBodiesWithoutChangingHistory() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        let stock = Feature(.sketch(.init(frame: frame, draft: try rectangle(.zero, Point2(60, 40)))),
                            inputs: [.datum(.xy)])
        let blank = Feature(.extrude(.init(distance: 8)), inputs: [.profile(stock.id)])
        try await append(stock, to: history)
        try await append(blank, to: history)
        let blankVersion = try XCTUnwrap(history.current.bodies.first?.version)

        let notch = SketchDraft(entities: [SketchEntity(.circle(center: Point2(60, 20), radius: 3))])
        let notchSketch = Feature(.sketch(.init(frame: frame, draft: notch)), inputs: [.datum(.xy)])
        let pocket = Feature(.extrude(.init(distance: 8, mode: .cut)),
                             inputs: [.profile(notchSketch.id), .target(blankVersion)])
        try await append(notchSketch, to: history)
        try await append(pocket, to: history)

        let disk = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 2))])
        let diskSketch = Feature(.sketch(.init(frame: frame, draft: disk)), inputs: [.datum(.xy)])
        let diskSolid = Feature(.extrude(.init(distance: 4)), inputs: [.profile(diskSketch.id)])
        try await append(diskSketch, to: history)
        try await append(diskSolid, to: history)
        let diskVersion = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == diskSolid.id }?.version)
        let placement = RigidTransform(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(72, 38, 20))
        let move = Feature(.transform(placement), inputs: [.target(diskVersion)])
        try await append(move, to: history)

        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let baseline = document.part.package.manifest
        let plate = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == pocket.id })
        let placedDisk = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == move.id })

        func roundEdge(on body: EvaluatedBody, axis: Int, coordinate: Double, length expected: Double)
            async throws -> (ordinal: UInt32, centroid: SIMD3<Double>) {
            for edge in body.scene.mesh.edges where edge.isCircular {
                let (length, centroid) = try await service.measure(body.scene.solid, key: "", kind: .length,
                                                                  meshOrdinal: edge.key)
                if abs(length - expected) < 1e-7, abs(centroid[axis] - coordinate) < 1e-7 {
                    return (edge.key, centroid)
                }
            }
            return try XCTUnwrap(nil, "No matching circular edge at \(coordinate).")
        }

        let arc = try await roundEdge(on: plate, axis: 2, coordinate: 8, length: 3 * .pi)
        let rim = try await roundEdge(on: placedDisk, axis: 1, coordinate: 34, length: 4 * .pi)
        let arcKey = try XCTUnwrap(plate.scene.mesh.edgeReferences[arc.ordinal])
        let arcCenter = try await service.circularEdgeCenter(plate.scene.solid, key: arcKey)
        let rimCenter = try await service.circularEdgeCenter(placedDisk.scene.solid, key: "", meshOrdinal: rim.ordinal)
        XCTAssertEqual(simd_distance(arcCenter, SIMD3(60, 20, 8)), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(rimCenter, SIMD3(72, 34, 20)), 0, accuracy: 1e-8)
        XCTAssertEqual(arcCenter.x - arc.centroid.x, 6 / .pi, accuracy: 1e-8)
        let line = try XCTUnwrap(plate.scene.mesh.edges.first(where: \.isStraight))
        do {
            _ = try await service.circularEdgeCenter(plate.scene.solid, key: "", meshOrdinal: line.key)
            XCTFail("A straight edge has no circle center.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
            XCTAssertTrue(failure.message.localizedCaseInsensitiveContains("circular"))
        }

        let first = SceneDocument.Pick(kind: .edge, version: plate.version, key: arcKey)
        let second = SceneDocument.Pick(kind: .edge, version: placedDisk.version, key: "", meshOrdinal: rim.ordinal)
        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        let commands = CommandSearch.Command.matching("measure center distance", in: document)
        XCTAssertTrue(commands.contains(.measureCenterDistance))
        CommandSearch.Command.measureCenterDistance.run(in: document)
        XCTAssertEqual(document.measurementMode, .distance)
        XCTAssertEqual(document.distanceSource, .circleCenters)
        XCTAssertEqual(document.measurementPickKind, .edge)
        XCTAssertEqual(document.picks, [first, second])

        func currentReading() async throws -> MeasurementReading {
            for _ in 0..<200 {
                switch document.measurement {
                case .reading(let result): return result
                case .ready, .working: try await Task.sleep(for: .milliseconds(5))
                default: return try XCTUnwrap(nil, "Expected center distance, received \(document.measurement).")
                }
            }
            return try XCTUnwrap(nil, "Center distance did not publish.")
        }

        let reading = try await currentReading()
        let span = try XCTUnwrap(reading.span)
        XCTAssertEqual(reading.mode, .distance)
        XCTAssertEqual(reading.magnitude, 22, accuracy: 1e-8)
        XCTAssertEqual(reading.formatted(in: .cm, locale: Locale(identifier: "en_US_POSIX")), "2.2 cm")
        XCTAssertEqual(simd_distance(span.first, arcCenter), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(span.second, rimCenter), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(span.delta, SIMD3(12, 14, 12)), 0, accuracy: 1e-8)
        let straight = SceneDocument.Pick(kind: .edge, version: plate.version, key: "", meshOrdinal: line.key)
        document.select(straight, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [first, second])
        XCTAssertEqual(document.measurement, .reading(reading))

        document.select(second, additive: false, generation: document.viewportGeneration)
        document.select(first, additive: true, generation: document.viewportGeneration)
        let reverse = try await currentReading()
        XCTAssertEqual(reverse.magnitude, reading.magnitude, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(reverse.span).delta, -span.delta)
        document.finishMeasurement()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
    }

    func testPitchCircleFitsAnUnevenTiltedPatternAndRejectsIncompatibleCenters() throws {
        let center = SIMD3<Double>(82_000, -53_000, 24_000)
        let x = simd_normalize(SIMD3<Double>(1, 2, 0))
        let normal = simd_normalize(SIMD3<Double>(2, -1, 2))
        let y = simd_cross(normal, x)
        let angles = [0.1, 0.6, 1.4, 3.2, 4.1]
        let samples = angles.enumerated().map { index, angle in
            let radial = 22 * (cos(angle) * x + sin(angle) * y)
            return PitchCircleMeasurement.Sample(center: center + radial, normal: index.isMultiple(of: 2) ? normal : -normal)
        }

        for ordered in [samples, Array(samples.reversed())] {
            let fit = try PitchCircleMeasurement(samples: ordered)
            XCTAssertEqual(fit.diameter, 44, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(fit.center, center), 0, accuracy: 1e-8)
            XCTAssertEqual(abs(simd_dot(fit.normal, normal)), 1, accuracy: 1e-12)
            XCTAssertEqual(fit.centers.map { simd_distance($0, center) }.max() ?? 0, 22, accuracy: 1e-8)
            XCTAssertLessThan(fit.maximumDeviation, 1e-8)
        }

        let firstThree = Array(samples.prefix(3))
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: Array(firstThree.prefix(2))))
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [samples[0]]))
        let collinear = [-2.0, 0, 2].map {
            PitchCircleMeasurement.Sample(center: center + $0 * x, normal: normal)
        }
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: collinear))
        let outOfPlane = PitchCircleMeasurement.Sample(center: samples[3].center + 0.01 * normal, normal: normal)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [outOfPlane]))
        let tilted = PitchCircleMeasurement.Sample(center: samples[3].center, normal: y)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [tilted]))
        let offCircle = PitchCircleMeasurement.Sample(center: center, normal: normal)
        XCTAssertThrowsError(try PitchCircleMeasurement(samples: firstThree + [offCircle]))
    }

    @MainActor
    func testPitchCircleMeasuresAPlacedSTEPFlangeAndRecoversFromAnExtraRim() async throws {
        let service = geometry
        let directory = try folder()
        let outer = SketchEntity(.circle(center: .zero, radius: 32))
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

        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let baseline = document.part.package.manifest
        let undoAfterImport = document.canUndo
        let flange = try XCTUnwrap(document.part.bodies.first, document.error ?? "Missing imported flange.")
        let mesh = flange.scene.mesh
        let center = SIMD3<Double>(80, 26, 10)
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
        let third = try await pick(center: expected[2])
        let fourth = try await pick(center: expected[3])
        let extra = try await pick(center: center)
        document.select(first, additive: false, generation: document.viewportGeneration)
        document.select(second, additive: true, generation: document.viewportGeneration)
        document.measurePitchCircle()
        XCTAssertEqual(document.measurementMode, .pitchCircle)
        XCTAssertEqual(document.measurementPickKind, .edge)
        XCTAssertEqual(document.picks, [first, second])

        func settledMeasurement() async throws -> MeasurementState {
            for _ in 0..<200 {
                switch document.measurement {
                case .ready, .working: try await Task.sleep(for: .milliseconds(5))
                default: return document.measurement
                }
            }
            return try XCTUnwrap(nil, "Pitch-circle measurement did not publish.")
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
        XCTAssertEqual(simd_distance(circle.center, center), 0, accuracy: 1e-7)
        XCTAssertEqual(circle.centers.count, expected.count)
        for (actual, target) in zip(circle.centers, expected) {
            XCTAssertEqual(simd_distance(actual, target), 0, accuracy: 1e-7)
        }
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
        XCTAssertTrue(message.contains("Rim 5"), message)
        XCTAssertEqual(document.picks.last, extra)
        document.select(extra, additive: true, generation: document.viewportGeneration)
        let repaired = try await settledMeasurement()
        XCTAssertEqual(repaired, .pitchCircle(circle))
        document.finishMeasurement()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.canUndo, undoAfterImport)
    }

    @MainActor
    func testAngleMeasuresFaceNormalsAndUndirectedEdgesAcrossRotatedBodies() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var stock = try rectangle(.zero, Point2(60, 40))
        stock.entities.append(SketchEntity(.circle(center: Point2(15, 15), radius: 4)))
        for draft in [stock, try rectangle(.zero, Point2(10, 20))] {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: history)
            try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        }
        let block = try XCTUnwrap(history.current.bodies.last)
        let angle = Double.pi / 6
        let transform = RigidTransform(rotation: SIMD3(0, 0, angle), translation: SIMD3(80, 0, 0))
        try await append(Feature(.transform(transform), inputs: [.target(block.version)]), to: history)
        let document = SceneDocument(geometry: geometry, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let plate = try XCTUnwrap(document.part.bodies.first)
        let turned = try XCTUnwrap(document.part.bodies.last)
        let baseline = document.part.package.manifest
        let direction = SIMD3(cos(angle), sin(angle), 0)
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
            for _ in 0..<200 {
                switch document.measurement {
                case .reading, .clearance, .massProperties, .pitchCircle, .failed: return document.measurement
                case .ready, .working: try await Task.sleep(for: .milliseconds(5))
                }
            }
            return try XCTUnwrap(nil, "No angle measurement was published")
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
        XCTAssertEqual(document.measurementPickKind, .edge)
        XCTAssertTrue(document.picks.isEmpty)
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
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertFalse(document.canUndo)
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
    func testMassPropertiesFollowsBodySelectionAndNeverPublishesGeometry() async throws {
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
            if shouldHold {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
        })
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        for (start, end, depth) in [(Point2.zero, Point2(8, 4), 6.0), (Point2(20, 0), Point2(25, 10), 2.0)] {
            let outline = Feature(.sketch(.init(frame: frame, draft: try rectangle(start, end))), inputs: [.datum(.xy)])
            let extrusion = Feature(.extrude(.init(distance: depth)), inputs: [.profile(outline.id)])
            try await append(outline, to: history)
            try await append(extrusion, to: history)
        }
        let front = try XCTUnwrap(history.current.bodies.first)
        let rear = try XCTUnwrap(history.current.bodies.last)
        var package = history.current.package
        let hiddenIndex = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == rear.id })
        package.manifest.bodies[hiddenIndex].visible = false
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(package).value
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
        for _ in 0..<200 where document.measurement != expected { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.measurement, expected)
        release.signal()
        for _ in 0..<200 where service.isWorkerBusy { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(document.measurement, expected)

        func reading() async throws -> BodyMassProperties {
            for _ in 0..<200 {
                if case .massProperties(let result) = document.measurement { return result }
                try await Task.sleep(for: .milliseconds(5))
            }
            return try XCTUnwrap(nil, "Mass properties did not publish: \(document.measurement)")
        }
        document.measureMassProperties()
        let hidden = try await reading()
        XCTAssertEqual(hidden.volume, 100, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(hidden.centroid, SIMD3(22.5, 5, 1)), 0, accuracy: 1e-8)
        XCTAssertNil(document.viewportMassCentroid)

        let visible = SceneDocument.Pick(kind: .body, version: front.version, key: "")
        document.select(visible, additive: false, generation: document.viewportGeneration)
        let shown = try await reading()
        XCTAssertEqual(shown.volume, 192, accuracy: 1e-8)
        let center = try XCTUnwrap(document.viewportMassCentroid)
        XCTAssertEqual(simd_distance(center, SIMD3(4, 2, 3)), 0, accuracy: 1e-8)
        document.massDensityText = "2700"
        XCTAssertEqual(document.measurement, .massProperties(shown))
        document.finishMeasurement()
        XCTAssertNil(document.viewportMassCentroid)
        XCTAssertEqual(document.part.package.manifest, original)
        XCTAssertFalse(document.canUndo)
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
    func testBooleanIntersectKeepsToolAndReplaysItsFaceThroughAnUpstreamEdit() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let frame = SketchFrame(.xy)
        func addStock(_ lower: Point2, _ upper: Point2, height: Double) async throws -> EvaluatedBody {
            let profile = Feature(.sketch(.init(frame: frame, draft: try rectangle(lower, upper))), inputs: [.datum(.xy)])
            let solid = Feature(.extrude(.init(distance: height)), inputs: [.profile(profile.id)])
            try await append(profile, to: history)
            try await append(solid, to: history)
            return try XCTUnwrap(history.current.bodies.first { $0.version.featureId == solid.id })
        }
        let stock = try await addStock(.zero, Point2(10, 10), height: 10)
        let tool = try await addStock(Point2(4, -3), Point2(12, 8), height: 8)
        let unrelated = try await addStock(Point2(25, 0), Point2(35, 10), height: 10)
        let folder = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: folder)
        await document.openCopy(history.current.package).value
        document.selectBody(stock.id)
        document.beginCommand(.boolean)
        document.setCommandBody(tool.version, for: .tool)
        document.changeCommand {
            $0.operation = .intersect
            $0.keepBooleanTool = true
        }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(preview.scene.properties.volume, 384, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 616, accuracy: 1e-7)
        XCTAssertEqual(document.removedBodyCount, 0)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, unrelated.id])
        XCTAssertEqual(document.displayPart.active[tool.id], tool.version)

        document.setCommandBody(unrelated.version, for: .tool)
        await waitForWorker(document)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.tool])
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, unrelated.id])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        document.setCommandBody(tool.version, for: .tool)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let intersection = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(intersection.parameters, .boolean(.intersect, keepTool: true))
        XCTAssertEqual(document.part.active[tool.id], tool.version)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [stock.id, tool.id, unrelated.id])
        document.editSelected()
        XCTAssertEqual(document.command?.operation, .intersect)
        XCTAssertEqual(document.command?.keepBooleanTool, true)
        XCTAssertEqual(document.command?.tool, tool.version)
        document.cancelEditing()

        history.open(try await history.prepareOpen(document.part.package))
        let result = try XCTUnwrap(history.current.versions[preview.version])
        let cap = try await planarFace(on: result, normal: SIMD3(0, 0, 1), offset: 8, with: service)
        let capFrame = try await service.frame(of: cap, on: result.scene.solid)
        let downstream = Feature(.sketch(.init(frame: capFrame, draft: try rectangle(.zero, Point2(1, 1)))),
                                 inputs: [.face(result.version, cap)])
        try await append(downstream, to: history)
        XCTAssertNil(history.current.consumer(of: tool.version))
        let laterUse = Feature(.transform(.init(translation: SIMD3(0, 20, 0))), inputs: [.target(tool.version)])
        try await append(laterUse, to: history)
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

        let file = folder.appendingPathComponent("Reusable Boolean Tool.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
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
        let service = geometry
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let tool = try await service.box(width: 3, depth: 4, height: 5)
        let inside = try await service.transform(tool, by: .init(translation: SIMD3(1, 1, 1)))
        for (target, operand) in [(stock, inside), (inside, stock), (inside, inside)] {
            let intersection = try await service.intersect(target, with: operand)
            let properties = try await service.properties(of: intersection)
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, 60, accuracy: 1e-8)
        }
        for x in [10.0, 11] {
            let separated = try await service.transform(tool, by: .init(translation: SIMD3(x, 0, 0)))
            do {
                _ = try await service.intersect(stock, with: separated)
                XCTFail("Intersect should require solid overlap.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .noMaterialEffect)
                XCTAssertEqual(failure.fields, [.tool])
            }
        }

        let points = [Point2(0, 0), Point2(10, 0), Point2(10, 10), Point2(7, 10),
                      Point2(7, 3), Point2(3, 3), Point2(3, 10), Point2(0, 10)]
        let entities = points.indices.map { index in
            SketchEntity(.line(points[index], points[(index + 1) % points.count]))
        }
        let profile = SketchDraft(entities: entities)
        let section = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 5)
        let uShape = try XCTUnwrap(section.first?.solid)
        let blank = try await service.box(width: 12, depth: 2, height: 3)
        let bridge = try await service.transform(blank, by: .init(translation: SIMD3(-1, 5, 1)))
        do {
            _ = try await service.intersect(uShape, with: bridge)
            XCTFail("One Boolean target must produce a single body.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
        }
    }

    @MainActor
    func testMultiToolBooleanCutReplaysAndRepairsEachToolWithAtomicConsumption() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        func makeBody(_ name: String, _ lower: Point2, _ upper: Point2, depth: Double) async throws -> BodyVersion {
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(lower, upper))),
                                  inputs: [.datum(.xy)])
            let form = Feature(.extrude(.init(distance: depth)), inputs: [.profile(outline.id)], name: name)
            try await append(outline, to: history)
            try await append(form, to: history)
            return try XCTUnwrap(history.current.bodies.first { $0.version.featureId == form.id }).version
        }
        let stock = try await makeBody("Stock", .zero, Point2(10, 10), depth: 10)
        let first = try await makeBody("Through Cutter", Point2(1, 1), Point2(3, 3), depth: 10)
        let second = try await makeBody("Blind Cutter", Point2(6, 6), Point2(8, 9), depth: 6)
        let replacement = try await makeBody("Shallow Cutter", Point2(6, 6), Point2(8, 9), depth: 4)
        let inputs = [FeatureInput.target(stock), .tool(first), .tool(second)]
        let cut = Feature(.boolean(.cut, keepTool: true), inputs: inputs)
        try await append(cut, to: history)
        let cutVersion = BodyVersion(stock.bodyId, cut.id)
        let cutIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == cut.id })
        let initial = try XCTUnwrap(history.current.versions[cutVersion])
        let floor = try await planarFace(on: initial, normal: SIMD3(0, 0, -1), offset: -6, with: service)

        func checkKeptTools(_ part: PartEvaluation, depth: Double) async throws {
            XCTAssertEqual(part.states[cut.id], .valid)
            XCTAssertEqual(part.package.manifest.features[cutIndex].inputs, inputs)
            XCTAssertEqual(part.active[stock.bodyId], cutVersion)
            XCTAssertEqual(part.active[first.bodyId], first)
            XCTAssertEqual(part.active[second.bodyId], second)
            XCTAssertEqual(part.active[replacement.bodyId], replacement)
            XCTAssertNil(part.consumer(of: first))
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

        let file = try folder().appendingPathComponent("Two Boolean Cutters.maccad")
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

        var repair = history.current.package
        repair.manifest.features[cutIndex].inputs[2] = .tool(replacement)
        try history.commit(try await history.prepare(repair, editing: cut.id))
        XCTAssertEqual(history.current.active[stock.bodyId], cutVersion)
        XCTAssertEqual(history.current.package.manifest.features[cutIndex].inputs,
                       [.target(stock), .tool(first), .tool(replacement)])
        let repaired = try XCTUnwrap(history.current.versions[cutVersion])
        XCTAssertEqual(repaired.scene.properties.volume, 936, accuracy: 1e-7)

        let movedFirst = Feature(.transform(.init(translation: SIMD3(12, 0, 0))), inputs: [.target(first)])
        let movedReplacement = Feature(.transform(.init(translation: SIMD3(0, 12, 0))), inputs: [.target(replacement)])
        try await append(movedFirst, to: history)
        try await append(movedReplacement, to: history)
        var consume = history.current.package
        consume.manifest.features[cutIndex].parameters = .boolean(.cut)
        let consumed = try await history.prepare(consume, editing: cut.id)
        XCTAssertEqual(consumed.downstreamProblems.map(\.id), [movedFirst.id, movedReplacement.id])
        try history.commit(consumed)
        func checkConsumedTools(_ part: PartEvaluation) {
            XCTAssertEqual(part.consumer(of: first), cut.id)
            XCTAssertEqual(part.consumer(of: replacement), cut.id)
            XCTAssertNil(part.active[first.bodyId])
            XCTAssertNil(part.active[replacement.bodyId])
            XCTAssertEqual(part.bodies(before: movedFirst.id).map(\.version), [cutVersion])
        }
        checkConsumedTools(history.current)
        history.undo()
        XCTAssertEqual(history.current.consumer(of: first), movedFirst.id)
        XCTAssertEqual(history.current.consumer(of: replacement), movedReplacement.id)
        history.redo()
        checkConsumedTools(history.current)
    }

    @MainActor
    func testMultiToolBooleanViewportPickingRestoresBothToolsAndPreviewOnEscape() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        for (lower, upper, height) in [(Point2.zero, Point2(10, 10), 10.0),
                                       (Point2(1, 1), Point2(3, 3), 10),
                                       (Point2(6, 6), Point2(8, 9), 6)] {
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(lower, upper))),
                                  inputs: [.datum(.xy)])
            let form = Feature(.extrude(.init(distance: height)), inputs: [.profile(outline.id)])
            try await append(outline, to: history)
            try await append(form, to: history)
        }
        let versions = history.current.bodies.map(\.version)
        XCTAssertEqual(versions.count, 3)
        let target = versions[0], first = versions[1], second = versions[2]
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        document.selectBody(target.bodyId)
        document.beginCommand(.boolean)
        document.changeCommand { $0.operation = .cut }
        document.setCommandBody(nil, for: .tool)
        XCTAssertEqual(document.command?.booleanTools, [])

        func pick(_ version: BodyVersion) {
            document.select(.init(kind: .body, version: version, key: ""), additive: false,
                            generation: document.viewportGeneration)
        }
        document.toggleBooleanToolPicking()
        XCTAssertTrue(document.isPickingBooleanTools)
        pick(first)
        pick(second)
        XCTAssertEqual(document.command?.booleanTools, [first, second])
        XCTAssertTrue(document.isPickingBooleanTools)
        document.toggleBooleanToolPicking()
        XCTAssertFalse(document.isPickingBooleanTools)
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Both cutters should preview together.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 924, accuracy: 1e-7)
        XCTAssertEqual(document.removedBodyCount, 2)

        document.toggleBooleanToolPicking()
        XCTAssertTrue(document.isPickingBooleanTools)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.version)), Set(versions))
        pick(first)
        XCTAssertEqual(document.command?.booleanTools, [second])
        document.cancelCommand()
        await waitForWorker(document)
        XCTAssertFalse(document.isPickingBooleanTools)
        XCTAssertEqual(document.command?.booleanTools, [first, second])
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Escape should restore the settled two-tool preview.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.volume, 924, accuracy: 1e-7)
        document.applyPreview()
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(target), .tool(first), .tool(second)])
        XCTAssertEqual(document.part.bodies.map(\.id), [target.bodyId])
    }

    func testMultiToolBooleanUnionCombinesAnOverlappingChainInOneTarget() async throws {
        let service = geometry
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let seed = try await service.box(width: 6, depth: 10, height: 10)
        let far = try await service.transform(seed, by: .init(translation: SIMD3(12, 0, 0)))
        let bridge = try await service.transform(seed, by: .init(translation: SIMD3(8, 0, 0)))
        let detached = try await service.transform(seed, by: .init(translation: SIMD3(28, 0, 0)))

        let joined = try await service.cut(stock, with: [far, bridge], joining: true)
        let properties = try await service.properties(of: joined)
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(properties.volume, 1_800, accuracy: 1e-7)
        XCTAssertEqual(properties.maximum.x, 18, accuracy: 1e-7)
        do {
            _ = try await service.cut(stock, with: [bridge, detached], joining: true)
            XCTFail("Every tool must contribute to one connected result.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
        }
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
        do {
            _ = try await service.intersect(stock, with: bridge)
            XCTFail("The first tool alone should have two separate results.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .multipleResults)
        }
        for tools in [[bridge, left], [left, bridge]] {
            let intersection = try await service.intersect(stock, with: tools)
            let properties = try await service.properties(of: intersection)
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(properties.volume, 6, accuracy: 1e-7)
            XCTAssertEqual(properties.minimum.y, 5, accuracy: 1e-7)
            XCTAssertEqual(properties.maximum.y, 7, accuracy: 1e-7)
        }
        do {
            _ = try await service.intersect(stock, with: [left, right])
            XCTFail("Separate overlaps with the target are insufficient for a common volume.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertEqual(failure.fields, [.tool])
        }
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
    func testAssemblyNavigatorKeepsNamedOccurrencesSeparateAcrossImportsAndReopen() async throws {
        let service = geometry
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Exchange/colored-nested-occurrences.step")
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(source).value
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
        XCTAssertEqual(first.map(\.instanceNames), ["Carrier A", "Carrier B", "Carrier C"].map {
            ["Stock Run", $0, "Stock Child"]
        })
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

        let file = directory.appendingPathComponent("Named Assemblies.maccad")
        let saved = await document.savePart(to: file).value
        XCTAssertTrue(saved, document.error ?? "")
        await document.openPart(file).value
        XCTAssertEqual(document.part.package.manifest.features, features)
        let reopened = AssemblyNavigator(features: document.part.package.manifest.features,
                                         activeBodies: Set(document.part.active.keys))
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

        let legacy = ImportedPart(bodyId: first[0].bodyId, partKey: first[0].partKey, payload: CADID(),
                                  instancePath: first[0].instancePath)
        let oldFeature = Feature(.importSTEP("Legacy.step", [legacy]), inputs: [])
        let oldNavigator = AssemblyNavigator(features: [oldFeature], activeBodies: [legacy.bodyId])
        let oldRows = oldNavigator.rows(matching: [legacy.bodyId], collapsed: [])
        XCTAssertEqual(oldRows.compactMap(\.title), ["Legacy.step", "Assembly 1", "Assembly 1"])
        XCTAssertEqual(oldRows.last?.id, .body(legacy.bodyId))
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

        let copy = directory.appendingPathComponent("Review then Edit.maccad")
        let saved = await document.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(saved, document.error ?? "Expected Save a Copy during review.")
        let rebound = document.part.package.manifest
        XCTAssertNotEqual(rebound.documentId, committed.documentId)
        XCTAssertEqual(rebound.features, committed.features)
        XCTAssertTrue(document.canReturnToEditorFromReview)
        document.returnToEditorFromReview()
        XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.command?.direction, .reverse)
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        XCTAssertEqual(document.preview?.result.package.manifest.documentId, rebound.documentId)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.part.package.manifest, rebound)
        document.applyPreview()
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), [cut.id])
        document.fitReviewGeometry(for: cut.id)
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)

        document.selectFeature(profile.id)
        document.toggleSuppressed()
        await waitForWorker(document)
        XCTAssertFalse(document.canReturnToEditorFromReview)
        XCTAssertFalse(document.canFitSelection)
        XCTAssertEqual(document.visibleGeometry.map(\.version.featureId), [remoteSweep.id])
        XCTAssertEqual(document.reviewFitView(for: cut.id), .current)
        XCTAssertNil(document.reviewFitView(for: remoteSweep.id), "Only affected rows can focus geometry.")
        document.fitReviewGeometry(for: cut.id)
        XCTAssertEqual(document.reviewView, .current)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 4))
        document.cancelEditing()
        XCTAssertEqual(document.camera.matrix(aspect: 1), framing)
        XCTAssertEqual(document.part.package.manifest, rebound)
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

        let draft = try XCTUnwrap(document.sketch?.draft)
        XCTAssertTrue(document.canReturnToEditorFromReview)
        document.returnToEditorFromReview()
        XCTAssertNil(document.confirmation)
        XCTAssertTrue(document.showsSketchCanvas)
        XCTAssertEqual(document.sketch?.draft, draft)
        XCTAssertEqual(document.part.package.manifest, original)
        document.undo()
        XCTAssertEqual(document.sketch?.draft.entities.count, 4)
        document.redo()
        XCTAssertEqual(document.sketch?.draft, draft)
        document.finishSketch()
        await waitForWorker(document)
        XCTAssertEqual(document.confirmation?.downstreamProblems.map(\.id), dependents)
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
    func testFaceAlignmentRepositionsAnExactFaceThroughStationaryEditsAndReopen() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let movingOutline = Feature(.sketch(.init(frame: SketchFrame(.xy),
                                                   draft: try rectangle(Point2(-16, 5), Point2(-10, 9)))),
                                    inputs: [.datum(.xy)])
        let movingExtrusion = Feature(.extrude(.init(distance: 3)), inputs: [.profile(movingOutline.id)])
        var stationaryDraft = try rectangle(.zero, Point2(24, 16))
        try stationaryDraft.rectangle(Point2(3, 2), Point2(5, 4))
        let stationaryOutline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: stationaryDraft)),
                                        inputs: [.datum(.xy)])
        let stationaryExtrusion = Feature(.extrude(.init(distance: 2)), inputs: [.profile(stationaryOutline.id)])
        for feature in [movingOutline, movingExtrusion, stationaryOutline, stationaryExtrusion] {
            try await append(feature, to: history)
        }
        let moving = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == movingExtrusion.id })
        let base = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == stationaryExtrusion.id })

        let xTilt = Double.pi / 5, yTilt = -Double.pi / 9
        let angles = SIMD3(xTilt, yTilt, 0.0)
        let initialTranslation = SIMD3<Double>(30, 20, 11)
        let editedTranslation = initialTranslation + SIMD3<Double>(7, -3, 12)
        let fixtureMove = Feature(.transform(.init(rotation: angles, translation: initialTranslation)),
                                  inputs: [.target(base.version)])
        try await append(fixtureMove, to: history)
        let fixedVersion = BodyVersion(base.id, fixtureMove.id)
        let fixed = try XCTUnwrap(history.current.versions[fixedVersion])

        func tilt(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let y = cos(xTilt) * p.y - sin(xTilt) * p.z
            let z = sin(xTilt) * p.y + cos(xTilt) * p.z
            return SIMD3(cos(yTilt) * p.x + sin(yTilt) * z, y, -sin(yTilt) * p.x + cos(yTilt) * z)
        }
        let movingNormal = SIMD3<Double>(0, 0, 1)
        let fixedNormal = tilt(movingNormal)
        let movingCentroid = SIMD3<Double>(-13, 7, 3)
        let fixedTrimCentroid = (384 * SIMD3<Double>(12, 8, 2) - 4 * SIMD3<Double>(4, 3, 2)) / 380
        let movingFace = try await planarFace(on: moving, normal: movingNormal, with: service)
        let fixedFace = try await planarFace(on: fixed, normal: fixedNormal, with: service)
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
        var setup = history.current.package
        setup.manifest.setParameters(try parameters(gap: 3, degrees: 30))
        setup.manifest.features.append(alignment)
        try history.commit(try await history.prepare(setup, editing: alignment.id))
        let aligned = try XCTUnwrap(history.current.versions[alignedVersion])
        let attachmentFrame = try await service.frame(of: movingFace, on: aligned.scene.solid)
        let attached = Feature(.sketch(.init(frame: attachmentFrame, draft: try rectangle(.zero, Point2(2, 1)))),
                               inputs: [.face(alignedVersion, movingFace)])
        try await append(attached, to: history)

        // Two Rodrigues rotations independently predict the pose on oblique input faces.
        func expectedDirection(_ vector: SIMD3<Double>, twist: Double) -> SIMD3<Double> {
            let cross = simd_cross(movingNormal, -fixedNormal)
            let first = vector + simd_cross(cross, vector)
                + simd_cross(cross, simd_cross(cross, vector)) / (1 - simd_dot(movingNormal, fixedNormal))
            let alongAxis = simd_dot(fixedNormal, first) * fixedNormal
            return alongAxis + cos(twist) * (first - alongAxis) + sin(twist) * simd_cross(fixedNormal, first)
        }

        func check(_ part: PartEvaluation, fixedTranslation: SIMD3<Double>, gap: Double, twist: Double) async throws {
            XCTAssertEqual(part.states[alignment.id], .valid)
            XCTAssertEqual(part.states[attached.id], .valid)
            XCTAssertEqual(part.active, [moving.id: alignedVersion, base.id: fixedVersion])
            let alignRecord = try XCTUnwrap(part.package.manifest.features.first { $0.id == alignment.id })
            XCTAssertEqual(alignRecord.inputs, inputs)
            XCTAssertEqual(Set(alignRecord.expressions.map(\.field)), [.alignmentGap, .alignmentTwist])
            guard case .transform(let transform) = alignRecord.parameters,
                  let saved = transform.faceAlignment else { return XCTFail("Expected a saved face alignment.") }
            XCTAssertEqual(saved.gap, gap, accuracy: 1e-10)
            XCTAssertEqual(saved.twist, twist, accuracy: 1e-10)

            let pose = try XCTUnwrap(part.resolvedFaceMoves[alignment.id])
            let predictedFixedCenter = tilt(fixedTrimCentroid) + fixedTranslation
            let predictedMovingCenter = predictedFixedCenter + gap * fixedNormal
            XCTAssertEqual(simd_distance(pose.rotation.act(movingCentroid) + pose.translation, predictedMovingCenter),
                           0, accuracy: 1e-8)
            let blueprint = try XCTUnwrap(BlueprintRigidPlacement(from: moving.version, to: alignedVersion, in: part))
            let originalFrame = SketchFrame(origin: movingCentroid, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            let placedFrame = blueprint.frame(originalFrame)
            XCTAssertEqual(simd_distance(placedFrame.origin, predictedMovingCenter), 0, accuracy: 1e-8)
            for axis: SIMD3<Double> in [SIMD3(1, 0, 0), SIMD3(0, 1, 0), movingNormal] {
                XCTAssertEqual(simd_distance(pose.rotation.act(axis), expectedDirection(axis, twist: twist)), 0, accuracy: 1e-8)
                XCTAssertEqual(simd_distance(blueprint.direction(axis), expectedDirection(axis, twist: twist)), 0, accuracy: 1e-8)
            }

            let movingBody = try XCTUnwrap(part.versions[alignedVersion])
            let fixedBody = try XCTUnwrap(part.versions[fixedVersion])
            XCTAssertEqual(movingBody.scene.properties.volume, 72, accuracy: 1e-7)
            XCTAssertEqual(fixedBody.scene.properties.volume, 760, accuracy: 1e-7)
            let movingMesh = moving.scene.mesh
            let alignedMesh = movingBody.scene.mesh
            let alignedCorners = alignedMesh.corners.map { alignedMesh.worldPoint($0) }
            for original in movingMesh.corners.map({ movingMesh.worldPoint($0) }) {
                let expected = predictedMovingCenter + expectedDirection(original - movingCentroid, twist: twist)
                XCTAssertTrue(alignedCorners.contains { simd_distance($0, expected) < 1e-8 }, "Missing corner at \(expected).")
            }
            let (_, movingPoint) = try await service.measure(movingBody.scene.solid, key: movingFace, kind: .area)
            let (fixedArea, fixedPoint) = try await service.measure(fixedBody.scene.solid, key: fixedFace, kind: .area)
            XCTAssertEqual(fixedArea, 380, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(fixedPoint, predictedFixedCenter), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(movingPoint - fixedPoint, gap * fixedNormal), 0, accuracy: 1e-8)
            let support = try XCTUnwrap(part.sketches[attached.id]?.supportFrame)
            XCTAssertEqual(simd_distance(support.normal, -fixedNormal), 0, accuracy: 1e-8)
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

        let file = try folder().appendingPathComponent("Face Alignment.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await check(reopened, fixedTranslation: editedTranslation, gap: 6, twist: -.pi / 4)

        var suppressed = history.current.package
        suppressed.manifest.features[fixedIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: fixtureMove.id)
        XCTAssertEqual(blocked.downstreamProblems.map(\.id), [alignment.id, attached.id])
        XCTAssertEqual(blocked.result.states[alignment.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.blockedInput(for: alignment.id)?.fields, [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: alignment.id)?.featureID, fixtureMove.id)
        XCTAssertEqual(blocked.result.states[attached.id]?.title, "Blocked")
        XCTAssertEqual(blocked.result.active, [moving.id: moving.version, base.id: base.version])
    }

    @MainActor
    func testFaceAlignmentUsesAStableHalfTurnAndSupportsMatchingNormals() async throws {
        let service = geometry
        let history = PartHistory(evaluator: PartEvaluator(geometry: service))
        let first = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(4, 2)))),
                            inputs: [.datum(.xy)])
        let second = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(Point2(9, 8), Point2(17, 14)))),
                             inputs: [.datum(.xy)])
        let movingExtrusion = Feature(.extrude(.init(distance: 3)), inputs: [.profile(first.id)])
        let fixedExtrusion = Feature(.extrude(.init(distance: 5)), inputs: [.profile(second.id)])
        for feature in [first, movingExtrusion, second, fixedExtrusion] { try await append(feature, to: history) }
        let moving = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == movingExtrusion.id })
        let fixed = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == fixedExtrusion.id })
        let normal = SIMD3<Double>(0, 0, 1)
        let movingFace = try await planarFace(on: moving, normal: normal, with: service)
        let fixedFace = try await planarFace(on: fixed, normal: normal, with: service)
        let move = Feature(.transform(.init(faceAlignment: try .init(gap: 0, twist: 0, normalRelation: .opposed))),
                           inputs: [.target(moving.version), .face(moving.version, movingFace), .face(fixed.version, fixedFace)])
        try await append(move, to: history)

        let centroid = SIMD3<Double>(2, 1, 3)
        let reference = SIMD3<Double>(13, 11, 5)
        let probe = SIMD3<Double>(1, 2, 3)
        func check(direction: SIMD3<Double>, center: SIMD3<Double>) throws {
            let pose = try XCTUnwrap(history.current.resolvedFaceMoves[move.id])
            XCTAssertEqual(history.current.states[move.id], .valid)
            XCTAssertEqual(simd_distance(pose.rotation.act(probe), direction), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(pose.rotation.act(centroid) + pose.translation, center), 0, accuracy: 1e-8)
            XCTAssertEqual(history.current.active[moving.id], BodyVersion(moving.id, move.id))
            XCTAssertEqual(history.current.active[fixed.id], fixed.version)
        }
        try check(direction: SIMD3(1, -2, -3), center: reference)

        var edited = history.current.package
        let index = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == move.id })
        edited.manifest.features[index].parameters = .transform(.init(faceAlignment: try .init(gap: -2, twist: 0, normalRelation: .same)))
        try history.commit(try await history.prepare(edited, editing: move.id))
        try check(direction: probe, center: reference - 2 * normal)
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
    func testKernelRejectedPreviewRetainsTheLastGoodSolidWithoutEnablingApply() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try rectangle(.zero, Point2(10, 10)))),
                             inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        try await append(Feature(.extrude(.init(distance: 8)), inputs: [.profile(sketch.id)]), to: history)
        let entered = expectation(description: "The intermediate move reaches the geometry worker")
        let latestEntered = expectation(description: "The newest move reaches the geometry worker")
        let release = DispatchSemaphore(value: 0)
        let releaseLatest = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            releaseLatest.signal()
        }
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
        let document = SceneDocument(geometry: service, recoveryRoot: try folder())
        await document.openCopy(history.current.package).value
        let committed = document.part.package.manifest

        document.beginCommand(.transform)
        document.changeCommand { $0.translation[0] = "5 mm" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected Move / Rotate to preview.")
        let previous = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(previous.scene.properties.minimum.x, 5, accuracy: 1e-6)

        calls.withLock { $0 = 0 }
        document.changeCommand(livePreview: true) { $0.translation[0] = "6 mm" }
        await fulfillment(of: [entered], timeout: 4)
        document.changeCommand(livePreview: true) { $0.translation[0] = "99999 mm" }
        XCTAssertTrue(document.isPreviewing)
        XCTAssertFalse(document.canApplyPreview)
        release.signal()
        await fulfillment(of: [latestEntered], timeout: 4)
        let transient = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(transient.scene.properties.minimum.x, 6, accuracy: 1e-6)
        XCTAssertFalse(document.canApplyPreview)
        releaseLatest.signal()
        await waitForWorker(document)
        let rejected = try XCTUnwrap(document.inputIssue)
        XCTAssertNotNil(document.error)
        XCTAssertTrue(rejected.fields.isEmpty, "The resulting solid exceeds the envelope without a uniquely offending field.")
        XCTAssertEqual(document.command?.translation[0], "99999 mm")
        XCTAssertTrue(document.displayPart.bodies.first?.scene.solid === previous.scene.solid,
                      "A superseded calculation must never replace the last accepted preview.")
        XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)

        document.changeCommand { $0.translation[0] = "7 mm" }
        await waitForWorker(document)
        XCTAssertNil(document.inputIssue)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the corrected preview.")
        XCTAssertEqual(try XCTUnwrap(document.previewBodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.minimum.x, 7, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try XCTUnwrap(document.part.bodies.first).scene.properties.minimum.x, 0, accuracy: 1e-6)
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
    func testBodyIsolationPreservesSavedVisibilityAndExportScope() async throws {
        let service = geometry
        let directory = try folder()
        let input = directory.appendingPathComponent("Isolation Source.step")
        let box = try await service.box(width: 3, depth: 4, height: 5)
        let distant = try await service.transform(box, by: .init(translation: SIMD3(40, 0, 0)))
        let hidden = try await service.transform(box, by: .init(translation: SIMD3(90, 0, 0)))
        try await service.writeSTEP([.init(solid: box, name: "Local"), .init(solid: distant, name: "Distant"),
                                     .init(solid: hidden, name: "Saved hidden")], to: input)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(input).value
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
        let baseline = document.camera
        let revision = document.part.package.manifest.revision
        XCTAssertFalse(document.canIsolateSelection)
        document.selectBody(records[hiddenIndex].id)
        XCTAssertFalse(document.canIsolateSelection)
        document.selectBody(second.id)
        let generation = document.viewportGeneration
        document.isolateSelection()
        XCTAssertTrue(document.showsBodyIsolation)
        XCTAssertNotEqual(document.viewportGeneration, generation)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        XCTAssertGreaterThan(document.camera.center.x, 40)
        XCTAssertEqual(document.part.package.manifest.bodies, records)
        XCTAssertFalse(document.canUndo)

        let edge = try XCTUnwrap(body.scene.mesh.edgeReferences.values.first)
        document.select(.init(kind: .edge, version: body.version, key: edge),
                        additive: false, generation: document.viewportGeneration)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.selectedBody, second.id)
        document.chooseExport(.step)
        let scope = try XCTUnwrap(document.exportRequest?.scope)
        XCTAssertEqual(Set(scope.visible.map(\.name)), ["Local", "Distant"])
        XCTAssertEqual(scope.initialSelection, [second.id])
        document.exportRequest = nil

        document.beginCommand(.transform)
        XCTAssertFalse(document.showsBodyIsolation)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])
        document.cancelEditing()
        XCTAssertTrue(document.showsBodyIsolation)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])

        document.selectBody(first.id)
        document.isolateSelection()
        XCTAssertEqual(document.visibleGeometry.map(\.id), [first.id])
        document.exitBodyIsolation()
        XCTAssertEqual(document.camera, baseline)
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])

        document.isolateSelection()
        document.toggleBodyVisibility(first.id)
        await waitForWorker(document)
        XCTAssertFalse(document.showsBodyIsolation)
        XCTAssertEqual(document.visibleGeometry.map(\.id), [second.id])
        document.undo()
        XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), [first.id, second.id])
    }

    @MainActor
    func testIsolatedAssemblyExportFreezesOneOccurrenceForSTEPAndSTL() async throws {
        let service = geometry
        let directory = try folder()
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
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
        document.changeCommand { $0.translation[0] = "50" }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        XCTAssertTrue(document.exportScope().isolatedBodies.isEmpty)
        let translated = try XCTUnwrap(document.part.bodies.first { $0.id == branch.bodyId })
        XCTAssertEqual(translated.scene.properties.minimum.x, originalBody.scene.properties.minimum.x + 50, accuracy: 1e-6)

        let step = directory.appendingPathComponent("Isolated Carrier.step")
        let stepWrite = try XCTUnwrap(document.exportGeometry(frozen, format: .step, to: step))
        await stepWrite.value
        XCTAssertNil(document.error)
        let imported = try await service.importSTEP(step)
        XCTAssertEqual(imported.solids.count, 1)
        let roundTrip = try XCTUnwrap(imported.solids.first)
        XCTAssertEqual(roundTrip.name, "Stock Child")
        XCTAssertEqual(roundTrip.rgba, [0, 0, 1, 1])
        let reopened = try await service.decodeBRep(roundTrip.payload)
        let bounds = try await service.properties(of: reopened)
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
        var checklist = ExportBodyChecklist(scope: request.scope)
        checklist.query = "hidden B"
        XCTAssertEqual(checklist.matching.map(\.id), [second.id])
        checklist.setSelection(Set(checklist.matching.map(\.id)), included: true)
        checklist.query = "reference"
        let references = Set(checklist.matching.map(\.id))
        XCTAssertEqual(references.count, 2)
        checklist.setSelection(references, included: true)
        checklist.setSelection(references, included: false)
        checklist.selectedOnly = true
        XCTAssertTrue(checklist.matching.isEmpty)
        XCTAssertEqual(checklist.selected, [first.id, second.id])
        checklist.query = ""
        XCTAssertEqual(checklist.matching.map(\.label), ["Hidden A", "Hidden B"])
        XCTAssertEqual(checklist.chosen.reduce(0) { $0 + $1.properties.volume }, 120, accuracy: 1e-6)
        let frozen = checklist.chosen.map(\.item)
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
