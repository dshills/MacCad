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
        var sources: [CADID]?
        var bodyCount: Int?
        var triangles: Int?
        var drawingCount: Int?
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
            Entry(designID: $0.id, name: $0.name, revision: $0.stamp.revision,
                  sources: $0.sources, bodyCount: $0.original.active.count,
                  triangles: $0.original.visibleAssembledBodies.reduce(0) { $0 + $1.scene.mesh.indices.count / 3 },
                  drawingCount: $0.manifest.shopDrawings.count + ($0.manifest.assemblyDrawing == nil ? 0 : 1))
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

    static func catalog(_ url: URL) async throws -> Self {
        let metadata = url.appendingPathComponent("project.json")
        let attributes = try metadata.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              (attributes.fileSize ?? .max) <= 1_048_576 else { throw MCPFailure("Invalid project index.") }
        let index = try JSONDecoder().decode(Self.self, from: Data(contentsOf: metadata))
        guard index.format == 1, index.members.count <= 128, index.members.last?.designID == index.rootID else {
            throw MCPFailure("Unsupported project or missing assembly root.")
        }
        var seen = Set<CADID>(), required = Set([index.rootID])
        for entry in index.members {
            guard !seen.contains(entry.designID), (entry.sources ?? []).allSatisfy(seen.contains) else {
                throw MCPFailure("A project member is duplicated or out of dependency order.")
            }
            seen.insert(entry.designID)
            required.formUnion(entry.sources ?? [])
        }
        if index.members.allSatisfy({ $0.sources != nil }), required != seen {
            throw MCPFailure("Unexpected designs in the project.")
        }
        return index
    }

    /// The index is a hint. Check every actual package when it becomes resident.
    func load(_ entry: Entry, from url: URL) async throws -> PartPackage {
        let file = url.appendingPathComponent(entry.filename)
        let attributes = try file.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard attributes.isDirectory == true, attributes.isSymbolicLink != true else {
            throw MCPFailure("A project member redirects outside this checkpoint.")
        }
        let package = try await NativePackage.open(file)
        let m = package.manifest
        let revisions = Dictionary(uniqueKeysWithValues: members.map { ($0.designID, $0.revision) })
        guard m.documentId == entry.designID, m.revision == entry.revision,
              entry.sources.map({ $0 == EngineeringProject.Member.dependencies(m) }) ?? true,
              m.linkedAssemblies.compactMap(\.assemblySource).allSatisfy({ revisions[$0.documentID] == $0.revision }),
              m.dimensionLinks.allSatisfy({ revisions[$0.sourceDocumentID] == $0.sourceRevision }) else {
            throw MCPFailure("The checkpoint has changed or is missing a dependency. Review \(entry.name).")
        }
        return package
    }

    static func read(_ url: URL) async throws -> (Self, [CADID: PartPackage]) {
        let index = try await catalog(url)
        var packages = [CADID: PartPackage](), needed = Set([index.rootID])
        for entry in index.members {
            let package = try await index.load(entry, from: url)
            let dependencies = EngineeringProject.Member.dependencies(package.manifest)
            guard dependencies.allSatisfy({ packages[$0] != nil }) else { throw MCPFailure("Project dependency order changed.") }
            needed.formUnion(dependencies)
            packages[entry.designID] = package
        }
        guard needed == Set(packages.keys) else { throw MCPFailure("Unexpected designs in the project.") }
        return (index, packages)
    }

    @MainActor static func open(_ url: URL, in app: Application, lightweight: Bool = false, resolving: Set<CADID> = []) async throws -> (Self, DocumentWindow) {
        let index = try await catalog(url)
        let ids = Set(index.members.map(\.designID))
        guard !app.mcpWindows.contains(where: { ids.contains($0.sceneDocument.part.package.manifest.documentId) }) else {
            throw MCPFailure("Close other copies first or preview the checkpoint with Restore.")
        }
        guard resolving.isSubset(of: ids), !resolving.contains(index.rootID), lightweight || resolving.isEmpty else {
            throw MCPFailure("Choose source design IDs from this checkpoint in lightweight mode.")
        }
        let selected = lightweight ? resolving.union([index.rootID]) : ids
        let session = Session(url: url, index: index)
        let windows = try await session.load(selected, in: app)
        guard let root = windows.last else { throw MCPFailure("Empty project.") }
        app.engineeringProject.archives[root.sceneDocument.projectHistory.sessionId] = session
        return (index, root)
    }

    @MainActor final class Session {
        let url: URL
        let index: ProjectArchive
        var handles = [CADID: CADID]()
        init(url: URL, index: ProjectArchive) { self.url = url; self.index = index }

        func missing(in app: Application) -> [Entry] {
            let live = Set(app.mcpWindows.map { $0.sceneDocument.projectHistory.sessionId })
            return index.members.filter { entry in
                guard let handle = handles[entry.designID] else { return true }
                return !live.contains(handle)
            }
        }

        func load(_ selected: Set<CADID>, in app: Application) async throws -> [DocumentWindow] {
            let missingIDs = Set(missing(in: app).map(\.designID))
            guard !selected.isEmpty, selected.isSubset(of: missingIDs) else {
                throw MCPFailure("Choose an unresolved member of this checkpoint.")
            }
            let latest = try await ProjectArchive.catalog(url)
            guard latest.snapshotID == index.snapshotID else { throw MCPFailure("The checkpoint was replaced.") }
            var opened = [DocumentWindow]()
            do {
                for entry in index.members where selected.contains(entry.designID) {
                    try Task.checkCancellation()
                    let package = try await index.load(entry, from: url)
                    guard !app.mcpWindows.contains(where: { $0.sceneDocument.part.package.manifest.documentId == entry.designID }) else {
                        throw MCPFailure("Close the other copy of \(entry.name) before resolving it.")
                    }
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
                try Task.checkCancellation()
                if selected == missingIDs {
                    guard let root = (opened + app.mcpWindows).first(where: {
                        $0.sceneDocument.part.package.manifest.documentId == index.rootID
                    }) else { throw MCPFailure("The project root was closed.") }
                    let graph = try EngineeringProject.graph(root.sceneDocument, in: app)
                    guard Set(graph.map(\.id)) == Set(index.members.map(\.designID)) else {
                        throw MCPFailure("Project membership changed.")
                    }
                }
                for window in opened {
                    handles[window.sceneDocument.part.package.manifest.documentId] = window.sceneDocument.projectHistory.sessionId
                }
                return opened
            } catch {
                for window in opened.reversed() where !window.sceneDocument.dirty { window.window?.close() }
                throw error
            }
        }
    }
}

