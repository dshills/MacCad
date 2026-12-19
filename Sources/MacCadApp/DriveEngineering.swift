import Foundation
import MacCadCore

/// Steady forward power flow, followed by a two-plane output shaft calculation.
/// Distances are measured along the shaft from support A toward support B.
enum DriveEngineering {
    typealias Alloy = LoadOptimization.Alloy
    enum Kind: String, Codable, CaseIterable {
        case spur, bevel, worm, planetary
        var title: String {
            switch self {
            case .spur: "Parallel gears"
            case .bevel: "90° bevel"
            case .worm: "Worm"
            case .planetary: "Fixed ring"
            }
        }
    }
    struct Stage: Codable, Equatable {
        var kind: Kind
        var driverTeeth: Int, drivenTeeth: Int
        var moduleMM: Double
        var efficiency = 0.97, lashMM = 0.06, pressureDegrees = 20.0
        var spiralDegrees = 0.0, taper = 0.0, planets = 1
        static let nautilus = [
            Stage(kind: .bevel, driverTeeth: 24, drivenTeeth: 32, moduleMM: 4, spiralDegrees: -20, taper: 0.30),
            Stage(kind: .planetary, driverTeeth: 20, drivenTeeth: 60, moduleMM: 4.5, efficiency: 0.96, planets: 4),
            Stage(kind: .bevel, driverTeeth: 20, drivenTeeth: 36, moduleMM: 4, spiralDegrees: -20, taper: 0.30)
        ]
        static func sample(_ kind: Kind) -> Stage {
            switch kind {
            case .spur: Stage(kind: .spur, driverTeeth: 20, drivenTeeth: 40, moduleMM: 3)
            case .worm: Stage(kind: .worm, driverTeeth: 2, drivenTeeth: 40, moduleMM: 3, efficiency: 0.72, spiralDegrees: 12)
            case .planetary: nautilus[1]
            case .bevel: nautilus[0]
            }
        }

        func validate() throws {
            guard (1...600).contains(driverTeeth), (4...600).contains(drivenTeeth),
                  (0.05...100).contains(moduleMM), (0.01...1).contains(efficiency),
                  (0...moduleMM).contains(lashMM), (5...45).contains(pressureDegrees),
                  (-60...60).contains(spiralDegrees), (0...0.6).contains(taper),
                  kind == .worm || driverTeeth >= 4, kind == .bevel || taper == 0,
                  kind == .planetary || planets == 1 else {
                throw MCPFailure("Check tooth counts, 0.05–100 mm module, efficiency, backlash ≤ module and angles. Only bevel gears have taper.")
            }
            if kind == .planetary {
                let delta = drivenTeeth - driverTeeth
                guard delta >= 8, delta.isMultiple(of: 2), spiralDegrees == 0,
                      (2...8).contains(planets), (driverTeeth + drivenTeeth).isMultiple(of: planets),
                      Double(driverTeeth + delta / 2) * sin(.pi / Double(planets)) > Double(delta / 2 + 2) else {
                    throw MCPFailure("Check planetary spacing and phasing. Use a larger ring, an integer planet tooth count and 2–8 equally spaced planets.")
                }
            }
        }
    }

    struct Inputs: Codable, Equatable {
        var inputNm = 12.0, inputRPM = 1200.0
        var spanMM = 64.0, gearMM = -40.0, couplingMM = 131.0
        var insideMM = 14.0, preloadN = 250.0, thrustN = 1200.0
        var propRadialN = 0.0, axialFactor = 1.5
        var leftSpeedFraction = 1.0, differentialEfficiency = 0.98
        var steelCostKg = 4.0, aluminumCostKg = 8.0, titaniumCostKg = 45.0
        var bearingCost = 25.0

        func cost(_ alloy: Alloy) -> Double {
            switch alloy {
            case .steel: steelCostKg
            case .aluminum: aluminumCostKg
            case .titanium: titaniumCostKg
            }
        }
    }

    struct Limits: Codable, Equatable {
        var minLifeHours = 5000.0, minStaticFactor = 1.5, minYieldFactor = 2.0
        var maxDeflectionMM = 0.1, maxBearingODMM = 80.0, minWallMM = 2.5
        var minRemainingPreloadN = 0.0, maxBacklashDegrees = 0.5
        var maxMassKg = 5.0, maxCost = 500.0
    }

