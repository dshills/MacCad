import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var hardwareCatalogTool: Tool {
        Tool("maccad_hardware_catalog", "Read MacCad's metric coarse, UNC and UNF catalog without opening a document. Optionally filter by series or size. All dimensions are millimeters. Use the size key for Hole, Thread or a socket-head blank.",
             ["series": choice(HolePreset.Size.Series.allCases.map(\.rawValue)),
              "size": choice(HolePreset.Size.allCases.map(\.rawValue))], readOnly: true)
    }

    static var fastenerTool: Tool {
        tool("socket_head_fastener", "Preview a socket-head blank. The head seats at local Z=0 with a blind hex recess. The smooth nominal shank extends along -Z. Length below the head is in mm. Supply replace with the saved feature ID to edit, resending lengthFormula to keep it.",
             ["revision": integer, "name": string, "componentID": string, "replace": string,
              "size": choice(HolePreset.Size.allCases.map(\.rawValue)), "length": number, "lengthFormula": string],
             requiring: ["revision", "size", "length"])
    }

    private static let gearFields: [String: ModelInputError.Field] = [
        "teeth": .gearTeeth, "module": .gearModule, "faceWidth": .amount, "boreDiameter": .gearBore,
        "toothThinning": .gearThinning, "phaseDegrees": .gearPhase
    ]

    static var spurGearTool: Tool {
        let teeth = SpurGearParameters.teethRange
        let module = SpurGearParameters.moduleRange
        let width = SpurGearParameters.faceWidthRange
        let thinning = SpurGearParameters.toothThinningRange(module: module.upperBound)
        let phase = SpurGearParameters.phaseRange
        return tool("spur_gear", "Preview a 20° spur gear at the local XY origin, width along +Z. Use mm for module, faceWidth and boreDiameter. A zero or omitted bore gives a solid center. A bore must be at least 0.002 mm and leave 0.1 mm radially below the roots. Optional toothThinning reduces total tooth thickness at pitch in mm by up to one quarter of the module. Optional phaseDegrees turns the first tooth counterclockwise from +X about +Z. Both default to zero. Supply replace with an enabled gear feature ID and the full definition to edit. Resend formulas to keep them, or send an empty formulas object to clear them.",
                    ["revision": integer, "name": string, "componentID": string, "replace": string,
                     "teeth": ["type": "integer", "minimum": teeth.lowerBound, "maximum": teeth.upperBound] as Object,
                     "module": ["type": "number", "minimum": module.lowerBound, "maximum": module.upperBound] as Object,
                     "faceWidth": ["type": "number", "minimum": width.lowerBound, "maximum": width.upperBound] as Object,
                     "boreDiameter": ["type": "number", "minimum": 0] as Object,
                     "toothThinning": ["type": "number", "minimum": thinning.lowerBound, "maximum": thinning.upperBound] as Object,
                     "phaseDegrees": ["type": "number", "minimum": phase.lowerBound * 180 / .pi,
                                      "maximum": phase.upperBound * 180 / .pi] as Object,
                     "formulas": modelingObject(gearFields.mapValues { _ in string }, requiring: [])],
                    requiring: ["revision", "teeth", "module", "faceWidth"])
    }

    func spurGear(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let phase: Double = try args.optional("phaseDegrees") ?? 0
        let gear = try SpurGearParameters(teeth: args.required("teeth"), module: args.required("module"),
                                          faceWidth: args.required("faceWidth"), boreDiameter: args.optional("boreDiameter") ?? 0,
                                          toothThinning: args.optional("toothThinning") ?? 0, phase: phase * .pi / 180)
        var feature: Feature
        if let id: CADID = try args.optional("replace") {
            guard args.values["componentID"] == nil, let prior = part.package.manifest.features.first(where: { $0.id == id }),
                  prior.enabled, case .spurGear = prior.parameters else {
                throw MCPFailure("Choose an enabled spur gear and omit componentID during replacement.")
            }
            guard prior.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Include the gear formulas to keep or supply an empty formulas object to clear them.")
            }
            feature = prior
            feature.parameters = .spurGear(gear)
        } else {
            let owner = try componentOwner(args, in: part, fallback: componentID)
            feature = Feature(.spurGear(gear), inputs: [], componentID: owner)
        }
        feature.expressions = try dimensionExpressions(args, parameters: feature.parameters, fields: Self.gearFields)
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func hardwareCatalog(_ args: Arguments) throws -> Object {
        let size: HolePreset.Size? = try args.optional("size")
        let series: String? = try args.optional("series")
        let items = HolePreset.Size.allCases.filter {
            (size == nil || $0 == size) && (series == nil || $0.series.rawValue == series)
        }.map { entry -> Object in
            let head = entry.socketHead
            return ["size": entry.rawValue, "label": entry.label, "series": entry.series.rawValue,
                    "nominalDiameterMM": entry.nominalDiameter, "pitchMM": entry.pitch,
                    "clearanceMM": HolePreset(size: entry, kind: .clearance).diameter,
                    "tapDrillMM": HolePreset(size: entry, kind: .tapDrill).diameter,
                    "headDiameterMM": head.diameter, "headHeightMM": head.height,
                    "socketAcrossFlatsMM": head.socketAcrossFlats, "socketDepthMM": head.socketDepth]
        }
        return ["total": items.count, "items": items]
    }

    func fastener(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let blank = try SocketHeadFastenerParameters(size: args.required("size"), length: args.required("length"))
        var feature: Feature
        if let id: CADID = try args.optional("replace") {
            guard args.values["componentID"] == nil, let prior = part.package.manifest.features.first(where: { $0.id == id }),
                  prior.enabled, case .socketHeadFastener = prior.parameters else {
                throw MCPFailure("Choose an enabled socket-head fastener and omit componentID during replacement.")
            }
            feature = prior
            feature.parameters = .socketHeadFastener(blank)
        } else {
            let owner = try componentOwner(args, in: part, fallback: componentID)
            feature = Feature(.socketHeadFastener(blank), inputs: [], componentID: owner)
        }
        feature.expressions = []
        if let formula: String = try args.optional("lengthFormula") {
            feature.expressions = [try .init(field: .amount, formula: ParameterFormula(formula, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))]
        }
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }
}
