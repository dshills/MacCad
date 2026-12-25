import Foundation
import simd

extension ScanCloud {
    private static let malformed = MCPFailure("Use finite XYZ coordinates and valid triangular or convex polygon faces.")
    private static let badPLY = MCPFailure("Choose a complete PLY 1.0 file with scalar x, y, z vertex coordinates and optional indexed faces.")

    /// Fan triangulation is only valid for a convex loop. Keep the authored winding,
    /// rejecting concave or self-crossing boundaries rather than filling a recess.
    private mutating func appendFace(_ indices: [Int]) throws {
        guard (3...64).contains(indices.count), indices.allSatisfy(points.indices.contains) else { throw Self.malformed }
        guard triangles.count + indices.count - 2 <= Self.triangleLimit else { throw Self.sizeError }
        if indices.count > 3 {
            let corners = indices.map { points[$0] }
            let n = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            for i in corners.indices {
                let j = (i + 1) % corners.count
                let edge = corners[j] - corners[i]
                for k in corners.indices where k != i && k != j {
                    guard simd_dot(n, simd_cross(edge, corners[k] - corners[i])) > 0 else {
                        throw MCPFailure("Triangulate concave or collapsed scan faces before importing.")
                    }
                }
            }
        }
        for i in 2..<indices.count { triangles.append(Face(indices[0], indices[i - 1], indices[i])) }
    }

