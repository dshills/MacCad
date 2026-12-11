import Foundation
import MacCadCore
import MacCadSketch
import simd

struct ShopDrawingCenter: Identifiable, Sendable {
    let id: ShopDrawingHoleCenter
    let label: String
    let world: SIMD3<Double>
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

    var anchors: [SIMD3<Double>] { centers.map(\.world) }

    func isEndOn(in view: ShopDrawingSheet.View) -> Bool {
        issue == nil && simd_dot(outward, view.towardViewer) > 0 &&
            simd_length(simd_cross(outward, view.towardViewer)) <= sin(SketchSolver.angularTolerance)
    }
}

struct ShopDrawingThread: Sendable {
    struct Entry: Sendable {
        let center: SIMD3<Double>
        let outward: SIMD3<Double>
        let radius: Double
    }

    let id: CADID
    let title: String
    let lines: [String]
    let entry: Entry?
    let issue: String?

    @MainActor
    static func resolve(for body: EvaluatedBody, in part: PartEvaluation,
                        using geometry: GeometryService) async throws -> [Self] {
        let unit = part.package.manifest.displayLengthUnit
        func length(_ value: Double) -> String { "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)" }
        var threads: [Self] = []
        for feature in part.package.manifest.features {
            guard feature.enabled, case .thread(let parameters) = feature.parameters,
                  case .target(let target)? = feature.inputs.first, target.bodyId == body.id else { continue }
            try Task.checkCancellation()
            func unavailable(_ issue: String) -> Self {
                Self(id: feature.id, title: feature.name, lines: [], entry: nil, issue: issue)
            }
            let source = BodyVersion(body.id, feature.id)
            guard part.states[feature.id] == .valid, let threaded = part.versions[source] else {
                threads.append(unavailable(part.states[feature.id]?.message ?? "The Thread result is unavailable."))
                continue
            }
            guard let stock = part.versions[target], let steps = part.targetChain(from: source, to: body),
                  !steps.contains(where: { if case .bodyScale = $0.feature.parameters { true } else { false } }) else {
                threads.append(unavailable("The authored thread cannot be verified on the current body."))
                continue
            }
            do {
                let input = try feature.validatedThreadInputs()
                let support = try await geometry.threadSupport(stock.scene.solid, wall: input.wall, start: input.rim)
                guard let placement = try await retainedPlacement(stock: stock.scene.solid, threaded: threaded.scene.solid, input: input,
                                                                  parameters: parameters, steps: steps, part: part, geometry: geometry) else {
                    threads.append(unavailable("Later modeling changed the threaded region."))
                    continue
                }
                let center = placement.point(support.startCenter)
                let entry = Entry(center: center, outward: placement.direction(-support.inward), radius: support.stockDiameter / 2)
                let diameter = Dimensions.format(parameters.nominalDiameter, unit: .mm)
                let pitch = Dimensions.format(parameters.pitch, unit: .mm)
                let form = support.isInternal ? "Internal" : "External"
                let depth = min(parameters.length, support.availableLength)
                let lines = ["M\(diameter) × \(pitch) · \(form) · Right-hand",
                             "Threaded length \(length(depth))",
                             "Start X \(length(center.x)) · Y \(length(center.y)) · Z \(length(center.z))"]
                threads.append(Self(id: feature.id, title: feature.name, lines: lines, entry: entry, issue: nil))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                threads.append(unavailable("The threaded region could not be verified. \(error.localizedDescription)"))
            }
        }
        try Task.checkCancellation()
        return threads
    }

    private static func retainedPlacement(stock: Solid, threaded: Solid, input: (target: BodyVersion, wall: String, rim: String),
                                          parameters: ThreadParameters, steps: [(feature: Feature, body: EvaluatedBody)],
                                          part: PartEvaluation, geometry: GeometryService) async throws -> BlueprintRigidPlacement? {
        var placement = BlueprintRigidPlacement.identity
        var previous = threaded
        for step in steps {
            try Task.checkCancellation()
            let current = step.body.scene.solid
            if step.feature.isRigidTransform {
                guard let move = BlueprintRigidPlacement(movesAlong: [step], in: part) else { return nil }
                placement = placement.followed(by: move)
            } else {
                guard try await geometry.threadRegionUnchanged(stock: stock, previous: previous, current: current,
                                                                wall: input.wall, start: input.rim, parameters: parameters,
                                                                rotation: placement.rotation, translation: placement.translation) else { return nil }
            }
            previous = current
        }
        return placement
    }

