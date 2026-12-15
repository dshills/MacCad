import Foundation
import MacCadCore
import MacCadSketch

/// A local sensitivity experiment changes one driver per rebuild. All other
/// formulas must stay intact, including the representation of other drivers.
@MainActor struct DesignProbes {
    typealias Object = MacCadMCP.Object
    private struct Step: Decodable {
        let name: String
        let step: Double
    }
    private let units: [String]
    private let nominal: [Double]
    let axes: [DesignStudy.Axis]

    init(_ args: MacCadMCP.Arguments, in m: PartManifest) throws {
        let definitions = m.parameters ?? []
        let inputs: [Step]
        if let explicit: [Step] = try args.optional("probes") {
            guard args.values["stepMM"] == nil else { throw MCPFailure("Supply probes or stepMM, not both.") }
            inputs = explicit
        } else {
            let amount: Double = try args.optional("stepMM") ?? 0.01
            inputs = try definitions.compactMap { p in
                guard p.kind == .length, !m.isParameterLocked(p.name), try p.formula.references().isEmpty else { return nil }
                return Step(name: p.name, step: amount)
            }
        }
        guard (1...16).contains(inputs.count), Set(inputs.map(\.name)).count == inputs.count else {
            throw MCPFailure("Found \(inputs.count) inputs. Specify 1–16 distinct unlocked drivers using probes.")
        }
        let values = try m.parameterValues()
        var axes = [DesignStudy.Axis](), nominal = [Double](), units = [String]()
        for input in inputs {
            guard let definition = definitions.first(where: { $0.name == input.name }),
                  !m.isParameterLocked(input.name), try definition.formula.references().isEmpty,
                  let value = values[input.name] else {
                throw MCPFailure("Choose an independent unlocked driver instead of “\(input.name)”.")
            }
            let center = definition.kind == .angle ? value.value * 180 / .pi : value.value
            let low = center - input.step, high = center + input.step
            guard low < center, center < high, (high - low).isFinite else {
                throw MCPFailure("Use a positive finite step with distinct endpoints for “\(input.name)”.")
            }
            units.append(definition.kind == .length ? "mm" : definition.kind == .angle ? "degrees" : "number")
            nominal.append(center)
            axes.append(.init(name: input.name, values: [low, high]))
        }
        self.axes = axes
        self.units = units
        self.nominal = nominal
    }

    var grid: [[Double]] {
        axes.indices.flatMap { i in
            axes[i].values.map { value in
                var row = nominal
                row[i] = value
                return row
            }
        }
    }

    func effects(_ key: String, baseline: Object?, rows: [Object]) -> [Object] {
        let base = baseline?[key] as? Double
        func measured(_ index: Int) -> Double? {
            guard rows[index]["status"] as? String == "feasible" else { return nil }
            return (rows[index]["metrics"] as? Object)?[key] as? Double
        }
        return axes.indices.map { i -> Object in
            let low = i * 2, high = low + 1
            let a = axes[i]
            var effect: Object = ["name": a.name, "inputUnit": units[i], "nominal": nominal[i],
                                  "lowIndex": low, "highIndex": high, "lowInput": a.values[0], "highInput": a.values[1],
                                  "complete": false]
            guard let base, (baseline?["problems"] as? [String])?.isEmpty == true,
                  let x = measured(low), let y = measured(high) else { return effect }
            let slope = (y - x) / (a.values[1] - a.values[0])
            let impact = max(abs(y - base), abs(x - base))
            guard impact.isFinite, slope.isFinite else { return effect }
            effect["lowOutput"] = x
            effect["highOutput"] = y
            effect["lowChange"] = x - base
            effect["highChange"] = y - base
            effect["slope"] = slope
            effect["maxAbsoluteChange"] = impact
            effect["complete"] = true
            return effect
        }.sorted {
            let lhs = $0["maxAbsoluteChange"] as? Double ?? -1
            let rhs = $1["maxAbsoluteChange"] as? Double ?? -1
            return lhs > rhs
        }
    }
}
