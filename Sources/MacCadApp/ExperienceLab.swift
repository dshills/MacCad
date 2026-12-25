import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-148. The schematic remains an ELab document. Import only the model we can
/// solve, and preserve the source graph when handing a revised motor back.
struct ExperienceCircuit {
    typealias Object = [String:Any]
    private let root: Object
    private let index, source: Int
    let motor: Experience.Motor
    let volts: Double
    let identifier: String

    init(_ url: URL) throws {
        let problem = MCPFailure("Use an ELab v4 schematic with one unlocked brushed DC motor wired directly to one grounded DC supply.")
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard url.pathExtension.lowercased() == "elab", attrs.isRegularFile == true,
              let bytes = attrs.fileSize, bytes <= 4_194_304 else { throw problem }
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        guard data.count <= 4_194_304, let root = try JSONSerialization.jsonObject(with:data) as? Object,
              root["format"] as? String == "elab.schematic", root["version"] as? Int == 4,
              let graph = root["graph"] as? Object, let parts = graph["components"] as? [Object],
              let wires = graph["wires"] as? [Object], parts.count <= 32, wires.count <= 128,
              let i = parts.firstIndex(where: { $0["kind"] as? String == "dc-motor" }),
              let j = parts.firstIndex(where: { $0["kind"] as? String == "dc-source" }),
              let id = parts[i]["id"] as? String, let v = parts[j]["id"] as? String,
              let supply = parts[j]["value"] as? NSNumber, CFGetTypeID(supply) != CFBooleanGetTypeID(),
              (0.001...1000).contains(supply.doubleValue),
              let power = parts[i]["power"] as? Object, let fields = power["motor"] as? Object,
              fields["locked_rotor"] as? Bool == false else { throw problem }
        var grounds = Set<String>(), names = Set<String>()
        for (k,p) in parts.enumerated() {
            guard let name = p["id"] as? String, !name.isEmpty, names.insert(name).inserted else { throw problem }
            if k != i && k != j {
                guard p["kind"] as? String == "ground" else { throw problem }
                grounds.insert(name + ".reference")
            }
        }
        let valid = grounds.union([id+".negative",v+".negative"])
        var connected = grounds, positive = false
        for wire in wires {
            guard let a = wire["from"] as? String, let b = wire["to"] as? String,
                  wire["connected"] as? Bool == true else { throw problem }
            if Set([a,b]) == Set([id+".positive",v+".positive"]) { positive = true }
            else if !valid.contains(a) || !valid.contains(b) { throw problem }
        }
        for _ in 0..<2 {
            for wire in wires {
                guard let a = wire["from"] as? String, let b = wire["to"] as? String else { throw problem }
                if connected.contains(a) || connected.contains(b) { connected.formUnion([a,b]) }
            }
        }
        guard positive, valid.isSubset(of:connected) else { throw problem }
        func number(_ key:String) throws -> Double {
            guard let n = fields[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { throw problem }
            return n.doubleValue
        }
        var m = Experience.Motor()
        m.resistance = try number("armature_resistance_ohm")
        m.inductance = try number("armature_inductance_h")
        m.ke = try number("ke_v_s_per_rad")
        m.inertia = try number("inertia_kg_m2")
        m.drag = try number("friction_n_m_s_per_rad")
        m.load = try number("load_n_m_s_per_rad")
        try m.validate()
        self.root = root; self.volts = supply.doubleValue; identifier = id; motor = m; index = i; source = j
    }

    func exporting(_ axis: Experience.Axis, linear: Bool) throws -> Data {
        guard var m = axis.motor, let travel = axis.travel, let volts = axis.volts, volts > 0 else {
            throw MCPFailure("Choose a positive drive voltage and a motorized axis.")
        }
        let step = linear ? travel / (2000 * .pi) : travel / 360
        m.inertia += axis.inertia * step * step
        m.load += (axis.damping ?? 0) * step * step
        try m.validate()
        var copy = root, graph = root["graph"] as! Object
        var parts = graph["components"] as! [Object]
        parts[index]["power"] = ["motor": ["locked_rotor":false,"armature_resistance_ohm":m.resistance,
            "armature_inductance_h":m.inductance,"ke_v_s_per_rad":m.ke,"inertia_kg_m2":m.inertia,
            "friction_n_m_s_per_rad":m.drag,"load_n_m_s_per_rad":m.load] as Object]
        parts[source]["value"] = volts
        graph["components"] = parts
        copy["graph"] = graph
        copy["recordings"] = ["entries":[],"selected_index":-1,"viewing":false] as Object
        return try JSONSerialization.data(withJSONObject:copy,options:[.prettyPrinted,.sortedKeys])
    }
}

/// MOD-149. Compare the same command sequence with one substitution at a time.
struct ExperienceTrial: Codable, Sendable {
    let travel: Double
    let inertia: Double?
    let volts: Double?
    let costUSD: Double?
    var finalPosition: Double?
    var peakAmps: Double?
    var suppliedJ: Double?
    var reasons: [String]?

    func evaluate(_ setup: Experience, _ rig: CompoundMotion, axis: Int, distance: Double,
                  current: Double, budget: Double?) throws -> Self {
        guard setup.axes.indices.contains(axis), setup.axes[axis].motor != nil, distance >= 0,
              current > 0, (costUSD ?? 0) >= 0, (budget ?? 0) >= 0 else {
            throw MCPFailure("Choose a powered axis, nonnegative travel and budget, and a positive current ceiling.")
        }
        var test = setup
        test.axes[axis].travel = travel
        if let inertia { test.axes[axis].inertia = inertia }
        if let volts { test.axes[axis].volts = volts }
        let r = try test.simulate(in:rig)
        var result = self, reasons = [String]()
        let last = r.frames.last!.states[axis]
        if abs(last.position - (test.axes[axis].start ?? 0)) + 1e-7 < distance { reasons.append("Insufficient net travel") }
        if r.peakAmps > current { reasons.append("Motor current") }
        if let budget, (costUSD ?? .infinity) > budget { reasons.append(costUSD == nil ? "Missing price" : "Over budget") }
        if (r.minimumSlackMM ?? 0) < 0 { reasons.append("Short cable") }
        if r.contactCount > 0 { reasons.append("Slide contact") }
        if r.events.contains(where: { $0.reason == "endStop" }) { reasons.append("Mechanical stop") }
        result.finalPosition = last.position
        result.peakAmps = r.peakAmps
        result.suppliedJ = r.suppliedJ
        result.reasons = reasons
        return result
    }
}

extension Experience {
    mutating func record(axis i: Int, rig: CompoundMotion, label: String, speed: Double) throws {
        guard axes.indices.contains(i), rig.joints.indices.contains(axes[i].joint) else { throw MCPFailure("Choose a drive.") }
        let joint = rig.joints[axes[i].joint]
        let g = joint.linear ? (gravity ?? 0) * simd_normalize(joint.axis).z : 0
        try axes[i].calibrate(label:label,speed:speed,linear:joint.linear,gravity:g)
    }

    func mounted(_ original: Camera, poses: [CADID:MotorDrive.Motion], rig: CompoundMotion) -> Camera {
        guard let cameraJoint, rig.joints.indices.contains(cameraJoint),
              let body = rig.joints[cameraJoint].bodies.first, let p = poses[body] else { return original }
        var camera = original
        camera.rebase(by:.init(rotation:simd_quatd(angle:p.angle,axis:p.axis),translation:p.translation))
        return camera
    }
}
