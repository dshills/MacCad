import SwiftUI
import UniformTypeIdentifiers
import MacCadCore

struct StudioPanel: View {
    @ObservedObject var document: SceneDocument
    let export: () -> Void
    @State private var shots = false
    @State private var proof = false
    private var inspecting: Bool { document.studioSettings.inspectingSurface }

    private var presetName: String {
        StudioSettings.Preset.allCases.first { document.studioSettings.applying($0) == document.studioSettings }?.title ?? "Custom"
    }

    private var surfacePicker: some View {
        Picker("Surface", selection: $document.studioSettings.inspection) {
            Text("Normal").tag(StudioSettings.SurfaceInspection.off)
            Text("Zebra Stripes").tag(StudioSettings.SurfaceInspection.zebra)
            Text("Draft Analysis").tag(StudioSettings.SurfaceInspection.draft)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Photo Studio", systemImage: "camera.aperture").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                LearningHelpButton("studio")
                Spacer(minLength: 10)
                Button("Model", systemImage: "cube", action: document.toggleStudio)
                    .help("Return to the modeling view")
            }
            if !document.editing {
                MotionControls(document: document)
            }
            ViewThatFits(in: .horizontal) {
                surfacePicker.pickerStyle(.segmented).labelsHidden().fixedSize()
                surfacePicker.pickerStyle(.menu)
            }.help("Inspect surface seams or draft angles. Choose Normal to restore Studio lighting and finishes.")
            switch document.studioSettings.inspection {
            case .zebra: stripeControls
            case .draft: draftControls
            case .off:
                Menu {
                    ForEach(StudioSettings.Preset.allCases, id: \.self) { preset in
                        Button { document.studioSettings = document.studioSettings.applying(preset) } label: {
                            if document.studioSettings == document.studioSettings.applying(preset) {
                                Label(preset.title, systemImage: "checkmark")
                            } else { Text(preset.title) }
                        }.disabled(preset == .pathTrace && !StudioSettings.rayTracingSupported)
                    }
                } label: { Label("Preset · " + presetName, systemImage: "slider.horizontal.3") }
            }
            Divider()
            Group {
                VStack(spacing: 7) {
                    if !inspecting {
                        enumPicker("Lighting", selection: $document.studioSettings.lightRig)
                        enumPicker("Finish", selection: $document.studioSettings.finish)
                    }
                    enumPicker("Backdrop", selection: $document.studioSettings.backdrop)
                    if document.studioSettings.backdrop == .customGradient {
                        HStack {
                            studioColor("Start", $document.studioSettings.gradientStart)
                            Spacer()
                            Button("Swap colors", systemImage: "arrow.left.arrow.right") {
                                let first = document.studioSettings.gradientStart
                                document.studioSettings.gradientStart = document.studioSettings.gradientEnd
                                document.studioSettings.gradientEnd = first
                            }.labelStyle(.iconOnly).help("Swap gradient colors")
                            Spacer()
                            studioColor("End", $document.studioSettings.gradientEnd)
                        }
                        slider("Gradient angle", value: $document.studioSettings.gradientAngle,
                               in: StudioSettings.gradientAngleRange, step: 1, suffix: "°", fractionalDigits: 0)
                            .help("At 0° the colors run from top to bottom. At 90° they run from left to right.")
                    }
                }
                if !inspecting {
                    environmentControls
                    decalControls
                    lightingControls
                    lensControls
                }
                if document.part.package.manifest.explodedView != nil {
                    slider("Exploded View", value: $document.studioSettings.explodedPercent,
                           in: 0...100, step: 1, suffix: "%", fractionalDigits: 0)
                        .help("Separate the saved groups. Use Fill HD Frame to center the result.")
                }
                HStack(spacing: 5) {
                    composition("Hero", orientation: .isometric)
                    composition("Top", orientation: .top)
                    composition("Front", orientation: .front)
                    composition("Right", orientation: .right)
                    Button("Fit", action: document.fit)
                }
                DisclosureGroup("Camera Angles") {
                    StudioCameraAngles(viewportCamera: document.viewportCamera) {
                        document.orient(to: $0, animated: false)
                    }
                }
                if !inspecting { rayTracingControls }
                Toggle("Show Model Edges", isOn: $document.studioSettings.showsModelEdges)
                    .toggleStyle(.checkbox)
                if !inspecting { shadowControls }
                Button("Fill HD Frame", systemImage: "viewfinder") {
                    if let pose = document.studioFrame() { document.applyStudioFrame(pose) }
                }
                .help("Center the visible solids in a 16:9 preview with a 6% margin on the limiting sides.")
                Toggle("Preview HD Frame", isOn: $document.studioSettings.framesForHD)
                    .toggleStyle(.checkbox)
                    .help("Compose in the same 16∶9 frame used for HD and 4K exports.")
                Toggle("Transparent PNG", isOn: $document.studioSettings.transparentPNG)
                    .toggleStyle(.checkbox)
                    .help("Export without the backdrop. The viewport keeps its Studio backdrop.")
                Divider()
                Button("Present Full Screen", systemImage: "rectangle.inset.filled.and.person.filled") {
                    Task {
                        do { try await StudioPresentation.perform("present", in: document) }
                        catch { document.report(error) }
                    }
                }
                .help("Show this image and your saved Studio views. Use arrow keys to navigate and Escape to close.")
                .disabled(!document.canExportImage(.studio) || !document.canStartFeature)
                Button("Shot List & Compare…", systemImage: "photo.stack") { shots = true }
                    .disabled(!document.canStartFeature || document.isExporting)
                    .sheet(isPresented: $shots) { StudioShotSheet(document: document) }
                Button("Export Studio PNG…", systemImage: "square.and.arrow.up", action: export)
                    .buttonStyle(.borderedProminent)
                    .disabled(!document.canExportImage(.studio))
            }
        }
        .controlSize(.small)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @State private var panoramaError: String?

