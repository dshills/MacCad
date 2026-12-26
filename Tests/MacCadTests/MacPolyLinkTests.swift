import SwiftUI
import XCTest
import MacCadSketch
@testable import MacCad

final class MacPolyLinkTests: XCTestCase {
    // MOD-162, MOD-165, MOD-167. The return can never authorize its own target.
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
        link.stop()
        try await link.start(.init(url:url), document:doc, resume:true)
        XCTAssertEqual(link.published?.snapshot.linkID, source.linkID)
        XCTAssertNotEqual(link.published?.snapshot.revision, source.revision)
        XCTAssertNil(link.published?.snapshot.target)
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
        for name in ["setup","connected","proposed"] {
            if name == "connected" {
                let url = try temporaryFolder().appendingPathComponent("Argento II.cadlink")
                let palm = try XCTUnwrap(doc.exportScope().visibleBodies.first { $0.label == "Palm rest" })
                try await doc.macPoly.start(.init(url:url,target:palm.id,motion:true), document:doc)
            }
            if name == "proposed" {
                let snap = try XCTUnwrap(doc.macPoly.published?.snapshot)
                let input = try XCTUnwrap(snap.inputs.first { $0.id == snap.target })
                let deck = try XCTUnwrap(snap.inputs.first { $0.name == "Magnesium deck" })
                let mask = try XCTUnwrap(snap.mask)
                var positions = input.positions()
                for i in mask.weights.indices {
                    for j in 0..<3 { positions[i*3+j] += 1.5 * mask.weights[i] * mask.axis[j] }
                }
                let edits: [[String:Any]] = [
                    ["id":input.id.description, "positions":positions],
                    ["id":deck.id.description, "finish":["color":[0.14,0.51,0.56],"metallic":0.67,"roughness":0.32,"opacity":1] as [String:Any]]]
                let reply: [String:Any] = ["linkID":snap.linkID.uuidString,"revision":snap.revision.uuidString,
                                          "version":1,"edits":edits]
                let path = try temporaryFolder().appendingPathComponent("Review.cadreturn")
                try JSONSerialization.data(withJSONObject:reply).write(to:path)
                _ = try await doc.macPoly.inspect(path, document:doc, tolerance:0.25)
            }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for:.seconds(3))
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
            host.cacheDisplay(in:host.bounds,to:rep)
            let folder = repoRoot.appendingPathComponent(".build/macpoly-link-captures")
            try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true)
            try XCTUnwrap(rep.representation(using:.png, properties:[:])).write(to:folder.appendingPathComponent(name+".png"))
        }
    }
}
