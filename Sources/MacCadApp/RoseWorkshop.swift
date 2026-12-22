import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-80/83. Inverse design from a faceplate, a repeating flower and a cutter envelope.
/// Distances in mm. Torque is a quasi-static screen, before friction and spindle losses.
enum RoseWorkshop {
    typealias Pattern = RoseEngine.Pattern
    typealias P = SIMD2<Double>
    struct Request: Equatable, Sendable {
        var petals = 12, lanes = 3, gearing = 0
        var diameterMM = 38.0, amplitudeMM = 3.3, widthMM = 0.35, depthMM = 0.25
        var loadN = 6.0, torqueLimitNm = 2.0, pressureLimit = 55.0, stockLimitMM = 110.0
        var objective = Goal.balanced
    }
    enum Goal: String, CaseIterable, Codable, Sendable { case balanced, compact, torque, accuracy }
    struct Option: Encodable, Sendable {
        let style: String
        let pattern: Pattern
        let camLobes: Int
        let pressureDegrees, torqueNm, tipErrorMM, webMM, stockMM, score: Double
        let warnings: [String]
        var feasible: Bool { warnings.isEmpty }
    }
    static func options(_ r:Request) throws -> [Option] {
        guard (3...24).contains(r.petals), (1...5).contains(r.lanes), (0...3).contains(r.gearing),
              r.gearing == 0 || (r.petals % r.gearing == 0 && r.petals/r.gearing >= 3),
              (20...90).contains(r.diameterMM), (0.1...6).contains(r.amplitudeMM),
              (0.08...1.5).contains(r.widthMM), (0.02...1.5).contains(r.depthMM),
              (0.1...100).contains(r.loadN), (0.001...100).contains(r.torqueLimitNm),
              (1...89).contains(r.pressureLimit), (20...200).contains(r.stockLimitMM)
        else { throw MCPFailure("Choose 3–24 petals, 1–5 tracks, a 20–90 mm disk and a whole cam ratio leaving at least three lobes. Check the cutter and load limits.") }
        let gears = (1...3).filter { (r.gearing == 0 || r.gearing == $0) && r.petals % $0 == 0 && r.petals/$0 >= 3 }
        let names = ["Florentine","Lotus","Crown","Iris","Dahlia","Sunburst"]
        var choices=[Option]()
        for i in names.indices {
            let pitch = max(r.widthMM + 0.28, r.diameterMM * [0.027,0.033,0.045,0.03,0.04,0.024][i])
            let mean = r.diameterMM * [0.30,0.27,0.305,0.33,0.255,0.29][i] - pitch * Double(r.lanes-1) / 2
            let p = Pattern(petals:r.petals, gearing:gears[i % gears.count], lanes:r.lanes,
                            diameter:r.diameterMM, amplitude:r.amplitudeMM, width:r.widthMM,
                            depth:r.depthMM, spacing:pitch, meanRadius:mean,
                            camRadius:[42,34,28,50,38,46][i], harmonic:[0,-0.14,0.16,-0.08,0.21,-0.21][i])
            choices.append(assess(p,r,names[i]))
        }
        return choices.sorted { lhs,rhs in
            if lhs.feasible != rhs.feasible { return lhs.feasible }
            if lhs.score == rhs.score { return lhs.style < rhs.style }
            return lhs.score < rhs.score
        }
    }

    private static func assess(_ p:Pattern,_ r:Request,_ name:String) -> Option {
        let rim=p.rim
        var slope=0.0, arm=0.0, error=0.0, web=Double.infinity
        for i in rim.indices {
            let a=rim[i], b=rim[(i+1)%rim.count], e=b-a
            let tangent = max(abs(simd_dot(a,e)),abs(simd_dot(b,e))) / abs(a.x*b.y-b.x*a.y)
            slope=max(slope,tangent)
            arm=max(arm,tangent*max(simd_length(a),simd_length(b)))
        }
        let path = p.path(0)
        for i in path.indices {
            let midpoint = (Double(i)+0.5)*360/Double(path.count)
            let desired = p.home(0) - p.travel(midpoint)
            let actual = WritingBank.radius(path,axis:0,degrees:midpoint)
            error = max(error,abs(desired-actual))
        }
        let inner=p.home(0)-2*p.amplitude-p.width/2-1.8
        let outer=p.diameter/2-p.home(p.lanes-1)-p.width/2
        web=min(inner,outer)
        if p.lanes > 1 {
            // Screen the tightest normal separation, not just the radial pitch.
            let edge=p.path(0,side:1), next=p.path(1,side:-1)
            for (i,a) in edge.enumerated() {
                let b=edge[(i+1)%edge.count], v=b-a
                for q in next {
                    let t = min(1,max(0,simd_dot(q-a,v)/simd_length_squared(v)))
                    web=min(web,simd_distance(q,a+t*v))
                }
            }
        }
        let pressure=atan(slope)*180/Double.pi
        let torque=r.loadN*(arm*Double(p.gearing)+p.home(p.lanes-1))/1000
        let stock=2*p.radius(at:0)
        var issues=[String]()
        if (try? p.validate()) == nil || web < 0.10 { issues.append("Too little web. Reduce stroke or tracks, or enlarge the blank.") }
        if pressure > r.pressureLimit { issues.append("Pressure angle exceeds limit. Increase gearing or reduce stroke.") }
        if stock > r.stockLimitMM { issues.append("Rosette exceeds stock diameter.") }
        if torque > r.torqueLimitNm { issues.append("Torque exceeds limit. Reduce the applied force or stroke.") }
        if error > p.width/2 { issues.append("Faceting exceeds half the cutter width. Increase width or gearing accuracy.") }
        let score:Double
        switch r.objective {
        case .accuracy: score=error
        case .compact: score=stock
        case .torque: score=torque
        case .balanced: score=pressure/50+stock/120+torque/r.torqueLimitNm+error/p.width
        }
        return Option(style:name,pattern:p,camLobes:p.petals/p.gearing,pressureDegrees:pressure,torqueNm:torque,
                      tipErrorMM:error,webMM:web,stockMM:stock,score:score,warnings:issues)
    }
}