    /// The same field list drives the editable controls and the MCP schemas.
    struct Field<T> {
        let key: String, title: String, path: WritableKeyPath<T, Double>, range: ClosedRange<Double>
        init(_ key: String, _ title: String, _ path: WritableKeyPath<T, Double>, _ range: ClosedRange<Double>) {
            self.key = key; self.title = title; self.path = path; self.range = range
        }
        func check(_ value: T) throws {
            guard range.contains(value[keyPath: path]) else {
                throw MCPFailure("\(title) must be in \(range.lowerBound)–\(range.upperBound).")
            }
        }
    }
    static var inputFields: [Field<Inputs>] { [
        .init("inputNm", "Input torque · N·m", \.inputNm, 0.001...1e6),
        .init("inputRPM", "Motor speed · rpm", \.inputRPM, 0.01...1e6),
        .init("spanMM", "Bearing span · mm", \.spanMM, 1...1e4),
        .init("gearMM", "Gear from A · mm", \.gearMM, -1e4...1e4),
        .init("couplingMM", "Output from A · mm", \.couplingMM, -1e4...1e4),
        .init("insideMM", "Through bore · mm", \.insideMM, 0...39.99),
        .init("preloadN", "Pair preload · N", \.preloadN, 0...1e6),
        .init("thrustN", "External thrust · N", \.thrustN, -1e7...1e7),
        .init("propRadialN", "Radial at output · N", \.propRadialN, -1e7...1e7),
        .init("axialFactor", "Axial load multiplier", \.axialFactor, 0.1...10),
        .init("leftSpeedFraction", "Left / carrier speed", \.leftSpeedFraction, 0...2),
        .init("differentialEfficiency", "Differential efficiency", \.differentialEfficiency, 0.01...1),
        .init("steelCostKg", "Steel cost / kg", \.steelCostKg, 0...1e6),
        .init("aluminumCostKg", "Aluminum cost / kg", \.aluminumCostKg, 0...1e6),
        .init("titaniumCostKg", "Titanium cost / kg", \.titaniumCostKg, 0...1e6),
        .init("bearingCost", "Cost per bearing", \.bearingCost, 0...1e6)
    ] }
    static var limitFields: [Field<Limits>] { [
        .init("minLifeHours", "Minimum L10 · h", \.minLifeHours, 0...1e10),
        .init("minStaticFactor", "Min. bearing factor", \.minStaticFactor, 0...1e5),
        .init("minYieldFactor", "Min. shaft factor", \.minYieldFactor, 0...1e5),
        .init("maxDeflectionMM", "Deflection limit · mm", \.maxDeflectionMM, 0...1e5),
        .init("maxBearingODMM", "Bearing OD limit · mm", \.maxBearingODMM, 1...1e4),
        .init("minWallMM", "Minimum wall · mm", \.minWallMM, 0...20),
        .init("minRemainingPreloadN", "Retained preload · N", \.minRemainingPreloadN, 0...1e6),
        .init("maxBacklashDegrees", "Backlash limit · °", \.maxBacklashDegrees, 0...360),
        .init("maxMassKg", "Shaft mass limit · kg", \.maxMassKg, 0...1e6),
        .init("maxCost", "Cost limit", \.maxCost, 0...1e9)
    ] }

    struct Mesh: Encodable {
        let kind: Kind
        let ratio, outputRPM, outputNm, lossW, outputPowerW, backlashDegrees: Double
        let meanPitchMM, tangentialN, radialN, axialN: Double
        let planetTeeth: Int?
    }
    struct Differential: Encodable {
        let leftRPM, rightRPM, torquePerSideNm, leftPowerW, rightPowerW, lossW: Double
    }
    struct Drive: Encodable {
        let stages: [Mesh]
        let inputPowerW, ratio, efficiency, outputNm, outputRPM, outputPowerW, lossW, outputBacklashDegrees: Double
        let differential: Differential?
    }

