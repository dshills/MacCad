import Combine
import Foundation
import MacCadCore
import MacCadPersistence

@MainActor
final class SceneDocument: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let name: String
        let scene: SolidScene
    }

    @Published private(set) var entry: Entry?
    @Published private(set) var isWorking = false
    @Published private(set) var isExporting = false
    @Published private(set) var error: String?
    @Published private(set) var exportedName: String?
    @Published var camera = Camera()

    let geometry: GeometryService
    private var load: Task<Void, Never>?
    private var export: Task<Void, Never>?
    private var revision = 0

    init(geometry: GeometryService) {
        self.geometry = geometry
    }

    @discardableResult
    func showBox() -> Task<Void, Never> {
        let geometry = geometry
        return replaceScene(name: "Box") {
            let solid = try await geometry.box(width: 60, depth: 40, height: 25)
            return try await geometry.scene(for: solid)
        }
    }

    @discardableResult
    func openSTEP(_ url: URL) -> Task<Void, Never> {
        let geometry = geometry
        return replaceScene(name: url.deletingPathExtension().lastPathComponent) {
            let solid = try await geometry.readSTEP(url)
            return try await geometry.scene(for: solid)
        }
    }

    @discardableResult
    func exportSTEP(to url: URL) -> Task<Void, Never>? {
        guard let solid = entry?.scene.solid, !isWorking, !isExporting else { return nil }
        let geometry = geometry
        isExporting = true
        error = nil
        exportedName = nil
        let operation = Task { [weak self] in
            defer { self?.isExporting = false }
            do {
                try await STEPDestination.write(to: url) { stagedFile in
                    try await geometry.writeSTEP(solid, to: stagedFile)
                }
                self?.exportedName = url.lastPathComponent
            } catch is CancellationError {
                // The staged output has been cleaned up.
            } catch {
                self?.error = error.localizedDescription
            }
        }
        export = operation
        return operation
    }

    func fit() {
        camera.fit(minimum: entry?.scene.properties.minimum, maximum: entry?.scene.properties.maximum)
    }

    func cancelLoad() {
        revision += 1
        load?.cancel()
        load = nil
        isWorking = false
    }

    func cancelOperations() {
        cancelLoad()
        export?.cancel()
    }

    private func replaceScene(name: String, loadScene: @escaping () async throws -> SolidScene) -> Task<Void, Never> {
        cancelLoad()
        let request = revision
        error = nil
        exportedName = nil
        isWorking = true
        let operation = Task { [weak self] in
            defer {
                if self?.revision == request { self?.isWorking = false }
            }
            do {
                let scene = try await loadScene()
                guard let self, !Task.isCancelled, self.revision == request else { return }
                self.entry = Entry(name: name, scene: scene)
                self.fit()
            } catch is CancellationError {
                // A canceled or superseded load cannot publish a scene.
            } catch {
                if self?.revision == request { self?.error = error.localizedDescription }
            }
        }
        load = operation
        return operation
    }
}
