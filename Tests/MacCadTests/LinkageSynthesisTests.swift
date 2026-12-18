import XCTest
import simd

@testable import MacCad

final class LinkageSynthesisTests: XCTestCase {
  func testInverseSynthesisClosesAndHitsBothLimitsWithoutBranchChanges() throws {
    var request = LinkageSynthesis.Request()
    for order in LinkageSynthesis.Objective.allCases {
      request.objective = order
      let options = try LinkageSynthesis.search(request)
      XCTAssertEqual(options.count, 3)
      XCTAssertEqual(options.map { $0.score(order) }, options.map { $0.score(order) }.sorted())
      for d in options {
        var angles = [Double]()
        var maxError = 0.0
        for i in 0...1440 {
          let p = d.points(.pi * Double(i) / 720)
          maxError = max(
            maxError, abs(simd_distance(p[1], p[2]) - d.couplerMM),
            abs(simd_distance(p[2], p[3]) - d.rockerMM))
          let v = p[2] - p[3]
          angles.append(atan2(v.y, v.x) * 180 / .pi)
        }
        XCTAssertLessThan(maxError, 1e-8)
        XCTAssertEqual(angles.max()! - angles.min()!, request.strokeDegrees, accuracy: 0.002)
        XCTAssertLessThanOrEqual(d.crankMM, request.maxCrankMM)
        XCTAssertGreaterThanOrEqual(d.pinClearanceMM, request.clearanceMM)
        XCTAssertGreaterThanOrEqual(d.minTransmissionDegrees, request.minTransmissionDegrees)
      }
    }
    request.maxCrankMM = 1
    XCTAssertTrue(try LinkageSynthesis.search(request).isEmpty)
    request.groundMM = .infinity
    XCTAssertThrowsError(try LinkageSynthesis.search(request))
  }
}

extension LinkageSynthesisTests {
  @MainActor func testLeonardoWingtipAndFlexFollowSameSolvedPoseWithoutEditing() async throws {
    let gallery = LearningGallery.shared
    let model = try XCTUnwrap(gallery.example(276))
    let package = try gallery.makeCopy(model, in: temporaryFolder())
    let document = try await openDocument(at: package)
    defer { document.cancelOperations() }
    let original = document.part.package.manifest
    XCTAssertEqual(document.part.active.count, original.bodies.count)
    let graph = try XCTUnwrap(original.mechanism)
    var study = try XCTUnwrap(graph.study)
    study.steps = 12
    let result = try await Task.detached { [study] in try graph.run(study) }.value
    XCTAssertNil(result.stop)
    guard result.frames.count == 13 else { return XCTFail("Incomplete crank revolution") }
    let anchor = try XCTUnwrap(study.tracer)
    let tip = try XCTUnwrap(anchor.body)
    let flexible = try XCTUnwrap(original.flexibleComponents)
    let raised = try document.flexibleReports(flexible)
    try document.showLinkage(graph: graph, study: study, report: result, step: 6)
    XCTAssertFalse(document.canStartFeature)
    let pose = try XCTUnwrap(document.viewportMotion[tip])
    let point = simd_quatd(angle: pose.angle, axis: pose.axis).act(anchor.point) + pose.translation
    XCTAssertLessThan(simd_distance(point, try XCTUnwrap(result.frames[6].trace)), 1e-5)
    let lowered = try document.flexibleReports(flexible, displayed: true)
    let i = try XCTUnwrap(raised.firstIndex { $0.name == "Port return" })
    XCTAssertEqual(
      try XCTUnwrap(lowered[i].lengthMM) - XCTUnwrap(raised[i].lengthMM), 52, accuracy: 1e-5)
    // The same crank height on the return has a different tip position.
    let down = try XCTUnwrap(result.frames[3].trace)
    let up = try XCTUnwrap(result.frames[9].trace)
    XCTAssertGreaterThan(simd_distance(down, up), 55)
    let resumed = graph.at(result.frames[9], drivenBy: study)
    var remaining = try XCTUnwrap(resumed.study)
    remaining.sweepDegrees = 90
    remaining.steps = 3
    let lastQuarter = try await Task.detached { [remaining] in try resumed.run(remaining) }.value
    XCTAssertEqual(lastQuarter.frames.count, 4)
    for (a,b) in zip(lastQuarter.frames, result.frames.suffix(4)) {
      XCTAssertLessThan(simd_distance(try XCTUnwrap(a.trace), try XCTUnwrap(b.trace)), 1e-4)
      XCTAssertEqual(try XCTUnwrap(a.dynamics).torqueNM, try XCTUnwrap(b.dynamics).torqueNM,
                     accuracy: 1e-4)
    }
    document.closeLinkage()
    XCTAssertTrue(document.viewportMotion.isEmpty)
    XCTAssertTrue(document.canStartFeature)
    XCTAssertEqual(document.part.package.manifest.revision, original.revision)
  }
}
