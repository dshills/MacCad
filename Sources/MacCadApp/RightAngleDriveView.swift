import SwiftUI
import MacCadCore

/// Pass the same plan through the preview and undo path used by MCP.
struct RightAngleDriveView: View {
    @CurrentWorkspaceStyle private var style
    let document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
    @State private var layout = "bevel"
    @State private var driver = 24
    @State private var wheel = 32
    @State private var starts = 2
    @State private var module = 2.0
    @State private var width = 8.0
    @State private var spiral = 20.0
    @State private var rpm = 30.0
    @State private var bore = 0.0
    @State private var wheelBore = 0.0
    @State private var issue: String?
    private var worm: Bool { layout == "worm" }

    private var proposal: Result<MacCadModelingPlan, Error> {
        Result {
            var fields: MacCadMCP.Object = [
                "layout":layout, "driverTeeth":driver, "wheelTeeth":wheel, "moduleMM":module,
                "faceWidthMM":width, "driverBoreMM":bore, "wheelBoreMM":wheelBore, "motorRPM":rpm
            ]
            if worm { fields["wormStarts"] = starts } else { fields["spiralDegrees"] = spiral }
            let result = try client.gearDrive(.init(values: fields))
            guard let steps = result["steps"] as? [MacCadMCP.Object] else { throw MCPFailure("Could not prepare the gear placements.") }
            return try MacCadModelingPlan(label: "Right-angle drive", objects: steps)
        }
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(0...5)))
                .labelsHidden().multilineTextAlignment(.trailing).frame(width: 82)
        }
    }

    var body: some View {
        let preview = proposal
        VStack(alignment: .leading, spacing: 15) {
            Label("Right-Angle Drive", systemImage: "gearshape.2.fill").font(.title2.bold())
            Picker("Layout", selection: $layout) {
                Text("Bevel pair").tag("bevel")
                Text("Worm set").tag("worm")
                Text("Differential").tag("differential")
            }.pickerStyle(.segmented).labelsHidden()
            HStack(alignment: .top, spacing: 18) {
                VStack {
                    Stepper("\(worm ? "Diameter factor" : "Driver teeth")   \(driver)", value: $driver, in: 12...60)
                    Stepper("Wheel teeth   \(wheel)", value: $wheel, in: 12...60)
                    field("Module · mm", $module)
                    field(worm ? "Worm length · mm" : "Axial width · mm", $width)
                }
                Divider().frame(height: 114)
                VStack {
                    if worm {
                        Picker("Signed starts", selection: $starts) {
                            ForEach([-4,-3,-2,-1,1,2,3,4], id: \.self) { Text(String($0)).tag($0) }
                        }
                    } else { field("Spiral angle · °", $spiral) }
                    field("Driver bore · mm", $bore)
                    field("Wheel bore · mm", $wheelBore)
                    field("Input · rpm", $rpm)
                }
            }
            let speed = rpm * Double(worm ? starts : -driver) / Double(wheel)
            Group {
                if layout == "differential" {
                    Text("Fixed carrier   ·   Output \(-rpm, specifier: "%.2f") rpm   ·   Opposed spiders ±\(abs(speed), specifier: "%.2f") rpm")
                } else {
                    Text("Wheel \(speed, specifier: "%.2f") rpm   ·   \(worm ? "Crossed axes" : "Common apex at the origin")")
                }
            }.font(.headline).foregroundStyle(Color.accentColor)
            Text("Preview creates editable solids and a motor in a blank document. Check tooth clearance before machining.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !document.part.package.manifest.features.isEmpty {
                Text("Open File → New to build a drive in an empty part.").foregroundStyle(.orange)
            } else if case .failure(let error) = preview {
                Text(error.localizedDescription).foregroundStyle(.orange)
            } else if let issue { Text(issue).foregroundStyle(.orange) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Preview Drive") {
                    do {
                        try client.beginPlan(preview.get(), in: document, revision: document.part.package.manifest.revision)
                        close()
                    } catch { issue = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled((try? preview.get()) == nil || !document.part.package.manifest.features.isEmpty)
            }
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity).background(style.window).tint(style.controlTint)
    }
}
