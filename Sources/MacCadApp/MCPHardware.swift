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
