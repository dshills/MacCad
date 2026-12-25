import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ModelConfigurationTests: XCTestCase {
    func testSingleConfigurationAndCombinedMeshLimits() throws {
        // MOD-38. Returning from a bare chassis can restore a full surface assembly.
        let small = ConfigurationMeshBudget.Limits(single:false)
        let large = ConfigurationMeshBudget.Limits(single:true)
        let mib = 1024 * 1024
        try small.check(triangles:250_000,bytes:64*mib)
        XCTAssertThrowsError(try small.check(triangles:250_001,bytes:0))
        XCTAssertThrowsError(try small.check(triangles:0,bytes:64*mib+1))
        try large.check(triangles:1_000_000,bytes:256*mib)
        XCTAssertThrowsError(try large.check(triangles:1_000_001,bytes:0))
        XCTAssertThrowsError(try large.check(triangles:0,bytes:256*mib+1))
    }

    @MainActor func testDerivedFamilyChangesAreOrderIndependentAndAtomic() async throws {
        let history = makeHistory()
        try await setParameters([parameter("depth","4 mm")],in:history)
        let plate = try await addPlate(to:history,drivenBy:"depth")
        var m = history.current.package.manifest
        let parent = try m.captureConfiguration(name:"Standard")
        let child = try m.captureConfiguration(name:"Export")
        let depth = try XCTUnwrap(m.parameterIdentity(named:"depth"))
        let link = ModelConfiguration.Family(parentID:parent.id,inherited:[depth],partNumber:"P-02")
        try m.updateDesignTable([
            .init(configurationID:child.id,name:child.name,values:[],options:nil,family:link),
            .init(configurationID:parent.id,name:parent.name,values:[.init(parameter:"depth",formula:try ParameterFormula("8 mm",unit:.mm))],
                  options:[.init(kind:.density,target:plate.id,value:"8000")],family:.init(partNumber:"P-01",properties:["stock":"bar"]))])
        m = try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(m))
        let original = m
        XCTAssertEqual(try m.resolvedConfiguration(child.id).properties,["stock":"bar"])
        XCTAssertThrowsError(try m.removeConfiguration(parent.id))
        XCTAssertThrowsError(try m.updateDesignTable([.init(configurationID:parent.id,name:parent.name,values:[],options:nil,
                                                            family:.init(parentID:child.id))]))
        XCTAssertThrowsError(try m.updateDesignTable([.init(configurationID:parent.id,name:parent.name,values:[],options:nil,
                                                            family:.init(partNumber:"P-02"))]))
        XCTAssertEqual(m,original)
        try m.applyConfiguration(child.id)
        XCTAssertEqual(try m.parameterValues()["depth"]?.value,8)
        XCTAssertEqual(m.bodies.first?.densityKgM3,8000)
    }

    @MainActor func testFamilyCanBeRecapturedAfterDeletingAnInheritedParameter() throws {
        for parentFirst in [true, false] {
            var m = PartManifest(occt: "7.9.0")
            m.setParameters([try parameter("depth", "4 mm"), try parameter("width", "9 mm")])
            let parent = try m.captureConfiguration(name: "Parent"), child = try m.captureConfiguration(name: "Child")
            let depth = try XCTUnwrap(m.parameterIdentity(named: "depth")), width = try XCTUnwrap(m.parameterIdentity(named: "width"))
            try m.editConfiguration(child.id, name: child.name, overriding: [:],
                                    family: .init(parentID: parent.id, inherited: [depth, width], partNumber: "P-02"))
            m.setParameters([try parameter("width", "9 mm")])
            XCTAssertThrowsError(try m.applyConfiguration(child.id))
            for row in parentFirst ? [parent, child] : [child, parent] {
                try m.captureConfiguration(name: row.name, replacing: row.id)
                try m.validateFamilies()
            }
            let family = try XCTUnwrap(m.configurations.first { $0.id == child.id }?.family)
            XCTAssertEqual(family, .init(parentID: parent.id, inherited: [width], partNumber: "P-02"))
            m = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(m))
            for row in [parent, child] { try m.applyConfiguration(row.id) }
        }
    }

    @MainActor func testCompatibilityRulesTreatRoundedEqualValuesAsEqual() throws {
        let cases: [(String, String, ParameterKind)] = [("0.1 + 0.2", "0.3", .number), ("0.1 in + 0.2 in", "0.3 in", .length)]
        for (sum, whole, kind) in cases {
            var m = PartManifest(occt: "7.9.0")
            m.setParameters([try parameter("a", sum, kind: kind), try parameter("b", whole, kind: kind)])
            let variant = try m.captureConfiguration(name: "Equal")
            let a = try XCTUnwrap(m.parameterIdentity(named: "a")), b = try XCTUnwrap(m.parameterIdentity(named: "b"))
            for (left, right) in [(a, b), (b, a)] {
                try m.setConfigurationRules([.init(left: left, relation: .atMost, right: right)])
                XCTAssertNoThrow(try m.applyConfiguration(variant.id))
                try m.setConfigurationRules([.init(left: left, relation: .lessThan, right: right)])
                XCTAssertThrowsError(try m.applyConfiguration(variant.id))
            }
        }
    }

    @MainActor func testDesignTableOptionsSurviveReopenAndRejectPartialUpdates() async throws {
        let history = makeHistory()
        try await setParameters([parameter("depth", "4 mm")], in: history)
        let plate = try await addPlate(to: history, drivenBy: "depth")
        let original = history.current.package.manifest
        var m = original
        let row = DesignTableRow(configurationID: nil, name: "Bronze", values: [
            .init(parameter: "depth", formula: try ParameterFormula("6 mm", unit: .mm))], options: [
            .init(kind: .finish, target: plate.id, value: "satinBronze"),
            .init(kind: .density, target: plate.id, value: "8700")])
        let invalid = DesignTableRow(configurationID: nil, name: "Missing", values: [],
            options: [.init(kind: .feature, target: CADID(), value: "off")])
        XCTAssertThrowsError(try m.updateDesignTable([row, invalid]))
        XCTAssertEqual(m, original)
        try m.updateDesignTable([row, .init(configurationID: nil, name: "Blank", values: [],
            options: [.init(kind: .feature, target: plate.version.featureId, value: "off")])])
        m = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(m.bodies, original.bodies)
        try m.applyConfiguration(m.configurations[0].id)
        XCTAssertEqual(m.bodies.first?.appearance, .satinBronze)
        XCTAssertEqual(m.bodies.first?.densityKgM3, 8700)
        XCTAssertEqual(try m.parameterValues()["depth"]?.value, 6)
        try m.applyConfiguration(m.configurations[1].id)
        XCTAssertEqual(m.features.last?.enabled, false)
    }

    @MainActor func testCompatibilityRulesFollowIdentityAndRejectOptionsBeforeRebuilding() async throws {
        let history = makeHistory()
        try await setParameters([parameter("pin", "8 mm"), parameter("slot", "9 mm"),
                                 parameter("guard_a", "1", kind: .number), parameter("guard_b", "0", kind: .number)], in: history)
        var manifest = history.current.package.manifest
        let good = try manifest.captureConfiguration(name: "Sliding fit")
        let bad = try manifest.captureConfiguration(name: "Interference")
        let both = try manifest.captureConfiguration(name: "Both guards")
        let pin = try XCTUnwrap(manifest.parameterIdentity(named: "pin"))
        let slot = try XCTUnwrap(manifest.parameterIdentity(named: "slot"))
        let a = try XCTUnwrap(manifest.parameterIdentity(named: "guard_a"))
        let b = try XCTUnwrap(manifest.parameterIdentity(named: "guard_b"))
        let fit = try ConfigurationRule(left: pin, relation: .lessThan, right: slot)
        let exclusion = try ConfigurationRule(left: a, relation: .excludes, right: b)
        try manifest.setConfigurationRules([fit, exclusion])
        XCTAssertThrowsError(try manifest.setConfigurationRules([fit, fit]))
        XCTAssertThrowsError(try manifest.setConfigurationRules([.init(left: pin, relation: .requires, right: slot)]))
        try manifest.editConfiguration(bad.id, name: bad.name, overriding: [pin: ParameterFormula("9 mm", unit: .mm)])
        try manifest.editConfiguration(both.id, name: both.name, overriding: [b: ParameterFormula("1", unit: .mm)])
        try manifest.renameParameter("slot", to: "guide_width")
        var reopened = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(reopened, manifest)
        for (variant, message) in [(bad, "guide_width"), (both, "excludes")] {
            XCTAssertThrowsError(try reopened.applyConfiguration(variant.id)) { error in
                XCTAssertTrue(error.localizedDescription.contains(message), error.localizedDescription)
            }
            XCTAssertEqual(reopened, manifest)
        }
        try reopened.applyConfiguration(good.id)
        try reopened.setConfigurationRules([.init(left: pin, relation: .atMost, right: slot)])
        try reopened.applyConfiguration(bad.id)
        try reopened.setConfigurationRules([.init(left: a, relation: .requires, right: b)])
        XCTAssertThrowsError(try reopened.applyConfiguration(good.id))
        try reopened.applyConfiguration(both.id)
    }

    @MainActor func testMCPConfigurationPlanPreviewsNewDepthAndUndoesCaptureAndApplyTogether() async throws {
        let history = makeHistory()
        try await setParameters([parameter("stock_depth", "4 mm")], in: history)
        let plate = try await addPlate(to: history, drivenBy: "stock_depth")
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_capture_configuration", "as": "thin", "arguments": ["name": "Thin"]],
            ["command": "maccad_capture_configuration", "as": "thick", "arguments": ["name": "Thick"]],
            ["command": "maccad_edit_configuration", "arguments": ["configurationID": "$thick", "overrides": [
                ["parameterID": "$thick.overrides.0.parameterID", "formula": ["text": "0.5", "lengthUnit": "in"]]]]],
            ["command": "maccad_compare_configurations", "arguments": ["configurationIDs": ["$thin", "$thick"]]],
            ["command": "maccad_preview_configuration", "arguments": ["configurationID": "$thick"]]
        ]
        let plan = try MacCadModelingPlan(label: "Stock options", objects: steps)
        let client = MacCadMCP(application: Application())
        try client.beginPlan(plan, in: document, revision: baseline.revision)
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(document.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Configuration preview failed") }
        XCTAssertEqual(document.part.package.manifest, baseline)
        let rows = try XCTUnwrap(ready.results[3]["rows"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows.compactMap { $0["name"] as? String }, ["Thin", "Thick"])
        document.setReviewView(.proposed)
        let preview = try XCTUnwrap(document.visibleGeometry.first { $0.id == plate.id })
        XCTAssertEqual(preview.scene.properties.maximum.z, 12.7, accuracy: 1e-7)
        let inputs: MacCadMCP.Object = [
            "revision": baseline.revision, "planId": ready.id.uuidString, "configurations": "all",
            "requirements": [["name": "Stock", "constraints": [["metric": "heightMM", "minimum": 6]]]]]
        let (check, _) = try await client.verifyDesign(.init(values: inputs), in: document)
        XCTAssertEqual(check["primaryPassed"] as? Bool, true)
        XCTAssertEqual(check["failed"] as? [String], ["Thin / Stock"])
        XCTAssertEqual(check["passed"] as? Bool, false); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.modelingPlan?.phase, .ready)
        try document.applyModelingPlan(id: ready.id)
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.productConfigurations.count, 2)
        XCTAssertTrue(document.part.assembledBodies.first?.scene.solid === preview.scene.solid)
        document.undo()
        XCTAssertTrue(document.productConfigurations.isEmpty)
        XCTAssertEqual(document.part.package.manifest.parameters, baseline.parameters)
        XCTAssertEqual(try XCTUnwrap(document.part.assembledBodies.first).scene.properties.maximum.z, 4, accuracy: 1e-7)
        await assertDiscardRecovery(document)
    }

    @MainActor func testConfigurationComparisonKeepsLivePartAndAppliesThePreviewedSolidIDs() async throws {
        let history = makeHistory()
        try await setParameters([parameter("stock_depth", "4 mm"), parameter("column_count", "2", kind: .number)], in: history)
        let seed = try await addPlate(to: history, drivenBy: "stock_depth")
        let grid = try RectangularCutPattern(columns: 2, rows: 1, columnSpacing: 15, rowSpacing: 0)
        let pattern = try await add(.bodyPattern(.init(plane: .xy, pattern: .rectangular(grid))), inputs: [.target(seed.version)],
                                    expressions: [.init(field: .columns, formula: .init("column_count", unit: .mm))], to: history)
        let unconfigured = history.current, deepDepth = try ParameterFormula("0.25", unit: .inch)
        try await edit(history, checkDownstream: true) { package in
            _ = try package.manifest.captureConfiguration(name: "Small", replacing: nil)
            _ = try package.manifest.captureConfiguration(name: "Large", replacing: nil)
            let depthID = try XCTUnwrap(package.manifest.parameterIdentity(named: "stock_depth"))
            let countID = try XCTUnwrap(package.manifest.parameterIdentity(named: "column_count"))
            let captured = try XCTUnwrap(package.manifest.configurations.first { $0.name == "Large" })
            try package.manifest.editConfiguration(captured.id, name: "Large", overriding: [depthID: deepDepth,
                                                      countID: ParameterFormula("3", unit: .mm)])
        }
        let before = history.current
        let depthID = try XCTUnwrap(before.package.manifest.parameterIdentity(named: "stock_depth"))
        let small = try XCTUnwrap(before.package.manifest.configurations.first { $0.name == "Small" })
        let large = try XCTUnwrap(before.package.manifest.configurations.first { $0.name == "Large" })
        XCTAssertEqual(before.active, unconfigured.active)
        XCTAssertTrue(try XCTUnwrap(before.active[seed.id].flatMap { before.versions[$0] }).scene.solid === seed.scene.solid)
        XCTAssertEqual(try before.package.manifest.parameterValues()["stock_depth"]?.value, 4)
        XCTAssertEqual(try before.package.manifest.parameterValues()["column_count"]?.value, 2)

        let comparison = try await history.compareConfigurations([small.id, large.id])
        var budget = ConfigurationMeshBudget(live: before)
        try budget.retain(try XCTUnwrap(comparison.rows.first?.result))
        XCTAssertEqual(budget.bytes, 0, "The unchanged configuration shares the open document's buffers.")
        let rebuilt = try XCTUnwrap(comparison.rows.last?.result)
        try budget.retain(rebuilt)
        let extraBytes = budget.bytes
        XCTAssertGreaterThan(extraBytes, 0)
        try budget.retain(rebuilt)
        XCTAssertEqual(budget.bytes, extraBytes, "Shared buffers should only be charged once.")
        XCTAssertTrue(history.configurationComparisonIsCurrent(comparison))
        XCTAssertEqual(history.current.package.manifest, before.package.manifest)
        XCTAssertEqual(history.current.evaluationID, before.evaluationID)
        XCTAssertEqual(Set(comparison.rows.map(\.id)), [small.id, large.id])
        let smallRow = try XCTUnwrap(comparison.rows.first { $0.id == small.id })
        let largeRow = try XCTUnwrap(comparison.rows.first { $0.id == large.id })
        XCTAssertEqual(smallRow.name, "Small"); XCTAssertEqual(largeRow.name, "Large")
        XCTAssertNil(smallRow.error); XCTAssertNil(largeRow.error)
        let smallBodies = smallRow.bodies.sorted { $0.minimum.x < $1.minimum.x }
        let largeBodies = largeRow.bodies.sorted { $0.minimum.x < $1.minimum.x }
        XCTAssertEqual(smallBodies.count, 2); XCTAssertEqual(largeBodies.count, 3)
        XCTAssertEqual(smallBodies.map(\.id), largeBodies.prefix(2).map(\.id))
        XCTAssertEqual(Set(smallBodies.map(\.id)), Set(before.active.keys))
        for (bodies, depth) in [(smallBodies, 4.0), (largeBodies, 6.35)] {
            for (index, body) in bodies.enumerated() {
                let x = 3 + Double(index) * 15
                XCTAssertFalse(body.name.isEmpty); XCTAssertEqual(body.volume, 60 * depth, accuracy: 1e-7)
                assertDistance(body.minimum, SIMD3(x, -4, 0), accuracy: 1e-7)
                assertDistance(body.maximum, SIMD3(x + 10, 2, depth), accuracy: 1e-7)
            }
        }
        let newID = try XCTUnwrap(largeBodies.last?.id)
        XCTAssertNil(before.active[newID])
        let preview = try XCTUnwrap(largeRow.result)
        XCTAssertEqual(preview.active[newID]?.featureId, pattern.id)

        let candidate = try history.prepareConfigurationApply(comparison, configurationID: large.id)
        XCTAssertEqual(history.current.package.manifest, before.package.manifest)
        XCTAssertEqual(candidate.result.active, preview.active)
        try history.commit(candidate)
        let applied = history.current
        XCTAssertEqual(applied.package.manifest.revision, before.package.manifest.revision + 1)
        XCTAssertEqual(applied.active, preview.active)
        XCTAssertEqual(applied.package.manifest.parameters?.first { $0.name == "stock_depth" }?.formula, deepDepth)
        XCTAssertEqual(applied.package.manifest.configurations, before.package.manifest.configurations)
        XCTAssertFalse(history.configurationComparisonIsCurrent(comparison))
        XCTAssertThrowsError(try history.prepareConfigurationApply(comparison, configurationID: small.id))

        history.undo()
        XCTAssertEqual(history.current.active, before.active)
        XCTAssertEqual(history.current.package.manifest.parameters, before.package.manifest.parameters)
        XCTAssertFalse(history.configurationComparisonIsCurrent(comparison), "Undo restores values while advancing the history generation.")
        XCTAssertThrowsError(try history.prepareConfigurationApply(comparison, configurationID: large.id))
        history.redo()
        XCTAssertEqual(history.current.active, preview.active)
        let reopened = try await roundTrip(history, named: "Configured Plate Pattern.maccad")
        XCTAssertEqual(reopened.active, applied.active)
        XCTAssertEqual(reopened.package.manifest.configurations, before.package.manifest.configurations)
        XCTAssertEqual(reopened.package.manifest.parameterIdentity(named: "stock_depth"), depthID)
        let thirdBody = try XCTUnwrap(reopened.assembledBodies.first { $0.id == newID })
        XCTAssertEqual(thirdBody.scene.properties.volume, 381, accuracy: 1e-7)
        assertBounds(thirdBody.scene.properties, min: SIMD3(33, -4, 0), max: SIMD3(43, 2, 6.35), accuracy: 1e-7)

        let destination = makeHistory()
        try await setParameters([parameter("stock_depth", "2 mm")], in: destination)
        try await edit(destination) { _ = try $0.manifest.captureConfiguration(name: "Receiving Part") }
        let receiving = destination.current.package.manifest
        try destination.commit(await destination.prepareNativeInsertion(reopened, selection: .all))
        let inserted = destination.current.package.manifest
        XCTAssertEqual(inserted.configurations, receiving.configurations)
        XCTAssertEqual(inserted.parameterIdentity(named: "stock_depth"), receiving.parameterIdentity(named: "stock_depth"))
        XCTAssertNotEqual(inserted.parameterIdentity(named: "stock_depth_2"), depthID)
        XCTAssertEqual(try inserted.parameterValues()["stock_depth_2"]?.value ?? 0, 6.35, accuracy: 1e-7)
    }

    @MainActor func testConfigurationReferencesSurviveRenameAndFlagReusedNamesAndLockedTargets() async throws {
        let history = makeHistory()
        try await setParameters([parameter("stock_depth", "4 mm")], in: history)
        _ = try await addPlate(to: history, drivenBy: "stock_depth")
        try await edit(history) { _ = try $0.manifest.captureConfiguration(name: "Healthy", replacing: nil) }
        let healthy = try XCTUnwrap(history.current.package.manifest.configurations.first { $0.name == "Healthy" }).id

        try await edit(history) { package in
            package.manifest.setParameters(try (package.manifest.parameters ?? []) + [parameter("allowance", "2 mm")])
            try package.manifest.setParameterLocked("allowance", locked: true)
        }
        let depthID = try XCTUnwrap(history.current.package.manifest.parameterIdentity(named: "stock_depth"))
        let allowanceID = try XCTUnwrap(history.current.package.manifest.parameterIdentity(named: "allowance"))
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Derived", replacing: nil)
            let configuration = try XCTUnwrap(package.manifest.configurations.first { $0.name == "Derived" })
            try package.manifest.editConfiguration(configuration.id, name: configuration.name,
                                                   overriding: [depthID: ParameterFormula("allowance + 1 mm", unit: .mm)])
            try package.manifest.renameParameter("stock_depth", to: "plate_depth")
            try package.manifest.renameParameter("allowance", to: "fit_allowance")
        }
        let renamed = history.current.package.manifest
        let derived = try XCTUnwrap(renamed.configurations.first { $0.name == "Derived" }).id
        XCTAssertEqual(renamed.parameterIdentity(named: "plate_depth"), depthID)
        XCTAssertEqual(renamed.parameterIdentity(named: "fit_allowance"), allowanceID)
        let comparison = try await history.compareConfigurations([derived, healthy])
        let derivedRow = try XCTUnwrap(comparison.rows.first { $0.id == derived })
        XCTAssertNil(derivedRow.error)
        XCTAssertEqual(try XCTUnwrap(derivedRow.bodies.first).maximum.z, 3, accuracy: 1e-7)
        let result = try XCTUnwrap(derivedRow.result)
        let rewritten = try XCTUnwrap(result.package.manifest.parameters?.first { $0.name == "plate_depth" }).formula
        XCTAssertEqual(try rewritten.references(), ["fit_allowance"])
        XCTAssertEqual(try renamed.parameterValues()["plate_depth"]?.value, 4)

        try await edit(history) { try $0.manifest.setParameterLocked("fit_allowance", locked: false) }
        try await edit(history) { package in
            package.manifest.setParameters((package.manifest.parameters ?? []).filter { $0.name != "fit_allowance" })
        }
        try await edit(history) { package in
            package.manifest.setParameters(try (package.manifest.parameters ?? []) + [parameter("fit_allowance", "20 mm"),
                                                                                       parameter("spare_depth", "6 mm")])
            try package.manifest.setParameterLocked("fit_allowance", locked: true)
            _ = try package.manifest.captureConfiguration(name: "Spare", replacing: nil)
        }
        let restoredNames = history.current.package.manifest
        XCTAssertNotEqual(restoredNames.parameterIdentity(named: "fit_allowance"), allowanceID)
        let spareID = try XCTUnwrap(restoredNames.parameterIdentity(named: "spare_depth"))
        let spare = try XCTUnwrap(restoredNames.configurations.first { $0.name == "Spare" }).id
        try await edit(history) { try $0.manifest.setParameterLocked("spare_depth", locked: true) }
        try await verifyBrokenRows([derived, spare], healthy: healthy, in: history)

        try await edit(history) { try $0.manifest.setParameterLocked("spare_depth", locked: false) }
        try await edit(history) { package in
            package.manifest.setParameters((package.manifest.parameters ?? []).filter { $0.name != "spare_depth" })
        }
        try await edit(history) { package in
            package.manifest.setParameters(try (package.manifest.parameters ?? []) + [parameter("spare_depth", "25 mm")])
        }
        XCTAssertNotEqual(history.current.package.manifest.parameterIdentity(named: "spare_depth"), spareID)
        let reopened = try await roundTrip(history, named: "Repairable Configurations.maccad")
        history.open(reopened)
        try await verifyBrokenRows([derived, spare], healthy: healthy, in: history)
        XCTAssertEqual(try history.current.package.manifest.parameterValues()["spare_depth"]?.value, 25)
        XCTAssertEqual(try history.current.package.manifest.parameterValues()["fit_allowance"]?.value, 20)
    }

    @MainActor func testConfigurationReportsInvalidScrewTravelAndExplicitlyExpiresComparison() async throws {
        let history = makeHistory()
        try await setParameters([parameter("shaft_length", "7 mm")], in: history)
        let shaftParameters = try LeadScrewParameters(family: .trapezoidal, nominalDiameter: 6, pitch: 1,
                                                      starts: 1, hand: .right, length: 7)
        let screw = try await add(.leadScrew(shaftParameters), inputs: [],
                                  expressions: [.init(field: .threadLength, formula: .init("shaft_length", unit: .mm))], to: history)
        let shaft = try bodyFor(screw.id, in: history)
        let nutFeature = try await add(.matchingNut(.init(length: 5, radialClearance: 0.05)),
                                       inputs: [.target(shaft.version)], to: history)
        let nut = try bodyFor(nutFeature.id, in: history)
        let drive = try ScrewDrive(name: "Feed screw", shaft: .init(bodyID: shaft.id, featureID: screw.id),
                                   nut: .init(bodyID: nut.id, featureID: nutFeature.id), angle: .pi / 3)
        try history.commit(await history.prepareAssemblyConfiguration(.init(drives: [drive])))
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Current Travel", replacing: nil)
            _ = try package.manifest.captureConfiguration(name: "Short Shaft", replacing: nil)
            let lengthID = try XCTUnwrap(package.manifest.parameterIdentity(named: "shaft_length"))
            let short = try XCTUnwrap(package.manifest.configurations.first { $0.name == "Short Shaft" })
            try package.manifest.editConfiguration(short.id, name: short.name,
                                                   overriding: [lengthID: ParameterFormula("6 mm", unit: .mm)])
        }
        let before = history.current
        let configurationIDs = Dictionary(uniqueKeysWithValues: before.package.manifest.configurations.map { ($0.name, $0.id) })
        let shortID = try XCTUnwrap(configurationIDs["Short Shaft"])
        let currentID = try XCTUnwrap(configurationIDs["Current Travel"])
        let currentNut = try XCTUnwrap(before.assembledBody(nut.version))
        XCTAssertTrue(before.assembly.screwDriveDiagnostics.isEmpty)
        XCTAssertEqual(currentNut.scene.properties.minimum.z, 5.0 / 6, accuracy: 1e-7)

        let comparison = try await history.compareConfigurations([shortID, currentID])
        let invalid = try XCTUnwrap(comparison.rows.first { $0.id == shortID })
        let diagnostic = try XCTUnwrap(invalid.error)
        XCTAssertTrue(diagnostic.contains(drive.name), diagnostic)
        XCTAssertTrue(diagnostic.contains("past the modeled shaft"), diagnostic); XCTAssertNil(invalid.result)
        XCTAssertThrowsError(try history.prepareConfigurationApply(comparison, configurationID: shortID))
        let success = try XCTUnwrap(comparison.rows.first { $0.id == currentID })
        XCTAssertNil(success.error)
        let comparedNut = try XCTUnwrap(success.bodies.first { $0.id == nut.id })
        XCTAssertEqual(comparedNut.minimum.z, 5.0 / 6, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(success.result).package.manifest.screwDrives, [drive])
        XCTAssertTrue(history.configurationComparisonIsCurrent(comparison))
        _ = try history.prepareConfigurationApply(comparison, configurationID: currentID)

        history.invalidateConfigurationComparison()
        XCTAssertFalse(history.configurationComparisonIsCurrent(comparison))
        XCTAssertThrowsError(try history.prepareConfigurationApply(comparison, configurationID: currentID))
        let fresh = try await history.compareConfigurations([currentID])
        XCTAssertTrue(history.configurationComparisonIsCurrent(fresh))
        XCTAssertFalse(history.configurationComparisonIsCurrent(comparison))
        _ = try history.prepareConfigurationApply(fresh, configurationID: currentID)
        XCTAssertEqual(history.current.package.manifest, before.package.manifest)
        XCTAssertEqual(history.current.evaluationID, before.evaluationID)
        let unchangedNut = try XCTUnwrap(history.current.assembledBody(nut.version))
        XCTAssertTrue(unchangedNut.scene.solid === currentNut.scene.solid)
    }

    @MainActor func testNativeConfigurationEditorCapturesPreviewsAndAppliesTheChosenVariant() async throws {
        let history = makeHistory()
        try await setParameters([parameter("stock_depth", "4 mm")], in: history)
        let stock = try await addPlate(to: history, drivenBy: "stock_depth")
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        XCTAssertEqual(CommandSearch.Command.matching("Product Configurations", in: document).first, .productConfigurations)
        let initialEvaluation = document.part.evaluationID
        document.beginProductConfigurations()
        document.captureProductConfiguration(name: "Stock")
        try await waitUntil(iterations: 1500) { !document.isWorking }
        XCTAssertTrue(document.productConfigurations.contains { $0.name == "Stock" }, document.error ?? "")
        XCTAssertEqual(document.part.evaluationID, initialEvaluation)
        document.captureProductConfiguration(name: "Thick")
        try await waitUntil(iterations: 1500) { !document.isWorking }
        let thick = try XCTUnwrap(document.productConfigurations.first { $0.name == "Thick" })
        let original = try XCTUnwrap(document.productConfigurations.first { $0.name == "Stock" })
        let depth = try XCTUnwrap(thick.overrides.first { $0.parameterName == "stock_depth" })
        document.editProductConfiguration(thick.id, name: "Quarter Inch", overriding: [depth.parameterID: try .init("0.25", unit: .inch)])
        try await waitUntil(iterations: 1500) { !document.isWorking }
        XCTAssertEqual(document.part.evaluationID, initialEvaluation)
        let authored = document.part.package.manifest

        document.compareProductConfigurations([original.id, thick.id])
        try await waitUntil(iterations: 2000) { !document.isWorking }
        XCTAssertEqual(document.productConfigurationComparison?.rows.map(\.name), ["Stock", "Quarter Inch"], document.error ?? "")
        document.previewProductConfiguration(thick.id)
        XCTAssertTrue(document.canApplyProductConfiguration)
        let proposed = try XCTUnwrap(document.visibleGeometry.first { $0.id == stock.id }).scene.properties
        XCTAssertEqual(proposed.maximum.z, 6.35, accuracy: 1e-7)
        XCTAssertEqual(document.part.package.manifest, authored)
        document.cancelProductConfigurations()
        XCTAssertNil(document.productConfigurationComparison)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first { $0.id == stock.id }).scene.properties.maximum.z, 4, accuracy: 1e-7)

        document.beginProductConfigurations()
        document.compareProductConfigurations([thick.id])
        try await waitUntil(iterations: 2000) { !document.isWorking }
        document.previewProductConfiguration(thick.id)
        XCTAssertTrue(document.canApplyProductConfiguration)
        document.applyProductConfiguration()
        XCTAssertEqual(document.part.package.manifest.revision, authored.revision + 1)
        XCTAssertEqual(try XCTUnwrap(document.part.assembledBody(stock.version)).scene.properties.maximum.z, 6.35, accuracy: 1e-7)
        document.undo()
        XCTAssertEqual(try XCTUnwrap(document.part.assembledBody(stock.version)).scene.properties.maximum.z, 4, accuracy: 1e-7)
        document.redo()
        let (reopened, _) = try await saveAndReopenDocument(document, named: "Configured Stock.maccad", geometry: geometry)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.productConfigurations.map(\.name), ["Stock", "Quarter Inch"])
        XCTAssertEqual(try XCTUnwrap(reopened.part.assembledBody(stock.version)).scene.properties.maximum.z, 6.35, accuracy: 1e-7)
    }

    @MainActor func testParameterLockProtectsTheFormulaThroughDependencyRename() async throws {
        let history = makeHistory()
        try await setParameters([parameter("source_depth", "2 mm"), parameter("locked_depth", "2 * source_depth")], in: history)
        var package = history.current.package
        try package.manifest.setParameterLocked("locked_depth", locked: true)
        try history.commit(await history.prepareParameterEdit(package))
        package = history.current.package
        try package.manifest.renameParameter("source_depth", to: "sheet_depth")
        try history.commit(await history.prepareParameterEdit(package))
        XCTAssertEqual(try history.current.package.manifest.parameterValues()["locked_depth"]?.value, 4)
        XCTAssertTrue(history.current.package.manifest.isParameterLocked("locked_depth"))

        package = history.current.package
        package.manifest.setParameters([try parameter("sheet_depth", "2 mm"), try parameter("locked_depth", "8 mm")])
        do {
            _ = try await history.prepareParameterEdit(package)
            XCTFail("A locked definition needs an explicit unlock before formula changes.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Unlock"), error.localizedDescription)
        }
        try package.manifest.setParameterLocked("locked_depth", locked: false)
        try history.commit(await history.prepareParameterEdit(package))
        XCTAssertEqual(try history.current.package.manifest.parameterValues()["locked_depth"]?.value, 8)
    }

    @MainActor private func verifyBrokenRows(_ invalid: [CADID], healthy: CADID, in history: PartHistory) async throws {
        let before = history.current.package.manifest
        let comparison = try await history.compareConfigurations(invalid + [healthy])
        XCTAssertEqual(history.current.package.manifest, before)
        for id in invalid {
            let row = try XCTUnwrap(comparison.rows.first { $0.id == id })
            XCTAssertNotNil(row.error); XCTAssertNil(row.result)
            XCTAssertThrowsError(try history.prepareConfigurationApply(comparison, configurationID: id))
        }
        let row = try XCTUnwrap(comparison.rows.first { $0.id == healthy })
        XCTAssertNil(row.error); XCTAssertNotNil(row.result)
        XCTAssertEqual(try XCTUnwrap(row.bodies.first).maximum.z, 4, accuracy: 1e-7)
        XCTAssertEqual(Set(history.current.package.manifest.configurations.map(\.id)), Set(invalid + [healthy]))
    }

    @MainActor func testShotOrderLightingAndVariantsLeaveLiveDocumentUntouched() async throws {
        let history = makeHistory()
        try await setParameters([parameter("stock_depth", "4 mm")], in: history)
        _ = try await addPlate(to: history, drivenBy: "stock_depth")
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Thin", replacing: nil)
            _ = try package.manifest.captureConfiguration(name: "Thick", replacing: nil)
            let depth = try XCTUnwrap(package.manifest.parameterIdentity(named: "stock_depth"))
            let thick = try XCTUnwrap(package.manifest.configurations.last)
            try package.manifest.editConfiguration(thick.id, name: "Thick", overriding: [depth: .init("8 mm", unit: .mm)])
        }
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.toggleStudio()
        doc.studioSettings.transparentPNG = false
        try doc.saveCameraView(named: "Opaque")
        doc.studioSettings.transparentPNG = true
        try doc.saveCameraView(named: "Transparent")
        let before = doc.part.package.manifest, camera = doc.camera, lighting = doc.studioSettings
        let ids = before.savedCameraViews.suffix(2).map(\.id), variants = before.configurations.map(\.id)
        let shots = try await StudioShots.prepare(doc, views: ids.reversed(), variants: variants)
        XCTAssertEqual(shots.entries.map(\.view), ["Transparent", "Opaque", "Transparent", "Opaque"])
        XCTAssertEqual(shots.entries.compactMap(\.configurationID), variants.flatMap { [$0, $0] })
        XCTAssertEqual(shots.snapshots.compactMap { $0.studio?.transparentPNG }, [true, false, true, false])
        XCTAssertNotEqual(shots.snapshots.first?.bodies.first?.mesh.id, shots.snapshots.last?.bodies.first?.mesh.id)
        XCTAssertEqual(doc.part.package.manifest, before); XCTAssertEqual(doc.camera, camera)
        XCTAssertEqual(doc.studioSettings, lighting)
        do {
            _ = try await StudioShots.prepare(doc, views: [ids[0], ids[0]], variants: [])
            XCTFail("Duplicate shots should be rejected")
        } catch {}
    }

    @MainActor private func addPlate(to history: PartHistory, drivenBy name: String) async throws -> EvaluatedBody {
        let profile = try await add(Feature.rectSketch(Point2(3, -4), Point2(13, 2)), to: history)
        var extrusion = Feature.extrude(profile.id, distance: 4)
        extrusion.expressions = [.init(field: .amount, formula: try .init(name, unit: .mm))]
        try await append(extrusion, to: history)
        return try bodyFor(extrusion.id, in: history)
    }

    private func parameter(_ name: String, _ text: String, kind: ParameterKind = .length) throws -> DocumentParameter {
        try DocumentParameter(name: name, kind: kind, formula: .init(text, unit: .mm))
    }
}
