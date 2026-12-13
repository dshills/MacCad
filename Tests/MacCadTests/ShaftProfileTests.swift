import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class ShaftProfileTests: XCTestCase {
    func testTBoneRectangleReliefsFollowNominalEditsAndReplay() throws {
        for axis in SketchDraft.SlotAxis.allCases {
            for placement in SketchDraft.RectanglePlacement.allCases {
                var draft = SketchDraft()
                let ids = try draft.positionedTBoneRectangle(anchor: .zero, placement: placement,
                                                             width: 60, height: 20, radius: 2, axis: axis)
                let encoder = JSONEncoder(), decoder = JSONDecoder()
                draft = SketchDraft(
                    entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                    constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
                )
                draft.entities.reverse()
                draft.constraints.reverse()
                let anchor = Point2(28, -11), width = 18.0, height = 42.0, radius = 4.0
                let values: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(anchor), ids.width: .scalar(width), ids.height: .scalar(height), ids.radius: .scalar(radius)
                ]
                for i in draft.constraints.indices {
                    if let value = values[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                XCTAssertEqual(solved.sketch.dimensionedTBoneRectangles(), [ids])
                XCTAssertTrue(solved.sketch.dimensionedDogboneRectangles().isEmpty)
                let profile = solved.sketch.entities.reversed().filter(\.contributesToProfile)
                XCTAssertEqual(profile.map(\.id), ids.edgeIDs)
                let origin = placement == .center ? anchor - Point2(width, height) / 2 : anchor
                let dx = axis == .vertical ? radius : 0, dy = axis == .horizontal ? radius : 0
                let centers = [Point2(width - dx, dy), Point2(width - dx, height - dy),
                               Point2(dx, height - dy), Point2(dx, dy)]
                for i in 0..<4 {
                    guard case .line(let a, let b) = profile[2 * i].curve,
                          case .arc(let center, let r, _, let sweep) = profile[2 * i + 1].curve else {
                        return XCTFail("Expected four straight sides alternating with cutter reliefs.")
                    }
                    XCTAssertEqual(simd_distance(a, b), i.isMultiple(of: 2) ? width - 4 * dx : height - 4 * dy, accuracy: 1e-7)
                    XCTAssertLessThan(simd_distance(center, origin + centers[i]), 1e-7)
                    XCTAssertEqual(r, radius, accuracy: 1e-8)
                    XCTAssertEqual(sweep, .pi, accuracy: 1e-8)
                }
                let regions = try SketchRegions.find(in: solved.sketch)
                XCTAssertEqual(regions.count, 1)
                let area = width * height + 2 * .pi * radius * radius
                XCTAssertEqual(try XCTUnwrap(regions.first).area, area, accuracy: 1e-5)
            }
        }
    }

    func testTBoneRectangleKeepsLocalAxisAfterRotationAndMirror() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedTBoneRectangle(anchor: Point2(40, 0), placement: .center,
                                                     width: 24, height: 20, radius: 2, axis: .horizontal)
        draft = try draft.rotating(Set(draft.entities.map(\.id)), by: .pi / 2, around: .zero).draft
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        for (id, value) in [(ids.width, 32.0), (ids.height, 14.0), (ids.radius, 3.0)] {
            let mirrored = try XCTUnwrap(copy.constraintIDs[id])
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == mirrored })
            edited.constraints[index].value = .scalar(value)
        }
        let result = try SketchSolver().solve(edited)
        XCTAssertTrue(result.status.accepted)
        XCTAssertEqual(result.sketch.dimensionedTBoneRectangles().count, 2)
        let curves = Dictionary(uniqueKeysWithValues: result.sketch.entities.map { ($0.id, $0.curve) })
        let relief = try XCTUnwrap(copy.entityIDs[ids.edgeIDs[1]])
        guard case .arc(let center, let radius, _, let sweep) = curves[relief],
              case .arc(let original, _, _, let turn) = curves[ids.edgeIDs[1]] else { return XCTFail("Missing relief.") }
        XCTAssertLessThan(simd_distance(center, Point2(56, 4)), 1e-7)
        XCTAssertLessThan(simd_distance(original, Point2(8, 52)), 1e-7)
        XCTAssertEqual(radius, 3, accuracy: 1e-8)
        XCTAssertEqual(sweep, -.pi, accuracy: 1e-8)
        XCTAssertEqual(turn, .pi, accuracy: 1e-8)
        XCTAssertEqual(try SketchRegions.find(in: result.sketch).count, 2)
    }

    func testTBoneRectangleValidatesToolFitAndReliefOverhang() throws {
        for axis in SketchDraft.SlotAxis.allCases {
            var draft = SketchDraft()
            func add(_ span: Double, _ straight: Double, _ corner: Point2 = .zero) throws -> SketchDraft.RoundedRectangleDimensions {
                try draft.positionedTBoneRectangle(anchor: corner, placement: .lowerLeft,
                                                    width: axis == .horizontal ? span : straight,
                                                    height: axis == .horizontal ? straight : span, radius: 3, axis: axis)
            }
            XCTAssertThrowsError(try add(5.999, 14))
            XCTAssertThrowsError(try add(6, 12.0009))
            XCTAssertThrowsError(try add(6, 14, Point2(-99_999, -99_999)))
            XCTAssertEqual(draft, SketchDraft())
            let ids = try add(6, 12.001)
            XCTAssertEqual(try SketchSolver().solve(draft).status, .fullyConstrained)
            let span = axis == .horizontal ? ids.width : ids.height
            let straight = axis == .horizontal ? ids.height : ids.width
            for (id, value) in [(span, 5.99), (straight, 12.0), (ids.radius, 3.1)] {
                var edit = draft
                let i = try XCTUnwrap(edit.constraints.firstIndex { $0.id == id })
                edit.constraints[i].value = .scalar(value)
                XCTAssertThrowsError(try SketchSolver().solve(edit))
            }
            let index = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .equalRadius })
            draft.constraints.remove(at: index)
            XCTAssertTrue(draft.dimensionedTBoneRectangles().isEmpty)
        }
    }

    func testDogboneRectangleReliefsAndStableEdits() throws {
        for placement in SketchDraft.RectanglePlacement.allCases {
            var draft = SketchDraft()
            let ids = try draft.positionedDogboneRectangle(anchor: .zero, placement: placement,
                                                           width: 60, height: 20, radius: 2)
            XCTAssertNil(ids.angle)
            XCTAssertEqual(ids.edgeIDs.count, 8)
            let original = draft.entities.map(\.id)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let edits: [(Point2, Double, Double, Double)] = [
                (.zero, 60, 20, 2), (Point2(80, -14), 18, 52, 6), (Point2(-23, 45), 82, 9, 1.25)
            ]
            for (anchor, width, height, radius) in edits {
                let values: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(anchor), ids.width: .scalar(width), ids.height: .scalar(height), ids.radius: .scalar(radius)
                ]
                for i in draft.constraints.indices {
                    if let value = values[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                draft = solved.sketch
                XCTAssertEqual(draft.dimensionedDogboneRectangles(), [ids])
                XCTAssertEqual(draft.entities.reversed().map(\.id), original)
                let profile = draft.entities.reversed().filter(\.contributesToProfile)
                XCTAssertEqual(profile.map(\.id), ids.edgeIDs)
                let origin = placement == .center ? anchor - Point2(width, height) / 2 : anchor
                let corners = [origin + Point2(width, 0), origin + Point2(width, height), origin + Point2(0, height), origin]
                for i in 0..<4 {
                    guard case .line(let a, let b) = profile[2 * i].curve,
                          case .arc(let center, let r, let start, let sweep) = profile[2 * i + 1].curve else {
                        return XCTFail("Expected alternating straight sides and semicircular reliefs.")
                    }
                    let nominal = i.isMultiple(of: 2) ? width : height
                    XCTAssertEqual(simd_distance(a, b), nominal - 2 * sqrt(2.0) * radius, accuracy: 1e-7)
                    XCTAssertEqual(r, radius, accuracy: 1e-8)
                    XCTAssertEqual(sweep, .pi, accuracy: 1e-8)
                    let middle = start + sweep / 2
                    let corner = center + r * Point2(cos(middle), sin(middle))
                    XCTAssertLessThan(simd_distance(corner, corners[i]), 1e-7)
                }
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                // Each corner replaces a right triangle with a half disk.
                let expected = width * height + 4 * (.pi / 2 - 1) * radius * radius
                XCTAssertEqual(try XCTUnwrap(regions.first).area, expected, accuracy: 1e-5)
            }
        }
    }

    func testDogboneRectangleMirrorPreservesWindingAndNominalAxes() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedDogboneRectangle(anchor: Point2(40, 0), placement: .center,
                                                       width: 22, height: 14, radius: 2)
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        for (id, value) in [(ids.width, 32.0), (ids.height, 10.0), (ids.radius, 3.0)] {
            let mirrored = try XCTUnwrap(copy.constraintIDs[id])
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == mirrored })
            edited.constraints[index].value = .scalar(value)
        }
        let result = try SketchSolver().solve(edited)
        XCTAssertTrue(result.status.accepted)
        XCTAssertEqual(result.sketch.dimensionedDogboneRectangles().count, 2)
        let curves = Dictionary(uniqueKeysWithValues: result.sketch.entities.map { ($0.id, $0.curve) })
        let side = try XCTUnwrap(copy.entityIDs[ids.edgeIDs[0]])
        let relief = try XCTUnwrap(copy.entityIDs[ids.edgeIDs[1]])
        guard case .line(let a, let b) = curves[side], case .arc(_, let r, _, let sweep) = curves[relief],
              case .arc(_, let original, _, let turn) = curves[ids.edgeIDs[1]] else { return XCTFail("Missing relief.") }
        XCTAssertLessThan(simd_distance(a, Point2(-5, 24 + 3 * sqrt(2.0))), 1e-7)
        XCTAssertLessThan(simd_distance(b, Point2(-5, 56 - 3 * sqrt(2.0))), 1e-7)
        XCTAssertEqual(r, 3, accuracy: 1e-8)
        XCTAssertEqual(sweep, -.pi, accuracy: 1e-8)
        XCTAssertEqual(original, 2, accuracy: 1e-8)
        XCTAssertEqual(turn, .pi, accuracy: 1e-8)
        XCTAssertEqual(try SketchRegions.find(in: result.sketch).count, 2)
    }

    func testDogboneRectangleRejectsCollapsedSidesAndReliefOverhang() throws {
        var draft = SketchDraft()
        let trim = 2 * sqrt(2.0) * 3
        for width in [trim, trim + 0.0009, .nan, .infinity] {
            XCTAssertThrowsError(try draft.positionedDogboneRectangle(anchor: .zero, placement: .center,
                                                                      width: width, height: 16, radius: 3))
        }
        // The nominal box fits. The cutter extends past the right limit.
        XCTAssertThrowsError(try draft.positionedDogboneRectangle(anchor: Point2(99_979.5, 0), placement: .lowerLeft,
                                                                  width: 20, height: 16, radius: 3))
        XCTAssertEqual(draft, SketchDraft())
        let ids = try draft.positionedDogboneRectangle(anchor: .zero, placement: .lowerLeft,
                                                       width: 20, height: 16, radius: 3)
        for (id, value) in [(ids.width, trim), (ids.height, trim), (ids.radius, 6.0)] {
            var edit = draft
            let i = try XCTUnwrap(edit.constraints.firstIndex { $0.id == id })
            edit.constraints[i].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edit))
        }
        let link = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .equalLength })
        draft.constraints.remove(at: link)
        XCTAssertTrue(draft.dimensionedDogboneRectangles().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    func testBeltTangenciesSurviveEqualAndExchangedPulleyRadii() throws {
        let directions: [(SketchDraft.ShaftFlat, Point2)] = [
            (.top, Point2(0, 1)), (.right, Point2(1, 0)), (.bottom, Point2(0, -1)), (.left, Point2(-1, 0))
        ]
        for (side, direction) in directions {
            var draft = SketchDraft()
            let ids = try draft.positionedBelt(center: .zero, firstRadius: 5, secondRadius: 35, centerDistance: 50, side: side)
            let original = draft.entities.map(\.id)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let edits: [(Point2, Double, Double, Double)] = [
                (.zero, 5, 35, 50), (Point2(-9, 22), 10, 10, 75), (Point2(13, -34), 35, 5, 50),
                (Point2(-22, 10), 3, 17, 20.001)
            ]
            for (center, a, b, d) in edits {
                let values: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(center), ids.firstRadius: .scalar(a), ids.secondRadius: .scalar(b),
                    ids.centerDistance: .scalar(d)
                ]
                for i in draft.constraints.indices {
                    if let value = values[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let result = try SketchSolver().solve(draft)
                XCTAssertEqual(result.status, .fullyConstrained)
                draft = result.sketch
                XCTAssertEqual(draft.dimensionedBelts(), [ids])
                XCTAssertEqual(draft.entities.reversed().map(\.id), original)
                let curves = draft.entities.reversed().filter(\.contributesToProfile).map(\.curve)
                guard curves.count == 4, case .arc(let first, let r1, _, let wrap1) = curves[3],
                      case .arc(let second, let r2, _, let wrap2) = curves[1] else { return XCTFail("Expected two contact arcs.") }
                XCTAssertLessThan(simd_distance(first, center), 1e-8)
                XCTAssertLessThan(simd_distance(second, center + d * direction), 1e-8)
                XCTAssertEqual(r1, a, accuracy: 1e-8)
                XCTAssertEqual(r2, b, accuracy: 1e-8)
                XCTAssertEqual(wrap1, .pi + 2 * asin((a - b) / d), accuracy: 1e-8)
                XCTAssertEqual(wrap1 + wrap2, 2 * .pi, accuracy: 1e-8)
                for i in curves.indices {
                    let end = try XCTUnwrap(curves[i].tangentAwayFromEndpoint(.end))
                    let start = try XCTUnwrap(curves[(i + 1) % 4].tangentAwayFromEndpoint(.start))
                    XCTAssertLessThan(simd_length(end + start), 1e-8)
                }
                let run = sqrt(d * d - (a - b) * (a - b))
                let length = try SketchDraft.beltPathLength(firstRadius: a, secondRadius: b, centerDistance: d)
                XCTAssertEqual(length, a * wrap1 + b * wrap2 + 2 * run, accuracy: 1e-7)
                XCTAssertEqual(try SketchRegions.find(in: draft).count, 1)
            }
        }
    }

    func testBeltOutsideThinWallUsesExactContactLength() async throws {
        var draft = SketchDraft()
        try draft.positionedBelt(center: .zero, firstRadius: 35, secondRadius: 5, centerDistance: 50)
        let face = try draft.thinWallProfile(thickness: 2, placement: .outside)
        let service = geometry
        let parts = try await service.extrude(face, frame: SketchFrame(.xy), distance: 8)
        XCTAssertEqual(parts.count, 1)
        let solid = try XCTUnwrap(parts.first?.solid)
        let length = 80 + 40 * Double.pi + 60 * asin(0.6)
        // Offsetting a convex loop adds the perimeter strip and one full disk.
        assertSolid(try await service.properties(of: solid), volume: 8 * (2 * length + 4 * .pi))
    }

    func testBeltMirrorKeepsWindingAndIndependentDimensions() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedBelt(center: Point2(-80, 60), firstRadius: 6, secondRadius: 9, centerDistance: 40)
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        let mapped = try XCTUnwrap(copy.constraintIDs[ids.firstRadius])
        let i = try XCTUnwrap(edited.constraints.firstIndex { $0.id == mapped })
        edited.constraints[i].value = .scalar(20)
        let result = try SketchSolver().solve(edited)
        XCTAssertTrue(result.status.accepted)
        XCTAssertEqual(result.sketch.dimensionedBelts().count, 2)
        let first = draft.entities[3].id, second = draft.entities[1].id
        let a = try XCTUnwrap(copy.entityIDs[first]), b = try XCTUnwrap(copy.entityIDs[second])
        let curves = Dictionary(uniqueKeysWithValues: result.sketch.entities.map { ($0.id, $0.curve) })
        guard case .arc(_, let source, _, let turn) = curves[first],
              case .arc(let c1, let r, _, let wrap) = curves[a],
              case .arc(let c2, _, _, _) = curves[b] else { return XCTFail("Expected mirrored contact arcs.") }
        XCTAssertEqual(source, 6, accuracy: 1e-8)
        XCTAssertEqual(r, 20, accuracy: 1e-8)
        XCTAssertLessThan(simd_distance(c1, Point2(60, -80)), 1e-8)
        XCTAssertLessThan(simd_distance(c2, Point2(60, -40)), 1e-8)
        XCTAssertGreaterThan(turn, 0)
        XCTAssertLessThan(wrap, -.pi)
    }

    func testBeltRejectsOverlappingPulleysAndLeavesSlotsIndependent() throws {
        var draft = SketchDraft()
        try draft.positionedSlot(firstCenter: .zero, centerDistance: 20, radius: 3, axis: .horizontal)
        XCTAssertTrue(draft.dimensionedBelts().isEmpty)
        let before = draft
        XCTAssertThrowsError(try draft.positionedBelt(center: .zero, firstRadius: 3, secondRadius: 3, centerDistance: 20))
        let invalid: [(Double, Double, Double)] = [
            (.nan, 5, 20), (5, 0.0009, 20), (5, 6, .infinity), (5, 5, 10.0009), (5, 5, 200_001)
        ]
        for (a, b, d) in invalid {
            XCTAssertThrowsError(try SketchDraft.beltPathLength(firstRadius: a, secondRadius: b, centerDistance: d))
            XCTAssertThrowsError(try draft.positionedBelt(center: .zero, firstRadius: a, secondRadius: b, centerDistance: d))
        }
        XCTAssertThrowsError(try draft.positionedBelt(center: Point2(99_980, 0), firstRadius: 4, secondRadius: 5, centerDistance: 20))
        XCTAssertEqual(draft, before)
        let ids = try draft.positionedBelt(center: Point2(0, 25), firstRadius: 5, secondRadius: 5, centerDistance: 20)
        XCTAssertEqual(draft.dimensionedBelts(), [ids])
        let i = try XCTUnwrap(draft.constraints.firstIndex { $0.id == ids.secondRadius })
        draft.constraints[i].value = .scalar(15)
        XCTAssertThrowsError(try SketchSolver().solve(draft))
    }

    func testKeyholeRebuildsAClosedProfileAfterLargeEditsInEachDirection() throws {
        let directions: [(SketchDraft.ShaftFlat, Point2)] = [
            (.top, Point2(0, 1)), (.right, Point2(1, 0)), (.bottom, Point2(0, -1)), (.left, Point2(-1, 0))
        ]
        for (side, direction) in directions {
            var draft = SketchDraft()
            let ids = try draft.positionedKeyhole(center: .zero, radius: 5, width: 6, centerDistance: 12, side: side)
            let original = draft.entities.map(\.id)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let edits: [(Point2, Double, Double, Double)] = [
                (.zero, 5, 6, 12), (Point2(-18, 24), 16, 31, 17), (Point2(9, -2), 3, 1, 52)
            ]
            for (center, radius, width, distance) in edits {
                let values: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(center), ids.radius: .scalar(radius), ids.width: .scalar(width),
                    ids.centerDistance: .scalar(distance)
                ]
                for i in draft.constraints.indices {
                    if let value = values[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let result = try SketchSolver().solve(draft)
                XCTAssertEqual(result.status, .fullyConstrained)
                draft = result.sketch
                XCTAssertEqual(draft.dimensionedKeyholes(), [ids])
                XCTAssertTrue(draft.dimensionedKeyways().isEmpty)
                XCTAssertEqual(draft.entities.reversed().map(\.id), original)
                let profile = draft.entities.reversed().filter(\.contributesToProfile).map(\.curve)
                guard profile.count == 4, case .arc(let cap, let r, _, let sweep) = profile[1],
                      case .arc(let origin, let head, _, let turn) = profile[3] else { return XCTFail("Expected two arcs.") }
                XCTAssertLessThan(simd_distance(origin, center), 1e-8)
                XCTAssertLessThan(simd_distance(cap, center + distance * direction), 1e-8)
                XCTAssertEqual(head, radius, accuracy: 1e-8)
                XCTAssertEqual(r, width / 2, accuracy: 1e-8)
                XCTAssertEqual(sweep, .pi, accuracy: 1e-8)
                let angle = asin(width / (2 * radius)), mouth = sqrt(radius * radius - width * width / 4)
                XCTAssertEqual(turn, 2 * .pi - 2 * angle, accuracy: 1e-8)
                let headArea = radius * radius * (.pi - angle) + width * mouth / 2
                let area = headArea + width * (distance - mouth) + .pi * width * width / 8
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                XCTAssertEqual(try XCTUnwrap(regions.first).area, area, accuracy: 1e-5)
            }
        }
    }

    func testKeyholeMirrorPreservesWindingAndIndependentWidthAndReach() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyhole(center: Point2(0, 20), radius: 5, width: 6, centerDistance: 12)
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        for (id, value) in [(ids.width, 4.0), (ids.centerDistance, 23.0)] {
            let mapped = try XCTUnwrap(copy.constraintIDs[id])
            let i = try XCTUnwrap(edited.constraints.firstIndex { $0.id == mapped })
            edited.constraints[i].value = .scalar(value)
        }
        let result = try SketchSolver().solve(edited)
        XCTAssertTrue(result.status.accepted)
        XCTAssertEqual(result.sketch.dimensionedKeyholes().count, 2)
        let original = draft.entities[1].id, reflected = try XCTUnwrap(copy.entityIDs[original])
        let curves = Dictionary(uniqueKeysWithValues: result.sketch.entities.map { ($0.id, $0.curve) })
        guard case .arc(let a, let r, _, let turn) = curves[original],
              case .arc(let b, let s, _, let reflectedTurn) = curves[reflected] else { return XCTFail("Expected both caps.") }
        XCTAssertLessThan(simd_distance(a, Point2(0, 32)), 1e-8)
        XCTAssertLessThan(simd_distance(b, Point2(43, 0)), 1e-8)
        XCTAssertEqual(r, 3, accuracy: 1e-8)
        XCTAssertEqual(s, 2, accuracy: 1e-8)
        XCTAssertEqual(turn, .pi, accuracy: 1e-8)
        XCTAssertEqual(reflectedTurn, -.pi, accuracy: 1e-8)
        XCTAssertEqual(try SketchRegions.find(in: result.sketch).count, 2)
    }

    func testKeyholeRejectsInvalidGeometryAndEditsWithoutPartialMutation() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyhole(center: .zero, radius: 5, width: 6, centerDistance: 12)
        let before = draft
        XCTAssertThrowsError(try draft.positionedKeyhole(center: .zero, radius: 5, width: 6, centerDistance: 12))
        XCTAssertEqual(draft, before)
        let invalid: [(Point2, Double, Double, Double)] = [
            (.zero, .nan, 6, 12), (.zero, 5, .infinity, 12), (.zero, 5, 6, .nan), (.zero, 5, 0.0019, 12),
            (.zero, 5, 10, 12), (.zero, 5, 9.9991, 12), (.zero, 5, 6, 5), (.zero, 5, 6, 5.0009),
            (Point2(99_996, 0), 5, 6, 12), (Point2(0, 99_986), 5, 6, 12)
        ]
        for (center, radius, width, distance) in invalid {
            var empty = SketchDraft()
            XCTAssertThrowsError(try empty.positionedKeyhole(center: center, radius: radius, width: width, centerDistance: distance))
            XCTAssertEqual(empty, SketchDraft())
        }
        for (id, value) in [(ids.radius, 3.0), (ids.width, 10.0), (ids.centerDistance, 4.5)] {
            var edited = before
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
        var boundary = SketchDraft()
        try boundary.positionedKeyhole(center: .zero, radius: 5, width: 0.002, centerDistance: 5.001)
        XCTAssertEqual(try SketchSolver().solve(boundary).status, .fullyConstrained)
    }

    func testSplinedShaftClosedAnalyticProfileAndLinkedDimensionsAfterReopen() throws {
        for teeth in [4, 7, 16] {
            var draft = SketchDraft()
            let ids = try draft.positionedSplinedShaft(center: .zero, rootRadius: 10, tipRadius: 12, width: 3, teeth: teeth)
            XCTAssertEqual(ids.teeth, teeth)
            XCTAssertNil(ids.angle)
            let original = draft.entities.map(\.id)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
            )
            draft.entities.reverse()
            draft.constraints.reverse()
            let edits: [(Point2, Double, Double, Double)] = [
                (.zero, 10, 12, 3), (Point2(-15, 31), 4, 23, 0.5), (Point2(8, -2), 25, 25.5, 9)
            ]
            for (center, root, tip, width) in edits {
                let changes: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(center), ids.rootRadius: .scalar(root), ids.tipRadius: .scalar(tip), ids.width: .scalar(width)
                ]
                for i in draft.constraints.indices {
                    if let value = changes[draft.constraints[i].id] { draft.constraints[i].value = value }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained, "\(teeth) teeth")
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                draft = solved.sketch
                XCTAssertEqual(draft.dimensionedSplinedShafts(), [ids])
                XCTAssertEqual(draft.entities.reversed().map(\.id), original)
                let profile = draft.entities.reversed().filter(\.contributesToProfile).map(\.curve)
                XCTAssertEqual(profile.count, 4 * teeth)
                let pitch = 2 * Double.pi / Double(teeth), half = width / 2
                for i in 0..<teeth {
                    guard case .line(let a, let b) = profile[4 * i],
                          case .arc(let c, let tipRadius, _, let tipArc) = profile[4 * i + 1],
                          case .line(let d, let e) = profile[4 * i + 2],
                          case .arc(let f, let rootRadius, _, let gap) = profile[4 * i + 3] else {
                        return XCTFail("Expected two straight sides and two arcs per tooth.")
                    }
                    let normal = Point2(cos(Double(i) * pitch), sin(Double(i) * pitch))
                    let across = Point2(-normal.y, normal.x)
                    XCTAssertLessThan(simd_distance(c, center), 1e-7)
                    XCTAssertLessThan(simd_distance(f, center), 1e-7)
                    XCTAssertEqual(tipRadius, tip, accuracy: 1e-8)
                    XCTAssertEqual(rootRadius, root, accuracy: 1e-8)
                    XCTAssertEqual(tipArc, 2 * asin(half / tip), accuracy: 1e-8)
                    XCTAssertEqual(gap, pitch - 2 * asin(half / root), accuracy: 1e-8)
                    XCTAssertLessThan(simd_distance(d - b, width * across), 1e-7)
                    XCTAssertLessThan(simd_distance(e - a, width * across), 1e-7)
                    XCTAssertGreaterThan(simd_dot(b - a, normal), 0)
                }
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                // Area under one circle between the two parallel flanks.
                func strip(_ radius: Double) -> Double {
                    radius * radius * asin(half / radius) + half * sqrt(radius * radius - half * half)
                }
                let area = Double.pi * root * root + Double(teeth) * (strip(tip) - strip(root))
                XCTAssertEqual(try XCTUnwrap(regions.first).area, area, accuracy: 1e-5)
            }
        }
    }

    func testSplinedShaftToothAngleReseedsAcrossTheSeam() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedSplinedShaft(center: .zero, rootRadius: 8, tipRadius: 11, width: 2,
                                                   teeth: 7, angle: 350 * .pi / 180)
        let angleID = try XCTUnwrap(ids.angle)
        let original = draft.entities.map(\.id)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        draft = SketchDraft(
            entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
            constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
        )
        draft.entities.reverse()
        draft.constraints.reverse()
        let center = Point2(37, -16)
        for angle in [Double.pi / 30, .pi, 1.75 * .pi] {
            let changes: [CADID: SketchConstraint.Value] = [
                ids.anchor: .point(center), ids.rootRadius: .scalar(12), ids.tipRadius: .scalar(19),
                ids.width: .scalar(4), angleID: .scalar(angle)
            ]
            for i in draft.constraints.indices {
                if let value = changes[draft.constraints[i].id] { draft.constraints[i].value = value }
            }
            let solved = try SketchSolver().solve(draft)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            draft = solved.sketch
            XCTAssertEqual(draft.dimensionedSplinedShafts(), [ids])
            XCTAssertEqual(draft.entities.reversed().map(\.id), original)
            let curves = draft.entities.reversed().map(\.curve)
            for i in 0..<ids.teeth {
                guard case .line(let a, let b) = curves[4 * i],
                      case .arc(let c, let tip, let start, let sweep) = curves[4 * i + 1] else {
                    return XCTFail("Missing tooth flank or tip.")
                }
                let bearing = angle + 2 * .pi * Double(i) / Double(ids.teeth)
                let direction = Point2(cos(bearing), sin(bearing))
                XCTAssertLessThan(simd_distance(simd_normalize(b - a), direction), 1e-8)
                XCTAssertLessThan(simd_distance(c, center), 1e-7)
                XCTAssertEqual(tip, 19, accuracy: 1e-7)
                XCTAssertEqual(sweep, 2 * asin(2.0 / 19), accuracy: 1e-8)
                XCTAssertEqual(cos(start + sweep / 2 - bearing), 1, accuracy: 1e-12)
            }
            XCTAssertEqual(try SketchRegions.find(in: draft).count, 1)
        }
    }

    func testSplinedShaftToothAngleTracksRotatedAndMirroredGuides() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedSplinedShaft(center: Point2(20, 0), rootRadius: 6, tipRadius: 8,
                                                   width: 2, teeth: 5, angle: .pi / 6)
        let tip = draft.entities[1].id
        draft = try draft.rotating(Set(draft.entities.map(\.id)), by: .pi / 2, around: .zero).draft
        let axis = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        draft.entities.append(axis)
        let mirror = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = mirror.draft
        let angle = try XCTUnwrap(mirror.constraintIDs[try XCTUnwrap(ids.angle)])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == angle })
        guard case .scalar(let value) = edited.constraints[index].value else { return XCTFail("Missing mirrored angle.") }
        XCTAssertEqual(value, 2 * .pi - .pi / 6, accuracy: 1e-10)
        edited.constraints[index].value = .scalar(.pi / 3)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.sketch.dimensionedSplinedShafts().count, 2)
        let curves = Dictionary(uniqueKeysWithValues: solved.sketch.entities.map { ($0.id, $0.curve) })
        let mirroredTip = try XCTUnwrap(mirror.entityIDs[tip])
        guard case .arc(_, _, let start, let sweep) = curves[tip],
              case .arc(_, _, let reflected, let turn) = curves[mirroredTip] else { return XCTFail("Missing tip.") }
        XCTAssertGreaterThan(sweep, 0)
        XCTAssertLessThan(turn, 0)
        XCTAssertEqual(cos(start + sweep / 2 - (.pi / 2 + .pi / 6)), 1, accuracy: 1e-12)
        XCTAssertEqual(cos(reflected + turn / 2 - (-.pi / 2 + .pi / 3)), 1, accuracy: 1e-12)
        XCTAssertEqual(try SketchRegions.find(in: solved.sketch).count, 2)
    }

    func testSplinedShaftToothAngleRejectsInvalidEntriesAndRequiresItsGuide() throws {
        var draft = SketchDraft()
        for angle in [0.0, -0.1, 2 * .pi, .nan, .infinity] {
            XCTAssertThrowsError(try draft.positionedSplinedShaft(center: .zero, rootRadius: 8, tipRadius: 10,
                                                                 width: 2, teeth: 4, angle: angle))
            XCTAssertEqual(draft, SketchDraft())
        }
        let ids = try draft.positionedSplinedShaft(center: .zero, rootRadius: 8, tipRadius: 10,
                                                   width: 2, teeth: 4, angle: .pi / 4)
        let angle = try XCTUnwrap(ids.angle)
        let index = try XCTUnwrap(draft.constraints.firstIndex { $0.id == angle })
        var invalid = draft
        invalid.constraints[index].value = .scalar(0)
        XCTAssertThrowsError(try SketchSolver().solve(invalid))
        draft.constraints.removeAll { $0.kind == .horizontal }
        XCTAssertTrue(draft.dimensionedSplinedShafts().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    func testSplinedShaftOrientationAfterRotationMirrorAndIndependentWidthEdit() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedSplinedShaft(center: Point2(20, 0), rootRadius: 6, tipRadius: 8, width: 2, teeth: 5)
        let tip = draft.entities[1].id
        draft = try draft.rotating(Set(draft.entities.map(\.id)), by: .pi / 2, around: .zero).draft
        let axis = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        draft.entities.append(axis)
        let mirror = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = mirror.draft
        let width = try XCTUnwrap(mirror.constraintIDs[ids.width])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == width })
        edited.constraints[index].value = .scalar(4)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.sketch.dimensionedSplinedShafts().count, 2)
        let curves = Dictionary(uniqueKeysWithValues: solved.sketch.entities.map { ($0.id, $0.curve) })
        let mirroredTip = try XCTUnwrap(mirror.entityIDs[tip])
        guard case .arc(let a, _, let start, let sweep) = curves[tip],
              case .arc(let b, _, let reflected, let turn) = curves[mirroredTip] else { return XCTFail("Missing tip.") }
        XCTAssertLessThan(simd_distance(a, Point2(0, 20)), 1e-7)
        XCTAssertLessThan(simd_distance(b, Point2(0, -20)), 1e-7)
        XCTAssertEqual(sin(start + sweep / 2), 1, accuracy: 1e-8)
        XCTAssertEqual(sin(reflected + turn / 2), -1, accuracy: 1e-8)
        XCTAssertEqual(sweep, 2 * asin(1.0 / 8), accuracy: 1e-8)
        XCTAssertEqual(turn, -2 * asin(2.0 / 8), accuracy: 1e-8)
        XCTAssertEqual(try SketchRegions.find(in: solved.sketch).count, 2)
    }

    func testSplinedShaftRejectsOverlapShortLandsAndCollapsedDimensionEdits() throws {
        let maximum = SketchDraft.maximumSplineWidth(rootRadius: 10, teeth: 8)
        XCTAssertEqual(maximum, 20 * sin(.pi / 8) - 0.001, accuracy: 1e-12)
        let invalid: [(Double, Double, Double, Int)] = [
            (10, 12, 3, 3), (10, 12, 3, 17), (10, 10, 3, 8), (10, 10.0009, 3, 8), (10, 12, 0.0009, 8),
            (10, 12, maximum.nextUp, 8), (10, 12, 8, 8), (0, 5, 1, 8), (.nan, 12, 3, 8), (10, .infinity, 3, 8)
        ]
        var draft = SketchDraft()
        for (root, tip, width, teeth) in invalid {
            XCTAssertThrowsError(try draft.positionedSplinedShaft(center: .zero, rootRadius: root, tipRadius: tip,
                                                                 width: width, teeth: teeth))
            XCTAssertEqual(draft, SketchDraft())
        }
        XCTAssertThrowsError(try draft.positionedSplinedShaft(center: Point2(99_989, 0), rootRadius: 10, tipRadius: 12,
                                                             width: 3, teeth: 8))
        let ids = try draft.positionedSplinedShaft(center: .zero, rootRadius: 10, tipRadius: 12, width: maximum, teeth: 8)
        XCTAssertEqual(try SketchSolver().solve(draft).status, .fullyConstrained)
        let before = draft
        XCTAssertThrowsError(try draft.positionedSplinedShaft(center: .zero, rootRadius: 10, tipRadius: 12, width: maximum, teeth: 8))
        XCTAssertEqual(draft, before)
        for (id, value) in [(ids.width, 8.0), (ids.tipRadius, 10), (ids.rootRadius, 8)] {
            var edit = before
            let i = try XCTUnwrap(edit.constraints.firstIndex { $0.id == id })
            edit.constraints[i].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edit))
        }
        let link = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .equalLength })
        draft.constraints.remove(at: link)
        XCTAssertTrue(draft.dimensionedSplinedShafts().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    func testKeywayConstrainedRecessAndProjectingBoreKeepCurveIDsAcrossEdits() throws {
        let directions: [(SketchDraft.ShaftFlat, Point2)] = [
            (.top, Point2(0, 1)), (.right, Point2(1, 0)), (.bottom, Point2(0, -1)), (.left, Point2(-1, 0))
        ]
        for (side, normal) in directions {
            var draft = SketchDraft()
            let ids = try draft.positionedKeyway(center: .zero, radius: 10, width: 6, offset: 8, side: side)
            XCTAssertNil(ids.angle)
            let entities = draft.entities.map(\.id)
            let encoder = JSONEncoder(), decoder = JSONDecoder()
            draft = SketchDraft(
                entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
                constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
            )
            draft.constraints.reverse()
            let edits: [(Point2, Double, Double, Double)] = [
                (.zero, 10, 6, 8), (Point2(-12, 18), 4, 2, 7), (Point2(9, -5), 25, 48, 1)
            ]
            for (center, radius, width, offset) in edits {
                let changes: [CADID: SketchConstraint.Value] = [
                    ids.anchor: .point(center), ids.radius: .scalar(radius), ids.width: .scalar(width), ids.offset: .scalar(offset)
                ]
                for i in draft.constraints.indices {
                    if let change = changes[draft.constraints[i].id] { draft.constraints[i].value = change }
                }
                let solved = try SketchSolver().solve(draft)
                XCTAssertEqual(solved.status, .fullyConstrained)
                XCTAssertEqual(solved.degreesOfFreedom, 0)
                draft = solved.sketch
                XCTAssertEqual(draft.entities.map(\.id), entities)
                XCTAssertEqual(draft.dimensionedKeyways(), [ids])
                let edges = draft.entities.filter(\.contributesToProfile).map(\.curve)
                guard edges.count == 4, case .line(let p, let q) = edges[1],
                      case .arc(let origin, let r, _, let sweep) = edges[3] else { return XCTFail("Expected a keyed shaft.") }
                XCTAssertLessThan(simd_distance(origin, center), 1e-8)
                XCTAssertEqual(r, radius, accuracy: 1e-8)
                XCTAssertLessThan(simd_distance((p + q) / 2, center + offset * normal), 1e-8)
                XCTAssertLessThan(simd_distance(q - p, width * Point2(-normal.y, normal.x)), 1e-8)
                let angle = asin(width / (2 * radius))
                XCTAssertEqual(sweep, 2 * .pi - 2 * angle, accuracy: 1e-8)
                let mouth = sqrt(radius * radius - width * width / 4)
                let segment = radius * radius * angle - width * mouth / 2
                let expected = Double.pi * radius * radius - segment + width * (offset - mouth)
                let regions = try SketchRegions.find(in: draft)
                XCTAssertEqual(regions.count, 1)
                XCTAssertEqual(try XCTUnwrap(regions.first).area, expected, accuracy: 1e-5)
            }
        }
    }

    func testAngledKeywayRebuildsFromSeatToBore() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyway(center: .zero, radius: 10, width: 6, offset: 8, angle: .pi / 8)
        let angleID = try XCTUnwrap(ids.angle)
        let original = draft.entities.map(\.id)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        draft = SketchDraft(
            entities: try decoder.decode([SketchEntity].self, from: encoder.encode(draft.entities)),
            constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(draft.constraints))
        )
        draft.entities.reverse()
        draft.constraints.reverse()
        let center = Point2(23, -19)
        for (angle, offset) in [(1.3 * Double.pi, 17.0), (0.07, 2.0)] {
            let changes: [CADID: SketchConstraint.Value] = [
                ids.anchor: .point(center), ids.radius: .scalar(13), ids.width: .scalar(10),
                ids.offset: .scalar(offset), angleID: .scalar(angle)
            ]
            for i in draft.constraints.indices {
                if let change = changes[draft.constraints[i].id] { draft.constraints[i].value = change }
            }
            let solved = try SketchSolver().solve(draft)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.degreesOfFreedom, 0)
            draft = solved.sketch
            XCTAssertEqual(draft.entities.reversed().map(\.id), original)
            XCTAssertEqual(draft.dimensionedKeyways(), [ids])
            XCTAssertTrue(draft.dimensionedKeyholes().isEmpty)
            let curves = draft.entities.reversed().map(\.curve)
            guard case .line(let a, let b) = curves[0], case .line(_, let c) = curves[1],
                  case .arc(let origin, let radius, _, let sweep) = curves[3] else { return XCTFail("Missing keyway.") }
            let normal = Point2(cos(angle), sin(angle))
            XCTAssertLessThan(simd_distance(origin, center), 1e-8)
            XCTAssertEqual(radius, 13, accuracy: 1e-8)
            XCTAssertEqual(sweep, 2 * .pi - 2 * asin(5.0 / 13), accuracy: 1e-8)
            XCTAssertLessThan(simd_distance(b - a, (offset - 12) * normal), 1e-8)
            XCTAssertLessThan(simd_distance((b + c) / 2, center + offset * normal), 1e-8)
            XCTAssertLessThan(simd_distance(c - b, 10 * Point2(-normal.y, normal.x)), 1e-8)
            XCTAssertEqual(try SketchRegions.find(in: draft).count, 1)
        }
        draft.constraints.removeAll { $0.id == angleID }
        XCTAssertTrue(draft.dimensionedKeyways().isEmpty)
        XCTAssertEqual(try SketchSolver().solve(draft).degreesOfFreedom, 1)
    }

    func testAngledKeywayEditsMirroredGuideIndependently() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyway(center: Point2(0, 20), radius: 5, width: 6, offset: 3, angle: .pi / 6)
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        let angle = try XCTUnwrap(copy.constraintIDs[try XCTUnwrap(ids.angle)])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == angle })
        guard case .scalar(let reflected) = edited.constraints[index].value else { return XCTFail("Missing angle.") }
        XCTAssertEqual(reflected, 2 * .pi - .pi / 6, accuracy: 1e-10)
        edited.constraints[index].value = .scalar(.pi / 4)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        XCTAssertEqual(solved.sketch.dimensionedKeyways().count, 2)
        let flat = draft.entities[1].id
        let mirrored = try XCTUnwrap(copy.entityIDs[flat])
        let arc = try XCTUnwrap(copy.entityIDs[draft.entities[3].id])
        let curves = Dictionary(uniqueKeysWithValues: solved.sketch.entities.map { ($0.id, $0.curve) })
        guard case .line(let a, let b) = curves[flat], case .line(let p, let q) = curves[mirrored],
              case .arc(_, _, _, let sweep) = curves[arc] else { return XCTFail("Missing mirrored keyway.") }
        let source = Point2(0, 20) + 3 * Point2(cos(.pi / 6), sin(.pi / 6))
        let target = Point2(20, 0) + 3 * Point2(cos(3 * .pi / 4), sin(3 * .pi / 4))
        XCTAssertLessThan(simd_distance((a + b) / 2, source), 1e-8)
        XCTAssertLessThan(simd_distance((p + q) / 2, target), 1e-8)
        XCTAssertLessThan(sweep, -.pi)
        XCTAssertEqual(try SketchRegions.find(in: solved.sketch).count, 2)
    }

    func testAngledKeywayChecksRetainedArcExtrema() throws {
        var draft = SketchDraft()
        let center = Point2(99_990.5, 0)
        // The endpoints fit at 45°, but the retained arc crosses the +X limit.
        for angle in [0.0, -.pi, 2 * .pi, .nan, .infinity, .pi / 4] {
            XCTAssertThrowsError(try draft.positionedKeyway(center: center, radius: 10, width: 8, offset: 6, angle: angle))
            XCTAssertEqual(draft, SketchDraft())
        }
        // At this bearing the missing segment includes the offending extremum.
        let ids = try draft.positionedKeyway(center: center, radius: 10, width: 8, offset: 6, angle: 2 * .pi - 0.05)
        XCTAssertEqual(try SketchSolver().solve(draft).status, .fullyConstrained)
        let angleID = try XCTUnwrap(ids.angle)
        let index = try XCTUnwrap(draft.constraints.firstIndex { $0.id == angleID })
        for angle in [0.0, .pi / 4] {
            draft.constraints[index].value = .scalar(angle)
            XCTAssertThrowsError(try SketchSolver().solve(draft))
        }
    }

    func testKeywayMirrorSwapsAxesAndEditsOnlyTheReflectedFlat() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyway(center: Point2(0, 20), radius: 5, width: 6, offset: 3)
        let axis = SketchEntity(.line(.zero, Point2(10, 10)), construction: true)
        draft.entities.append(axis)
        let copy = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = copy.draft
        let offset = try XCTUnwrap(copy.constraintIDs[ids.offset])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == offset })
        edited.constraints[index].value = .scalar(7)
        let result = try SketchSolver().solve(edited)
        XCTAssertTrue(result.status.accepted)
        XCTAssertEqual(result.sketch.dimensionedKeyways().count, 2)
        let original = draft.entities[1].id
        let mirrored = try XCTUnwrap(copy.entityIDs[original])
        let arc = try XCTUnwrap(copy.entityIDs[draft.entities[3].id])
        let curves = Dictionary(uniqueKeysWithValues: result.sketch.entities.map { ($0.id, $0.curve) })
        guard case .line(let start, let end) = curves[original],
              case .line(let a, let b) = curves[mirrored], case .arc(_, _, _, let turn) = curves[arc] else {
            return XCTFail("Expected a mirrored flat and major arc.")
        }
        XCTAssertLessThan(simd_distance(start, Point2(3, 23)), 1e-8)
        XCTAssertLessThan(simd_distance(end, Point2(-3, 23)), 1e-8)
        XCTAssertLessThan(simd_distance(a, Point2(27, 3)), 1e-8)
        XCTAssertLessThan(simd_distance(b, Point2(27, -3)), 1e-8)
        XCTAssertLessThan(turn, -.pi)
        XCTAssertEqual(try SketchRegions.find(in: result.sketch).count, 2)
    }

    func testKeywaySeedingPreservesAHandDrawnNotchPastTheCenter() throws {
        var draft = SketchDraft()
        try draft.positionedKeyway(center: .zero, radius: 5, width: 6, offset: 3)
        draft.entities[0].curve = .line(Point2(3, 4), Point2(3, -3))
        draft.entities[1].curve = .line(Point2(3, -3), Point2(-3, -3))
        draft.entities[2].curve = .line(Point2(-3, -3), Point2(-3, 4))
        draft.entities[4].curve = .line(.zero, Point2(0, -3))
        XCTAssertTrue(draft.dimensionedKeyways().isEmpty)
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        guard case .line(let a, let b) = solved.sketch.entities[0].curve else { return XCTFail("Missing wall.") }
        XCTAssertEqual(a.y, 4, accuracy: 1e-8)
        XCTAssertEqual(b.y, -3, accuracy: 1e-8)
    }

    func testKeywayRejectsCollapsedWallsAmbiguousOffsetsAndInvalidEdits() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedKeyway(center: .zero, radius: 5, width: 6, offset: 3)
        let before = draft
        XCTAssertThrowsError(try draft.positionedKeyway(center: .zero, radius: 5, width: 6, offset: 3))
        XCTAssertEqual(draft, before)
        let invalid: [(Point2, Double, Double, Double)] = [
            (.zero, 5, 0.0009, 3), (.zero, 5, 9.9991, 6), (.zero, 5, 10, 6),
            (.zero, 5, 6, 0), (.zero, 5, 6, 3.9991), (.zero, 5, 6, 4), (.zero, 5, 6, 4.5),
            (.zero, 5, 6, 5), (.zero, 5, 6, 5.0009), (.zero, .nan, 6, 3), (.zero, 5, .infinity, 6),
            (.zero, 5, 6, .nan), (Point2(99_996, 0), 5, 6, 3), (Point2(0, 99_995), 5, 6, 6)
        ]
        for (center, radius, width, offset) in invalid {
            var empty = SketchDraft()
            XCTAssertThrowsError(try empty.positionedKeyway(center: center, radius: radius, width: width, offset: offset))
            XCTAssertEqual(empty, SketchDraft())
        }
        for (id, value) in [(ids.width, 8.0), (ids.offset, 4.5), (ids.radius, 3.0)] {
            var edited = before
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
        for offset in [3.999, 5.001] {
            var boundary = SketchDraft()
            try boundary.positionedKeyway(center: .zero, radius: 5, width: 6, offset: offset)
            XCTAssertEqual(try SketchSolver().solve(boundary).status, .fullyConstrained)
        }
    }

    func testShaftFlatAndOpposingFlatsKeepTheirSidesAfterLargeDimensionEdits() throws {
        let solver = SketchSolver()
        for flat in SketchDraft.ShaftFlat.allCases {
            let direction: Point2 = switch flat {
            case .top: Point2(0, 1)
            case .right: Point2(1, 0)
            case .bottom: Point2(0, -1)
            case .left: Point2(-1, 0)
            }
            for doubleFlat in [false, true] {
                var draft = SketchDraft()
                let ids = try draft.positionedShaft(center: .zero, radius: 10, flatOffset: 6,
                                                    flat: flat, doubleFlat: doubleFlat)
                let entityIDs = draft.entities.map(\.id)
                let original = try solver.solve(draft)
                XCTAssertEqual(original.status, .fullyConstrained)
                let encoder = JSONEncoder(), decoder = JSONDecoder()
                var edited = SketchDraft(
                    entities: try decoder.decode([SketchEntity].self, from: encoder.encode(original.sketch.entities)),
                    constraints: try decoder.decode([SketchConstraint].self, from: encoder.encode(original.sketch.constraints))
                )
                let edits: [(Point2, Double, Double)] = [
                    (Point2(12, -5), 4, 3.95), (Point2(-25, 42), 42, 2), (Point2(5, 8), 7, 6.999)
                ]
                for (center, radius, offset) in edits {
                    let changes: [CADID: SketchConstraint.Value] = [
                        ids.anchor: .point(center), ids.radius: .scalar(radius), ids.flatOffset: .scalar(offset)
                    ]
                    for index in edited.constraints.indices {
                        if let value = changes[edited.constraints[index].id] { edited.constraints[index].value = value }
                    }
                    let result = try solver.solve(edited)
                    let context = "\(flat), double \(doubleFlat), radius \(radius), offset \(offset)"
                    guard result.status == .fullyConstrained else { return XCTFail("\(context) produced \(result.status)") }
                    XCTAssertEqual(result.degreesOfFreedom, 0, context)
                    XCTAssertEqual(result.sketch.entities.map(\.id), entityIDs, context)
                    try checkShaft(result.sketch, center: center, radius: radius, offset: offset,
                                   direction: direction, doubleFlat: doubleFlat, context: context)
                    edited = result.sketch
                }
            }
        }
    }

    func testShaftRejectsCollapsedAndDuplicateFlatsWithoutChangingTheSketch() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedShaft(center: .zero, radius: 8, flatOffset: 6, flat: .top)
        let before = draft
        let invalid: [(Point2, Double, Double)] = [
            (.zero, 8, 6), (.zero, 8, 0), (.zero, 8, -2), (.zero, 8, .nan),
            (.zero, 8, 0.0009), (.zero, 8, 7.9991), (.zero, 8, 8), (.zero, 8, 9),
            (.zero, 0.0015, 0.001), (.zero, .infinity, 2), (.zero, 100_001, 2),
            (Point2(99_996, 0), 10, 9), (Point2(.nan, 0), 10, 4)
        ]
        for (center, radius, offset) in invalid {
            XCTAssertThrowsError(try draft.positionedShaft(center: center, radius: radius, flatOffset: offset, flat: .top))
            XCTAssertEqual(draft, before)
        }
        for (id, value) in [(ids.flatOffset, 7.9999), (ids.radius, 6.0001), (ids.radius, 5)] {
            var edited = before
            let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == id })
            edited.constraints[index].value = .scalar(value)
            XCTAssertThrowsError(try SketchSolver().solve(edited))
        }
        var trimmed = SketchDraft()
        try trimmed.positionedShaft(center: Point2(0, 99_994), radius: 12, flatOffset: 6, flat: .top)
        XCTAssertEqual(try SketchSolver().solve(trimmed).status, .fullyConstrained)
    }

    func testShaftSeedingLeavesTheComplementaryCircularSegmentAlone() throws {
        var draft = SketchDraft()
        try draft.positionedShaft(center: .zero, radius: 10, flatOffset: 6, flat: .top)
        guard case .arc(let center, let radius, let start, let turn) = draft.entities[1].curve else {
            return XCTFail("Expected the shaft wall arc.")
        }
        let minor = turn - 2 * Double.pi
        draft.entities[1].curve = .arc(center: center, radius: radius, startAngle: start, sweep: minor)
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained)
        guard case .arc(_, _, _, let sweep) = solved.sketch.entities[1].curve else { return XCTFail("Expected a segment.") }
        XCTAssertEqual(sweep, minor, accuracy: 1e-8)
    }

    func testShaftMirroredFlatsKeepWindingAndIndependentOffset() throws {
        var draft = SketchDraft()
        let ids = try draft.positionedShaft(center: Point2(0, 18), radius: 8, flatOffset: 6, flat: .top, doubleFlat: true)
        let axis = SketchEntity(.line(.zero, Point2(10, 0)), construction: true)
        draft.entities.append(axis)
        let mirrored = try draft.mirror(Set(draft.entities.map(\.id)), across: axis.id)
        var edited = mirrored.draft
        let offset = try XCTUnwrap(mirrored.constraintIDs[ids.flatOffset])
        let index = try XCTUnwrap(edited.constraints.firstIndex { $0.id == offset })
        edited.constraints[index].value = .scalar(1)
        let solved = try SketchSolver().solve(edited)
        XCTAssertTrue(solved.status.accepted)
        let copies = Set(mirrored.entityIDs.values)
        let outline = solved.sketch.entities.filter { $0.contributesToProfile && copies.contains($0.id) }
        guard outline.count == 4, case .line(let a, let b) = outline[0].curve,
              case .arc(_, _, _, let turn) = outline[1].curve else { return XCTFail("Expected the mirrored shaft.") }
        XCTAssertEqual(a.y, -19, accuracy: 1e-8)
        XCTAssertEqual(b.y, -19, accuracy: 1e-8)
        XCTAssertEqual(turn, -2 * asin(1.0 / 8), accuracy: 1e-8)
        let regions = try SketchRegions.find(in: solved.sketch)
        XCTAssertEqual(regions.count, 2)
    }

    private func checkShaft(_ draft: SketchDraft, center: Point2, radius: Double, offset: Double, direction: Point2,
                            doubleFlat: Bool, context: String) throws {
        let count = doubleFlat ? 2 : 1
        let edges = draft.entities.filter(\.contributesToProfile).map(\.curve)
        guard edges.count == count * 2 else { return XCTFail(context) }
        let halfWidth = sqrt((radius - offset) * (radius + offset))
        let cutAngle = 2 * acos(offset / radius)
        let expectedSweep = 2 * Double.pi / Double(count) - cutAngle
        for i in 0..<count {
            guard case .line(let a, let b) = edges[2 * i],
                  case .arc(let c, let r, _, let turn) = edges[2 * i + 1] else { return XCTFail(context) }
            let midpoint = center + (i == 0 ? offset : -offset) * direction
            XCTAssertLessThan(simd_distance((a + b) / 2, midpoint), 1e-6, context)
            XCTAssertEqual(simd_length(b - a), 2 * halfWidth, accuracy: 1e-6, context)
            XCTAssertLessThan(simd_distance(c, center), 1e-6, context)
            XCTAssertEqual(r, radius, accuracy: 1e-6, context)
            XCTAssertEqual(turn, expectedSweep, accuracy: 1e-6, context)
        }
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.count, 1, context)
        let removed = Double(count) * radius * radius * (cutAngle - sin(cutAngle)) / 2
        XCTAssertEqual(try XCTUnwrap(regions.first).area, .pi * radius * radius - removed, accuracy: 1e-5, context)
    }
}
