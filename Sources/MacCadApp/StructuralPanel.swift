import MacCadSketch
import UniformTypeIdentifiers
import SwiftUI
import AppKit
import MacCadCore
import simd

private typealias Point3D = SIMD3<Double>

private struct StructuralLoad: Equatable, Sendable {
    enum Alloy: String, CaseIterable {
        case aluminum, steel, titanium, custom
    }
    var axis = 0
    var fixedMax = false
    var force = Point3D(0,0,-500)
    var divisions = 16
    var element = StructuralStudy.Element.hexa8
    var refine = false
    var vibration = false, densityKgM3 = 2700.0
    var temperatureChangeC = 0.0, expansionPPM = 23.0
    var bondedLayer = false, layerAxis = 2
    var layerFraction = 0.5, layerAlloy = Alloy.steel
    var alloy = Alloy.aluminum
    var young = 69_000.0, poisson = 0.33, yield = 276.0

    var material: StructuralStudy.Material {
        switch alloy {
        case .aluminum: .aluminum
        case .steel: .steel
        case .titanium: .titanium
        case .custom: .init(youngMPa:young,poisson:poisson,yieldMPa:yield,
                            expansionPPM:expansionPPM,densityKgM3:densityKgM3)
        }
    }

    var layer: StructuralStudy.Layer? {
        guard bondedLayer else { return nil }
        var upper = self
        upper.alloy = layerAlloy
        return .init(axis:layerAxis, fraction:layerFraction, material:upper.material)
    }

    func run(_ scene: SolidScene) async throws -> (StructuralStudy.Result, MeshComparison?) {
        try await MacCadMCP.runDetached {
            func solve(_ n: Int) throws -> StructuralStudy.Result {
                try StructuralStudy.solve(scene,axis:axis,fixedMax:fixedMax,forceN:force,material:material,
                                          divisions:n,element:element,layer:layer,
                                          temperatureChangeC:temperatureChangeC,vibration:vibration)
            }
            let result = try solve(divisions)
            guard refine else { return (result,nil) }
            guard divisions >= 10 else { throw MCPFailure("Use at least 10 divisions for a mesh comparison.") }
            let coarse = try solve(divisions-4)
            return (result,MeshComparison(coarse:coarse,fine:result))
        }
    }
}

private struct MeshComparison: Encodable, Sendable {
    let coarseDivisions: Int, coarseMaxDisplacementMM, coarseMaxStressMPa: Double
    let travelChange, stressChange: Double
    let coarseLayerStartMM: Double?
    let coarseFrequencyHz, frequencyChange: Double?

    init(coarse: StructuralStudy.Result, fine: StructuralStudy.Result) {
        coarseDivisions = coarse.divisions
        coarseMaxDisplacementMM = coarse.maxDisplacementMM
        coarseMaxStressMPa = coarse.maxStressMPa
        coarseLayerStartMM = coarse.layerStartMM
        travelChange = fine.maxDisplacementMM / coarseMaxDisplacementMM - 1
        stressChange = fine.maxStressMPa / coarseMaxStressMPa - 1
        coarseFrequencyHz = coarse.firstMode?.frequencyHz
        if let a = coarse.firstMode, let b = fine.firstMode {
            frequencyChange = b.frequencyHz / a.frequencyHz - 1
        } else { frequencyChange = nil }
    }
}

private struct StructuralPlot {
    enum Field: String, CaseIterable {
        case stress, displacement, safety, mode
        var title: String {
            switch self {
            case .stress: "Von Mises · MPa"
            case .displacement: "Displacement · mm"
            case .safety: "Yield factor"
            case .mode: "Mode 1"
            }
        }
    }
    struct Face {
        let vertices: [Int]
        let cell: Int
    }
    let name: String
    let result: StructuralStudy.Result
    let faces: [Face]
    let yaw: Double
    let comparison: MeshComparison?

