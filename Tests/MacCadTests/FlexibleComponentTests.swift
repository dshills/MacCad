import Foundation
import CoreGraphics
@testable import MacCadCore
@testable import MacCad
import MacCadSketch
import simd
import XCTest

final class FlexibleComponentTests: XCTestCase {
    typealias Flex = FlexibleComponent

    @MainActor func testMetalPanelInstancesTrackBothBatchesAndMatchCPUMesh() async throws {
        let service = geometry, support = CADID()
        let scene = try await service.scene(for: service.box(width: 12, depth: 10, height: 4))
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([scene.mesh])
        renderer.bodyAppearance.sources = [(support, scene.mesh)]
        var panels: [Flex] = []
        // The 52nd patch starts a second constant-buffer batch.
        for i in 0..<56 {
            let p = SIMD3<Double>(Double(i%8)*14, Double(i/8)*14, 10)
            var panel = Flex(name: "Panel \(i)", kind: .membrane, anchors: [
                .init(point: p), .init(point: p+[12,0,0]),
                .init(body: support, point: p+[12,12,1]), .init(body: support, point: p+[0,12,0])
            ])
            panel.camberMM = i.isMultiple(of: 2) ? 1 : -1
            panels.append(panel)
        }
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: [112,98,22])
        func frame() async throws -> Data {
            let image = try await renderer.captureViewport(width: 320, height: 256, camera: camera,
                framing: nil, blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background,
                contourWidth: 1, studio: nil)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        let empty = try await frame()
        renderer.flexibleScene = FlexibleScene(items: panels)
        let initial = try await frame()
        XCTAssertEqual(renderer.gpuMembraneCount, 56); XCTAssertFalse(initial == empty)
        renderer.setBodyOffsets([[0,0,5]])
        let moved = try await frame()
        XCTAssertFalse(initial == moved)
        renderer.allowsGPUMembranes = false
        let reference = try await frame()
        XCTAssertEqual(renderer.gpuMembraneCount, 0)
        // Float arithmetic can change subpixel edge coverage and highlights.
        let diff = zip(moved,reference).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }
        XCTAssertLessThan(Double(diff) / Double(reference.count), 0.35)
    }

    func testLoadedAndLooseCableFollowTransformedSupport() throws {
        let support = CADID()
        var rope = Flex(name: "Lift", kind: .cable, anchors: [.init(point: .zero), .init(body: support, point: [100,0,0])])
        rope.restMM = 110; rope.rateNPerMM = 3
        let free = try rope.evaluate()
        let path = zip(free.path, free.path.dropFirst()).reduce(0.0) { $0 + simd_distance($1.0, $1.1) }
        XCTAssertEqual(path, 110, accuracy: 1e-7); XCTAssertLessThan(free.path[12].z, 0)
        XCTAssertEqual(free.report.slackMM, 10); XCTAssertEqual(free.report.forceN, 0)
        let pose = AssemblyRigidPose(rotation: simd_quatd(angle: .pi / 2, axis: [0,0,1]), translation: [0,20,0])
        let taut = try rope.evaluate(placements: [support: pose])
        XCTAssertEqual(taut.path.count, 2); XCTAssertEqual(try XCTUnwrap(taut.report.forceN), 30, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(taut.report.energyJ), 0.15, accuracy: 1e-7)
        XCTAssertThrowsError(try Flex.validate([rope], bodies: []))
    }

    func testBeltTangenciesIdlersAndInvalidRoutes() throws {
        var belt = Flex(name: "Belt", kind: .belt, anchors: [
            .init(point: .zero, pulleyMM: 10), .init(point: [100,0,0], pulleyMM: 20)
        ])
        let expected = 2 * sqrt(9900.0) + 30 * Double.pi + 20 * asin(0.1), shape = try belt.evaluate()
        XCTAssertEqual(try XCTUnwrap(shape.report.lengthMM), expected, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(shape.report.wrapsDegrees).reduce(0,+), 360, accuracy: 1e-7)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(shape.path.first), try XCTUnwrap(shape.path.last)), 1e-9)
        belt.anchors.insert(.init(point: [50,-13,0], pulleyMM: -6), at: 1)
        XCTAssertLessThan(try XCTUnwrap(belt.evaluate().report.wrapsDegrees)[1], 0)
        belt.anchors[1].point.z = 2
        XCTAssertThrowsError(try belt.evaluate())
        belt.anchors[1].point = [10,0,0]
        XCTAssertThrowsError(try belt.evaluate())
    }

    func testDrivenSupportSurvivesParameterRenameAndBuildsIndexedSurface() throws {
        var manifest = PartManifest(occt: "7.9.0")
        manifest.setParameters([.init(name: "span", kind: .length, formula: try ParameterFormula("120 mm", unit: .mm))])
        var cable = Flex(name: "Wire", kind: .cable, anchors: [.init(point: .zero), .init(point: [55,0,0])])
        cable.anchors[1].xFormula = try ParameterFormula("span / 2", unit: .mm)
        manifest.flexibleComponents = [cable]
        XCTAssertEqual(try manifest.parameterUsage()["span"]?.flexibleComponents, ["Wire"])
        try manifest.resolveParameters()
        XCTAssertEqual(manifest.flexibleComponents?.first?.anchors.last?.point.x, 60)
        try manifest.renameParameter("span", to: "bridge")
        manifest.setParameters([.init(name: "bridge", kind: .length, formula: try ParameterFormula("160 mm", unit: .mm))])
        try manifest.resolveParameters()
        let driven = try XCTUnwrap(manifest.flexibleComponents?.first)
        XCTAssertEqual(driven.anchors.last?.xFormula?.text, "bridge / 2")
        let shape = try driven.evaluate()
        XCTAssertEqual(shape.report.lengthMM, 80)
        var surface = FlexibleSurface()
        surface.append(driven, shape)
        XCTAssertEqual(surface.indices.count, 12 * 6 + 2 * 10 * 3)
        XCTAssertLessThan(Int(try XCTUnwrap(surface.indices.max())), surface.vertices.count)
        XCTAssertEqual(surface.vertices.last?.position.x, 80)
    }

    func testSpringCompressionAndPanelPersistence() throws {
        var spring = Flex(name: "Return", kind: .spring, anchors: [.init(point: .zero), .init(point: [0,0,20])])
        spring.restMM = 24; spring.rateNPerMM = 2
        XCTAssertEqual(try spring.evaluate().report.forceN, -8)
        spring.turns = 12
        XCTAssertThrowsError(try spring.evaluate())
        var panel = Flex(name: "Sail", kind: .membrane, anchors: [
            .init(point: .zero), .init(point: [20,0,0]), .init(point: [20,30,0]), .init(point: [0,30,0])
        ])
        XCTAssertEqual(try XCTUnwrap(panel.evaluate().report.areaMM2), 600, accuracy: 1e-7)
        panel.camberMM = 5
        let curved = try panel.evaluate()
        XCTAssertGreaterThan(try XCTUnwrap(curved.report.areaMM2), 600)
        XCTAssertEqual(curved.nodes[curved.nodes.count / 2], [10,15,5])
        var manifest = PartManifest(occt: "7.9.0")
        manifest.flexibleComponents = [panel]
        let data = try JSONEncoder().encode(manifest)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: data).flexibleComponents, [panel])
        panel.anchors.swapAt(1,2)
        XCTAssertThrowsError(try panel.evaluate())
    }
}
