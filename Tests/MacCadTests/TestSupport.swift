import AppKit
import Foundation
import ImageIO
import os
import QuartzCore
import simd
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence
import MacCadSketch

extension XCTestCase {
    var testResources: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true) }
    var geometry: GeometryService { GeometryService(resources: testResources) }
    var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)
    }
    var repoRoot: URL { fixtures.deletingLastPathComponent().deletingLastPathComponent() }
    var examplesDirectory: URL { repoRoot.appendingPathComponent("Examples", isDirectory: true) }
    func exampleURL(_ name: String) -> URL {
        examplesDirectory.appendingPathComponent(name.hasSuffix(".maccad") ? name : "\(name).maccad")
    }
    func copyExample(_ name: String, to directory: URL? = nil, as fileName: String? = nil) throws -> URL {
        let source = exampleURL(name)
        let target = try (directory ?? temporaryFolder()).appendingPathComponent(fileName ?? source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
    @MainActor func openExampleDocument(_ name: String, geometry: GeometryService? = nil, assertNoError: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> (document: SceneDocument, url: URL) {
        let folder = try temporaryFolder(), url = try copyExample(name, to: folder)
        return (try await openDocument(at: url, geometry: geometry, recoveryRoot: folder, assertNoError: assertNoError, file: file, line: line), url)
    }
    func jsonRoundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
    func roundTripDraft(_ draft: SketchDraft) throws -> SketchDraft {
        SketchDraft(entities: try jsonRoundTrip(draft.entities), constraints: try jsonRoundTrip(draft.constraints))
    }
    func solveConstrained(_ draft: SketchDraft, file: StaticString = #filePath, line: UInt = #line) throws -> SketchSolution {
        let solved = try SketchSolver().solve(draft)
        XCTAssertEqual(solved.status, .fullyConstrained, file: file, line: line)
        XCTAssertEqual(solved.degreesOfFreedom, 0, file: file, line: line)
        return solved
    }
    func docParam(_ name: String, _ kind: ParameterKind = .length, _ formula: String, unit: LengthUnit = .mm) throws -> DocumentParameter {
        try DocumentParameter(name: name, kind: kind, formula: ParameterFormula(formula, unit: unit))
    }
    func featureExpr(_ field: ModelInputError.Field, _ formula: String, unit: LengthUnit = .mm) throws -> FeatureExpression {
        try FeatureExpression(field: field, formula: ParameterFormula(formula, unit: unit))
    }
    func makeLoft(_ profiles: [CADID], guide: CADID? = nil, hollow: String? = nil, unit: LengthUnit = .mm) throws -> Feature {
        var cmd = ModelCommand(kind: .loft, amount: hollow ?? ""); cmd.loftProfiles = profiles; cmd.loftGuide = guide; cmd.loftHollow = hollow != nil
        return try cmd.feature(unit: unit)
    }
    @MainActor func addHole(on stock: EvaluatedBody, at point: SIMD3<Double>, diameter: Double, depth: HoleParameters.Depth = .throughAll, entrance: HoleParameters.Entrance = .standard, pattern: CutPattern? = nil, in history: PartHistory, geometry: GeometryService? = nil, name: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> Feature {
        let face = try await stock.topFace(at: point.z, geometry: geometry ?? self.geometry), offset = point - face.frame.origin
        let center = Point2(simd_dot(offset, face.frame.xDirection), simd_dot(offset, face.frame.yDirection))
        let hole = try HoleParameters(frame: face.frame, center: center, diameter: diameter, depth: depth, entrance: entrance, pattern: pattern)
        return try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, face.key)], name: name, to: history, file: file, line: line)
    }
    func temporaryFolder() throws -> URL {
        let url = try TestScratch.directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    @MainActor func makeHistory(geometry: GeometryService? = nil) -> PartHistory { PartHistory(evaluator: PartEvaluator(geometry: geometry ?? self.geometry)) }
    @MainActor func append(_ feature: Feature, to history: PartHistory, checkDownstream: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws {
        var package = history.current.package
        package.manifest.features.append(feature)
        let candidate = try await history.prepare(package, editing: feature.id)
        if checkDownstream { XCTAssertTrue(candidate.downstreamProblems.isEmpty, file: file, line: line) }
        try history.commit(candidate)
    }
    @MainActor func append(_ features: [Feature], to history: PartHistory, checkDownstream: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws {
        for feature in features { try await append(feature, to: history, checkDownstream: checkDownstream, file: file, line: line) }
    }
    @MainActor @discardableResult func add(_ feature: Feature, to history: PartHistory, checkDownstream: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> Feature {
        try await append(feature, to: history, checkDownstream: checkDownstream, file: file, line: line); return feature
    }
    @MainActor @discardableResult func add(_ parameters: Feature.Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(), enabled: Bool = true, outputs: [FeatureOutput] = [], expressions: [FeatureExpression] = [], to history: PartHistory, checkDownstream: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> Feature {
        try await add(Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled, outputs: outputs, expressions: expressions), to: history, checkDownstream: checkDownstream, file: file, line: line)
    }
    @MainActor @discardableResult func addBody(_ parameters: Feature.Parameters, inputs: [FeatureInput], name: String? = nil, id: CADID = CADID(), enabled: Bool = true, outputs: [FeatureOutput] = [], expressions: [FeatureExpression] = [], to history: PartHistory, checkDownstream: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> (EvaluatedBody, Feature) {
        let feature = try await add(parameters, inputs: inputs, name: name, id: id, enabled: enabled, outputs: outputs, expressions: expressions, to: history, checkDownstream: checkDownstream, file: file, line: line)
        return (try firstBody(in: history, file: file, line: line), feature)
    }
    @MainActor func addImportedBody(_ solid: Solid, name: String, fileName: String? = nil, rgba: [Double]? = nil, to history: PartHistory, geometry: GeometryService? = nil) async throws -> (BodyVersion, Feature) {
        let source = ImportedPart(bodyId: CADID(), partKey: name, payload: CADID(), rgba: rgba)
        let bytes = try await (geometry ?? self.geometry).encodeBRep(solid)
        let key = Provenance.imported(partKey: source.partKey, instancePath: source.instancePath, slot: source.bodySlot)
        let feature = Feature(.importSTEP(fileName ?? "\(name).step", [source]), inputs: [], outputs: [FeatureOutput(source.bodyId, .create, key)])
        try await edit(history, editing: feature.id) {
            $0.manifest.features.append(feature); $0.manifest.bodies.append(BodyRecord(id: source.bodyId, name: name))
            $0.manifest.payloads.append(PayloadRecord(path: source.payloadPath, bytes: bytes)); $0.geometry[source.payloadPath] = bytes
        }
        return (BodyVersion(source.bodyId, feature.id), feature)
    }
    @MainActor func prepareEdit(_ history: PartHistory, editing: CADID? = nil, deletingOrSuppressing: CADID? = nil, _ mutate: (inout PartPackage) throws -> Void) async throws -> PartHistory.Candidate {
        var package = history.current.package; try mutate(&package)
        return try await history.prepare(package, editing: editing, deletingOrSuppressing: deletingOrSuppressing)
    }
    @MainActor @discardableResult func edit(_ history: PartHistory, editing: CADID? = nil, deletingOrSuppressing: CADID? = nil, checkDownstream: Bool = false, file: StaticString = #filePath, line: UInt = #line, _ mutate: (inout PartPackage) throws -> Void) async throws -> PartHistory.Candidate {
        let candidate = try await prepareEdit(history, editing: editing, deletingOrSuppressing: deletingOrSuppressing, mutate)
        if checkDownstream { XCTAssertTrue(candidate.downstreamProblems.isEmpty, file: file, line: line) }
        try history.commit(candidate); return candidate
    }
    @MainActor func prepareFeatureEdit(_ id: CADID, in history: PartHistory, deletingOrSuppressing: CADID? = nil, file: StaticString = #filePath, line: UInt = #line, _ mutate: (inout Feature) throws -> Void) async throws -> PartHistory.Candidate {
        try await prepareEdit(history, editing: deletingOrSuppressing == nil ? id : nil, deletingOrSuppressing: deletingOrSuppressing) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == id }, file: file, line: line)
            try mutate(&package.manifest.features[index])
        }
    }
    @MainActor @discardableResult func editFeature(_ id: CADID, in history: PartHistory, checkDownstream: Bool = false, file: StaticString = #filePath, line: UInt = #line, _ mutate: (inout Feature) throws -> Void) async throws -> PartHistory.Candidate {
        let candidate = try await prepareFeatureEdit(id, in: history, file: file, line: line, mutate)
        if checkDownstream { XCTAssertTrue(candidate.downstreamProblems.isEmpty, file: file, line: line) }
        try history.commit(candidate); return candidate
    }
    @MainActor func setParameters(_ parameters: [DocumentParameter], in history: PartHistory, checkDownstream: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await edit(history, checkDownstream: checkDownstream, file: file, line: line) { $0.manifest.setParameters(parameters) }
    }
    @MainActor @discardableResult func makeStock(in history: PartHistory, size: Point2 = Point2(60, 40), origin: Point2 = .zero, thickness: Double, direction: ExtrudeParameters.Direction = .normal, plane: DatumPlane = .xy, dimensioned: Bool = false, file: StaticString = #filePath, line: UInt = #line) async throws -> (EvaluatedBody, Feature) {
        let sketch = try await add(Feature.rectSketch(origin, origin + size, on: plane, dimensioned: dimensioned), to: history, file: file, line: line)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: thickness, direction: direction), to: history, file: file, line: line)
        return (try firstBody(in: history, file: file, line: line), extrusion)
    }
    @MainActor func makeStockHistory(size: Point2 = Point2(60, 40), origin: Point2 = .zero, thickness: Double, direction: ExtrudeParameters.Direction = .normal, plane: DatumPlane = .xy, dimensioned: Bool = false, geometry: GeometryService? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> (history: PartHistory, stock: EvaluatedBody, extrusion: Feature) {
        let history = makeHistory(geometry: geometry)
        let (stock, extrusion) = try await makeStock(in: history, size: size, origin: origin, thickness: thickness, direction: direction, plane: plane, dimensioned: dimensioned, file: file, line: line)
        return (history, stock, extrusion)
    }
    func firstBody(in evaluation: PartEvaluation, file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody { try XCTUnwrap(evaluation.bodies.first, file: file, line: line) }
    @MainActor func firstBody(in history: PartHistory, file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody { try firstBody(in: history.current, file: file, line: line) }
    func bodyFor(_ featureID: CADID, in evaluation: PartEvaluation, file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody {
        try XCTUnwrap(evaluation.bodies.first { $0.version.featureId == featureID }, file: file, line: line)
    }
    @MainActor func bodyFor(_ featureID: CADID, in history: PartHistory, file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody {
        try bodyFor(featureID, in: history.current, file: file, line: line)
    }
    @MainActor func roundTrip(_ history: PartHistory, to file: URL) async throws -> PartEvaluation {
        _ = try await NativePackage.save(history.current.package, to: file); return try await history.prepareOpen(NativePackage.open(file))
    }
    @MainActor func roundTrip(_ history: PartHistory, in directory: URL? = nil, named name: String = "Part.maccad") async throws -> PartEvaluation {
        try await roundTrip(history, to: try (directory ?? temporaryFolder()).appendingPathComponent(name))
    }
    func roundTripSTEP(_ solid: Solid, in directory: URL? = nil, named name: String = "Part.step", geometry: GeometryService? = nil, isolation: isolated (any Actor)? = #isolation) async throws -> Solid {
        let service = geometry ?? self.geometry; let url = try (directory ?? temporaryFolder()).appendingPathComponent(name)
        try await service.writeSTEP(solid, to: url); return try await service.readSTEP(url)
    }
    @MainActor func assertDiscardRecovery(_ document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async {
        let discarded = await document.discardRecovery()
        XCTAssertTrue(discarded, document.error ?? "The test document could not discard recovery data.", file: file, line: line)
    }
    @MainActor func makeDocument(geometry: GeometryService? = nil, recoveryRoot: URL? = nil) throws -> SceneDocument {
        SceneDocument(geometry: geometry ?? self.geometry, recoveryRoot: try recoveryRoot ?? temporaryFolder())
    }
    @MainActor func openDocument(copyOf package: PartPackage, claim: RecoveryStore.Claim? = nil, geometry: GeometryService? = nil, recoveryRoot: URL? = nil, assertNoError: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> SceneDocument {
        let document = try makeDocument(geometry: geometry, recoveryRoot: recoveryRoot)
        await document.openCopy(package, claim: claim).value
        if assertNoError { XCTAssertNil(document.error, file: file, line: line) }
        return document
    }
    @MainActor func openDocument(at url: URL, replacing: Bool = false, geometry: GeometryService? = nil, recoveryRoot: URL? = nil, assertNoError: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> SceneDocument {
        let document = try makeDocument(geometry: geometry, recoveryRoot: recoveryRoot)
        await document.openPart(url, replacing: replacing).value
        if assertNoError { XCTAssertNil(document.error, file: file, line: line) }
        return document
    }
    @MainActor func openSTEPDocument(at url: URL, asNewDocument: Bool = false, geometry: GeometryService? = nil, recoveryRoot: URL? = nil) async throws -> SceneDocument {
        let document = try makeDocument(geometry: geometry, recoveryRoot: recoveryRoot)
        await document.openSTEP(url, asNewDocument: asNewDocument).value
        return document
    }
    @MainActor func saveAndOpenDocument(_ history: PartHistory, in directory: URL? = nil, named name: String = "Part.maccad", geometry: GeometryService? = nil, assertNoError: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> SceneDocument {
        let folder = try directory ?? temporaryFolder(); let url = folder.appendingPathComponent(name)
        _ = try await NativePackage.save(history.current.package, to: url)
        return try await openDocument(at: url, geometry: geometry, recoveryRoot: folder, assertNoError: assertNoError, file: file, line: line)
    }
    @MainActor func saveAndReopenDocument(_ document: SceneDocument, in directory: URL? = nil, named name: String = "Part.maccad", geometry: GeometryService? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> (document: SceneDocument, url: URL) {
        let folder = try directory ?? temporaryFolder(); let url = folder.appendingPathComponent(name)
        await document.saveAndAssert(to: url, file: file, line: line)
        return (try await openDocument(at: url, geometry: geometry, recoveryRoot: folder, file: file, line: line), url)
    }
    @MainActor func reopenSaved(_ document: SceneDocument, in directory: URL? = nil, named name: String = "Part.maccad") async throws {
        let file = try (directory ?? temporaryFolder()).appendingPathComponent(name)
        _ = try await NativePackage.save(document.part.package, to: file); await document.openPart(file).value
    }
    @MainActor func waitUntil(iterations: Int = 200, interval: Duration? = nil, _ condition: () -> Bool) async throws {
        if let interval { for _ in 0..<iterations where !condition() { try await Task.sleep(for: interval) }; return }
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .milliseconds(max(iterations * 5, 1000)))
        var delay = 1
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8) }
    }
    @MainActor func waitForWorker(_ document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async { await document.waitUntilIdle(file: file, line: line) }
    func pngData(for image: CGImage, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), file: file, line: line)
    }
    func writePNG(_ image: CGImage, to url: URL, file: StaticString = #filePath, line: UInt = #line) throws { try pngData(for: image, file: file, line: line).write(to: url, options: .atomic) }
    func writePNG(_ image: CGImage, toPath path: String, file: StaticString = #filePath, line: UInt = #line) throws { try writePNG(image, to: URL(fileURLWithPath: path), file: file, line: line) }
    @MainActor func captureSketchWorkspace(_ document: SceneDocument, toPath path: String) async throws {
        let window = MacCadWindow(contentRect: NSRect(x: 80, y: 100, width: 1_100, height: 690),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.sceneDocument = document
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: WorkspaceView.testing(document))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        document.fit()
        try await Task.sleep(for: .milliseconds(160))
        try host.writePNG(toPath: path)
    }
    func unzip(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self), file: file, line: line)
        return output
    }
    @MainActor func makeDocumentWindow(_ document: SceneDocument, attachWorkspace: Bool = false) -> DocumentWindow {
        DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil }, attachWorkspace: attachWorkspace)
    }
    @MainActor func hostViewport(_ document: SceneDocument, size: CGSize = CGSize(width: 720, height: 420), styleMask: NSWindow.StyleMask = [.borderless], origin: CGPoint = .zero, orderFront: Bool = false) throws -> (window: NSWindow, viewport: DrawableViewport) {
        let frame = NSRect(origin: origin, size: size), viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = viewport
        viewport.frame = NSRect(origin: .zero, size: size); viewport.drawableSize = size
        if orderFront { window.orderFrontRegardless() }
        return (window, viewport)
    }
    @MainActor func hostView(_ view: NSView, size: CGSize, styleMask: NSWindow.StyleMask = [.titled], dark: Bool = true, hidden: Bool = false) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: styleMask, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = view
        if dark { window.appearance = NSAppearance(named: .darkAqua) }
        if hidden { window.ignoresMouseEvents = true; window.alphaValue = 0; window.orderBack(nil) } else { window.orderFrontRegardless() }
        return window
    }
    @MainActor func captureWindowWithViewport(_ window: NSWindow, viewport: DrawableViewport, model: CGImage, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        try captureHostWithViewport(try XCTUnwrap(window.contentView, file: file, line: line), viewport: viewport, model: model, file: file, line: line)
    }
    @MainActor func captureHostWithViewport(_ host: NSView, viewport: DrawableViewport, model: CGImage, file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        let slot = try XCTUnwrap(viewport.superview, file: file, line: line), replacement = NSImageView(frame: viewport.frame)
        replacement.imageScaling = .scaleAxesIndependently; replacement.image = NSImage(cgImage: model, size: viewport.bounds.size)
        slot.addSubview(replacement, positioned: .above, relativeTo: viewport); viewport.isHidden = true
        defer { replacement.removeFromSuperview(); viewport.isHidden = false }
        return try host.capturePNGData(file: file, line: line)
    }
    @MainActor func captureLiveViewportHost(_ host: NSView, document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async throws -> Data {
        host.layoutSubtreeIfNeeded()
        let viewport = try XCTUnwrap(document.solidViewport, file: file, line: line)
        viewport.update(increasedContrast: false, light: false)
        let model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
        return try captureHostWithViewport(host, viewport: viewport, model: model, file: file, line: line)
    }
    @MainActor func captureHiddenPanel<V: View>(_ view: V, size: CGSize? = nil, delay: Duration = .milliseconds(300), toPath path: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        let panel = hostView(host, size: size ?? host.fittingSize, dark: true, hidden: true)
        defer { panel.orderOut(nil) }
        try await Task.sleep(for: delay)
        try host.writePNG(toPath: path, file: file, line: line)
    }
    @MainActor func makeMouseEvent(_ type: NSEvent.EventType, at windowPoint: CGPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, timestamp: TimeInterval = 0, file: StaticString = #filePath, line: UInt = #line) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: windowPoint, modifierFlags: modifiers, timestamp: timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1), file: file, line: line)
    }
    func boxPlate(from low: Point2, to high: Point2, start: Double, thickness: Double, geometry: GeometryService? = nil, file: StaticString = #filePath, line: UInt = #line) async throws -> EvaluatedBody {
        let service = geometry ?? self.geometry
        let outputs = try await service.extrude(try .rectangle(low, high), frame: SketchFrame(.xy), start: start, distance: thickness)
        return EvaluatedBody(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: XCTUnwrap(outputs.first?.solid, file: file, line: line)))
    }
    func assertXY(_ actual: Point2, _ x: Double, _ y: Double, accuracy: Double = 1e-6, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, x, accuracy: accuracy, message, file: file, line: line); XCTAssertEqual(actual.y, y, accuracy: accuracy, message, file: file, line: line)
    }
    func assertXY(_ actual: SIMD3<Double>, _ x: Double, _ y: Double, accuracy: Double = 1e-6, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, x, accuracy: accuracy, message, file: file, line: line); XCTAssertEqual(actual.y, y, accuracy: accuracy, message, file: file, line: line)
    }
    func assertXY(_ actual: CGPoint, _ x: CGFloat, _ y: CGFloat, accuracy: CGFloat = 1e-4, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, x, accuracy: accuracy, message, file: file, line: line); XCTAssertEqual(actual.y, y, accuracy: accuracy, message, file: file, line: line)
    }
    func assertXY(_ actual: SIMD2<Float>, _ x: Float, _ y: Float, accuracy: Float = 1e-6, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, x, accuracy: accuracy, message, file: file, line: line); XCTAssertEqual(actual.y, y, accuracy: accuracy, message, file: file, line: line)
    }
    func assertXY(_ actual: SIMD4<Float>, _ x: Float, _ y: Float, accuracy: Float = 1e-6, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual.x, x, accuracy: accuracy, message, file: file, line: line); XCTAssertEqual(actual.y, y, accuracy: accuracy, message, file: file, line: line)
    }
    func assertVector(_ actual: SIMD3<Double>, _ expected: SIMD3<Double>, accuracy: Double = 1e-9, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for index in 0..<3 { XCTAssertEqual(actual[index], expected[index], accuracy: accuracy, message, file: file, line: line) }
    }
    func assertDistance(_ actual: SIMD3<Double>, _ expected: SIMD3<Double>, accuracy: Double = 1e-8, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(simd_distance(actual, expected), 0, accuracy: accuracy, message, file: file, line: line)
    }
    func assertDistance(_ actual: Point2, _ expected: Point2, accuracy: Double = 1e-8, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(simd_distance(actual, expected), 0, accuracy: accuracy, message, file: file, line: line)
    }
    @_disfavoredOverload func assertDistance(_ actual: SIMD3<Float>, _ expected: SIMD3<Float>, accuracy: Float = 1e-5, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(simd_distance(actual, expected), 0, accuracy: accuracy, message, file: file, line: line)
    }
    @_disfavoredOverload func assertDistance(_ actual: SIMD2<Float>, _ expected: SIMD2<Float>, accuracy: Float = 1e-5, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(simd_distance(actual, expected), 0, accuracy: accuracy, message, file: file, line: line)
    }
    func assertFrame(_ actual: SketchFrame, _ expected: SketchFrame, accuracy: Double = 1e-8, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        assertDistance(actual.origin, expected.origin, accuracy: accuracy, message, file: file, line: line)
        assertDistance(actual.xDirection, expected.xDirection, accuracy: accuracy, message, file: file, line: line)
        assertDistance(actual.yDirection, expected.yDirection, accuracy: accuracy, message, file: file, line: line)
        assertDistance(actual.normal, expected.normal, accuracy: accuracy, message, file: file, line: line)
    }
    func assertBounds(_ properties: SolidProperties, min minimum: SIMD3<Double>, max maximum: SIMD3<Double>, accuracy: Double = 1e-5, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        assertVector(properties.minimum, minimum, accuracy: accuracy, message, file: file, line: line); assertVector(properties.maximum, maximum, accuracy: accuracy, message, file: file, line: line)
    }
    func assertBoundsDistance(_ properties: SolidProperties, min minimum: SIMD3<Double>, max maximum: SIMD3<Double>, accuracy: Double = 1e-8, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        assertDistance(properties.minimum, minimum, accuracy: accuracy, message, file: file, line: line); assertDistance(properties.maximum, maximum, accuracy: accuracy, message, file: file, line: line)
    }
    func assertSolid(_ properties: SolidProperties, solidCount: Int = 1, volume: Double, min minimum: SIMD3<Double>? = nil, max maximum: SIMD3<Double>? = nil, volumeAccuracy: Double = 1e-5, boundsAccuracy: Double = 1e-5, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(properties.solidCount, solidCount, message, file: file, line: line)
        XCTAssertEqual(properties.volume, volume, accuracy: volumeAccuracy, message, file: file, line: line)
        if let minimum, let maximum { assertBounds(properties, min: minimum, max: maximum, accuracy: boundsAccuracy, message, file: file, line: line) }
    }
    func assertSolidDistance(_ properties: SolidProperties, solidCount: Int = 1, volume: Double, min minimum: SIMD3<Double>? = nil, max maximum: SIMD3<Double>? = nil, volumeAccuracy: Double = 1e-6, boundsAccuracy: Double = 1e-8, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(properties.solidCount, solidCount, message, file: file, line: line)
        XCTAssertEqual(properties.volume, volume, accuracy: volumeAccuracy, message, file: file, line: line)
        if let minimum, let maximum { assertBoundsDistance(properties, min: minimum, max: maximum, accuracy: boundsAccuracy, message, file: file, line: line) }
    }
    func assertRGBA(_ actual: [Double]?, _ expected: [Double], accuracy: Double = 0.002, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        let rgba = try XCTUnwrap(actual, message, file: file, line: line)
        XCTAssertEqual(rgba.count, expected.count, message, file: file, line: line)
        for (channel, reference) in zip(rgba, expected) { XCTAssertEqual(channel, reference, accuracy: accuracy, message, file: file, line: line) }
    }
    func assertValid(_ part: PartEvaluation, _ ids: CADID..., file: StaticString = #filePath, line: UInt = #line) {
        for id in ids { XCTAssertEqual(part.states[id], .valid, file: file, line: line) }
    }
    func assertBlocked(_ part: PartEvaluation, feature: CADID, fields: [ModelInputError.Field], downstream: [CADID] = [], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(part.states[feature]?.title, "Blocked", file: file, line: line)
        XCTAssertEqual(part.blockedInput(for: feature)?.fields, fields, file: file, line: line)
        for id in downstream { XCTAssertEqual(part.states[id]?.title, "Blocked", file: file, line: line) }
    }
    @MainActor func assertBodies(in document: SceneDocument, matching expected: [ExpectedBody], sortedByX: Bool = false, boundsAccuracy: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) throws {
        document.assertCleanImport(file: file, line: line)
        let records = document.part.package.manifest.bodies
        let pairs: [(EvaluatedBody, ExpectedBody)]
        if sortedByX {
            let bodies = document.part.bodies.sorted { $0.scene.properties.minimum.x < $1.scene.properties.minimum.x }
            XCTAssertEqual(bodies.count, expected.count, file: file, line: line)
            pairs = Array(zip(bodies, expected))
            for (body, ref) in pairs { XCTAssertEqual(try XCTUnwrap(records.first { $0.id == body.id }, file: file, line: line).name, ref.name, file: file, line: line) }
        } else {
            XCTAssertEqual(document.part.bodies.count, expected.count, file: file, line: line)
            XCTAssertEqual(Set(records.map(\.name)), Set(expected.map(\.name)), file: file, line: line)
            pairs = try expected.map { ref in
                let record = try XCTUnwrap(records.first { $0.name == ref.name }, ref.name, file: file, line: line)
                return (try XCTUnwrap(document.part.bodies.first { $0.id == record.id }, ref.name, file: file, line: line), ref)
            }
        }
        for (body, ref) in pairs {
            assertSolid(body.scene.properties, volume: ref.volume, min: ref.minimum, max: ref.maximum, volumeAccuracy: 1e-6, boundsAccuracy: boundsAccuracy, ref.name, file: file, line: line)
            if let rgba = ref.rgba { try assertRGBA(body.rgba, rgba, accuracy: 0.002, ref.name, file: file, line: line) }
            else if ref.expectNilRGBA { XCTAssertNil(body.rgba, "Different face styles do not define a body color.", file: file, line: line) }
        }
    }
    @MainActor func assertGeometryFailure(_ message: String = "Expected GeometryFailure.", file: StaticString = #filePath, line: UInt = #line, _ operation: @MainActor () async throws -> Void, verify: @MainActor (GeometryFailure) -> Void) async throws {
        do { try await operation(); XCTFail(message, file: file, line: line) } catch let failure as GeometryFailure { verify(failure) }
    }
    func expectGeometryFailure(_ message: String = "Expected GeometryFailure.", file: StaticString = #filePath, line: UInt = #line, _ operation: () async throws -> Void, verify: (GeometryFailure) -> Void) async throws {
        do { try await operation(); XCTFail(message, file: file, line: line) } catch let failure as GeometryFailure { verify(failure) }
    }
    @MainActor func assertFailure<E: Error>(_ type: E.Type, _ message: String = "Expected failure.", file: StaticString = #filePath, line: UInt = #line, _ operation: @MainActor () async throws -> Void, verify: @MainActor (E) -> Void) async throws {
        do { try await operation(); XCTFail(message, file: file, line: line) } catch let failure as E { verify(failure) }
    }
}

