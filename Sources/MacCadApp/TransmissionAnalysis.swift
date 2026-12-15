import Foundation
import MacCadCore

/// Two fixed-axis spur meshes. The output gear loads a uniform, simply supported
/// shaft. Report the analytic extremum even when it falls between diagram stations.
enum TransmissionAnalysis {
    static let labels = [
        "inputNm":"Input torque · N·m", "inputRPM":"Input speed · rpm", "wheelPositionMM":"Gear station · mm",
        "intermediateNm":"Countershaft torque · N·m", "intermediateRPM":"Countershaft speed · rpm",
        "lostMotionDegrees":"Output backlash · °", "inputDeadbandDegrees":"Input take-up · °",
        "tangentialN":"Tangential load · N", "radialN":"Separating load · N", "gearLoadN":"Gear load · N",
        "leftRadialN":"A radial · N", "rightRadialN":"B radial · N", "leftAxialN":"A axial · N", "rightAxialN":"B axial · N",
        "retainedPreloadN":"Remaining preload · N", "peakBearingN":"Peak bearing reaction · N",
        "peakDeflectionMM":"Peak deflection · mm", "peakPositionMM":"Peak station · mm", "loadDeflectionMM":"Deflection under gear · mm",
        "bendingMPa":"Bending · MPa", "shearMPa":"Torsion · MPa", "equivalentMPa":"Equivalent stress · MPa",
        "shaftGrowthMM":"Shaft Ø change · mm", "boreGrowthMM":"Sleeve Ø change · mm", "coldRadialMM":"Cold radial gap · mm",
        "hotRadialMM":"Hot radial gap · mm", "runningMarginMM":"Loaded radial margin · mm"
    ]

    static let fields: [MechanicalCalculation.Field] = [
        .init("inputNm", "Input torque · N·m", 4),
        .init("inputRPM", "Input speed · rpm", 1800),
        .init("pinion1MM", "First pinion pitch Ø · mm", 20),
        .init("wheel1MM", "First wheel pitch Ø · mm", 60),
        .init("pinion2MM", "Second pinion pitch Ø · mm", 25),
        .init("wheel2MM", "Second wheel pitch Ø · mm", 100),
        .init("efficiency", "Efficiency per mesh · 0–1", 0.95),
        .init("lash1MM", "First mesh backlash · mm", 0.06),
        .init("lash2MM", "Second mesh backlash · mm", 0.05),
        .init("pressureDegrees", "Operating pressure angle · °", 20),
        .init("spanMM", "Bearing span · mm", 180),
        .init("positionMM", "Wheel from left bearing · mm", 70),
        .init("shaftMM", "Shaft Ø · mm", 40),
        .init("insideMM", "Shaft through bore Ø · mm", 0),
        .init("modulusGPa", "Young’s modulus · GPa", 210),
        .init("preloadN", "Axial preload per bearing · N", 240),
        .init("thrustN", "External thrust to right · N", 160),
        .init("boreMM", "Stationary sleeve bore Ø · mm", 40.06),
        .init("shaftPPM", "Shaft expansion · ppm/K", 12),
        .init("borePPM", "Sleeve expansion · ppm/K", 19),
        .init("shaftDeltaC", "Shaft temperature change · °C", 55),
        .init("boreDeltaC", "Sleeve temperature change · °C", 15)
    ]

