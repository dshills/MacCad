import Foundation
import MacCadCore
import simd

/// House geometry. A field is a recipe input. Only dimensions explicitly
/// referenced by native features become live document parameters.
enum MechanismPart: String, CaseIterable {
    typealias Object = MCPServer.Object
    case straight = "BV", spiral = "SBV", timing = "TBL", chain = "RCH", idler = "TEN"
    case cardan = "UJ", flexible = "FX", compression = "SC", extensionSpring = "SE", torsion = "ST"
    case ratchet = "RP", clutch = "OC", cam = "EC", hydraulic = "HY", pneumatic = "PN", roller = "RB"

    case pivot = "FP8", spacer = "FS8", seal = "OR8", clip = "RC8"

    struct Field {
        let key, label: String
        let sample: Double
        let range: ClosedRange<Double>
        let integer: Bool

        init(_ key: String, _ label: String, _ sample: Double, _ range: ClosedRange<Double>, integer: Bool = false) {
            self.key = key
            self.label = label
            self.sample = sample
            self.range = range
            self.integer = integer
        }

        var info: Object {
            ["key": key, "label": label, "default": sample, "minimum": range.lowerBound,
             "maximum": range.upperBound, "integer": integer]
        }
    }

    struct Design {
        var recipe: MechanicalRecipe
        var dimensions: [String:Double]
        var metrics = [String:Double]()
        var summary = ""
        var trace = [[String:Double]]()
    }

    var name: String {
        switch self {
        case .straight: "Straight bevel gear"
        case .spiral: "Spiral bevel gear"
        case .timing: "Timing belt drive"
        case .chain: "Roller chain"
        case .idler: "Slotted tensioner"
        case .cardan: "Universal joint"
        case .flexible: "Flexible coupling"
        case .compression: "Compression spring"
        case .extensionSpring: "Extension spring"
        case .torsion: "Torsion spring"
        case .ratchet: "Ratchet and pawl"
        case .clutch: "Overrunning clutch"
        case .cam: "Eccentric cam"
        case .hydraulic: "Hydraulic cylinder"
        case .pneumatic: "Pneumatic cylinder"
        case .roller: "Roller bearing"
        case .pivot: "Grooved hinge pin"
        case .spacer: "Thrust spacer"
        case .seal: "Metric O-ring seal"
        case .clip: "External retaining ring"
        }
    }

    var detail: String {
        switch self {
        case .straight, .spiral: "90° shaft pair. One tapered wheel with lofted teeth. Check the actual tooth form and mesh separately."
        case .timing: "Two 16-tooth pulleys. Straight runs in local X. Tooth clearances are illustrative."
        case .chain: "Two 16-tooth pitch paths. Individual rollers with continuous side plates. No sprockets or pins."
        case .idler: "Idler and axle slide along a 30 mm arm slot. Position is measured from the pivot."
        case .cardan: "Two yokes and a cross in the straight pose. Bend sets the calculated speed variation only."
        case .flexible: "Two collars with a corrugated flexible sleeve. Nominal unloaded pose."
        case .compression, .extensionSpring, .torsion: "Round steel wire. Estimated rate neglects end effects, initial tension and stresses. End fittings shown separately."
        case .ratchet: "Sawtooth wheel with parked pawl. One tooth per index. Check engagement and relief before use."
        case .clutch: "Ramp pockets and rollers in the released pose. Ideal locked ratio. No friction or load rating."
        case .cam: "Offset disc and translating roller at full lift. Lift is the total stroke along local X."
        case .hydraulic, .pneumatic: "Double acting. Center at retracted piston. Static differential pressure, ignoring seals and friction."
        case .pivot: "Ø8 journal with a Ø7.6 × 0.9 groove and a headed shoulder. Center at the middle of the grip."
        case .spacer: "Thrust washer with an adjustable bore and thickness. Center on the shaft."
        case .seal: "Round cord in the free state. Check installed squeeze and gland fill separately."
        case .clip: "Ø8 shaft, installed envelope in a Ø7.6 × 0.9 groove. Simplified open band, omitting the plier lugs."
        case .roller: "Uncaged cylindrical rollers. Ideal pitch kinematics with a stationary outer race. No load rating."
        }
    }

