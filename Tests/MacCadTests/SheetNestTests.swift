import AppKit
import MacCadPersistence
import MacCadSketch
import SwiftUI
import simd
import XCTest
@testable import MacCadCore
@testable import MacCad

final class SheetNestTests: XCTestCase {
    private func stock() throws -> SheetMetalParameters {
        try SheetMetalParameters(width: 30, thickness: 1, insideRadius: 2, kFactor: 0.45,
                                 runs: [50], bendDegrees: [],
                                 punches: [.init(run: 1, along: 12, across: 7, diameter: 4)])
    }

    func testExactFitTurnsAroundTheBlankCornerAndAccountsForHoles() throws {
        let sheet = try stock()
        let nest = try SheetNest(sheet: sheet, stock: Point2(68, 54), margin: 2, gap: 4, allowRotation: true)
        XCTAssertEqual(nest.placements.count, 2)
        XCTAssertTrue(nest.placements.allSatisfy(\.quarterTurn))
        XCTAssertEqual(nest.placements[0].point(Point2(12, 7)), Point2(25, 14))
        XCTAssertEqual(nest.placements[1].point(Point2(12, 7)), Point2(59, 14))
        let area = 1500.0 - 4 * Double.pi
        XCTAssertEqual(nest.blankArea, area, accuracy: 1e-8)
        XCTAssertEqual(nest.utilization, 2 * area / 3672.0, accuracy: 1e-10)
        XCTAssertEqual(try nest.dxf(includeBends: false), try nest.dxf(includeBends: true))
    }

    func testRejectsImpossibleOrInvalidRequestsAndBoundsDenseLayouts() throws {
        let sheet = try stock()
        func plan(_ w: Double, _ h: Double, margin: Double = 2, gap: Double = 4, count: Int? = nil) throws -> SheetNest {
            try SheetNest(sheet: sheet, stock: Point2(w, h), margin: margin, gap: gap, allowRotation: false, quantity: count)
        }
        XCTAssertThrowsError(try plan(53.9999, 34))
        XCTAssertThrowsError(try plan(100, 50, count: 2))
        XCTAssertThrowsError(try plan(80, 80, gap: 0))
        XCTAssertThrowsError(try plan(80, 80, margin: -1))
        XCTAssertThrowsError(try plan(.infinity, 50))
        XCTAssertThrowsError(try plan(80, 80, gap: .nan))
        XCTAssertThrowsError(try plan(80, 80, count: 0))
        XCTAssertThrowsError(try plan(800, 800, count: 65))
        XCTAssertEqual(try plan(100_000, 100_000).placements.count, 64)
    }

    func testRotatedSlotKeepsAnalyticArcsAndNetArea() throws {
        let sheet = try SheetMetalParameters(width: 30, thickness: 1, insideRadius: 2, kFactor: 0.45,
                                              runs: [50], bendDegrees: [],
                                              punches: [.init(run: 1, along: 20, across: 10, diameter: 4,
                                                              kind: .slotAlong, centerDistance: 10)])
        let nest = try SheetNest(sheet: sheet, stock: Point2(30, 50), margin: 0, gap: 1, allowRotation: true)
        XCTAssertEqual(nest.blankArea, 1500 - 40 - 4 * .pi, accuracy: 1e-8)
        let dxf = try String(decoding: nest.dxf(includeBends: false), as: UTF8.self)
        XCTAssertEqual(dxf.components(separatedBy: "\nARC\n").count - 1, 2)
        XCTAssertTrue(dxf.contains("\n10\n20.0\n20\n15.0\n"))
        XCTAssertTrue(dxf.contains("\n10\n20.0\n20\n25.0\n"))
    }

    @MainActor func testGrusMixedRowsAndColumnsRespectEveryMarginAndGap() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let path = try temporaryFolder().appendingPathComponent("Tray.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/221 Grus Instrument Tray.maccad"), to: path)
        let copy = try await NativePackage.open(path)
        guard case .sheetMetal(let sheet) = copy.manifest.features.first?.parameters else { return XCTFail("Missing tray") }
        var options = SheetNestOptions()
        XCTAssertEqual(try options.layout(sheet).placements.count, 6)
        options.allowRotation = true
        options.includeBends = true
        for stock in [Point2(600, 350), Point2(350, 600)] {
            let plan = try SheetNest(sheet: sheet, stock: stock, margin: 10, gap: 4, allowRotation: true)
            XCTAssertEqual(plan.placements.count, 7)
            for (i, p) in plan.placements.enumerated() {
                XCTAssertGreaterThanOrEqual(simd_reduce_min(p.origin), 10 - 1e-9)
                XCTAssertGreaterThanOrEqual(simd_reduce_min(stock - p.origin - p.size), 10 - 1e-9)
                for other in plan.placements.prefix(i) {
                    let spacing = simd_max(p.origin - other.origin - other.size, other.origin - p.origin - p.size)
                    XCTAssertGreaterThanOrEqual(simd_reduce_max(spacing), 4 - 1e-9)
                }
            }
        }
        options.quantity = "6"
        XCTAssertTrue(try options.layout(sheet).placements.allSatisfy { !$0.quarterTurn })
        options.quantity = ""
        if let shot = ProcessInfo.processInfo.environment["MACCAD_NEST_SHOT"] {
            let view = SheetNestView(sheet: sheet, options: .constant(options)) { _, _ in }
            let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
            let window = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                 styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.appearance = NSAppearance(named: .darkAqua)
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(400))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: shot))
        }
    }
}
