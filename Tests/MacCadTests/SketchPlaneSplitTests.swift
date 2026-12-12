import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchPlaneSplitTests: XCTestCase {
    @MainActor func testAngledSketchPlaneFollowsSourceEditAndKeepsNativeCapReferences() async throws {
        let (history, stock, sketch) = try await makeAngledPlaneStock()
        let adjustment = FeatureExpression(field: .amount, formula: try ParameterFormula("parting_shift", unit: .mm))
        let split = try await add(Feature(.bodySplit(try .init(offset: -1)),
                                          inputs: [.target(stock.version), .profile(sketch.id)],
                                          expressions: [adjustment]), to: history)
        let first = try assertSides(in: history.current, source: stock.id, split: split.id, planeSum: 12,
                                    negative: 2_100, positive: 9_900)
        XCTAssertTrue(history.current.sketchVisible(sketch.id))
        let normal = simd_normalize(SIMD3<Double>(1, 0, 1))
        let cap = try await first.negative.planarFace(normal: normal, offset: 12 / sqrt(2), geometry: geometry)
        let capFrame = try await geometry.frame(of: cap, on: first.negative.scene.solid)
        let child = try await add(.sketch(.init(frame: capFrame, draft: try .rectangle(.zero, Point2(2, 2)))),
                                  inputs: [.face(first.negative.version, cap)], to: history)

        try await editFeature(sketch.id, in: history, checkDownstream: true) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return XCTFail("Expected the angled sketch.") }
            parameters.planeOffset = 1 + 6 / sqrt(2)
            feature.parameters = .sketch(parameters)
        }
        let moved = try assertSides(in: history.current, source: stock.id, split: split.id, planeSum: 16,
                                    negative: 3_300, positive: 8_700)
        XCTAssertEqual(moved.positive.version, first.positive.version)
        XCTAssertEqual(moved.negative.version, first.negative.version)
        let movedCap = try await geometry.plane(ofFace: cap, on: moved.negative.scene.solid)
        XCTAssertEqual(movedCap.origin.x + movedCap.origin.z, 16, accuracy: 1e-8)
        let childOrigin = try XCTUnwrap(history.current.sketches[child.id]?.frame.origin)
        XCTAssertEqual(childOrigin.x + childOrigin.z, 16, accuracy: 1e-8)
        let manifest = history.current.package.manifest
        let expected = try adjustment.formula.bindingParameters(to: manifest.parameterIDsByName)
        XCTAssertEqual(manifest.features.first { $0.id == split.id }?.expressions, [.init(field: .amount, formula: expected)])

        history.undo()
        _ = try assertSides(in: history.current, source: stock.id, split: split.id, planeSum: 12,
                            negative: 2_100, positive: 9_900)
        history.redo()
        _ = try assertSides(in: history.current, source: stock.id, split: split.id, planeSum: 16,
                            negative: 3_300, positive: 8_700)
        let reopened = try await roundTrip(history, named: "Angled Sketch Split.maccad")
        let replayed = try assertSides(in: reopened, source: stock.id, split: split.id, planeSum: 16,
                                       negative: 3_300, positive: 8_700)
        XCTAssertEqual(replayed.positive.version, first.positive.version)
        XCTAssertEqual(reopened.states[child.id], .valid)
    }

    @MainActor func testNativeSplitPickerUsesHiddenSketchAndRepairsASuppressedReference() async throws {
        let (history, stock, sketch) = try await makeAngledPlaneStock()
        guard case .sketch(let source) = sketch.parameters else { return XCTFail("Expected the angled sketch.") }
        let backup = SketchParameters(frame: source.frame, draft: try .rectangle(.zero, Point2(4, 6)),
                                      planeOffset: source.planeOffset, planeAngle: source.planeAngle)
        let alternate = try await add(Feature(.sketch(backup), inputs: sketch.inputs, name: "Backup Parting Plane"), to: history)
        try await edit(history) { package in
            package.manifest.sketchVisibility[sketch.id.description] = false
        }
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectBody(stock.id)
        await document.beginCommandAndWait(.bodySplit)
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(draft.solidPlaneDatum, .yz)
        XCTAssertFalse(document.part.sketchVisible(sketch.id))
        XCTAssertTrue(document.splitSketchPlaneChoices(before: draft.id).contains {
            $0.id == sketch.id && $0.label == "Angled Parting Plane"
        })
        document.setSplitSketchPlane(sketch.id)
        document.changeCommand {
            $0.amount = "parting_shift"
            $0.dimensionWasTyped(.amount)
        }
        await document.previewAndAssert()
        XCTAssertEqual(document.command?.solidPlane, .profile(sketch.id))
        let guide = try XCTUnwrap(document.viewportSplitSketchPlane)
        XCTAssertEqual(guide.frame.origin.x + guide.frame.origin.z, 12, accuracy: 1e-8)
        XCTAssertEqual(guide.frame.normal.x, 1 / sqrt(2), accuracy: 1e-8)
        let preview = try XCTUnwrap(document.previewBodies.first { $0.id == stock.id })
        XCTAssertEqual(preview.scene.properties.volume, 2_100, accuracy: 1e-8)
        document.applyPreview()
        let halves = try assertSides(in: document.part, source: stock.id, split: draft.id, planeSum: 12,
                                     negative: 2_100, positive: 9_900)
        document.undo()
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        XCTAssertEqual(document.part.active[halves.positive.id], halves.positive.version)

        var lost = document.part.package
        let sourceIndex = try XCTUnwrap(lost.manifest.features.firstIndex { $0.id == sketch.id })
        lost.manifest.features[sourceIndex].enabled = false
        let later = try Feature.rectSketch(.zero, Point2(1, 1))
        lost.manifest.features.append(later)
        let repair = try await openDocument(copyOf: lost, assertNoError: false)
        defer { repair.cancelOperations() }
        XCTAssertEqual(repair.part.blockingReference(for: draft.id)?.featureID, sketch.id)
        XCTAssertEqual(repair.part.blockedInput(for: draft.id)?.fields, [.support])
        XCTAssertEqual(repair.part.active[stock.id], stock.version)
        repair.editFeature(draft.id)
        XCTAssertEqual(repair.command?.splitSketchPlane, sketch.id)
        XCTAssertNil(repair.viewportSplitSketchPlane)
        let choices = repair.splitSketchPlaneChoices(before: draft.id).map(\.id)
        XCTAssertTrue(choices.contains(alternate.id))
        XCTAssertFalse(choices.contains(sketch.id))
        XCTAssertFalse(choices.contains(later.id))
        repair.setSplitSketchPlane(later.id)
        XCTAssertEqual(repair.command?.splitSketchPlane, sketch.id)
        repair.setSplitSketchPlane(alternate.id)
        repair.changeCommand { $0.splitResult = .keepPositive }
        await repair.previewAndAssert()
        XCTAssertEqual(repair.previewBodies.map(\.version), [halves.positive.version])
        repair.applyPreview()
        XCTAssertNil(repair.part.active[stock.id])
        XCTAssertEqual(repair.part.active[halves.positive.id], halves.positive.version)
        let saved = try temporaryFolder().appendingPathComponent("Repaired Sketch Split.maccad")
        await repair.saveAndAssert(to: saved, asCopy: true)
        let reopened = try await openDocument(at: saved)
        defer { reopened.cancelOperations() }
        let record = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == draft.id })
        XCTAssertEqual(record.inputs, [.target(stock.version), .profile(alternate.id)])
        XCTAssertEqual(record.expressions.map(\.formula.text), ["parting_shift"])
        XCTAssertEqual(reopened.part.states[draft.id], .valid)
        let positive = try XCTUnwrap(reopened.part.versions[halves.positive.version])
        XCTAssertEqual(positive.scene.properties.volume, 9_900, accuracy: 1e-8)
    }

    @MainActor private func makeAngledPlaneStock() async throws -> (PartHistory, EvaluatedBody, Feature) {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 10)
        try await setParameters([.init(name: "parting_shift", kind: .length,
                                        formula: try ParameterFormula("-1 mm", unit: .mm))], in: history)
        let solid = stock.scene.solid
        let up = SIMD3<Double>(0, 0, 1)
        let top = try await stock.planarFace(normal: up, offset: 10, geometry: geometry)
        let ordinals = try await geometry.hingeEdgeOrdinals(on: top, of: solid)
        var left: (String, SketchHinge)?
        for ordinal in ordinals {
            guard let key = stock.scene.mesh.edgeReferences[ordinal] else { continue }
            let hinge = try await geometry.faceHinge(face: top, edge: key, on: solid)
            if abs(hinge.start.x) < 1e-8, abs(hinge.end.x) < 1e-8 { left = (key, hinge); break }
        }
        let (edge, hinge) = try XCTUnwrap(left)
        let angle = hinge.end.y > hinge.start.y ? Double.pi / 4 : -Double.pi / 4
        let draft = try SketchDraft.rectangle(.zero, Point2(4, 6))
        let sketch = try await add(Feature(.sketch(.init(frame: hinge.frame(angle: 0), draft: draft,
                                                        planeOffset: 1 + 2 / sqrt(2), planeAngle: angle)),
                                           inputs: [.face(stock.version, top), .edge(stock.version, edge)],
                                           name: "Angled Parting Plane"), to: history)
        return (history, stock, sketch)
    }

    private func assertSides(in part: PartEvaluation, source: CADID, split: CADID, planeSum: Double,
                             negative: Double, positive: Double, file: StaticString = #filePath, line: UInt = #line)
        throws -> (negative: EvaluatedBody, positive: EvaluatedBody) {
        XCTAssertEqual(part.states[split], .valid, file: file, line: line)
        let kept = try XCTUnwrap(part.bodies.first { $0.id == source && $0.version.featureId == split }, file: file, line: line)
        let created = try XCTUnwrap(part.bodies.first { $0.id != source && $0.version.featureId == split }, file: file, line: line)
        XCTAssertEqual(kept.scene.properties.volume, negative, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(created.scene.properties.volume, positive, accuracy: 1e-8, file: file, line: line)
        let side = try XCTUnwrap(part.splitSide(created.version), file: file, line: line)
        XCTAssertEqual(side.origin.x + side.origin.z, planeSum, accuracy: 1e-8, file: file, line: line)
        XCTAssertEqual(side.inward.x, 1 / sqrt(2), accuracy: 1e-8, file: file, line: line)
        return (kept, created)
    }
}