    var fields: [Field] {
        let bore = Field("boreMM", "Bore (mm)", 12, 4...18)
        let teeth = Field("teeth", "Teeth", 20, 12...28, integer:true)
        switch self {
        case .pivot: return [Field("gripMM", "Grip (mm)", 20, 4...120)]
        case .spacer: return [Field("boreMM","Bore (mm)",8.2,2...60), Field("odMM","Outside (mm)",14,4...90),
                              Field("widthMM","Thickness (mm)",1,0.2...20)]
        case .seal: return [Field("boreMM","Free ID (mm)",8,2...120),Field("cordMM","Cord (mm)",1.5,0.5...6)]
        case .clip: return [Field("openingDegrees","Opening (°)",32,15...65)]
        case .straight, .spiral:
            return [teeth, Field("mateTeeth", "Mate teeth", 24, 12...60, integer:true),
                    Field("moduleMM", "Outer module (mm)", 2, 1...5), bore]
                + (self == .spiral ? [Field("spiralDegrees", "Spiral angle (°)", 28, -40...40)] : [])
        case .timing, .chain:
            return [Field("pitchMM", "Pitch (mm)", self == .timing ? 5 : 8, 3...12),
                    Field("spanPitches", "Straight pitches", 12, 7...20, integer:true)]
        case .idler:
            return [Field("positionMM", "Position (mm)", 32, 20...50),
                    Field("diameterMM", "Roller Ø (mm)", 24, 16...32)]
        case .cardan:
            return [Field("sizeMM", "Fork width (mm)", 32, 12...80), Field("bendDegrees", "Calculate at (°)", 20, 0...60)]
        case .flexible: return [bore, Field("lengthMM", "Length (mm)", 44, 30...90)]
        case .compression, .extensionSpring, .torsion:
            return [Field("meanMM", "Mean Ø (mm)", 20, 8...70), Field("wireMM", "Wire Ø (mm)", 2, 0.5...6),
                    Field("pitchMM", "Pitch (mm)", self == .compression ? 6 : 2.5, 0.6...25),
                    Field("turns", "Active turns", 7, 3...32, integer:true)]
        case .ratchet: return [teeth, bore]
        case .clutch, .roller: return [Field("boreMM", "Bore (mm)", 25, 10...60), Field("widthMM", "Width (mm)", 16, 8...36)]
        case .cam: return [Field("liftMM", "Lift (mm)", 10, 0.5...20), Field("discMM", "Disc Ø (mm)", 44, 20...100), bore]
        case .hydraulic, .pneumatic:
            return [Field("boreMM", "Bore (mm)", self == .hydraulic ? 40 : 32, 12...100),
                    Field("strokeMM", "Stroke (mm)", 80, 10...500), Field("extensionMM", "Extension (mm)", 35, 0...500),
                    Field("pressureMPa", "Pressure (MPa)", self == .hydraulic ? 10 : 0.6, 0...(self == .hydraulic ? 40 : 1.2))]
        }
    }

    var defaults: [String:Double] { Dictionary(uniqueKeysWithValues: fields.map { ($0.key,$0.sample) }) }

    func bodyCount(_ dimensions: [String:Double]) -> Int {
        switch self {
        case .straight, .spiral, .compression, .pivot, .spacer, .seal, .clip: 1
        case .hydraulic, .pneumatic, .ratchet, .cam: 2
        case .chain: 18 + 2 * Int(dimensions["spanPitches"] ?? 12)
        case .roller: 14
        case .clutch: 10
        default: 3
        }
    }

    var info: Object {
        var row: Object = ["code":rawValue, "name":name, "family":"mechanism", "mounting":detail,
                           "fields":fields.map(\.info), "dimensions":defaults, "bodyCount":bodyCount(defaults)]
        row["boreMM"] = defaults["boreMM"]
        return row
    }

    func design(frame: PartFrame, prefix: String, inputs: [String:Double]) throws -> Design {
        var d = defaults
        for (key,value) in inputs {
            guard let field = fields.first(where: { $0.key == key }) else {
                throw MCPFailure("Unknown \(rawValue) dimension \(key). Choose from \(d.keys.sorted().joined(separator:", ")).")
            }
            guard field.range.contains(value), !field.integer || value.rounded() == value else {
                throw MCPFailure("Use \(field.integer ? "a whole number" : "a value") from \(field.range.lowerBound) to \(field.range.upperBound) for \(field.label).")
            }
            d[key] = value
        }
        var design = Design(recipe:MechanicalRecipe(prefix:prefix), dimensions:d)
        switch self {
        case .pivot, .spacer, .seal, .clip: try hardware(&design,frame)
        case .hydraulic, .pneumatic: try cylinder(&design, frame)
        case .cam, .ratchet, .idler: try indexer(&design, frame)
        case .clutch, .roller: try rolling(&design, frame)
        case .straight, .spiral: try bevel(&design, frame)
        case .compression, .extensionSpring, .torsion: try spring(&design, frame)
        case .timing, .chain: transmission(&design, frame)
        case .cardan, .flexible: try coupling(&design, frame)
        }
        return design
    }
}

