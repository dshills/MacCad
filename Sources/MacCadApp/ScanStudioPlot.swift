import CoreGraphics
import CoreText
import Foundation
import MacCadCore
import simd

/// The sheet and remote preview share projection, tolerances and legend colors.
enum ScanStudioPlot {
    static func projection(_ size: CGSize, _ scan: ScanObservation, _ yaw: Double, _ pitch: Double, _ zoom: Double) -> (SIMD3<Double>) -> CGPoint {
        let bounds = CGRect(origin:.zero,size:size)
        let east = SIMD3<Double>(cos(yaw),-sin(yaw),0)
        let north = SIMD3<Double>(sin(yaw)*sin(pitch),cos(yaw)*sin(pitch),cos(pitch))
        let origin = (scan.minimum + scan.maximum) / 2
        let span = scan.maximum - scan.minimum
        let scale = 0.8 * zoom * min(size.width/max(1e-9,simd_dot(abs(east),span)),
                                     size.height/max(1e-9,simd_dot(abs(north),span)))
        return { p in
            CGPoint(x:bounds.midX + scale*simd_dot(p-origin,east),y:bounds.midY + scale*simd_dot(p-origin,north))
        }
    }

    static func nearest(_ click: CGPoint, size: CGSize, scan: ScanObservation, yaw: Double, pitch: Double, zoom: Double) -> Int? {
        let point = projection(size,scan,yaw,pitch,zoom)
        var best: Int?, distance = 14.0
        for i in stride(from:0,to:scan.points.count,by:max(1,scan.points.count/20000)) {
            let q = point(scan.points[i])
            let delta = hypot(q.x-click.x,q.y-(size.height-click.y))
            if delta < distance { distance = delta; best = i }
        }
        return best
    }

    static func draw(_ c: CGContext, size: CGSize, scan: ScanObservation, fit: ScanFit.Report?,
                     tolerance: Double, uncertainty: Double, yaw: Double = 0.47, pitch: Double = 0.86,
                     zoom: Double = 1, overlay: DisplayMesh? = nil, rim: ScanStudio.FitPlan? = nil) {
        let bounds = CGRect(origin:.zero,size:size)
        c.setFillColor(red:0.042,green:0.071,blue:0.105,alpha:1)
        c.fill(bounds)
        let point = projection(size,scan,yaw,pitch,zoom)
        c.setLineWidth(0.6)
        c.setStrokeColor(red:0.28,green:0.45,blue:0.61,alpha:0.21)
        let step = max(size.height/14,1)
        for i in -20...20 {
            let x = bounds.midX + Double(i)*step, y = bounds.midY + Double(i)*step
            c.move(to:.init(x:x,y:0)); c.addLine(to:.init(x:x,y:size.height))
            c.move(to:.init(x:0,y:y)); c.addLine(to:.init(x:size.width,y:y))
        }
        c.strokePath()
        func wire(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ d: SIMD3<Double>) {
            c.move(to:point(a)); c.addLine(to:point(b)); c.addLine(to:point(d)); c.closePath()
        }
        if let mesh = overlay {
            c.setStrokeColor(red:1,green:0.7,blue:0.28,alpha:0.55)
            func p(_ i: Int) -> SIMD3<Double> { mesh.worldPoint(mesh.vertices[Int(mesh.indices[i])].position) }
            for i in stride(from:0,to:mesh.indices.count,by:3*max(1,mesh.indices.count/24000)) {
                wire(p(i),p(i+1),p(i+2))
            }
            c.strokePath()
        }
        if fit == nil {
            c.setStrokeColor(red:0.28,green:0.75,blue:0.97,alpha:0.35)
            for i in stride(from:0,to:scan.triangles.count,by:max(1,scan.triangles.count/6000)) {
                let t = scan.triangles[i]
                wire(scan.points[t.x],scan.points[t.y],scan.points[t.z])
            }
            c.strokePath()
        }
        let count = fit?.samples.count ?? scan.points.count
        let radius = min(6,max(1.3,size.height / sqrt(Double(max(1,count))) * 0.28))
        for i in stride(from:0,to:count,by:max(1,count/20000)) {
            let sample = fit?.samples[i]
            let p = sample?.point ?? scan.points[i]
            let q = point(p)
            if let distance = sample?.distanceMM {
                if abs(distance)+uncertainty <= tolerance { c.setFillColor(red:0.23,green:0.94,blue:0.64,alpha:1) }
                else if distance+uncertainty < -tolerance { c.setFillColor(red:1,green:0.32,blue:0.24,alpha:1) }
                else if distance-uncertainty > tolerance { c.setFillColor(red:0.27,green:0.69,blue:1,alpha:1) }
                else { c.setFillColor(red:1,green:0.76,blue:0.2,alpha:1) }
            } else {
                let t = (p.z - scan.minimum.z)/max(scan.maximum.z-scan.minimum.z,1e-9)
                c.setFillColor(red:0.2+0.48*t,green:0.58+0.39*t,blue:1,alpha:0.91)
            }
            c.fillEllipse(in:CGRect(x:q.x-radius,y:q.y-radius,width:2*radius,height:2*radius))
        }
        if let rim { dimensions(c,plan:rim,size:size,point:point) }
    }

