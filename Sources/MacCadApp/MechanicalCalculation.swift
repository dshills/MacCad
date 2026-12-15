import Foundation

enum MechanicalCalculation: String, CaseIterable {
    case gears, bearing, shaft, spring, beltLength, beltCenters, fastener, expansion
    case runningFit, rotor, toothContact, spinUp, transmission

    struct Field {
        let key, label: String
        let sample: Double
        init(_ key: String, _ label: String, _ sample: Double) {
            self.key = key; self.label = label; self.sample = sample
        }
    }

    var title: String {
        switch self {
        case .transmission: "Loaded transmission"
        case .spinUp: "Motor spin-up"
        case .gears: "Speed and torque"
        case .bearing: "Bearing life"
        case .shaft: "Shaft deflection"
        case .spring: "Compression spring"
        case .beltLength: "Belt length"
        case .beltCenters: "Pulley spacing"
        case .fastener: "Fastener tension"
        case .expansion: "Thermal growth"
        case .runningFit: "Operating fit"
        case .rotor: "Loaded rotor"
        case .toothContact: "Gear contact"
        }
    }

    var fields: [Field] {
        switch self {
        case .transmission: TransmissionAnalysis.fields
        case .spinUp: [
            .init("loadInertiaKgM2","Load inertia · kg·m²",0.00928929),
            .init("rotorInertiaKgM2","Motor inertia · kg·m²",0.00035),
            .init("reduction","Motor turns per output turn",3),
            .init("efficiency","Forward efficiency · 0 to 1",0.9),
            .init("stallNm","Motor stall torque · N·m",1.2),
            .init("freeRPM","Unloaded motor · rpm",3000),
            .init("resistanceNm","Output load · N·m",0.6),
            .init("frictionNm","Sliding friction · N·m",0.12),
            .init("dragNmPerRadSec","Viscous drag · N·m·s/rad",0.002),
            .init("durationSec","Time under power · s",0.5)]
        case .gears: [
            .init("driverTeeth","Driver teeth or starts",1), .init("drivenTeeth","Driven teeth",60),
            .init("rpm","Input rpm",1500), .init("torqueNm","Input torque · N·m",2),
            .init("efficiency","Efficiency · 0 to 1",0.75)]
        case .bearing: [
            .init("loadN","Equivalent dynamic load · N",3550), .init("rpm","Speed · rpm",1500)]
        case .shaft: [
            .init("diameterMM","Outside diameter · mm",40), .init("boreMM","Bore · mm",22),
            .init("spanMM","Bearing span · mm",200), .init("loadN","Central load · N",1200),
            .init("modulusGPa","Young’s modulus · GPa",200)]
        case .spring: [
            .init("meanMM","Mean diameter · mm",20), .init("wireMM","Wire diameter · mm",2),
            .init("turns","Active turns",8), .init("shearGPa","Shear modulus · GPa",79),
            .init("strokeMM","Compression · mm",5)]
        case .beltLength, .beltCenters: [
            .init("firstMM","Pitch diameter A · mm",100 / .pi), .init("secondMM","Pitch diameter B · mm",100 / .pi),
            self == .beltLength ? .init("centersMM","Center distance · mm",100) : .init("lengthMM","Pitch length · mm",300)]
        case .fastener: [
            .init("loadN","Total axial force · N",12000), .init("bolts","Bolt count",4),
            .init("areaMM2","Stress area per bolt · mm²",20), .init("allowableMPa","Allowable axial stress · MPa",200)]
        case .runningFit: [
            .init("diameterMM","Shaft · mm",40), .init("boreMM","Bore · mm",40.06),
            .init("shaftSigmaMM","Shaft standard deviation · mm",0.004),
            .init("boreSigmaMM","Bore standard deviation · mm",0.003),
            .init("shaftPPM","Shaft expansion · µm/(m·K)",12),
            .init("borePPM","Bore expansion · µm/(m·K)",18),
            .init("shaftDeltaC","Shaft temperature change · °C",50),
            .init("boreDeltaC","Bore temperature change · °C",0)]
        case .rotor: [
            .init("diameterMM","Shaft · mm",30), .init("boreMM","Bore · mm",0),
            .init("spanMM","Bearing span · mm",240), .init("positionMM","Load from left · mm",80),
            .init("loadN","Transverse force · N",900), .init("torqueNm","Torque · N·m",25),
            .init("modulusGPa","Young’s modulus · GPa",200), .init("massKg","Point mass · kg",4)]
        case .toothContact: [
            .init("driverTeeth","Pinion teeth",20), .init("drivenTeeth","Wheel teeth",40),
            .init("moduleMM","Module · mm",2), .init("faceWidthMM","Contact length · mm",10),
            .init("pressureDegrees","Pressure angle · °",20), .init("torqueNm","Pinion torque · N·m",10),
            .init("effectiveGPa","Reduced contact modulus · GPa",110)]
        case .expansion: [
            .init("lengthMM","Initial length · mm",120), .init("coefficientPPM","Expansion · µm/(m·K)",12),
            .init("deltaC","Temperature change · °C",50)]
        }
    }