private extension MechanismPart {
    typealias V = SIMD3<Double>
    typealias Vertex = MechanicalRecipe.Vertex
    static let tau = Double.pi * 2

    func circle(_ diameter: Any, _ x: Any = 0, _ y: Any = 0) -> Object {
        ["shape":"circle", "x":x, "y":y, "diameter":diameter]
    }

    func polar(_ r: Double, _ a: Double) -> [Double] { [r*cos(a), r*sin(a)] }

    func lines(_ points: [[Double]]) -> [Object] {
        points.indices.map { i in
            ["id":"e\(i)", "type":"line", "start":points[i], "end":points[(i+1)%points.count]]
        }
    }

    func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...3))) }

    func turn(_ recipe: inout MechanicalRecipe, _ frame: PartFrame, _ title: String, _ section: [Vertex], _ finish: String) {
        recipe.turn("\(name) · \(title)", section, origin:frame.center, axis:frame.axis, finish:finish,
                    density:finish == "rubber" ? 1200 : 7850)
    }

    func place(_ recipe: inout MechanicalRecipe, _ frame: PartFrame, _ body: String, _ title: String, _ finish: String) {
        let p = frame.center, axis = frame.axis
        if axis.z != 1 || simd_length(p) > 1e-10 {
            let rotation = [axis.y == 1 ? -90 : 0, axis.x == 1 ? 90 : 0, 0]
            recipe.add("move_body", ["body":body, "pivot":"origin", "rotationDegrees":rotation, "translationMM":[p.x,p.y,p.z]])
        }
        let density = finish == "rubber" ? 1200 : finish == "turnedBrass" ? 8500 : 7850
        recipe.add("set_body", ["body":body, "name":"\(name) · \(title)", "appearance":finish, "densityKgM3":density])
    }

    @discardableResult
    func plate(_ recipe: inout MechanicalRecipe, _ frame: PartFrame, _ title: String, _ depth: Double,
               _ profiles: [Object], points: [[Double]] = [], shift: Double = 0, plane: String = "XY",
               finish: String = "turnedSteel") -> String {
        let key = "slab\(recipe.steps.count)"
        let shapes = profiles.enumerated().map { index, shape in shape.merging(["id":"c\(index)"]) { _,b in b } }
        recipe.add("create_sketch_geometry", ["name":"\(title) profile", "plane":plane, "offset":shift-depth/2,
                                               "profiles":shapes, "entities":lines(points)], as:key)
        recipe.add("extrude", ["sketch":"$"+key, "distance":depth], as:key+"stock")
        let body = "$\(key)stock.bodyID"
        place(&recipe, frame, body, title, finish)
        return body
    }

    // MOD-114. Metric service parts. The pivot shoulder sits at +grip/2.
    func hardware(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        switch self {
        case .pivot:
            let g = d["gripMM"]! / 2
            let grip = try result.recipe.length("grip",g*2)
            let profile = [Vertex(-g-2,0),Vertex(-g-2,3.7),Vertex(-g-1.7,4),Vertex(-g-0.9,4),
                           Vertex(-g-0.9,3.8),Vertex(-g,3.8),Vertex(-g,4),Vertex(g,4),Vertex(g,6),
                           Vertex(g+1.6,6),Vertex(g+2,5.6),Vertex(g+2,0)]
            let bound = profile.map { v in
                let delta = v.x > 0 ? v.x-g : v.x+g
                let prefix = (v.x > 0 ? "" : "-") + grip + " / 2"
                let suffix = String(format:" %c %.3f mm",locale:Locale(identifier:"en_US_POSIX"),delta < 0 ? 45 : 43,abs(delta))
                return Vertex(v.x,v.r,prefix+suffix)
            }
            turn(&result.recipe,frame,"FP8",bound,"groundSteel")
            result.metrics = ["shaftMM":8,"overallMM":2*g+4,"grooveDiameterMM":7.6,"grooveWidthMM":0.9]
            result.summary = "Ø8   ·   Grip \(number(2*g)) mm   ·   RC8 retainer"
        case .spacer:
            let id = d["boreMM"]!, od = d["odMM"]!, w = d["widthMM"]!
            guard od >= id+1 else { throw MCPFailure("Leave at least 0.5 mm radial spacer wall.") }
            let hole = try result.recipe.length("bore",id)
            let outside = try result.recipe.length("outside",od)
            plate(&result.recipe,frame,"Spacer",w,[circle(outside),circle(hole)],finish:"turnedBrass")
            result.metrics = ["wallMM":(od-id)/2,"volumeMM3":Double.pi*(od*od-id*id)*w/4]
            result.summary = "\(number((od-id)/2)) mm radial wall"
        case .seal:
            let id = d["boreMM"]!, cord = d["cordMM"]!
            let center = (id+cord)/2
            result.recipe.add("create_sketch_geometry",["name":"Seal section","plane":"XZ","entities":[],
                "profiles":[["shape":"circle","id":"section","x":0,"y":center,"diameter":cord]]],as:"cord")
            result.recipe.add("revolve",["sketch":"$cord","axis":["type":"sketchX"],"angleDegrees":360],as:"seal")
            let axis = frame.axis
            result.recipe.add("move_body",["body":"$seal.bodyID","pivot":"origin",
                "rotationDegrees":[0.0,axis.z == 1 ? -90.0 : 0,axis.y == 1 ? 90.0 : 0],
                "translationMM":[frame.center.x,frame.center.y,frame.center.z]])
            result.recipe.add("set_body",["body":"$seal.bodyID","name":name,"appearance":"rubber","densityKgM3":1200])
            result.metrics = ["outsideMM":id+2*cord,"sectionMM2":Double.pi*cord*cord/4]
            result.summary = "Free OD \(number(id+2*cord)) mm"
        case .clip:
            let opening = d["openingDegrees"]!
            let a = opening/2, sweep = 360-opening
            let arcs: [Object] = [["id":"rim","type":"arc","center":[0,0],"radius":5.3,"startAngleDegrees":a,"sweepDegrees":sweep],
                                  ["id":"seat","type":"arc","center":[0,0],"radius":3.8,"startAngleDegrees":a,"sweepDegrees":sweep]]
            let ends: [Object] = [a,-a].enumerated().map { i, angle in
                ["id":"end\(i)","type":"line","start":polar(3.8,angle * .pi/180),"end":polar(5.3,angle * .pi/180)]
            }
            result.recipe.add("create_sketch_geometry",["name":"Open ring","plane":"XY","offset":-0.4,"entities":arcs+ends],as:"ring")
            result.recipe.add("extrude",["sketch":"$ring","distance":0.8],as:"band")
            place(&result.recipe,frame,"$band.bodyID","RC8","turnedSteel")
            result.metrics = ["shaftMM":8,"grooveDiameterMM":7.6,"grooveWidthMM":0.9,"axialPlayMM":0.1]
            result.summary = "0.8 mm ring   ·   0.1 mm nominal axial play"
        default: preconditionFailure()
        }
    }

    func cylinder(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        let bore = d["boreMM"]!, stroke = d["strokeMM"]!, x = d["extensionMM"]!, pressure = d["pressureMPa"]!
        guard x <= stroke else { throw MCPFailure("Extension must fit inside the stroke.") }
        let b = try result.recipe.length("bore",bore), s = try result.recipe.length("stroke",stroke)
        let e = try result.recipe.length("extension",x)
        let r = bore/2, rod = r/2
        turn(&result.recipe, frame, "Barrel", [
            Vertex(-10,0), Vertex(-6,0), Vertex(-6,r,nil,b+" / 2"),
            Vertex(stroke+6,r,s+" + 6 mm",b+" / 2"), Vertex(stroke+6,rod+0.2,s+" + 6 mm",b+" / 4 + 0.2 mm"),
            Vertex(stroke+12,rod+0.2,s+" + 12 mm",b+" / 4 + 0.2 mm"),
            Vertex(stroke+12,r+3,s+" + 12 mm",b+" / 2 + 3 mm"),
            Vertex(stroke+10,r+5,s+" + 10 mm",b+" / 2 + 5 mm"),
            Vertex(-8,r+5,nil,b+" / 2 + 5 mm"), Vertex(-10,r+3,nil,b+" / 2 + 3 mm")
        ], self == .hydraulic ? "cobaltMetallic" : "garnetMetallic")
        let end = e+" + "+s+" + 20 mm"
        turn(&result.recipe, frame, "Piston", [
            Vertex(x-5,0,e+" - 5 mm"), Vertex(x+stroke+20,0,end),
            Vertex(x+stroke+20,rod-1,end,b+" / 4 - 1 mm"), Vertex(x+stroke+19,rod,end+" - 1 mm",b+" / 4"),
            Vertex(x+5,rod,e+" + 5 mm",b+" / 4"), Vertex(x+5,r-0.1,e+" + 5 mm",b+" / 2 - 0.1 mm"),
            Vertex(x-5,r-0.1,e+" - 5 mm",b+" / 2 - 0.1 mm")
        ], "polishedSteel")
        let thrust = Double.pi*r*r*pressure
        result.metrics = ["extendN":thrust, "retractN":0.75*thrust, "volumeML":Double.pi*r*r*stroke/1000,
                          "travelRemainingMM":stroke-x, "rodDiameterMM":2*rod]
        result.summary = "Push \(number(thrust)) N   ·   Pull \(number(0.75*thrust)) N   ·   Travel left \(number(stroke-x)) mm"
    }

    func indexer(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        if self == .idler {
            let x = d["positionMM"]!, od = d["diameterMM"]!
            let position = try result.recipe.length("position",x)
            let outer = try result.recipe.length("diameter",od)
            let arm: Object = ["shape":"slot","x":0,"y":0,"width":16,"centerDistance":54]
            let slot: Object = ["shape":"slot","x":20,"y":0,"width":6.4,"centerDistance":30]
            plate(&result.recipe, frame, "Arm", 5, [arm,slot,circle(6)], shift:-8.5, finish:"cobaltMetallic")
            plate(&result.recipe, frame, "Idler", 11, [circle(outer,position),circle(6.4,position)], finish:"turnedBrass")
            plate(&result.recipe, frame, "Axle", 22, [circle(6,position)], shift:-3, finish:"polishedSteel")
            result.metrics = ["remainingMM":50-x, "radiusMM":od/2]
            result.summary = "Slot travel left \(number(50-x)) mm"
        } else if self == .cam {
            let lift = d["liftMM"]!, disc = d["discMM"]!, bore = d["boreMM"]!
            guard disc >= lift + bore + 4 else { throw MCPFailure("Leave 2 mm of web between bore and cam rim.") }
            let travel = try result.recipe.length("lift",lift), diameter = try result.recipe.length("disc",disc)
            let hole = try result.recipe.length("bore",bore)
            let offset = travel+" / 2"
            plate(&result.recipe, frame, "Disc", 9, [circle(diameter,offset),circle(hole)], finish:"turnedBrass")
            let center = offset+" + "+diameter+" / 2 + 6 mm"
            plate(&result.recipe, frame, "Follower", 10, [circle(12,center),circle(5,center)], finish:"polishedSteel")
            let r = disc/2+6, e = lift/2
            for i in 0...36 {
                let a = Double(i)*Self.tau/36
                let x = e*cos(a) + sqrt(r*r - pow(e*sin(a),2))
                result.trace.append(["inputDegrees":Double(i*10),"followerXMM":x,"liftMM":x-r+e])
            }
            result.metrics = ["followerMinMM":r-e, "followerMaxMM":r+e, "maxPressureAngleDegrees":asin(e/r)*180 / .pi]
            result.summary = "Roller center \(number(r-e))–\(number(r+e)) mm   ·   One stroke per turn"
        } else {
            let n = Int(d["teeth"]!), step = Self.tau / Double(n)
            let bore = try result.recipe.length("bore",d["boreMM"]!)
            var teeth = [[Double]]()
            for i in 0..<n {
                let a = step*Double(i)
                teeth += [polar(21,a),polar(26,a),polar(26,a+step*0.12)]
            }
            plate(&result.recipe, frame, "Wheel", 7, [circle(bore)], points:teeth, finish:"turnedBrass")
            plate(&result.recipe, frame, "Pawl", 6, [circle(4,30,-14)],
                  points:[[25.4,-0.32],[26.8,-0.32],[33,-12],[33,-17],[27,-17],[26.5,-5]], finish:"cobaltMetallic")
            result.metrics = ["stepDegrees":360/Double(n), "pivotXMM":30, "pivotYMM":-14]
            result.summary = "\(number(360/Double(n)))° per click"
        }
    }
}