    static func solve(_ stages: [Stage], inputs v: Inputs, differential: Bool) throws -> Drive {
        guard (1...8).contains(stages.count) else { throw MCPFailure("Use 1–8 gear stages.") }
        for field in inputFields { try field.check(v) }
        var speed = v.inputRPM, torque = v.inputNm, lash = 0.0, ratio = 1.0
        let watts = torque * speed * .pi / 30
        var flow = watts
        var rows: [Mesh] = []
        for (i, stage) in stages.enumerated() {
            do { try stage.validate() }
            catch { throw MCPFailure("Stage \(i + 1) · \(error.localizedDescription)") }
            let planetary = stage.kind == .planetary
            let teeth = Double(stage.drivenTeeth), pinion = Double(stage.driverTeeth)
            let reduction = teeth / pinion + (planetary ? 1 : 0)
            let mean = stage.moduleMM * teeth * (1 - stage.taper / 2)
            ratio *= reduction
            guard (1e-5...1e6).contains(ratio) else { throw MCPFailure("Keep cumulative ratio between 0.00001 and 1,000,000.") }
            speed /= reduction
            let sunTorque = torque
            torque *= reduction * stage.efficiency
            let loss = flow * (1 - stage.efficiency)
            flow *= stage.efficiency
            // For a fixed ring, two equal tangential clearances at their
            // respective pitch circles reflect to the carrier via the sun.
            let localLash = planetary ? 4 * stage.lashMM / (stage.moduleMM * (teeth + pinion)) : 2 * stage.lashMM / mean
            lash = lash / reduction + localLash * 180 / .pi
            let beta = stage.spiralDegrees * .pi / 180
            let cone = stage.kind == .bevel ? atan(teeth / pinion) : 0
            let ft = planetary ? 2000 * sunTorque / (stage.moduleMM * pinion * Double(stage.planets)) : 2000 * torque / mean
            let separation = ft * tan(stage.pressureDegrees * .pi / 180) / cos(beta)
            let helix = ft * tan(beta)
            rows.append(.init(kind: stage.kind, ratio: reduction, outputRPM: speed, outputNm: torque,
                              lossW: loss, outputPowerW: flow, backlashDegrees: lash, meanPitchMM: mean,
                              tangentialN: ft, radialN: separation * cos(cone) - helix * sin(cone),
                              axialN: separation * sin(cone) + helix * cos(cone),
                              planetTeeth: planetary ? (stage.drivenTeeth - stage.driverTeeth) / 2 : nil))
        }
        var split: Differential?
        if differential {
            let side = torque * v.differentialEfficiency / 2
            let left = speed * v.leftSpeedFraction, right = speed * (2 - v.leftSpeedFraction)
            split = Differential(leftRPM: left, rightRPM: right, torquePerSideNm: side,
                                 leftPowerW: left * side * .pi / 30, rightPowerW: right * side * .pi / 30,
                                 lossW: flow * (1 - v.differentialEfficiency))
        }
        return Drive(stages: rows, inputPowerW: watts, ratio: ratio, efficiency: flow / watts, outputNm: torque,
                     outputRPM: speed, outputPowerW: flow, lossW: watts - flow, outputBacklashDegrees: lash, differential: split)
    }

    struct Reaction: Encodable {
        let radialN, axialN, equivalentN: Double
        let lifeHours, staticFactor: Double?

        init(radial: Double, axial: Double, bearing: CatalogBearing, inputs: Inputs, rpm: Double) {
            radialN = radial; axialN = axial
            equivalentN = radial + inputs.axialFactor * axial
            // A vanishing load can underflow its life calculation's denominator.
            // Omit ratings above the representable range just as for an unloaded bearing.
            let life = pow(bearing.dynamicN / equivalentN, 3) * 1e6 / (60 * rpm)
            let factor = bearing.staticN / equivalentN
            lifeHours = life.isFinite ? life : nil
            staticFactor = factor.isFinite ? factor : nil
        }
    }
    struct Station: Encodable {
        let xMM, deflectionMM, bendingNm: Double
    }
    struct Option: Encodable {
        let bearing: String
        let material: Alloy
        let shaftMM, insideMM, preloadN, remainingPreloadN: Double
        let massKg, estimatedCost, peakDeflectionMM, peakStationMM, maxStressMPa, yieldFactor: Double
        let lifeHours, staticFactor: Double?
        let violations: [String]
    }
    struct Report: Encodable {
        let drive: Drive
        let supportA, supportB: Reaction
        let result: Option
        let trace: [Station]
        let notes: [String]
    }

