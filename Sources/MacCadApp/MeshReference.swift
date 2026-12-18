import MacCadCore
import SwiftUI
import simd
import UniformTypeIdentifiers

struct InspectionLine: Sendable {
    typealias Point = SIMD3<Double>
    let a, b: Point
    init(_ a: Point, _ b: Point) { self.a = a; self.b = b }

    static func outline(_ mesh: DisplayMesh) -> [Self] {
        var lines: [Self] = []
        for edge in mesh.edges where edge.role != .seam {
            let points = mesh.edgePoints[edge.points]
            for (a, b) in zip(points, points.dropFirst()) {
                lines.append(Self(mesh.worldPoint(a), mesh.worldPoint(b)))
            }
        }
        return lines
    }
}

/// A read-only STL. Vertex identity uses exact coordinates, not a weld tolerance.
struct MeshReference: Sendable {
    typealias Point = SIMD3<Double>
    struct Edge: Hashable, Sendable {
        let a, b: Int
        init(_ i: Int, _ j: Int) { a = min(i, j); b = max(i, j) }
    }
    private struct Incidence {
        var count = 0, balance = 0
        var firstFacet = 0
        var crease = false
    }
    let points: [Point], triangles: [SIMD3<Int>]
    let lines, outlines, open, conflicts: [InspectionLine]
    let minimum, maximum: Point
    let nonmanifold, winding: Int

