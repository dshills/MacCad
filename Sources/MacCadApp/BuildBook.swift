import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

/// A disposable projection of a committed evaluation. Never save a second,
/// independent BOM or a copy of the exploded groups in the document.
struct BuildBook: Sendable {
    struct Step: Sendable, Encodable {
        let number: Int
        let label: String
        let members: [CADID]
        let items: [Int]
        let offsetMM: SIMD3<Double>
        let instruction: String
        let checks: [String]
    }

    struct Guide: Sendable, Encodable {
        let documentID: CADID
        let revision: UInt64
        let title: String
        let sequence: String
        let steps: [Step]
        let tools, inspection, review: [String]
        let quantity, hidden, unassigned, unpricedPurchases: Int
        let pricedSubtotalUSD: Double
        let templateItems: [Int]
        let workshop: WorkshopReport?
    }

    let guide: Guide
    let list: PartsList
    let order: ProcurementList
    let bodies: [CADID: EvaluatedBody]
    let names: [CADID: String]
    let colors: [CADID: SIMD3<Float>]

    static func mm(_ n: Double) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...3)))
    }

    init(part: PartEvaluation, title: String, templateItems: [Int] = []) throws {
        let manifest = part.package.manifest
        let list = PartsList.build(from: part), order = ProcurementList(part: part)
        if let issue = order.incompleteReasons.first { throw ShopDrawingError.message(issue) }
        guard !list.rows.isEmpty else { throw PartsListCSV.Failure.empty }
        guard templateItems.count <= 12, Set(templateItems).count == templateItems.count,
              templateItems.allSatisfy({ (1...list.rows.count).contains($0) }) else {
            throw ShopDrawingError.message("Choose up to 12 different Parts List item numbers from 1 to \(list.rows.count).")
        }
        let records = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) })
        let bodies = Dictionary(uniqueKeysWithValues: part.assembledBodies.map { ($0.id, $0) })
        let ids = list.rows.flatMap(\.memberIDs)
        let items = Dictionary(uniqueKeysWithValues: list.rows.flatMap { row in row.memberIDs.map { ($0, row.item) } })
        guard ids.allSatisfy({ bodies[$0] != nil }) else { throw PartsListCSV.Failure.incomplete }
        let groups = manifest.explodedView?.groups ?? []
        let explodedIDs = Set(groups.flatMap(\.bodyIDs))
        let foundation = ids.filter { !explodedIDs.contains($0) }
        let owners = manifest.componentOwnership.bodies
        var tasks: [(String, [CADID], SIMD3<Double>)] = []
        var reviews = ["Review the sequence and verify access and clearances before assembly."]
        let sequence: String
        if !groups.isEmpty {
            sequence = "Reverse exploded groups"
            if !foundation.isEmpty { tasks.append(("Base assembly", foundation, .zero)) }
            for group in groups.reversed() {
                let present = group.bodyIDs.filter { items[$0] != nil }
                if present.count < group.bodyIDs.count {
                    reviews.append("\(group.name) has inactive members. Only active bodies are included.")
                }
                if !present.isEmpty { tasks.append((group.name, present, group.offset)) }
            }
        } else {
            // Use the document's component order, then group large flat
            // inventories into bounded batches without dropping any members.
            let nodes = manifest.componentHierarchy.ordered.map(\.component)
            if !nodes.isEmpty {
                sequence = "Component order"
                let groups = Dictionary(grouping: ids, by: { owners[$0] })
                let owned = Set(nodes.map(\.id))
                let root = ids.filter { id in owners[id].map { !owned.contains($0) } ?? true }
                if !root.isEmpty { tasks.append(("Base assembly", root, .zero)) }
                for node in nodes {
                    if let g = groups[node.id] { tasks.append((node.name, g, .zero)) }
                }
            } else {
                sequence = "Purchasing rows"
                tasks = order.rows.map { ($0.name, $0.memberIDs, .zero) }
            }
            if tasks.count > 24 {
                let entries = tasks, size = (entries.count + 23) / 24
                tasks = stride(from: 0, to: entries.count, by: size).map { start in
                    let end = min(entries.count, start + size)
                    return ("Set \(start / size + 1)", entries[start..<end].flatMap { $0.1 }, .zero)
                }
            }
            reviews.append("Suggested order only. Save exploded groups in removal order to direct the steps.")
        }
        let all = tasks.flatMap { $0.1 }
        guard all.count == ids.count, Set(all) == Set(ids) else { throw PartsListCSV.Failure.incomplete }
        if list.hiddenQuantity > 0 { reviews.append("\(list.hiddenQuantity) hidden bodies included in the book and STEP exchange.") }
        if order.unassignedQuantity > 0 { reviews.append("Assign a source for \(order.unassignedQuantity) units in Parts List → Purchasing.") }
        if order.unpricedPurchases > 0 { reviews.append("Prices missing for \(order.unpricedPurchases) purchases.") }
        let sources = Set(order.rows.compactMap { $0.part?.source })
        let report = manifest.workshop.map { WorkshopReport(part: part, brief: $0) }
        if let report {
            for result in report.checks {
                reviews.append("\(result.state.rawValue.uppercased())  ·  \(result.title)   /   \(result.detail)")
            }
        }
        var tools = manifest.workshop?.requiredTools.map { "Required   /   " + $0 } ?? []
        tools.append("Calipers and square for the dry fit")
        if sources.contains(.cut) { tools += ["Stock stop, saw or shear for the material", "Deburring tool and a rule for cut lengths"] }
        if sources.contains(.make) { tools.append("Choose tooling for each made part and check its drawing.") }
        if sources.contains(.buy) { tools.append("Match drivers and wrenches to the purchased hardware.") }
        if !templateItems.isEmpty { tools.append("A4 printer and a rule to check the 50 mm scale") }

        var steps: [Step] = [], present = Set<CADID>()
        for (label, members, offset) in tasks {
            let numbers = Set(members.compactMap { items[$0] }).sorted()
            let action: String
            if offset != .zero {
                let delta = [-offset.x, -offset.y, -offset.z].map { Self.mm($0 == 0 ? 0 : $0) }.joined(separator: ", ")
                action = "Align the orange group with its seated position. Return from the illustrated offset by (\(delta)) mm in X, Y, Z."
            } else if steps.isEmpty {
                action = "Lay out the first set on a flat surface. Use the illustration to orient it and confirm the mounting faces."
            } else {
                action = "Dry-fit the orange parts against the previous assembly. Check the orientation before fastening."
            }
            present.formUnion(members)
            let current = Set(members)
            var checks: [String] = []
            for joint in manifest.assemblyJoints {
                let a = joint.parent.bodyID, b = joint.child.bodyID
                guard present.contains(a), present.contains(b), current.contains(a) || current.contains(b) else { continue }
                var text = "\(joint.name) · \(joint.kind.rawValue)"
                if joint.maximum > joint.minimum {
                    let angular = joint.kind.isAngular, scale = angular ? 180 / Double.pi : 1
                    text += " · \(Self.mm(joint.minimum * scale)) to \(Self.mm(joint.maximum * scale)) " + (angular ? "deg" : "mm")
                }
                checks.append(text)
            }
            steps.append(Step(number: steps.count + 1, label: label, members: members, items: numbers,
                              offsetMM: offset, instruction: action, checks: checks))
        }
        let inspection = ["Check item numbers, counts and finish against the schedule.",
                          "Verify actual dimensions against the drawings before fitting.",
                          "Check joint travel by hand with power disconnected. Stop at interference.",
                          "Record deviations, fastener checks and approval before use."]
        self.guide = Guide(documentID: manifest.documentId, revision: list.revision, title: title, sequence: sequence,
                           steps: steps, tools: tools, inspection: inspection, review: reviews,
                           quantity: list.totalQuantity, hidden: list.hiddenQuantity, unassigned: order.unassignedQuantity,
                           unpricedPurchases: order.unpricedPurchases, pricedSubtotalUSD: order.pricedSubtotalUSD,
                           templateItems: templateItems, workshop: report)
        self.list = list
        self.order = order
        self.bodies = bodies
        self.names = records.mapValues(\.name)
        self.colors = bodies.mapValues { body in
            if let tint = records[body.id]?.appearance.surface?.color { return tint }
            if let rgba = body.rgba, rgba.count >= 3 { return SIMD3(Float(rgba[0]), Float(rgba[1]), Float(rgba[2])) }
            return SIMD3(0.54, 0.67, 0.78)
        }
    }

    var files: [String] {
        var files = ["Build Book.pdf", "Guide.json", "Parts.csv", "Procurement.csv"]
        for scope in [ProcurementCSV.Scope.buy, .cut, .make] where order.rows.contains(where: scope.includes) {
            files.append(scope.rawValue.capitalized + ".csv")
        }
        return files + ["Assembly.step"]
    }

    func write(_ pdf: Data, to url: URL, overwrite: Bool, geometry: GeometryService,
               ticket: ShopDrawingExportTicket) async throws {
        let validate: @Sendable () throws -> Void = { try Task.checkCancellation(); try ticket.validate() }
        try validate()
        if url.pathExtension.lowercased() == "pdf" {
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: validate) { file in
                try pdf.write(to: file)
            }
            return
        }
        let entries = files
        try await StudioArchive.write(to: url, replacingExisting: overwrite, files: entries, validate: validate) { index in
            switch entries[index] {
            case "Build Book.pdf": return pdf
            case "Guide.json":
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                return try encoder.encode(guide)
            case "Parts.csv": return try PartsListCSV.data(for: list)
            case "Assembly.step":
                let parts = try list.rows.flatMap(\.memberIDs).map { id -> GeometryService.ExchangeBody in
                    guard let body = bodies[id] else { throw PartsListCSV.Failure.incomplete }
                    return .init(solid: body.scene.solid, name: names[id] ?? "Part", rgba: body.rgba)
                }
                return try await geometry.verifiedSTEPExchange(parts).bytes
            default:
                let name = String(entries[index].dropLast(4)).lowercased()
                return try ProcurementCSV.data(for: order, scope: ProcurementCSV.Scope(rawValue: name) ?? .all)
            }
        }
    }
}