    static func evaluate(_ v: [String: Double], trace: Bool) throws -> MechanicalCalculation.Result {
        guard Set(v.keys) == Set(fields.map(\.key)), v.values.allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else {
            throw MCPFailure("Supply all transmission fields with finite values within ±10⁹.")
        }
        func positive(_ key: String, zero: Bool = false) throws -> Double {
            guard let x = v[key], zero ? x >= 0 : x > 0 else { throw MCPFailure("Check \(key). Use a \(zero ? "nonnegative" : "positive") value.") }
            return x
        }
        let pinion1 = try positive("pinion1MM"), wheel1 = try positive("wheel1MM")
        let pinion2 = try positive("pinion2MM"), wheel2 = try positive("wheel2MM")
        let span = try positive("spanMM"), a = try positive("positionMM"), b = span-a
        let d = try positive("shaftMM"), inner = try positive("insideMM", zero:true)
        let bore = try positive("boreMM"), modulus = try positive("modulusGPa") * 1000
        let pressure = try positive("pressureDegrees"), eta = try positive("efficiency")
        guard eta <= 1, pressure < 90, b > 0, inner < d else {
            throw MCPFailure("Keep efficiency ≤ 1, pressure angle below 90°, wheel between bearings and bore inside shaft.")
        }
        let torque = try positive("inputNm", zero:true), rpm = try positive("inputRPM", zero:true)
        let first = wheel1/pinion1, second = wheel2/pinion2, mid = torque*first*eta, out = mid*second*eta
        let lash1 = try positive("lash1MM", zero:true)*2/wheel1
        let lash2 = try positive("lash2MM", zero:true)*2/wheel2
        let lost = lash1/second + lash2
        let ft = out*2000/wheel2, fr = ft*tan(pressure * .pi/180), force = hypot(ft, fr)
        let left = force*b/span, right = force*a/span
        let preload = try positive("preloadN", zero:true), thrust = v["thrustN"]!
        let leftAxial = max(0, -thrust, preload-thrust/2)
        let rightAxial = max(0, thrust, preload+thrust/2)
        let inertia = Double.pi*(pow(d,4)-pow(inner,4))/64
        guard inertia > 0 else { throw MCPFailure("Use a larger shaft wall.") }
        // A smooth shaft transmits the delivered torque from the wheel to the right coupling.
        let shear = out*1000*d/(4*inertia)
        func bending(_ x: Double) -> Double { min(left*x, right*(span-x))*d/(2*inertia) }
        func deflection(_ x: Double) -> Double {
            let arm = x <= a ? b : a, distance = x <= a ? x : span-x
            return force*arm*distance*((span-arm)*(span+arm)-distance*distance)/(6*span*modulus*inertia)
        }
        let short = min(a,b)
        let extremum = sqrt((span-short)*(span+short)/3)
        let peakX = a >= b ? extremum : span-extremum
        let shaftGrowth = d*v["shaftPPM"]!*v["shaftDeltaC"]!*1e-6
        let boreGrowth = bore*v["borePPM"]!*v["boreDeltaC"]!*1e-6
        guard d+shaftGrowth > 0, bore+boreGrowth > 0 else { throw MCPFailure("Expanded diameters must stay positive.") }
        let hot = (bore+boreGrowth-d-shaftGrowth)/2
        let peak = deflection(peakX), stress = hypot(bending(a),sqrt(3)*shear)
        let values: [String:Double] = [
            "inputNm":torque, "inputRPM":rpm, "wheelPositionMM":a, "ratio":first*second, "intermediateNm":mid, "intermediateRPM":rpm/first,
            "outputTorqueNm":out, "outputRPM":rpm/(first*second), "outputPowerW":out*rpm/(first*second)*Double.pi/30,
            "lostMotionDegrees":lost*180 / .pi, "inputDeadbandDegrees":lost*first*second*180 / .pi,
            "tangentialN":ft, "radialN":fr, "gearLoadN":force,
            "leftRadialN":left, "rightRadialN":right, "leftAxialN":leftAxial, "rightAxialN":rightAxial,
            "retainedPreloadN":min(leftAxial,rightAxial),
            "peakBearingN":max(hypot(left,leftAxial),hypot(right,rightAxial)),
            "peakDeflectionMM":peak, "peakPositionMM":peakX, "loadDeflectionMM":deflection(a),
            "bendingMPa":bending(a), "shearMPa":shear, "equivalentMPa":stress,
            "shaftGrowthMM":shaftGrowth, "boreGrowthMM":boreGrowth, "coldRadialMM":(bore-d)/2,
            "hotRadialMM":hot, "runningMarginMM":hot-peak
        ]
        var stations: [[String:Double]] = []
        if trace {
            var positions = Set((0...80).map { span*(Double($0)/80) })
            positions.insert(a)
            positions.insert(peakX)
            for x in positions.sorted() {
                let y = deflection(x)
                stations.append(["xMM":x, "deflectionMM":y, "runningMarginMM":hot-y,
                                 "equivalentMPa":hypot(bending(x), x < a ? 0 : sqrt(3)*shear)])
            }
        }
        return try .init(values,
            "T₂ = T₀ i₁ i₂ η²   ·   θ = 2j₁/(D₁ i₂) + 2j₂/D₂   ·   g = (Dhot − dhot)/2 − ymax",
            "Two spur meshes, steady load, equal axial stiffness until one bearing unloads. Uniform simply supported shaft, right-hand torque output, free expansion and a coaxial sleeve envelope. Stress includes bending and torsion only. Excludes local tooth effects, axial stress, fatigue, bearing flexibility and post-contact deformation.",
            trace: stations)
    }
}

/// Every operating condition is re-bound to the candidate's evaluated parameter
/// values, including at tolerance corners and during final plan preparation.
struct TransmissionCases: Decodable {
    struct Condition: Decodable {
        let name: String
        let inputs: [String:Double]
    }
    let bindings: [String:String]
    let cases: [Condition]
    let costPerKg: Double?

    static var inputKeys: [String] { TransmissionAnalysis.fields.map(\.key) }

    func evaluate(_ manifest: PartManifest) throws -> [(name: String, results: [String:Double])] {
        guard (1...8).contains(cases.count), Set(cases.map(\.name)).count == cases.count,
              cases.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.name.utf8.count <= 80 }),
              !bindings.isEmpty, Set(bindings.keys).isSubset(of: Self.inputKeys),
              costPerKg.map({ (0...1e9).contains($0) }) ?? true else {
            throw MCPFailure("Use 1–8 uniquely named transmission cases, at least one named input binding and a nonnegative cost per kg.")
        }
        let parameters = try manifest.parameterValues()
        var bound: [String:Double] = [:]
        for (key, name) in bindings {
            let kind: ParameterKind = key.hasSuffix("MM") ? .length : key == "pressureDegrees" ? .angle : .number
            guard let value = parameters[name], value.kind == kind else {
                throw MCPFailure("Bind \(key) to an existing \(kind.rawValue) parameter. Check \(name).")
            }
            bound[key] = value.studyValue
        }
        return try cases.map { condition in
            guard bound.keys.allSatisfy({condition.inputs[$0] == nil}) else {
                throw MCPFailure("Remove bound fields from the inputs for \(condition.name).")
            }
            do {
                let values = condition.inputs.merging(bound) { first,_ in first }
                return (condition.name, try TransmissionAnalysis.evaluate(values,trace:false).values)
            } catch { throw MCPFailure("\(condition.name) — \(error.localizedDescription)") }
        }
    }
}

extension MacCadMCP {
    static var transmissionSchema: Object {
        let fields = TransmissionCases.inputKeys
        let inputs = modelingObject(Dictionary(uniqueKeysWithValues: fields.map { ($0, number) }), requiring: [])
        let bound = modelingObject(Dictionary(uniqueKeysWithValues: fields.map { ($0, string) }), requiring: [])
        let condition = modelingObject(["name":string,"inputs":inputs], requiring:["name","inputs"])
        let cases: Object = ["type":"array","items":condition,"minItems":1,"maxItems":8]
        return modelingObject(["bindings":bound,"cases":cases,"costPerKg":number], requiring:["bindings","cases"])
    }
}
