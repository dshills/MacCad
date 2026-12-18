import AppKit
import MacCadCore
import MacCadSketch
import simd

@MainActor func mcpPNG(from image: CGImage) throws -> Data {
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        throw ViewportPNG.Failure.encode
    }
    return data
}

@MainActor func mcpRenderPNG(width: Int, height: Int, _ draw: @MainActor (CGContext) -> Void) throws -> Data {
    guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    draw(c)
    guard let image = c.makeImage() else { throw ViewportPNG.Failure.encode }
    return try mcpPNG(from: image)
}

nonisolated func mcpDrawLabel(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, align: NSTextAlignment = .left) {
    let style = NSMutableParagraphStyle()
    style.alignment = align; style.lineBreakMode = .byTruncatingTail
    (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
}

/// An image token stores a camera and scope, never the geometry or the image.
/// Moving the live camera cannot change what a returned pixel means.
final class MCPVisualFrame {
    static let size = CGSize(width: 1280, height: 720)
    let id = UUID(), evaluation: UUID, camera: Camera, bodyIDs: [CADID]

    init(part: PartEvaluation, camera: Camera, bodies: [EvaluatedBody]) {
        evaluation = part.evaluationID; self.camera = camera; bodyIDs = bodies.map(\.id)
    }

    struct Probe: Decodable {
        let x, y: Double; let kind: String?
        var point: CGPoint { CGPoint(x: x * size.width, y: (1 - y) * size.height) }
    }

    struct Mark { let point: CGPoint; let name, detail: String; let selectable: Bool }

    /// The native picker uses the bottom-left viewport origin. MCP uses
    /// normalized coordinates from the top left of the unmarked frame.
    static func pick(_ probe: Probe, camera: Camera, bodies: [EvaluatedBody]) throws -> SceneDocument.Pick? {
        guard (0...1).contains(probe.x), (0...1).contains(probe.y),
              let kind = SceneDocument.Pick.Kind.allCases.first(where: { $0.rawValue.lowercased() == (probe.kind ?? "face") }) else {
            throw MCPFailure("Specify x and y from 0 through 1 and a body, face, edge or vertex.")
        }
        guard case .solid(let hit)? = ViewportPick.findSelection(
            point: SIMD2(Float(probe.point.x), Float(probe.point.y)), size: size, camera: camera, bodies: bodies,
            kind: kind, persistentEdgesOnly: true, persistentVerticesOnly: true,
            radius: (kind == .edge || kind == .vertex) ? 8 : 0) else { return nil }
        return hit
    }

    @MainActor static func annotated(_ image: CGImage, marks: [Mark]) throws -> Data {
        let w = image.width, h = image.height
        return try mcpRenderPNG(width: w + 400, height: h) { c in
            let dark = NSColor(srgbRed: 0.033, green: 0.058, blue: 0.094, alpha: 1)
            let aqua = NSColor(srgbRed: 0.32, green: 0.88, blue: 0.90, alpha: 1)
            let muted = NSColor(srgbRed: 0.66, green: 0.75, blue: 0.86, alpha: 1)
            dark.setFill(); CGRect(x: 0, y: 0, width: w + 400, height: h).fill()
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat, _ color: NSColor, center: Bool = false) {
                mcpDrawLabel(text, in: CGRect(x: x, y: y, width: width, height: size + 10),
                             font: .systemFont(ofSize: size, weight: .semibold), color: color, align: center ? .center : .left)
            }
            label("MACCAD    /    VISUAL PICK", 1310, 644, 340, 19, aqua)
            var used = [CGPoint]()
            for (index, mark) in marks.enumerated() {
                let color = mark.selectable ? aqua : NSColor(srgbRed: 1, green: 0.72, blue: 0.34, alpha: 1)
                func badge(_ p: CGPoint) {
                    c.setFillColor(color.cgColor); c.setStrokeColor(dark.cgColor); c.setLineWidth(2.5)
                    let r = CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34)
                    c.fillEllipse(in: r); c.strokeEllipse(in: r)
                    label("\(index + 1)", p.x - 16, p.y - 17, 32, 18, dark, center: true)
                }
                let y = CGFloat(588 - index * 75), p = mark.point
                badge(CGPoint(x: 1328, y: y))
                label(mark.name, 1360, y - 5, 298, 21, .white); label(mark.detail, 1360, y - 30, 298, 16, muted)
                var pin = p
                search: for r in [53.0, 92, 130] {
                    for angle in [45.0, 135, 315, 225, 0, 90, 270, 180] {
                        let a = angle * .pi / 180, cand = CGPoint(x: p.x + r * cos(a), y: p.y + r * sin(a))
                        if (22...1258).contains(cand.x), (22...698).contains(cand.y),
                           used.allSatisfy({ hypot($0.x - cand.x, $0.y - cand.y) > 38 }),
                           marks.allSatisfy({ hypot($0.point.x - cand.x, $0.point.y - cand.y) > 25 }) {
                            pin = cand; break search
                        }
                    }
                }
                used.append(pin)
                for (paint, width) in [(dark, 5.5), (color, 2.5)] {
                    c.setStrokeColor(paint.cgColor); c.setLineWidth(width)
                    c.move(to: p); c.addLine(to: pin); c.strokePath()
                    c.strokeEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                }
                badge(pin)
            }
        }
    }
}

