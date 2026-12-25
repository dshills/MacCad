import XCTest
import simd
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SpatialSketchTests: XCTestCase {
    func testChordRelationsAreDrivenInComponentCoordinates() throws {
        var route = SpatialSketch([.init([0,0,2]),.init([8,2,3],relation:.x,length:12),
                                   .init([7,3,6],relation:.perpendicular,length:10),.init([11,9,14],relation:.parallel)])
        let points = try route.solved()
        XCTAssertEqual(points[1],[12,0,2]); XCTAssertEqual(simd_distance(points[2],[12,6,10]),0,accuracy:1e-9)
        XCTAssertEqual(simd_length(simd_cross(points[3]-points[2],points[2]-points[1])),0,accuracy:1e-8)
        let samples = try route.samples()
        XCTAssertEqual(samples[24],points[2])
        route.stations[1].length = 18
        XCTAssertEqual(try route.solved()[2].x,18)
        route.stations[2].point = [16,0,2]
        XCTAssertThrowsError(try route.solved())
    }

    @MainActor func test3DSketchHistoryRoundTripAndUndo() async throws {
        let path = SpatialSketch([.init([0,0,0]),.init([12,0,5]),.init([22,7,4])])
        let f = Feature(.spatial(.path(path)), inputs:[])
        let decoded = try JSONDecoder().decode(Feature.self, from:JSONEncoder().encode(f))
        XCTAssertEqual(decoded.parameters,f.parameters)
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        var package = history.current.package
        package.manifest.features.append(decoded)
        let edit = try await history.prepare(package, editing:f.id)
        try history.commit(edit)
        XCTAssertEqual(history.current.states[f.id],.valid); XCTAssertTrue(history.current.active.isEmpty)
        history.undo()
        XCTAssertNil(history.current.states[f.id])
    }

    @MainActor func testCancellingAnApplyLeavesTheDocumentUnchanged() async throws {
        let path = SpatialSketch([.init(.zero), .init([20, 0, 5])], smooth: false)
        let edit = SpatialEdit(.path(path)), document = try makeDocument()
        defer { document.cancelOperations() }
        let before = document.part.package.manifest
        let task = Task { @MainActor in try await edit.apply(document, revision: before.revision, preview: false) }
        task.cancel()
        do { _ = try await task.value; XCTFail("A cancelled apply must not commit.") } catch {}
        XCTAssertEqual(document.part.package.manifest, before)
    }

    @MainActor func testRouteFitAndViewportSelectionUseSolvedStations() async throws {
        let path = SpatialSketch([.init([210, 30, 4]), .init([250, 60, 15], relation: .x, length: 30),
                                  .init([258, 34, 20])], smooth: false)
        let edit = SpatialEdit(.path(path)), document = try makeDocument()
        defer { document.cancelOperations() }
        _ = try await edit.apply(document, revision: 0, preview: false)
        XCTAssertEqual(document.camera.center, [234, 32, 12])
        let view = try DrawableViewport(document: document)
        view.frame.size = CGSize(width: 640, height: 480)
        view.drawableSize = view.frame.size
        view.update(increasedContrast: false, light: false)
        let route = try XCTUnwrap(view.sketchPaths.first)
        XCTAssertEqual(route.spans.first, try path.solved()); XCTAssertEqual(route.spans.count, 4)
        document.selectSketchPath(route.reference, additive: true, generation: document.viewportGeneration)
        XCTAssertNil(document.selectedFeature)
        view.update(increasedContrast: false, light: false)
        XCTAssertEqual(view.sketchPaths.first?.spans.count, 1)
        document.selectSketchPath(route.reference, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.selectedFeature, edit.id); XCTAssertTrue(document.canFitSelection)

        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        var package = history.current.package
        let drive = PartComponent(name: "Drive")
        let owner = PartComponent(name: "Feed", placement: .init(translation: [-200, 4, 5]), parentID: drive.id)
        package.manifest.components = [.init(name: PartComponent.rootName), drive, owner]
        package.manifest.features.append(Feature(.spatial(.path(path)), inputs: [], id: edit.id, componentID: owner.id))
        let solid = try await openDocument(copyOf: package)
        defer { solid.cancelOperations() }
        solid.selectFeature(edit.id)
        solid.fitSelection()
        XCTAssertEqual(solid.camera.center, [34, 36, 17])
        solid.setComponentVisible(false, for: owner.id)
        XCTAssertTrue(solid.viewportSpatialRoutes.isEmpty)
        solid.setComponentVisible(true, for: owner.id)
        solid.selectFeature(edit.id)
        XCTAssertEqual(solid.viewportSpatialRoutes.first?.stations.first, [10, 34, 9])
        solid.selectBody(stock.id)
        XCTAssertTrue(solid.viewportSpatialRoutes.isEmpty)
        // HIST-15. A nested 3D sketch is the only geometry in this branch.
        XCTAssertTrue(solid.canIsolateComponent(drive.id))
        solid.isolateComponent(drive.id)
        XCTAssertTrue(solid.visibleGeometry.isEmpty)
        XCTAssertEqual(solid.viewportSpatialRoutes.first?.stations.first, [10, 34, 9])
        solid.setComponentVisible(false, for: owner.id)
        XCTAssertFalse(solid.showsBodyIsolation)
        XCTAssertFalse(solid.canIsolateComponent(drive.id))
        XCTAssertEqual(solid.visibleGeometry.first?.id,stock.id)
        XCTAssertTrue(solid.viewportSpatialRoutes.isEmpty)
    }
}

