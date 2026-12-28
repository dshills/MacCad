import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension SceneDocument {
    var canShowShopDrawing: Bool {
        !editing && (!part.active.isEmpty || !part.package.manifest.shopDrawings.isEmpty)
    }

    var drawingViewportSection: ViewportSection? {
        guard !isShowingExplodedView, !showsSketchCanvas, !isShowingSketchSolidPreview,
              sketchProjectionVisit == nil else { return nil }
        return viewportSection
    }

    func currentDrawingSection(for bounds: SolidProperties) throws -> ShopDrawingLayoutDraft.Section {
        guard let drawingViewportSection else {
            throw ShopDrawingError.message("Turn on Section in the assembled Solid viewport first.")
        }
        return try .init(viewportSection: drawingViewportSection, bounds: bounds, unit: unit)
    }
}

struct ShopDrawingExportTicket: Sendable {
    enum Interruption: Error, Equatable { case canceled, drawingChanged, closed }

    private let interruption = OSAllocatedUnfairLock<Interruption?>(initialState: nil)

    var reason: Interruption? { interruption.withLock { $0 } }

    func stop(_ reason: Interruption) {
        interruption.withLock { if $0 == nil { $0 = reason } }
    }

    func validate() throws {
        if let reason { throw reason }
    }
}

/// One cancellation and file-replacement policy for shop and exploded sheets.
@MainActor struct DrawingExport<Request> {
    let request: Request, window: ObjectIdentifier?
    private let ticket = ShopDrawingExportTicket()
    private let task: Task<Void, Never>
    private(set) var isStopping = false

    init(_ request: Request, _ window: NSWindow?, _ url: URL, _ format: String, _ changed: String,
         encode: @escaping @Sendable (@Sendable () throws -> Void) throws -> Data,
         completion: @escaping @MainActor (String?) -> Void) {
        self.request = request
        self.window = window.map(ObjectIdentifier.init)
        let ticket = self.ticket
        let validate: @Sendable () throws -> Void = {
            try Task.checkCancellation()
            try ticket.validate()
        }
        task = Task {
            do {
                try await STEPDestination.write(to: url, beforeReplacement: validate) { file in
                    try validate()
                    let data = try encode(validate)
                    try validate()
                    try data.write(to: file)
                }
                completion(nil)
            } catch {
                guard error is CancellationError || error is ShopDrawingExportTicket.Interruption else {
                    return completion(error.localizedDescription)
                }
                switch ticket.reason {
                case .drawingChanged: completion(changed + " Export the refreshed drawing.")
                case .canceled: completion("\(format) export canceled.")
                case .closed, nil: completion("")
                }
            }
        }
    }

    mutating func stop(_ reason: ShopDrawingExportTicket.Interruption) {
        guard !isStopping else { return }
        ticket.stop(reason)
        task.cancel()
        isStopping = true
    }
}

struct ShopDrawingLayoutDraft: Equatable, Sendable {
    enum PositionMode: String, CaseIterable {
        case percentage = "Percentage"
        case coordinate = "World Coordinate"
    }

    struct Section: Equatable, Sendable {
        var position: ShopDrawingSettings.SectionPosition
        var axis: ShopDrawingSettings.SectionAxis
        var reversed: Bool

        init(layout: ShopDrawingSettings?) {
            position = layout?.sectionPosition ?? .fraction(0.5)
            axis = layout?.sectionAxis ?? .z
            reversed = layout?.sectionReversed ?? false
        }

        init(viewportSection: ViewportSection, bounds: SolidProperties, unit: LengthUnit) throws {
            let normal = viewportSection.normal
            let axes = ShopDrawingSettings.SectionAxis.allCases
            guard let axis = axes.first(where: { candidate in
                axes.allSatisfy { abs(abs(normal[$0.index]) - ($0 == candidate ? 1 : 0)) <= 1e-12 }
            }) else {
                throw ShopDrawingError.message("Shop drawings support sections parallel to XY, XZ, or YZ. Choose one of those planes in the viewport.")
            }
            let position = ShopDrawingSettings.SectionPosition.coordinate(viewportSection.origin[axis.index])
            _ = try ShopDrawingSheet.resolveSectionCoordinate(position, axis: axis, bounds: bounds, unit: unit)
            let viewer = ShopDrawingSheet.View.section(axis: axis, reversed: false).towardViewer
            self.position = position
            self.axis = axis
            reversed = viewer[axis.index] * viewportSection.cutSide[axis.index] < 0
        }

        var mode: PositionMode {
            switch position {
            case .fraction: .percentage
            case .coordinate, .coordinateFormula: .coordinate
            }
        }

        func authoringUnit(displayUnit: LengthUnit) -> LengthUnit {
            if case .coordinateFormula(let formula) = position { return formula.lengthUnit }
            return displayUnit
        }
    }

    struct SavedSelection: Equatable {
        let documentID: CADID
        let bodyID: CADID?
        let layout: ShopDrawingSettings?
    }

    struct Detail: Equatable, Sendable {
        var isEnabled: Bool
        var view: ShopDrawingDimension.View
        var centerX: Double
        var centerY: Double
        var magnification: ShopDrawingSettings.DetailView.Magnification

        init(_ saved: ShopDrawingSettings.DetailView?) {
            isEnabled = saved != nil
            view = saved?.view ?? .top
            centerX = saved?.centerX ?? 0.5
            centerY = saved?.centerY ?? 0.5
            magnification = saved?.magnification ?? .two
        }

        var setting: ShopDrawingSettings.DetailView? { try? validatedSetting() }

        func validatedSetting() throws -> ShopDrawingSettings.DetailView? {
            isEnabled ? try .init(view: view, centerX: centerX, centerY: centerY, magnification: magnification) : nil
        }
    }

    var section: Section
    private var pausedWorldPosition: ShopDrawingSettings.SectionPosition?
    var centerMarks, boltCircles, holeDimensionGuides, hiddenEdges, isometricView, shaftDimensions: Bool
    var turningAxis: ShopDrawingSettings.SectionAxis?
    var holeTable: ShopDrawingSettings.HoleTable?
    var turningTolerances: [String: ShopDrawingSettings.DimensionTolerance]
    var rimCallouts: [String: ShopDrawingSettings.RimCallout]
    var detail: Detail
    var paperSize: ShopDrawingSettings.PaperSize
    var printScale: ShopDrawingSettings.PrintScale
    var dimensions: [ShopDrawingDimension]
    var pocketDimensions: [ShopDrawingPocketDimension]
    var titleBlock: ShopDrawingSettings.TitleBlock
    var overallTolerances: ShopDrawingSettings.OverallTolerances

    init(layout: ShopDrawingSettings?) {
        section = Section(layout: layout)
        centerMarks = layout?.centerMarks ?? false; boltCircles = layout?.boltCircles ?? false
        holeDimensionGuides = layout?.holeDimensionGuides ?? false; hiddenEdges = layout?.hiddenEdges ?? false
        isometricView = layout?.isometricView ?? false; turningAxis = layout?.turningAxis; holeTable = layout?.holeTable
        turningTolerances = layout?.turningTolerances ?? [:]; shaftDimensions = layout?.shaftDimensions ?? false
        rimCallouts = layout?.rimCallouts ?? [:]; detail = Detail(layout?.detailView)
        paperSize = layout?.paperSize ?? .a3; printScale = layout?.printScale ?? .automatic
        dimensions = layout?.dimensions ?? []; pocketDimensions = layout?.pocketDimensions ?? []
        titleBlock = layout?.titleBlock ?? .init(); overallTolerances = layout?.overallTolerances ?? .init()
    }

    func settings(for bodyID: CADID) throws -> ShopDrawingSettings {
        try ShopDrawingSettings(bodyID: bodyID, sectionPosition: section.position,
                                sectionAxis: section.axis, sectionReversed: section.reversed,
                                centerMarks: centerMarks, boltCircles: boltCircles,
                                holeDimensionGuides: holeDimensionGuides, hiddenEdges: hiddenEdges,
                                isometricView: isometricView, turningAxis: turningAxis, holeTable: holeTable,
                                turningTolerances: turningTolerances, shaftDimensions: shaftDimensions,
                                rimCallouts: rimCallouts, paperSize: paperSize, printScale: printScale,
                                dimensions: dimensions, titleBlock: titleBlock, overallTolerances: overallTolerances,
                                detailView: detail.validatedSetting(), pocketDimensions: pocketDimensions)
    }

    /// Returns the clamped percentage when the section moved to fit the slider range.
    @discardableResult
    mutating func selectSectionPositionMode(_ mode: PositionMode, bounds: SolidProperties, unit: LengthUnit,
                                            parameters: () throws -> [String: ParameterValue]) -> Double? {
        selectSectionPositionMode(mode, bounds: bounds, unit: unit) { position in
            try position.coordinateValue(using: parameters())
        }
    }

    @discardableResult
    mutating func selectSectionPositionMode(_ mode: PositionMode, bounds: SolidProperties, unit: LengthUnit,
                                            coordinate: (ShopDrawingSettings.SectionPosition) throws -> Double?) -> Double? {
        guard section.mode != mode else { return nil }
        switch section.position {
        case .fraction:
            if let pausedWorldPosition {
                section.position = pausedWorldPosition
                self.pausedWorldPosition = nil
            } else if let coordinate = try? ShopDrawingSheet.resolveSectionCoordinate(section.position, axis: section.axis,
                                                                                        bounds: bounds, unit: unit) {
                section.position = .coordinate(coordinate)
            }
            return nil
        case .coordinate, .coordinateFormula:
            pausedWorldPosition = section.position
            let extent = section.axis.worldBounds(of: bounds)
            let width = extent.upperBound - extent.lowerBound
            let worldCoordinate = try? coordinate(section.position)
            let fraction = width > 0 ? worldCoordinate.map { ($0 - extent.lowerBound) / width } ?? 0.5 : 0.5
            let limits = ShopDrawingSettings.sectionRange
            let selected = min(limits.upperBound, max(limits.lowerBound, fraction))
            section.position = .fraction(selected)
            return selected == fraction ? nil : selected
        }
    }

    mutating func setSectionPercentage(_ fraction: Double) {
        guard case .fraction(let previous) = section.position, previous != fraction else { return }
        discardPausedWorldPosition()
        section.position = .fraction(fraction)
    }

