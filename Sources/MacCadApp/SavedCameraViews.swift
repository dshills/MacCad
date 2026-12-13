import MacCadCore
import MacCadSketch
import SwiftUI

struct SavedCameraViews: View {
    @ObservedObject var document: SceneDocument
    @State private var draft: NameDraft?
    @State private var name = ""
    @State private var error: String?
    @FocusState private var editingName: Bool

    private enum NameDraft: Equatable { case new, rename(CADID) }
    private var views: [SavedCameraView] { document.part.package.manifest.savedCameraViews }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Saved Views").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Save Current View…", systemImage: "plus", action: addDraft)
                    .disabled(draft != nil || views.count >= SavedCameraView.maximumCount)
            }
            if let draft {
                HStack {
                    TextField("View Name", text: $name).focused($editingName).onSubmit { save(draft) }
                    Button("Cancel") { clearDraft() }.keyboardShortcut(.cancelAction)
                    Button("Save") { save(draft) }.buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if views.isEmpty && draft == nil {
                Text("Save this camera angle and framing for later.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !views.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(views) { view in row(view) }
                    }
                }.frame(height: min(276, CGFloat(views.count) * 36))
            }
            if let error { ErrorBanner(message: error) }
        }
        .controlSize(.small)
        .padding(13)
        .frame(width: 324)
        .disabled(!document.canManageSavedCameraViews)
        .onChange(of: document.part.package.manifest.documentId) { _, _ in clearDraft() }
        .onChange(of: document.canManageSavedCameraViews) { _, allowed in
            if !allowed { document.showsSavedCameraViews = false }
        }
    }

    private func row(_ view: SavedCameraView) -> some View {
        let (symbol, detail): (String, String)
        if let studio = view.pose.studio {
            if studio.draftAnalysis { (symbol, detail) = ("angle", " with Draft Analysis") }
            else if studio.zebraStripes { (symbol, detail) = ("rectangle.split.3x1", " with Zebra Stripes") }
            else { (symbol, detail) = ("camera.aperture", " with Photo Studio lighting") }
        } else {
            (symbol, detail) = (view.pose.projection == .perspective ? "cube" : "cube.transparent", "")
        }
        return HStack(spacing: 7) {
            Button {
                document.recallCameraView(view.id)
            } label: {
                Label(view.name, systemImage: symbol)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help("Recall \(view.name)\(detail)")
            Menu {
                Button("Rename…") { begin(.rename(view.id), name: view.name) }
                Button("Update from Current View") { perform { try document.updateCameraView(view.id) } }
                Divider()
                Button("Delete Saved View", role: .destructive) { perform { try document.removeCameraView(view.id) } }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("Actions for \(view.name)")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        .disabled(draft != nil)
    }

    private func addDraft() {
        let names = Set(views.map { $0.name.lowercased() })
        let number = (1...SavedCameraView.maximumCount).first { !names.contains("view \($0)") } ?? 1
        begin(.new, name: "View \(number)")
    }

    private func begin(_ draft: NameDraft, name: String) {
        error = nil; self.draft = draft; self.name = name; editingName = true
    }

    private func clearDraft() { draft = nil; name = ""; error = nil }

    private func save(_ draft: NameDraft) {
        perform {
            switch draft {
            case .new: try document.saveCameraView(named: name)
            case .rename(let id): try document.renameCameraView(id, name: name)
            }
            clearDraft()
        }
    }

    private func perform(_ action: () throws -> Void) {
        error = nil
        do { try action() } catch { self.error = error.localizedDescription }
    }
}
