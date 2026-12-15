import AppKit
import MacCadCore
import MacCadSketch
import simd

/// An image token stores a camera and scope, never the geometry or the image.
/// Moving the live camera cannot change what a returned pixel means.
final class MCPVisualFrame {
    static let size = CGSize(width: 1280, height: 720)
    let id = UUID()
    let evaluation: UUID
    let camera: Camera
    let bodyIDs: [CADID]

    init(part: PartEvaluation, camera: Camera, bodies: [EvaluatedBody]) {
        evaluation = part.evaluationID
        self.camera = camera
        bodyIDs = bodies.map(\.id)
    }

    struct Probe: Decodable {
        let x, y: Double
        let kind: String?

        var point: CGPoint { CGPoint(x: x * size.width, y: (1 - y) * size.height) }
    }

    struct Mark {
        let point: CGPoint
        let name: String
        let detail: String
        let selectable: Bool
    }

    /// The native picker uses the bottom-left viewport origin. MCP uses
    /// normalized coordinates from the top left of the unmarked frame.
    static func pick(_ probe: Probe, camera: Camera, bodies: [EvaluatedBody]) throws -> SceneDocument.Pick? {
        guard (0...1).contains(probe.x), (0...1).contains(probe.y),
              let kind = SceneDocument.Pick.Kind.allCases.first(where: { $0.rawValue.lowercased() == (probe.kind ?? "face") }) else {
            throw MCPFailure("Specify x and y from 0 through 1 and a body, face, edge or vertex.")
        }
        let point = SIMD2(Float(probe.point.x), Float(probe.point.y))
        let snap = kind == .edge || kind == .vertex
        guard case .solid(let hit)? = ViewportPick.findSelection(point: point, size: size, camera: camera, bodies: bodies,
            kind: kind, persistentEdgesOnly: true, persistentVerticesOnly: true, radius: snap ? 8 : 0) else { return nil }
        return hit
    }

    @MainActor static func annotated(_ image: CGImage, marks: [Mark]) throws -> Data {
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w + 400, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ViewportPNG.Failure.encode }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let dark = NSColor(srgbRed: 0.033, green: 0.058, blue: 0.094, alpha: 1)
        let aqua = NSColor(srgbRed: 0.32, green: 0.88, blue: 0.90, alpha: 1)
        let muted = NSColor(srgbRed: 0.66, green: 0.75, blue: 0.86, alpha: 1)
        dark.setFill()
        CGRect(x: 0, y: 0, width: w + 400, height: h).fill()
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        func label(_ text: String, x: CGFloat, y: CGFloat, width: CGFloat, font: CGFloat, color: NSColor, center: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = center ? .center : .left
            let box = CGRect(x: x, y: y, width: width, height: font + 10)
            (text as NSString).draw(in: box, withAttributes: [.font: NSFont.systemFont(ofSize: font, weight: .semibold),
                                                               .foregroundColor: color, .paragraphStyle: style])
        }
        label("MACCAD    /    VISUAL PICK", x: 1310, y: 644, width: 340, font: 19, color: aqua)
        var used = [CGPoint]()
        for (index, mark) in marks.enumerated() {
            let color = mark.selectable ? aqua : NSColor(srgbRed: 1, green: 0.72, blue: 0.34, alpha: 1)
            func badge(_ p: CGPoint) {
                context.setFillColor(color.cgColor)
                context.setStrokeColor(dark.cgColor)
                context.setLineWidth(2.5)
                let circle = CGRect(x: p.x - 17, y: p.y - 17, width: 34, height: 34)
                context.fillEllipse(in: circle)
                context.strokeEllipse(in: circle)
                label("\(index+1)", x: p.x - 16, y: p.y - 17, width: 32, font: 18, color: dark, center: true)
            }
            let y = CGFloat(588 - index * 75)
            badge(CGPoint(x: 1328, y: y))
            label(mark.name, x: 1360, y: y - 5, width: 298, font: 21, color: .white)
            label(mark.detail, x: 1360, y: y - 30, width: 298, font: 16, color: muted)
            let p = mark.point
            let offsets = [45.0, 135, 315, 225, 0, 90, 270, 180]
            var pin = p
            search: for r in [53.0, 92, 130] {
                for angle in offsets {
                    let a = angle * .pi / 180
                    let candidate = CGPoint(x: p.x + r*cos(a), y: p.y + r*sin(a))
                    if (22...1258).contains(candidate.x), (22...698).contains(candidate.y),
                       used.allSatisfy({ hypot($0.x-candidate.x, $0.y-candidate.y) > 38 }),
                       marks.allSatisfy({ hypot($0.point.x-candidate.x, $0.point.y-candidate.y) > 25 }) {
                        pin = candidate
                        break search
                    }
                }
            }
            used.append(pin)
            for (paint, width) in [(dark, 5.5), (color, 2.5)] {
                context.setStrokeColor(paint.cgColor)
                context.setLineWidth(width)
                context.move(to: p)
                context.addLine(to: pin)
                context.strokePath()
                context.strokeEllipse(in: CGRect(x: p.x-6, y: p.y-6, width: 12, height: 12))
            }
            badge(pin)
        }
        guard let output = context.makeImage(), let data = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])
        else { throw ViewportPNG.Failure.encode }
        return data
    }
}

