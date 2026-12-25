import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class AssemblyMotionTests: XCTestCase {
    // MOD-33, MOD-119. The screw head is wider than the slot. It can only
    // be excluded from the projected bounds while it stays above the rail.
    func testSlottedRailChecksHeadShankAndContainedStock() async throws {
        let service = geometry
        func block(_ a: Point2, _ b: Point2, _ length: Double) async throws -> Solid {
            let bodies = try await service.extrude(.rectangle(a, b), frame: SketchFrame(.xy), distance: length)
            return try XCTUnwrap(bodies.first?.solid)
        }
        let blank = try await block([-10, -10], [10, 10], 200)
        let cutter = try await block([-4, -5], [4, 11], 200)
        let rail = try await service.cut(blank, with: [cutter])
        let fastener = try await service.socketHeadFastener(.init(size: .m6, length: 12), id: CADID())
        func screw(_ x: Double, _ y: Double) async throws -> Solid {
            try await service.transform(fastener, by: .init(rotation: [-.pi / 2, 0, 0], translation: [x, y, 100]))
        }
        let free = try await screw(0, 15)
        let scrape = try await screw(1.001, 15)
        let sunk = try await screw(0, 9.99)
        let insert = try await block([-3, 1], [3, 6], 10)
        let buried = try await block([5, 1], [7, 6], 10)
        let results = try await service.overlapVolumes([(rail, free), (scrape, rail), (rail, sunk),
                                                        (rail, insert), (buried, rail)])
        let volumes = try results.map { try $0.get() }
        XCTAssertEqual(volumes[0], 0)
        XCTAssertGreaterThan(volumes[1], 0)
        XCTAssertGreaterThan(volumes[2], 0)
        XCTAssertEqual(volumes[3], 0)
        XCTAssertEqual(volumes[4], 100, accuracy: 1e-7)
    }

    // MOD-33. Corners exactly on a bore are contact. A plate with every
    // corner outside the rim can still cross the wall between its corners.
    func testPolygonBoreContactAndCrossingMatchIndependentClearance() async throws {
        let service = geometry
        let path = SpatialSketch([.init(.zero), .init([0, 0, 4])], smooth: false)
        let ring = try await service.spatialLoft(.init(width: 14, wall: 2), paths: [path], id: CADID())
        var pairs = [(Solid, Solid)]()
        for (a, b) in [(Point2(-3, -4), Point2(3, 4)), (Point2(-3, -4), Point2(3.01, 4)),
                       (Point2(-8, 6), Point2(8, 9)), (Point2(5, 5), Point2(7, 7))] {
            let bodies = try await service.extrude(.rectangle(a, b), frame: SketchFrame(.xy), start: 1, distance: 2)
            pairs.append((ring, try XCTUnwrap(bodies.first?.solid)))
        }
        let results = try await service.overlapVolumes(pairs)
        for (index, pair) in pairs.enumerated() {
            let volume = try results[index].get()
            let reference = try await service.clearance(between: pair.0, and: pair.1, includeOverlapMesh: false)
            XCTAssertEqual(volume, reference.overlapVolume, accuracy: 1e-8)
            XCTAssertEqual(volume > 0, index == 1 || index == 2)
        }
    }

    // MOD-33. A cap can clip a uniform profile, including its through hole.
    // A blind recess or a crossing of the cylindrical wall changes the section.
    func testRoundCapClippingMatchesIndependentClearance() async throws {
        let service = geometry
        func cylinder(_ radius: Double, _ height: Double) async throws -> Solid {
            let bodies = try await service.extrude(.circleDraft(.zero, radius: radius),
                                                    frame: SketchFrame(.xy), distance: height)
            return try XCTUnwrap(bodies.first?.solid)
        }
        let disk = try await cylinder(6, 2)
        let plate = try await service.extrude(.rectangle([-2, -1], [2, 1]), frame: SketchFrame(.xy), distance: 4)
        let blank = try XCTUnwrap(plate.first?.solid)
        let drill = try await cylinder(0.5, 5)
        let pocket = try await cylinder(0.5, 1)
        let through = try await service.cut(blank, with: [drill])
        let blind = try await service.cut(blank, with: [pocket])
        func move(_ solid: Solid, _ x: Double, _ z: Double) async throws -> Solid {
            try await service.transform(solid, by: .init(translation: [x, 0, z]))
        }
        let pairs = try await [
            (disk, move(through, 0, 1.75)), (move(blank, 0, -1), disk),
            (disk, move(blind, 0, 1.75)), (move(blank, 5, 1.75), disk),
            (disk, move(blank, 0, 2)), (disk, move(blank, 0, 1.999))
        ]
        let volumes = try await service.overlapVolumes(pairs).map { try $0.get() }
        XCTAssertEqual(volumes[0], (8 - .pi / 4) / 4, accuracy: 1e-10)
        XCTAssertEqual(volumes[1], 16, accuracy: 1e-10)
        XCTAssertEqual(volumes[2], volumes[0], accuracy: 1e-8)
        XCTAssertGreaterThan(volumes[3], 0)
        XCTAssertLessThan(volumes[3], 2)
        XCTAssertEqual(volumes[4], 0)
        XCTAssertEqual(volumes[5], 0.008, accuracy: 1e-10)
        for (index, pair) in pairs.enumerated() {
            let reference = try await service.clearance(between: pair.0, and: pair.1, includeOverlapMesh: false)
            XCTAssertEqual(volumes[index], reference.overlapVolume, accuracy: 1e-8)
        }
    }

    // MOD-33. The clearance operation uses a separate, unfiltered OCCT common.
    // Compare a contained solid, a crossing and an empty corner of the
    // support bounds after placing a curved skin far from the origin.
    func testSplineSurveyMatchesUnfilteredClearance() async throws {
        let service = geometry
        let path = SpatialSketch([.init(.zero), .init([0, 0, 40])], smooth: false)
        let profile = SpatialLoft(profile: .ellipse, width: 20, height: 14, up: [1, 0, 0],
                                  controls: [.init(fraction: 0.5, scale: 1.25)])
        let skin = try await service.spatialLoft(profile, paths: [path], id: CADID())
        let shift = SIMD3<Double>(1400, -2200, 710)
        let shell = try await service.transform(skin, by: .init(translation: shift))
        let stock = try await service.extrude(.circleDraft(.zero, radius: 1), frame: SketchFrame(.xy), distance: 2)
        let pin = try XCTUnwrap(stock.first?.solid)
        var pairs = [(Solid, Solid)]()
        for point: SIMD3<Double> in [[0, 0, 19], [12.25, 0, 19], [11, 7, 19]] {
            let moved = try await service.transform(pin, by: .init(translation: shift + point))
            pairs.append((shell, moved))
        }
        // A thin angled louver, in the opposite pair order from the pins.
        let bars = try await service.extrude(.rectangle([-3, -0.5], [3, 0.5]), frame: SketchFrame(.xy), distance: 1)
        let pose = RigidTransform(rotation: [0, 0, 0.55], translation: shift + [12, 0, 19])
        let louver = try await service.transform(XCTUnwrap(bars.first?.solid), by: pose)
        pairs.append((louver, shell))
        // One corner meets the widest section of the skin. Moving the
        // corner inward must restore a small positive overlap.
        let tips = try await service.extrude(.rectangle([0, 0], [1, 1]), frame: SketchFrame(.xy), distance: 1)
        let tip = try XCTUnwrap(tips.first?.solid)
        for x in [12.5, 12.49] {
            let moved = try await service.transform(tip, by: .init(translation: shift + [x, 0, 20]))
            pairs.append((shell, moved))
        }
        let results = try await service.overlapVolumes(pairs)
        let volumes = try results.map { try $0.get() }
        XCTAssertEqual(volumes[0], 2 * .pi, accuracy: 1e-6)
        XCTAssertGreaterThan(volumes[1], 0)
        XCTAssertLessThan(volumes[1], volumes[0])
        XCTAssertEqual(volumes[2], 0)
        XCTAssertGreaterThan(volumes[3], 0)
        XCTAssertLessThan(volumes[3], 6)
        XCTAssertEqual(volumes[4], 0, accuracy: 1e-8)
        XCTAssertGreaterThan(volumes[5], 0)
        for (index, pair) in pairs.enumerated() {
            let reference = try await service.clearance(between: pair.0, and: pair.1, includeOverlapMesh: false)
            XCTAssertEqual(volumes[index], reference.overlapVolume, accuracy: 1e-8)
        }
    }

    // MOD-33, MOD-119. Only the straight through bore can clear the shank.
    func testScrewSurveyDetectsHeadShankAndBlindBottomInterference() async throws {
        let service = geometry
        let screw = try await service.socketHeadFastener(.init(size: .m6, length: 12), id: CADID())
        func cylinder(_ radius: Double, _ start: Double, _ height: Double) async throws -> Solid {
            let stock = try await service.extrude(.circleDraft(.zero, radius: radius),
                                                  frame: SketchFrame(.xy), start: start, distance: height)
            return try XCTUnwrap(stock.first?.solid)
        }
        let plate = try await cylinder(12, -6, 6)
        let cutter = try await cylinder(3.3, -7, 8)
        let clear = try await service.cut(plate, with: [cutter])
        let shallow = try await cylinder(3.3, -5, 6)
        let blind = try await service.cut(plate, with: [shallow])
        let sunk = try await service.transform(screw, by: .init(translation: [0, 0, -0.01]))
        let offset = try await service.transform(screw, by: .init(translation: [0.301, 0, 0]))
        let closeFit = try await service.transform(screw, by: .init(translation: [0.299, 0, 0]))
        let placement = RigidTransform(rotation: [0, .pi / 2, 0], translation: [40, 30, 20])
        let sideways = try await service.transform(screw, by: placement)
        let support = try await service.transform(clear, by: placement)
        let results = try await service.overlapVolumes([(screw, clear), (support, sideways), (sunk, clear),
                                                        (clear, offset), (screw, blind), (screw, plate), (closeFit, clear)])
        let volumes = try results.map { try $0.get() }
        XCTAssertEqual(volumes[0], 0)
        XCTAssertEqual(volumes[1], 0)
        XCTAssertEqual(volumes[2], .pi * (25 - 3.3 * 3.3) * 0.01, accuracy: 1e-6)
        XCTAssertGreaterThan(volumes[3], 0)
        XCTAssertEqual(volumes[4], 9 * .pi, accuracy: 1e-6)
        XCTAssertEqual(volumes[5], 54 * .pi, accuracy: 1e-6)
        XCTAssertEqual(volumes[6], 0)
    }

    // MOD-90. Independently rounded arm stations on Falco Pro meet at an
    // angled collar. Real interference still needs the intersection volume.
    func testRoundStationContactsRetainTiltAndPressFits() async throws {
        let service = geometry
        typealias Point = SIMD3<Double>
        func tube(_ start: Point, _ end: Point, outer: Double, bore: Double) async throws -> Solid {
            let path = SpatialSketch([.init(start), .init(end)], smooth: false)
            return try await service.spatialLoft(.init(width: 2 * outer, wall: outer - bore),
                                                 paths: [path], id: CADID())
        }
        let center = Point(-74, -64, 10), axis = Point(-0.8, -0.6, 0)
        let left = try await tube(center - axis * 2, center, outer: 6, bore: 5)
        let end = center + axis * 2
        let flush = try await tube(end + Point(0, 0, 4e-10), center, outer: 6, bore: 5)
        let tilted = try await tube(center, end + Point(0, 0, 0.01), outer: 6, bore: 5)
        let inserted = try await tube(center - axis * 0.001, end, outer: 6, bore: 5)
        let shaft = try await tube(center, center - axis * 4, outer: 5, bore: 3)
        let press = try await tube(center, center - axis * 4, outer: 5.001, bore: 3)
        let offset = try await service.transform(shaft, by: .init(translation: Point(0, 0, 0.01)))
        let results = try await service.overlapVolumes([(left, flush), (tilted, left), (left, inserted),
                                                        (shaft, left), (left, press), (offset, left)])
        let volumes = try results.map { try $0.get() }
        XCTAssertEqual(volumes[0], 0)
        XCTAssertGreaterThan(volumes[1], 0)
        XCTAssertEqual(volumes[2], .pi * 11 * 0.001, accuracy: 1e-7)
        XCTAssertEqual(volumes[3], 0)
        XCTAssertEqual(volumes[4], .pi * 2 * (5.001 * 5.001 - 25), accuracy: 1e-7)
        XCTAssertGreaterThan(volumes[5], 0)
    }

    func testTrimmedStraightEdgesKeepFlushAndPenetratingStockDistinct() async throws {
        let service = geometry
        let path = SpatialSketch([.init(.zero), .init([0, 0, 10])], smooth: false)
        let stock = try await service.spatialLoft(.init(profile: .rectangle, width: 10, height: 10),
                                                  paths: [path], id: CADID())
        let flush = try await service.transform(stock, by: .init(translation: [10, 0, 0]))
        let into = try await service.transform(stock, by: .init(translation: [9.999, 0, 0]))
        let volumes = try await service.overlapVolumes([(stock, flush), (stock, into), (into, flush)])
        XCTAssertEqual(try volumes[0].get(), 0)
        XCTAssertEqual(try volumes[1].get(), 0.1, accuracy: 1e-7)
        XCTAssertEqual(try volumes[2].get(), 999.9, accuracy: 1e-7)
    }

    @MainActor func testIndependentCoordinatesSurviveReopenAndMatchLiveMotion() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(thickness: 20, geometry: service)
        let (_, feature) = try await makeStock(in: history, size: .init(8, 4), origin: .init(80, 0), thickness: 2)
        let arm = try bodyFor(feature.id, in: history)
        let parent = try await anchor(base, normal: .init(0, 0, 1), service: service)
        let child = try await anchor(arm, normal: .init(0, 0, -1), service: service)
        let spin = AssemblyJoint.Coordinate(position: .pi / 2, minimum: 0, maximum: .pi)
        let v = AssemblyJoint.Coordinate(position: -3, minimum: -4, maximum: 0), center = SIMD3<Double>(84, 2, 0)
        let up = SIMD3<Double>(0, 0, 1)
        let cases: [(AssemblyJoint.Kind, [String: AssemblyJoint.Coordinate], SIMD3<Double>, SIMD3<Double>)] = [
            (.cylindrical, ["spin": spin], .init(30, 20, 24), .init(0, 1, 0)),
            (.pinSlot, ["spin": spin], .init(34, 20, 20), .init(0, 1, 0)),
            (.planar, ["spin": spin, "v": v], .init(34, 17, 20), .init(0, 1, 0)),
            (.ball, ["roll": spin, "pitch": spin], .init(30, 20, 20), -up)
        ]
        for (kind, axes, expected, direction) in cases {
            let joint = try AssemblyJoint(name: kind.rawValue, kind: kind, parent: parent, child: child,
                                          position: kind == .ball ? 0 : 4, maximum: 5, axes: axes)
            try history.commit(await history.prepareAssemblyJoints([joint]))
            let reopened = try await roundTrip(history)
            XCTAssertEqual(reopened.package.manifest.assemblyJoints, [joint])
            let placement = try XCTUnwrap(reopened.assembly.placements[arm.id])
            assertDistance(placement.point(center), expected, accuracy: 1e-7)
            assertDistance(placement.rotation.act(.init(1, 0, 0)), direction, accuracy: 1e-7)
            if kind == .ball { assertDistance(placement.rotation.act(up), .init(0, -1, 0), accuracy: 1e-7) }
            let interactive = try InteractiveMotion(id: joint.id, in: reopened)
            let target = kind == .ball ? Double.pi / 2 : 1, configuration = try interactive.configuration(at: target)
            XCTAssertEqual(configuration.joints.first?.axes, axes)
            let result = try await AssemblyJoint.solve(configuration.joints, in: reopened, using: service)
            let solved = try XCTUnwrap(result.placements[arm.id])
            let movement = try XCTUnwrap(interactive.pose(at: target)[arm.id]), point = center + SIMD3(0, 2, 1)
            let turn = simd_quatd(angle: movement.angle, axis: movement.axis)
            let shown = movement.pivot + turn.act(placement.point(point) - movement.pivot) + movement.translation
            assertDistance(shown, solved.point(point), accuracy: 1e-7)

            for axis in kind.secondaryAxes {
                let secondary = try InteractiveMotion(id: joint.id, in: reopened, coordinate: axis)
                let value = axis.isAngular ? 0.35 : -1.25
                XCTAssertThrowsError(try secondary.configuration(at: secondary.limits.upperBound + 0.1))
                let proposed = try secondary.configuration(at: value), moved = try XCTUnwrap(proposed.joints.first)
                XCTAssertEqual(moved.position, joint.position)
                for other in kind.secondaryAxes where other != axis {
                    XCTAssertEqual(try moved.coordinate(other), try joint.coordinate(other))
                }
                let exact = try await AssemblyJoint.solve(proposed.joints, in: reopened, using: service)
                let target = try XCTUnwrap(exact.placements[arm.id])
                let delta = try XCTUnwrap(secondary.pose(at: value)[arm.id])
                let live = simd_quatd(angle: delta.angle, axis: delta.axis).act(placement.point(point) - delta.pivot)
                assertDistance(live + delta.pivot + delta.translation, target.point(point), accuracy: 1e-7)
                let path = try await AssemblyInterference.checkTravel(joint.id, in: reopened,
                    baseline: reopened.package.manifest.assemblyConfiguration, configuration: proposed,
                    adaptive: false, coordinate: axis, using: service)
                XCTAssertEqual(path.first?.value, secondary.saved); XCTAssertEqual(path.last?.value, value)
            }
        }
        for invalid in [["spin": spin], ["pitch": .init(position: 2, minimum: 0, maximum: 1)],
                        ["roll": .init(position: 0, minimum: -10, maximum: 1)]] {
            XCTAssertThrowsError(try AssemblyJoint(name: "Invalid", kind: .ball, parent: parent, child: child, axes: invalid))
        }
    }

    @MainActor func testIncrementalMotionRebuildsOnlyChangedPlacementsAndResizedSolids() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(thickness: 5, geometry: service)
        let (_, runnerFeature) = try await makeStock(in: history, size: .init(14, 5), origin: .init(70, 0), thickness: 4)
        let (_, capFeature) = try await makeStock(in: history, size: .init(5, 3), origin: .init(90, 0), thickness: 2)
        let (_, postFeature) = try await makeStock(in: history, size: .init(5, 4), origin: .init(100, 0), thickness: 3)
        let runner = try bodyFor(runnerFeature.id, in: history), cap = try bodyFor(capFeature.id, in: history)
        let post = try bodyFor(postFeature.id, in: history)
        let top = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let slide = try await AssemblyJoint(name: "Lift", kind: .slider, parent: top,
            child: anchor(runner, normal: SIMD3(0, 0, -1), service: service), maximum: 20)
        let follower = try await AssemblyJoint(name: "Cap", kind: .fixed,
            parent: anchor(runner, normal: SIMD3(0, 0, 1), service: service),
            child: anchor(cap, normal: SIMD3(0, 0, -1), service: service))
        let support = try await AssemblyJoint(name: "Post", kind: .fixed, parent: top,
            child: anchor(post, normal: SIMD3(0, 0, -1), service: service))
        try history.commit(await history.prepareAssemblyJoints([support, follower, slide]))
        let initial = history.current, stationary = try XCTUnwrap(initial.assembly.bodies[post.id])
        XCTAssertFalse(stationary.scene.solid === post.scene.solid)

        try history.commit(await history.prepareAssemblyJoints([support, follower, slide.withPosition(6)]))
        let moved = history.current
        XCTAssertNotEqual(moved.evaluationID, initial.evaluationID)
        XCTAssertTrue(moved.assembly.bodies[post.id]?.scene.solid === stationary.scene.solid)
        for body in [runner, cap] {
            let before = try XCTUnwrap(initial.assembly.bodies[body.id])
            let after = try XCTUnwrap(moved.assembly.bodies[body.id])
            XCTAssertFalse(after.scene.solid === before.scene.solid)
            XCTAssertEqual(after.scene.properties.minimum.z - before.scene.properties.minimum.z, 6, accuracy: 1e-7)
        }

        // Changing post thickness preserves its ID, version and seating pose.
        try await editFeature(postFeature.id, in: history) { $0.parameters = .extrude(.init(distance: 7)) }
        let resized = history.current, replacement = try XCTUnwrap(resized.assembly.bodies[post.id])
        XCTAssertEqual(replacement.version, post.version)
        XCTAssertEqual(replacement.scene.properties.volume, 140, accuracy: 1e-6)
        XCTAssertFalse(replacement.scene.solid === stationary.scene.solid)
        for body in [runner, cap] {
            XCTAssertTrue(resized.assembly.bodies[body.id]?.scene.solid === moved.assembly.bodies[body.id]?.scene.solid)
        }
        try history.commit(await history.prepareAssemblyJoints([]))
        XCTAssertTrue(history.current.assembly.bodies.isEmpty)
        XCTAssertTrue(history.current.assembledBody(cap.version)?.scene.solid === cap.scene.solid)
    }

    @MainActor func testSuggestedHingeUsesOffCenterBoreAndRetainsInsertionDepth() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func turn(_ name: String, _ circles: [(Double, Double)], z: Double, height: Double) async throws -> EvaluatedBody {
            let sketch = SketchDraft(entities: circles.map { SketchEntity(.circle(center: Point2($0.0, 0), radius: $0.1)) })
            let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: sketch, planeOffset: z)),
                                        inputs: [.datum(.xy)], name: name, to: history)
            let feature = try await add(Feature.extrude(profile.id, distance: height), to: history)
            return try bodyFor(feature.id, in: history)
        }
        let hub = try await turn("Hub", [(0, 20), (8, 3.25)], z: 0, height: 6)
        let pin = try await turn("Pin", [(35, 3)], z: 2, height: 10)
        let oversized = try await turn("Oversized", [(60, 4)], z: 1, height: 5)
        let rejected = try await AssemblyJoint.suggestions(parent: hub.id, child: oversized.id, in: history.current, using: service)
        XCTAssertFalse(rejected.contains { $0.kind == .hinge })
        let extensionPin = try await turn("Extension", [(55, 4)], z: 12, height: 4)
        let axes = try await AssemblyJoint.suggestions(parent: pin.id, child: extensionPin.id, in: history.current, using: service)
        let axis = try XCTUnwrap(axes.first { $0.kind == .concentric })
        let align = try AssemblyJoint(name: "Coupling", kind: .concentric, parent: axis.parent, child: axis.child)
        let preview = try await history.prepareAssemblyJoints([align])
        let aligned = try XCTUnwrap(preview.result.assembledBody(extensionPin.version))
        assertBounds(aligned.scene.properties, min: SIMD3(31, -4, 12), max: SIMD3(39, 4, 16), accuracy: 1e-6)
        let options = try await AssemblyJoint.suggestions(parent: hub.id, child: pin.id, in: history.current, using: service)
        let fit = try XCTUnwrap(options.first)
        XCTAssertEqual(fit.kind, .hinge); XCTAssertEqual(try XCTUnwrap(fit.radialClearance), 0.25, accuracy: 1e-7)
        XCTAssertEqual(fit.travelMM, 27, accuracy: 1e-7)
        let joint = try AssemblyJoint(name: "Hinge", kind: .hinge, parent: fit.parent, child: fit.child,
                                      position: .pi / 2, minimum: -.pi, maximum: .pi)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let reopened = try await roundTrip(history, named: "Eccentric.maccad")
        XCTAssertEqual(reopened.package.manifest.assemblyJoints.first, joint)
        let placed = try XCTUnwrap(reopened.assembledBody(pin.version))
        assertBounds(placed.scene.properties, min: SIMD3(5, -3, 2), max: SIMD3(11, 3, 12), accuracy: 1e-6)
        do {
            _ = try await AssemblyJoint.suggestions(parent: pin.id, child: hub.id, in: reopened, using: service)
            XCTFail("A new joint cannot close a placement cycle")
        } catch { XCTAssertTrue(error.localizedDescription.contains("cycle")) }
    }

    @MainActor func testFailedRebuildPreventsClearPoseAndTravelReports() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 20), thickness: 5, direction: .reverse, geometry: service)
        let (_, plate) = try await makeStock(in: history, size: Point2(20, 20), origin: Point2(60, 0), thickness: 2)
        let runner = try bodyFor(plate.id, in: history)
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Slide", kind: .slider, parent: parent, child: child, maximum: 100)
        try history.commit(await history.prepareAssemblyJoints([try joint.withPosition(5)]))
        var package = history.current.package
        let hole = try HoleParameters(frame: SketchFrame(.xy), center: Point2(6, 4), diameter: 2, depth: .throughAll)
        let missing = "shape/" + String(repeating: "0", count: 64)
        let feature = Feature(.hole(hole), inputs: [.target(base.version), .face(base.version, missing)])
        package.manifest.features.append(feature)
        let document = try await openDocument(copyOf: package, geometry: service)
        defer { document.cancelOperations() }
        XCTAssertNotNil(document.part.states[feature.id]?.message)
        XCTAssertEqual(document.part.assembledBodies.count, 2)
        document.beginAssemblyMotion()
        try await waitUntil(iterations: 800) { !document.isWorking }
        XCTAssertEqual(document.assemblyMotionInterference?.isComplete, false)
        let proposal = AssemblyConfiguration(joints: [try joint.withPosition(95)], drives: [])
        let samples = try await document.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: true)
        XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .unresolved)
        XCTAssertTrue(samples.allSatisfy { !$0.report.isComplete })
    }

    @MainActor func testHelicalJointRoundTripsSignedTravelAndDrivesAFixedFollowerThroughMCP() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse, geometry: service)
        let (_, rotorFeature) = try await makeStock(in: history, size: Point2(12, 6), origin: Point2(60, 0), thickness: 2)
        let (_, capFeature) = try await makeStock(in: history, size: Point2(8, 4), origin: Point2(90, 0), thickness: 1)
        let rotor = try bodyFor(rotorFeature.id, in: history), cap = try bodyFor(capFeature.id, in: history)
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(rotor, normal: SIMD3(0, 0, -1), service: service)
        for badLead in [nil, 0, Double.nan, Double.infinity, 60_000] as [Double?] {
            XCTAssertThrowsError(try AssemblyJoint(name: "Lift", kind: .helical, parent: parent, child: child,
                                                   maximum: 4 * .pi, leadMMPerTurn: badLead))
        }
        XCTAssertThrowsError(try AssemblyJoint(name: "Spin", kind: .hinge, parent: parent, child: child, leadMMPerTurn: 2))
        let joint = try AssemblyJoint(name: "Lift", kind: .helical, parent: parent, child: child, position: -2 * .pi,
                                      minimum: -4 * .pi, maximum: 0, leadMMPerTurn: -12)
        let follower = try await AssemblyJoint(name: "Cap", kind: .fixed,
            parent: anchor(rotor, normal: SIMD3(0, 0, 1), service: service),
            child: anchor(cap, normal: SIMD3(0, 0, -1), service: service))
        try history.commit(await history.prepareAssemblyJoints([joint, follower]))
        let reopened = try await roundTrip(history, named: "Helical dial.maccad")
        XCTAssertEqual(reopened.package.manifest.assemblyJoints.first, joint)
        let raised = try XCTUnwrap(reopened.assembledBody(rotor.version))
        XCTAssertEqual(raised.scene.properties.minimum.z, 12, accuracy: 1e-7)
        let document = try await openDocument(copyOf: reopened.package, geometry: service)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_edit_joint", "arguments": ["jointID": joint.id.description, "leadMMPerTurn": -8]],
            ["command": "maccad_set_motion", "arguments": ["motionID": joint.id.description, "target": -Double.pi / 2]],
            ["command": "maccad_list_motions", "arguments": MacCadMCP.Object()]
        ]
        let plan = try MacCadModelingPlan(label: "Change lead and turn", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(document.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Joint preview did not finish") }
        let motions = try XCTUnwrap(ready.results.last?["motions"] as? [MacCadMCP.Object])
        XCTAssertEqual(motions.first?["unit"] as? String, "rad")
        XCTAssertEqual(motions.first?["axialOffsetMM"] as? Double, 2)
        XCTAssertEqual(document.part.package.manifest, baseline)
        try document.applyModelingPlan(id: ready.id)
        let turned = try XCTUnwrap(document.part.assembledBody(cap.version))
        assertBounds(turned.scene.properties, min: SIMD3(8, 1, 4), max: SIMD3(12, 9, 5), accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(document.assemblyMotionJoints.first, joint)
        _ = await document.discardRecovery()
    }

    @MainActor func testHelicalTravelFindsAThinRoundStopBetweenAngularStations() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 20), origin: Point2(-10, -10),
                                                          thickness: 2, direction: .reverse, geometry: service)
        let (_, plate) = try await makeStock(in: history, size: Point2(8, 4), origin: Point2(60, 0), thickness: 0.1)
        let rotor = try bodyFor(plate.id, in: history)
        // Rotation alone preserves the gap to this disk. Advancing along the axis crosses it.
        let disk = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 6))])
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: disk, planeOffset: 4.5)),
                                    inputs: [.datum(.xy)], name: "Thin stop", to: history)
        _ = try await add(Feature.extrude(profile.id, distance: 0.1), to: history)
        let joint = try await AssemblyJoint(name: "Lift", kind: .helical,
            parent: anchor(base, normal: SIMD3(0, 0, 1), service: service),
            child: anchor(rotor, normal: SIMD3(0, 0, -1), service: service),
            position: .pi / 8, maximum: 3 * .pi, leadMMPerTurn: 16)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let doc = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { doc.cancelOperations() }
        let proposal = AssemblyConfiguration(joints: [try joint.withPosition(17 * .pi / 8)], drives: [])
        let quick = try await doc.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: false)
        XCTAssertTrue(quick.allSatisfy { $0.report.isComplete && !$0.report.hasViolation })
        let adaptive = try await doc.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: true)
        XCTAssertEqual(AssemblyInterference.travelCoverage(adaptive), .observedOverlap)
        let firstHit = try XCTUnwrap(adaptive.first(where: { $0.report.hasViolation }))
        XCTAssertEqual(joint.axialOffset(at: firstHit.value), 4.4, accuracy: 0.01)
        let shortStroke = AssemblyConfiguration(joints: [try joint.withPosition(.pi / 4)], drives: [])
        let clear = try await doc.assemblyTravelSamples(joint.id, configuration: shortStroke, adaptive: true)
        XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
    }

    @MainActor func testJointPlanCapturesAnchorsAndMovesAFixedFollowerInOneUndo() async throws {
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse)
        let (_, runnerFeature) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(60, 0), thickness: 4)
        let (_, capFeature) = try await makeStock(in: history, size: Point2(8, 6), origin: Point2(90, 0), thickness: 2)
        let runner = try bodyFor(runnerFeature.id, in: history), cap = try bodyFor(capFeature.id, in: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        func face(_ body: EvaluatedBody, _ z: Double) async throws -> MacCadMCP.Object {
            let key = try await body.planarFace(normal: SIMD3(0, 0, z), geometry: geometry)
            return ["body": body.id.description, "featureID": body.version.featureId.description, "reference": key]
        }
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_create_joint", "as": "lift", "arguments": [
                "kind": "slider", "name": "Lift", "parent": try await face(base, 1), "child": try await face(runner, -1)]],
            ["command": "maccad_create_joint", "arguments": [
                "kind": "fixed", "name": "Cap", "parent": try await face(runner, 1), "child": try await face(cap, -1)]],
            ["command": "maccad_edit_joint", "arguments": ["jointID": "$lift", "maximum": 18]],
            ["command": "maccad_set_motion", "arguments": ["motionID": "$lift", "target": 15]],
            ["command": "maccad_list_joints", "arguments": MacCadMCP.Object()]
        ]
        let plan = try MacCadModelingPlan(label: "Lift with cap", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(document.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Joint preview did not finish") }
        XCTAssertEqual(document.part.package.manifest, baseline)
        let staged = try XCTUnwrap(ready.results.last?["joints"] as? [MacCadMCP.Object])
        XCTAssertEqual(staged.compactMap { $0["kind"] as? String }, ["slider", "fixed"])
        document.setReviewView(.proposed)
        let follower = try XCTUnwrap(document.visibleGeometry.first { $0.id == cap.id })
        XCTAssertEqual(follower.scene.properties.minimum.z, 19, accuracy: 1e-7)
        // Independent sketch IDs must not clock either rectangular follower sideways.
        XCTAssertEqual(follower.scene.properties.minimum.x, 6, accuracy: 1e-7)
        XCTAssertEqual(follower.scene.properties.minimum.y, 2, accuracy: 1e-7)
        let shuttle = try XCTUnwrap(document.visibleGeometry.first { $0.id == runner.id })
        XCTAssertEqual(shuttle.scene.properties.maximum.x, 20, accuracy: 1e-7)
        XCTAssertEqual(shuttle.scene.properties.maximum.y, 10, accuracy: 1e-7)
        try document.applyModelingPlan(id: ready.id)
        XCTAssertEqual(document.assemblyMotionJoints.first?.maximum, 18)
        XCTAssertTrue(document.assemblyMotionJoints.allSatisfy { $0.parent.clockingEdgeKey != nil && $0.child.clockingEdgeKey != nil })
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        XCTAssertTrue(document.assemblyMotionJoints.isEmpty)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        await assertDiscardRecovery(document)
    }

    @MainActor func testMotionPlanStagesLinkedJointsAndRollsBackAnInvalidSecondMove() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse, geometry: service)
        let (_, runnerFeature) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(60, 0), thickness: 4)
        let (_, armFeature) = try await makeStock(in: history, size: Point2(16, 2), origin: Point2(90, 0), thickness: 2)
        let runner = try bodyFor(runnerFeature.id, in: history), arm = try bodyFor(armFeature.id, in: history)
        let slider = try await AssemblyJoint(name: "Lift", kind: .slider,
            parent: anchor(base, normal: SIMD3(0, 0, 1), service: service),
            child: anchor(runner, normal: SIMD3(0, 0, -1), service: service), maximum: 12)
        let hinge = try await AssemblyJoint(name: "Swing", kind: .hinge,
            parent: anchor(runner, normal: SIMD3(0, 0, 1), service: service),
            child: anchor(arm, normal: SIMD3(0, 0, -1), service: service), maximum: .pi / 2)
        try history.commit(await history.prepareAssemblyJoints([slider, hinge]))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest, mcp = MacCadMCP(application: Application())
        func stage(angle: Double) async throws {
            let steps: [MacCadMCP.Object] = [
                ["command": "maccad_list_motions", "as": "start", "arguments": MacCadMCP.Object()],
                ["command": "maccad_set_motion", "arguments": ["motionID": "$start.motions.0.motionID", "target": 12]],
                ["command": "maccad_set_motion", "arguments": ["motionID": hinge.id.description, "target": angle]],
                ["command": "maccad_list_motions", "arguments": MacCadMCP.Object()]
            ]
            let plan = try MacCadModelingPlan(label: "Lift and swing", objects: steps)
            try mcp.beginPlan(plan, in: document, revision: baseline.revision)
            try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        }
        try await stage(angle: .pi)
        XCTAssertEqual(document.modelingPlan?.phase, .failed)
        XCTAssertTrue(document.modelingPlan?.issue?.contains("Step 3") == true, document.modelingPlan?.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        try await stage(angle: .pi / 2)
        let ready = try XCTUnwrap(document.modelingPlan)
        XCTAssertEqual(ready.phase, .ready, ready.issue ?? "")
        let lifted = try XCTUnwrap(ready.results.dropFirst().first?["bodies"] as? [MacCadMCP.Object])
        XCTAssertEqual(Set(lifted.compactMap { $0["id"] as? String }), [arm.id.description, runner.id.description])
        let motions = try XCTUnwrap(ready.results.last?["motions"] as? [MacCadMCP.Object])
        XCTAssertEqual(motions.compactMap { $0["unit"] as? String }, ["mm", "rad"])
        XCTAssertEqual(motions.compactMap { $0["position"] as? Double }, [12, .pi / 2])
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setReviewView(.proposed)
        let placed = try XCTUnwrap(document.visibleGeometry.first { $0.id == arm.id })
        XCTAssertEqual(placed.scene.properties.minimum.z, 16, accuracy: 1e-7)
        try document.applyModelingPlan(id: ready.id)
        XCTAssertEqual(document.assemblyMotionJoints.map(\.position), [12, .pi / 2])
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        XCTAssertEqual(document.assemblyMotionJoints, baseline.assemblyJoints)
        await assertDiscardRecovery(document)
    }

    @MainActor func testSliderSamplesInteriorInterferenceAndExportsTheSavedPose() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse, geometry: service)
        let (_, runnerExtrusion) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(60, 0), thickness: 4)
        let runner = try bodyFor(runnerExtrusion.id, in: history)
        let stopProfile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: .rectangle(Point2(7, 3), Point2(13, 7)), planeOffset: 7)),
                                        inputs: [.datum(.xy)], name: "Stop profile", to: history)
        let stopExtrusion = try await add(Feature.extrude(stopProfile.id, distance: 2), to: history)
        let stop = try bodyFor(stopExtrusion.id, in: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [stop.id]))
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Linear travel", kind: .slider, parent: parent, child: child, maximum: 12)
        try history.commit(await history.prepareAssemblyJoints([joint]))

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let before = document.part
        XCTAssertEqual(CommandSearch.Command.matching("Assembly Motion", in: document).first, .assemblyMotion)
        document.beginAssemblyMotion()
        try await waitUntil(iterations: 800) { !document.isWorking }
        XCTAssertEqual(document.assemblyMotionInterference?.overlaps.count, 0)
        document.pickAssemblyMotionFace(.parent, jointID: joint.id, excluding: runner.id)
        XCTAssertTrue(document.canPickInViewport)
        document.selectFace(runner, key: child.faceKey)
        XCTAssertNil(document.assemblyMotionFaceSelection)
        document.selectFace(base, key: parent.faceKey)
        XCTAssertEqual(document.assemblyMotionFaceSelection?.bodyID, base.id)
        XCTAssertFalse(document.canPickInViewport)
        let moved = try joint.withPosition(12)
        document.previewAssemblyMotion([moved])
        try await waitUntil(iterations: 800) { !document.isWorking }
        XCTAssertNil(document.error); XCTAssertTrue(document.canApplyAssemblyMotion([moved]))
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first { $0.id == runner.id }).scene.properties.minimum.z, 12, accuracy: 1e-7)
        document.checkAssemblyTravel(joint.id, joints: [moved])
        try await waitUntil(iterations: 800) { !document.isWorking }
        let samples = document.assemblyMotionTravel
        XCTAssertEqual(samples.map(\.value), [0, 3, 6, 9, 12])
        XCTAssertEqual(samples.map { $0.report.overlaps.count }, [0, 0, 1, 0, 0])
        XCTAssertTrue(samples.allSatisfy { $0.report.isComplete })
        let overlap = try XCTUnwrap(samples.dropFirst(2).first?.report.overlaps.first)
        XCTAssertEqual(Set([overlap.firstBodyID, overlap.secondBodyID]), [runner.id, stop.id])
        XCTAssertEqual(overlap.volume, 48, accuracy: 1e-7)

        document.cancelAssemblyMotion()
        XCTAssertEqual(document.part.package.manifest, before.package.manifest)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first { $0.id == runner.id }).scene.properties.minimum.z, 0, accuracy: 1e-7)
        document.beginAssemblyMotion()
        document.previewAssemblyMotion([moved])
        try await waitUntil(iterations: 800) { !document.isWorking }
        XCTAssertTrue(document.canApplyAssemblyMotion([moved]), document.error ?? "")
        try await document.saveAndAssert(to: temporaryFolder().appendingPathComponent("Motion Copy.maccad"), asCopy: true)
        XCTAssertTrue(document.canApplyAssemblyMotion([moved]))
        document.applyAssemblyMotion()
        XCTAssertNil(document.error, "The preview must follow the document to its copied identity.")
        XCTAssertEqual(document.part.package.manifest.revision, before.package.manifest.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features, before.package.manifest.features)
        document.undo()
        XCTAssertEqual(document.assemblyMotionJoints.first?.position, 0)
        document.redo()
        XCTAssertEqual(document.assemblyMotionJoints.first?.position, 12)
        let (reopened, url) = try await saveAndReopenDocument(document, named: "Actuator.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        let scope = reopened.exportScope()
        let placed = try XCTUnwrap(scope.bodies.first { $0.id == runner.id })
        XCTAssertEqual(placed.properties.minimum.z, 12, accuracy: 1e-7)
        XCTAssertEqual(placed.properties.maximum.z, 16, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(reopened.part.versions[runner.version]).scene.properties.minimum.x, 60, accuracy: 1e-7)
        let step = url.deletingLastPathComponent().appendingPathComponent("Placed runner.step")
        let stl = url.deletingLastPathComponent().appendingPathComponent("Placed runner.stl")
        try await service.writeSTEP([placed.item], to: step)
        try await service.writeSTL([placed.item], to: stl)
        let exchanged = try await service.scene(for: service.readSTEP(step))
        assertDistance(exchanged.properties.minimum, placed.properties.minimum, accuracy: 1e-7)
        let bytes = try Data(contentsOf: stl)
        XCTAssertGreaterThan(bytes.count, 84)
        let coordinates = stride(from: 84, to: bytes.count, by: 50).flatMap { triangle in
            [20, 32, 44].map { offset in
                Float(bitPattern: bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: triangle + offset, as: UInt32.self)) })
            }
        }
        XCTAssertEqual(try XCTUnwrap(coordinates.min()), 12, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(coordinates.max()), 16, accuracy: 1e-5)
    }

    @MainActor func testAdaptiveSliderDistinguishesRunningClearanceFromActualOverlap() async throws {
        // Square stock gives the same 0.5 mm side gap for any choice of clocking edge.
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 20), thickness: 5, direction: .reverse, geometry: service)
        let (_, plate) = try await makeStock(in: history, size: Point2(20, 20), origin: Point2(60, 0), thickness: 0.2)
        let runner = try bodyFor(plate.id, in: history)
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: .rectangle(Point2(20.5, 8), Point2(26, 12)), planeOffset: 17.4)),
                                   inputs: [.datum(.xy)], name: "Thin stop", to: history)
        let stop = try await add(Feature.extrude(sketch.id, distance: 0.1), to: history)
        let blocker = try bodyFor(stop.id, in: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [blocker.id]))
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Slide", kind: .slider, parent: parent, child: child, maximum: 100)
        try history.commit(await history.prepareAssemblyJoints([try joint.withPosition(5)]))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let proposal = AssemblyConfiguration(joints: [try joint.withPosition(95)], drives: [])
        let before = document.part.package.manifest
        func testGap(_ gap: Double, adaptive: Bool = true, body: CADID? = nil) async throws -> [AssemblyInterference.Sample] {
            try await document.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: adaptive, minimumClearance: gap, clearanceBodyID: body)
        }
        let placed = try XCTUnwrap(document.part.assembledBody(runner.version))
        XCTAssertEqual(placed.scene.properties.maximum.x, 20, accuracy: 1e-7)
        let quick = try await testGap(1, adaptive: false)
        XCTAssertTrue(quick.allSatisfy { $0.report.isComplete && !$0.report.hasViolation })
        XCTAssertNil(AssemblyInterference.travelCoverage(quick))
        let samples = try await testGap(1)
        XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .belowMinimum)
        XCTAssertTrue(samples.allSatisfy { $0.report.isComplete && $0.report.overlaps.isEmpty })
        let first = try XCTUnwrap(samples.first { $0.report.hasViolation })
        XCTAssertEqual(first.value, 17.2 - sqrt(0.75), accuracy: 0.001)
        let closest = try XCTUnwrap(samples.flatMap(\.report.shortfalls).min { $0.distance < $1.distance })
        XCTAssertEqual(closest.distance, 0.5, accuracy: 1e-7)
        XCTAssertEqual(Set([closest.firstBodyID, closest.secondBodyID]), [runner.id, blocker.id])
        let baseOnly = try await testGap(1, body: base.id)
        XCTAssertEqual(AssemblyInterference.travelCoverage(baseOnly), .clear)
        for id in [runner.id, blocker.id] {
            let scoped = try await testGap(1, body: id)
            XCTAssertEqual(scoped, samples)
        }
        let exact = try await testGap(0.5)
        XCTAssertEqual(AssemblyInterference.travelCoverage(exact), .clear)
        XCTAssertEqual(document.part.package.manifest, before)
    }

    @MainActor func testAdaptiveSliderFindsThinHiddenStopBetweenQuickStationsInBothDirections() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse, geometry: service)
        let (_, plate) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(60, 0), thickness: 0.2)
        let runner = try bodyFor(plate.id, in: history)
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: .rectangle(Point2(7, 3), Point2(13, 7)), planeOffset: 17.4)),
                                   inputs: [.datum(.xy)], name: "Thin stop", to: history)
        let stop = try await add(Feature.extrude(sketch.id, distance: 0.1), to: history)
        let blocker = try bodyFor(stop.id, in: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [blocker.id]))
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Slide", kind: .slider, parent: parent, child: child, maximum: 100)
        let moved = try joint.withPosition(100)
        for (from, to) in [(joint, moved), (moved, joint)] {
            try history.commit(await history.prepareAssemblyJoints([from]))
            let document = try await openDocument(copyOf: history.current.package, geometry: service)
            defer { document.cancelOperations() }
            let proposal = AssemblyConfiguration(joints: [to], drives: []), before = document.part.package.manifest
            let quick = try await document.assemblyTravelSamples(from.id, configuration: proposal, adaptive: false)
            XCTAssertEqual(quick.count, 5)
            XCTAssertTrue(quick.allSatisfy { $0.report.isComplete && $0.report.overlaps.isEmpty })
            XCTAssertNil(AssemblyInterference.travelCoverage(quick))
            XCTAssertTrue(quick.allSatisfy { $0.toNext == nil })
            let adaptive = try await document.assemblyTravelSamples(from.id, configuration: proposal, adaptive: true)
            XCTAssertTrue(adaptive.allSatisfy { $0.report.isComplete })
            XCTAssertEqual(AssemblyInterference.travelCoverage(adaptive), .observedOverlap)
            XCTAssertNil(adaptive.last?.toNext)
            XCTAssertTrue(adaptive.dropLast().allSatisfy { $0.toNext != nil })
            let values = adaptive.map(\.value)
            XCTAssertEqual(values, Set(values).sorted(by: from.position < to.position ? (<) : (>)))
            XCTAssertEqual(values.first, from.position); XCTAssertEqual(values.last, to.position)
            let first = try XCTUnwrap(adaptive.first { !$0.report.overlaps.isEmpty })
            XCTAssertEqual(first.value, from.position < to.position ? 17.2 : 17.5, accuracy: 0.001)
            XCTAssertEqual(first.report.collidingBodyIDs, [runner.id, blocker.id])
            // Even when the gap only applies to the base, a collision with the hidden stop wins.
            let scoped = try await document.assemblyTravelSamples(from.id, configuration: proposal, adaptive: true,
                                                                  minimumClearance: 1, clearanceBodyID: base.id)
            XCTAssertEqual(AssemblyInterference.travelCoverage(scoped), .observedOverlap)
            XCTAssertEqual(scoped.first { !$0.report.overlaps.isEmpty }?.report.collidingBodyIDs, [runner.id, blocker.id])
            XCTAssertEqual(document.part.package.manifest, before); XCTAssertNil(document.assemblyMotionEditorID)

            // Live motion must not flash the far pose while the path check runs.
            document.beginMovingJoint()
            document.setJointContact(true)
            document.scrubJoint(to: to.position, finish: true)
            XCTAssertEqual(document.jointPlayback?.position, from.position)
            XCTAssertFalse(document.canApplyJointPosition)
            await document.waitUntilIdle()
            let limit = try XCTUnwrap(document.jointPlayback?.contact, document.error ?? "Expected an enforced contact stop")
            XCTAssertEqual(limit.status, .observedOverlap); XCTAssertEqual(Set(limit.pair), [runner.id, blocker.id])
            XCTAssertEqual(limit.position, from.position < to.position ? 17.2 : 17.5, accuracy: 0.001)
            XCTAssertLessThanOrEqual(try XCTUnwrap(limit.gapMM), 0.0011)
            XCTAssertTrue(document.canApplyJointPosition, document.error ?? "")
            let retreat = (from.position + limit.position) / 2
            document.scrubJoint(to: retreat)
            XCTAssertEqual(document.jointPlayback?.position, retreat); XCTAssertNil(document.jointPlayback?.contact)
            document.cancelAssemblyMotion()
            XCTAssertEqual(document.part.package.manifest, before)
        }
    }

    func testTransverseSlideChecksTheInteriorOfAFilletAndAThroughBore() async throws {
        let service = geometry, axis = AssemblyAxis(origin: .zero, direction: simd_normalize(SIMD3(1, -1, 0)))
        let closest = 47.37
        func body(_ draft: SketchDraft) async throws -> EvaluatedBody {
            let stock = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 2)
            let scene = try await service.scene(for: XCTUnwrap(stock.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }
        let pin = try await body(.circleDraft(.zero, radius: 0.25))
        let center = Point2(closest + 2.35, -closest + 2.35) / sqrt(2.0)
        var draft = SketchDraft()
        _ = try draft.positionedRoundedRectangle(lowerLeft: center - Point2(2, 2), width: 13, height: 6, radius: 2)
        let corner = try await body(draft)
        func slide(_ moving: EvaluatedBody, _ fixed: EvaluatedBody, from: Double, to: Double,
                   minimum: Double) async throws -> [AssemblyInterference.Sample] {
            try await AssemblyInterference.checkMotion(from: from, to: to, moving: [moving.id],
                sampling: .linear, gapRule: .init(minimum: minimum, bodyID: nil), using: service) { x in
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: 0, axis: axis.direction), translation: x * axis.direction)
                return ([try await pose.placed(moving, using: service), fixed],
                        .init(axis: axis, placements: [moving.id: pose], translating: [], axialPosition: x))
            }
        }
        let clear = try await slide(pin, corner, from: 0, to: 100, minimum: 0.1)
        XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
        XCTAssertTrue(clear.contains { abs($0.value - closest) < 1e-10 })
        let tight = try await slide(corner, pin, from: -100, to: 0, minimum: 0.101)
        XCTAssertEqual(AssemblyInterference.travelCoverage(tight), .belowMinimum)
        XCTAssertTrue(tight.contains { abs($0.value + closest) < 1e-10 && !$0.report.shortfalls.isEmpty })
        let ring = try await body(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 8.1)),
                                                       SketchEntity(.circle(center: .zero, radius: 8))]))
        let crossed = try await slide(pin, ring, from: 0, to: 200, minimum: 0)
        XCTAssertEqual(AssemblyInterference.travelCoverage(crossed), .observedOverlap)
        // Either cap boundary gives the same minimum distance of zero.
        XCTAssertTrue(crossed.contains {
            min(abs($0.value - 8), abs($0.value - 8.1)) < 1e-10 && !$0.report.overlaps.isEmpty
        }, String(describing: crossed.map { $0.value }))
        // Both caps are annuli. The closest center position is empty,
        // and the travelling sleeve crosses the 0.1 mm wall in one step.
        let sleeve = try await body(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 0.25)),
                                                         SketchEntity(.circle(center: .zero, radius: 0.15))]))
        for (a, b) in [(0.0, 200.0), (200.0, 0.0)] {
            let sweep = try await slide(ring, sleeve, from: a, to: b, minimum: 0)
            XCTAssertEqual(AssemblyInterference.travelCoverage(sweep), .observedOverlap)
            XCTAssertTrue(sweep.contains { abs($0.value - 8.05) < 1e-9 && !$0.report.overlaps.isEmpty })
        }
        let nested = try await slide(sleeve, ring, from: -7.65, to: 7.65, minimum: 0.1)
        XCTAssertEqual(AssemblyInterference.travelCoverage(nested), .clear)
        let offAxis = Point2(closest + 8.45, -closest + 8.45) / sqrt(2.0)
        let probe = try await body(SketchDraft(entities: [SketchEntity(.circle(center: offAxis, radius: 0.25)),
                                                        SketchEntity(.circle(center: offAxis, radius: 0.15))]))
        let outside = try await slide(ring, probe, from: 100, to: 0, minimum: 0.101)
        XCTAssertTrue(outside.contains { abs($0.value - closest) < 1e-9 && !$0.report.shortfalls.isEmpty })
        let tilted = try await service.pinSlideStation(sleeve.scene.solid, past: ring.scene.solid, travel: SIMD3(80, 0, 0.1))
        XCTAssertEqual(try XCTUnwrap(tilted), 8.05 / 80, accuracy: 1e-10)
        let skew = try await service.pinSlideStation(pin.scene.solid, past: ring.scene.solid, travel: SIMD3(80, 0, 0.1))
        XCTAssertEqual(try XCTUnwrap(skew), 8.05 / 80, accuracy: 1e-10)
        let unsupported = try await service.pinSlideStation(pin.scene.solid, past: corner.scene.solid, travel: SIMD3(80, 0, 0.1))
        XCTAssertNil(unsupported)
    }

    func testDiagonalRoundSlideFindsBothInnerAndOuterRimMinima() async throws {
        let service = geometry
        func cylinder(_ point: Point2, _ radii: [Double], top: Double) async throws -> EvaluatedBody {
            let profile = SketchDraft(entities: radii.map { SketchEntity(.circle(center: point, radius: $0)) })
            let stock = try await service.extrude(profile, frame: SketchFrame(.xy), start: top - 2, distance: 2)
            let scene = try await service.scene(for: XCTUnwrap(stock.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }
        let sleeve = try await cylinder(.zero, [1, 0.5], top: 2)
        let boss = try await cylinder(Point2(12, 3), [2], top: 6.4)
        let ring = try await cylinder(Point2(0, 3), [10, 8], top: 2.4)
        let axis = AssemblyAxis(origin: .zero, direction: simd_normalize(SIMD3(1, 0, 1)))
        let travel = 10 * sqrt(2.0)
        // At each closest approach the centers are 5 mm apart in plan
        // (3-4-5 triangle). The 2 mm radial gap balances 1.6 mm axially.
        let limit = hypot(2.0, 1.6)
        for (fixed, x) in [(boss, 8.0), (ring, 4.0)] {
            func check(_ from: Double, _ to: Double, minimum: Double) async throws -> [AssemblyInterference.Sample] {
                try await AssemblyInterference.checkMotion(from: from, to: to, moving: [sleeve.id],
                    sampling: .linear, gapRule: .init(minimum: minimum, bodyID: nil), using: service) { value in
                    let pose = AssemblyRigidPose(rotation: simd_quatd(angle: 0, axis: axis.direction),
                                                 translation: value * axis.direction)
                    return ([try await pose.placed(sleeve, using: service), fixed],
                            .init(axis: axis, placements: [sleeve.id: pose], translating: [], axialPosition: value))
                }
            }
            for (a, b) in [(0.0, travel), (travel, 0.0)] {
                let clear = try await check(a, b, minimum: limit)
                XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
                let tight = try await check(a, b, minimum: limit + 0.001)
                XCTAssertEqual(AssemblyInterference.travelCoverage(tight), .belowMinimum)
                XCTAssertTrue(tight.contains { abs($0.value - x * sqrt(2.0)) < 1e-8 && !$0.report.shortfalls.isEmpty })
            }
        }
    }

    func testOrbitingPinChecksClosestApproachBetweenStationsInEitherDirection() async throws {
        let service = geometry, axis = AssemblyAxis(origin: SIMD3(24, -16, 0), direction: SIMD3(0, 0, 1))
        let closest = 7.37 * Double.pi / 180
        func pin(_ radius: Double, _ angle: Double) async throws -> EvaluatedBody {
            let point = Point2(24 + radius * cos(angle), -16 + radius * sin(angle))
            let extrusion = try await service.extrude(.circleDraft(point, radius: 0.25), frame: SketchFrame(.xy), distance: 2)
            let scene = try await service.scene(for: XCTUnwrap(extrusion.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }
        let moving = try await pin(90, 0), stop = try await pin(90.6, closest)
        let obstruction = try await pin(90.2, closest)
        func travel(_ start: Double, _ end: Double, _ fixed: EvaluatedBody, _ gap: Double) async throws -> [AssemblyInterference.Sample] {
            try await AssemblyInterference.checkMotion(from: start, to: end, moving: [moving.id],
                sampling: .angular, gapRule: .init(minimum: gap, bodyID: nil), using: service) { angle in
                let spin = simd_quatd(angle: angle, axis: axis.direction)
                let pose = AssemblyRigidPose(rotation: spin, translation: axis.origin - spin.act(axis.origin))
                return ([try await pose.placed(moving, using: service), fixed],
                        .init(axis: axis, placements: [moving.id: pose], translating: [], axialPosition: 0))
            }
        }
        for (a, b) in [(0.0, 2 * Double.pi), (2 * Double.pi, 0.0)] {
            let clear = try await travel(a, b, stop, 0.099)
            XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
            XCTAssertTrue(clear.contains { abs($0.value - closest) < 1e-10 })
            let tight = try await travel(a, b, stop, 0.101)
            XCTAssertEqual(AssemblyInterference.travelCoverage(tight), .belowMinimum)
            let hit = try await travel(a, b, obstruction, 0)
            XCTAssertEqual(AssemblyInterference.travelCoverage(hit), .observedOverlap)
            XCTAssertTrue(hit.contains { abs($0.value - closest) < 1e-10 && !$0.report.overlaps.isEmpty })
        }
        let away = try await travel(0, -Double.pi, obstruction, 0)
        XCTAssertEqual(AssemblyInterference.travelCoverage(away), .clear)
    }

    func testOrbitingPinFindsFlatWallCornerAndThinRibBetweenPoses() async throws {
        let service = geometry, axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
        let critical = 7.37 * Double.pi / 180
        func body(_ profile: SketchDraft, turned: Double = 0) async throws -> EvaluatedBody {
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 2)
            let scene = try await service.scene(for: XCTUnwrap(solids.first?.solid))
            let part = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
            let pose = AssemblyRigidPose(rotation: simd_quatd(angle: turned, axis: axis.direction), translation: .zero)
            return try await pose.placed(part, using: service)
        }
        let pin = try await body(.circleDraft(Point2(90, 0), radius: 0.25))
        let flat = try await body(.rectangle(Point2(90.35, -4), Point2(95, 4)), turned: critical)
        let point = 90.35 * Point2(cos(critical), sin(critical))
        let corner = try await body(.rectangle(point, point + Point2(6, 8)))
        let rib = try await body(.rectangle(Point2(89, -0.05), Point2(91, 0.05)), turned: critical)
        var profile = SketchDraft()
        // Only the interior of the lower-left fillet attains the minimum.
        let center = 92.35 * Point2(cos(critical), sin(critical))
        _ = try profile.positionedRoundedRectangle(lowerLeft: center - Point2(2, 2), width: 7, height: 6, radius: 2)
        let fillet = try await body(profile)
        func travel(_ moving: EvaluatedBody, _ fixed: EvaluatedBody, _ gap: Double,
                    _ end: Double) async throws -> [AssemblyInterference.Sample] {
            try await AssemblyInterference.checkMotion(from: 0, to: end, moving: [moving.id],
                sampling: .angular, gapRule: .init(minimum: gap, bodyID: nil), using: service) { angle in
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: angle, axis: axis.direction), translation: .zero)
                return ([try await pose.placed(moving, using: service), fixed],
                        .init(axis: axis, placements: [moving.id: pose], translating: [], axialPosition: 0))
            }
        }
        for stop in [flat, corner, fillet] {
            let clear = try await travel(pin, stop, 0.099, .pi)
            XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
            XCTAssertTrue(clear.contains { abs($0.value - critical) < 1e-10 })
            let short = try await travel(stop, pin, 0.101, -.pi)
            XCTAssertEqual(AssemblyInterference.travelCoverage(short), .belowMinimum)
            XCTAssertTrue(short.contains { abs($0.value + critical) < 1e-10 && !$0.report.shortfalls.isEmpty })
        }
        let crossed = try await travel(pin, rib, 0, .pi)
        XCTAssertEqual(AssemblyInterference.travelCoverage(crossed), .observedOverlap)
        XCTAssertTrue(crossed.contains { abs(abs($0.value - critical) - asin(0.05 / 90)) < 1e-10 && !$0.report.overlaps.isEmpty })
        let away = try await travel(pin, rib, 0, -.pi)
        XCTAssertEqual(AssemblyInterference.travelCoverage(away), .clear)
    }

    func testPinInsideOffsetRaceProbesFarAlignmentAndCrossingOfThinWall() async throws {
        let service = geometry, axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
        let critical = 7.37 * Double.pi / 180, unit = Point2(cos(critical), sin(critical))
        func body(_ center: Point2, _ radius: Double, _ bore: Double = 0, _ shift: Double = 0) async throws -> EvaluatedBody {
            var curves = [SketchEntity(.circle(center: center, radius: radius))]
            if bore > 0 { curves.append(SketchEntity(.circle(center: center + Point2(shift, 0), radius: bore))) }
            let stock = try await service.extrude(SketchDraft(entities: curves), frame: SketchFrame(.xy), distance: 2)
            let scene = try await service.scene(for: XCTUnwrap(stock.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }
        let pin = try await body(Point2(90, 0), 0.25), race = try await body(-4 * unit, 96, 94.35)
        let wall = try await body(90 * unit, 2.05, 1.95), thinEccentric = try await body(90 * unit, 2.05, 1.95, 0.02)
        let eccentric = try await body(-4 * unit, 96, 94.35, 0.01)
        let station = try await service.pinOrbitStation(pin.scene.solid, past: eccentric.scene.solid, about: axis, radians: .pi)
        let centerAngle = atan2(4 * sin(critical), 4 * cos(critical) - 0.01)
        XCTAssertEqual(try XCTUnwrap(station) * .pi, centerAngle, accuracy: 1e-10)
        func travel(_ start: Double, _ end: Double, _ fixed: EvaluatedBody, _ gap: Double) async throws -> [AssemblyInterference.Sample] {
            try await AssemblyInterference.checkMotion(from: start, to: end, moving: [pin.id],
                sampling: .angular, gapRule: .init(minimum: gap, bodyID: nil), using: service) { angle in
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: angle, axis: axis.direction), translation: .zero)
                return ([try await pose.placed(pin, using: service), fixed],
                        .init(axis: axis, placements: [pin.id: pose], translating: [], axialPosition: 0))
            }
        }
        for (start, end) in [(0.0, 2 * Double.pi), (2 * Double.pi, 0.0)] {
            let clear = try await travel(start, end, race, 0.099)
            XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear)
            XCTAssertTrue(clear.contains { abs($0.value - critical) < 1e-10 })
            let tight = try await travel(start, end, race, 0.101)
            XCTAssertEqual(AssemblyInterference.travelCoverage(tight), .belowMinimum)
            let hit = try await travel(start, end, wall, 0)
            XCTAssertEqual(AssemblyInterference.travelCoverage(hit), .observedOverlap)
            // At center alignment the pin is clear inside the bore.
            // A crossing of the eccentric wall must still be detected.
            let edge = try await travel(start, end, thinEccentric, 0)
            XCTAssertEqual(AssemblyInterference.travelCoverage(edge), .observedOverlap)
            let crossing = 2 * asin(1.0 / 90)
            XCTAssertTrue(hit.contains { abs(abs($0.value - critical) - crossing) < 1e-9 && !$0.report.overlaps.isEmpty })
        }
    }

}

