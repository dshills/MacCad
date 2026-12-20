import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

struct WallMap {
    typealias Grid = GeometryService.WallGrid
    let grid: Grid
    let limit: Double
    let minimum: Double, maximum: Double
    let worst: Int
    let outside, unresolved, thin: Int
    var measured: Int { grid.cells.count - outside - unresolved }

    init(_ grid: Grid, limit: Double) throws {
        guard limit.isFinite, limit > 0 else { throw SketchError.invalid("Enter a positive minimum wall in mm.") }
        var low = Double.infinity, high = 0.0, index = 0, below = 0, missing = 0, trimmed = 0
        for (i, cell) in grid.cells.enumerated() {
            if let value = cell.thickness {
                if value < low { low = value; index = i }
                high = max(high, value)
                if value + Self.tolerance < limit { below += 1 }
            } else if cell.outside { trimmed += 1 }
            else { missing += 1 }
        }
        guard low.isFinite else {
            throw SketchError.invalid("No clear material spans at this spacing. Increase the resolution or select a wider face.")
        }
        self.grid = grid
        self.limit = limit
        worst = index
        minimum = low
        maximum = high
        thin = below
        outside = trimmed
        unresolved = missing
    }

    static let tolerance = 1e-7

    func state(_ cell: Grid.Cell) -> String {
        guard let value = cell.thickness else { return cell.outside ? "outside" : "unresolved" }
        return value + Self.tolerance < limit ? "below" : "measured"
    }

    func csv() -> Data {
        var text = "column,row,state,minimum_mm,thickness_mm,x_mm,y_mm,z_mm,exit_x_mm,exit_y_mm,exit_z_mm\r\n"
        for (i, c) in grid.cells.enumerated() {
            let exit = c.exit.map { "\($0.x),\($0.y),\($0.z)" } ?? ",,"
            let depth = c.thickness.map { String($0) } ?? ""
            text += "\(1 + i % grid.columns),\(1 + i / grid.columns),\(state(c)),\(limit),\(depth),\(c.point.x),\(c.point.y),\(c.point.z),\(exit)\r\n"
        }
        return Data(text.utf8)
    }

    @MainActor func data(png: Bool) throws -> Data {
        if !png { return csv() }
        let renderer = ImageRenderer(content: WallMapCard(map: self))
        renderer.scale = 2
        guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        else { throw SketchError.invalid("Could not render the wall thickness map.") }
        return data
    }
}

private func mmLabel(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...4)).grouping(.never))
}

private struct WallMapCard: View {
    let map: WallMap
    @State private var probe: Int?
    private let blue = Color(red: 0.12, green: 0.48, blue: 0.96)
    private let aqua = Color(red: 0.12, green: 0.91, blue: 0.83)
    private let coral = Color(red: 1.00, green: 0.32, blue: 0.22)
    private let slate = Color(red: 0.065, green: 0.097, blue: 0.155)
    private var grid: WallMap.Grid { map.grid }

    private func color(_ c: WallMap.Grid.Cell) -> Color {
        guard let value = c.thickness else { return .yellow }
        if value + WallMap.tolerance < map.limit { return coral }
        let lo = max(map.minimum, map.limit)
        let t = min(1, max(0, (value - lo) / max(1e-7, map.maximum - lo)))
        return Color(red: 0.12, green: 0.91 - 0.43 * t, blue: 0.83 + 0.13 * t)
    }

