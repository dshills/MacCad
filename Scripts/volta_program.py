"""Volta 346 robot program. Units are mm, joint degrees and seconds.

The vertical spindle checks the seated billet with a stand-off. The model
demonstrates transfer and gauging without simulating cutting or sending code.
"""
from math import acos, atan2, cos, degrees, hypot, sin


def _vertical(x, y, z):
    """Closed-form inverse for Volta's elbow-up branch and level gripper."""
    # The shoulder is 115 mm off the turntable axis. At home its arm leans
    # 245 mm backwards and rises 650 mm. The elbow-to-wrist span is 765 mm.
    a, b = hypot(245, 650), 765
    dx, dz = hypot(x, y) - 115, z + 325 - 440
    bend = acos((dx*dx + dz*dz - a*a - b*b) / (2*a*b))
    pitch = atan2(dz, dx) + atan2(b*sin(bend), a + b*cos(bend))
    home = atan2(650, -245)
    turn = degrees(atan2(y, x))
    # The -Z tool spin cancels base yaw. Keep the jaws parallel to Y at
    # every station, including the interpolated moves between these targets.
    return [turn, degrees(home - pitch), degrees(bend - home), 0,
            degrees(pitch - bend), turn]


def config(groups):
    """Return an editable RobotCell using Volta's named groups of body IDs."""
    def joint(name, pivot, axis, lower, upper, radius):
        return dict(name=name, pivot=pivot, axis=axis, kind="revolute",
                    lower=lower, upper=upper, radius=radius)

    def slide(name, axis, travel, parent=None):
        return dict(name=name, bodies=groups[name], axis=axis, lower=0, upper=travel,
                    **({"parent": parent} if parent is not None else {}))

    def box(name, minimum, maximum):
        return dict(name=name, minimum=minimum, maximum=maximum)

    joints = [
        joint("Turntable", [0,0,0], [0,0,1], -165, 165, 145),
        joint("Shoulder", [115,0,440], [0,1,0], -68, 90, 128),
        joint("Elbow", [-130,0,1090], [0,1,0], -88, 42, 113),
        joint("Forearm roll", [0,0,1090], [1,0,0], -180, 180, 105),
        joint("Wrist pitch", [635,0,1090], [0,1,0], -100, 100, 96),
        joint("Tool spin", [635,0,970], [0,0,-1], -270, 270, 60),
    ]
    # These fixed boxes and the arm's link capsules are planning proxies.
    # The door, spindle, fingers and transferred stock move independently.
    obstacles = [
        box("CNC left cheek", [-396,361,421], [72,961,1023]),
        box("CNC right cheek", [628,361,421], [1082,961,1023]),
        box("Left spindle rail", [79,433,841], [131,935,923]),
        box("Right spindle rail", [569,433,841], [621,935,923]),
        box("Machine tray", [-395,363,373], [1075,991,421]),
        box("Gauge left", [123,-614,497], [215,-526,588]),
        box("Gauge right", [485,-614,497], [577,-526,588]),
        box("Conveyor", [325,-132,405], [1279,132,471]),
    ]
    slides = [slide("Jaw A", [0,-1,0], 16, 5), slide("Jaw B", [0,1,0], 16, 5),
              slide("Door", [-1,0,0], 555), slide("Pallets", [-1,0,0], 210),
              slide("Cutter", [0,-1,0], 243)]
    pick = _vertical(635, 0, 540)
    # Split the first and last 12 mm of loaded vertical travel. A single
    # long joint-space chord could foul the 6 mm locator pins at each seat.
    pick_clear = _vertical(635, 0, 552)
    home = [0]*6
    staging = _vertical(385, 75, 720)
    opening = _vertical(380, 310, 680)
    above = _vertical(350, 570, 655)
    chuck = _vertical(350, 570, 540)
    chuck_clear = _vertical(350, 570, 552)
    park = [0, 0, 0, -18, 0, 0]
    gauge = _vertical(350, -570, 700)
    inspect = _vertical(350, -570, 540)
    gauge_clear = _vertical(350, -570, 552)
    steps = []

    def step(name, seconds, pose, *, grip=0, door=0, feed=210, cutter=0,
             carrier=None, wait=None, emit=None):
        item = dict(name=name, seconds=seconds, values=pose,
                    slides=[grip, grip, door, feed, cutter])
        if carrier is not None:
            item.update(load=0, carrier=carrier)
        if wait:
            item["waitFor"] = wait
        if emit:
            item["emit"] = emit
        steps.append(item)

    # Carrier 5 is the tool. Carrier -1 leaves the stock fixed on its seat.
    step("Descend to pallet", 1.2, pick, feed=0)
    step("Grip billet", 0.3, pick, feed=0, grip=16, carrier=5, emit="gripped")
    step("Clear pallet pins", 0.2, pick_clear, feed=0, grip=16, wait="gripped")
    step("Lift clear", 0.8, home, feed=0, grip=16)
    step("Index next pallet", 1.1, staging, grip=16)
    step("Enter aperture", 0.8, opening, grip=16)
    step("Center over chuck", 0.8, above, grip=16)
    step("Approach chuck pins", 0.6, chuck_clear, grip=16)
    step("Seat billet", 0.2, chuck, grip=16)
    step("Release to chuck", 0.3, chuck, carrier=-1, emit="seated")
    step("Lift fingers", 0.8, above)
    step("Withdraw through aperture", 0.9, opening)
    step("Clear the door", 1.0, staging, emit="clear")
    step("Close door", 0.8, park, door=555, wait="clear", emit="closed")
    step("Advance spindle", 0.7, park, door=555, cutter=243, wait="closed")
    step("Gauge billet", 0.4, park, door=555, cutter=243, wait="seated")
    step("Retract spindle", 0.7, park, door=555, emit="retracted")
    step("Open door", 0.8, staging, wait="retracted", emit="open")
    step("Re-enter aperture", 0.9, opening, wait="open")
    step("Center for unloading", 0.9, above)
    step("Lower fingers", 0.8, chuck)
    step("Grip checked billet", 0.3, chuck, grip=16, carrier=5)
    step("Clear chuck pins", 0.2, chuck_clear, grip=16)
    step("Lift from chuck", 0.6, above, grip=16)
    step("Withdraw billet", 0.9, opening, grip=16)
    step("Clear enclosure", 1.0, staging, grip=16)
    step("Traverse to inspection", 1.2, gauge, grip=16)
    step("Approach gauge pins", 0.6, gauge_clear, grip=16)
    step("Seat between sensors", 0.2, inspect, grip=16)
    step("Release for inspection", 0.3, inspect, carrier=-1, emit="delivered")
    step("Clear gauges", 0.9, gauge, wait="delivered")
    step("Return to pick", 1.2, home)

    cable = dict(kind="cable", anchors=[[-130,100,1150], [140,100,1190], [465,90,1160]],
                 radiusMM=9, bendRadiusMM=50, clearanceMM=5, slackMM=30,
                 lengthMM=650, obstacles=obstacles)
    return dict(arm=dict(joints=joints, toolTip=[635,0,765]),
                links=[groups[f"J{i}"] for i in range(1, 7)], slides=slides,
                loads=[dict(name="Billet", bodies=groups["Billet"], center=[635,0,540],
                            pickupTolerance=0.05)],
                obstacles=obstacles, steps=steps,
                routes=[dict(name="Forearm dress cable", parents=[2,3,3], route=cable)])
