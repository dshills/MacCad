import CryptoKit
import Foundation
import MacCadSketch
import simd

public struct PayloadRecord: Codable, Equatable, Sendable {
    public enum Purpose: String, Codable, Sendable { case importedBRep, derivedBRep }
    public let path, sha256: String
    public let lengthBytes: Int
    public let purpose: Purpose
    public let cacheKey: String?

    public init(path: String, bytes: Data) {
        self.path = path; lengthBytes = bytes.count; sha256 = bytes.sha256Hex
        purpose = .importedBRep; cacheKey = nil
    }

    private static let allowedKeys: Set<String> = ["path", "lengthBytes", "sha256", "purpose", "cacheKey"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        path = try o.get("path"); lengthBytes = try o.get("lengthBytes")
        sha256 = try o.get("sha256"); purpose = try o.get("purpose"); cacheKey = try o.getIfPresent("cacheKey")
        guard isWellFormed else { throw SketchError.invalid("Invalid geometry payload record.") }
    }

    public var isWellFormed: Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, components[1].hasSuffix(".brep"),
              components[0] == (purpose == .importedBRep ? "geometry" : "cache"),
              (cacheKey != nil) == (purpose == .derivedBRep),
              lengthBytes > 0, sha256.isLowercaseSHA256Hex else { return false }
        return components[1].dropLast(5).isLowercaseUUID
    }
}

public struct ImportedGeometryBudget: Sendable {
    public static let maximumPayloadBytes = 256 * 1024 * 1024
    static let maximumRequiredBytes = 1024 * 1024 * 1024
    private static let maximumPayloadCount = 10_000

    private var remainingBytes = Self.maximumRequiredBytes
    private var remainingPayloads = Self.maximumPayloadCount

    public init() {}

    public init(payloads: [PayloadRecord]) throws {
        guard payloads.count <= remainingPayloads else { throw Self.payloadCountError }
        remainingPayloads -= payloads.count
        for payload in payloads where payload.purpose == .importedBRep { try reserveBytes(payload.lengthBytes) }
    }

    public mutating func include(bytes: Int) throws {
        guard remainingPayloads > 0 else { throw Self.payloadCountError }
        try reserveBytes(bytes); remainingPayloads -= 1
    }

    private mutating func reserveBytes(_ bytes: Int) throws {
        guard bytes > 0 else { throw SketchError.invalid("An imported geometry payload is empty.") }
        guard bytes <= Self.maximumPayloadBytes else { throw SketchError.invalid("A required payload exceeds 256 MiB.") }
        guard bytes <= remainingBytes else { throw SketchError.invalid("Required geometry exceeds 1 GiB.") }
        remainingBytes -= bytes
    }

    private static var payloadCountError: SketchError { .invalid("A package may declare at most 10,000 payloads.") }
}

public struct FeatureMoveBounds: Equatable, Sendable {
    public let currentIndex: Int
    /// Final zero-based indices after removing the feature from its current position.
    public let allowed: ClosedRange<Int>
    public let lastProducer: CADID?
    public let firstDependent: CADID?
}

public struct ShopDrawingHoleCenter: Codable, Hashable, Sendable {
    public enum Position: Codable, Hashable, Sendable {
        case seed
        case rectangular(row: Int, column: Int)
        case circular(instance: Int)
        case sketchCenter(CADID)

        private enum Kind: String, Codable { case seed, rectangular, circular, sketchCenter }

        fileprivate var isValid: Bool {
            let count = CutPattern.maximumInstances
            let positions = 1...count
            switch self {
            case .seed, .sketchCenter: return true
            case .rectangular(let row, let column):
                return positions.contains(row) && positions.contains(column) && row * column <= count
            case .circular(let instance): return positions.contains(instance)
            }
        }

        private static let seedKeys: Set<String> = ["kind"]
        private static let rectKeys: Set<String> = ["kind", "row", "column"]
        private static let circKeys: Set<String> = ["kind", "instance"]
        private static let sketchKeys: Set<String> = ["kind", "entityId"]

        public init(from decoder: Decoder) throws {
            let o = try decoder.container(keyedBy: WireKey.self)
            switch try o.get("kind") as Kind {
            case .seed: try o.requireKeys(Self.seedKeys); self = .seed
            case .rectangular: try o.requireKeys(Self.rectKeys); self = .rectangular(row: try o.get("row"), column: try o.get("column"))
            case .circular: try o.requireKeys(Self.circKeys); self = .circular(instance: try o.get("instance"))
            case .sketchCenter: try o.requireKeys(Self.sketchKeys); self = .sketchCenter(try o.get("entityId"))
            }
            guard isValid else { throw SketchError.invalid("Invalid drawing hole center position.") }
        }

        public func encode(to encoder: Encoder) throws {
            guard isValid else { throw SketchError.invalid("Invalid drawing hole center position.") }
            var o = encoder.container(keyedBy: WireKey.self)
            switch self {
            case .seed: try o.encode(Kind.seed, forKey: "kind")
            case .rectangular(let row, let column):
                try o.encode(Kind.rectangular, forKey: "kind"); try o.encode(row, forKey: "row"); try o.encode(column, forKey: "column")
            case .circular(let instance): try o.encode(Kind.circular, forKey: "kind"); try o.encode(instance, forKey: "instance")
            case .sketchCenter(let entity): try o.encode(Kind.sketchCenter, forKey: "kind"); try o.encode(entity, forKey: "entityId")
            }
        }
    }

    public struct Copy: Codable, Hashable, Sendable {
        public let featureID: CADID, key: String
        private enum CodingKeys: String, CodingKey { case featureID = "featureId", key }
        public init(featureID: CADID, key: String) { self.featureID = featureID; self.key = key }
        private static let allowedKeys: Set<String> = ["featureId", "key"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            self.init(featureID: try o.get("featureId"), key: try o.get("key"))
            guard key.isProvenanceKey else { throw SketchError.invalid("Invalid drawing hole copy key.") }
        }
    }

    public let featureID: CADID
    public let position: Position
    /// Copy features in source-to-result order.
    public let copies: [Copy]
    private enum CodingKeys: String, CodingKey { case featureID = "featureId", position, copies }
    public init(featureID: CADID, position: Position, copies: [Copy] = []) {
        self.featureID = featureID; self.position = position; self.copies = copies
    }
    private static let allowedKeys: Set<String> = ["featureId", "position", "copies"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(featureID: try o.get("featureId"), position: try o.get("position"), copies: try o.get("copies", default: []))
        try validate()
    }
    public func encode(to encoder: Encoder) throws {
        try validate()
        var o = encoder.container(keyedBy: CodingKeys.self)
        try o.encode(featureID, forKey: .featureID); try o.encode(position, forKey: .position)
        try o.encodeIfNonEmpty(copies, forKey: .copies)
    }

    fileprivate func validate() throws {
        guard position.isValid else { throw SketchError.invalid("Invalid drawing hole center position.") }
        guard copies.allSatisfy({ $0.key.isProvenanceKey }), Set(copies.map(\.featureID)).count == copies.count else {
            throw SketchError.invalid("Invalid drawing hole copy path.")
        }
    }
}

public struct ShopDrawingDimension: Codable, Equatable, Identifiable, Sendable {
    public enum View: String, Codable, CaseIterable, Sendable { case top, front, right }
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case fromLeft, fromRight, fromBottom, fromTop, centerSpacing, horizontalSpacing, verticalSpacing

        public var requiresSecondCenter: Bool {
            switch self {
            case .fromLeft, .fromRight, .fromBottom, .fromTop: false
            case .centerSpacing, .horizontalSpacing, .verticalSpacing: true
            }
        }
    }

    public let id: CADID
    public let view: View
    public let kind: Kind
    public let first: ShopDrawingHoleCenter
    public let second: ShopDrawingHoleCenter?
    public let tolerance: ShopDrawingSettings.DimensionTolerance?

    public init(id: CADID = CADID(), view: View, kind: Kind, first: ShopDrawingHoleCenter,
                second: ShopDrawingHoleCenter? = nil, tolerance: ShopDrawingSettings.DimensionTolerance? = nil) throws {
        try first.validate(); try second?.validate()
        if kind.requiresSecondCenter {
            guard let second, second != first else {
                throw SketchError.invalid("Choose two different hole centers for the spacing dimension.")
            }
        } else if second != nil {
            throw SketchError.invalid("Choose one hole center for the location dimension.")
        }
        self.id = id; self.view = view; self.kind = kind; self.first = first; self.second = second; self.tolerance = tolerance
    }

    private static let allowedKeys: Set<String> = ["id", "view", "kind", "first", "second", "tolerance"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(id: o.get("id"), view: o.get("view"), kind: o.get("kind"),
                      first: o.get("first"), second: o.getPresent("second"), tolerance: o.getPresent("tolerance"))
    }
}

public struct ShopDrawingPocketDimension: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case width, depth
        public var title: String { self == .width ? "Pocket Width" : "Pocket Depth" }
    }

    public let id: CADID
    public let view: ShopDrawingDimension.View
    public let kind: Kind
    public let cutID: CADID
    /// The source sketch segment that identifies a retained rectangular floor edge.
    public let edgeID: CADID?
    public let tolerance: ShopDrawingSettings.DimensionTolerance?

    private enum CodingKeys: String, CodingKey { case id, view, kind, tolerance; case cutID = "cutId", edgeID = "edgeId" }

    public init(id: CADID = CADID(), view: ShopDrawingDimension.View, kind: Kind, cutID: CADID,
                edgeID: CADID? = nil, tolerance: ShopDrawingSettings.DimensionTolerance? = nil) throws {
        guard (kind == .width) == (edgeID != nil) else {
            throw SketchError.invalid(kind == .width ? "Choose a pocket floor edge for the width dimension."
                                                     : "Choose a pocket cut for the depth dimension.")
        }
        self.id = id; self.view = view; self.kind = kind; self.cutID = cutID; self.edgeID = edgeID; self.tolerance = tolerance
    }

    private static let allowedKeys: Set<String> = ["id", "view", "kind", "cutId", "edgeId", "tolerance"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(id: o.get("id"), view: o.get("view"), kind: o.get("kind"),
                      cutID: o.get("cutId"), edgeID: o.getPresent("edgeId"), tolerance: o.getPresent("tolerance"))
    }
}

/// Paper settings only. The drawing always measures the current assembled solids.
public struct AssemblyDrawingSettings: Codable, Equatable, Sendable {
    public enum Quality: String, Codable, CaseIterable, Sendable { case sampled, exact }
    public enum Projection: String, Codable, CaseIterable, Sendable { case firstAngle, thirdAngle }
    // Existing layouts omit these keys and retain sampled third-angle views.
    public var quality: Quality?
    public var projection: Projection?
    public var hiddenEdges: Bool?
    public struct Baseline: Codable, Equatable, Sendable {
        public let revision: UInt64
        public let signatures: [String: String]
        public init(revision: UInt64, signatures: [String: String]) {
            self.revision = revision; self.signatures = signatures
        }
    }
    public var cloudBaseline: Baseline?

    public struct Jog: Codable, Hashable, Sendable {
        public var splitMM, stationMM: Double
        public init(splitMM: Double, stationMM: Double) {
            self.splitMM = splitMM; self.stationMM = stationMM
        }
    }
    public struct BreakRange: Codable, Hashable, Sendable {
        public var lowerMM, upperMM: Double
        public init(lowerMM: Double, upperMM: Double) {
            self.lowerMM = lowerMM; self.upperMM = upperMM
        }
    }
    public struct Alignment: Codable, Hashable, Sendable {
        public var pivotXMM, angleDegrees: Double
        public init(pivotXMM: Double, angleDegrees: Double) {
            self.pivotXMM = pivotXMM; self.angleDegrees = angleDegrees
        }
    }
    public var alignment: Alignment?
    public var jog: Jog?
    public var breakRange: BreakRange?
    public var revolved: Bool?
    public struct Revision: Codable, Equatable, Sendable {
        public var code = "", date = "", author = "", change = ""
        public init() {}
    }

    public enum Dimension: String, CaseIterable, Codable, Sendable {
        case width, depth, height, positionX, positionY, detailWidth, detailHeight
        public var isOverall: Bool { self == .width || self == .depth || self == .height }
    }

    /// Drawing letters identify a section and its optional detail independently of sheet numbers.
    public struct Section: Codable, Equatable, Sendable, Identifiable {
        public static let ids = ["A", "C", "E", "G", "I", "K", "M", "O", "Q", "S", "U", "W", "Y"]
        public let id: String
        public var axis: ShopDrawingSettings.SectionAxis
        public var fraction: Double
        public var stationMM: Double?
        public var alignment: Alignment?
        public var jog: Jog?
        public var breakRange: BreakRange?
        public var revolved: Bool?
        public var detailBodyID: CADID?
        public var offsets: [String: Double]
        public var label: String { "\(id)–\(id)" }
        public var detailID: String {
            Self.ids.firstIndex(of: id).map { String("BDFHJLNPRTVXZ".dropFirst($0).prefix(1)) } ?? "?"
        }

        public init(id: String, axis: ShopDrawingSettings.SectionAxis, fraction: Double = 0.5, stationMM: Double? = nil,
                    alignment: Alignment? = nil, jog: Jog? = nil, breakRange: BreakRange? = nil, revolved: Bool? = nil,
                    detailBodyID: CADID? = nil, offsets: [String: Double] = [:]) {
            self.alignment = alignment; self.jog = jog; self.breakRange = breakRange; self.revolved = revolved
            self.id = id; self.axis = axis; self.fraction = fraction
            self.stationMM = stationMM; self.detailBodyID = detailBodyID; self.offsets = offsets
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(id: values.decode(String.self, forKey: .id),
                          axis: values.decode(ShopDrawingSettings.SectionAxis.self, forKey: .axis),
                          fraction: values.decodeIfPresent(Double.self, forKey: .fraction) ?? 0.5,
                          stationMM: values.decodeIfPresent(Double.self, forKey: .stationMM),
                          alignment: values.decodeIfPresent(Alignment.self, forKey: .alignment),
                          jog: values.decodeIfPresent(Jog.self, forKey: .jog),
                          breakRange: values.decodeIfPresent(BreakRange.self, forKey: .breakRange),
                          revolved: values.decodeIfPresent(Bool.self, forKey: .revolved),
                          detailBodyID: values.decodeIfPresent(CADID.self, forKey: .detailBodyID),
                          offsets: values.decodeIfPresent([String: Double].self, forKey: .offsets) ?? [:])
        }
    }