    static func visibleEntries(of threads: [Self], in view: ShopDrawingSheet.View,
                               arcs: [GeometryService.DrawingCircularArc]) -> [CADID: SIMD3<Double>] {
        let tolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        var entries: [CADID: SIMD3<Double>] = [:]
        for thread in threads {
            guard let entry = thread.entry, simd_dot(entry.outward, view.towardViewer) >= 0.65 else { continue }
            let arc = arcs.first {
                abs($0.radius - entry.radius) <= tolerance && simd_distance($0.center, entry.center) <= tolerance &&
                    simd_length(simd_cross(entry.outward, $0.normal)) <= angularTolerance
            }
            entries[thread.id] = arc?.point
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

    func resolve(_ dimension: ShopDrawingDimension) -> ShopDrawingResolvedDimension {
        func unavailable(_ issue: String) -> ShopDrawingResolvedDimension {
            ShopDrawingResolvedDimension(definition: dimension, value: nil, points: [], bound: nil, issue: issue)
        }

        let view = View(dimensionView: dimension.view)
        let centers = centers(for: dimension.view)
        guard let first = centers.first(where: { $0.id == dimension.first }) else {
            return unavailable("The first hole center has no visible entry rim in the \(view.title) view.")
        }

        let tolerance = SketchSolver.linearTolerance
        switch dimension.kind {
        case .centerSpacing, .horizontalSpacing, .verticalSpacing:
            guard let secondID = dimension.second, let second = centers.first(where: { $0.id == secondID }) else {
                return unavailable("The second hole center has no visible entry rim in the \(view.title) view.")
            }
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
    static func resolve(for body: EvaluatedBody, in part: PartEvaluation,
                        using geometry: GeometryService) async throws -> [ShopDrawingHole] {
        guard part.active[body.id] == body.version, part.versions[body.version]?.scene.mesh.id == body.scene.mesh.id else {
            throw ModelInputError("The drawing body has changed. Regenerate the drawing.", fields: .target)
        }
        var drawings: [ShopDrawingHole] = []
        let unit = part.package.manifest.displayLengthUnit
        let history = HoleBodyHistory(of: body, in: part)
        let inheritedVersions = Set(history.steps.map(\.body.version))
        for feature in part.package.manifest.features {
            guard feature.enabled, case .hole(let hole) = feature.parameters,
                  case .target(let target)? = feature.inputs.first else { continue }
            let drilled = BodyVersion(target.bodyId, feature.id)
            guard target.bodyId == body.id || inheritedVersions.contains(drilled) else { continue }
            try Task.checkCancellation()

            func unavailable(_ message: String, copyLabels: [String] = []) -> ShopDrawingHole {
                ShopDrawingHole(id: feature.id, title: ([feature.name] + copyLabels).joined(separator: " · "), lines: [], centers: [],
                                outward: .zero, entranceRadius: 0, boltCircle: nil, issue: message)
            }

            let state = part.states[feature.id]
            guard state == .valid else {
                drawings.append(unavailable(state?.message ?? "The Hole result is unavailable."))
                continue
            }
            let paths: [BlueprintHolePath]
            do {
                paths = try drawingPaths(from: drilled, to: body, in: part, history: history)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                drawings.append(unavailable(error.localizedDescription))
                continue
            }

            let diagnostics = part.patternCutDiagnostics[feature.id]
            let positions = BlueprintHolePositions(hole: hole, diagnostics: diagnostics)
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
            for path in paths {
                try Task.checkCancellation()
                do {
                    guard try await path.retainsCavity(using: geometry) else {
                        drawings.append(unavailable("Later modeling changed the Hole cavity.", copyLabels: path.copyLabels))
                        continue
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    drawings.append(unavailable("The Hole cavity could not be verified. \(error.localizedDescription)", copyLabels: path.copyLabels))
                    continue
                }
                let title = ([feature.name] + path.copyLabels).joined(separator: " · ")
                let frame = path.frame, scale = path.lengthScale
                let guide = HolePlacementGuide(parameters: hole, frame: frame, sketchCenters: path.sketchCenters)
                guard guide.centers.count == references.count, let entranceRadius = guide.radii.last else {
                    drawings.append(unavailable("The Hole’s authored positions could not be resolved.", copyLabels: path.copyLabels))
                    continue
                }
                let centers = zip(references, guide.centers).enumerated().compactMap { index, entry -> ShopDrawingCenter? in
                    guard !excluded.contains(index + 1) else { return nil }
                    let (position, center) = entry
                    let label = switch position {
                    case .seed: title
                    case .rectangular(let row, let column): "\(title) · Row \(row), column \(column)"
                    case .circular(let instance): "\(title) · Instance \(instance)"
                    case .sketchCenter: "\(title) · Sketch center \(index + 1)"
                    }
                    return ShopDrawingCenter(id: ShopDrawingHoleCenter(featureID: feature.id, position: position, copies: path.copies),
                                             label: label, world: frame.world(center * scale))
                }
                guard !centers.isEmpty, centers.count == positions.cutCount else {
                    drawings.append(unavailable("The Hole has no verified cut positions.", copyLabels: path.copyLabels))
                    continue
                }
                let labels = BlueprintHoleAnnotation(hole: hole, unit: unit, diagnostics: diagnostics,
                                                     lengthScale: scale, angularSense: path.angularSense)
                let boltCircle: ShopDrawingHole.BoltCircle? = if case .circular(let pattern)? = hole.pattern {
                    .init(center: frame.world(pattern.center * scale),
                          radius: (hole.pitchCircle.map { $0.diameter / 2 } ?? simd_distance(pattern.center, hole.center)) * scale)
                } else { nil }
                drawings.append(ShopDrawingHole(id: feature.id, title: title, lines: labels.lines,
                                                centers: centers, outward: path.outward,
                                                entranceRadius: entranceRadius * scale, boltCircle: boltCircle, issue: nil))
            }
        }
        try Task.checkCancellation()
        return drawings
    }

    private static func drawingPaths(from source: BodyVersion, to body: EvaluatedBody, in part: PartEvaluation,
                                     history: HoleBodyHistory) throws -> [BlueprintHolePath] {
        let unavailable = ModelInputError("The Hole cannot be verified on the current body.", fields: .target)
        guard let sourceIndex = history.steps.firstIndex(where: { $0.body.version == source }) else { throw unavailable }
        var selections: [[CADID: JoinedBodyCopy]] = [[:]]
        for step in history.steps[..<sourceIndex].reversed() {
            guard let copies = part.joinedBodyCopies[step.feature.id] else { continue }
            // Nested joins can multiply the callouts beyond the capacity of a one-page sheet.
            guard selections.count <= CutPattern.maximumInstances / (copies.count + 1) else {
                throw ModelInputError("The joined Hole copies exceed the space on one drawing sheet.", fields: .target)
            }
            let sourceSelections = selections
            for copy in copies {
                selections += sourceSelections.map { $0.merging([step.feature.id: copy]) { _, selected in selected } }
            }
        }
        return try selections.map { selection in
            try Task.checkCancellation()
            guard let path = BlueprintHolePath(from: source, to: body, in: part, history: history, joinedSelections: selection)
            else { throw unavailable }
            return path
        }
    }

    /// Match the visible arc to the authored entry in world space so a rim at another depth cannot stand in for it.
    static func visibleEntries(of holes: [ShopDrawingHole], in view: ShopDrawingSheet.View,
                               arcs: [GeometryService.DrawingCircularArc]) -> [ShopDrawingHoleCenter: SIMD3<Double>] {
        let linearTolerance = SketchSolver.linearTolerance
        let angularTolerance = sin(SketchSolver.angularTolerance)
        var entries: [ShopDrawingHoleCenter: SIMD3<Double>] = [:]
        for hole in holes where hole.issue == nil && simd_dot(hole.outward, view.towardViewer) >= 0.65 {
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
