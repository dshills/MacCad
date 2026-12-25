import XCTest
import simd
@testable import MacCadCore

/// MOD-103. Check the swept solid and probe the same triangles displayed in the preview.
final class FactoryStockTests: XCTestCase {
    private typealias Cut = FactoryStock.Cut
    private let blank = FactoryStock(diameter:60,length:50)
    private let plate = FactoryStock(width:120,depth:80,length:32)

    private func checkMesh(_ r: FactoryStock.Result, accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
        var sum = 0.0
        for i in stride(from:0,to:r.indices.count,by:3) {
            let a = r.vertices[Int(r.indices[i])]
            let b = r.vertices[Int(r.indices[i+1])]
            let c = r.vertices[Int(r.indices[i+2])]
            let cross = simd_cross(b.position-a.position,c.position-a.position)
            if !(simd_dot(a.normal,cross) > 0 && abs(simd_length(a.normal)-1) < 1e-7) {
                XCTFail("Degenerate or inverted triangle at \(i)",file:file,line:line)
                return
            }
            sum += simd_dot(a.position,cross)/6
        }
        XCTAssertEqual(sum,r.volumeMM3,accuracy:accuracy,file:file,line:line)
    }

    // MOD-109. The starting hole survives rewind and contributes no waste.
    func testTubePilotAndBoringAccess() throws {
        let tube = FactoryStock(diameter:60,length:50,insideDiameter:46)
        let bore = Cut(kind:.bore,start:[24,0,50],end:[24,0,0])
        let raw = try tube.evaluate(cuts:[bore],progress:[0])
        XCTAssertEqual(raw.volumeMM3, .pi * 371 * 50, accuracy:1e-7)
        XCTAssertTrue(raw.rayHits(origin:[0,0,60],direction:[0,0,-1]).isEmpty)
        let end = try tube.evaluate(cuts:[bore],progress:[1])
        XCTAssertEqual(end.removedMM3,.pi * 47 * 50,accuracy:1e-7)
        checkMesh(end,accuracy:50)
        for d in [0.0,60,61] { XCTAssertThrowsError(try FactoryStock(diameter:60,length:50,insideDiameter:d).validate()) }
        var job = FactoryProgram(body:.init(),blank:tube,origin:.zero,operations:[
            .init(name:"Bore",station:"Head",seconds:1,cut:bore,tool:.init(name:"Bar",reach:60,diameter:12))])
        func codes() throws -> [String] {
            try job.study(job.schedule(cell:nil,members:[job.body])).issues.map(\.code)
        }
        XCTAssertEqual(try codes(),[])
        job.blank = blank
        XCTAssertEqual(try codes(),["pilot"])
        job.operations.insert(.init(name:"Pilot",station:"Head",seconds:1,
            cut:.init(kind:.drill,start:[0,0,50],end:[0,0,0],radius:8),
            tool:.init(name:"Drill",reach:55,diameter:16)),at:0)
        XCTAssertEqual(try codes(),[])
        // The bar's air approach and overrun need no pilot.
        job.operations[1].cut?.start.z = 52
        job.operations[1].cut?.end.z = -1
        XCTAssertEqual(try codes(),[])
        job.operations[0].cut?.end.z = 4
        XCTAssertEqual(try codes(),["pilot"])
    }

    func testPartialFaceTaperAndBoreIntegrateOnlyRemainingMaterial() throws {
        let face = Cut(kind:.face,start:[30,0,48],end:[0,0,48])
        let turn = Cut(kind:.turn,start:[10,0,48],end:[20,0,18])
        let bore = Cut(kind:.bore,start:[15,0,50],end:[15,0,0])
        let partial = try blank.evaluate(cuts:[face],progress:[0.5])
        XCTAssertEqual(partial.removedMM3,2 * .pi * (900-225),accuracy:1e-7)
        // The taper crosses the bore 15 mm into the pass. The last 15 mm vanishes.
        let done = try blank.evaluate(cuts:[face,turn,bore],progress:[1,1,1])
        let land = 18.0*(900-225)
        let taper = 15.0*((400+300+225)/3.0-225)
        XCTAssertEqual(done.volumeMM3,.pi*(land+taper),accuracy:1e-7)
        checkMesh(done,accuracy:done.volumeMM3*0.001)
        XCTAssertTrue(done.rayHits(origin:[0,0,54],direction:[0,0,-1]).isEmpty)
        let at17 = done.rayHits(origin:[17,0,50],direction:[0,0,-2])
        XCTAssertEqual(at17.count,2)
        XCTAssertEqual(try XCTUnwrap(at17.first),23,accuracy:1e-7)
        let reversed = try blank.evaluate(cuts:[face,turn,bore],progress:[0.5,0,0])
        XCTAssertEqual(partial.vertices,reversed.vertices)
        XCTAssertEqual(partial.indices,reversed.indices)
    }

