import Foundation
import Combine
import MacCadCore
import MacCadSketch
import simd

/// Nominal layout dimensions, in millimetres. The M6 row matches W6 and N6.
struct StandardFastenerDimensions {
    let washerOD, washerID, washerThickness, nutFlats, nutThickness: Double
    init(size: HolePreset.Size) {
        let row: (Double, Double, Double, Double, Double)
        switch size {
        case .m2: row = (5, 2.2, 0.3, 4, 1.6)
        case .m2_5: row = (6, 2.7, 0.5, 5, 2)
        case .m3: row = (7, 3.2, 0.5, 5.5, 2.4)
        case .m4: row = (9, 4.3, 0.8, 7, 3.2)
        case .m5: row = (10, 5.3, 1, 8, 4)
        case .m6: row = (12, 6.4, 1.6, 10, 5)
        case .m8: row = (16, 8.4, 1.6, 13, 6.5)
        case .m10: row = (20, 10.5, 2, 17, 8)
        case .unc4_40: row = (7.94, 3.18, 0.81, 6.35, 2.38)
        case .unc6_32: row = (9.53, 3.97, 1, 7.94, 2.78)
        case .unc8_32: row = (11.11, 4.76, 1.24, 8.73, 3.18)
        case .unc10_24, .unf10_32: row = (12.7, 5.56, 1.24, 9.53, 3.18)
        case .uncQuarter20, .unfQuarter28: row = (15.88, 7.14, 1.57, 11.11, 5.56)
        case .uncFiveSixteenths18: row = (17.46, 8.73, 1.65, 12.7, 6.75)
        }
        (washerOD, washerID, washerThickness, nutFlats, nutThickness) = row
    }
}

