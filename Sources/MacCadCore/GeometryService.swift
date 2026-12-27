import simd
import Darwin
import Foundation
import OSLog
import os
import MacCadGeometry
import MacCadSketch

/// A STEP read or replacement creates and uses its coordinator on the
/// thread doing the I/O. Only cancel(), which Foundation permits on any
/// thread, can run concurrently. Never hold the lock while waiting for access.
public struct STEPFileAccess: Sendable {
    private struct State {
        var coordinator: NSFileCoordinator?
        var cancelled = false
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}

    public func cancel() {
        state.withLockUnchecked {
            $0.cancelled = true
            $0.coordinator?.cancel()
        }
    }

    public func perform<T>(_ operation: (NSFileCoordinator) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        try state.withLockUnchecked {
            guard !$0.cancelled else { throw CancellationError() }
            guard $0.coordinator == nil else { throw CocoaError(.fileLocking) }
            $0.coordinator = coordinator
        }
        defer { state.withLockUnchecked { $0.coordinator = nil } }
        return try operation(coordinator)
    }
}

public struct GeometryFailure: LocalizedError, Sendable {
    public enum Kind: Sendable {
        case missingInput, invalidInput, unsupportedTopology, emptyResult, multipleResults, noMaterialEffect
        case invalidShape, file, kernel, reference
    }
    public let kind: Kind
    public let message: String
    public let fields: [ModelInputError.Field]
    /// Zero-based position in the affected input role when the bridge identifies one item.
    public let inputIndex: Int?
    public let affectedSketchEntities: Set<String>
    public let missingTangentEdges: [String]
    private(set) var blockingReference: BlockingReference?
    public var errorDescription: String? { message }

    init(_ status: MCGStatus, missingTangentEdges: [String] = []) {
        kind = switch status.code {
        case MCG_INVALID_INPUT: .invalidInput; case MCG_INVALID_SHAPE: .invalidShape
        case MCG_FILE_ERROR: .file; case MCG_REFERENCE_ERROR: .reference
        case MCG_MISSING_INPUT: .missingInput; case MCG_UNSUPPORTED_TOPOLOGY: .unsupportedTopology
        case MCG_EMPTY_RESULT: .emptyResult; case MCG_MULTIPLE_RESULTS: .multipleResults
        case MCG_NO_MATERIAL_EFFECT: .noMaterialEffect; default: .kernel
        }
        fields = switch status.input {
        case MCG_INPUT_PROFILE: [.profile]; case MCG_INPUT_PATH: [.path]; case MCG_INPUT_AXIS: [.axis]
        case MCG_INPUT_TARGET: [.target]; case MCG_INPUT_TOOL: [.tool]; case MCG_INPUT_EDGES: [.edges]
        case MCG_INPUT_FACES: [.faces]; case MCG_INPUT_SUPPORT: [.support]; case MCG_INPUT_AMOUNT: [.amount]
        case MCG_INPUT_FLOOR_THICKNESS: [.floorThickness]; case MCG_INPUT_CHAMFER_ANGLE: [.chamferAngle]
        case MCG_INPUT_FILLET_END_RADIUS: [.filletEndRadius]; case MCG_INPUT_DRILL_POINT_ANGLE: [.drillPointAngle]
        case MCG_INPUT_FILLET_MIDDLE_RADIUS: [.filletRadius(at: max(0, status.inputNumber - 1))]
        case MCG_INPUT_FILLET_MIDDLE_PERCENT: [.filletPercent(at: max(0, status.inputNumber - 1))]
        case MCG_INPUT_OUTWARD_THICKNESS: [.outwardThickness]
        case MCG_INPUT_THREAD_DIAMETER: [.threadDiameter]; case MCG_INPUT_THREAD_PITCH: [.threadPitch]
        case MCG_INPUT_THREAD_LENGTH: [.threadLength]; case MCG_INPUT_THREAD_START_OFFSET: [.threadStartOffset]
        case MCG_INPUT_EXTRUDE_DRAFT_ANGLE: [.extrudeDraftAngle]
        case MCG_INPUT_HOLE_END_FACE: [.endFace]; default: []
        }
        inputIndex = status.inputNumber > 0 ? status.inputNumber - 1 : nil
        message = withUnsafeBytes(of: status.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        affectedSketchEntities = withUnsafeBytes(of: status.sketchEntities) {
            Set($0.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
        }
        self.missingTangentEdges = missingTangentEdges
    }

    init(_ kind: Kind, _ message: String, fields: [ModelInputError.Field], sketchEntity: CADID? = nil,
         inputIndex: Int? = nil, blockingReference: BlockingReference? = nil) {
        self.kind = kind; self.message = message; self.fields = fields; self.inputIndex = inputIndex
        affectedSketchEntities = sketchEntity.map { [$0.description] } ?? []; missingTangentEdges = []
        self.blockingReference = blockingReference
    }

    init(_ kind: Kind, _ message: String, fields: ModelInputError.Field..., sketchEntity: CADID? = nil,
         inputIndex: Int? = nil, blockingReference: BlockingReference? = nil) {
        self.init(kind, message, fields: fields, sketchEntity: sketchEntity, inputIndex: inputIndex, blockingReference: blockingReference)
    }

    func identifyingMissingReference(from producer: CADID, fallbackRole: ModelInputError.Field) -> Self {
        var failure = self
        failure.blockingReference = BlockingReference(featureID: producer, field: fields.first ?? fallbackRole, reason: .missingReference)
        return failure
    }
}

public struct SolidProperties: Sendable {
    public let solidCount: Int, volume: Double
    public let minimum: SIMD3<Double>, maximum: SIMD3<Double>

    init(_ value: MCGProperties) {
        solidCount = value.solidCount; volume = value.volume
        minimum = value.minimum.vector; maximum = value.maximum.vector
    }
}

public struct MaterialDifference: Sendable {
    public struct Bounds: Sendable {
        public let minimum, maximum: SIMD3<Double>
    }
    /// For complex results a single conservative box keeps reports bounded.
    public let regions: [Bounds]
    public let properties: SolidProperties?
    public let mesh: DisplayMesh?
    public var volume: Double { properties?.volume ?? 0 }
}

public struct LaserCapEvidence: Sendable {
    public let thickness: Double
    public let occupiedArea: Double
}

/// A supported opening in the published solid's face map.
public struct ShellFaceOpening: Equatable, Sendable {
    public let ordinal: UInt32, normal: SIMD3<Double>, area: Double, depth: Double
}

public struct VariableFilletEndpoint: Equatable, Sendable {
    public let key: String, point: SIMD3<Double>
}

public struct BodyMassProperties: Equatable, Sendable {
    /// Cubic millimeters of solid material and square millimeters of boundary (including internal cavities).
    public let volume, surfaceArea: Double
    /// Uniform-density center of mass (mm), unit-density diagonal Ixx/Iyy/Izz and off-diagonal Ixy/Ixz/Iyz (mm⁵).
    public let centroid, inertiaDiagonal, inertiaOffDiagonal: SIMD3<Double>

    init(_ value: MCGMassProperties) {
        volume = value.volume; surfaceArea = value.surfaceArea; centroid = value.centroid.vector
        inertiaDiagonal = value.inertiaDiagonal.vector; inertiaOffDiagonal = value.inertiaOffDiagonal.vector
    }

    /// Mass in kg and centroidal inertia in kg·m² at one uniform density.
    public func weighted(densityKgM3: Double) -> (mass: Double, diagonal: SIMD3<Double>, offDiagonal: SIMD3<Double>)? {
        guard densityKgM3.isFinite, densityKgM3 > 0 else { return nil }
        let mass = (volume / 1e9) * densityKgM3
        let diagonal = (inertiaDiagonal / 1e15) * densityKgM3
        let offDiagonal = (inertiaOffDiagonal / 1e15) * densityKgM3
        guard mass.isFinite, mass > 0, (0..<3).allSatisfy({
            diagonal[$0].isFinite && diagonal[$0] > 0 && offDiagonal[$0].isFinite
        }) else { return nil }
        return (mass, diagonal, offDiagonal)
    }

    fileprivate init(geometric moments: AssemblyMoments) {
        volume = moments.volume; surfaceArea = moments.surfaceArea; centroid = moments.centroid
        inertiaDiagonal = moments.diagonal; inertiaOffDiagonal = moments.offDiagonal
    }
}

/// Assembly geometry remains in world millimeters. Each component contributes
/// mass and centroidal inertia at its own uniform density.
public struct PhysicalMassProperties: Equatable, Sendable {
    /// Cubic millimeters of material and square millimeters of boundary.
    public let volume, surfaceArea: Double
    /// Mass-weighted world coordinates in millimeters.
    public let centroid: SIMD3<Double>
    /// Kilograms.
    public let mass: Double
    /// Centroidal Ixx, Iyy, Izz and signed Ixy, Ixz, Iyz in kg·m².
    public let diagonal, offDiagonal: SIMD3<Double>
}

/// The same parallel-axis calculation applies to geometric moments (mm³, mm⁵)
/// and physical moments (kg, kg·m²). Only the displacement scale differs.
private struct AssemblyMoments {
    let volume, surfaceArea, mass: Double
    let centroid, diagonal, offDiagonal: SIMD3<Double>

    init(_ geometry: BodyMassProperties, densityKgM3: Double?) throws {
        volume = geometry.volume; surfaceArea = geometry.surfaceArea; centroid = geometry.centroid
        if let densityKgM3 {
            guard let physical = geometry.weighted(densityKgM3: densityKgM3) else {
                throw GeometryFailure(.invalidInput, "Choose a density that gives finite, positive mass and inertia.")
            }
            mass = physical.mass; diagonal = physical.diagonal; offDiagonal = physical.offDiagonal
        } else {
            mass = volume; diagonal = geometry.inertiaDiagonal; offDiagonal = geometry.inertiaOffDiagonal
        }
    }

    /// Keep small parts' contributions when a heavy component dominates the assembly.
    private struct Sum<Vector: SIMD> where Vector.Scalar == Double {
        var value = Vector(repeating: 0)
        private var correction = Vector(repeating: 0)

        mutating func add(_ contribution: Vector) {
            let adjusted = contribution - correction
            let next = value + adjusted
            correction = (next - value) - adjusted
            value = next
        }
    }

    init(combining parts: [Self], millimetersPerUnit: Double, checkCancellation: () throws -> Void) throws {
        guard let first = parts.first else { throw GeometryFailure(.missingInput, "Choose at least one solid body.") }
        guard parts.count > 1 else { self = first; return }
        var totals = Sum<SIMD3<Double>>(), heaviest = first
        for part in parts {
            try checkCancellation()
            totals.add(SIMD3(part.volume, part.surfaceArea, part.mass))
            if part.mass > heaviest.mass { heaviest = part }
        }
        volume = totals.value.x
        surfaceArea = totals.value.y
        mass = totals.value.z
        guard volume.isFinite, volume > 0, surfaceArea.isFinite, surfaceArea > 0, mass.isFinite, mass > 0 else {
            throw GeometryFailure(.invalidInput, "The combined volume, area or mass is outside the supported range.")
        }
        // Work near the heaviest component. Normalize before multiplication
        // so a finite centroid need not have a representable raw first moment.
        let origin = heaviest.centroid
        var offset = Sum<SIMD3<Double>>()
        for part in parts {
            try checkCancellation()
            offset.add((part.mass / mass) * (part.centroid - origin))
        }
        let center = offset.value
        centroid = origin + center
        var moments = Sum<SIMD3<Double>>(), products = Sum<SIMD3<Double>>()
        for part in parts {
            try checkCancellation()
            let d = ((part.centroid - origin) - center) / millimetersPerUnit
            let square = d * d
            moments.add(part.diagonal)
            moments.add(part.mass * SIMD3(square.y + square.z, square.x + square.z, square.x + square.y))
            // The tensor stores negative products of inertia in XY, XZ, YZ order.
            products.add(part.offDiagonal)
            products.add(-part.mass * SIMD3(d.x * d.y, d.x * d.z, d.y * d.z))
        }
        diagonal = moments.value
        offDiagonal = products.value
        guard (0..<3).allSatisfy({ centroid[$0].isFinite && diagonal[$0].isFinite &&
                  diagonal[$0] > 0 && offDiagonal[$0].isFinite }) else {
            throw GeometryFailure(.invalidShape, "The combined mass properties could not be measured.")
        }
    }
}

public struct PitchCircleMeasurement: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public let center, normal: SIMD3<Double>
        public init(center: SIMD3<Double>, normal: SIMD3<Double>) { self.center = center; self.normal = normal }
    }

    public let center, normal: SIMD3<Double>
    public let radius: Double
    /// Selected rim centers in world coordinates, in selection order.
    public let centers: [SIMD3<Double>]
    /// Largest in-plane difference between a selected center's radius and the measured radius.
    public let maximumDeviation: Double
    public var diameter: Double { 2 * radius }

    private struct Fit {
        let center: SIMD3<Double>, radius: Double
        func deviation(at point: SIMD3<Double>) -> Double { abs(simd_distance(point, center) - radius) }
    }
    private struct Chord { let first, second: Int; let lengthSquared: Double }

    public init(samples: [Sample]) throws {
        guard samples.count >= 3 else {
            throw GeometryFailure(.missingInput, "Select at least three circular rims.", fields: .edges)
        }
        let tolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        let origin = samples[0].center
        let firstNormalLength = simd_length(samples[0].normal)
        guard firstNormalLength.isFinite, firstNormalLength > 0 else {
            throw GeometryFailure(.invalidInput, "The first rim has no measurable normal.", fields: .edges, inputIndex: 0)
        }
        let planeNormal = samples[0].normal / firstNormalLength
        var offsets: [SIMD3<Double>] = []
        for (index, sample) in samples.enumerated() {
            let length = simd_length(sample.normal)
            guard length.isFinite, length > 0,
                  simd_length(simd_cross(planeNormal, sample.normal / length)) <= angularTolerance else {
                throw GeometryFailure(.invalidInput, "Rim \(index + 1) is tilted relative to the first rim.",
                                      fields: .edges, inputIndex: index)
            }
            let delta = sample.center - origin
            let height = simd_dot(planeNormal, delta)
            guard height.isFinite, abs(height) <= tolerance else {
                throw GeometryFailure(.invalidInput, "Rim \(index + 1) is on a different plane. Pick rims at the same depth.",
                                      fields: .edges, inputIndex: index)
            }
            let offset = delta - height * planeNormal
            if let other = offsets.firstIndex(where: { simd_distance($0, offset) <= tolerance }) {
                throw GeometryFailure(.invalidInput, "Rim \(index + 1) has the same center as rim \(other + 1). Pick a different hole.",
                                      fields: .edges, inputIndex: index)
            }
            offsets.append(offset)
        }

        let chords = Self.widestChords(in: offsets), last = offsets.count - 1
        func fit(through end: Int) -> Fit? {
            Self.fit(offsets[...end], chord: chords[end], normal: planeNormal,
                     tolerance: tolerance, angularTolerance: angularTolerance)
        }
        let widest = fit(through: last)
        let measured: Fit?
        if let widest, offsets.allSatisfy({ widest.deviation(at: $0) <= tolerance }) {
            measured = widest
        } else {
            // Use the longest earlier group of picks that supports a circle to identify the first outlier.
            measured = (2..<last).reversed().lazy.compactMap { end -> Fit? in
                guard let previous = fit(through: end),
                      offsets[...end].allSatisfy({ previous.deviation(at: $0) <= tolerance }) else { return nil }
                return previous
            }.first ?? widest
        }
        guard let measured else {
            throw GeometryFailure(.invalidInput, "The rim centers are nearly collinear. Pick rims spread farther around the circle.",
                                  fields: .edges)
        }
        let fittedCenter = origin + measured.center
        guard measured.radius.isFinite, measured.radius > tolerance,
              [fittedCenter.x, fittedCenter.y, fittedCenter.z].allSatisfy(\.isFinite) else {
            throw GeometryFailure(.invalidInput, "The pitch circle could not be measured.", fields: .edges)
        }
        var deviation = 0.0
        for (index, offset) in offsets.enumerated() {
            let residual = measured.deviation(at: offset)
            guard residual.isFinite, residual <= tolerance else {
                throw GeometryFailure(.invalidInput, "Rim \(index + 1) does not lie on the pitch circle.",
                                      fields: .edges, inputIndex: index)
            }
            deviation = max(deviation, residual)
        }
        center = fittedCenter; normal = planeNormal; radius = measured.radius
        centers = samples.map(\.center); maximumDeviation = deviation
    }

    private static func widestChords(in points: [SIMD3<Double>]) -> [Chord] {
        // Scan each pair once and retain the widest chord for each prefix.
        var chords: [Chord] = []
        chords.reserveCapacity(points.count)
        var widest = Chord(first: 0, second: 0, lengthSquared: 0)
        for second in points.indices {
            for first in 0..<second {
                let lengthSquared = simd_length_squared(points[second] - points[first])
                if lengthSquared > widest.lengthSquared || (lengthSquared == widest.lengthSquared && first < widest.first) {
                    widest = Chord(first: first, second: second, lengthSquared: lengthSquared)
                }
            }
            chords.append(widest)
        }
        return chords
    }

    private static func fit(_ points: ArraySlice<SIMD3<Double>>, chord widest: Chord, normal: SIMD3<Double>,
                            tolerance: Double, angularTolerance: Double) -> Fit? {
        let start = points[widest.first], chord = points[widest.second] - start
        let length = sqrt(widest.lengthSquared)
        let normalToChord = simd_cross(normal, chord / length)
        var third = SIMD3<Double>.zero, height = 0.0
        for point in points {
            let candidate = point - start, altitude = simd_dot(candidate, normalToChord)
            if abs(altitude) > abs(height) {
                third = candidate
                height = altitude
            }
        }
        guard abs(height) > max(tolerance, length * angularTolerance) else { return nil }
        let acrossChord = simd_dot(third, third - chord) / (2 * height)
        let relativeCenter = chord / 2 + acrossChord * normalToChord
        return Fit(center: start + relativeCenter, radius: simd_length(relativeCenter))
    }
}

public struct CutPatternDiagnostics: Equatable, Sendable {
    /// One-based positions with no overlap, coincident footprint, or explicit omission.
    public let positionsWithoutMaterial, coincidentPositions, omittedPositions: [Int]
    init(positionsWithoutMaterial: [Int], coincidentPositions: [Int], omittedPositions: [Int] = []) {
        self.positionsWithoutMaterial = positionsWithoutMaterial
        self.coincidentPositions = coincidentPositions; self.omittedPositions = omittedPositions
    }
}

// The handle is immutable and only the serial worker dereferences or releases it.
public final class Solid: @unchecked Sendable {
    fileprivate let pointer: OpaquePointer
    // Accessed only on GeometryService.worker. The shape is immutable and
    // its unit-density moments are independent of material and assembly use.
    fileprivate var geometricMoments: BodyMassProperties?
    fileprivate var studyMoments: BodyMassProperties?
    fileprivate struct AxisKey: Equatable, Sendable {
        let origin, direction: SIMD3<Double>
        init(_ axis: AssemblyAxis) { origin = axis.origin; direction = axis.direction }
    }
    fileprivate struct PosedEntry { let motion: MotorDrive.Motion; let solid: Solid; let properties: SolidProperties }
    private struct LRUCache<Key: Equatable, Value> {
        private var entries: [(key: Key, value: Value)] = []
        let limit: Int
        init(limit: Int) { self.limit = limit }

        mutating func get(_ key: Key) -> Value? {
            guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries[index]
            if index != entries.count - 1 { entries.remove(at: index); entries.append(entry) }
            return entry.value
        }

        mutating func set(_ key: Key, _ value: Value) {
            if let index = entries.firstIndex(where: { $0.key == key }) { entries.remove(at: index) }
            else if entries.count >= limit { entries.removeFirst() }
            entries.append((key, value))
        }
    }

    // Worker-only motion data. Retain up to four placements (shared topology),
    // one angular grid, and bounded scalar measurements, never peer bodies.
    private var poseCache = LRUCache<MotorDrive.Motion, PosedEntry>(limit: 4)
    fileprivate weak var poseSource: Solid?
    fileprivate var poseMotion: MotorDrive.Motion?
    private var hingeRadiiCache = LRUCache<AxisKey, ClosedRange<Double>?>(limit: 8)
    private var rotationInvariantCache = LRUCache<AxisKey, Bool>(limit: 8)
    fileprivate var lastGrid: (axis: AssemblyAxis, angles: [Double], boxes: [InteractiveMotion.Box])?
    fileprivate struct Overlap {
        weak var other: Solid?
        let volume: Double
        let stamp: UInt32
    }
    private var overlaps = [ObjectIdentifier: Overlap]()
    private var overlapClock: UInt32 = 0

    fileprivate func cachedPose(for motion: MotorDrive.Motion) -> PosedEntry? { poseCache.get(motion) }
    fileprivate func rememberPose(_ entry: PosedEntry) { poseCache.set(entry.motion, entry) }
    fileprivate func cachedHingeRadii(about key: AxisKey) -> ClosedRange<Double>?? { hingeRadiiCache.get(key) }
    fileprivate func rememberHingeRadii(_ range: ClosedRange<Double>?, about key: AxisKey) { hingeRadiiCache.set(key, range) }
    fileprivate func cachedRotationInvariant(about key: AxisKey) -> Bool? { rotationInvariantCache.get(key) }
    fileprivate func rememberRotationInvariant(_ value: Bool, about key: AxisKey) { rotationInvariantCache.set(key, value) }

    // Identical rigid motion preserves separation. Reuse only successful
    // zero-volume results across poses. Positive volumes stay pose-specific
    // so the reported value is the one measured at that world location.
    private func commonFrame(with other: Solid) -> (Solid, Solid)? {
        guard let a = poseSource, let b = other.poseSource,
              let left = poseMotion, let right = other.poseMotion,
              left == right else { return nil }
        return (a, b)
    }

    fileprivate func cachedOverlap(with other: Solid) -> Double? {
        if let value = overlaps[ObjectIdentifier(other)], value.other === other { return value.volume }
        if let value = other.overlaps[ObjectIdentifier(self)], value.other === self { return value.volume }
        if let (a, b) = commonFrame(with: other) {
            if let value = a.overlaps[ObjectIdentifier(b)], value.other === b, value.volume == 0 { return 0 }
            if let value = b.overlaps[ObjectIdentifier(a)], value.other === a, value.volume == 0 { return 0 }
        }
        return nil
    }

    fileprivate func rememberOverlap(_ volume: Double, with other: Solid) {
        let (a, b) = volume == 0 ? commonFrame(with: other) ?? (self, other) : (self, other)
        if a.overlaps.count >= 1024 {
            a.overlaps = a.overlaps.filter { $0.value.other != nil }
            if a.overlaps.count >= 1024 {
                let stamps = a.overlaps.values.map(\.stamp).sorted()
                let cutoff = stamps[stamps.count / 2]
                a.overlaps = a.overlaps.filter { $0.value.stamp >= cutoff }
            }
        }
        a.overlapClock &+= 1
        a.overlaps[ObjectIdentifier(b)] = .init(other: b, volume: volume, stamp: a.overlapClock)
    }
    private let didRelease: (@Sendable () -> Void)?

    fileprivate init(_ pointer: OpaquePointer, didRelease: (@Sendable () -> Void)?) {
        self.pointer = pointer
        self.didRelease = didRelease
    }

    deinit {
        let address = UInt(bitPattern: pointer)
        let callback = didRelease
        GeometryService.worker.async {
            mcg_release_shape(OpaquePointer(bitPattern: address))
            callback?()
        }
    }
}

public struct DisplayMesh: Sendable {
    public struct Vertex: Sendable {
        /// Position in millimeters relative to the mesh origin.
        public let position: SIMD3<Double>
        public let normal: SIMD3<Float>
    }

    public struct Edge: Sendable {
        public enum Role: Equatable, Sendable {
            case feature, tangent, seam
            fileprivate init(_ role: MCGEdgeRole) {
                self = switch role { case MCG_EDGE_TANGENT: .tangent; case MCG_EDGE_SEAM: .seam; default: .feature }
            }
        }

        public let key: UInt32
        public let points: Range<Int>
        /// Viewport classification that leaves topology and available references intact.
        public let role: Role
        /// Range in the mesh's packed display vertex indices, or empty for analytic sampling.
        public let displayIndices: Range<Int>
        /// The B-rep's supporting curve is an analytic line.
        public let isStraight: Bool
        /// The B-rep's supporting curve is an analytic circle, including trimmed arcs.
        public let isCircular: Bool
        /// The B-rep edge can be represented by one exact polynomial cubic segment.
        public let isSpline: Bool
        public var isProjectable: Bool { isStraight || isCircular || isSpline }
    }

    public struct CircularEdge: Sendable {
        public let key: UInt32
        /// Center in millimeters relative to the mesh origin.
        public let center, normal: SIMD3<Double>
        public let radius: Double
    }

    /// Identity of one displayed occurrence, including its position and references.
    public let id = UUID()
    /// Geometry shared by translations. Never use this as an occurrence or selection key.
    public let bufferID: UUID
    /// World position of the mesh's local origin, in millimeters.
    public let origin: SIMD3<Double>
    public let vertices: [Vertex]
    public let indices, faceKeys: [UInt32]
    public let planarFaceKeys, cylindricalFaceKeys, conicalFaceKeys, toroidalFaceKeys, sphericalFaceKeys: Set<UInt32>
    /// B-spline and Bézier surfaces, distinct from analytic shell openings.
    public let freeformFaceKeys: Set<UInt32>
    public func isRoundWall(_ ordinal: UInt32) -> Bool {
        cylindricalFaceKeys.contains(ordinal) || conicalFaceKeys.contains(ordinal) || toroidalFaceKeys.contains(ordinal)
    }
    /// Mesh face ordinals generated by Fillet/Chamfer or the current tapered extrusion's side walls.
    public let filletFaceKeys, chamferFaceKeys, taperWallFaceKeys: Set<UInt32>
    /// Sampled edge positions relative to the mesh origin.
    public let edgePoints: [SIMD3<Double>]
    /// Packed wire indices into `vertices`, aligned with the display triangles.
    public let edgeDisplayIndices: [UInt32]
    public let edges: [Edge]
    public let circularEdges: [CircularEdge]
    public let faceReferences, edgeReferences: [UInt32: String]
    private let legacyFaceReferences, legacyEdgeReferences: [String: String]
    /// B-rep vertex positions relative to the mesh origin.
    public let corners: [SIMD3<Double>]
    /// Presentation roles in the same order as `corners`.
    public let cornerRoles: [Edge.Role]
    public let vertexReferences: [UInt32: String]
    private final class PickIndexStorage: @unchecked Sendable {
        private enum State: Sendable { case built(MeshPickIndex), pending(@Sendable () -> MeshPickIndex) }
        private let state: OSAllocatedUnfairLock<State>
        let bounds: MeshPickIndex.Bounds
        init(_ existing: MeshPickIndex) {
            bounds = existing.bounds
            state = OSAllocatedUnfairLock(initialState: .built(existing))
        }
        init(bounds: MeshPickIndex.Bounds, _ build: @escaping @Sendable () -> MeshPickIndex) {
            self.bounds = bounds
            state = OSAllocatedUnfairLock(initialState: .pending(build))
        }

        /// Build under the lock so concurrent first readers share one index.
        var value: MeshPickIndex {
            state.withLock { current in
                switch current {
                case .built(let index): return index
                case .pending(let build):
                    let built = build()
                    current = .built(built)
                    return built
                }
            }
        }
        var isBuilt: Bool { state.withLock { if case .built = $0 { true } else { false } } }
        var cachedBytes: Int {
            state.withLock { if case .built(let index) = $0 { index.storageBytes } else { 0 } }
        }
    }

    private let pickIndexStorage: PickIndexStorage
    /// Spatial index in the same local coordinates as the mesh geometry.
    public var pickIndex: MeshPickIndex { pickIndexStorage.value }
    /// The same bounds as `pickIndex.bounds`, available without building the index.
    public var pickBounds: MeshPickIndex.Bounds { pickIndexStorage.bounds }
    var hasPickIndex: Bool { pickIndexStorage.isBuilt }

    /// Render buffers and picking hierarchy in local coordinates.
    var bufferStorageBytes: Int {
        func buffer<Element>(_ values: [Element]) -> Int { values.count * MemoryLayout<Element>.stride }
        let faceSets = [planarFaceKeys, cylindricalFaceKeys, conicalFaceKeys, toroidalFaceKeys, sphericalFaceKeys,
                        freeformFaceKeys, filletFaceKeys, chamferFaceKeys, taperWallFaceKeys]
        let classificationBytes = faceSets.reduce(0) { $0 + $1.count * 2 * MemoryLayout<UInt32>.stride }
        let buffers = buffer(vertices) + buffer(indices) + buffer(faceKeys) + buffer(edgePoints) + buffer(edgeDisplayIndices)
            + buffer(edges) + buffer(circularEdges) + buffer(corners) + buffer(cornerRoles)
        return buffers + classificationBytes + pickIndexStorage.cachedBytes
    }

