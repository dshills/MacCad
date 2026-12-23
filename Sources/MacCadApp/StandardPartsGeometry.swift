import Foundation
import MacCadCore
import simd

extension StandardPart {
    /// The hole placement command and the library use the same buying key.
    static func purchase(code: String, description: String) -> Object {
        var result: Object = ["code": code, "source": "buy", "description": description]
        let family = code.split(separator: "-").first.flatMap { Family(rawValue:String($0)) }
        if let family {
            result["material"] = "Steel"
            result["finish"] = switch family {
            case .socket, .set, .countersunk, .button: "Black oxide"
            case .nut, .locknut, .tee, .washer, .spring: "Satin"
            default: "Turned"
            }
        } else {
            let supply: (String,String)? = switch code {
            case "T40", "T20": ("Aluminum", "Black anodized")
            case "TUBE25", "BAR25", "CHANNEL30", "ANGLE25", "SPLICE120", "CARD72": ("Aluminum", "Brushed")
            case "HINGE80", "LOCK300", "SLIDE450": ("Steel", "Satin")
            case "PULL128": ("Aluminum", "Brushed and black anodized")
            case "CAST100": ("Steel and polyurethane", "Black and red")
            case "FOOT40": ("Steel and rubber", "Polished and black")
            case "STAND-M3": ("Brass", "Turned")
            case "INSERT-M3": ("Brass", "Knurled")
            case "MAG10": ("Magnet", "Nickel plated")
            default: nil
            }
            if let supply { result["material"] = supply.0; result["finish"] = supply.1 }
        }
        return result
    }

    func recipe(detail: Detail, inputs: [String: Double], frame: PartFrame, prefix: String, finish: Finish = .standard) throws -> MechanicalRecipe {
        guard finishes.contains(finish) else { throw MCPFailure("Choose a finish offered by \(code).") }
        guard levels.contains(detail) else { throw MCPFailure("Choose a detail level offered by \(code).") }
        for (key, value) in inputs {
            guard let field = fields.first(where: { $0.key == key }), field.range.contains(value),
                  !field.integer || value.rounded() == value else {
                throw MCPFailure("Check \(key) against the fields for \(code).")
            }
        }
        let dimensions = defaults.merging(inputs) { _, value in value }
        let length = dimensions["lengthMM"], detailed = detail != .lightweight
        var recipe = MechanicalRecipe(prefix: prefix)
        switch kind {
        case .bearing(let b):
            recipe.bearing(b, at: frame, detailed: detailed, reverse: false)
        case .mechanism(let m):
            recipe = try m.design(frame: frame, prefix: prefix, inputs: dimensions).recipe
        case .stock(let stock):
            recipe = try stock.recipe(frame: frame, detailed: detailed, length: length, prefix: prefix)
        case .fastener(let family, let size):
            var builder = StockBuilder(item: self, frame: frame, detail: detail, recipe: recipe)
            try builder.fastener(family, size, length: length ?? 0)
            recipe = builder.recipe
        case .workshop:
            var builder = StockBuilder(item: self, frame: frame, detail: detail, recipe: recipe)
            try builder.shop(length: length ?? 0)
            recipe = builder.recipe
        }

        // One purchased unit can contain multiple solids. Keep the same group
        // and description on every component while retaining its own finish.
        let indices = recipe.steps.indices.filter { recipe.steps[$0]["command"] as? String == "maccad_set_body" }
        let unit = UUID().uuidString
        var variant = name
        if !isCut, !dimensions.isEmpty {
            variant += " · " + fields.map { field in
                "\(field.key)=\(dimensions[field.key] ?? field.sample)"
            }.joined(separator: ", ")
        }
        var procurement = Self.purchase(code:code, description:variant)
        if isCut {
            procurement["source"] = "cut"
            procurement["lengthAxis"] = frame.axis.x == 1 ? "x" : frame.axis.y == 1 ? "y" : "z"
            procurement["material"] = "Aluminum"
        }
        if indices.count > 1 { procurement["group"] = unit }
        for i in indices {
            guard var arguments = recipe.steps[i]["arguments"] as? Object else { continue }
            if let data = finish.data {
                procurement["material"] = data.material
                procurement["finish"] = finish == .blackOxide ? "Black oxide" : finish.title
                arguments["appearance"] = data.preset
                arguments["densityKgM3"] = data.density
            }
            arguments["procurement"] = procurement
            recipe.steps[i]["arguments"] = arguments
        }
        // Rolling elements are internal to the purchased unit. A patterned
        // tool consumed by a Boolean (e.g. bevel teeth) is not a subpart.
        let groupedPattern: String? = switch kind {
        case .bearing, .mechanism(.roller), .mechanism(.clutch): "maccad_body_pattern"
        case .mechanism(.chain): "maccad_point_pattern"
        default: nil
        }
        if let groupedPattern {
            for i in recipe.steps.indices where recipe.steps[i]["command"] as? String == groupedPattern {
                guard var arguments = recipe.steps[i]["arguments"] as? Object else { continue }
                arguments["samePurchase"] = true
                recipe.steps[i]["arguments"] = arguments
            }
        }
        return recipe
    }
}