final class AssemblyMotionPartBTests: XCTestCase {
    @MainActor func testHingeProvesAGapToAConcentricRaceButRejectsAnOffsetAxis() async throws {
        let service = geometry
        let (history, arm, _) = try await makeStockHistory(size: Point2(16, 12), origin: Point2(-8, -6),
                                                          thickness: 2, geometry: service)
        let rings = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 10.2)),
                                           SketchEntity(.circle(center: .zero, radius: 14))])
        let profile = try await add(Feature.sketch(rings), to: history)
        let turned = try await add(Feature.extrude(profile.id, distance: 3), to: history)
        let race = try bodyFor(turned.id, in: history), axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
        let offCenter = AssemblyAxis(origin: SIMD3(0.001, 0, 0), direction: axis.direction)
        let eccentric = try await service.isRotationInvariant(race.scene.solid, about: offCenter)
        let rectangular = try await service.isRotationInvariant(arm.scene.solid, about: axis)
        XCTAssertFalse(eccentric); XCTAssertFalse(rectangular)
        func motorScan(_ moving: EvaluatedBody, _ pivot: SIMD3<Double>) async throws -> DriveClearanceScan {
            let motor = MotorDrive(rpm: 20, turns: 32, stages: [
                .init(body: moving.id, kind: .motor, axis: .z, pivot: pivot)
            ])
            let drive = try motor.resolve(in: history.current)
            return try await DriveClearanceScan.run(motor: drive, first: arm, second: race,
                start: 0, end: 1, minimum: 0.19, maximum: 0.21, count: 9, adaptive: true,
                geometry: service, validate: {})
        }
        // Either member can turn. A concentric ring gives a constant gap to
        // the rectangular arm even when the arm itself has no axial symmetry.
        for moving in [arm, race] {
            let gap = try await motorScan(moving, .zero)
            XCTAssertEqual(gap.status, "clear"); XCTAssertEqual(gap.samples.count, 2)
            XCTAssertEqual(gap.symmetry?.body, race.id)
        }
        let small = try await motorScan(race, SIMD3(0.002, 0, 0))
        XCTAssertEqual(small.status, "clear")
        XCTAssertEqual(try XCTUnwrap(small.eccentricity).radius, 0.002, accuracy: 1e-8)
        XCTAssertEqual(small.samples.count, 3)
        // All nine dyadic samples would coincide after 32 turns. Measure the
        // first half-turn and keep both resulting intervals in the report.
        let runout = try await motorScan(race, SIMD3(0.05, 0, 0))
        XCTAssertNil(runout.symmetry); XCTAssertEqual(runout.status, "violation")
        XCTAssertLessThan(runout.low.gap.distance, 0.19); XCTAssertEqual(runout.low.degrees, 180, accuracy: 1e-8)
        XCTAssertEqual(runout.intervals.map(\.range.lowerBound), [0, 1.0 / 64])
        XCTAssertEqual(runout.intervals.map(\.range.upperBound), [1.0 / 64, 1])
        // A corner of the rectangular arm stays at radius 10 throughout the turn.
        for moving in [arm, race] {
            let fixed = moving.id == arm.id ? race : arm
            let samples = try await AssemblyInterference.checkMotion(from: 0, to: 2 * .pi, moving: [moving.id],
                sampling: .angular, gapRule: .init(minimum: 0.19, bodyID: nil), using: service) { angle in
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: angle, axis: axis.direction), translation: .zero)
                return ([try await pose.placed(moving, using: service), fixed],
                        .init(axis: axis, placements: [moving.id: pose], translating: [], axialPosition: 0))
            }
            XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .clear)
            XCTAssertTrue(samples.dropLast().allSatisfy { $0.toNext == .clear })
        }
    }

    func testPerforatedBezelClearsPerforatedRotorWithoutAssumingSymmetry() async throws {
        let service = geometry, axis = AssemblyAxis(origin: SIMD3(25, -10, 0), direction: SIMD3(0, 0, 1))
        let center = Point2(25, -10)
        func body(_ rings: [(Point2, Double)]) async throws -> EvaluatedBody {
            let profile = SketchDraft(entities: rings.map { SketchEntity(.circle(center: $0.0, radius: $0.1)) })
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 5)
            let scene = try await service.scene(for: XCTUnwrap(solids.first?.solid))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        }
        let rotor = try await body([(center, 30), (center + Point2(22, 0), 5)])
        let ring = try await body([(center, 40), (center, 30.25), (center + Point2(35, 0), 3)])
        let offset = try await body([(center, 40), (center + Point2(0.5, 0), 30.25)])
        let inside = try await service.hingeRadii(rotor.scene.solid, about: axis)
        let outside = try await service.hingeRadii(ring.scene.solid, about: axis)
        XCTAssertEqual(try XCTUnwrap(inside).lowerBound, 0)
        XCTAssertEqual(try XCTUnwrap(inside).upperBound, 30, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(outside).lowerBound, 30.25, accuracy: 1e-6)
        let eccentric = try await service.hingeRadii(offset.scene.solid, about: axis)
        XCTAssertEqual(try XCTUnwrap(eccentric).lowerBound, 29.75, accuracy: 1e-6)
        // Clear concentric rings fill an entire candidate batch. The eccentric
        // ring after them must still consume a probe and report the collision.
        let clearRings = (0...AssemblyInterference.maximumPairProbes).map { _ in
            AssemblyInterference.ProbeBody(id: CADID(), solid: ring.scene.solid, properties: ring.scene.properties)
        }
        let fit = try await AssemblyInterference.check(
            solids: [.init(rotor)] + clearRings + [.init(offset)], moving: [rotor.id],
            gapRule: .init(minimum: 0, bodyID: nil), using: service)
        XCTAssertTrue(fit.isComplete)
        XCTAssertEqual(fit.collidingBodyIDs, [rotor.id, offset.id])
        func travel(_ moving: EvaluatedBody, _ fixed: EvaluatedBody, _ gap: Double) async throws -> [AssemblyInterference.Sample] {
            try await AssemblyInterference.checkMotion(from: 0, to: 2 * .pi, moving: [moving.id],
                sampling: .angular, gapRule: .init(minimum: gap, bodyID: nil), using: service) { angle in
                let spin = simd_quatd(angle: angle, axis: axis.direction)
                let pose = AssemblyRigidPose(rotation: spin, translation: axis.origin - spin.act(axis.origin))
                return ([try await pose.placed(moving, using: service), fixed],
                        .init(axis: axis, placements: [moving.id: pose], translating: [], axialPosition: 0))
            }
        }
        for (moving, fixed) in [(rotor, ring), (ring, rotor)] {
            let clear = try await travel(moving, fixed, 0.249)
            XCTAssertEqual(AssemblyInterference.travelCoverage(clear), .clear); XCTAssertEqual(clear.count, 17)
        }
        let short = try await travel(rotor, ring, 0.251)
        XCTAssertEqual(AssemblyInterference.travelCoverage(short), .belowMinimum)
        let hit = try await travel(rotor, offset, 0)
        XCTAssertEqual(AssemblyInterference.travelCoverage(hit), .observedOverlap)
    }

    func testTiltedBearingFacesAllowSpinButStillEnforceRunningGap() async throws {
        let service = geometry, profile = try SketchDraft.rectangle(Point2(-4, -3), Point2(4, 3))
        let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 2)
        let scene = try await service.scene(for: XCTUnwrap(solids.first?.solid))
        let base = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        let shoe = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: scene)
        let tilt = simd_quatd(angle: 0.7, axis: SIMD3(1, 0, 0))
        let axis = AssemblyAxis(origin: .zero, direction: tilt.act(SIMD3(0, 0, 1)))
        let fixed = try await AssemblyRigidPose(rotation: tilt, translation: .zero).placed(base, using: service)
        // The tilted world boxes overlap even with a physical gap between the caps.
        func spin(_ separation: Double, minimum: Double) async throws -> AssemblyInterference.Coverage? {
            let samples = try await AssemblyInterference.checkMotion(from: 0, to: -.pi / 2, moving: [shoe.id],
                sampling: .angular, gapRule: .init(minimum: minimum, bodyID: nil), using: service) { angle in
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: angle, axis: axis.direction) * tilt,
                                             translation: (2 + separation) * axis.direction)
                return ([fixed, try await pose.placed(shoe, using: service)],
                        .init(axis: axis, placements: [shoe.id: pose], translating: [], axialPosition: 0))
            }
            return AssemblyInterference.travelCoverage(samples)
        }
        let flush = try await spin(0, minimum: 0), rubbing = try await spin(0, minimum: 0.01)
        let running = try await spin(0.05, minimum: 0.05), cutting = try await spin(-0.01, minimum: 0)
        XCTAssertEqual(flush, .clear); XCTAssertEqual(rubbing, .belowMinimum)
        XCTAssertEqual(running, .clear); XCTAssertEqual(cutting, .observedOverlap)
    }

    @MainActor func testAdaptiveHingeSubdividesToFindAStopBetweenItsInitialAngles() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(2, 2), origin: Point2(-1, -1),
                                                            thickness: 2, direction: .reverse, geometry: service)
        let (_, armFeature) = try await makeStock(in: history, size: Point2(40, 0.12), origin: Point2(60, 0), thickness: 1)
        let arm = try bodyFor(armFeature.id, in: history)
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let child = try await anchor(arm, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Sweep", kind: .hinge, parent: parent, child: child, maximum: .pi / 2)
        // The original 9 stations are multiples of π/16. Place a small obstacle
        // halfway through the first interval, away from both endpoint poses.
        let halfway = try await AssemblyJoint.solve([joint.withPosition(.pi / 32)], in: history.current, using: service)
        let hit = try XCTUnwrap(halfway.placements[arm.id]).point(SIMD3(98, 0.06, 0.5))
        let (_, postFeature) = try await makeStock(in: history, size: Point2(0.1, 0.1),
                                                   origin: Point2(hit.x - 0.05, hit.y - 0.05), thickness: 1)
        let post = try bodyFor(postFeature.id, in: history)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let proposal = AssemblyConfiguration(joints: [try joint.withPosition(.pi / 2)], drives: [])
        let samples = try await document.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: true)
        XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .observedOverlap)
        let collided = try XCTUnwrap(samples.first { $0.value == Double.pi / 32 })
        XCTAssertEqual(collided.report.collidingBodyIDs, [arm.id, post.id])
        XCTAssertTrue(samples.suffix(2).first?.toNext == .clear)
    }

    @MainActor func testDiagonalSliderChecksTheWholeStrokeAgainstAnObliqueRail() async throws {
        let service = geometry
        let (history, shoe, _) = try await makeStockHistory(size: Point2(4, 4), origin: Point2(-2, -2),
                                                            thickness: 3, geometry: service)
        let swept = try await service.sliderEnvelope(of: shoe.scene.solid, travel: SIMD3(60, 60, 0))
        let properties = try await service.properties(of: XCTUnwrap(swept))
        XCTAssertEqual(properties.volume, (16 + 480) * 3, accuracy: 1e-6)
        let skew = try await service.sliderEnvelope(of: shoe.scene.solid, travel: SIMD3(60, 60, 1))
        let diagonal = try await service.properties(of: XCTUnwrap(skew))
        XCTAssertEqual(diagonal.volume, 1488 + 16, accuracy: 1e-6)

        let offset = 2 * sqrt(2.0) + 0.1
        // The short diagonal rail creates intermediate bounding-box windows.
        // Its exact swept separation should avoid solving those extra poses.
        let (_, railFeature) = try await makeStock(in: history, size: Point2(40, 6), origin: Point2(33, offset), thickness: 3)
        let rail = try bodyFor(railFeature.id, in: history)
        let turn = AssemblyRigidPose(rotation: simd_quatd(angle: .pi / 4, axis: SIMD3(0, 0, 1)), translation: .zero)
        let guide = try await turn.placed(rail, using: service)
        for (start, end) in [(0.0, 100.0), (100.0, 0.0)] {
            let samples = try await AssemblyInterference.checkMotion(from: start, to: end, moving: [shoe.id],
                sampling: .linear, gapRule: .init(minimum: 0.1, bodyID: nil), using: service) { position in
                let axis = AssemblyAxis(origin: .zero, direction: simd_normalize(SIMD3(1, 1, 0)))
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: 0, axis: axis.direction),
                                             translation: position * axis.direction)
                return ([try await pose.placed(shoe, using: service), guide],
                        .init(axis: axis, placements: [shoe.id: pose], translating: [], axialPosition: position))
            }
            XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .clear)
            XCTAssertEqual(samples.count, AssemblyInterference.travelSampleCount)
        }
        let notch = SketchDraft.polygon([Point2(0, 0), Point2(6, 0), Point2(6, 2), Point2(3, 2), Point2(3, 4), Point2(0, 4)])
        let sketch = try await add(Feature.sketch(notch), to: history)
        let block = try await add(Feature.extrude(sketch.id, distance: 3), to: history)
        let elbow = try bodyFor(block.id, in: history)
        let concave = try await service.sliderEnvelope(of: elbow.scene.solid, travel: SIMD3(60, 60, 0))
        XCTAssertNil(concave)
    }

    @MainActor func testTaperedShoeSweepsItsFullSilhouetteInEitherDirection() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let outline = try Feature.sketch(.rectangle(Point2(-10, -10), Point2(10, 10)))
        let block = Feature(.extrude(.init(distance: 10, draftAngle: atan(0.5))), inputs: [.profile(outline.id)])
        try await append([outline, block], to: history)
        let shoe = try firstBody(in: history)
        let volume = shoe.scene.properties.volume
        // A 20 to 10 mm square frustum projects to a 150 mm² trapezoid
        // along X and a 400 mm² square along Z.
        for sign in [-1.0, 1.0] {
            for (axis, area) in [(SIMD3<Double>(1, 0, 0), 150.0), (SIMD3<Double>(0, 0, 1), 400.0)] {
                let travel = axis * (sign * 30)
                let sweep = try await service.sliderEnvelope(of: shoe.scene.solid, travel: travel)
                let envelope = try XCTUnwrap(sweep), swept = try await service.properties(of: envelope)
                XCTAssertEqual(swept.volume, volume + area * 30, accuracy: 1e-5)
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: 0, axis: axis), translation: travel * 0.37)
                let moving = try await pose.placed(shoe, using: service)
                let inside = try await service.overlapVolume(between: moving.scene.solid, and: envelope)
                XCTAssertEqual(inside, volume, accuracy: 1e-5)
            }
        }
    }

    @MainActor func testTransverseSleevePreservesOnlyTheBoreSharedThroughoutTheStroke() async throws {
        let service = geometry, frame = SketchFrame(.xy)
        let ring = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 5)),
                                          SketchEntity(.circle(center: .zero, radius: 8))])
        let tools = try await service.extrude(ring, frame: frame, start: 0, distance: 4)
        let sleeve = try XCTUnwrap(tools.first?.solid)
        let studs = try await service.extrude(.circleDraft(Point2(3, 0), radius: 1.9), frame: frame, start: 0, distance: 4)
        let stud = try XCTUnwrap(studs.first?.solid)
        for stroke in [6.0, 10, 14] {
            let travel = SIMD3(stroke, 0, 0), swept = try await service.sliderEnvelope(of: sleeve, travel: travel)
            let envelope = try XCTUnwrap(swept)
            let properties = try await service.properties(of: envelope)
            // At 6 mm the intersection of the two bore disks consists
            // of two circular segments with a common 8 mm chord.
            let empty = stroke == 6 ? 50 * acos(0.6) - 24 : 0
            XCTAssertEqual(properties.volume, 4 * (64 * .pi + 16 * stroke - empty), accuracy: 1e-5)
            let relation = try await service.stlShellRelation(between: envelope, and: stud)
            if stroke == 6 {
                XCTAssertEqual(relation.distance, 0.1, accuracy: 1e-6); XCTAssertEqual(relation.overlap, 0)
            } else {
                XCTAssertGreaterThan(relation.overlap, 0)
            }
        }
        let pinSweep = try await service.sliderEnvelope(of: stud, travel: SIMD3(-3, 4, 0))
        let solid = try await service.properties(of: XCTUnwrap(pinSweep))
        XCTAssertEqual(solid.volume, 4 * (.pi * 1.9 * 1.9 + 19), accuracy: 1e-5)
    }

    @MainActor func testLongSleeveSlideProvesTheRunningGapInBothDirections() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let pin = try await add(Feature.sketch(.circleDraft(radius: 4)), to: history)
        let shaft = try await add(Feature.extrude(pin.id, distance: 120), to: history)
        let rings = SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 4.1)),
                                           SketchEntity(.circle(center: .zero, radius: 8))])
        let profile = try await add(Feature.sketch(rings), to: history)
        let tube = try await add(Feature.extrude(profile.id, distance: 8), to: history)
        let rod = try bodyFor(shaft.id, in: history), sleeve = try bodyFor(tube.id, in: history)
        let offAxis = try await service.sliderEnvelope(of: sleeve.scene.solid, travel: SIMD3(1, 0, 90))
        XCTAssertNil(offAxis)
        for (start, end) in [(4.0, 104.0), (104.0, 4.0)] {
            let samples = try await AssemblyInterference.checkMotion(from: start, to: end, moving: [sleeve.id],
                sampling: .linear, gapRule: .init(minimum: 0.1, bodyID: nil), using: service) { z in
                let axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: 0, axis: axis.direction), translation: z * axis.direction)
                return ([try await pose.placed(sleeve, using: service), rod],
                        .init(axis: axis, placements: [sleeve.id: pose], translating: [], axialPosition: z))
            }
            XCTAssertEqual(AssemblyInterference.travelCoverage(samples), .clear)
            XCTAssertEqual(samples.count, AssemblyInterference.travelSampleCount)
        }
    }

    @MainActor func testAdaptiveTranslationProvesSeparationInsideOverlappingBoundsButFlagsPersistentContact() async throws {
        let service = geometry
        let (history, square, _) = try await makeStockHistory(size: Point2(2, 2), origin: Point2(-1, -1),
                                                              thickness: 1, geometry: service)
        for offset in [1.25, sqrt(0.5)] {
            let (_, postFeature) = try await makeStock(in: history, size: Point2(2, 2), origin: Point2(offset, offset), thickness: 2)
            let post = try bodyFor(postFeature.id, in: history)
            let samples = try await AssemblyInterference.checkMotion(from: 0, to: 0.4, moving: [square.id],
                                                                     sampling: .linear, using: service) { z in
                let axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
                let pose = AssemblyRigidPose(rotation: simd_quatd(angle: .pi / 4, axis: axis.direction),
                                             translation: SIMD3(0, 0, z))
                return ([try await pose.placed(square, using: service), post],
                        .init(axis: axis, placements: [square.id: pose], translating: [], axialPosition: z))
            }
            XCTAssertTrue(samples.allSatisfy { $0.report.isComplete && $0.report.overlaps.isEmpty })
            let expected: AssemblyInterference.Coverage = offset > 1 ? .clear : .unresolved
            XCTAssertEqual(AssemblyInterference.travelCoverage(samples), expected)
            XCTAssertTrue(samples.dropLast().allSatisfy { $0.toNext == expected })
        }
        // A solver that rotates a body on the translating branch of a screw
        // violates the motion model, even if every sampled pose is clear.
        let unexpected = try await AssemblyInterference.checkMotion(from: 0, to: 0.01, moving: [square.id],
                                                                    sampling: .angular, using: service) { angle in
            let axis = AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1))
            let pose = AssemblyRigidPose(rotation: simd_quatd(angle: angle, axis: axis.direction), translation: .zero)
            return ([try await pose.placed(square, using: service)],
                    .init(axis: axis, placements: [square.id: pose], translating: [square.id], axialPosition: angle))
        }
        XCTAssertEqual(AssemblyInterference.travelCoverage(unexpected), .unresolved)
    }

    @MainActor func testHingeKeepsParentClockingAndFixedGrandchildAndDetachesAtTheCurrentPose() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), origin: Point2(3, 8), thickness: 5,
                                                           direction: .reverse, geometry: service)
        let (_, armExtrusion) = try await makeStock(in: history, size: Point2(14, 3), origin: Point2(40, 2), thickness: 4)
        let arm = try bodyFor(armExtrusion.id, in: history)
        let (_, tipExtrusion) = try await makeStock(in: history, size: Point2(4, 2), origin: Point2(65, 0), thickness: 1)
        let tip = try bodyFor(tipExtrusion.id, in: history)
        let top = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let side = try await anchor(arm, normal: SIMD3(-1, 0, 0), service: service)
        let tipFoot = try await anchor(tip, normal: SIMD3(0, 0, -1), service: service)
        let armEnd = try await anchor(arm, normal: SIMD3(1, 0, 0), service: service)
        let hinge = try AssemblyJoint(name: "Swing", kind: .hinge, parent: top, child: side, maximum: .pi)
        let fixed = try AssemblyJoint(name: "Tool tip", kind: .fixed, parent: armEnd, child: tipFoot)
        try history.commit(await history.prepareAssemblyJoints([fixed, hinge]))
        let rest = history.current, rotation = simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))
        let shift = SIMD3<Double>(9, -4, 6)
        _ = try await add(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: shift)), inputs: [.target(base.version)], to: history)
        let reposed = history.current
        XCTAssertTrue(reposed.assembly.diagnostics.isEmpty)
        for body in [arm, tip] {
            let before = try XCTUnwrap(rest.assembly.placements[body.id])
            let after = try XCTUnwrap(reposed.assembly.placements[body.id])
            assertDistance(after.translation, rotation.act(before.translation) + shift, accuracy: 1e-7)
            assertDistance(after.rotation.act(SIMD3(1, 2, 3)), rotation.act(before.rotation.act(SIMD3(1, 2, 3))), accuracy: 1e-7)
        }

        try history.commit(await history.prepareAssemblyJoints([fixed, hinge.withPosition(.pi / 2)]))
        let beforeDetach = history.current, assemblyAxis = try XCTUnwrap(beforeDetach.assembly.axisByJoint[hinge.id])
        let swing = simd_quatd(angle: .pi / 2, axis: assemblyAxis.direction)
        let restArm = try XCTUnwrap(reposed.assembly.placements[arm.id])
        let turned = try XCTUnwrap(beforeDetach.assembly.placements[arm.id])
        assertDistance(turned.translation, assemblyAxis.origin + swing.act(restArm.translation - assemblyAxis.origin), accuracy: 1e-7)
        try history.commit(await history.prepareAssemblyDetach(hinge.id))
        let detached = try await roundTrip(history, named: "Detached arm.maccad")
        XCTAssertEqual(detached.package.manifest.assemblyJoints.map(\.id), [fixed.id])
        XCTAssertTrue(detached.assembly.diagnostics.isEmpty)
        for body in [arm, tip] {
            let expected = try XCTUnwrap(beforeDetach.assembledBodies.first { $0.id == body.id }).scene.properties
            let actual = try XCTUnwrap(detached.assembledBodies.first { $0.id == body.id }).scene.properties
            assertBounds(actual, min: expected.minimum, max: expected.maximum, accuracy: 1e-7)
        }
        history.undo()
        XCTAssertEqual(history.current.package.manifest.assemblyJoints.map(\.id), [fixed.id, hinge.id])
    }

    @MainActor func testAssemblyRejectsCyclesAndOpensWithRepairableLostFaces() async throws {
        let service = geometry
        let (history, base, baseExtrusion) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, geometry: service)
        let (_, childExtrusion) = try await makeStock(in: history, size: Point2(8, 4), origin: Point2(30, 0), thickness: 4)
        let child = try bodyFor(childExtrusion.id, in: history)
        let parentAnchor = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let childAnchor = try await anchor(child, normal: SIMD3(0, 0, -1), service: service)
        let joint = try AssemblyJoint(name: "Mate", kind: .fixed, parent: parentAnchor, child: childAnchor)
        let reversed = try AssemblyJoint(name: "Loop", kind: .fixed, parent: childAnchor, child: parentAnchor)
        XCTAssertThrowsError(try AssemblyJoint.validate([joint, reversed]))
        XCTAssertThrowsError(try AssemblyJoint.validate([joint, joint]))
        let baseline = history.current.package.manifest
        let oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(baseline)) as? [String: Any])
        XCTAssertNil(oldWire["assemblyJoints"])
        try history.commit(await history.prepareAssemblyJoints([joint]))
        try await edit(history, deletingOrSuppressing: baseExtrusion.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == baseExtrusion.id })
            package.manifest.features[index].enabled = false
        }
        let reopened = try await roundTrip(history, named: "Repairable joint.maccad")
        XCTAssertNotNil(reopened.assembly.diagnostics[joint.id]); XCTAssertTrue(reopened.assembly.placements.isEmpty)
        XCTAssertEqual(reopened.package.manifest.assemblyJoints, [joint])
        let survivor = try XCTUnwrap(reopened.assembledBody(child.version))
        assertDistance(survivor.scene.properties.minimum, child.scene.properties.minimum, accuracy: 1e-7)
        try history.commit(await history.prepareAssemblyJoints([]))
        XCTAssertTrue(history.current.assembly.diagnostics.isEmpty)
    }
}

