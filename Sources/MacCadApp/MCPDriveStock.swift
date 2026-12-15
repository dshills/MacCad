import Foundation
import MacCadCore
import MacCadSketch
import simd

/// House sizes for design studies. These codes are deliberately distinct
/// from manufacturer parts. Each entry is built from native features.
enum DriveStock: String, CaseIterable {
    case washer = "W6", nut = "N6", screw = "SH6", clip = "CL20"
    case seal = "SE40", oRing = "OR40", key = "K6", hub = "KH20"
    case spring = "SP20", rail = "LR15", ballScrew = "BS16"
    case pulley = "P20", belt = "B60", sprocket = "S16", chain = "C48", sleeve = "SC14"

    struct Entry {
        let name, mounting: String
        let bore, length: Double?
        init(_ name: String, _ mounting: String, bore: Double? = nil, length: Double? = nil) {
            self.name = name; self.mounting = mounting; self.bore = bore; self.length = length
        }
    }
    var entry: Entry {
        switch self {
        case .washer: Entry("M6 flat washer", "6.4 mm hole, 12 mm outside diameter, 1.6 mm thick", bore: 6.4)
        case .nut: Entry("M6 hex nut blank", "10 mm flats, 5 mm high, smooth 6 mm bore", bore: 6)
        case .screw: Entry("M6 socket head fastener", "Center at head seat, shank runs toward negative axis", length: 25)
        case .clip: Entry("External circlip retaining ring", "19 mm groove diameter, 1.2 mm thick, 20 mm shaft", bore: 19)
        case .seal: Entry("Rotary shaft seal", "40 mm journal, 55 mm housing, 7 mm width", bore: 40)
        case .oRing: Entry("O-ring", "40 mm free inside diameter, 3 mm section", bore: 40)
        case .key: Entry("Parallel key", "6 by 6 mm, centered in its seat", length: 24)
        case .hub: Entry("Keyway hub", "20 mm bore, 6 mm key, 13 mm to keyway floor", bore: 20, length: 24)
        case .spring: Entry("Compression spring", "20 mm mean diameter, 2 mm wire, 8 turns at 5 mm pitch")
        case .rail: Entry("Linear rail", "15 by 12 mm, 5.5 mm through holes on 30 mm centers", length: 120)
        case .ballScrew: Entry("Ball screw and flanged nut", "16 mm travel envelope with 28 mm nut and 42 mm flange, no raceways", length: 120)
        case .pulley: Entry("Timing pulley", "20 teeth, 5 mm pitch, 10 mm face, 12 mm bore", bore: 12)
        case .belt: Entry("Timing belt", "60 pitches of 5 mm around two P20 pulleys 100 mm apart, 10 mm wide")
        case .sprocket: Entry("Roller chain sprocket", "16 teeth, 8 mm pitch, 6 mm face, 12 mm bore", bore: 12)
        case .chain: Entry("Roller chain", "48 pitches of 8 mm around two S16 sprockets 128 mm apart, 8 mm wide")
        case .sleeve: Entry("Shaft coupling sleeve", "14 mm straight bore, 24 mm outside diameter", bore: 14, length: 32)
        }
    }

    var info: MCPServer.Object {
        var row: MCPServer.Object = ["code": rawValue, "family": String(describing: self), "name": entry.name,
            "mounting": entry.mounting, "source": "MacCad concept geometry"]
        row["boreMM"] = entry.bore
        row["lengthMM"] = entry.length
        return row
    }