    var referenceStorageBytes: Int {
        func lookup<Key: Hashable>(_ values: [Key: String]) -> Int {
            values.count * 2 * MemoryLayout<(Key, String)>.stride + values.values.reduce(0) { $0 + $1.utf8.count }
        }
        return lookup(faceReferences) + lookup(edgeReferences) + lookup(vertexReferences)
            + lookup(legacyFaceReferences) + lookup(legacyEdgeReferences)
            + legacyFaceReferences.keys.reduce(0) { $0 + $1.utf8.count } + legacyEdgeReferences.keys.reduce(0) { $0 + $1.utf8.count }
    }

    public func worldPoint(_ local: SIMD3<Double>) -> SIMD3<Double> { origin + local }

    /// Visits the local-coordinate segments used for rendering and Blueprint edge picking and callouts.
    public func forEachDisplaySegment(of edge: Edge, _ visit: (SIMD3<Double>, SIMD3<Double>) -> Void) {
        if edge.displayIndices.count >= 2 {
            let indices = edgeDisplayIndices[edge.displayIndices]
            var start = vertices[Int(indices[indices.startIndex])].position
            for index in indices.dropFirst() {
                let end = vertices[Int(index)].position
                visit(start, end); start = end
            }
        } else {
            for index in edge.points.dropLast() { visit(edgePoints[index], edgePoints[index + 1]) }
        }
    }

    /// Use the published name for an exact alias when displaying face selections.
    public func preferredFaceReference(_ key: String) -> String { legacyFaceReferences[key] ?? key }
    /// Use the published name for an exact legacy match when displaying edge selections.
    public func preferredEdgeReference(_ key: String) -> String { legacyEdgeReferences[key] ?? key }

    /// Follow the kernel's persistent names and aliases to one edge in an earlier body version.
    public func sharedEdgeReference(_ key: String, in earlier: DisplayMesh) -> String? {
        Self.sharedReference(key, names: edgeReferences, aliases: legacyEdgeReferences,
                             target: earlier.edgeReferences, targetAliases: earlier.legacyEdgeReferences)
    }

    func copiedFaceReference(_ key: String, in copy: DisplayMesh) -> String? {
        Self.sharedReference(key, names: faceReferences, aliases: legacyFaceReferences,
                             target: copy.faceReferences, targetAliases: copy.legacyFaceReferences)
    }

    private static func sharedReference(_ key: String, names: [UInt32: String], aliases: [String: String],
                                        target: [UInt32: String], targetAliases: [String: String]) -> String? {
        let current = aliases[key] ?? key
        guard names.values.contains(current) else { return nil }
        var candidates = Set<String>()
        let valid = Set(target.values)
        for name in [current] + aliases.compactMap({ $0.value == current ? $0.key : nil }) {
            let match = targetAliases[name] ?? name
            if valid.contains(match) { candidates.insert(match) }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    fileprivate init(_ view: MCGMeshView, shape: OpaquePointer?, buildPickIndex: Bool = true) {
        func slice<T>(_ p: UnsafePointer<T>?, _ n: Int) -> UnsafeBufferPointer<T> { UnsafeBufferPointer(start: p, count: n) }
        bufferID = id
        origin = view.origin.vector
        vertices = slice(view.vertices, view.vertexCount).map {
            Vertex(position: SIMD3($0.x, $0.y, $0.z), normal: SIMD3($0.nx, $0.ny, $0.nz))
        }
        indices = Array(slice(view.indices, view.indexCount))
        faceKeys = Array(slice(view.faceKeys, view.indexCount / 3))
        planarFaceKeys = Set(slice(view.planarFaceKeys, view.planarFaceCount))
        cylindricalFaceKeys = Set(slice(view.cylindricalFaceKeys, view.cylindricalFaceCount))
        conicalFaceKeys = Set(slice(view.conicalFaceKeys, view.conicalFaceCount))
        toroidalFaceKeys = Set(slice(view.toroidalFaceKeys, view.toroidalFaceCount))
        sphericalFaceKeys = Set(slice(view.sphericalFaceKeys, view.sphericalFaceCount))
        freeformFaceKeys = Set(slice(view.freeformFaceKeys, view.freeformFaceCount))
        filletFaceKeys = Set(slice(view.filletFaceKeys, view.filletFaceCount))
        chamferFaceKeys = Set(slice(view.chamferFaceKeys, view.chamferFaceCount))
        taperWallFaceKeys = Set(slice(view.taperWallFaceKeys, view.taperWallFaceCount))
        edgePoints = slice(view.edgePoints, view.edgePointCount).map(\.vector)
        edgeDisplayIndices = Array(slice(view.edgeDisplayIndices, view.edgeDisplayIndexCount))
        edges = slice(view.edges, view.edgeCount).map {
            Edge(key: $0.key, points: $0.first..<($0.first + $0.count), role: Edge.Role($0.role),
                 displayIndices: $0.firstDisplayIndex..<($0.firstDisplayIndex + $0.displayIndexCount),
                 isStraight: $0.isStraight != 0, isCircular: $0.isCircular != 0, isSpline: $0.isSpline != 0)
        }
        circularEdges = slice(view.circularEdges, view.circularEdgeCount).map {
            CircularEdge(key: $0.key, center: $0.center.vector, normal: $0.normal.vector, radius: $0.radius)
        }
        corners = slice(view.corners, view.cornerCount).map(\.vector)
        cornerRoles = view.cornerRoles.map { slice($0, view.cornerCount).map(Edge.Role.init) }
            ?? Array(repeating: .feature, count: view.cornerCount)
        if buildPickIndex {
            pickIndexStorage = Self.makePickIndexStorage(vertices: vertices, indices: indices, edges: edges,
                                                         edgePoints: edgePoints, edgeDisplayIndices: edgeDisplayIndices, corners: corners)
        } else {
            pickIndexStorage = PickIndexStorage(.empty)
        }
        guard let shape else {
            faceReferences = [:]; edgeReferences = [:]; legacyFaceReferences = [:]; legacyEdgeReferences = [:]; vertexReferences = [:]
            return
        }
        (faceReferences, legacyFaceReferences) = Self.faces(on: shape, ordinals: Set(faceKeys))
        (edgeReferences, legacyEdgeReferences) = Self.edges(on: shape, edges: edges)
        vertexReferences = Self.vertices(on: shape, count: corners.count)
    }

    // OCCT matched every ordinal. A translation shares all buffers. A rotation keeps
    // the topology, but needs rotated local geometry, picking bounds and its own GPU ID.
    fileprivate init(placing source: DisplayMesh, with placement: MCGRigidInstance, shape: OpaquePointer) {
        let rotation = simd_double3x3(columns: (placement.x.vector, placement.y.vector, placement.z.vector))
        let shared = rotation == matrix_identity_double3x3
        bufferID = shared ? source.bufferID : id
        origin = rotation * source.origin + placement.translation.vector
        indices = source.indices; faceKeys = source.faceKeys
        planarFaceKeys = source.planarFaceKeys; cylindricalFaceKeys = source.cylindricalFaceKeys
        conicalFaceKeys = source.conicalFaceKeys; toroidalFaceKeys = source.toroidalFaceKeys
        sphericalFaceKeys = source.sphericalFaceKeys; freeformFaceKeys = source.freeformFaceKeys
        filletFaceKeys = source.filletFaceKeys; chamferFaceKeys = source.chamferFaceKeys
        // A rigid copy is no longer the original tapered extrusion.
        taperWallFaceKeys = []
        edgeDisplayIndices = source.edgeDisplayIndices; edges = source.edges; cornerRoles = source.cornerRoles
        if shared {
            vertices = source.vertices; edgePoints = source.edgePoints
            circularEdges = source.circularEdges; corners = source.corners
            pickIndexStorage = source.pickIndexStorage
        } else {
            vertices = source.vertices.map { Vertex(position: rotation * $0.position, normal: SIMD3<Float>(rotation * SIMD3<Double>($0.normal))) }
            edgePoints = source.edgePoints.map { rotation * $0 }
            circularEdges = source.circularEdges.map {
                CircularEdge(key: $0.key, center: rotation * $0.center, normal: rotation * $0.normal, radius: $0.radius)
            }
            corners = source.corners.map { rotation * $0 }
            pickIndexStorage = Self.makePickIndexStorage(vertices: vertices, indices: indices, edges: edges,
                                                         edgePoints: edgePoints, edgeDisplayIndices: edgeDisplayIndices, corners: corners)
        }
        (faceReferences, legacyFaceReferences) = Self.faces(on: shape, ordinals: Set(faceKeys))
        (edgeReferences, legacyEdgeReferences) = Self.edges(on: shape, edges: edges)
        vertexReferences = Self.vertices(on: shape, count: corners.count)
    }

    private static func makePickIndexStorage(vertices: [Vertex], indices: [UInt32], edges: [Edge], edgePoints: [SIMD3<Double>],
                                             edgeDisplayIndices: [UInt32], corners: [SIMD3<Double>]) -> PickIndexStorage {
        PickIndexStorage(bounds: MeshPickIndex.bounds(faces: vertices, indices: indices, edges: edges, edgePoints: edgePoints,
                                                      edgeDisplayIndices: edgeDisplayIndices, corners: corners)) {
            MeshPickIndex(faces: vertices, indices: indices, edges: edges,
                          edgePoints: edgePoints, edgeDisplayIndices: edgeDisplayIndices, corners: corners)
        }
    }

    private static func faces(on shape: OpaquePointer, ordinals: Set<UInt32>) -> ([UInt32: String], [String: String]) {
        subshapeReferences(
            for: ordinals, shape: shape, kind: MCG_FACE, legacy: mcg_legacy_face_key,
            aliasCapacity: mcg_rigid_face_alias_capacity(shape), defaultAlias: MCGFaceAlias(),
            fillAliases: { mcg_rigid_face_aliases(shape, $0, $1, $2) }, aliasKey: \.key, aliasOrdinal: \.ordinal)
    }

    private static func edges(on shape: OpaquePointer, edges: [Edge]) -> ([UInt32: String], [String: String]) {
        subshapeReferences(
            for: Set(edges.map(\.key)), shape: shape, kind: MCG_EDGE, legacy: mcg_legacy_edge_key,
            aliasCapacity: mcg_edge_alias_capacity(shape), defaultAlias: MCGEdgeAlias(),
            fillAliases: { mcg_edge_aliases(shape, $0, $1, $2) }, aliasKey: \.key, aliasOrdinal: \.ordinal)
    }

    private static func vertices(on shape: OpaquePointer, count: Int) -> [UInt32: String] {
        Dictionary(uniqueKeysWithValues: (0..<count).compactMap { index in
            let key = UInt32(index + 1)
            return mcg_subshape_key(shape, MCG_VERTEX, key).map { (key, String(cString: $0)) }
        })
    }

    private static func subshapeReferences<Alias>(
        for ordinals: Set<UInt32>, shape: OpaquePointer, kind: MCGSubshape,
        legacy: (OpaquePointer?, UInt32, UnsafePointer<CChar>?) -> UnsafePointer<CChar>?,
        aliasCapacity: Int, defaultAlias: Alias,
        fillAliases: (UnsafeMutablePointer<Alias>?, Int, UnsafeMutablePointer<Int>) -> MCGStatus,
        aliasKey: (Alias) -> UnsafePointer<CChar>?, aliasOrdinal: (Alias) -> UInt32
    ) -> (names: [UInt32: String], legacy: [String: String]) {
        var names: [UInt32: String] = [:], legacyNames: [String: String] = [:]
        names.reserveCapacity(ordinals.count)
        for ordinal in ordinals {
            guard let key = mcg_subshape_key(shape, kind, ordinal) else { continue }
            let preferred = String(cString: key)
            names[ordinal] = preferred
            if let old = legacy(shape, ordinal, key) { legacyNames[String(cString: old)] = preferred }
        }
        if aliasCapacity > 0 {
            var aliases = Array(repeating: defaultAlias, count: aliasCapacity), count = 0
            let status = aliases.withUnsafeMutableBufferPointer { fillAliases($0.baseAddress, $0.count, &count) }
            if status.code == MCG_OK {
                for alias in aliases.prefix(count) {
                    if let key = aliasKey(alias), let preferred = names[aliasOrdinal(alias)] {
                        legacyNames[String(cString: key)] = preferred
                    }
                }
            }
        }
        return (names, legacyNames)
    }
}

/// Centroidal second moments of cut material in mm⁴. The axes are world unit vectors.
public struct SectionMoments: Sendable {
    public let u, v: SIMD3<Double>
    public let uu, vv, uv: Double

    private init?(u: SIMD3<Double>, v: SIMD3<Double>, uu: Double, vv: Double, uv: Double) {
        self.u = u; self.v = v; self.uu = uu; self.vv = vv; self.uv = uv
        guard polar.isFinite, minimum > 0 else { return nil }
    }

    fileprivate init?(_ raw: MCGSectionMoments) {
        self.init(u: raw.u.vector, v: raw.v.vector, uu: raw.uu, vv: raw.vv, uv: raw.uv)
    }

    public var polar: Double { uu + vv }
    public var maximum: Double { (polar + hypot(uu - vv, 2 * uv)) / 2 }
    public var minimum: Double { (uu * vv).addingProduct(-uv, uv) / maximum }

    public struct PrincipalAxes: Sendable {
        /// World directions of the minimum and maximum centroidal moments. Both signs describe the same line.
        public let minimum, maximum: SIMD3<Double>
    }

    public var principalAxes: PrincipalAxes? {
        // Equal eigenvalues do not define preferred directions. Avoid unstable axes on nearly round cuts.
        guard hypot(uu - vv, 2 * uv) > 1e-9 * polar else { return nil }
        let angle = atan2(-2 * uv, vv - uu) / 2
        let c = cos(angle), s = sin(angle)
        return PrincipalAxes(minimum: c * u + s * v, maximum: c * v - s * u)
    }

    /// Combine two coplanar cuts about their common centroid with the parallel axis theorem.
    public func combining(_ other: Self, delta: SIMD3<Double>, reducedArea: Double) -> Self? {
        guard u == other.u, v == other.v else { return nil }
        let x = simd_dot(delta, u), y = simd_dot(delta, v)
        return Self(u: u, v: v, uu: uu + other.uu + reducedArea * y * y,
                    vv: vv + other.vv + reducedArea * x * x, uv: uv + other.uv - reducedArea * x * y)
    }
}

public struct SectionSurface: Sendable {
    public let area: Double
    /// Length of the cut boundary including openings, if every edge could be measured.
    public let perimeter: Double?
    /// Area centroid in the coordinate system of the sectioned solid, in mm.
    public let centroid: SIMD3<Double>
    public let moments: SectionMoments?
    public let mesh: DisplayMesh
}

public struct BodyClearance: Sendable, Equatable {
    /// Boundary separation (mm, 0 for contact/interference) and shared solid volume (mm³).
    public let distance, overlapVolume: Double
    /// Closest points on the first and second bodies when there is no overlapping volume.
    public let firstPoint, secondPoint: SIMD3<Double>
    public let overlapMesh: DisplayMesh?

    private var coordinateMagnitude: Double {
        max(simd_reduce_max(simd_abs(firstPoint)), simd_reduce_max(simd_abs(secondPoint)))
    }

    /// Absorb only coordinate-scale rounding at either end of a gap interval.
    public func fallsBelow(_ minimum: Double) -> Bool {
        Self.fallsBelow(minimum, distance: distance, magnitude: coordinateMagnitude)
    }

    public func exceeds(_ maximum: Double) -> Bool {
        Self.fallsBelow(distance, distance: maximum, magnitude: coordinateMagnitude)
    }

    static func fallsBelow(_ minimum: Double, distance: Double, magnitude: Double) -> Bool {
        if distance == 0 { return minimum > 0 }
        return minimum - distance > max(1e-12, 8 * magnitude.ulp)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.distance == rhs.distance && lhs.overlapVolume == rhs.overlapVolume &&
            lhs.firstPoint == rhs.firstPoint && lhs.secondPoint == rhs.secondPoint &&
            lhs.overlapMesh?.id == rhs.overlapMesh?.id
    }
}

public struct SolidScene: Sendable {
    public let solid: Solid
    public let properties: SolidProperties
    public let mesh: DisplayMesh

    /// Presents another display mesh of the same solid with its original exact properties.
    public func replacingDisplayMesh(with mesh: DisplayMesh) -> SolidScene {
        SolidScene(solid: solid, properties: properties, mesh: mesh)
    }
}

/// Export settings are local to a job. They never affect the viewport mesh.
public enum STLQuality: String, CaseIterable, Sendable {
    case standard, fine
    fileprivate var native: MCGSTLQuality { self == .standard ? MCG_STL_STANDARD : MCG_STL_FINE }
    public var linearDeflectionMM: Double { mcg_stl_linear_deflection(native) }
    public var angularDeflectionRadians: Double { mcg_stl_angular_deflection(native) }
}

/// Binary STL and the measurements verified on its written float32 surface.
public struct VerifiedSTL: Sendable {
    public let bytes: Data
    public let triangleCount: Int
    public let volume: Double
    public let minimum, maximum: SIMD3<Double>
}

public final class GeometryService: Sendable {
    private struct WorkerCancellation: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)

        static let nativeCheck: MCGShouldCancel = { context in
            guard let context else { return 0 }
            return context.assumingMemoryBound(to: Self.self).pointee.isCancelled ? 1 : 0
        }

        var isCancelled: Bool { flag.withLock { $0 } }
        func callAsFunction() throws { if isCancelled { throw CancellationError() } }
        func cancel() { flag.withLock { $0 = true } }
    }

    private struct DisplayMeshLimit {
        let maximumTriangleCount: Int
        let cancellation: WorkerCancellation
    }

    // Solids are immutable. Match live objects rather than pointer values, which can be reused
    // after a document closes. Keep only the measurements, never the interference mesh.
    private struct CachedClearance: Sendable {
        weak var first: Solid?
        weak var second: Solid?
        let distance, overlapVolume: Double
        let firstPoint, secondPoint: SIMD3<Double>

        func matches(_ a: Solid, _ b: Solid) -> Bool {
            (first === a && second === b) || (first === b && second === a)
        }

        func result(startingAt a: Solid, mesh: DisplayMesh? = nil) -> BodyClearance {
            let reversed = first !== a
            return BodyClearance(distance: distance, overlapVolume: overlapVolume,
                                 firstPoint: reversed ? secondPoint : firstPoint,
                                 secondPoint: reversed ? firstPoint : secondPoint, overlapMesh: mesh)
        }
    }

    private let clearanceCache = OSAllocatedUnfairLock(initialState: [CachedClearance]())

    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    static let worker = DispatchQueue(label: "org.maccad.geometry", qos: .userInitiated)
    private static let workerBusy = OSAllocatedUnfairLock(initialState: false)
    private static let configuredResources = OSAllocatedUnfairLock<URL?>(initialState: nil)
    private let resources: URL
    private let didRelease: (@Sendable () -> Void)?
    private let willRun: (@Sendable () -> Void)?

    public convenience init(resources: URL) { self.init(resources: resources, didRelease: nil) }

    init(resources: URL, didRelease: (@Sendable () -> Void)?, willRun: (@Sendable () -> Void)? = nil) {
        self.resources = resources; self.didRelease = didRelease; self.willRun = willRun
    }

    public var version: String { String(cString: mcg_version()) }
    public var isWorkerBusy: Bool { Self.workerBusy.withLock { $0 } }

    public func box(width: Double, depth: Double, height: Double) async throws -> Solid {
        try await runSolid { mcg_make_box(width, depth, height, $0) }
    }

    public func properties(of solid: Solid) async throws -> SolidProperties {
        try await runValue(MCGProperties(), { mcg_properties(solid.pointer, &$0) }, SolidProperties.init)
    }

    func rotatedBounds(of solid: Solid, around axis: AssemblyAxis, angles: [Double]) async throws -> [InteractiveMotion.Box] {
        angles.isEmpty ? [] : try await rotatedBoundsBatch([(solid: solid, axis: axis, angles: angles)])[0]
    }

    private static func sampleRotationGrid(solid: Solid, axis: AssemblyAxis, angles: [Double],
                                           cancellation: WorkerCancellation) throws -> [InteractiveMotion.Box] {
        var low = Array(repeating: MCGPoint(), count: angles.count), high = low
        let status = withUnsafePointer(to: cancellation) { context in
            mcg_rotation_samples(solid.pointer, MCGPoint(axis.origin), MCGPoint(axis.direction),
                                 angles, angles.count, &low, &high, WorkerCancellation.nativeCheck, context)
        }
        try cancellation(); try check(status)
        return zip(low, high).map { InteractiveMotion.Box(minimum: $0.vector, maximum: $1.vector) }
    }

    func rotatedBoundsBatch(_ queries: [(solid: Solid, axis: AssemblyAxis, angles: [Double])]) async throws -> [[InteractiveMotion.Box]] {
        if queries.isEmpty { return [] }
        return try await runCancellable { cancellation in
            var results = Array<[InteractiveMotion.Box]?>(repeating: nil, count: queries.count)
            let buckets = Self.groupBySolid(queries, solid: \.solid) { index, query in
                if query.angles.isEmpty { results[index] = []; return true }
                if let cached = query.solid.lastGrid, cached.axis.origin == query.axis.origin,
                   cached.axis.direction == query.axis.direction, cached.angles == query.angles {
                    results[index] = cached.boxes; return true
                }
                return false
            }
            if !buckets.isEmpty {
                var map = [Int: Result<[InteractiveMotion.Box], Error>](minimumCapacity: queries.count)
                if buckets.count == 1 {
                    for index in buckets[0] where !cancellation.isCancelled {
                        let q = queries[index]
                        map[index] = Result { try Self.sampleRotationGrid(solid: q.solid, axis: q.axis, angles: q.angles, cancellation: cancellation) }
                    }
                } else {
                    // Phase 1: probe angle[0] in parallel across distinct solids (zero B-rep clones).
                    let probes: [Int: Result<(box: InteractiveMotion.Box, elapsedNs: UInt64), Error>] = Self.runParallelGroups(
                        buckets, maxLanes: 10, cancellation: cancellation
                    ) { indices, record in
                        for index in indices {
                            if cancellation.isCancelled { return }
                            let q = queries[index]
                            record(index, Result {
                                let start = DispatchTime.now().uptimeNanoseconds
                                var low = MCGPoint(), high = MCGPoint()
                                try Self.check(mcg_rotated_bounds(q.solid.pointer, MCGPoint(q.axis.origin),
                                                                  MCGPoint(q.axis.direction), q.angles[0], &low, &high))
                                return (InteractiveMotion.Box(minimum: low.vector, maximum: high.vector),
                                        DispatchTime.now().uptimeNanoseconds &- start)
                            })
                        }
                    }
                    try cancellation()
                    var firstBoxes = [Int: InteractiveMotion.Box](minimumCapacity: probes.count)
                    var lightBuckets = [[Int]](), heavyIndices = [Int]()
                    for bucket in buckets {
                        var light = [Int]()
                        for index in bucket {
                            switch probes[index]! {
                            case .failure(let error): map[index] = .failure(error)
                            case .success(let probe):
                                firstBoxes[index] = probe.box
                                let remaining = queries[index].angles.count - 1
                                if remaining == 0 { map[index] = .success([probe.box]) }
                                else if probe.elapsedNs * UInt64(remaining) >= 120_000_000 { heavyIndices.append(index) }
                                else { light.append(index) }
                            }
                        }
                        if !light.isEmpty { lightBuckets.append(light) }
                    }
                    // Phase 2a: finish light bodies in parallel across distinct solids (zero B-rep clones).
                    if !lightBuckets.isEmpty {
                        let lightResults: [Int: Result<[InteractiveMotion.Box], Error>] = Self.runParallelGroups(
                            lightBuckets, maxLanes: 10, cancellation: cancellation
                        ) { indices, record in
                            for index in indices {
                                if cancellation.isCancelled { return }
                                let q = queries[index], firstBox = firstBoxes[index]!
                                record(index, Result {
                                    let pivot = MCGPoint(q.axis.origin), axis = MCGPoint(q.axis.direction)
                                    var boxes = [InteractiveMotion.Box]()
                                    boxes.reserveCapacity(q.angles.count); boxes.append(firstBox)
                                    for angle in q.angles.dropFirst() {
                                        try cancellation()
                                        var low = MCGPoint(), high = MCGPoint()
                                        try Self.check(mcg_rotated_bounds(q.solid.pointer, pivot, axis, angle, &low, &high))
                                        boxes.append(InteractiveMotion.Box(minimum: low.vector, maximum: high.vector))
                                    }
                                    return boxes
                                })
                            }
                        }
                        map.merge(lightResults) { _, new in new }
                    }
                    // Phase 2b: run heavy bodies with full intra-body angle parallelism and zero outer contention.
                    for index in heavyIndices where !cancellation.isCancelled {
                        let q = queries[index], firstBox = firstBoxes[index]!
                        map[index] = Result {
                            [firstBox] + (try Self.sampleRotationGrid(solid: q.solid, axis: q.axis,
                                                                      angles: Array(q.angles.dropFirst()), cancellation: cancellation))
                        }
                    }
                }
                try cancellation()
                for index in queries.indices where results[index] == nil {
                    let boxes = try map[index]!.get(), q = queries[index]
                    q.solid.lastGrid = (q.axis, q.angles, boxes); results[index] = boxes
                }
            }
            return results.map { $0! }
        }
    }

    func surfaceArea(of solid: Solid) async throws -> Double {
        try await run {
            if let cached = solid.geometricMoments { return cached.surfaceArea }
            var area = 0.0
            try Self.check(mcg_surface_area(solid.pointer, &area))
            return area
        }
    }

    public func massProperties(of solid: Solid) async throws -> BodyMassProperties {
        try await run { try Self.measureMassProperties(solid) }
    }

    private static func measureMassProperties(_ solid: Solid, study: Bool = false) throws -> BodyMassProperties {
        dispatchPrecondition(condition: .onQueue(worker))
        if let cached = solid.geometricMoments { return cached }
        if study, let cached = solid.studyMoments { return cached }
        var result = MCGMassProperties()
        try check(study ? mcg_study_moments(solid.pointer, &result) : mcg_mass_properties(solid.pointer, &result))
        let measured = BodyMassProperties(result)
        if study { solid.studyMoments = measured } else { solid.geometricMoments = measured }
        return measured
    }

    /// Treat each solid as a separate uniform-density component, counting
    /// shared surfaces and overlapping material once per component.
    public func combinedMassProperties(of solids: [Solid]) async throws -> BodyMassProperties {
        if solids.count == 1 { return try await massProperties(of: solids[0]) }
        return try await BodyMassProperties(geometric: assemblyMoments(of: solids, densitiesKgM3: nil))
    }

    /// Each density belongs to the solid at the same index, even if several
    /// components share a geometry handle. No default material is assumed.
    public func physicalMassProperties(of solids: [Solid], densitiesKgM3: [Double], study: Bool = false) async throws -> PhysicalMassProperties {
        let result = try await assemblyMoments(of: solids, densitiesKgM3: densitiesKgM3, study: study)
        return PhysicalMassProperties(volume: result.volume, surfaceArea: result.surfaceArea, centroid: result.centroid,
                                      mass: result.mass, diagonal: result.diagonal, offDiagonal: result.offDiagonal)
    }

    private func assemblyMoments(of solids: [Solid], densitiesKgM3: [Double]?, study: Bool = false) async throws -> AssemblyMoments {
        return try await runCancellable { cancellation in
            if let densitiesKgM3 {
                guard densitiesKgM3.count == solids.count else {
                    throw GeometryFailure(.invalidInput, "Provide one density for each solid body.")
                }
                for (index, density) in densitiesKgM3.enumerated() {
                    try cancellation()
                    guard density.isFinite, density > 0 else {
                        throw GeometryFailure(.invalidInput, "Enter a positive finite density in kg/m³.", inputIndex: index)
                    }
                }
            }
            let parts = try solids.enumerated().map { index, solid -> AssemblyMoments in
                try cancellation()
                let properties = try Self.measureMassProperties(solid, study: study)
                return try AssemblyMoments(properties, densityKgM3: densitiesKgM3?[index])
            }
            return try AssemblyMoments(combining: parts, millimetersPerUnit: densitiesKgM3 == nil ? 1 : 1000) { try cancellation() }
        }
    }

    public func mesh(for solid: Solid, linear: Double = 0.1, angular: Double = 0.25) async throws -> DisplayMesh {
        try await run { try self.tessellate(solid.pointer, linear: linear, angular: angular, includesReferences: true) }
    }

    /// Builds matching triangles and edge polylines at finer tolerances. Returns nil when the mesh exceeds the budget.
    public func refinedDisplayMesh(for solid: Solid, linear: Double, angular: Double,
                                   maximumTriangleCount: Int) async throws -> DisplayMesh? {
        try Task.checkCancellation()
        guard maximumTriangleCount > 0 else { return nil }
        return try await runCancellable { cancellation in
            try self.buildDisplayMesh(solid.pointer, linear: linear, angular: angular,
                                      includesReferences: true, buildPickIndex: true,
                                      limit: DisplayMeshLimit(maximumTriangleCount: maximumTriangleCount,
                                                              cancellation: cancellation))
        }
    }

    private func tessellate(_ shape: OpaquePointer, linear: Double, angular: Double,
                            includesReferences: Bool, buildPickIndex: Bool = true) throws -> DisplayMesh {
        guard let mesh = try buildDisplayMesh(shape, linear: linear, angular: angular,
                                              includesReferences: includesReferences, buildPickIndex: buildPickIndex) else {
            throw GeometryFailure(.kernel, "OCCT returned no mesh.")
        }
        return mesh
    }