extension SpatialSketchTests {
    @MainActor func testBancoRectangularSectionTracksPanelDimensions() async throws {
        let history = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        let span = try DocumentParameter(name: "span", kind: .length, formula: .init("40 mm", unit: .mm))
        try await setParameters([span], in: history)
        let path = SpatialSketch([.init(.zero), .init([0,0,20])], smooth: false)
        let source = Feature(.spatial(.path(path)), inputs: [])
        let rail = Feature(.spatial(.loft(.init(profile: .rectangle, width: 40, height: 20, wall: 2))),
                           inputs: [.featureSource(source.id)], expressions: [
                            .init(field: .profileWidth, formula: try .init("span", unit: .mm)),
                            .init(field: .profileHeight, formula: try .init("span / 2", unit: .mm))])
        try await append([source, rail], to: history)
        let resized = try DocumentParameter(name: "span", kind: .length, formula: .init("60 mm", unit: .mm))
        try await setParameters([resized], in: history)
        let restored = try await roundTrip(history)
        let body = try bodyFor(rail.id, in: restored)
        XCTAssertEqual(body.scene.properties.volume, (60 * 30 - 56 * 26) * 20, accuracy: 1e-4)
    }

    // MOD-122. Independent cuts may run together, but only the changed pairs
    // should rebuild. A failed speculative cut must retain the serial diagnostic.
    @MainActor func testBancoIndependentCutsReuseAndFailureIsolation() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let history = PartHistory(evaluator: evaluator)
        var blanks = [Feature]()
        for x in [0.0, 45, 90] {
            for radius in [15.0, 4] {
                let tool = radius == 4
                let path = SpatialSketch([.init([x, 0, tool ? -1 : 0]), .init([x, 0, tool ? 11 : 10])], smooth: false)
                let source = Feature(.spatial(.path(path)), inputs: [])
                blanks.append(source)
                blanks.append(Feature(.spatial(.loft(.init(width: radius * 2))), inputs: [.featureSource(source.id)]))
            }
        }
        try await append(blanks, to: history)
        let holes = try [0, 4, 8].map { i in
            let blank = try bodyFor(blanks[i+1].id, in: history)
            let cutter = try bodyFor(blanks[i+3].id, in: history)
            return Feature(.boolean(.cut), inputs: [.target(blank.version), .tool(cutter.version)])
        }
        try await append(holes, to: history)
        let base = try await roundTrip(history)
        var edit = base.package
        for index in [3, 7] { edit.manifest.features[index].parameters = .spatial(.loft(.init(width: 10))) }
        let updated = try await evaluator.evaluate(edit, reusing: base)
        XCTAssertTrue(updated.rebuildIssues.isEmpty)
        XCTAssertEqual(updated.active.count, 3)
        for (i, hole) in holes.enumerated() {
            let new = try bodyFor(hole.id, in: updated), old = try bodyFor(hole.id, in: base)
            XCTAssertEqual(new.version, old.version)
            XCTAssertEqual(new.scene.solid === old.scene.solid, i == 2)
            XCTAssertEqual(new.scene.properties.volume, .pi * (225 - (i == 2 ? 16 : 25)) * 10, accuracy: 1e-5)
        }
        edit.manifest.features[3].parameters = .spatial(.loft(.init(width: 40)))
        let failed = try await evaluator.evaluate(edit, reusing: base)
        XCTAssertEqual(failed.geometryFailures[holes[0].id]?.kind, .emptyResult)
        XCTAssertEqual(failed.states[holes[1].id], .valid)
        XCTAssertEqual(failed.states[holes[2].id], .valid)
    }

    @MainActor func testHollowSweepReplaysWhenSpineLengthChanges() async throws {
        var path = SpatialSketch([.init(.zero), .init([0,0,20])], smooth:false)
        let source = Feature(.spatial(.path(path)), inputs:[])
        let tube = Feature(.spatial(.loft(SpatialLoft(width:10, wall:1))), inputs:[.featureSource(source.id)])
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        try await append([source,tube], to:history)
        let original = try XCTUnwrap(history.current.versions.values.first)
        XCTAssertEqual(original.scene.properties.volume,180 * .pi,accuracy:1e-4)
        var unrelated = history.current.package
        let other = Feature(.spatial(.path(path)), inputs:[])
        unrelated.manifest.features.append(other)
        let addition = try await history.prepare(unrelated,editing:other.id)
        XCTAssertTrue(addition.result.versions[original.version]?.scene.solid === original.scene.solid)
        path.stations[1].length = 40
        var package = history.current.package
        package.manifest.features[0].parameters = .spatial(.path(path))
        let edit = try await history.prepare(package, editing:source.id)
        let proposed = try XCTUnwrap(edit.result.versions.values.first)
        XCTAssertEqual(original.id, proposed.id); XCTAssertFalse(proposed.scene.solid === original.scene.solid)
        XCTAssertEqual(proposed.scene.properties.volume,360 * .pi,accuracy:1e-4)
        XCTAssertEqual(history.current.versions.values.first?.scene.properties.volume, original.scene.properties.volume)
        try history.commit(edit)
        XCTAssertEqual(history.current.states[tube.id],.valid)
    }

    func testTwistFollowsLengthOnUnevenSpansAndRejectsBadProfiles() throws {
        var stations = (0..<30).map { SpatialSketch.Station([0,0,Double($0)/10]) }
        stations.append(.init([0,0,100]))
        let spine = SpatialSketch(stations,smooth:false)
        let sweep = SpatialLoft(profile:.polygon,twist:720,polygon:[[2,0],[0,2],[-2,0]])
        let rings = try sweep.sections([spine])
        var rotation = 0.0
        for (ring,next) in zip(rings,rings.dropFirst()) {
            let a = ring[0], b = next[0]
            rotation += atan2(a.x*b.y - a.y*b.x,a.x*b.x + a.y*b.y)
        }
        XCTAssertEqual(rotation,4 * .pi,accuracy:1e-8); XCTAssertThrowsError(try sweep.sections([SpatialSketch([])]))
        XCTAssertThrowsError(try SpatialLoft(twist:360).sections([spine]))
        XCTAssertThrowsError(try SpatialLoft(width:10,endScale:0.5,wall:2.5).sections([spine]))
        let crossed = SpatialLoft(profile:.polygon, polygon:[[0,0],[5,4],[0,4],[6,0]])
        XCTAssertThrowsError(try crossed.sections([spine]))
    }

    func testGuidesMeetMatchedCornersOnTiltedSections() throws {
        let loops: [[SIMD3<Double>]] = [
            [[0,0,0],[20,0,0],[20,15,0],[0,15,0]],
            [[7,0,25],[27,0,30],[27,15,30],[7,15,25]], [[0,0,50],[20,0,55],[20,15,55],[0,15,50]]
        ]
        let sections = loops.map { pts in SpatialSketch(pts.map { .init($0) }, smooth:false, closed:true) }
        let rails = [0,2].map { j in SpatialSketch(loops.map { .init($0[j]) }) }
        let loft = SpatialLoft(profile:.sections, railCount:2), rings = try loft.sections(sections + rails)
        for (index,corner) in [0,2].enumerated() {
            let path = try rails[index].samples(subdivisions:6)
            XCTAssertEqual(rings.count,path.count)
            for (ring,point) in zip(rings,path) { XCTAssertEqual(simd_distance(ring[corner],point),0,accuracy:1e-9) }
        }
        XCTAssertThrowsError(try loft.sections(sections + [rails[0],rails[0]]))
        var reversed = sections
        reversed[1].stations.reverse()
        XCTAssertThrowsError(try SpatialLoft(profile:.sections).sections(reversed))
    }
}

