import Foundation
import MacCadSketch
import PDFKit
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class AdvancedThreadTests: XCTestCase {
    func testThreadWireKeepsLegacyDefaultsAndValidatesCatalogMode() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacyData = Data(#"{"nominalDiameter":10,"pitch":1.5,"length":48}"#.utf8)
        let legacy = try decoder.decode(ThreadParameters.self, from: legacyData)
        XCTAssertEqual(legacy.hand, .right)
        XCTAssertFalse(legacy.usesAdvancedGeometry)
        XCTAssertNil(legacy.startOffset)
        XCTAssertEqual(legacy.length, 32 * legacy.pitch)
        let legacyRecord = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(legacy)) as? [String: Double])
        XCTAssertEqual(legacyRecord, ["nominalDiameter": 10, "pitch": 1.5, "length": 48])

        let advanced = try ThreadParameters(size: .unfQuarter28, length: 4.5, hand: .left, startOffset: 1.25)
        XCTAssertEqual(advanced.nominalDiameter, 6.35, accuracy: 1e-12)
        XCTAssertEqual(advanced.pitch, 25.4 / 28, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(advanced.catalogPilotDiameter), 5.4102, accuracy: 1e-12)
        XCTAssertEqual(try decoder.decode(ThreadParameters.self, from: encoder.encode(advanced)), advanced)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(advanced)) as? [String: Any])
        var missingOffset = record
        missingOffset.removeValue(forKey: "startOffset")
        var wrongPitch = record
        wrongPitch["pitch"] = 1.27
        var badHand = record
        badHand["hand"] = "reverse"
        var nullOffset = record
        nullOffset["startOffset"] = NSNull()
        for invalid in [missingOffset, wrongPitch, badHand, nullOffset] {
            XCTAssertThrowsError(try decoder.decode(ThreadParameters.self, from: JSONSerialization.data(withJSONObject: invalid)))
        }
        XCTAssertThrowsError(try ThreadParameters(size: .m3, length: 6.5, startOffset: 0))
        XCTAssertThrowsError(try ThreadParameters(size: .m3, length: 2, startOffset: -0.1))
        XCTAssertEqual(try ThreadParameters(size: .m3, length: 2).startOffset, 0)
    }

    func testBothM3HandsRotateTheNativeGrooveAndProduceMatchingLeadIns() async throws {
        let service = geometry
        let stock = try await cylinder(outer: 1.5, depth: 5, using: service)
        let pilot = try await cylinder(outer: 2.75, inner: 1.25, depth: 5, using: service)
        let shaft = try await support(of: stock, diameter: 3, at: 0, using: service)
        let bore = try await support(of: pilot, diameter: 2.5, at: 0, using: service)
        let pitch = 0.5, nominalRadius = 1.5
        let entryEnd = 0.75 + (0.55 + 0.19) * pitch
        let shaftEntry = nominalRadius - (0.613434661 + 0.02) * pitch
        let boreEntry = nominalRadius + (0.04 + 0.02) * pitch
        for hand: ThreadParameters.Hand in [.right, .left] {
            let setup = try ThreadParameters(size: .m3, length: 2, hand: hand, startOffset: 0.75)
            let external = try await service.thread(stock, wall: shaft.wall, start: shaft.rim, parameters: setup, id: CADID())
            let internalThread = try await service.thread(pilot, wall: bore.wall, start: bore.rim, parameters: setup, id: CADID())
            let outer = try await service.properties(of: external)
            let inner = try await service.properties(of: internalThread)
            XCTAssertEqual(outer.solidCount, 1)
            XCTAssertEqual(inner.solidCount, 1)
            XCTAssertEqual(outer.minimum.z, 0, accuracy: 2e-7)
            XCTAssertEqual(outer.maximum.z, 5, accuracy: 2e-7)
            XCTAssertEqual(outer.volume, Double.pi * nominalRadius * nominalRadius * 5 - 2.7731108511 - 2.8485742486, accuracy: 2e-5)
            XCTAssertEqual(inner.volume, Double.pi * (2.75 * 2.75 - 1.25 * 1.25) * 5 - 2.0227749514 - 2.6390081829, accuracy: 2e-5)

            let shaftEntrySlice = try await section(external, at: entryEnd / 2, using: service)
            let boreEntrySlice = try await section(internalThread, at: entryEnd / 2, using: service)
            XCTAssertEqual(shaftEntrySlice.area, Double.pi * shaftEntry * shaftEntry, accuracy: 1e-7)
            XCTAssertEqual(boreEntrySlice.area, Double.pi * (2.75 * 2.75 - boreEntry * boreEntry), accuracy: 1e-7)
            let far = try await section(external, at: 4, using: service)
            XCTAssertEqual(far.area, Double.pi * nominalRadius * nominalRadius, accuracy: 1e-7)

            let z = 0.75 + 0.55 * pitch + 0.7 * pitch
            let externalRadius = nominalRadius - 0.613434661 * pitch / 2
            let internalRadius = (1.25 + nominalRadius + 0.04 * pitch) / 2
            for (solid, radius) in [(external, externalRadius), (internalThread, internalRadius)] {
                let start = try await section(solid, at: z, using: service)
                let advanced = try await section(solid, at: z + pitch / 4, using: service)
                let a = try grooveDirection(in: start, radius: radius)
                let b = try grooveDirection(in: advanced, radius: radius)
                XCTAssertEqual(simd_dot(a, b), 0, accuracy: 0.13)
                let signedTurn = a.x * b.y - a.y * b.x
                XCTAssertEqual(signedTurn, hand == .right ? 1 : -1, accuracy: 0.03)
            }

            let engaged = try await service.transform(external, by: .init(rotation: SIMD3(.pi, 0, 0), translation: SIMD3(0, 0, 0.5)))
            let fit = try await service.clearance(between: engaged, and: internalThread)
            XCTAssertEqual(fit.overlapVolume, 0, accuracy: 1e-8)
        }
    }

    func testCatalogThreadRejectsWrongStockBlockedEntryAndInsufficientRunout() async throws {
        let service = geometry
        let setup = try ThreadParameters(size: .m3, length: 2, startOffset: 0.75)
        let wrongPilot = try await cylinder(outer: 2.75, inner: 1.255, depth: 5, using: service)
        let wrongRim = try await support(of: wrongPilot, diameter: 2.51, at: 0, using: service)
        let thinWall = try await cylinder(outer: 1.515, inner: 1.25, depth: 5, using: service)
        let thinRim = try await support(of: thinWall, diameter: 2.5, at: 0, using: service)
        let shortShaft = try await cylinder(outer: 1.5, depth: 3.1, using: service)
        let shortRim = try await support(of: shortShaft, diameter: 3, at: 0, using: service)
        let blank = try await service.socketHeadFastener(.init(size: .m3, length: 5), id: CADID())
        let shoulder = try await support(of: blank, diameter: 3, at: 0, using: service)
        for (name, solid, rim) in [("wrong tap drill", wrongPilot, wrongRim), ("thin bore wall", thinWall, thinRim),
                                  ("short runout", shortShaft, shortRim), ("buried shoulder", blank, shoulder)] {
            do {
                _ = try await service.thread(solid, wall: rim.wall, start: rim.rim, parameters: setup, id: CADID())
                XCTFail("Expected the catalog build to reject \(name).")
            } catch let error as GeometryFailure {
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
    }

    func testUnifiedFinePilotThreadsAndRoundTripsAsOneSolid() async throws {
        let service = geometry
        let size = HolePreset.Size.unfQuarter28
        let setup = try ThreadParameters(size: size, length: 3 * size.pitch, hand: .left, startOffset: 0)
        let pilotDiameter = try XCTUnwrap(setup.catalogPilotDiameter)
        let pilot = try await cylinder(outer: 5.5, inner: pilotDiameter / 2, depth: 6.5, using: service)
        let rim = try await support(of: pilot, diameter: pilotDiameter, at: 0, using: service)
        let finished = try await service.thread(pilot, wall: rim.wall, start: rim.rim, parameters: setup, id: CADID())
        let original = try await service.properties(of: pilot)
        let threaded = try await service.properties(of: finished)
        XCTAssertEqual(threaded.solidCount, 1)
        XCTAssertLessThan(threaded.volume, original.volume)
        let imported = try await roundTripSTEP(finished, named: "Quarter-28 UNF pilot.step", geometry: service)
        let roundTrip = try await service.properties(of: imported)
        XCTAssertEqual(roundTrip.solidCount, 1)
        XCTAssertEqual(roundTrip.volume, threaded.volume, accuracy: 0.005)
        for axis in 0..<3 {
            XCTAssertEqual(roundTrip.minimum[axis], threaded.minimum[axis], accuracy: 1e-6)
            XCTAssertEqual(roundTrip.maximum[axis], threaded.maximum[axis], accuracy: 1e-6)
        }
    }

    @MainActor func testNativeCatalogThreadReplaysNamedOffsetAndVerifiesTheRelievedDrawingRim() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func setback(_ value: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "thread_setback", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([setback(0.75)], in: history)
        let profile = try Feature.sketch(.circle(center: .zero, radius: 1.5, positioned: true))
        try await append([profile, Feature.extrude(profile.id, distance: 5)], to: history)
        let stock = try firstBody(in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectBody(stock.id)
        document.beginCommand(.thread)
        let request = try XCTUnwrap(document.threadWallRequest)
        await document.loadThreadRims(request)
        let rim = try XCTUnwrap(document.threadRimChoices.max { $0.center.z < $1.center.z })
        document.setThreadReference(.rim, key: rim.key)
        document.setThreadSize(.m3)
        document.setThreadHand(.left)
        let draft = try XCTUnwrap(document.command)
        let length = try XCTUnwrap(document.numericInput(.threadLength, for: draft))
        let offset = try XCTUnwrap(document.numericInput(.threadStartOffset, for: draft))
        await document.previewCommand {
            length.setText("2 mm", in: &$0)
            offset.setText("thread_setback", in: &$0)
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.id, stock.id)
        await document.changeAndWait { offset.setText("4 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.changeAndApply { offset.setText("thread_setback", in: &$0) }
        let committed = try XCTUnwrap(document.selectedRecord)
        let result = try document.firstBody()
        guard case .thread(let saved) = committed.parameters else { return XCTFail("Expected modeled Thread.") }
        XCTAssertEqual(saved.size, .m3)
        XCTAssertEqual(saved.hand, .left)
        XCTAssertEqual(saved.startOffset, 0.75)
        XCTAssertEqual(committed.expressions.map(\.field), [.threadStartOffset])
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(committed.inputs, [.target(stock.version), .face(stock.version, request.wall), .edge(stock.version, rim.key)])

        let sheet = try await ShopDrawingSheet.prepare(for: result, named: "Left-hand catalog shaft", sectionFraction: 0.5,
                                                       in: document.part, geometry: service)
        let note = try XCTUnwrap(sheet.threads.first)
        let entry = try XCTUnwrap(note.entry)
        XCTAssertNil(note.issue)
        XCTAssertEqual(entry.center.z, 5, accuracy: 1e-7)
        XCTAssertEqual(entry.radius, 1.5 - (0.613434661 + 0.02) * 0.5, accuracy: 1e-6)
        let placedNote = note.placed(by: .init(rotation: simd_quatd(angle: 0, axis: SIMD3(0, 0, 1)), translation: SIMD3(0, 0, 10)))
        XCTAssertEqual(try XCTUnwrap(placedNote.entry).center.z, 15, accuracy: 1e-7)
        XCTAssertTrue(placedNote.lines.contains { $0.contains("13.975 mm") }, "\(placedNote.lines)")
        let drawing = try ShopDrawingPDF.render(sheet)
        XCTAssertTrue(drawing.issues.isEmpty, drawing.issues.joined(separator: "\n"))
        let proofSheet = XCTAttachment(data: drawing.data, uniformTypeIdentifier: "com.adobe.pdf")
        proofSheet.name = "Left-hand M3 shaft with entry relief and named offset"
        proofSheet.lifetime = .keepAlways
        add(proofSheet)
        let pdf = try XCTUnwrap(PDFDocument(data: drawing.data)?.page(at: 0)?.string)
        XCTAssertTrue(pdf.contains("M3 × 0.5") && pdf.contains("Left-hand"), pdf)
        XCTAssertTrue(pdf.contains("0.75 mm") && pdf.contains("3.975 mm"), pdf)

        var edited = document.part.package.manifest
        edited.setParameters([try setback(0.95)])
        document.beginParameterEditing()
        await document.previewParametersAndWait(edited)
        XCTAssertTrue(document.canApplyParameterPreview(edited), document.error ?? "")
        document.applyParameterPreview(edited)
        let moved = try document.firstBody()
        XCTAssertEqual(moved.version, result.version)
        XCTAssertLessThan(moved.scene.properties.volume, result.scene.properties.volume)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.volume, result.scene.properties.volume, accuracy: 1e-6)
        document.redo()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Named catalog thread.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, moved.version)
        let replayed = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == committed.id })
        guard case .thread(let rebuilt) = replayed.parameters else { return XCTFail("Expected saved Thread.") }
        XCTAssertEqual(rebuilt.startOffset, 0.95)
        XCTAssertEqual(rebuilt.hand, .left)
        let receiving = makeHistory(geometry: service)
        let insertion = try await receiving.prepareNativeInsertion(reopened.part, selection: .all)
        try receiving.commit(insertion)
        let inserted = try XCTUnwrap(receiving.current.package.manifest.features.last)
        guard case .thread(let copied) = inserted.parameters else { return XCTFail("Expected an editable inserted Thread.") }
        XCTAssertEqual(copied, rebuilt)
        XCTAssertNotEqual(try firstBody(in: receiving).id, moved.id)
        XCTAssertEqual(try firstBody(in: receiving).scene.properties.volume, moved.scene.properties.volume, accuracy: 1e-6)

        let copies = makeHistory(geometry: service)
        copies.open(reopened.part)
        let mirror = try await add(.bodyMirror(.init(offset: 6)), inputs: [.target(moved.version), .datum(.yz)], to: copies)
        let mirrored = try bodyFor(mirror.id, in: copies)
        let mirroredNotes = try await ShopDrawingThread.resolve(for: mirrored, in: copies.current, using: service)
        let reflected = try XCTUnwrap(mirroredNotes.first)
        XCTAssertNil(reflected.issue)
        XCTAssertTrue(reflected.lines.contains { $0.contains("Right-hand") }, "\(reflected.lines)")
        let reflectedRim = try XCTUnwrap(reflected.entry)
        XCTAssertEqual(reflectedRim.center.x, 12, accuracy: 1e-7)

        let notchProfile = try await add(Feature.rectSketch(Point2(1.28, -0.2), Point2(1.8, 0.2)), to: copies)
        let notch = try await add(Feature.extrude(notchProfile.id, distance: 0.5, mode: .cut,
                                                  extraInputs: [.target(moved.version)]), to: copies)
        let notched = try bodyFor(notch.id, in: copies)
        let kept = try await ShopDrawingThread.resolve(for: notched, in: copies.current, using: service)
        let retainedNote = try XCTUnwrap(kept.first)
        XCTAssertNil(retainedNote.issue, retainedNote.issue ?? "")
        XCTAssertTrue(retainedNote.lines.contains { $0.contains("Left-hand") }, "\(retainedNote.lines)")

        let checked = copies.current
        let intersectingProfile = try await add(Feature.rectSketch(Point2(1.28, -0.2), Point2(1.8, 0.2), offset: 2.5), to: copies)
        let intersectingCut = try await add(Feature.extrude(intersectingProfile.id, distance: 0.5, mode: .cut,
                                                            extraInputs: [.target(notched.version)]), to: copies)
        let damaged = try bodyFor(intersectingCut.id, in: copies)
        let damagedNotes = try await ShopDrawingThread.resolve(for: damaged, in: copies.current, using: service)
        let damagedNote = try XCTUnwrap(damagedNotes.first)
        XCTAssertNotNil(damagedNote.issue)
        XCTAssertTrue(damagedNote.lines.isEmpty)
        copies.open(checked)

        let split = try await add(.bodySplit(.init(offset: 2.2, result: .keepPositive)),
                                  inputs: [.target(notched.version), .datum(.xy)], to: copies)
        let trimmed = try bodyFor(split.id, in: copies)
        let trimmedNotes = try await ShopDrawingThread.resolve(for: trimmed, in: copies.current, using: service)
        let stale = try XCTUnwrap(trimmedNotes.first)
        XCTAssertNotNil(stale.issue)
        XCTAssertTrue(stale.lines.isEmpty)
    }

    private func cylinder(outer: Double, inner: Double? = nil, depth: Double, using service: GeometryService) async throws -> Solid {
        var draft = try SketchDraft.circle(center: .zero, radius: outer, positioned: true)
        if let inner { draft.entities.append(SketchEntity(.circle(center: .zero, radius: inner))) }
        let solids = try await service.extrude(draft, frame: SketchFrame(.xy), distance: depth)
        return try XCTUnwrap(solids.first?.solid)
    }

    private func support(of solid: Solid, diameter: Double, at z: Double,
                         using service: GeometryService) async throws -> (wall: String, rim: String) {
        let mesh = try await service.mesh(for: solid)
        for ordinal in mesh.cylindricalFaceKeys.sorted() {
            let wall = try XCTUnwrap(mesh.faceReferences[ordinal])
            let actual = try await service.diameter(of: solid, key: wall, source: .face)
            guard abs(actual - diameter) <= 1e-7 else { continue }
            let rims = Set(try await service.threadRims(solid, wall: wall))
            let edge = try XCTUnwrap(mesh.circularEdges.first { rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - z) <= 1e-7 })
            return (wall, try XCTUnwrap(mesh.edgeReferences[edge.key]))
        }
        throw GeometryFailure(.reference, "Expected an exact shaft or pilot-bore cylinder.")
    }

    private func section(_ solid: Solid, at z: Double, using service: GeometryService) async throws -> SectionSurface {
        let slice = try await service.section(of: solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
        return try XCTUnwrap(slice)
    }

    private func grooveDirection(in section: SectionSurface, radius: Double) throws -> SIMD2<Double> {
        let mesh = section.mesh
        let points = mesh.vertices.map { vertex -> SIMD2<Double> in
            let world = mesh.worldPoint(vertex.position)
            return SIMD2(world.x, world.y)
        }
        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
        let triangles = stride(from: 0, to: mesh.indices.count, by: 3).map { index in
            (points[Int(mesh.indices[index])], points[Int(mesh.indices[index + 1])], points[Int(mesh.indices[index + 2])])
        }
        let sites = 96
        var groove = SIMD2<Double>.zero
        var count = 0
        for index in 0..<sites {
            let angle = 2 * Double.pi * Double(index) / Double(sites)
            let direction = SIMD2(cos(angle), sin(angle))
            let point = radius * direction
            let inMaterial = triangles.contains { a, b, c in
                guard abs(cross(b - a, c - a)) > 1e-12 else { return false }
                let signs = [cross(b - a, point - a), cross(c - b, point - b), cross(a - c, point - c)]
                return signs.allSatisfy { $0 >= -1e-10 } || signs.allSatisfy { $0 <= 1e-10 }
            }
            if !inMaterial { groove += direction; count += 1 }
        }
        guard count > 0, count < sites, simd_length(groove) > 1 else {
            throw SketchError.invalid("Expected one localized thread groove in the native section.")
        }
        return simd_normalize(groove)
    }
}
