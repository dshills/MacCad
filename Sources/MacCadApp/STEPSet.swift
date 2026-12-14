import CryptoKit
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

/// The plan and the writer use the same frozen occurrences in assembled coordinates.
struct STEPSet: Sendable {
    typealias Body = SceneDocument.ExportScope.Body
    struct File: Sendable {
        let name: String
        let bodies: [Body]
    }
    let files: [File]

    init(_ bodies: [Body]) {
        let limit = GeometryService.maximumVerifiedSTEPExchangeBodies
        // Keep named components together. For imported trees use the parent
        // assembly path. Break ties by document order, never by a display name.
        struct Group: Hashable { let component: CADID?; let path: [String] }
        var groups = [[Body]](), indices = [Group: Int]()
        for body in bodies {
            let key = Group(component: body.componentID, path: body.componentID == nil ? body.assemblyPath : [])
            if let i = indices[key], groups[i].count < limit {
                groups[i].append(body)
            } else {
                indices[key] = groups.count
                groups.append([body])
            }
        }
        var bins = [[Body]]()
        for group in groups.sorted(by: { $0.count > $1.count }) {
            if let index = bins.firstIndex(where: { $0.count + group.count <= limit }) {
                bins[index] += group
            } else { bins.append(group) }
        }
        files = bins.enumerated().map {
            File(name: String(format: "Assembly-%03d.step", $0.offset + 1), bodies: $0.element)
        }
    }

    struct Prepared: Sendable {
        let parts: [(name: String, bytes: Data)]
        let manifest: Data
        var byteCount: Int { parts.reduce(manifest.count) { $0 + $1.bytes.count } }
        func write(to url: URL) throws { try STEPArchive.write(to: url, parts: parts, manifest: manifest) }
    }

    private struct Index: Encodable {
        struct Member: Encodable {
            let bodyID: String, name: String, stepName: String
            let componentID: String?, component: String?, assemblyPath: [String]
            let minimumMM: SIMD3<Double>, maximumMM: SIMD3<Double>
            let volumeMM3: Double, areaMM2: Double, solids: Int
        }
        struct Entry: Encodable {
            let file: String, sha256: String, bodies: [Member]
        }
        let version = 1
        let coordinates = "assembled", units = "mm"
        let documentID: String, revision: UInt64, problems: [String]
        let files: [Entry]
    }

    @concurrent nonisolated func prepare(using geometry: GeometryService, documentID: CADID,
                                         revision: UInt64, problems: [String]) async throws -> Prepared {
        let ids = files.flatMap { $0.bodies.map(\.id) }
        guard (1...GeometryService.maximumAssemblyBodyCount).contains(ids.count), Set(ids).count == ids.count else {
            throw SketchError.invalid("Choose distinct active bodies for the STEP set.")
        }
        var parts = [(name: String, bytes: Data)](), entries = [Index.Entry]()
        for file in files {
            try Task.checkCancellation()
            // Names are embedded in the verified STEP roots. Duplicate source
            // names and a reader's choice of root ordering cannot mix up IDs.
            let items = file.bodies.map { body in
                GeometryService.ExchangeBody(solid: body.item.solid, name: "\(body.item.name) · \(body.id)", rgba: body.item.rgba)
            }
            let proof: GeometryService.VerifiedSTEP
            do {
                proof = try await geometry.verifiedSTEPExchange(items)
            } catch is CancellationError { throw CancellationError() }
            catch { throw SketchError.invalid("\(file.name) failed verification. \(error.localizedDescription)") }
            try Task.checkCancellation()
            guard proof.occurrences.count == file.bodies.count else {
                throw SketchError.invalid("STEP verification returned an incomplete body list.")
            }
            let members = file.bodies.indices.map { i in
                let body = file.bodies[i], verified = proof.occurrences[i]
                return Index.Member(bodyID: body.id.description, name: body.item.name, stepName: items[i].name,
                    componentID: body.componentID?.description, component: body.componentName, assemblyPath: body.assemblyPath,
                    minimumMM: verified.minimum, maximumMM: verified.maximum, volumeMM3: verified.importedVolume,
                    areaMM2: verified.importedArea, solids: verified.solidCount)
            }
            let digest = SHA256.hash(data: proof.bytes).map { String(format: "%02x", $0) }.joined()
            entries.append(.init(file: file.name, sha256: digest, bodies: members))
            parts.append((file.name, proof.bytes))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifest = try encoder.encode(Index(documentID: documentID.description, revision: revision,
                                                problems: problems, files: entries))
        try Task.checkCancellation()
        return Prepared(parts: parts, manifest: manifest)
    }
}
