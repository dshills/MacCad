import AppKit
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class NativeComponentTests: XCTestCase {
    // MOD-64. A shared world pivot must survive an owner's rotated coordinate system.
    @MainActor func testGroupMoveAcrossRootAndRotatedComponent() async throws {
        let fixture = try await componentPlacementFixture(), history = fixture.history
        let placement = ComponentPlacement(translation: .init(40, 10, 3), rotation: .init(0, 0, .pi / 2))
        try history.commit(await history.prepareComponentPlacement(fixture.component, placement: placement))
        let before = history.current
        let targets = [fixture.bracket.version, fixture.neighbor.version]
        let move = RigidTransform(rotation: .init(0, 0, .pi / 2), translation: .init(7, -3, 2),
                                  pivot: .custom(.init(10, 20, 0)))
        let candidate = try await history.prepareBodyGroupMove(targets, transform: move)
        XCTAssertEqual(history.current.active, before.active)
        func verify(_ part: PartEvaluation) throws {
            XCTAssertEqual(part.package.manifest.features.suffix(2).map(\.componentID), [fixture.component, nil])
            guard case .transform(let local)? = part.package.manifest.features.suffix(2).first?.parameters,
                  case .custom(let pivot)? = local.pivot else { return XCTFail("The editable pivot was lost") }
            XCTAssertLessThan(simd_distance(pivot, .init(10, 30, -3)), 1e-9)
            XCTAssertLessThan(simd_distance(local.translation, .init(-3, -7, 2)), 1e-9)
            func moved(_ body: EvaluatedBody) throws -> EvaluatedBody {
                let version = try XCTUnwrap(part.active[body.id])
                return try XCTUnwrap(part.assembledBody(version))
            }
            check(try moved(fixture.bracket), volume: 800, minimum: .init(4, 35, 5), maximum: .init(24, 45, 9))
            check(try moved(fixture.neighbor), volume: 576, minimum: .init(13, 50, 2), maximum: .init(21, 62, 8))
        }
        try verify(candidate.result)
        try history.commit(candidate)
        history.undo()
        XCTAssertEqual(history.current.active, before.active)
        history.redo()
        try verify(history.current)
        try verify(await roundTrip(history))
    }

    @MainActor func testNestedPlanKeepsBranchLocalAndBrowserMatchesUndo() async throws {
        let fixture = try await componentPlacementFixture()
        let doc = try await openDocument(copyOf: fixture.history.current.package)
        defer { doc.cancelOperations() }
        let mcp = MacCadMCP(application: Application()), original = doc.part.package.manifest
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_create_component", "as": "base", "arguments": ["name": "Gantry"]],
            ["command": "maccad_create_component", "as": "slide", "arguments": ["name": "Carriage"]],
            ["command": "maccad_nest_component", "arguments": ["componentID": "$slide", "parentID": "$base"]],
            ["command": "maccad_nest_component", "arguments": ["componentID": fixture.component.description, "parentID": "$slide"]],
            ["command": "maccad_place_component", "arguments": ["componentID": "$base", "translationMM": [40, 10, 3], "rotationDegrees": [0, 0, 90]]],
            ["command": "maccad_place_component", "arguments": ["componentID": "$slide", "space": "parent", "translationMM": [5, 0, 0]]]
        ]
        let plan = try MacCadModelingPlan(label: "Assemble nested slide", objects: steps)
        try mcp.beginPlan(plan, in: doc, revision: original.revision)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(doc.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "No hierarchy preview") }
        XCTAssertEqual(doc.part.package.manifest, original)
        try doc.applyModelingPlan(id: ready.id)
        XCTAssertEqual(doc.componentRows.map(\.name), ["Root", "Gantry", "Carriage", "Bracket"])
        XCTAssertEqual(doc.componentRows.map(\.depth), [0, 0, 1, 2])
        let base = try XCTUnwrap(doc.componentRows[1].id)
        let bracket = try XCTUnwrap(doc.part.assembledBody(fixture.bracket.version))
        check(bracket, volume: 800, minimum: SIMD3(28, 18, 3), maximum: SIMD3(38, 38, 7))
        // XCHG-04. Preserve ancestors even when exporting only the leaf body.
        func activeMatches() -> Set<CADID> {
            doc.navigatorBodies(filter:.init(""),activeComponentOnly:true,byAssembly:false).matches
        }
        doc.activateComponent(fixture.component)
        XCTAssertEqual(activeMatches(),[fixture.bracket.id])
        doc.activateComponent(nil)
        XCTAssertEqual(activeMatches(),[fixture.neighbor.id])
        let beforePick = doc.exportScope()
        let product = try XCTUnwrap(beforePick.bodies.first { $0.id == fixture.bracket.id })
        let path = ["Root", "Gantry", "Carriage", "Bracket"]
        XCTAssertEqual(product.stepGroups.map(\.name), path)
        let url = try temporaryFolder().appendingPathComponent("Nested.step")
        try await doc.geometry.writeVerifiedSTEPExchange([product.assemblyItem],to:url)
        let read = try await doc.geometry.importSTEP(url)
        XCTAssertEqual(read.solids.first?.instanceNames, path + [product.item.name])
        doc.selectBody(fixture.neighbor.id)
        XCTAssertEqual(doc.exportScope().initialSelection,[fixture.neighbor.id])
        doc.isolateBodies([fixture.bracket.id])
        XCTAssertEqual(doc.exportScope().isolatedBodyIDs,[fixture.bracket.id])
        XCTAssertTrue(beforePick.isolatedBodyIDs.isEmpty)
        doc.exitBodyIsolation()
        let rows = try XCTUnwrap(mcp.componentList(in: doc.part)["components"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows[1]["depth"] as? Int, 2)
        XCTAssertEqual(rows[3]["parentID"] as? String, base.description)
        doc.setComponentVisible(false, for: base)
        XCTAssertEqual(doc.visibleGeometry.map(\.id), [fixture.neighbor.id])
        doc.isolateComponent(base)
        XCTAssertEqual(doc.visibleGeometry.map(\.id), [fixture.bracket.id])
        // HIST-15. Hiding the only populated descendant must exit
        // isolation and restore the remaining project, not an empty view.
        doc.setComponentVisible(false, for: fixture.component)
        XCTAssertFalse(doc.showsBodyIsolation)
        XCTAssertFalse(doc.canIsolateComponent(base))
        XCTAssertEqual(doc.visibleGeometry.map(\.id), [fixture.neighbor.id])
        doc.isolateComponent(fixture.component)
        XCTAssertTrue(doc.showsBodyIsolation)
        XCTAssertEqual(doc.visibleGeometry.map(\.id), [fixture.bracket.id])
        doc.setComponentVisible(false, for: base)
        XCTAssertFalse(doc.showsBodyIsolation)
        XCTAssertEqual(doc.visibleGeometry.map(\.id), [fixture.neighbor.id])
        doc.showAllComponents()
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.components, original.components)
        XCTAssertEqual(doc.exportScope().bodies.first { $0.id == fixture.bracket.id }?.stepGroups.map(\.name), ["Root","Bracket"])
        XCTAssertEqual(Set(doc.visibleGeometry.map(\.id)),[fixture.bracket.id,fixture.neighbor.id])
    }

    @MainActor func testRigidBranchFollowsMateAndUnlocksWithoutLosingComponentIdentities() async throws {
        let fixture = try await componentPlacementFixture(), service = geometry
        let history = fixture.history
        let (candidate, spacer) = try await history.prepareCreateComponent(name: "Spacer")
        try history.commit(candidate)
        var sketch = try Feature.rectSketch(Point2(8, 4), Point2(12, 8), name: "Spacer profile")
        sketch.componentID = spacer
        var solid = Feature.extrude(sketch.id, distance: 7)
        solid.componentID = spacer
        try await append([sketch, solid], to: history)
        let follower = try bodyFor(solid.id, in: history)
        try history.commit(await history.prepareComponentHierarchy(spacer, parentID: fixture.component, mode: .flexible))
        try history.commit(await history.prepareComponentHierarchy(fixture.component, parentID: nil, mode: .rigid))
        XCTAssertNotNil(history.componentPlacementIssue(spacer))
        let locked = history.current.package.manifest
        do {
            _ = try await history.prepareComponentHierarchy(fixture.component, parentID: spacer, mode: .rigid)
            XCTFail("Parent cycle accepted")
        } catch { XCTAssertEqual(history.current.package.manifest, locked) }
        let top = try await fixture.neighbor.planarFace(normal: .init(0, 0, 1), geometry: service)
        let bottom = try await fixture.bracket.planarFace(normal: .init(0, 0, -1), geometry: service)
        let parent = try await AssemblyJoint.Anchor(bodyID: fixture.neighbor.id, faceKey: top).capturingClocking(for: fixture.neighbor, using: service)
        let child = try await AssemblyJoint.Anchor(bodyID: fixture.bracket.id, faceKey: bottom).capturingClocking(for: fixture.bracket, using: service)
        let slide = try AssemblyJoint(name: "Travel", kind: .slider, parent: parent, child: child, position: 8, maximum: 10)
        try history.commit(await history.prepareAssemblyJoints([slide]))
        let reopened = try await roundTrip(history)
        XCTAssertEqual(reopened.package.manifest.components, locked.components)
        XCTAssertEqual(AssemblyJoint.movingBodies(from: fixture.bracket.id, with: [slide], in: reopened), [fixture.bracket.id, follower.id])
        let posed = try XCTUnwrap(reopened.assembledBody(follower.version))
        XCTAssertEqual(posed.scene.properties.minimum.z, 14, accuracy: 1e-6)
        try history.commit(await history.prepareComponentHierarchy(fixture.component, parentID: nil, mode: .flexible))
        XCTAssertNil(history.componentPlacementIssue(spacer))
        XCTAssertEqual(history.current.assembledBody(follower.version)?.scene.properties.minimum.z ?? -1, 0, accuracy: 1e-6)
        XCTAssertEqual(history.current.active, reopened.active)
    }

    @MainActor func testLibraryBranchCopiesAreIndependentAndPreserveRelativePlacement() async throws {
        let fixture = try await componentPlacementFixture(), source = fixture.history, target = makeHistory()
        let (candidate, slide) = try await source.prepareCreateComponent(name: "Slide")
        try source.commit(candidate)
        try source.commit(await source.prepareComponentHierarchy(fixture.component, parentID: slide, mode: .flexible))
        try source.commit(await source.prepareComponentPlacement(fixture.component, placement: .init(translation: .init(3, 2, 7))))
        let saved = try await source.captureLibraryComponent(slide)
        for origin in [0.0, 100.0] {
            try target.commit(await target.prepareNativeInsertion(saved.part, selection: .component(saved.componentID),
                                                                   libraryOrigin: .init(origin, 0, 0)))
        }
        let m = target.current.package.manifest, tree = m.componentHierarchy
        let slides = tree.ordered.filter { $0.depth == 0 }
        XCTAssertEqual(slides.count, 2)
        let first = try XCTUnwrap(tree.children[slides[0].component.id]?.first)
        let second = try XCTUnwrap(tree.children[slides[1].component.id]?.first)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(tree.localPlacement(first), tree.localPlacement(second))
        try target.commit(await target.prepareComponentPlacement(slides[0].component.id, placement: .init(translation: .init(0, 10, 0))))
        let moved = target.current.package.manifest
        XCTAssertEqual(moved.componentPlacement(first).translation, .init(3, 12, 7))
        XCTAssertEqual(moved.componentPlacement(second).translation, .init(103, 2, 7))
        XCTAssertEqual(target.current.active.count, 2)
    }

    @MainActor func testMCPFaceAlignmentUsesTheStagedPoseAndAppliesInOneUndo() async throws {
        let fixture = try await componentPlacementFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        func cap(_ body: EvaluatedBody, _ end: String, as alias: String) -> MacCadMCP.Object {
            ["command": "maccad_get_topology", "as": alias, "arguments": [
                "body": body.id.description, "kind": "face", "filter": ["extrusionCap": end], "expectedCount": 1]]
        }
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_place_component", "as": "bracket", "arguments": [
                "componentID": fixture.component.description, "translationMM": [36, 13, 20]]],
            cap(fixture.bracket, "start", as: "bottom"),
            cap(fixture.neighbor, "end", as: "top"),
            ["command": "maccad_align_component", "arguments": [
                "componentID": "$bracket", "kind": "face", "gapMM": 2.5,
                "source": "$bottom.items.0.selector", "destination": "$top.items.0.selector"]]
        ]
        let plan = try MacCadModelingPlan(label: "Seat bracket above stock", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(document.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Alignment did not finish") }
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.proposed)
        let moved = try XCTUnwrap(document.visibleGeometry.first { $0.id == fixture.bracket.id })
        check(moved, volume: 800, minimum: SIMD3(39, 15, 8.5), maximum: SIMD3(59, 25, 12.5))
        let fixed = try XCTUnwrap(document.visibleGeometry.first { $0.id == fixture.neighbor.id })
        check(fixed, volume: 576, minimum: SIMD3(43, 16, 0), maximum: SIMD3(55, 24, 6))
        try document.applyModelingPlan(id: ready.id)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.components, baseline.components)
        await assertDiscardRecovery(document)
    }

    @MainActor func testMCPComponentPreviewKeepsLocalCoordinatesAndNeighborFixed() async throws {
        let fixture = try await componentPlacementFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_list_components", "as": "before", "arguments": MacCadMCP.Object()],
            ["command": "maccad_place_component", "as": "moved", "arguments": [
                "componentID": "$before.components.1.id", "translationMM": [40, 10, 3]]],
            ["command": "maccad_place_component", "arguments": [
                "componentID": "$moved", "rotationDegrees": [0, 0, 90]]]
        ]
        let plan = try MacCadModelingPlan(label: "Reposition bracket", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(document.modelingPlan)
        XCTAssertEqual(ready.phase, .ready, ready.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.proposed)
        let bracket = try XCTUnwrap(document.visibleGeometry.first { $0.id == fixture.bracket.id })
        check(bracket, volume: 800, minimum: SIMD3(28, 13, 3), maximum: SIMD3(38, 33, 7))
        let neighbor = try XCTUnwrap(document.visibleGeometry.first { $0.id == fixture.neighbor.id })
        check(neighbor, volume: 576, minimum: SIMD3(43, 16, 0), maximum: SIMD3(55, 24, 6))
        try document.applyModelingPlan(id: ready.id)
        let local = try XCTUnwrap(document.part.versions[fixture.bracket.version])
        check(local, volume: 800, minimum: SIMD3(3, 2, 0), maximum: SIMD3(23, 12, 4))
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.components, baseline.components)
        await assertDiscardRecovery(document)
    }

    @MainActor func testComponentModelingScopesProfilesAndTargetsAndReopensWithSameOwnership() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        XCTAssertEqual(document.componentRows.map(\.name), ["Root"])
        document.commandSearch = true
        XCTAssertEqual(CommandSearch.Command.search("Add Component", in: document).defaultCommand, .addComponent)
        CommandSearch.Command.addComponent.run(in: document)
        XCTAssertFalse(document.commandSearch); XCTAssertTrue(document.takeComponentCreationRequest())
        XCTAssertFalse(document.takeComponentCreationRequest())

        let bracketID = try await createComponent("Bracket", in: document)
        let bracketSketch = try await draw(.rectangle, from: .zero, to: Point2(20, 10), in: document)
        let bracket = try await extrude(bracketSketch, distance: 10, in: document)
        XCTAssertEqual(document.componentOwner(ofFeature: bracketSketch), bracketID)
        XCTAssertEqual(document.componentOwner(ofFeature: bracket.version.featureId), bracketID)
        XCTAssertEqual(document.componentOwner(ofBody: bracket.id), bracketID)
        check(bracket, volume: 2_000, minimum: .zero, maximum: SIMD3(20, 10, 10))

        let coverID = try await createComponent("Cover", in: document)
        XCTAssertNotEqual(coverID, bracketID); XCTAssertNil(document.selectedFeature)
        XCTAssertFalse(document.canBegin(.extrude))
        let coverSketch = try await draw(.rectangle, from: Point2(32, 0), to: Point2(42, 10), in: document)
        let cover = try await extrude(coverSketch, distance: 10, in: document)
        XCTAssertEqual(document.componentOwner(ofFeature: coverSketch), coverID)
        XCTAssertEqual(document.componentOwner(ofFeature: cover.version.featureId), coverID)
        XCTAssertEqual(document.componentOwner(ofBody: cover.id), coverID)
        check(cover, volume: 1_000, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 10))

        document.activateComponent(bracketID)
        XCTAssertEqual(document.activeComponentID, bracketID); XCTAssertNil(document.selectedFeature)
        let boreSketch = try await draw(.circle, from: Point2(10, 5), to: Point2(12, 5), in: document)
        await document.beginCommandAndWait(.cut)
        let cut = try XCTUnwrap(document.command)
        XCTAssertEqual(cut.profile, boreSketch)
        XCTAssertEqual(document.commandBodies(for: cut).map(\.id), [bracket.id])
        document.setCommandProfile(coverSketch)
        document.setCommandBody(cover.version, for: .target)
        XCTAssertEqual(document.command?.profile, boreSketch)
        XCTAssertNotEqual(document.command?.target, cover.version)
        document.setCommandBody(bracket.version, for: .target)
        await document.applyCommand { $0.amount = "10 mm" }
        XCTAssertEqual(document.part.active[bracket.id]?.featureId, cut.id)
        XCTAssertEqual(document.part.active[cover.id], cover.version)
        XCTAssertEqual(document.componentOwner(ofFeature: boreSketch), bracketID)
        XCTAssertEqual(document.componentOwner(ofFeature: cut.id), bracketID)
        XCTAssertEqual(document.componentOwner(ofBody: bracket.id), bracketID)
        let bracketVolume = 2_000 - 40 * Double.pi
        check(try currentBody(bracket.id, in: document), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))

        document.selectFeature(cover.version.featureId)
        XCTAssertEqual(document.activeComponentID, coverID)
        document.editSelected()
        await document.applyCommand { $0.amount = "12 mm" }
        check(try currentBody(cover.id, in: document), volume: 1_200, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 12))
        check(try currentBody(bracket.id, in: document), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))

        let manifest = document.part.package.manifest
        XCTAssertEqual(manifest.components.map(\.name), ["Root", "Bracket", "Cover"])
        let reopened = try await saveAndReopenDocument(document).document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.components, manifest.components)
        XCTAssertEqual(reopened.part.active, document.part.active)
        XCTAssertEqual(reopened.componentOwner(ofFeature: bracketSketch), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: cut.id), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: coverSketch), coverID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: cover.version.featureId), coverID)
        XCTAssertEqual(reopened.componentOwner(ofBody: bracket.id), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofBody: cover.id), coverID)
        check(try currentBody(bracket.id, in: reopened), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))
        check(try currentBody(cover.id, in: reopened), volume: 1_200, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 12))

        reopened.activateComponent(bracketID)
        try await captureIfRequested(reopened)
        reopened.selectBody(bracket.id)
        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [bracket.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let stlURL = try temporaryFolder().appendingPathComponent("Bracket.stl")
        let operation = try XCTUnwrap(reopened.exportSelection(job, to: stlURL), reopened.error ?? "")
        await operation.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: stlURL)
        XCTAssertFalse(mesh.facets.isEmpty)
        XCTAssertEqual(mesh.signedVolume, bracketVolume, accuracy: bracketVolume * 0.001)
        assertDistance(mesh.bounds.minimum, .zero)
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(20, 10, 10))
    }

    @MainActor func testComponentCreationAndRenameUndoPreserveLegacyRootBodiesAndStableIDs() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(8, 6), thickness: 5)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        XCTAssertTrue(document.part.package.manifest.components.isEmpty); XCTAssertNil(document.activeComponentID)
        let assembly = try await createComponent("Insert", in: document)
        let added = document.part.package.manifest.components, root = try XCTUnwrap(added.first)
        XCTAssertEqual(added.map(\.name), ["Root", "Insert"]); XCTAssertNotEqual(root.id, assembly)
        XCTAssertNil(document.componentOwner(ofFeature: extrusion.id))
        XCTAssertNil(document.componentOwner(ofBody: stock.id))
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        document.undo()
        XCTAssertTrue(document.part.package.manifest.components.isEmpty); XCTAssertNil(document.activeComponentID)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.components, added)
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        let rename = try XCTUnwrap(document.renameComponent(assembly, to: "Mounting Insert"))
        await rename.value
        XCTAssertNil(document.error); XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Mounting Insert"])
        XCTAssertEqual(document.part.package.manifest.components.map(\.id), added.map(\.id))
        document.undo()
        XCTAssertEqual(document.part.package.manifest.components, added)
        document.redo()
        XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Mounting Insert"])
        XCTAssertEqual(document.part.package.manifest.components.map(\.id), added.map(\.id))
        document.activateComponent(nil)
        XCTAssertNil(document.activeComponentID)
        check(try currentBody(stock.id, in: document), volume: 240, minimum: .zero, maximum: SIMD3(8, 6, 5))
    }

    @MainActor func testModernManifestRejectsForeignModelInputsAndAllowsExplicitLinkedInstances() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let (candidate, componentID) = try await history.prepareCreateComponent(name: "Bracket")
        try history.commit(candidate)
        var sketch = try Feature.rectSketch(Point2(3, 3), Point2(8, 6))
        sketch.componentID = componentID
        try await append(sketch, to: history)
        let rootProfile = try XCTUnwrap(extrusion.inputs.first?.producer)
        let top = try await stock.topFace(at: 5, geometry: geometry), valid = history.current.package.manifest
        try valid.validate()

        var explicitRoot = valid
        let rootID = try XCTUnwrap(explicitRoot.components.first?.id)
        let stockIndex = try XCTUnwrap(explicitRoot.features.firstIndex { $0.id == extrusion.id })
        explicitRoot.features[stockIndex].componentID = rootID
        try explicitRoot.validate()
        XCTAssertNil(explicitRoot.componentOwner(ofFeature: extrusion.id))
        XCTAssertNil(explicitRoot.componentOwner(ofBody: stock.id))

        func assertRejected(_ draft: PartManifest, _ input: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertThrowsError(try draft.validate(), input, file: file, line: line) {
                XCTAssertTrue($0.localizedDescription.localizedCaseInsensitiveContains("component"),
                              $0.localizedDescription, file: file, line: line)
            }
            let bytes = try JSONEncoder().encode(draft)
            XCTAssertThrowsError(try JSONDecoder().decode(PartManifest.self, from: bytes), input, file: file, line: line)
        }

        var unknown = valid
        let index = try XCTUnwrap(unknown.features.firstIndex { $0.id == sketch.id })
        unknown.features[index].componentID = CADID()
        try assertRejected(unknown, "Unknown component identity")

        let forbidden: [(String, Feature)] = [
            ("Foreign sketch profile", .extrude(rootProfile, distance: 3)),
            ("Foreign cut target", .extrude(sketch.id, distance: 3, mode: .cut, extraInputs: [.target(stock.version)])),
            ("Foreign termination face", .extrude(sketch.id, distance: 5, extent: .toFace, extraInputs: [.face(stock.version, top.key)])),
            ("Component identity substituted for sketch", .extrude(componentID, distance: 3)),
            ("Component identity substituted for body", .extrude(sketch.id, distance: 3, mode: .cut,
                                                                  extraInputs: [.target(BodyVersion(componentID, extrusion.id))])),
            ("Component identity substituted for producer", .extrude(sketch.id, distance: 3, mode: .cut,
                                                                      extraInputs: [.target(BodyVersion(stock.id, componentID))]))
        ]
        for (input, feature) in forbidden {
            var forged = feature
            forged.componentID = componentID
            var draft = valid
            draft.features.append(forged)
            try assertRejected(draft, input)
        }

        var instance = Feature(.bodyInstance(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(stock.version)])
        instance.componentID = componentID
        try await append(instance, to: history)
        let copy = try bodyFor(instance.id, in: history), linked = history.current.package.manifest
        XCTAssertEqual(linked.componentOwner(ofFeature: instance.id), componentID)
        XCTAssertEqual(linked.componentOwner(ofBody: copy.id), componentID)
        XCTAssertNil(linked.componentOwner(ofBody: stock.id))
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        check(copy, volume: 1_000, minimum: SIMD3(30, 0, 0), maximum: SIMD3(50, 10, 5))
        let decoded = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(linked))
        XCTAssertEqual(decoded, linked)
    }

    @MainActor func testNativePartInsertionRemapsNamedOwnersAndKeepsSelectedBodyCopiesInDestination() async throws {
        let (source, rootStock, _) = try await makeStockHistory(size: Point2(10, 6), thickness: 4)
        let (create, sourceComponent) = try await source.prepareCreateComponent(name: "Bracket")
        try source.commit(create)
        var instance = Feature(.bodyInstance(.init(translation: SIMD3(24, 0, 0))), inputs: [.target(rootStock.version)])
        instance.componentID = sourceComponent
        try await append(instance, to: source)
        let sourceCopy = try bodyFor(instance.id, in: source)

        let destination = makeHistory()
        let (existing, destinationComponent) = try await destination.prepareCreateComponent(name: "Bracket")
        try destination.commit(existing)
        let initial = destination.current.package.manifest
        do {
            _ = try await destination.prepareNativeInsertion(source.current, selection: .component(sourceComponent))
            XCTFail("The component's linked instance requires its source in Root.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("another component"))
            XCTAssertTrue(error.localizedDescription.contains("All Bodies"))
        }
        XCTAssertEqual(destination.current.package.manifest, initial)
        let insertion = try await destination.prepareNativeInsertion(source.current, selection: .all,
                                                                     componentID: destinationComponent)
        try destination.commit(insertion)
        let project = destination.current, manifest = project.package.manifest
        XCTAssertEqual(manifest.components.map(\.name), ["Root", "Bracket", "Bracket 2"])
        let insertedComponent = try XCTUnwrap(manifest.components.last?.id)
        XCTAssertNotEqual(insertedComponent, sourceComponent)
        XCTAssertNotEqual(insertedComponent, destinationComponent)
        let insertedCopy = try XCTUnwrap(project.bodies.first { manifest.componentOwner(ofBody: $0.id) == insertedComponent })
        XCTAssertNotEqual(insertedCopy.id, sourceCopy.id)
        let insertedRoot = try XCTUnwrap(project.bodies.first { manifest.componentOwner(ofBody: $0.id) == destinationComponent })
        XCTAssertNotEqual(insertedRoot.id, rootStock.id)
        let insertedInstance = try XCTUnwrap(manifest.features.first { $0.id == insertedCopy.version.featureId })
        XCTAssertEqual(insertedInstance.inputs, [.target(insertedRoot.version)])
        check(insertedCopy, volume: 240, minimum: SIMD3(24, 0, 0), maximum: SIMD3(34, 6, 4))

        let single = try await destination.prepareNativeInsertion(source.current, selection: .body(rootStock.id),
                                                                  componentID: destinationComponent)
        try destination.commit(single)
        let final = destination.current
        XCTAssertEqual(final.package.manifest.components, manifest.components)
        let newBody = try XCTUnwrap(final.bodies.first { project.active[$0.id] == nil })
        XCTAssertEqual(final.package.manifest.componentOwner(ofBody: newBody.id), destinationComponent)
        check(newBody, volume: 240, minimum: .zero, maximum: SIMD3(10, 6, 4))
    }

    @MainActor func testNamedComponentInsertionPreviewsPlacedSolidAndSpareSketch() async throws {
        let (source, _, _) = try await makeStockHistory(size: Point2(8, 8), origin: Point2(-90, 0), thickness: 3)
        let (create, sourceID) = try await source.prepareCreateComponent(name: "Mounting Plate")
        try source.commit(create)
        let sourceDepth = DocumentParameter(name: "plate_depth", kind: .length, formula: try .init("6 mm", unit: .mm))
        try await setParameters([sourceDepth], in: source)
        var profile = try Feature.rectSketch(Point2(3, 2), Point2(21, 12), name: "Plate Outline")
        profile.componentID = sourceID
        var extrude = Feature.extrude(profile.id, distance: 6)
        extrude.componentID = sourceID
        extrude.expressions = [.init(field: .amount, formula: try ParameterFormula("plate_depth", unit: .mm))]
        var spare = try Feature.rectSketch(Point2(28, 4), Point2(48, 9), name: "Spare Outline")
        spare.componentID = sourceID
        try await append([profile, extrude, spare], to: source)
        let pose = ComponentPlacement(translation: SIMD3(55, 18, 4), rotation: SIMD3(0, 0, .pi / 2))
        try source.commit(await source.prepareComponentPlacement(sourceID, placement: pose))
        let original = source.current.package.manifest
        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Fixture Library.maccad")
        try await NativePackage.save(source.current.package, to: url)

        let (destination, _, _) = try await makeStockHistory(size: Point2(15, 9), origin: Point2(15, 34), thickness: 4)
        try destination.commit(await destination.prepareCreateComponent(name: "Mounting Plate").0)
        let destinationDepth = DocumentParameter(name: "plate_depth", kind: .length, formula: try .init("12 mm", unit: .mm))
        try await setParameters([destinationDepth], in: destination)
        let document = try await openDocument(copyOf: destination.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest, camera = document.camera
        func prepare(_ document: SceneDocument) async throws {
            await (try XCTUnwrap(document.beginNativeInsertion(from: url))).value
            document.setNativeInsertionSelection(.component(sourceID))
            await (try XCTUnwrap(document.previewNativeInsertion())).value
            XCTAssertTrue(document.canApplyNativeInsertion, document.error ?? "")
        }
        try await prepare(document)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.nativeInsertionPreviewBodies.count, 1)
        XCTAssertEqual(document.nativeInsertionPreviewSketchCount, 2)
        let body = try XCTUnwrap(document.nativeInsertionPreviewBodies.first)
        check(body, volume: 1080, minimum: SIMD3(43, 21, 4), maximum: SIMD3(53, 39, 10))
        let candidate = try XCTUnwrap(document.nativeInsertion?.candidate?.result)
        let copy = try XCTUnwrap(candidate.package.manifest.features.first { $0.name == spare.name })
        let displayed = document.viewportSketches.filter { $0.reference.profile == copy.id }
        XCTAssertEqual(displayed.count, 4)
        let points = displayed.flatMap(\.extentPoints), first = try XCTUnwrap(points.first)
        assertDistance(points.reduce(first, simd_min), SIMD3<Double>(46, 46, 4))
        assertDistance(points.reduce(first, simd_max), SIMD3<Double>(51, 66, 4))
        document.fitNativeInsertionPreview()
        document.applyNativeInsertion()
        XCTAssertEqual(document.camera, camera)
        let final = document.part.package.manifest, owner = try XCTUnwrap(final.components.last)
        XCTAssertEqual(owner.name, "Mounting Plate 2"); XCTAssertEqual(owner.placement, pose)
        XCTAssertNotEqual(owner.id, sourceID); XCTAssertEqual(final.componentOwner(ofFeature: copy.id), owner.id)
        XCTAssertEqual(try final.parameterValues()["plate_depth"]?.value, 12)
        let copiedExtrude = try XCTUnwrap(final.features.first { $0.id == body.version.featureId })
        let name = try XCTUnwrap(copiedExtrude.expressions.first?.formula.text)
        XCTAssertNotEqual(name, "plate_depth"); XCTAssertEqual(try final.parameterValues()[name]?.value, 6)
        document.undo()
        XCTAssertNil(document.part.sketches[copy.id])
        document.redo()
        let reopen = try await saveAndReopenDocument(document, named: "Copied Mounting Plate.maccad").document
        defer { reopen.cancelOperations() }
        XCTAssertNotNil(reopen.part.sketches[copy.id])
        check(try XCTUnwrap(reopen.part.assembledBody(body.version)), volume: 1080,
              minimum: SIMD3(43, 21, 4), maximum: SIMD3(53, 39, 10))
        let edited = makeHistory()
        edited.open(reopen.part)
        let newDepth = DocumentParameter(name: name, kind: .length, formula: try .init("8 mm", unit: .mm))
        try await setParameters([destinationDepth, newDepth], in: edited, checkDownstream: true)
        check(try XCTUnwrap(edited.current.assembledBody(body.version)), volume: 1440,
              minimum: SIMD3(43, 21, 4), maximum: SIMD3(53, 39, 12))
        XCTAssertEqual(try edited.current.package.manifest.parameterValues()["plate_depth"]?.value, 12)
        XCTAssertEqual(source.current.package.manifest, original)

        let screenshot = "MACCAD_COMPONENT_INSERTION_SCREENSHOT"
        if ProcessInfo.processInfo.environment[screenshot] != nil {
            let walkthrough = try await openDocument(copyOf: destination.current.package)
            defer { walkthrough.cancelOperations() }
            try await prepare(walkthrough)
            try await captureIfRequested(walkthrough, environmentKey: screenshot, includeSketches: true)
        }
    }

    @MainActor func testSketchOnlyReusableComponentFitsItsPreviewAndCopiesLegacyRoot() async throws {
        let source = makeHistory()
        let sketch = try Feature.rectSketch(Point2(30, 20), Point2(62, 36), name: "Spare Outline")
        try await append([sketch], to: source)
        let manifest = source.current.package.manifest
        XCTAssertTrue(manifest.components.isEmpty)
        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Reusable Sketch.maccad")
        try await NativePackage.save(source.current.package, to: url)
        let dest = try makeDocument()
        defer { dest.cancelOperations() }
        let initial = dest.part.package.manifest, camera = dest.camera

        await (try XCTUnwrap(dest.beginNativeInsertion(from: url))).value
        XCTAssertEqual(dest.nativeInsertion?.selection, .component(manifest.documentId))
        await (try XCTUnwrap(dest.previewNativeInsertion())).value
        XCTAssertTrue(dest.canApplyNativeInsertion, dest.error ?? "")
        XCTAssertEqual(dest.nativeInsertionPreviewSketchCount, 1)
        XCTAssertTrue(dest.nativeInsertionPreviewBodies.isEmpty); XCTAssertEqual(dest.viewportSketches.count, 4)
        XCTAssertTrue(dest.canFitNativeInsertionPreview)
        dest.fitNativeInsertionPreview()
        assertDistance(dest.camera.center, SIMD3<Double>(46, 28, 0))
        XCTAssertEqual(dest.part.package.manifest, initial)

        dest.setNativeInsertionSelection(.all)
        XCTAssertFalse(dest.canApplyNativeInsertion)
        await (try XCTUnwrap(dest.previewNativeInsertion())).value
        XCTAssertTrue(dest.canApplyNativeInsertion, dest.error ?? "")
        XCTAssertEqual(dest.nativeInsertionPreviewSketchCount, 1); XCTAssertTrue(dest.canFitNativeInsertionPreview)
        dest.cancelNativeInsertion()
        XCTAssertEqual(dest.camera, camera); XCTAssertEqual(dest.part.package.manifest, initial)

        await (try XCTUnwrap(dest.beginNativeInsertion(from: url))).value
        await (try XCTUnwrap(dest.previewNativeInsertion())).value
        dest.applyNativeInsertion()
        let copy = try XCTUnwrap(dest.part.package.manifest.features.first)
        let owner = try XCTUnwrap(dest.componentOwner(ofFeature: copy.id))
        XCTAssertEqual(dest.part.package.manifest.features.count, 1); XCTAssertEqual(dest.part.sketches.count, 1)
        XCTAssertEqual(copy.name, sketch.name); XCTAssertNotEqual(copy.id, sketch.id)
        XCTAssertNotEqual(owner, manifest.documentId); XCTAssertTrue(dest.part.assembledBodies.isEmpty)
        dest.undo()
        XCTAssertTrue(dest.part.sketches.isEmpty); XCTAssertFalse(dest.canUndo)
        dest.redo()
        XCTAssertNotNil(dest.part.sketches[copy.id])
    }

    @MainActor func testNamedLibraryComponentPlacesBodiesAndUnusedSketchFromItsAuthoredOrigin() async throws {
        let fixture = try await componentPlacementFixture()
        var spare = try Feature.rectSketch(Point2(28, 3), Point2(35, 8), name: "Spare Guide")
        spare.componentID = fixture.component
        try await append(spare, to: fixture.history)
        let saved = ComponentPlacement(translation: SIMD3(36, 14, 6), rotation: SIMD3(0, 0, .pi / 2))
        try fixture.history.commit(await fixture.history.prepareComponentPlacement(fixture.component, placement: saved))
        let source = try await openDocument(copyOf: fixture.history.current.package)
        defer { source.cancelOperations() }
        source.activateComponent(fixture.component)
        let sourceManifest = source.part.package.manifest
        let capture = try await source.captureLibraryComponent(fixture.component)
        let id = try XCTUnwrap(capture.componentID)
        XCTAssertEqual(capture.package.manifest.componentPlacement(id), saved)
        XCTAssertEqual(capture.package.manifest.bodies.count, 1); XCTAssertNotNil(capture.thumbnail)
        let store = ComponentLibraryStore(root: try temporaryFolder(), geometry: geometry)
        let entry = try await store.add(name: "Bracket", package: capture.package, thumbnail: capture.thumbnail, componentID: id)

        let (destination, existing, _) = try await makeStockHistory(size: Point2(12, 8), origin: Point2(21, 25), thickness: 4)
        let document = try await openDocument(copyOf: destination.current.package)
        defer { document.cancelOperations() }
        let before = document.part.package.manifest, camera = document.camera
        func prepare(_ document: SceneDocument, at point: SIMD3<Double>) async throws -> EvaluatedBody {
            await (try XCTUnwrap(document.beginLibraryInsertion(entry, at: point))).value
            XCTAssertTrue(document.canApplyNativeInsertion, document.error ?? "")
            return try XCTUnwrap(document.nativeInsertionPreviewBodies.first)
        }
        let atOrigin = try await prepare(document, at: .zero)
        check(atOrigin, volume: 800, minimum: SIMD3(-12, 3, 0), maximum: SIMD3(-2, 23, 4))
        document.fitNativeInsertionPreview()
        document.cancelNativeInsertion()
        XCTAssertEqual(document.part.package.manifest, before); XCTAssertEqual(document.camera, camera)

        let drop = SIMD3<Double>(65, 20, 0), body = try await prepare(document, at: drop)
        check(body, volume: 800, minimum: SIMD3(53, 23, 0), maximum: SIMD3(63, 43, 4))
        XCTAssertEqual(document.nativeInsertionPreviewSketchCount, 2)
        let result = try XCTUnwrap(document.nativeInsertion?.candidate?.result)
        XCTAssertEqual(result.package.manifest.features.count, before.features.count + 3)
        let copiedGuide = try XCTUnwrap(result.package.manifest.features.first { $0.name == spare.name })
        let guide = document.viewportSketches.filter { $0.reference.profile == copiedGuide.id }.flatMap(\.extentPoints)
        let first = try XCTUnwrap(guide.first)
        assertDistance(guide.reduce(first, simd_min), SIMD3<Double>(57, 48, 0))
        assertDistance(guide.reduce(first, simd_max), SIMD3<Double>(62, 55, 0))
        let screenshot = "MACCAD_LIBRARY_COMPONENT_SCREENSHOT"
        if ProcessInfo.processInfo.environment[screenshot] != nil {
            let walkthrough = try await openDocument(copyOf: destination.current.package)
            defer { walkthrough.cancelOperations() }
            _ = try await prepare(walkthrough, at: drop)
            try await captureIfRequested(walkthrough, environmentKey: screenshot, includeSketches: true)
        }

        document.applyNativeInsertion()
        let copied = try XCTUnwrap(document.part.package.manifest.components.last)
        XCTAssertEqual(copied.placement, ComponentPlacement(translation: drop, rotation: saved.rotation))
        XCTAssertNotEqual(copied.id, id)
        XCTAssertEqual(document.part.package.manifest.componentOwner(ofFeature: copiedGuide.id), copied.id)
        XCTAssertEqual(document.part.active[existing.id], existing.version)
        document.undo()
        XCTAssertNil(document.part.sketches[copiedGuide.id])
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Library Drop.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertNotNil(reopened.part.sketches[copiedGuide.id])
        check(try XCTUnwrap(reopened.part.assembledBody(body.version)), volume: 800,
              minimum: SIMD3(53, 23, 0), maximum: SIMD3(63, 43, 4))
        XCTAssertEqual(source.part.package.manifest, sourceManifest)
    }

    @MainActor func testSketchOnlyLibraryComponentPlacesItsAuthoredOriginAndPreservesRotation() async throws {
        let source = makeHistory()
        let (create, id) = try await source.prepareCreateComponent(name: "Laser Layout")
        try source.commit(create)
        var sketch = try Feature.rectSketch(Point2(3, 2), Point2(13, 7), name: "Cut Outline")
        sketch.componentID = id
        try await append(sketch, to: source)
        let saved = ComponentPlacement(translation: SIMD3(12, 9, 2), rotation: SIMD3(0, 0, .pi / 2))
        try await edit(source) { package in
            let index = try XCTUnwrap(package.manifest.components.firstIndex { $0.id == id })
            var components = package.manifest.components
            components[index].placement = saved
            package.manifest.components = components
        }
        let document = try await openDocument(copyOf: source.current.package)
        defer { document.cancelOperations() }
        document.activateComponent(id)
        XCTAssertEqual(document.libraryComponentCaptureChoice?.sketchCount, 1)
        XCTAssertEqual(document.libraryComponentCaptureChoice?.bodyCount, 0)
        XCTAssertEqual(CommandSearch.Command.matching("Save Component to Part Library", in: document).first, .saveComponentToLibrary)
        let captured = try await document.captureLibraryComponent(id), savedID = try XCTUnwrap(captured.componentID)
        XCTAssertNil(captured.thumbnail)
        let store = ComponentLibraryStore(root: try temporaryFolder(), geometry: geometry)
        let entry = try await store.add(name: "Laser Layout", package: captured.package, componentID: savedID)
        let target = try makeDocument()
        defer { target.cancelOperations() }
        let baseline = target.part.package.manifest, point = SIMD3<Double>(70, -15, 0)
        await (try XCTUnwrap(target.beginLibraryInsertion(entry, at: point))).value
        XCTAssertTrue(target.canApplyNativeInsertion, target.error ?? "")
        XCTAssertEqual(target.nativeInsertion?.selection, .component(savedID))
        XCTAssertEqual(target.nativeInsertionPreviewSketchCount, 1)
        XCTAssertTrue(target.nativeInsertionPreviewBodies.isEmpty); XCTAssertTrue(target.canFitNativeInsertionPreview)
        let points = target.viewportSketches.flatMap(\.extentPoints), first = try XCTUnwrap(points.first)
        assertDistance(points.reduce(first, simd_min), SIMD3<Double>(63, -12, 0))
        assertDistance(points.reduce(first, simd_max), SIMD3<Double>(68, -2, 0))
        XCTAssertEqual(target.part.package.manifest, baseline)
        target.applyNativeInsertion()
        let inserted = try XCTUnwrap(target.part.package.manifest.components.last)
        XCTAssertEqual(inserted.placement, ComponentPlacement(translation: point, rotation: saved.rotation))
        XCTAssertNotEqual(inserted.id, savedID); XCTAssertEqual(target.part.sketches.count, 1)
        target.undo()
        XCTAssertTrue(target.part.sketches.isEmpty); XCTAssertFalse(target.canUndo)
        target.redo()
        XCTAssertEqual(target.part.package.manifest.componentPlacement(inserted.id), inserted.placement)
    }

}