private extension XCTestCase {
    @MainActor func anchor(_ body: EvaluatedBody, normal: SIMD3<Double>, service: GeometryService) async throws -> AssemblyJoint.Anchor {
        let key = try await body.planarFace(normal: normal, geometry: service)
        return try await AssemblyJoint.Anchor(bodyID: body.id, faceKey: key).capturingClocking(for: body, using: service)
    }
}

extension AssemblyMotionPartBTests {
    @MainActor func testPlaneConstraintsPreserveFreeCoordinatesAndFollowThickness() async throws {
        let service = geometry
        let (history, base, extrude) = try await makeStockHistory(size: Point2(30, 20), thickness: 6, geometry: service)
        let (_, cap) = try await makeStock(in: history, size: Point2(4, 3), origin: Point2(11, 2), thickness: 1)
        let tab = try bodyFor(cap.id, in: history)
        let a = try await anchor(base, normal: SIMD3(0, 0, 1), service: service)
        let b = try await anchor(tab, normal: SIMD3(0, 0, -1), service: service)
        for (kind, gap, z, freedoms) in [(AssemblyJoint.Kind.parallel, 0.0, 0.0, 4),
                                         (.coincident, 0, 6, 3), (.distance, 2.5, 8.5, 3)] {
            let joint = try AssemblyJoint(name: "Standoff", kind: kind, parent: a, child: b, position: gap, maximum: gap)
            try history.commit(await history.prepareAssemblyJoints([joint]))
            let placed = try XCTUnwrap(history.current.assembledBody(tab.version))
            assertBounds(placed.scene.properties, min: SIMD3(11, 2, z), max: SIMD3(15, 5, z + 1), accuracy: 1e-6)
            XCTAssertEqual(kind.freedoms.count, freedoms)
        }
        try await editFeature(extrude.id, in: history) { $0.parameters = .extrude(.init(distance: 9)) }
        let reopened = try await roundTrip(history, named: "Standoff.maccad")
        let placed = try XCTUnwrap(reopened.assembledBody(tab.version))
        XCTAssertEqual(placed.scene.properties.minimum.z, 11.5, accuracy: 1e-6)
    }

