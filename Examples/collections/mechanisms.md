# Mechanisms and motion

[All examples](../README.md) · [Find by task](../by-task.md)

Animate a screw lift, drive a linkage or trace a conveyor.

| Model | Model | Model |
| --- | --- | --- |
| [18 Meridian Screw Lift](#18-meridian-screw-lift) | [20 Solstice R9](#20-solstice-r9) | [23 Lyra Transfer Arm](#23-lyra-transfer-arm) |
| [24 Gemini Twin Screws](#24-gemini-twin-screws) | [26 Vega Roller Carousel](#26-vega-roller-carousel) | [27 Vega Exploded Assembly](#27-vega-exploded-assembly) |
| [71 Horologium Pin Indexer](#71-horologium-pin-indexer) | [96 Indus Tension Rollers](#96-indus-tension-rollers) | [119 Regulus Timing Rack](#119-regulus-timing-rack) |
| [130 Calypso Hinge](#130-calypso-hinge) | [145 Dubhe Cutaway Motor](#145-dubhe-cutaway-motor) | [149 Capella Spring Press](#149-capella-spring-press) |
| [152 Alhena S-Curve Conveyor](#152-alhena-s-curve-conveyor) | [153 Bellatrix Indexing Loop](#153-bellatrix-indexing-loop) | [154 Electra Contact Rotor](#154-electra-contact-rotor) |
| [159 Hadar Index Drive](#159-hadar-index-drive) | [175 Alula Scissor Lift](#175-alula-scissor-lift) | [176 Wasat Balance Beam](#176-wasat-balance-beam) |
| [224 Mirzam Slotted Crank](#224-mirzam-slotted-crank) | [230 Janus Captive Slide](#230-janus-captive-slide) | [248 Solara Actuators](#248-solara-actuators) |
| [250 Celeste Indexers](#250-celeste-indexers) | [251 Lyra Indexer](#251-lyra-indexer) | [271 Rivola Four Bar](#271-rivola-four-bar) |
| [277 Vinci Rocker](#277-vinci-rocker) | [369 Corsa Impact Bench](#369-corsa-impact-bench) | |
| [371 Livella Leveling Platform](#371-livella-leveling-platform) | [372 Passo Linear Carriage](#372-passo-linear-carriage) | [374 Bilancia Balancing Arm](#374-bilancia-balancing-arm) |
| [375 Quiete Isolation Bench](#375-quiete-isolation-bench) |  |  |
| [377 Lampo Desk Lamp](#377-lampo-desk-lamp) | [378 Corto Desktop Jib](#378-corto-desktop-jib) | [380 Albero Balance Crank](#380-albero-balance-crank) |
| [381 Terna Robot Arm](#381-terna-robot-arm) |  |  |

### 18 Meridian Screw Lift

[![Meridian Screw Lift in MacCad](../thumbnails/18.jpg)](../screenshots/18-meridian-screw-lift.png)

**Advanced**

Turn the two-start screw to move the carriage through its guides, then compare the two saved guard fits. [Try the screw drive and guard configurations](#try-the-meridian-screw-lift) · [Presentation PDF](../drawings/meridian-presentation.pdf)

#### Try the Meridian Screw Lift

Compare both guard configurations and choose **Export Drawings & BOMs**. Open the ZIP to check two three-page assembly drawings and their 14-part bills of materials. [Export a drawing set](../../docs/shop-drawings.md#export-a-drawing-set-for-multiple-configurations).

Open a copy of [18 Meridian Screw Lift](../18%20Meridian%20Screw%20Lift.maccad) and switch to **Front**. Watch the teal guard and the plate beneath it. One turn of the handwheel exposes more of the screw above the guard.

| Saved at −360° · nut at 30 mm | After one turn to 0° · nut at 20 mm |
| --- | --- |
| [Front view of Meridian with the teal guard near the top plate](../screenshots/18-meridian-raised.webp) | [Front view with the guard and carriage 10 mm lower on the guide rods](../screenshots/18-meridian-lowered.webp) |

1. Open **Model → Assembly Motion…** and select the saved screw drive. The model opens at **−360°**. Set **Screw Angle** to **0°** and choose **Preview**. The right-hand screw turns one revolution and lowers the nut, carriage, and adaptive guard by **10 mm**. Choose **Cancel** to keep the saved pose.
2. Press **Command-K** and open **Product Configurations**. Select **Production · 0.6 mm guard gap** and **Service · 1.4 mm guard gap**, then choose **Compare**. Select each result and choose **Preview** to see the guard resize. Production uses a **3 mm** wall and Service uses a **4 mm** wall. Choose **Apply** to keep the previewed configuration or **Cancel** to leave the current one in place.

**Try the same move through [local MCP](../../docs/mcp.md#preview-and-save-an-assembly-position).** With the copy open at its saved position, ask your AI client to do the following.

> Find Meridian’s screw drive, check travel to an absolute angle of 0 radians, and report any interference or unresolved intervals. Preview the move in MacCad and tell me how far the nut moves. Leave the preview open for review.

### 20 Solstice R9

[![Scalloped propeller flange above the brass cam ring, copper gallery and paired steel pushrods](../thumbnails/20.jpg)](../screenshots/20-solstice-r9.webp)

**Advanced** · [Model package](../20%20Solstice%20R9.maccad)

[Assembled](../../docs/screenshots/solstice-r9.png) · [Exploded](../../docs/screenshots/solstice-exploded.png) · [Blueprint section](../../docs/screenshots/solstice-blueprint-section.png)

| 12 · Gear detail | 06 · Backplate |
| --- | --- |
| [Scalloped propeller flange above the brass cam ring, copper gallery and paired steel pushrods](../screenshots/20-solstice-r9.webp) | [Rear view of the blue crankcase, induction drum and copper return pipes between the finned cylinders](../screenshots/20-solstice-r9-rear.webp) |

Solstice is a static study of a nine-cylinder radial engine. Its 116 features build 249 solids, from the hollow crankshaft to the 45-tooth brass cam ring. Look for **Inlet return** and **Outlet return** in the feature history. Each starts as a hollow sweep, then a circular pattern repeats it every 40° around the shaft.

1. **Recreate the cover.** Open **Saved Views → 10 · Brass and cobalt**. MacCad recalls the camera, softbox lighting and midnight backdrop. Try **12 · Gear detail** and **06 · Backplate** for the two views above.
2. **Reveal the pistons.** Recall **07 · Radial spread** first, then choose **View → Show Exploded View**. Zoom in until the retaining nut and the bottom of the spindle sit just inside the frame. The saved layout moves each cylinder 130 mm outward while the pistons stay in place.
3. **Cut through the cylinders.** Choose **Return to Assembled**, switch to **Model**, then recall **11 · Cross section**. Choose **Inspect → Section**, select **XY** at **Z = 0 mm** and keep the negative Z side. Turn on **Inspect → Blueprint** and move the divider to the center to compare the intact engine with the cut.
4. **Thicken all 18 pipes.** Close Section and Blueprint. In **Model → Parameters…**, change `tube_wall` from 1.4 to 1.8 mm. Preview and apply the change. A new **XY** section at **Z = −40 mm** cuts across the straight runs of all 18 pipes. Each bore shrinks from 13.2 to 12.4 mm while the outside diameter stays at 16 mm.

### 23 Lyra Transfer Arm

[![Lyra with its silver forearm folded across the blue shoulder link and its pickup raised](../thumbnails/23.jpg)](../screenshots/23-lyra-transfer-arm.webp)

**Intermediate** · [Model package](../23%20Lyra%20Transfer%20Arm.maccad)

[Assembly Motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [Define joints through MCP](../../docs/mcp.md#define-and-edit-assembly-joints)

| Elbow at −90° · pickup at 4 mm | Elbow at −35° · pickup at 18 mm |
| --- | --- |
| [Lyra with its silver forearm folded across the blue shoulder link and its pickup raised](../screenshots/23-lyra-transfer-arm.webp) | [Lyra reaching out with the steel slide extended below the brass bushing](../screenshots/23-lyra-lowered.webp) |

Two hinges swing the arm and a slider lowers the vacuum pad. Seven fixed joints carry the bearings, caps and pad with their parent bodies.

1. Open a copy and choose **Model → Assembly Motion…**. Select **Elbow sweep** in the **Joint** menu. Change **Angle** from **−90°** to **−35°**.
2. Select **Pickup stroke**. Change **Maximum** from **20 mm** to **18 mm**, then set **Distance** to **18 mm**. Choose **Preview**.
3. The forearm reaches outward and the black pad drops **14 mm**. The shoulder stays at **15°**. Choose **Apply**, then **Undo** to restore both the original pose and the 20 mm travel limit.

### 24 Gemini Twin Screws

[![Copper and brass nuts level on two steel screws beneath blue handwheels](../thumbnails/24.jpg)](../screenshots/24-gemini-twin-screws.webp)

**Advanced** · [Model package](../24%20Gemini%20Twin%20Screws.maccad)

[Drive a lead screw and nut](../../docs/solid-modeling.md#drive-a-lead-screw-and-nut) · [Build a drive through MCP](../../docs/mcp.md#build-and-connect-a-screw-drive)

| Both drives at 0° | Both drives at +540° |
| --- | --- |
| [Copper and brass nuts level on two steel screws beneath blue handwheels](../screenshots/24-gemini-twin-screws.webp) | [Copper nut near the left handwheel and brass nut near the right bearing](../screenshots/24-gemini-opposed.webp) |

For a STEP exercise, check [Preserve assembly tree](../../docs/inspection-and-exchange.md#keep-components-in-one-step-file) and export all 14 bodies. Reopen the STEP in **By Assembly** and expand **Test stand**. The two spindles should have separate branches.

Turn both handwheels in the same direction and watch the nuts travel in opposite directions. Each screw has two starts and a 4 mm pitch, so one turn moves its nut 8 mm. The copper nut rides a left-hand thread and the brass nut rides a right-hand thread.

1. Open a copy and choose **Model → Assembly Motion…**. In the **Joint** menu, select **Left feed**. Set **Screw Angle** to **540°**.
2. Select **Right feed**, enter the same **540°**, then choose **Preview**. Both nuts started at **16 mm**. The copper nut rises to **28 mm** and the brass nut drops to **4 mm**, measured from their shaft origins.
3. Choose **Apply**, then **Undo** to return both nuts to the same height.

### 26 Vega Roller Carousel

[![Vega with the front right socket open](../thumbnails/26.jpg)](../screenshots/26-vega-five-stations.webp)

**Advanced** · [Model package](../26%20Vega%20Roller%20Carousel.maccad)

[Keep a reusable Part Library](../../docs/solid-modeling.md#keep-a-reusable-part-library) · [Reuse a roller through MCP](../../docs/mcp.md#reuse-a-part-library-component)

| Five rollers and one empty socket | Sixth roller inserted at the origin |
| --- | --- |
| [Vega with the front right socket open](../screenshots/26-vega-five-stations.webp) | [Six blue and black rollers around the copper spindle collar](../screenshots/26-vega-complete.webp) |

The empty socket sits at the world origin. Each roller is a seven-solid component, from the steel locating pin underneath to the drilled blue cheek and brass washer on top.

1. Open a copy and click **Guide roller** in the navigator. Choose **File → Save Component to Part Library…** and name the copy **Vega spare**.
2. In **File → Part Library…**, select **Vega spare** and choose **Insert at Origin**. The 8 mm locating pin should sit inside the empty 8.2 mm socket.
3. Choose **Apply**. Look for **Guide roller 6** and 49 solids in total. **Undo** removes all seven new solids together. The spare stays in your library until you remove it.

### 27 Vega Exploded Assembly

[![Completed Vega carousel in Photo Studio with the rollers separated and the spindle lifted](../thumbnails/27.jpg)](../screenshots/27-vega-exploded.webp)

**Advanced** · [Model package](../27%20Vega%20Exploded%20Assembly.maccad)

[Engineering PDF](../drawings/vega-engineering.pdf) · [Presentation PDF](../drawings/vega-presentation.pdf) · [Exploded views](../../docs/inspection-and-exchange.md#exploded-views) · [Edit through MCP](../../docs/mcp.md#edit-an-exploded-layout-and-export-a-pdf)

The completed carousel has 49 solids and nine saved groups. Each roller moves outward and up as one unit while the index table stays fixed.

1. Open a copy and choose **View → Show Exploded View**. Open **Edit Exploded Layout…** from **Views**.
2. Select **Spindle and collar**. Change **Distance** from **110 mm** to **140 mm**. The two top pieces rise another 30 mm while the rollers hold their positions.
3. Choose **Save Layout**, then **Drawing…**. Compare the vector **Engineering** sheet with the shaded **Presentation** sheet. The assembled inset still shows all six rollers seated.

### 71 Horologium Pin Indexer

[![Brass pin between the steel timing pins](../thumbnails/71.jpg)](../screenshots/71-horologium-zero.webp)

**Advanced** · [Model package](../71%20Horologium%20Pin%20Indexer.maccad)

[Assembly motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP travel checks](../../docs/mcp.md#check-assembly-travel)

| Start | Closest approach at 37.37° |
| --- | --- |
| [Brass pin between the steel timing pins](../screenshots/71-horologium-zero.webp) | [Brass pin aligned with a stationary steel pin](../screenshots/71-horologium-aligned.webp) |

In **Assembly Motion**, choose **Index wheel**, set **360°** and use **Adaptive** with **Gap against → Stop pin**. Try **0.24 mm** and **0.26 mm**. The second check finds a brief shortfall between regular samples. Set **37.37°** and measure the **Orbit pin** against **Stop pin** to see the 0.25 mm gap.

### 96 Indus Tension Rollers

[![Three slim orange rollers with tapered flanges](../thumbnails/96.jpg)](../screenshots/96-indus-narrow.webp)

**Intermediate** · [Model package](../96%20Indus%20Tension%20Rollers.maccad)

[Open a tapered wall](../../docs/solid-modeling.md#open-a-tapered-wall) · [MCP](../../docs/mcp.md#open-a-cone-with-shell)

| 2 mm wall | 7 mm wall |
| --- | --- |
| [Three slim orange rollers with tapered flanges](../screenshots/96-indus-narrow.webp) | [The same rollers with thicker hubs and broader flanges](../screenshots/96-indus-wide.webp) |

Set **Parameters → web** to **7 mm**. All three hubs grow from Ø24 to Ø34 mm and the space between the tapered flanges shrinks from 44 to 34 mm. Measure **Roller** against **Pin**. The radial gap stays **0.2 mm**.

#### Keep the outside taper on Indus

[Edit an existing shell through MCP](../../docs/mcp.md#edit-an-existing-shell)

[Three orange tapered shells around their original pins](../screenshots/96-indus-bore.webp)

On a fresh copy, edit **Open the taper**. Replace the conical opening with the cylindrical bore and keep the 2 mm inward offset. All three rollers now have continuous tapered outer walls. Section at **Z = 30 mm** and increase **web** from **2 to 7 mm**. Each wall section grows from **323.43 to 1,015.17 mm²** and the pin clearance stays **0.2 mm**.

### 119 Regulus Timing Rack

[![A red sight rides over a graduated rule between two rows of triangular edge cuts](../thumbnails/119.jpg)](../screenshots/119-regulus-teeth.webp)

**Intermediate** · [Model package](../119%20Regulus%20Timing%20Rack.maccad)

[Blank SVG](../drawings/regulus-rack.svg) · [Flat DXF](../drawings/regulus-rack.dxf) · [Cut edge notches](../../docs/solid-modeling.md#cut-edge-notches) · [MCP](../../docs/mcp.md#cut-notches-along-a-sheet-edge)

| 7 mm deep, 90° | 16 mm deep, about 47° |
| --- | --- |
| [A red sight rides over a graduated rule between two rows of triangular edge cuts](../screenshots/119-regulus-teeth.webp) | [Top view of the deeper staggered V-notches exposing the orange isolator](../screenshots/119-regulus-deep.webp) |

Change `notch_depth` from **7 to 16 mm** and choose **Top**. All 21 V-notches grow deeper while their mouths stay 14 mm wide. In **Timing rack → Blank Layout…**, select a notch to check the included angle. The linked SVG and DXF show the original 90° cuts.

### 130 Calypso Hinge

[![Calypso hinge with a rolled blue leaf and copper end discs](../thumbnails/130.jpg)](../screenshots/130-calypso-open.webp)

**Intermediate** · [Model package](../130%20Calypso%20Hinge.maccad)

[Roll a sheet edge into a curl](../../docs/solid-modeling.md#roll-a-sheet-edge-into-a-curl) · [MCP](../../docs/mcp.md#roll-an-edge-around-a-shaft)

| 240° curl | 300° curl |
| --- | --- |
| [Section through the open knuckle and spindle](../screenshots/130-calypso-section.webp) | [The straight tail turns down toward the leaf](../screenshots/130-calypso-wrapped.webp) |

Cut a **Section** at **Y = 54 mm** and change `wrap_angle` from **240° to 300°**. Select the bend in **Blank Layout…**. The open arc shrinks from **120° to 60°** and the blank grows from **147.832 to 163.540 mm**. Measure **Hinge leaf** to **Hollow spindle** to check that the clearance stays **1.5 mm**.

### 145 Dubhe Cutaway Motor

[![Half-open motor housing exposes the copper coils](../thumbnails/145.jpg)](../screenshots/145-dubhe.webp)

**Advanced** · [Model package](../145%20Dubhe%20Cutaway%20Motor.maccad)

[Two Sides Revolve](../../docs/solid-modeling.md#set-independent-angles-on-a-revolve) · [MCP](../../docs/mcp.md#set-two-independent-revolve-angles)

| 180° opening | 60° opening |
| --- | --- |
| [Half-open motor housing exposes the copper coils](../screenshots/145-dubhe.webp) | [The housing and fins wrap around all but a narrow opening](../screenshots/145-dubhe-closed.webp) |

1. Open a copy. Edit **Guard sleeve** and choose **Show Inputs**. The forward angle is 130° and the reverse angle is 50°. Cancel the edit.
2. In **Model → Parameters…**, change `return_arc` from **50° to 170°**. The sleeve, liner, rim, trim and five fins extend together around the copper coils.
3. Look down from **Top**. One edge stays at 130° and the other moves 120°, leaving a **60° opening**.

### 149 Capella Spring Press

[![Two oppositely wound springs beside a raised press punch](../thumbnails/149.jpg)](../screenshots/149-capella.webp)

**Advanced** · [Model package](../149%20Capella%20Spring%20Press.maccad)

[Helical Coil](../../docs/solid-modeling.md#wind-a-helical-coil) · [MCP](../../docs/mcp.md#create-and-edit-a-helical-coil)

| Pitch 10 mm | Pitch 6.5 mm |
| --- | --- |
| [Two oppositely wound springs beside a raised press punch](../screenshots/149-capella.webp) | [Lower crosshead with shorter springs and a narrow gap above the die](../screenshots/149-capella-low.webp) |

1. Open a copy and choose **Front**. Each spring winds six times around its guide post. The punch starts 23 mm above the die.
2. In **Model → Parameters…**, change `winding_pitch` from **10 mm to 6.5 mm**. Both springs shorten by 21 mm and the crosshead drops with them.
3. Measure between **Punch** and **Die insert**. The gap is now **2 mm**. Edit **Left spring** to see how the 32 mm mean diameter, 5 mm wire and six turns determine the coil dimensions.

### 152 Alhena S-Curve Conveyor

[![Slats following an S bend above a dark base](../thumbnails/152.jpg)](../screenshots/152-alhena.webp)

**Intermediate** · [Model package](../152%20Alhena%20S-Curve%20Conveyor.maccad)

[Path Pattern](../../docs/solid-modeling.md#pattern-a-body-along-a-sketch-curve) · [MCP](../../docs/mcp.md#copy-a-body-along-a-sketch-curve)

| 11 slats | 17 slats |
| --- | --- |
| [Slats following an S bend above a dark base](../screenshots/152-alhena.webp) | [Additional slats with the endpoints held in place](../screenshots/152-alhena-close.webp) |

1. Open a copy and choose **Top**. Edit **Slats on spline** to see the path and the spacing markers. Cancel the edit.
2. In **Model → Parameters…**, change `slat_count` from **11 to 17**. Six slats appear with their silver treads and copper collars. The two end slats stay in place.
3. Inspect the slats through the bend. **Follow Tangent** keeps each slat perpendicular to the direction of travel. The spacing along the guide changes from **24.12 mm to 15.07 mm**.

### 153 Bellatrix Indexing Loop

[![Blue shoes and copper collars following the rail around two drums](../thumbnails/153.jpg)](../screenshots/153-bellatrix.webp)

**Advanced** · [Model package](../153%20Bellatrix%20Indexing%20Loop.maccad)

[Connected Curves](../../docs/solid-modeling.md#follow-connected-curves) · [MCP](../../docs/mcp.md#follow-connected-sketch-curves)

| 20 shoes | 32 shoes |
| --- | --- |
| [Blue shoes and copper collars following the rail around two drums](../screenshots/153-bellatrix.webp) | [Tighter spacing on both the straight runs and the bends](../screenshots/153-bellatrix-close.webp) |

1. Open a copy and edit **Shoes around loop**. The route has two straight runs and four quarter-circle arcs. Check **Spacing on Path**, then cancel the edit.
2. In **Model → Parameters…**, change `shoe_count` from **20 to 32**. Twelve new shoes appear, each with a copper collar and a silver pivot.
3. Choose **Top**. The spacing along the rail falls from **23.57 mm to 14.73 mm**. Follow the lower straight run into the right bend. The shoes rotate as they enter the curve and the spacing continues across the start of the loop.

### 154 Electra Contact Rotor

[![Twenty copper contacts on a circular track with an open sector](../thumbnails/154.jpg)](../screenshots/154-electra.webp)

**Intermediate** · [Model package](../154%20Electra%20Contact%20Rotor.maccad)

[Fixed Pitch](../../docs/solid-modeling.md#set-a-fixed-pitch) · [MCP](../../docs/mcp.md#set-a-fixed-pitch)

| 13 mm pitch | 17 mm pitch |
| --- | --- |
| [Twenty copper contacts on a circular track with an open sector](../screenshots/154-electra.webp) | [The same contacts spread farther around the index boss](../screenshots/154-electra-close.webp) |

1. Open a copy and choose **Top**. Notice the blue index boss in the gap between the first and last copper contacts.
2. In **Model → Parameters…**, change `contact_pitch` from **13 mm to 17 mm**. The first contact stays put. The other 19 spread counterclockwise around the track, carrying their silver rivets with them.
3. Edit **Contact pitch**. On this 60 mm radius, **Seam Gap** falls from **129.99 mm to 53.99 mm**. This is the distance between contact centers along the circle.

### 159 Hadar Index Drive

[![Hadar with the copper pinion above the blue rack](../thumbnails/159.jpg)](../screenshots/159-hadar.webp)

**Advanced** · [Model package](../159%20Hadar%20Index%20Drive.maccad)

[Pressure Angle](../../docs/solid-modeling.md#match-pressure-angles) · [MCP](../../docs/mcp.md#match-the-pressure-angle)

| 14.5° | 25° |
| --- | --- |
| [Hadar with the copper pinion above the blue rack](../screenshots/159-hadar.webp) | [Rack teeth with a broader base and narrower tips](../screenshots/159-hadar-steep.webp) |

1. Open a copy and choose **Top**. Zoom in where the pinion meets the rack. In **Model → Parameters…**, change `mesh_angle` from **14.5° to 25°**.
2. The rack teeth narrow at the tips. The pinion still has a **64 mm** pitch diameter. Check **Base Pitch** on both parts. It decreases from about **6.083 mm** to **5.6945 mm**.
3. Use **Measure → Interference** to compare **Index pinion** with **Index rack**. In this position, the minimum gap drops from about **0.194 mm** to **0.181 mm**.

### 175 Alula Scissor Lift

[![Alula’s slotted blue table on folded bronze and steel arms](../thumbnails/175.jpg)](../screenshots/175-alula.webp)

**Advanced** · [Model package](../175%20Alula%20Scissor%20Lift.maccad)

[Formula functions](../../docs/solid-modeling.md#drive-a-mechanism-with-formulas) · [MCP](../../docs/mcp.md#use-formula-functions)

| 24° · Scissor action | 54° · Raised table |
| --- | --- |
| [Alula’s slotted blue table on folded bronze and steel arms](../screenshots/175-alula.webp) | [The pins slide toward the fixed hinges as the table rises](../screenshots/175-alula-raised.webp) |

1. Open a copy and recall **Scissor action**. In **Model → Parameters…**, find `span` and `rise`. Both use the same **130 mm** arm length and **24°** tilt.
2. Change only `tilt` to **54 deg**. Choose **Preview → Apply**, then recall **Raised table**. The view sets the camera. The formulas set the height.
3. The distance between the lower pins falls from **118.761 mm** to **76.412 mm**. The gap from **Base** to **Table** grows from **74.876 mm** to **127.172 mm**. Check **Lower slide pin** against **Front Lower track** for **0.1 mm** clearance in either position.

### 176 Wasat Balance Beam

[![Matching blue and red weights at equal distances from the brass pivot](../thumbnails/176.jpg)](../screenshots/176-wasat.webp)

**Advanced** · [Model package](../176%20Wasat%20Balance%20Beam.maccad)

[Assembly mass](../../docs/inspection-and-exchange.md#measure-assembly-mass) · [MCP](../../docs/mcp.md#measure-assembly-mass)

| Weights at ±84 mm | Red weight at +40 mm |
| --- | --- |
| [Matching blue and red weights at equal distances from the brass pivot](../screenshots/176-wasat.webp) | [The red weight moves inward on the slotted beam](../screenshots/176-wasat-moved.webp) |

1. Open a copy and recall **Balance**. Choose **Measure → Mass Properties → Visible**. With all **34** bodies visible, enter **2700 kg/m³** for a uniform-density comparison. Check for **0.781675 kg** and **X = 0 mm**.
2. Close Measure. In **Model → Parameters…**, set `slider` to **40 mm** and choose **Preview → Apply**. The red weight moves **44 mm** toward the pivot.
3. Measure the visible assembly again. The center moves to **X = −4.559 mm** and the mass stays constant. For just the two weights, the [MCP exercise](../../docs/mcp.md#measure-assembly-mass) gives **X = −22 mm**.

**Ask MacCad to find the position.** On a fresh copy, [balance the two weights through MCP](../../docs/mcp.md#balance-a-mechanism-with-goal-seek) using densities of 2700 and 4500 kg/m³. The red weight moves to **+50.3984 mm**, bringing the pair’s center within **0.001 mm** of the pivot.

[Wasat after goal seek, with the heavier red weight closer to the brass pivot](../screenshots/176-wasat-goal.webp)

Try [a plan with a balance check](../../docs/mcp.md#require-a-design-check-before-applying-edits). With those densities, a proposed **51 mm** slider position should fail the check. Change it to **50.4 mm** to get a valid preview.

**Explore a tradeoff.** [Compare balance against inertia](../../docs/mcp.md#trade-balance-against-inertia) for those same two weights. Move the slider from **50.4 to 40 mm**. Z inertia about the pair’s center falls by about **14%**, but that center moves **6.5 mm** left of the pivot.

[Three Wasat positions above a plot of measured center error and Z inertia](../screenshots/176-wasat-frontier.webp)

Download [the interactive Wasat study](../studies/176-wasat.html) and open it in a browser. Select point **5** on the plot and drag the **Compare with baseline** divider across the red weight. [Export your own comparison](../../docs/mcp.md#share-an-interactive-study) with a different slider position.

### 224 Mirzam Slotted Crank

[![Mirzam in Photo Studio with a red grip on a brass sliding shoe, a cobalt slotted arm and a turned counterweight](../thumbnails/224.jpg)](../screenshots/224-mirzam.webp)

**Intermediate** · [Model package](../224%20Mirzam%20Slotted%20Crank.maccad)

[Drive a cam follower](../../docs/assembly-motion.md#drive-a-cam-follower). Select **Model → Assembly Motion… → Grip lift**. Enable the cam and return spring, set **5 N/mm** and a **1.2 mm** neutral position, then preview and apply. In **Move Joint → Grip lift → Slide**, press **Cycle**. The sleeve rises to 6 mm, holds against a −24 N spring force and returns.

**Ask MCP to explore the options.** [Run a four-row study](../../docs/mcp.md#run-a-design-study) of `long_grip` and `shallow_case`. Three combinations work. Preview row 2 to see the taller grip with 25 mm of headroom, then cancel to keep the original.

[Independent motion](../../docs/assembly-motion.md#move-the-mirzam-crank) · [Compatibility rules](../../docs/solid-modeling.md#check-product-options)

| Travel case · 16 mm sleeve, U = 14 mm | Extended grip · 22 mm sleeve, U = −14 mm |
| --- | --- |
| [Mirzam in Photo Studio with a red grip on a brass sliding shoe, a cobalt slotted arm and a turned counterweight](../screenshots/224-mirzam.webp) | [The longer grip closer to the pivot with the sleeve raised 4 mm](../screenshots/224-mirzam-extended.webp) |

Recall **Mirzam • Crank throw**. In **Model → Move Joint**, choose **Crank throw → U** and enter **−14 mm**. The shoe and grip travel 28 mm toward the pivot. Choose **Reset**, switch to **Grip lift → Spin** and set **90°**. The sleeve turns around the spindle and keeps the 2 mm lift. In **Product Configurations**, compare **Travel case** with **Extended grip**. To recreate the second photo, apply **Extended grip** and set **U** to **−14 mm**, **Slide** to **6 mm** and **Spin** on **Grip lift** to **90°**.

On a fresh copy, choose **Crank throw → Spin**, turn on **Stop at contact** and enter **−45°**. The brass shoe turns against the arm and stays at **U = 14 mm**. [Check the same move with a required gap of 0.01 mm](../../docs/assembly-motion.md#move-the-mirzam-crank) to see the two bodies listed in the clearance report.

#### Compare two crank positions

In **File → Design History…**, save **Long throw** before changing **Crank throw → U** from **14 mm** to **−14 mm**. Apply the move and reopen Design History. Eight bodies move **28 mm** with no change in total volume. [Restore the original as a copy](../../docs/getting-started.md#compare-and-restore-designs) to keep both editable designs.

[Design History showing the two positions of Mirzam’s red grip and the 28 mm movement of the shoe and its followers](../screenshots/224-mirzam-history.webp)

[Measure the space for the moving grip](../../docs/mcp.md#measure-the-space-a-mechanism-needs). Slide from **−14 to 14 mm**, leaving **3 mm** on each side. Look for an X span of **58 mm** including clearance.

[Mirzam carriage and grip sliding between both ends of the stroke](../screenshots/224-mirzam-envelope.webp)

[Test the grip against an access window](../../docs/mcp.md#reserve-space-for-moving-parts) with the [Mirzam requirements](../requirements/224-mirzam.json). Compare the standard grip with the long grip and deep case. After allowing 3 mm around the moving sleeve and both cuffs, the standard grip has 1 mm left. The long grip needs 5 mm more room at the top.

| Standard grip | Long grip |
| --- | --- |
| [Grip path inside the window with a 1 mm margin](../screenshots/224-mirzam-fit.webp) | [Upper cuff beyond the top of the window, highlighted in red](../screenshots/224-mirzam-limit.webp) |

### 230 Janus Captive Slide

[![Janus with its red cross key over a captive brass slide](../thumbnails/230.jpg)](../screenshots/230-janus.webp)

**Advanced** · [Model package](../230%20Janus%20Captive%20Slide.maccad)

[Watch the automatic installation](../videos/230-janus-install.mp4). Choose **Model → Assembly Lens → Assembly order** and select **Captive slide**. Leave all parts free. Use **Export Installation…** for the three captioned steps. Now fix the foot and bed to see how that changes the [order](../../docs/mechanical-design.md#see-inside-an-assembly).

[Compare branches](../screenshots/230-janus-branches.webp) · [Replay and merge with MCP](../../docs/mcp.md#replay-and-merge-a-branch). Try 14.3 and 14.4 mm against the same withdrawal check. Only the narrower key clears at both limits.

[12-second movie](../videos/230-janus.mp4) · [Removal sheet](../screenshots/230-janus-sequence.webp) · [Width limits](../requirements/230-janus.json) · [Plan a removal sequence](../../docs/mcp.md#plan-a-removal-sequence)

[Branch the design](../../docs/mcp.md#compare-and-restore-design-snapshots) with `key_width` at **14.3 mm**. Cancel the preview, compare against the **14 mm** original, then recover just the width. The saved withdrawal check still passes at the upper tolerance limit.

Choose [Model → Design Checks](../../docs/assembly-motion.md#review-design-checks) or run the [saved check](../../docs/mcp.md#carry-design-checks-with-the-model) to test the width limits in a fresh session. Recall **Cross key** on a copy. The brass slide can leave to the right only after the steel keeper lifts through the bridge. The red key prevents it from lifting. Ask MCP to remove **Captive slide**, allowing **Keeper pin** and **Cross key** to come out first.

Change **Parameters → key_width** from **14 mm** to **15 mm**. The key still fits under the guides. Run the same request again. The silver lips at the exit are only **14.5 mm** apart and now trap the key. [Trace the stop](../../docs/mcp.md#find-where-a-pull-stops) to measure the first obstruction about **2.2835 mm** into the pull. [Try automatic discovery](../../docs/mcp.md#discover-which-parts-must-move) with the base fixed to find another way out.

Try **14.4 mm** on a copy. Only the widest allowed key jams. [Find a repair in Design Checks](../../docs/assembly-motion.md#review-design-checks) or [ask MCP to repair the fit](../../docs/mcp.md#find-the-smallest-permitted-repair) in 0.1 mm steps. The first edit passes at both limits. [Compare 14.4 and 14.3 mm](../studies/230-janus.html) and select **Base** to see where the withdrawal check fails.

[Try a controlled trim](../../docs/mcp.md#restrict-cuts-to-permitted-zones) on the original **14 mm** key. Preview **13.9 mm** with the [two allowed edge zones](../limits/230-janus-trim.json). Check the [two strips of removed material](../screenshots/230-janus-trim.webp), then try **13.8 mm** to see the limit block the edit.

### 248 Solara Actuators

[![Hydraulic and pneumatic cylinders with three different springs](../thumbnails/248.jpg)](../screenshots/248-solara.webp)

**Intermediate** · [Model package](../248%20Solara%20Actuators.maccad)

[Insert a mechanism](../../docs/mechanical-design.md#insert-a-mechanism)

Recall **On the bench**. In **Model → Parameters…**, change `hyd_extension` from **35** to **55 mm**. The blue hydraulic cylinder’s rod advances 20 mm while the red pneumatic cylinder stays put.

### 250 Celeste Indexers

[![An eccentric cam, ratchet, overrunning clutch and rolling bearing](../thumbnails/250.jpg)](../screenshots/250-celeste.webp)

**Advanced** · [Model package](../250%20Celeste%20Indexers.maccad)

[Insert a mechanism](../../docs/mechanical-design.md#insert-a-mechanism)

Choose **Motion → Play Drive** to watch the brass eccentric and roller. Return to Model and change `cam_lift` from **10** to **16 mm**. The roller moves 3 mm outward. The saved roller track illustrates the original 10 mm lift. Regent uses a separate flat-tappet calculation.

### 251 Lyra Indexer

[![Lyra six-slot brass wheel and emerald crank](../thumbnails/251.jpg)](../screenshots/251-lyra.webp)

**Advanced** · [Model package](../251%20Lyra%20Indexer.maccad)

[Compare the alternatives](../screenshots/251-alternatives.webp) · [Build one through MCP](../../docs/mcp.md#design-an-indexer-from-requirements)

Choose **Motion → Edit Motor Drive**. Reduce the speed from **50** to **25 rpm**. Under **Simulate** the index window doubles from 0.4 to 0.8 seconds and fails its saved timing limit. Click the warning to inspect the end of engagement. Close without saving to keep the original.

### 271 Rivola Four Bar

[![A four-bar on two graduated pivots with a black perforated bridge and red links](../thumbnails/271.jpg)](../screenshots/271-rivola.webp)

**Advanced** · [Model package](../271%20Rivola%20Four%20Bar.maccad)

[Constraints editor](../screenshots/271-linkage.png) · [Upright pose](../screenshots/271-sweep.webp) · [How it works](../../docs/assembly-motion.md#close-a-four-bar-linkage) · [Drive it through MCP](../../docs/mcp.md#solve-a-closed-mechanism)

Recall **Rivola** and return to Model. In **Assembly Constraints…**, drag the left end of the black bridge toward the top of the diagram. Both red arms pivot together. The bridge stays horizontal. Choose **Apply** and orbit the mechanism. **Reset pose** in the editor returns it to the original angle.

### 277 Vinci Rocker

[![A synthesized crank-rocker with a red crank, brass coupler and blue rocker](../thumbnails/277.jpg)](../screenshots/277-vinci.png)

**Advanced** · [Model package](../277%20Vinci%20Rocker.maccad)

[Design a linkage from its stroke](../../docs/leonardo.md#design-a-linkage-from-its-stroke)

Recall **Stroke**, then choose **Run Linkage**. The red crank drives a **65°** rocker swing. Pause at **105°** to match this view. Choose **Done → Edit Study…**, change **rpm** from **30** to **15** and choose **Preview**. One turn takes four seconds and the swing stays the same. In an empty part, use **Model → Synthesize Linkage…** to design another stroke.

### 369 Corsa Impact Bench

[![Orange and blue sleds on the Corsa impact bench](../thumbnails/369.jpg)](../screenshots/369-corsa.png)

**Intermediate** · [Model package](../369%20Corsa%20Impact%20Bench.maccad) · [Experience guide](../../docs/carrello.md#try-the-impact-bench)

Choose **Model → Experience… → Run**. After 0.712 seconds, the orange sled stops and the blue sled travels at 90 mm/s. In **Setup**, change the contact’s **bounce** from 1 to 0 in the advanced program. Preview and run again. Both sleds now move together at 45 mm/s.

### 371 Livella Leveling Platform

[![371 Livella Leveling Platform](../thumbnails/371.jpg)](../screenshots/371-livella.png)

**Intermediate** · [Model package](../371%20Livella%20Leveling%20Platform.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Run Experience on the rocking base. Switch control off and back on at the same time. Compare the platform angle against the encoder reading.

### 372 Passo Linear Carriage

[![372 Passo Linear Carriage](../thumbnails/372.jpg)](../screenshots/372-passo.png)

**Intermediate** · [Model package](../372%20Passo%20Linear%20Carriage.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Run the 108 mm move. Set the target to 30 mm instead of 54 mm and watch the carriage stop closer to the middle.

### 374 Bilancia Balancing Arm

[![374 Bilancia Balancing Arm](../thumbnails/374.jpg)](../screenshots/374-bilancia.png)

**Intermediate** · [Model package](../374%20Bilancia%20Balancing%20Arm.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Run the balancing arm. Increase torque from 0.14 to 0.18 N·m in Setup and compare the holding current and peak tracking error.

### 375 Quiete Isolation Bench

[![375 Quiete Isolation Bench](../thumbnails/375.jpg)](../screenshots/375-quiete.png)

**Intermediate** · [Model package](../375%20Quiete%20Isolation%20Bench.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Run the isolation bench. Change the base frequency from 8 to 3.6 Hz and compare platform displacement with the moving base.

### 377 Lampo Desk Lamp

[![377 Lampo Desk Lamp](../thumbnails/377.jpg)](../screenshots/377-lampo.png)

**Intermediate** · [Model package](../377%20Lampo%20Desk%20Lamp.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Choose Machine Loads and Balance. Compare the peak tilt torque with the original at the same time.

### 378 Corto Desktop Jib

[![378 Corto Desktop Jib](../thumbnails/378.jpg)](../screenshots/378-corto.png)

**Intermediate** · [Model package](../378%20Corto%20Desktop%20Jib.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Run Balance. Compare the winning slide and pivot position with the original peak torque.

### 380 Albero Balance Crank

[![380 Albero Balance Crank](../thumbnails/380.jpg)](../screenshots/380-albero.png)

**Intermediate** · [Model package](../380%20Albero%20Balance%20Crank.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Choose Balance. Check whether the selected slug position reduces peak bearing force across all four turns.

### 381 Terna Robot Arm

[![381 Terna Robot Arm](../thumbnails/381.jpg)](../screenshots/381-terna.png)

**Intermediate** · [Model package](../381%20Terna%20Robot%20Arm.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Jump to First issue. In Setup reduce the Elbow payload from 1 to 0.5 kg, calculate and check the rating again.