    public var title = "", organization = "", number = "", drawnBy = "", checkedBy = ""
    public var revisions: [Revision] = []
    public var axis: ShopDrawingSettings.SectionAxis = .y
    public var fraction: Double = 0.5
    public var stationMM: Double?
    public var detailBodyID: CADID?
    /// Signed offsets from the default dimension lane, in paper mm.
    public var offsets: [String: Double] = [:]
    public struct Auxiliary: Codable, Hashable, Sendable {
        public let bodyID: CADID, face: String
        public init(bodyID: CADID, face: String) { self.bodyID = bodyID; self.face = face }
    }
    public struct FacePair: Codable, Hashable, Sendable {
        public let first, second: Auxiliary
        public init(first: Auxiliary, second: Auxiliary) {
            self.first = first; self.second = second
        }
    }
    public var faceDimensions: [FacePair]?
    public var auxiliary: Auxiliary?

    // Keep A–A at the original wire keys so single-cut packages need no migration.
    public var additionalSections: [Section]?
    public var sections: [Section] {
        [Section(id: "A", axis: axis, fraction: fraction, stationMM: stationMM, alignment: alignment, jog: jog, breakRange: breakRange,
                 revolved: revolved, detailBodyID: detailBodyID, offsets: offsets)]
            + (additionalSections ?? [])
    }
    public init() {}

    public func validate() throws {
        if let baseline = cloudBaseline {
            guard baseline.signatures.count <= 2048, baseline.signatures.allSatisfy({ id, signature in
                UUID(uuidString: id) != nil && signature.utf8.count == 64 && signature.allSatisfy(\.isHexDigit)
            }) else { throw SketchError.invalid("Invalid drawing revision baseline.") }
        }
        if let pairs = faceDimensions {
            var references = Set<Set<Auxiliary>>()
            guard pairs.count <= 12 else { throw SketchError.invalid("Use up to twelve face dimensions.") }
            for pair in pairs {
                guard pair.first.bodyID != pair.second.bodyID,
                      [pair.first, pair.second].allSatisfy({ !$0.face.isEmpty && $0.face.utf8.count <= 4096 }),
                      references.insert([pair.first, pair.second]).inserted else {
                    throw SketchError.invalid("Choose a unique pair of planar faces on separate components.")
                }
            }
        }
        if hiddenEdges == true, quality != .exact {
            throw SketchError.invalid("Choose Exact to include hidden edges in the orthographic views.")
        }
        if let auxiliary, auxiliary.face.isEmpty || auxiliary.face.utf8.count > 4096 {
            throw SketchError.invalid("Choose a planar face for the auxiliary view.")
        }
        var letters = Set<String>()
        var revolves = Set<Bool>()
        for section in sections {
            if let a = section.alignment {
                guard a.pivotXMM.isFinite, (1...135).contains(abs(a.angleDegrees)), section.axis == .y,
                      section.jog == nil, section.breakRange == nil, section.revolved != true, section.detailBodyID == nil else {
                    throw SketchError.invalid("Use an XZ section with no detail, jog, break or revolution. Set an angle from ±1° to ±135°.")
                }
            }
            if let span = section.breakRange {
                guard span.lowerMM.isFinite, span.upperMM.isFinite, span.upperMM > span.lowerMM,
                      section.jog == nil, section.detailBodyID == nil else {
                    throw SketchError.invalid("Use increasing break coordinates on a straight section without a detail.")
                }
            }
            if section.revolved == true {
                guard section.jog == nil, revolves.insert(section.axis == .z).inserted else {
                    throw SketchError.invalid("Use one straight revolved cut per locator view. X and Y share the top view.")
                }
            }
            guard Section.ids.contains(section.id), letters.insert(section.id).inserted else {
                throw SketchError.invalid("Give each added section a unique letter from \(Section.ids.dropFirst().joined(separator: ", ")).")
            }
            if let jog = section.jog, !jog.stationMM.isFinite || !jog.splitMM.isFinite {
                throw SketchError.invalid("Enter finite offset section coordinates.")
            }
            if let station = section.stationMM, !station.isFinite {
                throw SketchError.invalid("Enter a finite station in mm.")
            }
            guard (0...1).contains(section.fraction) else {
                throw SketchError.invalid("Section \(section.label) position must be between 0 and 100%.")
            }
            for (key, value) in section.offsets {
                guard let dimension = Dimension(rawValue: key), (-6...6).contains(value),
                      section.id == "A" || !dimension.isOverall else {
                    throw SketchError.invalid("Use ±6 mm or less for offsets. Place overall dimensions in the main layout.")
                }
            }
        }
        func field(_ name: String, _ text: String, _ limit: Int, required: Bool = false) throws {
            if required && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SketchError.invalid("Enter \(name) for each revision.")
            }
            guard text.unicodeScalars.count <= limit, text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
                throw SketchError.invalid("Use one line of up to \(limit) characters for \(name).")
            }
        }
        try field("title", title, 48)
        try field("organization", organization, 40)
        try field("drawing number", number, 24)
        try field("drawn by", drawnBy, 24)
        try field("checked by", checkedBy, 24)
        guard revisions.count <= 100 else { throw SketchError.invalid("Use up to 100 drawing revisions.") }
        var codes = Set<String>()
        for row in revisions {
            try field("a code", row.code, 8, required: true)
            try field("a date", row.date, 16, required: true)
            try field("an author", row.author, 24, required: true)
            try field("a description", row.change, 84, required: true)
            guard codes.insert(row.code.trimmingCharacters(in: .whitespaces).uppercased()).inserted else {
                throw SketchError.invalid("Use a unique code for each drawing revision.")
            }
        }
    }
}

public struct ShopDrawingSettings: Codable, Equatable, Sendable {
    public enum SectionAxis: String, Codable, CaseIterable, Sendable {
        case x, y, z
        public var planeLabel: String { switch self { case .x: "YZ"; case .y: "XZ"; case .z: "XY" } }
        public var index: Int { switch self { case .x: 0; case .y: 1; case .z: 2 } }
    }

    public enum SectionPosition: Equatable, Sendable {
        /// Fraction from the current lower to upper body bound along the section axis.
        case fraction(Double)
        /// Signed world coordinate along the section axis, in millimeters.
        case coordinate(Double)
        /// Signed world coordinate derived from a length expression.
        case coordinateFormula(ParameterFormula)

        public func coordinateValue(using parameters: [String: ParameterValue]) throws -> Double? {
            switch self {
            case .fraction: nil
            case .coordinate(let coordinate): coordinate
            case .coordinateFormula(let formula): try formula.evaluate(as: .length, resolve: parameters.resolve)
            }
        }
    }

    public enum PaperSize: String, Codable, CaseIterable, Sendable {
        case a3 = "A3", a4 = "A4", letter = "Letter", tabloid = "Tabloid"
    }

    public enum PrintScale: String, Codable, CaseIterable, Sendable {
        case automatic, doubleSize = "2:1", actualSize = "1:1", halfSize = "1:2", oneFifth = "1:5", oneTenth = "1:10"
        public var title: String { self == .automatic ? "Automatic" : rawValue }
        public var ratio: Double? {
            switch self {
            case .automatic: nil; case .doubleSize: 2; case .actualSize: 1
            case .halfSize: 0.5; case .oneFifth: 0.2; case .oneTenth: 0.1
            }
        }
    }

    public struct DetailView: Codable, Equatable, Sendable {
        public enum Magnification: Int, Codable, CaseIterable, Sendable { case two = 2, three = 3, four = 4 }
        public let view: ShopDrawingDimension.View
        /// Fractions of the current projected body bounds, measured from the left and bottom.
        public let centerX, centerY: Double
        public let magnification: Magnification

        public init(view: ShopDrawingDimension.View, centerX: Double, centerY: Double, magnification: Magnification) throws {
            guard (0...1).contains(centerX), (0...1).contains(centerY) else {
                throw SketchError.invalid("Set the detail center between 0% and 100% along each view axis.")
            }
            self.view = view; self.centerX = centerX == 0 ? 0 : centerX; self.centerY = centerY == 0 ? 0 : centerY
            self.magnification = magnification
        }

        private static let allowedKeys: Set<String> = ["view", "centerX", "centerY", "magnification"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(view: o.get("view"), centerX: o.get("centerX"), centerY: o.get("centerY"), magnification: o.get("magnification"))
        }
    }

