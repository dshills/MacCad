import Foundation
import MacCadSketch
import simd

/// MOD-97...102. Every transform is relative to the authored solids at joint zero.
/// A timeline is a pure function of the input signals and requested time.
public struct RobotCell: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public typealias Arm = RobotKinematics
    public struct Slide: Codable, Equatable, Sendable {
        public var name: String
        public var bodies: [CADID]
        public var parent: Int?
        public var axis: Point
        public var lower, upper: Double
        public init(name: String, bodies: [CADID], parent: Int?, axis: Point, lower: Double, upper: Double) {
            self.name = name; self.bodies = bodies; self.parent = parent; self.axis = axis
            self.lower = lower; self.upper = upper
        }
    }
    public struct Load: Codable, Equatable, Sendable {
        public var name: String
        public var bodies: [CADID]
        public var center: Point
        public var pickupTolerance: Double?
        public init(name: String, bodies: [CADID], center: Point, pickupTolerance: Double? = nil) {
            self.name = name; self.bodies = bodies; self.center = center; self.pickupTolerance = pickupTolerance
        }
    }
    public struct Line: Codable, Equatable, Sendable {
        public var name: String
        public var route: RobotRouting
        public var parents: [Int]
        public init(name: String, route: RobotRouting, parents: [Int]) {
            self.name = name; self.route = route; self.parents = parents
        }
    }
    public struct Step: Codable, Equatable, Sendable {
        public var name: String
        public var seconds: Double
        public var values: [Double]
        public var slides: [Double]
        public var waitFor, emit: String?
        public var load, carrier: Int?
        public init(name: String, seconds: Double, values: [Double], slides: [Double],
                    waitFor: String? = nil, emit: String? = nil, load: Int? = nil, carrier: Int? = nil) {
            self.name = name; self.seconds = seconds; self.values = values; self.slides = slides
            self.waitFor = waitFor; self.emit = emit; self.load = load; self.carrier = carrier
        }
    }
    public var arm: Arm
    public var links: [[CADID]]
    public var slides: [Slide]
    public var loads: [Load]
    public var routes: [Line]
    public var obstacles: [Arm.Obstacle]
    public var steps: [Step]
    public var duration: Double { steps.reduce(0) { $0 + $1.seconds } }
    public var home: [Double] { arm.joints.map { _ in 0 } }
    public var neutral: [Double] { slides.map { _ in 0 } }

    public init(arm: Arm, links: [[CADID]], slides: [Slide] = [], loads: [Load] = [],
                routes: [Line] = [], obstacles: [Arm.Obstacle] = [], steps: [Step] = []) {
        self.arm = arm; self.links = links; self.slides = slides; self.loads = loads
        self.routes = routes; self.obstacles = obstacles; self.steps = steps
    }

    public func validate(members: Set<CADID>) throws {
        try arm.validate()
        guard links.count == arm.joints.count, steps.count <= 256, slides.count <= 32,
              loads.count <= 64, routes.count <= 16, obstacles.count <= 128 else {
            throw SketchError.invalid("Match each joint to a link. Use up to 256 steps, 32 slides, 64 loads, 16 routes and 128 obstacles.")
        }
        func valid(_ name: String) -> Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 160 }
        func finite(_ point: Point) -> Bool { (0..<3).allSatisfy { abs(point[$0]) <= 1e7 } }
        let groups = links + slides.map(\.bodies) + loads.map(\.bodies)
        var used = Set<CADID>()
        for group in groups {
            guard group.allSatisfy({ members.contains($0) && used.insert($0).inserted }) else {
                throw SketchError.invalid("Each moving body must be present and assigned only once in Robot Cell.")
            }
        }
        for slide in slides {
            guard valid(slide.name), !slide.bodies.isEmpty, finite(slide.axis), simd_length(slide.axis) > 1e-9,
                  slide.lower >= -1e6, slide.upper <= 1e6, slide.lower <= 0, slide.upper >= 0,
                  slide.lower < slide.upper, slide.parent.map(links.indices.contains) ?? true else {
                throw SketchError.invalid("Choose a slide axis, bodies, a valid parent link and a travel interval containing zero.")
            }
        }
        for load in loads {
            guard valid(load.name), !load.bodies.isEmpty, finite(load.center),
                  load.pickupTolerance.map({ (0...1e6).contains($0) }) ?? true else {
                throw SketchError.invalid("Check the workpiece center, bodies and pickup tolerance.")
            }
        }
        let carriers = -1..<(links.count + slides.count)
        for route in routes {
            guard valid(route.name), route.parents.count == route.route.anchors.count,
                  route.parents.allSatisfy(carriers.contains) else {
                throw SketchError.invalid("Assign a carrier to each endpoint and clamp. Use −1 for ground.")
            }
            _ = try route.route.solve()
        }
        _ = try arm.clearance(home, obstacles: obstacles)
        for step in steps {
            guard valid(step.name), (0.01...3600).contains(step.seconds), step.waitFor.map(valid) ?? true,
                  step.emit.map(valid) ?? true, (step.load == nil) == (step.carrier == nil),
                  step.load.map(loads.indices.contains) ?? true, step.carrier.map(carriers.contains) ?? true else {
                throw SketchError.invalid("Check the step duration, signals, workpiece and destination carrier.")
            }
            try checkSlides(step.slides)
            _ = try arm.forward(step.values)
        }
        _ = try frame(at: duration, signals: Set(steps.compactMap(\.waitFor)))
    }

    private func checkSlides(_ inputs: [Double]) throws {
        guard inputs.count == slides.count, zip(slides,inputs).allSatisfy({ $0.lower <= $1 && $1 <= $0.upper }) else {
            throw SketchError.invalid("Supply one distance inside each slide’s travel.")
        }
    }

    public struct Frame: Sendable {
        public let pose: Arm.Pose
        public let seconds: Double
        public let step: Int?
        public let slides: [Double]
        public let waiting: String?
        public let signals: Set<String>
        public let carriers: [Int]
        public let centers: [Point]
        public let transforms: [AssemblyRigidPose]
        public let workpieces: [AssemblyRigidPose]
        public func carrier(_ index: Int) -> AssemblyRigidPose { transforms.indices.contains(index) ? transforms[index] : .identity }
    }
    private func transforms(_ pose: Arm.Pose, _ travel: [Double]) throws -> [AssemblyRigidPose] {
        var frames = pose.frames.map { AssemblyRigidPose(rotation: simd_quatd(vector: $0.rotation), translation: $0.translation) }
        for (slide, value) in zip(slides,travel) {
            guard slide.parent.map(pose.frames.indices.contains) ?? true else {
                throw SketchError.invalid("A slide parent is missing from the arm.")
            }
            let parent = slide.parent.map { frames[$0] } ?? .identity
            frames.append(parent.composed(with: .init(rotation: .init(real: 1, imag: .zero),
                                                      translation: simd_normalize(slide.axis) * value)))
        }
        return frames
    }

    /// At a handoff, convert the current world transform into the new carrier's
    /// local frame. Replaying just the transfers makes reverse seeking deterministic.
    public func frame(at time: Double, signals initial: Set<String> = [],
                      jog: [Double]? = nil, travel: [Double]? = nil) throws -> Frame {
        guard time.isFinite, time >= 0, time <= duration + 1e-8 else { throw SketchError.invalid("Choose a time inside the robot cycle.") }
        var signals = initial, values = home, positions = neutral, elapsed = 0.0
        var attachments = loads.map { _ in -1 }, offsets = loads.map { _ in AssemblyRigidPose.identity }
        var active: Int?, waiting: String?
        for (index, step) in steps.enumerated() {
            active = index
            if let gate = step.waitFor, !signals.contains(gate) { waiting = gate; break }
            if elapsed + step.seconds > time + 1e-9 {
                let x = max(0, (time - elapsed) / step.seconds)
                let blend = x*x*(3-2*x)
                values = Arm.mix(values, step.values, blend)
                positions = Arm.mix(positions, step.slides, blend)
                elapsed = time
                break
            }
            elapsed += step.seconds; values = step.values; positions = step.slides
            if let signal = step.emit { signals.insert(signal) }
            if let i = step.load, let next = step.carrier {
                guard loads.indices.contains(i), (-1..<(links.count + slides.count)).contains(next),
                      links.count == arm.joints.count else {
                    throw SketchError.invalid("Check the load and destination carrier at this handoff.")
                }
                try checkSlides(positions)
                let pose = try arm.forward(values)
                let frames = try transforms(pose,positions)
                func carrier(_ n: Int) -> AssemblyRigidPose { n < 0 ? .identity : frames[n] }
                let world = carrier(attachments[i]).composed(with: offsets[i])
                if next == links.count-1, let tolerance = loads[i].pickupTolerance,
                   simd_distance(world.point(loads[i].center), pose.tip) > tolerance + 1e-6 {
                    throw SketchError.invalid("\(step.name) misses \(loads[i].name). Move the tool closer before gripping.")
                }
                offsets[i] = carrier(next).inverse.composed(with: world)
                attachments[i] = next
            }
        }
        if let jog { values = jog }
        if let travel { positions = travel }
        try checkSlides(positions)
        let pose = try arm.forward(values)
        let frames = try transforms(pose,positions)
        let work = zip(attachments, offsets).map { ($0 < 0 ? AssemblyRigidPose.identity : frames[$0]).composed(with: $1) }
        return .init(pose: pose, seconds: elapsed, step: active, slides: positions, waiting: waiting,
                     signals: signals, carriers: attachments, centers: zip(work,loads).map { $0.point($1.center) },
                     transforms: frames, workpieces: work)
    }

    public func motion(_ frame: Frame) -> [CADID: MotorDrive.Motion] {
        var result = [CADID: MotorDrive.Motion]()
        let groups = links + slides.map(\.bodies) + loads.map(\.bodies)
        for (bodies, transform) in zip(groups,frame.transforms + frame.workpieces) {
            let q = transform.rotation
            let axis = simd_length(q.imag) < 1e-12 ? Point(0,0,1) : q.axis
            let motion = MotorDrive.Motion(pivot: .zero, axis: axis, angle: q.angle,
                                           translation: transform.translation, carrierPivot: nil)
            for id in bodies { result[id] = motion }
        }
        return result
    }

    public func lines(_ frame: Frame) -> [RobotRouting] {
        routes.map { line in
            var route = line.route
            route.anchors = zip(line.parents,route.anchors).map { frame.carrier($0).point($1) }
            return route
        }
    }
}