    struct Study: Equatable {
        var stages = Stage.nautilus
        var inputs = Inputs()
        var limits = Limits()
        var bearing = "7208BW"
        var material = Alloy.steel
        var differential = false

        func run() throws -> Report {
            for field in limitFields { try field.check(limits) }
            guard let stock = CatalogBearing.all.first(where: { $0.code == bearing }) else {
                throw MCPFailure("Choose a bearing code from the mechanical catalog.")
            }
            guard inputs.insideMM < stock.bore else { throw MCPFailure("Through bore must be smaller than the bearing seat.") }
            let drive = try solve(stages, inputs: inputs, differential: differential)
            let shaft = try Shaft(drive: drive, v: inputs)
            return shaft.analyze(stock, material, limits: limits, trace: true)
        }
    }

    private typealias Vector = SIMD2<Double>
    private struct Shaft {
        let drive: Drive, v: Inputs, mesh: Mesh
        let left, right, point, prop, couple: Vector
        let stations: [Double], axial: Double

        init(drive: Drive, v: Inputs) throws {
            guard let mesh = drive.stages.last else { throw MCPFailure("Specify an output stage.") }
            guard abs(v.gearMM - v.couplingMM) >= 0.01 else { throw MCPFailure("Separate the input gear and load stations by at least 0.01 mm.") }
            self.drive = drive; self.v = v; self.mesh = mesh
            // A balanced carrier transmits torque without a net lateral mesh load.
            let carrier = mesh.kind == .planetary
            point = carrier ? .zero : Vector(mesh.radialN, mesh.tangentialN)
            prop = Vector(v.propRadialN, 0)
            let thrust = carrier ? 0 : mesh.axialN
            axial = v.thrustN + thrust
            couple = Vector(thrust * mesh.meanPitchMM / 2, 0)
            right = (point * v.gearMM + prop * v.couplingMM - couple) / v.spanMM
            left = point + prop - right
            stations = Set([0, v.spanMM, v.gearMM, v.couplingMM]).sorted()
        }

        // Integrate M/EI twice in two bending planes with Macaulay brackets.
        // Subtract the chord through supports A and B to enforce y(0)=y(L)=0.
        private func free(_ x: Double) -> Vector {
            let gear = max(0, x - v.gearMM)
            let forces = point * pow(gear, 3) + prop * pow(max(0, x - v.couplingMM), 3)
            let reactions = left * pow(max(0, x), 3) + right * pow(max(0, x - v.spanMM), 3)
            return (forces - reactions + couple * (3 * gear * gear)) / 6
        }

