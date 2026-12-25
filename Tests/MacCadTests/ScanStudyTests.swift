import AppKit
import SwiftUI
import Foundation
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class ScanStudyTests: XCTestCase {
    // MOD-135, MOD-137. Stable measurement IDs survive renames and missing
    // inputs do not silently retarget a different dimension.
    func testMeasurementBindingAndObservationPersistence() throws {
        let obs = try ScanObservation(name:"Shoe",points:[[0,0,0],[3,0,0],[0,5,0]],triangles:[[0,1,2]])
        var manifest = PartManifest(occt:"8.0.2")
        var study = ScanStudy()
        study.scan = obs
        study.trials.append(.init(targetMM:0.4,measuredMM:0.28))
        manifest.scanStudy = study
        var request = ScanStudio()
        request.action = .link; request.parameter = "span"; request.axis = .x; request.offsetMM = 0.5
        XCTAssertEqual(try request.update(&manifest)["span"],3.5)
        try manifest.renameParameter("span",to:"jaw")
        manifest = try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(manifest))
        XCTAssertEqual(manifest.scanStudy?.scan,obs)
        let trial = try XCTUnwrap(manifest.scanStudy?.trials.first)
        XCTAssertEqual(trial.correctionMM,0.12,accuracy:1e-9)
        request.action = .refresh; request.parameter = ""
        XCTAssertEqual(try request.update(&manifest)["jaw"],3.5)
        manifest.scanStudy?.scan = nil
        XCTAssertThrowsError(try request.update(&manifest))
        request.action = .unlink; request.parameter = "jaw"
        _ = try request.update(&manifest)
        XCTAssertEqual(try manifest.parameterValues()["jaw"]?.value,3.5)
        XCTAssertThrowsError(try ScanObservation(name:"Invalid",points:obs.points,triangles:[[0,1,3]]))
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(obs)) as? [String:Any])
        wire["xyz64LE"] = "AA=="
        XCTAssertThrowsError(try JSONDecoder().decode(ScanObservation.self,from:JSONSerialization.data(withJSONObject:wire)))
    }

    // MOD-138…140. Build actual solids, not just sketches or a preview image.
    @MainActor func testPocketCouponAndCorrection() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var r = ScanStudio()
        r.action = .load; r.path = examplesDirectory.appendingPathComponent("references/360-shoe.obj")
        _ = try await r.run(doc)
        XCTAssertNil(doc.part.package.manifest.scanStudy)
        r.preview = false
        _ = try await r.run(doc)
        r.action = .coupon
        let coupon = try await r.run(doc)
        let v = try XCTUnwrap(coupon.volumeMM3)
        XCTAssertGreaterThan(v,0)
        r.action = .sleeve; r.preview = true
        let sleeve = try await r.run(doc)
        XCTAssertEqual(try XCTUnwrap(sleeve.volumeMM3),4*v,accuracy:1e-5)
        XCTAssertEqual(doc.part.bodies.count,1)
        r.action = .pocket
        let pocket = try await r.run(doc)
        XCTAssertGreaterThan(try XCTUnwrap(pocket.volumeMM3),4*v + 60*38*2)
        XCTAssertEqual(pocket.features.count,3)
        r.action = .record; r.targetMM = 0.25; r.measuredMM = 0.1; r.preview = false
        _ = try await r.run(doc)
        r.action = .coupon; r.useCorrection = true
        let adjusted = try await r.run(doc)
        XCTAssertGreaterThan(try XCTUnwrap(adjusted.volumeMM3),v)
        XCTAssertEqual(doc.part.bodies.count,2)
        doc.undo()
        XCTAssertEqual(doc.part.bodies.count,1)
        XCTAssertEqual(doc.part.package.manifest.scanStudy?.trials.count,1)
    }

    // MOD-135. Exercise the actual sheet on a disposable scan. Capture using
    // AppKit so that this check also works on a background test host.
    @MainActor func testScanWorkspaceShowsEmbeddedShoe() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var request = ScanStudio()
        request.action = .load; request.preview = false
        request.path = examplesDirectory.appendingPathComponent("references/360-shoe.obj")
        _ = try await request.run(doc)
        let host = NSHostingView(rootView:ScanStudioPanel(document:doc,close:{ nil }).environment(\.colorScheme, .dark))
        let window = NSPanel(contentRect:NSRect(x:-26000,y:-26000,width:1100,height:730),
                              styleMask:.titled,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named:.darkAqua)
        window.contentView = host
        defer { window.close() }
        window.setFrameOrigin(NSPoint(x:-26000,y:-26000))
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        if ProcessInfo.processInfo.environment["MACCAD_SCAN_CAPTURE"] != nil {
            try await Task.sleep(for:.milliseconds(350))
        }
        let image = try host.capturePNGData()
        XCTAssertGreaterThan(image.count,10000)
        XCTAssertLessThanOrEqual(host.fittingSize.width,1100)
        if ProcessInfo.processInfo.environment["MACCAD_SCAN_CAPTURE"] != nil {
            try image.write(to:repoRoot.appendingPathComponent(".build/scan-studio.png"))
        }
    }
}
