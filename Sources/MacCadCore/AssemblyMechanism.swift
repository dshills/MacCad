import Foundation
@_spi(Spatial) import MacCadSketch
import simd

/// A mechanism is a simultaneous set of rigid transforms, independent of the
/// tree of face mates. Anchors are expressed in the authored assembly frame.
public struct AssemblyMechanism: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>

    public struct Pose: Codable, Equatable, Sendable {
        public var translation: Point
        public var rotation: SIMD4<Double> // quaternion XYZW

        public init(_ value: AssemblyRigidPose) {
            translation = value.translation
            rotation = value.rotation.vector
        }
        public var placement: AssemblyRigidPose {
            .init(rotation: simd_normalize(simd_quatd(vector:rotation)), translation:translation)
        }
    }

    public struct Group: Codable, Equatable, Sendable {
        public var name: String
        public var bodies: [CADID]
        public var pose: Pose?
        public init(name:String, bodies:[CADID], pose:Pose? = nil) {
            self.name = name; self.bodies = bodies; self.pose = pose
        }
    }

    public struct Anchor: Codable, Equatable, Sendable {
        public var body: CADID?
        public var point: Point
        public var axis: Point?
        public init(body:CADID? = nil, point:Point, axis:Point? = nil) {
            self.body = body; self.point = point; self.axis = axis
        }
    }

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case spherical, universal, hinge, distance, fixed, slider, parallel, offset
        public var usesAxis: Bool { [.universal,.hinge,.slider,.parallel,.offset].contains(self) }
        public var usesValue: Bool { self == .distance || self == .offset }
    }

    public struct Constraint: Codable, Equatable, Sendable {
        public var kind: Kind
        public var a, b: Anchor
        public var value: Double?
        public init(kind:Kind, a:Anchor, b:Anchor, value:Double? = nil) {
            self.kind = kind; self.a = a; self.b = b; self.value = value
        }
    }

    public struct Drag: Codable, Equatable, Sendable {
        public var body: CADID
        public var point, to: Point
        public init(body:CADID, point:Point, to:Point) {
            self.body = body; self.point = point; self.to = to
        }
    }

    public struct Solution: Sendable {
        public let mechanism: AssemblyMechanism
        public let rank, degreesOfFreedom, iterations: Int
        /// Number of independent instantaneous twists for each moving group.
        public let mobility: [Int]
        /// One-based rows that add no independent conditions.
        public let redundant: [Int]
        public let maxResidual: Double
        public let dragPoint: Point?
        public var placements: [CADID:AssemblyRigidPose] {
            var result = [CADID:AssemblyRigidPose]()
            for group in mechanism.groups {
                for id in group.bodies { result[id] = group.pose?.placement ?? .identity }
            }
            return result
        }
    }

    public var groups: [Group]
    public var constraints: [Constraint]
    public var study: LinkageStudy?
    public init(groups:[Group], constraints:[Constraint], study:LinkageStudy? = nil) {
        self.study = study
        self.groups = groups; self.constraints = constraints
    }
    public var members: Set<CADID> { Set(groups.flatMap(\.bodies)) }

    public func validate() throws {
        guard (1...32).contains(groups.count), constraints.count <= 128 else {
            throw SketchError.invalid("Use 1–32 moving groups and up to 128 mechanism constraints.")
        }
        var owners = [CADID:Int]()
        for (i,group) in groups.enumerated() {
            guard !group.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, group.name.count <= 128,
                  !group.bodies.isEmpty else { throw SketchError.invalid("Give group \(i+1) a name and at least one body.") }
            for id in group.bodies {
                guard owners.updateValue(i,forKey:id) == nil else {
                    throw SketchError.invalid("A rigid body can belong to only one group. Check \(group.name).")
                }
            }
            if let pose = group.pose {
                guard simd_length(pose.translation) < 1e6, abs(simd_length(pose.rotation)-1) < 1e-6 else {
                    throw SketchError.invalid("Use a unit quaternion and finite position for \(group.name).")
                }
            }
        }
        for (i,rule) in constraints.enumerated() {
            let label = "#\(i+1) \(rule.kind.rawValue)"
            for anchor in [rule.a, rule.b] {
                guard simd_length(anchor.point) < 1e6,
                      anchor.body.map({owners[$0] != nil}) ?? true,
                      anchor.axis.map({ simd_length($0) > 1e-9 && simd_length($0) < 1e6 }) ?? true else {
                    throw SketchError.invalid("Check the body, anchor position and axis in \(label).")
                }
            }
            guard rule.a.body.flatMap({owners[$0]}) != rule.b.body.flatMap({owners[$0]}) else {
                throw SketchError.invalid("\(label) needs different groups or one anchor on ground.")
            }
            if rule.kind.usesAxis {
                guard rule.a.axis != nil, rule.b.axis != nil || [.slider,.offset].contains(rule.kind) else {
                    throw SketchError.invalid("Supply each required axis in \(label).")
                }
            }
            guard (rule.value != nil) == rule.kind.usesValue, abs(rule.value ?? 0) < 1e6,
                  rule.kind != .distance || (rule.value ?? 0) > 1e-7 else {
                throw SketchError.invalid("Check the dimension in \(label). Use Spherical for zero separation.")
            }
        }
        try study?.validate(in:self)
    }

    public func solve(drag:Drag? = nil) throws -> Solution {
        try validate()
        if let drag {
            guard members.contains(drag.body), simd_length(drag.point) < 1e6, simd_length(drag.to) < 1e6 else {
                throw SketchError.invalid("Choose a moving body, a valid handle and a finite target.")
            }
        }
        return try MechanismSystem(self).solve(drag)
    }
}

