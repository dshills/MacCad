import MacCadSketch

/// An authored dependency target. Evaluation state and geometric references are
/// intentionally independent of this catalog.
public struct DependencyNode: Identifiable, Equatable, Sendable {
    public enum ID: Hashable, Sendable {
        case parameter(CADID), legacyParameter(String), unboundParameter(String)
        case feature(CADID), sketchEntity(CADID)
        case body(CADID), bodyVersion(BodyVersion)
        case drawing(CADID), joint(CADID), screwDrive(CADID), configuration(CADID)

        fileprivate var orderKey: String {
            switch self {
            case .parameter(let id): "0/\(id)"
            case .legacyParameter(let name): "1/\(name)"
            case .unboundParameter(let name): "1/unbound/\(name)"
            case .feature(let id): "2/\(id)"
            case .sketchEntity(let id): "3/\(id)"
            case .body(let id): "4/\(id)"
            case .bodyVersion(let version): "5/\(version.bodyId)/\(version.featureId)"
            case .drawing(let id): "6/\(id)"
            case .joint(let id): "7/\(id)"
            case .screwDrive(let id): "8/\(id)"
            case .configuration(let id): "9/\(id)"
            }
        }
    }

    public enum Kind: Sendable {
        case parameter, sketch, feature, sketchEntity, body, drawing, joint, screwDrive, configuration

        public var title: String {
            switch self {
            case .parameter: "Parameter"; case .sketch: "Sketch"; case .feature: "Feature"
            case .sketchEntity: "Sketch Entity"; case .body: "Body"; case .drawing: "Shop Drawing"
            case .joint: "Assembly Joint"; case .screwDrive: "Screw Drive"; case .configuration: "Configuration"
            }
        }
    }

    public enum Status: Sendable { case available, suppressed, missing, malformedExpression, consumed }

    public let id: ID, title: String, kind: Kind
    public fileprivate(set) var status: Status, detail: String?
}

public struct DependencyTrace: Equatable, Sendable {
    public enum Direction: Sendable { case inputs, outputs }
    public struct Entry: Identifiable, Equatable, Sendable {
        public let node, via: DependencyNode; public let distance: Int; public let relationships: [String]
        public var id: DependencyNode.ID { node.id }
    }
    public static let pageSize = 50
    public let entries: [Entry], returnsToRoot: Bool
    public var pageCount: Int { (entries.count + Self.pageSize - 1) / Self.pageSize }

    public func page(_ index: Int) -> [Entry] {
        guard (0..<pageCount).contains(index) else { return [] }
        let start = index * Self.pageSize
        return Array(entries[start..<min(entries.count, start + Self.pageSize)])
    }
}

/// Read-only structure from a single manifest snapshot. Feature edges retain
/// their exact authored producer even when it is downstream or suppressed.
public struct DependencyGraph: Sendable {
    private typealias ID = DependencyNode.ID
    private struct Edge: Sendable { let id: ID; let relationships: [String] }
    private let nodes: [ID: DependencyNode], inputs, outputs: [ID: [Edge]]
    private let parameterIDs: [String: ID], entityOwners, bodyWriters: [CADID: CADID]

    public init(_ manifest: PartManifest) { self.init(manifest, evaluated: nil) }
    /// Separates published native outputs from reserved authored records without asking the kernel to rebuild.
    public init(_ part: PartEvaluation) { self.init(part.package.manifest, evaluated: part) }

    private init(_ manifest: PartManifest, evaluated: PartEvaluation?) {
        var catalog = DependencyCatalog(manifest, evaluated: evaluated)
        catalog.read(manifest)
        nodes = catalog.nodes; parameterIDs = catalog.parameterIDs
        entityOwners = catalog.entityOwners; bodyWriters = catalog.bodyWriters
        inputs = Self.adjacency(catalog.edges, nodes: catalog.nodes, in: .inputs)
        outputs = Self.adjacency(catalog.edges, nodes: catalog.nodes, in: .outputs)
    }

    public func node(_ id: DependencyNode.ID) -> DependencyNode? { nodes[id] }

    /// Legacy expressions have name-based keys until the manifest has stored an identity.
    public func parameter(named name: String) -> DependencyNode.ID { parameterIDs[name] ?? .legacyParameter(name) }

