import Foundation
import MacCadCore
import MacCadSketch
import simd

extension PartEvaluation {
    func repeatHoleSeedCenter(_ hole: HoleParameters, source: Feature) -> Point2? {
        guard let centers = hole.sketchCenters else { return hole.center }
        guard case .profile(let sketchID)? = source.inputs.last, let layout = sketches[sketchID],
              let entry = holeLayoutFrames[source.id] else { return nil }
        return SceneDocument.projectedHoleCenters(centers, from: layout, onto: entry).first
    }

    func drawingHoleParameters(for feature: Feature) -> HoleParameters? {
        if case .hole(let hole) = feature.parameters { return hole }
        guard case .repeatFeature(let repeatParameters) = feature.parameters,
              let id = feature.repeatSourceID, let source = package.manifest.features.first(where: { $0.id == id }),
              case .hole(let hole) = source.parameters,
              let frame = repeatSourceFrames[feature.id],
              let center = repeatHoleSeedCenter(hole, source: source) else { return nil }
        return try? HoleParameters(frame: frame, center: center, diameter: hole.diameter, depth: hole.depth,
                                   entrance: hole.entrance, pattern: repeatParameters.cutPattern,
                                   drillPointAngle: hole.drillPointAngle, preset: hole.preset,
                                   multipleTargets: feature.repeatTargets.count > 1)
    }

    func drawingHoleDiagnostics(for feature: Feature, on stock: BodyVersion? = nil) -> CutPatternDiagnostics? {
        if feature.repeatSourceID != nil { return repeatDrawingCutDiagnostics(for: feature.id, on: stock) }
        if feature.isScopedHole || feature.isSketchPlaneHole, let stock {
            return scopedCutRemovals[feature.id]?.first { $0.target == stock }?.patternDiagnostics
        }
        return patternCutDiagnostics[feature.id]
    }
}

struct ShopDrawingCenter: Identifiable, Sendable {
    let id: ShopDrawingHoleCenter
    let label: String
    let world: SIMD3<Double>
    var aliasIDs: Set<ShopDrawingHoleCenter> = []
    var sketchCenterOrdinal: Int? = nil

    var positionLabel: String { Self.positionLabel(for: id.position, sketchCenterOrdinal: sketchCenterOrdinal) }

    fileprivate static func positionLabel(for position: ShopDrawingHoleCenter.Position, sketchCenterOrdinal: Int?) -> String {
        switch position {
        case .seed: "Hole center"
        case .rectangular(let row, let column): "Row \(row), column \(column)"
        case .circular(let instance): "Instance \(instance)"
        case .sketchCenter: sketchCenterOrdinal.map { "Sketch center \($0)" } ?? "Sketch center"
        }
    }

    func represents(_ reference: ShopDrawingHoleCenter) -> Bool {
        id == reference || aliasIDs.contains(reference)
    }
}

struct ShopDrawingHole: Sendable {
    struct BoltCircle: Sendable {
        let center: SIMD3<Double>
        let radius: Double
    }

    let id: CADID
    let title: String
    let lines: [String]
    let centers: [ShopDrawingCenter]
    let outward: SIMD3<Double>
    let entranceRadius: Double
    let boltCircle: BoltCircle?
    let issue: String?

    var tableCut: ShopHoleTable.Cut?
    var anchors: [SIMD3<Double>] { centers.map(\.world) }

    func isEndOn(in view: ShopDrawingSheet.View) -> Bool {
        issue == nil && simd_dot(outward, view.towardViewer) > 0 &&
            simd_length(simd_cross(outward, view.towardViewer)) <= sin(SketchSolver.angularTolerance)
    }

    func placed(by pose: AssemblyRigidPose) -> Self {
        let centers = centers.map {
            ShopDrawingCenter(id: $0.id, label: $0.label, world: pose.point($0.world), aliasIDs: $0.aliasIDs,
                              sketchCenterOrdinal: $0.sketchCenterOrdinal)
        }
        let circle = boltCircle.map { BoltCircle(center: pose.point($0.center), radius: $0.radius) }
        return Self(id: id, title: title, lines: lines, centers: centers, outward: pose.rotation.act(outward),
                    entranceRadius: entranceRadius, boltCircle: circle, issue: issue, tableCut: tableCut)
    }
}

struct ShopDrawingThread: Sendable {
    struct Entry: Sendable {
        let center: SIMD3<Double>
        let outward: SIMD3<Double>
        let radius: Double
    }

