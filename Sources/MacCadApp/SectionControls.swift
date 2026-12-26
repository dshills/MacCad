import MacCadCore
import MacCadSketch
import SwiftUI

struct SectionOffsetDisplay {
    struct HiddenPrecision { let shownOffset: Double; let description: String }
    let text: String, hiddenPrecision: HiddenPrecision?

    init(offset: Double, unit: LengthUnit, locale: Locale = .current) {
        text = Dimensions.format(offset, unit: unit, locale: locale)
        // Midpoints of nearly symmetric bounds can differ from zero after
        // cancellation. Suppress only display noise, never round the cut itself.
        guard let shown = try? Dimensions.length(text, unit: unit, locale: locale),
              abs(offset - shown) > max(1e-12, 4 * max(offset.ulp, shown.ulp)) else { hiddenPrecision = nil; return }
        let delta = unit.formatLength(abs(offset - shown), grouped: false, locale: locale)
        hiddenPrecision = HiddenPrecision(shownOffset: shown, description: "\(delta) \(offset > shown ? "above" : "below") shown offset")
    }
}

struct SectionControls: View {
    let section: ViewportSection, bounds: [SolidProperties], unit: LengthUnit
    let geometry: ViewportSectionGeometry?, error: String?, bodyNames: BodyDisplayNames
    let focusedBody: CADID?, eyeDirection: SIMD3<Float>
    let canAlignToFace: Bool, isAligningToFace: Bool
    let alignToFace: () -> Void, update: (ViewportSection) -> Void
    let lookAtSection: () -> Void, focusCut: (CADID?) -> Void, fitCut: () -> Void
    @Binding var marksCentroid: Bool
    @Binding var marksAxes: Bool
    var docked = false
    @State private var offsetText = ""
    @State private var inputError: String?
    @State private var showsBodyAreas = false
    @State private var showsCentroid = false
    @State private var showsMoments = false
    @FocusState private var typingOffset: Bool

    private var supportedOffsets: ClosedRange<Double> { section.axis == nil ? -350_000...350_000 : -100_000...100_000 }

    var body: some View {
        let display = SectionOffsetDisplay(offset: section.offset, unit: unit)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Section plane", selection: Binding(get: { section.axis }, set: { if let axis = $0 { select(axis) } })) {
                    ForEach(ViewportSection.Axis.allCases, id: \.self) { Text($0.label).tag($0 as ViewportSection.Axis?) }
                    if section.axis == nil { Text("Face").tag(nil as ViewportSection.Axis?) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Button {
                    var flipped = section; flipped.keepPositive.toggle(); update(flipped)
                } label: { Image(systemName: "arrow.left.arrow.right") }
                .accessibilityLabel("Flip Section").help("Show the other side of the section plane")
                Button(action: lookAtSection) { Image(systemName: "viewfinder") }
                    .accessibilityLabel("Look at Section").help("Look straight at the current section")
            }
            HStack {
                Button("Align to Selected Face", systemImage: "square.on.square", action: alignToFace)
                    .disabled(!canAlignToFace || isAligningToFace)
                    .help("Select one visible planar face to align the section")
                if isAligningToFace { ProgressView().controlSize(.mini) }
            }
            if let extent = section.extent(of: bounds) {
                Slider(value: Binding(get: { min(extent.upperBound, max(extent.lowerBound, section.offset)) },
                                      set: { updateOffset($0) }), in: extent) { Text("Section position") }
                    .labelsHidden()
            }
            LabeledContent(section.axis == nil ? "Depth from face (\(unit.rawValue))" : "Offset (\(unit.rawValue))") {
                TextField("Section offset", text: $offsetText)
                    .labelsHidden().font(.system(.body, design: .monospaced)).frame(width: 100)
                    .focused($typingOffset)
                    .help(section.axis == nil ? "Positive depth moves the plane into the selected face" : "Distance from the world origin")
                    .onSubmit(commit)
                    .onExitCommand { offsetText = display.text; inputError = nil; typingOffset = false }
            }
            if let precision = display.hiddenPrecision {
                HStack(spacing: 6) {
                    Text(precision.description).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Use Shown") { updateOffset(precision.shownOffset) }
                        .help("Set the section plane to the displayed offset")
                        .disabled(!supportedOffsets.contains(precision.shownOffset))
                }
            }
            Divider()
            if let message = inputError ?? error {
                ValidationBanner(message: message)
            } else if let geometry {
                if geometry.surfaces.isEmpty {
                    Text("No material at this plane").foregroundStyle(.secondary)
                } else {
                    let multiple = geometry.surfaces.count > 1
                    let totals = geometry.surfaces.reduce(into: SectionTotals()) { $0.include($1.surface) }
                    sectionMetric(multiple ? "Section area (sum)" : "Section area", value: unit.formatArea(totals.area))
                    sectionMetric(multiple ? "Perimeter (sum)" : "Perimeter",
                                  value: totals.perimeter.map { unit.formatLength($0) } ?? "Unavailable")
                        .help("Cut boundary length including holes, summed across the bodies in this section.")
                    if let center = totals.centroid { centroidReadout(center, surfaces: geometry.surfaces) }
                    momentReadout(totals, surfaces: geometry.surfaces)
                    bodyAreas(geometry.surfaces)
                }
            } else {
                Text("Calculating section…").foregroundStyle(.secondary)
            }
        }
        .font(docked ? .callout : .caption).padding(10)
        .frame(width: docked ? nil : 243)
        .frame(maxWidth: docked ? .infinity : nil, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .onChange(of: section.offset, initial: true) { _, value in if !typingOffset { offsetText = Dimensions.format(value, unit: unit) } }
        .onChange(of: section.plane) { offsetText = Dimensions.format(section.offset, unit: unit); typingOffset = false; inputError = nil }
        .onChange(of: unit) { _, value in offsetText = Dimensions.format(section.offset, unit: value); inputError = nil }
    }