    @MainActor func testExternalTangentAndConcentricKeepAxialSlide() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func wheel(_ center: Double, _ radii: [Double], _ z: Double) async throws -> EvaluatedBody {
            let draft = SketchDraft(entities: radii.map { SketchEntity(.circle(center: Point2(center, 0), radius: $0)) })
            let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: z)),
                                       inputs: [.datum(.xy)], to: history)
            let feature = try await add(Feature.extrude(sketch.id, distance: 12), to: history)
            return try bodyFor(feature.id, in: history)
        }
        let bearing = try await wheel(0, [8, 3.2], 0), shaft = try await wheel(25, [3], 2)
        let choices = try await AssemblyJoint.suggestions(parent: bearing.id, child: shaft.id, in: history.current, using: service)
        for (kind, x) in [(AssemblyJoint.Kind.tangent, 11.0), (.concentric, 0)] {
            let match = try XCTUnwrap(choices.first { $0.kind == (kind == .tangent ? .tangent : .hinge) })
            let joint = try AssemblyJoint(name: "Follower", kind: kind, parent: match.parent, child: match.child)
            try history.commit(await history.prepareAssemblyJoints([joint]))
            let placed = try XCTUnwrap(history.current.assembledBody(shaft.version))
            assertBounds(placed.scene.properties, min: SIMD3(x - 3, -3, 2), max: SIMD3(x + 3, 3, 14), accuracy: 1e-6)
        }
    }

    @MainActor func testGearMeshTracksToothCountAndPhaseAndRejectsMismatchedModules() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func gear(_ count: Int, _ module: Double = 2) throws -> Feature.Parameters {
            .spurGear(try .init(teeth: count, module: module, faceWidth: 6, boreDiameter: 8, toothThinning: 0.1, phase: 0.13))
        }
        let input = try await add(gear(20), inputs: [], to: history)
        let output = try await add(gear(30), inputs: [], to: history)
        let a = try bodyFor(input.id, in: history), b = try bodyFor(output.id, in: history)
        let candidates = try await AssemblyJoint.suggestions(parent: a.id, child: b.id, in: history.current, using: service)
        let mesh = try XCTUnwrap(candidates.first)
        XCTAssertEqual(mesh.kind, .gearMesh)
        let joint = try AssemblyJoint(name: "Mesh", kind: .gearMesh, parent: mesh.parent, child: mesh.child)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        for count in [30, 34] {
            if count == 34 { try await editFeature(output.id, in: history) { $0.parameters = try gear(count) } }
            let pose = try XCTUnwrap(history.current.assembly.placements[b.id])
            XCTAssertEqual(pose.translation.x, Double(20 + count), accuracy: 1e-6)
            let placed = try XCTUnwrap(history.current.assembledBody(b.version))
            let overlap = try await service.overlapVolume(between: a.scene.solid, and: placed.scene.solid)
            XCTAssertEqual(overlap, 0, accuracy: 1e-6)
        }
        try await editFeature(output.id, in: history) { $0.parameters = try gear(34, 1.5) }
        XCTAssertTrue(history.current.assembly.diagnostics[joint.id]?.contains("modules") == true)
    }

    @MainActor func testFastenerSuggestionKeepsUndersideOnSeatWhenLengthChanges() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let disk = SketchDraft(entities: [SketchEntity(.circle(center: Point2(20, 0), radius: 10)),
                                          SketchEntity(.circle(center: Point2(20, 0), radius: 2.25))])
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: disk)), inputs: [.datum(.xy)], to: history)
        let plate = try await add(Feature.extrude(sketch.id, distance: 5), to: history)
        let bolt = try await add(.socketHeadFastener(.init(size: .m4, length: 10)), inputs: [], to: history)
        let a = try bodyFor(plate.id, in: history), b = try bodyFor(bolt.id, in: history)
        let candidates = try await AssemblyJoint.suggestions(parent: a.id, child: b.id, in: history.current, using: service)
        let match = try XCTUnwrap(candidates.first { $0.kind == .fastener })
        let joint = try AssemblyJoint(name: "Socket screw", kind: .fastener, parent: match.parent, child: match.child)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let second = try await add(.socketHeadFastener(.init(size: .m4, length: 10)), inputs: [], to: history)
        let extra = try bodyFor(second.id, in: history)
        do {
            _ = try await AssemblyJoint.suggestions(parent: a.id, child: extra.id, in: history.current, using: service)
            XCTFail("An occupied seat should be excluded")
        } catch { XCTAssertTrue(error.localizedDescription.contains("open seat")) }
        let other = try AssemblyJoint.Anchor(bodyID: extra.id, faceKey: match.child.faceKey, rim: match.child.rim)
        let collision = try AssemblyJoint(name: "Duplicate", kind: .fastener, parent: match.parent, child: other)
        XCTAssertThrowsError(try AssemblyJoint.validate([joint, collision])) {
            XCTAssertTrue($0.localizedDescription.contains("same hole"))
        }
        for length in [10.0, 14] {
            if length == 14 {
                try await editFeature(bolt.id, in: history) { $0.parameters = .socketHeadFastener(try .init(size: .m4, length: length)) }
            }
            let placed = try XCTUnwrap(history.current.assembledBody(b.version))
            XCTAssertEqual(placed.scene.properties.minimum.z, 5 - length, accuracy: 1e-5)
            XCTAssertEqual(placed.scene.properties.maximum.z, 9, accuracy: 1e-5)
        }
    }
}

