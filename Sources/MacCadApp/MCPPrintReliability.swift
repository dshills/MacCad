import Foundation
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static var fingerprintTool: Tool {
        let dimensional = uniformObject(["outsideMM","holeMM","footMM","xPercent","yPercent","zPercent"])
        let feedback = modelingObject(["kind":choice(PrinterFingerprint.Feedback.kinds),
            "nominalGapMM":number,"measuredGapMM":number,"passed":boolean,"context":string],
            requiring:["kind","nominalGapMM","measuredGapMM","passed"])
        let gauge = modelingObject(["measuredOutside":number,"measuredHole":number,"footMM":number,
            "measuredAxes":array(number,min:3,max:3),"nominalAxes":array(number,min:3,max:3),
            "nominalOutside":number,"nominalHole":number],requiring:["measuredOutside","measuredHole","footMM","measuredAxes"])
        return tool("printer_fingerprint","""
            Read, append or clear a local printer fingerprint. Use an exact printer profile and concrete orientation.
            For append, provide gauge caliper spans in mm (default plate #387 pin 10, bore 10.3, axes [40,40,20]),
            readings, csv or feedback. Readings and CSV use outsideMM,holeMM,footMM,xPercent,yPercent,zPercent.
            Whole-width residuals after removing scale, foot spread per side, negative percent means shrink.
            Feedback uses a per-side gap and optional context identifying this interface. Clear requires confirm:true.
            """, ["action":choice(["read","append","clear"]),"revision":integer,
                   "profile":printProfileSchema,"preset":string,"savedPrinter":string,"savedMaterial":string,
                   "orientation":choice(PrintReliability.directions.map(\.rawValue)),
                   "csv":string,"readings":array(dimensional,min:1,max:10000),"gauge":gauge,
                   "feedback":array(feedback,min:1,max:1000),"confirm":boolean],
            requiring:["action","revision","orientation"])
    }

    func fingerprint(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args,in:doc)
        let action: String = try args.required("action")
        let base: Set<String> = ["action","revision","document","profile","preset","savedPrinter","savedMaterial","orientation"]
        let p = try printer(args)
        let direction: PrintStudio.Orientation = try args.required("orientation")
        var store = try PrinterFingerprint.load(profile:p,orientation:direction)
        switch action {
        case "read": try args.requireKeys(base,"Read takes only the printer and orientation.")
        case "clear":
            try args.requireKeys(base.union(["confirm"]),"Clear takes only the setup and confirmation.")
            guard try args.required("confirm") as Bool else { throw MCPFailure("Confirm clearing this printer setup.") }
            try store.clear()
        case "append":
            try args.requireKeys(base.union(["readings","csv","gauge","feedback"]),"Append only measurements and feedback.")
            guard ["readings","csv","gauge"].filter({ args.has($0) }).count <= 1 else {
                throw MCPFailure("Use only one source of coupon readings per call.")
            }
            var readings: [PrinterFingerprint.Reading] = try args.optional("readings") ?? []
            if let csv: String = try args.optional("csv") { readings = try PrinterFingerprint.readings(csv:csv) }
            if args.has("gauge") {
                let g = try args.sub("gauge")
                readings = [try PrinterFingerprint.calibrated(nominalOutside:g.optional("nominalOutside") ?? 10,
                    measuredOutside:g.required("measuredOutside"),nominalHole:g.optional("nominalHole") ?? 10.3,
                    measuredHole:g.required("measuredHole"),footMM:g.required("footMM"),
                    nominalAxes:g.optional("nominalAxes") ?? [40,40,20],measuredAxes:g.required("measuredAxes"))]
            }
            try store.append(readings:readings,feedback:args.optional("feedback") ?? [])
        default: throw MCPFailure("Choose read, append or clear.")
        }
        return ["revision":doc.part.package.manifest.revision,"profile":try json(p),"orientation":direction.rawValue,
                "summary":try json(store.summary),"csvHeader":PrinterFingerprint.csvHeader]
    }

    static var printReliabilityTool: Tool {
        tool("print_reliability","""
            Compare six directions on the current print_studio plan. Choose two bodies (opening then pin) to
            measure minimum separation, or specify nominalGapMM per side with one or two solids. spanMM is the
            pin width, axis is the model measurement direction 0/1/2. firstLayerSides is 0, 1 or 2 affected edges.
            minimumMM and maximumMM bound acceptable actual gaps. limitMM bounds compensation, targetPercent
            is the desired fit rate. Optional Script Studio parameter and control (gap, bore, pin) return proposed
            previewValues without running Python. Match feedback by kind, nominal gap and context. Five paired
            observations needed per direction, or demonstration:true for synthetic practice only. image shows
            the chosen orientation and replay unit. Review the suggested placement in a fresh plan before export.
            """, ["revision":integer,"reviewID":string,"bodies":array(string,min:1,max:2,unique:true),
                "kind":choice(PrintReliability.Kind.self),"nominalGapMM":range(0...10),"spanMM":range(0.01...10000),
                "axis":intRange(0...2),"firstLayerSides":intRange(0...2),"minimumMM":range(0...10),
                "maximumMM":range(0...10),"targetPercent":range(1...100),"limitMM":range(0...2),"context":string,
                "samples":intRange(1000...100000),"seed":intRange(0...2147483647),"replay":intRange(1...100000),
                "parameter":string,"control":choice(PrintReliability.Control.self),
                "orientation":choice(PrintReliability.directions.map(\.rawValue)),"image":boolean,"demonstration":boolean],
              requiring:["revision","reviewID","bodies"],readOnly:true)
    }

    func printReliability(_ args: Arguments, in doc: SceneDocument, images: inout [Data]) async throws -> Object {
        try requireRevision(args,in:doc)
        let id: UUID = try args.required("reviewID")
        guard let review = printStudioReviews.object(forKey:doc),review.id == id else { throw MCPFailure("Plan the print first.") }
        var q = PrintReliability.Request()
        q.bodies = try args.required("bodies")
        q.kind = try args.optional("kind") ?? .rotating
        q.nominalGapMM = try args.optional("nominalGapMM")
        q.context = try args.optional("context") ?? ""
        try args.update(&q,("spanMM",\.spanMM),("minimumMM",\.minimumMM),("maximumMM",\.maximumMM),
                        ("targetPercent",\.targetPercent),("limitMM",\.limitMM))
        q.axis = try args.optional("axis") ?? 0
        q.firstLayerSides = try args.optional("firstLayerSides") ?? 0
        q.samples = try args.optional("samples") ?? 10000
        q.seed = try args.optional("seed") ?? 29
        q.replay = try args.optional("replay")
        q.parameter = try args.optional("parameter")
        q.control = try args.optional("control") ?? .gap
        let report = try await PrintReliability.run(q,review:review,document:doc,
                                                     demonstration:args.optional("demonstration") ?? false)
        try requireRevision(args,in:doc)
        guard printStudioReviews.object(forKey:doc)?.id == id else { throw MCPFailure("The print review changed.") }
        let direction: PrintStudio.Orientation? = try args.optional("orientation")
        guard let selected = report.candidates.first(where:{ direction == nil || $0.orientation == direction }) else {
            throw MCPFailure("Select a concrete print direction.")
        }
        var result: Object = ["report":try json(report),"revision":doc.part.package.manifest.revision,
                             "orientation":selected.orientation.rawValue,"reviewID":id.uuidString]
        if let values = selected.correction?.scriptValues {
            result["previewValues"] = values.keys.sorted().map { ["name":$0,"value":values[$0]!] as Object }
        }
        if try args.optional("image") ?? false {
            images.append(try ReliabilityCard(report:report,candidate:selected).png())
        }
        return result
    }
}
