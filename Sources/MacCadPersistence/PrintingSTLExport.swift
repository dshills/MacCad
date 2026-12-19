import Foundation
import MacCadCore
import MacCadSketch

public enum PrintingSTLExport {
    public enum Mode: String, CaseIterable, Sendable {
        case perBody, separateShells, nativeUnion, threeMF = "3mf"

        public var checksShells: Bool { self == .separateShells || self == .threeMF }
        public func fileExtension(bodyCount: Int) -> String {
            if self == .threeMF { return "3mf" }
            return self == .perBody && bodyCount > 1 ? "zip" : "stl"
        }
    }

    /// Totals from the verified Float32 meshes written to the destination.
    public struct Receipt: Sendable {
        /// Number of output files, counting ZIP members individually. Separate shells contribute full volumes.
        public let fileCount, triangleCount: Int; public let volumeMM3: Double
    }

    public struct SelectedBody: Sendable {
        public let id: CADID; public let name: String; public let solid: Solid; public let properties: SolidProperties
        public let displayRGB: SIMD3<Float>
        public init(id: CADID, name: String, solid: Solid, properties: SolidProperties,
                    displayRGB: SIMD3<Float> = SIMD3(0.68, 0.74, 0.79)) {
            self.displayRGB = displayRGB
            self.id = id; self.name = name; self.solid = solid; self.properties = properties
        }
    }

    public struct ShellReport: Equatable, Sendable {
        public enum Finding: String, Sendable { case contact, overlap, containment, unverified }
        public struct Pair: Equatable, Sendable { public let first, second: String; public let finding: Finding }
        public let sample: [Pair]; public let findingCount, omittedChecks: Int
        public var needsAcknowledgment: Bool { findingCount > 0 || omittedChecks > 0 }
    }

    public static let maximumUnionBodies = 64, maximumFileBytes = 64 * 1024 * 1024
    private static let maximumShellChecks = 512

    public static func inspectShells(_ bodies: [SelectedBody], geometry: GeometryService) async throws -> ShellReport {
        try validate(bodies)
        var sample: [ShellReport.Pair] = [], findings = 0, checked = 0, omitted = 0
        for (index, first) in bodies.enumerated() {
            for second in bodies.dropFirst(index + 1) {
                try Task.checkCancellation()
                let tolerance = contactTolerance(first.properties, second.properties)
                guard near(first.properties, second.properties, tolerance: tolerance) else { continue }
                guard checked < maximumShellChecks else { omitted += 1; continue }
                checked += 1
                let finding: ShellReport.Finding?
                do {
                    let relation = try await geometry.stlShellRelation(between: first.solid, and: second.solid)
                    if relation.overlap > 0 {
                        let smaller = min(first.properties.volume, second.properties.volume)
                        finding = abs(relation.overlap - smaller) <= max(1e-7, smaller * 1e-8) ? .containment : .overlap
                    } else {
                        finding = relation.distance <= tolerance ? .contact : nil
                    }
                } catch is CancellationError { throw CancellationError() }
                catch { finding = .unverified }
                if let finding {
                    findings += 1
                    if sample.count < 8 { sample.append(.init(first: first.name, second: second.name, finding: finding)) }
                }
            }
        }
        return ShellReport(sample: sample, findingCount: findings, omittedChecks: omitted)
    }

    private static func contactTolerance(_ first: SolidProperties, _ second: SolidProperties) -> Double {
        let extrema = [first.minimum, first.maximum, second.minimum, second.maximum]
        let rounding = extrema.reduce(0.0) { max($0, Double(Float(abs($1.x)).ulp), Double(Float(abs($1.y)).ulp),
                                                     Double(Float(abs($1.z)).ulp)) }
        return max(1e-7, rounding * 2)
    }

    private static func near(_ first: SolidProperties, _ second: SolidProperties, tolerance: Double) -> Bool {
        (0..<3).allSatisfy { first.minimum[$0] - tolerance <= second.maximum[$0]
            && second.minimum[$0] - tolerance <= first.maximum[$0] }
    }

    public static func validate(_ bodies: [SelectedBody]) throws {
        guard !bodies.isEmpty, Set(bodies.map(\.id)).count == bodies.count else {
            throw SketchError.invalid("Choose at least one body and include each body once.")
        }
    }

