import SwiftUI

struct StudioPanel: View {
    @ObservedObject var document: SceneDocument
    let export: () -> Void
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { expanded.toggle() } label: {
                    Label("Photo Studio", systemImage: expanded ? "chevron.down" : "chevron.right")
                        .font(.headline)
                }
                .buttonStyle(.plain)
                .accessibilityHint(expanded ? "Collapse Studio controls" : "Expand Studio controls")
                Spacer(minLength: 10)
                Button("Model", systemImage: "cube", action: document.toggleStudio)
                    .help("Return to the modeling view")
            }
            if expanded {
                VStack(spacing: 7) {
                    enumPicker("Lighting", selection: $document.studioSettings.lightRig)
                    enumPicker("Finish", selection: $document.studioSettings.finish)
                    enumPicker("Backdrop", selection: $document.studioSettings.backdrop)
                }
                slider("Light Rotation", value: $document.studioSettings.lightRotation,
                       in: StudioSettings.lightRotationRange, step: 5, suffix: "°", fractionalDigits: 0)
                slider("Softbox Reflections", value: $document.studioSettings.reflections,
                       in: StudioSettings.reflectionsRange, step: 5, suffix: "%", fractionalDigits: 0)
                    .help("Adjust the broad light reflections in the Studio preview and exported PNG.")
                slider("Exposure", value: $document.studioSettings.exposure,
                       in: StudioSettings.exposureRange, step: 0.1, suffix: " EV", fractionalDigits: 1)
                HStack(spacing: 5) {
                    composition("Hero", orientation: .isometric)
                    composition("Top", orientation: .top)
                    composition("Front", orientation: .front)
                    composition("Right", orientation: .right)
                    Button("Fit", action: document.fit)
                }
                Toggle("Show Model Edges", isOn: $document.studioSettings.showsModelEdges)
                    .toggleStyle(.checkbox)
                Toggle("Ground Shadow", isOn: $document.studioSettings.showsGroundShadow)
                    .toggleStyle(.checkbox)
                    .help("Cast a soft shadow beneath the visible solids in Studio and in the exported PNG.")
                Toggle("Ambient Occlusion", isOn: $document.studioSettings.showsAmbientOcclusion)
                    .toggleStyle(.checkbox)
                    .help("Shade recesses and close surfaces after the camera settles. Studio PNGs include this detail.")
                Toggle("Transparent PNG", isOn: $document.studioSettings.transparentPNG)
                    .toggleStyle(.checkbox)
                    .help("Export without the backdrop. The viewport keeps its Studio backdrop.")
                Divider()
                Button("Export Studio PNG…", systemImage: "square.and.arrow.up", action: export)
                    .buttonStyle(.borderedProminent)
                    .disabled(!document.canExportImage(.studio))
            }
        }
        .controlSize(.small)
        .padding(12)
        .frame(width: 276)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
    }

    private func composition(_ title: String, orientation: Camera.Orientation) -> some View {
        Button(title) { document.composeStudio(orientation) }
    }

    private func slider(_ name: String, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
                        suffix: String, fractionalDigits: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(value.wrappedValue.formatted(.number.precision(.fractionLength(fractionalDigits))) + suffix)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step) { Text(name) }.labelsHidden().accessibilityLabel(name)
        }
    }

    private func enumPicker<T: CaseIterable & Hashable>(_ name: String, selection: Binding<T>) -> some View
        where T.AllCases: RandomAccessCollection, T: StudioChoice {
        Picker(name, selection: selection) {
            ForEach(T.allCases, id: \.self) { option in Text(option.title).tag(option) }
        }
    }
}

private protocol StudioChoice { var title: String { get } }
extension StudioSettings.LightRig: StudioChoice {}
extension StudioSettings.Finish: StudioChoice {}
extension StudioSettings.Backdrop: StudioChoice {}
