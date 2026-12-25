import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Nominal data always comes from the selected occurrence. Readings are deliberately
/// separate from the CAD revision, so a model by itself cannot pass an inspection.
enum PrecisionInspection {
    typealias Point = SIMD3<Double>
    typealias Control = ManufacturingDefinition.Control
    typealias Condition = ManufacturingDefinition.Condition

    struct Reference: Identifiable, Codable, Sendable {
        let id: String
        let ordinal: UInt32
        let centerMM: Point
        let direction: Point
        let diameterMM: Double?
        var label: String {
            let p = centerMM
            let center = String(format: "(%.2f, %.2f, %.2f)", p.x, p.y, p.z)
            if let d = diameterMM { return "E\(ordinal)  Ø\(String(format: "%.3f", d))  \(center)" }
            let axis = (0..<3).first { abs(direction[$0]) > 0.999999 }
            let facing = axis.map { (direction[$0] < 0 ? "−" : "+") + ["X","Y","Z"][$0] } ?? "Plane"
            return "F\(ordinal)  \(facing)  \(center)"
        }
    }

    struct Catalog: Sendable {
        let rims: [Reference]
        let planes: [Reference]
        static func completeRims(_ mesh: DisplayMesh) -> [Reference] {
            let circular = Set(mesh.circularEdges.map(\.key))
            var complete = Set<UInt32>()
            for edge in mesh.edges where circular.contains(edge.key) {
                let first, last: Point
                if edge.displayIndices.count >= 2 {
                    let indices = mesh.edgeDisplayIndices[edge.displayIndices]
                    first = mesh.vertices[Int(indices[indices.startIndex])].position
                    last = mesh.vertices[Int(indices[indices.endIndex-1])].position
                } else if edge.points.count >= 2 {
                    first = mesh.edgePoints[edge.points.lowerBound]
                    last = mesh.edgePoints[edge.points.upperBound-1]
                } else { continue }
                if simd_distance(first, last) < 1e-7 { complete.insert(edge.key) }
            }
            return mesh.circularEdges.compactMap { edge in
                guard complete.contains(edge.key), let name = mesh.edgeReferences[edge.key] else { return nil }
                return Reference(id:name, ordinal:edge.key, centerMM:mesh.worldPoint(edge.center),
                                 direction:edge.normal, diameterMM:edge.radius * 2)
            }.sorted { $0.ordinal < $1.ordinal }
        }
        init(_ mesh: DisplayMesh) {
            rims = Self.completeRims(mesh)
            var found = [UInt32:Reference]()
            for (index, key) in mesh.faceKeys.enumerated() where mesh.planarFaceKeys.contains(key) && found[key] == nil {
                guard let name = mesh.faceReferences[key] else { continue }
                let v = mesh.vertices[Int(mesh.indices[index * 3])]
                found[key] = Reference(id:name, ordinal:key, centerMM:mesh.worldPoint(v.position),
                                       direction:Point(v.normal), diameterMM:nil)
            }
            planes = found.values.sorted { $0.ordinal < $1.ordinal }
        }
    }

    struct Frame: Codable, Sendable {
        let datums: [String]
        let originMM: Point
        let x, y, z: Point
        func coordinates(_ p: Point) -> Point {
            let d = p - originMM
            return Point(simd_dot(d,x), simd_dot(d,y), simd_dot(d,z))
        }
    }

    /// Three mutually perpendicular datum planes, or a primary bore, shoulder
    /// plane and clocking rim. The datum order determines the coordinate system.
    static func frame(_ refs: [Reference], normal: Point) throws -> Frame {
        if refs.isEmpty {
            let f = try SketchFrame.planar(origin:.zero, normal:normal, preserving:nil)
            return Frame(datums:[],originMM:.zero,x:f.xDirection,y:f.yDirection,z:f.normal)
        }
        guard refs.count == 3, Set(refs.map(\.id)).count == 3 else {
            throw MCPFailure("Choose three distinct datum references A, B and C.")
        }
        let a = refs[0], b = refs[1], c = refs[2], z = simd_normalize(a.direction)
        let x, origin: Point
        if a.diameterMM != nil {
            guard b.diameterMM == nil, c.diameterMM != nil, abs(simd_dot(z,b.direction)) > 1 - 1e-9 else {
                throw MCPFailure("For bore A, pick shoulder B normal to its axis and a separate rim C to clock the frame.")
            }
            origin = a.centerMM + z * simd_dot(b.centerMM - a.centerMM, b.direction) / simd_dot(z,b.direction)
            let v = c.centerMM - origin
            let radial = v - z * simd_dot(z,v)
            guard simd_length(radial) > 1e-6 else { throw MCPFailure("Choose an off-axis clocking rim C.") }
            x = simd_normalize(radial)
        } else {
            guard b.diameterMM == nil, c.diameterMM == nil,
                  abs(simd_dot(z,b.direction)) < 1e-7, abs(simd_dot(z,c.direction)) < 1e-7,
                  abs(simd_dot(b.direction,c.direction)) < 1e-7 else {
                throw MCPFailure("Choose three perpendicular planes, or use a bore, shoulder and clocking rim.")
            }
            x = simd_normalize(b.direction - z * simd_dot(b.direction,z))
            let y = simd_cross(z,x)
            let ab = a.centerMM + x * (simd_dot(b.centerMM - a.centerMM,b.direction) / simd_dot(b.direction,x))
            origin = ab + y * (simd_dot(c.centerMM - ab,c.direction) / simd_dot(c.direction,y))
        }
        return Frame(datums:refs.map(\.id),originMM:origin,x:x,y:simd_cross(z,x),z:z)
    }