private extension MechanismPart {
    func rolling(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        let bore = d["boreMM"]!, width = d["widthMM"]!, count = self == .roller ? 12 : 8
        let r = bore/2, track = r+7, roller = min(3.0,track*0.22)
        let step = Self.tau / Double(count)
        let hole = try result.recipe.length("bore",bore)
        plate(&result.recipe, frame, "Inner race", width, [circle(2*(track-roller-0.05)),circle(hole)])
        if self == .roller {
            plate(&result.recipe, frame, "Outer race", width, [circle(2*(track+7)),circle(2*(track+roller+0.05))],
                  finish:"cobaltMetallic")
            let ratio = 0.5*(1-roller/track)
            result.metrics = ["pitchDiameterMM":2*track, "rollerDiameterMM":2*roller, "cageSpeedRatio":ratio,
                              "rollerSpinRatio":-(track-roller)/(2*roller)]
            result.summary = "Cage speed \(number(ratio)) × shaft speed"
        } else {
            var points = [[Double]]()
            for i in 0..<count {
                let a = step*Double(i)
                points += [polar(track+roller+1.5,a-step*0.44),polar(track+roller+1.5,a+step*0.14),
                           polar(track+roller-1,a+step*0.50)]
            }
            plate(&result.recipe, frame, "Ramp ring", width, [circle(2*(track+8))], points:points, finish:"turnedBrass")
            result.metrics = ["lockedSpeedRatio":1, "rampCount":Double(count), "rollerDiameterMM":2*roller]
            result.summary = "8 ramps   ·   1∶1 locked"
        }
        let source = plate(&result.recipe, frame, "Roller", width-1, [circle(2*roller,track)], finish:"polishedSteel")
        let pattern: Object = ["type":"circular","count":count,"center":frame.project(frame.center),"sweepDegrees":360]
        result.recipe.add("body_pattern", ["target":source,"plane":frame.plane,"pattern":pattern])
    }