    public struct TitleBlock: Codable, Equatable, Sendable {
        public let partNumber, drawingRevision, material: String
        public init() { partNumber = ""; drawingRevision = ""; material = "" }
        public init(partNumber: String, drawingRevision: String, material: String) throws {
            self.partNumber = try Self.field(partNumber, named: "Part Number", limit: 48)
            self.drawingRevision = try Self.field(drawingRevision, named: "Drawing Revision", limit: 24)
            self.material = try Self.field(material, named: "Material", limit: 96)
        }
        public var isEmpty: Bool { partNumber.isEmpty && drawingRevision.isEmpty && material.isEmpty }
        private static let allowedKeys: Set<String> = ["partNumber", "drawingRevision", "material"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(partNumber: o.get("partNumber", default: ""), drawingRevision: o.get("drawingRevision", default: ""),
                          material: o.get("material", default: ""))
        }
        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: WireKey.self)
            try o.encodeIfNonEmpty(partNumber, forKey: "partNumber")
            try o.encodeIfNonEmpty(drawingRevision, forKey: "drawingRevision")
            try o.encodeIfNonEmpty(material, forKey: "material")
        }
        private static func field(_ text: String, named name: String, limit: Int) throws -> String {
            let normalized = text.trimmingCharacters(in: .whitespaces)
            guard text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil, normalized.unicodeScalars.count <= limit else {
                throw SketchError.invalid("\(name) must be a single line of at most \(limit) characters.")
            }
            return normalized
        }
    }

    public struct DimensionTolerance: Codable, Equatable, Sendable {
        /// Positive deviation magnitudes in millimeters. Lower is subtracted from the nominal size.
        public let upper, lower: Double
        public init(upper: Double, lower: Double) throws {
            let range = 0...ModelLimits.signedOffset.upperBound
            guard range.contains(upper), range.contains(lower) else {
                throw SketchError.invalid("Enter tolerance magnitudes from 0 to 100,000 mm.")
            }
            self.upper = upper == 0 ? 0 : upper; self.lower = lower == 0 ? 0 : lower
        }
        private static let allowedKeys: Set<String> = ["upper", "lower"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(upper: o.get("upper"), lower: o.get("lower"))
        }
    }

    /// A feature-control frame or finish is tied to a persistent circular edge,
    /// independent of the station number shown on a particular drawing revision.
    public struct RimCallout: Codable, Equatable, Sendable {
        public enum Control: String, Codable, CaseIterable, Sendable {
            case circularity, circularRunout
        }

        public let datum, relativeTo: String?
        public let control: Control?
        public let toleranceMM, raMicrometers: Double?

        public init(datum: String? = nil, control: Control? = nil, toleranceMM: Double? = nil,
                    relativeTo: String? = nil, raMicrometers: Double? = nil) throws {
            for letter in [datum, relativeTo].compactMap({ $0 }) {
                guard letter.utf8.count == 1, let code = letter.utf8.first, (65...90).contains(code) else {
                    throw SketchError.invalid("Use one uppercase letter A through Z for a datum.")
                }
            }
            guard datum != nil || control != nil || raMicrometers != nil else {
                throw SketchError.invalid("Add a datum, geometric control or surface finish.")
            }
            guard (control == nil) == (toleranceMM == nil) else {
                throw SketchError.invalid("Choose a geometric control and enter its tolerance together.")
            }
            if let toleranceMM, !(0.000001...100_000).contains(toleranceMM) {
                throw SketchError.invalid("Enter a geometric tolerance from 0.000001 to 100,000 mm.")
            }
            if let raMicrometers, !(0.000001...100_000).contains(raMicrometers) {
                throw SketchError.invalid("Enter Ra from 0.000001 to 100,000 µm.")
            }
            guard (control == .circularRunout) == (relativeTo != nil), relativeTo == nil || relativeTo != datum else {
                throw SketchError.invalid("Only circular runout uses a reference datum. Select a different rim as that datum.")
            }
            self.datum = datum; self.control = control; self.toleranceMM = toleranceMM
            self.relativeTo = relativeTo; self.raMicrometers = raMicrometers
        }

        private static let allowedKeys: Set<String> = ["datum", "control", "toleranceMM", "relativeTo", "raMicrometers"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(datum: o.getPresent("datum"), control: o.getPresent("control"),
                          toleranceMM: o.getPresent("toleranceMM"), relativeTo: o.getPresent("relativeTo"),
                          raMicrometers: o.getPresent("raMicrometers"))
        }

        public static func validate(_ values: [String: Self]) throws {
            guard values.count <= 64, values.keys.allSatisfy({ $0.isProvenanceKey }) else {
                throw SketchError.invalid("Use up to 64 callouts on referenced rims.")
            }
            let letters = values.values.compactMap(\.datum)
            guard Set(letters).count == letters.count else {
                throw SketchError.invalid("Each datum letter must identify a single rim.")
            }
            guard Set(values.values.compactMap(\.relativeTo)).isSubset(of: Set(letters)) else {
                throw SketchError.invalid("Assign the referenced datum letter to another rim.")
            }
        }
    }

    public struct OverallTolerances: Codable, Equatable, Sendable {
        public var x, y, z: DimensionTolerance?
        public init(x: DimensionTolerance? = nil, y: DimensionTolerance? = nil, z: DimensionTolerance? = nil) {
            self.x = x; self.y = y; self.z = z
        }
        public var isEmpty: Bool { x == nil && y == nil && z == nil }
        public subscript(axis: SectionAxis) -> DimensionTolerance? {
            get { switch axis { case .x: x; case .y: y; case .z: z } }
            set { switch axis { case .x: x = newValue; case .y: y = newValue; case .z: z = newValue } }
        }
        private static let allowedKeys: Set<String> = ["x", "y", "z"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(x: o.getPresent("x"), y: o.getPresent("y"), z: o.getPresent("z"))
        }
    }

    public static let sectionRange = 0.01...0.99, sectionCoordinateRange = ModelLimits.signedOffset
    public static let maximumCount = 16, maximumDimensionCount = 8, maximumPocketDimensionCount = 8

    public let bodyID: CADID
    public fileprivate(set) var sectionPosition: SectionPosition
    public let sectionAxis: SectionAxis
    public let sectionReversed, centerMarks, boltCircles, holeDimensionGuides, hiddenEdges, isometricView, shaftDimensions: Bool
    public struct HoleTable: Codable, Equatable, Sendable {
        public enum Datum: String, Codable, CaseIterable, Sendable {
            case lowerLeft, lowerRight, upperLeft, upperRight, center, hole
        }
        public enum Order: String, Codable, CaseIterable, Sendable { case tag, xThenY, yThenX, diameter }
        public enum Ordinates: String, Codable, CaseIterable, Sendable { case x, y, both }
        public let ordinates: Ordinates?
        public let view: ShopDrawingDimension.View
        public let datum: Datum
        public let reference: ShopDrawingHoleCenter?
        public let order: Order
        /// Slot + 1 is the permanent H-number. Retain hidden slots so their tags cannot be reused.
        public let anchors: [ShopDrawingHoleCenter]

        public init(view: ShopDrawingDimension.View, datum: Datum = .lowerLeft,
                    reference: ShopDrawingHoleCenter? = nil, order: Order = .tag,
                    anchors: [ShopDrawingHoleCenter] = [], ordinates: Ordinates? = nil) throws {
            guard (datum == .hole) == (reference != nil) else {
                throw SketchError.invalid("Provide a reference center only for a hole datum.")
            }
            guard anchors.count <= 9999, Set(anchors).count == anchors.count else {
                throw SketchError.invalid("A hole table can have up to 9,999 distinct tags.")
            }
            try reference?.validate()
            for anchor in anchors { try anchor.validate() }
            self.view = view
            self.datum = datum
            self.reference = reference
            self.order = order
            self.anchors = anchors
            self.ordinates = ordinates
        }

        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: ["view", "datum", "reference", "order", "anchors", "ordinates"])
            try self.init(view: o.get("view"), datum: o.get("datum", default: .lowerLeft),
                          reference: o.getPresent("reference"), order: o.get("order", default: .tag),
                          anchors: o.get("anchors", default: []), ordinates: o.getPresent("ordinates"))
        }
    }

    public let holeTable: HoleTable?
    public let turningAxis: SectionAxis?
    /// Deviations keyed by a persistent circular edge reference, independent of station order.
    public let turningTolerances: [String: DimensionTolerance]
    public let rimCallouts: [String: RimCallout]
    public let detailView: DetailView?
    public let paperSize: PaperSize
    public let printScale: PrintScale
    public let dimensions: [ShopDrawingDimension]
    public let pocketDimensions: [ShopDrawingPocketDimension]
    public let titleBlock: TitleBlock
    public let overallTolerances: OverallTolerances

    private enum CodingKeys: String, CodingKey {
        case bodyID = "bodyId"
        case sectionFraction, sectionCoordinate, sectionFormula, sectionAxis, sectionReversed
        case centerMarks, boltCircles, holeDimensionGuides, paperSize, printScale, dimensions
        case shaftDimensions, rimCallouts
        case hiddenEdges, isometricView, turningAxis, holeTable, turningTolerances, titleBlock, overallTolerances, detailView, pocketDimensions
    }

    public init(bodyID: CADID, sectionFraction: Double = 0.5, sectionAxis: SectionAxis = .z,
                sectionReversed: Bool = false, centerMarks: Bool = false, boltCircles: Bool = false, holeDimensionGuides: Bool = false,
                hiddenEdges: Bool = false, isometricView: Bool = false, turningAxis: SectionAxis? = nil, holeTable: HoleTable? = nil,
                turningTolerances: [String: DimensionTolerance] = [:], shaftDimensions: Bool = false,
                rimCallouts: [String: RimCallout] = [:], paperSize: PaperSize = .a3, printScale: PrintScale = .automatic,
                dimensions: [ShopDrawingDimension] = [], titleBlock: TitleBlock = .init(),
                overallTolerances: OverallTolerances = .init(), detailView: DetailView? = nil,
                pocketDimensions: [ShopDrawingPocketDimension] = []) throws {
        try self.init(bodyID: bodyID, sectionPosition: .fraction(sectionFraction), sectionAxis: sectionAxis,
                      sectionReversed: sectionReversed, centerMarks: centerMarks, boltCircles: boltCircles,
                      holeDimensionGuides: holeDimensionGuides, hiddenEdges: hiddenEdges,
                      isometricView: isometricView, turningAxis: turningAxis, holeTable: holeTable, turningTolerances: turningTolerances,
                      shaftDimensions: shaftDimensions, rimCallouts: rimCallouts,
                      paperSize: paperSize, printScale: printScale, dimensions: dimensions, titleBlock: titleBlock,
                      overallTolerances: overallTolerances, detailView: detailView, pocketDimensions: pocketDimensions)
    }

    public init(bodyID: CADID, sectionPosition: SectionPosition, sectionAxis: SectionAxis = .z,
                sectionReversed: Bool = false, centerMarks: Bool = false, boltCircles: Bool = false, holeDimensionGuides: Bool = false,
                hiddenEdges: Bool = false, isometricView: Bool = false, turningAxis: SectionAxis? = nil, holeTable: HoleTable? = nil,
                turningTolerances: [String: DimensionTolerance] = [:], shaftDimensions: Bool = false,
                rimCallouts: [String: RimCallout] = [:], paperSize: PaperSize = .a3, printScale: PrintScale = .automatic,
                dimensions: [ShopDrawingDimension] = [], titleBlock: TitleBlock = .init(),
                overallTolerances: OverallTolerances = .init(), detailView: DetailView? = nil,
                pocketDimensions: [ShopDrawingPocketDimension] = []) throws {
        switch sectionPosition {
        case .fraction(let fraction):
            guard Self.sectionRange.contains(fraction) else {
                throw SketchError.invalid("Set the section position between 1% and 99% of the body along its cutting axis.")
            }
        case .coordinate(let coordinate):
            guard Self.sectionCoordinateRange.contains(coordinate) else {
                throw SketchError.invalid("Set the world section coordinate between −100,000 and 100,000 mm.")
            }
        case .coordinateFormula(let formula):
            // Check syntax without requiring a drawing's referenced parameters to be present.
            _ = try formula.references()
        }
        guard dimensions.count <= Self.maximumDimensionCount else {
            throw SketchError.invalid("A drawing can store up to \(Self.maximumDimensionCount) hole dimensions.")
        }
        let holeDimensionIDs = Set(dimensions.map(\.id))
        guard holeDimensionIDs.count == dimensions.count else {
            throw SketchError.invalid("A drawing cannot repeat a hole dimension identity.")
        }
        guard pocketDimensions.count <= Self.maximumPocketDimensionCount else {
            throw SketchError.invalid("A drawing can store up to \(Self.maximumPocketDimensionCount) pocket dimensions.")
        }
        let pocketDimensionIDs = Set(pocketDimensions.map(\.id))
        guard pocketDimensionIDs.count == pocketDimensions.count, holeDimensionIDs.isDisjoint(with: pocketDimensionIDs) else {
            throw SketchError.invalid("A drawing cannot repeat a pocket dimension identity.")
        }
        guard turningTolerances.count <= 64, turningTolerances.keys.allSatisfy({ $0.isProvenanceKey }) else {
            throw SketchError.invalid("A drawing can tolerance up to 64 turned diameters with valid edge references.")
        }
        try RimCallout.validate(rimCallouts)
        self.bodyID = bodyID; self.sectionPosition = sectionPosition; self.sectionAxis = sectionAxis
        self.sectionReversed = sectionReversed; self.centerMarks = centerMarks; self.boltCircles = boltCircles
        self.holeDimensionGuides = holeDimensionGuides; self.hiddenEdges = hiddenEdges; self.isometricView = isometricView
        self.rimCallouts = rimCallouts; self.shaftDimensions = shaftDimensions; self.turningAxis = turningAxis
        self.holeTable = holeTable
        self.turningTolerances = turningTolerances; self.detailView = detailView; self.paperSize = paperSize
        self.printScale = printScale; self.dimensions = dimensions; self.pocketDimensions = pocketDimensions
        self.titleBlock = titleBlock; self.overallTolerances = overallTolerances
    }

    private static let allowedKeys: Set<String> = [
        "bodyId", "sectionFraction", "sectionCoordinate", "sectionFormula", "sectionAxis", "sectionReversed",
        "centerMarks", "boltCircles", "holeDimensionGuides", "hiddenEdges", "isometricView", "turningAxis", "holeTable",
        "turningTolerances", "shaftDimensions", "rimCallouts", "paperSize", "printScale", "dimensions",
        "titleBlock", "overallTolerances", "detailView", "pocketDimensions"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        let fraction: Double? = try o.getPresent("sectionFraction")
        let coordinate: Double? = try o.getPresent("sectionCoordinate")
        let formula: ParameterFormula? = try o.getPresent("sectionFormula")
        let sectionPosition: SectionPosition
        switch (fraction, coordinate, formula) {
        case (.some(let v), nil, nil): sectionPosition = .fraction(v)
        case (nil, .some(let v), nil): sectionPosition = .coordinate(v)
        case (nil, nil, .some(let v)): sectionPosition = .coordinateFormula(v)
        default: throw SketchError.invalid("The drawing layout must store exactly one section position.")
        }
        try self.init(bodyID: o.get("bodyId"), sectionPosition: sectionPosition,
                      sectionAxis: o.get("sectionAxis", default: .z), sectionReversed: o.get("sectionReversed", default: false),
                      centerMarks: o.get("centerMarks", default: false), boltCircles: o.get("boltCircles", default: false),
                      holeDimensionGuides: o.get("holeDimensionGuides", default: false), hiddenEdges: o.get("hiddenEdges", default: false),
                      isometricView: o.get("isometricView", default: false), turningAxis: o.getPresent("turningAxis"),
                      holeTable: o.getPresent("holeTable"),
                      turningTolerances: o.get("turningTolerances", default: [:]), shaftDimensions: o.get("shaftDimensions", default: false),
                      rimCallouts: o.get("rimCallouts", default: [:]), paperSize: o.get("paperSize", default: .a3),
                      printScale: o.get("printScale", default: .automatic), dimensions: o.get("dimensions", default: []),
                      titleBlock: o.get("titleBlock", default: .init()), overallTolerances: o.get("overallTolerances", default: .init()),
                      detailView: o.getPresent("detailView"), pocketDimensions: o.get("pocketDimensions", default: []))
    }

    public func encode(to encoder: Encoder) throws {
        var o = encoder.container(keyedBy: CodingKeys.self)
        try o.encode(bodyID, forKey: .bodyID)
        switch sectionPosition {
        case .fraction(let value): try o.encode(value, forKey: .sectionFraction)
        case .coordinate(let value): try o.encode(value, forKey: .sectionCoordinate)
        case .coordinateFormula(let formula): try o.encode(formula, forKey: .sectionFormula)
        }
        try o.encodeIfNotDefault(sectionAxis, default: .z, forKey: .sectionAxis)
        try o.encodeIfTrue(sectionReversed, forKey: .sectionReversed); try o.encodeIfTrue(centerMarks, forKey: .centerMarks)
        try o.encodeIfTrue(boltCircles, forKey: .boltCircles); try o.encodeIfTrue(holeDimensionGuides, forKey: .holeDimensionGuides)
        try o.encodeIfTrue(hiddenEdges, forKey: .hiddenEdges); try o.encodeIfTrue(isometricView, forKey: .isometricView)
        try o.encodeIfTrue(shaftDimensions, forKey: .shaftDimensions)
        try o.encodeIfNonEmpty(rimCallouts, forKey: .rimCallouts); try o.encodeIfPresent(turningAxis, forKey: .turningAxis)
        try o.encodeIfPresent(holeTable, forKey: .holeTable)
        try o.encodeIfNonEmpty(turningTolerances, forKey: .turningTolerances)
        try o.encodeIfNotDefault(paperSize, default: .a3, forKey: .paperSize)
        try o.encodeIfNotDefault(printScale, default: .automatic, forKey: .printScale)
        try o.encodeIfNonEmpty(dimensions, forKey: .dimensions); try o.encodeIfNonEmpty(pocketDimensions, forKey: .pocketDimensions)
        if !titleBlock.isEmpty { try o.encode(titleBlock, forKey: .titleBlock) }
        if !overallTolerances.isEmpty { try o.encode(overallTolerances, forKey: .overallTolerances) }
        try o.encodeIfPresent(detailView, forKey: .detailView)
    }
}

/// Named, display-only displacements of bodies in a part document.
public struct ExplodedViewLayout: Codable, Hashable, Sendable {
    public struct Group: Identifiable, Codable, Hashable, Sendable {
        public static let maximumNameLength = 64
        public static let distanceRange = 0.0...100_000.0

        public let id: CADID
        public let name: String
        public let bodyIDs: [CADID]
        public let direction: SIMD3<Double>
        public let distance: Double

        public init(id: CADID = CADID(), name: String, bodyIDs: [CADID],
                    direction: SIMD3<Double>, distance: Double) throws {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            let invalid = CharacterSet.controlCharacters.union(.newlines)
            guard (1...Self.maximumNameLength).contains(trimmed.unicodeScalars.count),
                  name.rangeOfCharacter(from: invalid) == nil else {
                throw SketchError.invalid("Enter a group name from 1 to \(Self.maximumNameLength) characters.")
            }
            guard !bodyIDs.isEmpty, bodyIDs.count <= ExplodedViewLayout.maximumBodyCount,
                  Set(bodyIDs).count == bodyIDs.count else {
                throw SketchError.invalid("Choose distinct bodies for the exploded group.")
            }
            guard direction.x.isFinite, direction.y.isFinite, direction.z.isFinite, direction != .zero else {
                throw SketchError.invalid("Enter a finite, nonzero direction for the exploded group.")
            }
            guard Self.distanceRange.contains(distance) else {
                throw SketchError.invalid("Enter an exploded distance from 0 to 100,000 mm.")
            }
            self.id = id; self.name = trimmed; self.bodyIDs = bodyIDs
            self.direction = direction; self.distance = distance == 0 ? 0 : distance
        }

        public var offset: SIMD3<Double> {
            // Scale before taking the length so even very large or small finite values normalize.
            let largest = max(abs(direction.x), abs(direction.y), abs(direction.z))
            let scaled = direction / largest
            let length = hypot(hypot(scaled.x, scaled.y), scaled.z)
            return scaled * (distance / length)
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, direction, distance
            case bodyIDs = "bodyIds"
        }

        private static let allowedKeys: Set<String> = ["id", "name", "bodyIds", "direction", "distance"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            let dir = try o.getVector3("direction", message: "An exploded direction requires three coordinates.")
            try self.init(id: o.get("id"), name: o.get("name"), bodyIDs: o.get("bodyIds"), direction: dir, distance: o.get("distance"))
        }

        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: CodingKeys.self)
            try o.encode(id, forKey: .id); try o.encode(name, forKey: .name); try o.encode(bodyIDs, forKey: .bodyIDs)
            try o.encode([direction.x, direction.y, direction.z], forKey: .direction); try o.encode(distance, forKey: .distance)
        }
    }

    public static let maximumGroups = 64
    public static let maximumBodyCount = GeometryService.maximumAssemblyBodyCount
    public let groups: [Group]

    public init(groups: [Group]) throws {
        guard groups.count <= Self.maximumGroups,
              groups.reduce(0, { $0 + $1.bodyIDs.count }) <= Self.maximumBodyCount else {
            throw SketchError.invalid("An exploded view supports up to \(Self.maximumGroups) groups and \(Self.maximumBodyCount) assigned bodies.")
        }
        guard Set(groups.map(\.id)).count == groups.count else { throw SketchError.invalid("Explosion group identities must be distinct.") }
        var assigned: Set<CADID> = []
        for group in groups {
            guard group.bodyIDs.allSatisfy({ assigned.insert($0).inserted }) else {
                throw SketchError.invalid("A body can belong to only one exploded group.")
            }
        }
        self.groups = groups
    }

    public var offsets: [CADID: SIMD3<Double>] {
        Dictionary(uniqueKeysWithValues: groups.flatMap { group in
            let offset = group.offset
            return group.bodyIDs.map { ($0, offset) }
        })
    }

    private static let allowedKeys: Set<String> = ["groups"]
    public init(from decoder: Decoder) throws {
        try self.init(groups: decoder.wireContainer(requiring: Self.allowedKeys).get("groups"))
    }
}

