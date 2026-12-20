import CoreGraphics
import CoreText
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import simd

final class BoundedCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct State {
        var values: [Key: Value] = [:]
        var order: [Key] = []
    }
    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = max(1, capacity) }

    func get(_ key: Key) -> Value? {
        state.withLock { s in
            guard let value = s.values[key] else { return nil }
            if let index = s.order.firstIndex(of: key), index != s.order.count - 1 {
                s.order.remove(at: index)
                s.order.append(key)
            }
            return value
        }
    }

    func set(_ key: Key, value: Value) {
        state.withLock { s in
            if let index = s.order.firstIndex(of: key) { s.order.remove(at: index) }
            s.order.append(key)
            s.values[key] = value
            while s.order.count > capacity {
                let evicted = s.order.removeFirst()
                s.values.removeValue(forKey: evicted)
            }
        }
    }
}

enum DrawingPDFPainter {
    static let mm = ShopDrawingVectorPage.pointsPerMillimeter
    static let a3Size = CGSize(width: 420 * mm, height: 297 * mm)
    static let ink = CGColor(red: 0.09, green: 0.14, blue: 0.20, alpha: 1)
    static let secondary = CGColor(red: 0.30, green: 0.38, blue: 0.46, alpha: 1)
    static let rule = CGColor(red: 0.77, green: 0.81, blue: 0.85, alpha: 1)
    static let accent = CGColor(red: 0.07, green: 0.30, blue: 0.50, alpha: 1)
    static let hatch = CGColor(red: 0.53, green: 0.64, blue: 0.74, alpha: 1)
    static let white = CGColor(gray: 1, alpha: 1)
    static let black = CGColor(gray: 0, alpha: 1)

    struct TextRun {
        let value: String
        let line: CTLine
        let fontName: String
        let fontSize: Double
        let color: CGColor
        var width: Double { CTLineGetTypographicBounds(line, nil, nil, nil) }
    }

    static func makePDF<T>(size: CGSize, title: String? = nil, errorMessage: String,
                           _ draw: (CGContext, CGRect) throws -> T) throws -> (Data, T) {
        var page = CGRect(origin: .zero, size: size)
        let bytes = NSMutableData()
        let info = title.map { [kCGPDFContextTitle: $0] as CFDictionary }
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page, info) else {
            throw ShopDrawingError.message(errorMessage)
        }
        let result: T
        do {
            defer { context.closePDF() }
            result = try draw(context, page)
        }
        return (bytes as Data, result)
    }

    static func page(_ context: CGContext, _ draw: () throws -> Void) throws {
        try Task.checkCancellation()
        context.beginPDFPage(nil)
        defer { context.endPDFPage() }
        try draw()
    }

    static func textRun(_ value: String, font: String? = nil, size: Double, bold: Bool = false,
                        color: CGColor = ink, tracking: Double = 0) -> TextRun {
        let name = font ?? (bold ? "HelveticaNeue-Bold" : "HelveticaNeue")
        let ctFont = CTFontCreateWithName(name as CFString, size, nil)
        var attrs: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): ctFont,
            .init(kCTForegroundColorAttributeName as String): color
        ]
        if tracking != 0 { attrs[.init(kCTKernAttributeName as String)] = tracking }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs))
        return TextRun(value: value, line: line, fontName: name, fontSize: size, color: color)
    }

    static func wrap(_ value: String, width: Double, size: Double, bold: Bool = false) -> [String] {
        let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
        let string = NSAttributedString(string: value, attributes: [.init(kCTFontAttributeName as String): font])
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var lines: [String] = [], start = 0
        while start < string.length {
            let length = max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
            lines.append((value as NSString).substring(with: NSRange(location: start, length: length))
                .trimmingCharacters(in: .whitespaces))
            start += length
        }
        return lines
    }

    static func drawText(_ value: String, x: Double, y: Double, in context: CGContext, font: String? = nil,
                         size: Double, bold: Bool = false, color: CGColor = ink, maxWidth: Double? = nil,
                         centered: Bool = false, truncate: Bool = false, uniformScale: Bool = false,
                         tracking: Double = 0, minimumSize: Double? = nil, dimensionSpan: Double? = nil) {
        var run = textRun(value, font: font, size: size, bold: bold, color: color, tracking: tracking)
        if let maxWidth, let minimumSize, run.width > maxWidth {
            run = textRun(value, font: font, size: max(minimumSize, size * maxWidth / max(1, run.width)),
                          bold: bold, color: color, tracking: tracking)
        }
        if truncate, let maxWidth, run.width > maxWidth {
            let omission = textRun("…", font: font, size: size, bold: bold, color: color, tracking: tracking).line
            let clipped = CTLineCreateTruncatedLine(run.line, maxWidth, .end, omission) ?? omission
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(clipped, context)
            return
        }
        let width = run.width
        let scale = maxWidth.map { min(1, $0 / max(1, width)) } ?? 1
        if uniformScale || centered || dimensionSpan != nil {
            context.saveGState()
            var start = centered ? x - width * scale / 2 : x
            if let span = dimensionSpan, width * scale + 6 > span { start = x + span / 2 + 5 }
            context.translateBy(x: start, y: y)
            context.scaleBy(x: scale, y: scale)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(run.line, context)
            context.restoreGState()
        } else {
            context.textMatrix = scale < 1 ? CGAffineTransform(scaleX: scale, y: 1) : .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(run.line, context)
        }
    }

    static func fill(_ rect: CGRect, in context: CGContext, color: CGColor) {
        context.setFillColor(color)
        context.fill(rect)
    }

    static func strokeLines(_ points: [CGPoint], in context: CGContext, color: CGColor, width: Double = 0.7,
                            dash: [CGFloat] = []) {
        guard points.count >= 2 else { return }
        if !dash.isEmpty { context.saveGState(); context.setLineDash(phase: 0, lengths: dash) }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.addLines(between: points)
        context.strokePath()
        if !dash.isEmpty { context.restoreGState() }
    }

    static func strokeOutlines(_ spans: [[SIMD2<Double>]], in context: CGContext, color: CGColor, width: Double,
                               transform: (SIMD2<Double>) -> CGPoint) throws {
        context.saveGState()
        defer { context.restoreGState() }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (index, span) in spans.enumerated() where span.count > 1 {
            if index.isMultiple(of: 512) { try Task.checkCancellation(); context.strokePath() }
            context.addLines(between: span.map(transform))
        }
        context.strokePath()
    }

    static func dashedArrow(from start: CGPoint, to end: CGPoint, in context: CGContext, color: CGColor,
                            width: Double, dash: [CGFloat], minLength: Double = 5,
                            headLength: Double = 8, headHalfWidth: Double = 3.5) {
        let delta = SIMD2(end.x - start.x, end.y - start.y)
        let length = simd_length(delta)
        guard length >= minLength else { return }
        let dir = delta / length, normal = SIMD2(-dir.y, dir.x)
        let tail = SIMD2(end.x, end.y) - dir * min(headLength, length / 2)
        let side = normal * min(headHalfWidth, length / 4)
        strokeLines([start, end], in: context, color: color, width: width, dash: dash)
        strokeLines([CGPoint(x: tail.x + side.x, y: tail.y + side.y), end,
                     CGPoint(x: tail.x - side.x, y: tail.y - side.y)], in: context, color: color, width: width)
    }

    static func spanBounds(_ spans: [[SIMD2<Double>]], extra: [SIMD2<Double>] = []) -> CGRect {
        var low = SIMD2<Double>(repeating: .infinity), high = -low
        for span in spans { for p in span { low = simd_min(low, p); high = simd_max(high, p) } }
        for p in extra { low = simd_min(low, p); high = simd_max(high, p) }
        guard low.x.isFinite else { return CGRect(x: -0.5, y: -0.5, width: 1, height: 1) }
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }
}

struct ShopDrawingSheet: Sendable {
    typealias SectionAxis = ShopDrawingSettings.SectionAxis
    typealias SectionPosition = ShopDrawingSettings.SectionPosition

    struct Source: Hashable, Sendable {
        let documentID: CADID
        let evaluationID: UUID
        let bodyID: CADID
        let meshID: UUID

        init(_ part: PartEvaluation, body: EvaluatedBody) {
            documentID = part.package.manifest.documentId
            evaluationID = part.evaluationID
            bodyID = body.id
            meshID = body.scene.mesh.id
        }
    }

    enum View: Hashable, Sendable {
        case top, front, right, isometric
        case section(axis: SectionAxis, reversed: Bool)

        static let orthographic: [Self] = [.top, .front, .right]

        init(dimensionView: ShopDrawingDimension.View) {
            self = switch dimensionView {
            case .top: .top
            case .front: .front
            case .right: .right
            }
        }

        var title: String {
            switch self {
            case .top: "Top"
            case .front: "Front"
            case .right: "Right"
            case .isometric: "Isometric (NTS)"
            case .section: "Section A-A"
            }
        }

        var towardViewer: SIMD3<Double> {
            switch self {
            case .top: SIMD3(0, 0, 1)
            case .front: SIMD3(0, -1, 0)
            case .right: SIMD3(1, 0, 0)
            case .isometric: SIMD3(1, -1, 1) / sqrt(3.0)
            case .section(let axis, let reversed): Self.viewNormal(to: axis).towardViewer * (reversed ? -1 : 1)
            }
        }

        var right: SIMD3<Double> {
            switch self {
            case .top, .front: SIMD3(1, 0, 0)
            case .right: SIMD3(0, 1, 0)
            case .isometric: SIMD3(1, 1, 0) / sqrt(2.0)
            case .section(let axis, let reversed): Self.viewNormal(to: axis).right * (reversed ? -1 : 1)
            }
        }

        var up: SIMD3<Double> { simd_cross(towardViewer, right) }

        func project(_ vector: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(simd_dot(vector, right), simd_dot(vector, up))
        }

        func extents(of size: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(simd_dot(size, simd_abs(right)), simd_dot(size, simd_abs(up)))
        }

        private static func viewNormal(to axis: SectionAxis) -> Self {
            switch axis {
            case .x: .right
            case .y: .front
            case .z: .top
            }
        }
    }

    enum Section: Sendable {
        case placed(Double, DisplayMesh?)
        case invalidPosition(requested: Double?, message: String)
    }

    let source: Source
    let mesh: DisplayMesh
    let bodyName: String
    let unit: LengthUnit
    private(set) var revision: UInt64
    let origin: SIMD3<Double>
    let size: SIMD3<Double>
    private var sectionPosition: SectionPosition
    private(set) var sectionAxis: SectionAxis
    private(set) var sectionReversed: Bool
    private(set) var section: Section
    let outlines: [View: [[SIMD2<Double>]]]
    let usesFacetedVisibility: Bool
    private(set) var hiddenOutlines: [View: [[SIMD2<Double>]]]? = nil
    private(set) var isometricOutlines: [[SIMD2<Double>]]? = nil
    let visibleEntries: [View: [ShopDrawingHoleCenter: SIMD3<Double>]]
    let visibleThreadEntries: [View: [Int: SIMD3<Double>]]
    let holes: [ShopDrawingHole]
    let threads: [ShopDrawingThread]
    let pocketCandidates: [ShopDrawingPocketCandidate]
    let sourceIssues: [String]

    var sectionView: View { .section(axis: sectionAxis, reversed: sectionReversed) }
    var cutView: View { sectionAxis == .y ? .right : .front }
    var sectionCoordinate: Double? { if case .placed(let coordinate, _) = section { coordinate } else { nil } }
    var sectionMesh: DisplayMesh? { if case .placed(_, let mesh) = section { mesh } else { nil } }
    var sectionPositionIssue: String? { if case .invalidPosition(_, let message) = section { message } else { nil } }
    var evaluatedSectionCoordinate: Double? {
        if case .invalidPosition(let requested, _) = section { requested } else { sectionCoordinate }
    }

    func pocketCandidate(for dimension: ShopDrawingPocketDimension) -> ShopDrawingPocketCandidate? {
        pocketCandidates.first { $0.matches(dimension) }
    }

    private struct CacheKey: Hashable, Sendable {
        let source: Source
        let annotationMeshID: UUID
        let poseTranslation: SIMD3<Double>?
        let poseRotation: SIMD4<Double>?
        let bodyName: String
        let unit: LengthUnit
        let includesPocketCandidates: Bool
    }

    private static let sheetCache = BoundedCache<CacheKey, ShopDrawingSheet>(capacity: 8)

    static func prepare(for body: EvaluatedBody, named name: String, sectionFraction: Double,
                        sectionAxis: SectionAxis = .z, sectionReversed: Bool = false, includesHiddenEdges: Bool = false,
                        includesIsometricView: Bool = false,
                        in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        try await prepare(for: body, named: name, sectionPosition: .fraction(sectionFraction),
                          sectionAxis: sectionAxis, sectionReversed: sectionReversed, includesHiddenEdges: includesHiddenEdges,
                          includesIsometricView: includesIsometricView, in: part, geometry: geometry)
    }

    static func prepare(for body: EvaluatedBody, named name: String? = nil, sectionPosition: SectionPosition,
                        sectionAxis: SectionAxis = .z, sectionReversed: Bool = false, includesHiddenEdges: Bool = false,
                        includesIsometricView: Bool = false,
                        in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        try await prepare(for: body, annotationBody: body, annotationPose: nil, named: name, sectionPosition: sectionPosition,
                          sectionAxis: sectionAxis, sectionReversed: sectionReversed, includesHiddenEdges: includesHiddenEdges,
                          includesIsometricView: includesIsometricView, includesPocketCandidates: true,
                          in: part, geometry: geometry)
    }

    static func drawingBody(_ id: CADID, in part: PartEvaluation) -> EvaluatedBody? {
        guard let version = part.active[id] else { return nil }
        return usesComponentPlacement(of: id, in: part) ? part.assembledBody(version) : part.versions[version]
    }

    private static func usesComponentPlacement(of id: CADID, in part: PartEvaluation) -> Bool {
        let manifest = part.package.manifest
        guard manifest.components.contains(where: { $0.placement != nil }) else { return false }
        let pose = manifest.componentPlacement(forBody: id).rigidPose
        return pose.translation != .zero || pose.rotation.imag != .zero
    }

    static func prepare(forBodyID id: CADID, sectionPosition: SectionPosition,
                        sectionAxis: SectionAxis = .z, sectionReversed: Bool = false, includesHiddenEdges: Bool = false,
                        includesIsometricView: Bool = false, in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        guard let body = drawingBody(id, in: part), let authored = part.versions[body.version] else {
            throw ShopDrawingError.message("The drawing body is unavailable in the current model.")
        }
        let pose = usesComponentPlacement(of: id, in: part) ? part.placementFromComponentLocal(for: body.version) : nil
        return try await prepare(for: body, annotationBody: authored, annotationPose: pose,
                                 named: nil, sectionPosition: sectionPosition, sectionAxis: sectionAxis, sectionReversed: sectionReversed,
                                 includesHiddenEdges: includesHiddenEdges, includesIsometricView: includesIsometricView,
                                 includesPocketCandidates: true, in: part, geometry: geometry)
    }

    static func fabricationDrawing(for body: EvaluatedBody, in part: PartEvaluation,
                                   geometry: GeometryService) async throws -> ConfigurationFabricationPackage.Drawing {
        guard part.active[body.id] == body.version, let authored = part.versions[body.version],
              part.assembledBody(body.version)?.scene.mesh.id == body.scene.mesh.id else {
            throw ShopDrawingError.message("The drawing body is unavailable in the verified fabrication replay.")
        }
        let pose = part.placementFromComponentLocal(for: body.version)
        let sheet = try await prepare(for: body, annotationBody: authored, annotationPose: pose,
                                      named: nil, sectionPosition: .fraction(0.5), sectionAxis: .z, sectionReversed: false,
                                      includesHiddenEdges: false, includesIsometricView: false, includesPocketCandidates: false,
                                      in: part, geometry: geometry)
        guard let height = sheet.sectionCoordinate else {
            throw ShopDrawingError.message(sheet.sectionPositionIssue ?? "The middle-Z section is unavailable.")
        }
        let drawing = try await ShopDrawingPDF.renderPreview { try .render(sheet, captureVectors: true) }
        let svg = try ShopDrawingExportFormat.svg.encode(drawing)
        let warnings = sheet.usesFacetedVisibility ? ["Orthographic visibility uses faceted geometry for modeled threads."] : []
        return ConfigurationFabricationPackage.Drawing(svg: svg, sectionHeightMm: height, warnings: warnings)
    }

