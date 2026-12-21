import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Maker features are ordinary history operations. Preview the entire sequence
/// privately and check the resulting solids before enabling a single Apply.
struct MakerTools {
    typealias Object = MacCadMCP.Object
    typealias V = SIMD3<Double>

    enum Kind: String, CaseIterable, Codable {
        case split, magnet, insert, nut, teardrop, vent, pin, dovetail, groove, snap, keeper, hinge, bearing
        var title: String {
            switch self {
            case .split: "Make It Fit"
            case .magnet: "Magnet pocket"
            case .insert: "Heat-set pilot"
            case .nut: "Captive hex nut"
            case .teardrop: "Teardrop bore"
            case .vent: "Vent slots"
            case .pin: "Alignment pin"
            case .dovetail: "Dovetail tongue"
            case .groove: "Dovetail socket"
            case .snap: "Snap hook"
            case .keeper: "Snap keeper slot"
            case .hinge: "Captive hinge"
            case .bearing: "Sleeve bearing"
            }
        }
        var edge: Bool { [.dovetail, .groove, .snap, .hinge].contains(self) }
        var defaults: (Double, Double) {
            switch self {
            case .insert: (4, 5)
            case .nut: (5.5, 2.5)
            case .magnet: (6, 3)
            case .dovetail, .groove: (10, 5)
            case .hinge: (4, 12)
            case .snap, .keeper: (2, 12)
            case .vent: (3, 12)
            case .teardrop: (6, 0)
            default: (4, 5)
            }
        }
    }

    enum Joint: String, CaseIterable, Codable { case key, round, plain }
    enum Axis: String, CaseIterable, Codable {
        case auto, x, y, z
        var index: Int { self == .x ? 0 : self == .y ? 1 : 2 }
        var plane: DatumPlane { self == .x ? .yz : self == .y ? .xz : .xy }
        var direction: String { self == .y ? "−Y" : self == .x ? "+X" : "+Z" }
    }

    var kind = Kind.split, axis = Axis.auto, joint = Joint.key
    var bed = V(repeating: 180), margin = 5.0, clearance = 0.25
    var size = 4.0, length = 5.0, u = 0.0, v = 0.0, shift = 0.0
    var pieces = 0, slots = 3

    struct Proposal {
        var recipe = MechanicalRecipe(prefix: "maker")
        var summary = "", instructions = [String]()
        var details = Object()
        var partCount = 1
        var expectedVolumeDelta: Double?
        var axis: Axis = .z
        var assemblySVG: String?

        @MainActor func preview(_ source: EvaluatedBody, using client: MacCadMCP,
                                document doc: SceneDocument, settings: MakerTools) throws {
            guard doc.part.placementFromComponentLocal(for: source.version).isIdentity else {
                throw MCPFailure("Edit the original, unplaced part so the seam and build axes agree.")
            }
            let manifest = doc.part.package.manifest
            let plan = try recipe.plan(in: manifest, label: settings.kind.title)
            let originals = Set(doc.part.bodies.map(\.id))
            try client.beginPlan(plan, in: doc, revision: manifest.revision) { history, geometry in
                let parts = history.current.assembledBodies.filter { $0.id == source.id || !originals.contains($0.id) }
                guard parts.count == partCount, parts.allSatisfy({ $0.scene.properties.solidCount == 1 }) else {
                    throw MCPFailure("The proposed cut left disconnected material. Move the feature or choose another axis.")
                }
                if let delta = expectedVolumeDelta {
                    let volume = parts.reduce(0) { $0 + $1.scene.properties.volume }
                    guard abs(volume - source.scene.properties.volume - delta) < max(0.0001, abs(delta) * 1e-5) else {
                        throw MCPFailure("The full profile needs solid stock. Move the center away from a void or edge, shorten the feature, or choose a plain seam.")
                    }
                }
                guard partCount > 1 else { return }
                for (index, part) in parts.enumerated() {
                    let p = part.scene.properties
                    guard settings.kind != .split || settings.fits(p.maximum - p.minimum) else {
                        throw MCPFailure("One finished piece exceeds the usable build volume. Try more pieces or a shorter connector.")
                    }
                    for other in parts.prefix(index) {
                        let pair = try await geometry.stlShellRelation(between: part.scene.solid, and: other.scene.solid)
                        guard pair.overlap < 0.00001 else { throw MCPFailure("The new parts still interfere.") }
                        if settings.kind != .split, pair.distance < settings.clearance - 0.0001 {
                            throw MCPFailure("The bearing lacks working clearance. Reposition the spindle or choose solid stock.")
                        }
                    }
                }
            }
        }
    }

