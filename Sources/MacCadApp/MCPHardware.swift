import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var hardwareCatalogTool: Tool {
        Tool("maccad_hardware_catalog", "Read MacCad's metric coarse, UNC and UNF catalog without opening a document. Optionally filter by series or size. All dimensions are millimeters. Use the size key for Hole, Thread or a socket-head blank. The socketHeadClearance Hole preset uses clearanceMM, socketHeadCounterboreDiameterMM and socketHeadCounterboreDepthMM.",
             ["series": choice(HolePreset.Size.Series.allCases.map(\.rawValue)),
              "size": choice(HolePreset.Size.allCases.map(\.rawValue))], readOnly: true)
    }

    static var fastenerTool: Tool {
        tool("socket_head_fastener", "Preview a socket-head blank with smooth shank, length below the head in mm. The free blank seats at local Z=0 and extends along -Z. For an attached bolt pass seat from get_topology, a full circular edge on a planar face in authored space. Positive gap lifts the head in mm. Use twistDegrees about the seat normal, flip to reverse, or formulas keyed by gap and twist. Supply replace with the saved feature ID to edit, resending lengthFormula to keep it. Omit seat to retain attachment, supply a selector from beforeFeatureID to reseat, or use detach true to return to the origin. Omitted offsets persist. An explicit formulas object replaces both offset bindings.",
             ["revision": integer, "name": string, "componentID": string, "replace": string,
              "size": choice(HolePreset.Size.allCases.map(\.rawValue)), "length": number, "lengthFormula": string,
              "seat": topologySelector, "detach": boolean, "gap": number, "twistDegrees": number, "flip": boolean,
              "formulas": modelingObject(["gap": string, "twist": string], requiring: [])],
             requiring: ["revision", "size", "length"])
    }

    private static let gearFields: [String: ModelInputError.Field] = [
        "teeth": .gearTeeth, "module": .gearModule, "faceWidth": .amount, "boreDiameter": .gearBore,
        "keywayWidth": .gearKeyWidth, "keywayDepth": .gearKeyDepth, "keywayAngleDegrees": .gearKeyAngle,
        "hubDiameter": .gearHubDiameter, "hubStart": .gearHubStart, "hubEnd": .gearHubEnd,
        "spokeCount": .gearSpokeCount, "spokeWidth": .gearSpokeWidth, "windowInnerDiameter": .gearSpokeInner,
        "windowOuterDiameter": .gearSpokeOuter, "windowCornerRadius": .gearSpokeRadius, "spokeAngleDegrees": .gearSpokeAngle,
        "rimThickness": .gearRim, "toothThinning": .gearThinning, "phaseDegrees": .gearPhase,
        "pressureAngleDegrees": .gearPressure, "profileShift": .gearProfileShift, "helixAngleDegrees": .gearHelix
    ]

    private static let rackFields: [String: ModelInputError.Field] = [
        "teeth": .gearTeeth, "module": .gearModule, "faceWidth": .amount, "baseThickness": .rackBase,
        "leftExtension": .rackLeftExtension, "rightExtension": .rackRightExtension,
        "toothThinning": .gearThinning, "travel": .rackTravel, "pressureAngleDegrees": .gearPressure,
        "helixAngleDegrees": .gearHelix
    ]

    private static let coilFields: [String: ModelInputError.Field] = [
        "meanDiameter": .coilDiameter, "endMeanDiameter": .coilEndDiameter, "wireDiameter": .coilWire,
        "pitch": .coilPitch, "endPitch": .coilEndPitch,
        "turns": .coilTurns, "phaseDegrees": .coilPhase, "wallThickness": .coilWall,
        "stripThickness": .coilStripThickness
    ]

    static var helicalCoilTool: Tool {
        let phase = HelicalCoilParameters.phaseRange
        let wall = HelicalCoilParameters.wallThicknessRange(wireDiameter: HelicalCoilParameters.wireDiameterRange.upperBound)
        return tool("helical_coil", "Preview round wire, tubing or rectangular strip wound about +Z. Enter meanDiameter (starting centerline diameter), wireDiameter (stock OD or radial strip width) and pitch per turn in mm. Default solid wire. For tubing, set wallThickness from 0.01 mm through half the stock OD minus 0.01 mm. For strip, set stripThickness perpendicular to the radial width in the section normal to the path. Strip requires constant diameter and pitch. Omit wallThickness, endMeanDiameter and endPitch for strip. For round stock, endPitch varies pitch linearly over the turns and endMeanDiameter tapers the coil. Rise equals turns times average pitch. On a taper innerDiameterMM and outerDiameterMM are conservative limits. Keep wireDiameter and stripThickness at or below half the smaller mean diameter. Fractional turns are allowed. The first center is at Z=0, with phaseDegrees counterclockwise from +X. A right-hand coil (default) winds counterclockwise as it rises when viewed from +Z. Ends are normal to the path. Bind numeric fields in formulas. Formulas for stripThickness, wallThickness, endPitch and endMeanDiameter require matching numeric inputs. To edit, supply the saved feature ID as replace and resend the full definition, including formulas to retain or an empty formulas object to clear them.",
                    ["revision": integer, "name": string, "componentID": string, "replace": string,
                     "meanDiameter": range(HelicalCoilParameters.meanDiameterRange),
                     "endMeanDiameter": range(HelicalCoilParameters.meanDiameterRange),
                     "wireDiameter": range(HelicalCoilParameters.wireDiameterRange),
                     "stripThickness": range(HelicalCoilParameters.wireDiameterRange),
                     "wallThickness": range(wall),
                     "pitch": range(HelicalCoilParameters.pitchRange), "endPitch": range(HelicalCoilParameters.pitchRange),
                     "turns": range(HelicalCoilParameters.turnsRange),
                     "hand": choice(LeadScrewHand.allCases.map(\.rawValue)),
                     "phaseDegrees": range((phase.lowerBound * 180 / .pi)...(phase.upperBound * 180 / .pi)),
                     "formulas": modelingObject(coilFields.mapValues { _ in string }, requiring: [])],
                    requiring: ["revision", "meanDiameter", "wireDiameter", "pitch", "turns"])
    }

    private static func gearArguments(teeth: ClosedRange<Int>, module: ClosedRange<Double>, width: ClosedRange<Double>,
                                      fields: [String: ModelInputError.Field]) -> Object {
        let thinning = SpurGearParameters.toothThinningRange(module: module.upperBound)
        let pressure = SpurGearParameters.pressureAngleRange
        return ["revision": integer, "name": string, "componentID": string, "replace": string,
                "teeth": ["type": "integer", "minimum": teeth.lowerBound, "maximum": teeth.upperBound] as Object,
                "module": ["type": "number", "minimum": module.lowerBound, "maximum": module.upperBound] as Object,
                "faceWidth": ["type": "number", "minimum": width.lowerBound, "maximum": width.upperBound] as Object,
                "toothThinning": ["type": "number", "minimum": thinning.lowerBound, "maximum": thinning.upperBound] as Object,
                "pressureAngleDegrees": ["type": "number", "minimum": pressure.lowerBound * 180 / .pi,
                                         "maximum": pressure.upperBound * 180 / .pi] as Object,
                "formulas": modelingObject(fields.mapValues { _ in string }, requiring: [])]
    }

    static var spurGearTool: Tool {
        var arguments = gearArguments(teeth: SpurGearParameters.teethRange, module: SpurGearParameters.moduleRange,
                                      width: SpurGearParameters.faceWidthRange, fields: gearFields)
        let phase = SpurGearParameters.phaseRange, rim = SpurGearParameters.rimThicknessRange
        let shift = SpurGearParameters.profileShiftRange, helix = SpurGearParameters.helixAngleRange
        arguments["boreDiameter"] = ["type": "number", "minimum": 0] as Object
        arguments["bevelMateTeeth"] = ["type": "integer", "minimum": 12, "maximum": 60,
            "description": "Right-angle bevel gear. Width is axial. Give a signed spiral angle in helixAngleDegrees."] as Object
        arguments["wormStarts"] = ["type": "integer", "enum": [-4,-3,-2,-1,1,2,3,4],
            "description": "Signed worm starts, positive for right handed. Set teeth to pitch diameter in modules."] as Object
        let counts = SpurGearParameters.Spokes.countRange
        arguments["spokeCount"] = ["type": "integer", "minimum": counts.lowerBound, "maximum": counts.upperBound,
            "description": "External gears only. Supply spokeWidth, windowInnerDiameter, windowOuterDiameter and windowCornerRadius in mm for straight radial spokes."] as Object
        arguments["spokeWidth"] = ["type": "number", "minimum": 0.1] as Object
        arguments["windowInnerDiameter"] = ["type": "number", "minimum": 0.2,
            "description": "Inner limit of through windows. Leave at least 0.1 mm around the hub, keyway or bore."] as Object
        arguments["windowOuterDiameter"] = ["type": "number", "minimum": 0.2,
            "description": "Outer limit of through windows. Leave at least 0.1 mm below the tooth roots."] as Object
        arguments["windowCornerRadius"] = ["type": "number", "minimum": 0.1] as Object
        arguments["spokeAngleDegrees"] = ["type": "number", "minimum": -360, "maximum": 360,
            "description": "First spoke centerline measured from +X toward +Y, independent of tooth phase. Defaults to zero."] as Object
        arguments["hubDiameter"] = ["type": "number", "minimum": 0.2,
            "description": "Integral external gear hub in mm. Supply hubStart or hubEnd. Leave 0.1 mm below the roots and around the bore and keyway."] as Object
        for (field, side) in [("hubStart", "start face toward -Z"), ("hubEnd", "end face toward +Z")] {
            arguments[field] = ["type": "number", "minimum": 0, "maximum": SpurGearParameters.faceWidthRange.upperBound,
                "description": "Extension from the \(side) in mm, zero (flush) or at least 0.1. Defaults to zero."] as Object
        }
        arguments["keywayWidth"] = ["type": "number", "minimum": 0.001,
            "description": "Straight through keyway in an external gear bore. Supply both width and depth in mm. Width must be smaller than boreDiameter."] as Object
        arguments["keywayDepth"] = ["type": "number", "minimum": 0.001,
            "description": "Radially outward from the bore radius in mm. Leave 0.1 mm from the outer corners to the tooth roots."] as Object
        arguments["keywayAngleDegrees"] = ["type": "number", "minimum": -360, "maximum": 360,
            "description": "Keyway centerline from +X toward +Y, independent of phaseDegrees. Defaults to zero."] as Object
        arguments["rimThickness"] = ["type": "number", "minimum": rim.lowerBound, "maximum": rim.upperBound] as Object
        arguments["profileShift"] = ["type": "number", "minimum": shift.lowerBound, "maximum": shift.upperBound,
                                      "description": "External gear only. Unitless coefficient, default zero. Multiply by module for the radial shift in mm."] as Object
        arguments["phaseDegrees"] = ["type": "number", "minimum": phase.lowerBound * 180 / .pi,
                                     "maximum": phase.upperBound * 180 / .pi] as Object
        arguments["helixAngleDegrees"] = ["type": "number", "minimum": helix.lowerBound * 180 / .pi,
                                          "maximum": helix.upperBound * 180 / .pi,
                                          "description": "Positive angles start counterclockwise as Z increases, viewed from +Z. Use the same signed angle on a ring and its planet."] as Object
        arguments["herringbone"] = ["type": "boolean", "default": false,
                                    "description": "Reverse the helix at mid-width and return to the original phase. Align the midplanes of mating gears."] as Object
        return tool("spur_gear", "Preview a spur, helical, herringbone, bevel or worm gear at the local XY origin, width along +Z. Lengths are in mm. Use maccad_gear_drive for bevel and worm layouts. Match transverse module and pressureAngleDegrees (14.5–25, default 20) on mating parts. For 12–60 external teeth, optional unitless profileShift (−0.5 to 0.5) changes the root and tip diameters and tooth thickness while preserving pitch diameter. Supply a valid numeric starting shift even with formulas when needed to avoid undercut, e.g. 0.4 for 12 teeth at 20°. The preview reports profileShiftMM and basePitchMM. Omit rimThickness. Optional helixAngleDegrees (−45 to 45 at the pitch circle) uses positive for right-hand, negative for left-hand, zero for straight teeth. Set herringbone true for mirrored teeth joined at the center without a gap. The twist limit is ±90° over the whole face for single helices or each half for herringbone. Read centerTwistDegrees and faceTwistDegrees relative to the starting face. For aligned +Z axes, use opposite helix signs on two external gears. Use the same signed angle for an internal ring and its planet. A bore must be zero or at least 0.002 mm and leave 0.1 mm radially below the roots. For an internal ring use 34–60 teeth and numeric rimThickness measured outward from the roots. Omit profileShift and boreDiameter and their formulas on a ring. Optional toothThinning reduces tooth thickness at pitch by up to one quarter of the module. Optional phaseDegrees turns the first tooth center counterclockwise from +X about +Z at the starting face. Both default to zero. To edit, supply replace with the enabled gear feature ID and full definition. Resend formulas to keep them or pass an empty formulas object to clear them.",
                    arguments, requiring: ["revision", "teeth", "module", "faceWidth"])
    }

    static var gearRackTool: Tool {
        var arguments = gearArguments(teeth: GearRackParameters.teethRange, module: GearRackParameters.moduleRange,
                                      width: GearRackParameters.faceWidthRange, fields: rackFields)
        let base = GearRackParameters.baseThicknessRange, travel = GearRackParameters.travelRange
        arguments["baseThickness"] = ["type": "number", "minimum": base.lowerBound, "maximum": base.upperBound] as Object
        arguments["travel"] = ["type": "number", "minimum": travel.lowerBound, "maximum": travel.upperBound] as Object
        let limits = GearRackParameters.extensionRange
        let extensionLength: Object = ["type": "number", "minimum": limits.lowerBound, "maximum": limits.upperBound]
        arguments["leftExtension"] = extensionLength
        arguments["rightExtension"] = extensionLength
        let helix = GearRackParameters.helixAngleRange
        arguments["helixAngleDegrees"] = ["type": "number", "minimum": helix.lowerBound * 180 / .pi,
                                          "maximum": helix.upperBound * 180 / .pi,
                                          "description": "Signed tooth angle from +Z toward +X, matching a +Y pinion with aligned +Z."] as Object
        arguments["herringbone"] = ["type": "boolean", "default": false,
                                    "description": "Reverse the helix at mid-width to return the teeth to their starting X coordinates."] as Object
        return tool("gear_rack", "Preview a gear rack along X with pitch line at Y=0, tips toward +Y and faceWidth along +Z. Enter lengths in mm. Use pressureAngleDegrees from 14.5 to 25 (default 20). Match transverse module and pressure angle. For a pinion on +Y with aligned +Z, use the same signed helixAngleDegrees (−45 to 45, default 0). Positive angles lean toward +X as Z increases. For joined chevrons set herringbone true on both parts. baseThickness extends below the roots. travel sets the X midpoint of the toothed span at Z=0. spanShiftMM gives the signed X shift over the full width or to mid-width on a herringbone rack. The backing automatically extends toward the shift. leftExtension and rightExtension add plain mounting stock to the base along −X and +X without shifting teeth. toothThinning reduces total tooth thickness at pitch by up to one quarter of the module. Travel, both extensions and thinning default to zero. The preview reports basePitchMM, toothedLengthMM, overall lengthMM and signed leftEndMM and rightEndMM. Use formulas for any dimension. To edit, supply replace with an enabled rack feature ID and the complete definition. Resend formulas to keep them or send an empty formulas object to clear them.",
                    arguments, requiring: ["revision", "teeth", "module", "faceWidth", "baseThickness"])
    }

    private func gearPressureAngle(_ args: Arguments) throws -> Double {
        guard let degrees: Double = try args.optional("pressureAngleDegrees") else { return SpurGearParameters.pressureAngle }
        return degrees * .pi / 180
    }

    func spurGear(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        var spokes: SpurGearParameters.Spokes?
        let spokeFields = ["spokeCount", "spokeWidth", "windowInnerDiameter", "windowOuterDiameter", "windowCornerRadius", "spokeAngleDegrees"]
        if spokeFields.contains(where: { args.values[$0] != nil }) {
            let angle: Double = try args.optional("spokeAngleDegrees") ?? 0
            spokes = try .init(count: args.required("spokeCount"), width: args.required("spokeWidth"),
                               innerDiameter: args.required("windowInnerDiameter"), outerDiameter: args.required("windowOuterDiameter"),
                               cornerRadius: args.required("windowCornerRadius"), angle: angle * .pi / 180)
        }
        var hub: SpurGearParameters.Hub?
        if ["hubDiameter", "hubStart", "hubEnd"].contains(where: { args.values[$0] != nil }) {
            hub = try .init(diameter: args.required("hubDiameter"), start: args.optional("hubStart") ?? 0,
                            end: args.optional("hubEnd") ?? 0)
        }
        var keyway: SpurGearParameters.Keyway?
        if ["keywayWidth", "keywayDepth", "keywayAngleDegrees"].contains(where: { args.values[$0] != nil }) {
            let angle: Double = try args.optional("keywayAngleDegrees") ?? 0
            keyway = try .init(width: args.required("keywayWidth"), depth: args.required("keywayDepth"), angle: angle * .pi / 180)
        }
        let phase: Double = try args.optional("phaseDegrees") ?? 0
        let helix: Double = try args.optional("helixAngleDegrees") ?? 0
        let gear = try SpurGearParameters(teeth: args.required("teeth"), module: args.required("module"),
                                          faceWidth: args.required("faceWidth"), boreDiameter: args.optional("boreDiameter") ?? 0,
                                          toothThinning: args.optional("toothThinning") ?? 0, phase: phase * .pi / 180,
                                          rimThickness: args.optional("rimThickness"), pressureAngleRadians: gearPressureAngle(args),
                                          profileShift: args.optional("profileShift") ?? 0, helixAngle: helix * .pi / 180,
                                          herringbone: args.optional("herringbone") ?? false, keyway: keyway, hub: hub, spokes: spokes,
                                          bevelMateTeeth: args.optional("bevelMateTeeth"), wormStarts: args.optional("wormStarts"))
        return try hardwareFeature(.spurGear(gear), fields: Self.gearFields, args: args, in: part, componentID: componentID)
    }

    func gearRack(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let helix: Double = try args.optional("helixAngleDegrees") ?? 0
        let rack = try GearRackParameters(teeth: args.required("teeth"), module: args.required("module"),
                                          faceWidth: args.required("faceWidth"), baseThickness: args.required("baseThickness"),
                                          toothThinning: args.optional("toothThinning") ?? 0, travel: args.optional("travel") ?? 0,
                                          pressureAngleRadians: gearPressureAngle(args),
                                          leftExtension: args.optional("leftExtension") ?? 0,
                                          rightExtension: args.optional("rightExtension") ?? 0,
                                          helixAngle: helix * .pi / 180, herringbone: args.optional("herringbone") ?? false)
        return try hardwareFeature(.gearRack(rack), fields: Self.rackFields, args: args, in: part, componentID: componentID)
    }

    func helicalCoil(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let phase: Double = try args.optional("phaseDegrees") ?? 0
        let coil = try HelicalCoilParameters(meanDiameter: args.required("meanDiameter"), wireDiameter: args.required("wireDiameter"),
                                             pitch: args.required("pitch"), turns: args.required("turns"),
                                             hand: args.optional("hand") ?? .right, phase: phase * .pi / 180,
                                             wallThickness: args.optional("wallThickness"),
                                             endMeanDiameter: args.optional("endMeanDiameter"), endPitch: args.optional("endPitch"),
                                             stripThickness: args.optional("stripThickness"))
        return try hardwareFeature(.helicalCoil(coil), fields: Self.coilFields, args: args, in: part, componentID: componentID)
    }

    private func hardwareFeature(_ parameters: Feature.Parameters, fields: [String: ModelInputError.Field],
                                 args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        var feature: Feature
        if let id: CADID = try args.optional("replace") {
            guard args.values["componentID"] == nil, let prior = part.package.manifest.features.first(where: { $0.id == id }),
                  prior.enabled else {
                throw MCPFailure("Choose an enabled feature and omit componentID during replacement.")
            }
            switch (prior.parameters, parameters) {
            case (.spurGear, .spurGear), (.gearRack, .gearRack), (.helicalCoil, .helicalCoil): break
            default: throw MCPFailure("Choose a saved \(parameters.title) feature to edit.")
            }
            guard prior.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Include the formulas to keep or supply an empty formulas object to clear them.")
            }
            feature = prior
            feature.parameters = parameters
        } else {
            let owner = try componentOwner(args, in: part, fallback: componentID)
            feature = Feature(parameters, inputs: [], componentID: owner)
        }
        feature.expressions = try dimensionExpressions(args, parameters: parameters, fields: fields)
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func hardwareCatalog(_ args: Arguments) throws -> Object {
        let size: HolePreset.Size? = try args.optional("size")
        let series: String? = try args.optional("series")
        let items = try HolePreset.Size.allCases.filter {
            (size == nil || $0 == size) && (series == nil || $0.series.rawValue == series)
        }.map { entry -> Object in
            let head = entry.socketHead
            let socket = HolePreset(size: entry, kind: .socketHeadClearance)
            guard case .counterbore(let diameter, let depth)? = socket.socketHeadEntrance else {
                throw MCPFailure("The socket-head counterbore is unavailable for \(entry.label).")
            }
            return ["size": entry.rawValue, "label": entry.label, "series": entry.series.rawValue,
                    "nominalDiameterMM": entry.nominalDiameter, "pitchMM": entry.pitch,
                    "clearanceMM": HolePreset(size: entry, kind: .clearance).diameter,
                    "tapDrillMM": HolePreset(size: entry, kind: .tapDrill).diameter,
                    "headDiameterMM": head.diameter, "headHeightMM": head.height,
                    "socketHeadCounterboreDiameterMM": diameter, "socketHeadCounterboreDepthMM": depth,
                    "socketAcrossFlatsMM": head.socketAcrossFlats, "socketDepthMM": head.socketDepth]
        }
        return ["total": items.count, "items": items]
    }

    private func fastenerSeat(_ selector: Arguments, in stock: PartEvaluation) throws -> FeatureInput {
        let body = try activeBody(selector.required("body"), in: stock, authored: true)
        let mesh = body.scene.mesh
        let producer: CADID = try selector.required("featureID")
        let key = try mesh.preferredEdgeReference(selector.required("reference"))
        guard producer == body.version.featureId,
              mesh.circularEdges.contains(where: { mesh.edgeReferences[$0.key] == key }) else {
            throw MCPFailure("Choose a circular seat edge from the stock immediately before the fastener.")
        }
        return .edge(body.version, key)
    }

    func fastener(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        var saved: Feature?
        var previous: RigidTransform.FaceAlignment?
        let stock: PartEvaluation
        if let id: CADID = try args.optional("replace") {
            guard args.values["componentID"] == nil, let prior = part.package.manifest.features.first(where: { $0.id == id }),
                  prior.enabled, case .socketHeadFastener(let blank) = prior.parameters,
                  let prefix = part.historyPrefix(before: id) else {
                throw MCPFailure("Choose an enabled socket-head fastener and omit componentID during replacement.")
            }
            saved = prior
            previous = blank.seatAlignment
            stock = prefix
        } else {
            stock = part
        }

        var inputs = saved?.inputs ?? []
        if try args.optional("detach") ?? false {
            guard previous != nil, args.values["seat"] == nil else {
                throw MCPFailure("Detach only a seated fastener and omit seat.")
            }
            inputs = []
        } else if args.values["seat"] != nil {
            inputs = [try fastenerSeat(Arguments(values: args.object("seat")), in: stock)]
        }

        var alignment: RigidTransform.FaceAlignment?
        if !inputs.isEmpty {
            let gap: Double? = try args.optional("gap")
            let degrees: Double? = try args.optional("twistDegrees")
            let flip: Bool = try args.optional("flip") ?? (previous?.normalRelation == .same)
            alignment = try .init(gap: gap ?? previous?.gap ?? 0, twist: degrees.map { $0 * .pi / 180 } ?? previous?.twist ?? 0,
                                  normalRelation: flip ? .same : .opposed, referenceKind: .circularEdge)
        } else if ["gap", "twistDegrees", "flip", "formulas"].contains(where: { args.values[$0] != nil }) {
            throw MCPFailure("Set gap, twistDegrees, flip and offset formulas only on a seated fastener.")
        }
        let blank = try SocketHeadFastenerParameters(size: args.required("size"), length: args.required("length"),
                                                     seatAlignment: alignment)
        var feature: Feature
        if let saved {
            feature = saved
            feature.parameters = .socketHeadFastener(blank)
            feature.inputs = inputs
        } else {
            let fallback = inputs.isEmpty ? componentID : stock.package.manifest.componentOwner(of: inputs[0])
            let owner = try componentOwner(args, in: part, fallback: fallback)
            feature = Feature(.socketHeadFastener(blank), inputs: inputs, componentID: owner)
        }
        feature.expressions = try dimensionExpressions(args, parameters: feature.parameters,
                                                       fields: ["gap": .alignmentGap, "twist": .alignmentTwist])
        if let saved, alignment != nil, args.values["formulas"] == nil {
            feature.expressions += saved.expressions.filter {
                ($0.field == .alignmentGap && args.values["gap"] == nil)
                    || ($0.field == .alignmentTwist && args.values["twistDegrees"] == nil)
            }
        }
        if let formula: String = try args.optional("lengthFormula") {
            feature.expressions.insert(try .init(field: .amount, formula: sketchFormula(formula)), at: 0)
        }
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }
}