    func bevel(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions, m = d["moduleMM"]!, n = d["teeth"]!, mate = d["mateTeeth"]!
        let pitch = n*m/2, cone = atan(n/mate), span = 0.28*pitch/sin(cone)
        let width = span*cos(cone), root = pitch-m
        let bore = d["boreMM"]!, angle = (d["spiralDegrees"] ?? 0) * .pi/180
        guard root*0.72 >= bore/2 + 1 else { throw MCPFailure("Reduce the bore or increase the module to leave a 1 mm toe web.") }
        let hole = try result.recipe.length("bore",bore)
        let z = width/2
        let blank = result.recipe.turn(name+" · Blank", [
            Vertex(-z,bore/2,nil,hole+" / 2"), Vertex(z,bore/2,nil,hole+" / 2"),
            Vertex(z,root*0.72), Vertex(-z,root)
        ], origin:.zero, axis:V(0,0,1), finish:"turnedSteel", density:7850)
        // Constant lead angle on a cone gives a logarithmic spiral. Loft a
        // scaled square along it, pattern once and consume the tools in a union.
        var sections = [String]()
        let segments = self == .straight ? 1 : 4
        for i in 0...segments {
            let t = Double(i)/Double(segments), scale = 1 - 0.28*t
            let phase = -log(scale)*tan(angle)/sin(cone)
            let p = polar((pitch-0.32*m)*scale,phase)
            let degrees = (phase*180 / .pi + 405).truncatingRemainder(dividingBy:360)
            let square: Object = ["id":"tooth","shape":"regularPolygon","sides":4,"inscribedDiameter":1.92*m*scale,
                                  "x":p[0],"y":p[1],"angleDegrees":degrees < 1e-6 ? 90 : degrees]
            let key = "tooth\(i)"
            result.recipe.add("create_sketch_geometry", ["name":"Tooth station \(i+1)", "plane":"XY", "offset":width*t-z,
                                                         "profiles":[square],"entities":[]], as:key)
            sections.append("$"+key)
        }
        result.recipe.add("loft", ["sections":sections], as:"seed")
        let pattern: Object = ["type":"circular","count":Int(n),"center":[0,0],"sweepDegrees":360]
        result.recipe.add("body_pattern", ["target":"$seed.bodyID","plane":"XY","pattern":pattern], as:"teeth")
        let tools = ["$seed.bodyID"] + (0..<(Int(n)-1)).map { "$teeth.copyBodyIDs.\($0)" }
        result.recipe.add("boolean", ["operation":"union","target":blank,"tools":tools])
        place(&result.recipe, frame, blank, "Wheel", self == .spiral ? "turnedBrass" : "turnedSteel")
        result.metrics = ["pitchDiameterMM":2*pitch,"coneDegrees":cone*180 / .pi,"faceWidthMM":span,
                          "axialWidthMM":width,"mateSpeedMagnitude":n/mate, "mateSpiralDegrees":-(d["spiralDegrees"] ?? 0)]
        result.summary = "\(number(cone*180 / .pi))° cone   ·   \(number(span)) mm face   ·   Mate speed × \(number(n/mate))"
    }

