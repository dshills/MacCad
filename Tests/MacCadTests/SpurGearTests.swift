import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SpurGearTests: XCTestCase {
    func testSpurGearDimensionsAndWireValidation() throws {
        let gear = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10)
        XCTAssertEqual(gear.pitchDiameter, 48)
        XCTAssertEqual(gear.rootDiameter, 43)
        XCTAssertEqual(gear.outsideDiameter, 52)
        XCTAssertEqual(gear.maximumBoreDiameter, 42.8)
        XCTAssertEqual(SpurGearParameters.pressureAngle, .pi / 9, accuracy: 1e-14)
        let data = try JSONEncoder().encode(gear)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SpurGearParameters.self, from: data), gear)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, value): (String, Any) in [("teeth", 17), ("module", 0.49), ("faceWidth", 1001),
                                             ("boreDiameter", 42.81), ("unrecognized", true)] {
            var invalid = record
            invalid[key] = value
            let malformed = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try decoder.decode(SpurGearParameters.self, from: malformed), key)
        }
        func bore(_ diameter: Double) throws -> SpurGearParameters {
            try .init(teeth: 24, module: 2, faceWidth: 8, boreDiameter: diameter)
        }
        XCTAssertNoThrow(try bore(gear.maximumBoreDiameter))
        XCTAssertNoThrow(try bore(0.002))
        for diameter in [-1, 0.001, gear.maximumBoreDiameter.nextUp, Double.nan] {
            XCTAssertThrowsError(try bore(diameter)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearBore])
            }
        }
    }

    func testSpurGearFlanksMatchTheInvoluteThroughThePitchPoint() throws {
        let alpha = Double.pi / 9
        for teeth in SpurGearParameters.teethRange {
            let gear = try SpurGearParameters(teeth: teeth, module: 5, faceWidth: 8)
            let outline = try gear.profile(id: CADID()).entities.map(\.curve)
            let pitch = gear.pitchDiameter / 2, base = pitch * cos(alpha)
            let halfPitchTooth = Double.pi / (2 * Double(teeth))
            let spans = outline.filter { $0.kind == .spline }
            XCTAssertEqual(spans.count, teeth * 8)
            XCTAssertEqual(outline.filter { $0.kind == .arc }.count, 2 * teeth)
            XCTAssertEqual(outline.filter { $0.kind == .line }.count, teeth <= 41 ? 2 * teeth : 0)
            // Use the polar equation of an involute, independently of the Cartesian fit.
            let rootRoll = sqrt(max(0, pow(gear.rootDiameter / (2 * base), 2) - 1))
            let pitchRoll = tan(alpha)
            let tipRoll = sqrt(pow(gear.outsideDiameter / (2 * base), 2) - 1)
            let knots = [rootRoll, (rootRoll + pitchRoll) / 2, pitchRoll, (pitchRoll + tipRoll) / 2, tipRoll]
            var maxError = 0.0
            for (index, span) in spans.prefix(8).enumerated() {
                guard case .spline(let a, let b, let c, let d) = span else { return XCTFail("Missing involute span.") }
                let lower = index < 4
                let i = lower ? index : 7 - index
                for sample in 0...16 {
                    let u = Double(sample) / 16, v = 1 - u
                    let first = (v * v * v) * a + (3 * v * v * u) * b
                    let last = (3 * v * u * u) * c + (u * u * u) * d
                    let t = lower ? v * knots[i] + u * knots[i + 1] : u * knots[i] + v * knots[i + 1]
                    let radius = base * sqrt(1 + t * t)
                    let angle = halfPitchTooth + (pitchRoll - alpha) - (t - atan(t))
                    let expected = radius * Point2(cos(angle), lower ? -sin(angle) : sin(angle))
                    maxError = max(maxError, simd_distance(first + last, expected))
                }
                if i == 1 {
                    let expectedPitch = pitch * Point2(cos(halfPitchTooth), lower ? -sin(halfPitchTooth) : sin(halfPitchTooth))
                    assertDistance(lower ? d : a, expectedPitch, accuracy: 1e-10)
                }
            }
            XCTAssertLessThan(maxError, 0.001, "\(teeth) teeth")
        }
    }

    func testSpurGearCurveReferencesSurviveResizingAndAddingABore() throws {
        let id = CADID()
        let blank = try SpurGearParameters(teeth: 24, module: 1, faceWidth: 4).profile(id: id)
        let resized = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10).profile(id: id)
        XCTAssertEqual(resized.entities.filter { $0.curve.kind != .circle }.map(\.id), blank.entities.map(\.id))
        XCTAssertEqual(Set(resized.entities.map(\.id)).count, resized.entities.count)
        XCTAssertEqual(resized.entities.last?.curve, .circle(center: .zero, radius: 5))
    }

    func testSpurGearExtrudesAtRangeEndsAndAcrossTheBaseCircleTransition() async throws {
        let service = geometry
        // At 41 teeth the root is just below the base circle. At 42 the involute
        // starts directly on the root and no radial extensions are present.
        let cases = [
            try SpurGearParameters(teeth: 18, module: 0.5, faceWidth: 0.1, boreDiameter: 2),
            try SpurGearParameters(teeth: 41, module: 0.5, faceWidth: 4),
            try SpurGearParameters(teeth: 42, module: 2, faceWidth: 6, boreDiameter: 12),
            try SpurGearParameters(teeth: 60, module: 5, faceWidth: 8)
        ]
        for gear in cases {
            let profile = try gear.profile(id: CADID())
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: gear.faceWidth)
            XCTAssertEqual(solids.count, 1)
            let solid = try XCTUnwrap(solids.first?.solid)
            let properties = try await service.properties(of: solid)
            let (area, flankLength) = nominalSection(gear)
            // Bound the swept area difference by the 0.001 mm flank error on both sides of each tooth.
            let tolerance = 2 * Double(gear.teeth) * flankLength * 0.001 * gear.faceWidth
            assertSolid(properties, volume: area * gear.faceWidth, volumeAccuracy: tolerance, "\(gear.teeth) teeth")
            XCTAssertEqual(properties.maximum.x, gear.outsideDiameter / 2, accuracy: 1e-5)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, gear.faceWidth, accuracy: 1e-5)
            if gear.teeth == 18 {
                let exchanged = try await roundTripSTEP(solid, named: "Spur Gear.step", geometry: service)
                let imported = try await service.properties(of: exchanged)
                assertSolid(imported, volume: properties.volume, volumeAccuracy: 1e-5)
            }
        }
    }

    /// Integrate the angular tooth width against r dr outside the root disk.
    private func nominalSection(_ gear: SpurGearParameters) -> (area: Double, flankLength: Double) {
        let alpha = Double.pi / 9, count = Double(gear.teeth)
        let base = gear.pitchDiameter / 2 * cos(alpha)
        let root = gear.rootDiameter / 2, tip = gear.outsideDiameter / 2
        let half = Double.pi / (2 * count) + tan(alpha) - alpha
        let lo = sqrt(max(0, pow(root / base, 2) - 1)), hi = sqrt(pow(tip / base, 2) - 1)
        func integral(_ t: Double) -> Double { 2 * t * t * t / 3 - (1 + t * t) * atan(t) + t }
        let tooth = half * (tip * tip - root * root) - base * base * (integral(hi) - integral(lo))
        let disk = Double.pi * (root * root - pow(gear.boreDiameter / 2, 2))
        return (disk + count * tooth, base * (hi * hi - lo * lo) / 2)
    }
}