        func analyze(_ bearing: CatalogBearing, _ alloy: Alloy, limits: Limits, trace: Bool) -> Report {
            func length(_ p: Vector) -> Double { hypot(p.x, p.y) }
            let d = bearing.bore, bore = v.insideMM
            let inertia = Double.pi * (pow(d, 4) - pow(bore, 4)) / 64
            let area = Double.pi * (d * d - bore * bore) / 4
            let a = Reaction(radial: length(left), axial: max(0, -axial, v.preloadN - axial / 2),
                             bearing: bearing, inputs: v, rpm: drive.outputRPM)
            let b = Reaction(radial: length(right), axial: max(0, axial, v.preloadN + axial / 2),
                             bearing: bearing, inputs: v, rpm: drive.outputRPM)
            let life = [a.lifeHours, b.lifeHours].compactMap { $0 }.min()
            let factor = [a.staticFactor, b.staticFactor].compactMap { $0 }.min()
            let preload = min(a.axialN, b.axialN)
            let offset = free(0), slope = (free(v.spanMM) - offset) / v.spanMM
            func deflection(_ x: Double) -> Double {
                length(free(x) - offset - slope * x) / (alloy.material.youngMPa * inertia)
            }
            let twist = drive.outputNm * 1000 * d / (4 * inertia)
            let lo = min(v.gearMM, v.couplingMM), hi = max(v.gearMM, v.couplingMM)
            var stationsTrace: [Station] = []
            var peak = 0.0, peakX = 0.0, stress = 0.0
            for (start, end) in zip(stations, stations.dropFirst()) {
                // Include both sides of point couples and shoulders. On each span
                // the bending vector is affine, so its norm peaks at an endpoint.
                var thrust = start >= 0 ? a.axialN : 0
                if start >= v.spanMM { thrust -= b.axialN }
                if start >= v.gearMM { thrust += axial - v.thrustN }
                if start >= v.couplingMM { thrust += v.thrustN }
                let shear = start >= lo && end <= hi ? twist : 0
                for j in 0...32 {
                    let x = start + (end - start) * Double(j) / 32
                    let y = deflection(x)
                    if y > peak { peak = y; peakX = x }
                    if trace || j == 0 || j == 32 {
                        var m = left * max(0, x) + right * max(0, x - v.spanMM)
                        m -= point * max(0, x - v.gearMM) + prop * max(0, x - v.couplingMM)
                        if start >= v.gearMM { m -= couple }
                        let moment = length(m)
                        let normal = moment * d / (2 * inertia) + abs(thrust) / area
                        stress = max(stress, hypot(normal, sqrt(3) * shear))
                        if trace { stationsTrace.append(.init(xMM: x, deflectionMM: y, bendingNm: moment / 1000)) }
                    }
                }
            }
            let mass = area * (stations.last! - stations.first!) * alloy.density * 1e-9
            let cost = mass * v.cost(alloy) + 2 * v.bearingCost
            let strength = alloy.material.yieldMPa / stress
            var failed: [String] = []
            if (life ?? .infinity) < limits.minLifeHours { failed.append("Bearing life") }
            if (factor ?? .infinity) < limits.minStaticFactor { failed.append("Bearing static factor") }
            if bearing.od > limits.maxBearingODMM { failed.append("Bearing OD") }
            if bearing.width > v.spanMM { failed.append("Bearing overlap") }
            if (d - bore) / 2 < limits.minWallMM { failed.append("Shaft wall") }
            if strength < limits.minYieldFactor { failed.append("Shaft yield") }
            if peak > limits.maxDeflectionMM { failed.append("Deflection") }
            if preload < limits.minRemainingPreloadN { failed.append("Retained preload") }
            if drive.outputBacklashDegrees > limits.maxBacklashDegrees { failed.append("Backlash") }
            if mass > limits.maxMassKg { failed.append("Mass") }
            if cost > limits.maxCost { failed.append("Cost") }

            let result = Option(bearing: bearing.code, material: alloy, shaftMM: d, insideMM: bore,
                                preloadN: v.preloadN, remainingPreloadN: preload, massKg: mass, estimatedCost: cost,
                                peakDeflectionMM: peak, peakStationMM: peakX, maxStressMPa: stress,
                                yieldFactor: strength, lifeHours: life, staticFactor: factor, violations: failed)
            var notes: [String] = []
            if preload == 0 { notes.append("No retained preload. Check thrust and pair preload if both bearings must remain in contact.") }
            if !bearing.angular && max(a.axialN, b.axialN) > 0 {
                notes.append("Confirm the deep-groove bearing’s axial capacity, clearance and preload with the supplier.")
            }
            if peak > v.spanMM * 0.01 { notes.append("Deflection exceeds 1% of span. Check the small-deflection assumption.") }
            if mesh.kind == .planetary { notes.append("Balanced planet forces cancel at the output carrier.") }
            return Report(drive: drive, supportA: a, supportB: b, result: result, trace: stationsTrace, notes: notes)
        }
    }

    enum Objective: String, CaseIterable, Codable {
        case balanced, mass, cost, strength, stiffness, life
    }
    struct Search {
        var bearings = CatalogBearing.all.map(\.code)
        var materials = Alloy.allCases
        var insideMM: [Double] = [0, 10, 14, 18]
        var preloadN: [Double] = [250, 750, 1000]
        var objective = Objective.balanced
        var limit = 10
    }
    struct Comparison: Encodable {
        let evaluated, feasible, frontier: Int
        let rejectedBy: [String: Int]
        let alternatives: [Option]
    }

