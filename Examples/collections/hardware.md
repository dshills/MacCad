# Shafts and hardware

[All examples](../README.md) · [Find by task](../by-task.md)

Build a mobile cabinet from stock hardware or test fits, springs, splines and keyed connections.

| Model | Model | Model |
| --- | --- | --- |
| [36 Kepler Fit Kit](#36-kepler-fit-kit) | [37 Vela Hardware Rail](#37-vela-hardware-rail) | [45 Argo Transfer Link](#45-argo-transfer-link) |
| [80 Antlia Offset Race](#80-antlia-offset-race) | [93 Eridanus Bobbin Rack](#93-eridanus-bobbin-rack) | [120 Zosma Return Coupling](#120-zosma-return-coupling) |
| [123 Merope Roller Cradle](#123-merope-roller-cradle) | [127 Adhara Spherical Coupling](#127-adhara-spherical-coupling) | [133 Vela Sleeve Carrier](#133-vela-sleeve-carrier) |
| [135 Oberon Spring Fixture](#135-oberon-spring-fixture) | [136 Callisto Seal Cartridge](#136-callisto-seal-cartridge) | [148 Aldebaran Twin Coupler](#148-aldebaran-twin-coupler) |
| [158 Regor Keyed Hub](#158-regor-keyed-hub) | [160 Sargas Spline Coupling](#160-sargas-spline-coupling) | [164 Diphda Spring Strut](#164-diphda-spring-strut) |
| [167 Hamal Strip Spring](#167-hamal-strip-spring) | [186 Alzirr Indexed Coupling](#186-alzirr-indexed-coupling) | [187 Celaeno Keyed Rotor](#187-celaeno-keyed-rotor) |
| [210 Spica Bearing Showcase](#210-spica-bearing-showcase) | [217 Capella Bearing Carrier](#217-capella-bearing-carrier) | [226 Porrima Inertia Wheel](#226-porrima-inertia-wheel) |
| [234 Kraz Adapter](#234-kraz-adapter) | [235 Atlas Input Coupling](#235-atlas-input-coupling) | [236 Atlas Bearing Cartridge](#236-atlas-bearing-cartridge) |
| [252 Vesta Spring Bench](#252-vesta-spring-bench) | [356 Banco](#356-banco) |

### 36 Kepler Fit Kit

[![Three linked copper heat sinks in a blue enclosure, L bracket and sleeve](../thumbnails/36.jpg)](../screenshots/36-kepler-fit-kit.webp)

**Intermediate** · [Model package](../36%20Kepler%20Fit%20Kit.maccad)

[Build a fitted part](../../docs/solid-modeling.md#build-a-fitted-part) · [Fit through MCP](../../docs/mcp.md#fit-a-part-around-a-source-body)

1. In a copy, switch to **Front** and cut a **Y** section at **0 mm**. Compare the closed floor on the left, the bracket in the middle and the open sleeve on the right.
2. In **Parameters**, change `fin_height` from **13 mm** to **21 mm** and `fit_gap` from **1 mm** to **3 mm**. Keep `wall` at **2 mm**.
3. The three fin banks now reach **Z = 29 mm**. Select each heat sink with its matching blue part and measure clearance. All three gaps should be **3 mm** with no overlap.

| 1 mm clearance | 3 mm clearance · taller fins |
| --- | --- |
| [Section showing the original one millimeter gaps](../screenshots/36-kepler-tight.webp) | [Taller fins and three millimeter gaps at the floors and sidewalls](../screenshots/36-kepler-wide.webp) |

### 37 Vela Hardware Rail

[![Six steel metric and six brass UNC socket heads arranged by size in a blue rail](../thumbnails/37.jpg)](../screenshots/37-vela-hardware-rail.webp)

**Intermediate** · [Model package](../37%20Vela%20Hardware%20Rail.maccad)

[Socket-head blanks](../../docs/solid-modeling.md#insert-a-socket-head-fastener-blank) · [Catalog through MCP](../../docs/mcp.md#match-fasteners-and-holes)

1. Switch to **Front** and set a **Y** section at **−12 mm** to look inside the six steel metric blanks. The brass back row uses UNC sizes. Both rows have smooth shanks and blind hex sockets.
2. On a copy, change `grip` from **16 mm** to **24 mm**. All twelve tips move down **8 mm**. The heads stay at the same height.
3. Measure clearance between the rail and the steel **M6** blank. Its 6 mm shank in a 6.6 mm hole leaves **0.3 mm** radial clearance at either length.

| 16 mm below the head | 24 mm below the head |
| --- | --- |
| [Section through the six steel socket heads and short shanks](../screenshots/37-vela-short.webp) | [All six tips extend a further eight millimeters below the rail](../screenshots/37-vela-long.webp) |

#### Check an oversized blank and move it clear

[Scale Body](../../docs/solid-modeling.md#scale-a-solid) · [Move / Rotate](../../docs/solid-modeling.md#rotate-a-solid-around-a-pivot) · [Placement through MCP](../../docs/mcp.md#move-rotate-or-scale-a-body)

1. Open a fresh Vela copy. Select the steel **M10 × 1.5** blank and choose **Scale Body**. Set the factor to **1.05** and **World Point** to **(50, −12, 0) mm**, the center under the head.
2. Apply and measure the gap to **Clearance gauge**. The shank grows from 10 to 10.5 mm, so radial clearance falls from **0.50** to **0.25 mm**.
3. In **Move / Rotate → By Axes**, use the same pivot. Rotate **+90° about Y** and translate **+26 mm along Z**. In Front view the shank points left above the rail.

[The oversized steel blank turned sideways above the other eleven fasteners](../screenshots/37-vela-pivot.webp)

### 45 Argo Transfer Link

[![Two copper seats on the Argo fixture](../thumbnails/45.jpg)](../screenshots/45-argo-bed.webp)

**Intermediate** · [Model package](../45%20Argo%20Transfer%20Link.maccad)

[Open sketch](../screenshots/45-argo-unfinished.webp) · [Close a profile](../../docs/sketching.md#close-a-gap-in-a-profile) · [Repair through MCP](../../docs/mcp.md#add-a-missing-closing-edge)

| Empty seats | Link blank |
| --- | --- |
| [Two copper seats on the Argo fixture](../screenshots/45-argo-bed.webp) | [A brass link spanning both seats](../screenshots/45-argo-fitted.webp) |

1. On a copy, edit **Transfer link**. In **Select**, look for the dashed line between the lower ends of the arcs. Leave the horizontal centerline as construction geometry.
2. Under **Missing Closing Edge**, choose **Preview** and then **Add Missing Closing Edge**. The new straight edge measures **64 mm**. Finish the sketch.
3. Extrude the closed profile **6 mm** as a **New Body** and apply **Brass**. The link blank spans both seats. Its volume is **11,930.336 mm³**.

#### Bore both ends of the link

[Finished brass link with two aligned bearing bores](../screenshots/45-argo-bores.webp)

Continue with the link blank. Edit **Transfer link** and draw two **5 mm radius** circles at **(−32, 0)** and **(32, 0) mm**. [Constrain](../../docs/sketching.md#select-constrain-and-edit-geometry) each circle concentric with its end arc. Give the circles **Equal Radius** and dimension just the left radius. Finish the sketch to reveal two openings aligned with the copper seats. Change that radius to **6 mm**. Both bores grow to **12 mm** across, leaving a visible copper lip inside each one. [Add the bores through MCP](../../docs/mcp.md#add-geometry-to-a-saved-sketch).

#### Move one opening between bearing seats

[Project Edge](../../docs/sketching.md#project-geometry-from-an-earlier-solid) · [Project a rim through MCP](../../docs/mcp.md#project-a-single-edge)

| Linked to Seat 1 | Relinked to Seat 2 |
| --- | --- |
| [Opening at the left end of the link](../screenshots/45-argo-left-seat.webp) | [Opening at the right end of the link](../screenshots/45-argo-right-seat.webp) |

Start with a fresh [Argo link blank](#45-argo-transfer-link) before adding the two bores. Edit **Transfer link**, choose **Project Edge → Profile** and pick the top inside rim of **Seat 1**. Choose **Add Linked Edge** and finish the sketch. Edit it again and use **Replace Edge…** on that link. Select the matching rim on **Seat 2** and accept. The 10 mm opening travels 64 mm across the blank. The volume stays at **11,459.097 mm³**.

### 80 Antlia Offset Race

[![Orbit pin at the starting position of the copper rotor](../thumbnails/80.jpg)](../screenshots/80-antlia-zero.webp)

**Advanced** · [Model package](../80%20Antlia%20Offset%20Race.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Starting position | Closest approach at 147.37° |
| --- | --- |
| [Orbit pin at the starting position of the copper rotor](../screenshots/80-antlia-zero.webp) | [The steel pin at the tightest point inside the silver race](../screenshots/80-antlia-aligned.webp) |

Set **Index wheel** to **360°**. Choose **Gap against → Offset race** and run **Adaptive** at **0.24 mm**, then **0.26 mm**. The first check clears. The second reports a shortfall without a collision. Inspect the **147.37°** pose for the **0.25 mm** minimum.

### 93 Eridanus Bobbin Rack

[![Six slender copper spools on a blue carrier](../thumbnails/93.jpg)](../screenshots/93-eridanus-narrow.webp)

**Advanced** · [Model package](../93%20Eridanus%20Bobbin%20Rack.maccad)

[Open a cylindrical wall](../../docs/solid-modeling.md#open-a-cylindrical-wall) · [MCP](../../docs/mcp.md#open-a-cylinder-with-shell)

| 2 mm wall | 6 mm wall |
| --- | --- |
| [Six slender copper spools on a blue carrier](../screenshots/93-eridanus-narrow.webp) | [Thicker spool hubs and flanges on the same pins](../screenshots/93-eridanus-wide.webp) |

Change **Parameters → reel_wall** to **6 mm**. All six hubs grow from Ø20 to Ø28 mm between the flanges. Check **Bobbin** against **Pin** in Measure. The bore stays Ø16 mm and the gap stays **0.2 mm**.

### 120 Zosma Return Coupling

[![The orange elbow and two eight-bolt flanges on the Zosma coupling](../thumbnails/120.jpg)](../screenshots/120-zosma-elbow.webp)

**Intermediate** · [Model package](../120%20Zosma%20Return%20Coupling.maccad)

[Open a curved elbow](../../docs/solid-modeling.md#open-a-curved-elbow) · [MCP](../../docs/mcp.md#open-an-elbow-with-shell)

| 2 mm sleeve | 5 mm sleeve from above |
| --- | --- |
| [The orange elbow and two eight-bolt flanges on the Zosma coupling](../screenshots/120-zosma-elbow.webp) | [Top view of the thicker sleeve between two dark blue flange assemblies](../screenshots/120-zosma-jacket.webp) |

Change `jacket` from **2 to 5 mm**. In **Measure → Wall Thickness**, click the orange curve halfway between the collars. The wall reads 5 mm. Open **Section** at **Z = 0 mm** to check that the 16 mm bore still runs through both fittings.

### 123 Merope Roller Cradle

[![Six alternating amber and teal rollers in a folded carrier](../thumbnails/123.jpg)](../screenshots/123-merope-slots.webp)

**Intermediate** · [Model package](../123%20Merope%20Roller%20Cradle.maccad)

[Notch the free ends of a sheet](../../docs/solid-modeling.md#notch-the-free-ends-of-a-sheet) · [MCP](../../docs/mcp.md#cut-notches-along-a-sheet-edge)

| Rollers 4 mm above the rim | Rollers 5 mm below the rim |
| --- | --- |
| [Six alternating amber and teal rollers in a folded carrier](../screenshots/123-merope-slots.webp) | [Right view of six axles seated in the deeper U-slots](../screenshots/123-merope-deep.webp) |

Change `notch_depth` from **15 to 24 mm**. All six axles, collars and rollers drop 9 mm. Switch to **Right** to see the axles in their seats. Export a flat DXF from **Slotted carrier** to see twelve R5 arcs along the two ends and fourteen round holes in the base.

#### Trim the corners on Merope

[Steeper diagonals expose the two end rollers in the right view](../screenshots/123-merope-bevel.webp)

With `notch_depth` at **15 mm**, change `cutback` from **6 to 26 mm**. The [four clips](../../docs/solid-modeling.md#clip-a-sheet-corner) keep their 12 mm setbacks across the strip and extend 20 mm farther down each side. Use **Right** to compare the end rollers. In **Blank Layout…**, check that each clip leaves 1 mm to the nearest slot.

### 127 Adhara Spherical Coupling

[![Turquoise spherical sleeve between blue flanges](../thumbnails/127.jpg)](../screenshots/127-adhara-sleeve.webp)

**Intermediate** · [Model package](../127%20Adhara%20Spherical%20Coupling.maccad)

[Open both ends of a spherical sleeve](../../docs/solid-modeling.md#open-both-ends-of-a-spherical-sleeve) · [MCP](../../docs/mcp.md#shell-a-spherical-sleeve)

| 2 mm wall | 5 mm wall in section |
| --- | --- |
| [Turquoise spherical sleeve between blue flanges](../screenshots/127-adhara-sleeve.webp) | [Cutaway showing both open ends and the thicker sleeve](../screenshots/127-adhara-section.webp) |

Set `skin` from **2 to 5 mm** and cut a **Section** at **Y = 0**. The inner sphere shrinks from **Ø76 to Ø70 mm**. The Ø80 mm outside stays put and the copper seats remain **48 mm** apart. Check the radial wall with **Measure → Wall Thickness** at the equator.

### 133 Vela Sleeve Carrier

[![Two rows of copper and blue sleeves in a rounded carrier](../thumbnails/133.jpg)](../screenshots/133-vela.webp)

**Intermediate** · [Model package](../133%20Vela%20Sleeve%20Carrier.maccad)

[Thicken a face](../../docs/solid-modeling.md#thicken-a-face) · [Round an outer shell](../../docs/solid-modeling.md#round-the-corners-of-an-outward-shell) · [MCP](../../docs/mcp.md#thicken-one-surface-or-round-an-outer-shell)

| 3 mm sleeve · 4 mm tray | 6 mm sleeve · 7 mm tray |
| --- | --- |
| [Two rows of copper and blue sleeves in a rounded carrier](../screenshots/133-vela.webp) | [Narrower bore in the front left sleeve and a wider blue tray rim](../screenshots/133-vela-thick.webp) |

1. Edit **Sleeve 1 skin** and increase **Wall Thickness** from **3 to 6 mm**. The bore narrows from Ø26 to Ø20 mm. The outside diameter stays at 32 mm and the band still fits.
2. Edit **Roll outside corners** and increase **Wall Thickness** from **4 to 7 mm**. The tray grows from 128 to 134 mm wide. Its corner radius grows with the wall while the 120 mm cavity stays fixed.

### 135 Oberon Spring Fixture

[![Six thin copper leaves in a blue spring fixture](../thumbnails/135.jpg)](../screenshots/135-oberon.webp)

**Advanced** · [Model package](../135%20Oberon%20Spring%20Fixture.maccad)

[Center a wall on a surface](../../docs/solid-modeling.md#center-a-wall-on-a-surface) · [MCP](../../docs/mcp.md#thicken-one-surface-or-round-an-outer-shell)

| 2 mm total thickness | 5 mm total thickness |
| --- | --- |
| [Six thin copper leaves in a blue spring fixture](../screenshots/135-oberon.webp) | [Thicker leaves with smaller gaps in the same fixture](../screenshots/135-oberon-thick.webp) |

1. Choose **Inspect → Section** and place the **YZ** plane at **X = 0 mm**. Under **Body areas**, select the lowest leaf, **Centered spring**. Its section is **84 mm²**. Expand **Area centroid** to see **Z = 24 mm**.
2. In **Model → Parameters…**, change `leaf_gauge` from **2 mm to 5 mm** and apply. Inspect the same cut. The section grows to **210 mm²** while its centroid stays at **Z = 24 mm**. Each leaf gains 1.5 mm on either side.
3. Edit **Centered leaf** to see **Thicken Face → Symmetric**. The six leaves repeat at 10 mm intervals. This exercise checks geometry and clearances in the saved pose. It does not simulate spring deflection.

### 136 Callisto Seal Cartridge

[![Gold seal with wide gaps between the rotor and the seat](../thumbnails/136.jpg)](../screenshots/136-callisto.webp)

**Intermediate** · [Model package](../136%20Callisto%20Seal%20Cartridge.maccad)

[Set independent wall distances](../../docs/solid-modeling.md#set-independent-wall-distances) · [MCP](../../docs/mcp.md#thicken-one-surface-or-round-an-outer-shell)

| 6 mm clearance on both sides | 0.75 mm inside and 0.50 mm outside |
| --- | --- |
| [Gold seal with wide gaps between the rotor and the seat](../screenshots/136-callisto.webp) | [Wider gold seal fitted between the rotor and the seat](../screenshots/136-callisto-fit.webp) |

1. Open a copy. Edit **Independent seal faces** to inspect the two expressions under **Thicken Face → Two Sides**.
2. In **Model → Parameters…**, change `bore_stock` from **2 to 7.25 mm** and apply. The gap between **Floating seal** and **Rotor land** drops to **0.75 mm**. The outer gap stays at **6 mm**.
3. Change `rim_stock` from **4 to 9.5 mm**. The gap to **Seal seat** closes to **0.50 mm**. The bore stays the same size. Compare both gaps in Section through the center.

### 148 Aldebaran Twin Coupler

[![Single and double D shafts in blue and copper flanges](../thumbnails/148.jpg)](../screenshots/148-aldebaran.webp)

**Advanced** · [Model package](../148%20Aldebaran%20Twin%20Coupler.maccad)

[Dimensioned D Shaft](../../docs/sketching.md#sketch-a-d-shaft-or-matching-bore) · [MCP](../../docs/mcp.md#sketch-a-d-shaft-or-double-d-bore)

| Flats 11 mm from center | Flats 6 mm from center |
| --- | --- |
| [Single and double D shafts in blue and copper flanges](../screenshots/148-aldebaran.webp) | [Deeper flats with matching sockets on both shafts](../screenshots/148-aldebaran-flat.webp) |

1. Open a copy and choose **Top**. Both drives start with a 28 mm diameter. The left drive has one flat and the right drive has two.
2. In **Model → Parameters…**, change `flat_offset` from **11 mm to 6 mm**. The left shaft now measures 20 mm from the flat to the opposite rim. The right shaft measures 12 mm across the flats.
3. Hide the drives to see the matching bores in the pilots and flanges. Each bore follows the deeper flats and keeps the `fit_gap` clearance of 0.25 mm.

### 158 Regor Keyed Hub

[![A copper key between a silver shaft and its bronze bushing](../thumbnails/158.jpg)](../screenshots/158-regor.webp)

**Intermediate** · [Model package](../158%20Regor%20Keyed%20Hub.maccad)

[Dimensioned Keyway](../../docs/sketching.md#sketch-a-keyed-shaft-or-bore) · [MCP](../../docs/mcp.md#sketch-a-keyed-shaft-and-matching-hub)

| 6 mm key | 14 mm key |
| --- | --- |
| [A copper key between a silver shaft and its bronze bushing](../screenshots/158-regor.webp) | [A wider key seated in matching slots in the shaft and bushing](../screenshots/158-regor-wide.webp) |

1. Open a copy and choose **Top**. Find the copper key between the silver shaft and the bronze bushing.
2. In **Model → Parameters…**, change `key_width` from **6 mm to 14 mm**. The slot in the shaft widens to **14.2 mm** and the slot in the bushing widens to **14.3 mm**.
3. In **Measure → Interference**, compare **Parallel key** with **Slotted shaft**, then with **Keyed bushing**. The minimum gaps remain **0.10 mm** and **0.15 mm**, respectively.

### 160 Sargas Spline Coupling

[![Steel shaft with twelve narrow splines in a copper sleeve](../thumbnails/160.jpg)](../screenshots/160-sargas.webp)

**Intermediate** · [Model package](../160%20Sargas%20Spline%20Coupling.maccad)

[Dimensioned Splined Shaft](../../docs/sketching.md#sketch-a-splined-shaft-or-bore) · [MCP](../../docs/mcp.md#sketch-a-splined-shaft-or-bore)

| 4 mm teeth | 8 mm teeth |
| --- | --- |
| [Steel shaft with twelve narrow splines in a copper sleeve](../screenshots/160-sargas.webp) | [Wider spline teeth and matching recesses around the bore](../screenshots/160-sargas-wide.webp) |

1. Open a copy and choose **Top**. Zoom in on the twelve teeth where the shaft passes through the copper sleeve.
2. In **Model → Parameters…**, change `tooth_width` from **4 mm to 8 mm**. Each recess widens from **4.24 mm to 8.24 mm**. The shaft keeps its **46 mm** outside diameter.
3. Compare **Drive spline** with **Broached sleeve** in **Measure → Interference**. The minimum gap stays at **0.12 mm**.

### 164 Diphda Spring Strut

[![Copper spring with tight lower turns around a steel guide](../thumbnails/164.jpg)](../screenshots/164-diphda.webp)

**Advanced** · [Model package](../164%20Diphda%20Spring%20Strut.maccad)

[Variable pitch](../../docs/solid-modeling.md#vary-the-pitch-of-a-coil) · [MCP](../../docs/mcp.md#vary-coil-pitch)

| Tight at the foot | Tight at the cap |
| --- | --- |
| [Copper spring with tight lower turns around a steel guide](../screenshots/164-diphda.webp) | [The same spring with tight upper turns beneath the cap](../screenshots/164-diphda-reversed.webp) |

1. Open a copy and inspect **Progressive spring**. It starts at **7 mm** pitch and finishes at **21 mm**.
2. In **Model → Parameters…**, change `start_spacing` to **14 mm** for an even winding, then to **21 mm**. The tight turns move to the cap.
3. The average pitch stays **14 mm**. Both end centers stay put, **84 mm** apart over **six turns**.

### 167 Hamal Strip Spring

[![A copper strip winding around a dark sleeve between teal retainers](../thumbnails/167.jpg)](../screenshots/167-hamal.webp)

**Intermediate** · [Model package](../167%20Hamal%20Strip%20Spring.maccad)

[Rectangular strip](../../docs/solid-modeling.md#wind-a-rectangular-strip) · [MCP](../../docs/mcp.md#wind-a-rectangular-strip)

| 2 mm gauge | 3.5 mm gauge |
| --- | --- |
| [A copper strip winding around a dark sleeve between teal retainers](../screenshots/167-hamal.webp) | [Thicker stock closing the gap between adjacent turns](../screenshots/167-hamal-heavy.webp) |

1. On a copy, recall **Saved Views → Copper winding**. Look for the flat end of the copper strip just above the lower saddle.
2. Return to the model and change `gauge` from **2 mm** to **3.5 mm** in **Model → Parameters…**. Recall the saved view again. The gaps narrow while the width stays **8 mm** and the pitch stays **6 mm**.
3. Use **Measure → Interference** on **Flat winding** and **Retainer**. Clearance falls from about **1.001 mm** to **0.252 mm**. The sleeve still has **1.3 mm** of radial clearance.

### 186 Alzirr Indexed Coupling

[![Steel splined shaft seated in a brass hub beside an open eight-tooth gauge](../thumbnails/186.jpg)](../screenshots/186-alzirr.webp)

**Advanced** · [Model package](../186%20Alzirr%20Indexed%20Coupling.maccad)

[Tooth Angle](../../docs/sketching.md#turn-a-splined-shaft) · [MCP](../../docs/mcp.md#turn-a-splined-shaft)

| First tooth at 12° | First tooth at 32° |
| --- | --- |
| [Steel splined shaft seated in a brass hub beside an open eight-tooth gauge](../screenshots/186-alzirr.webp) | [The red tooth marker and both brass sockets rotated by twenty degrees against fixed scales](../screenshots/186-alzirr-32.webp) |

1. Open a copy and recall **Tooth angle**. Find the red dot on **Shaft** and the matching red marks on **Hub** and **Gauge**.
2. Choose **Model → Parameters…**. Set `clocking` from **12 deg** to **32 deg**, then **Preview → Apply**. Both marks advance four small divisions. The empty gauge shows the matching recesses turning with the shaft.
3. Measure clearance between **Shaft** and **Hub**. Expect **0.15 mm** with zero overlap before and after the edit.

### 187 Celaeno Keyed Rotor

[![Celaeno rotor with eight brass bobbins](../thumbnails/187.jpg)](../screenshots/187-celaeno.webp)

**Intermediate** · [Model package](../187%20Celaeno%20Keyed%20Rotor.maccad)

[Angled keyways](../../docs/sketching.md#turn-a-keyway) · [MCP](../../docs/mcp.md#turn-a-keyway)

| Vented rotor | Hub detail at 25° | Hub detail at 115° |
| --- | --- | --- |
| [Celaeno rotor with eight brass bobbins](../screenshots/187-celaeno.webp) | [Red key on the near side](../screenshots/187-celaeno-25.webp) | [Red key on the far side](../screenshots/187-celaeno-115.webp) |

Open a copy and recall **Rotor**. In **Model → Parameters…**, change `key_angle` from **25 deg** to **115 deg**, then **Preview** and **Apply**. The red key and both slots turn 90° while the vents stay put. Zoom in on the hub to compare with the detail views. Measure clearance from **Key** to **Shaft** and **Key** to **Hub**. Both gaps stay at **0.10 mm**.

## Studio studies

### 210 Spica Bearing Showcase

[![Spica bearing and housing separated in Photo Studio](../thumbnails/210.jpg)](../screenshots/210-spica-bearing-showcase.webp)

**Intermediate** · [Model package](../210%20Spica%20Bearing%20Showcase.maccad)

[Turntable](../videos/spica-turntable.mp4) · [Explode and assemble](../videos/spica-exploded.mp4) · [Photograph an exploded assembly](../../docs/inspection-and-exchange.md#photograph-an-exploded-assembly)

Recall **Unpacked** and reduce the exploded spread from **86%** to **0%**. The assembly closes under the same lighting. Recall **Focus** and change the aperture from **f/2.2** to **f/16**. The foreground sharpens.

**Find the right dimension.** On a fresh copy, [probe the bearing through MCP](../../docs/mcp.md#find-the-dimension-that-controls-a-gap). Ask for a roller clearance of **0.075 mm**. MacCad should identify `running_gap`. Inspect the preview and confirm that the shaft’s clearance stays at **0.040 mm**.

[Native section showing the proposed clearance between the roller and inner race](../screenshots/210-spica-clearance.webp)

[Run both fit checks](../../docs/mcp.md#reuse-design-requirements) with [Spica’s requirements](../requirements/210-spica.json). [Request a failure image](../../docs/mcp.md#show-the-first-failed-fit) to see why the original roller’s **0.060 mm** clearance falls below the new limit. The solved version should pass both checks, even at **±0.004 mm** on the roller clearance.

**Try two finishes and an illustration.** In a copy, set **Stepped shaft** to Ground Steel, **Outer race** to Frosted Glass and **Rear cage** to Amber Grease. Recall **Unpacked**, fill the HD frame and switch from Interactive to Illustration. Look for machining marks in the first view and hatched shadows in the second. [Present a bearing](../../docs/inspection-and-exchange.md#illustrate-and-present-a-bearing).

| Interactive | Illustration |
| --- | --- |
| [Steel shaft, frosted race and amber lubricant](../screenshots/210-spica-interactive.webp) | [Bearing in ink and colored hatching](../screenshots/210-spica-illustration.webp) |

### 217 Capella Bearing Carrier

[![Capella with warm Atelier reflections and foil lettering](../thumbnails/217.jpg)](../screenshots/217-capella-cinema.webp)

**Intermediate** · [Model package](../217%20Capella%20Bearing%20Carrier.maccad)

Under **Drawing → Assembly Drawing…**, choose [Exact](../../docs/shop-drawings.md#resolve-hidden-edges-across-components), show hidden edges and switch to first-angle projection. The top view moves below the front. Add a **Face spacing** dimension between the top planes of Carrier and Index ring, save the layout and lift the ring 2 mm. The new D1 sheet follows the movement. [Compare the revised sheet](../drawings/217-capella-revised.pdf).

On a fresh copy, [align section A–A through the bolt circle](../../docs/shop-drawings.md#align-a-radial-section-through-a-bolt-circle). A 30° turn replaces the east screw with an empty hole in the cut. Compare the [aligned](../drawings/217-capella-aligned.pdf) and [broken sections](../drawings/217-capella-broken.pdf).

[Light Capella in Cinema](../../docs/inspection-and-exchange.md#shoot-capella-in-cinema). Recall **Capella • North light**, choose **Preset → Cinema** and change **Face Decal → Ink finish** to **Foil**. Lower **Opacity** to 40% to see cobalt behind the lettering, then rotate the Atelier dome from 25° to −35°.

[Shaft fits and fastener seats](../../docs/assembly-motion.md#smart-joints) · [Eight-sheet assembly PDF](../drawings/217-capella-assembly.pdf)

| [Seated](../screenshots/217-capella.webp) | [Raised 2 mm](../screenshots/217-capella-raised.webp) |
| --- | --- |
| [Capella carrier with a steel spindle, brass sleeve and two socket screws](../screenshots/217-capella.webp) | [The gold index ring lifted clear of the blue carrier](../screenshots/217-capella-raised.webp) |

[Assembly drawing of Capella with all nine components cut and the east screw highlighted for Detail B](../screenshots/217-capella-assembly.webp) · [View details](../drawings/217-capella-assembly.pdf)

Open **Drawing → Assembly Drawing…**. On sheet 2 the east screw center is **72 mm** from the left edge. Compare the 7.5:1 detail on sheet 3. Select **Section C–C** to see the seven components cut between the two screws. Jump to **Detail · 5** for the sleeve. After applying the 2 mm lift described below, both cuts update and the register on sheet 7 shows the index ring’s center Z moving from **10.3 to 12.3 mm**. [Save a new revision and export the set](../../docs/shop-drawings.md#draw-an-assembly).

[Auxiliary drawing of the east screw socket flat](../screenshots/217-capella-auxiliary.webp) · [View details](../drawings/217-capella-assembly.pdf)

Choose [**Auxiliary · 6**](../../docs/shop-drawings.md#show-an-inclined-face-at-true-shape) to measure the angled socket wall face-on. It spans **2.887 × 3 mm**. On a copy, hide **East screw** and reopen the drawing. Detail B and the auxiliary view need repair. Show the screw again to restore the eight-sheet export.

Recall **Bearing seat**. In **Model → Assembly Motion…**, choose **Index lift** and preview **Separation** at **2 mm**. Only the thin gold ring rises. Compare **Running fit**, which leaves the spindle free to slide and spin, with **Socket A** and **Socket B**, which keep each screw seated in its own hole. On a copy, [remove Socket B and let MacCad find the open seat](../../docs/assembly-motion.md#rebuild-a-missing-relationship).

[Capella in north light with a gold and white decal on the cobalt carrier, a matte nylon collar and turned steel spindle](../screenshots/217-capella-north-light.webp)

Recall **Capella • North light**. Open **Face Decal**, change **Vertical** from **−22 to 22 mm** and set **Rotation** to **180°**. The lettering moves to the far side and faces the opposite edge. Recall the view to restore it. [Try your own logo](../../docs/inspection-and-exchange.md#put-a-decal-on-capella) or inspect the [Quick Look USDZ](../exchange/Capella.usdz) and [web GLB](../exchange/Capella.glb).

### 226 Porrima Inertia Wheel

[![Porrima’s green openwork spider, polished hub and brass inertia rim](../thumbnails/226.jpg)](../screenshots/226-porrima.webp)

**Advanced** · [Model package](../226%20Porrima%20Inertia%20Wheel.maccad)

[Solve two design goals through MCP](../../docs/mcp.md#solve-for-mass-and-inertia-together)

Recall **Balance**, **Register** or **Rim**. The assembly has 174 bodies, each with a saved density. The model starts at **1,656.02 g** with **0.00928929 kg·m²** of inertia about its X axis.

[Simulate a motor start](../../docs/mechanical-design.md#simulate-a-motor-start). Choose **Motor spin-up → X**. The sample drive reaches about 543 rpm in 0.5 s. Change **Output load** from 0.6 to 4 N·m to see the wheel stall.

On a copy, use **Model → Parameters…** to change `rim_od` from 184 to **194.8116 mm** and `rim_width` from 16 to **13.10873 mm**. The rim grows wider in diameter and thinner along the axis. The hub, vents and ten spokes stay in place.

[Porrima before and after the paired solve with measured mass and inertia](../screenshots/226-porrima-solved.webp)

Try the [MCP exercise](../../docs/mcp.md#solve-for-mass-and-inertia-together) on a fresh copy. Give MacCad the two target measurements and let it find the dimensions. Verify **1,800 g** and **0.011 kg·m²** with the saved body densities. This is a geometric mass study. It does not establish a safe operating speed.

Before applying, [inspect the changed material](../../docs/mcp.md#see-what-material-changed). The outer band in blue reaches beyond the original rim. The red rings show where both faces get thinner.

[MacCad isolates the two face cuts and the new outer band](../screenshots/226-porrima-difference.webp)

### 234 Kraz Adapter

[![Kraz’s turned brass adapter with alternating recessed and plain holes in Photo Studio](../thumbnails/234.jpg)](../screenshots/234-kraz.webp)

**Advanced** · [Model package](../234%20Kraz%20Adapter.maccad) · Linked sources [Chertan Fixture Plate](fixtures.md#233-chertan-fixture-plate)

[Design an adapter between two bolt circles](../../docs/mcp.md#design-an-adapter-between-two-bolt-circles)

**MacCad 0.12.0** · This copy contains [three linked dimensions](../../docs/assembly-motion.md#link-dimensions-between-designs). For the signed 0.11.0 app use the [original Kraz](https://github.com/dshills/MacCad/tree/v0.11.0/Examples/234%20Kraz%20Adapter.maccad). On a copy of Chertan, try a pitch diameter of 78.2 mm. Refresh the links in Kraz. Only the front pattern moves, and all 24 pins still fit.

Kraz joins Chertan’s original mounting pattern to revision C. Compare the **Front** and **Back** Studio views, then open **Patterns** to see how the two sets of twelve holes interleave.

On a copy, open **Model → Parameters…** and increase `center_bore` from 52 to 58 mm. Open **Model → Design Checks…**. All 24 pins still fit. On a fresh copy, change `back_phase` from 0° to 1°. The back fixture fails while the front still fits. The holes clear one another, but the back pins no longer line up.

### 235 Atlas Input Coupling

[![Cobalt motor, stepped coupling and bolted retainer on the Atlas input axis](../thumbnails/235.jpg)](../screenshots/235-atlas-input.webp)

**Advanced** · [Model package](../235%20Atlas%20Input%20Coupling.maccad)

[Fit a coupling to two shafts](../../docs/mcp.md#fit-a-coupling-to-two-shafts) · [Review design checks](../../docs/assembly-motion.md#review-design-checks)

Open a copy and recall **Worm end**. In **Model → Parameters…**, increase `servo_diameter` from 14 to 15 mm. The motor bore grows to 15.06 mm while the other bore stays at 18.06 mm. Run **Model → Design Checks…**. Both radial gaps stay at 0.03 mm. Changing `coupling_clearance` to 0.04 mm fails both checks.

The 46 solids illustrate the input stack and the stepped sleeve blank before retention features. The model checks geometry and clearances. It has no torque rating.

### 236 Atlas Bearing Cartridge

[![Opposed bearings around a hollow spindle in two cobalt carriers](../thumbnails/236.jpg)](../screenshots/236-atlas-cartridge.webp)

**Advanced** · [Model package](../236%20Atlas%20Bearing%20Cartridge.maccad)

[Build a bearing cartridge](../../docs/mechanical-design.md#build-a-bearing-cartridge)

Try the [journal fit exercise](../../docs/assembly-motion.md#review-design-advisories). Change the first sketch’s outside radius from 20 to 17.5 mm on a copy. Open **Review design** in the sidebar. Preview Ø40, Ø39.98 and Ø39.96 mm one at a time, canceling each before trying the next. Both bearing warnings clear in each preview under the default 0.05 mm screen. Undo to restore the original.

Recall **Thrust face**. On a copy, change `front_wall` in **Model → Parameters…** from 7 to 6 mm and run the assembly interference check. All 146 bodies clear one another. Try 8 mm instead to find six overlaps, including the front flange. The rolling elements illustrate the bearing layout.

### 252 Vesta Spring Bench

[![Vesta’s two indicator dials, vertical spring pack and load carriage](../thumbnails/252.jpg)](../screenshots/252-vesta.webp)

**Advanced** · [Model package](../252%20Vesta%20Spring%20Bench.maccad)

[Inspect the spring load](../screenshots/252-vesta-load.webp) · [Set up a spring follower](../../docs/assembly-motion.md#tune-a-spring-follower)

Recall **Twin indicators** and play the drive. At 0.6 seconds the 3 N spring force cannot overcome 4 N of dry friction. In **Motion → Edit Motor Drive → Stages**, select **Load carriage** and change **Spring · N/mm** from **2** to **3**. In **Simulate**, scrub to 3 seconds. The force rises from 20 to 30 N and the carriage stays at the 30 mm stop. Separate moving discs illustrate compression.

### 356 Banco

[![Banco mobile workshop cabinet with a maple top and folding extension](../thumbnails/356.jpg)](../screenshots/356-banco.png)

[Open the editable cabinet](../356%20Banco.maccad) · [Engineering Library](../../docs/engineering-library.md) · [Assembly drawing](../drawings/356-banco.pdf) · [Exploded PDF](../drawings/356-banco-presentation.pdf)

Apply Garage in Product Configurations. In Parts List → Purchasing, check that the six long T40 rails shorten from 1,120 to 870 mm and the drawer slide count rises from ten to twelve. The cabinet narrows from 1,200 to 950 mm and gains a sixth drawer. Play the motion to see the runners telescope, the door swing out and the side leaf fold.

[Motion](../screenshots/356-banco-motion.png) · [Caster assembly](../screenshots/356-banco-hardware.png) · [Tool wall](../screenshots/356-banco-wall.png) · [Service view](../screenshots/356-banco-service.png)

Workshop lists · [Buy](../drawings/356-banco-buy.csv) · [Cut](../drawings/356-banco-cut.csv) · [Make](../drawings/356-banco-make.csv)
