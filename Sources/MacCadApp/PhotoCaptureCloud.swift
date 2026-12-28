import Foundation
import RealityKit

/// Object Capture produces a sparse reconstruction in meters. Keep only the
/// geometry and counts in the document, never source URLs or camera metadata.
enum PhotoCaptureCloud {
    struct Capture: Sendable {
        let points: [SIMD3<Double>]
        let photos, skipped, originalCount: Int
    }

    static var supported: Bool { PhotogrammetrySession.isSupported }

    static func reconstruct(_ directory: URL, masking: Bool,
                            progress: @Sendable (Double) -> Void = { _ in }) async throws -> Capture {
        guard supported else { throw MCPFailure("Object Capture is unavailable on this Mac. Import a scan instead.") }
        let files = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:.skipsHiddenFiles)
        let images = try files.filter { url in
            guard ["heic","heif","jpg","jpeg","png","tif","tiff"].contains(url.pathExtension.lowercased()) else { return false }
            let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
        guard (6...200).contains(images.count) else {
            throw MCPFailure("Choose a folder with 6–200 overlapping photos of one object. Try 30 or more sharp images.")
        }
        // Restrict the session to the files selected above, even for a mixed folder.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:staging) }
        for (index,file) in images.sorted(by:{ $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
            try Task.checkCancellation()
            try FileManager.default.createSymbolicLink(at:staging.appendingPathComponent("\(index).\(file.pathExtension)"),withDestinationURL:file)
        }
        var config = PhotogrammetrySession.Configuration()
        config.sampleOrdering = .unordered
        config.featureSensitivity = .high
        config.isObjectMaskingEnabled = masking
        let session = try PhotogrammetrySession(input:staging, configuration:config)
        defer { session.cancel() }
        try session.process(requests:[.pointCloud])
        var skipped = Set<Int>()
        for try await event in session.outputs {
            try Task.checkCancellation()
            switch event {
            case .requestProgress(_,let fraction): progress(fraction)
            case .invalidSample(let id,_), .skippedSample(let id): skipped.insert(id)
            case .requestError(_,let error):
                throw MCPFailure("Could not match these photos. Keep the same object and overlap adjacent views. \(error.localizedDescription)")
            case .requestComplete(_, .pointCloud(let cloud)):
                let count = cloud.points.count
                guard count >= 12 else { throw MCPFailure("Too few shared features. Add overlapping angles and diffuse light.") }
                let kept = min(count,300_000)
                let points = (0..<kept).map { i -> SIMD3<Double> in
                    let p = cloud.points[i * count / kept].position
                    return SIMD3(Double(p.x),-Double(p.z),Double(p.y)) * 1000
                }
                return Capture(points:points,photos:images.count,skipped:skipped.count,originalCount:count)
            case .processingCancelled: throw CancellationError()
            case .processingComplete: throw MCPFailure("No point cloud. Try more overlapping views of a stationary object.")
            default: break
            }
        }
        throw CancellationError()
    }
}
