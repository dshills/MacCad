import Foundation
import simd
import MacCadSketch

/// Screen the active assembly, including hidden occurrences. Only quantities with
/// complete evidence can pass. Motion, stress and true plate nesting are separate tests.
public struct WorkshopReport: Encodable, Sendable {
    public enum State: String, Encodable, Sendable { case pass, review, fail }
    public struct Check: Encodable, Sendable {
        public let title, detail: String
        public let state: State
        public let bodyIDs: [CADID]
    }

    public let revision: UInt64
    public let massGrams, costUSD, printHours: Double?
    public let pricedSubtotalUSD: Double
    public let sizeMM: SIMD3<Double>?
    public let checks: [Check]
    public let state: State

    public init(part: PartEvaluation, brief proposed: WorkshopBrief? = nil) {
        let m = part.package.manifest, brief = proposed ?? m.workshop
        revision = m.revision
        let profile = brief?.profile
        let inventory = PartsList.build(from: part)
        let list = ProcurementList(part: part)
        let records = Dictionary(uniqueKeysWithValues: m.bodies.map { ($0.id, $0) })
        let bodies = part.assembledBodies
        let complete = inventory.isComplete && !bodies.isEmpty && inventory.totalQuantity == bodies.count
        let made = bodies.filter {
            let source = records[$0.id]?.procurement?.source
            return source == nil || source == .make
        }
        if let first = bodies.first, complete {
            var lo = first.scene.properties.minimum, hi = first.scene.properties.maximum
            for body in bodies.dropFirst() {
                lo = simd_min(lo, body.scene.properties.minimum)
                hi = simd_max(hi, body.scene.properties.maximum)
            }
            sizeMM = hi - lo
        } else { sizeMM = nil }
        massGrams = complete ? inventory.totalMassKg.flatMap { ($0 * 1000).isFinite ? $0 * 1000 : nil } : nil
        pricedSubtotalUSD = list.pricedSubtotalUSD
        let unpriced = list.rows.filter { $0.subtotalUSD == nil }
        costUSD = complete && list.complete && unpriced.isEmpty ? list.pricedSubtotalUSD : nil
        if complete, !made.isEmpty, let flow = profile?.flowMM3S, flow > 0 {
            let hours = made.reduce(0) { $0 + $1.scene.properties.volume } / flow / 3600
            printHours = hours.isFinite ? hours : nil
        } else { printHours = nil }

        var results = [Check]()
        func add(_ title: String, _ state: State, _ text: String, _ ids: [CADID] = []) {
            results.append(Check(title: title, detail: text, state: state, bodyIDs: ids))
        }
        func n(_ x: Double) -> String { x.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.significantDigits(1...7))) }
        func dimensions(_ v: SIMD3<Double>) -> String { "\(n(v.x)) × \(n(v.y)) × \(n(v.z)) mm" }
        func names(_ values: [String]) -> String {
            let first = values.prefix(5).joined(separator: ", ")
            return first + (values.count > 5 ? " and \(values.count - 5) more" : "")
        }
        if !complete || !list.complete {
            add("Inventory", .review, list.incompleteReasons.first ?? "Build the model and verify all active solids.")
        }
        if let cap = brief?.maxMassGrams {
            if let mass = massGrams {
                add("Mass", mass <= cap + 1e-9 ? .pass : .fail, "\(n(mass)) g of \(n(cap)) g allowed.")
            } else {
                add("Mass", .review, "Assign density to \(inventory.missingDensityCount) unmeasured occurrences and check the rebuild.",
                    bodies.compactMap { records[$0.id]?.densityKgM3 == nil ? $0.id : nil })
            }
        }
        if let cap = brief?.budgetUSD {
            let state: State = pricedSubtotalUSD > cap + 1e-8 ? .fail : (costUSD == nil ? .review : .pass)
            let extra = costUSD == nil ? " Verify quantities and price \(unpriced.count) missing lines." : ""
            add("Parts budget", state, "USD \(n(pricedSubtotalUSD)) priced of \(n(cap)) allowed." + extra, unpriced.flatMap(\.memberIDs))
        }
        if let envelope = brief?.envelopeMM {
            if let size = sizeMM {
                let fits = (0..<3).allSatisfy { size[$0] <= envelope[$0] + 1e-6 }
                add("Assembled size", fits ? .pass : .fail, "\(dimensions(size)) in \(dimensions(envelope)) along X, Y, Z.")
            } else { add("Assembled size", .review, "Complete the model to measure its envelope.") }
        }
        if let tolerance = brief?.toleranceMM {
            if let capability = profile?.toleranceMM {
                add("Machining capability", capability <= tolerance ? .pass : .fail,
                    "Workshop ±\(n(capability)) mm. Required ±\(n(tolerance)) mm. Verify the actual fit.")
            } else { add("Machining capability", .review, "Set the workshop’s machining tolerance.") }
        }
        if let tools = brief?.requiredTools, !tools.isEmpty {
            let missing = tools.filter { tool in profile?.tools.contains(where: { $0.lowercased() == tool.lowercased() }) != true }
            add("Tools", profile == nil ? .review : (missing.isEmpty ? .pass : .fail),
                missing.isEmpty ? names(tools) : "Needed: " + names(missing))
        }
        if brief?.printMadeParts == true {
            if made.isEmpty {
                add("Printer", .review, "Choose a part to make. Bought and cut items are excluded.")
            } else if let bed = profile?.printerMM {
                // Sorted extents are equivalent to testing all six orthogonal rotations.
                let allowed = [bed.x, bed.y, bed.z].sorted()
                let oversized = made.filter { body in
                    guard let p = part.versions[body.version]?.scene.properties else { return true }
                    let d = p.maximum - p.minimum
                    return !zip([d.x, d.y, d.z].sorted(), allowed).allSatisfy { $0 <= $1 + 1e-6 }
                }
                let text = oversized.isEmpty
                    ? "\(made.count) individual bounds fit \(dimensions(bed)) with right-angle turns. Verify support and spacing in Print Studio."
                    : "No right-angle fit in \(dimensions(bed)) for " + names(oversized.compactMap { records[$0.id]?.name })
                add("Printer", oversized.isEmpty ? .pass : .fail, text, oversized.map(\.id))
            } else { add("Printer", .review, "Set the usable build volume in My Workshop.") }
        }
        if let available = profile?.materials {
            let known = Set(available.map { $0.lowercased() })
            let need = list.rows.filter { $0.part?.source != .buy }
            let missing = need.filter { $0.part?.material == nil }
            let absent = need.filter { $0.part?.material.map { !known.contains($0.lowercased()) } ?? false }
            if !need.isEmpty {
                var info = [String]()
                if !absent.isEmpty { info.append("Needed: " + names(absent.compactMap { $0.part?.material })) }
                if !missing.isEmpty { info.append("Set a purchasing material on \(missing.count) lines.") }
                add("Materials", !absent.isEmpty ? .fail : (missing.isEmpty ? .pass : .review),
                    info.isEmpty ? "All made and cut items have a matching material." : info.joined(separator: " "),
                    (missing + absent).flatMap(\.memberIDs))
            }
        }
        if let profile {
            if (profile.hardware != nil || profile.stock != nil), list.unassignedQuantity > 0 {
                add("Sourcing", .review, "Choose buy, make or cut on \(list.unassignedQuantity) unassigned occurrences.",
                    list.rows.filter { $0.part == nil }.flatMap(\.memberIDs))
            }
            for (kind, supplies) in [(PartProcurement.Source.buy, profile.hardware), (.cut, profile.stock)] {
                guard let supplies else { continue }
                let rows = list.rows.filter { $0.part?.source == kind }
                let grouped = Dictionary(grouping: rows) { $0.part?.code.lowercased() ?? "" }
                var issues = [String](), affected = [CADID](), unresolved = 0
                for code in grouped.keys.sorted() {
                    guard let lines = grouped[code], let label = lines.first?.part?.code else { continue }
                    let supply = supplies.first { $0.code.lowercased() == code }
                    let quantity = supply?.quantity ?? 0, need = lines.reduce(0) { $0 + $1.quantity }
                    if kind == .buy {
                        if need <= quantity { continue }
                        issues.append("\(label) needs \(need), have \(quantity)")
                    } else if let bar = supply?.sizeMM {
                        let cuts = lines.flatMap { Array(repeating: $0.lengthMM ?? 0, count: $0.quantity) }
                        let sectionFits = lines.allSatisfy {
                            ($0.widthMM ?? 0) <= max(bar.y, bar.z) + 1e-6 && ($0.thicknessMM ?? 0) <= min(bar.y, bar.z) + 1e-6
                        }
                        let bars = Self.barsRequired(cuts, length: bar.x, kerf: profile.kerfMM)
                        if !sectionFits || bars == nil { issues.append("\(label) exceeds stock dimensions") }
                        else if let bars, bars > quantity {
                            // Failing a greedy packing is not proof of impossibility.
                            let total = cuts.reduce(0,+) + Double(max(0, need - quantity)) * profile.kerfMM
                            let exceeds = total > Double(quantity) * bar.x + 1e-6
                            if !exceeds { unresolved += 1 }
                            issues.append("\(label) layout uses \(bars) bars, have \(quantity)")
                        } else { continue }
                    } else { issues.append("\(label) missing") }
                    affected += lines.flatMap(\.memberIDs)
                }
                if !rows.isEmpty {
                    add(kind == .buy ? "Hardware" : "Cut stock",
                        issues.isEmpty ? .pass : (unresolved == issues.count ? .review : .fail),
                        issues.isEmpty ? "\(grouped.count) supply codes covered." : names(issues), affected)
                }
            }
        }
        if results.isEmpty { add("Design brief", .review, "Choose measurable requirements in My Workshop.") }
        checks = results
        state = results.contains { $0.state == .fail } ? .fail : (results.contains { $0.state == .review } ? .review : .pass)
    }

    /// First fit, longest first. Each additional piece on a bar consumes one saw kerf.
    static func barsRequired(_ cuts: [Double], length: Double, kerf: Double) -> Int? {
        var remaining = [Double]()
        for cut in cuts.sorted(by: >) {
            guard cut > 0, cut <= length + 1e-6 else { return nil }
            if let index = remaining.firstIndex(where: { $0 + 1e-6 >= cut + kerf }) {
                remaining[index] -= cut + kerf
            } else { remaining.append(length - cut) }
        }
        return remaining.count
    }
}