struct ExpectedBody {
    let name: String, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>, rgba: [Double]?, expectNilRGBA: Bool
    init(name: String, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>, rgba: [Double]? = nil, expectNilRGBA: Bool = false) {
        self.name = name; self.volume = volume; self.minimum = minimum; self.maximum = maximum; self.rgba = rgba; self.expectNilRGBA = expectNilRGBA
    }
}

extension SketchDraft {
    static func rectangle(_ a: Point2, _ b: Point2, dimensioned: Bool = false) throws -> SketchDraft { var d = SketchDraft(); try d.rectangle(a, b, dimensioned: dimensioned); return d }
    static func circle(center: Point2 = .zero, radius: Double, positioned: Bool = false) throws -> SketchDraft {
        var d = SketchDraft()
        if positioned { _ = try d.positionedCircle(center: center, radius: radius) } else { d.entities.append(SketchEntity(.circle(center: center, radius: radius))) }
        return d
    }
    static func circleDraft(_ center: Point2 = .zero, radius: Double) -> SketchDraft { SketchDraft(entities: [SketchEntity(.circle(center: center, radius: radius))]) }
    static func polygon(_ points: [Point2]) -> SketchDraft { SketchDraft(entities: points.indices.map { SketchEntity(.line(points[$0], points[($0 + 1) % points.count])) }) }
    mutating func setConstraints(_ updates: [CADID: SketchConstraint.Value]) {
        for i in constraints.indices { if let value = updates[constraints[i].id] { constraints[i].value = value } }
    }
}

