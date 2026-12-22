# Measurement and engineering

[All examples](../README.md) · [Find by task](../by-task.md)

Check clearances, compare sections and measure deflection.

| Model | Model | Model |
| --- | --- | --- |
| [28 Nova Inspection Gauge](#28-nova-inspection-gauge) | [44 Vesper Inlay Gauge](#44-vesper-inlay-gauge) | [57 Borealis Gauge Carousel](#57-borealis-gauge-carousel) |
| [61 Ara Clearance Tower](#61-ara-clearance-tower) | [68 Delphinus Float Gauge](#68-delphinus-float-gauge) | [83 Sextans Limit Gauge](#83-sextans-limit-gauge) |
| [84 Sextans Drilled Bezel](#84-sextans-drilled-bezel) | [91 Pyxis Corner Gauge](#91-pyxis-corner-gauge) | [95 Pictor Sample Dial](#95-pictor-sample-dial) |
| [100 Centauri Comparator](#100-centauri-comparator) | [122 Umbra Bore Gauge](#122-umbra-bore-gauge) | [128 Acrux Incline Gauge](#128-acrux-incline-gauge) |
| [156 Suhail Travel Gauge](#156-suhail-travel-gauge) | [170 Ascella Draft Gauge](#170-ascella-draft-gauge) | [178 Zaniah Gauge Set](#178-zaniah-gauge-set) |
| [223 Chara Selector Plate](#223-chara-selector-plate) | [261 Ferrara Angle Fixture](#261-ferrara-angle-fixture) | [287 Brunel Shop Crane](#287-brunel-shop-crane) |
| [293 Murano Contact Array](#293-murano-contact-array) |

### 28 Nova Inspection Gauge

[![Two drilled gauge discs on a brushed metal fixture with polished reference sleeves](../thumbnails/28.jpg)](../screenshots/28-nova-inspection-gauge.webp)

**Intermediate** · [Model package](../28%20Nova%20Inspection%20Gauge.maccad)

[Measure and check interference](../../docs/inspection-and-exchange.md#measure-and-check-interference) · [Measure through MCP](../../docs/mcp.md#measure-trimmed-geometry)

1. Open a copy. In **Measure → Distance → Faces**, pick the blue disc's flat top and Shift-click the copper disc's flat top. Both are at Z = 10 mm, but their nearest rims are **8 mm** apart.
2. Finish measuring. Edit the **Left gauge disc** extrusion from 10 to **8 mm** and apply. Pick the same two faces again. The gap is now **8.246 mm**, with a horizontal run of 8 mm and a rise of 2 mm.
3. Try **Pitch Circle** on three widely spaced hole rims at the top of one disc. The blue pattern measures **48 mm** across, the copper pattern **44 mm**. The holes themselves are 6 mm in diameter.

**Try a CNC correction** on a fresh copy. Choose **Model → Manufacturing Checks → CNC**, set **Tool Diameter** to **9 mm** and click **Check**. Select **Hole smaller than selected tool** for **Left pitch circle**. Choose **Preview Correction**, compare with **Show Current**, then **Show Preview → Apply Correction**. The eight blue-disc holes grow to **9 mm**. The six copper-disc holes stay at **6 mm**. Undo restores the original pattern. [Manufacturing checks](../../docs/solid-modeling.md#run-manufacturing-checks) · [Review a correction through MCP](../../docs/mcp.md#review-manufacturing-corrections)

[After applying the correction, the blue disc has larger holes than the copper disc](../screenshots/28-nova-cnc-correction.webp)

### 44 Vesper Inlay Gauge

[![Blue bed with three locating posts](../thumbnails/44.jpg)](../screenshots/44-vesper-bed.webp)

**Intermediate** · [Model package](../44%20Vesper%20Inlay%20Gauge.maccad)

[Unfinished sketch](../screenshots/44-vesper-unfinished.webp) · [Trim and Extend](../../docs/sketching.md#trim-extend-and-finish-corners) · [Try it through MCP](../../docs/mcp.md#trim-and-extend-sketch-curves)

| Machined bed | Fitted brass insert |
| --- | --- |
| [Blue bed with three locating posts](../screenshots/44-vesper-bed.webp) | [Brass inlay around all three posts](../screenshots/44-vesper-fitted.webp) |

1. On a copy, edit **Inlay layout**. Use **Trim** on the 10 mm overhang at the lower right, near **(53, −23) mm**.
2. Use **Extend** on the left endpoint of the top edge. Confirm **Extend Endpoint** to reach the left wall. Finish the sketch.
3. Extrude the region around all three circles **3 mm** as a **New Body** and set its appearance to **Brass**. The 96 × 46 mm insert sits flush with the bed. Check for **1 mm** of clearance around each post and along all four outside edges.

### 57 Borealis Gauge Carousel

[![Ten thin brass sleeves on a blue and aluminum carousel](../thumbnails/57.jpg)](../screenshots/57-borealis-slim.webp)

**Advanced** · [Model package](../57%20Borealis%20Gauge%20Carousel.maccad)

[Keep a fixed inside fit](../../docs/solid-modeling.md#keep-a-fixed-inside-fit) · [MCP](../../docs/mcp.md#shell-through-several-openings)

| 0.8 mm walls | 3 mm walls |
| --- | --- |
| [Ten thin brass sleeves on a blue and aluminum carousel](../screenshots/57-borealis-slim.webp) | [The same carousel with thicker sleeves around the five gauges](../screenshots/57-borealis-thick.webp) |

Open **Outside wall 1 → Edit Feature** and check **Outward** and the two selected faces. Cancel. On a copy, change `jacket` from **0.8 mm** to **3 mm**. **Sleeve 1** grows from **13.6 to 18 mm** across its outer flats. The opening stays **12 mm** across. In **Measure → Interference**, check **Sleeve 1** against **Gauge 1**. Expect **0.25 mm** clearance. Try the other installed gauges at stations 3, 5, 7 and 9.

### 61 Ara Clearance Tower

[![Blue carriage at the foot of a four-post tower](../thumbnails/61.jpg)](../screenshots/61-ara-start.webp)

**Intermediate** · [Model package](../61%20Ara%20Clearance%20Tower.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Start at 6 mm | Beside the brass feeler at 44 mm |
| --- | --- |
| [Blue carriage at the foot of a four-post tower](../screenshots/61-ara-start.webp) | [Blue carriage passing the brass feeler with a 0.4 mm gap](../screenshots/61-ara-gauge.webp) |

In **Model → Assembly Motion…**, choose **Lift**, enter **106 mm** and set **Minimum gap** to **1 mm**. Run **Check Travel** with **Quick**, then **Adaptive**. Only Adaptive catches the approach near **40.084 mm**. Try **0.3 mm** instead. The full path clears.

Restore **1 mm** and set **Gap against** to **Plinth**. The 106 mm move clears because the carriage moves away from the base. Choose **Brass feeler** to bring the warning back. To measure the closest gap yourself, apply **44 mm** on a copy and check **Carriage** against **Brass feeler** in **Measure → Interference**. Expect **0.4 mm** and zero shared volume.

### 68 Delphinus Float Gauge

[![Blue float gauge and graduated center guide](../thumbnails/68.jpg)](../screenshots/68-delphinus-gauge.webp)

**Advanced** · [Model package](../68%20Delphinus%20Float%20Gauge.maccad)

[Sealed shells](../../docs/solid-modeling.md#make-a-sealed-cavity) · [MCP](../../docs/mcp.md#shell-a-closed-solid)

| Float gauge | 2 mm wall | 5 mm wall |
| --- | --- | --- |
| [Blue float gauge and graduated center guide](../screenshots/68-delphinus-gauge.webp) | [Two cuts through the thin annular chamber](../screenshots/68-delphinus-cut.webp) | [Thicker walls inside the same envelope](../screenshots/68-delphinus-thick.webp) |

Set **Section** to **Y = 0 mm**. The two empty rectangles belong to the same ring-shaped cavity. Change `skin` from **2 mm** to **5 mm**. Each opening in the cut shrinks from **42 × 28 mm** to **36 × 22 mm**. The outside diameter stays at **136 mm** and the center bore stays at **44 mm**.

### 83 Sextans Limit Gauge

[![Steel pin at the front of a blue index wheel](../thumbnails/83.jpg)](../screenshots/83-sextans-zero.webp)

**Intermediate** · [Model package](../83%20Sextans%20Limit%20Gauge.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Starting position | Closest approach at 123.37° |
| --- | --- |
| [Steel pin at the front of a blue index wheel](../screenshots/83-sextans-zero.webp) | [Pin directly in front of the ground face on the fixed stop](../screenshots/83-sextans-aligned.webp) |

In **Assembly Motion**, set **Index wheel** to **360°**. Use **Adaptive** with **Gap against → Ground stop**. A **0.12 mm** requirement clears the full turn. Raise it to **0.13 mm** to see a shortfall between regular samples. At **123.37°** the pin clears the stop by **0.125 mm**.

[Run the full-turn check](../../docs/mcp.md#require-a-clear-motion-path) with [the saved requirements](../requirements/83-sextans.json). Ask for **0.13 mm** and send the tightest reported pose to clearance inspection. The sheet should show **0.125 mm** at **123.37°** without moving the saved wheel.

[Sextans inspection at 123.37 degrees with a magnified pin and stop section](../screenshots/83-sextans-clearance.webp)

[Open the offline motion study](../studies/83-sextans.html) in a browser. Choose **Near minimum** and compare **First violation** with **Smallest gap**. Use the arrow keys to step through the 26 measured positions or [export a new report](../../docs/mcp.md#share-a-motion-study).

**Pick the largest pin that clears.** [Rank four diameters over a full turn](../../docs/mcp.md#rank-designs-through-a-full-turn). With **0.130 mm** required, the best of the four is **5.95 mm**. Change `pin_diameter` from 6 to **5.95 mm** on a copy and compare the gap at the same position. It should grow from **0.125 mm** to **0.150 mm**.

[The winning pin clears the ground stop by 0.15 mm at the same angle and magnification](../screenshots/83-sextans-ranked.webp)

**Allow for machining variation.** Run [the diameter limit check](../requirements/83-sextans-limits.json). It should fail at **6.02 mm** even though **6.00 mm** clears. [Compare two smaller pins](../studies/83-sextans-limits.html) with a tighter **0.130 mm** minimum. [Repeat the study](../../docs/mcp.md#check-motion-at-manufacturing-limits) and check why only the **5.95 mm** pin clears at both limits.

[Replay the failed corner](../../docs/mcp.md#replay-a-failed-clearance-check) on the original model. Compare **0.115 mm** at the upper limit with **0.125 mm** at nominal size, both at **123.37°**.

[Sextans pin at its 6.02 mm upper limit](../screenshots/83-sextans-upper-limit.webp)

### 84 Sextans Drilled Bezel

[![Top view of the 24-hole copper bezel around the blue wheel](../thumbnails/84.jpg)](../screenshots/84-sextans-zero.webp)

**Intermediate** · [Model package](../84%20Sextans%20Drilled%20Bezel.maccad)

[Radial clearance](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Drilled plinth | Pin at the stop |
| --- | --- |
| [Top view of the 24-hole copper bezel around the blue wheel](../screenshots/84-sextans-zero.webp) | [Orbit pin at 112.37 degrees beside the flat stop](../screenshots/84-sextans-aligned.webp) |

Compare with [the smooth gauge](#83-sextans-limit-gauge). Set **Index wheel** to **360°** and run **Adaptive** with **Gap against → Plinth**. A **0.24 mm** minimum clears the turn. A **0.26 mm** minimum falls short because the pin runs **0.25 mm** inside the bore. The stop has a separate **0.125 mm** gap at **112.37°**.

### 91 Pyxis Corner Gauge

[![Steel pin at the front of a copper index wheel](../thumbnails/91.jpg)](../screenshots/91-pyxis-zero.webp)

**Advanced** · [Model package](../91%20Pyxis%20Corner%20Gauge.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Starting position | Closest approach at 98.37° |
| --- | --- |
| [Steel pin at the front of a copper index wheel](../screenshots/91-pyxis-zero.webp) | [Steel pin passing the rounded corner of the clamp](../screenshots/91-pyxis-aligned.webp) |

In **Assembly Motion**, set **Index wheel** to **360°**. Use **Adaptive** with **Gap against → Radius stop**. A **0.12 mm** requirement clears the full turn. Raise it to **0.13 mm** to see a shortfall between regular samples. At **98.37°** the pin clears the 4 mm corner fillet by **0.125 mm**.

Choose **Motion → Play Drive** to watch a full turn. Close playback and run **Model → Design Checks…**. The pin maintains the saved 0.10 mm minimum over the turn. [Try 0.13 mm in the Clearance tab](../../docs/assembly-motion.md#find-a-tight-spot-during-a-turn) or [check it through MCP](../../docs/mcp.md#check-clearance-between-motor-positions) to catch the close pass at 98.4375° and [inspect the gap](../screenshots/91-pyxis-clearance.webp).

For a [continuous collision check](../../docs/assembly-motion.md#check-for-collisions), open **Motion → Edit Motor Drive → Stages**. Select **Continuous** and **Watch → Orbit pin**. Set **Running gap** to **0.10 mm** and click **Check for Collisions**. Raise it to **0.13 mm** and repeat. The pin [falls short at about 1.635 seconds](../screenshots/91-pyxis-sweep.webp), just before the tightest approach. The scope excludes the intentional contact between the rotor and its support.

[Open the Pyxis clearance PDF](../drawings/91-pyxis-clearance.pdf) · [Recreate the 0.13 mm test](../../docs/assembly-motion.md#export-a-drive-clearance-pdf)

### 95 Pictor Sample Dial

[![Twelve colored knobs around a cyan selector](../thumbnails/95.jpg)](../screenshots/95-pictor-cyan.webp)

**Advanced** · [Model package](../95%20Pictor%20Sample%20Dial.maccad)

[Solid appearance](../../docs/solid-modeling.md#solid-appearance) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| Cyan selector | Gold selector |
| --- | --- |
| [Twelve colored knobs around a cyan selector](../screenshots/95-pictor-cyan.webp) | [The same dial with a gold selector](../screenshots/95-pictor-gold.webp) |

Select **Selector**, the wide cyan ring at the center. Choose **Custom Finish…**, enter **#FFA811**, set **Metallic** to **90%** and **Roughness** to **27%**, then **Apply**. Recall **Spectrum** in Saved Views. Only the center ring turns gold. Undo restores cyan.

#### Match the Pictor samples

[Match a finish across bodies](../../docs/solid-modeling.md#match-a-finish-across-bodies)

[All twelve knobs match the cyan selector while the screw heads stay silver](../screenshots/95-pictor-matched.webp)

On a fresh copy, type **Sample** in the navigator and scroll to **Bodies**. Open the palette, check **12** matching bodies and choose **From Document → Selector · Custom #24DDD4**. Recall **Spectrum**. All twelve knobs match the selector, leaving the silver screws alone. Undo once to bring back the full spectrum.

### 100 Centauri Comparator

[![Centauri shuttle at the left end of its two ground rails](../thumbnails/100.jpg)](../screenshots/100-centauri-start.webp)

**Intermediate** · [Model package](../100%20Centauri%20Comparator.maccad)

[Check a transverse slide](../../docs/solid-modeling.md#check-a-transverse-slide) · [MCP](../../docs/mcp.md#check-assembly-travel)

| 8 mm start | 62.37 mm closest approach |
| --- | --- |
| [Centauri shuttle at the left end of its two ground rails](../screenshots/100-centauri-start.webp) | [Steel probe beside the rounded gold gauge shoe](../screenshots/100-centauri-aligned.webp) |

Set **Scan** to **132 mm**, **Gap against** to **Gauge shoe** and **Minimum gap** to **0.21 mm**. Compare **Quick** and **Adaptive** in **Check Travel**. Only Adaptive finds the shortfall. Inspect **62.37 mm** to see the probe pass the gold corner with **0.2 mm** to spare. Lower the minimum to **0.19 mm** and check again to clear the whole slide.

### 122 Umbra Bore Gauge

[![The stationary probe sits just inside the right edge of the orange ring](../thumbnails/122.jpg)](../screenshots/122-umbra-home.webp)

**Intermediate** · [Model package](../122%20Umbra%20Bore%20Gauge.maccad)

[Check a transverse slide](../../docs/solid-modeling.md#check-a-transverse-slide) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Scan at 30 mm | Scan at 62 mm |
| --- | --- |
| [The stationary probe sits just inside the right edge of the orange ring](../screenshots/122-umbra-home.webp) | [The ring slides under the blue arm to the other side of the probe](../screenshots/122-umbra-far.webp) |

In **Assembly Motion**, change **Scan** from **30 to 62 mm**. In **Check Travel**, select **Adaptive**, choose **Hollow probe** for **Gap against** and enter **0.20 mm** for **Minimum gap**. The 56 mm bore clears the probe over all four intervals. Raise the minimum to **0.21 mm** to flag the first position. Apply the move on a copy and try the return stroke.

#### Find the tight spot between samples

[The orange ring passes the small brass probe on the front arm at Scan 42.37 mm](../screenshots/122-umbra-outboard.webp)

Start again at **30 mm**. Choose **Outboard probe** and a **0.13 mm** gap for the same stroke to **62 mm**. **Quick** misses the shortfall. **Adaptive** finds it near **41.718 mm**. Select **42.37 mm** to see where the two outside walls come closest. Reduce the requirement to **0.125 mm** to clear the full stroke.

### 128 Acrux Incline Gauge

[![Copper sleeve on a blue carriage above a brass bush](../thumbnails/128.jpg)](../screenshots/128-acrux-start.webp)

**Intermediate** · [Model package](../128%20Acrux%20Incline%20Gauge.maccad)

[Check a diagonal slide](../../docs/solid-modeling.md#check-a-diagonal-slide) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Climb at 24 mm | Closest approach at 42.37 mm |
| --- | --- |
| [Copper sleeve on a blue carriage above a brass bush](../screenshots/128-acrux-start.webp) | [Front view of the two rims as the sleeve clears the bush](../screenshots/128-acrux-closest.webp) |

Check **Climb** to **74 mm** with **Gap against → Reference bush**. At a **0.13 mm** minimum, Quick misses the tight spot. Adaptive detects a shortfall. Reduce the minimum to **0.125 mm** and the full stroke clears. Set **Climb** to **42.37 mm** and measure **Travelling sleeve** to **Reference bush** to see the closest points.

### 156 Suhail Travel Gauge

[![Thirteen index shoes over a short silver track](../thumbnails/156.jpg)](../screenshots/156-suhail.webp)

**Advanced** · [Model package](../156%20Suhail%20Travel%20Gauge.maccad)

[Dimensioned Arc](../../docs/sketching.md#sketch-a-dimensioned-arc) · [MCP](../../docs/mcp.md#drive-a-guide-arc-with-dimensions)

| 135° travel | 255° travel |
| --- | --- |
| [Thirteen index shoes over a short silver track](../screenshots/156-suhail.webp) | [The same shoes spaced farther apart on a longer track](../screenshots/156-suhail-wide.webp) |

1. Open a copy and choose **Top**. The first copper shoe sits at twelve o’clock. The silver marks on the blue bezel are 10° apart.
2. In **Model → Parameters…**, change `travel` from **135° to 255°**. The track extends counterclockwise and all 13 shoes follow it.
3. The step between shoes increases from **11.25° to 21.25°**. The track radius stays at **70 mm**. Edit **Adjustable sector** to see the two radial guides that control the turn.

### 170 Ascella Draft Gauge

[![Five colored bosses with different tapers on a titanium plate](../thumbnails/170.jpg)](../screenshots/170-ascella.webp)

**Advanced** · [Model package](../170%20Ascella%20Draft%20Gauge.maccad)

[Draft Analysis](../../docs/inspection-and-exchange.md#inspect-draft-angles) · [Tapered extrusion](../../docs/solid-modeling.md#taper-an-extrusion-or-cut) · [MCP](../../docs/mcp.md#inspect-draft-angles)

| Gauge bench | +Z pull at 3° | Middle boss after editing |
| --- | --- | --- |
| [Five colored bosses with different tapers on a titanium plate](../screenshots/170-ascella.webp) | [Two teal walls, one amber wall and two coral walls](../screenshots/170-ascella-pull.webp) | [The middle wall turns teal with a 7° taper](../screenshots/170-ascella-edited.webp) |

1. Open a copy and recall **Saved Views → Three degree check**. From left to right the outside walls have **+8°, +4°, +1.5°, −4° and −8°** draft. Look for two teal walls, one amber and two coral.
2. Raise **Draft Angle** from **3°** to **6°**. The middle three walls turn amber. Change **Pull Direction** to **−Z** and watch the outer two exchange colors. These controls only change the inspection.
3. Return to the model. In **Model → Parameters…**, set `middle_angle` to **7°**. Recall **Three degree check** again. The middle boss now narrows toward the top and its outer wall turns teal. The straight bore remains amber.

### 178 Zaniah Gauge Set

[![Eight stepped steel gauges in linked sleeves on a black tray with a gold inlay](../thumbnails/178.jpg)](../screenshots/178-zaniah.webp)

**Advanced** · [Model package](../178%20Zaniah%20Gauge%20Set.maccad)

[Parts list](../../docs/shop-drawings.md#weigh-a-parts-list) · [MCP](../../docs/mcp.md#inspect-and-export-a-parts-list) · [Original CSV](../drawings/zaniah-parts.csv) · [Mixed CSV](../drawings/zaniah-mixed.csv)

1. Open a copy and recall **Gauge tray**. Choose **File → Parts List…**. The 59 bodies occupy 24 rows. Find **Gauge sleeve** and check its quantity of eight.
2. Click **Edit Densities…** and switch **Scope** to **Visible**. With **Saved** selected, choose **Sleeve 8** under **Edit body**, enter **7800 kg/m³** and click **Save**.
3. Return to the list. The eight sleeves now show **Mixed** and weigh **0.0951205 kg** together. The tray assembly gains **18.17 g**. Export the CSV and compare the two files above.

### 223 Chara Selector Plate

[![Chara in turned brass with two rings of bores, a healed center and two long slots](../thumbnails/223.jpg)](../screenshots/223-chara.webp)

**Beginner** · [Model package](../223%20Chara%20Selector%20Plate.maccad)

[Original STEP](../exchange/Chara.step) · [STL with one missing triangle](../exchange/Chara-open.stl) · [STEP edits](../../docs/inspection-and-exchange.md#rework-a-step-solid) · [MCP](../../docs/mcp.md#inspect-an-stl-and-rework-a-step-plate)

Recall **Reworked plate** on a copy. In the feature tree, select **Move Face** and choose **Edit Feature**. Change **Offset** from **2 to 4 mm**. Preview and apply. The original 10 mm plate grows from 12 to 14 mm and **Heal Hole** keeps the center filled. To inspect the original mesh, open the companion STL with [**Inspect STL Reference…**](../../docs/inspection-and-exchange.md#inspect-an-stl-reference) at **1 mm per unit**. The missing triangle leaves three open edges.

### 261 Ferrara Angle Fixture

[![Cobalt Ferrara fixture with a machined boss, inclined seat, steel socket heads and brass washers](../thumbnails/261.jpg)](../screenshots/261-ferrara.webp)

**Intermediate** · [Model package](../261%20Ferrara%20Angle%20Fixture.maccad)

[Edit imported geometry](../../docs/inspection-and-exchange.md#rework-a-step-solid) · [Edit faces with MCP](../../docs/mcp.md#inspect-an-stl-and-rework-a-step-plate)

On a copy, recall **Ferrara** and return to Model. Select the **second Change Diameter** in the feature tree, choose **Edit Feature** and change the bore from **20 to 24 mm**. Preview and apply. The outer boss stays at 42 mm. Edit **Tilt Face** from **17° to 9°**. The high edge stays at 29 mm while the opposite edge rises from 20.44 to 24.57 mm.

### 287 Brunel Shop Crane

[![Brunel with a yellow runway, chain hoist and four angle braces in MacCad](../thumbnails/287.jpg)](../screenshots/287-brunel.webp)

**Advanced** · [Model package](../287%20Brunel%20Shop%20Crane.maccad)

[Edit frame sections](../../docs/skeleton-frames.md#choose-a-structural-section) · [Frame profiles through MCP](../../docs/mcp.md#create-open-frame-sections) · [Hook detail](../screenshots/287-hook.webp)

Select **Sections** and look down the I-beam at the tee stops. **Knee** shows the channel feet and angle braces. In **Model → Parameters…**, change `rail_end` from **520 mm** to **580 mm**. The beam grows by 60 mm at each end. The supports and stops stay in place.

Choose **Model → Compound Motion…**. Pause and move **Drive** between **−90°** and **90°**. Watch the trolley roll 276 mm across the beam. Change **Steer** to turn the hook. This is a motion and geometry example with no load rating.

Recall **Gusset** and edit **East web plate** in History. Change **Opening Ø** from **42 mm** to **30 mm** to add 6 mm of edge clearance. [See the plate dimensions](../../docs/skeleton-frames.md#add-a-gusset-plate) · [Original flat DXF](../drawings/287-gusset.dxf) · [Edit through MCP](../../docs/mcp.md#make-a-gusset-plate)

[Red gusset plate between the column web and the runway](../screenshots/287-gusset.webp)

| I-beam and stop | Angle brace and channel | Trolley |
| --- | --- | --- |
| [Open beam end and tee](../screenshots/287-sections.webp) | [Angle knee on a channel](../screenshots/287-knee.webp) | [Hoist rollers and guards](../screenshots/287-hoist.webp) |

### 293 Murano Contact Array

[![A square matrix of 10,000 gold contacts](../thumbnails/293.jpg)](../screenshots/293-murano.webp)

**Advanced** · [Model package](../293%20Murano%20Contact%20Array.maccad)

[Individual contacts](../screenshots/293-contacts.webp) · [Build a shared array](../../docs/project-engineering.md#build-a-shared-component-array)

Recall **Individual contacts**. In **Model → Engineering Project… → Assembly detail and display cost**, set **Minimum size** to **0** and **Show repeated components** to **1 in 10**. Choose **Simplify**. The seed and 1,000 copies remain visible. Return to **Full Detail** for all 10,000 pins.