struct MechanismSystem {
    typealias Point = AssemblyMechanism.Point
    typealias Pose = AssemblyRigidPose
    typealias Drag = AssemblyMechanism.Drag
    let model: AssemblyMechanism
    let owner: [CADID:Int]
    let pivots: [Point]
    let scales: [Double]
    let basis: [Point] = [[1,0,0],[0,1,0],[0,0,1]]
    var columns: Int { 6*model.groups.count }

    init(_ model:AssemblyMechanism) {
        self.model = model
        var owners = [CADID:Int]()
        for (i,g) in model.groups.enumerated() { for id in g.bodies { owners[id] = i } }
        owner = owners
        var points = Array(repeating:[Point](),count:model.groups.count)
        for c in model.constraints {
            for a in [c.a,c.b] {
                if let id = a.body, let i = owners[id] { points[i].append(a.point) }
            }
        }
        let centers = points.map { $0.reduce(Point.zero,+) / Double(max(1,$0.count)) }
        pivots = centers
        scales = points.indices.map { i in
            max(1,points[i].map { simd_distance($0,centers[i]) }.max() ?? 1)
        }
    }

    struct Row {
        let value: Double
        let index: Int
        let first: Twist
        let second: Twist
    }
    struct Twist {
        let group: Int?
        let linear, angular: Point
    }
    struct End {
        let group: Int?
        let position, axis, arm: Point
        let rotation: simd_quatd
        let scale: Double
        func gradient(_ linear:Point, torque:Point = .zero) -> Twist {
            Twist(group:group, linear:linear, angular:(simd_cross(arm,linear)+torque)/scale)
        }
    }

    /// Derivatives are assembled for world-space increments about each link's
    /// own center. A distant assembly origin must not spoil conditioning.
    func equations(_ poses:[Pose], drag:Drag? = nil, weight:Double = 1) -> [Row] {
        func end(_ anchor:AssemblyMechanism.Anchor) -> End {
            let i = anchor.body.flatMap { owner[$0] }
            let pose = i.map { poses[$0] } ?? .identity
            let arm = i.map { pose.rotation.act(anchor.point-pivots[$0]) } ?? .zero
            return End(group:i,position:pose.point(anchor.point),
                       axis:pose.rotation.act(simd_normalize(anchor.axis ?? basis[2])),
                       arm:arm,rotation:pose.rotation,scale:i.map { scales[$0] } ?? 1)
        }
        var rows = [Row]()
        for (i,c) in model.constraints.enumerated() {
            let a = end(c.a), b = end(c.b)
            let d = b.position-a.position
            let scale = max(a.scale,b.scale)
            func add(_ value:Double, _ gradient:Point, _ torqueA:Point = .zero, _ torqueB:Point = .zero) {
                rows.append(Row(value:value,index:i,first:a.gradient(-gradient,torque:torqueA),
                                second:b.gradient(gradient,torque:torqueB)))
            }
            func orient() {
                var q = b.rotation*a.rotation.inverse
                if q.real < 0 { q = simd_quatd(vector:-q.vector) }
                // The logarithm remains a useful correction at 180°, where
                // a plain quaternion-vector residual has zero slope.
                let sine = simd_length(q.imag)
                let logarithm = sine > 1e-12 ? (2*atan2(sine,q.real)/sine)*q.imag : 2*q.imag
                for k in basis {
                    let spin = (scale*0.5)*simd_cross(logarithm,k)
                    add(scale*simd_dot(k,logarithm), .zero, spin-scale*k, spin+scale*k)
                }
            }
            switch c.kind {
            case .distance:
                let length = simd_length(d)
                add(length-(c.value ?? 0), length > 1e-10 ? d/length : basis[0])
            case .offset:
                add(simd_dot(d,a.axis)-(c.value ?? 0),a.axis,simd_cross(a.axis,d))
            case .slider:
                orient()
                let t = simd_dot(a.axis,d)
                for k in basis {
                    let g = k-a.axis*simd_dot(k,a.axis)
                    let u = -t*k-d*simd_dot(k,a.axis)
                    add(simd_dot(d,g),g,simd_cross(a.axis,u))
                }
            case .spherical,.universal,.fixed,.hinge,.parallel:
                if c.kind != .parallel { for k in basis { add(simd_dot(d,k),k) } }
                if c.kind == .fixed { orient() }
                if c.kind == .hinge || c.kind == .parallel {
                    let sign = simd_dot(a.axis,b.axis) < 0 ? -1.0 : 1.0
                    for k in basis {
                        add(scale*simd_dot(a.axis-sign*b.axis,k),.zero,
                            scale*simd_cross(a.axis,k),-scale*sign*simd_cross(b.axis,k))
                    }
                }
                if c.kind == .universal {
                    let v = simd_cross(a.axis,b.axis)
                    let g = simd_length(v) > 1e-9 ? v : simd_normalize(simd_cross(a.axis,abs(a.axis.x) < 0.9 ? basis[0] : basis[1]))
                    add(scale*simd_dot(a.axis,b.axis),.zero,scale*g,-scale*g)
                }
            }
        }
        if let drag {
            let a = end(.init(body:drag.body,point:drag.point))
            for k in basis {
                rows.append(Row(value:weight*simd_dot(k,a.position-drag.to),index:-1,
                                first:a.gradient(weight*k),second:Twist(group:nil,linear:.zero,angular:.zero)))
            }
        }
        return rows
    }

