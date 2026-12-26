# First models

[All examples](../README.md) · [Find by task](../by-task.md)

Change a plate, drill a bolt circle and fit a shaft into its bearing.

| Model | Model | Model |
| --- | --- | --- |
| [01 First Plate](#01-first-plate) | [02 Counterbored Mounting Plate](#02-counterbored-mounting-plate) | [03 Steel Bolt-Circle Flange](#03-steel-bolt-circle-flange) |
| [04 Rounded Aluminum Enclosure](#04-rounded-aluminum-enclosure) | [05 Hollow Tube Elbow](#05-hollow-tube-elbow) | [06 Modular Pin Fixture](#06-modular-pin-fixture) |
| [07 Machining Plate](#07-machining-plate) | [08 Split Transition Duct](#08-split-transition-duct) | [09 100-Body STEP Assembly](#09-100-body-step-assembly) |
| [10 Metric Thread Pair](#10-metric-thread-pair) | [11 Tangent Spline Tube](#11-tangent-spline-tube) | [12 Drafted Housing with Linked Drawing](#12-drafted-housing-with-linked-drawing) |
| [13 Face-Offset Fixture](#13-face-offset-fixture) | [14 Blind Counterbore Grid](#14-blind-counterbore-grid) | [15 Curve-Guided Bore](#15-curve-guided-bore) |
| [16 Spindle Cartridge](#16-spindle-cartridge) |

### 01 First Plate

**Try the 0.53 face picker.** Open a copy and press **⌘K**. Run **Hole**, click near the middle of the plate and preview a **5 mm** bore with **Depth → Through All**. Turn the plate over to see the exit, then choose **Cancel**. [Choose a face from the list instead](../../docs/solid-modeling.md#drill-a-hole-or-bolt-circle).

[![First Plate in MacCad](../thumbnails/1.jpg)](../screenshots/01-first-plate.png)

**Beginner**

Inspect the dimensioned 60 × 40 mm sketch and its extrusion. Change `plate_thickness` from 8 to 12 mm. Then [optimize 256 variations](../../docs/mcp.md#optimize-hundreds-of-variations) for a minimum height of 6.25 mm. The lightest feasible plate has 15,000 mm³ of material. [Try the precision exercises](../by-task.md#precision-exercises). [Make a sealed cavity](../../docs/solid-modeling.md#make-a-sealed-cavity) · [Crossing guide](../../docs/solid-modeling.md#match-a-crossing-guide-plane)

#### Blend three edges on example 01

[Variable corner on the First Plate](../screenshots/01-corner.webp)

On [First Plate](../01%20First%20Plate.maccad), pick a top corner and select its 60, 40 and 8 mm edges in that order. In **Fillet → Three-Edge Corner**, set a 1 mm center radius. Use arm radii 1.5, 2 and 1.25 mm with setbacks 12, 10 and 6 mm. Inspect the transition on each side of the shared corner in [Solid modeling](../../docs/solid-modeling.md).

#### Finish opposite corners on example 01

[Sketch corners](../../docs/sketching.md#trim-extend-and-finish-corners) · [Corner edits through MCP](../../docs/mcp.md#round-or-bevel-a-sketch-corner)

[The plate with one rounded corner and a two-distance bevel](../screenshots/01-plate-corners.webp)

1. On a copy, edit **Dimensioned Rectangle**. Use **Sketch Fillet** on the upper and left sides at **(0, 40) mm**. Enter a **12 mm** radius, preview and apply.
2. Use **Sketch Chamfer** at the opposite corner **(60, 0) mm**. Pick the bottom line first, then the right line. Choose **Two Distances**, enter **15 mm** and **8 mm**, preview and apply.
3. Finish the sketch. The 8 mm extrusion now has a rounded upper left and a slanted lower right. Its volume is **18,472.779 mm³**.

#### Find the section centroid on example 01

[Section controls](../../docs/inspection-and-exchange.md#blueprint-and-section) · [Measurements through MCP](../../docs/mcp.md#measure-section-areas)

| Bore at X = 15 mm | Bore at X = 45 mm |
| --- | --- |
| [Section with a bore on the left](../screenshots/01-centroid-left.webp) | [Same section with the bore moved to the right](../screenshots/01-centroid-right.webp) |

1. Open a fresh copy of **First Plate**. Choose **Inspect → Section**, **XY** at **4 mm**. Expand **Area centroid**. The uncut rectangle is centered at **(30, 20, 4) mm**.
2. Close Section. Edit **Dimensioned Rectangle**, add an **8 mm radius** circle at **(15, 12) mm** and fix its center. Finish the sketch and repeat the section. Under **Area centroid**, enable **Mark in view and PNG**. The cyan marker at the center of the remaining material shifts away from the opening to **(31.372, 20.731, 4) mm**.
3. Move the circle’s fixed X coordinate to **45 mm**. The cut keeps the same area and perimeter. Turn the marker back on. The centroid moves to **(28.628, 20.731, 4) mm**. Export a viewport PNG to keep the marker in the image.

#### Copy a parameter-driven bore on example 01

[Copy through MCP](../../docs/mcp.md#copy-constrained-sketch-geometry) · [Sketch selection](../../docs/sketching.md#select-constrain-and-edit-geometry)

| Two Ø8 mm bores | Four Ø12 mm bores |
| --- | --- |
| [Two bores along one edge of First Plate](../screenshots/01-copy-pair.webp) | [Four larger bores on the thicker plate](../screenshots/01-copy-four.webp) |

1. On a fresh copy, edit **Dimensioned Rectangle**. Draw a circle centered at (12, 10) mm. Fix the center and set its radius to `plate_thickness / 2`.
2. Select the circle, press **⌘C** then **⌘V**, and place the copy at (48, 10) mm. Apply the paste. Copy both circles together and place their first center at (12, 30) mm.
3. Finish the sketch. Increase `plate_thickness` from 8 to 12 mm. All four holes grow from 8 to 12 mm in diameter while their centers stay fixed. The new volume is 23,371.328 mm³.

### 02 Counterbored Mounting Plate

[![Counterbored Mounting Plate in MacCad](../thumbnails/2.jpg)](../screenshots/02-counterbored-mounting-plate.png)

**Beginner**

Change `bore_diameter` from 5.2 to 6 mm to update all four through holes. Use **Section** to see the counterbore seats. [Select the top face and choose **Edit Depth**](../../docs/solid-modeling.md#edit-a-face-on-the-model). Enter **17 mm** and watch all four counterbores follow the new surface in the live preview. The four counterbores follow the raised face. Export and import STEP, then [recognize the eight bore walls](../../docs/reverse-engineering.md#recognize-machining-features) and enlarge just one bore to 5.6 mm. [See the overlay](../../docs/screenshots/direct-preview.png). [Attach a bore tolerance and change the diameter to 6 mm](../../docs/precision-inspection.md#attach-tolerances-to-a-bore)

#### Round-trip a toleranced bore on example 02

On [Counterbored Mounting Plate](../02%20Counterbored%20Mounting%20Plate.maccad), set the pilot to 6 mm. Choose **3D PMI → Export PMI → STEP AP242**. Import the STEP into a fresh document and check the **6.000–6.035 mm** limits, virtual **Ø5.970** and datum order A, B, C. See [Precision inspection](../../docs/precision-inspection.md).

#### Reverse the counterbores on example 02

Open a copy of [Counterbored Mounting Plate](../02%20Counterbored%20Mounting%20Plate.maccad). Select **Four Counterbored Holes** in History and choose **Replace Face**. Pick the underside, then choose **Preview Repair → Apply Repair**. The four 10 mm recesses move to the bottom of the plate. Each shaft stays **5.2 mm** across and the pattern stays **56 × 31 mm**. Undo returns the recesses to the top.

| Original entry | Reversed entry |
| --- | --- |
| [Section through the two front counterbores with the seats at the top](../screenshots/02-entry-top.webp) | [Section showing the same counterbores entering from below](../screenshots/02-entry-underside.webp) |

Use a **Y** section at **12 mm** to see the shoulders in the front row. [Hole guide](../../docs/solid-modeling.md#drill-a-hole-or-bolt-circle) · [Repair through MCP](../../docs/mcp.md#repair-a-native-reference)

### 03 Steel Bolt-Circle Flange

[![Steel Bolt-Circle Flange in MacCad](../thumbnails/3.jpg)](../screenshots/03-steel-bolt-circle-flange.png)

**Intermediate** · [Model package](../03%20Steel%20Bolt-Circle%20Flange.maccad)

Open **File → Shop Drawing…** to see the saved sheet layout with a section, a countersunk-hole callout, center marks, and a bolt circle. Edit the hole pattern to see the drawing update.

#### Measure the countersinks on example 03

[Section controls](../../docs/inspection-and-exchange.md#blueprint-and-section) · [Measurements through MCP](../../docs/mcp.md#measure-section-areas)

| Z = 7 mm · straight bores | Z = 13 mm · countersinks |
| --- | --- |
| [Six 4 mm holes through the flange](../screenshots/03-flange-cut-7.webp) | [Six wider openings at the countersunk end](../screenshots/03-flange-cut-13.webp) |

1. Choose **Inspect → Section**, select **XY**, and enter **7 mm**. Keep the lower half and choose **Look at Section**. The perimeter is **333.009 mm**, including the outer edge, center bore and six bolt holes.
2. Change the offset to **13 mm**. Each bolt opening grows from Ø4 to Ø6 mm. The cut perimeter rises to **370.708 mm** and the area falls from **2,887.124** to **2,792.876 mm²**.

### 04 Rounded Aluminum Enclosure

[![Rounded Aluminum Enclosure in MacCad](../thumbnails/4.jpg)](../screenshots/04-rounded-aluminum-enclosure.png)

**Intermediate** · [Model package](../04%20Rounded%20Aluminum%20Enclosure.maccad)

Change `wall_thickness` from 3 to 4 mm. The rounded enclosure retains its exterior dimensions and independent 4 mm floor. [Taper the walls before Shell](#taper-the-walls-on-example-04)

Try [Manufacturing Checks](../../docs/solid-modeling.md#try-the-checks-on-two-parts) on the original 3 mm shell. With a 4 mm minimum, select **Thin authored section**, then change the wall thickness to 4 mm and run again. The warning clears.

#### Taper the walls on example 04

[Draft Faces](../../docs/solid-modeling.md#draft-solid-walls) · [Insert the taper through MCP](../../docs/mcp.md#draft-faces-before-shell)

On a fresh copy, insert **Draft Faces** just before **Open-Top Shell**. Choose the bottom of **Enclosure Blank** as the neutral face. Select all eight walls and enter **8°**. The opening narrows while the footprint stays 84 × 54 mm. Compare a **Front** section at **Y = 27 mm**. Measure perpendicular to a side wall for **3 mm** and through the base for **4 mm**.

| Straight walls | 8° inward taper |
| --- | --- |
| [Straight enclosure section](../screenshots/04-enclosure-straight.webp) | [Tapered enclosure section with unchanged floor](../screenshots/04-enclosure-taper.webp) |

### 05 Hollow Tube Elbow

[![Hollow Tube Elbow in MacCad](../thumbnails/5.jpg)](../screenshots/05-hollow-tube-elbow.png)

**Intermediate** · [Model package](../05%20Hollow%20Tube%20Elbow.maccad)

Follow a path-normal circle along two straight runs and a tangent 90° bend. Change `tube_wall` from 1.5 to 2 mm.

### 06 Modular Pin Fixture

[![Modular Pin Fixture in MacCad](../thumbnails/6.jpg)](../screenshots/06-modular-pin-fixture.png)

**Advanced**

Change `column_pitch` from 23 to 25 mm. The base's clearance holes and the 12 separate steel pins share the same spacing. [Export a 13-object 3MF](../../docs/inspection-and-exchange.md#send-a-fixture-to-a-slicer) and check the 75 mm span between outer pin centers.

#### Change a curved wall on example 06

On a fresh copy, pick the Fixture Base bore at (20, 20, 5) and Shift-click the Seed Pin side. Use **Replace Face** with a 0.1 mm radial allowance. Change it to 0.05 mm to reduce the bore from Ø10.2 to Ø10.1 mm.

Choose **Seed Pin** in [Modular Pin Fixture](../06%20Modular%20Pin%20Fixture.maccad). Choose **Shell → General Offset → Sealed cavity → Inward**, thickness 2 mm. Add an independent cylindrical wall at 1 mm. Section through X = 20 mm. Change the wall to `row_pitch / 12`. The void shrinks from Ø8 to Ø7 mm and both end caps stay 2 mm thick. See [Solid modeling](../../docs/solid-modeling.md).

### 07 Machining Plate

[![Machining Plate in MacCad](../thumbnails/7.jpg)](../screenshots/07-machining-plate.png)

**Advanced** · [Model package](../07%20Machining%20Plate.maccad)

Trace a 25-feature history with 11 cuts and a finishing fillet. Suppress the final **Fillet** to see the plate before edge finishing.

### 08 Split Transition Duct

[![Split Transition Duct in MacCad](../thumbnails/8.jpg)](../screenshots/08-split-transition-duct.png)

**Advanced** · [Model package](../08%20Split%20Transition%20Duct.maccad)

Inspect the four loft profiles, including a rounded rectangle and an offset round outlet. Change `duct_wall` from 2.5 to 3 mm to rebuild both halves of the split duct.

### 09 100-Body STEP Assembly

[![100-Body STEP Assembly in MacCad](../thumbnails/9.jpg)](../screenshots/09-100-body-step-assembly.png)

**Advanced** · [Model package](../09%20100-Body%20STEP%20Assembly.maccad)

Switch the body navigator to **By Assembly**. Search for `Plate-r6` and isolate or hide matching bodies. The STEP solids and assembly hierarchy are embedded in the package.

## Recent modeling and drawing features

### 10 Metric Thread Pair

[![Metric Thread Pair in MacCad](../thumbnails/10.jpg)](../screenshots/10-metric-thread-pair.png)

**Advanced** · [Model package](../10%20Metric%20Thread%20Pair.maccad)

Inspect the modeled M10 × 1.5 threads on the steel stud and inside the aluminum nut. Change `engagement` from 4.5 to 6 mm to lengthen both threads. Use **Section** to look into the bore.

#### Reverse the Metric Thread Pair

[Model a thread](../../docs/solid-modeling.md#model-a-thread) · [Find rims and thread through MCP](../../docs/mcp.md#model-a-thread-from-a-cylindrical-wall)

1. On a copy of example 10, switch to **Front** and set a **Y** section at **0 mm**. Note which way the groove slopes inside the nut.
2. Edit **External M10 × 1.5** and **Internal M10 × 1.5**. Choose catalog size **M10**, **Left** hand and a **0.5 mm** start offset on both. Keep the original start rims and `engagement` at **4.5 mm**.
3. Both grooves reverse direction. Look for the entry relief at the lower rims and the change in slope across the bore.

| Original right-hand pair | Left-hand pair with entry relief |
| --- | --- |
| [Section through the right-hand shaft and bore](../screenshots/10-metric-right.webp) | [Both left-hand grooves start above a relieved rim](../screenshots/10-metric-left.webp) |

### 11 Tangent Spline Tube

[![Tangent Spline Tube in MacCad](../thumbnails/11.jpg)](../screenshots/11-tangent-spline-tube.png)

**Advanced** · [Model package](../11%20Tangent%20Spline%20Tube.maccad)

Change `guide_rise` from 4 to 7 mm to move a spline control point. The two spans stay tangent at the join and the hollow sweep follows the new path.

### 12 Drafted Housing with Linked Drawing

[![Drafted Housing with Linked Drawing in MacCad](../thumbnails/12.jpg)](../screenshots/12-drafted-housing.webp)

**Advanced** · [Model package](../12%20Drafted%20Housing%20with%20Linked%20Drawing.maccad)

Select **Drafted Housing Blank** in Blueprint to see the draft callout, then change `draft_angle` from 8° to 10°. Open the saved **Tabloid** shop drawing and change `section_z` from 2 to 8 mm to move the cut from the floor into the open cavity.

### 13 Face-Offset Fixture

[![Face-Offset Fixture in MacCad](../thumbnails/13.jpg)](../screenshots/13-face-offset-fixture.webp)

**Advanced** · [Model package](../13%20Face-Offset%20Fixture.maccad)

Change `roof_gap` from 1.5 to 2.5 mm to shorten the joined riser while preserving its slope. Change `pocket_floor` from 2 to 3 mm to leave a thicker floor under the separate pocket.

#### Enlarge the pocket on example 13

[Resize Rectangle](../../docs/sketching.md#resize-a-rectangle) · [Resize through MCP](../../docs/mcp.md#resize-an-existing-rectangle)

| Original pocket | Enlarged pocket |
| --- | --- |
| [Base with a 16 by 17 mm pocket](../screenshots/13-pocket-original.webp) | [Base with a 21 by 26 mm pocket and unchanged riser](../screenshots/13-pocket-larger.webp) |

On a copy, hide the upper plate to see the base. Edit **Pocket Profile** and choose **Resize Rectangle**. Set the width to **21 mm** and height to **26 mm**. Review **Show Solid Preview**, choose **Apply Resize** and finish the sketch. The lower-left corner stays at **(39, 14) mm** and the 2 mm floor stays in place. The base loses **1,096 mm³** while the riser still stops short of the tilted plate.

### 14 Blind Counterbore Grid

[![Blind Counterbore Grid in MacCad](../thumbnails/14.jpg)](../screenshots/14-blind-counterbore-grid.webp)

**Intermediate** · [Model package](../14%20Blind%20Counterbore%20Grid.maccad)

Change `hole_floor` from 2 to 3 mm to raise the floors of all six counterbores. [Map the underside](../../docs/inspection-and-exchange.md#find-thin-walls-across-a-face) at 2.5 mm to see the [six red areas](../screenshots/14-wall-map.webp) disappear. The saved **Letter** drawing sections through the middle row and shows the signed end offset. On a fresh copy, [load simulated measurements](../../docs/shop-drawings.md#check-a-first-article-against-the-hole-table) to find the two errors in the [inspection PDF](../drawings/14-hole-inspection.pdf). [Turn the plate 90°](../../docs/shop-drawings.md#align-a-rotated-fixture) and align the readings using H01 and H02.

### 15 Curve-Guided Bore

[![Curve-Guided Bore in MacCad](../thumbnails/15.jpg)](../screenshots/15-curve-guided-bore.webp)

**Intermediate** · [Model package](../15%20Curve-Guided%20Bore.maccad)

Edit **Sliding Bore Center on Construction Rail** and drag the circle center along the finite guide. Change `rail_end_height` from 10 to 22 mm to tilt the guide and move the through bore with it.

### 16 Spindle Cartridge

[![Spindle and housing with flange mounting holes](../thumbnails/16.jpg)](../screenshots/16-spindle-cartridge.webp)

**Advanced** · [Model package](../16%20Spindle%20Cartridge.maccad)

Explore the turned aluminum housing and steel spindle. Change `mounting_pcd` from 88 to 90 mm or `thread_length` from 15 to 12 mm. Select **Aluminum Bearing Housing** and open **Shop Drawing…** to see the saved section and bolt-circle dimension. [Trace the affected drawing](#trace-the-bolt-circle-on-example-16) [Round-trip both solids through IGES](../../docs/inspection-and-exchange.md#exchange-solids-with-iges)

#### Trace the bolt circle on example 16

[Dependency Inspector](../../docs/solid-modeling.md#trace-dependencies) · [Trace through MCP](../../docs/mcp.md#trace-dependencies)

Try a [reusable feature group](../../docs/solid-modeling.md#save-a-reusable-feature-group). In **File → Part Library… → Feature Group…**, save **Flange Mounting Bolt Circle**. Insert it in a blank document and set `mounting_pcd` to **90 mm**. Only the turned housing and its flange holes appear. Each mounting hole moves out **1 mm**.

Trace **Affected Outputs** for `mounting_pcd`. The first stop is **Flange Mounting Bolt Circle**. The drawing depends on that feature through a hole dimension. The other branch reaches the aluminum housing through **Retainer Bolt Circle**. Switch to the drawing’s **Inputs** to follow the path back to the parameter. Neither trace edits the part.

On a copy, [rename the parameter](../../docs/mcp.md#edit-a-single-parameter) to `mount_circle`, set it to **90 mm** and lock it. Reopen the copy and trace its outputs. The same four items follow the new name. The thread length remains **15 mm**. [Dimensions and parameters](../../docs/solid-modeling.md#dimensions-and-parameters)

[Two rings of counterbored and countersunk holes with persistent tags in MacCad](../screenshots/16-hole-table.webp) · [View details](../drawings/16-hole-table.pdf)

On another copy, [add a Top hole table](../../docs/shop-drawings.md#locate-holes-from-one-origin) with **Bounds center** as the origin. Save the layout and increase `mounting_pcd` from **88 to 90 mm**. H01 moves from X 44 to 45 mm. The inner ring stays put. Compare the [original two-sheet PDF](../drawings/16-hole-table.pdf) or [read all 14 centers through MCP](../../docs/mcp.md#read-a-hole-table).