    mutating func selectSectionAxis(_ axis: ShopDrawingSettings.SectionAxis, bounds: SolidProperties) {
        guard section.axis != axis else { return }
        discardPausedWorldPosition()
        section.axis = axis
        if case .coordinate = section.position {
            let extent = axis.worldBounds(of: bounds)
            section.position = .coordinate(extent.lowerBound + (extent.upperBound - extent.lowerBound) / 2)
        }
    }

    mutating func useSection(_ source: Section) {
        discardPausedWorldPosition()
        section = source
    }

    mutating func discardPausedWorldPosition() {
        pausedWorldPosition = nil
    }

    /// Picks up committed changes and returns whether pending coordinate text still has the same interpretation.
    mutating func reconcile(from previous: SavedSelection, to next: SavedSelection, displayUnit: LengthUnit) -> Bool {
        let saved = Self(layout: next.layout)
        guard previous.documentID == next.documentID, previous.bodyID == next.bodyID else {
            self = saved
            return false
        }

        let before = section
        let old = Self(layout: previous.layout)
        func update<Value: Equatable>(_ field: WritableKeyPath<Self, Value>) {
            if self[keyPath: field] == old[keyPath: field] { self[keyPath: field] = saved[keyPath: field] }
        }

        // Keep the axis and its position together. A world coordinate is specific to its axis.
        if section.axis == old.section.axis, section.position == old.section.position {
            section.axis = saved.section.axis
            section.position = saved.section.position
        }
        if section.axis != before.axis || section.mode != .percentage {
            discardPausedWorldPosition()
        } else if let pausedWorldPosition, before.axis == old.section.axis, old.section.position == pausedWorldPosition {
            // A paused saved coordinate follows committed layout changes, including parameter renames.
            if saved.section.axis == before.axis, saved.section.mode == .coordinate {
                self.pausedWorldPosition = saved.section.position
            } else {
                discardPausedWorldPosition()
            }
        }
        update(\.section.reversed); update(\.centerMarks); update(\.boltCircles); update(\.holeDimensionGuides)
        update(\.hiddenEdges); update(\.isometricView); update(\.turningAxis); update(\.holeTable); update(\.turningTolerances)
        update(\.shaftDimensions); update(\.rimCallouts)
        if detail.setting == old.detail.setting, old.detail.setting != saved.detail.setting { detail = saved.detail }
        update(\.paperSize); update(\.printScale); update(\.dimensions); update(\.pocketDimensions); update(\.titleBlock)
        for axis in ShopDrawingSettings.SectionAxis.allCases where overallTolerances[axis] == old.overallTolerances[axis] {
            overallTolerances[axis] = saved.overallTolerances[axis]
        }
        return before.axis == section.axis && section.mode == .coordinate
            && before.authoringUnit(displayUnit: displayUnit) == section.authoringUnit(displayUnit: displayUnit)
    }
}

struct ShopDrawingDrafts {
    struct CoordinateInput: Equatable {
        let text: String
        let unit: LengthUnit
    }

    private struct Entry {
        var layout: ShopDrawingLayoutDraft
        let baseline: ShopDrawingLayoutDraft.SavedSelection
        let coordinate: CoordinateInput?
    }

    private var entries: [CADID: Entry] = [:]

    mutating func store(_ layout: ShopDrawingLayoutDraft, coordinate: CoordinateInput?,
                       for baseline: ShopDrawingLayoutDraft.SavedSelection) {
        guard let bodyID = baseline.bodyID,
              layout != ShopDrawingLayoutDraft(layout: baseline.layout) || coordinate != nil else { return }
        entries[bodyID] = Entry(layout: layout, baseline: baseline, coordinate: coordinate)
    }

    mutating func restore(_ selection: ShopDrawingLayoutDraft.SavedSelection, displayUnit: LengthUnit)
        -> (layout: ShopDrawingLayoutDraft, coordinate: CoordinateInput?) {
        guard let bodyID = selection.bodyID, var entry = entries.removeValue(forKey: bodyID) else {
            return (ShopDrawingLayoutDraft(layout: selection.layout), nil)
        }
        let compatibleSection = entry.layout.reconcile(from: entry.baseline, to: selection, displayUnit: displayUnit)
        let authoringUnit = entry.layout.section.authoringUnit(displayUnit: displayUnit)
        let coordinate = compatibleSection && entry.coordinate?.unit == authoringUnit ? entry.coordinate : nil
        return (entry.layout, coordinate)
    }
}

struct ShopDrawingBodyOption: Identifiable {
    let id: CADID
    let name: String
    let assemblyPath: [String]
    let isAvailable: Bool
    let hasSavedLayout: Bool

    var status: String? {
        if !isAvailable { return "Unavailable" }
        return hasSavedLayout ? "Saved layout" : nil
    }

    func matches(_ phrase: String) -> Bool {
        phrase.isEmpty || name.localizedStandardContains(phrase)
            || assemblyPath.joined(separator: " › ").localizedStandardContains(phrase)
            || status?.localizedStandardContains(phrase) == true
    }

    @MainActor static func options(in document: SceneDocument, retaining selection: CADID?) -> [Self] {
        let part = document.part, manifest = part.package.manifest
        let saved = Set(manifest.shopDrawings.map(\.bodyID))
        let active = Set(part.active.keys)
        var candidates = active.union(saved)
        if let selection { candidates.insert(selection) }
        let recorded = manifest.bodies.map(\.id).filter { candidates.contains($0) }
        let records = Set(recorded)
        var ids = recorded + manifest.shopDrawings.map(\.bodyID).filter { !records.contains($0) }
        if let selection, !ids.contains(selection) { ids.append(selection) }
        let paths = document.assemblyNavigator.breadcrumbsByBody
        let names = document.bodyDisplayNames
        return ids.map { id in
            Self(id: id, name: records.contains(id) ? names.label(for: id) : "Saved body", assemblyPath: paths[id] ?? [],
                 isAvailable: active.contains(id), hasSavedLayout: saved.contains(id))
        }
    }
}

extension ShopDrawingSheet {
    struct LocationReview {
        let count: Int
        let view: ShopDrawingDimension.View
        let additions: [ShopDrawingDimension]
    }

    // This is a suggestion for direct edge dimensions, not a constraint solver.
    // Only offer dimensions for verified end-on entries in the current preview.
    func locationReview(dimensions: [ShopDrawingDimension],
                        table: ShopDrawingSettings.HoleTable?) -> LocationReview? {
        var count = 0
        var first: (ShopDrawingDimension.View, ShopDrawingHoleCenter, [ShopDrawingDimension.Kind])?
        for view in ShopDrawingDimension.View.allCases where view != table?.view {
            let visible = centers(for: view)
            guard !visible.isEmpty else { continue }
            let offsets = dimensions.filter { $0.view == view && !$0.kind.requiresSecondCenter }
            for center in visible {
                var horizontal = false, vertical = false
                for offset in offsets where center.represents(offset.first) {
                    switch offset.kind {
                    case .fromLeft, .fromRight: horizontal = true
                    case .fromTop, .fromBottom: vertical = true
                    default: break
                    }
                }
                guard !horizontal || !vertical else { continue }
                count += 1
                if first == nil {
                    var missing: [ShopDrawingDimension.Kind] = []
                    if !horizontal { missing.append(.fromLeft) }
                    if !vertical { missing.append(.fromBottom) }
                    first = (view, center.id, missing)
                }
            }
        }
        guard let (view, id, kinds) = first else { return nil }
        let additions: [ShopDrawingDimension]
        if count == 1, dimensions.count + kinds.count <= ShopDrawingSettings.maximumDimensionCount,
           let proposed = try? kinds.map({ try ShopDrawingDimension(view: view, kind: $0, first: id) }),
           proposed.allSatisfy({ resolve($0).value != nil }) {
            additions = proposed
        } else { additions = [] }
        return LocationReview(count: count, view: view, additions: additions)
    }
}

struct ShopDrawingPanel: View {
    private typealias PositionMode = ShopDrawingLayoutDraft.PositionMode
    private typealias Section = ShopDrawingLayoutDraft.Section

    struct BodyRequest {
        let bodyID: CADID
        let section: ShopDrawingLayoutDraft.Section?
    }

    private enum DimensionEditor: String, Identifiable {
        case holes, pockets
        var id: Self { self }
    }

    private struct Request: Equatable, Sendable {
        let documentID: CADID, revision: UInt64, bodyID: CADID
        let source: ShopDrawingSheet.Source?, section: Section
        let centerMarks, boltCircles, holeDimensionGuides, hiddenEdges, isometricView, shaftDimensions: Bool
        let turningAxis: ShopDrawingSettings.SectionAxis?
        let holeTable: ShopDrawingSettings.HoleTable?
        let turningTolerances: [String: ShopDrawingSettings.DimensionTolerance]
        let rimCallouts: [String: ShopDrawingSettings.RimCallout]
        let paperSize: ShopDrawingSettings.PaperSize, printScale: ShopDrawingSettings.PrintScale
        let dimensions: [ShopDrawingDimension], pocketDimensions: [ShopDrawingPocketDimension]
        let titleBlock: ShopDrawingSettings.TitleBlock, overallTolerances: ShopDrawingSettings.OverallTolerances
        let detailView: ShopDrawingSettings.DetailView?

        func render(_ sheet: ShopDrawingSheet, captureVectors: Bool = false) throws -> ShopDrawingPDF {
            try ShopDrawingPDF.render(sheet, dimensions: dimensions, centerMarks: centerMarks,
                                      boltCircles: boltCircles, holeDimensionGuides: holeDimensionGuides,
                                      hiddenEdges: hiddenEdges, isometricView: isometricView,
                                      turningAxis: captureVectors ? nil : turningAxis, holeTable: captureVectors ? nil : holeTable,
                                      turningTolerances: turningTolerances, shaftDimensions: shaftDimensions,
                                      rimCallouts: rimCallouts, paperSize: paperSize, printScale: printScale, titleBlock: titleBlock,
                                      overallTolerances: overallTolerances, detailView: detailView,
                                      pocketDimensions: pocketDimensions, captureVectors: captureVectors)
        }
    }