extension RoseWorkshop {
    private struct Stock {
        let name: String
        let edges: [Curve]
        let offset, depth: Double
        let finish: BodyAppearancePreset
        var plane: DatumPlane = .xz
    }
    private static func stock(_ p:Pattern, dialOnly:Bool) -> [Stock] {
        let center = P(0,100)
        func disk(_ r:Double, _ c:P = [0,100]) -> Curve { .circle(center:c,radius:r) }
        func loop(_ v:[P], _ origin:P = .zero) -> [Curve] {
            v.indices.map { .line(v[$0]+origin, v[($0+1)%v.count]+origin) }
        }
        func bar(_ x:Double,_ y:Double,_ a:Double,_ b:Double) -> [Curve] {
            loop([[x,y],[a,y],[a,b],[x,b]])
        }
        let tracks=(0..<p.lanes).flatMap { lane in
            loop(p.path(lane,side:-1),center)+loop(p.path(lane,side:1),center)
        }
        var s=[Stock(name:"Dial blank",edges:[disk(p.diameter/2),disk(1.5)],offset:53,depth:3,finish:.polishedGold)]
        if !dialOnly {
            let shoe=p.radius(at:0)
            var teeth=[P(1,-63),P(46,-63),P(46,-59)]
            for i in (0..<p.lanes).reversed() {
                let b=p.home(i), w=p.width/2
                teeth += [P(b+w,-59),P(b+w,-56+p.depth),P(b-w,-56+p.depth),P(b-w,-59)]
            }
            teeth.append(P(1,-59))
            s += [
                Stock(name:"Master rosette",edges:loop(p.rim,center)+[disk(6)],offset:-6,depth:6,finish:.turnedBrass),
                Stock(name:"Crank arbor",edges:[disk(4,[-90,72])],offset:-40,depth:94,finish:.turnedSteel),
                Stock(name:"Headstock saddle",edges:bar(-24,34,24,43),offset:-13,depth:50,finish:.anodizedBlack),
                Stock(name:"Work spindle",edges:[disk(5.95)],offset:-42,depth:95,finish:.turnedSteel),
                Stock(name:"Diamond comb",edges:loop(teeth),offset:99.91,depth:0.18,finish:.polishedSteel,plane:.xy),
                Stock(name:"Reading finger",edges:loop([[shoe,100],[shoe+6,98],[72,98],[72,102],[shoe+6,102]]),
                      offset:-5,depth:4,finish:.polishedSteel)
            ]
        }
        s.append(Stock(name:"Engine turning",edges:tracks,offset:56,depth:p.depth,finish:.default))
        return s
    }