extension AssemblyMotionPartBTests {
    func testFourBarMechanismClosesThroughTwoPathsAndKeepsItsBranch() throws {
        typealias M = AssemblyMechanism
        let a = CADID(), b = CADID(), c = CADID(), cap = CADID()
        func hinge(_ from:CADID?,_ to:CADID?,_ point:M.Point) -> M.Constraint {
            .init(kind:.hinge,a:.init(body:from,point:point,axis:[0,0,1]),b:.init(body:to,point:point,axis:[0,0,1]))
        }
        let moving = M(groups:[.init(name:"Arm",bodies:[a]),.init(name:"Coupler",bodies:[b,cap]),
                               .init(name:"Follower",bodies:[c])],
                       constraints:[hinge(nil,a,.zero),hinge(a,b,[0,20,0]),hinge(b,c,[40,20,0]),hinge(c,nil,[40,0,0])])
        let solution = try moving.solve(drag:.init(body:a,point:[0,20,0],to:[12,16,0]))
        XCTAssertEqual(solution.degreesOfFreedom,1); XCTAssertEqual(solution.mobility,[1,1,1])
        XCTAssertLessThan(solution.maxResidual,1e-7)
        assertDistance(try XCTUnwrap(solution.dragPoint),[12,16,0],accuracy:1e-6)
        for id in [b,cap,c] {
            let pose = try XCTUnwrap(solution.placements[id])
            assertDistance(pose.point([40,20,0]),[52,16,0],accuracy:1e-6)
        }
        let resumed = try JSONDecoder().decode(M.self,from:JSONEncoder().encode(solution.mechanism))
        let next = try resumed.solve(drag:.init(body:b,point:[40,20,0],to:[56,12,0]))
        assertDistance(try XCTUnwrap(next.placements[a]).point([0,20,0]),[16,12,0],accuracy:1e-6)
        let beyond = try resumed.solve(drag:.init(body:a,point:[0,20,0],to:[12,16,55]))
        assertDistance(try XCTUnwrap(beyond.dragPoint),[12,16,0],accuracy:1e-6)
    }