    private var available: V { bed - V(2 * margin, 2 * margin, 0) }
    // Six axis permutations suffice for axis-aligned boxes. Try the longest
    // available dimension on the cut axis first, retaining a valid cross section.
    private func capacity(_ span: V, _ axis: Axis) -> Double? {
        var cross = [span.x, span.y, span.z]
        cross.remove(at: axis.index)
        let dimensions = [available.x, available.y, available.z].sorted()
        for i in (0..<3).reversed() {
            var room = dimensions
            let candidate = room.remove(at: i)
            if zip(cross.sorted(), room).allSatisfy({ $0 <= $1 + 1e-6 }) { return candidate }
        }
        return nil
    }

    func fits(_ span: V) -> Bool {
        guard let length = capacity(span, .x) else { return false }
        return span.x <= length + 1e-6
    }

    private func division(_ span: V) throws -> (Axis, Int, Double) {
        guard [bed.x, bed.y, bed.z].allSatisfy({ (1...10000).contains($0) }),
              margin >= 0, min(available.x, available.y) > 0,
              pieces == 0 || (2...4).contains(pieces) else {
            throw MCPFailure("Use a positive printer volume, usable margins and two to four pieces, or zero for automatic.")
        }
        let extra = joint == .plain ? 0 : length
        let axes: [Axis] = axis == .auto ? [.x,.y,.z].sorted { span[$0.index] > span[$1.index] } : [axis]
        for count in 2...4 where pieces == 0 || pieces == count {
            for a in axes {
                guard let limit = capacity(span, a) else { continue }
                // Distribute the extra pin stock across all pieces. A positive
                // shift moves every seam toward the last section.
                let total = span[a.index], step = (total - extra) / Double(count)
                guard step + extra + abs(shift) <= limit + 1e-6,
                      step - abs(shift) > (joint == .plain ? 0.01 : extra + clearance) else { continue }
                return (a, count, step)
            }
        }
        throw MCPFailure("No two to four section layout fits on this axis. Try another axis, shorter pins, smaller seam shift or a larger build volume.")
    }

