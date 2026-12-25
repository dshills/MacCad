import XCTest
import simd
import MacCadCore
import MacCadSketch
@testable import MacCad

final class PrecisionInspectionTests: XCTestCase {
    typealias PI = PrecisionInspection
    typealias V = PI.Point
    private let x = V(1,0,0), y = V(0,1,0), z = V(0,0,1)

    @MainActor func testManufacturingMetadataValidatesIdentitiesAndRoundTripsWithoutGeometryChanges() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        func definition(body: CADID, deviations: SIMD2<Double> = [-0.02, 0.04]) throws -> ManufacturingDefinition {
            try ManufacturingDefinition(bodyID: body, name: "Pilot", rim: "unavailable", datums: ["A", "B", "C"],
                                        control: .position, condition: .hole, toleranceMM: 0.1,
                                        deviationsMM: deviations, raMicrometers: 1.6)
        }
        let d = try definition(body: stock.id)
        XCTAssertThrowsError(try definition(body: stock.id, deviations: [0.01, 0.02]))
        XCTAssertThrowsError(try history.saveManufacturingDefinitions([try definition(body: CADID())]))
        XCTAssertThrowsError(try history.saveManufacturingDefinitions([d, d]))
        XCTAssertTrue(try history.saveManufacturingDefinitions([d]))
        XCTAssertFalse(try history.saveManufacturingDefinitions([d]))
        let manifest = history.current.package.manifest
        let data = try JSONEncoder().encode(manifest)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: data), manifest)
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        do {
            _ = try await PI.Package.resolve(history.current, using: geometry)
            XCTFail("Export should block an unresolvable annotation.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Pilot")) }
        history.undo()
        XCTAssertTrue(history.current.package.manifest.manufacturingDefinitions.isEmpty)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.manufacturingDefinitions, [d])
    }

    private func ref(_ id:String,_ point:V,_ normal:V,_ diameter:Double? = nil) -> PI.Reference {
        .init(id:id,ordinal:1,centerMM:point,direction:normal,diameterMM:diameter)
    }

    func testDefinitionFollowsTheDiameterAndReportsVirtualInterferenceInsideSizeLimits() throws {
        let frame = try PI.frame([], normal: z)
        func annotate(_ d: Double, _ condition: PI.Condition) throws -> PI.Annotation {
            let target = ref("rim", .zero, z, d)
            let entry = try ManufacturingDefinition(bodyID: CADID(), name: "Fit", rim: target.id, datums: [],
                                                    control: .position, condition: condition, toleranceMM: 0.005,
                                                    deviationsMM: condition == .hole ? [0, 0.015] : [-0.020, 0], raMicrometers: 0.4)
            let report = try PI.compare(.init(toleranceMM: entry.toleranceMM), rim: target, frame: frame)
            return try PI.Annotation(entry, target: target, datums: [], report: report)
        }
        let shaft = try annotate(28, .shaft), hole = try annotate(28, .hole)
        let fit = try shaft.fit(with: hole)
        XCTAssertEqual(fit.diametralClearanceMM.x, 0, accuracy: 1e-9)
        XCTAssertEqual(fit.diametralClearanceMM.y, 0.035, accuracy: 1e-9)
        XCTAssertEqual(fit.virtualClearanceMM, -0.010, accuracy: 1e-9)
        XCTAssertEqual(try annotate(28.05, .hole).fit(with: shaft).virtualClearanceMM, 0.040, accuracy: 1e-9)
        XCTAssertThrowsError(try hole.fit(with: hole))
        XCTAssertThrowsError(try annotate(0.005, .shaft))
        XCTAssertThrowsError(try annotate(0.004, .hole))
    }

    func testPlaneFrameAndBoreClockingRespectDatumOrder() throws {
        let a = ref("A",V(7,0,3),z), b = ref("B",V(0,5,0),y), c = ref("C",V(2,0,2),-x)
        let frame = try PI.frame([a,b,c],normal:z)
        XCTAssertEqual(frame.originMM,V(2,5,3)); XCTAssertEqual(frame.coordinates(V(4,7,8)),V(2,-2,5))
        XCTAssertThrowsError(try PI.frame([a,b,b],normal:z))
        XCTAssertThrowsError(try PI.frame([a,b,ref("D",.zero,-z)],normal:z))
        let bore = ref("bore",V(4,3,7),z,25), key = ref("key",V(4,8,1),-z,5)
        let clock = try PI.frame([bore,a,key],normal:z)
        XCTAssertEqual(clock.originMM,V(4,3,3)); XCTAssertEqual(clock.x,y)
        XCTAssertEqual(clock.y,-x); XCTAssertThrowsError(try PI.frame([bore,a,ref("coaxial",V(4,3,1),z,5)],normal:z))
    }

    func testPositionIsDiametricalAndSizeFailureCannotBorrowBonus() throws {
        let rim = ref("rim",.zero,z,10), frame = try PI.frame([],normal:z)
        var input = PI.Request(rim:"rim")
        func report() throws -> PI.Report { try PI.compare(input,rim:rim,frame:frame) }
        XCTAssertEqual(try report().status,"unmeasured")
        input.offsetMM = SIMD2(0.036,0.048)
        XCTAssertEqual(try XCTUnwrap(report().deviationMM),0.12,accuracy:1e-10)
        XCTAssertEqual(try report().status,"fail")
        input.condition = .hole
        input.limitsMM = SIMD2(10,10.2)
        input.measuredDiameterMM = 10.04
        XCTAssertEqual(try report().allowedMM,0.14,accuracy:1e-10); XCTAssertEqual(try report().status,"pass")
        input.farOffsetMM = SIMD2(0.08,0)
        XCTAssertEqual(try report().status,"fail")
        input.condition = .shaft
        XCTAssertEqual(try report().bonusMM,0.16,accuracy:1e-10)
        input.measuredDiameterMM = 9.99
        input.toleranceMM = 1
        XCTAssertEqual(try report().status,"fail"); XCTAssertEqual(try report().bonusMM,0)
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
        XCTAssertEqual(result.surfaceMM2,8800,accuracy:1e-5); XCTAssertEqual(result.setups.count,6)
        XCTAssertEqual(result.indexedCoverage,1); XCTAssertEqual(result.blockedMM2,0)
        let top = try XCTUnwrap(PI.Catalog(stock.scene.mesh).planes.first { $0.direction.z > 0.99 })
        tool.face = top.id
        let face = try await tool.analyze(scene:stock.scene)
        XCTAssertEqual(face.setups.count,1); XCTAssertEqual(face.setups.first?.direction,z)
        XCTAssertTrue(face.contacts.allSatisfy { $0.ordinal == top.ordinal && $0.direction == z })
        XCTAssertEqual(face.surfaceMM2,2400,accuracy:1e-5)
    }

    func testBallReachesFacetedConcaveWallOnlyWhenItsRadiusFits() async throws {
        let stock = try await geometry.extrude(.rectangle(.zero, Point2(60, 40)), frame: SketchFrame(.xy), distance: 10)
        let bore = try await geometry.extrude(.circle(center: Point2(30, 0), radius: 8), frame: SketchFrame(.xy), start: -1, distance: 12)
        let block = try XCTUnwrap(stock.first?.solid), cutter = try XCTUnwrap(bore.first?.solid)
        let scene = try await geometry.scene(for: geometry.cut(block, with: [cutter])), mesh = scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.first)
        var tool = CutterAccess()
        tool.face = try XCTUnwrap(mesh.faceReferences[wall])
        let fits = try await tool.analyze(scene: scene)
        XCTAssertEqual(fits.indexedCoverage, 1)
        XCTAssertEqual(fits.tiltedCoverage, 1)
        XCTAssertEqual(fits.uncertainMM2, 0)
        // A small real gouge is within the mesh error band, but must never be
        // turned into an indexed setup or suggested tool direction.
        tool.diameterMM = 16.001
        let marginal = try await tool.analyze(scene: scene)
        XCTAssertEqual(marginal.tiltedCoverage, 0)
        XCTAssertTrue(marginal.setups.isEmpty)
        XCTAssertGreaterThan(marginal.uncertainMM2, 0)
        XCTAssertEqual(marginal.uncertainMM2 + marginal.blockedMM2, marginal.surfaceMM2, accuracy: 1e-8)
        XCTAssertTrue(marginal.contacts.allSatisfy { $0.direction == nil })
        tool.diameterMM = 20
        let large = try await tool.analyze(scene: scene)
        XCTAssertEqual(large.tiltedCoverage, 0)
    }

    @MainActor func testMCPMeasuresARealRimAndLargeToolCannotEnterTheCounterbore() async throws {
        let app = Application(documentRecoveryRoot:try temporaryFolder())
        let window = try await app.openLearning(example:try XCTUnwrap(LearningGallery.shared.example(2)))
        defer { window.window?.close() }
        let doc = window.sceneDocument, api = MacCadMCP(application:app), body = try XCTUnwrap(doc.part.bodies.first)
        let revision = doc.part.package.manifest.revision
        var args: MacCadMCP.Object = ["document":window.automationID,"body":body.id.description,"revision":revision]
        let catalog = try await api.call("maccad_precision",args)
        let rims = try XCTUnwrap(catalog.value["rims"] as? [MacCadMCP.Object]), rim = try XCTUnwrap(rims.first)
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
        XCTAssertNotNil(access.value["uncertainMM2"] as? Double)
        XCTAssertEqual((access.value["contacts"] as? [MacCadMCP.Object])?.count,240)
        XCTAssertEqual(access.pngs.first?.prefix(4),Data([137,80,78,71]))
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
    }
}

