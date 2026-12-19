import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var stackSchema: Object {
        modelingObject(["bodies": array(string, min: 2, max: 64, unique: true),
                        "pointMM": xyz, "axis": xyz, "diameterMM": number],
                       requiring: ["bodies", "pointMM", "axis", "diameterMM"])
    }

    func stackPackages(_ args: Arguments, in root: SceneDocument) async throws -> [CADID: PartPackage] {
        let nodes = try EngineeringProject.graph(root, in: application)
        let drill = try StackDrill(bodies: args.required("bodies"), point: args.required("pointMM"),
                                   axis: args.required("axis"), diameter: args.required("diameterMM"))
        let parts = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.original) })
        let packages = try await drill.packages(root: root.part, designs: parts, geometry: root.geometry)
        try EngineeringProject.validate(nodes.map(\.stamp), in: application)
        return packages
    }
}

struct StackDrill {
    let bodies: [CADID], point: SIMD3<Double>, axis: SIMD3<Double>, diameter: Double

    init(bodies: [CADID], point: SIMD3<Double>, axis: SIMD3<Double>, diameter: Double) throws {
        guard (2...64).contains(bodies.count), Set(bodies).count == bodies.count else {
            throw MCPFailure("Choose 2–64 distinct solids in the assembled design.")
        }
        guard simd_length(point).isFinite, simd_length(axis).isFinite, simd_length(axis) > 1e-10,
              diameter.isFinite, diameter > 0 else {
            throw MCPFailure("Enter a finite point, a nonzero axis toward the tool and a positive diameter.")
        }
        self.bodies = bodies; self.point = point; self.axis = simd_normalize(axis); self.diameter = diameter
    }

    /// A child link stores the *assembled* child solid. Follow its output map
    /// through each occurrence and apply each solved component pose exactly once.
    private func resolve(_ id: CADID, in root: PartEvaluation, designs: [CADID: PartEvaluation]) throws
        -> (PartEvaluation, EvaluatedBody, AssemblyRigidPose) {
        var part = root, target = id, pose = AssemblyRigidPose.identity, visited = Set<CADID>()
        while true {
            let model = part.package.manifest
            guard visited.insert(model.documentId).inserted, let version = part.active[target],
                  let body = part.versions[version], part.assembledBody(version) != nil else {
                throw MCPFailure("A drill target is unavailable. Rebuild the assembly and select active bodies.")
            }
            pose = pose.composed(with: part.placementFromComponentLocal(for: version))
            guard let feature = model.linkedAssemblies.first(where: { $0.outputs.contains { $0.bodyId == target } }),
                  let link = feature.assemblySource, let index = feature.outputs.firstIndex(where: { $0.bodyId == target }) else {
                return (part, body, pose)
            }
            guard feature.id == version.featureId else {
                throw MCPFailure("This linked solid has downstream assembly features. Drill its unmodified source occurrence.")
            }
            guard let child = designs[link.documentID], child.package.manifest.revision == link.revision,
                  link.bodyIDs.indices.contains(index) else {
                throw MCPFailure("Open and refresh every linked drill target before previewing the stack.")
            }
            part = child; target = link.bodyIDs[index]
        }
    }

    func packages(root: PartEvaluation, designs: [CADID: PartEvaluation], geometry: GeometryService) async throws -> [CADID: PartPackage] {
        var updates = [CADID: PartPackage](), used = [CADID: Set<CADID>]()
        for id in bodies {
            try Task.checkCancellation()
            let (part, body, pose) = try resolve(id, in: root, designs: designs)
            let model = part.package.manifest, design = model.documentId
            guard used[design, default: []].insert(body.id).inserted else {
                throw MCPFailure("Two targets share one source solid. Select it once or make an independent part first.")
            }
            let local = pose.inverse
            let entry = try await entrance(on: body, point: local.point(point), normal: local.rotation.act(axis), geometry: geometry)
            let delta = entry.location - entry.frame.origin
            let center = Point2(simd_dot(delta, entry.frame.xDirection), simd_dot(delta, entry.frame.yDirection))
            let hole = try HoleParameters(frame: entry.frame, center: center, diameter: diameter, depth: .throughAll)
            let feature = Feature(.hole(hole), inputs: [.target(body.version), .face(body.version, entry.key)],
                                  name: "Stack Drill", componentID: model.componentOwner(ofBody: body.id))
            updates[design, default: part.package].manifest.features.append(feature)
        }
        return updates
    }

    private func entrance(on body: EvaluatedBody, point: SIMD3<Double>, normal: SIMD3<Double>, geometry: GeometryService)
        async throws -> (key: String, location: SIMD3<Double>, frame: SketchFrame) {
        let mesh = body.scene.mesh, solid = body.scene.solid
        var best: (key: String, distance: Double, location: SIMD3<Double>)?
        for ordinal in mesh.planarFaceKeys.sorted() {
            try Task.checkCancellation()
            guard let key = mesh.faceReferences[ordinal] else { continue }
            let plane = try await geometry.plane(ofFace: key, on: solid, meshOrdinal: ordinal)
            guard simd_dot(plane.normal, normal) > 0,
                  simd_length(simd_cross(plane.normal, normal)) <= 1e-8 else { continue }
            let distance = simd_dot(plane.origin - point, normal)
            let hit = point + distance * normal
            guard distance > (best?.distance ?? -.infinity),
                  try await geometry.contains(hit, onPlanarFace: key, of: solid, meshOrdinal: ordinal) else { continue }
            best = (key, distance, hit)
        }
        guard let best else {
            throw MCPFailure("The drill line misses a perpendicular entry face on \(body.id). Check point, axis and face openings.")
        }
        let frame = try await geometry.frame(of: best.key, on: solid)
        return (best.key, best.location, frame)
    }
}
