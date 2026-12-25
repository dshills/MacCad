import MacCadCore
import MacCadSketch
import SwiftUI

struct BodyGroupMovePanel: View {
    struct Request: Identifiable {
        struct Choice: Identifiable {
            let version: BodyVersion
            let name: String
            let issue: String?
            var id: CADID { version.bodyId }
        }

        let id = UUID()
        let choices: [Choice]
        let suggested: Set<CADID>
        let revision: UInt64
        let unit: LengthUnit

        @MainActor init(document: SceneDocument) {
            let restricted = document.part.bodyGroupMoveRestrictedIDs, names = document.bodyDisplayNames
            choices = document.part.bodies.map { body in
                Choice(version: body.version, name: names.label(for: body.id, includingVisibility: true),
                       issue: document.bodyGroupMoveIssue(for: body.id, restricted: restricted))
            }
            let selected = Set(document.focusedBodies.map(\.id) + document.picks.map(\.version.bodyId))
            suggested = selected.intersection(choices.lazy.filter { $0.issue == nil }.map(\.id))
            revision = document.part.package.manifest.revision
            unit = document.unit
        }
    }

    struct Submission {
        let targets: [BodyVersion]
        let transform: RigidTransform
        let revision: UInt64
    }

    private enum Pivot: String, CaseIterable {
        case origin = "World Origin", custom = "World Point"
    }

    private static let axes = ["X", "Y", "Z"]
    let request: Request
    let finish: (Submission?) -> Void
    @State private var selected: Set<CADID>
    @State private var query = ""
    @State private var pivot = Pivot.origin
    @State private var translation = ["0", "0", "0"]
    @State private var rotation = ["0", "0", "0"]
    @State private var point = ["0", "0", "0"]

    init(request: Request, finish: @escaping (Submission?) -> Void) {
        self.request = request
        self.finish = finish
        _selected = State(initialValue: request.suggested)
    }

    var body: some View {
        let result = Result {
            try Self.readTransform(translation: translation, rotation: rotation, pivot: pivot == .custom ? point : nil, unit: request.unit)
        }
        let targets = request.choices.filter { selected.contains($0.id) }.map(\.version)
        let transform = try? result.get()
        let hasMove = transform.map { $0.translation != .zero || $0.rotation != .zero } ?? false

        VStack(alignment: .leading, spacing: 14) {
            Text("Move Bodies").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            bodies
            Divider()
            enumPicker("Rotation Pivot", selection: $pivot)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                GridRow {
                    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                    ForEach(Self.axes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
                axisFields("Translation (\(request.unit.rawValue))", field: "Translation", values: $translation)
                axisFields("Rotation (°)", field: "Rotation", values: $rotation)
                if pivot == .custom {
                    axisFields("Pivot (\(request.unit.rawValue))", field: "Pivot", values: $point)
                }
            }
            if case .failure(let error) = result {
                ErrorBanner(message: error.localizedDescription)
            } else if targets.count < 2 {
                Text("Choose at least two bodies.").font(.caption).foregroundStyle(.secondary)
            } else if !hasMove {
                Text("Enter a translation or rotation.").font(.caption).foregroundStyle(.secondary)
            }
            InspectorFooter(cancel: { finish(nil) }, primaryTitle: "Preview", primaryDisabled: targets.count < 2 || !hasMove) {
                guard targets.count >= 2, hasMove, let transform else { return }
                finish(Submission(targets: targets, transform: transform, revision: request.revision))
            }
            .accessibilityIdentifier("move-bodies-actions")
        }
        .padding(22)
        .frame(width: 490)
        .accessibilityIdentifier("move-bodies-panel")
    }

    private var bodies: some View {
        let filter = NavigatorFilter(query)
        let choices = request.choices.filter { filter.matches($0.name) }
        let selectable = Set(choices.filter { $0.issue == nil }.map(\.id))
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Bodies").font(.headline)
                Text("\(selected.count) selected").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("move-bodies-count")
                Spacer()
                Button(filter.isActive ? "Select Shown" : "Select All") { selected.formUnion(selectable) }
                    .disabled(selectable.isSubset(of: selected))
                Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
            }
            if request.choices.count > 6 {
                TextField("Filter bodies", text: $query).accessibilityIdentifier("move-bodies-filter")
            }
            if choices.isEmpty {
                Text("No matching bodies").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(choices) { choice in
                            VStack(alignment: .leading, spacing: 2) {
                                Toggle(choice.name, isOn: Binding(get: { selected.contains(choice.id) }, set: { include in
                                    if include { selected.insert(choice.id) } else { selected.remove(choice.id) }
                                }))
                                .toggleStyle(.checkbox).disabled(choice.issue != nil)
                                .accessibilityIdentifier("move-bodies-pick-\(choice.id)")
                                if let issue = choice.issue {
                                    Text(issue).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true).padding(.leading, 19)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 155)
            }
        }
    }

    private func axisFields(_ title: String, field: String, values: Binding<[String]>) -> some View {
        GridRow {
            Text(title)
            ForEach(Self.axes.indices, id: \.self) { index in
                let axis = Self.axes[index]
                TextField("\(field) \(axis)", text: values[index])
                    .labelsHidden().font(.body.monospacedDigit())
                    .accessibilityIdentifier("move-bodies-\(field.lowercased())-\(axis.lowercased())")
            }
        }
    }

    static func readTransform(translation: [String], rotation: [String], pivot: [String]?, unit: LengthUnit) throws -> RigidTransform {
        func read(_ inputs: [String], field: String, kind: ParameterKind, range: ClosedRange<Double>) throws -> SIMD3<Double> {
            guard inputs.count == axes.count else { throw SketchError.invalid("Enter all three \(field.lowercased()) values.") }
            let values = try inputs.enumerated().map { index, text in
                let value: Double
                do {
                    value = kind == .angle ? try Dimensions.angle(text) : try Dimensions.length(text, unit: unit)
                } catch {
                    throw SketchError.invalid("Check \(field.lowercased()) \(axes[index]). \(error.localizedDescription)")
                }
                guard range.contains(value) else {
                    let limit = kind == .angle ? "−360° to 360°" : "−100,000 to 100,000 mm"
                    throw SketchError.invalid("Enter \(field.lowercased()) \(axes[index]) from \(limit).")
                }
                return value
            }
            return SIMD3(values[0], values[1], values[2])
        }
        let angles = try read(rotation, field: "Rotation", kind: .angle, range: (-2 * .pi)...(2 * .pi))
        let displacement = try read(translation, field: "Translation", kind: .length, range: RigidTransform.pivotRange)
        let sharedPivot = try pivot.map { RigidTransform.Pivot.custom(try read($0, field: "Pivot", kind: .length, range: RigidTransform.pivotRange)) }
        return RigidTransform(rotation: angles, translation: displacement, pivot: sharedPivot)
    }
}