private struct StockBuilder {
    typealias O = MCPServer.Object
    typealias Vertex = MechanicalRecipe.Vertex
    let item: StandardPart
    let frame: PartFrame
    let detail: StandardPart.Detail
    var recipe: MechanicalRecipe
    var detailed: Bool { detail != .lightweight }

    func circle(_ diameter: Double, _ x: Double = 0, _ y: Double = 0) -> O {
        ["shape": "circle", "diameter": diameter, "x": x, "y": y]
    }

    func hex(_ flats: Double) -> O {
        ["shape": "regularPolygon", "x": 0, "y": 0, "sides": 6, "inscribedDiameter": flats]
    }

    func box(_ w: Double, _ h: Double, _ radius: Double = 0, x: Double = 0, y: Double = 0) -> O {
        var shape: O = ["shape": "rectangle", "anchor": "center", "x": x, "y": y, "width": w, "height": h]
        if detailed, radius > 0 { shape["shape"] = "roundedRectangle"; shape["radius"] = radius }
        return shape
    }

    mutating func finish(_ body: String, _ finish: String = "turnedSteel", title: String? = nil, density: Double = 7850) {
        let p = frame.center, axis = frame.axis
        if axis.z != 1 || simd_length(p) > 1e-9 {
            let angles = [axis.y == 1 ? -90 : 0, axis.x == 1 ? 90 : 0, 0]
            recipe.add("move_body", ["body": body, "pivot": "origin", "rotationDegrees": angles, "translationMM": [p.x, p.y, p.z]])
        }
        let name = title.map { "\(item.code) · \($0)" } ?? item.name
        recipe.add("set_body", ["body": body, "name": name, "appearance": finish, "densityKgM3": density])
    }

    @discardableResult
    mutating func slab(_ shapes: [O], _ depth: Double, center: Double = 0, plane: String = "XY",
                       points: [[Double]] = [], join target: String? = nil) -> String {
        let key = "sk\(recipe.steps.count)"
        let profiles = shapes.enumerated().map { i, shape in shape.merging(["id": "c\(i)"]) { _, b in b } }
        let lines: [O] = points.indices.map { i in
            ["id": "e\(i)", "type": "line", "start": points[i], "end": points[(i+1) % points.count]]
        }
        recipe.add("create_sketch_geometry", ["plane": plane, "offset": center - depth / 2, "name": item.code + " profile",
                                              "profiles": profiles, "entities": lines], as: key)
        var arguments: O = ["sketch": "$\(key)", "distance": depth]
        if let target { arguments["mode"] = "join"; arguments["target"] = target }
        recipe.add("extrude", arguments, as: key + "solid")
        return "$\(key)solid.bodyID"
    }

