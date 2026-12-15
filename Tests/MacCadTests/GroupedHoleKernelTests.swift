import MacCadSketch
import XCTest
@testable import MacCadCore

final class GroupedHoleKernelTests: XCTestCase {
    func testFastenerRimsUseTheStockSideAndRejectOpenArcsAndConicalShoulders() async throws {
        var outline = SketchDraft()
        _ = try outline.rectangle(.zero, Point2(20, 20))
        let blanks = try await geometry.extrude(outline, frame: SketchFrame(.xy), distance: 10)
        let stock = try XCTUnwrap(blanks.first?.solid)
        func drilled(_ x: Double, _ entry: HoleParameters.Entrance) async throws -> Solid {
            let tool = try await hole(at: SIMD3(x, 10, 10), depth: .throughAll, entrance: entry, length: 11)
            return try await geometry.cut(stock, with: [tool])
        }
        func rim(_ solid: Solid, at height: Double, radius: Double) async throws -> String {
            let mesh = try await geometry.mesh(for: solid)
            let edge = try XCTUnwrap(mesh.circularEdges.first {
                abs(mesh.worldPoint($0.center).z - height) < 1e-7 && abs($0.radius - radius) < 1e-7
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key], "Missing reference for radius \(radius) at Z=\(height)")
        }

        let recessed = try await drilled(10, .counterbore(diameter: 8, depth: 3))
        for (z, radius, normal) in [(7.0, 2.0, 1.0), (7, 4, 1), (0, 2, -1)] {
            let key = try await rim(recessed, at: z, radius: radius)
            let seat = try await geometry.fastenerSeat(ofEdge: key, on: recessed)
            assertDistance(seat.centroid, SIMD3(10, 10, z), accuracy: 1e-7)
            assertDistance(seat.normal, SIMD3(0, 0, normal), accuracy: 1e-7)
        }
        let open = try await drilled(20, .standard)
        let cone = try await drilled(10, .countersink(diameter: 8, angle: .pi / 2))
        for (solid, z) in [(open, 10.0), (cone, 8.0)] {
            let key = try await rim(solid, at: z, radius: 2)
            do {
                _ = try await geometry.fastenerSeat(ofEdge: key, on: solid)
                XCTFail("A partial circle or the cone-to-shaft transition cannot supply a flat seat.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .reference)
            }
        }
    }

    func testStackedStockSharesOneEntranceAndBlindPoint() async throws {
        let base = try await geometry.box(width: 20, depth: 20, height: 4)
        let upper = try await geometry.transform(base, by: .init(translation: SIMD3(0, 0, 8)))
        let lower = try await geometry.transform(base, by: .init(translation: SIMD3(0, 0, 1)))
        let origin = SIMD3<Double>(10, 10, 12)
        let location = (id: CADID(), center: origin)
        let variants: [(HoleParameters.Entrance, HoleParameters.Depth, Double, Double?, Double, Double)] = [
            (.standard, .throughAll, 11.01, nil, 16, 16),
            (.counterbore(diameter: 8, depth: 2), .throughAll, 11.01, nil, 40, 16),
            (.countersink(diameter: 8, angle: .pi / 2), .throughAll, 11.01, nil, 80.0 / 3, 16),
            (.standard, .blind(8), 8, .pi / 2, 16, 20.0 / 3)
        ]
        for (entrance, depth, length, angle, upperLoss, lowerLoss) in variants {
            let cutter = try await hole(at: origin, depth: depth, entrance: entrance, length: length, point: angle)
            let result = try await geometry.cutGroupedHole([upper, lower], cutter: cutter, at: [location],
                                                           origin: origin, preservingSeedIdentity: true)
            XCTAssertEqual(result.positions, [[0], [0]])
            let first = try await geometry.properties(of: result.solids[0])
            let second = try await geometry.properties(of: result.solids[1])
            XCTAssertEqual(first.solidCount, 1)
            XCTAssertEqual(second.solidCount, 1)
            XCTAssertEqual(first.volume, 1_600 - upperLoss * .pi, accuracy: 1e-7)
            XCTAssertEqual(second.volume, 1_600 - lowerLoss * .pi, accuracy: 1e-7)
            if entrance == .standard, depth == .throughAll {
                let legacy = try await geometry.cut(upper, with: [cutter])
                let legacyMesh = try await geometry.mesh(for: legacy)
                let groupedMesh = try await geometry.mesh(for: result.solids[0])
                let authoredWalls = legacyMesh.cylindricalFaceKeys.compactMap { legacyMesh.faceReferences[$0] }
                XCTAssertFalse(authoredWalls.isEmpty)
                for key in authoredWalls {
                    XCTAssertTrue(groupedMesh.faceReferences.values.contains(groupedMesh.preferredFaceReference(key)))
                }
            }
        }
    }

    func testPlacementProofIsPerStockAndCoincidentAddressesShareThePhysicalCutter() async throws {
        let (left, right, origin, cutter) = try await lateralStock()
        let rightCenter = SIMD3<Double>(22, 6, 4)
        let layouts = [(CADID(), origin), (CADID(), rightCenter), (CADID(), origin)]
        let result = try await geometry.cutGroupedHole([left, right], cutter: cutter, at: layouts, origin: origin)
        XCTAssertEqual(result.positions, [[0, 2], [1]])
        for solid in result.solids {
            let properties = try await geometry.properties(of: solid)
            XCTAssertEqual(properties.volume, 576 - 16 * .pi, accuracy: 1e-8)
        }
    }

    func testPointedSideBreakoutRemovesAnExactHalfNotchFromRearStock() async throws {
        let base = try await geometry.box(width: 20, depth: 20, height: 4)
        let upper = try await geometry.transform(base, by: .init(translation: SIMD3(-10, -10, 8)))
        let lower = try await geometry.transform(base, by: .init(translation: SIMD3(-10, 0, 1)))
        let origin = SIMD3<Double>(0, 0, 12)
        let cutter = try await hole(at: origin, depth: .blind(8), entrance: .counterbore(diameter: 8, depth: 2),
                                    length: 8, point: .pi / 2)
        let cut = try await geometry.cutGroupedHole([upper, lower], cutter: cutter, at: [(CADID(), origin)], origin: origin)
        XCTAssertEqual(cut.positions, [[0], [0]])
        let front = try await geometry.properties(of: cut.solids[0])
        let rear = try await geometry.properties(of: cut.solids[1])
        XCTAssertEqual(front.solidCount, 1)
        XCTAssertEqual(rear.solidCount, 1)
        XCTAssertEqual(front.volume, 1_600 - 40 * .pi, accuracy: 1e-7)
        XCTAssertEqual(rear.volume, 1_600 - 10 * .pi / 3, accuracy: 1e-7)
    }

    func testRearStockRetainsItsAuthoredSideFaceKeyAfterDrilling() async throws {
        let frame = SketchFrame(.xy)
        let corners = [Point2(20, 0), Point2(50, 0), Point2(50, 20), Point2(20, 20)]
        let profile = SketchDraft(entities: zip(corners, Array(corners.dropFirst()) + [corners[0]]).map {
            SketchEntity(.line($0.0, $0.1))
        })
        let extrusions = try await geometry.extrude(profile, frame: frame, distance: 5)
        let rear = try XCTUnwrap(extrusions.first?.solid)
        let rearMesh = try await geometry.mesh(for: rear)
        var sideKey: String?
        for ordinal in rearMesh.planarFaceKeys {
            guard let key = rearMesh.faceReferences[ordinal] else { continue }
            let face = try await geometry.planarFaceCentroid(of: key, on: rear)
            if face.normal.x > 0.9, abs(face.centroid.x - 50) < 1e-8 { sideKey = key }
        }
        let key = try XCTUnwrap(sideKey)
        let box = try await geometry.box(width: 30, depth: 20, height: 6)
        let front = try await geometry.transform(box, by: .init(translation: SIMD3(0, 0, 8)))
        let origin = SIMD3<Double>(25, 10, 14)
        let cutter = try await hole(at: origin, depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 2), length: 14.01)
        let cut = try await geometry.cutGroupedHole([front, rear], cutter: cutter, at: [(CADID(), origin)], origin: origin)
        let face = try await geometry.planarFaceCentroid(of: key, on: cut.solids[1])
        XCTAssertEqual(face.centroid.x, 50, accuracy: 1e-8)
        XCTAssertEqual(face.centroid.y, 10, accuracy: 1e-8)
        XCTAssertEqual(face.centroid.z, 2.5, accuracy: 1e-8)
        XCTAssertEqual(face.normal.x, 1, accuracy: 1e-8)
    }

