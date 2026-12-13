import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SweepWallPlacementTests: XCTestCase {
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
