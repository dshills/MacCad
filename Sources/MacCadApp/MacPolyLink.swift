import Combine
import CryptoKit
import Darwin
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

/// MOD-162. Mesh order is part of the contract. In particular, do not weld
/// coincident samples across the front, side and back of a sculptable solid.
struct MacPolyLink: Encodable, Sendable {
    struct Pose: Encodable, Sendable { let id: UUID, matrix: [Double] }
    struct Frame: Encodable, Sendable { let time: Double, poses: [Pose] }
    struct Finish: Codable, Sendable {
        let color: [Double], metallic, roughness, opacity: Double

        func appearance() throws -> BodyAppearancePreset {
            guard color.count == 3, (color + [metallic, roughness, opacity]).allSatisfy({ (0...1).contains($0) }) else {
                throw MCPFailure("Use three sRGB channels and material values from 0 to 1.")
            }
            let hex = "#" + color.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
            return .custom(try BodyFinish(hex: hex, metallic: metallic, roughness: max(0.01, roughness),
                                          opacity: max(0.01, opacity)))
        }
    }
    struct Part: Encodable, Sendable {
        let id: UUID, name: String, positions: [Double], indices: [Int]
        let editable: Bool, finish: Finish, sculpt: MacPolySculpt.Mask?
    }
    let version = 1, units = "mm", up = "Z"
    let linkID, revision: UUID
    let sourceID: CADID
    let parts: [Part], frames: [Frame]
    let acceptedRevision: UUID?, acceptedSHA256: String?
    static let limit = 512 * 1024 * 1024

    struct Input: Sendable {
        let id: CADID, name: String, mesh: DisplayMesh, finish: Finish
        func positions() -> [Double] {
            var values = [Double]()
            values.reserveCapacity(mesh.vertices.count * 3)
            for vertex in mesh.vertices {
                let p = vertex.position + mesh.origin
                values.append(p.x); values.append(p.y); values.append(p.z)
            }
            return values
        }
    }

    struct Snapshot: Sendable {
        let linkID, revision, evaluation: UUID
        let sourceID: CADID
        let inputs: [Input], frames: [Frame]
        let target: CADID?, mask: MacPolySculpt.Mask?
        let acceptedRevision: UUID?, acceptedSHA256: String?

        func encode() throws -> Data {
            let parts = try inputs.map { input in
                try Task.checkCancellation()
                let editable = input.id == target
                return Part(id: UUID(uuidString: input.id.description)!, name: input.name, positions: input.positions(),
                            indices: input.mesh.indices.map(Int.init), editable: editable, finish: input.finish,
                            sculpt: editable ? mask : nil)
            }
            let bytes = try JSONEncoder().encode(MacPolyLink(linkID: linkID, revision: revision, sourceID: sourceID, parts: parts, frames: frames,
                    acceptedRevision: acceptedRevision, acceptedSHA256: acceptedSHA256))
            guard bytes.count <= limit else { throw MCPFailure("The link exceeds 512 MB. Hide some parts or use a shorter clip.") }
            return bytes
        }
    }
}

/// A live connection belongs to an open document, never to a file received
/// from somebody else. Only an explicit Connect chooses a write destination.
@MainActor
final class MacPolySession: ObservableObject {
    struct Settings {
        let url: URL
        var target: CADID?
        var motion = false
        var seconds: Double?
        var fps = 24
        var turns = 1.0
    }
    struct Publication {
        let snapshot: MacPolyLink.Snapshot
        let digest: SHA256.Digest
        let modelRevision: UInt64
    }

    @Published private(set) var settings: Settings?
    @Published private(set) var published: Publication?
    @Published private(set) var busy = false
    @Published private(set) var issue: String?
    @Published var review: MacPolyReview?
    @Published var previewPart: PartEvaluation?
    var receipt: (revision: UUID, sha: String)?
    func discardReview() { review = nil; previewPart = nil }
    private var observation: AnyCancellable?
    private var writer: Task<Void, Never>?
    private var generation = UUID()
    private var pending = false
    private var connection = UUID()

    private struct Header: Decodable {
        let sourceID: CADID, linkID: UUID, version: Int
    }

    func stop() {
        generation = UUID()
        writer?.cancel(); observation = nil; writer = nil; pending = false
        settings = nil; published = nil; receipt = nil; discardReview(); issue = nil; busy = false
    }

    func start(_ choice: Settings, document: SceneDocument, overwrite: Bool = false, resume: Bool = false) async throws {
        guard settings == nil, !busy else { throw MCPFailure("Disconnect the current MacPoly link first.") }
        let resolved = choice.url.deletingLastPathComponent().resolvingSymlinksInPath()
        guard choice.url.isFileURL, choice.url.pathExtension.lowercased() == "cadlink",
              !resolved.pathComponents.contains(where: { $0.lowercased().hasSuffix(".maccad") }) else {
            throw MCPFailure("Choose a local .cadlink outside the MacCad package.")
        }
        let id = generation
        // Never restore a write path from a CAD document or inherit sculpt
        // permission from the old file. The person reconnecting chooses both.
        var prior: SHA256.Digest?
        if resume {
            guard !overwrite else { throw MCPFailure("Use resume without overwrite.") }
            let (header, digest) = try await Task.detached(priority:.userInitiated) {
                let bytes = try Self.read(choice.url, limit:MacPolyLink.limit)
                return (try JSONDecoder().decode(Header.self, from:bytes), SHA256.hash(data:bytes))
            }.value
            guard id == generation, settings == nil, header.version == 1,
                  header.sourceID == document.part.package.manifest.documentId else {
                throw MCPFailure("Choose a link created by this document or create a new one.")
            }
            prior = digest
            connection = header.linkID
        } else {
            connection = UUID()
        }
        settings = choice
        observation = document.$part.dropFirst().map(\.evaluationID)
            .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
            .sink { [weak self, weak document] evaluation in
                guard let self, let document, self.generation == id, self.published?.snapshot.evaluation != evaluation else { return }
                self.discardReview()
                self.queue(document)
            }
        do { try await publish(document, overwrite: overwrite, initialDigest: prior) }
        catch { if id == generation { stop() }; throw error }
    }