    private static func prepare(for body: EvaluatedBody, annotationBody: EvaluatedBody, annotationPose: AssemblyRigidPose?,
                                named name: String?, sectionPosition: SectionPosition, sectionAxis: SectionAxis, sectionReversed: Bool,
                                includesHiddenEdges: Bool, includesIsometricView: Bool, includesPocketCandidates: Bool,
                                in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        let unit = part.package.manifest.displayLengthUnit
        let bodyName = name ?? BodyDisplayNames(part.package.manifest.bodies).label(for: body.id)
        let cacheKey = CacheKey(
            source: Source(part, body: body),
            annotationMeshID: annotationBody.scene.mesh.id,
            poseTranslation: annotationPose?.translation,
            poseRotation: annotationPose?.rotation.vector,
            bodyName: bodyName,
            unit: unit,
            includesPocketCandidates: includesPocketCandidates
        )
        if var cached = sheetCache.get(cacheKey) {
            cached.revision = part.package.manifest.revision
            let needSection = sectionPosition != cached.sectionPosition || sectionAxis != cached.sectionAxis || sectionReversed != cached.sectionReversed
            let needHidden = includesHiddenEdges && cached.hiddenOutlines == nil
            let needIso = includesIsometricView && cached.isometricOutlines == nil
            if needSection || needHidden || needIso {
                let baseSheet = cached
                async let updatedSection: Section? = needSection
                    ? try prepareSection(sectionPosition, axis: sectionAxis, reversed: sectionReversed,
                                         origin: baseSheet.origin, of: body, in: part, geometry: geometry)
                    : nil
                async let addedHidden: [View: [[SIMD2<Double>]]]? = needHidden
                    ? try await baseSheet.addingHiddenEdges(of: body.scene.solid, geometry: geometry).hiddenOutlines
                    : nil
                async let addedIso: [[SIMD2<Double>]]? = needIso
                    ? try await baseSheet.addingIsometricView(of: body.scene.solid, geometry: geometry).isometricOutlines
                    : nil
                if let s = try await updatedSection {
                    cached.section = s
                    cached.sectionPosition = sectionPosition
                    cached.sectionAxis = sectionAxis
                    cached.sectionReversed = sectionReversed
                }
                if let h = try await addedHidden { cached.hiddenOutlines = h }
                if let i = try await addedIso { cached.isometricOutlines = i }
                sheetCache.set(cacheKey, value: cached)
            }
            var result = cached
            if !includesHiddenEdges { result.hiddenOutlines = nil }
            if !includesIsometricView { result.isometricOutlines = nil }
            return result
        }

        let properties = body.scene.properties
        let size = properties.maximum - properties.minimum
        let origin = properties.minimum + size / 2
        let history = BodyFeatureGraph(of: annotationBody, in: part)
        let authoredThreads = try await ShopDrawingThread.resolve(for: annotationBody, in: part, history: history, using: geometry)
        let threads = annotationPose.map { pose in authoredThreads.map { $0.placed(by: pose) } } ?? authoredThreads
        // OCCT's exact hidden-line pass can stall on modelled helical sidewalls.
        let hasModeledThread = threads.contains { part.states[$0.id] == .valid } || part.package.manifest.features.contains { feature in
            switch feature.parameters {
            case .leadScrew, .matchingNut:
                return feature.outputs.contains { history.contains(BodyVersion($0.bodyId, feature.id)) }
            default: return false
            }
        }
        let solid = body.scene.solid
        async let projectionsTask: [View: GeometryService.DrawingProjection] = withThrowingTaskGroup(
            of: (View, GeometryService.DrawingProjection).self
        ) { group in
            for view in View.orthographic {
                group.addTask {
                    try Task.checkCancellation()
                    let p = try await geometry.drawingProjection(of: solid, origin: origin,
                                                                 right: view.right, towardViewer: view.towardViewer,
                                                                 includesHiddenEdges: includesHiddenEdges,
                                                                 usesFacetedVisibility: hasModeledThread)
                    return (view, p)
                }
            }
            var map: [View: GeometryService.DrawingProjection] = [:]
            for try await (view, projection) in group { map[view] = projection }
            return map
        }
        async let sectionTask = prepareSection(sectionPosition, axis: sectionAxis, reversed: sectionReversed,
                                               origin: origin, of: body, in: part, geometry: geometry)
        async let holesTask = ShopDrawingHoles.resolve(for: annotationBody, in: part, history: history, using: geometry)
        async let pocketsTask: [ShopDrawingPocketCandidate] = includesPocketCandidates
            ? try await ShopDrawingPocket.resolve(for: annotationBody, in: part, origin: origin, pose: annotationPose, geometry: geometry)
            : []
        async let isoTask: [[SIMD2<Double>]]? = includesIsometricView
            ? try await geometry.drawingLines(of: solid, origin: origin, right: View.isometric.right,
                                              towardViewer: View.isometric.towardViewer,
                                              usesFacetedVisibility: hasModeledThread)
            : nil

        let projections = try await projectionsTask
        for view in View.orthographic {
            guard let projection = projections[view], !projection.lines.isEmpty else {
                throw ShopDrawingError.message("The \(view.title.lowercased()) view has no drawable outline.")
            }
        }
        let section = try await sectionTask
        let authoredHoles = try await holesTask
        let holes = annotationPose.map { pose in authoredHoles.map { $0.placed(by: pose) } } ?? authoredHoles
        let pocketCandidates = try await pocketsTask
        let visibleEntries = Dictionary(uniqueKeysWithValues: projections.map { view, projection in
            (view, ShopDrawingHoles.visibleEntries(of: holes, in: view, arcs: projection.visibleCircularArcs))
        })
        let visibleThreadEntries = Dictionary(uniqueKeysWithValues: projections.map { view, projection in
            (view, ShopDrawingThread.visibleEntries(of: threads, in: view, arcs: projection.visibleCircularArcs))
        })
        let calloutIDs = Set(holes.map(\.id) + threads.map(\.id))
        let sourceIssues = (part.upstreamFailures[body.version] ?? []).compactMap { feature -> String? in
            guard !calloutIDs.contains(feature.id) else { return nil }
            return "\(feature.name) — \(part.states[feature.id]?.message ?? "The result is unavailable.")"
        }
        let actualFaceted = projections.values.contains(where: \.usesFacetedVisibility)
        var isometricOutlines: [[SIMD2<Double>]]? = nil
        if includesIsometricView {
            let lines: [[SIMD2<Double>]]
            if actualFaceted != hasModeledThread {
                lines = try await geometry.drawingLines(of: solid, origin: origin, right: View.isometric.right,
                                                        towardViewer: View.isometric.towardViewer,
                                                        usesFacetedVisibility: actualFaceted)
            } else {
                lines = try await isoTask ?? []
            }
            guard !lines.isEmpty else { throw ShopDrawingError.message("The isometric view has no drawable outline.") }
            isometricOutlines = lines
        }
        let sheet = Self(source: cacheKey.source, mesh: body.scene.mesh, bodyName: bodyName, unit: unit,
                         revision: part.package.manifest.revision, origin: origin, size: size,
                         sectionPosition: sectionPosition, sectionAxis: sectionAxis, sectionReversed: sectionReversed, section: section,
                         outlines: projections.mapValues(\.lines),
                         usesFacetedVisibility: actualFaceted,
                         hiddenOutlines: includesHiddenEdges ? projections.mapValues(\.hiddenLines) : nil,
                         isometricOutlines: isometricOutlines,
                         visibleEntries: visibleEntries, visibleThreadEntries: visibleThreadEntries,
                         holes: holes, threads: threads, pocketCandidates: pocketCandidates,
                         sourceIssues: sourceIssues)
        sheetCache.set(cacheKey, value: sheet)
        return sheet
    }

    func updatingSection(_ position: SectionPosition, axis: SectionAxis, reversed: Bool,
                         for body: EvaluatedBody, in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        try Task.checkCancellation()
        guard source == Source(part, body: body) else {
            throw ShopDrawingError.message("The drawing body changed. Refresh the sheet.")
        }
        var sheet = self
        sheet.revision = part.package.manifest.revision
        if position != sectionPosition || axis != sectionAxis || reversed != sectionReversed {
            sheet.section = try await Self.prepareSection(position, axis: axis, reversed: reversed,
                                                          origin: origin, of: body, in: part, geometry: geometry)
            sheet.sectionPosition = position
            sheet.sectionAxis = axis
            sheet.sectionReversed = reversed
        }
        return sheet
    }

    private static func prepareSection(_ position: SectionPosition, axis: SectionAxis, reversed: Bool,
                                       origin: SIMD3<Double>, of body: EvaluatedBody,
                                       in part: PartEvaluation, geometry: GeometryService) async throws -> Section {
        let manifest = part.package.manifest
        let requested: Double?
        do {
            requested = try position.coordinate(in: manifest)
        } catch {
            return .invalidPosition(requested: nil, message: "Check the world section coordinate. \(error.localizedDescription)")
        }
        let coordinate: Double
        do {
            coordinate = try resolveSectionCoordinate(requested.map(SectionPosition.coordinate) ?? position,
                                                      axis: axis, bounds: body.scene.properties,
                                                      unit: manifest.displayLengthUnit)
        } catch {
            return .invalidPosition(requested: requested, message: error.localizedDescription)
        }
        var sectionOrigin = origin
        sectionOrigin[axis.index] = coordinate
        let view = View.section(axis: axis, reversed: reversed)
        let slice = try await geometry.section(of: body.scene.solid, origin: sectionOrigin, normal: view.towardViewer)
        return .placed(coordinate, slice?.mesh)
    }

    func addingHiddenEdges(of solid: Solid, geometry: GeometryService) async throws -> Self {
        guard hiddenOutlines == nil else { return self }
        let origin = origin, faceted = usesFacetedVisibility
        let traces: [View: [[SIMD2<Double>]]] = try await withThrowingTaskGroup(of: (View, [[SIMD2<Double>]]).self) { group in
            for view in View.orthographic {
                group.addTask {
                    try Task.checkCancellation()
                    let p = try await geometry.drawingProjection(of: solid, origin: origin, right: view.right,
                                                                 towardViewer: view.towardViewer, includesHiddenEdges: true,
                                                                 usesFacetedVisibility: faceted)
                    return (view, p.hiddenLines)
                }
            }
            var result: [View: [[SIMD2<Double>]]] = [:]
            for try await (view, lines) in group { result[view] = lines }
            return result
        }
        var sheet = self
        sheet.hiddenOutlines = traces
        return sheet
    }

    func addingIsometricView(of solid: Solid, geometry: GeometryService) async throws -> Self {
        guard isometricOutlines == nil else { return self }
        try Task.checkCancellation()
        let view = View.isometric
        let lines = try await geometry.drawingLines(of: solid, origin: origin, right: view.right, towardViewer: view.towardViewer,
                                                   usesFacetedVisibility: usesFacetedVisibility)
        guard !lines.isEmpty else { throw ShopDrawingError.message("The isometric view has no drawable outline.") }
        var sheet = self
        sheet.isometricOutlines = lines
        return sheet
    }

    static func resolveSectionCoordinate(_ position: SectionPosition, axis: SectionAxis,
                                         bounds: SolidProperties, unit: LengthUnit,
                                         parameters: [String: ParameterValue] = [:]) throws -> Double {
        let extent = axis.worldBounds(of: bounds)
        switch position {
        case .fraction(let fraction):
            guard ShopDrawingSettings.sectionRange.contains(fraction) else {
                throw ShopDrawingError.message("Set the section position between 1% and 99% of the body.")
            }
            return extent.lowerBound + (extent.upperBound - extent.lowerBound) * fraction
        case .coordinate, .coordinateFormula:
            let resolved: Double?
            do { resolved = try position.coordinateValue(using: parameters) }
            catch { throw ShopDrawingError.message("Check the world section coordinate. \(error.localizedDescription)") }
            guard let coordinate = resolved, ShopDrawingSettings.sectionCoordinateRange.contains(coordinate),
                  coordinate > extent.lowerBound, coordinate < extent.upperBound else {
                let axisLabel = axis.rawValue.uppercased()
                let minimum = unit.formatLength(extent.lowerBound, grouped: false)
                let maximum = unit.formatLength(extent.upperBound, grouped: false)
                throw ShopDrawingError.message("Enter a world \(axisLabel) coordinate strictly between \(minimum) and \(maximum), or choose Percentage.")
            }
            return coordinate
        }
    }

    func length(_ value: Double) -> String {
        "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)"
    }

    func overallDimensionLabel(for axis: SectionAxis, tolerance: ShopDrawingSettings.DimensionTolerance?) -> String {
        dimensionLabel(size[axis.index], tolerance: tolerance)
    }

    func dimensionLabel(_ value: Double, tolerance: ShopDrawingSettings.DimensionTolerance?, includingUnit: Bool = true) -> String {
        let suffix = includingUnit ? " \(unit.rawValue)" : ""
        guard let tolerance else { return Dimensions.format(value, unit: unit) + suffix }
        func deviation(_ millimeters: Double) -> String {
            Dimensions.formatMeasurement(millimeters / unit.multiplier, fractionDigits: 6, grouped: false)
        }
        let limits = tolerance.upper == tolerance.lower ? "±\(deviation(tolerance.upper))"
            : "+\(deviation(tolerance.upper))/−\(deviation(tolerance.lower))"
        return "\(Dimensions.format(value, unit: unit)) \(limits)" + suffix
    }
}

extension ShopDrawingSettings.SectionPosition {
    func coordinate(in manifest: PartManifest) throws -> Double? {
        switch self {
        case .fraction: nil
        case .coordinate(let coordinate): coordinate
        case .coordinateFormula(let formula): try manifest.evaluateParameterFormula(formula, as: .length)
        }
    }
}

extension ShopDrawingSettings.SectionAxis {
    func worldBounds(of properties: SolidProperties) -> ClosedRange<Double> {
        properties.minimum[index]...properties.maximum[index]
    }
}

/// Positions are measured along a principal spindle axis through the middle
/// of the drawing body's transverse bounds. Never infer an OD from an arc.
struct ShopTurningSchedule: Sendable {
    typealias Axis = ShopDrawingSettings.SectionAxis

    struct Rim: Sendable {
        let diameter: Double
        let reference: String?
    }

    struct Station: Sendable {
        let coordinate: Double
        var rims: [Rim]
        var diameters: [Double] { rims.map(\.diameter) }
    }

    let axis: Axis
    let stations: [Station]
    var datum: Double { stations[0].coordinate }
    var references: Set<String> { Set(stations.flatMap { $0.rims.compactMap(\.reference) }) }

    func validate(_ tolerances: [String: ShopDrawingSettings.DimensionTolerance],
                  callouts: [String: ShopDrawingSettings.RimCallout] = [:]) throws {
        guard !tolerances.isEmpty || !callouts.isEmpty else { return }
        try ShopDrawingSettings.RimCallout.validate(callouts)
        guard tolerances.count <= 64 else { throw ShopDrawingError.message("Limit the drawing to 64 diameter tolerances.") }
        guard Set(tolerances.keys).union(callouts.keys).isSubset(of: references) else {
            throw ShopDrawingError.message("An annotated rim is no longer available on this axis. Check the axis or remove the missing rim in Rim Callouts.")
        }
        for (index, station) in stations.enumerated() {
            for rim in station.rims {
                guard let key = rim.reference, let limits = tolerances[key] else { continue }
                guard limits.lower < rim.diameter else {
                    throw ShopDrawingError.message("The lower limit at S\(index + 1) must leave a positive diameter.")
                }
            }
        }
    }

    init(axis: Axis, mesh: DisplayMesh, origin: SIMD3<Double>) throws {
        let i = axis.index, j = (i + 1) % 3, k = (i + 2) % 3
        let epsilon = 0.000001
        var circles: [(coordinate: Double, rim: Rim)] = []
        let rings = Dictionary(mesh.circularEdges.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), duplicate = Set<String>()
        for edge in mesh.edges {
            guard let rim = rings[edge.key], edge.points.count > 2,
                  hypot(rim.normal[j], rim.normal[k]) <= 1e-8,
                  simd_distance(mesh.edgePoints[edge.points.lowerBound], mesh.edgePoints[edge.points.upperBound - 1]) <= 1e-7
            else { continue }
            let center = mesh.origin + rim.center
            guard hypot(center[j] - origin[j], center[k] - origin[k]) <= epsilon else { continue }
            let key = mesh.edgeReferences[edge.key]
            if let key, !seen.insert(key).inserted { duplicate.insert(key) }
            circles.append((center[i], Rim(diameter: rim.radius * 2, reference: key)))
        }
        circles.sort { $0.coordinate < $1.coordinate }
        var grouped: [Station] = []
        for circle in circles {
            if let last = grouped.last, circle.coordinate - last.coordinate <= epsilon {
                grouped[grouped.count - 1].rims.append(circle.rim)
            } else {
                grouped.append(Station(coordinate: circle.coordinate, rims: [circle.rim]))
            }
        }
        guard grouped.count >= 2 else {
            throw ShopDrawingError.message("Turning Schedule needs at least two planes with complete circular rims centered on the \(axis.rawValue.uppercased()) axis through the body bounds. Choose the shaft axis or turn the schedule off.")
        }
        for index in grouped.indices {
            let ordered = grouped[index].rims.sorted { $0.diameter > $1.diameter }
            grouped[index].rims = ordered.reduce(into: [Rim]()) { values, rim in
                if let last = values.last, last.diameter - rim.diameter <= epsilon {
                    // Do not transfer a tolerance between indistinguishable rims.
                    values[values.count - 1] = Rim(diameter: last.diameter, reference: nil)
                } else if let key = rim.reference, duplicate.contains(key) {
                    values.append(Rim(diameter: rim.diameter, reference: nil))
                } else { values.append(rim) }
            }
        }
        guard grouped.count <= 192, grouped.allSatisfy({ $0.rims.count <= 4 }) else {
            throw ShopDrawingError.message("Turning Schedule supports up to 192 stations and four diameters per station. Simplify the profile or turn the schedule off.")
        }
        self.axis = axis
        stations = grouped
    }

