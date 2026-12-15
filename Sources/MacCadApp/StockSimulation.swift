import Foundation
import MacCadCore
import MacCadPersistence

/// Nominal stock in the same coordinates as the verified setup. A step consumes
/// one side of a lathe profile or one family of matching plate stations.
/// The time base is the shop estimate, not a programmed machine feed.
struct StockSimulation {
    enum Setup {
        case lathe(TurningSetup.Report)
        case mill(MillSetup.Report)

        var originalIDs: [Int] {
            switch self {
            case .lathe(let r): r.operations.map(\.id)
            case .mill(let r): r.operations.map(\.id)
            }
        }
    }

    struct Step: Encodable, Identifiable {
        let id: Int
        let operation, side: String
        let removedMM3: Double
        var startSeconds = 0.0
        var endSeconds = 0.0
        var warnings: [String] = []
        var contacts: [Contact] = []
        var stations = 1
        var grooveResidualMM3: Double?
    }

    struct Contact: Encodable {
        let station: Int
        let object, obstacle: String
        let clearanceMM: Double
    }

    struct State: Encodable {
        let fraction, elapsedSeconds, cycleSeconds: Double
        let operationID, station: Int
        let cutFraction, stockMM3, removedMM3, remainingMM3, excessMM3: Double
        let tool: Tool?
        let cycleCost, costPerPart, batchCost: Double
    }

    /// Plate feed is measured from the entry face. Lathe X starts on the left
    /// face. For external cuts radiusMM is the work radius, not a tool radius.
    struct Tool: Encodable {
        let kind: String
        let xMM, yMM, depthMM, diameterMM, holderDiameterMM, projectionMM: Double
        var noseRadiusMM, fluteMM, tipDepthMM, coneMM: Double?
        var edgeCenterXMM, edgeCenterYMM: Double?
    }

    let setup: Setup
    let steps: [Step]
    let estimate: ShopEstimate
    let stock, removal, grip, length, noseRadiusMM: Double
    let warnings: [String]
    var cycleSeconds: Double { steps.last?.endSeconds ?? 0 }
    var sequence: [Int] { steps.map(\.id).filter { $0 != 0 } }