    private struct Preview {
        let request: Request
        let sheet: ShopDrawingSheet
        let pdf: ShopDrawingPDF
        let document: PDFDocument
        let locations: ShopDrawingSheet.LocationReview?
    }

    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var workspaceStyle
    private let bodyRequests: AnyPublisher<BodyRequest, Never>
    private var openPartsList: (() -> Void)?
    @State private var selectedBody: CADID?
    private enum ToolGroup: String, CaseIterable {
        case sheet = "Sheet", section = "Section", dimensions = "Dimensions", turning = "Turning"
    }
    @State private var toolGroup: ToolGroup
    @State private var draft: ShopDrawingLayoutDraft
    @State private var layoutBaseline: ShopDrawingLayoutDraft.SavedSelection
    @State private var bodyDrafts = ShopDrawingDrafts()
    @State private var showsBodyPicker = false
    @State private var dimensionEditor: DimensionEditor?
    @State private var showsTitleBlockEditor = false
    @State private var showsToleranceEditor = false
    @State private var showsTurningEditor = false
    @State private var showsHoleTable = false
    @State private var showsHoleInspection = false
    @State private var tableSource: ShopDrawingSheet?
    @State private var showsShaftFit = false
    @State private var showsDetailControls = false
    @State private var preview: Preview?
    @State private var failure: (Request, String)?
    @State private var feedback: (request: Request, message: String)?
    @State private var export: DrawingExport<Request>?
    @State private var coordinateInput: ShopDrawingDrafts.CoordinateInput?
    @State private var coordinateError: String?
    @FocusState private var editingCoordinate: Bool

    init(document: SceneDocument, bodyRequests: AnyPublisher<BodyRequest, Never>,
         initialRequest: BodyRequest? = nil, openPartsList: (() -> Void)? = nil) {
        self.document = document
        self.bodyRequests = bodyRequests
        self.openPartsList = openPartsList
        let manifest = document.part.package.manifest
        let preferred = (initialRequest?.bodyID ?? document.selectedBody).flatMap { document.part.active[$0] == nil ? nil : $0 }
        let body = preferred ?? manifest.shopDrawings.first?.bodyID
            ?? manifest.bodies.first { document.part.active[$0.id] != nil }?.id
        let layout = manifest.shopDrawings.first { $0.bodyID == body }
        var draft = ShopDrawingLayoutDraft(layout: layout)
        if let section = initialRequest?.section { draft.useSection(section) }
        _toolGroup = State(initialValue: initialRequest?.section == nil ? .sheet : .section)
        _selectedBody = State(initialValue: body)
        _draft = State(initialValue: draft)
        _layoutBaseline = State(initialValue: .init(documentID: manifest.documentId, bodyID: body, layout: layout))
    }

    private var request: Request? { drawingRequest(for: document.part) }

    private func drawingRequest(for part: PartEvaluation) -> Request? {
        guard let selectedBody else { return nil }
        let manifest = part.package.manifest
        let source = ShopDrawingSheet.drawingBody(selectedBody, in: part).map { ShopDrawingSheet.Source(part, body: $0) }
        return Request(documentID: manifest.documentId, revision: manifest.revision, bodyID: selectedBody, source: source,
                       section: draft.section, centerMarks: draft.centerMarks, boltCircles: draft.boltCircles,
                       holeDimensionGuides: draft.holeDimensionGuides, hiddenEdges: draft.hiddenEdges,
                       isometricView: draft.isometricView, shaftDimensions: draft.shaftDimensions,
                       turningAxis: draft.turningAxis, holeTable: draft.holeTable, turningTolerances: draft.turningTolerances,
                       rimCallouts: draft.rimCallouts, paperSize: draft.paperSize, printScale: draft.printScale,
                       dimensions: draft.dimensions, pocketDimensions: draft.pocketDimensions,
                       titleBlock: draft.titleBlock, overallTolerances: draft.overallTolerances,
                       detailView: draft.detail.setting)
    }

    private var current: Preview? { preview.flatMap { $0.request == request ? $0 : nil } }
    private var currentFailure: String? { failure.flatMap { $0.0 == request ? $0.1 : nil } }
    private var previewForSelectedBody: Preview? {
        guard let request, let preview, preview.request.documentID == request.documentID,
              preview.request.bodyID == request.bodyID else { return nil }
        return preview
    }
    private var editorSheet: ShopDrawingSheet? {
        guard let source = request?.source, let preview, preview.sheet.source == source else { return nil }
        return preview.sheet
    }
    private var showsPendingPreview: Bool {
        current == nil && editorSheet != nil && currentFailure == nil
    }

    private var savedSelection: ShopDrawingLayoutDraft.SavedSelection { savedSelection(for: selectedBody) }

    private func savedSelection(for bodyID: CADID?) -> ShopDrawingLayoutDraft.SavedSelection {
        let manifest = document.part.package.manifest
        return .init(documentID: manifest.documentId, bodyID: bodyID,
                     layout: manifest.shopDrawings.first { $0.bodyID == bodyID })
    }
    private var selectedBounds: SolidProperties? {
        selectedBody.flatMap { ShopDrawingSheet.drawingBody($0, in: document.part)?.scene.properties }
    }
    private var turningSchedule: ShopTurningSchedule? {
        guard let axis = draft.turningAxis, let selectedBody,
              let body = ShopDrawingSheet.drawingBody(selectedBody, in: document.part) else { return nil }
        let properties = body.scene.properties
        let center = properties.minimum + (properties.maximum - properties.minimum) / 2
        return try? ShopTurningSchedule.cached(axis: axis, mesh: body.scene.mesh, origin: center)
    }

    private var coordinateText: String {
        switch draft.section.position {
        case .fraction: ""
        case .coordinate(let coordinate): Dimensions.format(coordinate, unit: document.unit)
        case .coordinateFormula(let formula): formula.localized()
        }
    }
    private var coordinateInputUnit: LengthUnit {
        draft.section.authoringUnit(displayUnit: document.unit)
    }
    private var coordinatePending: Bool {
        guard draft.section.mode == .coordinate, let coordinateInput else { return false }
        return coordinateInput.text != coordinateText || current?.sheet.sectionPositionIssue != nil
    }
    private var hasLayoutChanges: Bool {
        guard let layout = savedSelection.layout else { return true }
        var activeDraft = draft
        activeDraft.discardPausedWorldPosition()
        if !activeDraft.detail.isEnabled { activeDraft.detail = .init(nil) }
        if let table = draft.holeTable, let current,
           let resolved = try? ShopHoleTable(table, sheet: current.sheet), resolved.layout != table { return true }
        return activeDraft != ShopDrawingLayoutDraft(layout: layout)
    }
    private var hasLayoutEditor: Bool { dimensionEditor != nil || showsTitleBlockEditor || showsToleranceEditor || showsHoleTable || showsHoleInspection || showsTurningEditor || showsShaftFit }

    private var currentTableSource: ShopDrawingSheet? {
        guard let source = request?.source, let tableSource, tableSource.source == source else { return nil }
        return tableSource
    }

