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
            if repair.bodies.isEmpty && !repair.allowsDatum {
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
            Spacer()
            if let error = document.error { ErrorBanner(message: error) }
            InspectorFooter(cancelTitle: repair.returnsToHoleEditor ? "Back to Hole" : "Cancel",
                            cancel: document.cancelFaceRepair,
                            primaryTitle: repair.allowsDatum ? "Edit Sketch" : "Preview Hole",
                            primaryDisabled: repair.frame == nil || document.isWorking,
                            primary: document.continueFaceRepair)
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