    private var environmentControls: some View {
        DisclosureGroup("HDR Environment") {
            Picker("Dome", selection: $document.studioSettings.environment) {
                ForEach(StudioSettings.Environment.allCases, id: \.self) { value in
                    if value != .imported || document.studioSettings.environmentMap != nil {
                        Text(value.rawValue.capitalized).tag(value)
                    }
                }
            }
            Button("Import HDR…", systemImage: "photo") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [UTType(filenameExtension: "hdr") ?? .image]
                panel.message = "Choose a 2∶1 Radiance panorama."
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do { try document.studioSettings.importEnvironment(url); panoramaError = nil }
                catch { panoramaError = error.localizedDescription }
            }
            if let panoramaError { Text(panoramaError).font(.caption).foregroundStyle(.secondary) }
            if document.studioSettings.environment != .off {
                if document.studioSettings.environment == .imported {
                    Toggle("Match panorama brightness", isOn: $document.studioSettings.matchEnvironment)
                    if document.studioSettings.matchEnvironment {
                        Text(String(format: "Dome correction  %+.2f EV", log2(document.studioSettings.exposureGain)))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                slider("Dome brightness", value: $document.studioSettings.environmentIntensity, in: 0...300,
                       step: 1, suffix: "%", fractionalDigits: 0)
                slider("Dome rotation", value: $document.studioSettings.environmentRotation, in: -180...180,
                       step: 1, suffix: "°", fractionalDigits: 0)
            }
        }
    }

    @State private var decalError: String?

    private var decalControls: some View {
        DisclosureGroup("Face Decal") {
            if let pick = document.planarSupport {
                Button("Place PNG…", systemImage: "photo.badge.plus") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        document.studioSettings.decal = try StudioDecal.load(url, body: pick.version.bodyId,
                            reference: pick.key, widthMM: document.studioSettings.decal?.widthMM ?? 20)
                        decalError = nil
                    } catch { decalError = error.localizedDescription }
                }
            } else {
                Text("Select one flat face in Model, then return here to place a PNG.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let decalError { Text(decalError).font(.caption).foregroundStyle(.secondary) }
            if let mark = Binding($document.studioSettings.decal) {
                if let body = document.visibleGeometry.first(where: { $0.id == mark.wrappedValue.body }),
                   body.scene.mesh.hasPersistentPlanarFace(for: body.scene.mesh.preferredFaceReference(mark.wrappedValue.reference)) {
                    Text(mark.wrappedValue.reference).lineLimit(1).truncationMode(.middle).font(.caption)
                } else {
                    Label("Decal face unavailable", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Picker("Ink finish", selection: mark.finish) {
                    ForEach(StudioDecal.Finish.allCases, id: \.self) { finish in
                        Text(finish == .inherit ? "Match body" : finish.rawValue.capitalized).tag(finish)
                    }
                }
                slider("Opacity", value: mark.opacity, in: 0...100, step: 1, suffix: "%", fractionalDigits: 0)
                decalField("Width", mark.widthMM, range: 0.01...100000)
                decalField("Horizontal", mark.offsetX)
                decalField("Vertical", mark.offsetY)
                slider("Rotation", value: mark.angle, in: -360...360, step: 1, suffix: "°", fractionalDigits: 0)
                Button("Remove Decal", systemImage: "trash") { document.studioSettings.decal = nil }
            }
        }
    }

    private func decalField(_ title: String, _ value: Binding<Double>,
                            range: ClosedRange<Double> = -100000...100000) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: Binding(get: { value.wrappedValue }, set: {
                if range.contains($0) { value.wrappedValue = $0 }
            }), format: .number).labelsHidden().multilineTextAlignment(.trailing).frame(width: 82)
            Text("mm").foregroundStyle(.secondary)
        }
    }

