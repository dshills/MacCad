import MacCadCore
import MacCadSketch
import SwiftUI

struct ExplodedViewEditor: View {
    private enum Direction: String, CaseIterable {
        case positiveX = "+X", negativeX = "−X", positiveY = "+Y", negativeY = "−Y"
        case positiveZ = "+Z", negativeZ = "−Z", custom = "Custom"

        var vector: SIMD3<Double>? {
            switch self {
            case .positiveX: SIMD3(1, 0, 0)
            case .negativeX: SIMD3(-1, 0, 0)
            case .positiveY: SIMD3(0, 1, 0)
            case .negativeY: SIMD3(0, -1, 0)
            case .positiveZ: SIMD3(0, 0, 1)
            case .negativeZ: SIMD3(0, 0, -1)
            case .custom: nil
            }
        }
    }

    private struct GroupDraft: Identifiable, Equatable {
        let id: CADID
        var name: String
        var members: [CADID]
        var direction: Direction
        var directionText: [String]
        var distance: String
        private let saved: ExplodedViewLayout.Group?
        private let savedDirectionText: [String]
        private let savedDistance: String

        init(name: String, members: [CADID]) {
            id = CADID(); self.name = name; self.members = members
            direction = .positiveZ; directionText = ["0", "0", "1"]; distance = "0"
            saved = nil; savedDirectionText = []; savedDistance = ""
        }

        init(_ group: ExplodedViewLayout.Group, unit: LengthUnit) {
            id = group.id; name = group.name; members = group.bodyIDs
            direction = Direction.allCases.first { $0.vector == group.direction } ?? .custom
            func format(_ value: Double) -> String { Dimensions.formatMeasurement(value, fractionDigits: 12, grouped: false) }
            directionText = (0..<3).map { format(group.direction[$0]) }
            distance = format(group.distance / unit.multiplier)
            saved = group; savedDirectionText = directionText; savedDistance = distance
        }

        func settings(unit: LengthUnit) throws -> ExplodedViewLayout.Group {
            guard !members.isEmpty else { throw SketchError.invalid("Choose at least one body for \(name).") }
            let vector: SIMD3<Double>
            if let axis = direction.vector { vector = axis }
            else if let saved, directionText == savedDirectionText { vector = saved.direction }
            else {
                let components = try directionText.map {
                    try Dimensions.evaluateFormula($0, kind: .number, unit: unit) { parameter in
                        throw SketchError.invalid("Enter a numeric direction instead of \(parameter).")
                    }.value
                }
                vector = SIMD3(components[0], components[1], components[2])
            }
            let amount = try (saved.flatMap { distance == savedDistance ? $0.distance : nil }
                              ?? Dimensions.length(distance, unit: unit))
            return try .init(id: id, name: name, bodyIDs: members, direction: vector, distance: amount)
        }
    }

    @ObservedObject var document: SceneDocument
    let openDrawing: () -> Void
    @State private var groups: [GroupDraft]
    @State private var selectedID: CADID?
    @State private var filter = ""
    @State private var showsBodies = true

    init(document: SceneDocument, openDrawing: @escaping () -> Void) {
        self.document = document
        self.openDrawing = openDrawing
        let initial = document.explodedDraftLayout?.groups.map { GroupDraft($0, unit: document.unit) } ?? []
        _groups = State(initialValue: initial)
        _selectedID = State(initialValue: initial.first?.id)
    }

    private var candidate: Result<ExplodedViewLayout?, Error> {
        Result {
            guard !groups.isEmpty else { return nil }
            let layout = try ExplodedViewLayout(groups: groups.map { try $0.settings(unit: document.unit) })
            try document.validateExplodedPlacement(layout)
            return layout
        }
    }

