import SwiftUI
import MacCadCore
import MacCadSketch

@MainActor
struct FastenerPlacementSheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void

    @State private var bodies: [EvaluatedBody] = []
    @State private var target: CADID?
    @State private var rims = [FastenerPlacement.Rim]()
    @State private var selected: FastenerPlacement.Rim?
    @State private var stacks = [FastenerPlacement.Stack]()
    @State private var size: HolePreset.Size?
    @State private var washer = false
    @State private var nut = false
    @State private var matching = false
    @State private var length = ""
    @State private var grip = ""
    @State private var revision: UInt64 = 0
    @State private var error: String?
    @State private var search = ""

    private var choices: [String] { [size?.rawValue ?? "", grip, length, String(washer), String(nut)] }

    private struct Inspection: Hashable {
        let selected: FastenerPlacement.Rim?
        let matching: Bool
        let revision: UInt64
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "wrench.and.screwdriver.fill").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Place Fasteners").font(.title2.bold())
                    Text("Start with a round entry edge. In a counterbore, use the small rim on the floor.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                seats.frame(minWidth: 246, idealWidth: 270, maxWidth: 315)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let selected {
                            options(selected)
                            if let error {
                                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            } else if stacks.isEmpty {
                                ProgressView("Measuring grip…").controlSize(.small)
                            } else {
                                switch result {
                                case .success(let proposal): details(proposal)
                                case .failure(let issue):
                                    Label(issue.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                }
                            }
                        } else {
                            ContentUnavailableView("Select a through hole", systemImage: "circle.dashed",
                                                   description: Text(bodies.isEmpty
                                                       ? "Show a body with a through hole or drill a clearance hole first."
                                                       : "Pick a circular rim in the list, or select its edge on the model before opening this panel."))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(18)
                }
            }
            Divider()
            HStack {
                Text("Preview checks all bodies for interference.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Preview in Model", action: preview)
                    .keyboardShortcut(.defaultAction)
                    .disabled((try? result.get()) == nil || revision != document.part.package.manifest.revision)
            }.padding(14)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: document.part.package.manifest.revision, initial: true) { _, version in
            revision = version
            let part = document.part
            bodies = document.visibleGeometry.compactMap {
                guard !$0.scene.mesh.circularEdges.isEmpty else { return nil }
                return part.versions[$0.version]
            }
            let picked = document.picks.first { $0.kind == .edge }?.version.bodyId
            let id = picked ?? document.selectedBody
            choose(bodies.first(where: { $0.id == id })?.id ?? bodies.first?.id)
        }
        .onChange(of: choices) {
            // An empty stack means the error came from the survey, not the preview.
            if !stacks.isEmpty { error = nil }
        }
        .task(id: Inspection(selected: selected, matching: matching, revision: revision)) {
            guard let selected else { return }
            stacks = []; error = nil
            do {
                let survey = try await FastenerPlacement.survey(selected, matching: matching, part: document.part, geometry: document.geometry)
                try Task.checkCancellation()
                stacks = survey
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func choose(_ id: CADID?) {
        target = id
        search = ""
        guard let body = bodies.first(where: { $0.id == id }) else { rims = []; select(nil); return }
        rims = FastenerPlacement.rims(of: body).filter { !FastenerPlacement.choices(for: $0.diameter).isEmpty }
        let picked = document.picks.first { $0.kind == .edge && $0.version == body.version }
        let key = picked.map { body.scene.mesh.preferredEdgeReference($0.key) }
        select(rims.first(where: { $0.key == key }) ?? (picked == nil ? rims.first : nil))
    }

    private func select(_ rim: FastenerPlacement.Rim?) {
        stacks = []; selected = rim; size = nil; length = ""; grip = ""; error = nil
    }

    private var seats: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Seat rim").font(.headline)
            Picker("Body", selection: Binding(get: { target }, set: { if $0 != target { choose($0) } })) {
                if bodies.isEmpty { Text("No circular edges").tag(nil as CADID?) }
                ForEach(bodies) { body in Text(document.bodyDisplayNames.label(for: body.id)).tag(Optional(body.id)) }
            }.labelsHidden().accessibilityLabel("Seat body")
            TextField("Filter edges, diameters or XYZ", text: $search)
            List(selection: Binding(get: { selected }, set: { if $0 != selected { select($0) } })) {
                ForEach(rims) { ring in
                    let position = coordinates(ring.center)
                    let title = "Edge \(ring.ordinal)  ·  Ø\(mm(ring.diameter)) mm"
                    if search.isEmpty || (title + " " + position).localizedCaseInsensitiveContains(search) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.body.weight(.medium))
                            Text(position).font(.caption).foregroundStyle(.secondary)
                        }.monospacedDigit().tag(ring).padding(.vertical, 3)
                    }
                }
            }
            .overlay {
                if rims.isEmpty { Text("No rims in the catalog range").foregroundStyle(.secondary) }
            }
            Text("Local coordinates in mm").font(.caption).foregroundStyle(.secondary)
        }.padding(14)
    }

    @ViewBuilder private func options(_ ring: FastenerPlacement.Rim) -> some View {
        Picker("Socket head", selection: $size) {
            Text("Suggested size").tag(nil as HolePreset.Size?)
            ForEach(FastenerPlacement.choices(for: ring.diameter), id: \.self) { entry in
                Text(entry.label).tag(Optional(entry))
            }
        }
        HStack {
            Toggle("Head washer", isOn: $washer)
            Toggle("Hex nut", isOn: $nut)
        }
        Toggle("Match coplanar holes on this body", isOn: Binding(get: { matching }, set: {
            if matching != $0 { stacks = []; matching = $0 }
        }))
        Grid(alignment: .leading, horizontalSpacing: 12) {
            GridRow {
                Text("Grip (mm)")
                TextField("Measured", text: $grip)
            }
            GridRow {
                Text("Length below head (mm)")
                TextField("Suggested", text: $length)
            }
        }
    }

    private func details(_ p: FastenerPlacement) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(p.description).font(.title2.weight(.semibold)).monospacedDigit()
            Text("\(p.seats.count) × socket head\(p.washer ? " + washer" : "")\(p.nut ? " + nut" : "")").foregroundStyle(.secondary)
            FastenerSection(proposal: p).frame(height: 90)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 4) {
                let plates = p.seats[0].plates
                GridRow { Text("Measured grip"); Text("\(mm(p.seats[0].grip)) mm · \(plates) \(plates == 1 ? "plate" : "plates")") }
                GridRow { Text("Radial clearance"); Text("\(mm(p.play)) mm") }
                GridRow { Text("Suggested length"); Text("\(mm(p.suggested)) mm") }
                GridRow { Text("Projection"); Text("\(mm(p.protrusion)) mm") }
            }.monospacedDigit()
            Text("Smooth shank and nut. The rims stay linked. Recheck length after edits and confirm thread engagement and tool access.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var result: Result<FastenerPlacement, Error> {
        Result {
            try FastenerPlacement(seats: stacks, size: size, grip: number(grip), length: number(length), washer: washer, nut: nut)
        }
    }

    private func number(_ input: String) throws -> Double? {
        if input.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        guard let value = StudySheet.parseDecimal(input) else { throw MCPFailure("Enter a length in mm or leave it blank.") }
        return value
    }

    private func mm(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...4))) }
    private func coordinates(_ p: SIMD3<Double>) -> String { "X \(mm(p.x))    Y \(mm(p.y))    Z \(mm(p.z))" }

    private func preview() {
        do {
            try result.get().preview(in: document, client: client, revision: revision)
            close()
        } catch { self.error = error.localizedDescription }
    }
}