    struct Request: Equatable, Codable, Sendable {
        var control = Control.position
        var rim: String?
        var datums: [String] = []
        var toleranceMM = 0.1
        var offsetMM: SIMD2<Double>?
        var farOffsetMM: SIMD2<Double>?
        var readingsMM: [Double] = []
        var condition = Condition.regardless
        var limitsMM: SIMD2<Double>?
        var measuredDiameterMM: Double?
    }

    struct Report: Codable, Sendable {
        let request: Request
        let frame: Frame
        let nominalMM: Point
        let nominalDiameterMM: Double
        let deviationMM: Double?
        let bonusMM: Double
        let sizeOK: Bool?
        var allowedMM: Double { request.toleranceMM + bonusMM }
        var status: String {
            guard let deviationMM else { return "unmeasured" }
            return deviationMM <= allowedMM + 1e-10 && sizeOK != false ? "pass" : "fail"
        }
        var marginMM: Double? { deviationMM.map { allowedMM - $0 } }
    }

    static func compare(_ input: Request, rim: Reference, frame: Frame) throws -> Report {
        guard let diameter = rim.diameterMM, (0.000001...1_000).contains(input.toleranceMM),
              abs(simd_dot(frame.z,rim.direction)) > 1 - 1e-9 else {
            throw MCPFailure("Choose a rim parallel to the A plane or normal to the A axis, and a positive tolerance up to 1,000 mm.")
        }
        let points = [input.offsetMM,input.farOffsetMM].compactMap { $0 }
        guard points.allSatisfy({ max(abs($0.x),abs($0.y)) <= 1e6 && $0.x.isFinite && $0.y.isFinite }),
              input.readingsMM.allSatisfy({ abs($0) <= 1e6 }) else {
            throw MCPFailure("Use finite readings within ±1,000,000 mm.")
        }
        let deviation: Double?
        switch input.control {
        case .position, .perpendicularity:
            guard input.readingsMM.isEmpty, input.farOffsetMM == nil || input.offsetMM != nil else {
                throw MCPFailure("Supply center offsets starting with the near end. Omit indicator readings.")
            }
            if input.control == .position { deviation = points.map { simd_length($0) }.max().map { 2 * $0 } }
            else {
                guard points.count != 1 else { throw MCPFailure("Perpendicularity needs both end centers.") }
                deviation = points.count == 2 ? simd_distance(points[0], points[1]) : nil
            }
        case .circularRunout, .parallelism:
            guard points.isEmpty, input.readingsMM.isEmpty || (3...4096).contains(input.readingsMM.count) else {
                throw MCPFailure("Supply 3–4,096 indicator readings without center offsets.")
            }
            if let lo = input.readingsMM.min(), let hi = input.readingsMM.max() { deviation = hi - lo }
            else { deviation = nil }
        }
        var bonus = 0.0
        var size: Bool?
        if input.condition != .regardless {
            guard input.control == .position || input.control == .perpendicularity,
                  let d = input.measuredDiameterMM, let limits = input.limitsMM, limits.x > 0,
                  limits.y > limits.x, limits.y <= 1e6, (limits.x...limits.y).contains(diameter),
                  d > 0, d <= 1e6, deviation != nil else {
                throw MCPFailure("For MMC, supply two ordered limits containing the nominal diameter, actual size and measured center offsets.")
            }
            size = (limits.x...limits.y).contains(d)
            if size == true { bonus = input.condition == .hole ? d - limits.x : limits.y - d }
        } else if input.measuredDiameterMM != nil || input.limitsMM != nil {
            throw MCPFailure("Choose hole or shaft at MMC to use diameter readings and limits.")
        }
        return Report(request:input, frame:frame, nominalMM:frame.coordinates(rim.centerMM),
                      nominalDiameterMM:diameter, deviationMM:deviation, bonusMM:bonus, sizeOK:size)
    }

    static func evaluate(_ input: Request, scene: SolidScene, geometry: GeometryService) async throws -> Report {
        try await resolve(input, scene: scene, geometry: geometry).report
    }

    private static func resolve(_ input: Request, scene: SolidScene, geometry: GeometryService,
                                catalog: Catalog? = nil) async throws -> (report: Report, rim: Reference, datums: [Reference]) {
        let catalog = catalog ?? Catalog(scene.mesh)
        func exact(_ ref: String) async throws -> Reference {
            if let rim = catalog.rims.first(where: { $0.id == ref }) {
                let plane = try await geometry.circularEdgePlane(scene.solid,key:ref,meshOrdinal:rim.ordinal)
                let diameter = try await geometry.diameter(of:scene.solid,key:ref,source:.edge,meshOrdinal:rim.ordinal)
                return Reference(id:ref,ordinal:rim.ordinal,centerMM:plane.center,direction:plane.normal,diameterMM:diameter)
            }
            guard let face = catalog.planes.first(where:{ $0.id == ref }) else {
                throw MCPFailure("A reference changed. Refresh the planes and full circular rims in this revision.")
            }
            let p = try await geometry.plane(ofFace:ref,on:scene.solid,meshOrdinal:face.ordinal)
            return Reference(id:ref,ordinal:face.ordinal,centerMM:p.origin,direction:p.normal,diameterMM:nil)
        }
        guard let name = input.rim, catalog.rims.contains(where:{ $0.id == name }), !input.datums.contains(name),
              input.datums.isEmpty || input.datums.count == 3 else {
            throw MCPFailure("Pick a full circular rim distinct from the three optional datum references.")
        }
        var refs = [Reference]()
        for ref in input.datums { refs.append(try await exact(ref)) }
        let rim = try await exact(name)
        return (try compare(input, rim: rim, frame: frame(refs, normal: rim.direction)), rim, refs)
    }