    init(_ r: StructuralStudy.Result, name: String, axis: Int, comparison: MeshComparison?) {
        self.name = name
        self.result = r
        self.comparison = comparison
        yaw = axis == 1 ? 1.04 : -0.52
        // Cancel paired faces, leaving only outward-wound facets for drawing.
        let order = r.element == .tetra4 ? [[1,2,3],[0,3,2],[0,1,3],[0,2,1]]
            : [[0,4,6,2],[1,3,7,5],[0,1,5,4],[2,6,7,3],[0,2,3,1],[4,5,7,6]]
        var boundary = [[Int]:Face]()
        for (cell, ids) in r.elements.enumerated() {
            for indices in order {
                let corners = indices.map { ids[$0] }
                let key = corners.sorted()
                if boundary.removeValue(forKey:key) == nil {
                    boundary[key] = Face(vertices:corners,cell:cell)
                }
            }
        }
        faces = boundary.values.sorted { $0.cell < $1.cell || ($0.cell == $1.cell && $0.vertices.lexicographicallyPrecedes($1.vertices)) }
    }
}

private struct StructuralChart: View {
    let plot: StructuralPlot
    let field: StructuralPlot.Field
    let scale, fraction, azimuth, elevation: Double
    private let ink = Color(red:0.045,green:0.078,blue:0.115)
    private let ice = Color(red:0.45,green:0.90,blue:0.94)
    private let muted = Color(red:0.67,green:0.76,blue:0.84)
    private let amber = Color(red:1,green:0.75,blue:0.37)

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x:size.width/800, y:size.height/500)
            draw(&context)
        }.aspectRatio(1.6,contentMode:.fit)
    }

    @MainActor func png() throws -> Data {
        try renderPNG(width: 800, height: 500, error: "The structural map could not be rendered.")
    }

    private func draw(_ c: inout GraphicsContext) {
        let r = plot.result
        let mode = field == .mode ? r.firstMode : nil
        let offsets = mode?.shape ?? r.displacements
        func label(_ s: String, _ x: Double, _ y: Double, _ size: CGFloat, _ color: Color = .white,
                   anchor: UnitPoint = .leading, width: Double = 740) {
            let text = Text(verbatim: s).font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()).foregroundColor(color)
            if anchor == .leading { c.draw(text, in: CGRect(x: x, y: y - size * 0.7, width: width, height: size * 1.4)) }
            else { c.draw(text, at: CGPoint(x: x, y: y), anchor: anchor) }
        }
        func number(_ v: Double) -> String { String(format: "%.4g", v) }
        c.fill(Path(CGRect(x: 0, y: 0, width: 800, height: 500)),
               with: .linearGradient(Gradient(colors: [Color(red: 0.09, green: 0.17, blue: 0.24), ink]),
                                     startPoint: .zero, endPoint: CGPoint(x: 380, y: 500)))
        label((mode == nil ? "STATIC LOAD" : "FIRST MODE") + "   /   " + plot.name, 25, 26, 14, ice, width: 470)
        let element = r.element == .tetra4 ? "TET4" : "HEXA8"
        label("\(element)    ·    \(r.elements.count) elements    ·    \(r.positions.count) nodes", 774, 26, 12, muted, anchor: .trailing)
        c.strokeLine(.init(x: 25, y: 45), .init(x: 775, y: 45), color: muted.opacity(0.3))
        let right = Point3D(cos(azimuth),sin(azimuth),0)
        let up = Point3D(-sin(azimuth)*sin(elevation),cos(azimuth)*sin(elevation),cos(elevation))
        let view = simd_cross(right,up)
        func project(_ p:Point3D) -> Point3D { [simd_dot(right,p),-simd_dot(up,p),simd_dot(view,p)] }
        let center = r.positions[0]
        var low = Point3D.zero, high = Point3D.zero
        var screen = [Point3D]()
        for i in r.positions.indices {
            let p = project(r.positions[i] - center)
            let delta = project(offsets[i]*scale)
            let lower = mode == nil ? p : p-delta
            low = simd_min(low,simd_min(lower,p+delta))
            high = simd_max(high,simd_max(lower,p+delta))
            screen.append(p+delta*fraction)
        }
        let span = high-low, zoom = min(576/span.x,241/span.y)
        let middle = (low+high)*0.5
        func mapped(_ p:Point3D) -> CGPoint {
            CGPoint(x:400+zoom*(p.x-middle.x),y:218+zoom*(p.y-middle.y))
        }
        let points = screen.map(mapped)
        let maximum:Double
        switch field {
        case .stress: maximum = r.maxStressMPa
        case .displacement: maximum = r.maxDisplacementMM
        case .safety: maximum = max(3,r.minSafetyFactor*2)
        case .mode: maximum = 1
        }
        func color(_ progress:Double,_ shade:Double = 1) -> Color {
            let t = min(1,max(0,progress))
            return Color(hue:(field == .safety ? t : 1-t)*0.61,saturation:0.83,brightness:shade)
        }
        let ordered = plot.faces.compactMap { face -> (Double,StructuralPlot.Face,Double)? in
            let ids = face.vertices, a = screen[ids[0]], b = screen[ids[1]], d = screen[ids[ids.count-1]]
            let normal = simd_cross(b-a,d-a)
            guard normal.z < 0 else { return nil }
            let depth = ids.reduce(0.0) { $0 + screen[$1].z } / Double(ids.count)
            return (depth,face,0.65-0.35*normal.z/simd_length(normal))
        }.sorted { $0.0 < $1.0 }
        for (_, face, shade) in ordered {
            let path = Path.polyline(face.vertices.map { points[$0] }, closed: true)
            let stress = r.stressMPa[face.cell] * fraction
            let value: Double = switch field {
            case .stress: stress
            case .displacement, .mode: abs(fraction) * face.vertices.reduce(0.0) { $0 + simd_length(offsets[$1]) } / Double(face.vertices.count)
            case .safety: stress > 0 ? min(maximum, r.cellYieldMPa[face.cell] / stress) : maximum
            }
            c.fill(path, with: .color(color(value / maximum, shade)))
            c.stroke(path, with: .color(ink.opacity(0.42)), lineWidth: 0.65)
        }
        // Draw the at-rest outline in the same camera and scale. Keep only
        // silhouettes by cancelling shared edges of front-facing facets.
        if field == .displacement || field == .mode {
            let initial = r.positions.map { project($0 - center) }
            var contour = Set<SIMD2<Int>>()
            for face in plot.faces {
                let ids = face.vertices, a = initial[ids[0]]
                guard simd_cross(initial[ids[1]] - a, initial[ids[ids.count-1]] - a).z < 0 else { continue }
                for i in ids.indices {
                    let p = ids[i], q = ids[(i + 1) % ids.count], key = SIMD2(min(p, q), max(p, q))
                    if !contour.insert(key).inserted { contour.remove(key) }
                }
            }
            var path = Path()
            for edge in contour { path.move(to: mapped(initial[edge.x])); path.addLine(to: mapped(initial[edge.y])) }
            c.stroke(path, with: .color(.white.opacity(0.82)), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
            label("– –  AT REST", 25, 66, 11, muted)
        }
        for id in r.fixed { c.fill(.circle(center: points[id], radius: 2), with: .color(ice)) }
        func centroid(_ ids: [Int]) -> CGPoint { mapped(ids.reduce(Point3D.zero) { $0 + screen[$1] } / Double(ids.count)) }
        func badge(_ text: String, _ at: CGPoint, _ color: Color) {
            let width = max(58, Double(text.count) * 8 + 16)
            let x = max(width / 2 + 8, min(792 - width / 2, at.x)), y = max(60, min(371, at.y))
            c.fill(Path(roundedRect: CGRect(x: x - width / 2, y: y - 11, width: width, height: 22), cornerRadius: 6), with: .color(ink.opacity(0.94)))
            label(text, x, y, 12, color, anchor: .center)
        }
        let pin = centroid(r.fixed), flag = CGPoint(x: pin.x + (pin.x > 400 ? 65 : -65), y: pin.y)
        c.strokeLine(pin, flag, color: ice, width: 1.5)
        badge("FIXED", flag, ice)
        let contact = centroid(r.loaded), dir = r.forceN == .zero ? .zero : project(simd_normalize(r.forceN))
        let length = hypot(dir.x, dir.y)
        if mode == nil, r.temperatureChangeC != 0 {
            label("ΔT  " + number(r.temperatureChangeC*fraction) + " °C", 774, 66, 12, amber, anchor:.trailing)
        }
        if mode != nil {
            label("RELATIVE SHAPE",774,66,12,ice,anchor:.trailing)
        } else if length > 0.05 {
            let dx = dir.x / length, dy = dir.y / length
            let tail = CGPoint(x: contact.x - 48 * dx, y: contact.y - 48 * dy)
            c.strokeLine(tail, contact, color: amber, width: 3)
            for sign in [-1.0, 1.0] {
                c.strokeLine(contact, CGPoint(x: contact.x - 10 * dx + sign * 5 * dy, y: contact.y - 10 * dy - sign * 5 * dx), color: amber, width: 3)
            }
            badge(number(simd_length(r.forceN) * fraction) + " N", CGPoint(x: tail.x - 15 * dx, y: tail.y - 15 * dy), amber)
        } else if r.forceN != .zero {
            badge((dir.z > 0 ? "⊙ " : "⊗ ") + number(simd_length(r.forceN) * fraction) + " N", contact, amber)
        }
        label(mode == nil ? field.title : "Relative amplitude", 25, 395, 14)
        for i in 0..<160 { c.fill(Path(CGRect(x: 217 + Double(i) * 1.8, y: 391, width: 2.0, height: 9)), with: .color(color(Double(i) / 159))) }
        label("0", 206, 395, 12, muted, anchor: .trailing)
        label(number(maximum) + (field == .safety ? "+" : ""), 516, 395, 12, muted)
        label(mode == nil ? "Shape ×" + number(scale) : "Drawn peak " + number(scale) + " mm", 774, 395, 12, muted, anchor: .trailing)
        c.strokeLine(.init(x: 25, y: 416), .init(x: 775, y: 416), color: muted.opacity(0.3))
        let factor = fraction > 0 ? number(r.minSafetyFactor/fraction) : "∞"
        let metrics: [(String,String)]
        if let mode {
            metrics = [("FIRST MODE",number(mode.frequencyHz)+" Hz"), ("MASS",number(mode.massKg)+" kg"),
                       ("RESIDUAL",number(mode.residual)), ("ITERATIONS",String(mode.iterations))]
        } else {
            metrics = [("PEAK STRESS",number(r.maxStressMPa*fraction)+" MPa"),
                       ("MAX TRAVEL",number(r.maxDisplacementMM*fraction)+" mm"),
                       ("MIN YIELD FACTOR",factor),("GRID VOLUME Δ",String(format:"%+.1f%%",100*r.volumeError))]
        }
        for (i, pair) in metrics.enumerated() {
            let x = 25+Double(i)*192
            label(pair.0,x,439,11,muted)
            label(pair.1,x,465,19,mode == nil && i == 2 && r.minSafetyFactor < fraction ? amber : .white)
        }
    }
}