    private static func dimensions(_ c: CGContext, plan: ScanStudio.FitPlan, size: CGSize,
                                   point: (SIMD3<Double>) -> CGPoint) {
        c.saveGState()
        defer { c.restoreGState() }
        let center = plan.centerMM
        let check = plan.clearance
        let outline: CGColor = check.condition == "clear" ? CGColor(red:0.37,green:1,blue:0.74,alpha:1)
            : check.condition == "interference" ? CGColor(red:1,green:0.38,blue:0.25,alpha:1)
            : CGColor(red:1,green:0.75,blue:0.27,alpha:1)
        let radius = check.radiusMM
        let half = plan.openingMM / 2 - radius
        c.saveGState()
        for corner in 0..<4 {
            let x = corner == 0 || corner == 3 ? half.x : -half.x
            let y = corner < 2 ? half.y : -half.y
            for step in 0...24 {
                let angle = Double(corner*24+step) * .pi / 48
                let q = point(center + SIMD3(x+radius*cos(angle),y+radius*sin(angle),0))
                if corner == 0 && step == 0 { c.move(to:q) } else { c.addLine(to:q) }
            }
        }
        c.closePath()
        c.setStrokeColor(outline)
        c.setLineWidth(1.8)
        c.setLineDash(phase:0,lengths:[7,3])
        c.strokePath()
        c.restoreGState()
        let hit = point(check.pointMM)
        let ring = CGRect(x:hit.x-10,y:hit.y-10,width:20,height:20)
        c.setStrokeColor(CGColor(gray:0.04,alpha:0.85))
        c.setLineWidth(5)
        c.strokeEllipse(in:ring)
        c.setStrokeColor(outline)
        c.setLineWidth(2.5)
        c.strokeEllipse(in:ring)
        c.setFillColor(outline)
        c.fillEllipse(in:ring.insetBy(dx:6,dy:6))
        let x = SIMD3(plan.envelopeMM.x/2,0,0), y = SIMD3(0,plan.envelopeMM.y/2,0)
        let origin = point(center-x-y)
        for (axis,end,span) in [("X",point(center+x-y),plan.envelopeMM.x),("Y",point(center-x+y),plan.envelopeMM.y)] {
            guard let reading = plan.readings.first(where:{ $0.axis == axis }) else { continue }
            let priority = plan.readings.first?.axis == axis && reading.measuredMM == nil
            let color = priority ? CGColor(red:1,green:0.76,blue:0.28,alpha:1) : CGColor(red:0.47,green:0.95,blue:0.9,alpha:1)
            let dx = end.x-origin.x, dy = end.y-origin.y
            let length = hypot(dx,dy)
            guard length > 36 else { continue }
            let sign: CGFloat = axis == "X" ? 1 : -1
            let ux = sign*dy/length, uy = -sign*dx/length
            func offset(_ p: CGPoint,_ v: CGFloat) -> CGPoint { CGPoint(x:p.x+ux*v,y:p.y+uy*v) }
            c.setStrokeColor(color)
            c.setLineWidth(priority ? 1.8 : 1)
            c.move(to:offset(origin,18)); c.addLine(to:offset(end,18))
            for p in [origin,end] {
                c.move(to:offset(p,5)); c.addLine(to:offset(p,24))
            }
            c.strokePath()
            let caption = axis + String(format:"  %.2f mm",span) + (reading.measuredMM == nil ? "  ·  scan" : "  ·  caliper")
            let label = NSAttributedString(string:caption,attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("HelveticaNeue-Medium" as CFString,12,nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):color])
            let line = CTLineCreateWithAttributedString(label)
            let w = CGFloat(CTLineGetTypographicBounds(line,nil,nil,nil)) + 18
            let mid = offset(CGPoint(x:origin.x+dx/2,y:origin.y+dy/2),18)
            let box = CGRect(x:max(6,min(size.width-w-6,mid.x-w/2)),y:max(72,min(size.height-75,mid.y-12)),width:w,height:24)
            c.setFillColor(red:0.04,green:0.09,blue:0.14,alpha:0.97)
            c.addPath(CGPath(roundedRect:box,cornerWidth:6,cornerHeight:6,transform:nil))
            c.setLineWidth(1)
            c.drawPath(using:.fillStroke)
            c.textMatrix = .identity
            c.textPosition = CGPoint(x:box.minX+9,y:box.midY-4)
            CTLineDraw(line,c)
        }
    }

    static func png(_ scan: ScanObservation, fit: ScanFit.Report?, tolerance: Double, uncertainty: Double, overlay: DisplayMesh? = nil, rim: ScanStudio.FitPlan? = nil) throws -> Data {
        guard let c = CGContext(data:nil,width:1200,height:900,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MCPFailure("Cannot allocate a scan preview.")
        }
        draw(c,size:.init(width:1200,height:900),scan:scan,fit:fit,tolerance:tolerance,uncertainty:uncertainty,overlay:overlay,rim:rim)
        guard let image = c.makeImage() else { throw MCPFailure("Could not draw this scan.") }
        return try PhotoVerification.png(image)
    }
}
