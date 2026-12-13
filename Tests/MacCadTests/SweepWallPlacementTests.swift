import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SweepWallPlacementTests: XCTestCase {
    func testSignedSemicirclesAndMajorArcsKeepExactSolidAndHollowSections() async throws {
        let basis = SketchFrame(.xy), radius = 24.0
        let round = SketchDraft.circleDraft(.zero, radius: 3)
        let rectangle = try SketchDraft.rectangle(Point2(-3, -4), Point2(3, 4))
        let cases: [(degrees: Double, profile: SketchDraft, wall: Double?, area: Double, outer: Double)] = [
            (180, round, nil, 9 * .pi, 27),
            (-180, rectangle, 1, 48 - 24, 28),
            (270, round, 1, 5 * .pi, 27),
            (-270, rectangle, nil, 48, 28),
            (330, round, nil, 9 * .pi, 27)
        ]
        for sample in cases {
            let sweep = sample.degrees * .pi / 180
            let arc = SketchEntity(.arc(center: .zero, radius: radius, startAngle: 0, sweep: sweep))
            let frame = try SketchFrame.perpendicularToPath(arc.curve, at: .start, in: basis)
            let label = "\(sample.degrees)°"
            assertDistance(frame.origin, SIMD3(radius, 0, 0), label)
            assertDistance(frame.normal, SIMD3(0, sweep > 0 ? 1 : -1, 0), label)
            let parameters = try SweepParameters(pathEntityIds: [arc.id], wallThickness: sample.wall)
            let solid = try await geometry.sweep(sample.profile.entities, frame: frame, path: [arc],
                                                 pathFrame: basis, parameters: parameters, id: CADID())
            let properties = try await geometry.properties(of: solid)
            let lo = sample.degrees == 180 ? 0 : -sample.outer
            let hi = sample.degrees == -180 ? 0 : sample.outer
            assertSolid(properties, volume: sample.area * radius * abs(sweep),
                        min: SIMD3(-sample.outer, lo, -3), max: SIMD3(sample.outer, hi, 3), label)
        }
    }

    @MainActor func testMajorArcSweepFromEndKeepsCapReferencesAcrossEditAndReopen() async throws {
        let history = makeHistory(), basis = SketchFrame(.xz)
        let arc = SketchEntity(.arc(center: Point2(3, 11), radius: 20, startAngle: 0, sweep: -3 * .pi / 2))
        let path = Feature.sketch(SketchDraft(entities: [arc]), on: .xz, offset: 4)
        let frame = try SketchFrame.perpendicularToPath(arc.curve, at: .end, in: basis.offsetAlongNormal(by: 4))
        assertDistance(frame.origin, SIMD3(3, -4, 31))
        assertDistance(frame.normal, SIMD3(-1, 0, 0))
        let section = Feature(.sketch(.init(frame: frame, draft: .circleDraft(.zero, radius: 3))),
                              inputs: [.pathNormal(path.id, arc.id, .end)])
        let sweep = Feature(.sweep(try .init(pathEntityIds: [arc.id], wallThickness: 1)),
                            inputs: [.profile(section.id), .profile(path.id)])
        try await append([path, section, sweep], to: history)
        let original = try firstBody(in: history)
        let near = try await original.planarFace(normal: SIMD3(1, 0, 0), offset: 3, geometry: geometry)
        let far = try await original.planarFace(normal: SIMD3(0, 0, 1), offset: 11, geometry: geometry)
        XCTAssertNotEqual(near, far)
        let cap = try await geometry.frame(of: near, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: cap, draft: .circleDraft(.zero, radius: 1))),
                                    inputs: [.face(original.version, near)], to: history)

        // Both end faces become coplanar with the same outward normal at 180°.
        // They must remain distinct and the dependent sketch must follow the moving one.
        try await editFeature(path.id, in: history, checkDownstream: true) { feature in
            guard case .sketch(var p) = feature.parameters else { return XCTFail("Missing arc sketch") }
            p.entities[0].curve = .arc(center: Point2(3, 11), radius: 20, startAngle: 0, sweep: -.pi)
            feature.parameters = .sketch(p)
        }
        let saved = try await roundTrip(history, named: "Return bend.maccad")
        assertValid(saved, section.id, sweep.id, witness.id)
        let placed = try XCTUnwrap(saved.sketches[section.id])
        assertDistance(placed.frame.origin, SIMD3(-17, -4, 11))
        assertDistance(placed.frame.normal, SIMD3(0, 0, -1))
        let body = try XCTUnwrap(saved.versions[original.version])
        assertSolid(body.scene.properties, volume: 100 * .pi * .pi)
        XCTAssertEqual(body.scene.mesh.planarFaceKeys.count, 2)
        for (key, x) in [(near, -17.0), (far, 23.0)] {
            let plane = try await geometry.plane(ofFace: key, on: body.scene.solid)
            let (area, center) = try await geometry.measure(body.scene.solid, key: key, kind: .area)
            assertDistance(plane.normal, SIMD3(0, 0, 1))
            assertDistance(center, SIMD3(x, -4, 11))
            XCTAssertEqual(area, 5 * .pi, accuracy: 1e-7)
            let bore = try await geometry.contains(center, onPlanarFace: key, of: body.scene.solid)
            XCTAssertFalse(bore)
        }
    }

    func testWallPlacementRequiresThicknessAndPreservesLegacySweepEncoding() throws {
        let path = [CADID()]
        let prior = try SweepParameters(pathEntityIds: path, wallThickness: 1)
        let legacy = try JSONEncoder().encode(prior)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("wallPlacement"))
        XCTAssertEqual(try JSONDecoder().decode(SweepParameters.self, from: legacy).wallPlacement, .inward)
        for side in [SweepParameters.WallPlacement.centered, .outward] {
            XCTAssertThrowsError(try SweepParameters(pathEntityIds: path, wallPlacement: side))
            let p = try SweepParameters(pathEntityIds: path, wallThickness: 2, wallPlacement: side)
            let saved = try JSONEncoder().encode(p)
            XCTAssertEqual(try JSONDecoder().decode(SweepParameters.self, from: saved), p)
        }
    }

    func testBothOffsetSurfacesFollowEverySectionThroughAnElbow() async throws {
        let route = [SketchEntity(.line(.zero, Point2(12, 0))),
                     SketchEntity(.arc(center: Point2(12, 20), radius: 20, startAngle: -.pi / 2, sweep: .pi / 2))]
        let length = 12 + 10 * Double.pi
        let circle = SketchDraft.circleDraft(.zero, radius: 4)
        let rect = try SketchDraft.rectangle(Point2(-3, -5), Point2(3, 5))
        var rounded = SketchDraft(), hex = SketchDraft()
        try rounded.positionedRoundedRectangle(lowerLeft: Point2(-3, -5), width: 6, height: 10, radius: 2)
        try hex.positionedRegularPolygon(center: .zero, radius: 6, sides: 6, orientation: .flatBottom)
        func rectangle(_ d: Double) -> Double { (6 + 2 * d) * (10 + 2 * d) }
        func area(_ d: Double) -> [Double] {
            let apothem = 6 * cos(Double.pi / 6) + d
            return [.pi * pow(4 + d, 2), rectangle(d), rectangle(d) - (4 - .pi) * pow(2 + d, 2),
                    6 * tan(Double.pi / 6) * apothem * apothem]
        }
        for side in SweepParameters.WallPlacement.allCases {
            let outside: Double = side == .outward ? 1 : side == .centered ? 0.5 : 0
            let params = try SweepParameters(pathEntityIds: route.map(\.id), wallThickness: 1, wallPlacement: side)
            for (i, sketch) in [circle, rect, rounded, hex].enumerated() {
                let body = try await geometry.sweep(sketch.entities, frame: .init(.yz), path: route,
                                                    pathFrame: .init(.xy), parameters: params, id: CADID())
                let props = try await geometry.properties(of: body)
                let material = area(outside)[i] - area(outside - 1)[i]
                XCTAssertEqual(props.volume, material * length, accuracy: 1e-5, "section \(i), \(side)")
                let section = try await geometry.section(of: body, origin: SIMD3(6, 0, 0), normal: SIMD3(1, 0, 0))
                XCTAssertEqual(try XCTUnwrap(section).area, material, accuracy: 1e-6)
            }
        }
    }

    func testOutwardSweepRejectsInnerBendCollapseEvenWithAValidBore() async throws {
        let path = SketchEntity(.circle(center: .zero, radius: 5))
        let profile = SketchDraft.circleDraft(Point2(5, 0), radius: 4)
        let params = try SweepParameters(pathEntityIds: [path.id], wallThickness: 1.5, wallPlacement: .outward)
        do {
            _ = try await geometry.sweep(profile.entities, frame: .init(.xz), path: [path],
                                         pathFrame: .init(.xy), parameters: params, id: CADID())
            XCTFail("The outer wall passes through the center of the path.")
        } catch is GeometryFailure {}
    }

    func testNearlyCompleteBendKeepsItsInsideRimsDistinct() async throws {
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: 0, sweep: 2 * .pi - 2e-5))
        let frame = try SketchFrame.perpendicularToPath(arc.curve, at: .start, in: .init(.xy))
        let parameters = try SweepParameters(pathEntityIds: [arc.id])
        // The centerline gap is 0.0002 mm, but the inside gap shrinks to 0.00002 mm.
        do {
            _ = try await geometry.sweep(SketchDraft.circleDraft(.zero, radius: 9).entities,
                                         frame: frame, path: [arc], pathFrame: .init(.xy),
                                         parameters: parameters, id: CADID())
            XCTFail("The two ends would merge along the inside of the bend.")
        } catch let failure as GeometryFailure {
            XCTAssertTrue(failure.fields.contains(.path), failure.message)
        }
    }

    func testTangentExitOfMajorArcMustClearItsOwnInlet() async throws {
        let angle = 11 * Double.pi / 6
        let bend = SketchEntity(.arc(center: .zero, radius: 20, startAngle: 0, sweep: angle))
        let exit = 20 * Point2(cos(angle), sin(angle))
        let tail = SketchEntity(.line(exit, exit + 20 * Point2(-sin(angle), cos(angle))))
        let frame = try SketchFrame.perpendicularToPath(bend.curve, at: .start, in: .init(.xy))
        let parameters = try SweepParameters(pathEntityIds: [bend.id, tail.id])
        func volume(radius: Double) async throws -> Double {
            let profile = SketchDraft.circleDraft(.zero, radius: radius)
            let solid = try await geometry.sweep(profile.entities, frame: frame, path: [bend, tail],
                                                 pathFrame: .init(.xy), parameters: parameters, id: CADID())
            return try await geometry.properties(of: solid).volume
        }
        // Both radii fit the bend. The exit line passes just 2.68 mm from the inlet center.
        let thin = try await volume(radius: 1)
        XCTAssertEqual(thin, .pi * (20 * angle + 20), accuracy: 1e-5)
        do {
            _ = try await volume(radius: 2)
            XCTFail("The exit crosses the inlet even though the two path segments are adjacent.")
        } catch let failure as GeometryFailure {
            XCTAssertTrue(failure.fields.contains(.path), failure.message)
        }
    }
}