    static func load(_ url: URL, scale: Double, offset: Point) async throws -> Self {
        let job = Task.detached(priority: .userInitiated) {
            let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard meta.isRegularFile == true, let size = meta.fileSize, size <= 32_000_000 else {
                throw MCPFailure("Choose a regular STL up to 32 MB.")
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: size + 1) ?? Data()
            guard data.count == size else { throw MCPFailure("The STL changed while reading. Try again.") }
            return try Self(data: data, scale: scale, offset: offset)
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    init(data: Data, scale: Double, offset: Point = .zero) throws {
        guard scale > 0, scale.isFinite else { throw MCPFailure("Enter a positive millimeter scale per STL unit.") }
        let invalid = MCPFailure("Use a complete binary or ASCII STL with finite, nondegenerate facets.")
        var vertices: [Point] = [], ids: [Point: Int] = [:], facets: [SIMD3<Int>] = []
        var normals: [Point] = []
        var counts: [Edge: Incidence] = [:], order: [Edge] = []
        var low = Point(repeating: .infinity), high = Point(repeating: -.infinity)
        func vertex(_ raw: Point) throws -> Int {
            let p = raw * scale + offset
            guard (0..<3).allSatisfy({ abs(p[$0]) <= 1e7 }) else { throw MCPFailure("Check the scale and coordinates of this STL.") }
            if let id = ids[p] { return id }
            let id = vertices.count
            ids[p] = id
            vertices.append(p)
            low = simd_min(low, p)
            high = simd_max(high, p)
            return id
        }
        func add(_ a: Point, _ b: Point, _ c: Point) throws {
            guard facets.count < 100_000 else { throw MCPFailure("Use a reference with at most 100,000 triangles.") }
            if facets.count.isMultiple(of: 512) { try Task.checkCancellation() }
            let x = try vertex(a), y = try vertex(b), z = try vertex(c)
            let cross = simd_cross(vertices[y] - vertices[x], vertices[z] - vertices[x])
            guard simd_length_squared(cross) > 0 else { throw invalid }
            let normal = simd_normalize(cross)
            normals.append(normal)
            facets.append(SIMD3(x, y, z))
            for (i, j) in [(x,y), (y,z), (z,x)] {
                let key = Edge(i,j)
                var incidence = counts[key] ?? Incidence(firstFacet: normals.count - 1)
                if incidence.count == 0 { order.append(key) }
                else if simd_dot(normals[incidence.firstFacet], normal) < 0.94 { incidence.crease = true }
                incidence.count += 1
                incidence.balance += i < j ? 1 : -1
                counts[key] = incidence
            }
        }
        // The byte count disambiguates binary files whose comment starts with "solid".
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func word(_ i: Int) -> UInt32 { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
            let count = data.count >= 84 ? Int(word(80)) : 0
            if count > 0 && data.count == 84 + count * 50 {
                func point(_ i: Int) -> Point {
                    Point(Double(Float(bitPattern: word(i))), Double(Float(bitPattern: word(i+4))), Double(Float(bitPattern: word(i+8))))
                }
                for i in 0..<count {
                    let v = 96 + i * 50
                    let normal = point(v - 12)
                    guard normal.x.isFinite, normal.y.isFinite, normal.z.isFinite else { throw invalid }
                    try add(point(v), point(v+12), point(v+24))
                }
            } else {
                guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else { throw invalid }
                var lines = text.split(maxSplits: 700_002, omittingEmptySubsequences: true, whereSeparator: \.isNewline).makeIterator()
                func next() -> [Substring] {
                    while let line = lines.next() {
                        let fields = line.split(maxSplits: 6, whereSeparator: \.isWhitespace)
                        if !fields.isEmpty { return fields }
                    }
                    return []
                }
                func point(_ tokens: [Substring], _ prefix: [Substring]) throws -> Point {
                    let values = tokens.dropFirst(prefix.count).compactMap { Double($0) }
                    guard tokens.count == prefix.count + 3, tokens.starts(with: prefix),
                          values.count == 3, values.allSatisfy(\.isFinite) else { throw invalid }
                    return Point(values[0], values[1], values[2])
                }
                guard next().first == "solid" else { throw invalid }
                while true {
                    let row = next()
                    if row.first == "endsolid" { break }
                    _ = try point(row, ["facet", "normal"])
                    guard next() == ["outer", "loop"] else { throw invalid }
                    try add(point(next(), ["vertex"]), point(next(), ["vertex"]), point(next(), ["vertex"]))
                    guard next() == ["endloop"], next() == ["endfacet"] else { throw invalid }
                }
                guard next().isEmpty, !facets.isEmpty else { throw invalid }
            }
        }
        var all: [InspectionLine] = [], sharp: [InspectionLine] = [], boundary: [InspectionLine] = [], bad: [InspectionLine] = []
        var crowded = 0, reversed = 0
        for edge in order {
            let line = InspectionLine(vertices[edge.a], vertices[edge.b])
            all.append(line)
            guard let use = counts[edge] else { continue }
            if use.crease || use.count != 2 { sharp.append(line) }
            if use.count == 1 { boundary.append(line) }
            else if use.count > 2 { crowded += 1; bad.append(line) }
            else if use.balance != 0 { reversed += 1; bad.append(line) }
        }
        points = vertices; triangles = facets
        minimum = low; maximum = high
        lines = all; outlines = sharp.isEmpty ? all : sharp; open = boundary; conflicts = bad
        nonmanifold = crowded; winding = reversed
    }

    // Count a ridge once from either side. A patch in the plane contributes
    // only its perimeter, never the diagonals used to triangulate it.
    func section(z: Double, axis: Int = 2) -> [InspectionLine] {
        var result: [InspectionLine] = []
        var coplanar = [Edge: Int]()
        for t in triangles {
            let onPlane = (0..<3).reduce(0) { $0 + (points[t[$1]][axis] == z ? 1 : 0) }
            if onPlane >= 2 {
                for i in 0..<3 {
                    let a = t[i], b = t[(i + 1) % 3]
                    if points[a][axis] == z, points[b][axis] == z {
                        coplanar[Edge(a, b), default: 0] += onPlane == 3 ? 1 : 0
                    }
                }
                continue
            }
            var first: Point?
            for i in 0..<3 {
                // Interpolate the same edge in the same order on both facets.
                let edge = Edge(t[i], t[(i+1) % 3])
                let a = points[edge.a], b = points[edge.b]
                guard (a[axis] < z) != (b[axis] < z) else { continue }
                let p = a[axis] == z ? a : b[axis] == z ? b : a + (b - a) * ((z - a[axis]) / (b[axis] - a[axis]))
                if let first {
                    if first != p { result.append(InspectionLine(first, p)) }
                } else { first = p }
            }
        }
        for (edge, count) in coplanar where count < 2 {
            result.append(InspectionLine(points[edge.a], points[edge.b]))
        }
        return result
    }
}

struct ReferencePlot: View {
    let lines: [InspectionLine]
    var overlay: [InspectionLine] = []
    var errors: [InspectionLine] = []
    var selected: InspectionLine?
    var angle = -1.12
    var top = false

    var body: some View {
        Canvas { context, size in
            let co = cos(angle), si = sin(angle)
            func project(_ p: SIMD3<Double>) -> CGPoint {
                top ? CGPoint(x: p.x, y: -p.y)
                    : CGPoint(x: -si*p.x + co*p.y, y: 0.55*(co*p.x + si*p.y) - 0.835*p.z)
            }
            var bounds = CGRect.null
            for group in [lines, overlay] {
                for line in group {
                    for p in [line.a, line.b] { bounds = bounds.union(CGRect(origin: project(p), size: .zero)) }
                }
            }
            guard !bounds.isNull else { return }
            let scale = 0.86 * min(size.width / max(0.001, bounds.width), size.height / max(0.001, bounds.height))
            func screen(_ p: SIMD3<Double>) -> CGPoint {
                let q = project(p)
                return CGPoint(x: size.width/2 + (q.x - bounds.midX)*scale, y: size.height/2 + (q.y - bounds.midY)*scale)
            }
            func stroke(_ edges: [InspectionLine], _ color: Color, _ width: CGFloat) {
                var path = Path()
                for line in edges { path.move(to: screen(line.a)); path.addLine(to: screen(line.b)) }
                context.stroke(path, with: .color(color), lineWidth: width)
            }
            stroke(lines, .cyan.opacity(overlay.isEmpty ? 0.64 : 0.36), 0.85)
            stroke(errors, .pink, 2)
            stroke(overlay, .yellow, 1.6)
            if let selected {
                stroke([selected], .yellow, 3)
                for p in [selected.a, selected.b] {
                    let q = screen(p)
                    context.fill(Path(ellipseIn: CGRect(x: q.x-4, y: q.y-4, width: 8, height: 8)), with: .color(.yellow))
                }
            }
        }
        .background(LinearGradient(colors: [Color(red: 0.10, green: 0.16, blue: 0.24), Color(red: 0.035, green: 0.06, blue: 0.09)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

struct MeshInspection: Identifiable {
    let id = UUID()
    let url: URL
}

struct MeshReferencePanel: View {
    let request: MeshInspection
    let document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var reverse = false
    @State private var scale = "1"
    @State private var x = "0"
    @State private var y = "0"
    @State private var z = "0"
    @State private var mesh: MeshReference?
    @State private var error = ""
    @State private var job: Task<Void, Never>?
    @State private var edge = 0
    @State private var section = false
    @State private var facets = false
    @State private var cut = 0.0
    @State private var angle = -1.12

    private func mm(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...4))) }
    private func location(_ p: SIMD3<Double>) -> String { "\(mm(p.x)), \(mm(p.y)), \(mm(p.z))" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("STL Reference", systemImage: "cube.transparent").font(.title2.bold())
            Text(request.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            if reverse, let mesh {
                ScanPanel(mesh:mesh,document:document) { reverse = false }
            } else {
                inspection
            }
        }.padding(20).frame(width:720).onDisappear { job?.cancel() }
    }

    @ViewBuilder private var inspection: some View {
            Text("STL has no units. Set millimeters per file unit and the translation in mm. This inspection leaves the model unchanged.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Scale")
                TextField("mm per unit", text: $scale).frame(width: 80)
                Button("mm") { scale = "1" }
                Button("inch") { scale = mm(25.4) }
                Spacer()
                ForEach(["X", "Y", "Z"], id: \.self) { axis in
                    Text(axis)
                    TextField(axis, text: axis == "X" ? $x : axis == "Y" ? $y : $z).frame(width: 55)
                }
                Button("Inspect") { inspect() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.disabled(job != nil).onChange(of: [scale, x, y, z]) { _,_ in mesh = nil; error = "" }
            if let mesh {
                let size = mesh.maximum - mesh.minimum
                HStack {
                    Text("\(mesh.triangles.count) facets  ·  \(mm(size.x)) × \(mm(size.y)) × \(mm(size.z)) mm").bold()
                    Spacer()
                    Text("\(mesh.open.count) open  ·  \(mesh.nonmanifold) shared by 3+  ·  \(mesh.winding) winding conflicts")
                }.font(.callout).monospacedDigit()
                let choice = mesh.open.indices.contains(edge) ? mesh.open[edge] : nil
                ReferencePlot(lines: facets ? mesh.lines : mesh.outlines, overlay: section ? mesh.section(z: cut) : [],
                              errors: mesh.open + mesh.conflicts, selected: section ? nil : choice, angle: angle, top: section)
                    .frame(height: 330)
                HStack {
                    Toggle("Show facets", isOn: $facets)
                    Toggle("Z section", isOn: $section).disabled(size.z == 0)
                    if section && size.z > 0 {
                        Slider(value: $cut, in: mesh.minimum.z...mesh.maximum.z)
                        Text("\(mm(cut)) mm").monospacedDigit()
                    } else {
                        Text("Orbit")
                        Slider(value: $angle, in: -Double.pi...Double.pi)
                    }
                }
                if let choice, !section {
                    Stepper("Open edge \(edge + 1) of \(mesh.open.count)   ·   \(mm(simd_distance(choice.a, choice.b))) mm",
                            value: $edge, in: 0...(mesh.open.count - 1))
                    Text("(\(location(choice.a))) → (\(location(choice.b))) mm").font(.caption.monospacedDigit())
                }
                Text("Pink marks edge issues. Gold marks the selected edge or section. Edge counts alone cannot prove printability.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                if job != nil { ProgressView().controlSize(.small) }
                if mesh != nil { Button("Reverse Engineer…") { reverse = true } }
                Spacer()
                Button("Close") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }

    }

    private func inspect() {
        mesh = nil
        error = ""
        job = Task {
            defer { job = nil }
            do {
                let units = try Double(scale, format: .number)
                let shift = try SIMD3(Double(x, format: .number), Double(y, format: .number), Double(z, format: .number))
                let result = try await MeshReference.load(request.url, scale: units, offset: shift)
                try Task.checkCancellation()
                edge = 0
                section = false
                cut = (result.minimum.z + result.maximum.z) / 2
                mesh = result
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension MacCadMCP {
    static let meshTool = tool("inspect_stl", "Read a unitless STL as a temporary mesh reference, up to 100,000 facets and 32 MB. Specify mmPerUnit and optional translationMM [x,y,z]. Reports exact edge incidence, orientation conflicts, dimensions and a measured open edge (one-based). Optional sectionZMM returns total intersection length. No model changes.",
        ["path": string, "mmPerUnit": number, "translationMM": coordinates, "openEdge": integer, "sectionZMM": number],
        requiring: ["path", "mmPerUnit"], readOnly: true)

    func inspectSTL(_ args: Arguments) async throws -> Object {
        let xyz: [Double] = try args.optional("translationMM") ?? [0,0,0]
        guard xyz.count == 3 else { throw MCPFailure("Enter three translation components in mm.") }
        let mesh = try await MeshReference.load(args.path(extensions: ["stl"]), scale: args.required("mmPerUnit"),
                                                offset: SIMD3(xyz[0], xyz[1], xyz[2]))
        var result: Object = ["triangles": mesh.triangles.count, "vertices": mesh.points.count, "edges": mesh.lines.count,
                              "openEdges": mesh.open.count, "nonManifoldEdges": mesh.nonmanifold, "windingConflicts": mesh.winding,
                              "minimumMM": vector(mesh.minimum), "maximumMM": vector(mesh.maximum)]
        if let i: Int = try args.optional("openEdge") ?? (mesh.open.isEmpty ? nil : 1) {
            guard i > 0, i <= mesh.open.count else { throw MCPFailure("Choose an existing open edge, starting at 1.") }
            let e = mesh.open[i - 1]
            result["openEdge"] = ["index": i, "startMM": vector(e.a), "endMM": vector(e.b), "lengthMM": simd_distance(e.a, e.b)] as Object
        }
        if let z: Double = try args.optional("sectionZMM") {
            let lines = mesh.section(z: z)
            result["sectionSegments"] = lines.count
            result["sectionLengthMM"] = lines.reduce(0.0) { $0 + simd_distance($1.a, $1.b) }
        }
        return result
    }
}