    struct Annotation: Encodable, Sendable {
        let definition: ManufacturingDefinition
        let target: Reference
        let datums: [Reference]
        let frame: Frame
        let nominalMM: Point
        let nominalDiameterMM: Double
        let limitsMM: SIMD2<Double>
        let maximumMaterialDiameterMM: Double?
        let virtualConditionDiameterMM: Double?

        init(_ definition: ManufacturingDefinition, target: Reference, datums: [Reference], report: Report) throws {
            let limits = definition.deviationsMM + report.nominalDiameterMM
            guard limits.x > 0, limits.y <= 1e6 else {
                throw MCPFailure("Choose size deviations that keep the finished diameter positive and within 1,000,000 mm.")
            }
            self.definition = definition; self.target = target; self.datums = datums
            frame = report.frame; nominalMM = report.nominalMM; nominalDiameterMM = report.nominalDiameterMM
            limitsMM = limits
            switch definition.condition {
            case .regardless:
                maximumMaterialDiameterMM = nil; virtualConditionDiameterMM = nil
            case .hole:
                guard limits.x > definition.toleranceMM else { throw MCPFailure("The virtual hole diameter must be positive.") }
                maximumMaterialDiameterMM = limits.x; virtualConditionDiameterMM = limits.x - definition.toleranceMM
            case .shaft:
                maximumMaterialDiameterMM = limits.y; virtualConditionDiameterMM = limits.y + definition.toleranceMM
            }
        }

        /// Worst case for a coaxial hole/shaft pair. No statistical assumptions.
        func fit(with other: Annotation) throws -> Fit {
            let (hole, shaft) = definition.condition == .hole ? (self, other) : (other, self)
            guard hole.definition.condition == .hole, shaft.definition.condition == .shaft,
                  let bore = hole.virtualConditionDiameterMM, let pin = shaft.virtualConditionDiameterMM else {
                throw MCPFailure("Select one hole and one shaft, both at MMC.")
            }
            return Fit(hole: hole.definition.id, shaft: shaft.definition.id,
                       diametralClearanceMM: SIMD2(hole.limitsMM.x - shaft.limitsMM.y, hole.limitsMM.y - shaft.limitsMM.x),
                       virtualClearanceMM: bore - pin)
        }
    }

    struct Fit: Encodable, Sendable {
        let hole, shaft: CADID
        let diametralClearanceMM: SIMD2<Double>
        let virtualClearanceMM: Double
    }

    static func annotate(_ definition: ManufacturingDefinition, on scene: SolidScene, geometry: GeometryService,
                         catalog: Catalog? = nil) async throws -> Annotation {
        let mesh = scene.mesh, refs = catalog ?? Catalog(mesh)
        let rim = mesh.preferredEdgeReference(definition.rim)
        let datums = definition.datums.map { key in
            let face = mesh.preferredFaceReference(key)
            return refs.planes.contains(where: { $0.id == face }) ? face : mesh.preferredEdgeReference(key)
        }
        let input = Request(control: definition.control, rim: rim, datums: datums, toleranceMM: definition.toleranceMM)
        let resolved = try await resolve(input, scene: scene, geometry: geometry, catalog: refs)
        return try Annotation(definition, target: resolved.rim, datums: resolved.datums, report: resolved.report)
    }

    struct Package: Encodable, Sendable {
        let schema = "MacCad.PMI/1"
        let documentID: CADID
        let revision: UInt64
        let coordinates = "assembled"
        let items: [Annotation]

        func encoded() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(self)
        }

        static func resolve(_ part: PartEvaluation, using geometry: GeometryService) async throws -> Package {
            let m = part.package.manifest
            guard !m.manufacturingDefinitions.isEmpty else { throw MCPFailure("Save a 3D definition first.") }
            var items = [Annotation](), catalogs = [CADID: Catalog]()
            for entry in m.manufacturingDefinitions {
                try Task.checkCancellation()
                guard let scene = part.active[entry.bodyID].flatMap(part.assembledBody)?.scene else {
                    throw MCPFailure("Restore the body for “\(entry.name)” before exporting.")
                }
                if catalogs[entry.bodyID] == nil { catalogs[entry.bodyID] = Catalog(scene.mesh) }
                do {
                    items.append(try await annotate(entry, on: scene, geometry: geometry, catalog: catalogs[entry.bodyID]))
                } catch {
                    throw MCPFailure("Review “\(entry.name)”. \(error.localizedDescription)")
                }
            }
            return Package(documentID: m.documentId, revision: m.revision, items: items)
        }
    }
}

extension ManufacturingDefinition.Control {
    var title: String { self == .circularRunout ? "Circular runout" : rawValue.capitalized }
}