extension SpurGearTests {
    @MainActor func testSpurGearCommandKeepsExpressionsAndEndFaceAttachmentsAcrossToothCountChanges() async throws {
        let history = makeHistory()
        func parameters(_ teeth: Int) throws -> [DocumentParameter] {
            [.init(name: "tooth_count", kind: .number, formula: try .init(String(teeth), unit: .mm)),
             .init(name: "gear_width", kind: .length, formula: try .init("8 mm", unit: .mm))]
        }
        try await setParameters(parameters(20), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        XCTAssertTrue(doc.canBegin(.spurGear))
        doc.beginCommand(.spurGear)
        await doc.previewCommand {
            $0.gearTeeth = "tooth_count"
            $0.gearModule = "2"
            $0.amount = "gear_width"
            $0.gearBore = "10"
        }
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0.gearBore = "35" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.gearBore])
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0.gearBore = "10" }
        let gear = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        XCTAssertEqual(InlineSolidDimension.fields(of: gear.parameters).map { $0.0 }, [.gearTeeth, .gearModule, .amount, .gearBore])
        XCTAssertEqual(Set(gear.expressions.map(\.field)), [.gearTeeth, .amount])
        doc.editFeature(gear.id)
        XCTAssertEqual(doc.command?.gearTeeth, "tooth_count")
        XCTAssertEqual(doc.command?.amount, "gear_width")
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        let key = try await body.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: geometry)
        let frame = try await geometry.frame(of: key, on: body.scene.solid)
        let sketch = try await add(.sketch(.init(frame: frame, draft: .circleDraft(Point2(11, 0), radius: 1))),
                                   inputs: [.face(body.version, key)], to: history)
        try await setParameters(parameters(24), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Resized spur gear.maccad")
        let edited = try XCTUnwrap(reopened.versions[body.version])
        XCTAssertEqual(reopened.states[sketch.id], .valid)
        XCTAssertGreaterThan(edited.scene.properties.volume, body.scene.properties.volume)
        let cap = try await geometry.plane(ofFace: key, on: edited.scene.solid)
        XCTAssertEqual(cap.origin.z, 8, accuracy: 1e-7)
    }

    @MainActor func testSpurGearLibraryCopyRemapsItsFeatureAndKeepsAnEditableBore() async throws {
        let history = makeHistory()
        let spec = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 4)
        let (body, feature) = try await addBody(.spurGear(spec), inputs: [], to: history)
        let copy = try await history.captureLibraryPart(bodyID: body.id)
        let gear = try XCTUnwrap(copy.package.manifest.features.first)
        XCTAssertNotEqual(gear.id, feature.id)
        XCTAssertEqual(gear.outputs.first?.provenanceKey, Feature.spurGearOutputKey(for: gear.id))
        let saved = try firstBody(in: copy)
        XCTAssertNotEqual(saved.id, body.id)
        let destination = makeHistory()
        destination.open(try await destination.prepareOpen(copy.package))
        try await editFeature(gear.id, in: destination) {
            $0.parameters = .spurGear(try SpurGearParameters(teeth: 18, module: 1, faceWidth: 4, boreDiameter: 6))
        }
        let bored = try firstBody(in: destination)
        XCTAssertEqual(bored.id, saved.id)
        XCTAssertEqual(body.scene.properties.volume - bored.scene.properties.volume, 36 * .pi, accuracy: 1e-4)
    }
}