extension ProjectArchive {
    struct Issue: Codable, Sendable {
        struct File: Codable, Sendable {
            let designID: CADID
            let revision: UInt64
            let name: String
            let bytes: Int
        }
        let snapshotID: CADID
        let branch: String
        let files: [File]
    }

    /// A revision and its drawings become visible together or not at all.
    @MainActor static func issue(_ nodes: [EngineeringProject.Member], to url: URL, branch: String,
                                 in app: Application) async throws -> Issue {
        let fm = FileManager.default
        guard url.pathExtension.lowercased() == "maccadproject", !fm.fileExists(atPath: url.path) else {
            throw MCPFailure("Choose a new .maccadproject directory for this revision.")
        }
        let staging = url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).maccadproject")
        let snapshot = try await write(nodes, to: staging, branch: branch, in: app)
        defer { try? fm.removeItem(at: staging) }
        let output = staging.appendingPathComponent("Workshop")
        try fm.createDirectory(at: output, withIntermediateDirectories: false)
        var files = [Issue.File]()
        for node in nodes {
            try Task.checkCancellation()
            let geometry = node.window.sceneDocument.geometry, part = node.original
            if node.manifest.designRequirements != nil {
                let requirements = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: node.manifest)
                let report = try await MacCadMCP.regression(requirements, on: part, geometry: geometry)
                guard report["passed"] as? Bool == true else { throw MCPFailure("\(node.name) failed its saved design requirements.") }
            }
            func emit(_ data: Data, _ label: String) throws {
                let name = "\(node.id)-r\(node.stamp.revision)-\(label)"
                try data.write(to: output.appendingPathComponent(name), options: .withoutOverwriting)
                files.append(Issue.File(designID: node.id, revision: node.stamp.revision, name: name, bytes: data.count))
            }
            if !part.active.isEmpty {
                try emit(PartsListCSV.data(for: PartsList.build(from: part)), "parts.csv")
            }
            if let layout = node.manifest.assemblyDrawing {
                let drawing = try await AssemblyDrawing.prepare(for: part, geometry: geometry, settings: layout)
                let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(layout, title: node.name) }
                try emit(ShopDrawingExportFormat.pdf.encode(pdf), "assembly.pdf")
            }
            for layout in node.manifest.shopDrawings {
                try Task.checkCancellation()
                let sheet = try await ShopDrawingSheet.prepare(forBodyID: layout.bodyID, sectionPosition: layout.sectionPosition,
                    sectionAxis: layout.sectionAxis, sectionReversed: layout.sectionReversed, includesHiddenEdges: layout.hiddenEdges,
                    includesIsometricView: layout.isometricView, in: part, geometry: geometry)
                for format in [ShopDrawingExportFormat.pdf, .dxf] {
                    let drawing = try await ShopDrawingPDF.renderPreview {
                        try ShopDrawingPDF.render(sheet, dimensions: layout.dimensions, centerMarks: layout.centerMarks,
                            boltCircles: layout.boltCircles, holeDimensionGuides: layout.holeDimensionGuides,
                            hiddenEdges: layout.hiddenEdges, isometricView: layout.isometricView,
                            turningAxis: format == .pdf ? layout.turningAxis : nil, holeTable: format == .pdf ? layout.holeTable : nil,
                            turningTolerances: layout.turningTolerances, shaftDimensions: layout.shaftDimensions,
                            rimCallouts: layout.rimCallouts, paperSize: layout.paperSize, printScale: layout.printScale,
                            titleBlock: layout.titleBlock, overallTolerances: layout.overallTolerances, detailView: layout.detailView,
                            pocketDimensions: layout.pocketDimensions, captureVectors: format != .pdf)
                    }
                    try emit(await encoded(drawing, as: format), "\(layout.bodyID).\(format.rawValue)")
                }
            }
        }
        let issue = Issue(snapshotID: snapshot.snapshotID, branch: snapshot.branch, files: files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(issue).write(to: output.appendingPathComponent("index.json"))
        try EngineeringProject.validate(nodes.map(\.stamp), in: app)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: url)
        return issue
    }

    /// Flattening and masking a detailed sheet can take a while. Keep it off the main actor.
    @concurrent nonisolated private static func encoded(_ drawing: ShopDrawingPDF, as format: ShopDrawingExportFormat) async throws -> Data {
        try format.encode(drawing)
    }
}