extension ManufacturingDefinition.Condition {
    var title: String {
        switch self {
        case .regardless: "Regardless of size"
        case .hole: "Hole at MMC"
        case .shaft: "Shaft at MMC"
        }
    }
}

/// Sample surface contact points by area. Test a ball end mill and a wider holder
/// swept out to clearance by translating along the spindle axis. The bounding
/// hierarchy rejects distant triangles before the capsule/triangle distance test.
struct CutterAccess: Equatable, Codable, Sendable {
    typealias P = SIMD3<Double>
    var diameterMM = 8.0
    var stickoutMM = 40.0
    var holderMM = 24.0
    var maximumTiltDegrees = 90.0
    var samples = 240
    var face: String?

    struct Contact: Codable, Sendable {
        let positionMM: P
        let normal: P
        let ordinal: UInt32
        let direction: P?
        let mode: String
    }
    struct Setup: Codable, Sendable {
        let direction: P
        let addedCoverage: Double
        let cumulativeCoverage: Double
    }
    struct Analysis: Sendable {
        let tool: CutterAccess
        let surfaceMM2: Double
        let contacts: [Contact]
        let setups: [Setup]
        let indexedCoverage, tiltedCoverage: Double
        private func area(_ mode: String) -> Double {
            surfaceMM2 * Double(contacts.count { $0.mode == mode }) / Double(contacts.count)
        }
        var blockedMM2: Double { area("blocked") }
        var uncertainMM2: Double { area("uncertain") }
        var recommendation: String {
            if uncertainMM2 > 0 { return "Check violet regions against the exact surfaces. Mesh precision cannot establish cutter clearance there." }
            if indexedCoverage == 1 { return "Try indexed machining in the suggested order. Check fixture clearance before cutting." }
            if tiltedCoverage > indexedCoverage {
                return tiltedCoverage == 1 ? "Consider 3+2 or five-axis finishing for inclined surfaces." :
                    "Try five-axis finishing for amber regions. Review red regions with a smaller tool or longer projection."
            }
            return "Review obstructed regions. Try a narrower holder, a smaller tool or a split part."
        }
    }

    private struct Triangle {
        let a, b, c: P
        init(_ mesh: DisplayMesh, _ index: Int) {
            let i = index * 3
            a = mesh.vertices[Int(mesh.indices[i])].position
            b = mesh.vertices[Int(mesh.indices[i + 1])].position
            c = mesh.vertices[Int(mesh.indices[i + 2])].position
        }
        var areaVector: P { simd_cross(b-a,c-a) }
        var area: Double { simd_length(areaVector) / 2 }

        /// Bound this facet's distance from its curved surface using the change in
        /// surface normal along each side. Flat faces and unreliable normals give zero.
        func facetError(_ mesh: DisplayMesh, _ index: Int) -> Double {
            let i = index * 3
            let na = P(mesh.vertices[Int(mesh.indices[i])].normal)
            let nb = P(mesh.vertices[Int(mesh.indices[i + 1])].normal)
            let nc = P(mesh.vertices[Int(mesh.indices[i + 2])].normal)
            let n = simd_normalize(areaVector), side = simd_dot(n,na) < 0 ? -n : n
            guard simd_dot(side,na) > 0.9, simd_dot(side,nb) > 0.9, simd_dot(side,nc) > 0.9 else { return 0 }
            let ab: Double = simd_dot(b-a,nb-na), bc: Double = simd_dot(c-b,nc-nb), ca: Double = simd_dot(a-c,na-nc)
            // Display meshes use a 0.1 mm linear deflection.
            return min(max(abs(ab),abs(bc),abs(ca)) / 6,0.1)
        }

        func intersects(_ from: P, _ to: P, radius: Double) -> Bool {
            let n = areaVector
            let n2 = simd_length_squared(n)
            guard n2 > 1e-30 else { return false }
            let f = simd_dot(n,from-a), t = simd_dot(n,to-a)
            let r2 = radius * radius
            if f * t > 0, min(f*f,t*t) > n2*r2 { return false }
            // At the nearest point to the supporting plane, the orthogonal
            // projection lies inside exactly when these edge tests agree.
            let d = to - from
            let closest = f == t ? from : from + d * min(1,max(0,f / (f - t)))
            if simd_dot(simd_cross(b-a,closest-a),n) >= 0,
               simd_dot(simd_cross(c-b,closest-b),n) >= 0,
               simd_dot(simd_cross(a-c,closest-c),n) >= 0 { return true }
            func near(_ start: P, _ end: P) -> Bool {
                let edge = end-start, w = from-start
                let dd = simd_dot(d,d), ee = simd_dot(edge,edge), de = simd_dot(d,edge)
                let wd = simd_dot(w,d), we = simd_dot(w,edge)
                let denom = dd*ee - de*de
                func clamp(_ value: Double) -> Double { max(0,min(1,value)) }
                var u = denom > dd*ee*1e-15 ? clamp((de*we - ee*wd)/denom) : 0
                let v = clamp((de*u+we)/ee)
                u = clamp((de*v-wd)/dd)
                return simd_length_squared(w + d*u - edge*v) < r2
            }
            return near(a,b) || near(b,c) || near(c,a)
        }
    }