    private var canSaveLayout: Bool {
        export == nil && !document.editing && !document.saving && !hasLayoutEditor
            && !coordinatePending && selectedBounds != nil && hasLayoutChanges && (draft.holeTable == nil || current != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            ZStack {
                if let previewForSelectedBody {
                    ShopDrawingPreview(document: previewForSelectedBody.document)
                        .id(previewForSelectedBody.request.bodyID)
                        .opacity(current != nil || showsPendingPreview ? 1 : 0)
                        .allowsHitTesting(current != nil)
                        .accessibilityHidden(current == nil)
                }
                if showsPendingPreview {
                    ProgressView("Updating drawing…").controlSize(.small).padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).allowsHitTesting(false)
                } else if current == nil {
                    if let currentFailure {
                        ContentUnavailableView("Drawing unavailable", systemImage: "doc.text.magnifyingglass", description: Text(currentFailure))
                    } else if selectedBody == nil {
                        ContentUnavailableView("Choose a Body", systemImage: "cube")
                    } else { ProgressView("Updating drawing…") }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let current, !current.pdf.issues.isEmpty { issues(current.pdf.issues) }
            if let feedback, feedback.request == request {
                Divider()
                Text(feedback.message).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
        }
        .frame(minWidth: 700, minHeight: 510)
        .drawingWindowBackground(workspaceStyle)
        .onChange(of: savedSelection) { _, next in reconcileLayout(with: next) }
        .onChange(of: document.unit) { if let coordinateInput, coordinateInput.unit != coordinateInputUnit { resetCoordinateInput() } }
        .onChange(of: request) { _, key in
            if let running = export, running.request != key { export?.stop(.drawingChanged) }
            if feedback?.request != key { feedback = nil }
        }
        .onReceive(document.$part) { part in
            if let running = export, running.request != drawingRequest(for: part) { export?.stop(.drawingChanged) }
        }
        .onReceive(bodyRequests) { request in
            guard document.part.active[request.bodyID] != nil, request.bodyID != selectedBody || request.section != nil else { return }
            guard export == nil, !hasLayoutEditor else { report("Finish the current drawing operation before changing the drawing."); return }
            showsBodyPicker = false; selectBody(request.bodyID)
            if let section = request.section { resetCoordinateInput(); draft.useSection(section); toolGroup = .section }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let running = export, let window = notification.object as? NSWindow, running.window == ObjectIdentifier(window) { export?.stop(.closed) }
        }
        .onDisappear { export?.stop(.closed) }
        .task(id: request) { await generate(request) }
        .sheet(item: $dimensionEditor) { editor in
            let ready = editorSheet != nil
            ZStack {
                if let preview = previewForSelectedBody {
                    Group {
                        switch editor {
                        case .holes: ShopDrawingDimensionEditor(sheet: preview.sheet, dimensions: $draft.dimensions)
                        case .pockets: ShopDrawingPocketEditor(sheet: preview.sheet, dimensions: $draft.pocketDimensions)
                        }
                    }
                    .id(preview.request.bodyID).id(preview.request.documentID)
                    .opacity(ready ? 1 : 0).disabled(!ready).allowsHitTesting(ready).accessibilityHidden(!ready)
                }
                if !ready {
                    VStack(spacing: 16) {
                        if let currentFailure { Text(currentFailure) } else { ProgressView("Updating drawing…") }
                        Button("Done") { dimensionEditor = nil }.keyboardShortcut(.defaultAction)
                    }.padding(20).frame(minWidth: 460, minHeight: 200)
                }
            }
        }
        .sheet(isPresented: $showsTitleBlockEditor) { ShopDrawingTitleBlockEditor(titleBlock: draft.titleBlock) { draft.titleBlock = $0 } }
        .sheet(isPresented: $showsShaftFit) {
            ShopShaftFitCalculator(schedule: turningSchedule, tolerances: draft.turningTolerances, unit: document.unit).id(request?.source?.meshID)
        }
        .sheet(isPresented: $showsHoleInspection) {
            if let sheet = current?.sheet, let layout = draft.holeTable, let table = try? ShopHoleTable(layout, sheet: sheet) {
                HoleInspectionPanel(document: document, check: .init(sheet: sheet, table: table)).id(sheet.source)
            } else { Button("Drawing changed · Close") { showsHoleInspection = false }.padding() }
        }
        .sheet(isPresented: $showsHoleTable) {
            if let sheet = currentTableSource {
                ShopHoleTableEditor(sheet: sheet, layout: $draft.holeTable)
            } else { Button("Close") { showsHoleTable = false }.padding() }
        }
        .sheet(isPresented: $showsTurningEditor) {
            if let schedule = turningSchedule {
                ShopDrawingTurningEditor(schedule: schedule, unit: document.unit, initial: draft.turningTolerances,
                                         callouts: draft.rimCallouts) { draft.turningTolerances = $0; draft.rimCallouts = $1 }
                    .id(request?.source?.meshID)
            } else { Button("Close") { showsTurningEditor = false }.padding() }
        }
        .sheet(isPresented: $showsToleranceEditor) {
            ShopDrawingToleranceEditor(tolerances: draft.overallTolerances, bounds: selectedBounds, unit: document.unit) {
                draft.overallTolerances = $0
            }.id(layoutBaseline.documentID)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                bodyPicker
                LearningHelpButton("drawing")
                Spacer(minLength: 0)
                Button("Save Layout", action: saveLayout).disabled(!canSaveLayout)
                if let export {
                    ProgressView().controlSize(.small)
                    Button(export.isStopping ? "Canceling…" : "Cancel Export") { self.export?.stop(.canceled) }.disabled(export.isStopping)
                } else {
                    Button("Export PDF…") { exportDrawing(.pdf) }
                        .buttonStyle(.borderedProminent).disabled(!canExportDrawing)
                    Menu("Export", systemImage: "square.and.arrow.up") {
                        ForEach(ShopDrawingExportFormat.allCases, id: \.rawValue) { format in
                            let single = (draft.turningAxis != nil || draft.holeTable != nil) && format != .pdf
                            Button(single ? "\(format.title) · Sheet 1…" : "\(format.title)…") { exportDrawing(format) }.disabled(!canExportDrawing)
                        }
                        if draft.holeTable != nil {
                            Button("Hole Table CSV…", action: exportHoleCSV).disabled(!canExportDrawing)
                            Button("Inspect Holes…") { showsHoleInspection = true }.disabled(!canExportDrawing || current?.sheet.sourceIssues.isEmpty != true)
                        }
                        if let openPartsList {
                            Divider()
                            Button("Parts List…", action: openPartsList).disabled(!document.canShowPartsList)
                        }
                    }.labelStyle(.iconOnly).help("More export formats and parts list").menuStyle(.borderedButton).disabled(!canExportDrawing && (openPartsList == nil || !document.canShowPartsList))
                }
            }
            HStack {
                CasePicker("Drawing tools", selection: $toolGroup, label: \.rawValue)
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                if document.editing {
                    Text("Showing committed geometry").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else if coordinatePending && toolGroup != .section {
                    Button("Review section position…") { toolGroup = .section; editingCoordinate = true }
                } else if canExportDrawing, export == nil, let review = current?.locations {
                    locationActions(review)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                switch toolGroup {
                case .sheet:
                    HStack(spacing: 10) {
                        printControls
                        Button("Title Block…") { showsTitleBlockEditor = true }.disabled(export != nil || document.editing || selectedBounds == nil)
                    }
                    HStack(spacing: 14) {
                        drawingToggle("Hidden Edges", isOn: $draft.hiddenEdges, help: "Draw occluded features as dashed lines in the orthographic views")
                        drawingToggle("Isometric View", isOn: $draft.isometricView, help: "Add an isometric reference view without a print scale")
                    }
                case .section:
                    drawingControls
                    positionControls
                case .dimensions:
                    HStack(spacing: 8) {
                        Button("Hole Dimensions…") { dimensionEditor = .holes }.disabled(export != nil || document.editing || editorSheet == nil)
                        Button("Pocket Dimensions…") { dimensionEditor = .pockets }.disabled(export != nil || document.editing || editorSheet == nil)
                        Button(draft.holeTable == nil ? "Hole Table…" : "Edit Hole Table…") { showsHoleTable = true }
                            .disabled(document.editing || currentTableSource == nil)
                            .help("Add a tagged map and datum coordinates to the PDF, or export them as CSV.")
                        Button("Tolerances…") { showsToleranceEditor = true }.disabled(document.editing)
                            .help("Set upper and lower deviations for the overall dimensions")
                    }
                    HStack(spacing: 14) {
                        drawingToggle("Center Marks", isOn: $draft.centerMarks, help: "Mark the centers of verified hole openings viewed straight on")
                        drawingToggle("Bolt Circles", isOn: $draft.boltCircles, help: "Draw pitch circles through visible openings of circular Hole patterns")
                        drawingToggle("Hole Dimension Guides", isOn: $draft.holeDimensionGuides, help: "Show numbered guides for the hole dimensions on the drawing")
                    }
                case .turning:
                    HStack(spacing: 10) {
                        Picker("Turning Schedule", selection: $draft.turningAxis) {
                            Text("Off").tag(ShopDrawingSettings.SectionAxis?.none)
                            ForEach(ShopDrawingSettings.SectionAxis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag(Optional($0)) }
                        }.pickerStyle(.segmented).fixedSize()
                            .help("Choose the spindle axis to append shoulder locations and rim diameters to the PDF.")
                        Button("Check Shaft Fit…") { showsShaftFit = true }.disabled(document.editing)
                    }
                    if draft.turningAxis != nil {
                        HStack(spacing: 10) {
                            Button("Rim Callouts…") { showsTurningEditor = true }.disabled(document.editing || turningSchedule == nil)
                            Toggle("Shaft Dimensions", isOn: $draft.shaftDimensions)
                                .help("Add dimensioned profiles of every station. With this off, only annotated stations get profiles. PDF only.")
                        }
                    }
                }
            }
            // Keep Fit Page steady as the user moves between tool groups.
            .frame(minHeight: 56, alignment: .topLeading)
            .font(.callout).disabled(export != nil || selectedBounds == nil)
        }.padding(12)
    }

    private func locationActions(_ review: ShopDrawingSheet.LocationReview) -> some View {
        let title = review.count == 1 ? "Locate hole" : "Locate \(review.count) holes"
        let view = ShopDrawingSheet.View(dimensionView: review.view).title
        return Menu {
            if let first = review.additions.first {
                let edges = review.additions.count == 2 ? "left and bottom" : first.kind == .fromLeft ? "left" : "bottom"
                Button("Add from \(edges) · \(view)") {
                    guard current?.locations?.additions == review.additions, canExportDrawing, export == nil else { return }
                    draft.dimensions.append(contentsOf: review.additions)
                    toolGroup = .dimensions
                }
                Divider()
            }
            Button("Hole Dimensions…") { dimensionEditor = .holes }
            Button("Hole Table…") { showsHoleTable = true }.disabled(currentTableSource == nil)
        } label: {
            Label(title, systemImage: "scope")
        }
        .fixedSize().foregroundStyle(workspaceStyle.linear)
        .help("Review visible centers without both edge distances or a hole table. Check spacing dimensions before adding offsets.")
        .accessibilityIdentifier("shop-drawing-locate-holes")
        .accessibilityHint("Review missing distances from the part edges before exporting.")
    }

    private var canExportDrawing: Bool {
        !document.editing && !hasLayoutEditor && !coordinatePending && current?.pdf.issues.isEmpty == true
    }

    private var bodyPicker: some View {
        let options = ShopDrawingBodyOption.options(in: document, retaining: selectedBody)
        let current = options.first { $0.id == selectedBody }
        let title = current.map { $0.isAvailable ? $0.name : "\($0.name) · Unavailable" } ?? "Choose a body"
        let breadcrumb = current?.assemblyPath.joined(separator: " › ") ?? ""
        return HStack(spacing: 5) {
            Text("Body")
            Button { showsBodyPicker = true } label: {
                HStack(spacing: 6) { Text(title).lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.caption2) }
            }
            .accessibilityLabel("Body").accessibilityValue(title).help(breadcrumb.isEmpty ? title : breadcrumb)
            .popover(isPresented: $showsBodyPicker, arrowEdge: .bottom) {
                ShopDrawingBodyPicker(options: options, selection: selectedBody) { showsBodyPicker = false; selectBody($0) }
            }
        }.frame(maxWidth: 260, alignment: .leading).disabled(export != nil || options.isEmpty)
    }

    private func drawingToggle(_ title: String, isOn: Binding<Bool>, help: String) -> some View {
        Toggle(title, isOn: isOn).toggleStyle(.checkbox).fixedSize().help(help)
    }

    private var drawingControls: some View {
        HStack(spacing: 10) {
            Text("Section plane")
            Picker("Section plane", selection: Binding(get: { draft.section.axis }, set: { @MainActor in selectSectionAxis($0) })) {
                ForEach(ShopDrawingSettings.SectionAxis.allCases.reversed(), id: \.self) { Text($0.planeLabel).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Button("Use Current Section", action: useCurrentSection)
                .disabled(document.drawingViewportSection == nil || document.editing || hasLayoutEditor)
                .help("Copy the viewport section’s plane, coordinate, and viewing side into this drawing preview")
            drawingToggle("Reverse View", isOn: $draft.section.reversed, help: "Look through the section plane from the opposite side")
        }
    }

    private var printControls: some View {
        HStack(spacing: 10) {
            CasePicker("Paper", selection: $draft.paperSize, label: \.rawValue).fixedSize().help("Set the landscape PDF paper size")
            CasePicker("Scale", selection: $draft.printScale, label: \.title).fixedSize().help("Set the print scale for the orthographic and section views")
            Button("Detail View…") { showsDetailControls = true }.fixedSize().disabled(document.editing)
                .help("Show an enlarged crop of an orthographic view")
                .popover(isPresented: $showsDetailControls, arrowEdge: .bottom) { detailControls }
        }
    }

    private var detailControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Show Detail View", isOn: $draft.detail.isEnabled).toggleStyle(.checkbox)
            if draft.detail.isEnabled {
                CasePicker("Source View", selection: $draft.detail.view) { ShopDrawingSheet.View(dimensionView: $0).title }.pickerStyle(.segmented)
                CasePicker("Enlargement", selection: $draft.detail.magnification) { "\($0.rawValue)×" }.pickerStyle(.segmented)
                detailCenter("Horizontal Center", position: $draft.detail.centerX)
                detailCenter("Vertical Center", position: $draft.detail.centerY)
            }
            Button("Done") { showsDetailControls = false }.frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(14).frame(width: 290)
    }

    private func detailCenter(_ label: String, position: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(label); Spacer(); Text(position.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit() }
            Slider(value: position, in: 0...1, step: 0.01).accessibilityLabel(label)
        }
    }

    private var positionControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Position")
                CasePicker("Section position mode", selection: Binding(get: { draft.section.mode }, set: { @MainActor in selectPositionMode($0) }),
                           label: \.rawValue).labelsHidden().fixedSize()
                    .help("Position the cut relative to the body or use an exact world coordinate")
                switch draft.section.position {
                case .fraction(let fraction):
                    Slider(value: Binding(get: { fraction }, set: { draft.setSectionPercentage($0) }),
                           in: ShopDrawingSettings.sectionRange, step: 0.01) { Text("Section position") }
                        .labelsHidden().frame(minWidth: 90, maxWidth: 235)
                        .help("Set a position between the body’s lower and upper bounds along the section axis")
                    Text(fraction.formatted(.percent.precision(.fractionLength(0...2)))).monospacedDigit().frame(width: 58, alignment: .trailing)
                    if let coordinate = current?.sheet.sectionCoordinate, let current {
                        Text("\(draft.section.axis.rawValue.uppercased()) \(current.sheet.length(coordinate))")
                            .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    }
                case .coordinate, .coordinateFormula:
                    let label = "\(draft.section.axis.rawValue.uppercased()) (\(coordinateInputUnit.rawValue))"
                    Text(label).foregroundStyle(.secondary)
                    TextField("World coordinate \(label)", text: Binding(get: { coordinateInput?.text ?? coordinateText }, set: {
                        coordinateInput = .init(text: $0, unit: coordinateInputUnit); coordinateError = nil
                    }))
                    .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit()
                    .frame(minWidth: 130, idealWidth: 190, maxWidth: 235).focused($editingCoordinate)
                    .help("Enter a signed position or a named length expression, such as thickness / 2. Press Return or Set.")
                    .onSubmit(commitCoordinate).onExitCommand { resetCoordinateInput() }
                    Button("Set", action: commitCoordinate).accessibilityLabel("Set section position").disabled(!coordinatePending)
                    if !coordinatePending, case .coordinateFormula = draft.section.position,
                       let current, let coordinate = current.sheet.evaluatedSectionCoordinate {
                        Text("= \(current.sheet.length(coordinate))").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                            .accessibilityLabel("Evaluated section coordinate \(current.sheet.length(coordinate))")
                    }
                    if current?.sheet.sectionPositionIssue != nil {
                        Button("Use Midpoint", action: useSectionMidpoint)
                            .help("Replace the world section position with a fixed coordinate halfway through the current body.")
                    }
                }
                Spacer(minLength: 0)
            }
            ValidationBanner(message: coordinateError)
        }
    }

    private func useCurrentSection() {
        guard let bounds = selectedBounds else { return }
        do {
            let section = try document.currentDrawingSection(for: bounds)
            resetCoordinateInput()
            draft.useSection(section)
        } catch {
            coordinateError = error.localizedDescription
        }
    }

    private func useSectionMidpoint() {
        guard let bounds = selectedBounds else { return }
        let extent = draft.section.axis.worldBounds(of: bounds)
        resetCoordinateInput()
        draft.section.position = .coordinate(extent.lowerBound + (extent.upperBound - extent.lowerBound) / 2)
    }

    private func selectSectionAxis(_ axis: ShopDrawingSettings.SectionAxis) {
        guard draft.section.axis != axis, let bounds = selectedBounds else { return }
        resetCoordinateInput()
        draft.selectSectionAxis(axis, bounds: bounds)
    }

    private func selectPositionMode(_ mode: PositionMode) {
        guard draft.section.mode != mode, let bounds = selectedBounds else { return }
        resetCoordinateInput()
        let clamped = draft.selectSectionPositionMode(mode, bounds: bounds, unit: document.unit) { position in
            try position.coordinate(in: document.part.package.manifest)
        }
        if let clamped {
            report("The Percentage preview is limited to \(clamped.formatted(.percent)). Return to World Coordinate to restore the exact position.")
        }
    }

    private func commitCoordinate() {
        guard export == nil, coordinatePending, let coordinateInput, let bounds = selectedBounds else { return }
        guard coordinateInput.unit == coordinateInputUnit else { resetCoordinateInput(); return }
        do {
            let manifest = document.part.package.manifest
            let formula = try ParameterFormula(coordinateInput.text, unit: coordinateInput.unit)
                .bindingParameters(to: manifest.parameterIDsByName)
            let evaluated = try manifest.evaluateParameterFormula(formula, as: .length)
            let position = ShopDrawingSettings.SectionPosition.coordinate(evaluated)
            _ = try ShopDrawingSheet.resolveSectionCoordinate(position, axis: draft.section.axis, bounds: bounds, unit: document.unit)
            draft.section.position = try formula.references().isEmpty ? position : .coordinateFormula(formula)
            resetCoordinateInput()
        } catch {
            coordinateError = error.localizedDescription
        }
    }

    private func resetCoordinateInput() {
        coordinateInput = nil
        coordinateError = nil
        editingCoordinate = false
    }

    private func reconcileLayout(with selection: ShopDrawingLayoutDraft.SavedSelection) {
        guard layoutBaseline != selection else { return }
        let hadPendingCoordinate = coordinatePending
        if layoutBaseline.documentID != selection.documentID { bodyDrafts = ShopDrawingDrafts() }
        let compatibleSection = draft.reconcile(from: layoutBaseline, to: selection, displayUnit: document.unit)
        layoutBaseline = selection
        if hadPendingCoordinate, compatibleSection, coordinateInput?.unit == coordinateInputUnit { coordinateError = nil }
        else { resetCoordinateInput() }
    }

    private func selectBody(_ id: CADID?) {
        guard id != selectedBody else { return }
        reconcileLayout(with: savedSelection)
        bodyDrafts.store(draft, coordinate: coordinatePending ? coordinateInput : nil, for: layoutBaseline)
        let selection = savedSelection(for: id)
        let restored = bodyDrafts.restore(selection, displayUnit: document.unit)
        selectedBody = id
        layoutBaseline = selection
        draft = restored.layout
        coordinateInput = restored.coordinate
        coordinateError = nil
        editingCoordinate = false
    }

    private func issues(_ messages: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("PDF export unavailable", systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        Text(message).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 75)
        }.font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func generate(_ key: Request?) async {
        guard let key, key == request else { return }
        let part = document.part
        guard let body = ShopDrawingSheet.drawingBody(key.bodyID, in: part) else {
            failure = (key, "The saved drawing’s body is unavailable. Restore it in the model or choose another body.")
            return
        }
        do {
            var sheet: ShopDrawingSheet
            if let preview, preview.sheet.source == key.source {
                if preview.request.section != key.section || preview.request.detailView != key.detailView {
                    try await Task.sleep(for: .milliseconds(140))
                }
                sheet = try await preview.sheet.updatingSection(key.section.position, axis: key.section.axis,
                                                               reversed: key.section.reversed, for: body, in: part,
                                                               geometry: document.geometry)
                if key.hiddenEdges {
                    sheet = try await sheet.addingHiddenEdges(of: body.scene.solid, geometry: document.geometry)
                }
                if key.isometricView {
                    sheet = try await sheet.addingIsometricView(of: body.scene.solid, geometry: document.geometry)
                }
            } else {
                try await Task.sleep(for: .milliseconds(140))
                sheet = try await ShopDrawingSheet.prepare(forBodyID: key.bodyID, sectionPosition: key.section.position,
                                                           sectionAxis: key.section.axis, sectionReversed: key.section.reversed,
                                                           includesHiddenEdges: key.hiddenEdges, includesIsometricView: key.isometricView,
                                                           in: part, geometry: document.geometry)
            }
            if key == request { tableSource = sheet }
            let pdf = try await ShopDrawingPDF.renderPreview { [sheet] in try key.render(sheet) }
            try Task.checkCancellation()
            guard key == request else { return }
            guard let rendered = PDFDocument(data: pdf.data), rendered.pageCount >= 1 else {
                throw ShopDrawingError.message("MacCad couldn’t open the generated sheet.")
            }
            failure = nil
            let locations = pdf.issues.isEmpty ? sheet.locationReview(dimensions: key.dimensions, table: key.holeTable) : nil
            preview = Preview(request: key, sheet: sheet, pdf: pdf, document: rendered, locations: locations)
        } catch is CancellationError {
            return
        } catch {
            if key == request { failure = (key, error.localizedDescription) }
        }
    }

    private func saveLayout() {
        guard canSaveLayout, let selectedBody else { return }
        do {
            var pinned = draft
            if let table = draft.holeTable, let current {
                pinned.holeTable = try ShopHoleTable(table, sheet: current.sheet).layout
            }
            let layout = try pinned.settings(for: selectedBody)
            if document.saveShopDrawing(layout) {
                draft.holeTable = pinned.holeTable
                draft.discardPausedWorldPosition()
                report("Layout saved in the part. Save the part to keep it on disk.")
            } else {
                report(document.error ?? "The layout couldn’t be saved.")
            }
        } catch { report(error.localizedDescription) }
    }

    private func report(_ message: String) {
        if let request { feedback = (request, message) }
    }

    private func exportHoleCSV() {
        guard let current, let layout = draft.holeTable, canExportDrawing else { return }
        guard let url = MacCadSavePanel.choose(name: "\(current.sheet.bodyName) Holes.csv", types: [.commaSeparatedText],
                                                title: "Export Hole Table in Millimeters", allowsOther: false) else { return }
        guard current.request == request, canExportDrawing, url.pathExtension.lowercased() == "csv" else {
            report("Check the current drawing and choose a .csv file.")
            return
        }
        do {
            let table = try ShopHoleTable(layout, sheet: current.sheet)
            try Data(table.csv.utf8).write(to: url, options: .atomic)
            report("Exported \(table.rows.count) hole locations in mm.")
        } catch { report(error.localizedDescription) }
    }

    private func exportDrawing(_ format: ShopDrawingExportFormat) {
        guard export == nil, !document.editing, !hasLayoutEditor, !coordinatePending,
              let current, current.pdf.issues.isEmpty else { return }
        let window = NSApp.keyWindow
        let type: UTType = switch format {
        case .pdf: .pdf
        case .svg: .svg
        case .dxf: UTType(filenameExtension: format.rawValue, conformingTo: .data) ?? .data
        }
        guard let url = MacCadSavePanel.choose(name: "\(current.sheet.bodyName) Drawing.\(format.rawValue)",
                                               types: [type], title: "Export Shop Drawing as \(format.title)",
                                               allowsOther: false) else { return }
        guard window?.isVisible != false, !document.editing, !hasLayoutEditor, !coordinatePending, request == current.request else {
            report("The part changed. Export the refreshed drawing.")
            return
        }
        guard url.pathExtension.lowercased() == format.rawValue else {
            report("Use the .\(format.rawValue) extension for \(format.title) drawings.")
            return
        }

        feedback = nil
        let key = current.request, sheet = current.sheet, pdf = current.pdf
        export = DrawingExport(key, window, url, format.title, "The part changed.") { validate in
            let drawing = format == .pdf ? pdf : try key.render(sheet, captureVectors: true)
            try validate()
            return try format.encode(drawing)
        } completion: { message in
            export = nil
            if let message { if !message.isEmpty { report(message) } }
            else if request != key { report("Exported revision \(key.revision) to \(url.path)") }
            else { report("Exported \(url.path)") }
        }
    }
}