final class NativeComponentPartBTests: XCTestCase {
    @MainActor func testComponentVisibilityAndIsolationOnlyChangeViewportFraming() async throws {
        let (history, bracket, bracketExtrusion) = try await makeStockHistory(size: Point2(10, 8), thickness: 4)
        let (_, hiddenFeature) = try await makeStock(in: history, size: Point2(10, 8), origin: Point2(300, 0), thickness: 4)
        let hiddenBody = try bodyFor(hiddenFeature.id, in: history)
        let (create, coverID) = try await history.prepareCreateComponent(name: "Cover")
        try history.commit(create)
        try history.commit(await history.prepareRenameComponent(nil, name: "Bracket"))

        var coverProfile = try Feature.rectSketch(Point2(100, 0), Point2(120, 8))
        coverProfile.componentID = coverID
        var coverExtrusion = Feature.extrude(coverProfile.id, distance: 6)
        coverExtrusion.componentID = coverID
        var hiddenSketch = try Feature.rectSketch(Point2(100, 40), Point2(120, 48))
        hiddenSketch.componentID = coverID
        try await append([coverProfile, coverExtrusion, hiddenSketch], to: history)
        let cover = try bodyFor(coverExtrusion.id, in: history)
        let bracketProfile = try XCTUnwrap(bracketExtrusion.inputs.first?.producer)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.setBodyVisibility(false, for: [hiddenBody.id])
        document.toggleSketchVisibility(bracketProfile)
        await document.waitUntilIdle()
        document.toggleSketchVisibility(coverProfile.id)
        await document.waitUntilIdle()
        document.toggleSketchVisibility(hiddenSketch.id)
        await document.waitUntilIdle()
        let baseline = document.part.package.manifest

        func checkViewport(bodies: Set<CADID>, sketches: Set<CADID>, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), bodies, file: file, line: line)
            XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), sketches, file: file, line: line)
        }
        let storedBodies: Set<CADID> = [bracket.id, cover.id]
        let storedSketches: Set<CADID> = [bracketProfile, coverProfile.id]
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        document.setComponentVisible(false, for: coverID)
        XCTAssertFalse(document.componentIsVisible(coverID))
        checkViewport(bodies: [bracket.id], sketches: [bracketProfile])
        document.fit()
        assertDistance(document.camera.center, SIMD3<Double>(5, 4, 2))

        document.showAllComponents()
        XCTAssertTrue(document.componentIsVisible(coverID))
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        document.fit()
        assertDistance(document.camera.center, SIMD3<Double>(60, 4, 3))
        let projectCamera = document.camera

        document.selectBody(cover.id)
        XCTAssertFalse(document.showsComponentSelection)
        document.selectNavigatorComponent(coverID)
        XCTAssertNil(document.selectedBody); XCTAssertTrue(document.showsComponentSelection)
        document.zoomToActiveComponent()
        assertDistance(document.camera.center, SIMD3<Double>(110, 4, 3))
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        document.camera = projectCamera
        document.setComponentVisible(false, for: nil)
        XCTAssertFalse(document.componentIsVisible(nil)); XCTAssertTrue(document.canIsolateComponent(coverID))
        document.isolateComponent(coverID)
        XCTAssertFalse(document.canIsolateComponent(coverID))
        checkViewport(bodies: [cover.id], sketches: [coverProfile.id])
        assertDistance(document.camera.center, SIMD3<Double>(110, 4, 3))
        XCTAssertLessThan(document.camera.radius, projectCamera.radius)
        XCTAssertEqual(document.part.package.manifest, baseline)
        try await captureIfRequested(document, environmentKey: "MACCAD_COMPONENT_VISIBILITY_SCREENSHOT")

        document.chooseExport(.stl)
        let scope = try XCTUnwrap(document.exportRequest?.scope)
        XCTAssertEqual(Set(scope.visibleBodies.map(\.id)), storedBodies); XCTAssertTrue(scope.isolatedBodyIDs.isEmpty)
        document.exportRequest = nil

        document.showAllComponents()
        XCTAssertTrue(document.componentIsVisible(nil)); XCTAssertEqual(document.camera, projectCamera)
        checkViewport(bodies: storedBodies, sketches: storedSketches)

        document.setComponentVisible(false, for: nil)
        checkViewport(bodies: [cover.id], sketches: [coverProfile.id])
        let url = try temporaryFolder().appendingPathComponent("Component Visibility.maccad")
        await document.saveAndAssert(to: url)
        await document.openPart(url, replacing: true).value
        XCTAssertNil(document.error); XCTAssertNil(document.activeComponentID)
        XCTAssertTrue(document.componentIsVisible(nil)); XCTAssertTrue(document.componentIsVisible(coverID))
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        XCTAssertEqual(document.part.package.manifest.components, baseline.components)
    }

    @MainActor func testSketchOnlyComponentIsolationRestoresPriorHiddenRowsAndCamera() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 8), thickness: 4)
        let (layout, layoutID) = try await history.prepareCreateComponent(name: "Layout")
        try history.commit(layout)
        let (notes, notesID) = try await history.prepareCreateComponent(name: "Notes")
        try history.commit(notes)
        var drawing = try Feature.rectSketch(Point2(100, 30), Point2(120, 50))
        drawing.componentID = layoutID
        var annotation = try Feature.rectSketch(Point2(200, 0), Point2(220, 10))
        annotation.componentID = notesID
        try await append([drawing, annotation], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }

        document.setComponentVisible(false, for: nil)
        document.setComponentVisible(false, for: layoutID)
        XCTAssertFalse(document.componentIsVisible(layoutID))
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [annotation.id])
        document.fit()
        let priorCamera = document.camera
        XCTAssertTrue(document.canIsolateComponent(layoutID))
        document.isolateComponent(layoutID)
        XCTAssertTrue(document.componentIsVisible(layoutID)); XCTAssertFalse(document.componentIsVisible(nil))
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [drawing.id])
        assertDistance(document.camera.center, SIMD3<Double>(110, 40, 0))

        document.exitBodyIsolation()
        XCTAssertFalse(document.componentIsVisible(nil)); XCTAssertTrue(document.componentIsVisible(layoutID))
        XCTAssertTrue(document.visibleGeometry.isEmpty); XCTAssertEqual(document.camera, priorCamera)
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [drawing.id, annotation.id])
        document.showAllComponents()
        XCTAssertEqual(document.visibleGeometry.map(\.id), [stock.id])
    }

    // MOD-134. Isolation and temporary hiding do not change the document revision.
    @MainActor func testPhotoProjectionFollowsTemporaryVisibility() async throws {
        let fixture = try await componentPlacementFixture()
        let doc = try await openDocument(copyOf: fixture.history.current.package)
        defer { doc.cancelOperations() }
        let revision = doc.part.package.manifest.revision
        XCTAssertEqual(try PhotoVerification.meshes(doc, selection: nil).count, 2)
        doc.isolateBodies([fixture.bracket.id])
        let bracket = try PhotoVerification.meshes(doc, selection: [fixture.bracket.id])
        XCTAssertEqual(try PhotoVerification.meshes(doc, selection: nil).map(\.id), bracket.map(\.id))
        XCTAssertThrowsError(try PhotoVerification.meshes(doc, selection: [fixture.neighbor.id]))
        doc.exitBodyIsolation()
        doc.setComponentVisible(false, for: fixture.component)
        XCTAssertEqual(doc.photoBodies.map(\.id), [fixture.neighbor.id])
        XCTAssertThrowsError(try PhotoVerification.meshes(doc, selection: [fixture.bracket.id]))
        doc.showAllComponents()
        XCTAssertEqual(try PhotoVerification.meshes(doc, selection: nil).count, 2)
        XCTAssertEqual(doc.part.package.manifest.revision, revision)
    }

    @MainActor func testVisibleMassPropertiesFollowPlacementVisibilityAndIsolation() async throws {
        let fixture = try await componentPlacementFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        document.beginComponentPlacement(fixture.component)
        let draft = try XCTUnwrap(document.componentPlacementDraft)
        let placement = try XCTUnwrap(document.previewComponentPlacement(SIMD3(40, 10, 3), rotation: SIMD3(0, 0, .pi / 2),
                                                                        draftID: draft.id))
        await placement.value
        document.keepChange()
        let placed = document.part.package.manifest
        let bracket = SIMD3<Double>(33, 23, 5), neighbor = SIMD3<Double>(49, 20, 3)
        let combined = (bracket * 800 + neighbor * 576) / 1376
        func check(_ count: Int, volume: Double, area: Double, center: SIMD3<Double>,
                   file: StaticString = #filePath, line: UInt = #line) async throws {
            try await waitUntil {
                switch document.measurement { case .massProperties, .failed: true; default: false }
            }
            guard case .massProperties(let properties) = document.measurement else {
                return XCTFail("Mass measurement failed \(document.measurement)", file: file, line: line)
            }
            XCTAssertEqual(document.visibleMassBodyCount, count, file: file, line: line)
            XCTAssertEqual(properties.volume, volume, accuracy: 1e-7, file: file, line: line)
            XCTAssertEqual(properties.surfaceArea, area, accuracy: 1e-7, file: file, line: line)
            assertDistance(properties.centroid, center, file: file, line: line)
            assertDistance(try XCTUnwrap(document.viewportMassCentroid), center, file: file, line: line)
        }

        document.selectBody(fixture.neighbor.id)
        document.measureMassProperties()
        XCTAssertEqual(document.massPropertiesScope, .body)
        document.massDensityText = "2700"
        document.setMassPropertiesScope(.visible)
        try await check(2, volume: 1376, area: 1072, center: combined)
        document.selectBody(fixture.bracket.id)
        XCTAssertNotNil(document.viewportMassCentroid); XCTAssertEqual(document.part.package.manifest, placed)
        document.undo() // Both IDs survive the placement change.
        XCTAssertNil(document.viewportMassCentroid)
        let original = (SIMD3<Double>(13, 7, 2) * 800 + neighbor * 576) / 1376
        try await check(2, volume: 1376, area: 1072, center: original)
        document.redo()
        try await check(2, volume: 1376, area: 1072, center: combined)

        document.isolateBodies([fixture.bracket.id])
        try await check(1, volume: 800, area: 640, center: bracket)
        document.exitBodyIsolation()
        document.setComponentVisible(false, for: fixture.component)
        try await check(1, volume: 576, area: 432, center: neighbor)
        document.showAllComponents()
        document.setBodyVisibility(false, for: [fixture.neighbor.id, fixture.bracket.id])
        XCTAssertEqual(document.visibleMassBodyCount, 0); XCTAssertEqual(document.measurement, .ready)
        XCTAssertNil(document.viewportMassCentroid)
        document.undo()
        try await check(2, volume: 1376, area: 1072, center: combined)
        document.selectBody(fixture.neighbor.id)
        document.setMassPropertiesScope(.body)
        try await waitUntil { document.viewportMassCentroid != nil }
        assertDistance(try XCTUnwrap(document.viewportMassCentroid), neighbor)
        XCTAssertEqual(document.massDensityText, "2700")
        document.setMassPropertiesScope(.visible)
        document.finishMeasurement()
        await Task.yield()
        XCTAssertEqual(document.measurement, .ready); XCTAssertNil(document.viewportMassCentroid)
    }

    @MainActor func testSavedBodyDensitiesReweightTheVisibleAssemblyAndTrackUndo() async throws {
        let fixture = try await componentPlacementFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let bracket = fixture.bracket.id, neighbor = fixture.neighbor.id
        let first = SIMD3<Double>(13, 7, 2), second = SIMD3<Double>(49, 20, 3)
        func check(_ mass: Double, center: SIMD3<Double>, file: StaticString = #filePath, line: UInt = #line) async throws {
            try await waitUntil {
                switch document.measurement { case .physicalMassProperties, .failed: true; default: false }
            }
            guard case .physicalMassProperties(let value) = document.measurement else {
                return XCTFail("Expected saved density result, received \(document.measurement)", file: file, line: line)
            }
            XCTAssertEqual(value.mass, mass, accuracy: 1e-10, file: file, line: line)
            assertDistance(try XCTUnwrap(document.viewportMassCentroid), center, file: file, line: line)
        }
        document.selectBody(bracket)
        document.measureMassProperties()
        document.massDensityText = "1000"
        document.setMassDensitySource(.saved)
        guard case .failed = document.measurement else { return XCTFail("A missing density must block saved mode.") }
        XCTAssertTrue(document.setBodyDensity(2700, for: bracket))
        try await check(0.00216, center: first)
        document.setMassPropertiesScope(.visible)
        guard case .failed = document.measurement else { return XCTFail("The second body still needs a density.") }
        XCTAssertNil(document.viewportMassCentroid)
        XCTAssertEqual(document.massDensityRecords.filter { $0.densityKgM3 == nil }.map(\.id), [neighbor])
        XCTAssertTrue(document.setBodyDensity(7500, for: neighbor))
        try await check(0.00648, center: (first + second * 2) / 3)
        XCTAssertTrue(document.setBodyDensity(3750, for: neighbor))
        try await check(0.00432, center: (first + second) / 2)
        XCTAssertTrue(document.setBodyDensity(nil, for: neighbor))
        guard case .failed = document.measurement else { return XCTFail("Clearing a density left a stale measurement.") }
        XCTAssertNil(document.viewportMassCentroid)
        document.undo()
        try await check(0.00432, center: (first + second) / 2)
        document.redo()
        XCTAssertNil(document.viewportMassCentroid)
        document.isolateBodies([bracket])
        try await check(0.00216, center: first)
        document.exitBodyIsolation()
        document.setMassDensitySource(.uniform)
        try await waitUntil { document.viewportMassCentroid != nil }
        XCTAssertEqual(document.massDensityText, "1000")
        assertDistance(try XCTUnwrap(document.viewportMassCentroid), (first * 800 + second * 576) / 1376)
    }

    @MainActor func testComponentPlacementPreviewsAndRebuildsInWorldSpaceWithoutChangingLocalHistory() async throws {
        let fixture = try await componentPlacementFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let bracket = fixture.bracket, neighbor = fixture.neighbor, committed = document.part.package.manifest
        let initialSketch = try XCTUnwrap(document.part.sketches[fixture.sketch])
        let placement = ComponentPlacement(translation: SIMD3(40, 10, 3), rotation: SIMD3(0, 0, .pi / 2))

        func checkLocal(_ part: PartEvaluation, thickness: Double = 4, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(part.active[bracket.id], bracket.version, file: file, line: line)
            let local = try XCTUnwrap(part.versions[bracket.version], file: file, line: line)
            check(local, volume: 200 * thickness, minimum: SIMD3(3, 2, 0), maximum: SIMD3(23, 12, thickness), file: file, line: line)
            let sketch = try XCTUnwrap(part.sketches[fixture.sketch], file: file, line: line)
            XCTAssertEqual(sketch.frame, initialSketch.frame, file: file, line: line)
            XCTAssertEqual(sketch.solution.sketch, initialSketch.solution.sketch, file: file, line: line)
        }

        func checkWorld(_ part: PartEvaluation, thickness: Double = 4, file: StaticString = #filePath, line: UInt = #line) throws {
            let bracketWorld = try XCTUnwrap(part.assembledBody(bracket.version), file: file, line: line)
            let neighborWorld = try XCTUnwrap(part.assembledBody(neighbor.version), file: file, line: line)
            check(bracketWorld, volume: 200 * thickness, minimum: SIMD3(28, 13, 3), maximum: SIMD3(38, 33, 3 + thickness), file: file, line: line)
            check(neighborWorld, volume: 576, minimum: SIMD3(43, 16, 0), maximum: SIMD3(55, 24, 6), file: file, line: line)
        }

        func preview(in document: SceneDocument) async throws {
            XCTAssertTrue(document.canBeginComponentPlacement(fixture.component))
            document.beginComponentPlacement(fixture.component)
            let draft = try XCTUnwrap(document.componentPlacementDraft)
            XCTAssertEqual(draft.componentID, fixture.component); XCTAssertEqual(draft.componentName, "Bracket")
            XCTAssertEqual(draft.placement, .identity)
            let operation = try XCTUnwrap(document.previewComponentPlacement(placement.translation, rotation: placement.rotation,
                                                                             draftID: draft.id))
            await operation.value
            XCTAssertFalse(document.isPreparingComponentPlacement)
            XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
            XCTAssertNotNil(document.confirmation)
        }

        try await preview(in: document)
        XCTAssertEqual(document.part.package.manifest, committed); XCTAssertFalse(document.canUndo)
        try checkLocal(document.displayPart)
        try checkWorld(document.displayPart)
        let visibleBracket = try XCTUnwrap(document.visibleGeometry.first { $0.id == bracket.id })
        check(visibleBracket, volume: 800, minimum: SIMD3(28, 13, 3), maximum: SIMD3(38, 33, 7))
        document.setReviewView(.current)
        let unplaced = try XCTUnwrap(document.visibleGeometry.first { $0.id == bracket.id })
        check(unplaced, volume: 800, minimum: SIMD3(3, 2, 0), maximum: SIMD3(23, 12, 4))
        document.returnToEditorFromReview()
        XCTAssertNotNil(document.componentPlacementDraft); XCTAssertNil(document.confirmation)
        document.cancelCommand()
        XCTAssertNil(document.componentPlacementDraft); XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertFalse(document.canUndo)

        try await preview(in: document)
        document.keepChange()
        XCTAssertNil(document.componentPlacementDraft); XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), placement)
        XCTAssertEqual(document.part.package.manifest.revision, committed.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features, committed.features)
        XCTAssertEqual(document.part.active, fixture.history.current.active)
        try checkLocal(document.part)
        try checkWorld(document.part)
        let placed = try XCTUnwrap(document.part.assembledBody(bracket.version))
        let adjacent = try XCTUnwrap(document.part.assembledBody(neighbor.version))
        let clearance = try await geometry.clearance(between: placed.scene.solid, and: adjacent.scene.solid)
        XCTAssertEqual(clearance.distance, 5, accuracy: 1e-7)
        XCTAssertEqual(clearance.overlapVolume, 0, accuracy: 1e-8)
        let exact = try await geometry.massProperties(of: placed.scene.solid)
        assertDistance(exact.centroid, SIMD3<Double>(33, 23, 5))
        document.selectBody(bracket.id)
        document.measureMassProperties()
        XCTAssertEqual(document.measurementMode, .massProperties)
        document.selectBody(bracket.id)
        try await waitUntil(iterations: 400) {
            switch document.measurement { case .massProperties, .failed: true; default: false }
        }
        if case .massProperties(let properties) = document.measurement {
            XCTAssertEqual(properties.volume, 800, accuracy: 1e-7)
            assertDistance(properties.centroid, SIMD3<Double>(33, 23, 5))
        } else { XCTFail("The placed body's mass properties did not publish: \(document.measurement).") }
        document.finishMeasurement()

        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), .identity)
        let undone = try XCTUnwrap(document.part.assembledBody(bracket.version))
        check(undone, volume: 800, minimum: SIMD3(3, 2, 0), maximum: SIMD3(23, 12, 4))
        document.redo()
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), placement)
        try checkWorld(document.part)

        let reopened = try await saveAndReopenDocument(document, named: "Placed Bracket.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.componentPlacement(fixture.component), placement)
        XCTAssertEqual(reopened.part.package.manifest.features, committed.features)
        try checkWorld(reopened.part)
        await reopened.editFeatureAndApply(bracket.version.featureId) { $0.amount = "7 mm" }
        XCTAssertEqual(reopened.componentOwner(ofFeature: fixture.sketch), fixture.component)
        XCTAssertEqual(reopened.componentOwner(ofFeature: bracket.version.featureId), fixture.component)
        XCTAssertEqual(reopened.componentOwner(ofBody: bracket.id), fixture.component)
        XCTAssertEqual(reopened.part.package.manifest.componentPlacement(fixture.component), placement)
        XCTAssertEqual(reopened.part.package.manifest.features.map(\.id), committed.features.map(\.id))
        try checkLocal(reopened.part, thickness: 7)
        try checkWorld(reopened.part, thickness: 7)
        try await captureIfRequested(reopened, environmentKey: "MACCAD_COMPONENT_PLACEMENT_SCREENSHOT")

        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let body = try XCTUnwrap(request.scope.selectedBodies([bracket.id]).first)
        assertBounds(body.properties, min: SIMD3(28, 13, 3), max: SIMD3(38, 33, 10), accuracy: 1e-8)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [bracket.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Placed Bracket.stl")
        let export = try XCTUnwrap(reopened.exportSelection(job, to: output), reopened.error ?? "")
        await export.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: output)
        XCTAssertFalse(mesh.facets.isEmpty); XCTAssertEqual(mesh.signedVolume, 1_400, accuracy: 1e-7)
        assertDistance(mesh.bounds.minimum, SIMD3<Double>(28, 13, 3))
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(38, 33, 10))

        reopened.chooseExport(.step)
        let stepRequest = try XCTUnwrap(reopened.exportRequest)
        let proof = try await reopened.prepareSTEPExport(stepRequest, bodyIDs: [bracket.id])
        XCTAssertEqual(proof.occurrenceCount, 1)
        let stepJob = SceneDocument.ExchangeSaveJob(request: stepRequest, bodyIDs: [bracket.id], stlMode: .perBody,
                                                   review: nil, acknowledged: false, stepPreparation: proof)
        reopened.exportRequest = nil
        let stepFile = folder.appendingPathComponent("Placed Bracket.step")
        let stepExport = try XCTUnwrap(reopened.exportSelection(stepJob, to: stepFile), reopened.error ?? "")
        await stepExport.value
        XCTAssertNil(reopened.error)
        let stepSolid = try await geometry.readSTEP(stepFile)
        let properties = try await geometry.properties(of: stepSolid)
        XCTAssertEqual(properties.volume, 1_400, accuracy: 1e-7)
        assertBounds(properties, min: SIMD3(28, 13, 3), max: SIMD3(38, 33, 10), accuracy: 1e-8)

        let destination = makeHistory()
        let insertion = try await destination.prepareNativeInsertion(reopened.part, selection: .body(bracket.id))
        try destination.commit(insertion)
        let inserted = try XCTUnwrap(destination.current.assembledBodies.first)
        let insertedManifest = destination.current.package.manifest
        let owner = try XCTUnwrap(insertedManifest.componentOwner(ofBody: inserted.id))
        XCTAssertEqual(destination.current.assembledBodies.count, 1); XCTAssertNotEqual(owner, fixture.component)
        XCTAssertNotEqual(inserted.id, bracket.id)
        XCTAssertNotEqual(inserted.version.featureId, bracket.version.featureId)
        XCTAssertEqual(insertedManifest.componentPlacement(owner), placement)
        check(inserted, volume: 1_400, minimum: SIMD3(28, 13, 3), maximum: SIMD3(38, 33, 10))

        let reviewKey = "MACCAD_COMPONENT_PLACEMENT_REVIEW_SCREENSHOT"
        if ProcessInfo.processInfo.environment[reviewKey] != nil {
            let walkthrough = try await openDocument(copyOf: fixture.history.current.package)
            defer { walkthrough.cancelOperations() }
            try await preview(in: walkthrough)
            try await captureIfRequested(walkthrough, environmentKey: reviewKey)
        }
    }

    @MainActor func testPlacedLinkedCopyKeepsItsWorldPoseWhenMadeIndependent() async throws {
        let fixture = try await componentPlacementFixture(), history = fixture.history
        try history.commit(await history.prepareComponentPlacement(fixture.component,
                                                                    placement: .init(translation: SIMD3(40, 10, 3),
                                                                                     rotation: SIMD3(0, 0, .pi / 2))))
        let (create, copyOwner) = try await history.prepareCreateComponent(name: "Copy")
        try history.commit(create)
        let link = Feature(.bodyInstance(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(fixture.bracket.version)],
                           componentID: copyOwner)
        try await append(link, to: history)
        let copy = try bodyFor(link.id, in: history)
        let minimum = SIMD3<Double>(58, 13, 3), maximum = SIMD3<Double>(68, 33, 7)
        check(copy, volume: 800, minimum: minimum, maximum: maximum)

        try history.commit(await history.prepareIndependentInstance(link.id))
        let independent = try XCTUnwrap(history.current.assembledBody(copy.version))
        check(independent, volume: 800, minimum: minimum, maximum: maximum)
        XCTAssertEqual(history.current.package.manifest.componentOwner(ofBody: copy.id), copyOwner)

        try history.commit(await history.prepareComponentPlacement(fixture.component, placement: .identity))
        check(try XCTUnwrap(history.current.assembledBody(copy.version)), volume: 800, minimum: minimum, maximum: maximum)
    }

    @MainActor func testComponentArrayOccurrenceKeepsItsWorldPoseWhenMadeIndependent() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 4)
        let (create, component) = try await history.prepareCreateComponent(name: "Plate 2")
        try history.commit(create)
        var occurrence = Feature(.bodyInstance(.init()), inputs: [.target(stock.version)], componentID: component)
        occurrence.instanceFamily = CADID()
        try await append(occurrence, to: history)
        try history.commit(await history.prepareComponentPlacement(component, placement: .init(translation: SIMD3(83, 0, 0))))
        let copy = try bodyFor(occurrence.id, in: history)
        let minimum = SIMD3<Double>(83, 0, 0), maximum = SIMD3<Double>(103, 10, 4)
        check(try XCTUnwrap(history.current.assembledBody(copy.version)), volume: 800, minimum: minimum, maximum: maximum)

        try history.commit(await history.prepareIndependentInstance(occurrence.id))
        check(try XCTUnwrap(history.current.assembledBody(copy.version)), volume: 800, minimum: minimum, maximum: maximum)
        let placed = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == occurrence.id })
        guard case .transform = placed.parameters else { return XCTFail("The occurrence should keep an editable placement.") }
        XCTAssertNil(placed.instanceFamily)
    }

    @MainActor func testComponentPlacementRejectsInvalidDescendantBoundsAndStaleCandidates() async throws {
        let fixture = try await componentPlacementFixture(), history = fixture.history
        let committed = history.current.package.manifest
        let invalid: [ComponentPlacement] = [
            .init(translation: SIMD3(.nan, 0, 0), rotation: .zero),
            .init(translation: .zero, rotation: SIMD3(0, .infinity, 0)),
            .init(translation: SIMD3(99_990, 0, 0), rotation: .zero)
        ]
        for placement in invalid {
            do {
                _ = try await history.prepareComponentPlacement(fixture.component, placement: placement)
                XCTFail("An invalid component placement was accepted.")
            } catch {
                XCTAssertEqual(history.current.package.manifest, committed)
            }
        }

        let first = ComponentPlacement(translation: SIMD3(5, 0, 0), rotation: .zero)
        let second = ComponentPlacement(translation: SIMD3(12, 0, 0), rotation: .zero)
        let stale = try await history.prepareComponentPlacement(fixture.component, placement: first)
        let accepted = try await history.prepareComponentPlacement(fixture.component, placement: second)
        XCTAssertEqual(history.current.package.manifest, committed)
        try history.commit(accepted)
        XCTAssertThrowsError(try history.commit(stale))
        XCTAssertEqual(history.current.package.manifest.componentPlacement(fixture.component), second)
        let body = try XCTUnwrap(history.current.assembledBody(fixture.bracket.version))
        check(body, volume: 800, minimum: SIMD3(15, 2, 0), maximum: SIMD3(35, 12, 4))
    }

    @MainActor func testNativeMoveComponentHandlesShareWorldOriginAndKeepKeyboardParity() async throws {
        let fixture = try await componentPlacementFixture()
        var companionProfile = try Feature.rectSketch(Point2(30, 18), Point2(36, 26), name: "Companion Profile")
        companionProfile.componentID = fixture.component
        var companionExtrusion = Feature.extrude(companionProfile.id, distance: 2)
        companionExtrusion.componentID = fixture.component
        try await append([companionProfile, companionExtrusion], to: fixture.history)
        let companion = try bodyFor(companionExtrusion.id, in: fixture.history), pivot = SIMD3<Double>(12, 5, 2)
        let initialPlacement = ComponentPlacement(translation: pivot)
        try fixture.history.commit(await fixture.history.prepareComponentPlacement(fixture.component, placement: initialPlacement))
        let controlsKey = "MACCAD_COMPONENT_HANDLE_SCREENSHOT"
        if ProcessInfo.processInfo.environment[controlsKey] != nil {
            let walkthrough = try await openDocument(copyOf: fixture.history.current.package)
            defer { walkthrough.cancelOperations() }
            walkthrough.beginComponentPlacement(fixture.component)
            try await captureIfRequested(walkthrough, environmentKey: controlsKey)
        }
        let document = try await openDocument(copyOf: fixture.history.current.package)
        let baseline = document.part.package.manifest, active = document.part.active
        let (window, viewport) = try hostViewport(document, size: CGSize(width: 850, height: 580), styleMask: [.titled],
                                                  origin: CGPoint(x: 100, y: 100), orderFront: true)
        defer { window.close(); document.cancelOperations() }

        func mouse(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            try makeMouseEvent(type, at: viewport.convert(viewport.localPoint(forScreen: point), to: nil), in: window)
        }
        func key(_ character: String, code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: character,
                                            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        func world(_ body: EvaluatedBody, in part: PartEvaluation, file: StaticString = #filePath,
                   line: UInt = #line) throws -> EvaluatedBody {
            try XCTUnwrap(part.assembledBody(body.version), file: file, line: line)
        }
        func checkUnchanged(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(document.part.package.manifest, baseline, file: file, line: line)
            XCTAssertEqual(document.part.active, active, file: file, line: line)
            XCTAssertNil(document.confirmation, file: file, line: line)
            XCTAssertFalse(document.isWorking, file: file, line: line)
        }

        document.beginComponentPlacement(fixture.component)
        document.orient(.top, animated: false)
        document.fit()
        viewport.update(increasedContrast: false, light: false)
        let camera = document.camera
        let moving: Set<CADID> = [fixture.bracket.id, companion.id]
        let guide = try XCTUnwrap(document.componentPlacementHandleGuide)
        XCTAssertEqual(guide.bodyIDs, moving)
        assertDistance(guide.pivot, pivot)
        let size = viewport.bounds.size, aspect = Float(viewport.drawableSize.width / viewport.drawableSize.height)
        let projection = camera.matrix(aspect: aspect, relativeTo: camera.center)
        let start = try XCTUnwrap(camera.screenPoint(pivot, matrix: projection, size: size))
        let right = try XCTUnwrap(camera.screenPoint(pivot + SIMD3(8, 0, 0), matrix: projection, size: size))
        let arrows = try XCTUnwrap(viewport.placementHandles(camera: camera, size: size))
        let arrow = try XCTUnwrap(arrows.handles.first { $0.axis == .x })
        let next = CGPoint(x: arrow.tip.x + right.x - start.x, y: arrow.tip.y + right.y - start.y)
        let pointerTolerance = 1e-5, uploadCount = viewport.meshUploadCount
        func dragX() throws {
            viewport.mouseDown(with: try mouse(.leftMouseDown, at: arrow.tip))
            viewport.mouseDragged(with: try mouse(.leftMouseDragged, at: next))
            XCTAssertTrue(document.isComponentPlacementHandleActive)
            let visual = try XCTUnwrap(document.componentPlacementVisual)
            XCTAssertEqual(visual.bodyIDs, moving); XCTAssertNil(visual.rotation)
            assertDistance(visual.translation, SIMD3<Double>(8, 0, 0), accuracy: pointerTolerance)
            viewport.update(increasedContrast: false, light: false)
            XCTAssertEqual(viewport.meshUploadCount, uploadCount); XCTAssertThrowsError(try viewport.pngSnapshot())
            checkUnchanged()
        }
        try dragX()
        viewport.keyDown(with: try key("\u{1b}", code: 53))
        XCTAssertFalse(document.isComponentPlacementHandleActive); XCTAssertNil(document.componentPlacementVisual)
        viewport.mouseUp(with: try mouse(.leftMouseUp, at: next))
        checkUnchanged()
        viewport.update(increasedContrast: false, light: false)

        try dragX()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(document.isComponentPlacementHandleActive); XCTAssertNil(document.componentPlacementVisual)
        viewport.mouseUp(with: try mouse(.leftMouseUp, at: next))
        checkUnchanged()
        viewport.update(increasedContrast: false, light: false)

        try dragX()
        viewport.mouseUp(with: try mouse(.leftMouseUp, at: next))
        await document.waitUntilIdle()
        XCTAssertFalse(document.isComponentPlacementHandleActive)
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        let translation = document.displayPart
        check(try world(fixture.bracket, in: translation), volume: 800, minimum: SIMD3(23, 7, 2),
              maximum: SIMD3(43, 17, 6), boundsAccuracy: pointerTolerance)
        check(try world(companion, in: translation), volume: 96, minimum: SIMD3(50, 23, 2),
              maximum: SIMD3(56, 31, 4), boundsAccuracy: pointerTolerance)
        document.cancelCommand()
        XCTAssertNil(document.componentPlacementDraft)
        checkUnchanged()
        document.beginComponentPlacement(fixture.component)
        document.orient(.top, animated: false)
        document.fit()
        XCTAssertEqual(document.camera, camera)
        viewport.update(increasedContrast: false, light: false)
        let rotationUploadCount = viewport.meshUploadCount
        let rings = try XCTUnwrap(viewport.rotationHandles(camera: camera, size: size))
        let ring = try XCTUnwrap(rings.rings.first { $0.axis == .z })
        XCTAssertEqual(rings.hitTest(ring.labelPoint), .z)
        let axis = guide.rotationAxes[2]
        let onPlane = try XCTUnwrap(camera.point(onPlaneAt: pivot, normal: axis, under: ring.labelPoint,
                                                  size: size, matrix: projection))
        let rotatedPoint = pivot + simd_quatd(angle: .pi / 2, axis: axis).act(onPlane - pivot)
        let rotated = try XCTUnwrap(camera.screenPoint(rotatedPoint, matrix: projection, size: size))
        viewport.mouseDown(with: try mouse(.leftMouseDown, at: ring.labelPoint))
        viewport.mouseDragged(with: try mouse(.leftMouseDragged, at: rotated))
        XCTAssertTrue(document.isComponentPlacementHandleActive)
        let visual = try XCTUnwrap(document.componentPlacementVisual), turn = try XCTUnwrap(visual.rotation)
        XCTAssertEqual(visual.bodyIDs, moving)
        assertDistance(visual.translation, .zero)
        assertDistance(turn.pivot, pivot)
        assertDistance(turn.axis, SIMD3<Double>(0, 0, 1))
        XCTAssertEqual(turn.angle, .pi / 2, accuracy: 1e-6)
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, rotationUploadCount)
        checkUnchanged()
        viewport.mouseUp(with: try mouse(.leftMouseUp, at: rotated))
        await document.waitUntilIdle()
        XCTAssertFalse(document.isComponentPlacementHandleActive)
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        let reviewed = document.displayPart
        check(try world(fixture.bracket, in: reviewed), volume: 800, minimum: SIMD3(0, 8, 2),
              maximum: SIMD3(10, 28, 6), boundsAccuracy: pointerTolerance)
        check(try world(companion, in: reviewed), volume: 96, minimum: SIMD3(-14, 35, 2),
              maximum: SIMD3(-6, 41, 4), boundsAccuracy: pointerTolerance)
        let neighborBefore = try world(fixture.neighbor, in: document.part)
        let neighborAfter = try world(fixture.neighbor, in: reviewed)
        XCTAssertTrue(neighborAfter.scene.solid === neighborBefore.scene.solid)
        document.keepChange()
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.active, active)
        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), initialPlacement)
        check(try world(fixture.bracket, in: document.part), volume: 800, minimum: SIMD3(15, 7, 2), maximum: SIMD3(35, 17, 6))
        check(try world(companion, in: document.part), volume: 96, minimum: SIMD3(42, 23, 2), maximum: SIMD3(48, 31, 4))

        document.beginComponentPlacement(fixture.component)
        viewport.update(increasedContrast: false, light: false)
        viewport.keyDown(with: try key("x", code: 7))
        viewport.keyDown(with: try key("\u{f703}", code: 124, flags: .shift))
        let keyboard = try XCTUnwrap(document.componentPlacementVisual)
        assertDistance(keyboard.translation, SIMD3<Double>(10, 0, 0))
        try await waitUntil { document.hasComponentPlacementReview }
        let keyboardProposal = try XCTUnwrap(document.confirmation?.result)
        document.returnToEditorFromReview()
        let draft = try XCTUnwrap(document.componentPlacementDraft)
        let numeric = try XCTUnwrap(document.previewComponentPlacement(pivot + SIMD3(10, 0, 0), rotation: .zero, draftID: draft.id))
        await numeric.value
        let numericProposal = try XCTUnwrap(document.confirmation?.result)
        XCTAssertEqual(keyboardProposal.package.manifest.componentPlacement(fixture.component),
                       numericProposal.package.manifest.componentPlacement(fixture.component))
        for body in [fixture.bracket, companion] {
            let keyboard = try world(body, in: keyboardProposal), numeric = try world(body, in: numericProposal)
            assertDistance(keyboard.scene.properties.minimum, numeric.scene.properties.minimum)
            assertDistance(keyboard.scene.properties.maximum, numeric.scene.properties.maximum)
        }
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), initialPlacement)
        try await captureIfRequested(document, environmentKey: "MACCAD_COMPONENT_HANDLE_REVIEW_SCREENSHOT")
    }

    @MainActor func testNativeComponentFaceAlignmentPicksVisibleFacesAndPreservesTangentialPlacement() async throws {
        let fixture = try await componentPlacementFixture(), moving = fixture.bracket, fixed = fixture.neighbor
        let initialPose = ComponentPlacement(translation: SIMD3(4, 3, 1))
        var blockerProfile = try Feature.rectSketch(Point2(39, 13), Point2(45, 21), offset: 9, name: "Upper Bracket Profile")
        blockerProfile.componentID = fixture.component
        var blockerExtrusion = Feature.extrude(blockerProfile.id, distance: 2, name: "Upper Bracket")
        blockerExtrusion.componentID = fixture.component
        try await append([blockerProfile, blockerExtrusion], to: fixture.history)
        let blocker = try bodyFor(blockerExtrusion.id, in: fixture.history)
        try fixture.history.commit(await fixture.history.prepareComponentPlacement(fixture.component, placement: initialPose))
        let document = try await openDocument(copyOf: fixture.history.current.package), before = document.part
        let (window, viewport) = try hostViewport(document, size: CGSize(width: 850, height: 580), styleMask: [.titled],
                                                  origin: CGPoint(x: 100, y: 100), orderFront: true)
        defer { window.close(); document.cancelOperations() }
        let movingWorld = try XCTUnwrap(before.assembledBody(moving.version))
        let fixedWorld = try XCTUnwrap(before.assembledBody(fixed.version))
        let front = try await movingWorld.planarFace(normal: SIMD3(0, -1, 0), geometry: geometry)
        let top = try await fixedWorld.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let source = ComponentAlignmentReference(version: moving.version, key: front, kind: .face)
        let destination = ComponentAlignmentReference(version: fixed.version, key: top, kind: .face)

        func click(_ location: SIMD3<Double>, in orientation: Camera.Orientation) throws {
            document.orient(orientation, animated: false)
            try viewport.clickWorld(location, camera: document.camera, in: window)
        }

        func check(_ part: PartEvaluation, gap: Double, sameDirection: Bool,
                   file: StaticString = #filePath, line: UInt = #line) async throws {
            let transformed = try XCTUnwrap(part.assembledBody(moving.version), file: file, line: line)
            let stationary = try XCTUnwrap(part.assembledBody(fixed.version), file: file, line: line)
            let sourcePlane = try await geometry.planarFaceCentroid(of: front, on: transformed.scene.solid)
            let fixedPlane = try await geometry.planarFaceCentroid(of: top, on: stationary.scene.solid)
            XCTAssertEqual(simd_dot(sourcePlane.normal, fixedPlane.normal), sameDirection ? 1 : -1,
                           accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(simd_dot(sourcePlane.centroid - fixedPlane.centroid, fixedPlane.normal), gap,
                           accuracy: 1e-8, file: file, line: line)
            let pose = part.package.manifest.componentPlacement(fixture.component)
            XCTAssertEqual(pose.translation.x, initialPose.translation.x, accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(pose.translation.y, initialPose.translation.y, accuracy: 1e-8, file: file, line: line)
            XCTAssertEqual(transformed.scene.properties.volume, 800, accuracy: 1e-7, file: file, line: line)
            XCTAssertEqual(part.package.manifest.features, before.package.manifest.features, file: file, line: line)
            XCTAssertEqual(part.active, before.active, file: file, line: line)
        }

        document.beginComponentPlacement(fixture.component)
        document.beginComponentAlignment()
        XCTAssertEqual(document.componentAlignmentPicking?.choosingSource, true)
        XCTAssertEqual(document.componentAlignmentPicking?.selectableBodies, [moving.version, blocker.version])
        try click(SIMD3(17, 5, 3), in: .front)
        XCTAssertEqual(document.componentAlignment?.source, source)
        XCTAssertEqual(document.componentAlignmentPicking?.choosingSource, false)
        XCTAssertEqual(document.componentAlignmentPicking?.selectableBodies, [fixed.version])
        XCTAssertEqual(document.componentAlignmentHighlights.map(\.version), [moving.version])
        document.setComponentAlignmentOptions(gap: 2.5, flip: false)

        let occluded = SIMD3<Double>(46, 20, 12)
        try click(occluded, in: .top)
        XCTAssertNil(document.componentAlignment?.destination, "The foreground body in Bracket should block the fixed face behind it.")
        XCTAssertFalse(document.isWorking); XCTAssertNil(document.confirmation)
        try click(SIMD3(53, 20, 6), in: .top)
        XCTAssertEqual(document.componentAlignment?.destination, destination)
        await document.waitUntilIdle()
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        let opposite = try XCTUnwrap(document.confirmation?.result)
        try await check(opposite, gap: 2.5, sameDirection: false)
        let reviewedPicks = document.componentAlignmentHighlights
        XCTAssertEqual(reviewedPicks.map(\.version), [moving.version, fixed.version])
        for pick in reviewedPicks {
            let mesh = try XCTUnwrap(opposite.assembledBody(pick.version)?.scene.mesh)
            XCTAssertTrue(mesh.faceReferences.values.contains(pick.key))
        }
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)
        let fixedBefore = try XCTUnwrap(before.assembledBody(fixed.version))
        let fixedAfter = try XCTUnwrap(opposite.assembledBody(fixed.version))
        XCTAssertTrue(fixedBefore.scene.solid === fixedAfter.scene.solid)

        document.returnToEditorFromReview()
        XCTAssertEqual(document.componentAlignment?.source, source)
        XCTAssertEqual(document.componentAlignment?.destination, destination)
        document.setComponentAlignmentOptions(gap: -1.25, flip: true)
        await document.waitUntilIdle()
        let same = try XCTUnwrap(document.confirmation?.result)
        try await check(same, gap: -1.25, sameDirection: true)
        document.keepChange()
        XCTAssertEqual(document.part.package.manifest.revision, before.package.manifest.revision + 1)
        try await check(document.part, gap: -1.25, sameDirection: true)
        document.undo()
        XCTAssertFalse(document.canUndo)
        XCTAssertEqual(document.part.package.manifest.componentPlacement(fixture.component), initialPose)
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Aligned Bracket.maccad").document
        defer { reopened.cancelOperations() }
        try await check(reopened.part, gap: -1.25, sameDirection: true)

        let pickCaptureKey = "MACCAD_COMPONENT_ALIGNMENT_PICK_SCREENSHOT"
        if ProcessInfo.processInfo.environment[pickCaptureKey] != nil {
            let walkthrough = try await openDocument(copyOf: fixture.history.current.package)
            defer { walkthrough.cancelOperations() }
            walkthrough.beginComponentPlacement(fixture.component)
            walkthrough.beginComponentAlignment()
            walkthrough.setComponentAlignmentSource(source)
            walkthrough.setComponentAlignmentOptions(gap: 2.5, flip: false)
            try await captureIfRequested(walkthrough, environmentKey: pickCaptureKey)
        }

        let captureKey = "MACCAD_COMPONENT_ALIGNMENT_SCREENSHOT"
        if ProcessInfo.processInfo.environment[captureKey] != nil {
            let walkthrough = try await openDocument(copyOf: fixture.history.current.package)
            defer { walkthrough.cancelOperations() }
            walkthrough.beginComponentPlacement(fixture.component)
            let draftID = try XCTUnwrap(walkthrough.componentPlacementDraft?.id)
            walkthrough.updateComponentPlacementInput(.init(translation: SIMD3(30, 22, 1)), draftID: draftID)
            walkthrough.beginComponentAlignment()
            walkthrough.setComponentAlignmentSource(source)
            walkthrough.setComponentAlignmentOptions(gap: 2.5, flip: false)
            walkthrough.setComponentAlignmentDestination(destination)
            await walkthrough.waitUntilIdle()
            XCTAssertTrue(walkthrough.hasComponentPlacementReview, walkthrough.error ?? "")
            try await captureIfRequested(walkthrough, environmentKey: captureKey)
        }
    }

    @MainActor func testComponentStraightEdgeAndPointAlignmentVerifiesPlacementAndCancelsStaleReview() async throws {
        let fixture = try await componentPlacementFixture()
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(6))
        let initial = ComponentPlacement(translation: SIMD3(4, 3, 1), rotation: SIMD3(0, 0, .pi / 5))
        try fixture.history.commit(await fixture.history.prepareComponentPlacement(fixture.component, placement: initial))
        let document = try await openDocument(copyOf: fixture.history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        let before = document.part, moving = try XCTUnwrap(before.assembledBody(fixture.bracket.version))
        let fixed = try XCTUnwrap(before.assembledBody(fixture.neighbor.version))

        func edge(_ body: EvaluatedBody, through midpoint: SIMD3<Double>) throws -> ComponentAlignmentReference {
            let key = try body.edgeKey { points in
                guard let start = points.first, let end = points.last else { return false }
                return simd_distance((start + end) / 2, midpoint) < 1e-5
            }
            return ComponentAlignmentReference(version: body.version, key: key, kind: .edge)
        }
        func vertex(_ body: EvaluatedBody, at point: SIMD3<Double>) throws -> ComponentAlignmentReference {
            let mesh = body.scene.mesh
            let corner = try XCTUnwrap(mesh.vertexReferences.first { ordinal, _ in
                simd_distance(mesh.worldPoint(mesh.corners[Int(ordinal) - 1]), point) < 1e-5
            })
            return ComponentAlignmentReference(version: body.version, key: corner.value, kind: .point)
        }
        let movingEdge = try edge(moving, through: initial.rigidPose.point(SIMD3(13, 2, 0)))
        let fixedEdge = try edge(fixed, through: SIMD3(43, 20, 6))
        document.beginComponentPlacement(fixture.component)
        document.beginComponentAlignment(.edge)
        document.setComponentAlignmentSource(movingEdge)
        document.setComponentAlignmentOptions(gap: 0, flip: true)
        document.setComponentAlignmentDestination(fixedEdge)
        await document.waitUntilIdle()
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        let edgePart = try XCTUnwrap(document.confirmation?.result)
        let placedEdgeBody = try XCTUnwrap(edgePart.assembledBody(moving.version))
        let edge1 = try await geometry.lineEndpoints(ofEdge: movingEdge.key, on: placedEdgeBody.scene.solid)
        let edge2 = try await geometry.lineEndpoints(ofEdge: fixedEdge.key, on: fixed.scene.solid)
        assertDistance((edge1.start + edge1.end) / 2, (edge2.start + edge2.end) / 2)
        XCTAssertEqual(simd_dot(simd_normalize(edge1.end - edge1.start), simd_normalize(edge2.end - edge2.start)),
                       -1, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)
        document.clearComponentAlignment()
        XCTAssertNil(document.confirmation)

        let movingPoint = try vertex(moving, at: initial.rigidPose.point(SIMD3(3, 2, 0)))
        let fixedPoint = try vertex(fixed, at: SIMD3(43, 16, 6))
        document.beginComponentAlignment(.point)
        document.setComponentAlignmentSource(movingPoint)
        gate.arm()
        document.setComponentAlignmentDestination(fixedPoint)
        _ = try await waitForObservation("point alignment running in OCCT", timeout: .seconds(4)) {
            gate.isEntered ? true : nil
        }
        XCTAssertTrue(document.isPreparingComponentPlacement)
        document.clearComponentAlignment()
        gate.signal()
        _ = try await waitForObservation("cancelled component alignment drained", timeout: .seconds(4)) {
            !gate.geometry.isWorkerBusy && !document.isWorking ? true : nil
        }
        XCTAssertNil(document.componentAlignment); XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)

        document.beginComponentAlignment(.point)
        document.setComponentAlignmentSource(movingPoint)
        document.setComponentAlignmentDestination(fixedPoint)
        await document.waitUntilIdle()
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        let pointPart = try XCTUnwrap(document.confirmation?.result)
        let pointBody = try XCTUnwrap(pointPart.assembledBody(moving.version))
        let (_, destination) = try await geometry.measure(fixed.scene.solid, key: fixedPoint.key, kind: .vertex)
        let (_, arrived) = try await geometry.measure(pointBody.scene.solid, key: movingPoint.key, kind: .vertex)
        assertDistance(arrived, destination)
        XCTAssertEqual(pointPart.package.manifest.componentPlacement(fixture.component).rotation, initial.rotation)
        XCTAssertEqual(pointPart.active, before.active)
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)
        document.cancelCommand()
        XCTAssertNil(document.confirmation); XCTAssertFalse(document.canUndo)
    }
}