extension SpatialSketchTests {
    func testReferencedLengthsAndAnglesRemainAssociative() throws {
        var path = SpatialSketch([.init(.zero), .init([2,0,0],length:30), .init([30,25,0]),
                                  .init([40,25,16],relation:.angle,reference:2,equalLength:true,angleDegrees:60)],
                                 smooth:false)
        let solved = try path.solved()
        XCTAssertEqual(solved[3].x,45,accuracy:1e-8); XCTAssertEqual(solved[3].z,15*sqrt(3),accuracy:1e-8)
        path.stations[1].length = 36
        let later = try path.solved()
        XCTAssertEqual(simd_distance(later[2],later[3]),36,accuracy:1e-8)
        XCTAssertThrowsError(try path.changeStation(at:1, inserting:nil))
        try path.changeStation(at:0, inserting:.init([-3,0,0]))
        XCTAssertEqual(path.stations[4].reference,3)
        path.stations[4].reference = Int.max
        XCTAssertThrowsError(try path.solved())
    }

    func testRoutedHollowTubeMatchesBendScheduleInTwoPlanes() async throws {
        var path = SpatialSketch([.init(.zero),.init([50,0,0],bendRadius:10),
                                  .init([50,55,0],bendRadius:15),.init([50,55,40])],smooth:false)
        let schedule = try path.schedule(), length = 95 + 12.5 * Double.pi
        XCTAssertEqual(schedule.lengthMM,length,accuracy:1e-8)
        XCTAssertEqual(schedule.legs.map { $0.straightMM },[40,30,25])
        XCTAssertEqual(schedule.legs[0].bend?.normal,[0,0,1]); XCTAssertEqual(schedule.legs[1].bend?.normal,[1,0,0])
        let service = geometry, pipe = SpatialLoft(profile:.pipe,width:8,wall:1)
        let body = try await service.spatialLoft(pipe,paths:[path],id:CADID())
        let properties = try await service.properties(of:body)
        assertSolid(properties,volume:7 * .pi * length,volumeAccuracy:0.005)
        let stl = try await service.verifiedSTL(for:body)
        XCTAssertEqual(stl.volume,properties.volume,accuracy:0.01*properties.volume)
        path.stations[1].bendRadius = 4
        XCTAssertThrowsError(try path.pipeSchedule(diameter:8))
        path.stations[1].bendRadius = nil
        XCTAssertThrowsError(try path.pipeSchedule(diameter:8))
        path.stations[1].bendRadius = 44
        XCTAssertThrowsError(try path.samples())
    }

    // MOD-142. The extra station on the second tangent is a guide, not another fitting.
    func testLineStockUsesTangentLengthsAndChecksRoundedCut() throws {
        let route = SpatialSketch([.init(.zero), .init([50,0,0], bendRadius:10), .init([50,20,0]),
                                   .init([50,55,0], bendRadius:15), .init([50,55,40])], smooth:false)
        var pipe = SpatialLoft(profile:.pipe, width:8, wall:1)
        XCTAssertNil(try pipe.linePlan(for: route))
        pipe.lineStock = .init(minBendRadiusMM:10, endStraightMM:25, minStraightMM:30,
                               slackMM:8, incrementMM:5, stockMM:145)
        let plan = try XCTUnwrap(pipe.linePlan(for: route))
        XCTAssertTrue(plan.passed)
        XCTAssertEqual(plan.centerlineMM, 95 + 12.5 * .pi, accuracy:1e-8)
        XCTAssertEqual(plan.requiredMM, plan.centerlineMM + 8)
        XCTAssertEqual(plan.cutMM, 145)
        XCTAssertEqual(plan.remainingMM, 0)
        XCTAssertEqual(plan.spans.map(\.toStation), [2,2,4,4,5])
        XCTAssertEqual(plan.spans.compactMap(\.radiusMM), [10,15])
        XCTAssertEqual(plan.spans[2].actualMM, 30, accuracy:1e-8)
        XCTAssertEqual(plan.spans.last?.endMM, plan.centerlineMM)
        XCTAssertTrue(plan.csv.contains("2,4,Straight,"))
        let saved = try JSONDecoder().decode(SpatialLoft.self, from: JSONEncoder().encode(pipe))
        XCTAssertEqual(try saved.linePlan(for: route), plan)
        pipe.lineStock?.stockMM = 144
        let short = try XCTUnwrap(pipe.linePlan(for: route))
        XCTAssertFalse(short.passed)
        XCTAssertEqual(short.remainingMM, -1)
        pipe.lineStock = .init(minBendRadiusMM:12, endStraightMM:26, minStraightMM:31)
        let tight = try XCTUnwrap(pipe.linePlan(for: route))
        XCTAssertEqual(tight.spans.map(\.passed), [true,false,false,true,false])
        XCTAssertFalse(tight.passed)
        XCTAssertEqual(tight.cutMM, plan.centerlineMM)
    }