extension PartHistory {
    @MainActor func reopen(_ package: PartPackage) async throws { open(try await prepareOpen(package)) }
}

extension Feature {
    static func sketch(_ draft: SketchDraft, on plane: DatumPlane = .xy, offset: Double = 0, angle: Double? = nil, name: String? = nil, pathAngle: Double? = nil, expressions: [FeatureExpression] = []) -> Feature {
        Feature(.sketch(.init(frame: SketchFrame(plane), draft: draft, planeOffset: offset, planeAngle: angle, pathAngle: pathAngle)), inputs: [.datum(plane)], name: name, expressions: expressions)
    }
    static func rectSketch(_ a: Point2 = .zero, _ b: Point2, on plane: DatumPlane = .xy, offset: Double = 0, dimensioned: Bool = false, name: String? = nil) throws -> Feature {
        try .sketch(.rectangle(a, b, dimensioned: dimensioned), on: plane, offset: offset, name: name)
    }
    static func extrude(_ profile: CADID, distance: Double, direction: ExtrudeParameters.Direction = .normal, mode: ExtrudeParameters.Mode = .newBody, extent: ExtrudeParameters.Extent = .distance, pattern: CutPattern? = nil, extraInputs: [FeatureInput] = [], name: String? = nil, thinWallThickness: Double? = nil, startOffset: Double? = nil, profileCurveIDs: [CADID]? = nil, expressions: [FeatureExpression] = []) -> Feature {
        Feature(.extrude(.init(distance: distance, direction: direction, mode: mode, extent: extent, pattern: pattern, thinWallThickness: thinWallThickness, startOffset: startOffset, profileCurveIDs: profileCurveIDs)), inputs: [.profile(profile)] + extraInputs, name: name, expressions: expressions)
    }
}