    private struct CacheKey: Hashable, Sendable {
        let axis: Axis
        let meshID: UUID
        let origin: SIMD3<Double>
    }
    private enum CachedOutcome: Sendable {
        case schedule(ShopTurningSchedule)
        case error(String)
    }
    private static let cache = BoundedCache<CacheKey, CachedOutcome>(capacity: 16)

    static func cached(axis: Axis, mesh: DisplayMesh, origin: SIMD3<Double>) throws -> Self {
        let key = CacheKey(axis: axis, meshID: mesh.id, origin: origin)
        if let hit = cache.get(key) {
            switch hit {
            case .schedule(let s): return s
            case .error(let message): throw ShopDrawingError.message(message)
            }
        }
        do {
            let schedule = try Self(axis: axis, mesh: mesh, origin: origin)
            cache.set(key, value: .schedule(schedule))
            return schedule
        } catch {
            cache.set(key, value: .error(error.localizedDescription))
            throw error
        }
    }

    func profiles(all: Bool, callouts: [String: ShopDrawingSettings.RimCallout], paperSize: ShopDrawingSettings.PaperSize) -> [[Int]] {
        let indices = stations.indices.filter { i in
            all || stations[i].rims.contains { rim in rim.reference.map { callouts[$0] != nil } ?? false }
        }
        let count = paperSize == .letter || paperSize == .a4 ? 3 : 4
        return stride(from: 0, to: indices.count, by: count).map { Array(indices[$0..<min($0 + count, indices.count)]) }
    }

    func ranges(on paperSize: ShopDrawingSettings.PaperSize) -> [Range<Int>] {
        let count = paperSize == .letter || paperSize == .a4 ? 12 : 17
        return stride(from: 0, to: stations.count, by: count).map { $0..<min(stations.count, $0 + count) }
    }
}

/// Signed diametral deviations. Both boundaries may lie on the same side of nominal.
struct ShopShaftFit {
    // Selected ISO 286-2 deviations in micrometers, through nominal Ø120.
    // Source: STEINEL, Guide units, "Tolerances according to DIN EN ISO 286-2".
    enum Pair: String, CaseIterable {
        case g6 = "H7/g6", h6 = "H7/h6", k6 = "H7/k6", p6 = "H7/p6"

        func calculate(_ diameter: Double) throws -> ShopShaftFit {
            let bounds = [3.0, 6, 10, 18, 30, 50, 80, 120]
            guard diameter > 0, let i = bounds.firstIndex(where: { diameter <= $0 }) else {
                throw ShopDrawingError.message("Select a nominal diameter above 0 and through 120 mm.")
            }
            let boreUpper = [10.0, 12, 15, 18, 21, 25, 30, 35][i]
            let width = [6.0, 8, 9, 11, 13, 16, 19, 22][i]
            let lower: Double = switch self {
            case .g6: -[2.0, 4, 5, 6, 7, 9, 10, 12][i] - width
            case .h6: -width
            case .k6: [0.0, 1, 1, 1, 2, 2, 2, 3][i]
            case .p6: [6.0, 12, 15, 18, 22, 26, 32, 37][i]
            }
            return try ShopShaftFit(shaft: .init(diameter: diameter, lower: lower / 1000, upper: (lower + width) / 1000),
                                    bore: .init(diameter: diameter, upper: boreUpper / 1000))
        }
    }

    enum Kind: String { case clearance, interference, transition, lineToLine }

    struct Limits {
        let diameter: Double
        let lower: Double
        let upper: Double
        var minimum: Double { diameter + lower }
        var maximum: Double { diameter + upper }

        init(diameter: Double, lower: Double = 0, upper: Double = 0) throws {
            let range = ShopDrawingSettings.sectionCoordinateRange
            guard range.contains(diameter), diameter > 0, range.contains(lower), range.contains(upper) else {
                throw ShopDrawingError.message("Use a positive diameter and values within ±100,000 mm.")
            }
            guard lower <= upper else {
                throw ShopDrawingError.message("The lower deviation must be less than or equal to the upper deviation.")
            }
            guard diameter + lower > 0 else {
                throw ShopDrawingError.message("The minimum diameter must be positive.")
            }
            self.diameter = diameter
            self.lower = lower
            self.upper = upper
        }
    }

    let shaft: Limits
    let bore: Limits
    let minimumClearance: Double
    let maximumClearance: Double

    var kind: Kind {
        if minimumClearance == 0 && maximumClearance == 0 { return .lineToLine }
        if minimumClearance >= 0 { return .clearance }
        if maximumClearance <= 0 { return .interference }
        return .transition
    }

    init(shaft: Limits, bore: Limits) {
        self.shaft = shaft
        self.bore = bore
        // Treat only arithmetic round-off in coincident boundaries as zero.
        func gap(_ hole: Double, _ journal: Double) -> Double {
            let difference = hole - journal
            return abs(difference) <= 2 * max(hole.ulp, journal.ulp) ? 0 : difference
        }
        minimumClearance = gap(bore.minimum, shaft.maximum)
        maximumClearance = gap(bore.maximum, shaft.minimum)
    }
}

/// Independent dimensional extremes along a single measurement chain.
struct ShopToleranceStack {
    enum Direction: String { case add, subtract }

    struct Term {
        let limits: ShopShaftFit.Limits
        let direction: Direction

        init(limits: ShopShaftFit.Limits, direction: Direction) {
            self.limits = limits
            self.direction = direction
        }

        init(nominal: Double, lower: Double, upper: Double, direction: Direction) throws {
            try self.init(limits: .init(diameter: nominal, lower: lower, upper: upper), direction: direction)
        }
    }

    let nominal: Double
    let minimum: Double
    let maximum: Double

    // Keep the rounding residual when adding differently sized dimensions.
    // A small shim can fall between two much larger, cancelling terms.
    private struct Sum {
        private var sum = 0.0
        private var residual = 0.0
        private var resolution = 0.0

        mutating func add(_ value: Double) {
            let next = sum + value
            if abs(sum) >= abs(value) {
                residual += (sum - next) + value
            } else {
                residual += (value - next) + sum
            }
            sum = next
            resolution = max(resolution, value.ulp)
        }

        var result: Double {
            let total = sum + residual
            // As in shaft fits, ignore only round-off at contact, including unit conversion.
            return abs(total) <= 2 * resolution ? 0 : total
        }
    }

    init(_ terms: [Term]) throws {
        guard (2...32).contains(terms.count) else {
            throw ShopDrawingError.message("Use 2 to 32 dimensions in a stack.")
        }
        var nominal = Sum(), low = Sum(), high = Sum()
        for term in terms {
            let limits = term.limits
            let size = term.direction == .add ? limits.diameter : -limits.diameter
            nominal.add(size)
            low.add(size)
            high.add(size)
            low.add(term.direction == .add ? limits.lower : -limits.upper)
            high.add(term.direction == .add ? limits.upper : -limits.lower)
        }
        self.nominal = nominal.result
        minimum = low.result
        maximum = high.result
    }
}

enum ShopDrawingError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

struct ShopDrawingPDF: Sendable {
    let data: Data
    let issues: [String]
    let vectorPage: ShopDrawingVectorPage?

    init(data: Data, issues: [String], vectorPage: ShopDrawingVectorPage? = nil) {
        self.data = data
        self.issues = issues
        self.vectorPage = vectorPage
    }

