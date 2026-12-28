# Shop drawings

[MacCad README](../README.md)

## Choose an output

In the [adaptive workspace](getting-started.md#navigate-the-adaptive-workspace), finish any active edit, select a body and choose **Drawing → Shop Drawing…** in the title bar. Use **Drawing → Assembly Drawing…** for a set of assembled sheets or **Drawing → Parts List…** for a parts table. **Exploded Assembly Drawing…** requires a [saved exploded layout](inspection-and-exchange.md#exploded-views).

For a shortcut, press Command-K and type **PDF**. Choose **Shop Drawing** for one part or **Assembly Drawing** for the whole assembly. **File → Save or Export… → Drawing PDF → Review…** opens the same editors. Review the layout before choosing where to save the file.

| What you need | Where to export it |
| --- | --- |
| Dimensioned views, a section and hole callouts for one body | [Shop Drawing](#create-a-shop-drawing) as PDF, SVG or DXF at the drawing scale |
| Tagged hole locations from a common origin | [Hole Table](#locate-holes-from-one-origin) as extra PDF sheets or millimeter CSV, with optional [ordinate dimensions](#dimension-aligned-holes-from-a-datum) |
| Axial shoulder positions and concentric diameters | [Turning Schedule](#draw-a-turning-schedule) on additional PDF sheets |
| A full-size sheet-metal outline with optional bend lines | [Sheet Metal](solid-modeling.md#fold-and-unfold-sheet-metal) for DXF or [Blank Layout](solid-modeling.md#inspect-the-blank-layout) for SVG |
| Bend locations and punch coordinates | [Bend Table](solid-modeling.md#read-a-bend-table) and [Blank Layout](solid-modeling.md#export-punch-coordinates) as separate CSV files |
| Assembled views, a cut through the stack and an enlarged component | [Assembly Drawing](#draw-an-assembly) as a multi-sheet A3 PDF |
| Assembly instructions or a presentation sheet | [Exploded assembly drawing](#export-an-exploded-assembly-drawing) as PDF |
| An assembly PDF and a parts list CSV per product variant | [Compare configurations and export a drawing set](#export-a-drawing-set-for-multiple-configurations) |
| A drawing, editable model, STEP, STL and parts list for one variant | [Product Configurations → Export Fabrication Package](solid-modeling.md#export-one-configuration-for-fabrication) as a ZIP |

## Draw an assembly

[Open the eight-sheet Capella PDF](../Examples/drawings/217-capella-assembly.pdf) and compare the two cuts. The first passes through both screw seats. The second passes between them to reveal the bearing sleeve.

**Try a full car.** Open a fresh copy of [Maranello](../Examples/collections/transport.md#273-maranello-grand-prix) and choose **Drawing → Assembly Drawing…**. Keep the default layout. The preview covers 47 sheets with 16 bodies intersecting the section. Move the cut to see which components cross the plane, then restore the original position before exporting. For a shorter parts list, hide the bodies you want to omit before opening the drawing.

**Hold a cut on a centerline.** Turn on **Fixed** beside the section position. Enter a world coordinate in millimeters or choose **Zero**. Section A–A and each additional cut can use different settings. A fixed cut stays at that coordinate when the assembly grows. Clear **Fixed** to follow a percentage of the visible bounds again. If a changed assembly no longer reaches a fixed cut, move the station before exporting.

An assembly drawing can show up to 2,048 bodies within the projection budget. MacCad stores up to 13 sections in one assembly layout. Each has its own plane, position, optional enlarged detail and dimension offsets. Add one [auxiliary view](#show-an-inclined-face-at-true-shape) after the last section or detail. MacCad 0.9.0 supports the first section and detail only. Keep a copy before using an earlier build.

1. Open a [copy of Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). Finish any active edit and choose **Drawing → Assembly Drawing…** or **File → Assembly Drawing…**. The drawing uses the current assembled positions of visible bodies. You can skip the exploded layout.
2. On sheet 1, compare the top, front and right views. They share a scale. The isometric view is for orientation. The three automatic dimensions measure the overall width, height and depth in the model’s display units.
3. Set **Section A–A** to **XZ** and press **Center**. The plane moves along Y from the minimum to the maximum of the visible assembly. The arrows on sheet 1 show the viewing direction. On sheet 2, look for separate hatch patterns where the spindle meets the sleeve. Only material intersecting the plane is shown.
4. Choose **East screw** for **Detail B**. Sheet 2 locates the center of its bounding box from the left and bottom of the assembly. Sheet 3 enlarges the box marked B. The dimensions measure the full component along the two view axes. Adjacent cut material gives context. If the component is hidden, misses the plane or cannot be enlarged, change the selection or choose **None**.
5. Choose **Section C–C** under **Sections**. If your copy has only A–A, click **+**, select **YZ**, press **Center** and choose **Bearing sleeve** for **Detail D**. Use **Section · 4** and **Detail · 5** to jump between the seven cut components and the enlarged sleeve. To dimension a second component on the same plane, add another section at the same position and select that component.
6. Under **Dimension placement**, choose a dimension and move the slider to shift its label and dimension line together. Adjust any of the three overall dimensions, the two section positions or the two detail sizes by up to 6 mm in either direction on paper. **Auto** restores the calculated position. The measured value always comes from the model.
7. Enter the title, organization, drawing number, preparer and checker. Add a revision with **+** and enter its code, date, author and description. The newest entry appears in every title block. The history sheet lists entries oldest first. Model changes update the model revision separately.
8. Click **Save Layout** and save the model with **⌘S**. In **Model → Assembly Motion…**, set **Index lift** to **2 mm**, preview and apply. Return to sheet 2 to see the gap under the ring. The second section updates too. Export again with **Export PDF…** to capture the new pose.

Cut letters stay with their views as sheet numbers change. Use **−** to remove the selected additional section and its detail. **Revert** restores the layout saved in the document. If a component disappears or a cut misses it, the affected sheet shows a repair message. You can inspect the other sheets while you fix the reference. Save Layout and Export PDF become available when all views are valid.

The register gives each visible component’s X, Y and Z extents, bounding box center in assembly coordinates and the letters of all sections that intersect it. The register and revision history continue onto extra sheets as needed. Save a PDF for each issued revision. The history records the changes you enter and does not archive old geometry.

For a larger example, [inspect Riverton’s front bearing](../Examples/collections/machine-tools.md#199-riverton-lathe-spindle). The spindle has 228 visible components. Its [16-sheet drawing set](../Examples/drawings/199-riverton-assembly.pdf) includes a 12-page component register.

### Export a drawing set for multiple configurations

Open a copy of [Meridian Screw Lift](../Examples/18%20Meridian%20Screw%20Lift.maccad). Press **Command-K**, open **Product Configurations**, select **Production** and **Service**, then choose **Compare**. Both guard designs use the same assembly layout.

Choose **Export Drawings & BOMs…** and open the resulting ZIP. Compare the section sheets for the 3 mm and 4 mm guard walls, then compare the guard volumes in the two parts lists. The active model keeps its original guard.

- Choose one to eight variants. Each numbered PDF uses the saved assembly drawing layout, including sections, details, face dimensions and revisions. A model without a saved layout uses the default assembly sheet.
- Each matching **BOM.csv** counts all active occurrences and reports hidden quantities separately. A hidden body is absent from the drawing and still present in the parts list.
- The **title** family property overrides the sheet title. The variant part number overrides the drawing number. Use at most 48 characters for the title and 24 for the number. The ZIP manifest records configuration IDs, properties, filenames and counts.
- If a variant cannot rebuild, a section misses its target, or an annotation needs repair, fix that variant and compare again. MacCad installs the ZIP only after the entire set succeeds.

Through MCP, pass the current revision, ordered configuration IDs and an absolute ZIP path to `maccad_export_configuration_drawings`. [Run the Meridian exercise](../Scripts/verify-configuration-drawings.py) to check both variants without changing the original example.

### Resolve hidden edges across components

Open [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). Under **General arrangement**, choose **Exact** and enable **Show hidden edges**. On sheet 1 the front, right and top views now include dashed edges behind visible material. Switch **Projection** to **First angle** to move the top view below the front view and the right view to its left. **Third angle** restores the original layout. Save the layout to keep both choices with the model.

**Exact** computes visibility against all visible assembled solids at once. The isometric uses the same operation, with hidden lines omitted. The PDF traces curved results as vectors at drawing tolerance. The heading identifies the visibility method. A dense spline or more than two million face–edge pairs can make an exact view unavailable. Isolate the subassembly or select **Sampled** explicitly. MacCad never silently substitutes sampled visibility for an exact request. Projection placement alone does not apply every convention of a national drafting standard.

Through MCP, read `maccad_assembly_drawing` with `action: "status"`, copy the returned layout, then set `quality: "exact"`, `hiddenEdges: true` and `projection: "firstAngle"`. Send the complete layout and current revision with `action: "preview"`. Save the same layout with `action: "save"`, then export with the returned revision. To restore the defaults use `quality: "sampled"`, `hiddenEdges: false` and `projection: "thirdAngle"`.

Read the printed dimensions at any print size. The drawing shows assembly envelopes and positions. **Sampled** uses a projection mesh that can adapt to dense assemblies. Auxiliary locator views remain sampled in either mode. The visibility choice leaves solid measurements and the section cut unchanged. Supply [part drawings](#create-a-shop-drawing) for machining dimensions, hole specifications and tolerances. Check visibility, units, fits and the revision before releasing the package.

[![Capella in first-angle projection with dashed hidden edges](screenshots/217-capella-exact.png)](screenshots/217-capella-exact.png)

### Step a section through two stations

On a fresh copy of [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier), choose **Assembly Drawing → Sections → Section A–A**. Clear **Detail B** so the east screw can leave the cut. Choose **XZ**, enable **Fixed** and enter **0 mm**. Turn on **Offset section**, set **Split X** to **0 mm** and **Second Y** to **8 mm**. Sheet 1 shows the jog. On sheet 2 the section crosses the west screw but misses the east screw. The register follows the two clipped halves.

[Compare the stepped cut on sheet 2 with the revision clouds on sheet 1](../Examples/drawings/217-capella-revised.pdf). The assembly is in the raised position. Sheet 6 measures the resulting 2 mm separation between the original contact planes.

Each section can make one step. Coordinates below the split use the original cut, coordinates above use the second station. XZ splits along X. YZ and XY split along Y. Split and second station stay fixed as the assembly grows. In MCP add `"jog": {"splitMM": 0, "stationMM": 8}` to the main layout or to an additional section. A split must fall inside visible bounds and the stations must differ. Remove `jog` for a straight cut.

### Align a radial section through a bolt circle

Open a fresh [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). Choose **Assembly Drawing → Section A–A**, remove section C–C, clear **Detail B** and select **XZ**. Enable **Fixed** and set the Y station to **0 mm**. Enable **Aligned section**, set **Pivot X** to **0 mm** and **Angle** to **30°**.

- On sheet 1 the cutting line enters from the left, passes through the west screw and turns through the neighboring empty hole in the flange.
- On sheet 2 the angled side turns back into the XZ plane. The west screw remains in section. The east screw drops out. The distance from the spindle axis along the angled leg stays at its radial value.
- Change **Angle** to **−30°**. The locator pivots clockwise around the spindle. Try a different pivot on a copy if the flange center moves.

[Compare the locator with the unfolded radial section in Capella’s drawing](../Examples/drawings/217-capella-aligned.pdf).

An aligned section joins two vertical half-planes on a common Z axis at the specified X and the section’s Y station. The first leg extends toward negative X. Positive angles turn the other leg from +X toward +Y. Use signed angles of 1° to 135°. Set a fixed Y station to keep the axis in world coordinates, or use a fraction to follow the visible Y bounds. Both legs must intersect solid material. Keep jog, break, revolution and detail off for that section.

With MCP, add `"axis": "y", "stationMM": 0, "alignment": {"pivotXMM": 0, "angleDegrees": 30}` to the main layout or to an additional section in `maccad_assembly_drawing`. Use `preview` to inspect each section’s `alignment` and `cutBodyIDs` before saving. Omit `alignment` to restore a straight cut.

### Shorten a section or revolve it in place

Open a copy of [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). On **Section A–A**, change **Detail B** to **None**, choose **XZ** and set the fixed station to **0 mm**. Keep **Offset section** off.

1. Enable **Revolve onto sheet 1**. The top view shows the hatched section turned through 90° onto its cutting line. The independent section sheet stays available. X and Y cuts use the top view, while Z cuts use the right view. Choose one straight revolved cut per locator view.
2. Enable **Break section**. Set **From X** to **−17 mm** and **To X** to **17 mm**. The two fastener seats move closer together on the section sheet. Zigzag lines mark the omitted interval. Both ends share the printed scale. The locator still shows the full component span.
3. Move an end of the break past the carrier. The missing side triggers a preview warning and stops export. Restore the interval. The break needs visible material on each side and enough space at drawing scale for both break marks.

A break spans the horizontal sheet direction in world coordinates, along X for XY and XZ sections or Y for YZ. The register includes every component intersected by the original plane. A broken view cannot also have a detail or offset cut. Use **Add section** for another cut at the same station if a separate detail is needed.

Multiple nearby cuts on one axis share a label layout. MacCad moves the letters apart, keeps their station order and draws short leaders where needed. The stations and arrow points do not move.

Through MCP, add `"revolved": true` or `"breakRange": {"lowerMM": -17, "upperMM": 17}`, or both, to the main `maccad_assembly_drawing` layout or an additional section. The preview returns these values in `sections`. Omit either field to clear it.

[Inspect Capella’s revolved section and broken section in the native drawing](../Examples/drawings/217-capella-broken.pdf). The additional E and G cuts sit 1 mm apart. Check how the letters fan out at each end of the cutting lines.

### Compare revisions and share a drawing style

Choose **Revision clouds → Set baseline** and save the layout. Lift the index ring by 2 mm, apply and reopen **Assembly Drawing**. Red scallops on sheet 1 enclose components whose placed geometry changed. Overlapping marks merge. Newly visible components are included. Hidden or removed components are counted separately because they have no current projection. Use **Reset baseline** after review to start a new comparison.

The marks are review cues based on bounds, volume and sampled edge positions. They can miss small internal edits or flag a changed tessellation. Check dimensions and section views before issue. Save the model to retain the baseline. In MCP set `clouds` to `capture` on preview and save. Preserve `keep` in the next layout to compare against the saved revision. Use `off` to remove the baseline. Preview and export report affected body IDs.

Choose **Title block → Save template…** to write the organization, preparer, checker, visibility, projection and main dimension offsets to JSON. **Load template…** applies those fields to another layout, preserving its title, drawing number, cuts, face references, baseline and revision history. Use the same JSON through MCP by merging the `template` returned by status over a target layout before previewing it.

### Dimension parallel faces across components

On a copy of [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier), open **Assembly Drawing → Face spacing → Add dimension**. Choose **Carrier** under **From** and **Index ring** under **To**, using their top faces. Click **Add dimension sheet**, then check D1. The sheet shows just the two assembled solids, with blue witness lines through the selected face centers. Save the layout, move **Index lift** up 2 mm and reopen the drawing. D1 increases by 2 mm. No component needs a matching orientation before assembly. The assembled planes must be parallel.

Each pair has a separate sheet after the sections and auxiliary view. D1 measures perpendicular distance between infinite planes. A zero means the planes coincide. Use **Check Clearances** to find the minimum gap between solids. A hidden body, lost face or tilted plane flags its sheet and blocks final export. Remove the pair with **−** or repair the model.

Through MCP, choose two authored planar references as for an auxiliary view. Add `faceDimensions: [{first: {bodyID, face}, second: {bodyID, face}}]` to the layout, replacing the placeholders with the actual IDs and keys. Preview reports `sheet` and `distanceMM` or an `issue` for each pair. Use up to twelve unique pairs.

### Show an inclined face at true shape

Open [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier) and choose **Drawing → Assembly Drawing… → Auxiliary · 6**. The blue outline marks one flat inside the east screw’s hex socket, including edges hidden by the head. The angled view below shows where it sits on the screw. On the right, the view looks straight at the flat. Its width is **2.887 mm** and its depth is **3 mm**. The left projection uses 1:1 when it fits. Read the scale above each view before measuring on paper.

[![Capella’s inclined socket flat and assembled position on sheet 6](../Examples/screenshots/217-capella-auxiliary.webp)](../Examples/drawings/217-capella-assembly.pdf)

1. To make your own view, select a planar face on the model, open **Assembly Drawing…** and click **Use selected face**. Alternatively, choose a **Component** and **Planar face** in **Auxiliary view**. Check the blue outline in the preview.
2. Click **Save Layout**, then save the document. The stored reference follows the face through assembly motion. The face center and normal use the current assembly coordinates. The dimensioned outline comes from the face boundary and includes interior loops. The assembly projection provides context.
3. On a copy of Capella, hide **East screw**. Detail B and the auxiliary page flag the missing component. The other pages keep their sheet numbers. Show the screw again to restore both views, or clear the affected selectors with **None**. If an edit removes the face or its boundary cannot be projected, choose a new face before exporting.

To see a view track a moving component, use a fresh copy. Choose **Index ring** and the lower face with center **Z = 10 mm**. Save the layout, apply **Index lift** at **2 mm**, then save and reopen. Sheet 6 now shows **Z = 12 mm**. The outer diameter stays **80 mm**.

## Update a bolt circle on a saved sheet

1. [Open a duplicate](getting-started.md#open-an-example) of [16 Spindle Cartridge](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16). Select **Aluminum Bearing Housing** and choose **Drawing → Shop Drawing…**. Find the mounting circle on the saved A3 sheet.
2. In the model window, choose **Model → Parameters…**. Change `mounting_pcd` from **88 to 90 mm**. Choose **Preview**, then **Apply**. Leave `thread_length` at 15 mm.
3. On the refreshed sheet, check the flange hole callout for **PCD Ø90 mm** and the dimension between opposite hole centers for **90 mm**. If the callout is missing, check the selected body and the **Flange Mounting Bolt Circle** feature.
4. Choose **Export PDF…** and save under a new name. Compare it with the [90 mm sheet](assets/spindle-cartridge-shop-drawing-90-mm.pdf). The layout follows the model. An exported PDF records one revision, so export it again after further edits.

To check the spindle fit before and after the change, use [Measure → Interference](inspection-and-exchange.md#measure-and-check-interference) or follow the [same workflow through MCP](mcp.md#spindle-cartridge-walkthrough).

## Locate holes from one origin

[![Spindle cartridge hole map and dimensions in MacCad](../Examples/screenshots/16-hole-table.webp)](../Examples/drawings/16-hole-table.pdf)

Use a single setup to locate the two rings of holes in the [Spindle Cartridge](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16). Start with a fresh copy at 88 mm.

1. Select **Aluminum Bearing Housing**. Open **Drawing → Shop Drawing… → Dimensions → Hole Table…**. Choose **Top**, **Bounds center** and **Tag**. The preview counts 14 entries.
2. Choose **Add Table**. Use the sheet arrows to open sheet 2. H01 is at X 44, Y 0 mm. Its 6.6 mm bore opens into a 12 mm counterbore, 5 mm deep. H09 is on the inner ring at X 26 mm.
3. Choose **Save Layout**, save the part and reopen it. [Increase the bolt circle to 90 mm](#update-a-bolt-circle-on-a-saved-sheet). H01 moves to X 45 and H05 moves to X −45. H09 stays at X 26. Sort by bore diameter to put the smaller holes first while keeping their tags.
4. For a setup located by a pin, choose **Dimensions → Edit Hole Table… → Hole center** and select the first mounting hole. H01 becomes zero and H05 reads X −90 mm. Check the reference with the blue tags before machining.
5. **Export PDF…** includes all maps. In the export menu beside **Export PDF…**, **Hole Table CSV…** writes the visible entries in millimeters and angles in degrees. The PDF follows the part units. SVG and DXF cover sheet 1.

Each body layout holds one table for Top, Front or Right. X increases rightward and Y upward, including from upper and right corners. Corner origins use projected body bounds. Only verified, end-on entries from Hole features appear. A stacked cut marked **Entry only** has a verified opening but insufficient evidence for local bore size or depth. A missing reference blocks the table until you choose another origin.

Save the layout after adding holes to reserve new tags. Hidden or removed centers leave their numbers reserved. **Renumber all tags** releases them and can change references on existing shop paperwork. [Read the same table through MCP](mcp.md#read-a-hole-table).

### Dimension aligned holes from a datum

On [14 Blind Counterbore Grid](../Examples/14%20Blind%20Counterbore%20Grid.maccad), choose **Drawing → Shop Drawing… → Dimensions → Hole Table…**. Set **Top**, **Bounds center** and **Ordinate sheets → X and Y**. Choose **Add Table** and go to the last sheet.

Each column shares one X dimension and each row shares one Y dimension. Read X across the top and Y down the left. The origin is marked with a ring. X increases to the right and Y increases upward. On this plate, the two columns sit at X −26 and +26 mm. The center row lies at Y 0 and the outer rows at ±16 mm. Use the tagged map to identify the cut at each location.

Choose only **X** or **Y** for a single setup direction. Use **Save Layout** to keep the origin and axis choices with the part. More crowded patterns continue on additional pages. The labels move apart outside the profile while the lines remain attached to the projected centers. See how the 75 and 76 mm stations separate on [Chertan’s fifth sheet](../Examples/drawings/233-ordinates.pdf#page=5).

[Read the grouped coordinates through MCP](mcp.md#read-ordinate-dimensions)

### Check a first article against the hole table

Open a fresh copy of [14 Blind Counterbore Grid](../Examples/14%20Blind%20Counterbore%20Grid.maccad). Choose **Drawing → Shop Drawing… → Dimensions → Hole Table…**, select **Top** and **Bounds center**, then **Add Table**. Leave the layout unsaved for this exercise so the revision matches the sample.

1. In the export menu beside **Export PDF…**, choose **Inspect Holes…**. The blank report lists every visible tag. Choose **Load Readings…** and open the [practice CSV](../Examples/drawings/14-sample-readings.csv). These are simulated measurements.
2. Compare H02 with H04. H02 has the correct opening size, but its center is displaced by +0.04 and +0.05 mm. Twice the radial error gives **0.12806 mm**, outside the **0.10 mm** diameter limit. H04 is centered within the limit, but its **10.06 mm** opening exceeds **10.03 mm**. H06 remains pending.
3. For practice, change H02’s measured center to **26.02, −15.99** and H04’s measured entry to **10.02** in a copy of the CSV. Reload it. Five rows now fall within limits and H06 still needs measurements. Choose **Export PDF…**.

[![MacCad first-article report with individual position targets and diameter checks](../Examples/screenshots/14-hole-inspection.webp)](../Examples/drawings/14-hole-inspection.pdf)

For a real part, save the layout and export a fresh **Template CSV…**. Enter the measured center and visible mouth diameter in columns E–G. Supply the drawing’s diametrical position limit and absolute minimum and maximum mouth sizes in H–J. Use millimeters and decimal points. Keep every tag and leave unknown readings blank. A failed check takes priority if the other check is pending.

By default, MacCad assumes you measured in the drawing’s coordinate system. It checks projected center error and opening size only. Check bore depth, axis inclination and other requirements separately. A counterbore’s entry is its larger diameter. Use the [MCP inspection workflow](mcp.md#compare-hole-readings) to run the same checks from a spreadsheet.

### Align a rotated fixture

Use two measured holes to bring a set of XY readings into the plane of the drawing. Pick an origin and another center far enough away to establish a clear direction. Use this only when those holes define your setup.

1. In the same fresh **14 Blind Counterbore Grid** drawing, load [these simulated fixture readings](../Examples/drawings/14-fixture.csv). Five positions initially fall outside the limits. The plate is turned a quarter turn on the fixture.
2. Select **Align by two holes**. Choose **H01** as **Origin** and **H02** as **Direction**. MacCad rotates the readings by −90° and seats H01 on its nominal center. The measured spacing is 52.02 mm, still 0.02 mm longer than nominal. The transformation preserves lengths and handedness.
3. In the [aligned report](../Examples/drawings/14-fixture.pdf), H03 falls exactly on the limit. H04 has an oversized mouth and H05 misses its position. Change H04’s measured entry to **10.02** and H05’s measured X to **83.98**. Reload the copy and select the same alignment. Three rows now pass.
4. H01 and H02 supply the reference frame. Their positions stay **pending** and the report marks them **REF**. Their opening sizes are still checked. H06 has no readings. Verify the reference features independently.

Keep the original CSV with your report. The PDF shows aligned coordinates. Switching off alignment restores the original frame. Verify the plane, axis directions and units at the instrument before comparing. This two-center check cannot correct tilt, scale or a reflected setup.

## Draw a turning schedule

1. Choose **File → New from Template → Stepped Shaft**. Select the shaft and choose **Drawing → Shop Drawing…**.
2. Open **Turning** and choose **Turning Schedule → X**. The arrows beside **Sheet 1** open the station sheets. Each blue tag on the side view locates a row in the table. Read the diameter change from Ø40 to Ø34 at X = 40 mm, 88 mm from S1.
3. Choose **Rim Callouts… → Diameter Limits**. For Ø40 at X = 40 mm, enter **0.01** in **Upper (+)** and **0.02** in **Lower (−)**. Choose **Apply** and **Save Layout**. The diameter now reads **Ø40 +0.01/−0.02**. These are illustrative deviations you specify.
4. In **Model → Parameters…**, change `journal_length` to **53 mm** and `journal_diameter` to **44 mm**. Choose **Preview**, then **Apply**. The same shoulder moves to X = 53 mm, 101 mm from S1. The journal now reads **Ø44 +0.01/−0.02** (43.98 to 44.01 mm). The adjoining diameter changes to Ø38.
5. Choose **Export PDF…** for all sheets. **SVG** and **DXF** contain only the first sheet. Save the part to keep the axis selection and tolerances.

For a larger example, open a copy of [Riverton](../Examples/collections/machine-tools.md#199-riverton-lathe-spindle), select **Hollow spindle** and choose **X**. Changing `bar_bore` from **36 mm** to **37 mm** updates the bore rims while the bolt-circle holes stay out of the table.

The turning axis passes through the center of the body's bounds, parallel to the world axis you choose. MacCad groups complete circular edges on that axis by position, including bore and chamfer rims. Partial arcs and off-axis holes are omitted. **S1** is the first qualifying rim plane in the positive axis direction. The table shows world coordinates, distance from S1, distance from the previous station and rim diameters in document units. The profile above it is a locator drawn without a print scale.

Each body needs 2–192 distinct stations with at most four diameters per station. A4 and Letter fit 12 stations on each schedule sheet. A3 and Tabloid fit 17. Smaller features or model changes can add or remove stations, so use the coordinates to identify a shoulder across revisions.

**Diameter Limits** follows the selected circular edge when the model changes. You can tolerance up to 64 rims. Enter positive amounts in document units. One empty field means zero. Clear both fields to remove a tolerance. If the edge disappears, check the selected axis and profile. To drop obsolete tolerances, open **Rim Callouts…** and choose **Remove callouts for unavailable rims**. Only rims with unique references support tolerances.

To inspect the dimensions from MCP, call `maccad_shop_drawing` with the active body ID in `body`, `action` set to `turningSchedule` and a saved layout or full `settings` object including `turningAxis` (`x`, `y` or `z`). Each station returns `coordinateMM`, `fromDatumMM` and `diametersMM`. Use the same settings with `export` and an absolute PDF path to draw the schedule.

## Dimension a shaft and mark its inspection requirements

Open [Monarch Stepped Shaft](../Examples/collections/lathe.md#201-monarch-stepped-shaft) and choose **Drawing → Shop Drawing…**. Its [six-sheet PDF](../Examples/drawings/monarch-turning.pdf) combines the views and section, a station table and four dimensioned profile sheets. Use the sheet arrows to find **S10** on sheet 5.

1. Open **Turning** and set **Turning Schedule** to **X**. Enable **Shaft Dimensions** for every station. With this off, profiles appear only for stations that have datums, geometric controls or finishes.
2. Open **Rim Callouts… → Datums, GD&T & Finish**. The Ø40 journal at S10 identifies datum **A**. Its circularity tolerance is **0.01 mm** and its surface finish is **Ra 0.8 µm**. The Ø34 rim at S10 has a **0.02 mm** circular runout tolerance relative to **A**. These are example requirements.
3. Set the Ø34 rim's **Ra** to **0.4**, choose **Apply** and **Save Layout**, then check the finish mark on sheet 5. Choose **Export PDF…** for the coordinated pages.
4. Set `journal_diameter` to **44 mm** and `journal_length` to **53 mm**. S10 now shows Ø44 and Ø38 at X = 53 mm, 101 mm from S1. The datum, control frames and finish marks follow the same rims.

Each profile locates the station, dimensions its largest rim, and lists the concentric diameters in decreasing order. The axial dimension runs from S1. The boxed datum letter belongs to the diameter in its row. A circle in a control frame means circularity. A diagonal arrow means circular runout relative to the named datum. Use each letter once. Only runout references another datum. Enter geometric tolerances in document units and Ra in micrometers.

These rim annotations express design intent. They do not inspect manufactured parts or certify drawing compliance. Up to 64 referenced rims can carry callouts. If a rim disappears, review the marked row and use **Remove callouts for unavailable rims** to clear stale references.

## Check a shaft and bore fit

In Shop Drawing, choose **Turning → Check Shaft Fit…**. Enter nominal diameters and **signed** lower and upper deviations in document units. Blank deviations mean zero. With a Turning Schedule active, **Use Rim** copies a measured diameter and its current limits into either row. You can edit the copies without changing the drawing.

1. Using the original Stepped Shaft above, copy **S10 Ø40** into the shaft row, or enter **40**, **−0.02**, **+0.01** in mm.
2. Enter **40**, **0**, **+0.025** for the bore. The range is **−0.01 to +0.045 mm**. This is a transition fit because the parts could interfere or have clearance.
3. Change the shaft upper deviation to **−0.01**. The minimum clearance becomes **+0.01 mm**.

The minimum is the smallest bore minus the largest shaft. The maximum is the largest bore minus the smallest shaft. These are diametral differences. Negative values indicate interference. If just one endpoint is zero, the other determines the fit type. Two zero endpoints indicate a line-to-line fit. The calculator compares only the dimensions you supply.

### Try a standard fit or a tolerance stack

In **Check Shaft Fit…**, select **ISO 286**, enter **40 mm** and choose **H7/g6**. The bore is 40.000–40.025 mm and the shaft is 39.975–39.991 mm, giving **0.009–0.050 mm** diametral clearance. Compare **H7/k6** for a transition fit or **H7/p6** for interference at this diameter. MacCad uses the H7 hole and g6, h6, k6 or p6 shaft deviations through 120 mm in [STEINEL’s DIN EN ISO 286-2 reference table](https://www.steinel.com/fileadmin/user_upload/STEINEL-PI-Guide-units-standard-guide-units.pdf#page=12). Each nominal size band includes its upper boundary.

Select **Tolerance Stack**, then **Add Dimension** for a third row. To check endplay, try this chain in millimeters.

| Direction | Part | Nominal | Lower | Upper |
| --- | --- | ---: | ---: | ---: |
| + | Space between shoulders | 50 | −0.05 | +0.02 |
| − | Bearing | 30 | 0 | +0.01 |
| − | Spacer | 19.9 | −0.02 | 0 |

The nominal gap is **0.10 mm**. The minimum is **0.04 mm**, with the smallest space and both components at maximum size. The maximum is **0.14 mm**. The calculator accepts 2–32 independent dimensions and checks the two worst cases.

## Create a shop drawing

![The Spindle Cartridge housing with Dimensions selected and the hole table and center marks above the sheet](screenshots/workspace-shop.png)

The **Body** chooser, **Save Layout** and **Export PDF…** stay visible as you switch tools. The export menu beside the PDF button offers other formats and the parts list. If you see **Review section position…**, click it to return to the unfinished coordinate before exporting.

Try a through-hole slightly off center on **01 First Plate**. The diameter callout tells you the drill size. For the center position, choose **Locate hole → Add from left and bottom · Top**. Check both dimensions on the preview, then save the layout. If you already set one axis, the menu offers the missing offset only.

**Locate holes** suggests a review when visible hole centers lack both direct edge distances or a hole table in their view. For several holes, choose **Hole Dimensions…** or **Hole Table…**. Check any spacing dimensions or pattern notes first. The suggestion is optional and does not establish that the drawing is fully dimensioned.

| Tool | What you can change |
| --- | --- |
| Sheet | Paper, scale, detail view, title block, hidden edges and isometric view |
| Section | Cut plane, direction and position |
| Dimensions | Hole and pocket dimensions, hole table, tolerances, center marks, bolt circles and guides |
| Turning | Spindle axis, shaft fit, rim callouts and shaft dimensions |

1. Select a solid and choose **Drawing → Shop Drawing…** in the title bar. The body inspector and File menu also open the drawing. Opening the drawing from another solid switches the existing window to that body’s layout. In the drawing’s **Body** chooser, filter by solid name or STEP assembly path. Repeated names have occurrence numbers in the chooser, the sheet title, and the suggested PDF name. Rows show any saved layout or unavailable source. Click a row, press Return on a single match, or use the arrow keys and Return to choose among several matches.
2. Open **Section** and choose the **Section plane** (**XY**, **XZ**, or **YZ**). Use **Percentage** to follow the body bounds or **World Coordinate** to place the cut at an exact X, Y, or Z position. Enter a coordinate in document units or a named expression such as `enclosure_height - floor_thickness / 2`, then press Return. **Reverse View** flips the looking direction. The sheet shows Top, Front, Right, and Section A–A at one scale. The cut-line arrows in Front or Right mark the chosen direction. Extension lines on Top and Right show the overall sizes in the document’s display units.
3. Open **Dimensions** and turn on **Center Marks** to mark each verified opening that faces an orthographic view and has a visible rim. Turn on **Bolt Circles** to draw a pitch centerline for circular patterns with at least two visible openings in that view. Use **Hole Dimensions… → Add Dimension** to locate a center from the left, right, bottom, or top body bound or to measure straight-line, horizontal, or vertical spacing between two centers. Pick Top, Front, or Right and click the centers on the preview. A location dimension draws a guide to the chosen bound. A spacing dimension marks the first and second centers and draws their span. Use the named menus when centers overlap. **Done** returns to the sheet with numbered marks and the current dimensions.
4. Choose **Save Layout**, then save the MacCad part to keep the body-specific settings. Reopen **Shop Drawing…** to restore the layout. After you commit a model edit, the window refreshes the views, section, and dimensions and keeps the unsaved layout choices for the open body.
5. Choose **Export PDF…** or use the adjacent menu for **SVG…** or **DXF…**. If a body or required Hole result is unavailable, repair the feature or choose a different body. If a referenced center is missing or fully covered, open **Hole Dimensions…** to repair or remove its dimension. Uncovering a rim also restores its saved dimension.

SVG keeps editable paths and text at the selected physical page size. DXF places editable linework and labels on named layers in sheet coordinates measured in millimeters. The drawing labels still use the document units. The views, printed scale, detail enlargement, and validation checks come from the same drawing as the PDF.

While the drawing window is open, switching bodies keeps each body’s unsaved layout choices. Unsubmitted section text comes back if the section axis and its authoring units still match. Use **Save Layout** and save the part to keep the layout for the next session.

To copy a section you already positioned in Solid, choose **Section → Use Current Section**. It copies the plane, exact world coordinate, and viewing direction into the drawing preview. The plane must be parallel to XY, XZ, or YZ and pass inside the selected body’s bounds. Choose **Save Layout** to keep the copied section.

You can visit **Percentage** and return to **World Coordinate** with the exact coordinate or expression intact, even when the slider limits the preview to 1% or 99%. Moving the percentage slider or saving the layout in Percentage mode uses the percentage position instead.

You can save a layout while repairing it. **Save Layout** keeps the dimensions you have repaired, along with any unresolved dimensions or saved section expression. On reopening, continue from the saved layout. **Export** becomes available once the remaining issues are resolved.

Choose **Dimensions → Tolerances…** to set the upper and lower deviations of overall X, Y, or Z. Enter the amounts in the units shown. Equal amounts print as ±. Unequal amounts print as +upper/−lower. One blank gives zero on that side, and clearing both removes the tolerance. Choose **Apply**, then **Save Layout** to keep the tolerances with the body. The drawing uses the current nominal dimensions and converts the saved deviations when display units change.

For a hole location or spacing, set **Upper (+)** and **Lower (−)** while adding, editing, or repairing the dimension. Enter the magnitudes in the units shown and choose **Add Dimension** or **Update Dimension**. The tolerance follows the dimension when you repair its view or reselect a center. Choose **Save Layout** to keep it with the body. The PDF prints the current nominal value and deviations in the dimension notes. When the guide has room, it shows the same value beside its D number.

Choose **Horizontal Spacing** or **Vertical Spacing** for the distance along one axis of the selected view. **Center Spacing** measures the straight-line span in that view. All three dimensions can use the same pair of centers and will update when the part changes.

Hole center menus show the row and column, circular instance, or sketch center first. If two choices share that label, use the callout number to match the opening to its note. The saved dimensions list shows the full Hole name and tool or copy name.

You can switch to the model while the **Hole Dimensions** editor is open. When the drawing refreshes, the editor keeps your picks and reads them against the updated sheet. If a picked rim is no longer available, select a replacement before adding or updating the dimension.

After rotating a part, open **Dimensions → Hole Dimensions…** and choose **Repair** on the affected dimension. When the same verified rims are visible in another view, choose **Use Top View**, **Use Front View**, or **Use Right View**. The draft keeps its hole references as you try views. Check the new measured value and choose **Update Dimension**, then **Save Layout** to keep the view with the part.

When **Center Marks** is on, numbered position badges leave room for the unnumbered crosses on adjacent holes.

A verified Hole or Thread leader can point to an oblique rim when it is visible in exact or sampled drawing linework. Center marks and hole dimensions use end-on views.

In **Dimensions**, turn on **Hole Dimension Guides** to show dashed dimension spans and matching D numbers directly in the orthographic views. A small ring marks the projected body bound for a location dimension. Axis spacing uses a thinner witness to connect the projected endpoint to the second center. When a view is crowded, the D row remains in the notes even if its guide cannot be labeled. **Save Layout** keeps this option with the selected body.

Hole callouts include a nonzero **End Offset** for To Face depth. The signed value is measured perpendicular to the selected end face.

For a **Stacked Stock** Hole, the drawing uses the openings verified on the selected body. It gives the local rim diameter for rear stock and blind drilling across the stack. Shared through-hole dimensions and seat details appear only where the body retains the matching entry geometry. A counterbore on the first plate does not label the smaller opening on a plate behind it.

For a **Repeat Feature** based on a Hole, the original opening and the repeated openings get separate callouts. The repeated callout counts the openings verified on the drawing’s body. Its planned pattern includes the existing source position.

For a [Hole drilled from a sketch plane](solid-modeling.md#drill-from-a-sketch-plane), the leader points to the verified rim on the selected body. Compare **Faceplate** and **Backplate** in [Sulafat Lens Mount](../Examples/collections/products.md#189-sulafat-lens-mount). The front sheet identifies counterbores and countersinks. The rear sheet shows only the Ø6 mm entries. If an air gap consumes part of a seat, the sheet gives the opening measured at the stock surface. For example, a 90° countersink starting at Ø8 mm leaves a Ø6 mm entry after a 1 mm gap.

After **Scale Body**, MacCad verifies the original holes on the resized solid. The drawing updates diameters, depths, linear pattern spacing, bolt circles, and saved center dimensions. Angles and pattern counts retain their values. If another operation changes or fills a cavity, the drawing identifies the affected Hole and disables drawing export until it can verify it again.

Choose a **New Body** result from **Mirror Body** or **Body Pattern** to draw the copy. The sheet follows verified holes on the source at the copy feature’s position in the history. Hole locations and leaders follow the copied rims. Reflecting a bolt circle reverses the signed angular step and sweep. Use **Hole Dimensions** to place the copy’s own center dimensions and save them with its drawing layout.

With **Join Source**, the drawing has separate callouts for the original holes and each set of copied holes. Pick centers across the joined copies to dimension their spacing. A saved dimension follows its chosen copy when you change the pattern pitch. If the join fills a hole or later machining changes one of the copied cavities, the drawing identifies the affected holes and disables drawing export.

After **Split Body**, the selected half counts the original hole positions it retains. A callout with a partial pattern shows the source layout and the count verified on that half. Saved dimensions keep their original center references. If the split moves a referenced hole to the other half, repair or remove that dimension before exporting. If the split cuts through a cavity, the drawing identifies that position and omits its machining specification while preserving the callouts for intact holes.

After **Boolean → Intersect**, the drawing counts verified holes from the target and its tools in the retained solid and updates dimensions from the new stock bounds. Fully removed positions leave the callout. If the cut crosses a cavity, the drawing identifies that pattern position and withholds drawing export while keeping specifications for intact holes. Saved dimensions still refer to their original centers, so a dimension on a removed hole needs repair or removal. Blueprint can anchor its callout to a surviving rim.

When a later Intersect reuses the same tool and retains the same opening, the hole appears once in the drawing and center picker. A saved dimension from either contributing path still resolves to that opening.

Blind holes drilled from opposite faces have separate callouts when solid material separates them, even if they share an axis. Removing one bore leaves the other callout eligible when its opening, wall, and floor survive.

After **Boolean → Union**, the target's drawing includes verified Hole features from the tool bodies, including consumed tools. Their center dimensions use the joined body's bounds. If added material changes a tool's cavity, the drawing identifies that Hole and withholds drawing export until the cavity is restored.

Numbered hole and thread leaders attach to verified visible rims. Badge placement uses the available space around each view and favors shorter routes with fewer crossings while keeping clear of dimension labels and cut indicators.

Authored Thread features add a **Thread callouts** section. For example, an M10 × 1.5 note identifies the internal or external form, handedness, threaded length, and world position of the start. The metric designation uses millimeters. Length and position use the document units. A leader attaches when the start rim is visible and identifiable.

Draw a mirrored or patterned **New Body** to see the threads it inherited. **Join Source** shows a separate note for each retained occurrence. A mirror reverses handedness, and **Scale Body** updates the nominal diameter, pitch, threaded length, and start position. If machining changes a copied thread, the sheet identifies that occurrence and disables drawing export while still showing the verified threads.

After **Split Body**, choose a retained half in the **Body** menu. Its sheet shows the verified threads on that half. A split through a threaded region removes the stale specification and disables drawing export for the affected half until the model is repaired.

After **Boolean → Union**, the target's drawing keeps verified thread notes from both the target and its tools. If another operand fills part of a threaded region, the drawing identifies the Thread and withholds the machining note and drawing export until that region is restored.

After **Boolean → Intersect**, the drawing keeps verified thread notes from the target and its tools when the threaded region survives. A fully removed region leaves the sheet. If the intersection clips a thread, its drawing identifies the source and blocks drawing export until the region can be verified.

MacCad uses sampled vector linework for views of bodies with complex spline surfaces, including modeled threads in patterned copies and STEP imports. The PDF footer identifies this linework. Overall dimensions and the section still come from the exact solid. Thread callouts require a verified MacCad Thread feature in the drawing body's history.

The coordinate field keeps a saved expression’s original units and shows its evaluated position in the current document units. Committing a parameter edit moves the cut to the new position. A literal world coordinate stays fixed. If the plane moves outside the body or a parameter is unavailable, the current orthographic views and **Hole Dimensions** remain available. Correct the section input or choose **Use Midpoint** to set a fixed world coordinate halfway through the current body. drawing export becomes available once the section and the rest of the sheet validate.

Use **Cancel Export** while MacCad is preparing the PDF. An earlier file stays intact until the new sheet is installed. MacCad reports the destination when the export finishes.

On **Sheet**, use **Paper** to choose A3, A4, Letter (11 × 8.5 in), or Tabloid (17 × 11 in) in landscape. Use **Scale** to choose **Automatic** fit or a fixed print ratio. MacCad shows a fit preview and disables export if the selected ratio exceeds the page. Small cut regions retain a hatch stroke at reduced scales, with the hatching clipped to the material. Print at actual size to preserve the PDF ratio.

Use the plus and minus controls beside **Preview zoom** to inspect callouts, then scroll to see more of the enlarged sheet. Choose **Fit Page** to see the whole sheet again. The same body's preview keeps its zoom as the sheet updates. **Scale** still sets the print ratio.

Moving or reversing the cut updates the section while reusing the other views. The previous sheet stays visible with an **Updating drawing** indicator until the new sheet is ready. Export uses the refreshed sheet.

Use **Sheet → Title Block…** to add the part number, drawing revision, or material. Choose **Apply** to update the sheet and **Save Layout** to keep the entries with that body. The model revision shown in the header continues to track the geometry.

Turn on **Hidden Edges** to show concealed edges as dashed lines in Top, Front, and Right. This can show the floor of a blind hole in a side view. **Save Layout** keeps the setting with the selected body.

Turn on **Isometric View** to add a reference view of the part. The **Isometric (NTS)** inset fits the spare space beside the notes. Use the orthographic and section views for measurements and printing at the stated scale. **Save Layout** keeps the option with the body.

### Enlarge part of a view

Choose **Sheet → Detail View… → Show Detail View**, then pick **Top**, **Front**, or **Right** and select **2×**, **3×**, or **4×**. Move the crop with **Horizontal Center** and **Vertical Center**. The percentages run from the left or bottom of the projected body to its right or top. The B marker shows the region enlarged in **Detail B**. The inset follows the current model and uses the source view’s printed scale multiplied by the chosen enlargement.

Use **Save Layout** to keep the crop with the selected body, then save the part. If the crop contains no visible outline, move it toward an edge or opening. If the inset and notes do not fit, choose a larger paper size or adjust the optional views. The base drawing stays available while you correct the crop.

### Dimension a rectangular pocket

For a rectangular sketch on a planar face of the target, use a one-sided **Cut** with **Fixed Depth** and zero taper. In the shop drawing, open **Dimensions → Pocket Dimensions…**. Add **Pocket Width** in a view looking into the recess and pick a highlighted floor edge. Add **Pocket Depth** in a side view and pick the span from the entry plane to the floor. The named target menu helps when two markers overlap.

Enter optional upper and lower tolerance magnitudes, then add the dimension. **Save Layout** keeps the references with the body. The drawing pairs pocket dimensions with their **PD** guides and recalculates their values after model edits.

Width remains available while the full rectangular floor and chosen visible edge survive later operations. Depth requires the intact entry and floor, and follows compatible downstream Hole features. Use **Repair** to choose a new reference, or remove the dimension. An unavailable reference leaves the current preview available and blocks drawing export.

![Steel Bolt-Circle Flange in Sheet with its six-hole callout, section and isometric view](screenshots/bolt-circle-shop-drawing.jpg)

## Parts list

Choose **File → Parts List…**, search for **Parts List** with Command-K, or choose **Parts List…** from the drawing's **Export** menu. The list follows the committed model and includes hidden solids. Verified linked instances and [Sketch Point Pattern](solid-modeling.md#pattern-a-body-at-sketch-points) copies of the same design version share a quantity row. Independently edited copies or copies using different versions of a source design appear separately. Move and assembly placement preserve the linked quantity.

Choose **Export CSV…** for a spreadsheet-ready list with quantities, hidden counts, exact native volume per unit in cubic millimeters, and source body and feature IDs. CSV files can be up to 4 MiB. If the list reports a failed rebuild or unverified body, repair the model before exporting. The configuration fabrication archive continues to provide one row for each exported body so every entry identifies its STEP occurrence and STL file.

### Trace a balloon to a subassembly

On a copy of [Imperial Turret](../Examples/245%20Imperial%20Turret.maccad), [move Cartridge 1 and Cartridge 2 into Service Pair](assembly-motion.md#build-a-subassembly). Open **File → Parts List…**. Each nested part has a dotted number beside its name. Hover over the name to see the branch. Instances of the same design in separate branches now have separate subtotals. Check that the overall quantity and volume are unchanged.

**Export CSV…** adds `assembly_item`, `assembly_path` and `component_id` for nested models. Open **Drawing → Exploded Assembly Drawing… → Style → Parts List**. Match the balloon to the numeric `item` and the branch label to `assembly_item`. Re-export after regrouping. The numbers reflect the current tree and can change when members move. For automated comparison, use `componentID` and the source design IDs from `maccad_parts_list`. [Reproduce the Imperial check through MCP](../Scripts/verify-hierarchy.py).

### Weigh a parts list

Open a copy of [Zaniah Gauge Set](../Examples/collections/inspection.md#178-zaniah-gauge-set) and choose **File → Parts List…**. Find **Gauge sleeve**. All eight sleeves share the same geometry and [saved density](inspection-and-exchange.md#measure-with-saved-densities), so you can read both **Unit Mass** and **Mass Subtotal** in kilograms.

1. Click **Edit Densities…**. In **Mass Properties**, switch **Scope** to **Visible** and keep **Density** on **Saved**. Choose **Sleeve 8** under **Edit body**.
2. Change **2700** to **7800 kg/m³** and click **Save**. Return to the parts list. **Unit Mass** now reads **Mixed**. The row still counts eight sleeves and the subtotal rises from **0.0769514 kg** to **0.0951205 kg**.
3. Choose **Export CSV…**. Compare the result with the [mixed-density CSV](../Examples/drawings/zaniah-mixed.csv) or [repeat the edit through MCP](mcp.md#inspect-and-export-a-parts-list). Mixed rows leave the shared density and unit mass blank.

The parts list includes hidden bodies. If a copy lacks a density, its row reports the missing count and the overall total stays pending. **Edit Densities…** takes you to the first missing body. With no densities assigned, the table and CSV keep their original volume-only layout.

## Export an exploded assembly drawing

1. Open **View → Exploded View…**, group the bodies, set each group's direction and distance, and choose **Save Layout**. Save the part to reopen the same layout later.
2. Choose **Drawing → Exploded Assembly Drawing…** in Solid or **Drawing…** in the exploded view editor. The A3 landscape sheet uses the saved groups and visible model bodies. Dashed arrows show projected motion and numbered leaders attach to visible group outlines. Unassigned bodies appear in their assembled positions.
3. Choose **Engineering** for the white vector sheet or **Presentation** for a dark sheet with shaded bodies, colored group highlights, and an **Assembled** inset. Both use one A3 landscape page and the current saved explosion. The inset shows the visible bodies at their assembled positions.
4. Use **Fit Page** or the zoom controls to inspect the sheet. Choose **Export PDF…** to save the current style. Use **Cancel Export** to stop a pending export.

Choose **Patent Figure** for a monochrome isometric plate with numbered leaders and a single figure label. The number is 100 plus the saved group position. A group needs a visible edge for a leader. Reordering the groups changes their numbers. Check the figure and any references together before use. The drawing style makes no claim about filing requirements.

[![Antikythera exploded as a monochrome figure with ten references](../Examples/screenshots/241-figure.png)](../Examples/drawings/241-antikythera-figure.pdf)

For the same PDF over MCP, pass `style:"figure"` to `maccad_export_exploded_pdf` with the open document, revision and a new absolute PDF path.

Engineering uses sampled visible outlines at a fitted reference scale. Presentation embeds shaded views and keeps labels and leaders as PDF text and linework. Hidden bodies are omitted from both views. If a saved group member is unavailable or a visible body's history needs repair, the sheet shows the available geometry and names the issue. Restore the source geometry or update the group before exporting.

One sheet supports up to 2,048 visible bodies and 24 group labels. Visible bodies outside the exploded groups also count toward the body limit. Very detailed meshes or linework can still exceed a sheet's geometry budget. Hide unnecessary detail or isolate the components you want to illustrate.

### Match balloons to the parts list

Open [Monarch Toolroom Lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe), then **Drawing → Exploded Assembly Drawing… → Style → Parts List**. Compare item numbers against **File → Parts List…** or the exported CSV at the same model revision. Each balloon points to one visible occurrence of its design. Quantities include hidden copies. Items with no visible attachment are listed without a leader.

Each A3 page groups up to 16 items and arranges labels by their projected height. Item numbers follow the parts list order across pages. Compare sheet 1 in the [ballooned assembly PDF](../Examples/drawings/monarch-parts-list.pdf) with the preview. On a copy, hide **Cooling louvre** (item 7). Its leader disappears and the label becomes **Item 7 · Qty 1 · Hidden**. The quantity stays at one. Re-export the parts list and PDF together after changes to assembly membership.
