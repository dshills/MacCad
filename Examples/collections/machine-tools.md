# Machine tools

[All examples](../README.md) · [Find by task](../by-task.md)

Follow the drive through a lathe, index a blank or change tools on a five-axis mill.

**Start here** · [Inspect Veloce](#386-veloce-high-speed-cnc-spindle-cartridge) · [Program Fabrica](#384-fabrica) · [Spin the Officina flywheel](#367-officina-flywheel) · [Run Officina](#368-officina) · [Operate Torricelli](#339-torricelli) · [Explore Galvani](#294-galvani-five-axis-machining-center)

| Model | Model | Model |
| --- | --- | --- |
| [19 Aster Indexer Housing](#19-aster-indexer-housing) | [21 Orion Index Table](#21-orion-index-table) | [22 Kestrel Rail Vise](#22-kestrel-rail-vise) |
| [33 Altair Tilt Table](#33-altair-tilt-table) | [65 Tucana Linear Stage](#65-tucana-linear-stage) | [109 Spica Segment Chuck](#109-spica-segment-chuck) |
| [114 Aludra Precision Slide](#114-aludra-precision-slide) | [141 Deneb Segmented Chuck](#141-deneb-segmented-chuck) | [199 Riverton Lathe Spindle](#199-riverton-lathe-spindle) |
| [225 Achernar Spindle](#225-achernar-spindle) | [231 Proxima Spindle](#231-proxima-spindle) | [232 Shaula Mandrel Family](#232-shaula-mandrel-family) |
| [238 Atlas Rotary Indexer](#238-atlas-rotary-indexer) | [245 Imperial Turret](#245-imperial-turret) | [246 Imperial Cartridge](#246-imperial-cartridge) |
| [283 Universal Dividing Head](#283-universal-dividing-head) | [289 Leonardo Precision Tool Grinder](#289-leonardo-precision-tool-grinder) | [291 Leonardo Wheel Spindle](#291-leonardo-wheel-spindle) |
| [292 Stradivari Automatic Tool Changer](#292-stradivari-automatic-tool-changer) | [294 Galvani Five-Axis Machining Center](#294-galvani-five-axis-machining-center) | [339 Torricelli](#339-torricelli) |
| [367 Officina Flywheel](#367-officina-flywheel) | [368 Officina](#368-officina) | [384 Fabrica](#384-fabrica) |
| [386 Veloce High-Speed CNC Spindle Cartridge](#386-veloce-high-speed-cnc-spindle-cartridge) | | |

### 19 Aster Indexer Housing

[![Aster Indexer Housing in MacCad](../thumbnails/19.jpg)](../screenshots/19-aster-indexer-housing.png)

**Intermediate**

A 160 × 112 × 45 mm housing built as one solid with 22 editable features. It combines face-attached sketches, To Face termination, repeated counterbores, and eight machined shoulder scallops. The preview was rendered from MacCad's verified STL export. [Open the editable model](../19%20Aster%20Indexer%20Housing.maccad) · [Two-sheet A3 shop plans](../drawings/aster-indexer-housing-shop-plans.pdf)

1. Open **Model → Parameters…** and increase `sensor_depth` from 6 to 8 mm. Both 16 × 38 mm recesses deepen together.
2. Change `crown_height` from 20 to 22 mm. The crown face rises from Z45 to Z47 while **To Face** holds the upper bearing seat floor at Z32.
3. Open **File → Shop Drawing…** to see the saved XZ section at Y = 0, hole callouts, and pocket dimensions. Export the refreshed drawing from that window. Page two of the supplied PDF records the original model's bearing seat dimensions, locating coordinates, and machining sequence.

#### Compare the softboxes on Aster

| Tall | Strip |
| --- | --- |
| [Tall Studio highlight on the raised bearing shoulder](../screenshots/19-aster-tall.webp) | [Narrow highlight around the outside of the bore](../screenshots/19-aster-strip.webp) |
| **Square** | **Wide** |
| [Broad square reflection on the aluminum shoulder](../screenshots/19-aster-square.webp) | [Wide reflection across the facing edge of the casting](../screenshots/19-aster-wide.webp) |

In **Saved Views**, recall **Tall softbox**, then **Strip softbox**. Watch the bright band just left of the center bore narrow. Recall **Square softbox** and **Wide softbox** to spread light across the shoulder. These four native Studio images use the same camera, lighting levels and aluminum finish. [Reflections and shadows](../../docs/inspection-and-exchange.md#reflections-and-shadows) · [MCP](../../docs/mcp.md#shape-studio-highlights)

#### Move the Gallery light on Aster

[Aster in Gallery lighting with a broad highlight on the left shoulder and a cool reflection along the bore](../screenshots/19-aster-gallery.webp)

Open the [editable housing](../19%20Aster%20Indexer%20Housing.maccad) and recall **Gallery light** in **Saved Views**. Change **Light Rotation** from **10° to 45°**. The warm reflection moves toward the middle of the shoulder and the left front wall darkens. The camera stays fixed. [Gallery lighting](../../docs/inspection-and-exchange.md#photograph-a-part-with-gallery) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

### 21 Orion Index Table

[![Orion with the blue index arm and brass handle pointing toward the near edge](../thumbnails/21.jpg)](../screenshots/21-orion-index-table.webp)

**Intermediate** · [Model package](../21%20Orion%20Index%20Table.maccad)

[Move a component](../../docs/solid-modeling.md#move-a-component) · [Try it through MCP](../../docs/mcp.md#create-and-place-components)

| Starting position · 0° | Six stations later · 90° |
| --- | --- |
| [Orion with the blue index arm and brass handle pointing toward the near edge](../screenshots/21-orion-index-table.webp) | [The same table with the handle rotated a quarter turn toward the far edge](../screenshots/21-orion-quarter-turn.webp) |

The outer ring has 24 holes spaced 15° apart. Move the blue arm and its four handle parts as a group while the table and central pivot stay fixed.

1. Open a copy, click **Index arm** in the navigator and choose **Model → Move Component…**.
2. Under **Rotation**, set **Z** to **90°**. Leave **World Position** at **0, 0, 19 mm**. Choose **Preview** and compare **Current** with **Proposed**.
3. The handle moves six holes around the dial. Choose **Apply Placement**, then **Undo** to return all five moving solids to their starting positions.

### 22 Kestrel Rail Vise

[![Blue vise jaws with brass liners at opposite ends of the steel guideways](../thumbnails/22.jpg)](../screenshots/22-kestrel-open.webp)

**Intermediate** · [Model package](../22%20Kestrel%20Rail%20Vise.maccad)

[Align to geometry](../../docs/solid-modeling.md#align-a-component-to-geometry) · [Try it through MCP](../../docs/mcp.md#align-components-to-geometry)

| Saved opening · 56 mm | Aligned opening · 12 mm |
| --- | --- |
| [Blue vise jaws with brass liners at opposite ends of the steel guideways](../screenshots/22-kestrel-open.webp) | [Sliding jaw moved toward the fixed jaw, exposing the guideways on the right](../screenshots/22-kestrel-aligned.webp) |

Set the opening by picking the two brass faces that would touch the workpiece.

1. Open a copy, select **Sliding jaw** in the navigator and choose **Model → Move Component… → Align to Component**.
2. Choose **Faces**, set **Gap** to **12 mm** and press Return. Leave **Match Face Normals** off.
3. Pick the inner face of **Sliding brass liner** as **Source** and the opposing face of **Fixed brass liner** as **Destination**. Orbit the view to see each face.
4. Compare **Current** and **Proposed**. The sliding jaw and its hardware move **44 mm** along the rails. Choose **Apply Placement**, then **Undo** to restore the original opening.

### 33 Altair Tilt Table

[![Altair with a 21-hole blue index plate, copper reference bar and brass posts](../thumbnails/33.jpg)](../screenshots/33-altair-tilt-table.webp)

**Intermediate**

[Sketch through three vertices](../../docs/sketching.md#sketch-through-three-vertices) · [Change the plane through MCP](../../docs/mcp.md#sketch-through-three-vertices)

1. In a copy, choose **Tilting grid → Edit Plane Vertices**. Keep **Origin** and **+X direction** on the front silver bar.
2. For **+Y side**, choose the top front inside corner of **Left high reference**, the brass post at **(−50, 22, 30) mm**. Open the sketch and finish it.
3. Switch to **Right** with an **X** section at **0 mm**. The table tilts from **16.26°** to **36.87°**. Its top reaches **34 mm**, up from **18.8 mm**. The 21 bores remain perpendicular to the plate.

| Low copper reference | High brass reference |
| --- | --- |
| [Table sloping gently toward the low reference](../screenshots/33-altair-low.webp) | [Steeper table with the front edge fixed](../screenshots/33-altair-high.webp) |

#### Inspect the tilted plate at mid-thickness

[Section aligned with the top of the index plate](../screenshots/33-altair-section-face.webp)

Start with the original [Altair](../33%20Altair%20Tilt%20Table.maccad). Select the broad upper face of **Index table**. Open [Inspect → Section](../../docs/inspection-and-exchange.md#blueprint-and-section) and choose **Align to Selected Face**. Enter **2.5 mm** for **Depth from face**, then choose **Look at Section**. The cut runs halfway through the 5 mm plate. All 21 bores appear round. Turn on Blueprint and switch to Isometric for [a side-by-side comparison](../screenshots/33-altair-section-split.webp). [Try it through MCP](../../docs/mcp.md#align-a-section-to-a-face).

Expand **Body areas** and find **Index table**. Expect **3,712.425 mm²** of material and **810.415 mm** of perimeter for this plate. The other rows include the supports the plane also cuts. Check the result by subtracting four 4 × 4 mm corner triangles and 21 holes of radius 4 mm from a 96 × 50 mm rectangle. [Measure at several depths through MCP](../../docs/mcp.md#measure-section-areas).

### 65 Tucana Linear Stage

[![Blue perforated shuttle at the left end of a polished spindle](../thumbnails/65.jpg)](../screenshots/65-tucana-start.webp)

**Intermediate** · [Model package](../65%20Tucana%20Linear%20Stage.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Start at 6 mm | Shuttle at 78 mm |
| --- | --- |
| [Blue perforated shuttle at the left end of a polished spindle](../screenshots/65-tucana-start.webp) | [Shuttle advanced along its spindle beside a brass scale](../screenshots/65-tucana-end.webp) |

Open **Model → Assembly Motion…** and set **Traverse** to **106 mm**. With **Minimum gap** at **0.1 mm**, use **Adaptive → Check Travel**. MacCad verifies four intervals over the full 100 mm stroke. Raise the minimum to **0.11 mm**. The gap between **Shuttle** and **Spindle** falls short at the very first pose. For the second image, preview **78 mm**.

### 109 Spica Segment Chuck

[![Twelve tapered orange jaws around a steel spindle](../thumbnails/109.jpg)](../screenshots/109-spica-narrow.webp)

**Advanced** · [Model package](../109%20Spica%20Segment%20Chuck.maccad)

[Taper an extrusion or cut](../../docs/solid-modeling.md#taper-an-extrusion-or-cut) · [MCP](../../docs/mcp.md#draft-a-polygon)

| Inward draft · 9° | Outward draft · −4° |
| --- | --- |
| [Twelve tapered orange jaws around a steel spindle](../screenshots/109-spica-narrow.webp) | [Top view of flared trapezoidal jaws with narrow gaps](../screenshots/109-spica-flare.webp) |

Choose **Top** and change `pull` from 9° to −4°. All twelve jaws flare at the top, narrowing the gaps between them. The base outlines and screw centers stay in place. At Z = 10 mm the section area of one jaw grows from 1,064.09 to 1,404.97 mm².

### 114 Aludra Precision Slide

[![Orange hexagonal shoe and brass dial at the home stop](../thumbnails/114.jpg)](../screenshots/114-aludra-home.webp)

**Intermediate** · [Model package](../114%20Aludra%20Precision%20Slide.maccad)

[Check a transverse slide](../../docs/solid-modeling.md#check-a-transverse-slide) · [MCP](../../docs/mcp.md#check-assembly-travel)

| 25 mm starting position | 125 mm end position |
| --- | --- |
| [Orange hexagonal shoe and brass dial at the home stop](../screenshots/114-aludra-home.webp) | [Shoe and dial at the far end of the steel guides](../screenshots/114-aludra-far.webp) |

In **Assembly Motion**, change **Traverse** from 25 to 125 mm. In **Check Travel**, select **Adaptive**, set **Gap against** to **Datum rail** and enter **0.125 mm** for **Minimum gap**. All four intervals clear. Increase the minimum to **0.13 mm** to see a shortfall at the first position. Apply the move, save a copy and try the return trip.

Edit the **Hex shoe** extrusion and set **Draft Angle** to **16°**. The orange shoe now narrows toward the dial. Repeat the travel check in both directions. The bottom edge still sets the 0.125 mm gap, and all four intervals clear at that setting.

| Tapered shoe at 25 mm | Tapered shoe at 125 mm |
| --- | --- |
| [Tapered shoe beneath the brass dial at the start](../screenshots/114-aludra-taper-home.webp) | [Tapered shoe at the far stop](../screenshots/114-aludra-taper-far.webp) |

### 141 Deneb Segmented Chuck

[![Six blue shoes with copper pads around a stepped hub](../thumbnails/141.jpg)](../screenshots/141-deneb.webp)

**Intermediate** · [Model package](../141%20Deneb%20Segmented%20Chuck.maccad)

[Center a revolve on the sketch](../../docs/solid-modeling.md#center-a-revolve-on-the-sketch) · [MCP](../../docs/mcp.md#center-a-revolve-on-the-sketch)

| 36° shoes | 54° shoes |
| --- | --- |
| [Six blue shoes with copper pads around a stepped hub](../screenshots/141-deneb.webp) | [Wider shoes nearly close the gaps around the same hub](../screenshots/141-deneb-closed.webp) |

1. Open a copy. Edit **Arc shoe** and choose **Show Inputs**. The sketch lies midway between the two amber outlines, 18° from each end.
2. In **Model → Parameters…**, change `shoe_arc` from **36° to 54°**. Each shoe extends another 9° at both ends. The copper pads widen with the shoes, and the black locators stay centered.
3. Look down from **Top**. The nearest gap between adjacent blue shoes drops from **18.30 to 4.61 mm**. This edit changes the shoe geometry in a fixed assembly.

### 199 Riverton Lathe Spindle

[![Riverton cutaway with a stepped spindle nose, tapered rollers and a cobalt blue finned housing](../thumbnails/199.jpg)](../screenshots/199-riverton.webp)

**Advanced** · [Model package](../199%20Riverton%20Lathe%20Spindle.maccad)

[Revolve](../../docs/solid-modeling.md#choose-an-axis-for-revolve) · [Photo Studio](../../docs/inspection-and-exchange.md#photo-studio)

[Inspect the 16-sheet assembly PDF](../drawings/199-riverton-assembly.pdf). In [Assembly Drawing](../../docs/shop-drawings.md#draw-an-assembly), compare the 75 cut components on sheet 2 with the 8:1 bearing detail on sheet 3. Switch **Detail B** from **Front A roller 05** to **Front A roller 13**. The highlight moves below the spindle axis and the vertical center dimension changes from **134.694** to **43.106 mm**.

Follow the 36 mm bore from the spindle nose to the four-groove pulley. In **Saved Views → Bearing train**, look at the two rows nearest the nose. Their rollers taper in opposite directions. A third row sits behind the brass index wheel. All 46 rollers are separate solids.

| Bearing train | Drive end |
| --- | --- |
| [Side view of the three roller rows and copper ribs](../screenshots/199-riverton-elevation.webp) | [Pulley, slotted locknut and bronze liner at the drive end](../screenshots/199-riverton-drive.webp) |

| Register | Enclosed spindle |
| --- | --- |
| [Six bronze bushes and six socket inserts around the spindle bore](../screenshots/199-riverton-register.webp) | [The same assembly with the finned housing closed](../screenshots/199-riverton-closed.webp) |

1. Open a copy of Riverton. Recall **Spindle nose** for the opening shot.
2. In **Model → Parameters…**, change `coverage` from **242°** to **360°**. Choose **Preview** and **Apply** to close the jacket and bearing cups together. Return to **242°** to see inside again.
3. Recall **Register**. Change `mount_pcd` from **114 mm** to **120 mm**. Each bronze bush and its counterbore move outward by 3 mm. The six dark sockets stay put. Change `bar_bore` from **36 mm** to **37 mm** to widen the through-bore.
4. Return to Model and choose **View → Exploded View…**. The saved layout lifts the housing above the bearings and drops the shaft below them. All 228 solids belong to 17 groups.
5. Choose **Drawing…** to see the complete spindle on one A3 sheet. Compare the [Engineering PDF](../drawings/riverton-engineering.pdf) with the [Presentation PDF](../drawings/riverton-presentation.pdf) or [export your own](../../docs/shop-drawings.md#export-an-exploded-assembly-drawing).

Press **Command-K** and choose **Product Configurations**. Compare **Cutaway** with **Enclosed** to switch between the two without entering an angle. Both configurations keep all 228 solids.

[Look through the spindle](../../docs/mcp.md#look-through-an-assembly) with a **Top** image probe at `x = 0.46`, `y = 0.50`. Read both 11 mm walls and the 36 mm opening. Move to `y = 0.48` to see the opening narrow along an off-center line.

[Material and gaps through the Riverton spindle](../screenshots/199-riverton-probe.webp)

Riverton is a study model. Its clearances and bearing arrangement are illustrative.

### 225 Achernar Spindle

[![Achernar spindle with a finned cobalt jacket, vented mounting flange, brass housing and six-segment collet](../thumbnails/225.jpg)](../screenshots/225-achernar.webp)

**Advanced** · [Model package](../225%20Achernar%20Spindle.maccad)

[Test manufacturing limits with MCP](../../docs/mcp.md#test-manufacturing-limits-on-the-assembled-model)

Open a copy and recall **Headstock**. Rotate to **Dividing plate** for the index and countersunk pin holes, or **Toolroom** for the cooling fins. The assembly has 165 bodies and 109 features.

**Run the spindle.** On a copy, choose **Play Drive**. Watch the collet turn twice in six seconds. Choose **Edit Drive → Clearance**. The running gap stays at **0.030 mm**. Close the editor and change `journal` to **40.04 mm**. **Model → Design Checks…** now reports a **0.010 mm** gap, below the saved minimum. [Try both limits](../../docs/assembly-motion.md#check-a-spindle-journal-through-two-turns).

[Achernar's journal and bronze liner with an enlarged 0.030 mm gap](../screenshots/225-achernar-running.webp)

[Running clearance PDF](../drawings/225-achernar-clearance.pdf) · [Export the report](../../docs/assembly-motion.md#export-a-drive-clearance-pdf)

**Test an offset axis.** In **Stages**, set the motor’s custom Y center to **0.005 mm**. Switch to **Clearance** to see the running gap drop to 0.020 mm at half a turn. Compare with **0.010 mm** and [inspect the two enlarged sections](../../docs/assembly-motion.md#test-an-offset-spindle-axis). Close without saving.

**Check the fit.** Use the MCP exercise to vary both `journal` and `bore` by **±0.020 mm**. The nominal radial gap is **0.030 mm**. Two limit combinations miss the exercise’s 0.015–0.045 mm range. Tighten both deviations to **±0.010 mm**. All four combinations should pass, with the original dimensions unchanged.

**See the gap.** With **Headstock** recalled, [request a clearance inspection](../../docs/mcp.md#see-a-measured-gap-in-section) for **Spindle journal** and **Bronze liner**. Try a minimum of **0.035 mm** and then **0.025 mm**. The warning clears while the measured gap stays the same.

[Studio, longitudinal section and magnified journal clearance in one inspection sheet](../screenshots/225-achernar-clearance.webp)

**Protect a finished liner.** [Ask MCP to repair the fit](../../docs/mcp.md#repair-a-fit-while-protecting-one-component) using the [repair request](../limits/225-achernar-repair.json). The [side-by-side results](../studies/225-achernar-repair.html) show why the solver chooses a **39.98 mm journal** even though opening the bore also reaches the target.

**Review a proposed fix.** [Preview a 40.08 mm bore](../../docs/mcp.md#review-a-proposal-and-limit-its-scope). Only **Bronze liner** should change. Inspect the proposed clearance at **0.040 mm** and cancel the plan to keep the original design.

**Guard the edit.** [Add a tolerance check to the plan](../../docs/mcp.md#check-tolerance-corners-inside-a-plan). A **40.08 mm** bore with ±0.020 mm on both diameters fails at the loose corner. A **40.07 mm** bore with ±0.010 mm on both diameters passes all four corners.

**Test a saved model.** [Run the spindle checks from Terminal](../../docs/mcp.md#run-saved-checks-from-terminal) with [these requirements](../requirements/225-achernar.json). Look for a **0.020–0.040 mm** gap across four cases.

**Find a tolerance budget.** Use [these inputs](../requirements/225-achernar-budget.json) to [size both tolerances together](../../docs/mcp.md#size-the-tolerances). Increasing the bore from **40.06 to 40.08 mm** should tighten the passing band on each diameter from **±0.015 to ±0.005 mm**.

**Save bronze.** [Rank five bore sizes](../../docs/mcp.md#choose-a-bore-that-passes-at-the-limits) by liner volume. At ±0.010 mm, **40.07 mm** should win. The **40.08 mm** bore saves more material but opens the gap to **0.050 mm** at one corner.

[The rejected 40.08 mm bore with a measured 0.050 mm gap at the loose corner](../screenshots/225-achernar-loose.webp) · [View details](../../docs/mcp.md#inspect-a-rejected-corner)

Open the downloaded [interactive fit study](../studies/225-achernar.html) in a browser. Select row **4** to see which combination fails. Switch to row **3** to see the loose corner meet the upper limit.

**Preserve the spindle passage.** Run the [two line checks](../requirements/225-achernar-stack.json) on the original and on a preview with a **40.08 mm** bore. The axis stays open. The bronze liner’s measured surfaces move **0.010 mm**, twice the allowed displacement. A **40.07 mm** bore passes. [Repeat the exercise through MCP](../../docs/mcp.md#preserve-a-passage-through-an-edit).

[A red pointer marks the boundary shift on a probe through the bronze liner and hollow spindle](../screenshots/225-achernar-stack.webp)

**Try a round gauge.** Run the [19 mm check](../requirements/225-achernar-passage.json) through the spindle. Change `diameterMM` to **20**. The line still looks open, but the lapped bore only admits **19.4 mm**. [Inspect the restriction through MCP](../../docs/mcp.md#check-a-passage-diameter).

[Red dot on the spindle locates a restriction for a 20 mm gauge](../screenshots/225-achernar-passage.webp)

**Recover a misaligned gauge.** [Start 0.5 mm off center](../../docs/mcp.md#find-a-better-axis) and allow up to **1 mm** of parallel movement. The available diameter grows from **18.4** to **19.4 mm**. Repeat with **0.2 mm** of movement. The gauge still misses by **0.1 mm** per side.

[MacCad shifts the gauge onto the spindle axis](../screenshots/225-achernar-alignment.webp)

[Check the entire spindle for interference](../../docs/mcp.md#find-interference-across-an-assembly). Try a temporary **39 mm** bore through MCP. The journal and liner share **5,211.90 mm³** of material. Restore **40.06 mm** and the overlap disappears.

[Achernar’s journal and bronze liner with the overlap isolated in red](../screenshots/225-achernar-interference.webp)

**Compare five journal sizes.** In [Loaded transmission](../../docs/mechanical-design.md#rank-designs-across-operating-conditions), bind **Shaft Ø** to `journal` and **Sleeve Ø** to `bore`. The **40.02 mm** journal misses the 0.01 mm hot clearance requirement. Preview **39.98 mm** to see a remaining margin of about **0.02853 mm**.

[Loaded spindle with bending, stress and support reactions](../screenshots/225-achernar-transmission.webp)

### 231 Proxima Spindle

[![Proxima spindle, round stock and lathe setup](../thumbnails/231.jpg)](../screenshots/231-lathe.webp)

**Beginner** · [Model package](../231%20Proxima%20Spindle.maccad)

Choose **Estimate…** and compare the suggested **2 mm** grooving insert with the **3 mm** sample. The [batch cost estimate](../../docs/solid-modeling.md#estimate-the-cost-of-a-batch) includes a separate warning for the boring bar.

[Play the 39 turning operations](../studies/231-proxima-lathe.html) · [Plan a lathe setup](../../docs/solid-modeling.md#plan-a-lathe-setup). Set **Insert width** to **2 mm** to clear the warning on the 2 mm groove. Keep the separate bar reach warning in view.

[Proxima spindle, round stock and lathe setup](../screenshots/231-lathe.webp) · [View details](../studies/231-proxima-lathe.html)

[See shaft stress](../screenshots/231-shaft-stress.webp) · [Read the stress map](../../docs/mechanical-design.md#read-a-shaft-stress-map). On the [STEP spindle](../exchange/231-proxima.step) choose **Model → Assembly Lens → Shaft stress**. Set load position to **40%** and torque to **0**. Doubling the transverse load from 1,000 to 2,000 N doubles the indicated peak from 6.35 to 12.71 MPa at the 65 mm shoulder.

[Original STEP](../exchange/231-proxima.step) · [Interactive section](../studies/231-proxima.html) · [Shop drawing and turning schedule](../drawings/231-proxima-turning.pdf) · [Rebuild from STEP with MCP](../../docs/mcp.md#recover-an-editable-turning-from-step)

[Proxima’s hollow turned steel spindle, tapered drive end and three cooling ribs in Foundry light](../screenshots/231-proxima.png)

Open the [setup and inspection record](../studies/231-proxima-setup.html). On the [lathe setup panel](../../docs/solid-modeling.md#plan-a-lathe-setup) record **66.01 mm** and **66.03 mm** on the Ø66 ribs with a **±0.02 mm** limit. Only the second reading falls outside the interval.

Recall **Foundry** for the warm reflections, **Softbox** for the turned finish or **Drive end** for the rear taper. To rebuild the editable model from the original STEP solid, try [Model → Recover Turning…](../../docs/solid-modeling.md#recover-a-turned-part-from-step). MacCad recovered a 60-segment section and revolved it around X. Open the sketch to see the internal taper and two bore sizes behind it.

On a copy, change **Model → Parameters → land_diameter_7** from **66 mm** to **67 mm**. All three cooling ribs grow together. In the [turning schedule](../../docs/shop-drawings.md#draw-a-turning-schedule), check the diameters at X = 39, 41, 47, 49, 55 and 57 mm. The chamfer at X = 23 mm keeps its original 66 mm diameter.

[Open the interactive section](../studies/231-proxima.html) in a browser. **Outer land 7** highlights all three ribs. Enter **67**, then choose **Copy request** to [preview the edit with MCP](../../docs/mcp.md#explore-a-turning-in-a-browser).

**Test a longer grip.** Choose **Model → Recover Turning… → Plan Lathe Setup… → Simulate…**. Set the grip to **70 mm**. Inspect the flagged insert entering the opposite jaws. [Simulate stock removal](../../docs/solid-modeling.md#simulate-stock-removal).

**Plan the spindle from round stock.** In **Plan Lathe Setup…**, choose **Size stock to fit… → Round up to 5 mm**, then **Simulate… → Auto sequence**. Set **Nose R** to **0.6 mm**. Open [Setup & inspection](../../docs/solid-modeling.md#plan-machining-and-inspection) and compare the [nine-sheet spindle packet](../drawings/231-proxima-setup.pdf). The Ø80 × 150 mm blank yields **26.4%** finished material across 39 features and 67 inspection checks.

[Proxima spindle and chuck during the turning cycle](../../docs/screenshots/proxima-stock.png)

### 232 Shaula Mandrel Family

[![Standard, Extended and Heavy mandrels rendered side by side in MacCad Photo Studio](../thumbnails/232.jpg)](../screenshots/232-shaula.webp)

**Beginner** · [Model package](../232%20Shaula%20Mandrel%20Family.maccad)

[Standard STEP](../exchange/232-shaula-standard.step) · [Extended STEP](../exchange/232-shaula-extended.step) · [Heavy STEP](../exchange/232-shaula-heavy.step) · [Recover the family with MCP](../../docs/mcp.md#recover-a-family-from-step-samples)

The three mandrels came from separate STEP files. The comparison shows **Standard**, **Extended** and **Heavy** from left to right in different finishes. The editable document has one brass part with three [Product Configurations](../../docs/solid-modeling.md#compare-product-configurations). Recall **Nose** for a close view of the stepped bore.

1. Choose **Model → Product Configurations…**. Compare the three sizes. Preview **Extended** to lengthen the part from **96 to 114 mm** and reduce the rear seats from **Ø24 to Ø20**. **Heavy** keeps the original length and enlarges the front seats to **Ø28**.
2. Return to **Standard**. Preview **Model → Parameters → land_diameter_8** at **23 mm**. The two rear seats shrink together and the end chamfer follows. Both front seats stay at **Ø24**.
3. Cancel that edit. Set **station_35** to **108 mm**. The six preceding stations move **12 mm** with the end. The shoulder at X = 67 mm stays put. Inspect **station_29** to see the inferred formula `station_35 - 26 mm`.

[Check the family against a fixture](../../docs/mcp.md#check-every-saved-configuration-before-applying). The **110 mm** length limit and rear seat check pass on Standard. See [where Extended misses the fixture](../screenshots/232-shaula-seat.webp) and correct that size without changing the others.

[Ask MacCad to repair only Extended](../../docs/mcp.md#repair-one-saved-size). Allow **2 mm steps** in length and rear diameter. The shortest passing sequence keeps **110 mm** of length and restores **Ø24** seats. Choose [Compare Size…](../../docs/solid-modeling.md#review-a-proposed-change-to-one-configuration) before applying. [Open the interactive comparison](../studies/232-shaula-repair.html) and move the divider across the tail.

[The original Extended size and the verified correction](../screenshots/232-shaula-repair.webp) · [View details](../studies/232-shaula-repair.html)

### 238 Atlas Rotary Indexer

[![Atlas with its six-slot table, inspection window and servo drive](../thumbnails/238.jpg)](../screenshots/238-atlas.webp)

**Advanced** · [Model package](../238%20Atlas%20Rotary%20Indexer.maccad)

[Watch the drive](../videos/238-atlas-drive.mp4) · [Explode and reassemble](../videos/238-atlas-exploded.mp4)

[Exploded presentation](../drawings/238-atlas-exploded.pdf) · [Assembly drawing](../drawings/238-atlas-assembly.pdf) · [Larger servo drawing](../drawings/238-atlas-servo-change.pdf) · [MCP walkthrough](../../docs/mechanical-design.md#resize-the-atlas-servo)

| Servo side | Power flow |
| --- | --- |
| [Atlas coupling and adapter](../screenshots/238-atlas-servo.webp) | [Worm drive in gold and table group in cyan](../screenshots/238-atlas-power.webp) |

Recall **Inspection window** and look through the gold frame. Return to Model and choose **Motion → Play Drive**. Each full turn of the worm rotates the table 6° in the opposite direction. Explore the 15 groups in the saved exploded view. The motion illustrates a reduction ratio. The tooth forms are for layout studies.

On a copy, set `servo_diameter` to 16 mm, `servo_flange` to 60 mm and `servo_pitch` to 48 mm in **Model → Parameters…**. Both coupling gaps stay at 0.03 mm and the servo pilot stays at 0.20 mm. Follow the [servo exercise](../../docs/mechanical-design.md#ask-an-mcp-client-to-redesign-the-adapter) to verify withdrawal and regenerate both section views.

### 245 Imperial Turret

[![Imperial in cobalt, brass and steel with six indexed tools](../thumbnails/245.jpg)](../screenshots/245-imperial-turret.webp)

**Advanced** · [Model package](../245%20Imperial%20Turret.maccad) · Linked sources [Imperial Cartridge](#246-imperial-cartridge)

Add a component named **Service Pair**. In Assembly, Control-click **Cartridge 1** and **Cartridge 2** in turn and choose **Move Into → Service Pair**. Use **Move Component** to set the pair’s Z to **20 mm**. Those cartridges rise from Z48 to Z68 while the other four stay put. [Try rigid and flexible assemblies](../../docs/assembly-motion.md#build-a-subassembly).

[Watch the film](../videos/245-imperial.mp4) · [Run the MCP checks](../../docs/mcp.md#refresh-the-imperial-through-mcp)

[Imperial in cobalt, brass and steel with six indexed tools](../screenshots/245-imperial-turret.webp) · [View details](../videos/245-imperial.mp4)

Recall **Royal** and choose **Motion → Play Drive**. Watch the throw move the slotted wheel, then pause halfway. The dial should be 29.43° clockwise with 0.4 mm of roller side clearance and the locking pin 7.6 mm below its starting position. At the end the next station is seated. The movie combines three native exports at presentation speed. The saved drive takes ten seconds.

Save the turret and cartridge as a [project checkpoint](../../docs/project-engineering.md#open-only-the-assembly). Close both designs and open just the turret with **File → Open Lightweight Project…**. In **Engineering Project**, simplify at **30 mm**. The smaller screws disappear from the view. Return to **Full Detail**, then resolve the cartridge to edit all six stations together.

| Index · Technical illustration | Mechanism · Twelve exploded groups |
| --- | --- |
| [The six indexed seats from above](../screenshots/245-imperial-index.webp) | [Exploded brass star, crank and six toolholders](../screenshots/245-imperial-exploded.webp) |

[Edit a cartridge in context](../../docs/assembly-motion.md#edit-a-cartridge-in-context). With **246 Imperial Cartridge** open, select **Cartridge 1** and choose **Edit in Context**. Try **Focus**, then change `cap_height` from 5.6 to 7.6 mm. Use **Review in Assemblies** to check all six caps. [See the highlighted cartridge](../../docs/screenshots/imperial-edit-in-context.png).

**Change the tooling.** Open [the cartridge](#246-imperial-cartridge) alongside the turret. [Preview all six replacements](../../docs/assembly-motion.md#link-all-six-imperial-cartridges) or turn off **Refresh every occurrence of this source** to update one seat at a time.

### 246 Imperial Cartridge

[![The Imperial toolholder with its inlaid travel scale, saddle and triangular insert](../thumbnails/246.jpg)](../screenshots/246-imperial-cartridge.webp)

**Advanced** · [Model package](../246%20Imperial%20Cartridge.maccad)

[Return to the turret](#245-imperial-turret)

In **Model → Parameters…**, change `cap_height` from **5.6 mm** to **7.6 mm**. The central socket screw rises by 2 mm. [Refresh the turret](../../docs/assembly-motion.md#link-all-six-imperial-cartridges) to see the same change six times. For a second exercise, change `stop_gap` from **0.4 mm** to **0.8 mm**. Both adjustable stops under the tool bar retract 0.4 mm.

[Imperial cartridge under progressive Studio lighting](../screenshots/246-imperial-path.webp)

**Try a different finish.** Under **Appearance → Machining & Wear**, give the tool bar Oil Film, the grip collar Engraved Brass, the saddle Fly-Cut Aluminum and the radial slide Worn Steel. Choose **Studio → Path Trace** and watch reflections settle over 16 passes. [Trace the cartridge](../../docs/inspection-and-exchange.md#trace-a-machined-cartridge).

### 283 Universal Dividing Head

[![Green dividing head and matching tailstock supporting a brass gear](../thumbnails/283.jpg)](../screenshots/283-universal-dividing-head.png)

**Advanced** · [Model package](../283%20Universal%20Dividing%20Head.maccad)

[Set the sectors](../../docs/project-engineering.md) · [Verify with MCP](../../docs/mcp.md#review-a-project-with-mcp)

Recall **Thirty seven**. In **Model → Drive Engineering…**, choose **Dividing Head** and enter **37** divisions with a **40** to 1 worm. Advance one turn and three spaces on the 37-hole circle. In **Run Compound Motion**, press **Reset**, set **Divisions** to **37** and choose **Next cut** for **9.72973°**. The crank advances three spaces beyond a complete turn. End motion, preview **Long drawbar** in **Model → Engineering Project…** and apply it. The hollow spindle extends 20 mm toward the change gears.

| Set the sectors | Separate the drive |
| --- | --- |
| [Four drilled circles and brass sector arms](../screenshots/283-index-plate.png) | [Worm and wheel separated from the trunnion and scroll chuck](../screenshots/283-service.png) |

### 289 Leonardo Precision Tool Grinder

[![The grinding wheel, tailstock and motor separated from the bed](../thumbnails/289.jpg)](../screenshots/289-service.webp)

**Advanced** · [Model package](../289%20Leonardo%20Precision%20Tool%20Grinder.maccad) · Linked sources [Leonardo Wheel Spindle](#291-leonardo-wheel-spindle)

[Wheel spindle](#291-leonardo-wheel-spindle) · [86-sheet assembly PDF](../drawings/289-leonardo-grinder.pdf) · [Revised bearing sizes on sheet 86](../drawings/289-leonardo-revised.pdf#page=86) · [Workshop exercise](../../docs/project-engineering.md#run-the-leonardo-grinder)

Recall **Officina**, then run **Compound Motion**. Turn the drive to **30°** to rotate the grinding wheel. Set **Steer** to **90°** and watch the table travel **18 mm** as the workpiece turns. Set **Pitch** to **40°** for **2 mm** of cross feed. Exit the motion preview and recall **Service** to identify the replaceable wheel spindle.

### 291 Leonardo Wheel Spindle

[![Shaft, sleeve and two bearing packs in Race stack](../thumbnails/291.jpg)](../screenshots/291-race-stack.webp)

**Intermediate** · [Model package](../291%20Leonardo%20Wheel%20Spindle.maccad)

[Parent assembly](#289-leonardo-precision-tool-grinder) · [Linked changes](../../docs/project-engineering.md#run-the-leonardo-grinder)

Recall **Race stack**. Increase `bearing_width` from **18 mm** to **22 mm**. Both outer races grow 4 mm. Each adjacent bush shortens to 12 mm. The sleeve and mounting envelope stay fixed. Use **Engineering Project** on the grinder with both copies open to preview both designs together.

[Check the spindle fit](../../docs/precision-inspection.md#check-a-spindle-fit). Compare the nominal shaft fit with the virtual clearance after position tolerance.

[Predict endplay](../../docs/precision-inspection.md#predict-endplay-from-actual-faces) from the Y end planes at −18 and 0 mm. Choose **Model → Precision Inspection → Stack**. Add **Front inner race** ±0.015 mm and subtract **Front outer race** ±0.005 mm. Use ±0.010 mm as the target and 2,000 N/mm stiffness. The range is ±0.020 mm, maximum preload 40 N. The inner race accounts for 90% of variance.

Halve both tolerances and [save a matched-race study](../../docs/precision-inspection.md#compare-matched-races-and-save-a-stack). Enter **Fixture** as the shared process on both terms. The predicted standard deviation drops to **0.00167 mm** while the revised worst case stays at **±0.010 mm**.

[Axial stack contributions and worst-case limits](../../docs/screenshots/leonardo-axial-stack.png)

### 292 Stradivari Automatic Tool Changer

[![The transfer arm between the magazine and the spindle](../thumbnails/292.jpg)](../screenshots/292-exchange.webp)

**Advanced** · [Model package](../292%20Stradivari%20Automatic%20Tool%20Changer.maccad)

[70-sheet assembly drawing](../drawings/292-stradivari.pdf) · [Watch the cycle](../screenshots/292-cycle.gif) · [Pocket detail](../screenshots/292-carousel.webp) · [Service view](../screenshots/292-service.webp) · [Run the changer](../../docs/project-engineering.md#run-the-stradivari-tool-changer)

Recall **Exchange**, choose **Run Compound Motion**, pause and choose **Station 3**. In **Cycle stops**, select **60°** to withdraw the reamer and face mill together, then **120°** to swap them and **180°** to see the reamer seated in the spindle. Choose **360°** to return both tools.

Choose **Done**. In **Engineering Project**, try `gauge` at **42 mm** with **Find passing edit**. The two taper checks fail and MacCad proposes **40 mm**. Compare the proposal before applying.

### 294 Galvani Five-Axis Machining Center

[![The Galvani machining center during traverse with the sliding doors hidden](../thumbnails/294.jpg)](../screenshots/294-galvani.webp)

**Advanced** · [Model package](../294%20Galvani%20Five-Axis%20Machining%20Center.maccad)

[Watch the earlier cycle](../screenshots/294-galvani.gif) · [84-sheet drawing set](../drawings/294-assembly.pdf) · [Exploded presentation](../drawings/294-exploded.pdf) · [Run the solver](../../docs/mcp.md#solve-and-check-five-axis-travel)

Recall [Fixture](../screenshots/294-fixture.webp). Choose **Measure → Interference** and select **Locating sleeve** and **Forging 1** to see 0.02 mm radial clearance. The draw stud and two curved shoes retain the impeller. Recall [Linear drives](../screenshots/294-drive.webp) for the Z guides and quill.

Recall **Work zone**, choose **Run Compound Motion** and pause. Choose **Cycle stops → 193°** for the upright approach. Advance to **221°** to see the A cradle tilt 16° and the C platter turn 85°. Jog Z up 10 mm and watch the tool-center coordinates change. **Reset** returns the machine to the changer. **Done** closes the preview.

[Tool center over the tilted impeller](../screenshots/294-work.webp)

Choose **Travel** while paused. Compare the long X traverse in the top view with the spindle plunge in the front view. **Check Clearance** tests the saved axis path with the doors and changer parked.

[Top and front projections of Galvani’s five-axis travel](../screenshots/294-travel.png)

Compare **Production**, **Service** and **Large taper** in **Product Configurations**. Change the Production gauge from 38 to 39 mm in the design table. Service inherits the new gauge and hides the enclosure. Large taper keeps its 40 mm gauge. [Derive a family](../../docs/solid-modeling.md#derive-a-family-of-assemblies).

Open **Assembly Drawing** to compare the spindle section C–C with the trunnion section E–E. [Drive the axes](../../docs/assembly-motion.md#drive-a-five-axis-machining-center) or recall **Service** in Saved Views to see the exploded groups. The animation uses native Studio frames with the sliding doors hidden for visibility.

## Precision turning

### 339 Torricelli

[![Torricelli precision lathe with two live position displays](../thumbnails/339.jpg)](../screenshots/339-torricelli.png)

**Advanced** · [Model package](../339%20Torricelli.maccad)

Recall **Operator** and open **Model → Compound Motion…** to try the selectors. In **Drive**, select **Direct** and **Half-nut**. Click **+1 turn**. The carriage travels 1.5 mm and the yellow Z readout changes from 185.00 to 183.50. Switch to **Turning** and scrub to 100% to see a stepped shaft with a 45 mm thread. Choose **Done** to restore the blank.

[Operate the lathe](../../docs/toolroom.md)

[Inspect the T16 toolholder](../screenshots/339-t16.png) · [Six-sheet machining packet](../drawings/339-t16-cartridge.pdf)

Recall **T16**. Change `tool_shim` from 1 to 1.25 mm in Parameters. The shank, insert and three clamp screws rise 0.25 mm while the carrier stays fixed. Restore 1 mm before Turning. [Release and withdraw the cartridge](../../docs/toolroom.md).

### 367 Officina Flywheel

[![Perforated rotor, M6 axle and rounded black plinth](../thumbnails/367.jpg)](../screenshots/367-officina.png)

**Intermediate** · [Model package](../367%20Officina%20Flywheel.maccad) · [Exploded view](../screenshots/367-assembly.webp) · [Build Book](../drawings/367-build-book.pdf) · [Base](../prints/367/Base.3mf) · [Rotor](../prints/367/Rotor.3mf)

Choose **Model → Physics Playground…**, set gravity to zero, enable free spin and restart the test. Flick at 120 rpm and watch the speed decay. Compare steel with aluminum at the same speed. Then [try five wheel designs](../../docs/officina.md#compare-five-wheels) and [check your printer and hardware](../../docs/workshop.md).

### 368 Officina

[![Lathe, mill, drill press and articulated lamp on the miniature workbench](../thumbnails/368.jpg)](../screenshots/368-officina.png)

**Advanced** · [Model package](../368%20Officina.maccad) · [Visit the workshop](../../docs/officina.md) · [Build Book](../drawings/368-build-book.pdf) · [Presentation PDF](../drawings/368-exploded.pdf) · [Drive train](../screenshots/368-drive-train.webp) · [Exploded stations](../screenshots/368-stations.webp)

Recall **Drive train**, open **Model → Physics Playground…** and select **Lathe spindle**. With linked rotors on, flick at 60 rpm. The brass idler reverses the direction of rotation between the steel gears. Close the preview and recall **Tool chest** to pull out the upper tray.

### 384 Fabrica

[![Fabrica toolroom lathe in MacCad](../thumbnails/384.jpg)](../screenshots/384-fabrica.png)

**Advanced** · [Model package](../384%20Fabrica.maccad) · [Python source](../scripts/384-fabrica.py) · [Tour the lathe](../../docs/fabrica.md) · [Script Studio](../../docs/script-studio.md)

Open **Model → Script Studio…** and preview the saved source. Keep **Toolroom**, change **Between centers** from 710 to 900 mm and choose **Split**. The bed extends and the tailstock moves 190 mm while the chuck stays fixed. Apply once, then undo to return to 710 mm.

### 386 Veloce High-Speed CNC Spindle Cartridge

[![Native cutaway of Veloce with its copper stator, paired bearings and ER collet](../thumbnails/386.jpg)](../screenshots/386-veloce.png)

**Advanced** · [Model package](../386%20Veloce%20High-Speed%20CNC%20Spindle%20Cartridge.maccad) · [Python source](../scripts/386-veloce.py) · [Virtual production](../../docs/virtual-production.md) · [Face measurements](../../docs/precision-inspection.md#predict-endplay-from-actual-faces)

Recall **Veloce** for the cutaway. Follow the copper windings past the mounting flange to two rows of balls with opposed 20° contact bands. Recall **Exploded** to see the 7:24 taper and the drawbar’s disc springs.

1. Open **Model → Script Studio…** on a copy. Preview the saved recipe and change **Deflector gap** from 0.025 to 0.050 mm. Apply, then measure clearance between **Nose deflector** and **Labyrinth gland**. The axial gap doubles. Undo before comparing simulated production runs.
2. Recall **Matched spacers** and load the stack of the same name in **Precision Inspection**. The two 24 mm spacers leave a nominal difference of zero. Their combined limits permit ±0.020 mm against an allowance of ±0.010 mm. Compare **Bearing seat** to include both outer races and their sleeve.
3. For a second exterior, switch **Housing** to **Closed cartridge** and **Jacket finish** to **Corsa** in Script Studio. The windows close over the bearing cages and the jacket changes to red. Both saved studies still resolve their faces.

The saved motor turns the shaft at 12 rpm for inspection. The ball and roller positions are illustrative. The model omits rolling contact dynamics and the release actuator’s working cycle. A passing fit study cannot establish a safe spindle speed.
