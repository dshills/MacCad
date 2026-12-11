import Foundation
import MacCadCore
import MacCadSketch

/// Writes independently verified, positioned STLs from a frozen comparison.
public enum ConfigurationSTLArchive {
    public static let maximumBytes = 64 * 1024 * 1024

    public static func write(_ comparison: ConfigurationComparison, to destination: URL, using geometry: GeometryService,
                             replacingExisting: Bool = true, beforeReplacement: (@Sendable () throws -> Void)? = nil,
                             progress: (@Sendable (String) async -> Void)? = nil) async throws {
        guard comparison.canExportSTLArchive, let first = comparison.rows.first?.result else {
            throw SketchError.invalid("Every configuration in the current comparison needs a successful solid rebuild before export.")
        }
        let source = first.package.manifest
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting, beforeReplacement: beforeReplacement) { file in
            let archive = try StoredZIPWriter(url: file, maximumBytes: maximumBytes)
            var variants: [ArchiveManifest.Variant] = []
            for (variantIndex, row) in comparison.rows.enumerated() {
                try Task.checkCancellation()
                guard let result = row.result, let configuration = result.package.manifest.configurations.first(where: { $0.id == row.id }),
                      result.package.manifest.documentId == source.documentId, result.package.manifest.revision == source.revision else {
                    throw SketchError.invalid("The export needs one current configuration comparison.")
                }
                let bodies = result.assembledBodies
                guard bodies.count == row.bodies.count, !bodies.isEmpty else {
                    throw SketchError.invalid("The compared solids of “\(row.name)” are unavailable.")
                }
                let variantName = "v\(ordinal(variantIndex))-\(filenameComponent(row.name))"
                var files: [ArchiveManifest.Part] = []
                for (bodyIndex, pair) in zip(bodies, row.bodies).enumerated() {
                    let (body, compared) = pair
                    guard body.id == compared.id, compared.solidCount == 1 else {
                        throw SketchError.invalid("The compared solid “\(compared.name)” of “\(row.name)” needs a verified native rebuild.")
                    }
                    try Task.checkCancellation()
                    await progress?("Exporting \(row.name) · \(compared.name)")
                    try Task.checkCancellation()
                    let stl: VerifiedSTL
                    do { stl = try await geometry.verifiedSTL(for: body) }
                    catch is CancellationError { throw CancellationError() }
                    catch { throw SketchError.invalid("\(row.name) · \(compared.name)\n\(error.localizedDescription)") }
                    let filename = "\(variantName)--p\(ordinal(bodyIndex))-\(filenameComponent(compared.name)).stl"
                    try archive.append(path: filename, data: stl.bytes)
                    files.append(.init(bodyId: body.id, name: compared.name, filename: filename, solidCount: compared.solidCount,
                                       volumeMm3: compared.volume, boundsMm: .init(minimum: compared.minimum, maximum: compared.maximum),
                                       stlTriangleCount: stl.triangleCount, stlVolumeMm3: stl.volume,
                                       stlBoundsMm: .init(minimum: stl.minimum, maximum: stl.maximum)))
                }
                let manifest = result.package.manifest
                let values = try manifest.parameterValues()
                let parameters = (manifest.parameters ?? []).map {
                    ArchiveManifest.Parameter(id: manifest.parameterIdentity(named: $0.name), name: $0.name, kind: $0.kind,
                                              formula: $0.formula, value: values[$0.name]?.value)
                }
                variants.append(.init(configurationId: row.id, name: row.name, overrides: configuration.overrides,
                                      parameters: parameters, parts: files))
            }
            let manifest = ArchiveManifest(documentId: source.documentId, revision: source.revision, configurations: variants)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            try archive.append(path: "manifest.json", data: encoder.encode(manifest))
            try archive.finish()
        }
    }

    private static func ordinal(_ index: Int) -> String { String(format: "%02d", index + 1) }

    private static func filenameComponent(_ name: String) -> String {
        let folded = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let normalized = folded.replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return normalized.isEmpty ? "unnamed" : String(normalized.prefix(48))
    }

    private struct ArchiveManifest: Encodable {
        let version = 1
        let units = "mm"
        let documentId: CADID
        let revision: UInt64
        let configurations: [Variant]

        struct Variant: Encodable {
            let configurationId: CADID
            let name: String
            let overrides: [ModelConfiguration.Override]
            let parameters: [Parameter]
            let parts: [Part]
        }

        struct Parameter: Encodable {
            let id: CADID?
            let name: String
            let kind: ParameterKind
            let formula: ParameterFormula
            let value: Double?
        }

        struct Part: Encodable {
            let bodyId: CADID
            let name: String
            let filename: String
            let solidCount: Int
            let volumeMm3: Double
            let boundsMm: Bounds
            let stlTriangleCount: Int
            let stlVolumeMm3: Double
            let stlBoundsMm: Bounds
        }

        struct Bounds: Encodable {
            let minimum: [Double]
            let maximum: [Double]

            init(minimum: SIMD3<Double>, maximum: SIMD3<Double>) {
                self.minimum = [minimum.x, minimum.y, minimum.z]
                self.maximum = [maximum.x, maximum.y, maximum.z]
            }
        }
    }
}