    func testGroupedHoleRejectsAnUncutStockAndATangentOnlyCenter() async throws {
        let (left, right, origin, cutter) = try await lateralStock()
        do {
            _ = try await geometry.cutGroupedHole([left, right], cutter: cutter, at: [(CADID(), origin)], origin: origin)
            XCTFail("A selected stock must lose material.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertEqual(failure.inputIndex, 1)
        }

        let tangent = SIMD3<Double>(14, 6, 4)
        let rightCenter = SIMD3<Double>(22, 6, 4)
        do {
            _ = try await geometry.cutGroupedHole([left, right], cutter: cutter,
                at: [(CADID(), origin), (CADID(), tangent), (CADID(), rightCenter)], origin: origin)
            XCTFail("A tangent-only center cannot count as drilled in either body.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .noMaterialEffect)
            XCTAssertEqual(failure.fields, [.profile])
            XCTAssertEqual(failure.inputIndex, 1)
        }
        for stock in [left, right] {
            let properties = try await geometry.properties(of: stock)
            XCTAssertEqual(properties.volume, 576, accuracy: 1e-8)
        }
    }

    func testTangentEffectiveHolesRejectZeroThicknessStock() async throws {
        let (left, right, origin, cutter) = try await lateralStock()
        let touch = SIMD3<Double>(9, 6, 4)
        let rightCenter = SIMD3<Double>(22, 6, 4)
        do {
            _ = try await geometry.cutGroupedHole([left, right], cutter: cutter,
                at: [(CADID(), origin), (CADID(), touch), (CADID(), rightCenter)], origin: origin)
            XCTFail("Two effective holes cannot leave a zero-thickness edge.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidShape)
            XCTAssertEqual(failure.fields, [.target])
            XCTAssertEqual(failure.inputIndex, 0)
        }
    }

    @MainActor func testCancellationAfterGeometryWorkerStarts() async throws {
        let (left, right, origin, cutter) = try await lateralStock()
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(8))
        gate.arm()
        let locations = [(CADID(), origin), (CADID(), SIMD3<Double>(22, 6, 4))]
        let task = Task { try await gate.geometry.cutGroupedHole([left, right], cutter: cutter, at: locations, origin: origin) }
        defer { task.cancel(); gate.signal() }
        _ = try await waitForObservation("Grouped Hole reached the geometry worker", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        task.cancel()
        gate.signal()
        do {
            _ = try await task.value
            XCTFail("Canceled native proof cannot return solids or position flags.")
        } catch is CancellationError {
            let volume = try await geometry.properties(of: right).volume
            XCTAssertEqual(volume, 576, accuracy: 1e-8)
        }
    }

    private func lateralStock(isolation: isolated (any Actor)? = #isolation) async throws -> (Solid, Solid, SIMD3<Double>, Solid) {
        let left = try await geometry.box(width: 12, depth: 12, height: 4)
        let right = try await geometry.transform(left, by: .init(translation: SIMD3(16, 0, 0)))
        let origin = SIMD3<Double>(5, 6, 4)
        return (left, right, origin, try await hole(at: origin, depth: .throughAll, length: 4.01))
    }

    private func hole(at origin: SIMD3<Double>, depth: HoleParameters.Depth, entrance: HoleParameters.Entrance = .standard,
                      length: Double, point: Double? = nil, isolation: isolated (any Actor)? = #isolation) async throws -> Solid {
        let frame = SketchFrame(origin: origin, xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let parameters = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: depth,
                                            entrance: entrance, drillPointAngle: point)
        return try await geometry.holeTool(parameters, frame: frame, length: length, id: CADID())
    }
}
