import Foundation
import MacCadCore
import MacCadPersistence
import PDFKit

extension MacCadMCP {
    static let buildBookTools: [Tool] = {
        let templates = array(intMin(1), max: 12, unique: true)
        let output: Object = ["revision": integer, "path": string, "overwrite": boolean, "templateItems": templates]
        let required = ["revision", "path"]
        return [
            tool("build_book", "Inspect the current illustrated assembly plan, shopping and cut rows, tools, inspection and review notes. Compare knownRevision and knownDocumentID with Guide.json to detect stale exports. Includes hidden occurrences. Steps are suggested, not collision verified.",
                 ["knownRevision": integer, "knownDocumentID": string, "templateItems": templates], readOnly: true),
            tool("generate_build_book", "Write a revision-checked illustrated A4 Build Book to a new absolute .pdf path. Optional templateItems selects up to 12 Parts List items for 1:1 visible-edge templates. Include hidden bodies.",
                 output, requiring: required),
            tool("prepare_manufacturing", "Write a revision-checked .zip with Build Book PDF, guide JSON, parts, procurement and applicable buy/make/cut CSVs and a verified STEP assembly including hidden bodies. Optional templateItems selects up to 12 Parts List items for A4 1:1 templates. Check unassigned and review notes before ordering.",
                 output, requiring: required),
            tool("export_build_book", "Export the current Build Book to an absolute .pdf path or its manufacturing package to .zip. Optional templateItems requests 1:1 A4 templates by Parts List item number. Includes hidden occurrences. Set overwrite only to replace a file.",
                 output, requiring: required)
        ]
    }()

    func buildBook(_ name: String, _ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        guard doc.canShowPartsList else { throw MCPFailure("Finish editing and choose a model with active parts.") }
        let inspect = name == "maccad_build_book"
        if !inspect { try requireRevision(args, in: doc) }
        let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        let book = try BuildBook(part: doc.part, title: title, templateItems: args.optional("templateItems") ?? [])
        var result: Object = ["revision": book.guide.revision, "documentID": book.guide.documentID.description,
                              "stepCount": book.guide.steps.count, "unassigned": book.guide.unassigned,
                              "review": book.guide.review]
        if inspect {
            let revision: UInt64? = try args.optional("knownRevision")
            let id: String? = try args.optional("knownDocumentID")
            if revision != nil || id != nil {
                result["stale"] = (revision.map { $0 != book.guide.revision } ?? false) ||
                    (id.map { $0.lowercased() != book.guide.documentID.description.lowercased() } ?? false)
            }
            result["guide"] = try MCPServer.EncodedMember(book.guide)
            result["rows"] = try MCPServer.EncodedMember(book.order.rows)
            result["packageFiles"] = book.files
            return result
        }
        let allowed = name == "maccad_generate_build_book" ? ["pdf"] : name == "maccad_prepare_manufacturing" ? ["zip"] : ["pdf", "zip"]
        let url = try args.path(extensions: allowed), overwrite = try args.overwrite()
        try await withModelExportTicket(in: window) { ticket in
            let data = try await book.pdf(geometry: doc.geometry, ticket: ticket)
            guard let pdf = PDFDocument(data: data), pdf.pageCount > 0 else { throw MCPFailure("Unable to read the generated Build Book.") }
            result["pageCount"] = pdf.pageCount
            try await book.write(data, to: url, overwrite: overwrite, geometry: doc.geometry, ticket: ticket)
        }
        if url.pathExtension.lowercased() == "zip" { result["files"] = book.files }
        result["path"] = url.path
        return result
    }
}
