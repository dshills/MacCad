import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Fit a world-space sculpt to an existing, independent Bézier wall. Only
/// its four interior heights are free. All twelve rim controls stay exact,
/// including between tessellation vertices, and the back follows at depth.
enum MacPolySculpt {
    struct Mask: Codable, Sendable {
        let axis: [Double]
        let weights: [Double]
        // Normalized contributions in local (u,v) order: LL, LR, UL, UR.
        let basis: [Double]
        let limitMM: Double
    }

    struct Report: Codable, Sendable {
        let samples: Int
        let rmsMM, maxMM, peakLiftMM: Double
    }

    struct Fit: Sendable {
        let featureID: CADID
        let design: SurfaceDesign
        let report: Report
    }

    private typealias Point = SIMD3<Double>
    private typealias Basis = SIMD4<Double>
    private static let interior = [5, 6, 9, 10]
    private static let limit = 5.0
    // Allow a float mesh round trip in the artist's editor. A loose fit
    // tolerance must never override protection of the interface.
    private static let epsilon = 0.0001

    static func supports(body: CADID, in part: PartEvaluation) -> Bool {
        (try? Domain(body: body, in: part)) != nil
    }

    static func mask(body: CADID, in part: PartEvaluation, positions: [Double]) throws -> Mask {
        let domain = try Domain(body: body, in: part)
        try domain.checkSource(positions)
        let axis = domain.axis
        // The sum of the four interior weights is 9u(1-u)v(1-v).
        // Normalize at the center so the handle has millimeter units.
        let weights = domain.basis.map { min(1, $0.sum() * 16 / 9) }
        var basis = [Double]()
        basis.reserveCapacity(domain.basis.count * 4)
        for row in domain.basis {
            let scaled = row * (16.0 / 9.0)
            basis.append(contentsOf: [scaled.x, scaled.z, scaled.y, scaled.w])
        }
        return Mask(axis: [axis.x, axis.y, axis.z], weights: weights, basis: basis, limitMM: limit)
    }

    static func fit(body: CADID, in part: PartEvaluation, positions: [Double], indices: [Int],
                    changed: [Double], toleranceMM: Double = 0.25) throws -> Fit {
        let domain = try Domain(body: body, in: part)
        try domain.checkSource(positions)
        guard changed.count == positions.count, indices.elementsEqual(domain.mesh.indices, by: { $0 == Int($1) }) else {
            throw SketchError.invalid("Keep the original mesh topology and vertex order when sculpting.")
        }
        guard toleranceMM.isFinite, toleranceMM > 0 else {
            throw SketchError.invalid("Use a positive sculpt fit tolerance in millimeters.")
        }
        var rhs = Basis.zero
        var samples = 0
        for i in domain.basis.indices {
            let delta = point(changed, i) - point(positions, i)
            let length = simd_length(delta)
            guard length.isFinite, length <= limit + epsilon else {
                throw SketchError.invalid("Keep sculpt displacement within ±5 mm.")
            }
            let b = domain.basis[i]
            guard b != .zero else {
                guard length <= epsilon else {
                    throw SketchError.invalid("Leave the mounting rim, sides and back untouched. Sculpt only the front of the panel.")
                }
                continue
            }
            let lift = simd_dot(delta, domain.axis)
            guard simd_length(delta - domain.axis * lift) <= epsilon else {
                throw SketchError.invalid("Move the panel along its sculpt axis. Sideways edits would shift the mounting interface.")
            }
            rhs += b * (lift + domain.offsets[i])
            samples += 1
        }
        let correction = domain.inverse * rhs
        // This bound holds over the whole patch, even between samples.
        guard simd_abs(correction).max() * (9.0 / 16.0) <= limit + epsilon else {
            throw SketchError.invalid("The fitted panel could exceed 5 mm between samples. Reduce the sculpt.")
        }
        var design = domain.design
        for (index, pole) in interior.enumerated() {
            design.patches[0].heights[pole] += correction[index]
        }
        try design.validate()
        var squares = 0.0, maximum = 0.0, peak = 0.0
        for i in domain.basis.indices where domain.basis[i] != .zero {
            let lift = simd_dot(domain.basis[i], correction)
            let rebuilt = point(positions, i) + domain.axis * (lift - domain.offsets[i])
            let error = simd_distance(rebuilt, point(changed, i))
            squares += error * error
            maximum = max(maximum, error)
            peak = max(peak, abs(lift))
        }
        guard maximum <= toleranceMM else {
            throw SketchError.invalid("The largest sculpt residual is \(maximum.formatted(.number.precision(.significantDigits(3)))) mm. Smooth the edit or review the fit tolerance.")
        }
        guard peak > epsilon else { throw SketchError.invalid("No measurable sculpt was found on the front of this panel.") }
        let report = Report(samples: samples, rmsMM: sqrt(squares / Double(samples)), maxMM: maximum, peakLiftMM: peak)
        return Fit(featureID: domain.featureID, design: design, report: report)
    }