private struct FastenerSection: View {
    let proposal: FastenerPlacement

    var body: some View {
        Canvas { context, size in
            let p = proposal, head = p.size.socketHead, d = p.size.nominalDiameter
            let outer = max(head.diameter, p.dimensions.washerOD, p.dimensions.nutFlats) * 1.35
            let scale = min(max(0, size.width - 20) / (p.length + head.height), (size.height - 12) / outer)
            let left = (size.width - (p.length + head.height) * scale) / 2
            func block(_ x: Double, _ w: Double, _ height: Double, _ color: Color, _ dy: Double = 0) {
                let rect = CGRect(x: left + x * scale, y: size.height / 2 + (dy - height / 2) * scale,
                                  width: w * scale, height: height * scale)
                context.fill(Path(roundedRect: rect, cornerRadius: min(2, w * scale / 8)), with: .color(color))
            }
            let seat = head.height + p.lift
            let h = (outer - p.seats[0].first.front.diameter) / 2
            for sign in [-1.0, 1.0] {
                block(seat,p.grip,h,.gray.opacity(0.48),sign * (outer - h) / 2)
            }
            if p.washer { block(head.height,p.lift,p.dimensions.washerOD,.orange.opacity(0.85)) }
            if p.nut { block(seat + p.grip,p.dimensions.nutThickness,p.dimensions.nutFlats,.secondary) }
            block(head.height,p.length,d,.accentColor)
            block(0,head.height,head.diameter,.accentColor)
            block(0,head.socketDepth,head.socketAcrossFlats,.black.opacity(0.45))
            let axis = Path { path in
                path.move(to: .init(x: left - 8, y: size.height / 2))
                path.addLine(to: .init(x: size.width - left + 8, y: size.height / 2))
            }
            context.stroke(axis, with: .color(.primary.opacity(0.55)), style: .init(lineWidth: 1, dash: [8, 3, 2, 3]))
        }
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityLabel("Section of proposed fastener through stack")
    }
}
