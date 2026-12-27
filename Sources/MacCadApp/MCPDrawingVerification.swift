import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var drawingVerificationTool: Tool {
        let binding = modelingObject(["row":integer, "measurement":string, "toleranceMM":range(0...1000)],
                                     requiring:["row","measurement"])
        return tool("verify_drawing", """
        Compare dimension lines in an absolute PDF path against one body's assembled XYZ extents and circular edges. Use scan=true for local OCR instead of PDF text. Millimeters unless explicitly marked in. Only named XYZ, center diameter and counted Z patterns map automatically. Review extracted lines, including units, against the original. To confirm OCR, add missing symmetric toleranceMM or change assignments, repeat with the returned sourceSHA256 and bindings of 1-based row to measurement ID or none. Use the same revision, body and scan mode. Optional absolute reportPath exports a separate PDF. Results concern recognized callouts on the model, never physical inspection.
        """, ["revision":integer,"body":string,"path":string,"scan":boolean,"sourceSHA256":string,
              "bindings":array(binding,max:256),"reportPath":string,"overwrite":boolean],
             requiring:["revision","body","path"])
    }

    func verifyDrawing(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        typealias V = DrawingVerification
        try requireRevision(args, in: doc)
        let id: CADID = try args.required("body")
        let window = try openWindow(for: args.required("document"))
        let body = try activeBody(id, in: doc.part, authored: false)
        let evaluation = doc.part.evaluationID
        let scan: Bool = try args.optional("scan") ?? false
        let digest: String? = try args.optional("sourceSHA256")
        let bindings: [V.Binding] = try args.optional("bindings") ?? []
        let source = try await V.read(args.path(extensions: ["pdf"]), scan: scan)
        try requireRevision(args, in: doc)
        guard evaluation == doc.part.evaluationID, try openWindow(for: args.required("document")) === window else {
            throw MCPFailure("The model changed. Review the drawing again.")
        }
        guard (digest == nil && bindings.isEmpty) || digest == source.digest else {
            throw MCPFailure("Read the drawing first and supply its current sourceSHA256 with any assignments.")
        }
        let revision = doc.part.package.manifest.revision
        let choices = V.measurements(body)
        let checks = try V.compare(source, to: choices, bindings: bindings)
        doc.lastDrawingCheck = .init(doc.part, body: id, source: source, checks: checks)
        let rows: [Object] = checks.map { check in
            let r = check.row
            var result: Object = ["row":r.id,"page":r.page,"text":r.text,"nominalMM":r.nominal,
                "count":r.count,"diameter":r.diameter,"manual":check.manual,
                "status":check.status.rawValue,"reason":check.reason,
                "boundsPDF":[r.bounds.minX,r.bounds.minY,r.bounds.width,r.bounds.height]]
            result["measurement"] = check.target?.id
            result["lowMM"] = check.low
            result["highMM"] = check.high
            result["worstMM"] = check.worst
            return result
        }
        var result: Object = ["revision":revision,"body":id.description,"scan":scan,"pages":source.pages,
                              "sourceSHA256":source.digest,"blankPages":source.blankPages,
                              "measurements":try json(choices),"rows":rows,
                              "scope":"Recognized dimensions only. Review the original for omissions."]
        for status in [V.Outcome.pass, .mismatch, .unchecked] {
            result[status.rawValue] = checks.filter { $0.status == status }.count
        }
        if let path: String = try args.optional("reportPath") {
            guard path.hasPrefix("/"), !path.contains("\0") else { throw MCPFailure("Choose an absolute PDF report path.") }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            try source.validateDestination(url)
            let name = doc.exportScope().visibleBodies.first { $0.id == id }?.label ?? id.description
            let bytes = try V.report(source, body: name, revision: revision, checks: checks)
            try await writeExport(to: url, overwrite: args.overwrite(), in: window) { bytes }
            result["reportPath"] = url.path
        }
        return result
    }
}
