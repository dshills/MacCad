import Foundation
import MacCadSketch
import simd

/// MOD-105/106. Coordinates are in the stock frame at the authored home pose.
/// A station owns its tools. Independent stations may share a start time.
public struct FactoryProgram: Codable, Sendable, Equatable {
    public typealias Point = SIMD3<Double>
    public struct Fixture: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case chuck, viseX, viseY }
        public var kind: Kind
        public var slides: [Int]
        public var opening, engagement, minimumGrip: Double
        public init(kind: Kind, slides: [Int], opening: Double, engagement: Double, minimumGrip: Double) {
            self.kind = kind; self.slides = slides; self.opening = opening
            self.engagement = engagement; self.minimumGrip = minimumGrip
        }
    }
    public struct Tool: Codable, Sendable, Equatable {
        public var name: String
        public var reach, diameter: Double
        public var cornerRadius, accessWidth: Double?
        public init(name: String, reach: Double, diameter: Double, cornerRadius: Double? = nil, accessWidth: Double? = nil) {
            self.name = name; self.reach = reach; self.diameter = diameter
            self.cornerRadius = cornerRadius; self.accessWidth = accessWidth
        }
    }
    /// MOD-110. The normal points from the spindle toward a flat stock contact in world space.
    public struct Interface: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case support, drive, grip, seat }
        public var kind: Kind
        public var first: CADID
        public var second: CADID?
        public var normal: Point?
        public var tolerance: Double
        public var engagement: Double?
        public init(kind: Kind, first: CADID, second: CADID? = nil, normal: Point? = nil,
                    tolerance: Double = 0.01, engagement: Double? = nil) {
            self.kind = kind; self.first = first; self.second = second; self.normal = normal
            self.tolerance = tolerance; self.engagement = engagement
        }
    }
    public struct Probe: Codable, Sendable, Equatable {
        public var start, direction: Point
        public var nominal, tolerance: Double
        public var sensor: CADID?
        public init(start: Point, direction: Point, nominal: Double, tolerance: Double) {
            self.start = start; self.direction = direction; self.nominal = nominal; self.tolerance = tolerance
        }
    }
    public struct Operation: Codable, Sendable, Equatable {
        public var name, station: String
        public var seconds: Double
        public var parallel: Bool?
        public var motion: Int?
        public var waitFor, emit: String?
        public var clamp: Bool?
        public var cut: FactoryStock.Cut?
        public var tool: Tool?
        public var probe: Probe?
        public var interfaces: [Interface]?
        /// Require a matching design circle at this pass endpoint in the stock frame.
        public var verifyEndDiameter: Bool?
        public init(name: String, station: String, seconds: Double, motion: Int? = nil, parallel: Bool = false,
                    waitFor: String? = nil, emit: String? = nil, clamp: Bool? = nil,
                    cut: FactoryStock.Cut? = nil, tool: Tool? = nil, probe: Probe? = nil) {
            self.name = name; self.station = station; self.seconds = seconds; self.motion = motion
            self.parallel = parallel; self.waitFor = waitFor; self.emit = emit; self.clamp = clamp
            self.cut = cut; self.tool = tool; self.probe = probe
        }
    }
    public var body: CADID
    public var blank: FactoryStock
    public var origin, axis, radial: Point
    public var fixture: Fixture?
    public var operations: [Operation]
    public var finishedSize: Point?
    public var allowance: Double?
    public var contacts: [FactoryCollision.Pair]?
    public init(body: CADID, blank: FactoryStock, origin: Point, axis: Point = [0,0,1], radial: Point = [1,0,0],
                fixture: Fixture? = nil, operations: [Operation], finishedSize: Point? = nil,
                allowance: Double? = nil, contacts: [FactoryCollision.Pair]? = nil) {
        self.body = body; self.blank = blank; self.origin = origin; self.axis = axis; self.radial = radial
        self.fixture = fixture; self.operations = operations; self.finishedSize = finishedSize
        self.allowance = allowance; self.contacts = contacts
    }

    public struct Grip: Encodable, Sendable {
        public let travelMM, openingMM, contactMM, marginMM: Double
        public let surface: String
        public let center: Point
        public let points: [Point]
    }
    public struct Slot: Encodable, Sendable {
        public let index: Int
        public let start, end: Double
        public let station, name: String
        public let waits, sends: [String]
    }
    public struct Schedule: Sendable {
        public let machine: RobotCell
        public let slots: [Slot]
        public let grip: Grip?
        public let serialSeconds: Double
        public var seconds: Double { machine.duration }
        public func gate(inputs: Set<String>) -> (time: Double, waiting: String?) {
            var seen = inputs
            for slot in slots {
                if let missing = slot.waits.first(where: { !seen.contains($0) }) { return (slot.start,missing) }
                seen.formUnion(slot.sends)
            }
            return (seconds,nil)
        }
        public func active(at time: Double) -> [Int] {
            slots.compactMap { time >= $0.start && time < $0.end ? $0.index : nil }
        }
    }

    var basis: simd_double3x3 {
        let z = simd_normalize(axis), y = simd_normalize(simd_cross(z,radial))
        return .init(simd_cross(y,z),y,z)
    }
    public func display(_ stock: FactoryStock.Result) -> DisplayMesh {
        let b = basis
        let vertices = stock.vertices.map { DisplayMesh.Vertex(position:b * $0.position,normal:SIMD3<Float>(b * $0.normal)) }
        return DisplayMesh(stock:vertices,indices:stock.indices,edges:[],wire:[],origin:origin)
    }
    public var dimensions: Point {
        [blank.diameter ?? blank.width ?? 0,blank.diameter ?? blank.depth ?? 0,blank.length]
    }

    /// Symmetric jaws move the same distance on each side of the stock datum.
    private func closing(_ f: Fixture, cell: RobotCell) throws -> Grip {
        let round = f.kind == .chuck, count = round ? 3 : 2
        guard round == (blank.diameter != nil), f.slides.count == count, Set(f.slides).count == count,
              f.slides.allSatisfy(cell.slides.indices.contains), [f.opening,f.engagement,f.minimumGrip].allSatisfy({ $0 > 0 && $0 <= 1e6 }) else {
            throw ModelInputError("Choose three distinct jaws for a round blank or two opposing jaws for a rectangular blank.")
        }
        let size = f.kind == .viseY ? dimensions.y : dimensions.x
        let travel = (f.opening - size) * 0.5
        let engagement = min(f.engagement,blank.length)
        let center = origin + basis.columns.2 * (engagement * 0.5)
        var points = [Point]()
        for index in f.slides {
            let jaw = cell.slides[index], direction = simd_normalize(jaw.axis)
            guard travel >= 0, (jaw.lower...jaw.upper).contains(travel) else {
                throw ModelInputError("Blank needs \(travel) mm per jaw. Adjust the opening or travel of \(jaw.name).")
            }
            let vector = round ? basis.columns.2 : f.kind == .viseX ? basis.columns.0 : basis.columns.1
            guard abs(abs(simd_dot(vector,direction)) - (round ? 0 : 1)) < 1e-5 else {
                throw ModelInputError("Check the closing direction of \(jaw.name) against the stock frame.")
            }
            points.append(center - direction * (size * 0.5))
        }
        guard simd_length(points.reduce(.zero,+) / Double(count) - center) < 0.001 else {
            throw ModelInputError("Use balanced inward jaw directions around the stock center.")
        }
        return .init(travelMM:travel,openingMM:size,contactMM:engagement,marginMM:engagement - f.minimumGrip,
                     surface:round ? "Outside diameter" : f.kind == .viseX ? "Opposing X faces" : "Opposing Y faces",
                     center:center,points:points)
    }

    public func schedule(cell: RobotCell?, members: Set<CADID>) throws -> Schedule {
        try blank.validate()
        func positive(_ d: Double) -> Bool { d > 0 && d <= 1e7 }
        func valid(_ text: String) -> Bool {
            text.utf8.count <= 160 && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        }
        guard members.contains(body), simd_length(origin) <= 1e7,
              positive(simd_length(axis)), positive(simd_length(radial)),
              simd_length(simd_cross(simd_normalize(axis),simd_normalize(radial))) > 1e-6,
              (1...128).contains(operations.count), (0...1e6).contains(allowance ?? 0),
              (contacts?.count ?? 0) <= 2048, contacts?.allSatisfy({ members.contains($0.first) && members.contains($0.second) && $0.first != $0.second }) ?? true,
              finishedSize.map({ positive($0.x) && positive($0.y) && positive($0.z) }) ?? true else {
            throw ModelInputError("Check the stock body, frame, finished dimensions, contact pairs and 1–128 operations.")
        }
        guard operations.reduce(0, { $0 + ($1.interfaces?.count ?? 0) }) <= 256 else {
            throw ModelInputError("Use at most 256 mechanical interfaces per program.")
        }
        // A bench study has no moving links. Its clock uses a stationary datum.
        var rig = cell ?? RobotCell(arm:.init(joints:[.init(name:"Datum",pivot:.zero,axis:[0,0,1],lower:-1,upper:1)],toolTip:.zero),links:[[]])
        try rig.validate(members:members)
        var grip = try fixture.map { try closing($0,cell:rig) }
        let source = rig.steps
        rig.steps = []
        var slots = [Slot](), elapsed = 0.0
        var axes = rig.home + rig.neutral
        let jointCount = rig.links.count
        var start = 0
        while start < operations.count {
            guard operations[start].parallel != true else { throw ModelInputError("Start with a single operation.") }
            var end = start+1
            while end < operations.count && operations[end].parallel == true { end += 1 }
            var targets = [Int:(Double, Double)](), transfers = [Double:(Int,Int)]()
            var stations = Set<String>(), action = false
            var finishes = Set<Double>()
            for i in start..<end {
                let op = operations[i]
                guard valid(op.name),valid(op.station),stations.insert(op.station).inserted,
                      (0.01...3600).contains(op.seconds), op.emit.map(valid) ?? true, op.waitFor.map(valid) ?? true,
                      op.motion.map(source.indices.contains) ?? true else {
                    throw ModelInputError("Check step \(i+1), its duration, motion reference and station. Parallel moves need different stations.")
                }
                if op.probe != nil || op.cut != nil || op.clamp != nil {
                    guard !action, [op.probe != nil, op.cut != nil, op.clamp != nil].filter({ $0 }).count == 1 else {
                        throw ModelInputError("Finish clamping, cutting or probing before the next operation on the blank.")
                    }
                    action = true
                }
                if let cut = op.cut { try blank.validate(cut) }
                if op.verifyEndDiameter == true, op.cut == nil || op.cut?.kind == .face || op.cut?.kind == .thread {
                    throw ModelInputError("Choose a turn, groove, bore, mill or drill pass to verify a design circle.")
                }
                if let tool = op.tool {
                    guard valid(tool.name), positive(tool.reach), positive(tool.diameter),
                          tool.cornerRadius.map({ (0...1e6).contains($0) }) ?? true, tool.accessWidth.map(positive) ?? true else {
                        throw ModelInputError("Check the tool, usable reach, corner radius and opening at \(op.name).")
                    }
                }
                if let p = op.probe {
                    guard p.sensor.map({ members.contains($0) && $0 != body }) ?? true,
                          simd_length(p.start) < 1e7, positive(simd_length(p.direction)), p.nominal >= 0,
                          p.nominal < 1e7, (0...1e6).contains(p.tolerance) else { throw ModelInputError("Check probe position, direction and tolerance.") }
                }
                for pin in op.interfaces ?? [] {
                    let stockContact = pin.kind == .grip || pin.kind == .seat
                    let validContact: Bool
                    if stockContact {
                        validContact = pin.first != body && pin.second == nil && blank.diameter != nil &&
                            pin.normal.map { positive(simd_length($0)) } == true &&
                            pin.engagement.map(positive) == true
                    } else {
                        validContact = pin.second.map { $0 != pin.first && members.contains($0) } == true &&
                            pin.normal == nil && pin.engagement == nil
                    }
                    guard members.contains(pin.first), (0...1e4).contains(pin.tolerance), validContact else {
                        throw ModelInputError("Check interface bodies, tolerance and contact direction at \(op.name).")
                    }
                }
                let motion = op.motion.map { source[$0] }
                var moves = [Int:Double]()
                if let j = op.motion, let m = motion {
                    let previous = j == 0 ? rig.home + rig.neutral : source[j-1].values + source[j-1].slides
                    let next = m.values + m.slides
                    for k in next.indices where previous[k] != next[k] { moves[k] = next[k] }
                    if let load = m.load, let carrier = m.carrier {
                        guard transfers[op.seconds] == nil else { throw ModelInputError("Separate simultaneous handoffs.") }
                        transfers[op.seconds] = (load,carrier)
                    }
                }
                if let closed = op.clamp {
                    guard let f = fixture, let grip else { throw ModelInputError("Set up the workholding before commanding a clamp.") }
                    for j in f.slides { moves[jointCount+j] = closed ? grip.travelMM : 0 }
                }
                for (k,v) in moves {
                    guard targets[k] == nil else { throw ModelInputError("Two simultaneous operations drive the same axis at \(op.name).") }
                    targets[k] = (v,op.seconds)
                }
                let slot = Slot(index:i,start:elapsed,end:elapsed+op.seconds,station:op.station,name:op.name,
                                waits:[op.waitFor,motion?.waitFor].compactMap { $0 },sends:[op.emit,motion?.emit].compactMap { $0 })
                slots.append(slot)
                finishes.insert(op.seconds)
            }
            let group = slots.suffix(end-start)
            let messages = Set(group.flatMap(\.sends))
            guard group.allSatisfy({ messages.isDisjoint(with:$0.waits) }) else {
                throw ModelInputError("Parallel operations cannot wait for one another. Move the dependent operation later.")
            }
            var previous = 0.0
            let initial = axes
            for t in finishes.sorted() {
                guard t - previous >= 0.01 - 1e-10 else { throw ModelInputError("Keep distinct event times at least 0.01 seconds apart.") }
                for (k,move) in targets {
                    let fraction = min(t/move.1,1)
                    axes[k] = fraction >= 1 ? move.0 : initial[k] * (1-fraction) + move.0 * fraction
                }
                let step = RobotCell.Step(name:group.first(where: { operations[$0.index].seconds == t })!.name,
                                          seconds:max(0.01,t-previous),values:Array(axes.prefix(jointCount)),
                                          slides:Array(axes.dropFirst(jointCount)),load:transfers[t]?.0,carrier:transfers[t]?.1)
                rig.steps.append(step)
                previous = t
            }
            start = end
            elapsed += previous
        }
        try rig.validate(members:members)
        if let g = grip, let load = rig.loads.firstIndex(where:{ $0.bodies.contains(body) }),
           let clamp = slots.first(where:{ operations[$0.index].clamp == true }) {
            let pose = try rig.frame(at:clamp.end).workpieces[load]
            grip = Grip(travelMM:g.travelMM,openingMM:g.openingMM,contactMM:g.contactMM,marginMM:g.marginMM,
                        surface:g.surface,center:pose.point(g.center),points:g.points.map { pose.point($0) })
        }
        return Schedule(machine:rig,slots:slots,grip:grip,serialSeconds:operations.reduce(0) { $0 + $1.seconds })
    }
}