    static func readLines(_ data: Data, obj: Bool) throws -> Self {
        var cloud = Self(points: [], triangles: [])
        var row = 0
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var start = 0
            while start < bytes.count {
                if row.isMultiple(of: 1024) { try Task.checkCancellation() }
                row += 1
                let end = bytes[start...].firstIndex(of: 10) ?? bytes.count
                defer { start = end + 1 }
                guard end - start < 65_536 else { throw Self.malformed }
                let line = bytes[start..<end].prefix { $0 != 35 }
                var fields = String(decoding: line, as: UTF8.self).split(maxSplits: 66, whereSeparator: \.isWhitespace)[...]
                guard !fields.isEmpty else { continue }
                let op = obj ? fields.removeFirst() : "v"
                switch op {
                case "v":
                    guard cloud.points.count < pointLimit else { throw sizeError }
                    let xyz = fields.prefix(3).compactMap { Double($0) }
                    guard xyz.count == 3 else { throw MCPFailure("Expected XYZ coordinates on scan line \(row).") }
                    var p = Point(xyz[0], xyz[1], xyz[2])
                    if obj && fields.count == 4 {
                        guard let w = Double(fields.last!), w.isFinite, w != 0 else { throw malformed }
                        p /= w
                    }
                    cloud.points.append(p)
                case "f":
                    let ids = try fields.map { field -> Int in
                        guard let id = Int(field.prefix { $0 != "/" }), id != 0 else { throw malformed }
                        return id < 0 ? cloud.points.count + id : id - 1
                    }
                    try cloud.appendFace(ids)
                case "vn", "vt", "g", "o", "s", "usemtl", "mtllib", "p", "l": continue
                default: throw MCPFailure("Unsupported OBJ record on line \(row). Export polygon faces or XYZ points.")
                }
            }
        }
        return cloud
    }

    private enum Scalar {
        case i8, u8, i16, u16, i32, u32, f32, f64
        init(_ name: Substring) throws {
            switch name {
            case "char", "int8": self = .i8
            case "uchar", "uint8": self = .u8
            case "short", "int16": self = .i16
            case "ushort", "uint16": self = .u16
            case "int", "int32": self = .i32
            case "uint", "uint32": self = .u32
            case "float", "float32": self = .f32
            case "double", "float64": self = .f64
            default: throw ScanCloud.badPLY
            }
        }
        var integer: Bool { self != .f32 && self != .f64 }
    }

    private struct PLYElement {
        let name: Substring
        let count: Int
        var properties: [(name: Substring, type: Scalar, listCount: Scalar?)] = []
    }

    private struct PLYCursor {
        let bytes: UnsafeRawBufferPointer
        var index = 0, ascii = true, little = true

        mutating func header() throws -> [PLYElement] {
            var elements: [PLYElement] = []
            var hasFormat = false, first = true, records = 0
            while index < bytes.count, index < 65_536 {
                guard let end = bytes[index..<min(65_536, bytes.count)].firstIndex(of: 10) else { throw badPLY }
                let row = String(decoding: bytes[index..<end], as: UTF8.self).split(whereSeparator: \.isWhitespace)
                index = end + 1
                if first { guard row == ["ply"] else { throw badPLY }; first = false; continue }
                switch row.first {
                case "format":
                    guard !hasFormat, row.count == 3, row[2] == "1.0",
                          ["ascii","binary_little_endian","binary_big_endian"].contains(row[1]) else { throw badPLY }
                    ascii = row[1] == "ascii"; little = row[1] == "binary_little_endian"; hasFormat = true
                case "element":
                    guard hasFormat, row.count == 3, let count = Int(row[2]), count >= 0,
                          count <= 1_000_000 - records, elements.count < 64,
                          !elements.contains(where: { $0.name == row[1] }) else { throw badPLY }
                    records += count
                    if (row[1] == "vertex" && count > pointLimit) || (row[1] == "face" && count > triangleLimit) {
                        throw sizeError
                    }
                    elements.append(PLYElement(name: row[1], count: count))
                case "property":
                    guard let i = elements.indices.last, row.count == 3 || (row.count == 5 && row[1] == "list"),
                          let name = row.last, elements[i].properties.count < 64,
                          !elements[i].properties.contains(where: { $0.name == name }) else { throw badPLY }
                    let count = row.count == 5 ? try Scalar(row[2]) : nil
                    guard count?.integer != false else { throw badPLY }
                    elements[i].properties.append((name, try Scalar(row[row.count - 2]), count))
                case "comment", "obj_info": break
                case "end_header":
                    guard row.count == 1, let vertices = elements.first(where: { $0.name == "vertex" }),
                          elements.allSatisfy({ $0.count == 0 || !$0.properties.isEmpty }),
                          Set(vertices.properties.filter({ $0.listCount == nil }).map(\.name)).isSuperset(of: ["x","y","z"]) else { throw badPLY }
                    return elements
                default: throw badPLY
                }
            }
            throw badPLY
        }

        mutating func binary<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            guard index + MemoryLayout<T>.size <= bytes.count else { throw badPLY }
            let raw = bytes.loadUnaligned(fromByteOffset: index, as: T.self)
            index += MemoryLayout<T>.size
            return little ? T(littleEndian: raw) : T(bigEndian: raw)
        }

        mutating func skipSpace(allowNewline: Bool = true) {
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 9 || byte == 32 || (allowNewline && (byte == 10 || byte == 13)) { index += 1 }
                else { break }
            }
        }

        mutating func value(_ type: Scalar) throws -> Double {
            if ascii {
                skipSpace(allowNewline: false)
                let start = index
                while index < bytes.count, bytes[index] > 32 { index += 1 }
                guard index - start <= 128, let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)),
                      value.isFinite, !type.integer || value.rounded() == value else { throw badPLY }
                return value
            }
            switch type {
            case .i8: return Double(try binary(Int8.self))
            case .u8: return Double(try binary(UInt8.self))
            case .i16: return Double(try binary(Int16.self))
            case .u16: return Double(try binary(UInt16.self))
            case .i32: return Double(try binary(Int32.self))
            case .u32: return Double(try binary(UInt32.self))
            case .f32: return Double(Float(bitPattern: try binary(UInt32.self)))
            case .f64: return Double(bitPattern: try binary(UInt64.self))
            }
        }
    }

    static func readPLY(_ data: Data) throws -> Self {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var cursor = PLYCursor(bytes: bytes)
            var result = Self(points: [], triangles: [])
            for element in try cursor.header() {
                for row in 0..<element.count {
                    if row.isMultiple(of: 1024) { try Task.checkCancellation() }
                    if cursor.ascii { cursor.skipSpace() }
                    var p = Point.zero, face = [Int]()
                    for prop in element.properties {
                        if let countType = prop.listCount {
                            let count = try cursor.value(countType)
                            let indices = element.name == "face" && ["vertex_indices","vertex_index"].contains(prop.name)
                            guard (0...1024).contains(count),
                                  !indices || (face.isEmpty && prop.type.integer && (3...64).contains(count)) else { throw badPLY }
                            for _ in 0..<Int(count) {
                                let value = try cursor.value(prop.type)
                                if indices {
                                    guard let index = Int(exactly: value) else { throw badPLY }
                                    face.append(index)
                                }
                            }
                        } else {
                            let value = try cursor.value(prop.type)
                            switch prop.name {
                            case "x": p.x = value
                            case "y": p.y = value
                            case "z": p.z = value
                            default: break
                            }
                        }
                    }
                    // A missing value must not shift all subsequent coordinates.
                    if cursor.ascii {
                        cursor.skipSpace(allowNewline: false)
                        guard cursor.index == bytes.count || [10,13].contains(bytes[cursor.index]) else { throw badPLY }
                    }
                    if element.name == "vertex" { result.points.append(p) }
                    if element.name == "face" { try result.appendFace(face) }
                }
            }
            if cursor.ascii { cursor.skipSpace() }
            guard cursor.index == bytes.count else { throw badPLY }
            return result
        }
    }
}
