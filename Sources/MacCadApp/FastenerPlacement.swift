import Foundation
import MacCadCore
import MacCadSketch
import simd

/// The reference axis of a B-rep circle is arbitrary. Keep the sign to its actual
/// planar seat so a rim alignment can place an accessory on either face.
struct FastenerPlacement {
    typealias Size = HolePreset.Size
    typealias Object = MCPServer.Object
    typealias Point = SIMD3<Double>
    static let maximumSeats = 16
    static let tolerance = 1e-5

    struct Rim: Hashable, Identifiable {
        let version: BodyVersion
        let key: String
        let center: Point
        let diameter: Double
        let ordinal: UInt32
        var id: String { "\(version.bodyId):\(key)" }
        var selector: Object {
            ["body": version.bodyId.description, "featureID": version.featureId.description, "reference": key]
        }
    }

    struct Land {
        let front, back: Rim
        let frontSign, backSign: Double
        let normal: Point
        let depth: Double
    }

    struct Stack {
        let first, last: Land
        let grip: Double
        let plates: Int
    }

    let seats: [Stack]
    let size: Size
    let grip, length, minimum, suggested: Double
    let washer, nut: Bool
    var dimensions: StandardFastenerDimensions { StandardFastenerDimensions(size: size) }
    var lift: Double { washer ? dimensions.washerThickness : 0 }
    var play: Double { (seats[0].first.front.diameter - size.nominalDiameter) / 2 }
    var protrusion: Double { length - grip - lift - (nut ? dimensions.nutThickness : 0) }

    static func rims(of body: EvaluatedBody) -> [Rim] {
        let mesh = body.scene.mesh
        guard !mesh.circularEdges.isEmpty && !mesh.planarFaceKeys.isEmpty else { return [] }
        let circular = Dictionary(uniqueKeysWithValues: mesh.edges.lazy.filter(\.isCircular).map { ($0.key, $0.points) })
        return mesh.circularEdges.compactMap { rim in
            guard let reference = mesh.edgeReferences[rim.key], let points = circular[rim.key],
                  points.count >= 3, let a = points.first, let b = points.last,
                  simd_distance(mesh.edgePoints[a], mesh.edgePoints[b]) <= min(SketchSolver.linearTolerance, rim.radius * 1e-4) else { return nil }
            return Rim(version: body.version, key: reference, center: mesh.worldPoint(rim.center),
                       diameter: 2 * rim.radius, ordinal: rim.key)
        }
    }

    static func choices(for diameter: Double) -> [Size] {
        Size.allCases.filter { $0.nominalDiameter < diameter - tolerance && $0.socketHead.diameter > diameter + tolerance }
            .sorted {
                let a = abs(HolePreset(size: $0, kind: .clearance).diameter - diameter)
                let b = abs(HolePreset(size: $1, kind: .clearance).diameter - diameter)
                return a == b ? $0.rawValue < $1.rawValue : a < b
            }
    }

    static func recommendedLength(minimum: Double, size: Size) -> Double {
        if size.series != .metricCoarse {
            let step = minimum <= 25.4 ? 25.4 / 16 : 25.4 / 8
            return ceil((minimum - 1e-8) / step) * step
        }
        let lengths: [Double] = [3,4,5,6,8,10,12,14,16,18,20,22,25,30,35,40,45,50,55,60,65,70,75,80,85,90,95,100]
        return lengths.first { $0 >= minimum - 1e-8 } ?? ceil((minimum - 1e-8) / 10) * 10
    }