    private struct StartNote: Sendable {
        let point: SIMD3<Double>
        let unit: LengthUnit

        var text: String {
            func length(_ value: Double) -> String { "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)" }
            return "Start X \(length(point.x)) · Y \(length(point.y)) · Z \(length(point.z))"
        }
    }

    let id: CADID
    let title: String
    private let notes: [String]
    private let start: StartNote?
    let entry: Entry?
    let issue: String?

    var lines: [String] {
        guard let start else { return notes }
        return notes + [start.text]
    }

    private init(id: CADID, title: String, notes: [String], start: StartNote? = nil, entry: Entry?, issue: String?) {
        self.id = id; self.title = title; self.notes = notes; self.start = start; self.entry = entry; self.issue = issue
    }

    func placed(by pose: AssemblyRigidPose) -> Self {
        let entry = entry.map { Entry(center: pose.point($0.center), outward: pose.rotation.act($0.outward), radius: $0.radius) }
        let start = start.map { StartNote(point: pose.point($0.point), unit: $0.unit) }
        return Self(id: id, title: title, notes: notes, start: start, entry: entry, issue: issue)
    }

    private struct Placement {
        var center: SIMD3<Double>
        var inward: SIMD3<Double>
        var scale = 1.0
        var isRightHanded = true

        mutating func place(_ placement: BodyCopyPlacement) {
            switch placement {
            case .move(let rotation, let translation):
                center = rotation.act(center) + translation
                inward = rotation.act(inward)
            case .reflection(let origin, let normal):
                let offset = center - origin
                center -= 2 * simd_dot(offset, normal) * normal
                inward -= 2 * simd_dot(inward, normal) * normal
                isRightHanded.toggle()
            }
        }
    }

    private enum Retention {
        case retained(Placement)
        case discarded
        case changed(String)
    }