extension SweepWallPlacementTests {
    @MainActor func testWallPlacementPreviewEditReopenAndLibraryCopyPreserveTheSketchBore() async throws {
        let history = makeHistory()
        let circle = Feature.sketch(.circleDraft(.zero, radius: 3), on: .yz)
        let line = SketchEntity(.line(.zero, Point2(20, 0)))
        let route = Feature.sketch(.init(entities: [line]))
        func wall(_ d: Int) throws -> [DocumentParameter] {
            [.init(name: "jacket", kind: .length, formula: try .init("\(d) mm", unit: .mm))]
        }
        try await setParameters(wall(2), in: history)
        try await append([circle, route], to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.sweep)
        doc.focusSweepReference(.path)
        doc.selectSketchPath(.init(profile: route.id, entity: line.id, isAxis: false), additive: false, generation: doc.viewportGeneration)
        doc.setSweepHollow(true)
        doc.setSweepWallPlacement(.centered)
        await doc.previewCommand { $0.amount = "jacket" }
        let centered = try doc.firstPreviewBody()
        XCTAssertEqual(centered.scene.properties.volume, 240 * .pi, accuracy: 1e-6)
        await doc.changeAndApply { $0.sweep.wallPlacement = .outward }
        let body = try doc.firstBody()
        XCTAssertEqual(body.scene.properties.volume, 320 * .pi, accuracy: 1e-6)
        let feature = try XCTUnwrap(doc.selectedRecord)
        let cap = try await body.planarFace(normal: SIMD3(1, 0, 0), offset: 20, geometry: geometry)
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.sweep.wallPlacement, .outward)
        XCTAssertEqual(doc.command?.amount, "jacket")
        doc.setSweepHollow(false)
        XCTAssertEqual(doc.command?.sweep.wallPlacement, .inward)
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(wall(4), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Outer jacket.maccad")
        let newBody = try XCTUnwrap(saved.versions[body.version])
        XCTAssertEqual(newBody.scene.properties.volume, 800 * .pi, accuracy: 1e-6)
        let end = try await geometry.measure(newBody.scene.solid, key: cap, kind: .area)
        XCTAssertEqual(end.0, 40 * .pi, accuracy: 1e-6)
        let captured = try await history.captureLibraryPart(bodyID: body.id)
        let copied = try firstBody(in: captured)
        XCTAssertNotEqual(copied.id, body.id)
        XCTAssertEqual(copied.scene.properties.volume, newBody.scene.properties.volume, accuracy: 1e-6)
    }
}