public struct ComponentPlacement: Codable, Equatable, Sendable {
    public static let translationRange = ModelLimits.signedOffset
    public static let rotationRange = ModelLimits.signedFullTurn
    public let translation: SIMD3<Double>, rotation: SIMD3<Double>
    public init(translation: SIMD3<Double> = .zero, rotation: SIMD3<Double> = .zero) {
        self.translation = translation; self.rotation = rotation
    }
    public static let identity = Self()
    private static let allowedKeys: Set<String> = ["translation", "rotation"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        self.init(translation: try o.get("translation"), rotation: try o.get("rotation"))
        try validate()
    }

    public func validate() throws {
        for axis in 0..<3 {
            try requireInRange(translation[axis], Self.translationRange,
                               "Enter a position from −100,000 to 100,000 mm.", fields: .translation(axis))
            try requireInRange(rotation[axis], Self.rotationRange,
                               "Enter a rotation from −360° to 360°.", fields: .rotation(axis))
        }
    }

    public var rigidPose: AssemblyRigidPose {
        let x = simd_quatd(angle: rotation.x.remainder(dividingBy: 2 * .pi), axis: SIMD3(1, 0, 0))
        let y = simd_quatd(angle: rotation.y.remainder(dividingBy: 2 * .pi), axis: SIMD3(0, 1, 0))
        let z = simd_quatd(angle: rotation.z.remainder(dividingBy: 2 * .pi), axis: SIMD3(0, 0, 1))
        return AssemblyRigidPose(rotation: simd_normalize(z * y * x), translation: translation)
    }
}

public struct PartComponent: Identifiable, Codable, Equatable, Sendable {
    public static let maximumCount = 10_000
    public static let rootName = "Root"
    public let id: CADID
    public var name: String
    public var placement: ComponentPlacement?
    /// Top-level components live in world space. Root owns ungrouped geometry only.
    public var parentID: CADID?
    public enum Mode: String, Codable, Sendable { case rigid, flexible }
    public var mode: Mode?

    public init(id: CADID = CADID(), name: String, placement: ComponentPlacement? = nil,
                parentID: CADID? = nil, mode: Mode? = nil) {
        self.parentID = parentID; self.mode = mode
        self.id = id; self.name = name; self.placement = placement
    }

    private static let allowedKeys: Set<String> = ["id", "name", "placement", "parentID", "mode"]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        id = try o.get("id"); name = try o.get("name"); placement = try o.getPresent("placement")
        parentID = try o.getPresent("parentID"); mode = try o.getPresent("mode")
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func validatedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(trimmed.unicodeScalars.count), trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw SketchError.invalid("Enter a component name with 1 to 128 characters.")
        }
        return trimmed
    }
}

/// An index over world-space occurrences. Building from roots keeps file order
/// independent of parenting, without recursing on untrusted package data.
public struct ComponentHierarchy {
    public struct Node {
        public let component: PartComponent
        public let depth: Int
        public let rigidAncestor: CADID?
    }
    public let records: [CADID: PartComponent]
    public let children: [CADID: [CADID]]
    public let ordered: [Node]

    init(_ components: [PartComponent]) {
        let members = components.dropFirst()
        records = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next: [CADID: [CADID]] = [:]
        var stack: [Node] = []
        for record in members {
            if let parent = record.parentID { next[parent, default: []].append(record.id) }
            else { stack.append(Node(component: record, depth: 0, rigidAncestor: nil)) }
        }
        children = next
        stack.reverse()
        var rows: [Node] = [], seen = Set<CADID>()
        while let node = stack.popLast() {
            let record = node.component
            guard seen.insert(record.id).inserted else { continue }
            rows.append(node)
            let rigid = node.rigidAncestor ?? (record.mode == .rigid ? record.id : nil)
            for id in (next[record.id] ?? []).reversed() {
                if let child = records[id] { stack.append(Node(component: child, depth: node.depth + 1, rigidAncestor: rigid)) }
            }
        }
        ordered = rows
    }

    public func branch(_ id: CADID?) -> Set<CADID?> {
        guard let id else { return [nil] }
        var result: Set<CADID?> = [], pending = [id]
        while let next = pending.popLast() {
            if result.insert(next).inserted { pending.append(contentsOf: children[next] ?? []) }
        }
        return result
    }

    private func parentPose(_ id: CADID) -> AssemblyRigidPose {
        records[id]?.parentID.flatMap { records[$0]?.placement }?.rigidPose ?? .identity
    }
    public func localPlacement(_ id: CADID) -> ComponentPlacement {
        let world = records[id]?.placement ?? .identity, parent = parentPose(id)
        return parent.isIdentity ? world : parent.inverse.composed(with: world.rigidPose).componentPlacement
    }
    public func worldPlacement(_ id: CADID, local: ComponentPlacement) -> ComponentPlacement {
        let parent = parentPose(id)
        return parent.isIdentity ? local : parent.composed(with: local.rigidPose).componentPlacement
    }
}

extension AssemblyRigidPose {
    var componentPlacement: ComponentPlacement { .init(translation: translation, rotation: editableTransform.rotation) }
}

extension PartManifest {
    public var componentHierarchy: ComponentHierarchy { ComponentHierarchy(components) }

    /// Keep absolute placements on disk for existing evaluators. Apply the same
    /// world delta to every descendant so each local transform is preserved.
    mutating func relocateComponent(at index: Int, to placement: ComponentPlacement) throws {
        var records = components
        let record = records[index], group = componentHierarchy.branch(index == 0 ? nil : record.id)
        let delta = placement.rigidPose.composed(with: (record.placement ?? .identity).rigidPose.inverse)
        for i in records.indices where i == index || group.contains(records[i].id) {
            let next = i == index ? placement : delta.composed(with: (records[i].placement ?? .identity).rigidPose).componentPlacement
            try next.validate()
            records[i].placement = next == .identity ? nil : next
        }
        components = records
    }
}

/// An authored dimensional specification. Store persistent topology and deviations,
/// never tessellation ordinals, measurements, or a nominal captured before a rebuild.
public struct ManufacturingDefinition: Identifiable, Equatable, Codable, Sendable {
    public enum Control: String, Codable, CaseIterable, Sendable {
        case position, perpendicularity, circularRunout, parallelism
    }
    public enum Condition: String, Codable, CaseIterable, Sendable {
        case regardless, hole, shaft
    }

    public let id, bodyID: CADID
    public let name, rim: String
    public let datums: [String]
    public let control: Control
    public let condition: Condition
    public let toleranceMM, raMicrometers: Double
    public let deviationsMM: SIMD2<Double>

    public init(id: CADID = CADID(), bodyID: CADID, name: String, rim: String, datums: [String],
                control: Control, condition: Condition, toleranceMM: Double,
                deviationsMM: SIMD2<Double>, raMicrometers: Double) throws {
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines), (1...64).contains(name.unicodeScalars.count),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw SketchError.invalid("Enter a definition name with 1 to 64 characters.")
        }
        guard datums.isEmpty || datums.count == 3, Set(datums + [rim]).count == datums.count + 1,
              (datums + [rim]).allSatisfy({ (1...4096).contains($0.utf8.count) }) else {
            throw SketchError.invalid("Choose a full rim and, optionally, three distinct datum references.")
        }
        guard (0.000001...1000).contains(toleranceMM), (0.001...1000).contains(raMicrometers),
              (-1000...0).contains(deviationsMM.x), (0...1000).contains(deviationsMM.y), deviationsMM.x < deviationsMM.y else {
            throw SketchError.invalid("Use positive tolerance and Ra and ordered size deviations spanning zero.")
        }
        guard condition == .regardless || control == .position || control == .perpendicularity else {
            throw SketchError.invalid("Use maximum material condition with position or perpendicularity.")
        }
        self.id = id; self.bodyID = bodyID; self.name = name; self.rim = rim; self.datums = datums
        self.control = control; self.condition = condition; self.toleranceMM = toleranceMM
        self.deviationsMM = deviationsMM; self.raMicrometers = raMicrometers
    }

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: ["id", "bodyID", "name", "rim", "datums", "control",
                                                      "condition", "toleranceMM", "raMicrometers", "deviationsMM"])
        try self.init(id: o.get("id"), bodyID: o.get("bodyID"), name: o.get("name"), rim: o.get("rim"),
                      datums: o.get("datums"), control: o.get("control"), condition: o.get("condition"),
                      toleranceMM: o.get("toleranceMM"), deviationsMM: o.get("deviationsMM"),
                      raMicrometers: o.get("raMicrometers"))
    }
}

public struct PartManifest: Codable, Equatable, Sendable {
    public static let maximumManifestBytes = 32 * 1024 * 1024
    public private(set) var schemaVersion = 1
    public private(set) var documentId: CADID
    public var revision: UInt64
    public var displayLengthUnit: LengthUnit
    public var features: [Feature]
    private var savedComponents: [PartComponent]?
    public var components: [PartComponent] {
        get { savedComponents ?? [] }
        set { savedComponents = newValue.isEmpty ? nil : newValue }
    }
    public private(set) var parameters: [DocumentParameter]?
    private var savedParameterIdentities: [String: CADID]?
    private var savedLockedParameterIDs: [CADID]?
    private var savedConfigurationRules: [ConfigurationRule]?
    public var configurationRules: [ConfigurationRule] { savedConfigurationRules ?? [] }
    private var savedConfigurations: [ModelConfiguration]?
    public var configurations: [ModelConfiguration] { savedConfigurations ?? [] }
    public var bodies: [BodyRecord]
    public var sketchVisibility: [String: Bool]
    public var payloads: [PayloadRecord]
    public var writtenWithOCCT: String
    public internal(set) var assemblyDrawing: AssemblyDrawingSettings?
    private var drawingLayouts: [ShopDrawingSettings]?
    public var shopDrawings: [ShopDrawingSettings] { drawingLayouts ?? [] }
    private var cameraViews: [SavedCameraView]?
    public var savedCameraViews: [SavedCameraView] { cameraViews ?? [] }
    public var scanStudy: ScanStudy?
    private var storedPhotos: [PhotoReference]?
    private var storedMeasurements: [PhotoMeasurement]?
    public var photoReferences: [PhotoReference] { storedPhotos ?? [] }
    public var photoMeasurements: [PhotoMeasurement] { storedMeasurements ?? [] }
    public internal(set) var motorDrive: MotorDrive?
    var savedDefinitions: [ManufacturingDefinition]?
    public var manufacturingDefinitions: [ManufacturingDefinition] { savedDefinitions ?? [] }
    public private(set) var scriptRecipe: ScriptRecipe?
    public internal(set) var workshop: WorkshopBrief?
    public internal(set) var designRequirements: SavedDesignChecks?
    public internal(set) var toleranceStudies: [String: AxialToleranceStudy]?
    public internal(set) var interferenceDecisions: [InterferenceDecision]?
    var savedDimensionLinks: [DimensionLink]?
    private var explodedLayout: ExplodedViewLayout?
    public var mechanism: AssemblyMechanism?
    public var suspension: SuspensionStudy?
    public var compoundMotion: CompoundMotion?
    public var robotCell: RobotCell?
    public var factory: FactoryProgram?
    public var flexibleComponents: [FlexibleComponent]?
    private var savedAssemblyJoints: [AssemblyJoint]?
    public var assemblyJoints: [AssemblyJoint] { savedAssemblyJoints ?? [] }
    private var savedScrewDrives: [ScrewDrive]?
    public var screwDrives: [ScrewDrive] { savedScrewDrives ?? [] }
    public var assemblyConfiguration: AssemblyConfiguration { .init(joints: assemblyJoints, drives: screwDrives) }
    public var explodedView: ExplodedViewLayout? {
        get { explodedLayout }
        set { explodedLayout = newValue?.groups.isEmpty == false ? newValue : nil }
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, documentId, revision, displayLengthUnit, features, parameters
        case bodies, sketchVisibility, payloads, writtenWithOCCT
        case assemblyDrawing
        case drawingLayouts = "shopDrawings"
        case cameraViews = "savedCameraViews"
        case scanStudy
        case storedPhotos = "photoReferences", storedMeasurements = "photoMeasurements"
        case savedDefinitions = "manufacturingDefinitions"
        case motorDrive, scriptRecipe, workshop, designRequirements, interferenceDecisions, toleranceStudies
        case savedDimensionLinks = "dimensionLinks"
        case explodedLayout = "explodedView"
        case mechanism, suspension, compoundMotion, robotCell, factory, flexibleComponents
        case savedAssemblyJoints = "assemblyJoints"
        case savedScrewDrives = "screwDrives"
        case savedParameterIdentities = "parameterIdentities"
        case savedLockedParameterIDs = "lockedParameterIds"
        case savedConfigurationRules = "configurationRules"
        case savedConfigurations = "configurations"
        case savedComponents = "components"
    }

    public init(occt: String, documentId: CADID = CADID()) {
        self.documentId = documentId; revision = 0; displayLengthUnit = .mm
        features = []; parameters = nil; bodies = []; sketchVisibility = [:]; payloads = []; writtenWithOCCT = occt
        savedComponents = nil
        savedParameterIdentities = nil; savedLockedParameterIDs = nil; savedConfigurations = nil
        drawingLayouts = nil; cameraViews = nil; explodedLayout = nil; savedAssemblyJoints = nil; savedScrewDrives = nil
    }

    public mutating func reidentify(_ id: CADID) { documentId = id }

    public func componentPlacement(_ componentID: CADID?) -> ComponentPlacement {
        if let componentID { return components.first(where: { $0.id == componentID })?.placement ?? .identity }
        return components.first?.placement ?? .identity
    }

    public func componentPlacement(forBody id: CADID) -> ComponentPlacement {
        componentPlacement(componentOwner(ofBody: id))
    }

    public func componentPlacement(forFeature id: CADID) -> ComponentPlacement {
        componentPlacement(componentOwner(ofFeature: id))
    }

    public func componentOwner(ofFeature id: CADID) -> CADID? {
        normalizedComponentOwner(features.first(where: { $0.id == id })?.componentID)
    }

    public func componentOwner(ofBody id: CADID) -> CADID? {
        normalizedComponentOwner(features.first(where: { feature in
            feature.outputs.contains { $0.bodyId == id && $0.disposition == .create }
        })?.componentID)
    }

    public func componentOwner(of input: FeatureInput) -> CADID? {
        if let version = input.bodyVersion { return componentOwner(ofBody: version.bodyId) }
        return input.producer.flatMap { componentOwner(ofFeature: $0) }
    }

