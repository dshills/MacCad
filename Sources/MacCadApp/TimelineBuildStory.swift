import Foundation
import MacCadCore
import MacCadSketch

enum TimelineBuildStory {
    struct Key: Hashable, Sendable {
        let documentID: CADID
        let revision: UInt64
        let evaluationID: UUID
        let featureID: CADID

        init(part: PartEvaluation, featureID: CADID) {
            documentID = part.package.manifest.documentId
            revision = part.package.manifest.revision
            evaluationID = part.evaluationID
            self.featureID = featureID
        }
    }

    struct Summary: Equatable, Sendable {
        let bodyCount: Int
        let solidCount: Int
        let volume: Double
    }

    struct Story: Sendable {
        let before: Summary
        let after: Summary
        let added: [CADID]
        let changed: [CADID]
        let removed: [CADID]
        var addedCount: Int { added.count }
        var changedCount: Int { changed.count }
        var removedCount: Int { removed.count }
        let beforeImage: Data?
        let afterImage: Data?

        var volumeChange: Double { after.volume - before.volume }
    }

    private struct Unavailable: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func build(part: PartEvaluation, featureID: CADID, includingImages: Bool = true) async throws -> Story {
        try Task.checkCancellation()
        let steps = part.package.manifest.features
        guard let index = steps.firstIndex(where: { $0.id == featureID }) else {
            throw Unavailable(message: "This feature is no longer in the history.")
        }
        switch part.states[featureID] {
        case .valid: break
        case .suppressed:
            throw Unavailable(message: "This feature is suppressed and makes no change to the model.")
        case .failed(let message), .blocked(let message):
            throw Unavailable(message: message)
        case nil:
            throw Unavailable(message: "This feature has not finished rebuilding.")
        }
        for step in steps[..<index] {
            if let message = part.states[step.id]?.message {
                throw Unavailable(message: "The model before this feature is incomplete. \(step.name): \(message)")
            }
            if part.states[step.id] == nil {
                throw Unavailable(message: "The model before this feature has not finished rebuilding.")
            }
        }

        let before = part.bodies(before: featureID)
        let after = index + 1 < steps.endIndex ? part.bodies(before: steps[index + 1].id) : part.bodies
        let beforeSummary = try summarize(before, rendering: includingImages)
        let afterSummary = try summarize(after, rendering: includingImages)
        let previous = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let nextIDs = Set(after.map(\.id))
        var added = [CADID](), changed = [CADID]()
        let visibleAfter = try after.map { body in
            let affected: Bool
            if let old = previous[body.id] {
                affected = try geometryChanged(from: old, to: body)
                if affected { changed.append(body.id) }
            } else {
                added.append(body.id)
                affected = true
            }
            return (mesh: body.scene.mesh, affected: affected)
        }
        let removed = before.map(\.id).filter { !nextIDs.contains($0) }
        var images: (before: Data?, after: Data?) = (nil, nil)
        if includingImages {
            images = try await PartLibraryThumbnail.renderStory(before: before.map { $0.scene.mesh }, after: visibleAfter)
        }
        try Task.checkCancellation()
        return Story(before: beforeSummary, after: afterSummary, added: added, changed: changed, removed: removed,
                     beforeImage: images.before, afterImage: images.after)
    }

    private static func summarize(_ bodies: [EvaluatedBody], rendering: Bool) throws -> Summary {
        var solidCount = 0, volume = 0.0, triangles = 0, vertices = 0
        for body in bodies {
            try Task.checkCancellation()
            let solid = body.scene.properties, mesh = body.scene.mesh
            let minimum = solid.minimum, maximum = solid.maximum
            guard solid.solidCount > 0, solid.volume.isFinite, solid.volume > 0,
                  minimum.x.isFinite, minimum.y.isFinite, minimum.z.isFinite,
                  maximum.x.isFinite, maximum.y.isFinite, maximum.z.isFinite,
                  minimum.x <= maximum.x, minimum.y <= maximum.y, minimum.z <= maximum.z,
                  !mesh.indices.isEmpty else {
                throw Unavailable(message: "The history frame has no validated native solid geometry.")
            }
            solidCount += solid.solidCount
            volume += solid.volume
            triangles += mesh.indices.count / 3
            vertices += mesh.vertices.count
        }
        guard volume.isFinite else { throw Unavailable(message: "The native volume exceeds the history preview limit.") }
        guard !rendering || triangles <= 25_000 else {
            throw Unavailable(message: "This history frame exceeds 25,000 triangles. Inspect an earlier feature.")
        }
        guard !rendering || vertices <= 400_000 else {
            throw Unavailable(message: "This history frame has too many display vertices. Inspect an earlier feature.")
        }
        return .init(bodyCount: bodies.count, solidCount: solidCount, volume: volume)
    }

    private static func geometryChanged(from previous: EvaluatedBody, to current: EvaluatedBody) throws -> Bool {
        if previous.version == current.version || previous.scene.mesh.id == current.scene.mesh.id { return false }
        let before = previous.scene.properties, after = current.scene.properties
        let oldMesh = previous.scene.mesh, newMesh = current.scene.mesh
        guard before.volume == after.volume, before.solidCount == after.solidCount,
              oldMesh.vertices.count == newMesh.vertices.count, oldMesh.indices == newMesh.indices else { return true }
        for index in oldMesh.vertices.indices {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            if oldMesh.worldPoint(oldMesh.vertices[index].position) != newMesh.worldPoint(newMesh.vertices[index].position) { return true }
        }
        return false
    }
}
