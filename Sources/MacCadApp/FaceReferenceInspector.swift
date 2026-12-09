import MacCadCore
import SwiftUI

struct FaceReferenceInspector: View {
    @ObservedObject var document: SceneDocument
    let repair: FaceReferenceRepair

    var body: some View {
        let names = document.bodyDisplayNames
        VStack(alignment: .leading, spacing: 12) {
            Label("Replace Support Face", systemImage: "link")
                .font(.headline)
            Text(repair.name)
                .font(.subheadline).foregroundStyle(.secondary)
            Text("Choose a support from before this feature. The existing dimensions stay with the feature.")
                .font(.caption).foregroundStyle(.secondary)
            if repair.bodies.isEmpty && !repair.allowsDatum {
                Label("No earlier body has a selectable planar face.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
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
                    Picker("Planar Face", selection: Binding(get: { repair.faceKey }, set: { document.selectReplacementFace($0) })) {
                        Text("Choose a face").tag(nil as String?)
                        ForEach(mesh.planarFaceKeys.sorted(), id: \.self) { ordinal in
                            if let key = mesh.faceReferences[ordinal] {
                                Text("Face \(ordinal)").tag(Optional(key))
                            }
                        }
                    }
                    Text("You can also click a planar face in the viewport.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let error = document.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(repair.returnsToHoleEditor ? "Back to Hole" : "Cancel", action: document.cancelFaceRepair)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(repair.allowsDatum ? "Edit Sketch" : "Preview Hole", action: document.continueFaceRepair)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(repair.frame == nil || document.isWorking)
            }
        }
        .padding(14)
    }
}
