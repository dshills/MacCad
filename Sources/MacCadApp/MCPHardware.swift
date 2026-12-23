import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var hardwareCatalogTool: Tool {
        Tool("maccad_hardware_catalog", "Read MacCad's metric coarse, UNC and UNF catalog without opening a document. Optionally filter by series or size. All dimensions are millimeters. Use the size key for Hole, Thread or a socket-head blank. The socketHeadClearance Hole preset uses clearanceMM, socketHeadCounterboreDiameterMM and socketHeadCounterboreDepthMM.",
             ["series": choice(HolePreset.Size.Series.self), "size": choice(HolePreset.Size.self)], readOnly: true)
    }

    static var fastenerTool: Tool {
        tool("socket_head_fastener", "Preview a socket-head blank with smooth shank, length below the head in mm. The free blank seats at local Z=0 and extends along -Z. For an attached bolt pass seat from get_topology, a full circular edge on a planar face in authored space. Positive gap lifts the head in mm. Use twistDegrees about the seat normal, flip to reverse, or formulas keyed by gap and twist. Supply replace with the saved feature ID to edit, resending lengthFormula to keep it. Omit seat to retain attachment, supply a selector from beforeFeatureID to reseat, or use detach true to return to the origin. Omitted offsets persist. An explicit formulas object replaces both offset bindings.",
             ["revision": integer, "name": string, "componentID": string, "replace": string, "size": choice(HolePreset.Size.self),
              "length": number, "lengthFormula": string, "seat": topologySelector, "detach": boolean, "gap": number,
              "twistDegrees": number, "flip": boolean, "formulas": formulaObject(["gap", "twist"])],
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
        "leftExtension": .rackLeftExtension, "rightExtension": .rackRightExtension, "toothThinning": .gearThinning,
        "travel": .rackTravel, "pressureAngleDegrees": .gearPressure, "helixAngleDegrees": .gearHelix
    ]
    private static let coilFields: [String: ModelInputError.Field] = [
        "meanDiameter": .coilDiameter, "endMeanDiameter": .coilEndDiameter, "wireDiameter": .coilWire,
        "pitch": .coilPitch, "endPitch": .coilEndPitch, "turns": .coilTurns, "phaseDegrees": .coilPhase,
        "wallThickness": .coilWall, "stripThickness": .coilStripThickness
    ]

    static var helicalCoilTool: Tool {
        let d = range(HelicalCoilParameters.meanDiameterRange), w = range(HelicalCoilParameters.wireDiameterRange), p = range(HelicalCoilParameters.pitchRange)
        let wall = HelicalCoilParameters.wallThicknessRange(wireDiameter: HelicalCoilParameters.wireDiameterRange.upperBound)
        return tool("helical_coil", "Preview round wire, tubing or rectangular strip wound about +Z. Enter meanDiameter (starting centerline diameter), wireDiameter (stock OD or radial strip width) and pitch per turn in mm. Default solid wire. For tubing, set wallThickness from 0.01 mm through half the stock OD minus 0.01 mm. For strip, set stripThickness perpendicular to the radial width in the section normal to the path. Strip requires constant diameter and pitch. Omit wallThickness, endMeanDiameter and endPitch for strip. For round stock, endPitch varies pitch linearly over the turns and endMeanDiameter tapers the coil. Rise equals turns times average pitch. On a taper innerDiameterMM and outerDiameterMM are conservative limits. Keep wireDiameter and stripThickness at or below half the smaller mean diameter. Fractional turns are allowed. The first center is at Z=0, with phaseDegrees counterclockwise from +X. A right-hand coil (default) winds counterclockwise as it rises when viewed from +Z. Ends are normal to the path. Bind numeric fields in formulas. Formulas for stripThickness, wallThickness, endPitch and endMeanDiameter require matching numeric inputs. To edit, supply the saved feature ID as replace and resend the full definition, including formulas to retain or an empty formulas object to clear them.",
                    ["revision": integer, "name": string, "componentID": string, "replace": string, "meanDiameter": d, "endMeanDiameter": d,
                     "wireDiameter": w, "stripThickness": w, "wallThickness": range(wall), "pitch": p, "endPitch": p,
                     "turns": range(HelicalCoilParameters.turnsRange), "hand": choice(LeadScrewHand.self),
                     "phaseDegrees": degRange(HelicalCoilParameters.phaseRange), "formulas": formulaObject(coilFields)],
                    requiring: ["revision", "meanDiameter", "wireDiameter", "pitch", "turns"])
    }

    private static func gearArguments(teeth: ClosedRange<Int>, module: ClosedRange<Double>, width: ClosedRange<Double>,
                                      helix: ClosedRange<Double>, helixNote: String, herringboneNote: String,
                                      fields: [String: ModelInputError.Field], extra: Object) -> Object {
        (["revision": integer, "name": string, "componentID": string, "replace": string,
          "teeth": intRange(teeth), "module": range(module), "faceWidth": range(width),
          "toothThinning": range(SpurGearParameters.toothThinningRange(module: module.upperBound)),
          "pressureAngleDegrees": degRange(SpurGearParameters.pressureAngleRange),
          "helixAngleDegrees": degRange(helix, description: helixNote),
          "herringbone": ["type": "boolean", "default": false, "description": herringboneNote] as Object,
          "formulas": formulaObject(fields)] as Object).merging(extra) { _, v in v }
    }

    static var spurGearTool: Tool {
        let hubRange = 0...SpurGearParameters.faceWidthRange.upperBound
        let args = gearArguments(teeth: SpurGearParameters.teethRange, module: SpurGearParameters.moduleRange, width: SpurGearParameters.faceWidthRange,
                                 helix: SpurGearParameters.helixAngleRange,
                                 helixNote: "Positive angles start counterclockwise as Z increases, viewed from +Z. Use the same signed angle on a ring and its planet.",
                                 herringboneNote: "Reverse the helix at mid-width and return to the original phase. Align the midplanes of mating gears.",
                                 fields: gearFields, extra: [
            "boreDiameter": numMin(0), "spokeWidth": numMin(0.1), "windowCornerRadius": numMin(0.1),
            "rimThickness": range(SpurGearParameters.rimThicknessRange), "phaseDegrees": degRange(SpurGearParameters.phaseRange),
            "bevelMateTeeth": intRange(12...60, description: "Right-angle bevel gear. Width is axial. Give a signed spiral angle in helixAngleDegrees."),
            "wormStarts": ["type": "integer", "enum": [-4,-3,-2,-1,1,2,3,4], "description": "Signed worm starts, positive for right handed. Set teeth to pitch diameter in modules."] as Object,
            "spokeCount": intRange(SpurGearParameters.Spokes.countRange, description: "External gears only. Supply spokeWidth, windowInnerDiameter, windowOuterDiameter and windowCornerRadius in mm for straight radial spokes."),
            "windowInnerDiameter": numMin(0.2, description: "Inner limit of through windows. Leave at least 0.1 mm around the hub, keyway or bore."),
            "windowOuterDiameter": numMin(0.2, description: "Outer limit of through windows. Leave at least 0.1 mm below the tooth roots."),
            "spokeAngleDegrees": range(-360...360, description: "First spoke centerline measured from +X toward +Y, independent of tooth phase. Defaults to zero."),
            "hubDiameter": numMin(0.2, description: "Integral external gear hub in mm. Supply hubStart or hubEnd. Leave 0.1 mm below the roots and around the bore and keyway."),
            "hubStart": range(hubRange, description: "Extension from the start face toward -Z in mm, zero (flush) or at least 0.1. Defaults to zero."),
            "hubEnd": range(hubRange, description: "Extension from the end face toward +Z in mm, zero (flush) or at least 0.1. Defaults to zero."),
            "keywayWidth": numMin(0.001, description: "Straight through keyway in an external gear bore. Supply both width and depth in mm. Width must be smaller than boreDiameter."),
            "keywayDepth": numMin(0.001, description: "Radially outward from the bore radius in mm. Leave 0.1 mm from the outer corners to the tooth roots."),
            "keywayAngleDegrees": range(-360...360, description: "Keyway centerline from +X toward +Y, independent of phaseDegrees. Defaults to zero."),
            "profileShift": range(SpurGearParameters.profileShiftRange, description: "External gear only. Unitless coefficient, default zero. Multiply by module for the radial shift in mm.")
        ])
        return tool("spur_gear", "Preview a spur, helical, herringbone, bevel or worm gear at the local XY origin, width along +Z. Lengths are in mm. Use maccad_gear_drive for bevel and worm layouts. Match transverse module and pressureAngleDegrees (14.5–25, default 20) on mating parts. For 12–60 external teeth, optional unitless profileShift (−0.5 to 0.5) changes the root and tip diameters and tooth thickness while preserving pitch diameter. Supply a valid numeric starting shift even with formulas when needed to avoid undercut, e.g. 0.4 for 12 teeth at 20°. The preview reports profileShiftMM and basePitchMM. Omit rimThickness. Optional helixAngleDegrees (−45 to 45 at the pitch circle) uses positive for right-hand, negative for left-hand, zero for straight teeth. Set herringbone true for mirrored teeth joined at the center without a gap. The twist limit is ±90° over the whole face for single helices or each half for herringbone. Read centerTwistDegrees and faceTwistDegrees relative to the starting face. For aligned +Z axes, use opposite helix signs on two external gears. Use the same signed angle for an internal ring and its planet. A bore must be zero or at least 0.002 mm and leave 0.1 mm radially below the roots. For an internal ring use 34–60 teeth and numeric rimThickness measured outward from the roots. Omit profileShift and boreDiameter and their formulas on a ring. Optional toothThinning reduces tooth thickness at pitch by up to one quarter of the module. Optional phaseDegrees turns the first tooth center counterclockwise from +X about +Z at the starting face. Both default to zero. To edit, supply replace with the enabled gear feature ID and full definition. Resend formulas to keep them or pass an empty formulas object to clear them.",
                    args, requiring: ["revision", "teeth", "module", "faceWidth"])
    }

    static var gearRackTool: Tool {
        let ext = range(GearRackParameters.extensionRange)
        let args = gearArguments(teeth: GearRackParameters.teethRange, module: GearRackParameters.moduleRange, width: GearRackParameters.faceWidthRange,
                                 helix: GearRackParameters.helixAngleRange,
                                 helixNote: "Signed tooth angle from +Z toward +X, matching a +Y pinion with aligned +Z.",
                                 herringboneNote: "Reverse the helix at mid-width to return the teeth to their starting X coordinates.",
                                 fields: rackFields, extra: [
            "baseThickness": range(GearRackParameters.baseThicknessRange), "travel": range(GearRackParameters.travelRange),
            "leftExtension": ext, "rightExtension": ext
        ])
        return tool("gear_rack", "Preview a gear rack along X with pitch line at Y=0, tips toward +Y and faceWidth along +Z. Enter lengths in mm. Use pressureAngleDegrees from 14.5 to 25 (default 20). Match transverse module and pressure angle. For a pinion on +Y with aligned +Z, use the same signed helixAngleDegrees (−45 to 45, default 0). Positive angles lean toward +X as Z increases. For joined chevrons set herringbone true on both parts. baseThickness extends below the roots. travel sets the X midpoint of the toothed span at Z=0. spanShiftMM gives the signed X shift over the full width or to mid-width on a herringbone rack. The backing automatically extends toward the shift. leftExtension and rightExtension add plain mounting stock to the base along −X and +X without shifting teeth. toothThinning reduces total tooth thickness at pitch by up to one quarter of the module. Travel, both extensions and thinning default to zero. The preview reports basePitchMM, toothedLengthMM, overall lengthMM and signed leftEndMM and rightEndMM. Use formulas for any dimension. To edit, supply replace with an enabled rack feature ID and the complete definition. Resend formulas to keep them or send an empty formulas object to clear them.",
                    args, requiring: ["revision", "teeth", "module", "faceWidth", "baseThickness"])
    }

    func spurGear(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let spokes: SpurGearParameters.Spokes? = args.hasAny(["spokeCount", "spokeWidth", "windowInnerDiameter", "windowOuterDiameter", "windowCornerRadius", "spokeAngleDegrees"])
            ? try .init(count: args.required("spokeCount"), width: args.required("spokeWidth"),
                        innerDiameter: args.required("windowInnerDiameter"), outerDiameter: args.required("windowOuterDiameter"),
                        cornerRadius: args.required("windowCornerRadius"), angle: args.optionalRadians("spokeAngleDegrees") ?? 0) : nil
        let hub: SpurGearParameters.Hub? = args.hasAny(["hubDiameter", "hubStart", "hubEnd"])
            ? try .init(diameter: args.required("hubDiameter"), start: args.optional("hubStart") ?? 0, end: args.optional("hubEnd") ?? 0) : nil
        let keyway: SpurGearParameters.Keyway? = args.hasAny(["keywayWidth", "keywayDepth", "keywayAngleDegrees"])
            ? try .init(width: args.required("keywayWidth"), depth: args.required("keywayDepth"), angle: args.optionalRadians("keywayAngleDegrees") ?? 0) : nil
        let gear = try SpurGearParameters(
            teeth: args.required("teeth"), module: args.required("module"), faceWidth: args.required("faceWidth"),
            boreDiameter: args.optional("boreDiameter") ?? 0, toothThinning: args.optional("toothThinning") ?? 0,
            phase: args.optionalRadians("phaseDegrees") ?? 0, rimThickness: args.optional("rimThickness"),
            pressureAngleRadians: args.optionalRadians("pressureAngleDegrees") ?? SpurGearParameters.pressureAngle,
            profileShift: args.optional("profileShift") ?? 0, helixAngle: args.optionalRadians("helixAngleDegrees") ?? 0,
            herringbone: args.optional("herringbone") ?? false, keyway: keyway, hub: hub, spokes: spokes,
            bevelMateTeeth: args.optional("bevelMateTeeth"), wormStarts: args.optional("wormStarts"))
        return try hardwareFeature(.spurGear(gear), fields: Self.gearFields, args: args, in: part, componentID: componentID)
    }

    func gearRack(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let rack = try GearRackParameters(
            teeth: args.required("teeth"), module: args.required("module"), faceWidth: args.required("faceWidth"),
            baseThickness: args.required("baseThickness"), toothThinning: args.optional("toothThinning") ?? 0,
            travel: args.optional("travel") ?? 0,
            pressureAngleRadians: args.optionalRadians("pressureAngleDegrees") ?? SpurGearParameters.pressureAngle,
            leftExtension: args.optional("leftExtension") ?? 0, rightExtension: args.optional("rightExtension") ?? 0,
            helixAngle: args.optionalRadians("helixAngleDegrees") ?? 0, herringbone: args.optional("herringbone") ?? false)
        return try hardwareFeature(.gearRack(rack), fields: Self.rackFields, args: args, in: part, componentID: componentID)
    }

    func helicalCoil(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        let coil = try HelicalCoilParameters(
            meanDiameter: args.required("meanDiameter"), wireDiameter: args.required("wireDiameter"),
            pitch: args.required("pitch"), turns: args.required("turns"), hand: args.optional("hand") ?? .right,
            phase: args.optionalRadians("phaseDegrees") ?? 0, wallThickness: args.optional("wallThickness"),
            endMeanDiameter: args.optional("endMeanDiameter"), endPitch: args.optional("endPitch"), stripThickness: args.optional("stripThickness"))
        return try hardwareFeature(.helicalCoil(coil), fields: Self.coilFields, args: args, in: part, componentID: componentID)
    }

    private func hardwareFeature(_ parameters: Feature.Parameters, fields: [String: ModelInputError.Field],
                                 args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        var feature: Feature
        if let id: CADID = try args.optional("replace") {
            guard !args.has("componentID"), let prior = part.package.manifest.features.first(where: { $0.id == id }), prior.enabled else {
                throw MCPFailure("Choose an enabled feature and omit componentID during replacement.")
            }
            switch (prior.parameters, parameters) {
            case (.spurGear, .spurGear), (.gearRack, .gearRack), (.helicalCoil, .helicalCoil): break
            default: throw MCPFailure("Choose a saved \(parameters.title) feature to edit.")
            }
            guard prior.expressions.isEmpty || args.has("formulas") else {
                throw MCPFailure("Include the formulas to keep or supply an empty formulas object to clear them.")
            }
            feature = prior; feature.parameters = parameters
        } else {
            feature = Feature(parameters, inputs: [], componentID: try componentOwner(args, in: part, fallback: componentID))
        }
        feature.expressions = try dimensionExpressions(args, parameters: parameters, fields: fields)
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func hardwareCatalog(_ args: Arguments) throws -> Object {
        let size: HolePreset.Size? = try args.optional("size"), series: String? = try args.optional("series")
        let items = try HolePreset.Size.allCases.filter { (size == nil || $0 == size) && (series == nil || $0.series.rawValue == series) }.map { entry -> Object in
            let head = entry.socketHead
            guard case .counterbore(let diameter, let depth)? = HolePreset(size: entry, kind: .socketHeadClearance).socketHeadEntrance else {
                throw MCPFailure("The socket-head counterbore is unavailable for \(entry.label).")
            }
            return ["size": entry.rawValue, "label": entry.label, "series": entry.series.rawValue,
                    "nominalDiameterMM": entry.nominalDiameter, "pitchMM": entry.pitch,
                    "clearanceMM": HolePreset(size: entry, kind: .clearance).diameter, "tapDrillMM": HolePreset(size: entry, kind: .tapDrill).diameter,
                    "headDiameterMM": head.diameter, "headHeightMM": head.height, "socketHeadCounterboreDiameterMM": diameter,
                    "socketHeadCounterboreDepthMM": depth, "socketAcrossFlatsMM": head.socketAcrossFlats, "socketDepthMM": head.socketDepth]
        }
        return ["total": items.count, "items": items]
    }

    func fastener(_ args: Arguments, in part: PartEvaluation, componentID: CADID?) throws -> Feature {
        var saved: Feature?, previous: RigidTransform.FaceAlignment?
        let stock: PartEvaluation
        if let id: CADID = try args.optional("replace") {
            guard !args.has("componentID"), let prior = part.package.manifest.features.first(where: { $0.id == id }),
                  prior.enabled, case .socketHeadFastener(let blank) = prior.parameters, let prefix = part.historyPrefix(before: id) else {
                throw MCPFailure("Choose an enabled socket-head fastener and omit componentID during replacement.")
            }
            saved = prior; previous = blank.seatAlignment; stock = prefix
        } else { stock = part }
        var inputs = saved?.inputs ?? []
        if try args.optional("detach") ?? false {
            guard previous != nil, !args.has("seat") else { throw MCPFailure("Detach only a seated fastener and omit seat.") }
            inputs = []
        } else if args.has("seat") {
            let s = try args.sub("seat"), body = try activeBody(s.required("body"), in: stock, authored: true), mesh = body.scene.mesh
            let producer: CADID = try s.required("featureID"), key = try mesh.preferredEdgeReference(s.required("reference"))
            guard producer == body.version.featureId, mesh.circularEdges.contains(where: { mesh.edgeReferences[$0.key] == key }) else {
                throw MCPFailure("Choose a circular seat edge from the stock immediately before the fastener.")
            }
            inputs = [.edge(body.version, key)]
        }
        var alignment: RigidTransform.FaceAlignment?
        if !inputs.isEmpty {
            let flip: Bool = try args.optional("flip") ?? (previous?.normalRelation == .same)
            alignment = try .init(gap: args.optional("gap") ?? previous?.gap ?? 0,
                                  twist: args.optionalRadians("twistDegrees") ?? previous?.twist ?? 0,
                                  normalRelation: flip ? .same : .opposed, referenceKind: .circularEdge)
        } else if args.hasAny(["gap", "twistDegrees", "flip", "formulas"]) {
            throw MCPFailure("Set gap, twistDegrees, flip and offset formulas only on a seated fastener.")
        }
        let blank = try SocketHeadFastenerParameters(size: args.required("size"), length: args.required("length"), seatAlignment: alignment)
        var feature = try saved ?? Feature(.socketHeadFastener(blank), inputs: inputs,
                                           componentID: componentOwner(args, in: part, fallback: inputs.isEmpty ? componentID : stock.package.manifest.componentOwner(of: inputs[0])))
        if saved != nil { feature.parameters = .socketHeadFastener(blank); feature.inputs = inputs }
        feature.expressions = try dimensionExpressions(args, parameters: feature.parameters, fields: ["gap": .alignmentGap, "twist": .alignmentTwist])
        if let saved, alignment != nil, !args.has("formulas") {
            feature.expressions += saved.expressions.filter { ($0.field == .alignmentGap && !args.has("gap")) || ($0.field == .alignmentTwist && !args.has("twistDegrees")) }
        }
        if let formula: String = try args.optional("lengthFormula") { feature.expressions.insert(try .init(field: .amount, formula: sketchFormula(formula)), at: 0) }
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }
}

extension MacCadMCP {
    static var fastenerPlacementTool: Tool {
        tool("place_fasteners", "Measure a through hole and touching plates with equal coaxial bores. Use its authored entry rim selector from get_topology, or the small rim on a counterbore floor. Suggest a socket-head size and length in mm. Optional washer goes under the head. Nut adds two pitches of projection. Both default off. gripMM can add unmodeled stack thickness. matching includes up to 16 coplanar equal holes on the same body. Report only unless preview is true. Wait for plan_status and use apply_plan or cancel_plan. Preview checks interference. Nominal, smooth geometry only.",
             ["revision": integer, "seat": topologySelector, "size": choice(HolePreset.Size.self),
              "gripMM": number, "lengthMM": number, "washer": boolean, "nut": boolean, "matching": boolean, "preview": boolean],
             requiring: ["revision", "seat"])
    }

    func placeFasteners(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let part = doc.part, seat = try args.sub("seat")
        let body = try activeBody(seat.required("body"), in: part, authored: true)
        let feature: CADID = try seat.required("featureID")
        let key = try body.scene.mesh.preferredEdgeReference(seat.required("reference"))
        guard feature == body.version.featureId, let rim = FastenerPlacement.rims(of: body).first(where: { $0.key == key }) else {
            throw MCPFailure("Select a complete circular entry rim from the current authored topology.")
        }
        let stacks = try await FastenerPlacement.survey(rim, matching: args.optional("matching") ?? false,
                                                        part: part, geometry: doc.geometry)
        try Task.checkCancellation()
        try requireRevision(args, in: doc)
        let proposal = try FastenerPlacement(seats: stacks, size: args.optional("size"), grip: args.optional("gripMM"),
                                             length: args.optional("lengthMM"), washer: args.optional("washer") ?? false,
                                             nut: args.optional("nut") ?? false)
        let revision = part.package.manifest.revision
        var report = proposal.report
        report["revision"] = revision
        if try args.optional("preview") ?? false {
            try proposal.preview(in: doc, client: self, revision: revision)
            report.merge(planStatus(in: doc, compact: true)) { _, v in v }
        }
        return report
    }
}