    struct Result {
        let values: [String: Double]
        let equation, limits: String
        let trace: [[String:Double]]
        init(_ values: [String: Double], _ equation: String, _ limits: String, trace: [[String:Double]] = []) throws {
            guard trace.allSatisfy({ $0.values.allSatisfy(\.isFinite) }) else { throw MCPFailure("Response exceeds the calculation range.") }
            self.trace = trace
            guard values.values.allSatisfy(\.isFinite) else { throw MCPFailure("These inputs exceed the calculation range.") }
            self.values = values; self.equation = equation; self.limits = limits
        }
    }

    func evaluate(_ values: [String:Double], bearing: CatalogBearing? = nil) throws -> Result {
        guard Set(values.keys) == Set(fields.map(\.key)) else {
            throw MCPFailure("Supply exactly these inputs for \(rawValue) — \(fields.map(\.key).joined(separator:", ")).")
        }
        func number(_ name: String, signed: Bool = false, zero: Bool = false, integer: Bool = false) throws -> Double {
            guard let value = values[name], abs(value) <= 1e9,
                  (signed || (zero ? value >= 0 : value > 0)), !integer || value.rounded() == value else {
                throw MCPFailure("Check \(name). Choose \(integer ? "a positive whole number" : signed ? "a number" : zero ? "a nonnegative number" : "a positive number") within ±10⁹.")
            }
            return value
        }
        switch self {
        case .transmission:
            return try TransmissionAnalysis.evaluate(values, trace:true)
        case .spinUp:
            let load = try number("loadInertiaKgM2"), rotor = try number("rotorInertiaKgM2", zero:true)
            let ratio = try number("reduction"), eta = try number("efficiency")
            let stall = try number("stallNm"), free = try number("freeRPM") * .pi / 30
            let friction = try number("frictionNm",zero:true), drag = try number("dragNmPerRadSec",zero:true)
            let resistance = try number("resistanceNm",zero:true), duration = try number("durationSec")
            guard eta <= 1, ratio >= 1 else { throw MCPFailure("Use a reduction ≥ 1 and efficiency above 0 through 1.") }
            // Refer the rotor and linear torque-speed law to the output. Forward
            // loss acts on shaft power after accelerating the motor rotor.
            let inertia = load + eta * ratio * ratio * rotor
            let margin = eta * ratio * stall - (resistance + friction)
            let slope = drag + eta * ratio * ratio * stall / free
            let terminal = max(0, margin) / slope
            let tau = inertia / slope
            guard tau > 0, tau.isFinite, slope.isFinite, free > 0 else { throw MCPFailure("Check motor speed and inertia.") }
            var trace = [[String:Double]]()
            for index in 0...100 {
                let t = duration * (Double(index) / 100)
                let w = terminal * -expm1(-t / tau)
                let motor = stall * max(0, 1 - ratio * w / free)
                let accel = max(0, margin) / inertia * exp(-t / tau)
                let delivered = (motor - rotor * ratio * accel) * ratio * eta
                trace.append(["seconds":t, "outputRPM":w * 30 / .pi, "motorRPM":w * ratio * 30 / .pi,
                              "accelerationRadSec2":accel, "motorTorqueNm":motor, "outputTorqueNm":delivered,
                              "loadTorqueNm":resistance + friction + drag * w,
                              "motorPowerW":motor * w * ratio, "kineticJ":0.5 * (load + ratio * ratio * rotor) * w * w])
            }
            var summary = trace[100]
            summary["startMarginNm"] = margin
            summary["initialAccelerationRadSec2"] = trace[0]["accelerationRadSec2"]
            summary["steadyRPM"] = terminal * 30 / .pi
            if margin > 0 { summary["secondsTo95"] = tau * log(20) }
            return try Result(summary,
                "J = Jₗ + η i² Jₘ   ·   J dω/dt = η i Tₛ (1 − i ω / ω₀) − Tₗ − T𝒇 − b ω",
                (margin > 0 ? "Starts from rest. " : "Stalled at rest. Increase torque or reduce load. ") +
                "Linear motor curve, rigid reduction and constant opposing load. Friction and drag are output-side. No reverse motion, backlash, current limit or heating.", trace:trace)
        case .gears:
            let ratio = try number("drivenTeeth",integer:true) / number("driverTeeth",integer:true)
            let speed = try number("rpm"), torque = try number("torqueNm",zero:true), efficiency = try number("efficiency")
            guard efficiency <= 1 else { throw MCPFailure("Efficiency cannot exceed 1.") }
            return try Result(["ratio":ratio, "outputRPM":speed/ratio, "outputTorqueNm":torque*ratio*efficiency,
                               "outputPowerW":torque*speed*Double.pi/30*efficiency],
                              "i = driven / driver   ·   n₂ = n₁ / i   ·   T₂ = T₁ i η   ·   P₂ = T₂ n₂ π / 30",
                              "Steady input magnitudes and assumed efficiency. Excludes direction, tooth stresses and transients.")
        case .bearing:
            guard let bearing else { throw MCPFailure("Choose a ball bearing code from mechanical_catalog.") }
            let load = try number("loadN"), speed = try number("rpm")
            let life = pow(bearing.dynamicN / load, 3)
            return try Result(["dynamicRatingN":bearing.dynamicN, "lifeMillionRev":life, "lifeHours":life*1e6/(60*speed)],
                              "L₁₀ = (C / P)³ million revolutions   ·   h = 10⁶ L₁₀ / (60 n)",
                              "Single \(bearing.code), constant speed, 90% basic rating reliability. Supply equivalent dynamic load per bearing. No adjustment for lubrication, contamination, preload or paired load sharing.")
        case .shaft:
            let d = try number("diameterMM"), bore = try number("boreMM",zero:true)
            guard d > bore else { throw MCPFailure("The bore must be smaller than the shaft.") }
            let span = try number("spanMM"), load = try number("loadN"), modulus = try number("modulusGPa")*1000
            let inertia = Double.pi * (pow(d,4) - pow(bore,4))/64
            return try Result(["secondMomentMM4":inertia,"midspanMM":load*pow(span,3)/(48*modulus*inertia),
                               "bendingStressMPa":load*span*d/(8*inertia)],
                              "I = π (D⁴ − d⁴) / 64   ·   δ = F L³ / (48 E I)   ·   σ = F L D / (8 I)",
                              "Simply supported uniform slender beam, central point load, small elastic deflection. Excludes shear, steps, stress raisers and support compliance.")
        case .spring:
            let d = try number("wireMM"), mean = try number("meanMM"), turns = try number("turns")
            guard d < mean else { throw MCPFailure("The wire must be smaller than the mean diameter.") }
            let rate = try number("shearGPa")*1000*pow(d,4)/(8*pow(mean,3)*turns)
            return try Result(["rateNPerMM":rate, "forceN":rate*number("strokeMM",zero:true)],
                              "k = G d⁴ / (8 D³ N)   ·   F = k x",
                              "Round wire, close-coiled, active turns only. Linear elastic range before coil contact. Check buckling, stress and solid height separately.")
        case .beltLength, .beltCenters:
            let a = try number("firstMM")/2, b = try number("secondMM")/2
            let delta = abs(a-b)
            func length(_ distance: Double) -> Double {
                let angle = asin(delta/distance)
                return 2*sqrt((distance-delta)*(distance+delta)) + .pi*(a+b) + 2*delta*angle
            }
            let centers: Double
            if self == .beltLength {
                centers = try number("centersMM")
                guard centers > a+b else { throw MCPFailure("Separate the two pitch circles.") }
            } else {
                let target = try number("lengthMM")
                guard target > length(a+b) else { throw MCPFailure("This loop is too short to separate the pitch circles.") }
                var low = a+b, high = target/2
                for _ in 0..<80 {
                    let mid = (low+high)/2
                    if length(mid) < target { low = mid } else { high = mid }
                }
                centers = high
            }
            return try Result(["centersMM":centers, "lengthMM":length(centers), "smallWrapDegrees":180-360*asin(delta/centers)/Double.pi],
                              "Δ = |R − r|   ·   L = 2√(C² − Δ²) + π(R + r) + 2Δ asin(Δ / C)",
                              "Open belt at pitch radii with parallel axes. No stretch, tension allowance or idlers. Check tooth engagement and available lengths.")
        case .fastener:
            let load = try number("loadN") / number("bolts",integer:true)
            let stress = try load / number("areaMM2"), allowable = try number("allowableMPa")
            return try Result(["loadPerBoltN":load, "tensionMPa":stress, "requiredAreaMM2":load/allowable,"utilization":stress/allowable],
                              "Fᵦ = F / N   ·   σ = Fᵦ / Aₜ   ·   A required = Fᵦ / σ allowable",
                              "Equal pure tension only. Supply the total bolt force and design allowable. Omits preload calculation, prying, fatigue, shear and thread stripping.")
        case .runningFit:
            let d = try number("diameterMM"), b = try number("boreMM")
            let shaft = 1 + (try number("shaftPPM", signed:true)) * (try number("shaftDeltaC", signed:true)) * 1e-6
            let bore = 1 + (try number("borePPM", signed:true)) * (try number("boreDeltaC", signed:true)) * 1e-6
            guard shaft > 0, bore > 0 else { throw MCPFailure("Thermal growth must leave positive diameters.") }
            let gap = (b*bore - d*shaft)/2
            let sigma = try hypot(number("shaftSigmaMM",zero:true)*shaft, number("boreSigmaMM",zero:true)*bore)/2
            let risk = sigma == 0 ? (gap < 0 ? 1.0 : 0.0) : erfc(gap/(sqrt(2)*sigma))/2
            return try Result(["radialGapMM":gap,"sigmaMM":sigma,"lower3SigmaMM":gap-3*sigma,
                               "upper3SigmaMM":gap+3*sigma,"interferencePercent":100*risk],
                              "g = (Dhot − dhot) / 2   ·   σg = √(σD² + σd²) / 2",
                              "Independent normally distributed diameters with uniform free thermal expansion. Statistical interval only. Excludes distortion, ovality, lubricant and load.")
        case .rotor:
            let d = try number("diameterMM"), bore = try number("boreMM",zero:true)
            let l = try number("spanMM"), a = try number("positionMM"), b = l-a
            guard bore < d, b > 0 else { throw MCPFailure("Keep the bore inside the shaft and load between bearings.") }
            let f = try number("loadN"), e = try number("modulusGPa")*1000, m = try number("massKg")
            let inertia = Double.pi * (pow(d,4) - pow(bore,4))/64
            let k = 3*e*inertia*l/(a*a*b*b)
            let bending = f*a*b/l*d/(2*inertia)
            let shear = try number("torqueNm",zero:true)*1000*d/(4*inertia)
            let hz = sqrt(k*1000/m)/(2*Double.pi)
            return try Result(["leftN":f*b/l,"rightN":f*a/l,"loadDeflectionMM":f/k,
                               "bendingMPa":bending,"torsionMPa":shear,"vonMisesMPa":hypot(bending,sqrt(3)*shear),
                               "naturalHz":hz,"criticalRPM":60*hz],
                              "k = 3EIL / (a²b²)   ·   f₁ = √(k / m) / 2π   ·   σeq = √(σ² + 3τ²)",
                              "Simply supported uniform shaft. Small deflection, steady torque and a single point mass at the load. Excludes shaft mass, gyroscopic effects, fatigue and bearing compliance.")
        case .toothContact:
            let r = try number("moduleMM")*number("driverTeeth",integer:true)/2
            let other = try number("moduleMM")*number("drivenTeeth",integer:true)/2
            let angle = try number("pressureDegrees")
            guard angle < 90 else { throw MCPFailure("Pressure angle must be below 90 degrees.") }
            let alpha = angle * .pi/180
            let radius = r*other/(r+other)*sin(alpha)
            let force = try number("torqueNm")*1000/r
            let normal = force/cos(alpha)
            let width = try number("faceWidthMM"), modulus = try number("effectiveGPa")*1000
            let half = sqrt(4*normal*radius/(Double.pi*width*modulus))
            return try Result(["tangentialN":force,"radialN":force*tan(alpha),"normalN":normal,
                               "halfWidthMM":half,"peakContactMPa":2*normal/(Double.pi*half*width)],
                              "Ft = T / r   ·   Fn = Ft / cos α   ·   p₀ = 2Fn / (π a w)",
                              "Hertz line contact at the pitch point of external involute spur gears. Single pair carries full load. Supply reduced modulus. Excludes dynamic load, edge effects and fatigue.")
        case .expansion:
            let length = try number("lengthMM"), coefficient = try number("coefficientPPM",signed:true)
            let growth = try length * coefficient * 1e-6 * number("deltaC",signed:true)
            guard growth > -length else { throw MCPFailure("The calculated length must be positive.") }
            return try Result(["growthMM":growth,"finalLengthMM":length+growth],
                              "ΔL = α L ΔT   ·   L₂ = L + ΔL",
                              "Uniform temperature, free expansion and constant coefficient over a small temperature interval. No restraint loads.")
        }
    }
}