    init(seats: [Stack], size requested: Size?, grip manual: Double?, length override: Double?,
         washer: Bool, nut: Bool) throws {
        guard let first = seats.first, seats.count <= Self.maximumSeats else {
            throw MCPFailure("Choose one seat or up to \(Self.maximumSeats) matching holes on one face.")
        }
        let options = Self.choices(for: first.first.front.diameter)
        guard let size = requested ?? options.first, options.contains(size) else {
            throw MCPFailure("Choose a shank smaller than the through hole and a head wider than the opening.")
        }
        let dimensions = StandardFastenerDimensions(size: size)
        guard !nut || dimensions.nutFlats > first.first.front.diameter else {
            throw MCPFailure("The nut is too narrow to bear on this hole.")
        }
        let grip = manual ?? first.grip
        guard grip.isFinite, grip >= first.grip - Self.tolerance, grip > 0 else {
            throw MCPFailure("The grip cannot be shorter than the measured stack.")
        }
        let minimum = grip + (washer ? dimensions.washerThickness : 0) + (nut ? dimensions.nutThickness + 2 * size.pitch : 0)
        let suggested = Self.recommendedLength(minimum: minimum, size: size)
        let length = override ?? suggested
        guard SocketHeadFastenerParameters.lengthRange.contains(length),
              length >= minimum - 1e-8 else {
            throw MCPFailure("Use at least \(minimum.formatted(.number.precision(.fractionLength(0...3)))) mm below the head\(nut ? " to leave two pitches beyond the nut" : " to span the grip"), up to 1000 mm.")
        }
        self.seats = seats; self.size = size; self.grip = grip; self.length = length
        self.washer = washer; self.nut = nut; self.minimum = minimum; self.suggested = suggested
    }

    /// Inspect only bodies with matching, touching rims. Bore recognition excludes bosses.
    /// Opposing outward normals distinguish an open exit from a blind bottom.
    @MainActor static func survey(_ rim: Rim, matching: Bool, part: PartEvaluation,
                                  geometry: GeometryService) async throws -> [Stack] {
        guard part.active[rim.version.bodyId] == rim.version, let source = part.versions[rim.version] else {
            throw MCPFailure("Choose a current through-hole rim.")
        }
        var bores: [BodyVersion: [GeometryService.RecognizedFace]] = [:]
        let sourceRims = rims(of: source)
        func land(_ entry: Rim, _ body: EvaluatedBody, _ rings: [Rim]) async throws -> Land {
            try Task.checkCancellation()
            let solid = body.scene.solid
            let f = try await geometry.fastenerSeat(ofEdge: entry.key, on: solid)
            if bores[body.version] == nil {
                bores[body.version] = try await geometry.recognizeFeatures(in: body.scene).filter { $0.kind == .bore }
            }
            guard let wall = bores[body.version]?.first(where: {
                abs(2 * $0.radius - entry.diameter) < tolerance && abs(simd_dot($0.axis, f.normal)) > 1 - tolerance &&
                    simd_distance($0.center, f.centroid - f.normal * ($0.depth / 2)) < tolerance
            }), let exit = rings.first(where: {
                abs($0.diameter - entry.diameter) < tolerance && simd_distance($0.center, f.centroid - f.normal * wall.depth) < tolerance
            }) else { throw MCPFailure("Select a straight through hole. For a counterbore, pick the small rim on its floor.") }
            let r = try await geometry.fastenerSeat(ofEdge: exit.key, on: solid)
            guard simd_dot(f.normal, r.normal) < -1 + tolerance else {
                throw MCPFailure("This hole has no open rear seat. Use a through hole or place a single fastener blank.")
            }
            let frontAxis = try await geometry.circularEdgePlane(solid, key: entry.key).normal
            let backAxis = try await geometry.circularEdgePlane(solid, key: exit.key).normal
            return Land(front: entry, back: exit, frontSign: simd_dot(frontAxis, f.normal) < 0 ? -1 : 1,
                        backSign: simd_dot(backAxis, r.normal) < 0 ? -1 : 1, normal: f.normal, depth: wall.depth)
        }

        let first = try await land(rim, source, sourceRims)
        var choices = [first]
        if matching {
            for other in sourceRims where other.key != rim.key && abs(other.diameter - rim.diameter) < tolerance &&
                abs(simd_dot(other.center - rim.center, first.normal)) < tolerance {
                try Task.checkCancellation()
                let candidate: Land
                do { candidate = try await land(other, source, sourceRims) }
                catch is CancellationError { throw CancellationError() }
                catch { continue }
                guard simd_dot(candidate.normal, first.normal) > 1 - tolerance,
                      abs(first.depth - candidate.depth) < tolerance else { continue }
                choices.append(candidate)
                guard choices.count <= maximumSeats else { throw MCPFailure("More than \(maximumSeats) matching holes. Turn off matching and choose a single seat.") }
            }
        }

        // Check stack connectivity in assembled coordinates, retain authored keys for the history.
        let otherBodies = part.bodies.filter { $0.id != source.id && !$0.scene.mesh.circularEdges.isEmpty }
        let candidates = otherBodies.compactMap { body -> (EvaluatedBody, [Rim])? in
            let matches = rims(of: body).filter { abs($0.diameter - rim.diameter) < tolerance }
            return matches.isEmpty ? nil : (body,matches)
        }
        var result = [Stack]()
        for start in choices {
            var last = start, grip = start.depth, used = Set([source.id])
            while true {
                let pose = part.placementFromComponentLocal(for: last.back.version)
                let target = pose.point(last.back.center), normal = pose.rotation.act(last.normal)
                var found: Land?
                for (body,rings) in candidates where !used.contains(body.id) {
                    let nextPose = part.placementFromComponentLocal(for: body.version)
                    guard let next = rings.first(where: { simd_distance(nextPose.point($0.center), target) < tolerance }) else { continue }
                    let candidate = try await land(next, body, rings)
                    guard simd_dot(nextPose.rotation.act(candidate.normal), normal) > 1 - tolerance,
                          found == nil else { throw MCPFailure("Overlapping or ambiguous plates. Inspect the stack and try again.") }
                    found = candidate
                }
                guard let found else { break }
                last = found; grip += found.depth; used.insert(found.front.version.bodyId)
            }
            guard result.isEmpty || abs(grip - result[0].grip) < tolerance else {
                throw MCPFailure("Matching holes have different grip lengths. Place each stack separately.")
            }
            guard used.allSatisfy({ part.assembly.placements[$0]?.isIdentity != false }) else {
                throw MCPFailure("A plate has a joint offset. Return to its authored pose before attaching fasteners.")
            }
            result.append(Stack(first: start, last: last, grip: grip, plates: used.count))
        }
        return result
    }
}

