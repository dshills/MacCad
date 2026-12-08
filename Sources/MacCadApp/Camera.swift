import CoreGraphics
import simd

struct Camera {
    enum Projection: String, CaseIterable { case orthographic = "Orthographic", perspective = "Perspective" }
    enum Orientation: String, CaseIterable {
        case isometric = "Isometric", front = "Front", back = "Back", left = "Left", right = "Right"
        case top = "Top", bottom = "Bottom"

        var angles: SIMD2<Float> {
            switch self {
            case .isometric: return SIMD2(-.pi / 4, .pi / 5)
            case .front: return SIMD2(-.pi / 2, 0)
            case .back: return SIMD2(.pi / 2, 0)
            case .left: return SIMD2(.pi, 0)
            case .right: return .zero
            case .top: return SIMD2(-.pi / 2, .pi / 2)
            case .bottom: return SIMD2(-.pi / 2, -.pi / 2)
            }
        }
    }

    var projection = Projection.orthographic
    var angles = Orientation.isometric.angles
    private(set) var center = SIMD3<Float>.zero
    private(set) var radius: Float = 26
    private(set) var scale: Float = 1

    mutating func fit(minimum: SIMD3<Double>?, maximum: SIMD3<Double>?) {
        if let minimum, let maximum {
            center = SIMD3<Float>((minimum + maximum) * 0.5)
            radius = max(0.001, simd_length(SIMD3<Float>(maximum - minimum)) * 0.5)
        } else {
            center = .zero
            radius = 26
        }
        scale = 1
    }

    mutating func orbit(horizontal: Float, vertical: Float) {
        angles.x -= horizontal * 0.009
        angles.y = min(.pi / 2, max(-.pi / 2, angles.y + vertical * 0.009))
    }

    mutating func zoom(_ amount: Float) {
        scale = min(25, max(0.08, scale * exp(-amount)))
    }

    mutating func pan(horizontal: Float, vertical: Float, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        let (right, up, _) = basis
        let aspect = Float(viewport.width / viewport.height)
        let unitsPerPoint = 2 * halfHeight(aspect) / Float(viewport.height)
        center += (-horizontal * right + vertical * up) * unitsPerPoint
    }

    private var basis: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let yaw = angles.x
        let pitch = angles.y
        let direction = SIMD3(cos(yaw) * cos(pitch), sin(yaw) * cos(pitch), sin(pitch))
        let right = SIMD3(-sin(yaw), cos(yaw), 0)
        return (right, simd_cross(direction, right), direction)
    }

    private func halfHeight(_ aspect: Float) -> Float {
        radius * 1.14 * scale / min(1, aspect)
    }

    func matrix(aspect: Float) -> simd_float4x4 {
        let (right, up, direction) = basis
        let halfHeight = halfHeight(aspect)
        let tangent = tan(Float.pi / 10)
        let distance = projection == .perspective ? halfHeight / tangent : radius * 3
        let eye = center + direction * distance
        let view = simd_float4x4(columns: (
            SIMD4(right.x, up.x, direction.x, 0),
            SIMD4(right.y, up.y, direction.y, 0),
            SIMD4(right.z, up.z, direction.z, 0),
            SIMD4(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(direction, eye), 1)
        ))
        let near = max(radius * 0.001, distance - radius * 2)
        let far = distance + radius * 3
        let depth = 1 / (near - far)
        let lens: simd_float4x4
        switch projection {
        case .orthographic:
            lens = simd_float4x4(columns: (
                SIMD4(1 / (halfHeight * aspect), 0, 0, 0),
                SIMD4(0, 1 / halfHeight, 0, 0),
                SIMD4(0, 0, depth, 0),
                SIMD4(0, 0, near * depth, 1)
            ))
        case .perspective:
            lens = simd_float4x4(columns: (
                SIMD4(1 / (aspect * tangent), 0, 0, 0),
                SIMD4(0, 1 / tangent, 0, 0),
                SIMD4(0, 0, far * depth, -1),
                SIMD4(0, 0, near * far * depth, 0)
            ))
        }
        return lens * view
    }
}