extension MacCadMCP {
    static var engineeringTool: Tool {
        let fields = Set(MechanicalCalculation.allCases.flatMap { $0.fields.map(\.key) })
        let inputs = modelingObject(Dictionary(uniqueKeysWithValues: fields.map { ($0, number) }), requiring: [])
        return Tool("maccad_engineering", "Read-only metric calculations. Omit inputs for the required fields, units and example values. Pass calculation, inputs and for bearing a catalog code. Returns formulas and limitations. transmission models two spur meshes, backlash, shaft loading, bearing preload and thermally adjusted running clearance. Use diagramFraction from 0 to 1 for a PNG at that fraction of input torque. spinUp simulates 101 time points for a geared motor with opposing load, sliding friction and viscous drag. Use maccad_measure with kind mass for inertia. See iso_fit, shaft_fit and tolerance_stack for fit calculations.",
                    ["calculation":choice(MechanicalCalculation.allCases.map(\.rawValue)), "inputs":inputs, "code":string, "diagramFraction":number], readOnly:true)
    }

    func engineering(_ args: Arguments, pngs: inout [Data]) throws -> Object {
        let chosen = try args.choice("calculation", as: MechanicalCalculation.self)
        let options = MechanicalCalculation.allCases.filter { chosen == nil || chosen == $0 }
        let fraction: Double? = try args.optional("diagramFraction")
        if let fraction {
            guard (0...1).contains(fraction), chosen == .transmission, args.values["inputs"] != nil else {
                throw MCPFailure("Choose transmission with inputs and a diagramFraction between 0 and 1.")
            }
        }
        if args.values["inputs"] == nil {
            let records: [Object] = options.map { item in
                let fields: [Object] = item.fields.map { ["key":$0.key,"label":$0.label,"sample":$0.sample] }
                return ["calculation":item.rawValue, "title":item.title, "fields":fields, "needsBearingCode":item == .bearing]
            }
            return ["calculations":records]
        }
        guard let item = options.first, options.count == 1 else { throw MCPFailure("Choose a calculation for these inputs.") }
        let code: String? = try args.optional("code")
        guard item == .bearing || code == nil else { throw MCPFailure("Only bearing accepts a catalog code.") }
        let values: [String:Double] = try args.required("inputs")
        let bearing = CatalogBearing.all.first { $0.code == code?.uppercased() }
        let result = try item.evaluate(values, bearing:bearing)
        var report: Object = ["calculation":item.rawValue, "inputs":values, "results":result.values,
                              "equation":result.equation, "assumptions":result.limits]
        if !result.trace.isEmpty {
            report["trace"] = result.trace
            if item == .spinUp { report["stalled"] = (result.values["startMarginNm"] ?? 0) <= 0 }
            if let fraction {
                pngs.append(try TransmissionDiagram.png(result, fraction:fraction))
                report["diagramFraction"] = fraction
            }
        }
        report["bearing"] = bearing?.info
        return report
    }
}
