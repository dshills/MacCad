import SwiftUI
import MacCadCore
import MacCadPersistence
import MacCadSketch
import UniformTypeIdentifiers
import simd

/// MOD-74/77. Compile a pen route into replaceable physical profiles.
enum WritingMachine {
    typealias P = PenArtwork.P
    typealias V = SIMD3<Double>
    typealias Lines = PenArtwork.Lines
    struct Request: Equatable, Sendable {
        var lines = PenArtwork.butterfly()
        var width = 48.0
        var samples = 360
        var force = 1.0
        var torqueLimit = 2.0
        var pressureLimit = 75.0
        var bed = 220.0
        var compactM3 = false
    }
    struct Choice: Encodable, Sendable {
        let radiusMM, gain, diameterMM, peakTorqueNm, pressureDegrees, chordErrorMM: Double
        let warnings:[String]
        let requiredBedMM:Double
        let compactM3:Bool
    }
    struct Design: Sendable {
        let choice:Choice
        let rims:[[P]]
        let route:[V]
    }

    /// Reserve a full rise and return at every stroke break and enough
    /// samples to cross the sheet while raised. Finish above the origin.
    static func route(_ request:Request) throws -> [V] {
        let paths = request.lines
        let vertices = paths.flatMap { $0 }
        guard (1...36).contains(paths.count), paths.allSatisfy({$0.count>=2}),
              vertices.count <= 8192, vertices.allSatisfy({simd_length($0) <= 2e6}),
              (96...720).contains(request.samples), (5...84).contains(request.width),
              (0.01...50).contains(request.force), (0.001...100).contains(request.torqueLimit),
              (1...89).contains(request.pressureLimit), (20...2000).contains(request.bed) else {
            throw MCPFailure("Choose 1–36 strokes with at least two points each, up to 8,192 points and 96–720 samples. Check the design limits.")
        }
        let low = vertices.reduce(vertices[0],simd_min), high = vertices.reduce(vertices[0],simd_max)
        let center = (high+low)*0.5, size = high-low
        let span = max(size.x,size.y)
        guard span>1e-6 else { throw MCPFailure("Draw a stroke with some length.") }
        let scale = min(request.width/span,54/max(size.y,1e-6))
        var strokes = [[V]](), here = V.zero
        for line in paths {
            let ink = line.map { V(($0-center)*scale,-2) }
            let start = ink[0]+V(0,0,2), end = ink.last!+V(0,0,2)
            if simd_distance(here,start)>1e-8 { strokes.append([here,start]) }
            strokes += [[start,ink[0]],ink,[ink.last!,end]]
            here=end
        }
        if simd_length(here)>1e-8 { strokes.append([here,.zero]) }
        var lengths = [Double]()
        for stroke in strokes {
            let length = zip(stroke,stroke.dropFirst()).reduce(0.0) { $0+simd_distance($1.0,$1.1) }
            guard length>1e-9 else { throw MCPFailure("Remove any zero-length strokes.") }
            lengths.append(length)
        }
        var counts = strokes.map { $0[0].z != $0.last!.z ? 4 : 2 }
        var remaining = request.samples-counts.reduce(0,+)
        guard remaining>=0 else { throw MCPFailure("Increase samples or use fewer separate strokes.") }
        let sum = lengths.reduce(0,+)
        for i in counts.indices { counts[i] += Int(Double(remaining)*lengths[i]/sum) }
        remaining = request.samples-counts.reduce(0,+)
        for i in lengths.indices.sorted(by:{lengths[$0] > lengths[$1]}).prefix(remaining) { counts[i] += 1 }
        var points=[V]()
        for (i,line) in strokes.enumerated() {
            var j=1, before=0.0
            for k in 0..<counts[i] {
                let wanted = lengths[i]*Double(k)/Double(counts[i])
                while j < line.count-1 && before+simd_distance(line[j-1],line[j])<=wanted {
                    before += simd_distance(line[j-1],line[j]); j += 1
                }
                let a=line[j-1], b=line[j]
                let t = (wanted-before)/max(simd_distance(a,b),1e-12)
                points.append(a+(b-a)*t)
            }
        }
        return points
    }

