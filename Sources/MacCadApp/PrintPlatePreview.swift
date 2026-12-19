import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI

struct PrintPlateFields {
    var width = "220", depth = "220", height = "250", margin = "5", gap = "3"
    var rotate = true

    func layout(_ items: [SceneDocument.ExportScope.Body]) throws -> PrintPlate {
        func mm(_ text: String) throws -> Double {
            guard let value = Double(text.trimmingCharacters(in: .whitespaces)) else {
                throw SketchError.invalid("Enter plate dimensions, margin and gap in millimeters.")
            }
            return value
        }
        return try PrintPlate(items.map(\.printingBody), settings: .init(width: mm(width), depth: mm(depth),
            height: mm(height), margin: mm(margin), gap: mm(gap), allowRotation: rotate))
    }
}

struct PrintPlatePreview: View {
    @Binding var fields: PrintPlateFields
    let result: Result<PrintPlate, Error>
    let items: [SceneDocument.ExportScope.Body]
    @CurrentWorkspaceStyle private var style
    @State private var hover: CADID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Build volume · mm").font(.callout.weight(.medium))
                Spacer()
                Toggle("Allow 90° turns", isOn: $fields.rotate).toggleStyle(.checkbox)
            }
            HStack(spacing: 7) {
                field("Width", $fields.width)
                field("Depth", $fields.depth)
                field("Height", $fields.height)
                field("Margin", $fields.margin)
                field("Gap", $fields.gap)
            }
            switch result {
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            case .success(let plate):
                HStack(spacing: 12) {
                    preview(plate).frame(width: 174, height: 128)
                    VStack(alignment: .leading, spacing: 5) {
                        Label("\(items.count) on plate", systemImage: "checkmark.circle.fill")
                            .font(.callout.bold()).foregroundStyle(style.valid)
                        if let hover, let i = items.firstIndex(where: { $0.id == hover }) {
                            let p = plate.placements[i]
                            Text("\(i + 1) · \(items[i].label)").lineLimit(2)
                            Text("\(mm(p.width)) × \(mm(p.depth)) mm · \(p.quarterTurn ? 90 : 0)°")
                            Text("X \(mm(p.x))   Y \(mm(p.y))   Z 0").monospacedDigit()
                        } else {
                            Text("Tallest  \(mm(plate.placements.map(\.height).max() ?? 0)) mm")
                            Text("Rectangular footprints. Point to a part to check its position.")
                                .fixedSize(horizontal: false, vertical: true).foregroundStyle(style.secondary)
                        }
                    }.font(.caption)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9).background(style.ledger, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            TextField(name, text: text).labelsHidden().monospacedDigit().textFieldStyle(.roundedBorder)
        }
    }

    private func mm(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func preview(_ plate: PrintPlate) -> some View {
        GeometryReader { proxy in
            let s = plate.settings
            let k = min(proxy.size.width / s.width, proxy.size.height / s.depth)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(style.paper).overlay(Rectangle().stroke(style.secondary.opacity(0.55)))
                Rectangle().inset(by: k * s.margin)
                    .stroke(style.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 0.6, dash: [3, 2]))
                ForEach(plate.placements.indices, id: \.self) { i in
                    let p = plate.placements[i], item = items[i], rgb = item.displayRGB
                    let color = Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
                    let rect = RoundedRectangle(cornerRadius: min(2, k * min(p.width, p.depth) / 5))
                    rect.fill(color.opacity(0.84))
                        .overlay(rect.strokeBorder(hover == p.body ? style.linear : style.ink.opacity(0.45),
                                                   lineWidth: hover == p.body ? 2 : 0.6))
                        .overlay {
                            if k * min(p.width, p.depth) >= 17 && k * p.width >= 8 * Double(String(i + 1).count) {
                                Text("\(i + 1)").font(.caption.bold()).foregroundStyle(rgb.y > 0.55 ? Color.black : .white)
                            }
                        }
                        .frame(width: k * p.width, height: k * p.depth)
                        .offset(x: k * p.x, y: k * (s.depth - p.y - p.depth))
                        .onHover { active in
                            if active { hover = p.body } else if hover == p.body { hover = nil }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(item.label), X \(mm(p.x)), Y \(mm(p.y)), Z 0 mm")
                }
            }
            .frame(width: k * s.width, height: k * s.depth)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
