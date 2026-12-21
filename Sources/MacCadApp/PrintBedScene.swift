import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SceneKit
import SwiftUI

/// The preview uses the same verified triangles and rigid transforms as the 3MF writer.
@MainActor
enum PrintBedScene {
    typealias V = SIMD3<Double>
    private static func vector(_ v:V) -> SCNVector3 { SCNVector3(v.x,v.y,v.z) }
    private static func color(_ rgb:SIMD3<Float>) -> NSColor {
        let value = simd_clamp(rgb,SIMD3<Float>(repeating:0.02),SIMD3<Float>(repeating:1))
        return NSColor(srgbRed:CGFloat(sqrt(value.x)),green:CGFloat(sqrt(value.y)),blue:CGFloat(sqrt(value.z)),alpha:1)
    }
    private static func node(_ geometry:SCNGeometry, _ tint:NSColor, _ pos:V, lit:Bool = true) -> SCNNode {
        let material = SCNMaterial()
        material.diffuse.contents = tint
        material.lightingModel = lit ? .blinn : .constant
        if lit { material.specular.contents = NSColor(white:0.14,alpha:1); material.shininess = 0.34 }
        geometry.materials = [material]
        let result = SCNNode(geometry:geometry)
        result.position = vector(pos)
        return result
    }

    static func make(_ job:PrintStudio, page:Int, inspect:Bool, focus:CADID?, top:Bool) -> (SCNScene,SCNNode,V) {
        let scene = SCNScene(), p = job.report.printer
        scene.background.contents = NSColor(srgbRed:0.048,green:0.076,blue:0.118,alpha:1)
        let root = scene.rootNode, w = p.width, d = p.depth, h = p.height, unit = max(w,d)/240
        let bed = SCNBox(width:w,height:d,length:unit*3.6,chamferRadius:unit*1.5)
        root.addChildNode(node(bed,color([0.016,0.034,0.055]),V(w/2,d/2,-unit*1.82)))
        func rail(_ a:V,_ b:V,_ tint:NSColor,_ line:Double) {
            let delta = abs(b-a), t = line*unit
            let item = SCNBox(width:max(t,delta.x),height:max(t,delta.y),length:max(t,delta.z),chamferRadius:0)
            root.addChildNode(node(item,tint,(a+b)/2,lit:false))
        }
        let edge = color([0.055,0.22,0.28]), fine = color([0.022,0.057,0.086])
        let mint = color([0.13,0.88,0.68]), risk = color([1,0.18,0.035])
        let step = max(10,ceil(max(w,d)/600)*10)
        for x in stride(from:0.0,through:w,by:step) { rail([x,0,0],[x,d,0],fine,0.28) }
        for y in stride(from:0.0,through:d,by:step) { rail([0,y,0],[w,y,0],fine,0.28) }
        let corners:[V] = [[0,0,0],[w,0,0],[w,d,0],[0,d,0]]
        for i in 0..<4 {
            let a = corners[i], b = corners[(i+1)%4], up = V(0,0,h)
            let offset = V(i == 0 || i == 3 ? p.margin : -p.margin,i < 2 ? p.margin : -p.margin,0)
            let j = (i+1)%4
            let next = V(j == 0 || j == 3 ? p.margin : -p.margin,j < 2 ? p.margin : -p.margin,0)
            rail(a+offset,b+next,edge,0.48)
            if !top && focus == nil {
                rail(a,a+up,edge.withAlphaComponent(0.35),0.31)
                rail(a+up,b+up,edge.withAlphaComponent(0.46),0.36)
            }
        }
        var target = V(w/2,d/2,0), span = max(w,d)*1.38, peak = 0.0
        let parts = Dictionary(uniqueKeysWithValues:job.parts.map{($0.body.id,$0)})
        let down = -cos(p.overhang * .pi / 180)
        for placement in job.report.placements where placement.plate == page {
            guard let part = parts[placement.body] else { continue }
            let pose = placement.pose
            let highlighted = focus == placement.body
            var standard = [SCNVector3](), warning = [SCNVector3]()
            for f in part.triangles {
                let a = pose.point(f.a), b = pose.point(f.b), c = pose.point(f.c)
                if inspect && pose.vector(f.normal).z < down && max(a.z,b.z,c.z) > 0.001 {
                    warning.append(vector(a)); warning.append(vector(b)); warning.append(vector(c))
                } else {
                    standard.append(vector(a)); standard.append(vector(b)); standard.append(vector(c))
                }
            }
            let issues = job.report.findings.filter { $0.body == placement.body }
            var tint = highlighted ? mint : color(part.body.displayRGB)
            if inspect && !highlighted {
                if page == 0 || issues.contains(where:{$0.kind == "overlap"}) { tint = .systemRed }
                else if issues.contains(where:{$0.kind == "clearance"}) { tint = .systemPurple }
                else if issues.contains(where:{$0.kind == "strength"}) { tint = .systemIndigo }
                else if !issues.isEmpty { tint = .systemYellow }
                else { tint = mint }
            }
            if focus != nil && !highlighted { tint = tint.withAlphaComponent(0.18) }
            for (points,shade) in [(standard,tint),(warning,risk)] where !points.isEmpty {
                let faces = SCNGeometryElement(indices:Array(0..<Int32(points.count)),primitiveType:.triangles)
                let g = SCNGeometry(sources:[SCNGeometrySource(vertices:points)],elements:[faces])
                let item = node(g,shade,.zero)
                item.name = part.body.id.description
                root.addChildNode(item)
            }
            peak = max(peak,placement.minimum.z+placement.size.z)
            if highlighted {
                target = placement.minimum+placement.size/2
                span = max(placement.size.max()*1.55,unit*8)
                if inspect {
                    for issue in issues {
                        if let point = issue.location {
                            root.addChildNode(node(SCNSphere(radius:span/75),risk,point,lit:false))
                        }
                    }
                }
            }
        }
        if focus == nil {
            target.z = top ? peak/2 : max(peak/2, min(h*0.47,span/2))
            span = max(span, max(peak,h)*0.62+max(w,d)*0.84)
        }
        for (kind,position,intensity) in [(SCNLight.LightType.ambient,V.zero,420.0),(.directional,V(-1,-2,4),870),(.directional,V(1,2,1),420)] {
            let lamp = SCNNode(), light = SCNLight()
            light.type = kind; light.intensity = intensity
            lamp.light = light; lamp.position = vector(position)
            if kind != .ambient { lamp.look(at:SCNVector3Zero) }
            root.addChildNode(lamp)
        }
        let eye = SCNNode(), camera = SCNCamera()
        camera.usesOrthographicProjection = true
        camera.orthographicScale = top ? span*0.47 : span*0.70
        camera.zNear = 0.01; camera.zFar = max(span,h,w,d)*30
        eye.camera = camera
        eye.position = vector(target + (top ? V(0,0,4) : V(1.6,-2.8,2.65))*max(w,d,h,span))
        eye.look(at:vector(target),up:top ? SCNVector3(0,1,0) : SCNVector3(0,0,1),localFront:SCNVector3(0,0,-1))
        root.addChildNode(eye)
        return (scene,eye,target)
    }