struct StandardPart: Identifiable {
    typealias Field = MechanismPart.Field
    typealias Object = MCPServer.Object
    enum Detail: String, CaseIterable {
        case lightweight, detailed, manufacturing
    }
    enum Finish: String, CaseIterable {
        case standard, stainless, blackOxide, brass
        var title: String {
            switch self {
            case .standard: "As supplied"
            case .stainless: "Satin stainless"
            case .blackOxide: "Black oxide steel"
            case .brass: "Turned brass"
            }
        }
        var data: (material: String, preset: String, density: Double)? {
            switch self {
            case .standard: nil
            case .stainless: ("Stainless steel", "satinSteel", 8000)
            case .blackOxide: ("Steel", "anodizedBlack", 7850)
            case .brass: ("Brass", "turnedBrass", 8500)
            }
        }
    }
    enum Category: String, CaseIterable {
        case fasteners = "Fasteners", nuts = "Nuts and washers", bearings = "Bearings", transmission = "Power transmission"
        case shaft = "Shaft hardware", linear = "Linear motion", seals = "Seals", structural = "Structural"
        case shop = "Machine hardware", electronics = "Electronics", printing = "3D printing", pneumatic = "Fluid power"
    }
    enum Family: String, CaseIterable {
        case socket = "SHCS", hex = "HEX", button = "BUTTON", countersunk = "CSK", stud = "STUD"
        case set = "SET", shoulder = "SHOULDER", spring = "LOCKWASHER"
        case washer = "WASHER", nut = "NUT", locknut = "LOCKNUT", tee = "TNUT"
        var title: String {
            switch self {
            case .socket: "Socket head cap screw"
            case .hex: "Hex head bolt"
            case .button: "Button head screw"
            case .countersunk: "Countersunk screw"
            case .stud: "Threaded stud"
            case .set: "Set screw"
            case .shoulder: "Shoulder bolt"
            case .spring: "Conical lock washer"
            case .washer: "Flat washer"
            case .nut: "Hex nut"
            case .locknut: "Lock nut"
            case .tee: "T-slot nut"
            }
        }
        var category: Category {
            switch self {
            case .washer, .spring, .nut, .locknut, .tee: .nuts
            default: .fasteners
            }
        }
    }
    enum Kind {
        case fastener(Family, HolePreset.Size), stock(DriveStock), bearing(CatalogBearing), mechanism(MechanismPart), workshop
    }
    let code, name: String
    let category: Category
    let mounting: String
    let kind: Kind
    var fields: [Field] = []
    var id: String { code }
    var finishes: [Finish] {
        if case .fastener = kind { return Finish.allCases }
        return [.standard]
    }
    var levels: [Detail] {
        switch kind {
        case .mechanism: [.detailed]
        case .fastener(.socket, _), .fastener(.stud, _), .fastener(.nut, _), .fastener(.hex, _), .fastener(.tee, _): Detail.allCases
        default: [.lightweight, .detailed]
        }
    }
    var defaults: [String: Double] { Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.sample) }) }
    var isCut: Bool { ["T40", "T20", "TUBE25", "ANGLE25", "BAR25", "CHANNEL30"].contains(code) }
    var source: String {
        if case .bearing(let b) = kind { return b.info["source"] as? String ?? "NSK" }
        return "MacCad nominal layout"
    }
    var description: String {
        if case .fastener(let family, let size) = kind {
            return "\(size.label) · \(family.title)"
        }
        return "\(code) · \(name)"
    }
    static let byCode = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })
    private static let searchText = byCode.mapValues {
        "\($0.code) \($0.name) \($0.category.rawValue) \($0.mounting)"
    }

    static func matching(_ parts: [Self], category: Category?, query: String) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard category != nil || !words.isEmpty else { return parts }
        return parts.filter { part in
            guard category == nil || part.category == category else { return false }
            guard !words.isEmpty, let text = searchText[part.code] else { return words.isEmpty }
            return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    var info: Object {
        var result: Object = ["code": code, "name": name, "category": category.rawValue, "mounting": mounting,
                              "details": levels.map(\.rawValue), "dimensions": defaults, "fields": fields.map(\.info),
                              "source": source, "finishes": finishes.map(\.rawValue), "supply": isCut ? "cut" : "buy"]
        if case .fastener(let family, let size) = kind {
            let row = StandardFastenerDimensions(size: size)
            result["size"] = size.rawValue
            result["nominalDiameterMM"] = size.nominalDiameter
            result["pitchMM"] = size.pitch
            if family == .washer || family == .spring {
                result["outsideMM"] = row.washerOD; result["boreMM"] = row.washerID; result["heightMM"] = row.washerThickness * (family == .spring ? 1.5 : 1)
            } else if family == .nut {
                result["flatsMM"] = row.nutFlats; result["heightMM"] = row.nutThickness
            } else if family == .socket {
                result["headDiameterMM"] = size.socketHead.diameter; result["headHeightMM"] = size.socketHead.height
            }
        }
        return result
    }

    static func length(_ value: Double, _ range: ClosedRange<Double>) -> Field {
        .init("lengthMM", "Length (mm)", value, range)
    }

    static let all: [Self] = {
        var items: [Self] = []
        for family in Family.allCases {
            for size in HolePreset.Size.allCases {
                let row = StandardFastenerDimensions(size: size)
                let mounting: String
                let pitch = size.pitch.formatted(.number.precision(.fractionLength(0...4)))
                switch family {
                case .spring: mounting = "Ø\(row.washerID) bore · Ø\(row.washerOD) outside · free height \(row.washerThickness * 1.5) mm"
                case .shoulder: mounting = "Length is smooth shoulder only · Ø\(size.nominalDiameter * 1.25) · \(size.nominalDiameter * 2) mm tip"
                case .washer: mounting = "Ø\(row.washerID) bore · Ø\(row.washerOD) outside · \(row.washerThickness) mm thick"
                case .tee: mounting = "\(row.nutFlats*1.6) × \(row.nutFlats) × \(row.nutThickness) mm · \(pitch) mm pitch"
                case .nut, .locknut: mounting = "\(size.series.label) · \(pitch) mm pitch · centered on bore"
                default: mounting = "\(size.series.label) · \(pitch) mm pitch · length from seat along −axis"
                }
                let fields = family.category == .fasteners ? [length(25, 3...1000)] : []
                items.append(Self(code: "\(family.rawValue)-\(size.rawValue.uppercased())", name: "\(size.label) \(family.title)",
                                  category: family.category, mounting: mounting, kind: .fastener(family, size), fields: fields))
            }
        }
        for b in CatalogBearing.all {
            items.append(Self(code: b.code, name: b.description, category: .bearings,
                              mounting: "Ø\(b.bore) bore · Ø\(b.od) outside · \(b.width) mm wide", kind: .bearing(b)))
        }
        for stock in DriveStock.allCases {
            let category: Category = switch stock {
            case .washer, .nut: .nuts
            case .screw: .fasteners
            case .rail, .ballScrew: .linear
            case .clip, .key, .hub, .sleeve: .shaft
            case .seal, .oRing: .seals
            case .spring: .shop
            default: .transmission
            }
            let limits: ClosedRange<Double> = stock == .rail ? 30...480 : stock == .ballScrew ? 40...1000 : 1...1000
            items.append(Self(code: stock.rawValue, name: stock.entry.name, category: category, mounting: stock.entry.mounting,
                              kind: .stock(stock), fields: stock.entry.length.map { [length($0, limits)] } ?? []))
        }
        for m in MechanismPart.allCases {
            let category: Category = switch m {
            case .roller: .bearings
            case .hydraulic, .pneumatic: .pneumatic
            case .seal: .seals
            case .pivot, .spacer, .clip: .shaft
            case .compression, .extensionSpring, .torsion: .shop
            default: .transmission
            }
            items.append(Self(code: m.rawValue, name: m.name, category: category, mounting: m.detail, kind: .mechanism(m), fields: m.fields))
        }
        func add(_ code: String, _ title: String, _ category: Category, _ text: String, _ fields: [Field] = []) {
            items.append(Self(code: code, name: title, category: category, mounting: text, kind: .workshop, fields: fields))
        }
        add("T40", "40 × 40 T-slot extrusion", .structural, "8 mm slot · black aluminum · centered along axis", [length(600, 10...6000)])
        add("T20", "20 × 20 T-slot extrusion", .structural, "4 mm slot · black aluminum · centered along axis", [length(300, 10...6000)])
        add("TUBE25", "Square tube", .structural, "25 × 25 mm · 2 mm wall", [length(400, 10...6000)])
        add("ANGLE25", "Equal angle", .structural, "25 × 25 × 3 mm", [length(200, 10...6000)])
        add("BAR25", "Flat bar", .structural, "25 × 5 mm", [length(200, 10...6000)])
        add("CHANNEL30", "U-channel", .structural, "30 × 20 × 2 mm", [length(300, 10...6000)])
        add("CAST100", "Offset swivel caster", .shop, "Ø100 × 32 tire · 128 high · 92 × 72 mounting face at center · wheel below")
        add("FOOT40", "Leveling foot", .shop, "Ø40 × 12 mm pad · M12 stud extends above pad", [length(95, 15...220)])
        add("SLIDE450", "Telescopic drawer slide", .linear, "450 × 13 × 45 mm · travel along local X")
        add("PULL128", "Bridge handle", .shop, "128 mm mounting centers · 150 wide · 30 mm projection")
        add("HINGE80", "Cabinet hinge", .shop, "80 × 40 mm open · 4 mm leaves")
        add("LOCK300", "Folding shelf bracket", .shop, "300 mm projection · 200 mm drop · fixed open pose")
        add("SPLICE120", "Extrusion joining plate", .shop, "120 × 34 × 5 mm · three Ø6.6 bores at 40 mm pitch")
        add("CARD72", "Drawer label holder", .shop, "72 × 22 × 2 mm aluminum surround")
        add("STAND-M3", "PCB standoff", .electronics, "M3 smooth bore · 5.5 mm flats", [length(12, 4...100)])
        add("FAN40", "Panel fan", .electronics, "40 × 40 × 10 mm · four Ø3.5 mounting holes on 32 mm square")
        add("INSERT-M3", "Heat-set insert", .printing, "Ø4.6 brass body · M3 smooth bore", [length(5, 3...15)])
        add("MAG10", "Disc magnet", .printing, "Ø10 mm nickel finish", [length(3, 1...10)])
        return items
    }()
}