    init(_ setup: Setup, sequence: [Int]? = nil, grip: Double? = nil, noseRadiusMM: Double? = nil) throws {
        self.setup = setup
        let original = setup.originalIDs
        let ids = sequence ?? original
        guard !ids.isEmpty, ids.count == original.count, Set(ids) == Set(original) else {
            throw MCPFailure("Supply every operation ID exactly once. A blank without cuts has no playback.")
        }
        let quote: ShopEstimate
        var ordered = [Step]()
        var baseWarnings: [String]
        switch setup {
        case .lathe(let r):
            let machine = r.machine
            let nose = noseRadiusMM ?? min(0.4,machine.toolWidthMM/2,machine.barDiameterMM/2)
            guard (0...min(machine.toolWidthMM,machine.barDiameterMM)/2).contains(nose) else {
                throw MCPFailure("Insert nose radius must fit the insert width and boring bar.")
            }
            self.noseRadiusMM = nose
            stock = r.stockVolumeMM3
            removal = r.removalMM3
            let width = r.operations.map(\.endMM).max() ?? 0
            length = width
            let grip = grip ?? min(8,width/10)
            guard width > 0, (0...width).contains(grip) else { throw MCPFailure("Choose chuck grip from zero to the finished length in mm.") }
            self.grip = grip
            guard let quoted = try r.quoted(r.estimate?.rates ?? .init()).estimate else { throw MCPFailure("Missing setup estimate.") }
            quote = quoted
            baseWarnings = r.warnings
            // Both end allowances are faced before the first profile pass.
            // Account for that material, including its cycle time, explicitly.
            let prep = Double.pi * pow(machine.stockDiameterMM/2,2) * (machine.stockLengthMM - width)
            if prep > 0 {
                ordered.append(.init(id:0,operation:"Face ends",side:"Prep",removedMM3:prep))
            }
            let table = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
            var completed = Set<Int>()
            for id in ids {
                guard let op = table[id] else { throw MCPFailure("Unknown turning operation.") }
                let bore = op.operation.hasPrefix("Bore")
                let full = Self.frustum(machine.stockDiameterMM,machine.stockDiameterMM,op.endMM-op.startMM)
                let profile = Self.frustum(op.firstDiameterMM,op.lastDiameterMM,op.endMM-op.startMM)
                var step = Step(id:id,operation:op.operation,side:op.side,removedMM3:max(0,bore ? profile : full-profile))
                if let issue = op.issue { step.warnings.append(issue) }
                if op.operation == "Groove", nose > 0 {
                    let before = r.operations.first { !$0.operation.hasPrefix("Bore") && $0.endMM == op.startMM }
                    let after = r.operations.first { !$0.operation.hasPrefix("Bore") && $0.startMM == op.endMM }
                    let root = op.firstDiameterMM
                    if let before, let after, machine.toolWidthMM <= op.endMM-op.startMM,
                       min(before.lastDiameterMM,after.firstDiameterMM) >= root+2*nose {
                        // Revolve both uncut quarter-circle corners about X.
                        let first = nose*nose*(1-Double.pi/4)
                        let second = nose*nose*nose*(5.0/3-Double.pi/2)
                        let residual = 2*Double.pi*(root*first+second)
                        step.grooveResidualMM3 = residual
                        step.warnings.append("R\(nose.formatted()) insert leaves \(residual.formatted(.number.precision(.fractionLength(3)))) mm³ at both square groove roots combined.")
                    } else {
                        step.warnings.append("Review insert width and nose radius at square groove corners.")
                    }
                }
                if op.side != "Review" {
                    let left = op.side == "Left"
                    let reach = left ? op.endMM : width-op.startMM
                    if bore {
                        // A boring bar must traverse already-open upstream lands.
                        let blocked = r.operations.filter {
                            $0.operation.hasPrefix("Bore") && !completed.contains($0.id) &&
                            (left ? $0.endMM <= op.startMM : $0.startMM >= op.endMM)
                        }
                        if !blocked.isEmpty {
                            step.warnings.append("Open the intervening bore first · edges " + blocked.map { String($0.id) }.joined(separator:", "))
                        }
                    } else if grip > 0 {
                        let margin = width - grip - reach - machine.toolWidthMM/2
                        if margin <= 0 {
                            step.contacts.append(.init(station:1,object:"Insert",obstacle:"Chuck jaws",clearanceMM:margin))
                        }
                    }
                } else {
                    step.warnings.append("No verified entry side. Chuck contact unresolved.")
                }
                ordered.append(step)
                completed.insert(id)
            }
        case .mill(let r):
            guard grip == nil else { throw MCPFailure("Chuck grip applies only to turning.") }
            guard noseRadiusMM == nil else { throw MCPFailure("Insert nose radius applies only to turning.") }
            self.noseRadiusMM = 0
            self.grip = 0
            stock = r.stockVolumeMM3
            removal = r.removalMM3
            length = r.widthMM
            guard let quoted = try r.quoted(r.estimate?.rates ?? .init()).estimate else { throw MCPFailure("Missing setup estimate.") }
            quote = quoted
            baseWarnings = r.warnings
            let table = Dictionary(uniqueKeysWithValues:r.operations.map { ($0.id,$0) })
            var pilot = Set<Int>()
            for id in ids {
                guard let op = table[id] else { throw MCPFailure("Unknown milling operation.") }
                guard op.group != 0 || ordered.isEmpty else { throw MCPFailure("Square and face before milling the features.") }
                if op.kind == "Counterbore" || op.kind == "Countersink" {
                    guard pilot.contains(op.group) else { throw MCPFailure("Cut the pilot before recess \(id).") }
                } else { pilot.insert(op.group) }
                var step = Step(id:id,operation:op.kind,side:op.side,removedMM3:op.removedMM3)
                step.stations = max(1,op.centers.count)
                step.warnings = op.warnings
                step.contacts = Self.contacts(op,in:r)
                ordered.append(step)
            }
        }
        guard abs(ordered.reduce(0) { $0+$1.removedMM3 } - removal) <= max(1e-5,stock*1e-7) else {
            throw MCPFailure("Profile cuts do not reconcile with the verified stock. Review the recovered section.")
        }
        let rates = quote.rates
        var elapsed = 0.0, setups = 0, count = 0
        var side: String?
        for i in ordered.indices {
            let op = ordered[i]
            if op.side != side { setups += 1; side = op.side }
            count += op.stations
            ordered[i].startSeconds = elapsed
            elapsed += Double(op.stations)*rates.secondsPerStation + op.removedMM3 * 0.06 / rates.removalCM3PerMinute
            ordered[i].endSeconds = elapsed
        }
        if ordered.contains(where: { !$0.contacts.isEmpty }) {
            baseWarnings.append("Fixture contact predicted. Revise the setup before machining.")
        }
        warnings = baseWarnings
        steps = ordered
        estimate = try ShopEstimate(stock:stock,removal:removal,setups:setups,stations:count,
                                    rates:rates,review:baseWarnings + ordered.flatMap(\.warnings),tooling:quote.tooling,
                                    inspectionFailed:quote.screening == "inspectionFailed")
    }