    var body: some View {
        let current = candidate
        let isValid = if case .success = current { true } else { false }
        let isSaved = if case .success(let layout) = current { layout == document.part.package.manifest.explodedView } else { false }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Exploded View").font(.headline)
            viewPicker
            if document.isShowingExplodedView && !groups.isEmpty {
                HStack {
                    Button {
                        if document.explosionPlaying { document.stopExplosion() }
                        else { document.playExplosion() }
                    } label: {
                        Label(document.explosionPlaying ? "Pause" : "Play",
                              systemImage: document.explosionPlaying ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel(document.explosionPlaying ? "Pause explosion" : "Play explosion")
                    Slider(value: Binding(get: { document.explodedFraction }, set: { document.scrubExplosion($0) }), in: 0...1)
                        .accessibilityLabel("Explosion progress")
                    Text(document.explodedFraction, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
                }
                .help("Preview the movement. Drawings and saved layouts use the full distances.")
            }
            HStack {
                Picker("Group", selection: $selectedID) {
                    if groups.isEmpty { Text("No groups").tag(nil as CADID?) }
                    ForEach(groups) { group in
                        Text(group.name.isEmpty ? "Unnamed Group" : group.name).tag(Optional(group.id))
                    }
                }
                Button(action: addGroup) { Image(systemName: "plus") }
                    .accessibilityLabel("Add Group").help("Add Group")
                    .disabled(groups.count >= ExplodedViewLayout.maximumGroups)
                Button(action: removeGroup) { Image(systemName: "minus") }
                    .accessibilityLabel("Remove Group").help("Remove Group").disabled(selectedID == nil)
            }
            if let index = groups.firstIndex(where: { $0.id == selectedID }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        groupFields($groups[index])
                        bodyChecklist(at: index)
                    }.padding(.vertical, 2)
                }
            } else {
                Text("Add a group to move one or more bodies together.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if case .failure(let failure) = current {
                ErrorBanner(message: failure.localizedDescription).font(.caption)
            } else if let error = document.error {
                ErrorBanner(message: error).font(.caption)
            }
            HStack {
                Button("Close", action: document.closeExplodedEditor)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Drawing…", action: openDrawing)
                    .disabled(!isSaved || !document.canShowExplodedDrawing)
                Button("Save Layout") {
                    if case .success(let layout) = current { document.saveExplodedView(layout) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!isValid || isSaved || document.saving)
            }.controlSize(.small)
        }
        .padding(14)
        .onChange(of: groups, initial: true) { _, _ in
            if case .success(let layout) = candidate { document.updateExplodedDraft(layout) }
            else { document.invalidateExplodedPreview() }
        }
        .onChange(of: selectedID) { _, _ in filter = "" }
    }

    private var viewPicker: some View {
        Picker("Presentation", selection: Binding(get: { document.isShowingExplodedView }, set: { @MainActor in document.showExplodedView($0) })) {
            Text("Assembled").tag(false)
            Text("Exploded").tag(true)
        }.pickerStyle(.segmented).labelsHidden()
    }

    private func groupFields(_ group: Binding<GroupDraft>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Name") {
                TextField("Group name", text: group.name).labelsHidden().accessibilityLabel("Group name")
                    .frame(maxWidth: 180)
            }
            enumPicker("Direction", selection: group.direction)
            if group.wrappedValue.direction == .custom {
                HStack {
                    ForEach(0..<3) { axis in
                        let label = ["X", "Y", "Z"][axis]
                        TextField(label, text: group.directionText[axis]).accessibilityLabel("Direction \(label)")
                    }
                }
            }
            LabeledContent("Distance (\(document.unit.rawValue))") {
                TextField("Distance", text: group.distance).labelsHidden().accessibilityLabel("Explosion distance")
                    .frame(maxWidth: 125)
            }
        }
    }

    private func addGroup() {
        let taken = Set(groups.flatMap(\.members)), names = Set(groups.map(\.name))
        let body = document.selectedBody.flatMap { taken.contains($0) ? nil : $0 }
        var suffix = groups.count + 1
        while names.contains("Group \(suffix)") { suffix += 1 }
        let group = GroupDraft(name: "Group \(suffix)", members: body.map { [$0] } ?? [])
        groups.append(group); selectedID = group.id; showsBodies = true
    }

    private func removeGroup() {
        guard let index = groups.firstIndex(where: { $0.id == selectedID }) else { return }
        groups.remove(at: index)
        selectedID = groups.isEmpty ? nil : groups[min(index, groups.count - 1)].id
    }

    private func bodyChecklist(at index: Int) -> some View {
        let group = groups[index], present = Set(document.part.active.keys), names = document.bodyDisplayNames
        let owners = Dictionary(uniqueKeysWithValues: groups.filter { $0.id != group.id }.flatMap { g in
            g.members.map { ($0, g.name) }
        })
        let query = NavigatorFilter(filter)
        let shown = document.part.package.manifest.bodies.filter { record in
            present.contains(record.id) && query.matches(record.name, names.label(for: record.id))
        }
        let assignable = shown.filter { owners[$0.id] == nil }.map(\.id)
        let missing = group.members.filter { !present.contains($0) }
        return DisclosureGroup("Bodies (\(group.members.count))", isExpanded: $showsBodies) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Filter bodies", text: $filter).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Add Shown") {
                        let additions = assignable.filter { !groups[index].members.contains($0) }
                        groups[index].members.append(contentsOf: additions)
                    }.disabled(assignable.allSatisfy(group.members.contains))
                    Button("Remove Shown") {
                        groups[index].members.removeAll(where: assignable.contains)
                    }.disabled(!assignable.contains(where: group.members.contains))
                }.controlSize(.small)
                LazyVStack(alignment: .leading, spacing: 4) {
                    if shown.isEmpty { Text("No matching bodies").font(.caption).foregroundStyle(.secondary) }
                    ForEach(shown, id: \.id) { record in
                        let label = names.label(for: record.id, includingVisibility: true)
                        Toggle(label, isOn: membership(record.id, in: index))
                            .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
                            .disabled(owners[record.id] != nil)
                            .help(owners[record.id].map { "Already in \($0)" } ?? label)
                    }
                    ForEach(missing, id: \.self) { id in
                        Toggle("Unavailable · \(names.label(for: id))", isOn: membership(id, in: index))
                            .toggleStyle(.checkbox)
                            .help("Uncheck to remove this missing body from the group.")
                    }
                }
            }.padding(.top, 6)
        }
    }

    private func membership(_ body: CADID, in index: Int) -> Binding<Bool> {
        Binding(get: { groups[index].members.contains(body) }, set: { included in
            let exists = groups[index].members.contains(body)
            if included && !exists { groups[index].members.append(body) }
            else if !included && exists { groups[index].members.removeAll { $0 == body } }
        })
    }
}