    private var lensControls: some View {
        DisclosureGroup("Lens & Focus") {
            Toggle("Perspective", isOn: Binding(get: { document.camera.projection == .perspective },
                set: { document.setProjection($0 ? .perspective : .orthographic, animated: false) }))
            slider("Lens", value: $document.studioSettings.focalLengthMM, in: SavedCameraView.Studio.lensRange,
                   step: 1, suffix: " mm", fractionalDigits: 0)
                .disabled(document.camera.projection == .orthographic)
            Toggle("Depth of Field", isOn: $document.studioSettings.depthOfField)
            if document.studioSettings.depthOfField {
                slider("Aperture", value: $document.studioSettings.aperture, in: SavedCameraView.Studio.apertureRange,
                       step: 0.1, suffix: "", fractionalDigits: 1)
                    .help("A lower f-number softens more of the foreground and background.")
                let span = min(100_000.0, max(1.0, Double(document.camera.radius)))
                slider("Focus offset", value: $document.studioSettings.focusOffsetMM, in: -span...span,
                       step: span / 200, suffix: " mm", fractionalDigits: 2)
                    .help("Positive distances move the focus plane toward the camera.")
                Button("Focus at Center") { document.studioSettings.focusOffsetMM = 0 }
            }
        }
    }

    @ViewBuilder private var stripeControls: some View {
        let count = Binding<Double>(get: { Double(document.studioSettings.zebraCount) },
                                    set: { document.studioSettings.zebraCount = Int($0.rounded()) })
        let range = StudioSettings.zebraCountRange
        slider("Stripe Count", value: count, in: Double(range.lowerBound)...Double(range.upperBound),
               step: 1, suffix: "", fractionalDigits: 0)
            .help("Use fewer stripes for broad curves or more to inspect fine transitions.")
        slider("Stripe Angle", value: $document.studioSettings.zebraAngle, in: StudioSettings.zebraAngleRange,
               step: 1, suffix: "°", fractionalDigits: 0)
            .help("Use 0° for horizontal reflected bands or 90° for vertical bands.")
        Text("Orbit the model and follow a stripe across a seam. A break or kink can reveal a change in surface direction.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var draftControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pull Direction")
            Picker("Pull Direction", selection: $document.studioSettings.draftDirection) {
                ForEach(StudioSettings.PullDirection.allCases, id: \.self) { direction in
                    Text(direction.rawValue).tag(direction)
                }
            }.pickerStyle(.segmented).labelsHidden()
                .help("Choose the direction in which the mold opens. The axis stays fixed as you orbit.")
        }
        VStack(spacing: 2) {
            HStack {
                Text("Draft Angle")
                Spacer()
                TextField("Draft Angle", value: $document.studioSettings.draftAngle,
                          format: .number.precision(.fractionLength(1...3)))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 62)
                Text("°")
            }
            Slider(value: $document.studioSettings.draftAngle, in: StudioSettings.draftAngleRange, step: 0.1) {
                Text("Draft Angle")
            }.labelsHidden()
        }.help("Set the minimum draft angle from 0.1° to 30°. A surface parallel to the pull direction has 0° draft.")
        let angle = document.studioSettings.draftAngle.formatted(.number.precision(.fractionLength(1...3))) + "°"
        VStack(spacing: 5) {
            draftKey("Positive", .init(32, 181, 159), "≥ +\(angle)")
            draftKey("Low Draft", .init(247, 182, 67), "−\(angle) < angle < +\(angle)")
            draftKey("Negative", .init(241, 107, 96), "≤ −\(angle)")
        }.font(.caption)
        Text("Positive faces point toward the pull direction. Amber marks surfaces nearly parallel to it.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func draftKey(_ label: String, _ color: OpaqueSRGB, _ interval: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(.sRGB, red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255))
                .frame(width: 16, height: 10)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                .accessibilityHidden(true)
            Text(label)
            Spacer(minLength: 4)
            Text(interval).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }

    @ViewBuilder private var lightingControls: some View {
        DisclosureGroup("Light Levels") {
            light("Key", level: $document.studioSettings.keyIntensity, filter: $document.studioSettings.keyFilter)
            light("Fill", level: $document.studioSettings.fillIntensity, filter: $document.studioSettings.fillFilter)
            light("Rim", level: $document.studioSettings.rimIntensity, filter: $document.studioSettings.rimFilter)
            Button("Clear Color Filters") {
                document.studioSettings.keyFilter = SavedCameraView.Studio.clearFilter
                document.studioSettings.fillFilter = SavedCameraView.Studio.clearFilter
                document.studioSettings.rimFilter = SavedCameraView.Studio.clearFilter
            }.controlSize(.small)
            Button("Reset Light Levels") {
                document.studioSettings.keyIntensity = 100
                document.studioSettings.fillIntensity = 100
                document.studioSettings.rimIntensity = 100
            }.controlSize(.small)
        }
        .help("White passes the rig color unchanged. Choose a color to filter that light, or set its level to 0% to switch it off.")
        slider("Light Rotation", value: $document.studioSettings.lightRotation,
               in: StudioSettings.lightRotationRange, step: 5, suffix: "°", fractionalDigits: 0)
        slider("Softbox Reflections", value: $document.studioSettings.reflections,
               in: StudioSettings.reflectionsRange, step: 5, suffix: "%", fractionalDigits: 0)
            .help("Adjust the broad light reflections in the Studio preview and exported PNG.")
        Picker("Softbox Shape", selection: $document.studioSettings.softboxShape) {
            ForEach(StudioSettings.SoftboxShape.allCases, id: \.self) { shape in
                Text(shape.rawValue.capitalized).tag(shape)
            }
        }
        .disabled(document.studioSettings.reflections == 0)
        .help("Change the reflected highlights on metal without changing the direct lights or shadows.")
        slider("Softbox Size", value: $document.studioSettings.softboxSize,
               in: StudioSettings.softboxSizeRange, step: 5, suffix: "%", fractionalDigits: 0)
            .disabled(document.studioSettings.reflections == 0)
            .help("Scale the width and height of both reflected lights.")
        slider("Softbox Lift", value: $document.studioSettings.softboxLift,
               in: StudioSettings.softboxLiftRange, step: 5, suffix: "°", fractionalDigits: 0)
            .disabled(document.studioSettings.reflections == 0)
            .help("Raise the highlights toward the crown of a curved part, or lower them into a bore.")
        slider("Film curve", value: $document.studioSettings.filmStrength,
               in: 0...100, step: 1, suffix: "%", fractionalDigits: 0)
            .help("Deepen shadows and roll bright reflections toward white. Set to zero for the original Studio response.")
        slider("Exposure", value: $document.studioSettings.exposure,
               in: StudioSettings.exposureRange, step: 0.1, suffix: " EV", fractionalDigits: 1)
    }

    @ViewBuilder private var rayTracingControls: some View {
        Toggle("Ray Tracing", isOn: $document.studioSettings.rayTracing)
            .toggleStyle(.checkbox)
            .disabled(!StudioSettings.rayTracingSupported)
            .help("Trace shadows and reflections between visible solids in the preview and exported PNG.")
        if document.studioSettings.rayTracing {
            Stepper(value: $document.studioSettings.pathSamples, in: 0...64) {
                let count = document.studioSettings.pathSamples
                Text(count > 0 ? "Path samples · \(count)" : "Path samples · Off")
            }
            .help("Accumulate multi-bounce lighting in still exports. More samples reduce grain. Use 0 for preview lighting.")
            if document.studioSettings.pathSamples > 0 {
                Button("Preview Path Trace…", systemImage: "camera.aperture") { proof = true }
                    .disabled(!document.canExportImage(.studio))
                    .sheet(isPresented: $proof) { StudioPathProof(document: document) }
            }
            slider("Shadow Softness", value: $document.studioSettings.shadowSoftness,
                   in: StudioSettings.shadowSoftnessRange, step: 5, suffix: "%", fractionalDigits: 0)
                .help("Adjust the spread of cast shadows. Choose 0% for crisp edges or 100% for the original lights.")
            Picker("Shadow Quality", selection: $document.studioSettings.shadowQuality) {
                Text("Fast").tag(StudioSettings.ShadowQuality.fast)
                Text("Standard").tag(StudioSettings.ShadowQuality.standard)
                Text("Fine").tag(StudioSettings.ShadowQuality.fine)
            }.pickerStyle(.segmented)
                .disabled(document.studioSettings.shadowSoftness == 0)
                .help("Fast, Standard and Fine trace 4, 12 and 48 rays per light. Fine reduces grain and uses more GPU time.")
            Picker("Reflections", selection: $document.studioSettings.reflectionDepth) {
                Text("1 Bounce").tag(1)
                Text("2 Bounces").tag(2)
            }.pickerStyle(.segmented)
                .disabled(document.studioSettings.reflections == 0)
                .help("Two bounces show reflections inside polished reflections and use more GPU time.")
            Toggle("Shadows in Reflections", isOn: $document.studioSettings.reflectionShadows)
                .disabled(document.studioSettings.reflections == 0)
                .help("Trace shadows on reflected parts, including the second bounce. Uses more GPU time.")
            Picker("Reflection Quality", selection: $document.studioSettings.reflectionQuality) {
                Text("Mirror").tag(StudioSettings.ReflectionQuality.mirror)
                Text("Standard").tag(StudioSettings.ReflectionQuality.standard)
                Text("Fine").tag(StudioSettings.ReflectionQuality.fine)
            }.pickerStyle(.segmented)
                .disabled(document.studioSettings.reflections == 0)
                .help("Mirror is sharp. Standard and Fine soften reflected parts based on the metal finish using 8 or 32 rays.")
        }
        if !StudioSettings.rayTracingSupported {
            Text("This Mac requires standard lighting.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var shadowControls: some View {
        Toggle("Ground Shadow", isOn: $document.studioSettings.showsGroundShadow)
            .toggleStyle(.checkbox)
            .help("Cast a soft shadow beneath the visible solids in Studio and in the exported PNG.")
        Toggle("Ambient Occlusion", isOn: $document.studioSettings.showsAmbientOcclusion)
            .toggleStyle(.checkbox)
            .help("Shade recesses and close surfaces after the camera settles. Studio PNGs include this detail.")
        if document.studioSettings.rayTracing && document.studioSettings.showsAmbientOcclusion {
            slider("Occlusion Radius", value: $document.studioSettings.occlusionRadiusMM,
                   in: StudioSettings.occlusionRadiusRange, step: 1, suffix: " mm", fractionalDigits: 0)
                .help("At 0 mm use screen-space shading. Raise the radius to trace nearby geometry, including parts outside the frame.")
            if document.studioSettings.tracesOcclusion {
                slider("Color Bounce", value: $document.studioSettings.colorBounce,
                       in: StudioSettings.colorBounceRange, step: 1, suffix: "%", fractionalDigits: 0)
                    .help("Add diffuse light from nearby surfaces within the occlusion radius.")
            }
            Text(document.studioSettings.tracesOcclusion ? "Ray traced · 32 ambient samples" : "Screen space · increase radius for ray tracing")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func light(_ title: String, level: Binding<Double>, filter: Binding<OpaqueSRGB>) -> some View {
        HStack(spacing: 8) {
            slider(title, value: level, in: StudioSettings.intensityRange, step: 5, suffix: "%", fractionalDigits: 0)
            studioColor("\(title) filter", filter).labelsHidden().accessibilityLabel("\(title) filter")
        }
    }

    private func studioColor(_ title: String, _ value: Binding<OpaqueSRGB>) -> some View {
        ColorPicker(title, selection: Binding(get: {
            let rgb = value.wrappedValue.rgb
            return Color(.sRGB, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        }, set: { newColor in
            guard let color = NSColor(newColor).usingColorSpace(.sRGB) else { return }
            func byte(_ component: CGFloat) -> UInt8 { UInt8((min(1, max(0, component)) * 255).rounded()) }
            value.wrappedValue = OpaqueSRGB(byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
        }), supportsOpacity: false)
        .help(value.wrappedValue.hex)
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

private struct StudioCameraAngles: View {
    @ObservedObject var viewportCamera: ViewportCamera
    let orient: (SIMD2<Float>) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            angle("Azimuth", index: 0, range: -180...180)
            angle("Elevation", index: 1, range: -90...90)
            Text("Front is −90° azimuth. Raise the elevation to look down on the model.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func angle(_ title: String, index: Int, range: ClosedRange<Double>) -> some View {
        let value = Binding<Double>(get: { viewportCamera.value.orbitDegrees[index] }, set: { degrees in
            guard degrees.isFinite else { return }
            var next = viewportCamera.value.orbitDegrees
            next[index] = min(range.upperBound, max(range.lowerBound, degrees))
            if let target = Camera.orbitAngles(azimuth: next.x, elevation: next.y) { orient(target) }
        })
        return VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                TextField(title, value: value, format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 72)
                Text("°")
            }
            Slider(value: value, in: range, step: 1) { Text(title) }.labelsHidden().accessibilityLabel(title)
        }
    }
}

// Size the actual drawable so orbit, pan, zoom, and the exported camera agree.
struct StudioPreviewFrame: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let size = enabled ? StudioSettings.hdFrame(in: proxy.size) : proxy.size
            content.frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(enabled ? Color.black.opacity(0.8) : .clear)
        }
    }
}

private protocol StudioChoice { var title: String { get } }
extension StudioSettings.LightRig: StudioChoice {}
extension StudioSettings.Finish: StudioChoice {}
extension StudioSettings.Backdrop: StudioChoice {}

// Render only the requested slide. Keep the CAD viewport, current selection,
// saved camera and in-progress work untouched behind the presentation.
@MainActor
final class StudioPresentation: NSWindow, NSWindowDelegate {
    private static var active: StudioPresentation?
    private weak var document: SceneDocument?
    private var slides: [ViewportPNG.Snapshot] = []
    private var titles: [String] = []
    private let photograph = NSImageView()
    private let caption = NSTextField(labelWithString: "")
    private var current = 0
    private var requested = 0
    private var drawTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?

    override var canBecomeKey: Bool { true }

    static func status(_ document: SceneDocument) -> [String: Any] {
        guard let show = active, show.document === document else { return ["active": false] }
        return ["active": true, "slide": show.current + 1, "count": show.slides.count,
                "title": show.titles[show.current]]
    }

    static func perform(_ action: String, in document: SceneDocument) async throws {
        guard !Application.backgroundTests else {
            throw MCPFailure("Full-screen presentations require a visible MacCad session. Use studio_batch for offscreen images.")
        }
        if action == "present" {
            guard active == nil, let source = document.solidViewport?.window, let screen = source.screen,
                  case .solid(let snapshot) = try document.imageExportRequest(for: .studio).content else {
                throw MCPFailure("Show Photo Studio and close any previous presentation first.")
            }
            let views = document.part.package.manifest.savedCameraViews.filter { $0.pose.studio != nil }
            var frames = [snapshot]
            var names = ["Current view"]
            if !views.isEmpty {
                let shots = try await StudioShots.prepare(document, views: views.map(\.id), variants: [])
                frames += shots.snapshots
                names += shots.entries.map(\.view)
            }
            let image = try await ViewportPNG.image(snapshot, resolution: .hd)
            try Task.checkCancellation()
            guard active == nil, source.isVisible else { throw MCPFailure("The presentation window is unavailable.") }
            let show = StudioPresentation(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            show.slides = frames
            show.titles = names
            show.document = document
            show.delegate = show
            show.isReleasedWhenClosed = false
            show.backgroundColor = .black
            show.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            show.level = .mainMenu
            show.hidesOnDeactivate = true
            NotificationCenter.default.addObserver(show, selector: #selector(StudioPresentation.sourceClosed(_:)),
                                                   name: NSWindow.willCloseNotification, object: source)
            show.photograph.imageScaling = .scaleProportionallyUpOrDown
            show.photograph.frame = NSRect(origin: .zero, size: screen.frame.size)
            show.photograph.autoresizingMask = [.width, .height]
            show.contentView = show.photograph
            show.caption.font = .systemFont(ofSize: 15, weight: .medium)
            show.caption.textColor = .white
            show.caption.drawsBackground = true
            show.caption.backgroundColor = .black.withAlphaComponent(0.76)
            show.caption.isSelectable = false
            show.photograph.addSubview(show.caption)
            show.install(image, index: 0)
            active = show
            show.makeKeyAndOrderFront(nil)
            return
        }
        guard let show = active, show.document === document else {
            throw MCPFailure("Start a presentation for this document first.")
        }
        switch action {
        case "endPresentation": show.close()
        case "nextSlide": try await show.advance(1)
        case "previousSlide": try await show.advance(-1)
        default: throw MCPFailure("Choose a presentation action.")
        }
    }

    private func install(_ image: CGImage, index: Int) {
        current = index
        photograph.image = NSImage(cgImage: image, size: .zero)
        caption.stringValue = "   \(index + 1) / \(slides.count)   ·   \(titles[index])       ← →  Navigate     Esc  Close   "
        caption.sizeToFit()
        caption.setFrameOrigin(NSPoint(x: 25, y: 32))
        caption.isHidden = false
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.caption.isHidden = true
        }
    }

    private func advance(_ step: Int) async throws {
        requested = (requested + step + slides.count) % slides.count
        let target = requested
        let image = try await ViewportPNG.image(slides[target], resolution: .hd)
        try Task.checkCancellation()
        guard Self.active === self, requested == target else { throw CancellationError() }
        install(image, index: target)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: close()
        case 123, 124, 49:
            drawTask?.cancel()
            let step = event.keyCode == 123 ? -1 : 1
            drawTask = Task { [weak self] in
                do { try await self?.advance(step) }
                catch is CancellationError { }
                catch { self?.close(); self?.document?.report(error) }
            }
        default: super.keyDown(with: event)
        }
    }

    @objc private func sourceClosed(_ notification: Notification) { close() }

    func windowWillClose(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
        drawTask?.cancel()
        hideTask?.cancel()
        if Self.active === self { Self.active = nil }
    }
}


private struct StudioPathProof: View {
    let document: SceneDocument
    @Environment(\.dismiss) private var dismiss
    @State private var image: CGImage?
    @State private var completed = 0
    @State private var errorText: String?

    var body: some View {
        let samples = document.studioSettings.pathSamples
        VStack(spacing: 12) {
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else if let errorText {
                    Text(errorText).foregroundStyle(.white).padding()
                } else {
                    ProgressView().controlSize(.large).colorScheme(.dark)
                }
            }
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            HStack {
                Label("Path Trace", systemImage: "camera.aperture").font(.headline)
                Text("HD · \(completed) of \(samples) passes").monospacedDigit().foregroundStyle(.secondary)
                ProgressView(value: Double(completed), total: Double(max(1, samples)))
                Button(completed == samples || errorText != nil ? "Done" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 760)
        .task {
            do {
                guard case .solid(let snapshot) = try document.imageExportRequest(for: .studio).content else {
                    throw ViewportRenderer.Failure.viewportImage
                }
                let final = try await ViewportPNG.image(snapshot, resolution: .hd) { pass, frame in
                    image = frame
                    completed = pass
                }
                image = final
                completed = samples
            } catch is CancellationError {
                return
            } catch {
                image = nil
                errorText = error.localizedDescription
            }
        }
    }
}