    /// Only named component owners are indexed. The root is canonicalized to nil.
    public var componentOwnership: (features: [CADID: CADID], bodies: [CADID: CADID]) {
        var features: [CADID: CADID] = [:], bodies: [CADID: CADID] = [:]
        guard !components.isEmpty else { return (features, bodies) }
        for feature in self.features {
            guard let owner = normalizedComponentOwner(feature.componentID) else { continue }
            features[feature.id] = owner
            for output in feature.outputs where output.disposition == .create { bodies[output.bodyId] = owner }
        }
        return (features, bodies)
    }

    func normalizedComponentOwner(_ id: CADID?) -> CADID? {
        id == savedComponents?.first?.id ? nil : id
    }

    func validateComponentScope(of feature: Feature, componentIDs: Set<CADID>, knownFeatures: Set<CADID>, knownBodies: Set<CADID>,
                                ownership: (features: [CADID: CADID], bodies: [CADID: CADID])) throws {
        if let family = feature.instanceFamily {
            guard case .bodyInstance = feature.parameters, feature.componentID != nil,
                  family != feature.id else { throw SketchError.invalid("A shared instance needs a placed component.") }
        }
        if let id = feature.componentID, !componentIDs.contains(id) {
            throw SketchError.invalid("‘\(feature.name)’ references a component that does not exist.")
        }
        guard !componentIDs.isEmpty else { return }
        let owner = normalizedComponentOwner(feature.componentID)
        for (index, input) in feature.inputs.enumerated() {
            let body = input.bodyVersion?.bodyId, producer = input.producer
            guard body.map(componentIDs.contains) != true, producer.map(componentIDs.contains) != true else {
                throw SketchError.invalid("‘\(feature.name)’ references a component ID in place of model geometry.")
            }
            guard !feature.permitsExternalComponentInput(input, at: index) else { continue }
            if let body, knownBodies.contains(body), ownership.bodies[body] != owner {
                throw SketchError.invalid("‘\(feature.name)’ requires a body in its own component.")
            }
            if let producer, knownFeatures.contains(producer), ownership.features[producer] != owner {
                throw SketchError.invalid("‘\(feature.name)’ requires a reference in its own component.")
            }
        }
        for output in feature.outputs where output.disposition == .update {
            guard !componentIDs.contains(output.bodyId) else {
                throw SketchError.invalid("‘\(feature.name)’ references a component ID in place of an output body.")
            }
            guard !knownBodies.contains(output.bodyId) || ownership.bodies[output.bodyId] == owner else {
                throw SketchError.invalid("‘\(feature.name)’ cannot update a body in another component.")
            }
        }
    }

    public func featureMoveBounds(for featureID: CADID) -> FeatureMoveBounds? {
        guard let current = features.firstIndex(where: { $0.id == featureID }) else { return nil }
        let referenced = Set(features[current].inputs.compactMap(\.producer))
        // Deleted producers have no position in this history. Keep their references in place.
        let producer = features.lastIndex(where: { referenced.contains($0.id) })
        let dependent = features.firstIndex { $0.inputs.contains { $0.producer == featureID } }
        let earliest = (producer ?? -1) + 1, latest = (dependent ?? features.endIndex) - 1
        guard earliest <= current, current <= latest else { return nil }
        return FeatureMoveBounds(currentIndex: current, allowed: earliest...latest,
                                 lastProducer: producer.map { features[$0].id },
                                 firstDependent: dependent.map { features[$0].id })
    }

    public mutating func moveFeature(_ featureID: CADID, to index: Int) throws {
        guard let bounds = featureMoveBounds(for: featureID) else {
            throw SketchError.invalid("Choose a feature with a valid position in the history.")
        }
        guard features.indices.contains(index) else {
            throw SketchError.invalid("Choose a position within the feature history.")
        }
        let name = features[bounds.currentIndex].name
        if index < bounds.allowed.lowerBound {
            throw SketchError.invalid("\(name) uses \(features[bounds.allowed.lowerBound - 1].name) and must stay after it.")
        }
        if index > bounds.allowed.upperBound {
            throw SketchError.invalid("\(features[bounds.allowed.upperBound + 1].name) uses \(name) and must stay after it.")
        }
        guard index != bounds.currentIndex else { return }
        features.insert(features.remove(at: bounds.currentIndex), at: index)
    }