    static func renderPreview(_ operation: @escaping @Sendable () throws -> Self) async throws -> Self {
        try Task.checkCancellation()
        // Register the child with the requesting task before rendering can
        // start. A detached worker could begin before its cancellation
        // handler was installed, missing a cancellation during the render.
        let rendered = try await withThrowingTaskGroup(of: Self.self) { group in
            group.addTask(priority: .userInitiated) {
                try Task.checkCancellation()
                return try operation()
            }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
        try Task.checkCancellation()
        return rendered
    }

    static func render(_ sheet: ShopDrawingSheet, dimensions: [ShopDrawingDimension] = [],
                       centerMarks: Bool = false, boltCircles: Bool = false, holeDimensionGuides: Bool = false, hiddenEdges: Bool = false,
                       isometricView: Bool = false, turningAxis: ShopDrawingSettings.SectionAxis? = nil,
                       holeTable: ShopDrawingSettings.HoleTable? = nil,
                       turningTolerances: [String: ShopDrawingSettings.DimensionTolerance] = [:], shaftDimensions: Bool = false,
                       rimCallouts: [String: ShopDrawingSettings.RimCallout] = [:],
                       paperSize: ShopDrawingSettings.PaperSize = .a3,
                       printScale: ShopDrawingSettings.PrintScale = .automatic,
                       titleBlock: ShopDrawingSettings.TitleBlock = .init(),
                       overallTolerances: ShopDrawingSettings.OverallTolerances = .init(),
                       detailView: ShopDrawingSettings.DetailView? = nil,
                       pocketDimensions: [ShopDrawingPocketDimension] = [],
                       captureVectors: Bool = false) throws -> Self {
        try Task.checkCancellation()
        guard !hiddenEdges || sheet.hiddenOutlines != nil else {
            throw ShopDrawingError.message("The hidden drawing edges have not been prepared.")
        }
        guard !isometricView || sheet.isometricOutlines != nil else {
            throw ShopDrawingError.message("The isometric linework has not been prepared.")
        }
        let schedule = try turningAxis.map { try ShopTurningSchedule.cached(axis: $0, mesh: sheet.mesh, origin: sheet.origin) }
        try schedule?.validate(turningTolerances, callouts: rimCallouts)
        let profiles = schedule?.profiles(all: shaftDimensions, callouts: rimCallouts, paperSize: paperSize) ?? []
        let ranges = schedule?.ranges(on: paperSize) ?? []
        let pointsPerMillimeter = DrawingPDFPainter.mm
        let sheetSize: CGSize = switch paperSize {
        case .a3: DrawingPDFPainter.a3Size
        case .a4: CGSize(width: 297 * pointsPerMillimeter, height: 210 * pointsPerMillimeter)
        case .letter: CGSize(width: 11 * 72, height: 8.5 * 72)
        case .tabloid: CGSize(width: 17 * 72, height: 11 * 72)
        }
        let table = try holeTable.map { try ShopHoleTable($0, sheet: sheet) }
        let groups = table?.ranges(on: paperSize) ?? []
        let ordinates = table?.ordinateSheets(on: paperSize) ?? []
        let pageCount = 1 + ranges.count + profiles.count + groups.count + ordinates.count
        let (data, outcome) = try DrawingPDFPainter.makePDF(
            size: sheetSize,
            title: sheet.bodyName + " - Shop Drawing",
            errorMessage: "MacCad couldn’t create the PDF sheet."
        ) { context, page -> ([String], ShopDrawingVectorPage?) in
            let canvas = ShopDrawingCanvas(pdf: context, captureVectors: captureVectors)
            let designer = Designer(context: canvas)
            var issues: [String] = []
            try DrawingPDFPainter.page(context) {
                issues = try designer.draw(sheet, dimensions: HoleDimensions(sheet: sheet, definitions: dimensions),
                                           pockets: PocketDimensions(sheet: sheet, definitions: pocketDimensions), centerMarks: centerMarks,
                                           boltCircles: boltCircles, holeDimensionGuides: holeDimensionGuides,
                                           hiddenEdges: hiddenEdges, isometricView: isometricView, detailView: detailView,
                                           paperSize: paperSize, printScale: printScale,
                                           titleBlock: titleBlock, overallTolerances: overallTolerances,
                                           page: page, pointsPerMillimeter: pointsPerMillimeter, pageCount: pageCount)
            }
            if let schedule {
                let pages = Designer(context: ShopDrawingCanvas(pdf: context, captureVectors: false))
                for (index, range) in ranges.enumerated() {
                    try DrawingPDFPainter.page(context) {
                        try pages.drawSchedule(sheet, schedule: schedule, stations: range, tolerances: turningTolerances, paperSize: paperSize,
                                               page: page, pageNumber: index + 2, pageCount: pageCount)
                    }
                }
                for (index, stations) in profiles.enumerated() {
                    try DrawingPDFPainter.page(context) {
                        try pages.drawProfiles(sheet, schedule: schedule, indices: stations, tolerances: turningTolerances,
                                               callouts: rimCallouts, page: page, pageNumber: ranges.count + index + 2,
                                               pageCount: pageCount)
                    }
                }
            }
            if let table {
                let pages = Designer(context: ShopDrawingCanvas(pdf: context, captureVectors: false))
                for (index, range) in groups.enumerated() {
                    try DrawingPDFPainter.page(context) {
                        try pages.drawHoleTable(sheet, table: table, rows: range, page: page,
                                                pageNumber: pageCount - ordinates.count - groups.count + index + 1, pageCount: pageCount)
                    }
                }
                for (index, dimensions) in ordinates.enumerated() {
                    try DrawingPDFPainter.page(context) {
                        try pages.drawOrdinates(sheet, table: table, dimensions: dimensions, page: page,
                                                pageNumber: pageCount - ordinates.count + index + 1, pageCount: pageCount)
                    }
                }
            }
            return (issues, canvas.page(in: page))
        }
        return Self(data: data, issues: outcome.0, vectorPage: outcome.1)
    }

    private struct DimensionGuide {
        let label: String
        let number: Int
        let view: ShopDrawingSheet.View
        let geometry: ShopDrawingResolvedDimension.Guide
        let measurement: String?
    }

    private struct DimensionNote {
        let text: String
        let value: String?
    }

    private struct PocketDimensions {
        var rows: [DimensionNote] = []
        var guides: [DimensionGuide] = []
        var issues: [String] = []

        init(sheet: ShopDrawingSheet, definitions: [ShopDrawingPocketDimension]) {
            for (index, definition) in definitions.enumerated() {
                let number = index + 1
                let label = "PD\(number)"
                let view = ShopDrawingSheet.View(dimensionView: definition.view)
                let description = "\(definition.kind.title) · \(view.title)"
                guard let candidate = sheet.pocketCandidate(for: definition) else {
                    rows.append(DimensionNote(text: "\(description) · Unavailable", value: nil))
                    let issue = definition.kind == .width
                        ? "The pocket floor edge is unavailable in this view."
                        : "The pocket entry or floor is unavailable in this view."
                    issues.append("\(label) — \(issue) Repair or remove the dimension.")
                    continue
                }
                let value = sheet.dimensionLabel(candidate.value, tolerance: definition.tolerance)
                rows.append(DimensionNote(text: "\(description) · \(candidate.title)", value: value))
                let geometry = ShopDrawingResolvedDimension.Guide(from: candidate.start, to: candidate.end, witness: nil, marksBound: false)
                guides.append(DimensionGuide(label: label, number: number, view: view, geometry: geometry, measurement: value))
            }
        }
    }

    private struct HoleDimensions {
        struct Mark {
            let number: Int
            let view: ShopDrawingSheet.View
            let center: ShopDrawingCenter

            var label: String { "P\(number)" }
        }

        private struct MarkKey: Hashable {
            let view: ShopDrawingSheet.View
            let center: ShopDrawingHoleCenter
        }

        var marks: [Mark] = []
        var rows: [DimensionNote] = []
        var guides: [DimensionGuide] = []
        var issues: [String] = []

        init(sheet: ShopDrawingSheet, definitions: [ShopDrawingDimension]) {
            var numbers: [MarkKey: Int] = [:]
            for definition in definitions {
                let result = sheet.resolve(definition)
                let view = ShopDrawingSheet.View(dimensionView: definition.view)
                guard let value = result.value, result.points.count == (definition.second == nil ? 1 : 2) else {
                    rows.append(DimensionNote(text: "\(view.title) · Unavailable", value: nil))
                    issues.append("D\(rows.count) — \(result.issue ?? "The hole dimension is unavailable.")")
                    continue
                }
                let labels = result.points.map { center in
                    let key = MarkKey(view: view, center: center.id)
                    if let number = numbers[key] { return "P\(number)" }
                    let number = marks.count + 1
                    numbers[key] = number
                    let mark = Mark(number: number, view: view, center: center)
                    marks.append(mark)
                    return mark.label
                }
                let description = switch definition.kind {
                case .fromLeft: "\(labels[0]) from left"
                case .fromRight: "\(labels[0]) from right"
                case .fromBottom: "\(labels[0]) from bottom"
                case .fromTop: "\(labels[0]) from top"
                case .centerSpacing: "\(labels[0]) to \(labels[1])"
                case .horizontalSpacing: "\(labels[0]) to \(labels[1]) horizontal"
                case .verticalSpacing: "\(labels[0]) to \(labels[1]) vertical"
                }
                let label = sheet.dimensionLabel(value, tolerance: definition.tolerance)
                rows.append(DimensionNote(text: "\(view.title) · \(description)", value: label))
                if let guide = result.guide(relativeTo: sheet.origin) {
                    guides.append(DimensionGuide(label: "D\(rows.count)", number: rows.count, view: view, geometry: guide,
                                                 measurement: definition.tolerance == nil ? nil : label))
                }
            }
        }
    }

    private struct Designer {
    private struct Layout {
        let margin, notesWidth, panelBottom, panelHeight, heading, footerRule: Double

        init(paperSize: ShopDrawingSettings.PaperSize, pageHeight: Double) {
            let compact = paperSize == .a4 || paperSize == .letter
            margin = compact ? 24 : 34; notesWidth = compact ? 230 : 305
            let (topInset, bottom): (Double, Double) = switch paperSize {
            case .a4, .letter: (86, 72); case .a3: (149, 114); case .tabloid: (114, 100)
            }
            panelBottom = bottom; panelHeight = min(282, (pageHeight - topInset - bottom - 14) / 2)
            heading = pageHeight - (compact ? 30 : 50); footerRule = compact ? 60 : 91
        }
    }

        private struct Panel {
            let frame: CGRect
            var drawingCenter: CGPoint { CGPoint(x: frame.midX, y: frame.midY - 8) }

            func point(_ p: SIMD2<Double>, scale: Double) -> CGPoint {
                CGPoint(x: drawingCenter.x + p.x * scale, y: drawingCenter.y + p.y * scale)
            }
        }

        private struct DetailWindow {
            let view: ShopDrawingSheet.View
            let center: SIMD2<Double>
            let halfSize: SIMD2<Double>
            let scale: Double
            let sourceFrame: CGRect
            let insetSize: CGSize

            func contains(_ point: SIMD2<Double>) -> Bool {
                abs(point.x - center.x) <= halfSize.x && abs(point.y - center.y) <= halfSize.y
            }

            func clip(_ start: SIMD2<Double>, _ end: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>)? {
                let delta = end - start
                guard delta != .zero else { return nil }
                var low = 0.0, high = 1.0
                for axis in 0..<2 {
                    let minimum = center[axis] - halfSize[axis], maximum = center[axis] + halfSize[axis]
                    if delta[axis] == 0 {
                        guard (minimum...maximum).contains(start[axis]) else { return nil }
                    } else {
                        let a = (minimum - start[axis]) / delta[axis], b = (maximum - start[axis]) / delta[axis]
                        low = max(low, min(a, b))
                        high = min(high, max(a, b))
                        guard low < high else { return nil }
                    }
                }
                return (low == 0 ? start : start + delta * low, high == 1 ? end : start + delta * high)
            }

            func clipping(_ outlines: [[SIMD2<Double>]]) throws -> [[SIMD2<Double>]] {
                var clipped: [[SIMD2<Double>]] = []
                for outline in outlines {
                    try Task.checkCancellation()
                    var current: [SIMD2<Double>] = []
                    for (start, end) in zip(outline, outline.dropFirst()) {
                        guard let (from, to) = clip(start, end) else { continue }
                        if current.last == from { current.append(to) }
                        else {
                            if !current.isEmpty { clipped.append(current) }
                            current = [from, to]
                        }
                    }
                    if !current.isEmpty { clipped.append(current) }
                }
                return clipped
            }
        }

        private typealias DrawingText = DrawingPDFPainter.TextRun

        let context: ShopDrawingCanvas
        private let ink = DrawingPDFPainter.ink
        private let secondary = DrawingPDFPainter.secondary
        private let rule = DrawingPDFPainter.rule
        private let accent = DrawingPDFPainter.accent
        private let hatch = DrawingPDFPainter.hatch

        private func fillRect(_ rect: CGRect, color: CGColor) { context.setFillColor(color); context.fill(rect) }
        private func strokeRect(_ rect: CGRect, color: CGColor, width: Double = 0.6) {
            context.setStrokeColor(color); context.setLineWidth(width); context.stroke(rect)
        }
        private func drawBadgeBox(_ rect: CGRect, stroke color: CGColor, width: Double = 0.6) {
            fillRect(rect, color: DrawingPDFPainter.white); strokeRect(rect, color: color, width: width)
        }
        private func drawRotatedOutlines(_ spans: [[SIMD2<Double>]], center: CGPoint, vertical: Bool,
                                         scale: Double, color: CGColor, width: Double) throws {
            for (index, span) in spans.enumerated() {
                if index.isMultiple(of: 512) { try Task.checkCancellation() }
                line(span.map { CGPoint(x: center.x + (vertical ? $0.y : $0.x) * scale,
                                        y: center.y + (vertical ? -$0.x : $0.y) * scale) }, color: color, width: width)
            }
        }

        func drawProfiles(_ sheet: ShopDrawingSheet, schedule: ShopTurningSchedule, indices: [Int],
                          tolerances: [String: ShopDrawingSettings.DimensionTolerance],
                          callouts: [String: ShopDrawingSettings.RimCallout], page: CGRect,
                          pageNumber: Int, pageCount: Int) throws {
            let compact = page.height < 700, margin = compact ? 22.0 : 32.0
            let top = page.maxY - margin, right = page.maxX - margin, side = right - (compact ? 340 : 455)
            let axis = schedule.axis.rawValue.uppercased(), axial = schedule.axis.index
            let view: ShopDrawingSheet.View = schedule.axis == .y ? .right : .front, vertical = schedule.axis == .z
            fillRect(page, color: DrawingPDFPainter.white)
            text("SHAFT DIMENSIONS    /    \(axis) AXIS", x: margin, y: top - 9, size: 12, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: top - 36, size: 22, bold: true, maxWidth: side - margin)
            text("MODEL REVISION \(sheet.revision)     ·     Sheet \(pageNumber) of \(pageCount)", x: side, y: top - 9, size: 11, bold: true, color: secondary)
            text("From S1   ·   \(axis) = \(sheet.length(schedule.datum))   ·   Dimensions in \(sheet.unit.rawValue)", x: side, y: top - 35, size: 11, color: accent)
            let bandTop = top - 51, rowHeight = (bandTop - margin - 23) / Double(max(indices.count, 2))
            for (slot, index) in indices.enumerated() {
                let station = schedule.stations[index], y = bandTop - Double(slot) * rowHeight, base = y - rowHeight
                let diameter = station.rims[0].diameter
                line([CGPoint(x: margin, y: y), CGPoint(x: right, y: y)], color: rule)
                fillRect(CGRect(x: margin, y: y - 28, width: 38, height: 20), color: accent)
                text("S\(index + 1)", x: margin + 5, y: y - 22, size: 11, bold: true, color: DrawingPDFPainter.white)
                text("\(axis) = \(sheet.length(station.coordinate))", x: margin + 49, y: y - 22, size: 11, bold: true)
                let frame = CGRect(x: margin + 25, y: base + 35, width: side - margin - 103, height: rowHeight - 70)
                let scale = min(frame.width / sheet.size[axial], frame.height / (vertical ? sheet.size.x : sheet.size.z))
                let cx = frame.midX, cy = frame.midY
                let x = cx + (station.coordinate - sheet.origin[axial]) * scale
                let x0 = cx + (schedule.datum - sheet.origin[axial]) * scale, r = diameter * scale / 2
                try drawRotatedOutlines(sheet.outlines[view] ?? [], center: CGPoint(x: cx, y: cy), vertical: vertical, scale: scale, color: secondary, width: 0.6)
                line([CGPoint(x: x, y: cy - r), CGPoint(x: x, y: cy + r)], color: accent, width: 1.6)
                let extensionX = frame.maxX + 13
                for sign in [-1.0, 1.0] {
                    let end = CGPoint(x: extensionX, y: cy + sign * r)
                    line([CGPoint(x: x, y: end.y), CGPoint(x: extensionX + 4, y: end.y)], color: hatch)
                    arrow(at: end, toward: SIMD2(0, r > 7 ? sign : -sign), color: accent)
                }
                let end = r + (r > 7 ? 0 : 9)
                line([CGPoint(x: extensionX, y: cy - end), CGPoint(x: extensionX, y: cy + end)], color: accent)
                text("Ø" + Dimensions.format(diameter, unit: sheet.unit), x: extensionX + 6, y: cy - 3, size: 9, bold: true, color: accent)
                let baseline = base + 13, from = CGPoint(x: x0, y: baseline), to = CGPoint(x: x, y: baseline)
                line([CGPoint(x: x0, y: cy), CGPoint(x: x0, y: baseline - 5)], color: hatch)
                if index > 0 {
                    line([CGPoint(x: x, y: cy - r), CGPoint(x: x, y: baseline - 5)], color: hatch)
                    let outside = x - x0 < 18
                    line([CGPoint(x: x0 - (outside ? 10 : 0), y: baseline), CGPoint(x: x + (outside ? 10 : 0), y: baseline)], color: accent)
                    arrow(at: from, toward: SIMD2(outside ? 1 : -1, 0), color: accent)
                    arrow(at: to, toward: SIMD2(outside ? -1 : 1, 0), color: accent)
                }
                let label = textLine(index == 0 ? "S1" : Dimensions.format(station.coordinate - schedule.datum, unit: sheet.unit), size: 10, bold: true, color: accent)
                drawText(label, x: x - x0 > label.width + 15 ? (x + x0 - label.width) / 2 : x + 13, y: baseline + 3)

                let pitch = min(32, (rowHeight - 24) / Double(station.rims.count)), center = base + rowHeight * 0.5
                for (offset, rim) in station.rims.enumerated() {
                    let lineY = center + (Double(station.rims.count - 1) / 2 - Double(offset)) * pitch
                    let value = "Ø" + sheet.dimensionLabel(rim.diameter, tolerance: rim.reference.flatMap { tolerances[$0] }, includingUnit: false)
                    let markX = right - (compact ? 189 : 230)
                    let size = 12 * min(1, (markX - side - 8) / max(1, textLine(value, size: 12, bold: true, color: ink).width))
                    guard size >= 8 else { throw ShopDrawingError.message("Choose a larger sheet to print the diameter at S\(index + 1).") }
                    text(value, x: side, y: lineY - 4, size: size, bold: true)
                    if let note = rim.reference.flatMap({ callouts[$0] }) { drawCallout(note, unit: sheet.unit, x: markX, y: lineY, right: right) }
                }
            }
            line([CGPoint(x: margin, y: margin + 23), CGPoint(x: right, y: margin + 23)], color: rule)
            text("Profile locators · NTS    /    Largest rim dimensioned    /    Circularity ○    /    Circular runout ↗    /    Ra in µm",
                 x: margin, y: margin + 3, size: 10, color: secondary)
        }

        private func drawCallout(_ note: ShopDrawingSettings.RimCallout, unit: LengthUnit, x: Double, y: Double, right: Double) {
            context.setStrokeColor(ink); context.setLineWidth(0.8)
            if let datum = note.datum {
                context.stroke(CGRect(x: x, y: y - 9, width: 18, height: 18))
                text(datum, x: x + 5, y: y - 4, size: 11, bold: true)
            }
            if let control = note.control, let tolerance = note.toleranceMM {
                let value = Dimensions.formatMeasurement(tolerance / unit.multiplier, fractionDigits: 6, grouped: false)
                let width = max(36, textLine(value, size: 9, bold: false, color: ink).width + 9), left = x + 24
                context.stroke(CGRect(x: left, y: y - 9, width: 18, height: 18))
                if control == .circularity {
                    context.strokeEllipse(in: CGRect(x: left + 4, y: y - 5, width: 10, height: 10))
                } else {
                    let tip = CGPoint(x: left + 14, y: y + 5)
                    line([CGPoint(x: left + 4, y: y - 5), tip], color: ink)
                    arrow(at: tip, toward: SIMD2(0.707, 0.707), color: ink)
                }
                context.stroke(CGRect(x: left + 18, y: y - 9, width: width, height: 18))
                text(value, x: left + 22, y: y - 3, size: 9)
                if let letter = note.relativeTo {
                    context.stroke(CGRect(x: left + 18 + width, y: y - 9, width: 18, height: 18))
                    text(letter, x: left + 23 + width, y: y - 3, size: 10, bold: true)
                }
            }
            if let ra = note.raMicrometers {
                let start = right - 73
                line([CGPoint(x: start, y: y), CGPoint(x: start + 5, y: y - 8),
                      CGPoint(x: start + 14, y: y + 8), CGPoint(x: right, y: y + 8)], color: ink)
                text("Ra " + Dimensions.formatMeasurement(ra, fractionDigits: 6, grouped: false), x: start + 16, y: y - 4, size: 9)
            }
        }

        func drawOrdinates(_ sheet: ShopDrawingSheet, table: ShopHoleTable, dimensions: ShopHoleTable.OrdinateSheet,
                           page: CGRect, pageNumber: Int, pageCount: Int) throws {
            let margin = 28.0, top = page.height - margin, right = page.width - margin
            let datum = CGColor(red: 0.65, green: 0.24, blue: 0.06, alpha: 1)
            let teal = CGColor(red: 0.02, green: 0.39, blue: 0.35, alpha: 1)
            let white = DrawingPDFPainter.white
            fillRect(page, color: white)
            let axes = dimensions.x.isEmpty ? "Y" : dimensions.y.isEmpty ? "X" : "X + Y"
            text("ORDINATE DIMENSIONS    /    \(table.view.title.uppercased()) VIEW    /    \(axes)",
                 x: margin, y: top - 9, size: 12, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: top - 37, size: 22, bold: true, maxWidth: right - margin - 225)
            text("MODEL REVISION \(sheet.revision)", x: right - 185, y: top - 9, size: 10, bold: true, color: secondary)
            text("Sheet \(pageNumber) of \(pageCount)    /    \(sheet.unit.rawValue)    /    NTS",
                 x: right - 185, y: top - 34, size: 11, color: secondary)
            line([CGPoint(x: margin, y: top - 51), CGPoint(x: right, y: top - 51)], color: rule)

            // Reserve label gutters outside the maximum possible part bounds,
            // independent of aspect ratio. Fan out only beyond the silhouette.
            let xGutter = dimensions.y.isEmpty ? 15.0 : 116.0
            let yGutter = dimensions.x.isEmpty ? 15.0 : 116.0
            let frame = CGRect(x: margin + xGutter, y: margin + 44, width: right - margin - xGutter - 15,
                               height: top - 60 - yGutter - margin - 44)
            let mid = CGPoint(x: frame.midX, y: frame.midY)
            let extents = table.view.extents(of: sheet.size)
            let scale = min(frame.width / extents.x, frame.height / extents.y)
            let zero = CGPoint(x: mid.x + scale * table.offset.x, y: mid.y + scale * table.offset.y)
            let left = mid.x - extents.x * scale / 2, upper = mid.y + extents.y * scale / 2
            let byTag = Dictionary(uniqueKeysWithValues: table.rows.map { row in
                (row.tag, CGPoint(x: zero.x + scale * row.xMM, y: zero.y + scale * row.yMM))
            })
            func ordinate(_ stations: [ShopHoleTable.Station], alongX: Bool) throws {
                let anchors = stations.map { Double(alongX ? zero.x : zero.y) + scale * $0.valueMM }
                let limits = alongX ? Double(frame.minX)...Double(frame.maxX) : Double(frame.minY)...Double(frame.maxY)
                let labels = ShopHoleTable.spread(anchors, in: limits)
                let regular = alongX ? accent : teal
                var seen = Set<String>()
                for (index, station) in stations.enumerated() {
                    let label = ShopHoleTable.number(station.valueMM, sheet.unit)
                    guard seen.insert(label).inserted else {
                        throw ShopDrawingError.message("Distinct ordinates round to \(label) \(sheet.unit.rawValue). Use the full-precision hole CSV or turn off ordinate sheets.")
                    }
                    let color = station.isDatum ? datum : regular
                    let along = anchors[index], end = labels[index]
                    let centers = station.tags.compactMap { byTag[$0] }
                    let start: CGPoint
                    if alongX {
                        start = CGPoint(x: along, y: station.isDatum ? 2 * mid.y - upper : centers.map(\.y).min() ?? zero.y)
                    } else {
                        start = CGPoint(x: station.isDatum ? 2 * mid.x - left : centers.map(\.x).max() ?? zero.x, y: along)
                    }
                    let edge = alongX ? CGPoint(x: along, y: upper + 4) : CGPoint(x: left - 4, y: along)
                    context.saveGState()
                    context.setLineDash(phase: 0, lengths: station.isDatum ? [9, 3, 2, 3] : [4, 2])
                    line([start, edge], color: color.copy(alpha: 0.65) ?? color, width: station.isDatum ? 0.9 : 0.55)
                    context.restoreGState()
                    let elbow = alongX ? CGPoint(x: end, y: upper + 24) : CGPoint(x: left - 24, y: end)
                    let tip = alongX ? CGPoint(x: end, y: upper + 33) : CGPoint(x: left - 33, y: end)
                    line([edge, elbow, tip], color: color, width: 0.85)
                    let run = textLine(label, size: 10, bold: true, color: color)
                    guard run.width <= 78 else { throw ShopDrawingError.message("Ordinate label too long. Change drawing units.") }
                    if alongX {
                        context.saveGState()
                        context.translateBy(x: tip.x + 3.4, y: tip.y + 4)
                        context.rotate(by: .pi / 2)
                        drawText(run, x: 0, y: 0)
                        context.restoreGState()
                    } else {
                        drawText(run, x: tip.x - 4 - run.width, y: tip.y - 3.4)
                    }
                    for point in centers {
                        let d = 3.2
                        let a = alongX ? CGPoint(x: point.x - d, y: point.y) : CGPoint(x: point.x, y: point.y - d)
                        let b = alongX ? CGPoint(x: point.x + d, y: point.y) : CGPoint(x: point.x, y: point.y + d)
                        line([a, b], color: color, width: 1.1)
                    }
                }
            }
            try ordinate(dimensions.x, alongX: true)
            try ordinate(dimensions.y, alongX: false)
            try drawRotatedOutlines(sheet.outlines[table.view] ?? [], center: mid, vertical: false, scale: scale, color: ink, width: 0.9)
            context.setStrokeColor(datum)
            context.setLineWidth(1.3)
            context.strokeEllipse(in: CGRect(x: zero.x - 4, y: zero.y - 4, width: 8, height: 8))
            line([CGPoint(x: margin, y: margin + 20), CGPoint(x: right, y: margin + 20)], color: rule)
            text("Origin    /    " + table.datumTitle, x: margin, y: margin, size: 11, bold: true, color: datum)
            text("+X right    /    +Y up    /    See hole table for tags and sizes", x: right - 295, y: margin, size: 10, color: secondary)
        }

        func drawHoleTable(_ sheet: ShopDrawingSheet, table: ShopHoleTable, rows: Range<Int>,
                           page: CGRect, pageNumber: Int, pageCount: Int) throws {
            let margin = 28.0, top = page.height - margin, right = page.width - margin
            let start = page.width * 0.49, width = right - start
            let unit = sheet.unit
            let white = DrawingPDFPainter.white
            let blue = CGColor(red: 0.02, green: 0.34, blue: 0.56, alpha: 1)
            let datum = CGColor(red: 0.67, green: 0.25, blue: 0.06, alpha: 1)
            let pale = CGColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1)
            let baseline = top - 102
            let pitch = min(47.0, (baseline - margin - 36) / Double(rows.count))
            let size = min(11.0, width / 41)
            fillRect(page, color: white)
            text("HOLE TABLE    /    \(table.view.title.uppercased()) VIEW", x: margin, y: top - 9, size: 12, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: top - 37, size: 22, bold: true, maxWidth: right - margin - 225)
            text("MODEL REVISION \(sheet.revision)", x: right - 185, y: top - 9, size: 10, bold: true, color: secondary)
            text("Sheet \(pageNumber) of \(pageCount)    /    \(unit.rawValue)    /    NTS", x: right - 185, y: top - 34, size: 11, color: secondary)
            line([CGPoint(x: margin, y: top - 51), CGPoint(x: right, y: top - 51)], color: rule)
            text("Origin    /    " + table.datumTitle, x: margin, y: top - 76, size: 12, bold: true, color: datum)
            text("Rows \(rows.lowerBound + 1)–\(rows.upperBound) of \(table.rows.count)", x: start, y: top - 76, size: 11, bold: true, color: accent)
            let frame = CGRect(x: margin + 52, y: margin + 72, width: start - margin - 120, height: baseline - margin - 105)
            let extents = table.view.extents(of: sheet.size)
            let scale = min(frame.width / extents.x, frame.height / extents.y)
            let mid = CGPoint(x: frame.midX, y: frame.midY)
            try drawRotatedOutlines(sheet.outlines[table.view] ?? [], center: mid, vertical: false,
                                    scale: scale, color: secondary, width: 0.75)
            let zero = CGPoint(x: mid.x + scale * table.offset.x, y: mid.y + scale * table.offset.y)
            func axis(_ x: Double, _ y: Double, _ label: String) {
                func p(_ along: Double, _ across: Double) -> CGPoint {
                    CGPoint(x: zero.x + along * x - across * y, y: zero.y + along * y + across * x)
                }
                let points = [p(-5, 0), p(23, 0), p(18, 2.5), p(23, 0), p(18, -2.5)]
                line(points, color: white, width: 3)
                line(points, color: datum, width: 1.4)
                let a = p(32, 0)
                fillRect(CGRect(x: a.x - 8, y: a.y - 6, width: 16, height: 12), color: white)
                text(label, x: a.x - 6, y: a.y - 3, size: 9, bold: true, color: datum)
            }
            axis(1, 0, "+X"); axis(0, 1, "+Y")

            let columns = [0.0, 0.135, 0.355, 0.575, 0.79, 1.0]
            func cells(_ values: [String], y: Double, header: Bool) {
                for (i, value) in values.enumerated() {
                    let room = width * (columns[i + 1] - columns[i]) - 10
                    let color = header ? white : (i == 0 ? blue : ink)
                    let bold = header || i == 0
                    let fitted = size * min(1, room / max(1, textLine(value, size: size, bold: bold, color: color).width))
                    text(value, x: start + width * columns[i] + 5, y: y, size: fitted, bold: bold, color: color)
                }
            }
            fillRect(CGRect(x: start, y: baseline, width: width, height: 20), color: accent)
            cells(["TAG", "X", "Y", "BORE Ø", "ENTRY Ø"], y: baseline + 6, header: true)
            for (index, row) in table.rows[rows].enumerated() {
                let y = baseline - Double(index + 1) * pitch
                if index.isMultiple(of: 2) { fillRect(CGRect(x: start, y: y, width: width, height: pitch), color: pale) }
                func n(_ mm: Double) -> String { ShopHoleTable.number(mm, unit) }
                cells([row.tag, n(row.xMM), n(row.yMM), row.cut.map { n($0.diameterMM) } ?? "—", n(row.entryMM)],
                      y: y + 0.60 * pitch, header: false)
                text(row.detail(unit: unit), x: start + width * columns[1] + 5, y: y + 0.17 * pitch,
                     size: size - 0.5, color: secondary)
                line([CGPoint(x: start, y: y), CGPoint(x: right, y: y)], color: rule, width: 0.45)
            }
            let leaders = table.leaders(in: frame, scale: scale, zero: zero, rows: rows, left: margin + 33, right: start - 49)
            for leader in leaders {
                let point = leader.point
                let x = point.x < mid.x ? margin : start - 49
                line(leader.path, color: white, width: 2.4)
                line(leader.path, color: blue, width: 0.8)
                fillRect(CGRect(x: point.x - 1.7, y: point.y - 1.7, width: 3.4, height: 3.4), color: blue)
                let box = CGRect(x: x, y: leader.y - 8, width: 33, height: 16)
                drawBadgeBox(box, stroke: blue)
                let run = textLine(leader.tag, size: 9, bold: true, color: blue)
                drawText(run, x: box.midX - run.width / 2, y: leader.y - 3)
            }
            line([CGPoint(x: margin, y: margin + 20), CGPoint(x: right, y: margin + 20)], color: rule)
            text("Visible entry centers only    /    +X right    /    +Y up    /    See sheet 1 for hole callouts", x: margin, y: margin, size: 10, color: secondary)
            if !table.missing.isEmpty {
                text("\(table.missing.count) tags reserved • not visible", x: right - 172, y: margin, size: 10, bold: true, color: datum)
            }
        }

        func drawSchedule(_ sheet: ShopDrawingSheet, schedule: ShopTurningSchedule, stations range: Range<Int>,
                          tolerances: [String: ShopDrawingSettings.DimensionTolerance],
                          paperSize: ShopDrawingSettings.PaperSize, page: CGRect, pageNumber: Int, pageCount: Int) throws {
            let compact = page.height < 700, margin = compact ? 24.0 : 34.0
            let width = page.width - 2 * margin, top = page.height - margin, right = page.width - margin
            let axis = schedule.axis.rawValue.uppercased(), stationHeight = compact ? 19.0 : 23.0
            let tableTop = margin + 44 + stationHeight * Double(max(range.count, 6))
            let vertical = schedule.axis == .z, view: ShopDrawingSheet.View = schedule.axis == .y ? .right : .front
            let frame = CGRect(x: margin + 24, y: tableTop + 76, width: width - 48, height: top - 129 - tableTop - 76)
            let axial = schedule.axis.index
            let scale = min(frame.width / sheet.size[axial], frame.height / (vertical ? sheet.size.x : sheet.size.z))
            func number(_ value: Double) -> String { Dimensions.format(value, unit: sheet.unit) }
            func tag(_ index: Int) -> String { "S\(index + 1)" }

            fillRect(page, color: DrawingPDFPainter.white)
            text("TURNING SCHEDULE    /    \(axis) AXIS", x: margin, y: top - 8, size: 12, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: top - 38, size: 23, bold: true, maxWidth: width - 224)
            text("MODEL REVISION \(sheet.revision)", x: right - 200, y: top - 8, size: 11, bold: true, color: secondary)
            text("\(paperSize.rawValue) landscape · Sheet \(pageNumber) of \(pageCount)", x: right - 200, y: top - 32, size: 12, color: secondary)
            line([CGPoint(x: margin, y: top - 52), CGPoint(x: right, y: top - 52)], color: rule)
            text("Datum S1   ·   \(axis) = \(sheet.length(schedule.datum))   ·   Travel along +\(axis)", x: margin, y: top - 73, size: 11, bold: true, color: accent)
            text("\(view.title) view · NTS", x: right - 118, y: top - 73, size: 11, color: secondary)

            // Z points up in Front. Rotate that projection so positive travel always reads left to right.
            context.setLineDash(phase: 0, lengths: [9, 3, 2, 3])
            line([CGPoint(x: margin, y: frame.midY), CGPoint(x: right, y: frame.midY)], color: hatch)
            context.setLineDash(phase: 0, lengths: [])
            try drawRotatedOutlines(sheet.outlines[view] ?? [], center: CGPoint(x: frame.midX, y: frame.midY), vertical: vertical, scale: scale, color: ink, width: 0.85)
            // Alternate sides to spread tight clusters of shoulders. Average two greedy passes to preserve order while keeping each tag close to its rim.
            for rail in 0...1 {
                let indexes = Array(stride(from: range.lowerBound + rail, to: range.upperBound, by: 2))
                let positions = indexes.map { frame.midX + (schedule.stations[$0].coordinate - sheet.origin[axial]) * scale }
                var left = positions, right = positions
                for i in positions.indices.dropFirst() { left[i] = max(left[i], left[i - 1] + 36) }
                for i in positions.indices.reversed().dropFirst() { right[i] = min(right[i], right[i + 1] - 36) }
                let sign = rail == 0 ? -1.0 : 1.0, elbow = frame.midY + sign * (frame.height / 2 + 4), labelY = elbow + sign * 31
                for (slot, index) in indexes.enumerated() {
                    let x = positions[slot], y = frame.midY + sign * (schedule.stations[index].rims[0].diameter / 2) * scale
                    let lower = margin + 16 + 36 * Double(slot), upper = margin + width - 16 - 36 * Double(indexes.count - slot - 1)
                    let labelX = min(upper, max(lower, (left[slot] + right[slot]) / 2))
                    line([CGPoint(x: x, y: y), CGPoint(x: x, y: elbow), CGPoint(x: labelX, y: labelY - sign * 8)], color: accent, width: 0.6)
                    fillRect(CGRect(x: x - 1.3, y: y - 1.3, width: 2.6, height: 2.6), color: accent)
                    context.fill(CGRect(x: labelX - 14, y: labelY - 8, width: 28, height: 16))
                    let label = textLine(tag(index), size: 10, bold: true, color: DrawingPDFPainter.white)
                    drawText(label, x: labelX - label.width / 2, y: labelY - 3.3)
                }
            }

            let columns = [0.0, 0.105, 0.255, 0.405, 0.56, 1.0].map { margin + width * $0 + 6 }
            fillRect(CGRect(x: margin, y: tableTop - 2, width: width, height: 23), color: accent)
            for (column, header) in ["Station", "World \(axis)", "From S1", "From previous", "Rim diameters (\(sheet.unit.rawValue))"].enumerated() {
                text(header, x: columns[column], y: tableTop + 6, size: 10, bold: true, color: DrawingPDFPainter.white)
            }
            for (slot, index) in range.enumerated() {
                let station = schedule.stations[index], y = tableTop - Double(slot + 1) * stationHeight
                if !slot.isMultiple(of: 2) {
                    fillRect(CGRect(x: margin, y: y - 2, width: width, height: stationHeight), color: CGColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1))
                }
                let step = index == 0 ? "—" : number(station.coordinate - schedule.stations[index - 1].coordinate)
                let diameters = station.rims.map { rim in
                    "Ø" + sheet.dimensionLabel(rim.diameter, tolerance: rim.reference.flatMap { tolerances[$0] }, includingUnit: false)
                }.joined(separator: "   ·   ")
                for (column, value) in [tag(index), number(station.coordinate), number(station.coordinate - schedule.datum), step, diameters].enumerated() {
                    let bold = column == 0 || column == 4, color = column == 0 ? accent : ink, size = compact ? 10.0 : 12.0
                    let fitted = size * min(1, (columns[column + 1] - columns[column] - 12) / max(1, textLine(value, size: size, bold: bold, color: color).width))
                    guard fitted >= 8 else { throw ShopDrawingError.message("The diameter limits at \(tag(index)) are too long to print. Choose a larger sheet or simplify the tolerances.") }
                    text(value, x: columns[column], y: y + 4, size: fitted, bold: bold, color: color)
                }
            }
            line([CGPoint(x: margin, y: margin + 24), CGPoint(x: right, y: margin + 24)], color: rule)
            text("All dimensions in \(sheet.unit.rawValue)   ·   Complete concentric rims, including bores and chamfers. Partial and off-axis rims omitted.",
                 x: margin, y: margin + 4, size: 10, color: secondary)
        }

