import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class StackDrillingTests: XCTestCase {
    @MainActor func testAngledAssemblyDrillsRootAndRotatedLinkInTheirOwnCoordinates() async throws {
        let (base, plate, _) = try await makeStockHistory(thickness: 8)
        let (child, lid, _) = try await makeStockHistory(thickness: 5)
        let link = AssemblyLinkEdit.insert(name: "Cover", placement: .init(translation: SIMD3(40, 0, 10), rotation: SIMD3(0, 0, .pi / 2)))
        let assembly = try await base.current.package.updatingAssembly(link, source: child.current, using: geometry)
        let proposal = try await base.prepare(assembly)
        try base.commit(proposal)
        let rootID = base.current.package.manifest.documentId, childID = child.current.package.manifest.documentId
        let bodies = base.current.assembledBodies.map(\.id)
        let drill = try StackDrill(bodies: bodies, point: SIMD3(20, 10, 85), axis: SIMD3(0, 0, 5), diameter: 6)
        let result = try await drill.packages(root: base.current, designs: [childID: child.current], geometry: geometry)
        XCTAssertEqual(Set(result.keys), [rootID, childID])
        for (history, id, target, point, height) in [
            (base, rootID, plate, SIMD3<Double>(20, 10, 8), 8.0),
            (child, childID, lid, SIMD3<Double>(10, 20, 5), 5.0)
        ] {
            let package = try XCTUnwrap(result[id])
            guard let last = package.manifest.features.last, case .hole(let p) = last.parameters else { return XCTFail("No drill.") }
            let entry = p.frame.origin + p.center.x * p.frame.xDirection + p.center.y * p.frame.yDirection
            for i in 0..<3 { XCTAssertEqual(entry[i], point[i], accuracy: 1e-6) }
            let prepared = try await history.prepare(package)
            let changed = try XCTUnwrap(prepared.result.assembledBodies.first { $0.id == target.id })
            XCTAssertEqual(changed.scene.properties.volume, target.scene.properties.volume - .pi * 9 * height, accuracy: 1e-5)
            XCTAssertEqual(history.current.active[target.id], target.version, "Preview must leave both designs untouched")
        }
        let missed = try StackDrill(bodies: bodies, point: SIMD3(50, 5, 0), axis: SIMD3(0, 0, 1), diameter: 4)
        do {
            _ = try await missed.packages(root: base.current, designs: [childID: child.current], geometry: geometry)
            XCTFail("Line misses rotated cover.")
        } catch is MCPFailure {}
        XCTAssertThrowsError(try StackDrill(bodies: bodies, point: .zero, axis: .zero, diameter: 4))
    }
}