    public func sketch(containing entity: CADID) -> DependencyNode.ID? { entityOwners[entity].map(ID.feature) }

    public func bodyWriter(for body: CADID) -> DependencyNode.ID? { bodyWriters[body].map(ID.feature) }

    public func trace(from root: DependencyNode.ID, in direction: DependencyTrace.Direction) -> DependencyTrace {
        guard let rootNode = nodes[root] else { return DependencyTrace(entries: [], returnsToRoot: false) }
        let edges = direction == .inputs ? inputs : outputs
        var seen: Set<ID> = [root], cursor = 0
        var queue = [(node: rootNode, distance: 0)]
        var entries: [DependencyTrace.Entry] = [], returnsToRoot = false
        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            for edge in edges[current.node.id] ?? [] {
                if edge.id == root { returnsToRoot = true }
                guard seen.insert(edge.id).inserted, let node = nodes[edge.id] else { continue }
                let distance = current.distance + 1
                entries.append(.init(node: node, via: current.node, distance: distance, relationships: edge.relationships))
                queue.append((node, distance))
            }
        }
        return DependencyTrace(entries: entries, returnsToRoot: returnsToRoot)
    }

    private static func adjacency(_ edges: [DependencyCatalog.Pair: Set<String>], nodes: [ID: DependencyNode],
                                  in direction: DependencyTrace.Direction) -> [ID: [Edge]] {
        var result: [ID: [Edge]] = [:]
        for (pair, roles) in edges {
            let (key, other) = direction == .inputs ? (pair.consumer, pair.source) : (pair.source, pair.consumer)
            result[key, default: []].append(Edge(id: other, relationships: roles.sorted()))
        }
        return result.mapValues { neighbors in
            neighbors.sorted { first, second in
                let a = nodes[first.id]?.title ?? "", b = nodes[second.id]?.title ?? ""
                return a == b ? first.id.orderKey < second.id.orderKey : a < b
            }
        }
    }
}

private struct DependencyCatalog {
    typealias ID = DependencyNode.ID
    struct Pair: Hashable { let source, consumer: ID }

    private let featureIndices: [CADID: Int], bodyNames: [CADID: String], versions: Set<BodyVersion>, evaluated: PartEvaluation?
    private var disabledWriters: [CADID: CADID] = [:], consumers: [CADID: CADID] = [:]
    private(set) var nodes: [ID: DependencyNode] = [:], edges: [Pair: Set<String>] = [:]
    private(set) var parameterIDs: [String: ID] = [:], entityOwners: [CADID: CADID] = [:], bodyWriters: [CADID: CADID] = [:]