        func draw(_ sheet: ShopDrawingSheet, dimensions: HoleDimensions, pockets: PocketDimensions, centerMarks: Bool, boltCircles: Bool,
                  holeDimensionGuides: Bool, hiddenEdges: Bool, isometricView: Bool, detailView: ShopDrawingSettings.DetailView?,
                  paperSize: ShopDrawingSettings.PaperSize, printScale: ShopDrawingSettings.PrintScale,
                  titleBlock: ShopDrawingSettings.TitleBlock, overallTolerances: ShopDrawingSettings.OverallTolerances,
                  page: CGRect, pointsPerMillimeter: Double, pageCount: Int) throws -> [String] {
            let layout = Layout(paperSize: paperSize, pageHeight: page.height)
            let margin = layout.margin, width = page.width - 2 * margin, notesWidth = layout.notesWidth
            let columnsWidth = width - notesWidth - 16, panelWidth = (columnsWidth - 14) / 2, panelHeight = layout.panelHeight
            let bottom = layout.panelBottom, top = bottom + panelHeight + 14, right = margin + panelWidth + 14, noteX = margin + columnsWidth + 16
            let panels: [ShopDrawingSheet.View: Panel] = [
                .top: Panel(frame: CGRect(x: margin, y: top, width: panelWidth, height: panelHeight)),
                .front: Panel(frame: CGRect(x: margin, y: bottom, width: panelWidth, height: panelHeight)),
                .right: Panel(frame: CGRect(x: right, y: bottom, width: panelWidth, height: panelHeight)),
                sheet.sectionView: Panel(frame: CGRect(x: right, y: top, width: panelWidth, height: panelHeight))
            ]
            let scaleLimit = min((panelWidth - 100) / max(sheet.size.x, sheet.size.y), (panelHeight - 100) / max(sheet.size.y, sheet.size.z))
            let ratios: [Double] = [100, 50, 20, 10, 5, 2, 1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 0.005, 0.002, 0.001, 0.0005, 0.0002, 0.0001]
            let automaticRatio = ratios.first { $0 * pointsPerMillimeter <= scaleLimit } ?? scaleLimit / pointsPerMillimeter
            let requestedRatio = printScale.ratio
            let scaleFits = requestedRatio.map { $0 * pointsPerMillimeter <= scaleLimit } ?? true
            let ratio = scaleFits ? (requestedRatio ?? automaticRatio) : automaticRatio, scale = ratio * pointsPerMillimeter
            let scaleLabel = ratio >= 1 ? "\(formatScale(ratio)):1" : "1:\(formatScale(1 / ratio))"

            fillRect(page, color: DrawingPDFPainter.white)
            text("SHOP DRAWING", x: margin, y: layout.heading, size: 13, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: layout.heading - 33, size: 27, bold: true, maxWidth: columnsWidth)
            text("MODEL REVISION \(sheet.revision)", x: noteX, y: layout.heading, size: 12, bold: true, color: secondary)
            text("\(paperSize.rawValue) landscape · Sheet 1 of \(pageCount)", x: noteX, y: layout.heading - 26, size: 12, color: secondary)
            line([CGPoint(x: margin, y: layout.heading - 51), CGPoint(x: page.width - margin, y: layout.heading - 51)], color: rule)

            var dimensionAreas: [ShopDrawingSheet.View: [CGRect]] = [:], standaloneMarks: [ShopDrawingSheet.View: [CGPoint]] = [:], cutAreas: [CGRect] = []
            for view in ShopDrawingSheet.View.orthographic + [sheet.sectionView] {
                try Task.checkCancellation()
                guard let panel = panels[view] else { continue }
                strokeRect(panel.frame, color: rule)
                text(view.title, x: panel.frame.minX + 12, y: panel.frame.maxY - 22, size: 13, bold: true)
                if view == sheet.sectionView {
                    try drawSection(sheet, in: panel, scale: scale)
                    if sheet.sectionMesh == nil {
                        text(sheet.sectionPositionIssue == nil ? "No material at this position" : "Section position unavailable",
                             x: panel.frame.minX + 12, y: panel.frame.minY + 12, size: 12, color: secondary)
                    }
                } else {
                    if hiddenEdges, let spans = sheet.hiddenOutlines?[view] {
                        try context.withLayer(.hidden) { try drawHiddenEdges(spans, in: panel, scale: scale) }
                    }
                    if boltCircles {
                        context.withLayer(.center) {
                            drawBoltCircles(sheet, view: view, in: panel.frame.insetBy(dx: 6, dy: 30), scale: scale) { panel.point($0, scale: scale) }
                        }
                    }
                    try context.withLayer(.visible) {
                        for span in sheet.outlines[view] ?? [] {
                            try Task.checkCancellation()
                            line(span.map { panel.point($0, scale: scale) }, color: ink, width: 0.9)
                        }
                    }
                    if centerMarks {
                        let labeled = dimensions.marks.filter { $0.view == view }.map(\.center)
                        let points = sheet.standaloneCenterMarks(in: view, excluding: labeled).map { panel.point(view.project($0.world - sheet.origin), scale: scale) }
                        standaloneMarks[view] = points
                        context.withLayer(.center) {
                            for point in points { drawCenterCross(at: point, halfLength: 3.25, color: secondary, width: 0.45) }
                        }
                    }
                    if view == sheet.cutView, let coordinate = sheet.sectionCoordinate {
                        cutAreas = context.withLayer(.section) { drawCut(sheet, coordinate: coordinate, in: panel, scale: scale) }
                    }
                    dimensionAreas[view] = context.withLayer(.dimensions) {
                        drawDimensions(sheet, view: view, panel: panel, scale: scale, tolerances: overallTolerances)
                    }
                }
            }

            var issues = sheet.sectionPositionIssue.map { [$0] } ?? []
            if !scaleFits {
                issues.append("Scale \(printScale.title) does not fit the \(paperSize.rawValue) sheet. Preview uses \(scaleLabel). Choose Automatic or a smaller scale.")
            }
            issues += sheet.sourceIssues + sheet.holes.compactMap { hole in hole.issue.map { "\(hole.title) — \($0)" } }
            issues += sheet.threads.compactMap { thread in thread.issue.map { "\(thread.title) — \($0)" } }
            issues += dimensions.issues + pockets.issues
            if sheet.sectionPositionIssue == nil, sheet.sectionMesh == nil {
                issues.append("The section plane misses the body. Change the section position.")
            }
            let titleBlockLimit = context.withLayer(.notes) {
                drawTitleBlock(titleBlock, x: noteX, top: top + panelHeight, bottom: bottom, width: notesWidth)
            }
            if titleBlockLimit == nil { issues.append("The title block does not fit on the \(paperSize.rawValue) sheet. Shorten its fields.") }
            let notesBottom = titleBlockLimit ?? bottom
            let shown = context.withLayer(.notes) {
                drawNotes(sheet, dimensions: dimensions.rows, pocketDimensions: pockets.rows,
                          tolerances: overallTolerances, x: noteX, top: top + panelHeight,
                          width: notesWidth, bottom: notesBottom)
            }
            if shown.holes < sheet.holes.count { issues.append("The verified hole callouts exceed the space on one sheet.") }
            if shown.dimensions < dimensions.rows.count { issues.append("The hole dimensions exceed the space on the \(paperSize.rawValue) sheet.") }
            if shown.pockets < pockets.rows.count { issues.append("The pocket dimensions exceed the space on the \(paperSize.rawValue) sheet.") }
            if shown.threads < sheet.threads.count { issues.append("The thread callouts exceed the space on the \(paperSize.rawValue) sheet.") }
            let completeNotes = titleBlockLimit != nil && shown.holes == sheet.holes.count
                && shown.dimensions == dimensions.rows.count && shown.pockets == pockets.rows.count && shown.threads == sheet.threads.count
            let insetSpace = shown.nextY - notesBottom
            let insetGap = 10.0, minimumIsometricHeight = 80.0
            var detailWindow: DetailWindow?
            if let detailView {
                let view = ShopDrawingSheet.View(dimensionView: detailView.view)
                let height = insetSpace - (isometricView ? minimumIsometricHeight + insetGap : 0)
                if completeNotes, let panel = panels[view] {
                    detailWindow = planDetail(detailView, view: view, sheet: sheet, panel: panel, scale: scale,
                                              width: notesWidth, height: height)
                }
                if detailWindow == nil {
                    let suggestion = switch (paperSize, isometricView) {
                    case (.a4, _): "Choose A3 or adjust the detail crop."
                    case (.letter, _): "Choose Tabloid or adjust the detail crop."
                    case (_, true): "Move the detail crop or turn off Isometric View."
                    case (_, false): "Move the detail crop or make room in the drawing notes."
                    }
                    issues.append("Detail B does not fit on the \(paperSize.rawValue) sheet. \(suggestion)")
                }
            }
            var detailBottom = notesBottom
            if isometricView, let outlines = sheet.isometricOutlines {
                let reserved = detailWindow.map { $0.insetSize.height + insetGap } ?? 0
                let insetHeight = min(170, insetSpace - reserved)
                if completeNotes, insetHeight >= minimumIsometricHeight - 1e-8 {
                    let frame = CGRect(x: noteX, y: notesBottom, width: notesWidth, height: insetHeight)
                    let drawn = try context.withLayer(.reference) { try drawIsometricView(outlines, in: frame) }
                    if !drawn { issues.append("The isometric view has no drawable outline.") }
                    detailBottom += insetHeight + insetGap
                } else {
                    let suggestion = switch paperSize {
                    case .a4: "Choose A3 or turn off Isometric View."
                    case .letter: "Choose Tabloid or turn off Isometric View."
                    case .a3, .tabloid: "Turn off Isometric View."
                    }
                    issues.append("There is not enough room for the isometric view on the \(paperSize.rawValue) sheet. \(suggestion)")
                }
            }
            dimensionAreas[sheet.cutView, default: []] += cutAreas
            if let detailView, let detailWindow {
                let frame = CGRect(origin: CGPoint(x: noteX, y: detailBottom), size: detailWindow.insetSize)
                let drawn = try context.withLayer(.detail) {
                    try drawDetailSheet(detailWindow, settings: detailView, in: frame, sheet: sheet,
                                        centerMarks: centerMarks, boltCircles: boltCircles, hiddenEdges: hiddenEdges)
                }
                if !drawn {
                    issues.append("Detail B has no visible outline. Move the crop toward a visible feature or choose a lower magnification.")
                }
                let badge = context.withLayer(.detail) {
                    drawDetailSource(detailWindow.sourceFrame, avoiding: dimensionAreas[detailWindow.view] ?? [])
                }
                dimensionAreas[detailWindow.view, default: []].append(badge)
            }
            issues += context.withLayer(.center) {
                drawCenterMarks(dimensions.marks, sheet: sheet, panels: panels, scale: scale,
                                protecting: standaloneMarks, avoiding: &dimensionAreas)
            }
            let leaderAreas = context.withLayer(.notes) {
                drawLeaders(sheet, holeCount: shown.holes, threadCount: shown.threads,
                            panels: panels, scale: scale, avoiding: dimensionAreas)
            }
            let enabledHoleGuides = holeDimensionGuides ? dimensions.guides.filter { $0.number <= shown.dimensions } : []
            let guides = enabledHoleGuides + pockets.guides.filter { $0.number <= shown.pockets }
            if !guides.isEmpty {
                for (view, areas) in leaderAreas { dimensionAreas[view, default: []] += areas }
                context.withLayer(.dimensions) {
                    drawDimensionGuides(guides, sheet: sheet, panels: panels, scale: scale, avoiding: dimensionAreas)
                }
            }

            line([CGPoint(x: margin, y: layout.footerRule), CGPoint(x: page.width - margin, y: layout.footerRule)], color: rule)
            let scaleCaption = scaleFits ? "Scale" : "Preview scale"
            text("Third-angle projection · \(scaleCaption) \(scaleLabel) at full size",
                 x: margin, y: layout.footerRule - 24, size: 12, color: secondary)
            text("Dimensions in \(sheet.unit.rawValue)", x: margin, y: layout.footerRule - 44, size: 11, color: secondary)
            if sheet.usesFacetedVisibility {
                text("Views use sampled linework", x: noteX, y: layout.footerRule - 44, size: 10, color: secondary)
            }
            text(issues.isEmpty ? "MacCad" : "PREVIEW · Export unavailable",
                 x: noteX, y: layout.footerRule - 27, size: 12, bold: true, color: issues.isEmpty ? secondary : accent)
            return issues
        }