    /// Writes to a new staging URL. The caller coordinates publishing it over the user's destination.
    @discardableResult
    public static func write(_ bodies: [SelectedBody], mode: Mode, to staging: URL, geometry: GeometryService,
                             quality: STLQuality = .standard, plate: PrintPlate? = nil) async throws -> Receipt {
        try validate(bodies)
        if let plate {
            guard mode == .threeMF, plate.placements.map(\.body) == bodies.map(\.id) else {
                throw SketchError.invalid("Rearrange the selected 3MF objects before exporting.")
            }
        }
        if bodies.count == 1 && mode != .threeMF {
            let stl = try await verified(bodies[0], geometry: geometry, quality: quality)
            try stl.bytes.write(to: staging)
            return Receipt(fileCount: 1, triangleCount: stl.triangleCount, volumeMM3: stl.volume)
        }
        switch mode {
        case .perBody:
            let archive = try StoredZIPWriter(url: staging, maximumBytes: maximumFileBytes)
            var triangles = 0, volume = 0.0
            for (index, body) in bodies.enumerated() {
                let stl = try await verified(body, geometry: geometry, quality: quality)
                let name = StoredZIPWriter.asciiFilenameComponent(body.name)
                try archive.append(path: "\(String(format: "%02d", index + 1))-\(name).stl", data: stl.bytes)
                triangles += stl.triangleCount
                volume += stl.volume
            }
            try archive.finish()
            return Receipt(fileCount: bodies.count, triangleCount: triangles, volumeMM3: volume)
        case .threeMF:
            return try await write3MF(bodies, to: staging, geometry: geometry, quality: quality, plate: plate)
        case .separateShells:
            return try await writeShells(bodies, to: staging, geometry: geometry, quality: quality)
        case .nativeUnion:
            guard bodies.count <= maximumUnionBodies else {
                throw SketchError.invalid("Choose at most \(maximumUnionBodies) bodies for a native STL union.")
            }
            let merged = try await geometry.unionForSTL(bodies.map(\.solid))
            let output = try await geometry.verifiedSTL(for: merged, quality: quality)
            try Task.checkCancellation()
            try output.bytes.write(to: staging)
            return Receipt(fileCount: 1, triangleCount: output.triangleCount, volumeMM3: output.volume)
        }
    }

    static func verified(_ body: SelectedBody, geometry: GeometryService, quality: STLQuality) async throws -> VerifiedSTL {
        do { return try await geometry.verifiedSTL(for: body.solid, quality: quality) }
        catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("\(body.name)\n\(error.localizedDescription)") }
    }

    private static func writeShells(_ bodies: [SelectedBody], to staging: URL, geometry: GeometryService,
                                    quality: STLQuality) async throws -> Receipt {
        guard FileManager.default.createFile(atPath: staging.path, contents: nil) else {
            throw SketchError.invalid("The staged STL file could not be created.")
        }
        let file = try FileHandle(forWritingTo: staging)
        defer { try? file.close() }
        let headerSize = 84
        try file.write(contentsOf: Data(repeating: 0, count: headerSize))
        var bytes = headerSize, triangles: UInt32 = 0, volume = 0.0
        for body in bodies {
            let stl = try await verified(body, geometry: geometry, quality: quality)
            try Task.checkCancellation()
            let facets = stl.bytes.dropFirst(headerSize)
            guard facets.count <= maximumFileBytes - bytes, stl.triangleCount <= Int(UInt32.max - triangles) else {
                throw SketchError.invalid("The separate-shell STL exceeds the 64 MiB limit. Export the bodies in smaller groups.")
            }
            try file.write(contentsOf: facets)
            bytes += facets.count
            triangles += UInt32(stl.triangleCount)
            volume += stl.volume
        }
        try Task.checkCancellation()
        try file.seek(toOffset: 80)
        var count = triangles.littleEndian
        try withUnsafeBytes(of: &count) { try file.write(contentsOf: Data($0)) }
        try file.close()
        return Receipt(fileCount: 1, triangleCount: Int(triangles), volumeMM3: volume)
    }
}
