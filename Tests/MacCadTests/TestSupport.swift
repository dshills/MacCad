import AppKit
import Foundation
import os
import QuartzCore
import simd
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
    @MainActor func waitUntil(iterations: Int = 200, interval: Duration = .milliseconds(5), _ condition: () -> Bool) async throws {
        for _ in 0..<iterations where !condition() { try await Task.sleep(for: interval) }
    }
    @MainActor func waitForWorker(_ document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async { await document.waitUntilIdle(file: file, line: line) }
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
        for _ in 0..<500 where isWorking { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(isWorking, file: file, line: line)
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
    func edgeKey(matching predicate: ([SIMD3<Double>]) -> Bool) throws -> String {
        for edge in edges where predicate(edgePoints[edge.points].map(worldPoint)) { if let key = edgeReferences[edge.key] { return key } }
        throw SketchError.invalid("Test edge has no unique provenance.")
    }
    func edgeKeys(matching predicate: ([SIMD3<Double>]) -> Bool) -> [String] { edges.compactMap { predicate(edgePoints[$0.points].map(worldPoint)) ? edgeReferences[$0.key] : nil } }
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
    init(resources: URL, holdTimeout: DispatchTimeInterval) {
        let release = DispatchSemaphore(value: 0), remaining = OSAllocatedUnfairLock(initialState: Optional<Int>.none), entered = OSAllocatedUnfairLock(initialState: false)
        self.release = release; self.remaining = remaining; self.entered = entered
        geometry = GeometryService(resources: resources, didRelease: nil, willRun: {
            let shouldHold = remaining.withLock { count -> Bool in
                guard let n = count else { return false }; count = n == 1 ? nil : n - 1; return n == 1
            }
            if shouldHold { entered.withLock { $0 = true }; _ = release.wait(timeout: .now() + holdTimeout) }
        })
    }
    var isEntered: Bool { entered.withLock { $0 } }
    func arm(after completedCalls: Int = 0) { entered.withLock { $0 = false }; remaining.withLock { $0 = completedCalls + 1 } }
    func signal() { release.signal() }
}

@MainActor func waitForObservation<T>(_ checkpoint: String, until deadline: ContinuousClock.Instant, for observe: () -> T?) async throws -> T {
    let clock = ContinuousClock()
    while clock.now < deadline { if let value = observe() { return value }; try await Task.sleep(for: .milliseconds(5)) }
    throw ObservationTimeout(checkpoint: checkpoint)
}

@MainActor func waitForObservation<T>(_ checkpoint: String, timeout: Duration = .seconds(85), for observe: () -> T?) async throws -> T {
    try await waitForObservation(checkpoint, until: ContinuousClock().now.advanced(by: timeout), for: observe)
}