    private static let allowedKeys: Set<String> = [
        "schemaVersion", "documentId", "revision", "displayLengthUnit", "features",
        "bodies", "sketchVisibility", "payloads", "writtenWithOCCT", "parameters",
        "assemblyDrawing", "shopDrawings", "motorDrive", "scriptRecipe", "workshop", "designRequirements", "interferenceDecisions", "toleranceStudies", "dimensionLinks", "manufacturingDefinitions",
        "explodedView", "mechanism", "suspension", "compoundMotion", "robotCell", "factory", "flexibleComponents",
        "assemblyJoints", "screwDrives", "parameterIdentities", "lockedParameterIds",
        "configurations", "configurationRules", "savedCameraViews", "components", "photoReferences", "photoMeasurements", "scanStudy"
    ]

    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        func nonEmpty<C: Decodable & Collection>(_ key: WireKey) throws -> C? {
            let value: C? = try o.getPresent(key); return value?.isEmpty == false ? value : nil
        }
        guard try o.get("schemaVersion") as Int == 1 else { throw SketchError.invalid("This MacCad package version is unsupported.") }
        documentId = try o.get("documentId"); revision = try o.get("revision")
        displayLengthUnit = try o.get("displayLengthUnit"); features = try o.get("features")
        parameters = try o.getIfPresent("parameters"); bodies = try o.get("bodies")
        savedParameterIdentities = try nonEmpty("parameterIdentities")
        let locked: [CADID]? = try nonEmpty("lockedParameterIds")
        savedLockedParameterIDs = locked?.sorted()
        savedConfigurations = try nonEmpty("configurations")
        let rules: [ConfigurationRule]? = try o.getPresent("configurationRules")
        try Self.checkRuleList(rules ?? [])
        savedConfigurationRules = rules?.isEmpty == false ? rules : nil
        savedComponents = try nonEmpty("components")
        sketchVisibility = try o.get("sketchVisibility"); payloads = try o.get("payloads")
        writtenWithOCCT = try o.get("writtenWithOCCT")
        assemblyDrawing = try o.getPresent("assemblyDrawing"); try assemblyDrawing?.validate()
        drawingLayouts = try nonEmpty("shopDrawings"); cameraViews = try nonEmpty("savedCameraViews")
        // Bound the reference collections before expanding compressed pixels.
        func bounded<T: Decodable>(_ key: WireKey, limit: Int) throws -> [T]? {
            guard o.contains(key) else { return nil }
            var items = try o.nestedUnkeyedContainer(forKey: key)
            let error = SketchError.invalid("Store at most \(limit) items in \(key.stringValue).")
            guard (items.count ?? 0) <= limit else { throw error }
            var values = [T]()
            while !items.isAtEnd {
                guard values.count < limit else { throw error }
                values.append(try items.decode(T.self))
            }
            return values.isEmpty ? nil : values
        }
        scanStudy = try o.getPresent("scanStudy")
        try scanStudy?.validate()
        storedPhotos = try bounded("photoReferences", limit: PhotoReference.maximumCount)
        storedMeasurements = try bounded("photoMeasurements", limit: PhotoMeasurement.maximumCount)
        scriptRecipe = try o.getPresent("scriptRecipe")
        workshop = try o.getPresent("workshop")
        motorDrive = try o.getPresent("motorDrive"); designRequirements = try o.getPresent("designRequirements")
        toleranceStudies = try o.getPresent("toleranceStudies")
        interferenceDecisions = try o.getPresent("interferenceDecisions")
        savedDefinitions = try nonEmpty("manufacturingDefinitions")
        savedDimensionLinks = try o.getPresent("dimensionLinks")
        explodedView = try o.getPresent("explodedView")
        mechanism = try o.getPresent("mechanism"); suspension = try o.getPresent("suspension")
        robotCell = try o.getPresent("robotCell")
        factory = try o.getPresent("factory")
        compoundMotion = try o.getPresent("compoundMotion"); flexibleComponents = try o.getPresent("flexibleComponents")
        savedAssemblyJoints = nil; savedScrewDrives = nil
        try setAssemblyConfiguration(.init(joints: try o.get("assemblyJoints", default: []), drives: try o.get("screwDrives", default: [])))
        try validate()
    }

    public func validate() throws {
        if parameters == nil, flexibleComponents == nil, features.allSatisfy(\.expressions.isEmpty) { try validateResolved(); return }
        var resolved = self; try resolved.resolveParameters(); try resolved.validateResolved()
    }

    mutating func setSavedCameraViews(_ views: [SavedCameraView]) { cameraViews = views.isEmpty ? nil : views }

    public mutating func setPhotoReferences(_ references: [PhotoReference], measurements: [PhotoMeasurement]) throws {
        try PhotoReference.validate(references, measurements: measurements)
        storedPhotos = references.isEmpty ? nil : references
        storedMeasurements = measurements.isEmpty ? nil : measurements
    }

    public mutating func setParameters(_ values: [DocumentParameter]) {
        let names = Set(values.map(\.name))
        let priorNames = Set((parameters ?? []).map(\.name))
        if !priorNames.isSubset(of: names) {
            // Capture legacy links before a deleted symbol becomes eligible for reuse.
            ensureParameterIdentities(for: priorNames)
            let identities = parameterIDsByName
            self = mappingParameterFormulas { formula in
                // This setter also stages expressions that are still being typed.
                (try? formula.bindingParameters(to: identities)) ?? formula
            }
        }
        ensureParameterIdentities(for: names)
        let identities = parameterIDsByName.filter { names.contains($0.key) }
        savedParameterIdentities = identities.isEmpty ? nil : identities
        let liveIDs = Set(identities.values)
        let locks = (savedLockedParameterIDs ?? []).filter(liveIDs.contains)
        savedLockedParameterIDs = locks.isEmpty ? nil : locks
        let installed = Dictionary((parameters ?? []).map { ($0.name, $0.formula) }, uniquingKeysWith: { first, _ in first })
        parameters = values.isEmpty ? nil : values.map { value in
            guard value.formula.parameterBindings == nil, let prior = installed[value.name],
                  prior.parameterBindings != nil, prior.withoutParameterBindings == value.formula else { return value }
            return DocumentParameter(name: value.name, kind: value.kind, formula: prior)
        }
    }

    public var parameterIDsByName: [String: CADID] { savedParameterIdentities ?? [:] }

    public var parameterNamesByID: [CADID: String] {
        Dictionary(parameterIDsByName.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
    }

    public mutating func bindParameterReferences() throws {
        var staged = self
        staged.ensureParameterIdentities(for: Set((staged.parameters ?? []).map(\.name)))
        let identities = staged.parameterIDsByName
        self = try staged.mappingParameterFormulas { try $0.bindingParameters(to: identities) }
    }

    public func missingParameterBindings() throws -> [MissingParameterBinding] {
        let liveIDs = Set(parameterIDsByName.values)
        var seen: Set<CADID> = []
        var missing: [MissingParameterBinding] = []
        for formula in authoredParameterFormulas {
            guard let bindings = formula.parameterBindings else { continue }
            for symbol in bindings.keys.sorted() {
                if let id = bindings[symbol], !liveIDs.contains(id), seen.insert(id).inserted {
                    missing.append(MissingParameterBinding(symbol: symbol, parameterID: id))
                }
            }
        }
        return missing.sorted { $0.symbol == $1.symbol ? $0.parameterID < $1.parameterID : $0.symbol < $1.symbol }
    }

    public mutating func rebindMissingParameter(_ source: CADID, to replacement: CADID) throws {
        guard parameterName(for: source) == nil,
              let replacementName = parameterName(for: replacement),
              try missingParameterBindings().contains(where: { $0.parameterID == source }) else {
            throw SketchError.invalid("Choose a lost parameter link and an existing replacement parameter.")
        }
        self = try mappingParameterFormulas { formula in
            let names = formula.parameterBindings?.filter { $0.value == source }.mapValues { _ in replacementName } ?? [:]
            guard !names.isEmpty else { return formula }
            return try formula.remappingReferences(names, parameterIDs: [source: replacement])
        }
    }

    public func parameterValues() throws -> [String: ParameterValue] {
        let resolution = try parameterResolution()
        for definition in parameters ?? [] { _ = try resolution.value(for: definition.name) }
        return resolution.values
    }

    public func parameterIdentity(named name: String) -> CADID? { savedParameterIdentities?[name] }

    func isOnlyConfigurationMetadataDifferent(from base: PartManifest) -> Bool {
        var candidate = self
        candidate.savedParameterIdentities = base.savedParameterIdentities
        candidate.savedLockedParameterIDs = base.savedLockedParameterIDs
        candidate.savedConfigurations = base.savedConfigurations
        candidate.savedConfigurationRules = base.savedConfigurationRules
        return candidate == base
    }

    public func parameterName(for id: CADID) -> String? {
        savedParameterIdentities?.first(where: { $0.value == id })?.key
    }

    public func isParameterLocked(_ name: String) -> Bool {
        guard let id = parameterIdentity(named: name) else { return false }
        return savedLockedParameterIDs?.contains(id) == true || dimensionLink(for: id) != nil
    }

    public mutating func setParameterLocked(_ name: String, locked: Bool) throws {
        let names = Set((parameters ?? []).map(\.name))
        guard names.contains(name) else {
            throw SketchError.invalid("Unknown parameter “\(name)”.")
        }
        if locked { ensureParameterIdentities(for: names) }
        guard let id = parameterIdentity(named: name) else { return }
        guard dimensionLink(for: id) == nil else { throw SketchError.invalid("Detach the dimension link before changing its lock.") }
        var locks = Set(savedLockedParameterIDs ?? [])
        if locked { locks.insert(id) } else { locks.remove(id) }
        savedLockedParameterIDs = locks.isEmpty ? nil : locks.sorted()
    }

    @discardableResult
    public mutating func captureConfiguration(name: String, replacing id: CADID? = nil) throws -> ModelConfiguration {
        let name = try checkedConfigurationName(name, excluding: id)
        let index: Int?
        if let id { index = try configurationIndex(id) }
        else {
            guard configurations.count < ModelConfiguration.maximumCount else {
                throw SketchError.invalid("A document can store up to \(ModelConfiguration.maximumCount) configurations.")
            }
            index = nil
        }
        let definitions = parameters ?? []
        let editable = definitions.filter { !isParameterLocked($0.name) }
        guard !editable.isEmpty else { throw SketchError.invalid("Add an unlocked parameter before saving a configuration.") }
        _ = try parameterValues()

        var staged = self
        staged.ensureParameterIdentities(for: Set(definitions.map(\.name)))
        var occupied = staged.configurationIdentityReservations()
        let overrides = try editable.map { try ModelConfiguration.Override(parameter: $0, formula: $0.formula, in: staged) }
        let cells = Set(overrides.map(\.id))
        let captured = try ModelConfiguration(id: id ?? Self.allocateConfigurationIdentity(reserving: &occupied), name: name,
                                              overrides: overrides,
                                              options: index.map { configurations[$0].choices } ?? [],
                                              family: index.flatMap { configurations[$0].family?.inheriting(only: cells) })
        // A child keeps its own formula for a cell its parent no longer captures.
        var variants = try configurations.map { variant in
            guard let family = variant.family, family.parentID == captured.id, family.inheriting(only: cells) != family else { return variant }
            return try ModelConfiguration(id: variant.id, name: variant.name, overrides: variant.overrides,
                                          options: variant.choices, family: family.inheriting(only: cells))
        }
        if let index { variants[index] = captured }
        else { variants.append(captured) }
        staged.savedConfigurations = variants
        self = staged
        return captured
    }

    public mutating func editConfiguration(_ id: CADID, name: String, overriding edits: [CADID: ParameterFormula],
                                           options: [ModelConfiguration.Option]? = nil, family: ModelConfiguration.Family? = nil) throws {
        let index = try configurationIndex(id)
        let name = try checkedConfigurationName(name, excluding: id)
        var variants = configurations
        let original = variants[index]
        guard Set(edits.keys).isSubset(of: original.overrides.map(\.parameterID)) else {
            throw SketchError.invalid("Recapture the configuration to add parameters.")
        }
        var staged = self
        let definitions = parameters ?? []
        if !edits.isEmpty { staged.ensureParameterIdentities(for: Set(definitions.map(\.name))) }
        let revised = try original.overrides.map { entry in
            guard let formula = edits[entry.parameterID], formula != entry.formula,
                  formula != (try? entry.resolvedFormula(in: self)) else { return entry }
            guard let current = parameterName(for: entry.parameterID), !isParameterLocked(current),
                  let definition = definitions.first(where: { $0.name == current }) else {
                throw SketchError.invalid("Recapture the configuration to replace a deleted or locked parameter.")
            }
            return try ModelConfiguration.Override(parameter: definition, formula: formula, in: staged)
        }
        variants[index] = try ModelConfiguration(id: id, name: name, overrides: revised, options: options ?? original.choices, family: family ?? original.family)
        staged.savedConfigurations = variants
        self = staged
    }

    public mutating func removeConfiguration(_ id: CADID) throws {
        let index = try configurationIndex(id)
        var variants = configurations
        guard !variants.contains(where: { $0.family?.parentID == id }) else {
            throw SketchError.invalid("Detach derived variants before removing their parent.")
        }
        variants.remove(at: index)
        savedConfigurations = variants.isEmpty ? nil : variants
    }

    public static let maximumConfigurationRules = 32

    private static func checkRuleList(_ rules: [ConfigurationRule]) throws {
        guard rules.count <= maximumConfigurationRules else {
            throw SketchError.invalid("Use at most 32 compatibility rules.")
        }
        for (index, rule) in rules.enumerated() {
            guard !rules[..<index].contains(where: { existing in
                existing == rule || (rule.relation == .excludes && existing.relation == .excludes &&
                    existing.left == rule.right && existing.right == rule.left)
            }) else { throw SketchError.invalid("Remove the duplicate compatibility rule.") }
        }
    }

    public mutating func setConfigurationRules(_ rules: [ConfigurationRule]) throws {
        try Self.checkRuleList(rules)
        for rule in rules { try rule.validate(in: self) }
        savedConfigurationRules = rules.isEmpty ? nil : rules
    }

    public mutating func applyConfiguration(_ id: CADID) throws {
        let variant = try resolvedConfiguration(id)
        var overrides: [String: ParameterFormula] = [:]
        for entry in variant.overrides {
            guard let name = parameterName(for: entry.parameterID) else {
                throw SketchError.invalid("Configuration “\(variant.name)” references the deleted parameter “\(entry.parameterName)”. Recapture this configuration.")
            }
            guard !isParameterLocked(name) else {
                throw SketchError.invalid("Parameter “\(name)” is now locked. Recapture configuration “\(variant.name)”.")
            }
            overrides[name] = try entry.resolvedFormula(in: self)
        }
        let updated = (parameters ?? []).map { definition in
            guard let formula = overrides[definition.name] else { return definition }
            return DocumentParameter(name: definition.name, kind: definition.kind, formula: formula)
        }
        var staged = self
        staged.setParameters(updated)
        try staged.bindParameterReferences()
        try staged.validateConfigurationRules()
        var switches = Set<CADID>()
        for option in variant.choices { try staged.configureChoice(option, switches: &switches) }
        self = staged
    }

    public func validateConfigurationRules() throws {
        let values = try parameterValues()
        for rule in configurationRules { try rule.validate(in: self, values: values) }
    }

    private func configurationIndex(_ id: CADID) throws -> Int {
        guard let index = configurations.firstIndex(where: { $0.id == id }) else {
            throw SketchError.invalid("The configuration no longer exists.")
        }
        return index
    }

    private func checkedConfigurationName(_ name: String, excluding id: CADID?) throws -> String {
        let name = ModelConfiguration.normalizedName(name)
        guard ModelConfiguration.isValidName(name) else {
            throw SketchError.invalid("Enter a configuration name from 1 to \(ModelConfiguration.maximumNameLength) characters.")
        }
        let key = ModelConfiguration.nameKey(name)
        guard !configurations.contains(where: { $0.id != id && ModelConfiguration.nameKey($0.name) == key }) else {
            throw SketchError.invalid("A configuration named “\(name)” already exists.")
        }
        return name
    }

    private mutating func ensureParameterIdentities(for names: Set<String>) {
        var identities = savedParameterIdentities ?? [:]
        let missing = names.subtracting(identities.keys)
        guard !missing.isEmpty else { return }
        var occupied = configurationIdentityReservations()
        for name in missing.sorted() {
            // Repeated previews of the same revision must use identical IDs.
            var attempt = 0
            while true {
                let id = CADID.derived(from: "mac-cad:parameter/\(documentId)/\(revision)/\(name)/\(attempt)")
                if occupied.insert(id).inserted {
                    identities[name] = id
                    break
                }
                attempt += 1
            }
        }
        savedParameterIdentities = identities
    }

    private func configurationIdentityReservations() -> Set<CADID> {
        var ids: Set<CADID> = [documentId]
        ids.formUnion(features.map(\.id))
        ids.formUnion(bodies.map(\.id))
        ids.formUnion(assemblyJoints.map(\.id))
        ids.formUnion(screwDrives.map(\.id))
        ids.formUnion(savedCameraViews.map(\.id))
        ids.formUnion(photoReferences.map(\.id))
        ids.formUnion(photoMeasurements.map(\.id))
        ids.formUnion(manufacturingDefinitions.map(\.id))
        if let identities = savedParameterIdentities { ids.formUnion(identities.values) }
        if let designRequirements { ids.formUnion(designRequirements.bindings.values) }
        for formula in authoredParameterFormulas {
            if let bindings = formula.parameterBindings { ids.formUnion(bindings.values) }
        }
        for rule in configurationRules { ids.formUnion([rule.left, rule.right]) }
        for configuration in configurations {
            ids.insert(configuration.id)
            for entry in configuration.overrides { ids.formUnion(entry.referencedParameterIDs) }
        }
        return ids
    }

    private static func allocateConfigurationIdentity(reserving occupied: inout Set<CADID>) -> CADID {
        var id = CADID()
        while !occupied.insert(id).inserted { id = CADID() }
        return id
    }

    public mutating func setAssemblyJoints(_ joints: [AssemblyJoint]) throws {
        try setAssemblyConfiguration(.init(joints: joints, drives: screwDrives))
    }

    public mutating func setAssemblyConfiguration(_ configuration: AssemblyConfiguration) throws {
        try AssemblyJoint.validate(configuration.joints, drives: configuration.drives, fittedLinks: [])
        savedAssemblyJoints = configuration.joints.isEmpty ? nil : configuration.joints
        savedScrewDrives = configuration.drives.isEmpty ? nil : configuration.drives
    }

    mutating func clearAssembly() { savedAssemblyJoints = nil; savedScrewDrives = nil }

    public mutating func renameParameter(_ oldName: String, to newName: String) throws {
        let definitions = parameters ?? []
        guard definitions.contains(where: { $0.name == oldName }) else { throw SketchError.invalid("Unknown parameter “\(oldName)”.") }
        guard oldName != newName else { return }
        try DocumentParameter.validateName(newName)
        guard !definitions.contains(where: { $0.name == newName }) else {
            throw SketchError.invalid("A parameter named “\(newName)” already exists.")
        }
        var staged = self
        try staged.bindParameterReferences()
        guard let identity = staged.parameterIdentity(named: oldName) else {
            throw SketchError.invalid("The parameter “\(oldName)” has no document identity.")
        }
        staged = try staged.mappingParameterFormulas {
            try $0.remappingParameterNames([identity: newName], legacyNames: [oldName: newName])
        }
        staged.parameters = staged.parameters?.map {
            DocumentParameter(name: $0.name == oldName ? newName : $0.name, kind: $0.kind, formula: $0.formula)
        }
        staged.savedParameterIdentities?[oldName] = nil
        staged.savedParameterIdentities?[newName] = identity
        self = staged
    }

    private var authoredParameterFormulas: [ParameterFormula] {
        let flexible = flexibleComponents?.flatMap(\.formulas) ?? []
        return flexible + (parameters ?? []).map(\.formula) + features.flatMap { $0.expressions.map(\.formula) } + shopDrawings.compactMap {
            if case .coordinateFormula(let formula) = $0.sectionPosition { return formula }
            return nil
        }
    }

    private func mappingParameterFormulas(_ transform: (ParameterFormula) throws -> ParameterFormula) rethrows -> Self {
        var staged = self
        staged.parameters = try parameters?.map {
            try DocumentParameter(name: $0.name, kind: $0.kind, formula: transform($0.formula))
        }
        for index in features.indices where !features[index].expressions.isEmpty {
            staged.features[index].expressions = try features[index].expressions.map {
                try FeatureExpression(field: $0.field, formula: transform($0.formula))
            }
        }
        staged.flexibleComponents = try flexibleComponents?.map { try $0.mappingFormulas(transform) }
        staged.drawingLayouts = try drawingLayouts?.map { drawing in
            var drawing = drawing
            if case .coordinateFormula(let formula) = drawing.sectionPosition {
                drawing.sectionPosition = try .coordinateFormula(transform(formula))
            }
            return drawing
        }
        return staged
    }

    public mutating func setShopDrawing(_ settings: ShopDrawingSettings) throws {
        guard bodies.contains(where: { $0.id == settings.bodyID }) else {
            throw SketchError.invalid("Choose a body in this document to save its shop drawing.")
        }
        var staged = self, settings = settings
        if case .coordinateFormula(let formula) = settings.sectionPosition {
            staged.ensureParameterIdentities(for: Set((parameters ?? []).map(\.name)))
            settings.sectionPosition = try .coordinateFormula(formula.bindingParameters(to: staged.parameterIDsByName))
        }
        var drawings = shopDrawings
        if let index = drawings.firstIndex(where: { $0.bodyID == settings.bodyID }) {
            drawings[index] = settings
        } else {
            guard drawings.count < ShopDrawingSettings.maximumCount else {
                throw SketchError.invalid("A document can store up to 16 shop drawings.")
            }
            drawings.append(settings)
        }
        staged.drawingLayouts = drawings
        self = staged
    }

    func validateResolved() throws {
        try scriptRecipe?.validate()
        try workshop?.validate()
        if (mechanism != nil || !assemblyJoints.isEmpty || !screwDrives.isEmpty) && features.contains(where: { !$0.projectedEdgeInputs.isEmpty }) {
            throw SketchError.invalid("Assembly joints require a part without linked solid-edge projections. Make those sketch projections independent first.")
        }
        var identities: Set<CADID> = [documentId]
        func define(_ id: CADID) throws {
            guard identities.insert(id).inserted else { throw SketchError.invalid("Duplicate document identity.") }
        }
        guard components.count <= PartComponent.maximumCount else {
            throw SketchError.invalid("A document can store up to \(PartComponent.maximumCount) components, including Root.")
        }
        var componentNames: Set<String> = []
        for component in components {
            try define(component.id)
            try component.placement?.validate()
            guard try PartComponent.validatedName(component.name) == component.name,
                  componentNames.insert(PartComponent.nameKey(component.name)).inserted else {
                throw SketchError.invalid("Component names must be distinct and have no surrounding whitespace.")
            }
        }
        guard components.first?.parentID == nil, components.first?.mode == nil,
              componentHierarchy.ordered.count == max(0, components.count - 1) else {
            throw SketchError.invalid("Choose an existing parent outside the branch. Root cannot be nested or rigid.")
        }
        let componentIDs = Set(components.map(\.id))
        let componentOwners = componentOwnership
        let componentBodies = components.isEmpty ? [] : Set(features.flatMap { feature in
            feature.outputs.lazy.filter { $0.disposition == .create }.map(\.bodyId)
        })
        var indexById: [CADID: Int] = [:]
        for (index, feature) in features.enumerated() { try define(feature.id); indexById[feature.id] = index }
        let componentFeatures = components.isEmpty ? [] : Set(indexById.keys)
        func requireSketch(_ id: CADID, _ message: String, field: ModelInputError.Field) throws {
            guard let producer = indexById[id] else { return }
            guard case .sketch = features[producer].parameters else { throw GeometryFailure(.invalidInput, message, fields: field) }
        }
        func validatePatternCenter(_ pattern: CutPattern?, for feature: Feature) throws {
            if case .circular(let circle)? = pattern, case .profile(let id)? = feature.inputs.first,
               let profile = indexById[id], case .datum? = features[profile].inputs.first {
                try circle.validateCenter(in: .datum)
            }
        }
        let sketches = Set(features.compactMap { feature -> String? in
            if case .sketch = feature.parameters { return feature.id.description }; return nil
        })
        _ = try ImportedGeometryBudget(payloads: payloads)
        let drawingBodyIDs = Set(shopDrawings.map(\.bodyID))
        guard shopDrawings.count <= ShopDrawingSettings.maximumCount, drawingBodyIDs.count == shopDrawings.count else {
            throw SketchError.invalid("Shop drawings must reference distinct bodies, with at most 16 drawings per document.")
        }
        guard Set(sketchVisibility.keys).isSubset(of: sketches), !writtenWithOCCT.isEmpty,
              Set(payloads.map(\.path)).count == payloads.count, payloads.allSatisfy(\.isWellFormed) else {
            throw SketchError.invalid("Invalid document metadata.")
        }
        let requiredPayloads = Set(payloads.filter { $0.purpose == .importedBRep }.map(\.path))
        var referencedPayloads: Set<String> = [], bodyIds: Set<CADID> = []
        for (index, feature) in features.enumerated() {
            try feature.assemblySource?.validate(feature, in: documentId)
            try validateComponentScope(of: feature, componentIDs: componentIDs, knownFeatures: componentFeatures,
                                       knownBodies: componentBodies, ownership: componentOwners)
            guard (1...128).contains(feature.name.unicodeScalars.count),
                  feature.name == feature.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  feature.inputs.allSatisfy({ $0.producer.flatMap { indexById[$0] }.map { $0 < index } ?? true }) else {
                throw SketchError.invalid("Invalid feature name or forward reference.")
            }
            switch feature.parameters {
            case .sketch(let sketch):
                let supports = feature.sketchPlaneInputs, projections = feature.projectedEdgeInputs
                guard feature.outputs.isEmpty, supports.count + projections.count == feature.inputs.count,
                      supports.count == 1 || feature.isMidplaneSketch || feature.isAngledSketch || feature.isThreeVertexSketch,
                      (sketch.planeAngle != nil) == feature.isAngledSketch else { throw invalidRoles() }
                if sketch.usesPlacedFaceSupport {
                    guard supports.count == 1, case .face(_, let key) = supports[0], key.isProvenanceKey else { throw invalidRoles() }
                }
                try SketchParameters.validatePlaneOffset(sketch.planeOffset)
                if let angle = sketch.planeAngle { try SketchParameters.validatePlaneAngle(angle) }
                if case .pathNormal(_, _, .customAngle) = supports[0] {
                    guard let angle = sketch.pathAngle else { throw invalidRoles() }
                    try SketchParameters.validatePathAngle(angle)
                } else if sketch.pathAngle != nil { throw invalidRoles() }
                if case .pathNormal(_, _, let position) = supports[0], position.usesPathDistance {
                    guard let distance = sketch.pathDistance else { throw invalidRoles() }
                    try SketchParameters.validatePathDistance(distance)
                } else if sketch.pathDistance != nil { throw invalidRoles() }
                switch supports[0] {
                case .datum:
                    guard sketch.entities.allSatisfy({ $0.curve.isValid(in: .datum) }) else {
                        throw SketchError.invalid("Invalid datum sketch entity dimensions.")
                    }
                case .face(_, let key):
                    if feature.isMidplaneSketch, !supports.allSatisfy(Self.validModelPlane) { throw invalidRoles() }
                    if feature.isAngledSketch {
                        guard key.isProvenanceKey, case .edge(_, let hinge) = supports[1], hinge.isProvenanceKey else { throw invalidRoles() }
                    }
                case .vertex:
                    guard feature.isThreeVertexSketch else { throw invalidRoles() }
                    var keys: [BodyVersion: Set<String>] = [:]
                    for support in supports {
                        guard case .vertex(let version, let key) = support, key.isProvenanceKey,
                              keys[version, default: []].insert(key).inserted else { throw invalidRoles() }
                    }
                case .pathNormal(let id, _, _):
                    // Missing sketch and entity IDs are preserved for reference repair.
                    try requireSketch(id, "A path-normal plane requires an upstream sketch.", field: .support)
                default: throw invalidRoles()
                }
                for entity in sketch.entities { try define(entity.id) }
                for offset in sketch.outlineOffsets { try define(offset.id) }
                if !sketch.outlineOffsets.isEmpty { try sketch.draft.validateOutlineOffsets() }
                if sketch.hasLinkedCopies {
                    var draft = sketch.draft
                    draft.coordinateSpace = if case .datum = supports[0] { .datum } else { .planarFace }
                    try draft.validateLinkedSketchCopies()
                    for id in sketch.rectangularPatterns.map(\.id) + sketch.circularPatterns.map(\.id) + sketch.mirrorLinks.map(\.id) {
                        try define(id)
                    }
                    for output in draft.linkedCopyEntities { try define(output) }
                }
                let localIds = Set(sketch.entities.map(\.id))
                for constraint in sketch.constraints {
                    try define(constraint.id)
                    guard constraint.refs.allSatisfy({ $0.entityId.map(localIds.contains) ?? true }) else {
                        throw SketchError.invalid("A constraint references an unknown sketch entity.")
                    }
                }
                try validateSketchProjections(projections, sketch: sketch, expressions: feature.expressions)
            case .extrude(let parameters):
                try parameters.validate()
                try validateProfileFeature(feature, multiple: parameters.multipleTargets, mode: parameters.mode,
                                           support: parameters.extent == .toFace ? .endFace : nil)
                try validatePatternCenter(parameters.pattern, for: feature)
            case .revolve(let parameters):
                try parameters.validate()
                try validateProfileFeature(feature, multiple: parameters.multipleTargets, mode: parameters.mode,
                                           support: parameters.axis == .referenceEdge ? .axisEdge : nil)
                try validatePatternCenter(parameters.pattern, for: feature)
            case .loft, .hollowLoft, .loftOnBody:
                if let thickness = feature.parameters.loftWallThickness { try Feature.validateLoftWallThickness(thickness) }
                let inputs = try feature.validatedLoftInputs()
                // A removed sketch remains a repairable reference in the history.
                for id in inputs.profiles { try requireSketch(id, "A loft section must reference a sketch.", field: .profile) }
                if let id = inputs.rail { try requireSketch(id, "The guide rail must reference a sketch.", field: .path) }
                try validateSingleCreateOrUpdate(feature.outputs, key: feature.loftOutputKey, target: inputs.target)
            case .sweep(let parameters):
                let inputs = try feature.validatedSweepInputs(for: parameters.mode)
                try requireSketch(inputs.section, "Sweep requires two sketch inputs.", field: .profile)
                try requireSketch(inputs.path, "Sweep requires two sketch inputs.", field: .path)
                try validateSingleCreateOrUpdate(feature.outputs, key: feature.sweepOutputKey, target: inputs.target)
            case .hole(let parameters):
                let inputs = try feature.validatedHoleInputs(parameters)
                guard feature.outputs.isEmpty || feature.outputs == inputs.targets.map({ .updating($0.bodyId) }) else { throw invalidRoles() }
                // A removed layout sketch remains a repairable reference.
                if let id = inputs.sketch { try requireSketch(id, "Hole centers require an upstream sketch.", field: .profile) }
            case .repeatFeature(let parameters):
                let inputs = try feature.validatedRepeatInputs(mode: parameters.mode)
                guard feature.outputs.isEmpty || feature.outputs == inputs.targets.map({ .updating($0.bodyId) }) else { throw invalidRoles() }
            case .shell:
                guard validUpdate(feature.outputs, try feature.validatedShellInputs().target) else { throw invalidRoles() }
            case .localFace:
                guard validUpdate(feature.outputs, try feature.validatedLocalFaceInputs().target) else { throw invalidRoles() }
            case .draft:
                guard validUpdate(feature.outputs, try feature.validatedDraftInputs().target) else { throw invalidRoles() }
            case .thread:
                guard validUpdate(feature.outputs, try feature.validatedThreadInputs().target) else { throw invalidRoles() }
            case .spatial(let p):
                try p.validate(inputs: feature.inputs)
                if case .path = p {
                    guard feature.outputs.isEmpty else { throw invalidRoles() }
                } else if !validGeneratedOutput(feature) { throw invalidRoles() }
            case .sheetMetal, .spurGear, .gearRack, .helicalCoil, .leadScrew:
                guard feature.inputs.isEmpty, validGeneratedOutput(feature) else { throw invalidRoles() }
            case .socketHeadFastener(let parameters):
                let seat = try feature.validatedFastenerSeat(parameters)
                guard validGeneratedOutput(feature, excluding: seat?.version.bodyId) else { throw invalidRoles() }
            case .matchingNut:
                guard feature.inputs.count == 1, case .target(let source) = feature.inputs[0],
                      validGeneratedOutput(feature, excluding: source.bodyId) else { throw invalidRoles() }
                if let producerIndex = indexById[source.featureId] {
                    let producer = features[producerIndex]
                    guard case .leadScrew = producer.parameters,
                          producer.outputs.isEmpty || producer.outputs.contains(where: { $0.bodyId == source.bodyId }) else {
                        throw invalidRoles()
                    }
                }
            case .boolean:
                guard validUpdate(feature.outputs, try feature.validatedBooleanInputs().target) else { throw invalidRoles() }
            case .transform(let transform):
                try transform.validatePivot()
                if let alignment = transform.faceAlignment {
                    let references = try feature.validatedAlignmentInputs(for: alignment.referenceKind)
                    guard transform.rotation == .zero, transform.translation == .zero,
                          validUpdate(feature.outputs, references.moving) else { throw invalidRoles() }
                } else {
                    let r = transform.rotation, t = transform.translation
                    guard [r.x, r.y, r.z, t.x, t.y, t.z].allSatisfy(\.isFinite),
                          feature.inputs.count == 1, case .target(let target) = feature.inputs[0],
                          validUpdate(feature.outputs, target) else { throw invalidRoles() }
                }
            case .bodyInstance(let transform):
                try transform.validatePivot()
                let r = transform.rotation, t = transform.translation
                guard transform.faceAlignment == nil, [r.x, r.y, r.z, t.x, t.y, t.z].allSatisfy(\.isFinite),
                      feature.inputs.count == 1, case .target(let source) = feature.inputs[0],
                      feature.outputs.allSatisfy({ output in
                          output.disposition == .create && output.bodyId != source.bodyId
                              && Self.validDerivedOutput(output, prefix: "instance/")
                      }) else { throw invalidRoles() }
            case .fittedPart:
                guard feature.inputs.count == 1, case .target(let source) = feature.inputs[0],
                      feature.outputs.count <= 1, feature.outputs.allSatisfy({ output in
                          output.disposition == .create && output.bodyId != source.bodyId && output.sweepCaps == nil
                              && output.provenanceKey == Feature.fittedPartOutputKey(for: feature.id)
                      }) else { throw invalidRoles() }
            case .bodyScale:
                guard feature.inputs.count == 1, case .target(let target) = feature.inputs[0],
                      validUpdate(feature.outputs, target) else { throw invalidRoles() }
            case .pointPattern(let parameters):
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      case .profile(let layout) = feature.inputs[1],
                      validCopyUpdates(feature.outputs, result: parameters.result, target: target) else { throw invalidRoles() }
                try requireSketch(layout, "Select a layout sketch for the point pattern.", field: .profile)
                for output in feature.outputs where output.disposition == .create {
                    // Slots from a previous source or deselected center can remain dormant.
                    let key = output.provenanceKey.split(separator: "/", omittingEmptySubsequences: false)
                    guard output.sweepCaps == nil, output.bodyId != target.bodyId, key.count == 4,
                          key[0] == "pattern", key[1].isLowercaseUUID, key[2] == "point", key[3].isLowercaseUUID
                    else { throw invalidRoles() }
                }
            case .pathPattern(let parameters):
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0], case .profile = feature.inputs[1],
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy({ $0.sweepCaps == nil }),
                      validCopyUpdates(feature.outputs, result: parameters.result, target: target) else { throw invalidRoles() }
            case .bodyPattern(let parameters):
                guard case .target(let target)? = feature.inputs.first,
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy({ $0.sweepCaps == nil }),
                      validCopyUpdates(feature.outputs, result: parameters.result, target: target) else { throw invalidRoles() }
                if parameters.plane != nil {
                    guard feature.inputs.count == 1 else { throw invalidRoles() }
                } else {
                    guard feature.inputs.count == 2, case .face(_, let key) = feature.inputs[1], key.isProvenanceKey else { throw invalidRoles() }
                }
            case .bodyMirror(let parameters):
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      Self.validModelPlane(feature.inputs[1]),
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy({ Self.validDerivedOutput($0, prefix: "mirror/") }),
                      validCopyUpdates(feature.outputs, result: parameters.result, target: target) else { throw invalidRoles() }
            case .bodySplit:
                guard feature.inputs.count == 2, case .target(let target) = feature.inputs[0],
                      Self.validModelPlane(feature.inputs[1]) || feature.splitSketchPlane != nil,
                      validUpdate(feature.outputs.filter { $0.disposition == .update }, target),
                      feature.outputs.filter({ $0.disposition == .create }).allSatisfy({
                          Self.validDerivedOutput($0, prefix: "split/", suffix: "/positive")
                      }) else { throw invalidRoles() }
                if let sketch = feature.splitSketchPlane, let sourceIndex = indexById[sketch] {
                    guard case .sketch = features[sourceIndex].parameters else { throw invalidRoles() }
                }
            case .fillet(let radius), .chamfer(let radius):
                let edgeOp = try feature.validatedEdgeInputs()
                guard ModelLimits.positiveLength.contains(radius), validUpdate(feature.outputs, edgeOp.target) else { throw invalidRoles() }
            case .cornerFillet:
                let edgeOp = try feature.validatedEdgeInputs()
                guard edgeOp.edges.count == 3, Set(edgeOp.edges).count == 3,
                      validUpdate(feature.outputs, edgeOp.target) else { throw invalidRoles() }
            case .variableFillet:
                guard validUpdate(feature.outputs, try feature.validatedVariableFilletInputs().target) else { throw invalidRoles() }
            case .twoDistanceChamfer, .distanceAngleChamfer:
                guard validUpdate(feature.outputs, try feature.validatedFaceChamferInputs().target) else { throw invalidRoles() }
            case .importSTEP(_, let parts):
                guard feature.inputs.isEmpty, !parts.isEmpty, parts.count == feature.outputs.count,
                      Set(parts.map(\.bodyId)) == Set(feature.outputs.map(\.bodyId)),
                      feature.outputs.allSatisfy({ $0.disposition == .create && $0.sweepCaps == nil }) else { throw invalidRoles() }
                for part in parts { referencedPayloads.insert(part.payloadPath) }
            }
            guard Set(feature.outputs.map(\.provenanceKey)).count == feature.outputs.count else { throw invalidRoles() }
            for output in feature.outputs where output.disposition == .create { try define(output.bodyId); bodyIds.insert(output.bodyId) }
        }
        guard bodies.count == bodyIds.count, Set(bodies.map(\.id)) == bodyIds, referencedPayloads == requiredPayloads else {
            throw SketchError.invalid("Body or payload records do not match their features.")
        }
        for body in bodies { try BodyRecord.validateDensity(body.densityKgM3); try body.procurement?.validate() }
        for joint in assemblyJoints {
            try define(joint.id)
        }
        for drive in screwDrives { try define(drive.id) }
        guard savedCameraViews.count <= SavedCameraView.maximumCount else {
            throw SketchError.invalid("A project supports at most \(SavedCameraView.maximumCount) saved views.")
        }
        guard Set(savedCameraViews.map(\.nameKey)).count == savedCameraViews.count else {
            throw SketchError.invalid("A saved view with this name already exists.")
        }
        for view in savedCameraViews { try define(view.id) }
        try scanStudy?.validate()
        try PhotoReference.validate(photoReferences, measurements: photoMeasurements)
        for reference in photoReferences { try define(reference.id) }
        for measurement in photoMeasurements { try define(measurement.id) }
        if let definitions = savedDefinitions {
            let validBodies = Set(bodies.map(\.id))
            guard definitions.count <= 256, Set(definitions.map { $0.name.lowercased() }).count == definitions.count else {
                throw SketchError.invalid("Use up to 256 uniquely named manufacturing definitions.")
            }
            for definition in definitions {
                try define(definition.id)
                guard validBodies.contains(definition.bodyID) else {
                    throw SketchError.invalid("Remove the 3D PMI “\(definition.name)” before deleting its body.")
                }
            }
        }
        let parameterIdentities = savedParameterIdentities ?? [:]
        let parameterIDs = Set(parameterIdentities.values)
        let parameterNames = Set((parameters ?? []).map(\.name))
        let lockedIDs = Set(savedLockedParameterIDs ?? [])
        guard Set(parameterIdentities.keys).isSubset(of: parameterNames), parameterIDs.count == parameterIdentities.count,
              lockedIDs.count == (savedLockedParameterIDs?.count ?? 0), lockedIDs.isSubset(of: parameterIDs) else {
            throw SketchError.invalid("Invalid parameter identities or locks.")
        }
        try validateDimensionLinks()
        guard configurations.count <= ModelConfiguration.maximumCount,
              Set(configurations.map { ModelConfiguration.nameKey($0.name) }).count == configurations.count else {
            throw SketchError.invalid("A document can store up to \(ModelConfiguration.maximumCount) configurations with distinct names.")
        }
        for id in parameterIDs { try define(id) }
        for configuration in configurations { try define(configuration.id) }
        try validateFamilies()
        func requireIdentityKind(_ ids: some Sequence<CADID>, in allowed: Set<CADID>, _ message: String) throws {
            guard Set(ids).intersection(identities).isSubset(of: allowed) else { throw SketchError.invalid(message) }
        }
        // Retired parameters may remain in inactive variants for repair.
        try requireIdentityKind(configurations.flatMap { $0.overrides.flatMap(\.referencedParameterIDs) }
                                    + configurationRules.flatMap { [$0.left, $0.right] },
                                in: parameterIDs, "A configuration references an identity that is not a parameter.")
        try requireIdentityKind(authoredParameterFormulas.flatMap { $0.parameterBindings.map { Array($0.values) } ?? [] },
                                in: parameterIDs, "A formula references an identity that is not a parameter.")
        let jointBodyIDs = Set(assemblyJoints.flatMap { [$0.parent.bodyID, $0.child.bodyID] }
                               + screwDrives.flatMap { [$0.shaft.bodyID, $0.nut.bodyID] })
        try AxialToleranceStudy.validateSaved(toleranceStudies)
        try InterferenceDecision.validate(interferenceDecisions)
        try requireIdentityKind(interferenceDecisions?.flatMap { [$0.pair.first, $0.pair.second] } ?? [], in: bodyIds, "An interference review references a non-body identity.")
        try suspension?.validate()
        try compoundMotion?.validate(members: bodyIds)
        try robotCell?.validate(members: bodyIds)
        _ = try factory?.schedule(cell:robotCell,members:bodyIds)
        if let flexibleComponents { try FlexibleComponent.validate(flexibleComponents, bodies: bodyIds) }
        if let mechanism {
            try mechanism.validate()
            guard mechanism.members.isSubset(of: bodyIds) else {
                throw SketchError.invalid("Remove the affected bodies from the mechanism before deleting them.")
            }
            guard mechanism.members.isDisjoint(with: jointBodyIDs) else {
                throw SketchError.invalid("A mechanism group cannot also be placed by a joint or screw drive.")
            }
        }
        try requireIdentityKind(jointBodyIDs, in: bodyIds, "An assembly joint references an identity that is not a body.")
        for drive in screwDrives {
            guard [drive.shaft, drive.nut].allSatisfy({ !identities.contains($0.featureID) || indexById[$0.featureID] != nil }) else {
                throw SketchError.invalid("A screw drive must reference modeled hardware features.")
            }
        }
        // A removed body may leave a drawing in place for Undo. It cannot resolve to any other kind of identity.
        try requireIdentityKind(drawingBodyIDs, in: bodyIds, "A shop drawing references an identity that is not a body.")
        // An unavailable member stays in the layout for repair or Undo.
        if let motorDrive {
            try motorDrive.validate()
            try requireIdentityKind(motorDrive.stages.flatMap(\.members), in: bodyIds, "A motor stage references an identity that is not a body.")
        }
        try requireIdentityKind(explodedView?.groups.flatMap(\.bodyIDs) ?? [], in: bodyIds, "An exploded group references an identity that is not a body.")
    }

    private static func validDerivedOutput(_ output: FeatureOutput, prefix: String, suffix: String = "") -> Bool {
        let key = output.provenanceKey
        guard output.sweepCaps == nil, key.count > prefix.count + suffix.count,
              key.hasPrefix(prefix), key.hasSuffix(suffix) else { return false }
        return key.dropFirst(prefix.count).dropLast(suffix.count).isLowercaseUUID
    }

    private static func validModelPlane(_ input: FeatureInput) -> Bool {
        switch input { case .datum: true; case .face(_, let key): key.isProvenanceKey; default: false }
    }

    private func validateSketchProjections(_ inputs: [FeatureInput], sketch: SketchParameters,
                                           expressions: [FeatureExpression]) throws {
        var unownedLocks = Set(sketch.constraints.lazy.filter { $0.kind == .lockCurve }.map(\.id))
        guard !inputs.isEmpty || !unownedLocks.isEmpty || !sketch.worldProjectedEdgeIDs.isEmpty else { return }
        let entities = Dictionary(uniqueKeysWithValues: sketch.entities.map { ($0.id, $0) })
        let fixed = Dictionary(grouping: sketch.constraints.filter { $0.kind == .fixPoint || $0.kind == .lockCurve }) {
            $0.refs.first?.entityId
        }
        let driven = Set(expressions.compactMap { expression -> CADID? in
            if case .sketchDimension(let dimension) = expression.field { dimension.constraint } else { nil }
        })
        var projectedEntities: Set<CADID> = [], projectedKeys: [BodyVersion: Set<String>] = [:]
        for input in inputs {
            guard case .projectedEdge(let source, let key, let id) = input, key.isProvenanceKey,
                  projectedEntities.insert(id).inserted, projectedKeys[source, default: []].insert(key).inserted,
                  let entity = entities[id] else {
                throw SketchError.invalid("Each projected edge must have a distinct source and destination curve.")
            }
            let anchors = fixed[id] ?? []
            switch entity.curve.kind {
            case .line:
                guard anchors.count == 2, Set(anchors.map(\.refs)) == Set([[SketchRef(id, .start)], [SketchRef(id, .end)]]),
                      anchors.allSatisfy({ anchor in
                          guard anchor.kind == .fixPoint, case .point(let point)? = anchor.value,
                                let role = anchor.refs.first?.role, let end = entity.curve.point(role),
                                !driven.contains(anchor.id) else { return false }
                          return max(abs(end.x - point.x), abs(end.y - point.y)) <= SketchSolver.linearTolerance
                      }) else {
                    throw SketchError.invalid("A projected line requires two source-controlled endpoint constraints.")
                }
            case .circle, .arc, .spline:
                guard anchors.count == 1, let anchor = anchors.first, anchor.kind == .lockCurve,
                      anchor.refs == [SketchRef(id, .entity)], anchor.value == nil, !driven.contains(anchor.id) else {
                    throw SketchError.invalid("A projected circle, arc, or spline requires one source-controlled curve lock.")
                }
                unownedLocks.remove(anchor.id)
            case .point:
                throw SketchError.invalid("A sketch point cannot receive a projected edge.")
            }
        }
        guard unownedLocks.isEmpty else {
            throw SketchError.invalid("A curve lock must belong to a projected circle, arc, or spline.")
        }
        guard sketch.worldProjectedEdgeIDs.isSubset(of: projectedEntities) else {
            throw SketchError.invalid("A world-space projection must identify an existing projected sketch curve.")
        }
    }

    private enum ProfileSupport { case endFace, axisEdge }

    private func validateProfileFeature(_ feature: Feature, multiple: Bool, mode: ExtrudeParameters.Mode, support: ProfileSupport?) throws {
        if multiple { try validateScopedProfile(feature) } else { try validateProfile(feature, mode: mode, support: support) }
    }

    private func validateSingleCreateOrUpdate(_ outputs: [FeatureOutput], key: String, target: BodyVersion?) throws {
        let created = outputs.filter { $0.disposition == .create }, updated = outputs.filter { $0.disposition == .update }
        if let output = created.first, created != [FeatureOutput(output.bodyId, .create, key)] { throw invalidRoles() }
        guard target.map({ validUpdate(updated, $0) }) ?? updated.isEmpty else { throw invalidRoles() }
    }

    private func validateScopedProfile(_ feature: Feature) throws {
        let targets = try feature.validatedScopedProfileInputs()
        let retained = feature.isScopedProfileJoin ? targets.prefix(1) : targets[...]
        guard feature.outputs.isEmpty || feature.outputs == retained.map({ FeatureOutput.updating($0.bodyId) }) else {
            throw invalidRoles()
        }
    }

    private func validateProfile(_ feature: Feature, mode: ExtrudeParameters.Mode, support: ProfileSupport?) throws {
        let sweepInputCount = mode == .newBody ? 1 : 2
        guard feature.inputs.count == sweepInputCount + (support == nil ? 0 : 1),
              case .profile = feature.inputs[0] else { throw invalidRoles() }
        switch support {
        case .endFace: guard case .face(_, let key) = feature.inputs[sweepInputCount], key.isProvenanceKey else { throw invalidRoles() }
        case .axisEdge: guard case .edge(_, let key) = feature.inputs[sweepInputCount], key.isProvenanceKey else { throw invalidRoles() }
        case nil: break
        }
        let updates = feature.outputs.filter { $0.disposition == .update }
        if mode == .newBody {
            guard updates.isEmpty else { throw invalidRoles() }
        } else {
            // Created outputs reserve their identities while the sweep updates a target.
            guard case .target(let target) = feature.inputs[1], validUpdate(updates, target) else { throw invalidRoles() }
        }
    }

    private func validCopyUpdates(_ outputs: [FeatureOutput], result: BodyCopyResult, target: BodyVersion) -> Bool {
        let updates = outputs.filter { $0.disposition == .update }
        return result == .newBody ? updates.isEmpty : validUpdate(updates, target)
    }

    private func invalidRoles() -> SketchError { .invalid("Feature inputs or outputs do not match its operation.") }
    private func validGeneratedOutput(_ feature: Feature, excluding reserved: CADID? = nil) -> Bool {
        guard let output = feature.outputs.first else { return true }
        return feature.outputs.count == 1 && output.disposition == .create && output.bodyId != reserved
            && output.sweepCaps == nil && output.provenanceKey == feature.parameters.generatedBodyKey(for: feature.id)
    }

    private func validUpdate(_ outputs: [FeatureOutput], _ target: BodyVersion) -> Bool {
        outputs.isEmpty || outputs == [.updating(target.bodyId)]
    }
}

