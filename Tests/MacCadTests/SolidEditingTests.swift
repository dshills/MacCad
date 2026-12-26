import AppKit
import CryptoKit
import Foundation
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence
import MacCadSketch
import os
import PDFKit
import QuartzCore
import simd
import SwiftUI
import XCTest

final class SolidEditingTests: XCTestCase {
    @MainActor func testShellDiscoversOpeningsAndHollowsARotatedImportedPrism() async throws {
        let service = geometry, directory = try temporaryFolder()
        let step = directory.appendingPathComponent("Rotated Enclosure Blank.step")
        let blank = try await service.box(width: 50, depth: 30, height: 10)
        let turn = simd_quatd(angle: 0.31, axis: SIMD3(0, 0, 1)) * simd_quatd(angle: 0.36, axis: SIMD3(0, 1, 0))
        let translation = SIMD3<Double>(80, -40, 12)
        let moved = try await service.transform(blank, by: .init(rotation: SIMD3(0, 0.36, 0.31), translation: translation))
        try await service.writeSTEP(moved, to: step)
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let stock = try XCTUnwrap(document.part.bodies.first, document.error ?? ""), normal = turn.act(SIMD3(0, 0, 1))
        XCTAssertNil(document.part.shellOpenings(for: stock.version).end)
        let cap = try await stock.planarFace(normal: normal, geometry: service)
        let authored = document.part.package.manifest
        document.selectFace(stock, key: cap)
        XCTAssertTrue(document.canBegin(.shell))
        document.beginCommand(.shell)
        try await waitUntil(iterations: 500) { !document.isCheckingShellOpenings }
        XCTAssertFalse(document.isCheckingShellOpenings); XCTAssertNil(document.shellOpeningIssue)
        let choices = document.shellOpeningChoices(for: stock.version)
        XCTAssertEqual(choices.count, 6)
        XCTAssertTrue(choices.allSatisfy { $0.label.hasPrefix("Face ") && $0.area != nil })
        XCTAssertEqual(document.command?.shellOpening, cap)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.stock), 10, accuracy: 1e-7)
        XCTAssertNil(document.shellDepths?.cavity); XCTAssertTrue(document.canLookAtShellOpening)
        document.lookAtShellOpening(animated: false)
        assertDistance(SIMD3<Double>(document.camera.eyeDirection), normal, accuracy: 1e-6)
        await document.previewCommand {
            $0.amount = "2"
            $0.setIndependentShellFloor(true, unit: .mm)
            $0[.floorThickness] = "3"
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let result = try document.firstPreviewBody()
        XCTAssertEqual(result.id, stock.id); XCTAssertEqual(result.scene.properties.volume, 6_628, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), 7, accuracy: 1e-7)
        assertBoundsDistance(result.scene.properties, min: stock.scene.properties.minimum, max: stock.scene.properties.maximum, accuracy: 1e-8)
        let floorHeight = simd_dot(translation + normal * 3, normal)
        let floor = try await result.planarFace(normal: normal, offset: floorHeight, geometry: service)
        let (floorArea, _) = try await service.measure(result.scene.solid, key: floor, kind: .area)
        XCTAssertEqual(floorArea, 46 * 26, accuracy: 1e-7)
        await document.changeAndWait { $0[.floorThickness] = "11" }
        XCTAssertEqual(document.inputIssue?.fields, [.floorThickness]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === result.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), 7, accuracy: 1e-7)
        XCTAssertTrue(document.canLookAtShellOpening); XCTAssertEqual(document.part.package.manifest, authored)
        await document.changeAndApply { $0[.floorThickness] = "3" }
        let shell = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(shell.inputs, [.target(stock.version), .face(stock.version, cap)])
        let resultVersion = BodyVersion(stock.id, shell.id)
        XCTAssertEqual(document.part.active[stock.id], resultVersion)
        document.assertUndoRedoActive(stock.id, before: stock.version, after: resultVersion)
        let native = directory.appendingPathComponent("Imported Enclosure.maccad")
        try await NativePackage.save(document.part.package, to: native)
        let history = makeHistory(geometry: service)
        let replayed = try await history.prepareOpen(NativePackage.open(native))
        XCTAssertEqual(replayed.active[stock.id], resultVersion)
        let rebuilt = try XCTUnwrap(replayed.versions[resultVersion])
        XCTAssertEqual(rebuilt.scene.properties.volume, 6_628, accuracy: 1e-6)
        let reopenedFloor = try await service.plane(ofFace: floor, on: rebuilt.scene.solid)
        XCTAssertEqual(simd_dot(reopenedFloor.origin, normal), floorHeight, accuracy: 1e-7)
        let rejected = try await service.shellFaceOpenings(of: rebuilt.scene.solid)
        XCTAssertTrue(rejected.isEmpty, "An already open enclosure is not prism stock.")
    }

    @MainActor
    func testDraftedShellUsesBothCapsAndRetainsAnExactPreviewWhenAnEditCollapses() async throws {
        let service = geometry, history = makeHistory(geometry: service), width = 50.0, depth = 34.0, height = 18.0
        let thickness = 2.0, floorThickness = 3.0, angle = Double.pi / 15, up = SIMD3<Double>(0, 0, 1)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(width, depth)))),
                              inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(.init(distance: height)), inputs: [.profile(outline.id)])
        try await append(outline, to: history)
        try await append(extrude, to: history)
        let prism = try XCTUnwrap(history.current.bodies.first)
        let neutral = try await prism.planarFace(normal: -up, offset: 0, geometry: service)
        let eligibleWalls = try await service.draftWallOrdinals(of: prism.scene.solid, neutral: neutral)
        XCTAssertEqual(eligibleWalls.count, 4)
        let wallInputs = try eligibleWalls.map { ordinal in
            FeatureInput.face(prism.version, try XCTUnwrap(prism.scene.mesh.faceReferences[ordinal]))
        }
        let draft = Feature(.draft(try DraftParameters(angle: angle)),
                            inputs: [.target(prism.version), .face(prism.version, neutral)] + wallInputs)
        try await append(draft, to: history)

        let document = try makeDocument(geometry: service)
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first)
        let top = try await stock.planarFace(normal: up, offset: height, geometry: service)
        let bottom = try await stock.planarFace(normal: -up, offset: 0, geometry: service)
        let rightNormal = SIMD3<Double>(cos(angle), 0, sin(angle))
        let side = try await stock.planarFace(normal: rightNormal, geometry: service)
        do {
            _ = try await service.shell(stock.scene.solid, opening: side, frame: nil, thickness: thickness, id: CADID())
            XCTFail("A tapered side cannot serve as an opening cap.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .unsupportedTopology); XCTAssertEqual(error.fields, [.support])
        }

        let authored = document.part.package.manifest
        document.selectFace(stock, key: top)
        document.beginCommand(.shell)
        try await waitUntil(iterations: 500) { !document.isCheckingShellOpenings }
        XCTAssertFalse(document.isCheckingShellOpenings); XCTAssertNil(document.shellOpeningIssue)
        let choices = document.shellOpeningChoices(for: stock.version)
        XCTAssertEqual(Set(choices.map(\.key)), [top, bottom])
        for choice in choices { XCTAssertEqual(choice.depth, height, accuracy: 1e-8) }
        XCTAssertEqual(document.command?.shellOpening, top)
        let beforePreview = try XCTUnwrap(document.shellDepths)
        XCTAssertEqual(beforePreview.stock, height, accuracy: 1e-8); XCTAssertNil(beforePreview.cavity)
        document.changeCommand {
            $0.amount = "2 mm"
            $0.setIndependentShellFloor(true, unit: .mm)
            $0[.floorThickness] = "3 mm"
        }
        document.previewCommand()
        await waitForWorker(document)

        let slope = tan(angle)
        func cavityArea(at height: Double) -> Double {
            let inset = slope * height + thickness / cos(angle)
            return (width - 2 * inset) * (depth - 2 * inset)
        }

        func checkPreview(openAtTop: Bool) async throws -> EvaluatedBody {
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected to shell the drafted stock.")
            let result = try XCTUnwrap(document.previewBodies.first), displayed = try XCTUnwrap(document.shellDepths)
            XCTAssertEqual(displayed.stock, height, accuracy: 1e-8)
            XCTAssertEqual(try XCTUnwrap(displayed.cavity), height - floorThickness, accuracy: 1e-8)
            let floor = openAtTop ? floorThickness : height - floorThickness, opening = openAtTop ? height : 0
            let normal = openAtTop ? up : -up, midpoint = (floor + opening) / 2
            let meanArea = (cavityArea(at: floor) + 4 * cavityArea(at: midpoint) + cavityArea(at: opening)) / 6
            XCTAssertEqual(result.id, stock.id); XCTAssertEqual(result.scene.properties.solidCount, 1)
            XCTAssertEqual(simd_distance(result.scene.properties.minimum, stock.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(result.scene.properties.maximum, stock.scene.properties.maximum), 0, accuracy: 1e-7)
            XCTAssertEqual(stock.scene.properties.volume - result.scene.properties.volume,
                           meanArea * abs(floor - opening), accuracy: 1e-6)
            let floorKey = try await result.planarFace(normal: normal, offset: normal.z * floor, geometry: service)
            let (floorArea, _) = try await service.measure(result.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(floorArea, cavityArea(at: floor), accuracy: 1e-7)
            let rightWall = try await result.planarFace(normal: rightNormal, geometry: service)
            let point = SIMD3(width - slope * midpoint, depth / 2, midpoint)
            let wall = try await service.wallThickness(of: result.scene.solid, faceKey: rightWall, at: point)
            XCTAssertEqual(wall.distance, thickness, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(wall.secondPoint, point - rightNormal * thickness), 0, accuracy: 1e-7)
            return result
        }

        let topPreview = try await checkPreview(openAtTop: true)
        await document.changeAndWait { $0[.floorThickness] = "18 mm" }
        XCTAssertEqual(document.inputIssue?.fields, [.floorThickness]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === topPreview.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floorThickness, accuracy: 1e-8)
        await document.changeAndWait { $0[.floorThickness] = "3 mm" }
        document.setShellOpening(bottom)
        await waitForWorker(document)
        let bottomPreview = try await checkPreview(openAtTop: false)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(simd_distance(SIMD3<Double>(document.camera.eyeDirection), -up), 0, accuracy: 1e-6)
        await document.changeAndWait { $0.amount = "20 mm" }
        XCTAssertEqual(document.inputIssue?.fields, [.amount]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === bottomPreview.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floorThickness, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, authored)
        await document.changeAndApply { $0.amount = "2 mm" }
        let applied = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(applied.inputs, [.target(stock.version), .face(stock.version, bottom)])
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, applied.id))
    }

    @MainActor
    func testDraftedRoundShellUsesBothCapsAndMeasuresTheConicalWallNormally() async throws {
        let service = geometry, history = makeHistory(geometry: service), center = Point2(7, 4)
        let radius = 18.0, height = 24.0, wall = 2.5, floor = 4.0, angle = Double.pi / 12
        let up = SIMD3<Double>(0, 0, 1)
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: center, radius: radius))])
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: profile)), inputs: [.datum(.xy)])
        let extrude = Feature(.extrude(.init(distance: height)), inputs: [.profile(sketch.id)])
        try await append(sketch, to: history)
        try await append(extrude, to: history)
        let prism = try XCTUnwrap(history.current.bodies.first)
        let neutral = try await prism.planarFace(normal: -up, offset: 0, geometry: service)
        let walls = try await service.draftWallOrdinals(of: prism.scene.solid, neutral: neutral)
        XCTAssertEqual(walls.count, 1)
        let wallKey = try XCTUnwrap(prism.scene.mesh.faceReferences[try XCTUnwrap(walls.first)])
        let draft = Feature(.draft(try DraftParameters(angle: angle)),
                            inputs: [.target(prism.version), .face(prism.version, neutral), .face(prism.version, wallKey)])
        try await append(draft, to: history)

        let document = try makeDocument(geometry: service)
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first), authored = document.part.package.manifest
        let top = try await stock.planarFace(normal: up, offset: height, geometry: service)
        let bottom = try await stock.planarFace(normal: -up, offset: 0, geometry: service)
        document.selectFace(stock, key: top)
        document.beginCommand(.shell)
        try await waitUntil(iterations: 500) { !document.isCheckingShellOpenings }
        XCTAssertFalse(document.isCheckingShellOpenings); XCTAssertNil(document.shellOpeningIssue)
        XCTAssertEqual(document.command?.shellOpening, top)
        let choices = document.shellOpeningChoices(for: stock.version)
        XCTAssertEqual(Set(choices.map(\.key)), [top, bottom])
        let slope = tan(angle)
        for choice in choices {
            XCTAssertEqual(choice.depth, height, accuracy: 1e-8)
            let capRadius = choice.key == top ? radius - slope * height : radius
            XCTAssertEqual(try XCTUnwrap(choice.area), .pi * capRadius * capRadius, accuracy: 1e-7)
        }
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.stock), height, accuracy: 1e-8)
        XCTAssertNil(document.shellDepths?.cavity)
        document.changeCommand {
            $0.amount = "2.5 mm"
            $0.setIndependentShellFloor(true, unit: .mm)
            $0[.floorThickness] = "4 mm"
        }
        document.previewCommand()
        await waitForWorker(document)

        func innerRadius(at z: Double) -> Double { radius - slope * z - wall / cos(angle) }
        let radial = SIMD3<Double>(0.6, 0.8, 0), exteriorNormal = radial * cos(angle) + up * sin(angle)
        func checkSpan(_ result: (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>),
                       from start: SIMD3<Double>, to end: SIMD3<Double>) {
            XCTAssertEqual(result.distance, wall, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(result.firstPoint, start), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(result.secondPoint, end), 0, accuracy: 1e-7)
        }

        func checkPreview(openAtTop: Bool) async throws -> EvaluatedBody {
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a round tapered shell.")
            let result = try XCTUnwrap(document.previewBodies.first), properties = result.scene.properties
            let open = openAtTop ? height : 0, seat = openAtTop ? floor : height - floor
            let n = openAtTop ? up : -up, a = innerRadius(at: open), b = innerRadius(at: seat)
            let expectedCavity = .pi * (height - floor) * (a * a + a * b + b * b) / 3
            XCTAssertEqual(result.id, stock.id); XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(simd_distance(properties.minimum, stock.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(properties.maximum, stock.scene.properties.maximum), 0, accuracy: 1e-7)
            XCTAssertEqual(stock.scene.properties.volume - properties.volume, expectedCavity, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floor, accuracy: 1e-8)
            let floorKey = try await result.planarFace(normal: n, offset: n.z * seat, geometry: service)
            let (floorArea, _) = try await service.measure(result.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(floorArea, .pi * b * b, accuracy: 1e-7)

            let mesh = result.scene.mesh, sideOrdinals = Set(mesh.faceKeys).subtracting(mesh.planarFaceKeys)
            XCTAssertEqual(sideOrdinals.count, 2)
            var sides: [(area: Double, ordinal: UInt32)] = []
            for ordinal in sideOrdinals {
                let (area, _) = try await service.measure(result.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                sides.append((area, ordinal))
            }
            sides.sort { $0.area < $1.area }
            let outside = try XCTUnwrap(sides.last?.ordinal), inside = try XCTUnwrap(sides.first?.ordinal)
            let z = (open + seat) / 2, outerPoint = SIMD3(center.x, center.y, z) + radial * (radius - slope * z)
            let innerPoint = outerPoint - exteriorNormal * wall
            // The viewport's faceted picks approximate the exact conical surfaces.
            checkSpan(try await service.wallThickness(of: result.scene.solid, faceKey: "", meshOrdinal: outside,
                                                      at: outerPoint - exteriorNormal * 0.02),
                      from: outerPoint, to: innerPoint)
            checkSpan(try await service.wallThickness(of: result.scene.solid, faceKey: "", meshOrdinal: inside,
                                                      at: innerPoint - exteriorNormal * 0.02),
                      from: innerPoint, to: outerPoint)
            return result
        }

        let upper = try await checkPreview(openAtTop: true)
        await document.changeAndWait { $0[.floorThickness] = "24 mm" }
        XCTAssertEqual(document.inputIssue?.fields, [.floorThickness]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === upper.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floor, accuracy: 1e-8)
        await document.changeAndWait { $0[.floorThickness] = "4 mm" }
        document.setShellOpening(bottom)
        await waitForWorker(document)

        let lower = try await checkPreview(openAtTop: false)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(simd_distance(SIMD3<Double>(document.camera.eyeDirection), -up), 0, accuracy: 1e-6)
        await document.changeAndWait { $0.amount = "18 mm" }
        XCTAssertEqual(document.inputIssue?.fields, [.amount]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === lower.scene.solid)
        XCTAssertEqual(document.part.package.manifest, authored)
        await document.changeAndApply { $0.amount = "2.5 mm" }
        let applied = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(applied.inputs, [.target(stock.version), .face(stock.version, bottom)])
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, applied.id))
    }

    @MainActor
    func testRoundedTaperedShellKeepsExactCornersAndItsFloorDrainThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let up = SIMD3<Double>(0, 0, 1), width = 56.0, depth = 38.0, height = 18.0
        let radius = 7.5, angle = 8 * Double.pi / 180, wall = 2.0, floor = 3.5
        func parameters(radius: Double, degrees: Double) throws -> [DocumentParameter] {
            try [.init(name: "corner_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm)),
                 .init(name: "enclosure_taper", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }

        var profile = SketchDraft()
        let dims = try profile.positionedRoundedRectangle(lowerLeft: .zero, width: width, height: depth, radius: radius)
        let outline = try Feature(.sketch(.init(frame: frame, draft: profile)), inputs: [.datum(.xy)], expressions: [
            .init(field: .sketchDimension(.scalar(dims.radius)), formula: .init("corner_radius", unit: .mm))
        ])
        let extrude = Feature(.extrude(.init(distance: height)), inputs: [.profile(outline.id)])
        var package = history.current.package
        package.manifest.setParameters(try parameters(radius: radius, degrees: 8))
        package.manifest.features = [outline, extrude]
        try history.commit(try await history.prepare(package, editing: extrude.id))
        let prism = try XCTUnwrap(history.current.bodies.first)
        let neutral = try await prism.planarFace(normal: -up, offset: 0, geometry: service)
        let ordinals = try await service.draftWallOrdinals(of: prism.scene.solid, neutral: neutral)
        XCTAssertEqual(ordinals.count, 8)
        let walls = try ordinals.map { ordinal in
            FeatureInput.face(prism.version, try XCTUnwrap(prism.scene.mesh.faceReferences[ordinal]))
        }
        let draft = try Feature(.draft(.init(angle: angle)), inputs: [.target(prism.version), .face(prism.version, neutral)] + walls,
                                expressions: [.init(field: .amount, formula: .init("enclosure_taper", unit: .mm))])
        try await append(draft, to: history)

        let document = try makeDocument(geometry: service)
        defer { document.cancelOperations() }
        await document.openCopy(history.current.package).value
        let stock = try XCTUnwrap(document.part.bodies.first), authored = document.part.package.manifest
        let top = try await stock.planarFace(normal: up, offset: height, geometry: service)
        let bottom = try await stock.planarFace(normal: -up, offset: 0, geometry: service)
        document.selectFace(stock, key: top)
        document.beginCommand(.shell)
        try await waitUntil(iterations: 500) { !document.isCheckingShellOpenings }
        XCTAssertFalse(document.isCheckingShellOpenings); XCTAssertNil(document.shellOpeningIssue)
        XCTAssertEqual(document.command?.shellOpening, top)
        XCTAssertEqual(Set(document.shellOpeningChoices(for: stock.version).map(\.key)), [top, bottom])
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.stock), height, accuracy: 1e-8)
        XCTAssertNil(document.shellDepths?.cavity)
        document.changeCommand {
            $0.amount = "2 mm"
            $0.setIndependentShellFloor(true, unit: .mm)
            $0[.floorThickness] = "3.5 mm"
        }
        document.previewCommand()
        await waitForWorker(document)

        func area(at z: Double, radius: Double, taper: Double, thickness: Double = 0) -> Double {
            let inset = z * tan(taper) + thickness / cos(taper), corner = radius - inset
            return (width - 2 * inset) * (depth - 2 * inset) - (4 - Double.pi) * corner * corner
        }
        func volume(from a: Double, to b: Double, radius: Double, taper: Double, thickness: Double = 0) -> Double {
            let low = area(at: a, radius: radius, taper: taper, thickness: thickness)
            let middle = area(at: (a + b) / 2, radius: radius, taper: taper, thickness: thickness)
            let high = area(at: b, radius: radius, taper: taper, thickness: thickness)
            return (b - a) * (low + 4 * middle + high) / 6
        }
        func checkShell(_ result: EvaluatedBody, stock: EvaluatedBody, start: Double, end: Double,
                        radius: Double, taper: Double) throws {
            XCTAssertEqual(result.id, stock.id)
            let properties = result.scene.properties
            XCTAssertEqual(properties.solidCount, 1)
            XCTAssertEqual(simd_distance(properties.minimum, stock.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(properties.maximum, stock.scene.properties.maximum), 0, accuracy: 1e-7)
            let full = volume(from: 0, to: height, radius: radius, taper: taper)
            let cavity = volume(from: start, to: end, radius: radius, taper: taper, thickness: wall)
            XCTAssertEqual(stock.scene.properties.volume, full, accuracy: 1e-6)
            XCTAssertEqual(properties.volume, full - cavity, accuracy: 1e-6)
            let mouth = end == height ? height : 0, mesh = result.scene.mesh
            let cornerCenter = SIMD3(radius, radius, mouth)
            let edgeRadii = mesh.circularEdges.filter { simd_distance(mesh.worldPoint($0.center), cornerCenter) < 1e-7 }
                .map(\.radius).sorted()
            let outside = radius - mouth * tan(taper)
            XCTAssertEqual(edgeRadii.count, 2)
            XCTAssertEqual(try XCTUnwrap(edgeRadii.first), outside - wall / cos(taper), accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(edgeRadii.last), outside, accuracy: 1e-7)
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let topPreview = try XCTUnwrap(document.previewBodies.first)
        try checkShell(topPreview, stock: stock, start: floor, end: height, radius: radius, taper: angle)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floor, accuracy: 1e-8)

        let radial = simd_normalize(SIMD3<Double>(-1, -1, 0)), normal = radial * cos(angle) + up * sin(angle)
        let sample = (height + floor) / 2
        let outsidePoint = SIMD3(radius, radius, sample) + radial * (radius - sample * tan(angle))
        let insidePoint = outsidePoint - normal * wall
        var cornerFaces: [(area: Double, ordinal: UInt32)] = []
        let mesh = topPreview.scene.mesh
        for ordinal in Set(mesh.faceKeys).subtracting(mesh.planarFaceKeys) {
            let (faceArea, center) = try await service.measure(topPreview.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
            if center.x < radius && center.y < radius { cornerFaces.append((faceArea, ordinal)) }
        }
        cornerFaces.sort { $0.area < $1.area }
        XCTAssertEqual(cornerFaces.count, 2)
        for (start, end, ordinal) in [(outsidePoint, insidePoint, try XCTUnwrap(cornerFaces.last?.ordinal)),
                                       (insidePoint, outsidePoint, try XCTUnwrap(cornerFaces.first?.ordinal))] {
            let span = try await service.wallThickness(of: topPreview.scene.solid, faceKey: "", meshOrdinal: ordinal,
                                                       at: start - normal * 0.02)
            XCTAssertEqual(span.distance, wall, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(span.firstPoint, start), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(span.secondPoint, end), 0, accuracy: 1e-7)
        }

        await document.changeAndWait { $0.amount = "5.2 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === topPreview.scene.solid)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floor, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, authored)
        await document.changeAndWait { $0.amount = "2 mm" }
        document.setShellOpening(bottom)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        try checkShell(XCTUnwrap(document.previewBodies.first), stock: stock, start: 0, end: height - floor,
                       radius: radius, taper: angle)
        XCTAssertEqual(try XCTUnwrap(document.shellDepths?.cavity), height - floor, accuracy: 1e-8)
        document.setShellOpening(top)
        await waitForWorker(document)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let shell = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(shell.inputs, [.target(stock.version), .face(stock.version, top)])

        history.open(document.part)
        let shellVersion = BodyVersion(stock.id, shell.id)
        let firstShell = try XCTUnwrap(history.current.versions[shellVersion])
        let floorKey = try await firstShell.planarFace(normal: up, offset: floor, geometry: service)
        let seat = try await service.frame(of: floorKey, on: firstShell.scene.solid)
        let center = SIMD3(width / 2, depth / 2, floor) - seat.origin
        let hole = Feature(.hole(try .init(frame: seat, center: Point2(simd_dot(center, seat.xDirection),
                                                                      simd_dot(center, seat.yDirection)),
                                           diameter: 2, depth: .throughAll)),
                           inputs: [.target(shellVersion), .face(shellVersion, floorKey)])
        try await append(hole, to: history)
        let holeVersion = BodyVersion(stock.id, hole.id)
        func checkReplay(_ part: PartEvaluation, radius: Double, taper: Double) async throws {
            XCTAssertEqual(part.active, [stock.id: holeVersion])
            for feature in [draft, shell, hole] { XCTAssertEqual(part.states[feature.id], .valid) }
            let result = try XCTUnwrap(part.versions[shellVersion])
            let target = try XCTUnwrap(part.versions[stock.version])
            try checkShell(result, stock: target, start: floor, end: height, radius: radius, taper: taper)
            let (floorArea, _) = try await service.measure(result.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(floorArea, area(at: floor, radius: radius, taper: taper, thickness: wall), accuracy: 1e-7)
            let drilled = try XCTUnwrap(part.versions[holeVersion])
            XCTAssertEqual(drilled.scene.properties.volume, result.scene.properties.volume - .pi * floor, accuracy: 1e-6)
        }

        try await checkReplay(history.current, radius: radius, taper: angle)
        var edited = history.current.package
        edited.manifest.setParameters(try parameters(radius: 8.25, degrees: 10))
        let candidate = try await history.prepare(edited)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty, candidate.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(candidate)
        try await checkReplay(history.current, radius: 8.25, taper: .pi / 18)
        history.undo()
        try await checkReplay(history.current, radius: radius, taper: angle)
        history.redo()
        try await checkReplay(history.current, radius: 8.25, taper: .pi / 18)
        let file = try temporaryFolder().appendingPathComponent("Rounded Tapered Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let reopened = try await history.prepareOpen(NativePackage.open(file))
        try await checkReplay(reopened, radius: 8.25, taper: .pi / 18)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == hole.id }?.inputs, hole.inputs)
    }

    @MainActor func testShellOfAMovedCylinderKeepsItsFloorReferenceThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(7, 3), radius: 18)
        let sketch = Feature.sketch(draft), extrusion = Feature.extrude(sketch.id, distance: 12)
        try await append([sketch, extrusion], to: history)
        let stock = try firstBody(in: history)
        let move = try await add(.transform(.init(translation: SIMD3(10, 15, 5))), inputs: [.target(stock.version)], to: history)
        let moved = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        XCTAssertNil(history.current.shellOpenings(for: moved.version).start)
        let openings = try await service.shellFaceOpenings(of: moved.scene.solid)
        XCTAssertEqual(openings.count, 2)
        let cap = try await moved.planarFace(normal: SIMD3(0, 0, 1), offset: 17, geometry: service)
        let shell = try Feature(.shell(.init(thickness: 2, floorThickness: 3)),
                                inputs: [.target(moved.version), .face(moved.version, cap)])
        try await append(shell, to: history)
        let result = try firstBody(in: history), volume = (18 * 18 * 12 - 16 * 16 * 9) * Double.pi
        XCTAssertEqual(result.scene.properties.volume, volume, accuracy: 1e-6)
        let floor = try await result.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: service)
        let floorFrame = try await service.frame(of: floor, on: result.scene.solid)
        let floorSketch = try await add(.sketch(.init(frame: floorFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                                  inputs: [.face(result.version, floor)], to: history)
        var changed = history.current.package
        let index = try XCTUnwrap(changed.manifest.features.firstIndex { $0.id == move.id })
        changed.manifest.features[index].parameters = .transform(.init(translation: SIMD3(10, 15, 12)))
        let edit = try await history.prepare(changed, editing: move.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        let updated = try XCTUnwrap(history.current.versions[result.version])
        XCTAssertEqual(updated.scene.properties.volume, volume, accuracy: 1e-6)
        XCTAssertEqual(history.current.active[stock.id], result.version)
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 15)
        history.undo()
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 8)
        history.redo()
        XCTAssertEqual(history.current.sketches[floorSketch.id]?.frame.origin.z, 15)
        let replayed = try await history.prepareOpen(history.current.package)
        XCTAssertEqual(replayed.states[floorSketch.id], .valid)
        XCTAssertEqual(replayed.sketches[floorSketch.id]?.frame.origin.z, 15)
    }

    @MainActor func testShellCommandKeepsThePriorPreviewWhenThicknessCollapsesTheCavity() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 20)
        let document = try makeDocument()
        var package = history.current.package
        package.manifest.bodies[0].visible = false
        await document.openCopy(package).value
        let stock = try firstBody(in: document.part), caps = document.part.shellOpenings(for: stock.version)
        let start = try XCTUnwrap(caps.start), end = try XCTUnwrap(caps.end), baseline = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.shell)
        XCTAssertEqual(document.command?.shellOpening, end); XCTAssertTrue(document.canLookAtShellOpening)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .top)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 10))
        await document.previewCommand { $0.amount = "2 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let first = try document.firstPreviewBody()
        XCTAssertEqual(first.scene.properties.volume, 11_712, accuracy: 1e-6)
        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace); XCTAssertFalse(document.canPreviewCommand)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        let pick = SceneDocument.Pick(kind: .face, version: stock.version, key: start)
        document.selectCurrent(pick)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.shellOpening, start)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let switched = try document.firstPreviewBody()
        await document.changeAndWait { $0.amount = "20 mm"; $0.shellOpening = end }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === switched.scene.solid)
        document.lookAtShellOpening(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .bottom, "Face the opening shown by the previous preview.")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === switched.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.changeAndApply { $0.amount = "3 mm"; $0.shellOpening = start }
        XCTAssertEqual(document.part.active[stock.id]?.featureId, document.selectedFeature)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, 16_788, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        XCTAssertEqual(document.part.package.manifest.bodies, baseline.bodies)
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
        XCTAssertTrue(document.part.visibleBodies.isEmpty)
    }

    @MainActor func testShellCommandEditsIndependentFloorAndKeepsTheLastValidPreview() async throws {
        let history = makeHistory()
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(40, 25)))),
                              inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(profile.id, distance: 12), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let stock = try document.firstBody()
        document.selectBody(stock.id)
        document.beginCommand(.shell)
        XCTAssertFalse(try XCTUnwrap(document.command).hasIndependentShellFloor)
        let opening = document.command?.shellOpening
        document.changeCommand { command in
            command.amount = "2 mm"
            command.setIndependentShellFloor(true, unit: .mm)
        }
        XCTAssertEqual(try document.command?.dimensionValue(.floorThickness, unit: .mm), 2)
        await document.previewCommand { $0[.floorThickness] = "4 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.scene.properties.volume, 5_952, accuracy: 1e-6)
        await document.changeAndWait { $0[.floorThickness] = "12 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.floorThickness])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.changeAndAssertPreview { $0.setIndependentShellFloor(false, unit: .mm) }
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 4_440, accuracy: 1e-6)
        await document.changeAndApply { $0.setIndependentShellFloor(true, unit: .mm); $0[.floorThickness] = "4 mm" }
        let record = try XCTUnwrap(document.selectedRecord), draft = try XCTUnwrap(document.modelDraft(for: record))
        XCTAssertEqual(draft.shellOpening, opening); XCTAssertTrue(draft.hasIndependentShellFloor)
        XCTAssertEqual(try draft.dimensionValue(.amount, unit: .mm), 2)
        XCTAssertEqual(try draft.dimensionValue(.floorThickness, unit: .mm), 4)
        XCTAssertEqual(try document.firstBody().id, stock.id)
    }

    @MainActor func testHolePitchCircleConvertsTheSeedAndKeepsItsLastValidPreview() async throws {
        let history = makeHistory()
        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(profile.id, distance: 10), to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let stock = try document.firstBody()
        let face = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 10, geometry: geometry)
        let seed = SIMD3<Double>(32, 15, 10)
        document.select(.init(kind: .face, version: stock.version, key: face, location: seed),
                        additive: false, generation: document.viewportGeneration)
        await document.beginCommandAndWait(.hole)
        document.changeCommand {
            $0.setPatternKind(.circular, unit: .mm)
            $0.circularCount = "4"
            $0.circularCenterX = "20"
            $0.circularCenterY = "15"
            $0.hole?.diameter = "4"
            $0.hole?.depthKind = .throughAll
            $0.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        }
        var command = try XCTUnwrap(document.command)
        XCTAssertTrue(command.usesPitchCircle); XCTAssertEqual(try command.hole?.pitchCircle(unit: .mm).diameter, 24)
        XCTAssertEqual(try command.hole?.pitchCircle(unit: .mm).seedAngle, 0)
        let initialGuide = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(initialGuide.centers.first, Point2(32, 15)); XCTAssertEqual(initialGuide.centers.count, 4)
        try command.placeHole(at: SIMD3(28, 21, 10), unit: .mm)
        let pickedPitch = try XCTUnwrap(command.hole?.pitchCircle(unit: .mm))
        XCTAssertEqual(pickedPitch.diameter, 20, accuracy: 1e-8)
        XCTAssertEqual(pickedPitch.seedAngle, atan2(6.0, 8.0), accuracy: 1e-8)
        command.setPatternKind(.rectangular, unit: .mm)
        XCTAssertFalse(command.usesPitchCircle)
        let convertedSeed = try XCTUnwrap(command.hole?.cartesianCenter(unit: .mm))
        assertDistance(convertedSeed, Point2(28, 21), accuracy: 1e-8)
        await document.previewAndAssert()
        let valid = try document.firstPreviewBody()
        await document.changeAndWait { $0.hole?.pitchDiameter = "0 mm" }
        XCTAssertEqual(document.inputIssue?.fields, [.pitchDiameter]); XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === valid.scene.solid)
        await document.changeAndApply { $0.hole?.pitchDiameter = "20 mm"; $0.hole?.seedAngle = "90 deg" }
        let feature = try XCTUnwrap(document.selectedRecord), edited = try XCTUnwrap(document.modelDraft(for: feature))
        XCTAssertTrue(edited.usesPitchCircle)
        let ring = try XCTUnwrap(edited.holePlacementGuide(unit: .mm))
        assertDistance(try XCTUnwrap(ring.centers.first), Point2(20, 25), accuracy: 1e-8)
        let result = try document.firstBody()
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(result.scene.properties.volume, 24_000 - 160 * .pi, accuracy: 1e-6)
    }

    @MainActor func testHoleSeedPlacementRoundTripsKeepOnlyEquivalentNamedInputs() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let top = try await stock.topFace(at: 10, geometry: service)
        let orbit = Point2(20, 15), initialSeed = Point2(20 + 6 * sqrt(3.0), 21)
        func parameters(pitch: Int, clock: Int) throws -> [DocumentParameter] {
            try [
                .init(name: "bolt_pitch", kind: .length, formula: .init("\(pitch) mm", unit: .mm)),
                .init(name: "clock_angle", kind: .angle, formula: .init("\(clock) deg", unit: .mm)),
                .init(name: "seed_x", kind: .length, formula: .init("\(initialSeed.x) mm", unit: .mm, locale: Locale(identifier: "en_US_POSIX"))),
                .init(name: "seed_y", kind: .length, formula: .init("21 mm", unit: .mm))
            ]
        }
        try await setParameters(parameters(pitch: 24, clock: 30), in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(initialSeed.x, initialSeed.y, 10)))
        await document.beginCommandAndWait(.hole)
        document.changeCommand {
            $0.setPatternKind(.circular, unit: .mm)
            $0.circularCount = "4"; $0.circularCenterX = "20 mm"; $0.circularCenterY = "15 mm"
            $0.hole?.diameter = "4 mm"; $0.hole?.depthKind = .throughAll
            $0.setHoleSeedPlacement(.pitchCircle, unit: .mm)
            $0.hole?.pitchDiameter = "bolt_pitch"; $0.hole?.seedAngle = "clock_angle"
        }
        func assertSeed(_ command: ModelCommand?, at expected: Point2, file: StaticString = #filePath, line: UInt = #line) throws {
            let center = try XCTUnwrap(command?.holePlacementGuide(unit: .mm)?.centers.first, file: file, line: line)
            assertDistance(center, expected, accuracy: 1e-8, file: file, line: line)
        }
        func switchPlacement(_ placement: HoleCommandDraft.SeedPlacement, in document: SceneDocument) {
            document.changeCommand { $0.setHoleSeedPlacement(placement, unit: .mm) }
        }
        func switchPattern(_ kind: ModelCommand.PatternKind, in document: SceneDocument) {
            document.changeCommand { $0.setPatternKind(kind, unit: .mm) }
        }
        try assertSeed(document.command, at: initialSeed)
        switchPlacement(.cartesian, in: document)
        try assertSeed(document.command, at: initialSeed)
        document.changeCommand { $0.hole?.centerX = "seed_x"; $0.hole?.centerY = "seed_y" }
        switchPlacement(.pitchCircle, in: document)
        XCTAssertEqual(document.command?.hole?.pitchDiameter, "bolt_pitch")
        XCTAssertEqual(document.command?.hole?.seedAngle, "clock_angle")
        try assertSeed(document.command, at: initialSeed)
        switchPlacement(.cartesian, in: document)
        XCTAssertEqual(document.command?.hole?.centerX, "seed_x")
        XCTAssertEqual(document.command?.hole?.centerY, "seed_y")
        try assertSeed(document.command, at: initialSeed)
        switchPlacement(.pitchCircle, in: document)

        let spoke = HolePatternPosition.circular(instance: 2)
        let corner = HolePatternPosition.rectangular(row: 2, column: 2)
        document.changeCommand {
            $0.patternColumns = "2"; $0.patternRows = "2"
            $0.columnSpacing = "8 mm"; $0.rowSpacing = "8 mm"
        }
        document.toggleHolePatternPosition(spoke)
        for temporaryPattern in [ModelCommand.PatternKind.rectangular, .none] {
            switchPattern(temporaryPattern, in: document)
            let command = try XCTUnwrap(document.command)
            XCTAssertEqual(command.hole?.seedPlacement, .cartesian)
            try assertSeed(command, at: initialSeed)
            if temporaryPattern == .rectangular { document.toggleHolePatternPosition(corner) }
            let temporary = try XCTUnwrap(document.command).feature(unit: .mm)
            guard case .hole(let parameters) = temporary.parameters else { return XCTFail("Expected the temporary Hole output.") }
            XCTAssertNil(parameters.pitchCircle)
            XCTAssertFalse(temporary.expressions.contains { $0.field == .pitchDiameter || $0.field == .seedAngle })
            if temporaryPattern == .rectangular {
                guard case .rectangular? = parameters.pattern else { return XCTFail("Expected the rectangular pattern.") }
                XCTAssertEqual(parameters.omittedPositions, [corner])
            } else {
                XCTAssertNil(parameters.pattern); XCTAssertTrue(parameters.omittedPositions.isEmpty)
            }

            switchPattern(.circular, in: document)
            XCTAssertEqual(document.command?.hole?.seedPlacement, .pitchCircle)
            XCTAssertEqual(document.command?.hole?.pitchDiameter, "bolt_pitch")
            XCTAssertEqual(document.command?.hole?.seedAngle, "clock_angle")
            XCTAssertEqual(document.command?.hole?.omittedPositions, [spoke])
            try assertSeed(document.command, at: initialSeed)
        }
        document.restoreHolePatternPositions()

        switchPlacement(.cartesian, in: document)
        switchPattern(.none, in: document)
        switchPattern(.circular, in: document)
        XCTAssertEqual(document.command?.hole?.seedPlacement, .cartesian)
        try assertSeed(document.command, at: initialSeed)
        switchPlacement(.pitchCircle, in: document)

        var seedAtOrbit = try XCTUnwrap(document.command)
        seedAtOrbit.setPatternKind(.none, unit: .mm)
        seedAtOrbit.hole?.centerX = "20 mm"; seedAtOrbit.hole?.centerY = "15 mm"
        seedAtOrbit.setPatternKind(.circular, unit: .mm)
        XCTAssertEqual(seedAtOrbit.hole?.seedPlacement, .cartesian)
        try assertSeed(seedAtOrbit, at: orbit)
        let concentricFeature = try seedAtOrbit.feature(unit: .mm)
        guard case .hole(let concentric) = concentricFeature.parameters else {
            return XCTFail("Expected an authored circular pattern at the orbit center.")
        }
        XCTAssertNil(concentric.pitchCircle); XCTAssertEqual(concentric.center, orbit)
        XCTAssertFalse(concentricFeature.expressions.contains { $0.field == .pitchDiameter || $0.field == .seedAngle })

        var invalidDestination = try XCTUnwrap(document.command)
        invalidDestination.hole?.centerX = "missing_seed_x"
        invalidDestination.setHoleSeedPlacement(.cartesian, unit: .mm)
        XCTAssertNotEqual(invalidDestination.hole?.centerX, "missing_seed_x")
        try assertSeed(invalidDestination, at: initialSeed)

        var smallMove = try XCTUnwrap(document.command)
        smallMove.setHoleSeedPlacement(.cartesian, unit: .mm)
        let adjustedSeed = initialSeed + Point2(0.000001, 0)
        smallMove.hole?.centerX = "\(adjustedSeed.x) mm"
        smallMove.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        XCTAssertNotEqual(smallMove.hole?.pitchDiameter, "bolt_pitch")
        try assertSeed(smallMove, at: adjustedSeed)

        await document.applyAndWait()
        let hole = try XCTUnwrap(document.selectedRecord), original = try document.firstBody()
        XCTAssertEqual(original.id, stock.id)
        func assertPitchExpressions(in part: PartEvaluation) throws {
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(saved.expressions.first { $0.field == .pitchDiameter }?.formula.text, "bolt_pitch")
            XCTAssertEqual(saved.expressions.first { $0.field == .seedAngle }?.formula.text, "clock_angle")
        }
        try assertPitchExpressions(in: document.part)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Named Hole Placement.maccad")
        defer { reopened.cancelOperations() }
        try assertPitchExpressions(in: reopened.part)

        var manifest = reopened.part.package.manifest
        manifest.setParameters(try parameters(pitch: 28, clock: -30))
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(manifest)
        XCTAssertTrue(reopened.canApplyParameterPreview(manifest), reopened.error ?? "")
        reopened.applyParameterPreview(manifest)
        let rebuilt = try reopened.firstBody()
        XCTAssertEqual(rebuilt.version, original.version)
        let mesh = rebuilt.scene.mesh
        let rims = mesh.circularEdges.filter { abs($0.radius - 2) < 1e-7 && abs(mesh.worldPoint($0.center).z - 10) < 1e-7 }
        XCTAssertEqual(rims.count, 4)
        for position in 0..<4 {
            let angle = -.pi / 6 + Double(position) * .pi / 2, expected = orbit + 14 * Point2(cos(angle), sin(angle))
            XCTAssertTrue(rims.contains { simd_distance(mesh.worldPoint($0.center), SIMD3(expected.x, expected.y, 10)) < 1e-7 })
        }

        reopened.editFeature(hole.id)
        switchPattern(.rectangular, in: reopened)
        let movedSeed = Point2(32, 12)
        reopened.changeCommand { $0.hole?.centerX = "32 mm"; $0.hole?.centerY = "12 mm" }
        switchPattern(.circular, in: reopened)
        XCTAssertEqual(reopened.command?.hole?.seedPlacement, .pitchCircle)
        try assertSeed(reopened.command, at: movedSeed)
        XCTAssertNotEqual(reopened.command?.hole?.pitchDiameter, "bolt_pitch")
        XCTAssertNotEqual(reopened.command?.hole?.seedAngle, "clock_angle")
        await reopened.applyAndWait()
        let moved = try XCTUnwrap(reopened.selectedRecord)
        XCTAssertEqual(moved.id, hole.id)
        XCTAssertFalse(moved.expressions.contains { $0.field == .pitchDiameter || $0.field == .seedAngle })
    }

    @MainActor func testHolePatternDraftRetainsOmissionsByKindAndSavesOnlyActiveAddresses() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let top = try await stock.topFace(at: 10, geometry: service)
        let corner = HolePatternPosition.rectangular(row: 2, column: 2)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 20, rowSpacing: 15)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(32, 20), diameter: 4, depth: .throughAll,
                                            entrance: .counterbore(diameter: 8, depth: 3),
                                            pattern: .rectangular(grid), omittedPositions: [corner])
        let hole = try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                 name: "Counterbore Omission Round Trips", to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let beforeEditing = document.part.package.manifest
        document.editFeature(hole.id)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.hole?.omittedPositions, [corner])

        func checkPreview(_ kind: ModelCommand.PatternKind, omissions: Set<HolePatternPosition>, cuts: Int, indices: Set<Int>?,
                          file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Hole preview.", file: file, line: line)
            let command = try XCTUnwrap(document.command, file: file, line: line)
            XCTAssertEqual(command.patternKind, kind, file: file, line: line)
            XCTAssertEqual(command.hole?.omittedPositions, omissions, file: file, line: line)
            XCTAssertEqual(document.currentHolePatternCuts?.omitted, indices, file: file, line: line)
            let body = try document.firstPreviewBody(file: file, line: line), boreVolume = 76 * Double.pi
            XCTAssertEqual(body.id, stock.id, file: file, line: line)
            XCTAssertEqual(body.scene.properties.volume, stock.scene.properties.volume - Double(cuts) * boreVolume,
                           accuracy: 1e-6, file: file, line: line)
        }

        func switchPattern(_ kind: ModelCommand.PatternKind) async {
            await document.previewCommand { $0.setPatternKind(kind, unit: .mm) }
        }

        await switchPattern(.none)
        try checkPreview(.none, omissions: [], cuts: 1, indices: nil)
        await switchPattern(.rectangular)
        try checkPreview(.rectangular, omissions: [corner], cuts: 3, indices: [4])

        await document.previewCommand {
            $0.setPatternKind(.circular, unit: .mm)
            $0.circularCount = "4"; $0.circularCenterX = "20 mm"; $0.circularCenterY = "20 mm"
        }
        try checkPreview(.circular, omissions: [], cuts: 4, indices: [])
        let spoke = HolePatternPosition.circular(instance: 2)
        document.toggleHolePatternPosition(spoke)
        await document.previewAndWait()
        try checkPreview(.circular, omissions: [spoke], cuts: 3, indices: [2])
        await switchPattern(.rectangular)
        try checkPreview(.rectangular, omissions: [corner], cuts: 3, indices: [4])
        await switchPattern(.circular)
        try checkPreview(.circular, omissions: [spoke], cuts: 3, indices: [2])

        document.restoreHolePatternPositions()
        await document.previewAndWait()
        try checkPreview(.circular, omissions: [], cuts: 4, indices: [])
        await switchPattern(.rectangular)
        try checkPreview(.rectangular, omissions: [corner], cuts: 3, indices: [4])
        await switchPattern(.circular)
        try checkPreview(.circular, omissions: [], cuts: 4, indices: [])
        let active = HolePatternPosition.circular(instance: 4)
        document.toggleHolePatternPosition(active)
        await document.previewAndWait()
        try checkPreview(.circular, omissions: [active], cuts: 3, indices: [4])
        XCTAssertEqual(document.part.package.manifest, beforeEditing)

        document.applyPreview()
        func checkSaved(_ part: PartEvaluation) throws {
            guard case .hole(let saved)? = part.package.manifest.features.first(where: { $0.id == hole.id })?.parameters,
                  case .circular(let orbit)? = saved.pattern else { return XCTFail("Expected the applied circular Hole.") }
            XCTAssertEqual(orbit.count, 4); XCTAssertEqual(saved.omittedPositions, [active])
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
            let body = try XCTUnwrap(part.bodies.first)
            XCTAssertEqual(body.version, BodyVersion(stock.id, hole.id))
            XCTAssertEqual(body.scene.properties.volume, stock.scene.properties.volume - 228 * .pi, accuracy: 1e-6)
        }
        try checkSaved(document.part)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Active Hole Pattern Omissions.maccad")
        defer { reopened.cancelOperations() }
        try checkSaved(reopened.part)
        reopened.editFeature(hole.id)
        await reopened.waitUntilIdle()
        XCTAssertEqual(reopened.command?.hole?.omittedPositions, [active])
        reopened.changeCommand { $0.setPatternKind(.rectangular, unit: .mm) }
        XCTAssertEqual(reopened.command?.hole?.omittedPositions, [])
    }

    @MainActor func testPickingHolePatternLocationsRetainsLastValidPreview() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let baseline = document.part.package.manifest, seed = SIMD3<Double>(32, 15, 10)
        func pick(_ location: SIMD3<Double>) async throws {
            document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: location))
            try await waitUntil { !document.isPlacingHolePoint && !document.isWorking }
        }

        try await pick(seed)
        await document.beginCommandAndWait(.hole)
        await document.previewCommand {
            $0.setPatternKind(.circular, unit: .mm)
            $0.circularCount = "4"; $0.circularCenterX = "20 mm"; $0.circularCenterY = "15 mm"
            $0.hole?.diameter = "4 mm"; $0.hole?.depthKind = .throughAll
            $0.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the circular hole preview.")
        let circle = try document.firstPreviewBody()
        document.toggleHolePatternPick(.center)
        XCTAssertNil(document.preview); XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        try await pick(SIMD3(55, 15, 10))
        XCTAssertNil(document.holePatternPick); XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.pitchDiameter, .seedAngle])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === circle.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.toggleHolePatternPick(.center)
        try await pick(SIMD3(20, 15, 10))
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the restored center to preview.")
        await document.changeAndAssertPreview {
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "2"; $0.patternRows = "2"; $0.columnSpacing = "8 mm"; $0.rowSpacing = "8 mm"
        }
        let grid = try document.firstPreviewBody()
        document.toggleHolePatternPick(.columnStep)
        try await pick(seed)
        XCTAssertEqual(document.holePatternPick, .columnStep)
        XCTAssertEqual(document.inputIssue?.fields, [.columnSpacing]); XCTAssertNil(document.preview)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick); XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === grid.scene.solid)

        document.toggleHolePatternPick(.rowStep)
        try await pick(SIMD3(32, 24, 10))
        XCTAssertNil(document.holePatternPick)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the corrected row pitch to preview.")
        document.applyPreview()
        guard let feature = document.selectedRecord, case .hole(let params) = feature.parameters,
              case .rectangular(let pattern)? = params.pattern else { return XCTFail("Expected the applied rectangular Hole pattern.") }
        XCTAssertEqual(pattern.columnSpacing, 8, accuracy: 1e-7)
        XCTAssertEqual(pattern.rowSpacing, 9, accuracy: 1e-7)
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, feature.id))
    }

    @MainActor func testLoftCommandKeepsTheLastValidPreviewWhileEditingSectionOrder() async throws {
        let history = makeHistory()
        let stations: [(offset: Double, radius: Double)] = [(0, 10), (15, 6), (30, 8)]
        let sketches = stations.map { station in
            let draft = SketchDraft.circleDraft(.zero, radius: station.radius)
            return Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft, planeOffset: station.offset)), inputs: [.datum(.xy)])
        }
        for sketch in sketches { try await append(sketch, to: history) }
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.beginCommand(.loft)
        document.setLoftProfile(sketches[0].id, at: 0)
        await document.previewAndAssert()
        let twoSections = try document.firstPreviewBody()
        document.addLoftSection()
        XCTAssertFalse(document.canApplyPreview); XCTAssertFalse(document.canOrderLoftSectionsByPlane)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === twoSections.scene.solid)
        document.setLoftProfile(sketches[0].id, at: 1)
        XCTAssertNil(document.command?.editingProfile)
        document.setLoftProfile(sketches[1].id, at: 1)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertFalse(document.canOrderLoftSectionsByPlane)
        let threeSections = try document.firstPreviewBody()
        XCTAssertEqual(threeSections.scene.properties.volume, 1720 * .pi, accuracy: 1e-6)
        document.moveLoftSection(1, by: -1)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertEqual(document.inputIssue?.subshapeKey, sketches[2].id.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === threeSections.scene.solid)
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, -15, 15])
        XCTAssertTrue(document.canOrderLoftSectionsByPlane)
        document.orderLoftSectionsByPlane()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, 15, 30])
        XCTAssertEqual(document.command?.editingProfile, sketches[1].id)
        XCTAssertTrue(document.canReverseLoftSections)
        document.reverseLoftSections()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.loftPlanePositions(in: try XCTUnwrap(document.command)), [0, -15, -30])
        XCTAssertEqual(document.command?.editingProfile, sketches[1].id)
        XCTAssertEqual(document.previewBodies.first?.scene.properties.volume ?? 0,
                       threeSections.scene.properties.volume, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 1)
        document.editSelected()
        XCTAssertEqual(document.command?.loftProfiles, sketches.reversed().map { Optional($0.id) })
    }

    @MainActor func testSweepCommandTracesViewportPathAndKeepsTheValidTubePreview() async throws {
        let history = makeHistory(), circle = SketchEntity(.circle(center: .zero, radius: 4))
        let section = Feature.sketch(SketchDraft(entities: [circle]), on: .yz)
        let lead = SketchEntity(.line(.zero, Point2(20, 0)))
        let bend = SketchEntity(.arc(center: Point2(20, 10), radius: 10, startAngle: 3 * .pi / 2, sweep: .pi / 2))
        let end = SketchEntity(.line(Point2(30, 28), Point2(30, 10)))
        let path = Feature.sketch(SketchDraft(entities: [end, bend, lead]))
        try await append([section, path], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.beginCommand(.sweep)
        document.focusSweepReference(.path)
        let start = ViewportSketchPath.Reference(profile: path.id, entity: lead.id, isAxis: false)
        document.selectSketchPath(start, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.sweep.pathEntities, [lead.id])
        document.setSweepRoute(.connected)
        let route = [lead.id, bend.id, end.id]
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(Set(document.viewportSweepPath.map(\.entity)), Set(route))
        await document.previewCommand { $0.sweep.hollow = true; $0.amount = "2 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let tube = try document.firstPreviewBody(), routeLength = 38 + 5 * Double.pi, sectionArea = 12 * Double.pi
        XCTAssertEqual(tube.scene.properties.volume, routeLength * sectionArea, accuracy: 1e-6)
        await document.changeAndWait { $0.amount = "4 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === tube.scene.solid)
        await document.changeAndAssertPreview { $0.amount = "2 mm" }
        let finalPreview = try document.firstPreviewBody()
        document.applyPreview()
        XCTAssertEqual(document.part.active[finalPreview.id], finalPreview.version)
        document.editSelected()
        XCTAssertEqual(document.command?.sweep.pathEntities, route)
        XCTAssertEqual(document.command?.sweep.hollow, true)
        XCTAssertEqual(document.command?.editingProfile, path.id)
    }

    @MainActor func testSweepCutAndJoinKeepTheTargetThroughPreviewReplayAndReopen() async throws {
        let geometry = self.geometry, history = makeHistory(), xy = SketchFrame(.xy)
        func stock(_ lower: Point2, _ upper: Point2, depth: Double = 10, name: String) async throws -> EvaluatedBody {
            let outline = Feature(.sketch(.init(frame: xy, draft: try SketchDraft.rectangle(lower, upper))), inputs: [.datum(.xy)])
            let extrusion = Feature.extrude(outline.id, distance: depth, name: name)
            try await append([outline, extrusion], to: history)
            return try bodyFor(extrusion.id, in: history)
        }
        let plate = try await stock(Point2(-30, -30), Point2(30, 30), name: "Plate Stock")
        let separate = try await stock(Point2(45, -5), Point2(55, 5), name: "Separate Stock")
        let covering = try await stock(Point2(-25, -25), Point2(25, 25), depth: 20, name: "Covering Stock")
        let bottom = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == plate.version.featureId }?
            .outputs.first?.sweepCaps?.start)
        let root = try temporaryFolder()
        var routeDraft = SketchDraft()
        let routeID = try routeDraft.positionedCircle(center: .zero, radius: 15)
        let route = try XCTUnwrap(routeDraft.entities.first { $0.id == routeID })
        let radius = try XCTUnwrap(routeDraft.constraints.first { $0.kind == .radius && $0.refs == [SketchRef(routeID, .entity)] })
        let formula = try ParameterFormula("route_radius", unit: .mm)
        func parameters(_ value: Int) throws -> [DocumentParameter] {
            [.init(name: "route_radius", kind: .length, formula: try .init("\(value) mm", unit: .mm))]
        }
        let path = Feature(.sketch(.init(frame: xy, draft: routeDraft, planeOffset: 10)), inputs: [.datum(.xy)],
                           name: "Circular Route", expressions: [.init(field: .sketchDimension(.scalar(radius.id)), formula: formula)])
        let pathFrame = SketchFrame(origin: SIMD3(0, 0, 10), xDirection: xy.xDirection, yDirection: xy.yDirection)
        let sectionFrame = try SketchFrame.perpendicularToPath(route.curve, at: .quarterTurn, in: pathFrame)
        let profile = SketchDraft(entities: [.init(.circle(center: .zero, radius: 2))], coordinateSpace: .planarFace)
        let section = Feature(.sketch(.init(frame: sectionFrame, draft: profile)),
                              inputs: [.pathNormal(path.id, routeID, .quarterTurn)], name: "Round Tool Section")
        try await edit(history, editing: section.id) {
            $0.manifest.features += [path, section]
            $0.manifest.setParameters(try parameters(15))
        }
        let document = try await openDocument(copyOf: history.current.package, recoveryRoot: root, assertNoError: false)
        let baseline = document.part.package.manifest
        document.selectFeature(section.id)
        document.beginCommand(.sweep)
        let command = try XCTUnwrap(document.command), resultVersion = BodyVersion(plate.id, command.id)
        let inputs: [FeatureInput] = [.profile(section.id), .profile(path.id), .target(plate.version)]
        XCTAssertEqual(command.mode, .newBody); XCTAssertEqual(command.profile, section.id)
        XCTAssertEqual(command.sweep.pathSketch, path.id); XCTAssertEqual(command.sweep.pathEntities, [routeID])
        document.changeCommand { $0.mode = .cut }
        document.setCommandBody(plate.version, for: .target)
        await document.previewAndAssert()
        let cut = try document.firstPreviewBody(), initialDelta = 60 * Double.pi * Double.pi
        XCTAssertEqual(cut.version, resultVersion)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), initialDelta, accuracy: 1e-5)
        XCTAssertNil(document.previewAddedVolume)
        document.setCommandBody(separate.version, for: .target)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview); XCTAssertNotNil(document.error)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === cut.scene.solid)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setCommandBody(plate.version, for: .target)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        func check(_ mode: ExtrudeParameters.Mode, volume: Double) async throws {
            let part = document.part
            XCTAssertEqual(part.active, [plate.id: resultVersion, separate.id: separate.version, covering.id: covering.version])
            XCTAssertEqual(part.states[command.id], .valid)
            let feature = try XCTUnwrap(part.package.manifest.features.last)
            XCTAssertEqual(feature.inputs, inputs)
            XCTAssertEqual(feature.parameters, .sweep(try .init(pathEntityIds: [routeID], mode: mode)))
            XCTAssertEqual(feature.outputs, [.init(plate.id, .update, "target/\(plate.id)")])
            let body = try XCTUnwrap(part.versions[resultVersion])
            XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-5)
            let plane = try await geometry.plane(ofFace: bottom, on: body.scene.solid)
            assertDistance(plane.normal, SIMD3(0, 0, -1), accuracy: 1e-8)
            XCTAssertEqual(plane.origin.z, 0, accuracy: 1e-8)
        }
        try await check(.cut, volume: 36_000 - initialDelta)
        document.undo()
        XCTAssertEqual(document.part.active, [plate.id: plate.version, separate.id: separate.version, covering.id: covering.version])
        document.redo()
        try await check(.cut, volume: 36_000 - initialDelta)
        document.applyParameters(try parameters(18), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        let revisedDelta = 72 * Double.pi * Double.pi
        try await check(.cut, volume: 36_000 - revisedDelta)
        let updatedOrigin = try XCTUnwrap(document.part.sketches[section.id]?.frame.origin)
        assertDistance(updatedOrigin, SIMD3(0, 18, 10), accuracy: 1e-8)
        document.undo()
        try await check(.cut, volume: 36_000 - initialDelta)
        document.redo()
        try await check(.cut, volume: 36_000 - revisedDelta)
        try await reopenSaved(document, in: root, named: "Routed Plate.maccad")
        try await check(.cut, volume: 36_000 - revisedDelta)
        document.editFeature(command.id)
        XCTAssertEqual(document.command?.mode, .cut); XCTAssertEqual(document.command?.target, plate.version)
        XCTAssertEqual(document.command?.sweep.pathEntities, [routeID])
        await document.previewCommand { $0.mode = .join }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try XCTUnwrap(document.previewAddedVolume), revisedDelta, accuracy: 1e-5)
        XCTAssertNil(document.previewRemovedVolume)
        let join = try document.firstPreviewBody()
        document.setCommandBody(covering.version, for: .target)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.error?.contains("adds no measurable material") == true, document.error ?? "")
        XCTAssertTrue(document.previewBodies.first?.scene.solid === join.scene.solid)
        document.setCommandBody(plate.version, for: .target)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        try await check(.join, volume: 36_000 + revisedDelta)
        func editResult(_ mode: ExtrudeParameters.Mode) async {
            document.editFeature(command.id)
            document.changeCommand { $0.mode = mode }
            if mode != .newBody { document.setCommandBody(plate.version, for: .target) }
            await document.applyAndWait()
        }
        await editResult(.newBody)
        let newBody = try XCTUnwrap(document.part.bodies.first { $0.version.featureId == command.id })
        XCTAssertNotEqual(newBody.id, plate.id)
        XCTAssertEqual(newBody.scene.properties.volume, 2 * revisedDelta, accuracy: 1e-5)
        XCTAssertEqual(document.part.active[plate.id], plate.version)
        await editResult(.cut)
        XCTAssertNil(document.part.active[newBody.id])
        await editResult(.newBody)
        XCTAssertEqual(document.part.active[newBody.id], newBody.version)
        XCTAssertEqual(document.part.active[plate.id], plate.version)
    }

    func testSweepParametersDecodeLegacyNewBodyWithItsHollowThickness() throws {
        let path = CADID(), hollow = try SweepParameters(pathEntityIds: [path], wallThickness: 0.8)
        let encoder = JSONEncoder(), decoder = JSONDecoder(), data = try encoder.encode(hollow)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "mode")
        XCTAssertEqual(try decoder.decode(SweepParameters.self, from: JSONSerialization.data(withJSONObject: legacy)), hollow)
        let cutter = try SweepParameters(pathEntityIds: [path], wallThickness: 0.8, mode: .cut)
        XCTAssertEqual(try decoder.decode(SweepParameters.self, from: encoder.encode(cutter)), cutter)
    }

    @MainActor func testPathPlanePickerCreatesSectionAndSeedsSweepFromItsAuthoredEndpoint() async throws {
        let history = makeHistory(), segment = SketchEntity(.line(Point2(3, 4), Point2(15, 20)))
        let unrelated = SketchEntity(.line(Point2(40, 10), Point2(55, 10)))
        let path = Feature.sketch(SketchDraft(entities: [segment]))
        let secondPath = Feature.sketch(SketchDraft(entities: [unrelated]))
        try await append([path, secondPath], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.chooseSketchPlane()
        XCTAssertTrue(document.isChoosingSketchPlane)
        document.choosePathPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let pick = ViewportSketchPath.Reference(profile: path.id, entity: segment.id, isAxis: false)
        document.selectPathPlaneSegment(pick, generation: document.viewportGeneration)
        let start = try XCTUnwrap(document.viewportPathPlane)
        XCTAssertEqual(start.frame.origin, SIMD3(3, 4, 0))
        document.setPathPlaneEndpoint(.end)
        let end = try XCTUnwrap(document.viewportPathPlane)
        XCTAssertEqual(end.frame.origin, SIMD3(15, 20, 0))
        assertDistance(end.frame.normal, -start.frame.normal, accuracy: 1e-9)
        document.lookAtPathPlane(animated: false)
        assertDistance(SIMD3<Double>(document.camera.eyeDirection), end.frame.normal, accuracy: 1e-6)
        document.openPathPlaneSketch()
        let support = FeatureInput.pathNormal(path.id, segment.id, .end)
        XCTAssertEqual(document.sketch?.support, support)
        XCTAssertEqual(document.sketch?.draft.coordinateSpace, .planarFace)
        let circle = SketchEntity(.circle(center: .zero, radius: 2))
        document.editSketch { $0.entities.append(circle) }
        await document.waitUntilIdle()
        await document.finishSketchAndWait()
        let section = try XCTUnwrap(document.selectedRecord)
        XCTAssertEqual(section.inputs, [support])
        XCTAssertEqual(CommandSearch.Command.matching("  SwEeP ", in: document).first, .modeling(.sweep))
        XCTAssertEqual(CommandSearch.Command.matching("tangent endpoint", in: document).first, .pathSketch)
        document.beginCommand(.sweep)
        XCTAssertEqual(document.command?.profile, section.id)
        XCTAssertEqual(document.command?.sweep.pathSketch, path.id)
        XCTAssertEqual(document.command?.sweep.pathEntities, [segment.id])
        await document.previewAndAssert()
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.scene.properties.volume, 80 * .pi, accuracy: 1e-6)
        document.cancelEditing()
        document.selectFeature(section.id)
        document.replaceSketchPathPlane()
        document.setPathPlanePath(secondPath.id)
        document.openPathPlaneSketch()
        XCTAssertEqual(document.sketch?.draft.entities, [circle])
        document.cancelSketchEditing()
        XCTAssertEqual(document.part.package.manifest.features.first { $0.id == section.id }?.inputs, [support])
    }

    @MainActor func testMidplanePickerRejectsNonparallelFacesAndRetainsBothReferencesInSketchEditing() async throws {
        let (history, _, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 10)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let stock = try firstBody(in: document.part)
        let start = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let end = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
        document.chooseSketchPlane()
        document.chooseMidplane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let first = SceneDocument.Pick(kind: .face, version: stock.version, key: start)
        document.selectMidplaneFace(first, generation: document.viewportGeneration)
        XCTAssertEqual(document.midplane?.focus, .second)
        document.setMidplaneFace(side, for: .second)
        await document.waitUntilIdle()
        XCTAssertNil(document.viewportMidplane); XCTAssertNotNil(document.error)
        document.setMidplaneFace(end, for: .second)
        await document.waitUntilIdle()
        XCTAssertNil(document.error); XCTAssertEqual(document.viewportSubshapePicks.count, 2)
        XCTAssertEqual(try XCTUnwrap(document.midplane?.spacing), 10, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(document.viewportMidplane).frame.origin.z, 5, accuracy: 1e-8)
        let supports: [FeatureInput] = [.face(stock.version, start), .face(stock.version, end)]
        document.openMidplaneSketch()
        XCTAssertEqual(document.sketch?.supports, supports); XCTAssertNil(document.sketch?.supportOutline)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: .zero, radius: 2))) }
        await document.finishSketchAndWait()
        XCTAssertEqual(document.selectedRecord?.inputs, supports)
        document.beginCommand(.extrude)
        document.editCommandProfile()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.cancelSketchEditing()
        document.cancelEditing()
    }

    @MainActor func testThreeVertexSketchPickerPreservesLastValidPreviewUntilAllSlotsAreValid() async throws {
        let history = makeHistory()
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(20, 10)))),
                              inputs: [.datum(.xy)])
        let stock = Feature.extrude(outline.id, distance: 10)
        try await append([outline, stock], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let body = try document.firstBody()
        let supports = try [SIMD3<Double>.zero, SIMD3(20, 0, 10), SIMD3(0, 10, 0)].map { try persistentVertex(on: body, at: $0) }
        let picks: [SceneDocument.Pick] = supports.compactMap { input in
            guard case .vertex(let version, let key) = input else { return nil }
            return SceneDocument.Pick(kind: .vertex, version: version, key: key)
        }
        XCTAssertEqual(picks.count, 3)
        let origin = try XCTUnwrap(picks.first), planeSide = try XCTUnwrap(picks.last)
        document.chooseSketchPlane()
        document.chooseVertexPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        for pick in picks { document.selectVertexPlanePoint(pick, generation: document.viewportGeneration) }
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        let validGuide = try XCTUnwrap(document.viewportVertexPlane)
        XCTAssertEqual(document.viewportSubshapePicks.count, 3)
        XCTAssertEqual(validGuide.frame.xDirection.z, 1 / sqrt(5.0), accuracy: 1e-8)
        document.selectVertexPlanePoint(origin, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.vertexPlane?.focus, .planeSide); XCTAssertNotNil(document.error)
        XCTAssertEqual(document.viewportVertexPlane, validGuide)
        document.openVertexPlaneSketch()
        XCTAssertNil(document.sketch)
        document.selectVertexPlanePoint(planeSide, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        document.openVertexPlaneSketch()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: Point2(4, 5), radius: 2))) }
        await document.finishSketchAndWait()
        XCTAssertEqual(document.selectedRecord?.inputs, supports)
        document.editSelected()
        XCTAssertEqual(document.sketch?.supports, supports)
        document.cancelSketchEditing()
    }

    @MainActor func testAnglePlaneKeepsTheValidGuideAndPreservesItsLinkedAngleInSketchEditing() async throws {
        let (history, _, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 10)
        let formula = try ParameterFormula("-45 deg", unit: .mm)
        var package = history.current.package
        package.manifest.setParameters([DocumentParameter(name: "tilt", kind: .angle, formula: formula)])
        let document = try await openDocument(copyOf: package, assertNoError: false)
        let stock = try firstBody(in: document.part)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        document.chooseSketchPlane()
        document.chooseAngledPlane()
        XCTAssertFalse(document.isChoosingSketchPlane)
        let face = SceneDocument.Pick(kind: .face, version: stock.version, key: top)
        document.selectAngledPlaneSupport(face, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.angledPlane?.picking, .edge); XCTAssertEqual(document.angledPlaneEdgeKeys.count, 4)
        let edge = try XCTUnwrap(document.angledPlaneEdgeKeys.sorted().first)
        let hinge = SceneDocument.Pick(kind: .edge, version: stock.version, key: edge)
        document.selectAngledPlaneSupport(hinge, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        document.setAngledPlaneAngle("tilt")
        let valid = try XCTUnwrap(document.viewportAngledPlane)
        XCTAssertEqual(valid.frame.origin.z, 10, accuracy: 1e-8)
        XCTAssertEqual(valid.frame.normal.z, cos(.pi / 4), accuracy: 1e-8)
        let gesture = UUID()
        document.scrubSketchSupport(.planeAngle, to: -.pi / 6, gesture: gesture)
        let adjusted = try XCTUnwrap(document.viewportAngledPlane)
        XCTAssertEqual(adjusted.frame.normal.z, cos(.pi / 6), accuracy: 1e-8)
        XCTAssertTrue(document.angledPlane?.angle.formula?.text.hasPrefix("tilt + ") == true)
        document.scrubSketchSupport(.planeAngle, to: 181 * .pi / 180, gesture: gesture)
        XCTAssertNotNil(document.angledPlane?.angleIssue); XCTAssertEqual(document.viewportAngledPlane, adjusted)
        document.scrubSketchSupport(.planeAngle, to: -.pi / 4, gesture: gesture)
        XCTAssertNil(document.angledPlane?.angleIssue)
        XCTAssertEqual(document.angledPlane?.angle.formula?.text, "tilt")
        XCTAssertEqual(document.viewportAngledPlane, valid)
        document.setAngledPlaneAngle("181 deg")
        XCTAssertNotNil(document.angledPlane?.angleIssue); XCTAssertEqual(document.viewportAngledPlane, valid)
        document.openAngledPlaneSketch()
        XCTAssertNil(document.sketch)
        document.setAngledPlaneAngle("tilt")
        document.openAngledPlaneSketch()
        let references: [FeatureInput] = [.face(stock.version, top), .edge(stock.version, edge)]
        XCTAssertEqual(document.sketch?.supports, references)
        document.editSketch { $0.entities.append(SketchEntity(.circle(center: .zero, radius: 2))) }
        await document.finishSketchAndWait()
        XCTAssertEqual(document.selectedRecord?.inputs, references)
        XCTAssertEqual(document.selectedRecord?.expressions.first { $0.field == .planeAngle }?.formula.text, "tilt")
        document.editSelected()
        XCTAssertEqual(document.sketch?.planeAngle?.value, -.pi / 4)
        XCTAssertEqual(document.sketch?.supports, references)
        document.cancelSketchEditing()
    }

    @MainActor func testViewportPicksVisibleFeatureEdgesAndOffersSmoothJoinsInEdgeMode() async throws {
        let history = makeHistory(), draft = SketchDraft.circleDraft(.zero, radius: 4)
        let section = Feature.sketch(draft, on: .yz), first = SketchEntity(.line(.zero, Point2(10, 0)))
        let second = SketchEntity(.line(Point2(10, 0), Point2(20, 0)))
        let path = Feature.sketch(SketchDraft(entities: [first, second]))
        let parameters = try SweepParameters(pathEntityIds: [first.id, second.id])
        let tube = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, tube], to: history)
        let body = try firstBody(in: history), mesh = body.scene.mesh
        let join = try XCTUnwrap(mesh.edges.first { $0.role == .tangent })
        let tangentPoint = try XCTUnwrap(mesh.edgePoints[join.points].map(mesh.worldPoint)
            .first { $0.z > 0 && abs($0.y) > 1.2 && abs($0.y) < 2.8 })
        let seam = try XCTUnwrap(mesh.edges.first { $0.role == .seam })
        let seamStart = mesh.worldPoint(mesh.edgePoints[seam.points.lowerBound])
        let seamEnd = mesh.worldPoint(mesh.edgePoints[seam.points.upperBound - 1]), seamPoint = (seamStart + seamEnd) / 2
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
        let size = CGSize(width: 512, height: 512)
        func pick(_ world: SIMD3<Double>, kind: SceneDocument.Pick.Kind? = nil, tangents: Bool = false) -> SceneDocument.Pick? {
            let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(world - camera.center), 1)
            let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            guard case .solid(let pick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                      bodies: [body], kind: kind, showsTangentEdges: tangents)
            else { return nil }
            return pick
        }
        XCTAssertEqual(pick(tangentPoint)?.kind, .face)
        XCTAssertEqual(pick(tangentPoint, tangents: true)?.kind, .edge)
        XCTAssertEqual(pick(tangentPoint, kind: .edge)?.key, mesh.edgeReferences[join.key])
        XCTAssertEqual(pick(seamPoint)?.kind, .face); XCTAssertNil(pick(seamPoint, kind: .edge, tangents: true))
        XCTAssertEqual(pick(SIMD3(0, 1.9, 3.52), kind: .edge)?.kind, .edge)
    }

    @MainActor func testHoleSketchCentersKeepSurvivingFaceReferencesThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let (stock, _) = try await makeStock(in: history, size: Point2(65, 45), thickness: 22)
        let entry = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
        let bottom = try XCTUnwrap(history.current.shellOpenings(for: stock.version).start)
        let entryFrame = try await service.frame(of: entry, on: stock.scene.solid)
        var draft = SketchDraft()
        let first = SketchEntity(.arc(center: Point2(18, 13), radius: 2, startAngle: 0, sweep: .pi / 2), construction: true)
        let unused = SketchEntity(.line(Point2(2, 2), Point2(3, 5)))
        draft.entities = [first, unused]
        let second = try draft.positionedCircle(center: Point2(41, 31), radius: 1)
        let fixedCenter = try XCTUnwrap(draft.constraints.first { $0.kind == .fixPoint && $0.refs == [SketchRef(second, .center)] })
        let centerX = try FeatureExpression(field: .sketchDimension(.coordinate(fixedCenter.id, 0)),
                                            formula: .init("layout_x", unit: .mm))
        let layout = Feature.sketch(draft, offset: 30, expressions: [centerX])
        func layoutX(_ value: Int) throws -> DocumentParameter {
            .init(name: "layout_x", kind: .length, formula: try .init("\(value) mm", unit: .mm))
        }
        func parameters(_ centers: [CADID], depth: HoleParameters.Depth = .blind(8)) throws -> Feature.Parameters {
            .hole(try .init(frame: entryFrame, center: .zero, diameter: 6, depth: depth,
                            entrance: .counterbore(diameter: 10, depth: 2), sketchCenters: centers))
        }
        let drill = Feature(try parameters([first.id, second]),
                            inputs: [.target(stock.version), .face(stock.version, entry), .profile(layout.id)])
        let version = BodyVersion(stock.id, drill.id)
        try await edit(history, editing: drill.id) {
            $0.manifest.setParameters(try [layoutX(41)])
            $0.manifest.features += [layout, drill]
        }
        let holeIndex = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == drill.id })
        func drillBody(_ part: PartEvaluation, count: Int, depth: Double = 8) throws -> EvaluatedBody {
            XCTAssertEqual(part.active, [stock.id: version]); XCTAssertEqual(part.states[drill.id], .valid)
            let result = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(result.scene.properties.solidCount, 1)
            let removed = Double(count) * .pi * (50 + 9 * (depth - 2))
            XCTAssertEqual(result.scene.properties.volume, 65 * 45 * 22 - removed, accuracy: 1e-6)
            return result
        }
        func rim(on body: EvaluatedBody, at center: SIMD3<Double>) throws -> String {
            let mesh = body.scene.mesh
            let outer = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 5) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
            })
            return try XCTUnwrap(mesh.edgeReferences[outer.key])
        }
        let initial = try drillBody(history.current, count: 2)
        _ = try rim(on: initial, at: SIMD3(18, 13, 22))
        let retainedRim = try rim(on: initial, at: SIMD3(41, 31, 22))
        var floor: String?
        let initialMesh = initial.scene.mesh
        for key in initialMesh.planarFaceKeys.compactMap({ initialMesh.faceReferences[$0] }) {
            let (area, center) = try await service.measure(initial.scene.solid, key: key, kind: .area)
            if abs(area - 9 * .pi) < 1e-6 && simd_distance(center, SIMD3(41, 31, 14)) < 1e-7 { floor = key }
        }
        let floorKey = try XCTUnwrap(floor, "The selected circle should drill a flat floor at Z = 14 mm.")
        var toFace = history.current.package
        toFace.manifest.features[holeIndex].parameters = try parameters([first.id, second], depth: .toFace)
        toFace.manifest.features[holeIndex].inputs.insert(.face(stock.version, bottom), at: 2)
        let throughStock = try await history.prepare(toFace, editing: drill.id)
        _ = try drillBody(throughStock.result, count: 2, depth: 22)
        let witnessFrame = try await service.frame(of: floorKey, on: initial.scene.solid)
        let witness = try await add(.sketch(.init(frame: witnessFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))),
                              inputs: [.face(version, floorKey)], to: history)
        func check(_ part: PartEvaluation, count: Int, centerX: Double) async throws {
            let body = try drillBody(part, count: count)
            XCTAssertEqual(part.states[witness.id], .valid)
            XCTAssertEqual(try rim(on: body, at: SIMD3(centerX, 31, 22)), retainedRim)
            let (area, center) = try await service.measure(body.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(area, 9 * .pi, accuracy: 1e-6)
            assertDistance(center, SIMD3(centerX, 31, 14), accuracy: 1e-7)
        }
        try await setParameters(try [layoutX(34)], in: history, checkDownstream: true)
        try await check(history.current, count: 2, centerX: 34)
        try await edit(history, editing: drill.id, checkDownstream: true) {
            $0.manifest.features[holeIndex].parameters = try parameters([second])
        }
        try await check(history.current, count: 1, centerX: 34)
        history.undo()
        try await check(history.current, count: 2, centerX: 34)
        history.undo()
        try await check(history.current, count: 2, centerX: 41)
        history.redo()
        history.redo()
        try await check(history.current, count: 1, centerX: 34)
        let reopened = try await roundTrip(history, named: "Irregular Counterbores.maccad")
        try await check(reopened, count: 1, centerX: 34)
        let saved = reopened.package.manifest.features[holeIndex]
        XCTAssertEqual(saved.inputs, drill.inputs); XCTAssertEqual(saved.parameters, try parameters([second]))
        for invalidCenter in [CADID(), unused.id] {
            var invalid = history.current.package
            invalid.manifest.features[holeIndex].parameters = try parameters([second, invalidCenter])
            do {
                _ = try await history.prepare(invalid, editing: drill.id)
                XCTFail("Expected an unavailable sketch center to block the hole.")
            } catch let failure as GeometryFailure {
                XCTAssertEqual(failure.kind, .reference); XCTAssertEqual(failure.fields, [.profile])
                XCTAssertEqual(failure.inputIndex, 1)
                XCTAssertEqual(failure.affectedSketchEntities, [invalidCenter.description])
                XCTAssertEqual(failure.blockingReference?.featureID, layout.id)
            }
        }
        var offFace = history.current.package
        offFace.manifest.setParameters(try [layoutX(70)])
        let invalidMove = try await history.prepare(offFace)
        let failure = try XCTUnwrap(invalidMove.result.geometryFailures[drill.id])
        XCTAssertEqual(failure.kind, .invalidInput); XCTAssertEqual(failure.fields, [.profile])
        XCTAssertEqual(failure.inputIndex, 0); XCTAssertEqual(failure.affectedSketchEntities, [second.description])
        try await check(history.current, count: 1, centerX: 34)
    }

    @MainActor func testOpeningAndReplacingAnInvalidHoleCenterKeepsItsSlotAndSurvivingRims() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 14, geometry: service)
        let entry = try await stock.topFace(at: 14, geometry: service)
        let first = SketchEntity(.circle(center: Point2(12, 12), radius: 2))
        let broken = SketchEntity(.circle(center: Point2(28, 15), radius: 2))
        let last = SketchEntity(.circle(center: Point2(47, 29), radius: 2))
        let spare = SketchEntity(.arc(center: Point2(32, 30), radius: 2, startAngle: 0, sweep: .pi), construction: true)
        let line = SketchEntity(.line(Point2(3, 5), Point2(4, 7)))
        let layout = Feature.sketch(SketchDraft(entities: [first, broken, last, spare, line]), offset: 18)
        try await append(layout, to: history)
        let selected = [first.id, broken.id, last.id], repaired = [first.id, spare.id, last.id]
        let parameters = try HoleParameters(frame: entry.frame, center: .zero, diameter: 6, depth: .blind(8),
                                            entrance: .counterbore(diameter: 10, depth: 2), sketchCenters: selected)
        let drilled = try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, entry.key), .profile(layout.id)],
                                    to: history)
        let original = try bodyFor(drilled.id, in: history)
        func rimKey(in body: EvaluatedBody, at center: SIMD3<Double>) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 5) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let unaffected = [SIMD3<Double>(12, 12, 14), SIMD3<Double>(47, 29, 14)]
        let oldRims = try unaffected.map { try rimKey(in: original, at: $0) }
        let offFace = SketchEntity(.circle(center: Point2(80, 15), radius: 2), id: broken.id)

        let working = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { working.cancelOperations() }
        working.editFeature(drilled.id)
        working.editCommandProfile()
        working.editSketch { draft in
            let index = try XCTUnwrap(draft.entities.firstIndex { $0.id == broken.id })
            draft.entities[index] = offFace
        }
        await working.finishSketchAndWait()
        XCTAssertEqual(working.confirmation?.downstreamProblems.map(\.id), [drilled.id])
        working.keepChange()
        XCTAssertEqual(working.command?.id, drilled.id)
        XCTAssertEqual(working.inputIssue?.subshapeKey, broken.id.description); XCTAssertNil(working.preview)

        for missing in [false, true] {
            var package = history.current.package
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == layout.id })
            var curves = [first, last, spare, line]
            if !missing { curves.insert(offFace, at: 1) }
            package.manifest.features[index].parameters =
                .sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: curves), planeOffset: 18))
            let directory = try temporaryFolder(), saved = directory.appendingPathComponent("Layout Repair.maccad")
            _ = try await NativePackage.save(package, to: saved)
            let document = try await openDocument(at: saved, geometry: service, recoveryRoot: directory, assertNoError: false)
            defer { document.cancelOperations() }
            let baseline = document.part.package.manifest
            XCTAssertEqual(document.part.states[drilled.id]?.title, missing ? "Blocked" : "Failed")
            document.editFeature(drilled.id)
            XCTAssertEqual(document.inputIssue?.fields, [.profile])
            XCTAssertEqual(document.inputIssue?.subshapeKey, broken.id.description)
            XCTAssertTrue(document.inputIssue?.message.contains(missing ? "center 2 is unavailable" : "center 2 falls outside") == true)
            XCTAssertNil(document.preview)
            document.replaceHoleSketchCenter(broken.id, with: last.id)
            document.replaceHoleSketchCenter(broken.id, with: line.id)
            XCTAssertEqual(document.command?.hole?.sketchCenters, selected)
            document.replaceHoleSketchCenter(broken.id, with: spare.id)
            XCTAssertEqual(document.command?.hole?.sketchCenters, repaired)
            XCTAssertEqual(document.part.package.manifest, baseline)
            await document.previewAndAssert()
            let preview = try document.firstPreviewBody()
            XCTAssertEqual(preview.version, original.version)
            XCTAssertEqual(preview.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-6)
            XCTAssertEqual(try unaffected.map { try rimKey(in: preview, at: $0) }, oldRims)
            _ = try rimKey(in: preview, at: SIMD3(32, 30, 14))
            document.applyPreview()
            XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
            document.undo()
            document.editFeature(drilled.id)
            XCTAssertEqual(document.inputIssue?.subshapeKey, broken.id.description)
            document.cancelEditing()
            document.redo()
            let reopened = try await saveAndReopenDocument(document, in: directory, named: "Repaired Centers.maccad", geometry: service).document
            defer { reopened.cancelOperations() }
            let record = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == drilled.id })
            XCTAssertEqual(record.inputs, drilled.inputs)
            guard case .hole(let restored) = record.parameters else { return XCTFail("Expected a Hole feature.") }
            XCTAssertEqual(restored.sketchCenters, repaired); XCTAssertEqual(restored.diameter, parameters.diameter)
            XCTAssertEqual(restored.depth, parameters.depth); XCTAssertEqual(restored.entrance, parameters.entrance)
            let body = try bodyFor(drilled.id, in: reopened.part)
            XCTAssertEqual(body.version, original.version)
            XCTAssertEqual(try unaffected.map { try rimKey(in: body, at: $0) }, oldRims)
        }
    }

    @MainActor func testShellFloorKeepsItsSketchAndThroughHoleAcrossEditsAndReopen() async throws {
        let (history, source, extrusion) = try await makeStockHistory(size: Point2(30, 20), thickness: 10)
        let opening = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("wall", unit: .mm))
        let shell = Feature(.shell(try ShellParameters(thickness: 2)), inputs: [.target(source.version), .face(source.version, opening)],
                            expressions: [expression])
        func wall(_ thickness: Int) throws -> DocumentParameter {
            .init(name: "wall", kind: .length, formula: try ParameterFormula("\(thickness) mm", unit: .mm))
        }
        func shellVolume(height: Double, thickness: Double) -> Double {
            600 * height - (30 - 2 * thickness) * (20 - 2 * thickness) * (height - thickness)
        }
        let record = BodyRecord(id: source.id, name: "Enclosure")
        try await edit(history, editing: shell.id) {
            $0.manifest.bodies = [record]
            $0.manifest.setParameters(try [wall(2)])
            $0.manifest.features.append(shell)
        }
        let shellVersion = BodyVersion(source.id, shell.id), initial = try XCTUnwrap(history.current.versions[shellVersion])
        XCTAssertEqual(history.current.active, [source.id: shellVersion])
        XCTAssertEqual(initial.scene.properties.solidCount, 1)
        XCTAssertEqual(simd_length(initial.scene.properties.minimum), 0, accuracy: 1e-8)
        assertDistance(initial.scene.properties.maximum, SIMD3(30, 20, 10), accuracy: 1e-8)
        XCTAssertEqual(initial.scene.properties.volume, shellVolume(height: 10, thickness: 2), accuracy: 1e-7)
        history.undo()
        XCTAssertEqual(history.current.active, [source.id: source.version])
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 6_000, accuracy: 1e-7)
        history.redo()
        XCTAssertEqual(history.current.active, [source.id: shellVersion])
        XCTAssertTrue(history.current.bodies.first?.scene.solid === initial.scene.solid)
        let mesh = initial.scene.mesh
        var floorMatch: (key: String, frame: SketchFrame)?
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let frame = try await geometry.frame(of: key, on: initial.scene.solid)
            if frame.normal.z > 0.99, abs(frame.origin.z - 2) < 1e-8 {
                XCTAssertNil(floorMatch, "The flat cavity floor should be one identifiable face.")
                floorMatch = (key, frame)
            }
        }
        let floor = try XCTUnwrap(floorMatch), support = FeatureInput.face(shellVersion, floor.key)
        let floorDraft = try SketchDraft.rectangle(Point2(12, 8), Point2(18, 12))
        let floorSketch = Feature(.sketch(.init(frame: floor.frame, draft: floorDraft)), inputs: [support])
        let drill = Feature(.hole(try .init(frame: floor.frame, center: Point2(15, 10), diameter: 2, depth: .throughAll)),
                            inputs: [.target(shellVersion), support])
        try await append([floorSketch, drill], to: history)
        let drilledVersion = BodyVersion(source.id, drill.id)
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 12)) }
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])
        let raisedDrill = try XCTUnwrap(history.current.versions[drilledVersion])
        XCTAssertEqual(raisedDrill.scene.properties.maximum.z, 12, accuracy: 1e-8)
        XCTAssertEqual(raisedDrill.scene.properties.volume, shellVolume(height: 12, thickness: 2) - 2 * .pi, accuracy: 1e-6)
        try await setParameters(try [wall(3)], in: history, checkDownstream: true)
        XCTAssertEqual(history.current.active, [source.id: drilledVersion])
        XCTAssertEqual(try XCTUnwrap(history.current.sketches[floorSketch.id]).frame.origin.z, 3, accuracy: 1e-8)
        let replay = try await roundTrip(history, named: "Enclosure.maccad")
        XCTAssertEqual(replay.active, [source.id: drilledVersion])
        XCTAssertEqual(replay.package.manifest.bodies, [record])
        assertValid(replay, extrusion.id, shell.id, floorSketch.id, drill.id)
        let savedShell = try XCTUnwrap(replay.package.manifest.features.first { $0.id == shell.id })
        XCTAssertEqual(savedShell.expressions, try capturedTestExpressions([expression], in: replay.package.manifest))
        XCTAssertEqual(savedShell.inputs, shell.inputs)
        XCTAssertEqual(savedShell.outputs, [FeatureOutput(source.id, .update, "target/\(source.id)")])
        let reopenedShell = try XCTUnwrap(replay.versions[shellVersion])
        let reopenedFloor = try await geometry.frame(of: floor.key, on: reopenedShell.scene.solid)
        XCTAssertEqual(reopenedFloor.origin.z, 3, accuracy: 1e-8)
        XCTAssertEqual(reopenedFloor.normal.z, 1, accuracy: 1e-8)
        let reopenedDrill = try XCTUnwrap(replay.versions[drilledVersion])
        XCTAssertEqual(reopenedDrill.scene.properties.volume, shellVolume(height: 12, thickness: 3) - 3 * .pi, accuracy: 1e-6)
    }

    @MainActor
    func testShellOfAnOffsetRectangularLoftRebuildsAlongTheSlopesAndKeepsItsFloorReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let up = SIMD3<Double>(0, 0, 1), height = 20.0, thickness = 2.0
        let widthFormula = try ParameterFormula("outlet_width", unit: .mm)
        let floorFormula = try ParameterFormula("floor_depth", unit: .mm)
        func parameters(width: Int, floor: Int) throws -> [DocumentParameter] {
            [try DocumentParameter(name: "outlet_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
             try DocumentParameter(name: "floor_depth", kind: .length, formula: .init("\(floor) mm", unit: .mm))]
        }
        var setup = history.current.package
        setup.manifest.setParameters(try parameters(width: 30, floor: 4))
        try history.commit(try await history.prepare(setup))

        let lower = Feature(.sketch(.init(frame: frame, draft: try SketchDraft.rectangle(.zero, Point2(40, 30)))), inputs: [.datum(.xy)])
        var outlet = SketchDraft()
        let dims = try outlet.positionedRectangle(anchor: Point2(4, 2), placement: .lowerLeft, width: 30, height: 24)
        let upper = Feature(.sketch(.init(frame: frame, draft: outlet, planeOffset: height)), inputs: [.datum(.xy)],
                            expressions: [.init(field: .sketchDimension(.scalar(dims.width)), formula: widthFormula)])
        let loft = Feature(.loft, inputs: [.profile(lower.id), .profile(upper.id)])
        for feature in [lower, upper, loft] { try await append(feature, to: history) }
        let stock = try XCTUnwrap(history.current.bodies.first)
        let top = try await stock.planarFace(normal: up, offset: height, geometry: service)
        let floorExpression = FeatureExpression(field: .floorThickness, formula: floorFormula)
        let shell = Feature(.shell(try .init(thickness: thickness, floorThickness: 4)),
                            inputs: [.target(stock.version), .face(stock.version, top)], expressions: [floorExpression])
        try await append(shell, to: history)
        let shellVersion = BodyVersion(stock.id, shell.id)
        let initial = try XCTUnwrap(history.current.versions[shellVersion])
        let floorReference = try await initial.planarFace(normal: up, offset: 4, geometry: service)
        let support = FeatureInput.face(shellVersion, floorReference)
        let floorFrame = try await service.frame(of: floorReference, on: initial.scene.solid)
        let witness = Feature(.sketch(.init(frame: floorFrame, draft: try SketchDraft.rectangle(.zero, Point2(1, 1)))), inputs: [support])
        try await append(witness, to: history)
        let holeLocation = SIMD3<Double>(16, 14, 4) - floorFrame.origin
        let holeCenter = Point2(simd_dot(holeLocation, floorFrame.xDirection), simd_dot(holeLocation, floorFrame.yDirection))
        let hole = Feature(.hole(try .init(frame: floorFrame, center: holeCenter, diameter: 2, depth: .throughAll)),
                           inputs: [.target(shellVersion), support])
        try await append(hole, to: history)
        let holeVersion = BodyVersion(stock.id, hole.id)

        func rightNormal(width: Double) -> SIMD3<Double> {
            simd_normalize(SIMD3(1, 0, -(4 + width - 40) / height))
        }

        let firstRightNormal = rightNormal(width: 30)
        let cavityWallReference = try await initial.planarFace(normal: -firstRightNormal,
                                                               offset: -40 * firstRightNormal.x + thickness, geometry: service)

        func area(at z: Double, width: Double, inset: Double) -> Double {
            let fraction = z / height
            // Each wall has a different slope, so its in-plane offset is different even for one normal thickness.
            let xOffset = inset * (hypot(1, 4 / height) + hypot(1, (4 + width - 40) / height))
            let yOffset = inset * (hypot(1, 2 / height) + hypot(1, (2 + 24 - 30) / height))
            return (40 + (width - 40) * fraction - xOffset) * (30 + (24 - 30) * fraction - yOffset)
        }

        func volume(from start: Double, width: Double, inset: Double) -> Double {
            let lowerArea = area(at: start, width: width, inset: inset)
            let middleArea = area(at: (start + height) / 2, width: width, inset: inset)
            let upperArea = area(at: height, width: width, inset: inset)
            return (height - start) * (lowerArea + 4 * middleArea + upperArea) / 6
        }

        func check(_ part: PartEvaluation, width: Double, floor: Double) async throws {
            XCTAssertEqual(part.active, [stock.id: holeVersion])
            for feature in [loft, shell, witness, hole] { XCTAssertEqual(part.states[feature.id], .valid) }
            let shellBody = try XCTUnwrap(part.versions[shellVersion])
            let loftBody = try XCTUnwrap(part.versions[stock.version])
            XCTAssertEqual(shellBody.scene.properties.solidCount, 1)
            XCTAssertEqual(simd_distance(shellBody.scene.properties.minimum, loftBody.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(shellBody.scene.properties.maximum, loftBody.scene.properties.maximum), 0, accuracy: 1e-7)
            let expected = volume(from: 0, width: width, inset: 0) - volume(from: floor, width: width, inset: thickness)
            XCTAssertEqual(shellBody.scene.properties.volume, expected, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(part.versions[holeVersion]).scene.properties.volume, expected - .pi * floor,
                           accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(part.sketches[witness.id]).frame.origin.z, floor, accuracy: 1e-8)
            let floorPlane = try await service.plane(ofFace: floorReference, on: shellBody.scene.solid)
            XCTAssertEqual(floorPlane.origin.z, floor, accuracy: 1e-8)
            let (floorArea, _) = try await service.measure(shellBody.scene.solid, key: floorReference, kind: .area)
            XCTAssertEqual(floorArea, area(at: floor, width: width, inset: thickness), accuracy: 1e-7)
            let wall = try await service.plane(ofFace: cavityWallReference, on: shellBody.scene.solid)
            let normal = rightNormal(width: width)
            XCTAssertEqual(simd_distance(wall.normal, -normal), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_dot(wall.origin, wall.normal), -40 * normal.x + thickness, accuracy: 1e-7)
        }

        try await check(history.current, width: 30, floor: 4)
        var edited = history.current.package
        edited.manifest.setParameters(try parameters(width: 25, floor: 6))
        let rebuilt = try await history.prepare(edited)
        XCTAssertTrue(rebuilt.downstreamProblems.isEmpty, rebuilt.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(rebuilt)
        try await check(history.current, width: 25, floor: 6)
        history.undo()
        try await check(history.current, width: 30, floor: 4)
        history.redo()
        try await check(history.current, width: 25, floor: 6)

        let native = try temporaryFolder().appendingPathComponent("Tapered Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try await check(reopened, width: 25, floor: 6)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == shell.id })
        XCTAssertEqual(saved.inputs, shell.inputs)
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([floorExpression], in: reopened.package.manifest))
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == hole.id }?.inputs, hole.inputs)
    }

    @MainActor
    func testShellOfACoaxialLoftKeepsTheMovedFloorAndDrainThroughNamedEdits() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        let center = Point2(7, 4), radius = 20.0, wall = 2.5
        let angle = 0.37, rotation = simd_quatd(angle: angle, axis: SIMD3(0, 1, 0))
        let translation = SIMD3<Double>(70, -25, 12), up = rotation.act(SIMD3(0, 0, 1))
        func world(_ point: SIMD3<Double>) -> SIMD3<Double> { rotation.act(point) + translation }
        func values(_ outlet: Double, _ depth: Double, _ floor: Double) throws -> [DocumentParameter] {
            try [("outlet_radius", outlet), ("transition_depth", depth), ("floor_depth", floor)].map { name, value in
                DocumentParameter(name: name, kind: .length, formula: try .init("\(value) mm", unit: .mm))
            }
        }

        let inletDraft = SketchDraft(entities: [SketchEntity(.circle(center: center, radius: radius))])
        let inlet = Feature(.sketch(.init(frame: frame, draft: inletDraft)), inputs: [.datum(.xy)])
        var outletDraft = SketchDraft()
        let circle = try outletDraft.positionedCircle(center: center, radius: 14)
        let radiusConstraint = try XCTUnwrap(outletDraft.constraints.first {
            $0.kind == .radius && $0.refs == [SketchRef(circle, .entity)]
        })
        let outlet = try Feature(.sketch(.init(frame: frame, draft: outletDraft, planeOffset: 24)), inputs: [.datum(.xy)],
                                 expressions: [
                                    .init(field: .sketchDimension(.scalar(radiusConstraint.id)), formula: .init("outlet_radius", unit: .mm)),
                                    .init(field: .planeOffset, formula: .init("transition_depth", unit: .mm))
                                 ])
        var initial = history.current.package
        initial.manifest.setParameters(try values(14, 24, 3))
        initial.manifest.features = [inlet, outlet]
        try history.commit(try await history.prepare(initial))
        let loft = Feature(.loft, inputs: [.profile(inlet.id), .profile(outlet.id)])
        try await append(loft, to: history)
        let source = try XCTUnwrap(history.current.bodies.first)
        let move = Feature(.transform(.init(rotation: SIMD3(0, angle, 0), translation: translation)),
                           inputs: [.target(source.version)])
        try await append(move, to: history)
        let stock = try XCTUnwrap(history.current.bodies.first)
        let opening = try await stock.planarFace(normal: up,
                                                 offset: simd_dot(world(SIMD3(center.x, center.y, 24)), up), geometry: service)
        let floorExpression = FeatureExpression(field: .floorThickness, formula: try .init("floor_depth", unit: .mm))
        let shell = Feature(.shell(try .init(thickness: wall, floorThickness: 3)),
                            inputs: [.target(stock.version), .face(stock.version, opening)], expressions: [floorExpression])
        try await append(shell, to: history)
        let shellVersion = BodyVersion(source.id, shell.id)
        let firstShell = try XCTUnwrap(history.current.versions[shellVersion])
        let firstFloorCenter = world(SIMD3(center.x, center.y, 3))
        let floorKey = try await firstShell.planarFace(normal: up, offset: simd_dot(firstFloorCenter, up), geometry: service)
        let seat = try await service.frame(of: floorKey, on: firstShell.scene.solid)
        let holeOffset = firstFloorCenter - seat.origin
        let holeCenter = Point2(simd_dot(holeOffset, seat.xDirection), simd_dot(holeOffset, seat.yDirection))
        let drain = Feature(.hole(try .init(frame: seat, center: holeCenter, diameter: 2, depth: .throughAll)),
                            inputs: [.target(shellVersion), .face(shellVersion, floorKey)])
        try await append(drain, to: history)
        let drainVersion = BodyVersion(source.id, drain.id)

        func frustumVolume(start: Double, end: Double, depth: Double) -> Double {
            .pi * depth * (start * start + start * end + end * end) / 3
        }
        func boreRadius(at z: Double, outlet: Double, depth: Double) -> Double {
            let slope = (outlet - radius) / depth
            return radius + z * slope - wall * hypot(1, slope)
        }
        func expectedVolume(outlet: Double, depth: Double, floor: Double) -> Double {
            frustumVolume(start: radius, end: outlet, depth: depth)
                - frustumVolume(start: boreRadius(at: floor, outlet: outlet, depth: depth),
                                end: boreRadius(at: depth, outlet: outlet, depth: depth), depth: depth - floor)
        }
        func check(_ part: PartEvaluation, outlet: Double, depth: Double, floor: Double) async throws {
            XCTAssertEqual(part.active, [source.id: drainVersion])
            for feature in [loft, move, shell, drain] { XCTAssertEqual(part.states[feature.id], .valid) }
            let result = try XCTUnwrap(part.versions[shellVersion])
            let target = try XCTUnwrap(part.versions[stock.version])
            let expected = expectedVolume(outlet: outlet, depth: depth, floor: floor)
            XCTAssertEqual(result.scene.properties.solidCount, 1)
            XCTAssertEqual(simd_distance(result.scene.properties.minimum, target.scene.properties.minimum), 0, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(result.scene.properties.maximum, target.scene.properties.maximum), 0, accuracy: 1e-7)
            XCTAssertEqual(result.scene.properties.volume, expected, accuracy: 1e-6)
            let through = try XCTUnwrap(part.versions[drainVersion])
            XCTAssertEqual(through.scene.properties.volume, expected - .pi * floor, accuracy: 1e-6)
            let plane = try await service.plane(ofFace: floorKey, on: result.scene.solid)
            XCTAssertEqual(simd_distance(plane.normal, up), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_dot(plane.origin - world(SIMD3(center.x, center.y, floor)), up), 0, accuracy: 1e-7)
            let (area, _) = try await service.measure(result.scene.solid, key: floorKey, kind: .area)
            XCTAssertEqual(area, .pi * pow(boreRadius(at: floor, outlet: outlet, depth: depth), 2), accuracy: 1e-7)

            let mouth = world(SIMD3(center.x, center.y, depth)), mesh = result.scene.mesh
            let radii = mesh.circularEdges.filter { simd_distance(mesh.worldPoint($0.center), mouth) < 1e-7 }
                .map(\.radius).sorted()
            XCTAssertEqual(radii.count, 2)
            XCTAssertEqual(try XCTUnwrap(radii.first), boreRadius(at: depth, outlet: outlet, depth: depth), accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(radii.last), outlet, accuracy: 1e-7)
        }

        try await check(history.current, outlet: 14, depth: 24, floor: 3)
        var edited = history.current.package
        edited.manifest.setParameters(try values(11, 30, 5))
        let rebuilt = try await history.prepare(edited)
        XCTAssertTrue(rebuilt.downstreamProblems.isEmpty, rebuilt.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(rebuilt)
        try await check(history.current, outlet: 11, depth: 30, floor: 5)
        history.undo()
        try await check(history.current, outlet: 14, depth: 24, floor: 3)
        history.redo()
        try await check(history.current, outlet: 11, depth: 30, floor: 5)

        let directory = try temporaryFolder()
        let native = directory.appendingPathComponent("Tapered Round Enclosure.maccad")
        try await NativePackage.save(history.current.package, to: native)
        let reopened = try await history.prepareOpen(NativePackage.open(native))
        try await check(reopened, outlet: 11, depth: 30, floor: 5)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == shell.id })
        XCTAssertEqual(saved.inputs, shell.inputs)
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([floorExpression], in: reopened.package.manifest))
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == drain.id }?.inputs, drain.inputs)

        let step = directory.appendingPathComponent("Shifted Round Taper.step")
        try await service.writeSTEP(try XCTUnwrap(reopened.versions[stock.version]).scene.solid, to: step)
        let importedDocument = SceneDocument(geometry: service, recoveryRoot: directory)
        await importedDocument.openSTEP(step).value
        let imported = try XCTUnwrap(importedDocument.part.bodies.first, importedDocument.error ?? "")
        let caps = try await service.shellFaceOpenings(of: imported.scene.solid)
        XCTAssertEqual(caps.count, 2)
        XCTAssertTrue(caps.allSatisfy { abs($0.depth - 30) < 1e-7 })
        let importedOpening = try await imported.planarFace(normal: up,
                                                            offset: simd_dot(world(SIMD3(center.x, center.y, 30)), up), geometry: service)
        let importedShell = try await service.shell(imported.scene.solid, opening: importedOpening, frame: nil,
                                                    thickness: wall, floorThickness: 5, id: CADID())
        let importedProperties = try await service.scene(for: importedShell).properties
        XCTAssertEqual(importedProperties.volume, expectedVolume(outlet: 11, depth: 30, floor: 5), accuracy: 1e-6)
    }

    @MainActor func testSealedShellKeepsClosedCavityAndFaceIdentityAcrossEdits() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(try SketchDraft.rectangle(Point2(250, 120), Point2(270, 134)))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "1")
        command.offsetShell = true
        command.shellOpening = top
        command.sealedShell = true
        XCTAssertFalse(command.picksModelFace)
        let shell = try command.feature(unit: .mm)
        XCTAssertEqual(shell.inputs, [.target(stock.version)])
        try await append([shell], to: history)
        let result = try firstBody(in: history)
        assertSolid(result.scene.properties, volume: 20 * 14 * 8 - 18 * 12 * 6, volumeAccuracy: 1e-5)
        let inside = try await result.planarFace(normal: SIMD3(0, 0, -1), offset: -7, geometry: geometry)
        try await editFeature(shell.id, in: history) { $0.parameters = .shell(try .init(thickness: 2, method: .sealedInward)) }
        let reopened = try await roundTrip(history, named: "Closed shell.maccad"), body = try firstBody(in: reopened)
        let ceiling = try await geometry.plane(ofFace: inside, on: body.scene.solid)
        XCTAssertEqual(ceiling.origin.z, 6, accuracy: 1e-6)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        XCTAssertEqual(doc.command?.sealedShell, true)
        doc.changeCommand { $0.outwardShell = true }
        await doc.applyCommand { _ in }
        let outer = try doc.firstBody()
        assertSolid(outer.scene.properties, volume: 24 * 18 * 12 - 20 * 14 * 8, volumeAccuracy: 1e-5)
        XCTAssertEqual(outer.scene.properties.minimum.x, 248, accuracy: 1e-6)
        let retained = try await geometry.plane(ofFace: top, on: outer.scene.solid)
        XCTAssertEqual(retained.origin.z, 8, accuracy: 1e-6)
        do {
            _ = try await geometry.shell(stock.scene.solid, opening: nil, frame: nil, thickness: 5, method: .sealedInward, id: CADID())
            XCTFail("An inward wall exceeding half the height collapses the cavity")
        } catch is GeometryFailure {}
    }

    @MainActor func testOutwardShellKeepsCavityWhenTheWallExceedsStockVolume() async throws {
        let history = makeHistory(), sketch = Feature.sketch(try SketchDraft.rectangle(.zero, Point2(20, 14)))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let stock = try firstBody(in: history)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "5")
        command.offsetShell = true
        command.outwardShell = true
        command.shellOpening = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let base = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        let cup = try firstBody(in: history)
        assertSolid(cup.scene.properties, volume: 30 * 24 * 13 - 20 * 14 * 8, volumeAccuracy: 1e-5)
        XCTAssertEqual(cup.scene.properties.minimum.z, -5, accuracy: 1e-6)
        XCTAssertEqual(cup.scene.properties.maximum.z, 8, accuracy: 1e-6)
        let floor = try await cup.planarFace(normal: SIMD3(0, 0, 1), offset: 0, geometry: geometry)
        try await editFeature(shell.id, in: history) { $0.parameters = .shell(try .init(thickness: 2, method: .outward)) }
        let reopened = try await roundTrip(history, named: "Outside cup.maccad"), result = try firstBody(in: reopened)
        let plane = try await geometry.plane(ofFace: floor, on: result.scene.solid)
        XCTAssertEqual(plane.origin.z, 0, accuracy: 1e-6)
        assertSolid(result.scene.properties, volume: 24 * 18 * 10 - 20 * 14 * 8, volumeAccuracy: 1e-5)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        XCTAssertEqual(doc.command?.outwardShell, true)
        doc.toggleExtraShellOpening(base)
        await doc.applyCommand { _ in }
        let sleeve = try doc.firstBody()
        XCTAssertEqual(sleeve.id, stock.id)
        assertSolid(sleeve.scene.properties, volume: 1216, volumeAccuracy: 1e-5)
        doc.undo()
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, result.scene.properties.volume, accuracy: 1e-5)
        XCTAssertThrowsError(try ShellParameters(thickness: 1, floorThickness: 2, method: .outward))
    }

    @MainActor func testSphericalBandKeepsBothRimsAndSurvivesReversedOpeningOrder() async throws {
        let service = geometry
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: -asin(0.6), sweep: 2 * asin(0.6)))
        let profile = SketchDraft(entities: [arc, SketchEntity(.line(Point2(8, 6), Point2(0, 6))),
                                            SketchEntity(.line(Point2(0, 6), Point2(0, -6))),
                                            SketchEntity(.line(Point2(0, -6), Point2(8, -6)))])
        let turned = try await service.revolve(profile, frame: SketchFrame(.xy), axis: (.zero, Point2(0, 12)),
                                               angle: 2 * .pi, mode: .newBody, outputs: [])
        let stock = try XCTUnwrap(turned.first?.solid), mesh = try await service.scene(for: stock).mesh
        let rims = mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }
        let skin = try XCTUnwrap(mesh.sphericalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let seed = CADID()
        guard rims.count == 2 else { return XCTFail("Missing end planes") }
        var references: Set<String>?
        for i in 0...1 {
            let shell = try await service.shell(stock, opening: rims[i], frame: nil, additionalOpenings: [rims[1 - i]],
                                                thickness: 2, method: i == 0 ? .offset : .outward, id: seed)
            let scene = try await service.scene(for: shell)
            XCTAssertEqual(scene.properties.volume, 12 * .pi * (i == 0 ? 36 : 44), accuracy: 1e-5)
            XCTAssertEqual(scene.properties.minimum.y, -6, accuracy: 1e-6)
            XCTAssertEqual(scene.properties.maximum.y, 6, accuracy: 1e-6)
            XCTAssertEqual(Set(scene.mesh.planarFaceKeys.compactMap { scene.mesh.faceReferences[$0] }), Set(rims))
            let surfaces = Set(scene.mesh.sphericalFaceKeys.compactMap { scene.mesh.faceReferences[$0] })
            XCTAssertEqual(surfaces.count, 2); XCTAssertTrue(surfaces.contains(skin))
            if let references { XCTAssertEqual(surfaces, references) }
            references = surfaces
            let wall = try await service.wallThickness(of: shell, faceKey: skin, at: SIMD3(10, 0, 0))
            XCTAssertEqual(wall.distance, 2, accuracy: 1e-6)
        }
        do {
            _ = try await service.shell(stock, opening: rims[0], frame: nil, additionalOpenings: [rims[1]],
                                        thickness: 4, method: .offset, id: seed)
            XCTFail("A cavity tangent to either end no longer has an open bore.")
        } catch is GeometryFailure {}
    }

    @MainActor func testSphericalCapKeepsTheOpeningPlaneAndRadialWallOnBothSides() async throws {
        let service = geometry
        let arc = SketchEntity(.arc(center: .zero, radius: 10, startAngle: asin(0.6), sweep: acos(0.6)))
        let profile = SketchDraft(entities: [arc, SketchEntity(.line(Point2(0, 10), Point2(0, 6))),
                                              SketchEntity(.line(Point2(0, 6), Point2(8, 6)))])
        let turned = try await service.revolve(profile, frame: SketchFrame(.xy), axis: (.zero, Point2(0, 12)),
                                               angle: 2 * .pi, mode: .newBody, outputs: [])
        let stock = try XCTUnwrap(turned.first?.solid), mesh = try await service.scene(for: stock).mesh
        let base = try XCTUnwrap(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let skin = try XCTUnwrap(mesh.sphericalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        func volume(_ r: Double) -> Double { .pi * (r - 6) * (r - 6) * (2 * r + 6) / 3 }
        let seed = CADID()
        for radius in [8.0, 12.0] {
            let shell = try await service.shell(stock, opening: base, frame: nil, thickness: 2,
                                                method: radius < 10 ? .offset : .outward, id: seed)
            let scene = try await service.scene(for: shell)
            XCTAssertEqual(scene.properties.volume, abs(volume(10) - volume(radius)), accuracy: 1e-5)
            XCTAssertEqual(scene.properties.minimum.y, 6, accuracy: 1e-6)
            let keys = scene.mesh.sphericalFaceKeys.compactMap { scene.mesh.faceReferences[$0] }
            XCTAssertEqual(keys.count, 2); XCTAssertTrue(keys.contains(skin))
            for key in keys {
                let diameter = try await service.diameter(of: shell, key: key, source: .face)
                XCTAssertEqual(diameter, key == skin ? 20 : 2 * radius, accuracy: 1e-6)
                let wall = try await service.wallThickness(of: shell, faceKey: key, at: SIMD3(0, 8, 6))
                XCTAssertEqual(wall.distance, 2, accuracy: 1e-6)
                XCTAssertEqual(simd_length(wall.firstPoint), diameter / 2, accuracy: 1e-6)
                XCTAssertEqual(simd_length(wall.secondPoint), key == skin ? radius : 10, accuracy: 1e-6)
                let pole = try await service.wallThickness(of: shell, faceKey: key, at: SIMD3(0, 10, 0))
                XCTAssertEqual(pole.distance, 2, accuracy: 1e-6)
                XCTAssertEqual(pole.firstPoint.y, diameter / 2, accuracy: 1e-6)
            }
        }
        do {
            _ = try await service.shell(stock, opening: base, frame: nil, thickness: 4, method: .offset, id: seed)
            XCTFail("The inner sphere only touches the opening plane.")
        } catch is GeometryFailure {}
    }

    @MainActor func testElbowOpensTheTorusAndMeasuresTheWallInBothDirections() async throws {
        let history = makeHistory(), section = sweepSection(radius: 8)
        let bend = SketchEntity(.arc(center: Point2(0, 30), radius: 30, startAngle: -.pi / 2, sweep: .pi / 2))
        let path = sweepPath([bend]), parameters = try SweepParameters(pathEntityIds: [bend.id], wallThickness: 4)
        let sweep = Feature(.sweep(parameters), inputs: [.profile(section.id), .profile(path.id)])
        try await append([section, path, sweep], to: history)
        let tube = try firstBody(in: history), mesh = tube.scene.mesh
        let center = SIMD3<Double>(30 / sqrt(2.0), 30 - 30 / sqrt(2.0), 0), top = center + SIMD3(0, 0, 8)
        let keys = mesh.toroidalFaceKeys.compactMap { mesh.faceReferences[$0] }
        XCTAssertEqual(keys.count, 2)
        var outside: String?
        for key in keys {
            let wall = try await geometry.wallThickness(of: tube.scene.solid, faceKey: key, at: top)
            XCTAssertEqual(wall.distance, 4, accuracy: 1e-6)
            if wall.firstPoint.z > 6 { outside = key }
            XCTAssertEqual(wall.firstPoint.z + wall.secondPoint.z, 12, accuracy: 1e-6)
        }
        let skin = try XCTUnwrap(outside), doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFace(tube, key: skin)
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.offsetShell == true)
        XCTAssertTrue(doc.shellOpeningLabel(skin, on: tube.version).hasPrefix("Torus"))
        await doc.applyCommand { $0.amount = "1" }
        let result = try await openDocument(copyOf: doc.part.package)
        defer { result.cancelOperations() }
        let elbow = try result.firstBody()
        XCTAssertLessThan(elbow.scene.properties.volume, tube.scene.properties.volume)
        let bore = try XCTUnwrap(keys.first { $0 != skin })
        let span = try await geometry.wallThickness(of: elbow.scene.solid, faceKey: bore, at: center + SIMD3(0, 0, 4))
        XCTAssertEqual(span.distance, 1, accuracy: 1e-6)
        let meshAfter = elbow.scene.mesh
        XCTAssertEqual(meshAfter.toroidalFaceKeys.compactMap { meshAfter.faceReferences[$0] }.count, 4)
        // Excessive seam tolerances can leave the volume looking right
        // while making a coincident flange contact impossible to verify.
        let plates = try await geometry.extrude(.circleDraft(.zero, radius: 8), frame: SketchFrame(.yz), start: -2, distance: 2)
        let overlap = try await geometry.overlapVolume(between: elbow.scene.solid, and: XCTUnwrap(plates.first?.solid))
        XCTAssertEqual(overlap, 0, accuracy: 1e-8)
        let outsideWall = try await geometry.shell(tube.scene.solid, opening: bore, frame: nil,
                                                   thickness: 1, method: .outward, id: CADID())
        let outsideSpan = try await geometry.wallThickness(of: outsideWall, faceKey: skin, at: top)
        XCTAssertEqual(outsideSpan.distance, 1, accuracy: 1e-6)
        let intrusion = try await geometry.overlapVolume(between: outsideWall, and: tube.scene.solid)
        XCTAssertEqual(intrusion, 0, accuracy: 1e-8)
    }

}

final class SolidEditingPartBTests: XCTestCase {
    @MainActor func testShellOpensTaperedFlangesAndOffsetsRetainedConeNormally() async throws {
        let history = makeHistory(), sketch = Feature.sketch(.circleDraft(Point2(7, 4), radius: 24))
        let extrusion = Feature(.extrude(.init(distance: 20, draftAngle: atan(0.25))), inputs: [.profile(sketch.id)])
        try await append([sketch, extrusion], to: history)
        let blank = try firstBody(in: history), hole = Feature.sketch(.circleDraft(Point2(7, 4), radius: 10))
        let cut = Feature(.extrude(.init(distance: 20, mode: .cut)), inputs: [.profile(hole.id), .target(blank.version)])
        try await append([hole, cut], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let cone = try XCTUnwrap(mesh.conicalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let bore = try XCTUnwrap(mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }.first)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFace(stock, key: cone)
        doc.beginCommand(.shell)
        XCTAssertTrue(doc.command?.offsetShell == true); XCTAssertEqual(doc.command?.shellOpening, cone)
        XCTAssertTrue(doc.shellOpeningLabel(cone, on: stock.version).hasPrefix("Cone"))
        await doc.applyCommand { $0.amount = "2" }
        let flanges = try doc.firstBody()
        func ring(_ bottom: Double, _ top: Double, _ inner: Double, _ height: Double) -> Double {
            let area = (bottom * bottom + bottom * top + top * top) / 3 - inner * inner
            return .pi * height * area
        }
        let original = ring(24, 19, 10, 20)
        XCTAssertEqual(flanges.scene.properties.volume, original - ring(23.5, 19.5, 12, 16), accuracy: 1e-5)
        doc.editFeature(flanges.version.featureId)
        doc.setShellOpening(bore)
        await doc.applyCommand { _ in }
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        let radial = 2 * hypot(1.0, 0.25), expected = original - ring(23.5 - radial, 19.5 - radial, 10, 16)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, expected, accuracy: 1e-5)
    }

    @MainActor func testGeneralOffsetShellOpensEitherCylinderOfAnnularStock() async throws {
        let history = makeHistory()
        let sketch = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: .zero, radius: 20)),
                                                          SketchEntity(.circle(center: .zero, radius: 10))]))
        try await append([sketch, .extrude(sketch.id, distance: 12)], to: history)
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let walls = mesh.cylindricalFaceKeys.compactMap { mesh.faceReferences[$0] }
        XCTAssertEqual(walls.count, 2)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.shellOpening = try XCTUnwrap(walls.first)
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        let reopened = try await roundTrip(history, named: "Spool.maccad")
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        let first = try doc.firstBody().scene.properties.volume
        doc.editFeature(shell.id)
        let choices = doc.shellOpeningChoices(for: stock.version).filter { $0.label.hasPrefix("Cylinder") }
        XCTAssertEqual(Set(choices.map(\.key)), Set(walls))
        doc.setShellOpening(walls[1])
        await doc.applyCommand { _ in }
        let second = try doc.firstBody()
        XCTAssertEqual(second.id, stock.id)
        // Two 2 mm flanges and a central 8 mm sleeve at either the bore or the outside.
        XCTAssertEqual(min(first, second.scene.properties.volume), 1552 * .pi, accuracy: 1e-5)
        XCTAssertEqual(max(first, second.scene.properties.volume), 1808 * .pi, accuracy: 1e-5)
    }

    @MainActor func testCornerRibsTrackSharedEdgeAcrossShellEdits() async throws {
        let history = makeHistory(), sketch = Feature.sketch(try SketchDraft.rectangle(.zero, Point2(60, 40)))
        try await append([sketch, .extrude(sketch.id, distance: 24)], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: [0, 0, 1], geometry: geometry)
        let shell = Feature(.shell(try .init(thickness: 2, method: .offset)),
                            inputs: [.target(stock.version), .face(stock.version, top)])
        try await append([shell], to: history)
        let open = try firstBody(in: history)
        let base = try await open.planarFace(normal: [0, 0, 1], offset: 2, geometry: geometry)
        let wall = try await open.planarFace(normal: [0, 1, 0], offset: 2, geometry: geometry)
        let bad = try LocalFaceParameters(operation: .ribs, ribs: .init(reach: 8, rise: 23, thickness: 3, count: 4))
        do {
            _ = try await geometry.localFace(open.scene.solid, key: base, parameters: bad, additional: [wall], id: CADID())
            XCTFail("A rib above the wall has incomplete contact.")
        } catch is GeometryFailure {}
        let p = try LocalFaceParameters(operation: .ribs, ribs: .init(reach: 8, rise: 12, thickness: 3, count: 4))
        let ribs = Feature(.localFace(p), inputs: [.target(open.version), .face(open.version, base), .face(open.version, wall)])
        try await append([ribs], to: history)
        let result = try firstBody(in: history)
        let delta = 4.0 * 8 * 12 * 3 / 2
        assertSolid(result.scene.properties, volume: open.scene.properties.volume + delta, volumeAccuracy: 1e-5)
        try await editFeature(shell.id, in: history, checkDownstream: true) {
            $0.parameters = .shell(try .init(thickness: 4, method: .offset))
        }
        let reopened = try await roundTrip(history)
        let final = try firstBody(in: reopened)
        assertSolid(final.scene.properties, volume: 60*40*24 - 52*32*20 + delta, volumeAccuracy: 1e-5)
        let section = try await geometry.section(of: final.scene.solid, origin: SIMD3(10.5, 0, 0), normal: SIMD3(1, 0, 0))
        XCTAssertEqual(try XCTUnwrap(section).area, 368.0, accuracy: 1e-5)
    }

    @MainActor func testIndependentShellWallsFollowEditsAndReplay() async throws {
        let history = makeHistory(), sketch = Feature.sketch(try SketchDraft.rectangle(.zero, Point2(40, 26)))
        try await append([sketch, .extrude(sketch.id, distance: 20)], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let base = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.shellOpening = top
        command.addShellWall(top, thickness: 6, unit: .mm)
        command.addShellWall(side, thickness: 4, unit: .mm)
        command.addShellWall(base, thickness: 5, unit: .mm)
        XCTAssertThrowsError(try command.feature(unit: .mm))
        command.removeShellWall(top)
        let shell = try command.feature(unit: .mm)
        XCTAssertEqual(try shell.validatedShellInputs().walls, [side, base])
        var invalid = shell
        invalid.inputs.removeLast()
        XCTAssertThrowsError(try invalid.validatedShellInputs())
        try await append([shell], to: history)
        let original = 40.0 * 26 * 20
        let hollow = try firstBody(in: history)
        assertSolid(hollow.scene.properties, volume: original - 34 * 22 * 15, volumeAccuracy: 1e-5)
        let section = try await geometry.section(of: hollow.scene.solid, origin: SIMD3(0, 0, 4), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).area, 40 * 26, accuracy: 1e-6)
        let reopened = try await roundTrip(history, named: "Independent walls.maccad")
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        XCTAssertEqual(doc.command?.shellWalls.count, 2)
        doc.changeCommand { $0.outwardShell = true }
        await doc.applyCommand { _ in }
        let body = try doc.firstBody()
        XCTAssertEqual(body.id, stock.id)
        assertSolid(body.scene.properties, volume: 46 * 30 * 25 - original, volumeAccuracy: 1e-5)
        doc.undo()
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, hollow.scene.properties.volume, accuracy: 1e-5)
    }

    @MainActor func testGeneralOffsetShellThroughTwoCapsKeepsBothReferencesAndReopens() async throws {
        let history = makeHistory()
        var polygon = SketchDraft()
        try polygon.positionedRegularPolygon(center: .zero, radius: 12 / cos(.pi / 6), sides: 6, orientation: .flatBottom)
        let sketch = Feature.sketch(polygon)
        try await append([sketch, .extrude(sketch.id, distance: 20)], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let base = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry)
        var command = ModelCommand(kind: .shell, target: stock.version, amount: "2")
        command.offsetShell = true
        command.shellOpening = top
        command.extraShellOpenings = [top]
        XCTAssertThrowsError(try command.feature(unit: .mm))
        command.extraShellOpenings = [base]
        let shell = try command.feature(unit: .mm)
        XCTAssertEqual(try shell.validatedShellInputs().openings, [top, base])
        var invalid = shell
        invalid.parameters = .shell(try .init(thickness: 2))
        XCTAssertThrowsError(try invalid.validatedShellInputs())
        try await append([shell], to: history)
        let hollow = try firstBody(in: history), factor = 6 * tan(Double.pi / 6)
        assertSolid(hollow.scene.properties, volume: factor * (144 - 100) * 20, volumeAccuracy: 1e-5)
        let section = try await geometry.section(of: hollow.scene.solid, origin: SIMD3(0, 0, 0.5), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(section).area, factor * (144 - 100), accuracy: 1e-6)
        try await editFeature(shell.id, in: history) { $0.parameters = .shell(try .init(thickness: 1, method: .offset)) }
        let reopened = try await roundTrip(history, named: "Hex tube.maccad"), body = try firstBody(in: reopened)
        XCTAssertEqual(body.id, stock.id)
        assertSolid(body.scene.properties, volume: factor * (144 - 121) * 20, volumeAccuracy: 1e-5)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(shell.id)
        let extra = try XCTUnwrap(doc.command?.extraShellOpenings.first)
        doc.toggleExtraShellOpening(extra)
        await doc.applyCommand { _ in }
        assertSolid(try doc.firstBody().scene.properties, volume: factor * (144 * 20 - 121 * 19), volumeAccuracy: 1e-5)
        doc.undo()
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, body.scene.properties.volume, accuracy: 1e-5)
    }

    @MainActor func testGeneralOffsetShellKeepsHexagonalFloorThroughEditsAndReplay() async throws {
        let history = makeHistory()
        var polygon = SketchDraft()
        try polygon.positionedRegularPolygon(center: .zero, radius: 12 / cos(.pi / 6), sides: 6, orientation: .flatBottom)
        let sketch = Feature.sketch(polygon)
        try await append([sketch, .extrude(sketch.id, distance: 20)], to: history)
        let blank = try firstBody(in: history)
        let top = try await blank.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        var command = ModelCommand(kind: .shell, target: blank.version, amount: "2")
        command.offsetShell = true
        command.shellOpening = top
        let shell = try command.feature(unit: .mm)
        try await append([shell], to: history)
        let hollow = try firstBody(in: history), factor = 6 * tan(Double.pi / 6)
        assertSolid(hollow.scene.properties, volume: factor * (144 * 20 - 100 * 18), volumeAccuracy: 1e-5)
        let floor = try await hollow.planarFace(normal: SIMD3(0, 0, 1), offset: 2, geometry: geometry)
        try await editFeature(shell.id, in: history) { $0.parameters = .shell(try .init(thickness: 1, method: .offset)) }
        let reopened = try await roundTrip(history, named: "Offset socket.maccad"), body = try firstBody(in: reopened)
        assertSolid(body.scene.properties, volume: factor * (144 * 20 - 121 * 19), volumeAccuracy: 1e-5)
        let moved = try await geometry.plane(ofFace: floor, on: body.scene.solid)
        XCTAssertEqual(moved.origin.z, 1, accuracy: 1e-6)
        XCTAssertThrowsError(try ShellParameters(thickness: 1, floorThickness: 2, method: .offset))
    }

    @MainActor func testGeneralOffsetShellRejectsWallsThatPassEachOther() async throws {
        for depth in [14.0, 20.0] {
            let (_, stock, _) = try await makeStockHistory(size: Point2(14, depth), thickness: 20)
            let solid = stock.scene.solid
            let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
            let side = try await stock.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
            let thin = try await geometry.shell(solid, opening: top, frame: nil, thickness: 6.5, method: .offset, id: CADID())
            let properties = try await geometry.properties(of: thin)
            assertSolid(properties, volume: 14 * depth * 20 - (depth - 13) * 13.5)
            for walls in [[], [side]] {
                do {
                    _ = try await geometry.shell(solid, opening: top, frame: nil, thickness: 7.5, method: .offset, walls: walls,
                                                 wallThicknesses: walls.map { _ in 7.6 }, id: CADID())
                    XCTFail("Opposite 7.5 mm walls cannot fit in 14 mm.")
                } catch is GeometryFailure {}
            }
        }
    }

    func testLegacyShellParametersKeepTheFloorLinkedToTheWall() throws {
        let legacy = Data(#"{"thickness":2}"#.utf8)
        let parameters = try JSONDecoder().decode(ShellParameters.self, from: legacy)
        XCTAssertEqual(parameters.thickness, 2); XCTAssertNil(parameters.floorThickness)
        XCTAssertEqual(parameters.effectiveFloorThickness, 2)
        let encoded = try JSONEncoder().encode(parameters)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Double])
        XCTAssertEqual(object, ["thickness": 2])
        for floor in [0, -1, Double.infinity] {
            XCTAssertThrowsError(try ShellParameters(thickness: 2, floorThickness: floor)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.floorThickness])
            }
        }
    }

    @MainActor func testTaperedPolygonShellKeepsNormalWallAndIndependentFloorOnBothEnds() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        try draft.positionedRegularPolygon(center: Point2(32, -9), radius: 16 / cos(.pi / 6), sides: 6, orientation: .vertexRight)
        let sketch = Feature.sketch(draft)
        let tool = Feature(.extrude(.init(distance: 20, draftAngle: atan(0.25))), inputs: [.profile(sketch.id)])
        try await append([sketch, tool], to: history)
        let stock = try firstBody(in: history), version = stock.version
        let caps = history.current.shellOpenings(for: version), factor = 6 * tan(Double.pi / 6)
        func frustum(_ a: Double, _ b: Double, _ height: Double) -> Double {
            factor * height * (a * a + a * b + b * b) / 3
        }
        let initial = frustum(16, 11, 20), offset = 2 * hypot(1.0, 0.25)
        let shell = Feature(.shell(try .init(thickness: 2, floorThickness: 4)),
                            inputs: [.target(version), .face(version, try XCTUnwrap(caps.end))])
        try await append(shell, to: history)
        let result = try firstBody(in: history)
        assertSolid(result.scene.properties, volume: initial - frustum(11 - offset, 15 - offset, 16))
        let cut = try await service.section(of: result.scene.solid, origin: SIMD3(0, 0, 12), normal: SIMD3(0, 0, 1))
        XCTAssertEqual(try XCTUnwrap(cut).area, factor * (169 - pow(13 - offset, 2)), accuracy: 1e-5)
        try await editFeature(shell.id, in: history) { $0.inputs = [.target(version), .face(version, try XCTUnwrap(caps.start))] }
        let reopened = try await roundTrip(history, named: "Drafted hexagon.maccad")
        let reverse = try firstBody(in: reopened)
        assertSolid(reverse.scene.properties, volume: initial - frustum(16 - offset, 12 - offset, 16))
        XCTAssertEqual(reverse.id, stock.id)
        let faces = try await service.shellFaceOpenings(of: stock.scene.solid)
        XCTAssertEqual(faces.filter { abs($0.normal.z) > 0.999 }.count, 2)
    }

    @MainActor func testConvexPrismShellUsesNormalThicknessAndIndependentFloorOnEitherCap() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let sketch = Feature.sketch(.polygon([.zero, Point2(16, 0), Point2(0, 12)]))
        try await append([sketch, .extrude(sketch.id, distance: 14)], to: history)
        let stock = try firstBody(in: history), openings = history.current.shellOpenings(for: stock.version)
        let shell = Feature(.shell(try .init(thickness: 1, floorThickness: 4)),
                            inputs: [.target(stock.version), .face(stock.version, try XCTUnwrap(openings.end))])
        try await append(shell, to: history)
        let hollow = try firstBody(in: history), up = SIMD3<Double>(0, 0, 1)
        let floor = try await hollow.planarFace(normal: up, offset: 4, geometry: service)
        // Triangle inradius 4. The two insets leave similar triangles of area 54 and 24.
        assertSolid(hollow.scene.properties, volume: 96 * 14 - 54 * 10)
        let keys = Set(hollow.scene.mesh.faceReferences.values)
        try await editFeature(shell.id, in: history) { $0.parameters = .shell(try .init(thickness: 2, floorThickness: 5)) }
        let replay = try await roundTrip(history, named: "Triangular socket.maccad")
        let changed = try firstBody(in: replay)
        assertSolid(changed.scene.properties, volume: 96 * 14 - 24 * 9)
        XCTAssertEqual(Set(changed.scene.mesh.faceReferences.values), keys)
        let moved = try await service.plane(ofFace: floor, on: changed.scene.solid)
        XCTAssertEqual(moved.origin.z, 5, accuracy: 1e-7)
        let directory = try temporaryFolder(), url = directory.appendingPathComponent("Triangle.step")
        try await service.writeSTEP(stock.scene.solid, to: url)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        defer { document.cancelOperations() }
        await document.openSTEP(url).value
        let imported = try XCTUnwrap(document.part.bodies.first?.scene.solid, document.error ?? "")
        let choices = try await service.shellFaceOpenings(of: imported)
        XCTAssertEqual(choices.count, 2)
        let lower = try XCTUnwrap(choices.first { $0.normal.z < -0.99 })
        let mesh = try await service.mesh(for: imported), opening = try XCTUnwrap(mesh.faceReferences[lower.ordinal])
        let reverse = try await service.shell(imported, opening: opening, frame: nil, thickness: 1, floorThickness: 6, id: CADID())
        let properties = try await service.properties(of: reverse)
        assertSolid(properties, volume: 96 * 14 - 54 * 8)
        try await assertGeometryFailure("The triangle closed at its inradius.") {
            _ = try await service.shell(imported, opening: opening, frame: nil, thickness: 4, id: CADID())
        } verify: { XCTAssertEqual($0.fields, [.amount]) }
    }

    @MainActor func testShellIndependentFloorKeepsBothCapOrientationsThroughNamedEditsAndReopen() async throws {
        let service = geometry, height = 12.0
        let expressions = [FeatureExpression(field: .amount, formula: try ParameterFormula("wall", unit: .mm)),
            FeatureExpression(field: .floorThickness, formula: try ParameterFormula("floor", unit: .mm))
        ]
        func length(_ name: String, _ millimeters: Int) throws -> DocumentParameter {
            .init(name: name, kind: .length, formula: try ParameterFormula("\(millimeters) mm", unit: .mm))
        }
        for opensAtStart in [false, true] {
            let history = makeHistory(geometry: service)
            let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(40, 30)))),
                                  inputs: [.datum(.xy)])
            let stock = Feature.extrude(outline.id, distance: height)
            try await append([outline, stock], to: history)
            let source = try firstBody(in: history), openings = history.current.shellOpenings(for: source.version)
            let cap = try XCTUnwrap(opensAtStart ? openings.start : openings.end)
            let shell = Feature(.shell(try .init(thickness: 2, floorThickness: 5)),
                                inputs: [.target(source.version), .face(source.version, cap)], expressions: expressions)
            try await self.edit(history, editing: shell.id) {
                $0.manifest.setParameters(try [length("wall", 2), length("floor", 5)])
                $0.manifest.features.append(shell)
            }
            let version = BodyVersion(source.id, shell.id), normal = SIMD3<Double>(0, 0, opensAtStart ? -1 : 1)
            let initial = try XCTUnwrap(history.current.versions[version])
            let floorKey = try await initial.planarFace(normal: normal, offset: opensAtStart ? 5 - height : 5, geometry: service)
            func check(_ part: PartEvaluation, wall: Double, floor: Double) async throws {
                XCTAssertEqual(part.active, [source.id: version]); XCTAssertEqual(part.states[shell.id], .valid)
                let body = try XCTUnwrap(part.versions[version])
                let properties = body.scene.properties, cavityArea = (40 - 2 * wall) * (30 - 2 * wall)
                XCTAssertEqual(properties.solidCount, 1)
                XCTAssertEqual(simd_length(properties.minimum), 0, accuracy: 1e-8)
                assertDistance(properties.maximum, SIMD3(40, 30, height), accuracy: 1e-8)
                XCTAssertEqual(properties.volume, 1_200 * height - cavityArea * (height - floor), accuracy: 1e-7)
                let floorPlane = try await service.plane(ofFace: floorKey, on: body.scene.solid)
                assertDistance(floorPlane.normal, normal, accuracy: 1e-8)
                XCTAssertEqual(floorPlane.origin.z, opensAtStart ? height - floor : floor, accuracy: 1e-8)
                let (floorArea, _) = try await service.measure(body.scene.solid, key: floorKey, kind: .area)
                XCTAssertEqual(floorArea, cavityArea, accuracy: 1e-7)
            }
            try await check(history.current, wall: 2, floor: 5)
            try await edit(history) { $0.manifest.setParameters(try [length("wall", 13), length("floor", 5)]) }
            try await check(history.current, wall: 13, floor: 5)
            try await edit(history) { $0.manifest.setParameters(try [length("wall", 13), length("floor", 4)]) }
            try await check(history.current, wall: 13, floor: 4)
            history.undo()
            try await check(history.current, wall: 13, floor: 5)
            history.redo()
            try await check(history.current, wall: 13, floor: 4)
            let reopened = try await roundTrip(history, named: "Independent Floor.maccad")
            let savedShell = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == shell.id })
            XCTAssertEqual(savedShell.inputs, shell.inputs)
            XCTAssertEqual(savedShell.expressions, try capturedTestExpressions(expressions, in: reopened.package.manifest))
            XCTAssertEqual(savedShell.parameters, .shell(try .init(thickness: 13, floorThickness: 4)))
            try await check(reopened, wall: 13, floor: 4)
        }
    }

    @MainActor func testShellOffsetsFourUnequalRoundedCornersFromTheStartCap() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let draft = SketchDraft(entities: [.init(.line(Point2(3, 0), Point2(26, 0))),
            .init(.arc(center: Point2(26, 4), radius: 4, startAngle: 3 * .pi / 2, sweep: .pi / 2)),
            .init(.line(Point2(30, 4), Point2(30, 15))),
            .init(.arc(center: Point2(25, 15), radius: 5, startAngle: 0, sweep: .pi / 2)),
            .init(.line(Point2(25, 20), Point2(6, 20))),
            .init(.arc(center: Point2(6, 14), radius: 6, startAngle: .pi / 2, sweep: .pi / 2)),
            .init(.line(Point2(0, 14), Point2(0, 3))),
            .init(.arc(center: Point2(3, 3), radius: 3, startAngle: .pi, sweep: .pi / 2))
        ])
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: 10), to: history)
        let source = try firstBody(in: history)
        let opening = try XCTUnwrap(history.current.shellOpenings(for: source.version).start)
        let inputs = [FeatureInput.target(source.version), .face(source.version, opening)]
        let baseline = history.current.package.manifest
        let tooThick = Feature(.shell(try ShellParameters(thickness: 3)), inputs: inputs)
        try await assertGeometryFailure("The inset collapses the smallest corner radius.") {
            try await append(tooThick, to: history)
        } verify: { error in XCTAssertEqual(error.kind, .invalidInput); XCTAssertEqual(error.fields, [.amount]) }
        XCTAssertEqual(history.current.package.manifest, baseline)
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        let (result, shell) = try await addBody(.shell(try ShellParameters(thickness: 2, floorThickness: 4)), inputs: inputs, to: history)
        let cornerFraction = 1 - Double.pi / 4, exteriorArea = 600 - cornerFraction * (9 + 16 + 25 + 36)
        let interiorArea = 26 * 16 - cornerFraction * (1 + 4 + 9 + 16)
        XCTAssertEqual(result.version, BodyVersion(source.id, shell.id))
        XCTAssertEqual(result.scene.properties.solidCount, 1)
        XCTAssertEqual(simd_length(result.scene.properties.minimum), 0, accuracy: 1e-8)
        assertDistance(result.scene.properties.maximum, SIMD3(30, 20, 10), accuracy: 1e-8)
        XCTAssertEqual(source.scene.properties.volume, 10 * exteriorArea, accuracy: 1e-7)
        XCTAssertEqual(result.scene.properties.volume, 10 * exteriorArea - 6 * interiorArea, accuracy: 1e-7)
        let mesh = result.scene.mesh
        var floorCount = 0
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: result.scene.solid)
            if abs(plane.origin.z - 6) < 1e-8, plane.normal.z < -0.99 { floorCount += 1 }
        }
        XCTAssertEqual(floorCount, 1, "The start cap opens toward negative Z and leaves a floor at Z = 6.")
    }

    @MainActor func testEnclosureShellAcceptsARoundedRectangleDrawnAtAnAngle() async throws {
        let history = makeHistory(), turn = Double.pi / 6
        func point(_ x: Double, _ y: Double) -> Point2 { Point2(x * cos(turn) - y * sin(turn), x * sin(turn) + y * cos(turn)) }
        func corner(_ x: Double, _ y: Double, _ start: Double) -> SketchEntity {
            SketchEntity(.arc(center: point(x, y), radius: 4, startAngle: start + turn, sweep: .pi / 2))
        }
        let sketch = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.line(point(4, 0), point(26, 0))), corner(26, 4, 3 * .pi / 2),
            SketchEntity(.line(point(30, 4), point(30, 16))), corner(26, 16, 0),
            SketchEntity(.line(point(26, 20), point(4, 20))), corner(4, 16, .pi / 2),
            SketchEntity(.line(point(0, 16), point(0, 4))), corner(4, 4, .pi)
        ]))
        try await append([sketch, .extrude(sketch.id, distance: 10)], to: history)
        let stock = try firstBody(in: history), caps = history.current.shellOpenings(for: stock.version)
        let start = try XCTUnwrap(caps.start), end = try XCTUnwrap(caps.end), corners = 4 - Double.pi
        let volume = 10 * (600 - corners * 16) - 8 * (26 * 16 - corners * 4)
        let (hollow, shell) = try await addBody(.shell(try ShellParameters(thickness: 2)),
                                                inputs: [.target(stock.version), .face(stock.version, end)], to: history)
        assertSolid(hollow.scene.properties, volume: volume)
        let floor = try await hollow.planarFace(normal: SIMD3(0, 0, 1), offset: 2, geometry: geometry)
        let reopened = try await roundTrip(history), replayed = try firstBody(in: reopened)
        let plane = try await geometry.plane(ofFace: floor, on: replayed.scene.solid)
        XCTAssertEqual(plane.origin.z, 2, accuracy: 1e-6)
        try await editFeature(shell.id, in: history) { $0.inputs = [.target(stock.version), .face(stock.version, start)] }
        assertSolid(try firstBody(in: history).scene.properties, volume: volume)
    }

    @MainActor func testCircularShellKeepsItsBoreAndFloorHoleAfterStockEditsAndReopen() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy), center = Point2(7, -4), originalRadius = 10.0
        let editedRadius = 12.0, originalDepth = 14.0, editedDepth = 16.0, thickness = 2.0
        let outline = SketchEntity(.circle(center: center, radius: originalRadius))
        let draft = SketchDraft(entities: [outline]), sketch = Feature.sketch(draft)
        let extrusion = Feature.extrude(sketch.id, distance: originalDepth)
        try await append([sketch, extrusion], to: history)
        let source = try firstBody(in: history), cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let shell = try await add(.shell(try .init(thickness: thickness)), inputs: [.target(source.version), .face(source.version, cap)], to: history)
        let shellVersion = BodyVersion(source.id, shell.id)
        let firstShell = try XCTUnwrap(history.current.versions[shellVersion]), mesh = firstShell.scene.mesh
        var openingKey: String?
        var floorKey: String?
        for ordinal in mesh.planarFaceKeys {
            let key = try XCTUnwrap(mesh.faceReferences[ordinal])
            let plane = try await geometry.plane(ofFace: key, on: firstShell.scene.solid)
            guard plane.normal.z > 0.99 else { continue }
            if abs(plane.origin.z - originalDepth) <= 1e-8 { openingKey = key }
            if abs(plane.origin.z - thickness) <= 1e-8 { floorKey = key }
        }
        let opening = try XCTUnwrap(openingKey), floor = try XCTUnwrap(floorKey)
        let (openingArea, _) = try await geometry.measure(firstShell.scene.solid, key: opening, kind: .area)
        XCTAssertEqual(openingArea, .pi * (originalRadius * originalRadius - pow(originalRadius - thickness, 2)), accuracy: 1e-7)
        var boreKey: String?
        for (ordinal, key) in mesh.faceReferences where !mesh.planarFaceKeys.contains(ordinal) {
            let diameter = try await geometry.diameter(of: firstShell.scene.solid, key: key, source: .face)
            if abs(diameter - 2 * (originalRadius - thickness)) <= 1e-8 { boreKey = key }
        }
        let bore = try XCTUnwrap(boreKey)
        func expectedVolume(radius: Double, depth: Double) -> Double {
            .pi * (radius * radius * depth - pow(radius - thickness, 2) * (depth - thickness))
        }
        func assertShell(_ result: PartEvaluation, radius: Double, depth: Double) async throws {
            let body = try XCTUnwrap(result.versions[shellVersion]), properties = body.scene.properties
            XCTAssertEqual(body.id, source.id); XCTAssertEqual(properties.solidCount, 1)
            assertDistance(properties.minimum, SIMD3(center.x - radius, center.y - radius, 0), accuracy: 1e-7)
            assertDistance(properties.maximum, SIMD3(center.x + radius, center.y + radius, depth), accuracy: 1e-7)
            XCTAssertEqual(properties.volume, expectedVolume(radius: radius, depth: depth), accuracy: 1e-6)
            let plane = try await geometry.plane(ofFace: floor, on: body.scene.solid)
            XCTAssertEqual(plane.origin.z, thickness, accuracy: 1e-8)
            XCTAssertEqual(plane.normal.z, 1, accuracy: 1e-8)
            let (floorArea, _) = try await geometry.measure(body.scene.solid, key: floor, kind: .area)
            XCTAssertEqual(floorArea, .pi * pow(radius - thickness, 2), accuracy: 1e-7)
            let diameter = try await geometry.diameter(of: body.scene.solid, key: bore, source: .face)
            XCTAssertEqual(diameter, 2 * (radius - thickness), accuracy: 1e-8)
        }
        try await assertShell(history.current, radius: originalRadius, depth: originalDepth)
        let floorFrame = try await geometry.frame(of: floor, on: firstShell.scene.solid)
        let drill = try await add(.hole(try .init(frame: floorFrame, center: center, diameter: 3, depth: .throughAll)),
                            inputs: [.target(shellVersion), .face(shellVersion, floor)], to: history)
        let drilledVersion = BodyVersion(source.id, drill.id)
        func assertDrilled(_ result: PartEvaluation, radius: Double, depth: Double) throws {
            XCTAssertEqual(result.active, [source.id: drilledVersion])
            assertValid(result, sketch.id, extrusion.id, shell.id, drill.id)
            let body = try XCTUnwrap(result.versions[drilledVersion]), holeVolume = Double.pi * pow(1.5, 2) * thickness
            XCTAssertEqual(body.scene.properties.volume, expectedVolume(radius: radius, depth: depth) - holeVolume, accuracy: 1e-6)
        }
        try assertDrilled(history.current, radius: originalRadius, depth: originalDepth)
        var resized = history.current.package, enlargedDraft = draft
        enlargedDraft.entities[0].curve = .circle(center: center, radius: editedRadius)
        let sketchIndex = try XCTUnwrap(resized.manifest.features.firstIndex { $0.id == sketch.id })
        resized.manifest.features[sketchIndex].parameters = .sketch(.init(frame: frame, draft: enlargedDraft))
        let candidate = try await history.prepare(resized, editing: sketch.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        try history.commit(candidate)
        try assertDrilled(history.current, radius: editedRadius, depth: originalDepth)
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: editedDepth)) }
        history.undo()
        try assertDrilled(history.current, radius: editedRadius, depth: originalDepth)
        history.redo()
        try assertDrilled(history.current, radius: editedRadius, depth: editedDepth)
        let reopened = try await roundTrip(history, named: "Circular Enclosure.maccad")
        try await assertShell(reopened, radius: editedRadius, depth: editedDepth)
        try assertDrilled(reopened, radius: editedRadius, depth: editedDepth)
    }

    @MainActor func testObroundShellKeepsTheRotatedOutlineAndRejectsItsCollapsedCavity() async throws {
        let history = makeHistory(), radius = 6.0, centerDistance = 24.0, depth = 14.0, thickness = 2.0
        let angle = Double.pi / 7, direction = Point2(cos(angle), sin(angle))
        let offset = radius * Point2(-direction.y, direction.x), first = Point2(-4, 3)
        let second = first + centerDistance * direction
        let draft = SketchDraft(entities: [.init(.line(first - offset, second - offset)),
            .init(.arc(center: second, radius: radius, startAngle: angle - .pi / 2, sweep: .pi)),
            .init(.line(second + offset, first + offset)),
            .init(.arc(center: first, radius: radius, startAngle: angle + .pi / 2, sweep: .pi))
        ])
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: depth), to: history)
        let source = try firstBody(in: history)
        let cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).start)
        let inputs: [FeatureInput] = [.target(source.version), .face(source.version, cap)]
        let before = history.current.package.manifest
        let collapse = Feature(.shell(try .init(thickness: radius)), inputs: inputs)
        try await assertGeometryFailure("A wall equal to the end radius consumes the cavity.") {
            try await append(collapse, to: history)
        } verify: { error in
            XCTAssertEqual(error.kind, .invalidInput); XCTAssertEqual(error.fields, [.amount])
        }
        XCTAssertEqual(history.current.package.manifest, before)
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        let (result, shell) = try await addBody(.shell(try .init(thickness: thickness)), inputs: inputs, to: history)
        let properties = result.scene.properties, sourceBounds = source.scene.properties
        func obroundArea(_ radius: Double) -> Double { 2 * radius * centerDistance + .pi * radius * radius }
        let exterior = obroundArea(radius), interior = obroundArea(radius - thickness)
        XCTAssertEqual(result.version, BodyVersion(source.id, shell.id)); XCTAssertEqual(properties.solidCount, 1)
        assertBoundsDistance(properties, min: sourceBounds.minimum, max: sourceBounds.maximum, accuracy: 1e-7)
        XCTAssertEqual(properties.volume, depth * exterior - (depth - thickness) * interior, accuracy: 1e-6)
        for (height, area) in [(depth / 2, exterior - interior), (depth - thickness / 2, exterior)] {
            let section = try await geometry.section(of: result.scene.solid, origin: SIMD3(0, 0, height), normal: SIMD3(0, 0, 1))
            XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
        }
        let mesh = result.scene.mesh
        var floorCount = 0
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await geometry.plane(ofFace: key, on: result.scene.solid)
            if abs(plane.origin.z - (depth - thickness)) < 1e-8, plane.normal.z < -0.99 {
                let (area, _) = try await geometry.measure(result.scene.solid, key: key, kind: .area)
                XCTAssertEqual(area, interior, accuracy: 1e-6)
                floorCount += 1
            }
        }
        XCTAssertEqual(floorCount, 1, "The start-cap cavity leaves one obround floor below the opposite cap.")
    }

    @MainActor func testShellRejectsAnAnnularExtrusionWithoutReplacingTheSource() async throws {
        let history = makeHistory()
        let draft = SketchDraft(entities: [.init(.circle(center: .zero, radius: 12)),.init(.circle(center: .zero, radius: 5))])
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: 14), to: history)
        let source = try firstBody(in: history), cap = try XCTUnwrap(history.current.shellOpenings(for: source.version).end)
        let before = history.current.package.manifest
        let shell = Feature(.shell(try .init(thickness: 2)), inputs: [.target(source.version), .face(source.version, cap)])
        try await assertGeometryFailure("A cap with an inner loop cannot be opened as a single shell cavity.") {
            try await append(shell, to: history)
        } verify: { error in
            XCTAssertEqual(error.kind, .unsupportedTopology); XCTAssertEqual(error.fields, [.target])
        }
        XCTAssertEqual(history.current.package.manifest, before)
        XCTAssertEqual(history.current.active, [source.id: source.version])
        XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
    }

    @MainActor func testShellRejectsInvalidThicknessAndSideFaceWithoutChangingTheSolid() async throws {
        let history = makeHistory()
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(30, 20)))),
                             inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(sketch.id, distance: 8), to: history)
        let source = try firstBody(in: history), baseline = history.current.package.manifest
        for thickness in [0, -1, Double.infinity] {
            XCTAssertThrowsError(try ShellParameters(thickness: thickness)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.amount])
            }
        }
        let openings = history.current.shellOpenings(for: source.version), start = try XCTUnwrap(openings.start)
        let end = try XCTUnwrap(openings.end), mesh = source.scene.mesh
        let side = try XCTUnwrap(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }.first { $0 != start && $0 != end })
        let invalid: [(face: String, wall: Double, floor: Double?, kind: GeometryFailure.Kind, field: ModelInputError.Field)] = [
            (end, 8, nil, .invalidInput, .amount),
            (end, 2, 8, .invalidInput, .floorThickness), (side, 2, nil, .unsupportedTopology, .support)
        ]
        for input in invalid {
            let shell = Feature(.shell(try ShellParameters(thickness: input.wall, floorThickness: input.floor)),
                                inputs: [.target(source.version), .face(source.version, input.face)])
            try await assertGeometryFailure("Expected the invalid Shell request to fail.") {
                try await append(shell, to: history)
            } verify: { error in XCTAssertEqual(error.kind, input.kind); XCTAssertEqual(error.fields, [input.field]) }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertEqual(history.current.active, [source.id: source.version])
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }
        let valid = try await add(.shell(try ShellParameters(thickness: 2)),
                            inputs: [.target(source.version), .face(source.version, end)], to: history)
        XCTAssertEqual(history.current.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(history.current.active, [source.id: BodyVersion(source.id, valid.id)])
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 2_304, accuracy: 1e-7)
    }

    @MainActor func testPartingDraftKeepsTheInteriorSectionAcrossStockEditsAndReopen() async throws {
        let history = makeHistory()
        let (source, extrusion) = try await makeStock(in: history, size: Point2(60, 40), thickness: 20)
        let neutral = try await source.planarFace(normal: [0, 0, -1], offset: 0, geometry: geometry)
        let wall = try await source.planarFace(normal: [1, 0, 0], offset: 60, geometry: geometry)
        let angle = Double.pi / 36
        XCTAssertThrowsError(try DraftParameters(angle: angle, partingDepth: 0))
        let draft = try await add(.draft(try DraftParameters(angle: angle, partingDepth: 4)),
                                  inputs: [.target(source.version), .face(source.version, neutral), .face(source.version, wall)], to: history)
        func verify(_ evaluation: PartEvaluation, height: Double) async throws {
            assertValid(evaluation, draft.id)
            let body = try firstBody(in: evaluation)
            XCTAssertEqual(body.id, source.id)
            let loss = 20 * tan(angle) * (16 + (height - 4) * (height - 4))
            assertSolid(body.scene.properties, volume: 2400 * height - loss, volumeAccuracy: 1e-5)
            for z in [2.0, 4, height - 2] {
                let section = try await geometry.section(of: body.scene.solid, origin: SIMD3(0, 0, z), normal: [0, 0, 1])
                XCTAssertEqual(try XCTUnwrap(section).area, 40 * (60 - abs(z - 4) * tan(angle)), accuracy: 1e-5)
            }
        }
        try await verify(history.current, height: 20)
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 14)) }
        let reopened = try await roundTrip(history)
        try await verify(reopened, height: 14)
    }

    @MainActor func testDraftFacesTapersBoxAndKeepsNeutralHoleThroughEditsAndReopen() async throws {
        let history = makeHistory(), width = 40.0, depth = 30.0
        let (source, extrusion) = try await makeStock(in: history, size: Point2(width, depth), thickness: 15)
        let down = SIMD3<Double>(0, 0, -1)
        let neutral = try await source.planarFace(normal: down, offset: 0, geometry: geometry)
        let ordinals = try await geometry.draftWallOrdinals(of: source.scene.solid, neutral: neutral)
        XCTAssertEqual(ordinals.count, 4)
        let walls = try ordinals.map { try XCTUnwrap(source.scene.mesh.faceReferences[$0]) }
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("taper", unit: .mm))
        let draft = Feature(.draft(try DraftParameters(angle: .pi / 36)),
                            inputs: [.target(source.version), .face(source.version, neutral)] + walls.map { .face(source.version, $0) },
                            expressions: [expression])
        let draftVersion = BodyVersion(source.id, draft.id)
        func taper(_ degrees: Int) throws -> DocumentParameter {
            .init(name: "taper", kind: .angle, formula: try ParameterFormula("\(degrees) deg", unit: .mm))
        }
        func verifyDraft(_ result: PartEvaluation, height: Double, angle: Double) async throws -> Double {
            let drafted = try XCTUnwrap(result.versions[draftVersion])
            let slope = tan(angle), volume = (width * depth * height) - ((width + depth) * slope * height * height)
                + (4.0 / 3.0) * slope * slope * height * height * height
            XCTAssertEqual(drafted.id, source.id)
            assertSolid(drafted.scene.properties, volume: volume, volumeAccuracy: 1e-6)
            let neutralKey = try await drafted.planarFace(normal: down, offset: 0, geometry: geometry)
            XCTAssertEqual(neutralKey, neutral)
            let (neutralArea, _) = try await geometry.measure(drafted.scene.solid, key: neutralKey, kind: .area)
            XCTAssertEqual(neutralArea, width * depth, accuracy: 1e-7)
            let farCap = try await drafted.planarFace(normal: -down, offset: height, geometry: geometry)
            let (farArea, _) = try await geometry.measure(drafted.scene.solid, key: farCap, kind: .area)
            XCTAssertEqual(farArea, (width - 2 * slope * height) * (depth - 2 * slope * height), accuracy: 1e-7)
            return volume
        }
        try await edit(history, editing: draft.id) {
            $0.manifest.setParameters(try [taper(5)])
            $0.manifest.features.append(draft)
        }
        XCTAssertEqual(history.current.active, [source.id: draftVersion])
        let initialVolume = try await verifyDraft(history.current, height: 15, angle: .pi / 36)
        let drafted = try XCTUnwrap(history.current.versions[draftVersion])
        let frame = try await geometry.frame(of: neutral, on: drafted.scene.solid)
        let towardCenter = SIMD3(width / 2, depth / 2, 0) - frame.origin
        let center = Point2(simd_dot(towardCenter, frame.xDirection), simd_dot(towardCenter, frame.yDirection))
        let hole = try await add(.hole(try .init(frame: frame, center: center, diameter: 2, depth: .throughAll)),
                           inputs: [.target(draftVersion), .face(draftVersion, neutral)], to: history)
        let holeVersion = BodyVersion(source.id, hole.id)
        func verifyHole(_ result: PartEvaluation, draftVolume: Double, height: Double) throws {
            XCTAssertEqual(result.active, [source.id: holeVersion])
            assertValid(result, draft.id, hole.id)
            let drilled = try XCTUnwrap(result.versions[holeVersion])
            XCTAssertEqual(drilled.scene.properties.volume, draftVolume - .pi * height, accuracy: 1e-6)
            XCTAssertEqual(result.package.manifest.features.first { $0.id == hole.id }?.inputs, hole.inputs)
        }
        try verifyHole(history.current, draftVolume: initialVolume, height: 15)
        try await editFeature(extrusion.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 20)) }
        let raisedVolume = try await verifyDraft(history.current, height: 20, angle: .pi / 36)
        try verifyHole(history.current, draftVolume: raisedVolume, height: 20)
        try await setParameters(try [taper(-7)], in: history, checkDownstream: true)
        let expandedVolume = try await verifyDraft(history.current, height: 20, angle: -.pi * 7 / 180)
        try verifyHole(history.current, draftVolume: expandedVolume, height: 20)
        history.undo()
        try verifyHole(history.current, draftVolume: raisedVolume, height: 20)
        history.redo()
        try verifyHole(history.current, draftVolume: expandedVolume, height: 20)
        let reopened = try await roundTrip(history, named: "Drafted Box.maccad")
        let reopenedVolume = try await verifyDraft(reopened, height: 20, angle: -.pi * 7 / 180)
        try verifyHole(reopened, draftVolume: reopenedVolume, height: 20)
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == draft.id })
        XCTAssertEqual(saved.inputs, draft.inputs)
        XCTAssertEqual(saved.expressions, try capturedTestExpressions([expression], in: reopened.package.manifest))
        XCTAssertEqual(saved.outputs, [FeatureOutput(source.id, .update, "target/\(source.id)")])
    }

    @MainActor func testDraftFacesRepairsAWallThatBecomesIneligibleOnReplay() async throws {
        let stockSize = Point2(30, 20), height = 12.0
        let (history, stock, _) = try await makeStockHistory(size: stockSize, thickness: height)
        let neutral = try await stock.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: geometry)
        let left = try await stock.planarFace(normal: SIMD3(-1, 0, 0), offset: 0, geometry: geometry)
        let right = try await stock.planarFace(normal: SIMD3(1, 0, 0), offset: stockSize.x, geometry: geometry)
        let firstAngle = Double.pi / 36, secondAngle = Double.pi / 24
        let first = try await add(.draft(try .init(angle: firstAngle)),
                                  inputs: [.target(stock.version), .face(stock.version, neutral), .face(stock.version, left)],
                                  name: "First Draft", to: history)
        let firstBody = try bodyFor(first.id, in: history)
        let second = try await add(.draft(try .init(angle: secondAngle)),
                                   inputs: [.target(firstBody.version), .face(firstBody.version, neutral), .face(firstBody.version, right)],
                                   name: "Draft to Repair", to: history)
        let secondVersion = BodyVersion(stock.id, second.id)
        XCTAssertEqual(history.current.active[stock.id], secondVersion)

        let movedWall = try await editFeature(first.id, in: history) { $0.inputs[2] = .face(stock.version, right) }
        XCTAssertEqual(movedWall.downstreamProblems.map(\.id), [second.id])
        assertBlocked(movedWall.result, feature: second.id, fields: [.faces])
        XCTAssertTrue(movedWall.result.blockedInput(for: second.id)?.message.contains("Draft wall 1") == true)
        XCTAssertEqual(movedWall.result.blockingReference(for: second.id),
                       BlockingReference(featureID: first.id, field: .faces, reason: .missingReference))
        XCTAssertEqual(movedWall.result.blockedInputIndex(for: second.id), 0)
        XCTAssertEqual(movedWall.result.active[stock.id], firstBody.version)
        let upstream = try XCTUnwrap(movedWall.result.versions[firstBody.version])
        let nowTapered = try await geometry.plane(ofFace: right, on: upstream.scene.solid)
        XCTAssertGreaterThan(abs(nowTapered.normal.z), 0.01, "The saved wall resolves, but is no longer perpendicular.")

        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        document.selectFeature(second.id)
        document.editSelected()
        try await waitUntil { document.command?.draftWallChoices.isEmpty == false }
        XCTAssertEqual(document.command?.draftNeutral, neutral); XCTAssertEqual(document.inputIssue?.fields, [.faces])
        XCTAssertFalse(document.command?.draftWallChoices.contains(right) ?? true)
        XCTAssertTrue(document.command?.draftWallChoices.contains(left) == true)
        await document.applyCommand { $0.draftWalls = [left] }
        XCTAssertEqual(document.part.active[stock.id], secondVersion)
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(firstBody.version), .face(firstBody.version, neutral),
                                                          .face(firstBody.version, left)])
        let expected = height * stockSize.x * stockSize.y - stockSize.y * height * height / 2 * (tan(firstAngle) + tan(secondAngle))
        assertSolid(try document.firstBody().scene.properties, volume: expected, volumeAccuracy: 1e-7)
        document.undo()
        assertBlocked(document.part, feature: second.id, fields: [.faces])
        document.redo()
        let reopened = try await saveAndReopenDocument(document, named: "Repaired Draft Walls.maccad").document
        XCTAssertEqual(reopened.part.active[stock.id], secondVersion)
        assertSolid(try reopened.firstBody().scene.properties, volume: expected, volumeAccuracy: 1e-7)
    }

    @MainActor func testDraftFacesTapersCylinderAndRejectsInvalidInputsWithoutReplacingSource() async throws {
        let history = makeHistory(), radius = 6.0, height = 18.0
        let profile = SketchDraft(entities: [SketchEntity(.circle(center: Point2(7, 4), radius: radius))])
        let sketch = try await add(Feature.sketch(profile), to: history)
        try await append(Feature.extrude(sketch.id, distance: height), to: history)
        let source = try firstBody(in: history), baseline = history.current.package.manifest, up = SIMD3<Double>(0, 0, 1)
        let neutral = try await source.planarFace(normal: up, offset: height, geometry: geometry)
        let bottom = try await source.planarFace(normal: -up, offset: 0, geometry: geometry)
        let ordinals = try await geometry.draftWallOrdinals(of: source.scene.solid, neutral: neutral)
        XCTAssertEqual(ordinals.count, 1)
        let ordinal = try XCTUnwrap(ordinals.first), wall = try XCTUnwrap(source.scene.mesh.faceReferences[ordinal])
        XCTAssertFalse(source.scene.mesh.planarFaceKeys.contains(ordinal))
        for angle in [0, Double.pi / 4, -Double.pi / 4, Double.infinity] {
            XCTAssertThrowsError(try DraftParameters(angle: angle)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.amount])
            }
        }
        let angle = Double.pi / 36
        let invalid: [(walls: [String], angle: Double)] = [([bottom], angle), ([wall, wall], angle), ([wall], .pi / 7)]
        for input in invalid {
            try await assertGeometryFailure("Expected the invalid draft to fail.") { _ = try await geometry.draft(source.scene.solid, neutral: neutral, walls: input.walls, angle: input.angle, id: CADID()) } verify: { XCTAssertFalse($0.message.isEmpty) }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }
        let draft = try await add(.draft(try DraftParameters(angle: angle)),
                            inputs: [.target(source.version), .face(source.version, neutral), .face(source.version, wall)], to: history)
        XCTAssertEqual(history.current.active, [source.id: BodyVersion(source.id, draft.id)])
        let tapered = try firstBody(in: history), farRadius = radius - height * tan(angle)
        let frustumVolume = .pi * height / 3 * (radius * radius + radius * farRadius + farRadius * farRadius)
        assertSolid(tapered.scene.properties, volume: frustumVolume, volumeAccuracy: 1e-6)
        let base = try await tapered.planarFace(normal: up, offset: height, geometry: geometry)
        let end = try await tapered.planarFace(normal: -up, offset: 0, geometry: geometry)
        let (baseArea, _) = try await geometry.measure(tapered.scene.solid, key: base, kind: .area)
        let (endArea, _) = try await geometry.measure(tapered.scene.solid, key: end, kind: .area)
        XCTAssertEqual(base, neutral); XCTAssertEqual(baseArea, .pi * radius * radius, accuracy: 1e-7)
        XCTAssertEqual(endArea, .pi * farRadius * farRadius, accuracy: 1e-7)
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openCopy(PartPackage(manifest: baseline)).value
        document.selectBody(source.id)
        document.beginCommand(.draft)
        document.toggleModelPlaneFacePicking()
        document.selectCurrent(.init(kind: .face, version: source.version, key: neutral))
        try await waitUntil(iterations: 300) { document.command?.draftNeutral != nil }
        XCTAssertEqual(document.command?.draftWallChoices, [wall])
        document.toggleDraftWallPicking()
        document.selectCurrent(.init(kind: .face, version: source.version, key: wall))
        document.toggleDraftWallPicking()
        await document.previewCommand { $0.amount = "5" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid taper.")
        let settled = try document.firstPreviewBody()
        XCTAssertEqual(settled.scene.properties.volume, frustumVolume, accuracy: 1e-6)

        document.toggleDraftWallPicking()
        XCTAssertNil(document.preview); XCTAssertEqual(document.visibleGeometry.map(\.version), [source.version])
        document.toggleDraftWallPicking()
        XCTAssertFalse(document.isWorking); XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)

        document.toggleDraftWallPicking()
        document.toggleDraftWall(wall)
        XCTAssertEqual(document.command?.draftWalls, []); XCTAssertNil(document.preview)
        document.cancelCommand()
        XCTAssertFalse(document.isWorking); XCTAssertEqual(document.command?.draftWalls, [wall])
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)

        document.toggleDraftWallPicking()
        document.toggleDraftWall(wall)
        document.toggleDraftWallPicking()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.faces])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)

        document.toggleDraftWallPicking()
        document.toggleDraftWall(wall)
        document.changeCommand { $0.amount = "6" }
        document.toggleDraftWallPicking()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The new angle needs its own result.")
        let revised = try document.firstPreviewBody()
        XCTAssertLessThan(revised.scene.properties.volume, frustumVolume)

        document.toggleDraftWallPicking()
        document.toggleDraftWall(wall)
        document.changeCommand { $0.amount = "7" }
        document.cancelCommand()
        XCTAssertFalse(document.canApplyPreview, "Restoring the wall cannot validate a preview for the old angle.")
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.draftWalls, [wall]); XCTAssertTrue(document.canApplyPreview)
        let updated = try document.firstPreviewBody()
        XCTAssertLessThan(updated.scene.properties.volume, revised.scene.properties.volume)

        await document.changeAndWait { $0.amount = "25" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertNotNil(document.error)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === updated.scene.solid)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
    }

    @MainActor func testSplitRetainsBothEditableBodiesAndTheirCapReferencesAfterReopen() async throws {
        let history = makeHistory()
        let source = ImportedPart(bodyId: CADID(), partKey: "Stock", payload: CADID(), rgba: [0.2, 0.4, 0.8, 1])
        let solid = try await geometry.box(width: 60, depth: 40, height: 8)
        let payload = try await geometry.encodeBRep(solid)
        let provenance = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let imported = Feature(.importSTEP("Stock.step", [source]), inputs: [],
                               outputs: [FeatureOutput(source.bodyId, .create, provenance)])
        let seed = BodyVersion(source.bodyId, imported.id), original = BodyRecord(id: source.bodyId, name: "Stock")
        let expression = FeatureExpression(field: .amount, formula: try ParameterFormula("parting_line", unit: .mm))
        let split = Feature(.bodySplit(try .init(offset: 25)), inputs: [.target(seed), .datum(.yz)], expressions: [expression])
        func offset(_ value: Int) throws -> DocumentParameter {
            .init(name: "parting_line", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        try await edit(history, editing: imported.id) {
            $0.manifest.features = [imported]
            $0.manifest.bodies = [original]
            $0.manifest.payloads = [PayloadRecord(path: source.payloadPath, bytes: payload)]
            $0.manifest.setParameters(try [offset(25)])
            $0.geometry[source.payloadPath] = payload
        }
        try await append(split, to: history)
        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == seed.bodyId })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.id != seed.bodyId })
        let active = [negative.id: negative.version, positive.id: positive.version]
        XCTAssertEqual(negative.version, BodyVersion(seed.bodyId, split.id))
        XCTAssertEqual(positive.version.featureId, split.id); XCTAssertEqual(history.current.active, active)
        XCTAssertEqual(negative.rgba, source.rgba); XCTAssertEqual(positive.rgba, source.rgba)
        XCTAssertEqual(negative.scene.properties.solidCount, 1)
        XCTAssertEqual(positive.scene.properties.solidCount, 1)
        XCTAssertEqual(negative.scene.properties.volume, 8_000, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.volume, 11_200, accuracy: 1e-8)
        XCTAssertEqual(negative.scene.properties.maximum.x, 25, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.minimum.x, 25, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.active, [seed.bodyId: seed])
        history.redo()
        XCTAssertEqual(history.current.active, active)
        var caps: [Feature] = []
        for (body, outward) in [(negative, 1.0), (positive, -1.0)] {
            let mesh = body.scene.mesh
            for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
                let frame = try await geometry.frame(of: key, on: body.scene.solid)
                guard frame.normal.x * outward > 0.99, abs(frame.origin.x - 25) < 1e-8 else { continue }
                let draft = try SketchDraft.rectangle(Point2(1, 1), Point2(2, 2))
                let cap = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.face(body.version, key)], to: history)
                caps.append(cap)
                break
            }
        }
        XCTAssertEqual(caps.count, 2)
        let namedPositive = BodyRecord(id: positive.id, name: "Positive half", visible: false)
        try await edit(history, checkDownstream: true) {
            let copyIndex = try XCTUnwrap($0.manifest.bodies.firstIndex { $0.id == positive.id })
            $0.manifest.bodies[copyIndex] = namedPositive; $0.manifest.setParameters(try [offset(35)])
        }
        let reopened = try await roundTrip(history, named: "Split Stock.maccad")
        XCTAssertEqual(reopened.active, active); XCTAssertEqual(reopened.visibleBodies.map(\.id), [original.id])
        XCTAssertTrue(reopened.package.manifest.bodies.contains(original))
        XCTAssertTrue(reopened.package.manifest.bodies.contains(namedPositive))
        let rebuiltNegative = try XCTUnwrap(reopened.versions[negative.version])
        let rebuiltPositive = try XCTUnwrap(reopened.versions[positive.version])
        XCTAssertEqual(rebuiltNegative.rgba, source.rgba); XCTAssertEqual(rebuiltPositive.rgba, source.rgba)
        XCTAssertEqual(rebuiltNegative.scene.properties.volume, 11_200, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.volume, 8_000, accuracy: 1e-8)
        for cap in caps {
            XCTAssertEqual(reopened.states[cap.id], .valid)
            let frame = try XCTUnwrap(reopened.sketches[cap.id]?.frame)
            XCTAssertEqual(frame.origin.x, 35, accuracy: 1e-8)
        }
        let record = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == split.id })
        XCTAssertEqual(record.expressions, try capturedTestExpressions([expression], in: reopened.package.manifest))
        XCTAssertEqual(Set(record.outputs.map(\.bodyId)), Set([negative.id, positive.id]))
        XCTAssertEqual(record.outputs.first { $0.bodyId == negative.id }?.disposition, .update)
        XCTAssertEqual(record.outputs.first { $0.bodyId == positive.id }?.disposition, .create)
    }

    @MainActor func testSplitKeepSidesRestoresDormantBodiesAndTheirOwnDownstreamReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service), color = [0.2, 0.4, 0.8, 1.0]
        let stock = try await service.box(width: 60, depth: 40, height: 8)
        let (source, _) = try await addImportedBody(stock, name: "Stock", rgba: color, to: history, geometry: service)
        XCTAssertTrue(try history.setBodyAppearance(.anodizedBlue, for: source.bodyId))
        let formula = try ParameterFormula("parting_line", unit: .mm)
        func offset(_ value: Int) throws -> DocumentParameter {
            .init(name: "parting_line", kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
        }
        try await setParameters([offset(25)], in: history)
        let split = try await add(.bodySplit(.init(offset: 25, result: .keepNegative)), inputs: [.target(source), .datum(.yz)],
                                  expressions: [.init(field: .amount, formula: formula)], to: history)
        let negative = BodyVersion(source.bodyId, split.id)
        let reservedOutputs = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == split.id }).outputs
        let positive = BodyVersion(try XCTUnwrap(reservedOutputs.first { $0.disposition == .create }).bodyId, split.id)
        XCTAssertEqual(history.current.active, [negative.bodyId: negative])
        XCTAssertEqual(history.current.package.manifest.bodies.first { $0.id == positive.bodyId }?.appearance, .anodizedBlue)
        XCTAssertNil(history.current.versions[positive])
        try await editFeature(split.id, in: history, checkDownstream: true) { $0.parameters = .bodySplit(try .init(offset: 25)) }

        func capSketch(on version: BodyVersion, normal: SIMD3<Double>) async throws -> Feature {
            let body = try XCTUnwrap(history.current.versions[version])
            let key = try await body.planarFace(normal: normal, offset: 25 * normal.x, geometry: service)
            let frame = try await service.frame(of: key, on: body.scene.solid)
            return try await add(.sketch(.init(frame: frame, draft: try .rectangle(Point2(1, 1), Point2(2, 2)))),
                                 inputs: [.face(version, key)], to: history)
        }
        let negativeSketch = try await capSketch(on: negative, normal: SIMD3(1, 0, 0))
        let positiveSketch = try await capSketch(on: positive, normal: SIMD3(-1, 0, 0))
        let negativeMove = try await add(.transform(.init(translation: SIMD3(0, 0, -12))), inputs: [.target(negative)], to: history)
        let positiveMove = try await add(.transform(.init(translation: SIMD3(0, 0, 12))), inputs: [.target(positive)], to: history)
        let unrelatedSketch = try await add(Feature.rectSketch(Point2(80, 0), Point2(90, 10)), to: history)
        let unrelated = try await add(Feature.extrude(unrelatedSketch.id, distance: 4), to: history)
        let unrelatedBody = try bodyFor(unrelated.id, in: history)
        let dormantPositive = BodyRecord(id: positive.bodyId, name: "Positive offcut", visible: false)
        try await edit(history, checkDownstream: true) { package in
            let index = try XCTUnwrap(package.manifest.bodies.firstIndex { $0.id == positive.bodyId })
            package.manifest.bodies[index] = dormantPositive
        }

        func check(_ result: PartEvaluation, keep mode: BodySplitParameters.Result, at x: Double) throws {
            let saved = try XCTUnwrap(result.package.manifest.features.first { $0.id == split.id })
            XCTAssertEqual(saved.parameters, .bodySplit(try .init(offset: x, result: mode)))
            XCTAssertEqual(saved.outputs, reservedOutputs)
            XCTAssertTrue(result.package.manifest.bodies.contains(dormantPositive))
            XCTAssertEqual(result.active[unrelatedBody.id], unrelatedBody.version)
            let branches = [(negative, negativeSketch, negativeMove, mode != .keepPositive, x * 40 * 8),
                            (positive, positiveSketch, positiveMove, mode != .keepNegative, (60 - x) * 40 * 8)]
            for (version, sketch, move, kept, volume) in branches {
                XCTAssertEqual(result.package.manifest.features.first { $0.id == sketch.id }?.inputs, sketch.inputs)
                XCTAssertEqual(result.package.manifest.features.first { $0.id == move.id }?.inputs, [.target(version)])
                if kept {
                    let body = try XCTUnwrap(result.versions[version])
                    XCTAssertEqual(body.rgba, color)
                    XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-7)
                    XCTAssertEqual(result.states[sketch.id], .valid)
                    let frame = try XCTUnwrap(result.sketches[sketch.id]?.frame)
                    XCTAssertEqual(frame.origin.x, x, accuracy: 1e-7)
                    XCTAssertEqual(frame.normal.x, version == negative ? 1 : -1, accuracy: 1e-7)
                    XCTAssertEqual(result.active[version.bodyId], BodyVersion(version.bodyId, move.id))
                } else {
                    XCTAssertNil(result.versions[version]); XCTAssertNil(result.active[version.bodyId])
                    for id in [sketch.id, move.id] {
                        guard case .blocked(let reason) = result.states[id] else { return XCTFail("Expected a discarded split side to be blocked.") }
                        XCTAssertTrue(reason.contains(mode.title), reason)
                        XCTAssertEqual(result.blockingReference(for: id)?.featureID, split.id)
                    }
                }
            }
        }

        try check(history.current, keep: .both, at: 25)
        let positiveOnly = try await prepareFeatureEdit(split.id, in: history) {
            $0.parameters = .bodySplit(try .init(offset: 25, result: .keepPositive))
        }
        XCTAssertEqual(Set(positiveOnly.downstreamProblems.map(\.id)), Set([negativeSketch.id, negativeMove.id]))
        try history.commit(positiveOnly)
        try check(history.current, keep: .keepPositive, at: 25)
        try await setParameters([offset(30)], in: history, checkDownstream: true)
        try check(history.current, keep: .keepPositive, at: 30)

        let negativeOnly = try await prepareFeatureEdit(split.id, in: history) {
            $0.parameters = .bodySplit(try .init(offset: 30, result: .keepNegative))
        }
        XCTAssertEqual(Set(negativeOnly.downstreamProblems.map(\.id)), Set([positiveSketch.id, positiveMove.id]))
        try history.commit(negativeOnly)
        try check(history.current, keep: .keepNegative, at: 30)
        history.undo()
        try check(history.current, keep: .keepPositive, at: 30)
        history.redo()
        try check(history.current, keep: .keepNegative, at: 30)
        let reopened = try await roundTrip(history, named: "Single Split Side.maccad")
        try check(reopened, keep: .keepNegative, at: 30)
        history.open(reopened)
        try await editFeature(split.id, in: history, checkDownstream: true) { $0.parameters = .bodySplit(try .init(offset: 30)) }
        try check(history.current, keep: .both, at: 30)
    }

    @MainActor func testSplitPositiveInsertionLeavesTheOriginalConsumerRepairable() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let consumer = try await add(.transform(.init(translation: SIMD3(0, 0, 5))), inputs: [.target(stock.version)], to: history)
        let split = Feature(.bodySplit(try .init(offset: 25, result: .keepPositive)), inputs: [.target(stock.version), .datum(.yz)])
        let candidate = try await history.prepareInsertion(split, before: consumer.id, continuingBody: true)
        XCTAssertNil(candidate.insertionContinuation)
        XCTAssertEqual(candidate.result.package.manifest.features.first { $0.id == consumer.id }?.inputs, [.target(stock.version)])
        XCTAssertEqual(candidate.downstreamProblems.map(\.id), [consumer.id])
        XCTAssertEqual(candidate.result.blockingReference(for: consumer.id)?.featureID, split.id)
        XCTAssertNil(candidate.result.active[stock.id])
        let retained = try firstBody(in: candidate.result)
        XCTAssertNotEqual(retained.id, stock.id); XCTAssertEqual(retained.version.featureId, split.id)
        XCTAssertEqual(retained.scene.properties.volume, 11_200, accuracy: 1e-7)
        XCTAssertEqual(candidate.result.bodies(before: consumer.id).map(\.version), [retained.version])
        try history.commit(candidate)
        let reopened = try await roundTrip(history, named: "Inserted Split Side.maccad")
        XCTAssertEqual(reopened.active, [retained.id: retained.version])
        XCTAssertEqual(reopened.blockingReference(for: consumer.id)?.featureID, split.id)
    }

    @MainActor func testSplitFaceFollowsUpstreamRotationAndKeepsTheSupportBodyActive() async throws {
        let history = makeHistory(), profile = try Feature.rectSketch(.zero, Point2(40, 30))
        let supportProfile = try Feature.rectSketch(.zero, Point2(4, 4)), stock = Feature.extrude(profile.id, distance: 3)
        let support = Feature.extrude(supportProfile.id, distance: 3)
        try await append([profile, stock, supportProfile, support], to: history)
        let source = try bodyFor(stock.id, in: history), planeStock = try bodyFor(support.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(15, 0, 0))), inputs: [.target(planeStock.version)], to: history)
        let planeBody = try bodyFor(move.id, in: history)
        var faceKey: String?
        for key in planeBody.scene.mesh.faceReferences.values {
            let face = try await geometry.plane(ofFace: key, on: planeBody.scene.solid)
            if face.normal.x > 0.99 { faceKey = key; break }
        }
        let key = try XCTUnwrap(faceKey)
        let split = try await add(.bodySplit(try .init(offset: 3)), inputs: [.target(source.version), .face(planeBody.version, key)], to: history)
        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == source.id })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == split.id && $0.id != source.id })
        XCTAssertEqual(negative.scene.properties.maximum.x, 22, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.minimum.x, 22, accuracy: 1e-8)
        try await editFeature(move.id, in: history, checkDownstream: true) { $0.parameters = .transform(.init(rotation: SIMD3(0, 0, .pi / 2),
                                                                       translation: SIMD3(15, 0, 0))) }
        XCTAssertEqual(history.current.active, [negative.id: negative.version, positive.id: positive.version,
                                                planeBody.id: planeBody.version])
        let rebuiltNegative = try XCTUnwrap(history.current.versions[negative.version])
        let rebuiltPositive = try XCTUnwrap(history.current.versions[positive.version])
        XCTAssertEqual(rebuiltNegative.scene.properties.maximum.y, 7, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.minimum.y, 7, accuracy: 1e-8)
        XCTAssertEqual(rebuiltNegative.scene.properties.volume, 840, accuracy: 1e-8)
        XCTAssertEqual(rebuiltPositive.scene.properties.volume, 2_760, accuracy: 1e-8)
    }

    @MainActor func testSplitMissTangentAndDisconnectedSideLeaveTheOriginalRevisionIntact() async throws {
        let history = makeHistory()
        let outline = [Point2.zero, Point2(10, 0), Point2(10, 10), Point2(7, 10), Point2(7, 3), Point2(3, 3), Point2(3, 10), Point2(0, 10)]
        let draft = SketchDraft(entities: outline.indices.map { index in
            SketchEntity(.line(outline[index], outline[(index + 1) % outline.count]))
        })
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: 2), to: history)
        let source = try firstBody(in: history), baseline = history.current.package.manifest
        let invalid: [(DatumPlane, Double, GeometryFailure.Kind)] = [(.yz, 11, .noMaterialEffect), (.yz, 10, .noMaterialEffect),
                                                                   (.xz, -5, .multipleResults)]
        for (plane, offset, expected) in invalid {
            let split = Feature(.bodySplit(try .init(offset: offset)), inputs: [.target(source.version), .datum(plane)])
            try await assertGeometryFailure("Expected the split at \(offset) mm on the \(plane.rawValue) datum to fail.") {
                try await append(split, to: history)
            } verify: { error in
                XCTAssertEqual(error.kind, expected); XCTAssertEqual(error.fields, [.amount])
            }
            XCTAssertEqual(history.current.package.manifest, baseline)
            XCTAssertEqual(history.current.active, [source.id: source.version])
            XCTAssertTrue(history.current.bodies.first?.scene.solid === source.scene.solid)
        }
        try await add(.bodySplit(try .init(offset: -1)), inputs: [.target(source.version), .datum(.xz)], to: history)
        XCTAssertEqual(history.current.package.manifest.revision, baseline.revision + 1)
        let negative = try XCTUnwrap(history.current.bodies.first { $0.id == source.id })
        let positive = try XCTUnwrap(history.current.bodies.first { $0.id != source.id })
        XCTAssertEqual(negative.scene.properties.minimum.y, 1, accuracy: 1e-8)
        XCTAssertEqual(positive.scene.properties.maximum.y, 1, accuracy: 1e-8)
        XCTAssertEqual(negative.scene.properties.volume + positive.scene.properties.volume, source.scene.properties.volume, accuracy: 1e-8)
    }

    @MainActor func testSplitCommandResumesFacePreviewAndAppliesOnlyAValidOffset() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 8)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let source = try firstBody(in: document.part), baseline = document.part.package.manifest
        document.selectBody(source.id)
        document.beginCommand(.bodySplit)
        let defaultDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(defaultDraft.solidPlaneDatum, .yz); XCTAssertEqual(defaultDraft.target, source.version)
        XCTAssertEqual(try defaultDraft.dimensionValue(.amount, unit: document.unit), 30, accuracy: 1e-8)
        document.setModelPlaneDatum(.xz)
        XCTAssertTrue(document.canCenterSplitPlane)
        document.centerSplitPlane()
        let centered = try XCTUnwrap(document.command)
        XCTAssertEqual(centered.solidPlaneDatum, .xz)
        XCTAssertEqual(try centered.dimensionValue(.amount, unit: document.unit), -20, accuracy: 1e-8)
        await document.previewAndAssert()
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let centeredNegative = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertEqual(centeredNegative.scene.properties.minimum.y, 20, accuracy: 1e-8)
        XCTAssertEqual(centeredNegative.scene.properties.volume, 9_600, accuracy: 1e-8)
        document.toggleModelPlaneFacePicking()
        XCTAssertTrue(document.isPickingModelPlaneFace)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.amount = "-20 mm"; $0.dimensionWasTyped(.amount) }
        XCTAssertTrue(document.isPickingModelPlaneFace); XCTAssertFalse(document.isWorking)
        XCTAssertTrue(document.previewViewportBodies.isEmpty)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [source.version])
        let key = try await source.planarFace(normal: SIMD3(1, 0, 0), geometry: geometry)
        document.selectCurrent(.init(kind: .face, version: source.version, key: key))
        XCTAssertFalse(document.isPickingModelPlaneFace); XCTAssertFalse(document.canCenterSplitPlane)
        let plane = FeatureInput.face(source.version, source.scene.mesh.preferredFaceReference(key))
        XCTAssertEqual(document.command?.solidPlane, plane)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let accepted = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertEqual(accepted.scene.properties.maximum.x, 40, accuracy: 1e-8)
        XCTAssertEqual(document.removedBodyCount, 0)
        await document.changeAndWait { $0.amount = "0 mm"; $0.dimensionWasTyped(.amount) }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.amount])
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        let retained = try XCTUnwrap(document.previewViewportBodies.first { $0.id == source.id })
        XCTAssertTrue(retained.scene.solid === accepted.scene.solid)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.changeAndAssertPreview { $0.amount = "-35 mm"; $0.dimensionWasTyped(.amount) }
        XCTAssertEqual(document.previewViewportBodies.count, 2)
        XCTAssertEqual(document.changedBodyIndices(in: document.visibleGeometry), IndexSet(integersIn: 0..<2))
        document.applyPreview()
        XCTAssertNil(document.command); XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.selectedRecord?.inputs, [.target(source.version), plane])
        let active = document.part.active
        XCTAssertEqual(Set(document.inspectedBodies.map(\.version)), Set(active.values))
        let appliedNegative = try XCTUnwrap(document.part.bodies.first { $0.id == source.id })
        XCTAssertEqual(appliedNegative.scene.properties.maximum.x, 25, accuracy: 1e-8)
        document.undo()
        XCTAssertEqual(document.part.active, [source.id: source.version])
        document.redo()
        XCTAssertEqual(document.part.active, active)
    }

    @MainActor func testSplitSidePreviewReportsTheSettledHalfAndFocusesItAfterApply() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectBody(stock.id)
        document.beginCommand(.bodySplit)
        XCTAssertEqual(document.command?.splitResult, .both)
        await document.previewCommand { $0.splitResult = .keepPositive; $0.amount = "25"; $0.dimensionWasTyped(.amount) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let positive = try XCTUnwrap(document.previewBodies.first)
        XCTAssertEqual(document.previewBodies.count, 1); XCTAssertEqual(document.splitPreviewSourceID, stock.id)
        XCTAssertNotEqual(positive.id, stock.id)
        XCTAssertEqual(positive.scene.properties.volume, 11_200, accuracy: 1e-7)
        XCTAssertEqual(document.removedBodyCount, 1)

        await document.changeAndWait { $0.splitResult = .keepNegative; $0.amount = "100"; $0.dimensionWasTyped(.amount) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === positive.scene.solid)
        XCTAssertEqual(document.splitPreviewSourceID, stock.id)
        await document.changeAndAssertPreview { $0.amount = "25"; $0.dimensionWasTyped(.amount) }
        XCTAssertEqual(document.previewBodies.map(\.id), [stock.id]); XCTAssertEqual(document.removedBodyCount, 0)

        await document.changeAndAssertPreview { $0.splitResult = .keepPositive }
        let lastPreview = try XCTUnwrap(document.previewBodies.first)
        document.applyPreview()
        XCTAssertNil(document.command); XCTAssertEqual(document.focusedBody?.version, lastPreview.version)
        XCTAssertEqual(document.part.active, [lastPreview.id: lastPreview.version])
        document.editSelected()
        XCTAssertEqual(document.command?.splitResult, .keepPositive)
        document.cancelEditing()
        document.undo()
        XCTAssertEqual(document.part.active, [stock.id: stock.version])
        document.redo()
        XCTAssertEqual(document.part.active, [lastPreview.id: lastPreview.version])
    }

    @MainActor func testSweepModesAndRejectedJoinPreserveRevision() async throws {
        let part = makeHistory()
        func addSketch(_ draft: SketchDraft) async throws -> Feature {
            let sketch = try await add(Feature.sketch(draft), to: part)
            return sketch
        }
        let base = try await addSketch(SketchDraft.rectangle(.zero, Point2(10, 10)))
        try await append(Feature.extrude(base.id, distance: 5), to: part)
        let original = try firstBody(in: part)
        let touching = try await addSketch(SketchDraft.rectangle(Point2(10, 0), Point2(15, 10)))
        let before = part.current.package.manifest
        try await assertGeometryFailure("Contact along a face must not pass the common-volume check.") {
            try await append(Feature.extrude(touching.id, distance: 5, mode: .join, extraInputs: [.target(original.version)]), to: part)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .noMaterialEffect); XCTAssertTrue(failure.message.contains("overlap"))
        }
        XCTAssertEqual(part.current.package.manifest, before)
        let extensionSketch = try await addSketch(SketchDraft.rectangle(Point2(5, 0), Point2(15, 10)))
        let (joined, _) = try await addBody(.extrude(.init(distance: 5, mode: .join)),
                           inputs: [.profile(extensionSketch.id), .target(original.version)], to: part)
        XCTAssertEqual(joined.id, original.id); XCTAssertEqual(joined.scene.properties.volume, 750, accuracy: 1e-6)
        let cutter = try await addSketch(SketchDraft.rectangle(Point2(7, -1), Point2(8, 11)))
        let committed = part.current.package.manifest
        try await assertGeometryFailure("A cut cannot split a target into two bodies.") {
            try await append(Feature.extrude(cutter.id, distance: 10, direction: .symmetric, mode: .cut, extraInputs: [.target(joined.version)]), to: part)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .multipleResults); XCTAssertTrue(failure.message.contains("one solid"))
        }
        XCTAssertEqual(part.current.package.manifest, committed)
        let enclosingSketch = try await addSketch(SketchDraft.rectangle(Point2(-1, -1), Point2(16, 11)))
        let enclosing = Feature.extrude(enclosingSketch.id, distance: 7, mode: .cut, extraInputs: [.target(joined.version)])
        try await assertGeometryFailure("A cut cannot erase the target.") {
            try await append(enclosing, to: part)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .emptyResult); XCTAssertEqual(part.current.active[joined.id], joined.version)
        }
        try await append(Feature.extrude(cutter.id, distance: 2, direction: .reverse), to: part)
        XCTAssertEqual(part.current.bodies.count, 2)
        XCTAssertEqual(try XCTUnwrap(part.current.bodies.last).scene.properties.minimum.z, -2, accuracy: 1e-8)
        let encoded = try JSONEncoder().encode(part.current.package.manifest)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: encoded), part.current.package.manifest)
    }

    @MainActor func testSweepResultModeEditsRestoreCreatedBodiesAndDependentsAfterReopen() async throws {
        for isRevolve in [false, true] {
            let history = makeHistory()
            func makeSweep(_ draft: SketchDraft, distance: Double, name: String) async throws -> Feature {
                var sketch = draft
                let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
                if isRevolve { sketch.entities.append(axis) }
                let profile = try await add(Feature.sketch(sketch), to: history)
                let parameters: Feature.Parameters = isRevolve
                    ? .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id))
                    : .extrude(.init(distance: distance))
                let sweep = try await add(parameters, inputs: [.profile(profile.id)], name: name, to: history)
                return sweep
            }
            let stockSweep = try await makeSweep(SketchDraft.rectangle(.zero, isRevolve ? Point2(8, 10) : Point2(20, 16)),
                                                 distance: 10, name: "Stock")
            let stock = try firstBody(in: history)
            let tool = try await makeSweep(isRevolve ? SketchDraft.rectangle(Point2(6, 2), Point2(10, 8))
                : SketchDraft.rectangle(Point2(15, 4), Point2(25, 10)), distance: 5, name: "Editable Tool")
            let original = try bodyFor(tool.id, in: history)
            let move = try await add(.transform(.init(translation: SIMD3(0, 0, 2))), inputs: [.target(original.version)], to: history)
            let created = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == tool.id }?.outputs.first)
            let folder = try temporaryFolder(), originalFile = folder.appendingPathComponent("Original.maccad")
            var package = history.current.package
            guard let index = package.manifest.bodies.firstIndex(where: { $0.id == original.id }) else {
                return XCTFail("Expected a record for the created body.")
            }
            package.manifest.bodies[index].name = "Reusable cutter"
            package.manifest.bodies[index].visible = false
            try await NativePackage.save(package, to: originalFile)
            let document = try await openDocument(at: originalFile, recoveryRoot: folder, assertNoError: false)
            func preview(_ mode: ExtrudeParameters.Mode, target: BodyVersion? = nil) async -> PartHistory.Candidate? {
                document.editFeature(tool.id)
                document.changeCommand { $0.mode = mode }
                if let target { document.setCommandBody(target, for: .target) }
                await document.previewAndWait()
                XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid preview.")
                return document.preview
            }
            let committed = document.part.package.manifest, joinedVolume = isRevolve ? 856 * Double.pi : 3_350
            let cutVolume = isRevolve ? 472 * Double.pi : 3_050
            guard let proposed = await preview(.join, target: stock.version) else { continue }
            XCTAssertEqual(proposed.downstreamProblems.map(\.id), [move.id])
            XCTAssertEqual(proposed.downstreamProblems.first?.message, "Reusable cutter is unavailable while Editable Tool uses Join.")
            XCTAssertEqual(document.removedBodyCount, 1)
            XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, joinedVolume, accuracy: 1e-6)
            XCTAssertEqual(document.part.package.manifest, committed)
            document.applyPreview()
            XCTAssertNotNil(document.confirmation)
            document.setReviewView(.current)
            XCTAssertNotNil(document.displayPart.active[original.id])
            document.setReviewView(.proposed)
            XCTAssertNil(document.displayPart.active[original.id])
            document.cancelEditing()
            XCTAssertEqual(document.part.package.manifest, committed); XCTAssertFalse(document.canUndo)
            guard await preview(.join, target: stock.version) != nil else { continue }
            document.applyPreview()
            document.keepChange()
            XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, tool.id))
            XCTAssertNil(document.part.active[original.id])
            XCTAssertEqual(document.part.states[move.id]?.title, "Blocked")
            document.undo()
            XCTAssertEqual(document.part.active[stock.id]?.featureId, stockSweep.id)
            XCTAssertEqual(document.part.active[original.id]?.featureId, move.id)
            document.redo()
            XCTAssertNil(document.part.active[original.id])
            guard await preview(.cut, target: stock.version) != nil else { continue }
            document.applyPreview()
            XCTAssertNil(document.confirmation)
            XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, cutVolume, accuracy: 1e-6)
            try await reopenSaved(document, in: folder, named: "Temporarily Cut.maccad")
            XCTAssertEqual(document.part.states[move.id]?.title, "Blocked")
            XCTAssertNil(document.part.active[original.id])
            guard await preview(.newBody) != nil else { continue }
            document.applyPreview()
            XCTAssertNil(document.confirmation); XCTAssertEqual(document.part.active[stock.id], stock.version)
            XCTAssertEqual(document.part.active[original.id], BodyVersion(original.id, move.id))
            XCTAssertEqual(document.part.states[move.id], .valid)
            XCTAssertEqual(document.part.package.manifest.features.first { $0.id == tool.id }?.outputs, [created])
            let restored = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.id == original.id })
            XCTAssertEqual(restored.name, "Reusable cutter"); XCTAssertFalse(restored.visible)
        }
    }

    func testSignedRevolveAxisContactAndCrossing() async throws {
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        var section = try SketchDraft.rectangle(.zero, Point2(4, 5))
        section.entities.append(axis)
        let full = try await geometry.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let cylinder = try await geometry.properties(of: XCTUnwrap(full.first?.solid))
        XCTAssertEqual(cylinder.volume, 80 * .pi, accuracy: 0.0001)
        let positive = try await geometry.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: .pi / 2)
        let negative = try await geometry.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: -.pi / 2)
        let left = try await geometry.properties(of: XCTUnwrap(positive.first?.solid))
        let right = try await geometry.properties(of: XCTUnwrap(negative.first?.solid))
        XCTAssertEqual(left.volume, right.volume, accuracy: 1e-6); XCTAssertEqual(left.minimum.z, -4, accuracy: 1e-6)
        XCTAssertEqual(right.maximum.z, 4, accuracy: 1e-6)
        var crossed = try SketchDraft.rectangle(Point2(-1, 1), Point2(3, 4))
        crossed.entities.append(axis)
        try await expectGeometryFailure("Crossing an axis must fail.") {
            _ = try await geometry.revolve(crossed, frame: SketchFrame(.xy), axis: axis.id, angle: .pi)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.axis])
            XCTAssertTrue(failure.message.contains("crosses"))
        }
    }

    func testRevolveRejectsTinyAxisCrossingsButKeepsRotatedContact() async throws {
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        func rejectCrossing(_ draft: SketchDraft) async throws {
            try await expectGeometryFailure("Even a tiny axis crossing must fail before OCCT attempts the sweep.") {
                _ = try await geometry.revolve(draft, frame: SketchFrame(.xy), axis: axis.id, angle: .pi / 6)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.axis])
                XCTAssertTrue(failure.message.contains("crosses"))
            }
        }
        var crossingRectangle = try SketchDraft.rectangle(Point2(-1e-7, 0), Point2(10, 10))
        crossingRectangle.entities.append(axis)
        try await rejectCrossing(crossingRectangle)
        // The arc endpoints lie off the axis. Its interior radial extremum crosses it.
        let arc = SketchEntity(.arc(center: Point2(1 - 1e-8, 5), radius: 1, startAngle: .pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(try XCTUnwrap(arc.curve.point(.end)), try XCTUnwrap(arc.curve.point(.start))))
        try await rejectCrossing(SketchDraft(entities: [axis, arc, chord]))
        let a = Point2(400_000, 400_000), b = a + Point2(30, 40), outward = Point2(-8, 6)
        let points = [a, b, b + outward, a + outward], rotatedAxis = SketchEntity(.line(a, b), construction: true)
        let edges = points.indices.map { index in SketchEntity(.line(points[index], points[(index + 1) % points.count])) }
        let contact = SketchDraft(entities: edges + [rotatedAxis], coordinateSpace: .planarFace)
        let frame = SketchFrame(origin: SIMD3(-a.x, -a.y, 0), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let solids = try await geometry.revolve(contact, frame: frame, axis: rotatedAxis.id, angle: 2 * .pi)
        XCTAssertEqual(solids.count, 1)
        let property = try await geometry.properties(of: XCTUnwrap(solids.first?.solid))
        XCTAssertEqual(property.volume, 5_000 * .pi, accuracy: 0.0001)
    }

    func testFullRevolveRejectsIsolatedAxisContactButKeepsNormalPoles() async throws {
        let frame = SketchFrame(.xy), axis = SketchEntity(.line(Point2(0, -10), Point2(0, 10)), construction: true)
        let circle = SketchEntity(.circle(center: Point2(2, 0), radius: 2))
        let arc = SketchEntity(.arc(center: Point2(2, 0), radius: 2, startAngle: .pi / 2, sweep: .pi))
        let chord = SketchEntity(.line(Point2(2, -2), Point2(2, 2))), firstCorner = SketchEntity(.line(.zero, Point2(2, 1)))
        let outer = SketchEntity(.line(Point2(2, 1), Point2(2, -1))), lastCorner = SketchEntity(.line(Point2(2, -1), .zero))
        for (entities, contacts) in [([circle], [circle]), ([arc, chord], [arc]),
                                     ([firstCorner, outer, lastCorner], [firstCorner, lastCorner])] {
            let draft = SketchDraft(entities: [axis] + entities)
            for sign in [-1.0, 1.0] {
                let partial = try await geometry.revolve(draft, frame: frame, axis: axis.id, angle: sign * .pi)
                XCTAssertEqual(partial.count, 1); XCTAssertNotNil(partial.first?.sweepCaps)
                try await expectGeometryFailure("A full turn cannot collapse a neighborhood onto an isolated axis point.") {
                    _ = try await geometry.revolve(draft, frame: frame, axis: axis.id, angle: sign * 2 * .pi)
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.axis])
                    XCTAssertTrue(failure.message.contains("zero-thickness point"), failure.message)
                    XCTAssertFalse(failure.affectedSketchEntities.isDisjoint(with: Set(contacts.map { $0.id.description })))
                }
            }
        }
        let clearance = 0.000005, ring = SketchEntity(.circle(center: Point2(2 + clearance, 0), radius: 2))
        let sphere = [SketchEntity(.arc(center: .zero, radius: 2, startAngle: -.pi / 2, sweep: .pi)),
                      SketchEntity(.line(Point2(0, 2), Point2(0, -2)))]
        let cone = [SketchEntity(.line(.zero, Point2(2, 2))), SketchEntity(.line(Point2(2, 2), Point2(0, 2))),
                    SketchEntity(.line(Point2(0, 2), .zero))]
        for (entities, expected) in [([ring], 8 * Double.pi * .pi * (2 + clearance)),
                                     (sphere, 32 * Double.pi / 3), (cone, 8 * Double.pi / 3)] {
            let solids = try await geometry.revolve(SketchDraft(entities: [axis] + entities), frame: frame, axis: axis.id, angle: 2 * .pi)
            XCTAssertEqual(solids.count, 1)
            let properties = try await geometry.properties(of: XCTUnwrap(solids.first?.solid))
            XCTAssertEqual(properties.volume, expected, accuracy: 1e-8)
        }
        var adjacent = SketchDraft(entities: [axis])
        try adjacent.rectangle(Point2(2, 0), Point2(4, 4))
        try adjacent.rectangle(Point2(-6, 0), Point2(-4, 4))
        let separate = try await geometry.revolve(adjacent, frame: frame, axis: axis.id, angle: 2 * .pi)
        XCTAssertEqual(separate.count, 2)
    }

    func testSignedPartialRevolvePublishesAllFourPlanarSupports() async throws {
        let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 8)), construction: true)
        var section = try SketchDraft.rectangle(Point2(2, 0), Point2(8, 6))
        section.entities.append(axis)
        var firstKeys: Set<String>?
        for angle in [Double.pi / 2, -.pi / 2] {
            let parts = try await geometry.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: angle)
            let solid = try XCTUnwrap(parts.first?.solid), mesh = try await geometry.scene(for: solid).mesh
            let keys = Set(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] })
            XCTAssertEqual(mesh.planarFaceKeys.count, 4)
            XCTAssertEqual(keys.count, 4, "Persistent faces \(mesh.faceReferences.keys.sorted()), planar faces \(mesh.planarFaceKeys.sorted())")
            if let firstKeys { XCTAssertEqual(keys, firstKeys) }
            else { firstKeys = keys }
            var normals: [SIMD3<Double>] = []
            for key in keys { normals.append(try await geometry.frame(of: key, on: solid).normal) }
            let expected: [SIMD3<Double>] = [SIMD3(0, -1, 0), SIMD3(0, 1, 0), SIMD3(-1, 0, 0), SIMD3(0, 0, angle > 0 ? 1 : -1)]
            for normal in expected {
                XCTAssertTrue(normals.contains { simd_distance($0, normal) < 1e-8 }, "Missing outward normal \(normal) from \(normals)")
            }
        }
    }

    @MainActor func testRevolveCapReferencesSurviveInnerLoopsAndReturnAfterFullTurn() async throws {
        let history = makeHistory(), axis = SketchEntity(.line(Point2(0, -2), Point2(0, 8)), construction: true)
        let frame = SketchFrame(.xy)
        var section = try SketchDraft.rectangle(Point2(2, 0), Point2(8, 6))
        section.entities.append(axis)
        let profile = try await add(.sketch(.init(frame: frame, draft: section)), inputs: [.datum(.xy)], to: history)
        let (body, sweep) = try await addBody(.revolve(.init(angle: .pi / 2, axisEntityId: axis.id)), inputs: [.profile(profile.id)], to: history)
        let mesh = body.scene.mesh
        var caps: [Feature] = []
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let cap = try await geometry.frame(of: key, on: body.scene.solid)
            if cap.normal.z > 0.99 || cap.normal.x < -0.99 {
                let detail = try SketchDraft.rectangle(Point2(2, 2), Point2(3, 3))
                caps.append(Feature(.sketch(.init(frame: cap, draft: detail)), inputs: [.face(body.version, key)]))
            }
        }
        XCTAssertEqual(caps.count, 2)
        for dependent in caps { try await append(dependent, to: history) }
        _ = try section.positionedCircle(center: Point2(5, 3), radius: 1)
        try await edit(history, editing: profile.id, checkDownstream: true) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: section)) }
        let opened = try firstBody(in: history)
        XCTAssertEqual(opened.id, body.id)
        XCTAssertEqual(opened.scene.properties.volume, 90 * .pi - 2.5 * .pi * .pi, accuracy: 1e-5)
        let full = try await prepareEdit(history, editing: sweep.id) {
            $0.manifest.features[1].parameters = .revolve(.init(angle: 2 * .pi, axisEntityId: axis.id))
        }
        XCTAssertEqual(Set(full.downstreamProblems.map(\.id)), Set(caps.map(\.id)))
        try history.commit(full)
        for cap in caps { XCTAssertEqual(history.current.states[cap.id]?.title, "Blocked") }
        try await edit(history, editing: sweep.id, checkDownstream: true) { $0.manifest.features[1].parameters = sweep.parameters }
        for cap in caps { XCTAssertEqual(history.current.states[cap.id], .valid) }
        XCTAssertEqual(history.current.bodies.first?.id, body.id)
    }

}

final class SolidEditingPartCTests: XCTestCase {
    @MainActor func testDistanceAngleChamferKeepsTheBevelAngleThroughDihedralEdits() async throws {
        let service = geometry, history = makeHistory(geometry: service), depth = 20.0, distance = 3.0
        func outline(run: Double) -> [Curve] {
            let points = [Point2.zero, Point2(8 + run, 0), Point2(8, 8), Point2(0, 8), .zero]
            return zip(points, points.dropFirst()).map { .line($0, $1) }
        }
        var draft = SketchDraft(entities: outline(run: 4).map { SketchEntity($0) })
        let frame = SketchFrame(.xz), sketch = Feature(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xz)])
        let extrusion = Feature.extrude(sketch.id, distance: depth)
        try await append([sketch, extrusion], to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: service), mesh = stock.scene.mesh
        let boundary = try XCTUnwrap(mesh.edges.first { edge in
            !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.x - 8) < 1e-8 && abs($0.z - 8) < 1e-8
            }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[boundary.key])
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top), .edge(stock.version, key)]
        let formula = try ParameterFormula("bevel_angle", unit: .mm)
        let expressions = [FeatureExpression(field: .chamferAngle, formula: formula)]
        let feature = Feature(.distanceAngleChamfer(try .init(distance: distance, angle: .pi / 6)),
                              inputs: inputs, expressions: expressions)
        let version = BodyVersion(stock.id, feature.id)
        func angleParameter(_ degrees: Int) throws -> DocumentParameter {
            try .init(name: "bevel_angle", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))
        }
        func check(_ part: PartEvaluation, run: Double, angle: Double) async throws {
            // The wedge wall moves outward by run/8 for each millimeter of drop.
            // The run of the bevel is consequently distance + drop * run/8.
            let drop = distance * tan(angle) / (1 - run / 8 * tan(angle)), body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(part.states[feature.id], .valid); XCTAssertEqual(body.id, stock.id)
            XCTAssertEqual(body.scene.properties.volume, (8 + run / 2) * 8 * depth - distance * drop * depth / 2, accuracy: 1e-7)
            let placements = body.scene.mesh.corners.map(body.scene.mesh.worldPoint)
            for y in [-depth, 0.0] {
                let topPoint = SIMD3(8 - distance, y, 8), sidePoint = SIMD3(8 + drop * run / 8, y, 8 - drop)
                XCTAssertTrue(placements.contains { simd_distance($0, topPoint) < 1e-8 })
                XCTAssertTrue(placements.contains { simd_distance($0, sidePoint) < 1e-8 })
            }
            let normal = SIMD3(sin(angle), 0, cos(angle))
            _ = try await body.planarFace(normal: normal, geometry: service)
            let saved = try XCTUnwrap(part.package.manifest.features.last)
            XCTAssertEqual(saved.inputs, inputs)
            XCTAssertEqual(saved.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            guard case .distanceAngleChamfer(let parameters) = saved.parameters else {
                return XCTFail("Expected a distance-and-angle chamfer.")
            }
            XCTAssertEqual(parameters.angle, angle, accuracy: 1e-10)
        }
        try await edit(history, editing: feature.id) {
            $0.manifest.setParameters([try angleParameter(30)])
            $0.manifest.features.append(feature)
        }
        try await check(history.current, run: 4, angle: .pi / 6)
        try await setParameters([try angleParameter(45)], in: history)
        try await check(history.current, run: 4, angle: .pi / 4)
        for (index, curve) in outline(run: 0).enumerated() { draft.entities[index].curve = curve }
        try await edit(history, editing: sketch.id, checkDownstream: true) {
            $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft))
        }
        try await check(history.current, run: 0, angle: .pi / 4)
        history.undo()
        try await check(history.current, run: 4, angle: .pi / 4)
        history.redo()
        try await check(try await roundTrip(history, named: "Distance Angle Chamfer.maccad"), run: 0, angle: .pi / 4)
        let saved = try XCTUnwrap(history.current.package.manifest.features.last)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        var values = try XCTUnwrap(wire["parameters"] as? [String: Any])
        values["otherDistance"] = 1
        wire["parameters"] = values
        let malformed = try JSONSerialization.data(withJSONObject: wire)
        XCTAssertThrowsError(try JSONDecoder().decode(Feature.self, from: malformed))
    }

    @MainActor func testTwoDistanceChamferResolvesItsReferenceSideAndReplaysNamedSetbacks() async throws {
        let geometry = self.geometry, history = makeHistory()
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(20, 12)))),
                             inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(sketch.id, distance: 8), to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        let front = try await stock.planarFace(normal: SIMD3(0, -1, 0), geometry: geometry)
        let bottom = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: geometry), mesh = stock.scene.mesh
        func topEdge(at y: Double) throws -> String {
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                    abs($0.y - y) < 1e-8 && abs($0.z - 8) < 1e-8
                }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let edge = try topEdge(at: 0), backEdge = try topEdge(at: 12)
        let single = try await geometry.chamferReferenceFaces(on: stock.scene.solid, edges: [edge])
        XCTAssertEqual(Set(single.compactMap { mesh.faceReferences[$0] }), [top, front])
        let common = try await geometry.chamferReferenceFaces(on: stock.scene.solid, edges: [edge, backEdge])
        XCTAssertEqual(common.compactMap { mesh.faceReferences[$0] }, [top])
        try await assertGeometryFailure("A face that does not touch the selected edge must be rejected.") {
            _ = try await geometry.chamfer(stock.scene.solid, edges: [edge], referenceFace: bottom, distance: 3, otherDistance: 1)
        } verify: { failure in XCTAssertEqual(failure.fields, [.support]) }
        func check(_ body: EvaluatedBody, topDistance: Double, frontDistance: Double) {
            let mesh = body.scene.mesh, points = mesh.corners.map(mesh.worldPoint)
            for x in [0.0, 20] {
                let alongTop = SIMD3(x, topDistance, 8), alongFront = SIMD3(x, 0, 8 - frontDistance)
                XCTAssertTrue(points.contains { simd_distance($0, alongTop) < 1e-8 })
                XCTAssertTrue(points.contains { simd_distance($0, alongFront) < 1e-8 })
            }
            XCTAssertEqual(body.scene.properties.volume, 1920 - 10 * topDistance * frontDistance, accuracy: 1e-8)
            XCTAssertEqual(body.id, stock.id)
        }
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top), .edge(stock.version, edge)]
        let expressions = [FeatureExpression(field: .amount, formula: try ParameterFormula("top_setback", unit: .mm)),
            FeatureExpression(field: .otherChamferDistance, formula: try ParameterFormula("side_setback", unit: .mm))
        ]
        let bevel = Feature(.twoDistanceChamfer(try .init(distance: 3, otherDistance: 1)), inputs: inputs, expressions: expressions)
        let version = BodyVersion(stock.id, bevel.id)
        func parameters(side: Int) throws -> [DocumentParameter] {
            [try .init(name: "top_setback", kind: .length, formula: .init("3 mm", unit: .mm)),
             try .init(name: "side_setback", kind: .length, formula: .init("\(side) mm", unit: .mm))]
        }
        try await edit(history, editing: bevel.id) {
            $0.manifest.setParameters(try parameters(side: 1))
            $0.manifest.features.append(bevel)
        }
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 1)
        var reversed = history.current.package
        let index = try XCTUnwrap(reversed.manifest.features.firstIndex { $0.id == bevel.id })
        reversed.manifest.features[index].inputs[1] = .face(stock.version, front)
        let proposed = try await history.prepare(reversed, editing: bevel.id)
        check(try XCTUnwrap(proposed.result.versions[version]), topDistance: 1, frontDistance: 3)
        var unchecked = history.current.package
        unchecked.manifest.features[index].inputs[1] = .face(stock.version, bottom)
        let blocked = try await history.prepare(unchecked)
        assertBlocked(blocked.result, feature: bevel.id, fields: [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: bevel.id)?.featureID, stock.version.featureId)
        try await setParameters(try parameters(side: 2), in: history)
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 2)
        history.undo()
        check(try XCTUnwrap(history.current.versions[version]), topDistance: 3, frontDistance: 1)
        history.redo()
        let reopened = try await roundTrip(history, named: "Two Distance Chamfer.maccad")
        check(try XCTUnwrap(reopened.versions[version]), topDistance: 3, frontDistance: 2)
        let record = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(record.inputs, inputs)
        XCTAssertEqual(record.expressions, try capturedTestExpressions(expressions, in: reopened.package.manifest))
        XCTAssertTrue(record.requiresExplicitTangentEdges)
        XCTAssertEqual(record.parameters, .twoDistanceChamfer(try .init(distance: 3, otherDistance: 2)))
    }

    @MainActor func testBlueprintChamferCalloutsIdentifyAndFollowTheBevelFaces() async throws {
        let geometry = self.geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let mesh = stock.scene.mesh
        XCTAssertTrue(mesh.chamferFaceKeys.isEmpty)
        let top = try XCTUnwrap(history.current.package.manifest.features.last?.outputs.first?.sweepCaps?.end)
        let frontEdge = try XCTUnwrap(mesh.edges.first { edge in
            edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.y) < 1e-8 && abs($0.z - 8) < 1e-8
            }
        })
        let edge = try XCTUnwrap(mesh.edgeReferences[frontEdge.key])
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top), .edge(stock.version, edge)]
        let symmetric = Feature(.chamfer(2), inputs: [.target(stock.version), .edge(stock.version, edge)])
        let unequal = Feature(.twoDistanceChamfer(try .init(distance: 3, otherDistance: 1)), inputs: inputs)
        let angled = Feature(.distanceAngleChamfer(try .init(distance: 2, angle: .pi / 6)), inputs: inputs)
        let size = CGSize(width: 800, height: 500)
        func projection(_ body: EvaluatedBody, facing normal: SIMD3<Double>, split: Double = 0.12) throws -> BlueprintProjection {
            var camera = Camera()
            camera.angles = Camera.angles(facing: normal)
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            return try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: 2))
        }
        let cases: [(feature: Feature, top: Double, side: Double, label: String)] = [(symmetric, 2, 2, "Chamfer 2 mm"),
            (unequal, 3, 1, "Chamfer 3 × 1 mm"), (angled, 2, 2 * tan(.pi / 6), "Chamfer 2 mm × 30°")
        ]
        for item in cases {
            var package = history.current.package
            package.manifest.features.append(item.feature)
            let candidate = try await history.prepare(package, editing: item.feature.id)
            let version = BodyVersion(stock.id, item.feature.id), body = try XCTUnwrap(candidate.result.versions[version])
            let face = try XCTUnwrap(body.scene.mesh.chamferFaceKeys.first)
            XCTAssertEqual(body.scene.mesh.chamferFaceKeys, [face])
            let key = try XCTUnwrap(body.scene.mesh.faceReferences[face])
            let plane = try await geometry.plane(ofFace: key, on: body.scene.solid)
            let normal = simd_normalize(SIMD3(0, -item.side, item.top))
            assertDistance(plane.normal, normal, accuracy: 1e-8)
            let (area, _) = try await geometry.measure(body.scene.solid, key: key, kind: .area)
            XCTAssertEqual(area, 60 * hypot(item.top, item.side), accuracy: 1e-7)
            let annotation = try XCTUnwrap(BlueprintChamferAnnotation(item.feature.parameters))
            XCTAssertEqual(annotation.label(unit: .mm), item.label)
            XCTAssertEqual(annotation.usesAngle, item.feature.id == angled.id)
            let path = try XCTUnwrap(BlueprintFacePath(from: version, to: body, in: candidate.result))
            let anchors = try await path.chamferAnchors(using: geometry), view = try projection(body, facing: normal)
            let point = try XCTUnwrap(anchors.visiblePoint(in: view, on: version, bodies: [body]))
            XCTAssertEqual(view.pick(at: point, kind: .face, in: [body])?.meshOrdinal, face)
            XCTAssertNil(anchors.visiblePoint(in: try projection(body, facing: -normal), on: version, bodies: [body]))
            XCTAssertNil(anchors.visiblePoint(in: try projection(body, facing: normal, split: 0.99), on: version, bodies: [body]))
            let cover = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: stock.scene)
            XCTAssertNil(anchors.visiblePoint(in: view, on: version, bodies: [body, cover]))
            if item.feature.id == angled.id { try history.commit(candidate) }
        }
        let bevelVersion = BodyVersion(stock.id, angled.id)
        let (shifted, _) = try await addBody(.transform(.init(translation: SIMD3(10, 12, 3))), inputs: [.target(bevelVersion)], to: history)
        let normal = SIMD3<Double>(0, -0.5, sqrt(3) / 2)
        XCTAssertEqual(shifted.scene.mesh.chamferFaceKeys.count, 1)
        let movedPath = try XCTUnwrap(BlueprintFacePath(from: bevelVersion, to: shifted, in: history.current))
        let movedAnchors = try await movedPath.chamferAnchors(using: geometry)
        XCTAssertNotNil(movedAnchors.visiblePoint(in: try projection(shifted, facing: normal), on: shifted.version, bodies: [shifted]))
        let hole = SketchDraft(entities: [.init(.circle(center: Point2(40, 37), radius: 2))])
        let layout = Feature.sketch(hole, offset: 3)
        let cut = Feature.extrude(layout.id, distance: 8, mode: .cut, extraInputs: [.target(shifted.version)])
        try await append([layout, cut], to: history)
        let finished = try firstBody(in: history)
        let cutPath = try XCTUnwrap(BlueprintFacePath(from: bevelVersion, to: finished, in: history.current))
        let surviving = try await cutPath.chamferAnchors(using: geometry)
        let finishedView = try projection(finished, facing: normal)
        let survivingPoint = try XCTUnwrap(surviving.visiblePoint(in: finishedView, on: finished.version, bodies: [finished]))
        let hit = try XCTUnwrap(finishedView.pick(at: survivingPoint, kind: .face, in: [finished]))
        let survivingBevel = try await geometry.plane(ofFace: hit.key, on: finished.scene.solid, meshOrdinal: hit.meshOrdinal)
        assertDistance(survivingBevel.normal, normal, accuracy: 1e-8)
    }

    private func frontFilletEdge(on stock: EvaluatedBody) throws -> String {
        let mesh = stock.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            edge.isStraight && !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.y) < 1e-8 && abs($0.z - stock.scene.properties.maximum.z) < 1e-5
            }
        })
        return try XCTUnwrap(mesh.edgeReferences[edge.key])
    }

    @MainActor func testCornerFilletKeepsArmOrderAndSetbacksThroughReplay() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 16)
        let mesh = stock.scene.mesh
        let keys = mesh.edges.compactMap { edge -> String? in
            guard edge.isStraight, mesh.edgePoints[edge.points].contains(where: { simd_length(mesh.worldPoint($0)) < 1e-6 }) else { return nil }
            return mesh.edgeReferences[edge.key]
        }
        guard keys.count == 3 else { return XCTFail("Expected three stock edges") }
        let arms = [CornerFilletParameters.Arm(radius: 1.5, setback: 7), .init(radius: 2, setback: 10), .init(radius: 1.25, setback: 8)]
        let p = try CornerFilletParameters(radius: 1, arms: arms)
        let fillet = Feature(.cornerFillet(p), inputs: [.target(stock.version)] + keys.map { .edge(stock.version, $0) })
        try await append([fillet], to: history)
        let finished = try firstBody(in: history)
        XCTAssertLessThan(finished.scene.properties.volume, stock.scene.properties.volume)
        let reopened = try await roundTrip(history)
        let doc = try await openDocument(copyOf: reopened.package)
        defer { doc.cancelOperations() }
        doc.editFeature(fillet.id)
        let command = try XCTUnwrap(doc.command)
        XCTAssertTrue(command.cornerFillet)
        XCTAssertEqual(try command.feature(unit: .mm).parameters, .cornerFillet(p))
        XCTAssertEqual(command.edgeSlots.map(\.key), keys)
        let swapped = try CornerFilletParameters(radius: 1, arms: arms.reversed())
        let reversed = try await geometry.cornerFillet(stock.scene.solid, edges: keys.reversed(), parameters: swapped)
        let shape = try await geometry.properties(of: reversed)
        XCTAssertEqual(shape.volume, finished.scene.properties.volume, accuracy: 0.01)
        XCTAssertThrowsError(try CornerFilletParameters(radius: 8, arms: arms))
        do {
            _ = try await geometry.cornerFillet(stock.scene.solid, edges: [keys[0], keys[1], keys[1]], parameters: p)
            XCTFail("A repeated path cannot form a three-way corner.")
        } catch is GeometryFailure {}
    }

    func testVariableFilletRejectsUnorderedAndExcessStations() throws {
        func profile(_ positions: [Double]) throws -> VariableFilletParameters {
            try .init(startRadius: 1, endRadius: 2, startVertexKey: "left", endVertexKey: "right",
                      stations: positions.map { .init(radius: 3, percent: $0) })
        }
        let full = try profile([1, 15, 30, 45, 60, 75, 90, 99])
        XCTAssertEqual(full.stations.count, VariableFilletParameters.maxStations)
        XCTAssertEqual(full.middle, full.stations.first)
        XCTAssertThrowsError(try profile([1, 15, 30, 45, 60, 75, 90, 95, 99]))
        for invalid in [40.0, 39, 100] {
            XCTAssertThrowsError(try profile([40, invalid])) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.filletPercent(at: 1)])
            }
        }
    }

    @MainActor func testVariableFilletStationVolumesFollowParameterEditsAndReopen() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let edge = try frontFilletEdge(on: stock)
        let ends = try await service.variableFilletEndpoints(on: stock.scene.solid, edge: edge)
        let ordered = [ends.start, ends.end].sorted { $0.point.x < $1.point.x }
        func parameters(radius: Int, percent: Int) throws -> [DocumentParameter] {
            [.init(name: "waist_radius", kind: .length, formula: try .init("\(radius) mm", unit: .mm)),
             .init(name: "waist_position", kind: .number, formula: try .init("\(percent)", unit: .mm))]
        }
        func profile(radius: Double, percent: Double) throws -> VariableFilletParameters {
            try .init(startRadius: 2, endRadius: 3, startVertexKey: ordered[0].key, endVertexKey: ordered[1].key,
                      stations: [.init(radius: 4, percent: 20), .init(radius: radius, percent: percent),
                                 .init(radius: 5, percent: 75)])
        }
        func check(_ body: EvaluatedBody, radius: Double, percent: Double) async throws {
            // Integrate the squared cubic radius on each interval between stations.
            let radii = [2.0, 4, radius, 5, 3], positions = [0.0, 20, percent, 75, 100]
            var integral = 0.0
            for i in 1..<radii.count {
                let a = radii[i - 1], b = radii[i], length = 60 * (positions[i] - positions[i - 1]) / 100
                integral += length * (13 * a * a + 9 * a * b + 13 * b * b) / 35
            }
            let factor = 1 - Double.pi / 4
            assertSolid(body.scene.properties, volume: 60 * 40 * 16 - factor * integral, volumeAccuracy: 0.05)
            let section = try await service.section(of: body.scene.solid, origin: SIMD3(0.6 * percent, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(section).area, 640 - factor * radius * radius, accuracy: 0.01)
        }
        try await setParameters(parameters(radius: 2, percent: 45), in: history)
        let expressions = [
            FeatureExpression(field: .filletRadius(at: 1), formula: try .init("waist_radius", unit: .mm)),
            FeatureExpression(field: .filletPercent(at: 1), formula: try .init("waist_position", unit: .mm))
        ]
        let (initial, fillet) = try await addBody(.variableFillet(profile(radius: 2, percent: 45)),
                                                inputs: [.target(stock.version), .edge(stock.version, edge)],
                                                expressions: expressions, to: history)
        try await check(initial, radius: 2, percent: 45)
        try await setParameters(parameters(radius: 1, percent: 55), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Fillet Stations.maccad")
        let saved = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == fillet.id })
        XCTAssertEqual(saved.parameters, .variableFillet(try profile(radius: 1, percent: 55)))
        XCTAssertEqual(saved.expressions, try capturedTestExpressions(expressions, in: reopened.package.manifest))
        try await check(bodyFor(fillet.id, in: reopened), radius: 1, percent: 55)
    }

    @MainActor func testVariableFilletStationInsertionAndRemovalMoveBothFormulasWithTheirRadius() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 16)
        let key = try frontFilletEdge(on: stock)
        try await setParameters([
            .init(name: "crown", kind: .length, formula: .init("4 mm", unit: .mm)),
            .init(name: "location", kind: .number, formula: .init("50", unit: .mm))
        ], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectBody(stock.id)
        doc.beginCommand(.fillet)
        doc.selectCommandEdge(key, toggling: false)
        doc.setVariableFillet(true)
        try await waitUntil(iterations: 400) { doc.orientedVariableFilletEndpoints != nil }
        doc.appendFilletStation()
        await doc.applyCommand { draft in
            draft.amount = "2"
            draft[.filletEndRadius] = "2"
            draft[.filletMiddleRadius] = "crown"
            draft[.filletMiddlePercent] = "location"
        }
        let id = try XCTUnwrap(doc.selectedRecord?.id)
        doc.editFeature(id)
        try await waitUntil(iterations: 400) { !doc.isCheckingVariableFilletEndpoints }
        doc.insertFilletStation(at: 0)
        doc.appendFilletStation()
        XCTAssertEqual(doc.command?.filletStationCount, 3)
        await doc.applyCommand { _ in }
        let saved = try XCTUnwrap(doc.selectedRecord)
        guard case .variableFillet(let profile) = saved.parameters else { return XCTFail("Missing variable blend") }
        XCTAssertEqual(profile.stations.map(\.percent), [25, 50, 75])
        XCTAssertEqual(profile.stations.map(\.radius), [3, 4, 3])
        XCTAssertEqual(Set(saved.expressions.map(\.field)), [.filletRadius(at: 1), .filletPercent(at: 1)])
        doc.editFeature(id)
        try await waitUntil(iterations: 400) { !doc.isCheckingVariableFilletEndpoints }
        doc.removeFilletStation(at: 0)
        doc.removeFilletStation(at: 1)
        XCTAssertEqual(doc.command?[.filletMiddleRadius], "crown")
        XCTAssertEqual(doc.command?[.filletMiddlePercent], "location")
        await doc.applyCommand { _ in }
        let compact = try XCTUnwrap(doc.selectedRecord)
        XCTAssertEqual(Set(compact.expressions.map(\.field)), [.filletMiddleRadius, .filletMiddlePercent])
        XCTAssertEqual(InlineSolidDimension.fields(of: compact.parameters).count, 4)
    }

    @MainActor func testChangingFilletMethodRetiresARunningPreview() async throws {
        let rimHistory = makeHistory(), disk = Feature.sketch(.circleDraft(.zero, radius: 10))
        try await append([disk, .extrude(disk.id, distance: 16)], to: rimHistory)
        let cylinder = try firstBody(in: rimHistory), rimMesh = cylinder.scene.mesh
        let rim = try XCTUnwrap(rimMesh.edges.first(where: \.isCircular))
        let rimKey = try XCTUnwrap(rimMesh.edgeReferences[rim.key])
        let closed = try await openDocument(copyOf: rimHistory.current.package)
        defer { closed.cancelOperations() }
        let committed = closed.part.package.manifest
        closed.selectBody(cylinder.id)
        closed.beginCommand(.fillet)
        closed.selectCommandEdge(rimKey, toggling: false)
        closed.previewCommand()
        XCTAssertTrue(closed.isPreviewing)
        closed.setVariableFillet(true)
        try await waitUntil(iterations: 400) { !closed.isCheckingVariableFilletEndpoints }
        await closed.waitUntilIdle()
        XCTAssertNotNil(closed.variableFilletEndpointIssue)
        XCTAssertFalse(closed.canApplyPreview, "The constant fillet no longer matches the chosen method.")
        closed.applyPreview()
        XCTAssertEqual(closed.part.package.manifest, committed)

        let (history, stock, _) = try await makeStockHistory(thickness: 16)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.selectCommandEdge(try frontFilletEdge(on: stock), toggling: false)
        document.setVariableFillet(true)
        try await waitUntil(iterations: 400) { document.orientedVariableFilletEndpoints != nil }
        await document.applyCommand { $0.amount = "2"; $0[.filletEndRadius] = "4" }
        let saved = try XCTUnwrap(document.selectedRecord)
        document.editFeature(saved.id)
        try await waitUntil(iterations: 400) { !document.isCheckingVariableFilletEndpoints }
        await document.previewAndAssert()
        document.setVariableFillet(false)
        XCTAssertTrue(document.isPreviewing)
        document.setVariableFillet(true)
        try await waitUntil(iterations: 400) { !document.isCheckingVariableFilletEndpoints }
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let settled = document.preview?.result.package.manifest.features.first { $0.id == saved.id }
        XCTAssertEqual(settled?.parameters, saved.parameters)
    }

    @MainActor func testFilletMiddleRadiusFollowsStationAndReversedEndpoints() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let key = try frontFilletEdge(on: stock)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.selectCommandEdge(key, toggling: false)
        document.setVariableFillet(true)
        try await waitUntil(iterations: 400) { document.orientedVariableFilletEndpoints != nil }
        if try XCTUnwrap(document.orientedVariableFilletEndpoints).start.point.x > 30 { document.swapVariableFilletEnds() }
        document.setFilletMiddleRadius(true)
        await document.previewCommand {
            $0.amount = "2"; $0[.filletEndRadius] = "2"; $0[.filletMiddleRadius] = "6"; $0[.filletMiddlePercent] = "25"
        }
        func checkStation(_ body: EvaluatedBody, x: Double) async throws {
            let profile = try await service.section(of: body.scene.solid, origin: SIMD3(x, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(profile).area, 40 * 16 - (1 - Double.pi / 4) * 36, accuracy: 0.01)
        }
        try await checkStation(document.firstPreviewBody(), x: 15)
        document.swapVariableFilletEnds()
        await document.waitUntilIdle()
        try await checkStation(document.firstPreviewBody(), x: 45)
        await document.changeAndWait { $0[.filletMiddlePercent] = "100" }
        XCTAssertEqual(document.inputIssue?.fields, [.filletMiddlePercent]); XCTAssertFalse(document.canApplyPreview)
        await document.changeAndApply { $0[.filletMiddlePercent] = "25" }
        let finish = try XCTUnwrap(document.selectedRecord)
        try await history.reopen(document.part.package)
        let reopened = try await roundTrip(history)
        try await checkStation(firstBody(in: reopened), x: 45)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters, finish.parameters)
        document.editFeature(finish.id)
        XCTAssertEqual(document.command?[.filletMiddlePercent], "25")
        XCTAssertEqual(document.command?[.filletMiddleRadius], "6")
        try await waitUntil(iterations: 400) { !document.isCheckingVariableFilletEndpoints }
        document.setFilletMiddleRadius(false)
        await document.previewAndWait()
        assertSolid(try document.firstPreviewBody().scene.properties, volume: 60 * (640 - (1 - Double.pi / 4) * 4), volumeAccuracy: 1e-3)
    }

    @MainActor func testVariableFilletKeepsItsOrientedRadiiThroughPreviewAndReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(60, 40)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature.extrude(outline.id, distance: 16)
        func radius(_ name: String, _ value: Int) throws -> DocumentParameter {
            try .init(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await edit(history, editing: extrusion.id) {
            $0.manifest.features = [outline, extrusion]
            $0.manifest.setParameters([try radius("fillet_start", 2), try radius("fillet_end", 6)])
        }
        let stock = try firstBody(in: history), edgeKey = try frontFilletEdge(on: stock)
        let endpoints = try await service.variableFilletEndpoints(on: stock.scene.solid, edge: edgeKey)
        let ordered = [endpoints.start, endpoints.end].sorted { $0.point.x < $1.point.x }
        let left = ordered[0], right = ordered[1]
        assertDistance(left.point, SIMD3(0, 0, 16), accuracy: 1e-8)
        assertDistance(right.point, SIMD3(60, 0, 16), accuracy: 1e-8)
        XCTAssertNotEqual(left.key, right.key)
        let bottom = try await stock.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        // A perpendicular section loses the same square-minus-quarter-circle area at each local radius.
        func check(_ body: EvaluatedBody, height: Double, leftRadius: Double, rightRadius: Double) async throws {
            let properties = body.scene.properties, areaFactor = 1 - Double.pi / 4
            let radiusIntegral = 20 * (leftRadius * leftRadius + leftRadius * rightRadius + rightRadius * rightRadius)
            assertSolid(properties, volume: 60 * 40 * height - areaFactor * radiusIntegral, volumeAccuracy: 1e-3)
            assertDistance(properties.minimum, .zero, accuracy: 2e-7)
            assertDistance(properties.maximum, SIMD3(60, 40, height), accuracy: 2e-7)
            let solid = body.scene.solid
            let leftCap = try await body.planarFace(normal: SIMD3(-1, 0, 0), offset: 0, geometry: service)
            let rightCap = try await body.planarFace(normal: SIMD3(1, 0, 0), offset: 60, geometry: service)
            let (leftArea, _) = try await service.measure(solid, key: leftCap, kind: .area)
            let (rightArea, _) = try await service.measure(solid, key: rightCap, kind: .area)
            XCTAssertEqual(leftArea, 40 * height - areaFactor * leftRadius * leftRadius, accuracy: 1e-4)
            XCTAssertEqual(rightArea, 40 * height - areaFactor * rightRadius * rightRadius, accuracy: 1e-4)
            let quarterRadius = 0.75 * leftRadius + 0.25 * rightRadius
            let quarter = try await service.section(of: solid, origin: SIMD3(15, 0, 0), normal: SIMD3(1, 0, 0))
            XCTAssertEqual(try XCTUnwrap(quarter).area, 40 * height - areaFactor * quarterRadius * quarterRadius, accuracy: 1e-4)
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.selectCommandEdge(edgeKey, toggling: false)
        document.setVariableFillet(true)
        try await waitUntil(iterations: 400) { document.variableFilletContour?.edgeCount == 1 && document.command?.filletStartVertex != nil }
        XCTAssertEqual(document.variableFilletContour?.edgeCount, 1)
        if document.command?.filletStartVertex != left.key { document.swapVariableFilletEnds() }
        XCTAssertEqual(document.command?.filletStartVertex, left.key)
        XCTAssertEqual(document.command?.filletEndVertex, right.key)
        await document.previewCommand { $0.amount = "fillet_start"; $0[.filletEndRadius] = "fillet_end" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let initial = try document.firstPreviewBody()
        try await check(initial, height: 16, leftRadius: 2, rightRadius: 6)
        document.swapVariableFilletEnds()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let reversed = try document.firstPreviewBody()
        try await check(reversed, height: 16, leftRadius: 6, rightRadius: 2)
        await document.changeAndWait { $0[.filletEndRadius] = "-1 mm" }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.filletEndRadius])
        XCTAssertTrue(document.previewBodies.first?.scene.solid === reversed.scene.solid)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        await document.changeAndApply { $0[.filletEndRadius] = "fillet_end" }
        let feature = try XCTUnwrap(document.selectedRecord), version = BodyVersion(stock.id, feature.id)
        let inputs: [FeatureInput] = [.target(stock.version), .edge(stock.version, edgeKey)]
        XCTAssertEqual(feature.inputs, inputs)
        XCTAssertEqual(feature.expressions.map(\.field), [.amount, .filletEndRadius])
        XCTAssertEqual(feature.parameters, .variableFillet(try .init(startRadius: 2, endRadius: 6,
                                                                      startVertexKey: right.key, endVertexKey: left.key)))
        try await history.reopen(document.part.package)
        let applied = try XCTUnwrap(history.current.versions[version])
        let retainedBottom = try await applied.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let surviving = try await service.survivingFaceKeys([bottom], through: [applied.scene.solid])
        XCTAssertEqual(surviving, [retainedBottom])
        var edited = history.current.package
        edited.manifest.setParameters([try radius("fillet_start", 3), try radius("fillet_end", 5)])
        try edited.manifest.renameParameter("fillet_end", to: "outside_radius")
        let stockIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == extrusion.id })
        edited.manifest.features[stockIndex].parameters = .extrude(.init(distance: 18))
        let updated = try await history.prepare(edited, editing: extrusion.id)
        XCTAssertTrue(updated.downstreamProblems.isEmpty, updated.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(updated)
        let updatedBody = try XCTUnwrap(history.current.versions[version])
        try await check(updatedBody, height: 18, leftRadius: 5, rightRadius: 3)
        let updatedBottom = try await updatedBody.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        XCTAssertEqual(updatedBottom, retainedBottom)
        history.undo()
        try await check(try XCTUnwrap(history.current.versions[version]), height: 16, leftRadius: 6, rightRadius: 2)
        history.redo()
        let reopened = try await roundTrip(history, named: "Variable Radius Fillet.maccad")
        XCTAssertEqual(reopened.active, [stock.id: version])
        let reopenedBody = try XCTUnwrap(reopened.versions[version])
        try await check(reopenedBody, height: 18, leftRadius: 5, rightRadius: 3)
        let reopenedBottom = try await reopenedBody.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        XCTAssertEqual(reopenedBottom, retainedBottom)
        let saved = try XCTUnwrap(reopened.package.manifest.features.last)
        XCTAssertEqual(saved.inputs, inputs)
        XCTAssertEqual(saved.expressions.map(\.formula.text), ["fillet_start", "outside_radius"])
        XCTAssertEqual(saved.parameters, .variableFillet(try .init(startRadius: 3, endRadius: 5,
                                                                    startVertexKey: right.key, endVertexKey: left.key)))
        var broken = reopened.package
        let currentStock = try XCTUnwrap(reopened.versions[stock.version])
        let otherVertex = try XCTUnwrap(currentStock.scene.mesh.vertexReferences.first { ordinal, _ in
            let point = currentStock.scene.mesh.worldPoint(currentStock.scene.mesh.corners[Int(ordinal) - 1])
            return abs(point.z) < 1e-8
        })
        let featureIndex = try XCTUnwrap(broken.manifest.features.firstIndex { $0.id == feature.id })
        broken.manifest.features[featureIndex].parameters = .variableFillet(try .init(startRadius: 3, endRadius: 5,
                                                                                     startVertexKey: right.key,
                                                                                     endVertexKey: otherVertex.value))
        let blocked = try await history.prepare(broken)
        assertBlocked(blocked.result, feature: feature.id, fields: [.support])
        XCTAssertEqual(blocked.result.blockingReference(for: feature.id)?.featureID, extrusion.id)
    }

    private func filletLipOutline() -> SketchDraft {
        SketchDraft(entities: [SketchEntity(.line(.zero, Point2(50, 0))),
            SketchEntity(.arc(center: Point2(50, 10), radius: 10, startAngle: -.pi / 2, sweep: .pi / 2)),
            SketchEntity(.line(Point2(60, 10), Point2(60, 40))),
            SketchEntity(.line(Point2(60, 40), Point2(0, 40))), SketchEntity(.line(Point2(0, 40), .zero))
        ])
    }

    func testVariableFilletStationsAtOpenTangentJoinsSurviveReversal() async throws {
        let service = geometry
        let solid = try await service.extrude(filletLipOutline(), frame: SketchFrame(.xy), distance: 16)[0].solid
        let mesh = try await service.scene(for: solid).mesh
        let arc = try XCTUnwrap(mesh.edges.first { edge in
            edge.isCircular && !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy {
                abs($0.z - 16) < 1e-8
            }
        })
        let key = try XCTUnwrap(mesh.edgeReferences[arc.key])
        let chain = try await service.variableFilletContour(on: solid, edge: key)
        XCTAssertEqual(chain.edgeCount, 3)
        let ends = [chain.start, chain.end].sorted { $0.point.x < $1.point.x }
        let length = 50 + 5 * Double.pi + 30
        let firstJoin = 100 * 50 / length, secondJoin = 100 - 100 * 30 / length
        // Describe the same blend from opposite ends of the line–arc–line chain.
        let forward = try VariableFilletParameters(startRadius: 2, endRadius: 1, startVertexKey: ends[0].key, endVertexKey: ends[1].key,
                                                   stations: [.init(radius: 4, percent: firstJoin), .init(radius: 3, percent: secondJoin)])
        let reverse = try VariableFilletParameters(startRadius: 1, endRadius: 2, startVertexKey: ends[1].key, endVertexKey: ends[0].key,
                                                   stations: [.init(radius: 3, percent: 100 - secondJoin), .init(radius: 4, percent: 100 - firstJoin)])
        // The cubic reaches the mean of the bounding radii halfway along each span.
        let sections: [(origin: SIMD3<Double>, normal: SIMD3<Double>, width: Double, radius: Double)] = [
            (SIMD3(25, 0, 0), SIMD3(1, 0, 0), 40, 3),
            (SIMD3(50, 10, 0), simd_normalize(SIMD3<Double>(1, 1, 0)), 30 * sqrt(2.0) + 10, 3.5),
            (SIMD3(0, 25, 0), SIMD3(0, 1, 0), 60, 2)
        ]
        for parameters in [forward, reverse] {
            let blend = try await service.variableFillet(solid, edge: key, parameters: parameters)
            for section in sections {
                let cut = try await service.section(of: blend, origin: section.origin, normal: section.normal)
                let removed = (1 - Double.pi / 4) * section.radius * section.radius
                XCTAssertEqual(try XCTUnwrap(cut).area, section.width * 16 - removed, accuracy: 0.01)
            }
        }
    }

    @MainActor func testVariableFilletTapersAcrossAnOpenTangentChain() async throws {
        let service = geometry, history = makeHistory(geometry: service), profile = Feature.sketch(filletLipOutline())
        let thickness = FeatureExpression(field: .amount, formula: try .init("stock_thickness", unit: .mm))
        let extrusion = Feature.extrude(profile.id, distance: 16, expressions: [thickness])
        func parameters(height: Int, start: Int, end: Int) throws -> [DocumentParameter] {
            try [("stock_thickness", height), ("lip_start", start), ("lip_end", end)].map { name, value in
                try DocumentParameter(name: name, kind: .length, formula: .init("\(value) mm", unit: .mm))
            }
        }
        try await edit(history, editing: extrusion.id) {
            $0.manifest.features = [profile, extrusion]
            $0.manifest.setParameters(try parameters(height: 16, start: 2, end: 5))
        }
        let stock = try firstBody(in: history), mesh = stock.scene.mesh
        let topEdges = mesh.edges.filter { edge in
            !edge.points.isEmpty && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy { abs($0.z - 16) < 1e-8 }
        }
        let arc = try XCTUnwrap(topEdges.first(where: \.isCircular))
        let line = try XCTUnwrap(topEdges.first { edge in
            edge.isStraight && mesh.edgePoints[edge.points].map(mesh.worldPoint).allSatisfy { abs($0.y) < 1e-8 }
        })
        let arcKey = try XCTUnwrap(mesh.edgeReferences[arc.key]), lineKey = try XCTUnwrap(mesh.edgeReferences[line.key])
        let arcContour = try await service.variableFilletContour(on: stock.scene.solid, edge: arcKey)
        let lineContour = try await service.variableFilletContour(on: stock.scene.solid, edge: lineKey)
        XCTAssertEqual(arcContour.edgeCount, 3); XCTAssertEqual(lineContour.edgeCount, 3)
        let endpoints = [arcContour.start, arcContour.end].sorted { $0.point.x < $1.point.x }
        let start = endpoints[0], end = endpoints[1]
        XCTAssertEqual([lineContour.start, lineContour.end].sorted { $0.point.x < $1.point.x }, endpoints)
        assertDistance(start.point, SIMD3(0, 0, 16), accuracy: 1e-8)
        assertDistance(end.point, SIMD3(60, 40, 16), accuracy: 1e-8)
        // A section normal to the lip loses a square minus a quarter circle at the local radius.
        let areaFactor = 1 - Double.pi / 4, arcLength = 5 * Double.pi, chainLength = 80 + arcLength
        let sections: [(origin: SIMD3<Double>, normal: SIMD3<Double>, width: Double, distance: Double)] = [
            (SIMD3(25, 0, 0), SIMD3(1, 0, 0), 40, 25),
            (SIMD3(50, 10, 0), simd_normalize(SIMD3<Double>(1, 1, 0)), 30 * sqrt(2.0) + 10, 50 + arcLength / 2),
            (SIMD3(0, 25, 0), SIMD3(0, 1, 0), 60, 65 + arcLength)
        ]
        func check(_ body: EvaluatedBody, height: Double, first: Double, last: Double) async throws {
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            assertDistance(body.scene.properties.minimum, .zero, accuracy: 1e-6)
            assertDistance(body.scene.properties.maximum, SIMD3(60, 40, height), accuracy: 1e-6)
            for section in sections {
                let profile = try await service.section(of: body.scene.solid, origin: section.origin, normal: section.normal)
                let radius = first + (last - first) * section.distance / chainLength
                XCTAssertEqual(try XCTUnwrap(profile).area, section.width * height - areaFactor * radius * radius, accuracy: 0.002)
            }
            for (normal, offset, width, radius) in [
                (SIMD3<Double>(-1, 0, 0), 0.0, 40.0, first), (SIMD3<Double>(0, 1, 0), 40.0, 60.0, last)
            ] {
                let cap = try await body.planarFace(normal: normal, offset: offset, geometry: service)
                let (area, _) = try await service.measure(body.scene.solid, key: cap, kind: .area)
                XCTAssertEqual(area, width * height - areaFactor * radius * radius, accuracy: 0.001)
            }
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectBody(stock.id)
        document.beginCommand(.fillet)
        document.setVariableFillet(true)
        document.selectCommandEdge(arcKey, toggling: false)
        try await waitUntil(iterations: 400) { document.orientedVariableFilletEndpoints != nil }
        if document.command?.filletStartVertex != start.key { document.swapVariableFilletEnds() }
        for seed in [lineKey, arcKey] {
            document.selectCommandEdge(seed, toggling: false)
            try await waitUntil(iterations: 400) { document.orientedVariableFilletEndpoints != nil }
            XCTAssertEqual(document.orientedVariableFilletEndpoints?.start.key, start.key)
            XCTAssertEqual(document.orientedVariableFilletEndpoints?.end.key, end.key)
        }
        await document.applyCommand { $0.amount = "lip_start"; $0[.filletEndRadius] = "lip_end" }
        let fillet = try XCTUnwrap(document.selectedRecord)
        let expressions = [FeatureExpression(field: .amount, formula: try .init("lip_start", unit: .mm)),
            FeatureExpression(field: .filletEndRadius, formula: try .init("lip_end", unit: .mm))
        ]
        let inputs: [FeatureInput] = [.target(stock.version), .edge(stock.version, arcKey)]
        XCTAssertEqual(fillet.inputs, inputs)
        XCTAssertEqual(fillet.expressions, try capturedTestExpressions(expressions, in: document.part.package.manifest))
        try await history.reopen(document.part.package)
        let version = BodyVersion(stock.id, fillet.id), result = try XCTUnwrap(history.current.versions[version])
        try await check(result, height: 16, first: 2, last: 5)
        var edited = history.current.package
        edited.manifest.setParameters(try parameters(height: 18, start: 3, end: 4))
        let replay = try await history.prepare(edited, editing: extrusion.id)
        XCTAssertTrue(replay.downstreamProblems.isEmpty, replay.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(replay)
        try await check(try XCTUnwrap(history.current.versions[version]), height: 18, first: 3, last: 4)
        history.undo()
        XCTAssertTrue(history.current.versions[version]?.scene.solid === result.scene.solid)
        history.redo()
        let reopened = try await roundTrip(history, named: "Variable Lip.maccad")
        XCTAssertEqual(reopened.active, [stock.id: version])
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, inputs)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, try capturedTestExpressions(expressions, in: reopened.package.manifest))
        try await check(try XCTUnwrap(reopened.versions[version]), height: 18, first: 3, last: 4)
        let disk = SketchDraft.circleDraft(.zero, radius: 10)
        let cylinder = try await service.extrude(disk, frame: SketchFrame(.xy), distance: 16)[0].solid
        let cylinderMesh = try await service.scene(for: cylinder).mesh
        let rim = try XCTUnwrap(cylinderMesh.edges.first(where: \.isCircular))
        let rimKey = try XCTUnwrap(cylinderMesh.edgeReferences[rim.key])
        try await assertGeometryFailure("A closed rim has no distinct ends for a variable radius.") {
            _ = try await service.variableFilletContour(on: cylinder, edge: rimKey)
        } verify: { failure in XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.edges]) }
    }

    func testEdgeFinishRejectsAnUnsupportedSeamEvenWithAValidEdge() async throws {
        let profile = SketchDraft.circleDraft(.zero, radius: 8)
        let extrusion = try await geometry.extrude(profile, frame: SketchFrame(.xy), distance: 10)
        let source = try XCTUnwrap(extrusion.first?.solid), payload = try await geometry.encodeBRep(source)
        let cylinder = try await geometry.decodeBRep(payload), scene = try await geometry.scene(for: cylinder)
        let mesh = scene.mesh
        let seam = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points]
            guard let first = points.first, let last = points.last else { return false }
            return abs(last.z - first.z) > 9
        })
        let rim = try XCTUnwrap(mesh.edges.first { $0.points.count > 4 })
        let rimKey = try XCTUnwrap(mesh.edgeReferences[rim.key]), seamKey = try XCTUnwrap(mesh.edgeReferences[seam.key])
        _ = try await geometry.fillet(cylinder, edges: [rimKey], radius: 1)
        for chamfer in [false, true] {
            try await expectGeometryFailure("A seam cannot be accepted as part of an edge finish.") {
                _ = try await geometry.fillet(cylinder, edges: [rimKey, seamKey], radius: 1, chamfer: chamfer)
            } verify: { failure in
                XCTAssertEqual(failure.kind, .unsupportedTopology); XCTAssertEqual(failure.fields, [.edges])
                XCTAssertEqual(failure.inputIndex, 1)
            }
        }
        try await expectGeometryFailure("An edge finish needs at least one edge.") {
            _ = try await geometry.fillet(cylinder, edges: [], radius: 1)
        } verify: { failure in
            XCTAssertEqual(failure.kind, .missingInput); XCTAssertEqual(failure.fields, [.edges])
        }
        let unchanged = try await geometry.properties(of: cylinder)
        XCTAssertEqual(unchanged.volume, scene.properties.volume, accuracy: 1e-6)
    }

    @MainActor func testRevolveFollowsSketchAxesAndAReferencedStockEdgeThroughReplay() async throws {
        let service = geometry, history = makeHistory(geometry: service), frame = SketchFrame(.xy)
        var stockDraft = SketchDraft()
        let stockCurves = try stockDraft.rectangle(Point2(-16, -10), Point2(-4, 2), dimensioned: true)
        let width = try XCTUnwrap(stockDraft.constraints.first {
            $0.kind == .length && $0.refs == [SketchRef(stockCurves[0], .entity)]
        })
        let name = try ParameterFormula("axis_stock_width", unit: .mm)
        let stockOutline = Feature.sketch(stockDraft, name: "Axis Stock Outline", expressions: [.init(field: .sketchDimension(.scalar(width.id)), formula: name)])
        let stock = Feature.extrude(stockOutline.id, distance: 4, direction: .reverse, name: "Axis Stock")
        var profileDraft = SketchDraft()
        try profileDraft.rectangle(Point2(10, 6), Point2(18, 16), dimensioned: true)
        let profile = Feature.sketch(profileDraft, name: "Turning Section")
        func parameters(width: Int) throws -> [DocumentParameter] {
            [.init(name: "axis_stock_width", kind: .length, formula: try ParameterFormula("\(width) mm", unit: .mm)),
                .init(name: "turn_angle", kind: .angle, formula: try ParameterFormula("180 deg", unit: .mm))
            ]
        }
        try await edit(history, editing: profile.id) {
            $0.manifest.setParameters(try parameters(width: 12))
            $0.manifest.features += [stockOutline, stock, profile]
        }
        let stockBody = try firstBody(in: history), mesh = stockBody.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return edge.isStraight && !points.isEmpty && points.allSatisfy { abs($0.x + 4) < 1e-8 && abs($0.z) < 1e-8 }
        })
        let edgeKey = try XCTUnwrap(mesh.edgeReferences[edge.key])
        let offsetStock = Feature.extrude(stockOutline.id, distance: 4, direction: .reverse,
                                          name: "Offset Stock", startOffset: 16)
        try await append(offsetStock, to: history)
        let offPlaneCopy = try bodyFor(offsetStock.id, in: history)
        XCTAssertNotEqual(offPlaneCopy.version, stockBody.version)
        XCTAssertTrue(offPlaneCopy.scene.mesh.edgeReferences.values.contains(edgeKey))
        let inputs: [FeatureInput] = [.profile(profile.id), .edge(stockBody.version, edgeKey)], root = try temporaryFolder()
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: root, assertNoError: false)
        document.selectFeature(profile.id)
        document.beginCommand(.revolve)
        let featureID = try XCTUnwrap(document.command?.id)
        XCTAssertTrue(document.axes(in: profile.id).isEmpty)
        document.changeCommand { $0.amount = "turn_angle" }
        func preview() async throws -> EvaluatedBody {
            await document.previewAndAssert()
            return try XCTUnwrap(document.previewBodies.first { $0.version.featureId == featureID })
        }
        document.setRevolveAxisSource(.sketchX)
        let aboutX = try await preview()
        XCTAssertEqual(aboutX.scene.properties.volume, 880 * .pi, accuracy: 1e-6)
        XCTAssertEqual(aboutX.scene.properties.maximum.z, 16, accuracy: 1e-7)
        XCTAssertEqual(aboutX.scene.properties.minimum.z, 0, accuracy: 1e-7)
        document.setRevolveAxisSource(.sketchY)
        let aboutY = try await preview()
        XCTAssertEqual(aboutY.scene.properties.volume, 1120 * .pi, accuracy: 1e-6)
        XCTAssertEqual(aboutY.scene.properties.minimum.z, -18, accuracy: 1e-7)
        XCTAssertEqual(aboutY.scene.properties.maximum.z, 0, accuracy: 1e-7)
        document.setRevolveAxisSource(.referenceEdge)
        document.toggleRevolveAxisEdgePicking()
        XCTAssertTrue(document.isPickingRevolveAxisEdge)
        let axes = try XCTUnwrap(document.revolveAxisPickEdges)
        XCTAssertTrue(axes.contains(.init(body: stockBody.version, key: edgeKey)))
        XCTAssertFalse(axes.contains(.init(body: offPlaneCopy.version, key: edgeKey)))
        let size = CGSize(width: 512, height: 512)
        var camera = Camera()
        camera.angles = Camera.Orientation.right.angles
        camera.fit(minimum: stockBody.scene.properties.minimum, maximum: offPlaneCopy.scene.properties.maximum)
        func pickAxis(at world: SIMD3<Double>, allowed: Set<ModelCommand.EdgeSlot>? = nil) -> SceneDocument.Pick? {
            let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(world - camera.center), 1)
            let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
            guard case .solid(let hit)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                      bodies: document.visibleGeometry, kind: .edge,
                                                                      persistentEdgesOnly: true, allowedEdges: allowed) else { return nil }
            return hit
        }
        let originalPoint = SIMD3<Double>(-4, -4, 0), copyPoint = originalPoint + SIMD3(0, 0, 16)
        XCTAssertEqual(pickAxis(at: copyPoint)?.version, offPlaneCopy.version)
        XCTAssertEqual(pickAxis(at: copyPoint)?.key, edgeKey); XCTAssertNil(pickAxis(at: copyPoint, allowed: axes))
        camera.angles = Camera.Orientation.top.angles
        XCTAssertNil(pickAxis(at: originalPoint + SIMD3(-1, 0, 0), allowed: axes),
                     "The off-plane copy must still occlude the axis underneath it.")
        camera.angles = Camera.Orientation.right.angles
        let picked = try XCTUnwrap(pickAxis(at: originalPoint, allowed: axes))
        XCTAssertEqual(picked.version, stockBody.version); XCTAssertEqual(picked.key, edgeKey)
        document.select(picked, additive: false, generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingRevolveAxisEdge)
        await document.waitUntilIdle()
        let aboutEdge = try await preview()
        XCTAssertEqual(aboutEdge.scene.properties.volume, 1440 * .pi, accuracy: 1e-6)
        document.applyPreview()
        let version = aboutEdge.version
        func checkEdgeRevolve(volume: Double) throws {
            XCTAssertEqual(document.part.active[version.bodyId], version)
            let body = try XCTUnwrap(document.part.versions[version])
            XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-6)
            let record = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == featureID })
            XCTAssertEqual(record.inputs, inputs)
            guard case .revolve(let parameters) = record.parameters else { return XCTFail("Expected the committed Revolve feature.") }
            XCTAssertEqual(parameters.axis, .referenceEdge); XCTAssertEqual(parameters.angle, .pi, accuracy: 1e-10)
            XCTAssertEqual(record.expressions.first { $0.field == .amount }?.formula, try ParameterFormula("turn_angle", unit: .mm).bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        }
        try checkEdgeRevolve(volume: 1440 * .pi)
        document.applyParameters(try parameters(width: 14), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        try checkEdgeRevolve(volume: 1280 * .pi)
        document.undo()
        try checkEdgeRevolve(volume: 1440 * .pi)
        document.redo()
        try checkEdgeRevolve(volume: 1280 * .pi)
        try await reopenSaved(document, in: root, named: "Turning Profile.maccad")
        try checkEdgeRevolve(volume: 1280 * .pi)
        try await history.reopen(document.part.package)
        var offPlane = history.current.package
        let outlineIndex = try XCTUnwrap(offPlane.manifest.features.firstIndex { $0.id == stockOutline.id })
        offPlane.manifest.features[outlineIndex].parameters = .sketch(.init(frame: frame, draft: stockDraft, planeOffset: 1))
        let movedAxis = try await history.prepare(offPlane, editing: stockOutline.id)
        XCTAssertEqual(movedAxis.downstreamProblems.map(\.id), [featureID])
        XCTAssertEqual(movedAxis.result.states[featureID]?.title, "Blocked")
        await document.openCopy(movedAxis.result.package).value
        document.editFeature(featureID)
        XCTAssertEqual(document.command?.revolveAxisSource, .referenceEdge)
        XCTAssertEqual(document.inputIssue?.fields, [.axis])
        document.setRevolveAxisSource(.sketchY)
        let repaired = try await preview()
        XCTAssertEqual(repaired.version, version)
        XCTAssertEqual(repaired.scene.properties.volume, 1120 * .pi, accuracy: 1e-6)
        document.applyPreview()
        XCTAssertEqual(document.part.active[version.bodyId], version)
        XCTAssertEqual(document.part.states[featureID]?.title, "Valid")
    }

    @MainActor func testRevolveRepairsTheHistoricalAxisBeforeALaterStockMove() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(12, 12), origin: Point2(-16, -10),
                                                                     thickness: 4, direction: .reverse)
        let profile = try await add(Feature.rectSketch(Point2(10, 6), Point2(18, 16)), to: history)
        func axisKey(on body: EvaluatedBody) throws -> String {
            try body.edgeKey { points in
                points.count == 2 && points.allSatisfy { abs($0.x + 4) < 1e-8 && abs($0.z) < 1e-8 }
            }
        }
        let oldKey = try axisKey(on: stock), angle = try ParameterFormula("turn_angle", unit: .mm)
        let revolve = Feature(.revolve(.init(angle: .pi, axis: .referenceEdge)),
                              inputs: [.profile(profile.id), .edge(stock.version, oldKey)], name: "Turned Profile",
                              expressions: [.init(field: .amount, formula: angle)])
        try await edit(history, editing: revolve.id) {
            $0.manifest.setParameters([.init(name: "turn_angle", kind: .angle, formula: try ParameterFormula("180 deg", unit: .mm))])
            $0.manifest.features.append(revolve)
        }
        let turned = try bodyFor(revolve.id, in: history)
        let moved = try await add(.transform(.init(translation: SIMD3(500, 0, 20))), inputs: [.target(stock.version)],
                                  name: "Move Stock After Revolve", to: history)
        let stockSketch = try XCTUnwrap(extrusion.inputs.first?.producer)
        let blocked = try await editFeature(stockSketch, in: history) { feature in
            guard case .sketch(let parameters) = feature.parameters else { return XCTFail("Expected the stock sketch.") }
            feature.parameters = .sketch(.init(frame: parameters.frame, draft: parameters.draft, planeOffset: 4))
        }
        assertBlocked(blocked.result, feature: revolve.id, fields: [.axis])
        let historical = try XCTUnwrap(blocked.result.versions[stock.version]), newKey = try axisKey(on: historical)
        XCTAssertNotEqual(newKey, oldKey)
        XCTAssertEqual(blocked.result.active[stock.id], BodyVersion(stock.id, moved.id))

        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Historical Axis.maccad")
        _ = try await NativePackage.save(blocked.result.package, to: file)
        let document = try await openDocument(at: file)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.editFeature(revolve.id)
        XCTAssertEqual(document.inputIssue?.fields, [.axis]); XCTAssertTrue(document.isPickingRevolveAxisEdge)
        XCTAssertEqual(document.visibleGeometry.map(\.version), [stock.version])
        let choices = try XCTUnwrap(document.revolveAxisPickEdges)
        XCTAssertEqual(Set(choices.map(\.body)), [stock.version])
        XCTAssertTrue(choices.contains(.init(body: stock.version, key: newKey)))
        XCTAssertFalse(choices.contains(.init(body: stock.version, key: oldKey)))
        document.cancelCommand()
        XCTAssertFalse(document.isPickingRevolveAxisEdge)
        XCTAssertEqual(document.command?.revolveAxisEdge?.key, oldKey)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.toggleRevolveAxisEdgePicking()
        document.orient(.bottom, animated: false)
        XCTAssertTrue(document.canFitRevolveAxisChoices)
        document.fitRevolveAxisChoices()
        assertDistance(document.camera.center, SIMD3(-10, -4, 0), accuracy: 1e-9)
        let size = CGSize(width: 512, height: 512), camera = document.camera
        let clip = camera.matrix(aspect: 1, relativeTo: camera.center) * SIMD4(SIMD3<Float>(SIMD3(-4, -4, 0) - camera.center), 1)
        let cursor = (SIMD2(clip.x, clip.y) / clip.w + 1) * 256
        guard case .solid(let pick)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera,
                                                                  bodies: document.visibleGeometry, kind: .edge,
                                                                  persistentEdgesOnly: true, allowedEdges: choices)
        else { return XCTFail("The viewport did not pick the historical axis.") }
        XCTAssertEqual(pick.key, newKey)
        document.select(pick, additive: false, generation: document.viewportGeneration)
        await document.applyAndWait()
        let repaired = try bodyFor(revolve.id, in: document.part)
        XCTAssertEqual(repaired.version, turned.version)
        XCTAssertEqual(repaired.scene.properties.volume, 1440 * .pi, accuracy: 1e-6)
        XCTAssertEqual(document.selectedRecord?.inputs, [.profile(profile.id), .edge(stock.version, newKey)])
        XCTAssertEqual(document.selectedRecord?.expressions.first?.formula, try angle.bindingParameters(to: document.part.package.manifest.parameterIDsByName))
        XCTAssertEqual(document.part.active[stock.id], BodyVersion(stock.id, moved.id))
        document.undo()
        assertBlocked(document.part, feature: revolve.id, fields: [.axis])
        document.redo()
        try await reopenSaved(document, in: directory, named: "Repaired Axis.maccad")
        assertValid(document.part, revolve.id, moved.id)
        XCTAssertEqual(document.part.active[turned.id], turned.version)
    }

    func testRevolveAxisSourceRoundTripsWhilePreservingLegacyConstructionLineRecords() throws {
        let constructionID = CADID(), legacy = RevolveParameters(angle: .pi, axisEntityId: constructionID)
        let encoder = JSONEncoder(), decoder = JSONDecoder(), encoded = try encoder.encode(legacy)
        let legacyFields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(legacyFields["axisEntityId"] as? String, constructionID.description)
        XCTAssertNil(legacyFields["axis"])
        XCTAssertEqual(try decoder.decode(RevolveParameters.self, from: encoded), legacy)
        let axes: [(RevolveParameters.Axis, String)] = [(.sketchX, "sketchX"), (.sketchY, "sketchY"), (.referenceEdge, "referenceEdge")]
        for (axis, label) in axes {
            let parameters = RevolveParameters(angle: .pi, axis: axis), encoded = try encoder.encode(parameters)
            var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(fields["axis"] as? String, label); XCTAssertNil(fields["axisEntityId"])
            XCTAssertEqual(try decoder.decode(RevolveParameters.self, from: encoded), parameters)
            fields["axisEntityId"] = constructionID.description
            let conflicting = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertThrowsError(try decoder.decode(RevolveParameters.self, from: conflicting))
        }
    }

    @MainActor func testRevolveContoursShareAnAxisForStockAndGrooveThroughReplay() async throws {
        let service = geometry, evaluator = PartEvaluator(geometry: service)
        let history = PartHistory(evaluator: evaluator)
        var draft = SketchDraft()
        let shaft = try draft.rectangle(.zero, Point2(50, 12), dimensioned: true)
        let groove = try draft.rectangle(Point2(20, 9), Point2(25, 14), dimensioned: true)
        let axis = SketchEntity(.line(Point2(-5, 0), Point2(55, 0)), construction: true)
        let guide = SketchEntity(.line(Point2(-2, 17), Point2(52, 17)))
        draft.entities += [axis, guide]
        let width = try XCTUnwrap(draft.constraints.first { $0.kind == .length && $0.refs == [SketchRef(groove[0], .entity)] })
        func grooveWidth(_ value: String) throws -> DocumentParameter {
            .init(name: "groove_width", kind: .length, formula: try ParameterFormula(value, unit: .mm))
        }
        let layout = Feature.sketch(draft, name: "Turning Layout", expressions: [.init(field: .sketchDimension(.scalar(width.id)),
                                                 formula: try ParameterFormula("groove_width", unit: .mm))])
        try await edit(history, editing: layout.id) {
            $0.manifest.setParameters(try [grooveWidth("5 mm")])
            $0.manifest.features.append(layout)
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, assertNoError: false)
        document.selectFeature(layout.id)
        document.beginCommand(.revolve)
        await document.previewAndWait()
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.setUsesSelectedContours(true)
        XCTAssertEqual(document.command?.axis, axis.id)
        XCTAssertEqual(Set(document.profileContourOptions.map { Set($0.entities) }), Set([Set(shaft), Set(groove)]))
        document.toggleProfileContourPicking()
        XCTAssertTrue(document.isPickingProfileContour)
        document.selectSketchPath(.init(profile: layout.id, entity: axis.id, isAxis: true), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(document.command?.profileCurveIDs, [])
        document.selectSketchPath(.init(profile: layout.id, entity: shaft[1], isAxis: false), additive: false,
                                  generation: document.viewportGeneration)
        XCTAssertEqual(Set(try XCTUnwrap(document.command?.profileCurveIDs)), Set(shaft))
        XCTAssertEqual(document.command?.axis, axis.id)
        document.toggleProfileContourPicking()
        await document.waitUntilIdle()
        await document.previewAndAssert()
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, 7_200 * .pi, accuracy: 1e-7)
        document.applyPreview()
        let turning = try XCTUnwrap(document.selectedRecord), stock = try document.firstBody()
        document.selectFeature(layout.id)
        document.beginCommand(.revolve)
        document.changeCommand { $0.mode = .cut; $0.target = stock.version }
        document.setUsesSelectedContours(true)
        let grooveOption = try XCTUnwrap(document.profileContourOptions.first { Set($0.entities) == Set(groove) })
        document.toggleProfileContour(grooveOption.id)
        await document.previewAndAssert()
        let before = document.part.package.manifest.revision, groovePreview = try document.firstPreviewBody()
        let initialVolume = 6_885 * Double.pi
        XCTAssertEqual(groovePreview.id, stock.id)
        XCTAssertEqual(groovePreview.scene.properties.volume, initialVolume, accuracy: 1e-7)
        await document.changeAndWait { $0.axis = CADID() }
        XCTAssertFalse(document.canApplyPreview); XCTAssertEqual(document.inputIssue?.fields, [.axis])
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, initialVolume, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest.revision, before)
        await document.changeAndApply { $0.axis = axis.id }
        let cut = try XCTUnwrap(document.selectedRecord), cutBody = try document.firstBody()
        XCTAssertEqual(cutBody.id, stock.id)
        try await history.reopen(document.part.package)
        let end = try await cutBody.planarFace(normal: SIMD3(1, 0, 0), offset: 50, geometry: service)
        let endFrame = try await service.frame(of: end, on: cutBody.scene.solid)
        let witness = try await add(.sketch(.init(frame: endFrame, draft: try SketchDraft.rectangle(Point2(2, 2), Point2(3, 3)))),
                              inputs: [.face(cutBody.version, end)], to: history)
        var edited = history.current.package
        edited.manifest.setParameters(try [grooveWidth("7 mm")])
        let update = try await history.prepare(edited, editing: layout.id)
        XCTAssertTrue(update.downstreamProblems.isEmpty, update.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(update)
        let updatedVolume = 6_759 * Double.pi
        func check(_ result: PartEvaluation, expected: Double) async throws {
            XCTAssertEqual(result.active, [stock.id: cutBody.version])
            XCTAssertEqual(result.states[witness.id], .valid)
            let uncut = try XCTUnwrap(result.versions[stock.version])
            XCTAssertEqual(uncut.scene.properties.volume, 7_200 * .pi, accuracy: 1e-7)
            let grooved = try XCTUnwrap(result.versions[cutBody.version])
            XCTAssertEqual(grooved.scene.properties.volume, expected, accuracy: 1e-7)
            XCTAssertEqual(grooved.scene.properties.solidCount, 1)
            let face = try await service.plane(ofFace: end, on: grooved.scene.solid)
            XCTAssertEqual(face.origin.x, 50, accuracy: 1e-8)
        }
        try await check(history.current, expected: updatedVolume)
        history.undo()
        try await check(history.current, expected: initialVolume)
        history.redo()
        try await check(history.current, expected: updatedVolume)
        let file = try temporaryFolder().appendingPathComponent("Shared Turning Layout.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let saved = try await NativePackage.open(file), reopened = try await evaluator.evaluate(saved)
        try await check(reopened, expected: updatedVolume)
        for (record, ids) in [(turning, shaft), (cut, groove)] {
            let restored = try XCTUnwrap(reopened.package.manifest.features.first { $0.id == record.id })
            guard case .revolve(let parameters) = restored.parameters else { return XCTFail("Expected a revolve.") }
            XCTAssertEqual(restored.inputs.first, .profile(layout.id))
            XCTAssertEqual(parameters.axisEntityId, axis.id)
            XCTAssertEqual(Set(try XCTUnwrap(parameters.profileCurveIDs)), Set(ids))
        }
    }

    @MainActor func testRevolvedJoinAndCutKeepTheTargetBodyThroughReplay() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        func revolve(radius: Double, from low: Double, to high: Double, mode: ExtrudeParameters.Mode,
                     target: BodyVersion? = nil) async throws -> EvaluatedBody {
            var profile = try SketchDraft.rectangle(Point2(0, low), Point2(radius, high))
            let axis = SketchEntity(.line(Point2(0, -2), Point2(0, 12)), construction: true)
            profile.entities.append(axis)
            let sketch = try await add(Feature.sketch(profile), to: history)
            var inputs: [FeatureInput] = [.profile(sketch.id)]
            if let target { inputs.append(.target(target)) }
            try await append(Feature(.revolve(.init(angle: 2 * .pi, mode: mode, axisEntityId: axis.id)), inputs: inputs), to: history)
            return try firstBody(in: history)
        }
        let base = try await revolve(radius: 4, from: 0, to: 5, mode: .newBody)
        XCTAssertEqual(base.scene.properties.volume, 80 * .pi, accuracy: 0.001)
        let joined = try await revolve(radius: 3, from: 3, to: 8, mode: .join, target: base.version)
        XCTAssertEqual(joined.id, base.id); XCTAssertEqual(joined.scene.properties.volume, 107 * .pi, accuracy: 0.001)
        let cut = try await revolve(radius: 1, from: -1, to: 9, mode: .cut, target: joined.version)
        XCTAssertEqual(cut.id, base.id); XCTAssertEqual(cut.scene.properties.volume, 99 * .pi, accuracy: 0.001)
        XCTAssertEqual(cut.scene.properties.solidCount, 1)
        let saved = try temporaryFolder().appendingPathComponent("Turned Sleeve.maccad")
        try await NativePackage.save(history.current.package, to: saved)
        let reopened = try await evaluator.evaluate(NativePackage.open(saved))
        XCTAssertEqual(reopened.active[base.id], cut.version)
        XCTAssertTrue(reopened.states.values.allSatisfy { $0 == .valid })
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, 99 * .pi, accuracy: 0.001)
    }

    @MainActor func testRectangularRevolvedGroovesReplayNamedPitchAndKeepTheirRimReferences() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(Point2(-30, -20), Point2(30, 20)))),
                              inputs: [.datum(.xy)])
        let extrusion = Feature.extrude(outline.id, distance: 8)
        try await append([outline, extrusion], to: history)
        let stock = try firstBody(in: history)
        var groove = try SketchDraft.rectangle(Point2(-14, 6), Point2(-12, 9))
        let axis = SketchEntity(.line(Point2(-18, 4), Point2(-18, 11)), construction: true)
        groove.entities.append(axis)
        let profile = try await add(Feature.sketch(groove, on: .xz), to: history)
        func pitch(_ text: String) throws -> DocumentParameter {
            .init(name: "groove_pitch", kind: .length, formula: try ParameterFormula(text, unit: .mm))
        }
        var setup = history.current.package
        setup.manifest.setParameters(try [pitch("18 mm")])
        let directory = try temporaryFolder()
        let document = try await openDocument(copyOf: setup, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.selectFeature(profile.id)
        document.beginCommand(.revolve)
        document.changeCommand {
            $0.axis = axis.id
            $0.mode = .cut
            $0.amount = "360"
            $0.setPatternKind(.rectangular, unit: .mm)
            $0.patternColumns = "3"
            $0.patternRows = "1"
            $0.columnSpacing = "groove_pitch"
        }
        document.setCommandBody(stock.version, for: .target)
        let layout = try XCTUnwrap(document.viewportSketchPatternLayout)
        XCTAssertEqual(layout.frame, SketchFrame(.xz))
        XCTAssertEqual(layout.entities.filter(\.construction).map(\.id), [axis.id])
        await document.previewAndAssert()
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(preview.id, stock.id)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 120 * .pi, accuracy: 1e-6)
        await document.changeAndWait { $0.columnSpacing = "0" }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === preview.scene.solid)
        await document.changeAndApply { $0.columnSpacing = "groove_pitch" }
        let revolve = try XCTUnwrap(document.selectedRecord), version = BodyVersion(stock.id, revolve.id)
        document.editSelected()
        XCTAssertEqual(document.command?.axis, axis.id)
        XCTAssertEqual(document.command?.columnSpacing, "groove_pitch")
        document.cancelEditing()
        func rimKeys(in result: PartEvaluation, pitch: Double) throws -> [String] {
            XCTAssertEqual(result.active[stock.id], version); XCTAssertEqual(result.states[revolve.id], .valid)
            XCTAssertEqual(result.patternCutDiagnostics[revolve.id]?.positionsWithoutMaterial, [])
            let body = try XCTUnwrap(result.versions[version])
            assertSolid(body.scene.properties, volume: 19_200 - 120 * .pi, volumeAccuracy: 1e-6)
            let mesh = body.scene.mesh
            return try (0..<3).map { position in
                let center = SIMD3(-18 + Double(position) * pitch, 0, 8)
                let rim = try XCTUnwrap(mesh.circularEdges.first {
                    abs($0.radius - 6) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                })
                return try XCTUnwrap(mesh.edgeReferences[rim.key])
            }
        }
        try await history.reopen(document.part.package)
        let rims = try rimKeys(in: history.current, pitch: 18)
        XCTAssertEqual(Set(rims).count, 3)
        try await edit(history, checkDownstream: true) { $0.manifest.setParameters(try [pitch("16 mm")]) }
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 16), rims)
        history.undo()
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 18), rims)
        history.redo()
        XCTAssertEqual(try rimKeys(in: history.current, pitch: 16), rims)
        let reopened = try await roundTrip(history, in: directory, named: "Revolved Grooves.maccad")
        XCTAssertEqual(try rimKeys(in: reopened, pitch: 16), rims)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, revolve.expressions)
    }

    @MainActor func testRevolvedCircularJoinAndCutRotateTheToolAxisAtEveryPosition() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        let frame = SketchFrame(.xy), outline = try Feature.rectSketch(Point2(-20, -20), Point2(20, 20))
        let extrusion = Feature.extrude(outline.id, distance: 8, direction: .symmetric)
        try await append([outline, extrusion], to: history)
        let stock = try firstBody(in: history)
        var tool = try SketchDraft.rectangle(Point2(14, 0), Point2(22, 2))
        let axis = SketchEntity(.line(Point2(9, 0), Point2(24, 0)), construction: true)
        tool.entities.append(axis)
        let profile = try await add(.sketch(.init(frame: frame, draft: tool)), inputs: [.datum(.xy)], to: history)
        let clockwise = try CircularCutPattern(count: 3, center: .zero, sweep: -.pi)
        let grid = try RectangularCutPattern(columns: 1, rows: 3, columnSpacing: 0, rowSpacing: 7)
        let radialDirections: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, -1, 0), SIMD3(-1, 0, 0)]
        let cases: [(mode: ExtrudeParameters.Mode, pattern: CutPattern, volumeDelta: Double,
                     rims: [(center: SIMD3<Double>, axis: SIMD3<Double>)])] = [
            (.join, .circular(clockwise), 24 * .pi, radialDirections.map { (22 * $0, $0) }),
            (.cut, .circular(clockwise), -72 * .pi, radialDirections.map { (20 * $0, $0) }),
            (.join, .rectangular(grid), 24 * .pi, [0.0, 7.0, 14.0].map { (SIMD3(22, $0, 0), SIMD3(1, 0, 0)) })
        ]
        for (mode, pattern, volumeDelta, expectedRims) in cases {
            let feature = Feature(.revolve(.init(angle: 2 * .pi, mode: mode, axisEntityId: axis.id, pattern: pattern)),
                                  inputs: [.profile(profile.id), .target(stock.version)])
            var package = history.current.package
            package.manifest.features.append(feature)
            let result = try await evaluator.evaluate(package)
            XCTAssertEqual(result.states[feature.id], .valid)
            XCTAssertEqual(result.active[stock.id], BodyVersion(stock.id, feature.id))
            let body = try XCTUnwrap(result.bodies.first)
            XCTAssertEqual(result.bodies.count, 1)
            assertSolid(body.scene.properties, volume: 12_800 + volumeDelta, volumeAccuracy: 1e-6)
            let mesh = body.scene.mesh
            for (center, direction) in expectedRims {
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs($0.radius - 2) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                        && abs(abs(simd_dot($0.normal, direction)) - 1) < 1e-7
                }, "Missing radius-2 rim centered at \(center) with axis \(direction).")
            }
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = RevolveParameters(angle: 2 * .pi, mode: .newBody, axisEntityId: axis.id)
        let legacyData = try encoder.encode(legacy)
        XCTAssertFalse(try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any]).keys.contains("pattern"))
        XCTAssertEqual(try decoder.decode(RevolveParameters.self, from: legacyData), legacy)
        let invalid = RevolveParameters(angle: 2 * .pi, mode: .newBody, axisEntityId: axis.id, pattern: .circular(clockwise))
        XCTAssertThrowsError(try decoder.decode(RevolveParameters.self, from: encoder.encode(invalid)))
    }

    func testMeasurementWitnessRemainsVisibleWhenItsVertexCrossesTheCameraPlane() throws {
        let size = CGSize(width: 800, height: 600), aspect = Float(size.width / size.height)
        let span = MeasurementReading.Span(first: .zero, second: SIMD3(60, 40, 50))
        var camera = Camera()
        camera.fit(minimum: span.first, maximum: span.second)
        camera.projection = .perspective
        let normalView = camera.matrix(aspect: aspect, relativeTo: camera.center)
        XCTAssertEqual(try XCTUnwrap(span.projected(camera: camera, matrix: normalView, size: size)).visibleVertices.count, 2)
        let midpoint = CGPoint(x: size.width / 2, y: size.height / 2)
        camera.zoom(4, anchoredAt: midpoint, in: size)
        let perspective = camera.matrix(aspect: aspect, relativeTo: camera.center)
        XCTAssertNil(camera.screenPoint(span.second, matrix: perspective, size: size))
        let blueprint = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        for lens in [perspective, blueprint] {
            let witness = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size))
            XCTAssertEqual(witness.start.x, 0, accuracy: 1e-5)
            XCTAssertEqual(witness.end.x, size.width, accuracy: 1e-5)
            XCTAssertTrue(witness.visibleVertices.isEmpty, "The viewport border is not a measured endpoint.")
        }
        let partial = MeasurementReading.Span(first: camera.center, second: span.second)
        let oneVertex = try XCTUnwrap(partial.projected(camera: camera, matrix: perspective, size: size))
        XCTAssertEqual(oneVertex.visibleVertices, [midpoint])
        let behind = MeasurementReading.Span(first: span.second, second: span.second + 10 * SIMD3<Double>(camera.eyeDirection))
        XCTAssertNil(behind.projected(camera: camera, matrix: perspective, size: size))
    }

    func testSectionOffsetReadoutDistinguishesValuesRoundedToTheSameFieldText() throws {
        // UI-10. Midpoint cancellation is not a second usable section plane.
        XCTAssertNil(SectionOffsetDisplay(offset: 7.105e-15, unit: .mm).hiddenPrecision)
        XCTAssertNotNil(SectionOffsetDisplay(offset: -1e-8, unit: .mm).hiddenPrecision)
        let locale = Locale(identifier: "en_US"), below = SectionOffsetDisplay(offset: 4.9999999, unit: .mm, locale: locale)
        let boundary = SectionOffsetDisplay(offset: 5, unit: .mm, locale: locale)
        let above = SectionOffsetDisplay(offset: 5.00000001, unit: .mm, locale: locale)
        XCTAssertEqual(below.text, "5"); XCTAssertEqual(below.text, boundary.text)
        XCTAssertEqual(above.text, boundary.text)
        let lowerPrecision = try XCTUnwrap(below.hiddenPrecision), upperPrecision = try XCTUnwrap(above.hiddenPrecision)
        XCTAssertEqual(lowerPrecision.shownOffset, 5); XCTAssertEqual(upperPrecision.shownOffset, 5)
        XCTAssertEqual(lowerPrecision.description, "1E-7 mm below shown offset")
        XCTAssertEqual(upperPrecision.description, "1E-8 mm above shown offset")
        XCTAssertNil(boundary.hiddenPrecision)
        let inches = SectionOffsetDisplay(offset: 25.4, unit: .inch, locale: locale)
        XCTAssertEqual(inches.text, "1"); XCTAssertNil(inches.hiddenPrecision)
        let preciseInches = SectionOffsetDisplay(offset: 25.4000001, unit: .inch, locale: locale)
        XCTAssertEqual(preciseInches.text, inches.text)
        XCTAssertEqual(try XCTUnwrap(preciseInches.hiddenPrecision).shownOffset, 25.4)
        XCTAssertTrue(try XCTUnwrap(preciseInches.hiddenPrecision).description.hasSuffix("in above shown offset"))
        let translated = SectionOffsetDisplay(offset: 92_001 - 0.00000001, unit: .mm, locale: locale)
        XCTAssertEqual(translated.text, "92001")
        XCTAssertTrue(try XCTUnwrap(translated.hiddenPrecision).description.hasSuffix("mm below shown offset"))
    }

    func testSectionClipsMeasurementWitnessWithoutAddingAnEndpoint() throws {
        let size = CGSize(width: 801, height: 600), aspect = Float(size.width / size.height)
        let first = SIMD3(90_000.0, 30, 10), second = SIMD3(90_000.006, 30.001, 10.002)
        let span = MeasurementReading.Span(first: first, second: second), offset = 90_000.002
        var camera = Camera()
        camera.fit(minimum: first, maximum: second)
        camera.angles = Camera.Orientation.front.angles
        camera.projection = .perspective
        let perspective = camera.matrix(aspect: aspect, relativeTo: camera.center)
        let blueprint = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        let fraction = (offset - first.x) / (second.x - first.x)
        let crossing = SIMD3(offset, first.y + fraction * (second.y - first.y), first.z + fraction * (second.z - first.z))
        for lens in [perspective, blueprint] {
            let full = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size))
            XCTAssertEqual(full.visibleVertices.count, 2); XCTAssertFalse(full.isSectionClipped)
            let cut = try XCTUnwrap(camera.screenPoint(crossing, matrix: lens, size: size))
            var section = ViewportSection(axis: .x, offset: offset)
            let right = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertTrue(right.isSectionClipped)
            assertXY(right.start, cut.x, cut.y, accuracy: 0.001)
            XCTAssertEqual(right.end, full.end); XCTAssertEqual(right.visibleVertices, [full.end])
            section.keepPositive = false
            let left = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertTrue(left.isSectionClipped); XCTAssertEqual(left.start, full.start)
            XCTAssertEqual(left.end, right.start); XCTAssertEqual(left.visibleVertices, [full.start])
            section.offset = first.x
            let atPlane = try XCTUnwrap(span.projected(camera: camera, matrix: lens, size: size, section: section))
            XCTAssertEqual(atPlane.visibleVertices, [full.start]); XCTAssertEqual(atPlane.start, atPlane.end)
            section.offset -= 0.001
            XCTAssertNil(span.projected(camera: camera, matrix: lens, size: size, section: section))
        }
    }

    @MainActor func testWallThicknessReadsTheFirstMaterialSpanAtThePickedPoint() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        func shell(_ draft: SketchDraft, wall: Double, floor: Double) async throws -> EvaluatedBody {
            let sketch = Feature.sketch(draft), extrude = Feature.extrude(sketch.id, distance: 16)
            try await append([sketch, extrude], to: history)
            let stock = try bodyFor(extrude.id, in: history)
            let cap = try XCTUnwrap(history.current.shellOpenings(for: stock.version).end)
            let hollow = try await add(.shell(try .init(thickness: wall, floorThickness: floor)),
                                 inputs: [.target(stock.version), .face(stock.version, cap)], to: history)
            return try XCTUnwrap(history.current.versions[BodyVersion(stock.id, hollow.id)])
        }
        let enclosure = try await shell(SketchDraft.rectangle(.zero, Point2(60, 40)), wall: 2, floor: 4)
        let enclosureSolid = enclosure.scene.solid
        let outside = try await enclosure.planarFace(normal: SIMD3(0, -1, 0), offset: 0, geometry: service)
        let inside = try await enclosure.planarFace(normal: SIMD3(0, 1, 0), offset: 2, geometry: service)
        let floor = try await enclosure.planarFace(normal: SIMD3(0, 0, 1), offset: 4, geometry: service)
        let exteriorPick = SIMD3<Double>(20, 0, 9), interiorPick = SIMD3<Double>(20, 2, 9)
        func check(_ span: (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>),
                   from first: SIMD3<Double>, to second: SIMD3<Double>, line: UInt = #line) {
            XCTAssertEqual(span.distance, simd_distance(first, second), accuracy: 1e-7, line: line)
            assertDistance(span.firstPoint, first, accuracy: 1e-7, line: line)
            assertDistance(span.secondPoint, second, accuracy: 1e-7, line: line)
        }
        check(try await service.wallThickness(of: enclosureSolid, faceKey: outside, at: exteriorPick),
              from: exteriorPick, to: interiorPick)
        check(try await service.wallThickness(of: enclosureSolid, faceKey: inside, at: interiorPick),
              from: interiorPick, to: exteriorPick)
        check(try await service.wallThickness(of: enclosureSolid, faceKey: floor, at: SIMD3(20, 12, 4)),
              from: SIMD3(20, 12, 4), to: SIMD3(20, 12, 0))
        for badPoint in [SIMD3<Double>(0, 0, 9), SIMD3<Double>(-1, 0, 9)] {
            try await assertGeometryFailure("A boundary or out-of-trim point cannot start a wall measurement.") {
                _ = try await service.wallThickness(of: enclosureSolid, faceKey: outside, at: badPoint)
            } verify: { failure in XCTAssertEqual(failure.kind, .invalidInput) }
        }
        let center = Point2(78, 20), disk = SketchDraft.circleDraft(center, radius: 10)
        let cup = try await shell(disk, wall: 3, floor: 5), cupMesh = cup.scene.mesh
        var innerCylinder: String?
        for (ordinal, key) in cupMesh.faceReferences where !cupMesh.planarFaceKeys.contains(ordinal) {
            let diameter = try await service.diameter(of: cup.scene.solid, key: key, source: .face)
            if abs(diameter - 14) < 1e-7 { innerCylinder = key }
        }
        let bore = try XCTUnwrap(innerCylinder)
        let atAxis = SIMD3<Double>(center.x, center.y, 9), radiusDirection = simd_normalize(SIMD3<Double>(3, 2, 0))
        // A triangulated bore wall produces a chord point inside the supporting cylinder.
        check(try await service.wallThickness(of: cup.scene.solid, faceKey: bore, at: atAxis + 6.99 * radiusDirection),
              from: atAxis + 7 * radiusDirection, to: atAxis + 10 * radiusDirection)
        let angle = 0.37, turn = simd_quatd(angle: angle, axis: SIMD3(0, 0, 1)), shift = SIMD3<Double>(100, -20, 6)
        let movedCup = try await service.transform(cup.scene.solid, by: .init(rotation: SIMD3(0, 0, angle), translation: shift))
        let movedMesh = try await service.scene(for: movedCup).mesh
        var movedBore: UInt32?
        for ordinal in Set(movedMesh.faceKeys).subtracting(movedMesh.planarFaceKeys) {
            let diameter = try await service.diameter(of: movedCup, key: "", source: .face, meshOrdinal: ordinal)
            if abs(diameter - 14) < 1e-7 { movedBore = ordinal }
        }
        func moved(_ point: SIMD3<Double>) -> SIMD3<Double> { turn.act(point) + shift }
        check(try await service.wallThickness(of: movedCup, faceKey: "", meshOrdinal: XCTUnwrap(movedBore),
                                               at: moved(atAxis + 6.99 * radiusDirection)),
              from: moved(atAxis + 7 * radiusDirection), to: moved(atAxis + 10 * radiusDirection))
        let directory = try temporaryFolder(), step = directory.appendingPathComponent("Wall Thickness Enclosure.step")
        try await service.writeSTEP(enclosureSolid, to: step)
        let document = try makeDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        let imported = try XCTUnwrap(document.part.bodies.first, document.error ?? "Expected the imported shell.")
        var outsideOrdinal: UInt32?
        for ordinal in imported.scene.mesh.planarFaceKeys {
            let plane = try await service.plane(ofFace: "", on: imported.scene.solid, meshOrdinal: ordinal)
            if simd_distance(plane.normal, SIMD3(0, -1, 0)) < 1e-7 && abs(plane.origin.y) < 1e-7 { outsideOrdinal = ordinal }
        }
        let ordinal = try XCTUnwrap(outsideOrdinal), manifest = document.part.package.manifest
        document.measureWallThickness()
        XCTAssertEqual(document.measurementPickKind, .face)
        func reading(at point: SIMD3<Double>) async throws -> MeasurementReading {
            document.select(.init(kind: .face, version: imported.version, key: "", location: point, meshOrdinal: ordinal),
                            additive: false, generation: document.viewportGeneration)
            return try await document.waitForMeasurementReading()
        }
        let firstReading = try await reading(at: exteriorPick), firstSpan = try XCTUnwrap(firstReading.span)
        XCTAssertEqual(firstReading.mode, .wallThickness)
        check((firstReading.magnitude, firstSpan.first, firstSpan.second), from: exteriorPick, to: interiorPick)
        // The point is the only change. Below the cavity the same face spans the full stock.
        let solidFloorPick = SIMD3<Double>(20, 0, 1), secondReading = try await reading(at: solidFloorPick)
        let secondSpan = try XCTUnwrap(secondReading.span)
        XCTAssertEqual(secondReading.mode, .wallThickness)
        check((secondReading.magnitude, secondSpan.first, secondSpan.second), from: solidFloorPick, to: SIMD3(20, 40, 1))

        document.setProjection(.perspective, animated: false)
        document.orient(.isometric, animated: false)
        document.fitSelection()
        let faceCamera = document.camera, picks = document.picks
        XCTAssertTrue(document.canFitMeasurementSpan)
        document.fitMeasurementSpan()
        assertDistance(document.camera.center, SIMD3(20, 20, 1), accuracy: 1e-9)
        XCTAssertEqual(document.camera.radius, 20, accuracy: 1e-6)
        XCTAssertEqual(document.camera.angles, faceCamera.angles)
        XCTAssertEqual(document.camera.projection, faceCamera.projection); XCTAssertEqual(document.picks, picks)
        XCTAssertEqual(document.measurement, .reading(secondReading))

        document.viewportSection = ViewportSection(axis: .y, offset: 30)
        document.fitMeasurementSpan()
        assertDistance(document.camera.center, SIMD3(20, 35, 1), accuracy: 1e-9)
        XCTAssertEqual(document.camera.radius, 5, accuracy: 1e-6)
        document.viewportSection?.offset = 41
        let sectionCamera = document.camera
        XCTAssertFalse(document.canFitMeasurementSpan)
        document.fitMeasurementSpan()
        XCTAssertEqual(document.camera, sectionCamera)

        let viewport = try DrawableViewport(document: document), size = CGSize(width: 800, height: 600)
        viewport.frame = CGRect(origin: .zero, size: size)
        viewport.drawableSize = size
        document.blueprintSplit = 0.5
        XCTAssertTrue(document.canFitMeasurementSpan)
        document.fitMeasurementSpan()
        let camera = document.camera
        let lens = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let shaded = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        let projected = try XCTUnwrap(secondSpan.projected(camera: camera, matrix: lens, size: size))
        XCTAssertEqual(projected.visibleVertices.count, 2)
        XCTAssertTrue(projected.visibleVertices.allSatisfy(shaded.contains))

        document.finishMeasurement()
        XCTAssertNil(document.measurementMode); XCTAssertFalse(document.canFitMeasurementSpan)
        XCTAssertEqual(document.part.package.manifest, manifest)
    }

    @MainActor func testWallThicknessSamplesTheCursorRayAndKeepsOcclusion() async throws {
        let service = geometry, size = CGSize(width: 800, height: 600), document = try makeDocument(geometry: service)
        document.measureWallThickness()

        func body(_ solid: Solid) async throws -> EvaluatedBody {
            EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: solid))
        }
        func pick(_ cursor: SIMD2<Float>, in bodies: [EvaluatedBody], camera: Camera,
                  wallThickness: Bool = true) -> SceneDocument.Pick? {
            guard case .solid(let hit)? = ViewportPick.findSelection(point: cursor, size: size, camera: camera, bodies: bodies,
                                                                     kind: document.measurementPickKind,
                                                                     analyticFilter: wallThickness ? document.measurementAnalyticFilter : nil)
            else { return nil }
            return hit
        }

        let stock = try await body(service.box(width: 40, depth: 30, height: 4))
        let block = try await service.box(width: 12, depth: 12, height: 8)
        let raised = try await body(service.transform(block, by: .init(translation: SIMD3(14, 9, 7))))
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: .zero, maximum: SIMD3(40, 30, 15))
        let point = SIMD3<Double>(13.97, 15, 4), cursor = camera.screenPoint(point, in: size)
        XCTAssertEqual(pick(cursor, in: [stock, raised], camera: camera, wallThickness: false)?.version, raised.version)
        let sample = try XCTUnwrap(pick(cursor, in: [stock, raised], camera: camera))
        XCTAssertEqual(sample.version, stock.version)
        let entry = try XCTUnwrap(sample.location)
        assertDistance(entry, point, accuracy: 1e-5)
        let span = try await service.wallThickness(of: stock.scene.solid, faceKey: sample.key, meshOrdinal: sample.meshOrdinal, at: entry)
        XCTAssertEqual(span.distance, 4, accuracy: 1e-7)

        let arc = SketchEntity(.arc(center: .zero, radius: 5, startAngle: -.pi / 2, sweep: .pi))
        let diameter = SketchEntity(.line(Point2(0, 5), Point2(0, -5)))
        let profile = SketchDraft(entities: [arc, diameter]), frame = SketchFrame(.xy)
        let turned = try await service.revolve(profile, frame: frame, axis: (Point2(0, -6), Point2(0, 6)), angle: 2 * .pi,
                                               mode: .newBody, outputs: [])
        let sphere = try await body(service.transform(XCTUnwrap(turned.first?.solid), by: .init(translation: SIMD3(24, 15, 15))))
        let center = camera.screenPoint(SIMD3<Double>(24, 15, 4), in: size)
        XCTAssertEqual(pick(center, in: [stock, sphere], camera: camera, wallThickness: false)?.version, sphere.version)
        let hit = try XCTUnwrap(pick(center, in: [stock, sphere], camera: camera))
        XCTAssertEqual(hit.version, sphere.version)
        let ordinal = try XCTUnwrap(hit.meshOrdinal)
        XCTAssertTrue(sphere.scene.mesh.sphericalFaceKeys.contains(ordinal))
        let ball = try await service.wallThickness(of: sphere.scene.solid, faceKey: hit.key, meshOrdinal: ordinal,
                                                   at: XCTUnwrap(hit.location))
        XCTAssertEqual(ball.distance, 10, accuracy: 1e-6)
        let sizeMM = try await service.diameter(of: sphere.scene.solid, key: hit.key, source: .face, meshOrdinal: ordinal)
        XCTAssertEqual(sizeMM, 10, accuracy: 1e-6)

        let source = fixtures.appendingPathComponent("Exchange/nurbs-unit-sphere.brep")
        let nurbs = try await service.decodeBRep(Data(contentsOf: source), requiringSingleSolid: true)
        let freeform = try await body(service.transform(nurbs, by: .init(translation: SIMD3(24, 15, 15))))
        XCTAssertEqual(pick(center, in: [stock, freeform], camera: camera, wallThickness: false)?.version, freeform.version)
        XCTAssertNil(pick(center, in: [stock, freeform], camera: camera), "Unsupported faces still occlude the underlying stock.")

        let tapered = try await service.extrude(.circleDraft(.zero, radius: 10), frame: frame, start: 0, distance: 16,
                                                mode: .newBody, extent: .distance, draftAngle: 0.15)
        let cone = try await body(XCTUnwrap(tapered.first?.solid))
        camera.angles = Camera.Orientation.front.angles
        camera.fit(minimum: cone.scene.properties.minimum, maximum: cone.scene.properties.maximum)
        let coneCursor = camera.screenPoint(SIMD3<Double>(0, 0, 8), in: size)
        let conical = try XCTUnwrap(pick(coneCursor, in: [cone], camera: camera)?.meshOrdinal)
        XCTAssertTrue(cone.scene.mesh.conicalFaceKeys.contains(conical))
    }

    @MainActor func testBodyVisibilityKeepsOrdinaryVisibleSubshapePicksForModelingAndMeasure() async throws {
        let service = geometry
        let (history, originalStock, _) = try await makeStockHistory(size: Point2(24, 16), thickness: 8, geometry: service)
        let fixtureProfile = try await add(Feature.rectSketch(Point2(35, 4), Point2(45, 14)), to: history)
        let fixtureFeature = try await add(Feature.extrude(fixtureProfile.id, distance: 6), to: history)
        let originalFixture = try bodyFor(fixtureFeature.id, in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let stock = try XCTUnwrap(document.part.versions[originalStock.version])
        let fixture = try XCTUnwrap(document.part.versions[originalFixture.version])
        let baseline = document.part.package.manifest
        document.orient(.top, animated: false)
        let size = CGSize(width: 800, height: 600)

        func click(_ point: SIMD3<Double>, kind: SceneDocument.Pick.Kind, on body: EvaluatedBody, additive: Bool = false,
                   file: StaticString = #filePath, line: UInt = #line) throws -> SceneDocument.Pick {
            let hit = ViewportPick.findSelection(point: document.camera.screenPoint(point, in: size), size: size,
                                                 camera: document.camera, bodies: document.visibleGeometry)
            guard case .solid(let pick)? = hit else {
                return try XCTUnwrap(nil, "Expected a solid subshape.", file: file, line: line)
            }
            XCTAssertEqual(pick.kind, kind, file: file, line: line)
            XCTAssertEqual(pick.version, body.version, file: file, line: line)
            document.selectCurrent(pick, additive: additive)
            return pick
        }
        func checkVisible(_ expected: Set<CADID>, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(document.visibleBodyIDs, expected, file: file, line: line)
            XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), expected, file: file, line: line)
        }

        XCTAssertNil(document.measurementMode)
        checkVisible([stock.id, fixture.id])
        let edge = try click(SIMD3(12, 0, 8), kind: .edge, on: stock), staleGeneration = document.viewportGeneration
        document.toggleBodyVisibility(fixture.id)
        checkVisible([stock.id])
        XCTAssertEqual(document.picks, [edge]); XCTAssertEqual(document.selectedBody, stock.id)
        document.select(nil, additive: false, generation: staleGeneration)
        XCTAssertEqual(document.picks, [edge])

        document.measure()
        try await waitUntil { if case .reading = document.measurement { return true }; return false }
        guard case .reading(let reading) = document.measurement else { return XCTFail("Expected an edge length.") }
        XCTAssertEqual(reading.mode, .length); XCTAssertEqual(reading.magnitude, 24, accuracy: 1e-8)
        document.finishMeasurement()
        XCTAssertNil(document.measurementMode)

        document.toggleBodyVisibility(fixture.id)
        let face = try click(SIMD3(12, 8, 8), kind: .face, on: stock)
        XCTAssertTrue(document.canBegin(.hole)); XCTAssertTrue(document.canSketchOnFace)
        let names = document.bodyDisplayNames, filter = NavigatorFilter("\(names.label(for: fixture.id)) Visible")
        let matches = Set(document.part.bodies.filter {
            filter.matches(names.label(for: $0.id), document.visibleBodyIDs.contains($0.id) ? "Visible" : "Hidden")
        }.map(\.id))
        XCTAssertTrue(filter.isActive); XCTAssertEqual(matches, [fixture.id])
        document.setBodyVisibility(false, for: matches)
        checkVisible([stock.id])
        XCTAssertEqual(document.picks, [face]); XCTAssertTrue(document.canBegin(.hole))
        XCTAssertTrue(document.canSketchOnFace)

        document.toggleBodyVisibility(fixture.id)
        let fixtureFace = try click(SIMD3(40, 9, 6), kind: .face, on: fixture, additive: true)
        XCTAssertEqual(document.picks, [face, fixtureFace]); XCTAssertEqual(document.selectedBody, fixture.id)
        document.toggleBodyVisibility(fixture.id)
        checkVisible([stock.id])
        XCTAssertEqual(document.picks, [face]); XCTAssertEqual(document.selectedBody, stock.id)

        document.toggleBodyVisibility(stock.id)
        checkVisible([])
        XCTAssertTrue(document.picks.isEmpty); XCTAssertEqual(document.selectedBody, stock.id)
        XCTAssertFalse(document.canBegin(.hole)); XCTAssertFalse(document.canSketchOnFace)
        document.toggleBodyVisibility(stock.id)
        checkVisible([stock.id])
        XCTAssertTrue(document.picks.isEmpty); XCTAssertEqual(document.selectedBody, stock.id)

        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 7)
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
        for original in [stock, fixture] {
            XCTAssertEqual(document.part.active[original.id], original.version)
            let current = try XCTUnwrap(document.part.versions[original.version])
            XCTAssertTrue(current.scene.solid === original.scene.solid)
            XCTAssertEqual(current.scene.mesh.id, original.scene.mesh.id)
        }
    }

    @MainActor func testLiveMeasurementsUseExactGeometryAndCurrentUnits() async throws {
        let history = makeHistory()
        for x in [0.0, 50.8] {
            let sketch = try await add(Feature.rectSketch(Point2(x, 0), Point2(x + 25.4, 25.4)), to: history)
            try await append(Feature.extrude(sketch.id, distance: 25.4), to: history)
        }
        let document = try await saveAndOpenDocument(history, named: "Measurement Cubes.maccad", assertNoError: false)
        let first = try firstBody(in: document.part), second = try XCTUnwrap(document.part.bodies.last)
        let baseline = document.part.package.manifest.revision, locale = Locale(identifier: "en_US_POSIX")
        @MainActor func reading(_ mode: MeasurementMode) async throws -> MeasurementReading {
            try await document.waitForMeasurementReading(mode: mode)
        }
        func click(_ kind: SceneDocument.Pick.Kind, _ body: EvaluatedBody, _ key: String, additive: Bool = false) {
            document.select(.init(kind: kind, version: body.version, key: key, location: .zero),
                            additive: additive, generation: document.viewportGeneration)
        }
        func vertex(in body: EvaluatedBody, at point: SIMD3<Double>) throws -> String {
            let mesh = body.scene.mesh
            let index = try XCTUnwrap(mesh.corners.firstIndex(where: { simd_distance(mesh.worldPoint($0), point) < 1e-5 }))
            return try XCTUnwrap(mesh.vertexReferences[UInt32(index + 1)])
        }
        document.measure()
        document.setMeasurementMode(.volume)
        click(.body, first, "")
        let volume = try await reading(.volume)
        XCTAssertEqual(volume.formatted(in: .inch, locale: locale), "1 in³")
        document.setMeasurementMode(.length)
        let edge = try XCTUnwrap(first.scene.mesh.edgeReferences.values.first)
        click(.edge, first, edge)
        let length = try await reading(.length)
        XCTAssertEqual(length.formatted(in: .inch, locale: locale), "1 in")
        document.setMeasurementMode(.area)
        click(.face, first, try XCTUnwrap(first.scene.mesh.faceReferences.values.first))
        let area = try await reading(.area)
        XCTAssertEqual(area.formatted(in: .inch, locale: locale), "1 in²")
        document.setMeasurementMode(.distance)
        let start = try vertex(in: first, at: .zero), end = try vertex(in: second, at: SIMD3(50.8, 25.4, 25.4))
        click(.vertex, first, start)
        click(.vertex, second, end, additive: true)
        let distance = try await reading(.distance), span = try XCTUnwrap(distance.span)
        XCTAssertEqual(span.first, .zero)
        assertVector(span.delta, SIMD3(50.8, 25.4, 25.4), accuracy: 1e-8)
        XCTAssertEqual(distance.magnitude, sqrt(6) * 25.4, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest.revision, baseline); XCTAssertFalse(document.canUndo)
        document.setUnits(.inch)
        await document.waitUntilIdle()
        let converted = try await reading(.distance)
        XCTAssertEqual(document.picks.count, 2)
        XCTAssertEqual(converted.formatted(in: document.unit, locale: locale), "2.44949 in")
        click(.vertex, first, start, additive: true)
        XCTAssertEqual(document.picks.count, 1)
        document.cancelEditing()
        XCTAssertNil(document.measurementMode); XCTAssertEqual(document.measurement, .ready)
        XCTAssertEqual(document.picks.count, 1)
    }

    @MainActor func testWorldSketchPointMeasurementReplaysAcrossPlacedSketchesWithoutSolids() async throws {
        let history = makeHistory()
        let (createComponent, owner) = try await history.prepareCreateComponent(name: "Placed Bracket")
        try history.commit(createComponent)
        let parameter = try DocumentParameter(name: "locator_x", kind: .length, formula: .init("4 mm", unit: .mm))
        try await setParameters([parameter], in: history)

        var xy = try SketchDraft.rectangle(Point2(-2, -1), Point2(7, 7))
        let firstPoint = try xy.addPoint(Point2(2, 3))
        let firstSketch = try await add(.sketch(.init(frame: .init(.xy), draft: xy)), inputs: [.datum(.xy)],
                                        name: "Base Layout", to: history)
        var xz = try SketchDraft.rectangle(Point2(0, 4), Point2(12, 17))
        let secondPoint = try xz.addPoint(Point2(4, 12))
        let anchor = SketchConstraint(.fixPoint, [SketchRef(secondPoint, .point)], .point(Point2(4, 12)))
        xz.constraints.append(anchor)
        let secondSketch = try Feature(.sketch(.init(frame: .init(.xz), draft: xz)), inputs: [.datum(.xz)],
                                       name: "Upright Layout",
                                       expressions: [.init(field: .sketchDimension(.coordinate(anchor.id, 0)),
                                                           formula: .init("locator_x", unit: .mm))],
                                       componentID: owner)
        try await append(secondSketch, to: history)
        // A native document can retain the component placement after its final solid is removed.
        try await edit(history) { package in
            var components = package.manifest.components
            let index = try XCTUnwrap(components.firstIndex { $0.id == owner })
            components[index].placement = ComponentPlacement(translation: SIMD3(5, 3, 0), rotation: SIMD3(0, 0, .pi / 2))
            package.manifest.components = components
        }

        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let first = ViewportSketchPath.Reference(profile: firstSketch.id, entity: firstPoint, isAxis: false)
        let second = ViewportSketchPath.Reference(profile: secondSketch.id, entity: secondPoint, isAxis: false)
        let firstWorld = SIMD3<Double>(2, 3, 0), secondWorld = SIMD3<Double>(5, 7, 12)
        XCTAssertTrue(document.part.bodies.isEmpty); XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.measure()
        document.setMeasurementMode(.distance)
        document.setDistanceSource(.sketchPoints)
        XCTAssertTrue(document.measuresSketchPoints); XCTAssertNil(document.measurementPickKind)
        let options = document.sketchPointMeasurementOptions
        XCTAssertEqual(Set(options.map(\.reference)), [first, second])
        XCTAssertEqual(Set(options.map(\.sketchName)), ["Root · Base Layout", "Placed Bracket · Upright Layout"])
        assertDistance(try XCTUnwrap(options.first { $0.reference == first }).position, firstWorld, accuracy: 1e-9)
        assertDistance(try XCTUnwrap(options.first { $0.reference == second }).position, secondWorld, accuracy: 1e-9)

        func checkReading(second expected: SIMD3<Double>, spanLength: Double) throws -> MeasurementReading {
            guard case .reading(let reading) = document.measurement else {
                return try XCTUnwrap(nil, "Expected a sketch point distance.")
            }
            let span = try XCTUnwrap(reading.span)
            XCTAssertEqual(reading.mode, .distance); XCTAssertEqual(reading.magnitude, spanLength, accuracy: 1e-9)
            assertDistance(span.first, firstWorld, accuracy: 1e-9)
            assertDistance(span.second, expected, accuracy: 1e-9)
            assertDistance(span.delta, expected - firstWorld, accuracy: 1e-9)
            XCTAssertEqual(document.sketchPointMeasurementSelection, [first, second])
            return reading
        }

        let size = CGSize(width: 850, height: 600)
        var camera = document.camera
        camera.angles = Camera.angles(facing: SIMD3(1, -2, 1.3))
        camera.fit(minimum: SIMD3(-2, -1, 0), maximum: SIMD3(7, 15, 17))
        document.camera = camera
        let frame = NSRect(origin: .zero, size: size), viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = size
        defer { window.close() }
        func click(_ point: SIMD3<Double>) throws {
            viewport.update(increasedContrast: false, light: false)
            let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
            let screen = try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: size))
            // Hit the diamond off center to prove the span uses the solved point.
            let local = CGPoint(x: screen.x + 2, y: viewport.isFlipped ? screen.y : size.height - screen.y)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            viewport.mouseDown(with: try event(.leftMouseDown))
            viewport.mouseUp(with: try event(.leftMouseUp))
        }
        try click(firstWorld)
        XCTAssertEqual(document.sketchPointMeasurementSelection, [first])
        XCTAssertEqual(document.measurement, .ready)
        document.setSketchPointMeasurementEndpoint(second, at: 1)
        _ = try checkReading(second: secondWorld, spanLength: 13)
        try click(firstWorld)
        XCTAssertEqual(document.sketchPointMeasurementSelection, [first])
        try click(secondWorld)
        let original = try checkReading(second: secondWorld, spanLength: 13)
        XCTAssertEqual(original.formatted(in: .mm, locale: Locale(identifier: "en_US_POSIX")), "13 mm")
        XCTAssertTrue(document.canFitMeasurementSpan)
        try await captureWorldSketchMeasurementIfRequested(in: document, camera: camera, reading: original)
        XCTAssertEqual(document.part.package.manifest, baseline); XCTAssertFalse(document.canUndo)

        var amended = baseline
        amended.setParameters([try .init(name: "locator_x", kind: .length, formula: .init("8 mm", unit: .mm))])
        document.beginParameterEditing()
        await document.previewParametersAndWait(amended)
        XCTAssertTrue(document.canApplyParameterPreview(amended), document.error ?? "")
        XCTAssertNil(document.viewportReading)
        document.applyParameterPreview(amended)
        await document.waitUntilIdle()
        let moved = SIMD3<Double>(5, 11, 12)
        _ = try checkReading(second: moved, spanLength: sqrt(217))
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        document.undo()
        _ = try checkReading(second: secondWorld, spanLength: 13)
        document.redo()
        _ = try checkReading(second: moved, spanLength: sqrt(217))

        let beforeHide = document.part.package.manifest
        document.setComponentVisible(false, for: owner)
        XCTAssertEqual(document.sketchPointMeasurementOptions.map(\.reference), [first])
        XCTAssertEqual(document.sketchPointMeasurementSelection, [first])
        XCTAssertEqual(document.measurement, .ready); XCTAssertNil(document.viewportReading)
        document.setComponentVisible(true, for: owner)
        XCTAssertEqual(document.sketchPointMeasurementSelection, [first])
        document.setSketchPointMeasurementEndpoint(second, at: 1)
        _ = try checkReading(second: moved, spanLength: sqrt(217))
        XCTAssertEqual(document.part.package.manifest, beforeHide)

        document.toggleSketchVisibility(firstSketch.id)
        await document.waitUntilIdle()
        XCTAssertEqual(document.sketchPointMeasurementSelection, [second]); XCTAssertNil(document.viewportReading)
        document.toggleSketchVisibility(firstSketch.id)
        await document.waitUntilIdle()
        XCTAssertEqual(document.measurement, .ready)
        document.setSketchPointMeasurementEndpoint(first, at: 0)
        _ = try checkReading(second: moved, spanLength: sqrt(217))
        document.finishMeasurement()
        XCTAssertTrue(document.sketchPointMeasurementSelection.isEmpty); XCTAssertEqual(document.measurement, .ready)
    }

    @MainActor private func captureWorldSketchMeasurementIfRequested(in document: SceneDocument, camera: Camera,
                                                                    reading: MeasurementReading) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_WORLD_SKETCH_POINTS_SCREENSHOT"] else { return }
        let size = CGSize(width: 1100, height: 680)
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: Float(size.width / size.height),
                                                  comparesBlueprint: false)
        let renderer = try ViewportRenderer()
        try renderer.setSketchPaths(document.viewportSketches.map { $0.tessellated(in: projection) },
                                    measuredPoints: Set(document.sketchPointMeasurementSelection))
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let viewport = try await renderer.captureViewport(width: Int(size.width), height: Int(size.height), camera: camera,
                                                          framing: nil, blueprintSplit: nil, section: nil, clearColor: background,
                                                          contourWidth: 1)
        let span = try XCTUnwrap(reading.span)
        let composed = ImageRenderer(content:
            ZStack {
                Image(decorative: viewport, scale: 1)
                MeasurementSpanOverlay(span: span, annotation: reading.formatted(in: document.unit), camera: camera,
                                       split: nil, section: nil, style: WorkspaceStyle(light: false))
            }.frame(width: size.width, height: size.height)
        )
        let image = try XCTUnwrap(composed.cgImage)
        try writePNG(image, toPath: path)
    }

    @MainActor func testSketchOffsetEditorQueuesWithSketchEditsAndPreviewsItsWorldPlacement() async throws {
        let history = makeHistory(), base = SketchFrame(.xy)
        let profile = Feature(.sketch(.init(frame: base, draft: try SketchDraft.rectangle(.zero, Point2(10, 6)))), inputs: [.datum(.xy)])
        let extrusion = Feature.extrude(profile.id, distance: 4)
        try await append([profile, extrusion], to: history)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let original = try firstBody(in: document.part)
        let construction = SketchEntity(.line(.zero, Point2(2, 2)), construction: true)
        document.editFeature(profile.id)
        document.editSketch { $0.entities.append(construction) }
        document.setSketchPlaneOffset(.init(value: 12))
        await document.waitUntilSketchSolved()
        XCTAssertEqual(document.sketch?.placedFrame?.origin, SIMD3(0, 0, 12))
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, construction.id)
        XCTAssertTrue(document.part.bodies.first?.scene.solid === original.scene.solid)
        document.switchWorkspace(to: .solid)
        let placement = document.viewportSketches.filter { $0.reference.profile == profile.id }
        XCTAssertEqual(placement.count, 4)
        XCTAssertTrue(placement.allSatisfy { $0.frame.origin == SIMD3(0, 0, 12) })
        document.switchWorkspace(to: .sketch)
        document.undo()
        XCTAssertEqual(document.sketch?.planeOffset.value, 0)
        XCTAssertEqual(document.sketch?.draft.entities.last?.id, construction.id)
        document.redo()
        XCTAssertEqual(document.sketch?.planeOffset.value, 12)
        await document.finishSketchAndWait(planeOffset: .init(value: -3))
        XCTAssertNil(document.sketch, document.error ?? "")
        let rebuilt = try firstBody(in: document.part)
        XCTAssertEqual(rebuilt.version, original.version)
        XCTAssertEqual(rebuilt.scene.properties.minimum.z, -3, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.maximum.z, 1, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-8)
        document.undo()
        XCTAssertTrue(document.part.bodies.first?.scene.solid === original.scene.solid)
    }

    @MainActor func testLinkedSketchOffsetScrubPreservesFormulaAndReplaysItsExtrusion() async throws {
        let history = makeHistory(), frame = SketchFrame(.xy)
        func standOff(_ text: String) throws -> DocumentParameter {
            try .init(name: "stand_off", kind: .length, formula: .init(text, unit: .mm))
        }
        try await setParameters([standOff("12 mm")], in: history)
        let source = try ParameterFormula("stand_off / 2 - 1", unit: .cm)
        let adjusted = try ParameterFormula("stand_off / 2 - 1 + 6 mm", unit: .cm)
        let draft = try SketchDraft.rectangle(.zero, Point2(6, 4))
        let profile = try await add(.sketch(.init(frame: frame, draft: draft, planeOffset: -4)), inputs: [.datum(.xy)],
                                    expressions: [.init(field: .planeOffset, formula: source)], to: history)
        _ = try await add(Feature.extrude(profile.id, distance: 4), to: history)
        let document = try await openDocument(copyOf: history.current.package), original = try document.firstBody()
        let committed = document.part.package.manifest
        XCTAssertEqual(document.unit, .mm)
        document.editFeature(profile.id)
        let openedDraft = try XCTUnwrap(document.sketch?.draft)
        let gesture = UUID()

        func checkDraft(_ value: Double, _ formula: ParameterFormula, file: StaticString = #filePath, line: UInt = #line) throws {
            let session = try XCTUnwrap(document.sketch, file: file, line: line)
            let linked = try formula.bindingParameters(to: document.part.package.manifest.parameterIDsByName)
            XCTAssertEqual(session.planeOffset, .init(value: value, formula: linked), file: file, line: line)
            XCTAssertEqual(session.placedFrame?.origin, SIMD3(0, 0, value), file: file, line: line)
            XCTAssertEqual(session.draft, openedDraft, file: file, line: line)
            XCTAssertEqual(document.part.package.manifest, committed, file: file, line: line)
        }
        func scrub(_ value: Double) async throws {
            document.scrubSketchPlaneOffset(to: value, gesture: gesture)
            try await waitUntil { !document.isSolvingSketchDraft }
        }
        try await scrub(-3)
        try checkDraft(-3, ParameterFormula("stand_off / 2 - 1 + 1 mm", unit: .cm))
        try await scrub(2)
        try checkDraft(2, adjusted)
        try await scrub(-4)
        try checkDraft(-4, source)
        try await scrub(2)
        document.undo()
        try checkDraft(-4, source)
        XCTAssertFalse(document.canUndo)
        document.redo()
        try checkDraft(2, adjusted)
        await document.finishSketchAndWait()
        XCTAssertNil(document.sketch, document.error ?? "")

        func checkPart(_ document: SceneDocument, offset: Double) throws {
            let record = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == profile.id })
            XCTAssertEqual(record.expressions, try capturedTestExpressions([.init(field: .planeOffset, formula: adjusted)], in: document.part.package.manifest))
            let solid = try document.firstBody()
            XCTAssertEqual(solid.version, original.version)
            XCTAssertEqual(solid.scene.properties.minimum.z, offset, accuracy: 1e-8)
            XCTAssertEqual(solid.scene.properties.maximum.z, offset + 4, accuracy: 1e-8)
        }
        try checkPart(document, offset: 2)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Scrubbed Sketch Offset.maccad")
        try checkPart(reopened, offset: 2)
        var edited = reopened.part.package.manifest
        edited.setParameters(try [standOff("16 mm")])
        reopened.beginParameterEditing()
        await reopened.previewParametersAndWait(edited)
        XCTAssertTrue(reopened.canApplyParameterPreview(edited), reopened.error ?? "")
        reopened.applyParameterPreview(edited)
        try checkPart(reopened, offset: 4)
    }

    @MainActor func testSketchPlaneOffsetUsesSignedDatumNormalsAndKeepsTheLegacyZeroFormat() async throws {
        let history = makeHistory()
        let cases: [(datum: DatumPlane, offset: Double, origin: SIMD3<Double>, minimum: SIMD3<Double>, maximum: SIMD3<Double>)] = [
            (.xy, -8, SIMD3(0, 0, -8), SIMD3(0, 0, -8), SIMD3(6, 4, -5)),
            (.xz, 6, SIMD3(0, -6, 0), SIMD3(0, -9, 0), SIMD3(6, -6, 4)),
            (.yz, -10, SIMD3(-10, 0, 0), SIMD3(-10, 0, 0), SIMD3(-7, 6, 4))
        ]
        for example in cases {
            let support = SketchFrame(example.datum), draft = try SketchDraft.rectangle(.zero, Point2(6, 4))
            let parameters = SketchParameters(frame: support, draft: draft, planeOffset: example.offset)
            let profile = try await add(.sketch(parameters), inputs: [.datum(example.datum)], to: history)
            let extrusion = try await add(Feature.extrude(profile.id, distance: 3), to: history)
            let sketch = try XCTUnwrap(history.current.sketches[profile.id])
            XCTAssertEqual(sketch.supportFrame, support); XCTAssertEqual(sketch.frame.origin, example.origin)
            XCTAssertEqual(sketch.frame.xDirection, support.xDirection)
            XCTAssertEqual(sketch.frame.yDirection, support.yDirection)
            let solid = try bodyFor(extrusion.id, in: history)
            assertBoundsDistance(solid.scene.properties, min: example.minimum, max: example.maximum, accuracy: 1e-8)
            XCTAssertEqual(solid.scene.properties.volume, 72, accuracy: 1e-8)
        }
        let legacy = SketchParameters(frame: SketchFrame(.xy), draft: try SketchDraft.rectangle(.zero, Point2(6, 4)))
        let bytes = try JSONEncoder().encode(legacy)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(object["planeOffset"])
        XCTAssertEqual(try JSONDecoder().decode(SketchParameters.self, from: bytes), legacy)
        object["planeOffset"] = 0
        let explicitZero = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(SketchParameters.self, from: explicitZero), legacy)
        object["planeOffset"] = 100_001
        let invalid = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(SketchParameters.self, from: invalid))
    }

    @MainActor func testNamedSketchPlaneOffsetMovesTheSolidAndItsCapReferenceThroughReplay() async throws {
        let history = makeHistory()
        func standOff(_ text: String) throws -> DocumentParameter {
            try .init(name: "stand_off", kind: .length, formula: .init(text, unit: .mm))
        }
        try await setParameters(try [standOff("12 mm")], in: history)
        let base = SketchFrame(.xy)
        let profile = try Feature(.sketch(.init(frame: base, draft: SketchDraft.rectangle(.zero, Point2(6, 4)))),
            inputs: [.datum(.xy)], name: "Raised outline",
            expressions: [.init(field: .planeOffset, formula: .init("stand_off / 2", unit: .mm))]
        )
        try await append(profile, to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 4), to: history)
        let original = try firstBody(in: history)
        let top = try XCTUnwrap(history.current.shellOpenings(for: original.version).end)
        let topFrame = try await geometry.frame(of: top, on: original.scene.solid)
        let witness = try await add(.sketch(.init(frame: topFrame, draft: try SketchDraft.rectangle(Point2(1, 1), Point2(3, 2)))),
                              inputs: [.face(original.version, top)], to: history)
        let originalManifest = history.current.package.manifest
        XCTAssertEqual(history.current.sketches[profile.id]?.frame.origin, SIMD3(0, 0, 6))
        XCTAssertEqual(history.current.sketches[witness.id]?.frame.origin, SIMD3(0, 0, 10))
        var invalid = history.current.package
        invalid.manifest.setParameters(try [standOff("250000 mm")])
        try await assertFailure(SketchError.self, "Expected a parameter above the sketch plane offset range to fail.") {
            _ = try await history.prepare(invalid)
        } verify: { error in XCTAssertTrue(error.localizedDescription.contains("Raised outline: Enter a sketch plane offset")) }
        XCTAssertEqual(history.current.package.manifest, originalManifest)
        try await edit(history, checkDownstream: true) {
            $0.manifest.setParameters(try [standOff("-10 mm")])
            try $0.manifest.renameParameter("stand_off", to: "profile_height")
        }
        func checkMovedPart(_ part: PartEvaluation) throws {
            let placed = try XCTUnwrap(part.sketches[profile.id])
            XCTAssertEqual(placed.supportFrame, base); XCTAssertEqual(placed.frame.origin, SIMD3(0, 0, -5))
            let body = try firstBody(in: part)
            XCTAssertEqual(body.version, original.version)
            XCTAssertEqual(body.scene.properties.minimum.z, -5, accuracy: 1e-8)
            XCTAssertEqual(body.scene.properties.maximum.z, -1, accuracy: 1e-8)
            XCTAssertEqual(body.scene.properties.volume, 96, accuracy: 1e-8)
            XCTAssertEqual(part.sketches[witness.id]?.frame.origin, SIMD3(0, 0, -1))
            let manifest = part.package.manifest
            let record = try XCTUnwrap(manifest.features.first { $0.id == profile.id })
            guard case .sketch(let sketch) = record.parameters else { return XCTFail("Expected the saved sketch.") }
            XCTAssertEqual(sketch.frame, base); XCTAssertEqual(sketch.planeOffset, -5)
            XCTAssertEqual(record.expressions.map(\.field), [.planeOffset])
            XCTAssertEqual(record.expressions.first?.formula.text, "profile_height / 2")
            XCTAssertEqual(manifest.features.first { $0.id == witness.id }?.inputs, witness.inputs)
            XCTAssertEqual(try manifest.parameterUsage()["profile_height"]?.features.map(\.id), [profile.id, extrusion.id, witness.id])
        }
        try checkMovedPart(history.current)
        history.undo()
        XCTAssertEqual(history.current.sketches[profile.id]?.frame.origin, SIMD3(0, 0, 6))
        XCTAssertEqual(history.current.sketches[witness.id]?.frame.origin, SIMD3(0, 0, 10))
        XCTAssertEqual(history.current.bodies.first?.version, original.version)
        XCTAssertEqual(history.current.package.manifest.parameters, originalManifest.parameters)
        history.redo()
        try checkMovedPart(history.current)
        try checkMovedPart(try await roundTrip(history, named: "Named Offset.maccad"))
    }
}