    @MainActor
    static func resolve(for body: EvaluatedBody, in part: PartEvaluation, history: BodyFeatureGraph? = nil,
                        using geometry: GeometryService) async throws -> [Self] {
        let unit = part.package.manifest.displayLengthUnit
        func length(_ value: Double) -> String { "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)" }
        let history = history ?? BodyFeatureGraph(of: body, in: part)
        let bodyNames = BodyDisplayNames(part.package.manifest.bodies)
        var threads: [Self] = []
        for feature in part.package.manifest.features {
            guard feature.enabled, case .thread(let parameters) = feature.parameters,
                  case .target(let target)? = feature.inputs.first else { continue }
            let source = BodyVersion(target.bodyId, feature.id)
            guard target.bodyId == body.id || history.contains(source) else { continue }
            try Task.checkCancellation()
            func unavailable(_ issue: String, title: String? = nil) -> Self {
                Self(id: feature.id, title: title ?? feature.name, notes: [], entry: nil, issue: issue)
            }
            guard part.states[feature.id] == .valid, let threaded = part.versions[source] else {
                threads.append(unavailable(part.states[feature.id]?.message ?? "The Thread result is unavailable."))
                continue
            }
            guard let stock = part.versions[target], history.contains(source) else {
                threads.append(unavailable("The authored thread cannot be verified on the current body."))
                continue
            }
            do {
                let occurrences = try history.occurrences(from: source, in: part)
                guard !occurrences.isEmpty else {
                    threads.append(unavailable("The authored thread cannot be verified on the current body."))
                    continue
                }
                let input = try feature.validatedThreadInputs()
                let support = try await geometry.threadSupport(stock.scene.solid, wall: input.wall, start: input.rim)
                let original = Placement(center: support.startCenter, inward: support.inward, isRightHanded: parameters.hand == .right)
                let entryRadius: Double?
                if parameters.usesAdvancedGeometry {
                    do {
                        entryRadius = try await geometry.threadEntryRadius(of: threaded.scene.solid, stockDiameter: support.stockDiameter,
                            startCenter: support.startCenter, inward: support.inward, isInternal: support.isInternal, parameters: parameters)
                    } catch is CancellationError { throw CancellationError() }
                    catch { entryRadius = nil }
                } else { entryRadius = support.stockDiameter / 2 }
                var notesByPlacement: [[BodyFeatureHistory.PlacementStep]: Int] = [:]
                func record(_ note: Self, for placement: [BodyFeatureHistory.PlacementStep]) {
                    if let index = notesByPlacement[placement] {
                        if threads[index].issue != nil, note.issue == nil { threads[index] = note }
                    } else {
                        notesByPlacement[placement] = threads.count
                        threads.append(note)
                    }
                }
                for occurrence in occurrences {
                    let steps = occurrence.subsequentSteps
                    // An Intersect can reach the same source through both operands.
                    // Identical placement steps also keep the same helical phase.
                    let placementKey = BodyFeatureHistory.placementKey(for: steps, joinedCopies: occurrence.joinedCopies)
                    let labels = steps.compactMap { occurrence.joinedCopies[$0.feature.id]?.label ?? $0.booleanToolLabel(using: bodyNames) }
                    let title = ([feature.name] + labels).joined(separator: " · ")
                    do {
                        let result = try await retention(of: original, stock: stock.scene.solid, threaded: threaded.scene.solid,
                                                         input: input, parameters: parameters, steps: steps,
                                                         selection: occurrence.joinedCopies,
                                                         part: part, geometry: geometry)
                        let placement: Placement
                        switch result {
                        case .discarded:
                            continue
                        case .changed(let reason):
                            record(unavailable(reason, title: title), for: placementKey)
                            continue
                        case .retained(let retained): placement = retained
                        }
                        let entry = entryRadius.map {
                            Entry(center: placement.center, outward: -placement.inward, radius: $0 * placement.scale)
                        }
                        let start = placement.center + placement.inward * (parameters.firstHelicalCenterOffset * placement.scale)
                        let diameter = Dimensions.format(parameters.nominalDiameter * placement.scale, unit: .mm)
                        let pitch = Dimensions.format(parameters.pitch * placement.scale, unit: .mm)
                        let designation: String = if let size = parameters.size {
                            placement.scale == 1 ? size.label : "Ø\(diameter) mm × \(pitch) mm"
                        } else { "M\(diameter) × \(pitch)" }
                        let form = support.isInternal ? "Internal" : "External"
                        let hand = placement.isRightHanded ? "Right-hand" : "Left-hand"
                        let depth = min(parameters.length, support.availableLength) * placement.scale
                        var notes = ["\(designation) · \(form) · \(hand)", "Threaded length \(length(depth))"]
                        if parameters.usesAdvancedGeometry {
                            notes.append("Start offset \(length((parameters.startOffset ?? 0) * placement.scale))")
                        }
                        record(Self(id: feature.id, title: title, notes: notes, start: StartNote(point: start, unit: unit),
                                    entry: entry, issue: nil), for: placementKey)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        record(unavailable("The threaded region could not be verified. \(error.localizedDescription)", title: title),
                               for: placementKey)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                threads.append(unavailable("The threaded region could not be verified. \(error.localizedDescription)"))
            }
        }
        try Task.checkCancellation()
        return threads
    }

    private static func retention(of original: Placement, stock: Solid, threaded: Solid,
                                  input: (target: BodyVersion, wall: String, rim: String), parameters: ThreadParameters,
                                  steps: some Sequence<BodyFeatureHistory.Step>,
                                  selection: [CADID: JoinedBodyCopy], part: PartEvaluation,
                                  geometry: GeometryService) async throws -> Retention {
        var placement = original
        var previous = threaded
        var issue: String?
        var intersectionOperands: Set<BodyVersion> = []
        for step in steps {
            try Task.checkCancellation()
            let current = step.body.scene.solid
            let intersects = if case .boolean(.intersect, _, _) = step.feature.parameters { true } else { false }
            if !intersects { intersectionOperands.removeAll(keepingCapacity: true) }
            if let copy = step.copy {
                placement.place(copy)
            } else if step.feature.isRigidTransform {
                guard let move = BlueprintRigidPlacement(movesAlong: [(step.feature, step.body)], in: part) else {
                    return .changed("The thread’s current placement could not be verified.")
                }
                placement.place(.move(rotation: move.rotation, translation: move.translation))
            } else if case .bodyScale(let parameters) = step.feature.parameters {
                guard let pivot = part.resolvedBodyScalePivots[step.feature.id] else {
                    return .changed("The thread’s current scale could not be verified.")
                }
                placement.center = pivot + parameters.factor * (placement.center - pivot)
                placement.scale *= parameters.factor
                guard placement.scale.isFinite, placement.scale > 0, placement.center.x.isFinite,
                      placement.center.y.isFinite, placement.center.z.isFinite else {
                    return .changed("The thread’s current placement could not be verified.")
                }
            } else {
                if let split = step.splitSide {
                    let relation = try await geometry.threadSplitRelation(stock: stock, wall: input.wall, start: input.rim,
                                                                          parameters: parameters, startCenter: placement.center,
                                                                          inward: placement.inward, lengthScale: placement.scale,
                                                                          planeOrigin: split.origin, retainedNormal: split.inward)
                    switch relation {
                    case .discarded: return .discarded
                    case .retained:
                        previous = current
                        continue
                    case .intersects: break
                    }
                }
                if intersects {
                    guard case .target(let target)? = step.feature.inputs.first else {
                        return .changed("The Intersect input could not be verified.")
                    }
                    let incoming = step.booleanTool ?? target
                    let operands = [target] + step.feature.booleanTools
                    let otherVersions = operands.filter { $0 != incoming }
                    let otherOperands = otherVersions.compactMap { part.versions[$0]?.scene.solid }
                    guard operands.contains(incoming), part.versions[incoming]?.scene.solid === previous,
                          !otherOperands.isEmpty, otherOperands.count == otherVersions.count else {
                        return .changed("The Intersect operands could not be verified.")
                    }
                    // A consecutive Common remains inside each exact prior operand.
                    // Reusing only those operands preserves the incoming material.
                    let alreadyClipped = intersectionOperands.isSuperset(of: otherVersions)
                    intersectionOperands.formUnion(operands)
                    if alreadyClipped {
                        previous = current
                        continue
                    }
                    switch try await geometry.threadIntersectionRelation(
                        stock: stock, current: current, wall: input.wall, start: input.rim, parameters: parameters,
                        startCenter: placement.center, inward: placement.inward, lengthScale: placement.scale, otherOperands: otherOperands) {
                    case .discarded: return .discarded
                    case .retained:
                        previous = current
                        continue
                    case .intersects: break
                    }
                }
                var otherOperands = part.joinedBodyCopies[step.feature.id]?.map(\.solid) ?? []
                if case .boolean(.union, _, _) = step.feature.parameters, issue == nil {
                    guard case .target(let target)? = step.feature.inputs.first else {
                        return .changed("The Union target could not be verified.")
                    }
                    let incoming = step.booleanTool ?? target
                    let operands = [target] + step.feature.booleanTools
                    let otherVersions = operands.filter { $0 != incoming }
                    otherOperands = otherVersions.compactMap { part.versions[$0]?.scene.solid }
                    guard operands.contains(incoming), part.versions[incoming]?.scene.solid === previous,
                          otherOperands.count == otherVersions.count else {
                        return .changed("The Union operands could not be verified.")
                    }
                }
                if let copy = selection[step.feature.id] {
                    otherOperands.removeAll { $0 === copy.solid }
                    otherOperands.append(previous)
                    placement.place(copy.placement)
                    previous = copy.solid
                }
                if issue == nil {
                    do {
                        let unchanged = try await geometry.threadRegionUnchanged(stock: stock, previous: previous, current: current,
                                                                                 wall: input.wall, start: input.rim, parameters: parameters,
                                                                                 startCenter: placement.center, inward: placement.inward,
                                                                                 lengthScale: placement.scale, addedBodies: otherOperands)
                        if !unchanged {
                            issue = intersects || step.splitSide != nil ? "\(step.feature.name) crosses the threaded region."
                                : "Later modeling changed the threaded region."
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        issue = "The threaded region could not be verified. \(error.localizedDescription)"
                    }
                }
            }
            previous = current
        }
        return issue.map(Retention.changed) ?? .retained(placement)
    }

    nonisolated static func visibleEntries(of threads: [Self], in view: ShopDrawingSheet.View,
                               arcs: [GeometryService.DrawingCircularArc]) -> [Int: SIMD3<Double>] {
        let tolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        var entries: [Int: SIMD3<Double>] = [:]
        for (index, thread) in threads.enumerated() {
            guard let entry = thread.entry, simd_dot(entry.outward, view.towardViewer) > angularTolerance else { continue }
            let arc = arcs.first {
                abs($0.radius - entry.radius) <= tolerance && simd_distance($0.center, entry.center) <= tolerance &&
                    simd_length(simd_cross(entry.outward, $0.normal)) <= angularTolerance
            }
            entries[index] = arc?.point
        }
        return entries
    }
}

struct ShopDrawingResolvedDimension: Sendable {
    struct Guide: Sendable {
        let from: SIMD2<Double>
        let to: SIMD2<Double>
        let witness: SIMD2<Double>?
        let marksBound: Bool
    }

    let definition: ShopDrawingDimension
    let value: Double?
    let points: [ShopDrawingCenter]
    /// Endpoint on the chosen projected body bound, relative to the sheet's origin.
    let bound: SIMD2<Double>?
    let issue: String?

    func guide(relativeTo origin: SIMD3<Double>) -> Guide? {
        let view = ShopDrawingSheet.View(dimensionView: definition.view)
        guard value != nil, let first = points.first else { return nil }
        let start = view.project(first.world - origin)
        if let bound { return Guide(from: start, to: bound, witness: nil, marksBound: true) }
        guard points.count == 2 else { return nil }
        let second = view.project(points[1].world - origin)
        let end: SIMD2<Double> = switch definition.kind {
        case .horizontalSpacing: SIMD2(second.x, start.y)
        case .verticalSpacing: SIMD2(start.x, second.y)
        default: second
        }
        return Guide(from: start, to: end, witness: end == second ? nil : second, marksBound: false)
    }
}

extension ShopDrawingSheet {
    func centers(for view: ShopDrawingDimension.View) -> [ShopDrawingCenter] {
        centers(in: View(dimensionView: view))
    }

    func centerPickerLabels(for view: ShopDrawingDimension.View) -> [ShopDrawingHoleCenter: String] {
        let visibleCenters = centers(for: view)
        let visibleIDs = Set(visibleCenters.map(\.id))
        var numberByID: [ShopDrawingHoleCenter: Int] = [:]
        var numbersByPosition: [String: Set<Int>] = [:]
        for (offset, hole) in holes.enumerated() {
            let number = offset + 1
            for center in hole.centers where visibleIDs.contains(center.id) {
                numberByID[center.id] = number
                numbersByPosition[center.positionLabel, default: []].insert(number)
            }
        }
        return visibleCenters.reduce(into: [:]) { labels, center in
            let position = center.positionLabel
            if let number = numberByID[center.id], numbersByPosition[position, default: []].count > 1 {
                labels[center.id] = "\(position) · Callout \(number)"
            } else {
                labels[center.id] = position
            }
        }
    }

    private func centers(in view: View) -> [ShopDrawingCenter] {
        let visible = visibleEntries[view, default: [:]]
        return holes.filter { $0.isEndOn(in: view) }.flatMap(\.centers).filter { visible[$0.id] != nil }
    }

    func standaloneCenterMarks(in view: View, excluding labeledCenters: [ShopDrawingCenter] = []) -> [ShopDrawingCenter] {
        var marked = Set(labeledCenters.map { view.project($0.world - origin) })
        return centers(in: view).filter { marked.insert(view.project($0.world - origin)).inserted }
    }

    func boltCircles(in view: View) -> [ShopDrawingHole.BoltCircle] {
        guard let visible = visibleEntries[view] else { return [] }
        let tolerance = SketchSolver.linearTolerance
        var circles: [ShopDrawingHole.BoltCircle] = []
        for hole in holes where hole.isEndOn(in: view) {
            guard let circle = hole.boltCircle, hole.centers.filter({ visible[$0.id] != nil }).count >= 2 else { continue }
            let center = view.project(circle.center - origin)
            guard !circles.contains(where: {
                abs($0.radius - circle.radius) <= tolerance &&
                    simd_distance(view.project($0.center - origin), center) <= tolerance
            }) else { continue }
            circles.append(circle)
        }
        return circles
    }

    func repairViews(for dimension: ShopDrawingDimension) -> [ShopDrawingDimension.View] {
        guard resolve(dimension).issue != nil else { return [] }
        return ShopDrawingDimension.View.allCases.filter { view in
            guard view != dimension.view,
                  let alternative = try? ShopDrawingDimension(id: dimension.id, view: view, kind: dimension.kind,
                                                             first: dimension.first, second: dimension.second,
                                                             tolerance: dimension.tolerance) else { return false }
            return resolve(alternative).value != nil
        }
    }

    func resolve(_ dimension: ShopDrawingDimension) -> ShopDrawingResolvedDimension {
        func unavailable(_ issue: String) -> ShopDrawingResolvedDimension {
            ShopDrawingResolvedDimension(definition: dimension, value: nil, points: [], bound: nil, issue: issue)
        }

        let view = View(dimensionView: dimension.view)
        let centers = centers(for: dimension.view)
        guard let first = centers.first(where: { $0.represents(dimension.first) }) else {
            return unavailable("The first hole center has no visible entry rim in the \(view.title) view.")
        }

        let tolerance = SketchSolver.linearTolerance
        switch dimension.kind {
        case .centerSpacing, .horizontalSpacing, .verticalSpacing:
            guard let secondID = dimension.second, let second = centers.first(where: { $0.represents(secondID) }) else {
                return unavailable("The second hole center has no visible entry rim in the \(view.title) view.")
            }
            guard first.id != second.id else { return unavailable("Choose two different hole centers in the \(view.title) view.") }
            let delta = view.project(second.world - first.world)
            let distance: Double
            if dimension.kind == .centerSpacing {
                distance = simd_length(delta)
                guard distance > tolerance else {
                    return unavailable("The two hole centers coincide in the \(view.title) view.")
                }
            } else {
                distance = abs(dimension.kind == .horizontalSpacing ? delta.x : delta.y)
            }
            guard distance.isFinite else {
                return unavailable("The distance between the hole centers is unavailable in the \(view.title) view.")
            }
            return ShopDrawingResolvedDimension(definition: dimension, value: distance, points: [first, second], bound: nil, issue: nil)
        case .fromLeft, .fromRight, .fromBottom, .fromTop:
            let axis = dimension.kind == .fromLeft || dimension.kind == .fromRight ? 0 : 1
            let fromMaximum = dimension.kind == .fromRight || dimension.kind == .fromTop
            let extent = view.extents(of: size)[axis]
            let projected = view.project(first.world - origin)
            let edge = fromMaximum ? extent / 2 : -extent / 2
            let offset = fromMaximum ? edge - projected[axis] : projected[axis] - edge
            guard offset.isFinite, offset >= -tolerance, offset <= extent + tolerance else {
                return unavailable("The hole center falls outside the body extents in the \(view.title) view.")
            }
            var bound = projected
            bound[axis] = edge
            return ShopDrawingResolvedDimension(definition: dimension, value: min(max(0, offset), extent), points: [first],
                                                bound: bound, issue: nil)
        }
    }
}

@MainActor
enum ShopDrawingHoles {
    static func resolve(for body: EvaluatedBody, in part: PartEvaluation, history: BodyFeatureGraph? = nil,
                        using geometry: GeometryService) async throws -> [ShopDrawingHole] {
        guard part.active[body.id] == body.version, part.versions[body.version]?.scene.mesh.id == body.scene.mesh.id else {
            throw ModelInputError("The drawing body has changed. Regenerate the drawing.", fields: .target)
        }
        var drawings: [ShopDrawingHole] = []
        let unit = part.package.manifest.displayLengthUnit
        let history = history ?? BodyFeatureGraph(of: body, in: part)
        let features = part.package.manifest.features
        let records = Dictionary(uniqueKeysWithValues: features.map { ($0.id, $0) })
        let sources = features.flatMap { feature -> [(Feature, BodyVersion)] in
            guard feature.enabled else { return [] }
            let targets: [BodyVersion]
            if case .hole = feature.parameters {
                targets = feature.holeTargets
            } else if let seed = feature.repeatSourceID {
                if let source = records[seed], case .hole = source.parameters {
                    targets = feature.repeatTargets
                } else if records[seed] == nil, part.states[feature.id] != .valid {
                    targets = feature.repeatTargets
                } else { return [] }
            } else { return [] }
            return targets.compactMap { target in
                let version = BodyVersion(target.bodyId, feature.id)
                return target.bodyId == body.id || history.contains(version) ? (feature, version) : nil
            }
        }
        for (feature, drilled) in sources {
            try Task.checkCancellation()

            func unavailable(_ message: String, title: String? = nil) -> ShopDrawingHole {
                ShopDrawingHole(id: feature.id, title: title ?? feature.name, lines: [], centers: [],
                                outward: .zero, entranceRadius: 0, boltCircle: nil, issue: message)
            }

            let state = part.states[feature.id]
            guard state == .valid else {
                drawings.append(unavailable(state?.message ?? "\(feature.name) is unavailable."))
                continue
            }
            guard let hole = part.drawingHoleParameters(for: feature) else {
                drawings.append(unavailable("The hole source geometry could not be resolved."))
                continue
            }
            let paths: [BlueprintHolePath]
            do {
                paths = try BlueprintHolePath.resolve(from: drilled, to: body, in: part, history: history)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drawings.append(unavailable(error.localizedDescription))
                continue
            }

            let targets = feature.repeatSourceID == nil ? feature.holeTargets : feature.repeatTargets
            let localStock = targets.first { $0.bodyId == drilled.bodyId }
            let diagnostics = part.drawingHoleDiagnostics(for: feature, on: localStock)
            let positions = HoleCutPositions(hole: hole, diagnostics: diagnostics)
            let references: [ShopDrawingHoleCenter.Position]
            if let pattern = hole.pattern {
                references = pattern.holePositions.map { position in
                    switch position {
                    case .rectangular(let row, let column): .rectangular(row: row, column: column)
                    case .circular(let instance): .circular(instance: instance)
                    }
                }
            } else if let sketchCenters = hole.sketchCenters {
                references = sketchCenters.map(ShopDrawingHoleCenter.Position.sketchCenter)
            } else {
                references = [.seed]
            }
            let excluded = positions.excluded
            let included = part.holeCutPositionOffsets[drilled] ?? Set(references.indices.filter { !excluded.contains($0 + 1) })
            let pathsByPlacement = Dictionary(grouping: paths, by: \.placementKey)
            var visited: Set<[BodyFeatureHistory.PlacementStep]> = []
            for path in paths where visited.insert(path.placementKey).inserted {
                try Task.checkCancellation()
                let title = ([feature.name] + path.copyLabels).joined(separator: " · ")
                let equivalentPaths = pathsByPlacement[path.placementKey] ?? [path]
                var retained: Set<Int> = [], discarded: Set<Int> = [], damaged: Set<Int> = []
                var reportsClipping = false
                var verificationIssue: String?
                for equivalent in equivalentPaths {
                    try Task.checkCancellation()
                    do {
                        switch try await equivalent.cavityRetention(using: geometry) {
                        case .unchanged: retained.formUnion(included)
                        case .changed: verificationIssue = verificationIssue ?? "Later modeling changed the Hole cavity."
                        case .clipped(let positions):
                            reportsClipping = true
                            retained.formUnion(positions.retained)
                            damaged.formUnion(positions.damaged)
                            discarded.formUnion(included.subtracting(positions.retained).subtracting(positions.damaged))
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        verificationIssue = verificationIssue ?? "The Hole cavity could not be verified. \(error.localizedDescription)"
                    }
                }
                // Keep target-first IDs and let exact evidence from an equivalent
                // route verify the same authored position.
                damaged.subtract(retained)
                if equivalentPaths.count > 1, !discarded.isEmpty {
                    do {
                        // After a join, another path can contribute material where
                        // an earlier Intersect removed the entire opening.
                        discarded = try await path.positionsClearOfResult(discarded, using: geometry)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        discarded.removeAll()
                        verificationIssue = verificationIssue ?? "The Hole cavity could not be verified. \(error.localizedDescription)"
                    }
                }
                damaged.subtract(discarded)
                let unresolved = included.subtracting(retained).subtracting(discarded).subtracting(damaged)
                let frame = path.frame, scale = path.lengthScale
                let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: path.sketchCenters)
                guard guide.centers.count == references.count, let entranceRadius = guide.radii.last else {
                    drawings.append(unavailable("The Hole’s authored positions could not be resolved.", title: title))
                    continue
                }
                func label(at index: Int) -> String {
                    let position = references[index]
                    guard position != .seed else { return title }
                    let name = ShopDrawingCenter.positionLabel(for: position, sketchCenterOrdinal: index + 1)
                    return "\(title) · \(name)"
                }
                func center(at index: Int, world: SIMD3<Double>) -> ShopDrawingCenter {
                    let id = ShopDrawingHoleCenter(featureID: feature.id, position: references[index], copies: path.copies)
                    let aliases = Set(equivalentPaths.dropFirst().map {
                        ShopDrawingHoleCenter(featureID: feature.id, position: references[index], copies: $0.copies)
                    }).subtracting([id])
                    let ordinal: Int? = if case .sketchCenter = id.position { index + 1 } else { nil }
                    return ShopDrawingCenter(id: id, label: label(at: index), world: world,
                                             aliasIDs: aliases, sketchCenterOrdinal: ordinal)
                }
                var unavailablePositions = damaged.sorted().map { index in
                    unavailable("The Hole cavity changed on this body.", title: label(at: index))
                }
                if !unresolved.isEmpty || (!reportsClipping && retained.isEmpty) {
                    unavailablePositions.append(unavailable(verificationIssue ?? "The Hole has no verified cut positions.", title: title))
                }
                guard !retained.isEmpty else {
                    drawings += unavailablePositions
                    continue
                }
                var verifiedPreset: HolePreset?
                if let preset = hole.preset {
                    var proven: Set<Int> = []
                    for equivalent in equivalentPaths {
                        proven.formUnion(try await equivalent.verifiedPresetPositions(retained.subtracting(proven), using: geometry))
                        if proven.isSuperset(of: retained) { verifiedPreset = preset; break }
                    }
                }
                func authoredLines(count: Int?) -> [String] {
                    BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: path.diagnostics,
                                            lengthScale: scale, angularSense: path.angularSense,
                                            retainedCount: count, verifiedPreset: verifiedPreset,
                                            includesExistingSeed: feature.repeatSourceID != nil).lines
                }
                let boltCircle: ShopDrawingHole.BoltCircle? = if case .circular(let pattern)? = hole.pattern {
                    .init(center: frame.world(pattern.center * scale),
                          radius: (hole.pitchCircle.map { $0.diameter / 2 } ?? simd_distance(pattern.center, hole.center)) * scale)
                } else { nil }
                if path.stackedPositions != nil {
                    let mouths = try await path.verifiedStackedMouths(at: retained, using: geometry)
                    let unverified = retained.subtracting(mouths.map(\.position))
                    unavailablePositions += unverified.sorted().map { index in
                        unavailable("No local entry rim could be verified on this stock body.", title: label(at: index))
                    }
                    for group in BlueprintHolePath.StackedMouth.groups(mouths) {
                        guard let first = group.first else { continue }
                        let style = first.style
                        let measuredLabel = if feature.repeatSourceID != nil { "Repeated Hole" }
                            else if feature.isSketchPlaneHole { "Sketch Plane Hole" } else { "Stacked Hole" }
                        let lines = style.usesAuthoredDimensions ? authoredLines(count: group.count)
                            : style.measuredLines(count: group.count, unit: unit, label: measuredLabel)
                        let centers = group.map { center(at: $0.position, world: $0.world) }
                        let localCircle: ShopDrawingHole.BoltCircle? = boltCircle.flatMap { circle in
                            let shift = simd_dot(first.world - circle.center, path.outward)
                            guard group.allSatisfy({
                                abs(simd_dot($0.world - first.world, path.outward)) <= SketchSolver.linearTolerance
                            }) else { return nil }
                            return .init(center: circle.center + shift * path.outward, radius: circle.radius)
                        }
                        drawings.append(ShopDrawingHole(id: feature.id, title: title, lines: lines,
                                                        centers: centers, outward: path.outward,
                                                        entranceRadius: style.radius, boltCircle: localCircle, issue: nil,
                                                        tableCut: style.usesAuthoredDimensions ? .init(hole, scale: scale) : nil))
                    }
                } else {
                    let centers = guide.centers.indices.filter(retained.contains).map {
                        center(at: $0, world: frame.world(guide.centers[$0] * scale))
                    }
                    drawings.append(ShopDrawingHole(id: feature.id, title: title, lines: authoredLines(count: reportsClipping ? centers.count : nil),
                                                    centers: centers, outward: path.outward,
                                                    entranceRadius: entranceRadius * scale, boltCircle: boltCircle, issue: nil,
                                                    tableCut: .init(hole, scale: scale)))
                }
                drawings += unavailablePositions
            }
        }
        try Task.checkCancellation()
        return drawings
    }

    /// Match the visible arc to the authored entry in world space so a rim at another depth cannot stand in for it.
    nonisolated static func visibleEntries(of holes: [ShopDrawingHole], in view: ShopDrawingSheet.View,
                               arcs: [GeometryService.DrawingCircularArc]) -> [ShopDrawingHoleCenter: SIMD3<Double>] {
        let linearTolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        var entries: [ShopDrawingHoleCenter: SIMD3<Double>] = [:]
        // An oblique entry can take a leader. Center dimensions and marks still require an end-on view.
        for hole in holes where hole.issue == nil && simd_dot(hole.outward, view.towardViewer) > angularTolerance {
            let candidates = arcs.filter { arc in
                abs(arc.radius - hole.entranceRadius) <= linearTolerance &&
                    simd_length(simd_cross(hole.outward, arc.normal)) <= angularTolerance
            }
            for center in hole.centers {
                let visibleArc = candidates.first { simd_distance($0.center, center.world) <= linearTolerance }
                entries[center.id] = visibleArc?.point
            }
        }
        return entries
    }
}