    private func frame(in size: CGSize) -> CGRect {
        let scale = min(size.width / grid.width, size.height / grid.height)
        let w = grid.width * scale, h = grid.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private var plot: some View {
        GeometryReader { proxy in
            let rect = frame(in: proxy.size), columns = grid.columns
            let dx = rect.width / Double(grid.columns), dy = rect.height / Double(grid.rows)
            Canvas { context, _ in
                func box(_ index: Int) -> CGRect {
                    CGRect(x: rect.minX + Double(index % columns) * dx,
                           y: rect.maxY - Double(index / columns + 1) * dy, width: dx, height: dy)
                }
                let gap = min(dx, dy) > 7 ? 0.42 : 0
                for (i, cell) in grid.cells.enumerated() where !cell.outside {
                    let tile = box(i).insetBy(dx: gap, dy: gap)
                    context.fill(Path(tile), with: .color(color(cell)), style: FillStyle(antialiased: gap != 0))
                }
                let mark = box(probe ?? map.worst)
                let radius = min(12, max(5, min(dx, dy) / 2))
                let ring = Path(ellipseIn: CGRect(x: mark.midX - radius, y: mark.midY - radius, width: 2 * radius, height: 2 * radius))
                context.stroke(ring, with: .color(.black.opacity(0.7)), lineWidth: 3.5)
                context.stroke(ring, with: .color(.white), lineWidth: 1.6)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard case .active(let p) = phase, rect.contains(p) else { probe = nil; return }
                let x = min(grid.columns - 1, Int((p.x - rect.minX) / dx))
                let y = min(grid.rows - 1, Int((rect.maxY - p.y) / dy))
                probe = y * grid.columns + x
            }
        }
    }

    private func stat(_ label: String, _ value: String, _ tint: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased()).font(.caption.bold()).tracking(1.2).foregroundStyle(.white.opacity(0.65))
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(tint).minimumScaleFactor(0.6).lineLimit(1)
        }
    }

    var body: some View {
        let cell = grid.cells[probe ?? map.worst]
        VStack(spacing: 14) {
            HStack {
                Label("Wall thickness", systemImage: "square.grid.3x3.fill").font(.headline)
                Spacer()
                Text(grid.cylindrical ? "Unwrapped cylinder" : "Planar face")
                Text("·   \(grid.columns) × \(grid.rows)   ·   mm").foregroundStyle(aqua)
            }
            HStack(spacing: 20) {
                plot.padding(10).background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 18) {
                    stat("Sampled minimum", mmLabel(map.minimum) + " mm")
                    stat("Sampled maximum", mmLabel(map.maximum) + " mm")
                    stat("Below " + mmLabel(map.limit) + " mm", "\(map.thin) of \(map.measured)", map.thin > 0 ? coral : aqua)
                    VStack(alignment: .leading, spacing: 5) {
                        if map.maximum + WallMap.tolerance >= map.limit {
                            LinearGradient(colors: [aqua, blue], startPoint: .leading, endPoint: .trailing).frame(height: 6).clipShape(Capsule())
                            HStack {
                                Text(mmLabel(max(map.minimum, map.limit)))
                                Spacer()
                                Text(mmLabel(map.maximum))
                            }
                        }
                        Text("Red   ·   Below limit").foregroundStyle(coral)
                        Text("Yellow   ·   \(map.unresolved) unresolved").foregroundStyle(.yellow)
                        Text("Blank   ·   \(map.outside) off face")
                    }.font(.caption)
                }.frame(width: 174, alignment: .leading)
            }
            HStack {
                Text(probe == nil ? "MIN" : "PROBE").bold().foregroundStyle(aqua)
                Text(cell.thickness.map { mmLabel($0) + " mm" } ?? map.state(cell))
                Spacer()
                Text("X  \(mmLabel(cell.point.x))     Y  \(mmLabel(cell.point.y))     Z  \(mmLabel(cell.point.z))")
            }.font(.system(.callout, design: .monospaced))
            Text("First material exit along each inward normal. Smaller features can fall between samples.")
                .font(.caption).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(.white).padding(20).frame(width: 724, height: 410)
        .background(LinearGradient(colors: [slate, Color(red: 0.025, green: 0.04, blue: 0.067)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .dark)
    }
}


struct WallMapButton: View {
    @ObservedObject var document: SceneDocument
    @State private var open = false

    var body: some View {
        Button("Map Wall Thickness…", systemImage: "square.grid.3x3.fill") { open = true }
            .help("Scan this planar or cylindrical face for thin spots.")
            .sheet(isPresented: $open) { WallMapPanel(document: document) }
    }
}

private struct WallMapPanel: View {
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var resolution = 48
    @State private var input = "2"
    @State private var grid: WallMap.Grid?
    @State private var error: String?
    @State private var exporting = false

    private var map: WallMap? {
        guard let grid, let limit = Double(input.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return try? WallMap(grid, limit: limit)
    }

    var body: some View {
        let result = map
        VStack(spacing: 14) {
            HStack {
                Picker("Samples along long side", selection: $resolution) {
                    ForEach([24, 48, 96], id: \.self) { Text(String($0)).tag($0) }
                }.pickerStyle(.segmented).frame(width: 328)
                Spacer()
                Text("Minimum wall")
                TextField("Limit", text: $input).frame(width: 80)
                Text("mm")
            }.disabled(exporting)
            Group {
                if let result {
                    WallMapCard(map: result).id(resolution)
                } else if grid != nil {
                    Text("Enter a positive minimum wall in mm.")
                } else if error == nil {
                    ProgressView("Measuring inward normals…")
                } else {
                    Image(systemName: "square.grid.3x3.fill").font(.largeTitle).foregroundStyle(.secondary)
                }
            }.frame(width: 724, height: 410).clipShape(RoundedRectangle(cornerRadius: 12))
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Export CSV…") { if let result { export(result, png: false) } }.disabled(result == nil)
                Button("Save Image…") { if let result { export(result, png: true) } }.disabled(result == nil)
                Spacer()
                Text("Move over a cell to inspect its location.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(exporting)
            }.disabled(exporting)
        }
        .padding(20).frame(width: 764)
        .onChange(of: document.part.evaluationID) { dismiss() }
        .onChange(of: document.picks) { dismiss() }
        .task(id: resolution) {
            grid = nil; error = nil
            guard let pick = document.picks.first else { dismiss(); return }
            do {
                let scan = try await document.geometry.wallGrid(of: document.measurementSolid(for: pick), faceKey: pick.key,
                                                                 meshOrdinal: pick.meshOrdinal, resolution: resolution)
                try Task.checkCancellation()
                _ = try WallMap(scan, limit: 1)
                grid = scan
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func export(_ snapshot: WallMap, png: Bool) {
        guard let window = NSApp.keyWindow, !exporting else { return }
        let revision = document.part.evaluationID
        let name = (document.url?.deletingPathExtension().lastPathComponent ?? "Model") + " Wall." + (png ? "png" : "csv")
        MacCadSavePanel.beginSheet(for: window, name: name, types: [png ? .png : .commaSeparatedText],
                                   title: "Export Wall Thickness", prompt: "Export", allowsOther: false) { url in
            guard document.part.evaluationID == revision else { return }
            exporting = true
            Task { @MainActor in
                defer { exporting = false }
                do {
                    let data = try snapshot.data(png: png)
                    try await STEPDestination.write(to: url, replacingExisting: FileManager.default.fileExists(atPath: url.path)) {
                        try data.write(to: $0)
                    }
                } catch { self.error = error.localizedDescription }
            }
        }
    }
}