    func testLineStockReservesBothEndsOnStraightCableAndRejectsInvalidRoutes() throws {
        var path = SpatialSketch([.init(.zero), .init([20,0,0])], smooth:false)
        var cable = SpatialLoft(profile:.pipe, lineStock:.init(endStraightMM:10, incrementMM:5))
        XCTAssertEqual(try cable.linePlan(for: path)?.cutMM, 20)
        XCTAssertEqual(try cable.linePlan(for: path)?.passed, true)
        path.stations[1].point = [19,0,0]
        XCTAssertEqual(try cable.linePlan(for: path)?.passed, false)
        cable.lineStock?.slackMM = -1
        XCTAssertThrowsError(try cable.linePlan(for: path))
        cable.lineStock = .init(incrementMM:0.0001)
        XCTAssertThrowsError(try cable.linePlan(for: path))
        cable.lineStock = .init()
        cable.profile = .circle
        XCTAssertThrowsError(try cable.linePlan(for: path))
        cable.profile = .pipe
        let loop = SpatialSketch([[0,0,0],[60,0,0],[60,40,0],[0,40,0]].map {
            .init($0,bendRadius:9)
        },smooth:false,closed:true)
        XCTAssertThrowsError(try cable.linePlan(for: loop))
    }

    func testClosedRoutedTubeAndInvalidReturnPath() async throws {
        let loop = SpatialSketch([[0,0,0],[60,0,0],[60,40,0],[0,40,0]].map {
            .init($0,bendRadius:9)
        },smooth:false,closed:true)
        let schedule = try loop.pipeSchedule(diameter:6)
        XCTAssertEqual(schedule.lengthMM,128 + 18 * .pi,accuracy:1e-8)
        let pipe = SpatialLoft(profile:.pipe,width:6,wall:1), service = geometry
        let body = try await service.spatialLoft(pipe,paths:[loop],id:CADID())
        let props = try await service.properties(of:body)
        assertSolid(props,volume:5 * .pi * schedule.lengthMM,volumeAccuracy:0.005)
        let crossed = SpatialSketch([[0,0,0],[60,60,0],[0,60,0],[60,0,0]].map {
            .init($0,bendRadius:5)
        },smooth:false,closed:true)
        do {
            _ = try await service.spatialLoft(pipe,paths:[crossed],id:CADID())
            XCTFail("Self-intersecting tube was accepted")
        } catch is GeometryFailure {}
    }
}

extension SpatialSketchTests {
    func testVariableSectionsPreserveIntermediateTwistAndNeckSize() throws {
        let path = SpatialSketch([.init(.zero),.init([0,0,100])],smooth:false)
        var sweep = SpatialLoft(profile:.rectangle,width:20,height:12,wall:1,controls:[
            .init(fraction:0.4,scale:0.5,twistDegrees:180),.init(fraction:0.7,scale:1.2,twistDegrees:-90)
        ])
        let sections = try sweep.sections([path])
        let neck = try XCTUnwrap(sections.first { abs($0[0].z-40)<1e-6 })
        XCTAssertEqual(simd_distance(neck[0],[5,3,40]),0,accuracy:1e-8)
        let reverse = try XCTUnwrap(sections.first { abs($0[0].z-70)<1e-6 })
        XCTAssertEqual(simd_distance(reverse[0],[-7.2,12,70]),0,accuracy:1e-8)
        sweep.wall = 3
        XCTAssertThrowsError(try sweep.sections([path]))
        sweep.wall = 1
        sweep.controls?.reverse()
        XCTAssertThrowsError(try sweep.sections([path]))
        sweep.controls = nil
        sweep.up = [0,0,1]; sweep.fixedUp = true
        XCTAssertThrowsError(try sweep.sections([path]))
    }

    func testHollowRectangularDuctEllipseAndLinkedProfileVolumes() async throws {
        let spine = SpatialSketch([.init(.zero),.init([0,0,50])],smooth:false)
        let triangle = SpatialSketch([.init([5,2,1]),.init([5,14,1]),.init([5,2,9])],smooth:false,closed:true)
        let service = geometry
        for (design,expected) in [(SpatialLoft(profile:.rectangle,width:12,height:8,wall:1),1800.0),
                                  (SpatialLoft(profile:.ellipse,width:12,height:8),1200 * Double.pi),
                                  (SpatialLoft(profile:.sketch),2400.0)] {
            let paths = design.profile == .sketch ? [spine,triangle] : [spine]
            let body = try await service.spatialLoft(design,paths:paths,id:CADID())
            let props = try await service.properties(of:body)
            assertSolid(props,volume:expected,volumeAccuracy:0.01)
        }
    }

    func testUnequalCornerMatchingAndIndependentFourRailLoft() async throws {
        let bottom = SpatialSketch([.init([-10,-10,0]),.init([10,-10,0]),.init([10,10,0]),.init([-10,10,0])],smooth:false,closed:true)
        let top = SpatialSketch([.init([-8,7,40]),.init([8,7,40]),.init([0,-9,40])],smooth:false,closed:true)
        let transition = SpatialLoft(profile:.sections,matchCorners:true)
        let matched = try transition.sections([bottom,top])
        XCTAssertEqual(matched.map(\.count),[6,6])
        let service = geometry, body = try await service.spatialLoft(transition,paths:[bottom,top],id:CADID())
        let props = try await service.properties(of:body)
        XCTAssertGreaterThan(props.volume,4000)
        var elevated = bottom
        for i in elevated.stations.indices { elevated.stations[i].point.z = 50 }
        let guides = (0..<4).map { i in
            SpatialSketch([.init(bottom.stations[i].point,tangent:[Double(i),Double(-i),50]),elevated.stations[i]])
        }
        let loft = SpatialLoft(profile:.sections,railCount:4), paths = [bottom,elevated]+guides
        let rings = try loft.sections(paths)
        for i in 0..<4 {
            let curve = try guides[i].samples(subdivisions:6)
            XCTAssertEqual(simd_distance(rings[3][i],curve[3]),0,accuracy:1e-8)
        }
        let guided = try await service.spatialLoft(loft,paths:paths,id:CADID())
        let volume = try await service.properties(of:guided).volume
        XCTAssertGreaterThan(volume,15000)
    }
}

