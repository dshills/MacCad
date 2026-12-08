import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportSTEP: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            actions
            Divider()
            HSplitView {
                navigator.frame(minWidth: 145, idealWidth: 175)
                ZStack(alignment: .bottomLeading) {
                    MetalViewport(document: document)
                    if document.isWorking || document.isExporting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(document.isWorking ? "Preparing geometry…" : "Writing STEP…")
                            if document.isWorking {
                                Button("Cancel", action: document.cancelLoad)
                            }
                        }
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(14)
                    }
                }
                .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                inspector.frame(minWidth: 188, idealWidth: 212)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button { document.showBox() } label: { Label("Box", systemImage: "cube") }
                .disabled(document.isWorking || document.isExporting)
            Button(action: openSTEP) { Label("Open STEP", systemImage: "folder") }
            Button(action: exportSTEP) { Label("Export STEP", systemImage: "square.and.arrow.up") }
                .disabled(document.entry == nil || document.isWorking || document.isExporting)
            Spacer()
            Picker("Projection", selection: $document.camera.projection) {
                ForEach(Camera.Projection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .accessibilityLabel("Projection")
            Button(action: document.fit) { Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right") }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    private var navigator: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bodies").font(.headline)
            if let entry = document.entry {
                Label(entry.name, systemImage: "cube.fill")
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .accessibilityIdentifier("displayed-body")
            } else {
                Text("No bodies").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Geometry").font(.headline)
            if let properties = document.entry?.scene.properties {
                let size = properties.maximum - properties.minimum
                LabeledContent("Solids", value: properties.solidCount.formatted())
                LabeledContent("Volume", value: "\(properties.volume.formatted(.number.precision(.fractionLength(0...3)))) mm³")
                    .accessibilityIdentifier("solid-volume")
                Divider()
                LabeledContent("Width", value: millimeters(size.x))
                LabeledContent("Depth", value: millimeters(size.y))
                LabeledContent("Height", value: millimeters(size.z))
            }
            if let error = document.error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if let exportedName = document.exportedName {
                Label("Exported \(exportedName)", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("OCCT \(document.geometry.version)").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private func millimeters(_ number: Double) -> String {
        "\(number.formatted(.number.precision(.fractionLength(0...3)))) mm"
    }
}
