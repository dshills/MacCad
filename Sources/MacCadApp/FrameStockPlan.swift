import MacCadCore
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One raw bar length per run. Dimensions are packed in integer microns,
/// rounding each finished blank up so saw stations never drift backward.
struct FrameStockPlan: Encodable {
    struct Settings: Encodable {
        let stockMM, kerfMM, trimMM, reuseMM: Double
        let copies: Int
    }

    struct Section: Encodable, Hashable {
        let profile: FrameMember.Profile
        let width, height: Double
        let wall, flange: Double?
        let appearance: BodyAppearancePreset
        let densityKgM3: Double?

        init(_ member: FrameMember, _ body: BodyRecord?) {
            profile = member.profile
            width = member.width
            height = member.height ?? width
            wall = profile.openSection || (member.wall ?? 0) > 0 ? member.wall : nil
            flange = profile.openSection ? member.flangeThickness ?? wall : nil
            appearance = body?.appearance ?? .default
            densityKgM3 = body?.densityKgM3
        }

        var label: String {
            func n(_ v: Double) -> String { String(format:"%.9g", locale:Locale(identifier:"en_US_POSIX"), v) }
            var s = profile.title + " " + n(width)
            if profile != .circle { s += " × " + n(height) }
            if let wall { s += (profile.openSection ? "   web " : "   wall ") + n(wall) }
            if let flange { s += "   flange " + n(flange) }
            s += "    /    " + appearance.displayName
            if case .custom(let f) = appearance { s += " " + f.hex }
            if let densityKgM3 { s += "   " + n(densityKgM3) + " kg/m³" }
            return s
        }
    }

    struct Placement: Encodable {
        let name: String
        let featureID: CADID
        let copy: Int
        let startMM, stopMM, blankMM: Double
    }
    struct Bar: Encodable {
        let number, group: Int
        let cuts: [Placement]
        let offcutMM: Double
        let reusable: Bool
    }

    let revision: UInt64
    let settings: Settings
    let sections: [Section]
    let bars: [Bar]
    let lowerBound: Int
    let minimumProven: Bool
    let blankMM, reusableMM, wasteMM: Double

