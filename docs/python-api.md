# MacCad Python API

Build a fixture plate with six counterbored holes, then turn it into a family of parts. Open **Model → Script Studio…** in an empty MacCad document, paste the code and choose **Preview**.

```python
from maccad import *

title("Indexing fixture")
width = parameter("width", 120, 100, 180, 5, label="Plate width (mm)")
count = parameter("count", 6, 4, 12, 1, label="Mounting holes")
finish = choice("finish", ["turnedAluminum", "anodizedBlue", "turnedBrass"])

plate = Box(width, 90, 12, radius=5, name="Fixture", material=finish)
plate.hole(18)
plate.holes(BoltCircle(count, 60), 6, counterbore=(11, 4))
view("Machined face", (0, 0, 0), 90, -56, 35)
show(plate)
```

Set **Mounting holes** to **8**. The holes now sit 45° apart on the same 60 mm pitch circle. Change **Plate width** to **150**. The two ends move out 15 mm each while the center bore and bolt pattern stay put. Select **Apply** and save to keep the script with the model. See [Script Studio](script-studio.md) for editing, debugging, recording and batch export.

## Shapes and operations

Lengths are in millimeters. Positions use world coordinates. A shape's `center` defaults to `(0, 0, 0)`. All constructors add bodies immediately. `show(plate)` checks the plate is still active and leaves other active bodies visible.

| Call | Result |
| --- | --- |
| `Box(width, depth, height, radius=0, angle=0)` | Dimensions along X, Y and Z. The chosen axis sets the extrusion direction. Rounded corners use six straight segments per quarter turn. Angle rotates the profile in radians on XY for Z, YZ for X, or XZ for Y. |
| `Cylinder(diameter, height, bore=0, taper=1)` | Round stock or tube. Set taper to the end diameter divided by the starting diameter. A tube keeps a constant wall thickness. |
| `Gear(teeth, module, width, bore=0, phase=0, rim=0, thinning=None)` | Spur gear with 0.5–5 mm module and phase in radians. Use 18–60 teeth for a standard external gear. Set a 0.1–1,000 mm rim for an internal gear with 34–60 teeth and no bore. Tooth thinning in mm defaults to 20% of the module and can range from zero to 25%. |
| `LeadScrew(diameter, pitch, length, starts=1, family="trapezoidal", hand="right")` | Threaded shaft. Also accepts `"acme"` and `"left"`. Use 1–4 starts, pitch 0.5–6 mm and diameter from three pitches to 50 mm. Length spans 5–14 pitches, up to 10 for three or four starts. |
| `MatchingNut(screw, length, clearance)` | Start the screw at Z = 0 with `center=(0,0,length/2)` using the shaft length. Create the nut before moving either part. Its axis sits at X = diameter + 2 × pitch. Nut length spans 4.75–8 pitches (up to 6 for three or four starts), at least one pitch shorter than the screw. Radial clearance spans 2.5–10% of pitch. For an example see [Scatto](scatto.md). |

Pass `name=` and `material=` as keywords. Except for the matching nut, shapes also accept `center=` and `axis=` and default to `axis=Z`. Choose `X`, `Y` or `Z`. A cylinder can also follow an arbitrary direction vector.

- `plate.hole(8, at=(15, 0), depth=5)` drills from the positive end toward the negative end. Omit depth for a through hole. Add `counterbore=(diameter, depth)` for a wider, shallower recess.
- `plate.holes(Grid(3, 2, 25, 20), 5)` drills two rows of three holes. Both `Grid(columns, rows, dx, dy)` and `BoltCircle(count, diameter, phase=0)` return pairs of offsets from the body's center in its axis plane. Phase is in radians. You can supply your own list of pairs. Holes use the original stock length and world-aligned profile axes, independent of the box angle.
- `plate.cut(tool)`, `plate.join(hub, boss)` and `plate.intersect(tool)` update the target and consume the tools. For example, create a crossing cylinder and use `cut` for a transverse bore.
- `plate.move((0, 0, 20))` translates the plate 20 mm along Z. All of these body operations return the updated target.

### Finishes, views and motion

Use a preset such as `"turnedBrass"`, `Aluminum.brushed` or `Steel.ground`. For custom enamel try `plate.material = color("#1468BC", metallic=0.3, roughness=0.25, texture="enamel")`. Metallic runs from 0 to 1 and roughness from 0.01 to 1.

`group("Headstock", distance=40, direction=X)` assigns subsequent features to a component and defines its exploded offset. Start another group to switch components. `joint("Spindle", axis=X, pivot=(0,0,0), ratios=(1,0,0))` attaches subsequent bodies to a rotary joint. Pass `linear=True` for a slide, or `parent=` with a previous joint's returned index for a child joint. Use `fixed()` to resume stationary geometry. Group and motion assignment are independent.