extension MacCadMCP {
    static var visualPickTool: Tool {
        let unit = range(0...1)
        let point = modelingObject(["x": unit, "y": unit, "kind": choice(["face", "body", "edge", "vertex"])], requiring: ["x", "y"])
        return tool("visual_pick", "First capture a 1280×720 orthographic Studio PNG with the current camera direction or orientation, optionally limited to bodyIDs. Then send the frameID with 1–8 points. x,y are fractions of the original image from top left. Face by default. Edges and vertices snap within 8 pixels. Returns selection arguments and an optional numbered image. Does not alter selection or camera.",
                    ["revision": integer, "orientation": choice(Camera.Orientation.self), "bodyIDs": strings,
                     "frameID": string, "points": array(point, min: 1, max: 8), "includeImage": boolean],
                    requiring: ["revision"], readOnly: true)
    }

    func visualPick(_ args: Arguments, in doc: SceneDocument) async throws -> MCPServer.ToolResult {
        try requireRevision(args, in: doc)
        let part = doc.part, manifest = part.package.manifest
        let probes: [MCPVisualFrame.Probe]? = try args.optional("points"), frameID: UUID? = try args.optional("frameID")
        let frame: MCPVisualFrame, bodies: [EvaluatedBody]
        if let frameID {
            guard let saved = visualFrames.object(forKey: doc), saved.id == frameID, saved.evaluation == part.evaluationID,
                  probes != nil, !args.hasAny(["bodyIDs", "orientation"]) else {
                throw MCPFailure("Use the latest frameID with points only, or capture a new frame.")
            }
            frame = saved; bodies = saved.bodyIDs.compactMap { part.active[$0].flatMap(part.assembledBody) }
            guard bodies.count == saved.bodyIDs.count else { throw MCPFailure("Capture the current assembly again.") }
        } else {
            guard probes == nil else { throw MCPFailure("Capture a frame before supplying points.") }
            if let ids: [CADID] = try args.optional("bodyIDs") {
                let selected = Set(ids); bodies = part.assembledBodies.filter { selected.contains($0.id) }
                guard !ids.isEmpty, bodies.count == ids.count else { throw MCPFailure("Choose distinct active body IDs.") }
            } else { bodies = part.visibleAssembledBodies }
            var view = Camera()
            view.angles = (try args.optional("orientation") as String?).flatMap(Camera.Orientation.init(rawValue:))?.angles ?? doc.camera.angles
            guard let pose = view.framedForHD(bodies, offsets: [:], section: nil, fill: 0.87) else { throw MCPFailure("Choose bodies to frame.") }
            frame = MCPVisualFrame(part: part, camera: pose, bodies: bodies)
        }
        let records = Self.bodyRecords(in: part)
        var result: Object = ["frameID": frame.id.uuidString, "revision": manifest.revision, "width": 1280,
                              "height": 720, "bodyCount": bodies.count, "origin": "topLeft", "coordinates": "normalized"]
        var marks = [MCPVisualFrame.Mark]()
        if let probes {
            result["picks"] = try probes.enumerated().map { i, probe -> Object in
                try Task.checkCancellation()
                var item: Object = ["number": i + 1, "x": probe.x, "y": probe.y, "kind": probe.kind ?? "face"]
                guard let hit = try MCPVisualFrame.pick(probe, camera: frame.camera, bodies: bodies),
                      let record = records[hit.version.bodyId] else {
                    marks.append(.init(point: probe.point, name: "No hit", detail: (probe.kind ?? "face").capitalized, selectable: false))
                    item["hit"] = false; return item
                }
                let id = record.id.description, selectable = hit.kind == .body || !hit.key.isEmpty
                var selection: Object = ["body": id]
                if hit.kind != .body && !hit.key.isEmpty { selection["kind"] = hit.kind.rawValue.lowercased(); selection["reference"] = hit.key }
                item.merge(["hit": true, "bodyID": id, "name": record.name, "featureID": hit.version.featureId.description,
                            "appearance": record.appearance.rawValue]) { _, v in v }
                if selectable { item["selection"] = selection }
                else { item["reason"] = "No persistent reference for this face. Use bodyID to inspect the body." }
                item["meshPointMM"] = hit.location.map(vector)
                let detail = hit.kind.rawValue + "    ·    " + (selectable ? record.appearance.displayName : "No persistent reference")
                marks.append(.init(point: probe.point, name: record.name, detail: detail, selectable: selectable))
                return item
            }
        }
        let include: Bool = try args.optional("includeImage") ?? true
        guard include || frameID != nil else { throw MCPFailure("A new frame always includes its image.") }
        var images = [Data]()
        if include {
            let snapshot = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: frame.camera)
            let image = try await ViewportPNG.image(snapshot, resolution: .viewport)
            images = [try marks.isEmpty ? mcpPNG(from: image) : MCPVisualFrame.annotated(image, marks: marks)]
        }
        guard doc.part.evaluationID == frame.evaluation, !doc.editing, !doc.saving else {
            throw MCPFailure("Model changed while picking. Capture a new frame.")
        }
        if frameID == nil { visualFrames.setObject(frame, forKey: doc) }
        return .init(value: result, pngs: images)
    }
}