    func spring(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        let mean = d["meanMM"]!, wire = d["wireMM"]!, turns = d["turns"]!, pitch = d["pitchMM"]!
        guard mean >= 4*wire, pitch >= wire*1.05 else { throw MCPFailure("Use a mean diameter ≥ 4 wire diameters and pitch ≥ 1.05 wire diameters.") }
        let rise = pitch*turns, r = mean/2
        let stock = try result.recipe.length("wire",wire)
        var formulas = ["wireDiameter":stock]
        if self == .compression {
            formulas["meanDiameter"] = try result.recipe.length("mean",mean)
            formulas["pitch"] = try result.recipe.length("pitch",pitch)
        }
        result.recipe.add("helical_coil", ["meanDiameter":mean,"wireDiameter":wire,"pitch":pitch,"turns":turns,
                                           "formulas":formulas], as:"coil")
        place(&result.recipe, PartFrame(center:frame.center-frame.axis*rise/2,axis:frame.axis),
              "$coil.bodyID", "Coil", "polishedSteel")
        if self == .torsion {
            for sign in [-1.0,1.0] {
                // XZ normal is −Y. The lower end runs toward −Y.
                plate(&result.recipe, frame, "Leg", mean, [circle(stock,r,sign*rise/2)],
                      shift:-sign*(mean/2+wire/2), plane:"XZ", finish:"turnedSteel")
            }
            let rate = 206000*pow(wire,4)/(64*mean*turns)
            result.metrics = ["rateNMMPerRadian":rate, "riseMM":rise]
            result.summary = "Estimated rate \(number(rate)) N·mm/rad"
        } else {
            if self == .extensionSpring {
                for sign in [-1.0,1.0] {
                    let z = sign*(rise/2+wire/2+r)
                    plate(&result.recipe, frame, "Eye", wire, [circle(mean,r,z),circle(mean-2*wire,r,z)],
                          plane:"XZ", finish:"turnedSteel")
                }
            }
            let rate = 79300*pow(wire,4)/(8*pow(mean,3)*turns)
            result.metrics = ["rateNPerMM":rate, "riseMM":rise, "freeCoilMM":rise+wire]
            if self == .compression { result.metrics["nominalGapTravelMM"] = (pitch-wire)*turns }
            result.summary = "Estimated rate \(number(rate)) N/mm   ·   Coil length \(number(rise+wire)) mm"
        }
    }

