import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

@MainActor
enum PrinterLibrary {
    private static let key = "MacCad.PrintStudio.profiles.1"
    static var saved: [PrinterProfile] {
        guard let data = UserDefaults.standard.data(forKey:key),
              let values = try? JSONDecoder().decode([PrinterProfile].self,from:data) else { return [] }
        return values.filter { (try? $0.validate()) != nil }
    }
    static func save(_ profile:PrinterProfile, replace:Bool) throws {
        try profile.validate()
        var list = saved
        if let index = list.firstIndex(where:{$0.name == profile.name && $0.material == profile.material}) {
            guard replace else { throw SketchError.invalid("This printer and material already have settings. Confirm replacement first.") }
            list[index] = profile
        } else {
            guard list.count < 100 else { throw SketchError.invalid("Remove a saved profile before adding another.") }
            list.append(profile)
        }
        UserDefaults.standard.set(try JSONEncoder().encode(list),forKey:key)
    }
    static func remove(_ profile:PrinterProfile) throws {
        let list = saved.filter { $0 != profile }
        guard list.count < saved.count else { throw SketchError.invalid("The saved profile changed. Refresh the printer list.") }
        UserDefaults.standard.set(try JSONEncoder().encode(list),forKey:key)
    }
}

final class PrintReviewSnapshot {
    let id = UUID(), plan: PrintStudio, revision: UInt64, evaluationID: UUID
    let calibration: Bool
    init(_ plan:PrintStudio, revision:UInt64, evaluationID:UUID, calibration:Bool = false) {
        self.plan = plan; self.revision = revision; self.evaluationID = evaluationID; self.calibration = calibration
    }
    @MainActor func validate(_ doc:SceneDocument) throws {
        guard !doc.isExporting, !doc.editing, !doc.saving, doc.part.evaluationID == evaluationID,
              doc.displayPart.evaluationID == evaluationID, doc.part.package.manifest.revision == revision else {
            throw SketchError.invalid("The model changed or is busy. Prepare a fresh print plan.")
        }
        if !calibration {
            let current = Dictionary(uniqueKeysWithValues:doc.exportScope().bodies.map { ($0.id,$0.item.solid) })
            guard plan.parts.allSatisfy({current[$0.body.id] === $0.body.solid}) else {
                throw SketchError.invalid("Print geometry changed. Preview again.")
            }
        }
    }
}

extension MacCadMCP {
    static var printProfileSchema: Object {
        modelingObject(["name":string,"width":number,"depth":number,"height":number,
            "margin":number,"gap":number,"nozzle":number,"layer":number,"material":string,
            "density":number,"pricePerKg":number,"clearance":number,"holeAllowance":number,
            "sliding":number,"snap":number,"thread":number,"bridge":number,"overhang":number,
            "calibrated":boolean],requiring:[])
    }

    static var printStudioTool: Tool {
        let profile = printProfileSchema
        return tool("print_studio","List profiles. Plan visible or chosen bodies at a revision. Use preset name or saved printer and material, with optional profile overrides (mm, g/cm³, price/kg, degrees). assembled preserves relative positions for print-in-place. orientations maps selected body IDs to orientation overrides. Use top and focus (body ID) for render. loadAxis 0/1/2 screens X/Y/Z tension. Inspect the returned report and use reviewID to render or write one numbered plate (.3mf), or all plates (.zip). Acknowledge findings before writing. Calibration makes a gauge plan. Use printer_fingerprint for measured variation and print_reliability with the reviewID for fit simulation. Estimates need slicer and physical verification.",
            ["action":choice(["profiles","saveProfile","removeProfile","plan","calibration","render","write"]),
             "profile":profile,"preset":string,"savedPrinter":string,"savedMaterial":string,
             "revision":integer,"bodies":strings,"orientation":choice(PrintStudio.Orientation.self),
             "assembled":boolean,"stlQuality":choice(STLQuality.self),"loadAxis":integer,"allowPartial":boolean,
             "reviewID":string,"plate":integer,"path":string,"overwrite":boolean,"acknowledgeWarnings":boolean,
             "inspect":boolean,"top":boolean,"focus":string,
             "orientations":["type":"object","additionalProperties":choice(PrintStudio.Orientation.self)]],requiring:["action"])
    }

    func printer(_ args:Arguments) throws -> PrinterProfile {
        var p = PrinterProfile.presets[0]
        if let name:String = try args.optional("preset") {
            guard let preset = PrinterProfile.presets.first(where:{$0.name == name}) else { throw MCPFailure("List printer presets first.") }
            p = preset
        }
        if args.hasAny(["savedPrinter","savedMaterial"]) {
            let name:String = try args.required("savedPrinter"), material:String = try args.required("savedMaterial")
            guard !args.has("preset"),let match = PrinterLibrary.saved.first(where:{$0.name == name && $0.material == material}) else {
                throw MCPFailure("Choose one saved printer and material or a preset.")
            }
            p = match
        }
        if args.has("profile") {
            guard var fields = try json(p) as? Object else { throw MCPFailure("Cannot read the printer profile.") }
            let overrides = try args.sub("profile")
            try overrides.requireKeys(Set(fields.keys),"Unknown printer profile field.")
            fields.merge(overrides.values) { _,v in v }
            let custom:PrinterProfile = try Arguments(values:["printer":fields]).required("printer")
            if custom.material != p.material || custom.nozzle != p.nozzle || custom.name != p.name {
                fields["calibrated"] = try overrides.optional("calibrated") as Bool? ?? false
            }
            p = try Arguments(values:["printer":fields]).required("printer")
        }
        try p.validate()
        return p
    }

