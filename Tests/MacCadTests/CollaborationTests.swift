import AppKit
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class CollaborationTests: XCTestCase {
    private typealias Object = MCPServer.Object

    @MainActor private func session(_ document: SceneDocument) throws -> (Collaboration, CollaborationFrame) {
        let session = Collaboration(document: document)
        document.collaboration = session
        let hosted = try hostViewport(document)
        defer { hosted.window.close() }
        hosted.viewport.update(increasedContrast: false, light: false)
        return (session, try CollaborationFrame(document: document))
    }

    @MainActor private func hit(_ body: EvaluatedBody, confirmed: Bool = true) -> CollaborationFrame.Hit {
        .init(name: body.id.description, point: CGPoint(x: 0.5, y: 0.5),
              pick: .init(kind: .body, version: body.version, key: ""), outline: CGMutablePath(), confirmed: confirmed)
    }

    private func brass(_ body: CADID) -> [Object] {
        [["command": "set_body", "arguments": ["body": body.description, "appearance": "turnedBrass"]]]
    }

    // Collaborate phases 1 and 3. No delivery or approval may be replayed as a second edit.
    @MainActor func testPinnedRequestRetryReviseApprovalAndUndo() async throws {
        let doc = try makeDocument(), server = MacCadMCP(application: Application())
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let (session, frame) = try session(doc)
        let body = try XCTUnwrap(doc.part.visibleAssembledBodies.first)
        let original = doc.part.package.manifest.bodies
        XCTAssertThrowsError(try session.pin(frame: frame, targets: [hit(body, confirmed: false)]))
        let pin = try session.pin(frame: frame, targets: [hit(body)])
        session.markRead(pin.id)
        XCTAssertEqual(session.markID, session.readMarkID)
        session.clearPointer()
        XCTAssertNil(session.markID)
        XCTAssertThrowsError(try session.send(pinID: pin.id, text: "Too late", operationID: "late-clear"))
        let replacement = try session.pin(frame: frame, targets: [hit(body)])
        XCTAssertNotEqual(session.markID, session.readMarkID)
        let fresh = try session.pin(frame: frame, targets: [hit(body)])
        XCTAssertThrowsError(try session.send(pinID: replacement.id, text: "Wrong part", operationID: "replaced"))
        let other = Collaboration(document: doc)
        XCTAssertThrowsError(try other.send(pinID: fresh.id, text: "Brass", operationID: "one"))
        let draft = try session.send(pinID: fresh.id, text: "Brass", operationID: "one")
        XCTAssertEqual(try session.send(pinID: fresh.id, text: "Brass", operationID: "one").id, draft.id)
        XCTAssertThrowsError(try session.send(pinID: fresh.id, text: "Steel", operationID: "one"))
        XCTAssertEqual(session.pendingRequests, 1)
        let request = try session.send(pinID: fresh.id, text: "Turned brass", operationID: "two", supersedes: draft.id)
        XCTAssertEqual(session.requests.first?.state, .superseded)
        XCTAssertThrowsError(try session.reply(draft.id, text: "OK", operationID: "late"))
        XCTAssertEqual(try session.acknowledge(request.id).state, .seen)
        let cursor = session.cursor
        try session.acknowledge(request.id)
        XCTAssertEqual(session.cursor, cursor)
        let preview = try await session.propose(request.id, revision: frame.revision, steps: brass(body.id),
                                                 operationID: "three", server: server)
        let proposal = try XCTUnwrap(preview.proposalID)
        XCTAssertEqual(doc.part.package.manifest.bodies, original)
        XCTAssertThrowsError(try doc.applyModelingPlan(id: XCTUnwrap(doc.modelingPlan?.id)))
        XCTAssertThrowsError(try session.accept("different"))
        try session.accept(proposal)
        XCTAssertEqual(doc.part.package.manifest.bodies.first?.appearance, .turnedBrass)
        XCTAssertEqual(session.requests.last?.state, .accepted)
        XCTAssertTrue(session.pins.isEmpty)
        let repeated = try await session.propose(request.id, revision: frame.revision, steps: brass(body.id),
                                                  operationID: "three", server: server)
        XCTAssertEqual(repeated.proposalID, proposal)
        XCTAssertThrowsError(try session.accept(proposal))
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.bodies, original)
    }

    @MainActor func testLightingReversiblePauseAndDisconnect() async throws {
        let doc = try makeDocument(), server = MacCadMCP(application: Application())
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let (session, frame) = try session(doc)
        let pin = try session.pin(frame: frame, targets: [hit(XCTUnwrap(doc.part.visibleAssembledBodies.first))])
        let request = try session.send(pinID: pin.id, text: "Warm up the light", operationID: "one")
        let initial = doc.modelLighting
        try session.acknowledge(request.id)
        let proposal = try await session.propose(request.id, revision: frame.revision, steps: [], lighting: .amber,
                                                  operationID: "two", server: server)
        XCTAssertEqual(doc.modelLighting, .amber)
        session.showLighting(false)
        XCTAssertEqual(doc.modelLighting, initial)
        session.showLighting(true)
        session.paused = true
        XCTAssertEqual(doc.modelLighting, initial)
        session.paused = false
        XCTAssertThrowsError(try session.accept(XCTUnwrap(proposal.proposalID)))
        session.disconnect()
        XCTAssertEqual(session.requests.last?.state, .dismissed)
        XCTAssertThrowsError(try session.reply(request.id, text: "Too late", operationID: "late"))
        XCTAssertEqual(doc.part.package.manifest.revision, frame.revision)
    }

    @MainActor func testObserveFitAndAutonomousScope() async throws {
        let (doc, _) = try await openExampleDocument("06 Modular Pin Fixture")
        defer { doc.cancelOperations() }
        let server = MacCadMCP(application: Application()), (session, frame) = try session(doc)
        let bodies = doc.part.visibleAssembledBodies
        let first = try XCTUnwrap(bodies.first), second = try XCTUnwrap(bodies.dropFirst().first)
        session.permission = .observe
        let pair = try session.pin(frame: frame, targets: [hit(first), hit(second)])
        XCTAssertEqual((pair.object["targets"] as? [Object])?.compactMap { $0["number"] as? Int }, [1, 2])
        let question = try session.send(pinID: pair.id, text: "Will this fit?", operationID: "question")
        try session.acknowledge(question.id)
        session.paused = true
        let fit = try await session.fit(question.id)
        XCTAssertNotNil(fit["distanceMM"])
        XCTAssertNotEqual(fit["status"] as? String, "pass")
        try session.reply(question.id, text: "Please supply tolerances.", operationID: "answer")
        session.paused = false
        XCTAssertEqual(doc.part.package.manifest.revision, frame.revision)
        let pin = try session.pin(frame: frame, targets: [hit(first)])
        let open = try session.send(pinID: pin.id, text: "Brass", operationID: "request")
        try session.acknowledge(open.id)
        do {
            try await session.propose(open.id, revision: frame.revision, steps: brass(first.id),
                                      operationID: "preview", server: server)
            XCTFail("Observe must reject proposals")
        } catch {}
        session.permission = .review
        let compare = try session.pin(frame: frame, targets: [hit(first), hit(second)])
        let dimension = try session.send(pinID: compare.id, text: "Scale the pin and check fit", operationID: "scale")
        try session.acknowledge(dimension.id)
        let scale: Object = ["command": "scale_body", "arguments": ["body": second.id.description, "factor": 1.01] as Object]
        let scaled = try await session.propose(dimension.id, revision: frame.revision, steps: [scale],
                                                operationID: "compare", server: server)
        XCTAssertNotNil(scaled.checks.last?["distanceMM"])
        XCTAssertNotEqual(scaled.checks.last?["status"] as? String, "pass")
        try session.dismiss(dimension.id)
        XCTAssertEqual(doc.part.package.manifest.revision, frame.revision)
        session.permission = .autonomous
        session.allowedBodies = [first.id, second.id]; session.allowedOperations = ["set_body"]
        do {
            _ = try await session.autonomous(steps: brass(first.id), revision: frame.revision, server: server)
            XCTFail("A pending request reserves its target")
        } catch {}
        var extra = brass(second.id)
        extra[0]["arguments"] = ["body": second.id.description, "appearance": "brass", "additionalBodies": [first.id.description]] as Object
        do {
            _ = try await session.autonomous(steps: extra, revision: frame.revision, server: server)
            XCTFail("An extra body must also be authorized")
        } catch {}
        // Pause as soon as preparation yields to the main actor.
        let pause = Task { @MainActor in
            XCTAssertTrue(doc.modelingPlan?.isActive == true)
            session.paused = true
        }
        do {
            _ = try await session.autonomous(steps: brass(second.id), revision: frame.revision, server: server)
            XCTFail("The pending plan must not commit")
        } catch {}
        await pause.value
        session.paused = false
        XCTAssertEqual(doc.part.package.manifest.revision, frame.revision)
        _ = try await session.autonomous(steps: brass(second.id), revision: frame.revision, server: server)
        session.refreshRequests()
        XCTAssertEqual(session.requests.first(where: { $0.id == open.id })?.state, .seen)
        XCTAssertEqual(doc.part.package.manifest.bodies.first { $0.id == second.id }?.appearance, .turnedBrass)
        XCTAssertNotEqual(doc.part.package.manifest.bodies.first { $0.id == first.id }?.appearance, .turnedBrass)
        do {
            _ = try await session.autonomous(steps: brass(second.id), revision: frame.revision, server: server)
            XCTFail("A retry with the old revision cannot commit")
        } catch {}
    }

    @MainActor func testUnrelatedRevisionNeedsFreshPreviewButChangingTargetIsStale() async throws {
        let (doc, _) = try await openExampleDocument("06 Modular Pin Fixture")
        defer { doc.cancelOperations() }
        let server = MacCadMCP(application: Application()), (session, frame) = try session(doc)
        let bodies = doc.part.visibleAssembledBodies
        let target = try XCTUnwrap(bodies.first), other = try XCTUnwrap(bodies.dropFirst().first)
        let pin = try session.pin(frame: frame, targets: [hit(target)])
        let request = try session.send(pinID: pin.id, text: "Warm light", operationID: "ask")
        try session.acknowledge(request.id)
        let preview = try await session.propose(request.id, revision: frame.revision, steps: [], lighting: .amber,
                                                 operationID: "light", server: server)
        doc.setBodyAppearance(.rubber, for: other.id)
        XCTAssertThrowsError(try session.accept(XCTUnwrap(preview.proposalID)))
        XCTAssertEqual(session.requests.last?.state, .seen)
        XCTAssertEqual(session.requests.last?.revision, frame.revision)
        let fresh = try await session.propose(request.id, revision: doc.part.package.manifest.revision,
                                              steps: [], lighting: .amber, operationID: "fresh", server: server)
        XCTAssertNotEqual(fresh.proposalID, preview.proposalID)
        doc.setBodyVisibility(false, for: [target.id])
        XCTAssertThrowsError(try session.accept(XCTUnwrap(fresh.proposalID)))
        XCTAssertEqual(session.requests.last?.state, .stale)
        XCTAssertFalse(session.requests.last?.summary?.isEmpty ?? true)
        XCTAssertTrue(session.pins.isEmpty)
    }

    @MainActor func testGearFeatureProposalChangesOnlyPinnedWheel() async throws {
        let history = makeHistory()
        let gear = try SpurGearParameters(teeth: 20, module: 2, faceWidth: 10)
        try await add(.spurGear(gear), inputs: [], to: history)
        try await makeStock(in: history, origin: Point2(40, 40), thickness: 5)
        let doc = try await saveAndOpenDocument(history)
        defer { doc.cancelOperations() }
        let server = MacCadMCP(application: Application()), (session, frame) = try session(doc)
        let feature = try XCTUnwrap(doc.part.package.manifest.features.first)
        let wheelID = try XCTUnwrap(feature.outputs.first?.bodyId)
        let wheel = try XCTUnwrap(doc.part.visibleAssembledBodies.first { $0.id == wheelID })
        let pin = try session.pin(frame: frame, targets: [hit(wheel)])
        let request = try session.send(pinID: pin.id, text: "Widen gear face", operationID: "one",
                                       dimension: .init(value: 11, unit: "mm", current: 10))
        try session.acknowledge(request.id)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(feature)) as? Object)
        var parameters = try XCTUnwrap(payload["parameters"] as? Object)
        parameters["faceWidth"] = 11; payload["parameters"] = parameters
        let args: Object = ["action": "replace", "featureID": feature.id.description, "feature": payload]
        let preview = try await session.propose(request.id, revision: frame.revision,
                                                 steps: [["command": "edit_feature", "arguments": args]],
                                                 operationID: "two", server: server)
        XCTAssertEqual(doc.part.package.manifest.features.first, feature)
        try session.accept(XCTUnwrap(preview.proposalID))
        guard case .spurGear(let edited) = doc.part.package.manifest.features.first?.parameters else {
            return XCTFail("Lost native gear feature")
        }
        XCTAssertEqual(edited.faceWidth, 11)
        XCTAssertEqual(doc.part.package.manifest.features.dropFirst(), frame.part.package.manifest.features.dropFirst())
    }
}
