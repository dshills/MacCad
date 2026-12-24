import Foundation
import MacCadSketch

/// A stack stores references and assumptions. Lengths are always resolved on the current assembly.
public struct AxialToleranceStudy: Codable, Sendable, Equatable {
    public enum Direction: String, Codable, CaseIterable, Sendable { case add, subtract }
    public enum Distribution: String, Codable, CaseIterable, Sendable { case normal, uniform }
    public struct Term: Codable, Sendable, Equatable {
        public let body: CADID, firstFace: String, secondFace: String
        public var direction: Direction
        public var deviationsMM: SIMD2<Double>
        public var processGroup: String?
        public var distribution: Distribution?

        public init(body: CADID, firstFace: String, secondFace: String, direction: Direction,
                    deviationsMM: SIMD2<Double>, processGroup: String? = nil, distribution: Distribution? = nil) {
            self.body = body; self.firstFace = firstFace; self.secondFace = secondFace
            self.direction = direction; self.deviationsMM = deviationsMM
            self.processGroup = processGroup; self.distribution = distribution
        }
    }
    public var terms: [Term]
    public var targetMM: SIMD2<Double>
    public var stiffnessNPerMM: Double?
    public var distribution: Distribution
    public var samples, seed: Int

    public init(terms: [Term] = [], targetMM: SIMD2<Double> = [0, 0.1], stiffnessNPerMM: Double? = nil,
                distribution: Distribution = .normal, samples: Int = 10000, seed: Int = 29) {
        self.terms = terms; self.targetMM = targetMM; self.stiffnessNPerMM = stiffnessNPerMM
        self.distribution = distribution; self.samples = samples; self.seed = seed
    }

    public func validate() throws {
        guard (2...32).contains(terms.count), targetMM.x < targetMM.y,
              max(abs(targetMM.x), abs(targetMM.y)) <= 100000,
              (1000...100000).contains(samples), (0...2147483647).contains(seed),
              stiffnessNPerMM.map({ (1e-9...1e12).contains($0) }) ?? true else {
            throw SketchError.invalid("Use 2–32 dimensions, increasing target limits, 1,000–100,000 samples, a 31-bit nonnegative seed and positive stiffness.")
        }
        var groups = [String: Distribution]()
        for term in terms {
            guard term.firstFace != term.secondFace, [term.firstFace, term.secondFace].allSatisfy({ (1...4096).contains($0.utf8.count) }),
                  (-1e6...0).contains(term.deviationsMM.x), (0...1e6).contains(term.deviationsMM.y) else {
                throw SketchError.invalid("Each dimension needs two distinct faces and signed deviations spanning zero.")
            }
            if let group = term.processGroup {
                let model = term.distribution ?? distribution
                guard (1...64).contains(group.count), group == group.trimmingCharacters(in: .whitespacesAndNewlines),
                      groups[group] == nil || groups[group] == model else {
                    throw SketchError.invalid("Use one distribution per shared process and names of 1–64 characters without surrounding spaces.")
                }
                groups[group] = model
            }
        }
    }

    public static func validateSaved(_ saved: [String: Self]?) throws {
        guard let saved else { return }
        guard saved.count <= 32 else { throw SketchError.invalid("Store at most 32 assembly tolerance studies.") }
        for (name, study) in saved {
            guard (1...80).contains(name.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw SketchError.invalid("Name each study using 1–80 characters without surrounding spaces.")
            }
            try study.validate()
        }
    }
}