    func printStudio(_ args:Arguments, in doc:SceneDocument, images:inout [Data]) async throws -> Object {
        let action:String = try args.required("action")
        if action == "profiles" { return ["presets":try json(PrinterProfile.presets),"saved":try json(PrinterLibrary.saved)] }
        try requireRevision(args,in:doc)
        if action == "saveProfile" || action == "removeProfile" {
            let p = try printer(args)
            if action == "saveProfile" { try PrinterLibrary.save(p,replace:args.overwrite()) }
            else {
                guard args.has("savedPrinter"), !args.has("profile") else { throw MCPFailure("Name the saved printer and material to remove.") }
                try PrinterLibrary.remove(p)
            }
            return ["saved":try json(PrinterLibrary.saved)]
        }
        if action == "render" || action == "write" {
            let id:UUID = try args.required("reviewID")
            guard let review = printStudioReviews.object(forKey:doc),review.id == id else { throw MCPFailure("Use the current Print Studio reviewID.") }
            try review.validate(doc)
            let report = review.plan.report
            let plate:Int? = try args.optional("plate")
            if action == "render" {
                try args.requireKeys(["action","revision","document","plate","reviewID","inspect","top","focus"],"Render the reviewed plan without changing its settings.")
                let page = plate ?? (report.plateCount == 0 ? 0 : 1)
                guard report.placements.contains(where:{$0.plate == page}) else { throw MCPFailure("Choose a populated plate.") }
                let focus:CADID? = try args.optional("focus")
                if let focus, !report.placements.contains(where:{$0.plate == page && $0.body == focus}) { throw MCPFailure("Choose a body on this plate.") }
                images = [try PrintBedScene.png(review.plan,page:page,inspect:args.optional("inspect") ?? true,focus:focus,top:args.optional("top") ?? false)]
                return ["plate":page,"reviewID":id.uuidString]
            }
            try args.requireKeys(["action","revision","document","plate","reviewID","path","overwrite","acknowledgeWarnings"],"Write the reviewed plan without changing settings.")
            let acknowledged: Bool = try args.optional("acknowledgeWarnings") ?? false
            guard report.findings.isEmpty || acknowledged else {
                throw MCPFailure("Read the findings and set acknowledgeWarnings to true to continue.")
            }
            let url = try args.path(extensions:[plate == nil ? "zip" : "3mf"])
            try await doc.exportPrintStudio(review,to:url,plate:plate,replace:args.overwrite())
            return ["path":url.path,"plateCount":plate == nil ? report.plateCount : 1,"reviewID":id.uuidString]
        }
        guard action == "plan" || action == "calibration", !doc.isExporting,
              doc.displayPart.evaluationID == doc.part.evaluationID else { throw MCPFailure("Return to the committed model to plan a print.") }
        printStudioReviews.removeObject(forKey:doc)
        let evaluation = doc.part.evaluationID, revision = doc.part.package.manifest.revision
        let p = try printer(args), kit = action == "calibration"
        let plan:PrintStudio
        if kit {
            try args.requireKeys(["action","document","revision","profile","preset","savedPrinter","savedMaterial"],"Calibration uses the printer profile only.")
            plan = try await PrintCalibration.plan(p,geometry:doc.geometry)
        } else {
            let scope = doc.exportScope()
            try checkExportProblems(scope.problems,args)
            let ids:[CADID]? = try args.optional("bodies")
            let bodies = ids.map { scope.selectedBodies(Set($0)) } ?? scope.visibleBodies
            guard ids == nil || ids?.count == bodies.count else { throw MCPFailure("Choose distinct current bodies.") }
            let choices:[String:PrintStudio.Orientation] = try args.optional("orientations") ?? [:]
            var overrides = [CADID:PrintStudio.Orientation]()
            for body in bodies {
                overrides[body.id] = choices[body.id.description]
            }
            guard choices.count == overrides.count else { throw MCPFailure("Use current body IDs as the keys of orientations.") }
            plan = try await PrintStudio.plan(bodies.map(\.printingBody),printer:p,
                orientation:args.choice("orientation",as:PrintStudio.Orientation.self) ?? .automatic,
                assembled:args.optional("assembled") ?? false,quality:args.choice("stlQuality",as:STLQuality.self) ?? .standard,
                geometry:doc.geometry,loadAxis:args.optional("loadAxis"),overrides:overrides)
        }
        let snapshot = PrintReviewSnapshot(plan,revision:revision,evaluationID:evaluation,calibration:kit)
        try snapshot.validate(doc)
        printStudioReviews.setObject(snapshot,forKey:doc)
        return ["report":try json(plan.report),"revision":revision,"reviewID":snapshot.id.uuidString,
                "blocked":plan.report.blocked,"needsAcknowledgment":!plan.report.findings.isEmpty]
    }
}
