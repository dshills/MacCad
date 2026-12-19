# Drive engineering

[MacCad](../README.md) · [Build right-angle gears](advanced-gears.md) · [Mechanical design](mechanical-design.md) · [Connect an MCP client](mcp.md#connect-a-client)

Follow the power through [Nautilus Azimuth Thruster](../Examples/275%20Nautilus%20Azimuth%20Thruster.maccad) from the input pinion to the propeller. Then see what keeps both output bearings in contact under thrust.

## Try the Nautilus study

1. Open the example and choose **Model → Drive Engineering…**. The panel starts with an independent Nautilus study in any document. Edits stay in the panel. **Reset to Nautilus** restores the preset.
2. In **Drive**, expand a stage to see the teeth, module, spiral, efficiency and tangential backlash. The initial motor supplies **12 N·m at 1,200 rpm**. The upper crown turns at **900 rpm**, the carrier at **225 rpm**, and the output at **125 rpm**. The 9.6∶1 reduction delivers **104.06 N·m** after roughly **146 W** of losses.
3. In **Shaft**, find the opposed **7208BW** bearings. The graph shows magnified deflection, with the peak of about **4.88 µm** at the overhung gear. A is the origin, B is 64 mm away, the gear is at −40 mm and the propeller load is at +131 mm. These correspond to model X coordinates of 74, 138, 34 and 205 mm respectively.
4. The gear adds about 275 N to the 1,200 N external thrust. With **250 N** pair preload, A carries radial load but loses axial contact. In **Limits**, set **Retained preload** to **100 N**. The baseline now fails this limit.
5. In **Shaft**, change **Pair preload** to **1,000 N**. The lighter seat now retains about **262 N**. Watch the estimated L10 for the limiting bearing drop from about **134,000 h** to **98,000 h** as load increases. These are comparison estimates under the assumptions below.
6. In **Search**, select **Mass** and choose **Compare Options**. The search checks all selected bearing pairs, materials, bores and preloads against your limits. Choose **Inspect** on a row to try its values in the study. Check the housing, shoulders, seals and shaft geometry independently before changing the model.

When the document contains named lengths, **Shaft → Use a Model Dimension** copies the current value of a chosen parameter into a station, span or through bore. Changing documents or editing geometry does not automatically update the panel.

## Build your own drive

Use **Add Stage** for up to eight stages. Type a positive input speed and torque. Each row shows the output speed magnitude, torque, watts lost, accumulated angular backlash and local tangential, radial and axial forces. Set efficiency as a fraction, such as 0.97. The preset uses 0.97, 0.96 and 0.97, with a hypothetical 0.06 mm operating clearance per mesh. The example solids use illustrative tooth thinning. Set the operating clearance independently for your design.

| Stage | Inputs | Reduction |
| --- | --- | --- |
| Parallel gears | Pinion and wheel teeth, transverse module, signed wheel helix | Wheel teeth / pinion teeth |
| 90° bevel | Same counts, outer module, signed wheel spiral, taper as a fraction of apex distance | Wheel teeth / pinion teeth |
| Worm | Starts, wheel teeth, module and signed wheel helix | Wheel teeth / starts |
| Fixed ring | Sun and ring teeth, 2–8 equally spaced planets | 1 + ring teeth / sun teeth |

The fixed-ring stage derives planet teeth from half the ring–sun difference and checks spacing and phasing. The reference uses a 20-tooth sun, four 20-tooth planets and a 60-tooth ring. Forces are per planet. Balanced carrier forces cancel when this is the last stage. For bevel loads, the wheel diameter at mid-face is the outer pitch diameter times `1 − taper/2`. A positive signed spiral adds to axial thrust in the local driven-wheel convention. Worm and bevel loads use pitch-circle approximations. For background, see the gear force diagrams in [KHK Technical Data](https://d2t1xqejof9utc.cloudfront.net/files/227482/gear_guide1.pdf?1634738312=#page=107).

Turn on **Open differential at output** to split the shaft power. Set **Left / carrier speed** to **0** to hold the left side still. The right side turns at twice carrier speed, **250 rpm** for Nautilus. Both sides receive equal torque after differential losses. The shaft and its bearings are analyzed upstream of the split.

## Read the comparisons

- **Shaft** uses the selected bearing bore as the outside diameter. The beam has uniform section and two rigid supports. A positive output radial force acts in the same plane as the gear radial force. The calculation includes the moment of off-axis gear thrust, integrates bending in two planes and samples deflection at 33 positions per span. Yield uses combined axial, bending and torsional stress on a smooth shaft.
- **Bearing reactions** use equal axial stiffness until one seat unloads. The screening load is radial reaction plus the adjustable axial multiplier times axial reaction. The same load P enters the static ratio C₀/P and ball-bearing basic life in hours, `10⁶ × (C/P)³ / (60 × rpm)`. A dash means no finite estimate. See [NSK bearing life](https://www.nsk.com/content/dam/nsk/am/en_us/documents/bearings-americas/Super-Precision-Bearings.pdf#page=97) and [7208BW ratings](https://www.nsk.com/engineering/7208bw-apn.html).
- **Search** checks a finite grid, up to eight distinct bores and eight distinct preloads per material and bearing. The Pareto list excludes a design if another feasible design matches or improves every objective and improves at least one. **Balanced** gives equal weight to normalized mass, cost, inverse yield factor, peak deflection and inverse bearing life across the frontier. Other rankings sort that same frontier by one objective. A rejected design may violate several limits.
- Shaft mass covers the distance between the outermost load and support stations. Cost combines stock cost per kilogram and two bearings at your assumed unit price. Enter prices in a consistent currency. Machining and other components are excluded.

These comparisons assume steady forward operation, ideal load sharing and small elastic deflection. Check actual bearing load factors, lubrication, preload, speed, fatigue, tooth contact, stress concentrations, transients and clearances separately. A design inside the study limits still needs engineering review.

## Run through MCP

Call `maccad_drive_engineering` with `{"action":"example"}` to obtain the complete preset, catalog, limits, grid and baseline report. All actions are read-only. Use `image:true` for a PNG of the baseline shaft response.

Repeat the preload exercise and try the stalled-left differential in one call.

```json
{
  "action": "analyze",
  "inputs": {"preloadN": 1000, "leftSpeedFraction": 0},
  "limits": {"minRemainingPreloadN": 100},
  "differential": true,
  "image": true
}
```

Read `report.result.remainingPreloadN`, `report.drive.differential.rightRPM`, `report.supportA`, `report.supportB`, `report.trace` and `report.notes`. To replace the full stage list, supply `stages` with `kind` (`spur`, `bevel`, `worm` or `planetary`), `driverTeeth`, `drivenTeeth` and `moduleMM` on each entry. Set `planets` explicitly for the required fixed-ring phasing.

Compare eight alternatives with the same 40 mm seat and a minimum retained preload.

```json
{
  "action": "optimize",
  "limits": {"minRemainingPreloadN": 100},
  "objective": "mass",
  "grid": {
    "bearings": ["6208", "7208BW"],
    "materials": ["steel"],
    "insideMM": [0, 14],
    "preloadN": [250, 1000]
  }
}
```

Four choices pass. Two reach the Pareto frontier. The lighter **7208BW** option with a 14 mm bore appears first. Use `search.rejectedBy` for failure counts and `search.alternatives` for the ranked rows. Set `limit` from 1 to 40. Use `balanced`, `mass`, `cost`, `strength`, `stiffness` or `life` for `objective`.

To use live parameters, pass the open `document` handle, current `revision` and a map such as `"bindings":{"insideMM":"bore","inputRPM":"speed"}`. Use length parameters for fields ending in `MM` and number parameters for other inputs. Supply each field either numerically or by binding. An optional `shaftMM` input must match a catalog seat. Set `bearing` to choose between equal-size bearings. The search grid varies candidate values independently of the baseline.

## Simulate a belt-driven spindle

Try a belt drive on the [Regent automatic](../Examples/247%20Regent%20Automatic.maccad). The choice of pretension affects both spindle speed and bearing load.

1. Work on a copy. Choose **Motion → Play Drive → Edit Drive**. In **Stages**, select **Quill · ground spindle** and enable **Rotor dynamics**. Keep the existing keys. They now turn the spring anchor. The spindle responds to the torque and carries its attached parts.
2. Leave center-of-mass inertia at **0.01 kg·m²**, spring at **2 N·m/rad** and damping at **0.08 N·m·s/rad**. Set **Backlash** to **2°**. Under **Weight and balance**, set gravity to **9.81 m/s²** and mass offset to **10 mm**. Leave mass at **1 kg**.
3. Under **Belt and supports**, set pitch radius to **25 mm**, pretension to **10 N**, span to **100 mm** and load position to **40 mm**. Select **Simulate** and trace the spindle. Choose **First slack** to see the belt reach its 0.5 N·m limit at about 3.236 s. Choose **Peak A** or **Peak B** to inspect a support at its highest sampled load.
4. Raise pretension to **25 N**. The slack span stays under tension. At the midpoint of the cycle, rotor speed increases from **63.55** to **96.68 rpm**, while the peak bearing A load rises from **13.60** to **31.11 N**. Compare a single cycle. The spindle can finish away from its initial angle or still be turning.

[![MacCad simulation of the Regent spindle reaching the belt tension limit](../Examples/screenshots/247-rotor.png)](../Examples/screenshots/247-rotor.png)

### Automate the spindle study

Read the saved drive with `maccad_motor` action `status`. On the spindle's `rotateTrack` stage, add the following `rotor` object. Use a single cycle of angle keys, omit `transmission`, and reverse key values for negative motion.

```json
{
  "inertiaKgM2": 0.01, "massKg": 1, "offsetMM": 10, "clockingDegrees": 0,
  "gravityMPerS2": 9.81, "driveNm": 0, "stiffnessNmPerRad": 2,
  "dampingNms": 0.08, "frictionNm": 0, "backlashDegrees": 2,
  "pitchRadiusMM": 25, "pretensionN": 10, "bearingSpanMM": 100, "loadStationMM": 40
}
```

Call `analyze` with that drive, the spindle's `bodyID` and `samples: 301`. The graph includes `peakA`, `peakB`, and, if reached, `firstBeltLimit` as a fraction of elapsed time. Multiply by `duration` for seconds. Each row includes the nearest solver state under `rotor`. Bearing forces are signed world XYZ vectors in newtons. Inspect a candidate before using `save` with the document revision. The [verification script](../Scripts/verify-rotor.py) demonstrates both trials, save, reopen, playback and PNG export.

### Interpret the result

- The rotor starts at rest. Direct torque is constant. Effective inertia is center-of-mass inertia plus mass times offset squared. Damping opposes shaft speed. Dry friction can hold the rotor still. The torsion spring engages after half the specified total backlash in either direction.
- Set both belt values to zero for a direct spring coupling. Otherwise the two parallel spans pull toward +Y for an X shaft, −X for Y and +X for Z. Torque is capped at twice pretension times pitch radius in metres. Demand is the unconstrained spring torque magnitude. A slack span flags the drive for review. This ideal limiter does not predict traction or recover permanent slip.
- Gravity acts in the rotation plane toward −Z for X and Y shafts and −Y for Z. Zero clocking places the mass down. Weight, belt pull and eccentric inertia act at a single axial station measured from A toward B. Positions outside the span produce overhung loads. The plots show magnitudes of the forces on the supports.
- This is a single-axis response to a prescribed drive clock. The spindle cannot slow the input motor or independently keyed shafts. The bearing model assumes rigid simple supports. Use a running drive of up to 60 seconds. Peaks and limit times come from the solver samples, independent of graph density. For rapid events, compare shorter studies and check the results separately before sizing hardware.

## Index a universal dividing head

Lay out **37 equally spaced cuts** on the [Universal Dividing Head](../Examples/283%20Universal%20Dividing%20Head.maccad). The worm turns 40 times per workpiece revolution. Each cut needs **40/37 crank turns**, or **one full turn plus three spaces** on the 37-hole circle.

1. Open **Model → Drive Engineering… → Dividing Head**. Enter a worm ratio of **40**, **37** divisions and the example's hole circles **27, 33, 37, 39**.
2. Set the sector arms to span **four holes including both ends**. Start in hole 1. After a full crank turn, count three spaces to hole 4. Move the trailing arm up to the new pin location.
3. Step through the cut positions. Cut 13 moves from hole 37 to hole 3, across the plate origin. The 37th move returns to hole 1 and closes the workpiece turn at 360°.
4. Try **30 divisions** with the same plate. The alternatives are one turn plus **9/27**, **11/33** or **13/39**. Select an alternative to put its circle first. The workpiece advances 12° either way.

![MacCad dividing head sector setup for 37 divisions](screenshots/dividing-head-index.png)

The calculator is independent of the assembly. Use `maccad_drive_engineering` without a document to get the exact setup and the native sector image.

```json
{"action":"index","divisions":37,"wormRatio":40,"circles":[27,33,37,39],"step":0,"image":true}
```

The zero-based `step` selects the current cut. `angleDegrees` and `nextAngleDegrees` are workpiece angles. Use those angles for the example's spindle motion. `turns` counts complete crank turns, `holes` counts additional **spaces**, and `sectorPins` counts both endpoints. The pin positions start at 1. For complete turns only, leave the pin at its original hole.

### When the plate has no exact circle

If your head supports differential indexing, enter the available change gears, one tooth count per physical gear. MacCad first checks every fixed-plate option. It then tries one external gear pair followed by two pairs on a compound train. Within each group it prefers a nearby reference count. All ratios are matched with integer arithmetic.

For example, try `{"action":"index","divisions":127,"circles":[16],"changeGears":[24,48,40,64]}`. The reference count is **128**. Advance five spaces on the 16-hole circle relative to the moving plate. Drive the plate **5/16 turn** in the crank direction per workpiece turn. Check the result by adding the plate motion to the relative crank motion, **127 × 5/16 + 5/16 = 40**.

In `differential.changes`, gears are listed from the work spindle to the plate, driver first. A negative `plateTurnsPerWorkTurn` means the plate turns against the crank. The calculated ratio assumes a direct work-spindle takeoff. Check the actual takeoff, idler direction, center distances, tooth compatibility and physical clearance separately.
