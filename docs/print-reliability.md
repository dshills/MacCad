# Will the printed parts fit?

**Local preview · v0.60** · [Print Studio](print-studio.md) · [Five bench projects](print-bench.md) · [Build Scatto](scatto.md) · [MCP](#run-it-through-mcp)

The planet gears in [Scatto](../Examples/392%20Scatto%20Planetary%20Gearbox.maccad) have 10 mm bores and ride on 9 mm pins. On screen the 0.50 mm radial gap looks generous. How much survives if a particular machine prints holes small and pins large?

## Try Scatto without a printer

1. Open **Help → Example Gallery**, search for **392** and save a copy. Choose **File → Print Studio…**. Keep the original visible bodies in the plan. For a faster study, plan just **Planet 1** and **Carrier**.
2. Open **Print Reliability…**. Choose **As modeled (+Z)**. Check **Planet 1** as the opening and **Carrier** as the mate. Choose **Rotating**, leave **Specify design gap** off and measure along X with a 9 mm mate and zero first-layer edges.
3. Set the acceptable gap to **0.38–0.60 mm per side**, the target to **95%** and the maximum change to **0.30 mm**. Use 10,000 prints and seed 29. Select script input `pin` and adjust **Pin diameter**.
4. Turn on **Practice · synthetic readings**, then **Run virtual prints**. The example gives **6,198 in range**. Replay print 3. A 0.50 mm gap shrinks to about 0.37 mm. The feature errors account for most of the loss.

![Scatto fit study, including the first rejected print and the proposed pin edit](screenshots/scatto-reliability.png)

5. Choose **Review in Script Studio…**. Inspect the proposed 8.92 mm pin before applying it to the copy. A 0.08 mm diameter change adds 0.04 mm on each side. Open a fresh plan, check the new mate width and repeat the same practice run. MacCad measures 0.54 mm and all 10,000 simulated fits pass. Undo restores the original recipe.

Practice uses 24 artificial rows per direction. It leaves your readings alone. Those percentages describe the exercise only. Keep the original geometry until you have measurements for your own process.

## Measure your printer

Print the [387 calibration plate](print-bench.md#387--intelligent-calibration-plate) and let it cool. Choose the printer, filament, nozzle and layer height in Print Studio. Select the direction you are characterizing in Print Reliability and choose **Printer fingerprint… → Gauge**. Use a distinct profile or material name for a different machine, spool or process you want to track separately.

![The printer fingerprint sheet with six gauge measurements and the local history summary](screenshots/printer-fingerprint.png)

Enter the actual X, Y and Z spans of the 40 × 40 × 20 mm frame, the 10 mm pin, the 10.30 mm center hole and the first-layer excess **per side**. Use printer axes and take both diameters along X above the first layer. **Record gauge** removes the X scale contribution from both diameter errors. Record independent prints, keeping each print’s measurements together.

For prepared data, **CSV** expects this header and one row per print.

```csv
outsideMM,holeMM,footMM,xPercent,yPercent,zPercent
```

Outside and hole errors are signed full-width residuals after scale removal. A negative axis percentage means shrinkage. Enter first-layer spread as a positive distance per edge. Keep readings separate for each direction. History lives on this Mac. Clearing history affects only the selected setup and direction.

## Read a result

- **Choose the interface.** Double-click a solid in the plate view to choose the opening. Two printed parts share one measurement row. One printed opening with **External part** assumes a dimensionally fixed mate. For separated parts, a nonlimiting pair of faces or a particular radial fit, specify the design gap explicitly. MacCad rejects overlapping solids.
- **Check the geometry.** The automatic distance is the closest separation anywhere on the two solids. On Scatto a pin below 8.90 mm makes the 0.55 mm web clearance the closest distance. For the radial study then enter half the bore minus half the pin diameter.
- **Set the limits.** Use per-side distances for sliding, rotating, hinge, snap, thread and gear fits. Count only edges where the flared first layer touches the interface. Gear studies assume two external flanks. These are static gap estimates. Check motion, tooth contact, snap flexure and thread engagement separately.
- **Compare the six directions.** Blue means more evidence is needed. A direction needs at least five matching observations to simulate. Red flags an oversized layout or fewer than half the fits in range. Green requires the lower simulation bound to meet the target and no matching failed physical trials. Amber calls for review. The 95% bounds describe random sampling from the available rows. More simulated prints cannot make up for missing physical measurements.
- **Choose a layout.** Check bed contact, plate count and overhang. The support estimate assumes 15% fill under projected overhangs at half part height. **Use direction in layout** resets individual overrides and replans all parts. Check the final plate and supports in your slicer.
- **Try a correction.** MacCad searches in 0.01 mm steps within your limit and retests an improvement with another seed. A gap input moves one for one. A bore diameter moves twice as far and a pin diameter moves twice as far in the opposite direction. Choose only a script input with that relationship. For other models, edit the corresponding feature manually. Remeasure after the rebuild.

## Close the loop

Give the interface a distinct **Trial label** such as `Scatto carrier`. With the real profile selected, use **Printer fingerprint… → Fit result** to record the nominal and measured gaps per side and whether the parts actually worked. A negative measured gap represents interference. Turn practice off and rerun. Each matching fit trial contributes one measured gap in place of a synthetic error for that row. The pass count is reported separately. A failed trial keeps even a promising simulation under review. Match the label, fit kind and nominal gap to reuse the result.

## Run it through MCP

Use the full catalog or `--mcp-tools printing` with a disposable document. Supply its handle and current revision. The [Scatto verification script](../Scripts/verify-scatto-fit.py) runs all six models headlessly. The [Orbita workflow](../Scripts/verify-print-reliability.py) exercises measurements, replay, trial isolation and clearing on a temporary profile.

1. For real measurements, call `maccad_printer_fingerprint` with `action: "append"`, `orientation: "upright"` and your profile. Supply one of `gauge`, `readings` or `csv`. The gauge fields are `measuredAxes` in XYZ order, `measuredOutside`, `measuredHole` and `footMM`. Use `action: "read"` for the summary. Skip this step for practice.
2. Call `maccad_print_studio` with `action: "plan"`, the same profile, `orientation: "upright"` and the two body IDs. Use the returned review ID in `maccad_print_reliability`. Replace the placeholders and example revision below.

```json
{
  "document": "<handle>", "revision": 1, "reviewID": "<plan ID>",
  "bodies": ["<Planet 1 ID>", "<Carrier ID>"],
  "kind": "rotating", "context": "Scatto carrier", "spanMM": 9,
  "axis": 0, "firstLayerSides": 0, "minimumMM": 0.38, "maximumMM": 0.60,
  "targetPercent": 95, "limitMM": 0.30, "samples": 10000, "seed": 29,
  "orientation": "upright", "parameter": "pin", "control": "pin",
  "demonstration": true, "image": true
}
```

3. Compare `report.candidates`. Add `replay: 3` to inspect the third draw. For the chosen orientation, replan with `maccad_print_studio` before exporting. Set `demonstration` to false to use your fingerprint. Use `nominalGapMM` for a specified interface.
4. If the response includes `previewValues`, call `maccad_script_studio` with `action: "document"`, then `action: "preview"` and those values under `values`. Review the change before `action: "apply"` with the **script preview’s** review ID. Fetch the new IDs, replan and rerun the study.
5. Append real outcomes with `maccad_printer_fingerprint` using `feedback`, an array of objects with `kind`, `context`, `nominalGapMM`, `measuredGapMM` and `passed`. Clearing requires `action: "clear"` and `confirm: true`.