    init(_ pieces: [FramePiece], bodies: [BodyRecord], revision: UInt64, settings s: Settings) throws {
        guard !pieces.isEmpty, (1...100).contains(s.copies), pieces.count * s.copies <= 2048 else {
            throw MCPFailure("Choose 1–100 sets with 1–2,048 saved frame blanks in total.")
        }
        func microns(_ x: Double) throws -> Int {
            guard (0...1_000_000).contains(x), abs(x*1000 - (x*1000).rounded()) < 1e-6 else {
                throw MCPFailure("Use 0–1,000,000 mm with at most three decimal places.")
            }
            return Int((x*1000).rounded())
        }
        let stock = try microns(s.stockMM), trim = try microns(s.trimMM)
        let kerf = try microns(s.kerfMM), reuse = try microns(s.reuseMM)
        let capacity = stock - 2*trim
        guard capacity > kerf else { throw MCPFailure("Allow space for both trims, a blank and the saw kerf.") }
        let records = Dictionary(bodies.map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
        var batches: [Section:[FramePiece]] = [:], sections: [Section] = []
        for p in pieces {
            let key = Section(p.member, records[p.bodyID])
            if batches[key] == nil { sections.append(key) }
            batches[key,default:[]].append(p)
        }

        var bars: [Bar] = [], lower = 0, budget = 100_000, total = 0, recovery = 0
        func mm(_ v: Int) -> Double { Double(v)/1000 }
        for (i, key) in sections.enumerated() {
            var blanks: [(piece:FramePiece, copy:Int, length:Int)] = []
            for piece in batches[key] ?? [] {
                guard piece.cut.blankMM > 0, piece.cut.blankMM <= mm(capacity) + 1e-9 else {
                    throw MCPFailure("“\(piece.name)” needs a longer bar after end trim.")
                }
                let length = max(1, Int(ceil(piece.cut.blankMM * 1000 - 1e-7)))
                guard length + kerf <= capacity else {
                    throw MCPFailure("“\(piece.name)” needs at least \(mm(length + kerf + 2*trim)) mm including trim and kerf.")
                }
                for copy in 1...s.copies { blanks.append((piece,copy,length)) }
            }
            blanks.sort { $0.length > $1.length }
            let result = Self.pack(blanks.map { $0.length + kerf }, capacity:capacity, budget:&budget)
            lower += result.bound
            for bin in result.bins {
                var cursor = trim
                let cuts = bin.map { index -> Placement in
                    let b = blanks[index]
                    let start = cursor
                    cursor += b.length + kerf
                    total += b.length
                    return Placement(name:b.piece.name, featureID:b.piece.id, copy:b.copy, startMM:mm(start),
                                     stopMM:mm(start + b.length), blankMM:mm(b.length))
                }
                let tail = stock - trim - cursor, keep = tail > 0 && tail >= reuse
                if keep { recovery += tail }
                bars.append(Bar(number:bars.count+1, group:i+1, cuts:cuts, offcutMM:mm(tail), reusable:keep))
            }
        }
        self.settings = s; self.revision = revision; self.sections = sections; self.bars = bars
        lowerBound = lower; minimumProven = lower == bars.count
        blankMM = mm(total); reusableMM = mm(recovery); wasteMM = mm(bars.count*stock - total - recovery)
    }

    // Best fit decreasing supplies an incumbent. A bounded search then tests
    // successively larger bar counts, deduplicating equivalent residual spaces.
    static func pack(_ lengths: [Int], capacity: Int, budget: inout Int) -> (bins:[[Int]], bound:Int) {
        var bins: [[Int]] = [], space: [Int] = [], lower = 0
        for (i, length) in lengths.enumerated() {
            var best = space.count
            for j in space.indices where space[j] >= length {
                if best == space.count || space[j] < space[best] { best = j }
            }
            if best == space.count { bins.append([]); space.append(capacity) }
            bins[best].append(i); space[best] -= length
            // No more than floor(capacity / length) of the first i+1 items fit together.
            lower = max(lower, i / (capacity / length) + 1)
        }
        lower = max(lower, (lengths.reduce(0,+) + capacity - 1)/capacity)
        guard lengths.count <= 36 else { return (bins, lower) }
        while lower < bins.count && budget > 0 {
            var room = Array(repeating:capacity, count:lower), trial = Array(repeating:[Int](),count:lower)
            func place(_ i: Int) -> Bool {
                if i == lengths.count { return true }
                guard budget > 0 else { return false }
                budget -= 1
                var seen = Set<Int>()
                for j in room.indices where room[j] >= lengths[i] && seen.insert(room[j]).inserted {
                    room[j] -= lengths[i]; trial[j].append(i)
                    if place(i+1) { return true }
                    room[j] += lengths[i]; trial[j].removeLast()
                    if budget == 0 { return false }
                }
                return false
            }
            if place(0) { return (trial,lower) }
            if budget > 0 { lower += 1 }
        }
        return (bins,lower)
    }
}

extension FrameStockPlan {
    var status: String { minimumProven ? "Minimum bar count" : "Best found   /   Lower bound \(lowerBound)" }