final class AxialStackTests: XCTestCase {
    func testSeededAsymmetricStackRanksVarianceAndReallocatesWorstCase() async throws {
        func span(_ sign: StackAnalysis.Direction, _ width: Double, _ d: SIMD2<Double>) -> StackAnalysis.Span {
            let term = StackAnalysis.Term(body: CADID(), firstFace: "a", secondFace: "b", direction: sign, deviationsMM: d)
            return .init(term: term, name: "Spacer", firstMM: .zero, secondMM: [0,0,width], axis: [0,0,1], lengthMM: width)
        }
        let spans = [span(.add, 18, [-0.01, 0.02]), span(.subtract, 18, [-0.005, 0.005])]
        var study = StackAnalysis.Study(terms: spans.map(\.term), targetMM: [-0.01, 0.01], stiffnessNPerMM: 2000)
        let r = try await StackAnalysis.compute(study, spans: spans)
        XCTAssertFalse(r.worstCasePass)
        XCTAssertEqual(r.worstCaseMM.x, -0.015, accuracy: 1e-12)
        XCTAssertEqual(r.endplayMM.y, 0.025, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(r.preloadN).y, 30, accuracy: 1e-12)
        XCTAssertEqual(r.contributors[0].variancePercent, 90, accuracy: 1e-9)
        XCTAssertEqual(r.sigmaMM, sqrt(0.00025) / 3, accuracy: 1e-12)
        XCTAssertEqual(r.toleranceScale, 0.5, accuracy: 1e-12)
        XCTAssertEqual(r.centerCorrectionMM, -0.0025, accuracy: 1e-12)
        XCTAssertEqual(r.bins.reduce(0,+), study.samples)
        let repeatRun = try await StackAnalysis.compute(study, spans: spans)
        XCTAssertEqual(r.bins, repeatRun.bins)
        study.distribution = .uniform
        let uniform = try await StackAnalysis.compute(study, spans: spans)
        XCTAssertGreaterThan(uniform.sigmaMM, r.sigmaMM)
        XCTAssertGreaterThanOrEqual(uniform.binLimitsMM.x, r.worstCaseMM.x)
        XCTAssertLessThanOrEqual(uniform.binLimitsMM.y, r.worstCaseMM.y)
        let exact = try await StackAnalysis.compute(study, spans: [span(.add, 10, .zero), span(.subtract, 10, .zero)])
        XCTAssertEqual(exact.simulatedYieldPercent, 100)
        XCTAssertEqual(exact.sigmaMM, 0)
    }
}
