# Right-angle drives

Open [Nautilus](../Examples/275%20Nautilus%20Azimuth%20Thruster.maccad). Follow the input shaft through the upper bevel pair to the planetary stage. The lower bevel pair turns the drive back toward the propeller.

On a disposable copy, edit **Input pinion**. Under **Teeth**, change **Spiral Angle** from **20°** to **0°** and preview. The teeth straighten toward the same apex. The 96 mm pitch diameter at the large end, 67.2 mm pitch diameter at the small end and 32 mm bore stay fixed. Cancel the preview to keep the pair matched. To keep the change, also straighten **Upper spiral crown** before using the motor.

## Start with a complete pair

![Nautilus spiral bevel pair](../Examples/screenshots/275-spiral.png)

Choose **File → New**, then **Model → Right-Angle Drive…**. Pick **Bevel pair**, **Worm set** or **Differential**. The dialog shows the output speed as you change tooth counts or worm starts. With a 24-tooth driver, a 32-tooth wheel and a 30 rpm input, the bevel wheel turns at **−22.5 rpm**.

Choose **Preview Drive**. Check both placements and keep the change to add the gears and a motor together. Each solid has its own editable gear definition in History. A fixed-carrier differential includes two side gears and two spiders. The opposite side gear turns at the negative of the input speed.

## Build a bevel pair

Press **⌘K**, search for **Bevel gear** and open **Spur Gear**. Select **External** and choose **Bevel** under **Form**. These definitions reproduce the proportions of the upper Nautilus pair.

| Setting | Pinion | Crown |
|---|---:|---:|
| Teeth | 24 | 32 |
| Mate | 32 | 24 |
| Module | 4 mm | 4 mm |
| Axial width | 19.2 mm | 14.4 mm |
| Spiral angle | 20° | −20° |
| Pressure angle | 20° | 20° |
| Tooth thinning | 0.5 mm | 0.5 mm |
| Bore | 32 mm | 32 mm |
| Phase | 0° | 5.625° |

The large end sits at the local XY origin. The small end points along +Z. **Apex distance** is half the mate’s pitch diameter. Set axial width to the same fraction of that distance on each gear, up to 40%. Here both use 30%. The bore and keyway stay parallel to the shaft, so check **Maximum Bore** at the small end.

For a standalone pair, move the pinion with a **90° rotation about Y** followed by a **−64 mm X** translation. Move the crown **−48 mm along Z**. Both pitch cones point at the origin. Half a tooth pitch on the crown puts a gap opposite the first pinion tooth. In the motor editor, use the pinion as the **X** motor and the crown as a **Z** gear mate. One input turn drives **−0.75 turns** on the crown. The parallel-shaft Gear Mesh command cannot position this pair.

## Build a worm drive

Choose **External → Form → Worm**. Set **Diameter Factor** to **18**, **Module** to **2 mm**, **Length** to **24 mm** and **Starts** to **2**. This makes a 36 mm pitch cylinder with two threads and a 12.566 mm lead. Turn on **Left-hand worm** to reverse the hand.

Pair this with an external cylindrical wheel of **24 teeth**, **2 mm** module and **6 mm** width. Match the pressure angle. Set the wheel helix to the arctangent of signed starts divided by diameter factor. Here that is **6.340192°** for right hand or **−6.340192°** for left hand. Offset the perpendicular shaft axes by half the sum of pitch diameters, **42 mm**. Use **Worm wheel** as the driven motor stage. One worm turn advances the wheel by two teeth. A worm accepts one to four starts and up to twelve turns along its length. With a saved motor, pass the two gear body IDs and `oneTooth: true` to `maccad_check_drive` to inspect one pitch.

## Generate a placed drive through MCP

Call `maccad_gear_drive` without a document. Pass the returned `steps` array to `maccad_preview_plan` on an empty part. Supply the new document and revision, inspect the result and apply the plan. Include `motorRPM` to save one input revolution with the assembly.

~~~json
{
  "layout": "differential",
  "driverTeeth": 24,
  "wheelTeeth": 32,
  "moduleMM": 4,
  "faceWidthMM": 19.2,
  "spiralDegrees": 20,
  "driverBoreMM": 32,
  "wheelBoreMM": 32,
  "toothThinningMM": 0.5,
  "motorRPM": 12
}
~~~

- **differential** places two side gears on Z and two opposed spiders on X. Use even tooth counts. With a fixed carrier the output turns opposite the input.
- **bevel** places the first two gears only. Leave out `spiralDegrees` for straight teeth.
- **worm** uses `driverTeeth` as the diameter factor. Replace `spiralDegrees` with `wormStarts` and optionally provide `wheelWidthMM`. The planner sets the wheel helix and clocks both parts at their middle planes.

For one feature or an edit, use `maccad_spur_gear` with `bevelMateTeeth` and optional `helixAngleDegrees`, or signed `wormStarts`. Supply the complete definition when replacing a feature. Cross-axis forms support bores, keyways, phase and tooth thinning. Use cylindrical gears for integral hubs, spokes, profile shift or herringbone teeth.

## Check the fit

For the saved Nautilus assembly, the native solid clearance check measured **0.310–0.312 mm** on the upper pair and **0.292–0.311 mm** on the lower pair. These ranges cover four samples on each pair, taken at the start and at quarter, half and three-quarter tooth pitches. They describe those poses only.

Bevel teeth use equivalent involute sections on pitch cones. Opposite logarithmic spirals reference the same distance from the shared apex, so the teeth stay in phase across the face. Worms use an axial trapezoidal tooth section, and their wheels use cylindrical helical teeth. These are layout approximations. The motor computes speed and direction from shaft geometry and counts. It does not certify conjugate contact, a generated enveloping wheel, tooth strength or manufacturing clearance. Check the full motion for interference before using a design in the shop.