    // On a cylindrical wall the ball can touch the smooth surface while cutting
    // through its polygonal chords. Match an analytic rim to the wall before
    // correcting the contact. A similar radius on another axis is insufficient.
    private struct Cylinder {
        let rim: DisplayMesh.CircularEdge
        let face: UInt32
        let inward: Bool

        func radial(_ point: P) -> P {
            let offset = point - rim.center
            return offset - rim.normal * simd_dot(offset, rim.normal)
        }

        func matches(_ triangle: Triangle) -> Bool {
            for p in [triangle.a, triangle.b, triangle.c] {
                if abs(simd_length(radial(p)) - rim.radius) > 1e-7 { return false }
            }
            return true
        }

        // A fitting ball starts inside every supporting half-space of a bore.
        // It stays clear of this patch if it recedes from all its tangents.
        // For an outside wall the contact tangent alone separates the ball.
        func recedes(from triangle: Triangle, on mesh: DisplayMesh, ordinal: Int,
                     along travel: P, radius: Double, budget: inout Int) -> Bool {
            let key = mesh.faceKeys[ordinal]
            if !inward { return key == face && matches(triangle) }
            guard radius <= rim.radius,
                  simd_dot(travel, radial(triangle.a)) <= 1e-10,
                  simd_dot(travel, radial(triangle.b)) <= 1e-10,
                  simd_dot(travel, radial(triangle.c)) <= 1e-10 else { return false }
            if key == face { return matches(triangle) }
            // An end face shares the bore's chord. Only correct the sliver
            // between that chord and the arc for a verified, exterior cap.
            guard mesh.planarFaceKeys.contains(key),
                  abs(simd_dot(simd_normalize(triangle.areaVector),rim.normal)) > 1 - 1e-12 else { return false }
            let vertices = [triangle.a, triangle.b, triangle.c]
            let edge = vertices.filter { abs(simd_length(radial($0)) - rim.radius) < 1e-7 }
            guard edge.count == 2, let outer = vertices.first(where: { !edge.contains($0) }) else { return false }
            let mid = (edge[0]+edge[1])/2, axis = radial(mid)
            guard simd_dot(outer-mid,axis) > 0 else { return false }
            let planes = CutterAccess.bounds(from: mid, to: mid, radius: 1e-7)
            var shared = false
            mesh.pickIndex.triangles.forEach(overlapping:planes) { i in
                guard !shared, budget > 0, mesh.faceKeys[i] == face else { return }
                budget -= 1
                let other = Triangle(mesh,i)
                let wall = [other.a, other.b, other.c]
                shared = edge.allSatisfy { p in wall.contains { simd_distance_squared(p,$0) < 1e-14 } }
            }
            return shared
        }
    }

    private static func bounds(from: P, to: P, radius: Double) -> [SIMD4<Double>] {
        let rise = P(repeating:radius)
        let lo = simd_min(from,to) - rise, hi = simd_max(from,to) + rise
        return [SIMD4(1,0,0,-lo.x), SIMD4(-1,0,0,hi.x),
                SIMD4(0,1,0,-lo.y), SIMD4(0,-1,0,hi.y),
                SIMD4(0,0,1,-lo.z), SIMD4(0,0,-1,hi.z)]
    }

    private enum Clearance { case clear, uncertain, blocked }

    private func clearance(_ mesh: DisplayMesh, from: P, to: P, radius: Double,
                           contactError: Double? = nil, cylinder: Cylinder? = nil, budget: inout Int) throws -> Clearance {
        guard simd_length_squared(to-from) > 1e-16 else { return .clear }
        let planes = Self.bounds(from: from, to: to, radius: radius)
        var result = Clearance.clear
        mesh.pickIndex.triangles.forEach(overlapping:planes) { ordinal in
            guard result != .blocked, budget > 0 else { return }
            budget -= 1
            let triangle = Triangle(mesh,ordinal)
            guard triangle.intersects(from,to,radius:radius) else { return }
            if let cylinder, cylinder.recedes(from: triangle, on: mesh, ordinal: ordinal,
                                               along: to-from, radius: radius, budget: &budget) { return }
            if let contactError {
                let allowance = min(contactError + triangle.facetError(mesh,ordinal),radius / 2)
                if allowance > 0, !triangle.intersects(from,to,radius:radius-allowance) {
                    result = .uncertain
                    return
                }
            }
            result = .blocked
        }
        guard budget > 0 else { throw MCPFailure("The cutter sweep reached its triangle budget. Choose one face or fewer samples.") }
        return result
    }

    func analyze(scene: SolidScene) async throws -> Analysis {
        try await MacCadMCP.runDetached { try solve(scene) }
    }

