# Precision inspection and cutter access

Use **Model → Precision Inspection…** to check a machined bore or plan how to reach the back of a twisted propeller blade. Select a circular edge or face before opening the panel to start there. For a large assembly, type part of a name in **Filter bodies**.

Both studies use the selected body in its assembled position. **Export PNG…** saves the displayed report. Closing the panel discards the readings. Neither study changes the model or writes tolerances to a drawing.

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
- **Red** points have no clear approach among the candidates. Try a smaller tool or holder, adjust stickout or examine a single face with more samples.

Raise the tilt limit to **90°** and repeat. More of the blade now qualifies for indexed machining because the tool may approach at steeper angles to the surface normal. This limit describes a surface finish preference, independent of machine rotary travel.

The study distributes 24–1,200 samples by triangle area on the displayed mesh. Each point tests straight retraction of a ball cutter, cylindrical shank and rounded holder using swept capsules. Where no cardinal axis works, it tries the normal and four inclined alternatives up to about 26.6° from the normal, respecting the tilt limit. Choosing one face retains the rest of that body as obstacles. The blocked area is an estimate. Small features can fall between samples. A rounded holder approximation can miss a square shoulder. Verify actual tool geometry, machine limits, workholding, stock, neighboring parts, surface finish and continuous toolpaths separately.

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

`indexedCoverage` and `tiltedCoverage` are fractions from 0 to 1. The latter includes indexed samples. Read `setups`, `blockedMM2` and `recommendation` for planning. With `detail`, each contact includes a world position, normal, face ordinal, mode and a candidate spindle direction where reachable. Map ordinals to the catalog's `faces` list for a closer study.