    private static func point(_ positions: [Double], _ i: Int) -> Point {
        Point(positions[i*3], positions[i*3+1], positions[i*3+2])
    }

    private struct Domain {
        let featureID: CADID
        let design: SurfaceDesign
        let mesh: DisplayMesh
        let axis: Point
        let basis: [Basis]
        /// Signed distance from each source sample to its exact source
        /// surface. Fit and report errors against the rebuilt polynomial.
        let offsets: [Double]
        let inverse: simd_double4x4

        init(body: CADID, in part: PartEvaluation) throws {
            guard let version = part.active[body], part.states[version.featureId] == .valid,
                  part.versions[version]?.scene.mesh.freeformFaceKeys.isEmpty == false,
                  let feature = part.package.manifest.features.first(where: { $0.id == version.featureId }),
                  feature.enabled, feature.inputs.isEmpty, feature.expressions.isEmpty,
                  feature.assemblySource == nil, feature.instanceFamily == nil, feature.contextAnchor == nil,
                  case .spatial(.surface(let panel)) = feature.parameters,
                  panel.cage == nil, panel.wing == nil, panel.endDepths == nil,
                  panel.patches.count == 1, !panel.patches[0].fill, panel.patches[0].offsets == nil,
                  panel.trimU == [0,1], panel.trimV == [0,1],
                  let mesh = part.assembledBody(version)?.scene.mesh else {
                throw SketchError.invalid("Choose an independent, untrimmed single Bézier Surface with constant depth, no offsets and no parameter drives.")
            }
            try panel.validate()
            let pose = part.resolvedPlacement(for: version)
            let origin = pose.point(panel.origin)
            let x = pose.rotation.act(panel.axisU), y = pose.rotation.act(panel.axisV)
            let normal = simd_normalize(simd_cross(x, y))
            let heights = panel.patches[0].heights
            var matrix = simd_double4x4(diagonal: .zero)
            var basis: [Basis] = []
            var offsets = [Double](repeating: 0, count: mesh.vertices.count)
            basis.reserveCapacity(mesh.vertices.count)
            for (index, vertex) in mesh.vertices.enumerated() {
                let p = mesh.worldPoint(vertex.position) - origin
                let u = simd_dot(p, x) / panel.width, v = simd_dot(p, y) / panel.height
                guard min(u, v, 1-u, 1-v) > 1e-7 else {
                    basis.append(.zero)
                    continue
                }
                let bu = Self.bernstein(u), bv = Self.bernstein(v)
                var height = 0.0
                for i in 0..<4 {
                    height += bu[i] * simd_dot(Basis(heights[(4*i)..<(4*i+4)]), bv)
                }
                let offset = simd_dot(p, normal) - height
                guard abs(offset) <= epsilon else {
                    basis.append(.zero)
                    continue
                }
                offsets[index] = offset
                let row = Basis(bu[1]*bv[1], bu[1]*bv[2], bu[2]*bv[1], bu[2]*bv[2])
                basis.append(row)
                for column in 0..<4 { matrix[column] += row * row[column] }
            }
            // Refuse flat or coarsely sampled walls that cannot distinguish
            // the four controls. Test relative to the data's natural scale.
            let scale = max(matrix[0].x, matrix[1].y, matrix[2].z, matrix[3].w)
            guard scale > 1e-8, matrix.determinant > 1e-9 * pow(scale, 4) else {
                throw SketchError.invalid("Choose a curved panel with more interior mesh samples for a reliable sculpt fit.")
            }
            self.featureID = feature.id
            self.design = panel
            self.mesh = mesh
            self.axis = normal
            self.basis = basis
            self.offsets = offsets
            self.inverse = matrix.inverse
        }

        func checkSource(_ source: [Double]) throws {
            guard source.count == mesh.vertices.count * 3,
                  mesh.vertices.indices.allSatisfy({ point(source, $0) == mesh.worldPoint(mesh.vertices[$0].position) }) else {
                throw SketchError.invalid("The linked mesh no longer matches this panel. Refresh Live Link before sculpting.")
            }
        }

        private static func bernstein(_ t: Double) -> Basis {
            let s = 1-t
            return Basis(s*s*s, 3*t*s*s, 3*t*t*s, t*t*t)
        }
    }
}