/// A shelf stores catalog identifiers only. A recent item is a requested
/// placement preview, including previews the user decided not to apply.
@MainActor
final class StandardPartsShelf: ObservableObject {
    static let shared = StandardPartsShelf()
    private let defaults: UserDefaults
    private let favoritesKey = "MacCad.standardParts.favorites"
    private let recentKey = "MacCad.standardParts.recent"
    @Published private(set) var favorites: Set<String>
    @Published private(set) var recent: [String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Set(defaults.stringArray(forKey: favoritesKey) ?? [])
        recent = defaults.stringArray(forKey: recentKey) ?? []
    }

    func favorite(_ item: StandardPart, value: Bool) {
        if value { favorites.insert(item.code) } else { favorites.remove(item.code) }
        defaults.set(favorites.sorted(), forKey: favoritesKey)
    }

    func remember(_ item: StandardPart?) {
        if let item {
            recent = [item.code] + recent.filter { $0 != item.code }.prefix(23)
        } else { recent = [] }
        defaults.set(recent, forKey: recentKey)
    }

    func items(_ shelf: String) -> [StandardPart] {
        switch shelf {
        case "favorites": return StandardPart.all.filter { favorites.contains($0.code) }
        case "recent": return recent.compactMap { StandardPart.byCode[$0] }
        default: return StandardPart.all
        }
    }
}

