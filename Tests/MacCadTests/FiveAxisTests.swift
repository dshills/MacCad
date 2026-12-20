import XCTest
import MacCadSketch
import simd
@testable import MacCadCore
@testable import MacCad

final class FiveAxisTests: XCTestCase {
    func fixture(_ tool: CADID, _ part: CADID) throws -> CompoundMotion {
        let parents: [Int?] = [nil,0,1,nil,3]
        var rig = CompoundMotion(joints: FiveAxisMachine.letters.indices.map { i in
            var axis = SIMD3<Double>.zero
            axis[[0,1,2,0,2][i]] = 1
            return .init(name: FiveAxisMachine.letters[i],parent:parents[i],axis:axis,pivot:[4,5,Double(i)],
                         ratios:.zero,linear:i<3,bodies:i==2 ? [tool] : i==4 ? [part] : [])
        })
        rig.machine = .init(axes:[0,1,2,3,4],toolTip:[4,5,20],lower:.init(x:-100,y:-100,z:-100,a:-95,c:-360),
                            upper:.init(x:100,y:100,z:100,a:95,c:360),
                            path:[.init(phase:0,position:.init()),.init(phase:180,position:.init(x:32)),
                                  .init(phase:360,position:.init())])
        try rig.validate(members:[tool,part])
        return rig
    }

    func testManualJogParksAuxiliaryMotionWithoutLosingTheProgram() {
        var controls = CompoundControls(angle: 221, steering: 30, rpm: -9, playing: true)
        controls = controls.jogging(.init(x: 12, a: 16, c: 85))
        XCTAssertFalse(controls.playing)
        XCTAssertEqual(controls.axes?.a, 16)
        XCTAssertEqual(controls.channels, .zero)
        controls.axes = nil
        XCTAssertEqual(controls.channels, SIMD3(221, 30, 0))
        XCTAssertEqual(controls.rpm, -9)
    }

    func testNestedTableInverseAndValidation() throws {
        let tool = CADID(), part = CADID()
        var rig = try fixture(tool,part)
        let m = try XCTUnwrap(rig.machine)
        let p = FiveAxisMachine.Position(x:12,y:13,z:-1,a:-32,c:63)
        let s = m.forward(p,rig:rig)
        let frame = try XCTUnwrap(rig.pose(.zero,axes:p)[part])
        let q = simd_quatd(angle:frame.angle,axis:frame.axis)
        XCTAssertLessThan(simd_distance(q.act(s.workPoint)+frame.translation,s.tip),1e-8)
        let kernelPose = ComponentPlacement(translation:frame.translation, rotation:frame.transform.rotation).rigidPose
        XCTAssertLessThan(simd_distance(kernelPose.point(s.workPoint),s.tip),1e-8)
        let options = try m.inverse(point:s.workPoint,direction:s.workDirection,seed:p,rig:rig)
        XCTAssertEqual(try XCTUnwrap(options.first).position.a,-32,accuracy:1e-8)
        XCTAssertTrue(options.contains { $0.position.a > 0 && $0.overtravel.isEmpty })
        XCTAssertTrue(options.allSatisfy { simd_distance($0.workPoint,s.workPoint)<1e-8 && simd_distance($0.workDirection,s.workDirection)<1e-8 })
        let singular = try XCTUnwrap(m.inverse(point:[300,5,20],direction:[0,0,1],seed:p,rig:rig).first)
        XCTAssertTrue(singular.singular)
        XCTAssertEqual(singular.overtravel,["X","Y"])
        XCTAssertEqual(singular.position.c,63)
        XCTAssertEqual(m.programmed(-90).x,16)
        rig.machine?.path[1].position.a = 98
        XCTAssertThrowsError(try rig.validate(members:[tool,part]))
        rig.machine = m
        rig.joints[4].parent = nil
        XCTAssertThrowsError(try rig.validate(members:[tool,part]))
    }

    func testInteriorContactAndInconclusiveAreNeverClear() async throws {
        let kernel = geometry, cube = try await kernel.box(width:2,depth:2,height:2)
        let scene = try await kernel.scene(for:cube)
        let tool = EvaluatedBody(version:.init(CADID(),CADID()),scene:scene)
        let part = EvaluatedBody(version:.init(CADID(),CADID()),scene:try await kernel.translatedScene(of:scene,by:[8,0,0]))
        let rig = try fixture(tool.id,part.id), m = try XCTUnwrap(rig.machine)
        func run(_ x: Double, _ budget: Int = 500) async throws -> FiveAxisMachine.Clearance {
            try await m.sweep([.init(),.init(x:x)],rig:rig,bodies:[tool,part],moving:nil,against:nil,gap:1,geometry:kernel,budget:budget)
        }
        let blocked = try await run(32), uncertain = try await run(32,1), clear = try await run(4)
        XCTAssertEqual(blocked.status,"blocked")
        XCTAssertEqual(uncertain.status,"inconclusive")
        XCTAssertEqual(clear.status,"clear")
        let swept = try await m.sweep([.init(),.init(x:10),.init(x:10,y:10)],rig:rig,bodies:[tool,part],
                                        moving:[tool.id],against:nil,gap:0,geometry:kernel,envelopeOnly:true)
        let map = try XCTUnwrap(swept.envelope)
        XCTAssertGreaterThanOrEqual(map.upperVolumeMM3,88)
        XCTAssertLessThan(map.upperVolumeMM3,110)
        XCTAssertEqual(map.projection(vertical:1).reduce(0,+),map.occupiedCells)
        XCTAssertEqual(map.projection(vertical:2).reduce(0,+),map.occupiedCells)
    }
}