    static func solve(_ r:Request) throws -> [Design] {
        let path = try route(r)
        let n = path.count
        var designs = [Design]()
        // Three radius / lever trade-offs on the same arbor and guide pitch.
        for (radius,gain) in [(28.0,4.0),(36.0,7.0),(44.0,11.0)] {
            var rims = [[P]](), peak=0.0, pressure=0.0, error=0.0
            var torque = [Double](repeating:0,count:n)
            for axis in 0..<3 {
                let ratio = axis<2 ? gain : 1
                let rim = path.enumerated().map { i,p in
                    WritingBank.radial(axis,360*Double(i)/Double(n))*(radius+p[axis]/ratio)
                }
                for i in 0..<n {
                    let a=rim[i], b=rim[(i+1)%n], edge=b-a
                    peak=max(peak,simd_length(a))
                    let cross=abs(a.x*edge.y-a.y*edge.x)
                    let slope=max(abs(simd_dot(a,edge)),abs(simd_dot(b,edge)))/cross
                    pressure=max(pressure,atan(slope)*180 / .pi)
                    torque[i] += slope*max(simd_length(a),simd_length(b))*r.force*ratio/1000
                    let mid = WritingBank.radius(rim,axis:axis,degrees:360*(Double(i)+0.5)/Double(n))
                    let mean = (simd_length(a)+simd_length(b))*0.5
                    error=max(error,abs(mid-mean)*ratio)
                }
                rims.append(rim)
            }
            var issues = [String]()
            if pressure > r.pressureLimit { issues.append("Pressure angle exceeds limit. Reduce size, simplify strokes or increase the cam radius.") }
            if torque.max()! > r.torqueLimit { issues.append("Ideal torque exceeds limit. Reduce output load or shorten the drawing.") }
            if 2*peak+6 > r.bed { issues.append("Cam needs more bed width including 3 mm margins.") }
            if r.compactM3 && r.bed < 220 {
                issues.append("The compact base is 176 × 214 mm. Allow 220 mm with margins.")
            }
            let choice = Choice(radiusMM:radius,gain:gain,diameterMM:2*peak,peakTorqueNm:torque.max()!,
                                pressureDegrees:pressure,chordErrorMM:error,warnings:issues,
                                requiredBedMM:max(2*peak+6,r.compactM3 ? 220 : 0),compactM3:r.compactM3)
            designs.append(Design(choice:choice,rims:rims,route:path))
        }
        return designs.sorted { a,b in
            let x=a.choice, y=b.choice
            if x.warnings.count != y.warnings.count { return x.warnings.count < y.warnings.count }
            return x.pressureDegrees < y.pressureDegrees
        }
    }