    var csv: Data {
        var rows = ["Revision,Bar,Group,Section,Stock mm,Trim each end mm,Kerf mm,Offcut mm,Keep,Cut,Set,Member,Feature ID,Start mm,Stop mm,Blank mm"]
        func quoted(_ s: String) -> String {
            let v = s.trimmingCharacters(in:.whitespacesAndNewlines)
            let prefix = v.first.map { "=+-@".contains($0) } == true ? "'" : ""
            return "\"" + prefix + v.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        for bar in bars {
            let fields = [String(revision),String(bar.number),String(bar.group),quoted(sections[bar.group-1].label),
                          String(settings.stockMM),String(settings.trimMM),String(settings.kerfMM),
                          String(bar.offcutMM),bar.reusable ? "yes" : "no"]
            for (i, cut) in bar.cuts.enumerated() {
                let row = [String(i+1),String(cut.copy),quoted(cut.name),cut.featureID.description,
                           String(cut.startMM),String(cut.stopMM),String(cut.blankMM)]
                rows.append((fields + row).joined(separator:","))
            }
        }
        return Data((rows.joined(separator:"\r\n") + "\r\n").utf8)
    }

    func pdf() throws -> Data {
        typealias P = DrawingPDFPainter
        let s = settings
        let teal = CGColor(red:0.0, green:0.44, blue:0.44, alpha:1)
        let amber = CGColor(red:0.96, green:0.77, blue:0.41, alpha:1)
        let pale = CGColor(red:0.94, green:0.96, blue:0.98, alpha:1)
        func n(_ v: Double) -> String { String(format:"%.3f", locale:Locale(identifier:"en_US_POSIX"), v) }
        var pages: [[(Bar, Range<Int>)]] = [[]], room = 409
        for bar in bars {
            for start in stride(from:0, to:bar.cuts.count, by:19) {
                let range = start..<min(start+19,bar.cuts.count)
                let h = 79 + range.count * 17
                if h > room { pages.append([]); room = 409 }
                pages[pages.count-1].append((bar,range))
                room -= h
            }
        }
        return try P.makePDF(size:CGSize(width:842,height:595),title:"Frame stock plan",
                             errorMessage:"Cannot create the frame stock plan.") { c, _ in
            func text(_ v: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double = 10,
                      _ color: CGColor = P.ink, _ bold: Bool = false) {
                P.drawText(v,x:x,y:y,in:c,size:size,bold:bold,color:color,maxWidth:width)
            }
            func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: CGColor) {
                c.setFillColor(color)
                c.fill(CGRect(x:x,y:y,width:w,height:h))
            }
            for (page,blocks) in pages.enumerated() {
                try P.page(c) {
                    text("MACCAD     /     FRAME STOCK     /     MILLIMETERS",26,562,400,10,P.accent,true)
                    text("REVISION  \(revision)     /     SHEET  \(page+1) OF \(pages.count)",625,562,190,9,P.secondary,true)
                    text("\(bars.count) bars   ×   \(n(s.stockMM))",26,526,295,22,P.ink,true)
                    text(status,26,507,298,10,P.secondary)
                    let totals = [("BLANKS",blankMM),("RECOVER",reusableMM),("WASTE",wasteMM)]
                    for (i,v) in totals.enumerated() {
                        let x = 355 + 155 * Double(i)
                        text(v.0,x,542,145,9,P.secondary,true)
                        text(n(v.1),x,516,146,17,i == 1 ? teal : P.ink,true)
                    }
                    rect(26,463,790,27,P.ink)
                    text("\(s.copies) × frame    /    End trim   \(n(s.trimMM)) each    /    Kerf   \(n(s.kerfMM)) after each blank    /    Keep tails ≥ \(n(s.reuseMM))",
                         36,473,766,11,P.white,true)
                    var y = 440.0
                    for (bar,range) in blocks {
                        text("BAR \(bar.number)    /    GROUP \(bar.group)",26,y,133,10,P.accent,true)
                        text(sections[bar.group-1].label,163,y,475,11,P.ink,true)
                        text((bar.reusable ? "KEEP   " : "SCRAP   ") + n(bar.offcutMM),660,y,155,10,bar.reusable ? teal : P.secondary,true)
                        let k = 790/s.stockMM
                        rect(26,y-29,790,21,P.rule)
                        if bar.reusable { rect(816-(s.trimMM+bar.offcutMM)*k,y-29,bar.offcutMM*k,21,amber) }
                        for (j,b) in bar.cuts.enumerated() {
                            let x = 26 + k*b.startMM, w = k*b.blankMM
                            rect(x,y-29,w,21,j.isMultiple(of:2) ? P.accent : teal)
                            if w > 32 { text("#\(j+1)",x+6,y-22,w-10,9,P.white,true) }
                        }
                        let cols = [34.0,87,312,431,532,630,729]
                        for (j,title) in ["CUT","MEMBER","FEATURE","SET","START","STOP","BLANK"].enumerated() {
                            text(title,cols[j],y-44,85,8,P.secondary,true)
                        }
                        y -= 61
                        for j in range {
                            let b = bar.cuts[j]
                            if j.isMultiple(of:2) { rect(26,y-4,790,16,pale) }
                            text("#\(j+1)",34,y,50,10,P.accent,true)
                            text(b.name,87,y,215)
                            text(String(b.featureID.description.prefix(8)),312,y,110,9,P.secondary)
                            text(String(b.copy),431,y,80)
                            text(n(b.startMM),532,y,95)
                            text(n(b.stopMM),630,y,95)
                            text(n(b.blankMM),729,y,85,10,P.ink,true)
                            y -= 17
                        }
                        y -= 18
                    }
                    text("Measure START and STOP from the same raw end. Cut on the waste side of STOP. Blanks include joint extensions and round up to 0.001 mm.",
                         26,31,790,9,P.secondary)
                    text("Amber marks reusable stock. Confirm material grade, finish, clamping and trim allowances before cutting. Shape joints separately.",
                         26,17,790,9,P.secondary)
                }
            }
        }.0
    }
}

extension MacCadMCP {
    static let frameStockTool = tool("frame_stock", """
        Plan square blanks for enabled frame members, optionally limited to one skeleton source.
        Supply stockMM for each new bar. Defaults: kerfMM 2 after each blank, trimMM 5 at each end,
        reuseMM 100 for reusable tails, copies 1 (up to 100 sets, 2048 blanks). Finish and density
        separate groups. Verify material grade. Start/stop share the raw end datum. Optional absolute
        PDF or CSV path. Returns plan, lower bound and whether the bar count is proven minimal.
        """,["revision":integer,"source":string,"stockMM":number,"kerfMM":number,"trimMM":number,
             "reuseMM":number,"copies":integer,"path":string,"overwrite":boolean],requiring:["revision","stockMM"])

