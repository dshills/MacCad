import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

/// Self-contained local checkpoint. No paths or executable instructions are read from metadata.
struct ProjectArchive: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let designID: CADID
        let name: String
        let revision: UInt64
        var filename: String { "\(designID).maccad" }
    }
    let format: Int
    let snapshotID: CADID
    let branch: String
    let rootID: CADID
    let members: [Entry]
    let created: Date

    @MainActor static func write(_ nodes: [EngineeringProject.Member], to url: URL, branch: String,
                                 in app: Application) async throws -> Self {
        let title = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = nodes.last, !title.isEmpty, title.count <= 100, nodes.count <= 128,
              url.pathExtension.lowercased() == "maccadproject" else { throw MCPFailure("Use a branch name and a new .maccadproject directory.") }
        let index = Self(format: 1, snapshotID: CADID(), branch: title, rootID: root.id, members: nodes.map {
            Entry(designID: $0.id, name: $0.name, revision: $0.stamp.revision)
        }, created: Date())
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { throw MCPFailure("Choose a new project path. Checkpoints are never overwritten.") }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).project")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var revisions = [CADID: UInt64]()
        for (node, entry) in zip(nodes, index.members) {
            try Task.checkCancellation()
            guard node.original.rebuildIssues.isEmpty,
                  node.manifest.linkedAssemblies.compactMap(\.assemblySource).allSatisfy({ revisions[$0.documentID] == $0.revision }),
                  node.manifest.dimensionLinks.allSatisfy({ revisions[$0.sourceDocumentID] == $0.sourceRevision }) else {
                throw MCPFailure("Refresh stale links and repair \(node.name) before saving a checkpoint.")
            }
            revisions[node.id] = entry.revision
            _ = try await NativePackage.save(node.original.package, to: staging.appendingPathComponent(entry.filename))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: staging.appendingPathComponent("project.json"), options: .atomic)
        try EngineeringProject.validate(nodes.map(\.stamp), in: app)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: url)
        return index
    }

    static func read(_ url: URL) async throws -> (Self, [CADID: PartPackage]) {
        let metadata = url.appendingPathComponent("project.json")
        let attributes = try metadata.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? .max) <= 1_048_576 else { throw MCPFailure("Invalid project index.") }
        let index = try JSONDecoder().decode(Self.self, from: Data(contentsOf: metadata))
        guard index.format == 1, index.members.count <= 128, index.members.last?.designID == index.rootID else {
            throw MCPFailure("Unsupported project or missing assembly root.")
        }
        var packages = [CADID: PartPackage](), needed = Set([index.rootID])
        for entry in index.members {
            let file = url.appendingPathComponent(entry.filename)
            guard packages[entry.designID] == nil,
                  try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw MCPFailure("A project member is duplicated or redirects outside this checkpoint.")
            }
            let package = try await NativePackage.open(file)
            let m = package.manifest
            guard m.documentId == entry.designID, m.revision == entry.revision,
                  m.linkedAssemblies.compactMap(\.assemblySource).allSatisfy({ packages[$0.documentID]?.manifest.revision == $0.revision }),
                  m.dimensionLinks.allSatisfy({ packages[$0.sourceDocumentID]?.manifest.revision == $0.sourceRevision }) else {
                throw MCPFailure("The checkpoint has changed or is missing a dependency. Review \(entry.name).")
            }
            needed.formUnion(EngineeringProject.Member.dependencies(m))
            packages[entry.designID] = package
        }
        guard needed == Set(packages.keys) else { throw MCPFailure("Unexpected designs in the project.") }
        return (index, packages)
    }

    @MainActor static func open(_ url: URL, in app: Application) async throws -> (Self, DocumentWindow) {
        let (index, packages) = try await read(url)
        let ids = Set(index.members.map(\.designID))
        guard !app.mcpWindows.contains(where: { ids.contains($0.sceneDocument.part.package.manifest.documentId) }) else {
            throw MCPFailure("Close other copies first or preview the checkpoint with Restore.")
        }
        var opened = [DocumentWindow]()
        do {
            for entry in index.members {
                try Task.checkCancellation()
                guard let package = packages[entry.designID] else { throw MCPFailure("Missing project member.") }
                let window = try app.mcpNewWindow()
                opened.append(window)
                await window.sceneDocument.openProjectMember(package).value
                let doc = window.sceneDocument
                guard doc.part.rebuildIssues.isEmpty, doc.part.package.manifest.documentId == entry.designID,
                      doc.part.package.manifest.revision == entry.revision else {
                    throw MCPFailure(doc.error ?? "Unable to rebuild the project member.")
                }
                window.window?.title = entry.name
            }
            guard let root = opened.last else { throw MCPFailure("Empty project.") }
            _ = try EngineeringProject.graph(root.sceneDocument, in: app)
            return (index, root)
        } catch {
            for window in opened.reversed() where !window.sceneDocument.dirty { window.window?.close() }
            throw error
        }
    }
}