    func transmission(_ result: inout Design, _ frame: PartFrame) {
        let d = result.dimensions
        let pitch = d["pitchMM"]!, n = Int(d["spanPitches"]!), span = Double(n)*pitch
        let r = self == .chain ? pitch/(2*sin(.pi/16)) : 16*pitch/Self.tau
        let run = span/2, count = 16+2*n
        func slot(_ radius: Double) -> Object {
            ["shape":"slot","x":-run,"y":0,"width":radius*2,"centerDistance":span]
        }
        // Counterclockwise arc and straight run. Half a turn later mirror
        // through the origin to get the other end and the return.
        func point(_ index: Double, _ radial: Double = 0) -> [Double] {
            let radius = r+radial*pitch
            if index < 8 {
                let a = (index-4)*Self.tau/16
                return [run+radius*cos(a),radius*sin(a)]
            }
            return [run-(index-8)*pitch,radius]
        }
        func loop(_ half: [[Double]]) -> [[Double]] { half + half.map { [-$0[0],-$0[1]] } }
        if self == .chain {
            for sign in [-1.0,1.0] {
                plate(&result.recipe, frame, "Side plates", 1.5, [slot(r+0.36*pitch),slot(r-0.36*pitch)],
                      shift:sign*4.5, finish:"cobaltMetallic")
            }
            let points = loop((0..<(count/2)).map { point(Double($0)) })
            let seed = plate(&result.recipe, frame, "Roller", 7.4,
                             [circle(0.63*pitch,run,-r),circle(0.32*pitch,run,-r)],finish:"turnedBrass")
            let entities: [Object] = points.enumerated().map { i,p in
                let uv = frame.axis.x == 1 ? [p[1],-p[0]] : frame.axis.y == 1 ? [p[0],-p[1]] : p
                return ["id":"p\(i)","type":"point","position":uv]
            }
            result.recipe.add("create_sketch_geometry", ["name":"Pitch centers","plane":frame.plane,"entities":entities], as:"layout")
            let centers = points.indices.map { "$layout.entityIDs.p\($0)" }
            result.recipe.add("point_pattern", ["target":seed,"sketch":"$layout","centers":centers])
        } else {
            var belt = [[Double]](), wheel = [[Double]]()
            for i in 0..<(count/2) {
                for (phase,radial) in [(0.0,0.04),(0.27,0.04),(0.36,-0.23),(0.64,-0.23),(0.73,0.04)] {
                    belt.append(point(Double(i)+phase,radial))
                }
            }
            plate(&result.recipe, frame, "Belt", 10, [slot(r+pitch*0.41)], points:loop(belt), finish:"rubber")
            for i in 0..<16 {
                for (phase,radial) in [(-0.24,-0.32),(-0.16,-0.025),(0.16,-0.025),(0.24,-0.32)] {
                    wheel.append(polar(r+radial*pitch,(Double(i)+phase)*Self.tau/16))
                }
            }
            for sign in [-1.0,1.0] {
                plate(&result.recipe, frame, sign < 0 ? "Driver" : "Driven", 12, [circle(2*pitch,sign*run)],
                      points:wheel.map { [$0[0]+sign*run,$0[1]] }, finish:sign < 0 ? "turnedBrass" : "turnedSteel")
            }
        }
        result.metrics = ["pitches":Double(count),"pitchLengthMM":Double(count)*pitch,"pitchDiameterMM":2*r,
                          "centerDistanceMM":span,"travelPerTurnMM":16*pitch,"speedRatio":1]
        result.summary = "\(count) pitches   ·   \(number(span)) mm centers   ·   Travel \(number(16*pitch)) mm/turn"
    }

