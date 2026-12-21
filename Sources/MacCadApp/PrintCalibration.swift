import Foundation
import MacCadCore
import MacCadSketch
import MacCadPersistence

enum PrintCalibration {
    /// Gauge coordinates are fixed so trial fits and free-spinning pairs stay together.
    static func plan(_ p:PrinterProfile, geometry:GeometryService) async throws -> PrintStudio {
        var bodies = [PrintStudio.Body]()
        func add(_ name:String,_ solid:Solid,_ accent:Bool = false) async throws {
            let color:SIMD3<Float> = accent ? [0.99,0.36,0.055] : [0.02,0.42,0.49]
            bodies.append(.init(id:CADID(),name:name,solid:solid,properties:try await geometry.properties(of:solid),displayRGB:color))
        }
        func polygon(_ points:[Point2]) -> [SketchEntity] {
            points.indices.map { SketchEntity(.line(points[$0],points[($0+1)%points.count])) }
        }
        func profile(_ name:String,_ curves:[SketchEntity],x:Double,y:Double,h:Double,
                     standing:Bool = false,accent:Bool = false) async throws {
            let frame = SketchFrame(origin:[x,y,0],xDirection:[1,0,0],yDirection:standing ? [0,0,1] : [0,1,0])
            let stock = try await geometry.extrude(SketchDraft(entities:curves),frame:frame,distance:h)
            guard stock.count == 1,let solid = stock.first?.solid else { throw SketchError.invalid("Could not form the \(name) gauge.") }
            try await add(name,solid,accent)
        }
        func circle(_ r:Double) -> SketchEntity { SketchEntity(.circle(center:.zero,radius:r)) }
        try await profile("Slide key · 6 mm",polygon([[0,0],[6,0],[6,6],[0,6]]),x:121,y:4,h:18,accent:true)
        try await profile("Shaft · Ø6", [circle(3)],x:139,y:8,h:18,accent:true)
        for k in 0..<5 {
            let g = Double(k+1)/10, x = Double(k)*23+10
            let label = String(format:"%.1f mm",g)
            let slot = 3+g
            try await profile("Slide ±"+label,polygon([[-9,-8],[9,-8],[9,8],[slot,8],[slot,-3],[-slot,-3],[-slot,8],[-9,8]]),x:x,y:8,h:6)
            try await profile("Bore +"+label+" diameter",[circle(8),circle(3+g/2)],x:x,y:29,h:6)
            try await profile("Rotor · "+label,[circle(9),circle(5+g)],x:x,y:51,h:6)
            try await profile("Rotor core · "+label,[circle(5)],x:x,y:51,h:10,accent:true)
            // A pair of compliant jaws and a separate snap key, tested in the bed plane.
            let r = 3.75+g
            let jaws:[Point2] = [[-8,0],[8,0],[8,21],[r,21],[r-0.7,19],[r,18],[r+1,18],[r+1,4],
                                 [-r-1,4],[-r-1,18],[-r,18],[0.7-r,19],[-r,21],[-8,21]]
            try await profile("Snap · "+label,polygon(jaws),x:x,y:65,h:5)
        }
        try await profile("Snap key",polygon([[-2.8,0],[2.8,0],[3.75,3],[3.75,5],[2.8,5],[2.8,19],[6,19],[6,24],[-6,24],[-6,19],[-2.8,19],[-2.8,5],[-3.75,5],[-3.75,3]]),x:131,y:62,h:5,accent:true)
        var start = 0.0
        for length in [5.0,10,15,20,25] {
            let w = length+6
            try await profile("Bridge · \(Int(length)) mm",polygon([[0,0],[3,0],[3,10],[w-3,10],[w-3,0],[w,0],[w,12],[0,12]]),x:start,y:98,h:7,standing:true)
            start += w+4
        }
        for (index,angle) in [30,40,45,50,60].enumerated() {
            let z = 10*tan(Double(angle) * .pi / 180)
            try await profile("Slope · \(angle)°",polygon([[0,0],[6,0],[6,5],[16,5+z],[16,8+z],[3,8],[0,8]]),
                              x:Double(index)*21,y:110,h:7,standing:true)
        }
        for (index,gap) in [0.1,0.2,0.3].enumerated() {
            let pair = try await geometry.threadCoupon(clearance:gap)
            let x = 13.0+Double(index)*44
            try await add("Screw · 12 × 4",geometry.transform(pair.male,by:.init(translation:[x,128,0])),true)
            try await add("Nut · radial \(gap) mm",geometry.transform(pair.female,by:.init(translation:[x+20,128,0])))
        }
        return try await PrintStudio.plan(bodies,printer:p,orientation:.upright,assembled:true,geometry:geometry)
    }
}
