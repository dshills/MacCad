import Foundation
import MacCadSketch

public struct ConfigurationBody: Identifiable, Sendable {
    public let id: CADID
    public let name: String
    public let solidCount: Int
    public let volume: Double
    public let minimum: SIMD3<Double>
    public let maximum: SIMD3<Double>
    public var size: SIMD3<Double> { maximum - minimum }

    init(body: EvaluatedBody, name: String) {
        let properties = body.scene.properties
        id = body.id
        self.name = name
        solidCount = properties.solidCount
        volume = properties.volume
        minimum = properties.minimum
        maximum = properties.maximum
    }
}

/// A comparison issued by the current history. Each successful row retains
/// its verified candidate, including identities allocated during that rebuild.
public struct ConfigurationComparison: Sendable {
    public static let maximumVariants = 8
    public static let maximumTriangles = 250_000
    public static let maximumMeshBytes = 64 * 1024 * 1024

    public struct Row: Identifiable, Sendable {
        public let id: CADID
        public let name: String
        public let bodies: [ConfigurationBody]
        public let error: String?
        let candidate: PartHistory.Candidate?

        public var result: PartEvaluation? { candidate?.result }
    }

    let request: UUID
    let generation: UUID
    public let rows: [Row]
    public var id: UUID { request }
    public var canExportSTLArchive: Bool {
        (1...Self.maximumVariants).contains(rows.count) && rows.allSatisfy { $0.candidate != nil && !$0.bodies.isEmpty }
    }
}

public struct ConfigurationMeshBudget {
    private var meshIDs: Set<UUID>
    private var bufferIDs: Set<UUID>
    private(set) var triangles = 0
    private(set) var bytes = 0

    /// For independent display samples that can outlive the original model.
    public init() {
        meshIDs = []
        bufferIDs = []
    }

    init(live: PartEvaluation) {
        // A comparison expires when its live history changes. Only additional
        // meshes retained by the preview rows consume the comparison budget.
        meshIDs = Set(live.versions.values.lazy.map { $0.scene.mesh.id })
        meshIDs.formUnion(live.assembly.bodies.values.lazy.map { $0.scene.mesh.id })
        bufferIDs = Set(live.versions.values.lazy.map { $0.scene.mesh.bufferID })
        bufferIDs.formUnion(live.assembly.bodies.values.lazy.map { $0.scene.mesh.bufferID })
    }

    mutating func retain(_ result: PartEvaluation) throws {
        // A retained candidate keeps historical and authored meshes as well
        // as those posed for the viewport. Reused meshes share their storage.
        let meshes = result.versions.values.map { $0.scene.mesh } + result.assembly.bodies.values.map { $0.scene.mesh }
        try retain(meshes)
    }

    public mutating func retain(_ meshes: [DisplayMesh]) throws {
        var next = self
        for mesh in meshes where next.meshIDs.insert(mesh.id).inserted {
            next.bytes += mesh.referenceStorageBytes
            if next.bufferIDs.insert(mesh.bufferID).inserted {
                next.triangles += mesh.indices.count / 3
                next.bytes += mesh.bufferStorageBytes
            }
            guard next.triangles <= ConfigurationComparison.maximumTriangles,
                  next.bytes <= ConfigurationComparison.maximumMeshBytes else {
                throw SketchError.invalid("These variants would add more than 250,000 display triangles or 64 MiB of mesh data. Compare fewer variants or simplify the part.")
            }
        }
        self = next
    }
}
