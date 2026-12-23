import Foundation
import MacCadSketch
import simd

extension FactoryProgram {
    /// MOD-103/106. Match the smooth joint interpolation for each scheduled cut.
    public func fractions(_ schedule: Schedule, at seconds: Double) throws -> [Double] {
        guard seconds >= 0, seconds <= schedule.seconds + 1e-7, operations.count == schedule.slots.count else {
            throw ModelInputError("Choose a time within the scheduled cycle.")
        }
        // The machine eases each interval between station completions. A longer
        // cutter move must pass through those same intermediate positions.
        var elapsed = 0.0, position = seconds
        for step in schedule.machine.steps {
            if elapsed + step.seconds > seconds {
                let u = (seconds-elapsed)/step.seconds
                position = elapsed + step.seconds*u*u*(3-2*u)
                break
            }
            elapsed += step.seconds
        }
        return schedule.slots.map { slot in
            if seconds >= slot.end - 1e-9 { return 1 }
            return max(0,min(1,(position - slot.start)/(slot.end - slot.start)))
        }
    }

    public func material(_ schedule: Schedule, at seconds: Double, resolution: Int, mesh: Bool = true) throws -> FactoryStock.Result {
        let timing = try fractions(schedule, at:seconds)
        let indices = operations.indices.filter { operations[$0].cut != nil }
        return try blank.evaluate(cuts:operations.compactMap(\.cut),progress:indices.map { timing[$0] },
                                  resolution:resolution,mesh:mesh)
    }

    public struct Reading: Encodable, Sendable {
        public let index: Int
        public let name: String
        public let nominalMM, toleranceMM: Double
        public let measuredMM, deviationMM: Double?
        public let passed: Bool
    }
    public func readings(_ schedule: Schedule, until seconds: Double, resolution: Int) throws -> [Reading] {
        var results = [Reading]()
        for slot in schedule.slots where slot.end <= seconds + 1e-9 {
            guard let probe = operations[slot.index].probe else { continue }
            try Task.checkCancellation()
            let shape = try material(schedule,at:slot.end,resolution:resolution)
            let hit = shape.rayHits(origin:probe.start,direction:probe.direction).first
            let error = hit.map { $0 - probe.nominal }
            results.append(.init(index:slot.index,name:slot.name,nominalMM:probe.nominal,toleranceMM:probe.tolerance,
                                 measuredMM:hit,deviationMM:error,passed:error.map { abs($0) <= probe.tolerance + 1e-7 } ?? false))
        }
        return results
    }

    public struct Issue: Encodable, Sendable {
        public let index: Int?
        public let code, message, correction: String
        public let availableMM, neededMM: Double?
    }

    /// MOD-107. Dimensional screens in the declared tool approach frame.
    /// They complement the assembly solid check and do not model cutting forces.
    public func issues(_ schedule: Schedule) -> [Issue] {
        var issues = [Issue]()
        func flag(_ i: Int?, _ code: String, _ message: String, _ correction: String,
                  _ available: Double? = nil, _ needed: Double? = nil) {
            issues.append(.init(index:i,code:code,message:message,correction:correction,availableMM:available,neededMM:needed))
        }
        if let finishedSize {
            for (j,axis) in ["X","Y","Z"].enumerated() {
                let needed = finishedSize[j] + (j == 2 ? 1 : 2) * (allowance ?? 0)
                if dimensions[j] + 1e-7 < needed {
                    flag(nil,"allowance","Insufficient stock along \(axis).","Increase stock \(axis) to at least \(needed) mm.",
                         dimensions[j],needed)
                }
            }
        }
        var clamped = false
        if let grip = schedule.grip, grip.marginMM < 0 {
            flag(nil,"grip","Insufficient jaw engagement.","Extend the seat or move the stop.",grip.contactMM,fixture?.minimumGrip)
        }
        for slot in schedule.slots {
            let i = slot.index, op = operations[i]
            if let closed = op.clamp { clamped = closed }
            guard let c = op.cut else { continue }
            let radial = c.kind != .mill && c.kind != .drill
            let z = min(c.start.z,c.end.z)
            let milling = c.kind == .mill || c.kind == .drill
            let workRadius = (blank.diameter ?? 0)/2
            let feed = radial && c.kind != .bore ? max(0,workRadius - min(c.start.x,c.end.x)) : max(0,blank.length-z)
            if radial && (min(c.start.x,c.end.x) > workRadius || z > blank.length || max(c.start.z,c.end.z) < 0) {
                flag(i,"miss","The cut misses the blank.","Move the cutting edge into the available stock.")
            }
            if milling {
                let outside = (0...1).contains { j in
                    min(c.start[j],c.end[j])-c.radius > dimensions[j]/2 || max(c.start[j],c.end[j])+c.radius < -dimensions[j]/2
                }
                if outside || z >= blank.length {
                    flag(i,"miss","The cutter misses the blank.","Check the work offset and cutting depth.")
                }
            }
            if clamped, let f = fixture, let g = schedule.grip, z < g.contactMM {
                let j = f.kind == .viseY ? 1 : 0
                let spansJaw = milling ? max(abs(c.start[j]),abs(c.end[j])) + c.radius >= g.openingMM/2 :
                    c.kind != .bore || max(c.start.x,c.end.x) >= g.openingMM/2
                if spansJaw {
                    flag(i,"jaw","Cut enters the clamping zone.","Reverse the part or shorten the grip for this pass.",z,g.contactMM)
                }
            }
            // MOD-109. Require an existing coaxial opening throughout the proposed bore.
            if c.kind == .bore {
                let required = op.tool?.diameter ?? 0
                let prior = schedule.slots.filter { $0.end <= slot.start }.compactMap { operations[$0.index].cut }
                let openings = prior.compactMap { cut -> Double? in
                    guard min(cut.start.z,cut.end.z) <= z, max(cut.start.z,cut.end.z) >= max(c.start.z,c.end.z) else { return nil }
                    if cut.kind == .bore { return 2 * min(cut.start.x,cut.end.x) }
                    if cut.kind == .drill, cut.start.x == 0, cut.start.y == 0 { return 2 * cut.radius }
                    return nil
                }
                let access = max(blank.insideDiameter ?? 0, openings.max() ?? 0)
                if access <= required {
                    flag(i,"pilot","The boring bar needs an existing opening through this pass.",
                         "Start with tube or drill a coaxial pilot wider than the bar first.",access,required)
                } else if access >= 2 * max(c.start.x,c.end.x) {
                    flag(i,"emptyBore","The bore removes no material.","Reduce the pilot or increase the finished bore.",access,2 * max(c.start.x,c.end.x))
                }
            }
            guard let tool = op.tool else {
                flag(i,"tool","No tool specification.","Select a cutter to check reach and access.")
                continue
            }
            if feed > tool.reach + 1e-7 {
                flag(i,"reach","\(tool.name) cannot reach the full depth.","Use a longer tool or machine from the opposite face.",tool.reach,feed)
            }
            let aperture = tool.accessWidth ?? (c.kind == .bore ? min(c.start.x,c.end.x)*2 : nil)
            if let width = aperture, width < tool.diameter {
                flag(i,"access","The shank is wider than the approach.","Choose a smaller tool or enlarge the opening.",width,tool.diameter)
            }
            if milling && abs(tool.diameter-2*c.radius) > 1e-7 {
                flag(i,"diameter","Cutter and programmed sweep disagree.","Match cutter diameter to the programmed radius.",tool.diameter,2*c.radius)
            }
            if let corner = tool.cornerRadius, milling && c.radius > corner {
                flag(i,"corner","The cutter leaves material in the inside corner.","Increase the inside radius or reduce cutter diameter.",corner,c.radius)
            }
        }
        return issues
    }