private struct ShopDrawingBodyPicker: View {
    let options: [ShopDrawingBodyOption]
    let selection: CADID?
    let choose: (CADID) -> Void
    @State private var query = ""
    @State private var keyboardChoice: CADID?
    @FocusState private var searchFocused: Bool

    private var matching: [ShopDrawingBodyOption] {
        let phrase = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return options.filter { $0.matches(phrase) }
    }

    var body: some View {
        let matches = matching
        VStack(alignment: .leading, spacing: 8) {
            TextField("Filter bodies", text: $query)
                .focused($searchFocused)
                .onChange(of: query) { keyboardChoice = nil }
                .onKeyPress(.upArrow) { move(-1, in: matches); return .handled }
                .onKeyPress(.downArrow) { move(1, in: matches); return .handled }
                .onSubmit {
                    if let id = keyboardChoice, matches.contains(where: { $0.id == id }) { choose(id) }
                    else if matches.count == 1, let match = matches.first { choose(match.id) }
                }
            if matches.isEmpty {
                Text("No bodies match the filter.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) { ForEach(matches) { row($0).id($0.id) } }
                    }
                    .onAppear { if let selection, matches.contains(where: { $0.id == selection }) { proxy.scrollTo(selection) } }
                    .onChange(of: keyboardChoice) { _, id in if let id { proxy.scrollTo(id) } }
                    .onChange(of: query) { if let first = matches.first { proxy.scrollTo(first.id, anchor: .top) } }
                }
            }
        }
        .padding(10).frame(width: 390, height: 288).defaultFocus($searchFocused, true)
    }

    private func row(_ option: ShopDrawingBodyOption) -> some View {
        let breadcrumb = option.assemblyPath.joined(separator: " › ")
        return Button { choose(option.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                    .opacity(option.id == selection ? 1 : 0).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name).lineLimit(1)
                    if !breadcrumb.isEmpty {
                        Text(breadcrumb).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                if let status = option.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .background { if keyboardChoice == option.id { RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.16)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(breadcrumb.isEmpty ? option.name : breadcrumb)
        .accessibilityAddTraits(option.id == selection ? .isSelected : [])
    }

    private func move(_ direction: Int, in matches: [ShopDrawingBodyOption]) {
        guard !matches.isEmpty else { return }
        if let index = matches.firstIndex(where: { $0.id == keyboardChoice }) {
            keyboardChoice = matches[min(max(0, index + direction), matches.count - 1)].id
        } else {
            keyboardChoice = direction < 0 ? matches.last?.id : matches.first?.id
        }
    }
}

struct ShopDrawingToleranceInput {
    typealias Axis = ShopDrawingSettings.SectionAxis
    typealias Tolerances = ShopDrawingSettings.OverallTolerances
    typealias Tolerance = ShopDrawingSettings.DimensionTolerance

    struct Fields: Equatable {
        var upper = "", lower = ""

        func resolved(in unit: LengthUnit, original: Tolerance?, preserving current: Tolerance?) throws -> Tolerance? {
            let prior = Fields(original, unit: unit)
            guard self != prior else { return current }
            let upper = self.upper.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = self.lower.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !upper.isEmpty || !lower.isEmpty else { return nil }
            func magnitude(_ text: String, prior: String, exact: Double?) throws -> Double {
                if let exact, text == prior { return exact }
                return text.isEmpty ? 0 : try Dimensions.length(text, unit: unit)
            }
            let exact = current ?? original
            return try Tolerance(upper: magnitude(upper, prior: prior.upper, exact: exact?.upper),
                                 lower: magnitude(lower, prior: prior.lower, exact: exact?.lower))
        }
    }

    let unit: LengthUnit
    private let original: Tolerances
    private var edits: [Axis: Fields] = [:]

    init(_ tolerances: Tolerances, unit: LengthUnit) {
        original = tolerances; self.unit = unit
    }

    subscript(axis: Axis) -> Fields {
        get { edits[axis] ?? originalFields(for: axis) }
        set { edits[axis] = newValue }
    }

    private func originalFields(for axis: Axis) -> Fields {
        Fields(original[axis], unit: unit)
    }

    func applying(to current: Tolerances) throws -> Tolerances {
        var result = current
        for axis in Axis.allCases {
            do {
                result[axis] = try self[axis].resolved(in: unit, original: original[axis], preserving: current[axis])
            } catch {
                throw ShopDrawingError.message("\(axis.rawValue.uppercased()) dimension. \(error.localizedDescription)")
            }
        }
        return result
    }
}

extension ShopDrawingToleranceInput.Fields {
    init(_ tolerance: ShopDrawingSettings.DimensionTolerance?, unit: LengthUnit) {
        guard let tolerance else {
            self.init()
            return
        }
        func text(_ value: Double) -> String {
            Dimensions.formatMeasurement(value / unit.multiplier, fractionDigits: 12, grouped: false)
        }
        self.init(upper: text(tolerance.upper), lower: text(tolerance.lower))
    }
}

struct ShopFitInput {
    var diameter = ""
    var lower = ""
    var upper = ""

    init() {}

    init(rim: ShopTurningSchedule.Rim, tolerance: ShopDrawingSettings.DimensionTolerance?, unit: LengthUnit) {
        func text(_ value: Double) -> String {
            Dimensions.formatMeasurement(value / unit.multiplier, fractionDigits: 12, grouped: false)
        }
        diameter = text(rim.diameter)
        if let tolerance {
            lower = text(-tolerance.lower)
            upper = text(tolerance.upper)
        }
    }

    func limits(in unit: LengthUnit, name: String) throws -> ShopShaftFit.Limits {
        func deviation(_ text: String) throws -> Double {
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : try Dimensions.length(text, unit: unit)
        }
        do {
            return try ShopShaftFit.Limits(diameter: Dimensions.length(diameter, unit: unit),
                                        lower: deviation(lower), upper: deviation(upper))
        } catch {
            throw ShopDrawingError.message("\(name). \(error.localizedDescription)")
        }
    }
}

private struct ShopShaftFitCalculator: View {
    @Environment(\.dismiss) private var dismiss
    @State private var shaft = ShopFitInput()
    @State private var bore = ShopFitInput()
    let schedule: ShopTurningSchedule?
    let tolerances: [String: ShopDrawingSettings.DimensionTolerance]
    let unit: LengthUnit

    private func formatted(_ value: Double, signed: Bool = false) -> String {
        let prefix = signed && value > 0 ? "+" : ""
        return prefix + Dimensions.formatMeasurement(value / unit.multiplier, fractionDigits: 9, grouped: false)
    }

    @ViewBuilder private func row(_ name: String, input: Binding<ShopFitInput>) -> some View {
        GridRow {
            Text(name).fontWeight(.semibold)
            TextField("Diameter", text: input.diameter).accessibilityLabel("\(name) diameter")
            TextField("0", text: input.lower).accessibilityLabel("\(name) lower deviation")
            TextField("0", text: input.upper).accessibilityLabel("\(name) upper deviation")
            if let schedule {
                Menu("Use Rim") {
                    ForEach(schedule.stations.indices, id: \.self) { i in
                        let station = schedule.stations[i]
                        ForEach(station.rims.indices, id: \.self) { j in
                            let rim = station.rims[j]
                            let tolerance = rim.reference.flatMap { tolerances[$0] }
                            Button("S\(i + 1)   Ø\(formatted(rim.diameter))\(tolerance == nil ? "" : "   ·   limits")") {
                                input.wrappedValue = ShopFitInput(rim: rim, tolerance: tolerance, unit: unit)
                            }
                        }
                    }
                }.fixedSize().accessibilityLabel("Copy \(name) from turning schedule")
            }
        }
    }

    private enum Mode: String, CaseIterable { case custom = "Custom", iso = "ISO 286", stack = "Tolerance Stack" }
    private struct Row: Identifiable {
        let id = UUID()
        var input = ShopFitInput()
        var direction: ShopToleranceStack.Direction = .subtract
    }
    @State private var mode = Mode.custom
    @State private var pair = ShopShaftFit.Pair.g6
    @State private var terms = [Row(direction: .add), Row()]

    private var stackFields: some View {
        VStack(alignment: .leading) {
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Direction")
                        Text("Nominal")
                        Text("Lower deviation")
                        Text("Upper deviation")
                    }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach($terms) { $term in
                        GridRow {
                            Picker("Direction", selection: $term.direction) {
                                Text("+").tag(ShopToleranceStack.Direction.add)
                                Text("−").tag(ShopToleranceStack.Direction.subtract)
                            }.labelsHidden().pickerStyle(.segmented).frame(width: 75)
                            TextField("Length", text: $term.input.diameter).accessibilityLabel("Nominal length")
                            TextField("0", text: $term.input.lower).accessibilityLabel("Lower deviation")
                            TextField("0", text: $term.input.upper).accessibilityLabel("Upper deviation")
                            Button { terms.removeAll { $0.id == term.id } } label: {
                                Label("Remove dimension", systemImage: "minus.circle").labelStyle(.iconOnly)
                            }.disabled(terms.count <= 2)
                        }
                    }
                }.textFieldStyle(.roundedBorder).padding(.vertical, 4)
            }.frame(height: min(235, 30 + 34 * CGFloat(terms.count)))
            Button("Add Dimension", systemImage: "plus") { terms.append(Row()) }
                .disabled(terms.count >= 32)
        }
    }

    @ViewBuilder private var stackResult: some View {
        if terms.contains(where: { $0.input.diameter.isEmpty }) {
            Text("Add the available lengths and subtract the lengths they must accommodate.").foregroundStyle(.secondary)
        } else {
            let stack = Result {
                try ShopToleranceStack(terms.enumerated().map { index, row in
                    let limits = try row.input.limits(in: unit, name: "Dimension \(index + 1)")
                    return .init(limits: limits, direction: row.direction)
                })
            }
            switch stack {
            case .success(let value):
                VStack(alignment: .leading, spacing: 7) {
                    Text("Worst-case stack").font(.headline)
                    Text("\(formatted(value.minimum, signed: true)) to \(formatted(value.maximum, signed: true)) \(unit.rawValue)")
                        .font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text("Nominal   \(formatted(value.nominal)) \(unit.rawValue)").font(.callout).foregroundStyle(.secondary)
                }
            case .failure(let error): Text(error.localizedDescription).foregroundStyle(.red)
            }
        }
    }

    private func title(_ kind: ShopShaftFit.Kind) -> String {
        switch kind {
        case .clearance: "Clearance fit"
        case .interference: "Interference fit"
        case .transition: "Transition fit"
        case .lineToLine: "Line-to-line fit"
        }
    }

    @ViewBuilder private var result: some View {
        if mode == .stack {
            stackResult
        } else if mode == .iso && shaft.diameter.isEmpty {
            Text("Enter a common nominal diameter.").foregroundStyle(.secondary)
        } else if mode == .custom && (shaft.diameter.isEmpty || bore.diameter.isEmpty) {
            Text("Enter both diameters to see the minimum and maximum clearance.").foregroundStyle(.secondary)
        } else {
            let fit = Result {
                if mode == .iso { return try pair.calculate(Dimensions.length(shaft.diameter, unit: unit)) }
                return try ShopShaftFit(shaft: shaft.limits(in: unit, name: "Shaft"), bore: bore.limits(in: unit, name: "Bore"))
            }
            switch fit {
            case .success(let value):
                VStack(alignment: .leading, spacing: 7) {
                    Text(title(value.kind)).font(.headline)
                    Text("Diametral clearance   \(formatted(value.minimumClearance, signed: true)) to \(formatted(value.maximumClearance, signed: true)) \(unit.rawValue)")
                        .font(.title3.weight(.semibold)).foregroundStyle(Color.accentColor)
                    Text("Shaft   \(formatted(value.shaft.minimum)) to \(formatted(value.shaft.maximum)) \(unit.rawValue)     ·     Bore   \(formatted(value.bore.minimum)) to \(formatted(value.bore.maximum)) \(unit.rawValue)")
                        .font(.callout).foregroundStyle(.secondary)
                }
            case .failure(let error):
                Text(error.localizedDescription).foregroundStyle(.red)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Check Shaft Fit").font(.title2.bold())
            CasePicker("Calculation", selection: $mode, label: \.rawValue).pickerStyle(.segmented).labelsHidden()
            if mode == .iso {
                Text("Selected H7 fits for nominal diameters through 120 mm. Check your drawing requirements before use.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    TextField("Nominal Ø (\(unit.rawValue))", text: $shaft.diameter).textFieldStyle(.roundedBorder)
                    CasePicker("Fit", selection: $pair, label: \.rawValue).fixedSize()
                }
            } else {
                Text("Enter signed deviations in \(unit.rawValue), including the minus sign for values below nominal. Blank deviations count as zero.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if mode == .stack { stackFields } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow { Text("Part"); Text("Nominal Ø"); Text("Lower deviation"); Text("Upper deviation") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        row("Shaft", input: $shaft)
                        row("Bore", input: $bore)
                    }.textFieldStyle(.roundedBorder)
                }
            }
            result.frame(maxWidth: .infinity, minHeight: 76, alignment: .leading).padding(12)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(mode == .stack ? "Each dimension can reach either limit independently." : "Negative clearance means interference. This check leaves the drawing unchanged.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.monospacedDigit().padding(20).frame(width: 600)
    }
}

private struct RimCalloutInput {
    typealias Callout = ShopDrawingSettings.RimCallout
    var datum: String
    var control: Callout.Control?
    var magnitude: String
    var relativeTo: String
    var finish: String

    init(_ note: Callout?, unit: LengthUnit) {
        datum = note?.datum ?? ""
        control = note?.control
        relativeTo = note?.relativeTo ?? ""
        magnitude = note?.toleranceMM.map { Dimensions.formatMeasurement($0 / unit.multiplier, fractionDigits: 12, grouped: false) } ?? ""
        finish = note?.raMicrometers.map { Dimensions.formatMeasurement($0, fractionDigits: 9, grouped: false) } ?? ""
    }

    func resolved(unit: LengthUnit) throws -> Callout? {
        let datum = datum.trimmingCharacters(in: .whitespaces).uppercased()
        let relative = relativeTo.trimmingCharacters(in: .whitespaces).uppercased()
        guard !datum.isEmpty || control != nil || !finish.isEmpty else { return nil }
        let ra = finish.trimmingCharacters(in: .whitespaces)
        let micrometers = Double(ra.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
        guard ra.isEmpty || micrometers != nil else { throw ShopDrawingError.message("Enter the Ra value as a number in µm.") }
        return try Callout(datum: datum.isEmpty ? nil : datum, control: control,
                           toleranceMM: control == nil ? nil : Dimensions.length(magnitude, unit: unit),
                           relativeTo: control == .circularRunout && !relative.isEmpty ? relative : nil,
                           raMicrometers: micrometers)
    }
}

private struct ShopDrawingTurningEditor: View {
    typealias Callout = ShopDrawingSettings.RimCallout
    @State private var notes: [String: RimCalloutInput] = [:]
    @State private var geometric = false
    typealias Fields = ShopDrawingToleranceInput.Fields
    typealias Tolerances = [String: ShopDrawingSettings.DimensionTolerance]

    @Environment(\.dismiss) private var dismiss
    @State private var edits: [String: Fields] = [:]
    @State private var removeMissing = false
    let schedule: ShopTurningSchedule
    let unit: LengthUnit
    let initial: Tolerances
    let callouts: [String: Callout]
    let onApply: (Tolerances, [String: Callout]) -> Void

    private var missing: Set<String> { Set(initial.keys).union(callouts.keys).subtracting(schedule.references) }

    private func resolved() throws -> (Tolerances, [String: Callout]) {
        var result = initial, updated = callouts
        if removeMissing {
            for key in missing { result[key] = nil; updated[key] = nil }
        }
        for (key, fields) in notes {
            updated[key] = try fields.resolved(unit: unit)
        }
        for (key, fields) in edits {
            result[key] = try fields.resolved(in: unit, original: initial[key], preserving: initial[key])
        }
        try schedule.validate(result, callouts: updated)
        return (result, updated)
    }

    private func calloutBinding(_ key: String) -> Binding<RimCalloutInput> {
        Binding(get: { notes[key] ?? RimCalloutInput(callouts[key], unit: unit) }, set: { notes[key] = $0 })
    }

    @ViewBuilder private func noteFields(_ key: String, label: String) -> some View {
        let fields = calloutBinding(key)
        TextField("—", text: fields.datum).accessibilityLabel("\(label) datum")
        Picker("\(label) geometric control", selection: fields.control) {
            Text("None").tag(Callout.Control?.none)
            Text("Circularity").tag(Optional(Callout.Control.circularity))
            Text("Circular runout").tag(Optional(Callout.Control.circularRunout))
        }.labelsHidden()
        TextField("—", text: fields.magnitude).disabled(fields.wrappedValue.control == nil)
            .accessibilityLabel("\(label) geometric tolerance")
        TextField("—", text: fields.relativeTo).disabled(fields.wrappedValue.control != .circularRunout)
            .accessibilityLabel("\(label) reference datum")
        TextField("—", text: fields.finish).accessibilityLabel("\(label) surface finish Ra in micrometers")
    }

    private func field(_ reference: String, key: WritableKeyPath<Fields, String>, label: String) -> some View {
        let binding = Binding<String>(
            get: { (edits[reference] ?? Fields(initial[reference], unit: unit))[keyPath: key] },
            set: {
                var value = edits[reference] ?? Fields(initial[reference], unit: unit)
                value[keyPath: key] = $0
                edits[reference] = value
            })
        return TextField("0", text: binding).textFieldStyle(.roundedBorder)
            .accessibilityLabel(label).monospacedDigit()
    }

    var body: some View {
        let validation = Result { try resolved() }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Rim Callouts").font(.title2.bold())
                Spacer()
                Picker("Annotation", selection: $geometric) {
                    Text("Diameter Limits").tag(false)
                    Text("Datums, GD&T & Finish").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Text(geometric
                 ? "Use letters A–Z for datums. Runout references another datum. Enter control tolerances in \(unit.rawValue) and surface roughness Ra in µm."
                 : "Enter positive deviations in \(unit.rawValue). One blank means zero. Clear both fields to remove a tolerance.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let columns = [GridItem(.fixed(55)), GridItem(.fixed(80)), GridItem(.fixed(90))] + (geometric
                ? [GridItem(.fixed(55)), GridItem(.fixed(150)), GridItem(.flexible()), GridItem(.fixed(50)), GridItem(.flexible())]
                : [GridItem(.flexible()), GridItem(.flexible())])
                LazyVGrid(columns: columns, alignment: .leading) {
                    Text("Station"); Text("World \(schedule.axis.rawValue.uppercased())"); Text("Diameter")
                    if geometric { Text("Datum"); Text("Control"); Text("Tolerance"); Text("Ref."); Text("Ra (µm)") }
                    else { Text("Upper (+)"); Text("Lower (−)") }
                }.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                    ForEach(schedule.stations.indices, id: \.self) { index in
                        let station = schedule.stations[index]
                        ForEach(station.rims.indices, id: \.self) { row in
                            let rim = station.rims[row]
                            let name = "S\(index + 1)"
                            let diameter = "Ø" + Dimensions.format(rim.diameter, unit: unit)
                            Text(name).bold().foregroundStyle(.secondary)
                            Text(Dimensions.format(station.coordinate, unit: unit))
                            Text(diameter)
                            if let key = rim.reference {
                                if geometric {
                                    noteFields(key, label: "\(name) \(diameter)")
                                } else {
                                    field(key, key: \.upper, label: "\(name) \(diameter) upper tolerance")
                                    field(key, key: \.lower, label: "\(name) \(diameter) lower tolerance")
                                }
                            } else {
                                ForEach(0..<(geometric ? 5 : 2), id: \.self) { _ in Text("—") }
                            }
                        }
                    }
                }.monospacedDigit()
            }
            if !missing.isEmpty {
                Toggle("Remove callouts for unavailable rims (\(missing.count))", isOn: $removeMissing)
            }
            if case .failure(let error) = validation {
                Text(error.localizedDescription).foregroundStyle(.red).font(.callout)
            }
            ModalActionFooter(confirmDisabled: (try? validation.get()) == nil, prominent: false,
                              onCancel: { dismiss() }, onConfirm: {
                if let values = try? validation.get() { onApply(values.0, values.1); dismiss() }
            })
        }
        .padding(20)
        .frame(width: 795, height: 490)
    }
}