extension ProjectArchive {
    struct Revision: Encodable, Identifiable, Sendable {
        var id: URL { location }
        let location: URL
        let branch: String
        let created: Date
        let snapshotID, rootID: CADID
        let revision: UInt64
        let usedBy: [String]
        let indexed: Bool
        let issued: Bool
    }

    /// Inspect immediate, explicitly selected project directories, never geometry.
    static func history(in folder: URL, containing target: CADID) async throws -> (rows: [Revision], invalid: [String]) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let fm = FileManager.default
        let paths = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            .filter { $0.pathExtension.lowercased() == "maccadproject" }
        guard paths.count <= 256 else { throw MCPFailure("Choose a folder with at most 256 project checkpoints.") }
        var rows = [Revision](), invalid = [String]()
        for path in paths {
            try Task.checkCancellation()
            do {
                let values = try path.resourceValues(forKeys: keys)
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    invalid.append(path.lastPathComponent)
                    continue
                }
                let index = try await catalog(path)
                guard let member = index.members.first(where: { $0.designID == target }) else { continue }
                var dependent = Set([target]), consumers = [String]()
                for item in index.members where !dependent.isDisjoint(with: item.sources ?? []) {
                    dependent.insert(item.designID)
                    consumers.append(item.name)
                }
                let indexed = index.members.allSatisfy { $0.sources != nil }
                let issued = fm.fileExists(atPath: path.appendingPathComponent("Workshop/index.json").path)
                rows.append(Revision(location: path, branch: index.branch, created: index.created,
                                     snapshotID: index.snapshotID, rootID: index.rootID, revision: member.revision,
                                     usedBy: consumers, indexed: indexed, issued: issued))
            } catch { invalid.append(path.lastPathComponent) }
        }
        return (rows.sorted { $0.created > $1.created }, invalid.sorted())
    }

    /// Adopt the chosen design's native history. Relink it against live prerequisites
    /// and preserve all unrelated members, even when checkpoint revisions coincide.
    @MainActor static func adopting(_ design: CADID, from url: URL, into nodes: [EngineeringProject.Member]) async throws -> [CADID: PartPackage] {
        let index = try await catalog(url)
        guard let entry = index.members.first(where: { $0.designID == design }),
              let current = nodes.first(where: { $0.id == design }) else { throw MCPFailure("Choose a checkpoint containing this design.") }
        let saved = try await index.load(entry, from: url)
        guard EngineeringProject.Member.dependencies(saved.manifest) == current.sources else {
            throw MCPFailure("Dependencies changed. Open the other project separately.")
        }
        return [design: saved]
    }
}
