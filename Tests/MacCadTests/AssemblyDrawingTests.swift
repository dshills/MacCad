import AppKit
import MacCadCore
import PDFKit
import SwiftUI
import XCTest
@testable import MacCad

final class AssemblyDrawingTests: XCTestCase {
    @MainActor
    func testExactAssemblyCannotReuseSampledLinework() async throws {
        let url = try temporaryFolder().appendingPathComponent("Capella.maccad")
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("Examples/217 Capella Bearing Carrier.maccad"), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        var layout = AssemblyDrawingSettings()
        let sampled = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout)
        layout.hiddenEdges = true
        XCTAssertThrowsError(try layout.validate())
        layout.quality = .exact
        layout.projection = .firstAngle
        XCTAssertThrowsError(try sampled.render(layout, title: "Stale"))
        let exact = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout, reusing: sampled)
        XCTAssertFalse(try XCTUnwrap(exact.hidden[.top]).isEmpty)
        XCTAssertNotEqual(exact.views[.front], sampled.views[.front])
        let pdf = try exact.render(layout, title: "Exact")
        let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(page.contains("FIRST ANGLE"))
        XCTAssertTrue(page.contains("EXACT HLR"))
        XCTAssertEqual(try JSONDecoder().decode(AssemblyDrawingSettings.self, from: JSONEncoder().encode(layout)), layout)
    }

    @MainActor
    func testFaceDimensionFollowsPlacedPlanesAndRejectsLostReferences() async throws {
        let url = try temporaryFolder().appendingPathComponent("Capella.maccad")
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("Examples/217 Capella Bearing Carrier.maccad"), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        typealias Layout = AssemblyDrawingSettings
        func top(_ name: String) async throws -> Layout.Auxiliary {
            let id = try XCTUnwrap(doc.part.package.manifest.bodies.first { $0.name == name }?.id)
            let body = try XCTUnwrap(doc.part.visibleBodies.first { $0.id == id })
            let mesh = body.scene.mesh
            for index in mesh.persistentPlanarFaceOrdinals.sorted() {
                let reference = try XCTUnwrap(mesh.faceReferences[index])
                let plane = try await doc.geometry.planarFaceCentroid(of: reference, on: body.scene.solid)
                if plane.normal.z > 0.999999 { return .init(bodyID: id, face: reference) }
            }
            throw ShopDrawingError.message("No top plane on \(name).")
        }
        let first = try await top("Carrier"), second = try await top("Index ring")
        var layout = Layout()
        layout.faceDimensions = [.init(first: first, second: second)]
        layout.quality = .exact
        layout.hiddenEdges = true
        layout.projection = .firstAngle
        XCTAssertTrue(doc.saveAssemblyDrawing(layout), doc.error ?? "")
        let drawing = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout)
        let spacing = try XCTUnwrap(drawing.spacings[0], drawing.spacingIssues[0] ?? "")
        layout.cloudBaseline = drawing.snapshot
        XCTAssertTrue(drawing.changes(from: drawing.snapshot).changed.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: drawing.render(layout, title: "Capella Bearing Carrier").data))
        if let folder = ProcessInfo.processInfo.environment["MACCAD_PRODUCTION_SHOT"] {
            let out = URL(fileURLWithPath: folder)
            try await capture(doc, to: out, sheet: 0)
            try XCTUnwrap(pdf.dataRepresentation()).write(to: out.appendingPathComponent("spacing.pdf"))
            let image = try XCTUnwrap(pdf.page(at: 2)).thumbnail(of: CGSize(width: 1200, height: 840), for: .mediaBox)
            let pixels = NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))
            try XCTUnwrap(pixels?.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("spacing.png"))
        }
        XCTAssertTrue(try XCTUnwrap(pdf.page(at: 2)?.string).contains("Index ring"))
        var joints = doc.part.package.manifest.assemblyJoints
        let lift = try XCTUnwrap(joints.firstIndex { $0.name == "Index lift" })
        joints[lift] = try joints[lift].withPosition(2)
        doc.beginAssemblyMotion()
        doc.previewAssemblyMotion(joints)
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.canApplyAssemblyMotion(joints), doc.error ?? "")
        doc.applyAssemblyMotion()
        await doc.waitUntilIdle()
        let moved = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout, reusing: drawing)
        let delta = try XCTUnwrap(moved.spacings[0]).distance - spacing.distance
        XCTAssertEqual(delta, 2, accuracy: 1e-7)
        XCTAssertTrue(moved.changes(from: drawing.snapshot).changed.contains(second.bodyID))
        let revised = try XCTUnwrap(PDFDocument(data: moved.render(layout, title: "Lifted").data))
        XCTAssertTrue(try XCTUnwrap(revised.page(at: 0)?.string).contains("NEW OR CHANGED"))
        layout.faceDimensions = [.init(first: first, second: .init(bodyID: second.bodyID, face: "missing"))]
        let broken = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout, reusing: moved)
        XCTAssertThrowsError(try broken.render(layout, title: "Invalid dimension"))
        let preview = try broken.render(layout, title: "Repair", preview: true)
        XCTAssertTrue(try XCTUnwrap(preview.issues.first).contains("D1"))
        layout.faceDimensions = [.init(first: second, second: first), .init(first: first, second: second)]
        XCTAssertThrowsError(try layout.validate())
    }

    @MainActor
    func testOffsetSectionCombinesOnlyTheRelevantHalfOfEachCut() async throws {
        let url = try temporaryFolder().appendingPathComponent("Capella.maccad")
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("Examples/217 Capella Bearing Carrier.maccad"), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        var layout = AssemblyDrawingSettings()
        layout.stationMM = 0
        let straight = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout)
        var radial = layout
        radial.alignment = .init(pivotXMM: 0, angleDegrees: 45)
        let aligned = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: radial, reusing: straight)
        let labels = aligned.items.filter(\.intersects).map(\.name)
        XCTAssertTrue(labels.contains("West screw"))
        XCTAssertFalse(labels.contains("East screw"))
        let spindle = try XCTUnwrap(aligned.items.first { $0.name == "Spindle" })
        let mesh = try XCTUnwrap(spindle.second)
        XCTAssertTrue(mesh.vertices.allSatisfy {
            let p = mesh.worldPoint($0.position)
            return abs(p.x - p.y) < 0.00001
        })
        let pages = try XCTUnwrap(PDFDocument(data: aligned.render(radial, title: "Aligned").data))
        XCTAssertTrue(try XCTUnwrap(pages.page(at: 1)?.string).contains("RADIAL DISTANCES PRESERVED"))
        XCTAssertEqual(try JSONDecoder().decode(AssemblyDrawingSettings.self, from: JSONEncoder().encode(radial)), radial)
        radial.alignment?.angleDegrees = -45
        let opposite = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: radial, reusing: aligned)
        let oppositeMesh = try XCTUnwrap(opposite.items.first { $0.id == spindle.id }?.second)
        XCTAssertTrue(oppositeMesh.vertices.allSatisfy {
            let p = oppositeMesh.worldPoint($0.position)
            return abs(p.x + p.y) < 0.00001
        })
        radial.alignment?.angleDegrees = 0
        XCTAssertThrowsError(try radial.validate())
        var shorter = layout
        shorter.revolved = true
        shorter.breakRange = .init(lowerMM: -17, upperMM: 17)
        let issued = try straight.render(shorter, title: "Carrier")
        let broken = try XCTUnwrap(PDFDocument(data: issued.data))
        XCTAssertTrue(try XCTUnwrap(broken.page(at: 0)?.string).contains("REVOLVED"))
        XCTAssertTrue(try XCTUnwrap(broken.page(at: 1)?.string).contains("OMITTED INTERVAL"))
        XCTAssertEqual(try JSONDecoder().decode(AssemblyDrawingSettings.self, from: JSONEncoder().encode(shorter)), shorter)
        shorter.additionalSections = [.init(id: "C", axis: .x, revolved: true)]
        XCTAssertThrowsError(try shorter.validate())
        shorter.additionalSections = nil
        shorter.breakRange = .init(lowerMM: -100, upperMM: 17)
        XCTAssertThrowsError(try straight.render(shorter, title: "No left material"))
        let lanes = AssemblyDrawing.labelLanes([99,100,99,-100,-99], limit: 100).sorted()
        XCTAssertTrue(zip(lanes, lanes.dropFirst()).allSatisfy { $1 - $0 >= 14 })
        XCTAssertEqual(lanes.first, -100)
        XCTAssertEqual(lanes.last, 100)
        layout.jog = .init(splitMM: 0, stationMM: 8)
        let bent = try await AssemblyDrawing.prepare(for: doc.part, geometry: doc.geometry, settings: layout, reusing: straight)
        XCTAssertThrowsError(try straight.render(layout, title: "Wrong section"))
        let cut = try XCTUnwrap(bent.cuts.first)
        let names = cut.items.filter(\.intersects).map(\.name)
        XCTAssertTrue(names.contains("West screw"))
        XCTAssertFalse(names.contains("East screw"))
        let pdf = try XCTUnwrap(PDFDocument(data: bent.render(layout, title: "Bent").data))
        XCTAssertTrue(try XCTUnwrap(pdf.page(at: 1)?.string).contains("SPLIT X"))
        layout.cloudBaseline = bent.snapshot
        layout.quality = .exact
        layout.hiddenEdges = true
        layout.organization = "Capella"
        XCTAssertEqual(try JSONDecoder().decode(AssemblyDrawingSettings.self, from: JSONEncoder().encode(layout)), layout)
        let preset = AssemblyDrawing.Template(layout)
        let derived = try preset.applied(to: .init())
        XCTAssertEqual(derived.quality, .exact)
        XCTAssertEqual(derived.organization, layout.organization)
        XCTAssertNil(derived.jog)
        XCTAssertNil(derived.cloudBaseline)
    }

    @MainActor
    func testCapellaSectionTracksJointAndPersistsDetail() async throws {
        let root = repoRoot, url = try temporaryFolder().appendingPathComponent("Capella.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/217 Capella Bearing Carrier.maccad"), to: url)
        let document = try await openDocument(at: url)
        defer { document.cancelOperations() }
        let previous = try XCTUnwrap(document.part.package.manifest.assemblyDrawing)
        XCTAssertEqual(previous.detailBodyID, document.part.package.manifest.bodies.first { $0.name == "East screw" }?.id)
        let sleeve = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.name == "Bearing sleeve" }?.id)
        XCTAssertEqual(previous.sections.map(\.id), ["A", "C"])
        XCTAssertEqual(previous.sections.last?.detailBodyID, sleeve)
        if let folder = ProcessInfo.processInfo.environment["MACCAD_ASSEMBLY_SHOT"] {
            try await capture(document, to: URL(fileURLWithPath: folder))
            let drawing = try await AssemblyDrawing.prepare(for: document.part, geometry: document.geometry, settings: previous)
            let pdf = try drawing.render(previous, title: "Capella")
            try pdf.data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("capella.pdf"))
        }
        var layout = previous
        layout.offsets["height"] = 3
        XCTAssertTrue(document.saveAssemblyDrawing(layout), document.error ?? "")
        document.undo()
        XCTAssertEqual(document.part.package.manifest.assemblyDrawing, previous)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.assemblyDrawing, layout)
        let saved = await document.savePart(to: url).value
        XCTAssertTrue(saved, document.error ?? "")
        let reopened = try await openDocument(at: url)
        defer { reopened.cancelOperations() }
        let restored = try XCTUnwrap(reopened.part.package.manifest.assemblyDrawing)
        XCTAssertEqual(restored, layout)
        let drawing = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: restored)
        XCTAssertEqual(drawing.items.count, 9)
        XCTAssertEqual(drawing.items.filter { $0.cut != nil }.count, 9)
        XCTAssertEqual(drawing.cuts[1].cutBodyIDs.count, 7)
        XCTAssertFalse(drawing.cuts[1].cutBodyIDs.contains(try XCTUnwrap(previous.detailBodyID)))
        XCTAssertEqual(drawing.size.x, 84, accuracy: 0.001)
        let pdf = try drawing.render(restored, title: "Test"), sheets = try XCTUnwrap(PDFDocument(data: pdf.data))
        XCTAssertEqual(sheets.pageCount, 8)
        let face = try XCTUnwrap(drawing.auxiliary)
        XCTAssertEqual(face.name, "East screw"); XCTAssertGreaterThan(abs(face.normal.x), 0.1)
        XCTAssertGreaterThan(abs(face.normal.y), 0.1); XCTAssertEqual(face.normal.z, 0, accuracy: 1e-8)
        XCTAssertEqual(face.span.x, 5 / sqrt(3.0), accuracy: 1e-5); XCTAssertEqual(face.span.y, 3, accuracy: 1e-5)
        XCTAssertEqual(face.bounds.midX, 0, accuracy: 1e-8); XCTAssertEqual(face.bounds.midY, 0, accuracy: 1e-8)
        XCTAssertTrue(try XCTUnwrap(sheets.page(at: 5)?.string).contains("TRUE SHAPE"))
        for (index, label) in ["General arrangement", "SEE SHEET 3", "East screw", "SEE SHEET 5", "Bearing sleeve",
                               "Auxiliary view", "Component register", try XCTUnwrap(layout.revisions.last).change].enumerated() {
            let text = try XCTUnwrap(sheets.page(at: index)?.string)
            XCTAssertTrue(text.contains(label), text); XCTAssertTrue(text.contains(restored.number))
        }
        var joints = reopened.part.package.manifest.assemblyJoints
        let lift = try XCTUnwrap(joints.firstIndex { $0.name == "Index lift" })
        joints[lift] = try joints[lift].withPosition(2)
        reopened.beginAssemblyMotion()
        reopened.previewAssemblyMotion(joints)
        await reopened.waitUntilIdle()
        XCTAssertTrue(reopened.canApplyAssemblyMotion(joints), reopened.error ?? "")
        reopened.applyAssemblyMotion()
        await reopened.waitUntilIdle()
        XCTAssertEqual(reopened.part.package.manifest.assemblyDrawing, restored)
        let moved = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: restored, reusing: drawing)
        let before = try XCTUnwrap(drawing.items.first { $0.name == "Index ring" })
        let after = try XCTUnwrap(moved.items.first { $0.id == before.id })
        XCTAssertEqual(after.center.z + moved.origin.z - before.center.z - drawing.origin.z, 2, accuracy: 0.0001)
        XCTAssertNotEqual(moved.views[.front], drawing.views[.front])
        XCTAssertNotEqual(moved.revision, drawing.revision)
        let updated = try XCTUnwrap(PDFDocument(data: moved.render(restored, title: "Updated").data))
        let register = try XCTUnwrap(updated.page(at: 6)?.string)
        XCTAssertTrue(register.contains("12.3"), register)
        XCTAssertFalse(try XCTUnwrap(sheets.page(at: 6)?.string).contains("12.3"))
        XCTAssertNotEqual(drawing.auxiliary?.context, moved.auxiliary?.context)
        var lost = restored
        lost.auxiliary = .init(bodyID: sleeve, face: "shape/missing")
        XCTAssertThrowsError(try moved.render(lost, title: "Stale projection"))
        let stale = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: lost, reusing: moved)
        XCTAssertThrowsError(try stale.render(lost, title: "Missing face"))
        let damaged = try stale.render(lost, title: "Repair", preview: true)
        XCTAssertEqual(damaged.issues.count, 1); XCTAssertTrue(damaged.issues[0].contains("Auxiliary"))
        let preview = try XCTUnwrap(PDFDocument(data: damaged.data))
        XCTAssertTrue(try XCTUnwrap(preview.page(at: 5)?.string).contains("PREVIEW ONLY"))
        XCTAssertTrue(try XCTUnwrap(preview.page(at: 6)?.string).contains("Component register"))
        var log = restored
        log.revisions = (1...21).map { index in
            var entry = layout.revisions[0]
            entry.code = "R\(index)"
            return entry
        }
        let paged = try XCTUnwrap(PDFDocument(data: moved.render(log, title: "Continued").data))
        XCTAssertEqual(paged.pageCount, 9); XCTAssertTrue(try XCTUnwrap(paged.page(at: 8)?.string).contains("R21"))
        var miss = restored
        miss.axis = .x
        miss.additionalSections = nil
        XCTAssertThrowsError(try moved.render(miss, title: "Outdated cut cache"))
        let transverse = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: miss, reusing: moved)
        XCTAssertThrowsError(try transverse.render(miss, title: "Missing screw"))
        miss.detailBodyID = nil
        miss.revisions = []
        XCTAssertEqual(PDFDocument(data: try transverse.render(miss, title: "Cross section").data)?.pageCount, 4)

        reopened.setBodyVisibility(false, for: [sleeve])
        let hidden = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: restored, reusing: moved)
        XCTAssertThrowsError(try hidden.render(restored, title: "Hidden sleeve"))
        let partial = try hidden.render(restored, title: "Review only", preview: true)
        XCTAssertEqual(partial.issues.count, 1); XCTAssertTrue(partial.issues[0].contains("Detail D"))
        let review = try XCTUnwrap(PDFDocument(data: partial.data))
        XCTAssertTrue(try XCTUnwrap(review.page(at: 2)?.string).contains("East screw"))
        XCTAssertTrue(try XCTUnwrap(review.page(at: 4)?.string).contains("PREVIEW ONLY"))
        var repaired = restored
        repaired.additionalSections?[0].detailBodyID = nil
        let refreshed = try hidden.render(repaired, title: "Repaired")
        XCTAssertEqual(PDFDocument(data: refreshed.data)?.pageCount, 7)
    }

    func testAuxiliaryArcDimensionsIncludeInteriorExtremaAcrossZero() {
        let bounds = AssemblyDrawing.Auxiliary.extent([
            .arc(center: .zero, radius: 20, startAngle: .pi / 3, sweep: -.pi / 2)
        ])
        XCTAssertEqual(bounds.maxX, 20, accuracy: 1e-9); XCTAssertEqual(bounds.minX, 10, accuracy: 1e-9)
        XCTAssertEqual(bounds.maxY, 10 * sqrt(3), accuracy: 1e-9); XCTAssertEqual(bounds.minY, -10, accuracy: 1e-9)
    }

    func testRejectsUnsafeOffsetsAndDuplicateRevisions() throws {
        var layout = AssemblyDrawingSettings()
        layout.offsets["width"] = 7
        XCTAssertThrowsError(try layout.validate())
        layout.offsets = [:]
        var row = AssemblyDrawingSettings.Revision()
        row.code = "A"
        row.date = "2026-12-14"
        row.author = "QA"
        row.change = "First issue"
        layout.revisions = [row]
        row.code = " a "
        layout.revisions.append(row)
        XCTAssertThrowsError(try layout.validate())
    }

    func testSectionIdentityAndLegacyLayout() throws {
        let old = #"{"title":"","number":"","organization":"","drawnBy":"","checkedBy":"","axis":"y","fraction":0.5,"offsets":{},"revisions":[]}"#
        var layout = try JSONDecoder().decode(AssemblyDrawingSettings.self, from: Data(old.utf8))
        XCTAssertEqual(layout, AssemblyDrawingSettings())
        let cross = AssemblyDrawingSettings.Section(id: "E", axis: .x)
        layout.additionalSections = [.init(id: "C", axis: .z), cross]
        layout.additionalSections?.removeFirst()
        XCTAssertEqual(layout.sections.map(\.detailID), ["B", "F"])
        try layout.validate()
        for invalid in [cross, .init(id: "A", axis: .z), .init(id: "D", axis: .z),
                        .init(id: "C", axis: .x, fraction: -1), .init(id: "C", axis: .y, offsets: ["height": 3])] {
            layout.additionalSections = [cross, invalid]
            XCTAssertThrowsError(try layout.validate())
        }
    }

    @MainActor
    private func capture(_ document: SceneDocument, to folder: URL, sheet: Int = 5) async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1460, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AssemblyDrawingPanel(document: document).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .seconds(2))
        host.layoutSubtreeIfNeeded()
        // PDFKit draws tiles outside cacheDisplay. Use the current native page for that layer.
        func findPDF(_ view: NSView) -> PDFView? {
            if let pdf = view as? PDFView { return pdf }
            for child in view.subviews {
                if let pdf = findPDF(child) { return pdf }
            }
            return nil
        }
        let viewer = try XCTUnwrap(findPDF(host)), page = try XCTUnwrap(viewer.document?.page(at: sheet))
        viewer.go(to: page)
        try await Task.sleep(for: .milliseconds(250))
        let slot = try XCTUnwrap(viewer.superview)
        let frame = NSImageView(frame: viewer.convert(viewer.convert(page.bounds(for: .mediaBox), from: page), to: slot))
        frame.imageScaling = .scaleAxesIndependently
        frame.image = page.thumbnail(of: CGSize(width: 3000, height: 2100), for: .mediaBox)
        slot.addSubview(frame, positioned: .above, relativeTo: viewer)
        defer { frame.removeFromSuperview() }
        try host.capturePNGData().write(to: folder.appendingPathComponent("panel.png"))
    }
}