    func matrix(_ rows:[Row]) -> [Double] {
        var matrix = [Double](repeating:0,count:rows.count*columns)
        for (j,row) in rows.enumerated() {
            for g in [row.first,row.second] {
                guard let i = g.group else { continue }
                for k in 0..<3 {
                    matrix[(i*6+k)*rows.count+j] = g.linear[k]
                    matrix[(i*6+k+3)*rows.count+j] = g.angular[k]
                }
            }
        }
        return matrix
    }

    func factor(_ rows:[Row]) throws -> SketchFactorization {
        guard let f = SketchFactorization(rows:rows.count,columns:columns,matrix:matrix(rows)) else {
            throw SketchError.invalid("Check the axis directions and link lengths in this mechanism.")
        }
        return f
    }

    func moved(_ input:[Pose], by step:[Double], fraction:Double) -> [Pose] {
        input.indices.map { i in
            let j = 6*i
            let delta = fraction*Point(step[j],step[j+1],step[j+2])
            let spin = fraction*Point(step[j+3],step[j+4],step[j+5])/scales[i]
            let angle = simd_length(spin)
            let rotation = angle < 1e-14 ? input[i].rotation :
                simd_normalize(simd_quatd(angle:angle,axis:spin/angle)*input[i].rotation)
            let center = input[i].point(pivots[i])
            return Pose(rotation:rotation,translation:center+delta-rotation.act(pivots[i]))
        }
    }