    static func ink(_ bank:WritingBank, through degrees:Double = 360) -> Lines {
        guard let count=bank.rims.first?.count, count>0 else { return [] }
        var lines=Lines(), line=[P]()
        for i in 0...(2*count) {
            let angle=Double(i)*180/Double(count)
            let p=bank.position(min(angle,abs(degrees)) * (degrees < 0 ? -1 : 1))
            if p.z <= WritingBank.paperZ+0.0001 { line.append(P(p.x,p.y)) }
            else if !line.isEmpty { if line.count>1 { lines.append(line) }; line=[] }
            if angle >= abs(degrees) { break }
        }
        if line.count>1 { lines.append(line) }
        return lines
    }
    static func svg(_ lines:Lines) -> String {
        let paths=lines.map { line in
            let commands = line.enumerated().map { i,p in
                (i==0 ? "M":"L")+String(p.x+50)+" "+String(-p.y-70)
            }.joined(separator:" ")
            return "<path d=\""+commands+"\"/>"
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100mm\" height=\"64mm\" viewBox=\"0 0 100 64\" fill=\"none\" stroke=\"#153062\" stroke-linecap=\"round\" stroke-linejoin=\"round\" stroke-width=\"0.55\">\n"+paths.joined(separator:"\n")+"\n</svg>\n"
    }
}

extension WritingMachine {
    private struct Stock {
        var name:String, edges:[Curve], bottom:Double, height:Double, material:BodyAppearancePreset
        var joint:Int?
        init(_ name:String,_ edges:[Curve],_ z:Double,_ depth:Double,_ material:BodyAppearancePreset,_ joint:Int?=nil) {
            self.name=name; self.edges=edges; bottom=z; height=depth; self.material=material; self.joint=joint
        }
    }
    private static func components(_ d:Design) -> [Stock] {
        func loop(_ v:[P]) -> [Curve] { v.indices.map { .line(v[$0],v[($0+1)%v.count]) } }
        func disc(_ r:Double, _ x:Double=0,_ y:Double=0) -> [Curve] { [.circle(center:P(x,y),radius:r)] }
        func box(_ a:Double,_ b:Double,_ c:Double,_ d:Double) -> [Curve] { loop([[a,b],[c,b],[c,d],[a,d]]) }
        let names=["Longitude","Latitude","Pen lift"]
        let materials:[BodyAppearancePreset]=[.turnedBrass,.cobaltMetallic,.satinBronze]
        var parts=[Stock]()
        for i in 0..<3 {
            let z=22+15*Double(i)
            parts.append(Stock(names[i]+" cam",loop(d.rims[i])+disc(3.05),z,5,materials[i],0))
            let a=WritingBank.radial(i,0), b=P(-a.y,a.x)
            let p=a*d.choice.radiusMM, q=a*72
            parts.append(Stock(names[i]+" feeler",loop([p,p+a*7-b*2,q-b*2,q+b*2,p+a*7+b*2]),z+1,3,.polishedSteel,i+1))
        }
        var base=box(-88,-148,88,d.choice.compactM3 ? 66:80)
        if d.choice.compactM3 {
            for x in [-79.0,79] {
                for y in [-139.0,57] { base += disc(1.7,x,y) }
            }
        }
        parts += [
            Stock("Drive arbor",disc(3),15,57,.turnedSteel,0),
            Stock("Crank",box(-6,-4,34,4)+disc(3.05),67,4,.turnedBrass,0),
            Stock("Handle",disc(3,30),71,13,.walnut,0),
            Stock("Cross carriage",box(9,-139,17,-65),52,4,.satinBronze,4),
            Stock("Nib carrier",box(-7,-108,16,-96)+disc(2.6,0,-102),44,6,.turnedBrass,5),
            Stock("Pen",disc(2.4,0,-102),25,32,.anodizedBlack,6),
            Stock("Writing point",disc(0.35,0,-102),18,7,.polishedGold,6),
            Stock("Paper",box(-53,-135,53,-69),15,1,.ceramicIvory),
            Stock("Writing desk",base,4,11,.walnut)
        ]
        return parts
    }

