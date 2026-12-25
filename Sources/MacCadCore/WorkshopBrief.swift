import Foundation
import MacCadSketch

/// Personal presets stay on this Mac. A project uses an explicit snapshot so that a
/// different machine, a future stock change or Undo cannot silently change the brief.
public struct WorkshopProfile: Codable, Equatable, Sendable {
    public struct Supply: Codable, Equatable, Sendable {
        public var code: String
        public var quantity: Int
        /// Bar length and section dimensions. Absent for counted hardware.
        public var sizeMM: SIMD3<Double>?

        public init(code: String, quantity: Int, sizeMM: SIMD3<Double>? = nil) {
            self.code = code; self.quantity = quantity; self.sizeMM = sizeMM
        }

        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: ["code", "quantity", "sizeMM"])
            code = try o.get("code"); quantity = try o.get("quantity")
            sizeMM = try o.getPresent("sizeMM")
        }
    }

    public var name: String
    public var tools: [String] = []
    public var printerMM: SIMD3<Double>?
    public var flowMM3S: Double?
    public var toleranceMM: Double?
    /// Nil means the project does not constrain this category. An empty list means none available.
    public var materials: [String]?
    public var hardware, stock: [Supply]?
    public var kerfMM: Double = 0

    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["name", "tools", "printerMM", "flowMM3S", "toleranceMM",
                                                      "materials", "hardware", "stock", "kerfMM"])
        name = try o.get("name"); tools = try o.get("tools", default: [])
        printerMM = try o.getPresent("printerMM"); flowMM3S = try o.getPresent("flowMM3S")
        toleranceMM = try o.getPresent("toleranceMM"); materials = try o.getPresent("materials")
        hardware = try o.getPresent("hardware"); stock = try o.getPresent("stock")
        kerfMM = try o.get("kerfMM", default: 0)
        try validate()
    }

    static func labels(_ values: [String], limit: Int = 128) throws {
        guard values.count <= limit, Set(values.map { $0.lowercased() }).count == values.count,
              values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
                  && $0.rangeOfCharacter(from: .controlCharacters) == nil }) else {
            throw SketchError.invalid("Use up to \(limit) distinct names, each a single line without leading or trailing spaces.")
        }
    }

    static func checkDimensions(_ size: SIMD3<Double>?) throws {
        guard let size else { return }
        guard (0..<3).allSatisfy({ (0.001...1_000_000).contains(size[$0]) }) else {
            throw SketchError.invalid("Use three dimensions from 0.001 to 1,000,000 mm.")
        }
    }

    public func validate() throws {
        try Self.labels([name]); try Self.labels(tools); try Self.labels(materials ?? [])
        try Self.checkDimensions(printerMM)
        guard (0...1000).contains(kerfMM), (0.001...1_000_000).contains(flowMM3S ?? 1),
              (0.000001...1000).contains(toleranceMM ?? 1) else {
            throw SketchError.invalid("Use 0–1000 mm kerf, positive print flow and a positive machining tolerance up to 1000 mm.")
        }
        for (bars, items) in [(false, hardware ?? []), (true, stock ?? [])] {
            try Self.labels(items.map(\.code), limit: 256)
            for item in items {
                guard (0...1_000_000).contains(item.quantity), bars == (item.sizeMM != nil) else {
                    throw SketchError.invalid("Use counts from 0 to 1,000,000. Supply length, width and thickness for stock only.")
                }
                try Self.checkDimensions(item.sizeMM)
            }
        }
    }
}

public struct WorkshopBrief: Codable, Equatable, Sendable {
    public var title: String
    public var profile: WorkshopProfile?
    public var requiredTools: [String] = []
    public var maxMassGrams, budgetUSD, toleranceMM: Double?
    public var envelopeMM: SIMD3<Double>?
    public var printMadeParts: Bool = false

    public init(title: String) { self.title = title }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["title", "profile", "requiredTools", "maxMassGrams",
                                                      "budgetUSD", "toleranceMM", "envelopeMM", "printMadeParts"])
        title = try o.get("title"); profile = try o.getPresent("profile")
        requiredTools = try o.get("requiredTools", default: [])
        maxMassGrams = try o.getPresent("maxMassGrams"); budgetUSD = try o.getPresent("budgetUSD")
        toleranceMM = try o.getPresent("toleranceMM"); envelopeMM = try o.getPresent("envelopeMM")
        printMadeParts = try o.get("printMadeParts", default: false)
        try validate()
    }

    public func validate() throws {
        try WorkshopProfile.labels([title]); try WorkshopProfile.labels(requiredTools)
        try WorkshopProfile.checkDimensions(envelopeMM); try profile?.validate()
        guard (0.000001...1.0e12).contains(maxMassGrams ?? 1), (0...1.0e12).contains(budgetUSD ?? 1),
              (0.000001...1000).contains(toleranceMM ?? 1) else {
            throw SketchError.invalid("Use a positive mass, a nonnegative USD budget and positive tolerance up to 1000 mm.")
        }
    }
}