    func testAssemblyMechanismDegreesConflictAndDrive() throws {
        typealias M = AssemblyMechanism
        let id = CADID(), base = M.Anchor(point:.zero,axis:[0,0,1])
        let local = M.Anchor(body:id,point:.zero,axis:[1,0,0])
        var model = M(groups:[.init(name:"Arm",bodies:[id])],constraints:[])
        for (kind,n) in [(M.Kind.spherical,3),(.universal,2),(.parallel,4),(.fixed,0),(.slider,1),(.hinge,1)] {
            model.constraints = [.init(kind:kind,a:base,b:local)]
            let result = try model.solve()
            XCTAssertEqual(result.degreesOfFreedom,n,"\(kind)"); XCTAssertEqual(result.mobility,[n],"\(kind)")
        }
        model.constraints = [.init(kind:.hinge,a:base,b:.init(body:id,point:.zero,axis:[0,0,1]))]
        let half = try model.solve(drag:.init(body:id,point:[20,0,0],to:[-20,0,0]))
        assertDistance(try XCTUnwrap(half.dragPoint),[-20,0,0],accuracy:1e-6)
        model.constraints = [.init(kind:.slider,a:base,b:local),.init(kind:.offset,a:base,b:local,value:-8)]
        model.constraints.append(model.constraints[1])
        let driven = try model.solve()
        XCTAssertEqual(driven.redundant,[3]); XCTAssertEqual(driven.degreesOfFreedom,0)
        assertDistance(try XCTUnwrap(driven.placements[id]).translation,[0,0,-8],accuracy:1e-7)
        model.constraints[2].value = 4
        XCTAssertThrowsError(try model.solve()) { error in
            XCTAssertTrue(error.localizedDescription.contains("#2"))
            XCTAssertTrue(error.localizedDescription.contains("#3"))
        }
        model.constraints[2] = .init(kind:.distance,a:base,b:local,value:8)
        model.groups[0].pose = driven.mechanism.groups[0].pose
        XCTAssertEqual(try model.solve().redundant,[3])
        model.groups[0].bodies.append(id)
        XCTAssertThrowsError(try model.solve())
    }

