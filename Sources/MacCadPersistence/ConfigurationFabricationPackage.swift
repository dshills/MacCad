import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Freezes a compared configuration and exports every artifact from one fresh native rebuild.
public enum ConfigurationFabricationPackage {
    public static let maximumBytes = 64 * 1024 * 1024
    public static let maximumBodies = 64
    public static let timeLimit: Duration = .seconds(60)
    private static let maximumSTEPBytes = 32 * 1024 * 1024

    public struct Drawing: Sendable {
        public let svg: Data
        public let sectionHeightMm: Double
        public let warnings: [String]

        public init(svg: Data, sectionHeightMm: Double, warnings: [String] = []) {
            self.svg = svg
            self.sectionHeightMm = sectionHeightMm
            self.warnings = warnings
        }
    }

    public static func write(_ comparison: ConfigurationComparison, configurationID: CADID, drawingBodyID: CADID,
                             to destination: URL, using geometry: GeometryService, replacingExisting: Bool = true,
                             beforeReplacement: (@Sendable () throws -> Void)? = nil,
                             progress: (@Sendable (String) async -> Void)? = nil,
                             drawing: @Sendable @escaping (EvaluatedBody, PartEvaluation) async throws -> Drawing) async throws {
        let request = try Request(comparison: comparison, configurationID: configurationID, drawingBodyID: drawingBodyID)
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting, beforeReplacement: {
            try check(deadline)
            try beforeReplacement?()
            try check(deadline)
        }) { file in
            // Cancellation is cooperative inside OCCT. Wait for native work and
            // ZIP writes to stop before removing their private staging directory.
            try await withThrowingTaskGroup(of: Void.self) { tasks in
                tasks.addTask {
                    try await stage(request, at: file, using: geometry, deadline: deadline, progress: progress, drawing: drawing)
                }
                tasks.addTask {
                    try await ContinuousClock().sleep(until: deadline)
                    throw Limit.timedOut
                }
                defer { tasks.cancelAll() }
                _ = try await tasks.next()
            }
        }
    }

    private enum Limit: LocalizedError {
        case timedOut, projectTooLarge

        var errorDescription: String? {
            switch self {
            case .timedOut: "The fabrication package exceeded its 60-second preparation limit."
            case .projectTooLarge: "The editable project and its required geometry exceed the fabrication package size limit."
            }
        }
    }

    private struct Request: Sendable {
        let comparisonID: UUID
        let row: ConfigurationComparison.Row
        let frozen: PartEvaluation
        let configuration: ModelConfiguration
        let drawingBodyID: CADID

        init(comparison: ConfigurationComparison, configurationID: CADID, drawingBodyID: CADID) throws {
            guard let row = comparison.rows.first(where: { $0.id == configurationID }), row.error == nil,
                  let frozen = row.result, let configuration = frozen.package.manifest.configurations.first(where: { $0.id == row.id }),
                  (1...maximumBodies).contains(row.bodies.count), row.bodies.allSatisfy({ $0.solidCount == 1 }),
                  Set(row.bodies.map(\.id)).count == row.bodies.count else {
                throw SketchError.invalid("Choose a successfully compared configuration with one to \(maximumBodies) native solids.")
            }
            guard row.bodies.contains(where: { $0.id == drawingBodyID }) else {
                throw SketchError.invalid("Choose a drawing body from this configuration.")
            }
            comparisonID = comparison.id
            self.row = row
            self.frozen = frozen
            self.configuration = configuration
            self.drawingBodyID = drawingBodyID
        }
    }

    private struct RebuiltPart: Sendable {
        let summary: ConfigurationBody
        let body: EvaluatedBody
        let mass: BodyMassProperties
        let tessellation: Bounds
        let stepName: String
        let filename: String
    }

    private static func stage(_ request: Request, at file: URL, using geometry: GeometryService,
                              deadline: ContinuousClock.Instant, progress: (@Sendable (String) async -> Void)?,
                              drawing: @Sendable (EvaluatedBody, PartEvaluation) async throws -> Drawing) async throws {
        try check(deadline)
        try preflightRequiredGeometry(in: request.frozen.package)
        await progress?("Rebuilding \(request.row.name) for fabrication…")
        try check(deadline)
        let model = try await PartEvaluator(geometry: geometry).evaluate(request.frozen.package)
        let parts = try await verify(model, against: request, using: geometry, deadline: deadline)
        guard let drawingBody = parts.first(where: { $0.body.id == request.drawingBodyID }) else {
            throw SketchError.invalid("The drawing body is missing from the rebuilt configuration.")
        }

        let archive = try StoredZIPWriter(url: file, maximumBytes: maximumBytes)
        await progress?("Saving the editable MacCad model…")
        try await appendNativeModel(model.package, to: archive, beside: file, deadline: deadline)

        await progress?("Exporting and verifying STEP…")
        try check(deadline)
        let stepProofs = try await appendSTEP(parts, to: archive, using: geometry, deadline: deadline)

        var partManifest: [Manifest.Part] = []
        for (part, proof) in zip(parts, stepProofs) {
            try check(deadline)
            await progress?("Verifying STL for \(part.summary.name)…")
            try check(deadline)
            let stl: VerifiedSTL
            do { stl = try await geometry.verifiedSTL(for: part.body) }
            catch is CancellationError { throw CancellationError() }
            catch { throw SketchError.invalid("\(part.summary.name)\n\(error.localizedDescription)") }
            try archive.append(path: part.filename, data: stl.bytes)
            partManifest.append(partProof(part, step: proof, stl: stl))
        }

        try check(deadline)
        await progress?("Generating the drawing and parts list…")
        try check(deadline)
        let sheet = try await drawing(drawingBody.body, model)
        try check(deadline)
        let sketch = try validate(sheet, of: drawingBody.body)
        try archive.append(path: sketch.filename, data: sheet.svg)
        try archive.append(path: "parts-list.csv", data: partsList(partManifest))

        let modelManifest = model.package.manifest
        let values = try modelManifest.parameterValues()
        let parameters = (modelManifest.parameters ?? []).map {
            Manifest.Parameter(id: modelManifest.parameterIdentity(named: $0.name), name: $0.name, kind: $0.kind,
                               formula: $0.formula, value: values[$0.name]?.value)
        }
        let configuration = Manifest.Configuration(id: request.configuration.id, name: request.configuration.name,
                                                   overrides: request.configuration.overrides, parameters: parameters)
        let manifest = Manifest(comparisonId: request.comparisonID, documentId: modelManifest.documentId,
                                revision: modelManifest.revision, configuration: configuration, drawing: sketch, parts: partManifest)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try check(deadline)
        try archive.append(path: "manifest.json", data: encoder.encode(manifest))
        try check(deadline)
        try archive.finish()
        try check(deadline)
    }

    private static func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw Limit.timedOut }
    }

    private static func verify(_ model: PartEvaluation, against request: Request, using geometry: GeometryService,
                               deadline: ContinuousClock.Instant) async throws -> [RebuiltPart] {
        let manifest = model.package.manifest, sourceManifest = request.frozen.package.manifest
        guard manifest.documentId == sourceManifest.documentId, manifest.revision == sourceManifest.revision else {
            throw SketchError.invalid("The rebuilt configuration has a different document or revision.")
        }
        for feature in manifest.features {
            guard let state = model.states[feature.id] else {
                throw SketchError.invalid("\(feature.name) has no result in the fresh rebuild.")
            }
            if let failure = state.message { throw SketchError.invalid("\(feature.name): \(failure)") }
        }
        let pose = model.assembly
        if let failure = (Array(pose.diagnostics.values) + Array(pose.fittedDiagnostics.values) +
                          Array(pose.screwDriveDiagnostics.values)).min() {
            throw SketchError.invalid(failure)
        }

        let expectedIDs = request.row.bodies.map(\.id)
        let bodies = model.assembledBodies, originals = request.frozen.assembledBodies
        guard bodies.map(\.id) == expectedIDs, originals.map(\.id) == expectedIDs else {
            throw SketchError.invalid("The fresh rebuild changed the compared body set or order. Compare the configuration again.")
        }
        var parts: [RebuiltPart] = []
        for (index, pair) in zip(originals, bodies).enumerated() {
            try check(deadline)
            let (original, body) = pair, summary = request.row.bodies[index], native = body.scene.properties
            guard original.rgba == body.rgba, native.solidCount == 1, native.solidCount == summary.solidCount,
                  positive(native.volume), closeMeasure(native.volume, to: summary.volume),
                  closeBounds(Bounds(native), to: Bounds(summary.minimum, summary.maximum)) else {
                throw changedBody(summary.name)
            }
            let tessellation = try meshBounds(body.scene.mesh, deadline: deadline)
            let originalMeshBounds = try meshBounds(original.scene.mesh, deadline: deadline)
            guard closeBounds(tessellation, to: originalMeshBounds) else { throw changedBody(summary.name) }

            let originalMass = try await geometry.massProperties(of: original.scene.solid)
            try check(deadline)
            let mass = try await geometry.massProperties(of: body.scene.solid)
            guard positive(mass.surfaceArea), positive(originalMass.surfaceArea),
                  closeMeasure(mass.surfaceArea, to: originalMass.surfaceArea) else {
                throw changedBody(summary.name)
            }
            let component = filenameComponent(summary.name)
            let filename = "stl/\(String(format: "%02d", index + 1))-\(component).stl"
            let stepName = "\(component) - \(body.id)"
            parts.append(RebuiltPart(summary: summary, body: body, mass: mass, tessellation: tessellation,
                                     stepName: stepName, filename: filename))
        }
        return parts
    }

    private static func meshBounds(_ mesh: DisplayMesh, deadline: ContinuousClock.Instant) throws -> Bounds {
        guard !mesh.indices.isEmpty, mesh.indices.count.isMultiple(of: 3) else {
            throw SketchError.invalid("A compared body has no complete native tessellation.")
        }
        var lower = SIMD3<Double>(repeating: .infinity), upper = -lower
        for (index, slot) in mesh.indices.enumerated() {
            if index.isMultiple(of: 4096) { try check(deadline) }
            guard Int(slot) < mesh.vertices.count else { throw SketchError.invalid("A native triangle has an invalid vertex reference.") }
            let point = mesh.worldPoint(mesh.vertices[Int(slot)].position)
            guard finite(point) else { throw SketchError.invalid("A native triangle has a nonfinite world coordinate.") }
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
        }
        return Bounds(lower, upper)
    }

    private static func changedBody(_ name: String) -> SketchError {
        .invalid("The fresh rebuild changed the native geometry of “\(name)”. Compare the configuration again.")
    }

    private static func positive(_ value: Double) -> Bool { value.isFinite && value > 0 }

    private static func finite(_ point: SIMD3<Double>) -> Bool {
        point.x.isFinite && point.y.isFinite && point.z.isFinite
    }

    private static func closeMeasure(_ actual: Double, to expected: Double) -> Bool {
        actual.isFinite && expected.isFinite && abs(actual - expected) <= max(1e-7, abs(expected) * 1e-8)
    }

    private static func closeBounds(_ actual: Bounds, to expected: Bounds) -> Bool {
        zip(actual.minimum + actual.maximum, expected.minimum + expected.maximum).allSatisfy { a, b in
            a.isFinite && b.isFinite && abs(a - b) <= max(2e-6, abs(b) * 1e-10)
        }
    }

    private static func preflightRequiredGeometry(in package: PartPackage) throws {
        var remaining = maximumBytes
        for payload in package.manifest.payloads where payload.purpose == .importedBRep {
            guard payload.lengthBytes > 0, payload.lengthBytes <= remaining else { throw Limit.projectTooLarge }
            remaining -= payload.lengthBytes
        }
        guard remaining > 0 else { throw Limit.projectTooLarge }
    }

    private static func appendNativeModel(_ package: PartPackage, to archive: StoredZIPWriter, beside file: URL,
                                          deadline: ContinuousClock.Instant) async throws {
        try check(deadline)
        let project = file.deletingLastPathComponent().appendingPathComponent("native-\(UUID().uuidString).maccad", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: project) }
        _ = try await NativePackage.save(package, to: project, expecting: .absent)
        try check(deadline)
        // NativePackage validates the manifest and every required payload before
        // installation. Derived caches are deliberately absent from this copy.
        let index = project.appendingPathComponent("manifest.json")
        let manifest = try Data(contentsOf: index, options: .mappedIfSafe)
        guard manifest.count <= PartManifest.maximumManifestBytes else { throw Limit.projectTooLarge }
        try archive.append(path: "project.maccad/manifest.json", data: manifest)

        for payload in package.manifest.payloads where payload.purpose == .importedBRep {
            try check(deadline)
            guard let bytes = package.geometry[payload.path], bytes.count == payload.lengthBytes else {
                throw SketchError.invalid("A required native geometry payload is missing from the fabrication package.")
            }
            try archive.append(path: "project.maccad/\(payload.path)", data: bytes)
        }
    }

    private static func appendSTEP(_ parts: [RebuiltPart], to archive: StoredZIPWriter, using geometry: GeometryService,
                                   deadline: ContinuousClock.Instant) async throws -> [Manifest.STEPProof] {
        try check(deadline)
        let exchange = parts.map { GeometryService.ExchangeBody(solid: $0.body.scene.solid, name: $0.stepName, rgba: $0.body.rgba) }
        let step = try await geometry.verifiedSTEP(exchange, maximumByteCount: maximumSTEPBytes)
        try check(deadline)
        guard step.occurrences.count == parts.count, !step.bytes.isEmpty, step.bytes.count <= maximumSTEPBytes else {
            throw SketchError.invalid("The verified STEP no longer matches the rebuilt configuration.")
        }
        let proofs = try zip(parts, step.occurrences).map { part, occurrence in
            let properties = part.body.scene.properties, bounds = Bounds(occurrence.minimum, occurrence.maximum)
            guard occurrence.solidCount == properties.solidCount, positive(occurrence.importedVolume), positive(occurrence.importedArea),
                  closeMeasure(occurrence.sourceVolume, to: properties.volume), closeMeasure(occurrence.sourceArea, to: part.mass.surfaceArea),
                  closeBounds(bounds, to: Bounds(properties)), !occurrence.proofMode.isEmpty else {
                throw SketchError.invalid("The STEP verification does not match “\(part.summary.name)”.")
            }
            return Manifest.STEPProof(mode: occurrence.proofMode, solidCount: occurrence.solidCount,
                                      sourceVolumeMm3: occurrence.sourceVolume, importedVolumeMm3: occurrence.importedVolume,
                                      sourceAreaMm2: occurrence.sourceArea, importedAreaMm2: occurrence.importedArea,
                                      boundsMm: bounds)
        }
        try archive.append(path: "model.step", data: step.bytes)
        return proofs
    }

    private static func partProof(_ part: RebuiltPart, step: Manifest.STEPProof, stl: VerifiedSTL) -> Manifest.Part {
        let properties = part.body.scene.properties
        let stlProof = Manifest.STLProof(triangleCount: stl.triangleCount, volumeMm3: stl.volume,
                                        boundsMm: Bounds(stl.minimum, stl.maximum))
        return Manifest.Part(bodyId: part.body.id, name: part.summary.name, filename: part.filename,
                             stepName: part.stepName, solidCount: properties.solidCount,
                             volumeMm3: properties.volume, surfaceAreaMm2: part.mass.surfaceArea,
                             boundsMm: Bounds(properties), tessellationBoundsMm: part.tessellation, step: step, stl: stlProof)
    }

    private static func filenameComponent(_ name: String) -> String {
        let folded = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let normalized = folded.replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return normalized.isEmpty ? "Body" : String(normalized.prefix(48))
    }

    private static func partsList(_ parts: [Manifest.Part]) -> Data {
        func quote(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var csv = "body_id,name,stl_file,step_name,solid_count,volume_mm3,surface_area_mm2,min_x_mm,min_y_mm,min_z_mm,max_x_mm,max_y_mm,max_z_mm\r\n"
        for part in parts {
            // Preserve the display name in the manifest and force a plain
            // text cell when a spreadsheet would treat a name as a formula.
            let first = part.name.trimmingCharacters(in: .whitespacesAndNewlines).first
            let name = first.map { "=+-@".contains($0) } == true ? "'" + part.name : part.name
            let text = [part.bodyId.description, name, part.filename, part.stepName].map(quote)
            let numbers = [String(part.solidCount), String(part.volumeMm3), String(part.surfaceAreaMm2)] +
                          (part.boundsMm.minimum + part.boundsMm.maximum).map { String($0) }
            csv += (text + numbers).joined(separator: ",") + "\r\n"
        }
        return Data(csv.utf8)
    }

    private static func validate(_ drawing: Drawing, of body: EvaluatedBody) throws -> Manifest.Drawing {
        let bounds = body.scene.properties
        let midpoint = bounds.minimum.z + (bounds.maximum.z - bounds.minimum.z) / 2
        guard drawing.sectionHeightMm.isFinite, abs(drawing.sectionHeightMm - midpoint) <= 2e-6,
              drawing.svg.count <= maximumBytes, SVGValidator.isValid(drawing.svg) else {
            try Task.checkCancellation()
            throw SketchError.invalid("The drawing must contain valid vector SVG and a section at the selected body's world Z midpoint.")
        }
        return Manifest.Drawing(filename: "drawing.svg", bodyId: body.id, sectionHeightMm: drawing.sectionHeightMm,
                                warnings: drawing.warnings)
    }

    private struct Bounds: Encodable, Sendable {
        let minimum: [Double]
        let maximum: [Double]

        init(_ min: SIMD3<Double>, _ max: SIMD3<Double>) {
            minimum = [min.x, min.y, min.z]
            maximum = [max.x, max.y, max.z]
        }

        init(_ native: SolidProperties) { self.init(native.minimum, native.maximum) }
    }

    private struct Manifest: Encodable {
        let version = 1
        let units = "mm"
        let project = "project.maccad"
        let step = "model.step"
        let partsList = "parts-list.csv"
        let comparisonId: UUID
        let documentId: CADID
        let revision: UInt64
        let configuration: Configuration
        let drawing: Drawing
        let parts: [Part]

        struct Configuration: Encodable {
            let id: CADID
            let name: String
            let overrides: [ModelConfiguration.Override]
            let parameters: [Parameter]
        }

        struct Parameter: Encodable {
            let id: CADID?
            let name: String
            let kind: ParameterKind
            let formula: ParameterFormula
            let value: Double?
        }

        struct Drawing: Encodable {
            let filename: String
            let bodyId: CADID
            let sectionHeightMm: Double
            let warnings: [String]
        }

        struct Part: Encodable {
            let bodyId: CADID
            let name: String
            let filename: String
            let stepName: String
            let solidCount: Int
            let volumeMm3: Double
            let surfaceAreaMm2: Double
            let boundsMm: Bounds
            let tessellationBoundsMm: Bounds
            let step: STEPProof
            let stl: STLProof
        }

        struct STEPProof: Encodable {
            let mode: String
            let solidCount: Int
            let sourceVolumeMm3: Double
            let importedVolumeMm3: Double
            let sourceAreaMm2: Double
            let importedAreaMm2: Double
            let boundsMm: Bounds
        }

        struct STLProof: Encodable {
            let triangleCount: Int
            let volumeMm3: Double
            let boundsMm: Bounds
        }
    }
}