        private func planDetail(_ settings: ShopDrawingSettings.DetailView, view: ShopDrawingSheet.View,
                                sheet: ShopDrawingSheet, panel: Panel, scale: Double, width: Double, height: Double) -> DetailWindow? {
            let magnification = Double(settings.magnification.rawValue)
            let detailScale = scale * magnification
            guard detailScale.isFinite, detailScale > 0 else { return nil }
            let extent = view.extents(of: sheet.size)
            let center = (SIMD2(settings.centerX, settings.centerY) - SIMD2(repeating: 0.5)) * extent
            let sourceCenter = panel.point(center, scale: scale)
            let sourceArea = panel.frame.insetBy(dx: 7, dy: 30)
            let sourceWidth = 2 * min(sourceCenter.x - sourceArea.minX, sourceArea.maxX - sourceCenter.x)
            let sourceHeight = 2 * min(sourceCenter.y - sourceArea.minY, sourceArea.maxY - sourceCenter.y)
            // Shorten the viewing window at the panel's edge. Its scale and authored center stay fixed.
            let detailWidth = min(width - 24, sourceWidth * magnification)
            let detailHeight = min(min(height, 170) - 40, sourceHeight * magnification)
            guard detailWidth >= 72, detailHeight >= 40 else { return nil }
            let halfSize = SIMD2(detailWidth, detailHeight) / (2 * detailScale)
            let sourceFrame = CGRect(x: sourceCenter.x - detailWidth / (2 * magnification),
                                     y: sourceCenter.y - detailHeight / (2 * magnification),
                                     width: detailWidth / magnification, height: detailHeight / magnification)
            let insetSize = CGSize(width: detailWidth + 24, height: detailHeight + 40)
            return DetailWindow(view: view, center: center, halfSize: halfSize, scale: detailScale,
                                sourceFrame: sourceFrame, insetSize: insetSize)
        }

