# Field Fit · Make a cap for a Bronica

[Scan Studio](scan-studio.md) · [Model 385](../Examples/385%20Bronica%20Field%20Kit.maccad) · [Python source](../Examples/scripts/385-bronica-field-kit.py) · [MCP](mcp.md#scan-studio)

![The Bronica slip cap and test gauge rendered in MacCad](../Examples/screenshots/385-bronica-field-kit.png)

Start with the amber gauge. It takes less material to test a 3 mm band than a whole cap. The gauge and cap share the same opening and corner controls.

## Check the hood

Open **Help → Example Gallery → 385 Bronica Field Kit** and save a copy. The hood mouth measured **95.37 × 81.08 mm outside**. Its total depth of 42.34 mm is different from the proposed 10 mm seating band. The embedded outline models the two measured spans with estimated 5 mm outer corners. It contains no source photographs. The 3 mm inside radius of the accessory is a design choice.

1. Open **Model → Script Studio**. Review the saved dimensions, then choose **Preview** to run the recipe and reveal the controls. Change **Clearance per side** to 0.50 mm. Both openings grow from 96.07 × 81.78 to 96.37 × 82.08 mm. Close without applying to keep 0.35 mm for the exercise below.
2. Export just **Test gauge** as STL. Print flat at 100%, in millimeters. Measure its inside width and height. Test the corners gently on the detached hood. Check the width and height again farther down the hood before deciding on a seating length.
3. Go to **File → Scan Studio → Field Fit**. Choose **Use kit values** to copy both readings, the 0.35 mm gap, 3 mm inside radius, 10 mm seat and any saved opening corrections. Set the gap tolerance to 0.10 mm and uncertainty to 0.02 mm. Field Fit updates the proposal as you edit. It compares the full outer span against the spread at each end of the selected samples. It prioritizes missing caliper readings on the axis with the larger spread. Sparse returns, rounded edges and noise can all increase it.
4. Name a process such as **ETR hood · PETG · printer A · flat**. Enter the actual CAD opening that you printed. As a worked example, enter 96.07 × 81.78 for CAD and 95.87 × 81.68 for Actual. Click **Record**. Estimated gaps are 0.25 and 0.30 mm per side for a centered fit. The first is on the tolerance boundary, so the result is uncertain.
5. Turn on **Apply median correction**. The proposed opening is 96.27 × 81.88 mm. Choose **Review in Script Studio** to stage both corrections (+0.20 and +0.10 mm). Choose **Preview**, compare **Current** with **Proposed**, then **Apply** to rebuild both parts in one undoable edit. Close instead to discard the proposal. Print and measure the new gauge before committing to the cap.

**What carries across?** Field Fit always checks a proposed opening. The kit shortcut reads the last applied recipe values, so later manual face edits are outside this check. The shortcut appears only when the Python source matches the bundled Field Kit. The transfer includes the seven recipe dimensions. The wall, closed end and gauge fraction below the proposal apply only to plain stock created in Scan Studio. Median compensation replaces any recipe corrections. Opening the review does not run Python.

The sample values above are illustrative. Use your own measurements for fabrication. Each process stores its trials in the document. Its correction is the median of CAD minus actual opening on each axis, applied once to the nominal opening. Use a separate process for each interface, material, machine and print orientation. **Clear Process** removes only that name’s trials. Undo restores them.

A gauge checks two spans. It cannot establish corner contact, warp, full insertion, vibration resistance or retention. This is a slip cover with no latch. Use **Fit** for sampled point-to-body inspection when a scan of the actual part is available.

## Catch a corner that binds

On the same example, turn off **Apply median correction** and change **Inside corner radius** from 3 to **8 mm**. The opening still measures 96.07 × 81.78 mm. The corners now overlap the reference by about **0.75 mm**. Choose **Top** to see the dashed inside edge and the ring around a limiting point. The detail shows the scan sample in blue and the nearest wall in white. Choose **Use 5.350 mm radius** to recover the 0.35 mm gap. This changes the proposed opening only. Use Script Studio to change the existing kit.

The check uses every point in the selected region within the seating depth below the highest point. The gauge reports the clearance required by the full cap even when you print a shorter band. A negative number in the MCP result means overlap. The panel shows its magnitude. A gap within measurement uncertainty or a scan shallower than the seat needs another reading. The last print verdict covers width and height only. The scan can miss a protrusion, and this particular outline uses estimated corners. Verify the actual part with a gauge.

![Field Fit flagging an 8 mm inside corner that overlaps the modeled hood](screenshots/bronica-field-fit.png)

The panel opens with a separate 0.25 mm proposal and a 6 mm seat. **Top plane only** means just 140 of the 280 reference points fall in that band. With the 10 mm kit seat both rings participate. The depth readout measures the span of included points. It cannot guarantee coverage between them. A zero outside dimension means the span comes from the scan. The gold dimension is the first span to check.

With MCP, call `maccad_scan_studio` with `action: "measureRim"`, the current revision and `useKitValues: true`. Add `clearanceMM: 0.50` to try the larger opening. Inspect `rim.clearance.sampledDepthMM` and `rim.appliedCorrectionMM`. Load `document` in `maccad_script_studio` and preview with the returned `scriptValues` as `values`. Review the changes before applying with that preview’s `reviewID`.

## Begin with photographs

1. Use a fixed object, diffuse lighting and a textured surface. Walk around it in overlapping rings at different heights. Keep the focus, object configuration and lighting consistent. A folder can contain 6–200 JPEG, HEIC, HEIF, PNG or TIFF images. Aim for at least 30. Glossy black parts can be difficult to match.
2. In a new document choose **File → Scan Studio → Choose Photo Folder**. MacCad runs Object Capture on the Mac. If a mask removes important edges, retry with background separation off. The result is a sparse reference cloud. The document stores the geometry and counts without the photo paths.
3. Choose **Pick points**. Tap two identifiable points A and B with a known distance. Orbit and inspect the picks. For a rim, place A and B along its X edge and pick a third point C toward +Y on the same plane. MacCad puts A at the origin and AB along +X. Check that the exposed face points toward +Z. Two picks change scale alone. With no picks the known span applies to the full selected axis, including any outliers.
4. Enter the physical distance in mm and choose **Calibrate**. Confirm an independent dimension. Review existing **Links** before refreshing them. Calibration changes the scan, leaving existing solids in place.
5. In **Field Fit**, limit the region to the rim. Zero width or height uses the corresponding observed span. A caliper reading overrides that size. Placement follows the center of the selected bounds and the highest selected Z. Exclude background and isolated points first.
6. Preview an open **Gauge** or closed **Cap**. These create plain editable rectangular stock. The inside corner radius, wall, depth and closed end are in mm. The gauge fraction controls its depth relative to the full seating length. Undo the gauge before creating a cap at the same location. For circular or curved parts, see [Design](scan-studio.md#design-a-receiver-for-forma).

## Check scale on a phone

Choose **File → Export for iPhone AR…**. Transfer the USDZ to your phone and open it in AR Quick Look. The export uses meters, centers the visible assembly on its footprint and places the lowest mesh vertex at floor level. Ordinary USDZ export preserves the design origin. A phone preview helps with overall proportions. Check critical dimensions with calipers.