    mutating func thread(_ body: String, size: HolePreset.Size, stockLength: Double, midZ: Double) throws {
        let pitch = size.pitch
        // The end of a full twelve-turn M5 helix coincides with the shaft
        // seam. Stop at 11.25 turns to keep the runout off that seam.
        let turns = size == .m5 ? 11.25 : 12.0
        let length = min(turns * pitch, stockLength - 1.2 * pitch)
        guard length >= pitch else { throw MCPFailure("Allow at least 2.2 pitches for a thread and its runout.") }
        let filter: O = ["surface":"cylinder", "nearPointMM":[0,0,midZ], "withinMM":0.001]
        recipe.add("get_topology", ["body":body, "space":"authored", "kind":"face", "filter":filter, "expectedCount":1], as:"wall")
        recipe.add("get_thread_rims", ["wall":"$wall.items.0.selector"], as:"rims")
        recipe.add("thread", ["size":size.rawValue, "length":length, "support":"$rims.items.0.selector"], as:"thread")
    }

    mutating func fastener(_ family: StandardPart.Family, _ size: HolePreset.Size, length: Double) throws {
        let r = StandardFastenerDimensions(size: size)
        let d = size.nominalDiameter, radius = d / 2, head = size.socketHead
        let manufacturing = detail == .manufacturing
        switch family {
        case .spring:
            let h = r.washerThickness, a = r.washerID/2, b = r.washerOD/2
            let section: [Vertex] = [.init(-h*0.25,a), .init(h*0.75,a), .init(h*0.25,b), .init(-h*0.75,b)]
            recipe.turn(item.name, section, origin: frame.center, axis: frame.axis, finish: "satinSteel", density: 7850)
        case .set:
            let bevel = min(length*0.1,d*0.08), recess = min(length*0.35,d*0.5)
            var section: [Vertex] = [.init(-length,0), .init(-length,radius-bevel), .init(-length+bevel,radius),
                                     .init(-bevel,radius), .init(0,radius-bevel)]
            if detailed { section += [.init(0,d*0.25), .init(-recess,d*0.25), .init(-recess,0)] }
            else { section.append(.init(0,0)) }
            recipe.turn(item.name, section, origin: frame.center, axis: frame.axis, finish:"anodizedBlack", density:7850)
        case .shoulder:
            let tip = -length-2*d, h = d*0.75
            var section: [Vertex] = [.init(tip,0), .init(tip,radius), .init(-length,radius),
                                     .init(-length,d*0.625), .init(0,d*0.625), .init(0,d), .init(h,d)]
            if detailed { section += [.init(h,d*0.3), .init(h*0.4,d*0.3), .init(h*0.4,0)] }
            else { section.append(.init(h,0)) }
            recipe.turn(item.name, section, origin: frame.center, axis: frame.axis, finish:"turnedSteel", density:7850)
        case .washer:
            let h = r.washerThickness/2, a = r.washerID/2, b = r.washerOD/2, e = detailed ? h/3 : 0
            let section: [Vertex] = detailed
                ? [.init(-h,a), .init(h,a), .init(h,b-e), .init(h-e,b), .init(-h+e,b), .init(-h,b-e)]
                : [.init(-h,a), .init(h,a), .init(h,b), .init(-h,b)]
            recipe.turn(item.name, section, origin: frame.center, axis: frame.axis, finish: "satinSteel", density: 7850)
        case .nut, .locknut, .tee:
            let bore = manufacturing ? HolePreset(size:size,kind:.tapDrill).diameter : d
            let silhouette = family == .tee ? box(r.nutFlats*1.6, r.nutFlats, d*0.1)
                : detailed ? hex(r.nutFlats) : circle(r.nutFlats * 2 / sqrt(3))
            let h = r.nutThickness
            let body = slab([silhouette, circle(bore)], h)
            if manufacturing { try thread(body, size: size, stockLength: h, midZ: 0) }
            if family == .locknut {
                slab([circle(r.nutFlats*0.9), circle(d)], 0.5*h, center: h*0.65, join: body)
            }
            finish(body, "satinSteel")
        case .socket where detailed:
            recipe.add("socket_head_fastener", ["size": size.rawValue, "length": length], as: "screw")
            let body = "$screw.bodyID"
            if manufacturing { try thread(body, size: size, stockLength: length, midZ: -length/2) }
            finish(body, "anodizedBlack")
        case .stud, .hex:
            let overlap = family == .hex ? min(0.5, r.nutThickness/4) : 0
            let body = slab([circle(d)], length + overlap, center: (overlap - length)/2)
            if family == .hex {
                let shape = detailed ? hex(r.nutFlats) : circle(r.nutFlats*2/sqrt(3))
                slab([shape], r.nutThickness, center: r.nutThickness/2, join: body)
            }
            if manufacturing { try thread(body, size: size, stockLength: length, midZ: -length/2) }
            finish(body)
        case .socket, .button, .countersunk:
            let h = family == .socket ? head.height : d*0.55
            var profile: [Vertex] = [.init(-length,0), .init(-length,radius), .init(0,radius)]
            if family == .countersunk, detailed {
                profile.append(.init(h,radius+h))
            } else if family == .button, detailed {
                profile += [.init(0,d*0.93), .init(h*0.27,d*0.93), .init(h*0.72,d*0.76), .init(h,d*0.48)]
            } else {
                let width = family == .socket ? head.diameter/2 : family == .button ? d*0.93 : radius+h
                profile += [.init(0,width), .init(h,width)]
            }
            if detailed { profile += [.init(h,d*0.29), .init(h*0.44,d*0.29), .init(h*0.44,0)] }
            else { profile.append(.init(h,0)) }
            recipe.turn(item.name, profile, origin: frame.center, axis: frame.axis, finish: "anodizedBlack", density: 7850)
        }
    }
}