extension SceneDocument {
    func openStructuralStudy() {
        guard canStartFeature, let window = NSApp.mainWindow, let first = part.assembledBodies.first else { return }
        let selected = part.assembledBodies.first(where: { $0.id == selectedBody }) ?? first
        window.presentModalPanel(title: "Structural Study", size: NSSize(width: 980, height: 610),
                                 minSize: NSSize(width: 780, height: 510)) { close in
            StructuralPanel(document: self, choice: selected.id, close: close)
        }
    }
}

private struct StructuralPanel: View {
    @ObservedObject var document: SceneDocument
    @State var choice: CADID
    let close: () -> Void
    @State private var load = StructuralLoad()
    @State private var chart: StructuralPlot?
    @State private var field = StructuralPlot.Field.stress
    @State private var playing = false
    @State private var error: String?
    @State private var scale = 1.0
    @State private var yaw = 0.0
    @State private var pitch = 0.49
    @State private var request = 0
    @State private var busy = false
    @GestureState private var drag = CGSize.zero
    private var modeField: Bool { field == .mode }
    private func shapeScale(_ plot: StructuralPlot) -> Double {
        (modeField ? plot.result.pitch.max() : plot.result.defaultScale) * scale
    }

    private func invalidate() {
        chart = nil; error = nil; playing = false
        if !load.vibration && modeField { field = .displacement }
        if busy { request += 1; busy = false }
    }
    private func run() async {
        guard request > 0, busy else { return }
        let current = request
        defer { if current == request { busy = false } }
        do {
            guard let body = document.part.active[choice].flatMap(document.part.assembledBody) else {
                throw MCPFailure("Choose an active body.")
            }
            let (r, comparison) = try await load.run(body.scene)
            guard current == request, !Task.isCancelled else { return }
            let plot = StructuralPlot(r, name: document.bodyDisplayNames.label(for: choice), axis: load.axis, comparison:comparison)
            chart = plot; yaw = plot.yaw; pitch = 0.49
        } catch { if current == request && !Task.isCancelled { self.error = error.localizedDescription } }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Form {
                    StudyBodyPicker(document: document, selection: $choice)
                    Section("End clamp") {
                        AxisSegmentPicker(title: "Axis", selection: $load.axis)
                        Picker("Fixed", selection: $load.fixedMax) { Text("Min").tag(false); Text("Max").tag(true) }.pickerStyle(.segmented)
                    }
                    Section("Total load at opposite end · N") {
                        DecimalTextField(title: "X", value: $load.force.x)
                        DecimalTextField(title: "Y", value: $load.force.y)
                        DecimalTextField(title: "Z", value: $load.force.z)
                    }
                    Section("Isotropic material") {
                        CasePicker("Preset", selection: $load.alloy) { $0.rawValue.capitalized }
                        if load.alloy == .custom {
                            DecimalTextField(title: "Young’s modulus · MPa", value: $load.young)
                            DecimalTextField(title: "Poisson ratio", value: $load.poisson)
                            DecimalTextField(title: "Yield · MPa", value: $load.yield)
                            DecimalTextField(title: "Expansion · ppm/K", value: $load.expansionPPM)
                        } else {
                            let m = load.material
                            Text("E \(Int(m.youngMPa)) MPa   ·   ν \(m.poisson, specifier: "%.2f")\nYield \(Int(m.yieldMPa)) MPa")
                                .foregroundStyle(.secondary).font(.caption)
                        }
                        DecimalTextField(title:"Temperature Δ · °C",value:$load.temperatureChangeC)
                        Toggle("Bond a second material",isOn:$load.bondedLayer)
                        if load.bondedLayer {
                            Picker("Upper layer", selection:$load.layerAlloy) {
                                ForEach(StructuralLoad.Alloy.allCases.filter { $0 != .custom }, id:\.self) {
                                    Text($0.rawValue.capitalized).tag($0)
                                }
                            }
                            AxisSegmentPicker(title:"Split along",selection:$load.layerAxis)
                            Slider(value:$load.layerFraction,in:0.05...0.95,step:0.05) {
                                Text("Split \(load.layerFraction*100,specifier:"%.0f")%")
                            }
                            Text("The second material starts at the nearest grid plane toward the high end of this axis.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("Mesh") {
                        CasePicker("Element",selection:$load.element) { $0 == .tetra4 ? "Tetrahedra" : "Bricks" }
                        Stepper("Divisions   \(load.divisions)", value: $load.divisions, in: 6...28)
                        Toggle("Compare with coarser mesh",isOn:$load.refine)
                        Toggle("First vibration mode",isOn:$load.vibration)
                        if load.vibration {
                            if load.alloy == .custom {
                                DecimalTextField(title:"Density · kg/m³",value:$load.densityKgM3)
                            }
                            Text("Uses the same clamp without prestress. The mode shape has arbitrary amplitude.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.formStyle(.grouped).frame(width: 285)
                Divider()
                VStack(spacing: 16) {
                    Picker("Field", selection:$field) {
                        ForEach(StructuralPlot.Field.allCases.filter { $0 != .mode || load.vibration },id:\.self) {
                            Text($0.title).tag($0)
                        }
                    }.labelsHidden().pickerStyle(.segmented)
                    Spacer(minLength:0)
                    if let chart {
                        TimelineView(.animation(minimumInterval:1/24,paused:!playing)) { time in
                            let phase = time.date.timeIntervalSinceReferenceDate * 1.8
                            StructuralChart(plot:chart, field:field,scale:shapeScale(chart),
                                            fraction:playing ? (modeField ? cos(phase) : 0.5+0.5*cos(phase)) : 1,
                                            azimuth:yaw + drag.width/120,
                                            elevation:min(1.48,max(-1.48,pitch+drag.height/140)))
                        }.clipShape(RoundedRectangle(cornerRadius:12))
                         .gesture(DragGesture().updating($drag) { v,s,_ in s = v.translation }.onEnded {
                            yaw += $0.translation.width/120
                            pitch = min(1.48,max(-1.48,pitch+$0.translation.height/140))
                         })
                        HStack {
                            Button(playing ? "Stop" : (modeField ? "Animate mode" : "Animate load")) { playing.toggle() }
                            Text("Auto scale ×\(scale, specifier:"%.1f")")
                            Slider(value:$scale,in:0...3)
                            Button("Export PNG…") { export(chart) }
                        }
                        diagnostics(chart)
                    } else if busy {
                        ProgressView("Solving static load…")
                    } else {
                        Image(systemName:"cube.transparent").font(.system(size:46,weight:.thin)).foregroundStyle(.secondary)
                        Text("Clamp one end and load the other").font(.title3.bold())
                        Text("Choose one closed solid and a world axis. Apply a force at the opposite end, a uniform temperature change or both.").foregroundStyle(.secondary)
                    }
                    if let error { Text(error).foregroundStyle(.orange) }
                    Spacer(minLength:0)
                    Text(modeField ? "Relative deflection at a slow display rate. Drag to orbit. Verify mesh sensitivity before interpreting the frequency." :
                         "Linear elastic estimate on a voxel grid. Small details may disappear. Refine the grid and compare results before relying on trends. Drag to orbit. Animation scales the static load.")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity).multilineTextAlignment(.center).padding()
            }
            Divider()
            HStack {
                Text("Structural Study").font(.headline)
                Spacer()
                Button("Close",action:close).keyboardShortcut(.cancelAction)
                Button("Solve") { invalidate(); request += 1; busy = true }.disabled(busy).keyboardShortcut(.defaultAction)
            }.padding(14)
        }
        .onChange(of:load) { invalidate() }
        .onChange(of:choice) { invalidate() }
        .onChange(of:document.part.evaluationID) { invalidate() }
        .task(id:request) { await run() }
    }

    private func export(_ plot: StructuralPlot) {
        playing = false
        error = StudySheet.saveFile(name: "Structural-\(field.rawValue).png", types: [.png]) {
            try StructuralChart(plot: plot, field: field, scale: shapeScale(plot),
                                fraction: 1, azimuth: yaw, elevation: pitch).png().write(to: $0, options: .atomic)
        }
    }

    private func diagnostics(_ plot: StructuralPlot) -> some View {
        let r = plot.result
        return VStack(spacing:4) {
            if let mode = r.firstMode {
                Text("First mode \(mode.frequencyHz,specifier:"%.4g") Hz   ·   \(mode.massKg,specifier:"%.4g") kg")
                if let c = plot.comparison, let change = c.frequencyChange {
                    Text("\(c.coarseDivisions) → \(r.divisions) divisions   ·   Frequency \(change*100,specifier:"%+.1f")%")
                }
            }
            if !modeField {
                Text("Elastic energy \(r.strainEnergyNMM,specifier:"%.4g") N·mm   ·   Relative residual \(r.relativeResidual,specifier:"%.2g")")
            }
            if let x = r.layerStartMM {
                Text("\(load.layerAlloy.rawValue.capitalized) from \(["X","Y","Z"][load.layerAxis]) = \(x,specifier:"%.4g") mm")
            }
            if let c = plot.comparison {
                if !modeField {
                    Text("\(c.coarseDivisions) → \(r.divisions) divisions   ·   Travel \(c.travelChange*100,specifier:"%+.1f")%   ·   Stress \(c.stressChange*100,specifier:"%+.1f")%")
                        .foregroundStyle(max(abs(c.travelChange),abs(c.stressChange)) > 0.1 ? Color.orange : Color.primary)
                }
                if let x = c.coarseLayerStartMM, let y = r.layerStartMM, abs(x-y) > 1e-8 {
                    Text("The split moved from \(x,specifier:"%.4g") mm. The material volumes changed.").foregroundStyle(.orange)
                }
            }
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

extension MacCadMCP {
    static let structuralTool = tool("structural","""
        Screen one closed solid in small-strain linear elasticity. Clamp the min or max end of a world axis and distribute forceN [X,Y,Z] over the opposite end. Choose element hexa8 (default) or tetra4 (six per voxel). Use 6–28 divisions on the longest axis, at most 4096 occupied voxels. Use refine:true with 10 or more divisions to compare against four fewer divisions. Custom material requires youngMPa, poisson and yieldMPa, plus expansionPPM for thermal analysis. Apply uniform temperatureChangeC, optionally with zero force. For a perfect bond, supply layerMaterial, layerAxis and layerFraction (0.05–0.95 measured from the low end, snapped to a grid plane). The layer occupies the high end. Optional detail adds nodes, connectivity, von Mises stresses and yield strengths. Request image for a PNG with displacement scale (auto if omitted), azimuth and elevation in degrees and optional fraction 0–1 for animation. Results use full load. Mesh and clamp sensitive, no plasticity or buckling.
        To also estimate the first undamped, unprestressed natural frequency set vibration:true. Custom materials then require densityKgM3. The mode field shows the unit-peak shape with scale in mm, independent of the static load. Use detail:true for modeShape.
        """, ["revision": integer, "body": string, "axis": choice(["x", "y", "z"]), "fixed": choice(["min", "max"]),
              "forceN": spatialPoint, "divisions": integer, "material": choice(StructuralLoad.Alloy.self),
              "youngMPa": number, "poisson": number, "yieldMPa": number, "image": boolean, "detail": boolean,
              "element": choice(StructuralStudy.Element.self), "refine": boolean,
              "vibration": boolean, "densityKgM3":range(1...100000),
              "temperatureChangeC": range(-1000...1000), "expansionPPM": range(-500...500),
              "layerMaterial":choice(["aluminum","steel","titanium"]), "layerAxis":choice(["x","y","z"]),
              "layerFraction":range(0.05...0.95),
              "field": choice(StructuralPlot.Field.self), "scale": number,
              "azimuth": number, "elevation": number, "fraction": number],
        requiring: ["revision", "body", "axis", "fixed", "forceN"], readOnly: true)

    func structural(_ args:Arguments, in doc:SceneDocument, pngs:inout [Data]) async throws -> Object {
        try requireRevision(args,in:doc)
        let id: CADID = try args.required("body")
        guard let body = doc.part.active[id].flatMap(doc.part.assembledBody) else { throw MCPFailure("Choose an active body.") }
        let axis:String = try args.required("axis"), fixed:String = try args.required("fixed")
        guard let index = ["x","y","z"].firstIndex(of:axis), ["min","max"].contains(fixed) else {
            throw MCPFailure("Choose an axis x, y or z and clamp min or max.")
        }
        var load = StructuralLoad()
        load.axis = index
        load.fixedMax = fixed == "max"
        load.force = try args.required("forceN")
        load.divisions = try args.optional("divisions") ?? 16
        load.element = try args.choice("element",as:StructuralStudy.Element.self) ?? .hexa8
        load.refine = try args.optional("refine") ?? false
        load.vibration = try args.optional("vibration") ?? false
        if !load.vibration && args.has("densityKgM3") {
            throw MCPFailure("Set vibration to true to supply the material density.")
        }
        load.temperatureChangeC = try args.optional("temperatureChangeC") ?? 0
        if let second = try args.choice("layerMaterial",as:StructuralLoad.Alloy.self) {
            let layerAxis: String = try args.required("layerAxis")
            guard second != .custom, let direction = ["x","y","z"].firstIndex(of:layerAxis) else {
                throw MCPFailure("Choose a layer preset and a split axis.")
            }
            load.bondedLayer = true
            load.layerAlloy = second
            load.layerAxis = direction
            load.layerFraction = try args.required("layerFraction")
        } else if args.hasAny(["layerAxis","layerFraction"]) {
            throw MCPFailure("Supply layerMaterial with the split axis and fraction.")
        }
        load.alloy = try args.choice("material",as:StructuralLoad.Alloy.self) ?? .aluminum
        if load.alloy == .custom {
            load.young = try args.required("youngMPa")
            load.poisson = try args.required("poisson")
            load.yield = try args.required("yieldMPa")
            if load.vibration { load.densityKgM3 = try args.required("densityKgM3") }
            if load.temperatureChangeC != 0 || args.has("expansionPPM") {
                load.expansionPPM = try args.required("expansionPPM")
            }
        } else if args.hasAny(["youngMPa","poisson","yieldMPa","expansionPPM","densityKgM3"]) {
            throw MCPFailure("Choose custom to provide material properties.")
        }
        let image = try args.optional("image") ?? false
        if !image && ["field","scale","fraction","azimuth","elevation"].contains(where:{ args.values[$0] != nil }) {
            throw MCPFailure("Set image to true when specifying map options.")
        }
        let evaluation = doc.part.evaluationID
        let (r,comparison) = try await load.run(body.scene)
        try Task.checkCancellation()
        try requireRevision(args,in:doc)
        guard doc.part.evaluationID == evaluation else { throw MCPFailure("The model changed during analysis.") }
        var report: Object = [
            "body":id.description,"revision":doc.part.package.manifest.revision,
            "maxStressMPa":r.maxStressMPa,"maxDisplacementMM":r.maxDisplacementMM,"minSafetyFactor":r.minSafetyFactor,
            "volumeMM3":r.volumeMM3,"volumeError":r.volumeError,"reactionN":try json(r.reactionN),"forceN":try json(r.forceN),
            "elements":r.elements.count,"nodes":r.positions.count,"pitchMM":try json(r.pitch),
            "axis":axis,"fixed":fixed,"material":load.alloy.rawValue,"youngMPa":load.material.youngMPa,
            "poisson":load.material.poisson,"yieldMPa":load.material.yieldMPa,
            "element":r.element.rawValue, "divisions":r.divisions, "relativeResidual":r.relativeResidual,
            "strainEnergyNMM":r.strainEnergyNMM, "temperatureChangeC":r.temperatureChangeC,
            "expansionPPM":load.material.expansionPPM,
            "scope":"Linear static voxel estimate. Refine the grid and compare geometry, load and boundary assumptions."
        ]
        if let comparison { report["comparison"] = try json(comparison) }
        if let mode = r.firstMode {
            report["frequencyHz"] = mode.frequencyHz
            report["modeResidual"] = mode.residual
            report["modeIterations"] = mode.iterations
            report["massKg"] = mode.massKg
            report["densityKgM3"] = load.material.densityKgM3
            report["layerDensityKgM3"] = load.layer?.material.densityKgM3
        }
        if let split = r.layerStartMM, let layer = load.layer {
            report["layerMaterial"] = load.layerAlloy.rawValue
            report["layerStartMM"] = split
            report["layerAxis"] = ["x","y","z"][layer.axis]
            report["layerFraction"] = layer.fraction
            report["layerExpansionPPM"] = layer.material.expansionPPM
        }
        if try args.optional("detail") ?? false {
            report["positionsMM"] = try json(r.positions)
            report["displacementsMM"] = try json(r.displacements)
            report["cellNodes"] = r.elements
            report["cellStressMPa"] = r.stressMPa
            report["cellYieldMPa"] = r.cellYieldMPa
            if let mode = r.firstMode { report["modeShape"] = try json(mode.shape) }
            report["fixedNodes"] = r.fixed
            report["loadedNodes"] = r.loaded
        }
        if image {
            let plot = StructuralPlot(r,name:doc.bodyDisplayNames.label(for:id),axis:index,comparison:comparison)
            let field = try args.choice("field",as:StructuralPlot.Field.self) ?? .stress
            if field == .mode && r.firstMode == nil { throw MCPFailure("Set vibration to true for the mode map.") }
            let scale = try args.optional("scale") ?? (field == .mode ? r.pitch.max() : r.defaultScale)
            let fraction = try args.optional("fraction") ?? 1.0
            let yaw = try args.optional("azimuth") ?? (plot.yaw*180 / .pi)
            let pitch = try args.optional("elevation") ?? 28.0
            guard (0...1).contains(fraction), (0...3e6).contains(scale), abs(yaw)<=360, abs(pitch)<=90 else {
                throw MCPFailure("Use fraction 0–1, scale 0–3000000, azimuth ±360° and elevation ±90°.")
            }
            pngs.append(try StructuralChart(plot:plot,field:field,scale:scale,fraction:fraction,
                                            azimuth:yaw * .pi/180,elevation:pitch * .pi/180).png())
            report["field"] = field.rawValue
            report["scale"] = scale
            report["fraction"] = fraction
        }
        return report
    }
}


/// Keep selection stable while narrowing the list in large assemblies.
struct StudyBodyPicker: View {
    let document: SceneDocument
    @Binding var selection: CADID
    @State private var query = ""

    var body: some View {
        let names = document.bodyDisplayNames
        let bodies = document.part.bodies
        if bodies.count > 20 {
            TextField("Filter bodies", text:$query)
        }
        Picker("Body", selection:$selection) {
            ForEach(bodies.filter {
                $0.id == selection || query.isEmpty || names.label(for:$0.id).localizedCaseInsensitiveContains(query)
            }) { item in
                Text(names.label(for:item.id)).tag(item.id)
            }
        }
    }
}
