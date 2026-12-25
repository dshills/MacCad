import Foundation
import MacCadSketch

/// MOD-120. Source information belongs to an occurrence, not to its rendering material.
/// A group identifies the constituent solids of a single purchased assembly.
public struct PartProcurement: Hashable, Sendable, Codable {
    public enum Source: String, Codable, Sendable, CaseIterable { case buy, make, cut }
    public enum Axis: String, Codable, Sendable, CaseIterable { case x, y, z }
    public var code: String
    public var source: Source
    public var description, material, finish, manufacturer, partNumber, supplierURL, group: String?
    public var lengthAxis: Axis?
    public var unitPrice: Double?

    public init(code: String, source: Source) {
        self.code = code
        self.source = source
    }

    public func validate() throws {
        for value in [code, description, material, finish, manufacturer, partNumber, group, supplierURL].compactMap({ $0 }) {
            guard value.utf8.count <= 512, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw SketchError.invalid("Use a nonempty single line of at most 512 bytes for each purchasing field.")
            }
        }
        if let supplierURL {
            guard let url = URLComponents(string: supplierURL), url.scheme?.lowercased() == "https",
                  url.host?.isEmpty == false, url.user == nil, url.password == nil else {
                throw SketchError.invalid("Use an HTTPS supplier link without a username or password.")
            }
        }
        guard (source == .cut) == (lengthAxis != nil), group == nil || source == .buy else {
            throw SketchError.invalid("Choose a length axis for cut stock only. Only purchased assemblies can group multiple solids.")
        }
        if let unitPrice, !unitPrice.isFinite || !(0...1_000_000_000).contains(unitPrice) {
            throw SketchError.invalid("Use a nonnegative USD unit price up to one billion.")
        }
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["code","source","description","material","finish","manufacturer",
                                                       "partNumber","supplierURL","group","lengthAxis","unitPrice"])
        self.init(code: try o.get("code"), source: try o.get("source"))
        description = try o.getPresent("description")
        material = try o.getPresent("material")
        finish = try o.getPresent("finish")
        manufacturer = try o.getPresent("manufacturer")
        partNumber = try o.getPresent("partNumber")
        supplierURL = try o.getPresent("supplierURL")
        group = try o.getPresent("group")
        lengthAxis = try o.getPresent("lengthAxis")
        unitPrice = try o.getPresent("unitPrice")
        try validate()
    }

    /// Share this map across the bodies of one new physical assembly.
    public func copied(remapping groups: inout [String: String]) -> Self {
        guard let group else { return self }
        var copy = self
        let key = groups[group] ?? UUID().uuidString
        groups[group] = key
        copy.group = key
        return copy
    }
}

/// Physical purchasing units, cross-referenced to the existing drawing item numbers.
/// A row without a decision stays unassigned rather than being silently counted as a purchase.
public struct ProcurementList: Sendable, Encodable {
    public struct Row: Identifiable, Sendable, Encodable {
        public var id: CADID { memberIDs[0] }
        public let part: PartProcurement?
        public let name: String
        public let lengthMM, widthMM, thicknessMM: Double?
        public fileprivate(set) var memberIDs: [CADID], items: [Int]
        public fileprivate(set) var quantity: Int
        public fileprivate(set) var massKg, subtotalUSD: Double?
    }
    public let revision: UInt64
    public let rows: [Row]
    public let incompleteReasons: [String]
    public let pricedSubtotalUSD: Double
    public let unpricedPurchases, unassignedQuantity: Int
    public var complete: Bool { incompleteReasons.isEmpty }

    private struct Key: Hashable {
        let info: PartProcurement?
        let unassignedItem: Int?
        let dimensions: SIMD3<Double>?
    }

    public init(part: PartEvaluation) {
        let list = PartsList.build(from: part)
        revision = list.revision
        var issues = list.incompleteReasons
        var records: [CADID: BodyRecord] = [:]
        for record in part.package.manifest.bodies { records[record.id] = record }
        var result = [Row](), index = [Key:Int](), groups = [String:Key]()
        var missing = 0, undecided = 0
        for line in list.rows {
            for id in line.memberIDs {
                guard let body = records[id], let version = part.active[id], let solid = part.versions[version] else {
                    issues.append("Missing geometry for item \(line.item).")
                    continue
                }
                let properties = solid.scene.properties
                var info = body.procurement
                let group = info?.group
                info?.group = nil
                var dimensions: SIMD3<Double>?
                if let axis = info?.lengthAxis {
                    let span = properties.maximum - properties.minimum
                    let i = axis == .x ? 0 : axis == .y ? 1 : 2
                    let a = span[(i+1)%3], b = span[(i+2)%3]
                    guard span[i] > 0, a > 0, b > 0, (0..<3).allSatisfy({ span[$0].isFinite }) else {
                        issues.append("Check the cut dimensions on item \(line.item).")
                        continue
                    }
                    // Round away only sub-micron numerical noise in kernel extents.
                    dimensions = SIMD3(span[i],max(a,b),min(a,b)).roundedToMicron
                }
                let key = Key(info: info, unassignedItem: info == nil ? line.item : nil, dimensions: dimensions)
                var addsUnit = true
                if let group {
                    if let prior = groups[group] {
                        if prior != key {
                            issues.append("Purchase group \(group) has conflicting specifications at item \(line.item).")
                        } else { addsUnit = false }
                    } else { groups[group] = key }
                }
                let i = index[key] ?? result.count
                if i == result.count {
                    index[key] = i
                    result.append(Row(part: info, name: info?.description ?? info?.code ?? line.name,
                                      lengthMM: dimensions?.x, widthMM: dimensions?.y, thicknessMM: dimensions?.z,
                                      memberIDs: [], items: [], quantity: 0, massKg: 0,
                                      subtotalUSD: info?.unitPrice == nil ? nil : 0))
                }
                result[i].memberIDs.append(id)
                if result[i].items.last != line.item { result[i].items.append(line.item) }
                if let density = body.densityKgM3, let mass = result[i].massKg {
                    let next = mass + properties.volume * 1e-9 * density
                    result[i].massKg = next.isFinite ? next : nil
                } else { result[i].massKg = nil }
                guard addsUnit else { continue }
                result[i].quantity += 1
                if info == nil { undecided += 1 }
                if let price = info?.unitPrice {
                    result[i].subtotalUSD = price * Double(result[i].quantity)
                } else if info?.source == .buy { missing += 1 }
            }
        }
        rows = result
        incompleteReasons = issues
        // Sum the quoted line totals once. Compensate for small hardware
        // charges alongside expensive assemblies.
        var subtotal = 0.0, correction = 0.0
        for row in result {
            guard let price = row.subtotalUSD else { continue }
            let adjusted = price - correction
            let next = subtotal + adjusted
            correction = (next - subtotal) - adjusted
            subtotal = next
        }
        pricedSubtotalUSD = subtotal
        unpricedPurchases = missing
        unassignedQuantity = undecided
    }
}

private extension SIMD3 where Scalar == Double {
    var roundedToMicron: Self { (self * 1000).rounded(.toNearestOrAwayFromZero) / 1000 }
}
