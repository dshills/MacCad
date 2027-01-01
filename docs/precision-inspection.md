# Precision inspection and cutter access

Use **Model → Precision Inspection…** to check a machined bore or plan how to reach the back of a twisted propeller blade. Select a circular edge or face before opening the panel to start there. For a large assembly, type part of a name in **Filter bodies**.

The panel uses the selected body in its assembled position. **Export PNG…** saves the displayed report. Closing the panel discards inspection readings. **3D PMI** saves design requirements on the model independently of shop drawing annotations.

## Attach tolerances to a bore

Open a copy of [02 Counterbored Mounting Plate](../Examples/02%20Counterbored%20Mounting%20Plate.maccad). Choose **Model → Precision Inspection… → 3D PMI** to add product manufacturing information.

1. Pick the **Ø5.2** rim at **(12, 12, 0)**. Name the definition **Pilot bore**. Select **Position** with **0.03 mm** tolerance.
2. Enable **Use datum frame**. Choose the bottom as A, left end as B and front as C. The planes face −Z, −X and −Y. The plate’s origin is where they intersect.
3. Choose **Hole at MMC** and enter lower and upper deviations of **0** and **0.035 mm**. Set the required **Finish Ra** to **0.8 µm**. Click **Preview**. Rotate the view to identify the highlighted rim, then click **Save Definition**. Save the document.
4. Change `bore_diameter` to **6 mm**. Reopen **3D PMI**, select **Pilot bore** and preview again. The limits move from **5.200–5.235** to **6.000–6.035 mm**. The virtual diameter is **5.970 mm**. The saved geometric tolerance, deviations and finish remain unchanged.
5. **Use for inspection** transfers the control and datum references to **GD&T**. Supply actual readings there. **Export PMI → JSON…** writes the current nominal geometry and requirements for every saved definition. Export stops if any reference is unavailable. Reconnect the rim or datums with **Update Definition**, or remove the entry.

![MacCad 3D PMI view showing a rim and datum-controlled tolerance on the counterbored plate](screenshots/pilot-bore-pmi.png)

MacCad attaches the requirement to a full circular rim by body and geometry ID. The highlighted rim identifies the controlled diameter. Specify finish on its associated machined surface. The frame uses three perpendicular planes or an axis, shoulder and clocking reference. With no datums the rim orientation and assembly origin form a local study frame. Review datum choice, surface extent and drawing conventions before sending a part to manufacture.

### Check a spindle fit

On a copy of [291 Leonardo Wheel Spindle](../Examples/291%20Leonardo%20Wheel%20Spindle.maccad), save two definitions at **Ø28**. Use **Perpendicularity**, **0.005 mm** tolerance and **Ra 0.4 µm** for both. On **Ground spindle** choose **Shaft at MMC**, deviations −0.020 and 0 mm. On **Front inner race** choose **Hole at MMC**, deviations 0 and +0.015 mm. Select **Ground spindle** under **Compare fit** and preview the race.

The minimum diametral clearance is the smallest bore minus the largest shaft. The maximum is the largest bore minus the smallest shaft. Here the size range gives **0–35 µm** clearance. Applying the two **5 µm** geometric allowances gives **−10 µm** of virtual clearance. That flags a possible fit problem even when both sizes are within limits. This worst-case comparison assumes coaxial placement. Check alignment, datum compatibility and real contact separately.

### Automate the inspection handoff

Use [the native MCP verification script](../Scripts/verify-manufacturing-definition.py) to reproduce both exercises on copies. Send the document handle and current revision to `maccad_manufacturing_definition`.