private extension XCTestCase {
    @MainActor func componentPlacementFixture() async throws
        -> (history: PartHistory, component: CADID, sketch: CADID, bracket: EvaluatedBody, neighbor: EvaluatedBody) {
        let (history, neighbor, _) = try await makeStockHistory(size: Point2(12, 8), origin: Point2(43, 16), thickness: 6)
        let (create, component) = try await history.prepareCreateComponent(name: "Bracket")
        try history.commit(create)
        var sketch = try Feature.rectSketch(Point2(3, 2), Point2(23, 12), name: "Bracket Profile")
        sketch.componentID = component
        var extrude = Feature.extrude(sketch.id, distance: 4, name: "Bracket Thickness")
        extrude.componentID = component
        try await append([sketch, extrude], to: history)
        return (history, component, sketch.id, try bodyFor(extrude.id, in: history), neighbor)
    }

    @MainActor func captureIfRequested(_ document: SceneDocument, environmentKey: String = "MACCAD_COMPONENT_SCREENSHOT",
                                       includeSketches: Bool = false) async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else { return }
        let controller = makeDocumentWindow(document), window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: .darkAqua); window.orderFrontRegardless()
        defer { window.close() }
        document.orient(.isometric, animated: false); document.fit()
        try await Task.sleep(for: .milliseconds(180))
        let viewport = try XCTUnwrap(document.solidViewport)
        viewport.update(increasedContrast: false, light: false)
        let model: CGImage
        if includeSketches {
            let renderer = try ViewportRenderer(), bodies = document.visibleGeometry, size = viewport.drawableSize
            try renderer.setMeshes(bodies.map(\.scene.mesh))
            renderer.bodyAppearance = .init(changedBodies: document.changedBodyIndices(in: bodies))
            let projection = ViewportSketchProjection(camera: document.camera, size: viewport.bounds.size,
                                                      aspect: Float(size.width / size.height), comparesBlueprint: false)
            try renderer.setSketchPaths(document.viewportSketches.map { $0.tessellated(in: projection) })
            model = try await renderer.captureViewport(width: Int(size.width), height: Int(size.height),
                                                       camera: document.camera, framing: nil, blueprintSplit: nil,
                                                       section: nil, clearColor: ViewportRenderer.background, contourWidth: 1)
        } else {
            model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
        }
        try captureWindowWithViewport(window, viewport: viewport, model: model).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor func createComponent(_ name: String, in document: SceneDocument) async throws -> CADID {
        let operation = try XCTUnwrap(document.createComponent(named: name))
        await operation.value
        XCTAssertNil(document.error)
        let id = try XCTUnwrap(document.activeComponentID)
        XCTAssertEqual(document.componentRows.first { $0.id == id }?.name, name)
        return id
    }

    @MainActor func draw(_ tool: SketchTools.Tool, from first: Point2, to second: Point2,
                         in document: SceneDocument) async throws -> CADID {
        document.beginSketch(plane: .xy)
        let id = try XCTUnwrap(document.sketch?.id)
        document.sketchTools.choose(tool)
        document.sketchTools.placePrimitivePoint(.init(point: first), in: document)
        document.sketchTools.placePrimitivePoint(.init(point: second), in: document)
        try await waitUntil { !document.isSolvingSketchDraft && document.sketch?.draft.entities.isEmpty == false }
        await document.finishSketchAndWait()
        XCTAssertNil(document.error); XCTAssertNil(document.sketch); XCTAssertNotNil(document.part.sketches[id])
        return id
    }

    @MainActor func extrude(_ profile: CADID, distance: Int, in document: SceneDocument) async throws -> EvaluatedBody {
        document.selectFeature(profile)
        await document.beginCommandAndWait(.extrude)
        let command = try XCTUnwrap(document.command)
        XCTAssertEqual(command.profile, profile)
        await document.applyCommand { $0.mode = .newBody; $0.amount = "\(distance) mm" }
        return try bodyFor(command.id, in: document.part)
    }

    @MainActor func currentBody(_ id: CADID, in document: SceneDocument) throws -> EvaluatedBody {
        try XCTUnwrap(document.part.bodies.first { $0.id == id })
    }

    func check(_ body: EvaluatedBody, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>,
               boundsAccuracy: Double = 1e-8, file: StaticString = #filePath, line: UInt = #line) {
        assertSolid(body.scene.properties, volume: volume, min: minimum, max: maximum,
                    volumeAccuracy: 1e-7, boundsAccuracy: boundsAccuracy, file: file, line: line)
    }
}