    static func optimize(_ study: Study, search: Search) throws -> Comparison {
        guard (1...CatalogBearing.all.count).contains(search.bearings.count),
              Set(search.bearings).count == search.bearings.count, (1...3).contains(search.materials.count),
              Set(search.materials).count == search.materials.count,
              (1...8).contains(search.insideMM.count), Set(search.insideMM).count == search.insideMM.count,
              (1...8).contains(search.preloadN.count), Set(search.preloadN).count == search.preloadN.count,
              search.insideMM.allSatisfy({ (0...39.99).contains($0) }),
              search.preloadN.allSatisfy({ (0...1e6).contains($0) }), (1...40).contains(search.limit) else {
            throw MCPFailure("Choose distinct grid values for bearings, metals, up to eight bore sizes and eight preload levels. Return 1–40 results.")
        }
        let base = try study.run()
        let bearings = try search.bearings.map { code in
            guard let b = CatalogBearing.all.first(where: { $0.code == code }) else { throw MCPFailure("Unknown bearing \(code).") }
            return b
        }
        var failures: [String: Int] = [:], accepted: [Option] = []
        for bore in search.insideMM {
            for preload in search.preloadN {
                var input = study.inputs
                input.insideMM = bore; input.preloadN = preload
                let shaft = try Shaft(drive: base.drive, v: input)
                for b in bearings {
                    if bore >= b.bore {
                        failures["Through bore", default: 0] += search.materials.count
                        continue
                    }
                    for m in search.materials {
                        let row = shaft.analyze(b, m, limits: study.limits, trace: false).result
                        if row.violations.isEmpty { accepted.append(row) }
                        for failure in row.violations { failures[failure, default: 0] += 1 }
                    }
                }
            }
        }
        // All objectives minimize. Inverse factors map an unloaded bearing to zero.
        func metrics(_ row: Option) -> [Double] {
            [row.massKg, row.estimatedCost, 1 / row.yieldFactor, row.peakDeflectionMM, row.lifeHours.map { 1 / $0 } ?? 0]
        }
        var pareto: [(Option, [Double])] = []
        func dominates(_ a: [Double], _ b: [Double]) -> Bool {
            for i in a.indices where a[i] > b[i] { return false }
            return a != b
        }
        for row in accepted {
            let value = metrics(row)
            if pareto.contains(where: { dominates($0.1, value) }) { continue }
            pareto.removeAll { dominates(value, $0.1) }
            pareto.append((row, value))
        }
        let count = bearings.count * search.materials.count * search.insideMM.count * search.preloadN.count
        guard let initial = pareto.first?.1 else {
            return Comparison(evaluated: count, feasible: 0, frontier: 0, rejectedBy: failures, alternatives: [])
        }
        var low = initial, high = initial
        for (_, values) in pareto {
            for i in low.indices { low[i] = min(low[i], values[i]); high[i] = max(high[i], values[i]) }
        }
        func score(_ values: [Double]) -> Double {
            switch search.objective {
            case .mass: return values[0]
            case .cost: return values[1]
            case .strength: return values[2]
            case .stiffness: return values[3]
            case .life: return values[4]
            case .balanced:
                return low.indices.reduce(0.0) { total, i in
                    total + (high[i] > low[i] ? (values[i] - low[i]) / (high[i] - low[i]) : 0)
                }
            }
        }
        pareto.sort { score($0.1) < score($1.1) }
        return Comparison(evaluated: count, feasible: accepted.count, frontier: pareto.count,
                          rejectedBy: failures, alternatives: pareto.prefix(search.limit).map { $0.0 })
    }

    static let assumptions = [
        "Steady forward power, speed magnitudes and signed local helix. Friction enters through prescribed efficiencies.",
        "Ideal load sharing. The optional equal-torque open differential is downstream of the analyzed shaft.",
        "Uniform shaft and rigid supports. Linear bending, axial load and torsion. Deflection sampled at 33 stations per span.",
        "Opposed bearings with equal preload stiffness. Equivalent load = radial + axial multiplier × axial, used for both rating screens.",
        "L10 is a screening estimate per ball bearing. Confirm contact geometry, speed, lubrication, fatigue and service factors separately.",
        "Mass covers only the shaft between outermost stations. Cost covers shaft material and two bearings, excluding machining."
    ]
}

