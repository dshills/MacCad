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
    enum Kind: String { case extrude = "Extrude", cut = "Cut", fillet = "Fillet" }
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

    func feature(unit: LengthUnit) throws -> Feature {
        let value: Double
        if let storedAmount, amount == Dimensions.format(storedAmount, unit: unit) {
            value = storedAmount
        } else {
            value = try Dimensions.length(amount, unit: unit)
        }
        guard (0.001...100_000).contains(value) else { throw SketchError.invalid("Enter a positive modeling dimension.") }
        var inputs: [FeatureInput] = []
        let parameters: Feature.Parameters
        if kind == .fillet {
            guard let target, !edges.isEmpty else { throw SketchError.invalid("Select at least one edge to fillet.") }
            inputs = [.target(target)] + edges.map { .edge(target, $0) }
            parameters = .fillet(value)
        } else {
            guard let profile else { throw SketchError.invalid("Select a closed sketch profile.") }
            inputs = [.profile(profile)]
            if kind == .cut {
                guard let target else { throw SketchError.invalid("Select the body to cut.") }
                inputs.append(.target(target))
            }
            parameters = .extrude(ExtrudeParameters(distance: value, direction: direction, mode: kind == .cut ? .cut : .newBody))
        }
        return Feature(parameters, inputs: inputs, name: name, id: id, enabled: enabled)
    }
}
