import XCTest
import simd
import MacCadCore
@testable import MacCad

final class PrecisionInspectionTests: XCTestCase {
    typealias PI = PrecisionInspection
    typealias V = PI.Point
    private let x = V(1,0,0), y = V(0,1,0), z = V(0,0,1)

    private func ref(_ id:String,_ point:V,_ normal:V,_ diameter:Double? = nil) -> PI.Reference {
        .init(id:id,ordinal:1,centerMM:point,direction:normal,diameterMM:diameter)
    }

    func testPlaneFrameAndBoreClockingRespectDatumOrder() throws {
        let a = ref("A",V(7,0,3),z), b = ref("B",V(0,5,0),y), c = ref("C",V(2,0,2),-x)
        let frame = try PI.frame([a,b,c],normal:z)
        XCTAssertEqual(frame.originMM,V(2,5,3))
        XCTAssertEqual(frame.coordinates(V(4,7,8)),V(2,-2,5))
        XCTAssertThrowsError(try PI.frame([a,b,b],normal:z))
        XCTAssertThrowsError(try PI.frame([a,b,ref("D",.zero,-z)],normal:z))
        let bore = ref("bore",V(4,3,7),z,25), key = ref("key",V(4,8,1),-z,5)
        let clock = try PI.frame([bore,a,key],normal:z)
        XCTAssertEqual(clock.originMM,V(4,3,3))
        XCTAssertEqual(clock.x,y)
        XCTAssertEqual(clock.y,-x)
        XCTAssertThrowsError(try PI.frame([bore,a,ref("coaxial",V(4,3,1),z,5)],normal:z))
    }

    func testPositionIsDiametricalAndSizeFailureCannotBorrowBonus() throws {
        let rim = ref("rim",.zero,z,10)
        let frame = try PI.frame([],normal:z)
        var input = PI.Request(rim:"rim")
        func report() throws -> PI.Report { try PI.compare(input,rim:rim,frame:frame) }
        XCTAssertEqual(try report().status,"unmeasured")
        input.offsetMM = SIMD2(0.036,0.048)
        XCTAssertEqual(try XCTUnwrap(report().deviationMM),0.12,accuracy:1e-10)
        XCTAssertEqual(try report().status,"fail")
        input.condition = .hole
        input.limitsMM = SIMD2(10,10.2)
        input.measuredDiameterMM = 10.04
        XCTAssertEqual(try report().allowedMM,0.14,accuracy:1e-10)
        XCTAssertEqual(try report().status,"pass")
        input.farOffsetMM = SIMD2(0.08,0)
        XCTAssertEqual(try report().status,"fail")
        input.condition = .shaft
        XCTAssertEqual(try report().bonusMM,0.16,accuracy:1e-10)
        input.measuredDiameterMM = 9.99
        input.toleranceMM = 1
        XCTAssertEqual(try report().status,"fail")
        XCTAssertEqual(try report().bonusMM,0)
    }

    func testPerpendicularityAllowsTranslationAndIndicatorTestsPeakToPeak() throws {
        let rim = ref("rim",.zero,z,10), frame = try PI.frame([],normal:z)
        var input = PI.Request(control:.perpendicularity,rim:"rim",offsetMM:SIMD2(1,1))
        func report() throws -> PI.Report { try PI.compare(input,rim:rim,frame:frame) }
        XCTAssertThrowsError(try report())
        input.farOffsetMM = SIMD2(1.03,1.04)
        XCTAssertEqual(try XCTUnwrap(report().deviationMM),0.05,accuracy:1e-10)
        for mode in [PI.Control.parallelism,.circularRunout] {
            input = PI.Request(control:mode,rim:"rim",readingsMM:[0.07,-0.04,0.01])
            XCTAssertEqual(try XCTUnwrap(report().deviationMM),0.11,accuracy:1e-10)
            XCTAssertEqual(try report().status,"fail")
            input.readingsMM = [0.01]
            XCTAssertThrowsError(try report())
        }
    }

    @MainActor func testCutterSamplesWholeBlockAndFiltersToOneIndexedSetup() async throws {
        let (_,stock,_) = try await makeStockHistory(thickness:20)
        var tool = CutterAccess()
        let result = try await tool.analyze(scene:stock.scene)
        XCTAssertEqual(result.surfaceMM2,8800,accuracy:1e-5)
        XCTAssertEqual(result.setups.count,6)
        XCTAssertEqual(result.indexedCoverage,1)
        XCTAssertEqual(result.blockedMM2,0)
        let top = try XCTUnwrap(PI.Catalog(stock.scene.mesh).planes.first { $0.direction.z > 0.99 })
        tool.face = top.id
        let face = try await tool.analyze(scene:stock.scene)
        XCTAssertEqual(face.setups.count,1)
        XCTAssertEqual(face.setups.first?.direction,z)
        XCTAssertTrue(face.contacts.allSatisfy { $0.ordinal == top.ordinal && $0.direction == z })
        XCTAssertEqual(face.surfaceMM2,2400,accuracy:1e-5)
    }

    @MainActor func testMCPMeasuresARealRimAndLargeToolCannotEnterTheCounterbore() async throws {
        let app = Application(documentRecoveryRoot:try temporaryFolder())
        let window = try await app.openLearning(example:try XCTUnwrap(LearningGallery.shared.example(2)))
        defer { window.window?.close() }
        let doc = window.sceneDocument, api = MacCadMCP(application:app)
        let body = try XCTUnwrap(doc.part.bodies.first)
        let revision = doc.part.package.manifest.revision
        var args: MacCadMCP.Object = ["document":window.automationID,"body":body.id.description,"revision":revision]
        let catalog = try await api.call("maccad_precision",args)
        let rims = try XCTUnwrap(catalog.value["rims"] as? [MacCadMCP.Object])
        let rim = try XCTUnwrap(rims.first)
        args["rim"] = try XCTUnwrap(rim["id"] as? String)
        args["offsetMM"] = [0.036,0.048]
        args["image"] = true
        let measured = try await api.call("maccad_precision",args)
        XCTAssertEqual(measured.value["status"] as? String,"fail")
        XCTAssertEqual(try XCTUnwrap(measured.value["nominalDiameterMM"] as? Double),
                       try XCTUnwrap(rim["diameterMM"] as? Double),accuracy:1e-5)
        XCTAssertEqual(measured.pngs.first?.prefix(4),Data([137,80,78,71]))
        args.removeValue(forKey:"rim")
        args.removeValue(forKey:"offsetMM")
        args["diameterMM"] = 30
        args["holderMM"] = 35
        args["detail"] = true
        let access = try await api.call("maccad_cutter_access",args)
        XCTAssertGreaterThan(try XCTUnwrap(access.value["blockedMM2"] as? Double),0)
        XCTAssertEqual((access.value["contacts"] as? [MacCadMCP.Object])?.count,240)
        XCTAssertEqual(access.pngs.first?.prefix(4),Data([137,80,78,71]))
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
    }
}
