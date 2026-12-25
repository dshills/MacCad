import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence

final class MechanicalIntelligenceTests: XCTestCase {
    @MainActor func testEngravingPreviewEditReopenAndUndo() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 5)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let face = try await stock.planarFace(normal: .init(0, 0, 1), geometry: doc.geometry)
        var mark = Engraving(version: stock.version, face: face, label: .init(text: "R-08"))
        let source = doc.part.package.manifest
        let (_, _, amount) = try await mark.run(in: doc, revision: source.revision, preview: true)
        XCTAssertEqual(source, doc.part.package.manifest)
        let (sketch, cut, _) = try await mark.run(in: doc, revision: source.revision, preview: false)
        let after = try XCTUnwrap(doc.part.bodies.first)
        XCTAssertEqual(stock.scene.properties.volume - after.scene.properties.volume, amount, accuracy: 0.00001)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        mark = try XCTUnwrap(Engraving.existing(cut, in: reopened.part))
        let revision = reopened.part.package.manifest.revision
        mark.label.offsetX = 100
        do {
            _ = try await mark.run(in: reopened, revision: revision, preview: false)
            XCTFail("Off-face text must fail")
        } catch { XCTAssertEqual(reopened.part.package.manifest.revision, revision) }
        mark.label = .init(text: "A2", angle: 30)
        let (again, edited, _) = try await mark.run(in: reopened, revision: revision, preview: false)
        XCTAssertEqual(again, sketch); XCTAssertEqual(edited, cut)
        XCTAssertEqual(Engraving.existing(cut, in: reopened.part)?.label.text, "A2")
        reopened.undo()
        XCTAssertEqual(Engraving.existing(cut, in: reopened.part)?.label.text, "R-08")
        mark.label.font = "Absent-MacCad-Test-Font"
        XCTAssertThrowsError(try Engraving.outline(mark.label, center: .zero))
    }

    @MainActor func testExpressionDrivenSketchKeepsItsEngravingAndOrnamentRecipes() async throws {
        let label = EngravingLabel(text: "R-08"), recipe = OrnamentRecipe(kind: .lace)
        for engraved in [true, false] {
            let history = makeHistory()
            var sketch = try Feature.rectSketch(Point2(0, 0), Point2(10, 6))
            guard case .sketch(var parameters) = sketch.parameters else { return XCTFail("Expected a sketch.") }
            if engraved { parameters.engraving = label } else { parameters.ornament = recipe }
            sketch.parameters = .sketch(parameters)
            sketch.expressions = [.init(field: .planeOffset, formula: try .init("2 mm + 1 mm", unit: .mm))]
            try await append(sketch, to: history)
            guard case .sketch(let accepted)? = history.current.package.manifest.features.first?.parameters else {
                return XCTFail("Expected an evaluated sketch.")
            }
            XCTAssertEqual(accepted.planeOffset, 3, accuracy: 1e-9)
            XCTAssertEqual(accepted.engraving, engraved ? label : nil)
            XCTAssertEqual(accepted.ornament, engraved ? nil : recipe)
        }
    }

    func testFailedStudioBatchLeavesExistingDestinationIntact() async throws {
        let target = try temporaryFolder().appendingPathComponent("proofs.zip"), original = Data("prior export".utf8)
        try original.write(to: target)
        do {
            try await StudioArchive.write(to: target, replacingExisting: true, files: ["one.png", "two.png"], validate: {}) {
                guard $0 == 0 else { throw CancellationError() }
                return Data([1])
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: target), original)
    }
}

extension MechanicalIntelligenceTests {
    func testMotorTransientTorqueBalanceStallAndInertia() throws {
        let motor = MechanicalCalculation.spinUp
        var inputs = Dictionary(uniqueKeysWithValues: motor.fields.map { ($0.key, $0.sample) })
        let run = try motor.evaluate(inputs)
        XCTAssertEqual(run.trace.count, 101)
        let steady = try XCTUnwrap(run.values["steadyRPM"])
        XCTAssertEqual(steady, 2.52 / (0.002 + 9.72 / (100 * Double.pi)) * 30 / Double.pi, accuracy: 1e-8)
        for row in run.trace {
            let acceleration = try XCTUnwrap(row["accelerationRadSec2"])
            let frictionAndLoad = try XCTUnwrap(row["loadTorqueNm"])
            let motorTorque = try XCTUnwrap(row["motorTorqueNm"])
            XCTAssertEqual((motorTorque - 0.00035 * 3 * acceleration) * 2.7,
                           0.00928929 * acceleration + frictionAndLoad, accuracy: 1e-10)
        }
        inputs["durationSec"] = try XCTUnwrap(run.values["secondsTo95"])
        XCTAssertEqual(try XCTUnwrap(motor.evaluate(inputs).values["outputRPM"]), steady * 0.95, accuracy: 1e-7)
        inputs["loadInertiaKgM2"] = 0.01857858
        XCTAssertLessThan(try XCTUnwrap(motor.evaluate(inputs).values["outputRPM"]), steady * 0.95)
        inputs["resistanceNm"] = 4
        let stalled = try motor.evaluate(inputs)
        XCTAssertNil(stalled.values["secondsTo95"])
        XCTAssertTrue(stalled.trace.allSatisfy { $0["kineticJ"] == 0 && $0["motorPowerW"] == 0 })
        inputs["efficiency"] = 1.01
        XCTAssertThrowsError(try motor.evaluate(inputs))
    }
}
