import MacCadCore
import SwiftUI

struct NativeInsertionDraft {
    let id = UUID()
    let sourceName: String
    var libraryOrigin: SIMD3<Double>?
    var source: PartEvaluation?
    var selection: NativePartInsertion.Selection = .all
    var candidate: PartHistory.Candidate?
}

struct NativeInsertionEditor: View {
    @ObservedObject var document: SceneDocument
    let draft: NativeInsertionDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Insert Reusable Part").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("Source") {
                Text(draft.sourceName).lineLimit(2)
            }
            if let origin = draft.libraryOrigin {
                let label = origin == .zero ? "World Origin" : "XY Plane"
                LabeledContent("Placement", value: label)
            } else if let source = draft.source { sourceSelection(source) }
            if document.isWorking {
                ProgressView(draft.source == nil ? "Reading native part…" : "Preparing insertion…").controlSize(.small)
            } else if let error = document.error {
                ErrorBanner(message: error)
            } else if draft.candidate != nil {
                previewSummary
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
    }

    private func sourceSelection(_ source: PartEvaluation) -> some View {
        let names = BodyDisplayNames(source.package.manifest.bodies)
        return Picker("Insert", selection: Binding(get: { draft.selection }, set: { document.setNativeInsertionSelection($0) })) {
            Text("All Bodies (\(source.bodies.count))").tag(NativePartInsertion.Selection.all)
            ForEach(source.bodies) { body in
                Text(names.label(for: body.id, includingVisibility: true)).tag(NativePartInsertion.Selection.body(body.id))
            }
        }
    }

    private var previewSummary: some View {
        let bodies = document.nativeInsertionPreviewBodies
        return VStack(alignment: .leading, spacing: 7) {
            let count = bodies.count
            Label("Preview · \(count) \(count == 1 ? "body" : "bodies")", systemImage: "eye")
                .font(.caption.weight(.medium))
            Button("Fit Preview", systemImage: "viewfinder", action: document.fitNativeInsertionPreview)
                .buttonStyle(.borderless).controlSize(.small)
                .disabled(bodies.isEmpty)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: document.cancelNativeInsertion).keyboardShortcut(.cancelAction)
            Spacer(minLength: 4)
            Button("Preview") { document.previewNativeInsertion() }
                .disabled(!document.canPreviewNativeInsertion)
            Button("Apply", action: document.applyNativeInsertion)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!document.canApplyNativeInsertion)
        }
        .controlSize(.small)
    }
}
