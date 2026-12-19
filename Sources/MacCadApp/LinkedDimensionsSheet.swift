import MacCadCore
import MacCadSketch
import SwiftUI

private extension AssemblyDimension.Measure {
    var title: String {
        switch self {
        case .size: "Size"
        case .minimum: "Minimum position"
        case .center: "Center position"
        case .maximum: "Maximum position"
        case .span: "Overall span"
        case .gap: "Signed gap"
        case .pitch: "Center spacing"
        case .offset: "Center offset A → B"
        case .radialPitch: "Center spacing in plane"
        }
    }
}

extension SceneDocument {
    var canLinkDimensions: Bool { canReviewDesign && part.package.manifest.parameters?.isEmpty == false }
}

@MainActor
struct LinkedDimensionsSheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
    @State private var target = ""
    @State private var handle = ""
    @State private var driver = ""
    @State private var useGeometry = false
    @State private var measure = AssemblyDimension.Measure.size
    @State private var axis = AssemblyDimension.Axis.x
    @State private var firstBody: CADID?
    @State private var secondBody: CADID?
    @State private var factor = "1"
    @State private var offset = "0"
    @State private var error: String?
    @State private var usage: [String: ParameterUsage] = [:]

    private var manifest: PartManifest { document.part.package.manifest }
    private var peers: [DocumentWindow] {
        client.application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId != manifest.documentId }
    }
    private var peer: DocumentWindow? { peers.first { $0.automationID == handle } }
    private var reference: PartManifest? { peer?.sceneDocument.part.package.manifest }
    private var link: DimensionLink? { manifest.parameterIdentity(named: target).flatMap { manifest.dimensionLink(for: $0) } }
    private var kind: ParameterKind? { manifest.parameters?.first { $0.name == target }?.kind }
    private var unit: String { kind == .length ? " mm" : kind == .angle ? "°" : "" }
    private var choices: [DocumentParameter] { (reference?.parameters ?? []).filter { $0.kind == kind } }
    private var inputs: (Double, Double)? {
        func parse(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
        }
        guard let a = parse(factor), a.isFinite, a != 0, let b = parse(offset), b.isFinite else { return nil }
        return (a, b)
    }

    private var geometry: AssemblyDimension? {
        guard useGeometry, let firstBody else { return nil }
        return try? AssemblyDimension(body: firstBody, other: measure.needsPair ? secondBody : nil,
                                      measure: measure, axis: axis)
    }

    private var sourceValue: Double? {
        if useGeometry {
            guard let part = peer?.sceneDocument.part else { return nil }
            return try? geometry?.value(in: part)
        }
        guard let value = try? reference?.parameterValues()[driver] else { return nil }
        return DimensionLink.display(value)
    }

    private var proposed: Double? {
        guard let (factor, offset) = inputs, let sourceValue else { return nil }
        let value = sourceValue * factor + offset
        return value.isFinite ? value : nil
    }

    private func display(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(0...6))) + unit } ?? "—"
    }

    private func isLinked(_ p: DocumentParameter) -> Bool {
        manifest.parameterIdentity(named: p.name).flatMap { manifest.dimensionLink(for: $0) } != nil
    }
    private func isFree(_ p: DocumentParameter) -> Bool {
        !manifest.isParameterLocked(p.name) && (try? p.formula.references().isEmpty) == true
    }

    private func choose(_ name: String) {
        target = name; error = nil
        let saved = link
        let matching = peers.filter { $0.sceneDocument.part.package.manifest.documentId == saved?.sourceDocumentID }
        handle = saved == nil ? (peers.first?.automationID ?? "") : matching.count == 1 ? matching[0].automationID : ""
        restoreSource()
        let fmt = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.significantDigits(1...15))
        factor = (saved?.factor ?? 1).formatted(fmt); offset = (saved?.offset ?? 0).formatted(fmt)
    }

    private func restoreSource() {
        let saved = reference?.documentId == link?.sourceDocumentID ? link : nil
        driver = saved?.sourceParameterID.flatMap { reference?.parameterName(for: $0) } ?? ""
        useGeometry = kind == .length && (saved?.geometry != nil || (saved == nil && choices.isEmpty))
        measure = saved?.geometry?.measure ?? .size
        axis = saved?.geometry?.axis ?? .x
        firstBody = saved?.geometry?.body ?? peer?.sceneDocument.selectedBody
        secondBody = saved?.geometry?.other
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "link").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Linked Dimensions").font(.title2.bold())
                    Text("Drive a dimension from a parameter or assembled bodies in another open design.").foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(18)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                    ForEach([true, false], id: \.self) { linked in
                        let rows = (manifest.parameters ?? []).filter { isLinked($0) == linked && (linked || isFree($0)) }
                        if !rows.isEmpty {
                            Text(linked ? "Linked" : "Available dimensions").font(.callout.weight(.medium))
                                .foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 10)
                            ForEach(rows) { p in
                                Button { choose(p.name) } label: {
                                    HStack {
                                        Image(systemName: linked ? "link" : "ruler").frame(width: 19).foregroundStyle(.secondary)
                                        Text(p.name).lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(8).contentShape(Rectangle())
                                    .background(Color.accentColor.opacity(p.name == target ? 0.22 : 0), in: RoundedRectangle(cornerRadius: 7))
                                }.buttonStyle(.plain).help(p.name).accessibilityAddTraits(p.name == target ? .isSelected : [])
                            }
                        }
                    }
                    }.padding(10)
                }.frame(width: 225).background(.quaternary.opacity(0.35))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        diagram
                        controls
                        if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack(spacing: 12) {
                if link != nil {
                    Button("Detach…") { preview("detach") }.help("Preview keeping the accepted value without the link.")
                    if reference?.documentId == link?.sourceDocumentID {
                        Button("Refresh All from Source") { preview("refresh") }
                    }
                }
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button(link == nil ? "Preview Link" : "Preview Change") { preview(link == nil ? "link" : "relink") }
                    .disabled(proposed == nil || target.isEmpty).keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            usage = (try? manifest.parameterUsage()) ?? [:]
            if let p = manifest.parameters?.first(where: isLinked) ?? manifest.parameters?.first(where: isFree) { choose(p.name) }
        }
    }

    private var diagram: some View {
        let current = try? manifest.parameterValues()[target]
        let uses = usage[target]?.features ?? []
        return VStack(alignment: .leading, spacing: 13) {
            Text(target.isEmpty ? "Choose a dimension" : target).font(.headline)
            HStack(spacing: 24) {
                metric("CURRENT", display(current.map(DimensionLink.display)), .white)
                Image(systemName: "arrow.right").font(.title2).foregroundStyle(.white.opacity(0.55))
                metric("PROPOSED", display(proposed), Color(red: 1, green: 0.76, blue: 0.38))
            }
            Divider().overlay(.white.opacity(0.2))
            Label("\(uses.count) dependent features", systemImage: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(Color(red: 0.55, green: 0.86, blue: 0.98))
            if !uses.isEmpty {
                Text(uses.prefix(4).map(\.name).joined(separator: "  ·  ") + (uses.count > 4 ? "  +\(uses.count - 4)" : ""))
                    .lineLimit(2).foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(18).foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.10, green: 0.21, blue: 0.31),Color(red: 0.03, green: 0.07, blue: 0.12)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 13))
    }

    private func metric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption.weight(.semibold)).tracking(1.2).foregroundStyle(.white.opacity(0.65))
            Text(value).font(.title.weight(.medium)).monospacedDigit().foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let link {
                let title = link.geometry.map { "\($0.measure.title) · \($0.axis.rawValue.uppercased())" } ?? link.sourceName
                Label("Last accepted   \(title)   ·   \(display(link.sourceValue))", systemImage: "link")
                if peer == nil { Text("Open the original source or select a replacement. This copy keeps its last accepted value.").foregroundStyle(.secondary) }
                else if reference?.documentId == link.sourceDocumentID, let part = peer?.sceneDocument.part,
                        (try? link.refreshed(from: part)) == nil {
                    Text("Source unavailable. Rebuild the source or choose a replacement.").foregroundStyle(.orange)
                }
            }
            if peers.isEmpty {
                Text("Open a second design to reference its dimensions or geometry.").foregroundStyle(.secondary)
            } else {
                Picker("Source design", selection: $handle) {
                    Text("Choose design").tag("")
                    ForEach(peers, id: \.automationID) { window in
                        Text(window.sceneDocument.url?.deletingPathExtension().lastPathComponent ?? window.window?.title ?? "Untitled").tag(window.automationID)
                    }
                }.onChange(of: handle) { _, _ in restoreSource() }
                if kind == .length {
                    Picker("Reference", selection: $useGeometry) {
                        Text("Parameter").tag(false)
                        Text("Assembly geometry").tag(true)
                    }.pickerStyle(.segmented)
                }
                if useGeometry {
                    if let source = peer?.sceneDocument { geometryControls(source) }
                } else {
                    Picker("Dimension", selection: $driver) {
                        Text("Choose dimension").tag("")
                        ForEach(choices) { p in Text(p.name).tag(p.name) }
                    }
                }
                HStack {
                    Text("Multiply by")
                    TextField("1", text: $factor).frame(width: 78)
                    Text("Then add")
                    TextField("0", text: $offset).frame(width: 78)
                    Text(unit)
                }
                Text("Refresh links here after editing the source. Detaching keeps the last accepted size.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func geometryControls(_ source: SceneDocument) -> some View {
        let ids = source.part.assembledBodies.map(\.id)
        let labels = source.bodyDisplayNames
        func chooser(_ title: String, _ selection: Binding<CADID?>) -> some View {
            Picker(title, selection: selection) {
                Text("Choose body").tag(CADID?.none)
                if let id = selection.wrappedValue, !ids.contains(id) {
                    Text("Missing body").tag(Optional(id))
                }
                ForEach(ids, id: \.self) { id in
                    Text(labels.label(for: id, includingVisibility: true)).tag(Optional(id))
                }
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Measure", selection: $measure) {
                    ForEach(AssemblyDimension.Measure.allCases, id: \.self) { m in Text(m.title).tag(m) }
                }
                Picker(measure == .radialPitch ? "Normal" : "Axis", selection: $axis) {
                    ForEach(AssemblyDimension.Axis.allCases, id: \.self) { a in Text(a.rawValue.uppercased()).tag(a) }
                }.pickerStyle(.segmented).fixedSize()
            }
            chooser(measure.needsPair ? "Body A" : "Body", $firstBody)
            if measure.needsPair { chooser("Body B", $secondBody) }
            if measure.needsPair, firstBody != nil, firstBody == secondBody {
                Text("Choose two different bodies.").foregroundStyle(.orange)
            }
            HStack {
                Label("Measured", systemImage: "ruler").foregroundStyle(.secondary)
                Text(display(sourceValue)).monospacedDigit().fontWeight(.medium)
            }
            Text(measure == .gap
                 ? "Gap between projected bounds. A negative value means the intervals overlap."
                 : "Uses world-aligned bounds at the saved assembly position, including hidden bodies.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    private func preview(_ action: String) {
        var command: MacCadMCP.Object = ["action": action, "revision": manifest.revision]
        if action == "detach" {
            command["targets"] = [target]
        } else if let peer {
            command["source"] = ["document": handle, "revision": peer.sceneDocument.part.package.manifest.revision] as MacCadMCP.Object
            if action != "refresh", let (a,b) = inputs {
                var binding: MacCadMCP.Object = ["target": target, "factor": a, "offset": b]
                if useGeometry {
                    guard let geometry, let encoded = try? client.json(geometry) else { return }
                    binding["geometry"] = encoded
                } else { binding["source"] = driver }
                command["bindings"] = [binding]
            }
        }
        do {
            let report = try client.editDimensionLinks(.init(values: command), in: document)
            if report["status"] as? String == "unchanged" { error = "The selected dimensions are already current." }
            else { close() }
        } catch { self.error = error.localizedDescription }
    }
}
