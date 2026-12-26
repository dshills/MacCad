# Workholding and indexing

[All examples](../README.md) · [Find by task](../by-task.md)

Locate a bore, pattern a fixture and align a slide.

| Model | Model | Model |
| --- | --- | --- |
| [29 Pulsar Socket Bank](#29-pulsar-socket-bank) | [31 Lumen Depth Fixture](#31-lumen-depth-fixture) | [32 Strata Drill Stack](#32-strata-drill-stack) |
| [38 Aquila Bridge Clamp](#38-aquila-bridge-clamp) | [41 Rigel Index Fixture](#41-rigel-index-fixture) | [43 Gemini Port Bridge](#43-gemini-port-bridge) |
| [46 Corvus Radial Fixture](#46-corvus-radial-fixture) | [55 Deneb Twin Pipe Saddle](#55-deneb-twin-pipe-saddle) | [73 Electra Relay Bracket](#73-electra-relay-bracket) |
| [77 Norma Gauge Plate](#77-norma-gauge-plate) | [107 Libra Socket Carousel](#107-libra-socket-carousel) | [117 Aurora Cable Comb](#117-aurora-cable-comb) |
| [126 Maia Cassette Rack](#126-maia-cassette-rack) | [147 Algol Timing Plate](#147-algol-timing-plate) | [166 Tarazed Spacing Track](#166-tarazed-spacing-track) |
| [173 Gacrux Mounting Rail](#173-gacrux-mounting-rail) | [179 Lesath Index Socket](#179-lesath-index-socket) | [188 Talitha Tab Fixture](#188-talitha-tab-fixture) |
| [190 Marfik Clamp](#190-marfik-clamp) | [191 Alphecca Sliding Clamp](#191-alphecca-sliding-clamp) | [194 Saiph Mortise Plate](#194-saiph-mortise-plate) |
| [197 Furud Index Plate](#197-furud-index-plate) | [233 Chertan Fixture Plate](#233-chertan-fixture-plate) | [237 Dione Linear Stage](#237-dione-linear-stage) |
| [265 Como Index Plate](#265-como-index-plate) | [364 Tempesta Brake Lever](#364-tempesta-brake-lever) |

### 29 Pulsar Socket Bank

[![Six blue sockets with copper contacts and brass bezels](../thumbnails/29.jpg)](../screenshots/29-pulsar-socket-bank.webp)

**Intermediate** · [Model package](../29%20Pulsar%20Socket%20Bank.maccad)

[Parts list CSV](../drawings/pulsar-parts-list.csv) · [Parts list guide](../../docs/shop-drawings.md#parts-list) · [Export through MCP](../../docs/mcp.md#inspect-and-export-a-parts-list)

| Six complete sockets | Socket barrel 6 hidden |
| --- | --- |
| [Six blue sockets with copper contacts and brass bezels](../screenshots/29-pulsar-socket-bank.webp) | [The exposed sleeve, ring and bezel of the sixth socket](../screenshots/29-pulsar-hidden-barrel.webp) |

1. Open a copy and choose **File → Parts List…**. The 26 solids share six rows. Each socket uses a brass bezel, a blue barrel, a copper sleeve and a steel ring.
2. Hide **Socket barrel 6** in the body navigator. Its copper sleeve is now exposed. Check the **Socket barrel** row again. The quantity stays at **6** and the hidden count becomes **1**.
3. Choose **Export CSV…** and compare the hidden count with the sample CSV. Undo the visibility change to restore all six barrels.

#### Turn one sleeve into a locating pin

[Independent copies](../../docs/solid-modeling.md#make-a-placed-instance-independent) · [Linked instances through MCP](../../docs/mcp.md#place-and-separate-linked-instances)

1. Open a fresh copy and select **Contact sleeve 6 → Make Independent…**. Review and accept the copied feature history.
2. In **Contact sleeve 6 · Contact sleeve**, change the extrusion depth from **19 mm** to **31 mm**. Keep **Contact sleeve 6 · Contact bore** in place. Its sketch still sits at 19 mm and drills down, leaving a solid 12 mm tip.
3. Rename the body **Locating pin**. The parts list now has five contact sleeves and one locating pin. The other 25 bodies keep their original shapes and placements.

[The sixth socket has a raised copper locating pin while five sleeves stay open](../screenshots/29-pulsar-locating-pin.webp)

#### Machine all six sleeves at once

[Edit source before instances](../../docs/solid-modeling.md#place-a-linked-instance) · [Insert through MCP](../../docs/mcp.md#insert-before-an-existing-feature)

1. On a fresh copy, select the original **Contact sleeve** and choose **Edit Source Before Instances…**. The first link is **Contact sleeve 2**.
2. Create a circle on **XY** at offset **15 mm**, centered on **(−44, −21) mm** with radius **6 mm**. Finish the sketch. Choose **Insert Before…** on **Contact sleeve 2** and use the new circle to cut **5 mm** along +Z into **Contact sleeve** with **Continue Body History** enabled.
3. Check the six **12 mm** counterbores. Each seat is **4 mm** deep because the sleeve ends at Z = 19 mm. Use **Front** and a **Y** section at **−21 mm** to see three at once.

| Original 9 mm bores | After the shared cut |
| --- | --- |
| [Section through three straight copper sleeves](../screenshots/29-pulsar-plain-bores.webp) | [The top 4 mm of all three visible sleeves has a wider seat](../screenshots/29-pulsar-shared-bores.webp) |

### 31 Lumen Depth Fixture

[![Blue block with eight counterbores between copper and brass depth stops](../thumbnails/31.jpg)](../screenshots/31-lumen-depth-fixture.webp)

**Intermediate** · [Model package](../31%20Lumen%20Depth%20Fixture.maccad)

[Hole depth and end offsets](../../docs/solid-modeling.md#drill-a-hole-or-bolt-circle) · [Repair through MCP](../../docs/mcp.md#repair-a-native-reference)

1. On a copy, choose **Front** and set a **Y** section at **−12 mm**. The four front bores stop 2 mm above the copper **Low stop**. Their floors sit at **Z = 6 mm**.
2. Select **Eight stepped bores → Replace End Face**. Pick the top of the brass **High stop** on the right, clear of the screw heads. Preview and apply.
3. The floors of all eight bores rise to **Z = 16 mm**. The 2 mm `allowance`, entry face and counterbore shoulders stay the same. Undo restores the deeper bores.

| Low stop · 22 mm deep | High stop · 12 mm deep |
| --- | --- |
| [A front section showing the deep bores above the low stop](../screenshots/31-lumen-low-stop.webp) | [The four sectioned bores now stop above the high stop](../screenshots/31-lumen-high-stop.webp) |

### 32 Strata Drill Stack

[![Strata with a blue guide plate, silver and copper stock and four capped guide pillars](../thumbnails/32.jpg)](../screenshots/32-strata-drill-stack.webp)

**Intermediate** · [Model package](../32%20Strata%20Drill%20Stack.maccad)

[Drill from a sketch plane](../../docs/solid-modeling.md#drill-from-a-sketch-plane) · [Capture through MCP](../../docs/mcp.md#capture-intersecting-stock)

1. On a copy, switch to **Front** and set a **Y** section at **−14 mm**. Only the blue plate has holes.
2. Open **Eight guide holes → Edit Feature** and choose **Capture Intersecting Targets**. Check that **Stock Bodies** lists all three plates.
3. Preview and apply. Each of the eight 12 mm holes now crosses all three plates. The carrier stays solid because it entered the history after drilling.

| Upper plate only | All three plates |
| --- | --- |
| [A section through the first four guide holes](../screenshots/32-strata-upper.webp) | [Four continuous passages through the plates above an intact base](../screenshots/32-strata-through.webp) |

### 38 Aquila Bridge Clamp

[![Blue fixed jaw and silver sliding jaw on four guides](../thumbnails/38.jpg)](../screenshots/38-aquila-bridge-clamp.webp)

**Intermediate** · [Model package](../38%20Aquila%20Bridge%20Clamp.maccad)

[Mirror a solid](../../docs/solid-modeling.md#mirror-a-solid) · [Mirror through MCP](../../docs/mcp.md#mirror-a-body)

| 8 mm opening | 26 mm opening |
| --- | --- |
| [Blue fixed jaw and silver sliding jaw on four guides](../screenshots/38-aquila-bridge-clamp.webp) | [The sliding jaw and four collars move together](../screenshots/38-aquila-open.webp) |

1. Find **Complete the fixed jaw** in History. It joins a machined wing to its reflection across YZ. **Opposing jaw** reflects the finished part across an offset XZ plane as a separate solid.
2. On a copy, change `opening` from **8 mm** to **26 mm**. The reflection plane shifts 9 mm, moving the sliding jaw and its four collars 18 mm along the guides.
3. Measure clearance between **Fixed jaw** and **Sliding jaw**. You should get **26 mm**. The fixed jaw stays put.

### 41 Rigel Index Fixture

[![Blue cap seated on a brass bushing in the steel flange](../thumbnails/41.jpg)](../screenshots/41-rigel-fixture.webp)

**Intermediate** · [Model package](../41%20Rigel%20Index%20Fixture.maccad)

[Circular rims](../../docs/solid-modeling.md#align-a-shaft-with-a-bore) · [Planar faces](../../docs/solid-modeling.md#align-two-planar-faces) · [Alignment through MCP](../../docs/mcp.md#align-two-bodies)

| Seated at 15° | Raised 9 mm at 75° |
| --- | --- |
| [Blue cap seated on a brass bushing in the steel flange](../screenshots/41-rigel-fixture.webp) | [Raised blue cap revealing the center bore](../screenshots/41-rigel-raised.webp) |

1. Inspect **Concentric sleeve**. The shoulder rim of a brass bushing aligns with the center bore in [example 03](../03%20Steel%20Bolt-Circle%20Flange.maccad). **Clock indicator cap** aligns the underside of the cap to the bushing’s top face.
2. Set `clocking` to **75°** and `cap_lift` to **9 mm**. The indicator turns 60° and lifts clear of the bushing. The flange and sleeve stay concentric.
3. Measure clearance from **Indicator cap** to **Flanged bushing**. Expect **9 mm**. Set `cap_lift` back to **0 mm** to seat the cap at its new angle.

#### Move the sleeve and cap together

[Rigel sleeve and cap lifted together above the flange](../screenshots/41-rigel-group.webp)

Start with the saved fixture. Choose [Model → Move Bodies](../../docs/solid-modeling.md#move-bodies-together) and select **Flanged bushing** and **Indicator cap**. Rotate **60°** around world Z at the origin and translate **+30 mm** in Z. Apply the move. The cap stays seated and the flange stays put. The vertical gap is 11 mm. The closest edges are **11.003 mm** apart because of the 0.25 mm radial clearance. Undo once to reseat the pair. [Repeat through MCP](../../docs/mcp.md#move-bodies-together).

### 43 Gemini Port Bridge

[![Gemini blue bridge with twin brass and steel couplings](../thumbnails/43.jpg)](../screenshots/43-gemini-bridge.webp)

**Intermediate**

[Sketch mirrors](../../docs/sketching.md#mirror-curves-and-offset-outlines) · [Mirrors through MCP](../../docs/mcp.md#mirror-sketch-curves)

| Linked bores · both Ø40 mm | Left copy detached · Ø30 and Ø40 mm |
| --- | --- |
| [Both port openings enlarged](../screenshots/43-gemini-open.webp) | [The left port keeps its smaller opening](../screenshots/43-gemini-detached.webp) |

1. Change `throat_radius` from **15 mm** to **20 mm**. Both bores in the blue bridge grow to **Ø40 mm**. The 16 small bolt holes stay at **Ø5 mm**.
2. Undo. Edit **Mirrored ports**, then choose **Make Independent** under **Linked Mirrors**. Finish the sketch and repeat the radius change. The left bore stays at **Ø30 mm**. Look straight down the couplings to compare the blue shoulders.

#### Widen the perimeter rim

[A wider silver rim following the bridge’s two inward steps](../screenshots/43-gemini-wide.webp)

On a fresh copy of [Gemini](../43%20Gemini%20Port%20Bridge.maccad), edit **Inlaid perimeter** to see how one linked [outline offset](../../docs/sketching.md#mirror-curves-and-offset-outlines) follows all 16 edges. Finish the sketch and change `rim_width` from **1.5 mm** to **3.5 mm**. The inner edge moves toward the couplings while the outer edge stays flush. Measure **6.5 mm** from **Raised rim** to either brass shoulder. [Try the offset through MCP](../../docs/mcp.md#offset-a-closed-sketch-outline).

### 46 Corvus Radial Fixture

[![Six steel heads gathered around the brass center of Corvus](../thumbnails/46.jpg)](../screenshots/46-corvus-inner.webp)

**Intermediate** · [Model package](../46%20Corvus%20Radial%20Fixture.maccad)

[Dimensioned slots](../../docs/sketching.md#sketch-a-dimensioned-slot) · [Regular polygons](../../docs/sketching.md#sketch-a-regular-polygon) · [Rounded rectangles](../../docs/sketching.md#sketch-a-rounded-rectangle) · [Precision profiles through MCP](../../docs/mcp.md#build-dimensioned-profiles)

| Stations at 34 mm | Stations at 56 mm |
| --- | --- |
| [Six steel heads gathered around the brass center of Corvus](../screenshots/46-corvus-inner.webp) | [The heads and copper washers near the outer rim](../screenshots/46-corvus-outer.webp) |

1. Edit **Radial tracks outline**. The fully constrained sketch has six dimensioned slots, a hexagonal opening and a circular perimeter. Finish the sketch.
2. On a copy, change `station_radius` from **34 mm** to **56 mm** and `slot_width` from **9 mm** to **11 mm** in Parameters. All six pins, washers and heads travel outward by **22 mm**.
3. Measure clearance between **Slide pin 1** and **Radial tracks**. The gap increases from **0.5 mm** to **1.5 mm**. The blue plate’s volume falls from **72,294.301** to **69,291.328 mm³**.

### 55 Deneb Twin Pipe Saddle

[![Broad blue shoulders over two flanged copper pipes](../thumbnails/55.jpg)](../screenshots/55-deneb-round.webp)

**Intermediate** · [Model package](../55%20Deneb%20Twin%20Pipe%20Saddle.maccad)

[Bend CSV](../drawings/deneb-bends.csv) · [Flat DXF](../drawings/deneb-bends.dxf) · [Individual radii](../../docs/solid-modeling.md#set-individual-bend-radii) · [MCP](../../docs/mcp.md#override-bend-radii)

| R20 shoulders | R6 shoulders |
| --- | --- |
| [Broad blue shoulders over two flanged copper pipes](../screenshots/55-deneb-round.webp) | [Tighter corners and a longer flat crown between them](../screenshots/55-deneb-tight.webp) |

On a copy, change `shoulder` from **20 mm** to **6 mm**. Open **Saddle → Edit Feature → Bend Table…**. Bends 2 and 3 tighten while the feet stay at R3. The blank grows from **205.535 mm** to **217.552 mm**. The linked straight runs compensate for the smaller corners. Check the two pipes against the saddle in **Measure → Interference**. Each still has **2 mm** of clearance.

### 73 Electra Relay Bracket

[![Blue relay bracket and its matching pierced flat blank](../thumbnails/73.jpg)](../screenshots/73-electra-bracket.webp)

**Advanced** · [Model package](../73%20Electra%20Relay%20Bracket.maccad)

[Bend K-factors](../../docs/solid-modeling.md#set-a-k-factor-per-bend) · [MCP](../../docs/mcp.md#override-bend-k-factors)

Change `neutral` from **0.30** to **0.50**. The flat blank length grows from **239.248 mm** to **240.504 mm**. The folded bracket stays **172 mm** long. Open **Relay bracket → Bend Table…** and compare K on bends 2 and 3 with the 0.40 sheet default on bends 1 and 4.

### 77 Norma Gauge Plate

[![Blue gauge plate with a square window and small round bushings](../thumbnails/77.jpg)](../screenshots/77-norma-narrow.webp)

**Intermediate** · [Model package](../77%20Norma%20Gauge%20Plate.maccad)

[Dimensioned profiles through MCP](../../docs/mcp.md#build-dimensioned-profiles)

| 18 mm gauge | 36 mm gauge |
| --- | --- |
| [Blue gauge plate with a square window and small round bushings](../screenshots/77-norma-narrow.webp) | [Blue plate with wider bushings and a longer rectangular window](../screenshots/77-norma-wide.webp) |

Change `gauge_size` from **18 mm** to **36 mm**. The two bores double in diameter and the center window grows from **24 × 24 mm** to **42 × 24 mm**. The rim and bushings follow the cuts. The mounting slots stay fixed.

### 107 Libra Socket Carousel

[![Eight blue connectors aligned with parallel key slots](../thumbnails/107.jpg)](../screenshots/107-libra-parallel.webp)

**Advanced**

[Keep circular copies parallel](../../docs/solid-modeling.md#keep-circular-copies-parallel) · [MCP](../../docs/mcp.md#pattern-cutters-cut-a-plate-and-split-the-result)

| Keep Orientation on | Keep Orientation off |
| --- | --- |
| [Eight blue connectors aligned with parallel key slots](../screenshots/107-libra-parallel.webp) | [The key slots turn 45 degrees at each position](../screenshots/107-libra-rotated.webp) |

Choose **Top** and edit **Connector orbit**. Clear **Keep Orientation** and preview. The third connector turns 90° while its center stays on the 74 mm radius. Turn the option back on to align all eight key slots. To compare both settings through MCP, use `maccad_edit_body_pattern` on **Connector orbit**.

#### Leave two sockets empty

[Libra with two empty sockets opposite each other](../screenshots/107-libra-skipped.webp)

In the [Libra model](../107%20Libra%20Socket%20Carousel.maccad), edit **Connector orbit** and expand **Pattern Positions**. Clear **Instance 3** and **Instance 7**. Preview in **Top** view. Six connectors remain and the two opposite sockets are empty. Apply, reopen the editor and choose **Restore All** to bring the same two connectors back. [Skip body copies](../../docs/solid-modeling.md#skip-body-copies)

### 117 Aurora Cable Comb

[![Folded blue comb around sixteen color-coded leads](../thumbnails/117.jpg)](../screenshots/117-aurora-comb.webp)

**Intermediate** · [Model package](../117%20Aurora%20Cable%20Comb.maccad)

[Blank SVG](../drawings/aurora-comb.svg) · [Flat DXF](../drawings/aurora-comb.dxf) · [Cut edge notches](../../docs/solid-modeling.md#cut-edge-notches) · [MCP](../../docs/mcp.md#cut-notches-along-a-sheet-edge)

| 18 mm depth | 30 mm depth from above |
| --- | --- |
| [Folded blue comb around sixteen color-coded leads](../screenshots/117-aurora-comb.webp) | [Two rows of deeper notches exposing the orange insulator](../screenshots/117-aurora-deep.webp) |

Change `notch_depth` from **18 to 30 mm**. All 16 notches reach farther toward the center vents while the 12 mm openings stay aligned with the cables. Open **Edge comb → Blank Layout…** and follow the outside cut around both rows. Each notch opens directly onto the sheet edge.

#### Round the notch bottoms on Aurora

[U-slot SVG](../drawings/aurora-u.svg) · [U-slot DXF](../drawings/aurora-u.dxf)

| Two R3 corners | One R6 semicircle |
| --- | --- |
| [Six millimeter flat between two corner arcs behind each cable](../screenshots/117-aurora-round.webp) | [A single circular arc wraps around each cable](../screenshots/117-aurora-u.webp) |

With `notch_depth` at **18 mm**, change `corner_diameter` from **0 to 6 mm**, then to **12 mm**. In **Blank Layout…**, the short flat between the two corner arcs disappears. The mouth and depth stay fixed. The U-slot files above show the final cut path.

### 126 Maia Cassette Rack

[![Three colored trays inside a folded sheet with hexagonal vents](../thumbnails/126.jpg)](../screenshots/126-maia-closed.webp)

**Intermediate** · [Model package](../126%20Maia%20Cassette%20Rack.maccad)

[Fold an open hem](../../docs/solid-modeling.md#fold-an-open-hem) · [MCP](../../docs/mcp.md#make-an-open-hem)

| 7 mm openings | 12 mm openings |
| --- | --- |
| [Three colored trays inside a folded sheet with hexagonal vents](../screenshots/126-maia-closed.webp) | [Front view of the three trays centered between alternating return bends](../screenshots/126-maia-open.webp) |

Change `return_radius` from **3.5 to 6 mm**. In **Front** view the three 6.5 mm trays stay centered as the clearance on each side grows from **0.25 to 2.75 mm**. In **Blank Layout…**, check that the developed length grows from **402.412 to 425.973 mm**.

### 147 Algol Timing Plate

[![Two rings of short curved slots in a blue timing plate](../thumbnails/147.jpg)](../screenshots/147-algol.webp)

**Intermediate** · [Model package](../147%20Algol%20Timing%20Plate.maccad)

[Dimensioned Arc Slot](../../docs/sketching.md#sketch-a-dimensioned-arc-slot) · [MCP](../../docs/mcp.md#sketch-an-arc-slot)

| 16° travel | 44° travel |
| --- | --- |
| [Two rings of short curved slots in a blue timing plate](../screenshots/147-algol.webp) | [Long slots reveal copper and steel rings beneath the plate](../screenshots/147-algol-open.webp) |

1. Open a copy and choose **Top**. Each row has six rounded tracks. The outer row follows a 50 mm radius and the inner row follows a 33 mm radius.
2. In **Model → Parameters…**, change `track_arc` from **16° to 44°**. All twelve slots lengthen counterclockwise, exposing more of the races beneath them.
3. Edit **Outer tracks sketch**. The starting angle remains **7°** and the slot stays **8 mm** wide. The rollers still sit at the starts of their tracks.

### 166 Tarazed Spacing Track

[![Orange rollers spread apart from the lower run to the upper run](../thumbnails/166.jpg)](../screenshots/166-tarazed.webp)

**Advanced** · [Model package](../166%20Tarazed%20Spacing%20Track.maccad)

[Variable spacing](../../docs/solid-modeling.md#vary-path-pattern-pitch) · [MCP](../../docs/mcp.md#vary-path-pattern-pitch)

| 11 mm at entry, 24 mm at exit | 24 mm at entry, 11 mm at exit |
| --- | --- |
| [Orange rollers spread apart from the lower run to the upper run](../screenshots/166-tarazed.webp) | [Rollers close up as they pass around the bend](../screenshots/166-tarazed-reversed.webp) |

1. Open a copy and follow the track from the lower left, around the bend, and back along the upper run. The 17 silver shoes and their rollers share the same pitch parameters.
2. In **Model → Parameters…**, change `entry_pitch` from **11 mm** to **24 mm**. The exit pitch drops to **11 mm**. Watch the middle shoe cross the bend while the first and last stay in place.
3. Edit **Shoe spacing**. The pitches still average **17.5 mm**, so **Travel** stays **280 mm** across 16 intervals. The path has **2.947 mm** left after the last position.

### 173 Gacrux Mounting Rail

[![A copper-colored rail with three radial vents and two mounting feet](../thumbnails/173.jpg)](../screenshots/173-gacrux.webp)

**Intermediate** · [Model package](../173%20Gacrux%20Mounting%20Rail.maccad)

[Keyhole punch](../../docs/solid-modeling.md#punch-a-keyhole) · [MCP](../../docs/mcp.md#punch-a-keyhole) · [Original DXF](../drawings/gacrux.dxf) · [SVG](../drawings/gacrux.svg) · [Punch CSV](../drawings/gacrux.csv)

| Folded with 14 mm between centers | Flat with 22 mm between centers |
| --- | --- |
| [A copper-colored rail with three radial vents and two mounting feet](../screenshots/173-gacrux.webp) | [The unfolded blank with six longer keyholes along its two edges](../screenshots/173-gacrux-flat.webp) |

1. Open a copy and recall **Mounting feet**. Each foot has three 13 mm entry holes on 60 mm centers. The 6 mm necks all point the same way.
2. In **Model → Parameters…**, change `travel` from **14 mm** to **22 mm** and choose **Preview → Apply**. Each keyhole grows from **23.5 mm** to **31.5 mm** overall. The round entries stay put.
3. Select the sheet, choose **Edit Feature → Flat** and inspect **Blank Layout…**. The blank still measures **176.127 × 180 mm**. Compare **Punch CSV…** with the original above. All six keyholes retain their coordinates and 90° direction.

### 179 Lesath Index Socket

[![Blue hex driver with its red pointer near the right of the graduated dial](../thumbnails/179.jpg)](../screenshots/179-lesath.webp)

**Advanced** · [Model package](../179%20Lesath%20Index%20Socket.maccad)

[Vertex Angle](../../docs/sketching.md#set-the-first-vertex-angle) · [MCP](../../docs/mcp.md#clock-a-regular-polygon)

| First vertex at 15° | First vertex at 45° |
| --- | --- |
| [Blue hex driver with its red pointer near the right of the graduated dial](../screenshots/179-lesath.webp) | [Hex socket and inlay rotated together by two long graduations](../screenshots/179-lesath-45.webp) |

1. Open a copy and recall **Index**. The red pointer lines up with a corner of the blue driver. Each long mark on the outer scale represents 15°.
2. In **Model → Parameters…**, change `clocking` from **15 deg** to **45 deg** and choose **Preview → Apply**. The socket, driver, inlay and pointer turn two long marks counterclockwise. The case and its eight screws stay put.
3. Measure clearance between **Socket** and **Driver**. The 56 mm socket and 55.6 mm driver leave **0.20 mm** on each flat at either angle.

### 188 Talitha Tab Fixture

[![Three brass inserts in the six-pocket Talitha fixture](../thumbnails/188.jpg)](../screenshots/188-talitha.webp)

**Intermediate** · [Model package](../188%20Talitha%20Tab%20Fixture.maccad)

[Dogbone Pocket](../../docs/sketching.md#cut-a-dogbone-pocket) · [MCP](../../docs/mcp.md#cut-a-dogbone-pocket)

| Fixture | 4 mm cutter | 8 mm cutter |
| --- | --- | --- |
| [Three brass inserts in the six-pocket Talitha fixture](../screenshots/188-talitha.webp) | [Small reliefs at the corners of each pocket](../screenshots/188-talitha-4.webp) | [Larger corner reliefs with the same straight walls](../screenshots/188-talitha-8.webp) |

Open a copy and recall **Pockets**. In **Model → Parameters…**, change `cutter_diameter` from **4 mm** to **8 mm**. Choose **Preview**, then **Apply**. Look at an empty pocket to see all four corner reliefs grow. The straight walls stay **24 × 16 mm** apart. Measure **Fixture** against **Index**, **Stop** or **Gauge** to check that each brass tab still has **0.20 mm** of clearance.

### 190 Marfik Clamp

[![Blue bearing clamp with flush steel screws](../thumbnails/190.jpg)](../screenshots/190-marfik.webp)

**Intermediate** · [Model package](../190%20Marfik%20Clamp.maccad)

[Socket Head Clearance](../../docs/solid-modeling.md#fit-a-socket-head) · [MCP](../../docs/mcp.md#fit-a-socket-head)

| Four M6 screws seated | Front screw raised 12 mm |
| --- | --- |
| [Blue bearing clamp with flush steel screws](../screenshots/190-marfik.webp) | [Front screw lifted out of the counterbore](../screenshots/190-marfik-lift.webp) |

Open a copy and recall **Clamp**. Under **Model → Parameters…**, change `lift` from **0 mm** to **12 mm**, then **Preview** and **Apply**. Measure **Lift screw** against **Cap**. Seated contact changes to a **0.30 mm** radial gap. The other three heads stay flush. Inspect **M6 socket head seats** to see the **Ø6.6 mm** shaft hole and **Ø10.6 × 6 mm** counterbore.

### 191 Alphecca Sliding Clamp

[![Alphecca with the red slide at 22 mm](../thumbnails/191.jpg)](../screenshots/191-alphecca.webp)

**Intermediate** · [Model package](../191%20Alphecca%20Sliding%20Clamp.maccad)

[Fastener placement](../../docs/solid-modeling.md#seat-a-fastener) · [MCP](../../docs/mcp.md#seat-a-fastener)

| 27 mm opening | 43 mm opening |
| --- | --- |
| [Alphecca with the red slide at 22 mm](../screenshots/191-alphecca.webp) | [Red slide at 38 mm with both screws still seated](../screenshots/191-alphecca-38.webp) |

Open a copy and recall **Jaws**. In **Model → Parameters…**, change `station` from **22 mm** to **38 mm**, then **Preview** and **Apply**. The two screws on the red slide follow their counterbore floors. Both screws on the black jaw stay put. Measure **Fixed shoe** against **Slide shoe** to see the opening increase from **27 mm** to **43 mm**.

Suppress **Slide far**, then run [Manufacturing Checks](../../docs/solid-modeling.md#try-the-checks-on-two-parts). The vacant M6 seat is reported on **Slide holes**. Restore the screw and recheck to clear the finding.

### 194 Saiph Mortise Plate

[![Saiph plate with a red slide and a blue key in two banks of mortises](../thumbnails/194.jpg)](../screenshots/194-saiph.webp)

**Intermediate** · [Model package](../194%20Saiph%20Mortise%20Plate.maccad)

[T-Bone Pocket](../../docs/sketching.md#cut-a-t-bone-pocket) · [MCP](../../docs/mcp.md#cut-a-t-bone-pocket)

| 4 mm cutter | 6 mm cutter |
| --- | --- |
| [Four semicircles per mortise with a 2 mm radius](../screenshots/194-saiph-4.webp) | [Larger reliefs leave the narrow webs intact](../screenshots/194-saiph-6.webp) |

Open a copy and recall **Pockets**. In **Model → Parameters…**, change `cutter` from **4 mm** to **6 mm**, then **Preview** and **Apply**. The reliefs grow sideways in the left bank and vertically in the right bank. The **2 mm** webs between slots stay intact. Measure clearance from **Plate** to **Slide** or **Key** to check the **0.2 mm** fit.

### 197 Furud Index Plate

[![Furud’s garnet plate with twelve brass bushings and marked black knobs](../thumbnails/197.jpg)](../screenshots/197-furud.webp)

**Advanced** · [Model package](../197%20Furud%20Index%20Plate.maccad)

[Rotate a rectangular solid pattern](../../docs/solid-modeling.md#rotate-a-rectangular-solid-pattern) · [MCP](../../docs/mcp.md#rotate-a-rectangular-solid-pattern)

| +20° | −20° |
| --- | --- |
| [Rows climb to the right](../screenshots/197-furud-20.webp) | [Rows fall to the right](../screenshots/197-furud-reverse.webp) |

Open a copy and recall **Rake**. In **Model → Parameters…**, set `rake` to **0°** and choose **Preview** to line the knobs up with the plate edges. Enter **−20°**, then **Preview** and **Apply**. The rows now slope down to the right. The twelve brass bushings and steel pins follow the cuts while the white marks stay level. Recall **Plate** for the three-quarter view.

### 233 Chertan Fixture Plate

[![Chertan setup with dashed bottom entries and a flip warning](../thumbnails/233.jpg)](../screenshots/233-mill.webp)

**Intermediate** · [Model package](../233%20Chertan%20Fixture%20Plate.maccad)

Choose **Estimate…** on the [mill setup](../../docs/solid-modeling.md#estimate-the-cost-of-a-batch) and increase quantity from 1 to 10. With the sample rates, the cost per plate drops from **108.83 to 48.08** as the batch shares three setups.

[Play the 14 milling operations](../studies/233-chertan-mill.html) · [Plan a mill setup](../../docs/solid-modeling.md#plan-a-mill-setup). Choose **Model → Recover Plate… → Plan Mill Setup…**. Change **Flute length** from **18** to **1 mm**. All thirteen hole and recess operations flag insufficient cutting depth. Reset with **Profiles → Sample**.

[Chertan setup with dashed bottom entries and a flip warning](../screenshots/233-mill.webp) · [View details](../studies/233-chertan-mill.html)

[Original STEP](../exchange/233-chertan.step) · [Recover Plate](../../docs/solid-modeling.md#recover-a-drilled-plate-from-step) · [Recover the hole layouts through MCP](../../docs/mcp.md#recover-a-drilled-plate-from-step)

[Chertan’s titanium plate with a recessed center bore and twelve countersinks in MacCad Photo Studio](../screenshots/233-chertan.webp)

Open the **Pitch** saved view. In **Model → Parameters…**, change `pitch_diameter_1` from **78 mm** to **84 mm**. The twelve countersinks move 3 mm outward. Change `phase_1` from **15°** to **12°** to rotate them around the bore. Widen `blank_width` from **180 mm** to **200 mm**. The circle stays centered and the four corner holes keep their 14 mm margins. Switch to **Underside** to see the other six recesses.

On a fresh copy, open **Drawing → Shop Drawing… → Dimensions → Hole Table…**. Choose **Top**, **Bounds center** and **Ordinate sheets → X and Y**, then **Add Table**. On [sheet 5](../drawings/233-ordinates.pdf), follow the two upper-right X labels to their centerlines. The small side hole is at **75 mm** and the corner hole is at **76 mm**. [Dimension holes from a datum](../../docs/shop-drawings.md#dimension-aligned-holes-from-a-datum).

[Chertan’s top view with shared X and Y ordinates](../screenshots/233-ordinates.webp) · [View details](../drawings/233-ordinates.pdf)

[Try the interactive layout](../studies/233-chertan.html) in a browser. Drag the gold holes and choose **Best clearance**. [Ask MacCad to find the best angle](../../docs/mcp.md#find-a-bolt-circle-that-clears-both-faces) for an **88 mm** circle with a **2 mm** web. At 0° the projections overlap. At **15°** the closest gap is **2.659 mm** against a countersink on the underside.

Repeat the fit with a pitch diameter tolerance of **±0.5 mm**. A rotation tolerance of **±0.5°** still leaves **2.200 mm**. At **±1°** the pattern misses the 2 mm requirement at every nominal angle.

[Check the two saved fixtures](../../docs/mcp.md#protect-a-mounting-pattern-with-a-pin-fixture) with **Model → Design Checks…**. Both pass on the original. The larger circle above clears the other cuts but misses the original pins. On a fresh copy, change `hole_4_diameter` to **4.8 mm** to block the pins or **6.5 mm** to remove the surrounding land. **5.8 mm** passes both checks. [Inspect the fixture coordinates](../requirements/233-chertan.json).

Set `pitch_diameter_1` to **79 mm** on a copy. Choose **Model → Design Checks…** and select **Dial on twelve pins**. Look at the pieces of material on opposite sides of pin 1. Use the [Failure control](../../docs/screenshots/chertan-checks.png) to inspect another pin and read its entry coordinates.

[Pin 1 shown with a red obstruction and copper missing stock](../screenshots/233-chertan-pins.webp)

**Try a supplier revision.** [Match two STEP revisions](../../docs/mcp.md#match-a-revised-step-plate) against separate copies of Chertan. [Revision B](../exchange/233-chertan-b.step) changes three diameters and fits both fixtures. [Revision C](../exchange/233-chertan-c.step) has the same volume as the original but moves all twelve dial holes. Ask for a material comparison to see the change.

[MacCad compares the equal-volume plates and isolates twelve regions of added and removed stock](../screenshots/233-chertan-revision.webp)

**Step through the bores.** Choose **Model → Recover Plate… → Plan Mill Setup… → Simulate…**. Step 7, **Through bore**, advances through 12 stations. [Inspect the remaining stock](../../docs/solid-modeling.md#simulate-stock-removal).

**Plan both faces.** In **Plan Mill Setup…**, choose **Size stock to fit… → Round up to 5 mm**, then **Simulate… → Auto sequence**. Open [Setup & inspection](../../docs/solid-modeling.md#plan-machining-and-inspection). In the [nine-sheet plate packet](../drawings/233-chertan-setup.pdf), each pilot precedes its recess. The 185 × 125 × 20 mm blank yields **62.2%** finished material. The inspection plan has 100 checks.

[The Chertan plate during a milling operation](../../docs/screenshots/chertan-stock.png)

### 237 Dione Linear Stage

[![Dione with its belt, paired rails, ball screw envelopes and traveling bridge](../thumbnails/237.jpg)](../screenshots/237-dione.webp)

**Advanced** · [Model package](../237%20Dione%20Linear%20Stage.maccad)

[Lay out a belt drive](../../docs/mechanical-design.md#lay-out-a-belt-drive)

Choose **Model → Assembly Lens → Dependencies** to [see all ten linked parts](../../docs/mechanical-design.md#see-inside-an-assembly). Close the view and recall **Carriage**. Set `lift` to 32 mm under **Model → Parameters…**. Ten bodies rise together and all 55 bodies clear. Try 46 mm and check the assembly again. Both nut bodies reach into the upper bridge. Undo to return to the clear position.

### 265 Como Index Plate

[![Como index plate with a turned steel register and gold division marks](../thumbnails/265.jpg)](../screenshots/265-como.webp)

**Advanced** · [Model package](../265%20Como%20Index%20Plate.maccad)

[Lay out a bore](../../docs/inspection-and-exchange.md#lay-out-a-bore) · [Change the spacing with MCP](../../docs/mcp.md#reposition-a-counterbore)

On a copy, recall **Dial** to look down on the plate. Return to Model, select **Bore Layout** in History and choose **Edit Feature**. Reduce **Positions** from **24** to **12**. Preview and apply. The spacing changes from **15° to 30°** and each remaining shoulder lines up with every second long gold mark. The holes keep their **5.5 mm** pilots and **10 mm** counterbores.

### 364 Tempesta Brake Lever

[![Tempesta Brake Lever in MacCad](../thumbnails/364.jpg)](../screenshots/364-tempesta.png)

**Intermediate** · [Model package](../364%20Tempesta%20Brake%20Lever.maccad) · [Drawing](../drawings/364-tempesta.pdf) · [Workshop guide](../../docs/tempesta-workshop.md#brake-lever) · [STEP model](../exchange/364-tempesta.step)

Change pivot_bore from 6.4 to 8 mm. Open Shop Drawing and check that H05 grows while its center stays at X14 Y32. Use as a nonfunctional bench sample only.