    func propose(minimum lo: V, maximum hi: V, target: CADID) throws -> Proposal {
        guard (0..<3).allSatisfy({ hi[$0].isFinite && lo[$0].isFinite && hi[$0] > lo[$0] }),
              (0...10).contains(clearance), (0.1...1000).contains(size),
              (0...10000).contains(length), [u, v, shift].allSatisfy({ abs($0) < 1_000_000 }) else {
            throw MCPFailure("Check the body bounds. Use 0–10 mm clearance, 0.1–1000 mm size and nonnegative lengths up to 10,000 mm.")
        }
        let span = hi - lo, center = (lo + hi) / 2
        var result = Proposal(), source = target.description
        let split = kind == .split, keyed = split && joint != .plain
        if split && pieces == 0 && fits(span) {
            guard margin >= 0, [bed.x, bed.y, bed.z].allSatisfy({ (1...10000).contains($0) }) else {
                throw MCPFailure("Check printer volume and margin.")
            }
            result.summary = "Fits without a seam. Rotate the part in Print Studio or specify a piece count to divide it anyway."
            result.details = ["alreadyFits": true]
            return result
        }
        if (keyed || !split && kind != .teardrop) && length < 0.1 { throw MCPFailure("Enter a length of at least 0.1 mm.") }
        let (a, count, step) = try split ? division(span) : (axis == .auto ? (kind == .teardrop ? Axis.x : .z) : axis, 1, 0.0)
        let frame = SketchFrame(a.plane), plane = a.plane.rawValue
        let x = simd_dot(center,frame.xDirection) + u, y = simd_dot(center,frame.yDirection) + v
        let end = simd_dot(center, frame.normal) + span[a.index]/2, start = end - span[a.index]
        result.axis = a
        result.partCount = count
        result.details = ["plane":plane, "axis":a.rawValue, "direction":a.direction,
                          "centerUVMM":[x,y], "pieces":count, "clearanceMM":clearance]
        func push(_ title: String, _ body: String?, _ z: Double, _ depth: Double, join: Bool = false,
                  reverse: Bool = false, profiles: [Object] = [], entities: [Object] = []) {
            let key = "tool\(result.recipe.steps.count)"
            var fields: Object = ["name": title + " profile", "plane":plane, "offset":z, "entities":entities]
            if !profiles.isEmpty {
                fields["profiles"] = profiles.enumerated().map { i,p in p.merging(["id":"p\(i)"]) { _,new in new } }
            }
            result.recipe.add("create_sketch_geometry", fields, as:key)
            var extrude: Object = ["name":title, "sketch":"$" + key, "mode":body == nil ? "newBody" : join ? "join" : "cut",
                                   "direction":reverse ? "reverse" : "normal", "distance":depth]
            extrude["target"] = body
            result.recipe.add("extrude", extrude, as: key+"solid")
            if body == nil { result.recipe.add("set_body", ["body":"$" + key + "solid.bodyID","name":title]) }
        }
        func circle(_ diameter: Double) -> Object { ["shape":"circle","x":x,"y":y,"diameter":diameter] }
        func connector(_ gap: Double) -> Object {
            if joint == .round { return circle(size + gap * 2) }
            return ["shape":"rectangle","anchor":"center","x":x,"y":y,"width":size * 1.5 + gap * 2,"height":size + gap * 2]
        }
        func area(_ gap: Double) -> Double {
            if joint == .round { return .pi * pow(size / 2 + gap, 2) }
            return (size * 1.5 + gap * 2) * (size + gap * 2)
        }
        func line(_ index: Int, _ p: [Double], _ q: [Double]) -> Object {
            ["id":"e\(index)", "type":"line", "start":p, "end":q]
        }
        func polygon(_ points: [[Double]]) -> [Object] {
            points.indices.map { line($0, points[$0], points[($0 + 1) % points.count]) }
        }
        func mm(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...3))) }
        let stock = span[a.index]
        switch kind {
        case .split:
            var seams = [Double]()
            let sign = frame.normal[a.index]
            for i in 1..<count {
                let z = start + step * Double(i) + shift, key = "section\(i)"
                let at = z * sign
                seams.append(at)
                result.recipe.add("split_body", ["target":source, "plane":plane, "offset":z, "name":"Make It Fit · seam \(i)"], as:key)
                let pin = "$\(key).negativeBodyID", socket = "$\(key).positiveBodyID"
                if keyed {
                    push("Locator \(i)", pin, z - 0.05, length + 0.05, join:true, profiles:[connector(0)])
                    push("Socket \(i)", socket, z, length + clearance, profiles:[connector(clearance)])
                }
                result.instructions.append("\(i) → \(i+1)   \(keyed ? "Seat locator in socket" : "Align flat ends") at \(a.rawValue.uppercased()) = \(mm(at)) mm.")
                source = socket
            }
            result.summary = "\(count) pieces along \(a.direction) · \(joint.rawValue) seams · allow rotations in Print Studio"
            result.expectedVolumeDelta = keyed ? Double(count - 1) * (area(0)*length - area(clearance)*(length+clearance)) : 0
            result.assemblySVG = assemblyGuide(axis:a, count:count, instructions:result.instructions,
                                                u:x, v:y, span:stock, target:target)
            result.details["seamsMM"] = seams
            result.details["joint"] = joint.rawValue
            result.instructions.append("Print separately, remove burrs and dry-fit in sequence. Verify the assembled position before bonding.")
        case .magnet, .insert, .nut, .pin:
            let pin = kind == .pin, diameter = size + (pin ? 0 : clearance * 2)
            let profile: Object = kind == .nut ? ["shape":"regularPolygon", "sides":6, "inscribedDiameter":diameter, "x":x,"y":y] : circle(diameter)
            let depth = length + (pin || kind == .insert ? 0 : clearance)
            guard pin || depth < stock - 1e-5 else { throw MCPFailure("Leave stock behind a blind pocket. Reduce depth or change axis.") }
            push(kind.title, source, pin ? end - 0.05 : end, pin ? depth + 0.05 : depth, join:pin, reverse:!pin, profiles:[profile])
            let factor = kind == .nut ? sqrt(3.0)/2 : Double.pi/4
            result.expectedVolumeDelta = (pin ? 1 : -1) * depth * diameter * diameter * factor
            result.summary = "\(a.direction) end · \(mm(diameter)) mm \(kind == .nut ? "across flats" : "diameter") × \(mm(depth)) mm"
        case .teardrop:
            guard a != .z else { throw MCPFailure("Use X or Y to keep the 45° teardrop roof facing up.") }
            let radius = size/2 + clearance, t = radius / sqrt(2.0), peak = [x,y + t*2]
            let arc: Object = ["id":"arc","type":"arc","radius":radius,"center":[x,y],"startAngleDegrees":135,"sweepDegrees":270]
            push(kind.title, source, start - 0.1, stock + 0.2,
                 entities:[arc, line(1,[x+t,y+t],peak), line(2,peak,[x-t,y+t])])
            result.summary = "Through \(a.direction) · Ø\(mm(2*radius)) mm · 45° roof toward +Z"
        case .keeper:
            guard clearance < size/2 else { throw MCPFailure("Keep clearance below half the beam width for the hook to catch.") }
            let width = size + 2*clearance, height = length + 2*clearance
            let slot: Object = ["shape":"rectangle","anchor":"center","x":x,"y":y,"width":width,"height":height]
            push(kind.title, source, start - 0.1, stock + 0.2, profiles:[slot])
            result.expectedVolumeDelta = -width * height * stock
            result.summary = "Keeper through \(a.direction) · \(mm(width)) × \(mm(height)) mm opening"
        case .vent:
            guard (1...12).contains(slots) else { throw MCPFailure("Use one to twelve slots.") }
            let profiles: [Object] = (0..<slots).map { index in
                let px = x + (Double(index) - Double(slots - 1) / 2) * size * 2
                return ["shape":"slot", "x":px, "y":y-length/2, "width":size, "centerDistance":length, "axis":"vertical"]
            }
            push(kind.title, source, start - 0.1, stock + 0.2, profiles:profiles)
            result.expectedVolumeDelta = -Double(slots) * stock * (size*length + .pi*size*size/4)
            result.summary = "\(slots) slots through \(a.direction) · \(mm(size*2)) mm pitch"
        case .bearing, .hinge:
            guard clearance >= 0.05, clearance < size/3, size >= 1 else {
                throw MCPFailure("Use a shaft at least 1 mm wide. Leave 0.05 mm or more clearance and less than a third of shaft diameter.")
            }
            result.partCount = 2
            result.details["pieces"] = 2
            let r = size/2, outer = size + clearance
            if kind == .bearing {
                // A double-shouldered plain bearing. The moving sleeve is a
                // separate solid around the post, captured by the upper lip.
                push("Spindle", source, end-0.05, length+2*clearance+0.1, join:true, profiles:[circle(size)])
                push("Retaining lip", source, end+length+2*clearance, r, join:true, profiles:[circle(2*outer)])
                push("Free sleeve", nil, end+clearance, length, profiles:[circle(2*outer),circle(size+2*clearance)])
                result.summary = "Sleeve on \(a.direction) · Ø\(mm(size)) mm shaft · \(mm(clearance)) mm axial and radial gaps"
            } else {
                // The two fixed cheeks overlap the parent edge by a hair.
                // Each leaf has a semicircular end concentric with the pin.
                let edge = simd_dot(hi, frame.yDirection)
                let pivot = edge + outer + clearance, cheek = stock/4, moving = stock/2-2*clearance
                guard moving >= 1, cheek >= 1, length >= outer else {
                    throw MCPFailure("Use thicker stock or a smaller gap. The moving leaf must extend at least one barrel radius.")
                }
                func leaf(_ fixed:Bool) -> [Object] {
                    let sign: Double = fixed ? 1 : -1
                    let root = fixed ? edge-0.05 : pivot+length
                    let left = x-sign*outer, right = x+sign*outer
                    let arc: Object = ["type":"arc","id":"eye","center":[x,pivot],"radius":outer,
                                       "startAngleDegrees":fixed ? 0 : 180,"sweepDegrees":180]
                    return [arc,line(1,[left,pivot],[left,root]),line(2,[left,root],[right,root]),line(3,[right,root],[right,pivot])]
                }
                push("Fixed cheek 1",source,start,cheek,join:true,entities:leaf(true))
                push("Fixed cheek 2",source,end-cheek,cheek,join:true,entities:leaf(true))
                push("Captive pin",source,start+cheek-0.05,stock/2+0.1,join:true,
                     profiles:[["shape":"circle","x":x,"y":pivot,"radius":r]])
                let bore: Object = ["type":"circle","id":"bore","center":[x,pivot],"radius":r+clearance]
                push("Moving leaf",nil,start+cheek+clearance,moving,entities:leaf(false)+[bore])
                result.summary = "Hinge about \(a.direction) · \(mm(moving)) mm moving leaf thickness · Ø\(mm(size)) mm pin"
            }
        case .dovetail, .groove, .snap:
            let hook = kind == .snap, cut = kind == .groove
            let edge = simd_dot(hi,frame.yDirection)
            let width = size/2, tip = width + length / 4
            let points: [[Double]]
            if hook {
                guard length >= size*3 else { throw MCPFailure("Use a hook length at least three times its thickness.") }
                points = [[x-width,edge - 0.05], [x+width,edge - 0.05], [x+width,edge+length-size],
                          [x+size,edge+length-size], [x+width,edge+length],[x-width,edge+length]]
            } else if cut {
                // Socket opens on the opposite edge. Offset the sloping walls
                // normally so clearance is uniform rather than measured along U.
                let floor = simd_dot(lo,frame.yDirection), c = clearance * sqrt(1 + 0.25*0.25)
                let neck = width + c, head = tip + c + clearance/4
                points = [[x-neck,floor],[x+neck,floor],[x+head,floor+length+clearance],[x-head,floor+length+clearance]]
            } else {
                points = [[x-width,edge - 0.05],[x+width,edge - 0.05],[x+width,edge],[x+tip,edge+length],[x-tip,edge+length],[x-width,edge]]
            }
            push(kind.title, source, start, stock, join:!cut, entities:polygon(points))
            let contact = cut ? "low" : "high"
            result.summary = "\(plane) profile · \(contact) V edge · full \(mm(stock)) mm thickness"
        }
        return result
    }
}