extension SpatialSketchTests {
    func testDeletingTheFirstStationKeepsTheSolvedPath() throws {
        var path = SpatialSketch([.init(.zero), .init([2,0,0],length:30), .init([30,25,0])],smooth:false)
        let solved = try path.solved()
        XCTAssertEqual(simd_distance(solved[1],[30,0,0]),0,accuracy:1e-8)
        try path.changeStation(at:0,inserting:nil)
        let remaining = try path.solved()
        XCTAssertEqual(remaining.count,2)
        for (before,after) in zip(solved.dropFirst(),remaining) { XCTAssertEqual(simd_distance(before,after),0,accuracy:1e-8) }
    }

    func testLinkedStationsFollowAnchorEditsAndSurviveInsertion() throws {
        var path = SpatialSketch([
            .init([10,0,0]), .init([8,0,0],link:.init(.offset,source:1)),
            .init([0,0,2],link:.init(.rotate,source:2,pivot:1,axis:.z,degrees:90)),
            .init(.zero,link:.init(.mirror,source:2,pivot:1,axis:.x)),
            .init([0,0,4],link:.init(.between,source:2,pivot:4,fraction:0.25))
        ],smooth:false)
        let first = try path.solved()
        XCTAssertEqual(first[1],[18,0,0]); XCTAssertEqual(simd_distance(first[2],[10,8,2]),0,accuracy:1e-8)
        XCTAssertEqual(first[3],[2,0,0]); XCTAssertEqual(first[4],[14,0,4])
        path.stations[0].point += [2,3,5]
        try path.changeStation(at:1,inserting:.init([13,3,5]))
        let changed = try path.solved()
        for i in 1..<first.count { XCTAssertEqual(simd_distance(first[i]+[2,3,5],changed[i+1]),0,accuracy:1e-8) }
        let saved = try JSONDecoder().decode(SpatialSketch.self,from:JSONEncoder().encode(path))
        XCTAssertThrowsError(try path.changeStation(at:2,inserting:nil))
        XCTAssertThrowsError(try path.changeStation(at:0,inserting:nil)); XCTAssertEqual(path,saved)
        try path.changeStation(at:1,inserting:nil)
        XCTAssertEqual(path.stations[4].link?.pivot,4)
        path.stations[4].link?.source = Int.min
        XCTAssertThrowsError(try path.solved())
        path.stations[4].link?.source = 5
        XCTAssertThrowsError(try path.solved())
        path.stations[4].link?.source = 2
        path.stations[4].length = 8
        XCTAssertThrowsError(try path.solved())
    }

    func testLayoutTracksSignedRollCollinearFeedsAndSharpCorners() throws {
        var path = SpatialSketch([.init([0,0,0]),.init([4,0,0]),.init([20,0,0],bendRadius:3),
                                  .init([20,20,0],bendRadius:5),.init([20,20,30],bendRadius:2),
                                  .init([10,20,30])],smooth:false)
        let route = try path.schedule(), layout = try XCTUnwrap(route.layout)
        XCTAssertEqual(layout.rows.map(\.station),[3,4,5]); XCTAssertEqual(layout.rows.map(\.rollDegrees),[0,90,-90])
        XCTAssertEqual(layout.rows.map(\.feedMM),[17,12,23]); XCTAssertEqual(layout.tailMM,8,accuracy:1e-8)
        XCTAssertEqual(layout.rows[2].developedMM+layout.tailMM,route.lengthMM,accuracy:1e-8)
        XCTAssertEqual(layout.csv.split(separator:"\n").count,5)
        XCTAssertTrue(layout.csv.contains("5,23.000000,-90.000000,90.000000,2.000000,"))
        path.stations[3].bendRadius = nil
        XCTAssertNil(try path.schedule().layout)
    }
}

extension SpatialSketchTests {
    func testCubicLoftFollowsHermiteRailsBetweenStationsAndNormalHandles() async throws {
        func loop(_ z: Double, _ edge: Double) -> SpatialSketch {
            SpatialSketch([.init([0,0,z]),.init([edge,0,z]),.init([edge,10,z]),.init([0,10,z])],smooth:false,closed:true)
        }
        let bottom = loop(0,10), top = loop(40,20)
        var design = SpatialLoft(profile:.sections,cubic:true,startNormal:1,endNormal:1)
        let controls = try design.sections([bottom,top])
        XCTAssertEqual(controls.count,4); XCTAssertEqual(controls[1][1].x,10)
        XCTAssertEqual(controls[2][1].x,20)
        let service = geometry, part = try await service.spatialLoft(design,paths:[bottom,top],id:CADID())
        let stats = try await service.properties(of:part)
        assertSolid(stats,volume:6000,volumeAccuracy:0.01)
        // Thin annular sector with radial side faces. A rotated wall can
        // have nearly zero projected flux about the volume reference plane.
        func sector(_ z: Double, _ r: Double, _ angle: Double) -> SpatialSketch {
            let corners = [(r,-10.9),(r,10.9),(r-3,10.9),(r-3,-10.9)]
            let stations = corners.map { radius, side -> SpatialSketch.Station in
                let t = (angle+side)*Double.pi/180
                return .init([radius*cos(t),radius*sin(t),z])
            }
            return SpatialSketch(stations,smooth:false,closed:true)
        }
        design.startNormal = 0.48; design.endNormal = 0.8
        for angle in [0.0,22.5] {
            let sections = [sector(0,68,angle),sector(40,48,angle),sector(79,32,angle),sector(108,39,angle)]
            let vane = try await service.spatialLoft(design,paths:sections,id:CADID())
            let measured = try await service.properties(of:vane)
            assertSolid(measured,volume:5267.15833,volumeAccuracy:0.01)
        }
        design.railCount = 1
        let rail = SpatialSketch([.init([10,0,0],tangent:[18,0,40]),.init([20,0,40],tangent:[0,0,40])])
        let paths = [bottom,top,rail]
        XCTAssertThrowsError(try design.sections(paths))
        design.startNormal = nil; design.endNormal = nil
        let poles = try design.sections(paths).map { $0[1] }
        let samples = try rail.samples(subdivisions:13)
        for k in 1..<13 {
            let t = Double(k)/13, u = 1-t, start = poles[0]*(u*u*u) + poles[1]*(3*u*u*t)
            let end = poles[2]*(3*u*t*t) + poles[3]*(t*t*t)
            XCTAssertEqual(simd_distance(start+end,samples[k]),0,accuracy:1e-9)
        }
        let guided = try await service.spatialLoft(design,paths:paths,id:CADID())
        let props = try await service.properties(of:guided)
        // One side gains a mean width of (18-0)/12, tapering to zero at the far edge.
        assertSolid(props,volume:6300,volumeAccuracy:0.01)
        design.railCount = 0
        let spans = try design.sections([bottom,loop(16,13),top])
        for i in 0..<4 { XCTAssertEqual(simd_distance(spans[3][i]-spans[2][i],spans[4][i]-spans[3][i]),0,accuracy:1e-9) }
    }
}