@MainActor
extension SceneDocument {
    func waitUntilIdle(file: StaticString = #filePath, line: UInt = #line) async {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(5)); var delay = 1
        while isWorking, clock.now < deadline { try? await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8) }
        XCTAssertFalse(isWorking, file: file, line: line)
    }
    func waitUntilSketchSolved(file: StaticString = #filePath, line: UInt = #line) async {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: .seconds(5)); var delay = 1
        while isSolvingSketchDraft, clock.now < deadline { try? await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8) }
        XCTAssertFalse(isSolvingSketchDraft, file: file, line: line)
    }
    @discardableResult func waitForMeasurement(timeout: Duration = .seconds(5)) async -> MeasurementState {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout); var delay = 1
        while (measurement == .ready || measurement == .working), clock.now < deadline { try? await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8) }
        return measurement
    }
    func waitForMeasurementReading(mode: MeasurementMode? = nil, timeout: Duration = .seconds(5), file: StaticString = #filePath, line: UInt = #line) async throws -> MeasurementReading {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout); var delay = 1
        while clock.now < deadline {
            if case .reading(let value) = measurement, mode == nil || value.mode == mode { return value }
            if case .failed(let message) = measurement { throw SketchError.invalid(message) }
            try await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8)
        }
        return try XCTUnwrap(nil, "Timed out waiting for measurement reading.", file: file, line: line)
    }
    func waitForMassProperties(timeout: Duration = .seconds(5), file: StaticString = #filePath, line: UInt = #line) async throws -> BodyMassProperties {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout); var delay = 1
        while clock.now < deadline {
            if case .massProperties(let value) = measurement { return value }
            if case .failed(let message) = measurement { throw SketchError.invalid(message) }
            try await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8)
        }
        return try XCTUnwrap(nil, "Timed out waiting for mass properties.", file: file, line: line)
    }
    func waitForClearance(timeout: Duration = .seconds(5), file: StaticString = #filePath, line: UInt = #line) async throws -> BodyClearance {
        let clock = ContinuousClock(), deadline = clock.now.advanced(by: timeout); var delay = 1
        while clock.now < deadline {
            if case .clearance(let value) = measurement { return value }
            if case .failed(let message) = measurement { throw SketchError.invalid(message) }
            try await Task.sleep(for: .milliseconds(delay)); delay = min(delay * 2, 8)
        }
        return try XCTUnwrap(nil, "Timed out waiting for clearance reading.", file: file, line: line)
    }
    func selectFace(_ body: EvaluatedBody, key: String, additive: Bool = false) { selectCurrent(.init(kind: .face, version: body.version, key: key), additive: additive) }
    func selectEdge(_ body: EvaluatedBody, key: String, additive: Bool = false) { selectCurrent(.init(kind: .edge, version: body.version, key: key), additive: additive) }
    func selectBody(_ body: EvaluatedBody, additive: Bool = false) { selectCurrent(.init(kind: .body, version: body.version, key: ""), additive: additive) }
    func previewSketchMoveAndAssert(file: StaticString = #filePath, line: UInt = #line) async {
        previewSketchMove(); await waitUntilIdle(file: file, line: line)
        XCTAssertTrue(canApplySketchMove, error ?? "", file: file, line: line)
    }
    func assertUndoRedoActive(_ bodyID: CADID, before: BodyVersion?, after: BodyVersion?, file: StaticString = #filePath, line: UInt = #line) {
        undo(); XCTAssertEqual(part.active[bodyID], before, file: file, line: line)
        redo(); XCTAssertEqual(part.active[bodyID], after, file: file, line: line)
    }
    func assertBlockedPreview(unchanged manifest: PartManifest, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(canApplyPreview, file: file, line: line)
        XCTAssertEqual(part.package.manifest, manifest, file: file, line: line)
    }
    func previewAndWait(file: StaticString = #filePath, line: UInt = #line) async { previewCommand(); await waitUntilIdle(file: file, line: line) }
    func previewAndAssert(file: StaticString = #filePath, line: UInt = #line) async {
        await previewAndWait(file: file, line: line); XCTAssertTrue(canApplyPreview, error ?? "", file: file, line: line)
    }
    func applyAndWait(file: StaticString = #filePath, line: UInt = #line) async {
        await previewAndWait(file: file, line: line); XCTAssertTrue(canApplyPreview, error ?? "", file: file, line: line); applyPreview()
    }
    func beginCommandAndWait(_ kind: ModelCommand.Kind, file: StaticString = #filePath, line: UInt = #line) async { beginCommand(kind); await waitUntilIdle(file: file, line: line) }
    func finishSketchAndWait(applying edits: [CADID: SketchDimensionEdit] = [:], planeOffset: SketchDimensionInput? = nil, file: StaticString = #filePath, line: UInt = #line) async {
        finishSketch(applying: edits, planeOffset: planeOffset); await waitUntilIdle(file: file, line: line)
    }
    func previewParametersAndWait(_ manifest: PartManifest, file: StaticString = #filePath, line: UInt = #line) async {
        previewParameterChanges(manifest); await waitUntilIdle(file: file, line: line)
    }
    func editFeature(_ id: CADID) { selectFeature(id); editSelected() }
    func beginCommand(_ kind: ModelCommand.Kind, _ change: (inout ModelCommand) -> Void) { beginCommand(kind); changeCommand(change) }
    func changeAndWait(_ change: (inout ModelCommand) -> Void, file: StaticString = #filePath, line: UInt = #line) async { changeCommand(change); await waitUntilIdle(file: file, line: line) }
    func changeAndAssertPreview(_ change: (inout ModelCommand) -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        await changeAndWait(change, file: file, line: line); XCTAssertTrue(canApplyPreview, error ?? "", file: file, line: line)
    }
    func changeAndApply(_ change: (inout ModelCommand) -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        await changeAndAssertPreview(change, file: file, line: line); applyPreview()
    }
    func previewCommand(_ change: (inout ModelCommand) -> Void, file: StaticString = #filePath, line: UInt = #line) async { changeCommand(change); await previewAndWait(file: file, line: line) }
    func applyCommand(_ change: (inout ModelCommand) -> Void, file: StaticString = #filePath, line: UInt = #line) async { changeCommand(change); await applyAndWait(file: file, line: line) }
    func editFeatureAndApply(_ id: CADID, file: StaticString = #filePath, line: UInt = #line, _ change: (inout ModelCommand) -> Void) async { editFeature(id); await applyCommand(change, file: file, line: line) }
    func editFeatureAndPreview(_ id: CADID, file: StaticString = #filePath, line: UInt = #line, _ change: (inout ModelCommand) -> Void) async { editFeature(id); await previewCommand(change, file: file, line: line) }
    func saveAndAssert(to url: URL, asCopy: Bool = false, replacingExisting: Bool = true, file: StaticString = #filePath, line: UInt = #line) async {
        let saved = await savePart(to: url, asCopy: asCopy, replacingExisting: replacingExisting).value
        XCTAssertTrue(saved, error ?? "", file: file, line: line)
    }
    func assertCleanImport(file: StaticString = #filePath, line: UInt = #line) { XCTAssertNil(error, file: file, line: line); XCTAssertTrue(importIssues.isEmpty, file: file, line: line) }
    func firstBody(file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody { try XCTUnwrap(part.bodies.first, file: file, line: line) }
    func firstPreviewBody(file: StaticString = #filePath, line: UInt = #line) throws -> EvaluatedBody { try XCTUnwrap(previewBodies.first, file: file, line: line) }
    func selectCurrent(_ pick: Pick?, additive: Bool = false) { select(pick, additive: additive, generation: viewportGeneration) }
    @discardableResult func showSketch(draft: SketchDraft = SketchDraft(), on plane: DatumPlane = .xy, solved: SketchSolution? = nil) -> SketchSession {
        let session = SketchSession(frame: SketchFrame(plane), support: .datum(plane), draft: solved?.sketch ?? draft, status: solved?.status, degreesOfFreedom: solved?.degreesOfFreedom)
        showSketch(session); return session
    }
}

extension DisplayMesh {
    var planarFaceReferenceKeys: [String] { planarFaceKeys.sorted().compactMap { faceReferences[$0] } }
    var cylindricalFaceReferenceKeys: [String] { cylindricalFaceKeys.sorted().compactMap { faceReferences[$0] } }
    func edgeKey(matching predicate: ([SIMD3<Double>]) -> Bool) throws -> String {
        for edge in edges where predicate(edgePoints[edge.points].map(worldPoint)) { if let key = edgeReferences[edge.key] { return key } }
        throw SketchError.invalid("Test edge has no unique provenance.")
    }
    func edgeKeys(matching predicate: ([SIMD3<Double>]) -> Bool) -> [String] { edges.compactMap { predicate(edgePoints[$0.points].map(worldPoint)) ? edgeReferences[$0.key] : nil } }
    func circularEdge(radius: Double? = nil, near center: SIMD3<Double>? = nil, z: Double? = nil, accuracy: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) throws -> CircularEdge {
        try XCTUnwrap(circularEdges.first { edge in
            if let radius, abs(edge.radius - radius) >= accuracy { return false }
            let world = worldPoint(edge.center)
            if let center, simd_distance(world, center) >= accuracy { return false }
            if let z, abs(world.z - z) >= accuracy { return false }
            return true
        }, file: file, line: line)
    }
    func circularEdgeKey(radius: Double? = nil, near center: SIMD3<Double>? = nil, z: Double? = nil, accuracy: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let edge = try circularEdge(radius: radius, near: center, z: z, accuracy: accuracy, file: file, line: line)
        return try XCTUnwrap(edgeReferences[edge.key], file: file, line: line)
    }
    func straightEdgeKey(from start: SIMD3<Double>, to end: SIMD3<Double>, accuracy: Double = 1e-7, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let edge = try XCTUnwrap(edges.first { edge in
            let pts = edgePoints[edge.points].map(worldPoint)
            guard edge.isStraight, let a = pts.first, let b = pts.last else { return false }
            return min(simd_distance(a, start) + simd_distance(b, end), simd_distance(a, end) + simd_distance(b, start)) < accuracy
        }, file: file, line: line)
        return try XCTUnwrap(edgeReferences[edge.key], file: file, line: line)
    }
}

extension EvaluatedBody {
    func planarFace(normal: SIMD3<Double>, offset: Double? = nil, geometry: GeometryService, accuracy: Double = 1e-8, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        for key in scene.mesh.planarFaceKeys.sorted().compactMap({ scene.mesh.faceReferences[$0] }) {
            let plane = try await geometry.plane(ofFace: key, on: scene.solid)
            guard simd_distance(plane.normal, normal) < accuracy else { continue }
            if let offset, abs(simd_dot(plane.origin, normal) - offset) >= accuracy { continue }
            return key
        }
        return try XCTUnwrap(nil, "No face matches the expected plane.", file: file, line: line)
    }
    func planarFaceFrame(geometry: GeometryService, matching: @Sendable (SketchFrame) -> Bool) async throws -> (key: String, frame: SketchFrame) {
        for key in scene.mesh.planarFaceKeys.sorted().compactMap({ scene.mesh.faceReferences[$0] }) {
            let frame = try await geometry.frame(of: key, on: scene.solid); if matching(frame) { return (key, frame) }
        }
        throw SketchError.invalid("The body has no matching planar face.")
    }
    func topFace(at height: Double, geometry: GeometryService) async throws -> (key: String, frame: SketchFrame) {
        try await planarFaceFrame(geometry: geometry) { $0.normal.z > 0.9 && abs($0.origin.z - height) < 1e-5 }
    }
    func planarFace(containing point: SIMD3<Double>, geometry: GeometryService) async throws -> (key: String, frame: SketchFrame) {
        for key in scene.mesh.planarFaceKeys.sorted().compactMap({ scene.mesh.faceReferences[$0] }) {
            if try await geometry.contains(point, onPlanarFace: key, of: scene.solid) { return (key, try await geometry.frame(of: key, on: scene.solid)) }
        }
        throw SketchError.invalid("The body has no planar face containing the point.")
    }
    func edgeKey(matching predicate: ([SIMD3<Double>]) -> Bool) throws -> String { try scene.mesh.edgeKey(matching: predicate) }
    func edgeKeys(matching predicate: ([SIMD3<Double>]) -> Bool) -> [String] { scene.mesh.edgeKeys(matching: predicate) }
    func circularEdgeKey(radius: Double? = nil, near center: SIMD3<Double>? = nil, z: Double? = nil, accuracy: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try scene.mesh.circularEdgeKey(radius: radius, near: center, z: z, accuracy: accuracy, file: file, line: line)
    }
    func straightEdgeKey(from start: SIMD3<Double>, to end: SIMD3<Double>, accuracy: Double = 1e-7, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        try scene.mesh.straightEdgeKey(from: start, to: end, accuracy: accuracy, file: file, line: line)
    }
    func faceInputs(for ordinals: [UInt32], file: StaticString = #filePath, line: UInt = #line) throws -> [FeatureInput] {
        try ordinals.map { .face(version, try XCTUnwrap(scene.mesh.faceReferences[$0], file: file, line: line)) }
    }
    func planarFace(withArea area: Double, near center: SIMD3<Double>? = nil, geometry: GeometryService, areaAccuracy: Double = 1e-6, centerAccuracy: Double = 1e-6, file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        for key in scene.mesh.planarFaceReferenceKeys {
            let (measuredArea, measuredCenter) = try await geometry.measure(scene.solid, key: key, kind: .area)
            guard abs(measuredArea - area) < areaAccuracy else { continue }
            if let center, simd_distance(measuredCenter, center) >= centerAccuracy { continue }
            return key
        }
        return try XCTUnwrap(nil, "No planar face matches the expected area.", file: file, line: line)
    }
    func holeRim(center: Point2, height: Double, radius: Double = 2, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let mesh = scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            return points.count > 4 && points.allSatisfy { abs($0.z - height) < 1e-4 && abs(hypot($0.x - center.x, $0.y - center.y) - radius) < 1e-4 }
        }, file: file, line: line)
        return try XCTUnwrap(mesh.edgeReferences[edge.key], file: file, line: line)
    }
}

extension Camera {
    func screenPoint(_ world: SIMD3<Double>, in size: CGSize, projection: Projection? = nil) -> SIMD2<Float> {
        let transform = ViewportClip.preciseTransform(matrix(aspect: Float(size.width / size.height), projection: projection, relativeTo: center))
        let clip = transform * SIMD4(world - center, 1)
        let ndc = SIMD2(clip.x, clip.y) / clip.w + 1
        return SIMD2<Float>(Float(ndc.x * Double(size.width) / 2), Float(ndc.y * Double(size.height) / 2))
    }
    @_disfavoredOverload func screenPoint(_ world: SIMD3<Float>, in size: CGSize, projection: Projection? = nil) -> SIMD2<Float> {
        screenPoint(SIMD3<Double>(world), in: size, projection: projection)
    }
}

struct BinarySTL {
    struct Facet { let normal: SIMD3<Double>, a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double> }
    let facets: [Facet]
    init(data: Data) throws {
        guard data.count >= 84 else { throw SketchError.invalid("STL header is truncated.") }
        let count = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }
        guard data.count == 84 + Int(count) * 50 else { throw SketchError.invalid("Incomplete STL facet records.") }
        func vector(at offset: Int) -> SIMD3<Double> {
            data.withUnsafeBytes { bytes in
                func axis(_ i: Int) -> Double { Double(Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 4 * i, as: UInt32.self)))) }
                return SIMD3(axis(0), axis(1), axis(2))
            }
        }
        facets = stride(from: 84, to: data.count, by: 50).map { Facet(normal: vector(at: $0), a: vector(at: $0 + 12), b: vector(at: $0 + 24), c: vector(at: $0 + 36)) }
    }
    init(contentsOf url: URL) throws { try self.init(data: Data(contentsOf: url)) }
    var signedVolume: Double { facets.reduce(0) { $0 + simd_dot($1.a, simd_cross($1.b, $1.c)) / 6 } }
    var bounds: (minimum: SIMD3<Double>, maximum: SIMD3<Double>) {
        facets.reduce((SIMD3<Double>(repeating: .infinity), SIMD3<Double>(repeating: -.infinity))) { acc, f in
            (simd_min(acc.0, simd_min(f.a, simd_min(f.b, f.c))), simd_max(acc.1, simd_max(f.a, simd_max(f.b, f.c))))
        }
    }
}

struct ObservationTimeout: Error { let checkpoint: String }

final class QualificationGate: @unchecked Sendable {
    private let release: DispatchSemaphore, remaining: OSAllocatedUnfairLock<Int?>, entered: OSAllocatedUnfairLock<Bool>
    let geometry: GeometryService
    init(resources: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"),
         holdTimeout: DispatchTimeInterval = .seconds(10), onEntry: XCTestExpectation? = nil) {
        let release = DispatchSemaphore(value: 0), remaining = OSAllocatedUnfairLock(initialState: Optional<Int>.none), entered = OSAllocatedUnfairLock(initialState: false)
        self.release = release; self.remaining = remaining; self.entered = entered
        geometry = GeometryService(resources: resources, didRelease: nil, willRun: {
            let shouldHold = remaining.withLock { count -> Bool in
                guard let n = count else { return false }; count = n == 1 ? nil : n - 1; return n == 1
            }
            if shouldHold {
                entered.withLock { $0 = true }
                onEntry?.fulfill()
                _ = release.wait(timeout: .now() + holdTimeout)
            }
        })
    }
    var isEntered: Bool { entered.withLock { $0 } }
    func arm(after completedCalls: Int = 0) { entered.withLock { $0 = false }; remaining.withLock { $0 = completedCalls + 1 } }
    func signal() { release.signal() }
}

@MainActor func waitForObservation<T>(_ checkpoint: String, until deadline: ContinuousClock.Instant, for observe: () -> T?) async throws -> T {
    let clock = ContinuousClock()
    var delay = 1
    while clock.now < deadline {
        if let value = observe() { return value }
        try await Task.sleep(for: .milliseconds(delay))
        delay = min(delay * 2, 8)
    }
    throw ObservationTimeout(checkpoint: checkpoint)
}

@MainActor func waitForObservation<T>(_ checkpoint: String, timeout: Duration = .seconds(85), for observe: () -> T?) async throws -> T {
    try await waitForObservation(checkpoint, until: ContinuousClock().now.advanced(by: timeout), for: observe)
}

@MainActor
extension NSView {
    func localPoint(forScreen point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y) }
    func sendMouse(_ type: NSEvent.EventType, at local: CGPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], clickCount: Int = 1, file: StaticString = #filePath, line: UInt = #line) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: convert(local, to: nil), modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1), file: file, line: line)
        switch type {
        case .leftMouseDown: mouseDown(with: event)
        case .leftMouseDragged: mouseDragged(with: event)
        case .leftMouseUp: mouseUp(with: event)
        case .mouseMoved: mouseMoved(with: event)
        case .rightMouseDown: rightMouseDown(with: event)
        case .rightMouseDragged: rightMouseDragged(with: event)
        case .rightMouseUp: rightMouseUp(with: event)
        default: XCTFail("Unsupported mouse event type", file: file, line: line)
        }
    }
    func click(at local: CGPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], file: StaticString = #filePath, line: UInt = #line) throws {
        try sendMouse(.leftMouseDown, at: local, in: window, modifiers: modifiers, file: file, line: line)
        try sendMouse(.leftMouseUp, at: local, in: window, modifiers: modifiers, file: file, line: line)
    }
    func drag(from start: CGPoint, to end: CGPoint, in window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        try sendMouse(.leftMouseDown, at: start, in: window, file: file, line: line)
        try sendMouse(.leftMouseDragged, at: end, in: window, file: file, line: line)
        try sendMouse(.leftMouseUp, at: end, in: window, file: file, line: line)
    }
    func capturePNGData(file: StaticString = #filePath, line: UInt = #line) throws -> Data {
        layoutSubtreeIfNeeded(); displayIfNeeded()
        let bitmap = try XCTUnwrap(bitmapImageRepForCachingDisplay(in: bounds), file: file, line: line)
        cacheDisplay(in: bounds, to: bitmap)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), file: file, line: line)
    }
    func writePNG(toPath path: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try capturePNGData(file: file, line: line).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

@MainActor
extension DrawableViewport {
    func localPoint(for world: SIMD3<Double>, camera: Camera, file: StaticString = #filePath, line: UInt = #line) throws -> CGPoint {
        let size = bounds.size, aspect = Float(drawableSize.width / drawableSize.height)
        let matrix = camera.matrix(aspect: aspect, relativeTo: camera.center)
        let screen = try XCTUnwrap(camera.screenPoint(world, matrix: matrix, size: size), file: file, line: line)
        return CGPoint(x: screen.x, y: isFlipped ? screen.y : size.height - screen.y)
    }
    func clickWorld(_ world: SIMD3<Double>, camera: Camera, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], updating: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        if updating { update(increasedContrast: false, light: false) }
        try click(at: try localPoint(for: world, camera: camera, file: file, line: line), in: window, modifiers: modifiers, file: file, line: line)
    }
}