extension MacCadMCP {
    static var makerToolsTool: Tool {
        tool("maker_tools", """
             Suggest or preview a native Make It Fit split, fastening detail, bore, vent or edge connector. Require revision and body. Optional preset or savedPrinter + savedMaterial supplies calibrated gaps and dimensions. \
             Use preview then plan_status and apply_plan or cancel_plan. Sizes in mm. Split tries rotations and 2–4 pieces on one axis. \
             Use pieces 0 for automatic, joint key (1.5×size wide), round or plain, shiftMM along the cutting normal. \
             Axis x/y/z selects YZ/XZ/XY, normals +X/−Y/+Z. uMM,vMM are offsets from the bounding center on that plane. \
             End tools work on the normal end. Dovetail and snap extend from the high V edge, groove opens at low V. \
             sizeMM is diameter, across flats for nut, neck width for dovetail, slot width for vent or snap thickness. \
             lengthMM is depth, projection, keeper span or vent center distance. clearanceMM per side (0.25 default, 0 for insert pilot). \
             Fit is a bounding-box estimate until the native preview succeeds. Split reports an assemblySVG schematic. Hinge and bearing create captured parts. Check strength and printed fit separately.
             """, ["revision":integer,"body":string,"action":choice(["suggest","preview"]),"kind":choice(MakerTools.Kind.self),
                   "axis":choice(MakerTools.Axis.self),"joint":choice(MakerTools.Joint.self),
                   "widthMM":number,"depthMM":number,"heightMM":number,"marginMM":number,
                   "preset":string,"savedPrinter":string,"savedMaterial":string,
                   "sizeMM":number,"lengthMM":number,"clearanceMM":number,"pieces":integer,
                   "uMM":number,"vMM":number,"shiftMM":number,"slots":integer],
             requiring:["revision","body","action","kind"])
    }

