# Scan Studio

[MacCad](../README.md) · [Bronica ETR](../Examples/collections/products.md#362-bronica-etr) · [Forma Camera Rig](../Examples/collections/products.md#360-forma-camera-rig) · [Fit Study](../Examples/collections/products.md#361-forma-fit-study) · [MCP commands](mcp.md#scan-studio)

[Start from overlapping photos and make a Bronica cap](field-fit.md) in the local development build.

## Measure a Bronica ETR

[![The measured shade fitted to a Bronica ETR](../Examples/screenshots/362-field.webp)](../Examples/collections/products.md#362-bronica-etr)

In **Help → Example Gallery**, open **362 Bronica ETR**. Apply **Field kit** and recall **Field** to mount the shade. Change `shade_depth` from **42.34 mm** to **47.34 mm**. The rim advances 5 mm while the lens stays seated. In **File → Scan Studio… → Links**, preview the saved links, then choose **Update All**. The ten readings restore the measured values. In **Fit**, select **Throat mask** to compare the contour with the opening.

| Caliper reference | Dimensions in mm |
| --- | --- |
| Lens seat to rear magazine seat | 68.91 |
| Body’s rear mounting face | 90.56 wide × 83.54 high |
| Opening in that face | 54.61 wide × 43.34 high |
| From the left and top edges, looking at the rear with the finder up | 15 left, 20.93 top |
| Hood mouth and overall depth | 95.37 wide × 81.08 high × 42.34 deep |

The rear opening sits 2.975 mm left and 0.83 mm below the face center. These are body measurements. The separate magazine uses the [ETR manual’s nominal frame size](https://www.butkus.org/chinon/bronica/bronica_etr/bronica_etr-splash.htm). The 0.05 mm comparison band on the readings is a modeling choice. Instrument uncertainty is unknown.

The [73 embedded points](../Examples/references/362-hood.xyz) come from a photograph calibrated at the four corners of the front rim. The trace is centered on the lens axis and placed at the modeled throat. Perspective affects a recessed edge. The fit checks how closely the shortened 64-vertex profile follows that projection. It cannot establish the actual throat size. The gallery includes no original photos.

Apply **Finder** and recall **Remove cup** to separate the rubber eyecup from the fixed eyepiece. Recall **Rear window** and compare **Finder** with **Bare finder**. The shape of the seat, other unmeasured dimensions and the motion are estimates. Measure the mating surfaces and check retention before making parts.

## Design a receiver for Forma

[![Forma camera rig and adjustable monitor](../Examples/screenshots/360-forma.webp)](../Examples/collections/products.md#360-forma-camera-rig)

Four bolts secure the removable mounting shoe beneath Forma’s cage. Start with the shoe’s measured outline, build a socket around it, and print a thin test ring before making the full part. The examples use **synthetic** observations with known dimensions. They let you check each step without owning a scanner.

## Try the fit in two minutes

1. In **Help → Example Gallery**, open **361 Forma Fit Study**. The saved scan, brass shoe and blue receiver travel together. Open **File → Scan Studio…**. Drag to orbit and choose **Top** or **Front** for an aligned view.
2. Choose **Fit**, select **Dock shoe**, and click **Check Fit**. All 264 measurements should touch the reconstructed insert within the default band. Choose **Receiver** and check again. The shoe rests on the floor. Its side walls have a nominal **0.25 mm** gap.
3. Open **Links**. The measured Z span supplies the parameter `shoe_depth`. To make the insert stand proud, enter that parameter name, choose **Scan extent**, axis **Z**, and offset **2**. Preview the new **8 mm** depth and inspect which bodies rebuild. Choose **Link Length**. Close the sheet to inspect the taller insert. Undo to restore **6 mm**.

[![Brass insert in the blue fitted pocket](../Examples/screenshots/361-fit.png)](../Examples/361%20Forma%20Fit%20Study.maccad)

## Rebuild the shoe

Start with an empty document. In **Scan Studio → Scan**, load [360-shoe.obj](../Examples/references/360-shoe.obj). Leave the scale at **1 mm per unit** and both filters at zero. Choose **Find Shapes** with the default Z axis.

![Scan Studio showing the measured points, four holes and bounds of the Forma shoe](screenshots/scan-studio.png)

- Look for a **60 × 38 × 6 mm** plate with **R4** corners. Four **Ø4** bores form a **44 × 24 mm** pattern. The mesh contains the wall strips. Matching top and bottom rims support this interpretation.
- Review the residuals. Choose **Create Solid** at **6 mm**. The sketch and extrusion are editable. The ideal volume is **13,296 mm³**.
- Choose **Design** and **Pocket**. Keep **6 mm** depth, **2 mm** wall and floor and **0.25 mm** clearance. Preview the amber wire overlay before choosing **Create Part**. The pocket opens along the sketch normal. For an open ring choose **Sleeve**.

Select a smaller box with **Limit to region** to ignore unrelated geometry. Planes, member holes, patterns and primitive fits can be evidence without a Create action. A supported cylinder creates a solid, even if you isolated a bore. Plate detection expects parallel end rims, through walls and matching outer corner rounds. Inspect the result for blind holes, threads, chamfers and undercuts. For curved geometry the surface is a rectangular bicubic fit to one height per projected position. It can bridge holes. Split the region before fitting if needed.

## Align two scans

Start a new document and load [360-grip.xyz](../Examples/references/360-grip.xyz). The measured surface spans **80 × 40 mm**. This synthetic patch exercises the fitting operation independently of the sculpted walnut grip. In **Scan**, enter these landmarks, one row per line in each box.

| Incoming | Fixed |
| --- | --- |
| 10 5 14 | 0 0 12 |
| 30 5 13 | 20 0 11 |
| 10 25 9 | 0 20 7 |

Choose **Align and Merge…** and select [360-grip-second.ply](../Examples/references/360-grip-second.ply). Look for **1,407 points**, a **90 × 40 mm** span and alignment RMS near zero. The incoming scan is rotated and translated. The fit cannot correct a wrong scale. Use three or more widely spaced landmarks that do not lie on a line. Residuals describe those picks alone.

In **Design**, analyze along Z. Select the bicubic surface. Use **0.30 mm** clearance and **2 mm** wall. The cover follows the crown, with both distances measured along positive Z. A steep slope can have less clearance perpendicular to the surface. Always check the fit after creating the solid.

## Make and correct a coupon

In **Prototype**, analyze the scan. With **Coupon fraction** at **0.25**, a plate or cylinder gets a quarter-depth open sleeve. A surface gets the center quarter of each span. Use a separate document or undo the coupon before building a full part in the same location. Export just the coupon body to STL and print at actual size.

Record the intended and measured **single-side gap**. For example, enter **0.25** and **0.15**. **Record Trial** stores a **+0.10 mm** correction. Enable **Apply latest gap correction** and preview again. The effective gap is now **0.35 mm**. Every calculation starts with the entered clearance. The latest correction does not accumulate on repeated previews. Corrections apply to new geometry, so keep each study’s trial history specific to one interface, material, orientation and printer. If the coupon binds, a guessed negative gap is unreliable. Increase clearance and reprint to obtain a measurable gap.

## Keep measurements connected

**Links** drives a named length with the X, Y or Z extent of the saved scan, or a reading from [Photo References](photo-references.md). Use the name in a sketch dimension or feature formula. Linking an existing name replaces its formula. Renaming preserves its identity. Recalibrate the photo or replace the scan, then **Preview** under Saved links and **Update All**. Until you apply, dimensions stay as they were. Unlink retains the last value. A missing source must be restored or unlinked. Reconstructed sketches and panels are snapshots unless you explicitly drive their dimensions.

## Interpret the fit

Distances run from sampled scan points to the nearest triangle of the selected visible body. A closed mesh can report negative distances inside the body. An open mesh reports unsigned distances only. At **0.20 mm** tolerance and **±0.05 mm** uncertainty, green contact means the entire uncertainty interval is within ±0.20 mm. Blue indicates clearance, red indicates intrusion and yellow marks ambiguous measurements. A patch groups nearby contact samples, so density affects the patch count.

Enter a **Body start offset** such as **0 0 −8** to slide the body toward its saved position. Eight steps check nine positions, including both ends. A zero offset checks the final position only. Unobserved surfaces, small details and motion between samples can hide interference. Confirm mating faces on real hardware before fabrication.

## Bring your own data

Use OBJ vertices and triangles or convex polygons, PLY 1.0 (ASCII or binary), whitespace XYZ points or STL. Enter **25.4** for inch coordinates. The noise filter rejects points with too few neighbors inside the radius. Voxel filtering then replaces points in each occupied cell with their centroid. Both can erase tiny details. Start with the unfiltered file and keep the original.

One processed scan is embedded per document. **Replace** replaces that observation, **Process** applies the current settings again to the saved points, and **Remove** retains created features. Undo restores the preceding state. Files are limited to 32 MB, 300,000 points and 500,000 triangles, with a 100,000-triangle limit for STL. The entire saved manifest must fit in 32 MiB. Downsample before merging large observations.
