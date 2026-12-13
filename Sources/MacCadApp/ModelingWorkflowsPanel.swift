import SwiftUI
import UniformTypeIdentifiers

struct ModelingWorkflowsPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var workspaceStyle
    @ObservedObject var library: ModelingWorkflowLibrary
    let focusModel: () -> Void
    let preview: (MacCadModelingPlan) throws -> Void
    @State private var selection: UUID?
    @State private var draftName = ""
    @State private var inputs: [String: String] = [:]
    @State private var switches: [String: Bool] = [:]
    @State private var error: String?
    @State private var adjustsInput = false
    @State private var deletesWorkflow = false
    @State private var importsWorkflow = false
    @State private var exportsWorkflow = false
    @State private var exportDocument: WorkflowJSON?
    @State private var exportName = "Modeling Workflow"

    private var selected: ModelingWorkflow? { library.workflows.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if let recording = document.workflowRecording {
                    Label("\(recording.steps.count) recorded edits", systemImage: "record.circle").foregroundStyle(.red)
                    Spacer()
                    Button("Stop Recording") { perform { try document.stopWorkflowRecording() } }
                } else {
                    Button("Record Workflow", systemImage: "record.circle") {
                        perform { try document.startWorkflowRecording(); focusModel() }
                    }.disabled(!document.canRecordWorkflow || !document.workflowDraft.isEmpty)
                    Spacer()
                }
                Button("Import…", systemImage: "square.and.arrow.down") { importsWorkflow = true }
            }.padding(14)
            Divider()
            if !document.workflowDraft.isEmpty {
                HStack {
                    TextField("Workflow name", text: $draftName).textFieldStyle(.roundedBorder)
                    Button("Discard") { document.discardWorkflowRecording(); draftName = "" }
                    Button("Save Recording") { saveRecording() }.buttonStyle(.borderedProminent)
                        .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12)
                Divider()
            }
            HSplitView {
                List(selection: $selection) {
                    ForEach(library.workflows) { workflow in
                        Label(workflow.name, systemImage: "list.bullet.rectangle").tag(workflow.id)
                    }
                }.frame(minWidth: 155, idealWidth: 188)
                    .scrollContentBackground(.hidden).background(workspaceStyle.ledger)
                if let workflow = selected {
                    detail(workflow).frame(minWidth: 350)
                } else {
                    ContentUnavailableView("Choose a Workflow", systemImage: "list.bullet.rectangle",
                                           description: Text("Record your next modeling sequence or import a workflow JSON file."))
                        .frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if let message = error ?? document.workflowRecordingIssue ?? library.storageIssue {
                Divider()
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
        }
        .background(workspaceStyle.window)
        .tint(workspaceStyle.controlTint)
        .onChange(of: selection, initial: true) { _, _ in resetInputs() }
        .sheet(isPresented: $adjustsInput) {
            if let workflow = selected {
                WorkflowArgumentPicker(workflow: workflow) { step, path, name in
                    var adjusted = workflow
                    try adjusted.parameterize(step: step, path: path, name: name)
                    try library.save(adjusted, overwrite: true)
                    resetInputs()
                }
            }
        }
        .confirmationDialog("Delete this workflow from the library?", isPresented: $deletesWorkflow, titleVisibility: .visible) {
            Button("Delete Workflow", role: .destructive) {
                perform {
                    guard let selection else { return }
                    try library.remove(selection)
                    self.selection = nil
                }
            }
        }
        .fileImporter(isPresented: $importsWorkflow, allowedContentTypes: [.json]) { result in
            perform {
                let url = try result.get()
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                selection = try library.importWorkflow(from: url).id
            }
        }
        .fileExporter(isPresented: $exportsWorkflow, document: exportDocument, contentType: .json, defaultFilename: exportName) { result in
            perform { _ = try result.get() }
        }
    }

    private func detail(_ workflow: ModelingWorkflow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(workflow.name).font(.title3.bold())
                    ForEach(workflow.variables) { variable in
                        if variable.type == .boolean {
                            Toggle(variable.name, isOn: Binding(get: { switches[variable.name] ?? false },
                                                                set: { switches[variable.name] = $0 }))
                        } else {
                            LabeledContent(variable.name) {
                                TextField(variable.type.title, text: Binding(get: { inputs[variable.name] ?? "" },
                                                                           set: { inputs[variable.name] = $0 }))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                    Divider()
                    ForEach(workflow.steps.indices, id: \.self) { step in
                        Text("\(step + 1). \(workflow.stepTitle(step))").font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            Divider()
            HStack {
                Menu {
                    Button("Make Input Adjustable…") { adjustsInput = true }
                        .disabled(workflow.variables.count >= ModelingWorkflow.maximumInputs)
                    Button("Export Workflow…") {
                        perform {
                            exportDocument = WorkflowJSON(data: try workflow.encoded())
                            exportName = workflow.name
                            exportsWorkflow = true
                        }
                    }
                    Divider()
                    Button("Delete Workflow…", role: .destructive) { deletesWorkflow = true }
                } label: { Label("Workflow Actions", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button("Preview Workflow") { prepare(workflow) }.buttonStyle(.borderedProminent)
                    .disabled(document.editing || document.saving || document.workflowRecording != nil)
            }.padding(12)
        }
    }

    private func resetInputs() {
        inputs = [:]; switches = [:]
        guard let workflow = selected else { return }
        for variable in workflow.variables {
            switch variable.type {
            case .boolean: switches[variable.name] = variable.defaultValue as? Bool ?? false
            case .number: inputs[variable.name] = (variable.defaultValue as? NSNumber)?.stringValue ?? ""
            case .string: inputs[variable.name] = variable.defaultValue as? String ?? ""
            }
        }
    }

    private func saveRecording() {
        perform {
            let workflow = try ModelingWorkflow(name: draftName, steps: document.workflowDraft)
            try library.save(workflow)
            selection = workflow.id
            draftName = ""
            document.discardWorkflowRecording()
        }
    }

    private func prepare(_ workflow: ModelingWorkflow) {
        perform {
            var values: ModelingWorkflow.Object = [:]
            for variable in workflow.variables {
                switch variable.type {
                case .boolean: values[variable.name] = switches[variable.name] ?? false
                case .string: values[variable.name] = inputs[variable.name] ?? ""
                case .number:
                    let text = inputs[variable.name] ?? ""
                    let decimal = Locale.current.decimalSeparator ?? "."
                    guard let number = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: decimal, with: ".")), number.isFinite else {
                        throw MCPFailure("Enter a valid number for \(variable.name).")
                    }
                    values[variable.name] = number
                }
            }
            try preview(workflow.plan(values: values))
            focusModel()
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct WorkflowArgumentPicker: View {
    let workflow: ModelingWorkflow
    let save: (Int, [String], String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var field: ModelingWorkflow.Argument?
    @State private var name = ""
    @State private var query = ""
    @State private var error: String?

    var body: some View {
        let fields = workflow.arguments(in: step).filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Make Input Adjustable").font(.headline)
            Picker("Step", selection: $step) {
                ForEach(workflow.steps.indices, id: \.self) { index in
                    Text("\(index + 1). \(workflow.stepTitle(index))").tag(index)
                }
            }
            TextField("Filter arguments", text: $query).textFieldStyle(.roundedBorder)
            List(fields, selection: $field) { item in
                LabeledContent(item.title, value: item.type.title).tag(item)
            }.frame(minHeight: 170)
            TextField("Input name", text: $name).textFieldStyle(.roundedBorder)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Input") {
                    guard let field, field.step == step else { return }
                    do { try save(step, field.path, name); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(field == nil || name.isEmpty)
            }
        }.padding(18).frame(minWidth: 460, minHeight: 360)
            .onChange(of: step) { _, _ in field = nil }
    }
}

private struct WorkflowJSON: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw MCPFailure("Choose a workflow JSON file.") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