    private func solve(_ scene: SolidScene) throws -> Analysis {
        guard (0.01...1000).contains(diameterMM), (diameterMM...5000).contains(holderMM),
              (diameterMM...5000).contains(stickoutMM), (24...1200).contains(samples),
              (0...90).contains(maximumTiltDegrees) else {
            throw MCPFailure("Use 24–1,200 samples, 0–90° tilt, Ø0.01–1,000 mm and holder diameter and projection between the cutter diameter and 5,000 mm.")
        }
        let mesh = scene.mesh
        let faceKey = face.flatMap { ref in mesh.faceReferences.first { $0.value == ref }?.key }
        guard face == nil || faceKey != nil else { throw MCPFailure("Choose a current face on this body.") }
        guard mesh.pickIndex.bounds.intersects([]) else { throw MCPFailure("The selected mesh lacks a clearance index.") }
        func included(_ i: Int) -> Bool { faceKey == nil || mesh.faceKeys[i] == faceKey }
        var area = 0.0
        for i in mesh.faceKeys.indices where included(i) { area += Triangle(mesh,i).area }
        guard area > 1e-12 else { throw MCPFailure("No sampleable surface on this selection.") }
        let axes: [P] = [P(0,0,1),P(0,0,-1),P(1,0,0),P(-1,0,0),P(0,1,0),P(0,-1,0)]
        let radius = diameterMM / 2, holderRadius = holderMM / 2
        let tilt = maximumTiltDegrees * .pi / 180
        let minimumDot = max(0.000001,cos(tilt) - 1e-12)
        let slopeLimit = min(tan(tilt),0.5)
        let exit = simd_length(scene.properties.maximum - scene.properties.minimum) + diameterMM + holderMM
        var contacts = [Contact]()
        var cylinders = [UInt32: Cylinder]()
        var checkedCylinders = Set<UInt32>()
        var covered = Array(repeating:Set<Int>(), count:axes.count)
        var cumulative = 0.0, index = 0, budget = 8_000_000
        for sample in 0..<samples {
            try Task.checkCancellation()
            let target = area * (Double(sample) + 0.5) / Double(samples)
            while index < mesh.faceKeys.count {
                if included(index) {
                    let increment = Triangle(mesh,index).area
                    if cumulative + increment > target { break }
                    cumulative += increment
                }
                index += 1
            }
            guard index < mesh.faceKeys.count else { throw MCPFailure("Unable to distribute cutter samples on this mesh.") }
            let triangle = Triangle(mesh,index)
            // A deterministic low-discrepancy pair avoids repeatedly probing the
            // centroid of a large planar triangle.
            let t = Double(sample+1)
            let u = sqrt((t*0.754877666).truncatingRemainder(dividingBy:1))
            let v = (t*0.569840291).truncatingRemainder(dividingBy:1)
            var point = triangle.a*(1-u) + triangle.b*(u*(1-v)) + triangle.c*(u*v)
            let orientation = mesh.vertices[Int(mesh.indices[index*3])].normal
            var normal = simd_normalize(triangle.areaVector)
            if simd_dot(normal,P(orientation)) < 0 { normal = -normal }
            let contactError = triangle.facetError(mesh,index)
            // Keep the sampled point and tangent on the same surface. Using
            // a blended normal at a point on a flat facet creates a false hit.
            let key = mesh.faceKeys[index]
            if mesh.cylindricalFaceKeys.contains(key), checkedCylinders.insert(key).inserted {
                for rim in mesh.circularEdges {
                    let delta = triangle.a - rim.center
                    let radial = delta - rim.normal * simd_dot(delta,rim.normal)
                    guard abs(simd_length(radial) - rim.radius) <= 1e-7 else { continue }
                    let alignment = simd_dot(simd_normalize(radial),P(orientation))
                    guard abs(alignment) > 0.999999 else { continue }
                    let candidate = Cylinder(rim: rim, face: key, inward: alignment < 0)
                    guard candidate.matches(triangle) else { continue }
                    cylinders[key] = candidate
                    break
                }
            }
            let cylinder = cylinders[key].flatMap { $0.matches(triangle) ? $0 : nil }
            if let cylinder {
                let radial = cylinder.radial(point), unit = simd_normalize(radial)
                point += unit * cylinder.rim.radius - radial
                normal = cylinder.inward ? -unit : unit
            }
            let center = point + normal * radius
            var uncertain = false
            func accessible(_ direction: P) throws -> Bool {
                // Holder capsule begins with its lower pole at the stickout plane.
                let start = stickoutMM - radius + holderRadius
                let end = center + direction * exit
                let cutter = try clearance(mesh,from:center,to:end,radius:radius-1e-7,
                                           contactError:contactError,cylinder:cylinder,budget:&budget)
                guard cutter != .blocked else { return false }
                if start < exit, try clearance(mesh,from:center + direction*start,to:end,radius:holderRadius-1e-7,budget:&budget) == .blocked {
                    return false
                }
                if cutter == .uncertain { uncertain = true; return false }
                return true
            }
            var preferred: P?
            for (k,axis) in axes.enumerated() where simd_dot(axis,normal) >= minimumDot {
                if try accessible(axis) {
                    covered[k].insert(sample)
                    if preferred == nil || simd_dot(axis,normal) > simd_dot(preferred ?? .zero,normal) { preferred = axis }
                }
            }
            var mode = "indexed"
            if preferred == nil {
                mode = "blocked"
                let tangent = simd_normalize(simd_cross(normal,abs(normal.z) < 0.8 ? axes[0] : axes[2]))
                let bitangent = simd_cross(normal,tangent)
                for slope in [P.zero,tangent,-tangent,bitangent,-bitangent] {
                    let candidate = simd_normalize(normal + slope*slopeLimit)
                    if try accessible(candidate) { preferred = candidate; mode = "tilted"; break }
                }
            }
            if preferred == nil, uncertain { mode = "uncertain" }
            contacts.append(.init(positionMM:mesh.worldPoint(point),normal:normal,ordinal:key,direction:preferred,mode:mode))
        }
        var uncovered = Set(contacts.indices), setups = [Setup]()
        while let best = covered.indices.max(by: { covered[$0].count < covered[$1].count }), !covered[best].isEmpty {
            let gain = covered[best].count
            uncovered.subtract(covered[best])
            setups.append(.init(direction:axes[best],addedCoverage:Double(gain)/Double(samples),
                                cumulativeCoverage:Double(samples-uncovered.count)/Double(samples)))
            for k in covered.indices { covered[k].formIntersection(uncovered) }
        }
        let tilted = contacts.filter { $0.direction != nil }.count
        return Analysis(tool:self,surfaceMM2:area,contacts:contacts,setups:setups,
                        indexedCoverage:Double(samples-uncovered.count)/Double(samples),tiltedCoverage:Double(tilted)/Double(samples))
    }
}

