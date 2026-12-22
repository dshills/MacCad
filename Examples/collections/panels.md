# Panels and enclosures

[All examples](../README.md) · [Find by task](../by-task.md)

Make louvers, grilles and patterned sheet parts.

| Model | Model | Model |
| --- | --- | --- |
| [35 Solstice Louver Bank](#35-solstice-louver-bank) | [40 Lyra Radial Grille](#40-lyra-radial-grille) | [48 Cygnus Vent Bridge](#48-cygnus-vent-bridge) |
| [54 Rigel Inverter Shield](#54-rigel-inverter-shield) | [67 Selene Fan Guard](#67-selene-fan-guard) | [78 Dorado Rotor Screen](#78-dorado-rotor-screen) |
| [79 Alcor Vent Panel](#79-alcor-vent-panel) | [98 Lepus Matrix Vent](#98-lepus-matrix-vent) | [110 Apis Honeycomb Cassette](#110-apis-honeycomb-cassette) |
| [113 Scorpius Fan Guard](#113-scorpius-fan-guard) | [172 Phecda Keyhole Panel](#172-phecda-keyhole-panel) | [196 Rukbat Vent Panel](#196-rukbat-vent-panel) |

### 35 Solstice Louver Bank

[![Five slotted louvers on a suspended blue frame](../thumbnails/35.jpg)](../screenshots/35-solstice-louver-bank.webp)

**Intermediate** · [Model package](../35%20Solstice%20Louver%20Bank.maccad)

[Midplanes](../../docs/sketching.md#sketch-halfway-between-two-faces) · [Angled sketches](../../docs/sketching.md#sketch-at-an-angle) · [Create the planes through MCP](../../docs/mcp.md#sketch-between-faces-or-around-a-hinge)

| 28 mm posts · 30° opening | 40 mm posts · 65° opening |
| --- | --- |
| [Five slotted louvers on a suspended blue frame](../screenshots/35-solstice-louver-bank.webp) | [The frame rises and all five louvers open together](../screenshots/35-solstice-open.webp) |

1. On a copy, change `post_height` from **28 mm** to **40 mm** in **Parameters**. **Suspended frame layout** tracks the midpoint between the base and the first pillar's top. The frame rises **6 mm**.
2. Change `opening` from **30°** to **65°**. Each blade turns around the front edge of its own slot. The highest points now sit **39.25 mm** above the base's top face.

### 40 Lyra Radial Grille

[![Lyra with narrow radial slots and brass trim](../thumbnails/40.jpg)](../screenshots/40-lyra-grille.webp)

**Intermediate** · [Model package](../40%20Lyra%20Radial%20Grille.maccad)

[Thin Wall](../../docs/solid-modeling.md#extrude-a-thin-wall-from-a-sketch-path) · [Pattern through MCP](../../docs/mcp.md#extrude-a-thin-wall-or-cut-a-slot-pattern)

| 28 slots, 1.2 mm wide | 44 slots, 1.8 mm wide |
| --- | --- |
| [Lyra with narrow radial slots and brass trim](../screenshots/40-lyra-grille.webp) | [Lyra with a denser pattern and wider openings](../screenshots/40-lyra-wide.webp) |

1. Look at **Slot centerline** and **Radial slots** in History. One 32 mm line drives the entire circular pattern. The sleeve and brass bezel use thin walls centered on circles.
2. On a copy change `slot_count` to **44** and `slot_width` to **1.8 mm**. The combined area of the slots grows from **1,075.2** to **2,534.4 mm²**. The eight recessed mounting holes stay put.
3. Select **Vent face** and check its volume. It should drop from **36,574.36** to **31,467.16 mm³**.

#### Compare the radial cut

Right-click **Radial slots** and choose **Compare Before and After…**. The cut removes **3,763.2 mm³** at the original settings and **8,870.4 mm³** with 44 wider slots. The comparison stops before the mounting holes are drilled. [History comparison](../../docs/solid-modeling.md#compare-a-features-before-and-after) · [Request these images through MCP](../../docs/mcp.md#compare-a-feature)

| Before the cut | Original cut | Wider cut |
| --- | --- | --- |
| [Uncut grille blank](../screenshots/40-lyra-blank.webp) | [28 radial slots](../screenshots/40-lyra-slots.webp) | [44 radial slots](../screenshots/40-lyra-wide-slots.webp) |

### 48 Cygnus Vent Bridge

[![Blue cover over copper fins and a silver carrier](../thumbnails/48.jpg)](../screenshots/48-cygnus-assembled.webp)

**Intermediate** · [Model package](../48%20Cygnus%20Vent%20Bridge.maccad)

[Blank DXF](../drawings/cygnus-blank.dxf) · [Full-scale SVG](../drawings/cygnus-blank.svg) · [Blank Layout](../../docs/solid-modeling.md#inspect-the-blank-layout) · [Round punches](../../docs/solid-modeling.md#punch-holes-in-a-folded-sheet) · [Sheet punches through MCP](../../docs/mcp.md#punch-straight-runs)

| Original Ø8 mm vents | Enlarged Ø11 mm vents | Enlarged blank |
| --- | --- | --- |
| [Blue cover over copper fins and a silver carrier](../screenshots/48-cygnus-assembled.webp) | [Larger vents expose the copper fins below](../screenshots/48-cygnus-open.webp) | [Developed blank with 35 vents and four corner mounting holes](../screenshots/48-cygnus-blank.webp) |

1. On a copy, change `vent_diameter` from **8 mm** to **11 mm**. The 21 top vents and seven vents on each side open up. The four mounting holes stay at **7 mm**.
2. Edit **Vent bridge** and choose **Punches (39)…**. The first four rows place the fasteners on runs 1 and 5. Rows on runs 2 and 4 use `wall_rise / 2` to stay halfway up each wall.
3. Click **Done**, choose **Flat** and preview the **145.844 × 112 mm** blank. Export the outline with bend lines. The DXF has 39 circles and four bend lines. Return to **Folded** or cancel the preview.

On the folded original, edit **Vent bridge** and open **Blank Layout…**. Select **Punch 22** in the middle of the blank. Its center is **X 72.922 mm, Y 56 mm**. Select **Bend 1** to read the first centerline at **18.231 mm**. Export **Cuts and Bend Lines…** from the SVG menu. The assembly stays folded.

On a fresh copy, try the [single-vent MCP edit](../../docs/mcp.md#edit-a-saved-sheet). Make the top center vent 4 mm larger than the others. When the shared diameter increases to 9 mm, only that vent reaches 13 mm.

### 54 Rigel Inverter Shield

[![Three top windows in a five-run shield over copper fins](../thumbnails/54.jpg)](../screenshots/54-rigel-standard.webp)

**Advanced** · [Model package](../54%20Rigel%20Inverter%20Shield.maccad)

[Original DXF](../drawings/rigel-blank.dxf) · [Original SVG](../drawings/rigel-blank.svg) · [Rounded windows](../../docs/solid-modeling.md#punch-rounded-windows) · [MCP](../../docs/mcp.md#punch-rounded-windows)

| 52 mm openings | 78 mm openings |
| --- | --- |
| [Three top windows in a five-run shield over copper fins](../screenshots/54-rigel-standard.webp) | [The same blue cover with longer openings revealing more of the copper vanes](../screenshots/54-rigel-long.webp) |

On a copy, change `aperture` from **52 mm** to **78 mm** in **Model → Parameters…**. All three top windows grow by 13 mm at each end. The 28 side vents, eight bolt holes and 63 copper fins stay put. Open **Window shield → Edit Feature → Blank Layout…** and select **Punch 37**. It should read **78 × 42 mm** with a **5 mm** corner radius.

### 67 Selene Fan Guard

[![Four close vent rings over a copper impeller](../thumbnails/67.jpg)](../screenshots/67-selene-compact.webp)

**Intermediate** · [Model package](../67%20Selene%20Fan%20Guard.maccad)

[Circular punch patterns](../../docs/solid-modeling.md#repeat-a-punch-in-a-ring) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| 55 mm outer radius | 64 mm outer radius |
| --- | --- |
| [Four close vent rings over a copper impeller](../screenshots/67-selene-compact.webp) | [The outer 24 vents moved outward on the blue guard](../screenshots/67-selene-open.webp) |

Change `outer_radius` from **55 mm** to **64 mm**. Only the outer 24 vents move. Edit **Air screen → Punches (64)…** and click **Ring 24**. Choose **Single** to reduce the total to 41. Choose **Ring** again to restore all 64 before leaving the editor.

### 78 Dorado Rotor Screen

[![Dorado screen with short radial slots and a ring of tangential windows](../thumbnails/78.jpg)](../screenshots/78-dorado-compact.webp)

**Intermediate** · [Model package](../78%20Dorado%20Rotor%20Screen.maccad)

[Rotating punch rings](../../docs/solid-modeling.md#rotate-slots-and-windows-around-a-ring) · [Punch CSV](../drawings/dorado-punches.csv)

| 12 mm center distance | 30 mm center distance |
| --- | --- |
| [Dorado screen with short radial slots and a ring of tangential windows](../screenshots/78-dorado-compact.webp) | [The same rotor screen with longer radial vents](../screenshots/78-dorado-open.webp) |

Change `vent_span` from **12 mm** to **30 mm**. All 16 slots grow from **17.5 mm** to **35.5 mm** long. The outer windows stay tangential. Edit **Air screen** and inspect punch 2 in **Blank Layout** to see its **22.5°** rotation.

### 79 Alcor Vent Panel

[![Blue folded vent panel with shallow angled windows](../thumbnails/79.jpg)](../screenshots/79-alcor-compact.webp)

**Intermediate** · [Model package](../79%20Alcor%20Vent%20Panel.maccad)

[Turn a slot or window](../../docs/solid-modeling.md#turn-a-slot-or-window) · [Punch CSV](../drawings/alcor-punches.csv)

| 20° | 60° |
| --- | --- |
| [Blue folded vent panel with shallow angled windows](../screenshots/79-alcor-compact.webp) | [Steeper herringbone window pattern over copper fins](../screenshots/79-alcor-open.webp) |

Change `vent_angle` from **20°** to **60°**. The 25 windows alternate between **+60°** and **−60°**. The ten side slots turn by half the parameter value. Inspect **Vent panel → Blank Layout** to check the directions on the developed sheet.

### 98 Lepus Matrix Vent

[![Diamond array of gold slots in a teal mask](../thumbnails/98.jpg)](../screenshots/98-lepus-diamond.webp)

**Advanced** · [Model package](../98%20Lepus%20Matrix%20Vent.maccad)

[Turn a punch grid](../../docs/solid-modeling.md#turn-a-punch-grid) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| 45° | 30° |
| --- | --- |
| [Diamond array of gold slots in a teal mask](../screenshots/98-lepus-diamond.webp) | [The tilted array with the same horizontal slots](../screenshots/98-lepus-lean.webp) |

Switch to **Top** and set **Parameters → bank** to **30°**. Watch the 49 centers turn around the first slot at (80, 23) mm. All slots remain horizontal and the four mounting holes stay put.

### 110 Apis Honeycomb Cassette

[![Nineteen hexagonal bins mounted in a circular tray](../thumbnails/110.jpg)](../screenshots/110-apis-deep.webp)

**Intermediate** · [Model package](../110%20Apis%20Honeycomb%20Cassette.maccad)

[Give a polygonal enclosure a separate floor](../../docs/solid-modeling.md#give-a-polygonal-enclosure-a-separate-floor) · [MCP](../../docs/mcp.md#give-a-polygonal-cell-a-separate-floor)

| Deep cells · 1.5 mm walls | Shallow cells · 4 mm walls |
| --- | --- |
| [Nineteen hexagonal bins mounted in a circular tray](../screenshots/110-apis-deep.webp) | [Top view of the thicker rims and raised floors](../screenshots/110-apis-shallow.webp) |

Change `sole` from 3 to 18 mm. All 19 floors rise by 15 mm. Change `web` from 1.5 to 4 mm to shrink the openings from 31 to 26 mm across the flats. Slice at Z = 10 mm to see solid floors, then move up to Z = 25 mm to see open cells.

### 113 Scorpius Fan Guard

[![A folded honeycomb guard over a ten-blade impeller](../thumbnails/113.jpg)](../screenshots/113-scorpius-vent.webp)

**Intermediate** · [Model package](../113%20Scorpius%20Fan%20Guard.maccad)

[Blank SVG](../drawings/scorpius-shield.svg) · [Flat DXF](../drawings/scorpius-shield.dxf) · [Punch hexagonal openings](../../docs/solid-modeling.md#punch-hexagonal-openings) · [MCP](../../docs/mcp.md#hexagonal-sheet-punches)

| 16 mm across flats | 10 mm across flats |
| --- | --- |
| [A folded honeycomb guard over a ten-blade impeller](../screenshots/113-scorpius-vent.webp) | [Smaller hexagonal vents in eight staggered rows](../screenshots/113-scorpius-fine.webp) |

Change `vent_flats` from 16 to 10 mm. The metal between neighboring vents widens from 2 to 8 mm. In **Honeycomb shield → Blank Layout…**, check that the four mounting holes and four flange slots stayed in place.

### 172 Phecda Keyhole Panel

[![Two screw heads centered in the round openings on the left of the vent panel](../thumbnails/172.jpg)](../screenshots/172-phecda.webp)

**Intermediate** · [Model package](../172%20Phecda%20Keyhole%20Panel.maccad)

[Dimensioned Keyhole](../../docs/sketching.md#sketch-a-keyhole-slot) · [MCP](../../docs/mcp.md#sketch-a-keyhole-slot)

| Ready to lift off | Seated 14 mm up the slot |
| --- | --- |
| [Two screw heads centered in the round openings on the left of the vent panel](../screenshots/172-phecda.webp) | [The screws sit in the necks and leave the round openings exposed](../screenshots/172-phecda-seated.webp) |

1. Open a copy and recall **Slot detail**. The right pair of keyholes shows the full profile. On the left, each 11 mm screw head fits through a 13 mm opening.
2. In **Model → Parameters…**, change `slide` from **0 mm** to **14 mm** and choose **Preview → Apply**. Both screws move to the narrow ends. Check **Vent panel** against **Stem 1**. Clearance falls from **4 mm** to **0.5 mm**.
3. Reduce `neck` from **6 mm** to **5.5 mm**. Clearance drops to **0.25 mm** while the head openings stay the same size.

### 196 Rukbat Vent Panel

[![Rukbat console with a cobalt vent panel and three rotary controls](../thumbnails/196.jpg)](../screenshots/196-rukbat.webp)

**Intermediate** · [Model package](../196%20Rukbat%20Vent%20Panel.maccad)

[Grid Angle](../../docs/sketching.md#rotate-a-rectangular-sketch-pattern) · [MCP](../../docs/mcp.md#rotate-a-rectangular-sketch-pattern)

| +15° on the left | −15° on the left |
| --- | --- |
| [Two rows of vents rise toward the center](../screenshots/196-rukbat-15.webp) | [The vent banks slope down toward the center](../screenshots/196-rukbat-reverse.webp) |

Open a copy and recall **Vents**. In **Model → Parameters…**, set `slant` to **0°** and choose **Preview**. The two banks line up. Enter **−15°**, then **Preview** and **Apply**. The rows now slope down toward the center, while all 32 slots stay horizontal. Recall **Console** for the angled view.