    private func buildDisplayMesh(_ shape: OpaquePointer, linear: Double, angular: Double,
                                  includesReferences: Bool, buildPickIndex: Bool,
                                  limit: DisplayMeshLimit? = nil) throws -> DisplayMesh? {
        let span = Self.performance.beginInterval("OCCT tessellation")
        defer { Self.performance.endInterval("OCCT tessellation", span) }
        var mesh: OpaquePointer?
        let status = if let limit {
            withUnsafePointer(to: limit.cancellation) { context in
                mcg_tessellate_with_budget(shape, linear, angular, limit.maximumTriangleCount, WorkerCancellation.nativeCheck, context, &mesh)
            }
        } else {
            mcg_tessellate(shape, linear, angular, &mesh)
        }
        if status.code == MCG_MESH_BUDGET_EXCEEDED { return nil }
        if status.code == MCG_CANCELLED { throw CancellationError() }
        try Self.check(status)
        guard let mesh else { throw GeometryFailure(.kernel, "OCCT returned no mesh.") }
        defer { mcg_release_mesh(mesh) }
        try limit?.cancellation()
        return DisplayMesh(mcg_mesh_view(mesh), shape: includesReferences ? shape : nil, buildPickIndex: buildPickIndex)
    }

    private func buildScene(for solid: Solid, notifyTessellation: Bool = false) throws -> SolidScene {
        var result = MCGProperties()
        try Self.check(mcg_properties(solid.pointer, &result))
        if notifyTessellation { willRun?() }
        let mesh = try tessellate(solid.pointer, linear: 0.1, angular: 0.25, includesReferences: true)
        return SolidScene(solid: solid, properties: SolidProperties(result), mesh: mesh)
    }

    public func scene(for solid: Solid) async throws -> SolidScene {
        try await run { try self.buildScene(for: solid, notifyTessellation: true) }
    }

    public func section(of solid: Solid, origin: SIMD3<Double>, normal: SIMD3<Double>,
                        displayDeflection: Double = 0.1) async throws -> SectionSurface? {
        try await run {
            var area = 0.0, perimeter = 0.0, centroid = MCGPoint(), moments = MCGSectionMoments(), mesh: OpaquePointer?
            try Self.check(mcg_section_mesh_detailed(solid.pointer, MCGPlane(origin, normal), displayDeflection, &area, &perimeter, &centroid, &moments, &mesh))
            guard let mesh else { return nil }
            defer { mcg_release_mesh(mesh) }
            return SectionSurface(area: area, perimeter: perimeter >= 0 ? perimeter : nil, centroid: centroid.vector,
                                  moments: SectionMoments(moments), mesh: DisplayMesh(mcg_mesh_view(mesh), shape: nil))
        }
    }

    /// Visible orthographic linework in millimeters. Positive Y is towardViewer crossed with right.
    public func drawingLines(of solid: Solid, origin: SIMD3<Double>, right: SIMD3<Double>,
                             towardViewer: SIMD3<Double>, usesFacetedVisibility: Bool = false) async throws -> [[SIMD2<Double>]] {
        try await drawingProjection(of: solid, origin: origin, right: right, towardViewer: towardViewer,
                                    usesFacetedVisibility: usesFacetedVisibility).lines
    }

    public struct RectangularPocketWitness: Sendable {
        public struct FloorEdge: Sendable {
            public let start, end: SIMD3<Double>
            /// A visible interval viewed from the entry toward the pocket floor.
            public let isVisibleEndOn: Bool
        }

        public let floorEdges: [FloorEdge]
        /// The entry center is verified only when `hasIntactEntry` is true.
        public let entryCenter, floorCenter: SIMD3<Double>
        public let hasIntactEntry: Bool
    }

    /// Returns exact finite floor edges in the order of four corresponding consecutive corner pairs.
    public func rectangularPocketWitness(of solid: Solid, entryCorners: [SIMD3<Double>],
                                         floorCorners: [SIMD3<Double>]) async throws -> RectangularPocketWitness? {
        guard entryCorners.count == 4, floorCorners.count == 4 else { return nil }
        return try await run {
            let entry = entryCorners.map { MCGPoint($0) }, floor = floorCorners.map { MCGPoint($0) }
            var witness = MCGRectangularPocketWitness()
            try Self.check(mcg_rectangular_pocket_witness(solid.pointer, entry, floor, &witness))
            guard witness.found != 0 else { return nil }
            let sides = witness.floorEdges
            let edges = [sides.0, sides.1, sides.2, sides.3].map {
                RectangularPocketWitness.FloorEdge(start: $0.start.vector, end: $0.end.vector, isVisibleEndOn: $0.visibleEndOn != 0)
            }
            return RectangularPocketWitness(floorEdges: edges, entryCenter: witness.entryCenter.vector,
                                            floorCenter: witness.floorCenter.vector, hasIntactEntry: witness.intactEntry != 0)
        }
    }

    public struct DrawingCircularArc: Sendable {
        /// Supporting circle and an interior point of the visible fragment, in world coordinates.
        public let center: SIMD3<Double>, normal: SIMD3<Double>, radius: Double, point: SIMD3<Double>
    }

    public struct DrawingProjection: Sendable {
        public let lines, hiddenLines: [[SIMD2<Double>]]
        public let visibleCircularArcs: [DrawingCircularArc]
        public let usesFacetedVisibility: Bool
    }

    /// Orthographic vector linework and verified analytic circular sharp-edge fragments.
    public func drawingProjection(of solid: Solid, origin: SIMD3<Double>, right: SIMD3<Double>,
                                  towardViewer: SIMD3<Double>, includesHiddenEdges: Bool = false,
                                  usesFacetedVisibility: Bool = false) async throws -> DrawingProjection {
        try await projectedLines { output in
            mcg_drawing_lines(solid.pointer, MCGPoint(origin), MCGPoint(right), MCGPoint(towardViewer),
                              includesHiddenEdges ? 1 : 0, usesFacetedVisibility ? 1 : 0, output)
        }
    }

    public func exactAssemblyLines(of bodies: [Solid], origin: SIMD3<Double>, right: SIMD3<Double>,
                                   towardViewer: SIMD3<Double>) async throws -> DrawingProjection {
        try await projectedLines { output in
            withExtendedLifetime(bodies) {
                let pointers: [OpaquePointer?] = bodies.map(\.pointer)
                return mcg_exact_assembly_lines(pointers, pointers.count, MCGPoint(origin), MCGPoint(right), MCGPoint(towardViewer), output)
            }
        }
    }

