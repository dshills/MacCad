import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class FittedPartTests: XCTestCase {
    @MainActor func testFittedShapesRebuildAndKeepIndependentSolidIdentities() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        try await setParameters([try parameter("source_depth", 5), try parameter("fit_gap", 2), try parameter("fit_wall", 2)], in: history)
        try await edit(history, editing: extrusion.id) {
            $0.manifest.features[1].expressions = [try binding(.amount, "source_depth")]
        }
        let fixtures: [(FittedPartKind, Double, SIMD3<Double>, SIMD3<Double>)] = [
            (.enclosure, 2520, SIMD3(-4, -4, -4), SIMD3(24, 14, 7)),
            (.bracket, 1400, SIMD3(-4, -4, -4), SIMD3(24, 14, 5)),
            (.sleeve, 1512, SIMD3(-4, -4, -2), SIMD3(24, 14, 7)),
        ]
        var fits: [BodyVersion] = []
        for (kind, expectedVolume, minimum, maximum) in fixtures {
            let feature = try await add(.fittedPart(.init(kind: kind, clearance: 2, thickness: 2)),
                                        inputs: [.target(stock.version)], expressions: [
                                            try binding(.fitClearance, "fit_gap"), try binding(.amount, "fit_wall")
                                        ], to: history)
            let body = try bodyFor(feature.id, in: history)
            verify(body, volume: expectedVolume, minimum: minimum, maximum: maximum)
            let clearance = try await geometry.clearance(between: stock.scene.solid, and: body.scene.solid)
            XCTAssertEqual(clearance.distance, 2, accuracy: 1e-7)
            XCTAssertEqual(clearance.overlapVolume, 0, accuracy: 1e-7)
            fits.append(body.version)
        }
        XCTAssertEqual(Set(history.current.active.values), Set([stock.version] + fits))

        try await setParameters([try parameter("source_depth", 8), try parameter("fit_gap", 2), try parameter("fit_wall", 2)],
                                in: history, checkDownstream: true)
        XCTAssertEqual(Set(history.current.active.values), Set([stock.version] + fits))
        for (version, expectedVolume) in zip(fits, [3024.0, 1568, 2016]) {
            XCTAssertEqual(try XCTUnwrap(history.current.versions[version]).scene.properties.volume, expectedVolume, accuracy: 1e-7)
        }
        history.undo()
        XCTAssertEqual(try XCTUnwrap(history.current.versions[fits[0]]).scene.properties.volume, 2520, accuracy: 1e-7)
        history.redo()
        let reopened = try await roundTrip(history)
        XCTAssertEqual(try reopened.package.manifest.parameterValues()["source_depth"]?.value, 8)
        XCTAssertEqual(Set(reopened.active.values), Set([stock.version] + fits))
        XCTAssertEqual(try XCTUnwrap(reopened.versions[fits[0]]).scene.properties.volume, 3024, accuracy: 1e-7)
    }

    @MainActor func testLinkedFitKeepsLocalSizeThroughRigidMovesAndCanFreezeItsPose() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let first = try await add(.transform(.init(rotation: SIMD3(0.2, -0.35, 0.8), translation: SIMD3(25, 12, -8))),
                                  inputs: [.target(stock.version)], to: history)
        let sourceVersion = BodyVersion(stock.id, first.id)
        let fit = try await add(.fittedPart(.init(kind: .sleeve, clearance: 2, thickness: 2)),
                                inputs: [.target(sourceVersion)], to: history)
        let sleeve = try bodyFor(fit.id, in: history)
        let second = try await add(.transform(.init(rotation: SIMD3(-0.3, 0.25, -0.5), translation: SIMD3(15, -10, 30))),
                                   inputs: [.target(sourceVersion)], to: history)
        let movedSource = BodyVersion(stock.id, second.id)
        let moved = try XCTUnwrap(history.current.assembledBody(movedSource))
        let fitted = try XCTUnwrap(history.current.assembledBody(sleeve.version))
        let clearance = try await geometry.clearance(between: moved.scene.solid, and: fitted.scene.solid)
        XCTAssertEqual(clearance.distance, 2, accuracy: 1e-6)
        XCTAssertEqual(clearance.overlapVolume, 0, accuracy: 1e-7)
        XCTAssertEqual(fitted.scene.properties.volume, 1512, accuracy: 1e-6)
        let fixedPose = try XCTUnwrap(history.current.fittedPartPlacement(for: fit.id))

        try await edit(history, editing: fit.id) {
            let index = try XCTUnwrap($0.manifest.features.firstIndex { $0.id == fit.id })
            $0.manifest.features[index].parameters = .fittedPart(try .init(kind: .sleeve, clearance: 2, thickness: 2,
                                                                           followsSource: false, fixedPlacement: .init(fixedPose)))
        }
        let frozen = try XCTUnwrap(history.current.assembledBody(sleeve.version))
        XCTAssertEqual(simd_distance(frozen.scene.properties.minimum, fitted.scene.properties.minimum), 0, accuracy: 1e-7)
        _ = try await add(.transform(.init(rotation: .zero, translation: SIMD3(100, 0, 0))), inputs: [.target(movedSource)], to: history)
        let reopened = try await roundTrip(history)
        let result = try XCTUnwrap(reopened.assembledBody(sleeve.version))
        XCTAssertEqual(simd_distance(result.scene.properties.minimum, frozen.scene.properties.minimum), 0, accuracy: 1e-7)
        XCTAssertTrue(reopened.fitFollowLinks.isEmpty)
    }

    @MainActor func testFitFollowsAssemblyAndSurvivesCompleteReusableInsertion() async throws {
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse)
        let profile = try await add(Feature.rectSketch(Point2(55, 0), Point2(75, 10)), to: history)
        let runnerFeature = try await add(Feature.extrude(profile.id, distance: 5), to: history)
        let runner = try bodyFor(runnerFeature.id, in: history)
        let row = try await add(.fittedPart(.init(kind: .sleeve, clearance: 2, thickness: 2)),
                                inputs: [.target(runner.version)], to: history)
        let fit = try bodyFor(row.id, in: history)
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1))
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1))
        let joint = try AssemblyJoint(name: "Travel", kind: .slider, parent: parent, child: child, maximum: 30)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let start = try XCTUnwrap(history.current.assembledBody(fit.version))
        let moved = try joint.withPosition(12)
        try history.commit(await history.prepareAssemblyJoints([moved]))
        let end = try XCTUnwrap(history.current.assembledBody(fit.version))
        XCTAssertEqual(end.scene.properties.minimum.z - start.scene.properties.minimum.z, 12, accuracy: 1e-7)
        XCTAssertEqual(AssemblyJoint.movingBodies(from: runner.id, with: [moved], in: history.current), [runner.id, fit.id])
        let fitAnchor = try await anchor(fit, normal: SIMD3(0, 0, -1))
        let competing = try AssemblyJoint(name: "Conflicting mount", kind: .fixed, parent: parent, child: fitAnchor)
        do {
            _ = try await history.prepareAssemblyJoints([moved, competing])
            XCTFail("A following fitted part must reject a competing placement driver.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Follow Source Position"), error.localizedDescription)
        }
        let destination = makeHistory()
        do {
            _ = try await destination.prepareNativeInsertion(history.current, selection: .body(fit.id))
            XCTFail("A fitted part needs its source dependency.")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
        try destination.commit(await destination.prepareNativeInsertion(history.current, selection: .all))
        // Both legacy anchors must acquire explicit edges before the copied
        // sketch receives new IDs that could change the fallback order.
        let inserted = try XCTUnwrap(destination.current.package.manifest.assemblyJoints.first)
        XCTAssertNotNil(inserted.parent.clockingEdgeKey)
        XCTAssertNotNil(inserted.child.clockingEdgeKey)
        let copied = try XCTUnwrap(destination.current.fitFollowLinks.first)
        XCTAssertNotEqual(copied.source.bodyId, runner.id)
        XCTAssertNotEqual(copied.child.bodyId, fit.id)
        let copiedFit = try XCTUnwrap(destination.current.assembledBody(copied.child))
        XCTAssertEqual(simd_distance(copiedFit.scene.properties.minimum, end.scene.properties.minimum), 0, accuracy: 1e-7)
    }

    @MainActor func testNativeFittedCommandPreviewsAndEditsNamedClearance() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        try await setParameters([try parameter("fit_gap", 2)], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.selectBody(stock.id)
        XCTAssertEqual(CommandSearch.Command.matching("Build Fitted Part", in: document).first, .modeling(.fittedPart))
        document.beginCommand(.fittedPart)
        let draft = try XCTUnwrap(document.command)
        XCTAssertEqual(draft.target, stock.version)
        let clearance = try XCTUnwrap(document.numericInput(.fitClearance, for: draft))
        await document.previewCommand {
            $0.fittedPartKind = .sleeve
            clearance.setText("fit_gap", in: &$0)
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let proposed = try document.firstPreviewBody()
        XCTAssertEqual(proposed.scene.properties.volume, 1512, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, original)
        await document.previewCommand { clearance.setText("100000 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNotNil(document.error)
        XCTAssertEqual(try document.firstPreviewBody().version, proposed.version)
        document.cancelCommand()
        XCTAssertEqual(document.part.package.manifest, original)

        document.selectBody(stock.id)
        document.beginCommand(.fittedPart)
        await document.applyCommand { clearance.setText("fit_gap", in: &$0) }
        let body = try XCTUnwrap(document.part.bodies.first { $0.id != stock.id })
        document.editFeature(body.version.featureId)
        XCTAssertEqual(document.command?.kind, .fittedPart)
        XCTAssertTrue(document.command?.fittedPartFollowsSource == true)
        document.setFittedPartFollowsSource(false)
        await document.applyCommand { _ in }
        XCTAssertEqual(document.part.active[body.id], body.version)
        XCTAssertTrue(document.part.fitFollowLinks.isEmpty)
        document.undo()
        XCTAssertEqual(document.part.fitFollowLinks.count, 1)
        document.redo()
        XCTAssertTrue(document.part.fitFollowLinks.isEmpty)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Fitted Enclosure.maccad", geometry: geometry)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active[body.id], body.version)
        XCTAssertEqual(try XCTUnwrap(reopened.part.versions[body.version]).scene.properties.volume, 2520, accuracy: 1e-7)
        XCTAssertTrue(reopened.part.fitFollowLinks.isEmpty)
    }

    @MainActor func testHoleOnFittedEnclosureSurvivesAnInsertedSourceEditAndReuse() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let fit = try await add(.fittedPart(.init(kind: .enclosure, clearance: 2, thickness: 2)),
                                inputs: [.target(stock.version)], to: history)
        let enclosure = try bodyFor(fit.id, in: history)
        let key = try await enclosure.planarFace(normal: SIMD3(0, 0, 1), offset: -2, geometry: geometry)
        let floor = try await geometry.frame(of: key, on: enclosure.scene.solid)
        let delta = SIMD3<Double>(10, 5, -2) - floor.origin
        let hole = try HoleParameters(frame: floor, center: Point2(simd_dot(delta, floor.xDirection), simd_dot(delta, floor.yDirection)),
                                      diameter: 3, depth: .throughAll)
        let drill = try await add(.hole(hole), inputs: [.target(enclosure.version), .face(enclosure.version, key)], to: history)
        let drilled = try bodyFor(drill.id, in: history)
        XCTAssertEqual(drilled.scene.properties.volume, 2520 - 4.5 * .pi, accuracy: 1e-6)

        let sourceChange = Feature(.bodyScale(try .init(factor: 1.25)), inputs: [.target(stock.version)])
        do {
            var invalid = history.current.package
            invalid.manifest.features.append(sourceChange)
            _ = try await history.prepare(invalid, editing: sourceChange.id)
            XCTFail("A source material change needs to precede the fitted part.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Insert this source edit before"), error.localizedDescription)
        }
        let proposal = try await history.prepareInsertion(sourceChange, before: fit.id, continuingBody: true)
        XCTAssertTrue(proposal.downstreamProblems.isEmpty)
        try history.commit(proposal)
        XCTAssertEqual(history.current.fitFollowLinks.first?.source, BodyVersion(stock.id, sourceChange.id))
        XCTAssertEqual(history.current.active[enclosure.id], drilled.version)
        XCTAssertEqual(history.current.states[drill.id], .valid)
        let newVolume = try XCTUnwrap(history.current.versions[drilled.version]).scene.properties.volume
        XCTAssertGreaterThan(newVolume, drilled.scene.properties.volume)

        let destination = makeHistory()
        try destination.commit(await destination.prepareNativeInsertion(history.current, selection: .all))
        let copiedDrill = try XCTUnwrap(destination.current.package.manifest.features.last)
        let copied = try bodyFor(copiedDrill.id, in: destination)
        XCTAssertEqual(copied.scene.properties.volume, newVolume, accuracy: 1e-6)
        XCTAssertNotEqual(copied.id, enclosure.id)
    }

    private func verify(_ body: EvaluatedBody, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>) {
        let properties = body.scene.properties
        XCTAssertEqual(properties.volume, volume, accuracy: 1e-7)
        XCTAssertEqual(properties.solidCount, 1)
        XCTAssertEqual(simd_distance(properties.minimum, minimum), 0, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(properties.maximum, maximum), 0, accuracy: 1e-7)
    }

    private func parameter(_ name: String, _ value: Int) throws -> DocumentParameter {
        DocumentParameter(name: name, kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
    }

    private func binding(_ field: ModelInputError.Field, _ name: String) throws -> FeatureExpression {
        FeatureExpression(field: field, formula: try ParameterFormula(name, unit: .mm))
    }

    @MainActor private func anchor(_ body: EvaluatedBody, normal: SIMD3<Double>) async throws -> AssemblyJoint.Anchor {
        let reference = try await body.planarFace(normal: normal, geometry: geometry)
        return try AssemblyJoint.Anchor(bodyID: body.id, faceKey: reference)
    }
}