    func testHelicalFlankPhaseAxialRunAndAnalyticVolume() throws {
        let c = Cut(kind:.thread,start:[30,0,47],end:[30,0,43],pitch:1,depth:0.45)
        let stock = try blank.evaluate(cuts:[c],progress:[0.55])
        let root = 30-0.45
        let meanSquare = (900+root*root)/8 + (900+30*root+root*root)/4
        XCTAssertEqual(stock.removedMM3,2.2 * .pi * (900-meanSquare),accuracy:1e-7)
        let contacts = stock.rayHits(origin:[40,0,46],direction:[-1,0,0])
        XCTAssertEqual(try XCTUnwrap(contacts.first),10.45,accuracy:1e-6)
        XCTAssertEqual(try XCTUnwrap(contacts.last),70,accuracy:1e-6)
        let uncut = stock.rayHits(origin:[40,0,44],direction:[-1,0,0])
        XCTAssertEqual(try XCTUnwrap(uncut.first),10,accuracy:1e-6)
        checkMesh(stock,accuracy:stock.volumeMM3*0.001)
    }

    func testGrooveAndOffsetThroughDrillSurviveReverseSeeking() throws {
        let groove = Cut(kind:.groove,start:[25,0,35],end:[25,0,33])
        let drill = Cut(kind:.drill,start:[12,4,51],end:[12,4,-1],radius:3)
        let mid = try blank.evaluate(cuts:[groove,drill],progress:[1,0.5])
        XCTAssertEqual(mid.removedMM3,.pi * (2*275+25*9),accuracy:1)
        XCTAssertEqual(try XCTUnwrap(mid.rayHits(origin:[12,4,52],direction:[0,0,-1]).first),27,accuracy:1e-7)
        let end = try blank.evaluate(cuts:[groove,drill],progress:[1,1])
        XCTAssertTrue(end.rayHits(origin:[12,4,52],direction:[0,0,-1]).isEmpty)
        XCTAssertEqual(end.removedMM3,.pi * (2*275+50*9),accuracy:1.1)
        checkMesh(end,accuracy:end.volumeMM3*0.001)
        let replay = try blank.evaluate(cuts:[groove,drill],progress:[1,0.5],mesh:false)
        XCTAssertEqual(replay.volumeMM3,mid.volumeMM3)
        XCTAssertTrue(replay.indices.isEmpty && replay.vertices.isEmpty)
    }

    func testOverlappingMillAndPlungeHaveOneFloor() throws {
        let plunge = Cut(kind:.mill,start:[-30,-14,32],end:[-30,-14,20],radius:8)
        let slot = Cut(kind:.mill,start:plunge.end,end:[30,-14,20],radius:8)
        let midway = try plate.evaluate(cuts:[plunge,slot],progress:[1,0.5])
        let area = 64.0 * .pi
        XCTAssertEqual(midway.removedMM3,12*(30*16+area),accuracy:2)
        XCTAssertEqual(try XCTUnwrap(midway.rayHits(origin:[-15,-14,50],direction:[0,0,-1]).first),30,accuracy:1e-7)
        XCTAssertEqual(try XCTUnwrap(midway.rayHits(origin:[15,-14,50],direction:[0,0,-1]).first),18,accuracy:1e-7)
        let twice = try plate.evaluate(cuts:[plunge,slot,slot],progress:[1,1,1])
        XCTAssertEqual(twice.removedMM3,12*(60*16+area),accuracy:2)
        checkMesh(twice,accuracy:1e-6)
        let across = Cut(kind:.mill,start:[-100,0,10],end:[100,0,10],radius:2)
        let open = try plate.evaluate(cuts:[across],progress:[1])
        XCTAssertEqual(open.removedMM3,120*4*22,accuracy:1e-6)
        checkMesh(open,accuracy:1e-6)
    }