    func recipe(frame: PartFrame, detailed: Bool, length requested: Double?, prefix: String) throws -> MechanicalRecipe {
        typealias O = MCPServer.Object
        typealias V = SIMD3<Double>
        let name = entry.name, center = frame.center, axis = frame.axis
        if let requested {
            guard entry.length != nil, (1...1000).contains(requested),
                  self != .ballScrew || requested >= 40, self != .rail || (30...480).contains(requested) else {
                throw MCPFailure("Use lengthMM only for adjustable stock. Choose 1–1000 mm, 30–480 for a rail or 40–1000 for a screw assembly.")
            }
        }
        let length = requested ?? entry.length ?? 0
        var recipe = MechanicalRecipe(prefix: prefix)
        func circle(_ diameter: Double, x: Double = 0, y: Double = 0) -> O {
            ["shape": "circle", "diameter": diameter, "x": x, "y": y]
        }
        func place(_ key: String, _ title: String, finish: String, displacement: Double = 0) {
            let p = center + axis * displacement
            let body = "$\(key).bodyID"
            if axis.z != 1 || simd_length(p) > 1e-9 {
                let rotation = [axis.y == 1 ? -90 : 0, axis.x == 1 ? 90 : 0, 0]
                recipe.add("move_body", ["body": body, "pivot":"origin", "rotationDegrees":rotation, "translationMM":[p.x,p.y,p.z]])
            }
            let density = finish == "rubber" ? 1200 : finish == "turnedBrass" ? 8500 : 7850
            recipe.add("set_body", ["body":body, "name":title, "appearance":finish, "densityKgM3":density])
        }
        func extrude(_ profiles: [O], _ depth: Double, entities: [O] = [], finish: String = "turnedSteel", title: String? = nil, shift: Double = 0) {
            let key = "piece\(recipe.steps.count)"
            let shapes = profiles.enumerated().map { i, value in value.merging(["id":"c\(i)"]) { _, new in new } }
            recipe.add("create_sketch_geometry", ["name": (title ?? name) + " profile", "plane":"XY", "offset":shift-depth/2,
                                                 "entities":entities, "profiles":shapes], as: key)
            recipe.add("extrude", ["sketch":"$"+key,"distance":depth], as:key+"stock")
            place(key+"stock", title ?? name, finish:finish)
        }
        func box(_ width: Double, _ height: Double, radius: Double = 0) -> O {
            var box: O = ["shape": "rectangle", "anchor":"center", "width":width, "height":height, "x":0, "y":0]
            if radius > 0 { box["shape"] = "roundedRectangle"; box["radius"] = radius }
            return box
        }
        func ring(_ outer: Double, _ inner: Double, _ depth: Double, _ finish: String, bevel: Double = 0.2) {
            let h = depth / 2, r = outer / 2, b = inner / 2, t = detailed ? bevel : 0
            if t == 0 { extrude([circle(outer),circle(inner)], depth, finish:finish); return }
            recipe.turn(name, [.init(-h,b), .init(h,b), .init(h,r-t), .init(h-t,r), .init(-h+t,r), .init(-h,r-t)],
                        origin:center, axis:axis, finish:finish, density:7850)
        }
        switch self {
        case .washer: ring(12,6.4,1.6,"polishedSteel")
        case .sleeve: ring(24,14,length,"turnedSteel",bevel:min(1,length/4))
        case .nut:
            let hex: O = ["shape":"regularPolygon", "x":0, "y":0, "sides":6, "inscribedDiameter":10]
            extrude([hex,circle(6)],5)
        case .screw:
            recipe.add("socket_head_fastener", ["size":"m6", "length":length], as:"fastener")
            place("fastener", name, finish:"anodizedBlack")
        case .clip:
            let clip: O = ["shape":"arcSlot", "x":0, "y":0, "pathRadius":10.75, "width":2.5, "startAngleDegrees":12, "sweepDegrees":336]
            let holes = [-1.0,1.0].map { circle(1.1,x:10.75*cos(Double.pi/15),y:$0*10.75*sin(Double.pi/15)) }
            extrude([clip] + (detailed ? holes : []),1.2,finish:"anodizedBlack")
        case .seal:
            if detailed {
                recipe.turn(name, [.init(-3.5,20),.init(-2.5,20),.init(1.8,22),.init(-2,22),.init(-2,26),.init(3.5,26),
                                   .init(3.5,27.5),.init(-3.5,27.5)],origin:center,axis:axis,finish:"rubber",density:1200)
            } else { extrude([circle(55),circle(40)],7,finish:"rubber") }
        case .oRing:
            let section: O = ["type":"circle","id":"section","center":[21.5,0],"radius":1.5]
            recipe.add("create_sketch_geometry", ["name":name+" section", "plane":"XZ","entities":[section]], as:"cord")
            recipe.add("revolve", ["sketch":"$cord","axis":["type":"sketchY"],"angleDegrees":360], as:"seal")
            place("seal", name, finish:"rubber")
        case .key: extrude([box(6,6,radius:detailed ? 0.3 : 0)],length,finish:"polishedSteel")
        case .hub:
            let bore: O = ["shape":"keyway","x":0,"y":0,"diameter":20,"width":6,"offset":13]
            extrude([circle(36),bore],length,finish:"turnedBrass")
        case .spring:
            if detailed {
                recipe.add("helical_coil", ["meanDiameter":20,"wireDiameter":2,"pitch":5,"turns":8], as:"spring")
                place("spring", name, finish:"polishedSteel", displacement:-20)
            } else { extrude([circle(22),circle(18)],42) }
        case .rail:
            let n = Int(length/30)
            var profiles = [box(15,length,radius:detailed ? 1.5 : 0)]
            if detailed {
                for i in 0..<n { profiles.append(circle(5.5,y:(Double(i)-Double(n-1)/2)*30)) }
            }
            extrude(profiles,12,finish:"brushedTitanium")
        case .ballScrew:
            extrude([circle(16)],length,finish:"polishedSteel",title:"Ball screw · travel cylinder")
            var flange = [circle(42),circle(16.04)]
            if detailed {
                for i in 0..<6 {
                    let a = Double(i) * Double.pi / 3
                    flange.append(circle(3.4,x:17.5*cos(a),y:17.5*sin(a)))
                }
            }
            extrude(flange,5,finish:"turnedSteel",title:"Ball screw · flange",shift:-13.5)
            extrude([circle(28),circle(16.04)],27,finish:"turnedBrass",title:"Ball screw · nut",shift:2.5)
        case .pulley, .sprocket:
            let timing = self == .pulley
            let teeth = timing ? 20 : 16
            let radius = timing ? 50/Double.pi : 4/sin(Double.pi/16)
            let width = timing ? 10.0 : 6.0
            if !detailed {
                extrude([circle(2*radius),circle(12)],width)
                break
            }
            var points = [[Double]]()
            for i in 0..<teeth {
                for (phase, offset) in [(-0.38,-1.8),(-0.21,0.0),(0.21,0.0),(0.38,-1.8)] {
                    let a = (Double(i)+phase) * 2 * Double.pi / Double(teeth)
                    points.append([(radius+offset)*cos(a),(radius+offset)*sin(a)])
                }
            }
            let lines: [O] = points.indices.map { i in
                ["id":"tooth\(i)", "type":"line", "start":points[i], "end":points[(i+1)%points.count]]
            }
            extrude([circle(12)],width,entities:lines,finish:timing ? "turnedBrass" : "turnedSteel")
        case .belt, .chain:
            let timing = self == .belt
            let radius = timing ? 50/Double.pi : 4/sin(Double.pi/16)
            let spacing = timing ? 100.0 : 128.0
            func slot(_ r: Double) -> O {
                ["shape":"slot", "x":-spacing/2, "y":0, "width":2*r, "centerDistance":spacing]
            }
            let loops = [slot(radius+3),slot(radius)]
            if detailed && !timing {
                for shift in [-3.0,3.0] {
                    extrude(loops,2,finish:"turnedSteel",title:"Chain · side plates",shift:shift)
                }
                extrude([slot(radius+2.4),slot(radius+0.6)],4,finish:"anodizedBlack",title:"Chain · roller path")
            } else {
                extrude(loops,timing ? 10 : 8,finish:timing ? "rubber" : "turnedSteel")
            }
        }
        return recipe
    }
}