    private func projectedLines(_ project: @escaping @Sendable (UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus) async throws -> DrawingProjection {
        try await runCancellable { checkCancellation in
            var output: OpaquePointer?
            try Self.check(project(&output))
            guard let output else { throw GeometryFailure(.kernel, "OCCT returned no drawing linework.") }
            defer { mcg_release_drawing(output) }
            try checkCancellation()
            let drawing = mcg_drawing_view(output)
            let visible = Self.drawingSpans(points: .init(start: drawing.points, count: drawing.pointCount),
                                            spans: .init(start: drawing.spans, count: drawing.spanCount))
            let hidden = Self.drawingSpans(points: .init(start: drawing.hiddenPoints, count: drawing.hiddenPointCount),
                                           spans: .init(start: drawing.hiddenSpans, count: drawing.hiddenSpanCount))
            let arcs = UnsafeBufferPointer(start: drawing.visibleCircularArcs, count: drawing.visibleCircularArcCount).map {
                DrawingCircularArc(center: $0.center.vector, normal: $0.normal.vector, radius: $0.radius, point: $0.point.vector)
            }
            return DrawingProjection(lines: visible, hiddenLines: hidden, visibleCircularArcs: arcs,
                                     usesFacetedVisibility: drawing.usesFacetedVisibility != 0)
        }
    }

    public struct AssemblyDrawingProjection: Sendable {
        public let lines: [[SIMD2<Double>]]
        /// A point on each body's outward visible linework, in input order.
        public let visibleAnchors: [SIMD2<Double>?]
    }

    public static let maximumAssemblyBodyCount = Int(MCG_MAX_ASSEMBLY_BODIES)

    /// Occlusion-aware sampled linework for an assembly with transient display offsets in millimeters.
    public func assemblyDrawingProjection(of bodies: [(solid: Solid, offset: SIMD3<Double>)], origin: SIMD3<Double>,
                                          right: SIMD3<Double>, towardViewer: SIMD3<Double>) async throws -> AssemblyDrawingProjection {
        try await assemblyDrawingProjections(of: bodies, origin: origin, views: [(right, towardViewer)])[0]
    }

    /// Resolve each view independently on a single private triangulation. Keep it inside this worker job.
    public func assemblyDrawingProjections(of bodies: [(solid: Solid, offset: SIMD3<Double>)], origin: SIMD3<Double>,
                                           views: [(right: SIMD3<Double>, towardViewer: SIMD3<Double>)]) async throws -> [AssemblyDrawingProjection] {
        guard !views.isEmpty else { return [] }
        return try await runCancellable { checkCancellation in
            var prepared: OpaquePointer?
            let pointers: [OpaquePointer?] = bodies.map(\.solid.pointer)
            let offsets = bodies.map { MCGPoint($0.offset) }
            try Self.check(mcg_prepare_assembly_drawing(pointers, offsets, bodies.count, &prepared))
            guard let prepared else { throw GeometryFailure(.kernel, "OCCT returned no assembly drawing mesh.") }
            defer { mcg_release_drawing_mesh(prepared) }
            return try views.map { view in
                try checkCancellation()
                var output: OpaquePointer?
                var anchors = Array(repeating: MCGPoint2(x: .nan, y: .nan), count: bodies.count)
                try Self.check(mcg_assembly_drawing_lines(prepared, bodies.count, MCGPoint(origin), MCGPoint(view.right),
                                                           MCGPoint(view.towardViewer), &anchors, &output))
                guard let output else { throw GeometryFailure(.kernel, "OCCT returned no assembly drawing linework.") }
                defer { mcg_release_drawing(output) }
                try checkCancellation()
                let drawing = mcg_drawing_view(output)
                let lines = Self.drawingSpans(points: .init(start: drawing.points, count: drawing.pointCount),
                                              spans: .init(start: drawing.spans, count: drawing.spanCount))
                return AssemblyDrawingProjection(lines: lines, visibleAnchors: anchors.map {
                    $0.x.isFinite && $0.y.isFinite ? SIMD2($0.x, $0.y) : nil
                })
            }
        }
    }

    private static func drawingSpans(points: UnsafeBufferPointer<MCGPoint2>,
                                     spans: UnsafeBufferPointer<MCGDrawingSpan>) -> [[SIMD2<Double>]] {
        spans.map { span in
            points[span.first..<(span.first + span.count)].map { SIMD2($0.x, $0.y) }
        }
    }

    public struct ExtrudedBody: Sendable {
        public let profileKey: String
        public let solid: Solid
        let sweepCaps: SweepCapKeys?
    }

    public func extrude(_ draft: SketchDraft, frame: SketchFrame,
                        start: Double = 0, distance: Double) async throws -> [ExtrudedBody] {
        try await extrude(draft, frame: frame, start: start, distance: distance, mode: .newBody, extent: .distance)
    }

    func extrude(_ draft: SketchDraft, frame: SketchFrame, start: Double,
                 distance: Double, mode: ExtrudeParameters.Mode, extent: ExtrudeParameters.Extent,
                 outputs: [FeatureOutput] = [], draftAngle: Double = 0) async throws -> [ExtrudedBody] {
        let job = try extrusionJob(draft, frame: frame, start: start, distance: distance, mode: mode,
                                   extent: extent, outputs: outputs, draftAngle: draftAngle)
        return try await run(job)
    }

    typealias BodyJob = @Sendable () throws -> [ExtrudedBody]
    typealias BuiltBody = (key: String, scene: SolidScene, sweepCaps: SweepCapKeys?)
    typealias BuildResult = Result<[BuiltBody], Error>

    func extrusionJob(_ draft: SketchDraft, frame: SketchFrame, start: Double, distance: Double,
                      mode: ExtrudeParameters.Mode, extent: ExtrudeParameters.Extent,
                      outputs: [FeatureOutput], draftAngle: Double) throws -> BodyJob {
        guard extent != .toFace else {
            throw GeometryFailure(.missingInput, "Choose a planar termination face.", fields: .support)
        }
        let sweepMode = extent == .throughAll ? MCG_SWEEP_THROUGH_CUT : mode.nativeSweepMode
        return profileJob(draft, outputs: outputs) { curves, count, out in
            if draftAngle == 0 { return mcg_extrude(curves, count, frame.native, start, distance, sweepMode, out) }
            return mcg_extrude_tapered(curves, count, frame.native, start, distance, draftAngle, sweepMode, out)
        }
    }

    func extrude(_ draft: SketchDraft, frame: SketchFrame, to end: (origin: SIMD3<Double>, normal: SIMD3<Double>),
                 direction: Double, mode: ExtrudeParameters.Mode, outputs: [FeatureOutput]) async throws -> [ExtrudedBody] {
        try await profileSweep(draft, outputs: outputs) { curves, count, out in
            mcg_extrude_to_plane(curves, count, frame.native, MCGPlane(end.origin, end.normal), direction, mode.nativeSweepMode, out)
        }
    }

    func requireExtrusionFaceCoverage(_ draft: SketchDraft, frame: SketchFrame, direction: Double,
                                      on body: Solid, face: String, pattern: CutPattern?) async throws {
        let frames = pattern?.instanceTransforms.map { $0.apply(to: frame) } ?? [frame]
        let positions = pattern?.holePositions ?? []
        try await runCancellable { cancellation in
            let curves = draft.entities.compactMap(\.nativeProfileCurve)
            try face.withCString { key in
                try curves.withUnsafeBufferPointer { profile in
                    for (index, pose) in frames.enumerated() {
                        try cancellation()
                        let report = mcg_verify_extrusion_face_coverage(profile.baseAddress, profile.count, pose.native,
                                                                         body.pointer, key, direction)
                        do { try Self.check(report) }
                        catch let failure as GeometryFailure where failure.fields == [.support] && positions.indices.contains(index) {
                            throw GeometryFailure(failure.kind, "\(positions[index].title). \(failure.message)",
                                                  fields: .support, inputIndex: index)
                        }
                    }
                }
            }
        }
    }

    func extrude(_ draft: SketchDraft, frame: SketchFrame, to end: (origin: SIMD3<Double>, normal: SIMD3<Double>),
                 direction: Double, pattern: CutPattern, target: Solid, joining: Bool) async throws -> Solid {
        let mode: ExtrudeParameters.Mode = joining ? .join : .cut
        if simd_length(simd_cross(frame.normal, end.normal)) <= 1e-12 {
            // Keep parallel patterns on the established rigid-copy path so older references replay unchanged.
            let distance = simd_dot(end.origin - frame.origin, end.normal) / simd_dot(frame.normal, end.normal)
            guard (0.001...100_000).contains(distance * direction) else {
                throw GeometryFailure(.invalidInput,
                                      "The termination face must be 0.001 to 100,000 mm ahead of the start plane in the chosen direction.",
                                      fields: .support)
            }
            let seeds = try await extrude(draft, frame: frame, start: 0, distance: distance, mode: mode, extent: .distance)
            return try await cut(target, with: seeds.map(\.solid), pattern: pattern, frame: frame, joining: joining)
        }

        return try await run {
            let curves = draft.entities.compactMap(\.nativeProfileCurve)
            let plane = MCGPlane(end.origin, end.normal)
            return try curves.withUnsafeBufferPointer { profile in
                try self.makeSolid { output in
                    switch pattern {
                    case .rectangular(let grid):
                        return mcg_extrude_grid_to_plane(target.pointer, profile.baseAddress, profile.count, frame.native,
                                                         plane, direction, mode.nativeSweepMode, Self.patternGrid(grid, in: frame), output)
                    case .circular(let circle):
                        return mcg_extrude_circle_to_plane(target.pointer, profile.baseAddress, profile.count, frame.native,
                                                           plane, direction, mode.nativeSweepMode, Self.patternCircle(circle, in: frame), output)
                    }
                }
            }
        }
    }

    public func revolve(_ draft: SketchDraft, frame: SketchFrame, axis: CADID, angle: Double) async throws -> [ExtrudedBody] {
        try await revolve(draft, frame: frame, axis: axis, angle: angle, mode: .newBody, outputs: [])
    }

    func revolve(_ draft: SketchDraft, frame: SketchFrame, axis: CADID, angle: Double,
                 mode: ExtrudeParameters.Mode, outputs: [FeatureOutput]) async throws -> [ExtrudedBody] {
        let endpoints = try RevolveParameters.constructionAxis(axis, in: draft)
        return try await revolve(draft, frame: frame, axis: endpoints, angle: angle, mode: mode, outputs: outputs)
    }

    func revolve(_ draft: SketchDraft, frame: SketchFrame, axis: (start: Point2, end: Point2), angle: Double,
                 mode: ExtrudeParameters.Mode, outputs: [FeatureOutput]) async throws -> [ExtrudedBody] {
        try await executeProfile(revolutionJob(draft, frame: frame, axis: axis, angle: angle, mode: mode, outputs: outputs))
    }

    func executeProfile(_ job: @escaping BodyJob) async throws -> [ExtrudedBody] {
        try await run(job)
    }

    func revolutionJob(_ draft: SketchDraft, frame: SketchFrame, axis: (start: Point2, end: Point2), angle: Double,
                       mode: ExtrudeParameters.Mode, outputs: [FeatureOutput]) -> BodyJob {
        profileJob(draft, outputs: outputs) { curves, count, out in
            mcg_revolve(curves, count, frame.native, MCGPoint2(axis.start), MCGPoint2(axis.end), angle, mode.nativeSweepMode, out)
        }
    }

    private static func withLoftSections<T>(
        _ sections: [(id: CADID, draft: SketchDraft, frame: SketchFrame)],
        _ body: (UnsafeBufferPointer<MCGCurve>, UnsafeBufferPointer<MCGLoftSection>) throws -> T
    ) rethrows -> T {
        try withCStrings(sections.map(\.id.description)) { names in
            var curves: [MCGCurve] = []
            let stations = zip(sections, names).map { section, name in
                let start = curves.count
                curves.append(contentsOf: section.draft.entities.compactMap(\.nativeProfileCurve))
                return MCGLoftSection(frame: section.frame.native, id: name, count: curves.count - start)
            }
            return try curves.withUnsafeBufferPointer { profiles in
                try stations.withUnsafeBufferPointer { try body(profiles, $0) }
            }
        }
    }

    /// Use the kernel's section matching rules for the inspector without constructing a solid.
    public static func polygonCircleLoftSides(_ sections: [(id: CADID, draft: SketchDraft, frame: SketchFrame)]) -> Int? {
        guard (2...8).contains(sections.count),
              sections.contains(where: { $0.draft.entities.contains { $0.contributesToProfile && $0.curve.kind == .circle } })
        else { return nil }
        return withLoftSections(sections) { curves, stations in
            let count = mcg_polygon_circle_loft_sides(curves.baseAddress, curves.count, stations.baseAddress, stations.count)
            return count > 0 ? count : nil
        }
    }

    /// Signed radians from one regular polygon to the next in the first section’s frame.
    /// A half-pitch value flags a tie in the inspector before building the solid.
    public static func polygonLoftTurns(_ sections: [(id: CADID, draft: SketchDraft, frame: SketchFrame)]) -> [Double]? {
        guard (2...8).contains(sections.count) else { return nil }
        for section in sections {
            var count = 0
            for edge in section.draft.entities where edge.contributesToProfile {
                count += 1
                guard edge.curve.kind == .line, count <= SketchDraft.polygonSideRange.upperBound else { return nil }
            }
            guard SketchDraft.polygonSideRange.contains(count) else { return nil }
        }
        return withLoftSections(sections) { curves, stations in
            let count = stations.count - 1
            var turns = [Double](repeating: 0, count: count)
            let status = mcg_regular_loft_turns(curves.baseAddress, curves.count, stations.baseAddress,
                                                stations.count, &turns, count)
            return status.code == MCG_OK ? turns : nil
        }
    }

    func loft(_ sections: [(id: CADID, draft: SketchDraft, frame: SketchFrame)], id: CADID,
              wallThickness: Double? = nil, rail: (draft: SketchDraft, frame: SketchFrame)? = nil) async throws -> Solid {
        try await run {
            let guide = try rail.map { rail in
                let curves = rail.draft.entities.compactMap(\.nativeProfileCurve)
                guard (1...14).contains(curves.count) else {
                    throw GeometryFailure(.invalidInput, "Use one or two guide chains with joins on the section planes.", fields: .path)
                }
                return (curves, rail.frame.native)
            }
            return try Self.withLoftSections(sections) { profileBuffer, stationBuffer in
                try id.description.withCString { seed in
                    try self.makeSolid { out in
                        if let guide {
                            return guide.0.withUnsafeBufferPointer { rails in
                                mcg_loft_guides(profileBuffer.baseAddress, profileBuffer.count, stationBuffer.baseAddress,
                                                stationBuffer.count, rails.baseAddress, rails.count, guide.1,
                                                wallThickness ?? 0, seed, out)
                            }
                        }
                        if let wallThickness {
                            return mcg_loft_hollow(profileBuffer.baseAddress, profileBuffer.count, stationBuffer.baseAddress,
                                                   stationBuffer.count, wallThickness, seed, out)
                        }
                        return mcg_loft(profileBuffer.baseAddress, profileBuffer.count, stationBuffer.baseAddress,
                                        stationBuffer.count, seed, out)
                    }
                }
            }
        }
    }

    func sweep(_ section: SketchEntity, frame: SketchFrame, path: [SketchEntity], pathFrame: SketchFrame,
               parameters: SweepParameters, id: CADID) async throws -> Solid {
        guard let sectionCurve = section.nativeProfileCurve else {
            throw GeometryFailure(.missingInput, "Choose a Sweep section with a profile edge.", fields: .profile)
        }
        let pathCurves = try Self.nativeSweepPath(path)
        return try await runWithCString(id.description) { seed in
            try pathCurves.withUnsafeBufferPointer { route in
                try self.makeSolid {
                    mcg_sweep(sectionCurve, frame.native, pathFrame.native, route.baseAddress,
                              route.count, parameters.wallThickness ?? 0, parameters.outwardThickness, seed, $0)
                }
            }
        }
    }

    func sweep(_ section: [SketchEntity], frame: SketchFrame, path: [SketchEntity], pathFrame: SketchFrame,
               parameters: SweepParameters, id: CADID) async throws -> Solid {
        let profile = section.filter(\.contributesToProfile)
        guard !profile.isEmpty else {
            throw GeometryFailure(.missingInput, "Choose a Sweep section with a profile edge.", fields: .profile)
        }
        if profile.count == 1 {
            return try await sweep(profile[0], frame: frame, path: path, pathFrame: pathFrame, parameters: parameters, id: id)
        }
        let sectionCurves = profile.compactMap(\.nativeProfileCurve)
        let pathCurves = try Self.nativeSweepPath(path)
        return try await runWithCString(id.description) { seed in
            try sectionCurves.withUnsafeBufferPointer { section in
                try pathCurves.withUnsafeBufferPointer { route in
                    let wall = parameters.wallThickness ?? 0
                    return try self.makeSolid {
                        if section.count != 4 && section.allSatisfy({ $0.kind == MCG_LINE }) {
                            return mcg_sweep_polygon(section.baseAddress, section.count, frame.native, pathFrame.native,
                                                     route.baseAddress, route.count, wall, parameters.outwardThickness, seed, $0)
                        }
                        return section.count == 8
                            ? mcg_sweep_rounded_rectangle(section.baseAddress, section.count, frame.native, pathFrame.native,
                                                          route.baseAddress, route.count, wall, parameters.outwardThickness, seed, $0)
                            : mcg_sweep_rectangle(section.baseAddress, section.count, frame.native, pathFrame.native,
                                                  route.baseAddress, route.count, wall, parameters.outwardThickness, seed, $0)
                    }
                }
            }
        }
    }

    private static func nativeSweepPath(_ path: [SketchEntity]) throws -> [MCGCurve] {
        let curves = path.compactMap(\.nativeProfileCurve)
        guard curves.count == path.count else {
            throw GeometryFailure(.invalidInput, "Choose sketch edges for the Sweep path.", fields: .path)
        }
        return curves
    }

    private func profileSweep(_ draft: SketchDraft, outputs: [FeatureOutput], fixedCaps: SweepCapKeys? = nil,
                              make: @escaping @Sendable (UnsafePointer<MCGCurve>?, Int, UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus)
        async throws -> [ExtrudedBody] {
        try await run(profileJob(draft, outputs: outputs, fixedCaps: fixedCaps, make: make))
    }

    private func profileJob(_ draft: SketchDraft, outputs: [FeatureOutput], fixedCaps: SweepCapKeys? = nil,
                            make: @escaping @Sendable (UnsafePointer<MCGCurve>?, Int, UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus)
        -> BodyJob {
        return {
            let curves = draft.entities.compactMap(\.nativeProfileCurve)
            var group: OpaquePointer?
            try curves.withUnsafeBufferPointer {
                try Self.check(make($0.baseAddress, $0.count, &group))
            }
            guard let group else { throw GeometryFailure(.kernel, "OCCT returned no profile sweep.") }
            defer { mcg_release_solids(group) }
            let established = Dictionary(uniqueKeysWithValues: outputs.compactMap { output in
                output.sweepCaps.map { (output.provenanceKey, $0) }
            })
            return try (0..<mcg_solid_count(group)).map { index in
                let profileKey = String(cString: mcg_profile_key(group, index))
                var owned: OpaquePointer?
                if let prior = fixedCaps ?? established[profileKey] {
                    try prior.start.withCString { start in
                        try prior.end.withCString { end in
                            try Self.check(mcg_take_solid(group, index, MCGSweepCapKeys(start: start, end: end), &owned))
                        }
                    }
                } else {
                    try Self.check(mcg_take_solid(group, index, MCGSweepCapKeys(), &owned))
                }
                guard let pointer = owned else {
                    throw GeometryFailure(.kernel, "OCCT returned an empty profile sweep result.")
                }
                let keys = mcg_sweep_cap_keys(pointer)
                let caps: SweepCapKeys? = if let start = keys.start, let end = keys.end {
                    SweepCapKeys(start: String(cString: start), end: String(cString: end))
                } else { nil }
                return ExtrudedBody(profileKey: profileKey, solid: Solid(pointer, didRelease: self.didRelease), sweepCaps: caps)
            }
        }
    }

    func saddleTool(frame: SketchFrame, diameter: Double, length: Double, seed: String) async throws -> Solid {
        let tool = MCGHoleTool(center: MCGPoint2(), diameter: diameter, length: length,
                               entranceDiameter: 0, entranceDepth: 0, entrance: MCG_HOLE_STANDARD)
        return try await runWithCStringSolid(seed) { mcg_make_hole_tool(frame.native, tool, $0, $1) }
    }

    func holeTool(_ parameters: HoleParameters, frame: SketchFrame, length: Double, id: CADID) async throws -> Solid {
        let tool = Self.holeToolDefinition(parameters, length: length), pointDepth = parameters.drillPointDepth
        return try await runWithCStringSolid(id.description) { seed, output in
            pointDepth.map { mcg_make_pointed_hole_tool(frame.native, tool, $0, seed, output) }
                ?? mcg_make_hole_tool(frame.native, tool, seed, output)
        }
    }

    typealias HoleSketchLocation = (id: CADID, center: SIMD3<Double>)

    func cutHole(_ target: Solid, parameters: HoleParameters, frame: SketchFrame, layout: SketchFrame,
                 to end: (origin: SIMD3<Double>, normal: SIMD3<Double>), id: CADID,
                 sketchLocations: [HoleSketchLocation]? = nil) async throws -> Solid {
        let plane = MCGPlane(end.origin, end.normal)
        let tool = Self.holeToolDefinition(parameters, length: 0), pattern = parameters.pattern
        let omissions = (pattern?.holePositions ?? []).enumerated().compactMap {
            parameters.omittedPositions.contains($0.element) ? UInt32($0.offset) : nil
        }
        let coincident: Int32 = parameters.coincidentCircularPattern == nil ? 0 : 1
        return try await runWithCString(id.description) { seed in
            if let sketchLocations {
                return try Self.withHoleSketchPlacements(sketchLocations, origin: frame.origin) { placements in
                    try self.makeSolid { mcg_cut_hole_layout_to_plane(target.pointer, frame.native, tool, plane, seed, placements.baseAddress, placements.count, $0) }
                }
            }
            return try self.makeSolid { output in
                omissions.withUnsafeBufferPointer { omitted in
                    switch pattern {
                    case .rectangular(let grid):
                        mcg_cut_hole_grid_to_plane(target.pointer, frame.native, tool, plane, seed,
                                                   Self.patternGrid(grid, in: layout), omitted.baseAddress, omitted.count, output)
                    case .circular(let circle):
                        mcg_cut_hole_circle_to_plane(target.pointer, frame.native, tool, plane, seed,
                                                     Self.patternCircle(circle, in: layout), coincident, omitted.baseAddress, omitted.count, output)
                    case nil:
                        mcg_cut_hole_to_plane(target.pointer, frame.native, tool, plane, seed, output)
                    }
                }
            }
        }
    }

    func cutHoleLayout(_ target: Solid, cutter: Solid, at locations: [HoleSketchLocation],
                       origin: SIMD3<Double>) async throws -> Solid {
        try await run {
            try Self.withHoleSketchPlacements(locations, origin: origin) { placements in
                try self.makeSolid {
                    mcg_cut_hole_layout(target.pointer, cutter.pointer, placements.baseAddress, placements.count, $0)
                }
            }
        }
    }

    /// Cuts each selected stock and returns its independently proved authored positions.
    func cutGroupedHole(_ targets: [Solid], cutter: Solid, at locations: [HoleSketchLocation],
                        origin: SIMD3<Double>, preservingSeedIdentity: Bool = false) async throws
        -> (solids: [Solid], positions: [Set<Int>]) {
        guard HoleParameters.sketchTargetCount.contains(targets.count) else {
            throw GeometryFailure(.invalidInput, "Choose from 1 to 64 target bodies for the hole.", fields: .target)
        }
        guard HoleParameters.sketchCenterCount.contains(locations.count) else {
            throw GeometryFailure(.invalidInput, "Choose from 1 to 100 hole positions.", fields: .profile)
        }
        return try await runGroupedSolids(targets: targets, positions: locations.count,
                                          missingMessage: "OCCT did not return a drilled solid for each body.") { stocks, context, outputs, proof in
            try Self.withHoleSketchPlacements(locations, origin: origin) { placements in
                mcg_cut_grouped_hole(stocks.baseAddress, stocks.count, cutter.pointer, placements.baseAddress,
                                     placements.count, preservingSeedIdentity ? 1 : 0, WorkerCancellation.nativeCheck,
                                     context, outputs, proof)
            }
        }
    }

    /// Proves which candidates overlap at least one Hole position without cutting them.
    func intersectedHoleTargetIndices(_ targets: [Solid], cutter: Solid, at locations: [HoleSketchLocation],
                                      origin: SIMD3<Double>) async throws -> [Int] {
        guard !targets.isEmpty else { return [] }
        return try await runCancellableContext { _, context in
            try Self.withSolidPointers(targets) { stocks in
                try Self.withHoleSketchPlacements(locations, origin: origin) { placements in
                    var captured = [UInt8](repeating: 0, count: stocks.count)
                    try Self.checkCancellable(captured.withUnsafeMutableBufferPointer { proof in
                        mcg_capture_grouped_hole_targets(stocks.baseAddress, stocks.count, cutter.pointer,
                                                         placements.baseAddress, placements.count,
                                                         WorkerCancellation.nativeCheck, context, proof.baseAddress)
                    })
                    return captured.indices.filter { captured[$0] == 1 }
                }
            }
        }
    }

    /// Replays only the new positions. The identity at index zero proves separation from the source tool.
    func repeatFeature(stocks: [Solid], seed: Solid, placements: [ResolvedFaceMove], mode: ExtrudeParameters.Mode,
                       id: CADID) async throws -> (solids: [Solid], positions: [Set<Int>]) {
        guard (1...64).contains(stocks.count), mode != .join || stocks.count == 1 else {
            throw GeometryFailure(.invalidInput, "Choose one target for Repeat Join or up to 64 for Repeat Cut.", fields: .target)
        }
        guard (2...32).contains(placements.count) else {
            throw GeometryFailure(.invalidInput, "Choose 2 to 32 positions including the original.", fields: .profile)
        }
        let nativePlacements = placements.map {
            MCGFeatureRepeatPlacement(rotation: MCGQuaternion($0.rotation), translation: MCGPoint($0.translation))
        }
        return try await runGroupedSolids(targets: stocks, positions: placements.count,
                                          missingMessage: "OCCT did not return a repeated solid for each body.") { targets, context, outputs, proof in
            nativePlacements.withUnsafeBufferPointer { positions in
                id.description.withCString { featureKey in
                    mcg_repeat_feature(targets.baseAddress, targets.count, seed.pointer, positions.baseAddress,
                                       positions.count, mode.nativeSweepMode, featureKey,
                                       WorkerCancellation.nativeCheck, context, outputs, proof)
                }
            }
        }
    }

    private func runGroupedSolids(
        targets: [Solid], positions positionCount: Int, missingMessage: String,
        _ invoke: @escaping @Sendable (UnsafeBufferPointer<OpaquePointer?>, UnsafeRawPointer,
                                       UnsafeMutablePointer<OpaquePointer?>?, UnsafeMutablePointer<UInt8>?) throws -> MCGStatus
    ) async throws -> (solids: [Solid], positions: [Set<Int>]) {
        try await runCancellableContext { _, context in
            try Self.withSolidPointers(targets) { stocks in
                var handles = [OpaquePointer?](repeating: nil, count: stocks.count)
                var hits = [UInt8](repeating: 0, count: stocks.count * positionCount)
                let status = try handles.withUnsafeMutableBufferPointer { outputs in
                    try hits.withUnsafeMutableBufferPointer { proof in
                        try invoke(stocks, context, outputs.baseAddress, proof.baseAddress)
                    }
                }
                try Self.checkCancellable(status)
                let owned = handles.compactMap { $0 }
                guard owned.count == stocks.count else {
                    for handle in owned { mcg_release_shape(handle) }
                    throw GeometryFailure(.kernel, missingMessage, fields: .target)
                }
                let solids = owned.map { Solid($0, didRelease: self.didRelease) }
                let positions = targets.indices.map { row in
                    Set((0..<positionCount).filter { hits[row * positionCount + $0] == 1 })
                }
                return (solids: solids, positions: positions)
            }
        }
    }

    private static func withHoleSketchPlacements<Result>(_ locations: [HoleSketchLocation], origin: SIMD3<Double>,
        _ perform: (UnsafeBufferPointer<MCGHolePlacement>) throws -> Result) throws -> Result {
        try withCStrings(locations.map(\.id.description)) { keys in
            let placements = zip(locations, keys).map { MCGHolePlacement(offset: MCGPoint($0.center - origin), key: $1) }
            return try placements.withUnsafeBufferPointer(perform)
        }
    }

    private static func holeToolDefinition(_ parameters: HoleParameters, length: Double) -> MCGHoleTool {
        let seat = parameters.seat
        let entrance: MCGHoleEntrance = switch parameters.entrance {
        case .standard: MCG_HOLE_STANDARD; case .counterbore: MCG_HOLE_COUNTERBORE; case .countersink: MCG_HOLE_COUNTERSINK
        }
        return MCGHoleTool(center: MCGPoint2(x: 0, y: 0), diameter: parameters.diameter, length: length,
                           entranceDiameter: seat?.diameter ?? 0, entranceDepth: seat?.depth ?? 0, entrance: entrance)
    }

    /// Explicit Booleans can retain the cell-selection method for replay. Never
    /// retry a design failure (a gap, point contact, split result, or thin wall).
    func combine(_ target: Solid, tools: [Solid], operation: BooleanOperation, partition: Bool) async throws -> Solid {
        do {
            if !partition {
                do {
                    switch operation {
                    case .union, .cut: return try await cut(target, with: tools, joining: operation == .union)
                    case .intersect: return try await intersect(target, with: tools)
                    }
                } catch let failure as GeometryFailure where failure.kind == .kernel {
                    // Multi-tool intersection already uses all-member cell selection.
                    if operation == .intersect && tools.count > 1 { throw failure }
                    try Task.checkCancellation()
                }
            }
            return try await run {
                try Self.withSolidPointers(tools) { buffer in
                    let mode = switch operation {
                    case .union: MCG_CELL_UNION
                    case .cut: MCG_CELL_CUT
                    case .intersect: MCG_CELL_INTERSECT
                    }
                    return try self.makeSolid { mcg_boolean_cells(target.pointer, buffer.baseAddress, buffer.count, mode, $0) }
                }
            }
        } catch let failure as GeometryFailure {
            // Preserve the original error kind. The clearance check runs only on
            // failure and only when a single separated pair proves the cause.
            if failure.kind == .noMaterialEffect, tools.count == 1 || operation == .intersect {
                for (i, tool) in tools.enumerated() {
                    try Task.checkCancellation()
                    guard let gap = try? await clearance(between: target, and: tool, includeOverlapMesh: false),
                          gap.overlapVolume == 0 else { continue }
                    let detail = gap.distance > 0
                        ? "Tool \(i + 1) is \(String(format: "%.6g", gap.distance)) mm from the target."
                        : "Tool \(i + 1) only touches the target."
                    throw GeometryFailure(failure.kind, "\(failure.message) \(detail) Move or extend the tool into the target.",
                                          fields: .tool, inputIndex: i)
                }
                try Task.checkCancellation()
            }
            if failure.kind == .emptyResult && operation == .cut {
                throw GeometryFailure(failure.kind, "The cut removes the entire target. Shorten the tools or reverse the target and tool.", fields: .tool)
            }
            if failure.kind == .multipleResults {
                let hint = operation == .cut ? "Leave a connecting web or use Split Body to keep the pieces."
                    : "Adjust the tools so the remaining material connects into one solid."
                throw GeometryFailure(failure.kind, "\(failure.message) \(hint)", fields: .tool)
            }
            throw failure
        }
    }

    public func cut(_ target: Solid, with tools: [Solid], joining: Bool = false) async throws -> Solid {
        try await run { try self.boolean(target, tools: tools, joining: joining) }
    }

    /// Every solid left by a cut that may divide the target.
    func cutLumps(_ target: Solid, with tool: Solid) async throws -> [Solid] {
        try await run {
            var group: OpaquePointer?
            try Self.check(mcg_cut_lumps(target.pointer, tool.pointer, &group))
            guard let lumps = group else { throw GeometryFailure(.kernel, "OCCT returned no cut result.") }
            defer { mcg_release_solids(lumps) }
            return try (0..<mcg_solid_count(lumps)).map { index -> Solid in
                var owned: OpaquePointer?
                try Self.check(mcg_take_solid(lumps, index, MCGSweepCapKeys(), &owned))
                guard let pointer = owned else { throw GeometryFailure(.kernel, "OCCT returned an empty cut result.") }
                return Solid(pointer, didRelease: self.didRelease)
            }
        }
    }

    private func boolean(_ target: Solid, tools: [Solid], joining: Bool = false) throws -> Solid {
        try Self.withSolidPointers(tools) { buffer in
            try self.makeSolid {
                joining ? mcg_join(target.pointer, buffer.baseAddress, buffer.count, $0)
                        : mcg_cut(target.pointer, buffer.baseAddress, buffer.count, $0)
            }
        }
    }

    /// Joins ordered stocks into one solid and measures the material added by the swept profiles.
    func joinProfile(stocks: [Solid], tools: [Solid], pattern: CutPattern? = nil,
                     frame: SketchFrame? = nil) async throws -> (solid: Solid, addedVolume: Double) {
        guard pattern == nil || frame != nil else {
            throw GeometryFailure(.invalidInput, "A Join pattern needs a sketch plane.", fields: .profile)
        }
        return try await runCancellableContext { _, context in
            try Self.withSolidPointers(stocks) { targets in
                try Self.withSolidPointers(tools) { sweeps in
                    var addedVolume = 0.0
                    let solid = try self.makeSolid { output in
                        try Self.withCutPattern(pattern, frame: frame) { grid, circle in
                            mcg_join_profile_stocks(targets.baseAddress, targets.count, sweeps.baseAddress,
                                                    sweeps.count, grid, circle, WorkerCancellation.nativeCheck,
                                                    context, output, &addedVolume)
                        }
                    }
                    return (solid: solid, addedVolume: addedVolume)
                }
            }
        }
    }

    /// Proves measurable overlap against the combined cutter without creating a Cut result.
    func intersectedProfileCutTargetIndices(_ targets: [Solid], tools: [Solid], pattern: CutPattern?, frame: SketchFrame) async throws -> [Int] {
        let volumes = try await profileCutOverlapVolumes(targets, tools: tools, pattern: pattern, frame: frame)
        return volumes.indices.filter { volumes[$0] > 0 }
    }

    func profileCutOverlapVolume(of target: Solid, with tools: [Solid], pattern: CutPattern? = nil,
                                 frame: SketchFrame? = nil) async throws -> Double {
        try await profileCutOverlapVolumes([target], tools: tools, pattern: pattern, frame: frame)[0]
    }

    private func profileCutOverlapVolumes(_ targets: [Solid], tools: [Solid], pattern: CutPattern?,
                                          frame: SketchFrame?) async throws -> [Double] {
        guard !targets.isEmpty else { return [] }
        return try await runCancellableContext { _, context in
            try Self.withSolidPointers(targets) { stocks in
                try Self.withSolidPointers(tools) { cutters in
                    var volumes = [Double](repeating: 0, count: stocks.count)
                    let status = try volumes.withUnsafeMutableBufferPointer { output in
                        try Self.withCutPattern(pattern, frame: frame, missingFrame: "A cutter pattern needs a sketch plane.") { grid, circle in
                            mcg_profile_cut_overlap_volumes(stocks.baseAddress, stocks.count, cutters.baseAddress,
                                                            cutters.count, grid, circle,
                                                            WorkerCancellation.nativeCheck, context, output.baseAddress)
                        }
                    }
                    try Self.checkCancellable(status)
                    return volumes
                }
            }
        }
    }

    private static func withCutPattern<T>(
        _ pattern: CutPattern?, frame: SketchFrame?,
        missingFrame: String = "A Join pattern needs a sketch plane.",
        _ call: (UnsafePointer<MCGCutGrid>?, UnsafePointer<MCGCutCircle>?) -> T
    ) throws -> T {
        guard let pattern else { return call(nil, nil) }
        guard let frame else { throw GeometryFailure(.invalidInput, missingFrame, fields: .profile) }
        switch pattern {
        case .rectangular(let p): var grid = patternGrid(p, in: frame); return call(&grid, nil)
        case .circular(let p): var circle = patternCircle(p, in: frame); return call(nil, &circle)
        }
    }

    func applySweep(_ sweep: Solid, to target: Solid, mode: ExtrudeParameters.Mode) async throws -> Solid {
        try await runSolid { mcg_apply_sweep(target.pointer, sweep.pointer, mode.nativeSweepMode, $0) }
    }

    public func intersect(_ target: Solid, with tool: Solid) async throws -> Solid {
        try await intersect(target, with: [tool])
    }

    public func intersect(_ target: Solid, with tools: [Solid]) async throws -> Solid {
        try await run {
            try Self.withSolidPointers(tools) { buffer in
                try self.makeSolid { mcg_intersect_many(target.pointer, buffer.baseAddress, buffer.count, $0) }
            }
        }
    }

    func cut(_ target: Solid, coincidentHole cutter: Solid, positions: Int) async throws -> Solid {
        try await runSolid { mcg_cut_coincident_hole(target.pointer, cutter.pointer, UInt32(positions), $0) }
    }

    func cut(_ target: Solid, with tools: [Solid], pattern: CutPattern, frame: SketchFrame,
             joining: Bool = false, omittingPositions: [UInt32] = []) async throws -> Solid {
        guard !joining || omittingPositions.isEmpty else {
            throw GeometryFailure(.invalidInput, "Hole position omissions are only available for cuts.")
        }
        return try await run {
            try Self.withSolidPointers(tools) { buffer in
                try self.makeSolid { output in
                    omittingPositions.withUnsafeBufferPointer { omitted in
                        switch pattern {
                        case .rectangular(let pattern):
                            let grid = Self.patternGrid(pattern, in: frame)
                            if !omitted.isEmpty {
                                return mcg_cut_grid_omitting(target.pointer, buffer.baseAddress, buffer.count, grid,
                                                             omitted.baseAddress, omitted.count, output)
                            }
                            return (joining ? mcg_join_grid : mcg_cut_grid)(target.pointer, buffer.baseAddress, buffer.count, grid, output)
                        case .circular(let pattern):
                            let circle = Self.patternCircle(pattern, in: frame)
                            if !omitted.isEmpty {
                                return mcg_cut_circle_omitting(target.pointer, buffer.baseAddress, buffer.count, circle,
                                                               omitted.baseAddress, omitted.count, output)
                            }
                            return (joining ? mcg_join_circle : mcg_cut_circle)(target.pointer, buffer.baseAddress, buffer.count, circle, output)
                        }
                    }
                }
            }
        }
    }

    private static func patternGrid(_ pattern: RectangularCutPattern, in frame: SketchFrame) -> MCGCutGrid {
        MCGCutGrid(columns: UInt32(pattern.columns), rows: UInt32(pattern.rows),
                   columnStep: MCGPoint(pattern.displacement(row: 0, column: 1, in: frame)),
                   rowStep: MCGPoint(pattern.displacement(row: 1, column: 0, in: frame)))
    }

    private static func patternCircle(_ pattern: CircularCutPattern, in frame: SketchFrame) -> MCGCutCircle {
        MCGCutCircle(positions: UInt32(pattern.count), center: MCGPoint(frame.world(pattern.center)),
                     normal: MCGPoint(frame.normal), sweep: pattern.sweep,
                     sketchCenter: MCGPoint2(pattern.center), sketchFrame: frame.native)
    }

    func cutPatternDiagnostics(of solid: Solid, omittingPositions: [UInt32] = []) -> CutPatternDiagnostics {
        withExtendedLifetime(solid) {
            let view = mcg_cut_pattern_diagnostics(solid.pointer)
            var misses: [Int] = []
            var coincident: [Int] = []
            var omitted = Set(omittingPositions.map { Int($0) + 1 })
            for (index, effect) in UnsafeBufferPointer(start: view.positions, count: view.count).enumerated() {
                let position = index + 1
                guard !omitted.contains(position) else { continue }
                switch effect {
                case MCG_CUT_POSITION_NO_STOCK: misses.append(position)
                case MCG_CUT_POSITION_COINCIDENT: coincident.append(position)
                case MCG_CUT_POSITION_OMITTED: omitted.insert(position)
                default: break
                }
            }
            return CutPatternDiagnostics(positionsWithoutMaterial: misses, coincidentPositions: coincident,
                                         omittedPositions: omitted.sorted())
        }
    }

    public func fillet(_ target: Solid, edges: [String], radius: Double, chamfer: Bool = false) async throws -> Solid {
        try await fillet(target, edges: edges, radius: radius, chamfer: chamfer, requiresExplicitTangentEdges: true)
    }

    func fillet(_ target: Solid, edges: [String], radius: Double, chamfer: Bool,
                requiresExplicitTangentEdges: Bool) async throws -> Solid {
        try await finishEdges(on: target, edges: edges, distance: radius,
                              method: chamfer ? .chamfer : .fillet,
                              requiresExplicitTangentEdges: requiresExplicitTangentEdges)
    }

    public func variableFilletEndpoints(on target: Solid, edge: String) async throws
        -> (start: VariableFilletEndpoint, end: VariableFilletEndpoint) {
        let contour = try await variableFilletContour(on: target, edge: edge)
        return (contour.start, contour.end)
    }

    public func variableFilletContour(on target: Solid, edge: String) async throws
        -> (start: VariableFilletEndpoint, end: VariableFilletEndpoint, edgeCount: Int) {
        try await runWithCString(edge) { edgeKey in
            var start = MCGFilletEndpoint(), end = MCGFilletEndpoint(), edgeCount = 0
            try Self.check(mcg_variable_fillet_contour(target.pointer, edgeKey, &start, &end, &edgeCount))
            guard let startKey = start.key, let endKey = end.key else {
                throw GeometryFailure(.reference, "The fillet path has no persistent endpoints.", fields: .support)
            }
            return (VariableFilletEndpoint(key: String(cString: startKey), point: start.point.vector),
                    VariableFilletEndpoint(key: String(cString: endKey), point: end.point.vector), edgeCount)
        }
    }

    public func cornerFillet(_ target: Solid, edges: [String], parameters: CornerFilletParameters) async throws -> Solid {
        try await run {
            try Self.withCStringBuffer(edges) { buffer in
                let arms = parameters.arms.map { MCGCornerArm(radius: $0.radius, setback: $0.setback) }
                return try self.makeSolid { mcg_corner_fillet(target.pointer, buffer.baseAddress, buffer.count, parameters.radius, arms, $0) }
            }
        }
    }

    public func variableFillet(_ target: Solid, edge: String, parameters: VariableFilletParameters) async throws -> Solid {
        try await runWithCString(edge) { edgeKey in
            try parameters.startVertexKey.withCString { start in
                try parameters.endVertexKey.withCString { end in
                    try self.makeSolid { out in
                        let stations = parameters.stations.map { MCGFilletStation(radius: $0.radius, percent: $0.percent) }
                        return mcg_variable_fillet_with_stations(target.pointer, edgeKey, start, end,
                                                                 parameters.startRadius, parameters.endRadius,
                                                                 stations, stations.count, out)
                    }
                }
            }
        }
    }

    public func chamfer(_ target: Solid, edges: [String], referenceFace: String, distance: Double,
                        otherDistance: Double) async throws -> Solid {
        try await finishEdges(on: target, edges: edges, distance: distance,
                              method: .twoDistanceChamfer(referenceFace: referenceFace, otherDistance: otherDistance),
                              requiresExplicitTangentEdges: true)
    }

    public func chamfer(_ target: Solid, edges: [String], referenceFace: String, distance: Double,
                        angle: Double) async throws -> Solid {
        try await finishEdges(on: target, edges: edges, distance: distance,
                              method: .distanceAngleChamfer(referenceFace: referenceFace, angle: angle),
                              requiresExplicitTangentEdges: true)
    }

    /// Exact planar faces shared by every selected edge of this solid.
    public func chamferReferenceFaces(on solid: Solid, edges: [String]) async throws -> [UInt32] {
        try await run {
            try Self.withCStringBuffer(edges) { buffer in
                var count = 0, ordinals = [UInt32](repeating: 0, count: 2)
                try ordinals.withUnsafeMutableBufferPointer {
                    try Self.check(mcg_chamfer_reference_faces(solid.pointer, buffer.baseAddress, buffer.count, $0.baseAddress, $0.count, &count))
                }
                return Array(ordinals.prefix(count))
            }
        }
    }

    private enum EdgeFinishMethod: Sendable {
        case fillet, chamfer
        case twoDistanceChamfer(referenceFace: String, otherDistance: Double)
        case distanceAngleChamfer(referenceFace: String, angle: Double)
    }

    private func finishEdges(on target: Solid, edges: [String], distance: Double, method: EdgeFinishMethod,
                             requiresExplicitTangentEdges: Bool) async throws -> Solid {
        try await run {
            try Self.withCStringBuffer(edges) { buffer in
                var shape: OpaquePointer?, missing: OpaquePointer?
                defer { if let missing { mcg_release_bytes(missing) } }
                let explicitEdges: Int32 = requiresExplicitTangentEdges ? 1 : 0
                let status = switch method {
                case .fillet:
                    mcg_fillet(target.pointer, buffer.baseAddress, buffer.count, distance, explicitEdges, &shape, &missing)
                case .chamfer:
                    mcg_chamfer(target.pointer, buffer.baseAddress, buffer.count, distance, explicitEdges, &shape, &missing)
                case .twoDistanceChamfer(let referenceFace, let otherDistance):
                    referenceFace.withCString {
                        mcg_chamfer_two_distances(target.pointer, buffer.baseAddress, buffer.count, $0, distance, otherDistance, &shape, &missing)
                    }
                case .distanceAngleChamfer(let referenceFace, let angle):
                    referenceFace.withCString {
                        mcg_chamfer_distance_angle(target.pointer, buffer.baseAddress, buffer.count, $0, distance, angle, &shape, &missing)
                    }
                }
                if status.code != MCG_OK {
                    let bytes = mcg_byte_view(missing)
                    let keys = UnsafeBufferPointer(start: bytes.data, count: bytes.count).split(separator: 0)
                    throw GeometryFailure(status, missingTangentEdges: keys.map { String(decoding: $0, as: UTF8.self) })
                }
                guard let shape else { throw GeometryFailure(.kernel, "OCCT returned no solid.") }
                return Solid(shape, didRelease: self.didRelease)
            }
        }
    }

    public func transform(_ solid: Solid, by transform: RigidTransform) async throws -> Solid {
        if let alignment = transform.faceAlignment {
            let circular = alignment.referenceKind == .circularEdge
            throw GeometryFailure(.invalidInput, "Resolve both \(circular ? "circular edges" : "faces") before moving the body.",
                                  fields: circular ? .edges : .faces, .support)
        }
        if transform.pivot != nil { return try await transformByAxes(solid, by: transform).solid }
        return try await runSolid { mcg_transform(solid.pointer, MCGPoint(transform.rotation), MCGPoint(transform.translation), $0) }
    }

    public func scale(_ solid: Solid, by parameters: BodyScaleParameters) async throws -> Solid {
        try await scaleResolvingPivot(solid, by: parameters).solid
    }

    private func resolvePivot(_ pivot: RigidTransform.Pivot?, for solid: Solid) async throws -> SIMD3<Double> {
        switch pivot {
        case nil: .zero
        case .bodyCentroid: try await massProperties(of: solid).centroid
        case .custom(let point): point
        }
    }

    func scaleResolvingPivot(_ solid: Solid, by parameters: BodyScaleParameters) async throws -> (solid: Solid, pivot: SIMD3<Double>) {
        let pivot = try await resolvePivot(parameters.pivot, for: solid)
        let scaled = try await runSolid { mcg_scale_body(solid.pointer, parameters.factor, MCGPoint(pivot), $0) }
        return (scaled, pivot)
    }

    /// Measure two posed solids without building display meshes or editing the assembly.
    public func clearance(between first: EvaluatedBody, and second: EvaluatedBody,
                          in pose: [CADID: MotorDrive.Motion]) async throws -> BodyClearance {
        func positioned(_ body: EvaluatedBody) async throws -> Solid {
            guard let motion = pose[body.id], motion.transform.rotation != .zero || motion.translation != .zero else {
                return body.scene.solid
            }
            return try await interferencePose(body, motion: motion).solid
        }
        let a = try await positioned(first)
        let b = try await positioned(second)
        return try await clearance(between: a, and: b, includeOverlapMesh: false)
    }

    func interferencePose(_ body: EvaluatedBody, motion: MotorDrive.Motion) async throws -> AssemblyInterference.ProbeBody {
        try await interferencePoses([(body: body, motion: motion)])[0]
    }

    func interferencePoses(_ requests: [(body: EvaluatedBody, motion: MotorDrive.Motion?)]) async throws -> [AssemblyInterference.ProbeBody] {
        if requests.isEmpty { return [] }
        let transforms = try requests.map { request -> RigidTransform? in
            guard let motion = request.motion else { return nil }
            let transform = motion.transform
            try transform.validatePivot()
            return transform
        }
        return try await runCancellable { cancellation in
            var results = [AssemblyInterference.ProbeBody?](repeating: nil, count: requests.count)
            let buckets = Self.groupBySolid(requests, solid: \.body.scene.solid) { index, request in
                guard let motion = request.motion else { results[index] = .init(request.body); return true }
                if let cached = request.body.scene.solid.cachedPose(for: motion) {
                    results[index] = .init(id: request.body.id, solid: cached.solid, properties: cached.properties)
                    return true
                }
                return false
            }
            if !buckets.isEmpty {
                let map: [Int: Result<(Solid, SolidProperties), Error>] = Self.runParallelGroups(
                    buckets, maxLanes: 12, cancellation: cancellation
                ) { indices, record in
                    for index in indices where !cancellation.isCancelled {
                        let request = requests[index], motion = request.motion!, transform = transforms[index]!
                        record(index, Result {
                            var measured = MCGProperties()
                            let solid = try self.makeSolid {
                                mcg_interference_pose(request.body.scene.solid.pointer, MCGPoint(transform.rotation),
                                                      MCGPoint(transform.translation), MCGPoint(motion.pivot), &measured, $0)
                            }
                            return (solid, SolidProperties(measured))
                        })
                    }
                }
                try cancellation()
                for index in requests.indices where results[index] == nil {
                    let (solid, properties) = try map[index]!.get()
                    let request = requests[index], motion = request.motion!, source = request.body.scene.solid
                    solid.poseSource = source; solid.poseMotion = motion
                    source.rememberPose(.init(motion: motion, solid: solid, properties: properties))
                    results[index] = .init(id: request.body.id, solid: solid, properties: properties)
                }
            }
            return results.map { $0! }
        }
    }

    func transformByAxes(_ solid: Solid, by transform: RigidTransform) async throws -> (solid: Solid, placement: ResolvedAxisMove) {
        try transform.validatePivot()
        let pivot = try await resolvePivot(transform.pivot, for: solid)
        return try await run {
            var rotation = MCGQuaternion(), translation = MCGPoint()
            let moved = try self.makeSolid {
                mcg_transform_with_pivot(solid.pointer, MCGPoint(transform.rotation), MCGPoint(transform.translation), MCGPoint(pivot),
                                         &rotation, &translation, $0)
            }
            let exact = simd_quatd(real: rotation.w, imag: SIMD3(rotation.x, rotation.y, rotation.z))
            return (moved, ResolvedAxisMove(pivot: pivot, rotation: exact, translation: translation.vector))
        }
    }

    func transform(_ solid: Solid, by placement: ResolvedFaceMove) async throws -> Solid {
        let rotation = MCGQuaternion(placement.rotation)
        return try await runSolid { mcg_transform_quaternion(solid.pointer, rotation, MCGPoint(placement.translation), $0) }
    }

    /// Rotates around a directed world-space axis by a signed angle in radians.
    public func rotate(_ solid: Solid, origin: SIMD3<Double>, normal: SIMD3<Double>, angle: Double) async throws -> Solid {
        try await runSolid { mcg_rotate_about(solid.pointer, MCGPoint(origin), MCGPoint(normal), angle, $0) }
    }

    private func placementFailure(_ failure: GeometryFailure, at copy: BodyPatternParameters.Placement) -> GeometryFailure {
        let message = "\(copy.label): \(failure.message)"
        if copy.helical && [.invalidInput, .invalidShape].contains(failure.kind) {
            return GeometryFailure(failure.kind, message, fields: .axialStep, .sweep, .patternCenterX, .patternCenterY)
        }
        return GeometryFailure(failure.kind, message)
    }

    private func placeCopy(_ copy: BodyPatternParameters.Placement, of source: Solid,
                           instance: UnsafeMutablePointer<MCGRigidInstance>? = nil) throws -> Solid {
        do {
            return try makeSolid {
                switch copy.motion {
                case .rigid(let t): return mcg_transform_instance(source.pointer, MCGPoint(t.rotation), MCGPoint(t.translation), instance, $0)
                case .rotate(let o, let n, let a): return mcg_rotate_about_instance(source.pointer, MCGPoint(o), MCGPoint(n), a, instance, $0)
                case .oriented(let rotation, let translation):
                    return mcg_transform_quaternion_instance(source.pointer, MCGQuaternion(rotation), MCGPoint(translation), instance, $0)
                }
            }
        } catch let failure as GeometryFailure {
            throw placementFailure(failure, at: copy)
        }
    }

    private func placedScene(_ source: SolidScene, solid: Solid, instance: MCGRigidInstance) throws -> SolidScene {
        guard instance.sameOrdinals != 0 else { return try buildScene(for: solid) }
        return SolidScene(solid: solid, properties: SolidProperties(instance.properties),
                          mesh: DisplayMesh(placing: source.mesh, with: instance, shape: solid.pointer))
    }

    func placedScene(of source: SolidScene, by placement: ResolvedFaceMove) async throws -> SolidScene {
        try await run {
            var instance = MCGRigidInstance()
            let solid = try self.makeSolid {
                mcg_transform_quaternion_instance(source.solid.pointer, MCGQuaternion(placement.rotation), MCGPoint(placement.translation), &instance, $0)
            }
            return try self.placedScene(source, solid: solid, instance: instance)
        }
    }

    public func translatedScene(of source: SolidScene, by translation: SIMD3<Double>) async throws -> SolidScene {
        try await run {
            var instance = MCGRigidInstance()
            let solid = try self.makeSolid { mcg_transform_instance(source.solid.pointer, MCGPoint(), MCGPoint(translation), &instance, $0) }
            return try self.placedScene(source, solid: solid, instance: instance)
        }
    }

    func patternScenes(of source: SolidScene, placements: [BodyPatternParameters.Placement]) async throws -> [(key: String, scene: SolidScene)] {
        try await runPattern(of: source.solid, placements: placements) { copy in
            var instance = MCGRigidInstance()
            let solid = try self.placeCopy(copy, of: source.solid, instance: &instance)
            return try self.placedScene(source, solid: solid, instance: instance)
        }.map { ($0.key, $0.value) }
    }

    func patternSolids(of source: Solid, placements: [BodyPatternParameters.Placement]) async throws -> [(key: String, solid: Solid)] {
        try await runPattern(of: source, placements: placements) { try self.placeCopy($0, of: source) }.map { ($0.key, $0.value) }
    }

    private func runPattern<Value: Sendable>(
        of source: Solid, placements: [BodyPatternParameters.Placement],
        build: @escaping @Sendable (BodyPatternParameters.Placement) throws -> Value
    ) async throws -> [(key: String, value: Value)] {
        try await runCancellable { checkCancelled in
            if placements.count < 4 {
                return try placements.map { try checkCancelled(); return ($0.provenanceKey, try build($0)) }
            }
            // Populate the immutable verified-properties cache on the source once serially.
            var warmed = MCGProperties()
            _ = mcg_properties(source.pointer, &warmed)
            let buckets = placements.indices.map { [$0] }
            let map: [Int: Result<(String, Value), Error>] = Self.runParallelGroups(buckets, maxLanes: 8, cancellation: checkCancelled) { indices, record in
                let index = indices[0], copy = placements[index]
                record(index, Result { try checkCancelled(); return (copy.provenanceKey, try build(copy)) })
            }
            try checkCancelled()
            return try placements.indices.map { try map[$0]!.get() }
        }
    }

    public func reflect(_ solid: Solid, origin: SIMD3<Double>, normal: SIMD3<Double>) async throws -> Solid {
        try await runSolid { mcg_reflect(solid.pointer, MCGPoint(origin), MCGPoint(normal), $0) }
    }

    func reflectJoiningWithCopy(_ solid: Solid, origin: SIMD3<Double>, normal: SIMD3<Double>, id: CADID) async throws
        -> (joined: Solid, copy: Solid) {
        let pair = try await runWithCString(id.description) { seed in
            try self.makeSolidPair("OCCT returned an incomplete mirror join.") {
                mcg_reflect_join_with_copy(solid.pointer, MCGPoint(origin), MCGPoint(normal), seed, $0, $1)
            }
        }
        return (pair.0, pair.1)
    }

    func joinBodyCopies(_ source: Solid, copies: [(key: String, solid: Solid)], id: CADID) async throws -> Solid {
        try await run {
            try Self.withCStrings(copies.map { "\(id)/\($0.key)" }) { keys in
                let tools = zip(copies, keys).map { MCGBodyCopy(shape: $0.solid.pointer, key: $1) }
                return try withExtendedLifetime((source, copies)) {
                    try tools.withUnsafeBufferPointer { buffer in
                        try self.makeSolid { mcg_join_body_copies(source.pointer, buffer.baseAddress, buffer.count, $0) }
                    }
                }
            }
        }
    }

    public func split(_ solid: Solid, origin: SIMD3<Double>, normal: SIMD3<Double>, id: CADID) async throws
        -> (negative: Solid, positive: Solid) {
        let pair = try await runWithCString(id.description) { seed in
            try self.makeSolidPair("OCCT returned an incomplete split.") {
                mcg_split_body(solid.pointer, MCGPoint(origin), MCGPoint(normal), seed, $0, $1)
            }
        }
        return (pair.0, pair.1)
    }

    public func shellFaceOpenings(of solid: Solid) async throws -> [ShellFaceOpening] {
        try await run {
            try Self.queryBuffer(MCGShellOpening()) { mcg_shell_face_options(solid.pointer, $0, $1, $2) }.map {
                ShellFaceOpening(ordinal: $0.ordinal, normal: $0.normal.vector, area: $0.area, depth: $0.depth)
            }
        }
    }

    func shell(_ solid: Solid, opening: String?, frame: SketchFrame?, additionalOpenings: [String] = [], thickness: Double,
               floorThickness: Double? = nil, method: ShellParameters.Method? = nil,
               outwardThickness: Double? = nil, walls: [String] = [], wallThicknesses: [Double] = [], id: CADID) async throws -> Solid {
        guard walls.count == wallThicknesses.count, walls.isEmpty || method?.allowsWallOverrides == true else {
            throw GeometryFailure(.invalidInput, "Choose a thickness for each retained wall of a sharp offset shell.", fields: .support)
        }
        guard (method == .thickenTwoSided) == (outwardThickness != nil) else {
            throw GeometryFailure(.invalidInput, "Two Sides requires an independent outward thickness.", fields: .outwardThickness)
        }
        if let method {
            guard floorThickness == nil else {
                throw GeometryFailure(.invalidInput, "Use an independent wall instead of a floor dimension in General Offset.", fields: .floorThickness)
            }
            let openings = [opening].compactMap { $0 } + additionalOpenings
            if method.isThickening {
                guard let opening, additionalOpenings.isEmpty else {
                    throw GeometryFailure(.invalidInput, "Choose one face to thicken.", fields: .support)
                }
                return try await runWithTwoCStrings(opening, id.description) { key, seed in
                    let direction = switch method {
                    case .thickenSymmetric: MCG_THICKEN_SYMMETRIC; case .thickenTwoSided: MCG_THICKEN_TWO_SIDED
                    case .thickenOutward: MCG_THICKEN_OUTWARD; default: MCG_THICKEN_INWARD
                    }
                    return try self.makeSolid { mcg_thicken_face(solid.pointer, key, thickness, direction, outwardThickness ?? 0, seed, $0) }
                }
            }
            guard method.isSealed ? openings.isEmpty : opening != nil else {
                throw GeometryFailure(.invalidInput, "Check the opening faces for this shell method.", fields: .support)
            }
            return try await run {
                try Self.withCStringBuffer(openings) { buffer in
                    try Self.withCStringBuffer(walls) { keys in
                        try id.description.withCString { seed in
                            try self.makeSolid {
                                mcg_shell_with_walls(solid.pointer, buffer.baseAddress, buffer.count, thickness,
                                    method.isOutward ? 1 : 0, method == .roundedOutward ? 1 : 0,
                                    keys.baseAddress, wallThicknesses, keys.count, seed, $0)
                            }
                        }
                    }
                }
            }
        }
        guard let opening, additionalOpenings.isEmpty else {
            throw GeometryFailure(.invalidInput, "Enclosure requires one opening.", fields: .support)
        }
        return try await runWithTwoCStrings(opening, id.description) { key, seed in
            try self.makeSolid { output in
                guard let frame else {
                    return mcg_shell_from_face(solid.pointer, key, thickness, floorThickness ?? thickness,
                                               floorThickness == nil ? 0 : 1, seed, output)
                }
                return floorThickness.map { mcg_shell_with_floor(solid.pointer, key, frame.native, thickness, $0, seed, output) }
                    ?? mcg_shell(solid.pointer, key, frame.native, thickness, seed, output)
            }
        }
    }

    public func connectedBoreFaces(of solid: Solid, wall: String) async throws -> [UInt32] {
        try await runCStringOrdinals(wall) { mcg_connected_bore_faces(solid.pointer, $0, $1, $2, $3) }
    }

    public func draftWallOrdinals(of solid: Solid, neutral: String) async throws -> [UInt32] {
        try await runCStringOrdinals(neutral) { mcg_draft_wall_faces(solid.pointer, $0, $1, $2, $3) }
    }

    public func threadRims(_ solid: Solid, wall: String) async throws -> [UInt32] {
        try await runCStringOrdinals(wall) { mcg_thread_rims(solid.pointer, $0, $1, $2, $3) }
    }

    public func threadSupport(_ solid: Solid, wall: String, start: String) async throws
        -> (isInternal: Bool, stockDiameter: Double, availableLength: Double, startCenter: SIMD3<Double>, inward: SIMD3<Double>) {
        try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            var support = MCGThreadSupport()
            try Self.check(mcg_thread_support(solid.pointer, wallKey, rimKey, &support))
            return (support.isInternal != 0, support.stockDiameter, support.availableLength,
                    support.startCenter.vector, support.inward.vector)
        }
    }

    public func thread(_ solid: Solid, wall: String, start: String, nominalDiameter: Double, pitch: Double,
                       length: Double, id: CADID) async throws -> Solid {
        try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            try id.description.withCString { seed in
                try self.makeSolid { mcg_thread(solid.pointer, wallKey, rimKey, nominalDiameter, pitch, length, seed, $0) }
            }
        }
    }

    private static func threadOptions(_ parameters: ThreadParameters) -> MCGThreadOptions {
        MCGThreadOptions(nominalDiameter: parameters.nominalDiameter, pitch: parameters.pitch, length: parameters.length,
                         startOffset: parameters.startOffset ?? 0, catalogPilotDiameter: parameters.catalogPilotDiameter ?? 0,
                         leftHand: parameters.hand == .left ? 1 : 0, advanced: parameters.usesAdvancedGeometry ? 1 : 0)
    }

    public func thread(_ solid: Solid, wall: String, start: String, parameters: ThreadParameters, id: CADID) async throws -> Solid {
        guard parameters.usesAdvancedGeometry else {
            return try await thread(solid, wall: wall, start: start, nominalDiameter: parameters.nominalDiameter,
                                    pitch: parameters.pitch, length: parameters.length, id: id)
        }
        return try await runHardware(id: id) { seed, cancellation, output in
            wall.withCString { wallKey in
                start.withCString { rimKey in
                    mcg_thread_with_options(solid.pointer, wallKey, rimKey, Self.threadOptions(parameters), seed,
                                             WorkerCancellation.nativeCheck, cancellation, output)
                }
            }
        }
    }

    /// Verifies the actual complete lead-in rim before projecting a drawing leader.
    public func threadEntryRadius(of threaded: Solid, stockDiameter: Double, startCenter: SIMD3<Double>,
                                  inward: SIMD3<Double>, isInternal: Bool, parameters: ThreadParameters) async throws -> Double? {
        try await run {
            var radius: Double = 0
            try Self.check(mcg_thread_entry_radius(threaded.pointer, MCGPoint(startCenter), MCGPoint(inward), isInternal ? 1 : 0,
                                                   stockDiameter, Self.threadOptions(parameters), &radius))
            return radius > 0 ? radius : nil
        }
    }

    func spurGear(_ parameters: SpurGearParameters, id: CADID) async throws -> Solid {
        try await run { try self.makeGear(parameters, id: id) }
    }

    func gearJob(_ parameters: SpurGearParameters, id: CADID) -> BodyJob {
        { [self] in
            [ExtrudedBody(profileKey: Feature.spurGearOutputKey(for: id),
                          solid: try makeGear(parameters, id: id), sweepCaps: nil)]
        }
    }

    private func makeGear(_ parameters: SpurGearParameters, id: CADID) throws -> Solid {
        func tool(_ sketch: SketchDraft, start: Double, distance: Double) throws -> [ExtrudedBody] {
            try extrusionJob(sketch, frame: SketchFrame(.xy), start: start, distance: distance,
                             mode: .newBody, extent: .distance, outputs: [], draftAngle: 0)()
        }
        var gear = try gearSolid(parameters.profile(id: id), width: parameters.faceWidth,
                                       keyPrefix: Feature.spurGearOutputKey(for: id),
                                       path: .rotate(parameters.spanTwist), herringbone: parameters.herringbone,
                                       crossAxisScale: parameters.crossAxis ? parameters.endScale : nil)
        if let hub = parameters.hub {
            // Span the web so the join has positive overlap even for a
            // one-sided extension. Leave the original helix span unchanged.
            let curves = [hub.diameter, parameters.boreDiameter].enumerated().compactMap { index, diameter -> SketchEntity? in
                guard diameter > 0 else { return nil }
                return SketchEntity(.circle(center: .zero, radius: diameter / 2),
                                    id: .derived(from: "org.maccad.spur-gear/\(id)/hub/\(index)"))
            }
            let stock = try tool(SketchDraft(entities: curves), start: -hub.start, distance: parameters.overallWidth)
            gear = try boolean(gear, tools: stock.map(\.solid), joining: true)
        }
        if let spokes = parameters.spokes {
            let windows = try tool(spokes.windows(id: id), start: -1, distance: parameters.faceWidth + 2)
            guard windows.count == spokes.count else {
                throw GeometryFailure(.invalidShape, "Each spoke needs one separate window.", fields: .gearSpokeCount)
            }
            gear = try boolean(gear, tools: windows.map(\.solid))
        }
        guard let key = parameters.keyway else { return gear }
        // Cut after the sweep so even helical and herringbone teeth have a
        // straight slot. Start inside the bore and clear both end faces.
        let radial = Point2(cos(key.angle), sin(key.angle))
        let half = Point2(-radial.y, radial.x) * (key.width / 2)
        let end = radial * (parameters.boreDiameter / 2 + key.depth)
        let corners = [-half, end - half, end + half, half]
        let profile = SketchDraft(entities: corners.indices.map { index in
            SketchEntity(.line(corners[index], corners[(index + 1) % 4]),
                         id: .derived(from: "org.maccad.spur-gear/\(id)/keyway/\(index)"))
        })
        let tools = try tool(profile, start: -(parameters.hub?.start ?? 0) - 1, distance: parameters.overallWidth + 2)
        return try boolean(gear, tools: tools.map(\.solid))
    }

    func gearRack(_ parameters: GearRackParameters, id: CADID) async throws -> Solid {
        try await run {
            try self.gearSolid(parameters.profile(id: id), width: parameters.faceWidth,
                               keyPrefix: Feature.gearRackOutputKey(for: id),
                               path: .translate(parameters.spanShift), herringbone: parameters.herringbone)
        }
    }

    private enum ToothPath: Sendable {
        case rotate(Double), translate(Double)

        var isStraight: Bool {
            switch self { case .rotate(let angle): angle == 0; case .translate(let distance): distance == 0 }
        }
    }

    private func gearSolid(_ profile: SketchDraft, width: Double, keyPrefix: String, path: ToothPath,
                           herringbone: Bool, crossAxisScale: Double? = nil) throws -> Solid {
        // A tooth-count edit changes the profile hash. Key the two end faces
        // by feature so attachments still resolve when the number of teeth changes.
        func key(_ side: String) -> String {
            let bytes = Data("\(keyPrefix)/\(side)".utf8)
            return "shape/\(bytes.sha256Hex)"
        }
        let caps = SweepCapKeys(start: key("start"), end: key("end"))
        if !path.isStraight || crossAxisScale != nil {
            let curves = profile.entities.compactMap(\.nativeProfileCurve)
            return try caps.start.withCString { start in
                try caps.end.withCString { end in
                    try self.makeSolid { out in
                        switch path {
                        case .rotate(let angle):
                            if let scale = crossAxisScale {
                                mcg_cross_axis_gear(curves, curves.count, width, angle, scale, start, end, out)
                            } else {
                                mcg_helical_gear(curves, curves.count, width, angle, herringbone ? 1 : 0, start, end, out)
                            }
                        case .translate(let shift):
                            mcg_helical_rack(curves, curves.count, width, shift, herringbone ? 1 : 0, start, end, out)
                        }
                    }
                }
            }
        }
        let bodies = try profileJob(profile, outputs: [], fixedCaps: caps) { curves, count, out in
            mcg_extrude(curves, count, SketchFrame(.xy).native, 0, width, MCG_SWEEP_NEW_BODY, out)
        }()
        guard bodies.count == 1, let gear = bodies.first else {
            throw GeometryFailure(.invalidShape, "The gear profile must form one solid.", fields: .gearModule)
        }
        return gear.solid
    }

    public func socketHeadFastener(_ parameters: SocketHeadFastenerParameters, id: CADID) async throws -> Solid {
        try await runSolid(socketHeadBuilder(parameters, id: id))
    }

    func socketHeadBuilder(_ parameters: SocketHeadFastenerParameters, id: CADID) -> SolidBuilder {
        let head = parameters.size.socketHead
        return { out in
            id.description.withCString { seed in
                mcg_make_socket_head_fastener(parameters.size.nominalDiameter, parameters.length, head.diameter,
                                              head.height, head.socketAcrossFlats, head.socketDepth, seed, out)
            }
        }
    }

    func helicalCoil(_ coil: HelicalCoilParameters, id: CADID) async throws -> Solid {
        let left: Int32 = coil.hand == .left ? 1 : 0, wall = coil.wallThickness ?? 0
        return try await runHardware(id: id) { seed, cancellation, output in
            if let thickness = coil.stripThickness {
                return mcg_make_strip_coil_cancellable(coil.meanDiameter, coil.wireDiameter, thickness, coil.pitch, coil.turns,
                                                       left, coil.phase, seed, WorkerCancellation.nativeCheck, cancellation, output)
            }
            if let endPitch = coil.endPitch, endPitch != coil.pitch {
                return mcg_make_progressive_coil_cancellable(coil.meanDiameter, coil.endMeanDiameter ?? coil.meanDiameter,
                                                             coil.wireDiameter, coil.pitch, endPitch, coil.turns, left,
                                                             coil.phase, wall, seed, WorkerCancellation.nativeCheck, cancellation, output)
            }
            if let end = coil.endMeanDiameter, end != coil.meanDiameter {
                return mcg_make_conical_coil_cancellable(coil.meanDiameter, end, coil.wireDiameter, coil.pitch, coil.turns,
                                                         left, coil.phase, wall, seed, WorkerCancellation.nativeCheck, cancellation, output)
            }
            return mcg_make_helical_coil_cancellable(coil.meanDiameter, coil.wireDiameter, coil.pitch, coil.turns, left,
                                                     coil.phase, wall, seed, WorkerCancellation.nativeCheck, cancellation, output)
        }
    }

    // Thread cutting dominates lead drive rebuilds. Keep at most two pairs for
    // preview/apply and undo. A nut must still match the exact source shaft.
    private struct LeadPart: Sendable {
        let id: CADID
        let screw: LeadScrewParameters
        let nut: MatchingNutParameters?
        let shaft: Solid?
        let solid: Solid
    }
    private let leadParts = OSAllocatedUnfairLock(initialState: [LeadPart]())

    func leadScrew(_ screw: LeadScrewParameters, id: CADID) async throws -> Solid {
        try await runHardware(id: id, screw: screw) { seed, cancellation, output in
            mcg_make_lead_screw_cancellable(screw.nominalDiameter, screw.pitch, screw.length, Int32(screw.starts),
                                            screw.hand == .left ? 1 : 0, screw.family == .acme ? 1 : 0, seed,
                                            WorkerCancellation.nativeCheck, cancellation, output)
        }
    }

    func matchingNut(_ nut: MatchingNutParameters, for shaft: Solid, screw: LeadScrewParameters, id: CADID) async throws -> Solid {
        try await runHardware(id: id, screw: screw, nut: nut, shaft: shaft) { seed, cancellation, output in
            mcg_make_matching_nut_cancellable(shaft.pointer, screw.nominalDiameter, screw.pitch, screw.length, nut.length,
                                              nut.radialClearance, Int32(screw.starts), screw.hand == .left ? 1 : 0,
                                              screw.family == .acme ? 1 : 0, seed, WorkerCancellation.nativeCheck,
                                              cancellation, output)
        }
    }

    private func runHardware(id: CADID, screw: LeadScrewParameters? = nil, nut: MatchingNutParameters? = nil,
                             shaft: Solid? = nil, _ build: @escaping @Sendable (
        UnsafePointer<CChar>, UnsafeRawPointer, UnsafeMutablePointer<OpaquePointer?>
    ) -> MCGStatus) async throws -> Solid {
        try await runCancellable { cancellation in
            if let screw, let hit = self.leadParts.withLock({ parts in
                parts.first { $0.id == id && $0.screw == screw && $0.nut == nut && $0.shaft === shaft }
            }) { return hit.solid }
            let solid = try id.description.withCString { seed in
                try withUnsafePointer(to: cancellation) { context in
                    try self.makeSolid { build(seed, context, $0) }
                }
            }
            try cancellation()
            if let screw {
                self.leadParts.withLock { parts in
                    if parts.count == 4 { parts.removeFirst() }
                    parts.append(LeadPart(id: id, screw: screw, nut: nut, shaft: shaft, solid: solid))
                }
            }
            return solid
        }
    }

    /// Checks consecutive body versions in the same pose against the authored thread envelope.
    public func threadRegionUnchanged(stock: Solid, previous: Solid, current: Solid, wall: String, start: String,
                                      parameters: ThreadParameters, rotation: simd_quatd, translation: SIMD3<Double>) async throws -> Bool {
        let placement = MCGQuaternion(rotation)
        return try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            var unchanged: Int32 = 0
            try Self.check(mcg_thread_region_unchanged_with_options(stock.pointer, previous.pointer, current.pointer,
                                                                    wallKey, rimKey, Self.threadOptions(parameters),
                                                                    placement, MCGPoint(translation), &unchanged))
            return unchanged != 0
        }
    }

