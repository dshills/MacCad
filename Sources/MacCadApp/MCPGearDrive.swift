import Foundation
import MacCadCore

extension MacCadMCP {
    static var gearDriveTool: Tool {
        Tool("maccad_gear_drive", """
        Design a bevel pair, fixed-carrier bevel differential, or worm and helical wheel without a document.
        Returns maccad_preview_plan steps for an empty part, with editable gears and shaft placements.
        For bevel and differential use driverTeeth, wheelTeeth, axial driver faceWidthMM and optional spiralDegrees.
        For differential choose even counts. For worm, driverTeeth is the pitch diameter in modules,
        faceWidthMM is the length, wormStarts is signed (positive right hand), wheelWidthMM defaults to 3 modules.
        Optional motorRPM adds a drive to the steps. Check clearances before fabrication. Teeth are layout approximations.
        """, ["layout": choice(["bevel", "differential", "worm"]), "driverTeeth": integer, "wheelTeeth": integer,
              "moduleMM": range(SpurGearParameters.moduleRange), "faceWidthMM": range(SpurGearParameters.faceWidthRange),
              "wheelWidthMM": range(SpurGearParameters.faceWidthRange), "spiralDegrees": range(-45...45),
              "wormStarts": ["type": "integer", "enum": [-4, -3, -2, -1, 1, 2, 3, 4]] as Object, "driverBoreMM": number, "wheelBoreMM": number, "toothThinningMM": number,
              "motorRPM": range(-3000...3000)],
             requiring: ["layout", "driverTeeth", "wheelTeeth", "moduleMM", "faceWidthMM"], readOnly: true)
    }

    func gearDrive(_ args: Arguments) throws -> Object {
        let layout: String = try args.required("layout")
        let worm = layout == "worm", differential = layout == "differential"
        let n: Int = try args.required("driverTeeth"), k: Int = try args.required("wheelTeeth")
        guard SpurGearParameters.teethRange.contains(n), SpurGearParameters.teethRange.contains(k),
              (worm || differential || layout == "bevel") else { throw MCPFailure("Use a supported layout and counts from 12 to 60.") }
        guard !differential || (n.isMultiple(of: 2) && k.isMultiple(of: 2)) else {
            throw MCPFailure("Use even counts to index the two opposite spider gears.")
        }
        guard worm ? args.values["spiralDegrees"] == nil : (args.values["wormStarts"] == nil && args.values["wheelWidthMM"] == nil)
        else { throw MCPFailure("Use spiralDegrees for bevel gears, wormStarts and wheelWidthMM for worms.") }
        let module: Double = try args.required("moduleMM"), width: Double = try args.required("faceWidthMM")
        let spiral: Double = try args.optional("spiralDegrees") ?? 0
        let starts: Int = try args.optional("wormStarts") ?? 1
        let thinning: Double = try args.optional("toothThinningMM") ?? module * 0.1
        let driver = try SpurGearParameters(teeth: n, module: module, faceWidth: width,
                                            boreDiameter: args.optional("driverBoreMM") ?? 0,
                                            toothThinning: thinning, helixAngle: spiral * .pi / 180,
                                            bevelMateTeeth: worm ? nil : k, wormStarts: worm ? starts : nil)
        let wheelWidth: Double = try args.optional("wheelWidthMM") ?? (worm ? 3 * module : width * Double(n) / Double(k))
        let wheel = try SpurGearParameters(teeth: k, module: module, faceWidth: wheelWidth,
                                           boreDiameter: args.optional("wheelBoreMM") ?? 0, toothThinning: thinning,
                                           helixAngle: worm ? atan(Double(starts) / Double(n)) : -driver.helixAngle,
                                           bevelMateTeeth: worm ? nil : n)
        var steps = [Object](), stages = [Object]()
        func add(_ command: String, _ values: Object, alias: String? = nil) {
            var step: Object = ["command": "maccad_\(command)", "arguments": values]
            step["as"] = alias
            steps.append(step)
        }
        func place(_ gear: SpurGearParameters, _ key: String, _ phase: Double, _ rotation: Double,
                   _ position: [Double], from source: String? = nil) {
            var definition: Object = ["teeth": gear.teeth, "module": module, "faceWidth": gear.faceWidth,
                                      "phaseDegrees": phase.remainder(dividingBy: 2 * .pi) * 180 / .pi,
                                      "helixAngleDegrees": gear.helixAngle * 180 / .pi,
                                      "boreDiameter": gear.boreDiameter, "toothThinning": thinning]
            definition["bevelMateTeeth"] = gear.bevelMateTeeth
            definition["wormStarts"] = gear.wormStarts
            add("spur_gear", definition, alias: key)
            let id = "$\(key).bodyID"
            let side = rotation == 0 || rotation == 180
            add("set_body", ["body": id, "name": key, "appearance": side ? "turnedSteel" : "turnedBrass"])
            add("move_body", ["body": id, "pivot": "origin", "rotationDegrees": [0, rotation, 0], "translationMM": position])
            var stage: Object = ["body": id, "axis": side ? "z" : "x", "kind": "motor", "pivot": position]
            if let source {
                stage["driver"] = "$\(source).bodyID"
                stage["kind"] = worm ? "worm" : "gear"
            }
            stages.append(stage)
        }
        var report: Object = ["layout": layout, "driverPitchDiameterMM": driver.pitchDiameter,
                              "wheelPitchDiameterMM": wheel.pitchDiameter, "toothThinningMM": thinning,
                              "wheelWidthMM": wheelWidth, "wheelHelixDegrees": wheel.helixAngle * 180 / .pi]
        let halfSpace = Double.pi / Double(k)
        if worm {
            // At the crossing the worm crest points toward +Y. Center the
            // wheel gap on -Y, compensating both twists to the middle plane.
            let offset = (driver.pitchDiameter + wheel.pitchDiameter) / 2
            place(driver, "Worm", .pi / 2 - driver.centerTwist, 0, [0, 0, -width / 2])
            place(wheel, "Wheel", -.pi / 2 + halfSpace - wheel.centerTwist, 90, [-wheelWidth / 2, offset, 0], from: "Worm")
            report["axisOffsetMM"] = offset
            report["leadMM"] = Double(starts) * .pi * module
            report["wheelTurnsPerInput"] = Double(starts) / Double(k)
        } else {
            let a = wheel.pitchDiameter / 2, b = driver.pitchDiameter / 2
            place(driver, "Input", .pi, 0, [0, 0, -a])
            place(wheel, "Wheel", halfSpace, 90, [-b, 0, 0], from: "Input")
            if differential {
                place(driver, "Output", 0, 180, [0, 0, a], from: "Wheel")
                place(wheel, "Spider", .pi + halfSpace, -90, [b, 0, 0], from: "Input")
                report["outputTurnsPerInput"] = -1
            }
            report["apexMM"] = [0, 0, 0]
            report["driverPitchConeDegrees"] = atan2(Double(n), Double(k)) * 180 / .pi
            report["wheelTurnsPerInput"] = -Double(n) / Double(k)
        }
        if let rpm: Double = try args.optional("motorRPM") {
            guard abs(rpm) >= 0.1, abs(rpm) <= 3000 else { throw MCPFailure("Choose a nonzero motor speed from 0.1 to 3000 RPM in either direction.") }
            let drive: Object = ["rpm": rpm, "turns": 1, "stages": stages]
            add("motor", ["action": "save", "drive": drive])
        }
        report["steps"] = steps
        return report
    }
}
