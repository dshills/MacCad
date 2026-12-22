import XCTest
@testable import MacCad

/// MOD-87. Independent beam and thin-ring formulas, then spectral checks on the
/// actual export path. These tests never open an audio device.
final class MechanicalAcousticsTests: XCTestCase {
    typealias A = MechanicalAcoustics

    func testGeometryAndMaterialTuning() throws {
        let scale = sqrt(200e9 / (12 * 7850.0)) / (2 * Double.pi) * 0.001 / 0.01
        for (kind, factor) in [(A.Kind.tine,3.51601527), (.bar,22.37328545), (.bell,24/sqrt(5.0))] {
            let f = A.frequencyHz(lengthMM:100,thicknessMM:1,kind:kind)
            XCTAssertEqual(f,scale*factor,accuracy:0.0001)
            XCTAssertEqual(A.frequencyHz(lengthMM:200,thicknessMM:1,kind:kind),f/4,accuracy:0.0001)
            for material in A.Material.allCases {
                let current = A.Resonator(kind:kind,material:material,lengthMM:120,thicknessMM:1.5)
                XCTAssertEqual(try current.tuned(to:440).hz,440,accuracy:1e-8)
                XCTAssertTrue(current.modes.last! > current.hz)
            }
        }
        let brass = A.frequencyHz(lengthMM:100,thicknessMM:1,material:.brass)
        XCTAssertLessThan(brass,A.frequencyHz(lengthMM:100,thicknessMM:1))
        XCTAssertThrowsError(try A.Resonator(kind:.bar,material:.steel,lengthMM:10,thicknessMM:3).validate())
    }

    func testTimeAlignedAudioAndSpectrum() throws {
        let note = A.Strike(seconds:0.25,hz:440,kind:.tine)
        let wav = try A.wav(strikes:[note],duration:1)
        XCTAssertEqual(wav.count,44+2*48000)
        XCTAssertEqual(String(decoding:wav[8..<12],as:UTF8.self),"WAVE")
        let samples = wav.dropFirst(44).withUnsafeBytes { bytes in
            (0..<48000).map { Double(bytes.loadUnaligned(fromByteOffset:2*$0,as:Int16.self)) }
        }
        XCTAssertTrue(samples[..<12000].allSatisfy { $0 == 0 })
        XCTAssertGreaterThan(samples[12000..<14400].max()!,5000)
        XCTAssertLessThan(samples.suffix(2400).max()!,2500)
        func power(_ frequency:Double) -> Double {
            var x=0.0, y=0.0
            for i in 12000..<24000 {
                let a = Double(i) * frequency * Double.pi / 24000
                x += samples[i]*cos(a)
                y += samples[i]*sin(a)
            }
            return x*x + y*y
        }
        XCTAssertGreaterThan(power(440),100*power(400))
        XCTAssertThrowsError(try A.wav(strikes:[note],duration:0.25))
        XCTAssertThrowsError(try A.wav(strikes:[.init(seconds:0,hz:.infinity)],duration:2))
        XCTAssertThrowsError(try A.wav(strikes:[note],duration:61))
    }
}
