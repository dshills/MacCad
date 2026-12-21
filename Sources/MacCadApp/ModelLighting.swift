import Foundation
import MacCadCore
import SwiftUI

/// A display choice for a modeling window. Never applied to the saved Studio rig or the camera lens.
enum ModelLighting: String, CaseIterable, Sendable {
    case automatic, daylight, midnight, amber, realism, classic

    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .automatic: "circle.lefthalf.filled"
        case .daylight: "sun.max"
        case .midnight: "moon.stars"
        case .amber: "sun.haze"
        case .realism: "camera.aperture"
        case .classic: "cube"
        }
    }

    func settings(light: Bool, edges: Bool, paper: SIMD3<Float>? = nil) -> StudioSettings? {
        guard self != .classic else { return nil }
        let choice = self == .automatic ? (light ? Self.daylight : .midnight) : self
        var rig = StudioSettings.Preset.gallery.settings
        rig.forModel = true
        rig.showsModelEdges = edges
        rig.environment = .atelier
        rig.environmentRotation = 26
        rig.filmStrength = 66
        rig.softboxSize = 112
        switch choice {
        case .daylight:
            rig.environment = .atrium
            rig.environmentIntensity = 64
            rig.softboxShape = .wide
            rig.gradientStart = OpaqueSRGB(180, 199, 214)
            rig.gradientEnd = OpaqueSRGB(247, 249, 250)
            rig.gradientAngle = 15
            rig.exposure = -0.22
        case .midnight, .realism:
            rig.environmentIntensity = 83
            rig.softboxShape = .strip
            rig.gradientStart = OpaqueSRGB(6, 11, 20)
            rig.gradientEnd = OpaqueSRGB(48, 66, 91)
            rig.gradientAngle = 25
            rig.rimIntensity = 148
            rig.fillIntensity = 78
            rig.exposure = -0.27
        case .amber:
            rig.environment = .foundry
            rig.environmentIntensity = 72
            rig.lightRotation = -22
            rig.softboxShape = .tall
            rig.keyFilter = OpaqueSRGB(255, 234, 203)
            rig.gradientStart = OpaqueSRGB(25, 18, 22)
            rig.gradientEnd = OpaqueSRGB(114, 84, 65)
            rig.gradientAngle = -18
            rig.exposure = -0.18
        default: break
        }
        if self == .automatic, let paper {
            func tint(_ value: Float) -> OpaqueSRGB {
                func channel(_ c: Float) -> UInt8 { UInt8(clamping: Int(((c + value) * 255).rounded())) }
                return OpaqueSRGB(channel(paper.x), channel(paper.y), channel(paper.z))
            }
            rig.gradientStart = tint(light ? -0.12 : -0.025)
            rig.gradientEnd = tint(light ? 0.02 : 0.14)
        }
        if self == .realism && StudioSettings.rayTracingSupported {
            rig.rayTracing = true
            rig.pathSamples = 12
            rig.shadowQuality = .fast
            rig.reflectionQuality = .mirror
            rig.reflectionDepth = 2
            rig.showsAmbientOcclusion = true
            rig.occlusionRadiusMM = 5
            rig.colorBounce = 36
        }
        return rig
    }
}

extension SceneDocument {
    var canLightModel: Bool {
        !showsStudio && blueprintSplit == nil && viewportSection == nil && !showsSketchCanvas && !part.bodies.isEmpty
    }

    func viewportLighting(light: Bool, increasedContrast: Bool, paper: SIMD3<Float>? = nil) -> StudioSettings? {
        if let studio = effectiveStudioSettings { return liveLight.apply(to: studio) }
        guard canLightModel, !increasedContrast else { return nil }
        return liveLight.apply(to: modelLighting.settings(light: light, edges: modelEdges || viewportShowsTangentEdges, paper: paper))
    }
}

struct ModelLightingMenu: View {
    @ObservedObject var document: SceneDocument
    var body: some View {
        Menu {
            Picker("Model Lighting", selection: $document.modelLighting) {
                ForEach(ModelLighting.allCases, id: \.self) { look in
                    Label(look.title, systemImage: look.icon).tag(look)
                }
            }.pickerStyle(.inline)
            Divider()
            Toggle("Show Model Edges", isOn: Binding(
                get: { document.modelEdges || document.modelLighting == .classic || document.viewportShowsTangentEdges },
                set: { document.modelEdges = $0 }))
                .disabled(document.modelLighting == .classic || document.viewportShowsTangentEdges)
        } label: {
            Label("Model Lighting", systemImage: document.modelLighting.icon)
        }
        .disabled(!document.canLightModel)
        .help("Light the editable model. Automatic follows the workspace theme. Classic keeps the original edge view.")
    }
}