extension SpatialSketchTests {
    func testIndependentSectionScalesAndLocalOffsetsFollowTwist() async throws {
        let path = SpatialSketch([.init([0,0,0]),.init([0,0,60])],smooth:false)
        var p = SpatialLoft(profile:.rectangle,width:12,height:8,endScale:2,up:[1,0,0], endHeightScale:0.5,endOffset:[3,-4])
        let service = geometry, solid = try await service.spatialLoft(p,paths:[path],id:CADID())
        let stats = try await service.properties(of:solid)
        // Integral of (1+t)(1-t/2) on the unit interval equals 13/12.
        assertSolid(stats,volume:6240,volumeAccuracy:0.01)
        p.controls = [.init(fraction:0.5,scale:1.5,twistDegrees:90,heightScale:0.75,offset:[4,2])]
        p.ease = true
        let sections = try p.sections([path])
        let mid = try XCTUnwrap(sections.first { abs($0[0].z-30)<1e-6 })
        XCTAssertEqual(simd_distance(mid[0],[1,-5,30]),0,accuracy:1e-7)
        XCTAssertEqual(simd_distance(mid[1],mid[0]),18,accuracy:1e-7)
        XCTAssertEqual(simd_distance(mid[1],mid[2]),6,accuracy:1e-7)
        p.wall = 2
        XCTAssertThrowsError(try p.sections([path]))
        p.wall = 0
        p.profile = .circle
        p.controls = nil
        XCTAssertThrowsError(try p.sections([path]))
        p.profile = .ellipse
        p.endHeightScale = 4
        XCTAssertThrowsError(try p.sections([path]))
    }
}

extension SpatialSketchTests {
    func testCoincidentStationsCycleOnClickButDragTheSelectedPoint() throws {
        let p = CGPoint(x:100,y:80), points = [p,CGPoint(x:100,y:81),CGPoint(x:70,y:35),p]
        var selected = 2
        for next in [0,1,3,0] {
            let hit = try XCTUnwrap(SpatialStationHit(points,at:p,selected:selected))
            XCTAssertEqual(hit.pressed,selected == 2 ? 0 : selected); XCTAssertEqual(hit.clicked,next)
            selected = hit.clicked
        }
        XCTAssertNil(SpatialStationHit(points,at:.zero,selected:selected))
        XCTAssertEqual(SpatialStationHit(points,at:points[2],selected:selected)?.clicked,2)
    }
}

extension SpatialSketchTests {
    func testSimultaneousLoopClosureAndRedundancySolveAcrossStationOrder() throws {
        // The last station drives the first. The two equal lengths and
        // perpendicular diagonal independently constrain a right triangle.
        var sketch = SpatialSketch([.init([2,10,2]),.init([9,0,0]),.init([0,0,0])], smooth:false,closed:true,
            constraints:[.init(.fixed,stations:[3],point:[0,0,0]),
                         .init(.deltaX,stations:[3,2],value:12),
                         .init(.fixY,stations:[2],value:0),
                         .init(.fixZ,stations:[2],value:0),
                         .init(.equalLength,stations:[3,1,3,2]),
                         .init(.perpendicular,stations:[3,2,3,1]),
                         .init(.deltaZ,stations:[2,1],value:0),
                         .init(.distance,stations:[1,3],value:12)])
        let solved = try sketch.solve()
        XCTAssertEqual(solved.rank,9); XCTAssertEqual(solved.degreesOfFreedom,0)
        XCTAssertEqual(solved.mobility,[0,0,0]); XCTAssertEqual(solved.redundant,[8])
        XCTAssertLessThan(solved.maxResidual,1e-8)
        XCTAssertEqual(simd_distance(solved.points[0],[0,12,0]),0,accuracy:1e-7)
        XCTAssertEqual(simd_distance(solved.points[1],[12,0,0]),0,accuracy:1e-7)
        let roundTrip = try JSONDecoder().decode(SpatialSketch.self,from:JSONEncoder().encode(sketch))
        XCTAssertEqual(try roundTrip.solve(),solved)
        sketch.constraints?[7].value = 18
        XCTAssertThrowsError(try sketch.solved()) { error in
            XCTAssertTrue(error.localizedDescription.contains("#8"), error.localizedDescription)
        }
        sketch.constraints?.removeLast()
        sketch.constraints?[1].value = 21
        XCTAssertEqual(try sketch.solved()[0].y,21,accuracy:1e-7)
    }

