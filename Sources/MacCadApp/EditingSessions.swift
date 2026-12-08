import Foundation
import MacCadCore
import MacCadSketch

struct SketchSession {
    var id = CADID()
    var name = "Sketch"
    let frame: SketchFrame
    let support: FeatureInput
    var draft = SketchDraft()
    var status: SketchSolution.Status?
    var enabled = true
}

struct ModelCommand {
    enum Kind: String, CaseIterable {
        case extrude = "Extrude"
        case cut = "Cut"
        case revolve = "Revolve"
        case boolean = "Boolean"
        case fillet = "Fillet"
        case chamfer = "Chamfer"
        case transform = "Move / Rotate"

        var usesProfile: Bool { self == .extrude || self == .cut || self == .revolve }
        var usesEdges: Bool { self == .fillet || self == .chamfer }
    }

    var id = CADID()
    var name: String?
    var enabled = true
    let kind: Kind
    var profile: CADID?
    var target: BodyVersion?
    var amount: String
    var storedAmount: Double?
    var direction = ExtrudeParameters.Direction.normal
    var edges: [String] = []
    var mode = ExtrudeParameters.Mode.newBody
    var axis: CADID?
    var tool: BodyVersion?
    var operation = BooleanOperation.union
    var rotation = ["0", "0", "0"]
    var translation = ["0", "0", "0"]
    var storedTransform: RigidTransform?

    var needsTarget: Bool { !kind.usesProfile || kind == .cut || mode != .newBody }
    var amountLabel: String {
        switch kind {
        case .fillet: "Radius"
        case .revolve: "Angle (degrees)"
        default: "Distance"
        }
    }

    func feature(unit: LengthUnit) throws -> Feature {
        var inputs: [FeatureInput] = []
        if kind.usesProfile {
            guard let profile else { throw SketchError.invalid("Select a closed sketch profile.") }
            inputs.append(.profile(profile))
        }
        if needsTarget {
            guard let target else { throw SketchError.invalid("Select a target body.") }
            inputs.append(.target(target))
        }
        let parameters: Feature.Parameters
        switch kind {
        case .extrude, .cut:
            let mode = kind == .cut ? .cut : self.mode
            parameters = .extrude(.init(distance: try length(unit), direction: direction, mode: mode))
        case .revolve:
            guard let axis else { throw SketchError.invalid("Select a construction line as the axis.") }
            let angle = try storedAmount.flatMap { Self.angleText($0) == amount ? $0 : nil } ?? Dimensions.angle(amount)
            guard (1e-6...2 * Double.pi).contains(abs(angle)) else {
                throw SketchError.invalid("Enter a nonzero angle up to 360°.")
            }
            parameters = .revolve(.init(angle: angle, mode: mode, axisEntityId: axis))
        case .fillet, .chamfer:
            guard let target, !edges.isEmpty else { throw SketchError.invalid("Select at least one edge.") }
            inputs += edges.map { .edge(target, $0) }
            let distance = try length(unit)
            parameters = kind == .fillet ? .fillet(distance) : .chamfer(distance)
        case .boolean:
            guard let tool, tool.bodyId != target?.bodyId else { throw SketchError.invalid("Select a different body as the tool.") }
            inputs.append(.tool(tool))
            parameters = .boolean(operation)
        case .transform:
            let angles = try rotation.enumerated().map { index, text in
                if let value = storedTransform?.rotation[index], Self.angleText(value) == text { return value }
                return try Dimensions.angle(text)
            }
            let offsets = try translation.enumerated().map { index, text in
                if let value = storedTransform?.translation[index], Dimensions.format(value, unit: unit) == text { return value }
                return try Dimensions.length(text, unit: unit)
            }
            parameters = .transform(.init(rotation: SIMD3(angles), translation: SIMD3(offsets)))
        }
        return Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled)
    }

    static func angleText(_ radians: Double) -> String {
        (radians / .pi * 180).formatted(.number.precision(.fractionLength(0...9)).grouping(.never))
    }

    private func length(_ unit: LengthUnit) throws -> Double {
        let value = try storedAmount.flatMap { Dimensions.format($0, unit: unit) == amount ? $0 : nil }
            ?? Dimensions.length(amount, unit: unit)
        guard (0.001...100_000).contains(value) else { throw SketchError.invalid("Enter a positive modeling dimension.") }
        return value
    }
}