private struct ShopDrawingToleranceEditor: View {
    typealias Axis = ShopDrawingSettings.SectionAxis
    typealias Tolerances = ShopDrawingSettings.OverallTolerances

    @Environment(\.dismiss) private var dismiss
    @State private var input: ShopDrawingToleranceInput
    let tolerances: Tolerances
    let bounds: SolidProperties?
    let onApply: (Tolerances) -> Void

    init(tolerances: Tolerances, bounds: SolidProperties?, unit: LengthUnit, onApply: @escaping (Tolerances) -> Void) {
        self.tolerances = tolerances; self.bounds = bounds; self.onApply = onApply
        _input = State(initialValue: ShopDrawingToleranceInput(tolerances, unit: unit))
    }

    var body: some View {
        let validation = Result { try input.applying(to: tolerances) }
        VStack(alignment: .leading, spacing: 14) {
            Text("Overall Tolerances").font(.title2.bold())
            Text("Enter positive deviations in \(input.unit.rawValue). One blank means zero. Leave both blank to omit the tolerance.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow { Text("Axis"); Text("Nominal"); Text("Upper (+)"); Text("Lower (−)") }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(Axis.allCases, id: \.self) { axis in
                    let title = axis.rawValue.uppercased()
                    let nominal = bounds.map { Dimensions.format($0.maximum[axis.index] - $0.minimum[axis.index], unit: input.unit) }
                    GridRow {
                        Text(title).fontWeight(.medium)
                        Text(nominal ?? "Unavailable").monospacedDigit()
                        toleranceField("\(title) upper tolerance", axis: axis, field: \.upper)
                        toleranceField("\(title) lower tolerance", axis: axis, field: \.lower)
                    }
                }
            }.textFieldStyle(.roundedBorder)
            if case .failure(let error) = validation { ValidationBanner(message: error.localizedDescription) }
            ModalActionFooter(confirmDisabled: bounds == nil || (try? validation.get()) == nil,
                              onCancel: { dismiss() }, onConfirm: {
                if let accepted = try? validation.get(), bounds != nil { onApply(accepted); dismiss() }
            })
        }
        .padding(20).frame(width: 510)
    }

    private func toleranceField(_ title: String, axis: Axis, field: WritableKeyPath<ShopDrawingToleranceInput.Fields, String>) -> some View {
        TextField(title, text: Binding(get: { input[axis][keyPath: field] }, set: { input[axis][keyPath: field] = $0 }))
            .labelsHidden().monospacedDigit()
    }
}

private struct ShopDrawingTitleBlockEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var partNumber: String
    @State private var drawingRevision: String
    @State private var material: String
    let onApply: (ShopDrawingSettings.TitleBlock) -> Void

    init(titleBlock: ShopDrawingSettings.TitleBlock, onApply: @escaping (ShopDrawingSettings.TitleBlock) -> Void) {
        _partNumber = State(initialValue: titleBlock.partNumber)
        _drawingRevision = State(initialValue: titleBlock.drawingRevision)
        _material = State(initialValue: titleBlock.material)
        self.onApply = onApply
    }

    var body: some View {
        let validation = Result {
            try ShopDrawingSettings.TitleBlock(partNumber: partNumber, drawingRevision: drawingRevision, material: material)
        }
        VStack(alignment: .leading, spacing: 14) {
            Text("Title Block").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow { Text("Part Number"); TextField("Part Number", text: $partNumber).labelsHidden() }
                GridRow { Text("Drawing Revision"); TextField("Drawing Revision", text: $drawingRevision).labelsHidden() }
                GridRow { Text("Material"); TextField("Material", text: $material).labelsHidden() }
            }.textFieldStyle(.roundedBorder)
            if case .failure(let error) = validation { ValidationBanner(message: error.localizedDescription) }
            ModalActionFooter(confirmDisabled: (try? validation.get()) == nil,
                              onCancel: { dismiss() }, onConfirm: {
                if case .success(let titleBlock) = validation { onApply(titleBlock); dismiss() }
            })
        }
        .padding(20).frame(width: 480)
    }
}

