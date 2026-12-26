import AppKit
import CryptoKit
import Foundation
import Metal
import simd
import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class AssemblyGPU: XCTestCase {
    @MainActor func testDenseSweepPreservesMovingOrderAndExactProbeLimit() async throws {
        let service = geometry
        let (_, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let shifted = try await service.translatedScene(of: stock.scene, by: SIMD3(1, 0, 0))
        let fixed = (0..<17).map { _ in
            AssemblyInterference.ProbeBody(id: CADID(), solid: shifted.solid, properties: shifted.properties)
        }
        let moving = (0..<16).map { _ in
            AssemblyInterference.ProbeBody(id: CADID(), solid: stock.scene.solid, properties: stock.scene.properties)
        }
        // The moving set sorts first spatially but comes last in the model.
        // Its internal pairs are verified, leaving exactly 256 or 272 probes.
        let stages = Dictionary(uniqueKeysWithValues: moving.map { ($0.id, 1) })
        for count in [16, 17] {
            let result = try await AssemblyInterference.check(
                solids: Array(fixed.prefix(count)) + moving, moving: Set(stages.keys),
                gapRule: .init(minimum: 0, bodyID: nil), verifiedStages: stages, using: service)
            XCTAssertEqual(result.issues, count == 16 ? [] : [.probeLimit])
            XCTAssertEqual(result.overlaps.count, AssemblyInterference.maximumPairProbes)
            for (index, hit) in result.overlaps.enumerated() {
                XCTAssertEqual(hit.firstBodyID, fixed[index % count].id)
                XCTAssertEqual(hit.secondBodyID, moving[index / count].id)
            }
        }
    }

    @MainActor func testAuthoredSurveyStaysWithItsOwnSnapshot() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(thickness: 8, geometry: service)
        func addInstance(_ x: Double) async throws -> CADID {
            let feature = try await add(.bodyInstance(.init(translation: SIMD3(x, 0, 0))),
                                        inputs: [.target(base.version)], to: history)
            return try bodyFor(feature.id, in: history).id
        }
        func check(_ part: PartEvaluation, _ ids: Set<CADID>? = nil) async throws -> AssemblyInterference.Report {
            try await AssemblyInterference.survey(in: part, involving: ids ?? Set(part.active.keys), using: service).report
        }
        let far = try await addInstance(90)
        let original = history.current
        let clear = try await check(original)
        XCTAssertEqual(clear, .init())
        XCTAssertEqual(original.assembledSurvey?.report, clear)
        let near = try await addInstance(1)
        let changed = try await check(history.current)
        XCTAssertEqual(changed.collidingBodyIDs, [base.id, near])
        let subset = try await check(history.current, [far])
        XCTAssertEqual(subset, clear)
        let repeated = try await check(history.current)
        XCTAssertEqual(repeated, changed)
        let previous = try await check(original)
        XCTAssertEqual(previous, clear)
    }

    // Run the same ordered Double-precision rejection as the production scan,
    // excluding OCCT narrow-phase work shared by both routes.
    private func probes(_ boxes: [AssemblyInterference.Box], mask: [UInt32]?, minimum: Double) -> [Int] {
        var result = [Int]()
        for index in boxes.indices {
            let (low, high) = boxes[index]
            guard let mask else {
                // Retain the original CPU range loop as the baseline.
                for other in (index + 1)..<boxes.count {
                    let (a, b) = boxes[other]
                    if AssemblyInterference.needsProbe(low, high, a, b, minimum) { result.append(index * boxes.count + other) }
                }
                continue
            }
            var row = AssemblyInterference.CandidateRow(start: index + 1, count: boxes.count, index: index, mask: mask)
            while let other = row.next() {
                let (a, b) = boxes[other]
                if AssemblyInterference.needsProbe(low, high, a, b, minimum) { result.append(index * boxes.count + other) }
            }
        }
        return result
    }

    func testBroadPhasePreservesOrderedPairsAndFallback() async throws {
        let boxes: [AssemblyInterference.Box] = (0..<399).map { i in
            // Non-aligned final word, touching and near misses, coordinates
            // beyond Float precision. The GPU must only add false positives.
            let origin = SIMD3(Double(i % 7) * 1.01, Double(i / 7 % 8), Double(i / 56) + 1e9)
            return (origin, origin + SIMD3(1, 1, 1.001))
        }
        let imperial = boxes.count * (boxes.count - 1) / 2
        #if DEBUG
        XCTAssertTrue(AssemblyInterference.prefersMetal(comparisons: imperial, minimum: 0))
        #else
        XCTAssertFalse(AssemblyInterference.prefersMetal(comparisons: imperial, minimum: 0))
        XCTAssertFalse(AssemblyInterference.prefersMetal(comparisons: imperial, minimum: 0.25))
        #endif
        XCTAssertTrue(AssemblyInterference.prefersMetal(comparisons: 499_500, minimum: 0))
        let small = try await AssemblyInterference.broadPhase(boxes, moving: 1, minimum: 0)
        XCTAssertNil(small)
        // Simulate a long command without actually blocking the machine's GPU.
        let budget = AssemblyInterference.ScreeningBudget()
        let completed = await budget.wait(milliseconds: 100) { finish in
            finish(true)
            finish(false) // The losing callback must not resume twice or start a cooldown.
        }
        XCTAssertTrue(completed); XCTAssertTrue(budget.available)
        let stalled = await budget.wait(milliseconds: 0) { _ in }
        XCTAssertFalse(stalled)
        let throttled = try await AssemblyInterference.broadPhase(boxes, moving: boxes.count, minimum: 0, budget: budget)
        XCTAssertNil(throttled)
        var invalid = boxes
        invalid[3].1.x = Double.greatestFiniteMagnitude
        let fallback = try await AssemblyInterference.broadPhase(invalid, moving: boxes.count, minimum: 1)
        XCTAssertNil(fallback)
        try XCTSkipUnless(MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true)
        for gap in [0.0, 0.02] {
            let mask = try await AssemblyInterference.broadPhase(boxes, moving: boxes.count, minimum: gap)
            XCTAssertNotNil(mask)
            let reference = probes(boxes, mask: nil, minimum: gap)
            XCTAssertFalse(reference.isEmpty); XCTAssertEqual(probes(boxes, mask: mask, minimum: gap), reference)
            var row = AssemblyInterference.CandidateRow(start: 0, count: boxes.count, index: 398, mask: mask)
            var indices = [Int]()
            while let index = row.next() { indices.append(index) }
            XCTAssertEqual(indices, indices.sorted()); XCTAssertTrue(indices.contains(398))
            XCTAssertLessThan(indices.count, boxes.count)
        }
    }

    @MainActor private func benchmarkCollision(at path: String) async throws {
        let file = "245 Imperial Turret.maccad", url = try temporaryFolder().appendingPathComponent(file)
        try FileManager.default.copyItem(at: fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples").appendingPathComponent(file), to: url)
        let doc = try await openDocument(at: url)
        defer { doc.cancelOperations() }
        let boxes = doc.part.visibleBodies.map { ($0.scene.properties.minimum, $0.scene.properties.maximum) }
        let clock = ContinuousClock()
        var results = [[String: Any]]()
        for gap in [0.0, 0.25] {
            var cpuMS = [Double](), gpuMS = [Double]()
            var pairs = 0
            for sample in 0...21 {
                let cpu = clock.now, reference = probes(boxes, mask: nil, minimum: gap)
                let gpu = clock.now
                let mask = try await AssemblyInterference.broadPhase(boxes, moving: boxes.count, minimum: gap)
                let tested = probes(boxes, mask: mask, minimum: gap), end = clock.now
                XCTAssertNotNil(mask); XCTAssertEqual(tested, reference)
                pairs = tested.count
                if sample > 0 {
                    cpuMS.append(milliseconds(cpu.duration(to: gpu)))
                    gpuMS.append(milliseconds(gpu.duration(to: end)))
                }
            }
            results.append(["bodies": boxes.count, "gapMM": gap, "pairs": pairs, "cpuMS": cpuMS.sorted()[10],
                            "gpuMS": gpuMS.sorted()[10]])
        }
        try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
            .write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    // Opt in with TEST_RUNNER_MACCAD_GPU_REPORT set to an absolute output file.
    // Timings include Metal completion and image readback. No displays or PNG encoding.
    @MainActor func testAssemblyRenderBenchmark() async throws {
        if let path = ProcessInfo.processInfo.environment["MACCAD_LATHE_REPORT"] {
            try await latheReport(at: path)
            return
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_ORBIT_REPORT"] {
            try await orbitReport(at: path)
            return
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_COLLISION_REPORT"] {
            try await benchmarkCollision(at: path)
            return
        }
        guard let path = ProcessInfo.processInfo.environment["MACCAD_GPU_REPORT"] else {
            throw XCTSkip("Set MACCAD_GPU_REPORT to benchmark the complete assemblies.")
        }
        if let path = ProcessInfo.processInfo.environment["MACCAD_INSTANCE_REPORT"] {
            let report = try await repeatedRingBenchmark()
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        var results = [[String: Any]]()
        for name in ["204 Monarch Toolroom Lathe", "218 Aurelia Chronograph", "247 Regent Automatic",
                     "273 Maranello Grand Prix", "275 Nautilus Azimuth Thruster"] {
            let file = name + ".maccad", url = try temporaryFolder().appendingPathComponent(file)
            try FileManager.default.copyItem(at: fixtures.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Examples").appendingPathComponent(file), to: url)
            let openStart = ContinuousClock.now, doc = try await openDocument(at: url)
            let openMS = milliseconds(openStart.duration(to: .now)), bodies = doc.part.visibleBodies
            XCTAssertFalse(bodies.isEmpty)
            let meshes = bodies.map(\.scene.mesh), renderer = try ViewportRenderer()
            let clock = ContinuousClock()
            var report: [String: Any] = ["assembly": name, "bodies": bodies.count, "openMS": openMS,
                                        "vertices": meshes.reduce(0) { $0 + $1.vertices.count }]
            let start = clock.now
            try renderer.setMeshes(meshes)
            report["uploadMS"] = milliseconds(start.duration(to: clock.now))
            let lo = bodies.reduce(SIMD3<Double>(repeating: .infinity)) { simd_min($0, $1.scene.properties.minimum) }
            let hi = bodies.reduce(SIMD3<Double>(repeating: -.infinity)) { simd_max($0, $1.scene.properties.maximum) }
            let center = (lo + hi) / 2, side = simd_length(hi - lo) * 1.02
            var camera = Camera()
            camera.fit(minimum: lo, maximum: hi)
            let parts = meshes.map { ViewportRenderer.PresentationBody(mesh: $0, offset: .zero, color: SIMD3(0.3, 0.6, 0.9)) }
            let view = ViewportRenderer.PresentationView(origin: center, right: simd_normalize(SIMD3(1, 1, 0)),
                towardViewer: simd_normalize(SIMD3(1, -1, 1)),
                bounds: CGRect(x: -side/2, y: -side/2, width: side, height: side),
                depth: (-side)...side, width: 2200, height: 2200)
            var signatures = [String]()
            for mode in ["presentation", "shaded", "studio"] {
                var times = [Double]()
                for i in 0..<13 {
                    var anchors: [SIMD2<Double>?] = []
                    let start = clock.now
                    let image: CGImage
                    if mode == "presentation" {
                        let frame = try await renderer.capturePresentation(parts, view: view)
                        anchors = frame.visibleAnchors
                        image = frame.image
                    } else {
                        let studio = mode == "studio" ? StudioSettings(lightRig: .gallery, showsGroundShadow: true) : nil
                        if studio != nil {
                            let spin = ViewportRenderer.BodyRotation(pivot: center, axis: SIMD3(0,0,1), angle: 0.02 * Double(i + 1))
                            renderer.setBodyTransforms(offsets: [], rotations: Dictionary(uniqueKeysWithValues: meshes.indices.map { ($0, spin) }))
                        } else {
                            camera.angles.x += 0.02
                        }
                        image = try await renderer.captureViewport(width: 1920, height: 1080, camera: camera,
                            framing: nil, blueprintSplit: nil, section: nil, clearColor: .init(red: 0, green: 0, blue: 0, alpha: 1),
                            contourWidth: 1, studio: studio)
                    }
                    let elapsed = milliseconds(start.duration(to: clock.now))
                    if i == 0 { report[mode + "FirstMS"] = elapsed }
                    if i >= 2 { times.append(elapsed) }
                    if i == 12 {
                        var digest = SHA256()
                        digest.update(data: try XCTUnwrap(image.dataProvider?.data) as Data)
                        if !anchors.isEmpty {
                            let count = anchors.compactMap { $0 }.count
                            XCTAssertGreaterThan(count, 0)
                            report["anchors"] = count
                            digest.update(data: try JSONEncoder().encode(anchors))
                        }
                        signatures.append(Data(digest.finalize()).base64EncodedString())
                    }
                }
                report[mode] = times
            }
            report["batchFrames"] = renderer.batchDrawCount
            report["gpuAnchors"] = renderer.gpuAnchorPassCount
            report["signatures"] = signatures
            // Exporting a still creates a separate renderer while the document
            // remains visible. Include pipeline setup, uploads and the first frame.
            var exports = [Double]()
            for i in 0..<8 {
                let start = clock.now, exporter = try ViewportRenderer()
                try exporter.setMeshes(meshes)
                let image = try await exporter.captureViewport(width: 1920, height: 1080, camera: camera,
                    framing: nil, blueprintSplit: nil, section: nil, clearColor: .init(red: 0, green: 0, blue: 0, alpha: 1),
                    contourWidth: 1)
                if i > 0 { exports.append(milliseconds(start.duration(to: clock.now))) }
                let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
                XCTAssertEqual(Data(SHA256.hash(data: bytes)).base64EncodedString(), signatures[1])
            }
            withExtendedLifetime(renderer) {}
            report["exportMS"] = exports
            results.append(report)
            try JSONSerialization.data(withJSONObject: results, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    private func milliseconds(_ time: Duration) -> Double {
        Double(time.components.seconds) * 1000 + Double(time.components.attoseconds) / 1e15
    }

    // Compare the same warm capture workload in the same process, alternating
    // which path goes first. Include Metal completion, transforms and readback.
    @MainActor private func repeatedRingBenchmark() async throws -> [String: Any] {
        let service = geometry
        let profile = SketchDraft(entities: [10.0, 7.0].map { SketchEntity(.circle(center: .zero, radius: $0)) })
        let stock = try await service.extrude(profile, frame: SketchFrame(.xy), start: 0, distance: 2)
        let mesh = try await service.scene(for: XCTUnwrap(stock.first?.solid)).mesh
        let count = GeometryService.maximumAssemblyBodyCount, meshes = Array(repeating: mesh, count: count)
        var camera = Camera()
        camera.fit(minimum: SIMD3(-10, -10, -10), maximum: SIMD3(950, 590, 10))
        let renderers = try [ViewportRenderer(), ViewportRenderer()]
        for (i, renderer) in renderers.enumerated() {
            renderer.allowsInstancing = i == 1
            try renderer.setMeshes(meshes)
        }
        var samples = [[Double](), [Double]()]
        let clock = ContinuousClock()
        for i in 0..<18 {
            let amplitude = sin(Double(i))
            let offsets = meshes.indices.map { index -> SIMD3<Double> in
                SIMD3(Double(index % 40) * 24, Double(index / 40) * 24, Double(index % 3) * amplitude)
            }
            var pixels: Data?
            for index in i.isMultiple(of: 2) ? [0, 1] : [1, 0] {
                let start = clock.now, renderer = renderers[index]
                renderer.setBodyOffsets(offsets)
                let frame = try await renderer.captureViewport(width: 1920, height: 1080, camera: camera,
                    framing: nil, blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1)
                if i >= 2 { samples[index].append(milliseconds(start.duration(to: clock.now))) }
                let data = try XCTUnwrap(frame.dataProvider?.data) as Data
                if let pixels { XCTAssertTrue(data == pixels) } else { pixels = data }
            }
        }
        XCTAssertEqual(renderers[1].instancedDrawCount, 18)
        return ["assembly": "Repeated rings", "bodies": count, "vertices": mesh.vertices.count * count,
                "originalMS": samples[0], "instancedMS": samples[1], "packedFrames": renderers[0].batchDrawCount]
    }

    @MainActor func testRotatedLightingExtentsMatchSurfaceAcrossVectorBlocks() async throws {
        let service = geometry
        let mesh = try await service.scene(for: service.box(width: 72, depth: 48, height: 12)).mesh
        let rotation = simd_double3x3(simd_quatd(angle: 0.58, axis: simd_normalize(SIMD3<Double>(0.9, -0.2, 0.4))))
        for count in [95, 96, 2048, 4099] {
            // Keep two full blocks identical and place the extrema in the tail.
            var vertices = Array(repeating: mesh.vertices[0], count: count)
            vertices[count - 1] = try XCTUnwrap(mesh.vertices.first { $0.position != vertices[0].position })
            let bounds = ViewportRenderer.rotatedExtents(vertices, matrix: rotation)
            let a = rotation * vertices[0].position, b = rotation * vertices[count - 1].position
            XCTAssertLessThan(simd_distance(bounds.minimum, simd_min(a, b)), 1e-10)
            XCTAssertLessThan(simd_distance(bounds.maximum, simd_max(a, b)), 1e-10)
        }

        // ARCH-01. A part entirely inside the first two bodies' combined
        // bounds can become the extreme point as the assembly moves.
        let renderer = try ViewportRenderer()
        try renderer.setMeshes([mesh, mesh, mesh])
        let turn = ViewportRenderer.BodyRotation(pivot: SIMD3(45, -22, 31),
            axis: simd_normalize(SIMD3(0.9, -0.2, 0.4)), angle: 0.58)
        for travel in [0.0, 360, -360, 0] {
            let offsets: [SIMD3<Double>] = [.init(repeating: -200), .init(repeating: 200), .init(travel, 0, 0)]
            renderer.setBodyTransforms(offsets: offsets, rotations: [2: turn])
            var low = SIMD3<Double>(repeating: .infinity), high = -low
            for (index, offset) in offsets.enumerated() {
                for vertex in mesh.vertices {
                    let point = mesh.origin + vertex.position
                    let moved = index == 2 ? turn.pivot + turn.quaternion.act(point - turn.pivot) : point
                    low = simd_min(low, moved + offset)
                    high = simd_max(high, moved + offset)
                }
            }
            let bounds = renderer.lightingBounds()
            XCTAssertLessThan(simd_distance(bounds.minimum, low), 1e-9)
            XCTAssertLessThan(simd_distance(bounds.maximum, high), 1e-9)
        }
    }

    @MainActor func testCapturedImagesOwnTheirPixelsAcrossFramesAndRendererTeardown() async throws {
        func capture(width: Int) async throws -> [CGImage] {
            let renderer = try ViewportRenderer()
            var frames = [CGImage]()
            for red in [0.0, 1.0] {
                frames.append(try await renderer.captureViewport(width: width, height: 128, camera: Camera(),
                    framing: nil, blueprintSplit: nil, section: nil,
                    clearColor: .init(red: red, green: 0, blue: 0, alpha: 1), contourWidth: 1))
            }
            return frames
        }
        // Exercise the shared buffer and the unaligned texture fallback.
        for width in [256, 257] {
            let frames = try await capture(width: width)
            for (i, image) in frames.enumerated() {
                let data = try XCTUnwrap(image.dataProvider?.data) as Data
                XCTAssertEqual(image.bytesPerRow, width * 4); XCTAssertEqual(data.count, width * 128 * 4)
                XCTAssertEqual(Array(data.prefix(4)), [0, 0, i == 0 ? 0 : 255, 255])
            }
        }
    }

    @MainActor func testColdAssemblyUploadsReuseInstancesAndOtherWindows() async throws {
        let service = geometry
        var meshes: [DisplayMesh] = []
        for width in 1...20 {
            let scene = try await service.scene(for: service.box(width: Double(width), depth: 2, height: 1))
            meshes.append(scene.mesh)
        }
        let first = try ViewportRenderer(), second = try ViewportRenderer()
        try first.setMeshes(meshes + meshes)
        XCTAssertEqual(first.meshBuildCount, 20)
        try second.setMeshes(meshes + meshes)
        XCTAssertEqual(second.meshBuildCount, 0)
        try first.setMeshes([])
        try first.setMeshes(meshes)
        XCTAssertEqual(first.meshBuildCount, 20)
    }

    @MainActor func testDismissingContextReleasesOnlyComparisonUploads() async throws {
        let service = geometry
        let active = try await service.scene(for: service.box(width: 6, depth: 4, height: 5)).mesh
        let neighbor = try await service.scene(for: service.box(width: 1, depth: 2, height: 3)).mesh
        let renderer = try ViewportRenderer()
        try renderer.setMesh(active)
        renderer.setDirectComparison([active], context: [neighbor])
        XCTAssertEqual(renderer.meshBuildCount, 2)
        // A model refresh must keep the comparison upload alive for a second window.
        try renderer.setMesh(active)
        let second = try ViewportRenderer()
        try second.setMesh(neighbor)
        XCTAssertEqual(second.meshBuildCount, 0)
        try second.setMeshes([])
        renderer.setDirectComparison([])
        renderer.setDirectComparison([active])
        XCTAssertEqual(renderer.meshBuildCount, 2)
        renderer.setDirectComparison([], context: [neighbor])
        XCTAssertEqual(renderer.meshBuildCount, 3)
    }

    @MainActor func testVisibleLeadersAgreeWithReferenceScan() async throws {
        let service = geometry, mesh = try await service.scene(for: service.box(width: 1, depth: 1, height: 1)).mesh
        let renderer = try ViewportRenderer()
        // High-byte IDs, one-pixel edges, equal distances above and below center,
        // partially clipped bodies, and a completely occluded occurrence.
        let parts = (0..<258).map { i in
            ViewportRenderer.PresentationBody(mesh: mesh,
                offset: SIMD3(Double(i % 16) * 2, Double(i / 16) * 2, 0), color: SIMD3(0.1, 0.3, 0.6))
        }
        let items = parts + [.init(mesh: mesh, offset: SIMD3(0, 0, -2), color: .zero)]
        for (w, h) in [(33, 34), (194, 191), (4096, 11), (29, 4096)] {
            let view = ViewportRenderer.PresentationView(origin: .zero, right: SIMD3(1,0,0), towardViewer: SIMD3(0,0,1),
                bounds: CGRect(x: 0, y: 0, width: 32, height: 34), depth: -5...5, width: w, height: h)
            renderer.allowsGPUAnchors = false
            let cpu = try await renderer.capturePresentation(items, view: view)
            renderer.allowsGPUAnchors = true
            let gpu = try await renderer.capturePresentation(items, view: view)
            XCTAssertEqual(gpu.visibleAnchors, cpu.visibleAnchors); XCTAssertNil(gpu.visibleAnchors.last!)
            if w == 194 { XCTAssertNotNil(gpu.visibleAnchors[256]) }
        }
        XCTAssertEqual(renderer.gpuAnchorPassCount, 4)
        _ = try await renderer.capturePresentation(items, view: .init(origin: .zero, right: SIMD3(1,0,0),
            towardViewer: SIMD3(0,0,1), bounds: CGRect(x: 0, y: 0, width: 32, height: 34), depth: -5...5,
            width: 256, height: 256), includesAnchors: false)
        XCTAssertEqual(renderer.gpuAnchorPassCount, 4)
    }

    // UI-10. The model and print panes can see different solids at the same
    // pixel. Compare against a small scene that bypasses visibility rejection.
    @MainActor func testBlueprintCullingMatchesUnculledPerspectiveAndOrthographicViews() async throws {
        let service = geometry
        let mesh = try await service.scene(for: service.box(width: 6, depth: 4, height: 5)).mesh
        let renderer = try ViewportRenderer()
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.projection = .perspective
        camera.fit(minimum: SIMD3(-18, -12, -10), maximum: SIMD3(18, 12, 10))
        let visible: [SIMD3<Double>] = [SIMD3(-18, -2, -8), SIMD3(-3, -2, 2), SIMD3(12, -2, 9)]
        let outside = (1...12).map { SIMD3(Double($0 * 100), 0, 0) }
        func capture(_ offsets: [SIMD3<Double>], split: Double, rotating: Bool = false) async throws -> Data {
            try renderer.setMeshes(Array(repeating: mesh, count: offsets.count))
            if rotating {
                // ARCH-01. Turn around a distant pivot, then translate only the
                // first three bodies back into the camera. The others swing out.
                let turn = ViewportRenderer.BodyRotation(pivot: SIMD3(500, 0, 0), axis: SIMD3(0, 0, 1), angle: .pi)
                var shifted = offsets
                for i in visible.indices { shifted[i].x -= 2 * turn.pivot.x }
                renderer.setBodyTransforms(offsets: shifted, rotations: Dictionary(uniqueKeysWithValues: offsets.indices.map { ($0, turn) }))
            } else {
                renderer.setBodyOffsets(offsets)
            }
            let image = try await renderer.captureViewport(width: 513, height: 361, camera: camera,
                framing: nil, blueprintSplit: split, section: nil, clearColor: ViewportRenderer.background, contourWidth: 2)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        for split in [0.3, 0.5, 0.75] {
            let reference = try await capture(visible, split: split)
            let actual = try await capture(visible + outside, split: split)
            XCTAssertTrue(reference == actual)
            XCTAssertLessThanOrEqual(renderer.submittedBodyCount, visible.count)
        }
        let uncullable = try await capture(visible, split: 0.5, rotating: true)
        let rotated = try await capture(visible + Array(repeating: .zero, count: 12), split: 0.5, rotating: true)
        XCTAssertTrue(rotated == uncullable)
        XCTAssertLessThanOrEqual(renderer.submittedBodyCount, visible.count)
    }

    @MainActor func testAssemblyBatchPreservesMaterialsMotionAndFallbacks() async throws {
        let service = geometry
        let mesh = try await service.scene(for: service.box(width: 72, depth: 48, height: 12)).mesh
        let renderer = try ViewportRenderer()
        let insert = try await service.scene(for: service.box(width: 44, depth: 36, height: 8)).mesh
        var meshes = Array(repeating: mesh, count: 80)
        for index in 21...35 { meshes[index] = insert }
        try renderer.setMeshes(meshes)
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: SIMD3(880, 608, 20))
        let offsets = meshes.indices.map { SIMD3(Double($0 % 10) * 88, Double($0 / 10) * 76, 0) }
        renderer.bodyAppearance.presets = [0: .brass, 20: .anodizedBlue, 46: .knurledSteel, 77: .cobaltMetallic]
        let spin = ViewportRenderer.BodyRotation(pivot: SIMD3(36, 24, 6), axis: SIMD3(0, 0, 1), angle: 0.25)
        renderer.setBodyTransforms(offsets: offsets, rotations: [12: spin, 77: spin])
        func frame(_ studio: StudioSettings?) async throws -> Data {
            let image = try await renderer.captureViewport(width: 640, height: 480, camera: camera, framing: nil,
                blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1, studio: studio)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        renderer.allowsAssemblyBatch = false
        let posed = try await frame(nil)
        let invalid = DisplayMesh(stock: [], indices: [], edges: [], wire: [])
        XCTAssertThrowsError(try renderer.setMeshes([mesh, invalid]))
        let afterFailure = try await frame(nil)
        XCTAssertTrue(posed == afterFailure)
        try renderer.setMeshes(meshes)
        let unposed = try await frame(nil)
        XCTAssertTrue(posed != unposed)
        renderer.allowsAssemblyBatch = true
        renderer.setBodyTransforms(offsets: offsets, rotations: [12: spin, 77: spin])
        let studio = StudioSettings(lightRig: .gallery, showsGroundShadow: true)
        // Exercise the pre-existing packed path before using the original
        // buffers directly for mixed instances with nonzero baseInstance.
        renderer.allowsInstancing = false
        _ = try await frame(nil)
        let initialDraws = renderer.batchDrawCount
        for settings in [nil, studio] {
            renderer.allowsAssemblyBatch = false
            let reference = try await frame(settings)
            renderer.allowsAssemblyBatch = true
            let batched = try await frame(settings)
            XCTAssertTrue(reference == batched)
        }
        XCTAssertEqual(renderer.batchDrawCount, initialDraws + 2); XCTAssertEqual(renderer.instancedDrawCount, 0)
        renderer.allowsInstancing = true
        try renderer.setMeshes(meshes)
        renderer.setBodyTransforms(offsets: offsets, rotations: [12: spin, 27: spin, 77: spin])
        for settings in [nil, studio] {
            renderer.allowsAssemblyBatch = false
            let reference = try await frame(settings)
            renderer.allowsAssemblyBatch = true
            let instanced = try await frame(settings)
            XCTAssertTrue(reference == instanced)
        }
        XCTAssertEqual(renderer.instancedDrawCount, 2)
        // Glass splits the opaque run, even when every instance uses one mesh.
        // Compare both buffer layouts with individual draws as depth order changes.
        renderer.bodyAppearance.presets[0] = .glass
        renderer.bodyAppearance.presets[27] = .glass
        renderer.bodyAppearance.presets[79] = .glass
        for instanced in [true, false] {
            renderer.allowsInstancing = instanced
            try renderer.setMeshes(meshes)
            renderer.setBodyTransforms(offsets: offsets, rotations: [27: spin])
            let model = ModelLighting.midnight.settings(light: false, edges: true)
            _ = try await frame(model)
            let reuse = renderer.reusedFrameCount
            for angle: Float in [0.3, 0.3, 3.4] {
                camera.angles.x = angle
                renderer.allowsAssemblyBatch = false
                let reference = try await frame(model)
                renderer.allowsAssemblyBatch = true
                let before = renderer.batchDrawCount
                let glass = try await frame(model)
                XCTAssertEqual(renderer.batchDrawCount, before + 1)
                XCTAssertTrue(reference == glass, "Mixed glass and metal at angle \(angle), instanced \(instanced)")
            }
            XCTAssertGreaterThan(renderer.reusedFrameCount, reuse)

            // ARCH-01. Use separate renderers so a cached shadow or normals pass
            // cannot conceal a different result from batching the moving bodies.
            let reference = try ViewportRenderer()
            reference.allowsAssemblyBatch = false
            try reference.setMeshes(meshes)
            reference.bodyAppearance = renderer.bodyAppearance
            let lighting = StudioSettings.Preset.gallery.settings
            var shifted = offsets
            shifted[27].z += 41
            shifted[54].y -= 9
            for target in [reference, renderer] {
                target.setBodyTransforms(offsets: shifted, rotations: [27: spin, 54: spin])
            }
            let shadows = renderer.studioGroundShadowMaskPassCount
            let normals = renderer.studioAmbientOcclusionPassCount
            let individual = try await reference.captureViewport(width: 640, height: 480, camera: camera, framing: nil,
                blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1, studio: lighting)
            let combined = try await frame(lighting)
            XCTAssertGreaterThan(renderer.studioGroundShadowMaskPassCount, shadows)
            XCTAssertGreaterThan(renderer.studioAmbientOcclusionPassCount, normals)
            XCTAssertTrue(combined == (try XCTUnwrap(individual.dataProvider?.data) as Data))
        }
        let totalDraws = renderer.batchDrawCount
        renderer.bodyAppearance.presets = [:]
        try renderer.setMesh(mesh)
        _ = try await frame(nil)
        XCTAssertEqual(renderer.batchDrawCount, totalDraws)
    }
}

extension AssemblyGPU {
    // Alternate cold-order bias on every camera step. GPU completion and pixel
    // readback are inside the elapsed time. The comparison itself is outside.
    // UI-10, UI-34. TEST_RUNNER_MACCAD_LATHE_REPORT opts into Torricelli.
    // Compare the small-assembly direct ray pass with the dense scene preview
    // using the very same cameras, materials, geometry and drawable dimensions.
    @MainActor private func latheReport(at path: String) async throws {
        let doc = try await openDocument(at: copyExample("339 Torricelli"))
        defer { doc.cancelOperations() }
        let bodies = doc.visibleGeometry, records = MacCadMCP.bodyRecords(in: doc.part)
        let meshes = bodies.map(\.scene.mesh)
        let renderer = try ViewportRenderer()
        let upload = ContinuousClock.now
        try renderer.setMeshes(meshes)
        let uploadMS = milliseconds(upload.duration(to: .now))
        renderer.bodyAppearance.presets = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.offset, records[$0.element.id]?.appearance ?? .default) })
        var result = "bodies \(bodies.count), meshes \(renderer.meshBuildCount), triangles \(meshes.reduce(0) { $0 + $1.indices.count/3 }), upload \(uploadMS) ms\n"
        let viewport = try DrawableViewport(document: doc)
        viewport.frame.size = CGSize(width: 1920, height: 1080)
        let setup = ContinuousClock.now
        viewport.update(increasedContrast: false, light: false)
        result += "initial update \(milliseconds(setup.duration(to: .now)))\n"
        for split: Double? in [nil, 0.5] {
            var values = [Double]()
            for _ in 0..<10 {
                let start = ContinuousClock.now
                doc.camera.angles.x += 0.002
                viewport.update(increasedContrast: false, light: false, blueprintSplit: split)
                values.append(milliseconds(start.duration(to: .now)))
            }
            result += "update \(values.sorted()[5])\n"
        }
        let model = doc.viewportLighting(light: false, increasedContrast: false)
        result += "view mode bodies digest medianMS firstMS\n"
        for view in doc.part.package.manifest.savedCameraViews {
            let name = view.name
            let rig = StudioSettings(saved: try XCTUnwrap(view.pose.studio))
            let modes = ["Torricelli", "Chuck", "Insert", "Readout"].contains(name) ? ["model", "blueprint", "studio"] : []
            let previews = StudioSettings.rayTracingSupported ? ["direct", "moving"] : []
            for mode in modes + previews {
                let studio: StudioSettings? = switch mode {
                case "studio": doc.studioSettings
                case "model": model
                case "direct": rig.movingPreview(visibleBodies: 1)
                case "moving": rig.movingPreview(visibleBodies: bodies.count)
                default: nil
                }
                var camera = Camera(savedPose: view.pose)
                var times = [Double]()
                for i in 0..<10 {
                    camera.angles.x += 0.003
                    let start = ContinuousClock.now
                    let image = try await renderer.captureViewport(width: 1920, height: 1080, camera: camera,
                        framing: nil, blueprintSplit: mode == "blueprint" ? 0.5 : nil, section: nil,
                        clearColor: ViewportRenderer.background, contourWidth: 1, studio: studio)
                    times.append(milliseconds(start.duration(to: .now)))
                    if i == 9 {
                        let data = try XCTUnwrap(image.dataProvider?.data) as Data
                        result += "\(name) \(mode) \(renderer.submittedBodyCount) \(Data(SHA256.hash(data: data)).base64EncodedString()) \(times.dropFirst().sorted()[4]) \(times[0])\n"
                        if name == "Chuck" && mode == "moving" {
                            try writePNG(image, toPath: path + ".png")
                        }
                    }
                }
            }
        }
        try result.write(toFile: path, atomically: true, encoding: .utf8)
        guard StudioSettings.rayTracingSupported else { return }
        // Exercise the drawable's idle transition and a camera change while a
        // trace is pending. Keep this separate from the timed captures above.
        let rect = NSRect(x: -23000, y: -23000, width: 320, height: 180)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = viewport
        panel.setFrameOrigin(rect.origin)
        panel.orderBack(nil)
        defer { panel.close() }
        viewport.drawableSize = rect.size
        for view in doc.part.package.manifest.savedCameraViews.prefix(2) {
            doc.recallCameraView(view.id)
            doc.studioSettings.pathSamples = 2
            viewport.update(increasedContrast: false, light: false)
            viewport.draw()
            XCTAssertEqual(viewport.completedSamples, 0)
            try await waitUntil(iterations: 150, interval: .milliseconds(20)) {
                if viewport.completedSamples < 2 { viewport.draw() }
                return viewport.completedSamples >= 2
            }
            XCTAssertEqual(viewport.completedSamples, 2)
        }
    }

    @MainActor private func orbitReport(at path: String) async throws {
        var reports = [[String: Any]]()
        func orbit(_ title: String, _ meshes: [DisplayMesh], _ offsets: [SIMD3<Double>], _ camera: Camera,
                   navigation: [UUID: NavigationMesh] = [:], finishes: [Int: BodyAppearancePreset] = [:], moving: Int? = nil) async throws {
            let lighting = finishes.isEmpty ? nil : ModelLighting.midnight.settings(light: false, edges: false)
            let renderers = try [ViewportRenderer(), ViewportRenderer()]
            for (index, renderer) in renderers.enumerated() {
                try renderer.setMeshes(meshes)
                renderer.bodyAppearance.presets = finishes
                if !navigation.isEmpty { await renderer.prepareNavigationMeshes(navigation) }
                renderer.setBodyOffsets(offsets)
                if index == 0 {
                    // Prior to 0.27 the renderer fell back to per-solid draws
                    // for reduced navigation meshes and over-limit assemblies.
                    renderer.allowsAssemblyBatch = moving != nil || (finishes.isEmpty && meshes.count <= GeometryService.maximumAssemblyBodyCount && !renderer.hasNavigationMeshes)
                    renderer.allowsStationaryReuse = false
                }
            }
            var camera = camera
            var times = [[Double](), [Double]()]
            let clock = ContinuousClock()
            for frame in 0..<20 {
                if moving == nil { camera.angles.x += 0.025 }
                var reference: Data?
                for i in frame.isMultiple(of: 2) ? [0, 1] : [1, 0] {
                    let start = clock.now
                    if let moving {
                        let spin = ViewportRenderer.BodyRotation(pivot: meshes[moving].origin, axis: SIMD3(0, 1, 0), angle: Double(frame) * 0.07)
                        renderers[i].setBodyTransforms(offsets: offsets, rotations: frame % 7 == 0 ? [:] : [moving: spin])
                    }
                    let image = try await renderers[i].captureViewport(width: 1920, height: 1080, camera: camera,
                        framing: nil, blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background,
                        contourWidth: 1, studio: lighting, navigating: true)
                    let data = try XCTUnwrap(image.dataProvider?.data) as Data
                    if frame >= 4 { times[i].append(milliseconds(start.duration(to: clock.now))) }
                    if let reference { XCTAssertTrue(reference == data, "\(title) frame \(frame)") }
                    else { reference = data }
                }
            }
            let fast = renderers[1]
            if meshes.count == 10_000 && moving == nil {
                XCTAssertEqual(fast.submittedBodyCount, 10_000)
                XCTAssertEqual(fast.instancedDrawCount, 20)
                XCTAssertEqual(fast.reusedFrameCount, 18)
            }
            func median(_ t: [Double]) -> Double { let s = t.sorted(); return (s[7] + s[8]) / 2 }
            reports.append(["model": title, "bodies": meshes.count, "lastVisible": fast.submittedBodyCount,
                            "batchFrames": fast.batchDrawCount, "reused": fast.reusedFrameCount,
                            "reduced": fast.hasNavigationMeshes, "triangles": fast.hasNavigationMeshes ? fast.navigationTriangleCount : meshes.reduce(0) { $0 + $1.indices.count/3 },
                            "beforeMS": median(times[0]), "afterMS": median(times[1]), "rawMS": times])
            try JSONSerialization.data(withJSONObject: reports, options: [.prettyPrinted, .sortedKeys])
                .write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        let stock = try await geometry.box(width: 12, depth: 12, height: 6)
        let mesh = try await geometry.scene(for: stock).mesh
        let offsets = (0..<10_000).map { index -> SIMD3<Double> in
            let x = index % 100, y = index / 100
            return SIMD3(Double(x * 20), Double(y * 20), Double(index % 7))
        }
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: SIMD3(2000, 2000, 12))
        try await orbit("10,000 repeated blocks", Array(repeating: mesh, count: offsets.count), offsets, camera)
        try await orbit("One moving block in 10,000", Array(repeating: mesh, count: offsets.count), offsets, camera, moving: 5050)
        for name in ["204 Monarch Toolroom Lathe", "218 Aurelia Chronograph", "273 Maranello Grand Prix", "295 Breguet Astronomical Clock"] {
            let doc = try await openDocument(at: copyExample(name))
            defer { doc.cancelOperations() }
            let bodies = doc.part.visibleBodies
            let lo = bodies.reduce(SIMD3<Double>(repeating: .infinity)) { simd_min($0, $1.scene.properties.minimum) }
            let hi = bodies.reduce(SIMD3<Double>(repeating: -.infinity)) { simd_max($0, $1.scene.properties.maximum) }
            var fit = Camera()
            fit.fit(minimum: lo, maximum: hi)
            // A glass cover formerly forced individual draws across the entire scene.
            // Keep the full meshes on both paths to isolate mixed-material batching.
            if name.hasPrefix("295 ") {
                let records = MacCadMCP.bodyRecords(in: doc.part)
                let finishes = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.offset, records[$0.element.id]?.appearance ?? .default) })
                XCTAssertTrue(finishes.values.contains(where: \.translucent))
                try await orbit(name, bodies.map(\.scene.mesh), [], fit, finishes: finishes)
                let wheel = try XCTUnwrap(bodies.firstIndex { records[$0.id]?.name == "Centre wheel" })
                try await orbit("Breguet moving wheel", bodies.map(\.scene.mesh), [], fit, finishes: finishes, moving: wheel)
                continue
            }
            let reduced = try await NavigationMesh.prepare(bodies, using: geometry)
            try await orbit(name, bodies.map(\.scene.mesh), [], fit, navigation: reduced)
        }
    }

    @MainActor func testRepeatedDisplayInstancesPreserveAppearanceAfterCameraAndPoseChanges() async throws {
        let count = GeometryService.maximumAssemblyBodyCount + 1
        let stock = try await geometry.box(width: 12, depth: 12, height: 6)
        let mesh = try await geometry.scene(for: stock).mesh
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(Array(repeating: mesh, count: count))
        var offsets = (0..<count).map { index -> SIMD3<Double> in
            SIMD3(Double(index % 48) * 20, Double(index / 48) * 20, 0)
        }
        renderer.setBodyOffsets(offsets)
        var camera = Camera()
        camera.fit(minimum: .zero, maximum: SIMD3(960, 900, 20))
        func frame(_ lighting: ModelLighting = .classic) async throws -> Data {
            let image = try await renderer.captureViewport(width: 480, height: 360, camera: camera, framing: nil,
                blueprintSplit: nil, section: nil, clearColor: ViewportRenderer.background, contourWidth: 1,
                studio: lighting.settings(light: false, edges: false))
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        _ = try await frame()
        _ = try await frame()
        camera.angles.x += 0.08
        let reused = try await frame()
        XCTAssertEqual(renderer.instancedDrawCount, 3)
        XCTAssertEqual(renderer.reusedFrameCount, 1)
        renderer.allowsAssemblyBatch = false
        let reference = try await frame()
        XCTAssertTrue(reused == reference)
        renderer.allowsAssemblyBatch = true
        _ = try await frame(.midnight)
        XCTAssertEqual(renderer.reusedFrameCount, 1, "Classic has a different fallback finish.")
        let daylight = try await frame(.daylight)
        XCTAssertEqual(renderer.reusedFrameCount, 2, "Relighting should reuse the model style table.")
        renderer.allowsAssemblyBatch = false
        let individualDaylight = try await frame(.daylight)
        XCTAssertTrue(daylight == individualDaylight)
        renderer.allowsAssemblyBatch = true
        renderer.bodyAppearance.presets = [1: .brass, count - 1: .anodizedBlue]
        let painted = try await frame()
        XCTAssertTrue(painted != reused)
        _ = try await frame()
        offsets[1].z += 140
        renderer.setBodyOffsets(offsets)
        let moved = try await frame()
        XCTAssertTrue(moved != painted)
        renderer.allowsAssemblyBatch = false
        let individual = try await frame()
        XCTAssertTrue(moved == individual)
    }
}
