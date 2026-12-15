import SwiftUI
import MacCadCore
import MacCadSketch

/// A result belongs to one motor draft, one evaluation and one editing session.
/// A draft can be measured before saving it, but only a saved drive can own a rule.
@MainActor struct MotorSpaceReading: MotorCheckReading {
    typealias Object = MacCadMCP.Object
    let map: MotionMap
    let room: MotionCaseInterior?
    let editor: UUID
    let evaluation: UUID
    let revision: UInt64

    struct Rule {
        let index: Int
        let name: String
        let enclosure: CADID
        let gap: Double
    }

    // Only offer to update a simple all-body rule. Leave custom selections,
    // precision overrides and tolerance checks intact.
    static func rules(_ manifest: PartManifest) throws -> [Rule] {
        try MacCadMCP.storedChecks(manifest).enumerated().compactMap { i, item in
            guard item.count == 2, let name = item["name"] as? String,
                  let envelope = item["driveEnvelope"] as? Object,
                  Set(envelope.keys).isSubset(of: ["clearanceMM", "inside"]),
                  let inside = envelope["inside"] as? Object, inside.count == 1,
                  let id: CADID = try MacCadMCP.Arguments(values: inside).optional("enclosureBodyID") else { return nil }
            return Rule(index: i, name: name, enclosure: id, gap: (envelope["clearanceMM"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    static func measure(in document: SceneDocument, motion: MotorDrive.Resolved, caseID: CADID?,
                        gap: Double) async throws -> MotorSpaceReading {
        guard let editor = document.motorEditorID, document.part.rebuildIssues.isEmpty else {
            throw MCPFailure("Open the motor on a fully rebuilt assembly.")
        }
        let part = document.part, revision = part.package.manifest.revision
        let source = MacCadMCP.InspectionSource(part: part, details: [:]) {
            try Task.checkCancellation()
            guard document.motorEditorID == editor, document.part.evaluationID == part.evaluationID,
                  document.part.package.manifest.revision == revision else { throw CancellationError() }
        }
        var values: Object = ["clearanceMM": gap]
        if let caseID { values["inside"] = ["enclosureBodyID": caseID.description] }
        let (_, map) = try await MacCadMCP.measureDriveEnvelope(.init(values: values), source: source,
                                                               geometry: document.geometry, motion: motion)
        let room = caseID == nil ? MotionCaseInterior(part: part, bounds: map.bounds, margin: gap) : nil
        return Self(map: map, room: room, editor: editor, evaluation: part.evaluationID, revision: revision)
    }

    func validate(_ document: SceneDocument) throws {
        let manifest = document.part.package.manifest
        guard document.motorEditorID == editor, document.part.evaluationID == evaluation,
              manifest.revision == revision, case .drive(let motor) = map.path, motor.drive == manifest.motorDrive else {
            throw MCPFailure("Save the drive and measure again.")
        }
    }

    func saved(in document: SceneDocument, name: String) throws -> SavedDesignChecks {
        try validate(document)
        guard let id = map.fit?.space.enclosure else { throw MCPFailure("First measure the drive inside a case.") }
        return try Self.checks(in: document.part.package.manifest, name: name, id: id, gap: map.clearance)
    }

    static func checks(in manifest: PartManifest, name: String, id: CADID, gap: Double, intervals: Int? = nil) throws -> SavedDesignChecks {
        var envelope: Object = ["inside": ["enclosureBodyID": id.description], "clearanceMM": gap]
        envelope["intervals"] = intervals
        let entry: Object = ["name": name.trimmingCharacters(in: .whitespacesAndNewlines), "driveEnvelope": envelope]
        var list = try MacCadMCP.storedChecks(manifest)
        if let rule = try Self.rules(manifest).first(where: { $0.enclosure == id }) {
            list[rule.index] = entry
        } else {
            list.append(entry)
        }
        _ = try DesignRequirements(.init(values: ["requirements": list]))
        return try SavedDesignChecks(json: JSONSerialization.data(withJSONObject: list), in: manifest)
    }
}

struct MotorSpacePanel: View {
    @ObservedObject var document: SceneDocument
    let motion: MotorDrive.Resolved
    @Binding var scan: Task<Void, Never>?
    @State private var caseID: CADID?
    @State private var wall = "4"
    @State private var track = true
    @State private var gap = "1"
    @State private var name = "Motor travel"
    @State private var original: MotorSpaceReading.Rule?
    @State private var result: MotorSpaceReading?
    @State private var image: CGImage?
    @State private var error: String?

    private var stationary: [CADID] {
        let moving = Set(motion.drive.stages.flatMap(\.members))
        return document.part.assembledBodies.map(\.id).filter { !moving.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Group {
                Picker("Case", selection: Binding(get: { caseID }, set: { choose($0) })) {
                    Text("Space needed only").tag(nil as CADID?)
                    Divider()
                    ForEach(stationary, id: \.self) { id in
                        Text(document.bodyDisplayNames.label(for: id, includingVisibility: true)).tag(Optional(id))
                    }
                }
                HStack {
                    Text("Gap (mm)")
                    TextField("Gap (mm)", text: Binding(get: { gap }, set: { gap = $0; clear() }))
                        .textFieldStyle(.roundedBorder).monospacedDigit().onSubmit { measure() }
                    if scan == nil {
                        Button("Measure", systemImage: "ruler", action: measure)
                    }
                }
            }.disabled(scan != nil)
            if scan != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Tracing full drive…")
                    Spacer()
                    Button("Stop") { scan?.cancel(); scan = nil; clear() }
                }
            }
            if let error { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if let result {
                report(result)
            } else if scan == nil {
                Text("Measure every moving part over the full drive. Choose a stationary box with a rectangular cavity to test all six margins.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
        .onAppear {
            let ids = stationary
            let rules = try? MotorSpaceReading.rules(document.part.package.manifest)
            let saved = rules?.first { ids.contains($0.enclosure) }
            choose(saved?.enclosure ?? ids.first { $0 == document.selectedBody })
            if saved != nil || (caseID == nil && motion.drive.stages.flatMap(\.members).count <= 8) { measure() }
        }
    }

    private func choose(_ id: CADID?) {
        clear()
        caseID = id
        original = try? MotorSpaceReading.rules(document.part.package.manifest).first { $0.enclosure == id }
        if let original { gap = NSNumber(value: original.gap).stringValue }
        name = original?.name ?? "Motor travel"
    }

    private func clear() { result = nil; image = nil; error = nil }

    private func measure() {
        guard scan == nil else { return }
        clear()
        guard let value = Double(gap.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")),
              (0...100_000).contains(value) else { error = "Use a gap from 0 to 100000 mm."; return }
        document.pauseMotor()
        scan = Task { @MainActor in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                let reading = try await MotorSpaceReading.measure(in: document, motion: motion, caseID: caseID, gap: value)
                let ids = Set(reading.map.path.members)
                let bodies = document.part.assembledBodies.filter { ids.contains($0.id) }
                let trace = try? await reading.map.trace(bodies)
                try Task.checkCancellation()
                guard document.motorEditorID == reading.editor, document.part.evaluationID == reading.evaluation else { return }
                image = trace
                result = reading
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    @ViewBuilder private func report(_ reading: MotorSpaceReading) -> some View {
        let map = reading.map, size = map.bounds.size
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Space needed").fontWeight(.semibold)
                Spacer()
                Text(map.projection.uppercased() + "  ·  mm").font(.caption).foregroundStyle(.secondary)
            }
            Text([size.x, size.y, size.z].map(StudySheet.number).joined(separator: " × "))
                .font(.body.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 168)
                    .background(Color(red: 0.045, green: 0.084, blue: 0.13), in: RoundedRectangle(cornerRadius: 7))
            }
            if let fit = map.fit {
                margins(fit)
            }
            Text("Includes the gap on every side. Check internal collisions separately.")
                .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal: false, vertical: true)
        }.padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        if let room = reading.room, scan == nil, motion.drive == document.part.package.manifest.motorDrive {
            let thickness = Double(wall.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
            VStack(alignment: .leading, spacing: 7) {
                Label("Open-top case", systemImage: "shippingbox").fontWeight(.semibold)
                Text("Adds room for stationary parts, including hidden bodies.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Wall (mm)")
                    TextField("Wall (mm)", text: $wall).textFieldStyle(.roundedBorder).frame(maxWidth: 60)
                    Spacer(minLength: 0)
                    Toggle("Keep fit check", isOn: $track).fixedSize()
                        .help("Save a full-drive check linked to the new case")
                }
                if let thickness, (0.1...500).contains(thickness) {
                    let outside = room.exterior(wall: thickness)
                    let values = [outside.x, outside.y, outside.z].map(StudySheet.number).joined(separator: " × ")
                    Text("Outside  \(values) mm").font(.callout.monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Button("Preview Case", systemImage: "cube.transparent") {
                    do {
                        guard let thickness, thickness.isFinite else {
                            throw MCPFailure("Enter the wall thickness in millimeters.")
                        }
                        try MacCadMCP(application: application).previewMotorCase(reading, in: document, wall: thickness, track: track)
                    } catch {
                        if document.motorEditorID == nil { document.report(error) }
                        else { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent)
            }.padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        } else if map.fit != nil, scan == nil, motion.drive == document.part.package.manifest.motorDrive {
            TextField("Check name", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Button(original == nil ? "Save Check" : "Update Check", systemImage: "checkmark.seal") {
                    do { try document.saveMotorCheck(reading, name: name) }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
                .disabled(original?.gap == map.clearance && original?.name == name)
                .help("Keep this check in Model → Design Checks and close the motor editor")
                if original != nil { Text("Saved rule").foregroundStyle(.secondary).font(.caption) }
            }
        }
    }

    private func margins(_ fit: MotionFit) -> some View {
        let ok = fit.slack >= 0, outside = fit.sampledSlack < 0
        return VStack(alignment: .leading, spacing: 5) {
            Label(ok ? "Fits throughout" : outside ? "Gap too small" : "Fit uncertain",
                  systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .fontWeight(.semibold).foregroundStyle(ok ? Color.green : outside ? Color.red : Color.orange)
            Text("\(document.bodyDisplayNames.label(for: fit.bodyID))  ·  \(fit.face) limit")
                .lineLimit(1).truncationMode(.middle)
            Grid(horizontalSpacing: 10, verticalSpacing: 2) {
                GridRow { Text("Spare mm"); Text("− side"); Text("+ side") }.foregroundStyle(.secondary)
                ForEach(0..<3, id: \.self) { axis in
                    GridRow {
                        Text(["X","Y","Z"][axis])
                        ForEach(0..<2, id: \.self) { side in
                            let i = 2 * axis + side
                            Text(StudySheet.number(fit.margins[i]))
                                .foregroundStyle(fit.measuredMargins[i] < 0 ? Color.red : fit.margins[i] < 0 ? Color.orange : Color.primary)
                                .fontWeight(fit.margins[i] == fit.slack ? .bold : .regular)
                        }
                    }
                }
            }.font(.caption.monospacedDigit()).frame(maxWidth: .infinity)
        }
    }
}