private extension StockBuilder {
    mutating func shop(length: Double) throws {
        let body: String
        switch item.code {
        case "T20", "T40":
            let scale = item.code == "T20" ? 0.5 : 1.0
            // One slotted quadrant repeated around the central passage.
            let flank: [[Double]] = [[-20,-20],[-4,-20],[-4,-16],[-8,-16],[-8,-13],
                                     [-5,-10],[5,-10],[8,-13],[8,-16],[4,-16],[4,-20]]
            var path = [[Double]]()
            if detailed {
                for q in 0..<4 {
                    for vertex in flank {
                        var x = vertex[0]*scale, y = vertex[1]*scale
                        for _ in 0..<q { (x,y) = (-y,x) }
                        path.append([x,y])
                    }
                }
            }
            let shapes = detailed ? [circle(7*scale)] : [box(40*scale,40*scale)]
            body = slab(shapes, length, points: path)
            finish(body, "anodizedBlack", density: 2700)
        case "TUBE25", "ANGLE25", "CHANNEL30", "BAR25":
            switch item.code {
            case "TUBE25": body = slab([box(25,25,3),box(21,21,1)], length)
            case "ANGLE25": body = slab([], length, points: [[0,0],[25,0],[25,3],[3,3],[3,25],[0,25]])
            case "CHANNEL30": body = slab([], length, points: [[-15,0],[15,0],[15,20],[13,20],[13,2],[-13,2],[-13,20],[-15,20]])
            default: body = slab([box(25,5,0.5)], length)
            }
            finish(body, "brushedAluminum", density: 2700)
        case "CAST100":
            let holes = detailed ? [circle(9,-34,-24),circle(9,-34,24),circle(9,34,-24),circle(9,34,24)] : []
            body = slab([box(92,72,5)] + holes, 6, center:-3)
            finish(body, "anodizedBlack", title:"Caster mounting plate")
            let yoke = slab([], 22, center:28, plane:"YZ",
                            points:[[-22,-6],[22,-6],[22,-89],[18,-89],[18,-20],[-18,-20],[-18,-89],[-22,-89]])
            finish(yoke, "anodizedBlack", title:"Caster fork")
            let tire = slab([circle(100,28,-78),circle(68,28,-78)], 32, plane:"XZ")
            finish(tire, "garnetMetallic", title:"Polyurethane tire", density:1200)
            let hub = slab([circle(68,28,-78),circle(12,28,-78)], 36, plane:"XZ")
            finish(hub, "pearlWhite", title:"Wheel hub", density:1150)
        case "FOOT40":
            let pad = slab([circle(40)], 12, center:-6)
            finish(pad, "rubber", title:"Leveling pad", density:1200)
            let stem = slab([circle(12)], length, center:length/2)
            if detailed { slab([hex(19)], 7, center:3.5, join:stem) }
            finish(stem, "polishedSteel", title:"Leveling stud")
        case "SLIDE450":
            if !detailed {
                body = slab([box(450,13)], 45)
            } else {
                let outer = slab([],450, plane:"YZ", points:[[-6.5,-22.5],[6.5,-22.5],[6.5,-19],[-3,-19],[-3,19],[6.5,19],[6.5,22.5],[-6.5,22.5]])
                finish(outer, "satinSteel", title:"Cabinet rail")
                body = slab([],450,plane:"YZ",points:[[-2,-18],[6.5,-18],[6.5,18],[-2,18],[-2,15],[3,15],[3,-15],[-2,-15]])
            }
            finish(body, "polishedSteel", title:"Drawer rail")
        case "PULL128":
            body = slab([box(150,13,5)], 13, center:23.5)
            finish(body, "brushedAluminum", title:"Handle", density:2700)
            for x in [-64.0,64.0] {
                let post = slab(detailed ? [circle(13,x),circle(4,x)] : [circle(13,x)], 17, center:8.5)
                finish(post, "anodizedBlack", title:"Handle post", density:2700)
            }
        case "HINGE80":
            for x in [-22.0,22.0] {
                let holes = detailed ? [circle(5,x,-12),circle(5,x,12)] : []
                let leaf = slab([box(36,40,2,x:x)] + holes, 4, center:2)
                finish(leaf, "satinSteel", title:"Hinge leaf")
            }
            let barrel = slab([circle(8,0,3),circle(4,0,3)], 40, plane:"XZ")
            finish(barrel, "polishedSteel", title:"Hinge barrel")
        case "LOCK300":
            let angle = slab([], 20, plane:"XZ",points:[[0,0],[0,-200],[15,-200],[15,-15],[300,-15],[300,0]])
            finish(angle, "anodizedBlack", title:"Shelf support")
            let brace = slab([], 15, plane:"XZ", points:[[15,-195],[285,-15],[258,-15],[15,-177]])
            finish(brace, "satinSteel", title:"Shelf brace")
        case "STAND-M3":
            body = slab([detailed ? hex(5.5) : circle(6.35),circle(3)],length)
            finish(body, "turnedBrass", density:8500)
        case "SPLICE120":
            body = slab([box(120,34,2),circle(6.6,-40),circle(6.6),circle(6.6,40)],5)
            finish(body, "brushedAluminum", density:2700)
        case "CARD72":
            body = slab([box(72,22,2),box(66,16,1)],2)
            finish(body, "brushedAluminum", density:2700)
        case "FAN40":
            let holes = detailed ? [circle(3.5,-16,-16),circle(3.5,-16,16),circle(3.5,16,-16),circle(3.5,16,16)] : []
            let housing = slab([box(40,40,3),circle(37)] + holes,10)
            finish(housing, "texturedNylon", title:"Fan frame", density:1150)
            body = slab([circle(15)],10)
            finish(body, "anodizedBlack", title:"Fan motor")
            if detailed {
                var path = [[Double]]()
                for i in 0..<7 {
                    let a = Double(i)*2*Double.pi/7
                    for (offset,radius) in [(0.0,8.0),(0.24,17.8),(0.64,17.8),(0.38,8.0)] {
                        path.append([cos(a+offset)*radius,sin(a+offset)*radius])
                    }
                }
                let fan = slab([circle(15.1)],4,points:path)
                finish(fan, "texturedNylon", title:"Fan blades", density:1150)
            }
        case "INSERT-M3":
            let h = length/2
            let profile: [Vertex] = [.init(-h,1.5),.init(h,1.5),.init(h,2.3),.init(h*0.22,2.3),
                                     .init(h*0.22,2),.init(-h*0.22,2),.init(-h*0.22,2.3),.init(-h,2.3)]
            recipe.turn(item.name, profile, origin:frame.center, axis:frame.axis,
                        finish:detailed ? "knurledBrass" : "turnedBrass",density:8500)
        case "MAG10":
            body = slab([circle(10)], length)
            finish(body, detailed ? "polishedChrome" : "steel", density:7500)
        default:
            throw MCPFailure("No standard recipe for \(item.code).")
        }
    }
}