extension DriveEngineering {
    struct IndexPlan: Encodable {
        static let standard = [15,16,17,18,19,20,21,23,27,29,31,33,37,39,41,43,47,49]
        struct Setting: Encodable, Equatable {
            let turns, holes, circle, sectorPins, startHole, endHole: Int
        }
        struct Change: Encodable, Equatable {
            let driver, driven: Int
        }
        struct Differential: Encodable {
            let referenceDivisions: Int
            let plateTurnsPerWorkTurn: Double
            let changes: [Change]
        }
        let wormRatio, divisions, step: Int
        let stepDegrees, angleDegrees, nextAngleDegrees: Double
        let turns, holes, circle, sectorPins, startHole, endHole: Int
        let alternatives: [Setting]
        let differential: Differential?

        init(divisions: Int, wormRatio: Int = 40, circles: [Int] = standard, step: Int = 0,
             changeGears: [Int] = []) throws {
            guard (2...3600).contains(divisions), (1...360).contains(wormRatio), (0..<divisions).contains(step),
                  (1...64).contains(circles.count), circles.allSatisfy({ (2...500).contains($0) }),
                  changeGears.isEmpty || (2...16).contains(changeGears.count), changeGears.allSatisfy({ (8...400).contains($0) }) else {
                throw MCPFailure("Use 2–3600 divisions, a 1–360 worm ratio, a zero-based step below the division count, 1–64 circles of 2–500 holes and up to 16 gears of 8–400 teeth.")
            }
            self.divisions = divisions
            self.wormRatio = wormRatio
            self.step = step
            stepDegrees = 360 / Double(divisions)
            angleDegrees = 360 * Double(step) / Double(divisions)
            nextAngleDegrees = 360 * Double(step+1) / Double(divisions)
            // Keep the plate order. A user can specify their preferred circle first.
            var available = [Int]()
            for circle in circles where !available.contains(circle) { available.append(circle) }
            func settings(_ count: Int) -> [Setting] {
                available.compactMap { c in
                    let numerator = (wormRatio % count) * c
                    guard numerator % count == 0 else { return nil }
                    let spaces = numerator / count
                    return Setting(turns: wormRatio / count, holes: spaces, circle: c, sectorPins: spaces + 1,
                                   startHole: step * spaces % c + 1, endHole: (step + 1) * spaces % c + 1)
                }
            }
            var candidates = settings(divisions)
            var train: Differential?
            if candidates.isEmpty, changeGears.count >= 2 {
                // Relative crank W/M plus signed plate motion P/N must equal W/N.
                // Thus M = W*N*D / (W*D - signed A) for plate ratio A/D.
                // Enumerate physical stock indices so a gear is never reused.
                func consider(_ a: Int, _ b: Int, _ c: Int? = nil, _ d: Int? = nil) {
                    let gears = changeGears
                    let top = gears[a] * (c.map { gears[$0] } ?? 1)
                    let bottom = gears[b] * (d.map { gears[$0] } ?? 1)
                    for signed in [top, -top] {
                        let divisor = wormRatio * bottom - signed
                        let numerator = divisions * wormRatio * bottom
                        guard divisor > 0, numerator % divisor == 0 else { continue }
                        let reference = numerator / divisor
                        if let best = train, abs(reference - divisions) >= abs(best.referenceDivisions - divisions) { continue }
                        let possible = settings(reference)
                        guard !possible.isEmpty else { continue }
                        var pairs = [Change(driver: gears[a], driven: gears[b])]
                        if let c, let d { pairs.append(.init(driver: gears[c], driven: gears[d])) }
                        train = Differential(referenceDivisions: reference, plateTurnsPerWorkTurn: Double(signed) / Double(bottom),
                                             changes: pairs)
                        candidates = possible
                    }
                }
                let slots = changeGears.indices
                for a in slots {
                    for b in slots where a != b { consider(a,b) }
                }
                if train == nil {
                    for a in slots {
                        for b in slots where b != a {
                            for c in slots where c > a && c != b {
                                for d in slots where d != a && d != b && d != c { consider(a,b,c,d) }
                            }
                        }
                    }
                }
            }
            guard let first = candidates.first else {
                throw MCPFailure("No exact setup with these circles and gears. Try a different plate or supply up to 16 change gears for differential indexing.")
            }
            turns = first.turns
            holes = first.holes
            circle = first.circle
            startHole = first.startHole
            endHole = first.endHole
            sectorPins = first.sectorPins
            alternatives = Array(candidates.dropFirst())
            differential = train
        }
    }
}