extension FastenerPlacement {
    var description: String {
        "\(size.label) · \(length.formatted(.number.precision(.fractionLength(0...4)))) mm"
    }
    var report: Object {
        ["size": size.rawValue, "description": description, "holeDiameterMM": seats[0].first.front.diameter,
         "measuredGripMM": seats[0].grip, "gripMM": grip, "washer": washer, "nut": nut,
         "washerThicknessMM": lift, "nutThicknessMM": nut ? dimensions.nutThickness : 0,
         "minimumLengthMM": minimum, "suggestedLengthMM": suggested, "lengthMM": length,
         "radialClearanceMM": play, "protrusionMM": protrusion, "count": seats.count,
         "sizes": Self.choices(for: seats[0].first.front.diameter).map(\.rawValue),
         "stacks": seats.map { ["seat": $0.first.front.selector, "exit": $0.last.back.selector, "plates": $0.plates] as Object },
         "limitations": "Nominal smooth shank and nut. Length uses the grip and washer, plus a nut and two pitches if selected. Verify stock lengths, thread engagement and tool access separately. Recheck after dimensional edits."]
    }

    /// One bounded subplan per stack. References to the two plate rims survive
    /// changes to plate thickness and hole position. Length stays user-editable.
    @MainActor func preview(in doc: SceneDocument, client: MacCadMCP, revision: UInt64) throws {
        let old = Set(doc.part.active.keys), geometry = doc.geometry
        try doc.beginModelingReview(label: "Place \(seats.count) × \(description)",
                                    commands: Array(repeating: .fastener, count: seats.count), revision: revision) { history, progress in
            var results = [Object]()
            for (index, seat) in seats.enumerated() {
                try Task.checkCancellation()
                let newIDs = try await insert(seat, in: history, client: client, geometry: geometry)
                results.append(["command": "maccad_socket_head_fastener", "seat": seat.first.front.selector,
                                "bodyID": newIDs[0].description, "bodyIDs": newIDs.map(\.description)])
                progress(index + 1)
            }
            let all = history.current.assembledBodies
            let created = all.filter { !old.contains($0.id) }
            guard all.count == history.current.active.count, history.current.rebuildIssues.isEmpty else {
                throw MCPFailure("Resolve existing rebuild issues before checking fastener clearance.")
            }
            guard created.count == seats.count * (1 + (washer ? 1 : 0) + (nut ? 1 : 0)),
                  created.allSatisfy({ $0.scene.properties.solidCount == 1 }) else {
                throw MCPFailure("The requested fastener stack could not be built as individual solids.")
            }
            let check = try await AssemblyInterference.check(bodies: all, moving: Set(created.map(\.id)), using: geometry)
            guard check.isComplete, !check.hasViolation else {
                throw MCPFailure("A fastener overlaps another part or the clearance check did not finish. Check the washer seat, nut space, screw length and hidden bodies.")
            }
            return results
        }
    }

