import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI

enum SolidOperationTool: CaseIterable {
    case extrude, fillet, chamfer

    var kind: ModelCommand.Kind {
        switch self {
        case .extrude: .extrude
        case .fillet: .fillet
        case .chamfer: .chamfer
        }
    }

    var symbol: String {
        switch self {
        case .extrude: "shippingbox"
        case .fillet: "capsule"
        case .chamfer: "diamond"
        }
    }

    var dragHint: String {
        self == .extrude ? "Drag onto a closed sketch region" : "Drag onto a sharp solid edge"
    }
}

struct SolidOperationDrop {
    static let pasteboardType = NSPasteboard.PasteboardType("org.maccad.model-tool")

    struct Source: Equatable {
        let tool: SolidOperationTool
        let documentInstance: ObjectIdentifier
        let generation: UUID
        let revision: UInt64
    }

    enum Target: Equatable {
        case region(sketch: CADID, boundary: SketchRegionReference)
        case edge(body: BodyVersion, key: String)
    }

    struct Profile {
        let sketch: CADID
        let name: String
        let frame: SketchFrame
        let regions: [SketchRegion]
    }

    struct Hit {
        let target: Target
        let description: String
        let point: CGPoint
        var outline: [[CGPoint]] = []
    }

    @MainActor final class Indicator: ObservableObject {
        struct Value {
            let tool: SolidOperationTool
            let hit: Hit
        }

        @Published private(set) var value: Value?

        func update(tool: SolidOperationTool, hit: Hit) {
            value = Value(tool: tool, hit: hit)
        }

        func clear() {
            if value != nil { value = nil }
        }
    }
}

struct SolidOperationToolButton: NSViewRepresentable {
    let tool: SolidOperationTool
    let document: SceneDocument

    var showsTitle = true

    func makeNSView(context: Context) -> SolidOperationDragButton {
        let button = SolidOperationDragButton(frame: .zero)
        button.bezelStyle = .push
        button.controlSize = .small
        button.setButtonType(.momentaryPushIn)
        button.target = button
        button.action = #selector(SolidOperationDragButton.openCommand)
        button.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.kind.rawValue)
        button.toolTip = "\(tool.kind.rawValue) · \(tool.dragHint)"
        button.setAccessibilityLabel(tool.kind.rawValue)
        return button
    }

    func updateNSView(_ button: SolidOperationDragButton, context: Context) {
        button.imagePosition = showsTitle ? .imageLeading : .imageOnly
        button.title = showsTitle ? tool.kind.rawValue : ""
        button.controlSize = context.environment.controlSize == .regular ? .regular : .small
        button.tool = tool
        button.document = document
        button.isEnabled = document.canBegin(tool.kind)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SolidOperationDragButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

@MainActor final class SolidOperationDragButton: NSButton, NSDraggingSource {
    var tool: SolidOperationTool = .extrude
    weak var document: SceneDocument?
    private(set) var operationSource: SolidOperationDrop.Source?
    private var press: CGPoint?

    @objc func openCommand() { document?.beginCommand(tool.kind) }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        press = event.locationInWindow
        highlight(true)
    }

    override func mouseUp(with event: NSEvent) {
        let click = press != nil && isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
        releasePress()
        if click { performClick(nil) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let point = event.locationInWindow
        guard hypot(point.x - press.x, point.y - press.y) >= 6 else { return }
        releasePress()
        guard isEnabled, let source = document?.solidOperationSource(for: tool) else { return }
        let item = NSPasteboardItem()
        item.setString(tool.kind.rawValue, forType: SolidOperationDrop.pasteboardType)
        let drag = NSDraggingItem(pasteboardWriter: item)
        let image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.kind.rawValue)
        let local = convert(point, from: nil)
        drag.setDraggingFrame(CGRect(x: local.x - 11, y: local.y - 11, width: 22, height: 22), contents: image)
        operationSource = source
        beginDraggingSession(with: [drag], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
    }

    private func releasePress() {
        press = nil
        highlight(false)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        operationSource = nil
        document?.solidOperationDropIndicator.clear()
    }
}

struct SolidOperationDropOverlay: View {
    @ObservedObject var indicator: SolidOperationDrop.Indicator

    var body: some View {
        if let value = indicator.value {
            GeometryReader { geometry in
                let hit = value.hit
                ZStack(alignment: .topLeading) {
                    Path { path in
                        for boundary in hit.outline where boundary.count >= 3 {
                            path.addLines(boundary)
                            path.closeSubpath()
                        }
                    }
                    .fill(Color.accentColor.opacity(0.17), style: FillStyle(eoFill: true))
                    Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 16, height: 16).position(hit.point)
                    Label("\(value.tool.kind.rawValue) · \(hit.description)", systemImage: "checkmark.circle")
                        .font(.caption.weight(.semibold)).padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.regularMaterial, in: Capsule())
                        .fixedSize()
                        .position(x: min(max(125, hit.point.x), max(125, geometry.size.width - 125)),
                                  y: hit.point.y < 54 ? hit.point.y + 23 : hit.point.y - 23)
                }
            }
            .clipped()
            .allowsHitTesting(false)
        }
    }
}