    func solve(_ drag:Drag?) throws -> AssemblyMechanism.Solution {
        var poses = model.groups.map { $0.pose?.placement ?? .identity }
        if let drag, let i = owner[drag.body] {
            // An exactly antipodal handle has zero tangent projection. Give
            // the iteration a deterministic side of the pivot to start from.
            for rule in model.constraints where [.hinge,.spherical,.universal].contains(rule.kind) {
                let anchor: AssemblyMechanism.Anchor
                if rule.a.body.flatMap({ owner[$0] }) == i { anchor = rule.a }
                else if rule.b.body.flatMap({ owner[$0] }) == i { anchor = rule.b }
                else { continue }
                let pivot = poses[i].point(anchor.point)
                let h = poses[i].point(drag.point)-pivot, target = drag.to-pivot
                guard simd_length(h) > 1e-8, simd_length(target) > 1e-8,
                      simd_dot(simd_normalize(h),simd_normalize(target)) < -0.999999 else { continue }
                let axis = anchor.axis.map { poses[i].rotation.act($0) } ??
                    simd_cross(h,abs(simd_normalize(h).x) < 0.9 ? basis[0] : basis[1])
                guard simd_length(simd_cross(h,axis)) > 1e-9 else { continue }
                let shift = simd_quatd(angle:0.075,axis:simd_normalize(axis))
                let delta = Pose(rotation:shift,translation:pivot-shift.act(pivot))
                poses[i] = delta.composed(with:poses[i])
                break
            }
        }
        var iterations = 0
        // A handle is a soft objective. End with the drag rows entirely
        // removed so an unreachable target never relaxes a hard condition.
        for weight in (drag == nil ? [0.0] : [0.25,0.01,0.00001,0.0]) {
            let handle = weight == 0 ? nil : drag
            var rows = equations(poses,drag:handle,weight:weight)
            var damping = min(1e-6,max(1e-14,weight*weight*1e-4))
            for _ in 0..<(weight == 0 ? 70 : 25) {
                try Task.checkCancellation()
                if rows.allSatisfy({abs($0.value) < 1e-9}) { break }
                let residual = rows.map(\.value)
                let cost = residual.reduce(0) { $0 + $1*$1 }
                let step = try factor(rows).step(residual,damping:damping)
                guard step.contains(where:{abs($0) > 1e-12}) else { break }
                let maxSpin = poses.indices.reduce(0.0) { value,i in
                    let j = 6*i+3
                    return max(value,simd_length(Point(step[j],step[j+1],step[j+2]))/scales[i])
                }
                var fraction = maxSpin > 0.8 ? 0.8/maxSpin : 1
                var accepted = false
                for _ in 0..<9 {
                    let trial = moved(poses,by:step,fraction:fraction)
                    let next = equations(trial,drag:handle,weight:weight)
                    if next.reduce(0.0, { $0 + $1.value*$1.value }) < cost {
                        poses = trial; rows = next; damping = max(damping/4,1e-14)
                        accepted = true
                        break
                    }
                    fraction *= 0.5
                }
                iterations += 1
                if !accepted {
                    damping *= 100
                    if damping >= 1e5 { break }
                }
            }
        }
        let rows = equations(poses)
        let maximum = rows.map { abs($0.value) }.max() ?? 0
        guard maximum < 1e-7 else {
            var seen = Set<Int>()
            let labels = rows.filter { abs($0.value) > 1e-8 }.sorted { abs($0.value) > abs($1.value) }
                .filter { seen.insert($0.index).inserted }.prefix(5).map {
                    "#\($0.index+1) \(model.constraints[$0.index].kind.rawValue)"
                }
            throw SketchError.invalid("Cannot close the mechanism. Check \(labels.joined(separator:", ")) for incompatible anchors, axes or travel. Adjust a value or try a nearby starting pose.")
        }
        let f = try factor(rows), rank = f.rank
        var updated = model
        for i in poses.indices { updated.groups[i].pose = .init(poses[i]) }
        try updated.validate()
        let p = drag.flatMap { h in owner[h.body].map { poses[$0].point(h.point) } }
        return .init(mechanism:updated,rank:rank,degreesOfFreedom:columns-rank,iterations:iterations,
                     mobility:mobility(f),redundant:redundant(rows,f),maxResidual:maximum,dragPoint:p)
    }

    /// Add a row to an incremental orthonormal basis when it contributes
    /// an independent direction. Re-orthogonalize to avoid double counting.
    func extend(_ input:[Double], _ vectors:inout [[Double]]) -> Bool {
        var v = input
        for _ in 0..<2 {
            for unit in vectors {
                var product = 0.0
                for i in v.indices { product += unit[i]*v[i] }
                for i in v.indices { v[i] -= unit[i]*product }
            }
        }
        let norm = sqrt(v.reduce(0.0) { $0 + $1*$1 })
        guard norm > 1e-8 else { return false }
        vectors.append(v.map { $0/norm })
        return true
    }

    func mobility(_ f:SketchFactorization) -> [Int] {
        // Project each group's six twist coordinates into the null space,
        // then take the rank of the resulting local 6 x 6 Gram matrix.
        let rank = f.rank, stride = f.singular.count
        if rank == columns { return Array(repeating:0,count:model.groups.count) }
        return model.groups.indices.map { i in
            var vectors = [[Double]]()
            for j in 0..<6 {
                var v = [Double](repeating:0,count:6)
                v[j] = 1
                for k in 0..<6 {
                    for q in 0..<rank {
                        v[k] -= f.right[(6*i+k)*stride+q]*f.right[(6*i+j)*stride+q]
                    }
                }
                _ = extend(v,&vectors)
            }
            return vectors.count
        }
    }

    func redundant(_ rows:[Row], _ f:SketchFactorization) -> [Int] {
        let rank = f.rank
        guard rank < rows.count else { return [] }
        var vectors = [[Double]](), active = Set<Int>()
        for (i,row) in rows.enumerated() {
            if vectors.count == rank { break }
            let input = (0..<rank).map { f.left[$0*rows.count+i] }
            if extend(input,&vectors) { active.insert(row.index) }
        }
        return model.constraints.indices.filter { !active.contains($0) }.map { $0+1 }
    }
}
