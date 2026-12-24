import SwiftUI
import XCTest
import MacCadSketch
@testable import MacCad

final class MacPolyLinkTests: XCTestCase {
    // MOD-129, MOD-132, MOD-134. The return can never authorize its own target.
    @MainActor func testReturnReviewIsImmutableAndExternalReplacementsAreProtected() async throws {
        let (doc, _) = try await openExampleDocument("01 First Plate")
        let link = doc.macPoly, root = try temporaryFolder()
        defer { link.stop(); doc.cancelOperations() }
        let url = root.appendingPathComponent("test.cadlink"), reply = root.appendingPathComponent("test.cadreturn")
        try await link.start(.init(url: url), document: doc)
        let source = try XCTUnwrap(link.published?.snapshot)
        let input = try XCTUnwrap(source.inputs.first)
        let model = doc.part.evaluationID, before = doc.bodyAppearance(for: input.id)
        func write(_ change: [String:Any]) throws {
            let object: [String:Any] = ["version":1, "linkID":source.linkID.uuidString,
                "revision":source.revision.uuidString, "edits":[change.merging(["id": input.id.description]) { a,_ in a }]]
            try JSONSerialization.data(withJSONObject:object).write(to:reply)
        }
        try write(["positions":input.positions()])
        do { _ = try await link.inspect(reply, document:doc, tolerance:0.25); XCTFail("Changed a fixed part") }
        catch { XCTAssertTrue(error.localizedDescription.contains("protected")) }
        try write(["finish":["color":[0.5,0.1,1], "metallic":0.4, "roughness":0.3, "opacity":1] as [String:Any]])
        let review = try await link.inspect(reply, document:doc, tolerance:0.25)
        XCTAssertEqual(doc.part.evaluationID, model)
        try Data("replaced".utf8).write(to:reply)
        try await link.apply(review.token, document:doc)
        guard case .custom(let finish) = doc.bodyAppearance(for:input.id) else { return XCTFail("Missing finish") }
        XCTAssertEqual(finish.hex.uppercased(), "#801AFF")
        XCTAssertNil(link.review)
        try await link.publish(doc)
        let saved = try XCTUnwrap(link.published?.snapshot)
        XCTAssertEqual(saved.acceptedRevision,source.revision)
        XCTAssertEqual(saved.acceptedSHA256?.count,64)
        doc.undo()
        XCTAssertEqual(doc.bodyAppearance(for:input.id),before)
        let other = Data("another writer".utf8)
        try other.write(to:url)
        do { try await link.publish(doc); XCTFail("Should stop at another writer") } catch {}
        XCTAssertEqual(try Data(contentsOf:url), other)
        if ProcessInfo.processInfo.environment["MACCAD_LINK_CAPTURE"] != nil { try await capture() }
    }

    @MainActor private func capture() async throws {
        let (doc, _) = try await openExampleDocument("358 Argento II")
        defer { doc.macPoly.stop(); doc.cancelOperations() }
        let size = CGSize(width:910,height:565)
        let host = NSHostingView(rootView: MacPolySheet(document:doc,link:doc.macPoly,close:{})
            .frame(width:size.width,height:size.height).environment(\.colorScheme,.dark))
        let panel = NSPanel(contentRect:CGRect(origin:CGPoint(x:-23000,y:-23000),size:size),
                            styleMask:[.titled],backing:.buffered,defer:false)
        panel.contentView = host
        panel.appearance = NSAppearance(named:.darkAqua)
        panel.setFrameOrigin(NSPoint(x:-23000,y:-23000)); panel.orderBack(nil)
        defer { panel.close() }
        for name in ["setup","connected"] {
            if name == "connected" {
                let url = try temporaryFolder().appendingPathComponent("Argento II.cadlink")
                let palm = try XCTUnwrap(doc.exportScope().visibleBodies.first { $0.label == "Palm rest" })
                try await doc.macPoly.start(.init(url:url,target:palm.id,motion:true), document:doc)
            }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.seconds(3))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
            host.cacheDisplay(in:host.bounds,to:rep)
            let folder = repoRoot.appendingPathComponent(".build/link47")
            try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
            try XCTUnwrap(rep.representation(using:.png, properties:[:])).write(to:folder.appendingPathComponent(name+".png"))
        }
    }
}