    @MainActor private func insert(_ stack: Stack, in history: PartHistory, client: MacCadMCP,
                                   geometry: GeometryService) async throws -> [CADID] {
        let code = size.rawValue.uppercased(), name = "Socket head \(description)"
        var recipe = MechanicalRecipe(prefix: "bolt")
        var accessories = [(step: Int, bore: Double, rim: Rim, sign: Double, gap: Double)]()
        func metadata(_ key: String, _ code: String, _ title: String) {
            let item = StandardPart.all.first { $0.code == code }
            let detail = (item?.name ?? title) + (key == "bolt" ? " · lengthMM=\(length)" : "")
            let buy = StandardPart.purchase(code: code, description: detail)
            recipe.add("set_body", ["body":"$\(key).bodyID", "name":title,
                                    "appearance":key == "bolt" ? "anodizedBlack" : "satinSteel",
                                    "densityKgM3":7850, "procurement":buy])
        }
        recipe.add("socket_head_fastener", ["name":name, "seat":stack.first.front.selector,
                                             "size":size.rawValue, "length":length, "gap":lift], as: "bolt")
        metadata("bolt", "SHCS-\(code)", name)
        func accessory(_ key: String, _ code: String, _ title: String, outer: Object,
                       bore: Double, height: Double, rim: Rim, sign: Double, gap: Double) {
            let inner: Object = ["shape":"circle", "id":"bore", "x":0, "y":0, "diameter":bore]
            recipe.add("create_sketch_geometry", ["name":"\(title) profile", "plane":"XY",
                                                  "entities":[], "profiles":[outer,inner]], as: key + "profile")
            accessories.append((recipe.steps.count, bore, rim, sign, gap))
            recipe.add("extrude", ["sketch":"$\(key)profile", "distance":height], as:key)
            metadata(key,code,title)
        }
        if washer {
            accessory("washer", "WASHER-\(code)", "Flat washer \(size.label)",
                      outer: ["shape":"circle","id":"od","x":0,"y":0,"diameter":dimensions.washerOD],
                      bore: dimensions.washerID, height: dimensions.washerThickness,
                      rim: stack.first.front, sign: stack.first.frontSign, gap: 0)
        }
        if nut {
            accessory("nut", "NUT-\(code)", "Hex nut \(size.label)",
                      outer: ["shape":"regularPolygon","id":"hex","x":0,"y":0,"sides":6,"inscribedDiameter":dimensions.nutFlats],
                      bore: size.nominalDiameter, height: dimensions.nutThickness,
                      rim: stack.last.back, sign: stack.last.backSign, gap: grip - stack.grip)
        }
        let manifest = history.current.package.manifest
        let owner = manifest.componentOwner(ofFeature: stack.first.front.version.featureId)
        let stock = try recipe.plan(in: manifest, label: "Build \(description)")
        let result = try await client.execute(stock, in: history, geometry: geometry, componentID: owner, progress: { _ in })
        var ids: [CADID] = [try MacCadMCP.Arguments(values: result[0]).required("bodyID")]
        var align = MechanicalRecipe(prefix: "align")
        for item in accessories {
            try Task.checkCancellation()
            let id: CADID = try MacCadMCP.Arguments(values: result[item.step]).required("bodyID")
            ids.append(id)
            let body = try client.activeBody(id, in: history.current, authored: true)
            guard let edge = Self.rims(of: body).first(where: {
                abs($0.diameter - item.bore) < Self.tolerance && simd_length($0.center) < Self.tolerance
            }) else { throw MCPFailure("Cannot locate the inner rim of the new accessory.") }
            let plane = try await geometry.circularEdgePlane(body.scene.solid, key: edge.key)
            let relation = item.sign * plane.normal.z > 0 ? "same" : "opposed"
            align.add("align_body", ["kind":"circularEdge", "moving":edge.selector, "fixed":item.rim.selector,
                                     "relation":relation, "gapMM":item.gap * item.sign])
        }
        if !align.steps.isEmpty {
            let plan = try align.plan(in: history.current.package.manifest, label: "Seat hardware")
            _ = try await client.execute(plan, in: history, geometry: geometry, componentID: owner, progress: { _ in })
        }
        return ids
    }
}