    struct Result: Encodable {
        let dialID: CADID
        let camID: CADID?
        let removedMM3, finishedMM3: Double
    }
    @MainActor static func install(_ choice:Option, doc:SceneDocument, revision:UInt64, preview:Bool, dialOnly:Bool) async throws -> Result {
        guard choice.feasible else { throw MCPFailure(choice.warnings.joined(separator:" ")) }
        let p=choice.pattern
        try p.validate()
        var package=doc.part.package
        let fresh=package.manifest.features.isEmpty
        let existing=package.manifest.compoundMotion?.roseEngine
        guard doc.canStartFeature, package.manifest.revision==revision,
              fresh ? package.manifest.compoundMotion==nil : existing != nil && !dialOnly
        else { throw MCPFailure("Use a blank part or reopen a rose engine to replace its cartridge.") }
        let parts=stock(p,dialOnly:dialOnly)
        func add(_ i:Int, cut: BodyVersion? = nil) throws {
            let item=parts[i], slot=i*2
            var old=[SketchEntity]()
            if !fresh {
                let features=package.manifest.features
                guard features.indices.contains(slot+1), features[slot].enabled, features[slot+1].enabled,
                      features[slot+1].name==item.name, features[slot+1].inputs.first == .profile(features[slot].id),
                      case .extrude = features[slot+1].parameters,
                      case .sketch(let sketch)=features[slot].parameters, sketch.constraints.isEmpty,
                      features[slot].expressions.isEmpty,features[slot+1].expressions.isEmpty
                else { throw MCPFailure("Restore the original cartridge profiles and drive before regenerating.") }
                old=sketch.entities
            }
            let edges=item.edges.enumerated().map { k,edge in
                SketchEntity(edge,id:old.count==item.edges.count ? old[k].id:CADID())
            }
            let sketch=SketchParameters(frame:SketchFrame(item.plane),draft:.init(entities:edges),planeOffset:item.offset)
            let form=ExtrudeParameters(distance:item.depth,direction:cut==nil ? .normal:.reverse,mode:cut==nil ? .newBody:.cut)
            if fresh {
                let f=Feature(.sketch(sketch),inputs:[.datum(item.plane)],name:item.name+" profile")
                var inputs:[FeatureInput]=[.profile(f.id)]
                if let cut { inputs.append(.target(cut)) }
                package.manifest.features += [f,Feature(.extrude(form),inputs:inputs,name:item.name)]
            } else {
                package.manifest.features[slot].parameters = .sketch(sketch)
                package.manifest.features[slot+1].parameters = .extrude(form)
            }
        }
        let count=parts.count-1
        for i in 0..<count { try add(i) }
        if fresh { package=try await PartEvaluator(geometry:doc.geometry).evaluate(package).package }
        let ids=try (0..<count).map { i -> CADID in
            guard let id=package.manifest.features[i*2+1].outputs.first?.bodyId else { throw MCPFailure("Could not form "+parts[i].name) }
            if fresh,let slot=package.manifest.bodies.firstIndex(where:{$0.id==id}) {
                package.manifest.bodies[slot]=BodyRecord(id:id,name:parts[i].name,appearance:parts[i].finish)
            }
            return id
        }
        let blank=BodyVersion(ids[0],package.manifest.features[1].id)
        try add(count,cut:blank)
        if !dialOnly {
            var rig=package.manifest.compoundMotion ?? CompoundMotion(joints:[
                .init(name:"Crank",axis:[0,1,0],pivot:[-90,0,72],ratios:[1,0,0],linear:false,bodies:[ids[2]]),
                .init(name:"Headstock",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[ids[3]]),
                .init(name:"Spindle",parent:1,axis:[0,1,0],pivot:[0,0,100],ratios:[1,0,0],linear:false,bodies:[ids[0],ids[4]]),
                .init(name:"Rosette",parent:1,axis:[0,1,0],pivot:[0,0,100],ratios:[1,0,0],linear:false,bodies:[ids[1]])
            ])
            guard rig.joints.count>=4, existing == nil || (existing?.dial==ids[0] && existing?.cam==ids[1]) else {
                throw MCPFailure("The cartridge no longer matches the saved drive.")
            }
            rig.joints[3].ratios.x=Double(p.gearing)
            rig.roseEngine=RoseEngine(pattern:p,dial:ids[0],cam:ids[1])
            package.manifest.compoundMotion=rig
        }
        let expected=p.removedVolume(through:360)
        let finalFeature=package.manifest.features[2*count+1].id
        let result=try await doc.evaluateMCPModel(at:revision,preview:preview) { history in
            let candidate=try await history.prepare(package)
            let part=candidate.result
            guard let before=part.versions[blank]?.scene.properties.volume,
                  let after=part.versions[BodyVersion(ids[0],finalFeature)]?.scene.properties.volume,
                  abs(before-after-expected)<max(0.0001,expected*0.00001),
                  package.manifest.features.prefix(2*parts.count).allSatisfy({part.states[$0.id] == .valid})
            else { throw MCPFailure("The solid cut does not match the swept profile. Check track clearance and stock.") }
            return candidate
        }
        guard let finished=result.versions[BodyVersion(ids[0],finalFeature)]?.scene.properties.volume,
              let initial=result.versions[blank]?.scene.properties.volume else { throw MCPFailure("Missing dial measurements.") }
        if fresh && !preview { doc.fit() }
        return Result(dialID:ids[0],camID:dialOnly ? nil:ids[1],removedMM3:initial-finished,finishedMM3:finished)
    }
}