    private static func frustum(_ d0: Double,_ d1: Double,_ l: Double) -> Double {
        Double.pi * l * (d0*d0 + d0*d1 + d1*d1) / 12
    }

    private static func contacts(_ op: MillSetup.Operation, in r: MillSetup.Report) -> [Contact] {
        let m = r.machine
        guard m.jawHeightMM > 0, m.jawWidthMM > 0 else { return [] }
        let cutter = r.cutter(for:op)
        var contacts = [Contact]()
        for (i,station) in op.centers.enumerated() {
            for (side,offset) in [("−Y jaw",station.y),("+Y jaw",r.heightMM-station.y)] {
                let margins = cutter.margins(offset:offset,thickness:r.thicknessMM,depth:op.depthMM)
                for (part,margin) in [("Cutter",margins.cutter),("Holder",margins.holder)] {
                    if margin <= 0 { contacts.append(.init(station:i+1,object:part,obstacle:side,clearanceMM:margin)) }
                }
            }
        }
        return contacts
    }

    func state(at fraction: Double) throws -> State {
        guard (0...1).contains(fraction) else { throw MCPFailure("Use a simulation fraction between 0 and 1.") }
        let elapsed = fraction * cycleSeconds
        let index = fraction == 1 ? steps.count-1 : (steps.firstIndex { elapsed < $0.endSeconds } ?? 0)
        let step = steps[index]
        let duration = (step.endSeconds-step.startSeconds)/Double(step.stations)
        let local = elapsed-step.startSeconds
        let station = duration > 0 ? min(step.stations-1,Int(local/duration)) : 0
        let cutTime = duration-estimate.rates.secondsPerStation
        let p = fraction == 1 ? 1 : (cutTime > 0 ? min(1,max(0,1-(duration*Double(station+1)-local)/cutTime)) : 0)
        let before = steps.prefix(index).reduce(0.0) { $0+$1.removedMM3 }
        let cut = before + step.removedMM3*(Double(station)+p)/Double(step.stations)
        let removed = fraction == 1 ? removal : min(removal,max(0,cut))
        let tool = pose(step,station:station,fraction:p)
        return .init(fraction:fraction,elapsedSeconds:elapsed,cycleSeconds:cycleSeconds,operationID:step.id,
                     station:station+1,cutFraction:p,stockMM3:stock,removedMM3:removed,
                     remainingMM3:stock-removed,excessMM3:removal-removed,tool:tool,
                     cycleCost:elapsed * estimate.rates.hourly/3600,costPerPart:estimate.costPerPart,batchCost:estimate.batchCost)
    }

    /// A linear feed would change the chip rate on a taper. Invert the volume
    /// integral so that the animated front agrees with the quoted removal rate.
    static func advance(_ op: TurningSetup.Operation, blank: Double, fraction: Double) -> Double {
        let right = op.side == "Right"
        if fraction == 0 || fraction == 1 || op.firstDiameterMM == op.lastDiameterMM { return fraction }
        let start = right ? op.lastDiameterMM : op.firstDiameterMM
        let end = right ? op.firstDiameterMM : op.lastDiameterMM
        func volume(_ t:Double) -> Double {
            let d = start+(end-start)*t
            let inside = frustum(start,d,t)
            return op.operation.hasPrefix("Bore") ? inside : frustum(blank,blank,t)-inside
        }
        var low = 0.0, high = 1.0
        let target = fraction*volume(1)
        for _ in 0..<34 {
            let mid = (low+high)/2
            if volume(mid) < target { low = mid } else { high = mid }
        }
        return (low+high)/2
    }