/// Accepts the drawing renderer's passive vector document, with no external resources.
private final class SVGValidator: NSObject, XMLParserDelegate {
    private static let namespace = "http://www.w3.org/2000/svg"
    private static let shapes: Set<String> = ["path", "line", "rect", "circle", "ellipse", "polygon", "polyline", "text"]
    private static let groups: Set<String> = ["svg", "g", "defs", "clipPath", "title", "desc"]
    private static let definitions: Set<String> = ["defs", "clipPath", "title", "desc"]
    private var hasRoot = false
    private var hasShape = false
    private var invalid = false
    private var depth = 0
    private var definitionDepth = 0

    static func isValid(_ bytes: Data) -> Bool {
        guard !bytes.isEmpty, !bytes.contains(0), String(data: bytes, encoding: .utf8) != nil,
              bytes.range(of: Data("<!DOCTYPE".utf8)) == nil, bytes.range(of: Data("<!ENTITY".utf8)) == nil else { return false }
        let validator = Self()
        let parser = XMLParser(data: bytes)
        parser.delegate = validator
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        return parser.parse() && !validator.invalid && validator.hasRoot && validator.hasShape
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        guard !Task.isCancelled, namespaceURI == Self.namespace,
              Self.groups.contains(element) || Self.shapes.contains(element),
              (depth == 0 ? !hasRoot && element == "svg" : element != "svg"),
              attributes.allSatisfy({ Self.isSafe($0.key, value: $0.value) }) else {
            invalid = true
            parser.abortParsing()
            return
        }
        hasRoot = true
        depth += 1
        if Self.definitions.contains(element) { definitionDepth += 1 }
        if definitionDepth == 0 && Self.shapes.contains(element) { hasShape = true }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
        if Self.definitions.contains(element) { definitionDepth -= 1 }
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        invalid = true
        parser.abortParsing()
    }

    private static func isSafe(_ attribute: String, value: String) -> Bool {
        let name = attribute.split(separator: ":").last?.lowercased() ?? ""
        guard name != "style", name != "href", name != "src", name != "base", !name.hasPrefix("on") else { return false }
        guard value.lowercased().contains("url(") else { return true }
        return name == "clip-path" && value.range(of: #"\Aurl\(#[a-zA-Z0-9_-]+\)\z"#, options: .regularExpression) != nil
    }
}