    @MainActor static func install(_ d:Design,in doc:SceneDocument,revision:UInt64,preview:Bool) async throws {
        guard d.choice.warnings.isEmpty else { throw MCPFailure(d.choice.warnings.joined(separator:" ")) }
        guard doc.canStartFeature, doc.part.package.manifest.revision==revision else { throw MCPFailure("Finish editing and refresh the document.") }
        var package=doc.part.package
        let new=package.manifest.features.isEmpty, previous=package.manifest.compoundMotion
        guard new ? previous == nil : previous?.writingBank != nil else { throw MCPFailure("Choose a blank document or an existing writing machine.") }
        guard new || !d.choice.compactM3 else { throw MCPFailure("The compact M3 base needs a new machine.") }
        let parts=components(d)
        for (i,p) in parts.enumerated() where new || i<6 {
            let index=2*i
            var entities=p.edges.map { SketchEntity($0) }
            if !new {
                guard package.manifest.features.indices.contains(index+1),
                      case .sketch(let old)=package.manifest.features[index].parameters,
                      package.manifest.features[index+1].name==p.name,
                      case .extrude = package.manifest.features[index+1].parameters else {
                    throw MCPFailure("Restore the cam cartridge and its feelers before replacing the drawing.")
                }
                if entities.count==old.entities.count {
                    for j in entities.indices { entities[j]=SketchEntity(p.edges[j],id:old.entities[j].id) }
                }
            }
            let sketch=SketchParameters(frame:SketchFrame(.xy),draft:.init(entities:entities),planeOffset:p.bottom)
            if new {
                let f=Feature(.sketch(sketch),inputs:[.datum(.xy)],name:p.name+" profile")
                let e=ExtrudeParameters(distance:p.height,mode:.newBody)
                package.manifest.features += [f,Feature(.extrude(e),inputs:[.profile(f.id)],name:p.name)]
            } else {
                package.manifest.features[index].parameters = .sketch(sketch)
            }
        }
        var rig:CompoundMotion
        if new {
            package=try await PartEvaluator(geometry:doc.geometry).evaluate(package).package
            var joints=[CompoundMotion.Joint(name:"Crank",axis:[0,0,1],pivot:.zero,ratios:[-1,0,0],linear:false,bodies:[])]
            let axes:[V]=[[1,0,0],[0,1,0],[-1,0,0],[1,0,0],[0,1,0],[0,0,1]]
            for (i,title) in ["East shoe","North shoe","Lift shoe","Pen X","Pen Y","Nib"].enumerated() {
                joints.append(.init(name:title,parent:i>3 ? i:nil,axis:axes[i],pivot:.zero,ratios:.zero,linear:true,bodies:[]))
            }
            for (i,p) in parts.enumerated() {
                guard let id=package.manifest.features[2*i+1].outputs.first?.bodyId,
                      let j=package.manifest.bodies.firstIndex(where:{$0.id==id}) else { throw MCPFailure("Could not form "+p.name) }
                package.manifest.bodies[j]=BodyRecord(id:id,name:p.name,appearance:p.material)
                if let index=p.joint { joints[index].bodies.append(id) }
            }
            rig=CompoundMotion(joints:joints)
        } else if let previous { rig=previous }
        else { throw MCPFailure("Missing drive.") }
        let cams=rig.writingBank?.cams ?? Array(rig.joints[0].bodies.prefix(3))
        guard let nib=rig.writingBank?.nib ?? rig.joints[6].bodies.last else { throw MCPFailure("Missing writing point.") }
        rig.writingBank=WritingBank(cams:cams,nib:nib,gain:d.choice.gain)
        package.manifest.compoundMotion=rig
        _ = try await doc.evaluateMCPModel(at:revision,preview:preview) { history in
            let candidate=try await history.prepare(package)
            guard let bank=candidate.result.package.manifest.compoundMotion?.writingBank,bank.rims.count==3,
                  candidate.result.active[nib] != nil, cams.allSatisfy({candidate.result.active[$0] != nil}),
                  package.manifest.features.prefix(12).allSatisfy({candidate.result.states[$0.id] == .valid})
            else { throw MCPFailure("The cam set could not be rebuilt. Reduce samples or simplify the drawing.") }
            return candidate
        }
        if new && !preview { doc.fit() }
    }
}

extension MacCadMCP {
    static let writingMachineTool = tool("writing_machine","""
        Compare three cam cartridges driven by one crank. Give exactly one of strokes (Cartesian XY paths),
        text (single-stroke letters, numbers), svg (path data or inline SVG with M,L,H,V,C,Q,Z), or omit for butterfly.
        widthMM limits longest span, height capped at 54. Samples per turn. Ideal tangential load screening uses
        forceN per output, with no friction or inertia. bedMM screens each cam including 3 mm margins.
        compactM3 on blank parts fits a 176 by 214 mm desk with four 3.4 mm through holes and includes it in the bed check.
        analyze compares candidates, preview dry-runs the selected one-based rank, build needs a blank part,
        update replaces writing cams in place. trace reads the actual rebuilt sketch edges through degrees,
        returning the ink or writing it to an absolute SVG path. Use compound_motion to play the shaft.
        """,["revision":integer,"action":choice(["analyze","preview","build","update","trace"]),
             "text":string,"svg":string,"strokes":array(array(xy,min:2,max:8192),min:1,max:36),
             "widthMM":range(5...84),"samples":intRange(96...720),"rank":intRange(1...3),
             "forceN":range(0.01...50),"torqueLimitNm":range(0.001...100),"pressureLimit":range(1...89),
             "bedMM":range(20...2000),"compactM3":boolean,"degrees":range(0...360),"path":string,"overwrite":boolean],
             requiring:["action","revision"])