    func makerTools(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in:doc)
        let id: CADID = try args.required("body"), action: String = try args.required("action")
        guard let body = doc.part.bodies.first(where: { $0.id == id }) else { throw MCPFailure("Select one current solid.") }
        var m = MakerTools()
        m.kind = try args.required("kind")
        m.axis = try args.optional("axis") ?? .auto
        m.joint = try args.optional("joint") ?? .key
        let p = args.hasAny(["preset","savedPrinter","savedMaterial"]) ? try printer(args) : nil
        m.bed = try SIMD3(args.optional("widthMM") ?? p?.width ?? 180,
                          args.optional("depthMM") ?? p?.depth ?? 180,
                          args.optional("heightMM") ?? p?.height ?? 180)
        m.margin = try args.optional("marginMM") ?? p?.margin ?? 5
        let gap: Double? = switch m.kind {
        case .insert: 0
        case .keeper: p?.snap
        case .magnet, .teardrop: p.map { $0.holeAllowance / 2 }
        case .hinge, .bearing: p?.clearance
        default: p?.sliding
        }
        m.clearance = try args.optional("clearanceMM") ?? gap ?? 0.25
        m.size = try args.optional("sizeMM") ?? m.kind.defaults.0
        m.length = try args.optional("lengthMM") ?? m.kind.defaults.1
        m.u = try args.optional("uMM") ?? 0
        m.v = try args.optional("vMM") ?? 0
        m.shift = try args.optional("shiftMM") ?? 0
        m.pieces = try args.optional("pieces") ?? 0
        m.slots = try args.optional("slots") ?? 3
        let bounds = body.scene.properties
        let proposal = try m.propose(minimum:bounds.minimum, maximum:bounds.maximum, target:id)
        var response = proposal.details
        response["summary"] = proposal.summary
        response["instructions"] = proposal.instructions
        response["clearanceMM"] = m.clearance
        response["assemblySVG"] = proposal.assemblySVG
        response["steps"] = proposal.recipe.steps
        if action == "preview" {
            guard !proposal.recipe.steps.isEmpty else { throw MCPFailure(proposal.summary) }
            try proposal.preview(body, using:self, document:doc, settings:m)
            response.merge(planStatus(in:doc, compact:true)) { _, new in new }
        } else if action != "suggest" { throw MCPFailure("Choose suggest or preview.") }
        return response
    }
}