extension MacCadMCP {
    static var standardPartsTools: [Tool] {
        [Tool("maccad_standard_parts", "Search the offline Part Library. No document required. Results are paginated by offset and limit (default 40). Supply a code with favorite true or false to update a favorite, or clearRecent true to forget recently previewed parts. House dimensions are nominal. Verify interfaces against supplier drawings.",
              ["query": string, "category": choice(StandardPart.Category.allCases.map(\.rawValue)), "code": string,
               "shelf": choice(["standard", "favorites", "recent"]), "favorite": boolean, "clearRecent": boolean,
               "offset": integer, "limit": integer]),
         tool("insert_standard_part", "Configure a part from standard_parts. Use a listed detail, dimensions overrides in mm or the units shown, centerMM and axis (default Z). Supply preview true to check the part and its placement, then wait for the plan and use apply_plan. Manufacturing models a helical thread where offered. Check actual tolerances and supplier details before purchase.",
              ["revision": integer, "code": string, "finish": choice(StandardPart.Finish.allCases.map(\.rawValue)), "detail": choice(StandardPart.Detail.allCases.map(\.rawValue)),
               "axis": choice(["x", "y", "z"]), "centerMM": xyz, "prefix": string, "preview": boolean,
               "dimensions": ["type": "object", "additionalProperties": number] as Object],
              requiring: ["revision", "code"])]
    }

    func standardParts(_ args: Arguments) throws -> Object {
        let shelf: String = try args.optional("shelf") ?? "standard", query: String = try args.optional("query") ?? ""
        let category = try args.choice("category", as: StandardPart.Category.self)
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 40
        let code = (try args.optional("code") as String?)?.uppercased(), favorite: Bool? = try args.optional("favorite")
        let clear = try args.optional("clearRecent") ?? false
        guard offset >= 0, (1...100).contains(limit), ["standard","favorites","recent"].contains(shelf) else {
            throw MCPFailure("Choose a valid shelf, nonnegative offset and limit from 1 to 100.")
        }
        let store = StandardPartsShelf.shared
        if let favorite {
            guard !clear, let code, let item = StandardPart.byCode[code] else {
                throw MCPFailure("Provide a single catalog code for favorite, separately from clearRecent.")
            }
            store.favorite(item, value: favorite)
        }
        if clear { store.remember(nil) }
        let candidates: [StandardPart]
        if let code {
            let included = shelf == "standard" || (shelf == "favorites" ? store.favorites.contains(code) : store.recent.contains(code))
            candidates = included ? StandardPart.byCode[code].map { [$0] } ?? [] : []
        } else { candidates = store.items(shelf) }
        let rows = StandardPart.matching(candidates, category: category, query: query)
        let items = rows.dropFirst(min(offset, rows.count)).prefix(limit).map { item in
            item.info.merging(["favorite": store.favorites.contains(item.code)]) { _, new in new }
        }
        return ["items": items, "total": rows.count, "offset": offset, "categories": StandardPart.Category.allCases.map(\.rawValue)]
    }

    func insertStandardPart(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let code = (try args.required("code") as String).uppercased()
        guard let item = StandardPart.byCode[code] else {
            throw MCPFailure("Choose a code from standard_parts.")
        }
        let frame = try PartFrame(args)
        let detail = try args.choice("detail", as: StandardPart.Detail.self) ?? .detailed
        let prefix: String = try args.optional("prefix") ?? "part\(doc.part.package.manifest.revision)"
        let inputs: [String: Double] = try args.optional("dimensions") ?? [:]
        let finish = try args.choice("finish", as: StandardPart.Finish.self) ?? .standard
        let recipe = try item.recipe(detail: detail, inputs: inputs, frame: frame, prefix: prefix, finish: finish)
        var report = item.info
        report["dimensions"] = item.defaults.merging(inputs) { _, value in value }
        report["detail"] = detail.rawValue
        report["finish"] = finish.rawValue
        report["parameters"] = recipe.definitions.map(\.name)
        report["centerMM"] = vector(frame.center)
        report["axis"] = vector(frame.axis)
        let result = try checkedInsertion(args, in: doc, recipe: recipe, label: "Insert \(item.description)", report: report)
        if try args.optional("preview") ?? false { StandardPartsShelf.shared.remember(item) }
        return result
    }
}
