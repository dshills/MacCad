import AppKit
import CryptoKit
import Foundation
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit
import os
import XCTest
import simd
@testable import MacCad

final class CutWorkflowTests: XCTestCase {
    @MainActor
    func testEditableDrawingExportsPreserveScaleSectionsAndAnnotations() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 60), thickness: 20, geometry: service)
        let top = try await stock.topFace(at: 20, geometry: service)
        let frame = SketchFrame(origin: SIMD3(0, 0, 20), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        var rectangle = SketchDraft()
        let edges = try rectangle.rectangle(Point2(18, 16), Point2(50, 36), dimensioned: true)
        let sketch = try await add(.sketch(.init(frame: frame, draft: rectangle)),
                                   inputs: [.face(stock.version, top.key)], to: history)
        let cut = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .cut)),
                                inputs: [.profile(sketch.id), .target(stock.version)], name: "Mounting recess", to: history)
        let pocketBody = try firstBody(in: history)
        let pocketTop = try await pocketBody.topFace(at: 20, geometry: service)
        let pattern = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 24, rowSpacing: 0)
        let drill = try HoleParameters(frame: frame, center: Point2(12, 46), diameter: 4, depth: .throughAll,
                                       pattern: .rectangular(pattern))
        _ = try await add(.hole(drill), inputs: [.target(pocketBody.version), .face(pocketBody.version, pocketTop.key)],
                          name: "Mounting holes", to: history)

        let part = history.current, body = try firstBody(in: part)
        let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: .coordinate(16), includesHiddenEdges: true,
                                                       in: part, geometry: service)
        let tolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.1, lower: 0.05)
        let width = try ShopDrawingPocketDimension(view: .top, kind: .width, cutID: cut.id, edgeID: edges[0], tolerance: tolerance)
        let depth = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: cut.id)
        let centers = sheet.centers(for: .top)
        XCTAssertEqual(centers.count, 2)
        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: XCTUnwrap(centers.first).id,
                                               second: XCTUnwrap(centers.last).id)
        let title = try ShopDrawingSettings.TitleBlock(partNumber: "A&B <Fixture> Ø", drawingRevision: "B", material: "Aluminum")
        let detail = try ShopDrawingSettings.DetailView(view: .top, centerX: 0.45, centerY: 46.0 / 60, magnification: .four)
        let drawing = try ShopDrawingPDF.render(sheet, dimensions: [spacing], centerMarks: true, holeDimensionGuides: true,
                                                hiddenEdges: true, printScale: .actualSize, titleBlock: title, detailView: detail,
                                                pocketDimensions: [width, depth], captureVectors: true)
        XCTAssertTrue(drawing.issues.isEmpty, drawing.issues.joined(separator: "\n"))
        let pdfPage = try XCTUnwrap(PDFDocument(data: try ShopDrawingExportFormat.pdf.encode(drawing))?.page(at: 0))
        try assertDrawingHasHorizontalVectorSpan(80 * ShopDrawingVectorPage.pointsPerMillimeter, on: pdfPage)
        let plan = try XCTUnwrap(drawing.vectorPage)
        XCTAssertEqual(plan.bounds.width / ShopDrawingVectorPage.pointsPerMillimeter, 420, accuracy: 1e-8)
        XCTAssertEqual(plan.bounds.height / ShopDrawingVectorPage.pointsPerMillimeter, 297, accuracy: 1e-8)
        XCTAssertTrue(Set([.visible, .hidden, .section, .hatch, .dimensions, .notes, .detail]).isSubset(of: Set(plan.items.map(\.layer))))

        let svg = try ShopDrawingExportFormat.svg.encode(drawing)
        let xml = try XMLDocument(data: svg)
        let root = try XCTUnwrap(xml.rootElement())
        XCTAssertEqual(root.localName, "svg")
        XCTAssertEqual(root.attribute(forName: "width")?.stringValue, "420mm")
        XCTAssertEqual(root.attribute(forName: "height")?.stringValue, "297mm")
        let editableText = try xml.nodes(forXPath: "//*[local-name()='text']").compactMap(\.stringValue).joined(separator: " ")
        for label in ["A&B <Fixture> Ø", "PD1", "PD2", "Detail B", "4×", "Scale 1:1", "Top", "Front", "Right", "Section A-A"] {
            XCTAssertTrue(editableText.contains(label), label)
        }
        XCTAssertFalse(try xml.nodes(forXPath: "//*[local-name()='clipPath']").isEmpty)

        let dxf = try String(decoding: ShopDrawingExportFormat.dxf.encode(drawing), as: UTF8.self)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let records = drawingDXFRecords(dxf)
        for layer in ["VISIBLE", "HIDDEN", "SECTION", "HATCH", "NOTES", "DETAIL", "DIMENSIONS"] {
            XCTAssertTrue(records.contains { $0.layer == layer }, layer)
        }
        XCTAssertTrue(dxf.contains("$INSUNITS\n70\n4"))
        XCTAssertTrue(records.contains { $0.name == "LWPOLYLINE" && $0.layer == "SECTION" && $0.value(70) == "1" })
        XCTAssertTrue(records.contains { $0.name == "TEXT" && ($0.value(1)?.contains("PD2") ?? false) })
        let visibleSpans = records.filter { $0.layer == "VISIBLE" }.flatMap(\.segments)
        XCTAssertTrue(visibleSpans.contains { a, b in abs(abs(a.x - b.x) - 80) < 1e-5 && abs(a.y - b.y) < 1e-5 })
        // The XY section is at the upper right of the same A3 physical layout.
        let panelWidth = (plan.bounds.width - 68 - 305 - 16 - 14) / 2
        let sectionCenter = SIMD2(48 + 1.5 * panelWidth, 543) / ShopDrawingVectorPage.pointsPerMillimeter
        let boreCenter = sectionCenter + SIMD2(-28, 16)
        let hatchSpans = records.filter { $0.layer == "HATCH" }.flatMap(\.segments)
        XCTAssertFalse(hatchSpans.isEmpty)
        for (a, b) in hatchSpans {
            let span = b - a, lengthSquared = simd_length_squared(span)
            guard lengthSquared > 0 else { continue }
            let at = min(1, max(0, simd_dot(boreCenter - a, span) / lengthSquared))
            XCTAssertGreaterThanOrEqual(simd_distance(boreCenter, a + at * span), 1.98)
        }

        let lost = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: CADID())
        let blocked = try ShopDrawingPDF.render(sheet, pocketDimensions: [lost], captureVectors: true)
        XCTAssertTrue(blocked.issues.contains { $0.hasPrefix("PD1") })
        for format in ShopDrawingExportFormat.allCases { XCTAssertThrowsError(try format.encode(blocked)) }
    }

    private struct DrawingDXFRecord {
        let name: String
        let groups: [(Int, String)]
        var layer: String? { value(8) }
        func value(_ code: Int) -> String? { groups.first { $0.0 == code }?.1 }
        var segments: [(SIMD2<Double>, SIMD2<Double>)] {
            if name == "LINE", let x1 = value(10).flatMap(Double.init), let y1 = value(20).flatMap(Double.init),
               let x2 = value(11).flatMap(Double.init), let y2 = value(21).flatMap(Double.init) {
                return [(SIMD2(x1, y1), SIMD2(x2, y2))]
            }
            guard name == "LWPOLYLINE" else { return [] }
            let xs = groups.filter { $0.0 == 10 }.compactMap { Double($0.1) }
            let ys = groups.filter { $0.0 == 20 }.compactMap { Double($0.1) }
            let points = zip(xs, ys).map { SIMD2($0, $1) }
            return Array(zip(points, points.dropFirst()))
        }
    }

    private func drawingDXFRecords(_ source: String) -> [DrawingDXFRecord] {
        let fields = source.split(separator: "\n", omittingEmptySubsequences: false)
        var result: [DrawingDXFRecord] = [], name = "", groups: [(Int, String)] = []
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            guard let code = Int(fields[index].trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            let value = fields[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if code == 0 {
                if !name.isEmpty { result.append(DrawingDXFRecord(name: name, groups: groups)) }
                name = value
                groups = []
            } else { groups.append((code, value)) }
        }
        if !name.isEmpty { result.append(DrawingDXFRecord(name: name, groups: groups)) }
        return result
    }

    @MainActor
    func testShopDrawingPocketDimensionsFollowNamedGeometryAndRoundTrip() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(80, 60), thickness: 20, geometry: service)
        func parameters(thickness: Double, width: Double, depth: Double) throws -> [DocumentParameter] {
            try [("stock_thickness", thickness), ("pocket_width", width), ("pocket_depth", depth)].map { name, value in
                DocumentParameter(name: name, kind: .length, formula: try ParameterFormula("\(value) mm", unit: .mm))
            }
        }
        func binding(_ name: String, field: ModelInputError.Field) throws -> FeatureExpression {
            try FeatureExpression(field: field, formula: ParameterFormula(name, unit: .mm))
        }
        try await setParameters(parameters(thickness: 20, width: 32, depth: 8), in: history)
        let thicknessBinding = try binding("stock_thickness", field: .amount)
        try await editFeature(extrusion.id, in: history) { $0.expressions = [thicknessBinding] }
        let top = try await stock.topFace(at: 20, geometry: service)
        let frame = SketchFrame(origin: SIMD3(0, 0, 20), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        var draft = SketchDraft()
        let rectangle = try draft.positionedRectangle(anchor: Point2(18, 16), placement: .lowerLeft, width: 32, height: 20)
        let sketch = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.face(stock.version, top.key)],
                                   name: "Pocket outline",
                                   expressions: [binding("pocket_width", field: .sketchDimension(.scalar(rectangle.width)))], to: history)
        let cut = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .cut)),
                                inputs: [.profile(sketch.id), .target(stock.version)], name: "Mounting recess",
                                expressions: [binding("pocket_depth", field: .amount)], to: history)
        XCTAssertEqual(history.current.states[cut.id], .valid)
        let tolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.1, lower: 0.05)
        let width = try ShopDrawingPocketDimension(view: .top, kind: .width, cutID: cut.id,
                                                  edgeID: rectangle.edgeIDs[0], tolerance: tolerance)
        let depth = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: cut.id)
        let layout = try ShopDrawingSettings(bodyID: stock.id, pocketDimensions: [width, depth])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func verify(_ part: PartEvaluation, width expectedWidth: Double, depth expectedDepth: Double) async throws {
            XCTAssertEqual(part.package.manifest.shopDrawings, [layout])
            let body = try firstBody(in: part)
            XCTAssertEqual(body.id, stock.id)
            let drawing = try await ShopDrawingSheet.prepare(for: body, sectionPosition: .fraction(0.5), in: part, geometry: service)
            let currentWidth = try XCTUnwrap(drawing.pocketCandidate(for: width))
            let currentDepth = try XCTUnwrap(drawing.pocketCandidate(for: depth))
            XCTAssertEqual(currentWidth.value, expectedWidth, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(currentWidth.start, currentWidth.end), expectedWidth, accuracy: 1e-6)
            XCTAssertEqual(currentDepth.value, expectedDepth, accuracy: 1e-6)
            XCTAssertEqual(currentDepth.start.y - currentDepth.end.y, expectedDepth, accuracy: 1e-6)
            let pdf = try ShopDrawingPDF.render(drawing, pocketDimensions: layout.pocketDimensions)
            XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0))
            let content = try XCTUnwrap(page.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            XCTAssertTrue(content.contains("Pocket dimensions"), content)
            XCTAssertTrue(content.contains("Pocket Width"), content)
            XCTAssertTrue(content.contains("Pocket Depth"), content)
            XCTAssertTrue(content.contains("PD1") && content.contains("PD2"), content)
            XCTAssertTrue(content.contains(drawing.dimensionLabel(expectedWidth, tolerance: tolerance)), content)
        }

        try await verify(history.current, width: 32, depth: 8)
        try await setParameters(parameters(thickness: 26, width: 36, depth: 12), in: history)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 116_160, accuracy: 0.001)
        try await verify(history.current, width: 36, depth: 12)
        history.undo()
        try await verify(history.current, width: 32, depth: 8)
        history.redo()
        try await verify(try await roundTrip(history, named: "Pocket Dimension Fixture.maccad"), width: 36, depth: 12)
    }

    @MainActor
    func testShopDrawingPocketDimensionsRejectLostGeometryAndDoNotReassignTheSource() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 60), thickness: 20, geometry: service)
        func point(_ world: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
            let relative = world - frame.origin
            return Point2(simd_dot(relative, frame.xDirection), simd_dot(relative, frame.yDirection))
        }
        func pocket(target: EvaluatedBody, from start: Point2, to end: Point2, name: String) async throws -> (Feature, CADID) {
            let top = try await target.topFace(at: 20, geometry: service)
            let frame = SketchFrame(origin: SIMD3(0, 0, 20), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
            var sketch = SketchDraft()
            let sides = try sketch.rectangle(start, end, dimensioned: true)
            let profile = try await add(.sketch(.init(frame: frame, draft: sketch)), inputs: [.face(target.version, top.key)], to: history)
            let cut = try await add(.extrude(.init(distance: 8, direction: .reverse, mode: .cut)),
                                    inputs: [.profile(profile.id), .target(target.version)], name: name, to: history)
            XCTAssertEqual(history.current.states[cut.id], .valid)
            return (cut, sides[0])
        }
        func drawing() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), sectionPosition: .fraction(0.5),
                                               in: history.current, geometry: service)
        }
        let (cut, edgeID) = try await pocket(target: stock, from: Point2(18, 16), to: Point2(50, 36), name: "First recess")
        let width = try ShopDrawingPocketDimension(view: .top, kind: .width, cutID: cut.id, edgeID: edgeID)
        let depth = try ShopDrawingPocketDimension(view: .front, kind: .depth, cutID: cut.id)
        let afterCut = try firstBody(in: history)
        func drill(on body: EvaluatedBody, at world: SIMD3<Double>, diameter: Double, depth: Double) async throws {
            let face = try await body.topFace(at: world.z, geometry: service)
            let settings = try HoleParameters(frame: face.frame, center: point(world, in: face.frame), diameter: diameter, depth: .blind(depth))
            let feature = try await add(.hole(settings), inputs: [.target(body.version), .face(body.version, face.key)], to: history)
            XCTAssertEqual(history.current.states[feature.id], .valid)
        }

        try await drill(on: afterCut, at: SIMD3(52, 26, 20), diameter: 6, depth: 3)
        let mouthClipped = try await drawing()
        XCTAssertEqual(mouthClipped.pocketCandidate(for: width)?.value, 32)
        XCTAssertNil(mouthClipped.pocketCandidate(for: depth))
        let clippedPDF = try ShopDrawingPDF.render(mouthClipped, pocketDimensions: [width, depth])
        XCTAssertFalse(clippedPDF.issues.contains { $0.hasPrefix("PD1") })
        XCTAssertTrue(clippedPDF.issues.contains { $0.hasPrefix("PD2") })
        history.undo()

        try await drill(on: afterCut, at: SIMD3(34, 26, 12), diameter: 4, depth: 3)
        let floorChanged = try await drawing()
        XCTAssertNil(floorChanged.pocketCandidate(for: width))
        XCTAssertNil(floorChanged.pocketCandidate(for: depth))
        let unavailable = try ShopDrawingPDF.render(floorChanged, pocketDimensions: [width, depth])
        XCTAssertTrue(unavailable.issues.contains { $0.hasPrefix("PD1") })
        XCTAssertTrue(unavailable.issues.contains { $0.hasPrefix("PD2") })
        history.undo()

        let (second, secondSide) = try await pocket(target: afterCut, from: Point2(57, 12), to: Point2(72, 28), name: "Second recess")
        let twoCuts = try await drawing()
        XCTAssertEqual(twoCuts.pocketCandidate(for: width)?.value, 32)
        XCTAssertNil(twoCuts.pocketCandidate(for: depth))
        let secondWidth = try ShopDrawingPocketDimension(view: .top, kind: .width, cutID: second.id, edgeID: secondSide)
        XCTAssertEqual(twoCuts.pocketCandidate(for: secondWidth)?.value, 15)
        XCTAssertNotEqual(twoCuts.pocketCandidate(for: width)?.cutID, twoCuts.pocketCandidate(for: secondWidth)?.cutID)
    }

    func testPositionedCircleHasEditableCenterAndRadius() throws {
        var draft = SketchDraft()
        let id = try draft.positionedCircle(center: Point2(12, -5), radius: 2.5), initial = try SketchSolver().solve(draft)
        XCTAssertEqual(initial.status, .fullyConstrained)
        XCTAssertEqual(initial.sketch.point(SketchRef(id, .center)), Point2(12, -5))
        draft.constraints[0].value = .point(Point2(16, 8))
        draft.constraints[1].value = .scalar(3.25)
        let edited = try SketchSolver().solve(draft)
        XCTAssertEqual(edited.status, .fullyConstrained)
        let circle = try XCTUnwrap(edited.sketch.entities.first)
        guard case .circle(let center, let radius) = circle.curve else { return XCTFail("Expected a circle.") }
        XCTAssertEqual(circle.id, id)
        assertXY(center, 16, 8, accuracy: 1e-5)
        XCTAssertEqual(radius, 3.25, accuracy: 1e-5)
    }

    func testDimensionedSlotKeepsItsSemicirclesAndTangentSidesWhenEdited() throws {
        let solver = SketchSolver()
        for axis in SketchDraft.SlotAxis.allCases {
            var draft = SketchDraft()
            let dimensions = try draft.positionedSlot(firstCenter: Point2(10, 12), centerDistance: 25, radius: 4, axis: axis)
            let initial = try solver.solve(draft)
            XCTAssertEqual(initial.status, .fullyConstrained)
            XCTAssertEqual(initial.degreesOfFreedom, 0)
            var edit = initial.sketch
            let position = Point2(14, 16)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.anchor })].value = .point(position)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.centerDistance })].value = .scalar(18)
            edit.constraints[try XCTUnwrap(edit.constraints.firstIndex { $0.id == dimensions.radius })].value = .scalar(3)
            let solved = try solver.solve(edit)
            XCTAssertEqual(solved.status, .fullyConstrained)
            XCTAssertEqual(solved.sketch.entities.map(\.id), initial.sketch.entities.map(\.id))
            XCTAssertEqual(solved.sketch.entities.filter(\.construction).count, 1)
            let outline = solved.sketch.entities.filter { !$0.construction }.map(\.curve)
            XCTAssertEqual(outline.count, 4)
            let direction = axis == .horizontal ? Point2(1, 0) : Point2(0, 1)
            let expectedCenters = [position, position + 18 * direction]
            let caps = outline.filter { $0.kind == .arc }
            XCTAssertEqual(caps.count, 2)
            for cap in caps {
                guard case .arc(let center, let radius, _, let sweep) = cap else { return XCTFail("Expected a round cap.") }
                XCTAssertTrue(expectedCenters.contains { simd_distance($0, center) < 1e-7 })
                XCTAssertEqual(radius, 3, accuracy: 1e-7)
                XCTAssertEqual(sweep, .pi, accuracy: 1e-7)
            }
            for (index, curve) in outline.enumerated() {
                let joint = try XCTUnwrap(curve.point(.end))
                let next = try XCTUnwrap(outline[(index + 1) % outline.count].point(.start))
                XCTAssertLessThan(simd_distance(joint, next), 1e-7)
                if case .line(let start, let end) = curve {
                    XCTAssertEqual(simd_length(end - start), 18, accuracy: 1e-7)
                    let center = try XCTUnwrap(outline[(index + 1) % outline.count].point(.center))
                    XCTAssertEqual(simd_dot(end - start, next - center), 0, accuracy: 1e-6)
                }
            }
        }
    }

    @MainActor func testNamedSlotWidthRebuildsBothCutsAndReopensWithTheOriginalBody() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        func definition(_ width: Double) throws -> DocumentParameter {
            DocumentParameter(name: "slot_width", kind: .length, formula: try ParameterFormula("\(width) mm", unit: .mm))
        }
        var draft = SketchDraft()
        let dimensions = try draft.positionedSlot(firstCenter: Point2(10, 12), centerDistance: 25, radius: 4, axis: .horizontal)
        let slot = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)],
                           expressions: [.init(field: .sketchDimension(.scalar(dimensions.radius)),
                                               formula: try ParameterFormula("slot_width / 2", unit: .mm))])
        try await edit(history, editing: slot.id) {
            $0.manifest.setParameters([try definition(8)])
            $0.manifest.features.append(slot)
        }
        let grid = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 15)
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))),
                          inputs: [.profile(slot.id), .target(stock.version)], to: history)
        func volume(width: Double) -> Double { (2_400 - 2 * (25 * width + Double.pi * pow(width / 2, 2))) * 8 }
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, volume(width: 8), accuracy: 0.001)
        let prepared = try await prepareEdit(history) { $0.manifest.setParameters([try definition(10)]) }
        XCTAssertTrue(prepared.downstreamProblems.isEmpty)
        XCTAssertEqual(history.current.active[stock.id]?.featureId, cut.id)
        try history.commit(prepared)
        let newVolume = volume(width: 10)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, newVolume, accuracy: 0.001)
        history.undo()
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, volume(width: 8), accuracy: 0.001)
        history.redo()
        let reopened = try await roundTrip(history, named: "Mounting Slots.maccad")
        let body = try firstBody(in: reopened)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.scene.properties.volume, newVolume, accuracy: 0.001)
        XCTAssertEqual(reopened.sketches[slot.id]?.solution.status, .fullyConstrained)
        XCTAssertEqual(reopened.package.manifest.features.first { $0.id == slot.id }?.expressions,
                       try capturedTestExpressions(slot.expressions, in: reopened.package.manifest))
    }

    @MainActor func testPatternedReverseThroughAllStartsAtTheOffsetInsideStock() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let seed = Point2(14, 20), columnSpacing = 28.0, copy = seed + Point2(columnSpacing, 0)
        var draft = SketchDraft()
        try draft.positionedCircle(center: seed, radius: 2)
        let profile = try await add(Feature.sketch(draft), to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: columnSpacing, rowSpacing: 0)
        func parameters(start: Double) -> Feature.Parameters {
            .extrude(.init(distance: 8, direction: .reverse, mode: .cut, extent: .throughAll,
                           pattern: .rectangular(grid), startOffset: start))
        }
        let cut = try await add(parameters(start: 4), inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let version = BodyVersion(stock.id, cut.id)
        func checkPockets(_ result: PartEvaluation, start: Double) throws {
            XCTAssertEqual(result.active[stock.id], version)
            XCTAssertEqual(result.patternCutDiagnostics[cut.id]?.positionsWithoutMaterial, [])
            let solid = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(solid.scene.properties.volume, 19_200 - 2 * 4 * .pi * start, accuracy: 1e-7)
            for center in [seed, copy] {
                let opening = try solid.holeRim(center: center, height: 0)
                let floor = try solid.holeRim(center: center, height: start)
                XCTAssertNotEqual(opening, floor)
            }
        }
        try checkPockets(history.current, start: 4)
        var revised = history.current.package
        let index = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == cut.id })
        revised.manifest.features[index].parameters = parameters(start: 6)
        try history.commit(try await history.prepare(revised, editing: cut.id))
        try checkPockets(history.current, start: 6)
        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: saved)))
        XCTAssertEqual(reopened.package.manifest.features[index].parameters, parameters(start: 6))
        try checkPockets(reopened, start: 6)
    }

    @MainActor func testThinWallToFaceUsesOffsetForTheStartAndRejectsAReversedRange() async throws {
        let service = geometry
        let (history, support, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let face = try await Self.topFace(of: support, at: 8, geometry: service)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(80, 20), radius: 4)
        let path = try await add(Feature.sketch(draft), to: history)
        func parameters(start: Double) -> Feature.Parameters {
            .extrude(.init(distance: 1, extent: .toFace, thinWallThickness: 2, startOffset: start))
        }
        let sweep = try await add(parameters(start: 3), inputs: [.profile(path.id), .face(support.version, face.key)], to: history)
        let spacer = try bodyFor(sweep.id, in: history)
        XCTAssertEqual(spacer.scene.properties.minimum.z, 3, accuracy: 1e-7)
        XCTAssertEqual(spacer.scene.properties.maximum.z, 8, accuracy: 1e-7)
        XCTAssertEqual(spacer.scene.properties.volume, 80 * .pi, accuracy: 1e-7)
        var revised = history.current.package
        let index = try XCTUnwrap(revised.manifest.features.firstIndex { $0.id == sweep.id })
        revised.manifest.features[index].parameters = parameters(start: 6)
        try history.commit(try await history.prepare(revised, editing: sweep.id))
        let shorter = try XCTUnwrap(history.current.versions[spacer.version])
        XCTAssertEqual(history.current.active[spacer.id], spacer.version)
        XCTAssertEqual(history.current.active[support.id], support.version)
        XCTAssertEqual(shorter.scene.properties.minimum.z, 6, accuracy: 1e-7)
        XCTAssertEqual(shorter.scene.properties.maximum.z, 8, accuracy: 1e-7)
        XCTAssertEqual(shorter.scene.properties.volume, 32 * .pi, accuracy: 1e-7)
        let committed = history.current.package.manifest
        revised = history.current.package
        revised.manifest.features[index].parameters = parameters(start: 9)
        try await assertGeometryFailure("To Face should reject a start plane beyond the selected end face.") {
            _ = try await history.prepare(revised, editing: sweep.id)
        } verify: { failure in XCTAssertTrue(failure.fields.contains(.support), failure.message) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[spacer.version]?.scene.solid === shorter.scene.solid)
    }

    @MainActor func testCircularJoinPreservesTheAddedVolumeAtTheMinimumSweep() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        var sketch = SketchDraft()
        try sketch.positionedCircle(center: Point2(35, 20), radius: 2)
        let profile = try await add(Feature.sketch(sketch), to: history)
        let sweep = 0.000001, chord = 20 * sin(sweep / 12)
        let addedAreaPerStep = 8 * asin(chord / 4) + chord * sqrt(16 - chord * chord) / 2
        // At this sweep, earlier discs change the adjacent-disc sum by less than the volume tolerance.
        let expected = 19_200 + 3 * (4 * .pi + 6 * addedAreaPerStep)
        for sign in [1.0, -1] {
            let layout = try CircularCutPattern(count: 7, center: Point2(25, 20), sweep: sign * sweep)
            let join = Feature.extrude(profile.id, distance: 4, mode: .join, pattern: .circular(layout), extraInputs: [.target(stock.version)], startOffset: 7)
            let version = BodyVersion(stock.id, join.id)
            var package = history.current.package
            package.manifest.features.append(join)
            let proposed = try await history.prepare(package, editing: join.id)
            let joined = try XCTUnwrap(proposed.result.versions[version])
            XCTAssertEqual(proposed.result.active[stock.id], version)
            assertSolid(joined.scene.properties, volume: expected, volumeAccuracy: 1e-7)
        }
    }

    @MainActor func testCircularJoinToFaceFollowsTheSignedSweepAndReplaysItsRims() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        var stopDraft = SketchDraft()
        try stopDraft.rectangle(Point2(70, 0), Point2(82, 12))
        let stop = try await add(Feature.sketch(stopDraft), to: history)
        let stopSweep = try await add(Feature.extrude(stop.id, distance: 15), to: history)
        let support = try bodyFor(stopSweep.id, in: history)
        let end = try await Self.topFace(of: support, at: 15, geometry: service)
        let centers = [Point2(42, 20), Point2(30, 8), Point2(18, 20)]
        var draft = SketchDraft()
        try draft.positionedCircle(center: centers[0], radius: 2)
        let profile = try await add(Feature.sketch(draft), to: history)
        let pattern = try CircularCutPattern(count: 3, center: Point2(30, 20), sweep: -.pi)
        let join = try await add(.extrude(.init(distance: 8, mode: .join, extent: .toFace, pattern: .circular(pattern), startOffset: 6)),
                           inputs: [.profile(profile.id), .target(stock.version), .face(support.version, end.key)], to: history)
        let version = BodyVersion(stock.id, join.id)
        func verify(_ result: PartEvaluation, height: Double) throws -> [String] {
            XCTAssertEqual(result.active[stock.id], version)
            XCTAssertEqual(result.active[support.id], support.version)
            XCTAssertNil(result.patternCutDiagnostics[join.id])
            let body = try XCTUnwrap(result.versions[version])
            XCTAssertEqual(body.scene.properties.volume, 19_200 + 12 * .pi * (height - 8), accuracy: 1e-7)
            XCTAssertEqual(body.scene.properties.maximum.z, height, accuracy: 1e-7)
            return try centers.map { try body.holeRim(center: $0, height: height) }
        }
        let rims = try verify(history.current, height: 15)
        XCTAssertEqual(Set(rims).count, centers.count)
        try await editFeature(stopSweep.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 17)) }
        XCTAssertEqual(try verify(history.current, height: 17), rims)
        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: saved)))
        XCTAssertEqual(try verify(reopened, height: 17), rims)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters, join.parameters)
        let committed = history.current.package.manifest
        let committedSolid = try XCTUnwrap(history.current.versions[version]?.scene.solid)
        let detached = try CircularCutPattern(count: 3, center: Point2(15, 20), sweep: -.pi)
        var rejected = history.current.package
        let joinIndex = try XCTUnwrap(rejected.manifest.features.firstIndex { $0.id == join.id })
        rejected.manifest.features[joinIndex].parameters = .extrude(.init(
            distance: 8, mode: .join, extent: .toFace, pattern: .circular(detached), startOffset: 6))
        try await assertGeometryFailure("Join should reject detached bosses.") {
            _ = try await history.prepare(rejected, editing: join.id)
        } verify: { failure in XCTAssertEqual(failure.kind, .multipleResults) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[version]?.scene.solid === committedSolid)
        rejected.manifest.features[joinIndex].inputs = [.profile(profile.id), .target(stock.version)]
        rejected.manifest.features[joinIndex].parameters = .extrude(.init(
            distance: 1, mode: .join, pattern: .circular(pattern), startOffset: 6))
        try await assertGeometryFailure("Patterned Join should reject bosses that only occupy existing stock.") {
            _ = try await history.prepare(rejected, editing: join.id)
        } verify: { failure in XCTAssertEqual(failure.kind, .noMaterialEffect) }
        XCTAssertEqual(history.current.package.manifest, committed)
        XCTAssertTrue(history.current.versions[version]?.scene.solid === committedSolid)
    }

    @MainActor func testThroughGridReplaysAfterStockChangeAndKeepsPatternEdgeReferences() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(10, 12), radius: 2)
        let sketch = try await add(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)], to: history)
        let pattern = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 16, rowSpacing: 12)
        let (drilled, cut) = try await addBody(.extrude(.init(distance: 2, direction: .reverse, mode: .cut, extent: .throughAll, pattern: .rectangular(pattern))),
                          inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        XCTAssertEqual(drilled.id, stock.id)
        XCTAssertEqual(drilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 8, accuracy: 0.001)
        let rim = try drilled.holeRim(center: Point2(42, 24), height: 8)
        let (firstOutput, chamfer) = try await addBody(.chamfer(0.3), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
        XCTAssertLessThan(firstOutput.scene.properties.volume, drilled.scene.properties.volume)
        try await edit(history, editing: extrusion.id, checkDownstream: true) { $0.manifest.features[1].parameters = .extrude(.init(distance: 20)) }
        let tallerDrilled = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(tallerDrilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 20, accuracy: 0.001)
        XCTAssertEqual(try tallerDrilled.holeRim(center: Point2(42, 24), height: 20), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)
        let widerGrid = try RectangularCutPattern(columns: 3, rows: 3, columnSpacing: 16, rowSpacing: 12)
        try await edit(history, editing: cut.id, checkDownstream: true) {
            $0.manifest.features[3].parameters = .extrude(.init(distance: 2, direction: .reverse, mode: .cut,
                                                                extent: .throughAll, pattern: .rectangular(widerGrid)))
        }
        let expanded = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(expanded.scene.properties.volume, (2400 - 9 * .pi * 4) * 20, accuracy: 0.001)
        XCTAssertEqual(try expanded.holeRim(center: Point2(42, 24), height: 20), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)
        let document = try await saveAndOpenDocument(history, named: "Hole Pattern.maccad")
        XCTAssertEqual(document.part.states[chamfer.id], .valid)
        XCTAssertEqual(document.part.bodies.first?.id, stock.id)
        document.editFeature(cut.id)
        XCTAssertEqual(document.command?.extent, .throughAll)
        XCTAssertEqual(document.command?.patternKind, .rectangular)
        XCTAssertEqual(document.command?.patternRows, "3")
        XCTAssertEqual(document.command?.patternColumns, "3")
    }

    @MainActor func testSemicircularCutCopiesRetainTheirOwnLongitudinalEdges() async throws {
        let frame = SketchFrame(.xy)
        func id(_ index: Int) throws -> CADID {
            try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-0000-0000-00000000000\(index)\"".utf8))
        }
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let largerGrid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let pivot = Point2(20, 20), circle = try CircularCutPattern(count: 2, center: pivot, sweep: .pi / 2)
        let largerCircle = try CircularCutPattern(count: 3, center: pivot, sweep: .pi)
        // These rim keys were captured before the endpoint fix. The original
        // naming remains valid on each pattern's second cutout.
        let patterns: [(name: String, initial: CutPattern, expanded: CutPattern, corners: [Point2], legacyRim: String)] = [
            ("Rectangular", .rectangular(grid), .rectangular(largerGrid), [Point2(26, 20), Point2(34, 20)],
             "shape/26ca911b04cacf0958882d68b11186b6aa12f95655f901ad67aaf3d6917d3b5b"),
            ("Circular", .circular(circle), .circular(largerCircle), [Point2(20, 6), Point2(20, 14)],
             "shape/07ef147052d3ffef27d6484f09f916ab21c552d25b790f9ff678cd3f73a69933")
        ]
        for pattern in patterns {
            let history = makeHistory(), corners = [Point2.zero, Point2(60, 0), Point2(60, 40), Point2(0, 40)]
            let stockDraft = try SketchDraft(entities: corners.indices.map { index in
                SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]), id: try id(index + 1))
            })
            let stockProfile = try await add(.sketch(.init(frame: frame, draft: stockDraft)), inputs: [.datum(.xy)], to: history)
            try await append(Feature.extrude(stockProfile.id, distance: 10), to: history)
            let stock = try firstBody(in: history)
            let arc = SketchEntity(.arc(center: Point2(10, 20), radius: 4, startAngle: 0, sweep: .pi), id: try id(5))
            let chord = SketchEntity(.line(Point2(14, 20), Point2(6, 20)), id: try id(6))
            let profile = try await add(.sketch(.init(frame: frame, draft: SketchDraft(entities: [arc, chord]))), inputs: [.datum(.xy)], to: history)
            func parameters(_ pattern: CutPattern) -> ExtrudeParameters {
                .init(distance: 1, direction: .normal, mode: .cut, extent: .throughAll, pattern: pattern)
            }
            let (original, cut) = try await addBody(.extrude(parameters(pattern.initial)), inputs: [.profile(profile.id), .target(stock.version)], to: history)
            let mesh = original.scene.mesh
            let keys = try pattern.corners.map { corner in
                let edge = try XCTUnwrap(mesh.edges.first { item in
                    let points = mesh.edgePoints[item.points].map(mesh.worldPoint)
                    return points.allSatisfy { simd_distance(Point2($0.x, $0.y), corner) < 1e-7 }
                        && points.contains { abs($0.z) < 1e-7 } && points.contains { abs($0.z - 10) < 1e-7 }
                })
                return try XCTUnwrap(mesh.edgeReferences[edge.key], pattern.name)
            }
            XCTAssertEqual(Set(keys).count, 2)
            let (oldRimLength, _) = try await geometry.measure(original.scene.solid, key: pattern.legacyRim, kind: .length)
            XCTAssertEqual(oldRimLength, 4 * .pi, accuracy: 1e-8)
            let chamfer = try await add(.chamfer(0.2), inputs: [.target(original.version)] + keys.map { .edge(original.version, $0) }, to: history)
            try await edit(history, editing: cut.id, checkDownstream: true) { $0.manifest.features[3].parameters = .extrude(parameters(pattern.expanded)) }
            let reopened = try await roundTrip(history, named: "\(pattern.name) Semicircle Chamfer.maccad")
            XCTAssertEqual(reopened.states[chamfer.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.last?.inputs, chamfer.inputs)
            let substrate = try XCTUnwrap(reopened.versions[original.version])
            for (key, corner) in zip(keys, pattern.corners) {
                let (length, center) = try await geometry.measure(substrate.scene.solid, key: key, kind: .length)
                XCTAssertEqual(length, 10, accuracy: 1e-8)
                assertXY(center, corner.x, corner.y, accuracy: 1e-8)
            }
            let (rimLength, _) = try await geometry.measure(substrate.scene.solid, key: pattern.legacyRim, kind: .length)
            XCTAssertEqual(rimLength, oldRimLength, accuracy: 1e-8)
        }
    }

    @MainActor func testPatternedCutKeepsLegacyRimsThroughDepthAndDirectionEdits() async throws {
        let history = makeHistory()
        func id(_ suffix: String) throws -> CADID {
            try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-8000-0000000000\(suffix)\"".utf8))
        }
        let corners = [Point2(0, 0), Point2(60, 0), Point2(60, 40), Point2(0, 40)]
        let edges = try corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % corners.count]), id: try id("0\(index)"))
        }
        let plate = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: edges))), inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(plate.id, distance: 10), to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let circle = SketchEntity(.circle(center: Point2(20, 20), radius: 2), id: try id("42"))
        let profile = try await add(.sketch(.init(frame: top.frame, draft: SketchDraft(entities: [circle]))), inputs: [.face(stock.version, top.key)], to: history)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0))
        let (drilled, cut) = try await addBody(.extrude(.init(distance: 10, direction: .reverse, mode: .cut, pattern: pattern)),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let upper = try drilled.holeRim(center: Point2(40, 20), height: 10)
        let lower = try drilled.holeRim(center: Point2(40, 20), height: 0)
        // These were the OCCT history keys for the copied rim when both cutter caps coincided with the plate.
        let previousUpper = "shape/1e949d769126db76041784e532634bb881cc326a30ce1f9d031fec044c8c9496"
        let previousLower = "shape/b036f665d56a3b4a6e4ae64458752cef352ba0a38e1734ad61cde32608c37a1c"
        let oldInputs: [FeatureInput] = [.target(drilled.version), .edge(drilled.version, previousUpper), .edge(drilled.version, previousLower)]
        let draft = Feature(.chamfer(0.3), inputs: oldInputs), encoded = try JSONEncoder().encode(draft)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy["parameters"] = ["distance": 0.3]
        let finish = try JSONDecoder().decode(Feature.self, from: JSONSerialization.data(withJSONObject: legacy))
        try await edit(history) { $0.manifest.features.append(finish) }
        XCTAssertEqual(history.current.states[finish.id], .valid)
        let originalVolume = try firstBody(in: history).scene.properties.volume, directory = try temporaryFolder()
        let file = directory.appendingPathComponent("Drilled Plate.maccad")
        let original = try await roundTrip(history, to: file)
        XCTAssertEqual(original.states[finish.id], .valid)
        XCTAssertEqual(original.package.manifest.features.last?.inputs, oldInputs)
        history.open(original)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        document.editFeature(finish.id)
        let source = try XCTUnwrap(document.part.versions[drilled.version])
        XCTAssertEqual(document.command?.missingEdgeIndices(in: source), [])
        XCTAssertNil(document.command?.replacingEdgeIndex)
        XCTAssertEqual(source.scene.mesh.preferredEdgeReference(previousUpper), upper)
        XCTAssertEqual(source.scene.mesh.preferredEdgeReference(previousLower), lower)
        document.selectCommandEdge(lower, toggling: true)
        XCTAssertEqual(document.command?.edges, [previousUpper])
        document.selectCommandEdge(lower, toggling: true)
        XCTAssertEqual(document.command?.edges, [previousUpper, lower])
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest.features.last?.inputs, oldInputs)
        document.editSelected()
        await document.applyCommand { $0.amount = "0.45 mm" }
        let applied = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(applied.parameters, .chamfer(0.45))
        XCTAssertEqual(applied.inputs, oldInputs)
        XCTAssertFalse(applied.requiresExplicitTangentEdges)
        XCTAssertLessThan(try firstBody(in: document.part).scene.properties.volume, originalVolume)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, .chamfer(0.3))
        let stableInputs: [FeatureInput] = [.target(drilled.version), .edge(drilled.version, upper), .edge(drilled.version, lower)]
        var thinnerStock = history.current.package
        let extrusion = thinnerStock.manifest.features[1].id
        thinnerStock.manifest.features[1].parameters = .extrude(.init(distance: 8))
        let thinner = try await history.prepare(thinnerStock, editing: extrusion)
        XCTAssertTrue(thinner.downstreamProblems.isEmpty)
        XCTAssertEqual(thinner.result.states[finish.id], .valid)
        XCTAssertEqual(thinner.result.package.manifest.features.last?.inputs, stableInputs)
        let thinnerDrilled = try XCTUnwrap(thinner.result.versions[drilled.version])
        XCTAssertEqual(try thinnerDrilled.holeRim(center: Point2(40, 20), height: 0), lower)
        XCTAssertEqual(try thinnerDrilled.holeRim(center: Point2(40, 20), height: 8), upper)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, oldInputs)
        for (extent, direction, distance) in [(ExtrudeParameters.Extent.distance, ExtrudeParameters.Direction.reverse, 12.0),
                                              (.throughAll, .reverse, 12), (.throughAll, .symmetric, 12)] {
            let preview = try await prepareEdit(history, editing: cut.id) {
                $0.manifest.features[3].parameters = .extrude(.init(distance: distance, direction: direction,
                                                                    mode: .cut, extent: extent, pattern: pattern))
            }
            XCTAssertTrue(preview.downstreamProblems.isEmpty)
            XCTAssertEqual(preview.result.package.manifest.features.last?.inputs, stableInputs)
            if extent == .distance { XCTAssertEqual(history.current.package.manifest.features.last?.inputs, oldInputs) }
            try history.commit(preview)
            XCTAssertEqual(history.current.states[finish.id], .valid)
            XCTAssertEqual(try firstBody(in: history).scene.properties.volume, originalVolume, accuracy: 1e-8)
        }
        let incomplete = try await prepareEdit(history, editing: cut.id) { $0.manifest.features[3].parameters = .extrude(.init(distance: 8, direction: .reverse, mode: .cut, pattern: pattern)) }
        XCTAssertEqual(incomplete.downstreamProblems.map(\.id), [finish.id])
        XCTAssertEqual(incomplete.result.states[finish.id]?.title, "Blocked")
        XCTAssertEqual(history.current.states[finish.id], .valid)
        let reopened = try await roundTrip(history, to: file)
        XCTAssertEqual(reopened.states[finish.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, stableInputs)
    }

    @MainActor func testCircularCutRimFollowsAUniqueNotchAndBlocksOnSplit() async throws {
        for (startX, endX, arcCount) in [(56.0, 58.0, 1), (4.0, 2.0, 2)] {
            let (history, stock, _) = try await makeStockHistory(thickness: 10)
            let frame = SketchFrame(.xy)
            var draft = SketchDraft()
            try draft.positionedCircle(center: Point2(startX, 20), radius: 3)
            let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], to: history)
            let (drilled, cut) = try await addBody(.extrude(.init(distance: 10, mode: .cut, extent: .throughAll)),
                              inputs: [.profile(profile.id), .target(stock.version)], to: history)
            let rim = try drilled.holeRim(center: Point2(startX, 20), height: 10, radius: 3)
            let finish = try await add(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
            var package = history.current.package
            let centerConstraint = try XCTUnwrap(draft.constraints.firstIndex { $0.kind == .fixPoint })
            draft.constraints[centerConstraint].value = .point(Point2(endX, 20))
            let profileIndex = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == profile.id })
            package.manifest.features[profileIndex].parameters = .sketch(.init(frame: frame, draft: draft))
            let opened = try await history.prepare(package, editing: profile.id)
            let notched = try XCTUnwrap(opened.result.versions[drilled.version]), mesh = notched.scene.mesh
            let arcs = mesh.edges.filter { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                return points.count > 2 && points.allSatisfy { abs($0.z - 10) < 1e-6 && abs(hypot($0.x - endX, $0.y - 20) - 3) < 1e-6 }
            }
            XCTAssertEqual(arcs.count, arcCount)
            XCTAssertEqual(opened.result.package.manifest.features.last?.inputs, finish.inputs)
            if arcCount > 1 {
                XCTAssertEqual(opened.downstreamProblems.map(\.id), [finish.id])
                XCTAssertEqual(opened.result.states[finish.id]?.title, "Blocked")
                continue
            }
            XCTAssertTrue(opened.downstreamProblems.isEmpty)
            XCTAssertEqual(opened.result.states[finish.id], .valid)
            let newArc = try XCTUnwrap(arcs.first)
            XCTAssertEqual(mesh.edgeReferences[newArc.key], rim)
            try history.commit(opened)
            let reopened = try await roundTrip(history, named: "Plate with Side Notch.maccad")
            XCTAssertEqual(reopened.states[finish.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.last?.inputs, finish.inputs)
            let replayed = try XCTUnwrap(reopened.versions[drilled.version])
            let length = try await geometry.measure(replayed.scene.solid, key: rim, kind: .length).0
            XCTAssertEqual(length, 3 * (2 * .pi - 2 * acos(2.0 / 3)), accuracy: 1e-8)
        }
    }

    @MainActor func testExistingRearChamferFollowsTheEdgeTrimmedByASecondCornerChamfer() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        func edge(in body: EvaluatedBody, matching predicate: (SIMD3<Double>) -> Bool) throws -> String {
            let mesh = body.scene.mesh
            let matches = mesh.edges.filter {
                let points = mesh.edgePoints[$0.points].map(mesh.worldPoint)
                return points.count > 1 && points.allSatisfy(predicate)
            }
            XCTAssertEqual(matches.count, 1)
            let selected = try XCTUnwrap(matches.first)
            return try XCTUnwrap(mesh.edgeReferences[selected.key])
        }
        let frontLeft = try edge(in: stock) { abs($0.x) < 1e-7 && abs($0.y) < 1e-7 }
        let rearRight = try edge(in: stock) { abs($0.x - 60) < 1e-7 && abs($0.y - 40) < 1e-7 }
        let (first, corners) = try await addBody(.chamfer(1), inputs: [.target(stock.version), .edge(stock.version, frontLeft)], to: history)
        let angle = 0.3, translation = SIMD3<Double>(3, 4, 2)
        let (moved, transform) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, angle), translation: translation)),
                                inputs: [.target(first.version)], to: history)
        let rearOrigin = SIMD3(-40 * sin(angle), 40 * cos(angle), 10) + translation
        func isRearTop(_ point: SIMD3<Double>) -> Bool {
            let offset = point - rearOrigin
            return abs(-offset.x * sin(angle) + offset.y * cos(angle)) < 1e-6 && abs(offset.z) < 1e-6
        }
        let historical = try edge(in: moved, matching: isRearTop)
        let entrance = try await add(.chamfer(0.2), inputs: [.target(moved.version), .edge(moved.version, historical)], to: history)
        let before = try await geometry.measure(moved.scene.solid, key: historical, kind: .length).0
        XCTAssertEqual(before, 60, accuracy: 1e-8)
        let candidate = try await prepareFeatureEdit(corners.id, in: history) { $0.inputs.append(.edge(stock.version, rearRight)) }
        XCTAssertEqual(candidate.result.states[entrance.id], .valid)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        XCTAssertEqual(candidate.result.package.manifest.features.last?.inputs, entrance.inputs)
        try history.commit(candidate)
        let reopened = try await roundTrip(history, named: "Corner Chamfers.maccad")
        XCTAssertEqual(reopened.states[entrance.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, entrance.inputs)
        let replayed = try XCTUnwrap(reopened.versions[moved.version])
        let preferred = try edge(in: replayed, matching: isRearTop)
        XCTAssertNotEqual(preferred, historical)
        XCTAssertEqual(replayed.scene.mesh.preferredEdgeReference(historical), preferred)
        let after = try await geometry.measure(replayed.scene.solid, key: historical, kind: .length).0
        XCTAssertEqual(after, 59, accuracy: 1e-8)
    }

    @MainActor func testThroughCutDirectionAndOutOfStockPatternDoNotChangeHistory() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12, direction: .symmetric)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(10, 10), radius: 2)
        let sketch = try await add(Feature.sketch(draft), to: history)
        let (partial, cut) = try await addBody(.extrude(.init(distance: 1, direction: .normal, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        XCTAssertEqual(partial.scene.properties.volume, 2400 * 12 - 24 * .pi, accuracy: 0.001)
        try await edit(history, editing: cut.id) { $0.manifest.features[3].parameters = .extrude(.init(distance: 1, direction: .symmetric, mode: .cut, extent: .throughAll)) }
        let through = try firstBody(in: history)
        XCTAssertEqual(through.scene.properties.volume, 2400 * 12 - 48 * .pi, accuracy: 0.001)
        history.undo()
        XCTAssertEqual(history.current.bodies.first?.scene.properties.volume, partial.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.bodies.first?.scene.properties.volume, through.scene.properties.volume)
        var outside = SketchDraft()
        try outside.positionedCircle(center: Point2(100, 20), radius: 2)
        let unused = try await add(Feature.sketch(outside), to: history)
        let previous = history.current.package.manifest
        let pattern = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 15, rowSpacing: 0)
        do {
            try await append(Feature.extrude(unused.id, distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(pattern), extraInputs: [.target(through.version)]), to: history)
            XCTFail("A cut must remove material.")
        } catch { XCTAssertEqual(history.current.package.manifest, previous) }
    }

    @MainActor func testTemporarySweepCuttersCanExtendPastTheFinishedBodyEnvelope() async throws {
        let (history, initial, _) = try await makeStockHistory(thickness: 10)
        let (stock, move) = try await addBody(.transform(.init(translation: SIMD3(0, 0, 99_989))), inputs: [.target(initial.version)], to: history)
        let top = try await stock.topFace(at: 99_999, geometry: geometry)
        let support = FeatureInput.face(stock.version, top.key)
        var circle = SketchDraft()
        try circle.positionedCircle(center: Point2(10, 10), radius: 2)
        let pocket = try await add(.sketch(.init(frame: top.frame, draft: circle)), inputs: [support], to: history)
        let axis = SketchEntity(.line(Point2(20, 20), Point2(30, 20)), construction: true)
        var radialSection = SketchDraft(entities: [axis])
        try radialSection.rectangle(Point2(20, 20), Point2(30, 22))
        let groove = try await add(.sketch(.init(frame: top.frame, draft: radialSection)), inputs: [support], to: history)
        // Both cutters reach Z=100,001. Only the 2 mm pocket and half of the
        // revolved cylinder intersect the stock below its top face.
        let sweeps: [(CADID, Double, (ExtrudeParameters.Mode) -> Feature.Parameters)] = [
            (pocket.id, 8 * .pi, { .extrude(.init(distance: 4, direction: .symmetric, mode: $0)) }),
            (groove.id, 20 * .pi, { .revolve(.init(angle: 2 * .pi, mode: $0, axisEntityId: axis.id)) })
        ]
        var current = stock, expectedVolume = stock.scene.properties.volume
        for (profile, removal, parameters) in sweeps {
            let before = history.current.package.manifest
            for mode in [ExtrudeParameters.Mode.newBody, .join] {
                let inputs: [FeatureInput] = mode == .newBody ? [.profile(profile)] : [.profile(profile), .target(current.version)]
                let sweep = Feature(parameters(mode), inputs: inputs)
                var candidate = history.current.package
                candidate.manifest.features.append(sweep)
                try await assertGeometryFailure("A \(mode.title) result would exceed the modeling envelope.") {
                    _ = try await history.prepare(candidate, editing: sweep.id)
                } verify: { failure in
                    XCTAssertEqual(failure.kind, .invalidShape)
                    XCTAssertTrue(failure.message.contains("modeling envelope"))
                    XCTAssertEqual(history.current.package.manifest, before)
                }
            }
            let cut = try await add(parameters(.cut), inputs: [.profile(profile), .target(current.version)], to: history)
            current = try firstBody(in: history)
            XCTAssertEqual(current.version, BodyVersion(stock.id, cut.id))
            expectedVolume -= removal
            let properties = current.scene.properties
            assertSolidDistance(properties, volume: expectedVolume, min: stock.scene.properties.minimum, max: stock.scene.properties.maximum, volumeAccuracy: 0.001, boundsAccuracy: 1e-6)
        }
        let reopened = try await history.prepareOpen(history.current.package)
        let replayed = try firstBody(in: reopened)
        XCTAssertEqual(replayed.version, current.version)
        XCTAssertEqual(replayed.scene.properties.volume, expectedVolume, accuracy: 0.001)
    }

    func testInvalidGridCountsAndLegacyExtrudeDecoding() throws {
        XCTAssertThrowsError(try RectangularCutPattern(columns: Int.max, rows: Int.max, columnSpacing: 1, rowSpacing: 1))
        XCTAssertThrowsError(try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 0, rowSpacing: 8))
        XCTAssertThrowsError(try RectangularCutPattern(columns: 1, rows: 1, columnSpacing: 0, rowSpacing: 0))
        let wire = Data(#"{"distance":8,"direction":"normal","mode":"cut"}"#.utf8)
        let legacy = try JSONDecoder().decode(ExtrudeParameters.self, from: wire)
        XCTAssertEqual(legacy.extent, .distance)
        XCTAssertNil(legacy.pattern)
        XCTAssertEqual(try JSONDecoder().decode(ExtrudeParameters.self, from: JSONEncoder().encode(legacy)), legacy)
    }

    @MainActor func testFullCircularCutPreservesHoleReferencesAfterCountAndThicknessEdits() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry)
        let center = Point2(30, 20)
        var draft = SketchDraft()
        try draft.positionedCircle(center: center + Point2(12, 0), radius: 2)
        let sketch = try await add(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)], to: history)
        func parameters(count: Int) throws -> ExtrudeParameters {
            let pattern = try CircularCutPattern(count: count, center: center, sweep: 2 * .pi)
            return .init(distance: 1, direction: .reverse, mode: .cut, extent: .throughAll, pattern: .circular(pattern))
        }
        let (drilled, cut) = try await addBody(.extrude(try parameters(count: 6)), inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        XCTAssertEqual(drilled.id, stock.id)
        XCTAssertEqual(drilled.scene.properties.volume, (2400 - 6 * .pi * 4) * 8, accuracy: 0.001)
        let secondHole = center + Point2(6, 6 * sqrt(3)), rim = try drilled.holeRim(center: secondHole, height: 8)
        let chamfer = try await add(.chamfer(0.3), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
        try await edit(history, editing: cut.id, checkDownstream: true) { $0.manifest.features[3].parameters = .extrude(try parameters(count: 8)) }
        try await edit(history, editing: extrusion.id, checkDownstream: true) { $0.manifest.features[1].parameters = .extrude(.init(distance: 16)) }
        let tallerDrilled = try XCTUnwrap(history.current.versions[drilled.version])
        XCTAssertEqual(tallerDrilled.scene.properties.volume, (2400 - 8 * .pi * 4) * 16, accuracy: 0.001)
        let movedHole = center + Point2(repeating: 12 / sqrt(2))
        XCTAssertEqual(try tallerDrilled.holeRim(center: movedHole, height: 16), rim)
        XCTAssertEqual(history.current.states[chamfer.id], .valid)
        let opened = try await saveAndOpenDocument(history, named: "Bolt Circle.maccad", assertNoError: false)
        XCTAssertEqual(opened.part.states[chamfer.id], .valid)
        opened.editFeature(cut.id)
        XCTAssertEqual(opened.command?.patternKind, .circular)
        XCTAssertEqual(opened.command?.circularCount, "8")
        XCTAssertEqual(opened.command?.circularCenterX, "30")
        XCTAssertEqual(opened.command?.circularCenterY, "20")
        XCTAssertEqual(opened.command?.circularSweep, "360")
    }

    @MainActor func testNegativePartialSweepRotatesSlotOnXZPlane() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8, plane: .xz)
        var slot = try SketchDraft.rectangle(Point2(43, 19), Point2(47, 21))
        let sketch = try await add(Feature.sketch(slot, on: .xz), to: history)
        let pattern = try CircularCutPattern(count: 2, center: Point2(30, 20), sweep: -.pi / 2)
        let (cut, feature) = try await addBody(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern))),
                              inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        XCTAssertEqual(cut.scene.properties.volume, (2400 - 2 * 8) * 8, accuracy: 0.001)
        let mesh = cut.scene.mesh, worldCorners = mesh.corners.map(mesh.worldPoint)
        let slotCorners = worldCorners.filter { point in
            let x = point.x - 30, z = point.z - 5
            return abs(point.y) < 1e-5 && abs(x) < 3 && abs(z) < 3
        }
        XCTAssertEqual(slotCorners.count, 4)
        XCTAssertEqual(try XCTUnwrap(slotCorners.map(\.x).max()) - XCTUnwrap(slotCorners.map(\.x).min()), 2, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(slotCorners.map(\.z).max()) - XCTUnwrap(slotCorners.map(\.z).min()), 4, accuracy: 1e-5)
    }

    func testCircularSweepValidationAndUnmarkedRectangularWire() throws {
        XCTAssertThrowsError(try CircularCutPattern(count: 1, center: .zero, sweep: .pi))
        XCTAssertThrowsError(try CircularCutPattern(count: 6, center: Point2(.nan, 0), sweep: .pi))
        XCTAssertThrowsError(try CircularCutPattern(count: 6, center: .zero, sweep: 3 * .pi))
        let nearTurn = 2 * Double.pi - 1e-8, almostFull = try CircularCutPattern(count: 6, center: .zero, sweep: nearTurn)
        XCTAssertEqual(almostFull.sweep.bitPattern, nearTurn.bitPattern)
        XCTAssertEqual(almostFull.angularStep, nearTurn / 5)
        XCTAssertEqual(almostFull.angle(at: 5).bitPattern, nearTurn.bitPattern)
        let fullReverse = try CircularCutPattern(count: 6, center: .zero, sweep: -2 * .pi)
        XCTAssertEqual(fullReverse.angularStep, -.pi / 3, accuracy: 1e-10)
        XCTAssertEqual(fullReverse.angle(at: 5), -5 * .pi / 3, accuracy: 1e-10)
        let partial = try CircularCutPattern(count: 6, center: .zero, sweep: -.pi)
        XCTAssertEqual(partial.angularStep, -.pi / 5, accuracy: 1e-10)
        let wire = Data(#"{"columns":3,"rows":2,"columnSpacing":16,"rowSpacing":12}"#.utf8)
        let decoded = try JSONDecoder().decode(CutPattern.self, from: wire)
        XCTAssertEqual(decoded, .rectangular(try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 16, rowSpacing: 12)))
        let encoded = try JSONEncoder().encode(decoded)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["kind"])
    }

    @MainActor func testNearFullCircularSweepKeepsItsEndpointForCutAndHole() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let requested = try Dimensions.angle("359.99998 deg", locale: Locale(identifier: "en_US")), seed = Point2(42, 20)
        let pattern = try CircularCutPattern(count: 2, center: Point2(-80_000, 20), sweep: requested), radius = 0.004
        let draft = try SketchDraft.circle(center: seed, radius: radius, positioned: true)
        let profile = try await add(Feature.sketch(draft), to: history)
        let cut = try await add(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern))),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let volume = stock.scene.properties.volume - 2 * .pi * radius * radius * 8
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, volume, accuracy: 1e-7)
        guard case .extrude(let savedCut) = history.current.package.manifest.features.last?.parameters,
              case .circular(let cutPattern) = savedCut.pattern else { return XCTFail("Expected a circular Cut.") }
        XCTAssertEqual(cutPattern.sweep.bitPattern, requested.bitPattern)
        history.undo()
        let support = try await stock.topFace(at: 8, geometry: geometry)
        let parameters = try HoleParameters(frame: support.frame, center: seed, diameter: 2 * radius,
                                            depth: .throughAll, pattern: .circular(pattern))
        let hole = try await add(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let guide = HolePlacementGuide(parameters: parameters, frame: support.frame)
        let endpoint = try XCTUnwrap(guide.centers.last)
        assertXY(endpoint, pattern.center.x + (seed.x - pattern.center.x) * cos(requested), seed.y + (seed.x - pattern.center.x) * sin(requested), accuracy: 1e-10)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, volume, accuracy: 1e-7)
        let bytes = try JSONEncoder().encode(history.current.package.manifest)
        let decoded = try JSONDecoder().decode(PartManifest.self, from: bytes)
        guard case .hole(let savedHole) = decoded.features.last?.parameters,
              case .circular(let holePattern) = savedHole.pattern else { return XCTFail("Expected a circular Hole.") }
        XCTAssertEqual(holePattern.sweep.bitPattern, requested.bitPattern)
        let replayed = try await history.prepareOpen(PartPackage(manifest: decoded))
        XCTAssertEqual(replayed.states[hole.id], .valid)
        XCTAssertEqual(try firstBody(in: replayed).scene.properties.volume, volume, accuracy: 1e-7)
    }

    @MainActor func testCloselySpacedCircularThroughHolesKeepTheStockAndBothCuts() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let seed = Point2(30, 20)
        let entrances: [(HoleParameters.Entrance, Double, Double)] = [(.standard, 2, 0), (.counterbore(diameter: 8, depth: 2), 4, 2)]
        for (orbitRadius, angle) in [(15.0, 1e-5), (1.0, 1e-6), (0.1, 1e-5)] {
            let separation = 2 * orbitRadius * sin(angle / 2)
            func unionArea(radius: Double) -> Double {
                let overlap = 2 * radius * radius * acos(separation / (2 * radius))
                    - separation / 2 * sqrt(4 * radius * radius - separation * separation)
                return 2 * .pi * radius * radius - overlap
            }
            for (entrance, mouthRadius, seatDepth) in entrances {
                let removed = (10 - seatDepth) * unionArea(radius: 2) + seatDepth * unionArea(radius: mouthRadius)
                for sweep in [angle, -angle] {
                    let pattern = try CircularCutPattern(count: 2, center: seed + Point2(orbitRadius, 0), sweep: sweep)
                    let parameters = try HoleParameters(frame: top.frame, center: seed, diameter: 4, depth: .throughAll,
                                                        entrance: entrance, pattern: .circular(pattern))
                    let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
                    XCTAssertEqual(drilled.id, stock.id)
                    XCTAssertEqual(history.current.states[hole.id], .valid)
                    XCTAssertEqual(drilled.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-7,
                                   "\(entrance), radius \(orbitRadius), sweep \(sweep)")
                    history.undo()
                }
            }
        }
    }

    @MainActor func testHoleEntrancesRemoveExactVolumesAndRetainTheBlindFloor() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let center = Point2(23, 17)
        let variants: [(HoleParameters.Entrance, Double)] = [(.standard, 20), (.counterbore(diameter: 8, depth: 2), 44),
            (.countersink(diameter: 8, angle: .pi / 2), 20 + 56.0 / 3 - 8)
        ]
        for (entrance, volumeOverPi) in variants {
            let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: .blind(5), entrance: entrance)
            let (result, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
            XCTAssertEqual(result.id, stock.id)
            XCTAssertEqual(result.scene.properties.volume, 2400 * 12 - .pi * volumeOverPi, accuracy: 0.001)
            _ = try result.holeRim(center: center, height: 7)
            let floor = try await result.topFace(at: 7, geometry: geometry)
            let (floorArea, _) = try await geometry.measure(result.scene.solid, key: floor.key, kind: .area)
            XCTAssertEqual(floorArea, 4 * .pi, accuracy: 1e-6)
            if case .counterbore = entrance {
                let seat = try await result.topFace(at: 10, geometry: geometry)
                let (seatArea, _) = try await geometry.measure(result.scene.solid, key: seat.key, kind: .area)
                XCTAssertEqual(seatArea, 12 * .pi, accuracy: 1e-6)
            }
            history.undo()
        }
        let outside = try HoleParameters(frame: top.frame, center: Point2(-20, 17), diameter: 4, depth: .blind(5))
        do {
            try await append(Feature(.hole(outside), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
            XCTFail("A hole outside the part should fail.")
        } catch { XCTAssertEqual(history.current.bodies.first?.version, stock.version) }
    }

    @MainActor func testCountersinkMinimumDimensionsAcceptRoundoffAndCutValidStock() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let center = Point2(30, 20), rightAngle = Double.pi / 2
        func parameters(_ diameter: Double, _ depth: HoleParameters.Depth, angle: Double = .pi / 2) throws -> HoleParameters {
            try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: depth,
                               entrance: .countersink(diameter: diameter, angle: angle))
        }
        XCTAssertThrowsError(try parameters(8, .blind(2.0009999))) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.blindDepth])
        }
        XCTAssertThrowsError(try parameters(4.0019999, .throughAll)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceDiameter])
        }
        XCTAssertThrowsError(try parameters(4.002, .throughAll, angle: rightAngle + 1e-4)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.entranceAngle, .entranceDiameter])
        }
        let blind = try parameters(8, .blind(2.001)), shallow = try parameters(4.002, .throughAll)
        XCTAssertEqual(shallow.seat?.depth, 0.001)
        let shallowRadius = 4.002 / 2
        let extraShallowSeat = 0.001 * ((shallowRadius * shallowRadius + 2 * shallowRadius + 4) / 3 - 4)
        for (holeParameters, removedOverPi) in [(blind, 56.0 / 3 + 0.004), (shallow, 40 + extraShallowSeat)] {
            XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: JSONEncoder().encode(holeParameters)), holeParameters)
            let (result, hole) = try await addBody(.hole(holeParameters), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
            assertSolid(result.scene.properties, volume: 24_000 - .pi * removedOverPi, volumeAccuracy: 1e-8)
            if case .blind = holeParameters.depth {
                let floor = try await result.topFace(at: 10 - 2.001, geometry: geometry)
                let (area, position) = try await geometry.measure(result.scene.solid, key: floor.key, kind: .area)
                XCTAssertEqual(area, 4 * .pi, accuracy: 1e-8)
                XCTAssertEqual(position.z, 10 - 2.001, accuracy: 1e-8)
            }
            history.undo()
        }
    }

    @MainActor func testTargetedSweepsReportMissingAndConsumedStockBeforeAnOpenProfile() async throws {
        enum CutKind: CaseIterable { case fixed, throughAll, revolve }
        for kind in CutKind.allCases {
            let (history, stock, extrusion) = try await makeStockHistory(thickness: 10)
            let earlier = try await add(.transform(.init(translation: SIMD3(2, 0, 0))), inputs: [.target(stock.version)],
                                  name: "Move Stock", enabled: false, to: history)
            var draft = SketchDraft()
            let datum: DatumPlane
            let cutParameters: Feature.Parameters
            if kind == .revolve {
                datum = .xz
                try draft.rectangle(Point2(34, 1), Point2(38, 6))
                let axis = SketchEntity(.line(Point2(30, 0), Point2(30, 8)), construction: true)
                draft.entities.append(axis)
                cutParameters = .revolve(.init(angle: .pi / 2, mode: .cut, axisEntityId: axis.id))
            } else {
                datum = .xy
                try draft.rectangle(Point2(12, 12), Point2(22, 22))
                cutParameters = .extrude(.init(distance: 4, mode: .cut, extent: kind == .throughAll ? .throughAll : .distance))
            }
            let frame = SketchFrame(datum)
            let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(datum)], to: history)
            let cut = try await add(cutParameters, inputs: [.profile(profile.id), .target(stock.version)], to: history)
            XCTAssertEqual(history.current.states[cut.id], .valid, "\(kind)")
            draft.delete(try XCTUnwrap(draft.entities.first?.id))
            let rejectedProfile = try await prepareFeatureEdit(profile.id, in: history) { $0.parameters = .sketch(.init(frame: frame, draft: draft)) }
            XCTAssertEqual(rejectedProfile.downstreamProblems.map(\.id), [cut.id])
            let openProfile = FeatureState.failed("Close the open endpoints of the sketch profile.")
            XCTAssertEqual(rejectedProfile.result.states[cut.id], openProfile)
            XCTAssertEqual(rejectedProfile.result.active[stock.id], stock.version)
            try history.commit(rejectedProfile)
            let consumed = try await prepareFeatureEdit(earlier.id, in: history) { $0.enabled = true }
            XCTAssertEqual(consumed.result.states[earlier.id], .valid)
            XCTAssertEqual(consumed.result.active[stock.id], BodyVersion(stock.id, earlier.id))
            XCTAssertEqual(consumed.downstreamProblems.map(\.id), [cut.id])
            XCTAssertEqual(consumed.result.states[cut.id], .blocked("Move Stock already consumed the target body version."), "\(kind)")
            let unavailable = try await prepareFeatureEdit(extrusion.id, in: history, deletingOrSuppressing: extrusion.id) { $0.enabled = false }
            let missingTarget = FeatureState.blocked("The target body version is unavailable.")
            XCTAssertEqual(unavailable.result.states[cut.id], missingTarget, "\(kind)")
            XCTAssertEqual(unavailable.result.states[profile.id], .valid)
            XCTAssertEqual(unavailable.downstreamProblems.map(\.id), [earlier.id, cut.id])
            XCTAssertEqual(unavailable.downstreamProblems.map(\.state), [.suppressed, missingTarget])
            try history.commit(unavailable)
            let stored = try JSONEncoder().encode(history.current.package.manifest)
            let restored = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: stored)))
            XCTAssertEqual(restored.states[cut.id], missingTarget)
            XCTAssertEqual(restored.package.manifest.features.last?.inputs, cut.inputs)
            history.undo()
            XCTAssertEqual(history.current.states[cut.id], openProfile)
            XCTAssertEqual(history.current.active[stock.id], stock.version)
        }
    }

    @MainActor func testExtrudeCapKeepsDownstreamHoleAfterAddingAndRemovingInnerLoops() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        let frame = SketchFrame(.xy)
        var draft = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let firstOpening = try draft.positionedCircle(center: Point2(10, 10), radius: 2)
        let profile = try await add(.sketch(.init(frame: frame, draft: draft)), inputs: [.datum(.xy)], to: history)
        let extrusion = try await add(Feature.extrude(profile.id, distance: 12), to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let bore = try HoleParameters(frame: top.frame, center: Point2(45, 30), diameter: 2, depth: .blind(2))
        let hole = try await add(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        XCTAssertEqual(history.current.states[hole.id], .valid)
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Stock and Bore.maccad")
        var olderPackage = history.current.package
        let output = try XCTUnwrap(olderPackage.manifest.features[1].outputs.first)
        olderPackage.manifest.features[1].outputs = [FeatureOutput(output.bodyId, output.disposition, output.provenanceKey)]
        try await NativePackage.save(olderPackage, to: file)
        history.open(try await evaluator.evaluate(NativePackage.open(file)))
        XCTAssertEqual(history.current.states[hole.id], .valid)
        _ = try draft.positionedCircle(center: Point2(25, 15), radius: 3)
        let added = try await prepareEdit(history, editing: profile.id) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft)) }
        XCTAssertTrue(added.downstreamProblems.isEmpty, added.downstreamProblems.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(added.result.states[hole.id], .valid)
        try history.commit(added)
        var body = try firstBody(in: history)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.scene.properties.volume, 28_800 - 158 * .pi, accuracy: 1e-5)
        draft.delete(firstOpening)
        try await edit(history, editing: profile.id, checkDownstream: true) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: draft)) }
        XCTAssertEqual(history.current.states[hole.id], .valid)
        body = try firstBody(in: history)
        XCTAssertEqual(body.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, hole.inputs)
        try await NativePackage.save(history.current.package, to: file)
        let replay = try await evaluator.evaluate(NativePackage.open(file))
        XCTAssertEqual(replay.states[hole.id], .valid)
        XCTAssertEqual(replay.active[body.id], body.version)
        let replayed = try firstBody(in: replay)
        XCTAssertEqual(replayed.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)
        var newOutline = try SketchDraft.rectangle(.zero, Point2(60, 40))
        let differentBody = try await prepareEdit(history, editing: profile.id) { $0.manifest.features[0].parameters = .sketch(.init(frame: frame, draft: newOutline)) }
        XCTAssertEqual(differentBody.downstreamProblems.map(\.id), [hole.id])
        XCTAssertNil(differentBody.result.active[stock.id])
    }

    @MainActor func testProjectedFaceFrameBeyondGeometryEnvelopePreservesNativeSketchAndHole() async throws {
        let evaluator = PartEvaluator(geometry: geometry), history = PartHistory(evaluator: evaluator)
        let (stock, _) = try await makeStock(in: history, thickness: 8)
        let angle = Double.pi / 6
        let (moved, move) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, angle), translation: SIMD3(90_000, 90_000, 0))),
                           inputs: [.target(stock.version)], to: history)
        let outward = SIMD3(cos(angle), sin(angle), 0)
        let side = try await moved.planarFaceFrame(geometry: geometry) { simd_dot($0.normal, outward) > 0.999999 }
        XCTAssertGreaterThan(side.frame.origin.x, 100_000)
        XCTAssertLessThan(moved.scene.properties.maximum.x, 100_000)
        let across = SIMD3(-sin(angle), cos(angle), 0)
        let facePoint = SIMD3<Double>(90_000, 90_000, 4) + outward * 60 + across * 20, local = facePoint - side.frame.origin
        let center = Point2(simd_dot(local, side.frame.xDirection), simd_dot(local, side.frame.yDirection))
        let support = FeatureInput.face(moved.version, side.key)
        let draft = try SketchDraft.circle(center: center, radius: 1, positioned: true)
        let sketch = try await add(.sketch(.init(frame: side.frame, draft: draft)), inputs: [support], to: history)
        let parameters = try HoleParameters(frame: side.frame, center: center, diameter: 2, depth: .blind(2))
        let hole = try await add(.hole(parameters), inputs: [.target(moved.version), support], to: history)
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Near World Limit.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let restored = try await evaluator.evaluate(NativePackage.open(file))
        XCTAssertEqual(restored.states[sketch.id], .valid)
        XCTAssertEqual(restored.sketches[sketch.id]?.frame.origin, side.frame.origin)
        XCTAssertEqual(restored.states[hole.id], .valid)
        let body = try firstBody(in: restored)
        XCTAssertEqual(body.scene.properties.volume, 19_200 - 2 * .pi, accuracy: 1e-5)
    }

    @MainActor func testFarPlanarFaceSketchAndPatternsUseLocalCoordinatesBeyondTheWorldLimit() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let angle = Double.pi / 4, translation = SIMD3<Double>(90_000, 90_000, 0)
        let along = SIMD3(cos(angle), sin(angle), 0), across = SIMD3(-sin(angle), cos(angle), 0)
        let (moved, move) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, angle), translation: translation)),
                           inputs: [.target(stock.version)], to: history)
        let side = try await moved.planarFaceFrame(geometry: geometry) { simd_dot($0.normal, across) > 0.999999 }
        func local(_ world: SIMD3<Double>, in frame: SketchFrame) -> Point2 {
            let delta = world - frame.origin
            return Point2(simd_dot(delta, frame.xDirection), simd_dot(delta, frame.yDirection))
        }
        let sideCenter = local(translation + 30 * along + 40 * across + SIMD3(0, 0, 4), in: side.frame)
        XCTAssertGreaterThan(sideCenter.x, SketchCoordinateSpace.worldLimit)
        let outline = try XCTUnwrap(SketchSupportOutline(mesh: moved.scene.mesh, face: side.key, frame: side.frame))
        XCTAssertEqual(outline.segments.count, 4, "The triangulation diagonal is interior to the face.")
        XCTAssertLessThan(simd_distance((outline.minimum + outline.maximum) / 2, sideCenter), 1e-8)
        XCTAssertEqual(outline.maximum.x - outline.minimum.x, 60, accuracy: 1e-8)
        XCTAssertEqual(outline.maximum.y - outline.minimum.y, 8, accuracy: 1e-8)
        var datum = SketchDraft()
        XCTAssertThrowsError(try datum.positionedCircle(center: sideCenter, radius: 1))
        var face = SketchDraft(coordinateSpace: .planarFace)
        let circle = try face.positionedCircle(center: sideCenter, radius: 1)
        let sketch = try await add(.sketch(.init(frame: side.frame, draft: face)), inputs: [.face(moved.version, side.key)], to: history)
        let solved = try XCTUnwrap(history.current.sketches[sketch.id]?.solution)
        XCTAssertEqual(solved.sketch.coordinateSpace, .planarFace)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(solved.sketch.point(SketchRef(circle, .center))), sideCenter), 1e-8)
        let sidePattern = try CircularCutPattern(count: 2, center: sideCenter - Point2(5, 0), sweep: .pi)
        XCTAssertThrowsError(try sidePattern.validateCenter(in: .datum)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.patternCenterX])
        }
        let (pockets, cut) = try await addBody(.extrude(.init(distance: 2, direction: .reverse, mode: .cut, pattern: .circular(sidePattern))),
                          inputs: [.profile(sketch.id), .target(moved.version)], to: history)
        XCTAssertEqual(pockets.id, stock.id)
        XCTAssertEqual(pockets.scene.properties.volume, 19_200 - 4 * .pi, accuracy: 0.0001)
        let perforated = try await pockets.planarFaceFrame(geometry: geometry) {
            simd_dot($0.normal, across) > 0.999999 && simd_dot($0.origin - translation, across) > 39.9
        }
        let trimmedOutline = try XCTUnwrap(SketchSupportOutline(mesh: pockets.scene.mesh, face: perforated.key, frame: side.frame))
        for center in [sideCenter, sideCenter - Point2(10, 0)] {
            XCTAssertTrue(trimmedOutline.segments.contains { segment in
                abs(simd_distance(segment.start, center) - 1) < 1e-8 && abs(simd_distance(segment.end, center) - 1) < 1e-8
            }, "The aperture has its own visible contour.")
        }
        // A frame reattached from the opposite world corner retains its tangential origin.
        let oldFrame = try SketchFrame.planar(origin: SIMD3(-90_000, -90_000, 0), normal: along, preserving: nil)
        let top = try await pockets.topFace(at: 8, geometry: geometry)
        let repaired = try oldFrame.reattached(to: top.frame)
        let topCenter = local(translation + 30 * along + 20 * across + SIMD3(0, 0, 8), in: repaired)
        XCTAssertGreaterThan(abs(topCenter.y), 200_000)
        let topPattern = try CircularCutPattern(count: 2, center: topCenter - Point2(5, 0), sweep: .pi)
        let drilled = try HoleParameters(frame: repaired, center: topCenter, diameter: 2, depth: .blind(2), pattern: .circular(topPattern))
        let (finished, hole) = try await addBody(.hole(drilled), inputs: [.target(pockets.version), .face(pockets.version, top.key)], to: history)
        XCTAssertEqual(finished.version, BodyVersion(stock.id, hole.id))
        XCTAssertEqual(finished.scene.properties.volume, 19_200 - 8 * .pi, accuracy: 0.0001)
        XCTAssertLessThan(simd_distance(finished.scene.properties.minimum, moved.scene.properties.minimum), 1e-6)
        XCTAssertLessThan(simd_distance(finished.scene.properties.maximum, moved.scene.properties.maximum), 1e-6)
        let reopened = try await roundTrip(history, named: "Far Face Patterns.maccad")
        assertValid(reopened, sketch.id, cut.id, hole.id)
        XCTAssertEqual(reopened.package.manifest.features, history.current.package.manifest.features)
        XCTAssertEqual(reopened.bodies.first?.version, finished.version)
        XCTAssertEqual(try firstBody(in: reopened).scene.properties.volume, 19_200 - 8 * .pi, accuracy: 0.0001)
        let outward = try XCTUnwrap(reopened.holeOutwardNormals[hole.id])
        XCTAssertEqual(outward.z, 1, accuracy: 1e-8, "Blueprint callouts use the actual opening side after replay.")
    }

    @MainActor func testHoleFromFaceListStartsAtFaceCentroidAndKeepsViewportPlacement() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let bottom = try await stock.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-5 }
        let document = try await saveAndOpenDocument(history, named: "Hole Placement.maccad", assertNoError: false)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: bottom.key))
        await document.beginCommandAndWait(.hole)
        let defaultCommand = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let centered) = try defaultCommand.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole from the face list.")
        }
        XCTAssertLessThan(simd_distance(centered.frame.world(centered.center), SIMD3(30, 20, 0)), 1e-8)
        await document.applyAndWait()
        let drilled = try firstBody(in: document.part)
        XCTAssertEqual(drilled.scene.properties.volume, stock.scene.properties.volume - 31.25 * .pi, accuracy: 1e-6)
        document.undo()
        let click = SIMD3<Double>(12, 18, 0)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: bottom.key, location: click))
        await document.beginCommandAndWait(.hole)
        let pickedCommand = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let clicked) = try pickedCommand.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole from the viewport pick.")
        }
        XCTAssertLessThan(simd_distance(clicked.frame.world(clicked.center), click), 1e-8)
        document.cancelEditing()
    }

    @MainActor func testHoleStartsOnExactThinAnnularFaceFromListAndViewport() async throws {
        let history = makeHistory(), bound = SketchEntity(.circle(center: .zero, radius: 30))
        let opening = SketchEntity(.circle(center: .zero, radius: 29.99))
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: [bound, opening]))),
                             inputs: [.datum(.xy)], to: history)
        try await append(Feature.extrude(sketch.id, distance: 10), to: history)
        let stock = try firstBody(in: history)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let document = try await saveAndOpenDocument(history, named: "Thin Annular Stock.maccad", assertNoError: false)
        // The display mesh's largest triangle centroid lies inside the exact hole.
        // Also exercise an approximate viewport hit inside the analytic rim.
        let tessellatedHit = SIMD3<Double>(29.95, 0, 10)
        let missesMaterial = try await geometry.contains(tessellatedHit, onPlanarFace: top.key, of: stock.scene.solid)
        XCTAssertFalse(missesMaterial)
        for hit in [nil, tessellatedHit] {
            document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: hit))
            await document.beginCommandAndWait(.hole)
            let draft = try XCTUnwrap(document.command, document.error ?? "Expected a Hole on the selected face.")
            guard case .hole(let centered) = try draft.feature(unit: document.unit).parameters else { return XCTFail("Expected a Hole draft.") }
            let point = centered.frame.world(centered.center)
            let liesOnFace = try await geometry.contains(point, onPlanarFace: top.key, of: stock.scene.solid)
            XCTAssertTrue(liesOnFace)
            XCTAssertEqual(hypot(point.x, point.y), 29.99, accuracy: 1e-8)
            if hit != nil { XCTAssertEqual(point.y, 0, accuracy: 1e-8) }
            func place(at approximateHit: SIMD3<Double>) async throws {
                document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: approximateHit))
                try await waitUntil { !document.isPlacingHolePoint }
            }
            try await place(at: SIMD3(0, 29.95, 10))
            let relocated = try XCTUnwrap(document.command?.hole)
            XCTAssertEqual(try relocated.dimensionValue(.centerX, unit: document.unit), 0, accuracy: 1e-8)
            XCTAssertEqual(try relocated.dimensionValue(.centerY, unit: document.unit), 29.99, accuracy: 1e-8)
            document.changeCommand { $0.patternKind = .rectangular; $0.patternRows = "2" }
            document.toggleHolePatternPick(.columnStep)
            try await place(at: SIMD3(-29.95, 0, 10))
            document.toggleHolePatternPick(.rowStep)
            try await place(at: SIMD3(0, -29.95, 10))
            guard case .rectangular(let grid) = try document.command?.repetitionPattern(unit: document.unit) else {
                return XCTFail("Expected a rectangular hole pattern.")
            }
            XCTAssertEqual(grid.columnSpacing, -29.99, accuracy: 1e-8)
            XCTAssertEqual(grid.rowSpacing, -59.98, accuracy: 1e-8)
            document.changeCommand { $0.patternKind = .circular }
            document.toggleHolePatternPick(.center)
            try await place(at: tessellatedHit)
            guard case .circular(let circle) = try document.command?.repetitionPattern(unit: document.unit) else {
                return XCTFail("Expected a circular hole pattern.")
            }
            assertXY(circle.center, 29.99, 0, accuracy: 1e-8)
            XCTAssertEqual(document.command?.hole, relocated, "Pattern picks must keep the authored seed.")
            await document.applyCommand { $0.patternKind = .none }
            XCTAssertEqual(document.part.states[draft.id], .valid)
            XCTAssertLessThan(try firstBody(in: document.part).scene.properties.volume, stock.scene.properties.volume)
            document.undo()
        }
    }

    @MainActor func testSupersededHolePointCannotChangeTheDraftOrPreview() async throws {
        let entered = expectation(description: "Initial Hole point lookup entered OCCT")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let hold = OSAllocatedUnfairLock(initialState: false)
        let service = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
                                      didRelease: nil, willRun: {
            let armed = hold.withLock { value in
                defer { value = false }
                return value
            }
            if armed { entered.fulfill(); _ = release.wait(timeout: .now() + 10) }
        })
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await stock.topFace(at: 8, geometry: service)
        let side = try await stock.planarFaceFrame(geometry: service) { $0.normal.x < -0.9 }
        let document = try await saveAndOpenDocument(history, named: "Hole Pick Queries.maccad", geometry: service, assertNoError: false)
        func click(_ x: Double, _ y: Double) {
            document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(x, y, 8)))
        }
        click(20, 20)
        await document.beginCommandAndWait(.hole)
        document.changeCommand { $0.patternKind = .circular }
        let before = try XCTUnwrap(document.command)
        document.toggleHolePatternPick(.center)
        hold.withLock { $0 = true }
        click(25, 30)
        await fulfillment(of: [entered], timeout: 4)
        XCTAssertTrue(document.isPlacingHolePoint)
        document.previewCommand()
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.isWorking)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: side.key, location: SIMD3(0, 20, 4)))
        XCTAssertFalse(document.isPlacingHolePoint)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        XCTAssertEqual(document.holePatternPick, .center)
        XCTAssertEqual(document.command, before)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertFalse(document.isPlacingHolePoint)
        XCTAssertEqual(document.command, before)
        click(31, 16)
        click(42, 22)
        release.signal()
        try await waitUntil { !document.isPlacingHolePoint }
        let positioned = try XCTUnwrap(document.command)
        guard case .hole(let hole) = try positioned.feature(unit: document.unit).parameters else {
            return XCTFail("Expected the final Hole draft.")
        }
        XCTAssertLessThan(simd_distance(hole.center, Point2(42, 22)), 1e-8)
        XCTAssertEqual(positioned.circularCenterX, before.circularCenterX)
        XCTAssertEqual(positioned.circularCenterY, before.circularCenterY)
        XCTAssertNil(document.error)
        XCTAssertFalse(document.dirty)
    }

    @MainActor func testHoleViewportPickNearShiftedFaceEdgePreservesTrimmedCenter() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let (shifted, move) = try await addBody(.transform(.init(translation: SIMD3(0.00045, 0, 0))), inputs: [.target(stock.version)], to: history)
        let top = try await shifted.topFace(at: 8, geometry: geometry)
        let click = SIMD3<Double>(0.00048, 20, 8)
        let inside = try await geometry.contains(click, onPlanarFace: top.key, of: shifted.scene.solid)
        let roundedOutside = try await geometry.contains(SIMD3(0, 20, 8), onPlanarFace: top.key, of: shifted.scene.solid)
        XCTAssertTrue(inside)
        XCTAssertFalse(roundedOutside)
        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Shifted Hole Placement.maccad")
        try await NativePackage.save(package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        document.selectCurrent(.init(kind: .face, version: shifted.version, key: top.key, location: click))
        await document.beginCommandAndWait(.hole)
        let command = try XCTUnwrap(document.command, document.error ?? ""), draft = try XCTUnwrap(command.hole)
        XCTAssertEqual(try Dimensions.length(draft.centerX, unit: .m), 0)
        XCTAssertEqual(try draft.dimensionValue(.centerX, unit: .m), click.x, accuracy: 1e-10)
        await document.applyAndWait()
        XCTAssertEqual(document.part.states[command.id], .valid)
        XCTAssertEqual(document.part.bodies.first?.id, shifted.id)
    }

    @MainActor func testHolePlacementRanksOnlyItsEntryFaceBesideARaisedStep() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 5)
        let stepProfile = try Feature.rectSketch(Point2(20, 0), Point2(40, 30), offset: 4)
        let step = Feature.extrude(stepProfile.id, distance: 11, mode: .join, extraInputs: [.target(stock.version)])
        try await append([stepProfile, step], to: history)
        let stepped = try firstBody(in: history)
        let seat = try await stepped.topFace(at: 5, geometry: geometry)
        let raised = try await stepped.topFace(at: 15, geometry: geometry)
        let document = try await openDocument(copyOf: history.current.package, assertNoError: false)
        let original = document.part.package.manifest
        document.selectCurrent(.init(kind: .face, version: stepped.version, key: seat.key))
        await document.beginCommandAndWait(.hole)
        let entry = try XCTUnwrap(document.viewportHolePlacementFace)
        XCTAssertEqual(entry.version, stepped.version)
        XCTAssertEqual(entry.key, seat.key)

        let size = CGSize(width: 640, height: 480)
        var camera = Camera()
        camera.angles = Camera.Orientation.top.angles
        camera.fit(minimum: stepped.scene.properties.minimum, maximum: stepped.scene.properties.maximum)
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let boundary = try XCTUnwrap(camera.screenPoint(SIMD3(20, 15, 5), matrix: matrix, size: size))
        var cursor = SIMD2(Float(boundary.x - 0.5), Float(size.height - boundary.y))
        func pick(allowedFaces: Set<String>? = nil) -> SceneDocument.Pick? {
            guard case .solid(let hit)? = ViewportPick.findSelection(
                point: cursor, size: size, camera: camera, bodies: document.visibleGeometry,
                kind: .face, target: entry.version, planarFacesOnly: true, allowedFaceKeys: allowedFaces
            ) else { return nil }
            return hit
        }
        XCTAssertEqual(pick()?.key, raised.key, "The neighboring face wins the unrestricted one-point depth tie.")
        let picked = try XCTUnwrap(pick(allowedFaces: [entry.key]))
        let location = try XCTUnwrap(picked.location)
        XCTAssertEqual(picked.key, seat.key)
        XCTAssertEqual(location.z, 5, accuracy: 1e-7)
        XCTAssertLessThan(location.x, 20)
        document.selectCurrent(picked)
        try await waitUntil { !document.isPlacingHolePoint }
        let positioned = try XCTUnwrap(document.command)
        guard case .hole(let parameters) = try positioned.feature(unit: document.unit).parameters else {
            return XCTFail("Expected the positioned Hole draft.")
        }
        assertDistance(parameters.frame.world(parameters.center), location, accuracy: 1e-7)
        XCTAssertNil(document.inputIssue)
        XCTAssertEqual(document.part.package.manifest, original)

        camera.angles = SIMD2(0, .pi / 6)
        let angled = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let covered = try XCTUnwrap(camera.screenPoint(SIMD3(15, 15, 5), matrix: angled, size: size))
        cursor = SIMD2(Float(covered.x), Float(size.height - covered.y))
        XCTAssertNil(pick(allowedFaces: [entry.key]), "The raised step must still obscure the seat in an oblique view.")
    }

    @MainActor func testSketchGridAngleKeepsSignedSpacingAndParallelCopiesThroughZero() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "pitch", kind: .length, formula: .init("12 mm", unit: .mm)),
                                 .init(name: "grid_turn", kind: .angle, formula: .init("90 deg", unit: .mm))], in: history)
        var source = SketchDraft()
        let edges = try source.rectangle(Point2(20, 20), Point2(24, 22), dimensioned: true)
        let profile = try await add(Feature.sketch(source), to: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.editFeature(profile.id)
        doc.selectAllSketchCurves()
        let command = try XCTUnwrap(CommandSearch.Command.search("grid angle", in: doc).defaultCommand)
        XCTAssertEqual(command, .sketchPattern)
        command.run(in: doc)
        let id = try XCTUnwrap(doc.sketchPattern?.linkID)
        doc.setSketchPatternField(.columnSpacing, text: "2 - pitch")
        doc.setSketchPatternField(.rowSpacing, text: "6")
        func checkPreview(_ angle: String, delta: Point2) async throws -> CADID {
            doc.setSketchPatternField(.gridAngle, text: angle)
            doc.previewSketchPattern()
            await doc.waitUntilIdle()
            XCTAssertTrue(doc.canApplySketchPattern, doc.error ?? "")
            let draft = try XCTUnwrap(doc.sketchPattern?.preview?.session.draft)
            let grid = try XCTUnwrap(draft.rectangularPatterns.first)
            XCTAssertEqual(grid.id, id)
            let edge = try XCTUnwrap(grid.outputID(sourceID: edges[0], row: 1, column: 1))
            assertDistance(try XCTUnwrap(draft.point(SketchRef(edge, .start))), Point2(20, 20) + delta)
            assertDistance(try XCTUnwrap(draft.point(SketchRef(edge, .end))), Point2(24, 20) + delta)
            return edge
        }
        let copy = try await checkPreview("grid_turn", delta: Point2(-6, -10))
        doc.applySketchPattern()
        await doc.finishSketchAndWait()
        doc.setUnits(.inch)
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.unit, .inch)
        doc.editFeature(profile.id)
        doc.editSketchPattern(id)
        XCTAssertEqual(doc.sketchPattern?.fields[.gridAngle], "grid_turn")
        let zero = try await checkPreview("grid_turn - 90 deg", delta: Point2(-10, 6))
        XCTAssertEqual(zero, copy)
        doc.applySketchPattern()
        XCTAssertNotNil(doc.sketch?.dimensionFormulas[.pattern(id, .gridAngle)])
        XCTAssertEqual(doc.sketch?.dimensionFormulas[.pattern(id, .columnSpacing)]?.lengthUnit, .mm)
        doc.editSketchPattern(id)
        let reverse = try await checkPreview("-grid_turn", delta: Point2(6, 10))
        XCTAssertEqual(reverse, copy)
        doc.applySketchPattern()
        await doc.finishSketchAndWait()
        let grid = try XCTUnwrap(doc.part.sketches[profile.id]?.solution.sketch.rectangularPatterns.first)
        XCTAssertEqual(grid.angle, -.pi / 2, accuracy: 1e-12)
        XCTAssertEqual(grid.columnSpacing, -10)
        XCTAssertEqual(grid.rowSpacing, 6)
    }

    @MainActor func testSketchPatternLayoutPicksTheSolvedCenterAndCommitsTheShownPattern() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let pivot = Point2(30, 20)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(45, 20), radius: 2)
        try draft.positionedCircle(center: pivot, radius: 1)
        draft.entities[1].construction = true
        let sketch = try await add(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(stock.version, top.key)], to: history)
        let document = SceneDocument(geometry: service, recoveryRoot: try TestScratch.directory)
        await document.openCopy(history.current.package).value
        document.selectFeature(sketch.id)
        document.beginCommand(.cut)
        document.changeCommand {
            $0.extent = .throughAll
            $0.patternKind = .circular
            $0.circularCount = "(6 + 2) / 2"
        }
        document.setUsesStartOffset(true)
        document.changeCommand { $0.startOffset = "5" }
        let startFrame = top.frame.offsetAlongNormal(by: 5)
        document.orient(.isometric, animated: false)
        let size = CGSize(width: 800, height: 600), pane = CGRect(origin: .zero, size: size), camera = document.camera
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let exact = try XCTUnwrap(camera.screenPoint(startFrame.world(pivot), matrix: matrix, size: size))
        let cursor = CGPoint(x: exact.x + 3, y: exact.y - 2)
        document.togglePatternCenterPicking()
        XCTAssertEqual(document.patternCenterPickPrompt, "Click the start plane to place the center.")
        let oldGeneration = document.viewportGeneration
        document.cancelCommand()
        XCTAssertNotNil(document.command)
        XCTAssertFalse(document.isPickingPatternCenter)
        document.togglePatternCenterPicking()
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil, generation: oldGeneration)
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "180" }
        document.changeCommand(livePreview: true) { $0.circularSweep = "360" }
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.isWorking, "Scrubbing should keep the canvas ready to accept the center.")
        XCTAssertNil(document.preview)
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                   generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingPatternCenter)
        let layout = try XCTUnwrap(document.viewportSketchPatternLayout)
        XCTAssertEqual(layout.frame, startFrame)
        guard case .circular(let pattern) = layout.pattern else { return XCTFail("Expected a circular pattern.") }
        let solved = try XCTUnwrap(document.part.sketches[sketch.id]?.solution.sketch)
        let center = try XCTUnwrap(solved.point(SketchRef(draft.entities[1].id, .center)))
        XCTAssertEqual(pattern.center, center)
        let outlines = layout.outlines(in: .init(camera: camera, size: size, aspect: Float(size.width / size.height),
                                                comparesBlueprint: false))
        XCTAssertEqual(outlines.count, 5) // Four cuts and a center marker. The construction circle is omitted.
        let rotatedStart = try XCTUnwrap(outlines[1].spans.first?.first)
        XCTAssertLessThan(simd_distance(rotatedStart, startFrame.world(Point2(30, 37))), 1e-8)
        document.previewCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the cuts shown in the layout.")
        XCTAssertNil(document.viewportSketchPatternLayout)
        document.togglePatternCenterPicking()
        XCTAssertNil(document.preview)
        document.cancelCommand()
        for _ in 0..<300 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Cancel should resume the prior cut preview.")
        document.applyPreview()
        let cut = try XCTUnwrap(document.part.package.manifest.features.last)
        guard case .extrude(let params) = cut.parameters else { return XCTFail("Expected an editable patterned cut.") }
        XCTAssertEqual(params.pattern, layout.pattern)
        XCTAssertEqual(params.startOffset, 5)
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.volume, (2400 - 16 * .pi) * 8, accuracy: 1e-6)
        XCTAssertEqual(body.id, stock.id)
    }

    func testPathStationsKeepTheTravelDirectionWithinAMicronOfAJoint() throws {
        let curves: [Curve] = [
            .line(.zero, Point2(10, 0)),
            .spline(start: .zero, control1: Point2(1, 0), control2: Point2(6, 0), end: Point2(10, 0)),
            .arc(center: .zero, radius: 10, startAngle: 0, sweep: -1)
        ]
        for curve in curves {
            for reverse in [true, false] {
                for distance in [0.0001, 9.9999] {
                    let result = try SketchFrame.pathStation(curve, fromEnd: reverse, distance: distance,
                                                             length: 10, in: SketchFrame(.xy))
                    let x = reverse ? 10 - distance : distance
                    let point: SIMD3<Double> = curve.kind == .arc
                        ? SIMD3(10 * cos(x / 10), -10 * sin(x / 10), 0) : SIMD3(x, 0, 0)
                    let tangent: SIMD3<Double> = curve.kind == .arc
                        ? SIMD3(-sin(x / 10), -cos(x / 10), 0) : SIMD3(1, 0, 0)
                    assertDistance(result.origin, point, accuracy: 1e-8)
                    assertDistance(result.normal, reverse ? -tangent : tangent, accuracy: 1e-8)
                }
            }
        }
    }

    @MainActor func testVariablePathPitchPreviewsAndReopensBothDrivers() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(5, 2), thickness: 3)
        let rail = SketchEntity(.line(.zero, Point2(96, 0)))
        let guide = Feature.sketch(.init(entities: [rail]), name: "Drive path")
        try await append(guide, to: history)
        try await setParameters([.init(name: "first_gap", kind: .length, formula: try .init("20 mm", unit: .mm)),
                                 .init(name: "last_gap", kind: .length, formula: try .init("14 mm", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectBody(stock.id)
        doc.beginCommand(.pathPattern) {
            $0.profile = guide.id
            $0.pathPatternEntity = rail.id
            $0.circularCount = "5"
            $0.omittedPathInstances = [3]
        }
        doc.setFixedPathPitch(true)
        await doc.waitUntilIdle()
        doc.setVariablePathPitch(true)
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.canApplyPreview, doc.error ?? "")
        let initial = try XCTUnwrap(doc.viewportPathPatternGuide)
        XCTAssertEqual(try initial.points().map(\.x), [0, 24, 46, 66, 84])
        XCTAssertEqual(try PathPatternMetrics(initial.parameters, in: initial.sketch).remaining, 12)
        await doc.changeAndApply {
            $0.pathPitch = "first_gap"
            $0.pathEndPitch = "last_gap"
        }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let copies = doc.part.bodies.filter { $0.version.featureId == feature.id }
        XCTAssertEqual(copies.map { $0.scene.properties.minimum.x }.sorted(), [20, 54, 68])
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(inline.map(\.0), [.instances, .pathDistance, .pathEndPitch])
        doc.editFeature(feature.id)
        var edit = try XCTUnwrap(doc.command)
        XCTAssertTrue(edit.usesVariablePathPitch)
        XCTAssertEqual(edit.pathPitch, "first_gap")
        XCTAssertEqual(edit.pathEndPitch, "last_gap")
        XCTAssertEqual(try XCTUnwrap(doc.viewportPathPatternGuide).points().map(\.x), [0, 20, 38, 54, 68])
        XCTAssertEqual(doc.numericInput(.instances, for: edit)?.bounds(at: 5).lowerBound, 3)
        XCTAssertEqual(doc.numericInput(.pathDistance, for: edit)?.bounds(at: 20).upperBound, 34)
        XCTAssertEqual(doc.numericInput(.pathEndPitch, for: edit)?.bounds(at: 14).upperBound, 28)
        edit.variablePathPitch = false
        XCTAssertNil(doc.numericInput(.pathEndPitch, for: edit))
        XCTAssertEqual(try edit.feature(unit: .mm).expressions.map(\.field), [.pathDistance])
        edit.variablePathPitch = true
        edit.fixedPathPitch = false
        XCTAssertTrue(try edit.feature(unit: .mm).expressions.isEmpty)
    }

    @MainActor func testPathPatternCommandAndNativeInsertionKeepTheSelectedCurveAndPlacement() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(5, 2), thickness: 3)
        let rail = SketchEntity(.line(Point2(0, 0), Point2(48, 0)))
        let other = SketchEntity(.line(Point2(0, 5), Point2(0, 45)))
        let extensionRail = SketchEntity(.line(Point2(96, 0), Point2(48, 0)))
        let guide = Feature.sketch(.init(entities: [other, extensionRail, rail]), name: "Drive path")
        try await append(guide, to: history)
        try await setParameters([.init(name: "rollers", kind: .number, formula: try .init("5", unit: .mm)),
                                 .init(name: "roller_pitch", kind: .length, formula: try .init("20 mm", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectBody(stock.id)
        XCTAssertTrue(doc.canBegin(.pathPattern))
        doc.beginCommand(.pathPattern)
        doc.setCommandProfile(guide.id)
        await doc.previewCommand {
            $0.pathPatternEntity = rail.id
            $0.circularCount = "rollers"
            $0.omittedPathInstances = [3]
        }
        XCTAssertTrue(doc.canApplyPreview)
        let markers = try XCTUnwrap(doc.viewportPathPatternGuide)
        XCTAssertEqual(try markers.points().map(\.x), [0, 12, 24, 36, 48])
        XCTAssertEqual(markers.parameters.omittedInstances, [3])
        await doc.changeAndWait { $0.circularCount = "1" }
        XCTAssertFalse(doc.canApplyPreview)
        await doc.changeAndApply { $0.circularCount = "rollers" }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let expected = [12.0, 36, 48]
        XCTAssertEqual(doc.part.bodies.filter { $0.version.featureId == feature.id }.map { $0.scene.properties.minimum.x }.sorted(), expected)
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.pathPatternEntity, rail.id)
        XCTAssertEqual(doc.command?.circularCount, "rollers")
        XCTAssertEqual(doc.command?.omittedPathInstances, [3])
        doc.setConnectedPathPattern(true)
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.command?.pathPatternContinuation, [extensionRail.id])
        let expanded = try XCTUnwrap(doc.viewportPathPatternGuide)
        XCTAssertEqual(try expanded.points().map(\.x), [0, 24, 48, 72, 96])
        XCTAssertTrue(doc.canApplyPreview, doc.error ?? "")
        doc.applyPreview()
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.connectedPathPattern, true)
        XCTAssertEqual(doc.command?.pathPatternContinuation, [extensionRail.id])
        doc.setFixedPathPitch(true)
        await doc.waitUntilIdle()
        XCTAssertEqual(try XCTUnwrap(doc.viewportPathPatternGuide).parameters.pitch, 24)
        await doc.changeAndWait { $0.pathPitch = "25 mm" }
        XCTAssertFalse(doc.canApplyPreview)
        await doc.changeAndApply { $0.pathPitch = "roller_pitch" }
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.fixedPathPitch, true)
        XCTAssertEqual(doc.command?.pathPitch, "roller_pitch")
        XCTAssertEqual(try XCTUnwrap(doc.viewportPathPatternGuide).points().map(\.x), [0, 20, 40, 60, 80])
        doc.setFixedPathPitch(false)
        await doc.waitUntilIdle()
        XCTAssertEqual(try XCTUnwrap(doc.viewportPathPatternGuide).points().map(\.x), [0, 24, 48, 72, 96])
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        let saved = try await roundTrip(history, named: "Drive path.maccad")
        let destination = makeHistory()
        let inserted = try await destination.prepareNativeInsertion(saved, selection: .all)
        try destination.commit(inserted)
        let project = destination.current
        let copy = try XCTUnwrap(project.package.manifest.features.last)
        guard case .pathPattern(let p) = copy.parameters, case .profile(let sketch)? = copy.inputs.last else {
            return XCTFail("Missing inserted pattern.")
        }
        XCTAssertNotEqual(sketch, guide.id)
        XCTAssertNotEqual(p.entity, rail.id)
        XCTAssertTrue(project.sketches[sketch]?.solution.sketch.entities.contains { $0.id == p.entity } == true)
        XCTAssertEqual(p.continuation.count, 1)
        XCTAssertNotEqual(p.continuation.first, extensionRail.id)
        XCTAssertTrue(project.sketches[sketch]?.solution.sketch.entities.contains { $0.id == p.continuation.first } == true)
        let copies = project.bodies.filter { $0.version.featureId == copy.id }
        XCTAssertEqual(copies.map { $0.scene.properties.minimum.x }.sorted(), [20, 60, 80])
        for body in copies {
            XCTAssertNotNil(project.independentBodyCopy(body.version, producedBy: copy))
        }
    }

    @MainActor func testCircularBodyPatternPicksAnExactDatumCenterAndResumesPreview() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        var package = history.current.package
        package.manifest.displayLengthUnit = .m
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        await document.openCopy(package).value
        let committed = document.part.package.manifest
        document.selectBody(stock.id)
        document.beginCommand(.bodyPattern)
        XCTAssertFalse(document.canPickPatternCenter)
        document.changeCommand {
            $0.patternKind = .circular
            $0.patternPlane = .xz
            $0.circularCount = "3"
            $0.circularCenterX = "10 mm"
            $0.circularCenterY = "8 mm"
        }
        XCTAssertTrue(document.canPickPatternCenter)
        let frame = SketchFrame(.xz), size = CGSize(width: 800, height: 600), pane = CGRect(origin: .zero, size: size)
        func matrix() -> simd_float4x4 {
            document.camera.matrix(aspect: Float(size.width / size.height), relativeTo: document.camera.center)
        }
        func click(_ cursor: CGPoint, in viewportPane: CGRect? = nil, section: ViewportSection? = nil, generation: UUID? = nil) {
            document.pickPatternCenter(at: cursor, size: size, matrix: matrix(), pane: viewportPane ?? pane,
                                       section: section, generation: generation ?? document.viewportGeneration)
        }
        func center(of feature: Feature) throws -> Point2 {
            guard case .bodyPattern(let parameters) = feature.parameters, case .circular(let pattern) = parameters.pattern else {
                throw SketchError.invalid("Expected a circular Body Pattern.")
            }
            XCTAssertEqual(parameters.plane, .xz)
            return pattern.center
        }
        func draftCenter() throws -> Point2 { try center(of: XCTUnwrap(document.command).feature(unit: document.unit)) }
        func waitForPreview() async throws {
            await document.waitUntilIdle()
            XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected a valid Body Pattern preview.")
        }
        document.orient(.top, animated: false)
        document.togglePatternCenterPicking()
        let retiredGeneration = document.viewportGeneration
        click(CGPoint(x: 500, y: 400))
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), Point2(10, 8))
        document.cancelCommand()
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertNil(document.preview)
        document.lookAtPatternPlane(animated: false)
        XCTAssertGreaterThan(simd_dot(SIMD3<Double>(document.camera.eyeDirection), frame.normal), 0.9999)
        let origin = try XCTUnwrap(document.camera.screenPoint(frame.origin, matrix: matrix(), size: size))
        let nearOrigin = CGPoint(x: origin.x + 3, y: origin.y - 2)
        XCTAssertTrue(pane.contains(nearOrigin))
        document.togglePatternCenterPicking()
        click(nearOrigin, generation: retiredGeneration)
        click(nearOrigin, in: CGRect(x: nearOrigin.x + 1, y: 0, width: 40, height: size.height))
        click(nearOrigin, section: ViewportSection(axis: .y, offset: 1))
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), Point2(10, 8))
        click(nearOrigin)
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertEqual(try draftCenter(), .zero)
        XCTAssertNil(document.preview)
        document.previewCommand()
        try await waitForPreview()
        document.togglePatternCenterPicking()
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "270" }
        XCTAssertTrue(document.isPickingPatternCenter)
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.preview)
        document.cancelCommand()
        try await waitForPreview()
        let originalProposal = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        XCTAssertEqual(try center(of: originalProposal), .zero)
        let exact = Point2(15.00043, 22.00044)
        let offOrigin = try XCTUnwrap(document.camera.screenPoint(frame.world(exact), matrix: matrix(), size: size))
        document.togglePatternCenterPicking()
        click(offOrigin)
        XCTAssertFalse(document.isPickingPatternCenter)
        try await waitForPreview()
        let picked = try draftCenter()
        assertXY(picked, exact.x, exact.y, accuracy: 0.00002)
        let updatedProposal = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        XCTAssertEqual(try center(of: updatedProposal), picked)
        let shownX = try XCTUnwrap(document.command?.circularCenterX)
        XCTAssertEqual(try Dimensions.length(shownX, unit: document.unit), 15, accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, committed)
        document.togglePatternCenterPicking()
        document.changeCommand { $0.patternPlane = .yz }
        XCTAssertFalse(document.isPickingPatternCenter)
        XCTAssertEqual(document.part.package.manifest, committed)
    }

    @MainActor func testFaceBodyPatternCenterSnapsToTheResolvedCentroidAndCancelsFaceLookup() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let (support, tilt) = try await addBody(.transform(RigidTransform(rotation: SIMD3(.pi / 6, 0, 0), translation: SIMD3(12, 5, 10))),
                           inputs: [.target(stock.version)], to: history)
        let normal = SIMD3<Double>(0, -0.5, sqrt(3) / 2)
        let face = try await support.planarFace(normal: normal, geometry: geometry)
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        await document.openCopy(history.current.package).value
        let committed = document.part.package.manifest
        document.selectBody(support.id)
        document.beginCommand(.bodyPattern) { $0.patternKind = .circular; $0.circularCenterX = "8 mm" }
        let canceled = try XCTUnwrap(document.setBodyPatternFace(support.version, key: face))
        document.cancelCommand()
        await canceled.value
        XCTAssertFalse(document.isPickingModelPlaneFace)
        XCTAssertEqual(document.command?.kind, .bodyPattern)
        XCTAssertNil(document.command?.patternFace)
        let accepted = try XCTUnwrap(document.setBodyPatternFace(support.version, key: face))
        await accepted.value
        XCTAssertEqual(document.command?.patternFace, .face(support.version, face))
        let frame = try XCTUnwrap(document.command?.bodyPatternFrame)
        XCTAssertEqual(document.viewportBodyPatternGuide?.frame, frame)
        XCTAssertEqual(document.viewportBodyPatternGuide?.showsAxes, true)
        document.lookAtPatternPlane(animated: false)
        XCTAssertGreaterThan(simd_dot(SIMD3<Double>(document.camera.eyeDirection), normal), 0.9999)
        let size = CGSize(width: 800, height: 600)
        let matrix = document.camera.matrix(aspect: Float(size.width / size.height), relativeTo: document.camera.center)
        let origin = try XCTUnwrap(document.camera.screenPoint(frame.origin, matrix: matrix, size: size))
        let cursor = CGPoint(x: origin.x + 3, y: origin.y + 2), pane = CGRect(origin: .zero, size: size)
        let formerGeneration = document.viewportGeneration
        document.togglePatternCenterPicking()
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil, generation: formerGeneration)
        XCTAssertTrue(document.isPickingPatternCenter)
        document.pickPatternCenter(at: cursor, size: size, matrix: matrix, pane: pane, section: nil,
                                   generation: document.viewportGeneration)
        XCTAssertFalse(document.isPickingPatternCenter)
        let record = try XCTUnwrap(document.command).feature(unit: document.unit)
        guard case .bodyPattern(let parameters) = record.parameters, case .circular(let circular) = parameters.pattern else {
            return XCTFail("Expected a circular Face Body Pattern.")
        }
        XCTAssertEqual(circular.center, .zero)
        XCTAssertEqual(parameters.faceFrame, frame)
        XCTAssertEqual(document.part.package.manifest, committed)
    }

    func testPatternPlanePickingAndSignedLayoutUseTheViewportLens() throws {
        var camera = Camera()
        let frame = SketchFrame(origin: SIMD3(90_000, -90_000, 10), xDirection: SIMD3(0, 1, 0), yDirection: SIMD3(0, 0, 1))
        camera.fit(minimum: frame.origin - SIMD3(repeating: 10), maximum: frame.origin + SIMD3(repeating: 10))
        camera.projection = .perspective
        let size = CGSize(width: 800, height: 600), aspect = Float(size.width / size.height)
        let target = frame.world(Point2(3, 4))
        for lens in [Camera.Projection.perspective, .orthographic] {
            let matrix = camera.matrix(aspect: aspect, projection: lens, relativeTo: camera.center)
            let cursor = try XCTUnwrap(camera.screenPoint(target, matrix: matrix, size: size))
            let intersection = try XCTUnwrap(camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: cursor,
                                                           size: size, matrix: matrix))
            XCTAssertLessThan(simd_distance(intersection, target), 1e-5)
        }
        let entity = SketchEntity(.line(Point2(3, 4), Point2(7, 5)))
        let projection = ViewportSketchProjection(camera: camera, size: size, aspect: aspect, comparesBlueprint: true)
        let grid = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: -5, rowSpacing: 6)
        let rect = SketchPatternLayout(profile: CADID(), frame: frame, entities: [entity], pattern: .rectangular(grid))
        XCTAssertEqual(rect.outlines(in: projection).last?.spans.first?.first, frame.world(Point2(-2, 10)))
        let circle = try CircularCutPattern(count: 3, center: .zero, sweep: -.pi / 2)
        let circular = SketchPatternLayout(profile: rect.profile, frame: frame, entities: [entity], pattern: .circular(circle))
        let finalCopy = try XCTUnwrap(circular.outlines(in: projection)[2].spans.first?.first)
        XCTAssertLessThan(simd_distance(finalCopy, frame.world(Point2(4, -3))), 1e-8)
        camera.angles = Camera.Orientation.front.angles
        let edgeOn = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
        XCTAssertNil(camera.point(onPlaneAt: frame.origin, normal: frame.normal, under: CGPoint(x: 400, y: 300),
                                  size: size, matrix: edgeOn))
    }

    @MainActor func testEscapeStopsHolePatternCenterPickingBeforeItDiscardsTheHoleDraft() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry)
        let document = try await saveAndOpenDocument(history, named: "Hole Center Pick.maccad", assertNoError: false)
        let part = document.part.package.manifest
        document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(27, 18, 8)))
        await document.beginCommandAndWait(.hole)
        document.changeCommand {
            $0.hole?.diameter = "3 mm"
            $0.hole?.depth = "6 mm"
            $0.patternKind = .circular
            $0.circularCount = "3"
            $0.circularCenterX = "22 mm"
            $0.circularCenterY = "19 mm"
        }
        let draft = try XCTUnwrap(document.command)
        document.toggleHolePatternPick(.center)
        XCTAssertEqual(document.holePatternPick, .center)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertEqual(document.command, draft)
        XCTAssertEqual(document.part.package.manifest, part)
        await document.previewAndWait()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Expected the initial hole pattern to preview.")
        document.toggleHolePatternPick(.center)
        XCTAssertFalse(document.canPreviewCommand)
        document.previewCommand()
        document.changeCommand(livePreview: true) { $0.circularSweep = "180" }
        XCTAssertEqual(document.holePatternPick, .center)
        XCTAssertFalse(document.isWorking)
        XCTAssertNil(document.preview)
        document.cancelCommand()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Cancel should restore the hole pattern preview.")
        XCTAssertEqual(document.command?.circularCenterX, draft.circularCenterX)
        XCTAssertEqual(document.command?.circularCenterY, draft.circularCenterY)
        document.toggleHolePatternPick(.center)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(25, 20, 8)))
        try await waitUntil { !document.isPlacingHolePoint && !document.isWorking }
        XCTAssertNil(document.holePatternPick)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "Picking a new center should resume the preview.")
        let result = try XCTUnwrap(document.preview?.result.package.manifest.features.last)
        guard case .hole(let parameters) = result.parameters, case .circular(let pattern)? = parameters.pattern else {
            return XCTFail("Expected a circular Hole preview.")
        }
        assertXY(pattern.center, 25, 20, accuracy: 1e-8)
        XCTAssertEqual(pattern.sweep, .pi, accuracy: 1e-8)
        document.cancelCommand()
        XCTAssertNil(document.command)
        XCTAssertFalse(document.editing)
        XCTAssertEqual(document.part.package.manifest, part)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testPlanarSplineFacesFromSTEPCanSupportPatternedHoles() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Exchange/planar-and-bowed-nurbs.step")
        let directory = try temporaryFolder(), document = try makeDocument(recoveryRoot: directory)
        await document.openSTEP(source).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.bodies.count, 2)
        let stock = try XCTUnwrap(document.part.bodies.first { $0.scene.properties.minimum.x < 50 })
        let bowed = try XCTUnwrap(document.part.bodies.first { $0.scene.properties.minimum.x > 50 })
        XCTAssertEqual(stock.scene.mesh.planarFaceKeys.count, 6)
        XCTAssertEqual(bowed.scene.mesh.planarFaceKeys.count, 5)
        let curvedKeys = Set(bowed.scene.mesh.faceKeys).subtracting(bowed.scene.mesh.planarFaceKeys)
        XCTAssertEqual(curvedKeys.count, 1)
        let curved = try XCTUnwrap(bowed.scene.mesh.faceReferences[try XCTUnwrap(curvedKeys.first)])
        try await assertGeometryFailure("The bowed spline must not be treated as a plane.") { _ = try await geometry.frame(of: curved, on: bowed.scene.solid) } verify: { XCTAssertEqual($0.kind, .reference) }
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let moved = try await geometry.transform(stock.scene.solid,
                                                by: .init(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(5, 50, 15)))
        let movedMesh = try await geometry.mesh(for: moved)
        XCTAssertEqual(movedMesh.planarFaceKeys.count, 6)
        var oppositePlanes: [Double] = []
        for key in movedMesh.planarFaceKeys.compactMap({ movedMesh.faceReferences[$0] }) {
            let frame = try await geometry.frame(of: key, on: moved)
            if frame.normal.y < -0.99 {
                XCTAssertEqual(frame.origin.y, 40, accuracy: 1e-6)
                let inside = try await geometry.contains(SIMD3(35, 40, 35), onPlanarFace: key, of: moved)
                XCTAssertTrue(inside)
                oppositePlanes.append(frame.normal.y)
            } else if frame.normal.y > 0.99 {
                XCTAssertEqual(frame.origin.y, 50, accuracy: 1e-6)
                oppositePlanes.append(frame.normal.y)
            }
        }
        XCTAssertEqual(oppositePlanes.count, 2)
        document.selectCurrent(.init(kind: .face, version: stock.version, key: top.key, location: SIMD3(15, 20, 10)))
        await document.beginCommandAndWait(.hole)
        await document.applyCommand {
            $0.hole?.diameter = "4"
            $0.hole?.depthKind = .throughAll
            $0.patternKind = .rectangular
            $0.columnSpacing = "20"
        }
        let drilled = try XCTUnwrap(document.part.bodies.first { $0.id == stock.id })
        XCTAssertEqual(drilled.scene.properties.volume, 24_000 - 80 * .pi, accuracy: 1e-6)
        let drilledTop = try await drilled.topFace(at: 10, geometry: geometry)
        for x in [15.0, 35.0] {
            let opening = try await geometry.contains(SIMD3(x, 20, 10), onPlanarFace: drilledTop.key, of: drilled.scene.solid)
            XCTAssertFalse(opening)
        }
        let bridge = try await geometry.contains(SIMD3(25, 20, 10), onPlanarFace: drilledTop.key, of: drilled.scene.solid)
        XCTAssertTrue(bridge)
        document.cancelOperations()
    }

    @MainActor func testHoleCenterMustBeOnTheTrimmedCounterboreSeat() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let center = Point2(23, 17)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4, depth: .throughAll,
                                            entrance: .counterbore(diameter: 8, depth: 2))
        let (bored, bore) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let seat = try await bored.topFace(at: 10, geometry: geometry)
        let inputs: [FeatureInput] = [.target(bored.version), .face(bored.version, seat.key)]
        let revision = history.current.package.manifest.revision
        let overVoid = try HoleParameters(frame: seat.frame, center: center + Point2(1.5, 0), diameter: 2, depth: .blind(2))
        do {
            try await append(Feature(.hole(overVoid), inputs: inputs), to: history)
            return XCTFail("The center is inside the seat's opening even though the tool intersects the surrounding wall.")
        } catch let failure as GeometryFailure {
            XCTAssertEqual(failure.kind, .invalidInput)
            XCTAssertEqual(failure.fields, [.centerX, .centerY])
        }
        XCTAssertEqual(history.current.package.manifest.revision, revision)
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Counterbore Seat.maccad")
        try await NativePackage.save(history.current.package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        document.selectCurrent(.init(kind: .face, version: bored.version, key: seat.key))
        await document.beginCommandAndWait(.hole)
        let command = try XCTUnwrap(document.command, document.error ?? "")
        guard case .hole(let defaultHole) = try command.feature(unit: document.unit).parameters else {
            return XCTFail("Expected a Hole on the seat.")
        }
        let landsOnSeat = try await geometry.contains(defaultHole.frame.world(defaultHole.center), onPlanarFace: seat.key,
                                                    of: bored.scene.solid)
        XCTAssertTrue(landsOnSeat)
        document.cancelEditing()
        let onSeat = try HoleParameters(frame: seat.frame, center: center + Point2(3, 0), diameter: 1, depth: .blind(2))
        try await append(Feature(.hole(onSeat), inputs: inputs), to: history)
        let result = try firstBody(in: history)
        XCTAssertEqual(result.id, stock.id)
        XCTAssertEqual(bored.scene.properties.volume - result.scene.properties.volume, .pi / 2, accuracy: 1e-6)
        history.undo()
        let encoded = try JSONEncoder().encode(overVoid)
        var original = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(original.removeValue(forKey: "centerOnFace") as? Bool, true)
        let oldHole = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: original))
        XCTAssertFalse(oldHole.requiresCenterOnFace)
        let olderFeature = try await add(.hole(oldHole), inputs: inputs, to: history)
        try await NativePackage.save(history.current.package, to: file)
        let replay = try await PartEvaluator(geometry: geometry).evaluate(NativePackage.open(file))
        XCTAssertEqual(replay.states[olderFeature.id], .valid)
        let oldVolume = try firstBody(in: replay).scene.properties.volume
        XCTAssertLessThan(oldVolume, bored.scene.properties.volume)
        await document.openPart(file, replacing: true).value
        document.editFeature(olderFeature.id)
        let oldDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(try oldDraft.feature(unit: document.unit).parameters, .hole(oldHole))
        await document.previewAndAssert()
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), bored.scene.properties.volume - oldVolume, accuracy: 1e-8)
        document.applyPreview()
        XCTAssertNil(document.previewRemovedVolume)
        XCTAssertEqual(document.part.states[olderFeature.id], .valid)
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, oldVolume, accuracy: 1e-8)
        document.editFeature(olderFeature.id)
        document.changeCommand { $0.hole?.centerX = Dimensions.format(oldHole.center.x + 0.1, unit: document.unit) }
        let moved = try XCTUnwrap(document.command)
        guard case .hole(let movedHole) = try moved.feature(unit: document.unit).parameters else {
            return XCTFail("Expected updated Hole parameters.")
        }
        XCTAssertTrue(movedHole.requiresCenterOnFace)
        await document.previewAndWait()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertNil(document.previewRemovedVolume)
        XCTAssertEqual(document.inputIssue?.fields, [.centerX, .centerY])
        XCTAssertEqual(try firstBody(in: document.part).scene.properties.volume, oldVolume, accuracy: 1e-8)
    }

    func testHolePlacementGuideUsesPlanarDimensionsIndependentlyOfDepth() throws {
        let frame = SketchFrame(.xy), target = BodyVersion(CADID(), CADID())
        var command = ModelCommand(kind: .hole, target: target, amount: "")
        command.hole = HoleCommandDraft(frame: frame, support: .face(target, "top"), unit: .mm)
        command.hole?.centerX = "20"
        command.hole?.centerY = "25"
        command.hole?.entrance = .counterbore
        let pattern = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 10, rowSpacing: -15)
        command.loadPattern(.rectangular(pattern), unit: .mm)
        let feature = try command.feature(unit: .mm)
        guard case .hole(let parameters) = feature.parameters else { return XCTFail("Expected a Hole.") }
        let complete = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(complete, HolePlacementGuide(parameters: parameters, frame: frame))
        XCTAssertEqual(complete.centers, [Point2(20, 25), Point2(30, 25), Point2(20, 10), Point2(30, 10)])
        XCTAssertEqual(complete.radii, [2.5, 4])
        command.hole?.depth = "0"
        command.hole?.entranceDepth = ""
        XCTAssertThrowsError(try command.feature(unit: .mm))
        XCTAssertEqual(command.holePlacementGuide(unit: .mm), complete)
        command.hole?.entrance = .countersink
        command.hole?.entranceAngle = "180"
        XCTAssertThrowsError(try command.feature(unit: .mm))
        XCTAssertEqual(command.holePlacementGuide(unit: .mm), complete)
        command.patternRows = "0"
        command.hole?.entranceDiameter = "4"
        let seed = try XCTUnwrap(command.holePlacementGuide(unit: .mm))
        XCTAssertEqual(seed.centers, [Point2(20, 25)])
        XCTAssertEqual(seed.radii, [2.5])
        command.hole?.diameter = ""
        XCTAssertNil(command.holePlacementGuide(unit: .mm))
    }

    @MainActor func testHoleSketchCenterChecklistKeepsItsPreviewAndBlueprintEntrance() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 14, geometry: service)
        let entry = try await Self.topFace(of: stock, at: 14, geometry: service)
        let expectedCenters = [Point2(13, 12), Point2(31, 17), Point2(44, 29)]
        var sketch = SketchDraft()
        let first = try sketch.positionedCircle(center: expectedCenters[0], radius: 2)
        let second = try sketch.positionedCircle(center: expectedCenters[1], radius: 3)
        let arc = SketchEntity(.arc(center: expectedCenters[2], radius: 3, startAngle: 0, sweep: .pi), construction: true)
        sketch.entities.append(arc)
        let outside = try sketch.positionedCircle(center: Point2(66, 29), radius: 2), selected = [first, second, arc.id]
        let layout = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: sketch, planeOffset: 18)),
                             inputs: [.datum(.xy)], name: "Mounting Layout", to: history)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.select(.init(kind: .face, version: stock.version, key: entry.key, location: SIMD3(27, 18, 14)),
                        additive: false, generation: document.viewportGeneration)
        document.beginCommand(.hole)
        func waitForPreview() async throws {
            for _ in 0..<400 where document.isWorking { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await waitForPreview()
        document.changeCommand {
            $0.hole?.depthKind = .throughAll
            $0.hole?.entrance = .counterbore
            $0.setPatternKind(.rectangular, unit: .mm)
        }
        document.setUsesHoleSketchCenters(true)
        XCTAssertEqual(document.holeLayoutOptions(for: try XCTUnwrap(document.command)).map(\.id), [layout.id])
        document.setHoleLayoutSketch(layout.id)
        XCTAssertEqual(document.command?.hole?.sketchCenters, selected + [outside])
        document.setUsesHoleSketchCenters(false)
        XCTAssertEqual(document.command?.patternKind, .rectangular)
        document.setUsesHoleSketchCenters(true)
        document.setHoleSketchCenters(selected)
        let command = try XCTUnwrap(document.command)
        XCTAssertFalse(command.supportsPattern)
        let guide = try XCTUnwrap(document.holeGuide(for: command))
        XCTAssertEqual(guide.centers, expectedCenters)
        XCTAssertEqual(guide.radii, [2.5, 4])
        XCTAssertTrue(guide.patternedCenters.isEmpty)
        document.previewCommand()
        try await waitForPreview()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let settled = try document.firstPreviewBody()
        let removed = 3 * Double.pi * (pow(4, 2) * 2.5 + pow(2.5, 2) * (14 - 2.5))
        XCTAssertEqual(settled.scene.properties.volume, stock.scene.properties.volume - removed, accuracy: 1e-6)
        document.setHoleSketchCenters(selected + [outside])
        try await waitForPreview()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.profile])
        XCTAssertEqual(document.inputIssue?.subshapeKey, outside.description)
        XCTAssertTrue(document.previewBodies.first?.scene.solid === settled.scene.solid)
        document.setHoleSketchCenters(selected)
        try await waitForPreview()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let feature = try XCTUnwrap(document.selectedRecord), current = try document.firstBody()
        let frame = try XCTUnwrap(document.part.holeLayoutFrames[feature.id])
        XCTAssertEqual(feature.inputs, [.target(stock.version), .face(stock.version, entry.key), .profile(layout.id)])
        guard case .hole(let parameters) = feature.parameters else { return XCTFail("Expected a layout Hole.") }
        XCTAssertEqual(parameters.sketchCenters, selected)
        var camera = Camera()
        camera.fit(minimum: current.scene.properties.minimum, maximum: current.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let lens = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: CGSize(width: 800, height: 600),
                                                     displayScale: 2))
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: current.scene.mesh,
                                           sketchCenters: expectedCenters)
        let leader = try XCTUnwrap(anchors.visiblePoint(in: lens, on: current.version, bodies: [current]))
        let hit = try XCTUnwrap(lens.pick(at: leader, kind: .edge, in: [current], radius: 0.05))
        let rim = try XCTUnwrap(current.scene.mesh.circularEdges.first { $0.key == hit.meshOrdinal })
        XCTAssertEqual(rim.radius, 4, accuracy: 1e-7)
        document.editSelected()
        XCTAssertEqual(document.command?.hole?.layoutSketch, layout.id)
        XCTAssertEqual(document.command?.hole?.sketchCenters, selected)
        document.cancelOperations()
    }

    @MainActor func testPatternedHoleReplaysAndReopensAsAnEditableFeature() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let center = Point2(42, 20), patternCenter = Point2(30, 20)
        let circle = try CircularCutPattern(count: 4, center: patternCenter, sweep: 2 * .pi)
        let sink = HoleParameters.Entrance.countersink(diameter: 8, angle: .pi / 2)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 4,
                                            depth: .throughAll, entrance: sink, pattern: .circular(circle))
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: inputs, to: history)
        XCTAssertEqual(drilled.scene.properties.volume, 2400 * 8 - 4 * .pi * (32 + 32.0 / 3), accuracy: 0.001)
        let sourceRim = try drilled.holeRim(center: center, height: 0)
        let copiedRim = try drilled.holeRim(center: Point2(30, 32), height: 0)
        XCTAssertNotEqual(copiedRim, sourceRim)
        try await edit(history, editing: extrusion.id) { $0.manifest.features[1].parameters = .extrude(.init(distance: 17)) }
        let thicker = try firstBody(in: history)
        XCTAssertEqual(thicker.scene.properties.volume, 2400 * 17 - 4 * .pi * (68 + 32.0 / 3), accuracy: 0.001)
        XCTAssertEqual(try thicker.holeRim(center: Point2(30, 32), height: 0), copiedRim)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Patterned Countersink.maccad")
        try await NativePackage.save(history.current.package, to: url)
        let document = try await openDocument(at: url, geometry: service, recoveryRoot: directory)
        XCTAssertEqual(document.part.states[hole.id], .valid)
        guard case .hole(let restored)? = document.part.package.manifest.features.first(where: { $0.id == hole.id })?.parameters else {
            return XCTFail("Expected the original circular Hole to reopen.")
        }
        XCTAssertNil(restored.pitchCircle)
        XCTAssertEqual(restored.center, center)
        document.editFeature(hole.id)
        var draft = try XCTUnwrap(document.command)
        XCTAssertEqual(try draft.feature(unit: document.unit).parameters, .hole(parameters))
        let layout = try XCTUnwrap(draft.hole?.layoutFrame)
        let guide = HolePlacementGuide(parameters: parameters, frame: layout)
        XCTAssertEqual(guide.radii, [2, 4])
        XCTAssertEqual(guide.centers.count, 4)
        for (actual, expected) in zip(guide.centers, [Point2(42, 20), Point2(30, 32), Point2(18, 20), Point2(30, 8)]) {
            XCTAssertEqual(actual.x, expected.x, accuracy: 1e-8)
            XCTAssertEqual(actual.y, expected.y, accuracy: 1e-8)
        }
        XCTAssertFalse(guide.lines.isEmpty)
        XCTAssertTrue(guide.lines.allSatisfy { abs($0.z - 17) < 1e-6 })
        draft.hole?.entrance = .counterbore
        draft.hole?.entranceDepth = "3"
        draft.hole?.centerX = "15"
        draft.hole?.centerY = "10"
        draft.patternKind = .rectangular
        draft.patternColumns = "2"
        draft.patternRows = "2"
        draft.columnSpacing = "20"
        draft.rowSpacing = "20"
        try await edit(history, editing: hole.id) { $0.manifest.features[2] = try draft.feature(unit: document.unit) }
        let counterbored = try firstBody(in: history)
        XCTAssertEqual(counterbored.scene.properties.volume, 2400 * 17 - 4 * .pi * (68 + 36), accuracy: 0.001)
        for point in [Point2(15, 10), Point2(35, 10), Point2(15, 30), Point2(35, 30)] {
            _ = try counterbored.holeRim(center: point, height: 0)
        }
    }

    @MainActor func testNamedPitchCircleRebuildsCounterborePositionsAndReopens() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let circular = try CircularCutPattern(count: 3, center: Point2(30, 20), sweep: -.pi)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(40, 20), diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 2),
                                            pattern: .circular(circular), pitchCircle: pitch)
        let fields: [(field: ModelInputError.Field, name: String, kind: ParameterKind)] = [
            (.pitchDiameter, "bolt_pcd", .length), (.seedAngle, "seed_clocking", .angle),
            (.patternCenterX, "bolt_center_x", .length), (.patternCenterY, "bolt_center_y", .length),
            (.sweep, "bolt_sweep", .angle)
        ]
        let expressions = try fields.map { field, name, _ in
            FeatureExpression(field: field, formula: try ParameterFormula(name, unit: .mm))
        }
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], expressions: expressions)
        let version = BodyVersion(stock.id, hole.id)
        func namedValues(_ values: [String]) throws -> [DocumentParameter] {
            try zip(fields, values).map { field, value in
                .init(name: field.name, kind: field.kind, formula: try ParameterFormula(value, unit: .mm))
            }
        }
        func check(_ part: PartEvaluation, orbit: Point2, diameter: Double, angle: Double, sweep: Double, centers: [Point2]) throws {
            XCTAssertEqual(part.active, [stock.id: version])
            XCTAssertEqual(part.states[hole.id], .valid)
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(saved.expressions, try capturedTestExpressions(expressions, in: part.package.manifest))
            XCTAssertEqual(saved.inputs, hole.inputs)
            guard case .hole(let result) = saved.parameters,
                  case .circular(let pattern)? = result.pattern else { return XCTFail("Expected a circular Hole.") }
            XCTAssertEqual(result.pitchCircle, try .init(diameter: diameter, seedAngle: angle))
            XCTAssertEqual(pattern.center, orbit)
            XCTAssertEqual(pattern.sweep, sweep, accuracy: 1e-12)
            assertDistance(result.center, try XCTUnwrap(centers.first), accuracy: 1e-9)
            let body = try XCTUnwrap(part.versions[version])
            XCTAssertEqual(body.scene.properties.solidCount, 1)
            let shaftVolume = Double.pi * 4 * 8, counterboreVolume = Double.pi * (9 - 4) * 2
            let expectedVolume = 19_200 - Double(centers.count) * (shaftVolume + counterboreVolume)
            XCTAssertEqual(body.scene.properties.volume, expectedVolume, accuracy: 1e-7)
            let mesh = body.scene.mesh
            for (height, radius) in [(0.0, 2.0), (8.0, 3.0)] {
                let rims = mesh.circularEdges.filter {
                    abs($0.radius - radius) < 1e-9 && abs(mesh.worldPoint($0.center).z - height) < 1e-9
                }
                XCTAssertEqual(rims.count, centers.count)
                for center in centers {
                    let world = SIMD3(center.x, center.y, height)
                    XCTAssertTrue(rims.contains { simd_distance(mesh.worldPoint($0.center), world) < 1e-9 },
                                  "Missing the analytic circular rim at \(world).")
                }
            }
        }
        let initialCenters = [Point2(40, 20), Point2(30, 10), Point2(20, 20)]
        try await self.edit(history, editing: hole.id) {
            $0.manifest.setParameters(try namedValues(["20 mm", "0 deg", "30 mm", "20 mm", "-180 deg"]))
            $0.manifest.features.append(hole)
        }
        try check(history.current, orbit: Point2(30, 20), diameter: 20, angle: 0, sweep: -.pi, centers: initialCenters)
        let step = 7 * sqrt(3.0), editedCenters = [Point2(26, 36), Point2(26 + step, 15), Point2(26 - step, 15)]
        try await edit(history, checkDownstream: true) {
            $0.manifest.setParameters(try namedValues(["28 mm", "90 deg", "26 mm", "22 mm", "-360 deg"]))
        }
        try check(history.current, orbit: Point2(26, 22), diameter: 28, angle: .pi / 2, sweep: -2 * .pi, centers: editedCenters)
        var offStock = history.current.package
        offStock.manifest.setParameters(try namedValues(["100 mm", "90 deg", "26 mm", "22 mm", "-360 deg"]))
        try await assertGeometryFailure("The seed must remain on the trimmed support face.") {
            _ = try await history.prepare(offStock, editing: hole.id)
        } verify: { failure in XCTAssertEqual(Set(failure.fields), [.pitchDiameter, .seedAngle]) }
        history.undo()
        try check(history.current, orbit: Point2(30, 20), diameter: 20, angle: 0, sweep: -.pi, centers: initialCenters)
        history.redo()
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reopened = try await roundTrip(history, in: directory, named: "Counterbore Bolt Circle.maccad")
        try check(reopened, orbit: Point2(26, 22), diameter: 28, angle: .pi / 2, sweep: -2 * .pi, centers: editedCenters)
    }

    @MainActor func testFaceCentroidBoltCircleFollowsTheTrimmedStockThroughUndoAndReopen() async throws {
        let service = geometry, history = makeHistory(geometry: service), thickness = 8.0, openingRadius = 5.0
        let initialOpening = Point2(8, 8)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        draft.entities.append(SketchEntity(.circle(center: initialOpening, radius: openingRadius)))
        let sketch = try await add(Feature.sketch(draft), to: history)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: thickness), to: history)
        let stock = try firstBody(in: history)
        let top = try await Self.topFace(of: stock, at: thickness, geometry: service)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let pattern = try CircularCutPattern(count: 4, center: Point2(2, -1), sweep: 2 * .pi)
        let parameters = try HoleParameters(frame: top.frame, pitchCircle: pitch, diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 2),
                                            circularPattern: pattern, placementOrigin: .faceCentroid)
        let offsetExpression = try FeatureExpression(field: .patternCenterX, formula: ParameterFormula("bolt_offset", unit: .mm))
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                           expressions: [offsetExpression])
        let version = BodyVersion(stock.id, hole.id)
        func offsetParameter(_ value: Int) throws -> DocumentParameter {
            try .init(name: "bolt_offset", kind: .length, formula: ParameterFormula("\(value) mm", unit: .mm))
        }
        func check(_ part: PartEvaluation, lower: Point2, width: Double, offset: Double) throws {
            let outerArea = width * 40, openingArea = Double.pi * openingRadius * openingRadius
            let outerCenter = lower + Point2(width / 2, 20), opening = lower + initialOpening
            let centroid = (outerCenter * outerArea - opening * openingArea) / (outerArea - openingArea)
            let layout = try XCTUnwrap(part.holeLayoutFrames[hole.id])
            assertDistance(layout.origin, SIMD3(centroid.x, centroid.y, thickness), accuracy: 1e-8)
            XCTAssertEqual(layout.xDirection, top.frame.xDirection)
            XCTAssertEqual(layout.yDirection, top.frame.yDirection)
            XCTAssertEqual(part.active, [stock.id: version])
            XCTAssertEqual(part.states[hole.id], .valid)
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
            let saved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(saved.inputs, hole.inputs)
            XCTAssertEqual(saved.expressions, try capturedTestExpressions([offsetExpression], in: part.package.manifest))
            guard case .hole(let value) = saved.parameters, case .circular(let pattern)? = value.pattern else {
                return XCTFail("Expected a circular Hole pattern.")
            }
            XCTAssertEqual(value.placementOrigin, .faceCentroid)
            XCTAssertEqual(pattern.center, Point2(offset, -1))
            let body = try XCTUnwrap(part.versions[version]), holeVolume = Double.pi * (4 * thickness + (9 - 4) * 2)
            XCTAssertEqual(body.scene.properties.volume, (outerArea - openingArea) * thickness - 4 * holeVolume, accuracy: 1e-7)
            let mesh = body.scene.mesh
            let counterboreRims = mesh.circularEdges.filter {
                abs($0.radius - 3) < 1e-8 && abs(mesh.worldPoint($0.center).z - thickness) < 1e-8
            }
            XCTAssertEqual(counterboreRims.count, 4)
            for radial in [Point2(10, 0), Point2(0, 10), Point2(-10, 0), Point2(0, -10)] {
                let center = centroid + Point2(offset, -1) + radial, point = SIMD3(center.x, center.y, thickness)
                XCTAssertTrue(counterboreRims.contains { simd_distance(mesh.worldPoint($0.center), point) < 1e-8 },
                              "No counterbore rim at \(point).")
            }
        }
        try await self.edit(history, editing: hole.id) {
            $0.manifest.setParameters([try offsetParameter(2)])
            $0.manifest.features.append(hole)
        }
        try check(history.current, lower: .zero, width: 60, offset: 2)
        let displacement = Point2(12, -7)
        var resized = draft
        func moved(_ point: Point2) -> Point2 { point + displacement + Point2(point.x == 60 ? 10 : 0, 0) }
        for index in resized.entities.indices {
            switch resized.entities[index].curve {
            case .line(let first, let second):
                resized.entities[index].curve = .line(moved(first), moved(second))
            case .circle(let center, let radius):
                resized.entities[index].curve = .circle(center: center + displacement, radius: radius)
            default: return XCTFail("Expected the stock rectangle and its round cutout.")
            }
        }
        try await edit(history, editing: sketch.id, checkDownstream: true) {
            $0.manifest.features[0].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: resized))
            $0.manifest.setParameters([try offsetParameter(5)])
        }
        try check(history.current, lower: displacement, width: 70, offset: 5)
        history.undo()
        try check(history.current, lower: .zero, width: 60, offset: 2)
        history.redo()
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("Centroid Bolt Circle.maccad")
        try await NativePackage.save(history.current.package, to: file)
        try check(try await history.prepareOpen(NativePackage.open(file)), lower: displacement, width: 70, offset: 5)
    }

    func testRebasingAHoleLayoutRetainsTheSeedOrbitAndTheirFormulas() throws {
        let frame = SketchFrame(.xy)
        let centroid = SketchFrame(origin: SIMD3(30, 20, 0), xDirection: frame.xDirection, yDirection: frame.yDirection)
        let body = BodyVersion(CADID(), CADID()), support = FeatureInput.face(body, "top")
        let pattern = try CircularCutPattern(count: 4, center: Point2(32, 20), sweep: 2 * .pi)
        let hole = try HoleParameters(frame: frame, center: Point2(42, 20), diameter: 4, depth: .throughAll,
                                      pattern: .circular(pattern))
        let seed = try FeatureExpression(field: .centerX, formula: ParameterFormula("seed_x", unit: .mm))
        let orbit = try FeatureExpression(field: .patternCenterX, formula: ParameterFormula("orbit_x", unit: .mm))
        let values: [String: ParameterValue] = ["seed_x": .init(kind: .length, value: 42), "orbit_x": .init(kind: .length, value: 32)]
        var command = ModelCommand(kind: .hole, target: body, amount: "")
        command.hole = HoleCommandDraft(hole, support: support, unit: .mm)
        command.loadPattern(.circular(pattern), unit: .mm)
        command = command.usingParameters(values, expressions: [seed, orbit])
        try command.setHolePlacementOrigin(.faceCentroid, layoutFrame: centroid, unit: .mm)
        let rebased = try command.feature(unit: .mm)
        guard case .hole(let relative) = rebased.parameters, case .circular(let relativePattern)? = relative.pattern else {
            return XCTFail("Expected the circular Hole after changing origins.")
        }
        XCTAssertEqual(relative.placementOrigin, .faceCentroid)
        XCTAssertEqual(relative.center, Point2(12, 0))
        XCTAssertEqual(relativePattern.center, Point2(2, 0))
        let layout = try XCTUnwrap(command.hole?.layoutFrame)
        XCTAssertEqual(layout.world(relative.center), frame.world(hole.center))
        XCTAssertEqual(layout.world(relativePattern.center), frame.world(pattern.center))
        for source in [seed, orbit] {
            let formula = try XCTUnwrap(rebased.expressions.first { $0.field == source.field }?.formula)
            XCTAssertEqual(try formula.references(), try source.formula.references())
        }
        try command.centerHoleOnPlacementOrigin(unit: .mm)
        let centered = try command.feature(unit: .mm)
        guard case .hole(let centeredHole) = centered.parameters, case .circular(let centeredPattern)? = centeredHole.pattern else {
            return XCTFail("Expected the circular Hole after centering the orbit.")
        }
        XCTAssertEqual(centeredPattern.center, .zero)
        XCTAssertEqual(centeredHole.center, Point2(10, 0))
        XCTAssertNil(centered.expressions.first { $0.field == .patternCenterX })
        XCTAssertEqual(try XCTUnwrap(centered.expressions.first { $0.field == .centerX }).formula.references(), ["seed_x"])
        command.setHoleSeedPlacement(.pitchCircle, unit: .mm)
        try command.setHolePlacementOrigin(.authoredFrame, layoutFrame: frame, unit: .mm)
        guard case .hole(let restored) = try command.feature(unit: .mm).parameters,
              case .circular(let restoredPattern)? = restored.pattern else {
            return XCTFail("Expected the circular Hole after restoring the authored origin.")
        }
        XCTAssertEqual(restored.placementOrigin, .authoredFrame)
        XCTAssertEqual(restoredPattern.center, Point2(30, 20))
        XCTAssertEqual(restored.center, Point2(40, 20))
        XCTAssertEqual(restored.pitchCircle, try .init(diameter: 20, seedAngle: 0))
    }

    func testChangingHoleOriginRebasesThePausedCircularPattern() throws {
        let frame = SketchFrame(.xy)
        let centroid = SketchFrame(origin: SIMD3(30, 20, 0), xDirection: frame.xDirection, yDirection: frame.yDirection)
        let body = BodyVersion(CADID(), CADID()), support = FeatureInput.face(body, "top")
        let pattern = try CircularCutPattern(count: 4, center: Point2(32, 19), sweep: 2 * .pi)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let values: [String: ParameterValue] = ["orbit_x": .init(kind: .length, value: 32),
                                                "orbit_y": .init(kind: .length, value: 19),
                                                "bolt_pitch": .init(kind: .length, value: 20)]
        let orbitFields: [(ModelInputError.Field, String)] = [(.patternCenterX, "orbit_x"), (.patternCenterY, "orbit_y")]
        for usesPitch in [false, true] {
            let parameters = try HoleParameters(frame: frame, center: Point2(42, 19), diameter: 4,
                                                depth: .throughAll, pattern: .circular(pattern), pitchCircle: usesPitch ? pitch : nil)
            let fields = usesPitch ? orbitFields + [(.pitchDiameter, "bolt_pitch")] : orbitFields
            let expressions = try fields.map { field, name in
                FeatureExpression(field: field, formula: try ParameterFormula(name, unit: .mm))
            }
            var command = ModelCommand(kind: .hole, target: body, amount: "")
            command.hole = HoleCommandDraft(parameters, support: support, unit: .mm)
            command.loadPattern(.circular(pattern), unit: .mm)
            command = command.usingParameters(values, expressions: expressions)
            let original = try XCTUnwrap(command.holePlacementGuide(unit: .mm))

            for inactiveMode: ModelCommand.PatternKind in [.none, .rectangular] {
                var edit = command
                edit.setPatternKind(inactiveMode, unit: .mm)
                try edit.setHolePlacementOrigin(.faceCentroid, layoutFrame: centroid, unit: .mm)
                XCTAssertEqual(try edit.hole?.cartesianCenter(unit: .mm), Point2(12, -1))
                edit.setPatternKind(.circular, unit: .mm)
                XCTAssertEqual(edit.usesPitchCircle, usesPitch)
                let feature = try edit.feature(unit: .mm)
                guard case .hole(let hole) = feature.parameters, case .circular(let orbit)? = hole.pattern else {
                    return XCTFail("Expected the restored circular Hole.")
                }
                XCTAssertEqual(orbit.center, Point2(2, -1))
                XCTAssertEqual(hole.pitchCircle, usesPitch ? pitch : nil)
                let restored = try XCTUnwrap(edit.holePlacementGuide(unit: .mm))
                XCTAssertEqual(restored.centers.count, original.centers.count)
                for (a, b) in zip(original.centers, restored.centers) {
                    assertDistance(frame.world(a), centroid.world(b), accuracy: 1e-8)
                }
                for (field, name) in fields {
                    XCTAssertEqual(try XCTUnwrap(feature.expressions.first { $0.field == field }).formula.references(), [name])
                }
            }
        }
    }

    func testChangingHoleOriginKeepsUnconfiguredAndInvalidHiddenOrbitsEditable() throws {
        let frame = SketchFrame(.xy)
        let centroid = SketchFrame(origin: SIMD3(30, 20, 0), xDirection: frame.xDirection, yDirection: frame.yDirection)
        let body = BodyVersion(CADID(), CADID())
        var initial = ModelCommand(kind: .hole, target: body, amount: "")
        initial.hole = HoleCommandDraft(frame: frame, support: .face(body, "top"), unit: .mm)
        try initial.placeHole(at: SIMD3(42, 19, 0), unit: .mm)
        var firstUse = initial
        try firstUse.setHolePlacementOrigin(.faceCentroid, layoutFrame: centroid, unit: .mm)
        firstUse.setPatternKind(.circular, unit: .mm)
        XCTAssertEqual(try firstUse.dimensionValue(.patternCenterX, unit: .mm), 0)
        XCTAssertEqual(try firstUse.dimensionValue(.patternCenterY, unit: .mm), 0)

        initial.setPatternKind(.circular, unit: .mm)
        initial.circularCenterX = "unknown_length"
        initial.circularCenterY = "19 mm"
        initial.setPatternKind(.none, unit: .mm)
        try initial.setHolePlacementOrigin(.faceCentroid, layoutFrame: centroid, unit: .mm)
        initial.setPatternKind(.circular, unit: .mm)
        XCTAssertEqual(initial.circularCenterX, "unknown_length")
        XCTAssertEqual(try initial.dimensionValue(.patternCenterY, unit: .mm), -1)
    }

    @MainActor func testPausedNamedHoleOrbitRebuildsAndReopensAtTheSamePositions() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let pattern = try CircularCutPattern(count: 4, center: Point2(27, 18), sweep: 2 * .pi)
        let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
        let parameters = try HoleParameters(frame: top.frame, pitchCircle: pitch, diameter: 4, depth: .throughAll,
                                            circularPattern: pattern)
        let names: [(ModelInputError.Field, String, Int)] = [(.patternCenterX, "orbit_x", 27), (.patternCenterY, "orbit_y", 18),
                                                           (.pitchDiameter, "bolt_pitch", 20)]
        let expressions = try names.map { field, name, _ in
            FeatureExpression(field: field, formula: try ParameterFormula(name, unit: .mm))
        }
        let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], expressions: expressions)
        try await edit(history, editing: hole.id) { package in
            package.manifest.setParameters(try names.map { _, name, value in
                try DocumentParameter(name: name, kind: .length, formula: ParameterFormula("\(value) mm", unit: .mm))
            })
            package.manifest.features.append(hole)
        }
        func rimCenters(_ body: EvaluatedBody) -> [SIMD3<Double>] {
            let mesh = body.scene.mesh
            return mesh.circularEdges.compactMap { rim in
                let point = mesh.worldPoint(rim.center)
                return abs(rim.radius - 2) < 1e-8 && abs(point.z - 10) < 1e-8 ? point : nil
            }
        }
        let original = try firstBody(in: history), originalRims = rimCenters(original)
        XCTAssertEqual(originalRims.count, 4)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let beforeEditing = document.part.package.manifest
        document.editFeature(hole.id)
        await document.waitUntilIdle()
        await document.changeAndWait { $0.setPatternKind(.none, unit: .mm) }
        document.setHolePlacementOrigin(.faceCentroid)
        await document.waitUntilIdle()
        await document.changeAndWait { $0.setPatternKind(.circular, unit: .mm) }
        await document.previewAndAssert()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, beforeEditing)
        document.applyPreview()
        await document.waitUntilIdle()

        func check(_ part: PartEvaluation) throws {
            let body = try firstBody(in: part)
            XCTAssertEqual(body.id, original.id)
            XCTAssertEqual(body.scene.properties.volume, original.scene.properties.volume, accuracy: 1e-6)
            let rims = rimCenters(body)
            XCTAssertEqual(rims.count, originalRims.count)
            for reference in originalRims {
                XCTAssertTrue(rims.contains { simd_distance($0, reference) < 1e-8 }, "Missing rim at \(reference)")
            }
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            guard case .hole(let saved) = feature.parameters, case .circular(let orbit)? = saved.pattern else {
                return XCTFail("Expected the saved circular Hole.")
            }
            XCTAssertEqual(saved.placementOrigin, .faceCentroid)
            XCTAssertEqual(saved.pitchCircle, pitch)
            assertDistance(orbit.center, Point2(-3, -2), accuracy: 1e-8)
            for (field, name, _) in names {
                XCTAssertEqual(try XCTUnwrap(feature.expressions.first { $0.field == field }).formula.references(), [name])
            }
        }
        try check(document.part)
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Rebased Hole Orbit.maccad")
        defer { reopened.cancelOperations() }
        try check(reopened.part)
    }

    func testPitchCircleRejectsInvalidDimensions() {
        let invalid: [(diameter: Double, angle: Double, field: ModelInputError.Field)] = [
            (0, 0, .pitchDiameter), (100_001, 0, .pitchDiameter), (.infinity, 0, .pitchDiameter),
            (20, -2 * .pi - 0.001, .seedAngle), (20, 2 * .pi + 0.001, .seedAngle), (20, .nan, .seedAngle)
        ]
        for value in invalid {
            XCTAssertThrowsError(try HoleParameters.PitchCircle(diameter: value.diameter, seedAngle: value.angle)) {
                XCTAssertEqual(($0 as? ModelInputError)?.fields, [value.field])
            }
        }
    }

    @MainActor func testPitchCircleUsesWellSpacedSelectedRimsAfterClusteredPicks() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 60), origin: Point2(-30, -30), thickness: 6)
        let angles = [0.0, 0.03, 0.06, 2.1, 4.2], perturbation = 0.4 * SketchSolver.linearTolerance
        let centers = angles.enumerated().map { index, angle in
            (22 + (index == 1 ? perturbation : 0)) * Point2(cos(angle), sin(angle))
        }
        let outlier = Point2(-29.5, -29.5), holeRadius = 0.14
        let bores = (centers + [outlier]).map { SketchEntity(.circle(center: $0, radius: holeRadius)) }
        let sketch = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: bores))),
                                   inputs: [.datum(.xy)], to: history)
        try await append(.extrude(sketch.id, distance: 6, mode: .cut, extraInputs: [.target(stock.version)]), to: history)
        let document = try await openDocument(copyOf: history.current.package)
        let manifest = document.part.package.manifest, plate = try firstBody(in: document.part)
        let picks = try (centers + [outlier]).map {
            SceneDocument.Pick(kind: .edge, version: plate.version, key: try plate.holeRim(center: $0, height: 6, radius: holeRadius))
        }

        func settled() async throws -> MeasurementState {
            try await waitUntil { document.measurement != .ready && document.measurement != .working }
            return document.measurement
        }
        document.measurePitchCircle()
        for pick in picks.dropLast() { document.selectCurrent(pick, additive: true) }
        let reading = try await settled()
        guard case .pitchCircle(let circle) = reading else { return XCTFail("Expected a valid pitch circle, got \(reading).") }
        XCTAssertEqual(circle.diameter, 44, accuracy: 1e-8)
        assertDistance(circle.center, SIMD3(0, 0, 6), accuracy: 1e-8)
        XCTAssertEqual(circle.maximumDeviation, perturbation, accuracy: 1e-8)
        XCTAssertEqual(document.picks, Array(picks.dropLast()))
        XCTAssertEqual(document.viewportPitchCircle, circle)

        let extra = try XCTUnwrap(picks.last)
        document.selectCurrent(extra, additive: true)
        guard case .failed(let message) = try await settled() else {
            return XCTFail("The extra rim is outside the measured circle.")
        }
        XCTAssertTrue(message.contains("Rim 6"), message)
        document.selectCurrent(extra, additive: true)
        let repaired = try await settled()
        XCTAssertEqual(repaired, .pitchCircle(circle))
        XCTAssertEqual(document.part.package.manifest, manifest)
    }

    @MainActor func testHoleDepthKeepsAUniqueStockFaceThroughEditAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        func parameters(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let (through, hole) = try await addBody(.hole(try parameters(.throughAll)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let throughBottom = try await through.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 }
        let sketch = try await add(.sketch(.init(frame: throughBottom.frame, draft: SketchDraft())),
                             inputs: [.face(through.version, throughBottom.key)], to: history)
        let areaBefore = try await geometry.measure(through.scene.solid, key: throughBottom.key, kind: .area).0
        XCTAssertEqual(areaBefore, 2400 - 16 * .pi, accuracy: 1e-8)
        let blind = try await prepareEdit(history, editing: hole.id) { $0.manifest.features[2].parameters = .hole(try parameters(.blind(6))) }
        XCTAssertTrue(blind.downstreamProblems.isEmpty)
        XCTAssertEqual(blind.result.states[sketch.id], .valid)
        try history.commit(blind)
        let blindBody = try firstBody(in: history)
        XCTAssertEqual(blindBody.version, through.version)
        let areaAfter = try await geometry.measure(blindBody.scene.solid, key: throughBottom.key, kind: .area).0
        XCTAssertEqual(areaAfter, 2400, accuracy: 1e-8)
        history.undo()
        XCTAssertEqual(history.current.states[sketch.id], .valid)
        history.redo()
        XCTAssertEqual(history.current.states[sketch.id], .valid)
        let blindBottom = try await blindBody.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 }
        let secondSketch = try await add(.sketch(.init(frame: blindBottom.frame, draft: SketchDraft())),
                                   inputs: [.face(blindBody.version, blindBottom.key)], to: history)
        let restored = try await prepareEdit(history, editing: hole.id) { $0.manifest.features[2].parameters = .hole(try parameters(.throughAll)) }
        XCTAssertTrue(restored.downstreamProblems.isEmpty)
        XCTAssertEqual(restored.result.states[secondSketch.id], .valid)
        try history.commit(restored)
        let move = try await add(.transform(.init(translation: SIMD3(3, 4, 2))), inputs: [.target(through.version)], to: history)
        let movedVersion = try XCTUnwrap(history.current.bodies.first?.version), rotation = 0.25
        let (turned, turn) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, rotation), translation: SIMD3(7, -4, 3))),
                           inputs: [.target(movedVersion)], to: history)
        let turnedBottom = try await turned.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 }
        let movedSketch = try await add(.sketch(.init(frame: turnedBottom.frame, draft: SketchDraft())),
                                  inputs: [.face(turned.version, turnedBottom.key)], to: history)
        try await edit(history, editing: hole.id, checkDownstream: true) { $0.manifest.features[2].parameters = .hole(try parameters(.blind(6))) }
        let reopened = try await roundTrip(history, named: "Retained Stock Face.maccad")
        for feature in [sketch, secondSketch, movedSketch] {
            XCTAssertEqual(reopened.states[feature.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == feature.id }?.inputs, feature.inputs)
        }
        let reopenedBody = try firstBody(in: reopened)
        let (area, center) = try await geometry.measure(reopenedBody.scene.solid, key: turnedBottom.key, kind: .area)
        XCTAssertEqual(area, 2400, accuracy: 1e-8)
        assertVector(center, SIMD3(33 * cos(rotation) - 24 * sin(rotation) + 7, 33 * sin(rotation) + 24 * cos(rotation) - 4, 5), accuracy: 1e-8)
    }

    @MainActor func testTwoHoleRoleChangesKeepLegacySupportThroughMoveAndReopen() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 10)
        let stockTop = try await stock.topFace(at: 10, geometry: geometry)
        var drilled = stock
        for x in [15.0, 45.0] {
            let bottom = try await drilled.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-6 }
            let parameters = try HoleParameters(frame: bottom.frame, center: Point2(x, -20), diameter: 4, depth: .blind(8))
            let drill = try await add(.hole(parameters), inputs: [.target(drilled.version), .face(drilled.version, bottom.key)], to: history)
            drilled = try firstBody(in: history)
        }
        let (moved, move) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, 0.3), translation: SIMD3(3, 4, 2))),
                           inputs: [.target(drilled.version)], to: history)
        let top = try await moved.topFace(at: 12, geometry: geometry)
        // The earlier naming stream hashed both retained roles and the final transform.
        let legacyKey = ["retained", "retained", "modified"].reduce(stockTop.key) { key, role in
            let tuple = Data("[\"history\",\"\(role)\",[\"\(key)\"]]".utf8)
            return "shape/" + SHA256.hash(data: tuple).map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertNotEqual(legacyKey, top.key)
        XCTAssertEqual(moved.scene.mesh.preferredFaceReference(legacyKey), top.key)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 2, depth: .blind(1))
        let finish = try await add(.hole(parameters), inputs: [.target(moved.version), .face(moved.version, legacyKey)], to: history)
        let directory = try temporaryFolder()
        let file = directory.appendingPathComponent("Multiple Stock Face Revisions.maccad")
        let legacy = try await roundTrip(history, to: file)
        XCTAssertEqual(legacy.states[finish.id], .valid)
        XCTAssertEqual(legacy.package.manifest.features.last?.inputs, finish.inputs)
        history.open(legacy)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        document.editFeature(finish.id)
        await document.waitUntilIdle()
        XCTAssertEqual(document.command?.hole?.support, .face(moved.version, legacyKey))
        XCTAssertEqual(document.viewportSubshapePicks.map(\.key), [top.key])
        let intended = Point2(31, 20)
        document.selectCurrent(.init(kind: .face, version: moved.version, key: top.key, location: top.frame.world(intended)))
        try await waitUntil { !document.isPlacingHolePoint }
        let positioned = try XCTUnwrap(document.command?.hole)
        XCTAssertEqual(try positioned.dimensionValue(.centerX, unit: .mm), intended.x, accuracy: 1e-9)
        XCTAssertEqual(try positioned.dimensionValue(.centerY, unit: .mm), intended.y, accuracy: 1e-9)
        document.cancelEditing()
        let legacySupport = FeatureInput.face(moved.version, legacyKey)
        document.showSketch(.init(frame: top.frame, support: legacySupport))
        XCTAssertNotNil(document.sketch?.supportOutline)
        XCTAssertEqual(document.sketch?.support, legacySupport)
        document.cancelEditing()
        let thin = try await prepareFeatureEdit(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 6)) }
        let stableInputs: [FeatureInput] = [.target(moved.version), .face(moved.version, top.key)]
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, finish.inputs)
        XCTAssertTrue(thin.downstreamProblems.isEmpty)
        XCTAssertEqual(thin.result.states[finish.id], .valid)
        XCTAssertEqual(thin.result.package.manifest.features.last?.inputs, stableInputs)
        try history.commit(thin)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, finish.inputs)
        XCTAssertEqual(history.current.states[finish.id], .valid)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, stableInputs)
        let reopened = try await roundTrip(history, to: file)
        XCTAssertEqual(reopened.states[finish.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, stableInputs)
        let replayed = try XCTUnwrap(reopened.versions[moved.version])
        let (area, center) = try await geometry.measure(replayed.scene.solid, key: top.key, kind: .area)
        XCTAssertEqual(area, 2400 - 8 * .pi, accuracy: 1e-8)
        XCTAssertEqual(center.z, 8, accuracy: 1e-8)
    }

    @MainActor func testBooleanPocketKeepsToolDerivedFloorAfterTheToolHoleChangesDepth() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let toolProfile = try await add(Feature.rectSketch(Point2(15, 10), Point2(45, 30)), to: history)
        let toolExtrusion = try await add(Feature.extrude(toolProfile.id, distance: 7), to: history)
        let tool = try bodyFor(toolExtrusion.id, in: history)
        let lift = try await add(.transform(.init(translation: SIMD3(0, 0, 7))), inputs: [.target(tool.version)], to: history)
        let raised = try XCTUnwrap(history.current.bodies.first { $0.id == tool.id })
        let toolTop = try await raised.topFace(at: 14, geometry: geometry)
        func toolPassage(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: toolTop.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let passage = try await add(.hole(try toolPassage(.throughAll)), inputs: [.target(raised.version), .face(raised.version, toolTop.key)], to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first { $0.id == tool.id })
        let (cut, pocket) = try await addBody(.boolean(.cut), inputs: [.target(stock.version), .tool(drilled.version)], to: history)
        XCTAssertEqual(cut.id, stock.id)
        XCTAssertNil(history.current.active[tool.id])
        let floor = try await cut.topFace(at: 7, geometry: geometry)
        let firstArea = try await geometry.measure(cut.scene.solid, key: floor.key, kind: .area).0
        XCTAssertEqual(firstArea, 600 - 16 * .pi, accuracy: 1e-8)
        let sketch = try await add(.sketch(.init(frame: floor.frame, draft: SketchDraft())), inputs: [.face(cut.version, floor.key)], to: history)
        let floorHole = try await add(.hole(try .init(frame: floor.frame, center: Point2(20, 15), diameter: 2, depth: .blind(2))),
                                inputs: [.target(cut.version), .face(cut.version, floor.key)], to: history)
        let changed = try await prepareFeatureEdit(passage.id, in: history) { $0.parameters = .hole(try toolPassage(.blind(3))) }
        XCTAssertTrue(changed.downstreamProblems.isEmpty)
        assertValid(changed.result, sketch.id, floorHole.id)
        try history.commit(changed)
        let reopened = try await roundTrip(history, named: "Boolean Pocket Floor.maccad")
        for feature in [sketch, floorHole] {
            XCTAssertEqual(reopened.states[feature.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == feature.id }?.inputs, feature.inputs)
        }
        let replayedPocket = try XCTUnwrap(reopened.versions[cut.version])
        let replayedFloor = try await geometry.measure(replayedPocket.scene.solid, key: floor.key, kind: .area).0
        XCTAssertEqual(replayedFloor, 600, accuracy: 1e-8)
        let result = try firstBody(in: reopened)
        XCTAssertEqual(result.version, BodyVersion(stock.id, floorHole.id))
        XCTAssertEqual(result.scene.properties.volume, 22_200 - 2 * .pi, accuracy: 1e-8)
        let removedFloor = try await prepareFeatureEdit(pocket.id, in: history) { $0.parameters = .boolean(.union) }
        XCTAssertEqual(removedFloor.result.states[pocket.id], .valid)
        XCTAssertEqual(removedFloor.downstreamProblems.map(\.id), [sketch.id, floorHole.id])
        XCTAssertTrue(removedFloor.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
    }

    @MainActor func testStockFaceReferenceSurvivesFilletChamferAndSecondCut() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        func holeParameters(_ depth: HoleParameters.Depth) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(30, 20), diameter: 8, depth: depth)
        }
        let drill = try await add(.hole(try holeParameters(.throughAll)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        func stockEdge(_ body: EvaluatedBody, at height: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map { $0 + mesh.origin }
                guard let first = points.first, let last = points.last, simd_distance(first, last) > 59 else { return false }
                return points.allSatisfy { abs($0.z - height) < 1e-8 && abs($0.y) < 1e-8 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let drilled = try firstBody(in: history)
        let (rounded, fillet) = try await addBody(.fillet(0.6), inputs: [.target(drilled.version), .edge(drilled.version, try stockEdge(drilled, at: 10))], to: history)
        let (finished, chamfer) = try await addBody(.chamfer(0.5), inputs: [.target(rounded.version), .edge(rounded.version, try stockEdge(rounded, at: 0))], to: history)
        var pocket = SketchDraft()
        try pocket.positionedCircle(center: Point2(13, 15), radius: 2)
        let profile = try await add(Feature.sketch(pocket), to: history)
        let (cutBody, cut) = try await addBody(.extrude(.init(distance: 3, mode: .cut)), inputs: [.profile(profile.id), .target(finished.version)], to: history)
        let underside = try await cutBody.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-8 }
        var childDraft = SketchDraft()
        try childDraft.positionedCircle(center: Point2(12, -12), radius: 2)
        let child = try await add(.sketch(.init(frame: underside.frame, draft: childDraft)), inputs: [.face(cutBody.version, underside.key)], to: history)
        let before = try await geometry.measure(cutBody.scene.solid, key: underside.key, kind: .area).0
        XCTAssertEqual(before, 2370 - 20 * .pi, accuracy: 1e-8)
        let candidate = try await prepareEdit(history, editing: drill.id) { $0.manifest.features[2].parameters = .hole(try holeParameters(.blind(6))) }
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        assertValid(candidate.result, fillet.id, chamfer.id, cut.id, child.id)
        try history.commit(candidate)
        let reopened = try await roundTrip(history, named: "Finished Stock Face.maccad")
        XCTAssertEqual(reopened.states[child.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, child.inputs)
        let reopenedBody = try firstBody(in: reopened)
        let after = try await geometry.measure(reopenedBody.scene.solid, key: underside.key, kind: .area).0
        XCTAssertEqual(after, 2370 - 4 * .pi, accuracy: 1e-8)
        var slot = try SketchDraft.rectangle(Point2(28, -5), Point2(32, 45))
        let split = try await prepareFeatureEdit(profile.id, in: history) { $0.parameters = .sketch(.init(frame: SketchFrame(.xy), draft: slot)) }
        XCTAssertEqual(split.result.states[cut.id], .valid)
        guard case .blocked? = split.result.states[child.id] else { return XCTFail("A split stock face must stay ambiguous.") }
        XCTAssertEqual(split.downstreamProblems.map(\.id), [child.id])
    }

    @MainActor func testCutWithTwoStockFaceDescendantsKeepsSupportAmbiguous() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        var pocket = SketchDraft()
        try pocket.positionedCircle(center: Point2(30, 20), radius: 4)
        let profile = try await add(Feature.sketch(pocket), to: history)
        let (pocketed, cut) = try await addBody(.extrude(.init(distance: 4, mode: .cut)), inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let bottom = try await pocketed.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-7 }
        let sketch = try await add(.sketch(.init(frame: bottom.frame, draft: SketchDraft())), inputs: [.face(pocketed.version, bottom.key)], to: history)
        var slot = try SketchDraft.rectangle(Point2(28, -5), Point2(32, 45))
        let split = try await prepareEdit(history, editing: profile.id) { $0.manifest.features[2].parameters = .sketch(.init(frame: SketchFrame(.xy), draft: slot)) }
        XCTAssertEqual(split.result.states[cut.id], .valid)
        XCTAssertEqual(split.downstreamProblems.map(\.id), [sketch.id])
        guard case .blocked? = split.result.states[sketch.id] else { return XCTFail("A split stock face must stay ambiguous.") }
        XCTAssertEqual(try firstBody(in: split.result).scene.properties.volume, 24000 - 4 * 40 * 4, accuracy: 1e-8)
        XCTAssertEqual(history.current.states[sketch.id], .valid)
    }

    @MainActor func testCoincidentCircularExtrudeCutKeepsLegacyFloorAndReplaysPatternEdits() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let frame = SketchFrame(.xy), center = Point2(30, 20)
        let circleId = try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-9000-000000000051\"".utf8))
        let profile = Feature.sketch(SketchDraft(entities: [SketchEntity(.circle(center: center, radius: 5), id: circleId)
        ]))
        try await append(profile, to: history)
        let original = try CircularCutPattern(count: 2, center: center, sweep: .pi / 2)
        let (pocketed, cut) = try await addBody(.extrude(.init(distance: 6, mode: .cut, pattern: .circular(original))),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        XCTAssertEqual(pocketed.scene.properties.volume, 24_000 - 150 * .pi, accuracy: 1e-8)
        // Previous versions stored the one intact floor with both copied cap names.
        let oldFloor = "shape/1128120502d8e8167f12792cf60ec532f0b671ce9a2b10600c583d1fd9a64bad"
        let (area, location) = try await geometry.measure(pocketed.scene.solid, key: oldFloor, kind: .area)
        XCTAssertEqual(area, 25 * .pi, accuracy: 1e-8)
        XCTAssertEqual(location.z, 6, accuracy: 1e-8)
        let floorFrame = try await geometry.frame(of: oldFloor, on: pocketed.scene.solid)
        let layout = try await add(.sketch(.init(frame: floorFrame, draft: SketchDraft())), inputs: [.face(pocketed.version, oldFloor)], to: history)
        let directory = try temporaryFolder()
        history.open(try await roundTrip(history, in: directory, named: "Legacy Round Pattern.maccad"))
        XCTAssertEqual(history.current.states[layout.id], .valid)
        XCTAssertEqual(history.current.package.manifest.features.last?.inputs, layout.inputs)
        let seven = try CircularCutPattern(count: 7, center: center, sweep: 1e-6)
        try await editFeature(cut.id, in: history, checkDownstream: true) { $0.parameters = .extrude(.init(distance: 6, mode: .cut, pattern: .circular(seven))) }
        let revised = try firstBody(in: history)
        XCTAssertEqual(revised.scene.properties.volume, 24_000 - 150 * .pi, accuracy: 1e-8)
        XCTAssertEqual(Set(revised.scene.mesh.faceKeys).count, Set(pocketed.scene.mesh.faceKeys).count)
        XCTAssertEqual(history.current.states[layout.id], .valid)
        XCTAssertNotEqual(history.current.package.manifest.features.last?.inputs, layout.inputs)
        let reopened = try await roundTrip(history, in: directory, named: "Revised Round Pattern.maccad")
        XCTAssertEqual(reopened.states[layout.id], .valid)
        // Changing the same pattern to Through All removes the floor, but must
        // still cut exactly one through opening at this previously failing sweep.
        let through = try await prepareFeatureEdit(cut.id, in: history) {
            $0.parameters = .extrude(.init(distance: 6, mode: .cut, extent: .throughAll, pattern: .circular(seven)))
        }
        XCTAssertEqual(through.downstreamProblems.map(\.id), [layout.id])
        let pierced = try firstBody(in: through.result)
        XCTAssertEqual(pierced.scene.properties.volume, 24_000 - 250 * .pi, accuracy: 1e-8)
        _ = try pierced.holeRim(center: center, height: 0, radius: 5)
        _ = try pierced.holeRim(center: center, height: 10, radius: 5)
    }

    @MainActor func testCircularExtrudeCutCoalescesOnlyExactlyCenteredRoundProfiles() async throws {
        func patternedVolume(_ draft: SketchDraft, depth: Double, extent: ExtrudeParameters.Extent,
                             pattern: CircularCutPattern) async throws -> Double {
            let (history, stock, _) = try await makeStockHistory(thickness: 10)
            let profile = try await add(Feature.sketch(draft), to: history)
            let cut = try await add(.extrude(.init(distance: depth, mode: .cut, extent: extent, pattern: .circular(pattern))),
                              inputs: [.profile(profile.id), .target(stock.version)], to: history)
            return try firstBody(in: history).scene.properties.volume
        }
        let pivot = Point2(30, 20), offset = Point2(30.001, 20), smallOffset = SketchDraft.circleDraft(offset, radius: 5)
        let pair = try CircularCutPattern(count: 2, center: pivot, sweep: 2 * .pi), distance = 2 * (offset.x - pivot.x)
        let overlap = 50 * acos(distance / 10) - distance / 2 * sqrt(100 - distance * distance)
        let throughVolume = try await patternedVolume(smallOffset, depth: 1, extent: .throughAll, pattern: pair)
        XCTAssertEqual(throughVolume, 24_000 - 10 * (50 * .pi - overlap), accuracy: 1e-8)
        let mixed = SketchDraft(entities: [
            SketchEntity(.circle(center: pivot, radius: 5)), SketchEntity(.circle(center: pivot, radius: 2)),
            SketchEntity(.circle(center: Point2(14, 20), radius: 1))
        ])
        let four = try CircularCutPattern(count: 4, center: pivot, sweep: 2 * .pi)
        let pocketVolume = try await patternedVolume(mixed, depth: 6, extent: .distance, pattern: four)
        XCTAssertEqual(pocketVolume, 24_000 - 150 * .pi, accuracy: 1e-8)
    }

    @MainActor func testHolePatternReportsStockMissesWithoutFlaggingOverlaps() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let opening = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 10, depth: .throughAll)
        try await append(Feature(.hole(opening), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let opened = try firstBody(in: history)
        let face = try await opened.topFace(at: 10, geometry: geometry)
        let seed = Point2(10, 20)
        func drilling(_ pattern: CutPattern) throws -> Feature.Parameters {
            .hole(try HoleParameters(frame: face.frame, center: seed, diameter: 4, depth: .throughAll, pattern: pattern))
        }
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let patterned = try await add(try drilling(.rectangular(grid)),
                               inputs: [.target(opened.version), .face(opened.version, face.key)], to: history)
        let diagnostics = try XCTUnwrap(history.current.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(diagnostics.positionsWithoutMaterial, [2, 4])
        XCTAssertEqual(diagnostics.coincidentPositions, [])
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 24_000 - 330 * .pi, accuracy: 1e-8)
        let overlap = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 2, rowSpacing: 0)
        let revised = try await prepareFeatureEdit(patterned.id, in: history) { $0.parameters = try drilling(.rectangular(overlap)) }
        let overlapDiagnostics = try XCTUnwrap(revised.result.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(overlapDiagnostics.positionsWithoutMaterial, [])
        XCTAssertEqual(overlapDiagnostics.coincidentPositions, [])
        let pairOverlap = 8 * acos(0.5) - sqrt(12.0), expected = 24_000 - 10 * (37 * .pi - 2 * pairOverlap)
        XCTAssertEqual(try firstBody(in: revised.result).scene.properties.volume, expected, accuracy: 1e-8)
        let exact = try CircularCutPattern(count: 4, center: seed, sweep: 1e-6)
        let coalesced = try await prepareFeatureEdit(patterned.id, in: history) { $0.parameters = try drilling(.circular(exact)) }
        let circularDiagnostics = try XCTUnwrap(coalesced.result.patternCutDiagnostics[patterned.id])
        XCTAssertEqual(circularDiagnostics.positionsWithoutMaterial, [])
        XCTAssertEqual(circularDiagnostics.coincidentPositions, [2, 3, 4])
        XCTAssertEqual(try firstBody(in: coalesced.result).scene.properties.volume, 24_000 - 290 * .pi, accuracy: 1e-8)
        if case .hole(let hole) = try drilling(.circular(exact)) {
            let positions = HoleCutPositions(hole: hole, diagnostics: circularDiagnostics)
            XCTAssertEqual((1...4).map(positions.outcome), [.cut, .coincident, .coincident, .coincident])
            XCTAssertEqual(positions.cutCount, 1)
        } else { XCTFail("Expected a circular Hole.") }
        let reused = try await history.prepare(history.current.package)
        XCTAssertEqual(reused.result.patternCutDiagnostics[patterned.id], diagnostics)
        let reopened = try await history.prepareOpen(history.current.package)
        XCTAssertEqual(reopened.patternCutDiagnostics[patterned.id], diagnostics)

        let document = try await openDocument(copyOf: reopened.package)
        defer { document.cancelOperations() }
        document.editFeature(patterned.id)
        XCTAssertNil(document.currentHolePatternCuts)
        document.toggleHolePatternPosition(.rectangular(row: 1, column: 3))
        await document.previewAndAssert()
        let positions = try XCTUnwrap(document.currentHolePatternCuts)
        XCTAssertEqual(positions.cutCount, 1)
        XCTAssertEqual((1...4).map(positions.outcome), [.cut, .missed, .omitted, .missed])
        await document.changeAndWait { $0.patternColumns = "0" }
        XCTAssertNotNil(document.preview, "The previous solid can stay visible while the new count is invalid.")
        XCTAssertNil(document.currentHolePatternCuts, "An invalid draft must not report the previous pattern's outcomes.")
        XCTAssertFalse(document.canApplyPreview)
    }

    @MainActor func testRectangularHoleOmissionsKeepTheirRowsAndColumnsAcrossParametricReplay() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let grid = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: 20, rowSpacing: 20), seed = Point2(10, 10)
        func parameters(omitting omissions: Set<HolePatternPosition> = []) throws -> HoleParameters {
            try HoleParameters(frame: top.frame, center: seed, diameter: 4, depth: .throughAll,
                               pattern: .rectangular(grid), omittedPositions: omissions)
        }
        func columns(_ value: Int) throws -> DocumentParameter {
            try .init(name: "grid_columns", kind: .number, formula: ParameterFormula("\(value)", unit: .mm))
        }
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let expression = FeatureExpression(field: .columns, formula: try ParameterFormula("grid_columns", unit: .mm))
        let hole = Feature(.hole(try parameters()), inputs: inputs, expressions: [expression])
        try await self.edit(history, editing: hole.id) {
            $0.manifest.setParameters([try columns(3)])
            $0.manifest.features.append(hole)
        }
        let full = try firstBody(in: history), stockVolume = 19_200.0, boreVolume = 32 * Double.pi
        XCTAssertEqual(full.scene.properties.volume, stockVolume - 6 * boreVolume, accuracy: 1e-7)
        let retained = try full.holeRim(center: Point2(10, 30), height: 8)
        let omitted: Set<HolePatternPosition> = [.rectangular(row: 2, column: 2), .rectangular(row: 2, column: 3)]
        var edit = history.current.package
        let index = try XCTUnwrap(edit.manifest.features.firstIndex { $0.id == hole.id })
        edit.manifest.features[index].parameters = .hole(try parameters(omitting: omitted))
        try history.commit(try await history.prepare(edit, editing: hole.id))
        let sparse = try firstBody(in: history)
        XCTAssertEqual(sparse.version, full.version)
        XCTAssertEqual(sparse.scene.properties.volume, stockVolume - 4 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(try sparse.holeRim(center: Point2(10, 30), height: 8), retained)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [5, 6])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
        edit = history.current.package
        edit.manifest.setParameters([try columns(2)])
        try history.commit(try await history.prepare(edit))
        let narrow = try firstBody(in: history)
        XCTAssertEqual(narrow.scene.properties.volume, stockVolume - 3 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reopened = try await roundTrip(history, in: directory, named: "Dormant Grid Position.maccad")
        guard case .hole(let restored)? = reopened.package.manifest.features.first(where: { $0.id == hole.id })?.parameters else {
            return XCTFail("The saved rectangular hole pattern did not reopen.")
        }
        XCTAssertEqual(restored.omittedPositions, omitted)
        XCTAssertEqual(reopened.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        history.open(reopened)
        edit = history.current.package
        edit.manifest.setParameters([try columns(4)])
        try history.commit(try await history.prepare(edit))
        let wider = try firstBody(in: history)
        XCTAssertEqual(wider.version, full.version)
        XCTAssertEqual(wider.scene.properties.volume, stockVolume - 4 * boreVolume, accuracy: 1e-7)
        XCTAssertEqual(try wider.holeRim(center: Point2(10, 30), height: 8), retained)
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [6, 7])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [4, 8])
        history.undo()
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [4])
        history.redo()
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [6, 7])
    }

    @MainActor func testCircularHoleOmissionKeepsAngularPositionsAndPreviewsTheWholeCountersink() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let orbit = try CircularCutPattern(count: 4, center: Point2(30, 20), sweep: -2 * .pi)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(42, 20), diameter: 4,
                                            depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2),
                                            pattern: .circular(orbit))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let retained = try drilled.holeRim(center: Point2(30, 32), height: 0)
        let fullVolume = drilled.scene.properties.volume, position = HolePatternPosition.circular(instance: 2)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: directory, assertNoError: false)
        let baseline = document.part.package.manifest
        document.editFeature(hole.id)
        document.toggleHolePatternPosition(.circular(instance: 1))
        XCTAssertEqual(try document.command?.feature(unit: .mm).parameters, .hole(parameters))
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.toggleHolePatternPosition(position)
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody(), perHole = Double.pi * (32 + 32.0 / 3)
        XCTAssertEqual(preview.scene.properties.volume, fullVolume + perHole, accuracy: 1e-6)
        XCTAssertEqual(try preview.holeRim(center: Point2(30, 32), height: 0), retained)
        let mesh = preview.scene.mesh
        XCTAssertFalse(mesh.circularEdges.contains { circle in
            let world = mesh.worldPoint(circle.center)
            return abs(world.x - 30) < 1e-6 && abs(world.y - 8) < 1e-6
        })
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.applyPreview()
        XCTAssertEqual(document.part.active[stock.id], drilled.version)
        XCTAssertEqual(document.part.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        try await reopenSaved(document, in: directory, named: "Omitted Countersink.maccad")
        document.editFeature(hole.id)
        guard case .hole(let restored)? = try document.command?.feature(unit: .mm).parameters else {
            return XCTFail("The saved circular hole pattern did not reopen for editing.")
        }
        XCTAssertEqual(restored.omittedPositions, [position])
        document.toggleHolePatternPosition(position)
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(try document.firstPreviewBody().scene.properties.volume, fullVolume, accuracy: 1e-6)
        document.cancelOperations()
    }

    @MainActor func testBlindDrillPointsKeepTheBoreShoulderAndReplayThroughOmittedPatternPositions() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 16, geometry: service)
        let top = try await Self.topFace(of: stock, at: 16, geometry: service)
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let omitted = HolePatternPosition.rectangular(row: 1, column: 2), center = Point2(10, 20)
        let flat = try HoleParameters(frame: top.frame, center: center, diameter: 8, depth: .blind(8),
                                      entrance: .counterbore(diameter: 10, depth: 2), pattern: .rectangular(grid),
                                      omittedPositions: [omitted])
        let hole = Feature(.hole(flat), inputs: [.target(stock.version), .face(stock.version, top.key)])
        func angleParameter(_ degrees: Int) throws -> DocumentParameter {
            try .init(name: "point_angle", kind: .angle, formula: ParameterFormula("\(degrees) deg", unit: .mm))
        }
        try await edit(history, editing: hole.id) {
            $0.manifest.setParameters([try angleParameter(118)])
            $0.manifest.features.append(hole)
        }
        let baseline = try firstBody(in: history), mouth = try baseline.holeRim(center: center, height: 16, radius: 5)
        func volume(height: Double, tip: Double) -> Double {
            // The point adds one cone below the full-depth cylinder and its counterbore.
            2_400 * height - 2 * Double.pi * (16 * 8 + (25 - 16) * 2 + 16 * tip / 3)
        }
        func assertPointed(_ body: EvaluatedBody, height: Double, degrees: Double) async throws {
            let tip = 4 / tan(degrees * .pi / 360), shoulder = height - 8
            XCTAssertEqual(body.scene.properties.volume, volume(height: height, tip: tip), accuracy: 1e-7)
            for (z, area) in [(shoulder + 0.5, 2_400 - 32 * Double.pi), (shoulder - tip / 2, 2_400 - 8 * Double.pi),
                              (shoulder - tip - 0.25, 2_400)] {
                let section = try await service.section(of: body.scene.solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
                XCTAssertEqual(try XCTUnwrap(section).area, area, accuracy: 1e-6)
            }
            XCTAssertFalse(body.scene.mesh.circularEdges.contains { circle in
                let world = body.scene.mesh.worldPoint(circle.center)
                return abs(world.x - 25) < 1e-6 && abs(world.y - 20) < 1e-6
            })
        }
        XCTAssertEqual(baseline.scene.properties.volume, volume(height: 16, tip: 0), accuracy: 1e-7)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let document = try await openDocument(copyOf: history.current.package, geometry: service, recoveryRoot: directory, assertNoError: false)
        document.editFeature(hole.id)
        document.changeCommand { $0.hole?.usesDrillPoint = true; $0.hole?.drillPointAngle = "point_angle" }
        document.previewCommand()
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        XCTAssertEqual(try preview.holeRim(center: center, height: 16, radius: 5), mouth)
        try await assertPointed(preview, height: 16, degrees: 118)
        XCTAssertEqual(document.preview?.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        document.changeCommand { $0.hole?.drillPointAngle = "180 deg" }
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.drillPointAngle])
        XCTAssertEqual(document.previewBodies.first?.scene.properties.volume, preview.scene.properties.volume)
        document.changeCommand { $0.hole?.drillPointAngle = "point_angle" }
        for _ in 0..<500 where document.isWorking { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let authored = try XCTUnwrap(document.part.package.manifest.features.last)
        XCTAssertEqual(authored.expressions.map(\.field), [.drillPointAngle])
        guard case .hole(let pointed) = authored.parameters else { return XCTFail("The edited hole was not committed.") }
        let tip = 4 / tan(118 * Double.pi / 360)
        XCTAssertEqual(try XCTUnwrap(pointed.drillPointDepth), tip, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(pointed.totalBlindDepth), 8 + tip, accuracy: 1e-10)
        history.open(document.part)
        var edited = history.current.package
        edited.manifest.setParameters([try angleParameter(135)])
        let stockIndex = try XCTUnwrap(edited.manifest.features.firstIndex { $0.id == extrusion.id })
        edited.manifest.features[stockIndex].parameters = .extrude(.init(distance: 18))
        try history.commit(try await history.prepare(edited, editing: extrusion.id))
        let updated = try firstBody(in: history)
        XCTAssertEqual(updated.version, baseline.version)
        XCTAssertEqual(try updated.holeRim(center: center, height: 18, radius: 5), mouth)
        try await assertPointed(updated, height: 18, degrees: 135)
        let reopened = try await roundTrip(history, in: directory, named: "Pointed Pattern.maccad")
        try await assertPointed(try XCTUnwrap(reopened.bodies.first), height: 18, degrees: 135)
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions, authored.expressions)
        document.cancelOperations()
    }

    @MainActor func testHoleToFaceFollowsAnIndependentParallelEndFaceThroughReopen() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let entry = try await Self.topFace(of: stock, at: 16, geometry: service)
        var stopOutline = SketchDraft()
        try stopOutline.rectangle(Point2(66, 9), Point2(82, 31))
        let stopSketch = Feature.sketch(stopOutline), stopExtrusion = Feature.extrude(stopSketch.id, distance: 6)
        try await append([stopSketch, stopExtrusion], to: history)
        let stop = try bodyFor(stopExtrusion.id, in: history)
        let end = try await Self.topFace(of: stop, at: 6, geometry: service)
        let center = Point2(30, 20), opening: [FeatureInput] = [.target(stock.version), .face(stock.version, entry.key)]
        let parameters = try HoleParameters(frame: entry.frame, center: center, diameter: 8, depth: .toFace,
                                            entrance: .counterbore(diameter: 12, depth: 2))
        let hole = try await add(.hole(parameters), inputs: opening + [.face(stop.version, end.key)], to: history)
        let boreVersion = BodyVersion(stock.id, hole.id), active = [stock.id: boreVersion, stop.id: stop.version]
        let original = try XCTUnwrap(history.current.versions[boreVersion])
        let floor = try await Self.topFace(of: original, at: 6, geometry: service)
        let rim = try original.holeRim(center: center, height: 16, radius: 6)
        XCTAssertEqual(original.scene.properties.volume, 38_400 - 200 * .pi, accuracy: 1e-7)
        XCTAssertEqual(history.current.active, active)
        let retainedStop = try XCTUnwrap(history.current.versions[stop.version])
        XCTAssertEqual(retainedStop.scene.properties.volume, stop.scene.properties.volume, accuracy: 1e-9)
        var resized = history.current.package
        let stopIndex = try XCTUnwrap(resized.manifest.features.firstIndex { $0.id == stopExtrusion.id })
        resized.manifest.features[stopIndex].parameters = .extrude(.init(distance: 9))
        let edit = try await history.prepare(resized, editing: stopExtrusion.id)
        XCTAssertTrue(edit.downstreamProblems.isEmpty, edit.downstreamProblems.map(\.message).joined(separator: "\n"))
        try history.commit(edit)
        let rebuilt = try XCTUnwrap(history.current.versions[boreVersion])
        let movedFloor = try await service.plane(ofFace: floor.key, on: rebuilt.scene.solid)
        XCTAssertEqual(movedFloor.origin.z, 9, accuracy: 1e-8)
        XCTAssertEqual(rebuilt.scene.properties.volume, 38_400 - 152 * .pi, accuracy: 1e-7)
        XCTAssertEqual(try rebuilt.holeRim(center: center, height: 16, radius: 6), rim)
        XCTAssertEqual(history.current.active, active)
        history.undo()
        XCTAssertEqual(history.current.versions[boreVersion]?.scene.properties.volume, original.scene.properties.volume)
        history.redo()
        XCTAssertEqual(history.current.versions[boreVersion]?.scene.properties.volume, rebuilt.scene.properties.volume)
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reopened = try await roundTrip(history, in: directory, named: "Hole End Face.maccad")
        XCTAssertEqual(reopened.active, active)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, hole.inputs)
        XCTAssertEqual(reopened.package.manifest.features.last?.parameters, .hole(parameters))
        XCTAssertEqual(try XCTUnwrap(reopened.versions[boreVersion]).scene.properties.volume,
                       rebuilt.scene.properties.volume, accuracy: 1e-7)
        var suppressed = history.current.package
        suppressed.manifest.features[stopIndex].enabled = false
        let blocked = try await history.prepare(suppressed, deletingOrSuppressing: stopExtrusion.id)
        XCTAssertEqual(blocked.result.active[stock.id], stock.version)
        XCTAssertEqual(blocked.result.geometryFailures[hole.id]?.kind, .reference)
        XCTAssertEqual(blocked.result.blockedInput(for: hole.id)?.fields, [.endFace])
        XCTAssertTrue(blocked.downstreamProblems.contains { $0.id == hole.id })
    }

    @MainActor func testHolePatternTerminatesOnTheSameObliquePlaneAtEveryIncludedPosition() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let entry = try await Self.topFace(of: stock, at: 16, geometry: service)
        var stopOutline = SketchDraft()
        try stopOutline.rectangle(Point2(68, 10), Point2(74, 24))
        let stopSketch = Feature.sketch(stopOutline), stopExtrusion = Feature.extrude(stopSketch.id, distance: 2)
        try await append([stopSketch, stopExtrusion], to: history)
        let stopBlank = try bodyFor(stopExtrusion.id, in: history), angle = -atan(0.2)
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, 4 - 2 / cos(angle)))
        let moved = try await add(.transform(tilt), inputs: [.target(stopBlank.version)], to: history)
        let stop = try XCTUnwrap(history.current.versions[BodyVersion(stopBlank.id, moved.id)])
        let normal = SIMD3(sin(angle), 0, cos(angle))
        let end = try await Self.planarFace(of: stop, geometry: service) { simd_distance($0.normal, normal) < 1e-8 }
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let omitted = HolePatternPosition.rectangular(row: 1, column: 2)
        func holeParameters(omissions: Set<HolePatternPosition>) throws -> HoleParameters {
            try HoleParameters(frame: entry.frame, center: Point2(10, 20), diameter: 8, depth: .toFace,
                               entrance: .counterbore(diameter: 12, depth: 2), pattern: .rectangular(grid),
                               omittedPositions: omissions)
        }
        let hole = try await add(.hole(try holeParameters(omissions: [omitted])),
                           inputs: [.target(stock.version), .face(stock.version, entry.key), .face(stop.version, end.key)], to: history)
        let version = BodyVersion(stock.id, hole.id), bored = try XCTUnwrap(history.current.versions[version])
        XCTAssertEqual(bored.scene.properties.volume, 38_400 - 304 * .pi, accuracy: 1e-6)
        XCTAssertEqual(history.current.active, [stock.id: version, stop.id: stop.version])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
        XCTAssertEqual(history.current.patternCutDiagnostics[hole.id]?.positionsWithoutMaterial, [])
        let mesh = bored.scene.mesh
        var floors: [(area: Double, center: SIMD3<Double>)] = []
        for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
            let plane = try await service.plane(ofFace: key, on: bored.scene.solid)
            if simd_distance(plane.normal, normal) < 1e-8 {
                let (area, center) = try await service.measure(bored.scene.solid, key: key, kind: .area)
                floors.append((area, center))
            }
        }
        XCTAssertEqual(floors.count, 2)
        for (x, floor) in zip([10.0, 40.0], floors.sorted { $0.center.x < $1.center.x }) {
            assertDistance(floor.center, SIMD3(x, 20, 4 + 0.2 * x), accuracy: 1e-7)
            XCTAssertEqual(floor.area, 16 * .pi * sqrt(1.04), accuracy: 1e-7)
        }
        var raised = history.current.package
        let moveIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == moved.id })
        raised.manifest.features[moveIndex].parameters =
            .transform(.init(rotation: tilt.rotation, translation: tilt.translation + SIMD3(0, 0, 2)))
        let invalid = try await history.prepare(raised, editing: moved.id)
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.kind, .invalidInput)
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.fields, [.endFace])
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.inputIndex, 2)
        let message = try XCTUnwrap(invalid.result.geometryFailures[hole.id]?.message)
        XCTAssertTrue(message.hasPrefix("Column 3, Row 1:"), message)
        XCTAssertTrue(invalid.downstreamProblems.contains { $0.id == hole.id })
        XCTAssertTrue(history.current.versions[version]?.scene.solid === bored.scene.solid)
        // The third position no longer has room for its counterbore, but the seed still reaches the face.
        let holeIndex = try XCTUnwrap(raised.manifest.features.firstIndex { $0.id == hole.id })
        let third = HolePatternPosition.rectangular(row: 1, column: 3)
        raised.manifest.features[holeIndex].parameters = .hole(try holeParameters(omissions: [omitted, third]))
        let repaired = try await history.prepare(raised, editing: moved.id)
        XCTAssertTrue(repaired.downstreamProblems.isEmpty, repaired.downstreamProblems.map(\.message).joined(separator: "\n"))
        XCTAssertEqual(try XCTUnwrap(repaired.result.versions[version]).scene.properties.volume, 38_400 - 168 * .pi, accuracy: 1e-6)
        XCTAssertEqual(repaired.result.patternCutDiagnostics[hole.id]?.omittedPositions, [2, 3])
    }

    @MainActor func testHoleToFaceEndOffsetReplaysObliquePatternAndRetainsTheLastValidPreview() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: service)
        let entry = try await Self.topFace(of: stock, at: 16, geometry: service)
        let stopSketch = try await add(Feature.rectSketch(Point2(68, 10), Point2(74, 24)), to: history)
        let stopExtrusion = try await add(Feature.extrude(stopSketch.id, distance: 2), to: history)
        let stopBlank = try bodyFor(stopExtrusion.id, in: history)
        let angle = -atan(0.2), normal = SIMD3(sin(angle), 0, cos(angle))
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, 4 - 2 / cos(angle)))
        let moved = try await add(.transform(tilt), inputs: [.target(stopBlank.version)], to: history)
        let stop = try bodyFor(moved.id, in: history)
        let end = try await Self.planarFace(of: stop, geometry: service) { simd_distance($0.normal, normal) < 1e-8 }
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let center = Point2(10, 20), omitted = HolePatternPosition.rectangular(row: 1, column: 2)
        let parameters = try HoleParameters(frame: entry.frame, center: center, diameter: 8, depth: .toFace,
                                            entrance: .counterbore(diameter: 12, depth: 2), pattern: .rectangular(grid),
                                            omittedPositions: [omitted])
        let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, entry.key), .face(stop.version, end.key)]
        let hole = try await add(.hole(parameters), inputs: inputs, to: history)
        let version = BodyVersion(stock.id, hole.id)

        func allowance(_ value: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "floor_allowance", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([allowance(0.5)], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let committed = document.part.package.manifest
        let original = try XCTUnwrap(document.part.versions[version])
        let rim = try original.holeRim(center: center, height: 16, radius: 6)
        document.editFeature(hole.id)
        let command = try XCTUnwrap(document.command)
        let offset = try XCTUnwrap(ModelNumericInput(.endOffset, for: command, sketchSpace: .datum))

        func check(_ part: PartEvaluation, offset value: Double) async throws {
            let body = try XCTUnwrap(part.versions[version])
            let shiftZ = value / normal.z
            let expectedVolume = 38_400.0 - (304 - 32 * shiftZ) * .pi
            XCTAssertEqual(part.active, [stock.id: version, stop.id: stop.version])
            XCTAssertEqual(part.patternCutDiagnostics[hole.id]?.omittedPositions, [2])
            XCTAssertEqual(body.scene.properties.volume, expectedVolume, accuracy: 1e-6)
            XCTAssertEqual(try body.holeRim(center: center, height: 16, radius: 6), rim)
            let plane = try XCTUnwrap(part.holeEndPlanes[hole.id])
            XCTAssertEqual(simd_dot(plane.origin - end.frame.origin, normal), value, accuracy: 1e-8)
            let mesh = body.scene.mesh
            var floors: [(area: Double, center: SIMD3<Double>)] = []
            for key in mesh.planarFaceKeys.compactMap({ mesh.faceReferences[$0] }) {
                let face = try await service.plane(ofFace: key, on: body.scene.solid)
                if simd_distance(face.normal, normal) < 1e-8 {
                    floors.append(try await service.measure(body.scene.solid, key: key, kind: .area))
                }
            }
            XCTAssertEqual(floors.count, 2)
            for (x, floor) in zip([10.0, 40.0], floors.sorted { $0.center.x < $1.center.x }) {
                assertDistance(floor.center, SIMD3(x, 20, 4 + 0.2 * x + shiftZ), accuracy: 1e-7)
                XCTAssertEqual(floor.area, 16 * .pi / normal.z, accuracy: 1e-7)
            }
            let feature = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            XCTAssertEqual(feature.inputs, inputs)
            XCTAssertEqual(feature.expressions.map(\.field), [.endOffset])
            guard case .hole(let solved) = feature.parameters else { return XCTFail("Expected a Hole.") }
            XCTAssertEqual(solved.endOffset, value)
        }

        await document.previewCommand { offset.setText("floor_allowance", in: &$0) }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let valid = try XCTUnwrap(document.preview)
        try await check(valid.result, offset: 0.5)
        await document.changeAndWait { offset.setText("2 mm", in: &$0) }
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.fields, [.endFace, .endOffset])
        XCTAssertTrue(document.inputIssue?.message.hasPrefix("Column 3, Row 1:") == true)
        XCTAssertTrue(document.previewBodies.first { $0.version == version }?.scene.solid === valid.result.versions[version]?.scene.solid)
        XCTAssertEqual(document.part.package.manifest, committed)
        await document.changeAndApply { offset.setText("floor_allowance", in: &$0) }
        history.open(document.part)

        let invalid = try await prepareEdit(history) { $0.manifest.setParameters([try allowance(2)]) }
        XCTAssertEqual(invalid.result.geometryFailures[hole.id]?.inputIndex, 2)
        try await setParameters([allowance(-1.25)], in: history, checkDownstream: true)
        try await check(history.current, offset: -1.25)
        history.undo()
        try await check(history.current, offset: 0.5)
        history.redo()
        let reopened = try await roundTrip(history, named: "Oblique Hole End Offset.maccad")
        try await check(reopened, offset: -1.25)
    }

    @MainActor func testHolePatternCopyOnExistingBoreReportsAMissAndKeepsTheChamfer() async throws {
        let radius = 2.0, boreCenter = Point2(31, 20), seed = Point2(1, 20), chamferSize = 0.2
        func areaInsidePlate(radius: Double) -> Double {
            let outside = radius * radius * acos(1 / radius) - sqrt(radius * radius - 1)
            return .pi * radius * radius - outside
        }
        for circular in [false, true] {
            let (history, stock, _) = try await makeStockHistory(thickness: 10)
            let firstSupport = try await stock.topFace(at: 10, geometry: geometry)
            let prior = try await add(.hole(try HoleParameters(frame: firstSupport.frame, center: boreCenter, diameter: 4, depth: .throughAll)),
                                inputs: [.target(stock.version), .face(stock.version, firstSupport.key)], to: history)
            let opened = try firstBody(in: history)
            let support = try await opened.topFace(at: 10, geometry: geometry)
            func parameters(spacing: Double, entrance: HoleParameters.Entrance = .standard) throws -> HoleParameters {
                let pattern: CutPattern = if circular {
                    .circular(try .init(count: 2, center: seed + Point2(spacing / 2, 0), sweep: .pi))
                } else { .rectangular(try .init(columns: 2, rows: 1, columnSpacing: spacing, rowSpacing: 0)) }
                return try HoleParameters(frame: support.frame, center: seed, diameter: 4, depth: .throughAll,
                                          entrance: entrance, pattern: pattern)
            }
            let (original, pattern) = try await addBody(.hole(try parameters(spacing: 25)),
                                  inputs: [.target(opened.version), .face(opened.version, support.key)], to: history)
            let key = try original.holeRim(center: boreCenter, height: 10)
            let chamfer = try await add(.chamfer(chamferSize), inputs: [.target(original.version), .edge(original.version, key)], to: history)
            let candidate = try await prepareEdit(history, editing: pattern.id) { $0.manifest.features[3].parameters = .hole(try parameters(spacing: 30)) }
            XCTAssertTrue(candidate.downstreamProblems.isEmpty)
            XCTAssertEqual(candidate.result.states[chamfer.id], .valid)
            let diagnostics = try XCTUnwrap(candidate.result.patternCutDiagnostics[pattern.id])
            XCTAssertEqual(diagnostics.positionsWithoutMaterial, [2])
            XCTAssertTrue(diagnostics.coincidentPositions.isEmpty)
            let drilled = try XCTUnwrap(candidate.result.versions[original.version])
            let expected = 24_000 - 10 * (4 * .pi + areaInsidePlate(radius: radius))
            XCTAssertEqual(drilled.scene.properties.volume, expected, accuracy: 1e-8)
            let rim = try await geometry.measure(drilled.scene.solid, key: key, kind: .length)
            XCTAssertEqual(rim.0, 2 * .pi * radius, accuracy: 1e-8)
            let chamferVolume = .pi * chamferSize * chamferSize * (radius + chamferSize / 3)
            XCTAssertEqual(try firstBody(in: candidate.result).scene.properties.volume, expected - chamferVolume, accuracy: 1e-8)
            try history.commit(candidate)
            let manifest = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(history.current.package.manifest))
            let replayed = try await history.prepareOpen(PartPackage(manifest: manifest))
            XCTAssertEqual(replayed.states[chamfer.id], .valid)
            XCTAssertEqual(replayed.package.manifest.features.last?.inputs, chamfer.inputs)
            XCTAssertEqual(replayed.patternCutDiagnostics[pattern.id], diagnostics)
            // Reusing the shaft removes no material at the copied position,
            // but a wider entrance at that position must still cut an annulus.
            let seated = try await prepareEdit(history, editing: pattern.id) { $0.manifest.features[3].parameters = .hole(try parameters(spacing: 30, entrance: .counterbore(diameter: 8, depth: 2))) }
            let seatedStock = try XCTUnwrap(seated.result.versions[original.version])
            let enlargedSeed = 8 * areaInsidePlate(radius: radius) + 2 * areaInsidePlate(radius: 4)
            XCTAssertEqual(seatedStock.scene.properties.volume, 24_000 - 40 * .pi - enlargedSeed - 24 * .pi, accuracy: 1e-8)
            XCTAssertEqual(seated.result.patternCutDiagnostics[pattern.id]?.positionsWithoutMaterial, [])
            XCTAssertEqual(seated.result.states[chamfer.id], .blocked("A selected edge is missing or ambiguous."))
        }
    }

    @MainActor func testLegacyRemappedDuplicateHoleReferencesSurviveOnColdReplay() async throws {
        let history = makeHistory()
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let fixtures = [("legacy-duplicate-hole-rim.maccad", 23_772.980276692295),
                        ("legacy-duplicate-hole-floor.maccad", 23_886.619990842493)]
        for (fixture, volume) in fixtures {
            let file = directory.appendingPathComponent(fixture).appendingPathComponent("manifest.json")
            let manifest = try JSONDecoder().decode(PartManifest.self, from: Data(contentsOf: file))
            let dependent = try XCTUnwrap(manifest.features.last)
            let result = try await history.prepareOpen(PartPackage(manifest: manifest))
            XCTAssertEqual(result.states[dependent.id], .valid)
            XCTAssertEqual(result.package.manifest.features.last?.inputs, dependent.inputs)
            XCTAssertEqual(try firstBody(in: result).scene.properties.volume, volume, accuracy: 1e-8)
            let pattern = manifest.features[3]
            XCTAssertEqual(result.patternCutDiagnostics[pattern.id]?.positionsWithoutMaterial, [2])
            if case .face(let stock, let key) = dependent.inputs.first {
                let floor = try XCTUnwrap(result.versions[stock])
                let reading = try await geometry.measure(floor.scene.solid, key: key, kind: .area)
                XCTAssertEqual(reading.0, 4 * .pi, accuracy: 1e-8)
                XCTAssertEqual(reading.1.z, 5, accuracy: 1e-8)
            }
        }
    }

    @MainActor func testExtrudeCutPatternOnlyReportsAMissWhenEveryProfileMisses() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let bore = try HoleParameters(frame: top.frame, center: Point2(31, 20), diameter: 4, depth: .throughAll)
        try await append(Feature(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let opened = try firstBody(in: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let clippedSeedVolume = 10 * (4 * .pi - (4 * acos(0.5) - sqrt(3.0)))
        for (extraProfileX, cuts) in [(28.0, 2), (35.0, 1)] {
            var draft = SketchDraft()
            try draft.positionedCircle(center: Point2(1, 20), radius: 2)
            try draft.positionedCircle(center: Point2(extraProfileX, 35), radius: 1)
            let sketch = try await add(Feature.sketch(draft), to: history)
            let sweep = ExtrudeParameters(distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))
            let cut = try await add(.extrude(sweep), inputs: [.profile(sketch.id), .target(opened.version)], to: history)
            let diagnostics = history.current.patternCutDiagnostics[cut.id]
            XCTAssertEqual(diagnostics?.positionsWithoutMaterial, cuts == 2 ? [] : [2])
            let expected = opened.scene.properties.volume - clippedSeedVolume - Double(cuts) * 10 * .pi
            XCTAssertEqual(try firstBody(in: history).scene.properties.volume, expected, accuracy: 1e-8)
            history.undo()
            history.undo()
        }
    }

    @MainActor func testThroughHolePatternsRejectAZeroThicknessJunction() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 5)
        let top = try await stock.topFace(at: 5, geometry: geometry)
        let seed = Point2(12, 10), committed = history.current.package, overlapArea = 8 * acos(0.75) - 1.5 * sqrt(7.0)
        for spacing in [3.0, 4.0, 5.0] {
            let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: spacing, rowSpacing: 0)
            let circle = try CircularCutPattern(count: 2, center: seed + Point2(spacing / 2, 0), sweep: 2 * .pi)
            for pattern in [CutPattern.rectangular(grid), .circular(circle)] {
                let parameters = try HoleParameters(frame: top.frame, center: seed, diameter: 4, depth: .throughAll, pattern: pattern)
                let hole = Feature(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)])
                var candidate = committed
                candidate.manifest.features.append(hole)
                if spacing == 4 {
                    try await assertGeometryFailure("Two through holes sharing only a tangent edge leave non-manifold stock.") {
                        _ = try await history.prepare(candidate, editing: hole.id)
                    } verify: { failure in
                        XCTAssertEqual(failure.kind, .invalidShape)
                        XCTAssertTrue(failure.message.contains("zero-thickness edge"), failure.message)
                    }
                    XCTAssertEqual(history.current.package.manifest, committed.manifest)
                    XCTAssertTrue(history.current.bodies.first?.scene.solid === stock.scene.solid)
                } else {
                    let edit = try await history.prepare(candidate, editing: hole.id)
                    let result = try firstBody(in: edit.result)
                    let expected = 12_000 - 5 * (8 * .pi - (spacing < 4 ? overlapArea : 0))
                    assertSolid(result.scene.properties, volume: expected, volumeAccuracy: 1e-8)
                }
            }
        }
    }

    @MainActor func testExtrudeCutPatternTestsTheWholeFootprintAtEachPosition() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(8, 10), radius: 2)),
            SketchEntity(.circle(center: Point2(24, 30), radius: 3))
        ])
        let profile = try await add(Feature.sketch(draft), to: history)
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let cut = try await add(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .rectangular(grid))),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let diagnostics = try XCTUnwrap(history.current.patternCutDiagnostics[cut.id])
        XCTAssertEqual(diagnostics.positionsWithoutMaterial, [4])
        XCTAssertEqual(diagnostics.coincidentPositions, [])
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 24_000 - 300 * .pi, accuracy: 1e-8)
    }

    @MainActor func testTinyPartialSweepCutsBothOffsetCircularPositions() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let draft = SketchDraft(entities: [SketchEntity(.circle(center: Point2(40, 20), radius: 5))])
        let profile = try await add(Feature.sketch(draft), to: history)
        func parameters(_ sweep: Double) throws -> Feature.Parameters {
            let pattern = try CircularCutPattern(count: 2, center: Point2(30, 20), sweep: sweep)
            return .extrude(.init(distance: 1, mode: .cut, extent: .throughAll, pattern: .circular(pattern)))
        }
        let (original, cut) = try await addBody(try parameters(0.02), inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let top = try await original.topFace(at: 10, geometry: geometry)
        let layout = try await add(.sketch(.init(frame: top.frame, draft: SketchDraft())), inputs: [.face(original.version, top.key)], to: history)
        for sweep in [0.0001, -0.0001] {
            let candidate = try await prepareFeatureEdit(cut.id, in: history) { $0.parameters = try parameters(sweep) }
            XCTAssertTrue(candidate.downstreamProblems.isEmpty)
            let cutBody = try firstBody(in: candidate.result)
            XCTAssertEqual(cutBody.scene.properties.solidCount, 1)
            let separation = 20 * sin(abs(sweep) / 2)
            let overlap = 50 * acos(separation / 10) - separation / 2 * sqrt(100 - separation * separation)
            XCTAssertEqual(cutBody.scene.properties.volume, 24_000 - 10 * (50 * .pi - overlap), accuracy: 1e-8)
            let topArea = try await geometry.measure(cutBody.scene.solid, key: top.key, kind: .area).0
            XCTAssertEqual(topArea, 2_400 - (50 * .pi - overlap), accuracy: 1e-8)
            try history.commit(candidate)
            XCTAssertEqual(history.current.states[layout.id], .valid)
        }
    }

    @MainActor func testCoincidentCircularHoleCutsExactlyOnceWithoutLosingSmallOffsets() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let center = Point2(30, 20), inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
        let radius = 5.0, entranceRadius = 7.5, seat = 2.0, angle = 2 * atan((entranceRadius - radius) / seat)
        let counterbore = seat * (entranceRadius * entranceRadius - radius * radius)
        let countersink = seat * ((entranceRadius * entranceRadius + entranceRadius * radius + radius * radius) / 3 - radius * radius)
        let entrances: [(HoleParameters.Entrance, Double)] = [(.standard, 0), (.counterbore(diameter: 15, depth: seat), counterbore),
                                                              (.countersink(diameter: 15, angle: angle), countersink)]
        let coincident = try CircularCutPattern(count: 7, center: center, sweep: 1e-6)
        for (entrance, extraVolumeOverPi) in entrances {
            let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .throughAll,
                                                entrance: entrance, pattern: .circular(coincident))
            let hole = Feature(.hole(parameters), inputs: inputs)
            var package = history.current.package
            package.manifest.features.append(hole)
            let candidate = try await history.prepare(package, editing: hole.id)
            let cut = try firstBody(in: candidate.result)
            assertSolid(cut.scene.properties, volume: 24_000 - .pi * (250 + extraVolumeOverPi), volumeAccuracy: 1e-8)
            XCTAssertEqual(candidate.result.package.manifest.features.last?.parameters, .hole(parameters))
        }
        let pivot = Point2(30.0005, 20), orbit = try CircularCutPattern(count: 2, center: pivot, sweep: 2 * .pi)
        let smallOffset = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .throughAll, pattern: .circular(orbit))
        let shifted = try await add(.hole(smallOffset), inputs: inputs, to: history)
        let distance = 2 * (pivot.x - center.x), intersection = 2 * radius * radius * acos(distance / (2 * radius))
            - (distance / 2) * sqrt(4 * radius * radius - distance * distance)
        let bothVolumes = 10 * (2 * .pi * radius * radius - intersection), result = try firstBody(in: history)
        XCTAssertEqual(result.scene.properties.volume, 24_000 - bothVolumes, accuracy: 1e-8)
    }

    @MainActor func testCoincidentCounterboreReplaysLegacyFloorAndSeatReferencesThroughPatternEdit() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let center = Point2(30, 20)
        let id = try JSONDecoder().decode(CADID.self, from: Data("\"00000000-0000-4000-9000-000000000042\"".utf8))
        let original = try CircularCutPattern(count: 2, center: center, sweep: 2 * .pi)
        let entrance = HoleParameters.Entrance.counterbore(diameter: 15, depth: 2)
        let parameters = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .blind(6),
                                            entrance: entrance, pattern: .circular(original))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)], id: id, to: history)
        // Face references captured from OCCT's original two coincident Boolean tools.
        let faces = [("shape/f9c74157527f4e8ed6999cb6674f927e12674e7143c155ac9a83dcb074ef623b", 4.0, 25 * Double.pi),
            ("shape/e86fb78b254bb213bf1392505d912e8d299f0dc2b904630a8af89c72fd6a069f", 8.0, 31.25 * Double.pi)
        ]
        var dependents: [Feature] = []
        for (key, height, area) in faces {
            let (measured, centroid) = try await geometry.measure(drilled.scene.solid, key: key, kind: .area)
            XCTAssertEqual(measured, area, accuracy: 1e-8)
            XCTAssertEqual(centroid.z, height, accuracy: 1e-8)
            let support = try await geometry.frame(of: key, on: drilled.scene.solid)
            var draft = try SketchDraft.rectangle(Point2(30, 20), Point2(31, 21))
            let sketch = try await add(.sketch(.init(frame: support, draft: draft)), inputs: [.face(drilled.version, key)], to: history)
            dependents.append(sketch)
        }
        history.open(try await roundTrip(history, named: "Legacy Coincident Counterbore.maccad"))
        for dependent in dependents { XCTAssertEqual(history.current.states[dependent.id], .valid) }
        let committed = history.current.package
        let changedPattern = try CircularCutPattern(count: 7, center: center, sweep: -1e-6)
        let changed = try HoleParameters(frame: top.frame, center: center, diameter: 10, depth: .blind(6),
                                         entrance: entrance, pattern: .circular(changedPattern))
        var edit = committed
        edit.manifest.features[2].parameters = .hole(changed)
        let candidate = try await history.prepare(edit, editing: hole.id)
        XCTAssertTrue(candidate.downstreamProblems.isEmpty)
        XCTAssertEqual(history.current.package.manifest, committed.manifest)
        try history.commit(candidate)
        XCTAssertEqual(history.current.package.manifest.features[2].parameters, .hole(changed))
        let revised = try firstBody(in: history)
        XCTAssertEqual(revised.scene.properties.volume, 24_000 - 212.5 * .pi, accuracy: 1e-8)
        XCTAssertEqual(revised.version, drilled.version)
        for (index, dependent) in dependents.enumerated() {
            let retained = try XCTUnwrap(history.current.package.manifest.features.first { $0.id == dependent.id })
            XCTAssertNotEqual(retained.inputs, dependent.inputs)
            XCTAssertEqual(history.current.states[dependent.id], .valid, "Support at Z = \(faces[index].1)")
        }
    }

    @MainActor func testSecondHoleExitKeepsItsChamferWhenFirstHoleTrimsTheSameStockFace() async throws {
        for throughFirst in [false, true] {
            let (history, stock, _) = try await makeStockHistory(thickness: 10)
            let top = try await stock.topFace(at: 10, geometry: geometry)
            func leftParameters(_ through: Bool) throws -> Feature.Parameters {
                .hole(try .init(frame: top.frame, center: Point2(14, 20), diameter: 6, depth: through ? .throughAll : .blind(6)))
            }
            let (first, left) = try await addBody(try leftParameters(throughFirst), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
            let firstTop = try await first.topFace(at: 10, geometry: geometry)
            func rightParameters(_ depth: HoleParameters.Depth) throws -> Feature.Parameters {
                .hole(try .init(frame: firstTop.frame, center: Point2(40, 20), diameter: 6, depth: depth))
            }
            let (drilled, right) = try await addBody(try rightParameters(.throughAll), inputs: [.target(first.version), .face(first.version, firstTop.key)], to: history)
            let (moved, move) = try await addBody(.transform(.init(translation: SIMD3(2, 3, 1))), inputs: [.target(drilled.version)], to: history)
            let rim = try moved.holeRim(center: Point2(42, 23), height: 1, radius: 3)
            let finish = try await add(.chamfer(0.2), inputs: [.target(moved.version), .edge(moved.version, rim)], to: history)
            let changed = try await prepareFeatureEdit(left.id, in: history) { $0.parameters = try leftParameters(!throughFirst) }
            assertValid(changed.result, right.id, finish.id)
            XCTAssertTrue(changed.downstreamProblems.isEmpty)
            XCTAssertEqual(changed.result.package.manifest.features.last?.inputs, finish.inputs)
            try history.commit(changed)
            let data = try JSONEncoder().encode(history.current.package.manifest)
            let reopened = try await history.prepareOpen(.init(manifest: JSONDecoder().decode(PartManifest.self, from: data)))
            XCTAssertEqual(reopened.states[finish.id], .valid)
            let replayed = try XCTUnwrap(reopened.versions[moved.version])
            let preferred = try replayed.holeRim(center: Point2(42, 23), height: 1, radius: 3)
            XCTAssertEqual(replayed.scene.mesh.preferredEdgeReference(rim), preferred)
            let (length, center) = try await geometry.measure(replayed.scene.solid, key: rim, kind: .length)
            XCTAssertEqual(length, 6 * .pi, accuracy: 1e-8)
            assertDistance(center, SIMD3(42, 23, 1), accuracy: 1e-8)
            let removed = try await prepareFeatureEdit(right.id, in: history) { $0.parameters = try rightParameters(.blind(6)) }
            assertValid(removed.result, left.id, right.id, move.id)
            XCTAssertEqual(removed.downstreamProblems.map(\.id), [finish.id])
            XCTAssertEqual(removed.result.states[finish.id]?.title, "Blocked")
        }
    }

    @MainActor func testPatternedHoleExitRimPersistsAcrossExactBreakthroughAndThroughAll() async throws {
        let seed = Point2(14, 20), copy = Point2(41, 20)
        let patterns: [CutPattern] = [.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 27, rowSpacing: 0)),
            .circular(try .init(count: 2, center: Point2(27.5, 20), sweep: 2 * .pi))
        ]
        let entrances: [HoleParameters.Entrance] = [
            .standard, .counterbore(diameter: 10, depth: 2), .countersink(diameter: 10, angle: .pi / 2)
        ]
        for pattern in patterns {
            for entrance in entrances {
                let (history, stock, _) = try await makeStockHistory(thickness: 10)
                let top = try await stock.topFace(at: 10, geometry: geometry)
                func parameters(_ depth: HoleParameters.Depth, diameter: Double = 6) throws -> HoleParameters {
                    try .init(frame: top.frame, center: seed, diameter: diameter, depth: depth, entrance: entrance, pattern: pattern)
                }
                let (drilled, hole) = try await addBody(.hole(try parameters(.blind(10))),
                                   inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
                let rim = try drilled.holeRim(center: copy, height: 0, radius: 3)
                let bottom = try await drilled.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-8 }
                let sketch = try await add(.sketch(.init(frame: bottom.frame, draft: SketchDraft())),
                                     inputs: [.face(drilled.version, bottom.key)], to: history)
                let finish = try await add(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
                let index = try XCTUnwrap(history.current.package.manifest.features.firstIndex { $0.id == hole.id })
                for (depth, diameter) in [(HoleParameters.Depth.throughAll, 6.0), (.blind(12), 7), (.blind(10), 7)] {
                    let candidate = try await prepareEdit(history, editing: hole.id) { $0.manifest.features[index].parameters = .hole(try parameters(depth, diameter: diameter)) }
                    XCTAssertTrue(candidate.downstreamProblems.isEmpty)
                    assertValid(candidate.result, sketch.id, finish.id)
                    XCTAssertEqual(candidate.result.package.manifest.features.last?.inputs, finish.inputs)
                    try history.commit(candidate)
                    let encoded = try JSONEncoder().encode(history.current.package.manifest)
                    let manifest = try JSONDecoder().decode(PartManifest.self, from: encoded)
                    let reopened = try await history.prepareOpen(.init(manifest: manifest))
                    XCTAssertEqual(reopened.states[finish.id], .valid)
                    XCTAssertEqual(reopened.package.manifest.features.last?.inputs, finish.inputs)
                    let replayed = try XCTUnwrap(reopened.versions[drilled.version])
                    let (length, center) = try await geometry.measure(replayed.scene.solid, key: rim, kind: .length)
                    XCTAssertEqual(length, diameter * .pi, accuracy: 1e-8)
                    assertDistance(center, SIMD3(copy.x, copy.y, 0), accuracy: 1e-8)
                }
                let removed = try await prepareEdit(history, editing: hole.id) { $0.manifest.features[index].parameters = .hole(try parameters(.blind(6))) }
                XCTAssertEqual(removed.result.states[sketch.id], .valid)
                XCTAssertEqual(removed.downstreamProblems.map(\.id), [finish.id])
                XCTAssertEqual(removed.result.states[finish.id]?.title, "Blocked")
            }
        }
    }

    @MainActor func testPatternedBlindHoleFloorRemainsEditableAfterDepthChange() async throws {
        let patterns: [(pattern: CutPattern, seed: Point2, copy: Point2, shiftedCopy: Point2)] = [
            (.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)),
             Point2(13, 18), Point2(33, 18), Point2(36.5, 18)),
            (.circular(try .init(count: 2, center: Point2(30, 19), sweep: 2 * .pi)), Point2(38, 19), Point2(22, 19), Point2(18.5, 19))
        ]
        for (pattern, seed, copy, shiftedCopy) in patterns {
            let (history, stock, _) = try await makeStockHistory(thickness: 12)
            let top = try await stock.topFace(at: 12, geometry: geometry)
            let inputs: [FeatureInput] = [.target(stock.version), .face(stock.version, top.key)]
            let parent = try await add(.hole(try HoleParameters(frame: top.frame, center: seed, diameter: 6,
                                                          depth: .blind(5), pattern: pattern)), inputs: inputs, to: history)
            let pockets = try firstBody(in: history)
            var floors: [String] = []
            for key in pockets.scene.mesh.planarFaceKeys.compactMap({ pockets.scene.mesh.faceReferences[$0] }) {
                let frame = try await geometry.frame(of: key, on: pockets.scene.solid)
                if frame.normal.z > 0.9, abs(frame.origin.z - 7) < 1e-5 { floors.append(key) }
            }
            XCTAssertEqual(Set(floors).count, 2)
            var copiedFloor: String?
            for key in floors {
                if try await geometry.contains(SIMD3(copy.x, copy.y, 7), onPlanarFace: key, of: pockets.scene.solid) {
                    copiedFloor = key
                }
            }
            let key = try XCTUnwrap(copiedFloor)
            let frame = try await geometry.frame(of: key, on: pockets.scene.solid)
            let (before, nested) = try await addBody(.hole(try HoleParameters(frame: frame, center: copy, diameter: 2, depth: .blind(2))),
                                 inputs: [.target(pockets.version), .face(pockets.version, key)], to: history)
            XCTAssertEqual(before.scene.properties.volume, 28_800 - 92 * .pi, accuracy: 1e-5)
            var edit = history.current.package
            edit.manifest.features[2].parameters = .hole(try HoleParameters(frame: top.frame, center: seed, diameter: 6,
                                                                           depth: .blind(6), pattern: pattern))
            let deeper = try await history.prepare(edit, editing: parent.id)
            XCTAssertTrue(deeper.downstreamProblems.isEmpty)
            try history.commit(deeper)
            XCTAssertEqual(history.current.states[nested.id], .valid)
            let after = try firstBody(in: history)
            XCTAssertEqual(after.scene.properties.volume, 28_800 - 110 * .pi, accuracy: 1e-5)
            edit = history.current.package
            edit.manifest.features[2].parameters = .hole(try HoleParameters(frame: top.frame, center: seed + Point2(3.5, 0),
                                                                           diameter: 6, depth: .blind(6), pattern: pattern))
            let shifted = try await history.prepare(edit, editing: parent.id)
            let shiftedPockets = try XCTUnwrap(shifted.result.versions[pockets.version])
            let shiftedFaceStillResolves = try await geometry.contains(SIMD3(shiftedCopy.x, shiftedCopy.y, 6),
                                                                       onPlanarFace: key, of: shiftedPockets.scene.solid)
            XCTAssertTrue(shiftedFaceStillResolves)
            XCTAssertEqual(shifted.downstreamProblems.map(\.id), [nested.id])
            XCTAssertEqual(shifted.downstreamProblems.first?.message, "Place the hole center on the selected face.")
            XCTAssertEqual(history.current.states[nested.id], .valid)
        }
    }

    @MainActor func testPatternedHoleKeepsChainedChamfersAndTheirDerivedReferences() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let spareProfile = try await add(Feature.rectSketch(Point2(70, 5), Point2(82, 12)), to: history)
        let spareSweep = try await add(Feature.extrude(spareProfile.id, distance: 3), to: history)
        let spare = try bodyFor(spareSweep.id, in: history)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 57, rowSpacing: 0)
        func parameters(diameter: Double, depth: HoleParameters.Depth = .blind(5)) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(1.5, 1.5), diameter: diameter, depth: depth, pattern: .rectangular(grid))
        }
        func verticalCorner(of body: EvaluatedBody, at x: Double) throws -> String {
            let mesh = body.scene.mesh
            let edge = try XCTUnwrap(mesh.edges.first { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard let first = points.first, let last = points.last, abs(first.z - last.z) > 3 else { return false }
                return points.allSatisfy { abs($0.x - x) < 1e-8 && abs($0.y) < 1e-8 }
            })
            return try XCTUnwrap(mesh.edgeReferences[edge.key])
        }
        let pair = try await add(.hole(try parameters(diameter: 8)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let drilled = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let leftKey = try verticalCorner(of: drilled, at: 0)
        let left = try await add(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, leftKey)], to: history)
        let leftFinished = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let rightKey = try verticalCorner(of: leftFinished, at: 60)
        let right = try await add(.chamfer(0.2), inputs: [.target(leftFinished.version), .edge(leftFinished.version, rightKey)], to: history)
        let finished = try XCTUnwrap(history.current.bodies.first { $0.id == stock.id })
        let leftFace = try await leftFinished.planarFaceFrame(geometry: geometry) { $0.normal.x < -0.5 && $0.normal.y < -0.5 }
        let rightFace = try await finished.planarFaceFrame(geometry: geometry) { $0.normal.x > 0.5 && $0.normal.y < -0.5 }
        let leftSketch = Feature(.sketch(.init(frame: leftFace.frame, draft: SketchDraft())),
                                 inputs: [.face(leftFinished.version, leftFace.key)])
        let rightSketch = Feature(.sketch(.init(frame: rightFace.frame, draft: SketchDraft())),
                                  inputs: [.face(finished.version, rightFace.key)])
        try await append([leftSketch, rightSketch], to: history)
        let boundaryKey = try verticalCorner(of: finished, at: 0.2)
        let boundary = try await add(.chamfer(0.05), inputs: [.target(finished.version), .edge(finished.version, boundaryKey)], to: history)
        let dependents = [left, right, leftSketch, rightSketch, boundary]
        let lengthBefore = try await geometry.measure(drilled.scene.solid, key: leftKey, kind: .length).0
        XCTAssertEqual(lengthBefore, 7, accuracy: 1e-8)
        let narrow = try await prepareFeatureEdit(pair.id, in: history) { $0.parameters = .hole(try parameters(diameter: 2)) }
        XCTAssertTrue(narrow.downstreamProblems.isEmpty)
        for dependent in dependents { XCTAssertEqual(narrow.result.states[dependent.id], .valid) }
        XCTAssertTrue(narrow.result.versions[spare.version]?.scene.solid === spare.scene.solid)
        XCTAssertEqual(narrow.result.active[stock.id], BodyVersion(stock.id, boundary.id))
        try history.commit(narrow)
        let reopened = try await roundTrip(history, named: "Corner Chamfers.maccad")
        for dependent in dependents {
            XCTAssertEqual(reopened.states[dependent.id], .valid)
            XCTAssertEqual(reopened.package.manifest.features.first { $0.id == dependent.id }?.inputs, dependent.inputs)
        }
        let replayed = try XCTUnwrap(reopened.bodies.first { $0.id == stock.id })
        let replayedFinished = try XCTUnwrap(reopened.versions[finished.version])
        XCTAssertEqual(replayedFinished.scene.properties.volume, 28_800 - 10 * .pi - 0.48, accuracy: 1e-8)
        XCTAssertLessThan(replayed.scene.properties.volume, replayedFinished.scene.properties.volume)
        let replayedDrilled = try XCTUnwrap(reopened.versions[drilled.version])
        let replayedLeft = try XCTUnwrap(reopened.versions[leftFinished.version])
        let leftLength = try await geometry.measure(replayedDrilled.scene.solid, key: leftKey, kind: .length).0
        let rightLength = try await geometry.measure(replayedLeft.scene.solid, key: rightKey, kind: .length).0
        let leftArea = try await geometry.measure(replayedLeft.scene.solid, key: leftFace.key, kind: .area).0
        let rightArea = try await geometry.measure(replayedFinished.scene.solid, key: rightFace.key, kind: .area).0
        let boundaryLength = try await geometry.measure(replayedFinished.scene.solid, key: boundaryKey, kind: .length).0
        XCTAssertEqual(leftLength, 12, accuracy: 1e-8)
        XCTAssertEqual(rightLength, 12, accuracy: 1e-8)
        XCTAssertEqual(leftArea, 12 * 0.2 * sqrt(2), accuracy: 1e-8)
        XCTAssertEqual(rightArea, 12 * 0.2 * sqrt(2), accuracy: 1e-8)
        XCTAssertEqual(boundaryLength, 12, accuracy: 1e-8)
        let removedCorners = try await prepareFeatureEdit(pair.id, in: history) {
            $0.parameters = .hole(try parameters(diameter: 8, depth: .throughAll))
        }
        XCTAssertEqual(removedCorners.result.states[pair.id], .valid)
        XCTAssertEqual(removedCorners.downstreamProblems.map(\.id), dependents.map(\.id))
        XCTAssertTrue(removedCorners.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        XCTAssertTrue(removedCorners.result.versions[spare.version]?.scene.solid === spare.scene.solid)
        history.undo()
        XCTAssertEqual(history.current.states[boundary.id], .valid)
        XCTAssertTrue(history.current.versions[drilled.version]?.scene.solid === drilled.scene.solid)
    }

    @MainActor func testPatternedHoleDoesNotRebindARimSplitIntoThreeStockEdges() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        func parameters(y: Double) throws -> HoleParameters {
            try .init(frame: top.frame, center: Point2(20, y), diameter: 8, depth: .blind(5), pattern: .rectangular(grid))
        }
        func frontEdges(of mesh: DisplayMesh) -> [DisplayMesh.Edge] {
            mesh.edges.filter { edge in
                let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
                guard let first = points.first, let last = points.last, simd_distance(first, last) > 1 else { return false }
                return points.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - 12) < 1e-8 }
            }
        }
        let (drilled, pair) = try await addBody(.hole(try parameters(y: 10)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let edges = frontEdges(of: drilled.scene.mesh)
        XCTAssertEqual(edges.count, 1)
        let front = try XCTUnwrap(edges.first), key = try XCTUnwrap(drilled.scene.mesh.edgeReferences[front.key])
        let finish = try await add(.chamfer(0.2), inputs: [.target(drilled.version), .edge(drilled.version, key)], to: history)
        let split = try await prepareEdit(history, editing: pair.id) { $0.manifest.features[2].parameters = .hole(try parameters(y: 1)) }
        XCTAssertEqual(split.result.states[pair.id], .valid)
        XCTAssertEqual(split.downstreamProblems.map(\.id), [finish.id])
        XCTAssertEqual(split.result.states[finish.id], .blocked("A selected edge is missing or ambiguous."))
        let revised = try XCTUnwrap(split.result.versions[drilled.version])
        XCTAssertEqual(frontEdges(of: revised.scene.mesh).count, 3)
        XCTAssertEqual(history.current.states[finish.id], .valid)
    }

    @MainActor func testPatternedHoleKeepsCopiedFloorWhenItClearsTheStockEdge() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        let top = try await stock.topFace(at: 12, geometry: geometry)
        let seed = Point2(25, 20), nestedCenter = Point2(56, 20)
        func parameters(spacing: Double?) throws -> HoleParameters {
            let pattern = try spacing.map { CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: $0, rowSpacing: 0)) }
            return try HoleParameters(frame: top.frame, center: seed, diameter: 8, depth: .blind(5), pattern: pattern)
        }
        func floor(of body: EvaluatedBody) async throws -> (key: String, frame: SketchFrame) {
            let position = SIMD3(nestedCenter.x, nestedCenter.y, 7)
            for ordinal in body.scene.mesh.planarFaceKeys {
                guard let key = body.scene.mesh.faceReferences[ordinal],
                      try await geometry.contains(position, onPlanarFace: key, of: body.scene.solid) else { continue }
                return (key, try await geometry.frame(of: key, on: body.scene.solid))
            }
            throw SketchError.invalid("The copied floor must be selectable.")
        }
        let (drilled, pair) = try await addBody(.hole(try parameters(spacing: 33)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let clipped = try await floor(of: drilled)
        let clippedArea = 16 * Double.pi - (16 * acos(0.5) - 2 * sqrt(12.0))
        let measured = try await geometry.measure(drilled.scene.solid, key: clipped.key, kind: .area).0
        XCTAssertEqual(measured, clippedArea, accuracy: 1e-8)
        let nested = try await add(.hole(try .init(frame: clipped.frame, center: nestedCenter, diameter: 2, depth: .blind(2))),
                             inputs: [.target(drilled.version), .face(drilled.version, clipped.key)], to: history)
        let moved = try await prepareEdit(history, editing: pair.id) { $0.manifest.features[2].parameters = .hole(try parameters(spacing: 30)) }
        XCTAssertTrue(moved.downstreamProblems.isEmpty)
        XCTAssertEqual(moved.result.states[nested.id], .valid)
        try history.commit(moved)
        let reopened = try await roundTrip(history, named: "Trimmed Hole Floor.maccad")
        history.open(reopened)
        XCTAssertEqual(reopened.states[nested.id], .valid)
        XCTAssertEqual(reopened.package.manifest.features.last?.inputs, nested.inputs)
        let completeBody = try XCTUnwrap(reopened.versions[drilled.version])
        let area = try await geometry.measure(completeBody.scene.solid, key: clipped.key, kind: .area).0
        XCTAssertEqual(area, 16 * .pi, accuracy: 1e-8)
        let complete = try await floor(of: completeBody)
        XCTAssertNotEqual(complete.key, clipped.key)
        let sketch = try await add(.sketch(.init(frame: complete.frame, draft: SketchDraft())), inputs: [.face(drilled.version, complete.key)], to: history)
        let returned = try await prepareEdit(history, editing: pair.id) { $0.manifest.features[2].parameters = .hole(try parameters(spacing: 33)) }
        XCTAssertTrue(returned.downstreamProblems.isEmpty)
        assertValid(returned.result, nested.id, sketch.id)
        try history.commit(returned)
        let removed = try await prepareEdit(history, editing: pair.id) { $0.manifest.features[2].parameters = .hole(try parameters(spacing: nil)) }
        XCTAssertEqual(removed.result.states[pair.id], .valid)
        XCTAssertEqual(removed.downstreamProblems.map(\.id), [nested.id, sketch.id])
        XCTAssertTrue(removed.downstreamProblems.allSatisfy { $0.state.title == "Blocked" })
        try history.commit(removed)
        history.undo()
        assertValid(history.current, nested.id, sketch.id)
    }

    @MainActor func testPatternedHoleFloorDoesNotRebindToOneSideOfASplit() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 12)
        var channel = try SketchDraft.rectangle(Point2(48, -5), Point2(49, 45))
        let frame = SketchFrame(.xy)
        let profile = try await add(.sketch(.init(frame: frame, draft: channel)), inputs: [.datum(.xy)], to: history)
        let (channeled, cut) = try await addBody(.extrude(.init(distance: 8, mode: .cut)), inputs: [.profile(profile.id), .target(stock.version)], to: history)
        let top = try await channeled.topFace(at: 12, geometry: geometry)
        let pattern = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0))
        let (drilled, pair) = try await addBody(.hole(try .init(frame: top.frame, center: Point2(25, 20), diameter: 8, depth: .blind(5), pattern: pattern)),
                           inputs: [.target(channeled.version), .face(channeled.version, top.key)], to: history)
        let key = try await drilled.planarFace(containing: SIMD3(57, 20, 7), geometry: geometry).key
        let support = try await geometry.frame(of: key, on: drilled.scene.solid)
        let child = try await add(.hole(try .init(frame: support, center: Point2(57, 20), diameter: 2, depth: .blind(2))),
                            inputs: [.target(drilled.version), .face(drilled.version, key)], to: history)
        var slit = try SketchDraft.rectangle(Point2(54, -5), Point2(56, 45))
        let split = try await prepareEdit(history, editing: profile.id) { $0.manifest.features[2].parameters = .sketch(.init(frame: frame, draft: slit)) }
        XCTAssertEqual(split.result.states[pair.id], .valid)
        XCTAssertEqual(split.result.states[child.id], .blocked("The support face is missing or ambiguous."))
        XCTAssertEqual(split.downstreamProblems.map(\.id), [child.id])
        XCTAssertEqual(split.result.active[stock.id], drilled.version)
        XCTAssertEqual(history.current.states[child.id], .valid)
    }

    @MainActor func testHoleClickPlacementUsesTheReplayedFaceAxesAfterRotation() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let (moved, transform) = try await addBody(.transform(.init(translation: SIMD3(0, 0, 3))), inputs: [.target(stock.version)], to: history)
        let top = try await moved.topFace(at: 11, geometry: geometry)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(30, 20), diameter: 4, depth: .throughAll)
        let input = FeatureInput.face(moved.version, top.key)
        let hole = try await add(.hole(parameters), inputs: [.target(moved.version), input], to: history)
        try await edit(history, editing: transform.id) {
            $0.manifest.features[2].parameters = .transform(.init(rotation: SIMD3(0, .pi / 6, 0), translation: SIMD3(0, 0, 3)))
            $0.manifest.displayLengthUnit = .inch
        }
        let document = try await saveAndOpenDocument(history, named: "Rotated Hole Support.maccad", assertNoError: false)
        XCTAssertEqual(document.part.states[hole.id], .valid)
        document.editFeature(hole.id)
        let layout = try XCTUnwrap(document.command?.hole?.layoutFrame)
        XCTAssertEqual(layout.xDirection.z, -0.5, accuracy: 1e-8)
        XCTAssertEqual(document.unit, .inch)
        let requested = Point2(27.123456789, 15.456321987)
        document.selectCurrent(.init(kind: .face, version: moved.version, key: top.key, location: layout.world(requested)))
        try await waitUntil { !document.isPlacingHolePoint }
        let command = try XCTUnwrap(document.command)
        guard case .hole(let relocated) = try command.feature(unit: document.unit).parameters else {
            return XCTFail("Expected an editable hole")
        }
        XCTAssertLessThan(simd_distance(relocated.center, requested), 1e-10)
        XCTAssertEqual(relocated.frame, parameters.frame)
        XCTAssertFalse(document.canUndo)
        document.changeCommand { $0.patternKind = .rectangular; $0.patternRows = "2" }
        let rectangular = try XCTUnwrap(document.command?.repetitionPattern(unit: .inch))
        XCTAssertEqual(rectangular, .rectangular(try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 15, rowSpacing: 15)))
        let initialGridDraft = document.command
        XCTAssertTrue(HolePatternPick.columnStep.isAvailable(in: try XCTUnwrap(initialGridDraft)))
        document.toggleHolePatternPick(.columnStep)
        func pickStep(at point: Point2, face: String) async throws {
            document.selectCurrent(.init(kind: .face, version: moved.version, key: face, location: layout.world(point)))
            try await waitUntil { !document.isPlacingHolePoint }
        }
        try await pickStep(at: requested + Point2(-9, 6), face: "different face")
        XCTAssertEqual(document.holePatternPick, .columnStep)
        XCTAssertEqual(document.inputIssue?.fields, [.support])
        XCTAssertEqual(document.command, initialGridDraft)
        try await pickStep(at: requested + Point2(0, 6), face: top.key)
        XCTAssertEqual(document.inputIssue?.fields, [.columnSpacing])
        XCTAssertEqual(document.holePatternPick, .columnStep)
        document.cancelCommand()
        XCTAssertNil(document.holePatternPick)
        XCTAssertNil(document.inputIssue)
        XCTAssertEqual(document.command, initialGridDraft)
        let steps = Point2(-9.123456789, -6.543219876)
        document.changeCommand { $0.gridAngle = "90 deg" }
        document.toggleHolePatternPick(.columnStep)
        try await pickStep(at: requested + Point2(6, steps.x), face: top.key)
        XCTAssertNil(document.holePatternPick)
        document.toggleHolePatternPick(.rowStep)
        try await pickStep(at: requested + Point2(-steps.y, 7), face: top.key)
        XCTAssertNil(document.holePatternPick)
        let gridFeature = try XCTUnwrap(document.command).feature(unit: .inch)
        guard case .hole(let gridHole) = gridFeature.parameters, case .rectangular(let grid) = gridHole.pattern else {
            return XCTFail("Expected an editable rectangular hole pattern.")
        }
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual(grid.rows, 2)
        XCTAssertEqual(grid.angle, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(grid.columnSpacing, steps.x, accuracy: 1e-10)
        XCTAssertEqual(grid.rowSpacing, steps.y, accuracy: 1e-10)
        XCTAssertLessThan(simd_distance(gridHole.center, requested), 1e-10)
        let gridGuide = HolePlacementGuide(parameters: gridHole, frame: layout)
        XCTAssertEqual(gridGuide.centers.count, 4)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(gridGuide.centers.last), requested + Point2(-steps.y, steps.x)), 1e-10)
        XCTAssertEqual(try JSONDecoder().decode(Feature.self, from: JSONEncoder().encode(gridFeature)), gridFeature)
        XCTAssertFalse(document.canUndo)
        document.toggleHolePatternPick(.rowStep)
        document.changeCommand {
            $0.patternKind = .circular
            $0.circularCount = "4"
            $0.circularSweep = "-360"
        }
        XCTAssertNil(document.holePatternPick)
        document.toggleHolePatternPick(.center)
        let center = requested + Point2(0, 5)
        document.selectCurrent(.init(kind: .face, version: moved.version, key: "different face", location: layout.world(center)))
        XCTAssertEqual(document.holePatternPick, .center)
        document.selectCurrent(.init(kind: .face, version: moved.version, key: top.key, location: layout.world(center)))
        try await waitUntil { !document.isPlacingHolePoint }
        XCTAssertNil(document.holePatternPick)
        let editable = try XCTUnwrap(document.command), pending = try editable.feature(unit: document.unit)
        guard case .hole(let patterned) = pending.parameters, case .circular(let circle) = patterned.pattern else {
            return XCTFail("Expected an editable circular hole pattern.")
        }
        XCTAssertLessThan(simd_distance(patterned.center, requested), 1e-10)
        XCTAssertLessThan(simd_distance(circle.center, center), 1e-10)
        let guide = HolePlacementGuide(parameters: patterned, frame: layout)
        XCTAssertEqual(guide.centers.count, 4)
        XCTAssertEqual(guide.centers[1].x, center.x - 5, accuracy: 1e-9)
        XCTAssertEqual(guide.centers[1].y, center.y, accuracy: 1e-9)
        let orbit = guide.orbitLines
        XCTAssertGreaterThan(orbit.count, 8)
        XCTAssertTrue(orbit.allSatisfy { abs(simd_dot($0 - layout.origin, layout.normal)) < 1e-5 })
        await document.applyAndWait()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        let patternedBody = try firstBody(in: document.part)
        XCTAssertEqual(patternedBody.scene.properties.volume, 2400 * 8 - 128 * .pi, accuracy: 0.001)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, .hole(parameters))
    }

    func testHoleValidationAndStrictWireRoundTrip() throws {
        let frame = SketchFrame(.xy)
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .blind(2),
                                                entrance: .counterbore(diameter: 8, depth: 3)))
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                                entrance: .countersink(diameter: 8, angle: .pi)))
        XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                                entrance: .counterbore(diameter: 3, depth: 1)))
        let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .blind(5))
        let encoded = try JSONEncoder().encode(hole)
        XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: encoded), hole)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(fields["placementOrigin"])
        XCTAssertEqual(hole.placementOrigin, .authoredFrame)
        fields["placementOrigin"] = "faceCentroid"
        let centroid = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertEqual(centroid.placementOrigin, .faceCentroid)
        XCTAssertEqual(try JSONDecoder().decode(HoleParameters.self, from: JSONEncoder().encode(centroid)), centroid)
        fields.removeValue(forKey: "centerOnFace")
        let current = try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields))
        XCTAssertTrue(current.requiresCenterOnFace)
        fields["placementOrigin"] = "unknownReference"
        XCTAssertThrowsError(try JSONDecoder().decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields)))
        fields.removeValue(forKey: "placementOrigin")
        fields["entranceAngle"] = 90
        let invalid = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertThrowsError(try JSONDecoder().decode(HoleParameters.self, from: invalid))
    }

    func testHoleEndOffsetWireIsOptionalAndLimitedToFaceDepth() throws {
        let frame = SketchFrame(.xy), decoder = JSONDecoder(), encoder = JSONEncoder()
        let legacy = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .toFace)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(legacy)) as? [String: Any])
        XCTAssertNil(wire["endOffset"])
        XCTAssertNil(try decoder.decode(HoleParameters.self, from: encoder.encode(legacy)).endOffset)
        for offset in [-100_000.0, -2.125, 0, 100_000] {
            let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .toFace, endOffset: offset)
            XCTAssertEqual(try decoder.decode(HoleParameters.self, from: encoder.encode(hole)), hole)
        }
        for offset: Any in [NSNull(), 100_000.001] {
            wire["endOffset"] = offset
            XCTAssertThrowsError(try decoder.decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: wire)))
        }
        for depth: HoleParameters.Depth in [.blind(5), .throughAll] {
            XCTAssertThrowsError(try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: depth, endOffset: 0))
            let hole = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: depth)
            var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(hole)) as? [String: Any])
            fields["endOffset"] = 1.5
            XCTAssertThrowsError(try decoder.decode(HoleParameters.self, from: JSONSerialization.data(withJSONObject: fields)))
        }
    }

    func testInvalidCommandInputsIdentifyTheFieldsToCorrect() throws {
        func expect(_ fields: [ModelInputError.Field], _ action: @autoclosure () throws -> some Any) {
            XCTAssertThrowsError(try action()) { error in XCTAssertEqual((error as? ModelInputError)?.fields, fields) }
        }
        let target = BodyVersion(CADID(), CADID())
        var command = ModelCommand(kind: .hole, target: target, amount: "")
        command.hole = HoleCommandDraft(frame: SketchFrame(.xy), support: .face(target, "top"), unit: .mm)
        command.hole?.diameter = "2 px"
        expect([.diameter], try command.feature(unit: .mm))
        command.hole?.diameter = "5"
        command.hole?.entrance = .counterbore
        command.hole?.entranceDiameter = "4"
        expect([.entranceDiameter], try command.feature(unit: .mm))
        command.hole?.entranceDiameter = "8"
        command.hole?.entranceDepth = "6"
        expect([.blindDepth], try command.feature(unit: .mm))
        command.hole?.depthKind = .throughAll
        XCTAssertNoThrow(try command.feature(unit: .mm))
        command.patternKind = .rectangular
        command.patternColumns = "11"
        command.patternRows = "10"
        expect([.columns, .rows], try command.feature(unit: .mm))
        command.patternRows = " 1 "
        command.rowSpacing = "ignored"
        XCTAssertNoThrow(try command.feature(unit: .mm))
        command.columnSpacing = "0"
        expect([.columnSpacing], try command.feature(unit: .mm))
        command.patternKind = .circular
        command.circularCenterY = "2000 m"
        expect([.patternCenterY], try command.feature(unit: .mm))
        command.circularCenterY = "0"
        command.circularSweep = "410 deg"
        expect([.sweep], try command.feature(unit: .mm))
    }

    @MainActor func testReplacingLostFacesPreservesSketchDimensionsAndKeepsHolesDrillingInward() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let (_, alternateFeature) = try await makeStock(in: history, thickness: 8)
        let alternate = try bodyFor(alternateFeature.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 4))), inputs: [.target(stock.version)], to: history)
        let moved = try XCTUnwrap(history.current.versions[BodyVersion(stock.id, move.id)])
        let top = try await moved.topFace(at: 12, geometry: geometry)
        var draft = SketchDraft()
        try draft.positionedCircle(center: Point2(12, 4), radius: 1)
        let sketch = try await add(.sketch(.init(frame: top.frame, draft: draft)), inputs: [.face(moved.version, top.key)], to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let parameters = try HoleParameters(frame: top.frame, center: Point2(10, 20), diameter: 4,
                                            depth: .throughAll, entrance: .counterbore(diameter: 8, depth: 3),
                                            pattern: .rectangular(grid))
        let hole = try await add(.hole(parameters), inputs: [.target(moved.version), .face(moved.version, top.key)], to: history)
        let (_, laterFeature) = try await makeStock(in: history, thickness: 4, plane: .xz)
        let later = try bodyFor(laterFeature.id, in: history)
        var package = history.current.package
        let moveIndex = try XCTUnwrap(package.manifest.features.firstIndex(where: { $0.id == move.id }))
        package.manifest.features[moveIndex].enabled = false
        let directory = try temporaryFolder(), file = directory.appendingPathComponent("Reference Repair.maccad")
        try await NativePackage.save(package, to: file)
        let document = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        XCTAssertEqual(document.part.states[sketch.id]?.title, "Blocked")
        XCTAssertEqual(document.part.states[hole.id]?.title, "Blocked")
        XCTAssertEqual(document.part.upstreamFailures[stock.version]?.map(\.id), [hole.id])
        XCTAssertNil(document.part.upstreamFailures[alternate.version])
        document.editFeature(sketch.id)
        XCTAssertEqual(document.faceRepair?.bodies.map(\.id), [stock.id, alternate.id])
        document.selectReplacementSupport(.body(later.version))
        XCTAssertEqual(document.faceRepair?.body?.version, stock.version)
        document.selectReplacementSupport(.datum(.xy))
        XCTAssertEqual(document.faceRepair?.frame, SketchFrame(.xy))
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, package.manifest)
        document.editSelected()
        let side = try await stock.planarFaceFrame(geometry: geometry) { $0.normal.x > 0.99 }
        document.select(.init(kind: .face, version: stock.version, key: side.key), additive: false, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        document.continueFaceRepair()
        var faceDraft = draft
        faceDraft.coordinateSpace = .planarFace
        XCTAssertEqual(document.sketch?.draft, faceDraft)
        XCTAssertEqual(document.sketch?.support, .face(stock.version, side.key))
        XCTAssertEqual(try XCTUnwrap(document.sketch?.frame.xDirection.y), 1, accuracy: 1e-6)
        await document.finishSketchAndWait()
        XCTAssertEqual(document.part.states[sketch.id], .valid)
        XCTAssertEqual(document.part.states[hole.id]?.title, "Blocked")
        document.undo()
        XCTAssertEqual(document.part.states[sketch.id]?.title, "Blocked")
        document.redo()
        XCTAssertEqual(document.part.states[sketch.id], .valid)
        document.editFeature(hole.id)
        document.selectReplacementSupport(.body(alternate.version))
        let bottom = try await alternate.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.99 }
        document.selectReplacementFace(bottom.key)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canPreviewFaceRepair)
        document.previewFaceRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyFaceRepair, document.error ?? "The hole repair preview is unavailable.")
        XCTAssertEqual(document.part.states[hole.id]?.title, "Blocked")
        XCTAssertEqual(document.displayPart.states[hole.id], .valid)
        document.showFaceRepairInputs()
        XCTAssertFalse(document.canApplyFaceRepair)
        document.continueFaceRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The hole preview is unavailable.")
        document.applyPreview()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        XCTAssertEqual(document.part.active[later.id], later.version)
        let target = try XCTUnwrap(document.part.versions[BodyVersion(alternate.id, hole.id)])
        XCTAssertEqual(target.scene.properties.volume, 2400 * 8 - 2 * .pi * (32 + 36), accuracy: 0.001)
        _ = try target.holeRim(center: Point2(30, 20), height: 8)
        let edited = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == hole.id })
        guard case .hole(let persisted) = edited.parameters else { return XCTFail("Expected a repaired Hole.") }
        XCTAssertEqual(edited.inputs, [.target(alternate.version), .face(alternate.version, bottom.key)])
        XCTAssertEqual(edited.outputs.first?.bodyId, alternate.id)
        XCTAssertEqual(persisted.center, parameters.center)
        XCTAssertEqual(persisted.entrance, parameters.entrance)
        XCTAssertEqual(persisted.pattern, parameters.pattern)
        await document.saveAndAssert(to: file)
        let reopened = try await openDocument(at: file, recoveryRoot: directory, assertNoError: false)
        assertValid(reopened.part, sketch.id, hole.id)
        XCTAssertEqual(reopened.part.active[alternate.id], target.version)
    }

    @MainActor func testChangingHoleSupportPreservesDraftAndLetsTheUserRecoverFromTheWrongFace() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let seed = Point2(30, 20)
        let bore = try HoleParameters(frame: top.frame, center: seed, diameter: 14, depth: .throughAll)
        try await append(Feature(.hole(bore), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let perforated = try firstBody(in: history)
        let perforatedTop = try await perforated.topFace(at: 10, geometry: geometry)
        let (_, solidFeature) = try await makeStock(in: history, thickness: 12)
        let solid = try bodyFor(solidFeature.id, in: history)
        let solidTop = try await solid.topFace(at: 12, geometry: geometry)
        let solidBottom = try await solid.planarFaceFrame(geometry: geometry) { $0.normal.z < -0.9 }
        let hole = try await add(.hole(try .init(frame: solidTop.frame, center: seed, diameter: 4.75, depth: .blind(4.5))),
                           inputs: [.target(solid.version), .face(solid.version, solidTop.key)], to: history)
        let document = try await saveAndOpenDocument(history, named: "Change Hole Support.maccad", assertNoError: false)
        let base = document.part.package.manifest
        document.editFeature(hole.id)
        document.changeCommand { draft in
            draft.hole?.diameter = "5.750000001 mm"
            draft.hole?.depth = "5.250000001 mm"
            draft.patternKind = .rectangular
            draft.columnSpacing = "13.000000001 mm"
        }
        let original = try XCTUnwrap(document.command)
        await document.previewAndAssert()
        let originalPreview = try document.firstPreviewBody()
        let camera = document.camera
        document.changeHoleSupport()
        XCTAssertNil(document.command)
        XCTAssertNil(document.preview)
        XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, base)
        document.selectReplacementFace(solidBottom.key)
        await document.waitUntilIdle()
        let bottom = try XCTUnwrap(document.faceRepair?.faceDetails), properties = try XCTUnwrap(bottom.properties)
        XCTAssertEqual(bottom.plane.normal, SIMD3(0, 0, -1))
        XCTAssertEqual(properties.area, 2_400, accuracy: 1e-8)
        XCTAssertLessThan(simd_distance(properties.centroid, SIMD3(30, 20, 0)), 1e-8)
        XCTAssertEqual(document.faceRepair?.frame?.normal, SIMD3(0, 0, 1))
        document.lookAtReplacementFace(animated: false)
        XCTAssertEqual(document.camera.standardOrientation, .bottom)
        XCTAssertEqual(document.camera.center, SIMD3(30, 20, 0))
        document.selectReplacementFace(solidTop.key)
        XCTAssertNil(document.faceRepair?.faceDetails)
        await document.waitUntilIdle()
        XCTAssertEqual(document.faceRepair?.faceDetails?.plane.normal, SIMD3(0, 0, 1))
        document.cancelFaceRepair()
        await document.waitUntilIdle()
        XCTAssertEqual(document.command, original)
        XCTAssertEqual(document.camera, camera)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertTrue(try document.firstPreviewBody().scene.solid === originalPreview.scene.solid)
        document.changeHoleSupport()
        document.selectReplacementSupport(.body(perforated.version))
        document.selectReplacementFace(perforatedTop.key)
        await document.waitUntilIdle()
        document.continueFaceRepair()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(try document.firstPreviewBody().scene.solid === originalPreview.scene.solid)
        await document.waitUntilIdle()
        XCTAssertEqual(document.inputIssue?.fields, [.centerX, .centerY])
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(try document.firstPreviewBody().scene.solid === originalPreview.scene.solid)
        XCTAssertTrue(document.visibleGeometry.contains { $0.scene.solid === originalPreview.scene.solid })
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, base)
        let rejected = try XCTUnwrap(document.command)
        XCTAssertEqual(rejected.target, perforated.version)
        let rejectedCamera = document.camera, rejectedIssue = document.inputIssue
        document.changeHoleSupport()
        document.selectReplacementSupport(.body(solid.version))
        XCTAssertNil(document.faceRepair?.faceDetails)
        document.cancelCommand()
        XCTAssertEqual(document.command, rejected)
        XCTAssertEqual(document.camera, rejectedCamera)
        XCTAssertEqual(document.inputIssue, rejectedIssue)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertTrue(try document.firstPreviewBody().scene.solid === originalPreview.scene.solid)
        XCTAssertEqual(document.part.package.manifest, base)
        document.changeHoleSupport()
        document.selectReplacementSupport(.body(solid.version))
        document.selectReplacementFace(solidTop.key)
        await document.waitUntilIdle()
        document.continueFaceRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "The revised Hole did not preview.")
        XCTAssertEqual(document.part.package.manifest, base)
        let repairedPreview = try document.firstPreviewBody()
        XCTAssertEqual(repairedPreview.version, originalPreview.version)
        let repaired = try XCTUnwrap(document.command)
        XCTAssertEqual(repaired.hole?.centerX, original.hole?.centerX)
        XCTAssertEqual(repaired.hole?.centerY, original.hole?.centerY)
        XCTAssertEqual(repaired.hole?.diameter, original.hole?.diameter)
        XCTAssertEqual(repaired.hole?.depth, original.hole?.depth)
        XCTAssertEqual(repaired.columnSpacing, original.columnSpacing)
        let authored = try original.feature(unit: document.unit), replacement = try repaired.feature(unit: document.unit)
        XCTAssertEqual(replacement, authored)
        document.applyPreview()
        XCTAssertEqual(document.part.states[hole.id], .valid)
        XCTAssertTrue(document.part.versions[repairedPreview.version]?.scene.solid === repairedPreview.scene.solid)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, base.features)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features.last?.parameters, authored.parameters)
        document.cancelOperations()
    }

    func testBlueprintHoleCalloutCountsUniqueCutsAndShowsSignedGridSpacing() throws {
        let grid = try RectangularCutPattern(columns: 3, rows: 2, columnSpacing: -18, rowSpacing: 12)
        let hole = try HoleParameters(frame: SketchFrame(.xy), center: Point2(15, 20), diameter: 4,
                                      depth: .blind(6.5), entrance: .counterbore(diameter: 8, depth: 1.5),
                                      pattern: .rectangular(grid),
                                      omittedPositions: [.rectangular(row: 1, column: 2), .rectangular(row: 1, column: 4)],
                                      drillPointAngle: 118 * .pi / 180)
        let diagnostics = CutPatternDiagnostics(positionsWithoutMaterial: [0, 2, 5, 5, 7], coincidentPositions: [-1, 5, 6, 6, 42],
                                                 omittedPositions: [2, 3, 3, 99])
        let lines = BlueprintHoleAnnotation(hole: hole, unit: .mm, diagnostics: diagnostics).lines
        let shaft = try XCTUnwrap(lines.first)
        XCTAssertTrue(shaft.hasPrefix("2× Ø4 mm"))
        XCTAssertTrue(shaft.contains("\(Dimensions.format(6.5, unit: .mm)) mm cylindrical"))
        XCTAssertTrue(lines.contains("Grid 3×2"))
        XCTAssertTrue(lines.contains("X \(Dimensions.format(-18, unit: .mm)) mm · Y +12 mm"))
        XCTAssertTrue(lines.contains("6 planned · 2 omitted · 1 off stock · 1 coincident"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("Counterbore Ø8 mm") })
        let totalDepth = try XCTUnwrap(hole.totalBlindDepth)
        XCTAssertTrue(lines.contains("Drill point 118° · \(Dimensions.format(totalDepth, unit: .mm)) mm to tip"))
        let linear = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: -12)
        let pair = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3, depth: .throughAll,
                                      pattern: .rectangular(linear))
        let pairLines = BlueprintHoleAnnotation(hole: pair, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(pairLines.first, "2× Ø3 mm · Through All")
        XCTAssertTrue(pairLines.contains("Y \(Dimensions.format(-12, unit: .mm)) mm"))
        XCTAssertFalse(pairLines.contains { $0.hasPrefix("X ") || $0.contains("planned") })
    }

    func testBlueprintHoleCalloutShowsNominalAngularSpacingAndDisplayUnits() throws {
        let pitch = try HoleParameters.PitchCircle(diameter: 56, seedAngle: 0)
        let ring = try CircularCutPattern(count: 6, center: .zero, sweep: 2 * .pi)
        let hole = try HoleParameters(frame: SketchFrame(.xy), pitchCircle: pitch, diameter: 4.5, depth: .throughAll,
                                      entrance: .countersink(diameter: 9, angle: .pi / 2), circularPattern: ring,
                                      omittedPositions: [.circular(instance: 4), .circular(instance: 7)])
        let lines = BlueprintHoleAnnotation(hole: hole, unit: .inch, diagnostics: nil).lines
        XCTAssertEqual(lines.first, "5× Ø\(Dimensions.format(4.5, unit: .inch)) in · Through All")
        XCTAssertTrue(lines.contains("Countersink Ø\(Dimensions.format(9, unit: .inch)) in · 90°"))
        XCTAssertTrue(lines.contains("PCD Ø\(Dimensions.format(56, unit: .inch)) in · +60° step"))
        XCTAssertTrue(lines.contains("6 planned · 1 omitted"))
        XCTAssertFalse(lines.contains { $0.contains("sweep") })
        let partial = try CircularCutPattern(count: 5, center: .zero, sweep: -2 * .pi / 3)
        let limited = try HoleParameters(frame: SketchFrame(.xy), pitchCircle: pitch, diameter: 4.5,
                                         depth: .toFace, circularPattern: partial)
        let partialLines = BlueprintHoleAnnotation(hole: limited, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(partialLines.first, "5× Ø\(Dimensions.format(4.5, unit: .mm)) mm · To Face")
        XCTAssertTrue(partialLines.contains("PCD Ø56 mm · \(Dimensions.formatAngle(partial.angularStep))° step"))
        XCTAssertTrue(partialLines.contains("\(Dimensions.formatAngle(partial.sweep))° sweep"))
        XCTAssertFalse(partialLines.contains { $0.contains("deep") || $0.contains("planned") })
        let sketchCenters = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3,
                                               depth: .throughAll, sketchCenters: [CADID(), CADID(), CADID()])
        let sketchLines = BlueprintHoleAnnotation(hole: sketchCenters, unit: .mm, diagnostics: nil).lines
        XCTAssertEqual(sketchLines.first, "3× Ø3 mm · Through All")
        let single = try HoleParameters(frame: SketchFrame(.xy), center: .zero, diameter: 3, depth: .blind(5))
        XCTAssertEqual(BlueprintHoleAnnotation(hole: single, unit: .mm, diagnostics: nil).lines, ["Ø3 mm · 5 mm deep"])
    }

    func testBlueprintCalloutLayoutKeepsTheLeaderAndTextInsideItsPane() throws {
        let pane = CGRect(x: 320, y: 20, width: 340, height: 280), boxSize = CGSize(width: 172, height: 74)
        func verify(_ anchor: CGPoint, boxSize: CGSize, pane: CGRect) throws {
            let placement = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: pane))
            XCTAssertTrue(pane.contains(placement.box))
            XCTAssertEqual(placement.box.size, boxSize)
            XCTAssertFalse(placement.box.contains(anchor))
            let contact = placement.contact
            XCTAssertTrue(pane.contains(contact))
            let boundary = [abs(contact.x - placement.box.minX), abs(contact.x - placement.box.maxX),
                            abs(contact.y - placement.box.minY), abs(contact.y - placement.box.maxY)]
            XCTAssertEqual(try XCTUnwrap(boundary.min()), 0, accuracy: 1e-6)
            XCTAssertTrue(placement.box.insetBy(dx: -1e-6, dy: -1e-6).contains(contact))
        }
        for x in [pane.minX + 4, pane.maxX - 4] {
            for y in [pane.minY + 4, pane.maxY - 4] { try verify(CGPoint(x: x, y: y), boxSize: boxSize, pane: pane) }
        }
        let narrow = CGRect(x: 600, y: 20, width: 154, height: 312), anchor = CGPoint(x: narrow.midX, y: narrow.midY)
        try verify(anchor, boxSize: CGSize(width: 132, height: 87), pane: narrow)
        XCTAssertNil(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: boxSize, in: narrow))
        let lines = ["5× Ø4.5 mm · Through All", "Countersink Ø9 mm · 90°"]
        XCTAssertEqual(BlueprintCalloutPlacement.wrappedLines(lines, width: 20) { CGFloat($0.count) },
                       ["5× Ø4.5 mm", "Through All", "Countersink Ø9 mm", "90°"])
        XCTAssertEqual(BlueprintCalloutPlacement.wrappedLines(lines, width: 40) { CGFloat($0.count) }, lines)
    }

    func testBlueprintCalloutLayoutKeepsPinnedLabelsAndLeadersClear() throws {
        let pane = CGRect(x: 0, y: 0, width: 320, height: 240)
        let anchor = CGPoint(x: 160, y: 120)
        let size = CGSize(width: 80, height: 40)
        let preferred = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane))

        let anotherAnchor = CGPoint(x: 90, y: 80)
        let second = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                    avoiding: [preferred.box], leavingVisible: [anotherAnchor]))
        XCTAssertFalse(second.box.intersects(preferred.box))
        XCTAssertFalse(second.box.contains(anotherAnchor))
        XCTAssertGreaterThan(second.box.minY, anchor.y)

        let midpoint = CGPoint(x: (anchor.x + preferred.contact.x) / 2, y: (anchor.y + preferred.contact.y) / 2)
        let control = CGRect(x: midpoint.x - 2, y: midpoint.y - 2, width: 4, height: 4)
        XCTAssertFalse(preferred.box.intersects(control))
        let besideControl = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                           avoiding: [control]))
        XCTAssertLessThan(besideControl.contact.x, anchor.x)
        XCTAssertFalse(besideControl.box.intersects(control))

        let leader = (anchor: CGPoint(x: 200, y: 55), contact: CGPoint(x: 200, y: 112))
        XCTAssertFalse(preferred.box.contains(leader.anchor) || preferred.box.contains(leader.contact))
        let besideLeader = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                                                          leavingLeadersVisible: [leader]))
        XCTAssertLessThan(besideLeader.box.maxX, leader.anchor.x)

        let narrow = CGRect(x: 0, y: 0, width: 154, height: 312)
        let narrowAnchor = CGPoint(x: narrow.midX, y: narrow.midY)
        let wideLabel = CGSize(width: 132, height: 52)
        let sideControls = [CGRect(x: 10, y: 90, width: 18, height: 25), CGRect(x: 10, y: 185, width: 18, height: 25)]
        let furtherAway = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: narrowAnchor, boxSize: wideLabel, in: narrow,
                                                                        avoiding: sideControls))
        XCTAssertLessThan(furtherAway.box.maxY, sideControls[0].minY)
        XCTAssertTrue(narrow.contains(furtherAway.box))
        XCTAssertNil(BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane, avoiding: [pane]))
    }

    func testBlueprintPinnedLeaderReroutesAroundTheSelectionLeader() throws {
        let pane = CGRect(x: 0, y: 0, width: 320, height: 240)
        let selected = CGPoint(x: 120, y: 80), pinned = CGPoint(x: 122, y: 79)
        let size = CGSize(width: 80, height: 40)
        let anchors = [selected, pinned]
        let first = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: selected, boxSize: size, in: pane,
                                                                   leavingVisible: anchors))
        XCTAssertEqual(first.contact, CGPoint(x: 136, y: 60))
        let unguarded = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: pinned, boxSize: size, in: pane,
                                                                       avoiding: [first.box], leavingVisible: anchors))
        XCTAssertEqual(unguarded.contact, CGPoint(x: 106, y: 59)) // Crosses the selected leader beside its anchor.
        let rerouted = try XCTUnwrap(BlueprintCalloutPlacement.resolve(anchor: pinned, boxSize: size, in: pane,
                                                                      avoiding: [first.box], leavingVisible: anchors,
                                                                      leavingLeadersVisible: [(selected, first.contact)]))
        XCTAssertEqual(rerouted.contact, CGPoint(x: 138, y: 99))
        XCTAssertFalse(rerouted.box.intersects(first.box))
    }

    func testBlueprintLeadersCanBranchAtAnExactSharedAnchor() throws {
        let pane = CGRect(x: 0, y: 0, width: 320, height: 240)
        let anchor = CGPoint(x: 120, y: 80), size = CGSize(width: 80, height: 40)
        let preferred = CGPoint(x: 136, y: 60), oppositeSide = CGPoint(x: 104, y: 60)
        func place(after start: CGPoint, to end: CGPoint) -> BlueprintCalloutPlacement? {
            BlueprintCalloutPlacement.resolve(anchor: anchor, boxSize: size, in: pane,
                                              leavingLeadersVisible: [(start, end)])
        }

        XCTAssertEqual(place(after: anchor, to: CGPoint(x: 110, y: 80))?.contact, preferred)
        XCTAssertEqual(place(after: anchor, to: CGPoint(x: 112, y: 90))?.contact, preferred)
        XCTAssertEqual(place(after: CGPoint(x: 112, y: 90), to: CGPoint(x: 104, y: 100))?.contact, preferred)
        XCTAssertEqual(place(after: anchor, to: CGPoint(x: 128, y: 70))?.contact, oppositeSide)
        XCTAssertEqual(place(after: CGPoint(x: 124, y: 75), to: CGPoint(x: 128, y: 70))?.contact, oppositeSide)
        XCTAssertNil(place(after: CGPoint(x: 110, y: 80), to: anchor))
    }

    @MainActor func testBlueprintHoleLeaderFollowsAVisiblePatternRim() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var draft = SketchDraft()
        try draft.rectangle(.zero, Point2(60, 40))
        let sketch = try await add(Feature.sketch(draft), to: history)
        try await append(Feature.extrude(sketch.id, distance: 10), to: history)
        let stock = try firstBody(in: history)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let parameters = try HoleParameters(frame: support.frame, center: Point2(15, 20), diameter: 4, depth: .blind(5),
                                            entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let (result, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let frame = try XCTUnwrap(history.current.holeLayoutFrames[hole.id])
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: result.scene.mesh)
        var camera = Camera()
        camera.fit(minimum: result.scene.properties.minimum, maximum: result.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let size = CGSize(width: 800, height: 600)
        let wide = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        let right = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.5, size: size, displayScale: 2))
        func coveringPlate(at x: Double) async throws -> EvaluatedBody {
            let box = try await service.box(width: 12, depth: 12, height: 1)
            let above = try await service.transform(box, by: .init(translation: SIMD3(x, 14, 12)))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: above))
        }
        let seedCover = try await coveringPlate(at: 9)
        let copyCover = try await coveringPlate(at: 39)
        func verifyRim(_ anchor: CGPoint, in projection: BlueprintProjection, bodies: [EvaluatedBody], x: Double) throws {
            let hit = try XCTUnwrap(projection.pick(at: anchor, kind: .edge, in: bodies, radius: 0.05))
            XCTAssertEqual(hit.version, result.version)
            let mesh = result.scene.mesh
            let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4, accuracy: 1e-6)
            XCTAssertEqual(mesh.worldPoint(rim.center).x, x, accuracy: 1e-6)
            XCTAssertEqual(mesh.worldPoint(rim.center).z, 10, accuracy: 1e-6)
        }
        let seed = try XCTUnwrap(anchors.visiblePoint(in: wide, on: result.version, bodies: [result]))
        try verifyRim(seed, in: wide, bodies: [result], x: 15)
        let copy = try XCTUnwrap(anchors.visiblePoint(in: right, on: result.version, bodies: [result]))
        try verifyRim(copy, in: right, bodies: [result], x: 45)
        let miss = CutPatternDiagnostics(positionsWithoutMaterial: [2], coincidentPositions: [])
        let machined = BlueprintHoleAnchors(parameters: parameters, frame: frame, mesh: result.scene.mesh, diagnostics: miss)
        XCTAssertNil(machined.visiblePoint(in: right, on: result.version, bodies: [result]))
        let uncovered = [result, seedCover]
        let visible = try XCTUnwrap(anchors.visiblePoint(in: wide, on: result.version, bodies: uncovered))
        try verifyRim(visible, in: wide, bodies: uncovered, x: 45)
        XCTAssertNil(anchors.visiblePoint(in: wide, on: result.version, bodies: [result, seedCover, copyCover]))
        let first = try await add(.transform(.init(rotation: SIMD3(.pi / 2, 0, 0), translation: SIMD3(200, 300, 400))),
                            inputs: [.target(result.version)], to: history)
        let intermediate = try firstBody(in: history)
        let second = try await add(.transform(.init(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(-100, 40, 7))),
                             inputs: [.target(intermediate.version)], to: history)
        let moved = try firstBody(in: history)
        let placement = try XCTUnwrap(BlueprintRigidPlacement(from: result.version, to: moved.version, in: history.current))
        let movedFrame = placement.frame(frame), firstCenter = SIMD3<Double>(320, 330, -208)
        let secondCenter = SIMD3<Double>(320, 330, -238)
        assertDistance(movedFrame.world(parameters.center), firstCenter, accuracy: 1e-8)
        assertDistance(placement.direction(frame.normal), SIMD3(0, -1, 0), accuracy: 1e-8)
        camera.fit(minimum: moved.scene.properties.minimum, maximum: moved.scene.properties.maximum)
        camera.angles = Camera.Orientation.front.angles
        let movedLens = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: 2))
        let movedAnchors = BlueprintHoleAnchors(parameters: parameters, frame: movedFrame, mesh: moved.scene.mesh)
        let movedAnchor = try XCTUnwrap(movedAnchors.visiblePoint(in: movedLens, on: moved.version, bodies: [moved]))
        let movedHit = try XCTUnwrap(movedLens.pick(at: movedAnchor, kind: .edge, in: [moved], radius: 0.05))
        let movedRim = try XCTUnwrap(moved.scene.mesh.circularEdges.first { $0.key == movedHit.meshOrdinal })
        XCTAssertEqual(movedRim.radius, 4, accuracy: 1e-7)
        let rimCenter = moved.scene.mesh.worldPoint(movedRim.center)
        XCTAssertLessThan(min(simd_distance(rimCenter, firstCenter), simd_distance(rimCenter, secondCenter)), 1e-7)
        let newSupport = try await Self.planarFace(of: moved, geometry: service) { $0.normal.y < -0.9 && abs($0.origin.y - 330) < 1e-6 }
        let location = SIMD3<Double>(305, 330, -200) - newSupport.frame.origin
        let center = Point2(simd_dot(location, newSupport.frame.xDirection), simd_dot(location, newSupport.frame.yDirection))
        let pocket = try HoleParameters(frame: newSupport.frame, center: center, diameter: 2, depth: .blind(2))
        try await append(Feature(.hole(pocket), inputs: [.target(moved.version), .face(moved.version, newSupport.key)]), to: history)
        let changed = try firstBody(in: history)
        XCTAssertNil(BlueprintRigidPlacement(from: result.version, to: changed.version, in: history.current))
    }

    @MainActor func testBlueprintCloseUpPicksAndAnchorsTheRenderedHoleRim() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 10)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let center = Point2(35, 20)
        let parameters = try HoleParameters(frame: frame, center: center, diameter: 4, depth: .blind(5),
                                            entrance: .countersink(diameter: 8, angle: .pi / 2))
        let (result, feature) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let placement = try XCTUnwrap(history.current.holeLayoutFrames[feature.id])
        let original = result.scene.mesh, worldCenter = frame.world(center)
        let originalRim = try XCTUnwrap(original.circularEdges.first {
            abs($0.radius - 4) < 1e-7 && simd_distance(original.worldPoint($0.center), worldCenter) < 1e-7
        })
        let rimKey = try XCTUnwrap(original.edgeReferences[originalRim.key])
        let refined = try await service.refinedDisplayMesh(for: result.scene.solid, linear: 0.00625, angular: 0.075,
                                                           maximumTriangleCount: 160_000)
        let mesh = try XCTUnwrap(refined)
        let rim = try XCTUnwrap(mesh.edges.first { mesh.edgeReferences[$0.key] == rimKey })
        XCTAssertGreaterThanOrEqual(rim.displayIndices.count, 2, "The fixture needs triangulation-aligned wire vertices.")
        let displayed = result.usingDisplayMesh(in: [original.id: mesh])
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: placement, mesh: original)

        let size = CGSize(width: 801, height: 601)
        let focus = worldCenter + SIMD3<Double>(3.2, 0, 0), extent = SIMD3<Double>(2, 2, 1)
        var top = Camera()
        top.fit(minimum: focus - extent, maximum: focus + extent)
        top.angles = Camera.Orientation.top.angles
        top.zoom(-0.65, anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        var orbit = top
        orbit.orbit(horizontal: 22, vertical: -25)

        typealias Segment = (start: SIMD2<Double>, end: SIMD2<Double>)
        func distance(_ p: SIMD2<Double>, to segment: Segment) -> Double {
            let delta = segment.end - segment.start, length = simd_length_squared(delta)
            let t = length > 0 ? min(1, max(0, simd_dot(p - segment.start, delta) / length)) : 0
            return simd_distance(p, segment.start + delta * t)
        }
        func screen(_ point: CGPoint) -> SIMD2<Double> { SIMD2(point.x, point.y) }
        for scale: CGFloat in [1, 2] {
            for (camera, split) in [(top, 0.42), (orbit, 0.52)] {
                let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: split, size: size, displayScale: scale))
                func projected(_ start: SIMD3<Double>, _ end: SIMD3<Double>) -> Segment? {
                    guard let a = projection.projectedPoint(mesh.worldPoint(start)),
                          let b = projection.projectedPoint(mesh.worldPoint(end)) else { return nil }
                    return (screen(a), screen(b))
                }
                let samples = mesh.edgePoints[rim.points]
                let sampled = zip(samples, samples.dropFirst()).compactMap { projected($0, $1) }
                var rendered: [Segment] = [], probes: [(point: CGPoint, separation: Double)] = []
                mesh.forEachDisplaySegment(of: rim) { start, end in
                    if let segment = projected(start, end) { rendered.append(segment) }
                    guard let point = projection.clippedMidpoint(from: start, to: end, relativeTo: mesh.origin),
                          projection.pane.insetBy(dx: 4, dy: 4).contains(point),
                          let separation = sampled.map({ distance(screen(point), to: $0) }).min() else { return }
                    probes.append((point, separation))
                }
                let candidate = try XCTUnwrap(probes.max { $0.separation < $1.separation })
                XCTAssertGreaterThan(candidate.separation, 0.05, "The drawn rim midpoint must lie outside the analytic pick radius.")
                let hit = try XCTUnwrap(projection.pick(at: candidate.point, kind: .edge, in: [displayed], radius: 0.05))
                XCTAssertEqual(hit.version, result.version)
                XCTAssertEqual(hit.key, rimKey)

                let anchor = try XCTUnwrap(anchors.visiblePoint(in: projection, on: result.version, bodies: [displayed]))
                XCTAssertTrue(projection.pane.contains(anchor))
                XCTAssertLessThan(try XCTUnwrap(rendered.map { distance(screen(anchor), to: $0) }.min()), 1e-6,
                                  "The leader must end on the rendered rim's centerline.")
                XCTAssertEqual(projection.pick(at: anchor, kind: .edge, in: [displayed], radius: 0.05)?.key, rimKey)
            }
        }
    }

    @MainActor func testBlueprintCloseUpHidesHoleLeadersBehindAThinCover() async throws {
        let service = geometry, stockThickness = 10.0
        let (history, stock, _) = try await makeStockHistory(thickness: stockThickness, geometry: service)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: stockThickness)
        let support = try await Self.topFace(of: stock, at: stockThickness, geometry: service)
        let parameters = try HoleParameters(frame: frame, center: Point2(35, 20), diameter: 4, depth: .blind(5),
                                            entrance: .countersink(diameter: 8, angle: .pi / 2))
        let (body, feature) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let mesh = body.scene.mesh, center = frame.world(parameters.center)
        let rim = try XCTUnwrap(mesh.circularEdges.first {
            abs($0.radius - 4) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
        })
        let rimKey = try XCTUnwrap(mesh.edgeReferences[rim.key])
        let placement = try XCTUnwrap(history.current.holeLayoutFrames[feature.id])
        let anchors = BlueprintHoleAnchors(parameters: parameters, frame: placement, mesh: mesh)
        let pick = SceneDocument.Pick(kind: .edge, version: body.version, key: rimKey)
        let selection = try XCTUnwrap(BlueprintDiameterSelection(pick: pick, body: body))
        let diameterCallout = await selection.callout(using: service)
        let callout = try XCTUnwrap(diameterCallout)
        XCTAssertEqual(callout.diameter, 8, accuracy: 1e-7)

        let cap = try await service.box(width: 10, depth: 10, height: 0.002)
        let raised = try await service.transform(cap, by: .init(translation: center + SIMD3(-5, -5, 0.008)))
        let cover = EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: raised))
        let refined = try await service.refinedDisplayMesh(for: body.scene.solid, linear: 0.00625, angular: 0.075,
                                                           maximumTriangleCount: 160_000)
        let displayed = body.usingDisplayMesh(in: [mesh.id: try XCTUnwrap(refined)])
        let size = CGSize(width: 800, height: 600), extent = SIMD3<Double>(42, 24, 4)
        var camera = Camera()
        camera.fit(minimum: center - extent, maximum: center + extent)
        camera.angles = Camera.Orientation.top.angles
        camera.zoom(3, anchoredAt: CGPoint(x: size.width / 2, y: size.height / 2), in: size)
        let frontSeparation = cover.scene.properties.maximum.z - center.z
        // The cover clears the drawn stroke at this zoom but falls within the old fixed pick allowance.
        XCTAssertGreaterThan(frontSeparation * camera.orthographicPointsPerMillimeter(in: size, aspect: 4.0 / 3.0), 0.48)
        XCTAssertLessThan(frontSeparation / (5 * Double(camera.radius)), 0.00008)

        for scale: CGFloat in [1, 2] {
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1, size: size, displayScale: scale))
            let covered = [displayed, cover], exposed = [displayed]
            XCTAssertNil(anchors.visiblePoint(in: projection, on: body.version, bodies: covered))
            XCTAssertNil(callout.visiblePoint(in: projection, on: body.version, bodies: covered))

            let holeAnchor = try XCTUnwrap(anchors.visiblePoint(in: projection, on: body.version, bodies: exposed))
            let diameterAnchor = try XCTUnwrap(callout.visiblePoint(in: projection, on: body.version, bodies: exposed))
            for anchor in [holeAnchor, diameterAnchor] {
                XCTAssertEqual(projection.pick(at: anchor, kind: .edge, in: exposed, radius: 0.05)?.key, rimKey)
            }
        }
    }

    @MainActor func testBlueprintHoleCalloutChecksTheReusedSeatOfAPatternPosition() async throws {
        let service = geometry
        let (history, blank, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let xy = SketchFrame(.xy), frame = xy.offsetAlongNormal(by: 10)
        let oldEntry = try await Self.topFace(of: blank, at: 10, geometry: service)
        let recess = try HoleParameters(frame: frame, center: Point2(45, 20), diameter: 8, depth: .blind(1))
        try await append(Feature(.hole(recess), inputs: [.target(blank.version), .face(blank.version, oldEntry.key)]), to: history)
        let stock = try firstBody(in: history)
        let entry = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let pattern = try HoleParameters(frame: frame, center: Point2(15, 20), diameter: 4, depth: .blind(5),
                                         entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let (drilled, feature) = try await addBody(.hole(pattern), inputs: [.target(stock.version), .face(stock.version, entry.key)], to: history)
        XCTAssertEqual(stock.scene.properties.volume - drilled.scene.properties.volume, 48 * .pi, accuracy: 1e-6)
        func cut(_ a: Point2, _ b: Point2, at z: Double, depth: Double,
                 direction: ExtrudeParameters.Direction) async throws -> EvaluatedBody {
            let target = try firstBody(in: history), draft = try SketchDraft.rectangle(a, b)
            let profile = try await add(.sketch(.init(frame: xy, draft: draft, planeOffset: z)), inputs: [.datum(.xy)], to: history)
            let cut = try await add(.extrude(.init(distance: depth, direction: direction, mode: .cut)),
                              inputs: [.profile(profile.id), .target(target.version)], to: history)
            return try firstBody(in: history)
        }
        let remotelyCut = try await cut(Point2(5, 5), Point2(9, 9), at: 10, depth: 2, direction: .reverse)
        let remotePath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: remotelyCut, in: history.current))
        let unchanged = try await remotePath.retainsCavity(using: service)
        XCTAssertTrue(unchanged)
        // The groove intersects the inherited seat wall between its shoulder
        // and rim. The new shaft and both circular entry rims remain whole.
        let grooved = try await cut(Point2(47.5, 19.5), Point2(50, 20.5), at: 9.25, depth: 0.25, direction: .normal)
        let mesh = grooved.scene.mesh
        for center in [SIMD3<Double>(15, 20, 10), SIMD3<Double>(45, 20, 10)] {
            XCTAssertTrue(mesh.circularEdges.contains {
                abs($0.radius - 4) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
            })
        }
        let groovedPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: grooved, in: history.current))
        let unchangedAfterGroove = try await groovedPath.retainsCavity(using: service)
        XCTAssertFalse(unchangedAfterGroove)
    }

    @MainActor func testShopDrawingIgnoresARemovedIndependentCoaxialBlindHole() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 10, geometry: service)
        let axis = SIMD3<Double>(20, 15, 0)
        func hole(at z: Double, in frame: SketchFrame, diameter: Double) throws -> HoleParameters {
            let offset = SIMD3(axis.x, axis.y, z) - frame.origin
            let center = Point2(simd_dot(offset, frame.xDirection), simd_dot(offset, frame.yDirection))
            return try .init(frame: frame, center: center, diameter: diameter, depth: .blind(2))
        }
        let bottom = try await stock.planarFaceFrame(geometry: service) { $0.normal.z < -0.9 && abs($0.origin.z) < 1e-7 }
        let lower = try hole(at: 0, in: bottom.frame, diameter: 3)
        let (recessed, lowerFeature) = try await addBody(.hole(lower), inputs: [.target(stock.version), .face(stock.version, bottom.key)],
                                                         name: "Lower Blind Recess", to: history)
        let top = try await recessed.topFace(at: 10, geometry: service)
        let upper = try hole(at: 10, in: top.frame, diameter: 5)
        let (drilled, upperFeature) = try await addBody(.hole(upper), inputs: [.target(recessed.version), .face(recessed.version, top.key)],
                                                         name: "Upper Blind Hole", to: history)

        func rim(in body: EvaluatedBody, z: Double, radius: Double) -> DisplayMesh.CircularEdge? {
            let mesh = body.scene.mesh
            return mesh.circularEdges.first {
                abs($0.radius - radius) < 1e-7 && simd_distance(mesh.worldPoint($0.center), SIMD3(axis.x, axis.y, z)) < 1e-7
            }
        }
        XCTAssertEqual(stock.scene.properties.volume - recessed.scene.properties.volume, 4.5 * .pi, accuracy: 1e-6)
        XCTAssertEqual(recessed.scene.properties.volume - drilled.scene.properties.volume, 12.5 * .pi, accuracy: 1e-6)
        XCTAssertNotNil(rim(in: drilled, z: 0, radius: 1.5))
        XCTAssertNotNil(rim(in: drilled, z: 10, radius: 2.5))
        let originalNotes = try await ShopDrawingHoles.resolve(for: drilled, in: history.current, using: service)
        XCTAssertEqual(originalNotes.map(\.id), [lowerFeature.id, upperFeature.id])
        XCTAssertTrue(originalNotes.allSatisfy { $0.issue == nil })

        func trimHeight(_ millimeters: Int) throws -> DocumentParameter {
            try .init(name: "coaxial_trim_z", kind: .length, formula: .init("\(millimeters) mm", unit: .mm))
        }
        try await setParameters([trimHeight(5)], in: history)
        let profile = try await add(Feature.rectSketch(Point2(-1, -1), Point2(41, 31)), to: history)
        let clipFeature = try await add(Feature.extrude(profile.id, distance: 10, name: "Coaxial Clipping Solid"), to: history)
        let clip = try bodyFor(clipFeature.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 5))), inputs: [.target(clip.version)],
                                 name: "Set Lower Trim Height",
                                 expressions: [.init(field: .translation(2), formula: .init("coaxial_trim_z", unit: .mm))], to: history)
        let intersect = try await add(.boolean(.intersect), inputs: [.target(drilled.version), .tool(BodyVersion(clip.id, move.id))],
                                       name: "Trim Coaxial Plate", to: history)
        let result = BodyVersion(stock.id, intersect.id)
        let layout = try ShopDrawingSettings(bodyID: stock.id, sectionAxis: .x)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        let designation = "Ø5 mm · 2 mm deep"
        func check(_ part: PartEvaluation, intact: Bool) async throws {
            XCTAssertEqual(part.active, [stock.id: result])
            XCTAssertEqual(part.states[intersect.id], .valid)
            XCTAssertEqual(part.package.manifest.shopDrawings, [layout])
            let trimmed = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(trimmed.scene.properties.minimum.z, intact ? 5 : 9, accuracy: 1e-7)
            XCTAssertEqual(trimmed.scene.properties.maximum.z, 10, accuracy: 1e-7)
            let expectedVolume = intact ? 6_000 - 12.5 * Double.pi : 1_200 - 6.25 * Double.pi
            XCTAssertEqual(trimmed.scene.properties.volume, expectedVolume, accuracy: 1e-6)
            XCTAssertFalse(trimmed.scene.mesh.circularEdges.contains { abs($0.radius - 1.5) < 1e-7 })
            XCTAssertNotNil(rim(in: trimmed, z: 10, radius: 2.5))
            XCTAssertNotNil(rim(in: trimmed, z: intact ? 8 : 9, radius: 2.5))

            let sheet = try await ShopDrawingSheet.prepare(for: trimmed, named: "Coaxial Blind Holes",
                                                           sectionFraction: 0.5, sectionAxis: layout.sectionAxis,
                                                           in: part, geometry: service)
            XCTAssertEqual(sheet.holes.map(\.id), [upperFeature.id])
            let note = try XCTUnwrap(sheet.holes.first)
            let pdf = try ShopDrawingPDF.render(sheet)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            XCTAssertFalse(page.contains("Ø3 mm"))
            let lowerSource = try XCTUnwrap(BlueprintHoleCallout.Source(hole: lower, from: recessed.version, bodies: [trimmed], in: part))
            let lowerCallout = try await lowerSource.verify(using: service)
            XCTAssertNil(lowerCallout)
            let upperSource = try XCTUnwrap(BlueprintHoleCallout.Source(hole: upper, from: drilled.version, bodies: [trimmed], in: part))
            let upperCallout = try await upperSource.verify(using: service)
            if intact {
                XCTAssertNil(note.issue)
                XCTAssertEqual(note.lines, [designation])
                let center = try XCTUnwrap(sheet.centers(for: .top).first)
                XCTAssertEqual(center.id, ShopDrawingHoleCenter(featureID: upperFeature.id, position: .seed))
                assertDistance(center.world, SIMD3(axis.x, axis.y, 10), accuracy: 1e-7)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                XCTAssertTrue(page.contains(designation))

                var camera = Camera()
                camera.fit(minimum: trimmed.scene.properties.minimum, maximum: trimmed.scene.properties.maximum)
                camera.angles = Camera.Orientation.top.angles
                let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05,
                                                                    size: CGSize(width: 900, height: 600), displayScale: 2))
                let label = try XCTUnwrap(upperCallout?.label(in: projection, bodies: [trimmed], unit: .mm))
                XCTAssertEqual(label.lines, [designation])
                let edge = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: [trimmed], radius: 0.05))
                XCTAssertEqual(edge.version, result)
                XCTAssertEqual(edge.meshOrdinal, try XCTUnwrap(rim(in: trimmed, z: 10, radius: 2.5)).key)
            } else {
                XCTAssertNotNil(note.issue)
                XCTAssertTrue(note.lines.isEmpty)
                XCTAssertTrue(sheet.centers(for: .top).isEmpty)
                XCTAssertFalse(page.contains(designation))
                XCTAssertFalse(pdf.issues.isEmpty)
                XCTAssertNil(upperCallout)
            }
        }

        try await check(history.current, intact: true)
        try await setParameters([trimHeight(9)], in: history, checkDownstream: true)
        try await check(history.current, intact: false)
        history.undo()
        try await check(history.current, intact: true)
        history.redo()
        try await check(history.current, intact: false)
        history.undo()
        let reopened = try await roundTrip(history, named: "Coaxial Blind Holes.maccad")
        try await check(reopened, intact: true)
    }

    @MainActor func testBlueprintHoleCalloutRequiresIntactCavitiesAfterMachining() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let xy = SketchFrame(.xy)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let parameters = try HoleParameters(frame: xy.offsetAlongNormal(by: 10), center: Point2(15, 20), diameter: 4, depth: .blind(5),
                                            entrance: .counterbore(diameter: 8, depth: 1), pattern: .rectangular(grid))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let mesh = drilled.scene.mesh
        let corner = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.count >= 2 && points.allSatisfy { abs($0.x) < 1e-7 && abs($0.y) < 1e-7 }
        })
        let cornerKey = try XCTUnwrap(mesh.edgeReferences[corner.key])
        let (finished, finish) = try await addBody(.chamfer(0.8), inputs: [.target(drilled.version), .edge(drilled.version, cornerKey)], to: history)
        let move = try await add(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(100, 4, 3))),
                           inputs: [.target(finished.version)], to: history)
        func machine(_ a: Point2, _ b: Point2, z: Double, depth: Double, direction: ExtrudeParameters.Direction = .normal,
                     mode: ExtrudeParameters.Mode = .cut) async throws -> EvaluatedBody {
            let target = try firstBody(in: history), draft = try SketchDraft.rectangle(a, b)
            let profile = try await add(.sketch(.init(frame: xy, draft: draft, planeOffset: z)), inputs: [.datum(.xy)], to: history)
            let feature = try await add(.extrude(.init(distance: depth, direction: direction, mode: mode)),
                                  inputs: [.profile(profile.id), .target(target.version)], to: history)
            return try firstBody(in: history)
        }
        let machined = try await machine(Point2(87, 27), Point2(93, 34), z: 13, depth: 2, direction: .reverse)
        let machinedPart = history.current
        let path = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: machined, in: machinedPart))
        let intact = try await path.retainsCavity(using: service)
        XCTAssertTrue(intact)
        let movedFrame = path.frame, seed = SIMD3<Double>(80, 19, 13), copy = SIMD3<Double>(80, 49, 13)
        assertDistance(movedFrame.world(parameters.center), seed, accuracy: 1e-7)
        let currentCallout = try await ShopDrawingHoles.resolve(for: machined, in: machinedPart, using: service)
        XCTAssertEqual(currentCallout.map(\.id), [hole.id])
        let verified = try XCTUnwrap(currentCallout.first)
        XCTAssertNil(verified.issue)
        XCTAssertTrue(verified.lines.contains("Counterbore Ø8 mm · 1 mm deep"))
        XCTAssertEqual(verified.anchors.count, 2)
        for (actual, expected) in zip(verified.anchors, [seed, copy]) {
            assertDistance(actual, expected, accuracy: 1e-7)
        }
        func visibleEntrance(on body: EvaluatedBody) throws {
            let mesh = body.scene.mesh
            for center in [seed, copy] {
                XCTAssertTrue(mesh.circularEdges.contains {
                    abs($0.radius - 4) < 1e-7 && simd_distance(mesh.worldPoint($0.center), center) < 1e-7
                })
            }
            var camera = Camera()
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1,
                                                                size: CGSize(width: 800, height: 600), displayScale: 2))
            let anchors = BlueprintHoleAnchors(parameters: parameters, frame: movedFrame, mesh: mesh)
            let point = try XCTUnwrap(anchors.visiblePoint(in: projection, on: body.version, bodies: [body]))
            let hit = try XCTUnwrap(projection.pick(at: point, kind: .edge, in: [body], radius: 0.05))
            let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4, accuracy: 1e-7)
        }
        try visibleEntrance(on: machined)
        // Open the floor of the second blind hole from below. The counterbore
        // entrances survive, so their continued visibility alone cannot certify the label.
        let breached = try await machine(Point2(75, 44), Point2(85, 54), z: 3, depth: 6)
        try visibleEntrance(on: breached)
        let breachedPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: breached, in: history.current))
        let unchangedAfterBreakthrough = try await breachedPath.retainsCavity(using: service)
        XCTAssertFalse(unchangedAfterBreakthrough)
        let changedCallout = try await ShopDrawingHoles.resolve(for: breached, in: history.current, using: service)
        let unavailable = try XCTUnwrap(changedCallout.first)
        XCTAssertEqual(unavailable.id, hole.id)
        XCTAssertNotNil(unavailable.issue)
        XCTAssertTrue(unavailable.lines.isEmpty)
        XCTAssertTrue(unavailable.anchors.isEmpty)
        XCTAssertEqual(machined.scene.properties.volume - breached.scene.properties.volume, 600 - 4 * .pi, accuracy: 1e-5)
        history.open(machinedPart)
        _ = try await machine(Point2(66, 34), Point2(73, 40), z: 12, depth: 7, mode: .join)
        let raisedPart = history.current
        let roof = try await machine(Point2(66, 34), Point2(85, 54), z: 18, depth: 2, mode: .join)
        let roofPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: roof, in: history.current))
        let intactUnderRoof = try await roofPath.retainsCavity(using: service)
        XCTAssertTrue(intactUnderRoof)
        let roofCallouts = try await ShopDrawingHoles.resolve(for: roof, in: history.current, using: service)
        XCTAssertNil(try XCTUnwrap(roofCallouts.first).issue)

        // This pin hangs from the roof and stops inside the bore without touching its walls or floor.
        let obstructed = try await machine(Point2(79, 48), Point2(81, 50), z: 19, depth: 9, direction: .reverse, mode: .join)
        let obstructedPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: obstructed, in: history.current))
        let intactWithPin = try await obstructedPath.retainsCavity(using: service)
        XCTAssertFalse(intactWithPin)
        let obstructedCallouts = try await ShopDrawingHoles.resolve(for: obstructed, in: history.current, using: service)
        XCTAssertNotNil(try XCTUnwrap(obstructedCallouts.first).issue)

        history.open(raisedPart)
        let sealedEntry = try await machine(Point2(66, 34), Point2(85, 54), z: 13, depth: 2, mode: .join)
        let sealedEntryPath = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: sealedEntry, in: history.current))
        let intactAtEntry = try await sealedEntryPath.retainsCavity(using: service)
        XCTAssertFalse(intactAtEntry)

        history.open(machinedPart)
        let supportForPilot = try await Self.topFace(of: machined, at: 13, geometry: service)
        let pilot = try HoleParameters(frame: xy.offsetAlongNormal(by: 13), center: Point2(90, 50),
                                       diameter: 4, depth: .throughAll)
        let (piloted, _) = try await addBody(.hole(pilot), inputs: [.target(machined.version), .face(machined.version, supportForPilot.key)], to: history)
        _ = try await machine(Point2(94, 48), Point2(97, 52), z: 1, depth: 3, mode: .join)
        let sealedExit = try await machine(Point2(86, 46), Point2(97, 54), z: 2, depth: 1, mode: .join)
        let sealedExitPath = try XCTUnwrap(BlueprintHolePath(from: piloted.version, to: sealedExit, in: history.current))
        let intactAtExit = try await sealedExitPath.retainsCavity(using: service)
        XCTAssertFalse(intactAtExit)
    }

    func testISO286H7FitsUseClosedUpperDiameterBandsAndSignedShaftLimits() throws {
        let g = try ShopShaftFit.Pair.g6.calculate(40)
        XCTAssertEqual(g.bore.maximum, 40.025, accuracy: 1e-10)
        XCTAssertEqual(g.shaft.maximum, 39.991, accuracy: 1e-10)
        XCTAssertEqual(g.minimumClearance, 0.009, accuracy: 1e-10)
        XCTAssertEqual(g.maximumClearance, 0.05, accuracy: 1e-10)
        XCTAssertEqual(try ShopShaftFit.Pair.h6.calculate(50).maximumClearance, 0.041, accuracy: 1e-10)
        XCTAssertEqual(try ShopShaftFit.Pair.h6.calculate(50.001).maximumClearance, 0.049, accuracy: 1e-10)
        XCTAssertEqual(try ShopShaftFit.Pair.k6.calculate(40).kind, .transition)
        XCTAssertEqual(try ShopShaftFit.Pair.p6.calculate(120).maximumClearance, -0.002, accuracy: 1e-10)
        XCTAssertThrowsError(try ShopShaftFit.Pair.g6.calculate(121))
        XCTAssertThrowsError(try ShopShaftFit.Pair.p6.calculate(0))
    }

    func testWorstCaseStackDistinguishesContactFromSmallClearance() throws {
        let stack = try ShopToleranceStack([
            .init(nominal: 0.3, lower: -0.01, upper: 0.01, direction: .add),
            .init(nominal: 0.1, lower: -0.02, upper: -0.01, direction: .subtract),
            .init(nominal: 0.2, lower: 0, upper: 0, direction: .subtract)
        ])
        XCTAssertEqual(stack.nominal, 0)
        XCTAssertEqual(stack.minimum, 0)
        XCTAssertEqual(stack.maximum, 0.03, accuracy: 1e-15)
        let inchContact = try ShopToleranceStack([
            .init(nominal: 0.3 * LengthUnit.inch.multiplier, lower: 0, upper: 0, direction: .add),
            .init(nominal: 0.1 * LengthUnit.inch.multiplier, lower: 0, upper: 0, direction: .subtract),
            .init(nominal: 0.2 * LengthUnit.inch.multiplier, lower: 0, upper: 0, direction: .subtract)
        ])
        XCTAssertEqual(inchContact.nominal, 0)
        let fine = try ShopToleranceStack([
            .init(nominal: 100_000, lower: 0, upper: 0, direction: .add),
            .init(nominal: 1e-10, lower: 0, upper: 0, direction: .add),
            .init(nominal: 100_000, lower: 0, upper: 0, direction: .subtract)
        ])
        XCTAssertEqual(fine.minimum, 1e-10, accuracy: 1e-20)
    }

    func testWorstCaseStackReversesSubtractedAsymmetricLimits() throws {
        let stack = try ShopToleranceStack([
            .init(nominal: 50, lower: -0.05, upper: 0.02, direction: .add),
            .init(nominal: 30, lower: 0, upper: 0.01, direction: .subtract),
            .init(nominal: 19.9, lower: -0.02, upper: 0, direction: .subtract)
        ])
        XCTAssertEqual(stack.nominal, 0.1, accuracy: 1e-10)
        XCTAssertEqual(stack.minimum, 0.04, accuracy: 1e-10)
        XCTAssertEqual(stack.maximum, 0.14, accuracy: 1e-10)
        XCTAssertThrowsError(try ShopToleranceStack([]))
    }

    func testShaftFitChecksOppositeDiameterLimitsAndSignedDeviations() throws {
        let shaft = try ShopShaftFit.Limits(diameter: 40, lower: -0.02, upper: 0.01)
        let bore = try ShopShaftFit.Limits(diameter: 40, lower: 0, upper: 0.025)
        let mixed = ShopShaftFit(shaft: shaft, bore: bore)
        XCTAssertEqual(mixed.kind, .transition)
        XCTAssertEqual(mixed.minimumClearance, -0.01, accuracy: 1e-10)
        XCTAssertEqual(mixed.maximumClearance, 0.045, accuracy: 1e-10)
        let sliding = try ShopShaftFit(shaft: .init(diameter: 40, lower: -0.02, upper: -0.01), bore: bore)
        XCTAssertEqual(sliding.kind, .clearance)
        XCTAssertEqual(sliding.minimumClearance, 0.01, accuracy: 1e-10)
        let pressed = try ShopShaftFit(shaft: .init(diameter: 40, lower: 0.03, upper: 0.04), bore: bore)
        XCTAssertEqual(pressed.kind, .interference)
        XCTAssertEqual(pressed.maximumClearance, -0.005, accuracy: 1e-10)
        let exact = try ShopShaftFit.Limits(diameter: 40)
        XCTAssertEqual(ShopShaftFit(shaft: exact, bore: exact).kind, .lineToLine)
        XCTAssertEqual(ShopShaftFit(shaft: exact, bore: bore).kind, .clearance)
        XCTAssertEqual(ShopShaftFit(shaft: bore, bore: exact).kind, .interference)
        XCTAssertThrowsError(try ShopShaftFit.Limits(diameter: 1, lower: -1))
        XCTAssertThrowsError(try ShopShaftFit.Limits(diameter: 1, lower: 0.02, upper: 0.01))
        XCTAssertThrowsError(try ShopShaftFit.Limits(diameter: .infinity))
        XCTAssertThrowsError(try ShopShaftFit.Limits(diameter: 1, upper: .nan))
    }

    func testShaftFitCopiesUnsignedTurningMagnitudesAsSignedOffsets() throws {
        let tolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.01, lower: 0.02)
        var input = ShopFitInput(rim: .init(diameter: 40, reference: nil), tolerance: tolerance, unit: .mm)
        let range = try input.limits(in: .mm, name: "Shaft")
        XCTAssertEqual(range.minimum, 39.98, accuracy: 1e-10)
        XCTAssertEqual(range.maximum, 40.01, accuracy: 1e-10)
        input.upper = ""
        input.lower = "-1 mm"
        XCTAssertEqual(try input.limits(in: .mm, name: "Shaft").maximum, 40)
        input.lower = "+1 mm"
        XCTAssertThrowsError(try input.limits(in: .mm, name: "Shaft"))
    }

    @MainActor func testTurningScheduleTracksRebuiltShouldersAndPaginates() async throws {
        let history = makeHistory(geometry: geometry)
        let package = try await PartTemplate.steppedShaft.makePackage(using: geometry)
        history.open(try await history.prepareOpen(package))
        let shaft = try firstBody(in: history)
        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(forBodyID: shaft.id, sectionPosition: .fraction(0.5),
                                               in: history.current, geometry: geometry)
        }
        let first = try await prepare()
        let schedule = try ShopTurningSchedule(axis: .x, mesh: first.mesh, origin: first.origin)
        XCTAssertEqual(schedule.datum, -48, accuracy: 1e-6)
        func shoulder(_ schedule: ShopTurningSchedule, at x: Double, journal: Double) throws {
            let station = try XCTUnwrap(schedule.stations.first { abs($0.coordinate - x) < 0.000001 })
            XCTAssertEqual(station.diameters.count, 2)
            XCTAssertEqual(try XCTUnwrap(station.diameters.first), journal, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(station.diameters.last), journal - 6, accuracy: 1e-6)
        }
        try shoulder(schedule, at: 40, journal: 40)
        let rim = try XCTUnwrap(schedule.stations.first { abs($0.coordinate - 40) < 0.000001 }?.rims.first?.reference)
        let fit = try ShopDrawingSettings.DimensionTolerance(upper: 0.01, lower: 0.02)
        let other = try XCTUnwrap(schedule.stations.first { abs($0.coordinate - 40) < 0.000001 }?.rims.last?.reference)
        typealias Note = ShopDrawingSettings.RimCallout
        let notes = try [rim: Note(datum: "A", control: .circularity, toleranceMM: 0.01, raMicrometers: 0.8),
                         other: Note(control: .circularRunout, toleranceMM: 0.02, relativeTo: "A")]
        XCTAssertThrowsError(try Note(control: .circularity, toleranceMM: 0.01, relativeTo: "A"))
        XCTAssertThrowsError(try Note(control: .circularRunout, toleranceMM: 0))
        XCTAssertThrowsError(try Note(raMicrometers: -0.8))
        XCTAssertThrowsError(try Note.validate([rim: Note(datum: "A"), other: Note(datum: "A")]))
        XCTAssertThrowsError(try Note.validate([other: Note(control: .circularRunout, toleranceMM: 0.02, relativeTo: "A")]))
        XCTAssertEqual(schedule.profiles(all: false, callouts: notes, paperSize: .a3), [[9]])
        XCTAssertEqual(schedule.profiles(all: true, callouts: notes, paperSize: .a3).count, 4)
        let settings = try ShopDrawingSettings(bodyID: shaft.id, turningAxis: .x, turningTolerances: [rim: fit],
                                               shaftDimensions: true, rimCallouts: notes, paperSize: .a4)
        let encoded = try JSONEncoder().encode(settings)
        let recovered = try JSONDecoder().decode(ShopDrawingSettings.self, from: encoded)
        let draft = ShopDrawingLayoutDraft(layout: recovered)
        XCTAssertEqual(try draft.settings(for: shaft.id), settings)
        XCTAssertThrowsError(try ShopDrawingPDF.render(first, turningAxis: .x, turningTolerances: ["missing": fit]))
        XCTAssertThrowsError(try schedule.validate([rim: .init(upper: 0, lower: 40)]))
        XCTAssertThrowsError(try ShopDrawingPDF.render(first, turningAxis: .y))
        let ordinary = try ShopDrawingPDF.render(first)
        XCTAssertEqual(PDFDocument(data: ordinary.data)?.pageCount, 1)
        let rendered = try ShopDrawingPDF.render(first, turningAxis: recovered.turningAxis,
                                                 turningTolerances: recovered.turningTolerances, shaftDimensions: recovered.shaftDimensions,
                                                 rimCallouts: recovered.rimCallouts, paperSize: .a4)
        XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined())
        let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
        XCTAssertGreaterThan(pdf.pageCount, 2)
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("TURNING SCHEDULE"))
        XCTAssertEqual(pdf.pageCount, 8)
        XCTAssertTrue(text.contains("SHAFT DIMENSIONS"))
        XCTAssertTrue(text.contains("Ø" + first.dimensionLabel(40, tolerance: fit, includingUnit: false)), text)
        XCTAssertTrue(text.contains("Sheet \(pdf.pageCount) of \(pdf.pageCount)"))
        let viewport = ShopDrawingPreviewViewport()
        viewport.show(pdf)
        viewport.changePage(by: 1)
        XCTAssertEqual(viewport.reading.page, 1)

        var updated = history.current.package
        var parameters = try XCTUnwrap(updated.manifest.parameters)
        for (name, value) in [("journal_diameter", "44 mm"), ("journal_length", "53 mm")] {
            let index = try XCTUnwrap(parameters.firstIndex { $0.name == name })
            parameters[index] = try DocumentParameter(name: name, kind: .length, formula: ParameterFormula(value, unit: .mm))
        }
        updated.manifest.setParameters(parameters)
        try history.commit(try await history.prepareParameterEdit(updated))
        let next = try await prepare()
        let rebuilt = try ShopTurningSchedule(axis: .x, mesh: next.mesh, origin: next.origin)
        try shoulder(rebuilt, at: 53, journal: 44)
        XCTAssertFalse(rebuilt.stations.contains { abs($0.coordinate - 40) < 0.000001 })
        let revised = try ShopDrawingPDF.render(next, turningAxis: recovered.turningAxis,
                                                turningTolerances: recovered.turningTolerances, rimCallouts: recovered.rimCallouts,
                                                paperSize: .a3)
        let replacement = try XCTUnwrap(PDFDocument(data: revised.data))
        let revisedText = try XCTUnwrap(replacement.string)
        XCTAssertEqual(replacement.pageCount, 3)
        let profile = try XCTUnwrap(replacement.page(at: 2)?.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for expected in ["S10", "X = 53 mm", "Ø44", "Ø38", "Ra 0.8", "0.02"] {
            XCTAssertTrue(profile.contains(expected), profile)
        }
        XCTAssertTrue(revisedText.contains("Ø" + next.dimensionLabel(44, tolerance: fit, includingUnit: false)), revisedText)
        viewport.show(replacement)
        XCTAssertTrue(viewport.view.currentPage === replacement.page(at: 1))
    }

    func testShopDrawingSettingsDecodeLegacyDefaultsAndRejectMalformedValues() throws {
        let legacy = try ShopDrawingSettings(bodyID: CADID(), sectionFraction: 0.4)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let data = try encoder.encode(legacy)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let decoded = try decoder.decode(ShopDrawingSettings.self, from: data)
        let switches: [(String, KeyPath<ShopDrawingSettings, Bool>)] = [
            ("centerMarks", \.centerMarks), ("boltCircles", \.boltCircles),
            ("hiddenEdges", \.hiddenEdges), ("isometricView", \.isometricView)
        ]
        for (key, flag) in switches {
            XCTAssertNil(record[key], key)
            XCTAssertFalse(decoded[keyPath: flag], key)

            var enabled = record
            enabled[key] = true
            let bytes = try JSONSerialization.data(withJSONObject: enabled)
            let layout = try decoder.decode(ShopDrawingSettings.self, from: bytes)
            for (otherKey, otherFlag) in switches {
                XCTAssertEqual(layout[keyPath: otherFlag], otherKey == key, "Decoded \(otherKey) with only \(key) set")
            }
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(layout)) as? [String: Any])
            XCTAssertEqual(encoded[key] as? Bool, true, key)
        }
        XCTAssertNil(record["turningAxis"])
        XCTAssertNil(record["turningTolerances"])
        XCTAssertNil(decoded.turningAxis)
        XCTAssertNil(record["paperSize"])
        XCTAssertNil(record["printScale"])
        XCTAssertNil(record["titleBlock"])
        XCTAssertEqual(decoded.paperSize, .a3)
        XCTAssertEqual(decoded.printScale, .automatic)
        XCTAssertTrue(decoded.titleBlock.isEmpty)

        let title = try ShopDrawingSettings.TitleBlock(partNumber: "  BRK-1042  ", drawingRevision: "D2", material: "6061-T6 aluminum")
        let compact = try ShopDrawingSettings(bodyID: legacy.bodyID, paperSize: .a4, printScale: .halfSize, titleBlock: title)
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(compact)) as? [String: Any])
        XCTAssertEqual(encoded["paperSize"] as? String, "A4")
        XCTAssertEqual(encoded["printScale"] as? String, "1:2")
        XCTAssertEqual((encoded["titleBlock"] as? [String: String])?["partNumber"], "BRK-1042")

        let materialOnly = try ShopDrawingSettings.TitleBlock(partNumber: "", drawingRevision: "", material: "AISI 1018")
        let sparse = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(materialOnly)) as? [String: String])
        XCTAssertEqual(sparse, ["material": "AISI 1018"])

        let invalidValues: [(String, Any)] = [
            ("centerMarks", "on"), ("boltCircles", "on"), ("hiddenEdges", "show"), ("isometricView", "show"),
            ("turningAxis", "w"), ("turningTolerances", ["": ["upper": 0, "lower": 0]]),
            ("paperSize", "Legal"), ("printScale", "3:2"),
            ("titleBlock", ["partNumber": "BRK\n1042"]), ("titleBlock", ["drawingRevision": 12]),
            ("titleBlock", ["material": NSNull()]), ("titleBlock", ["material": String(repeating: "W", count: 97)]),
            ("titleBlock", ["unknownField": "Invalid"])
        ]
        for (key, value) in invalidValues {
            var malformed = record
            malformed[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: malformed)
            XCTAssertThrowsError(try decoder.decode(ShopDrawingSettings.self, from: bytes), "\(key) rejected \(value)")
        }
    }

    @MainActor func testShopDrawingSettingsUndoRedoAndReopenPerBody() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        let (_, secondExtrusion) = try await makeStock(in: history, origin: Point2(80, 0), thickness: 8)
        let second = try bodyFor(secondExtrusion.id, in: history)
        let original = try ShopDrawingSettings(bodyID: stock.id, sectionFraction: 0.4, centerMarks: true)
        let title = try ShopDrawingSettings.TitleBlock(partNumber: "BRK-1042", drawingRevision: "D2", material: "6061-T6 aluminum")
        let materialOnly = try ShopDrawingSettings.TitleBlock(partNumber: "", drawingRevision: "", material: "AISI 1018")
        let other = try ShopDrawingSettings(bodyID: second.id, printScale: .oneFifth, titleBlock: materialOnly)
        let updated = try ShopDrawingSettings(bodyID: stock.id, sectionFraction: 0.4, sectionAxis: .x,
                                              centerMarks: true, boltCircles: true, hiddenEdges: true, isometricView: true,
                                              paperSize: .a4, printScale: .halfSize, titleBlock: title)
        XCTAssertTrue(try history.saveShopDrawing(original))
        XCTAssertTrue(try history.saveShopDrawing(other))
        XCTAssertTrue(try history.saveShopDrawing(updated))
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [updated, other], "After saving")

        history.undo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [original, other], "After undo")
        history.redo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [updated, other], "After redo")

        let reopened = try await roundTrip(history, named: "Drawing Settings.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [updated, other], "After reopening")
    }

    @MainActor func testShopDrawingBoltCircleUpdatesPrintSpanAndRequiresVisibleRims() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let orbit = Point2(27, 18)
        let circular = try CircularCutPattern(count: 4, center: orbit, sweep: 2 * .pi)
        let pitchFormula = try ParameterFormula("drawing_pitch", unit: .mm)

        func patternedHole(omitting omissions: Set<HolePatternPosition> = []) throws -> HoleParameters {
            let pitch = try HoleParameters.PitchCircle(diameter: 20, seedAngle: 0)
            return try HoleParameters(frame: top.frame, center: orbit + Point2(10, 0), diameter: 4,
                                      depth: .throughAll, pattern: .circular(circular), pitchCircle: pitch,
                                      omittedPositions: omissions)
        }
        func parameter(_ pitch: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "drawing_pitch", kind: .length, formula: ParameterFormula("\(pitch) mm", unit: .mm))
        }
        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Bolt Circle Plate",
                                               sectionFraction: 0.5, in: history.current, geometry: service)
        }
        func circle(in drawing: ShopDrawingSheet) throws -> ShopDrawingHole.BoltCircle {
            XCTAssertEqual(drawing.boltCircles(in: .top).count, 1)
            XCTAssertTrue(drawing.boltCircles(in: .front).isEmpty)
            XCTAssertTrue(drawing.boltCircles(in: .right).isEmpty)
            XCTAssertTrue(drawing.boltCircles(in: drawing.sectionView).isEmpty)
            return try XCTUnwrap(drawing.boltCircles(in: .top).first)
        }

        let hole = Feature(.hole(try patternedHole()), inputs: [.target(stock.version), .face(stock.version, top.key)],
                           expressions: [FeatureExpression(field: .pitchDiameter, formula: pitchFormula)])
        var package = history.current.package
        package.manifest.setParameters([try parameter(20)])
        package.manifest.features.append(hole)
        try history.commit(try await history.prepare(package))
        let initial = try await prepare()
        let initialCircle = try circle(in: initial)
        assertDistance(initialCircle.center, top.frame.world(orbit), accuracy: 1e-7)
        XCTAssertEqual(initialCircle.radius, 10, accuracy: 1e-7)

        let unmarked = try ShopDrawingPDF.render(initial, printScale: .actualSize)
        let marked = try ShopDrawingPDF.render(initial, boltCircles: true, printScale: .actualSize)
        XCTAssertEqual(unmarked.issues, marked.issues)
        XCTAssertEqual(try drawingCircleCount(diameter: 20, in: unmarked), 0)
        XCTAssertEqual(try drawingCircleCount(diameter: 20, in: marked), 1)

        package = history.current.package
        package.manifest.setParameters([try parameter(30)])
        try history.commit(try await history.prepare(package))
        let rebuilt = try await prepare()
        XCTAssertEqual(try circle(in: rebuilt).radius, 15, accuracy: 1e-7)
        let rebuiltPDF = try ShopDrawingPDF.render(rebuilt, boltCircles: true, printScale: .actualSize)
        XCTAssertEqual(try drawingCircleCount(diameter: 20, in: rebuiltPDF), 0)
        XCTAssertEqual(try drawingCircleCount(diameter: 30, in: rebuiltPDF), 1)

        try await editFeature(hole.id, in: history) {
            $0.parameters = .hole(try patternedHole(omitting: [.circular(instance: 2), .circular(instance: 3), .circular(instance: 4)]))
        }
        let afterOmission = try await prepare()
        XCTAssertEqual(afterOmission.centers(for: .top).count, 1)
        XCTAssertTrue(afterOmission.boltCircles(in: .top).isEmpty)
        let omittedPDF = try ShopDrawingPDF.render(afterOmission, boltCircles: true, printScale: .actualSize)
        XCTAssertTrue(omittedPDF.issues.isEmpty)
        XCTAssertEqual(try drawingCircleCount(diameter: 30, in: omittedPDF), 0)
    }

    private func drawingCircleCount(diameter: Double, in drawing: ShopDrawingPDF) throws -> Int {
        final class CirclePaths {
            var current: [CGPDFReal] = []
            var spans: [CGPDFReal] = []
        }
        let paths = CirclePaths()
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            guard let info else { return }
            let paths = Unmanaged<CirclePaths>.fromOpaque(info).takeUnretainedValue()
            paths.current.removeAll()
            var x: CGPDFReal = 0, y: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x) { paths.current.append(x) }
        }
        CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
            guard let info else { return }
            let paths = Unmanaged<CirclePaths>.fromOpaque(info).takeUnretainedValue()
            var y: CGPDFReal = 0, x: CGPDFReal = 0
            if CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x) { paths.current.append(x) }
        }
        CGPDFOperatorTableSetCallback(table, "S") { _, info in
            guard let info else { return }
            let paths = Unmanaged<CirclePaths>.fromOpaque(info).takeUnretainedValue()
            if paths.current.count == 5, let min = paths.current.min(), let max = paths.current.max() {
                paths.spans.append(max - min)
            }
            paths.current.removeAll()
        }
        let document = try XCTUnwrap(PDFDocument(data: drawing.data))
        let page = try XCTUnwrap(document.page(at: 0)?.pageRef)
        let stream = try XCTUnwrap(CGPDFContentStreamCreateWithPage(page))
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = try XCTUnwrap(CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(paths).toOpaque()))
        defer { CGPDFScannerRelease(scanner) }
        withExtendedLifetime(document) { XCTAssertTrue(CGPDFScannerScan(scanner)) }
        return paths.spans.filter { abs($0 - diameter * 72 / 25.4) < 0.01 }.count
    }

    @MainActor func testNorthAmericanShopDrawingPaperSizesPersistAndRetainPhysicalScale() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(44, 30), thickness: 8, geometry: service)
        let (_, secondExtrusion) = try await makeStock(in: history, size: Point2(44, 30), origin: Point2(80, 0), thickness: 8)
        let second = try bodyFor(secondExtrusion.id, in: history)
        let letter = try ShopDrawingSettings(bodyID: stock.id, paperSize: .letter, printScale: .actualSize)
        let tabloid = try ShopDrawingSettings(bodyID: second.id, paperSize: .tabloid, printScale: .doubleSize)
        XCTAssertTrue(try history.saveShopDrawing(letter))
        XCTAssertTrue(try history.saveShopDrawing(tabloid))
        let reopened = try await roundTrip(history, named: "North American Drawing Paper Sizes.maccad")
        for (setting, name, size, scale) in [(letter, "Letter", CGSize(width: 792, height: 612), "1:1"),
                                             (tabloid, "Tabloid", CGSize(width: 1224, height: 792), "2:1")] {
            let restored = try XCTUnwrap(reopened.package.manifest.shopDrawings.first { $0.bodyID == setting.bodyID })
            XCTAssertEqual(restored, setting)
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any])
            XCTAssertEqual(record["paperSize"] as? String, name)

            let body = try XCTUnwrap(reopened.bodies.first { $0.id == setting.bodyID })
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Drilling Plate", sectionFraction: 0.5,
                                                           in: reopened, geometry: service)
            let drawing = try ShopDrawingPDF.render(sheet, paperSize: restored.paperSize, printScale: restored.printScale)
            XCTAssertTrue(drawing.issues.isEmpty, drawing.issues.joined(separator: " "))
            let pdf = try XCTUnwrap(PDFDocument(data: drawing.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let page = try XCTUnwrap(pdf.page(at: 0))
            XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(origin: .zero, size: size))
            let pageText = try XCTUnwrap(page.string)
            for label in ["\(name) landscape", "Scale \(scale) at full size", "Top", "Front", "Right", "Section A"] {
                XCTAssertTrue(pageText.contains(label), label)
            }
            let ratio = try XCTUnwrap(restored.printScale.ratio)
            try withExtendedLifetime(pdf) {
                try assertDrawingHasHorizontalVectorSpan(44 * ratio * 72 / 25.4, on: page)
            }
        }
    }

    @MainActor func testShopDrawingIdentifiesSameNamedBodiesInTheSheetAndPDFTitle() async throws {
        let service = geometry
        let (history, first, _) = try await makeStockHistory(size: Point2(60, 40), thickness: 8, geometry: service)
        let (_, secondExtrusion) = try await makeStock(in: history, size: Point2(24, 18), origin: Point2(80, 0), thickness: 10)
        let second = try bodyFor(secondExtrusion.id, in: history)

        func nameBoth(_ name: String) async throws {
            try await edit(history) { package in
                for index in package.manifest.bodies.indices {
                    package.manifest.bodies[index].name = name
                }
            }
        }

        func checkSheet(_ id: CADID, size: SIMD3<Double>, title: String, heading: String,
                        paper: ShopDrawingSettings.PaperSize = .a3) async throws {
            let part = history.current
            let version = try XCTUnwrap(part.active[id])
            let body = try XCTUnwrap(part.versions[version])
            let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: .fraction(0.5),
                                                           in: part, geometry: service)
            XCTAssertEqual(sheet.source.bodyID, id)
            XCTAssertEqual(sheet.bodyName, title)
            assertDistance(sheet.size, size, accuracy: 1e-8)
            let rendered = try ShopDrawingPDF.render(sheet, paperSize: paper)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(pdf.pageCount, 1)
            XCTAssertEqual(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, title + " - Shop Drawing")
            let text = try XCTUnwrap(pdf.page(at: 0)?.string)
            XCTAssertTrue(text.contains(heading), text)
        }

        try await nameBoth("Fixture Blank")
        try await checkSheet(first.id, size: SIMD3(60, 40, 8),
                             title: "Fixture Blank (1 of 2)", heading: "Fixture Blank (1 of 2)")
        try await checkSheet(second.id, size: SIMD3(24, 18, 10),
                             title: "Fixture Blank (2 of 2)", heading: "Fixture Blank (2 of 2)")

        let longName = Array(repeating: "Machined fixture blank", count: 5).joined(separator: " ")
        try await nameBoth(longName)
        try await checkSheet(second.id, size: SIMD3(24, 18, 10),
                             title: longName + " (2 of 2)", heading: "(2 of 2)", paper: .letter)
    }

    @MainActor func testExplodedAssemblyDrawingUsesSavedStableOffsetsAndBlocksUnavailableGroups() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(thickness: 6, geometry: service)
        let (_, capFeature) = try await makeStock(in: history, size: Point2(26, 18), origin: Point2(10, 8), thickness: 3)
        let (_, pinFeature) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(53, 26), thickness: 12)
        let cap = try bodyFor(capFeature.id, in: history), pin = try bodyFor(pinFeature.id, in: history)
        let capGroup = try ExplodedViewLayout.Group(name: "Cap", bodyIDs: [cap.id], direction: SIMD3(0, 0, 8), distance: 60)
        let pinGroup = try ExplodedViewLayout.Group(name: "Pin", bodyIDs: [pin.id], direction: SIMD3(3, 4, 0), distance: 25)
        let layout = try ExplodedViewLayout(groups: [capGroup, pinGroup])
        XCTAssertTrue(try history.saveExplodedView(layout))
        let reopened = try await roundTrip(history, named: "Exploded Bracket.maccad")
        XCTAssertEqual(reopened.package.manifest.explodedView, layout)
        history.open(reopened)
        let before = history.current.package.manifest

        func assemble() async throws -> ExplodedAssemblyDrawing {
            try await ExplodedAssemblyDrawing.prepare(for: history.current, geometry: service, title: "Exploded Bracket")
        }
        let drawing = try await assemble()
        XCTAssertEqual(drawing.bodies.map(\.id), [base.id, cap.id, pin.id])
        XCTAssertEqual(drawing.bodies.map(\.offset), [.zero, SIMD3(0, 0, 60), SIMD3(15, 20, 0)])
        let group = try XCTUnwrap(drawing.groups.first)
        XCTAssertEqual(group.id, capGroup.id)
        XCTAssertEqual(group.bodyIDs, [cap.id])
        let projected = ShopDrawingSheet.View.isometric.project(SIMD3(0, 0, 60))
        assertDistance(group.to - group.from, projected, accuracy: 1e-10)
        let leader = try XCTUnwrap(group.leader)
        XCTAssertTrue(drawing.outlines.contains { $0.contains(leader) })
        XCTAssertNotEqual(leader, group.to, "The leader attaches to visible geometry, independently of the motion arrow.")
        let rendered = try drawing.render()
        XCTAssertTrue(rendered.issues.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0))
        let pageBox = page.bounds(for: .mediaBox)
        XCTAssertEqual(pageBox.width * 25.4 / 72, 420, accuracy: 0.01)
        XCTAssertEqual(pageBox.height * 25.4 / 72, 297, accuracy: 0.01)
        let text = try XCTUnwrap(page.string)
        for label in ["EXPLODED ASSEMBLY", "Exploded Bracket", "Cap", "Pin", "60 mm", "Sampled vector linework"] {
            XCTAssertTrue(text.contains(label), text)
        }
        XCTAssertGreaterThan(try drawingVectorSpans(on: page).count, 12)
        XCTAssertEqual(history.current.package.manifest, before)

        XCTAssertTrue(try history.setBodyVisibility(false, for: [pin.id]))
        let hidden = try await assemble()
        XCTAssertEqual(hidden.bodies.map(\.id), [base.id, cap.id])
        XCTAssertEqual(hidden.groups.map(\.id), [capGroup.id])
        XCTAssertEqual(hidden.hiddenBodyCount, 1)
        let inventory = PartsList.build(from: history.current)
        XCTAssertThrowsError(try drawing.balloons(for: inventory), "Never pair balloons with an older projection.")
        let items = try hidden.balloons(for: inventory).flatMap { $0 }
        XCTAssertEqual(items.count, 3)
        for entry in items {
            XCTAssertEqual(entry.row, inventory.rows[entry.item - 1])
            if entry.row.memberIDs.contains(pin.id) { XCTAssertNil(entry.target) }
            else { XCTAssertNotNil(entry.target) }
        }
        let legend = try XCTUnwrap(PDFDocument(data: hidden.render(partsList: inventory).data)?.string)
        XCTAssertTrue(legend.split(whereSeparator: \.isWhitespace).joined(separator: " ").contains("Item 3 · Qty 1 · Hidden"), legend)
        XCTAssertTrue(hidden.issues.isEmpty)
        XCTAssertEqual(history.current.package.manifest.explodedView, layout)

        let suppression = try await prepareFeatureEdit(capFeature.id, in: history, deletingOrSuppressing: capFeature.id) {
            $0.enabled = false
        }
        try history.commit(suppression)
        let partial = try await assemble()
        XCTAssertEqual(partial.bodies.map(\.id), [base.id])
        XCTAssertTrue(partial.groups.isEmpty)
        XCTAssertTrue(partial.issues.contains { $0.contains("Cap: unavailable") })
        XCTAssertFalse(try partial.render().issues.isEmpty)
        XCTAssertEqual(history.current.package.manifest.explodedView, layout)
        history.undo()
        let restored = try await assemble()
        XCTAssertTrue(restored.issues.isEmpty)
        XCTAssertEqual(restored.groups.first?.id, capGroup.id)
    }

    func testAssemblyDrawingProjectsFullExplodedLayoutAndRejectsExtraBody() async throws {
        let service = geometry
        let block = try await service.box(width: 1, depth: 1, height: 1)
        let limit = ExplodedViewLayout.maximumBodyCount
        XCTAssertEqual(limit, 1_000)
        let right = SIMD3<Double>(1, 0, 0), view = SIMD3<Double>(0, 0, 1)
        var grid = (0..<limit).map { index in
            (solid: block, offset: SIMD3<Double>(Double(index % 40) * 2, Double(index / 40) * 2, 0))
        }
        let drawing = try await service.assemblyDrawingProjection(of: grid, origin: .zero, right: right, towardViewer: view)
        XCTAssertEqual(Set(drawing.visibleAnchors.compactMap { $0 }).count, limit)

        grid.append((block, SIMD3(80, 0, 0)))
        do {
            _ = try await service.assemblyDrawingProjection(of: grid, origin: .zero, right: right, towardViewer: view)
            XCTFail("A visible body beyond the layout limit must not be silently dropped.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .unsupportedTopology)
            XCTAssertTrue(error.message.contains("\(limit) visible bodies"), error.message)
        }
    }

    func testExplodedAssemblyLineworkHidesOverlappingRearBody() async throws {
        let service = geometry
        let near = try await service.box(width: 40, depth: 40, height: 2)
        let far = try await service.box(width: 6, depth: 6, height: 2)
        let view = SIMD3<Double>(0, 0, 1), right = SIMD3<Double>(1, 0, 0)
        let nearPlaced = (solid: near, offset: SIMD3<Double>(0, 0, 8))
        let farPlaced = (solid: far, offset: SIMD3<Double>(10, 10, 0))
        let opaque = try await service.assemblyDrawingProjection(of: [nearPlaced], origin: .zero, right: right, towardViewer: view)
        let stacked = try await service.assemblyDrawingProjection(of: [nearPlaced, farPlaced], origin: .zero, right: right, towardViewer: view)
        let separated = try await service.assemblyDrawingProjection(of: [nearPlaced, (far, SIMD3(70, 10, 0))],
                                                                   origin: .zero, right: right, towardViewer: view)
        XCTAssertFalse(opaque.lines.isEmpty)
        XCTAssertEqual(stacked.lines.count, opaque.lines.count)
        XCTAssertEqual(Set(stacked.lines.flatMap { $0 }), Set(opaque.lines.flatMap { $0 }))
        XCTAssertNotNil(try XCTUnwrap(stacked.visibleAnchors.first))
        XCTAssertNil(try XCTUnwrap(stacked.visibleAnchors.last))
        XCTAssertGreaterThan(separated.lines.count, opaque.lines.count)
        let revealedAnchor = try XCTUnwrap(try XCTUnwrap(separated.visibleAnchors.last))
        XCTAssertGreaterThan(revealedAnchor.x, 70)
        XCTAssertTrue(separated.lines.contains { $0.contains(revealedAnchor) })
        let movedToLimit = try await service.assemblyDrawingProjection(of: [(near, SIMD3(100_000, 0, 8))],
                                                                      origin: SIMD3(100_010, 0, 0), right: right, towardViewer: view)
        XCTAssertFalse(movedToLimit.lines.isEmpty, "A transient exploded origin can be beyond the model envelope.")
    }

    @MainActor private func cycloneExplodedHistory(geometry service: GeometryService) async throws -> PartHistory {
        let history = makeHistory(geometry: service)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = root.appendingPathComponent("Examples/17 Cyclone Reducer.maccad")
        guard FileManager.default.fileExists(atPath: source.path) else { throw XCTSkip("The optional Cyclone example is unavailable.") }
        let copy = try temporaryFolder().appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        history.open(try await history.prepareOpen(NativePackage.open(copy)))
        let records = history.current.package.manifest.bodies
        let stations: [(name: String, count: Int, distance: Double, prefixes: [String])] = [
            ("Scalloped housing", 1, 0, ["Scalloped aluminum housing"]),
            ("Ring rollers and pins", 32, 35, ["Fixed roller pin ", "Ring roller "]),
            ("Lower cycloidal disc", 2, 72, ["Lower 15-lobe cycloidal disc", "Lower eccentric race"]),
            ("Upper cycloidal disc", 2, 108, ["Upper 15-lobe cycloidal disc", "Upper eccentric race"]),
            ("Output carrier", 7, 147, ["Six-post output carrier", "Output transfer post "]),
            ("Closure ring", 1, 190, ["Closure ring"])
        ]
        let groups = try stations.map { station in
            let members = records.filter { body in station.prefixes.contains { body.name.hasPrefix($0) } }.map(\.id)
            XCTAssertEqual(members.count, station.count, station.name)
            return try ExplodedViewLayout.Group(name: station.name, bodyIDs: members,
                                               direction: SIMD3(0, 0, 1), distance: station.distance)
        }
        let layout = try ExplodedViewLayout(groups: groups)
        _ = try history.saveExplodedView(layout)
        let reloaded = try await roundTrip(history, in: copy.deletingLastPathComponent(), named: "Cyclone with Explosion.maccad")
        XCTAssertEqual(reloaded.package.manifest.explodedView, layout)
        history.open(reloaded)
        return history
    }

    @MainActor func testCycloneExplodedAssemblyDrawingExportsReadableVectorSheet() async throws {
        let service = geometry
        let history = try await cycloneExplodedHistory(geometry: service)
        let part = history.current
        let layout = try XCTUnwrap(part.package.manifest.explodedView)
        let drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: service, title: "Cyclone Reducer")
        XCTAssertEqual(drawing.bodies.count, 46)
        let inventory = PartsList.build(from: part)
        let labelsByPage = try drawing.balloons(for: inventory)
        XCTAssertEqual(labelsByPage.flatMap { $0.map(\.item) }.sorted(), Array(1...inventory.rows.count))
        let parts = try XCTUnwrap(PDFDocument(data: drawing.render(partsList: inventory).data))
        XCTAssertEqual(parts.pageCount, (inventory.rows.count + 15) / 16)
        XCTAssertEqual(drawing.groups.map(\.id), layout.groups.map(\.id))
        let rendered = try drawing.render()
        XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
        let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0)), text = try XCTUnwrap(page.string)
        XCTAssertTrue(text.contains("Cyclone Reducer"), text)
        XCTAssertTrue(text.contains("46 visible bodies"), text)
        var labels: [CGRect] = []
        for group in drawing.groups {
            let outlineAnchor = try XCTUnwrap(group.leader, group.name)
            XCTAssertTrue(drawing.outlines.contains { $0.contains(outlineAnchor) }, group.name)
            let match = try XCTUnwrap(pdf.findString(group.name, withOptions: []).first, text)
            let label = match.bounds(for: page)
            XCTAssertTrue(page.bounds(for: .mediaBox).contains(label), group.name)
            XCTAssertFalse(labels.contains { $0.intersects(label) }, group.name)
            labels.append(label)
        }
        XCTAssertGreaterThan(try drawingVectorSpans(on: page).count, 200)
        if ProcessInfo.processInfo.environment["MACCAD_RENDER_CYCLONE_PDF"] == "1" {
            let attachment = XCTAttachment(data: rendered.data, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = "Cyclone Exploded Assembly.pdf"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func testCycloneExplodedAssemblyPresentationExportsColoredShadingAndAssembledInset() async throws {
        let service = geometry
        let history = try await cycloneExplodedHistory(geometry: service)
        let part = history.current, before = part.package.manifest
        let title = "17 Cyclone Exploded Assembly"
        let drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: service, title: title)
        let presentation = try await drawing.makePresentation(in: part)
        let layout = try XCTUnwrap(before.explodedView)
        let listedBodies = Set(drawing.bodies.map(\.id))
        XCTAssertEqual(listedBodies.count, 46)
        XCTAssertTrue(Set(presentation.exploded.anchors.keys).isSubset(of: listedBodies))
        XCTAssertFalse(presentation.exploded.anchors.isEmpty)

        func physicalExtent(offsets: [CADID: SIMD3<Double>]) -> SIMD2<Double> {
            let orientation = ShopDrawingSheet.View.isometric
            var lower = SIMD2<Double>(repeating: .infinity), upper = -lower
            for body in part.visibleBodies {
                let mesh = body.scene.mesh, offset = offsets[body.id] ?? .zero
                for vertex in mesh.vertices {
                    let point = orientation.project(mesh.worldPoint(vertex.position) + offset)
                    lower = simd_min(lower, point)
                    upper = simd_max(upper, point)
                }
            }
            return upper - lower
        }
        func assertFitted(_ bounds: CGRect, actual: SIMD2<Double>) {
            for (size, extent) in [(bounds.width, actual.x), (bounds.height, actual.y)] {
                XCTAssertGreaterThan(size, extent * 0.99)
                XCTAssertLessThan(size, extent * 1.18)
            }
        }
        assertFitted(presentation.exploded.bounds, actual: physicalExtent(offsets: layout.offsets))
        assertFitted(presentation.assembled.bounds, actual: physicalExtent(offsets: [:]))
        XCTAssertGreaterThan(presentation.exploded.bounds.height, presentation.assembled.bounds.height * 1.55,
                             "The assembled inset must come from zero offsets.")
        let originalShading = try DrawingRaster(image: presentation.exploded.image)
        XCTAssertGreaterThan(originalShading.number(where: \.amber), 1_000)
        XCTAssertGreaterThan(originalShading.number(where: \.cyan), 1_000)
        let assembledShading = try DrawingRaster(image: presentation.assembled.image)
        XCTAssertGreaterThan(assembledShading.number { $0.alpha > 220 }, 1_000)
        XCTAssertGreaterThan(assembledShading.number { $0.alpha < 20 }, 1_000)

        let rendered = try drawing.render(presentation: presentation)
        XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
        let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertFalse(pdf.findString("Assembly", withOptions: []).isEmpty)
        XCTAssertFalse(pdf.findString("Exploded", withOptions: []).isEmpty)
        let page = try XCTUnwrap(pdf.page(at: 0)), pageBox = page.bounds(for: .mediaBox)
        XCTAssertEqual(pageBox.width * 25.4 / 72, 420, accuracy: 0.01)
        XCTAssertEqual(pageBox.height * 25.4 / 72, 297, accuracy: 0.01)
        let pageRef = try XCTUnwrap(page.pageRef)
        XCTAssertGreaterThanOrEqual(try drawingRasterImageCount(on: page), 2)
        let raster = try DrawingRaster(page: pageRef, region: pageBox, maxDimension: 1_000)
        XCTAssertGreaterThan(raster.number(where: \.navy), raster.pixelCount / 2)
        let modelRegion = CGRect(x: pageBox.width * 0.33, y: pageBox.height * 0.11,
                                 width: pageBox.width * 0.39, height: pageBox.height * 0.77)
        let explodedPDF = try DrawingRaster(page: pageRef, region: modelRegion, maxDimension: 850)
        XCTAssertGreaterThan(explodedPDF.number(where: \.amber), 500)
        XCTAssertGreaterThan(explodedPDF.number(where: \.cyan), 500)
        let corner = try DrawingRaster(page: pageRef, region: CGRect(x: 16, y: 1, width: 8, height: 8), maxDimension: 20)
        let navy = try XCTUnwrap(corner.sample.first)
        XCTAssertTrue(navy.navy)
        var labels: [CGRect] = []
        for name in ["Assembled"] + drawing.groups.map(\.name) {
            let selection = try XCTUnwrap(pdf.findString(name, withOptions: [.caseInsensitive]).first, name)
            let label = selection.bounds(for: page)
            XCTAssertTrue(pageBox.contains(label), name)
            XCTAssertFalse(labels.contains { $0.intersects(label) }, name)
            labels.append(label)
            let text = try DrawingRaster(page: pageRef, region: label, maxDimension: 175)
            XCTAssertGreaterThan(text.number { $0.contrast(against: navy) > 4.5 }, 8, name)
            if name == "Assembled" {
                let imageRegion = CGRect(x: label.minX, y: label.minY - 200, width: 270, height: 178)
                let inset = try DrawingRaster(page: pageRef, region: imageRegion, maxDimension: 475)
                XCTAssertGreaterThan(inset.number { min($0.red, $0.green, $0.blue) > 95 }, 1_000)
            }
        }
        XCTAssertEqual(history.current.package.manifest, before)

        let highlighted = Set(layout.groups.filter { $0.name == "Lower cycloidal disc" || $0.name == "Upper cycloidal disc" }.flatMap(\.bodyIDs))
        XCTAssertEqual(highlighted.count, 4)
        XCTAssertTrue(try history.setBodyVisibility(false, for: highlighted))
        let hiddenPart = history.current, hiddenManifest = hiddenPart.package.manifest
        let hiddenDrawing = try await ExplodedAssemblyDrawing.prepare(for: hiddenPart, geometry: service, title: title)
        XCTAssertEqual(hiddenDrawing.bodies.count, 42)
        XCTAssertEqual(hiddenDrawing.hiddenBodyCount, 4)
        let hiddenPresentation = try await hiddenDrawing.makePresentation(in: hiddenPart)
        let hiddenShading = try DrawingRaster(image: hiddenPresentation.exploded.image)
        for anchors in [hiddenPresentation.exploded.anchors, hiddenPresentation.assembled.anchors] {
            XCTAssertTrue(Set(anchors.keys).isDisjoint(with: highlighted))
        }
        XCTAssertLessThan(hiddenShading.number(where: \.amber), originalShading.number(where: \.amber) / 8)
        XCTAssertLessThan(hiddenShading.number(where: \.cyan), originalShading.number(where: \.cyan) / 8)
        let hiddenPDF = try PDFDocument(data: hiddenDrawing.render(presentation: hiddenPresentation).data)
        let hiddenText = try XCTUnwrap(hiddenPDF?.page(at: 0)?.string)
        XCTAssertFalse(hiddenText.localizedCaseInsensitiveContains("Lower cycloidal disc"))
        XCTAssertFalse(hiddenText.localizedCaseInsensitiveContains("Upper cycloidal disc"))
        XCTAssertEqual(history.current.package.manifest, hiddenManifest)

        let engineering = try drawing.render()
        let basePDF = try XCTUnwrap(PDFDocument(data: engineering.data))
        let basePage = try XCTUnwrap(basePDF.page(at: 0)), baseRef = try XCTUnwrap(basePage.pageRef)
        XCTAssertTrue(engineering.issues.isEmpty)
        XCTAssertEqual(try drawingRasterImageCount(on: basePage), 0)
        XCTAssertGreaterThan(try drawingVectorSpans(on: basePage).count, 200)
        XCTAssertTrue(try XCTUnwrap(basePage.string).contains("Sampled vector linework"))
        let baseCorner = try DrawingRaster(page: baseRef, region: CGRect(x: 1, y: 1, width: 8, height: 8), maxDimension: 20)
        XCTAssertTrue(try XCTUnwrap(baseCorner.sample.first).white)

        if ProcessInfo.processInfo.environment["MACCAD_RENDER_CYCLONE_PDF"] == "1" {
            let attachment = XCTAttachment(data: rendered.data, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = "Cyclone Assembly Presentation.pdf"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testShopDrawingOverallTolerancesValidateAndKeepUntouchedUnitConversions() throws {
        typealias Settings = ShopDrawingSettings
        let old = try Settings(bodyID: CADID())
        let oldData = try JSONEncoder().encode(old)
        let oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertNil(oldWire["overallTolerances"])
        XCTAssertTrue(try JSONDecoder().decode(Settings.self, from: oldData).overallTolerances.isEmpty)

        let saved = try Settings.OverallTolerances(x: .init(upper: 0.1, lower: 0.1), z: .init(upper: 0, lower: 0.2))
        let layout = try Settings(bodyID: old.bodyID, overallTolerances: saved)
        let encoded = try JSONEncoder().encode(layout)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: encoded), layout)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let fields = try XCTUnwrap(wire["overallTolerances"] as? [String: [String: Double]])
        XCTAssertEqual(fields, ["x": ["upper": 0.1, "lower": 0.1], "z": ["upper": 0, "lower": 0.2]])
        let badFields: [[String: Any]] = [
            ["x": ["upper": -0.1, "lower": 0.1]], ["x": ["upper": 100_001, "lower": 0]],
            ["x": ["upper": 0.1]], ["x": NSNull()], ["other": ["upper": 1, "lower": 1]]
        ]
        for invalid in badFields {
            var malformed = oldWire
            malformed["overallTolerances"] = invalid
            let data = try JSONSerialization.data(withJSONObject: malformed)
            XCTAssertThrowsError(try JSONDecoder().decode(Settings.self, from: data))
        }
        XCTAssertThrowsError(try Settings.DimensionTolerance(upper: .infinity, lower: 0))

        var input = ShopDrawingToleranceInput(saved, unit: .inch)
        XCTAssertEqual(try input.applying(to: saved), saved)
        input[.x].upper = "0.005 in"
        input[.y].lower = "0.25 mm"
        input[.z] = .init()
        let edited = try input.applying(to: saved)
        XCTAssertEqual(try XCTUnwrap(edited.x).upper, 0.127, accuracy: 1e-12)
        XCTAssertEqual(edited.x?.lower, 0.1, "An unchanged field must keep the original millimeter value.")
        XCTAssertEqual(edited.y, try .init(upper: 0, lower: 0.25))
        XCTAssertNil(edited.z)
        input[.x].upper = "-1 mm"
        XCTAssertThrowsError(try input.applying(to: saved)) { error in
            XCTAssertTrue(error.localizedDescription.contains("X dimension"))
        }
    }

    func testShopDrawingHoleToleranceWireAndAuthoredUnits() throws {
        let center = ShopDrawingHoleCenter(featureID: CADID(), position: .seed)
        let legacy = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: center)
        let legacyData = try JSONEncoder().encode(legacy)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        XCTAssertNil(wire["tolerance"])
        XCTAssertEqual(try JSONDecoder().decode(ShopDrawingDimension.self, from: legacyData), legacy)
        let invalidTolerances: [Any] = [NSNull(), ["upper": -1, "lower": 0], ["upper": 1]]
        for invalid in invalidTolerances {
            var malformed = wire
            malformed["tolerance"] = invalid
            XCTAssertThrowsError(try JSONDecoder().decode(ShopDrawingDimension.self,
                                                          from: JSONSerialization.data(withJSONObject: malformed)))
        }

        let original = try ShopDrawingSettings.DimensionTolerance(upper: 0.1, lower: 0.2)
        var fields = ShopDrawingToleranceInput.Fields(original, unit: .inch)
        XCTAssertEqual(try fields.resolved(in: .inch, original: original, preserving: original), original)
        fields.upper = "0.005"
        let tolerance = try XCTUnwrap(fields.resolved(in: .inch, original: original, preserving: original))
        XCTAssertEqual(tolerance.upper, 0.127, accuracy: 1e-12)
        XCTAssertEqual(tolerance.lower, 0.2, "An unchanged deviation keeps its exact millimeter value.")
        let evaluated = try ShopDrawingDimension(id: legacy.id, view: .top, kind: .fromLeft, first: center, tolerance: tolerance)
        XCTAssertEqual(try JSONDecoder().decode(ShopDrawingDimension.self, from: JSONEncoder().encode(evaluated)), evaluated)
        fields.upper = "-0.005"
        XCTAssertThrowsError(try fields.resolved(in: .inch, original: original, preserving: original))
        fields = .init()
        XCTAssertNil(try fields.resolved(in: .inch, original: original, preserving: original))
    }

    @MainActor func testShopDrawingOverallTolerancesFollowTheBodyThroughUnitsRebuildAndReopen() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8, geometry: service)
        let (_, otherExtrusion) = try await makeStock(in: history, size: Point2(20, 16), origin: Point2(80, 0), thickness: 4)
        let other = try bodyFor(otherExtrusion.id, in: history)
        let otherLayout = try ShopDrawingSettings(bodyID: other.id, overallTolerances: .init(y: .init(upper: 1, lower: 1)))
        XCTAssertTrue(try history.saveShopDrawing(otherLayout))
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        var draft = ShopDrawingLayoutDraft(layout: nil)
        draft.paperSize = .a4
        draft.overallTolerances = try .init(x: .init(upper: 0.1, lower: 0.1), y: .init(upper: 0.3, lower: 0.1),
                                            z: .init(upper: 0, lower: 0.2))
        let layout = try draft.settings(for: stock.id)
        XCTAssertTrue(document.saveShopDrawing(layout))
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.shopDrawings, [otherLayout])
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.shopDrawings.first { $0.bodyID == stock.id }, layout)

        func checkDrawing(_ part: PartEvaluation, z: Double, unit: LengthUnit, paper: ShopDrawingSettings.PaperSize,
                          expectedX: String, expectedY: String, expectedZ: String) async throws {
            let saved = try XCTUnwrap(part.package.manifest.shopDrawings.first { $0.bodyID == stock.id })
            XCTAssertEqual(saved, layout)
            XCTAssertEqual(part.package.manifest.shopDrawings.first { $0.bodyID == other.id }, otherLayout)
            XCTAssertEqual(part.active[stock.id], stock.version)
            let body = try XCTUnwrap(part.versions[stock.version])
            let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: saved.sectionPosition,
                                                           in: part, geometry: service)
            XCTAssertEqual(sheet.source.bodyID, stock.id)
            XCTAssertEqual(sheet.size.z, z, accuracy: 1e-7)
            XCTAssertEqual(sheet.unit, unit)
            XCTAssertEqual(sheet.overallDimensionLabel(for: .x, tolerance: saved.overallTolerances.x), expectedX)
            XCTAssertEqual(sheet.overallDimensionLabel(for: .y, tolerance: saved.overallTolerances.y), expectedY)
            XCTAssertEqual(sheet.overallDimensionLabel(for: .z, tolerance: saved.overallTolerances.z), expectedZ)
            let rendered = try ShopDrawingPDF.render(sheet, paperSize: paper, overallTolerances: saved.overallTolerances)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let text = try XCTUnwrap(pdf.page(at: 0)?.string)
            for label in [expectedX, expectedY, expectedZ] { XCTAssertTrue(text.contains(label), "Missing dimension \(label) in \(text)") }
        }
        try await checkDrawing(document.part, z: 8, unit: .mm, paper: .a4,
                               expectedX: "60 ±0.1 mm", expectedY: "40 +0.3/−0.1 mm", expectedZ: "8 +0/−0.2 mm")
        document.setUnits(.inch)
        await document.waitUntilIdle()
        try await checkDrawing(document.part, z: 8, unit: .inch, paper: .letter,
                               expectedX: "2.362205 ±0.003937 in", expectedY: "1.574803 +0.011811/−0.003937 in",
                               expectedZ: "0.314961 +0/−0.007874 in")
        document.undo()
        document.editFeature(extrusion.id)
        await document.applyCommand { $0.amount = "12 mm" }
        try await checkDrawing(document.part, z: 12, unit: .mm, paper: .a3,
                               expectedX: "60 ±0.1 mm", expectedY: "40 +0.3/−0.1 mm", expectedZ: "12 +0/−0.2 mm")
        let reopened = try await saveAndReopenDocument(document, named: "Overall Tolerances.maccad").document
        defer { reopened.cancelOperations() }
        try await checkDrawing(reopened.part, z: 12, unit: .mm, paper: .a4,
                               expectedX: "60 ±0.1 mm", expectedY: "40 +0.3/−0.1 mm", expectedZ: "12 +0/−0.2 mm")
    }

    @MainActor func testShopDrawingPDFKeepsCompleteTitleBlockOnA3AndA4() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(44, 30), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let hole = try HoleParameters(frame: top.frame, center: Point2(16, 15), diameter: 4,
                                      depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2))
        _ = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Drive Flange",
                                                       sectionFraction: 0.5, in: history.current, geometry: service)
        let material = "6061-T6 aluminum plate, mill finish, stress relieved before finish machining"
        let titleBlock = try ShopDrawingSettings.TitleBlock(partNumber: "MAC-DRV-0123456789-0123456789-A",
                                                           drawingRevision: "DWG-B2", material: material)
        func compact(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        for paperSize in ShopDrawingSettings.PaperSize.allCases {
            let rendered = try ShopDrawingPDF.render(sheet, paperSize: paperSize, printScale: .halfSize, titleBlock: titleBlock)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: " "))
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let page = try XCTUnwrap(pdf.page(at: 0))
            let pageText = compact(try XCTUnwrap(page.string))
            for value in ["Part Number", "Drawing Revision", "Material", titleBlock.partNumber, titleBlock.drawingRevision, material,
                          "Drive Flange", "MODEL REVISION \(sheet.revision)", "\(paperSize.rawValue) landscape",
                          "Countersink Ø8 mm", "Scale 1:2 at full size"] {
                XCTAssertTrue(pageText.contains(compact(value)), value)
            }
            try withExtendedLifetime(pdf) {
                try assertDrawingHasHorizontalVectorSpan(22 * 72 / 25.4, on: page)
            }
        }

        let withoutTitle = try ShopDrawingPDF.render(sheet, paperSize: .a4)
        let emptyPDF = try XCTUnwrap(PDFDocument(data: withoutTitle.data))
        let emptyText = try XCTUnwrap(emptyPDF.page(at: 0)?.string)
        XCTAssertFalse(emptyText.contains("Part Number"))
        XCTAssertFalse(emptyText.contains("Drawing Revision"))
        XCTAssertFalse(emptyText.contains("Material"))
    }

    @MainActor func testShopDrawingHiddenEdgesShowBlindFloorWithDashedVectors() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(50, 30), thickness: 10, geometry: service)
        let top = try await Self.topFace(of: stock, at: 10, geometry: service)
        let hole = try HoleParameters(frame: top.frame, center: Point2(20, 15), diameter: 8, depth: .blind(4))
        _ = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let drilled = try firstBody(in: history)
        let part = history.current
        let base = try await ShopDrawingSheet.prepare(for: drilled, named: "Blind Bore Plate", sectionFraction: 0.5,
                                                      in: part, geometry: service)
        XCTAssertFalse(base.usesFacetedVisibility)
        XCTAssertNil(base.hiddenOutlines)
        let traced = try await base.addingHiddenEdges(of: drilled.scene.solid, geometry: service)
        let hidden = try XCTUnwrap(traced.hiddenOutlines)
        XCTAssertEqual(Set(hidden.keys), Set(ShopDrawingSheet.View.orthographic))
        XCTAssertNil(hidden[traced.sectionView])
        XCTAssertEqual(traced.outlines, base.outlines)
        XCTAssertEqual(traced.visibleEntries, base.visibleEntries)
        let center = hole.frame.world(hole.center)
        let projectedFloor = ShopDrawingSheet.View.front.project(center - SIMD3(0, 0, 4) - base.origin)
        let matchesFloor: ([SIMD2<Double>]) -> Bool = { span in
            guard let first = span.first, let last = span.last else { return false }
            return abs(first.y - projectedFloor.y) < 1e-6 && abs(last.y - projectedFloor.y) < 1e-6
                && abs(abs(first.x - last.x) - 8) < 1e-6
                && abs((first.x + last.x) / 2 - projectedFloor.x) < 1e-6
        }
        XCTAssertTrue(try XCTUnwrap(hidden[.front]).contains(where: matchesFloor))
        XCTAssertFalse(try XCTUnwrap(base.outlines[.front]).contains(where: matchesFloor))

        let onLoad = try await ShopDrawingSheet.prepare(for: drilled, named: "Blind Bore Plate", sectionFraction: 0.5,
                                                        includesHiddenEdges: true, in: part, geometry: service)
        XCTAssertEqual(onLoad.hiddenOutlines, hidden)
        for enabled in [false, true] {
            let rendered = try ShopDrawingPDF.render(traced, hiddenEdges: enabled, printScale: .actualSize)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: " "))
            let document = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(document.pageCount, 1)
            let page = try XCTUnwrap(document.page(at: 0))
            try withExtendedLifetime(document) {
                try assertDrawingHasHorizontalVectorSpan(50 * 72 / 25.4, on: page)
                XCTAssertEqual(try drawingHasHiddenDash(on: page), enabled)
            }
            XCTAssertTrue(try XCTUnwrap(page.string).contains("4 mm deep"))
        }
    }

    @MainActor func testShopDrawingDetailClipsVectorsAndKeepsPhysicalMagnificationOnAllPaperSizes() async throws {
        let service = geometry
        func plate(width: Double, depth: Double) async throws -> ShopDrawingSheet {
            let (history, stock, _) = try await makeStockHistory(size: Point2(width, depth), thickness: 8, geometry: service)
            return try await ShopDrawingSheet.prepare(for: stock, named: "Detail Test Plate", sectionFraction: 0.5,
                                                       in: history.current, geometry: service)
        }
        let full = try await plate(width: 56, depth: 40), small = try await plate(width: 48, depth: 36)
        let millimeter = 72.0 / 25.4
        let rendered = try ShopDrawingPDF.render(full, printScale: .actualSize)
        XCTAssertTrue(rendered.issues.isEmpty)
        XCTAssertFalse(try XCTUnwrap(PDFDocument(data: rendered.data)?.page(at: 0)?.string).contains("Detail B"))

        for paper in ShopDrawingSettings.PaperSize.allCases {
            let compact = paper == .a4 || paper == .letter
            let sheet = compact ? small : full
            let windowWidth = Double(compact ? 230 : 305) - 24
            for magnification in ShopDrawingSettings.DetailView.Magnification.allCases {
                let detail = try ShopDrawingSettings.DetailView(view: .front, centerX: 0.525, centerY: 0.625,
                                                                magnification: magnification)
                let rendered = try ShopDrawingPDF.render(sheet, paperSize: paper, printScale: .actualSize, detailView: detail)
                XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: " "))
                let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
                XCTAssertEqual(pdf.pageCount, 1)
                let page = try XCTUnwrap(pdf.page(at: 0)), media = page.bounds(for: .mediaBox)
                let caption = "Detail B · Front · \(magnification.rawValue)×"
                let text = try XCTUnwrap(page.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                XCTAssertTrue(text.contains(caption), text)
                XCTAssertTrue(text.contains("Scale 1:1 at full size"), text)
                let paths = try drawingVectorSpans(on: page)
                let notesX = media.maxX - Double(compact ? 254 : 339)
                let factor = Double(magnification.rawValue)
                func horizontal(_ length: Double) -> [(CGPoint, CGPoint)] {
                    paths.filter { start, end in
                        abs(start.y - end.y) < 0.01 && abs(abs(start.x - end.x) - length) < 0.015
                    }
                }
                let base = horizontal(sheet.size.x * millimeter).filter { $0.0.y < media.midY && $0.0.x < notesX }
                XCTAssertEqual(base.count, 2, "The Front view keeps its two uncut full-scale horizontal edges.")
                let crop = horizontal(windowWidth / factor).filter { $0.0.y < media.midY && $0.0.x < notesX }
                XCTAssertEqual(crop.count, 2, "The B rectangle must be on Front and exactly 1/\(factor) of the inset window width.")
                let baseCenter = (base.map { $0.0.y }.reduce(0, +)) / 2
                let cropCenter = (crop.map { $0.0.y }.reduce(0, +)) / 2
                XCTAssertEqual(cropCenter - baseCenter, millimeter, accuracy: 0.015, "The normalized Y coordinate increases upward.")
                let baseEdge = try XCTUnwrap(base.first), cropEdge = try XCTUnwrap(crop.first)
                let baseMidX = baseEdge.0.x + baseEdge.1.x, cropMidX = cropEdge.0.x + cropEdge.1.x
                XCTAssertEqual((cropMidX - baseMidX) / 2, 0.025 * sheet.size.x * millimeter, accuracy: 0.015)
                let detailEdges = horizontal(windowWidth).filter { min($0.0.x, $0.1.x) > notesX + 11 }
                XCTAssertEqual(detailEdges.count, 2, "Both original endpoints are outside the crop, so only the clipped interval should remain.")
                let ys = detailEdges.map { $0.0.y }.sorted()
                XCTAssertEqual(try XCTUnwrap(ys.last) - XCTUnwrap(ys.first), 8 * millimeter * factor, accuracy: 0.015)
            }
        }
    }

    @MainActor func testShopDrawingDetailReportsEmptyAndCrowdedCropsAndCoexistsWithNotes() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(56, 40), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let hole = try HoleParameters(frame: top.frame, center: Point2(28, 31), diameter: 4, depth: .throughAll)
        let feature = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let center = ShopDrawingHoleCenter(featureID: feature.id, position: .seed)
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromBottom, first: center)
        let title = try ShopDrawingSettings.TitleBlock(partNumber: "DETAIL-56", drawingRevision: "", material: "")
        let body = try firstBody(in: history)
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Detail Plate", sectionFraction: 0.5,
                                                       includesIsometricView: true, in: history.current, geometry: service)
        let opening = try XCTUnwrap(sheet.centers(for: .top).first)
        let projected = ShopDrawingSheet.View.top.project(opening.world - sheet.origin)
        let aroundHole = try ShopDrawingSettings.DetailView(view: .top, centerX: 0.5 + projected.x / sheet.size.x,
                                                            centerY: 0.5 + projected.y / sheet.size.y, magnification: .four)
        let blank = try ShopDrawingSettings.DetailView(view: .top, centerX: 0.5, centerY: 0.2, magnification: .four)
        let enlarged = try ShopDrawingPDF.render(sheet, dimensions: [dimension], centerMarks: true, isometricView: true,
                                                  printScale: .actualSize, titleBlock: title, detailView: aroundHole)
        XCTAssertTrue(enlarged.issues.isEmpty, enlarged.issues.joined(separator: " "))
        let enlargedPDF = try XCTUnwrap(PDFDocument(data: enlarged.data))
        let page = try XCTUnwrap(enlargedPDF.page(at: 0))
        let text = try XCTUnwrap(page.string).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for label in ["Overall dimensions", "Hole callouts", "Hole dimensions", "DETAIL-56", "Isometric (NTS)", "Detail B · Top · 4×"] {
            XCTAssertTrue(text.contains(label), text)
        }
        let notesX = page.bounds(for: .mediaBox).maxX - 339
        func insetCrosses(_ page: PDFPage) throws -> Int {
            try drawingVectorSpans(on: page).filter { start, end in
                min(start.x, end.x) > notesX && abs(start.y - end.y) < 0.01 && abs(abs(end.x - start.x) - 6.5) < 0.01
            }.count
        }
        let plain = try ShopDrawingPDF.render(sheet, dimensions: [dimension], isometricView: true,
                                              printScale: .actualSize, titleBlock: title, detailView: aroundHole)
        let plainPDF = try XCTUnwrap(PDFDocument(data: plain.data))
        XCTAssertEqual(try insetCrosses(page), try insetCrosses(XCTUnwrap(plainPDF.page(at: 0))) + 1)

        let empty = try ShopDrawingPDF.render(sheet, dimensions: [dimension], isometricView: true,
                                              printScale: .actualSize, titleBlock: title, detailView: blank)
        XCTAssertEqual(empty.issues.count, 1, empty.issues.joined(separator: " "))
        XCTAssertTrue(empty.issues.first?.contains("Detail B has no visible outline") == true)
        let emptyText = try XCTUnwrap(PDFDocument(data: empty.data)?.page(at: 0)?.string)
        XCTAssertTrue(emptyText.contains("No visible outline"), emptyText)
        XCTAssertTrue(emptyText.contains("Export unavailable"), emptyText)
        XCTAssertTrue(emptyText.contains("Isometric (NTS)"), emptyText)

        let crowded = try (0..<7).map { _ in try ShopDrawingDimension(view: .top, kind: .fromBottom, first: center) }
        for paper in [ShopDrawingSettings.PaperSize.a4, .letter] {
            for isometric in [false, true] {
                let limited = try ShopDrawingPDF.render(sheet, dimensions: crowded, isometricView: isometric,
                                                        paperSize: paper, printScale: .halfSize, detailView: aroundHole)
                XCTAssertTrue(limited.issues.contains { $0.contains("Detail B does not fit on the \(paper.rawValue) sheet") },
                              limited.issues.joined(separator: " "))
                let limitedText = try XCTUnwrap(PDFDocument(data: limited.data)?.page(at: 0)?.string)
                XCTAssertTrue(limitedText.contains("D7"), limitedText)
                XCTAssertFalse(limitedText.contains("Detail B · Top"), limitedText)
                XCTAssertTrue(limitedText.contains("Export unavailable"), limitedText)
            }
        }
    }

    @MainActor func testShopDrawingIsometricVectorsPreservePrintScaleAndCompleteNotes() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(44, 30), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let hole = try HoleParameters(frame: top.frame, center: Point2(16, 15), diameter: 4,
                                      depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2))
        let holeFeature = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let center = ShopDrawingHoleCenter(featureID: holeFeature.id, position: .seed)
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromBottom, first: center)
        let titleBlock = try ShopDrawingSettings.TitleBlock(partNumber: "PLATE-44", drawingRevision: "B", material: "")
        let body = try firstBody(in: history)
        let base = try await ShopDrawingSheet.prepare(for: body, named: "Drive Flange", sectionFraction: 0.5,
                                                      in: history.current, geometry: service)
        XCTAssertNil(base.isometricOutlines)
        XCTAssertThrowsError(try ShopDrawingPDF.render(base, isometricView: true))

        let traced = try await base.addingIsometricView(of: body.scene.solid, geometry: service)
        let loaded = try await ShopDrawingSheet.prepare(for: body, named: "Drive Flange", sectionFraction: 0.5,
                                                        includesIsometricView: true, in: history.current, geometry: service)
        let outlines = try XCTUnwrap(traced.isometricOutlines)
        XCTAssertEqual(outlines, loaded.isometricOutlines)
        XCTAssertEqual(traced.outlines, base.outlines)
        XCTAssertEqual(traced.visibleEntries, base.visibleEntries)
        let view = ShopDrawingSheet.View.isometric
        XCTAssertLessThan(simd_distance(SIMD3<Double>(Camera().eyeDirection), view.towardViewer), 0.000001)
        for axis in [SIMD3<Double>(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)] {
            XCTAssertEqual(simd_length(view.project(axis)), sqrt(2.0 / 3.0), accuracy: 0.000001)
        }
        let points = outlines.flatMap { $0 }
        let projectedWidth = try XCTUnwrap(points.map(\.x).max()) - XCTUnwrap(points.map(\.x).min())
        let projectedHeight = try XCTUnwrap(points.map(\.y).max()) - XCTUnwrap(points.map(\.y).min())
        XCTAssertEqual(projectedWidth, (44 + 30) / sqrt(2.0), accuracy: 0.000001)
        XCTAssertEqual(projectedHeight, (44 + 30 + 2 * 8) / sqrt(6.0), accuracy: 0.000001)

        for paperSize in ShopDrawingSettings.PaperSize.allCases {
            for enabled in [false, true] {
                let rendered = try ShopDrawingPDF.render(traced, dimensions: [dimension], isometricView: enabled,
                                                         paperSize: paperSize, printScale: .actualSize, titleBlock: titleBlock)
                XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: " "))
                let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
                XCTAssertEqual(pdf.pageCount, 1)
                let page = try XCTUnwrap(pdf.page(at: 0)), pageText = try XCTUnwrap(page.string)
                for label in ["Top", "Front", "Right", "Section A", "PLATE-44", "Countersink Ø8 mm",
                              "Hole dimensions", "from bottom", "Scale 1:1 at full size"] {
                    XCTAssertTrue(pageText.contains(label), label)
                }
                XCTAssertEqual(pageText.contains("Isometric (NTS)"), enabled)
                try withExtendedLifetime(pdf) {
                    try assertDrawingHasHorizontalVectorSpan(44 * 72 / 25.4, on: page)
                    let compact = paperSize == .a4 || paperSize == .letter
                    let notesX = page.bounds(for: .mediaBox).maxX - (compact ? 254 : 339)
                    let diagonal = try drawingVectorSpans(on: page).contains { start, end in
                        min(start.x, end.x) > notesX && abs(start.x - end.x) > 2 && abs(start.y - end.y) > 2
                    }
                    XCTAssertEqual(diagonal, enabled, "Expected isometric vector edges only with the inset enabled.")
                }
            }
        }

        let crowded = try (0..<6).map { _ in try ShopDrawingDimension(view: .top, kind: .fromBottom, first: center) }
        let compactSizes: [(ShopDrawingSettings.PaperSize, String)] = [(.a4, "A3"), (.letter, "Tabloid")]
        for (compact, larger) in compactSizes {
            let ordinary = try ShopDrawingPDF.render(traced, dimensions: crowded, paperSize: compact)
            XCTAssertTrue(ordinary.issues.isEmpty, ordinary.issues.joined(separator: " "))
            let guided = try ShopDrawingPDF.render(traced, dimensions: crowded, holeDimensionGuides: true, paperSize: compact)
            XCTAssertEqual(guided.issues, ordinary.issues, "Overlapping guide candidates must not block export.")
            let limited = try ShopDrawingPDF.render(traced, dimensions: crowded, isometricView: true, paperSize: compact)
            XCTAssertEqual(limited.issues.count, 1, limited.issues.joined(separator: " "))
            XCTAssertTrue(limited.issues.first?.contains("Choose \(larger) or turn off Isometric View") == true)
            let crowdedPDF = try XCTUnwrap(PDFDocument(data: limited.data))
            let pageText = try XCTUnwrap(crowdedPDF.page(at: 0)?.string)
            XCTAssertTrue(pageText.contains("D6"))
            XCTAssertFalse(pageText.contains("Isometric (NTS)"))
        }
    }

    private func drawingHasHiddenDash(on page: PDFPage) throws -> Bool {
        final class DashState {
            var found = false
        }
        let state = DashState()
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "d") { scanner, info in
            guard let info else { return }
            var phase: CGPDFReal = 0, on: CGPDFReal = 0, off: CGPDFReal = 0
            var lengths: CGPDFArrayRef?
            guard CGPDFScannerPopNumber(scanner, &phase), CGPDFScannerPopArray(scanner, &lengths),
                  let lengths, CGPDFArrayGetCount(lengths) == 2,
                  CGPDFArrayGetNumber(lengths, 0, &on), CGPDFArrayGetNumber(lengths, 1, &off),
                  phase == 0, on == 3, off == 2 else { return }
            Unmanaged<DashState>.fromOpaque(info).takeUnretainedValue().found = true
        }
        let pdfPage = try XCTUnwrap(page.pageRef)
        let stream = try XCTUnwrap(CGPDFContentStreamCreateWithPage(pdfPage))
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = try XCTUnwrap(CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque()))
        defer { CGPDFScannerRelease(scanner) }
        XCTAssertTrue(CGPDFScannerScan(scanner))
        return state.found
    }

    @MainActor func testA4ShopDrawingRetainsPhysicalScaleAndReadableNotes() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(44, 30), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let hole = try HoleParameters(frame: top.frame, center: Point2(16, 15), diameter: 4,
                                      depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2))
        let feature = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let center = ShopDrawingHoleCenter(featureID: feature.id, position: .seed)
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromBottom, first: center)
        let layout = try ShopDrawingSettings(bodyID: stock.id, paperSize: .a4, printScale: .actualSize, dimensions: [dimension])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Compact Drilling Plate",
                                               sectionFraction: 0.5, in: history.current, geometry: service)
        }

        func verify(_ rendered: ShopDrawingPDF, scaleLabel: String, ratio: Double,
                    paper: ShopDrawingSettings.PaperSize = .a4) throws {
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let page = try XCTUnwrap(pdf.page(at: 0))
            let bounds = page.bounds(for: .mediaBox), pointsPerMillimeter = 72.0 / 25.4
            XCTAssertEqual(bounds.width, (paper == .a4 ? 297 : 420) * pointsPerMillimeter, accuracy: 0.01)
            XCTAssertEqual(bounds.height, (paper == .a4 ? 210 : 297) * pointsPerMillimeter, accuracy: 0.01)
            let pageText = try XCTUnwrap(page.string)
            for label in ["\(paper.rawValue) landscape", "\(scaleLabel) at full size", "Top", "Front", "Right",
                          "Section A", "Countersink Ø8 mm", "Hole dimensions", "from bottom", "15 mm"] {
                XCTAssertTrue(pageText.contains(label), label)
            }
            try withExtendedLifetime(pdf) {
                try assertDrawingHasHorizontalVectorSpan(44 * ratio * pointsPerMillimeter, on: page)
            }
        }

        let initial = try await prepare()
        let onA4 = try ShopDrawingPDF.render(initial, dimensions: [dimension], paperSize: layout.paperSize, printScale: layout.printScale)
        XCTAssertTrue(onA4.issues.isEmpty, onA4.issues.joined(separator: " "))
        try verify(onA4, scaleLabel: "Scale 1:1", ratio: 1)

        let onA3 = try ShopDrawingPDF.render(initial, dimensions: [dimension], printScale: .doubleSize)
        XCTAssertTrue(onA3.issues.isEmpty, onA3.issues.joined(separator: " "))
        try verify(onA3, scaleLabel: "Scale 2:1", ratio: 2, paper: .a3)

        let enlarged = try ShopDrawingPDF.render(initial, dimensions: [dimension], paperSize: .a4, printScale: .doubleSize)
        XCTAssertTrue(enlarged.issues.contains { $0.contains("Scale 2:1 does not fit the A4 sheet") })
        try verify(enlarged, scaleLabel: "Preview scale 1:1", ratio: 1)

        try await editFeature(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 62)) }
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        let resized = try await prepare()
        let blocked = try ShopDrawingPDF.render(resized, dimensions: [dimension], paperSize: .a4, printScale: layout.printScale)
        XCTAssertTrue(blocked.issues.contains { $0.contains("Scale 1:1 does not fit the A4 sheet") })
        try verify(blocked, scaleLabel: "Preview scale 1:2", ratio: 0.5)
        let reduced = try ShopDrawingPDF.render(resized, dimensions: [dimension], paperSize: .a4, printScale: .halfSize)
        XCTAssertTrue(reduced.issues.isEmpty, reduced.issues.joined(separator: " "))
        try verify(reduced, scaleLabel: "Scale 1:2", ratio: 0.5)
    }

    @MainActor func testShopDrawingVectorPreviewRunsOffMainAndDiscardsCanceledWork() async throws {
        let (history, body, _) = try await makeStockHistory(thickness: 8)
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Responsive Drawing", sectionFraction: 0.5,
                                                       in: history.current, geometry: geometry)
        let preview = try await ShopDrawingPDF.renderPreview {
            guard !Thread.isMainThread else { throw ShopDrawingError.message("Vector rendering occupied the main thread.") }
            return try ShopDrawingPDF.render(sheet)
        }
        XCTAssertTrue(preview.issues.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: preview.data))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Responsive Drawing") == true)

        let (started, notifyStarted) = AsyncStream<Bool>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let canceled = OSAllocatedUnfairLock(initialState: false)
        let obsolete = Task {
            try await ShopDrawingPDF.renderPreview {
                let offMain = !Thread.isMainThread
                notifyStarted.yield(offMain)
                notifyStarted.finish()
                guard offMain, release.wait(timeout: .now() + 5) == .success else {
                    throw ShopDrawingError.message("The main thread could not act while rendering.")
                }
                canceled.withLock { $0 = Task.isCancelled }
                return preview
            }
        }
        var starts = started.makeAsyncIterator()
        let startedOffMain = await starts.next()
        XCTAssertEqual(startedOffMain, true)
        obsolete.cancel()
        release.signal()
        do {
            _ = try await obsolete.value
            XCTFail("A canceled generation returned a publishable PDF.")
        } catch is CancellationError {
            XCTAssertTrue(canceled.withLock { $0 })
        }
    }

    @MainActor func testShopDrawingPreviewZoomSurvivesSheetReplacement() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(size: Point2(60, 40), thickness: 8, geometry: service)
        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Zoom Plate",
                                                        sectionFraction: 0.5, in: history.current, geometry: service)
        let a3 = try ShopDrawingPDF.render(sheet, paperSize: .a3, printScale: .actualSize)
        let a4 = try ShopDrawingPDF.render(sheet, paperSize: .a4, printScale: .halfSize)
        let first = try XCTUnwrap(PDFDocument(data: a3.data))
        let updated = try XCTUnwrap(PDFDocument(data: a4.data))
        let viewport = ShopDrawingPreviewViewport()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = viewport.view

        viewport.show(first)
        viewport.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewport.view.autoScales)
        let fitted = viewport.view.scaleFactor
        viewport.zoomIn()
        let enlarged = viewport.reading.scale
        XCTAssertGreaterThan(enlarged, fitted)
        XCTAssertFalse(viewport.reading.fitsPage)

        viewport.show(updated)
        viewport.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(viewport.view.document === updated)
        XCTAssertEqual(viewport.view.scaleFactor, enlarged, accuracy: 0.001)
        XCTAssertFalse(viewport.view.autoScales)
        let page = try XCTUnwrap(updated.page(at: 0))
        XCTAssertTrue(try XCTUnwrap(page.string).contains("Scale 1:2 at full size"))
        try assertDrawingHasHorizontalVectorSpan(60 * 0.5 * 72 / 25.4, on: page)

        viewport.zoomOut()
        XCTAssertLessThan(viewport.reading.scale, enlarged)
        viewport.fitPage()
        XCTAssertTrue(viewport.reading.fitsPage)
        XCTAssertEqual(viewport.view.scaleFactor, viewport.view.scaleFactorForSizeToFit, accuracy: 0.001)
    }

    @MainActor func testShopDrawingPrintScaleKeepsPhysicalSpanAndBlocksOversizeExport() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(60, 40), thickness: 8, geometry: service)
        let layout = try ShopDrawingSettings(bodyID: stock.id, printScale: .actualSize)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Scaled Plate",
                                               sectionFraction: 0.5, in: history.current, geometry: service)
        }

        func verify(_ rendered: ShopDrawingPDF, scaleLabel: String, ratio: Double) throws {
            let document = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(document.pageCount, 1)
            let page = try XCTUnwrap(document.page(at: 0))
            let pointsPerMillimeter = 72.0 / 25.4
            XCTAssertEqual(page.bounds(for: .mediaBox).width, 420 * pointsPerMillimeter, accuracy: 0.01)
            XCTAssertEqual(page.bounds(for: .mediaBox).height, 297 * pointsPerMillimeter, accuracy: 0.01)
            XCTAssertTrue(try XCTUnwrap(page.string).contains("\(scaleLabel) at full size"))
            try withExtendedLifetime(document) {
                try assertDrawingHasHorizontalVectorSpan(60 * ratio * pointsPerMillimeter, on: page)
            }
        }

        let initial = try await prepare()
        let actual = try ShopDrawingPDF.render(initial, printScale: layout.printScale)
        let half = try ShopDrawingPDF.render(initial, printScale: .halfSize)
        XCTAssertTrue(actual.issues.isEmpty)
        XCTAssertTrue(half.issues.isEmpty)
        try verify(actual, scaleLabel: "Scale 1:1", ratio: 1)
        try verify(half, scaleLabel: "Scale 1:2", ratio: 0.5)

        let enlarged = try ShopDrawingPDF.render(initial, printScale: .doubleSize)
        XCTAssertTrue(enlarged.issues.contains { $0.contains("Scale 2:1 does not fit") && $0.contains("Preview uses 1:1") })
        try verify(enlarged, scaleLabel: "Preview scale 1:1", ratio: 1)

        try await editFeature(extrusion.id, in: history) { $0.parameters = .extrude(.init(distance: 90)) }
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        let resized = try await prepare()
        let blocked = try ShopDrawingPDF.render(resized, printScale: layout.printScale)
        XCTAssertTrue(blocked.issues.contains { $0.contains("Scale 1:1 does not fit") && $0.contains("Preview uses 1:2") })
        try verify(blocked, scaleLabel: "Preview scale 1:2", ratio: 0.5)
        let recovered = try ShopDrawingPDF.render(resized, printScale: .halfSize)
        XCTAssertTrue(recovered.issues.isEmpty)
        try verify(recovered, scaleLabel: "Scale 1:2", ratio: 0.5)
    }

    @MainActor func testShopDrawingHatchesSmallSeparateSectionRegionsAtFixedScale() async throws {
        let history = makeHistory()
        let points: [Point2] = [.zero, Point2(156, 0), Point2(156, 24), Point2(148, 24),
                                Point2(148, 8), Point2(8, 8), Point2(8, 24), Point2(0, 24)]
        let edges = zip(points, points.dropFirst() + [points[0]]).map { start, end in
            SketchEntity(.line(start, end))
        }
        let sketch = Feature.sketch(SketchDraft(entities: edges))
        try await append([sketch, .extrude(sketch.id, distance: 8)], to: history)
        let body = try firstBody(in: history)
        let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Channel", sectionPosition: .coordinate(16),
                                                        sectionAxis: .y, in: history.current, geometry: geometry)
        let mesh = try XCTUnwrap(sheet.sectionMesh)
        XCTAssertEqual(Set(mesh.faceKeys).count, 2)
        let rendered = try ShopDrawingPDF.render(sheet, printScale: .oneTenth)
        XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
        let document = try XCTUnwrap(PDFDocument(data: rendered.data))
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(try XCTUnwrap(page.string).contains("Scale 1:10 at full size"))

        let spans = try drawingVectorSpans(on: page)
        let bounds = page.bounds(for: .mediaBox), leg = 8 * 0.1 * 72 / 25.4
        let borders = spans.filter { start, end in
            start.y > bounds.midY && start.x > bounds.midX && start.x < bounds.width * 0.72
                && abs(start.y - end.y) < 0.001 && abs(abs(end.x - start.x) - leg) < 0.001
        }
        let top = try XCTUnwrap(borders.map { $0.0.y }.max())
        var upperCenters: [CGFloat] = []
        for (start, end) in borders where abs(start.y - top) < 0.001 {
            let center = (start.x + end.x) / 2
            if !upperCenters.contains(where: { abs($0 - center) < 0.001 }) { upperCenters.append(center) }
        }
        XCTAssertEqual(upperCenters.count, 2, "The section should outline both faces at the chosen scale.")
        let diagonals = spans.filter { start, end in
            let dx = end.x - start.x, dy = end.y - start.y
            return dx > 20 && abs(dx - dy) < 0.001
        }
        for center in upperCenters {
            let centerOffset = center - (top - leg / 2)
            XCTAssertTrue(diagonals.contains { start, end in
                abs(start.x - start.y - centerOffset) < leg / 2 && start.y < top && end.y > top - leg
            }, "A clipped hatch stroke should cross the interior of each small section face.")
        }
    }

    private struct DrawingRaster {
        struct Pixel {
            let red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8

            var navy: Bool {
                alpha > 240 && red < 55 && blue < 100 && Int(green) > Int(red) + 4 && Int(blue) > Int(green) + 5
            }
            var white: Bool { alpha > 240 && red > 245 && green > 245 && blue > 245 }
            var amber: Bool {
                alpha > 220 && red > 100 && green > 45 && Int(red) > Int(green) + 24 && Int(green) > Int(blue) + 12
            }
            var cyan: Bool {
                alpha > 220 && green > 78 && blue > 95 && Int(red) * 100 < Int(min(green, blue)) * 68
            }
            private var luminance: Double {
                func linear(_ value: UInt8) -> Double {
                    let component = Double(value) / 255
                    return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
            }
            func contrast(against background: Pixel) -> Double {
                let foreground = luminance, paper = background.luminance
                return (max(foreground, paper) + 0.05) / (min(foreground, paper) + 0.05)
            }
        }

        let sample: [Pixel]
        var pixelCount: Int { sample.count }

        init(image: CGImage) throws {
            let bounds = CGRect(x: 0, y: 0, width: Double(image.width), height: Double(image.height))
            try self.init(region: bounds, maxDimension: 700) { $0.draw(image, in: bounds) }
        }

        init(page: CGPDFPage, region: CGRect, maxDimension: Int) throws {
            try self.init(region: region, maxDimension: maxDimension) { $0.drawPDFPage(page) }
        }

        private init(region: CGRect, maxDimension: Int, draw: (CGContext) -> Void) throws {
            let scale = Double(maxDimension) / max(region.width, region.height)
            let width = max(1, Int((region.width * scale).rounded())), height = max(1, Int((region.height * scale).rounded()))
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let bitmap = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                                     bytesPerRow: width * 4, space: space, bitmapInfo: format))
                bitmap.scaleBy(x: Double(width) / region.width, y: Double(height) / region.height)
                bitmap.translateBy(x: -region.minX, y: -region.minY)
                draw(bitmap)
            }
            sample = stride(from: 0, to: bytes.count, by: 4).map {
                Pixel(red: bytes[$0], green: bytes[$0 + 1], blue: bytes[$0 + 2], alpha: bytes[$0 + 3])
            }
        }

        func number(where predicate: (Pixel) -> Bool) -> Int {
            sample.reduce(into: 0) { count, pixel in if predicate(pixel) { count += 1 } }
        }
    }

    private func drawingRasterImageCount(on page: PDFPage) throws -> Int {
        final class Counter { var images = 0 }
        let pageRef = try XCTUnwrap(page.pageRef)
        let dictionary = try XCTUnwrap(pageRef.dictionary)
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return 0 }
        let count = Counter()
        CGPDFDictionaryApplyFunction(objects, { _, object, info in
            var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
            guard let info, CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let properties = CGPDFStreamGetDictionary(stream), CGPDFDictionaryGetName(properties, "Subtype", &subtype),
                  let subtype, String(cString: subtype) == "Image" else { return }
            Unmanaged<Counter>.fromOpaque(info).takeUnretainedValue().images += 1
        }, Unmanaged.passUnretained(count).toOpaque())
        return count.images
    }

    private func assertDrawingHasHorizontalVectorSpan(_ expected: CGFloat, on page: PDFPage,
                                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let spans = try drawingVectorSpans(on: page, file: file, line: line)
        XCTAssertTrue(spans.contains { start, end in
            abs(start.y - end.y) < 0.001 && abs(abs(start.x - end.x) - expected) < 0.01
        }, "Missing \(expected)-point span", file: file, line: line)
    }

    private func drawingVectorSpans(on page: PDFPage, file: StaticString = #filePath,
                                    line: UInt = #line) throws -> [(CGPoint, CGPoint)] {
        final class PathSpans {
            var last: CGPoint?
            var segments: [(CGPoint, CGPoint)] = []
        }
        let spans = PathSpans()
        let table = try XCTUnwrap(CGPDFOperatorTableCreate(), file: file, line: line)
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            guard let info else { return }
            var x: CGPDFReal = 0, y: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x) else { return }
            let spans = Unmanaged<PathSpans>.fromOpaque(info).takeUnretainedValue()
            spans.last = CGPoint(x: x, y: y)
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            guard let info else { return }
            var x: CGPDFReal = 0, y: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &y), CGPDFScannerPopNumber(scanner, &x) else { return }
            let spans = Unmanaged<PathSpans>.fromOpaque(info).takeUnretainedValue()
            let point = CGPoint(x: x, y: y)
            if let last = spans.last { spans.segments.append((last, point)) }
            spans.last = point
        }
        let pdfPage = try XCTUnwrap(page.pageRef, file: file, line: line)
        let stream = try XCTUnwrap(CGPDFContentStreamCreateWithPage(pdfPage), file: file, line: line)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = try XCTUnwrap(CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(spans).toOpaque()),
                                    file: file, line: line)
        defer { CGPDFScannerRelease(scanner) }
        XCTAssertTrue(CGPDFScannerScan(scanner), file: file, line: line)
        return spans.segments
    }

    @MainActor func testShopDrawingDimensionBadgeClearsTheAdjacentCenterMark() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let support = try await Self.topFace(of: stock, at: 8, geometry: service)
        let scale = 72 / 25.4
        let first = Point2(20, 16)
        // At 1:1 the adjacent rim's center is at the first badge position for P1.
        let adjacent = first + Point2(21, 16) / scale
        let draft = SketchDraft(entities: [
            SketchEntity(.circle(center: first, radius: 2), construction: true),
            SketchEntity(.circle(center: adjacent, radius: 2), construction: true)
        ])
        let layout = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)),
                             inputs: [.datum(.xy)], name: "Drawing hole locations")
        try await append(layout, to: history)
        let centerIDs = draft.entities.map(\.id)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 8)
        let holes = try HoleParameters(frame: frame, center: .zero, diameter: 4, depth: .throughAll,
                                       sketchCenters: centerIDs)
        let feature = try await add(.hole(holes), inputs: [.target(stock.version), .face(stock.version, support.key), .profile(layout.id)],
                                    name: "Two holes", to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Marked plate",
                                                        sectionFraction: 0.5, in: history.current, geometry: service)
        let positions = sheet.centers(for: .top)
        XCTAssertEqual(positions.count, 2)
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromLeft,
                                                  first: ShopDrawingHoleCenter(featureID: feature.id, position: .sketchCenter(centerIDs[0])))
        XCTAssertEqual(try XCTUnwrap(sheet.resolve(dimension).value), 20, accuracy: 1e-6)

        func locations(centerMarks: Bool) throws -> (badge: CGRect, mark: CGRect, hasCross: Bool) {
            let rendered = try ShopDrawingPDF.render(sheet, dimensions: [dimension], centerMarks: centerMarks, printScale: .actualSize)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            let page = try XCTUnwrap(pdf.page(at: 0))
            let pageWidth = page.bounds(for: .mediaBox).width
            let spans = try drawingVectorSpans(on: page)
            let stockEdge = try XCTUnwrap(spans.filter { start, end in
                max(start.x, end.x) < pageWidth / 2 && abs(start.y - end.y) < 0.001 &&
                    abs(abs(start.x - end.x) - 60 * scale) < 0.01
            }.max { $0.0.y < $1.0.y })
            let center = CGPoint(x: min(stockEdge.0.x, stockEdge.1.x) + adjacent.x * scale,
                                 y: stockEdge.0.y - (40 - adjacent.y) * scale)
            let mark = CGRect(x: center.x - 3.25, y: center.y - 3.25, width: 6.5, height: 6.5)
            let label = try XCTUnwrap(pdf.findString("P1", withOptions: []).map { $0.bounds(for: page) }
                .first { !$0.isEmpty && $0.midX < pageWidth / 2 })
            let hasCross = spans.contains { start, end in
                abs(start.x - mark.minX) < 0.01 && abs(end.x - mark.maxX) < 0.01 &&
                    abs(start.y - center.y) < 0.01 && abs(end.y - center.y) < 0.01
            }
            return (label.insetBy(dx: -2, dy: -2), mark, hasCross)
        }

        let unmarked = try locations(centerMarks: false)
        XCTAssertFalse(unmarked.hasCross)
        XCTAssertTrue(unmarked.badge.intersects(unmarked.mark), "The fixture should put the optional mark under the default badge.")
        let marked = try locations(centerMarks: true)
        XCTAssertTrue(marked.hasCross)
        XCTAssertFalse(marked.badge.intersects(marked.mark), "Enabling center marks should keep the badge clear of the adjacent cross.")
    }

    @MainActor func testShopDrawingPlacesSevenVerifiedHoleLeadersOnOneView() async throws {
        let service = geometry
        let width = 120.0, depth = 80.0, thickness = 10.0
        let (history, _, _) = try await makeStockHistory(size: Point2(width, depth), thickness: thickness, geometry: service)
        let centers = [Point2(18, 20), Point2(46, 20), Point2(74, 20), Point2(102, 20),
                       Point2(25, 60), Point2(60, 60), Point2(95, 60)]
        let frame = SketchFrame(.xy).offsetAlongNormal(by: thickness)
        for (index, center) in centers.enumerated() {
            let body = try firstBody(in: history)
            let support = try await Self.topFace(of: body, at: thickness, geometry: service)
            let hole = try HoleParameters(frame: frame, center: center, diameter: 4, depth: .throughAll)
            try await add(.hole(hole), inputs: [.target(body.version), .face(body.version, support.key)],
                          name: "Drill \(index + 1)", to: history)
        }

        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Seven-hole plate",
                                                       sectionFraction: 0.5, in: history.current, geometry: service)
        XCTAssertEqual(sheet.holes.count, centers.count)
        let entries = try XCTUnwrap(sheet.visibleEntries[.top])
        XCTAssertEqual(entries.count, centers.count)
        XCTAssertTrue(sheet.visibleEntries[.front, default: [:]].isEmpty)
        XCTAssertTrue(sheet.visibleEntries[.right, default: [:]].isEmpty)
        let output = try ShopDrawingPDF.render(sheet, printScale: .halfSize)
        XCTAssertTrue(output.issues.isEmpty, output.issues.joined(separator: "\n"))
        let document = try XCTUnwrap(PDFDocument(data: output.data))
        let page = try XCTUnwrap(document.page(at: 0))
        let text = try XCTUnwrap(page.string)
        let spans = try drawingVectorSpans(on: page)
        let scale = 0.5 * 72 / 25.4
        // Recover the model-to-page translation from the highest stock edge in the left column.
        let halfPage = page.bounds(for: .mediaBox).midX
        let edge = try XCTUnwrap(spans.filter { start, end in
            max(start.x, end.x) < halfPage && abs(start.y - end.y) < 0.001 && abs(abs(start.x - end.x) - width * scale) < 0.01
        }.max { $0.0.y < $1.0.y })
        let panelCenter = CGPoint(x: (edge.0.x + edge.1.x) / 2, y: edge.0.y - depth * scale / 2)
        var leaders: [(start: CGPoint, end: CGPoint)] = []
        func side(of line: (CGPoint, CGPoint), point: CGPoint) -> Double {
            (line.1.x - line.0.x) * (point.y - line.0.y) - (line.1.y - line.0.y) * (point.x - line.0.x)
        }
        for (index, hole) in sheet.holes.enumerated() {
            XCTAssertTrue(text.contains("Drill \(index + 1)"))
            let center = try XCTUnwrap(hole.centers.first)
            let sample = try XCTUnwrap(entries[center.id])
            let projected = ShopDrawingSheet.View.top.project(sample - sheet.origin)
            let expected = CGPoint(x: panelCenter.x + projected.x * scale, y: panelCenter.y + projected.y * scale)
            let leaderSpans = spans.filter { start, end in
                hypot(start.x - expected.x, start.y - expected.y) < 0.01 && hypot(end.x - start.x, end.y - start.y) > 12
            }
            XCTAssertEqual(leaderSpans.count, 1, "Missing a unique leader from the verified rim for \(hole.title)")
            if let leader = leaderSpans.first {
                for other in leaders {
                    XCTAssertGreaterThanOrEqual(hypot(other.end.x - leader.1.x, other.end.y - leader.1.y), 16)
                    let crosses = side(of: leader, point: other.start) * side(of: leader, point: other.end) < 0
                        && side(of: other, point: leader.0) * side(of: other, point: leader.1) < 0
                    XCTAssertFalse(crosses, "Leader for \(hole.title) crosses another callout")
                }
                leaders.append(leader)
            }
        }
        XCTAssertEqual(leaders.count, centers.count)
    }

    @MainActor func testDrawingVerifiesHolesOnIndependentMirroredAndPatternedCopies() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        func size(_ diameter: Int) throws -> DocumentParameter {
            try .init(name: "hole_size", kind: .length, formula: .init("\(diameter) mm", unit: .mm))
        }
        try await setParameters([size(4)], in: history)
        let frame = SketchFrame(.xy).offsetAlongNormal(by: 10)
        let parameters = try HoleParameters(frame: frame, pitchCircle: .init(diameter: 20, seedAngle: 0),
                                             diameter: 4, depth: .throughAll, entrance: .countersink(diameter: 8, angle: .pi / 2),
                                             circularPattern: .init(count: 3, center: Point2(24, 20), sweep: .pi))
        let (source, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                              name: "Mounting Holes", expressions: [.init(field: .diameter, formula: try .init("hole_size", unit: .mm))],
                                              to: history)
        let mirror = try await add(.bodyMirror(.init(offset: 75)), inputs: [.target(source.version), .datum(.yz)],
                                   name: "Mirror Plate", to: history)
        let reflected = try bodyFor(mirror.id, in: history)
        let turn = try CircularCutPattern(count: 2, center: .zero, sweep: .pi / 2)
        let circular = try await add(.bodyPattern(.init(plane: .xy, pattern: .circular(turn))), inputs: [.target(reflected.version)],
                                     name: "Rotate Copy", to: history)
        let rotated = try bodyFor(circular.id, in: history)
        let grid = try RectangularCutPattern(columns: 1, rows: 2, columnSpacing: 0, rowSpacing: 65)
        let rectangular = try await add(.bodyPattern(.init(plane: .xy, pattern: .rectangular(grid))), inputs: [.target(reflected.version)],
                                        name: "Translate Copy", to: history)
        let translated = try bodyFor(rectangular.id, in: history)

        // A hole authored on the original after the copies were made belongs only to the original.
        let laterSupport = try await Self.topFace(of: source, at: 10, geometry: service)
        let later = try HoleParameters(frame: frame, center: Point2(48, 30), diameter: 3, depth: .throughAll)
        try await add(.hole(later), inputs: [.target(source.version), .face(source.version, laterSupport.key)], name: "Source Only", to: history)

        let first = ShopDrawingHoleCenter(featureID: hole.id, position: .circular(instance: 1))
        let third = ShopDrawingHoleCenter(featureID: hole.id, position: .circular(instance: 3))
        let location = try ShopDrawingDimension(view: .top, kind: .fromBottom, first: first)
        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: first, second: third)
        let dimensions = [location, spacing]
        let layout = try ShopDrawingSettings(bodyID: rotated.id, sectionAxis: .x, centerMarks: true, boltCircles: true, dimensions: dimensions)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func verify(_ part: PartEvaluation, diameter: Int) async throws {
            let shaft = "3× Ø\(diameter) mm · Through All"
            for (version, seed) in [(reflected.version, SIMD3<Double>(116, 20, 10)), (translated.version, SIMD3<Double>(116, 85, 10))] {
                let copy = try XCTUnwrap(part.versions[version])
                let holes = try await ShopDrawingHoles.resolve(for: copy, in: part, using: service)
                XCTAssertEqual(holes.map(\.id), [hole.id])
                let note = try XCTUnwrap(holes.first)
                XCTAssertNil(note.issue)
                XCTAssertTrue(note.lines.contains(shaft))
                assertDistance(try XCTUnwrap(note.anchors.first), seed, accuracy: 1e-7)
            }
            let copy = try XCTUnwrap(part.versions[rotated.version])
            let drawing = try await ShopDrawingSheet.prepare(for: copy, named: "Mirrored Bolt Circle", sectionFraction: 0.5,
                                                             sectionAxis: .x, in: part, geometry: service)
            XCTAssertEqual(drawing.holes.map(\.id), [hole.id])
            let note = try XCTUnwrap(drawing.holes.first)
            XCTAssertNil(note.issue)
            XCTAssertEqual(note.lines, [shaft, "Countersink Ø8 mm · 90°", "PCD Ø20 mm · -90° step", "-180° sweep"])
            XCTAssertEqual(drawing.centers(for: .top).count, 3)
            assertDistance(try XCTUnwrap(note.anchors.first), SIMD3(-20, 116, 10), accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.boltCircles(in: .top).first?.radius), 10, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(location).value), 26, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(spacing).value), 20, accuracy: 1e-7)
            let sheet = try ShopDrawingPDF.render(drawing, dimensions: dimensions, centerMarks: true, boltCircles: true)
            XCTAssertTrue(sheet.issues.isEmpty, sheet.issues.joined(separator: "\n"))
            let text = try XCTUnwrap(PDFDocument(data: sheet.data)?.page(at: 0)?.string).precomposedStringWithCompatibilityMapping
            XCTAssertTrue(text.contains(shaft))
            XCTAssertFalse(text.contains("Source Only"))
        }
        try await verify(history.current, diameter: 4)
        try await setParameters([size(6)], in: history, checkDownstream: true)
        try await verify(history.current, diameter: 6)
        let reopened = try await roundTrip(history, named: "Copied Bolt Circle Drawing.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first?.dimensions, dimensions)
        try await verify(reopened, diameter: 6)

        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try .rectangle(Point2(-20, 113), Point2(-13, 119)), planeOffset: 10)),
                                    inputs: [.datum(.xy)], to: history)
        let cut = try await add(.extrude(.init(distance: 2, direction: .reverse, mode: .cut)),
                                inputs: [.profile(profile.id), .target(rotated.version)], name: "Machine Through a Rim", to: history)
        let damaged = try bodyFor(cut.id, in: history)
        let drawing = try await ShopDrawingSheet.prepare(for: damaged, named: "Machined Copy", sectionFraction: 0.5,
                                                         sectionAxis: .x, in: history.current, geometry: service)
        let rejected = try XCTUnwrap(drawing.holes.first)
        XCTAssertNotNil(rejected.issue)
        XCTAssertTrue(rejected.lines.isEmpty)
        XCTAssertTrue(drawing.centers(for: .top).isEmpty)
        XCTAssertTrue(try ShopDrawingPDF.render(drawing).issues.contains { $0.contains("Mounting Holes") })

        func joinBlock(_ lower: Point2, _ upper: Point2, at z: Double, height: Double, to target: EvaluatedBody) async throws -> EvaluatedBody {
            let outline = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try .rectangle(lower, upper), planeOffset: z)),
                                        inputs: [.datum(.xy)], to: history)
            let join = try await add(.extrude(.init(distance: height, mode: .join)),
                                     inputs: [.profile(outline.id), .target(target.version)], to: history)
            return try bodyFor(join.id, in: history)
        }
        let post = try await joinBlock(Point2(109, 18), Point2(110, 22), at: 9, height: 5, to: reflected)
        let roof = try await joinBlock(Point2(109, 18), Point2(118, 22), at: 13, height: 1, to: post)
        let clear = try await ShopDrawingHoles.resolve(for: roof, in: history.current, using: service)
        XCTAssertEqual(clear.map(\.id), [hole.id])
        XCTAssertNil(clear.first?.issue)
        // The suspended pin ends at the mouth of the reflected bore clear of its walls.
        let obstructed = try await joinBlock(Point2(115.5, 19.5), Point2(116.5, 20.5), at: 10, height: 3.5, to: roof)
        let blocked = try await ShopDrawingHoles.resolve(for: obstructed, in: history.current, using: service)
        XCTAssertEqual(blocked.first?.issue, "Later modeling changed the Hole cavity.")
        XCTAssertEqual(blocked.first?.lines, [])
    }

    @MainActor func testShopDrawingKeepsPatternedHoleCentersAndDimensionsOnTheirRetainedSplitSide() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 30), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let parameters = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 8), center: Point2(10, 15),
                                            diameter: 4, depth: .throughAll, entrance: .counterbore(diameter: 8, depth: 1),
                                            pattern: .rectangular(grid))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                               name: "Mounting Holes", to: history)
        let references = (1...4).map { ShopDrawingHoleCenter(featureID: hole.id, position: .rectangular(row: 1, column: $0)) }
        let leftSpacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: references[0], second: references[1])
        let leftLayout = try ShopDrawingSettings(bodyID: stock.id, sectionAxis: .x, centerMarks: true, dimensions: [leftSpacing])
        XCTAssertTrue(try history.saveShopDrawing(leftLayout))

        func offset(_ value: Int) throws -> DocumentParameter {
            try .init(name: "parting_line", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([offset(40)], in: history)
        let split = try await add(.bodySplit(.init(offset: 40)), inputs: [.target(drilled.version), .datum(.yz)], name: "Split Plate",
                                  expressions: [.init(field: .amount, formula: .init("parting_line", unit: .mm))], to: history)
        let leftID = stock.id, rightID = try XCTUnwrap(history.current.bodies.first { $0.id != stock.id }).id
        let rightLocation = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: references[2])
        let rightSpacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: references[2], second: references[3])
        let rightLayout = try ShopDrawingSettings(bodyID: rightID, sectionAxis: .x, centerMarks: true, dimensions: [rightLocation, rightSpacing])
        XCTAssertTrue(try history.saveShopDrawing(rightLayout))
        let names: [CADID: String] = [leftID: "Left Plate Half", rightID: "Right Plate Half"]
        try await edit(history) { package in
            for index in package.manifest.bodies.indices {
                if let name = names[package.manifest.bodies[index].id] { package.manifest.bodies[index].name = name }
            }
        }

        func sheet(for id: CADID, in part: PartEvaluation) async throws -> ShopDrawingSheet {
            let body = try XCTUnwrap(part.bodies.first { $0.id == id })
            return try await ShopDrawingSheet.prepare(for: body, named: names[id] ?? "Plate Half", sectionFraction: 0.5,
                                                       sectionAxis: .x, in: part, geometry: service)
        }
        func check(_ part: PartEvaluation, rightOffset: Double) async throws {
            for (id, selected, dims) in [(leftID, Array(references.prefix(2)), [leftSpacing]),
                                         (rightID, Array(references.suffix(2)), [rightLocation, rightSpacing])] {
                let drawing = try await sheet(for: id, in: part)
                let note = try XCTUnwrap(drawing.holes.first)
                XCTAssertEqual(drawing.holes.count, 1)
                XCTAssertNil(note.issue)
                XCTAssertEqual(note.lines.first, "2× Ø4 mm · Through All")
                XCTAssertTrue(note.lines.contains("Counterbore Ø8 mm · 1 mm deep"))
                XCTAssertTrue(note.lines.contains("2 of 4 cut positions verified on this body"))
                XCTAssertEqual(drawing.centers(for: .top).map(\.id), selected)
                XCTAssertEqual(try XCTUnwrap(drawing.resolve(dims.last ?? leftSpacing).value), 20, accuracy: 1e-7)
                if id == rightID {
                    XCTAssertEqual(try XCTUnwrap(drawing.resolve(rightLocation).value), rightOffset, accuracy: 1e-7)
                }
                let pdf = try ShopDrawingPDF.render(drawing, dimensions: dims, centerMarks: true)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                let text = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
                XCTAssertTrue(text.contains("2 of 4 cut positions verified on this body"))
            }
        }
        try await check(history.current, rightOffset: 10)
        try await setParameters([offset(45)], in: history, checkDownstream: true)
        try await check(history.current, rightOffset: 5)
        let reopened = try await roundTrip(history, named: "Split Mounting Holes.maccad")
        XCTAssertEqual(Set(reopened.package.manifest.shopDrawings.map(\.bodyID)), [leftID, rightID])
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first { $0.bodyID == rightID }?.dimensions, rightLayout.dimensions)
        try await check(reopened, rightOffset: 5)

        try await setParameters([offset(51)], in: history, checkDownstream: true)
        XCTAssertEqual(history.current.states[split.id], .valid)
        for (id, retained) in [(leftID, Array(references.prefix(2))), (rightID, [references[3]])] {
            let drawing = try await sheet(for: id, in: history.current)
            XCTAssertEqual(drawing.centers(for: .top).map(\.id), retained)
            XCTAssertEqual(drawing.holes.first?.lines.first, "\(retained.count)× Ø4 mm · Through All")
            let damaged = try XCTUnwrap(drawing.holes.first { $0.issue != nil })
            XCTAssertEqual(damaged.title, "Mounting Holes · Row 1, column 3")
            XCTAssertTrue(damaged.lines.isEmpty)
            XCTAssertTrue(try ShopDrawingPDF.render(drawing).issues.contains { $0.contains(damaged.title) })
            if id == rightID { XCTAssertNil(drawing.resolve(rightSpacing).value) }
        }

        try await setParameters([offset(56)], in: history, checkDownstream: true)
        let right = try await sheet(for: rightID, in: history.current)
        XCTAssertEqual(right.centers(for: .top).map(\.id), [references[3]])
        XCTAssertTrue(right.holes.allSatisfy { $0.issue == nil })
        XCTAssertNil(right.resolve(rightLocation).value)
        XCTAssertTrue(try ShopDrawingPDF.render(right, dimensions: rightLayout.dimensions).issues.contains { $0.contains("D1") })
        history.undo()
        history.undo()
        try await check(history.current, rightOffset: 5)

        try await editFeature(hole.id, in: history, checkDownstream: true) { feature in
            feature.parameters = .hole(try .init(frame: parameters.frame, center: parameters.center,
                                                 diameter: parameters.diameter, depth: parameters.depth, entrance: parameters.entrance,
                                                 pattern: .rectangular(grid), omittedPositions: [.rectangular(row: 1, column: 2)]))
        }
        let omitted = try await sheet(for: rightID, in: history.current)
        XCTAssertEqual(omitted.centers(for: .top).map(\.id), Array(references.suffix(2)))
        XCTAssertEqual(try XCTUnwrap(omitted.resolve(rightSpacing).value), 20, accuracy: 1e-7)
        XCTAssertTrue(omitted.holes.first?.lines.contains("2 of 3 cut positions verified on this body") == true)
        XCTAssertTrue(omitted.holes.first?.lines.contains("4 planned · 1 omitted") == true)
    }

    @MainActor func testDrawingTracksJoinedHoleCentersAndRejectsAMachinedCopy() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 16), thickness: 8, geometry: service)
        func pitch(_ value: Int) throws -> DocumentParameter {
            try .init(name: "tile_pitch", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([pitch(40)], in: history)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 8), center: Point2(10, 8),
                                      diameter: 4, depth: .throughAll, entrance: .counterbore(diameter: 6, depth: 1))
        let (drilled, holeFeature) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                                      name: "Mounting Hole", to: history)
        let (mirrored, mirror) = try await addBody(.bodyMirror(.init(offset: 0, result: .joinSource)),
                                                  inputs: [.target(drilled.version), .datum(.yz)], name: "Mirror Tile", to: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 40, rowSpacing: 0)
        let layout = try BodyPatternParameters(plane: .xy, pattern: .rectangular(grid), result: .joinSource)
        let (joined, pattern) = try await addBody(.bodyPattern(layout), inputs: [.target(mirrored.version)],
                                                 name: "Pattern Tiles", expressions: [.init(field: .columnSpacing, formula: .init("tile_pitch", unit: .mm))],
                                                 to: history)
        let reflected = ShopDrawingHoleCenter.Copy(featureID: mirror.id, key: "mirror/\(stock.id)")
        let translated = ShopDrawingHoleCenter.Copy(featureID: pattern.id, key: "pattern/\(stock.id)/rectangular/0/1")
        let centers = [[], [reflected], [translated], [reflected, translated]].map {
            ShopDrawingHoleCenter(featureID: holeFeature.id, position: .seed, copies: $0)
        }
        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: centers[0], second: centers[2])
        let sheet = try ShopDrawingSettings(bodyID: stock.id, sectionAxis: .x, centerMarks: true, dimensions: [spacing])
        XCTAssertTrue(try history.saveShopDrawing(sheet))

        func drawing(in part: PartEvaluation) async throws -> ShopDrawingSheet {
            let body = try XCTUnwrap(part.active[stock.id].flatMap { part.versions[$0] })
            return try await ShopDrawingSheet.prepare(for: body, named: "Joined Tile Drawing", sectionFraction: 0.5,
                                                      sectionAxis: .x, in: part, geometry: service)
        }
        func verify(_ part: PartEvaluation, pitch: Double) async throws {
            XCTAssertEqual(part.active[stock.id], joined.version)
            let prepared = try await drawing(in: part)
            XCTAssertEqual(prepared.holes.count, 4)
            XCTAssertTrue(prepared.holes.allSatisfy { $0.issue == nil && $0.lines.contains("Counterbore Ø6 mm · 1 mm deep") },
                          prepared.holes.map { "\($0.title) \($0.lines) \($0.issue ?? "")" }.joined(separator: "\n"))
            let picks = prepared.centers(for: .top)
            XCTAssertEqual(picks.map(\.id), centers)
            let labels = prepared.centerPickerLabels(for: .top)
            XCTAssertEqual(picks.compactMap { labels[$0.id] }, (1...4).map { "Hole center · Callout \($0)" })
            for (pick, x) in zip(picks, [10, -10, pitch + 10, pitch - 10]) {
                assertDistance(pick.world, SIMD3(x, 8, 8), accuracy: 1e-7)
            }
            XCTAssertEqual(try XCTUnwrap(prepared.resolve(spacing).value), pitch, accuracy: 1e-7)
            let pdf = try ShopDrawingPDF.render(prepared, dimensions: [spacing], centerMarks: true)
            XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
            XCTAssertEqual(PDFDocument(data: pdf.data)?.pageCount, 1)
        }
        try await verify(history.current, pitch: 40)
        try await setParameters([pitch(25)], in: history, checkDownstream: true)
        let overlap = try await drawing(in: history.current)
        XCTAssertEqual(overlap.centers(for: .top).map(\.id), [centers[1], centers[2]])
        XCTAssertEqual(overlap.holes.map { $0.issue != nil }, [true, false, false, true])
        let overlapLabels = overlap.centerPickerLabels(for: .top)
        XCTAssertEqual([centers[1], centers[2]].compactMap { overlapLabels[$0] }, ["Hole center · Callout 2", "Hole center · Callout 3"])
        XCTAssertFalse(try ShopDrawingPDF.render(overlap).issues.isEmpty)
        try await setParameters([pitch(38)], in: history, checkDownstream: true)
        try await verify(history.current, pitch: 38)
        let reopened = try await roundTrip(history, named: "Joined Tile Drawing.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [sheet])
        try await verify(reopened, pitch: 38)

        let profile = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try .rectangle(Point2(48, 7), Point2(53, 9)), planeOffset: 8)),
                                    inputs: [.datum(.xy)], to: history)
        try await add(.extrude(.init(distance: 2, direction: .reverse, mode: .cut)),
                      inputs: [.profile(profile.id), .target(joined.version)], name: "Machine Through a Rim", to: history)
        let damaged = try await drawing(in: history.current)
        XCTAssertEqual(damaged.centers(for: .top).map(\.id), [centers[0], centers[1], centers[3]])
        let rejected = try XCTUnwrap(damaged.holes.first { $0.issue != nil })
        XCTAssertEqual(rejected.title, "Mounting Hole · Row 1, column 2")
        XCTAssertEqual(rejected.issue, "Later modeling changed the Hole cavity.")
        XCTAssertTrue(rejected.lines.isEmpty)
        XCTAssertNil(damaged.resolve(spacing).value)
        XCTAssertTrue(try ShopDrawingPDF.render(damaged).issues.contains { $0.contains(rejected.title) })
    }

    @MainActor func testBlueprintUsesTheVisibleVerifiedRimOnAJoinedMirror() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 24), thickness: 8, geometry: service)
        func diameter(_ value: Int) throws -> DocumentParameter {
            try .init(name: "bore_diameter", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([diameter(4)], in: history)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let parameters = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 8),
                                            pitchCircle: .init(diameter: 12, seedAngle: 0), diameter: 4, depth: .throughAll,
                                            entrance: .countersink(diameter: 8, angle: .pi / 2),
                                            circularPattern: .init(count: 3, center: Point2(20, 12), sweep: .pi))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                               name: "Mounting Bolt Circle", expressions: [.init(field: .diameter, formula: .init("bore_diameter", unit: .mm))],
                                               to: history)
        let (_, mirror) = try await addBody(.bodyMirror(.init(offset: 0, result: .joinSource)),
                                            inputs: [.target(drilled.version), .datum(.yz)], name: "Mirror Bracket", to: history)

        func cover(at x: Double) async throws -> EvaluatedBody {
            let stock = try await service.box(width: 39, depth: 24, height: 1)
            let above = try await service.transform(stock, by: .init(translation: SIMD3(x, 0, 10)))
            return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: above))
        }
        let sourceCover = try await cover(at: 0.5), copyCover = try await cover(at: -39.5)

        func check(_ part: PartEvaluation, diameter: Int, expectedSource: Bool) async throws {
            let body = try firstBody(in: part)
            let resolved = try XCTUnwrap(part.package.manifest.features.first { $0.id == hole.id })
            guard case .hole(let currentHole) = resolved.parameters else { return XCTFail("Expected the evaluated Hole.") }
            let source = try XCTUnwrap(BlueprintHoleCallout.Source(hole: currentHole, from: drilled.version, bodies: [body], in: part))
            let verified = try await source.verify(using: service)
            let callout = try XCTUnwrap(verified)
            var camera = Camera()
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let size = CGSize(width: 900, height: 600)
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05, size: size, displayScale: 2))

            func verifyRim(bodies: [EvaluatedBody], reflected: Bool) throws {
                let label = try XCTUnwrap(callout.label(in: projection, bodies: bodies, unit: .mm))
                let hit = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: bodies, radius: 0.05))
                XCTAssertEqual(hit.version, body.version)
                let mesh = body.scene.mesh
                let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
                XCTAssertEqual(rim.radius, 4, accuracy: 1e-6)
                XCTAssertEqual(mesh.worldPoint(rim.center).z, 8, accuracy: 1e-6)
                XCTAssertEqual(mesh.worldPoint(rim.center).x < 0, reflected)
                let dimensions = ["3× Ø\(diameter) mm · Through All", "Countersink Ø8 mm · 90°",
                                  reflected ? "PCD Ø12 mm · -90° step" : "PCD Ø12 mm · +90° step",
                                  reflected ? "-180° sweep" : "+180° sweep"]
                XCTAssertEqual(label.lines, reflected ? ["Reflected copy"] + dimensions : dimensions)
            }
            try verifyRim(bodies: [body], reflected: !expectedSource)
            try verifyRim(bodies: [body, sourceCover], reflected: true)
            XCTAssertNil(callout.label(in: projection, bodies: [body, sourceCover, copyCover], unit: .mm))
            if !expectedSource {
                XCTAssertNil(callout.label(in: projection, bodies: [body, copyCover], unit: .mm))
            }
        }

        try await check(history.current, diameter: 4, expectedSource: true)
        try await setParameters([diameter(5)], in: history, checkDownstream: true)
        try await check(history.current, diameter: 5, expectedSource: true)
        history.undo()
        try await check(history.current, diameter: 4, expectedSource: true)
        history.redo()
        try await check(history.current, diameter: 5, expectedSource: true)
        let reopened = try await roundTrip(history, named: "Joined Blueprint.maccad")
        try await check(reopened, diameter: 5, expectedSource: true)

        let joined = try bodyFor(mirror.id, in: history)
        let outline = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: try .rectangle(Point2(26, 11), Point2(32, 13)), planeOffset: 8)),
                                    inputs: [.datum(.xy)], to: history)
        try await add(.extrude(.init(distance: 2, direction: .reverse, mode: .cut)),
                      inputs: [.profile(outline.id), .target(joined.version)], name: "Cut Into Original Rim", to: history)
        try await check(history.current, diameter: 5, expectedSource: false)
    }

    @MainActor func testBlueprintHoleCalloutUsesIntactRimsOnEitherSplitHalf() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 30), thickness: 8, geometry: service)
        let top = try await Self.topFace(of: stock, at: 8, geometry: service)
        let grid = try RectangularCutPattern(columns: 4, rows: 1, columnSpacing: 20, rowSpacing: 0)
        let parameters = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 8), center: Point2(10, 15),
                                            diameter: 4, depth: .throughAll, entrance: .counterbore(diameter: 8, depth: 1),
                                            pattern: .rectangular(grid))
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, top.key)],
                                              name: "Mounting Holes", to: history)
        func offset(_ value: Int) throws -> DocumentParameter {
            try .init(name: "parting_line", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([offset(40)], in: history)
        let split = try await add(.bodySplit(.init(offset: 40)), inputs: [.target(drilled.version), .datum(.yz)], name: "Split Plate",
                                  expressions: [.init(field: .amount, formula: .init("parting_line", unit: .mm))], to: history)
        let leftID = stock.id
        let rightID = try XCTUnwrap(history.current.bodies.first { $0.id != leftID }).id
        let names = [leftID: "Left Plate Half", rightID: "Right Plate Half"]
        try await edit(history) { package in
            for index in package.manifest.bodies.indices {
                if let name = names[package.manifest.bodies[index].id] { package.manifest.bodies[index].name = name }
            }
        }

        let size = CGSize(width: 900, height: 600)
        var camera = Camera()
        camera.fit(minimum: stock.scene.properties.minimum, maximum: stock.scene.properties.maximum)
        camera.angles = Camera.Orientation.top.angles
        let wide = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05, size: size, displayScale: 2))
        let rightPane = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.5, size: size, displayScale: 2))
        for x in [10.0, 30] {
            let rightmostRimPoint = try XCTUnwrap(rightPane.projectedPoint(SIMD3(x + 4, 15, 8)))
            XCTAssertLessThan(rightmostRimPoint.x, rightPane.pane.minX)
        }

        func prepare(_ part: PartEvaluation) async throws -> BlueprintHoleCallout {
            let source = try XCTUnwrap(BlueprintHoleCallout.Source(hole: parameters, from: drilled.version, bodies: part.bodies, in: part))
            let verified = try await source.verify(using: service)
            return try XCTUnwrap(verified)
        }

        func verifyRim(_ callout: BlueprintHoleCallout, in projection: BlueprintProjection, bodies: [EvaluatedBody],
                       expectedBody: CADID, centers: [Double], count: Int) throws {
            let label = try XCTUnwrap(callout.label(in: projection, bodies: bodies, unit: .mm))
            let hit = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: bodies, radius: 0.05))
            XCTAssertEqual(hit.version.bodyId, expectedBody)
            let mesh = try XCTUnwrap(bodies.first { $0.version == hit.version }).scene.mesh
            let rim = try XCTUnwrap(mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4, accuracy: 1e-6)
            let center = mesh.worldPoint(rim.center)
            XCTAssertEqual(center.z, 8, accuracy: 1e-6)
            XCTAssertEqual(center.y, 15, accuracy: 1e-6)
            XCTAssertTrue(centers.contains { abs($0 - center.x) < 1e-6 })
            XCTAssertTrue(label.lines.contains("\(count)× Ø4 mm · Through All"))
            XCTAssertTrue(label.lines.contains("Counterbore Ø8 mm · 1 mm deep"))
            XCTAssertTrue(label.lines.contains("Source grid 4×1"))
            XCTAssertTrue(label.lines.contains("X +20 mm"))
            XCTAssertTrue(label.lines.contains("\(count) of 4 cut positions verified on this body"))
        }

        func checkSeparated(_ part: PartEvaluation) async throws {
            XCTAssertEqual(part.states[split.id], .valid)
            XCTAssertEqual(Set(part.bodies.map(\.id)), [leftID, rightID])
            let callout = try await prepare(part)
            try verifyRim(callout, in: wide, bodies: part.bodies, expectedBody: leftID, centers: [10, 30], count: 2)
            try verifyRim(callout, in: rightPane, bodies: part.bodies, expectedBody: rightID, centers: [50, 70], count: 2)
        }

        func checkBisected(_ part: PartEvaluation) async throws {
            XCTAssertEqual(part.states[split.id], .valid)
            let callout = try await prepare(part)
            try verifyRim(callout, in: rightPane, bodies: part.bodies, expectedBody: rightID, centers: [70], count: 1)

            var detailCamera = Camera()
            detailCamera.fit(minimum: SIMD3(46, 11, 7), maximum: SIMD3(54, 19, 9))
            detailCamera.angles = Camera.Orientation.top.angles
            let detail = try XCTUnwrap(BlueprintProjection(camera: detailCamera, split: 0.5, size: size, displayScale: 2))
            let right = try XCTUnwrap(part.bodies.first { $0.id == rightID })
            let mesh = right.scene.mesh
            let damagedRim = try XCTUnwrap(mesh.circularEdges.first {
                abs($0.radius - 4) < 1e-6 && simd_distance(mesh.worldPoint($0.center), SIMD3(50, 15, 8)) < 1e-6
            })
            let edge = try XCTUnwrap(mesh.edges.first { $0.key == damagedRim.key })
            var hasVisibleDamagedRim = false
            mesh.forEachDisplaySegment(of: edge) { start, end in
                if let midpoint = detail.clippedMidpoint(from: start, to: end, relativeTo: mesh.origin),
                   let hit = detail.pick(at: midpoint, kind: .edge, in: part.bodies, radius: 0.05),
                   hit.version == right.version, hit.meshOrdinal == damagedRim.key {
                    hasVisibleDamagedRim = true
                }
            }
            XCTAssertTrue(hasVisibleDamagedRim)
            XCTAssertNil(callout.label(in: detail, bodies: part.bodies, unit: .mm))
        }

        try await checkSeparated(history.current)
        try await setParameters([offset(51)], in: history, checkDownstream: true)
        try await checkBisected(history.current)
        history.undo()
        try await checkSeparated(history.current)
        history.redo()
        try await checkBisected(history.current)
    }

    @MainActor func testScaledBoltCircleRemainsVerifiedInDrawingAndPDF() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 60), thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let parameters = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10),
                                            pitchCircle: .init(diameter: 24, seedAngle: 0), diameter: 4, depth: .throughAll,
                                            entrance: .countersink(diameter: 8, angle: .pi / 2),
                                            circularPattern: .init(count: 4, center: Point2(40, 30), sweep: 2 * .pi),
                                            omittedPositions: [.circular(instance: 4)])
        let (drilled, hole) = try await addBody(.hole(parameters), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                               name: "Countersunk Bolt Circle", to: history)
        func ratio(_ value: Int) throws -> DocumentParameter {
            try .init(name: "size_ratio", kind: .number, formula: .init(String(value), unit: .mm))
        }
        try await setParameters([ratio(2)], in: history)
        let scaleInput = FeatureExpression(field: .amount, formula: try ParameterFormula("size_ratio", unit: .mm))
        let (enlarged, _) = try await addBody(.bodyScale(.init(factor: 2, pivot: .custom(SIMD3(10, 12, 2)))),
                                             inputs: [.target(drilled.version)], name: "Named Scale", expressions: [scaleInput], to: history)
        let (moved, _) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(125, 5, -1))),
                                          inputs: [.target(enlarged.version)], name: "Turn Flange", to: history)
        try await add(.bodyScale(.init(factor: 0.75)), inputs: [.target(moved.version)], name: "Final Scale", to: history)
        let first = ShopDrawingHoleCenter(featureID: hole.id, position: .circular(instance: 1))
        let third = ShopDrawingHoleCenter(featureID: hole.id, position: .circular(instance: 3))
        let left = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: first)
        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: first, second: third)
        let dimensions = [left, spacing]
        let layout = try ShopDrawingSettings(bodyID: stock.id, sectionFraction: 0.5, sectionAxis: .x,
                                             centerMarks: true, boltCircles: true, dimensions: dimensions)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func check(_ part: PartEvaluation, scale: Double, seed: SIMD3<Double>) async throws {
            let body = try firstBody(in: part)
            let drawing = try await ShopDrawingSheet.prepare(for: body, named: "Scaled Bolt Circle", sectionFraction: 0.5,
                                                             sectionAxis: .x, in: part, geometry: service)
            let callout = try XCTUnwrap(drawing.holes.first)
            XCTAssertNil(callout.issue)
            func mm(_ value: Double) -> String { "\(Dimensions.format(value, unit: .mm)) mm" }
            let shaft = "3× Ø\(mm(4 * scale)) · Through All"
            let entrance = "Countersink Ø\(mm(8 * scale)) · 90°"
            let pitch = "PCD Ø\(mm(24 * scale)) · +90° step"
            XCTAssertEqual(callout.lines, [shaft, entrance, pitch, "4 planned · 1 omitted"])
            XCTAssertEqual(callout.entranceRadius, 4 * scale, accuracy: 1e-9)
            XCTAssertEqual(drawing.centers(for: .top).map(\.id),
                           [first, .init(featureID: hole.id, position: .circular(instance: 2)), third])
            assertDistance(try XCTUnwrap(callout.centers.first?.world), seed, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.boltCircles(in: .top).first?.radius), 12 * scale, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(left).value), 30 * scale, accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(spacing).value), 24 * scale, accuracy: 1e-7)

            let path = try XCTUnwrap(BlueprintHolePath(from: drilled.version, to: body, in: part))
            XCTAssertEqual(path.lengthScale, scale, accuracy: 1e-9)
            var camera = Camera()
            camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.1,
                                                                size: CGSize(width: 800, height: 600), displayScale: 2))
            let anchors = BlueprintHoleAnchors(parameters: parameters, frame: path.frame, mesh: body.scene.mesh,
                                               diagnostics: part.patternCutDiagnostics[hole.id], lengthScale: path.lengthScale)
            let point = try XCTUnwrap(anchors.visiblePoint(in: projection, on: body.version, bodies: [body]))
            let hit = try XCTUnwrap(projection.pick(at: point, kind: .edge, in: [body], radius: 0.05))
            let rim = try XCTUnwrap(body.scene.mesh.circularEdges.first { $0.key == hit.meshOrdinal })
            XCTAssertEqual(rim.radius, 4 * scale, accuracy: 1e-7)

            let sheet = try ShopDrawingPDF.render(drawing, dimensions: dimensions, centerMarks: true, boltCircles: true)
            XCTAssertTrue(sheet.issues.isEmpty, sheet.issues.joined(separator: "\n"))
            let pdf = try XCTUnwrap(PDFDocument(data: sheet.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let text = try XCTUnwrap(pdf.page(at: 0)?.string).precomposedStringWithCompatibilityMapping
            for line in [shaft, entrance, pitch] { XCTAssertTrue(text.contains(line), text) }
        }

        let original = SIMD3<Double>(57.75, 74.25, 12.75), resized = SIMD3<Double>(44.25, 105.75, 18.75)
        try await check(history.current, scale: 1.5, seed: original)
        try await setParameters([ratio(3)], in: history, checkDownstream: true)
        try await check(history.current, scale: 2.25, seed: resized)
        history.undo()
        try await check(history.current, scale: 1.5, seed: original)
        history.redo()
        let reopened = try await roundTrip(history, named: "Scaled Bolt Circle Drawing.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first?.dimensions, dimensions)
        try await check(reopened, scale: 2.25, seed: resized)
    }

    @MainActor func testShopDrawingHoleCalloutTracksNamedSizeAndUnavailableFeatures() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let drill = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10),
                                       center: Point2(20, 20), diameter: 4, depth: .throughAll,
                                       entrance: .countersink(diameter: 8, angle: .pi / 2))
        let feature = Feature(.hole(drill), inputs: [.target(stock.version), .face(stock.version, support.key)],
                              expressions: [FeatureExpression(field: .diameter, formula: try ParameterFormula("drill", unit: .mm))])
        func parameter(_ diameter: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "drill", kind: .length, formula: ParameterFormula("\(diameter) mm", unit: .mm))
        }
        var package = history.current.package
        package.manifest.setParameters([try parameter(4)])
        package.manifest.features.append(feature)
        try history.commit(try await history.prepare(package))
        let initial = try await ShopDrawingHoles.resolve(for: firstBody(in: history), in: history.current, using: service)
        XCTAssertEqual(initial.first?.lines.first, "Ø4 mm · Through All")

        package = history.current.package
        package.manifest.displayLengthUnit = .cm
        package.manifest.setParameters([try parameter(6)])
        try history.commit(try await history.prepare(package))
        let updated = try await ShopDrawingHoles.resolve(for: firstBody(in: history), in: history.current, using: service)
        XCTAssertEqual(updated.map(\.id), [feature.id])
        XCTAssertEqual(updated.first?.lines, ["Ø\(Dimensions.format(6, unit: .cm)) cm · Through All",
                                              "Countersink Ø\(Dimensions.format(8, unit: .cm)) cm · 90°"])
        let drawing = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Drawing Test Plate",
                                                        sectionFraction: 0.5, in: history.current, geometry: service)
        XCTAssertEqual(try XCTUnwrap(drawing.sectionCoordinate), 5, accuracy: 1e-7)
        XCTAssertEqual(drawing.sectionAxis, .z)
        XCTAssertFalse(drawing.sectionReversed)
        XCTAssertFalse(try XCTUnwrap(drawing.sectionMesh).edges.isEmpty)
        let sheet = try ShopDrawingPDF.render(drawing)
        XCTAssertTrue(sheet.issues.isEmpty)
        let pdf = try XCTUnwrap(PDFDocument(data: sheet.data))
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox).width, 420 * 72 / 25.4, accuracy: 0.01)
        let text = try XCTUnwrap(page.string)
        for label in ["Drawing Test Plate", "Top", "Front", "Right", "Section A", "Countersink", "Through All"] {
            XCTAssertTrue(text.contains(label), label)
        }
        XCTAssertTrue(text.contains("Ø0.6 cm"))

        package = history.current.package
        package.manifest.features[package.manifest.features.count - 1].inputs[1] = .face(stock.version, "missing-face")
        try history.commit(try await history.prepare(package))
        let blocked = try await ShopDrawingHoles.resolve(for: firstBody(in: history), in: history.current, using: service)
        XCTAssertEqual(blocked.first?.issue, history.current.states[feature.id]?.message)
        XCTAssertNotNil(blocked.first?.issue)
        XCTAssertEqual(blocked.first?.lines, [])
        let blockedDrawing = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Drawing Test Plate",
                                                               sectionFraction: 0.5, in: history.current, geometry: service)
        XCTAssertTrue(blockedDrawing.standaloneCenterMarks(in: .top).isEmpty)
        let blockedSheet = try ShopDrawingPDF.render(blockedDrawing, centerMarks: true)
        XCTAssertEqual(blockedSheet.issues.count, 1)
        XCTAssertFalse(PDFDocument(data: blockedSheet.data)?.page(at: 0)?.string?.contains("Ø0.6 cm") ?? true)

        package = history.current.package
        package.manifest.features[package.manifest.features.count - 1].enabled = false
        try history.commit(try await history.prepare(package))
        let suppressed = try await ShopDrawingHoles.resolve(for: firstBody(in: history), in: history.current, using: service)
        XCTAssertTrue(suppressed.isEmpty)
    }

    @MainActor func testCounterboreCalloutsDistinguishRetainedDamagedAndDiscardedBooleanIntersectionPositions() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let fixture = examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad")
        let original = try await NativePackage.open(fixture)
        history.open(try await history.prepareOpen(original))
        let drilled = try firstBody(in: history)
        let holeRecord = try XCTUnwrap(original.manifest.features.last)
        guard case .hole(let hole) = holeRecord.parameters else { return XCTFail("Expected the mounting plate counterbores.") }

        let outline = try await add(Feature.rectSketch(.zero, Point2(80, 55)), to: history)
        let tool = try await add(Feature.extrude(outline.id, distance: 10, name: "Clipping Solid"), to: history)
        let clip = try bodyFor(tool.id, in: history)
        func parameters(trim: Int) throws -> [DocumentParameter] {
            let shift = try DocumentParameter(name: "trim_x", kind: .length, formula: .init("\(trim) mm", unit: .mm))
            return (original.manifest.parameters ?? []) + [shift]
        }
        try await setParameters(parameters(trim: -4), in: history)
        let move = try await add(.transform(.init(translation: SIMD3(-4, 0, 0))), inputs: [.target(clip.version)],
                                 name: "Set Clipping Boundary",
                                 expressions: [.init(field: .translation(0), formula: .init("trim_x", unit: .mm))], to: history)
        let placed = BodyVersion(clip.id, move.id)
        let intersection = try await add(.boolean(.intersect), inputs: [.target(drilled.version), .tool(placed)],
                                         name: "Trim Mounting Plate", to: history)
        let result = BodyVersion(drilled.id, intersection.id)
        let leftBore = ShopDrawingHoleCenter(featureID: holeRecord.id, position: .rectangular(row: 1, column: 1))
        let rightBore = ShopDrawingHoleCenter(featureID: holeRecord.id, position: .rectangular(row: 1, column: 2))
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromRight, first: leftBore)
        let rightDimension = try ShopDrawingDimension(view: .top, kind: .fromRight, first: rightBore)
        let layout = try ShopDrawingSettings(bodyID: drilled.id, sectionAxis: .y, centerMarks: true, dimensions: [dimension])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func check(_ part: PartEvaluation, width: Double, verified: Int, damaged: Bool = false) async throws {
            XCTAssertEqual(part.active, [drilled.id: result])
            let trimmed = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(trimmed.scene.properties.maximum.x, width, accuracy: 1e-6)
            let drawing = try await ShopDrawingSheet.prepare(for: trimmed, named: "Trimmed Mounting Plate",
                                                              sectionFraction: 0.5, sectionAxis: .y, in: part, geometry: service)
            let source = try XCTUnwrap(BlueprintHoleCallout.Source(hole: hole, from: drilled.version, bodies: [trimmed], in: part))
            let callout = try await source.verify(using: service)
            XCTAssertEqual(drawing.centers(for: .top).count, verified)
            if verified == 0 {
                XCTAssertTrue(drawing.holes.isEmpty)
                XCTAssertTrue(try ShopDrawingPDF.render(drawing).issues.isEmpty)
                XCTAssertNil(drawing.resolve(dimension).value)
                XCTAssertNil(callout)
                return
            }
            let pdf = try ShopDrawingPDF.render(drawing, dimensions: [dimension], centerMarks: true)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            let note = try XCTUnwrap(drawing.holes.first)
            XCTAssertNil(note.issue)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(dimension).value), width - 12, accuracy: 1e-7)
            XCTAssertTrue(page.contains("\(verified)× Ø5.2 mm · Through All"))
            XCTAssertTrue(page.contains("Counterbore Ø10 mm · 3 mm deep"))
            if verified == 4 {
                XCTAssertEqual(trimmed.scene.properties.volume, drilled.scene.properties.volume - 2_200, accuracy: 1e-6)
                XCTAssertEqual(try XCTUnwrap(drawing.resolve(rightDimension).value), 8, accuracy: 1e-7)
            } else {
                XCTAssertNil(drawing.resolve(rightDimension).value)
                XCTAssertTrue(page.contains("2 of 4 cut positions verified on this body"))
            }
            if damaged {
                let changed = drawing.holes.filter { $0.issue != nil }
                XCTAssertEqual(changed.count, 2)
                XCTAssertTrue(changed.allSatisfy { $0.title.hasSuffix("column 2") && $0.lines.isEmpty })
                XCTAssertTrue(pdf.issues.contains { $0.contains("The Hole cavity changed on this body.") })
            } else {
                XCTAssertTrue(pdf.issues.isEmpty)
                XCTAssertEqual(drawing.holes.count, 1)
                if verified == 2 {
                    XCTAssertFalse(try ShopDrawingPDF.render(drawing, dimensions: [rightDimension]).issues.isEmpty)
                }
            }
            var camera = Camera()
            camera.fit(minimum: trimmed.scene.properties.minimum, maximum: trimmed.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05,
                                                                size: CGSize(width: 900, height: 600), displayScale: 2))
            let label = try XCTUnwrap(callout?.label(in: projection, bodies: [trimmed], unit: .mm))
            XCTAssertTrue(label.lines.contains("\(verified)× Ø5.2 mm · Through All"))
            let edge = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: [trimmed], radius: 0.05))
            let rim = try XCTUnwrap(trimmed.scene.mesh.circularEdges.first { $0.key == edge.meshOrdinal })
            XCTAssertEqual(rim.radius, 5, accuracy: 1e-7)
            if verified == 2 { XCTAssertEqual(trimmed.scene.mesh.worldPoint(rim.center).x, 12, accuracy: 1e-7) }
        }

        try await check(history.current, width: 76, verified: 4)
        try await setParameters(parameters(trim: -12), in: history, checkDownstream: true)
        try await check(history.current, width: 68, verified: 2, damaged: true)
        try await setParameters(parameters(trim: -23), in: history, checkDownstream: true)
        try await check(history.current, width: 57, verified: 2)
        try await setParameters(parameters(trim: -75), in: history, checkDownstream: true)
        try await check(history.current, width: 5, verified: 0)
        history.undo()
        try await check(history.current, width: 57, verified: 2)
        history.redo()
        try await check(history.current, width: 5, verified: 0)
        history.undo()
        let reopened = try await roundTrip(history, named: "Trimmed Counterbored Plate.maccad")
        try await check(reopened, width: 57, verified: 2)
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first { $0.bodyID == drilled.id }, layout)
    }

    @MainActor func testIntersectToolCounterboresKeepVerifiedDrawingCentersAndBlockDamagedPDF() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let fixture = examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad")
        let original = try await NativePackage.open(fixture)
        history.open(try await history.prepareOpen(original))
        let plate = try firstBody(in: history)
        let hole = try XCTUnwrap(original.manifest.features.last)
        guard case .hole(let parameters) = hole.parameters else { return XCTFail("Expected the mounting plate counterbores.") }

        func namedParameters(rightEdge: Int) throws -> [DocumentParameter] {
            let edge = try DocumentParameter(name: "intersection_right_edge", kind: .length, formula: .init("\(rightEdge) mm", unit: .mm))
            return (original.manifest.parameters ?? []) + [edge]
        }
        try await setParameters(namedParameters(rightEdge: 57), in: history)
        let outline = try await add(Feature.rectSketch(.zero, Point2(80, 55)), to: history)
        let extrusion = try await add(Feature.extrude(outline.id, distance: 10, name: "Drawing Blank"), to: history)
        let blank = try bodyFor(extrusion.id, in: history)
        let position = try await add(.transform(.init(translation: SIMD3(-23, 0, 0))), inputs: [.target(blank.version)],
                                     name: "Position Drawing Blank",
                                     expressions: [.init(field: .translation(0),
                                                         formula: .init("intersection_right_edge - 80 mm", unit: .mm))], to: history)
        let placed = BodyVersion(blank.id, position.id)
        let intersection = try await add(.boolean(.intersect), inputs: [.target(placed), .tool(plate.version)],
                                         name: "Intersect Blank With Counterbored Plate", to: history)
        let result = BodyVersion(blank.id, intersection.id)
        let body = try XCTUnwrap(history.current.versions[result])
        let notes = try await ShopDrawingHoles.resolve(for: body, in: history.current, using: service)
        XCTAssertEqual(notes.map(\.id), [hole.id])
        let centerIDs = try XCTUnwrap(notes.first).centers.map(\.id)
        XCTAssertEqual(centerIDs.map(\.position), [.rectangular(row: 1, column: 1), .rectangular(row: 2, column: 1)])
        XCTAssertTrue(centerIDs.allSatisfy { $0.featureID == hole.id && $0.copies.map(\.featureID) == [intersection.id] })
        let first = try XCTUnwrap(centerIDs.first)
        let second = try XCTUnwrap(centerIDs.last)
        let spacing = try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: first, second: second)
        let layout = try ShopDrawingSettings(bodyID: blank.id, sectionAxis: .y, centerMarks: true, dimensions: [spacing])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func checkIntersectToolDrawing(_ part: PartEvaluation, rightEdge: Double, damaged: Bool) async throws {
            XCTAssertEqual(part.active, [blank.id: result])
            let trimmed = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(trimmed.scene.properties.maximum.x, rightEdge, accuracy: 1e-6)
            let boreVolume = Double.pi * (5 * 5 * 3 + 2.6 * 2.6 * 7)
            let removedBores = damaged ? 3.0 : 2.0
            XCTAssertEqual(trimmed.scene.properties.volume, rightEdge * 55 * 10 - removedBores * boreVolume, accuracy: 1e-6)

            let drawing = try await ShopDrawingSheet.prepare(for: trimmed, named: "Intersected Drawing Blank",
                                                              sectionFraction: 0.5, sectionAxis: .y, in: part, geometry: service)
            let verified = drawing.holes.filter { $0.issue == nil }
            XCTAssertEqual(verified.map(\.id), [hole.id])
            let note = try XCTUnwrap(verified.first)
            XCTAssertTrue(note.title.hasPrefix(hole.name))
            XCTAssertTrue(note.title.contains("Mounting Plate"))
            let shaft = "2× Ø5.2 mm · Through All", seat = "Counterbore Ø10 mm · 3 mm deep"
            XCTAssertTrue(note.lines.contains(shaft))
            XCTAssertTrue(note.lines.contains(seat))
            XCTAssertEqual(drawing.centers(for: .top).map(\.id), centerIDs)
            assertDistance(try XCTUnwrap(note.centers.first?.world), SIMD3(12, 12, 10), accuracy: 1e-7)
            assertDistance(try XCTUnwrap(note.centers.last?.world), SIMD3(12, 43, 10), accuracy: 1e-7)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(spacing).value), 31, accuracy: 1e-7)

            let pdf = try ShopDrawingPDF.render(drawing, dimensions: [spacing], centerMarks: true)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            XCTAssertTrue(page.contains(shaft))
            XCTAssertTrue(page.contains(seat))
            XCTAssertFalse(page.contains("4× Ø5.2 mm"))
            let changed = drawing.holes.filter { $0.issue != nil }
            if damaged {
                XCTAssertEqual(changed.count, 2)
                XCTAssertTrue(changed.allSatisfy { $0.id == hole.id && $0.title.hasSuffix("column 2") && $0.lines.isEmpty })
                XCTAssertTrue(pdf.issues.contains { $0.contains("The Hole cavity changed on this body.") })
            } else {
                XCTAssertTrue(changed.isEmpty)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
            }

            let source = try XCTUnwrap(BlueprintHoleCallout.Source(hole: parameters, from: plate.version, bodies: [trimmed], in: part))
            let callout = try await source.verify(using: service)
            var camera = Camera()
            camera.fit(minimum: trimmed.scene.properties.minimum, maximum: trimmed.scene.properties.maximum)
            camera.angles = Camera.Orientation.top.angles
            let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05,
                                                                size: CGSize(width: 900, height: 600), displayScale: 2))
            let label = try XCTUnwrap(callout?.label(in: projection, bodies: [trimmed], unit: .mm))
            XCTAssertTrue(label.lines.contains(shaft))
            XCTAssertTrue(label.lines.contains(seat))
            let edge = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: [trimmed], radius: 0.05))
            XCTAssertEqual(edge.version, result)
            let rim = try XCTUnwrap(trimmed.scene.mesh.circularEdges.first { $0.key == edge.meshOrdinal })
            XCTAssertEqual(rim.radius, 5, accuracy: 1e-7)
            XCTAssertEqual(trimmed.scene.mesh.worldPoint(rim.center).x, 12, accuracy: 1e-7)
        }

        try await checkIntersectToolDrawing(history.current, rightEdge: 57, damaged: false)
        try await setParameters(namedParameters(rightEdge: 68), in: history, checkDownstream: true)
        try await checkIntersectToolDrawing(history.current, rightEdge: 68, damaged: true)
        history.undo()
        try await checkIntersectToolDrawing(history.current, rightEdge: 57, damaged: false)
        history.redo()
        try await checkIntersectToolDrawing(history.current, rightEdge: 68, damaged: true)
        history.undo()
        let reopened = try await roundTrip(history, named: "Intersect Tool Counterbore Drawing.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first { $0.bodyID == blank.id }, layout)
        try await checkIntersectToolDrawing(reopened, rightEdge: 57, damaged: false)
    }

    @MainActor func testRepeatedIntersectKeepsSavedHoleCenterAliasesAndOneCallout() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let original = try await NativePackage.open(examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad"))
        history.open(try await history.prepareOpen(original))
        let plate = try firstBody(in: history)
        let hole = try XCTUnwrap(original.manifest.features.last)

        func parameters(rightEdge: Int) throws -> [DocumentParameter] {
            let edge = try DocumentParameter(name: "right_edge", kind: .length, formula: .init("\(rightEdge) mm", unit: .mm))
            return (original.manifest.parameters ?? []) + [edge]
        }
        try await setParameters(parameters(rightEdge: 57), in: history)
        let outline = try await add(Feature.rectSketch(.zero, Point2(80, 55)), to: history)
        let stock = try await add(Feature.extrude(outline.id, distance: 10, name: "Drawing Blank"), to: history)
        let blank = try bodyFor(stock.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(-23, 0, 0))), inputs: [.target(blank.version)],
                                 name: "Place Drawing Blank", expressions: [
                                    .init(field: .translation(0), formula: .init("right_edge - 80 mm", unit: .mm))
                                 ], to: history)
        let firstCommon = try await add(.boolean(.intersect, keepTool: true),
                                         inputs: [.target(BodyVersion(blank.id, move.id)), .tool(plate.version)], to: history)
        let firstBody = try bodyFor(firstCommon.id, in: history)
        let firstNotes = try await ShopDrawingHoles.resolve(for: firstBody, in: history.current, using: service)
        let originalCenters = try XCTUnwrap(firstNotes.first).centers.map(\.id)
        let first = try XCTUnwrap(originalCenters.first), second = try XCTUnwrap(originalCenters.last)
        XCTAssertEqual(originalCenters.count, 2)
        let spacing = try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: first, second: second)
        let firstLayout = try ShopDrawingSettings(bodyID: blank.id, sectionAxis: .y, centerMarks: true, dimensions: [spacing])
        XCTAssertTrue(try history.saveShopDrawing(firstLayout))

        let repeated = try await add(.boolean(.intersect), inputs: [.target(firstBody.version), .tool(plate.version)], to: history)
        func alias(for center: ShopDrawingHoleCenter) -> ShopDrawingHoleCenter {
            .init(featureID: hole.id, position: center.position,
                  copies: [.init(featureID: repeated.id, key: "tool/\(plate.id.description)")])
        }
        let alternateSpacing = try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: alias(for: first), second: alias(for: second))
        let invalidSpacing = try ShopDrawingDimension(view: .top, kind: .horizontalSpacing, first: first, second: alias(for: first))
        let layout = try ShopDrawingSettings(bodyID: blank.id, sectionAxis: .y, centerMarks: true, dimensions: [spacing, alternateSpacing])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func check(_ part: PartEvaluation, damaged: Bool) async throws {
            let body = try XCTUnwrap(part.versions[BodyVersion(blank.id, repeated.id)])
            XCTAssertEqual(part.active, [blank.id: body.version])
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Repeated Intersect",
                                                           sectionFraction: 0.5, sectionAxis: .y, in: part, geometry: service)
            let centers = sheet.centers(for: .top)
            XCTAssertEqual(centers.map(\.id), originalCenters)
            let labels = sheet.centerPickerLabels(for: .top)
            XCTAssertEqual(centers.compactMap { labels[$0.id] }, ["Row 1, column 1", "Row 2, column 1"])
            for (center, originalID) in zip(centers, originalCenters) {
                XCTAssertEqual(center.aliasIDs, [alias(for: originalID)])
            }
            for dimension in layout.dimensions {
                XCTAssertEqual(try XCTUnwrap(sheet.resolve(dimension).value), 31, accuracy: 1e-7)
            }
            XCTAssertNil(sheet.resolve(invalidSpacing).value)
            XCTAssertEqual(sheet.holes.filter { $0.issue == nil }.count, 1)
            XCTAssertEqual(sheet.holes.filter { $0.issue != nil }.count, damaged ? 2 : 0)
            let pdf = try ShopDrawingPDF.render(sheet, dimensions: layout.dimensions, centerMarks: true)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            XCTAssertEqual(page.components(separatedBy: "2× Ø5.2 mm").count, 2)
            XCTAssertEqual(pdf.issues.isEmpty, !damaged, pdf.issues.joined(separator: "\n"))
        }

        try await check(history.current, damaged: false)
        let reopened = try await roundTrip(history, named: "Repeated Counterbore Drawing.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [layout])
        try await check(reopened, damaged: false)
        try await setParameters(parameters(rightEdge: 68), in: history, checkDownstream: true)
        try await check(history.current, damaged: true)
        history.undo()
        try await check(history.current, damaged: false)
    }

    @MainActor func testIntersectHoleAliasCannotHideCavitiesClippedOnTheJoinedResult() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let original = try await NativePackage.open(examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad"))
        history.open(try await history.prepareOpen(original))
        let plate = try firstBody(in: history)
        let hole = try XCTUnwrap(original.manifest.features.last)

        func clippedBlank(width: Double, keepingTool: Bool) async throws -> EvaluatedBody {
            let outline = try await add(Feature.rectSketch(.zero, Point2(width, 55)), to: history)
            let stock = try await add(Feature.extrude(outline.id, distance: 10), to: history)
            let blank = try bodyFor(stock.id, in: history)
            let common = try await add(.boolean(.intersect, keepTool: keepingTool),
                                        inputs: [.target(blank.version), .tool(plate.version)], to: history)
            return try bodyFor(common.id, in: history)
        }

        let sliver = try await clippedBlank(width: 5, keepingTool: true)
        let absent = try await ShopDrawingHoles.resolve(for: sliver, in: history.current, using: service)
        XCTAssertTrue(absent.isEmpty)
        let clipped = try await clippedBlank(width: 13, keepingTool: false)
        let (joined, _) = try await addBody(.boolean(.union), inputs: [.target(sliver.version), .tool(clipped.version)], to: history)
        XCTAssertEqual(joined.id, sliver.id)
        XCTAssertEqual(joined.scene.properties.maximum.x, 13, accuracy: 1e-6)
        let drawing = try await ShopDrawingSheet.prepare(for: joined, named: "Joined Clipped Seats",
                                                          sectionFraction: 0.5, sectionAxis: .y, in: history.current, geometry: service)
        XCTAssertEqual(drawing.holes.map(\.id), [hole.id, hole.id])
        XCTAssertTrue(drawing.holes.allSatisfy { $0.issue != nil && $0.title.hasSuffix("column 1") && $0.lines.isEmpty })
        XCTAssertTrue(drawing.centers(for: .top).isEmpty)
        let pdf = try ShopDrawingPDF.render(drawing)
        XCTAssertEqual(pdf.issues.count, 2)
        let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertFalse(page.contains("Counterbore Ø10 mm"))
    }

    @MainActor func testObliqueBooleanIntersectionDiscardsHoleGuardsOverlappingTheResultBounds() async throws {
        let history = makeHistory()
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let original = try await NativePackage.open(examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad"))
        history.open(try await history.prepareOpen(original))
        let plate = try firstBody(in: history)
        let hole = try XCTUnwrap(original.manifest.features.last)
        let points = [Point2.zero, Point2(66, 0), Point2(0, 66)]
        let edges = zip(points, points.dropFirst() + [points[0]]).map { SketchEntity(.line($0, $1)) }
        let outline = try await add(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: edges))),
                                    inputs: [.datum(.xy)], to: history)
        let extrusion = try await add(Feature.extrude(outline.id, distance: 10), to: history)
        let tool = try bodyFor(extrusion.id, in: history)
        let intersection = try await add(.boolean(.intersect), inputs: [.target(plate.version), .tool(tool.version)], to: history)
        let trimmed = try bodyFor(intersection.id, in: history)
        XCTAssertEqual(trimmed.scene.properties.maximum.x, 66, accuracy: 1e-6)
        // The right rims extend to X 63 mm, so their guards overlap the result bounds.
        let notes = try await ShopDrawingHoles.resolve(for: trimmed, in: history.current, using: geometry)
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        XCTAssertNil(note.issue)
        XCTAssertEqual(note.centers.map(\.id), [
            .init(featureID: hole.id, position: .rectangular(row: 1, column: 1)),
            .init(featureID: hole.id, position: .rectangular(row: 2, column: 1))
        ])
    }

    @MainActor func testUnionToolHoleCalloutsFollowTheTargetAndInvalidateWhenPadFillsASeat() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let fixture = examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad")
        let original = try await NativePackage.open(fixture)
        history.open(try await history.prepareOpen(original))
        let plate = try firstBody(in: history)
        let hole = try XCTUnwrap(original.manifest.features.last)
        guard case .hole(let parameters) = hole.parameters else { return XCTFail("Expected the mounting plate counterbores.") }

        func namedParameters(padX: Int) throws -> [DocumentParameter] {
            let x = try DocumentParameter(name: "union_pad_x", kind: .length, formula: .init("\(padX) mm", unit: .mm))
            return (original.manifest.parameters ?? []) + [x]
        }
        try await setParameters(namedParameters(padX: -10), in: history)
        let padSketch = try await add(Feature.rectSketch(.zero, Point2(13, 55)), to: history)
        let padFeature = try await add(Feature.extrude(padSketch.id, distance: 10, name: "Union Pad"), to: history)
        let pad = try bodyFor(padFeature.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(-10, 0, 0))), inputs: [.target(pad.version)],
                                 name: "Position Union Pad",
                                 expressions: [.init(field: .translation(0), formula: try .init("union_pad_x", unit: .mm))], to: history)
        let movedPad = BodyVersion(pad.id, move.id)
        // This additional tool is fully contained in uncut plate material.
        let insertSketch = try await add(Feature.rectSketch(Point2(30, 24), Point2(32, 26), offset: 1), to: history)
        let insertFeature = try await add(Feature.extrude(insertSketch.id, distance: 1, name: "Embedded Union Tool"), to: history)
        let insert = try bodyFor(insertFeature.id, in: history)
        let union = try await add(.boolean(.union), inputs: [.target(movedPad), .tool(plate.version), .tool(insert.version)],
                                  name: "Join Pad and Counterbored Plate", to: history)
        let result = BodyVersion(pad.id, union.id)

        func resultBody(in part: PartEvaluation) throws -> EvaluatedBody {
            XCTAssertEqual(part.active[pad.id], result)
            return try XCTUnwrap(part.versions[result])
        }
        let joined = try resultBody(in: history.current)
        let notes = try await ShopDrawingHoles.resolve(for: joined, in: history.current, using: service)
        XCTAssertEqual(notes.map(\.id), [hole.id])
        let centers = try XCTUnwrap(notes.first?.centers)
        let centerIDs = centers.map(\.id)
        XCTAssertEqual(centerIDs.map(\.featureID), Array(repeating: hole.id, count: 4))
        XCTAssertTrue(centerIDs.allSatisfy { $0.copies.map(\.featureID) == [union.id] })
        XCTAssertEqual(Set(centerIDs).count, 4)
        let firstCenter = try XCTUnwrap(centerIDs.first { $0.position == .rectangular(row: 1, column: 1) })
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: firstCenter)
        let layout = try ShopDrawingSettings(bodyID: pad.id, sectionAxis: .y, centerMarks: true, dimensions: [dimension])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func check(_ part: PartEvaluation, seatsIntact: Bool) async throws {
            let body = try resultBody(in: part)
            let drawing = try await ShopDrawingSheet.prepare(for: body, named: "Joined Counterbored Plate",
                                                             sectionFraction: 0.5, sectionAxis: .y, in: part, geometry: service)
            let pdf = try ShopDrawingPDF.render(drawing, dimensions: [dimension], centerMarks: true)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            let source = try XCTUnwrap(BlueprintHoleCallout.Source(hole: parameters, from: plate.version, bodies: [body], in: part))
            let callout = try await source.verify(using: service)

            if seatsIntact {
                XCTAssertEqual(body.scene.properties.volume, plate.scene.properties.volume + 5_500, accuracy: 1e-6)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                XCTAssertTrue(page.contains("4× Ø5.2 mm · Through All"))
                XCTAssertTrue(page.contains("Counterbore Ø10 mm · 3 mm deep"))
                XCTAssertEqual(drawing.centers(for: .top).map(\.id), centerIDs)
                for center in drawing.centers(for: .top) {
                    guard case .rectangular(let row, let column) = center.id.position else {
                        XCTFail("Expected each transferred center to keep its grid position.")
                        continue
                    }
                    assertDistance(center.world, SIMD3(column == 1 ? 12 : 68, row == 1 ? 12 : 43, 10), accuracy: 1e-7)
                }
                XCTAssertEqual(try XCTUnwrap(drawing.resolve(dimension).value), 22, accuracy: 1e-7)
                var camera = Camera()
                camera.fit(minimum: body.scene.properties.minimum, maximum: body.scene.properties.maximum)
                camera.angles = Camera.Orientation.top.angles
                let projection = try XCTUnwrap(BlueprintProjection(camera: camera, split: 0.05,
                                                                    size: CGSize(width: 900, height: 600), displayScale: 2))
                let label = try XCTUnwrap(callout?.label(in: projection, bodies: [body], unit: .mm))
                XCTAssertTrue(label.lines.contains("4× Ø5.2 mm · Through All"))
                let edge = try XCTUnwrap(projection.pick(at: label.point, kind: .edge, in: [body], radius: 0.05))
                XCTAssertEqual(edge.version, result)
                let rim = try XCTUnwrap(body.scene.mesh.circularEdges.first { $0.key == edge.meshOrdinal })
                XCTAssertEqual(rim.radius, 5, accuracy: 1e-7)
            } else {
                // The pad ends at X 9 and clips a circular segment from each left seat. Their shafts start at X 9.4.
                let seatSegment = 25 * acos(3.0 / 5) - 12
                XCTAssertEqual(body.scene.properties.volume, plate.scene.properties.volume + 2_200 + 6 * seatSegment, accuracy: 1e-6)
                XCTAssertTrue(drawing.holes.contains { $0.id == hole.id && $0.issue != nil })
                XCTAssertFalse(page.contains("4× Ø5.2 mm"))
                XCTAssertNil(drawing.resolve(dimension).value)
                XCTAssertFalse(pdf.issues.isEmpty)
                XCTAssertNil(callout)
            }
        }

        XCTAssertEqual(history.current.active, [pad.id: result])
        try await check(history.current, seatsIntact: true)
        try await setParameters(namedParameters(padX: -4), in: history, checkDownstream: true)
        try await check(history.current, seatsIntact: false)
        history.undo()
        try await check(history.current, seatsIntact: true)
        history.redo()
        try await check(history.current, seatsIntact: false)
        history.undo()

        try await editFeature(union.id, in: history, checkDownstream: true) {
            $0.parameters = .boolean(.union, keepTool: true)
            $0.inputs = [.target(movedPad), .tool(insert.version), .tool(plate.version)]
        }
        XCTAssertEqual(history.current.active, [pad.id: result, plate.id: plate.version, insert.id: insert.version])
        let kept = try XCTUnwrap(history.current.versions[plate.version])
        let independentNotes = try await ShopDrawingHoles.resolve(for: kept, in: history.current, using: service)
        XCTAssertEqual(independentNotes.map(\.id), [hole.id])
        XCTAssertNil(independentNotes.first?.issue)
        let independentCenters = try XCTUnwrap(independentNotes.first?.centers).map(\.id)
        XCTAssertEqual(independentCenters.map(\.position), centerIDs.map(\.position))
        XCTAssertTrue(independentCenters.allSatisfy { $0.copies.isEmpty })
        try await check(history.current, seatsIntact: true)

        let reopened = try await roundTrip(history, named: "Joined Counterbored Plate.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [layout])
        XCTAssertEqual(reopened.active, history.current.active)
        try await check(reopened, seatsIntact: true)

        let repeated = try await add(.boolean(.union, keepTool: true), inputs: [.target(result), .tool(plate.version)],
                                      name: "Rejoin the Same Plate", to: history)
        let repeatedBody = try bodyFor(repeated.id, in: history)
        let repeatedDrawing = try await ShopDrawingSheet.prepare(for: repeatedBody, named: "Joined Counterbored Plate",
                                                                  sectionFraction: 0.5, sectionAxis: .y,
                                                                  in: history.current, geometry: service)
        XCTAssertEqual(repeatedDrawing.holes.count, 1)
        XCTAssertEqual(repeatedDrawing.centers(for: .top).map(\.id), centerIDs)
        XCTAssertEqual(try XCTUnwrap(repeatedDrawing.resolve(dimension).value), 22, accuracy: 1e-7)
        XCTAssertTrue(try ShopDrawingPDF.render(repeatedDrawing, dimensions: [dimension], centerMarks: true).issues.isEmpty)
    }

    @MainActor func testShopDrawingThreadCalloutSurvivesPlacementAndDisjointCutButRejectsTrim() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try Feature.sketch(.circle(center: .zero, radius: 5, positioned: true))
        try await append([profile, Feature.extrude(profile.id, distance: 8)], to: history)
        let shaft = try firstBody(in: history), mesh = shaft.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(shaft.scene.solid, wall: wall))
        let start = try XCTUnwrap(mesh.circularEdges.first {
            rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7
        })
        let rim = try XCTUnwrap(mesh.edgeReferences[start.key])
        let thread = try await add(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 6)),
                                   inputs: [.target(shaft.version), .face(shaft.version, wall), .edge(shaft.version, rim)],
                                   name: "Shaft Thread", to: history)
        let authored = history.current
        let threaded = try firstBody(in: history)
        let (moved, _) = try await addBody(.transform(.init(rotation: SIMD3(0, 0, .pi / 4), translation: SIMD3(30, -5, 3))),
                                           inputs: [.target(threaded.version)], to: history)

        func drawing(for body: EvaluatedBody) async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: body, named: "Threaded Shaft", sectionFraction: 0.5,
                                               in: history.current, geometry: service)
        }
        func checkThread(on sheet: ShopDrawingSheet, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertEqual(sheet.threads.map(\.id), [thread.id], file: file, line: line)
            let note = try XCTUnwrap(sheet.threads.first, file: file, line: line)
            XCTAssertNil(note.issue, file: file, line: line)
            let entry = try XCTUnwrap(note.entry, file: file, line: line)
            assertDistance(entry.center, SIMD3(30, -5, 11), accuracy: 1e-7, file: file, line: line)
            assertDistance(entry.outward, SIMD3(0, 0, 1), accuracy: 1e-7, file: file, line: line)
            XCTAssertTrue(note.lines.joined(separator: " ").contains("M10 × 1.5"), file: file, line: line)
            XCTAssertTrue(sheet.usesFacetedVisibility, file: file, line: line)
            for view in ShopDrawingSheet.View.orthographic {
                let points = try XCTUnwrap(sheet.outlines[view], file: file, line: line).flatMap { $0 }
                let half = view.extents(of: sheet.size) / 2
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).min(), file: file, line: line), -half.x, accuracy: 0.015, file: file, line: line)
                XCTAssertEqual(try XCTUnwrap(points.map(\.x).max(), file: file, line: line), half.x, accuracy: 0.015, file: file, line: line)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).min(), file: file, line: line), -half.y, accuracy: 0.015, file: file, line: line)
                XCTAssertEqual(try XCTUnwrap(points.map(\.y).max(), file: file, line: line), half.y, accuracy: 0.015, file: file, line: line)
            }
            let pdf = try ShopDrawingPDF.render(sheet)
            XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"), file: file, line: line)
        }

        try checkThread(on: await drawing(for: moved))
        let relief = try await add(Feature.sketch(.circle(center: Point2(30, -5), radius: 1, positioned: true), offset: 3), to: history)
        let pocket = Feature.extrude(relief.id, distance: 1, mode: .cut, extraInputs: [.target(moved.version)])
        try await append(pocket, to: history)
        let relieved = try firstBody(in: history)
        XCTAssertEqual(history.current.states[pocket.id], .valid)
        XCTAssertEqual(relieved.id, shaft.id)
        XCTAssertEqual(moved.scene.properties.volume - relieved.scene.properties.volume, .pi, accuracy: 1e-4)
        try checkThread(on: await drawing(for: relieved))

        let trimProfile = try await add(Feature.rectSketch(Point2(24, -11), Point2(36, 1), offset: 4.5), to: history)
        let trim = Feature.extrude(trimProfile.id, distance: 8, mode: .cut, extraInputs: [.target(relieved.version)])
        try await append(trim, to: history)
        let trimmed = try firstBody(in: history)
        XCTAssertEqual(history.current.states[trim.id], .valid)
        XCTAssertEqual(trimmed.id, shaft.id)
        XCTAssertEqual(trimmed.scene.properties.maximum.z, 4.5, accuracy: 1e-7)
        let changed = try await drawing(for: trimmed)
        XCTAssertEqual(changed.threads.map(\.id), [thread.id])
        XCTAssertNotNil(changed.threads.first?.issue)
        XCTAssertEqual(changed.threads.first?.lines, [])
        let blockedPDF = try ShopDrawingPDF.render(changed)
        XCTAssertTrue(blockedPDF.issues.contains { $0.contains("Shaft Thread") })
        let blockedText = try XCTUnwrap(PDFDocument(data: blockedPDF.data)?.page(at: 0)?.string)
        XCTAssertFalse(blockedText.contains("M10 × 1.5"))
        XCTAssertFalse(blockedText.contains("Threaded length 6 mm"))

        history.open(authored)
        let suppression = try await prepareFeatureEdit(thread.id, in: history, deletingOrSuppressing: thread.id) { $0.enabled = false }
        try history.commit(suppression)
        let suppressed = try await drawing(for: firstBody(in: history))
        XCTAssertTrue(suppressed.threads.isEmpty)
        XCTAssertTrue(try ShopDrawingPDF.render(suppressed).issues.isEmpty)

        history.open(authored)
        let layout = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 18, rowSpacing: 0)
        let pattern = try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(layout))),
                                    inputs: [.target(threaded.version)], to: history)
        let copy = try XCTUnwrap(history.current.bodies.first { $0.version.featureId == pattern.id })
        let copySheet = try await drawing(for: copy)
        XCTAssertTrue(copySheet.usesFacetedVisibility)
        XCTAssertEqual(copySheet.threads.map(\.id), [thread.id])
        let copyNote = try XCTUnwrap(copySheet.threads.first)
        XCTAssertNil(copyNote.issue)
        XCTAssertEqual(copyNote.lines.first, "M10 × 1.5 · External · Right-hand")
        assertDistance(try XCTUnwrap(copyNote.entry?.center), SIMD3(18, 0, 8), accuracy: 1e-7)
        XCTAssertEqual(copySheet.origin.x, 18, accuracy: 1e-7)
        XCTAssertTrue(try ShopDrawingPDF.render(copySheet).issues.isEmpty)
    }

    @MainActor func testShopDrawingVerifiesThreadOnConsumedUnionToolAndWithholdsAFilledGroove() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try await add(Feature.sketch(.circle(center: .zero, radius: 5, positioned: true)), to: history)
        let (shaft, _) = try await addBody(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)],
                                           name: "Threaded Shaft", to: history)
        let mesh = shaft.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(shaft.scene.solid, wall: wall))
        let top = try XCTUnwrap(mesh.circularEdges.first {
            rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7
        })
        let rim = try XCTUnwrap(mesh.edgeReferences[top.key])
        let (threaded, thread) = try await addBody(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 6)),
                                                   inputs: [.target(shaft.version), .face(shaft.version, wall), .edge(shaft.version, rim)],
                                                   name: "Shaft Thread", to: history)

        func padHeight(_ millimeters: Int) throws -> DocumentParameter {
            try .init(name: "mount_height", kind: .length, formula: .init("\(millimeters) mm", unit: .mm))
        }
        try await setParameters([padHeight(3)], in: history)
        let padProfile = try await add(Feature.rectSketch(Point2(-7, -7), Point2(7, 7), offset: -2), to: history)
        let padExtrude = try await add(.extrude(.init(distance: 3)), inputs: [.profile(padProfile.id)], name: "Thread Mount",
                                       expressions: [.init(field: .amount, formula: .init("mount_height", unit: .mm))], to: history)
        let pad = try bodyFor(padExtrude.id, in: history)
        let beforeUnion = history.current
        let union = try await add(.boolean(.union), inputs: [.target(pad.version), .tool(threaded.version)],
                                  name: "Join Shaft to Mount", to: history)
        let result = BodyVersion(pad.id, union.id)
        let layout = try ShopDrawingSettings(bodyID: pad.id, sectionAxis: .x)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        let start = SIMD3<Double>(0, 0, 8)
        let designation = "M10 × 1.5 · External · Right-hand"
        let length = "Threaded length 6 mm"
        let coordinates = "Start X 0 mm · Y 0 mm · Z 8 mm"
        func verifyNote(_ note: ShopDrawingThread) throws {
            XCTAssertNil(note.issue)
            XCTAssertEqual(note.lines, [designation, length, coordinates])
            let entry = try XCTUnwrap(note.entry)
            assertDistance(entry.center, start, accuracy: 1e-7)
            assertDistance(entry.outward, SIMD3(0, 0, 1), accuracy: 1e-7)
            XCTAssertEqual(entry.radius, 5, accuracy: 1e-7)
        }
        func check(_ part: PartEvaluation, intact: Bool) async throws -> Double {
            XCTAssertEqual(part.active, [pad.id: result])
            XCTAssertEqual(part.package.manifest.shopDrawings, [layout])
            XCTAssertEqual(part.states[union.id], .valid)
            let currentPad = try XCTUnwrap(part.versions[pad.version])
            XCTAssertEqual(currentPad.scene.properties.minimum.z, -2, accuracy: 1e-7)
            XCTAssertEqual(currentPad.scene.properties.maximum.z, intact ? 1 : 4, accuracy: 1e-7)
            let body = try XCTUnwrap(part.versions[result])
            // The fused body's bounds may include OCCT's trim tolerance at the shaft cap.
            XCTAssertEqual(body.scene.properties.maximum.z, start.z, accuracy: 1e-6)
            let resultMesh = body.scene.mesh
            XCTAssertTrue(resultMesh.circularEdges.contains {
                simd_distance(resultMesh.worldPoint($0.center), start) < 1e-7 && abs($0.radius - 5) < 1e-7
            }, "The shaft's upper rim stays exposed when the pad fills the lower grooves.")

            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Thread Mount",
                                                           sectionFraction: 0.5, sectionAxis: layout.sectionAxis,
                                                           in: part, geometry: service)
            XCTAssertEqual(sheet.source.bodyID, pad.id)
            XCTAssertEqual(sheet.threads.map(\.id), [thread.id])
            let note = try XCTUnwrap(sheet.threads.first)
            let pdf = try ShopDrawingPDF.render(sheet)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            if intact {
                try verifyNote(note)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                for line in [designation, length, coordinates] { XCTAssertTrue(page.contains(line), line) }
            } else {
                XCTAssertNotNil(note.issue)
                XCTAssertTrue(note.lines.isEmpty)
                XCTAssertNil(note.entry)
                XCTAssertNil(sheet.visibleThreadEntries[.top]?[0])
                XCTAssertTrue(pdf.issues.contains { $0.contains("Shaft Thread") })
                for line in ["M10 × 1.5", length, coordinates] { XCTAssertFalse(page.contains(line), line) }
            }
            return body.scene.properties.volume
        }

        let intactVolume = try await check(history.current, intact: true)
        try await setParameters([padHeight(6)], in: history, checkDownstream: true)
        let damagedVolume = try await check(history.current, intact: false)
        // The increase exceeds the material added outside a plain Ø10 shaft over three millimeters.
        XCTAssertGreaterThan(damagedVolume - intactVolume, 3 * (14 * 14 - .pi * 25) + 1e-6)
        history.undo()
        _ = try await check(history.current, intact: true)
        history.redo()
        _ = try await check(history.current, intact: false)
        let reopened = try await roundTrip(history, named: "Mount with Filled Thread.maccad")
        _ = try await check(reopened, intact: false)
        history.undo()
        let restored = try await roundTrip(history, named: "Mount with Verified Thread.maccad")
        _ = try await check(restored, intact: true)

        history.open(beforeUnion)
        let (threadTarget, reversedUnion) = try await addBody(.boolean(.union), inputs: [.target(threaded.version), .tool(pad.version)],
                                                              name: "Join Mount to Shaft", to: history)
        XCTAssertEqual(threadTarget.version, BodyVersion(shaft.id, reversedUnion.id))
        let targetNotes = try await ShopDrawingThread.resolve(for: threadTarget, in: history.current, using: service)
        XCTAssertEqual(targetNotes.map(\.id), [thread.id])
        try verifyNote(XCTUnwrap(targetNotes.first))
    }

    @MainActor func testShopDrawingClassifiesThreadFromIntersectTool() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let outline = try await add(Feature.sketch(.circle(center: .zero, radius: 5, positioned: true)), to: history)
        let (shaft, _) = try await addBody(.extrude(.init(distance: 8)), inputs: [.profile(outline.id)],
                                          name: "Shaft Stock", to: history)
        let mesh = shaft.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(shaft.scene.solid, wall: wall))
        let top = try XCTUnwrap(mesh.circularEdges.first {
            rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7
        })
        let rim = try XCTUnwrap(mesh.edgeReferences[top.key])
        let (threaded, thread) = try await addBody(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 6)),
                                                   inputs: [.target(shaft.version), .face(shaft.version, wall), .edge(shaft.version, rim)],
                                                   name: "Shaft Thread", to: history)
        func offset(_ value: Int) throws -> DocumentParameter {
            try .init(name: "blank_shift", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([offset(3)], in: history)
        let blankOutline = try await add(Feature.rectSketch(Point2(-7, -7), Point2(7, 7), offset: -2), to: history)
        let blankSolid = try await add(Feature.extrude(blankOutline.id, distance: 12, name: "Drawing Blank"), to: history)
        let blank = try bodyFor(blankSolid.id, in: history)
        let move = try await add(.transform(.init(translation: SIMD3(0, 0, 3))), inputs: [.target(blank.version)],
                                 name: "Position Blank", expressions: [
                                    .init(field: .translation(2), formula: .init("blank_shift", unit: .mm))
                                 ], to: history)
        let beforeBoolean = history.current
        let positioned = BodyVersion(blank.id, move.id)
        let common = try await add(.boolean(.intersect), inputs: [.target(positioned), .tool(threaded.version)],
                                   name: "Trim Shaft to Blank", to: history)
        let result = BodyVersion(blank.id, common.id)
        let layout = try ShopDrawingSettings(bodyID: blank.id, sectionAxis: .x)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        enum ThreadResult { case intact, clipped, discarded }
        func check(_ part: PartEvaluation, limits: ClosedRange<Double>, expected: ThreadResult) async throws {
            XCTAssertEqual(part.active, [blank.id: result])
            XCTAssertEqual(part.states[common.id], .valid)
            XCTAssertEqual(part.package.manifest.shopDrawings, [layout])
            let body = try XCTUnwrap(part.versions[result])
            XCTAssertEqual(body.scene.properties.minimum.z, limits.lowerBound, accuracy: 1e-6)
            XCTAssertEqual(body.scene.properties.maximum.z, limits.upperBound, accuracy: 1e-6)
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Shaft from Intersect",
                                                           sectionFraction: 0.5, sectionAxis: .x, in: part, geometry: service)
            XCTAssertEqual(sheet.source.bodyID, blank.id)
            let pdf = try ShopDrawingPDF.render(sheet)
            let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            let designation = "M10 × 1.5 · External · Right-hand"
            if expected == .discarded {
                XCTAssertTrue(sheet.threads.isEmpty)
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                XCTAssertFalse(page.contains("M10 × 1.5"))
                XCTAssertEqual(body.scene.properties.volume, 25 * .pi, accuracy: 1e-6)
                return
            }
            XCTAssertEqual(sheet.threads.map(\.id), [thread.id])
            let note = try XCTUnwrap(sheet.threads.first)
            let toolName = BodyDisplayNames(part.package.manifest.bodies).label(for: shaft.id)
            XCTAssertEqual(note.title, "Shaft Thread · Tool \(toolName)")
            XCTAssertTrue(sheet.usesFacetedVisibility)
            let start = SIMD3<Double>(0, 0, 8)
            let resultMesh = body.scene.mesh
            XCTAssertTrue(resultMesh.circularEdges.contains {
                simd_distance(resultMesh.worldPoint($0.center), start) < 1e-7 && abs($0.radius - 5) < 1e-7
            })
            if expected == .intact {
                XCTAssertNil(note.issue)
                XCTAssertEqual(note.lines, [designation, "Threaded length 6 mm", "Start X 0 mm · Y 0 mm · Z 8 mm"])
                assertDistance(try XCTUnwrap(note.entry?.center), start, accuracy: 1e-7)
                XCTAssertNotNil(sheet.visibleThreadEntries[.top]?[0])
                XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
                XCTAssertTrue(page.contains(designation))
            } else {
                XCTAssertNotNil(note.issue)
                XCTAssertTrue(note.lines.isEmpty)
                XCTAssertNil(note.entry)
                XCTAssertNil(sheet.visibleThreadEntries[.top]?[0])
                XCTAssertTrue(pdf.issues.contains { $0.contains("Shaft Thread") })
                XCTAssertFalse(page.contains("M10 × 1.5"))
            }
        }

        try await check(history.current, limits: 1...8, expected: .intact)
        try await setParameters([offset(6)], in: history, checkDownstream: true)
        try await check(history.current, limits: 4...8, expected: .clipped)
        try await setParameters([offset(-9)], in: history, checkDownstream: true)
        try await check(history.current, limits: 0...1, expected: .discarded)
        history.undo()
        try await check(history.current, limits: 4...8, expected: .clipped)
        history.redo()
        let reopened = try await roundTrip(history, named: "Intersected Thread Stem.maccad")
        try await check(reopened, limits: 0...1, expected: .discarded)

        func checkRepeatedTool(after operation: BooleanOperation) async throws {
            history.open(beforeBoolean)
            let first = try await add(.boolean(operation, keepTool: true), inputs: [.target(positioned), .tool(threaded.version)],
                                      to: history)
            let (body, _) = try await addBody(.boolean(.intersect),
                                                inputs: [.target(BodyVersion(blank.id, first.id)), .tool(threaded.version)], to: history)
            XCTAssertEqual(body.id, blank.id)
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: "Repeated Thread Tool",
                                                           sectionFraction: 0.5, sectionAxis: .x, in: history.current, geometry: service)
            XCTAssertEqual(sheet.threads.map(\.id), [thread.id])
            let note = try XCTUnwrap(sheet.threads.first)
            XCTAssertNil(note.issue, operation.rawValue)
            XCTAssertEqual(note.lines.first, "M10 × 1.5 · External · Right-hand", operation.rawValue)
            XCTAssertTrue(try ShopDrawingPDF.render(sheet).issues.isEmpty, operation.rawValue)
        }
        try await checkRepeatedTool(after: .intersect)
        try await checkRepeatedTool(after: .union)
    }

    @MainActor func testShopDrawingVerifiesJoinedThreadCopiesAndTheirHandedness() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var outline = try SketchDraft.rectangle(.zero, Point2(20, 16))
        try outline.positionedCircle(center: Point2(10, 8), radius: 4.25)
        let profile = try await add(Feature.sketch(outline), to: history)
        let (tile, _) = try await addBody(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)], to: history)
        let mesh = tile.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(tile.scene.solid, wall: wall))
        let top = try XCTUnwrap(mesh.circularEdges.first { rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7 })
        let rim = try XCTUnwrap(mesh.edgeReferences[top.key])
        let (threaded, thread) = try await addBody(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 4.5)),
                                                    inputs: [.target(tile.version), .face(tile.version, wall), .edge(tile.version, rim)],
                                                    name: "Insert Thread", to: history)
        let (reflected, _) = try await addBody(.bodyMirror(.init(offset: 0, result: .joinSource)),
                                              inputs: [.target(threaded.version), .datum(.yz)], name: "Mirror Tiles", to: history)
        func pitch(_ value: Int) throws -> DocumentParameter {
            try .init(name: "tile_pitch", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([pitch(40)], in: history)
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 40, rowSpacing: 0)
        let settings = try BodyPatternParameters(plane: .xy, pattern: .rectangular(grid), result: .joinSource)
        let (joined, _) = try await addBody(.bodyPattern(settings), inputs: [.target(reflected.version)], name: "Join Thread Tiles",
                                            expressions: [.init(field: .columnSpacing, formula: .init("tile_pitch", unit: .mm))], to: history)
        let layout = try ShopDrawingSettings(bodyID: joined.id, sectionAxis: .x)
        XCTAssertTrue(try history.saveShopDrawing(layout))
        func drawing(in part: PartEvaluation) async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: part), named: "Joined Thread Tiles", sectionFraction: 0.5,
                                               sectionAxis: .x, in: part, geometry: service)
        }
        func verify(_ part: PartEvaluation, pitch: Double, scale: Double = 1) async throws {
            let sheet = try await drawing(in: part)
            let centers = [10.0, -10, pitch + 10, pitch - 10]
            XCTAssertEqual(sheet.threads.map(\.id), Array(repeating: thread.id, count: 4))
            XCTAssertTrue(sheet.usesFacetedVisibility)
            for (index, pair) in zip(sheet.threads, centers).enumerated() {
                let (note, x) = pair
                XCTAssertNil(note.issue, note.title)
                let rightHanded = index.isMultiple(of: 2)
                let hand = rightHanded ? "Right-hand" : "Left-hand"
                let diameter = Dimensions.format(10 * scale, unit: .mm)
                let spacing = Dimensions.format(1.5 * scale, unit: .mm)
                XCTAssertEqual(note.lines.first, "M\(diameter) × \(spacing) · Internal · \(hand)")
                XCTAssertEqual(note.lines.dropFirst().first, "Threaded length \(Dimensions.format(4.5 * scale, unit: .mm)) mm")
                let center = SIMD3(x, 8, 8) * scale
                let entry = try XCTUnwrap(note.entry)
                assertDistance(entry.center, center, accuracy: 1e-7)
                assertDistance(entry.outward, SIMD3(0, 0, 1), accuracy: 1e-7)
                XCTAssertEqual(entry.radius, 4.25 * scale, accuracy: 1e-7)
                let anchor = try XCTUnwrap(sheet.visibleThreadEntries[.top]?[index], note.title)
                XCTAssertEqual(anchor.z, center.z, accuracy: 1e-7)
                XCTAssertEqual(simd_distance(anchor, center), entry.radius, accuracy: 1e-6)
            }
            let pdf = try ShopDrawingPDF.render(sheet)
            XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
            let document = try XCTUnwrap(PDFDocument(data: pdf.data))
            XCTAssertEqual(document.pageCount, 1)
            let text = try XCTUnwrap(document.page(at: 0)?.string)
            XCTAssertTrue(text.contains("Right-hand"))
            XCTAssertTrue(text.contains("Left-hand"))
        }
        try await verify(history.current, pitch: 40)
        try await setParameters([pitch(38)], in: history, checkDownstream: true)
        let replayed = try await roundTrip(history, named: "Joined Thread Drawing.maccad")
        XCTAssertEqual(replayed.package.manifest.shopDrawings, [layout])
        try await verify(replayed, pitch: 38)

        let beforeScale = history.current
        try await add(.bodyScale(.init(factor: 1.2, pivot: .custom(.zero))), inputs: [.target(joined.version)], to: history)
        try await verify(history.current, pitch: 38, scale: 1.2)
        history.open(beforeScale)

        let trim = try await add(Feature.rectSketch(Point2(40, -2), Point2(62, 18), offset: 7.5), to: history)
        try await add(.extrude(.init(distance: 2, mode: .cut)), inputs: [.profile(trim.id), .target(joined.version)],
                      name: "Trim One Thread Start", to: history)
        let changed = try await drawing(in: history.current)
        XCTAssertEqual(changed.threads.map { $0.issue != nil }, [false, false, true, false])
        let rejected = try XCTUnwrap(changed.threads.dropFirst(2).first)
        XCTAssertEqual(rejected.title, "Insert Thread · Row 1, column 2")
        XCTAssertEqual(rejected.lines, [])
        XCTAssertNil(changed.visibleThreadEntries[.top]?[2])
        let withheld = try ShopDrawingPDF.render(changed)
        XCTAssertTrue(withheld.issues.contains { $0.contains("Insert Thread · Row 1, column 2") })
    }

    @MainActor func testShopDrawingAssignsThreadsToRetainedSplitSidesAndRejectsAnIntersectingSplit() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var outline = try SketchDraft.rectangle(.zero, Point2(20, 16))
        try outline.positionedCircle(center: Point2(10, 8), radius: 4.25)
        let profile = try await add(Feature.sketch(outline), to: history)
        let (tile, _) = try await addBody(.extrude(.init(distance: 8)), inputs: [.profile(profile.id)], to: history)
        let mesh = tile.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(tile.scene.solid, wall: wall))
        let top = try XCTUnwrap(mesh.circularEdges.first { rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7 })
        let rim = try XCTUnwrap(mesh.edgeReferences[top.key])
        let (threaded, thread) = try await addBody(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 4.5)),
                                                    inputs: [.target(tile.version), .face(tile.version, wall), .edge(tile.version, rim)],
                                                    name: "Insert Thread", to: history)
        let (joined, _) = try await addBody(.bodyMirror(.init(offset: 0, result: .joinSource)),
                                            inputs: [.target(threaded.version), .datum(.yz)], name: "Mirror Thread Tiles", to: history)
        func offset(_ value: Int) throws -> DocumentParameter {
            try .init(name: "parting_line", kind: .length, formula: .init("\(value) mm", unit: .mm))
        }
        try await setParameters([offset(0)], in: history)
        let split = try await add(.bodySplit(.init(offset: 0)), inputs: [.target(joined.version), .datum(.yz)],
                                  name: "Split Thread Tiles", expressions: [.init(field: .amount, formula: .init("parting_line", unit: .mm))],
                                  to: history)
        let negative = joined.id
        let positive = try XCTUnwrap(history.current.bodies.first { $0.id != negative }).id
        let names: [CADID: String] = [negative: "Negative Half", positive: "Positive Half"]
        try await edit(history) { package in
            for index in package.manifest.bodies.indices {
                if let name = names[package.manifest.bodies[index].id] { package.manifest.bodies[index].name = name }
            }
        }
        for id in [negative, positive] {
            XCTAssertTrue(try history.saveShopDrawing(ShopDrawingSettings(bodyID: id, sectionFraction: 0.2)))
        }

        func drawing(for id: CADID, in part: PartEvaluation) async throws -> ShopDrawingSheet {
            let body = try XCTUnwrap(part.bodies.first { $0.id == id })
            return try await ShopDrawingSheet.prepare(for: body, named: names[id] ?? "Half", sectionFraction: 0.2,
                                                       in: part, geometry: service)
        }
        func verify(_ id: CADID, in part: PartEvaluation, x: Double) async throws {
            let paper = try await drawing(for: id, in: part)
            XCTAssertEqual(paper.threads.map(\.id), [thread.id])
            let note = try XCTUnwrap(paper.threads.first)
            XCTAssertNil(note.issue)
            let hand = x < 0 ? "Left-hand" : "Right-hand"
            let otherHand = x < 0 ? "Right-hand" : "Left-hand"
            XCTAssertEqual(note.lines.first, "M10 × 1.5 · Internal · \(hand)")
            let entry = try XCTUnwrap(note.entry)
            assertDistance(entry.center, SIMD3(x, 8, 8), accuracy: 1e-7)
            let start = try XCTUnwrap(paper.visibleThreadEntries[.top]?[0])
            XCTAssertEqual(simd_distance(start, entry.center), entry.radius, accuracy: 1e-6)
            let pdf = try ShopDrawingPDF.render(paper)
            XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
            let text = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            XCTAssertTrue(text.contains(hand))
            XCTAssertFalse(text.contains(otherHand))
        }
        try await verify(negative, in: history.current, x: -10)
        try await verify(positive, in: history.current, x: 10)

        try await setParameters([offset(12)], in: history, checkDownstream: true)
        XCTAssertEqual(history.current.states[split.id], .valid)
        for id in [negative, positive] {
            let paper = try await drawing(for: id, in: history.current)
            XCTAssertEqual(paper.threads.count, id == negative ? 2 : 1)
            let partial = try XCTUnwrap(paper.threads.first { $0.issue != nil })
            XCTAssertEqual(partial.title, "Insert Thread")
            XCTAssertEqual(partial.issue, "Split Thread Tiles crosses the threaded region.")
            XCTAssertTrue(partial.lines.isEmpty)
            XCTAssertNil(partial.entry)
            let verified = paper.threads.filter { $0.issue == nil }
            XCTAssertEqual(verified.count, id == negative ? 1 : 0)
            XCTAssertTrue(try ShopDrawingPDF.render(paper).issues.contains { $0.contains("Split Thread Tiles crosses the threaded region.") })
        }
        history.undo()
        try await verify(positive, in: history.current, x: 10)
        history.redo()
        let redone = try await drawing(for: positive, in: history.current)
        XCTAssertNotNil(redone.threads.first?.issue)
        history.undo()
        let reopened = try await roundTrip(history, named: "Split Thread Drawing.maccad")
        XCTAssertEqual(Set(reopened.package.manifest.shopDrawings.map(\.bodyID)), [negative, positive])
        try await verify(negative, in: reopened, x: -10)
        try await verify(positive, in: reopened, x: 10)

        for (result, kept, x) in [(BodySplitParameters.Result.keepPositive, positive, 10.0), (.keepNegative, negative, -10)] {
            try await editFeature(split.id, in: history, checkDownstream: true) {
                $0.parameters = .bodySplit(try .init(offset: 0, result: result))
            }
            XCTAssertEqual(history.current.bodies.map(\.id), [kept])
            try await verify(kept, in: history.current, x: x)
        }

        try await edit(history, editing: split.id, checkDownstream: true) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == split.id })
            package.manifest.features[index].parameters = .bodySplit(try .init(offset: 2))
            package.manifest.features[index].inputs = [.target(joined.version), .datum(.xy)]
            package.manifest.setParameters(try [offset(2)])
        }
        let lower = try await drawing(for: negative, in: history.current)
        let upper = try await drawing(for: positive, in: history.current)
        XCTAssertTrue(lower.threads.isEmpty)
        XCTAssertTrue(try ShopDrawingPDF.render(lower).issues.isEmpty)
        XCTAssertEqual(upper.threads.compactMap { $0.entry?.center.x }, [10, -10])
        XCTAssertTrue(upper.threads.allSatisfy { $0.issue == nil })

        let positiveVersion = BodyVersion(positive, split.id)
        let move = try await add(.transform(.init(translation: SIMD3(25, 0, 0))),
                                 inputs: [.target(positiveVersion)], to: history)
        let beforeMove = try XCTUnwrap(history.current.historyPrefix(before: move.id))
        let placement = try XCTUnwrap(beforeMove.splitSide(positiveVersion))
        XCTAssertEqual(placement.source, joined.version)
        assertDistance(placement.origin, SIMD3(0, 0, 2), accuracy: 1e-7)
        assertDistance(placement.inward, SIMD3(0, 0, 1), accuracy: 1e-7)
        XCTAssertNil(history.current.historyPrefix(before: split.id)?.splitSide(positiveVersion))
        let moved = try await drawing(for: positive, in: history.current)
        XCTAssertEqual(moved.threads.compactMap { $0.entry?.center.x }, [35, 15])
    }

    @MainActor func testShopDrawingInternalThreadKeepsItsMetricDesignationInAnInchDrawing() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        var nutSketch = try SketchDraft.circle(center: .zero, radius: 9, positioned: true)
        nutSketch.entities.append(SketchEntity(.circle(center: .zero, radius: 4.25)))
        let profile = Feature.sketch(nutSketch)
        try await append([profile, Feature.extrude(profile.id, distance: 6)], to: history)
        let nut = try firstBody(in: history), mesh = nut.scene.mesh
        var wallKey: String?
        for ordinal in mesh.cylindricalFaceKeys.sorted() {
            guard let key = mesh.faceReferences[ordinal] else { continue }
            let diameter = try await service.diameter(of: nut.scene.solid, key: key, source: .face)
            if abs(diameter - 8.5) < 1e-7 { wallKey = key; break }
        }
        let wall = try XCTUnwrap(wallKey)
        let rims = Set(try await service.threadRims(nut.scene.solid, wall: wall))
        let entry = try XCTUnwrap(mesh.circularEdges.first {
            rims.contains($0.key) && abs(mesh.worldPoint($0.center).z) < 1e-7
        })
        let rim = try XCTUnwrap(mesh.edgeReferences[entry.key])
        let thread = try await add(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 6)),
                                   inputs: [.target(nut.version), .face(nut.version, wall), .edge(nut.version, rim)],
                                   name: "Nut Thread", to: history)
        try await edit(history) { $0.manifest.displayLengthUnit = .inch }
        let drawing = try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Threaded Nut", sectionFraction: 0.5,
                                                        in: history.current, geometry: service)
        XCTAssertEqual(drawing.threads.map(\.id), [thread.id])
        XCTAssertNil(drawing.threads.first?.issue)
        XCTAssertNil(drawing.visibleThreadEntries[.top]?[0], "The opposite rim must not identify a thread started from below.")
        let output = try ShopDrawingPDF.render(drawing)
        XCTAssertTrue(output.issues.isEmpty, output.issues.joined(separator: "\n"))
        let text = try XCTUnwrap(PDFDocument(data: output.data)?.page(at: 0)?.string)
        for label in ["Thread callouts", "M10 × 1.5", "Internal", "Right-hand", "Threaded length \(Dimensions.format(6, unit: .inch)) in"] {
            XCTAssertTrue(text.contains(label), label)
        }
    }

    func testShopDrawingVisualCenterPickingKeepsProjectionAndRepairsStableReferences() throws {
        let feature = CADID()
        func center(_ column: Int, at world: SIMD3<Double>) -> ShopDrawingCenter {
            ShopDrawingCenter(id: ShopDrawingHoleCenter(featureID: feature, position: .rectangular(row: 1, column: column)),
                              label: "Row 1, Column \(column)", world: world)
        }
        let projection = ShopDrawingCenterProjection(view: .top, bodySize: SIMD3(80, 40, 12),
                                                     origin: SIMD3(50, -20, 30), canvas: CGSize(width: 300, height: 200))
        let left = center(1, at: SIMD3(38, -8, 30)), right = center(3, at: SIMD3(70, -29, 30))
        let omitted = center(2, at: SIMD3(54, -11, 30))
        XCTAssertEqual(projection.point(for: left), CGPoint(x: 111, y: 61))
        XCTAssertEqual(projection.point(SIMD2(-40, -20)), CGPoint(x: 20, y: 165))
        XCTAssertEqual(projection.point(for: right), CGPoint(x: 215, y: 129.25))
        XCTAssertEqual(projection.hit(at: CGPoint(x: 219, y: 129.25), centers: [left, right]), .center(right.id))
        XCTAssertNil(projection.hit(at: projection.point(for: omitted), centers: [left, right]))
        let nearLeft = center(4, at: SIMD3(38.2, -8, 30))
        XCTAssertEqual(projection.hit(at: projection.point(for: left), centers: [left, nearLeft]), .ambiguous)

        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: left.id, second: omitted.id)
        var draft = ShopDrawingDimensionDraft(editing: spacing, available: [left.id, right.id])
        XCTAssertEqual(draft.endpoint, .second)
        XCTAssertFalse(draft.pick(left.id))
        XCTAssertTrue(draft.pick(right.id))
        let repaired = try XCTUnwrap(draft.dimension())
        XCTAssertEqual(repaired.id, spacing.id)
        XCTAssertEqual(repaired.first, left.id)
        XCTAssertEqual(repaired.second, right.id)

        draft = ShopDrawingDimensionDraft(view: .top)
        draft.kind = .centerSpacing
        XCTAssertTrue(draft.pick(left.id))
        XCTAssertEqual(draft.endpoint, .second)
        draft.reconcileAvailableCenters([left.id, right.id, omitted.id])
        XCTAssertEqual(draft.endpoint, .second, "Keep picking the second center when the first remains visible.")
        XCTAssertEqual(draft.first, left.id)
        XCTAssertTrue(draft.pick(right.id))
        XCTAssertEqual(try draft.dimension()?.second, right.id)
        draft.reconcileAvailableCenters([right.id, omitted.id])
        XCTAssertEqual(draft.endpoint, .first, "Repair the first selected center after regeneration hides it.")
        XCTAssertEqual(try draft.dimension()?.first, left.id, "Keep the original reference until it is repaired.")
        XCTAssertTrue(draft.pick(omitted.id))
        XCTAssertEqual(try draft.dimension()?.first, omitted.id)
        XCTAssertEqual(try draft.dimension()?.second, right.id)
    }

    @MainActor func testShopDrawingDimensionsTrackRetainedPatternPositions() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(origin: Point2(-15, 7), thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let grid = try RectangularCutPattern(columns: 3, rows: 1, columnSpacing: 16, rowSpacing: 0)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10), center: Point2(-7, 16),
                                      diameter: 4, depth: .throughAll, pattern: .rectangular(grid),
                                      omittedPositions: [.rectangular(row: 1, column: 2)])
        let holeFeature = Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                  expressions: [FeatureExpression(field: .columnSpacing,
                                                                  formula: try ParameterFormula("drill_pitch", unit: .mm))])
        func parameter(_ pitch: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "drill_pitch", kind: .length, formula: ParameterFormula("\(pitch) mm", unit: .mm))
        }
        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Pattern Dimension Plate",
                                               sectionFraction: 0.5, in: history.current, geometry: service)
        }
        func center(_ column: Int) -> ShopDrawingHoleCenter {
            ShopDrawingHoleCenter(featureID: holeFeature.id, position: .rectangular(row: 1, column: column))
        }
        let first = center(1), omitted = center(2), third = center(3)
        let left = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: third)
        let bottom = try ShopDrawingDimension(view: .top, kind: .fromBottom, first: third)
        let rightTolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.127, lower: 0.127)
        let right = try ShopDrawingDimension(view: .top, kind: .fromRight, first: third, tolerance: rightTolerance)
        let top = try ShopDrawingDimension(view: .top, kind: .fromTop, first: third)
        let spacingTolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.254, lower: 0.127)
        let spacing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: first, second: third,
                                               tolerance: spacingTolerance)
        let missing = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: first, second: omitted)
        let wrongView = try ShopDrawingDimension(view: .front, kind: .fromLeft, first: first)

        var package = history.current.package
        package.manifest.setParameters([try parameter(16)])
        package.manifest.features.append(holeFeature)
        try history.commit(try await history.prepare(package))

        let initial = try await prepare()
        XCTAssertEqual(initial.centers(for: .top).map(\.id), [first, third])
        var editing = ShopDrawingDimensionDraft(view: .top)
        editing.kind = .centerSpacing
        XCTAssertTrue(editing.pick(third))
        XCTAssertTrue(initial.centers(for: .front).isEmpty)
        XCTAssertTrue(initial.centers(for: .right).isEmpty)
        let initialMarks = initial.standaloneCenterMarks(in: .top)
        XCTAssertEqual(initialMarks.map(\.id), [first, third])
        assertDistance(try XCTUnwrap(initialMarks.last?.world), SIMD3(25, 16, 10), accuracy: 1e-7)
        XCTAssertTrue(initial.standaloneCenterMarks(in: .front).isEmpty)
        XCTAssertTrue(initial.standaloneCenterMarks(in: .right).isEmpty)
        XCTAssertTrue(initial.standaloneCenterMarks(in: initial.sectionView).isEmpty)
        XCTAssertEqual(initial.resolve(left).points.map(\.id), [third])
        XCTAssertEqual(try XCTUnwrap(initial.resolve(left).value), 40, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(initial.resolve(bottom).value), 9, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(initial.resolve(right).value), 20, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(initial.resolve(top).value), 31, accuracy: 1e-7)
        assertDistance(try XCTUnwrap(initial.resolve(right).bound), Point2(30, -11), accuracy: 1e-7)
        assertDistance(try XCTUnwrap(initial.resolve(top).bound), Point2(10, 20), accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(initial.resolve(spacing).value), 32, accuracy: 1e-7)
        XCTAssertEqual(initial.dimensionLabel(try XCTUnwrap(initial.resolve(right).value), tolerance: right.tolerance),
                       "20 ±0.127 mm")
        XCTAssertNil(initial.resolve(spacing).bound)
        for dimension in [missing, wrongView] {
            let resolved = initial.resolve(dimension)
            XCTAssertNil(resolved.value)
            XCTAssertTrue(resolved.points.isEmpty)
            XCTAssertNotNil(resolved.issue)
        }

        let layout = try ShopDrawingSettings(bodyID: stock.id, holeDimensionGuides: true, dimensions: [right, top])
        XCTAssertTrue(try history.saveShopDrawing(layout))
        package = history.current.package
        package.manifest.setParameters([try parameter(21)])
        try history.commit(try await history.prepare(package))
        let reopened = try await roundTrip(history)
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [layout])
        history.open(reopened)
        let rebuilt = try await prepare()
        XCTAssertEqual(rebuilt.centers(for: .top).map(\.id), [first, third])
        editing.reconcileAvailableCenters(Set(rebuilt.centers(for: .top).map(\.id)))
        XCTAssertEqual(editing.first, third)
        XCTAssertEqual(editing.endpoint, .second)
        XCTAssertTrue(editing.pick(first))
        let draftDimension = try XCTUnwrap(editing.dimension())
        XCTAssertEqual(rebuilt.resolve(draftDimension).points.map(\.id), [third, first])
        XCTAssertEqual(try XCTUnwrap(rebuilt.resolve(draftDimension).value), 42, accuracy: 1e-7)
        let rebuiltMarks = rebuilt.standaloneCenterMarks(in: .top, excluding: rebuilt.resolve(spacing).points)
        XCTAssertTrue(rebuiltMarks.isEmpty)
        let unlabeled = rebuilt.standaloneCenterMarks(in: .top, excluding: rebuilt.resolve(left).points)
        XCTAssertEqual(unlabeled.map(\.id), [first])
        assertDistance(try XCTUnwrap(rebuilt.standaloneCenterMarks(in: .top).last?.world), SIMD3(35, 16, 10), accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(rebuilt.resolve(left).value), 50, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(rebuilt.resolve(right).value), 10, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(rebuilt.resolve(top).value), 31, accuracy: 1e-7)
        assertDistance(try XCTUnwrap(rebuilt.resolve(right).bound), Point2(30, -11), accuracy: 1e-7)
        assertDistance(try XCTUnwrap(rebuilt.resolve(top).bound), Point2(20, 20), accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(rebuilt.resolve(spacing).value), 42, accuracy: 1e-7)
        let currentPDF = try ShopDrawingPDF.render(rebuilt, dimensions: [spacing], holeDimensionGuides: true)
        XCTAssertTrue(currentPDF.issues.isEmpty)
        let current = try XCTUnwrap(PDFDocument(data: currentPDF.data))
        let currentPage = try XCTUnwrap(current.page(at: 0))
        let currentText = try XCTUnwrap(currentPage.string)
        XCTAssertTrue(currentText.contains("42 +0.254/−0.127 mm"), currentText)
        XCTAssertTrue(current.findString("42 +0.254/−0.127 mm", withOptions: []).contains {
            $0.bounds(for: currentPage).midX < currentPage.bounds(for: .mediaBox).midX
        }, "The guide should show its tolerance when it fits in Top view.\n\(currentText)")
        let missingPDF = try ShopDrawingPDF.render(rebuilt, dimensions: [missing])
        XCTAssertFalse(missingPDF.issues.isEmpty)
        let missingText = try XCTUnwrap(PDFDocument(data: missingPDF.data)?.page(at: 0)?.string)
        XCTAssertFalse(missingText.contains("42 +0.254/−0.127 mm"))

        let markedPDF = try ShopDrawingPDF.render(rebuilt, dimensions: [left], centerMarks: true)
        XCTAssertTrue(markedPDF.issues.isEmpty)
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: markedPDF.data)?.page(at: 0)?.string).contains("P1"))
        let boundPDF = try ShopDrawingPDF.render(rebuilt, dimensions: layout.dimensions)
        XCTAssertTrue(boundPDF.issues.isEmpty, boundPDF.issues.joined(separator: "\n"))
        let boundText = try XCTUnwrap(PDFDocument(data: boundPDF.data)?.page(at: 0)?.string)
        for text in ["P1 from right", "10 ±0.127 mm", "P1 from top", "31 mm"] {
            XCTAssertTrue(boundText.contains(text), boundText)
        }
        func verifyDimensionLabels(in drawing: ShopDrawingPDF, guides: Bool,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
            let pdf = try XCTUnwrap(PDFDocument(data: drawing.data), file: file, line: line)
            XCTAssertEqual(pdf.pageCount, 1, file: file, line: line)
            let page = try XCTUnwrap(pdf.page(at: 0), file: file, line: line)
            let bounds = page.bounds(for: .mediaBox)
            for label in ["D1", "D2"] {
                let positions = pdf.findString(label, withOptions: []).map { $0.bounds(for: page) }
                XCTAssertEqual(positions.filter { $0.midX > bounds.midX }.count, 1,
                               "\(label) should appear in the notes.", file: file, line: line)
                let inTopView = positions.filter { $0.midX < bounds.midX && $0.midY > bounds.midY }
                XCTAssertEqual(inTopView.count, guides ? 1 : 0,
                               "\(label) should appear in Top only when its guide is shown.", file: file, line: line)
                XCTAssertEqual(positions.count, guides ? 2 : 1, file: file, line: line)
            }
        }

        try verifyDimensionLabels(in: boundPDF, guides: false)
        let guidedPDF = try ShopDrawingPDF.render(rebuilt, dimensions: layout.dimensions,
                                                 holeDimensionGuides: layout.holeDimensionGuides)
        XCTAssertTrue(guidedPDF.issues.isEmpty, guidedPDF.issues.joined(separator: "\n"))
        try verifyDimensionLabels(in: guidedPDF, guides: true)

        package = history.current.package
        package.manifest.displayLengthUnit = .inch
        try history.commit(try await history.prepare(package))
        let inchSheet = try await prepare()
        let inchPDF = try ShopDrawingPDF.render(inchSheet, dimensions: [right, spacing])
        let inchText = try XCTUnwrap(PDFDocument(data: inchPDF.data)?.page(at: 0)?.string)
        XCTAssertTrue(inchText.contains("0.393701 ±0.005 in"), inchText)
        XCTAssertTrue(inchText.contains("1.653543 +0.01/−0.005 in"), inchText)
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        history.undo()

        try await editFeature(holeFeature.id, in: history) {
            $0.parameters = .hole(try HoleParameters(frame: hole.frame, center: hole.center, diameter: hole.diameter,
                                                       depth: hole.depth, pattern: hole.pattern,
                                                       omittedPositions: [.rectangular(row: 1, column: 2), .rectangular(row: 1, column: 3)]))
        }
        let afterOmission = try await prepare()
        XCTAssertEqual(afterOmission.standaloneCenterMarks(in: .top).map(\.id), [first])
        editing.reconcileAvailableCenters(Set(afterOmission.centers(for: .top).map(\.id)))
        XCTAssertEqual(editing.endpoint, .first)
        XCTAssertEqual(try editing.dimension(), draftDimension)
        XCTAssertNil(afterOmission.resolve(draftDimension).value)
        XCTAssertTrue(afterOmission.resolve(draftDimension).issue?.contains("first hole center") == true)
        for dimension in layout.dimensions {
            let unresolved = afterOmission.resolve(dimension)
            XCTAssertNil(unresolved.value)
            XCTAssertNil(unresolved.bound)
        }
        let omittedPDF = try ShopDrawingPDF.render(afterOmission, dimensions: layout.dimensions,
                                                  holeDimensionGuides: layout.holeDimensionGuides)
        XCTAssertEqual(omittedPDF.issues.filter { $0.contains("visible entry rim") }.count, 2)
        XCTAssertFalse(try XCTUnwrap(PDFDocument(data: omittedPDF.data)?.page(at: 0)?.string).contains("±0.127"))
        try verifyDimensionLabels(in: omittedPDF, guides: false)

        var repair = ShopDrawingDimensionDraft(editing: right, available: [first])
        XCTAssertTrue(repair.pick(first))
        let repaired = try XCTUnwrap(repair.dimension())
        XCTAssertEqual(repaired.tolerance, rightTolerance)
        var draft = ShopDrawingLayoutDraft(layout: layout)
        draft.dimensions[0] = repaired
        let partialLayout = try draft.settings(for: stock.id)
        let solid = try firstBody(in: history).scene.solid
        XCTAssertTrue(try history.saveShopDrawing(partialLayout))
        XCTAssertTrue(try firstBody(in: history).scene.solid === solid)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        history.redo()
        let partialReopen = try await roundTrip(history, named: "Partly Repaired Drawing.maccad")
        XCTAssertEqual(partialReopen.package.manifest.shopDrawings, [partialLayout])
        XCTAssertEqual(partialLayout.dimensions.map(\.id), [right.id, top.id])
        history.open(partialReopen)
        let repairedSheet = try await prepare()
        XCTAssertEqual(try XCTUnwrap(repairedSheet.resolve(partialLayout.dimensions[0]).value), 52, accuracy: 1e-7)
        XCTAssertNil(repairedSheet.resolve(partialLayout.dimensions[1]).value)
        let partialPDF = try ShopDrawingPDF.render(repairedSheet, dimensions: partialLayout.dimensions)
        XCTAssertEqual(partialPDF.issues.filter { $0.contains("visible entry rim") }.count, 1)
        let partialText = try XCTUnwrap(PDFDocument(data: partialPDF.data)?.page(at: 0)?.string)
        XCTAssertTrue(partialText.contains("52 ±0.127 mm"))
        XCTAssertFalse(partialText.contains("31 mm"))
    }

    @MainActor func testShopDrawingRepairsAViewUsingTheOriginalOrderedCenters() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let pattern = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 16, rowSpacing: 18)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10), center: Point2(12, 9),
                                      diameter: 4, depth: .throughAll, pattern: .rectangular(pattern))
        let (drilled, feature) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                                  to: history)
        let first = ShopDrawingHoleCenter(featureID: feature.id, position: .rectangular(row: 2, column: 2))
        let second = ShopDrawingHoleCenter(featureID: feature.id, position: .rectangular(row: 1, column: 1))
        let tolerance = try ShopDrawingSettings.DimensionTolerance(upper: 0.2, lower: 0.1)
        let top = try ShopDrawingDimension(view: .top, kind: .horizontalSpacing, first: first, second: second,
                                           tolerance: tolerance)
        func sheet(for part: PartEvaluation) async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: part), named: "Rotated Drilling Plate",
                                               sectionFraction: 0.5, in: part, geometry: service)
        }
        let initial = try await sheet(for: history.current)
        XCTAssertEqual(try XCTUnwrap(initial.resolve(top).value), 16, accuracy: 1e-7)
        XCTAssertTrue(initial.repairViews(for: top).isEmpty)
        let originalLayout = try ShopDrawingSettings(bodyID: drilled.id, dimensions: [top])
        XCTAssertTrue(try history.saveShopDrawing(originalLayout))
        let move = RigidTransform(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(0, 0, 60))
        let turn = try await add(.transform(move), inputs: [.target(drilled.version)], to: history)
        let rotated = try await sheet(for: history.current)
        XCTAssertEqual(rotated.repairViews(for: top), [.right])
        XCTAssertNil(rotated.resolve(top).value)
        XCTAssertFalse(try ShopDrawingPDF.render(rotated, dimensions: [top]).issues.isEmpty)

        let incomplete = try await ShopDrawingSheet.prepare(for: firstBody(in: history.current), named: "Rotated Drilling Plate",
                                                            sectionPosition: .coordinate(100), in: history.current, geometry: service)
        XCTAssertNil(incomplete.sectionCoordinate)
        XCTAssertNil(incomplete.sectionMesh)
        XCTAssertEqual(incomplete.evaluatedSectionCoordinate, 100)
        XCTAssertEqual(incomplete.outlines, rotated.outlines)
        XCTAssertEqual(incomplete.centers(for: .right).map(\.id), rotated.centers(for: .right).map(\.id))

        let absent = ShopDrawingHoleCenter(featureID: CADID(), position: .seed)
        let missing = try ShopDrawingDimension(view: .top, kind: .horizontalSpacing, first: first, second: absent)
        XCTAssertTrue(rotated.repairViews(for: missing).isEmpty, "Another view must resolve the exact original pair.")
        var draft = ShopDrawingDimensionDraft(editing: top, available: rotated.centers(for: .top).map(\.id))
        draft.chooseView(.front, available: Set(rotated.centers(for: .front).map(\.id)))
        XCTAssertEqual(draft.first, first)
        XCTAssertEqual(draft.second, second)
        XCTAssertNil(rotated.resolve(try XCTUnwrap(draft.dimension())).value)
        draft.chooseView(.right, available: Set(rotated.centers(for: .right).map(\.id)))
        let repaired = try XCTUnwrap(draft.dimension())
        XCTAssertEqual(repaired.id, top.id)
        XCTAssertEqual(repaired.kind, top.kind)
        XCTAssertEqual(repaired.tolerance, tolerance)
        XCTAssertEqual(rotated.resolve(repaired).points.map(\.id), [first, second])
        XCTAssertEqual(try XCTUnwrap(rotated.resolve(repaired).value), 18, accuracy: 1e-7)
        XCTAssertTrue(try ShopDrawingPDF.render(rotated, dimensions: [repaired]).issues.isEmpty)
        let incompletePDF = try ShopDrawingPDF.render(incomplete, dimensions: [repaired])
        let sectionIssue = try XCTUnwrap(incomplete.sectionPositionIssue)
        XCTAssertEqual(incompletePDF.issues, [sectionIssue])
        let partialText = try XCTUnwrap(PDFDocument(data: incompletePDF.data)?.page(at: 0)?.string)
        XCTAssertTrue(partialText.contains("Section position unavailable"))
        XCTAssertTrue(partialText.contains("Right · P1 to P2 horizontal"))
        XCTAssertTrue(partialText.contains("18 +0.2/−0.1 mm"))
        XCTAssertFalse(partialText.contains("Section plane · Z"))
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [originalLayout])
        let revisedLayout = try ShopDrawingSettings(bodyID: drilled.id, dimensions: [repaired])
        XCTAssertTrue(try history.saveShopDrawing(revisedLayout))
        history.undo()
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [originalLayout])
        history.redo()
        let reopened = try await roundTrip(history, named: "Repaired Right View.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [revisedLayout])
        XCTAssertEqual(try firstBody(in: reopened).version, BodyVersion(drilled.id, turn.id))
        let saved = try await sheet(for: reopened)
        XCTAssertEqual(try XCTUnwrap(saved.resolve(repaired).value), 18, accuracy: 1e-7)
        XCTAssertEqual(reopened.package.manifest.shopDrawings.first?.dimensions.first?.tolerance, tolerance)
    }

    @MainActor func testShopDrawingFarBoundsUseTheSelectedSideViewAxes() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(origin: Point2(-15, 7), thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10), center: Point2(-2, 21),
                                      diameter: 4, depth: .throughAll)
        let (drilled, feature) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                                  to: history)
        let transform = RigidTransform(rotation: SIMD3(0, .pi / 2, 0), translation: SIMD3(23, -60, 18))
        let (turned, _) = try await addBody(.transform(transform), inputs: [.target(drilled.version)], to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: turned, named: "Turned Boring Plate", sectionFraction: 0.5,
                                                       in: history.current, geometry: service)
        let center = ShopDrawingHoleCenter(featureID: feature.id, position: .seed)
        XCTAssertEqual(sheet.centers(for: .right).map(\.id), [center])
        XCTAssertTrue(sheet.centers(for: .top).isEmpty)
        let right = sheet.resolve(try ShopDrawingDimension(view: .right, kind: .fromRight, first: center))
        let top = sheet.resolve(try ShopDrawingDimension(view: .right, kind: .fromTop, first: center))
        XCTAssertEqual(try XCTUnwrap(right.value), 26, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(top.value), 13, accuracy: 1e-7)
        let rightBound = try XCTUnwrap(right.bound), topBound = try XCTUnwrap(top.bound)
        XCTAssertEqual(rightBound.x, 20, accuracy: 1e-7)
        XCTAssertEqual(rightBound.y, 17, accuracy: 1e-7)
        XCTAssertEqual(topBound.x, -6, accuracy: 1e-7)
        XCTAssertEqual(topBound.y, 30, accuracy: 1e-7)
    }

    @MainActor func testDiameterRetainsOnlyCompatiblePreselectionForEachSource() async throws {
        let service = geometry, folder = try temporaryFolder()
        var profile = try SketchDraft.rectangle(.zero, Point2(56, 32))
        profile.entities.append(SketchEntity(.circle(center: Point2(28, 16), radius: 4)))
        let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: 8)
        let solid = try XCTUnwrap(solids.first?.solid)
        let step = folder.appendingPathComponent("Diameter Preselection.step")
        try await service.writeSTEP(solid, to: step)
        let document = try makeDocument(geometry: service, recoveryRoot: folder)
        defer { document.cancelOperations() }
        await document.openSTEP(step).value
        let body = try document.firstBody(), mesh = body.scene.mesh
        let before = document.part.package.manifest, couldUndo = document.canUndo

        func topCap() async throws -> UInt32 {
            for ordinal in mesh.planarFaceKeys.sorted() {
                let plane = try await service.plane(ofFace: "", on: body.scene.solid, meshOrdinal: ordinal)
                if plane.normal.z > 0.999 && abs(plane.origin.z - 8) < 1e-7 { return ordinal }
            }
            return try XCTUnwrap(nil, "Expected a planar top cap on the STEP plate.")
        }
        let cap = SceneDocument.Pick(kind: .face, version: body.version, key: "", meshOrdinal: try await topCap())
        let wall = SceneDocument.Pick(kind: .face, version: body.version, key: "",
                                      meshOrdinal: try XCTUnwrap(mesh.cylindricalFaceKeys.first))
        let straight = SceneDocument.Pick(kind: .edge, version: body.version, key: "",
                                          meshOrdinal: try XCTUnwrap(mesh.edges.first { $0.isStraight && $0.role != .seam }?.key))
        let rim = SceneDocument.Pick(kind: .edge, version: body.version, key: "",
                                     meshOrdinal: try XCTUnwrap(mesh.circularEdges.first {
                                         abs($0.radius - 4) < 1e-7 && abs(mesh.worldPoint($0.center).z - 8) < 1e-7
                                     }?.key))
        func enterDiameter(preselecting picks: [SceneDocument.Pick]) {
            document.finishMeasurement()
            for (index, pick) in picks.enumerated() { document.selectCurrent(pick, additive: index > 0) }
            XCTAssertEqual(document.picks, picks)
            document.measure()
            document.setMeasurementMode(.diameter)
        }
        func expectDiameter() async throws {
            try await waitUntil { document.measurement != .ready && document.measurement != .working }
            guard case .reading(let reading) = document.measurement else {
                return XCTFail("Expected a diameter reading, got \(document.measurement).")
            }
            XCTAssertEqual(reading.mode, .diameter)
            XCTAssertEqual(reading.magnitude, 8, accuracy: 1e-7)
        }

        document.measure()
        document.setMeasurementMode(.diameter)
        document.setDiameterSource(.face)
        enterDiameter(preselecting: [cap])
        XCTAssertEqual(document.diameterSource, .face)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.measurement, .ready)
        enterDiameter(preselecting: [cap, wall])
        XCTAssertEqual(document.picks, [wall])
        try await expectDiameter()
        let cylindricalRows = document.namedSubshapePicks(on: body, kind: .face)
        XCTAssertEqual(cylindricalRows.compactMap(\.meshOrdinal), mesh.cylindricalFaceKeys.sorted())
        XCTAssertTrue(document.isNamedSubshapeSelected(try XCTUnwrap(cylindricalRows.first)))
        document.selectNamedSubshape(cap, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [wall])
        try await expectDiameter()

        document.setDiameterSource(.edge)
        enterDiameter(preselecting: [straight])
        XCTAssertEqual(document.diameterSource, .edge)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.measurement, .ready)
        enterDiameter(preselecting: [straight, rim])
        XCTAssertEqual(document.picks, [rim])
        try await expectDiameter()
        let circularRows = document.namedSubshapePicks(on: body, kind: .edge)
        XCTAssertEqual(circularRows.compactMap(\.meshOrdinal), mesh.edges.filter { $0.isCircular && $0.role != .seam }.map(\.key).sorted())
        XCTAssertTrue(document.isNamedSubshapeSelected(try XCTUnwrap(circularRows.first { $0.meshOrdinal == rim.meshOrdinal })))
        document.selectNamedSubshape(straight, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [rim])
        try await expectDiameter()

        document.setMeasurementMode(.angle)
        let planarRows = document.namedSubshapePicks(on: body, kind: .face)
        XCTAssertEqual(planarRows.compactMap(\.meshOrdinal), mesh.planarFaceKeys.sorted())
        document.selectNamedSubshape(cap, additive: true, generation: document.viewportGeneration)
        document.selectNamedSubshape(wall, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [cap])
        document.setAngleSource(.edges)
        let straightRows = document.namedSubshapePicks(on: body, kind: .edge)
        XCTAssertEqual(straightRows.compactMap(\.meshOrdinal), mesh.edges.filter { $0.isStraight && $0.role != .seam }.map(\.key).sorted())
        document.selectNamedSubshape(straight, additive: true, generation: document.viewportGeneration)
        document.selectNamedSubshape(rim, additive: true, generation: document.viewportGeneration)
        XCTAssertEqual(document.picks, [straight])
        let selectedRow = try XCTUnwrap(straightRows.first { $0.meshOrdinal == straight.meshOrdinal })
        XCTAssertTrue(document.isNamedSubshapeSelected(selectedRow))
        document.selectNamedSubshape(selectedRow, additive: true, generation: document.viewportGeneration)
        XCTAssertTrue(document.picks.isEmpty)

        document.measureEdgeDistance()
        let distanceGeneration = document.viewportGeneration
        document.setMeasurementMode(.length)
        document.selectNamedSubshape(selectedRow, additive: true, generation: distanceGeneration)
        XCTAssertTrue(document.picks.isEmpty)
        let lengthGeneration = document.viewportGeneration
        document.finishMeasurement()
        document.selectNamedSubshape(selectedRow, additive: false, generation: lengthGeneration)
        XCTAssertTrue(document.picks.isEmpty)
        XCTAssertEqual(document.part.package.manifest, before)
        XCTAssertEqual(document.canUndo, couldUndo)
    }

    @MainActor func testShopDrawingMeasuresAndReplaysSpacingAlongEachViewAxis() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let pattern = try RectangularCutPattern(columns: 2, rows: 2, columnSpacing: 12, rowSpacing: 16)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 10), center: Point2(12, 10),
                                      diameter: 4, depth: .throughAll, pattern: .rectangular(pattern))
        let feature = Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                              expressions: [.init(field: .columnSpacing, formula: try ParameterFormula("pitch", unit: .mm))])
        func pitch(_ length: Double) throws -> DocumentParameter {
            try DocumentParameter(name: "pitch", kind: .length, formula: ParameterFormula("\(length) mm", unit: .mm))
        }
        func center(_ row: Int, _ column: Int) -> ShopDrawingHoleCenter {
            ShopDrawingHoleCenter(featureID: feature.id, position: .rectangular(row: row, column: column))
        }
        func prepare(_ part: PartEvaluation) async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: part), named: "Grid Plate",
                                               sectionFraction: 0.5, in: part, geometry: service)
        }
        let first = center(1, 1), second = center(2, 2), sameRow = center(1, 2)
        let horizontal = try ShopDrawingDimension(view: .top, kind: .horizontalSpacing, first: first, second: second)
        let vertical = try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: second, second: first)
        let diagonal = try ShopDrawingDimension(view: .top, kind: .centerSpacing, first: first, second: second)
        let zero = try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: first, second: sameRow)
        let dimensions = [horizontal, vertical, diagonal, zero]
        XCTAssertThrowsError(try ShopDrawingDimension(view: .top, kind: .horizontalSpacing, first: first))
        XCTAssertThrowsError(try ShopDrawingDimension(view: .top, kind: .verticalSpacing, first: first, second: first))

        var package = history.current.package
        package.manifest.setParameters([try pitch(12)])
        package.manifest.features.append(feature)
        try history.commit(try await history.prepare(package))
        let initial = try await prepare(history.current)
        for (dimension, expected) in zip(dimensions, [12.0, 16, 20, 0]) {
            XCTAssertEqual(try XCTUnwrap(initial.resolve(dimension).value), expected, accuracy: 1e-7)
        }
        XCTAssertEqual(initial.resolve(vertical).points.map(\.id), [second, first])
        let layout = try ShopDrawingSettings(bodyID: stock.id, paperSize: .a4, dimensions: dimensions)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        package = history.current.package
        package.manifest.displayLengthUnit = .cm
        package.manifest.setParameters([try pitch(24)])
        try history.commit(try await history.prepare(package))
        let reopened = try await roundTrip(history)
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [layout])
        let sheet = try await prepare(reopened)
        for (dimension, expected) in zip(dimensions, [24.0, 16, hypot(24, 16), 0]) {
            XCTAssertEqual(try XCTUnwrap(sheet.resolve(dimension).value), expected, accuracy: 1e-7)
        }
        let pdf = try ShopDrawingPDF.render(sheet, dimensions: layout.dimensions, paperSize: layout.paperSize)
        XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
        let text = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
        XCTAssertTrue(text.contains("P1 to P2 horizontal"))
        XCTAssertTrue(text.contains("P2 to P1 vertical"))
        XCTAssertTrue(text.contains("2.4 cm"))
        XCTAssertTrue(text.contains("1.6 cm"))
        XCTAssertTrue(text.contains("0 cm"))

        var repair = ShopDrawingDimensionDraft(editing: horizontal, available: [first, sameRow])
        XCTAssertEqual(repair.endpoint, .second)
        XCTAssertFalse(repair.pick(first))
        XCTAssertTrue(repair.pick(sameRow))
        let repaired = try XCTUnwrap(repair.dimension())
        XCTAssertEqual(repaired.id, horizontal.id)
        XCTAssertEqual(repaired.kind, .horizontalSpacing)
        XCTAssertEqual(sheet.resolve(repaired).points.map(\.id), [first, sameRow])

        try await editFeature(feature.id, in: history) {
            $0.parameters = .hole(try HoleParameters(frame: hole.frame, center: hole.center, diameter: hole.diameter,
                                                      depth: hole.depth, pattern: hole.pattern,
                                                      omittedPositions: [.rectangular(row: 2, column: 2)]))
        }
        let omitted = try await prepare(history.current)
        XCTAssertNil(omitted.resolve(horizontal).value)
        XCTAssertFalse(try ShopDrawingPDF.render(omitted, dimensions: [horizontal]).issues.isEmpty)
    }

    @MainActor func testToFaceDrawingKeepsHoleDimensionsAfterJoiningBelowTheEndPlane() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let xy = SketchFrame(.xy)
        let pocketProfile = try await add(.sketch(.init(frame: xy, draft: try .rectangle(Point2(10, 12), Point2(25, 28)))),
                                          inputs: [.datum(.xy)], name: "Back Pocket Profile", to: history)
        let pocket = try await add(.extrude(.init(distance: 6, mode: .cut)),
                                   inputs: [.profile(pocketProfile.id), .target(stock.version)], name: "Back Pocket", to: history)
        let shelved = try bodyFor(pocket.id, in: history)
        let entry = try await Self.topFace(of: shelved, at: 10, geometry: service)

        let endProfile = try await add(.sketch(.init(frame: xy, draft: try .rectangle(Point2(68, 10), Point2(74, 24)))),
                                       inputs: [.datum(.xy)], name: "End Plane Block Profile", to: history)
        let endBlock = try await add(.extrude(.init(distance: 2)), inputs: [.profile(endProfile.id)], name: "End Plane Block", to: history)
        let block = try bodyFor(endBlock.id, in: history), angle = atan(0.08)
        let tilt = RigidTransform(rotation: SIMD3(0, angle, 0), translation: SIMD3(0, 0, 9 - 2 / cos(angle)))
        let stop = try await add(.transform(tilt), inputs: [.target(block.version)], name: "Tilt End Plane", to: history)
        let tilted = try bodyFor(stop.id, in: history)
        let normal = SIMD3(sin(angle), 0, cos(angle))
        let end = try await Self.planarFace(of: tilted, geometry: service) { simd_distance($0.normal, normal) < 1e-8 }
        let pattern = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let holeParameters = try HoleParameters(frame: xy.offsetAlongNormal(by: 10), center: Point2(15, 20), diameter: 4,
                                                depth: .toFace, entrance: .counterbore(diameter: 6, depth: 1),
                                                pattern: .rectangular(pattern))
        let hole = try await add(.hole(holeParameters), inputs: [.target(shelved.version), .face(shelved.version, entry.key),
                                                                 .face(tilted.version, end.key)], name: "Bores to Sloped Face", to: history)
        let bored = try bodyFor(hole.id, in: history)

        let ribProfile = try await add(.sketch(.init(frame: xy, draft: try .rectangle(Point2(8, 18), Point2(20, 22)),
                                                    planeOffset: 1)), inputs: [.datum(.xy)], name: "Underside Rib Profile", to: history)
        let rib = try await add(.extrude(.init(distance: 2, mode: .join)), inputs: [.profile(ribProfile.id), .target(bored.version)],
                                name: "Underside Rib", to: history)
        let ribbed = try bodyFor(rib.id, in: history)
        XCTAssertEqual(ribbed.id, stock.id)
        XCTAssertEqual(ribbed.scene.properties.volume - bored.scene.properties.volume, 80, accuracy: 1e-6)

        let seed = ShopDrawingHoleCenter(featureID: hole.id, position: .rectangular(row: 1, column: 1))
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: seed)
        let layout = try ShopDrawingSettings(bodyID: stock.id, sectionFraction: 0.5, sectionAxis: .y, dimensions: [dimension])
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func check(_ part: PartEvaluation, planeHeight: Double, offsetNote: String? = nil) async throws {
            let plane = try XCTUnwrap(part.holeEndPlanes[hole.id])
            let center = SIMD3<Double>(15, 20, 10)
            let depth = simd_dot(plane.origin - center, plane.normal) / -plane.normal.z
            XCTAssertEqual(center.z - depth, planeHeight, accuracy: 1e-7)
            let body = try bodyFor(rib.id, in: part)
            let drawing = try await ShopDrawingSheet.prepare(for: body, named: "Reinforced Plate", sectionFraction: 0.5,
                                                             sectionAxis: .y, in: part, geometry: service)
            let callout = try XCTUnwrap(drawing.holes.first)
            XCTAssertNil(callout.issue)
            XCTAssertTrue(callout.lines.contains("2× Ø4 mm · To Face"))
            XCTAssertEqual(callout.lines.first { $0.hasPrefix("End offset ") }, offsetNote)
            XCTAssertEqual(try XCTUnwrap(drawing.resolve(dimension).value), 15, accuracy: 1e-7)
            let pdf = try ShopDrawingPDF.render(drawing, dimensions: [dimension])
            XCTAssertTrue(pdf.issues.isEmpty)
            if let offsetNote {
                let page = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
                XCTAssertTrue(page.precomposedStringWithCompatibilityMapping.contains(offsetNote), page)
            }
        }

        try await check(history.current, planeHeight: 7.8)
        try await editFeature(stop.id, in: history, checkDownstream: true) {
            $0.parameters = .transform(.init(rotation: tilt.rotation, translation: tilt.translation + SIMD3(0, 0, 0.5)))
        }
        try await check(history.current, planeHeight: 8.3)
        history.undo()
        try await check(history.current, planeHeight: 7.8)
        history.redo()
        try await check(history.current, planeHeight: 8.3)
        let reopened = try await roundTrip(history, named: "To Face Reinforced Plate.maccad")
        try await check(reopened, planeHeight: 8.3)

        func setOffset(_ offset: Double) async throws {
            try await editFeature(hole.id, in: history, checkDownstream: true) {
                $0.parameters = .hole(try HoleParameters(frame: holeParameters.frame, center: holeParameters.center,
                                                        diameter: holeParameters.diameter, depth: holeParameters.depth,
                                                        entrance: holeParameters.entrance, pattern: holeParameters.pattern,
                                                        endOffset: offset))
            }
        }
        try await setOffset(0.4)
        try await check(history.current, planeHeight: 8.3 + 0.4 / normal.z, offsetNote: "End offset +0.4 mm")
        try await setOffset(-0.25)
        try await check(history.current, planeHeight: 8.3 - 0.25 / normal.z, offsetNote: "End offset -0.25 mm")
    }

    @MainActor func testShopDrawingLeadsAnObliqueHoleOnlyFromItsVisibleEntryRim() async throws {
        let service = geometry, width = 40.0, depth = 30.0, thickness = 8.0
        let (history, stock, _) = try await makeStockHistory(size: Point2(width, depth), thickness: thickness, geometry: service)
        let support = try await Self.topFace(of: stock, at: thickness, geometry: service)
        let xy = SketchFrame(.xy), center = Point2(width / 2, depth / 2), radius = 3.0
        let hole = try HoleParameters(frame: xy.offsetAlongNormal(by: thickness), center: center,
                                      diameter: 2 * radius, depth: .blind(5))
        let drilled = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                    name: "Oblique Bore", to: history)
        let opening = ShopDrawingHoleCenter(featureID: drilled.id, position: .seed)
        let x = 34.7 * Double.pi / 180, y = 43 * Double.pi / 180
        let translation = SIMD3<Double>(12, -9, 4)
        let rotation = simd_quatd(angle: y, axis: SIMD3(0, 1, 0)) * simd_quatd(angle: x, axis: SIMD3(1, 0, 0))
        let move = RigidTransform(rotation: SIMD3(x, y, 0), translation: translation)
        func world(_ point: SIMD3<Double>) -> SIMD3<Double> { rotation.act(point) + translation }
        let entry = world(SIMD3(center.x, center.y, thickness)), outward = rotation.act(SIMD3(0, 0, 1))

        func tiltedSheet() async throws -> (EvaluatedBody, ShopDrawingSheet) {
            let target = try firstBody(in: history)
            let (placed, _) = try await addBody(.transform(move), inputs: [.target(target.version)], to: history)
            return (placed, try await ShopDrawingSheet.prepare(for: placed, sectionPosition: .fraction(0.5),
                                                               in: history.current, geometry: service))
        }
        func projectedEntry(of body: EvaluatedBody, on sheet: ShopDrawingSheet,
                            in view: ShopDrawingSheet.View, sampled: Bool = false) async throws -> GeometryService.DrawingCircularArc? {
            let projection = try await service.drawingProjection(of: body.scene.solid, origin: sheet.origin,
                                                                  right: view.right, towardViewer: view.towardViewer,
                                                                  usesFacetedVisibility: sampled)
            XCTAssertEqual(projection.usesFacetedVisibility, sampled)
            return projection.visibleCircularArcs.first {
                simd_distance($0.center, entry) < 1e-8 && abs($0.radius - radius) < 1e-8
            }
        }

        let (exposed, sheet) = try await tiltedSheet()
        let view = ShopDrawingSheet.View.top
        XCTAssertFalse(sheet.usesFacetedVisibility)
        for direction in ShopDrawingSheet.View.orthographic {
            let incidence = simd_dot(outward, direction.towardViewer)
            XCTAssertGreaterThan(incidence, 0.5)
            XCTAssertLessThan(incidence, 0.65)
            XCTAssertTrue(sheet.standaloneCenterMarks(in: direction).isEmpty)
        }
        XCTAssertTrue(sheet.centers(for: .top).isEmpty)
        let arc = try await projectedEntry(of: exposed, on: sheet, in: view)
        let visible = try XCTUnwrap(arc, "OCCT should verify the entry ellipse at its actual depth.")
        let anchor = try XCTUnwrap(sheet.visibleEntries[view]?[opening])
        assertDistance(anchor, visible.point, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(anchor - entry, outward), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(anchor, entry), radius, accuracy: 1e-8)

        let pdf = try ShopDrawingPDF.render(sheet, centerMarks: true, printScale: .actualSize)
        XCTAssertTrue(pdf.issues.isEmpty, pdf.issues.joined(separator: "\n"))
        let document = try XCTUnwrap(PDFDocument(data: pdf.data))
        let page = try XCTUnwrap(document.page(at: 0)), scale = 72 / 25.4
        XCTAssertTrue(page.string?.contains("Oblique Bore") == true)
        let spans = try drawingVectorSpans(on: page)
        // Recover the Top-view placement from the highest projected stock edge.
        let left = view.project(world(SIMD3(0, depth, 0)) - sheet.origin)
        let right = view.project(world(SIMD3(width, depth, 0)) - sheet.origin)
        let topEdge = try XCTUnwrap(spans.filter { start, end in
            max(start.x, end.x) < page.bounds(for: .mediaBox).midX && abs(start.y - end.y) < 0.001 &&
                abs(abs(start.x - end.x) - (right.x - left.x) * scale) < 0.01
        }.max { $0.0.y < $1.0.y })
        let point = (view.project(anchor - sheet.origin) - left) * scale
        let expected = CGPoint(x: min(topEdge.0.x, topEdge.1.x) + point.x, y: topEdge.0.y + point.y)
        XCTAssertTrue(spans.contains { start, end in
            hypot(start.x - expected.x, start.y - expected.y) < 0.01 && hypot(end.x - start.x, end.y - start.y) > 12
        }, "The PDF needs a leader anchored on the verified ellipse.")
        let sampled = try await projectedEntry(of: exposed, on: sheet, in: view, sampled: true)
        XCTAssertNotNil(sampled, "Sampled linework should verify the visible oblique rim with an exact ray.")
        if let sampled {
            XCTAssertEqual(simd_dot(sampled.point - entry, outward), 0, accuracy: 1e-8)
            XCTAssertEqual(simd_distance(sampled.point, entry), radius, accuracy: 1e-8)
        }

        history.undo()
        func join(_ draft: SketchDraft, from z: Double, height: Double) async throws {
            let target = try firstBody(in: history)
            let profile = try await add(.sketch(.init(frame: xy, draft: draft, planeOffset: z)), inputs: [.datum(.xy)], to: history)
            try await append(Feature(.extrude(.init(distance: height, mode: .join)),
                                     inputs: [.profile(profile.id), .target(target.version)]), to: history)
        }
        try await join(.rectangle(.zero, Point2(7, depth)), from: 7.8, height: 5.2)
        try await join(.rectangle(.zero, Point2(width, depth)), from: 12.8, height: 1.2)
        let (covered, occluded) = try await tiltedSheet()
        let coveredEntry = try await projectedEntry(of: covered, on: occluded, in: view)
        XCTAssertNil(coveredEntry)
        let sampledCoveredEntry = try await projectedEntry(of: covered, on: occluded, in: view, sampled: true)
        XCTAssertNil(sampledCoveredEntry)
        let retained = try XCTUnwrap(occluded.holes.first)
        XCTAssertNil(retained.issue, "The roof obscures the entry without filling the cavity.")
        XCTAssertEqual(retained.centers.map(\.id), [opening])
        XCTAssertTrue(occluded.visibleEntries.values.allSatisfy { $0[opening] == nil })
        XCTAssertTrue(try ShopDrawingPDF.render(occluded).issues.isEmpty)
    }

    @MainActor func testShopDrawingLeadsAnObliqueModeledThreadFromItsSampledStartRim() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let profile = try Feature.sketch(.circle(center: .zero, radius: 5, positioned: true))
        try await append([profile, Feature.extrude(profile.id, distance: 8)], to: history)
        let shaft = try firstBody(in: history), mesh = shaft.scene.mesh
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first.flatMap { mesh.faceReferences[$0] })
        let rims = Set(try await service.threadRims(shaft.scene.solid, wall: wall))
        let start = try XCTUnwrap(mesh.circularEdges.first {
            rims.contains($0.key) && abs(mesh.worldPoint($0.center).z - 8) < 1e-7
        })
        let rim = try XCTUnwrap(mesh.edgeReferences[start.key])
        let thread = try await add(.thread(.init(nominalDiameter: 10, pitch: 1.5, length: 6)),
                                   inputs: [.target(shaft.version), .face(shaft.version, wall), .edge(shaft.version, rim)],
                                   name: "Oblique Shaft Thread", to: history)
        let threaded = try firstBody(in: history)
        let angles = SIMD3(34.7 * Double.pi / 180, 43 * Double.pi / 180, 0)
        let (body, _) = try await addBody(.transform(.init(rotation: angles, translation: SIMD3(12, -9, 4))),
                                          inputs: [.target(threaded.version)], to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: body, sectionPosition: .fraction(0.5),
                                                       in: history.current, geometry: service)
        XCTAssertTrue(sheet.usesFacetedVisibility)
        XCTAssertEqual(sheet.threads.map(\.id), [thread.id])
        let entry = try XCTUnwrap(sheet.threads.first?.entry)
        XCTAssertGreaterThan(entry.outward.z, 0.5)
        XCTAssertLessThan(entry.outward.z, 0.65)
        let top = ShopDrawingSheet.View.top
        let sampled = try await service.drawingProjection(of: body.scene.solid, origin: sheet.origin, right: top.right,
                                                           towardViewer: top.towardViewer, usesFacetedVisibility: true)
        let visible = try XCTUnwrap(sampled.visibleCircularArcs.first {
            simd_distance($0.center, entry.center) < 1e-8 && abs($0.radius - entry.radius) < 1e-8
        }, "Sampled HLR should provide a verified arc at the authored start depth.")
        let anchor = try XCTUnwrap(sheet.visibleThreadEntries[top]?[0])
        assertDistance(anchor, visible.point, accuracy: 1e-8)
        XCTAssertEqual(simd_dot(anchor - entry.center, entry.outward), 0, accuracy: 1e-8)
        XCTAssertEqual(simd_distance(anchor, entry.center), entry.radius, accuracy: 1e-8)
        let rendered = try ShopDrawingPDF.render(sheet)
        XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
        let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
        XCTAssertEqual(pdf.findString("T1", withOptions: []).count, 2, "Expected the note and a matching badge in the views.")
    }

    @MainActor func testShopDrawingKeepsOnlyVisibleHoleRimsAfterAJoin() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        let xy = SketchFrame(.xy)
        let support = try await Self.topFace(of: stock, at: 10, geometry: service)
        let pattern = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 30, rowSpacing: 0)
        let hole = try HoleParameters(frame: xy.offsetAlongNormal(by: 10), center: Point2(15, 20), diameter: 4,
                                      depth: .blind(5), entrance: .counterbore(diameter: 8, depth: 1),
                                      pattern: .rectangular(pattern))
        let (_, holeFeature) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)],
                                                to: history)
        let covered = ShopDrawingHoleCenter(featureID: holeFeature.id, position: .rectangular(row: 1, column: 1))
        let open = ShopDrawingHoleCenter(featureID: holeFeature.id, position: .rectangular(row: 1, column: 2))
        let first = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: covered)
        let second = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: open)

        func join(_ draft: SketchDraft, at z: Double, height: Double) async throws {
            let target = try firstBody(in: history)
            let profile = try await add(.sketch(.init(frame: xy, draft: draft, planeOffset: z)),
                                        inputs: [.datum(.xy)], to: history)
            try await append(Feature(.extrude(.init(distance: height, mode: .join)),
                                     inputs: [.profile(profile.id), .target(target.version)]), to: history)
        }

        func sheet() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "Covered Bore Plate",
                                               sectionFraction: 0.25, in: history.current, geometry: service)
        }

        try await join(.rectangle(Point2(2, 10), Point2(8, 30)), at: 9.8, height: 4.2)
        let postOnly = history.current
        let exposed = try await sheet()
        XCTAssertEqual(exposed.centers(for: .top).map(\.id), [covered, open])

        try await join(.rectangle(Point2(2, 10), Point2(15, 30)), at: 13.8, height: 2.2)
        let partial = try await sheet()
        XCTAssertEqual(partial.centers(for: .top).map(\.id), [covered, open])
        let visibleArcPoint = try XCTUnwrap(partial.visibleEntries[.top]?[covered])
        XCTAssertGreaterThan(visibleArcPoint.x, 15)
        XCTAssertEqual(visibleArcPoint.z, 10, accuracy: 1e-7)
        XCTAssertEqual(simd_distance(visibleArcPoint, SIMD3(15, 20, 10)), 4, accuracy: 1e-7)

        history.open(postOnly)
        try await join(.rectangle(Point2(2, 10), Point2(23, 30)), at: 13.8, height: 2.2)
        var boss = SketchDraft()
        _ = try boss.positionedCircle(center: Point2(15, 20), radius: 4)
        try await join(boss, at: 15.8, height: 1.2)
        let occluded = try await sheet()
        let callout = try XCTUnwrap(occluded.holes.first)
        XCTAssertEqual(callout.centers.map(\.id), [covered, open])
        XCTAssertNil(callout.issue)
        XCTAssertTrue(callout.lines.contains("Counterbore Ø8 mm · 1 mm deep"))
        let projection = try await service.drawingProjection(of: firstBody(in: history).scene.solid, origin: occluded.origin,
                                                              right: SIMD3(1, 0, 0), towardViewer: SIMD3(0, 0, 1))
        XCTAssertTrue(projection.visibleCircularArcs.contains {
            abs($0.radius - 4) < 1e-7 && simd_distance($0.center, SIMD3(15, 20, 17)) < 1e-7
        })
        XCTAssertEqual(occluded.centers(for: .top).map(\.id), [open])
        XCTAssertEqual(occluded.standaloneCenterMarks(in: .top).map(\.id), [open])
        XCTAssertNil(occluded.resolve(first).value)
        XCTAssertEqual(try XCTUnwrap(occluded.resolve(second).value), 45, accuracy: 1e-7)
        let blocked = try ShopDrawingPDF.render(occluded, dimensions: [first, second])
        XCTAssertTrue(blocked.issues.contains { $0.contains("D1") && $0.contains("visible entry rim") })
        let allowed = try ShopDrawingPDF.render(occluded, dimensions: [second], centerMarks: true)
        XCTAssertTrue(allowed.issues.isEmpty)
        let text = try XCTUnwrap(PDFDocument(data: allowed.data)?.page(at: 0)?.string)
        XCTAssertTrue(text.contains("45 mm"))
        XCTAssertFalse(text.contains("15 mm"))

        history.open(postOnly)
        let uncovered = try await sheet()
        XCTAssertEqual(try XCTUnwrap(uncovered.resolve(first).value), 15, accuracy: 1e-7)
    }

    @MainActor func testShopDrawingOrientsSideSectionsAndPrintsOverallDimensions() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 42), thickness: 16, geometry: service)
        let support = try await Self.topFace(of: stock, at: 16, geometry: service)
        let hole = try HoleParameters(frame: SketchFrame(.xy).offsetAlongNormal(by: 16),
                                      center: Point2(17, 14), diameter: 4, depth: .throughAll)
        let (drilled, _) = try await addBody(.hole(hole), inputs: [.target(stock.version), .face(stock.version, support.key)], to: history)
        let (moved, _) = try await addBody(.transform(.init(translation: SIMD3(13, -19, 7))),
                                         inputs: [.target(drilled.version)], to: history)

        func verifySection(_ drawing: ShopDrawingSheet, coordinate: Double, materialArea: Double) throws -> [SIMD3<Double>] {
            XCTAssertEqual(try XCTUnwrap(drawing.sectionCoordinate), coordinate, accuracy: 1e-7)
            let mesh = try XCTUnwrap(drawing.sectionMesh)
            let world = mesh.vertices.map { mesh.worldPoint($0.position) }
            XCTAssertFalse(world.isEmpty)
            for vertex in world {
                XCTAssertEqual(vertex[drawing.sectionAxis.index], coordinate, accuracy: 1e-7)
            }
            let area = stride(from: 0, to: mesh.indices.count - 2, by: 3).reduce(0.0) { total, index in
                let a = world[Int(mesh.indices[index])]
                let b = world[Int(mesh.indices[index + 1])]
                let c = world[Int(mesh.indices[index + 2])]
                return total + simd_length(simd_cross(b - a, c - a)) / 2
            }
            XCTAssertEqual(area, materialArea, accuracy: 1e-6)
            return world
        }

        let alongY = try await ShopDrawingSheet.prepare(for: moved, named: "Side Section Test Plate", sectionFraction: 1.0 / 3,
                                                       sectionAxis: .y, includesHiddenEdges: true, includesIsometricView: true,
                                                       in: history.current, geometry: service)
        XCTAssertEqual(alongY.sectionView, .section(axis: .y, reversed: false))
        XCTAssertEqual(alongY.cutView, .right)
        let vertices = try verifySection(alongY, coordinate: -5, materialArea: (60 - 4) * 16)
        for edge in [28.0, 32.0] {
            XCTAssertTrue(vertices.contains { abs($0.x - edge) < 1e-7 }, "The side section should cut through the offset bore.")
        }

        let reversed = try await alongY.updatingSection(.fraction(1.0 / 3), axis: .y, reversed: true,
                                                        for: moved, in: history.current, geometry: service)
        XCTAssertTrue(reversed.sectionReversed)
        XCTAssertEqual(reversed.cutView, alongY.cutView)
        XCTAssertEqual(reversed.sectionView.towardViewer, -alongY.sectionView.towardViewer)
        XCTAssertEqual(reversed.sectionView.right, -alongY.sectionView.right)
        XCTAssertEqual(reversed.sectionView.up, alongY.sectionView.up)
        _ = try verifySection(reversed, coordinate: -5, materialArea: (60 - 4) * 16)
        let witness = SIMD3<Double>(28, -5, 23) - alongY.origin
        let forwardPoint = alongY.sectionView.project(witness)
        XCTAssertEqual(reversed.sectionView.project(witness), SIMD2(-forwardPoint.x, forwardPoint.y))

        let alongX = try await reversed.updatingSection(.fraction(0.5), axis: .x, reversed: false,
                                                        for: moved, in: history.current, geometry: service)
        XCTAssertEqual(alongX.cutView, .front)
        _ = try verifySection(alongX, coordinate: 43, materialArea: 42 * 16)
        XCTAssertEqual(alongX.source, alongY.source)
        XCTAssertEqual(alongX.outlines, alongY.outlines)
        XCTAssertEqual(alongX.hiddenOutlines, alongY.hiddenOutlines)
        XCTAssertEqual(alongX.isometricOutlines, alongY.isometricOutlines)
        XCTAssertFalse(alongY.centers(for: .top).isEmpty)
        XCTAssertEqual(alongX.visibleEntries, alongY.visibleEntries)
        XCTAssertEqual(alongX.centers(for: .top).map(\.id), alongY.centers(for: .top).map(\.id))

        let pdf = try ShopDrawingPDF.render(reversed)
        XCTAssertTrue(pdf.issues.isEmpty)
        let document = try XCTUnwrap(PDFDocument(data: pdf.data))
        XCTAssertEqual(document.pageCount, 1)
        let text = try XCTUnwrap(document.page(at: 0)?.string)
        XCTAssertTrue(text.contains("Section plane · Y \(reversed.length(-5))"))
        for extent in [60.0, 42, 16] {
            let label = reversed.length(extent)
            XCTAssertGreaterThanOrEqual(text.components(separatedBy: label).count - 1, 2,
                                        "\(label) should appear on an orthographic view and in the dimensions summary.")
        }

        let settings = try ShopDrawingSettings(bodyID: moved.id, sectionFraction: 0.5, sectionAxis: .x, centerMarks: true)
        XCTAssertTrue(try history.saveShopDrawing(settings))
        let latestBody = try firstBody(in: history)
        let saved = try await alongX.updatingSection(.fraction(0.5), axis: .x, reversed: false,
                                                     for: latestBody, in: history.current, geometry: service)
        XCTAssertEqual(saved.source, alongX.source)
        XCTAssertGreaterThan(saved.revision, alongX.revision)
        XCTAssertEqual(saved.sectionMesh?.id, alongX.sectionMesh?.id)
        let savedPDF = try ShopDrawingPDF.render(saved, centerMarks: true)
        let savedText = try XCTUnwrap(PDFDocument(data: savedPDF.data)?.page(at: 0)?.string)
        XCTAssertTrue(savedText.contains("MODEL REVISION \(saved.revision)"), savedText)

        var changed = history.current.package
        changed.manifest.displayLengthUnit = .inch
        try history.commit(try await history.prepare(changed))
        let changedBody = try firstBody(in: history)
        XCTAssertEqual(changedBody.scene.mesh.id, latestBody.scene.mesh.id)
        XCTAssertNotEqual(ShopDrawingSheet.Source(history.current, body: changedBody), saved.source)
        do {
            _ = try await saved.updatingSection(.fraction(0.5), axis: .x, reversed: false,
                                                for: changedBody, in: history.current, geometry: service)
            XCTFail("A sheet must rebuild when display units change.")
        } catch let error as ShopDrawingError {
            XCTAssertTrue(error.localizedDescription.contains("drawing body changed"))
        }
    }

    @MainActor func testShopDrawingWorldCoordinateStaysFixedAsBodyBoundsChange() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 16, geometry: service)
        let (_, move) = try await addBody(.transform(.init(translation: SIMD3(0, 0, -10))),
                                         inputs: [.target(stock.version)], to: history)
        let coordinate = -9.925
        let layout = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinate(coordinate), sectionReversed: true)
        XCTAssertTrue(try history.saveShopDrawing(layout))

        func prepare(_ position: ShopDrawingSettings.SectionPosition) async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), named: "World Coordinate Plate",
                                               sectionPosition: position, sectionAxis: layout.sectionAxis,
                                               sectionReversed: layout.sectionReversed, in: history.current, geometry: service)
        }

        func verifySection(_ drawing: ShopDrawingSheet) throws {
            XCTAssertEqual(try XCTUnwrap(drawing.sectionCoordinate), coordinate, accuracy: 1e-9)
            XCTAssertTrue(drawing.sectionReversed)
            let mesh = try XCTUnwrap(drawing.sectionMesh)
            XCTAssertFalse(mesh.vertices.isEmpty)
            XCTAssertTrue(mesh.vertices.allSatisfy { abs(mesh.worldPoint($0.position).z - coordinate) < 1e-7 })
            let pdf = try ShopDrawingPDF.render(drawing)
            XCTAssertTrue(pdf.issues.isEmpty)
            let text = try XCTUnwrap(PDFDocument(data: pdf.data)?.page(at: 0)?.string)
            XCTAssertTrue(text.contains("Section plane · Z \(drawing.length(coordinate))"))
        }

        // This coordinate is inside the solid and closer to the end than the 1% slider minimum.
        try await verifySection(prepare(layout.sectionPosition))
        var draft = ShopDrawingLayoutDraft(layout: layout)
        let originalBounds = try firstBody(in: history).scene.properties
        XCTAssertEqual(draft.selectSectionPositionMode(.percentage, bounds: originalBounds, unit: .mm) { [:] }, 0.01)
        XCTAssertEqual(draft.section.position, .fraction(0.01))

        var moved = draft
        moved.setSectionPercentage(0.25)
        moved.selectSectionPositionMode(.coordinate, bounds: originalBounds, unit: .mm) { [:] }
        XCTAssertEqual(moved.section.position, .coordinate(-6))

        var package = history.current.package
        let extrusionIndex = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == extrusion.id })
        package.manifest.features[extrusionIndex].parameters = .extrude(.init(distance: 22))
        package.manifest.displayLengthUnit = .inch
        try history.commit(try await history.prepare(package, editing: extrusion.id))
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        let resizedBounds = try firstBody(in: history).scene.properties
        draft.selectSectionPositionMode(.coordinate, bounds: resizedBounds, unit: .inch) { [:] }
        XCTAssertEqual(draft.section.position, .coordinate(coordinate))
        let resized = try await prepare(layout.sectionPosition)
        XCTAssertEqual(resized.unit, .inch)
        try verifySection(resized)
        let relative = try await prepare(.fraction(0.5))
        XCTAssertEqual(try XCTUnwrap(relative.sectionCoordinate), 1, accuracy: 1e-7)

        package = history.current.package
        let moveIndex = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == move.id })
        package.manifest.features[moveIndex].parameters = .transform(.init(translation: SIMD3(0, 0, -8)))
        try history.commit(try await history.prepare(package, editing: move.id))
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [layout])
        let movedBounds = try firstBody(in: history).scene.properties
        XCTAssertEqual(draft.selectSectionPositionMode(.percentage, bounds: movedBounds, unit: .inch) { [:] }, 0.01)
        let relativeAfterMove = try await prepare(draft.section.position)
        XCTAssertTrue(try ShopDrawingPDF.render(relativeAfterMove).issues.isEmpty)
        draft.selectSectionPositionMode(.coordinate, bounds: movedBounds, unit: .inch) { [:] }
        XCTAssertEqual(draft.section.position, .coordinate(coordinate))
        let outside = try await prepare(draft.section.position)
        XCTAssertNil(outside.sectionCoordinate)
        XCTAssertNil(outside.sectionMesh)
        XCTAssertEqual(outside.evaluatedSectionCoordinate, coordinate)
        XCTAssertFalse(try XCTUnwrap(outside.outlines[.front]).isEmpty)
        let issue = try XCTUnwrap(outside.sectionPositionIssue)
        XCTAssertTrue(issue.contains("world Z coordinate"))
        XCTAssertTrue(issue.contains(" in"))
        XCTAssertEqual(try ShopDrawingPDF.render(outside).issues, [issue])
        let repaired = try await prepare(.coordinate(-3.125))
        XCTAssertEqual(try XCTUnwrap(repaired.sectionCoordinate), -3.125, accuracy: 1e-9)
        XCTAssertTrue(try ShopDrawingPDF.render(repaired).issues.isEmpty)
    }

    @MainActor func testShopDrawingDraftRetainsLocalOptionsDuringCommittedLayoutChanges() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 16, geometry: geometry)
        let unit = LengthUnit.inch
        let originalFormula = try ParameterFormula("height / 2", unit: unit)
        let renamedFormula = try ParameterFormula("stock_height / 2", unit: unit)
        let initialLayout = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinateFormula(originalFormula))
        var package = history.current.package
        package.manifest.setParameters([try DocumentParameter(name: "height", kind: .length,
                                                                  formula: ParameterFormula("16 mm", unit: .mm))])
        try history.commit(try await history.prepare(package))
        XCTAssertTrue(try history.saveShopDrawing(initialLayout))
        XCTAssertFalse(try history.saveShopDrawing(initialLayout))
        let originalBound = try originalFormula.bindingParameters(to: history.current.package.manifest.parameterIDsByName)

        typealias Selection = ShopDrawingLayoutDraft.SavedSelection
        func selection() -> Selection {
            let manifest = history.current.package.manifest
            return Selection(documentID: manifest.documentId, bodyID: stock.id,
                             layout: manifest.shopDrawings.first { $0.bodyID == stock.id })
        }
        var draft = ShopDrawingLayoutDraft(layout: selection().layout)
        draft.hiddenEdges = true
        draft.paperSize = .letter

        var previous = selection()
        package = history.current.package
        try package.manifest.renameParameter("height", to: "stock_height")
        try history.commit(try await history.prepare(package))
        let renamedBound = try renamedFormula.bindingParameters(to: history.current.package.manifest.parameterIDsByName)
        XCTAssertTrue(draft.reconcile(from: previous, to: selection(), displayUnit: .mm),
                      "Pending text still uses the same axis and authoring units.")
        XCTAssertEqual(draft.section.position, .coordinateFormula(renamedBound))
        XCTAssertEqual(draft.paperSize, .letter)
        XCTAssertTrue(draft.hiddenEdges)

        previous = selection()
        history.undo()
        XCTAssertTrue(draft.reconcile(from: previous, to: selection(), displayUnit: .mm))
        XCTAssertEqual(draft.section.position, .coordinateFormula(originalBound))
        previous = selection()
        history.redo()
        XCTAssertTrue(draft.reconcile(from: previous, to: selection(), displayUnit: .mm))
        XCTAssertEqual(draft.section.position, .coordinateFormula(renamedBound))
        XCTAssertEqual(draft.paperSize, .letter)
        XCTAssertTrue(draft.hiddenEdges)

        let secondLayout = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinate(6),
                                                    sectionAxis: .x, centerMarks: true)
        previous = selection()
        XCTAssertTrue(try history.saveShopDrawing(secondLayout))
        XCTAssertFalse(draft.reconcile(from: previous, to: selection(), displayUnit: .mm),
                       "Text entered for the former axis and unit cannot become a position on another axis.")
        XCTAssertEqual(draft.section.axis, .x)
        XCTAssertEqual(draft.section.position, .coordinate(6))
        XCTAssertTrue(draft.centerMarks)
        XCTAssertEqual(draft.paperSize, .letter)
        XCTAssertTrue(draft.hiddenEdges)

        previous = selection()
        let otherBody = CADID()
        let other = try ShopDrawingSettings(bodyID: otherBody, sectionFraction: 0.25, paperSize: .tabloid)
        XCTAssertFalse(draft.reconcile(from: previous, to: Selection(documentID: previous.documentID, bodyID: otherBody, layout: other),
                                       displayUnit: .mm))
        XCTAssertEqual(draft, ShopDrawingLayoutDraft(layout: other))
    }

    func testShopDrawingBodyDraftsKeepEditsAndRestoreOnlyCompatibleCoordinateText() throws {
        typealias Selection = ShopDrawingLayoutDraft.SavedSelection
        let document = CADID(), plate = CADID(), block = CADID()
        let originalFormula = try ParameterFormula("height / 2", unit: .inch)
        let plateLayout = try ShopDrawingSettings(bodyID: plate, sectionPosition: .coordinateFormula(originalFormula))
        let blockLayout = try ShopDrawingSettings(bodyID: block, sectionPosition: .coordinate(14), paperSize: .tabloid)
        let plateSelection = Selection(documentID: document, bodyID: plate, layout: plateLayout)
        let blockSelection = Selection(documentID: document, bodyID: block, layout: blockLayout)
        var plateDraft = ShopDrawingLayoutDraft(layout: plateLayout)
        plateDraft.paperSize = .letter
        plateDraft.hiddenEdges = true
        let center = ShopDrawingHoleCenter(featureID: CADID(), position: .seed)
        let dimension = try ShopDrawingDimension(view: .top, kind: .fromLeft, first: center,
                                                 tolerance: .init(upper: 0.1, lower: 0))
        plateDraft.dimensions = [dimension]
        var blockDraft = ShopDrawingLayoutDraft(layout: blockLayout)
        blockDraft.isometricView = true
        let plateText = ShopDrawingDrafts.CoordinateInput(text: "height / ", unit: .inch)
        let blockText = ShopDrawingDrafts.CoordinateInput(text: "15", unit: .mm)
        var drafts = ShopDrawingDrafts()
        drafts.store(plateDraft, coordinate: plateText, for: plateSelection)
        drafts.store(blockDraft, coordinate: blockText, for: blockSelection)

        let renamed = try ParameterFormula("stock_height / 2", unit: .inch)
        let updatedPlate = try ShopDrawingSettings(bodyID: plate, sectionPosition: .coordinateFormula(renamed), centerMarks: true)
        let returned = drafts.restore(Selection(documentID: document, bodyID: plate, layout: updatedPlate), displayUnit: .cm)
        XCTAssertEqual(returned.layout.paperSize, .letter)
        XCTAssertTrue(returned.layout.hiddenEdges)
        XCTAssertTrue(returned.layout.centerMarks)
        XCTAssertEqual(returned.layout.dimensions, [dimension])
        XCTAssertEqual(returned.layout.section.position, .coordinateFormula(renamed))
        XCTAssertEqual(returned.coordinate, plateText)

        let unchangedBlock = drafts.restore(blockSelection, displayUnit: .mm)
        XCTAssertEqual(unchangedBlock.layout, blockDraft)
        XCTAssertTrue(unchangedBlock.layout.dimensions.isEmpty)
        XCTAssertEqual(unchangedBlock.coordinate, blockText)
        drafts.store(blockDraft, coordinate: blockText, for: blockSelection)
        let changedUnits = drafts.restore(blockSelection, displayUnit: .inch)
        XCTAssertEqual(changedUnits.layout, blockDraft)
        XCTAssertNil(changedUnits.coordinate)

        drafts.store(blockDraft, coordinate: blockText, for: blockSelection)
        let changedAxis = try ShopDrawingSettings(bodyID: block, sectionPosition: .coordinate(14), sectionAxis: .x, paperSize: .tabloid)
        let axisSelection = Selection(documentID: document, bodyID: block, layout: changedAxis)
        let movedSection = drafts.restore(axisSelection, displayUnit: .mm)
        XCTAssertEqual(movedSection.layout.section.axis, .x)
        XCTAssertTrue(movedSection.layout.isometricView)
        XCTAssertNil(movedSection.coordinate)

        drafts.store(blockDraft, coordinate: blockText, for: blockSelection)
        let otherDocument = drafts.restore(Selection(documentID: CADID(), bodyID: block, layout: blockLayout), displayUnit: .mm)
        XCTAssertEqual(otherDocument.layout, ShopDrawingLayoutDraft(layout: blockLayout))
        XCTAssertNil(otherDocument.coordinate)
    }

    @MainActor func testShopDrawingUsesViewportSectionPlaneCoordinateAndViewingSide() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 16)
        let original = try ShopDrawingSettings(bodyID: stock.id, centerMarks: true, paperSize: .letter)
        var draft = ShopDrawingLayoutDraft(layout: original)
        let bounds = stock.scene.properties
        let viewport = ViewportSection(axis: .y, offset: 25.375, keepPositive: false)
        let section = try ShopDrawingLayoutDraft.Section(viewportSection: viewport, bounds: bounds, unit: .inch)
        draft.useSection(section)

        let settings = try draft.settings(for: stock.id)
        XCTAssertEqual(settings.sectionAxis, .y)
        XCTAssertEqual(settings.sectionPosition, .coordinate(25.375))
        XCTAssertTrue(settings.sectionReversed)
        XCTAssertEqual(ShopDrawingSheet.View.section(axis: settings.sectionAxis, reversed: settings.sectionReversed).towardViewer,
                       viewport.cutSide)
        XCTAssertEqual(settings.paperSize, .letter)
        XCTAssertTrue(settings.centerMarks)

        let sheet = try await ShopDrawingSheet.prepare(forBodyID: stock.id, sectionPosition: settings.sectionPosition,
                                                       sectionAxis: settings.sectionAxis, sectionReversed: settings.sectionReversed,
                                                       in: history.current, geometry: geometry)
        XCTAssertEqual(sheet.sectionCoordinate, 25.375)
        XCTAssertTrue(sheet.sectionReversed)

        let face = ViewportSection(plane: .face(origin: SIMD3(0, 0, 16), inward: SIMD3(0, 0, -1)),
                                   offset: 3, keepPositive: false)
        let faceSection = try ShopDrawingLayoutDraft.Section(viewportSection: face, bounds: bounds, unit: .mm)
        XCTAssertEqual(faceSection.axis, .z)
        XCTAssertEqual(faceSection.position, .coordinate(13))
        XCTAssertTrue(faceSection.reversed)

        let oblique = ViewportSection(plane: .face(origin: .zero, inward: simd_normalize(SIMD3(1.0, 0, 1))),
                                      offset: 10)
        XCTAssertThrowsError(try ShopDrawingLayoutDraft.Section(viewportSection: oblique, bounds: bounds, unit: .mm))
        XCTAssertThrowsError(try ShopDrawingLayoutDraft.Section(viewportSection: .init(axis: .y, offset: 40.1),
                                                                 bounds: bounds, unit: .mm))
    }

    @MainActor func testShopDrawingWorldCoordinateFormulaRegeneratesPDFAndSurvivesRenameAndReopen() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 16, geometry: service)
        let authoringLocale = Locale(identifier: "en_US_POSIX")
        let formula = try ParameterFormula("plate_height / 2 - 0.125 + section_bias", unit: .inch, locale: authoringLocale)
        let titleBlock = try ShopDrawingSettings.TitleBlock(partNumber: "PL-01", drawingRevision: "B", material: "Steel")
        let layout = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinateFormula(formula),
                                             sectionReversed: true, titleBlock: titleBlock)

        func parameter(_ name: String, millimeters: Int) throws -> DocumentParameter {
            try DocumentParameter(name: name, kind: .length, formula: ParameterFormula("\(millimeters) mm", unit: .mm))
        }

        func prepare(_ part: PartEvaluation) async throws -> ShopDrawingSheet {
            let stored = try XCTUnwrap(part.package.manifest.shopDrawings.first)
            return try await ShopDrawingSheet.prepare(for: firstBody(in: part), named: "Section Formula Plate",
                                                      sectionPosition: stored.sectionPosition, sectionAxis: stored.sectionAxis,
                                                      sectionReversed: stored.sectionReversed, in: part, geometry: service)
        }

        func verify(_ part: PartEvaluation, coordinate: Double, height: Double, unit: LengthUnit) async throws {
            assertValid(part, extrusion.id)
            let body = try firstBody(in: part)
            XCTAssertEqual(body.id, stock.id)
            XCTAssertEqual(body.scene.properties.maximum.z, height, accuracy: 1e-7)
            let drawing = try await prepare(part)
            XCTAssertTrue(drawing.sectionReversed)
            XCTAssertEqual(drawing.unit, unit)
            XCTAssertEqual(try XCTUnwrap(drawing.sectionCoordinate), coordinate, accuracy: 1e-9)
            let mesh = try XCTUnwrap(drawing.sectionMesh)
            XCTAssertFalse(mesh.vertices.isEmpty)
            for vertex in mesh.vertices {
                XCTAssertEqual(mesh.worldPoint(vertex.position).z, coordinate, accuracy: 1e-7)
            }

            let rendered = try ShopDrawingPDF.render(drawing, titleBlock: titleBlock)
            XCTAssertTrue(rendered.issues.isEmpty, rendered.issues.joined(separator: "\n"))
            let pdf = try XCTUnwrap(PDFDocument(data: rendered.data))
            XCTAssertEqual(pdf.pageCount, 1)
            let text = try XCTUnwrap(pdf.page(at: 0)?.string)
            XCTAssertTrue(text.contains("Section plane · Z \(drawing.length(coordinate))"), text)
            XCTAssertTrue(text.contains("PL-01"))
        }

        var package = history.current.package
        package.manifest.setParameters([try parameter("plate_height", millimeters: 16),
                                        try parameter("section_bias", millimeters: 1)])
        let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == extrusion.id })
        let heightFormula = try ParameterFormula("plate_height", unit: .mm)
        package.manifest.features[index].expressions = [.init(field: .amount, formula: heightFormula)]
        try history.commit(try await history.prepare(package, editing: extrusion.id))
        let bounds = try firstBody(in: history.current).scene.properties
        let values = try history.current.package.manifest.parameterValues()
        var draft = ShopDrawingLayoutDraft(layout: layout)
        XCTAssertNil(draft.selectSectionPositionMode(.percentage, bounds: bounds, unit: .mm) { values })
        guard case .fraction(let initialFraction) = draft.section.position else {
            return XCTFail("Percentage must preview the current world section as a fraction.")
        }
        XCTAssertEqual(initialFraction, 5.825 / 16, accuracy: 1e-9)

        typealias Selection = ShopDrawingLayoutDraft.SavedSelection
        let documentID = history.current.package.manifest.documentId
        let plateSelection = Selection(documentID: documentID, bodyID: stock.id, layout: layout)
        var bodyDrafts = ShopDrawingDrafts()
        bodyDrafts.store(draft, coordinate: nil, for: plateSelection)
        let otherSelection = Selection(documentID: documentID, bodyID: CADID(), layout: nil)
        var otherDraft = bodyDrafts.restore(otherSelection, displayUnit: .mm).layout
        otherDraft.selectSectionPositionMode(.coordinate, bounds: bounds, unit: .mm) { values }
        guard case .coordinate(let midpoint) = otherDraft.section.position else {
            return XCTFail("A different body cannot reuse the authored section.")
        }
        XCTAssertEqual(midpoint, 8, accuracy: 1e-9)

        draft = bodyDrafts.restore(plateSelection, displayUnit: .mm).layout
        draft.setSectionPercentage(initialFraction)
        draft.selectSectionPositionMode(.coordinate, bounds: bounds, unit: .mm) { values }
        XCTAssertEqual(draft.section.position, .coordinateFormula(formula))
        XCTAssertEqual(draft.section.authoringUnit(displayUnit: .mm), .inch)
        XCTAssertTrue(try history.saveShopDrawing(draft.settings(for: stock.id)))
        let capturedLayout = try XCTUnwrap(history.current.package.manifest.shopDrawings.first)
        let capturedIDs = history.current.package.manifest.parameterIDsByName
        let captured = try formula.bindingParameters(to: capturedIDs)
        XCTAssertEqual(capturedLayout.sectionPosition, .coordinateFormula(captured))

        var moved = draft
        moved.selectSectionPositionMode(.percentage, bounds: bounds, unit: .mm) { values }
        moved.setSectionPercentage(0.75)
        moved.selectSectionPositionMode(.coordinate, bounds: bounds, unit: .mm) { values }
        guard case .coordinate(let movedCoordinate) = moved.section.position else {
            return XCTFail("Editing Percentage must leave the coordinate at the adjusted position.")
        }
        XCTAssertEqual(movedCoordinate, 12, accuracy: 1e-9)

        var axisChanged = draft
        axisChanged.selectSectionPositionMode(.percentage, bounds: bounds, unit: .mm) { values }
        axisChanged.selectSectionAxis(.x, bounds: bounds)
        axisChanged.selectSectionPositionMode(.coordinate, bounds: bounds, unit: .mm) { values }
        XCTAssertEqual(axisChanged.section.axis, .x)
        guard case .coordinate = axisChanged.section.position else {
            return XCTFail("A formula paused on Z cannot be applied to the X section.")
        }

        var savedPercentage = draft
        savedPercentage.selectSectionPositionMode(.percentage, bounds: bounds, unit: .mm) { values }
        XCTAssertEqual(try savedPercentage.settings(for: stock.id).sectionPosition, .fraction(initialFraction))
        savedPercentage.discardPausedWorldPosition()
        savedPercentage.selectSectionPositionMode(.coordinate, bounds: bounds, unit: .mm) { values }
        guard case .coordinate(let converted) = savedPercentage.section.position else {
            return XCTFail("Saving Percentage must retain its placement instead of the earlier formula.")
        }
        XCTAssertEqual(converted, 5.825, accuracy: 1e-9)
        let usage = try history.current.package.manifest.parameterUsage()
        XCTAssertEqual(usage["section_bias"]?.drawings.map(\.id), [stock.id])
        XCTAssertEqual(usage["section_bias"]?.features, [])
        try await verify(history.current, coordinate: 5.825, height: 16, unit: .mm)

        package = history.current.package
        package.manifest.displayLengthUnit = .cm
        package.manifest.setParameters([try parameter("plate_height", millimeters: 24),
                                        try parameter("section_bias", millimeters: 1)])
        try history.commit(try await history.prepare(package))
        XCTAssertEqual(history.current.package.manifest.shopDrawings, [capturedLayout])
        try await verify(history.current, coordinate: 9.825, height: 24, unit: .cm)
        history.undo()
        try await verify(history.current, coordinate: 5.825, height: 16, unit: .mm)
        history.redo()

        let restoredBounds = try firstBody(in: history.current).scene.properties
        draft.selectSectionPositionMode(.percentage, bounds: restoredBounds, unit: .cm) {
            try history.current.package.manifest.parameterValues()
        }
        package = history.current.package
        try package.manifest.renameParameter("plate_height", to: "stock_height")
        package.manifest.setParameters((package.manifest.parameters ?? []) + [try parameter("plate_height", millimeters: 12)])
        try history.commit(try await history.prepare(package))
        let renamed = try ParameterFormula("stock_height / 2 - 0.125 + section_bias", unit: .inch, locale: authoringLocale)
            .bindingParameters(to: history.current.package.manifest.parameterIDsByName)
        XCTAssertEqual(renamed.parameterBindings?["stock_height"], capturedIDs["plate_height"])
        let historicalLabel = try await ShopDrawingSheet.prepare(for: firstBody(in: history.current),
                                                                 sectionPosition: capturedLayout.sectionPosition,
                                                                 in: history.current, geometry: service)
        XCTAssertEqual(try XCTUnwrap(historicalLabel.sectionCoordinate), 9.825, accuracy: 1e-9)
        let renamedLayout = try ShopDrawingSettings(bodyID: stock.id, sectionPosition: .coordinateFormula(renamed),
                                                    sectionReversed: true, titleBlock: titleBlock)
        let renamedSelection = Selection(documentID: documentID, bodyID: stock.id, layout: renamedLayout)
        XCTAssertFalse(draft.reconcile(from: plateSelection, to: renamedSelection, displayUnit: .cm))
        draft.selectSectionPositionMode(.coordinate, bounds: restoredBounds, unit: .cm) {
            try history.current.package.manifest.parameterValues()
        }
        XCTAssertEqual(draft.section.position, .coordinateFormula(renamed))
        let reopened = try await roundTrip(history, named: "Named Section.maccad")
        XCTAssertEqual(reopened.package.manifest.shopDrawings, [renamedLayout])
        XCTAssertEqual(reopened.package.manifest.features[index].expressions.first?.formula.text, "stock_height")
        try await verify(reopened, coordinate: 9.825, height: 24, unit: .cm)

        package = history.current.package
        package.manifest.setParameters([try parameter("stock_height", millimeters: 24),
                                        try parameter("section_bias", millimeters: 50)])
        try history.commit(try await history.prepare(package))
        assertValid(history.current, extrusion.id)
        let outside = try await prepare(history.current)
        XCTAssertNil(outside.sectionCoordinate)
        XCTAssertNil(outside.sectionMesh)
        XCTAssertEqual(try XCTUnwrap(outside.evaluatedSectionCoordinate), 58.825, accuracy: 1e-9)
        let outsideIssue = try XCTUnwrap(outside.sectionPositionIssue)
        XCTAssertTrue(outsideIssue.contains("world Z coordinate"), outsideIssue)
        XCTAssertEqual(try ShopDrawingPDF.render(outside).issues, [outsideIssue])

        package = history.current.package
        package.manifest.setParameters([try parameter("stock_height", millimeters: 24)])
        try history.commit(try await history.prepare(package))
        let missing = try await roundTrip(history, named: "Section With Missing Parameter.maccad")
        assertValid(missing, extrusion.id)
        XCTAssertEqual(missing.package.manifest.shopDrawings, [renamedLayout])
        let partial = try await prepare(missing)
        XCTAssertNil(partial.sectionCoordinate)
        XCTAssertNil(partial.evaluatedSectionCoordinate)
        XCTAssertNil(partial.sectionMesh)
        let missingIssue = try XCTUnwrap(partial.sectionPositionIssue)
        XCTAssertTrue(missingIssue.contains("section_bias"), missingIssue)
        XCTAssertEqual(try ShopDrawingPDF.render(partial).issues, [missingIssue])

        history.open(missing)
        draft = ShopDrawingLayoutDraft(layout: renamedLayout)
        draft.selectSectionPositionMode(.percentage, bounds: restoredBounds, unit: .cm) { position in
            try position.coordinate(in: history.current.package.manifest)
        }
        XCTAssertEqual(draft.section.position, .fraction(0.5))
        draft.selectSectionPositionMode(.coordinate, bounds: restoredBounds, unit: .cm) {
            try history.current.package.manifest.parameterValues()
        }
        XCTAssertEqual(draft.section.position, .coordinateFormula(renamed))
        draft.paperSize = .letter
        let savedWithMissingSection = try draft.settings(for: stock.id)
        XCTAssertTrue(try history.saveShopDrawing(savedWithMissingSection))
        let edited = try await roundTrip(history, named: "Saved Layout With Missing Section.maccad")
        XCTAssertEqual(edited.package.manifest.shopDrawings, [savedWithMissingSection])
        XCTAssertEqual(savedWithMissingSection.sectionPosition, .coordinateFormula(renamed))
        XCTAssertEqual(savedWithMissingSection.paperSize, .letter)
        let editedSheet = try await prepare(edited)
        XCTAssertEqual(try ShopDrawingPDF.render(editedSheet, paperSize: .letter).issues, [missingIssue])

        package = history.current.package
        package.manifest.setParameters([try parameter("stock_height", millimeters: 24),
                                        try parameter("section_bias", millimeters: 2)])
        try history.commit(try await history.prepare(package))
        XCTAssertNotEqual(history.current.package.manifest.parameterIdentity(named: "section_bias"), capturedIDs["section_bias"])
        let replacement = try await prepare(history.current)
        XCTAssertNil(replacement.sectionCoordinate)
        XCTAssertEqual(replacement.sectionPositionIssue, missingIssue)

        let repairedFormula = try ParameterFormula(renamed.text, unit: renamed.lengthUnit, locale: authoringLocale)
            .bindingParameters(to: history.current.package.manifest.parameterIDsByName)
        draft.section.position = .coordinateFormula(repairedFormula)
        XCTAssertTrue(try history.saveShopDrawing(draft.settings(for: stock.id)))
        let repaired = try await prepare(history.current)
        XCTAssertEqual(try XCTUnwrap(repaired.sectionCoordinate), 10.825, accuracy: 1e-9)
        XCTAssertTrue(try ShopDrawingPDF.render(repaired).issues.isEmpty)
    }

    private static func topFace(of body: EvaluatedBody, at height: Double, geometry: GeometryService) async throws
        -> (key: String, frame: SketchFrame) {
        try await planarFace(of: body, geometry: geometry) { $0.normal.z > 0.9 && abs($0.origin.z - height) < 1e-5 }
    }

    private static func planarFace(of body: EvaluatedBody, geometry: GeometryService,
                                   matching: @Sendable (SketchFrame) -> Bool) async throws -> (key: String, frame: SketchFrame) {
        let mesh = body.scene.mesh
        for key in mesh.planarFaceKeys.sorted().compactMap({ mesh.faceReferences[$0] }) {
            let frame = try await geometry.frame(of: key, on: body.scene.solid)
            if matching(frame) { return (key, frame) }
        }
        throw SketchError.invalid("The stock has no matching planar face.")
    }

}

extension CutWorkflowTests {
    @MainActor func testArcSlotCutReplaysAMajorSweepAcrossZeroWithoutChangingTheStockIdentity() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 80), thickness: 8)
        func dimensions(_ r: Int, _ width: Int, _ start: Int, _ sweep: Int) throws -> [DocumentParameter] {
            try [.init(name: "path_radius", kind: .length, formula: .init("\(r) mm", unit: .mm)),
                 .init(name: "slot_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                 .init(name: "clocking", kind: .angle, formula: .init("\(start) deg", unit: .mm)),
                 .init(name: "travel_arc", kind: .angle, formula: .init("\(sweep) deg", unit: .mm))]
        }
        try await setParameters(dimensions(20, 6, 25, 90), in: history)
        var draft = SketchDraft()
        let ids = try draft.positionedArcSlot(center: Point2(40, 40), pathRadius: 20, radius: 3,
                                              startAngle: 25 * .pi / 180, sweep: .pi / 2)
        let bindings = [(ids.pathRadius, "path_radius"), (ids.radius, "slot_width / 2"),
                        (ids.startAngle, "clocking"), (ids.sweep, "travel_arc")]
        let sketch = Feature(.sketch(.init(frame: .init(.xy), draft: draft)), inputs: [.datum(.xy)],
                             expressions: try bindings.map { .init(field: .sketchDimension(.scalar($0.0)),
                                                                   formula: try .init($0.1, unit: .mm)) })
        try await append([sketch], to: history)
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(sketch.id), .target(stock.version)], to: history)
        let original = try firstBody(in: history)
        XCTAssertEqual(original.scene.properties.volume, (6400 - 69 * .pi) * 8, accuracy: 1e-4)
        try await setParameters(dimensions(23, 8, 315, 205), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Arc Slot.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.version.featureId, cut.id)
        let area = 23 * 8 * (205 * Double.pi / 180) + 16 * Double.pi
        XCTAssertEqual(body.scene.properties.volume, (6400 - area) * 8, accuracy: 1e-4)
        let solved = try XCTUnwrap(saved.sketches[sketch.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.entities.map(\.id), draft.entities.map(\.id))
        let caps = solved.sketch.entities.compactMap { item -> Point2? in
            guard !item.construction, case .arc(let center, let r, _, _) = item.curve,
                  abs(r - 4) < 1e-6 else { return nil }
            return center
        }
        XCTAssertEqual(caps.count, 2)
        for angle in [315.0, 520.0] {
            let a = angle * .pi / 180
            let center = Point2(40, 40) + 23 * Point2(cos(a), sin(a))
            XCTAssertTrue(caps.contains { simd_distance($0, center) < 1e-6 })
        }
    }
}

extension CutWorkflowTests {
    @MainActor func testDimensionedArcKeepsTheSweptTubeThroughRadiusAndTravelEdits() async throws {
        let history = makeHistory()
        func drivers(_ r: Int, _ turn: Int) throws -> [DocumentParameter] {
            try [.init(name: "turn_radius", kind: .length, formula: .init("\(r) mm", unit: .mm)),
                 .init(name: "turn_angle", kind: .angle, formula: .init("\(turn) deg", unit: .mm))]
        }
        try await setParameters(drivers(22, 90), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned Arc", in: doc).first, .dimensionedArc)
        doc.addDimensionedArc(centerX: .init(value: 7), centerY: .init(value: -4),
                              radius: try .init(value: 22, formula: .init("turn_radius", unit: .mm)),
                              startAngle: .init(value: 3 * .pi / 2),
                              sweep: try .init(value: .pi / 2, formula: .init("turn_angle", unit: .mm)))
        try await waitUntil { !doc.isSolvingSketchDraft }
        let sketch = try XCTUnwrap(doc.sketch)
        XCTAssertEqual(sketch.status, .fullyConstrained)
        XCTAssertEqual(sketch.dimensionFormulas.count, 2)
        let path = sketch.draft.entities.filter(\.contributesToProfile)
        XCTAssertEqual(path.count, 1)
        let arc = try XCTUnwrap(path.first)
        await doc.finishSketchAndWait()
        let route = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let frame = try SketchFrame.perpendicularToPath(arc.curve, at: .start, in: .init(.xy))
        let section = Feature(.sketch(.init(frame: frame, draft: .circleDraft(.zero, radius: 3))),
                              inputs: [.pathNormal(route.id, arc.id, .start)])
        try await append(section, to: history)
        let sweep = try await add(.sweep(.init(pathEntityIds: [arc.id], wallThickness: 1)),
                                  inputs: [.profile(section.id), .profile(route.id)], to: history)
        let original = try firstBody(in: history)
        try await setParameters(drivers(32, 270), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Angle driven guide.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, original.id)
        XCTAssertEqual(body.version.featureId, sweep.id)
        XCTAssertEqual(body.scene.properties.volume, 5 * Double.pi * 32 * 1.5 * Double.pi, accuracy: 1e-4)
        let moved = try XCTUnwrap(saved.sketches[section.id])
        XCTAssertEqual(simd_distance(moved.frame.origin, SIMD3(7, -36, 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(saved.sketches[route.id]?.solution.status, .fullyConstrained)
    }

    @MainActor func testArcSlotPrecisionCommandBindsWidthAndLeavesTheSketchIntactAfterOverlap() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "clear_width", kind: .length, formula: try .init("6 mm", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned Arc Slot", in: doc).first, .dimensionedArcSlot)
        func insert(_ degrees: Double) throws {
            doc.addDimensionedArcSlot(centerX: .init(value: 10), centerY: .init(value: 15), pathRadius: .init(value: 20),
                                       width: .init(value: 6, formula: try .init("clear_width", unit: .mm)),
                                       startAngle: .init(value: .pi / 6), sweep: .init(value: degrees * .pi / 180))
        }
        try insert(105)
        try await waitUntil { !doc.isSolvingSketchDraft }
        let sketch = try XCTUnwrap(doc.sketch)
        XCTAssertEqual(sketch.status, .fullyConstrained)
        XCTAssertEqual(sketch.dimensionFormulas.count, 1)
        let arcs = sketch.draft.entities.filter(\.contributesToProfile)
        XCTAssertEqual(arcs.count, 4)
        let radii = arcs.compactMap(\.curve.radius).sorted()
        XCTAssertEqual(radii.count, 4)
        for (actual, expected) in zip(radii, [3.0, 3, 17, 23]) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
        try insert(355)
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertNotNil(doc.error)
        XCTAssertEqual(doc.sketch?.draft, sketch.draft)
        XCTAssertEqual(doc.sketch?.dimensionFormulas, sketch.dimensionFormulas)
    }
}

extension CutWorkflowTests {
    @MainActor func testTBonePocketCommandKeepsSideReliefsAndDrivenCutterThroughCut() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(72, 42), thickness: 5)
        func cutter(_ diameter: Int) throws -> [DocumentParameter] {
            try [.init(name: "bit", kind: .length, formula: .init("\(diameter) mm", unit: .mm))]
        }
        try await setParameters(cutter(4), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("T-Bone Pocket", in: doc).defaultCommand)
        XCTAssertEqual(command, .tBonePocket)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .tBonePocket)
        let diameter = try SketchDimensionInput("bit", kind: .length, unit: .mm, parameters: doc.parameterValues)
        for axis in SketchDraft.SlotAxis.allCases {
            let centered = axis == .horizontal
            doc.addDogbonePocket(anchorX: .init(value: centered ? 18 : 44), anchorY: .init(value: centered ? 21 : 12),
                                 placement: centered ? .center : .lowerLeft, width: .init(value: 18), height: .init(value: 16),
                                 cutterDiameter: diameter, tBoneAxis: axis)
            try await waitUntil { !doc.isSolvingSketchDraft }
        }
        let session = try XCTUnwrap(doc.sketch)
        let pockets = session.draft.dimensionedTBoneRectangles()
        XCTAssertEqual(pockets.count, 2)
        XCTAssertTrue(session.draft.dimensionedDogboneRectangles().isEmpty)
        XCTAssertEqual(session.dimensionFormulas.count, 2)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        try await add(.extrude(.init(distance: 5, mode: .cut, extent: .throughAll)),
                      inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(cutter(6), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "T-bone fixture.maccad")
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedTBoneRectangles(), pockets)
        let tips = solved.sketch.entities.compactMap { edge -> Point2? in
            guard edge.contributesToProfile, case .arc(let center, let radius, let start, let sweep) = edge.curve else { return nil }
            let angle = start + sweep / 2
            return center + radius * Point2(cos(angle), sin(angle))
        }
        let expected = [Point2(6, 16), Point2(30, 16), Point2(6, 26), Point2(30, 26),
                        Point2(47, 9), Point2(59, 9), Point2(47, 31), Point2(59, 31)]
        XCTAssertEqual(tips.count, expected.count)
        for tip in expected { XCTAssertTrue(tips.contains { simd_distance($0, tip) < 1e-6 }) }
        let pocketArea = 18.0 * 16 + 2 * Double.pi * 9
        XCTAssertEqual(try firstBody(in: saved).scene.properties.volume, (72 * 42 - 2 * pocketArea) * 5, accuracy: 1e-5)
    }

    @MainActor func testDogbonePocketCommandKeepsNominalSizeAndCutterLinkedThroughCutAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(50, 40), thickness: 5)
        func dimensions(_ width: Int, _ height: Int, _ cutter: Int) throws -> [DocumentParameter] {
            try [("tab_width", width), ("tab_height", height), ("cutter_dia", cutter)]
                .map { try DocumentParameter(name: $0.0, kind: .length, formula: .init("\($0.1) mm", unit: .mm)) }
        }
        try await setParameters(dimensions(22, 14, 4), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("corner relief", in: doc).defaultCommand)
        XCTAssertEqual(command, .dogbonePocket)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .dogbonePocket)
        func driver(_ name: String) throws -> SketchDimensionInput {
            try SketchDimensionInput(name, kind: .length, unit: .mm, parameters: doc.parameterValues)
        }
        try doc.addDogbonePocket(anchorX: .init(value: 25), anchorY: .init(value: 20), placement: .center,
                                 width: driver("tab_width"), height: driver("tab_height"), cutterDiameter: driver("cutter_dia"))
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let pocket = try XCTUnwrap(session.draft.dimensionedDogboneRectangles().first)
        XCTAssertEqual(session.status, .fullyConstrained)
        XCTAssertEqual(session.dimensionFormulas.count, 3)
        XCTAssertEqual(doc.sketchTools.selection.compactMap(\.entityId), pocket.edgeIDs)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 5, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(dimensions(26, 16, 8), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Dogbone fixture.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.version.featureId, cut.id)
        // Each semicircle replaces a right triangle with legs of length sqrt(2) times the cutter radius.
        let opening = 26.0 * 16 + 64 * (Double.pi / 2 - 1)
        XCTAssertEqual(body.scene.properties.volume, (2000 - opening) * 5, accuracy: 1e-5)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedDogboneRectangles(), [pocket])
        let corners = solved.sketch.entities.compactMap { edge -> Point2? in
            guard edge.contributesToProfile, case .arc(let center, let r, let start, let sweep) = edge.curve else { return nil }
            XCTAssertEqual(r, 4, accuracy: 1e-6)
            let middle = start + sweep / 2
            return center + r * Point2(cos(middle), sin(middle))
        }
        XCTAssertEqual(corners.count, 4)
        for corner in [Point2(12, 12), Point2(38, 12), Point2(38, 28), Point2(12, 28)] {
            XCTAssertTrue(corners.contains { simd_distance($0, corner) < 1e-6 })
        }
    }

    @MainActor func testAngledRoundedRectangleCommandKeepsTheVirtualCornerThroughAThroughCut() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 60), thickness: 5)
        func dimensions(_ degrees: Int, _ radius: Int) throws -> [DocumentParameter] {
            try [.init(name: "port_angle", kind: .angle, formula: .init("\(degrees) deg", unit: .mm)),
                 .init(name: "port_radius", kind: .length, formula: .init("\(radius) mm", unit: .mm))]
        }
        try await setParameters(dimensions(330, 1), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Angled Rounded Rectangle", in: doc).first, .angledRoundedRectangle)
        doc.addDimensionedRoundedRectangle(anchorX: .init(value: 30), anchorY: .init(value: 30), placement: .lowerLeft,
                                           width: .init(value: 20), height: .init(value: 10),
                                           radius: try .init(value: 1, formula: .init("port_radius", unit: .mm)),
                                           angle: try .init(value: 11 * .pi / 6, formula: .init("port_angle", unit: .mm)))
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertEqual(doc.sketch?.status, .fullyConstrained)
        XCTAssertEqual(doc.sketch?.dimensionFormulas.count, 2)
        // The extrema of a rotated rounded outline fall on the corner arcs.
        let preview = SketchInspector.rectangleSpans(width: 20, height: 10, radius: 1, angle: 11 * .pi / 6)
        let corners = try XCTUnwrap(doc.sketch).draft.entities.compactMap { edge -> Point2? in
            guard edge.contributesToProfile, case .arc(let center, _, _, _) = edge.curve else { return nil }
            return center
        }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        XCTAssertEqual(preview.x, try XCTUnwrap(xs.max()) - XCTUnwrap(xs.min()) + 2, accuracy: 1e-6)
        XCTAssertEqual(preview.y, try XCTUnwrap(ys.max()) - XCTUnwrap(ys.min()) + 2, accuracy: 1e-6)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        _ = try await add(.extrude(.init(distance: 5, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(dimensions(90, 3), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Port.maccad")
        let body = try firstBody(in: saved)
        let opening = 200 - 9 * (4 - Double.pi)
        XCTAssertEqual(body.scene.properties.volume, (3600 - opening) * 5, accuracy: 1e-5)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        let centers = solved.sketch.entities.compactMap { edge -> Point2? in
            guard edge.contributesToProfile, case .arc(let center, let radius, _, _) = edge.curve else { return nil }
            XCTAssertEqual(radius, 3, accuracy: 1e-6)
            return center
        }
        XCTAssertEqual(centers.count, 4)
        for corner in [Point2(27, 33), Point2(27, 47), Point2(23, 33), Point2(23, 47)] {
            XCTAssertTrue(centers.contains { simd_distance($0, corner) < 1e-6 })
        }
    }

    @MainActor func testPolygonCircleLoftShowsAlignedCorrespondenceThroughIntermediateCircles() async throws {
        let history = makeHistory()
        func hexagon(at z: Double, angle: Double = .pi / 6) throws -> Feature {
            var profile = SketchDraft()
            try profile.positionedRegularPolygon(center: .zero, radius: 12, sides: 6, angle: angle)
            return Feature.sketch(profile, offset: z)
        }
        let inlet = try hexagon(at: 0), outlet = try hexagon(at: 40)
        let circle = Feature.sketch(.circleDraft(Point2(2, 0), radius: 8), offset: 20)
        let rotated = try hexagon(at: 40, angle: .pi / 12)
        let square = try Feature.rectSketch(Point2(-6, -6), Point2(6, 6))
        let squareRail = Feature.sketch(SketchDraft(entities: [
            SketchEntity(.spline(start: Point2(6, 0), control1: Point2(8, 6), control2: Point2(9, 14), end: Point2(10, 20)))
        ]), on: .xz)
        let flat = 12 * cos(Double.pi / 6)
        func rail(from x: Double, through mid: Double, bulge: Double, returnX: Double) -> [SketchEntity] {
            [
                SketchEntity(.spline(start: Point2(x, 0), control1: Point2(bulge, 6), control2: Point2(bulge, 14), end: Point2(mid, 20))),
                SketchEntity(.spline(start: Point2(mid, 20), control1: Point2(returnX, 26), control2: Point2(returnX, 34), end: Point2(x, 40)))
            ]
        }
        let chain = Feature.sketch(SketchDraft(entities: rail(from: flat, through: 10, bulge: 17, returnX: 12)), on: .xz)
        let pair = Feature.sketch(SketchDraft(entities: rail(from: flat, through: 10, bulge: 17, returnX: 12)
                                            + rail(from: -flat, through: -6, bulge: -16, returnX: -12)), on: .xz)
        try await edit(history) { $0.manifest.features = [inlet, outlet, rotated, squareRail, chain, pair, square, circle] }
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        XCTAssertEqual(CommandSearch.Command.search("polygon to circle", in: doc).defaultCommand, .modeling(.loft))
        doc.beginCommand(.loft)
        func hint() throws -> Int? {
            doc.polygonCircleLoftSides(in: try XCTUnwrap(doc.command))
        }
        doc.changeCommand { $0.loftProfiles = [square.id, circle.id]; $0.loftGuide = squareRail.id }
        XCTAssertNil(try hint(), "A square uses the existing guided rectangle transition.")
        doc.setLoftProfile(inlet.id, at: 0)
        XCTAssertEqual(try hint(), 6)
        await doc.previewAndWait()
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.path], "The guide still starts at the square’s flat.")
        doc.changeCommand { $0.loftGuide = nil }
        XCTAssertEqual(try hint(), 6)
        doc.setLoftProfile(rotated.id, at: 1)
        doc.addLoftSection()
        XCTAssertNil(try hint())
        doc.setLoftProfile(circle.id, at: 1)
        XCTAssertNil(try hint(), "A circular section cannot bridge two different vertex directions.")
        doc.setLoftProfile(outlet.id, at: 2)
        doc.changeCommand { $0.loftGuide = chain.id }
        XCTAssertEqual(try hint(), 6)
        doc.setLoftHollow(true)
        await doc.previewAndAssert()
        // At t = 0.5 the first spline bows past X = 15, beyond every original rim.
        XCTAssertGreaterThan(try doc.firstPreviewBody().scene.properties.maximum.x, 15)
        doc.applyPreview()
        doc.editSelected()
        XCTAssertEqual(doc.command?.loftProfiles, [inlet.id, circle.id, outlet.id])
        XCTAssertEqual(doc.command?.loftGuide, chain.id)
        XCTAssertEqual(try hint(), 6)
        // One rail translates each rim. Pairing the opposite flat with the other
        // end of the 16 mm diameter expands both sides independently.
        XCTAssertTrue(doc.isLoftRail(pair.id))
        doc.changeCommand { $0.loftGuide = pair.id }
        XCTAssertEqual(try hint(), 6)
        await doc.previewAndAssert()
        let paired = try doc.firstPreviewBody().scene.properties
        XCTAssertLessThan(paired.minimum.x, -13)
        XCTAssertGreaterThan(paired.maximum.x, 15)
    }

    @MainActor func testTwistedPolygonLoftShowsTheShortestTurnAtEachStationAndFlagsHalfPitch() async throws {
        let history = makeHistory()
        let rectangle = try Feature.rectSketch(Point2(-12, -6), Point2(12, 6))
        let squares = try [5.0, 25.0, 140.0].enumerated().map { index, degrees in
            var draft = SketchDraft()
            try draft.positionedRegularPolygon(center: .zero, radius: 12, sides: 4, angle: degrees * .pi / 180)
            return Feature.sketch(draft, offset: Double(index) * 20)
        }
        try await edit(history) { $0.manifest.features = [rectangle] + squares }
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.loft)
        func turns() throws -> SceneDocument.PolygonLoftTurns? {
            doc.polygonLoftTurns(in: try XCTUnwrap(doc.command))
        }
        doc.setLoftProfile(rectangle.id, at: 0)
        XCTAssertNil(try turns())
        doc.setLoftProfile(squares[0].id, at: 0)
        let tie = try XCTUnwrap(turns())
        XCTAssertEqual(tie.sides, 4)
        XCTAssertTrue(tie.isAmbiguous(at: 0))
        await doc.previewAndWait()
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.profile])

        doc.addLoftSection()
        XCTAssertNil(try turns())
        doc.setLoftProfile(squares[1].id, at: 1)
        let resolved = try XCTUnwrap(turns())
        XCTAssertEqual(resolved.radians[0], 20 * .pi / 180, accuracy: 1e-8)
        XCTAssertEqual(resolved.radians[1], 25 * .pi / 180, accuracy: 1e-8)
        var guided = try XCTUnwrap(doc.command)
        guided.loftGuide = rectangle.id
        XCTAssertNil(doc.polygonLoftTurns(in: guided))
        await doc.previewAndAssert()
        let filled = try doc.firstPreviewBody()
        doc.setLoftHollow(true)
        doc.reverseLoftSections()
        await doc.previewAndAssert()
        let hollow = try doc.firstPreviewBody()
        XCTAssertLessThan(hollow.scene.properties.volume, filled.scene.properties.volume)
        doc.applyPreview()
        doc.editSelected()
        let reversed = try XCTUnwrap(turns())
        XCTAssertEqual(reversed.radians[0], -25 * .pi / 180, accuracy: 1e-8)
        XCTAssertEqual(reversed.radians[1], -20 * .pi / 180, accuracy: 1e-8)
    }

    @MainActor func testVertexAnglePolygonCommandKeepsItsFirstVertexLinkedAfterReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func drivers(_ width: Int, _ angle: Int) throws -> [DocumentParameter] {
            try [.init(name: "across_flats", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                 .init(name: "socket_turn", kind: .angle, formula: .init("\(angle) deg", unit: .mm))]
        }
        try await setParameters(drivers(12, 330), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.search("regular polygon", in: doc).defaultCommand, .regularPolygon)
        let command = try XCTUnwrap(CommandSearch.Command.search("vertex angle", in: doc).defaultCommand)
        XCTAssertEqual(command, .angledPolygon)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .angledPolygon)
        let width = try SketchDimensionInput("across_flats", kind: .length, unit: .mm, parameters: doc.parameterValues)
        let turn = try SketchDimensionInput("socket_turn", kind: .angle, unit: .mm, parameters: doc.parameterValues)
        doc.addRegularPolygon(centerX: .init(value: 20), centerY: .init(value: 20),
                              radius: try width.divided(by: 2 * cos(.pi / 6)), sides: 6, direction: .vertexAngle(turn))
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let polygon = try XCTUnwrap(session.draft.angledRegularPolygons().first)
        XCTAssertEqual(session.status, .fullyConstrained)
        XCTAssertEqual(doc.sketchTools.selection.compactMap(\.entityId), polygon.edgeIDs)
        let angle = try XCTUnwrap(polygon.angle)
        XCTAssertEqual(session.dimensionFormulas[.scalar(angle)]?.text, "socket_turn")
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        _ = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(drivers(16, 15), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Angled socket.maccad")
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.sketch.angledRegularPolygons(), [polygon])
        let first = try XCTUnwrap(solved.sketch.entities.first { $0.id == polygon.edgeIDs.first }?.curve.point(.start))
        let expected = Point2(20, 20) + (16 / sqrt(3.0)) * Point2(cos(.pi / 12), sin(.pi / 12))
        XCTAssertLessThan(simd_distance(first, expected), 1e-6)
        XCTAssertEqual(try firstBody(in: saved).scene.properties.volume, (1600 - 128 * sqrt(3.0)) * 8, accuracy: 1e-5)
    }

    @MainActor func testAngledRectangleCommandRotatesTheCutAroundTheSameCenterAfterReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func angle(_ degrees: Int) throws -> [DocumentParameter] {
            try [.init(name: "blade_angle", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }
        try await setParameters(angle(30), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("angled rectangle", in: doc).first, .angledRectangle)
        doc.addDimensionedRectangle(anchorX: .init(value: 20), anchorY: .init(value: 20), placement: .center,
                                    width: .init(value: 22), height: .init(value: 6),
                                    angle: try .init(value: .pi / 6, formula: .init("blade_angle", unit: .mm)))
        try await waitUntil { !doc.isSolvingSketchDraft }
        let draft = try XCTUnwrap(doc.sketch)
        XCTAssertEqual(draft.status, .fullyConstrained)
        XCTAssertEqual(draft.dimensionFormulas.count, 1)
        let edges = draft.draft.entities.filter(\.contributesToProfile).map(\.id)
        XCTAssertEqual(edges.count, 4)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        _ = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                          inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(angle(270), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Louver.maccad")
        XCTAssertEqual(try firstBody(in: saved).scene.properties.volume, (1600 - 22 * 6) * 8.0, accuracy: 1e-5)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        let sides = solved.sketch.entities.filter(\.contributesToProfile)
        XCTAssertEqual(sides.map(\.id), edges)
        guard case .line(let a, let b) = try XCTUnwrap(sides.first).curve else { return XCTFail("Expected a width edge.") }
        XCTAssertLessThan(simd_distance(a, Point2(17, 31)), 1e-6)
        XCTAssertLessThan(simd_distance(b, Point2(17, 9)), 1e-6)
    }

    @MainActor func testIndexedSplinedShaftCommandKeepsTheToothAngleLinkedThroughCutAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func index(_ degrees: Int) throws -> [DocumentParameter] {
            try [.init(name: "tooth_index", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }
        try await setParameters(index(350), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("tooth angle", in: doc).defaultCommand)
        XCTAssertEqual(command, .indexedSplinedShaft)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .indexedSplinedShaft)
        let turn = try SketchDimensionInput("tooth_index", kind: .angle, unit: .mm, parameters: doc.parameterValues)
        doc.addDimensionedSplinedShaft(centerX: .init(value: 20), centerY: .init(value: 20),
                                      rootRadius: .init(value: 12), tipRadius: .init(value: 15),
                                      width: .init(value: 4), teeth: 8, angle: turn)
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let spline = try XCTUnwrap(session.draft.dimensionedSplinedShafts().first)
        let angle = try XCTUnwrap(spline.angle)
        XCTAssertEqual(session.dimensionFormulas[.scalar(angle)]?.text, "tooth_index")
        let edges = session.draft.entities.filter(\.contributesToProfile).map(\.id)
        XCTAssertEqual(doc.sketchTools.selection.compactMap(\.entityId), edges)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(index(12), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Indexed hub.maccad")
        XCTAssertEqual(try firstBody(in: saved).version.featureId, cut.id)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedSplinedShafts(), [spline])
        let boundary = solved.sketch.entities.filter(\.contributesToProfile)
        XCTAssertEqual(boundary.map(\.id), edges)
        guard case .line(let a, let b) = try XCTUnwrap(boundary.first).curve else { return XCTFail("Expected a tooth flank.") }
        let expected = Point2(cos(.pi / 15), sin(.pi / 15))
        XCTAssertLessThan(simd_distance(simd_normalize(b - a), expected), 1e-6)
    }

    @MainActor func testSplinedBoreResizesEveryToothThroughCutAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func dimensions(_ root: Int, _ tip: Int, _ width: Int) throws -> [DocumentParameter] {
            try [.init(name: "spline_root", kind: .length, formula: .init("\(root) mm", unit: .mm)),
                 .init(name: "spline_tip", kind: .length, formula: .init("\(tip) mm", unit: .mm)),
                 .init(name: "tooth_width", kind: .length, formula: .init("\(width) mm", unit: .mm))]
        }
        try await setParameters(dimensions(12, 15, 4), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned Splined Shaft", in: doc).first, .dimensionedSplinedShaft)
        doc.addDimensionedSplinedShaft(centerX: .init(value: 20), centerY: .init(value: 20),
                                        rootRadius: try .init(value: 12, formula: .init("spline_root", unit: .mm)),
                                        tipRadius: try .init(value: 15, formula: .init("spline_tip", unit: .mm)),
                                        width: try .init(value: 4, formula: .init("tooth_width", unit: .mm)), teeth: 8)
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertEqual(doc.sketch?.status, .fullyConstrained)
        XCTAssertEqual(doc.sketch?.dimensionFormulas.count, 3)
        XCTAssertNil(try XCTUnwrap(doc.sketch?.draft.dimensionedSplinedShafts().first).angle)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(dimensions(11, 17, 6), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Splined hub.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.version.featureId, cut.id)
        // Integrate the positive half of each circle over a strip of width 6.
        func strip(_ radius: Double) -> Double {
            3 * sqrt(radius * radius - 9) + radius * radius * asin(3 / radius)
        }
        let area = 121 * Double.pi + 8 * (strip(17) - strip(11))
        XCTAssertEqual(body.scene.properties.volume, (1600 - area) * 8, accuracy: 1e-4)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.entities.filter(\.contributesToProfile).count, 32)
    }

    @MainActor func testDimensionedKeyholeKeepsMountingDimensionsThroughEditsAndCut() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(60, 40), thickness: 6)
        func drivers(x: Int, y: Int, diameter: Int, width: Int, spacing: Int) throws -> [DocumentParameter] {
            try [("head_x", x), ("head_y", y), ("head_size", diameter), ("neck_width", width), ("mount_pitch", spacing)]
                .map { try DocumentParameter(name: $0.0, kind: .length, formula: .init("\($0.1) mm", unit: .mm)) }
        }
        try await setParameters(drivers(x: 16, y: 18, diameter: 12, width: 6, spacing: 15), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("mounting slot", in: doc).defaultCommand)
        XCTAssertEqual(command, .dimensionedKeyhole)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .dimensionedKeyhole)
        func driver(_ name: String) throws -> SketchDimensionInput {
            try SketchDimensionInput(name, kind: .length, unit: .mm, parameters: doc.parameterValues)
        }
        try doc.addDimensionedKeyhole(centerX: driver("head_x"), centerY: driver("head_y"), diameter: driver("head_size"),
                                       width: driver("neck_width"), centerDistance: driver("mount_pitch"), side: .right)
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let keyhole = try XCTUnwrap(session.draft.dimensionedKeyholes().first)
        XCTAssertEqual(session.status, .fullyConstrained)
        XCTAssertEqual(session.dimensionFormulas.count, 5)
        var neck = try XCTUnwrap(session.draft.constraints.first { $0.id == keyhole.width })
        neck.value = .scalar(7)
        doc.replaceSketchConstraint(neck.id, with: neck, scrubbing: true)
        try await waitUntil { !doc.isSolvingSketchDraft }
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 6, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(drivers(x: 20, y: 22, diameter: 14, width: 7, spacing: 20), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Mounting slot.maccad")
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedKeyholes(), [keyhole])
        let arcs = solved.sketch.entities.filter { $0.contributesToProfile && $0.curve.kind == .arc }
        let centers = arcs.compactMap { $0.curve.point(.center) }.sorted { $0.x < $1.x }
        XCTAssertEqual(centers.count, 2)
        XCTAssertEqual(simd_distance(try XCTUnwrap(centers.first), Point2(20, 22)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(try XCTUnwrap(centers.last), Point2(40, 22)), 0, accuracy: 1e-6)
        // The scrub adds 1 mm to the linked neck width, so the final round end has radius 4.
        let chordX = sqrt(49.0 - 16)
        let opening = 49 * Double.pi - 49 * asin(4.0 / 7) - 4 * chordX + 8 * 20 + 8 * Double.pi
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.version.featureId, cut.id)
        XCTAssertEqual(body.scene.properties.volume, (2400 - opening) * 6, accuracy: 1e-4)
    }

    @MainActor func testDimensionedBeltDrivesOutsideThinWallAfterPulleyEditsAndReopen() async throws {
        let history = makeHistory()
        func drivers(x: Int, y: Int, first: Int, second: Int, spacing: Int) throws -> [DocumentParameter] {
            try [("drive_x", x), ("drive_y", y), ("drive_size", first), ("idler_size", second), ("shaft_spacing", spacing)]
                .map { try DocumentParameter(name: $0.0, kind: .length, formula: .init("\($0.1) mm", unit: .mm)) }
        }
        try await setParameters(drivers(x: 0, y: 0, first: 40, second: 24, spacing: 60), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("belt drive", in: doc).defaultCommand)
        XCTAssertEqual(command, .dimensionedBelt)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .dimensionedBelt)
        func driver(_ name: String) throws -> SketchDimensionInput {
            try SketchDimensionInput(name, kind: .length, unit: .mm, parameters: doc.parameterValues)
        }
        try doc.addDimensionedBelt(centerX: driver("drive_x"), centerY: driver("drive_y"),
                                    firstDiameter: driver("drive_size"), secondDiameter: driver("idler_size"),
                                    centerDistance: driver("shaft_spacing"), side: .top)
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let belt = try XCTUnwrap(session.draft.dimensionedBelts().first)
        XCTAssertEqual(session.status, .fullyConstrained)
        XCTAssertEqual(session.dimensionFormulas.count, 5)
        var reach = try XCTUnwrap(session.draft.constraints.first { $0.id == belt.centerDistance })
        reach.value = .scalar(64)
        doc.replaceSketchConstraint(reach.id, with: reach, scrubbing: true)
        try await waitUntil { !doc.isSolvingSketchDraft }
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let solid = try await add(.extrude(.init(distance: 10, thinWallThickness: 2, thinWallPlacement: .outside)),
                                  inputs: [.profile(profile.id)], to: history)
        // The idler now has the longer wrap. The scrub adds 4 mm to the linked spacing.
        try await setParameters(drivers(x: 12, y: -4, first: 28, second: 50, spacing: 76), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Belt drive.maccad")
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedBelts(), [belt])
        let centers = solved.sketch.entities.filter { $0.contributesToProfile && $0.curve.kind == .arc }
            .compactMap { $0.curve.point(.center) }.sorted { $0.y < $1.y }
        XCTAssertEqual(simd_distance(try XCTUnwrap(centers.first), Point2(12, -4)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(try XCTUnwrap(centers.last), Point2(12, 76)), 0, accuracy: 1e-6)
        let path = try SketchDraft.beltPathLength(firstRadius: 14, secondRadius: 25, centerDistance: 80)
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.version.featureId, solid.id)
        // The outside offset adds a full circle of stock to the two tangent runs and wraps.
        XCTAssertEqual(body.scene.properties.volume, (2 * path + 4 * Double.pi) * 10, accuracy: 1e-4)
    }

    @MainActor func testAngledKeywayCommandKeepsTheFloorLinkedThroughCutAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func phase(_ degrees: Int) throws -> [DocumentParameter] {
            try [.init(name: "key_phase", kind: .angle, formula: .init("\(degrees) deg", unit: .mm))]
        }
        try await setParameters(phase(30), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        let command = try XCTUnwrap(CommandSearch.Command.search("key angle", in: doc).defaultCommand)
        XCTAssertEqual(command, .angledKeyway)
        command.run(in: doc)
        XCTAssertEqual(doc.sketchTools.precisionInputRequest?.input, .angledKeyway)
        let turn = try SketchDimensionInput("key_phase + 15 deg", kind: .angle, unit: .mm, parameters: doc.parameterValues)
        doc.addDimensionedKeyway(centerX: .init(value: 20), centerY: .init(value: 20),
                                 diameter: .init(value: 20), width: .init(value: 6), offset: .init(value: 12), angle: turn)
        try await waitUntil { !doc.isSolvingSketchDraft }
        let session = try XCTUnwrap(doc.sketch)
        let key = try XCTUnwrap(session.draft.dimensionedKeyways().first)
        let angle = try XCTUnwrap(key.angle)
        XCTAssertEqual(session.dimensionFormulas[.scalar(angle)]?.text, "key_phase + 15 deg")
        let boundary = session.draft.entities.filter(\.contributesToProfile)
        XCTAssertEqual(doc.sketchTools.selection.compactMap(\.entityId), boundary.map(\.id))
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(phase(225), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Indexed keyway.maccad")
        XCTAssertEqual(try firstBody(in: saved).version.featureId, cut.id)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        XCTAssertEqual(solved.sketch.dimensionedKeyways(), [key])
        let floorID = try XCTUnwrap(boundary.dropFirst().first).id
        let floor = try XCTUnwrap(solved.sketch.entities.first { $0.id == floorID }?.curve.lineMidpoint)
        XCTAssertLessThan(simd_distance(floor, Point2(14, 20 - 6 * sqrt(3.0))), 1e-6)
    }

    @MainActor func testKeywayCommandKeepsBoreWidthAndFloorDrivenThroughCutAndReopen() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(40, 40), thickness: 8)
        func dimensions(_ diameter: Int, _ width: Int, _ offset: Int) throws -> [DocumentParameter] {
            try [.init(name: "bore_size", kind: .length, formula: .init("\(diameter) mm", unit: .mm)),
                 .init(name: "key_width", kind: .length, formula: .init("\(width) mm", unit: .mm)),
                 .init(name: "floor_offset", kind: .length, formula: .init("\(offset) mm", unit: .mm))]
        }
        try await setParameters(dimensions(20, 6, 12), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned Keyway", in: doc).first, .dimensionedKeyway)
        doc.addDimensionedKeyway(centerX: .init(value: 20), centerY: .init(value: 20),
                                 diameter: try .init(value: 20, formula: .init("bore_size", unit: .mm)),
                                 width: try .init(value: 6, formula: .init("key_width", unit: .mm)),
                                 offset: try .init(value: 12, formula: .init("floor_offset", unit: .mm)), side: .right)
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertEqual(doc.sketch?.status, .fullyConstrained)
        XCTAssertEqual(doc.sketch?.dimensionFormulas.count, 3)
        XCTAssertNil(try XCTUnwrap(doc.sketch?.draft.dimensionedKeyways().first).angle)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(dimensions(24, 8, 15), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Keyed hub.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.version.featureId, cut.id)
        // Replace the circular segment beyond the 8 mm chord with the keyway rectangle.
        let chordX = sqrt(144.0 - 16)
        let removed = 144 * Double.pi + 8 * 15 - 4 * chordX - 144 * asin(4.0 / 12)
        XCTAssertEqual(body.scene.properties.volume, (1600 - removed) * 8, accuracy: 1e-4)
        let solved = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        XCTAssertEqual(solved.status, .fullyConstrained)
        let rightmost = solved.sketch.entities.filter(\.contributesToProfile).compactMap { $0.curve.point(.start)?.x }.max()
        XCTAssertEqual(try XCTUnwrap(rightmost), 35, accuracy: 1e-6)
    }

    @MainActor func testShaftProfileCommandCutsADoubleFlatAndKeepsItsDriversAcrossEdits() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        func sizes(_ diameter: Int, _ flat: Int) throws -> [DocumentParameter] {
            try [.init(name: "shaft_size", kind: .length, formula: .init("\(diameter) mm", unit: .mm)),
                 .init(name: "shaft_flat", kind: .length, formula: .init("\(flat) mm", unit: .mm))]
        }
        try await setParameters(sizes(20, 8), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.showSketch()
        XCTAssertEqual(CommandSearch.Command.matching("Dimensioned D Shaft", in: doc).first, .dimensionedShaft)
        doc.addDimensionedShaft(centerX: .init(value: 30), centerY: .init(value: 20),
                                diameter: try .init(value: 20, formula: .init("shaft_size", unit: .mm)),
                                flatOffset: try .init(value: 8, formula: .init("shaft_flat", unit: .mm)),
                                flat: .right, doubleFlat: true)
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertEqual(doc.sketch?.status, .fullyConstrained)
        XCTAssertEqual(doc.sketch?.dimensionFormulas.count, 2)
        await doc.finishSketchAndWait()
        let profile = try XCTUnwrap(doc.part.package.manifest.features.last)
        history.open(try await history.prepareOpen(doc.part.package))
        let cut = try await add(.extrude(.init(distance: 8, mode: .cut, extent: .throughAll)),
                                inputs: [.profile(profile.id), .target(stock.version)], to: history)
        try await setParameters(sizes(24, 5), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Double flat bore.maccad")
        let body = try firstBody(in: saved)
        XCTAssertEqual(body.id, stock.id)
        XCTAssertEqual(body.version.featureId, cut.id)
        let area = 2 * (5 * sqrt(119.0) + 144 * asin(5.0 / 12.0))
        XCTAssertEqual(body.scene.properties.volume, (2400 - area) * 8, accuracy: 0.0001)
        let section = try XCTUnwrap(saved.sketches[profile.id]?.solution)
        let flatX = section.sketch.entities.compactMap { edge -> Double? in
            guard edge.contributesToProfile, case .line(let a, let b) = edge.curve else { return nil }
            XCTAssertEqual(a.x, b.x, accuracy: 1e-6)
            return a.x
        }.sorted()
        XCTAssertEqual(flatX.count, 2)
        XCTAssertEqual(try XCTUnwrap(flatX.first), 25, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(flatX.last), 35, accuracy: 1e-6)
    }
}
