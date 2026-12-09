import AppKit
import SwiftUI

@MainActor
func performDimensionDetentFeedback() {
    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
}

struct DimensionDrag {
    static let detent: CGFloat = 6
    let gesture = UUID()
    private var value: Double
    private var consumed: CGFloat = 0

    init(value: Double) {
        self.value = value
    }

    mutating func update(distance: CGFloat, step: Double, bounds: ClosedRange<Double>, integral: Bool,
                         modifiers: NSEvent.ModifierFlags) -> Double? {
        let moves = ((distance - consumed) / Self.detent).rounded(.towardZero)
        guard moves != 0 else { return nil }
        consumed += moves * Self.detent
        let multiplier = !integral && modifiers.contains(.option) ? 0.1 : modifiers.contains(.shift) ? 5.0 : 1.0
        let next = min(bounds.upperBound, max(bounds.lowerBound, value + Double(moves) * step * multiplier))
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
    let change: (Double, UUID?) -> Void
    @State private var active: DimensionDrag?

    var body: some View {
        HStack(spacing: 5) {
            if let displayValue {
                Text(displayValue).font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1)
            }
            Image(systemName: "arrow.left.and.right").font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
        }
            .foregroundStyle(color)
            .padding(.horizontal, displayValue == nil ? 0 : 6)
            .frame(width: displayValue == nil ? 22 : nil, height: 21)
            .background(color.opacity(active == nil ? 0.09 : 0.24), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .help(helpText)
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { update(distance: $0.translation.width) }
                .onEnded { end in
                    update(distance: end.translation.width)
                    active = nil
                }
                .exclusively(before: TapGesture().onEnded { activate?() }))
            .accessibilityElement()
            .accessibilityLabel(displayValue == nil ? "Adjust \(label.lowercased())" : label)
            .accessibilityValue(displayValue ?? "")
            .accessibilityAddTraits(activate == nil ? [] : .isButton)
            .accessibilityAction { activate?() }
            .accessibilityAdjustableAction { direction in
                guard canScrub else { return }
                let next: Double
                switch direction {
                case .increment: next = clamp(value + step)
                case .decrement: next = clamp(value - step)
                @unknown default: return
                }
                if next != value { change(next, nil) }
            }
    }

    private var helpText: String {
        let click = activate == nil ? "" : "Click to edit the expression. "
        guard canScrub else { return "Click to edit the expression." }
        let drag = displayValue == nil ? "Drag to adjust \(label.lowercased()). " : "Drag to adjust. "
        let modifiers = integral ? "Shift makes coarse steps." : "Option makes fine steps and Shift makes coarse steps."
        return click + drag + modifiers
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

    private func clamp(_ proposed: Double) -> Double {
        min(bounds.upperBound, max(bounds.lowerBound, proposed))
    }
}