    @MainActor func testAssemblyMechanismPreviewReopenAndUndoUsesRealSolids() async throws {
        let (history,stock,_) = try await makeStockHistory(thickness:10)
        let before = history.current.package.manifest.revision
        let mechanism = AssemblyMechanism(groups:[.init(name:"Bar",bodies:[stock.id])],
            constraints:[.init(kind:.fixed,a:.init(point:[4,5,8]),b:.init(body:stock.id,point:.zero))])
        var package = history.current.package
        package.manifest.mechanism = mechanism
        let candidate = try await history.prepare(package)
        XCTAssertNil(history.current.package.manifest.mechanism)
        XCTAssertEqual(history.current.package.manifest.revision,before)
        try history.commit(candidate)
        let reopened = try await roundTrip(history,named:"Bar.maccad")
        for part in [candidate.result,history.current,reopened] {
            let solved = try XCTUnwrap(part.assembledBody(stock.version))
            assertDistance(solved.scene.properties.minimum,stock.scene.properties.minimum+[4,5,8],accuracy:1e-6)
            XCTAssertEqual(solved.scene.properties.volume,stock.scene.properties.volume,accuracy:1e-5)
        }
        history.undo()
        XCTAssertNil(history.current.package.manifest.mechanism)
        XCTAssertTrue(history.current.assembly.placements.isEmpty)
    }
}