// MOD-113. Recover actual cylindrical lands from assembled OCCT circles.
// A diameter alone cannot prove engagement or account for an offset axis.
enum JournalReview {
    typealias V = SIMD3<Double>
    struct Land: Sendable {
        var base, axis: V
        var length, diameter: Double
        var inward: Bool
    }

    struct Limits: Codable, Sendable {
        var pin: CADID
        var sleeve: CADID
        var pinToleranceMM, boreToleranceMM, positionMM, minimumEngagementMM, maximumPlayMM: Double
    }

    struct Result: Encodable, Sendable {
        let limits: Limits
        let pinMM, boreMM, offsetMM, engagementMM, minimumRadialMM, maximumRadialMM: Double
        let issues: [String]
        let suggestedBoreMM: Double?
    }

    static func lands(_ mesh: DisplayMesh) -> [Land] {
        guard !mesh.cylindricalFaceKeys.isEmpty else { return [] }
        let rims = PrecisionInspection.Catalog.completeRims(mesh)
        var faces = [UInt32:[Int]]()
        for (i,k) in mesh.faceKeys.enumerated() where mesh.cylindricalFaceKeys.contains(k) {
            for j in 0..<3 { faces[k,default:[]].append(Int(mesh.indices[i*3+j])) }
        }
        var results = [Land]()
        for key in faces.keys.sorted() {
            guard let vertices = faces[key], let first = vertices.first else { continue }
            let p = mesh.worldPoint(mesh.vertices[first].position)
            let n = V(mesh.vertices[first].normal)
            for rim in rims {
                guard let d = rim.diameterMM else { continue }
                let z = simd_normalize(rim.direction), o = rim.centerMM
                let radial = p-o-z*simd_dot(p-o,z)
                guard abs(simd_length(radial)-d/2) < 1e-5, abs(simd_dot(n,z)) < 0.001,
                      abs(simd_dot(n,radial)) > d*0.49 else { continue }
                var low = Double.infinity, high = -Double.infinity, valid = true
                for j in vertices {
                    let v = mesh.worldPoint(mesh.vertices[j].position)-o
                    let t = simd_dot(v,z)
                    if abs(simd_length(v-z*t)-d/2) > 1e-5 { valid = false; break }
                    low = min(low,t); high = max(high,t)
                }
                guard valid, high-low > 1e-6, [low,high].allSatisfy({ t in
                    rims.contains { r in
                        abs((r.diameterMM ?? 0)-d) < 1e-5 && simd_distance(r.centerMM,o+z*t) < 1e-5 &&
                        abs(simd_dot(r.direction,z)) > 0.999999
                    }
                }) else { continue }
                results.append(.init(base:o+z*low,axis:z,length:high-low,diameter:d,inward:simd_dot(n,radial)<0))
                break
            }
        }
        return results
    }

    /// Share geometry across tolerance cases, never across model revisions.
    static func inspect(_ requests: [Limits], bodies: [EvaluatedBody]) throws -> [Result] {
        var cache = [CADID:[Land]]()
        return try requests.map { limits in
            try Task.checkCancellation()
            return try inspect(limits) { id in
                if let cached = cache[id] { return cached }
                guard let body = bodies.first(where:{ $0.id == id }) else { return nil }
                let measured = lands(body.scene.mesh)
                cache[id] = measured
                return measured
            }
        }
    }

    static func inspect(_ limits: Limits, bodies: [EvaluatedBody]) throws -> Result {
        try inspect(limits) { id in
            bodies.first(where:{ $0.id == id }).map { lands($0.scene.mesh) }
        }
    }

    private static func inspect(_ limits: Limits, resolve: (CADID) -> [Land]?) throws -> Result {
        guard limits.pin != limits.sleeve,
              [limits.pinToleranceMM,limits.boreToleranceMM,limits.positionMM,limits.minimumEngagementMM,limits.maximumPlayMM]
                .allSatisfy({ (0...10000).contains($0) }),
              let a = resolve(limits.pin), let b = resolve(limits.sleeve) else {
            throw MCPFailure("Choose a separate pin and sleeve and nonnegative limits in millimeters.")
        }
        let outside = a.filter { !$0.inward }
        let holes = b.filter(\.inward)
        var best: (Land,Land,Double,Double)?
        for pin in outside {
            for hole in holes {
                let z = pin.axis, delta = hole.base-pin.base
                guard simd_length(simd_cross(z,hole.axis)) < 1e-8 else { continue }
                let x = simd_dot(z,delta), y = x + simd_dot(z,hole.axis)*hole.length
                let length = min(pin.length,max(x,y))-max(0,min(x,y))
                let offset = simd_length(delta-z*x)
                guard length > 1e-6, offset < (hole.diameter+pin.diameter)/2 else { continue }
                if let (_,_,previous,dist) = best, length < previous-1e-6 || (abs(length-previous)<1e-6 && offset >= dist) {
                    continue
                }
                best = (pin,hole,length,offset)
            }
        }
        guard let (pin,hole,engagement,offset) = best else {
            throw MCPFailure("No engaged parallel pin and bore with complete circular rims. Check alignment, seating and body order.")
        }
        return try check(limits,pin:pin.diameter,bore:hole.diameter,engagement:engagement,offset:offset)
    }