extension SweepWallPlacementTests {
    func testUnequalClosedDuctKeepsTheAuthoredRouteWhenWallsGrowOutward() async throws {
        let route = SketchEntity(.circle(center: .zero, radius: 20))
        let polygon = SketchDraft.polygon([Point2(17, -7), Point2(23, -3), Point2(23, 3), Point2(17, 7)])
        let edges = [2, 0, 3, 1].map { polygon.entities[$0] }
        let dims = try XCTUnwrap(SweepWallSection(sketch: .init(entities: edges)))
        let slope = sqrt(13.0) / 3
        // The short vertical side grows by 2 * (slope - 2/3) per mm of offset.
        XCTAssertEqual(try XCTUnwrap(dims.shortestEdge(atOffset: 1)), 6 + 2 * (slope - 2.0 / 3.0), accuracy: 1e-9)
        func volume(at d: Double) -> Double {
            // Integrate 2π(20+x) times height (10+2d√13/3−4x/3) from −a to +a.
            let a = 3 + d
            let area = 2 * a * (10 + 2 * d * slope)
            return 2 * .pi * (20 * area - 8 * a * a * a / 9)
        }
        for (placement, outer) in [(SweepParameters.WallPlacement.outward, 1.0), (.centered, 0.5)] {
            let p = try SweepParameters(pathEntityIds: [route.id], wallThickness: 1, wallPlacement: placement)
            let result = try await geometry.sweep(edges, frame: .init(.xz), path: [route],
                                                  pathFrame: .init(.xy), parameters: p, id: CADID())
            let props = try await geometry.properties(of: result)
            XCTAssertEqual(props.volume, volume(at: outer) - volume(at: outer - 1), accuracy: 1e-5)
        }
    }
}
