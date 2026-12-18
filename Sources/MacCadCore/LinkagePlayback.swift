import Foundation
import MacCadSketch
import simd

extension AssemblyMechanism {
  /// Continue a saved cam cycle from a committed pose. The new hinge
  /// reference already includes the lift at the selected input angle.
  public func at(_ frame: LinkageStudy.Frame, drivenBy source: LinkageStudy) -> Self {
    var result = at(frame)
    guard var saved = study, saved.drivers == source.drivers else { return result }
    for i in saved.drivers.indices {
      let driver = saved.drivers[i]
      guard var cam = driver.cam else { continue }
      let start = (cam.startDegrees - frame.degrees * driver.ratio)
        .truncatingRemainder(dividingBy: 360)
      cam.startDegrees = (start < 0 ? start + 360 : start).truncatingRemainder(dividingBy: 360)
      saved.drivers[i].cam = cam
    }
    result.study = saved
    return result
  }

  /// Assembly meshes already include the solved initial frame. Apply only
  /// the difference, including when a sweep starts from a committed pose.
  public func playback(_ frame: LinkageStudy.Frame, relativeTo start: LinkageStudy.Frame) -> [CADID:
    MotorDrive.Motion]
  {
    var result = [CADID: MotorDrive.Motion]()
    for i in groups.indices where frame.poses.indices.contains(i) && start.poses.indices.contains(i)
    {
      let a = start.poses[i].placement
      let b = frame.poses[i].placement
      let q = simd_normalize(b.rotation * a.rotation.inverse)
      let rotates = simd_length_squared(q.imag) > 1e-28
      let pose = MotorDrive.Motion(
        pivot: .zero, axis: rotates ? q.axis : [0, 0, 1], angle: rotates ? q.angle : 0,
        translation: b.translation - q.act(a.translation), carrierPivot: nil)
      for id in groups[i].bodies { result[id] = pose }
    }
    return result
  }
}
