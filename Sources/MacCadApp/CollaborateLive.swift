import SwiftUI
import MacCadCore

/// A window-only grade. Always start from the original rig, including its
/// lens, environment, shadow settings and any designer-specified gels.
struct LiveLight: Equatable, Sendable {
    var warmth = 0.0
    var exposureEV = 0.0

    func apply(to original: StudioSettings?) -> StudioSettings? {
        guard self != LiveLight(), var rig = original else { return original }
        let strength = min(1, abs(warmth) / 100)
        let tint = warmth < 0 ? SIMD3<Double>(0.52, 0.81, 1) : SIMD3<Double>(1, 0.74, 0.40)
        func gel(_ base: OpaqueSRGB, _ amount: Double) -> OpaqueSRGB {
            func channel(_ input: UInt8, _ i: Int) -> UInt8 {
                UInt8(clamping: Int((Double(input) * (1 + (tint[i] - 1) * amount * strength)).rounded()))
            }
            return OpaqueSRGB(channel(base.red, 0), channel(base.green, 1), channel(base.blue, 2))
        }
        rig.keyFilter = gel(rig.keyFilter, 0.88)
        rig.fillFilter = gel(rig.fillFilter, 1)
        rig.rimFilter = gel(rig.rimFilter, 0.56)
        if let gradient = rig.gradient, strength > 0 {
            rig.backdrop = .customGradient
            rig.gradientStart = gel(gradient.start, 0.75)
            rig.gradientEnd = gel(gradient.end, 0.75)
        }
        rig.exposure += exposureEV + 0.25 * strength
        return rig
    }

    var object: MCPServer.Object { ["warmth": warmth, "exposureEV": exposureEV] }

}

extension SceneDocument {
    var canAdjustLiveLight: Bool {
        effectiveStudioSettings != nil || (canLightModel && modelLighting != .classic)
    }
}

extension CollaborationFrame {
    func dimensions(of hit: Hit) -> SIMD3<Double>? {
        guard let bounds = part.assembledBody(hit.pick.version)?.scene.properties else { return nil }
        return bounds.maximum - bounds.minimum
    }
}

struct LiveLightStrip: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var draft: CollaborateDraft
    @ObservedObject var session: Collaboration
    @State private var exposure = false

    var body: some View {
        let light = document.liveLight
        let value = exposure ? light.exposureEV : light.warmth
        HStack(spacing: 10) {
            Picker("Light control", selection: $exposure) {
                Text("Warmth").tag(false)
                Text("Exposure").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Image(systemName: exposure ? "sun.min" : "snowflake").foregroundStyle(.cyan)
            Slider(value: Binding(get: { value }, set: { newValue in
                var next = document.liveLight
                if exposure { next.exposureEV = newValue } else { next.warmth = newValue }
                draft.setLight(next)
            }), in: exposure ? -2...2 : -100...100, step: exposure ? 0.05 : 1)
                .tint(exposure ? Color.mint : Color.cyan)
                .accessibilityLabel(exposure ? "Light exposure" : "Light warmth")
            Image(systemName: exposure ? "sun.max.fill" : "sun.horizon.fill").foregroundStyle(.orange)
            Text(String(format: exposure ? "%+.2f EV" : "%+.0f", value))
                .monospacedDigit().font(.caption.weight(.medium)).frame(minWidth: 38)
            Button { draft.setLight(.init()) } label: { Image(systemName: "arrow.counterclockwise") }
                .help("Restore original lighting").accessibilityLabel("Reset lighting")
                .disabled(light == .init())
        }.buttonStyle(.plain).controlSize(.small)
        .disabled(!document.canAdjustLiveLight || session.activeRequestID != nil || draft.frame != nil)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
    }
}

struct LiveFinishStrip: View {
    @ObservedObject var draft: CollaborateDraft
    private static let palette: [BodyAppearancePreset] = [.turnedBrass, .polishedSteel, .copper, .ceramicIvory, .cobaltMetallic, .walnut]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.palette, id: \.self) { preset in
                Button { draft.previewFinish(preset) } label: {
                    if let image = BodyFinishPalette.swatch(for: preset) {
                        Image(nsImage: image).resizable().frame(width: 22, height: 22)
                            .padding(3).overlay(Circle().strokeBorder(draft.finish == preset ? Color.mint : .clear, lineWidth: 2))
                    }
                }.accessibilityLabel(preset.displayName).help("Preview " + preset.displayName)
            }
            Menu {
                ForEach(BodyAppearancePreset.allCases, id: \.self) { preset in
                    Button { draft.previewFinish(preset) } label: { BodyFinishPalette.label(preset) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden).accessibilityLabel("All finishes")
            Spacer(minLength: 0)
            if let preset = draft.finish {
                Text(preset.displayName).lineLimit(1).font(.callout.weight(.medium))
                Button("Cancel") { draft.previewFinish(nil) }.buttonStyle(.bordered)
                Button("Apply") { draft.perform { try draft.applyFinish() } }
                    .buttonStyle(.borderedProminent).disabled(!draft.finishReady)
            } else if let pin = draft.pin, let first = pin.targets.first {
                if Set(pin.targets.map(\.bodyID)).count == 1, let d = pin.frame.dimensions(of: first) {
                    Text(String(format: "%.2f × %.2f × %.2f mm", d.x, d.y, d.z))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).help("Body bounds along X, Y and Z")
                } else {
                    Text("Preview on \(Set(pin.targets.map(\.bodyID)).count) parts")
                }
            }
        }.font(.caption).buttonStyle(.plain).controlSize(.small)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }
}