    func testInvalidInputsAndTravelNeverProduceGeometry() throws {
        let turn = try JSONDecoder().decode(Cut.self,from:Data(#"{"kind":"turn","start":[25,0,50],"end":[25,0,10]}"#.utf8))
        XCTAssertEqual(turn.radius,0)
        XCTAssertThrowsError(try plate.validate(turn))
        XCTAssertThrowsError(try blank.evaluate(cuts:[turn],progress:[]))
        XCTAssertThrowsError(try blank.evaluate(cuts:[turn],progress:[.nan]))
        XCTAssertThrowsError(try blank.evaluate(cuts:[],progress:[],resolution:100_000))
        XCTAssertThrowsError(try blank.validate(.init(kind:.thread,start:turn.start,end:turn.end,pitch:0.01,depth:0.2)))
        XCTAssertThrowsError(try blank.validate(.init(kind:.mill,start:turn.start,end:[2,3,4],radius:4)))
        XCTAssertThrowsError(try blank.validate(.init(kind:.drill,start:turn.start,end:turn.end,radius:-1)))
        XCTAssertThrowsError(try FactoryStock(diameter:.infinity,length:1).validate())
    }

    func testExportSealsMillingJunctionsAndRejectsOpenMeshes() throws {
        let cuts = [Cut(kind:.mill,start:[-30,-14,20],end:[30,-14,20],radius:8),
                    Cut(kind:.mill,start:[30,-14,20],end:[30,0,20],radius:8),
                    Cut(kind:.drill,start:[48,28,32],end:[48,28,-1],radius:4)]
        let r = try plate.evaluate(cuts:cuts,progress:[1,1,1],resolution:32)
        let data = try r.binarySTL()
        struct Edge: Hashable { let a,b: SIMD3<Float> }
        var edges = Set<Edge>()
        let volume = data.withUnsafeBytes { bytes -> Double in
            let count = Int(UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:80,as:UInt32.self)))
            guard count*50+84 == data.count else { XCTFail("Incorrect binary facet count"); return 0 }
            var sum = 0.0
            for i in 0..<count {
                func point(_ k: Int) -> SIMD3<Float> {
                    let start = 84+i*50+k*12
                    func read(_ i: Int) -> Float {
                        Float(bitPattern:UInt32(littleEndian:bytes.loadUnaligned(fromByteOffset:start+i*4,as:UInt32.self)))
                    }
                    return [read(0),read(1),read(2)]
                }
                let a = point(1), b = point(2), c = point(3)
                let cross = simd_cross(SIMD3<Double>(b)-SIMD3<Double>(a),SIMD3<Double>(c)-SIMD3<Double>(a))
                XCTAssertGreaterThan(simd_dot(SIMD3<Double>(point(0)),cross),0)
                for edge in [Edge(a:a,b:b),Edge(a:b,b:c),Edge(a:c,b:a)] {
                    XCTAssertTrue(edges.insert(edge).inserted)
                }
                sum += simd_dot(SIMD3<Double>(a),cross)/6
            }
            return sum
        }
        XCTAssertTrue(edges.allSatisfy { edges.contains(Edge(a:$0.b,b:$0.a)) })
        XCTAssertEqual(volume,r.volumeMM3,accuracy:0.02)
        let damaged = FactoryStock.Result(vertices:r.vertices,indices:Array(r.indices.dropFirst(3)),
                                          initialVolumeMM3:r.initialVolumeMM3,volumeMM3:r.volumeMM3)
        XCTAssertThrowsError(try damaged.binarySTL())
        let empty = try plate.evaluate(cuts:[],progress:[],mesh:false)
        XCTAssertThrowsError(try empty.binarySTL())
    }

    /// Example 349, partway through the second bridge. A thin facet at the
    /// intersection of the circular and straight paths collapses in STL Float32.
    func testPartialPocketExportSurvivesSinglePrecision() throws {
        let path: [FactoryStock.Point] = [[-30,-14,32],[-30,-14,20],[30,-14,20],[30,0,20],[-30,0,20],[-30,14,20]]
        let cuts = zip(path,path.dropFirst()).map { Cut(kind:.mill,start:$0,end:$1,radius:8) }
        let r = try plate.evaluate(cuts:cuts,progress:[1,1,1,1,0.35])
        XCTAssertGreaterThan(try r.binarySTL().count,84)
    }
}