    init(_ manifest: PartManifest, evaluated: PartEvaluation?) {
        featureIndices = Dictionary(manifest.features.enumerated().map { ($0.element.id, $0.offset) },
                                    uniquingKeysWith: { first, _ in first })
        bodyNames = Dictionary(manifest.bodies.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        versions = Set(manifest.features.flatMap { feature in feature.outputs.map { BodyVersion($0.bodyId, feature.id) } })
        self.evaluated = evaluated
    }

    mutating func read(_ manifest: PartManifest) {
        for parameter in manifest.parameters ?? [] {
            let id = manifest.parameterIdentity(named: parameter.name).map(ID.parameter) ?? .legacyParameter(parameter.name)
            parameterIDs[parameter.name] = id
            add(id, title: parameter.name, kind: .parameter, detail: parameter.kind.rawValue.capitalized)
        }
        for feature in manifest.features {
            let kind: DependencyNode.Kind
            if case .sketch(let sketch) = feature.parameters {
                kind = .sketch
                for entity in sketch.entities { entityOwners[entity.id] = feature.id }
            } else { kind = .feature }
            let state = evaluated?.states[feature.id]
            let detail = [kind == .feature ? feature.parameters.title : nil, state?.message == nil ? nil : state?.title]
                .compactMap { $0 }.joined(separator: " · ")
            add(.feature(feature.id), title: feature.name, kind: kind,
                status: feature.enabled ? .available : .suppressed, detail: detail.isEmpty ? nil : detail)
            readBodyWrites(feature)
        }
        let allBodies = Set(bodyNames.keys).union(versions.map(\.bodyId))
        for body in allBodies { _ = bodyNode(body) }
        for parameter in manifest.parameters ?? [] {
            guard let id = parameterIDs[parameter.name] else { continue }
            readFormula(parameter.formula, consumer: id, reason: "Parameter expression")
        }
        for (index, feature) in manifest.features.enumerated() { readFeature(feature, at: index) }
        for drawing in manifest.shopDrawings { readDrawing(drawing) }
        for joint in manifest.assemblyJoints { readJoint(joint) }
        for drive in manifest.screwDrives { readDrive(drive) }
        for configuration in manifest.configurations { readConfiguration(configuration) }
    }

    private mutating func readBodyWrites(_ feature: Feature) {
        for output in feature.outputs {
            if feature.enabled {
                consumers.removeValue(forKey: output.bodyId)
                bodyWriters[output.bodyId] = feature.id
            } else {
                disabledWriters[output.bodyId] = feature.id
            }
        }
        guard feature.enabled else { return }
        for body in feature.consumedOperands {
            bodyWriters.removeValue(forKey: body.bodyId)
            consumers[body.bodyId] = feature.id
        }
    }

    private mutating func readFeature(_ feature: Feature, at index: Int) {
        let destination = ID.feature(feature.id)
        for (inputIndex, input) in feature.inputs.enumerated() {
            guard let producer = input.producer else { continue }
            let position = featureIndices[producer]
            let relationship = input.relationship(for: feature, at: inputIndex)
            let role = position.map { $0 >= index ? "\(relationship) · downstream owner" : relationship } ?? relationship
            switch input {
            case .target(let version), .tool(let version), .face(let version, _), .edge(let version, _),
                 .vertex(let version, _), .projectedEdge(let version, _, _):
                let source = versionNode(version)
                connect(source, to: destination, as: role)
            case .pathNormal(let sketch, let entity, _):
                let source = referencedEntity(entity, in: sketch)
                connect(source, to: destination, as: role)
            case .profile, .featureSource:
                let source = featureNode(producer)
                connect(source, to: destination, as: role)
            case .datum:
                break
            }
        }
        for expression in feature.expressions {
            readFormula(expression.formula, consumer: destination, reason: expression.field.dependencyLabel(for: feature))
        }
        readEntitySelections(in: feature)
    }

    private mutating func readEntitySelections(in feature: Feature) {
        let profiles = feature.inputs.compactMap { if case .profile(let sketch) = $0 { sketch } else { nil } }
        let destination = ID.feature(feature.id)
        func connectEntities(_ ids: [CADID], on sketch: CADID?, as role: String, in catalog: inout Self) {
            guard let sketch else { return }
            for id in ids {
                let source = catalog.referencedEntity(id, in: sketch)
                catalog.connect(source, to: destination, as: role)
            }
        }
        switch feature.parameters {
        case .sweep(let parameters):
            connectEntities(parameters.pathEntityIds, on: profiles.dropFirst().first, as: "Path segment", in: &self)
        case .hole(let parameters):
            connectEntities(parameters.sketchCenters ?? [], on: profiles.first, as: "Hole center", in: &self)
        case .extrude(let parameters):
            connectEntities(parameters.profileCurveIDs ?? [], on: profiles.first, as: "Selected contour", in: &self)
            if let anchor = parameters.thinWallAnchor {
                connectEntities([anchor], on: profiles.first, as: "Wall direction", in: &self)
            }
        case .revolve(let parameters):
            connectEntities(parameters.profileCurveIDs ?? [], on: profiles.first, as: "Selected contour", in: &self)
            if let anchor = parameters.thinWallAnchor {
                connectEntities([anchor], on: profiles.first, as: "Wall direction", in: &self)
            }
            if let axis = parameters.axisEntityId {
                connectEntities([axis], on: profiles.first, as: "Axis line", in: &self)
            }
        default: break
        }
    }

    private mutating func readDrawing(_ drawing: ShopDrawingSettings) {
        let destination = ID.drawing(drawing.bodyID)
        let bodyTitle = bodyNames[drawing.bodyID] ?? "Missing Body"
        add(destination, title: "\(bodyTitle) Drawing", kind: .drawing, detail: "\(drawing.paperSize.rawValue) · \(drawing.sectionAxis.planeLabel) section")
        let body = bodyNode(drawing.bodyID)
        connect(body, to: destination, as: "Drawn body")
        if case .coordinateFormula(let formula) = drawing.sectionPosition {
            readFormula(formula, consumer: destination, reason: "Section position")
        }
        for dimension in drawing.dimensions {
            for hole in [dimension.first, dimension.second].compactMap({ $0 }) {
                let seed = featureNode(hole.featureID)
                connect(seed, to: destination, as: "Hole dimension")
                for copy in hole.copies {
                    let source = featureNode(copy.featureID)
                    connect(source, to: destination, as: "Hole dimension copy")
                }
            }
        }
        if let table = drawing.holeTable {
            var centers = table.anchors
            if let datum = table.reference { centers.append(datum) }
            for center in centers {
                let seed = featureNode(center.featureID)
                connect(seed, to: destination, as: center == table.reference ? "Hole table datum" : "Hole table")
                for copy in center.copies {
                    let source = featureNode(copy.featureID)
                    connect(source, to: destination, as: "Hole table copy")
                }
            }
        }
        for dimension in drawing.pocketDimensions {
            let cut = featureNode(dimension.cutID)
            connect(cut, to: destination, as: dimension.kind.title)
        }
    }

    private mutating func readJoint(_ joint: AssemblyJoint) {
        let destination = ID.joint(joint.id)
        add(destination, title: joint.name, kind: .joint, detail: "\(joint.kind.rawValue.capitalized) joint")
        let parent = bodyNode(joint.parent.bodyID), child = bodyNode(joint.child.bodyID)
        connect(parent, to: destination, as: "Parent anchor")
        connect(child, to: destination, as: "Child anchor")
    }

    private mutating func readDrive(_ drive: ScrewDrive) {
        let destination = ID.screwDrive(drive.id)
        add(destination, title: drive.name, kind: .screwDrive)
        let shaft = bodyNode(drive.shaft.bodyID), nut = bodyNode(drive.nut.bodyID)
        connect(shaft, to: destination, as: "Driven shaft")
        connect(nut, to: destination, as: "Driven nut")
        let shaftWriter = versionNode(drive.shaft.version), nutWriter = versionNode(drive.nut.version)
        connect(shaftWriter, to: destination, as: "Lead screw feature")
        connect(nutWriter, to: destination, as: "Matching nut feature")
    }

    private mutating func readConfiguration(_ configuration: ModelConfiguration) {
        let destination = ID.configuration(configuration.id)
        add(destination, title: configuration.name, kind: .configuration)
        for override in configuration.overrides {
            let target = parameterNode(override.parameterName, boundID: override.parameterID)
            connect(target, to: destination, as: "Overridden parameter")
            readFormula(override.formula, consumer: destination, reason: "Expression for \(nodes[target]?.title ?? override.parameterName)",
                        bindings: override.dependencyBindings)
        }
    }

    private mutating func readFormula(_ formula: ParameterFormula, consumer: ID, reason: String,
                                      bindings: [String: CADID]? = nil) {
        let captured = bindings ?? formula.parameterBindings
        let symbols: Set<String>
        do {
            symbols = try formula.references()
        } catch {
            if nodes[consumer]?.status == .available { nodes[consumer]?.status = .malformedExpression }
            nodes[consumer]?.detail = "Invalid authored expression"
            symbols = Set(captured?.keys.map { $0 } ?? [])
        }
        for symbol in symbols {
            let source: ID
            if let captured, captured[symbol] == nil {
                source = .unboundParameter(symbol)
                add(source, title: symbol, kind: .parameter, status: .missing, detail: "Unbound parameter name")
            } else {
                source = parameterNode(symbol, boundID: captured?[symbol])
            }
            connect(source, to: consumer, as: reason)
        }
    }

    private mutating func add(_ id: ID, title: String, kind: DependencyNode.Kind,
                              status: DependencyNode.Status = .available, detail: String? = nil) {
        if nodes[id] == nil { nodes[id] = DependencyNode(id: id, title: title, kind: kind, status: status, detail: detail) }
    }

    private mutating func connect(_ source: ID, to consumer: ID, as relationship: String) {
        edges[Pair(source: source, consumer: consumer), default: []].insert(relationship)
    }

    private mutating func parameterNode(_ name: String, boundID: CADID?) -> ID {
        let id = boundID.map(ID.parameter) ?? parameterIDs[name] ?? .legacyParameter(name)
        add(id, title: name, kind: .parameter, status: .missing,
            detail: boundID.map { "Missing parameter · \($0)" } ?? "Unbound parameter name")
        return id
    }

    private mutating func featureNode(_ feature: CADID) -> ID {
        let id = ID.feature(feature)
        add(id, title: "Missing Feature", kind: .feature, status: .missing, detail: feature.description)
        return id
    }

    private mutating func bodyNode(_ body: CADID) -> ID {
        let id = ID.body(body)
        if nodes[id] != nil { return id }
        let name = bodyNames[body] ?? "Unnamed Body"
        if let consumer = consumers[body] {
            add(id, title: name, kind: .body, status: .consumed, detail: "Authored consumption by \(nodes[.feature(consumer)]?.title ?? "a feature")")
            connect(.feature(consumer), to: id, as: "Consumes body")
        } else if let writer = bodyWriters[body] {
            let unpublished = evaluated.map { $0.active[body]?.featureId != writer } ?? false
            add(id, title: name, kind: .body, status: unpublished ? .missing : .available,
                detail: unpublished ? "No active solid from the authored writer" : nil)
            connect(.feature(writer), to: id, as: "Latest body writer")
        } else if let writer = disabledWriters[body] {
            add(id, title: name, kind: .body, status: .suppressed)
            connect(.feature(writer), to: id, as: "Suppressed body owner")
        } else {
            add(id, title: bodyNames[body] ?? "Missing Body", kind: .body, status: .missing, detail: body.description)
        }
        return id
    }

    private mutating func versionNode(_ version: BodyVersion) -> ID {
        let writer = featureNode(version.featureId)
        guard featureIndices[version.featureId] != nil else { return writer }
        let recorded = versions.contains(version)
        let dormant = evaluated.map { $0.states[version.featureId] == .valid && $0.versions[version] == nil } ?? false
        guard !recorded || dormant else { return writer }
        let id = ID.bodyVersion(version)
        let owner = nodes[writer]?.title ?? "the saved writer"
        let detail = recorded ? "\(owner) retained this output ID without publishing a solid" : "No such output on \(owner)"
        add(id, title: bodyNames[version.bodyId] ?? "Missing Body Output", kind: .body, status: .missing, detail: detail)
        connect(writer, to: id, as: "Recorded output owner")
        return id
    }

    /// A surviving curve leads to its owning sketch. Keep the lost curve's
    /// identity when it has been removed, including its expected sketch.
    private mutating func referencedEntity(_ entity: CADID, in sketch: CADID) -> ID {
        let owner = featureNode(sketch)
        guard entityOwners[entity] != sketch else { return owner }
        let id = ID.sketchEntity(entity)
        add(id, title: "Missing Sketch Entity", kind: .sketchEntity, status: .missing, detail: entity.description)
        connect(owner, to: id, as: "Recorded sketch owner")
        return id
    }
}

private extension FeatureInput {
    func relationship(for feature: Feature, at index: Int) -> String {
        switch self {
        case .datum: "Sketch plane"
        case .profile:
            switch feature.parameters {
            case .pathPattern: "Pattern path"
            case .pointPattern: "Pattern layout"
            case .bodySplit: "Split sketch plane"
            case .hole: "Hole layout sketch"
            case .sweep: index == 0 ? "Section sketch" : "Path sketch"
            case .loft, .hollowLoft, .loftOnBody: "Loft section"
            default: "Profile sketch"
            }
        case .pathNormal: "Path-normal sketch plane"
        case .featureSource: feature.parameters.loftMode != nil ? "Guide rail" : "Source feature"
        case .target:
            switch feature.parameters {
            case .fittedPart: "Fitted reference body"
            case .matchingNut: "Source lead screw"
            case .bodyPattern, .pathPattern, .pointPattern, .bodyMirror, .bodyInstance: "Source body"
            default: "Target body"
            }
        case .tool: "Tool body"
        case .face:
            switch feature.parameters {
            case .extrude(let parameters) where parameters.extent == .toFace: "End face"
            case .shell: "Opening face"
            case .hole: index == 2 ? "End face" : "Entry face"
            default: "Support face"
            }
        case .edge:
            switch feature.parameters {
            case .revolve: "Axis edge"
            case .socketHeadFastener: "Fastener seat"
            default: "Edge reference"
            }
        case .vertex: "Sketch plane vertex"
        case .projectedEdge: "Projected edge"
        }
    }
}

private extension ModelInputError.Field {
    func dependencyLabel(for feature: Feature) -> String {
        switch self {
        case .amount:
            return switch feature.parameters {
            case .extrude: "Extrude depth"
            case .revolve: "Revolve angle"
            case .fillet, .cornerFillet, .variableFillet: "Fillet radius"
            case .loft, .hollowLoft, .loftOnBody, .sweep, .shell, .fittedPart: "Wall thickness"
            case .draft: "Draft angle"
            case .sheetMetal: "Sheet thickness"
            default: "Driving amount"
            }
        case .punchAlong(let id), .punchAcross(let id), .punchDiameter(let id), .punchSpan(let id),
             .punchLength(let id), .punchWidth(let id), .punchAlongPitch(let id), .punchAcrossPitch(let id), .punchRowOffset(let id), .punchGridAngle(let id),
             .punchCenterAlong(let id), .punchCenterAcross(let id), .punchSweep(let id), .punchRotation(let id):
            let dimension = switch self {
            case .punchAlong: "along"; case .punchAcross: "across"; case .punchLength: "window length"
            case .punchWidth: "window width"; case .punchAlongPitch: "along pitch"; case .punchAcrossPitch: "across pitch"
            case .punchRowOffset: "row offset"; case .punchGridAngle: "grid angle"; case .punchCenterAlong: "ring center along"
            case .punchCenterAcross: "ring center across"; case .punchSweep: "ring sweep"; case .punchRotation: "rotation"
            case .punchSpan: "center distance"; default: "diameter"
            }
            if case .sheetMetal(let sheet) = feature.parameters, let i = sheet.punchSeeds.firstIndex(where: { $0.id == id }) {
                if sheet.punchSeeds[i].kind == .keyhole {
                    if case .punchWidth = self { return "Punch \(i + 1) neck width" }
                    if case .punchDiameter = self { return "Punch \(i + 1) head diameter" }
                }
                return "Punch \(i + 1) \(dimension)"
            }
            return "Punch \(dimension)"
        case .rolled(let key): return "Roll " + key.title.lowercased()
        case .frame(let key): return "Frame " + key.title.lowercased()
        case .stationCoordinate(let station, let axis):
            let prefix = if case .spatial(.surface) = feature.parameters { "Surface pole" } else { "Station" }
            return "\(prefix) \(station) " + ([0: "X", 1: "Y", 2: "Z"][axis] ?? "?")
        case .cornerRadius(let i): return "Corner edge \(i + 1) radius"
        case .cornerSetback(let i): return "Corner edge \(i + 1) setback"
        case .sheetWidth: return "Sheet width"; case .sheetRadius: return "Inside bend radius"; case .sheetKFactor: return "K-factor"
        case .flange(let edge, let key): return "\(edge.rawValue.capitalized) flange \(key.title)"
        case .sheetRun(let index):
            if case .sheetMetal(let sheet) = feature.parameters, sheet.runBasis == .outside { return "Outside leg \(index + 1)" }
            return "Straight run \(index + 1)"
        case .sheetBendDeduction(let index): return "Bend \(index + 1) deduction"
        case .sheetBendAllowance(let index): return "Bend \(index + 1) allowance"
        case .sheetBendKFactor(let index): return "Bend \(index + 1) K-factor"
        case .sheetBendRadius(let index): return "Bend \(index + 1) inside radius"
        case .sheetBend(let index): return "Bend \(index + 1) angle"
        case .sketchDimension: return "Driving sketch dimension"
        case .rotation: return "Rotation"; case .translation: return "Translation"; case .pivot: return "Pivot"
        default:
            let name = String(describing: self)
            return name.dropFirst().reduce(into: String(name.prefix(1)).uppercased()) { title, letter in
                if letter.isUppercase && title.last?.isUppercase != true { title.append(" ") }
                title.append(letter)
            }
        }
    }
}