- Look up `body`, `rim` and any three ordered `datums` using `maccad_precision`. For `action: "preview"` or `"save"`, add `name`, `control`, `toleranceMM`, `deviationsMM` as a signed pair, `raMicrometers` and optionally `condition` of `hole`, `shaft` or `regardless`. Supply an existing `definitionID` to update it. Save and remove are undoable. Save the document to persist.
- Use `list` for authored entries and `inspect` with a `definitionID` for live geometry. Inspect, preview and save accept `image: true` with optional `angleDegrees`. Add a saved `mateID` for the MMC comparison. Use `remove` with a `definitionID` to delete one entry.
- `export` resolves every saved reference in the current revision and returns `package`. Supply an absolute `.json` `path` to write a file. `MacCad.PMI/1` carries the document ID, revision, assembled target and datum geometry, frame axes, nominal coordinates in that frame, manufacturing controls and size limits. For [verified STEP AP242](inspection-and-exchange.md#exchange-tolerances-with-step-ap242), give the same action an absolute `.step` or `.stp` path. The `verifiedAP242` receipt counts annotated bodies, definitions and bytes. Reopen with `maccad_import_step` and list the definitions to retrieve their new IDs.

## Predict endplay from actual faces

Compare two [Leonardo wheel spindle](../Examples/291%20Leonardo%20Wheel%20Spindle.maccad) races before accepting a tolerance. This exercise treats their axial widths as two independent dimensions in a simplified fixture. It does not solve bearing contact.

1. Open **Model → Precision Inspection… → Stack**. Choose **Front inner race** and its two end planes at Y = −18 and 0 mm. Choose **Add**, enter **−0.015** and **+0.015 mm**, then **Add face pair**.
2. Choose **Front outer race**, the same two Y locations, **Subtract**, **−0.005** and **+0.005 mm**. Add this pair. Every term must use a different plane pair, aligned with the same measurement axis.
3. Set the acceptance range to **−0.010 … +0.010 mm**. Switch on **Linear preload** and enter **2,000 N/mm**. Choose **Analyze stack**. The nominal difference is zero. Manufacturing limits permit **0.020 mm** endplay at one extreme and **40 N** of compression at the other.
4. The inner race contributes **90%** of the variance. Remove the pairs and halve their deviations to **±0.0075** and **±0.0025 mm**. Recheck the study. Its worst case now just meets both limits.

![MacCad axial stack histogram and sensitivity ranking](screenshots/leonardo-axial-stack.png)

The study resolves the selected planes on the current assembled solids. Add available space, subtract occupied lengths. A positive balance means endplay. A negative balance means interference. Optional preload is interference multiplied by the supplied linear stiffness. Verify the actual force law and load path before relying on this estimate.

Worst case uses the signed dimensional endpoints. By default, root-sum-square statistics assume independent lengths centered at each tolerance midpoint. **Normal** treats the endpoints as ±3σ, so random samples can fall outside manufacturing limits. **Uniform** stays within them. A fixed seed makes comparisons repeatable. A high simulated yield does not guarantee that every permissible assembly fits. The suggested correction first scales deviations, then shifts the signed nominal. Analysis leaves the solids unchanged.

For MCP, obtain the plane IDs with `maccad_precision` and call `maccad_stack_analysis` with `revision`, ordered `terms` and `targetMM`. Each term supplies `body`, `firstFace`, `secondFace`, `direction` (`add` or `subtract`) and `deviationsMM`. Optional inputs include `stiffnessNPerMM`, `distribution`, `samples`, `seed` and `image`. [Run both cases on a copy](../Scripts/verify-stack-analysis.py).

### Compare matched races and save a stack

Using the revised dimensions from step 4, open **Independent process** under each race and enter **Fixture** for both. Choose **Normal ±3σ** and **Analyze stack**. The model now assumes both race widths respond to the same process variation. Because one subtracts from the other, the predicted standard deviation falls from 0.00264 to 0.00167 mm. The worst-case limits remain ±0.010 mm. Enter **Matched races** and choose **Save stack**, then save the document. Change `bearing_width` from 18 to 22 mm. Use **Load** and **Analyze stack** to remeasure the current solids. Both spans grow by 4 mm, so the nominal difference stays at zero. Replace a missing face pair before updating the study.

Use a shared name only for dimensions that move together in exactly the same standardized direction. Different groups vary independently. A term can override the distribution, but all members of a group must agree. Group variance is allocated by tolerance width. The predicted Cpk is the distance from the mean to the nearer specification limit divided by three process standard deviations. It appears for nonzero all-normal models and does not establish measured process capability.

In MCP, add `processGroup` and optional `distribution` to each term. Use `maccad_tolerance_studies` with `action: "save"`, a `name`, current revision and the same stack inputs to store or replace a chain. Use `maccad_stack_analysis` with only document and revision to list definitions, or include `name` to remeasure one. Use `action: "remove"` and the name on `maccad_tolerance_studies` to delete it. Each edit supports Undo.

In the local v0.59 preview, choose **Virtual Production…** from Stack to [test thermal growth, paired readings and movement](virtual-production.md) on the same face pairs.

## Check the Nautilus hub

1. Open **Nautilus**. Choose **GD&T** and **Hub race 3**. Pick a **Ø70** rim, leave **Position** selected and click **Check nominal**. The model supplies the nominal center and diameter. The status stays **Unmeasured** until you enter measurements.
2. For a practice check, set **Tolerance** to **0.10 mm**, enable **Compare measurements** and enter **Near ΔX** of **0.036** and **Near ΔY** of **0.048 mm**. Click **Compare**. The center lies 0.060 mm from nominal. Position uses a diametrical zone, so the deviation is **0.120 mm** and the result fails by **0.020 mm**.
3. Try **Hole at MMC** with limits of **70.00–70.20 mm** and a measured diameter of **70.04 mm**. The extra 0.04 mm of clearance increases the allowable deviation to **0.140 mm**. Change the measured size to **70.22 mm** to see the separate size failure. These illustrative readings and limits are for practice.

### Establish a datum frame

Without datums, the frame passes through the assembly origin with Z normal to the rim. Enable **Use datum frame** to specify A, B and C on the same body. Each measured rim must be distinct from the datum references, with its axis parallel to frame Z. Use one of these arrangements.

- **Three perpendicular planes** give an origin at their intersection. A establishes +Z, B sets +X and C locates the remaining coordinate. Try the top and two adjoining side faces of **02 Counterbored Mounting Plate**.
- **Axis, shoulder and clocking feature** use the centerline of a circular rim for A, a perpendicular shoulder plane for B and a separate off-axis rim for C. The origin is where the axis crosses the shoulder. +X points toward C when viewed along the axis.

Both frames are right-handed. Enter measured **errors relative to nominal** in the resulting XY plane. Include the far end to check both centers. Position reports twice the larger radial error. Perpendicularity uses the distance between the two XY offsets and allows the zone to translate. The two-center check assumes a straight axis. At maximum material condition (MMC), an in-size hole gains the difference above the lower limit. A shaft gains the difference below the upper limit.

For **Circular runout**, enter signed radial indicator readings taken around one circle relative to the reference axis. For **Parallelism**, enter heights measured relative to the datum plane. Separate 3–4,096 values with spaces or commas and use a decimal point. Both checks report the highest reading minus the lowest. For example, `0.07 -0.04 0.01` spans **0.11 mm**. Results describe the supplied samples. The panel does not fit measured datums, inspect intervening geometry or certify compliance with a standard.

## Plan a propeller setup

Choose **Tool access** and **Blade 1 · swept foil**. Set **Surface** to **Entire body**. Use an **8 mm** ball end mill, **40 mm** stickout, **24 mm** holder, **240** samples and **28°** maximum tilt from the local surface normal. Click **Check access**.

- **Mint** points have a clear approach along at least one of ±X, ±Y or ±Z. The ranked list adds the orientation that reaches the most remaining samples. Each bar shows cumulative coverage. The axis points from cutter toward spindle.
- **Amber** points need an inclined approach among those tested. Consider an indexed 3+2 setup for a patch with similar directions or five-axis finishing where they change continuously.
- **Violet** points need review. At least one approach has a small overlap that the mesh cannot resolve. MacCad excludes these points from coverage and setup suggestions.
- **Red** points are obstructed on every tested approach. Try a smaller tool or holder, adjust stickout or examine a single face with more samples.

Raise the tilt limit to **90°** and repeat. More of the blade now qualifies for indexed machining because the tool may approach at steeper angles to the surface normal. This limit describes a surface finish preference, independent of machine rotary travel.

The study distributes 24–1,200 samples by triangle area on the displayed mesh. Each point tests straight retraction of a ball cutter, cylindrical shank and rounded holder using swept capsules. Where no cardinal axis works, it tries the normal and four inclined alternatives up to about 26.6° from the normal, respecting the tilt limit. Choosing one face retains the rest of that body as obstacles. Blocked and uncertain areas are estimates. On cylindrical walls with a matching circular edge, MacCad checks tangency against the cylinder. Other overlaps within the estimated facet error (up to 0.2 mm) need review against the exact surfaces. Small features can fall between samples. A rounded holder approximation can miss a square shoulder. Verify actual tool geometry, machine limits, workholding, stock, neighboring parts, surface finish and continuous toolpaths separately.

## Repeat through MCP

Both read-only tools take the live `document`, `revision` and `body` ID. Refresh references after editing. Request `image: true` for the same PNG as the panel.

**maccad_precision** with just those three fields lists `rims`, `planes`, `faces` and total `counts`. Use a zero-based `offset` and `limit` of 1–500 to page all lists together. Pick the Ø70 rim's `id` from Hub race 3. Add the following fields to compare the practice readings.

```json
{
  "rim": "<rim id>",
  "control": "position",
  "toleranceMM": 0.1,
  "offsetMM": [0.036, 0.048],
  "condition": "hole",
  "limitsMM": [70, 70.2],
  "measuredDiameterMM": 70.04,
  "image": true
}
```

Optional `datums` takes three IDs in A, B, C order. Use `farOffsetMM` for a second center, required for measured `perpendicularity`. The `condition` choices are `regardless`, `hole` and `shaft`. For `circularRunout` or `parallelism`, supply `readingsMM` in place of offsets and size data. The result includes the frame, nominal coordinates, status and applicable measurement, bonus, size and margin fields.

**maccad_cutter_access** accepts these additional fields for the blade study. Optional `face` takes an ID from the catalog.

```json
{
  "diameterMM": 8,
  "stickoutMM": 40,
  "holderMM": 24,
  "maximumTiltDegrees": 28,
  "samples": 240,
  "detail": true,
  "image": true
}
```

`indexedCoverage` and `tiltedCoverage` are fractions from 0 to 1. The latter includes indexed samples. Read `setups`, `blockedMM2`, `uncertainMM2` and `recommendation` for planning. Contacts with mode `uncertain` have no suggested direction and count toward neither coverage nor blocked area. With `detail`, each contact includes a world position, normal, face ordinal, mode and a candidate spindle direction where reachable. Map ordinals to the catalog's `faces` list for a closer study.