    static func check(_ limits: Limits, pin: Double, bore: Double, engagement: Double, offset: Double) throws -> Result {
        guard pin > limits.pinToleranceMM, bore > limits.boreToleranceMM else { throw MCPFailure("Size limits must leave positive diameters.") }
        let loss = (limits.pinToleranceMM + limits.boreToleranceMM)/2 + offset + limits.positionMM
        let nominal = (bore-pin)/2, low = nominal-loss, high = nominal+loss
        var issues = [String]()
        if low < -1e-7 { issues.append("Worst-case interference. Increase the bore or tighten position and size limits.") }
        if high > limits.maximumPlayMM+1e-7 { issues.append("High-side radial play exceeds the requested limit.") }
        if engagement < limits.minimumEngagementMM-1e-7 { issues.append("Insufficient engagement. Extend the bearing land or reseat the sleeve.") }
        let adjust = low < -1e-7 || high > limits.maximumPlayMM+1e-7
        let feasible = 2*loss <= limits.maximumPlayMM+1e-7
        if adjust && !feasible { issues.append("No nominal bore can meet both limits at this tolerance budget.") }
        return .init(limits:limits,pinMM:pin,boreMM:bore,offsetMM:offset,engagementMM:engagement,
                     minimumRadialMM:low,maximumRadialMM:high,issues:issues,
                     suggestedBoreMM:adjust && feasible ? pin+limits.maximumPlayMM : nil)
    }
}

/// MOD-115. Compare evaluated occurrences, including pose changes. Emit review
/// targets from both revisions so removed features and sheets remain visible.
struct ShopImpact: Encodable, Sendable {
    let body: CADID
    let name: String
    let beforeVolumeMM3, afterVolumeMM3: Double?
    let operations, inspection: [String]
    let shopDrawing, assemblyDrawing, checkHolding: Bool
    let beforeDiametersMM, afterDiametersMM: [Double]

    static func changes(from a: PartEvaluation, to b: PartEvaluation) -> [ShopImpact] {
        let before = Dictionary(uniqueKeysWithValues:a.assembledBodies.map { ($0.id,$0.scene) })
        let after = Dictionary(uniqueKeysWithValues:b.assembledBodies.map { ($0.id,$0.scene) })
        let docs = [b.package.manifest,a.package.manifest]
        var names = [CADID:String](), steps = [CADID:Set<String>](), inspections = [CADID:Set<String>]()
        var sheets = Set<CADID>(), holding = Set<CADID>()
        for m in docs.reversed() {
            for body in m.bodies { names[body.id] = body.name }
            for f in m.features where f.enabled {
                for o in f.outputs { steps[o.bodyId,default:[]].insert(f.name) }
            }
            for d in m.manufacturingDefinitions { inspections[d.bodyID,default:[]].insert(d.name) }
            sheets.formUnion(m.shopDrawings.map(\.bodyID))
            if let job = m.factory {
                holding.insert(job.body)
                for op in job.operations {
                    steps[job.body,default:[]].insert(op.name)
                    for i in op.interfaces ?? [] {
                        holding.insert(i.first)
                        steps[i.first,default:[]].insert(op.name)
                        if let other = i.second {
                            holding.insert(other)
                            steps[other,default:[]].insert(op.name)
                        }
                    }
                }
            }
        }
        func same(_ x: DisplayMesh, _ y: DisplayMesh) -> Bool {
            if x.id == y.id { return true }
            guard x.vertices.count == y.vertices.count, x.indices == y.indices else { return false }
            return zip(x.vertices,y.vertices).allSatisfy {
                simd_distance(x.worldPoint($0.position),y.worldPoint($1.position)) < 1e-7
            }
        }
        func diameters(_ scene: SolidScene?) -> [Double] {
            guard let scene else { return [] }
            return Set(PrecisionInspection.Catalog.completeRims(scene.mesh).compactMap(\.diameterMM)).sorted()
        }
        return Set(before.keys).union(after.keys).sorted().compactMap { id in
            let x = before[id], y = after[id]
            if let x, let y, abs(x.properties.volume-y.properties.volume) < 1e-8, same(x.mesh,y.mesh) { return nil }
            return ShopImpact(body:id,name:names[id] ?? id.description,
                              beforeVolumeMM3:x?.properties.volume,afterVolumeMM3:y?.properties.volume,
                              operations:(steps[id] ?? []).sorted(),inspection:(inspections[id] ?? []).sorted(),
                              shopDrawing:sheets.contains(id),assemblyDrawing:docs.contains { $0.assemblyDrawing != nil },
                              checkHolding:holding.contains(id),beforeDiametersMM:diameters(x),afterDiametersMM:diameters(y))
        }
    }
}
