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

    func activeCuts(_ schedule: Schedule, at seconds: Double) throws -> [FactoryStock.Cut] {
        let timing = try fractions(schedule,at:seconds)
        return operations.indices.compactMap { i in
            guard var cut = operations[i].cut, timing[i] > 0 else { return nil }
            cut.end = cut.tip(at:timing[i])
            return cut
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
        let cuts = operations.indices.filter { operations[$0].cut != nil }
        var last: (progress: [Double], shape: FactoryStock.Result)?
        for slot in schedule.slots where slot.end <= seconds + 1e-9 {
            guard let probe = operations[slot.index].probe else { continue }
            try Task.checkCancellation()
            let timing = try fractions(schedule,at:slot.end), progress = cuts.map { timing[$0] }
            let shape: FactoryStock.Result
            if let last, last.progress == progress { shape = last.shape }
            else {
                shape = try material(schedule,at:slot.end,resolution:resolution)
                last = (progress,shape)
            }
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
        if let limit = blank.minimumWallMM {
            if let wall = try? blank.thinnestWall(operations.compactMap(\.cut)) {
                if wall < limit-1e-7 {
                    flag(nil,"thinWall","The thinnest radial wall including thread roots is below the limit.",
                         "Reduce the bore or increase the outside diameter at the limiting land.",wall,limit)
                }
            } else {
                flag(nil,"wallUnverified","No complete turned hollow profile to measure.",
                     "Check the bore and review milling or drilling separately.")
            }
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
            let feed = radial && c.kind != .bore ? max(0,workRadius - min(c.start.x,c.end.x) + (c.depth ?? 0)) : max(0,blank.length-z)
            if radial && (min(c.start.x,c.end.x) > workRadius || z > blank.length || max(c.start.z,c.end.z) < 0) {
                flag(i,"miss","The cut misses the blank.","Move the cutting edge into the available stock.")
            }
            if milling && !blank.intersectsCutter(c) {
                flag(i,"miss","The cutter misses the blank.","Check the work offset and cutting depth.")
            }
            if clamped, let f = fixture, let g = schedule.grip, z < g.contactMM {
                let j = f.kind == .viseY ? 1 : 0
                // Three jaws surround round stock, so any direction can reach them.
                let reach = f.kind == .chuck ? max(hypot(c.start.x,c.start.y),hypot(c.end.x,c.end.y)) : max(abs(c.start[j]),abs(c.end[j]))
                let spansJaw = milling ? reach + c.radius >= g.openingMM/2 :
                    c.kind != .bore || max(c.start.x,c.end.x) >= g.openingMM/2
                if spansJaw {
                    flag(i,"jaw","Cut enters the clamping zone.","Reverse the part or shorten the grip for this pass.",z,g.contactMM)
                }
            }
            // MOD-109. Require an existing coaxial opening throughout the proposed bore.
            if c.kind == .bore {
                let required = op.tool?.diameter ?? 0
                let prior = schedule.slots.filter { $0.end <= slot.start }.compactMap { operations[$0.index].cut }
                // Approach and overrun outside the stock need no opening.
                let low = max(0,z) + 1e-7, high = min(blank.length,max(c.start.z,c.end.z)) - 1e-7
                let openings = prior.compactMap { cut -> Double? in
                    guard min(cut.start.z,cut.end.z) <= low, max(cut.start.z,cut.end.z) >= high else { return nil }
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
        public fileprivate(set) var issues: [Issue]
        public fileprivate(set) var connections: [Connection] = []
        public let readings: [Reading]
        public let requiredSignals: [String]
        public let resolution: Int
        public var acceptable: Bool { issues.isEmpty && readings.allSatisfy(\.passed) }
    }

    /// A design study assumes all external signals eventually arrive. Time excludes their waiting delays.
    public func study(_ schedule: Schedule, resolution: Int = 96) throws -> Study {
        guard operations.allSatisfy({ $0.verifyEndDiameter != true && $0.probe?.sensor == nil && $0.interfaces?.isEmpty != false }) else {
            throw ModelInputError("Run the study with assembled geometry to measure attached interfaces.")
        }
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
        return ordered(results,goal:goal)
    }

    static func ordered(_ results: [Option], goal: Goal) -> [Option] {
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

// MARK: - MOD-110. Required connections and sensor datums

extension FactoryProgram {
    public struct Connection: Sendable, Encodable {
        public let index: Int
        public let kind: Interface.Kind
        public let first, second: CADID
        public let gapMM: Double?
        public let overlapMM3, engagementMM: Double?
        public let passed: Bool
    }

    /// Resolve contacts at the actual station stop. Clearance exceptions never suppress a required joint.
    public func measuredStudy(_ schedule: Schedule, bodies: [EvaluatedBody], using geometry: GeometryService,
                              resolution: Int = 96) async throws -> Study {
        var resolved = self
        for i in operations.indices { resolved.operations[i].verifyEndDiameter = nil }
        let machine = schedule.machine
        let groups = machine.links + machine.slides.map(\.bodies) + machine.loads.map(\.bodies)
        let objects = Dictionary(uniqueKeysWithValues:bodies.map { ($0.id,$0) })
        var results = [Connection]()
        for slot in schedule.slots {
            let i = slot.index, op = operations[i]
            guard op.probe?.sensor != nil || op.interfaces?.isEmpty == false else { continue }
            let frame = try machine.frame(at:slot.end)
            let poses = frame.transforms + frame.workpieces
            func pose(_ id: CADID) -> AssemblyRigidPose {
                guard let j = groups.firstIndex(where:{ $0.contains(id) }) else { return .identity }
                return poses[j]
            }
            func object(_ id: CADID) throws -> EvaluatedBody {
                guard let b = objects[id] else { throw ModelInputError("Restore the missing interface body at \(op.name).") }
                return b
            }
            func positioned(_ id: CADID) async throws -> Solid {
                let source = try object(id).scene.solid, p = pose(id)
                return p.isIdentity ? source : try await geometry.transform(source,by:p.editableTransform)
            }
            let work = pose(body)
            if var probe = op.probe, let id = probe.sensor {
                // Probe direction is specified on the home sensor. Find the centre of its leading face.
                let mesh = try object(id).scene.mesh
                let ray = simd_normalize(probe.direction)
                let tip = mesh.vertices.map { $0.position }
                guard let limit = tip.map({ simd_dot($0,ray) }).max() else {
                    throw ModelInputError("The probe has no measuring face.")
                }
                let face = tip.filter { limit-simd_dot($0,ray) < 1e-6 }
                guard face.count >= 3 else { throw ModelInputError("Aim the sensor along the normal to a flat measuring face.") }
                var low = face[0], high = low
                for p in face { low = simd_min(low,p); high = simd_max(high,p) }
                let sensor = pose(id)
                let start = sensor.point(mesh.origin + (low+high)/2)
                probe.start = basis.transpose * (work.inverse.point(start) - origin)
                probe.direction = basis.transpose * work.inverse.rotation.act(sensor.rotation.act(ray))
                probe.sensor = nil
                resolved.operations[i].probe = probe
            }
            var contactLands: [(start:Double,end:Double,radius:Double)]?
            for pin in op.interfaces ?? [] {
                try Task.checkCancellation()
                if let other = pin.second {
                    let a = try await positioned(pin.first), b = try await positioned(other)
                    let gap = try await geometry.clearance(between:a,and:b,includeOverlapMesh:false)
                    results.append(.init(index:i,kind:pin.kind,first:pin.first,second:other,
                                         gapMM:gap.distance,overlapMM3:gap.overlapVolume,engagementMM:nil,
                                         passed:gap.distance <= pin.tolerance + 1e-6 && gap.overlapVolume <= 1e-7))
                } else if let normal = pin.normal, let needed = pin.engagement {
                    let stockAxis = work.rotation.act(simd_normalize(axis)), outward = simd_normalize(normal)
                    guard abs(simd_dot(stockAxis,outward)) < 1e-6 else {
                        throw ModelInputError("Aim the contact normal radially outward at \(op.name).")
                    }
                    let tangent = simd_cross(stockAxis,outward), center = work.point(origin)
                    let mesh = try object(pin.first).scene.mesh, pad = pose(pin.first)
                    let points = mesh.vertices.map { vertex -> Point in
                        let v = pad.point(mesh.origin + vertex.position) - center
                        return [simd_dot(v,outward),simd_dot(v,tangent),simd_dot(v,stockAxis)]
                    }
                    guard let distance = points.map(\.x).min() else { throw ModelInputError("The pad has no contact face.") }
                    // Intersect actual contact triangles with the axial tangent line.
                    // A split pad or central relief must never count as a continuous seat.
                    let lines = Self.contactSpans(points,indices:mesh.indices,distance:distance)
                    if contactLands == nil {
                        contactLands = try blank.plainLands(after:activeCuts(schedule,at:slot.end))
                    }
                    var gap: Double?, engagement = 0.0
                    for land in contactLands ?? [] {
                        for line in lines {
                            let width = min(line.upperBound,land.end)-max(line.lowerBound,land.start)
                            guard width > 0 else { continue }
                            let delta = distance - land.radius
                            gap = min(gap ?? delta,delta)
                            if abs(delta) <= pin.tolerance + 1e-6 { engagement = max(engagement,width) }
                        }
                    }
                    results.append(.init(index:i,kind:pin.kind,first:pin.first,second:body,gapMM:gap,
                                         overlapMM3:nil,engagementMM:engagement,
                                         passed:abs(gap ?? .infinity) <= pin.tolerance + 1e-6 && engagement + 1e-6 >= needed))
                }
            }
            resolved.operations[i].interfaces = nil
        }
        var result = try resolved.study(schedule,resolution:resolution)
        result.issues += designIssues(bodies)
        result.connections = results
        for c in results where !c.passed {
            let op = operations[c.index]
            let correction = c.engagementMM == nil ? "Check bearing seating, mounting faces and drive alignment." :
                "Check the pad position and length of the plain land on the turned stock."
            result.issues.append(.init(index:c.index,code:c.kind.rawValue,
                message:"\(op.name) · Required \(c.kind.rawValue) connection failed.",correction:correction,
                availableMM:c.engagementMM ?? c.gapMM,neededMM:nil))
        }
        return result
    }
}

extension FactoryProgram {
    public static func compareMeasured(_ jobs: [Self], cell: RobotCell?, bodies: [EvaluatedBody],
                                       using geometry: GeometryService, goal: Goal, resolution: Int = 96) async throws -> [Option] {
        guard (1...12).contains(jobs.count) else { throw ModelInputError("Compare 1–12 setups.") }
        let ids = Set(bodies.map(\.id))
        var results = [Option]()
        for (i,job) in jobs.enumerated() {
            try Task.checkCancellation()
            do {
                let schedule = try job.schedule(cell:cell,members:ids)
                let study = try await job.measuredStudy(schedule,bodies:bodies,using:geometry,resolution:resolution)
                results.append(.init(index:i,feasible:study.acceptable,study:study,failure:nil))
            } catch is CancellationError { throw CancellationError() }
            catch { results.append(.init(index:i,feasible:false,study:nil,failure:error.localizedDescription)) }
        }
        return ordered(results,goal:goal)
    }
}

extension FactoryProgram {
    private static func contactSpans(_ points: [Point], indices: [UInt32], distance: Double) -> [ClosedRange<Double>] {
        var segments = [ClosedRange<Double>]()
        for i in stride(from:0,to:indices.count,by:3) {
            let triangle = (0..<3).map { points[Int(indices[i+$0])] }
            guard triangle.allSatisfy({ abs($0.x-distance) < 1e-6 }) else { continue }
            var z = [Double]()
            for j in 0..<3 {
                let a = triangle[j], b = triangle[(j+1)%3]
                if abs(a.y) < 1e-8 { z.append(a.z) }
                if a.y * b.y < 0 { z.append(a.z - a.y * (b.z-a.z)/(b.y-a.y)) }
            }
            if let low = z.min(), let high = z.max(), high > low { segments.append(low...high) }
        }
        var spans = [ClosedRange<Double>]()
        for next in segments.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
            if let last = spans.last, next.lowerBound <= last.upperBound + 1e-6 {
                spans[spans.count-1] = last.lowerBound...max(last.upperBound,next.upperBound)
            } else { spans.append(next) }
        }
        return spans
    }
}

extension FactoryProgram {
    /// MOD-115. Re-resolve the programmed station on the active part after
    /// each edit. Never use a nearest circle from a different setup or end.
    public func designIssues(_ bodies: [EvaluatedBody]) -> [Issue] {
        guard operations.contains(where: { $0.verifyEndDiameter == true }) else { return [] }
        let mesh = bodies.first { $0.id == body }?.scene.mesh
        let frame = basis
        var issues = [Issue]()
        for (i,op) in operations.enumerated() where op.verifyEndDiameter == true {
            guard let cut = op.cut else { continue }
            let rotary = cut.kind != .mill && cut.kind != .drill
            let local = rotary ? Point(0,0,cut.end.z) : cut.end
            let center = origin + frame * local
            let expected = 2 * (rotary ? cut.end.x : cut.radius)
            let diameters = mesh.map { designDiameters($0,center:center) } ?? []
            let nearest = diameters.min { abs($0-expected) < abs($1-expected) }
            if let nearest, abs(nearest-expected) <= 1e-5 { continue }
            issues.append(.init(index:i,code:"designDiameter",
                message:"\(op.name) · No matching Ø\(expected) design rim at the end of this cut.",
                correction:"Recheck the stock datum, workholding, final pass, drawing and inspection limits.",
                availableMM:nearest,neededMM:expected))
        }
        return issues
    }
    /// A Boolean can split one rim into several arcs at a face seam. Use
    /// analytic radii for dimensions and union their angular coverage. A
    /// notch, or two copies of a semicircle, must not count as a full bore.
    private func designDiameters(_ mesh: DisplayMesh, center: Point) -> [Double] {
        let frame = basis, tau = 2 * Double.pi
        func angle(_ local: Point) -> Double {
            let v = mesh.worldPoint(local)-center
            return atan2(simd_dot(v,frame.columns.1),simd_dot(v,frame.columns.0))
        }
        var radii = [UInt32:Double]()
        for e in mesh.circularEdges where simd_distance(mesh.worldPoint(e.center),center) < 1e-5 &&
            abs(simd_dot(e.normal,frame.columns.2)) > 0.999999 {
            radii[e.key] = e.radius
        }
        var coverage = [Double:[ClosedRange<Double>]]()
        for edge in mesh.edges {
            guard let r = radii[edge.key] else { continue }
            let diameter = coverage.keys.first { abs($0-2*r) < 1e-7 } ?? 2*r
            mesh.forEachDisplaySegment(of:edge) { a,b in
                let x = angle(a), y = angle(b)
                let lo = min(x,y), hi = max(x,y)
                if hi-lo > tau/2 {
                    coverage[diameter,default:[]].append(-Double.pi...lo)
                    coverage[diameter,default:[]].append(hi...Double.pi)
                } else {
                    coverage[diameter,default:[]].append(lo...hi)
                }
            }
        }
        return coverage.compactMap { diameter,arcs -> Double? in
            var cursor = -Double.pi
            for arc in arcs.sorted(by:{ $0.lowerBound < $1.lowerBound }) {
                guard arc.lowerBound <= cursor + 1e-7 else { return nil }
                cursor = max(cursor,arc.upperBound)
            }
            return cursor >= Double.pi-1e-7 ? diameter : nil
        }
    }
}