`view("Hero", (0,0,0), 90, yaw=-56, pitch=24)` saves a perspective view with a center and approximate framing half-size. Camera yaw and pitch use degrees. Additional options include `exposure`, `explodedPercent`, `gradientStart`, `gradientEnd`, `lightRotation` and `rimIntensity`. Explore [Fabrica's source](../Examples/scripts/384-fabrica.py) for named assemblies, motion and alternate finishes.

## Design reusable controls

Use `parameter(name, default, min, max, step=1, label=None)` to set a range. If the default, bounds and step are whole numbers, the control accepts whole numbers. `choice(name, choices, default=0, label=None)` returns the selected **string**. The stored value and the value passed through [MCP](mcp.md) are the zero-based **index**. Keep names unique and stable so saved settings still match.

For a reusable tool, decorate one function and give its arguments numeric defaults. Each omitted argument becomes a control. Explicit arguments stay fixed. Use ordinary undecorated helper functions inside loops.

```python
from maccad import *

@feature("Drive gear")
def wheel(teeth=32, bore=8):
    return Gear(teeth, 1.5, 10, bore=bore, material="turnedBrass")

show(wheel())
```

Changing a dimension preserves generated identities within a script's namespace. Identity depends on group, body name and occurrence. Name distinct parts individually so inserting a differently named part leaves the others stable.

## Recorded workflows

Use separate scripts for generated geometry, recorded commands and edits to existing models. **Record Macro** produces `command(name, arguments, alias=None)` calls. Arguments are dictionaries of plain values, lists and dictionaries. An optional alias names a plan result. The native modeling plan validator checks the operations before application. Start with a recording to see the required arguments for a sketch or extrusion.

For a model that already has a parameter named `pitch` and a body named `Hub`, try these edits together.

```python
from maccad import *

model_edit("pitch", 5)
finish_body("Hub", "turnedSteel")
```

## Python outside MacCad

[Scripts/maccad.py](../Scripts/maccad.py) uses only the Python standard library. For trusted code run Python with the repository's `Scripts` directory on the import path. The app also bundles the module under `Contents/Resources/ScriptStudio`. This example writes an initial MacCad package into a **new** directory. Open it in MacCad to rebuild and check the native geometry.

```python
from pathlib import Path
import json
import maccad as cad

cad.reset()
part = cad.Cylinder(42, 15, bore=18, material="turnedBrass")
folder = Path("Spacer.maccad")
folder.mkdir()
(folder / "manifest.json").write_text(json.dumps(cad.show(part)), encoding="utf-8")
```

To evaluate a shared script as Script Studio does, call `cad.run(source, values={"count": 8}, namespace=uuid_string)` with a UUID string you retain across variants. The result includes `manifest`, `controls`, `lines` and `log`, or an `error` and `line`. Pass `stopLine` to pause before a statement. The Python worker produces a proposed feature history. Native rebuild and collision checks happen in MacCad.

### Script Studio language limits

Studio interprets a bounded subset. It accepts `from maccad import *`, arithmetic, comparisons, conditionals, top-level functions, simple f-strings, lists, tuples, dictionaries, indexing, unpacking and bounded `for` loops. Helpers include `print`, `range`, `enumerate`, `len`, `sum`, `min`, `max`, `round`, `abs`, `int`, `float`, `str`, `pi`, `tau`, `sin`, `cos`, `tan`, `atan2`, `degrees`, `radians`, `sqrt`, `floor` and `ceil`.

Studio has no general imports, file access, network access, arbitrary Python execution or `while` loops. Keep source within 128 KiB, use up to 128 controls, and limit sequences to 2,048 items. Each run has a work budget and a ten-second worker deadline. Running a file directly in Python bypasses Studio's restrictions. Only run trusted scripts that way.

## Use the native application from trusted Python

Script Studio needs Python 3.9 or later. MacCad includes the API and client modules. It uses your installed interpreter. It checks `/opt/homebrew/bin`, `/usr/local/bin`, the current system-wide Python.org installation, then Command Line Tools and Xcode. Select the Python menu under **Script Studio** to inspect paths or switch interpreters for this session. The exact Python version appears after preview. If none is available, install Python 3.9 or newer and reopen the sheet. A saved model opens as native geometry even on a Mac without Python.

For a headless study from a terminal or an IDE, put the repository’s `Scripts` directory or the app’s `Contents/Resources/ScriptStudio` directory on your Python import path. The following script compares three bore sizes by native solid volume and writes a STEP file in the working directory.

```python
import maccad as cad

source = """from maccad import *
@feature("Bush")
def bush(bore=10):
    Cylinder(24, 20, bore=bore, name="Bush")
bush()"""

with cad.document() as doc:
    doc.preview(source)
    rows = doc.study("bore", [8, 10, 12])
    valid = [row for row in rows if row["valid"]]
    best = min(valid, key=lambda row: row["summary"]["volumeMM3"])
    doc.apply(doc.preview(bore=best["value"]))
    doc.export("Bush.step")
    doc.save("Bush.maccad")
```

For an alternate app build pass `app="/path/to/MacCad.app"`. Pass a saved package as the first argument to work on a disposable copy. Choose a fresh output path to persist the result. Use `doc.script("document")` to read the saved generator, `doc.check_assembly()` for multi-body interference and `doc.session.edit(...)` for other revision-aware [MCP tools](mcp.md). Volume alone says nothing about minimum wall, strength or fit.