    func test3DFreeMotionAndDragRespectLinksAndIncomingDimensions() throws {
        var sketch = SpatialSketch([.init([0,0,0]),.init([8,6,0],length:10),
            .init([0,0,2],link:.init(.rotate,source:2,pivot:1,axis:.z,degrees:90))],smooth:false,
            constraints:[.init(.fixed,stations:[1],point:.zero),.init(.fixZ,stations:[2],value:0)])
        let report = try sketch.solve()
        XCTAssertEqual(report.degreesOfFreedom,1); XCTAssertEqual(report.mobility,[0,1,1])
        XCTAssertEqual(report.redundant,[])
        let before = sketch.stations[2].link
        try sketch.drag(station:3,to:[-10,0,2])
        XCTAssertEqual(sketch.stations[2].link,before); XCTAssertEqual(sketch.stations[2].point,[0,0,2])
        let moved = try sketch.solved()
        XCTAssertEqual(simd_distance(moved[1],[0,10,0]),0,accuracy:1e-5)
        XCTAssertEqual(simd_distance(moved[2],[-10,0,2]),0,accuracy:1e-5)
        try sketch.drag(station:2,to:[3,12,4])
        let projected = try sketch.solved()
        XCTAssertEqual(simd_length(projected[1]),10,accuracy:1e-7); XCTAssertEqual(projected[1].z,0,accuracy:1e-7)
        XCTAssertEqual(projected[1].x,10/sqrt(17),accuracy:1e-3)
        XCTAssertThrowsError(try sketch.drag(station:0,to:.zero))
    }

    func test3DPlaneLineAndPairedAngles() throws {
        var sketch = SpatialSketch([.init([0,0,0]),.init([10,0,0]),.init([0,10,10]),
                                    .init([3,2,4]),.init([5,3,2]),.init([9,7,8])],smooth:false,
            constraints:[.init(.fixed,stations:[1],point:.zero),.init(.fixed,stations:[2],point:[10,0,0]),
                         .init(.fixed,stations:[3],point:[0,10,10]),.init(.coplanar,stations:[1,2,3,4]),
                         .init(.angle,stations:[1,2,1,4],value:60),.init(.distance,stations:[1,4],value:10),
                         .init(.midpoint,stations:[5,2,4]),.init(.pointOnLine,stations:[6,1,4])])
        let result = try sketch.solve(), points = result.points
        XCTAssertEqual(result.degreesOfFreedom,1); XCTAssertEqual(result.mobility,[0,0,0,0,0,1])
        XCTAssertEqual(points[3].x,5,accuracy:1e-7); XCTAssertEqual(points[3].y,points[3].z,accuracy:1e-7)
        XCTAssertEqual(simd_distance(points[4],(points[1]+points[3])/2),0,accuracy:1e-7)
        XCTAssertEqual(simd_length(simd_cross(points[3],points[5])),0,accuracy:1e-6)
        sketch.constraints?[7] = .init(.parallel,stations:[1,4,1,6])
        let parallel = try sketch.solve()
        XCTAssertEqual(parallel.degreesOfFreedom,1)
        XCTAssertEqual(simd_length(simd_cross(parallel.points[3],parallel.points[5])),0,accuracy:1e-6)
        sketch.constraints?[7] = .init(.coincident,stations:[6,3])
        XCTAssertEqual(try sketch.solve().degreesOfFreedom,0)
    }

    func test3DReferenceRemappingPinInputsAndInvalidDimensions() throws {
        let one = CADID(), two = CADID()
        var sketch = SpatialSketch([.init([1,2,3]),.init([5,6,7]),.init([11,12,13])],smooth:false,
            constraints:[.init(.fixed,stations:[2],point:[4,5,6],pin:.init(source:one,u:0.5,v:0.2)),
                         .init(.fixed,stations:[1],point:[1,1,1],pin:.init(source:two,u:0.3,v:0.9)),
                         .init(.fixed,stations:[3],point:[11,12,13],pin:.init(source:one,u:0.8,v:0.3))])
        XCTAssertEqual(sketch.pinSources,[one,two])
        XCTAssertThrowsError(try SpatialFeature.path(sketch).validate(inputs:[.featureSource(two),.featureSource(one)]))
        try SpatialFeature.path(sketch).validate(inputs:[.featureSource(one),.featureSource(two)])
        let original = sketch
        XCTAssertThrowsError(try sketch.changeStation(at:1,inserting:nil)); XCTAssertEqual(sketch,original)
        try sketch.changeStation(at:1,inserting:.init([5,2,3]))
        XCTAssertEqual(sketch.constraints?.map(\.stations),[[3],[1],[4]])
        try sketch.changeStation(at:1,inserting:nil)
        XCTAssertEqual(sketch,original)
        let malformed: [SpatialSketch.Constraint] = [
            .init(.distance,stations:[1,2],value:0),.init(.fixX,stations:[Int.min],value:3),
            .init(.deltaY,stations:[1,3],value:.infinity),.init(.angle,stations:[1,2,2,3],value:181),
            .init(.parallel,stations:[1,1,2,3]),.init(.midpoint,stations:[1,2]),
            .init(.distance,stations:[1,2],value:5,pin:.init(source:one,u:0,v:0)),
            .init(.fixed,stations:[1]),.init(.coincident,stations:[1,2])
        ]
        for rule in malformed {
            sketch.constraints = [rule]
            XCTAssertThrowsError(try sketch.solved(),rule.kind.rawValue)
        }
    }
}