    private func queue(_ document: SceneDocument) {
        if busy { pending = true; return }
        writer = Task { [weak self, weak document] in
            guard let self, let document, !Task.isCancelled else { return }
            try? await self.publish(document)
        }
    }

    func publish(_ document: SceneDocument, overwrite: Bool = false, initialDigest: SHA256.Digest? = nil) async throws {
        guard let settings, !busy else { throw MCPFailure("Connect first and wait for the current publish to finish.") }
        let id = generation
        busy = true
        defer {
            if generation == id {
                busy = false
                if pending {
                    pending = false
                    if document.part.evaluationID != published?.snapshot.evaluation { queue(document) }
                }
            }
        }
        do {
            let previous = published?.digest ?? initialDigest
            let revision = document.part.package.manifest.revision
            let snapshot = try capture(document, settings: settings)
            let bytes = try await Task.detached(priority: .userInitiated) { try snapshot.encode() }.value
            guard id == generation, document.part.evaluationID == snapshot.evaluation else {
                throw MCPFailure("The model changed before publication. Refresh the link.")
            }
            let destination = settings.url
            try await STEPDestination.write(to: destination, replacingExisting: previous != nil || overwrite) { staged in
                if let previous {
                    let source = try Self.read(destination, limit: MacPolyLink.limit)
                    guard SHA256.hash(data: source) == previous else {
                        throw MCPFailure("The link was modified outside MacCad. Reconnect to a new file.")
                    }
                }
                try bytes.write(to: staged)
            }
            guard id == generation else { throw CancellationError() }
            discardReview()
            published = .init(snapshot: snapshot, digest: SHA256.hash(data: bytes), modelRevision: revision)
            issue = nil
        } catch {
            if id == generation { issue = error.localizedDescription }
            throw error
        }
    }

    nonisolated static func read(_ url: URL, limit: Int) throws -> Data {
        // A reused URL can cache the size of an earlier atomic publication.
        // Inspect the opened file itself, and never follow a replacement symlink.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw MCPFailure("Could not open the link file. Check the path and access.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, info.st_size <= limit else {
            throw MCPFailure("Choose a regular, nonempty link file within the size limit.")
        }
        let size = Int(info.st_size)
        var data = Data()
        data.reserveCapacity(size)
        while data.count <= size, let chunk = try file.read(upToCount:min(size + 1 - data.count, 1024 * 1024)),
              !chunk.isEmpty { data.append(chunk) }
        guard data.count == size else { throw MCPFailure("The file changed while reading. Try again.") }
        return data
    }

    private func capture(_ doc: SceneDocument, settings: Settings) throws -> MacPolyLink.Snapshot {
        let scope = doc.exportScope(), items = scope.visibleBodies
        guard scope.problems.isEmpty, (1...4096).contains(items.count) else {
            throw MCPFailure("Resolve rebuild issues and show between 1 and 4,096 bodies.")
        }
        var vertices = 0, indices = 0
        let inputs: [MacPolyLink.Input] = try items.map { item in
            guard let version = doc.part.active[item.id], let mesh = doc.part.assembledBody(version)?.scene.mesh else {
                throw MCPFailure("A linked body is unavailable. Rebuild the assembly.")
            }
            vertices += mesh.vertices.count; indices += mesh.indices.count
            guard vertices <= 3_000_000, indices <= 15_000_000, !mesh.indices.isEmpty else {
                throw MCPFailure("Link up to 3 million vertices and 5 million triangles. Hide unused bodies.")
            }
            let c = item.displayRGB, surface = item.appearance.surface
            let finish = MacPolyLink.Finish(color: [Double(c.x), Double(c.y), Double(c.z)],
                                            metallic: Double(surface?.metallic ?? 0), roughness: Double(surface?.roughness ?? 0.5),
                                            opacity: Double(item.appearance.studioOpacity))
            return .init(id: item.id, name: item.label, mesh: mesh, finish: finish)
        }
        var mask: MacPolySculpt.Mask?
        if let target = settings.target {
            guard let input = inputs.first(where: { $0.id == target }) else {
                throw MCPFailure("The sculpt target must be visible. Show it or reconnect without a target.")
            }
            mask = try MacPolySculpt.mask(body: target, in: doc.part, positions: input.positions())
        }
        let frames = settings.motion ? try MacPolyMotion.frames(in: doc, bodies: Set(inputs.map(\.id)),
           seconds: settings.seconds, fps: settings.fps, turns: settings.turns) : []
        return .init(linkID: connection, revision: UUID(), evaluation: doc.part.evaluationID,
                     sourceID: doc.part.package.manifest.documentId, inputs: inputs, frames: frames, target: settings.target, mask: mask,
                     acceptedRevision: receipt?.revision, acceptedSHA256: receipt?.sha)
    }
}
