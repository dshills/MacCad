# Skeletons and structural frames

[MacCad README](../README.md) · [3D sketches](sketching.md#draw-a-3d-sketch) · [Spatial sweeps](solid-modeling.md#sweep-a-profile-along-a-3d-sketch) · [MCP exercise](#replay-through-mcp)

Make a hollow rectangular frame that grows with one dimension. A master 3D sketch locates its corners. The four rails and a separate pinned route follow the same sketch, so you can change their span together. Use a copy for experiments.

## Stretch Leonardo’s wings

On a copy of [Leonardo](../Examples/276%20Leonardo%20Ornithopter.maccad), use **Model → Parameters…** to change `wing_span` from **1360 to 1440 mm**. In the authored pose each tip moves 40 mm outward while the shoulder and wrist stations stay in place. Open **Model → Frame Designer…**, choose either wing skeleton and inspect the spar and rib lengths. Drag to orbit the skeleton and separate overlapping labels. Select **Copy CSV** to compare the blanks before and after the edit. Across both wings, 164 blanks grow from **10,544.27 to 10,703.60 mm** total.

[![Leonardo in Planform showing the mirrored spars and rib stations](../Examples/screenshots/276-planform.png)](leonardo.md)

## Drive several parts from one sketch

1. In **Model → Parameters…**, add a length named `span` with value **90 mm**.
2. Choose **Model → 3D Sketch…**. Turn **Smooth** off, enable **Close loop** and enter the four XYZ positions below. The sketch closes automatically.
3. At stations 2 and 3, expand **Driving expressions** and enter `span` in **X**. Check **Solved**, then apply.

| Station | X (mm) | Y (mm) | Z (mm) |
| --- | ---: | ---: | ---: |
| 1 | 0 | 0 | 0 |
| 2 | 90 | 0 | 0 |
| 3 | 90 | 60 | 0 |
| 4 | 0 | 60 | 0 |

Expressions set the position of a free station or the offset of a linked station. Geometric relations and constraints then determine the solved position. To place an intermediate rib, use a **Between** construction at fraction **0.5** of a pair of earlier stations. To keep both sides symmetric, use a mirror construction. Clear an expression to return to the coordinate field.

To make an independent route that follows this master, start another 3D sketch in the same component. Give it two stations. Select station 1, open **Constraints**, add **Fix position** and choose the earlier 3D sketch under **Target**. Set **Master station** to 1 and set the Z offset to **10 mm**. Repeat for station 2 with master station 2. Sweep a **4 mm** circle along this route. Both ends now track the master.

Keep the station numbers stable. To extend the master, append after the last station. MacCad prevents inserts or deletions that would redirect an existing frame, pin or coordinate expression to a different station.

## Make and resize the frame

1. Choose **Model → Frame Designer…**. Choose the original four-station loop in **Skeleton**. The diagram shows proposed spans in orange and existing members in cyan.
2. Choose **Rectangle**. Set **Width** to 10, **Height** to 20 and **Wall** to 2 mm. Enable **Miter every segment**. The preview should show **4 proposed · 340 mm stock**. Choose **Create Frame**. Each member becomes an editable solid.
3. Reopen **Frame Designer**. Select an existing row to adjust its stock or joint. **New** starts another member. Choose **Copy CSV** for the selected skeleton's cut list.
4. Set `span` to **120 mm** in Parameters and recheck the frame. The two long blanks increase from 100 to **130 mm** each. The two short blanks stay at **70 mm**. Total stock becomes **400 mm**. The pinned route now ends at **[120, 0, 10] mm**.

### Choose a joint

For individual members choose **From** and **To** stations. These can be nonconsecutive, for example a diagonal from 1 to 3. The member runs straight between solved stations even on a smooth route. Use a sweep for a curved part.

| End treatment | How to specify it |
| --- | --- |
| Square | Cut perpendicular to the member. A positive gap shortens that end along the member axis. |
| Miter | Select the station across the joint on the neighboring member. For 1 → 2 → 3, give the first member end station 3 and the second member start station 1. Their common cut plane bisects the corner. |
| Butt | Select a second station on the through member. Enter its full thickness in the joint plane. The cut follows the near side of the through member. Update the thickness if that stock changes. |
| Saddle | Select a second station along a round rail. Enter its outside diameter. A cylindrical cut fits the branch end around the rail. |

Use **Round** for rods or tubing. Set wall to zero for solid stock. Rectangular height initially follows projected Z, or X on a vertical member. Roll rotates the profile about its axis. Match the rolls at nonplanar corners and inspect the fit. Miter planes alone do not ensure matching faces when profiles or rolls differ. Butt cuts use a flat contact plane. Choose **Saddle** to wrap a branch around a round rail.

The cut list reports one row per enabled member before any later machining. **Center** measures between the two cut-plane intersections along the axis. **Blank** includes enough length for both long points. Angles are measured from a square cut, so a right-angle miter reads 45°. The CSV includes inward plane normals in component coordinates. Add saw kerf and any shop allowances separately.

## Choose a structural section

[![Brunel’s beam end and trolley rollers](../Examples/screenshots/287-sections.webp)](../Examples/287%20Brunel%20Shop%20Crane.maccad)

Open [Brunel](../Examples/collections/inspection.md#287-brunel-shop-crane). Choose **Model → Frame Designer…** and select the **Portal** skeleton.

1. Click **Runway** in the cut list. The I-beam is **76 mm** wide and **94 mm** high with a **6 mm** web and **9 mm** flanges. The dot in the section preview marks the center of the outside bounds.
2. Select **Foot 425**. The channel uses a vertical web and two horizontal flanges. Try **Roll** at **180°** and watch the opening reverse. Cancel to keep the original orientation.
3. Set `rail_end` to **580 mm** under **Model → Parameters…**. The **Runway** blank goes from **1040 to 1160 mm** in the cut list. Choose **Copy CSV** to compare the new lengths.

For new members, choose **Angle**, **Channel**, **Tee** or **I-beam** under **Profile**. Set the overall envelope and **Web**. Clear **Use web thickness for flange** to enter another thickness. Positive roll follows the right-hand rule from the start station to the end. The preview looks from the end toward the start.

These sections have sharp corners. Verify mill radii and tolerances against the stock you plan to use. The skeleton follows the center of the outside bounds even on asymmetric sections. End trims account for the actual flange tips. [Create open sections with MCP](mcp.md#create-open-frame-sections).

## Add a gusset plate

[![View under the Brunel crane runway](../Examples/screenshots/287-gusset.webp)](../Examples/287%20Brunel%20Shop%20Crane.maccad)

Recall **Gusset** on [Brunel](../Examples/collections/inspection.md#287-brunel-shop-crane). Edit **East web plate** in History to inspect the connection. Reduce **Opening Ø** from 42 mm to 30 mm. The minimum distance from the opening to the nearest edge increases by 6 mm. Choose **Export Preview DXF…** to save the flat outline and circle in millimeters, then **Update Plate** to apply the change.

To create one from scratch, use **Model → Gusset Plate…** and choose a 3D sketch. The Brunel recipe below recreates a saved plate, so cancel the preview before it duplicates the original.

| Setting | East web plate | What it controls |
| --- | --- | --- |
| Corner, Along A, Along B | 18, 6, 17 | Two rays from the corner follow the bottom of the beam and the column axis. |
| Inset from A, Inset from B | 0, 3.5 mm | Move each line into the angle. Half the 7 mm web thickness brings the plate flush with the web. |
| Leg A, Leg B | 128, 112 mm | Lengths from the intersection of the two inset lines, before clipping. |
| Thickness, Center offset | 9, 0 mm | Center the plate on the skeleton plane. A positive offset follows the right-hand rule from A to B. |
| Root relief, Clip tips | 12, 8 mm | Trim the corner back along both legs. Trim each free tip along the leg and diagonal. |
| Opening Ø | 42 mm | Cut a circle at the original triangle’s incenter. Enter zero for a solid plate. |

Drag the diagram to orbit. The plate follows the master stations when they move. Legs have independent lengths and can extend beyond the direction stations. Check both contacts with **Measure** and run an assembly interference check after changing the support sizes. The design describes plate geometry only. Weld sizing and load capacity require separate engineering review.

[Inspect and export plates with MCP](mcp.md#make-a-gusset-plate)

## Fit a saddle to a round rail

[![The optical cage of Galileo with eight tubular braces](../Examples/screenshots/286-galileo.webp)](../Examples/286%20Galileo%20Reflector.maccad)

On a copy of [Galileo](../Examples/collections/products.md#286-galileo-reflector), compare **Saddles** and **Fishmouth** in Saved Views. Two braces lift off their rails in the second view.

1. Open **Model → Frame Designer…**, select **Optical cage** and choose **Brace 1 • -1** in the cut list. Stations 5 and 6 lie on the two rail axes. Both ends of this 14 mm tube use **Saddle**.
2. For the start, station **1** gives the rail direction. For the end, station **3** gives the other rail direction. Each rail has a **24 mm** outside diameter. The notch follows the outside cylinder, including the slope where the tube meets the rail.
3. Cancel the editor. Increase `brace_spread` from **54 mm** to **61 mm** in **Model → Parameters…**. Check the same brace again. Its blank length rises from **255.73 mm** to **256.88 mm**. All 16 ends update with the master stations.

The rail diameter is a dimension of the cut. Use a shared expression to keep the notch and rail together when you resize them. Use a rail wider than the branch’s outside diameter or rectangular diagonal by more than 0.002 mm. The rail axis extends in both directions, so check that the physical rail covers the joint. Use **Measure → Interference** on the assembled parts.

A gap shifts the entire notch along the branch axis. The shortest surface clearance can be smaller than that axial shift. The center length and end angles use the tangent at the centerline. The blank reaches the long points of the curved cuts and excludes shop allowances. [Edit the joint through MCP](mcp.md#fit-a-tubular-brace).

## Drive matching members from one parameter

With Galileo still at **61 mm** spread, open **Frame Designer…**. Select a rail in the saved cut list. Under **Driving expressions**, its diameter reads `rail_od`. The wall formula `(rail_od - 20 mm) / 2` holds the bore at **20 mm** for the 19.9 mm end inserts. Select a brace. **Start stock** and **End stock** both reference the same parameter.

1. Cancel and set `rail_od` from **24 mm** to **22 mm** in **Model → Parameters…**.
2. Check the eight rails and all 16 saddle cuts. Each rail now has a **1 mm** wall. The smaller rails let each brace extend farther toward the axis, increasing its blank length to **259.41 mm**. Export a fresh wrap and plan before marking the tubes.
3. Restore **24 mm** for the original clamp sleeves. Their bores stay at 24 mm, leaving a 1 mm radial gap in the smaller-rail study.

To build your own link, enter a named dimension or a formula such as `(rail_od - 20 mm) / 2` in **Wall or web**. Use millimeters for lengths and degrees for roll. Clear a formula to make the current value editable again. If a new profile or joint makes an expression unavailable, clear it before applying.

[Drive member sizes through MCP](mcp.md#drive-frame-dimensions)

## Print a full-size tube wrap

Open [Galileo](../Examples/286%20Galileo%20Reflector.maccad) at the original 54 mm brace spread. In **Model → Frame Designer…**, select **Optical cage** and click **Brace 1 • -1** in the cut list. Choose **Tube Wrap…**. Select **A4** to put both ends on one sheet. Letter splits this member across two sheets.

1. Export **PDF…** and print at **100%**. Disable page fitting. Check the **50 mm** bar with a ruler before marking any stock.
2. If the pattern spans sheets, match the registration crosses. Row 1 starts at the bottom and column 1 at the left.
3. Follow the black outline. Wrap with the ink outside, stations **5 → 6** running from left to right. The two horizontal edges meet along the width axis shown on the sheet. Clockwise angles are viewed from the end station.
4. The 14 mm tube wraps once in **43.982 mm**. Mark both outside profiles before removing the paper. The template describes the original member. Allow separately for cutting width, inside-wall fit, bevels and later operations.

**SVG…** writes a single full-size outline. **CSV…** gives wrap distance, clockwise angle and both cut coordinates measured from the left end of the blank. The first and last samples meet at the seam. Change the spread to **61 mm** and export again to see the revised ends.

[Open the sample PDF](../Examples/drawings/286-tube-wrap.pdf) · [Export with MCP](mcp.md#export-a-tube-wrap)

## Plan cuts from stock bars

On [Galileo](../Examples/286%20Galileo%20Reflector.maccad), eight braces nearly fit on two bars. An extra millimeter per brace changes the shopping list.

1. Choose **Model → Frame Designer…**, select **Optical cage** and choose **Plan Stock…**. This uses the saved cut list. Apply pending member edits first.
2. Enter **1050** for bar length, **2** for kerf per blank, **8** for trim at each end and **100** for the shortest tail to keep. Use one set.
3. At the original **54 mm** spread you need four bars. Two supply the 24 mm rails. Each of the other two yields four 14 mm braces. Open the [sample cutting plan](../Examples/drawings/286-stock-plan.pdf).
4. Close both panels. Change `brace_spread` to **61 mm** and repeat. Only three longer braces fit each bar, so buy a fifth bar. Try **1052 mm** stock to fit four braces again.

The blue and teal blocks are square blanks rounded up to 0.001 mm, including any material needed for miters and saddles. Measure **Start** and **Stop** from one raw end. Reserve one kerf after every blank, even the last. Include any end-cleanup kerfs in your trim allowance. Shape the joints after cutting. Amber tails meet the reuse threshold. Waste includes kerfs, trims and short tails.

The planner keeps section sizes, appearances and densities separate. Confirm material grades and workholding before cutting. It assumes a single bar length, with fresh stock for each group. **Minimum bar count** means the count is proven for those assumptions. **Best found** shows the lower bound when the search could not close the gap. The reuse threshold classifies tails without changing the packing.

[Run a batch through MCP](mcp.md#plan-frame-stock)

## Replay through MCP

Use the full catalog or `--mcp-tools spatial,studies`. Supply the open document ID and latest revision on each modeling call. Create the `span` length with `maccad_edit_parameter` and apply the ready plan. Send this to `maccad_sketch_3d`.

```json
{
  "smooth": false, "closed": true,
  "stations": [
    {"point":[0,0,0]}, {"point":[90,0,0]},
    {"point":[90,60,0]}, {"point":[0,60,0]}
  ],
  "coordinates": [
    {"station":2,"axis":"x","formula":"span"},
    {"station":3,"axis":"x","formula":"span"}
  ]
}
```

Use the returned `featureID` for `MASTER`. Send these fields to `maccad_frame` with `preview:true` first, then repeat without preview.

```json
{
  "source":"MASTER",
  "members":[
    {"from":1,"to":2,"profile":"rectangle","width":10,"height":20,"wall":2,"startMiter":4,"endMiter":3},
    {"from":2,"to":3,"profile":"rectangle","width":10,"height":20,"wall":2,"startMiter":1,"endMiter":4},
    {"from":3,"to":4,"profile":"rectangle","width":10,"height":20,"wall":2,"startMiter":2,"endMiter":1},
    {"from":4,"to":1,"profile":"rectangle","width":10,"height":20,"wall":2,"startMiter":3,"endMiter":2}
  ]
}
```

Pass a member's `featureID` with its complete revised definition to replace it. Use `startButt` and `startStock` or `endButt` and `endStock` for a butt trim. Optional `startGap`, `endGap` and `rollDegrees` adjust placement. Omit `members` to read the cut list, including `cutListCSV`, `totalBlankMM` and per-piece body IDs. Omit `source` as well to include every frame.

For a separate route in `maccad_sketch_3d`, use a constraint like `{"kind":"fixed","stations":[1],"pin":{"source":"MASTER","station":1,"translation":[0,0,10]}}`. Omit `coordinates` on edit to keep current expressions, or pass an empty array to remove them.

The [native workflow check](../Scripts/verify-frames.py) creates a disposable document, verifies the cut list and pinned route, edits one member and the parameter, then checks body identities after save and reopen. Add `--leonardo` to check the wing exercise on a disposable copy as well.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-frames.py /Applications/MacCad.app/Contents/MacOS/MacCad
```
