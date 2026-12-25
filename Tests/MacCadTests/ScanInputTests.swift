import XCTest
import simd
@testable import MacCad

/// MOD-135. All scan readers must agree on the same positions, winding and units.
final class ScanInputTests: XCTestCase {
    private let base = ScanCloud(points: [[0,0,0], [2,0,0], [0,3,0]], triangles: [[0,1,2]])

    func testTriangleFormatsAndIndexedPolygons() throws {
        let ply = """
        ply
        format ascii 1.0
        comment property order and extra fields vary by scanner
        element vertex 3
        property uchar red
        property double y
        property double z
        property double x
        element face 1
        property list uchar int vertex_indices
        end_header
        4 0 0 0
        5 0 0 2
        6 3 0 0
        3 0 1 2
        """
        let stl = """
        solid ref
        facet normal 0 0 1
        outer loop
        vertex 0 0 0
        vertex 2 0 0
        vertex 0 3 0
        endloop
        endfacet
        endsolid ref
        """
        let obj = "v 0 0 0\nv 2 0 0\nv 0 3 0\nf -3//1 -2//1 -1//1 # triangle"
        for (file, format) in [(ply, "PLY"), (stl, "stl"), (obj, "obj")] {
            XCTAssertEqual(try ScanCloud.read(Data(file.utf8), format: format), base)
        }
        let shifted = ply.replacingOccurrences(of: "4 0 0 0\n5", with: "4 0 0\n0 5")
        XCTAssertThrowsError(try ScanCloud.read(Data(shifted.utf8), format: "ply"))
        let quad = Data("v 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4".utf8)
        XCTAssertEqual(try ScanCloud.read(quad, format: "obj").triangles, [[0,1,2],[0,2,3]])
        let xyz = Data("# test\n0 0 0\n2 0 0 255 0 0\n0 3 0\n".utf8)
        XCTAssertEqual(try ScanCloud.read(xyz, format: "xyz").points, base.points)
        XCTAssertEqual(try JSONDecoder().decode(ScanCloud.self, from: JSONEncoder().encode(base)), base)
    }

    func testBinaryPLYHandlesBothByteOrdersAndShortBuffers() throws {
        for endian in ["little", "big"] {
            let header = """
            ply
            format binary_\(endian)_endian 1.0
            element vertex 3
            property float x
            property float y
            property float z
            element face 1
            property list uchar int vertex_indices
            end_header
            """
            var data = Data((header + "\r\n").utf8)
            func word(_ n: UInt32) {
                withUnsafeBytes(of: endian == "little" ? n.littleEndian : n.bigEndian) { data.append(contentsOf: $0) }
            }
            for p in base.points { for axis in 0..<3 { word(Float(p[axis]).bitPattern) } }
            data.append(3)
            word(0); word(1); word(2)
            XCTAssertEqual(try ScanCloud.read(data, format: "ply"), base)
            XCTAssertThrowsError(try ScanCloud.read(data.dropLast(), format: "ply"))
            data.append(0)
            XCTAssertThrowsError(try ScanCloud.read(data, format: "ply"))
        }
    }

    func testScaleThenDenoiseAndDownsamplePreserveWinding() throws {
        let raw = ScanCloud(points: [[0.1,0,0], [0.3,0,0], [0.6,0,0], [0.1,0.5,0], [12,10,5]],
                            triangles: [[0,1,2], [0,2,3], [2,3,4]])
        XCTAssertThrowsError(try raw.validated()) // first triangle is collinear
        var fixed = raw
        fixed.points[1].y = 0.1
        let cleaned = try fixed.processed(scale: 2, voxelMM: 1, noiseRadiusMM: 1.5, minNeighbors: 3)
        XCTAssertEqual(cleaned.triangles, [[0,1,2]])
        XCTAssertEqual(cleaned.points, [[0.4,0.1,0], [1.2,0,0], [0.2,1,0]])
        XCTAssertThrowsError(try fixed.processed(noiseRadiusMM: 0.01))
        XCTAssertThrowsError(try fixed.processed(scale: .nan))
        XCTAssertThrowsError(try fixed.processed(voxelMM: .leastNonzeroMagnitude))
    }

    func testLandmarkRegistrationUsesRigidMotionAndRetainsResidual() throws {
        let src = base.points + [[0,0,4]]
        let q = simd_quatd(angle: 2.3, axis: simd_normalize(SIMD3<Double>(1,2,-3)))
        let dest = src.map { q.act($0) + SIMD3<Double>(3,-9,1) }
        let fit = try base.merged(with: base, source: src, target: dest)
        XCTAssertEqual(fit.rmsMM, 0, accuracy: 1e-9)
        XCTAssertEqual(fit.cloud.triangles, [[0,1,2], [3,4,5]])
        for i in 0..<3 { XCTAssertEqual(simd_distance(fit.cloud.points[i+3], dest[i]), 0, accuracy: 1e-9) }
        let flat = try base.merged(with: base, source: base.points, target: Array(dest.prefix(3)))
        XCTAssertEqual(flat.rmsMM, 0, accuracy: 1e-9)
        let mirrored = try base.merged(with: base, source: src, target: src.map { $0 * SIMD3(-1,1,1) })
        XCTAssertGreaterThan(mirrored.rmsMM, 0.1)
        XCTAssertThrowsError(try base.merged(with: base, source: [[0,0,0],[1,2,3],[2,4,6]], target: base.points))
    }

    func testRejectsCorruptCoordinatesAndFaces() {
        for file in ["v nan 0 0", "v 1 2 inf", "v 1 0 0\nf 1 1 2",
                     "v 1 0 0\nf 1 -1 -9223372036854775808", "v 1 0 0\nf 1 1 1"] {
            XCTAssertThrowsError(try ScanCloud.read(Data(file.utf8), format: "obj"))
        }
        for file in ["ply\nformat ascii 1.0\nelement vertex 300001\nend_header\n",
                     "ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\nend_header\n1"] {
            XCTAssertThrowsError(try ScanCloud.read(Data(file.utf8), format: "ply"))
        }
        let bad = ScanCloud(points: base.points, triangles: [[0,1,3]])
        XCTAssertThrowsError(try JSONDecoder().decode(ScanCloud.self, from: JSONEncoder().encode(bad)))
    }
}
