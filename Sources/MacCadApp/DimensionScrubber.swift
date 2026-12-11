import AppKit
import SwiftUI

@MainActor
func performDimensionDetentFeedback() {
    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
}

struct DimensionDrag {
    static let detent: CGFloat = 6
    let gesture = UUID()
    private let startingValue: Double
    private var value: Double
    private var consumed: CGFloat = 0
    // Count tenths of a step so fine, regular, and coarse movements can reverse exactly.
    private var adjustment: Double = 0

    init(value: Double) {
        startingValue = value
        self.value = value
    }

    static func scrubHelp(for target: String? = nil, integral: Bool) -> String {
        let action = target.map { "Drag to adjust \($0.lowercased())." } ?? "Drag to adjust."
        return integral ? "\(action) Shift makes coarse steps."
            : "\(action) Option makes fine steps and Shift makes coarse steps."
    }

    mutating func update(distance: CGFloat, step: Double, bounds: ClosedRange<Double>, integral: Bool,
                         modifiers: NSEvent.ModifierFlags) -> Double? {
        let moves = ((distance - consumed) / Self.detent).rounded(.towardZero)
        guard moves != 0 else { return nil }
        consumed += moves * Self.detent
        let tenthsPerDetent = !integral && modifiers.contains(.option) ? 1.0 : modifiers.contains(.shift) ? 50.0 : 10.0
        adjustment += Double(moves) * tenthsPerDetent
        // Keep overshoot in the gesture, while previewing only values within the field's limits.
        let requested = startingValue + (adjustment / 10) * step
        let next = min(bounds.upperBound, max(bounds.lowerBound, requested))
        guard next != value else { return nil }
        value = next
        return next
    }
}

struct DimensionScrubber: View {
    let label: String
    let value: Double
    let step: Double
    let bounds: ClosedRange<Double>
    let color: Color
    var integral = false
    var displayValue: String?
    var canScrub = true
    var activate: (() -> Void)?
    var endScrub: (() -> Void)?
    let change: (Double, UUID?) -> Void
    @State private var active: DimensionDrag?

    var body: some View {
        HStack(spacing: 5) {
            if let displayValue {
                Text(displayValue).font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
            }
            Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
        }
        .foregroundStyle(color)
        .padding(.horizontal, displayValue == nil ? 0 : 6)
        .frame(width: displayValue == nil ? 22 : nil, height: 21)
        .background(color.opacity(active == nil ? 0.09 : 0.24), in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .help(helpText)
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { update(distance: $0.translation.width) }
            .onEnded {
                update(distance: $0.translation.width); active = nil
                endScrub?()
            }
            .exclusively(before: TapGesture().onEnded { activate?() }))
        .accessibilityElement()
        .accessibilityLabel(displayValue == nil ? "Adjust \(label.lowercased())" : label)
        .accessibilityValue(displayValue ?? "")
        .accessibilityAddTraits(activate == nil ? [] : .isButton)
        .accessibilityAction { activate?() }
        .accessibilityAdjustableAction { direction in
            guard canScrub else { return }
            let delta: Double = switch direction {
            case .increment: step
            case .decrement: -step
            @unknown default: 0
            }
            let next = min(bounds.upperBound, max(bounds.lowerBound, value + delta))
            if next != value { change(next, nil); endScrub?() }
        }
    }

    private var helpText: String {
        guard canScrub else { return "Click to edit the expression." }
        let click = activate == nil ? "" : "Click to edit the expression. "
        return click + DimensionDrag.scrubHelp(for: displayValue == nil ? label : nil, integral: integral)
    }

    private func update(distance: CGFloat) {
        guard canScrub else { return }
        var drag = active ?? DimensionDrag(value: value)
        if let next = drag.update(distance: distance, step: step, bounds: bounds, integral: integral,
                                  modifiers: NSEvent.modifierFlags) {
            performDimensionDetentFeedback()
            change(next, drag.gesture)
        }
        active = drag
    }
}
