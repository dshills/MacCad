import MacCadCore
import SwiftUI

struct SectionOffsetDisplay {
    struct HiddenPrecision {
        let shownOffset: Double
        let description: String
    }

    static let supportedOffsets = -100_000.0...100_000.0

    let text: String
    let hiddenPrecision: HiddenPrecision?

    init(offset: Double, unit: LengthUnit, locale: Locale = .current) {
        text = Dimensions.format(offset, unit: unit, locale: locale)
        guard let shown = try? Dimensions.length(text, unit: unit, locale: locale),
              abs(offset - shown) > 4 * max(offset.ulp, shown.ulp) else {
            hiddenPrecision = nil
            return
        }
        let difference = Dimensions.formatMeasurement(abs(offset - shown) / unit.multiplier,
                                                      fractionDigits: 6, grouped: false, locale: locale)
        let description = offset > shown
            ? "\(difference) \(unit.rawValue) above shown offset"
            : "\(difference) \(unit.rawValue) below shown offset"
        hiddenPrecision = HiddenPrecision(shownOffset: shown, description: description)
    }
}

struct SectionControls: View {
    let section: ViewportSection
    let bounds: [SolidProperties]
    let unit: LengthUnit
    let geometry: ViewportSectionGeometry?
    let error: String?
    let eyeDirection: SIMD3<Float>
    let update: (ViewportSection) -> Void
    let lookAtSection: () -> Void
    @State private var offsetText = ""
    @State private var inputError: String?
    @FocusState private var typingOffset: Bool

    var body: some View {
        let display = SectionOffsetDisplay(offset: section.offset, unit: unit)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Section plane", selection: Binding(get: { section.axis }, set: { select($0) })) {
                    ForEach(ViewportSection.Axis.allCases, id: \.self) { axis in Text(axis.label).tag(axis) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button {
                    var flipped = section
                    flipped.keepPositive.toggle()
                    update(flipped)
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                }
                .accessibilityLabel("Flip Section")
                .help("Show the other side of the section plane")
                Button(action: lookAtSection) {
                    Image(systemName: "viewfinder")
                }
                .accessibilityLabel("Look at Section")
                .help("Look straight at the current section")
            }
            if let extent = section.axis.extent(of: bounds) {
                Slider(value: Binding(get: { min(extent.upperBound, max(extent.lowerBound, section.offset)) },
                                      set: { updateOffset($0) }), in: extent) { Text("Section position") }
                    .labelsHidden()
            }
            LabeledContent("Offset (\(unit.rawValue))") {
                TextField("Section offset", text: $offsetText)
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 100)
                    .focused($typingOffset)
                    .onSubmit(commit)
                    .onExitCommand {
                        offsetText = display.text
                        inputError = nil
                        typingOffset = false
                    }
            }
            if let precision = display.hiddenPrecision {
                HStack(spacing: 6) {
                    Text(precision.description)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Use Shown") { updateOffset(precision.shownOffset) }
                        .help("Set the section plane to the displayed offset")
                        .disabled(!SectionOffsetDisplay.supportedOffsets.contains(precision.shownOffset))
                }
            }
            Divider()
            if let inputError = inputError ?? error {
                Label(inputError, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else if let geometry {
                let area = geometry.surfaces.reduce(0.0) { $0 + $1.area } / pow(unit.multiplier, 2)
                if geometry.surfaces.isEmpty {
                    Text("No material at this plane").foregroundStyle(.secondary)
                } else {
                    LabeledContent(geometry.surfaces.count == 1 ? "Section area" : "Section area (sum)",
                                   value: "\(Dimensions.formatMeasurement(area, fractionDigits: 6)) \(unit.rawValue)²")
                        .monospacedDigit()
                }
            } else {
                Text("Calculating section…").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(10)
        .frame(width: 243)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .onChange(of: section.offset, initial: true) { _, value in
            if !typingOffset { offsetText = Dimensions.format(value, unit: unit) }
        }
        .onChange(of: unit) { _, value in
            offsetText = Dimensions.format(section.offset, unit: value)
            inputError = nil
        }
    }

    private func select(_ axis: ViewportSection.Axis) {
        guard let extent = axis.extent(of: bounds) else { return }
        inputError = nil
        typingOffset = false
        let midpoint = (extent.lowerBound + extent.upperBound) / 2
        offsetText = Dimensions.format(midpoint, unit: unit)
        update(ViewportSection(axis: axis, offset: midpoint, keepPositive: eyeDirection[axis.rawValue] <= 0))
    }

    private func updateOffset(_ offset: Double) {
        var changed = section
        changed.offset = offset
        inputError = nil
        offsetText = Dimensions.format(offset, unit: unit)
        update(changed)
    }

    private func commit() {
        if offsetText == Dimensions.format(section.offset, unit: unit) { inputError = nil; return }
        do {
            let offset = try Dimensions.length(offsetText, unit: unit)
            guard SectionOffsetDisplay.supportedOffsets.contains(offset) else {
                inputError = "Enter an offset within ±100,000 mm."
                return
            }
            updateOffset(offset)
        } catch {
            inputError = error.localizedDescription
        }
    }
}
