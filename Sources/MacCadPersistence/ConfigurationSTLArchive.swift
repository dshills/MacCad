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
                let variantName = "v\(ordinal(variantIndex))-\(StoredZIPWriter.asciiFilenameComponent(row.name))"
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
                    let filename = "\(variantName)--p\(ordinal(bodyIndex))-\(StoredZIPWriter.asciiFilenameComponent(compared.name)).stl"
                    try archive.append(path: filename, data: stl.bytes)
                    files.append(.init(bodyId: body.id, name: compared.name, filename: filename, solidCount: compared.solidCount,
                                       volumeMm3: compared.volume, boundsMm: .init(compared.minimum, compared.maximum),
                                       stlTriangleCount: stl.triangleCount, stlVolumeMm3: stl.volume,
                                       stlBoundsMm: .init(stl.minimum, stl.maximum)))
                }
                let parameters = try ArchiveManifestParameter.list(from: result.package.manifest)
                variants.append(.init(configurationId: row.id, name: row.name, overrides: configuration.overrides,
                                      parameters: parameters, parts: files))
            }
            let manifest = ArchiveManifest(documentId: source.documentId, revision: source.revision, configurations: variants)
            try archive.append(path: "manifest.json", data: prettyArchiveJSONEncoder().encode(manifest))
            try archive.finish()
        }
    }

    private static func ordinal(_ index: Int) -> String { String(format: "%02d", index + 1) }

    private struct ArchiveManifest: Encodable {
        let version = 1, units = "mm"
        let documentId: CADID; let revision: UInt64; let configurations: [Variant]

        struct Variant: Encodable {
            let configurationId: CADID; let name: String
            let overrides: [ModelConfiguration.Override]; let parameters: [ArchiveManifestParameter]; let parts: [Part]
        }
        struct Part: Encodable {
            let bodyId: CADID; let name, filename: String; let solidCount: Int
            let volumeMm3: Double; let boundsMm: ArchiveManifestBounds
            let stlTriangleCount: Int; let stlVolumeMm3: Double; let stlBoundsMm: ArchiveManifestBounds
        }
    }
}

/// Each sheet and parts list uses the same frozen candidate. A failed variant
/// discards the whole staged archive, including any earlier sheets.
public enum ConfigurationDrawingArchive {
    private struct Manifest: Encodable {
        let version = 1
        let documentId: CADID
        let revision: UInt64
        var configurations: [Variant] = []
        struct Variant: Encodable {
            let configurationId: CADID
            let name, title, number: String
            let properties: [String: String]?
            let drawing, bom: String
            let pages, quantity, hiddenQuantity: Int
        }
    }

    public static func write(_ comparison: ConfigurationComparison, to destination: URL,
                             replacingExisting: Bool = false, beforeReplacement: (@Sendable () throws -> Void)? = nil,
                             progress: (@Sendable (String) async -> Void)? = nil,
                             render: @escaping @Sendable (PartEvaluation, AssemblyDrawingSettings) async throws -> (data: Data, pages: Int)) async throws {
        guard comparison.canExportSTLArchive, let first = comparison.rows.first?.result else {
            throw SketchError.invalid("Every configuration needs a successful solid rebuild before drawing export.")
        }
        let source = first.package.manifest
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting, beforeReplacement: beforeReplacement) { file in
            let zip = try StoredZIPWriter(url: file, maximumBytes: ConfigurationSTLArchive.maximumBytes)
            var index = Manifest(documentId: source.documentId, revision: source.revision)
            for (i, row) in comparison.rows.enumerated() {
                try Task.checkCancellation()
                guard let part = row.result, part.package.manifest.documentId == source.documentId,
                      part.package.manifest.revision == source.revision else {
                    throw SketchError.invalid("Compare these configurations again before exporting.")
                }
                await progress?("Drawing \(i + 1) of \(comparison.rows.count) · \(row.name)")
                do {
                    let manifest = part.package.manifest, variant = try manifest.resolvedConfiguration(row.id)
                    var layout = manifest.assemblyDrawing ?? AssemblyDrawingSettings()
                    if let title = variant.properties?["title"] { layout.title = title }
                    else {
                        let name = layout.title.isEmpty ? row.name : "\(layout.title) · \(row.name)"
                        layout.title = String(name.unicodeScalars.prefix(48))
                    }
                    if let number = variant.partNumber { layout.number = number }
                    try layout.validate()
                    let list = PartsList.build(from: part), csv = try PartsListCSV.data(for: list)
                    let pdf = try await render(part, layout)
                    let stem = String(format: "v%02d-", i + 1) + StoredZIPWriter.asciiFilenameComponent(variant.partNumber ?? row.name)
                    let drawing = stem + ".pdf", bom = stem + "-BOM.csv"
                    try zip.append(path: drawing, data: pdf.data)
                    try zip.append(path: bom, data: csv)
                    index.configurations.append(.init(configurationId: row.id, name: row.name, title: layout.title,
                        number: layout.number, properties: variant.properties, drawing: drawing, bom: bom,
                        pages: pdf.pages, quantity: list.totalQuantity, hiddenQuantity: list.hiddenQuantity))
                } catch is CancellationError { throw CancellationError() }
                catch { throw SketchError.invalid("\(row.name) — \(error.localizedDescription)") }
            }
            try zip.append(path: "manifest.json", data: prettyArchiveJSONEncoder().encode(index))
            try zip.finish()
        }
    }
}