private extension MakerTools {
    /// The diagram is deliberately schematic, in assembly order. Plane
    /// positions and fastener sizes come from the same plan used by Apply.
    func assemblyGuide(axis: Axis, count: Int, instructions: [String], u: Double, v: Double,
                       span: Double, target: CADID) -> String {
        let gap = 48, width = (880 - gap*(count-1)) / count
        func mm(_ value: Double) -> String {
            value.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
        }
        let title = joint == .key ? "RECTANGULAR KEY" : joint == .round ? "ROUND PIN" : "PLAIN SEAM"
        let location = "\(axis.plane.rawValue)   ·   U \(mm(u))   V \(mm(v)) mm"
        let subtitle = joint == .plain ? "Flat mating faces" :
            "\(location)   ·   \(joint == .key ? "\(mm(size*1.5)) × \(mm(size))" : "Ø\(mm(size))") × \(mm(length)) mm   ·   \(mm(clearance)) mm gap per side"
        var svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="960" height="510" viewBox="0 0 960 510" font-family="Helvetica,Arial,sans-serif" fill="#072b45">
        <rect width="960" height="510" rx="12" fill="#f3f8fa"/>
        <rect width="960" height="102" fill="#072b45"/>
        <text x="40" y="33" font-size="14" fill="#6ee7d3" letter-spacing="3">MACCAD   /   MAKE IT FIT</text>
        <text x="40" y="77" font-size="30" font-weight="bold" fill="white">\(count) pieces along \(axis.direction)   ·   \(mm(span)) mm assembled</text>
        <text x="918" y="75" text-anchor="end" font-size="17" fill="#e9be7b">\(title)</text>
        """
        for i in 0..<count {
            let x = 40 + i*(width+gap)
            let socket = i == 0 || joint == .plain ? "" : "v-22 h25 v-26 h-25 v-22"
            let peg = i == count-1 || joint == .plain ? "" : "v24 h22 v22 h-22 v24"
            svg += """
            <g transform="translate(\(x) 132)">
            <path d="M0 0 H\(width) \(peg) V70 H0 \(socket) Z" fill="\(i.isMultiple(of:2) ? "#276386" : "#08786d")"/>
            <text x="\(width/2)" y="42" font-size="22" fill="white" text-anchor="middle" font-weight="bold">\(i+1)</text>
            </g>
            """
        }
        svg += """
        <text x="40" y="235" font-size="17">\(subtitle)</text>
        <path d="M40 254h880" stroke="#adc4ce"/>
        <text x="40" y="285" fill="#08786d" font-weight="bold" font-size="16">ASSEMBLY ORDER</text>
        """
        for (i,line) in instructions.enumerated() {
            svg += "<text x=\"40\" y=\"\(320+32*i)\" font-size=\"18\">\(line)</text>"
        }
        return svg + """
        <text x="40" y="480" font-size="14">Planning diagram · Verify the preview and dry fit · Body \(target)</text>
        </svg>
        """
    }
}