extension SpatialSketchTests {
    func testPinnedCoordinatesOverrideSeedAndRejectConflictsWithoutMutation() throws {
        let source = CADID()
        var path = SpatialSketch([.init(.zero),.init(.zero),.init(.zero)],smooth:false,constraints:[
            .init(.fixed,stations:[1],point:[2,3,4],pin:.init(source:source,u:0.3,v:0.2)),
            .init(.fixed,stations:[2],point:[7,8,9],pin:.init(source:source,u:0.7,v:0.2)),
            .init(.fixY,stations:[3],value:8),.init(.fixY,stations:[2],value:8)])
        let solution = try path.solve()
        XCTAssertEqual(solution.rank,7); XCTAssertEqual(solution.mobility,[0,0,2])
        XCTAssertEqual(solution.redundant,[4]); XCTAssertEqual(solution.iterations,0)
        try path.drag(station:3,to:[15,13,10])
        XCTAssertEqual(try path.solved(),[[2,3,4],[7,8,9],[15,8,10]])
        path.constraints?[3].value = 12
        let before = path
        XCTAssertThrowsError(try path.drag(station:3,to:[80,3,4])); XCTAssertEqual(path,before)
        let driven = SpatialSketch([.init(.zero),.init([4,5,6],relation:.x,length:5),
                                    .init([5,10,2],relation:.perpendicular,equalLength:true)])
        let report = try driven.solve()
        XCTAssertEqual(report.rank,5); XCTAssertEqual(report.degreesOfFreedom,4)
        XCTAssertEqual(report.mobility,[3,3,3]); XCTAssertEqual(report.points,try driven.solved())
    }
}

extension SpatialSketchTests {
    func testLongHingedChainProjectsDragWithoutChangingChordLengths() throws {
        let n = 64
        var path = SpatialSketch((0..<n).map { i in
            .init([Double(i),Double(i%2),Double(i%3)])
        }, smooth:false, constraints:[.init(.fixed,stations:[1],point:.zero)])
        let before = try path.solved()
        for i in 1..<n { path.stations[i].length = simd_distance(before[i],before[i-1]) }
        let target = SIMD3<Double>(5,10,0)
        try path.drag(station:n,to:target)
        let after = try path.solve()
        XCTAssertEqual(after.rank,n+2); XCTAssertEqual(simd_distance(after.points[0],.zero),0,accuracy:1e-7)
        XCTAssertEqual(simd_distance(after.points[n-1],target),0,accuracy:1e-5)
        for i in 1..<n {
            XCTAssertEqual(simd_distance(after.points[i],after.points[i-1]), simd_distance(before[i],before[i-1]),accuracy:1e-7)
        }
    }
}

extension SpatialSketchTests {
    func testIndependentRebuildPreservesOrderAndIsolatesMissingSources() async throws {
        let evaluator = PartEvaluator(geometry: geometry)
        let empty = PartPackage(manifest: PartManifest(occt: geometry.version))
        var package = empty
        var valid = [CADID]()
        for i in 1...6 {
            let length = Double(i) * 10, path = SpatialSketch([.init(.zero), .init([0,0,length])], smooth: false)
            var source = Feature(.spatial(.path(path)), inputs: [])
            source.enabled = i != 3
            let loft = Feature(.spatial(.loft(SpatialLoft(width: 10, wall: 1))), inputs: [.featureSource(source.id)])
            if source.enabled { valid.append(loft.id) }
            package.manifest.features += [source, loft]
        }
        // A pinned path must wait for its surface, and its consumer can be
        // separated from it by other independent profiles in the same batch.
        let panel = SurfaceDesign(width: 100, height: 40, depth: 3, patches: [.init(heights: Array(repeating: 0, count: 16))])
        let surface = Feature(.spatial(.surface(panel)), inputs: [])
        let pin = SpatialSketch.Pin(source: surface.id, u: 0.75, v: 0.5, offset: 3)
        let path = SpatialSketch([.init([75,20,0]), .init([75,20,40])], smooth: false, constraints: [
            .init(.fixed, stations: [1], pin: pin), .init(.fixed, stations: [2], point: [75,20,40])
        ])
        let spine = Feature(.spatial(.path(path)), inputs: [.featureSource(surface.id)])
        let sweep = Feature(.spatial(.loft(SpatialLoft(width: 4))), inputs: [.featureSource(spine.id)])
        func section(_ z: Double) -> Feature {
            let loop = SpatialSketch([.init([0,0,z]), .init([4,0,z]), .init([4,5,z]), .init([0,5,z])],
                                     smooth: false, closed: true)
            return Feature(.spatial(.path(loop)), inputs: [])
        }
        let bottom = section(0), top = section(10)
        let inputs: [FeatureInput] = [.featureSource(bottom.id), .featureSource(top.id)]
        let early = Feature(.spatial(.loft(SpatialLoft(profile: .sections))), inputs: inputs)
        let joined = Feature(.spatial(.loft(SpatialLoft(profile: .sections))), inputs: inputs)
        package.manifest.features += [surface, spine, bottom, early, top, joined, sweep]
        valid += [surface.id, joined.id, sweep.id]
        let cold = try await evaluator.evaluate(package)
        guard case .blocked = cold.states[early.id] else { return XCTFail("A later section cannot satisfy an earlier loft") }
        let volumes = cold.bodies.suffix(2).map { $0.scene.properties.volume }
        XCTAssertEqual(try XCTUnwrap(volumes.first), 200, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(volumes.last), 4 * .pi * 37, accuracy: 1e-5)
        XCTAssertEqual(cold.states[package.manifest.features[4].id], .suppressed)
        guard case .blocked = cold.states[package.manifest.features[5].id] else {
            return XCTFail("A suppressed profile must block only its consumer")
        }
        XCTAssertEqual(cold.bodies.map(\.version.featureId), valid)
        // An empty predecessor forces ordinary incremental evaluation with no reusable models.
        let prior = try await evaluator.evaluate(empty)
        let replay = try await evaluator.evaluate(cold.package, reusing: prior)
        XCTAssertEqual(replay.states, cold.states)
        XCTAssertEqual(replay.bodies.map(\.version), cold.bodies.map(\.version))
        for (a, b) in zip(replay.bodies, cold.bodies) {
            XCTAssertEqual(a.scene.properties.volume, b.scene.properties.volume, accuracy: 1e-8)
            XCTAssertEqual(a.scene.mesh.faceReferences, b.scene.mesh.faceReferences)
            XCTAssertEqual(a.scene.mesh.indices, b.scene.mesh.indices)
        }
    }
}