    func depthFraction(_ op: MillSetup.Operation, in r: MillSetup.Report, fraction: Double) -> Double {
        guard op.kind == "Countersink", let pilot = r.dimensions["group_\(op.group)_diameter"] else { return fraction }
        // The conical tool grows from the pilot diameter as it enters.
        let delta = op.diameterMM - pilot
        func volume(_ t:Double) -> Double { t*t*(3*pilot+delta*t) }
        var lo = 0.0, hi = 1.0
        for _ in 0..<34 {
            let mid = (lo+hi)/2
            if volume(mid) < fraction * volume(1) { lo = mid } else { hi = mid }
        }
        return fraction == 0 || fraction == 1 ? fraction : (lo+hi)/2
    }

    private func pose(_ step: Step, station: Int, fraction: Double) -> Tool? {
        switch setup {
        case .lathe(let r):
            guard let op = r.operations.first(where: { $0.id == step.id }) else { return nil }
            let t = Self.advance(op,blank:r.machine.stockDiameterMM,fraction:fraction)
            let f = op.side == "Right" ? 1-t : t
            let bore = op.operation.hasPrefix("Bore")
            let x = op.startMM + (op.endMM-op.startMM)*f
            let radius = (op.firstDiameterMM+(op.lastDiameterMM-op.firstDiameterMM)*f)/2
            let slope = (op.lastDiameterMM-op.firstDiameterMM)/(2*(op.endMM-op.startMM))
            let shift = (bore ? -1 : 1)*noseRadiusMM/sqrt(1+slope*slope)
            var centerX = x-slope*shift
            if op.operation == "Groove" {
                let half = min(r.machine.toolWidthMM,op.endMM-op.startMM)/2
                centerX = min(op.endMM-half,max(op.startMM+half,centerX))
            }
            return .init(kind:bore ? "Boring bar" : "Insert",xMM:x,yMM:radius,
                         depthMM:0,diameterMM:bore ? r.machine.barDiameterMM : r.machine.toolWidthMM,
                         holderDiameterMM:r.machine.barDiameterMM,projectionMM:r.machine.reachMM,noseRadiusMM:noseRadiusMM,
                         edgeCenterXMM:centerX,edgeCenterYMM:radius+shift)
        case .mill(let r):
            guard let op = r.operations.first(where: { $0.id == step.id }), !op.centers.isEmpty else { return nil }
            let center = op.centers[station], sink = op.kind == "Countersink"
            let f = depthFraction(op,in:r,fraction:fraction)
            let cutter = r.cutter(for:op)
            let orbit = cutter.orbit
            let angle = 4 * Double.pi * f
            return .init(kind:sink ? "Countersink" : "End mill", xMM:center.x+orbit*cos(angle), yMM:center.y+orbit*sin(angle),
                         depthMM:op.depthMM*f,diameterMM:sink ? r.machine.sinkMM : r.machine.cutterMM,
                         holderDiameterMM:r.machine.holderMM,projectionMM:r.machine.reachMM,fluteMM:r.machine.fluteMM,
                         tipDepthMM:op.depthMM*f+cutter.tip,coneMM:cutter.cone)
        }
    }
}

extension MacCadMCP {
    static var simulateStockTool: Tool {
        tool("simulate_stock", "Simulate nominal removal on a verified turned body or drilled plate. Use fraction 0…1 of cycle time (default 1), optional sequence of all operation IDs from recognize_turning or recognize_plate, and costing as in those tools. Lathe end facing is prepended automatically. latheMachine and millMachine use their respective machine schemas. chuckGripMM applies to lathe only. Returns the active tool, remaining stock, step times, warnings, fixture contacts and estimate. Includes plan features, reach, stock utilization and inspection checks. Use autoSequence instead of sequence to group cuts by approach and tool. stockPitchMM rounds stock up with machining allowance, replacing supplied stock dimensions. noseRadiusMM applies to lathe only. readings use recognition keys. Export PNG frame or dimensioned PDF setup and inspection sheets to an absolute path. No machine code or cutter path verification.",
             ["revision":integer,"body":string,"process":choice(["lathe","mill"]),"fraction":range(0...1),
              "sequence":["type":"array","items":integer],"costing":costingInput,
              "autoSequence":boolean,"stockPitchMM":number,"noseRadiusMM":number,"readings":readingInput,
              "chuckGripMM":number,"latheMachine":machineInput,"millMachine":millMachine,
              "path":string,"overwrite":boolean], requiring:["revision","body","process"])
    }