extension RobotCell {
    public struct Sample: Codable, Sendable {
        public let seconds: Double
        public let tip: Point
        public let gapMM: Double?
        public let joint: Int?
        public let obstacle: String?
        public let singular: Bool
        public init(seconds: Double, tip: Point, gapMM: Double?, joint: Int?, obstacle: String?, singular: Bool) {
            self.seconds = seconds; self.tip = tip; self.gapMM = gapMM
            self.joint = joint; self.obstacle = obstacle; self.singular = singular
        }
    }
    public struct Service: Codable, Sendable {
        public let name: String
        public let recommendedLengthMM: Double
        public let firstFailureSeconds: Double?
        public let warnings: [String]
    }
    public struct Study: Codable, Sendable {
        public let samples: [Sample]
        public let services: [Service]
        public let waiting: String?
        public let firstViolationSeconds: Double?
        public let minimumClearanceMM: Double?
    }
    public func study(samples: Int, signals: Set<String>, margin: Double) throws -> Study {
        guard (2...256).contains(samples), (0...1e6).contains(margin) else {
            throw SketchError.invalid("Use 2–256 samples and a nonnegative clearance in millimeters.")
        }
        var results = [Sample](), waiting: String?
        var linesByRoute = routes.map { _ in [RobotRouting]() }
        for i in 0..<samples {
            try Task.checkCancellation()
            let frame = try frame(at: duration * Double(i) / Double(samples-1), signals: signals)
            let gap = try arm.clearance(frame.pose.values, obstacles: obstacles)
            results.append(.init(seconds: frame.seconds, tip: frame.pose.tip, gapMM: gap?.distance,
                                 joint: gap?.joint, obstacle: gap?.obstacle, singular: frame.pose.singular))
            for (j,line) in lines(frame).enumerated() { linesByRoute[j].append(line) }
            waiting = frame.waiting
            if waiting != nil || duration == 0 { break }
        }
        var services = [Service]()
        for (line,poses) in zip(routes,linesByRoute) {
            try Task.checkCancellation()
            let report = try RobotRouting.sweep(poses)
            services.append(.init(name: line.name, recommendedLengthMM: report.recommendedLengthMM,
                                  firstFailureSeconds: report.firstFailure.map { results[$0].seconds },
                                  warnings: Array(Set(report.reports.flatMap(\.warnings))).sorted()))
        }
        return Study(samples: results, services: services, waiting: waiting,
                     firstViolationSeconds: results.first(where: { ($0.gapMM ?? .infinity) <= margin + 1e-8 })?.seconds,
                     minimumClearanceMM: results.compactMap(\.gapMM).min())
    }
}