    private func sectionMetric(_ name: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(name); Spacer(minLength: 0)
            Text(value).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(value)
    }

    @ViewBuilder private func cutScopeLabel(for selected: ViewportSectionGeometry.Slice?,
                                            surfaces: [ViewportSectionGeometry.Slice], fallback: String) -> some View {
        if surfaces.count > 1 {
            Text(selected.map { bodyNames.label(for: $0.body.bodyId) } ?? fallback).foregroundStyle(.secondary).lineLimit(2)
        }
    }

    private func centroidReadout(_ overall: SIMD3<Double>, surfaces: [ViewportSectionGeometry.Slice]) -> some View {
        let selected = surfaces.first { $0.body.bodyId == focusedBody }, center = selected?.surface.centroid ?? overall
        return DisclosureGroup("Area centroid", isExpanded: $showsCentroid) {
            cutScopeLabel(for: selected, surfaces: surfaces, fallback: "All cuts · area weighted")
            sectionMetric("World X", value: unit.formatLength(center.x))
            sectionMetric("World Y", value: unit.formatLength(center.y))
            sectionMetric("World Z", value: unit.formatLength(center.z))
            Toggle("Mark in view and PNG", isOn: $marksCentroid).toggleStyle(.checkbox)
                .help("Show this center on the cut and include the marker in viewport PNG exports.")
        }
        .help("Center of the cut material. Select a body under Body areas to inspect its own centroid.")
    }

    private func momentReadout(_ totals: SectionTotals, surfaces: [ViewportSectionGeometry.Slice]) -> some View {
        let selected = surfaces.first { $0.body.bodyId == focusedBody }
        let moments = selected == nil ? totals.moments : selected?.surface.moments
        return DisclosureGroup("Second moments of area", isExpanded: $showsMoments) {
            cutScopeLabel(for: selected, surfaces: surfaces, fallback: "All cuts · common centroid")
            if let moments {
                sectionMetric("Minimum", value: unit.formatAreaMoment(moments.minimum))
                sectionMetric("Maximum", value: unit.formatAreaMoment(moments.maximum))
                sectionMetric("Polar", value: unit.formatAreaMoment(moments.polar))
                if moments.principalAxes != nil || marksAxes {
                    Toggle("Show principal axes", isOn: $marksAxes).toggleStyle(.checkbox)
                        .help("Show the axes in the viewport and PNG. Look at Section to see them face-on.")
                }
                if moments.principalAxes == nil { Text("Equal moments · no unique axes").foregroundStyle(.secondary) }
                else if marksAxes { Text("Minimum · solid cyan\nMaximum · dashed gold").foregroundStyle(.secondary) }
            } else { Text("Unavailable for this cut").foregroundStyle(.secondary) }
        }
        .help("Principal moments about axes through the area centroid. Polar is their sum. Select a body below to isolate its cut.")
    }

    private func bodyAreas(_ surfaces: [ViewportSectionGeometry.Slice]) -> some View {
        DisclosureGroup("Body areas", isExpanded: $showsBodyAreas) {
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(surfaces, id: \.body) { slice in
                        let id = slice.body.bodyId, selected = focusedBody == id
                        Button { focusCut(selected ? nil : id) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: selected ? "scope" : "circle").foregroundStyle(selected ? .primary : .secondary)
                                Text(bodyNames.label(for: id)).lineLimit(1)
                                Spacer(minLength: 0)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(unit.formatArea(slice.area)).accessibilityLabel("Area \(unit.formatArea(slice.area))")
                                    let length = slice.surface.perimeter.map { unit.formatLength($0) } ?? "Unavailable"
                                    Text(length).foregroundStyle(.secondary).accessibilityLabel("Perimeter \(length)")
                                }
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).layoutPriority(1)
                            }
                            .padding(.horizontal, 5).padding(.vertical, 3)
                            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            .frame(maxHeight: 116)
            if focusedBody != nil {
                Button("Look at Cut", systemImage: "viewfinder", action: fitCut)
                    .help("Face the section and frame this body's cut")
            }
        }
    }

    private func select(_ axis: ViewportSection.Axis) {
        guard let extent = axis.extent(of: bounds) else { return }
        inputError = nil; typingOffset = false
        let midpoint = (extent.lowerBound + extent.upperBound) / 2
        offsetText = Dimensions.format(midpoint, unit: unit)
        update(ViewportSection(axis: axis, offset: midpoint, keepPositive: eyeDirection[axis.rawValue] <= 0))
    }

    private func updateOffset(_ offset: Double) {
        var changed = section; changed.offset = offset
        inputError = nil; offsetText = Dimensions.format(offset, unit: unit); update(changed)
    }

    private func commit() {
        if offsetText == Dimensions.format(section.offset, unit: unit) { inputError = nil; return }
        do {
            let offset = try Dimensions.length(offsetText, unit: unit)
            guard supportedOffsets.contains(offset) else {
                inputError = section.axis == nil ? "Enter a depth within ±350,000 mm." : "Enter an offset within ±100,000 mm."
                return
            }
            updateOffset(offset)
        } catch { inputError = error.localizedDescription }
    }
}