        private func drawDetailSource(_ crop: CGRect, avoiding occupied: [CGRect]) -> CGRect {
            let corners = [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.maxX, y: crop.minY),
                           CGPoint(x: crop.maxX, y: crop.maxY), CGPoint(x: crop.minX, y: crop.maxY)]
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [4, 2])
            line(corners + [corners[0]], color: accent, width: 0.75)
            context.restoreGState()

            let boxes = [crop.maxY, crop.minY].flatMap { y in
                [crop.minX + 2, crop.maxX - 16].map { CGRect(x: $0, y: y - 7, width: 14, height: 14) }
            }
            let badge = boxes.first { box in !occupied.contains { $0.intersects(box.insetBy(dx: -2, dy: -2)) } } ?? boxes[0]
            drawBadgeBox(badge, stroke: accent, width: 0.7)
            text("B", x: badge.minX + 4, y: badge.minY + 3.5, size: 10, bold: true, color: accent)
            return badge
        }

        private func drawDetailSheet(_ crop: DetailWindow, settings: ShopDrawingSettings.DetailView, in frame: CGRect,
                                     sheet: ShopDrawingSheet, centerMarks: Bool, boltCircles: Bool, hiddenEdges: Bool) throws -> Bool {
            let outlines = try crop.clipping(sheet.outlines[crop.view] ?? [])
            let area = CGRect(x: frame.minX + 12, y: frame.minY + 10, width: frame.width - 24, height: frame.height - 40)
            func point(_ vector: SIMD2<Double>) -> CGPoint {
                let p = (vector - crop.center) * crop.scale
                return CGPoint(x: area.midX + p.x, y: area.midY + p.y)
            }
            strokeRect(frame, color: rule)
            text("Detail B · \(crop.view.title) · \(settings.magnification.rawValue)×", x: frame.minX + 12,
                 y: frame.maxY - 22, size: 13, bold: true, maxWidth: area.width)
            guard !outlines.isEmpty else {
                text("No visible outline", x: area.minX, y: area.midY - 4, size: 11, color: secondary, maxWidth: area.width)
                return false
            }
            context.saveGState(); defer { context.restoreGState() }
            context.clip(to: area.insetBy(dx: -0.45, dy: -0.45))
            if hiddenEdges, let spans = sheet.hiddenOutlines?[crop.view] {
                context.setLineDash(phase: 0, lengths: [3, 2])
                for span in try crop.clipping(spans) { line(span.map(point), color: secondary, width: 0.55) }
                context.setLineDash(phase: 0, lengths: [])
            }
            if boltCircles { drawBoltCircles(sheet, view: crop.view, in: area, scale: crop.scale, point: point) }
            for span in outlines { try Task.checkCancellation(); line(span.map(point), color: ink, width: 0.9) }
            if centerMarks {
                for opening in sheet.standaloneCenterMarks(in: crop.view) {
                    let center = crop.view.project(opening.world - sheet.origin)
                    if crop.contains(center) { drawCenterCross(at: point(center), halfLength: 3.25, color: secondary, width: 0.45) }
                }
            }
            return true
        }

        private func drawIsometricView(_ outlines: [[SIMD2<Double>]], in frame: CGRect) throws -> Bool {
            var minimum = SIMD2<Double>(repeating: .infinity), maximum = SIMD2<Double>(repeating: -.infinity)
            for outline in outlines {
                try Task.checkCancellation()
                for point in outline { minimum = simd_min(minimum, point); maximum = simd_max(maximum, point) }
            }
            let extent = maximum - minimum
            guard extent.x.isFinite, extent.y.isFinite, extent.x > 0, extent.y > 0 else { return false }
            let area = CGRect(x: frame.minX + 12, y: frame.minY + 10, width: frame.width - 24, height: frame.height - 40)
            let scale = min(area.width / extent.x, area.height / extent.y), center = minimum + extent / 2
            strokeRect(frame, color: rule)
            text(ShopDrawingSheet.View.isometric.title, x: frame.minX + 12, y: frame.maxY - 22, size: 13, bold: true)
            for outline in outlines {
                try Task.checkCancellation()
                line(outline.map { let p = ($0 - center) * scale; return CGPoint(x: area.midX + p.x, y: area.midY + p.y) }, color: ink, width: 0.9)
            }
            return true
        }

        private func drawCut(_ sheet: ShopDrawingSheet, coordinate: Double, in panel: Panel, scale: Double) -> [CGRect] {
            let axis = sheet.sectionAxis.index
            var offset = SIMD3<Double>.zero
            offset[axis] = coordinate - sheet.origin[axis]
            let center = panel.point(sheet.cutView.project(offset), scale: scale)
            let direction = sheet.cutView.project(-sheet.sectionView.towardViewer)
            let along = SIMD2(abs(direction.y), abs(direction.x))
            let reach = simd_dot(along, sheet.cutView.extents(of: sheet.size)) * scale / 2 + 17
            let a = translated(center, by: -along * reach), b = translated(center, by: along * reach)
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [12, 4, 2, 4])
            line([a, b], color: accent, width: 0.85)
            context.restoreGState()
            return [a, b].map { point in
                let tip = translated(point, by: direction * 10)
                line([translated(point, by: -direction * 11), tip], color: accent)
                arrow(at: tip, toward: direction, color: accent)
                let label = translated(point, by: -direction * 18)
                text("A", x: label.x - 4, y: label.y - 3, size: 10, bold: true, color: accent)
                let labelFrame = CGRect(x: label.x - 6, y: label.y - 5, width: 12, height: 13)
                let arrowFrame = CGRect(x: min(point.x, tip.x) - 5, y: min(point.y, tip.y) - 5,
                                        width: abs(tip.x - point.x) + 10, height: abs(tip.y - point.y) + 10)
                return labelFrame.union(arrowFrame)
            }
        }

        private func drawDimensions(_ sheet: ShopDrawingSheet, view: ShopDrawingSheet.View,
                                    panel: Panel, scale: Double, tolerances: ShopDrawingSettings.OverallTolerances) -> [CGRect] {
            let half = view.extents(of: sheet.size) / 2
            let lower = panel.point(-half, scale: scale), upper = panel.point(half, scale: scale)
            func label(_ axis: ShopDrawingSheet.SectionAxis) -> String {
                sheet.overallDimensionLabel(for: axis, tolerance: tolerances[axis])
            }
            switch view {
            case .top:
                return [
                    dimension(label(.x), from: lower, to: CGPoint(x: upper.x, y: lower.y),
                              outward: SIMD2(0, -1)),
                    dimension(label(.y), from: lower, to: CGPoint(x: lower.x, y: upper.y),
                              outward: SIMD2(-1, 0))
                ]
            case .right:
                return [dimension(label(.z), from: CGPoint(x: upper.x, y: lower.y), to: upper,
                                  outward: SIMD2(1, 0))]
            case .front, .section, .isometric:
                return []
            }
        }

        private func dimension(_ label: String, from a: CGPoint, to b: CGPoint, outward: SIMD2<Double>) -> CGRect {
            let delta = SIMD2(b.x - a.x, b.y - a.y)
            let span = simd_length(delta)
            let vertical = outward.x != 0
            let along = vertical ? SIMD2<Double>(0, 1) : SIMD2<Double>(1, 0)
            let start = translated(a, by: outward * 22), end = translated(b, by: outward * 22)
            for point in [a, b] {
                line([translated(point, by: outward * 3), translated(point, by: outward * 26)], color: secondary, width: 0.55)
            }
            let outside = span < 18
            let reach = outside ? 10.0 : 0.0
            let left = translated(start, by: -along * reach), right = translated(end, by: along * reach)
            line([left, right], color: secondary, width: 0.65)
            arrow(at: start, toward: outside ? along : -along, color: secondary)
            arrow(at: end, toward: outside ? -along : along, color: secondary)

            let labelLine = textLine(label, size: 10, bold: false, color: secondary)
            let labelWidth = labelLine.width
            let center = translated(start, by: along * (span / 2))
            let baseline = translated(center, by: outward * (vertical && outward.x < 0 ? 6 : 13))
            context.saveGState()
            context.translateBy(x: baseline.x, y: baseline.y)
            if vertical { context.rotate(by: .pi / 2) }
            drawText(labelLine, x: -labelWidth / 2, y: 0)
            context.restoreGState()

            let alongHalf = max(span / 2 + reach, labelWidth / 2) + 4
            let near = translated(translated(center, by: -outward * 19), by: -along * alongHalf)
            let far = translated(translated(center, by: outward * 16), by: along * alongHalf)
            return CGRect(x: min(near.x, far.x), y: min(near.y, far.y),
                          width: abs(near.x - far.x), height: abs(near.y - far.y))
        }

        private func arrow(at tip: CGPoint, toward direction: SIMD2<Double>, color: CGColor) {
            let tail = translated(tip, by: -direction * 5)
            let across = SIMD2(-direction.y, direction.x) * 2.4
            line([translated(tail, by: -across), tip, translated(tail, by: across)], color: color, width: 0.7)
        }

        private struct HatchRegion {
            let path = CGMutablePath()
            var lower = Double.infinity
            var upper = -Double.infinity

            mutating func add(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) {
                path.move(to: a)
                if (b.x - a.x) * (c.y - a.y) >= (b.y - a.y) * (c.x - a.x) {
                    path.addLines(between: [a, b, c])
                } else {
                    path.addLines(between: [a, c, b])
                }
                path.closeSubpath()
                lower = min(lower, a.x - a.y, b.x - b.y, c.x - c.y)
                upper = max(upper, a.x - a.y, b.x - b.y, c.x - c.y)
            }
        }

        private func drawSection(_ sheet: ShopDrawingSheet, in panel: Panel, scale: Double) throws {
            guard let mesh = sheet.sectionMesh else { return }
            func point(_ p: SIMD3<Double>) -> CGPoint {
                panel.point(sheet.sectionView.project(mesh.worldPoint(p) - sheet.origin), scale: scale)
            }
            let vertices = mesh.vertices.map { point($0.position) }
            var faceRegions: [UInt32: HatchRegion] = [:]
            for index in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
                try Task.checkCancellation()
                let a = vertices[Int(mesh.indices[index])]
                let b = vertices[Int(mesh.indices[index + 1])]
                let c = vertices[Int(mesh.indices[index + 2])]
                faceRegions[mesh.faceKeys[index / 3], default: HatchRegion()].add(a, b, c)
            }
            let regions = faceRegions.sorted { $0.key < $1.key }.map(\.value)
            let firstOffset = panel.frame.minX - panel.frame.maxY
            let lastOffset = panel.frame.maxX - panel.frame.minY
            let spacing = 7.0
            func hatchLine(at offset: Double) {
                line([CGPoint(x: offset + panel.frame.minY, y: panel.frame.minY),
                      CGPoint(x: offset + panel.frame.maxY, y: panel.frame.maxY)], color: hatch, width: 0.45)
            }

            try context.withLayer(.hatch) {
                context.saveGState()
                for region in regions { context.addPath(region.path) }
                context.clip()
                for offset in stride(from: firstOffset, through: lastOffset, by: spacing) { hatchLine(at: offset) }
                context.restoreGState()

                for region in regions {
                    try Task.checkCancellation()
                    let nextOffset = firstOffset + (floor((region.lower - firstOffset) / spacing) + 1) * spacing
                    // At a small print scale a whole section face can land between hatch lines.
                    guard region.lower < region.upper, nextOffset >= region.upper else { continue }
                    context.saveGState()
                    context.addPath(region.path)
                    context.clip()
                    hatchLine(at: (region.lower + region.upper) / 2)
                    context.restoreGState()
                }
            }

            var segments: [(CGPoint, CGPoint)] = []
            for edge in mesh.edges {
                try Task.checkCancellation()
                mesh.forEachDisplaySegment(of: edge) { a, b in segments.append((point(a), point(b))) }
            }
            let contours = try sectionContours(segments)
            context.withLayer(.section) {
                context.setLineJoin(.round)
                context.setStrokeColor(ink)
                context.setLineWidth(0.9)
                context.addPath(contours)
                context.strokePath()
            }
        }

        private func sectionContours(_ segments: [(CGPoint, CGPoint)]) throws -> CGPath {
            struct Endpoint: Hashable {
                let x, y: Int64
                init(_ point: CGPoint) {
                    // Merge tessellation endpoints within a fraction of a printed pixel.
                    x = Int64((point.x * 10_000_000).rounded())
                    y = Int64((point.y * 10_000_000).rounded())
                }
            }
            let endpoints = segments.map { (Endpoint($0.0), Endpoint($0.1)) }
            var neighbors: [Endpoint: [Int]] = [:]
            for (index, pair) in endpoints.enumerated() where pair.0 != pair.1 {
                neighbors[pair.0, default: []].append(index)
                neighbors[pair.1, default: []].append(index)
            }
            let path = CGMutablePath()
            var visited = Set<Int>()
            for (index, pair) in endpoints.enumerated() where pair.0 != pair.1 && !visited.contains(index) {
                try Task.checkCancellation()
                visited.insert(index)
                let forward = neighbors[pair.0]?.count != 2 || neighbors[pair.1]?.count == 2
                let first = forward ? pair.0 : pair.1
                var end = forward ? pair.1 : pair.0
                path.move(to: forward ? segments[index].0 : segments[index].1)
                path.addLine(to: forward ? segments[index].1 : segments[index].0)
                while end != first, let adjacent = neighbors[end], adjacent.count == 2,
                      let next = adjacent.first(where: { !visited.contains($0) }) {
                    if visited.count.isMultiple(of: 1024) { try Task.checkCancellation() }
                    visited.insert(next)
                    let following = endpoints[next]
                    let followsForward = following.0 == end
                    end = followsForward ? following.1 : following.0
                    path.addLine(to: followsForward ? segments[next].1 : segments[next].0)
                }
                if end == first { path.closeSubpath() }
            }
            return path
        }

        private func drawTitleBlock(_ titleBlock: ShopDrawingSettings.TitleBlock,
                                    x: Double, top: Double, bottom: Double, width: Double) -> Double? {
            let fields = [("Part Number", titleBlock.partNumber), ("Drawing Revision", titleBlock.drawingRevision),
                          ("Material", titleBlock.material)].filter { !$0.1.isEmpty }
            guard !fields.isEmpty else { return bottom }
            let cellPadding = 8.0, lineHeight = 14.0
            let labels = fields.map { textLine($0.0, size: 11, bold: true, color: secondary) }
            let labelWidth = (labels.map { $0.width }.max() ?? 0) + 2 * cellPadding
            let valueWidth = width - labelWidth - 2 * cellPadding
            let rows = fields.map { field in
                wrap(field.1, width: valueWidth, size: 11).map { textLine($0, size: 11, bold: false, color: ink) }
            }
            guard rows.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.width <= valueWidth + 0.01 } }) else {
                return nil
            }

            let heights = rows.map { Double($0.count) * lineHeight + 10 }
            let height = heights.reduce(0, +), upper = bottom + height
            // Reserve room for the overall dimensions, section position, and note headings.
            guard upper + 190 <= top else { return nil }
            let box = CGRect(x: x, y: bottom, width: width, height: height)
            context.setStrokeColor(rule)
            context.setLineWidth(0.7)
            context.stroke(box)
            let dividerX = x + labelWidth
            line([CGPoint(x: dividerX, y: bottom), CGPoint(x: dividerX, y: upper)], color: rule, width: 0.45)
            var y = upper
            for index in rows.indices {
                let baseline = y - 16
                drawText(labels[index], x: x + cellPadding, y: baseline)
                for (offset, value) in rows[index].enumerated() {
                    drawText(value, x: dividerX + cellPadding, y: baseline - Double(offset) * lineHeight)
                }
                y -= heights[index]
                if index < rows.count - 1 {
                    line([CGPoint(x: x, y: y), CGPoint(x: x + width, y: y)], color: rule, width: 0.45)
                }
            }
            return upper + 10
        }

        private struct CalloutRow {
            let label: String
            let title: [String]
            let details: [String]
            var titleHeight: Double { Double(max(0, title.count - 1)) * 15 }
            var height: Double { 32 + titleHeight + Double(details.count) * 15 }
        }

        private func calloutRow(_ label: String, title: String, details: [String], width: Double) -> CalloutRow {
            CalloutRow(label: label, title: wrap(title, width: width - 24, size: 12, bold: true),
                       details: details.flatMap { wrap($0, width: width - 24, size: 11) })
        }

        private func drawCalloutRow(_ row: CalloutRow, x: Double, y: Double, width: Double) {
            text(row.label, x: x, y: y, size: 11, bold: true, color: accent)
            for (line, name) in row.title.enumerated() {
                text(name, x: x + 22, y: y - Double(line) * 15, size: 12, bold: true)
            }
            for (line, detail) in row.details.enumerated() {
                text(detail, x: x + 22, y: y - 18 - row.titleHeight - Double(line) * 15, size: 11)
            }
            let divider = y - row.height + 19
            line([CGPoint(x: x, y: divider), CGPoint(x: x + width, y: divider)], color: rule, width: 0.45)
        }

        private func drawNotes(_ sheet: ShopDrawingSheet, dimensions: [DimensionNote], pocketDimensions: [DimensionNote],
                               tolerances: ShopDrawingSettings.OverallTolerances,
                               x: Double, top: Double, width: Double, bottom: Double)
            -> (holes: Int, dimensions: Int, pockets: Int, threads: Int, nextY: Double) {
            text("Overall dimensions", x: x, y: top - 25, size: 15, bold: true)
            var dimensionDepth = 0.0
            for axis in ShopDrawingSheet.SectionAxis.allCases {
                let left = x + Double(axis.index) * width / 3
                text(axis.rawValue.uppercased(), x: left, y: top - 47, size: 11, bold: true, color: secondary)
                let lines = wrap(sheet.overallDimensionLabel(for: axis, tolerance: tolerances[axis]), width: width / 3 - 6, size: 13)
                for (line, value) in lines.enumerated() {
                    text(value, x: left, y: top - 66 - Double(line) * 15, size: 13)
                }
                dimensionDepth = max(dimensionDepth, Double(lines.count - 1) * 15)
            }
            let notesTop = top - dimensionDepth
            let sectionNote = sheet.sectionCoordinate.map {
                "Section plane · \(sheet.sectionAxis.rawValue.uppercased()) \(sheet.length($0))"
            } ?? "Section plane unavailable"
            text(sectionNote, x: x, y: notesTop - 93, size: 12, color: secondary)
            line([CGPoint(x: x, y: notesTop - 108), CGPoint(x: x + width, y: notesTop - 108)], color: rule)
            if !sheet.holes.isEmpty || sheet.threads.isEmpty {
                text("Hole callouts", x: x, y: notesTop - 134, size: 15, bold: true)
            }
            if sheet.holes.isEmpty && sheet.threads.isEmpty {
                text("No authored Hole features", x: x, y: notesTop - 156, size: 12, color: secondary)
            }

            struct PreparedNote {
                let lines: [String]
                let value: DrawingText?
                let valueWidth: Double
                var height: Double { 21 + Double(lines.count - 1) * 14 }
            }
            func prepare(_ row: DimensionNote) -> PreparedNote {
                let value = row.value.map { textLine($0, size: 11, bold: true, color: ink) }
                let valueWidth = value.map { $0.width } ?? 0
                let lines = wrap(row.text, width: width - 32 - valueWidth, size: 11)
                return PreparedNote(lines: lines, value: value, valueWidth: valueWidth)
            }
            func reserve(_ rows: [PreparedNote]) -> Double {
                rows.isEmpty ? 0 : 30 + rows.reduce(0.0) { $0 + $1.height }
            }
            let rows = dimensions.map(prepare)
            let pocketRows = pocketDimensions.map(prepare)
            let pocketSpace = reserve(pocketRows)
            let dimensionSpace = reserve(rows) + pocketSpace
            let threadRows = sheet.threads.enumerated().map { index, thread in
                let details = thread.issue == nil ? thread.lines : ["Unavailable · review this Thread in MacCad"]
                return calloutRow("T\(index + 1)", title: thread.title, details: details, width: width)
            }
            let threadSpace = threadRows.isEmpty ? 0 : 32 + threadRows.reduce(0.0) { $0 + $1.height }
            var y = if !sheet.holes.isEmpty { notesTop - 160 }
                else if threadRows.isEmpty { notesTop - 174 }
                else { notesTop - 124 }
            var shown = 0
            for (index, hole) in sheet.holes.enumerated() {
                let details = hole.issue == nil ? hole.lines : ["Unavailable · review this Hole in MacCad"]
                let row = calloutRow(String(index + 1), title: hole.title, details: details, width: width)
                guard y - row.height + 11 > bottom + dimensionSpace + threadSpace else { break }
                drawCalloutRow(row, x: x, y: y, width: width)
                y -= row.height
                shown += 1
            }
            func drawDimensionRows(_ rows: [PreparedNote], title: String, label: String, reserved: Double) -> Int {
                guard !rows.isEmpty, y - 10 >= bottom + reserved else { return 0 }
                text(title, x: x, y: y - 10, size: 15, bold: true)
                y -= 32
                var count = 0
                for (index, row) in rows.enumerated() {
                    let ruleY = y - row.height + 15
                    guard ruleY >= bottom + reserved else { break }
                    text("\(label)\(index + 1)", x: x, y: y, size: 10, bold: true, color: accent)
                    for (line, description) in row.lines.enumerated() {
                        text(description, x: x + 22, y: y - Double(line) * 14, size: 11)
                    }
                    if let value = row.value {
                        drawText(value, x: x + width - row.valueWidth, y: y)
                    }
                    line([CGPoint(x: x, y: ruleY), CGPoint(x: x + width, y: ruleY)], color: rule, width: 0.45)
                    y -= row.height
                    count += 1
                }
                return count
            }
            let shownDimensions = drawDimensionRows(rows, title: "Hole dimensions", label: "D", reserved: pocketSpace + threadSpace)
            let shownPockets = drawDimensionRows(pocketRows, title: "Pocket dimensions", label: "PD", reserved: threadSpace)
            var shownThreads = 0
            if !threadRows.isEmpty, y - 10 >= bottom {
                text("Thread callouts", x: x, y: y - 10, size: 15, bold: true)
                y -= 32
                for row in threadRows {
                    guard y - row.height + 11 > bottom else { break }
                    drawCalloutRow(row, x: x, y: y, width: width)
                    y -= row.height
                    shownThreads += 1
                }
            }
            return (shown, shownDimensions, shownPockets, shownThreads, y)
        }

        private func drawCenterMarks(_ marks: [HoleDimensions.Mark], sheet: ShopDrawingSheet,
                                     panels: [ShopDrawingSheet.View: Panel], scale: Double,
                                     protecting standaloneMarks: [ShopDrawingSheet.View: [CGPoint]],
                                     avoiding reserved: inout [ShopDrawingSheet.View: [CGRect]]) -> [String] {
            var issues: [String] = []
            let offsets: [SIMD2<Double>] = [
                SIMD2(21, 16), SIMD2(-21, 16), SIMD2(21, -16), SIMD2(-21, -16),
                SIMD2(30, 0), SIMD2(-30, 0), SIMD2(0, 24), SIMD2(0, -24),
                SIMD2(36, 24), SIMD2(-36, 24), SIMD2(36, -24), SIMD2(-36, -24)
            ]
            for view in ShopDrawingSheet.View.orthographic {
                guard let panel = panels[view] else { continue }
                let projected = marks.filter { $0.view == view }.map {
                    (mark: $0, point: panel.point(view.project($0.center.world - sheet.origin), scale: scale))
                }
                var keepClear = reserved[view] ?? []
                let targets = (projected.map(\.point) + standaloneMarks[view, default: []]).map {
                    CGRect(x: $0.x - 5, y: $0.y - 5, width: 10, height: 10)
                }
                for item in projected {
                    let point = item.point
                    let tag = textLine(item.mark.label, size: 9, bold: true, color: accent)
                    let width = tag.width + 7
                    let options = offsets.map { offset -> CGRect in
                        let label = translated(point, by: offset)
                        return CGRect(x: label.x - width / 2, y: label.y - 6, width: width, height: 12)
                    }
                    guard let box = options.first(where: { candidate in
                        panel.frame.insetBy(dx: 8, dy: 29).contains(candidate)
                            && !(keepClear + targets).contains { $0.intersects(candidate.insetBy(dx: -2, dy: -2)) }
                    }) else {
                        issues.append("\(item.mark.label) cannot be labeled on this sheet. Remove a dimension or choose another view.")
                        continue
                    }
                    drawCenterCross(at: point, halfLength: 4, color: accent, width: 0.7)
                    let label = CGPoint(x: box.midX, y: box.midY)
                    let offset = simd_normalize(SIMD2(label.x - point.x, label.y - point.y))
                    line([translated(point, by: offset * 5), label], color: accent, width: 0.55)
                    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
                    context.setStrokeColor(accent); context.setLineWidth(0.6); context.stroke(box)
                    drawText(tag, x: box.minX + 3.5, y: box.minY + 3)
                    keepClear.append(box)
                }
                reserved[view] = keepClear
            }
            return issues
        }

        private func drawCenterCross(at point: CGPoint, halfLength: Double, color: CGColor, width: Double) {
            line([translated(point, by: SIMD2(-halfLength, 0)), translated(point, by: SIMD2(halfLength, 0))], color: color, width: width)
            line([translated(point, by: SIMD2(0, -halfLength)), translated(point, by: SIMD2(0, halfLength))], color: color, width: width)
        }

        private func drawDimensionGuides(_ guides: [DimensionGuide], sheet: ShopDrawingSheet,
                                             panels: [ShopDrawingSheet.View: Panel], scale: Double,
                                             avoiding reserved: [ShopDrawingSheet.View: [CGRect]]) {
            for view in ShopDrawingSheet.View.orthographic {
                let entries = guides.filter { $0.view == view }
                guard !entries.isEmpty, let panel = panels[view] else { continue }
                let centers = sheet.standaloneCenterMarks(in: view).map { center in
                    let point = panel.point(view.project(center.world - sheet.origin), scale: scale)
                    return CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9)
                }
                var occupied = reserved[view, default: []] + centers
                for guide in entries {
                    if let badge = drawDimensionGuide(guide, in: panel, scale: scale, avoiding: occupied) {
                        occupied.append(badge)
                    }
                }
            }
        }

        private func drawDimensionGuide(_ guide: DimensionGuide, in panel: Panel, scale: Double,
                                            avoiding occupied: [CGRect]) -> CGRect? {
            let start = panel.point(guide.geometry.from, scale: scale)
            let end = panel.point(guide.geometry.to, scale: scale)
            let witness = guide.geometry.witness.map { panel.point($0, scale: scale) }
            let span = SIMD2(end.x - start.x, end.y - start.y)
            let reference = simd_length(span) > 0.5 ? end : (witness ?? end)
            let reach = SIMD2(reference.x - start.x, reference.y - start.y)
            let along = simd_length(reach) > 0.5 ? simd_normalize(reach) : SIMD2<Double>(1, 0)
            let normal = SIMD2(-along.y, along.x)
            let drawingArea = panel.frame.insetBy(dx: 6, dy: 29)
            let anchors = [0.5, 0.35, 0.65, 0.2, 0.8].map { translated(start, by: reach * $0) }
            func placeTag(_ label: String) -> (DrawingText, CGPoint, CGRect)? {
                let tag = textLine(label, size: 8.5, bold: true, color: accent)
                let width = tag.width + 7
                for anchor in anchors {
                    for offset in [9.0, -9, 15, -15] {
                        let position = translated(anchor, by: normal * offset)
                        let box = CGRect(x: position.x - width / 2, y: position.y - 5.5, width: width, height: 11)
                        if drawingArea.contains(box) && !occupied.contains(where: { $0.intersects(box.insetBy(dx: -2, dy: -2)) }) {
                            return (tag, anchor, box)
                        }
                    }
                }
                return nil
            }
            let label = guide.label
            guard let (tag, anchor, box) = guide.measurement.flatMap({ placeTag("\(label) \($0)") }) ?? placeTag(label) else {
                return nil
            }

            context.saveGState()
            context.clip(to: drawingArea)
            // Clip each exclusion independently so overlapping label frames also stay clear.
            for area in occupied where area.intersects(drawingArea) {
                context.addRect(drawingArea)
                context.addRect(area.insetBy(dx: -1, dy: -1))
                context.clip(using: .evenOdd)
            }
            context.setLineDash(phase: 0, lengths: [4, 2])
            line([start, end], color: hatch, width: 0.85)
            if let witness {
                context.setLineDash(phase: 0, lengths: [1.5, 2])
                line([end, witness], color: hatch, width: 0.65)
            }
            context.setLineDash(phase: 0, lengths: [])
            line([anchor, CGPoint(x: box.midX, y: box.midY)], color: hatch, width: 0.65)
            if guide.geometry.marksBound {
                context.setStrokeColor(hatch)
                context.setLineWidth(0.8)
                context.strokeEllipse(in: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5))
            }
            context.restoreGState()
            drawBadgeBox(box, stroke: hatch)
            drawText(tag, x: box.minX + 3.5, y: box.minY + 2.8)
            return box
        }

        private func drawHiddenEdges(_ spans: [[SIMD2<Double>]], in panel: Panel, scale: Double) throws {
            guard !spans.isEmpty else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: panel.frame.insetBy(dx: 1, dy: 1))
            context.setLineDash(phase: 0, lengths: [3, 2])
            for span in spans {
                try Task.checkCancellation()
                line(span.map { panel.point($0, scale: scale) }, color: secondary, width: 0.55)
            }
        }

        private func drawBoltCircles(_ sheet: ShopDrawingSheet, view: ShopDrawingSheet.View, in area: CGRect, scale: Double,
                                     point: (SIMD2<Double>) -> CGPoint) {
            let circles = sheet.boltCircles(in: view)
            guard !circles.isEmpty else { return }
            context.saveGState()
            defer { context.restoreGState() }
            context.clip(to: area)
            context.setStrokeColor(hatch)
            context.setLineWidth(0.5)
            context.setLineDash(phase: 0, lengths: [6, 2, 1.5, 2])
            for circle in circles {
                let center = point(view.project(circle.center - sheet.origin))
                let radius = circle.radius * scale
                context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                                 width: 2 * radius, height: 2 * radius))
            }
        }

        private struct Leader {
            let anchor: CGPoint
            let mark: CGPoint
            let badge: CGRect
        }

        private func drawLeaders(_ sheet: ShopDrawingSheet, holeCount: Int, threadCount: Int,
                                 panels: [ShopDrawingSheet.View: Panel], scale: Double,
                                 avoiding dimensions: [ShopDrawingSheet.View: [CGRect]]) -> [ShopDrawingSheet.View: [CGRect]] {
            var placed: [ShopDrawingSheet.View: [Leader]] = [:]
            func place(_ label: String, outward: SIMD3<Double>, anchors: (ShopDrawingSheet.View) -> [SIMD3<Double>]) {
                // Stable sorting keeps the orthographic order when two views have the same angle.
                let views = ShopDrawingSheet.View.orthographic.sorted {
                    simd_dot($0.towardViewer, outward) > simd_dot($1.towardViewer, outward)
                }
                for view in views {
                    let samples = anchors(view)
                    guard !samples.isEmpty, let panel = panels[view] else { continue }
                    if let leader = drawLeader(label, anchors: samples, sheet: sheet, view: view, panel: panel, scale: scale,
                                               avoiding: dimensions[view, default: []], placed: placed[view, default: []]) {
                        placed[view, default: []].append(leader)
                        return
                    }
                }
            }
            for (index, hole) in sheet.holes.prefix(holeCount).enumerated() where hole.issue == nil {
                place(String(index + 1), outward: hole.outward) { view in
                    hole.centers.compactMap { sheet.visibleEntries[view]?[$0.id] }
                }
            }
            for (index, thread) in sheet.threads.prefix(threadCount).enumerated() {
                guard let entry = thread.entry else { continue }
                place("T\(index + 1)", outward: entry.outward) { view in
                    if let point = sheet.visibleThreadEntries[view]?[index] { return [point] }
                    return []
                }
            }
            return placed.mapValues { $0.map(\.badge) }
        }

        private func drawLeader(_ label: String, anchors: [SIMD3<Double>], sheet: ShopDrawingSheet,
                                view: ShopDrawingSheet.View, panel: Panel, scale: Double,
                                avoiding reserved: [CGRect], placed: [Leader]) -> Leader? {
            let points = anchors.map { panel.point(view.project($0 - sheet.origin), scale: scale) }
            let half = view.extents(of: sheet.size) * scale / 2
            let radius = max(half.x, half.y)
            let tag = textLine(label, size: 9, bold: true, color: accent)
            let labelWidth = tag.width
            let width = max(label.count == 1 ? 16 : 21, labelWidth + 10)
            let offsets: [SIMD2<Double>] = [SIMD2(0.9, 0.42), SIMD2(-0.9, 0.42), SIMD2(0.9, -0.42), SIMD2(-0.9, -0.42),
                                            SIMD2(0, 0.92), SIMD2(0, -0.92)]
            let preferred = offsets.map { translated(panel.drawingCenter, by: $0 * (radius + 25)) }
            let bounds = panel.frame.insetBy(dx: 6, dy: 32)
            let center = panel.drawingCenter
            let profile = CGRect(x: center.x - half.x, y: center.y - half.y, width: 2 * half.x, height: 2 * half.y)
            let marks = leaderRailMarks(around: profile, in: bounds.insetBy(dx: width / 2, dy: 8), spacing: width + 8)
            let obstacles = reserved + placed.map(\.badge)
            var best: (leader: Leader, crossings: Int, distance: Double)?
            for mark in preferred + marks {
                let box = CGRect(x: mark.x - width / 2, y: mark.y - 8, width: width, height: 16)
                guard bounds.contains(box),
                      !obstacles.contains(where: { $0.intersects(box.insetBy(dx: -4, dy: -4)) }),
                      !placed.contains(where: { segment(from: $0.anchor, to: $0.mark, touches: box) }) else { continue }
                for anchor in points {
                    let length = distance(anchor, mark)
                    if let best, best.crossings == 0, length >= best.distance { continue }
                    guard !obstacles.contains(where: { segment(from: anchor, to: mark, touches: $0) }) else { continue }
                    let leader = Leader(anchor: anchor, mark: mark, badge: box)
                    let crossings = placed.count { routesIntersect(leader, $0) }
                    if let best, (crossings, length) >= (best.crossings, best.distance) { continue }
                    best = (leader, crossings, length)
                }
            }
            guard let leader = best?.leader else { return nil }
            let anchor = leader.anchor, mark = leader.mark, box = leader.badge
            line([anchor, mark], color: accent, width: 0.65)
            context.setFillColor(accent)
            context.fillEllipse(in: CGRect(x: anchor.x - 1.5, y: anchor.y - 1.5, width: 3, height: 3))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fillEllipse(in: box)
            context.setStrokeColor(accent); context.setLineWidth(0.7); context.strokeEllipse(in: box)
            drawText(tag, x: mark.x - labelWidth / 2, y: box.minY + 4)
            return leader
        }

        private func leaderRailMarks(around profile: CGRect, in bounds: CGRect, spacing: Double) -> [CGPoint] {
            guard !bounds.isEmpty else { return [] }
            let rails = profile.insetBy(dx: -16, dy: -15)
            let sides = [rails.maxX, rails.minX].filter { (bounds.minX...bounds.maxX).contains($0) }
            let ends = [rails.maxY, rails.minY].filter { (bounds.minY...bounds.maxY).contains($0) }
            let sideMarks = sides.flatMap { x in
                stride(from: bounds.minY, through: bounds.maxY, by: 24).map { CGPoint(x: x, y: $0) }
            }
            let endMarks = ends.flatMap { y in
                stride(from: bounds.minX, through: bounds.maxX, by: spacing).map { CGPoint(x: $0, y: y) }
            }
            return sideMarks + endMarks
        }

        private func segment(from start: CGPoint, to end: CGPoint, touches box: CGRect) -> Bool {
            let padded = box.insetBy(dx: -1, dy: -1)
            func parameters(_ from: Double, _ to: Double, lower: Double, upper: Double) -> ClosedRange<Double>? {
                if from == to { return (lower...upper).contains(from) ? 0...1 : nil }
                let a = (lower - from) / (to - from), b = (upper - from) / (to - from)
                return min(a, b)...max(a, b)
            }
            guard let x = parameters(start.x, end.x, lower: padded.minX, upper: padded.maxX),
                  let y = parameters(start.y, end.y, lower: padded.minY, upper: padded.maxY) else { return false }
            return max(x.lowerBound, y.lowerBound, 0) <= min(x.upperBound, y.upperBound, 1)
        }

        private func routesIntersect(_ first: Leader, _ second: Leader) -> Bool {
            let a = SIMD2(first.mark.x - first.anchor.x, first.mark.y - first.anchor.y)
            let b = SIMD2(second.mark.x - second.anchor.x, second.mark.y - second.anchor.y)
            let start = SIMD2(second.anchor.x - first.anchor.x, second.anchor.y - first.anchor.y)
            func cross(_ lhs: SIMD2<Double>, _ rhs: SIMD2<Double>) -> Double { lhs.x * rhs.y - lhs.y * rhs.x }
            let determinant = cross(a, b)
            if abs(determinant) > 1e-8 {
                let t = cross(start, b) / determinant, u = cross(start, a) / determinant
                return (0.0001...1).contains(t) && (0.0001...1).contains(u)
            }
            let length = simd_length(a)
            guard length > 0, abs(cross(start, a)) / length < 0.01 else { return false }
            let direction = a / length
            let lower = simd_dot(start, direction), upper = simd_dot(start + b, direction)
            return min(length, max(lower, upper)) - max(0, min(lower, upper)) > 0.01
        }

        private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

        private func translated(_ point: CGPoint, by offset: SIMD2<Double>) -> CGPoint {
            CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        }

        private func formatScale(_ value: Double) -> String {
            Dimensions.formatMeasurement(value, fractionDigits: 2, grouped: false)
        }

        private func wrap(_ value: String, width: Double, size: Double, bold: Bool = false) -> [String] {
            DrawingPDFPainter.wrap(value, width: width, size: size, bold: bold)
        }

        private func line(_ points: [CGPoint], color: CGColor, width: Double = 0.7) {
            guard points.count >= 2 else { return }
            context.setLineJoin(.round)
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addLines(between: points)
            context.strokePath()
        }

        private func text(_ value: String, x: Double, y: Double, size: Double, bold: Bool = false,
                          color: CGColor? = nil, maxWidth: Double? = nil) {
            let original = textLine(value, size: size, bold: bold, color: color ?? ink)
            guard let maxWidth, original.width > maxWidth else {
                drawText(original, x: x, y: y)
                return
            }
            var best = textLine("…", size: size, bold: bold, color: color ?? ink)
            guard best.width <= maxWidth else { return }
            let characters = Array(value)
            var lower = 1, upper = characters.count - 1
            while lower <= upper {
                let count = (lower + upper) / 2
                let clipped = String(characters.prefix((count + 1) / 2)) + "…" + String(characters.suffix(count / 2))
                let candidate = textLine(clipped, size: size, bold: bold, color: color ?? ink)
                if candidate.width <= maxWidth { best = candidate; lower = count + 1 }
                else { upper = count - 1 }
            }
            drawText(best, x: x, y: y)
        }

        private func textLine(_ value: String, size: Double, bold: Bool, color: CGColor) -> DrawingText {
            DrawingPDFPainter.textRun(value, size: size, bold: bold, color: color)
        }

        private func drawText(_ text: DrawingText, x: Double, y: Double) {
            context.drawText(text.line, value: text.value, at: CGPoint(x: x, y: y),
                             fontName: text.fontName, size: text.fontSize, color: text.color)
        }
    }
}
