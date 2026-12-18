import XCTest
import simd
import MacCadCore
@testable import MacCad

final class ScanModelingTests: XCTestCase {
    typealias Point = SIMD3<Double>

    private func skin(_ cols: Int, _ rows: Int, closed: Bool = false, point: (Int,Int)->Point) throws -> MeshReference {
        var stl = "solid test\n"
        for i in 0..<cols {
            let k = closed ? (i+1)%cols : i+1
            for j in 0..<rows {
                let a = point(i,j), b = point(k,j), c = point(k,j+1), d = point(i,j+1)
                for tri in [[a,b,c],[a,c,d]] {
                    stl += "facet normal 0 0 0\nouter loop\n"
                    for p in tri { stl += "vertex \(p.x) \(p.y) \(p.z)\n" }
                    stl += "endloop\nendfacet\n"
                }
            }
        }
        return try MeshReference(data:Data((stl+"endsolid\n").utf8),scale:1)
    }

    func testFitPatchAndCompareEditedTop() throws {
        let skin = try skin(8,6) { i,j in
            let x = Double(i), y = Double(j)
            return Point(x,y,3+0.5*x-0.25*y)
        }
        let fit = try ScanModeling.patch(skin,axis:.z,depth:3)
        XCTAssertEqual(fit.deviation.samples,625)
        XCTAssertLessThan(fit.deviation.maxAbsMM,1e-7)
        XCTAssertEqual(try fit.design.probe(atU:0.25,atV:0.5).positionMM.z,3.25,accuracy:1e-6)
        var shifted = fit.design
        shifted.origin.z += 0.2
        let comparison = try ScanModeling.patch(skin,axis:.z,depth:3,compare:shifted)
        XCTAssertEqual(comparison.deviation.meanMM,0.2,accuracy:1e-7)
        shifted.origin.x += 0.1
        XCTAssertThrowsError(try ScanModeling.patch(skin,axis:.z,depth:3,compare:shifted))
        XCTAssertThrowsError(try ScanModeling.patch(skin,axis:.z,depth:0))
        let plane = try XCTUnwrap(ScanModeling.recognize(skin).fits.first { $0.kind == "plane" })
        XCTAssertLessThan(plane.deviation.rmsMM,1e-7)
    }

    func testSectionGraphAndSplineOnAnOpenAndClosedSurface() throws {
        let panel = try skin(4,3) { i,j in Point(Double(i),Double(j),Double(i+j)) }
        let path = try XCTUnwrap(ScanModeling.contours(panel,axis:.x,offset:1.3).first)
        XCTAssertFalse(path.closed)
        XCTAssertEqual(path.length,3*sqrt(2),accuracy:1e-8)
        let curve = try path.fit(stations:6,smooth:true)
        XCTAssertEqual(curve.stations.count,6)
        XCTAssertTrue(try curve.samples().allSatisfy { abs($0.x-1.3)<1e-9 })
        XCTAssertThrowsError(try ScanModeling.contours(panel,axis:.x,offset:9))
        let tube = try skin(16,2,closed:true) { i,j in
            let t = Double(i)*Double.pi/8
            return Point(15*cos(t),15*sin(t),Double(j))
        }
        let loops = try ScanModeling.contours(tube,axis:.z,offset:0.85)
        XCTAssertEqual(loops.count,1)
        XCTAssertTrue(loops[0].closed)
        let smooth = try loops[0].fit(stations:16,smooth:true)
        let samples = try smooth.samples()
        XCTAssertEqual(samples.first,samples.last)
        XCTAssertThrowsError(try loops[0].fit(stations:65,smooth:true))
    }

    func testRecognizeRotatedCylinderTaperAndSphere() throws {
        let rot = simd_quatd(angle:0.77,axis:simd_normalize(Point(1,2,3)))
        for slope in [0.0,0.15] {
            let tube = try skin(32,5,closed:true) { i,j in
                let t = Double(i)*Double.pi/16, z = Double(j)*8-20, r = 10+slope*z
                return rot.act(Point(r*cos(t),r*sin(t),z)) + Point(301,210,-170)
            }
            let fit = try XCTUnwrap(ScanModeling.recognize(tube).fits.first)
            XCTAssertEqual(fit.kind,slope == 0 ? "cylinder" : "cone")
            XCTAssertEqual(try XCTUnwrap(fit.radiusMM),10,accuracy:1e-5)
            XCTAssertLessThan(fit.deviation.maxAbsMM,1e-5)
            if slope > 0 { XCTAssertEqual(try XCTUnwrap(fit.halfAngleDegrees),atan(slope)*180 / .pi,accuracy:1e-5) }
        }
        let sphere = try skin(24,8,closed:true) { i,j in
            let t = Double(i)*Double.pi/12, z = Double(j)-4, r = sqrt(25-z*z)
            return Point(r*cos(t),r*sin(t),z)
        }
        let fit = try XCTUnwrap(ScanModeling.recognize(sphere).fits.first)
        XCTAssertEqual(fit.kind,"sphere")
        XCTAssertEqual(try XCTUnwrap(fit.radiusMM),5,accuracy:1e-5)
    }

    func testLocalFitSeparatesTwoCoaxialRadiiAndRejectsEmptyOrInvertedBox() throws {
        let stepped = try skin(24,5,closed:true) { i,j in
            let t = Double(i)*Double.pi/12
            let radius = j < 3 ? 5.0 : 10.0
            return Point(100+radius*cos(t),-20+radius*sin(t),Double(j)*7)
        }
        let full = try ScanModeling.recognize(stepped)
        XCTAssertGreaterThan(try XCTUnwrap(full.fits.first).deviation.rmsMM, 0.1)
        var box = ScanModeling.Region(minimum:[95,-25,0], maximum:[105,-15,14])
        let fit = try ScanModeling.recognize(stepped,region:box)
        XCTAssertEqual(fit.facets,96)
        XCTAssertEqual(fit.vertices,72)
        XCTAssertEqual(fit.fits.first?.kind,"cylinder")
        XCTAssertEqual(try XCTUnwrap(fit.fits.first?.radiusMM),5,accuracy:1e-6)
        box.maximum.z = 6.9
        XCTAssertThrowsError(try ScanModeling.recognize(stepped,region:box))
        box.maximum = [94,-10,35]
        XCTAssertThrowsError(try ScanModeling.recognize(stepped,region:box))
    }
}
