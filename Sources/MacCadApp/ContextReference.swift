import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI

extension ContextReference {
    func anchoredFeature(using body: EvaluatedBody, parent: PartEvaluation, occurrence: CADID,
                         in source: PartEvaluation, geometry: GeometryService, updating old: Feature?) async throws -> Feature {
        let selected = try await feature(using: body, in: source, geometry: geometry)
        guard let mesh = parent.versions[body.version]?.scene.mesh else { throw MCPFailure("The original neighbor is missing.") }
        let kind: AssemblyReferenceAnchor.Kind, key: String?, clearance: Double
        switch self {
        case let .project(_, face?, nil, _): kind = .boundary; key = mesh.faceReferences[face]; clearance = 0
        case let .project(_, nil, edge?, _): kind = .edge; key = mesh.edgeReferences[edge]; clearance = 0
        case let .extrude(_, face, gap): kind = .stop; key = mesh.faceReferences[face]; clearance = gap
        default: throw MCPFailure("Choose a single neighbor reference.")
        }
        guard let key, !key.isEmpty else { throw MCPFailure("Cannot save a persistent reference to this neighbor.") }
        var result = old ?? selected
        let ids: [CADID]
        switch selected.parameters {
        case .sketch(let projected):
            ids = old?.contextAnchor?.entities ?? projected.entities.map(\.id)
            guard case .sketch(var parameters) = result.parameters, ids.count == projected.entities.count,
                  Set(ids).count == ids.count else {
                throw MCPFailure("The projected boundary changed topology. Create a new sketch to preserve existing references.")
            }
            if old != nil {
                var draft = parameters.draft
                for (entity, id) in zip(projected.entities, ids) {
                    try SketchProjection.update(entity.curve, entity: id, in: &draft)
                }
                parameters.entities = draft.entities
                result.parameters = .sketch(parameters)
            }
        case .extrude(let measured):
            ids = []
            guard case .extrude(var p) = result.parameters, p.mode == .newBody, p.extent == .distance,
                  p.startOffset == nil, p.reverseDistance == nil, p.direction == .normal || p.direction == .reverse,
                  result.expressions.isEmpty else {
                throw MCPFailure("Restore the single-distance, unbound extrusion before refreshing its stop.")
            }
            p.distance = measured.distance; p.direction = measured.direction
            result.parameters = .extrude(p)
        default: throw MCPFailure("Only context sketches and extrusions can be refreshed.")
        }
        let model = parent.package.manifest
        result.contextAnchor = .init(parent: model.documentId, occurrence: occurrence, neighbor: body.id,
                                     parentRevision: model.revision, kind: kind, key: key, entities: ids, clearance: clearance)
        return result
    }
}

extension AssemblyEditingContext {
    func references(in source: SceneDocument) -> [Feature] {
        guard let id = parent?.sceneDocument.part.package.manifest.documentId else { return [] }
        return source.part.package.manifest.features.filter {
            $0.contextAnchor?.parent == id && $0.contextAnchor?.occurrence == featureID
        }
    }
}

extension MacCadMCP {
    func refreshContext(_ id: CADID, in source: SceneDocument, context: AssemblyEditingContext) throws -> Object {
        guard let existing = context.references(in: source).first(where: { $0.id == id && $0.enabled }),
              let anchor = existing.contextAnchor, let parent = context.parent?.sceneDocument.part,
              let version = parent.active[anchor.neighbor], let mesh = parent.versions[version]?.scene.mesh else {
            throw MCPFailure("Choose an enabled reference from this occurrence with its original neighbor present.")
        }
        let reference: ContextReference
        switch (existing.parameters, existing.inputs.first, anchor.kind) {
        case let (.sketch(p), .datum(plane)?, kind) where kind != .stop:
            guard existing.componentID == nil, p.planeAngle == nil else {
                throw MCPFailure("Restore the original datum support and orientation before refreshing.")
            }
            let face = kind == .boundary ? mesh.faceOrdinal(for: anchor.key) : nil
            let edge = kind == .edge ? mesh.edgeOrdinal(for: anchor.key) : nil
            guard face != nil || edge != nil else { throw MCPFailure("The saved boundary or edge no longer resolves. Project a new reference.") }
            reference = .project(plane: plane, face: face, edge: edge, offset: p.planeOffset)
        case let (.extrude, .profile(sketch)?, .stop):
            guard let face = mesh.faceOrdinal(for: anchor.key) else { throw MCPFailure("The saved stop face no longer resolves.") }
            reference = .extrude(sketch: sketch, face: face, clearance: anchor.clearance)
        default: throw MCPFailure("This feature no longer has its original context support.")
        }
        return try previewContext(reference, body: anchor.neighbor, in: source, context: context, updating: existing)
    }
}

@MainActor struct AssemblyReferenceMenu: View {
    let document: SceneDocument, context: AssemblyEditingContext

    var body: some View {
        let saved = context.references(in: document)
        if !saved.isEmpty {
            Divider()
            Menu("Preview Refresh") {
                ForEach(saved) { feature in
                    Button("\(feature.name) · r\(feature.contextAnchor?.parentRevision ?? 0)") {
                        guard let app = NSApp.delegate as? Application else { return }
                        do {
                            _ = try MacCadMCP(application: app).refreshContext(feature.id, in: document, context: context)
                        } catch { document.report(error) }
                    }.disabled(!feature.enabled)
                }
            }
        }
    }
}