extension MacCadMCP {
    static var visualPickTool: Tool {
        let unit = range(0...1)
        let point = modelingObject(["x": unit, "y": unit, "kind": choice(["face", "body", "edge", "vertex"])],
                                   requiring: ["x", "y"])
        return tool("visual_pick", "First capture a 1280×720 orthographic Studio PNG with the current camera direction or orientation, optionally limited to bodyIDs. Then send the frameID with 1–8 points. x,y are fractions of the original image from top left. Face by default. Edges and vertices snap within 8 pixels. Returns selection arguments and an optional numbered image. Does not alter selection or camera.",
                    ["revision": integer, "orientation": choice(Camera.Orientation.allCases.map(\.rawValue)), "bodyIDs": strings,
                     "frameID": string, "points": ["type": "array", "items": point, "minItems": 1, "maxItems": 8] as Object,
                     "includeImage": boolean], requiring: ["revision"], readOnly: true)
    }

    func visualPick(_ args: Arguments, in doc: SceneDocument) async throws -> MCPServer.ToolResult {
        try requireRevision(args, in: doc)
        let part = doc.part, manifest = part.package.manifest
        let probes: [MCPVisualFrame.Probe]? = try args.optional("points")
        let frameID: UUID? = try args.optional("frameID")
        let frame: MCPVisualFrame
        let bodies: [EvaluatedBody]
        if let frameID {
            guard let saved = visualFrames.object(forKey: doc), saved.id == frameID, saved.evaluation == part.evaluationID,
                  probes != nil, args.values["bodyIDs"] == nil, args.values["orientation"] == nil else {
                throw MCPFailure("Use the latest frameID with points only, or capture a new frame.")
            }
            frame = saved
            bodies = saved.bodyIDs.compactMap { part.active[$0].flatMap(part.assembledBody) }
            guard bodies.count == saved.bodyIDs.count else { throw MCPFailure("Capture the current assembly again.") }
        } else {
            guard probes == nil else { throw MCPFailure("Capture a frame before supplying points.") }
            if let ids: [CADID] = try args.optional("bodyIDs") {
                let selected = Set(ids)
                bodies = part.assembledBodies.filter { selected.contains($0.id) }
                guard !ids.isEmpty, bodies.count == ids.count else { throw MCPFailure("Choose distinct active body IDs.") }
            } else { bodies = part.visibleAssembledBodies }
            var view = Camera()
            view.angles = doc.camera.angles
            if let orientation: String = try args.optional("orientation"), let pose = Camera.Orientation(rawValue: orientation) {
                view.angles = pose.angles
            }
            guard let pose = view.framedForHD(bodies, offsets: [:], section: nil, fill: 0.87) else {
                throw MCPFailure("Choose bodies to frame.")
            }
            frame = MCPVisualFrame(part: part, camera: pose, bodies: bodies)
        }
        let records = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) })
        var result: Object = ["frameID": frame.id.uuidString, "revision": manifest.revision, "width": 1280,
                              "height": 720, "bodyCount": bodies.count, "origin": "topLeft", "coordinates": "normalized"]
        var marks = [MCPVisualFrame.Mark]()
        if let probes {
            var hits = [Object]()
            for (i, probe) in probes.enumerated() {
                try Task.checkCancellation()
                let point = probe.point
                var item: Object = ["number": i+1, "x": probe.x, "y": probe.y, "kind": probe.kind ?? "face"]
                guard let hit = try MCPVisualFrame.pick(probe, camera: frame.camera, bodies: bodies),
                      let record = records[hit.version.bodyId] else {
                    marks.append(.init(point: point, name: "No hit", detail: (probe.kind ?? "face").capitalized, selectable: false))
                    item["hit"] = false
                    hits.append(item)
                    continue
                }
                let id = record.id.description
                var selection: Object = ["body": id]
                if hit.kind != .body && !hit.key.isEmpty {
                    selection["kind"] = hit.kind.rawValue.lowercased()
                    selection["reference"] = hit.key
                }
                item["hit"] = true
                item["bodyID"] = id
                item["name"] = record.name
                item["featureID"] = hit.version.featureId.description
                item["appearance"] = record.appearance.rawValue
                let selectable = hit.kind == .body || !hit.key.isEmpty
                if selectable { item["selection"] = selection }
                else { item["reason"] = "No persistent reference for this face. Use bodyID to inspect the body." }
                if let point = hit.location { item["meshPointMM"] = vector(point) }
                let detail = hit.kind.rawValue + "    ·    " + (selectable ? record.appearance.displayName : "No persistent reference")
                marks.append(.init(point: point, name: record.name, detail: detail, selectable: selectable))
                hits.append(item)
            }
            result["picks"] = hits
        }
        var images = [Data]()
        let include: Bool = try args.optional("includeImage") ?? true
        guard include || frameID != nil else { throw MCPFailure("A new frame always includes its image.") }
        if include {
            let snapshot = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: frame.camera)
            let image = try await ViewportPNG.image(snapshot, resolution: .viewport)
            if marks.isEmpty {
                guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                    throw ViewportPNG.Failure.encode
                }
                images = [png]
            } else { images = [try MCPVisualFrame.annotated(image, marks: marks)] }
        }
        guard doc.part.evaluationID == frame.evaluation, !doc.editing, !doc.saving else {
            throw MCPFailure("Model changed while picking. Capture a new frame.")
        }
        if frameID == nil { visualFrames.setObject(frame, forKey: doc) }
        return .init(value: result, pngs: images)
    }
}
