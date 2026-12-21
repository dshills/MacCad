import Foundation
import MacCadCore
import MacCadSketch

extension PrintingSTLExport {
    /// 3MF Core, one independent model object per assembled body. Coordinates already
    /// include committed placements. Display colors do not choose printer materials.
    static func write3MF(_ bodies: [SelectedBody], to staging: URL, geometry: GeometryService,
                         quality: STLQuality, plate: PrintPlate?,
                         prepared: [(VerifiedSTL, PrintStudio.Pose)]? = nil) async throws -> Receipt {
        var xml = ModelXML()
        var colors = [String](), indices = [String: Int](), assignments = [Int]()
        for body in bodies {
            let color = displayColor(body.displayRGB)
            if let index = indices[color] { assignments.append(index) }
            else { assignments.append(colors.count); indices[color] = colors.count; colors.append(color) }
        }
        try xml.append("""
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
        <metadata name="Application">MacCad</metadata>
        <resources><basematerials id="1">
        """)
        for color in colors {
            try xml.append("<base name=\"MacCad \(color)\" displaycolor=\"\(color)\"/>")
        }
        try xml.append("</basematerials>")
        var items = [String]()
        var triangles = 0, volume = 0.0
        for (index, body) in bodies.enumerated() {
            try Task.checkCancellation()
            let mesh: VerifiedSTL
            if let prepared { mesh = prepared[index].0 }
            else { mesh = try await verified(body, geometry: geometry, quality: quality) }
            let name = attribute(body.name), color = assignments[index]
            try xml.append("""
            <object id="\(index + 2)" type="model" name="\(name)" partnumber="\(body.id)" pid="1" pindex="\(color)">
            """)
            try xml.appendMesh(mesh)
            try xml.append("</object>")
            let matrix = try prepared?[index].1.transform ?? plate?.placements[index].transform(for: mesh)
            let transform = matrix.map { " transform=\"\($0)\"" } ?? ""
            items.append("<item objectid=\"\(index + 2)\"\(transform)/>")
            triangles += mesh.triangleCount
            volume += mesh.volume
        }
        try xml.append("</resources><build>")
        for item in items { try xml.append(item) }
        try xml.append("</build></model>")

        let zip = try StoredZIPWriter(url: staging, maximumBytes: maximumFileBytes)
        try zip.append(path: "[Content_Types].xml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
        </Types>
        """.utf8))
        try zip.append(path: "_rels/.rels", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Target="/3D/3dmodel.model" Id="rel-1" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
        </Relationships>
        """.utf8))
        try zip.append(path: "3D/3dmodel.model", data: xml.data)
        try zip.finish()
        return Receipt(fileCount: 1, triangleCount: triangles, volumeMM3: volume)
    }

    private static func displayColor(_ rgb: SIMD3<Float>) -> String {
        func channel(_ x: Float) -> Int {
            let v = x.isFinite ? min(1, max(0, x)) : 0
            return Int((v * 255).rounded())
        }
        return String(format: "#%02X%02X%02XFF", channel(rgb.x), channel(rgb.y), channel(rgb.z))
    }

    private static func attribute(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += "&quot;"
            case "\t", "\n", "\r": escaped += "&#\(scalar.value);"
            default:
                if scalar.value < 32 || scalar.value == 0xFFFE || scalar.value == 0xFFFF { escaped += "�" }
                else { escaped.unicodeScalars.append(scalar) }
            }
        }
        return escaped
    }

    private struct ModelXML {
        var data = Data()

        mutating func append(_ text: String) throws {
            guard text.utf8.count <= maximumFileBytes - data.count else {
                throw SketchError.invalid("This 3MF exceeds 64 MiB. Use Standard quality or export fewer bodies.")
            }
            data.append(contentsOf: text.utf8)
        }

        /// Reindex the exact Float32 positions that passed closed-edge, winding and
        /// volume verification. Never weld nearby positions or weld across bodies.
        mutating func appendMesh(_ mesh: VerifiedSTL) throws {
            try append("<mesh><vertices>")
            var indices = [SIMD3<Float>: Int](), triangles = [SIMD3<Int32>]()
            try mesh.bytes.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                func coordinate(_ offset: Int) -> Float {
                    let bits = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                    return Float(bitPattern: UInt32(littleEndian: bits))
                }
                for face in 0..<mesh.triangleCount {
                    if face.isMultiple(of: 2048) { try Task.checkCancellation() }
                    var triangle = SIMD3<Int32>()
                    for corner in 0..<3 {
                        let offset = 84 + face * 50 + 12 + corner * 12
                        let p = SIMD3(coordinate(offset), coordinate(offset + 4), coordinate(offset + 8))
                        if let index = indices[p] { triangle[corner] = Int32(index) }
                        else {
                            triangle[corner] = Int32(indices.count)
                            indices[p] = indices.count
                            try append("<vertex x=\"\(p.x)\" y=\"\(p.y)\" z=\"\(p.z)\"/>")
                        }
                    }
                    triangles.append(triangle)
                }
            }
            try append("</vertices><triangles>")
            for (index, t) in triangles.enumerated() {
                if index.isMultiple(of: 2048) { try Task.checkCancellation() }
                try append("<triangle v1=\"\(t.x)\" v2=\"\(t.y)\" v3=\"\(t.z)\"/>")
            }
            try append("</triangles></mesh>")
        }
    }
}