    func frameStock(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args,in:doc)
        guard !doc.editing else { throw MCPFailure("Finish editing before planning stock.") }
        let settings = try FrameStockPlan.Settings(stockMM:args.required("stockMM"),kerfMM:args.optional("kerfMM") ?? 2,
                          trimMM:args.optional("trimMM") ?? 5,reuseMM:args.optional("reuseMM") ?? 100,
                          copies:args.optional("copies") ?? 1)
        let rows = try FramePiece.list(doc.part,source:args.optional("source"))
        let manifest = doc.part.package.manifest
        let plan = try FrameStockPlan(rows,bodies:manifest.bodies,revision:manifest.revision,settings:settings)
        var result: Object = try ["revision":plan.revision,"barCount":plan.bars.count,"plan":json(plan)]
        if args.has("path") {
            let url = try args.path(extensions:["csv","pdf"])
            try await writeExport(to:url,overwrite:args.overwrite(),in:window) {
                url.pathExtension.lowercased() == "csv" ? plan.csv : try plan.pdf()
            }
            result["path"] = url.path
        } else if args.has("overwrite") { throw MCPFailure("Choose an export path before setting overwrite.") }
        return result
    }
}

struct FrameStockPanel: View {
    let pieces: [FramePiece]
    let bodies: [BodyRecord]
    let revision: UInt64
    @Environment(\.dismiss) private var dismiss
    @State private var stock = "3000"
    @State private var kerf = "2"
    @State private var trim = "5"
    @State private var reuse = "100"
    @State private var copies = "1"
    @State private var preview: PDFDocument?
    @State private var data: Data?
    @State private var plan: FrameStockPlan?
    @State private var error: String?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Frame Stock").font(.title2.bold())
                Spacer()
                Text("\(pieces.count) saved members   •   Millimeters").foregroundStyle(.secondary)
            }
            HStack {
                field("Bar length",$stock)
                field("Kerf per blank",$kerf)
                field("Trim per end",$trim)
                field("Keep tails ≥",$reuse)
                field("Sets",$copies)
            }
            if let preview {
                ShopDrawingPreview(document:preview).frame(maxHeight:.infinity)
            } else { Spacer() }
            if let error { Text(error).foregroundStyle(.orange).lineLimit(2) }
            HStack {
                Button("PDF…") { save(.pdf) }.disabled(data == nil)
                Button("CSV…") { save(.commaSeparatedText) }.disabled(plan == nil)
                Spacer()
                if let plan { Text("\(plan.bars.count) bars   •   \(plan.status)").font(.callout.bold()) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(18).frame(width:775,height:598)
        .onChange(of:[stock,kerf,trim,reuse,copies],initial:true) { update() }
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment:.leading) {
            Text(title).font(.caption)
            TextField(title,text:value).labelsHidden().monospacedDigit()
        }
    }

    private func update() {
        data = nil; preview = nil; plan = nil; error = nil
        func mm(_ v: String) -> Double {
            Double(v.replacingOccurrences(of:Locale.current.decimalSeparator ?? ".",with:".")) ?? .nan
        }
        do {
            let s = FrameStockPlan.Settings(stockMM:mm(stock),kerfMM:mm(kerf),trimMM:mm(trim),
                                             reuseMM:mm(reuse),copies:Int(copies) ?? 0)
            let result = try FrameStockPlan(pieces,bodies:bodies,revision:revision,settings:s)
            let bytes = try result.pdf()
            guard let pdf = PDFDocument(data:bytes) else { throw MCPFailure("Cannot open the stock plan.") }
            plan = result; preview = pdf; data = bytes
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ type: UTType) {
        guard let bytes = type == .pdf ? data : plan?.csv,
              let url = MacCadSavePanel.choose(name:"Frame Stock." + (type == .pdf ? "pdf" : "csv"),types:[type],
                                               title:"Export Frame Stock",allowsOther:false) else { return }
        do { try bytes.write(to:url,options:.atomic) } catch { self.error = error.localizedDescription }
    }
}
