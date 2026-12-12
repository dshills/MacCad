import MacCadCore
import SwiftUI
import simd

struct FaceReferenceInspector: View {
    @ObservedObject var document: SceneDocument
    let repair: FaceReferenceRepair
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let names = document.bodyDisplayNames
        VStack(alignment: .leading, spacing: 12) {
            Label("Replace Support Face", systemImage: "link").font(.headline)
            Text(repair.name).font(.subheadline).foregroundStyle(.secondary)
            Text("Choose a support from before this feature. The existing dimensions stay with the feature.")
                .font(.caption).foregroundStyle(.secondary)
            if let frame = repair.originalFrame { planeRow("Saved plane", frame: frame) }
            if let preview = repair.preview {
                Label("Repair preview ready", systemImage: "checkmark.circle").font(.callout)
                LabeledContent("Solids in rebuilt model", value: preview.result.active.count.formatted()).font(.caption)
                Button("Back to References", systemImage: "arrow.uturn.backward", action: document.showFaceRepairInputs)
            } else if repair.bodies.isEmpty && !repair.allowsDatum {
                Label("No earlier body has a selectable planar face.", systemImage: "exclamationmark.triangle").font(.callout)
            } else {
                Picker("Support", selection: Binding(get: { repair.support }, set: { document.selectReplacementSupport($0) })) {
                    Text("Choose a support").tag(nil as FaceReferenceRepair.Support?)
                    ForEach(repair.bodies, id: \.version) { body in
                        Text(names.label(for: body.id, includingVisibility: true))
                            .tag(Optional(FaceReferenceRepair.Support.body(body.version)))
                    }
                    if repair.allowsDatum {
                        ForEach(DatumPlane.allCases, id: \.self) { plane in
                            Text("\(plane.rawValue) Datum").tag(Optional(FaceReferenceRepair.Support.datum(plane)))
                        }
                    }
                }
                if let mesh = repair.body?.scene.mesh {
                    PlanarFacePicker(title: "Planar Face",
                                     selection: Binding(get: { repair.faceKey }, set: { document.selectReplacementFace($0) }),
                                     mesh: mesh, showsUnavailable: false)
                    Text("You can also click a planar face in the viewport.").font(.caption).foregroundStyle(.secondary)
                }
                if let face = repair.faceDetails {
                    faceDetails(face)
                } else if case .datum? = repair.support, let frame = repair.frame {
                    planeRow("Replacement plane", frame: frame)
                } else if repair.faceKey != nil, document.isWorking {
                    ProgressView("Reading face…").controlSize(.small)
                }
            }
            if let overlay = document.viewportReferenceRepairOverlay {
                ReferenceRepairLegend(overlay: overlay)
                Button("Fit References", systemImage: "viewfinder", action: document.fitFaceRepairReferences)
            }
            if !repair.returnsToHoleEditor && repair.preview == nil && document.isPreviewing {
                ProgressView("Checking downstream geometry…").controlSize(.small)
            }
            Spacer()
            if let error = document.error { ErrorBanner(message: error) }
            if !repair.returnsToHoleEditor {
                if repair.preview == nil {
                    Button(repair.allowsDatum ? "Edit Sketch" : "Edit Hole", action: document.continueFaceRepair)
                        .disabled(repair.frame == nil || document.isWorking)
                        .help(repair.allowsDatum ? "Open the sketch editor to repair additional links or constraints."
                            : "Adjust the hole placement, depth or pattern on the chosen entry face.")
                }
                InspectorFooter(cancel: document.cancelFaceRepair,
                                primaryTitle: repair.preview == nil ? "Preview Repair" : "Apply Repair",
                                primaryDisabled: repair.preview == nil ? !document.canPreviewFaceRepair : !document.canApplyFaceRepair,
                                primary: repair.preview == nil ? document.previewFaceRepair : document.applyFaceRepair)
            } else {
                InspectorFooter(cancelTitle: "Back to Hole",
                                cancel: document.cancelFaceRepair, primaryTitle: "Preview Hole",
                                primaryDisabled: repair.frame == nil || document.isWorking, primary: document.continueFaceRepair)
            }
        }
        .padding(14)
    }

    private func faceDetails(_ face: FaceReferenceRepair.FaceDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            planeRow("Replacement plane", frame: face.plane)
            if let properties = face.properties {
                LabeledContent("Face area", value: MeasurementReading(mode: .area, magnitude: properties.area).formatted(in: document.unit))
                let centroid = (0..<3).map { Dimensions.format(properties.centroid[$0], unit: document.unit) }.joined(separator: ", ")
                LabeledContent("Centroid", value: "(\(centroid)) \(document.unit.rawValue)")
            }
            Button("Look at Face", systemImage: "viewfinder") {
                document.lookAtReplacementFace(animated: !reduceMotion)
            }
            .disabled(!document.canFitSelection)
        }
        .font(.caption).monospacedDigit()
    }

    private func planeRow(_ label: String, frame: SketchFrame) -> some View {
        LabeledContent(label) {
            Text(planeDescription(frame)).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).monospacedDigit()
    }

    private func planeDescription(_ frame: SketchFrame) -> String {
        let axes = ["X", "Y", "Z"], normal = frame.normal
        if let axis = axes.indices.first(where: { axis in
            axes.indices.allSatisfy { abs(abs(normal[$0]) - ($0 == axis ? 1 : 0)) < 1e-10 }
        }) {
            let coordinate = Dimensions.format(frame.origin[axis], unit: document.unit)
            return "\(axes[axis]) = \(coordinate) \(document.unit.rawValue) (\(normal[axis] < 0 ? "−" : "+")\(axes[axis]))"
        }
        let offset = Dimensions.format(simd_dot(frame.origin, normal), unit: document.unit)
        let direction = (0..<3).map { Dimensions.formatMeasurement(normal[$0], fractionDigits: 6, grouped: false) }.joined(separator: ", ")
        return "Offset \(offset) \(document.unit.rawValue)\nNormal (\(direction))"
    }
}

struct ReferenceRepairLegend: View {
    let overlay: ViewportReferenceRepairOverlay
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 12) {
            if !overlay.original.isEmpty {
                Label("Original", systemImage: "line.diagonal.dashed")
                    .foregroundStyle(tint(ViewportReferenceRepairOverlay.originalColor(light: colorScheme == .light)))
            }
            if !overlay.replacement.isEmpty {
                Label("Replacement", systemImage: "line.diagonal")
                    .foregroundStyle(tint(ViewportReferenceRepairOverlay.replacementColor(light: colorScheme == .light)))
            }
        }.font(.caption)
    }

    private func tint(_ color: SIMD3<Float>) -> Color {
        Color(red: Double(color.x), green: Double(color.y), blue: Double(color.z))
    }
}
