import SwiftUI
import simd

struct ViewCubeFace: Identifiable {
    let orientation: Camera.Orientation
    let polygon: [CGPoint]
    let facing: Float
    var id: Camera.Orientation { orientation }

    static func visibleFaces(camera: Camera, size: CGFloat) -> [Self] {
        let half = size / 2
        let radius = size * 0.245
        return Camera.Orientation.allCases.compactMap { orientation in
            guard let normal = orientation.faceNormal else { return nil }
            let facing = simd_dot(camera.eyeDirection, normal)
            guard facing > 0.015 else { return nil }
            let a = abs(normal.z) > 0.5 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 0, 1)
            let b = simd_cross(normal, a)
            let vertices = [normal - a - b, normal + a - b, normal + a + b, normal - a + b]
            let polygon = vertices.map { vertex in
                let offset = camera.projectedOffset(vertex)
                return CGPoint(x: half + CGFloat(offset.x) * radius, y: half - CGFloat(offset.y) * radius)
            }
            return Self(orientation: orientation, polygon: polygon, facing: facing)
        }
    }
}

struct ViewOrientationControl: View {
    let camera: Camera
    let style: WorkspaceStyle
    let orient: (Camera.Orientation) -> Void
    private let size: CGFloat = 76

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                ForEach(ViewCubeFace.visibleFaces(camera: camera, size: size)) { face in
                    faceButton(face)
                }
            }
            .frame(width: size, height: size)
            Menu {
                ForEach(Camera.Orientation.allCases, id: \.self) { orientation in
                    Button {
                        orient(orientation)
                    } label: {
                        if camera.standardOrientation == orientation {
                            Label(orientation.rawValue, systemImage: "checkmark")
                        } else {
                            Text(orientation.rawValue)
                        }
                    }
                }
            } label: {
                Text(camera.standardOrientation?.rawValue ?? "Custom").font(.caption2)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Standard views")
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style.ink.opacity(0.12)).allowsHitTesting(false))
    }

    private func faceButton(_ face: ViewCubeFace) -> some View {
        let xs = face.polygon.map(\.x), ys = face.polygon.map(\.y)
        let left = xs.min() ?? 0, top = ys.min() ?? 0
        let width = (xs.max() ?? left) - left, height = (ys.max() ?? top) - top
        let shape = Facet(points: face.polygon.map { CGPoint(x: $0.x - left, y: $0.y - top) })
        let selected = camera.standardOrientation == face.orientation
        let fill = selected ? style.linear.opacity(0.29) : style.ink.opacity(0.08 + Double(face.facing) * 0.17)
        return Button {
            orient(face.orientation)
        } label: {
            shape.fill(fill)
                .overlay(shape.stroke(style.ink.opacity(0.40), lineWidth: 1))
                .overlay {
                    if face.facing > 0.28 {
                        Text(face.orientation.rawValue)
                            .font(.system(size: face.facing > 0.8 ? 9 : 7, weight: .semibold))
                            .foregroundStyle(selected ? style.linear : style.ink)
                            .lineLimit(1)
                    }
                }
                .frame(width: width, height: height)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help("Show \(face.orientation.rawValue.lowercased()) view")
        .accessibilityLabel("\(face.orientation.rawValue) view")
        .position(x: left + width / 2, y: top + height / 2)
    }

    private struct Facet: Shape {
        let points: [CGPoint]
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return path
        }
    }
}
