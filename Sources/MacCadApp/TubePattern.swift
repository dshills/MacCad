import MacCadCore
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Outside layout of a round member before any later machining.
struct TubePattern {
    typealias Paper = ShopDrawingSettings.PaperSize
    struct Sample {
        let wrap, start, end: Double
    }
    let piece: FramePiece
    let circumference: Double
    let samples: [Sample]
    var blank: Double { piece.cut.blankMM }

    init(_ piece: FramePiece) throws {
        let member = piece.member, cut = piece.cut
        guard member.profile == .circle else { throw ShopDrawingError.message("Select a round frame member.") }
        let axis = simd_normalize(cut.end.centerMM - cut.start.centerMM)
        let x = cut.widthAxis, y = simd_cross(axis,x)
        let radius = member.width / 2
        let wrap = Double.pi * member.width
        func reach(_ end: FrameMember.End, _ inward: SIMD3<Double>, _ stock: Double?, _ offset: SIMD3<Double>) -> Double {
            var delta = simd_dot(offset, end.inwardNormal)
            if let rail = end.saddleAxis, let stock {
                let r = stock / 2
                let side = simd_dot(offset, simd_normalize(simd_cross(inward, rail)))
                delta += side * side / (r + sqrt(max(0, r*r - side*side)))
            }
            return delta / simd_dot(inward, end.inwardNormal)
        }
        func sample(_ fraction: Double) -> Sample {
            // With the ink facing out and station order left to right, the
            // printed vertical axis runs clockwise as viewed from the end.
            let a = fraction == 1 ? 0 : fraction * 2 * Double.pi
            let q = radius * (cos(a) * x - sin(a) * y)
            return Sample(wrap: fraction * wrap,
                          start: cut.start.extensionMM - reach(cut.start, axis, member.startStock, q),
                          end: cut.blankMM - cut.end.extensionMM + reach(cut.end, -axis, member.endStock, q))
        }
        // Start on each half-degree and refine where the saddle turns sharply.
        var stations = [sample(0)]
        func segment(_ a: Double, _ b: Double, _ p: Sample, _ q: Sample, _ depth: Int) throws {
            let mid = (a+b)/2, m = sample(mid)
            let error = max(abs(m.start - (p.start+q.start)/2), abs(m.end - (p.end+q.end)/2))
            guard depth < 18, stations.count < 32000 else {
                throw ShopDrawingError.message("The end curve is too steep for a wrap. Check the stock and joint angles.")
            }
            if error > 0.002 {
                try segment(a, mid, p, m, depth+1)
                try segment(mid, b, m, q, depth+1)
            } else { stations.append(q) }
        }
        for i in 1...720 {
            let t = Double(i)/720
            try segment(Double(i-1)/720, t, stations[stations.count-1], sample(t), 0)
        }
        self.piece = piece
        circumference = wrap
        samples = stations
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.6f", abs(value) < 0.5e-6 ? 0 : value)
    }

    var csv: Data {
        var text = "Clockwise_deg,Wrap_mm,Start_from_left_mm,End_from_left_mm\r\n"
        for p in samples {
            text += [360*p.wrap/circumference, p.wrap, p.start, p.end].map(Self.decimal).joined(separator: ",") + "\r\n"
        }
        return Data(text.utf8)
    }

