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

    // MOD-169. The third pick fixes handedness and relocates the origin.
    func testPhotoScaleAndReferencePlane() throws {
        let scan = try ScanObservation(name:"Capture",points:[[3,2,5],[3,2,7],[3,1,5],[4,2,5]],triangles:[[0,1,2]])
        var request = ScanStudio()
        request.field.picks = [0,1,2]; request.field.spanMM = 40
        let aligned = try request.calibrated(scan)
        XCTAssertEqual(aligned.points, [.zero,[40,0,0],[0,20,0],[0,0,20]])
        XCTAssertEqual(aligned.triangles,scan.triangles)
        request.field.picks = [0,0]; XCTAssertThrowsError(try request.calibrated(scan))
        request.field.picks = [0,1,0]; XCTAssertThrowsError(try request.calibrated(scan))
        request.field.picks = [0,999]; XCTAssertThrowsError(try request.calibrated(scan))

        var study = ScanStudy()
        study.scan = scan
        study.capture = .init(photos:36,skipped:2,originalCount:325)
        XCTAssertTrue(study.needsScale)
        let link = ScanStudy.Link(parameterID:CADID(),measurementID:nil,axis:2,offsetMM:0)
        XCTAssertThrowsError(try study.reading(link,in:PartManifest(occt:"8")))
        study.capture?.calibratedMM = 40
        try study.validate()
        let data = try JSONEncoder().encode(study)
        XCTAssertEqual(try JSONDecoder().decode(ScanStudy.self,from:data),study)
    }

    // MOD-170. A stray return must prompt a measurement rather than silently
    // deleting material. Never mix corrections for different printers.
    func testRimRecommendationsAndIndependentBias() throws {
        let scan = try ScanObservation(name:"Rim",points:[[0,0,0],[0,10,0],[20,0,0],[20,10,0],[31,5,0]],triangles:[])
        var request = ScanStudio(), study = ScanStudy()
        var plan = try request.fitPlan(scan,study:study)
        XCTAssertEqual(plan.readings.first?.axis,"X")
        XCTAssertEqual(plan.readings.first?.endSpreadMM,11)
        request.field.widthMM = 20
        plan = try request.fitPlan(scan,study:study)
        XCTAssertEqual(plan.readings.first?.axis,"Y")
        request.field.heightMM = 10
        request.regionMaxMM = [21,10,0]
        request.field.profile = "A"
        request.useCorrection = true
        request.field.kitCorrectionMM = [0.07,0.12] // A process replaces a previous kit correction.
        XCTAssertThrowsError(try request.fitPlan(scan,study:study))
        study.coupons = [.init(profile:"B",designedMM:[20.5,10.5],actualMM:[19,9])]
        XCTAssertThrowsError(try request.fitPlan(scan,study:study))
        study.coupons! += [
            .init(profile:"A",designedMM:[20.5,10.5],actualMM:[15,14]),
            .init(profile:"A",designedMM:[20.5,10.5],actualMM:[20.3,10.6]),
            .init(profile:"A",designedMM:[20.7,10.4],actualMM:[20.5,10.5])]
        plan = try request.fitPlan(scan,study:study)
        XCTAssertEqual(plan.samples,4)
        XCTAssertEqual(plan.centerMM,[10,5,0])
        XCTAssertEqual(plan.openingMM.x,20.7,accuracy:1e-10)
        XCTAssertEqual(plan.openingMM.y,10.4,accuracy:1e-10)
        XCTAssertEqual(plan.verdict,"Within gap tolerance")
        XCTAssertEqual(plan.openingMM,try request.fitPlan(scan,study:study).openingMM)
        study.coupons!.append(.init(profile:"A",designedMM:[20.7,10.4],actualMM:[19,10.5]))
        XCTAssertEqual(try request.fitPlan(scan,study:study).verdict,"Interference")
    }

    // MOD-170. Correct spans alone cannot rule out a corner collision.
    func testRimRadiusLimitAndShallowBand() throws {
        let scan = try ScanObservation(name:"Lip",points:[
            [-10,0,0],[10,0,0],[0,-5,0],[0,5,0],[10,5,-2]],triangles:[])
        var request = ScanStudio()
        request.field.cornerMM = 2
        request.depthMM = 2
        let risk = try request.fitPlan(scan,study:ScanStudy()).clearance
        XCTAssertEqual(risk.minimumMM,2-hypot(1.75,1.75),accuracy:1e-10)
        XCTAssertEqual(risk.condition,"interference")
        XCTAssertEqual(risk.pointMM,[10,5,-2])
        XCTAssertEqual(risk.maxRadiusForGapMM,0.25)
        request.depthMM = 1
        let short = try request.fitPlan(scan,study:ScanStudy()).clearance
        XCTAssertEqual(short.condition,"clear")
        XCTAssertEqual(short.samples,4)
        XCTAssertEqual(short.sampledDepthMM,0)
        XCTAssertEqual(risk.sampledDepthMM,2)
        request.depthMM = 2
        request.field.cornerMM = try XCTUnwrap(risk.maxRadiusForGapMM)
        XCTAssertEqual(try request.fitPlan(scan,study:ScanStudy()).clearance.condition,"clear")
        request.depthMM = 4
        let partial = try request.fitPlan(scan,study:ScanStudy()).clearance
        XCTAssertEqual(partial.condition,"uncertain")
        XCTAssertEqual(partial.observedDepthMM,2)
        request.depthMM = 2
        request.field.widthMM = 19.8
        let small = try request.fitPlan(scan,study:ScanStudy()).clearance
        XCTAssertNil(small.maxRadiusForGapMM)
        XCTAssertEqual(small.condition,"tight")
        request.field.widthMM = 19.5
        XCTAssertEqual(try request.fitPlan(scan,study:ScanStudy()).clearance.condition,"uncertain")
    }

    // MOD-170. Compare the reduced boundary with a full signed-distance
    // evaluation, including scattered source indices outside the crop.
    func testCroppedRimMatchesEverySample() throws {
        var points = [SIMD3<Double>]()
        for i in 0..<1021 {
            let x = Double(i*79 % 89)-43
            let y = Double(i*47 % 53)-25
            points.append([x,y,Double(i%11)])
        }
        let scan = try ScanObservation(name:"Crop",points:points,triangles:[])
        var request = ScanStudio()
        request.regionMinMM = [-17,-8,1]
        request.regionMaxMM = [23,15,10]
        let crop = points.filter { (-17...23).contains($0.x) && (-8...15).contains($0.y) && $0.z >= 1 }
        let xs = crop.map(\.x).sorted(), ys = crop.map(\.y).sorted()
        let k = max(1,crop.count/50), n = crop.count-1
        for depth in [1.0,4,12] {
            request.depthMM = depth
            let section = try ScanStudio.RimSection(scan,request:request)
            XCTAssertEqual(section.samples,crop.count)
            XCTAssertEqual(section.spread.x,xs[k]-xs[0]+(xs[n]-xs[n-k]))
            XCTAssertEqual(section.spread.y,ys[k]-ys[0]+(ys[n]-ys[n-k]))
            let seated = crop.filter { $0.z >= section.center.z-depth }
            for r in [0.0,0.25,1,3,8] {
                request.field.cornerMM = r
                let plan = try request.fitPlan(section,study:ScanStudy())
                var expected = Double.infinity
                for p in seated {
                    let dx = abs(p.x-plan.centerMM.x) - plan.openingMM.x/2 + r
                    let dy = abs(p.y-plan.centerMM.y) - plan.openingMM.y/2 + r
                    let outside = hypot(max(0,dx),max(0,dy))
                    expected = min(expected,r-outside-min(0,max(dx,dy)))
                }
                let hit = plan.clearance.pointMM - plan.clearance.wallPointMM
                XCTAssertEqual(hypot(hit.x,hit.y),abs(expected),accuracy:1e-10)
                XCTAssertEqual(hit.z,0)
                let wall = plan.clearance.wallPointMM - plan.centerMM
                let u = abs(wall.x) - plan.openingMM.x/2 + r
                let v = abs(wall.y) - plan.openingMM.y/2 + r
                XCTAssertEqual(hypot(max(0,u),max(0,v)) + min(0,max(u,v)),r,accuracy:1e-10)
                XCTAssertEqual(plan.clearance.samples,seated.count)
                XCTAssertEqual(plan.clearance.minimumMM,expected,accuracy:1e-10)
                request.field.cornerMM = try XCTUnwrap(plan.clearance.maxRadiusForGapMM)
                let repaired = try request.fitPlan(section,study:ScanStudy())
                XCTAssertGreaterThanOrEqual(repaired.clearance.minimumMM,request.clearanceMM-1e-9)
            }
        }
    }

    @MainActor func testCalibratedCapAndAR() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var request = ScanStudio()
        request.action = .load; request.preview = false
        request.path = examplesDirectory.appendingPathComponent("references/360-shoe.obj")
        _ = try await request.run(doc)
        request.action = .fieldGauge; request.wallMM = 2; request.depthMM = 10
        request.couponFraction = 0.3; request.field.cornerMM = 2
        let previewRevision = doc.part.package.manifest.revision
        request.preview = true
        let gauge = try await request.run(doc)
        XCTAssertEqual(doc.part.package.manifest.revision,previewRevision)
        let cached = try XCTUnwrap(doc.rimSection)
        XCTAssertTrue(cached.matches(request))
        request.depthMM += 1
        XCTAssertFalse(cached.matches(request))
        request.depthMM -= 1
        let opening = try XCTUnwrap(gauge.plan?.openingMM)
        let annulus = (opening.x + 4)*(opening.y + 4) - opening.x*opening.y - (4 - Double.pi)*12
        XCTAssertEqual(try XCTUnwrap(gauge.volumeMM3),annulus*3,accuracy:0.001)
        request.preview = false; request.action = .fieldCap
        let cap = try await request.run(doc)
        XCTAssertNil(doc.rimSection)
        let outer = (opening.x + 4)*(opening.y + 4) - (4 - Double.pi)*16
        XCTAssertEqual(try XCTUnwrap(cap.volumeMM3),annulus*10+outer*2,accuracy:0.001)
        let review = try ReviewExport(doc,bodies:doc.exportScope().visibleBodies)
        let anchor = try review.tabletopAnchor()
        let center = try XCTUnwrap(cap.plan?.centerMM)
        XCTAssertEqual(anchor.x,center.x,accuracy:1e-4)
        XCTAssertEqual(anchor.y,center.y,accuracy:1e-4)
        XCTAssertEqual(anchor.z,center.z-10,accuracy:1e-4)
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
            struct Kit: Decodable { let scanStudy: ScanStudy }
            let kitURL = examplesDirectory.appendingPathComponent("385 Bronica Field Kit.maccad/manifest.json")
            let kit = try JSONDecoder().decode(Kit.self,from:Data(contentsOf:kitURL))
            try doc.saveScanStudy(kit.scanStudy,revision:doc.part.package.manifest.revision)
            var design = ScanStudio()
            design.field.widthMM = 95.37; design.field.heightMM = 81.08
            design.field.cornerMM = 8; design.clearanceMM = 0.35; design.depthMM = 10
            let fieldHost = NSHostingView(rootView:ScanStudioPanel(document:doc,close:{ nil },stage:.rim,options:design)
                .environment(\.colorScheme,.dark))
            window.contentView = fieldHost
            try await Task.sleep(for:.milliseconds(450))
            fieldHost.layoutSubtreeIfNeeded()
            try fieldHost.capturePNGData().write(to:repoRoot.appendingPathComponent(".build/field-fit.png"))
        }
    }
}
