#!/usr/bin/env python3
"""Reproduce the synthetic Forma Scan Studio observations. All dimensions are mm."""

from math import pi, sin, cos
from pathlib import Path


def shoe():
    """Capture the R4 machined shoe's outer and four inner walls, leaving both ends open."""
    lines = ["# Forma dock shoe. Synthetic side-wall scan in mm."]

    def wall(path, first):
        for x, y in path:
            for z in (-14, -8):
                lines.append(f"v {x:.10f} {y:.10f} {z}")
        for i in range(len(path)):
            a, b = first + 2 * i, first + 2 * ((i + 1) % len(path))
            lines.extend([f"f {a} {b} {b+1}", f"f {a} {b+1} {a+1}"])
        return first + 2 * len(path)

    outline = []
    for i, (x, y) in enumerate([(26, 15), (-26, 15), (-26, -15), (26, -15)]):
        for j in range(9):
            angle = (i + j / 8) * pi / 2
            outline.append((x + 4 * cos(angle), y + 4 * sin(angle)))
    first = wall(outline, 1)
    for x in (-22, 22):
        for y in (-12, 12):
            first = wall([(x + 2 * cos(j * pi / 12), y - 2 * sin(j * pi / 12))
                          for j in range(24)], first)
    return "\n".join(lines) + "\n"


def grip(start, end, shift):
    """A crowned grip surface viewed from +Z, sampled on a 2 mm grid."""
    dx, dy, dz = shift
    for y in range(-20, 21, 2):
        for x in range(start, end + 1, 2):
            height = 12 - x*x / 400 - y*y / 80
            yield f"{x+dx} {y+dy} {height+dz:.2f}\n"


if __name__ == "__main__":
    references = Path(__file__).resolve().parents[1] / "Examples" / "references"
    references.mkdir(parents=True, exist_ok=True)
    (references / "360-shoe.obj").write_text(shoe(), encoding="ascii")
    (references / "360-grip.xyz").write_text("".join(grip(-40, 40, (0, 0, 0))), encoding="ascii")
    shifted = list(grip(0, 50, (10, 5, 2)))
    header = ("ply\nformat ascii 1.0\ncomment Synthetic second grip observation in mm\n"
              f"element vertex {len(shifted)}\nproperty double x\nproperty double y\nproperty double z\nend_header\n")
    (references / "360-grip-second.ply").write_text(header + "".join(shifted), encoding="ascii")