    func simulateStock(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let process: String = try args.required("process")
        let body: String = try args.required("body")
        let fraction: Double = try args.optional("fraction") ?? 1
        let rates: ShopEstimate.Rates = try args.optional("costing") ?? .init()
        let order: [Int]? = try args.optional("sequence")
        let grip: Double? = try args.optional("chuckGripMM")
        let auto = try args.optional("autoSequence") ?? false
        guard order == nil || !auto else { throw MCPFailure("Choose autoSequence or supply sequence, not both.") }
        let pitch: Double? = try args.optional("stockPitchMM")
        let nose: Double? = try args.optional("noseRadiusMM")
        let readings: [TurningSetup.Reading] = try args.optional("readings") ?? []
        let setup: StockSimulation.Setup, source: InspectionSource
        guard args.values["path"] != nil || args.values["overwrite"] == nil else { throw MCPFailure("Specify a PNG or PDF path to use overwrite.") }
        switch process {
        case "mill" where args.values["latheMachine"] == nil && grip == nil:
            let verified = try await verifiedPlate(args,in:window.sceneDocument)
            source = verified.source
            var machine = try args.optional("millMachine") ?? MillSetup.sample(verified.plate)
            if let pitch { machine = try BlankSelection.mill(machine,for:verified.plate,pitch:pitch) }
            setup = .mill(try MillSetup.plan(verified.plate,volume:verified.volume,machine:machine,readings:readings).quoted(rates))
        case "lathe" where args.values["millMachine"] == nil:
            let inspected = try await inspectTurning(args,in:window.sceneDocument)
            source = inspected.source
            let profile = inspected.profile(linked:true)
            var tooling = try args.optional("latheMachine") ?? TurningSetup.sample(profile)
            if let pitch { tooling = try BlankSelection.lathe(tooling,for:profile,pitch:pitch) }
            setup = .lathe(try TurningSetup.plan(profile,volume:inspected.turning.volume,tooling:tooling,readings:readings).quoted(rates))
        default:
            throw MCPFailure("Choose lathe or mill with only the matching machine settings.")
        }
        let simulation = try StockSimulation(setup,sequence:auto ? setup.suggestedSequence : order,grip:grip,noseRadiusMM:nose)
        let plan = ManufacturingPlan(simulation)
        let state = try simulation.state(at:fraction)
        var result = source.details
        result["body"] = body
        result["process"] = process
        result["sequence"] = simulation.sequence
        result["plan"] = try json(plan)
        result["steps"] = try json(simulation.steps)
        result["estimate"] = try json(simulation.estimate)
        result["frame"] = try json(state)
        result["scope"] = "Nominal profiles and circular cuts at constant removal rate. Fixtures use conservative envelopes. Material totals assume all steps succeed, even at contact. No machine trajectories or cutting physics."
        switch setup {
        case .lathe(let r):
            result["chuckGripMM"] = simulation.grip
            result["noseRadiusMM"] = simulation.noseRadiusMM
            result["latheMachine"] = try json(r.machine)
        case .mill(let r):
            result["millMachine"] = try json(r.machine)
        }
        if args.values["path"] != nil {
            let url = try args.path(extensions:["png","pdf"])
            let overwrite = try args.optional("overwrite") ?? false
            let data: Data
            if url.pathExtension.lowercased() == "pdf" {
                let manifest = source.part.package.manifest
                let name = manifest.bodies.first { $0.id.description == body }?.name ?? body
                let packet = SetupPacket(simulation,plan:plan,source:"\(name)   /   Rev \(manifest.revision)")
                data = try packet.pdf()
                result["pages"] = packet.pages.count
            } else {
                data = try StockSimulationFrame(simulation:simulation,state:state).png()
            }
            try await withModelExportTicket(in:window) { ticket in
                try source.validate()
                try await STEPDestination.write(to:url,replacingExisting:overwrite,beforeReplacement:{ try ticket.validate() }) { staged in
                    try data.write(to:staged)
                }
            }
            result["path"] = url.path
        }
        return result
    }
}
