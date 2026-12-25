import CoreGraphics
import Foundation
import MacCadCore
import simd

/// The sheet and remote preview share projection, tolerances and legend colors.
enum ScanStudioPlot {
    static func draw(_ c: CGContext, size: CGSize, scan: ScanObservation, fit: ScanFit.Report?,
                     tolerance: Double, uncertainty: Double, yaw: Double = 0.47, pitch: Double = 0.86,
                     zoom: Double = 1, overlay: DisplayMesh? = nil) {
        let bounds = CGRect(origin:.zero,size:size)
        c.setFillColor(red:0.042,green:0.071,blue:0.105,alpha:1)
        c.fill(bounds)
        let east = SIMD3<Double>(cos(yaw),-sin(yaw),0)
        let north = SIMD3<Double>(sin(yaw)*sin(pitch),cos(yaw)*sin(pitch),cos(pitch))
        let origin = (scan.minimum + scan.maximum) / 2
        let span = scan.maximum - scan.minimum
        let scale = 0.8 * zoom * min(size.width/max(1e-9,simd_dot(abs(east),span)),
                                     size.height/max(1e-9,simd_dot(abs(north),span)))
        func point(_ p: SIMD3<Double>) -> CGPoint {
            CGPoint(x:bounds.midX + scale*simd_dot(p-origin,east),y:bounds.midY + scale*simd_dot(p-origin,north))
        }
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
                let t = (p.z - scan.minimum.z)/max(span.z,1e-9)
                c.setFillColor(red:0.2+0.48*t,green:0.58+0.39*t,blue:1,alpha:0.91)
            }
            c.fillEllipse(in:CGRect(x:q.x-radius,y:q.y-radius,width:2*radius,height:2*radius))
        }
    }

    static func png(_ scan: ScanObservation, fit: ScanFit.Report?, tolerance: Double, uncertainty: Double, overlay: DisplayMesh? = nil) throws -> Data {
        guard let c = CGContext(data:nil,width:1200,height:900,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MCPFailure("Cannot allocate a scan preview.")
        }
        draw(c,size:.init(width:1200,height:900),scan:scan,fit:fit,tolerance:tolerance,uncertainty:uncertainty,overlay:overlay)
        guard let image = c.makeImage() else { throw MCPFailure("Could not draw this scan.") }
        return try PhotoVerification.png(image)
    }
}