    func writingMachine(_ args:Arguments,in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let m=doc.part.package.manifest
        let action:String=try args.required("action")
        if action=="trace" {
            guard let rig=m.compoundMotion, let bank=rig.writingBank,bank.rims.count==3,
                  !args.hasAny(["text","svg","strokes","widthMM","samples","rank","forceN","torqueLimitNm","pressureLimit","bedMM","compactM3"])
            else { throw MCPFailure("Trace a saved writing machine with no target inputs.") }
            let angle:Double=try args.optional("degrees") ?? 360
            guard (0...360).contains(angle), let pen=rig.pose([angle,0,0])[bank.nib] else { throw MCPFailure("Choose a crank angle from 0 to 360.") }
            let lines=WritingMachine.ink(bank,through:angle)
            let tip=WritingBank.restTip+pen.translation
            var out:Object=["revision":m.revision,"point":try json(tip),"penDown":tip.z<=WritingBank.paperZ+0.0001,
                            "ink":try json(lines),"nibID":try json(bank.nib),"camIDs":try json(bank.cams),"gain":bank.gain]
            if args.has("path") {
                let url=try args.path(extensions:["svg"]), bytes=Data(WritingMachine.svg(lines).utf8)
                try await STEPDestination.write(to:url,replacingExisting:args.overwrite()) { try bytes.write(to:$0) }
                out["path"]=url.path
            } else if args.has("overwrite") { throw MCPFailure("Specify an SVG output path.") }
            return out
        }
        guard !args.hasAny(["path","overwrite","degrees"]),
              ["strokes","text","svg"].filter({args.has($0)}).count<=1 else { throw MCPFailure("Provide one drawing input. Only trace accepts output controls.") }
        var r=WritingMachine.Request()
        if let word:String=try args.optional("text") { r.lines=try PenArtwork.lettering(word) }
        if let svg:String=try args.optional("svg") { r.lines=try PenArtwork.svg(svg) }
        if let lines:PenArtwork.Lines=try args.optional("strokes") { r.lines=lines }
        r.width=try args.optional("widthMM") ?? r.width
        r.samples=try args.optional("samples") ?? r.samples
        r.force=try args.optional("forceN") ?? r.force
        r.torqueLimit=try args.optional("torqueLimitNm") ?? r.torqueLimit
        r.pressureLimit=try args.optional("pressureLimit") ?? r.pressureLimit
        r.bed=try args.optional("bedMM") ?? r.bed
        r.compactM3=try args.optional("compactM3") ?? false
        guard !r.compactM3 || m.features.isEmpty else { throw MCPFailure("Choose compactM3 in a blank document.") }
        let input=r
        let candidates=try await Self.runDetached { try WritingMachine.solve(input) }
        try requireRevision(args,in:doc)
        let rank:Int=try args.optional("rank") ?? 1
        guard (1...candidates.count).contains(rank) else { throw MCPFailure("Select rank 1, 2 or 3.") }
        if action != "analyze" {
            guard action=="preview" || action=="build" && m.features.isEmpty || action=="update" && m.compoundMotion?.writingBank != nil
            else { throw MCPFailure("Build in a blank part or update a saved writing machine.") }
            try await WritingMachine.install(candidates[rank-1],in:doc,revision:m.revision,preview:action=="preview")
        }
        return ["revision":doc.part.package.manifest.revision,"candidates":try json(candidates.map(\.choice)),
                "rank":rank,"feasible":candidates[rank-1].choice.warnings.isEmpty,"built":action=="build" || action=="update"]
    }
}