struct TestRaster {
    let bytes: [UInt8], width: Int, height: Int
    init(_ image: CGImage, file: StaticString = #filePath, line: UInt = #line) throws {
        width = image.width; height = image.height
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB), file: file, line: line)
        let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { data in
            let context = try XCTUnwrap(CGContext(data: data.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space, bitmapInfo: info.rawValue), file: file, line: line)
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        bytes = pixels
    }
    init(png data: Data?, file: StaticString = #filePath, line: UInt = #line) throws {
        let png = try XCTUnwrap(data, file: file, line: line)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil), file: file, line: line)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), file: file, line: line)
        try self.init(image, file: file, line: line)
    }
    var center: SIMD4<UInt8> { pixel(atX: width / 2, y: height / 2) }
    func pixel(atX x: Int, y: Int) -> SIMD4<UInt8> {
        let i = (y * width + x) * 4; return SIMD4(bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3])
    }
    func alpha(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4 + 3] }
}

extension WorkspaceView {
    @MainActor static func testing(_ document: SceneDocument) -> WorkspaceView {
        WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in },
            openShopDrawing: {}, openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {},
            chooseImageExport: { _ in }, completeSaveOrExport: { _, _ in }, openReusablePart: {},
            openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false }, chooseConfigurationSTLArchive: { _ in },
            chooseConfigurationFabricationPackage: { _ in })
    }
}