    public var volumeMethod: String {
        let milling = operations.contains { $0.cut?.kind == .mill || $0.cut?.kind == .drill }
        return milling ? "Analytic stock with clipped polygonal cutter sweeps" : "Analytic stock and revolved profiles"
    }

    public struct Study: Encodable, Sendable {
        public let volumeMethod: String
        public let seconds, serialSeconds, savedSeconds, initialMM3, remainingMM3, wasteMM3: Double
        public let tools: [String]
        public let toolChanges: Int
        public let slots: [Slot]
        public let grip: Grip?
        public let issues: [Issue]
        public let readings: [Reading]
        public let requiredSignals: [String]
        public let resolution: Int
        public var acceptable: Bool { issues.isEmpty && readings.allSatisfy(\.passed) }
    }

    /// A design study assumes all external signals eventually arrive. Time excludes their waiting delays.
    public func study(_ schedule: Schedule, resolution: Int = 96) throws -> Study {
        let finish = try material(schedule,at:schedule.seconds,resolution:resolution,mesh:false)
        let tools = operations.compactMap { $0.tool?.name }
        var inputs = Set<String>(), emitted = Set<String>()
        for slot in schedule.slots {
            inputs.formUnion(Set(slot.waits).subtracting(emitted))
            emitted.formUnion(slot.sends)
        }
        return .init(volumeMethod:volumeMethod,seconds:schedule.seconds,serialSeconds:schedule.serialSeconds,
                     savedSeconds:max(0,schedule.serialSeconds-schedule.seconds),
                     initialMM3:finish.initialVolumeMM3,remainingMM3:finish.volumeMM3,wasteMM3:finish.removedMM3,
                     tools:Set(tools).sorted(),toolChanges:zip(tools,tools.dropFirst()).filter { $0 != $1 }.count,
                     slots:schedule.slots,grip:schedule.grip,issues:issues(schedule),
                     readings:try readings(schedule,until:schedule.seconds,resolution:resolution),
                     requiredSignals:inputs.sorted(),resolution:resolution)
    }

    public struct Option: Encodable, Sendable {
        public let index: Int
        public let feasible: Bool
        public let study: Study?
        public let failure: String?
    }
    public enum Goal: String, CaseIterable, Sendable, Codable { case time, waste, toolChanges }
    /// MOD-108. Rank only candidates that pass the declared checks. Preserve the input index for adoption.
    public static func compare(_ candidates: [Self], cell: RobotCell?, members: Set<CADID>,
                               goal: Goal, resolution: Int = 96) throws -> [Option] {
        guard (1...12).contains(candidates.count), (12...256).contains(resolution) else {
            throw ModelInputError("Compare up to 12 programs at 12–256 sectors.")
        }
        let results: [Option] = try candidates.enumerated().map { i, candidate in
            try Task.checkCancellation()
            do {
                let schedule = try candidate.schedule(cell:cell,members:members)
                let study = try candidate.study(schedule,resolution:resolution)
                return Option(index:i,feasible:study.acceptable,study:study,failure:nil)
            } catch is CancellationError { throw CancellationError() }
            catch { return Option(index:i,feasible:false,study:nil,failure:error.localizedDescription) }
        }
        func rank(_ s: Study) -> Double {
            switch goal {
            case .time: s.seconds
            case .waste: s.wasteMM3
            case .toolChanges: Double(s.toolChanges)
            }
        }
        return results.sorted { a,b in
            if a.feasible != b.feasible { return a.feasible }
            if let first = a.study, let second = b.study, a.feasible, rank(first) != rank(second) {
                return rank(first) < rank(second)
            }
            return a.index < b.index
        }
    }
}