    var svg: Data {
        let w = Self.decimal(blank), h = Self.decimal(circumference)
        let outline = samples.map { Self.decimal($0.start) + "," + Self.decimal(circumference-$0.wrap) }
            + samples.reversed().map { Self.decimal($0.end) + "," + Self.decimal(circumference-$0.wrap) }
        return Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="\(w)mm" height="\(h)mm" viewBox="0 0 \(w) \(h)">
          <title>Tube wrap · \(piece.member.from) to \(piece.member.to) · print outside</title>
          <polygon fill="none" stroke="#000" stroke-width="0.12" points="\(outline.joined(separator: " "))"/>
        </svg>
        """.utf8)
    }

    struct Layout {
        let size: CGSize
        let region: CGRect
        let columns, rows: Int
        let step: CGSize
        var count: Int { columns * rows }

        init(_ pattern: TubePattern, paper: Paper) throws {
            let size: CGSize = switch paper {
            case .a3: CGSize(width:420, height:297)
            case .a4: CGSize(width:297, height:210)
            case .letter: CGSize(width:279.4, height:215.9)
            case .tabloid: CGSize(width:431.8, height:279.4)
            }
            self.size = size
            region = CGRect(x:13, y:31, width:size.width-26, height:size.height-62)
            step = CGSize(width:region.width-12, height:region.height-12)
            columns = max(1,Int(ceil((pattern.blank+4-12)/step.width)))
            rows = max(1,Int(ceil((pattern.circumference+4-12)/step.height)))
            guard count <= 64 else { throw ShopDrawingError.message("More than 64 sheets. Choose larger paper or export SVG.") }
        }
    }

    func pdf(on paper: Paper) throws -> Data {
        typealias P = DrawingPDFPainter
        let layout = try Layout(self, paper: paper)
        let size = CGSize(width: layout.size.width * P.mm, height: layout.size.height * P.mm)
        let m = piece.member
        let axis = piece.cut.widthAxis
        func dim(_ d: Double) -> String { String(format:"%.3f", abs(d) < 0.0005 ? 0 : d) }
        func joint(_ miter: Int?, _ butt: Int?, _ saddle: Int?, _ stock: Double?) -> String {
            if let saddle, let stock { return "Saddle  Ø\(dim(stock))  to \(saddle)" }
            if let butt { return "Butt to \(butt)" }
            if let miter { return "Miter to \(miter)" }
            return "Square"
        }
        let first = joint(m.startMiter,m.startButt,m.startSaddle,m.startStock)
        let last = joint(m.endMiter,m.endButt,m.endSaddle,m.endStock)
        let origin = CGPoint(x:(layout.region.width + Double(layout.columns-1)*layout.step.width - blank)/2,
                             y:(layout.region.height + Double(layout.rows-1)*layout.step.height - circumference)/2)
        let path = CGMutablePath()
        path.addLines(between:samples.map { CGPoint(x:$0.start, y:$0.wrap) })
        for p in samples.reversed() { path.addLine(to:CGPoint(x:p.end,y:p.wrap)) }
        path.closeSubpath()
        return try P.makePDF(size:size, title:"Tube wrap · " + piece.name, errorMessage:"Cannot draw the tube wrap.") { c, _ in
            for page in 0..<layout.count {
                try P.page(c) {
                    let column = page % layout.columns, row = page / layout.columns
                    let w = layout.size.width, h = layout.size.height
                    func label(_ s: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double = 9, bold: Bool = false) {
                        P.drawText(s,x:x*P.mm,y:y*P.mm,in:c,size:size,bold:bold,color:bold ? P.accent : P.ink,maxWidth:width*P.mm)
                    }
                    label("TUBE WRAP    /    1:1    /    \(paper.rawValue)    /    mm",13,h-13,105,10,bold:true)
                    label(piece.name,13,h-21,110,15,bold:true)
                    label("Ø \(dim(m.width))    •    Blank  \(dim(blank))    •    Wrap  \(dim(circumference))",128,h-13,w-141)
                    label("Start  \(m.from)    \(first)      →      End  \(m.to)    \(last)",128,h-21,w-141)
                    label("COLUMN \(column+1) / \(layout.columns)     ROW \(row+1) / \(layout.rows)    FROM LOWER LEFT",13,23,103,9,bold:true)
                    label("Seam direction  [ \(dim(axis.x)), \(dim(axis.y)), \(dim(axis.z)) ]    •    Ink outside",118,23,w-131)
                    label("Print at 100% and check the bar. Align matching crosses. Trace the outside profile.",13,16,w-93)
                    label("Allow for the kerf and wall bevel. This template covers the original member before later machining.",13,11,w-93)
                    label("50 mm",w-46,18,30,9,bold:true)
                    c.saveGState()
                    defer { c.restoreGState() }
                    c.scaleBy(x:P.mm,y:P.mm)
                    func line(_ a: Double,_ b: Double,_ d: Double,_ e: Double) {
                        c.move(to:CGPoint(x:a,y:b)); c.addLine(to:CGPoint(x:d,y:e)); c.strokePath()
                    }
                    c.setStrokeColor(P.ink); c.setLineWidth(0.2)
                    line(w-65,14,w-15,14)
                    for tick in 0...10 {
                        let x = w-65+Double(tick)*5
                        line(x,14,x,tick % 5 == 0 ? 11 : 12.3)
                    }
                    c.clip(to:layout.region)
                    let u = layout.region.minX - Double(column)*layout.step.width
                    let v = layout.region.minY - Double(row)*layout.step.height
                    c.saveGState()
                    c.translateBy(x:u+origin.x,y:v+origin.y)
                    c.setStrokeColor(P.rule); c.setLineWidth(0.14)
                    c.stroke(CGRect(x:0,y:0,width:blank,height:circumference))
                    c.setLineDash(phase:0,lengths:[2,1.5])
                    for i in 1...3 {
                        let y = Double(i)*circumference/4
                        line(0,y,blank,y)
                    }
                    c.setLineDash(phase:0,lengths:[])
                    c.setStrokeColor(P.black); c.setLineWidth(0.23)
                    c.addPath(path); c.strokePath()
                    c.restoreGState()
                    // Keep identification and handedness on the strip after it is cut out.
                    let left = u + origin.x + 2 * piece.cut.start.extensionMM + 5
                    let right = u + origin.x + blank - 2 * piece.cut.end.extensionMM - 5
                    if right - left >= 72, circumference >= 32 {
                        let base = v + origin.y
                        func mark(_ text: String, _ x: Double, _ y: Double, _ width: Double, bold: Bool) {
                            guard layout.region.contains(CGRect(x:x,y:y-1,width:width,height:5)) else { return }
                            c.saveGState()
                            c.scaleBy(x:1/P.mm,y:1/P.mm)
                            label(text, x, y, width, 8, bold:bold)
                            c.restoreGState()
                        }
                        let mid = (left + right)/2
                        mark("START    \(m.from)",left,base+circumference*0.375-1,20,bold:true)
                        mark("END    \(m.to)",right-18,base+circumference*0.375-1,18,bold:true)
                        mark("SEAM     /     INK OUTSIDE",mid-17,base+2,34,bold:false)
                        mark("SEAM     /     INK OUTSIDE",mid-17,base+circumference-4,34,bold:false)
                        let width = min(75,right-left-4)
                        mark(piece.name + "    /    Ø " + dim(m.width) + " mm",mid-width/2,base+circumference*0.625-1,width,bold:true)
                        c.setStrokeColor(P.accent); c.setLineWidth(0.25)
                        let tip = mid+8, level = base+circumference*0.375
                        line(mid-8,level,tip,level)
                        line(tip-2,level+1.1,tip,level)
                        line(tip-2,level-1.1,tip,level)
                    }
                    c.setStrokeColor(P.accent); c.setLineWidth(0.14)
                    for i in column...column+1 {
                        for j in row...row+1 {
                            let a = u + Double(i)*layout.step.width + 6
                            let b = v + Double(j)*layout.step.height + 6
                            if (i > 0 && i < layout.columns) || (j > 0 && j < layout.rows) {
                                c.strokeEllipse(in:CGRect(x:a-1.8,y:b-1.8,width:3.6,height:3.6))
                                line(a-3,b,a+3,b); line(a,b-3,a,b+3)
                            }
                        }
                    }
                }
            }
        }.0
    }
}

extension MacCadMCP {
    static let tubePatternTool = tool("export_tube_pattern", """
        Unwrap one round frame member before later machining. Supply featureID from frame, revision and an absolute
        .pdf (tiled full scale), .svg (outline in mm) or .csv (clockwise stations) path. Paper size applies only to PDF.
        """, ["featureID":string, "revision":integer, "path":string, "overwrite":boolean,
              "paperSize":choice(ShopDrawingSettings.PaperSize.allCases.map(\.rawValue))],
        requiring:["featureID","revision","path"])

    func exportTubePattern(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args, in:doc)
        let id: CADID = try args.required("featureID")
        guard !doc.editing, let piece = try FramePiece.list(doc.part).first(where: { $0.id == id }) else {
            throw MCPFailure("Finish editing and select an enabled round member from the frame cut list.")
        }
        let path = try args.path(extensions:["csv","pdf","svg"])
        let pattern = try TubePattern(piece)
        let paper: TubePattern.Paper = try args.optional("paperSize") ?? .a4
        let ext = path.pathExtension.lowercased()
        guard ext == "pdf" || !args.has("paperSize") else { throw MCPFailure("Set paperSize only for a PDF.") }
        var result: Object = try ["revision":doc.part.package.manifest.revision,"path":path.path,
                                  "featureID":id.description,"widthAxis":vector(piece.cut.widthAxis),
                                  "blankMM":pattern.blank,"wrapMM":pattern.circumference,"member":json(piece.member)]
        if ext == "pdf" {
            let layout = try TubePattern.Layout(pattern,paper:paper)
            result["pages"] = layout.count; result["columns"] = layout.columns; result["rows"] = layout.rows
        }
        try await writeExport(to:path,overwrite:args.overwrite(),in:window) {
            switch ext {
            case "csv": return pattern.csv
            case "svg": return pattern.svg
            default: return try pattern.pdf(on:paper)
            }
        }
        return result
    }
}

struct TubePatternPanel: View {
    let piece: FramePiece
    @Environment(\.dismiss) private var dismiss
    @State private var size = TubePattern.Paper.a4
    @State private var preview: PDFDocument?
    @State private var data: Data?
    @State private var message: String?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Tube Wrap").font(.title2.bold())
                Text(piece.name).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Picker("Paper",selection:$size) {
                    ForEach(TubePattern.Paper.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).fixedSize()
            }
            if let preview {
                ShopDrawingPreview(document:preview).frame(maxHeight:.infinity)
            } else { Spacer() }
            if let message { Text(message).foregroundStyle(.orange) }
            HStack {
                Button("PDF…") { save(.pdf) }.disabled(data == nil)
                Button("SVG…") { save(.svg) }
                Button("CSV…") { save(.commaSeparatedText) }
                Spacer()
                Text("Original member • Print at 100% and verify the 50 mm scale.").font(.caption)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(18).frame(width:758,height:575)
        .onChange(of:size, initial:true) {
            data = nil; preview = nil; message = nil
            do {
                let bytes = try TubePattern(piece).pdf(on:size)
                guard let pdf = PDFDocument(data:bytes) else { throw ShopDrawingError.message("Cannot open the wrap.") }
                data = bytes; preview = pdf
            } catch { message = error.localizedDescription }
        }
    }

    private func save(_ type: UTType) {
        let ext = type.preferredFilenameExtension ?? "pdf"
        guard let url = MacCadSavePanel.choose(name:piece.name + " Wrap." + ext, types:[type],
                                               title:"Export Tube Wrap", allowsOther:false) else { return }
        do {
            let bytes: Data
            if type == .svg { bytes = try TubePattern(piece).svg }
            else if type == .commaSeparatedText { bytes = try TubePattern(piece).csv }
            else if let data { bytes = data }
            else { return }
            try bytes.write(to:url,options:.atomic)
        } catch { message = error.localizedDescription }
    }
}
