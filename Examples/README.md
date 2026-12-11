# MacCad examples

Clone or download the repository to get the complete `.maccad` packages. In MacCad, choose **File → Open** and select an example below. Duplicate the package in Finder before making edits if you want to keep the original. For named parameters, use **Model → Parameters…**, then **Preview** and **Apply**.

| Level | Model | What to try |
| --- | --- | --- |
| Beginner | [01 First Plate](01%20First%20Plate.maccad) | Inspect the dimensioned 60 × 40 mm sketch and its extrusion. Change `plate_thickness` from 8 to 12 mm. |
| Beginner | [02 Counterbored Mounting Plate](02%20Counterbored%20Mounting%20Plate.maccad) | Change `bore_diameter` from 5.2 to 6 mm to update all four through holes. Use **Section** to see the counterbore seats. |
| Intermediate | [03 Steel Bolt-Circle Flange](03%20Steel%20Bolt-Circle%20Flange.maccad) | Open **File → Shop Drawing…** to see the saved sheet layout with a section, a countersunk-hole callout, center marks, and a bolt circle. Edit the hole pattern to see the drawing update. |
| Intermediate | [04 Rounded Aluminum Enclosure](04%20Rounded%20Aluminum%20Enclosure.maccad) | Change `wall_thickness` from 3 to 4 mm. The rounded enclosure retains its exterior dimensions and independent 4 mm floor. |
| Intermediate | [05 Hollow Tube Elbow](05%20Hollow%20Tube%20Elbow.maccad) | Follow a path-normal circle along two straight runs and a tangent 90° bend. Change `tube_wall` from 1.5 to 2 mm. |
| Advanced | [06 Modular Pin Fixture](06%20Modular%20Pin%20Fixture.maccad) | Change `column_pitch` from 23 to 25 mm. The base's clearance holes and the 12 separate steel pins share the same spacing. |
| Advanced | [07 Machining Plate](07%20Machining%20Plate.maccad) | Trace a 25-feature history with 11 cuts and a finishing fillet. Suppress the final **Fillet** to see the plate before edge finishing. |
| Very complex | [08 Split Transition Duct](08%20Split%20Transition%20Duct.maccad) | Inspect the four loft profiles, including a rounded rectangle and an offset round outlet. Change `duct_wall` from 2.5 to 3 mm to rebuild both halves of the split duct. |
| Very complex | [09 100-Body STEP Assembly](09%20100-Body%20STEP%20Assembly.maccad) | Switch the body navigator to **By Assembly**. Search for `Plate-r6` and isolate or hide matching bodies. The STEP solids and assembly hierarchy are embedded in the package. |

## Recent modeling and drawing features

| Level | Model | What to try |
| --- | --- | --- |
| Advanced | [10 Metric Thread Pair](10%20Metric%20Thread%20Pair.maccad) | Inspect the modeled M10 × 1.5 threads on the steel stud and inside the aluminum nut. Change `engagement` from 4.5 to 6 mm to lengthen both threads. Use **Section** to look into the bore. |
| Advanced | [11 Tangent Spline Tube](11%20Tangent%20Spline%20Tube.maccad) | Change `guide_rise` from 4 to 7 mm to move a spline control point. The two spans stay tangent at the join and the hollow sweep follows the new path. |
| Advanced | [12 Drafted Housing with Linked Drawing](12%20Drafted%20Housing%20with%20Linked%20Drawing.maccad) | Select **Drafted Housing Blank** in Blueprint to see the draft callout, then change `draft_angle` from 8° to 10°. Open the saved **Tabloid** shop drawing and change `section_z` from 2 to 8 mm to move the cut from the floor into the open cavity. |
| Advanced | [13 Face-Offset Fixture](13%20Face-Offset%20Fixture.maccad) | Change `roof_gap` from 1.5 to 2.5 mm to shorten the joined riser while preserving its slope. Change `pocket_floor` from 2 to 3 mm to leave a thicker floor under the separate pocket. |
| Intermediate | [14 Blind Counterbore Grid](14%20Blind%20Counterbore%20Grid.maccad) | Change `hole_floor` from 2 to 3 mm to raise the floors of all six counterbores. The saved **Letter** drawing sections through the middle row and shows the signed end offset. |
| Intermediate | [15 Curve-Guided Bore](15%20Curve-Guided%20Bore.maccad) | Edit **Sliding Bore Center on Construction Rail** and drag the circle center along the finite guide. Change `rail_end_height` from 10 to 22 mm to tilt the guide and move the through bore with it. |
| Advanced | [16 Spindle Cartridge](16%20Spindle%20Cartridge.maccad) | Explore the turned aluminum housing and steel spindle. Change `mounting_pcd` from 88 to 90 mm or `thread_length` from 15 to 12 mm. Select **Aluminum Bearing Housing** and open **Shop Drawing…** to see the saved section and bolt-circle dimension. |
| Very complex | [17 Cyclone Reducer](17%20Cyclone%20Reducer.maccad) | Section the 46-body assembly through **XZ** at **Y = 0** to see both eccentric races. Inspect the spline profiles of the two 15-lobe discs, or select **Scalloped aluminum housing** and open **Shop Drawing…**. [Four-sheet drawing set](drawings/cyclone-drawing-set.pdf). |

See the guides for [solid modeling](../docs/solid-modeling.md), [shop drawings](../docs/shop-drawings.md), and [inspection and file exchange](../docs/inspection-and-exchange.md).