    static func png(_ job:PrintStudio,page:Int,inspect:Bool,focus:CADID? = nil,top:Bool = false) throws -> Data {
        let (scene,camera,_) = make(job,page:page,inspect:inspect,focus:focus,top:top)
        let renderer = SCNRenderer(device:nil,options:nil)
        renderer.scene = scene; renderer.pointOfView = camera
        let image = renderer.snapshot(atTime:0,with:CGSize(width:1440,height:1080),antialiasingMode:.multisampling4X)
        guard let tiff = image.tiffRepresentation,let png = NSBitmapImageRep(data:tiff)?.representation(using:.png,properties:[:])
        else { throw SketchError.invalid("Could not render this plate.") }
        return png
    }
}

struct PrintBedPreview: NSViewRepresentable {
    let job:PrintStudio, page:Int, inspect:Bool, focus:CADID?, top:Bool
    var pick: (CADID?) -> Void
    final class Bed: SCNView {
        var onPick: ((String?) -> Void)?
        override func mouseDown(with event:NSEvent) {
            if event.clickCount == 2 {
                let location = convert(event.locationInWindow,from:nil)
                onPick?(hitTest(location,options:nil).first(where:{$0.node.name != nil})?.node.name)
            } else { super.mouseDown(with:event) }
        }
    }
    func makeNSView(context:Context) -> Bed {
        let v = Bed(frame:.zero,options:nil)
        v.antialiasingMode = .multisampling4X; v.allowsCameraControl = true
        let (scene,eye,target) = PrintBedScene.make(job,page:page,inspect:inspect,focus:focus,top:top)
        v.scene = scene; v.pointOfView = eye
        v.defaultCameraController.target = SCNVector3(target.x,target.y,target.z)
        v.defaultCameraController.worldUp = SCNVector3(0,0,1)
        return v
    }
    func updateNSView(_ v:Bed,context:Context) {
        v.onPick = { name in pick(job.parts.first(where:{$0.body.id.description == name})?.body.id) }
    }
}