public struct PartPackage: Sendable {
    public var manifest: PartManifest
    public var geometry: [String: Data]
    public init(manifest: PartManifest, geometry: [String: Data] = [:]) { self.manifest = manifest; self.geometry = geometry }
}

public enum Provenance {
    public static func imported(partKey: String, instancePath: [String], slot: Int) -> String {
        func quote(_ text: String) -> String {
            var result = "\""
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0...31: result += String(format: "\\u%04x", scalar.value)
                case 34: result += "\\\""
                case 92: result += "\\\\"
                default: result.unicodeScalars.append(scalar)
                }
            }
            return result + "\""
        }
        let tuple = "[\(quote(partKey)),[\(instancePath.map(quote).joined(separator: ","))],\(slot)]"
        return "import/\(Data(tuple.utf8).sha256Hex)"
    }
}

extension Data {
    var sha256Hex: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// SCR-03. Inert source and ownership metadata. Opening a package only reads the native history.
public struct ScriptRecipe: Codable, Equatable, Sendable {
    public let namespace: UUID
    public let source: String
    public let values: [String: Double]
    public let featureIDs, bodyIDs, componentIDs, viewIDs: [CADID]
    public let managesMotion, managesLayout: Bool

    fileprivate func validate() throws {
        let ids = featureIDs + bodyIDs + componentIDs + viewIDs
        guard source.utf8.count <= 131072, !source.isEmpty, values.count <= 128,
              values.allSatisfy({ $0.key.utf8.count <= 128 && $0.value.isFinite }),
              !featureIDs.isEmpty, Set(ids).count == ids.count else {
            throw SketchError.invalid("Invalid Script Studio recipe.")
        }
    }
}

extension PartManifest {
    /// A new namespace adds a generator. The previous one becomes regular editable features.
    public mutating func regenerate(_ model: PartManifest, namespace: UUID, source: String, values: [String: Double]) throws {
        let old = scriptRecipe?.namespace == namespace ? scriptRecipe : nil
        let recipe = ScriptRecipe(namespace: namespace, source: source, values: values,
                                  featureIDs: model.features.map(\.id), bodyIDs: model.bodies.map(\.id),
                                  componentIDs: model.components.map(\.id), viewIDs: model.savedCameraViews.map(\.id),
                                  managesMotion: model.compoundMotion != nil, managesLayout: model.explodedView != nil)
        try recipe.validate()
        func replacing<T>(_ current: [T], _ ids: [CADID]?, _ replacement: [T], _ key: KeyPath<T, CADID>) -> [T] {
            let owned = Set(ids ?? [])
            let start = current.firstIndex { owned.contains($0[keyPath: key]) } ?? current.count
            var remaining = current.filter { !owned.contains($0[keyPath: key]) }
            remaining.insert(contentsOf: replacement, at: start)
            return remaining
        }
        guard (!recipe.managesMotion || compoundMotion == nil || old?.managesMotion == true),
              (!recipe.managesLayout || explodedView == nil || old?.managesLayout == true) else {
            throw SketchError.invalid("This script needs its own motion or exploded view. Start in a new document.")
        }
        features = replacing(features, old?.featureIDs, model.features, \.id)
        bodies = replacing(bodies, old?.bodyIDs, model.bodies, \.id)
        components = replacing(components, old?.componentIDs, model.components, \.id)
        setSavedCameraViews(replacing(savedCameraViews, old?.viewIDs, model.savedCameraViews, \.id))
        if recipe.managesMotion || old?.managesMotion == true { compoundMotion = model.compoundMotion }
        if recipe.managesLayout || old?.managesLayout == true { explodedView = model.explodedView }
        let removed = Set(old?.featureIDs ?? []).subtracting(recipe.featureIDs)
        for id in removed { sketchVisibility.removeValue(forKey: id.description) }
        scriptRecipe = recipe
        try validate()
    }
}