    /// Checks solids already in the same pose against the authored thread at its current start and scale.
    /// For a union, addedBodies may supply every exact operand other than previous.
    public func threadRegionUnchanged(stock: Solid, previous: Solid, current: Solid, wall: String, start: String,
                                      parameters: ThreadParameters, startCenter: SIMD3<Double>, inward: SIMD3<Double>,
                                      lengthScale: Double = 1, addedBodies: [Solid] = []) async throws -> Bool {
        try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            try Self.withSolidPointers(addedBodies) { buffer in
                var unchanged: Int32 = 0
                try Self.check(mcg_thread_region_unchanged_at_pose_with_options(stock.pointer, previous.pointer, current.pointer,
                                                                                wallKey, rimKey, Self.threadOptions(parameters),
                                                                                MCGPoint(startCenter), MCGPoint(inward), lengthScale,
                                                                                buffer.baseAddress, buffer.count, &unchanged))
                return unchanged != 0
            }
        }
    }

    public enum ThreadIntersectionRelation: Sendable { case retained, discarded, intersects }

    /// Tests the full verification envelope against the exact result and all operands other than the incoming threaded body.
    public func threadIntersectionRelation(stock: Solid, current: Solid, wall: String, start: String,
                                           parameters: ThreadParameters, startCenter: SIMD3<Double>, inward: SIMD3<Double>,
                                           lengthScale: Double, otherOperands: [Solid]) async throws -> ThreadIntersectionRelation {
        try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            try Self.withSolidPointers(otherOperands) { buffer in
                var relation = MCG_THREAD_INTERSECTION_INTERSECTS
                try Self.check(mcg_thread_intersection_relation_with_options(stock.pointer, current.pointer, wallKey,
                                                                             rimKey, Self.threadOptions(parameters),
                                                                             MCGPoint(startCenter), MCGPoint(inward), lengthScale,
                                                                             buffer.baseAddress, buffer.count, &relation))
                switch relation {
                case MCG_THREAD_INTERSECTION_RETAINED: return .retained
                case MCG_THREAD_INTERSECTION_DISCARDED: return .discarded
                default: return .intersects
                }
            }
        }
    }

    public enum ThreadSplitRelation: Sendable { case retained, discarded, intersects }

    /// Classifies the thread verification envelope relative to the retained side of a resolved split plane.
    public func threadSplitRelation(stock: Solid, wall: String, start: String, parameters: ThreadParameters,
                                    startCenter: SIMD3<Double>, inward: SIMD3<Double>, lengthScale: Double,
                                    planeOrigin: SIMD3<Double>, retainedNormal: SIMD3<Double>) async throws -> ThreadSplitRelation {
        try await runWithTwoCStrings(wall, start) { wallKey, rimKey in
            var relation = MCG_THREAD_SPLIT_INTERSECTS
            try Self.check(mcg_thread_split_relation_with_options(stock.pointer, wallKey, rimKey, Self.threadOptions(parameters),
                                                                  MCGPoint(startCenter), MCGPoint(inward), lengthScale,
                                                                  MCGPoint(planeOrigin), MCGPoint(retainedNormal), &relation))
            switch relation {
            case MCG_THREAD_SPLIT_RETAINED: return .retained
            case MCG_THREAD_SPLIT_DISCARDED: return .discarded
            default: return .intersects
            }
        }
    }

    func localFace(_ solid: Solid, key: String, parameters: LocalFaceParameters,
                   additional: [String] = [], reference source: Solid? = nil, id: CADID) async throws -> Solid {
        if (parameters.operation == .fullRound || parameters.operation == .faceBlend || parameters.operation == .curvatureBlend || parameters.operation == .ribs) && additional.count != 1 {
            throw GeometryFailure(.invalidInput, "Select a pair of adjacent faces.")
        }
        return try await runWithTwoCStrings(key, id.description) { reference, seed in
            try self.makeSolid {
                if let relief = parameters.relief {
                    let layout = relief.layout ?? .init(), pattern = layout.pattern ?? .init()
                    let lengths = relief.loops.map { UInt32($0.count) }
                    let points = relief.positioned.joined().map { MCGPoint2(x: $0.x, y: $0.y) }
                    var mask = [UInt64](repeating: 0, count: 2)
                    for cell in pattern.omitted where (1...120).contains(cell) { mask[(cell - 1) / 64] |= 1 << ((cell - 1) % 64) }
                    let options = MCGWrapLayout(zeroReference: layout.zeroReference.axis,
                                                reverseAxis: layout.reverseAxis ? 1 : 0, normalDepth: layout.normalDepth ? 1 : 0,
                                                copies: Int32(layout.copies), rows: Int32(pattern.rows), stagger: pattern.stagger ? 1 : 0,
                                                rowStep: pattern.rowStep, rowPhase: pattern.rowPhase, rowRotation: pattern.rowRotation,
                                                pitchDegrees: layout.pitchDegrees, omitted: (mask[0], mask[1]),
                                                majorEvery: relief.detail?.kind == .scale ? Int32(relief.detail?.majorEvery ?? 5) : 0,
                                                minorRatio: relief.detail?.minorRatio ?? 0.55)
                    return mcg_wrap(solid.pointer, reference, points, points.count, lengths, lengths.count,
                                    relief.angle, relief.offset, relief.rotation, relief.depth, options, seed, $0)
                }
                if let ribs = parameters.ribs {
                    let output = $0
                    return additional[0].withCString {
                        mcg_corner_ribs(solid.pointer, reference, $0, ribs.reach, ribs.rise,
                                        ribs.thickness, UInt32(ribs.count), seed, output)
                    }
                }
                if parameters.operation == .curvatureBlend, let setback = parameters.distance {
                    let output = $0
                    return additional[0].withCString { mcg_curvature_blend(solid.pointer, reference, $0, setback,
                        parameters.secondSetback ?? setback, parameters.endScale ?? 1, seed, output) }
                }
                if parameters.operation == .faceBlend, let radius = parameters.distance {
                    let output = $0
                    return additional[0].withCString { mcg_face_blend(solid.pointer, reference, $0, radius, output) }
                }
                if parameters.operation == .fullRound {
                    let output = $0
                    return additional[0].withCString { mcg_full_round(solid.pointer, reference, $0, seed, output) }
                }
                if let diameter = parameters.diameter { return mcg_size_cylinder(solid.pointer, reference, diameter, seed, $0) }
                if let tilt = parameters.tilt { return mcg_tilt_face(solid.pointer, reference, tilt.angle, tilt.heading, tilt.pivotOffset, seed, $0) }
                if parameters.operation == .remove || parameters.bore != nil {
                    let output = $0
                    return Self.withCStringBuffer([key] + additional) { buffer in
                        if let bore = parameters.bore {
                            return mcg_bore_layout(solid.pointer, buffer.baseAddress, buffer.count,
                                                   MCGPoint(bore.offset), UInt32(bore.copies), MCGPoint(bore.pitch),
                                                   MCGPoint(bore.pivot), bore.sweep, seed, output)
                        }
                        return mcg_remove_faces(solid.pointer, buffer.baseAddress, buffer.count, output)
                    }
                }
                if let source, let plane = additional.first {
                    let output = $0
                    return plane.withCString { mcg_replace_face(solid.pointer, reference, source.pointer, $0, parameters.distance ?? 0, seed, output) }
                }
                return mcg_local_face(solid.pointer, reference, parameters.distance ?? 0, parameters.operation == .heal ? 1 : 0, seed, $0)
            }
        }
    }

    func draft(_ solid: Solid, neutral: String, walls: [String], angle: Double, partingDepth: Double? = nil, id: CADID) async throws -> Solid {
        try await runWithTwoCStrings(neutral, id.description) { key, seed in
            try Self.withCStringBuffer(walls) { buffer in
                try self.makeSolid {
                    if let partingDepth {
                        return mcg_parting_draft(solid.pointer, key, buffer.baseAddress, buffer.count, angle, partingDepth, seed, $0)
                    }
                    return mcg_draft_faces(solid.pointer, key, buffer.baseAddress, buffer.count, angle, seed, $0)
                }
            }
        }
    }

    /// Recover a straight-sided half section, then independently rebuild
    /// it with the same sweep used by the native Revolve feature.
    public struct Turning: Sendable {
        public let frame: SketchFrame
        public let points: [Point2]
        public let volume: Double
    }

    public func recognizeTurning(_ solid: Solid) async throws -> Turning {
        let (frame, points): (SketchFrame, [Point2]) = try await runCancellable { cancellation in
            var native = MCGFrame(), points = Array(repeating: MCGPoint2(), count: 64), n = 0
            try points.withUnsafeMutableBufferPointer {
                try Self.check(mcg_turning_section(solid.pointer, &native, $0.baseAddress, $0.count, &n))
            }
            try cancellation()
            let frame = SketchFrame(origin: native.origin.vector, xDirection: native.x.vector, yDirection: native.y.vector)
            func clean(_ v: Double) -> Double { (v * 1e9).rounded() / 1e9 }
            return (frame, points.prefix(n).map { Point2(clean($0.x), clean($0.y)) })
        }
        var draft = SketchDraft()
        for i in points.indices {
            draft.entities.append(SketchEntity(.line(points[i], points[(i + 1) % points.count])))
        }
        let pieces = try await revolve(draft, frame: frame, axis: (.zero, Point2(1, 0)),
                                       angle: 2 * .pi, mode: .newBody, outputs: [])
        guard pieces.count == 1, let turned = pieces.first?.solid else {
            throw SketchError.invalid("The recovered profile does not revolve into a single solid.")
        }
        let a = try await materialDifference(solid, minus: turned, includeMesh: false)
        let b = try await materialDifference(turned, minus: solid, includeMesh: false)
        let original = try await properties(of: solid), recovered = try await properties(of: turned)
        guard a.properties == nil, b.properties == nil,
              abs(original.volume - recovered.volume) <= max(1e-6, original.volume * 1e-8) else {
            throw SketchError.invalid("The reconstructed turning differs from the supplied solid.")
        }
        return Turning(frame: frame, points: points, volume: original.volume)
    }

    /// One directed difference in assembled coordinates. A failed or oversized
    /// display mesh must not invalidate a verified volume measurement.
    public func materialDifference(_ source: Solid, minus other: Solid, includeMesh: Bool) async throws -> MaterialDifference {
        try await runCancellable { cancellation in
            var properties = MCGProperties(), region: OpaquePointer?
            defer { if let region { mcg_release_shape(region) } }
            try Self.check(mcg_material_difference(source.pointer, other.pointer, &properties, &region))
            try cancellation()
            guard let region else { return MaterialDifference(regions: [], properties: nil, mesh: nil) }
            let pieces: [MaterialDifference.Bounds]
            if (2...64).contains(properties.solidCount) {
                var corners = Array(repeating: MCGPoint(), count: 2 * properties.solidCount)
                try corners.withUnsafeMutableBufferPointer {
                    try Self.check(mcg_material_region_bounds(region, $0.baseAddress, $0.count))
                }
                pieces = stride(from: 0, to: corners.count, by: 2).map {
                    .init(minimum: corners[$0].vector, maximum: corners[$0 + 1].vector)
                }
            } else {
                pieces = [.init(minimum: properties.minimum.vector, maximum: properties.maximum.vector)]
            }
            try cancellation()
            let mesh = includeMesh ? try? self.buildDisplayMesh(region, linear: 0.04, angular: 0.15,
                includesReferences: false, buildPickIndex: false,
                limit: .init(maximumTriangleCount: 500_000, cancellation: cancellation)) : nil
            try cancellation()
            return MaterialDifference(regions: pieces, properties: SolidProperties(properties), mesh: mesh)
        }
    }

    public func clearance(between first: Solid, and second: Solid, includeOverlapMesh: Bool = true) async throws -> BodyClearance {
        @Sendable func cachedResult() -> BodyClearance? {
            self.clearanceCache.withLock { entries in
                guard let index = entries.lastIndex(where: { $0.matches(first, second) }),
                      !includeOverlapMesh || entries[index].overlapVolume == 0 else { return nil }
                let hit = entries.remove(at: index)
                entries.append(hit)
                return hit.result(startingAt: first)
            }
        }
        try Task.checkCancellation()
        if let hit = cachedResult() {
            try Task.checkCancellation()
            return hit
        }
        return try await runCancellable { cancellation in
            try cancellation()
            // An earlier queued call may have populated the cache while we waited.
            if let hit = cachedResult() { return hit }
            var result = MCGClearance(), handle: OpaquePointer?
            defer { if let handle { mcg_release_shape(handle) } }
            try Self.check(mcg_clearance(first.pointer, second.pointer, &result, &handle))
            try cancellation()
            let overlapMesh = includeOverlapMesh ? handle.flatMap {
                try? self.tessellate($0, linear: 0.1, angular: 0.25, includesReferences: false, buildPickIndex: false)
            } : nil
            try cancellation()
            let measurement = CachedClearance(first: first, second: second, distance: result.distance,
                                              overlapVolume: result.overlapVolume, firstPoint: result.first.vector,
                                              secondPoint: result.second.vector)
            self.clearanceCache.withLock { entries in
                if let index = entries.lastIndex(where: { $0.matches(first, second) }) { entries.remove(at: index) }
                if entries.count == 64 { entries.removeFirst() }
                entries.append(measurement)
            }
            return measurement.result(startingAt: first, mesh: overlapMesh)
        }
    }

    /// nil for general solids, zero for a minimum at an endpoint, otherwise
    /// an interior pin, race or stop minimum as a fraction of the signed turn.
    func pinOrbitStation(_ moving: Solid, past fixed: Solid, about axis: AssemblyAxis, radians: Double) async throws -> Double? {
        try await runValue(-1.0, { mcg_pin_orbit_station(moving.pointer, fixed.pointer, MCGPoint(axis.origin), MCGPoint(axis.direction), radians, &$0) }, { $0 >= 0 ? $0 : nil })
    }

    func prismAxialGap(_ first: Solid, _ second: Solid, direction: SIMD3<Double>) async throws -> Double? {
        try await runValue(-Double.infinity, { mcg_prism_axial_gap(first.pointer, second.pointer, MCGPoint(direction), &$0) }, { $0.isFinite ? $0 : nil })
    }

    func hingeRadii(_ body: Solid, about axis: AssemblyAxis) async throws -> ClosedRange<Double>? {
        try await run {
            let key = Solid.AxisKey(axis)
            if let cached = body.cachedHingeRadii(about: key) { return cached }
            var inner = 0.0, outer = -1.0
            try Self.check(mcg_hinge_radii(body.pointer, MCGPoint(axis.origin), MCGPoint(axis.direction), &inner, &outer))
            let range = outer >= inner && outer.isFinite ? inner...outer : nil
            body.rememberHingeRadii(range, about: key)
            return range
        }
    }

    func hingeRadiiBatch(_ queries: [(solid: Solid, axis: AssemblyAxis)]) async throws -> [ClosedRange<Double>?] {
        if queries.isEmpty { return [] }
        return try await runCancellable { cancellation in
            var results = Array<ClosedRange<Double>?>(repeating: nil, count: queries.count)
            var resolved = Array(repeating: false, count: queries.count)
            let buckets = Self.groupBySolid(queries, solid: \.solid) { index, query in
                guard let cached = query.solid.cachedHingeRadii(about: Solid.AxisKey(query.axis)) else { return false }
                results[index] = cached; resolved[index] = true; return true
            }
            if !buckets.isEmpty {
                let map: [Int: (ok: Bool, range: ClosedRange<Double>?)] = Self.runParallelGroups(
                    buckets, maxLanes: 12, cancellation: cancellation
                ) { indices, record in
                    var local = [(axis: Solid.AxisKey, ok: Bool, range: ClosedRange<Double>?)]()
                    for index in indices where !cancellation.isCancelled {
                        let q = queries[index], key = Solid.AxisKey(q.axis)
                        if let prior = local.first(where: { $0.axis == key }) { record(index, (prior.ok, prior.range)); continue }
                        var inner = 0.0, outer = -1.0
                        let ok = mcg_hinge_radii(q.solid.pointer, MCGPoint(q.axis.origin), MCGPoint(q.axis.direction), &inner, &outer).code == MCG_OK
                        let range = ok && outer >= inner && outer.isFinite ? inner...outer : nil
                        local.append((key, ok, range)); record(index, (ok, range))
                    }
                }
                try cancellation()
                for index in queries.indices where !resolved[index] {
                    guard let entry = map[index] else { continue }
                    if entry.ok { queries[index].solid.rememberHingeRadii(entry.range, about: Solid.AxisKey(queries[index].axis)) }
                    results[index] = entry.range
                }
            }
            return results
        }
    }

    func isRotationInvariant(_ body: Solid, about axis: AssemblyAxis) async throws -> Bool {
        try await rotationInvarianceBatch([(solid: body, axis: axis)])[0]
    }

    func rotationInvarianceBatch(_ queries: [(solid: Solid, axis: AssemblyAxis)]) async throws -> [Bool] {
        if queries.isEmpty { return [] }
        return try await runCancellable { cancellation in
            var results = Array<Bool?>(repeating: nil, count: queries.count)
            let buckets = Self.groupBySolid(queries, solid: \.solid) { index, query in
                guard let cached = query.solid.cachedRotationInvariant(about: Solid.AxisKey(query.axis)) else { return false }
                results[index] = cached; return true
            }
            if !buckets.isEmpty {
                let map: [Int: Result<Bool, Error>] = Self.runParallelGroups(
                    buckets, maxLanes: 12, cancellation: cancellation
                ) { indices, record in
                    for index in indices where !cancellation.isCancelled {
                        let q = queries[index]
                        record(index, Result {
                            var invariant: Int32 = 0
                            try Self.check(mcg_rotation_invariant(q.solid.pointer, MCGPoint(q.axis.origin), MCGPoint(q.axis.direction), &invariant))
                            return invariant != 0
                        })
                    }
                }
                try cancellation()
                for index in queries.indices where results[index] == nil {
                    let value = try map[index]!.get()
                    queries[index].solid.rememberRotationInvariant(value, about: Solid.AxisKey(queries[index].axis))
                    results[index] = value
                }
            }
            return results.map { $0! }
        }
    }

    /// As for an orbit, zero means an already checked endpoint realizes the minimum.
    func pinSlideStation(_ moving: Solid, past fixed: Solid, travel: SIMD3<Double>) async throws -> Double? {
        try await runValue(-1.0, { mcg_pin_slide_station(moving.pointer, fixed.pointer, MCGPoint(travel), &$0) }, { $0 >= 0 ? $0 : nil })
    }

    func sliderEnvelope(of moving: Solid, travel: SIMD3<Double>) async throws -> Solid? {
        do { return try await runSolid { mcg_slider_envelope(moving.pointer, MCGPoint(travel), $0) } }
        catch let failure as GeometryFailure where failure.kind == .unsupportedTopology { return nil }
    }

    /// Ordered like the survey. A failed pair must remain visible and retryable.
    func overlapVolumes(_ pairs: [(Solid, Solid)]) async throws -> [Result<Double, GeometryFailure>] {
        if pairs.isEmpty { return [] }
        return try await runCancellable { cancellation in
            var results = Array<Result<Double, GeometryFailure>>(repeating: .success(0), count: pairs.count)
            var missing = [Int]()
            for (index, pair) in pairs.enumerated() {
                if let cached = pair.0.cachedOverlap(with: pair.1) {
                    results[index] = .success(cached)
                } else {
                    missing.append(index)
                }
            }
            let batchSize = 1024
            for start in stride(from: 0, to: missing.count, by: batchSize) {
                try cancellation()
                let indices = missing[start..<min(start + batchSize, missing.count)]
                let solids = indices.flatMap { [pairs[$0].0, pairs[$0].1] }
                var measured = Array(repeating: MCGOverlapResult(), count: indices.count)
                let status = try Self.withSolidPointers(solids) { pointers in
                    withUnsafePointer(to: cancellation) { context in
                        mcg_overlap_batch(pointers.baseAddress, indices.count, &measured, WorkerCancellation.nativeCheck, context)
                    }
                }
                try cancellation()
                try Self.check(status)
                for (index, value) in zip(indices, measured) {
                    guard value.status.code == MCG_OK else {
                        results[index] = .failure(GeometryFailure(value.status))
                        continue
                    }
                    let (a, b) = pairs[index]
                    if value.volume.isFinite && value.volume >= 0 {
                        a.rememberOverlap(value.volume, with: b)
                    }
                    results[index] = .success(value.volume)
                }
            }
            return results
        }
    }

    func hasOverlap(between first: Solid, and second: Solid) async throws -> Bool {
        try await runValue(Int32(0), { mcg_has_overlap(first.pointer, second.pointer, &$0) }, { $0 != 0 })
    }

    func overlapVolume(between first: Solid, and second: Solid) async throws -> Double {
        try await runValue(0.0, { mcg_overlap_volume(first.pointer, second.pointer, &$0) }, { $0 })
    }

    public func stlShellRelation(between first: Solid, and second: Solid) async throws -> (distance: Double, overlap: Double) {
        try await runCancellableContext { _, context in
            var distance = 0.0, volume = 0.0
            try Self.checkCancellable(mcg_stl_shell_relation(first.pointer, second.pointer, WorkerCancellation.nativeCheck, context, &distance, &volume))
            return (distance, volume)
        }
    }

    public func unionForSTL(_ solids: [Solid]) async throws -> Solid {
        try await runCancellableContext { _, context in
            try Self.withSolidPointers(solids) { bodies in
                try self.makeSolid { mcg_union_for_stl(bodies.baseAddress, bodies.count, WorkerCancellation.nativeCheck, context, $0) }
            }
        }
    }

    public enum Measurement: Sendable { case length, area, vertex }
    public enum DiameterSource: String, CaseIterable, Sendable { case edge = "Edge", face = "Face" }

    func stableReference(_ solid: Solid, key: String, isFace: Bool) async throws -> String? {
        try await runWithCString(key) { mcg_stable_subshape_key(solid.pointer, isFace ? MCG_FACE : MCG_EDGE, $0).map(String.init(cString:)) }
    }

    func faceLineageReference(_ solid: Solid, key: String) async throws -> String? {
        try await runWithCString(key) { mcg_face_lineage_key(solid.pointer, $0).map(String.init(cString:)) }
    }

    /// Follows unique retained or modified faces across consecutive versions of one body.
    public func survivingFaceKeys(_ keys: Set<String>, through nextVersions: [Solid]) async throws -> Set<String> {
        try await survivingFaceKeys(keys, throughBodyHistory: nextVersions.map { FaceTransition(solid: $0) })
    }

    /// Resolve an unambiguous predecessor, including retained and rigidly moved faces.
    public func predecessor(of reference: String, on solid: Solid, among keys: [String]) async throws -> String? {
        try await runCancellable { checkCancelled in
            var match: String?
            for key in keys {
                try checkCancelled()
                try key.withCString { prior in
                    var result: UnsafePointer<CChar>?
                    try Self.check(mcg_follow_face(solid.pointer, prior, &result))
                    if let result, String(cString: result) == reference {
                        guard match == nil else { throw SketchError.invalid("The selected face has multiple sources.") }
                        match = key
                    }
                }
            }
            return match
        }
    }

    public struct FaceTransition: Sendable {
        let solid: Solid, copies: [JoinedBodyCopy], featureID: CADID?, isPattern: Bool
        public init(solid: Solid, copies: [JoinedBodyCopy] = [], featureID: CADID? = nil, isPattern: Bool = false) {
            self.solid = solid; self.copies = copies; self.featureID = featureID; self.isPattern = isPattern
        }
    }

    /// Follows faces in order and adds the uniquely identifiable contribution of each joined copy.
    public func survivingFaceKeys(_ keys: Set<String>, throughBodyHistory steps: [FaceTransition]) async throws -> Set<String> {
        guard !keys.isEmpty, !steps.isEmpty else { return keys }
        return try await runCancellable { checkCancelled in
            var current = keys
            for step in steps {
                var following: Set<String> = []
                let seed = step.featureID?.description
                for key in current {
                    try checkCancelled()
                    try key.withCString { prior in
                        var result: UnsafePointer<CChar>?
                        try Self.check(mcg_follow_face(step.solid.pointer, prior, &result))
                        if let result { following.insert(String(cString: result)) }
                        guard let seed else { return }
                        try seed.withCString { feature in
                            for copy in step.copies {
                                try checkCancelled()
                                if step.isPattern {
                                    try copy.key.withCString { position in
                                        try Self.check(mcg_follow_joined_copy_face(step.solid.pointer, copy.solid.pointer,
                                                                                   prior, feature, position, &result))
                                    }
                                } else {
                                    try Self.check(mcg_follow_joined_copy_face(step.solid.pointer, copy.solid.pointer,
                                                                               prior, feature, nil, &result))
                                }
                                if let result { following.insert(String(cString: result)) }
                            }
                        }
                    }
                }
                current = following
                if current.isEmpty { break }
            }
            return current
        }
    }

    public struct HoleFaceTransition: Sendable {
        public enum Operation: Sendable {
            case trim, intersection, union, move(rotation: simd_quatd, translation: SIMD3<Double>), join
            case scale(factor: Double, pivot: SIMD3<Double>)
            case reflect(origin: SIMD3<Double>, normal: SIMD3<Double>)
            case split(origin: SIMD3<Double>, inward: SIMD3<Double>)
        }

        public let solid: Solid, operation: Operation
        public init(solid: Solid, operation: Operation) { self.solid = solid; self.operation = operation }

        fileprivate var native: MCGHoleFaceStep {
            var step = MCGHoleFaceStep()
            step.solid = solid.pointer
            switch operation {
            case .trim: step.kind = MCG_HOLE_FACE_TRIM
            case .intersection: step.kind = MCG_HOLE_FACE_INTERSECTION
            case .union: step.kind = MCG_HOLE_FACE_UNION
            case .join: step.kind = MCG_HOLE_FACE_JOIN
            case .move(let rotation, let translation):
                step.kind = MCG_HOLE_FACE_MOVE; step.rotation = MCGQuaternion(rotation); step.translation = MCGPoint(translation)
            case .scale(let factor, let pivot):
                step.kind = MCG_HOLE_FACE_SCALE; step.scale = factor; step.pivot = MCGPoint(pivot)
            case .reflect(let origin, let normal):
                step.kind = MCG_HOLE_FACE_REFLECT; step.mirror = MCGPlane(origin, normal)
            case .split(let origin, let inward):
                step.kind = MCG_HOLE_FACE_SPLIT; step.split = MCGPlane(origin, inward)
            }
            return step
        }
    }

    private static func withHoleGuardInputs<T>(
        centers: [SIMD3<Double>], hole: HoleParameters,
        endPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>)?,
        transitions: [HoleFaceTransition],
        _ call: (UnsafeBufferPointer<MCGPoint>, MCGHoleTool, UnsafePointer<MCGPlane>?, UnsafeBufferPointer<MCGHoleFaceStep>) throws -> T
    ) throws -> T {
        try withExtendedLifetime(transitions) {
            let mouths = centers.map(MCGPoint.init), steps = transitions.map(\.native)
            let depth = if case .blind(let value) = hole.depth { value } else { 0.0 }
            let tool = holeToolDefinition(hole, length: depth)
            let plane = endPlane.map { MCGPlane($0.origin, $0.normal) }
            return try mouths.withUnsafeBufferPointer { positions in
                try steps.withUnsafeBufferPointer { stepBuffer in
                    if let plane { return try withUnsafePointer(to: plane) { try call(positions, tool, $0, stepBuffer) } }
                    return try call(positions, tool, nil, stepBuffer)
                }
            }
        }
    }

    /// Proves cavity faces and occupancy through consecutive modeling changes to the drilled body.
    public func holeFacesRemainUnchanged(stock: Solid, drilled: Solid,
                                         centers: [SIMD3<Double>], outward: SIMD3<Double>, hole: HoleParameters,
                                         endPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>)? = nil,
                                         transitions: [HoleFaceTransition],
                                         verifySelectedPositionsOnly: Bool = false) async throws -> Bool {
        try await run {
            try Self.withHoleGuardInputs(centers: centers, hole: hole, endPlane: endPlane, transitions: transitions) { positions, tool, end, steps in
                let verify = verifySelectedPositionsOnly ? mcg_hole_selected_faces_unchanged : mcg_hole_faces_unchanged
                var unchanged: Int32 = 0
                try Self.check(verify(stock.pointer, drilled.pointer, positions.baseAddress, positions.count,
                                      MCGPoint(outward), tool, hole.drillPointDepth ?? 0, end, steps.baseAddress, steps.count, &unchanged))
                return unchanged != 0
            }
        }
    }

    /// Proves that each authored position removed a complete nominal shaft and it remains open in the live solid.
    public func authoredHoleShaftsProven(stock: Solid, drilled: Solid, current: Solid, centers: [SIMD3<Double>],
                                        outward: SIMD3<Double>, diameter: Double, seatDepth: Double, shaftLength: Double?,
                                        currentCenters: [SIMD3<Double>]? = nil,
                                        currentOutward: SIMD3<Double>? = nil) async throws -> [Bool] {
        guard !centers.isEmpty else { return [] }
        let placed = currentCenters ?? centers, placedNormal = currentOutward ?? outward
        guard centers.count == placed.count, shaftLength.map({ $0 > 0 }) ?? true else {
            throw GeometryFailure(.invalidInput, "The authored Hole positions and shaft length are invalid.")
        }
        return try await run {
            let nativeCenters = centers.map(MCGPoint.init), nativePlaced = placed.map(MCGPoint.init)
            var proven = [UInt8](repeating: 0, count: centers.count)
            try nativeCenters.withUnsafeBufferPointer { authored in
                try nativePlaced.withUnsafeBufferPointer { currentFrame in
                    try proven.withUnsafeMutableBufferPointer { flags in
                        try Self.check(mcg_authored_hole_shafts_proven(stock.pointer, drilled.pointer, current.pointer,
                                                                     authored.baseAddress, MCGPoint(outward),
                                                                     currentFrame.baseAddress, MCGPoint(placedNormal),
                                                                     authored.count, diameter, seatDepth,
                                                                     shaftLength ?? 0, flags.baseAddress))
                    }
                }
            }
            return proven.map { $0 != 0 }
        }
    }

    /// Returns zero-based positions whose guards lie entirely outside a split or intersection result.
    public func holePositionsDiscardedByClipping(stock: Solid, centers: [SIMD3<Double>], outward: SIMD3<Double>,
                                                  hole: HoleParameters,
                                                  endPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>)? = nil,
                                                  transitions: [HoleFaceTransition]) async throws -> Set<Int> {
        guard !centers.isEmpty else { return [] }
        return try await run {
            try Self.withHoleGuardInputs(centers: centers, hole: hole, endPlane: endPlane, transitions: transitions) { positions, tool, end, steps in
                var discarded = [UInt8](repeating: 0, count: positions.count)
                try discarded.withUnsafeMutableBufferPointer { flags in
                    try Self.check(mcg_hole_positions_discarded_by_clipping(stock.pointer, positions.baseAddress, positions.count,
                                                                            MCGPoint(outward), tool, hole.drillPointDepth ?? 0,
                                                                            end, steps.baseAddress, steps.count, flags.baseAddress))
                }
                return Set(discarded.indices.filter { discarded[$0] != 0 })
            }
        }
    }

    /// Returns the measure and centroid for an edge or face, or the position of a vertex.
    /// An optional mesh ordinal refers to a subshape of this exact Solid handle.
    public func measure(_ solid: Solid, key: String, kind: Measurement, meshOrdinal: UInt32? = nil) async throws -> (Double, SIMD3<Double>) {
        let type: MCGSubshape = switch kind { case .length: MCG_EDGE; case .area: MCG_FACE; case .vertex: MCG_VERTEX }
        return try await runWithCString(key) { name in
            var value = 0.0, point = MCGPoint()
            try Self.check(mcg_measure(solid.pointer, type, name, meshOrdinal ?? 0, &value, &point))
            return (value, point.vector)
        }
    }

    /// Returns the shortest distance between two trimmed faces and its world points in selection order.
    /// Distinct coincident body occurrences can reference the same geometric face.
    public func faceDistance(_ first: Solid, key firstKey: String, meshOrdinal firstOrdinal: UInt32? = nil,
                             to second: Solid, targetKey secondKey: String, targetMeshOrdinal secondOrdinal: UInt32? = nil,
                             distinctOccurrences: Bool = false) async throws
        -> (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>) {
        try await trimmedDistance(of: .faces(distinctOccurrences: distinctOccurrences), first, key: firstKey, meshOrdinal: firstOrdinal,
                                  to: second, targetKey: secondKey, targetMeshOrdinal: secondOrdinal)
    }

    /// Returns the shortest distance between two finite edge trims and its world points in selection order.
    /// Distinct coincident body occurrences can reference the same geometric edge.
    public func edgeDistance(_ first: Solid, key firstKey: String, meshOrdinal firstOrdinal: UInt32? = nil,
                             to second: Solid, targetKey secondKey: String, targetMeshOrdinal secondOrdinal: UInt32? = nil,
                             distinctOccurrences: Bool = false) async throws
        -> (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>) {
        try await trimmedDistance(of: .edges(distinctOccurrences: distinctOccurrences), first, key: firstKey, meshOrdinal: firstOrdinal,
                                  to: second, targetKey: secondKey, targetMeshOrdinal: secondOrdinal)
    }

    /// Returns the shortest distance between an edge trim and a face trim, with world points on the edge and face respectively.
    public func edgeFaceDistance(_ edgeBody: Solid, edgeKey: String, edgeMeshOrdinal: UInt32? = nil,
                                 to faceBody: Solid, faceKey: String, faceMeshOrdinal: UInt32? = nil) async throws
        -> (distance: Double, edgePoint: SIMD3<Double>, facePoint: SIMD3<Double>) {
        let result = try await trimmedDistance(of: .edgeToFace, edgeBody, key: edgeKey, meshOrdinal: edgeMeshOrdinal,
                                               to: faceBody, targetKey: faceKey, targetMeshOrdinal: faceMeshOrdinal)
        return (result.distance, result.firstPoint, result.secondPoint)
    }

    /// Measures the minimum distance from an exact vertex to the trimmed face, returning world points in that order.
    public func vertexFaceDistance(_ vertexBody: Solid, vertexKey: String, vertexMeshOrdinal: UInt32? = nil,
                                   to faceBody: Solid, faceKey: String, faceMeshOrdinal: UInt32? = nil) async throws
        -> (distance: Double, vertexPoint: SIMD3<Double>, facePoint: SIMD3<Double>) {
        let result = try await trimmedDistance(of: .vertexToFace, vertexBody, key: vertexKey, meshOrdinal: vertexMeshOrdinal,
                                               to: faceBody, targetKey: faceKey, targetMeshOrdinal: faceMeshOrdinal)
        return (result.distance, result.firstPoint, result.secondPoint)
    }

    /// Measures the minimum distance from an exact vertex to a finite edge, returning world points in that order.
    public func vertexEdgeDistance(_ vertexBody: Solid, vertexKey: String, vertexMeshOrdinal: UInt32? = nil,
                                   to edgeBody: Solid, edgeKey: String, edgeMeshOrdinal: UInt32? = nil) async throws
        -> (distance: Double, vertexPoint: SIMD3<Double>, edgePoint: SIMD3<Double>) {
        let result = try await trimmedDistance(of: .vertexToEdge, vertexBody, key: vertexKey, meshOrdinal: vertexMeshOrdinal,
                                               to: edgeBody, targetKey: edgeKey, targetMeshOrdinal: edgeMeshOrdinal)
        return (result.distance, result.firstPoint, result.secondPoint)
    }

    private enum TrimmedDistanceKind: Sendable {
        case faces(distinctOccurrences: Bool), edges(distinctOccurrences: Bool), edgeToFace, vertexToFace, vertexToEdge
    }

    private func trimmedDistance(of kind: TrimmedDistanceKind, _ first: Solid, key firstKey: String, meshOrdinal firstOrdinal: UInt32?,
                                 to second: Solid, targetKey secondKey: String, targetMeshOrdinal secondOrdinal: UInt32?) async throws
        -> (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>) {
        try await runWithTwoCStrings(firstKey, secondKey) { firstName, secondName in
            var result = MCGFaceDistance()
            let o1 = firstOrdinal ?? 0, o2 = secondOrdinal ?? 0
            let report = switch kind {
            case .edges(let d): mcg_edge_distance(first.pointer, firstName, o1, second.pointer, secondName, o2, d ? 1 : 0, &result)
            case .faces(let d): mcg_face_distance(first.pointer, firstName, o1, second.pointer, secondName, o2, d ? 1 : 0, &result)
            case .edgeToFace: mcg_edge_face_distance(first.pointer, firstName, o1, second.pointer, secondName, o2, &result)
            case .vertexToFace: mcg_vertex_face_distance(first.pointer, firstName, o1, second.pointer, secondName, o2, &result)
            case .vertexToEdge: mcg_vertex_edge_distance(first.pointer, firstName, o1, second.pointer, secondName, o2, &result)
            }
            try Self.check(report)
            return (result.distance, result.first.vector, result.second.vector)
        }
    }

    /// Closest approach of a finite segment to a body. The first witness is on the segment.
    public func segmentClearance(of solid: Solid, from start: SIMD3<Double>, to end: SIMD3<Double>) async throws
        -> (distance: Double, axis: SIMD3<Double>, wall: SIMD3<Double>) {
        try await runValue(MCGFaceDistance(), { mcg_segment_clearance(solid.pointer, MCGPoint(start), MCGPoint(end), &$0) },
                           { ($0.distance, $0.first.vector, $0.second.vector) })
    }

    /// Material distances in millimetres from the first point along a finite segment.
    public func lineSpans(of solid: Solid, from start: SIMD3<Double>, to end: SIMD3<Double>) async throws -> [ClosedRange<Double>] {
        try await run {
            var buffer = [MCGLineSpan](repeating: .init(), count: 256), count = 0
            try Self.check(mcg_line_spans(solid.pointer, MCGPoint(start), MCGPoint(end), &buffer, buffer.count, &count))
            return buffer.prefix(count).map { $0.entry...$0.exit }
        }
    }

    public struct WallGrid: Sendable {
        public struct Cell: Sendable {
            public let point: SIMD3<Double>
            public let exit: SIMD3<Double>?
            public let thickness: Double?
            public let outside: Bool
        }
        public let columns, rows: Int
        public let width, height: Double
        public let cylindrical: Bool
        /// Row-major, bottom to top as seen from outside the face.
        public let cells: [Cell]
    }

    public func wallGrid(of solid: Solid, faceKey: String, meshOrdinal: UInt32? = nil, resolution: Int) async throws -> WallGrid {
        guard (8...96).contains(resolution) else { throw SketchError.invalid("Choose a wall map resolution from 8 to 96.") }
        return try await runCancellableContext { _, context in
            var grid = MCGWallGrid()
            let size = resolution * resolution
            var cells = Array(repeating: MCGFaceDistance(), count: size)
            try faceKey.withCString { key in
                try Self.checkCancellable(mcg_wall_grid(solid.pointer, key, meshOrdinal ?? 0, UInt32(resolution),
                                                        WorkerCancellation.nativeCheck, context, &grid, &cells, size))
            }
            return WallGrid(columns: Int(grid.columns), rows: Int(grid.rows), width: grid.width, height: grid.height,
                            cylindrical: grid.cylindrical != 0, cells: cells.prefix(Int(grid.columns * grid.rows)).map {
                WallGrid.Cell(point: $0.first.vector, exit: $0.distance > 0 ? $0.second.vector : nil,
                              thickness: $0.distance > 0 ? $0.distance : nil, outside: $0.distance < 0)
            })
        }
    }

    /// Measures the contiguous thickness of the solid along the inward face normal at a world-space pick.
    /// The result starts on the exact face and ends at the first exit from that solid.
    public func wallThickness(of solid: Solid, faceKey: String, meshOrdinal: UInt32? = nil, at pick: SIMD3<Double>) async throws
        -> (distance: Double, firstPoint: SIMD3<Double>, secondPoint: SIMD3<Double>) {
        try await runCStringValue(faceKey, MCGFaceDistance(), { mcg_wall_thickness(solid.pointer, $0, meshOrdinal ?? 0, MCGPoint(pick), &$1) },
                                  { ($0.distance, $0.first.vector, $0.second.vector) })
    }

    /// Returns the analytic diameter of a circular edge or cylindrical face in millimeters.
    /// Read analytic geometry in authored coordinates. A candidate is a local
    /// editing aid, never a reconstruction of the supplier's design intent.
    public struct RecognizedFace: Sendable, Identifiable {
        public enum Kind: String, CaseIterable, Sendable { case bore, boss, round, taper, floor }
        public let id: UInt32
        public let kind: Kind
        public let center, axis: SIMD3<Double>
        public let radius, depth, angle: Double
        public let reference: String?
        public let family: Int
    }

    public func recognizeFeatures(in scene: SolidScene) async throws -> [RecognizedFace] {
        try await run {
            let capacity = 32000
            var raw = [MCGRecognizedFace](repeating: MCGRecognizedFace(), count: capacity)
            var count = 0
            try Self.check(mcg_recognize_features(scene.solid.pointer, &raw, capacity, &count))
            struct Key: Hashable {
                let kind: Int
                let radius, depth, angle: Double
                let direction: SIMD3<Double>
            }
            var groups: [Key: Int] = [:]
            let kinds = RecognizedFace.Kind.allCases
            return try raw.prefix(count).map { value -> RecognizedFace in
                try Task.checkCancellation()
                let code = Int(value.kind)
                guard (1...kinds.count).contains(code) else { throw SketchError.invalid("Unexpected feature type.") }
                let axis = value.axis.vector
                func quantize(_ v: Double) -> Double { (v * 1e6).rounded() }
                let key = Key(kind: code, radius: quantize(value.radius), depth: quantize(value.depth),
                              angle: quantize(value.angle), direction: .init(quantize(axis.x),quantize(axis.y),quantize(axis.z)))
                let family = groups[key] ?? (groups.count + 1)
                groups[key] = family
                return .init(id: value.ordinal, kind: kinds[code-1], center: value.center.vector, axis: axis,
                             radius: value.radius, depth: value.depth, angle: value.angle,
                             reference: scene.mesh.faceReferences[value.ordinal], family: family)
            }
        }
    }

    public func diameter(of solid: Solid, key: String, source: DiameterSource, meshOrdinal: UInt32? = nil) async throws -> Double {
        try await runCStringValue(key, 0.0, { mcg_measure_diameter(solid.pointer, source == .edge ? MCG_EDGE : MCG_FACE, $0, meshOrdinal ?? 0, &$1) }, { $0 })
    }

    /// Returns the center of the edge's supporting circle in world coordinates, including trimmed arcs.
    public func circularEdgeCenter(_ solid: Solid, key: String, meshOrdinal: UInt32? = nil) async throws -> SIMD3<Double> {
        try await runCStringValue(key, MCGPoint(), { mcg_edge_circle_center(solid.pointer, $0, meshOrdinal ?? 0, &$1) }, \.vector)
    }

    /// Reads the center and normal of an exact supporting circle in world coordinates.
    public func circularEdgePlane(_ solid: Solid, key: String, meshOrdinal: UInt32? = nil) async throws
        -> PitchCircleMeasurement.Sample {
        try await runCStringValue(key, MCGPlane(), { mcg_edge_circle_plane(solid.pointer, $0, meshOrdinal ?? 0, &$1) },
                                  { PitchCircleMeasurement.Sample(center: $0.origin.vector, normal: $0.normal.vector) })
    }

    /// Uses the planar seat's outward normal so the fastener head sits on the exposed side.
    public func fastenerSeat(ofEdge key: String, on solid: Solid) async throws
        -> (centroid: SIMD3<Double>, normal: SIMD3<Double>) {
        try await runCStringValue(key, MCGPlane(), { mcg_fastener_seat(solid.pointer, $0, &$1) }, { ($0.origin.vector, $0.normal.vector) })
    }

    /// Returns one unit direction along an analytic straight edge in world coordinates.
    public func lineDirection(ofEdge key: String, on solid: Solid, meshOrdinal: UInt32? = nil) async throws -> SIMD3<Double> {
        try await runCStringValue(key, MCGPoint(), { mcg_edge_line_direction(solid.pointer, $0, meshOrdinal ?? 0, &$1) }, \.vector)
    }

    /// Returns the oriented analytic trim endpoints of a straight edge in world coordinates.
    public func lineEndpoints(ofEdge key: String, on solid: Solid, meshOrdinal: UInt32? = nil) async throws
        -> (start: SIMD3<Double>, end: SIMD3<Double>) {
        try await runWithCString(key) { name in
            var start = MCGPoint(), end = MCGPoint()
            try Self.check(mcg_edge_line_endpoints(solid.pointer, name, meshOrdinal ?? 0, &start, &end))
            return (start.vector, end.vector)
        }
    }

    public enum ProjectableEdge: Sendable {
        case line(start: SIMD3<Double>, end: SIMD3<Double>)
        case circle(center: SIMD3<Double>, normal: SIMD3<Double>, startDirection: SIMD3<Double>,
                    radius: Double, sweep: Double, closed: Bool)
        case spline(start: SIMD3<Double>, control1: SIMD3<Double>, control2: SIMD3<Double>, end: SIMD3<Double>)
    }

    /// Reads exact analytic trim geometry in world coordinates. A circular sweep follows the edge traversal.
    public func projectionGeometry(ofEdge key: String, on solid: Solid, meshOrdinal: UInt32? = nil) async throws -> ProjectableEdge {
        try await runWithCString(key) { name in
            var edge = MCGProjectedEdge()
            try Self.check(mcg_edge_projection_geometry(solid.pointer, name, meshOrdinal ?? 0, &edge))
            switch edge.kind {
            case MCG_LINE: return .line(start: edge.start.vector, end: edge.end.vector)
            case MCG_CIRCLE, MCG_ARC:
                return .circle(center: edge.center.vector, normal: edge.normal.vector, startDirection: edge.startDirection.vector,
                               radius: edge.radius, sweep: edge.sweep, closed: edge.kind == MCG_CIRCLE)
            case MCG_SPLINE:
                return .spline(start: edge.start.vector, control1: edge.control1.vector,
                               control2: edge.control2.vector, end: edge.end.vector)
            default: throw GeometryFailure(.kernel, "OCCT returned an unsupported curve for edge projection.")
            }
        }
    }

    /// Resolves a persistent straight edge as a directed axis in the profile sketch plane.
    public func revolveAxis(ofEdge key: String, on solid: Solid, in frame: SketchFrame) async throws
        -> (start: Point2, end: Point2) {
        guard key.isProvenanceKey else {
            throw GeometryFailure(.reference, "Choose a persistent straight edge for the revolve axis.", fields: .axis)
        }
        let edge: ProjectableEdge
        do { edge = try await projectionGeometry(ofEdge: key, on: solid) }
        catch let failure as GeometryFailure where [.reference, .missingInput, .unsupportedTopology, .invalidInput].contains(failure.kind) {
            throw GeometryFailure(.reference, "Replace the revolve axis with a persistent straight edge.", fields: .axis)
        }
        guard case .line(let start, let end) = edge else {
            throw GeometryFailure(.reference, "Choose a straight edge for the revolve axis.", fields: .axis)
        }
        return try RevolveParameters.referenceAxis(start: start, end: end, in: frame)
    }

    public func frame(of face: String, on solid: Solid, preserving previous: SketchFrame? = nil,
                      preserveNormal: Bool = true) async throws -> SketchFrame {
        let plane = try await facePlane(face, on: solid)
        return try SketchFrame.planar(origin: plane.origin.vector, normal: plane.normal.vector, preserving: previous,
                                      preserveNormal: preserveNormal)
    }

    /// Returns an exact planar surface and solid-oriented normal for inspection.
    public func plane(ofFace key: String, on solid: Solid, meshOrdinal: UInt32? = nil) async throws
        -> (origin: SIMD3<Double>, normal: SIMD3<Double>) {
        let plane = try await facePlane(key, on: solid, meshOrdinal: meshOrdinal)
        return (plane.origin.vector, plane.normal.vector)
    }

    /// Exact trimmed area centroid and outward normal of a persistent planar face.
    public func planarFaceCentroid(of key: String, on solid: Solid) async throws
        -> (centroid: SIMD3<Double>, normal: SIMD3<Double>) {
        try await runCStringValue(key, MCGPlane(), { mcg_planar_face_centroid(solid.pointer, $0, &$1) }, { ($0.origin.vector, $0.normal.vector) })
    }

    /// Verifies complete opposing sheet caps and their occupied volume along the expected extrusion axis.
    public func laserCapEvidence(_ solid: Solid, firstCap: String, secondCap: String, axis: SIMD3<Double>) async throws -> LaserCapEvidence? {
        try await runCancellableContext { _, context in
            try firstCap.withCString { first in
                try secondCap.withCString { second in
                    var proof = MCGLaserCapProof()
                    try Self.checkCancellable(mcg_laser_cap_evidence(solid.pointer, first, second, MCGPoint(axis),
                                                                     WorkerCancellation.nativeCheck, context, &proof))
                    guard proof.outcome == MCG_LASER_CAP_VERIFIED else { return nil }
                    return LaserCapEvidence(thickness: proof.thickness, occupiedArea: proof.occupiedArea)
                }
            }
        }
    }

    /// Returns the selectable straight boundary edges of a planar face in mesh order.
    public func hingeEdgeOrdinals(on face: String, of solid: Solid) async throws -> [UInt32] {
        try await runCStringOrdinals(face) { mcg_face_hinge_edges(solid.pointer, $0, $1, $2, $3) }
    }

    /// Returns the one-based mesh ordinals of a planar face's persistent boundary edges, including its inner wires.
    public func projectionBoundaryEdges(ofFace key: String, on solid: Solid) async throws -> [UInt32] {
        try await runCStringOrdinals(key) { mcg_projection_boundary_edges(solid.pointer, $0, $1, $2, $3) }
    }

    public enum FaceBoundaryScope: Hashable, Sendable { case outer, all }

    /// Returns the one-based mesh ordinals of the planar face's persistent edges in the chosen boundary scope.
    public func faceBoundaryEdges(ofFace key: String, on solid: Solid, scope: FaceBoundaryScope) async throws -> [UInt32] {
        try await runCStringOrdinals(key) { mcg_face_boundary_edges(solid.pointer, $0, scope == .outer ? 1 : 0, $1, $2, $3) }
    }

    public func faceHinge(face: String, edge: String, on solid: Solid) async throws -> SketchHinge {
        try await runWithTwoCStrings(face, edge) { faceName, edgeName in
            var start = MCGPoint(), end = MCGPoint(), normal = MCGPoint()
            try Self.check(mcg_face_hinge(solid.pointer, faceName, edgeName, &start, &end, &normal))
            return SketchHinge(start: start.vector, end: end.vector, normal: normal.vector)
        }
    }

    /// Places the sketch halfway between two parallel planar faces, measured along the first face's normal.
    public func midplane(first: String, on firstSolid: Solid, second: String, on secondSolid: Solid,
                         preserving previous: SketchFrame? = nil) async throws -> (frame: SketchFrame, spacing: Double) {
        let (firstPlane, secondPlane) = try await run {
            (try Self.facePlane(first, on: firstSolid), try Self.facePlane(second, on: secondSolid))
        }
        return try Self.midplane(between: (firstPlane.origin.vector, firstPlane.normal.vector),
                                 and: (secondPlane.origin.vector, secondPlane.normal.vector), preserving: previous)
    }

    static func midplane(between firstPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>),
                         and secondPlane: (origin: SIMD3<Double>, normal: SIMD3<Double>),
                         preserving previous: SketchFrame?) throws -> (frame: SketchFrame, spacing: Double) {
        let normal = firstPlane.normal
        guard simd_length(simd_cross(normal, secondPlane.normal)) <= sin(SketchSolver.angularTolerance) else {
            throw GeometryFailure(.reference, "Choose two parallel faces for the midplane.", fields: .support)
        }
        // Sample both planes on the same normal through the sketch origin. This
        // is independent of where OCCT locates either face's surface origin.
        let anchor = previous?.origin ?? .zero
        let firstPoint = anchor + simd_dot(firstPlane.origin - anchor, normal) * normal
        let separation = simd_dot(secondPlane.origin - firstPoint, secondPlane.normal) / simd_dot(normal, secondPlane.normal)
        guard abs(separation) > SketchSolver.linearTolerance else {
            throw GeometryFailure(.reference, "Choose faces on separate planes for the midplane.", fields: .support)
        }
        let middle = firstPoint + (separation / 2) * normal
        do { return (try SketchFrame.planar(origin: middle, normal: normal, preserving: previous), abs(separation)) }
        catch let failure as GeometryFailure { throw GeometryFailure(.reference, failure.message, fields: .support) }
    }

    private static func faceCentroid(of face: String, on solid: Solid, missing: String) throws -> SIMD3<Double> {
        var area = 0.0, point = MCGPoint()
        try face.withCString { try check(mcg_measure(solid.pointer, MCG_FACE, $0, 0, &area, &point)) }
        let centroid = point.vector
        guard area.isFinite, area > 0, [centroid.x, centroid.y, centroid.z].allSatisfy(\.isFinite) else {
            throw GeometryFailure(.reference, missing, fields: .support)
        }
        return centroid
    }

    /// Anchor the pattern to the trimmed face centroid and use its outward normal.
    public func patternFaceFrame(of key: String, on solid: Solid, preserving previous: SketchFrame? = nil) async throws -> SketchFrame {
        do {
            let (plane, centroid) = try await run {
                (try Self.facePlane(key, on: solid), try Self.faceCentroid(of: key, on: solid, missing: "The pattern face has no usable centroid."))
            }
            let supportOrigin = plane.origin.vector, supportNormal = plane.normal.vector
            let canonical = try SketchFrame.planar(origin: supportOrigin, normal: supportNormal, preserving: nil)
            return try SketchFrame.projected(anchor: centroid, ontoOrigin: supportOrigin, normal: simd_normalize(supportNormal),
                                             preferredX: previous?.xDirection ?? canonical.xDirection, fallbackX: canonical.xDirection)
        } catch let failure as GeometryFailure where [.reference, .unsupportedTopology, .invalidInput].contains(failure.kind) {
            throw GeometryFailure(.reference, failure.message, fields: .support)
        }
    }

    public func contains(_ location: SIMD3<Double>, onPlanarFace face: String, of solid: Solid,
                         meshOrdinal: UInt32? = nil) async throws -> Bool {
        try await runCStringValue(face, Int32(0), { mcg_planar_face_contains(solid.pointer, $0, meshOrdinal ?? 0, MCGPoint(location), &$1) }, { $0 != 0 })
    }

    public func closestPoint(to location: SIMD3<Double>, onPlanarFace face: String, of solid: Solid) async throws -> SIMD3<Double> {
        try await runCStringValue(face, MCGPoint(), { mcg_closest_point_on_planar_face(solid.pointer, $0, MCGPoint(location), &$1) }, \.vector)
    }

    /// Resolves the current face plane for hole dimensions and pattern coordinates.
    public func holeLayoutFrame(of face: String, on solid: Solid, preserving frame: SketchFrame,
                                origin: HoleParameters.PlacementOrigin) async throws -> SketchFrame {
        try await run {
            try Self.holeLayoutFrame(of: face, on: solid, plane: Self.facePlane(face, on: solid), preserving: frame, origin: origin)
        }
    }

    private static func holeLayoutFrame(of face: String, on solid: Solid, plane: MCGPlane, preserving frame: SketchFrame,
                                        origin: HoleParameters.PlacementOrigin) throws -> SketchFrame {
        let reference = switch origin {
        case .authoredFrame: frame
        case .faceCentroid:
            SketchFrame(origin: try faceCentroid(of: face, on: solid, missing: "The hole face has no usable centroid."),
                        xDirection: frame.xDirection, yDirection: frame.yDirection)
        }
        return try SketchFrame.planar(origin: plane.origin.vector, normal: plane.normal.vector, preserving: reference)
    }

    func holeFrames(of face: String, on solid: Solid, preserving parameters: HoleParameters) async throws
        -> (layout: SketchFrame, cutter: SketchFrame) {
        try await run {
            let plane = try Self.facePlane(face, on: solid)
            let layout = try Self.holeLayoutFrame(of: face, on: solid, plane: plane, preserving: parameters.frame,
                                                  origin: parameters.placementOrigin)
            let outward = simd_dot(layout.normal, plane.normal.vector) >= 0
            let cutter = SketchFrame(origin: layout.world(parameters.center), xDirection: layout.xDirection,
                                     yDirection: outward ? layout.yDirection : -layout.yDirection)
            return (layout, cutter)
        }
    }

    private func facePlane(_ face: String, on solid: Solid, meshOrdinal: UInt32? = nil) async throws -> MCGPlane {
        try await run { try Self.facePlane(face, on: solid, meshOrdinal: meshOrdinal) }
    }

    private static func facePlane(_ face: String, on solid: Solid, meshOrdinal: UInt32? = nil) throws -> MCGPlane {
        var plane = MCGPlane()
        try face.withCString { try check(mcg_face_plane(solid.pointer, $0, meshOrdinal ?? 0, &plane)) }
        return plane
    }

    public func encodeBRep(_ solid: Solid) async throws -> Data {
        try await run {
            var output: OpaquePointer?
            try Self.check(mcg_encode_brep(solid.pointer, &output))
            guard let output else { throw GeometryFailure(.kernel, "OCCT returned no payload.") }
            defer { mcg_release_bytes(output) }
            let view = mcg_byte_view(output)
            guard let bytes = view.data else { throw GeometryFailure(.kernel, "OCCT returned no B-rep bytes.") }
            return Data(bytes: bytes, count: view.count)
        }
    }

    public func decodeBRep(_ data: Data, requiringSingleSolid: Bool = false) async throws -> Solid {
        try await run {
            try data.withUnsafeBytes { bytes in
                let payload = bytes.bindMemory(to: UInt8.self).baseAddress
                return try self.makeSolid {
                    requiringSingleSolid ? mcg_decode_imported_brep(payload, bytes.count, $0)
                                         : mcg_decode_brep(payload, bytes.count, $0)
                }
            }
        }
    }

    public func readSTEP(_ url: URL) async throws -> Solid {
        let access = STEPFileAccess()
        return try await runCancellable(onCancel: { access.cancel() }) { cancellation in
            try cancellation()
            let data = try access.perform { try Self.readBoundedSTEP(url, coordinator: $0) }
            try cancellation()
            return try data.withUnsafeBytes { bytes in
                try self.makeSolid { mcg_read_step(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, $0) }
            }
        }
    }

    public func writeSTEP(_ solid: Solid, to url: URL) async throws {
        try await run { try withPath(url) { try Self.check(mcg_write_step(solid.pointer, $0)) } }
    }

    /// Transient handles only. Rebind the imported ordinals to persistent mesh
    /// references after decoding the B-rep, before committing the import.
    public struct STEPAnnotation: Sendable {
        private struct Descriptor: Codable, Sendable {
            let name: String, raMicrometers: Double
            let condition: ManufacturingDefinition.Condition
        }
        private static let controls: [ManufacturingDefinition.Control] = [.position, .perpendicularity, .circularRunout, .parallelism]
        private let descriptor: Descriptor
        public let rim: UInt32, datums: [Int32], diameter: Double
        public let toleranceMM: Double, deviationsMM: SIMD2<Double>, control: ManufacturingDefinition.Control
        public var name: String { descriptor.name }

        public init(_ definition: ManufacturingDefinition, diameter: Double, rim: UInt32, datums: [Int32]) throws {
            guard rim > 0, rim <= Int32.max, datums.isEmpty || datums.count == 3,
                  !datums.contains(0), !datums.contains(.min) else {
                throw GeometryFailure(.invalidInput, "Select a valid AP242 rim and datum frame.")
            }
            self.rim = rim
            self.datums = datums
            self.diameter = diameter
            control = definition.control
            toleranceMM = definition.toleranceMM
            deviationsMM = definition.deviationsMM
            descriptor = .init(name: definition.name, raMicrometers: definition.raMicrometers, condition: definition.condition)
        }

        fileprivate init(_ a: MCGSTEPAnnotation) throws {
            guard let text = a.descriptor, let data = Data(base64Encoded: String(cString: text)),
                  let value = try? JSONDecoder().decode(Descriptor.self, from: data),
                  (value.condition == .regardless) == (a.mmc == 0), a.rim > 0, a.control < Self.controls.count else {
                throw GeometryFailure(.file, "Review the AP242 finish and material condition.")
            }
            descriptor = value
            rim = UInt32(a.rim)
            datums = [a.datums.0, a.datums.1, a.datums.2].filter { $0 != 0 }
            diameter = a.diameter
            control = Self.controls[Int(a.control)]
            toleranceMM = a.tolerance
            deviationsMM = SIMD2(a.lower, a.upper)
        }

        fileprivate func encodeDescriptor() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(descriptor).base64EncodedString()
        }

        fileprivate func native(_ text: UnsafePointer<CChar>?) -> MCGSTEPAnnotation {
            let keys = datums.isEmpty ? [0, 0, 0] : datums
            return MCGSTEPAnnotation(rim: Int32(rim), datums: (keys[0], keys[1], keys[2]),
                control: UInt32(Self.controls.firstIndex(of: control)!), mmc: descriptor.condition == .regardless ? 0 : 1,
                diameter: diameter, lower: deviationsMM.x, upper: deviationsMM.y, tolerance: toleranceMM, descriptor: text)
        }

        public func definition(bodyID: CADID, name: String, mesh: DisplayMesh) throws -> ManufacturingDefinition {
            let references = datums.compactMap { $0 > 0 ? mesh.edgeReferences[UInt32($0)] : mesh.faceReferences[UInt32(-$0)] }
            guard let key = mesh.edgeReferences[rim], references.count == datums.count,
                  let edge = mesh.circularEdges.first(where: { $0.key == rim }), abs(edge.radius * 2 - diameter) < 1e-7 else {
                throw GeometryFailure(.file, "The imported AP242 references no longer match the solid.")
            }
            return try ManufacturingDefinition(bodyID: bodyID, name: name, rim: key, datums: references, control: control,
                condition: descriptor.condition, toleranceMM: toleranceMM, deviationsMM: deviationsMM,
                raMicrometers: descriptor.raMicrometers)
        }
    }

    public struct ImportedSolid: Sendable {
        public let annotations: [STEPAnnotation]
        public let payload: Data, name: String, partKey: String
        public let instancePath: [String], instanceNames: [String]
        public let slot: Int, sourceUnit: String, scale: Double, rgba: [Double]?
    }

    public struct STEPImport: Sendable { public let solids: [ImportedSolid], skipped: [String] }

    public struct STEPGroup: Sendable, Hashable {
        public let key: String, name: String
        public init(key: String, name: String) { self.key = key; self.name = name }
    }

    public struct ExchangeBody: Sendable {
        public let solid: Solid, name: String, rgba: [Double]?
        public let groups: [STEPGroup]
        public var annotations: [STEPAnnotation] = []
        public init(solid: Solid, name: String, rgba: [Double]? = nil, groups: [STEPGroup] = []) {
            self.solid = solid; self.name = name; self.rgba = rgba; self.groups = groups
        }
    }

    public struct VerifiedSTEPOccurrence: Sendable {
        public let minimum, maximum: SIMD3<Double>
        public let solidCount: Int
        public let sourceVolume, importedVolume, sourceArea, importedArea: Double
        public let proofMode: String

        fileprivate init(_ proof: MCGSTEPProof, mode: String) {
            minimum = proof.minimum.vector; maximum = proof.maximum.vector; solidCount = proof.solidCount
            sourceVolume = proof.sourceVolume; importedVolume = proof.importedVolume
            sourceArea = proof.sourceArea; importedArea = proof.importedArea; proofMode = mode
        }
    }

    public struct VerifiedSTEP: Sendable { public let bytes: Data; public let occurrences: [VerifiedSTEPOccurrence] }

    public func importSTEP(_ url: URL, budget: ImportedGeometryBudget = .init()) async throws -> STEPImport {
        let iges = ["igs", "iges"].contains(url.pathExtension.lowercased())
        let access = STEPFileAccess()
        return try await runCancellable(onCancel: { access.cancel() }) { cancellation in
            let span = Self.performance.beginInterval("STEP decode and payloads")
            defer { Self.performance.endInterval("STEP decode and payloads", span) }
            try cancellation()
            let data = try access.perform { try Self.readBoundedSTEP(url, coordinator: $0) }
            try cancellation()
            var output: OpaquePointer?
            try data.withUnsafeBytes { bytes in
                let decode = iges ? mcg_import_iges : mcg_import_step
                try Self.check(decode(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &output))
            }
            guard let output else { throw GeometryFailure(.kernel, "OCCT returned no imported geometry.") }
            defer { mcg_release_import(output) }
            var remaining = budget
            var solids: [ImportedSolid] = []
            var skipped = (0..<mcg_import_skip_count(output)).map { String(cString: mcg_import_skip(output, $0)) }
            for index in 0..<mcg_import_count(output) {
                let info = mcg_import_info(output, index)
                let name = String(cString: info.name)
                guard let solid = mcg_import_take(output, index) else {
                    throw GeometryFailure(.kernel, "An imported shape is missing.")
                }
                defer { mcg_release_shape(solid) }
                var encoded: OpaquePointer?
                let status = mcg_encode_brep(solid, &encoded)
                guard status.code == MCG_OK, let encoded else {
                    let label = name.isEmpty ? "Imported Body \(index + 1)" : name
                    skipped.append(label + " (could not encode the B-rep)")
                    continue
                }
                defer { mcg_release_bytes(encoded) }
                let view = mcg_byte_view(encoded)
                guard let bytes = view.data else { throw GeometryFailure(.file, "An imported geometry payload is empty.") }
                do { try remaining.include(bytes: view.count) }
                catch { throw GeometryFailure(.file, error.localizedDescription) }
                let rgba = info.hasColor == 0 ? nil : [info.r, info.g, info.b, info.a]
                let path = String(cString: info.instancePath).split(separator: "/").map(String.init)
                let instanceNames: [String] = path.count > 1 ? path.map { key in
                    key.withCString { pointer in
                        guard let name = mcg_import_instance_name(output, pointer) else { return "" }
                        let trimmed = String(cString: name).trimmingCharacters(in: .whitespacesAndNewlines)
                        return String(trimmed.unicodeScalars.prefix(128))
                    }
                } : []
                var annotations: [STEPAnnotation] = []
                for i in 0..<mcg_import_pmi_count(output, index) {
                    do { annotations.append(try STEPAnnotation(mcg_import_pmi(output, index, i))) }
                    catch { skipped.append("AP242 PMI for " + name + " (invalid material or finish)") }
                }
                solids.append(.init(annotations: annotations, payload: Data(bytes: bytes, count: view.count), name: name,
                                    partKey: String(cString: info.partKey),
                                    instancePath: path, instanceNames: instanceNames,
                                    slot: info.slot, sourceUnit: String(cString: info.unit), scale: info.scale, rgba: rgba))
            }
            guard !solids.isEmpty else { throw GeometryFailure(.invalidShape, "No supported STEP solids could be imported.") }
            return STEPImport(solids: solids, skipped: skipped)
        }
    }

    public func writeSTEP(_ bodies: [ExchangeBody], to url: URL) async throws {
        try await run {
            try Self.withSTEPItems(bodies) { items in
                try withPath(url) { path in try Self.check(mcg_export_step(items.baseAddress, items.count, path)) }
            }
        }
    }

    /// Returns only the exact STEP bytes read back and verified against every named occurrence.
    public func verifiedSTEP(_ bodies: [ExchangeBody], maximumByteCount: Int) async throws -> VerifiedSTEP {
        try await verifiedSTEP(bodies, maximumByteCount: maximumByteCount, fabrication: true)
    }

    public static let maximumVerifiedSTEPExchangeBodies = maximumAssemblyBodyCount
    public static let maximumVerifiedSTEPExchangeBytes = 192 * 1024 * 1024

    public func verifiedSTEPExchange(_ bodies: [ExchangeBody]) async throws -> VerifiedSTEP {
        try await verifiedSTEP(bodies, maximumByteCount: Self.maximumVerifiedSTEPExchangeBytes, fabrication: false)
    }

    public func writeVerifiedSTEPExchange(_ bodies: [ExchangeBody], to url: URL) async throws {
        let verified = try await verifiedSTEPExchange(bodies)
        try Task.checkCancellation()
        try verified.bytes.write(to: url)
    }

    public func verifiedIGES(_ bodies: [ExchangeBody]) async throws -> VerifiedSTEP {
        try await verifiedSTEP(bodies, maximumByteCount: 64 * 1024 * 1024, fabrication: false, iges: true)
    }

    private func verifiedSTEP(_ bodies: [ExchangeBody], maximumByteCount: Int, fabrication: Bool, iges: Bool = false) async throws -> VerifiedSTEP {
        let maxBodies = iges ? 256 : fabrication ? 64 : Self.maximumVerifiedSTEPExchangeBodies
        let label = iges ? "IGES" : "STEP"
        guard (1...maxBodies).contains(bodies.count), maximumByteCount > 0 else {
            throw GeometryFailure(.invalidInput, "Verified \(label) requires 1–\(maxBodies) bodies and a positive byte limit.")
        }
        return try await runCancellableContext { _, context in
            try Self.withSTEPItems(bodies) { items in
                var proofs = Array(repeating: MCGSTEPProof(), count: bodies.count), encoded: OpaquePointer?
                try proofs.withUnsafeMutableBufferPointer { output in
                    let call = iges ? mcg_export_iges_verified : fabrication ? mcg_export_step_verified : mcg_export_step_exchange_verified
                    try Self.checkCancellable(call(items.baseAddress, items.count, maximumByteCount,
                                                   WorkerCancellation.nativeCheck, context, &encoded, output.baseAddress))
                }
                guard let encoded else { throw GeometryFailure(.kernel, "OCCT returned no verified \(label).") }
                defer { mcg_release_bytes(encoded) }
                let view = mcg_byte_view(encoded)
                guard let bytes = view.data, view.count > 0, view.count <= maximumByteCount else {
                    throw GeometryFailure(.file, "The verified \(label) stream is missing or exceeds the byte limit.")
                }
                let mode = fabrication ? "native-common" : "native-properties"
                return VerifiedSTEP(bytes: Data(bytes: bytes, count: view.count),
                                    occurrences: proofs.map { VerifiedSTEPOccurrence($0, mode: mode) })
            }
        }
    }

    private static func withSTEPItems<T>(_ bodies: [ExchangeBody], _ body: (UnsafeBufferPointer<MCGExportItem>) throws -> T) throws -> T {
        guard bodies.allSatisfy({ !$0.name.utf8.contains(0) }) else {
            throw GeometryFailure(.invalidInput, "A STEP body name contains an unsupported null character.")
        }
        var ids: [String:Int] = [:], groups: [STEPGroup] = []
        var starts: [Int] = []
        for item in bodies {
            guard item.groups.count <= 64 else { throw GeometryFailure(.invalidInput,"STEP supports up to 64 assembly levels.") }
            starts.append(groups.count)
            for group in item.groups {
                guard !group.name.isEmpty, !group.name.utf8.contains(0), !group.key.isEmpty else {
                    throw GeometryFailure(.invalidInput,"Give each STEP assembly a nonempty name and identity.")
                }
                if ids[group.key] == nil { ids[group.key] = ids.count }
                groups.append(group)
            }
        }
        let annotations = bodies.flatMap(\.annotations)
        guard annotations.count <= 256 else { throw GeometryFailure(.invalidInput, "Use up to 256 PMI definitions.") }
        let descriptions = try annotations.map { try $0.encodeDescriptor() }
        return try withCStrings(bodies.map(\.name) + groups.map(\.name) + descriptions) { names in
            let nodes = groups.enumerated().map { i, group in
                MCGSTEPGroup(number:ids[group.key]!,name:names[bodies.count+i])
            }
            let pmi = annotations.enumerated().map { $1.native(names[bodies.count + groups.count + $0]) }
            return try pmi.withUnsafeBufferPointer { data in
                return try nodes.withUnsafeBufferPointer { buffer in
                    var start = 0
                    let items = try bodies.enumerated().map { i, item in
                        defer { start += item.annotations.count }
                        let color = item.rgba ?? [0,0,0,1]
                        guard color.count == 4, color.allSatisfy({ (0...1).contains($0) }) else {
                            throw GeometryFailure(.invalidInput,"A STEP body has invalid color components.")
                        }
                        return MCGExportItem(shape:item.solid.pointer,name:names[i],
                            r:color[0],g:color[1],b:color[2],a:color[3],hasColor:item.rgba == nil ? 0 : 1,
                            groups:item.groups.isEmpty ? nil : buffer.baseAddress?.advanced(by:starts[i]),groupCount:item.groups.count,
                            annotations:item.annotations.isEmpty ? nil : data.baseAddress?.advanced(by:start),
                            annotationCount:item.annotations.count)
                    }
                    return try withExtendedLifetime(bodies) { try items.withUnsafeBufferPointer(body) }
                }
            }
        }
    }

    public func writeSTL(_ bodies: [ExchangeBody], to url: URL, quality: STLQuality = .standard) async throws {
        guard !bodies.isEmpty else { throw GeometryFailure(.invalidInput, "Select at least one solid to export.") }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw GeometryFailure(.file, "The staged STL file could not be created.")
        }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: Data(repeating: 0, count: 84))
        var count: UInt32 = 0
        for body in bodies {
            let (facets, payload) = try await stlPayload(for: body.solid, quality: quality)
            guard facets <= Int(UInt32.max - count) else { throw GeometryFailure(.file, "STL triangle count exceeds UInt32.") }
            count += UInt32(facets)
            try Task.checkCancellation()
            try file.write(contentsOf: payload)
        }
        try Task.checkCancellation()
        try file.seek(toOffset: 80)
        var header = Data()
        header.appendLittleEndian(count)
        try file.write(contentsOf: header)
        try file.close()
    }

    public func verifiedSTL(for body: EvaluatedBody, quality: STLQuality = .standard) async throws -> VerifiedSTL {
        try await verifiedSTL(for: body.scene.solid, expectedVolume: body.scene.properties.volume, quality: quality)
    }

    public func verifiedSTL(for solid: Solid, quality: STLQuality = .standard) async throws -> VerifiedSTL {
        let properties = try await properties(of: solid)
        return try await verifiedSTL(for: solid, expectedVolume: properties.volume, quality: quality)
    }

    private func verifiedSTL(for solid: Solid, expectedVolume: Double, quality: STLQuality) async throws -> VerifiedSTL {
        try await runCancellableContext { cancellation, context in
            var mesh: OpaquePointer?, proof = MCGSTLProof()
            try Self.checkCancellable(mcg_tessellate_stl_verified(solid.pointer, quality.native, expectedVolume,
                                                                  WorkerCancellation.nativeCheck, context, &mesh, &proof))
            guard let mesh else { throw GeometryFailure(.kernel, "OCCT returned no verified STL mesh.") }
            defer { mcg_release_stl_mesh(mesh) }
            let view = mcg_stl_view(mesh)
            var bytes = Data(repeating: 0, count: 80)
            bytes.reserveCapacity(84 + view.count * 50)
            bytes.appendLittleEndian(UInt32(view.count))
            try Self.appendSTLFacets(view, to: &bytes, cancellation: cancellation)
            return VerifiedSTL(bytes: bytes, triangleCount: view.count, volume: proof.volume,
                               minimum: proof.minimum.vector, maximum: proof.maximum.vector)
        }
    }

    private func stlPayload(for solid: Solid, quality: STLQuality) async throws -> (count: Int, data: Data) {
        try await run {
            var mesh: OpaquePointer?
            try Self.check(mcg_tessellate_stl(solid.pointer, quality.native, &mesh))
            guard let mesh else { throw GeometryFailure(.kernel, "OCCT returned no STL mesh.") }
            defer { mcg_release_stl_mesh(mesh) }
            let view = mcg_stl_view(mesh)
            var data = Data()
            data.reserveCapacity(view.count * 50)
            try Self.appendSTLFacets(view, to: &data)
            return (view.count, data)
        }
    }

    private static func appendSTLFacets(_ view: MCGSTLView, to data: inout Data,
                                        cancellation: WorkerCancellation? = nil) throws {
        func append(_ p: MCGSTLPoint) {
            data.appendLittleEndian(p.x.bitPattern); data.appendLittleEndian(p.y.bitPattern); data.appendLittleEndian(p.z.bitPattern)
        }
        for (index, facet) in UnsafeBufferPointer(start: view.facets, count: view.count).enumerated() {
            if index.isMultiple(of: 1024) { try cancellation?() }
            append(facet.normal); append(facet.a); append(facet.b); append(facet.c)
            data.appendLittleEndian(UInt16(0))
        }
    }

    typealias SolidBuilder = @Sendable (UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus

    func generatedJob(key: String, make: @escaping SolidBuilder) -> BodyJob {
        { [self] in [ExtrudedBody(profileKey: key, solid: try makeSolid(make), sweepCaps: nil)] }
    }

    private static func groupBySolid<Item>(_ items: [Item], solid: (Item) -> Solid,
                                           cached: (Int, Item) -> Bool) -> [[Int]] {
        var order = [ObjectIdentifier](), groups = [ObjectIdentifier: [Int]]()
        for (index, item) in items.enumerated() where !cached(index, item) {
            let id = ObjectIdentifier(solid(item))
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(index)
        }
        return order.map { groups[$0]! }
    }

    private static func runParallelGroups<Value: Sendable>(
        _ buckets: [[Int]], maxLanes: Int, cancellation: WorkerCancellation,
        work: @escaping @Sendable ([Int], @Sendable (Int, Value) -> Void) -> Void
    ) -> [Int: Value] {
        let next = OSAllocatedUnfairLock(initialState: 0)
        let computed = OSAllocatedUnfairLock(initialState: [Int: Value]())
        let record: @Sendable (Int, Value) -> Void = { index, value in
            computed.withLock { $0[index] = value }
        }
        let processors = ProcessInfo.processInfo.activeProcessorCount
        let lanes = min(buckets.count, maxLanes, max(1, processors - 2))
        if lanes == 1 {
            for bucket in buckets { work(bucket, record) }
        } else {
            DispatchQueue.concurrentPerform(iterations: lanes) { _ in
                while !cancellation.isCancelled {
                    let b = next.withLock { i -> Int in defer { i += 1 }; return i }
                    guard b < buckets.count else { return }
                    work(buckets[b], record)
                }
            }
        }
        return computed.withLock { $0 }
    }

    func deferredGeneratedJob(key: String, prepare: @escaping @Sendable () throws -> SolidBuilder) -> BodyJob {
        { [self] in [ExtrudedBody(profileKey: key, solid: try makeSolid(try prepare()), sweepCaps: nil)] }
    }

    struct CutJob: Sendable {
        let index: Int
        let target: Solid
        let tools: [Solid]
    }

    struct PreparedCut: Sendable {
        let job: CutJob
        let scene: SolidScene
    }

    /// The caller partitions by solid identity. Do not publish a failed cut
    /// here: combine() owns the cell fallback and per-tool diagnostics.
    func buildIndependentCuts(_ jobs: [CutJob]) async throws -> [Int: PreparedCut] {
        try await runCancellable { cancellation in
            let results: [Int: PreparedCut] = Self.runParallelGroups(jobs.indices.map { [$0] }, maxLanes: 8,
                                                                     cancellation: cancellation) { indices, record in
                let job = jobs[indices[0]]
                guard !cancellation.isCancelled,
                      let solid = try? self.boolean(job.target, tools: job.tools),
                      !cancellation.isCancelled, let scene = try? self.buildScene(for: solid) else { return }
                record(job.index, PreparedCut(job: job, scene: scene))
            }
            try cancellation()
            return results
        }
    }

    /// Only fresh, independent solids. The parent queue holds the resource configuration
    /// stable and joins every lane before any handle is published or released.
    func buildIndependent(_ jobs: [BodyJob]) async throws -> [BuildResult] {
        try await runCancellable { cancellation in
            let buckets = jobs.indices.map { [$0] }
            let results: [Int: BuildResult] = Self.runParallelGroups(buckets, maxLanes: 12, cancellation: cancellation) { indices, record in
                let index = indices[0]
                record(index, BuildResult {
                    try jobs[index]().map { body in
                        try cancellation()
                        return (body.profileKey, try self.buildScene(for: body.solid), body.sweepCaps)
                    }
                })
            }
            try cancellation()
            return jobs.indices.map { results[$0]! }
        }
    }

    func sewSheets(_ sheets: [Solid], id: CADID) async throws -> Solid {
        try await runSolid { result in
            Self.withSolidPointers(sheets) { mcg_sew_faces($0.baseAddress, $0.count, id.description, result) }
        }
    }

    func runSolid(_ make: @escaping SolidBuilder) async throws -> Solid {
        try await run { try self.makeSolid(make) }
    }

    private func runWithCString<T: Sendable>(_ string: String, _ body: @escaping @Sendable (UnsafePointer<CChar>) throws -> T) async throws -> T {
        try await run { try string.withCString(body) }
    }

    private func runWithCStringSolid(_ string: String, _ make: @escaping @Sendable (UnsafePointer<CChar>, UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus) async throws -> Solid {
        try await runWithCString(string) { seed in try self.makeSolid { make(seed, $0) } }
    }

    private func runWithTwoCStrings<T: Sendable>(_ first: String, _ second: String,
                                                 _ body: @escaping @Sendable (UnsafePointer<CChar>, UnsafePointer<CChar>) throws -> T) async throws -> T {
        try await run { try first.withCString { a in try second.withCString { b in try body(a, b) } } }
    }

    private func runValue<Raw, Result: Sendable>(_ initial: Raw, _ call: @escaping @Sendable (inout Raw) -> MCGStatus,
                                                 _ map: @escaping @Sendable (Raw) -> Result) async throws -> Result {
        try await run {
            var value = initial
            try Self.check(call(&value))
            return map(value)
        }
    }

    private func runCStringValue<Raw, Result: Sendable>(_ string: String, _ initial: Raw,
                                                        _ call: @escaping @Sendable (UnsafePointer<CChar>, inout Raw) -> MCGStatus,
                                                        _ map: @escaping @Sendable (Raw) -> Result) async throws -> Result {
        try await runWithCString(string) { name in
            var value = initial
            try Self.check(call(name, &value))
            return map(value)
        }
    }

    private func runCStringOrdinals(_ string: String,
                                    _ call: @escaping @Sendable (UnsafePointer<CChar>, UnsafeMutablePointer<UInt32>?, Int, UnsafeMutablePointer<Int>) -> MCGStatus) async throws -> [UInt32] {
        try await runWithCString(string) { name in try Self.queryOrdinals { call(name, $0, $1, $2) } }
    }

    private func runCancellableContext<T: Sendable>(
        _ body: @escaping @Sendable (WorkerCancellation, UnsafeRawPointer) throws -> T
    ) async throws -> T {
        try await runCancellable { cancellation in
            try withUnsafePointer(to: cancellation) { try body(cancellation, $0) }
        }
    }

    private func makeSolid(_ make: (UnsafeMutablePointer<OpaquePointer?>) throws -> MCGStatus) throws -> Solid {
        var pointer: OpaquePointer?
        try Self.checkCancellable(try make(&pointer))
        guard let pointer else { throw GeometryFailure(.kernel, "OCCT returned no solid.") }
        return Solid(pointer, didRelease: didRelease)
    }

    private func makeSolidPair(_ missingMessage: String,
                               _ make: (UnsafeMutablePointer<OpaquePointer?>, UnsafeMutablePointer<OpaquePointer?>) -> MCGStatus) throws -> (Solid, Solid) {
        var firstHandle: OpaquePointer?, secondHandle: OpaquePointer?
        let status = make(&firstHandle, &secondHandle)
        let first = firstHandle.map { Solid($0, didRelease: didRelease) }
        let second = secondHandle.map { Solid($0, didRelease: didRelease) }
        try Self.check(status)
        guard let first, let second else { throw GeometryFailure(.kernel, missingMessage) }
        return (first, second)
    }

    private func run<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await runCancellable { _ in try body() }
    }

    private func runCancellable<T: Sendable>(onCancel: (@Sendable () -> Void)? = nil,
                                             _ body: @escaping @Sendable (WorkerCancellation) throws -> T) async throws -> T {
        try Task.checkCancellation()
        let cancellation = WorkerCancellation()
        let result: T = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.worker.async {
                    continuation.resume(with: Result {
                        try cancellation()
                        Self.workerBusy.withLock { $0 = true }
                        defer { Self.workerBusy.withLock { $0 = false } }
                        self.willRun?()
                        if Self.configuredResources.withLock({ $0 != self.resources }) {
                            try withPath(self.resources) { try Self.check(mcg_configure_resources($0)) }
                            Self.configuredResources.withLock { $0 = self.resources }
                        }
                        return try body(cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
            onCancel?()
        }
        try Task.checkCancellation()
        return result
    }

    private static func withCStrings<T>(_ strings: [String], _ body: ([UnsafePointer<CChar>?]) throws -> T) rethrows -> T {
        var storage: [CChar] = [], offsets: [Int] = []
        offsets.reserveCapacity(strings.count)
        for string in strings {
            offsets.append(storage.count)
            storage.append(contentsOf: string.utf8.map(CChar.init(bitPattern:)))
            storage.append(0)
        }
        guard !storage.isEmpty else { return try body([]) }
        return try storage.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            return try body(offsets.map { UnsafePointer(base.advanced(by: $0)) })
        }
    }

    private static func withCStringBuffer<T>(_ strings: [String], _ body: (UnsafeBufferPointer<UnsafePointer<CChar>?>) throws -> T) rethrows -> T {
        try withCStrings(strings) { try $0.withUnsafeBufferPointer(body) }
    }

    private static func queryOrdinals(_ call: (UnsafeMutablePointer<UInt32>?, Int, UnsafeMutablePointer<Int>) -> MCGStatus) throws -> [UInt32] {
        try queryBuffer(0, call)
    }

    private static func queryBuffer<Element>(_ initial: Element,
                                             _ call: (UnsafeMutablePointer<Element>?, Int, UnsafeMutablePointer<Int>) -> MCGStatus) throws -> [Element] {
        var count = 0
        try check(call(nil, 0, &count))
        guard count > 0 else { return [] }
        var items = [Element](repeating: initial, count: count)
        try items.withUnsafeMutableBufferPointer { try check(call($0.baseAddress, $0.count, &count)) }
        guard count == items.count else { throw GeometryFailure(.kernel, "The subshape count changed while reading.") }
        return items
    }

    private static func withSolidPointers<T>(_ solids: [Solid], _ body: (UnsafeBufferPointer<OpaquePointer?>) throws -> T) rethrows -> T {
        let pointers: [OpaquePointer?] = solids.map(\.pointer)
        return try withExtendedLifetime(solids) { try pointers.withUnsafeBufferPointer(body) }
    }

    private static func check(_ status: MCGStatus) throws {
        if status.code != MCG_OK { throw GeometryFailure(status) }
    }

    private static func checkCancellable(_ status: MCGStatus) throws {
        if status.code == MCG_CANCELLED { throw CancellationError() }
        try check(status)
    }

    static func readBoundedSTEP(_ url: URL, coordinator: NSFileCoordinator = NSFileCoordinator(),
                                read: (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { access in
            result = Result {
                let descriptor = try withPath(access) { open($0, O_RDONLY | O_NONBLOCK) }
                guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                defer { try? file.close() }
                let iges = ["igs", "iges"].contains(url.pathExtension.lowercased())
                let limit = iges ? 64 : 250
                var metadata = stat()
                guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                      metadata.st_size > 0, metadata.st_size <= limit * 1024 * 1024 else {
                    throw GeometryFailure(.file, "Choose a \(iges ? "IGES" : "STEP") file up to \(limit) MiB.")
                }

                struct VersionKey: Equatable {
                    let dev: dev_t, ino: ino_t, size: off_t, mSec: Int, mNsec: Int, cSec: Int, cNsec: Int
                    init(_ s: stat) {
                        dev = s.st_dev; ino = s.st_ino; size = s.st_size
                        mSec = s.st_mtimespec.tv_sec; mNsec = s.st_mtimespec.tv_nsec
                        cSec = s.st_ctimespec.tv_sec; cNsec = s.st_ctimespec.tv_nsec
                    }
                }
                let initial = VersionKey(metadata), count = Int(metadata.st_size)
                var descriptorVersion = stat(), pathVersion = stat()
                guard let data = try read(file, count + 1), data.count == count,
                      fstat(descriptor, &descriptorVersion) == 0, VersionKey(descriptorVersion) == initial,
                      try withPath(access, { stat($0, &pathVersion) == 0 }), VersionKey(pathVersion) == initial else {
                    throw GeometryFailure(.file, "The \(iges ? "IGES" : "STEP") file changed while it was being read. Reopen the current file to try again.")
                }
                return data
            }
        }
        if let result { return try result.get() }
        if let coordinationError {
            if coordinationError.domain == NSCocoaErrorDomain, coordinationError.code == NSUserCancelledError {
                throw CancellationError()
            }
            throw coordinationError
        }
        throw GeometryFailure(.file, "MacCad could not read the STEP file.")
    }
}

private extension MCGPoint {
    init(_ vector: SIMD3<Double>) { self.init(x: vector.x, y: vector.y, z: vector.z) }
    var vector: SIMD3<Double> { SIMD3(x, y, z) }
}

private extension MCGPlane {
    init(_ origin: SIMD3<Double>, _ normal: SIMD3<Double>) { self.init(origin: MCGPoint(origin), normal: MCGPoint(normal)) }
}

private extension MCGQuaternion {
    init(_ q: simd_quatd) { let v = q.vector; self.init(x: v.x, y: v.y, z: v.z, w: v.w) }
}

private extension MCGPoint2 {
    init(_ point: Point2) { self.init(x: point.x, y: point.y) }
}

private extension ExtrudeParameters.Mode {
    var nativeSweepMode: MCGSweepMode {
        switch self { case .newBody: MCG_SWEEP_NEW_BODY; case .join: MCG_SWEEP_JOIN; case .cut: MCG_SWEEP_CUT }
    }
}

private extension SketchFrame {
    var native: MCGFrame { MCGFrame(origin: MCGPoint(origin), x: MCGPoint(xDirection), y: MCGPoint(yDirection)) }
}

private extension SketchEntity {
    var nativeProfileCurve: MCGCurve? {
        guard contributesToProfile else { return nil }
        var result = MCGCurve()
        withUnsafeMutableBytes(of: &result.entity) { $0.copyBytes(from: id.description.utf8) }
        switch curve {
        case .line(let a, let b):
            result.kind = MCG_LINE; result.start = MCGPoint2(a); result.end = MCGPoint2(b)
        case .circle(let center, let radius):
            result.kind = MCG_CIRCLE; result.center = MCGPoint2(center); result.radius = radius
        case .arc(let center, let radius, let start, let sweep):
            result.kind = MCG_ARC; result.center = MCGPoint2(center); result.radius = radius
            result.startAngle = start; result.sweep = sweep
        case .spline(let start, let control1, let control2, let end):
            result.kind = MCG_SPLINE; result.start = MCGPoint2(start)
            result.control1 = MCGPoint2(control1); result.control2 = MCGPoint2(control2); result.end = MCGPoint2(end)
        case .point:
            return nil
        }
        return result
    }
}

private func withPath<T>(_ url: URL, _ body: (UnsafePointer<CChar>) throws -> T) throws -> T {
    try url.withUnsafeFileSystemRepresentation { path in
        guard let path else { throw GeometryFailure(.file, "A local file path is required.") }
        return try body(path)
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var word = value.littleEndian
        Swift.withUnsafeBytes(of: &word) { append(contentsOf: $0) }
    }
}

extension DisplayMesh {
    /// Transient playback stock. Never participates in feature references or selection.
    init(stock vertices: [Vertex], indices: [UInt32], edges: [Edge], wire: [SIMD3<Double>],
         origin: SIMD3<Double> = [0, -56, 100]) {
        bufferID = id
        self.origin = origin
        self.vertices = vertices
        self.indices = indices
        faceKeys = Array(repeating: 1, count: indices.count/3)
        planarFaceKeys = []; cylindricalFaceKeys = []; conicalFaceKeys = []
        toroidalFaceKeys = []; sphericalFaceKeys = []; freeformFaceKeys = []
        filletFaceKeys = []; chamferFaceKeys = []; taperWallFaceKeys = []
        edgePoints = wire; self.edges = edges; edgeDisplayIndices = []
        circularEdges = []; corners = []; cornerRoles = []
        faceReferences = [:]; edgeReferences = [:]; vertexReferences = [:]
        legacyFaceReferences = [:]; legacyEdgeReferences = [:]
        pickIndexStorage = PickIndexStorage(.empty)
    }
}