    func coupling(_ result: inout Design, _ frame: PartFrame) throws {
        let d = result.dimensions
        if self == .flexible {
            let bore = d["boreMM"]!, half = d["lengthMM"]!/2
            let hole = try result.recipe.length("bore",bore)
            for sign in [-1.0,1.0] {
                let a = sign*half, b = sign*(half-8)
                turn(&result.recipe, frame, sign < 0 ? "Input" : "Output", [
                    Vertex(a,bore/2,nil,hole+" / 2"),Vertex(b,bore/2,nil,hole+" / 2"),
                    Vertex(b,15),Vertex(a-sign,15),Vertex(a,14)
                ], "turnedSteel")
            }
            let h = half-8
            var section = [Vertex(-h,10),Vertex(h,10)]
            for i in 0...10 { section.append(Vertex(h*(1-Double(i)/5),i.isMultiple(of:2) ? 14 : 11)) }
            turn(&result.recipe, frame, "Sleeve", section, "rubber")
            result.metrics = ["speedRatio":1,"flexLengthMM":2*h]
            result.summary = "\(number(2*h)) mm flexible span   ·   1∶1"
        } else {
            let s = d["sizeMM"]!/2
            for sign in [-1.0,1.0] {
                let fork = [[-1.0,-0.22],[-1,1.3],[1,1.3],[1,-0.22],[0.66,-0.22],[0.66,0.91],[-0.66,0.91],[-0.66,-0.22]]
                plate(&result.recipe, frame, sign < 0 ? "Input fork" : "Output fork", s*0.42, [],
                      points:fork.map { [$0[0]*s,$0[1]*s*sign] }, plane:sign < 0 ? "XZ" : "YZ",
                      finish:sign < 0 ? "cobaltMetallic" : "turnedSteel")
            }
            let cross = [[-0.2,-0.66],[0.2,-0.66],[0.2,-0.2],[0.66,-0.2],[0.66,0.2],[0.2,0.2],
                         [0.2,0.66],[-0.2,0.66],[-0.2,0.2],[-0.66,0.2],[-0.66,-0.2],[-0.2,-0.2]]
            plate(&result.recipe, frame, "Cross", s*0.4, [circle(s*0.2)], points:cross.map { [$0[0]*s,$0[1]*s] }, finish:"turnedBrass")
            let bend = d["bendDegrees"]! * .pi/180
            for i in 0...36 {
                let a = Double(i)*Self.tau/36
                result.trace.append(["inputDegrees":Double(i*10), "speedRatio":cos(bend)/(1-pow(sin(bend)*sin(a),2))])
            }
            result.metrics = ["minSpeedRatio":cos(bend),"maxSpeedRatio":1/cos(bend)]
            result.summary = "Speed ratio \(number(cos(bend)))–\(number(1/cos(bend)))"
        }
    }
}