struct ShopDrawingPreview: View {
    let document: PDFDocument
    var targetSheet: Binding<Int?> = .constant(nil)
    @StateObject private var viewport = ShopDrawingPreviewViewport()

    var body: some View {
        let magnification = Double(viewport.reading.scale).formatted(.percent.precision(.fractionLength(0)))
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if document.pageCount > 1 {
                    Button("Previous sheet", systemImage: "chevron.left") { viewport.changePage(by: -1) }
                        .labelStyle(.iconOnly).disabled(viewport.reading.page == 0)
                    Text("Sheet \(viewport.reading.page + 1) of \(document.pageCount)").monospacedDigit()
                    Button("Next sheet", systemImage: "chevron.right") { viewport.changePage(by: 1) }
                        .labelStyle(.iconOnly).disabled(viewport.reading.page + 1 >= document.pageCount)
                }
                Spacer(minLength: 0)
                Text("Preview zoom").foregroundStyle(.secondary)
                Button("Zoom Out", systemImage: "minus.magnifyingglass", action: viewport.zoomOut)
                    .labelStyle(.iconOnly).help("Zoom Out in the drawing preview").disabled(!viewport.reading.canZoomOut)
                Text(magnification).monospacedDigit().frame(minWidth: 44)
                    .accessibilityLabel("Preview magnification").accessibilityValue(magnification)
                Button("Zoom In", systemImage: "plus.magnifyingglass", action: viewport.zoomIn)
                    .labelStyle(.iconOnly).help("Zoom In in the drawing preview").disabled(!viewport.reading.canZoomIn)
                Button("Fit Page", action: viewport.fitPage)
                    .help("Fit the whole sheet in the drawing preview").disabled(viewport.reading.fitsPage)
            }.controlSize(.small).font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            ShopDrawingPDFView(document: document, viewport: viewport)
                .onChange(of: targetSheet.wrappedValue, initial: true) { _, sheet in
                    guard let sheet, let page = document.page(at: sheet - 1) else { return }
                    viewport.show(document)
                    viewport.view.go(to: page)
                    targetSheet.wrappedValue = nil
                }
        }
    }
}

private struct ShopDrawingPDFView: NSViewRepresentable {
    let document: PDFDocument
    let viewport: ShopDrawingPreviewViewport

    func makeNSView(context: Context) -> PDFView { viewport.view }

    func updateNSView(_ view: PDFView, context: Context) { viewport.show(document) }
}

@MainActor final class ShopDrawingPreviewViewport: ObservableObject {
    struct Reading: Equatable {
        var page = 0
        var scale: CGFloat = 1
        var fitsPage = true
        var canZoomOut = false
        var canZoomIn = false
    }

    let view = PDFView()
    @Published private(set) var reading = Reading()
    private var observation: AnyCancellable?

    init() {
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        view.autoScales = true
        observation = NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: view)
            .merge(with: NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateReading() }
    }

    func show(_ document: PDFDocument) {
        guard view.document !== document else { return }
        let fitsPage = view.autoScales
        let scale = view.scaleFactor
        let page = min(pageIndex, max(0, document.pageCount - 1))
        let previousDestination = fitsPage ? nil : matchingDestination(in: document, page: page)
        view.document = document
        if page > 0, let current = document.page(at: page) { view.go(to: current) }
        view.autoScales = fitsPage
        if !fitsPage {
            view.scaleFactor = scale
            if let previousDestination { view.go(to: previousDestination) }
        }
        // Updating a representable can set the PDF document during a SwiftUI view update.
        Task { [weak self] in self?.updateReading() }
    }

    func zoomIn() { guard view.canZoomIn else { return }; view.autoScales = false; view.zoomIn(nil); updateReading() }
    func zoomOut() { guard view.canZoomOut else { return }; view.autoScales = false; view.zoomOut(nil); updateReading() }
    func fitPage() { view.autoScales = true; updateReading() }

    private var pageIndex: Int {
        guard let document = view.document, let current = view.currentPage else { return 0 }
        let index = document.index(for: current)
        return index == NSNotFound ? 0 : index
    }

    func changePage(by delta: Int) {
        guard let document = view.document, (0..<document.pageCount).contains(pageIndex + delta),
              let page = document.page(at: pageIndex + delta) else { return }
        view.go(to: page)
        updateReading()
    }

    private func matchingDestination(in document: PDFDocument, page: Int) -> PDFDestination? {
        guard let destination = view.currentDestination, let oldPage = destination.page,
              let newPage = document.page(at: page) else { return nil }
        let oldBounds = oldPage.bounds(for: view.displayBox)
        let newBounds = newPage.bounds(for: view.displayBox)
        let point = destination.point
        guard oldBounds.width > 0, oldBounds.height > 0, point.x.isFinite, point.y.isFinite,
              point.x != kPDFDestinationUnspecifiedValue, point.y != kPDFDestinationUnspecifiedValue else { return nil }
        let x = (point.x - oldBounds.minX) / oldBounds.width
        let y = (point.y - oldBounds.minY) / oldBounds.height
        let newPoint = CGPoint(x: newBounds.minX + x * newBounds.width, y: newBounds.minY + y * newBounds.height)
        let result = PDFDestination(page: newPage, at: newPoint)
        result.zoom = kPDFDestinationUnspecifiedValue
        return result
    }

    private func updateReading() {
        let value = Reading(page: pageIndex, scale: view.scaleFactor, fitsPage: view.autoScales,
                            canZoomOut: view.canZoomOut, canZoomIn: view.canZoomIn)
        if value != reading { reading = value }
    }
}
