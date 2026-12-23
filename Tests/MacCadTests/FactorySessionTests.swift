import SwiftUI
import XCTest
@testable import MacCad

final class FactorySessionTests: XCTestCase {
    /// MOD-103, MOD-106. Playing and rewinding the mill must leave the design intact.
    @MainActor func testPocketRewindsWithoutChangingDesign() async throws {
        let example = try XCTUnwrap(LearningGallery.shared.example(349))
        let copy = try LearningGallery.shared.makeCopy(example, in: temporaryFolder())
        let doc = try await openDocument(at:copy)
        defer { doc.closeFactory(); doc.cancelOperations() }
        let revision = doc.part.package.manifest.revision
        doc.openFactory()
        let start = try XCTUnwrap(doc.factorySession)
        XCTAssertFalse(doc.canStartFeature)
        doc.changeFactory { try $0.seek(start.schedule.seconds) }
        let final = try XCTUnwrap(doc.factorySession)
        XCTAssertEqual(final.stock.removedMM3,45494.42,accuracy:0.05)
        XCTAssertNotEqual(final.mesh.indices.count,start.mesh.indices.count)
        doc.changeFactory { try $0.seek(0) }
        XCTAssertEqual(doc.factorySession?.stock.removedMM3,0)
        let path = ProcessInfo.processInfo.environment["MACCAD_FACTORY_CAPTURE"]
        if let path {
            try await captureHiddenPanel(FactoryPanel(document:doc).background(Color(nsColor:.windowBackgroundColor)),
                                         size:CGSize(width:990,height:118),toPath:path+"/factory-controls.png")
        }
        doc.closeFactory()
        XCTAssertTrue(doc.viewportMotion.isEmpty)
        XCTAssertTrue(doc.canStartFeature)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
        if let path {
            let drone = try XCTUnwrap(LearningGallery.shared.example(355))
            let model = try LearningGallery.shared.makeCopy(drone, in: temporaryFolder())
            let assembly = try await openDocument(at:model)
            defer { assembly.cancelOperations() }
            assembly.beginManufacturingChecks(settings:.defaults(for:.cnc))
            try await captureHiddenPanel(ManufacturingChecksEditor(document:assembly).background(Color(nsColor:.windowBackgroundColor)),
                                         size:CGSize(width:360,height:620),toPath:path+"/cnc.png")
            assembly.cancelManufacturingChecks()
            try await captureHiddenPanel(FactoryEditor(document:doc).background(Color(nsColor:.windowBackgroundColor)),
                                         size:CGSize(width:840,height:604),toPath:path+"/factory-editor.png")
        }
    }
}
