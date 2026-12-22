import Foundation

/// MOD-87. First bending modes of an ideal uniform beam, or in-plane flexure of
/// a thin, freely suspended circular rim. Mechanical inputs are independent of
/// cosmetic body finishes. The audio model adds illustrative decay and attack.
enum MechanicalAcoustics {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case bar, tine, bell

        var label: String {
            switch self {
            case .bar: "Free bar"
            case .tine: "Clamped tine"
            case .bell: "Bell rim"
            }
        }

        /// β² for free/free and fixed/free boundaries. For the circular ring,
        /// convert R⁻² to D⁻². Mode 1 is rigid motion and omitted.
        var factors: [Double] {
            switch self {
            case .bar:
                [4.730040744862704, 7.853204624095838, 10.99560783800167].map { $0 * $0 }
            case .tine:
                [1.875104068711961, 4.694091132974175, 7.854757438237613].map { $0 * $0 }
            case .bell:
                [2.0,3,4,5].map { (n: Double) -> Double in 4*n*(n*n-1)/sqrt(n*n+1) }
            }
        }
    }

    enum Material: String, CaseIterable, Codable, Sendable {
        case steel, aluminum, brass, bronze, maple

        // Nominal parameters in Pa and kg/m³. Decay is a voicing choice.
        var properties: (modulus: Double, density: Double, decay: Double) {
            switch self {
            case .steel: (200e9,7850,2.2)
            case .aluminum: (69e9,2700,1.65)
            case .brass: (100e9,8500,1.35)
            case .bronze: (110e9,8800,2.9)
            case .maple: (12e9,700,0.52)
            }
        }
    }

    // f = β² /(2π L²) × √(EI/ρA), with I/A = h²/12 for a rectangular section.
    private static func scale(_ kind: Kind, _ material: Material) -> Double {
        let p = material.properties
        return 1000 * kind.factors[0] * sqrt(p.modulus / (12 * p.density)) / (2 * .pi)
    }

    static func lengthMM(hz: Double, thicknessMM: Double, kind: Kind = .bar, material: Material = .steel) -> Double {
        sqrt(scale(kind,material) * thicknessMM / hz)
    }

    static func frequencyHz(lengthMM: Double, thicknessMM: Double, kind: Kind = .bar, material: Material = .steel) -> Double {
        scale(kind,material) * thicknessMM / (lengthMM * lengthMM)
    }

    struct Resonator: Sendable {
        let kind: Kind
        let material: Material
        let lengthMM: Double
        let thicknessMM: Double

        func validate() throws {
            guard (0.1...10000).contains(lengthMM), (0.01...100).contains(thicknessMM),
                  lengthMM >= thicknessMM*10 else {
                throw Invalid("Use a span of 0.1–10,000 mm, at least ten times the section thickness (0.01–100 mm).")
            }
        }
        var hz: Double {
            frequencyHz(lengthMM:lengthMM, thicknessMM:thicknessMM, kind:kind, material:material)
        }
        var modes: [Double] {
            let first = hz, factors = kind.factors
            return factors.map { $0 * first / factors[0] }
        }
        func tuned(to targetHz: Double) throws -> Self {
            try validate()
            guard pitchRange.contains(targetHz) else { throw Invalid("Choose a target between 20 and 16,000 Hz.") }
            let span = MechanicalAcoustics.lengthMM(hz: targetHz, thicknessMM: thicknessMM, kind: kind, material: material)
            let tuned = Self(kind:kind, material:material, lengthMM:span, thicknessMM:thicknessMM)
            try tuned.validate()
            return tuned
        }
    }

    struct Invalid: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    struct Strike: Sendable {
        let seconds: Double
        let hz: Double
        let strength: Double
        let kind: Kind
        let material: Material

        init(seconds: Double, hz: Double, strength: Double = 0.8, kind: Kind = .bar, material: Material = .steel) {
            self.seconds = seconds
            self.hz = hz
            self.strength = strength
            self.kind = kind
            self.material = material
        }
    }

    static let pitchRange = 20.0...16000
    static let sampleRate = 48000

    /// Render the same strike timeline for live previews and movie exports.
    /// A damped oscillator recurrence avoids per-sample trigonometric calls.
    static func wav(strikes: [Strike], duration: Double) throws -> Data {
        guard (0.01...60).contains(duration), strikes.count <= 2048 else {
            throw Invalid("Use a 0.01–60 second clip with up to 2,048 strikes.")
        }
        let rate = Double(sampleRate)
        let count = Int((rate * duration).rounded())
        var mix = [Double](repeating:0, count:count)
        for strike in strikes {
            try Task.checkCancellation()
            guard strike.seconds >= 0, strike.seconds < duration,
                  pitchRange.contains(strike.hz), (0...1).contains(strike.strength) else {
                throw Invalid("Place strikes inside the clip with 20–16,000 Hz tones and strength from 0 to 1.")
            }
            if strike.strength == 0 { continue }
            let start = min(count-1, Int((strike.seconds * rate).rounded()))
            let factors = strike.kind.factors
            let decay = strike.material.properties.decay * (strike.kind == .bell ? 1.5 : 1)
            for (mode, factor) in factors.enumerated() {
                let frequency = strike.hz * factor / factors[0]
                guard frequency < 20000 else { continue }
                let angle = frequency * (2 * .pi / rate)
                let frames = Int(decay * rate / (1 + Double(mode)*0.75))
                let damping = exp(log(0.001) / Double(frames))
                let a = 2 * cos(angle) * damping, b = damping * damping
                let gain = strike.strength * [0.5,0.19,0.09,0.05][mode]
                let stop = min(count, start + frames)
                var old = 0.0, value = gain * sin(angle)
                // Only the first 72 samples need the attack envelope.
                var i = start
                while i < stop && i < start+72 {
                    mix[i] += value * (Double(i-start)/72)
                    (old,value) = (value,a*value - b*old)
                    i += 1
                }
                while i < stop {
                    mix[i] += value
                    (old,value) = (value,a*value - b*old)
                    i += 1
                }
            }
        }
        let byteCount = UInt32(count * 2)
        var data = Data(capacity:44 + count * 2)
        func word<T: FixedWidthInteger>(_ x: T) {
            var le = x.littleEndian
            withUnsafeBytes(of:&le) { data.append(contentsOf:$0) }
        }
        data.append(contentsOf:"RIFF".utf8)
        word(byteCount+36)
        data.append(contentsOf:"WAVEfmt ".utf8)
        word(UInt32(16))
        word(UInt16(1)) // linear PCM
        word(UInt16(1)) // mono
        word(UInt32(sampleRate))
        word(UInt32(sampleRate*2))
        word(UInt16(2))
        word(UInt16(16))
        data.append(contentsOf:"data".utf8)
        word(byteCount)
        let offset = data.count
        data.count += count * 2
        try data.withUnsafeMutableBytes { bytes in
            let output = UnsafeMutableBufferPointer(rebasing: bytes.bindMemory(to: Int16.self).dropFirst(offset/2))
            for i in mix.indices {
                if i % sampleRate == 0 { try Task.checkCancellation() }
                let fade = min(1,Double(count-1-i)/480)
                output[i] = Int16((tanh(mix[i]) * fade * 32767).rounded()).littleEndian
            }
        }
        return data
    }
}
