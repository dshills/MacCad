import Foundation
import Metal
import XCTest
@testable import MacCad
@testable import MacCadCore
import MacCadPersistence

final class PhaseOneTests: XCTestCase {
    private var resources: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true)
    }

    private func temporaryFolder() throws -> URL {
        let folder = try TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testHostedRunUsesManagedScratch() throws {
        let folder = try temporaryFolder()
        let scratch = folder.deletingLastPathComponent().resolvingSymlinksInPath()
        XCTAssertEqual(scratch.deletingLastPathComponent().path, TestScratch.root.resolvingSymlinksInPath().path)
        XCTAssertTrue(scratch.lastPathComponent.hasPrefix("run-"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.appendingPathComponent(".maccad-scratch-lock").path))
        if let inherited = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"] {
            XCTAssertEqual(scratch.path, URL(fileURLWithPath: inherited).resolvingSymlinksInPath().path)
        }
    }

    private func assertBox(_ properties: SolidProperties, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(properties.volume, 60_000, accuracy: 0.0001, file: file, line: line)
        for index in 0..<3 {
            XCTAssertEqual(properties.minimum[index], 0, accuracy: 0.00001, file: file, line: line)
            XCTAssertEqual(properties.maximum[index], [60, 40, 25][index], accuracy: 0.00001, file: file, line: line)
        }
    }

    func testBridgeProducesClosedBoxMeshAndBRepRoundTrip() async throws {
        let geometry = GeometryService(resources: resources)
        XCTAssertEqual(geometry.version, "8.0.2")
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        let scene = try await geometry.scene(for: box)
        assertBox(scene.properties)
        XCTAssertEqual(scene.mesh.indices.count, 36)
        XCTAssertEqual(Set(scene.mesh.faceKeys).count, 6)
        XCTAssertEqual(Set(scene.mesh.edges.map(\.key)).count, 12)
        XCTAssertTrue(scene.mesh.indices.allSatisfy { Int($0) < scene.mesh.vertices.count })
        let data = try await geometry.encodeBRep(box)
        let replay = try await geometry.decodeBRep(data)
        try await assertBox(geometry.properties(of: replay))
    }

    func testInvalidInputsLeaveWorkerUsable() async throws {
        let geometry = GeometryService(resources: resources)
        do {
            _ = try await geometry.box(width: .nan, depth: 40, height: 25)
            XCTFail("Expected typed input failure")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
        }
        do {
            _ = try await geometry.decodeBRep(Data("invalid B-rep".utf8))
            XCTFail("Expected typed shape failure")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape)
        }
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        try await assertBox(geometry.properties(of: box))
    }

    func testCanceledResultReleasesTheNativeShapeExactlyOnce() async {
        let entered = expectation(description: "Worker entered")
        let released = expectation(description: "Native shape released")
        released.assertForOverFulfill = true
        let proceed = DispatchSemaphore(value: 0)
        let geometry = GeometryService(resources: resources, didRelease: { released.fulfill() }, willRun: {
            entered.fulfill()
            _ = proceed.wait(timeout: .now() + 10)
        })
        let task = Task { try await geometry.box(width: 60, depth: 40, height: 25) }
        await fulfillment(of: [entered], timeout: 5)
        task.cancel()
        proceed.signal()
        do {
            _ = try await task.value
            XCTFail("Canceled geometry must be discarded")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        await fulfillment(of: [released], timeout: 5)
    }

    @MainActor
    func testNativeDocumentSTEPWorkflowAndIndependentCameras() async throws {
        let geometry = GeometryService(resources: resources)
        let original = SceneDocument(geometry: geometry)
        let imported = SceneDocument(geometry: geometry)
        await original.showBox().value
        let box = try XCTUnwrap(original.entry?.scene)
        assertBox(box.properties)
        original.camera.projection = .perspective
        XCTAssertEqual(imported.camera.projection, .orthographic)

        let step = try temporaryFolder().appendingPathComponent("round trip.step")
        let export = try XCTUnwrap(original.exportSTEP(to: step))
        await export.value
        XCTAssertNil(original.error)
        let stepText = try String(contentsOf: step, encoding: .utf8)
        XCTAssertTrue(stepText.hasPrefix("ISO-10303-21"))
        XCTAssertTrue(stepText.contains("AP242"))

        await imported.openSTEP(step).value
        XCTAssertNil(imported.error)
        let reopened = try XCTUnwrap(imported.entry?.scene)
        assertBox(reopened.properties)
        XCTAssertEqual(reopened.mesh.indices.count, box.mesh.indices.count)
        XCTAssertEqual(Set(reopened.mesh.edges.map(\.key)).count, 12)
    }

    func testFailedSTEPWritePreservesDestination() async throws {
        let folder = try temporaryFolder()
        let target = folder.appendingPathComponent("box.step")
        let original = Data("original".utf8)
        try original.write(to: target)
        do {
            try await STEPDestination.write(to: target) { staged in
                try Data("partial".utf8).write(to: staged)
                throw CocoaError(.fileWriteUnknown)
            }
            XCTFail("Expected write failure")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteUnknown)
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["box.step"])
    }

    @MainActor
    func testMetalDrawProducesSolidPixels() async throws {
        let geometry = GeometryService(resources: resources)
        let box = try await geometry.box(width: 60, depth: 40, height: 25)
        let scene = try await geometry.scene(for: box)
        let renderer = try ViewportRenderer()
        try renderer.setMesh(scene.mesh)
        var camera = Camera()
        camera.fit(minimum: scene.properties.minimum, maximum: scene.properties.maximum)
        let size = 256
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size,
                                                                      height: size, mipmapped: false)
        colorDescriptor.storageMode = .shared
        colorDescriptor.usage = .renderTarget
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: size,
                                                                      height: size, mipmapped: false)
        depthDescriptor.storageMode = .private
        depthDescriptor.usage = .renderTarget
        let color = try XCTUnwrap(renderer.device.makeTexture(descriptor: colorDescriptor))
        let depth = try XCTUnwrap(renderer.device.makeTexture(descriptor: depthDescriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = ViewportRenderer.background
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
        XCTAssertTrue(renderer.encode(on: command, pass: pass, camera: camera, aspect: 1))
        await withCheckedContinuation { continuation in
            command.addCompletedHandler { _ in continuation.resume() }
            command.commit()
        }
        XCTAssertEqual(command.status, .completed)
        XCTAssertNil(command.error)

        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        pixels.withUnsafeMutableBytes { destination in
            if let baseAddress = destination.baseAddress {
                color.getBytes(baseAddress, bytesPerRow: size * 4,
                               from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
            }
        }
        let solidPixels = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0 + 1] > 60 }.count
        XCTAssertGreaterThan(solidPixels, 3_000, "The OCCT solid must appear in the Metal color buffer.")
        XCTAssertLessThan(solidPixels, size * size - 3_000, "The fitted camera must leave visible background.")
        let center = (size / 2 * size + size / 2) * 4
        XCTAssertGreaterThan(pixels[center + 1], 60, "The fitted solid must cover the viewport center.")
    }
}
