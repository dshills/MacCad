# Product design

[All examples](../README.md) · [Find by task](../by-task.md)

Explore cameras, lighting, electronics and an espresso machine.

| Model | Model | Model |
| --- | --- | --- |
| [30 Eclipse Aperture Stack](#30-eclipse-aperture-stack) | [50 Capella Acoustic Crown](#50-capella-acoustic-crown) | [52 Lynx Instrument Tray](#52-lynx-instrument-tray) |
| [58 Pavo Patch Bay](#58-pavo-patch-bay) | [62 Lyra Amplifier](#62-lyra-amplifier) | [69 Lacerta Monitor Console](#69-lacerta-monitor-console) |
| [74 Atria Lantern](#74-atria-lantern) | [81 Arcturus Tone Bank](#81-arcturus-tone-bank) | [82 Cursa Control Grille](#82-cursa-control-grille) |
| [92 Alhena Control Pod](#92-alhena-control-pod) | [97 Crux Signal Panel](#97-crux-signal-panel) | [101 Hydrus Vision Head](#101-hydrus-vision-head) |
| [111 Pleiades Optical Array](#111-pleiades-optical-array) | [112 Lyric Pad Controller](#112-lyric-pad-controller) | [124 Polaris Sensor Dome](#124-polaris-sensor-dome) |
| [189 Sulafat Lens Mount](#189-sulafat-lens-mount) | [219 Lacerta Optical Stage](#219-lacerta-optical-stage) | [221 Grus Instrument Tray](#221-grus-instrument-tray) |
| [222 Errai Control Housing](#222-errai-control-housing) | [239 Pyxis Motion Enclosure](#239-pyxis-motion-enclosure) | [240 Mintaka Travel Case](#240-mintaka-travel-case) |
| [258 Bellini Espresso Machine](#258-bellini-espresso-machine) | [284 Sonora Monitor Baffle](#284-sonora-monitor-baffle) | [286 Galileo Reflector](#286-galileo-reflector) |
| [296 Argento Rangefinder](#296-argento-rangefinder) | [358 Argento II](#358-argento-ii) | [359 Galileo Ground Glass](#359-galileo-ground-glass) |
| [360 Forma Camera Rig](#360-forma-camera-rig) | [361 Forma Fit Study](#361-forma-fit-study) | [362 Bronica ETR](#362-bronica-etr) |
| [370 Carrello](#370-carrello) | [373 Mirino Camera Tracker](#373-mirino-camera-tracker) | [376 Cardano](#376-cardano) |
| [379 Vela Monitor Arm](#379-vela-monitor-arm) | [382 Braccio](#382-braccio) | [383 Galileo Observatory Mount](#383-galileo-observatory-mount) |
| [385 Bronica Field Kit](#385-bronica-field-kit) | | |

### 30 Eclipse Aperture Stack

[![Eclipse with three perforated plates, four brass spacers per level and blue retainers](../thumbnails/30.jpg)](../screenshots/30-eclipse-aperture-stack.webp)

**Intermediate** · [Model package](../30%20Eclipse%20Aperture%20Stack.maccad)

[Repair a linked boundary](../../docs/sketching.md#replace-or-detach-a-linked-boundary) · [Edit through MCP](../../docs/mcp.md#project-and-repair-a-face-boundary)

Each upper sketch projects 25 edges from the blue base. Eight edges form the outside, and 17 circles form the aperture, vents and guide holes.

1. Edit **Upper linked outline**. Clear the selection and choose **Projected Edges → All (25) → Replace Boundary…**. Pick the underside of **Base aperture plate**. Choose **Replace Boundary**. All 25 curves stay in place.
2. With those links selected, choose **Make Independent** in the **Projected Edges** menu. Finish the sketch. Change `aperture_radius` from **14 mm** to **20 mm**. The blue and copper openings grow to **40 mm** across. The silver opening stays at **28 mm**.
3. Compare with a fresh copy where you change only the radius. All three openings now measure **40 mm**. Use **Front** and a **Y** section at **0 mm** to compare the cut edges.

| Independent upper plate | All three linked |
| --- | --- |
| [The silver plate overhangs the two larger openings](../screenshots/30-eclipse-independent-top.webp) | [The three cut openings align at 40 mm](../screenshots/30-eclipse-linked-openings.webp) |

#### Export an isolated part and its source sketch

On a fresh copy, select **Base aperture plate**. Follow the [PNG export exercise](../../docs/mcp.md#export-a-sketch-or-part-by-id) to export **Upper linked outline** and **Upper aperture plate** by ID. The PNGs show the 25 projected curves and just the silver plate. The blue base stays selected.

| Upper linked outline | Upper aperture plate |
| --- | --- |
| [Projected outline with clipped corners and 17 circles](../screenshots/30-eclipse-outline.webp) | [Isolated silver plate framed in Studio](../screenshots/30-eclipse-isolated.webp) |

### 50 Capella Acoustic Crown

[![Twelve curved blue and copper horns around the finned resonator](../thumbnails/50.jpg)](../screenshots/50-capella-bloom.webp)

**Intermediate** · [Model package](../50%20Capella%20Acoustic%20Crown.maccad)

[Polygon guide rails](../../docs/solid-modeling.md#guide-a-polygon-loft) · [Loft through MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Full flare · 30 mm | Slim flare · 2 mm |
| --- | --- |
| [Twelve curved blue and copper horns around the finned resonator](../screenshots/50-capella-bloom.webp) | [A slimmer ring of hexagonal horns with the same collars](../screenshots/50-capella-slim.webp) |

Change `bell_flare` from 30 to 2 mm in **Model → Parameters…** on a copy. The twelve bells pull in toward the center while the collars stay put. In an XY section at Z = 36 mm, each horn center moves from 64.5 to 43.5 mm from the central axis. Edit **Guided horn** to see the two hexagons and **Bell curve** that drive the whole array.

### 52 Lynx Instrument Tray

[![Blue tray with short slots in its floor](../thumbnails/52.jpg)](../screenshots/52-lynx-standard.webp)

**Intermediate** · [Model package](../52%20Lynx%20Instrument%20Tray.maccad)

[Original DXF](../drawings/lynx-blank.dxf) · [Original SVG](../drawings/lynx-blank.svg) · [Slotted punches](../../docs/solid-modeling.md#punch-slots-in-a-folded-sheet) · [MCP](../../docs/mcp.md#punch-straight-runs)

| Original · 48 mm floor slots | Extended · 74 mm floor slots | Extended blank |
| --- | --- | --- |
| [Blue tray with short slots in its floor](../screenshots/52-lynx-standard.webp) | [Longer openings between the copper runners](../screenshots/52-lynx-long.webp) | [Flat sheet showing both slot directions and six mounting holes](../screenshots/52-lynx-blank.webp) |

On a copy, open **Slotted cradle → Edit Feature → Blank Layout…**. Select punch 7 for a 5 × 26 mm side vent and punch 25 for an 8 × 48 mm floor slot. Close the layout and cancel the edit. In **Model → Parameters…** change `floor_span` from 40 to 66 mm. The ten floor slots lengthen to 74 mm overall. The eighteen side vents and six mounting holes stay put. To inspect the blank on its own, isolate the tray before switching to **Flat**.

### 58 Pavo Patch Bay

[![Pavo with two closely spaced rows of side vents beneath 24 sockets](../thumbnails/58.jpg)](../screenshots/58-pavo-compact.webp)

**Advanced** · [Model package](../58%20Pavo%20Patch%20Bay.maccad)

[Repeat a punch in a grid](../../docs/solid-modeling.md#repeat-a-punch-in-a-grid) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| 7 mm vent pitch | 20 mm vent pitch |
| --- | --- |
| [Pavo with two closely spaced rows of side vents beneath 24 sockets](../screenshots/58-pavo-compact.webp) | [Pavo with the rows spread toward the upper and lower bends](../screenshots/58-pavo-spaced.webp) |

Open **Patch panel → Edit Feature → Punches (60)…**. Five grids define 24 socket holes, 32 vents and four mounting holes. Click **2 × 8** on the second row to find the linked pitch. Cancel the edit. On a copy, change `vent_pitch` from **7 mm** to **20 mm**. The two rows of vents on each side move apart by 13 mm. The sockets stay in place. Inspect **Blank Layout** to see the wider spacing on both flanges.

### 62 Lyra Amplifier

[![Lyra amplifier with staggered holes above a copper heat sink](../thumbnails/62.jpg)](../screenshots/62-lyra-staggered.webp)

**Advanced** · [Model package](../62%20Lyra%20Amplifier.maccad)

[Punch grids](../../docs/solid-modeling.md#repeat-a-punch-in-a-grid) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| Staggered vents | Aligned vents |
| --- | --- |
| [Lyra amplifier with staggered holes above a copper heat sink](../screenshots/62-lyra-staggered.webp) | [Lyra with all eight columns aligned](../screenshots/62-lyra-aligned.webp) |

Change `stagger` from **9 mm** to **0 mm**. Rows 2, 4 and 6 slide into line with their neighbors. The four side slots and four mounting holes stay put. Edit **Vent cover** and inspect **Blank Layout**. The first vent in row 2 now sits 9 mm along run 3, matching the first vent in row 1. The sheet still has 64 openings.

### 69 Lacerta Monitor Console

[![Three knurled dials with broad brass scales](../thumbnails/69.jpg)](../screenshots/69-lacerta-wide.webp)

**Advanced** · [Model package](../69%20Lacerta%20Monitor%20Console.maccad)

[Punch arcs](../../docs/solid-modeling.md#space-punches-along-an-arc) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| 270° scales | 180° scales |
| --- | --- |
| [Three knurled dials with broad brass scales](../screenshots/69-lacerta-wide.webp) | [The same dials with shorter semicircular scales](../screenshots/69-lacerta-half.webp) |

Change `dial_arc` from **−270°** to **−180°**. Each scale keeps 19 holes and its first hole stays fixed. Open **Control deck → Blank Layout…** to see the three new semicircles alongside the unchanged shaft and mounting holes.

### 74 Atria Lantern

[![Five slender pentagonal lanterns around a cooling stack](../thumbnails/74.jpg)](../screenshots/74-atria-narrow.webp)

**Advanced** · [Model package](../74%20Atria%20Lantern.maccad)

[Paired polygon guides](../../docs/solid-modeling.md#shape-a-polygon-with-two-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 5.5 mm waist | 15 mm waist |
| --- | --- |
| [Five slender pentagonal lanterns around a cooling stack](../screenshots/74-atria-narrow.webp) | [The same five lanterns with widened copper bodies](../screenshots/74-atria-wide.webp) |

Change `waist` from **5.5 mm** to **15 mm**. The five columns bow outward between fixed collars. At **Z = 54 mm** the inside flats move from **4 mm** to **13.5 mm** from each column center. The walls stay **1.5 mm** thick.

### 81 Arcturus Tone Bank

[![Copper pipes reflected sharply in both plates](../thumbnails/81.jpg)](../screenshots/81-arcturus-mirror.webp)

**Advanced** · [Model package](../81%20Arcturus%20Tone%20Bank.maccad)

[Photo Studio](../../docs/inspection-and-exchange.md#photo-studio) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| Mirror | Fine |
| --- | --- |
| [Copper pipes reflected sharply in both plates](../screenshots/81-arcturus-mirror.webp) | [Polished and brushed plates reflect the same copper pipes with different sharpness](../screenshots/81-arcturus-fine.webp) |

On a Mac with Studio ray tracing, recall **Mirror rays**. In **Photo Studio**, change **Reflection Quality** to **Fine** or recall **Finish reflections**. Compare the reflections of the tall copper pipes. The brushed plate on the right softens the edges while the polished steel on the left preserves them.

### 82 Cursa Control Grille

[![Vent grid with four solid sectors around the control dial](../thumbnails/82.jpg)](../screenshots/82-cursa-reserved.webp)

**Intermediate** · [Model package](../82%20Cursa%20Control%20Grille.maccad)

[Skip punch positions](../../docs/solid-modeling.md#skip-punch-positions) · [MCP](../../docs/mcp.md#omit-individual-punches)

| Eight radial slots | All twelve slots |
| --- | --- |
| [Vent grid with four solid sectors around the control dial](../screenshots/82-cursa-reserved.webp) | [The same folded grille with four extra slots around the dial](../screenshots/82-cursa-full.webp) |

Edit **Control grille → Punches…**. In the second row, choose **Ring 12 → Skip Positions (4)… → Restore All**. Four more slots appear around the dial and the total rises from 60 to 64. The 8 × 8 grid still leaves its inner 16 positions solid.

### 92 Alhena Control Pod

[![Blue control pod with two dials and its punched aluminum blank](../thumbnails/92.jpg)](../screenshots/92-alhena-pod.webp)

**Intermediate** · [Model package](../92%20Alhena%20Control%20Pod.maccad)

[Measured allowances](../../docs/solid-modeling.md#enter-measured-bend-allowances) · [MCP](../../docs/mcp.md#use-measured-bend-allowances)

Change **Parameters → die_allowance** from **5.5 mm** to **6.5 mm**. Open **Edit Feature → Bend Table** on **Control pod**. Bends 2 and 3 share the new length. The blank grows from **238.938 mm** to **240.938 mm** while the assembled pod stays the same size.

### 97 Crux Signal Panel

[![Four groups of colored openings at the corners of a folded panel](../thumbnails/97.jpg)](../screenshots/97-crux-corners.webp)

**Intermediate** · [Model package](../97%20Crux%20Signal%20Panel.maccad)

[Repeat a punch in a grid](../../docs/solid-modeling.md#repeat-a-punch-in-a-grid) · [MCP](../../docs/mcp.md#repeat-sheet-punches)

| 14 mm pitch | 18 mm pitch |
| --- | --- |
| [Four groups of colored openings at the corners of a folded panel](../screenshots/97-crux-corners.webp) | [All four groups spread toward the center dial](../screenshots/97-crux-spread.webp) |

Change **Parameters → pitch** to **18 mm**. The four corner holes stay put as the other openings move toward the center. Edit **Signal mask** and open **Punches…**. Each grid skips position 16 to leave space around the dial. The blank has 60 signal holes and four mounting holes.

### 101 Hydrus Vision Head

[![Hydrus on its cooling pedestal facing along positive X](../thumbnails/101.jpg)](../screenshots/101-hydrus-east.webp)

**Intermediate** · [Model package](../101%20Hydrus%20Vision%20Head.maccad)

[Orient a joint with two edges](../../docs/solid-modeling.md#orient-a-joint-with-two-edges) · [MCP](../../docs/mcp.md#define-and-edit-assembly-joints)

| Moving edge +X | Moving edge +Y |
| --- | --- |
| [Hydrus on its cooling pedestal facing along positive X](../screenshots/101-hydrus-east.webp) | [The same optics turned ninety degrees toward negative Y](../screenshots/101-hydrus-south.webp) |

Open **Model → Assembly Motion** and choose **Aim camera**. Change **Moving Edge** from **Edge 15 · +X** to **Edge 21 · +Y** and choose **Preview**. The camera, lens stack and rear connector rotate together by 90°. The pedestal stays put and the panel reports **No overlaps**. Choose **Automatic** on the moving side to restore the original direction.

### 111 Pleiades Optical Array

[![Seven flared octagonal hoods in the circular mount](../thumbnails/111.jpg)](../screenshots/111-pleiades-flare.webp)

**Intermediate** · [Model package](../111%20Pleiades%20Optical%20Array.maccad)

[Keep a normal wall on a tapered polygon](../../docs/solid-modeling.md#keep-a-normal-wall-on-a-tapered-polygon) · [MCP](../../docs/mcp.md#give-a-polygonal-cell-a-separate-floor)

| Flare · −12° | Inward taper · 6° |
| --- | --- |
| [Seven flared octagonal hoods in the circular mount](../screenshots/111-pleiades-flare.webp) | [Top view through the narrow octagonal openings](../screenshots/111-pleiades-hood.webp) |

Change `pull` from −12° to 6°. The openings shrink from 56.44 to 27.30 mm across the inside flats. Slice through the central lens. The sloping walls stay 2.5 mm thick and the floor remains 9 mm above the mounting face.

### 112 Lyric Pad Controller

[![Folded controller with eight columns of six pads and four dials](../thumbnails/112.jpg)](../screenshots/112-lyric-sharp.webp)

**Advanced** · [Model package](../112%20Lyric%20Pad%20Controller.maccad)

[Punch square corners](../../docs/solid-modeling.md#punch-square-corners) · [MCP](../../docs/mcp.md#square-sheet-windows)

| Square windows · [SVG](../drawings/lyric-square.svg) · [DXF](../drawings/lyric-square.dxf) | R4 windows · [SVG](../drawings/lyric-round.svg) · [DXF](../drawings/lyric-round.dxf) |
| --- | --- |
| [Folded controller with eight columns of six pads and four dials](../screenshots/112-lyric-sharp.webp) | [Controller with rounded cutouts viewed from above](../screenshots/112-lyric-round.webp) |

Change `corner_dia` from 0 to 8 mm. Edit **Switch matrix** and open **Blank Layout…**. All 48 square openings gain 4 mm corner radii. The pads, four round shaft holes and bend line stay in place.

### 124 Polaris Sensor Dome

[![Teal hemispherical canopy on a finned sensor barrel with a copper trim ring](../thumbnails/124.jpg)](../screenshots/124-polaris-canopy.webp)

**Intermediate** · [Model package](../124%20Polaris%20Sensor%20Dome.maccad)

[Hollow a spherical cap](../../docs/solid-modeling.md#hollow-a-spherical-cap) · [MCP](../../docs/mcp.md#measure-a-spherical-cap)

| 2 mm canopy | 5 mm wall in section |
| --- | --- |
| [Teal hemispherical canopy on a finned sensor barrel with a copper trim ring](../screenshots/124-polaris-canopy.webp) | [Cut through the dome and finned base showing the thicker curved wall](../screenshots/124-polaris-inside.webp) |

Change `skin` from **2 to 5 mm**. Set **Section** to **Y = 0 mm**. In **Measure → Diameter → Face**, select the curved inside wall to see its diameter shrink from **68 to 62 mm**. The outer face stays at **72 mm**. Pick a point halfway up the dome in **Wall Thickness** to check the new **5 mm** radial span.

#### Move the reflections on Polaris

| Edge highlights | Crown highlights |
| --- | --- |
| [Small reflected lights along the rim of the dome](../screenshots/124-polaris-edge.webp) | [Two broad reflections across the upper surface of the same dome](../screenshots/124-polaris-crown.webp) |

Recall **Edge highlights** from Saved Views. In [Photo Studio](../../docs/inspection-and-exchange.md#photo-studio), raise **Softbox Lift** from **0° to 85°** and **Softbox Size** from **65% to 135%**. Compare with **Crown highlights**. The camera and light directions match in both views.

### 189 Sulafat Lens Mount

[![Sulafat iris and scalloped faceplate](../thumbnails/189.jpg)](../screenshots/189-sulafat.webp)

**Intermediate** · [Model package](../189%20Sulafat%20Lens%20Mount.maccad)

[Sketch-plane holes](../../docs/solid-modeling.md#drill-from-a-sketch-plane) · [MCP](../../docs/mcp.md#drill-seats-from-a-sketch-plane)

| Ø10 mm seats | Ø13 mm seats |
| --- | --- |
| [Sulafat iris and scalloped faceplate](../screenshots/189-sulafat.webp) | [Enlarged counterbores and countersinks on the faceplate](../screenshots/189-sulafat-13.webp) |

Open a copy and recall **Lens**. In **Model → Parameters…**, change `seat_diameter` from **10 mm** to **13 mm**, then choose **Preview** and **Apply**. The alternating seats around the iris widen together. Compare the shop drawings of **Faceplate** and **Backplate**. The faceplate has six counterbores **4 mm** deep and six **90°** countersinks. All twelve entries on the blue backplate stay at **Ø6 mm**.

### 219 Lacerta Optical Stage

[![Lacerta optical stage with a brass saddle, a blue slotted guide and an adjustable lens barrel](../thumbnails/219.jpg)](../screenshots/219-lacerta.webp)

**Intermediate** · [Model package](../219%20Lacerta%20Optical%20Stage.maccad)

[Independent axes](../../docs/assembly-motion.md#move-independent-axes) · [MCP exercise](../../docs/mcp.md#define-and-edit-assembly-joints)

In **Model → Assembly Motion…**, choose **Traverse slot**. Set **U travel** to **−13 mm** and preview. The brass saddle slides 26 mm across the guide, carrying the barrel and lens. Set **Spin** to **0°** to square the saddle at its new location. Try **Focus barrel** at **−7 mm** for a 4 mm lift. **Align stage** shifts the entire carriage in two directions and **Aim objective** turns the lens around its pivot.

### 221 Grus Instrument Tray

[![Cobalt tray with four bent walls and three rings of vents](../thumbnails/221.jpg)](../screenshots/221-grus.webp)

**Intermediate** · [Model package](../221%20Grus%20Instrument%20Tray.maccad)

[Fold an instrument tray](../../docs/solid-modeling.md#fold-an-instrument-tray) · [MCP](../../docs/mcp.md#automate-edge-flanges)

| Folded · 1.6 mm stock | Flat · 2 mm stock |
| --- | --- |
| [Cobalt tray with four bent walls and three rings of vents](../screenshots/221-grus.webp) | [Developed blank showing all 57 openings and the corner reliefs](../screenshots/221-grus-flat.webp) |

Recall **Vent field** on a copy. Edit **Grus • Folded chassis**, choose **Flat** and change **Thickness** from **1.6 mm** to **2 mm**. In **Blank Layout…**, check that the blank grows from **178.394 × 128.394 mm** to **178.922 × 128.922 mm**. Select the first front hole. Its center stays 9 mm above the lower edge. Export the DXF with bend lines and check for four lines on BEND_UP and 57 circles on CUT.

**Fit a seventh tray on the same sheet**

On a fresh copy of the **1.6 mm** tray, edit **Grus • Folded chassis** and open **Nest Blanks…**. Use **600 × 350 mm** stock, a **10 mm** margin and a **4 mm** gap. Leave **Copies** empty. Six trays fit. Turn on **Allow 90° turns** to fit seven. The four amber blanks turn across the sheet, bringing net area to **60.3%**.

[MacCad Nest Blanks preview with three cyan trays and four turned amber trays](../screenshots/221-grus-nest.webp)

[Cut DXF](../drawings/grus-seven-cut.dxf) · [DXF with bend lines](../drawings/grus-seven-bends.dxf) · [Nest blanks on stock](../../docs/solid-modeling.md#nest-blanks-on-stock) · [MCP](../../docs/mcp.md#nest-and-export-sheet-blanks)

### 222 Errai Control Housing

[![Errai control housing with six ribbed posts and the MC-222 engraving on the floor](../thumbnails/222.jpg)](../screenshots/222-errai.webp)

**Beginner** · [Model package](../222%20Errai%20Control%20Housing.maccad)

[Add mounting bosses](../../docs/solid-modeling.md#add-mounting-bosses) · [MCP](../../docs/mcp.md#automate-mounting-bosses)

| 2 mm wall · 40 mm pitch | 3 mm wall · 36 mm pitch |
| --- | --- |
| [Errai control housing with six ribbed posts and the MC-222 engraving on the floor](../screenshots/222-errai.webp) | [Thicker walls and ribs with the outer columns closer to the center](../screenshots/222-errai-adjusted.webp) |

On a copy, recall **Mounting deck** and edit **Shell**. Change **Wall Thickness** from **2 to 3 mm** and **X pitch** from **40 to 36 mm**. Preview the fit. The outer columns move 4 mm inward, the linked floor rises 1 mm and the pilot readout shows **5 mm** remaining. Apply and check that **MC-222** is still engraved between the two rows.

### 239 Pyxis Motion Enclosure

[![Pyxis index wheel and clamp inside a cobalt open-top case](../thumbnails/239.jpg)](../screenshots/239-pyxis-enclosure.webp)

**Intermediate** · [Model package](../239%20Pyxis%20Motion%20Enclosure.maccad)

[Build around a motion](../../docs/mechanical-design.md#build-an-enclosure-around-a-motion)

Open a copy. Change `guard_wall` from 2 to 4 mm under **Model → Parameters…**. The housing grows from 168 to 172 mm wide. The interior stays 164 mm wide and all 16 bodies clear at the saved pose.

### 240 Mintaka Travel Case

[![Twin racks and gold pinion inside a cobalt case with a brass rim and cooling fins](../thumbnails/240.jpg)](../screenshots/240-mintaka.webp)

**Advanced** · [Model package](../240%20Mintaka%20Travel%20Case.maccad)

[Size a case around a motor drive](../../docs/mechanical-design.md#size-a-case-around-a-motor-drive) · [See the failed check](../screenshots/240-mintaka-stroke.webp)

Open a copy, recall **Opposed racks** and choose **Play Drive**. The two racks move 18.85 mm in opposite directions. Finish playback. Set `stroke` to **0.5 mm** in **Model → Parameters…**, apply and run **Model → Design Checks…**. The racks have 0.5 mm to spare beyond the required 1 mm gap. Set `stroke` to **2 mm** and run the check again. The end positions fall short by 1 mm even though the starting position fits.

To test the case without changing geometry, choose [Motion → Edit Motor Drive → Space](../../docs/assembly-motion.md#check-how-much-space-the-drive-needs). Change **Gap** to **2.5 mm** and click **Measure**. The two X margins and the top turn negative. Close to discard the experiment.

On a fresh copy, leave `stroke` at zero and change `guard_width` to **165 mm**. Run **Model → Design Checks…** to see [both ends miss by 0.1814 mm](../screenshots/240-mintaka-width.webp). Change the width to **165.4 mm** and the check passes. Undo both edits to restore the original fit of the separate trim.

### 258 Bellini Espresso Machine

[![The Bellini espresso machine with an emerald jacket, raised brass collar, copper lines and a porcelain demitasse](../thumbnails/258.jpg)](../screenshots/258-bellini.webp)

**Advanced** · [Model package](../258%20Bellini%20Espresso%20Machine.maccad)

[Shape the handle](../../docs/sketching.md#draw-a-3d-sketch) · [Try the same edit through MCP](../../docs/mcp.md#reshape-bellini-through-mcp)

Recall **Torino** for the assembled machine, **Lungo** for the opposite side or **Officina** for the exploded view. Open **View → Exploded View…** to adjust the ten groups. The copper vessel stays in place while the jacket slides back.

| Officina | Glass jacket | Section through the vessel |
| --- | --- | --- |
| [The detached lid, boiler, pump and group head](../screenshots/258-officina.webp) | [Glass reveals the heat exchanger](../screenshots/258-vetro.webp) | [Section at X = 2 mm](../screenshots/258-section.webp) |

1. On a copy, return to Model. In History, edit **Walnut grip · Spine**. Raise station 3 from **Z = 138** to **145 mm**. The grip arches upward by 7 mm at that station while both ferrules stay in place.
2. Select **Wrap** in History. Choose **Edit Feature** and change **Emboss** to **Deboss** with a depth of **0.55 mm**. The name now cuts into the collar. Undo to restore the raised letters.
3. To reproduce the glass studies, recall **Torino**, return to Model and assign **Glass** to **Jacket**, **Left · fairing** and **Right · fairing**. Orbit to the right to see the heat exchanger. Add a section at **X = 2 mm** to look inside the vessel. These two images use temporary edits on a copy.

Bellini is a design study with 232 editable bodies. Its pipes, vessel and fittings illustrate shape and placement. It has no pressure or thermal rating.

### 284 Sonora Monitor Baffle

[![MacCad Photo Studio view of a garnet baffle with a sloped front, turned-up rear lip and two concentric vent rings](../thumbnails/284.jpg)](../screenshots/284-sonora.png)

**Intermediate** · [Model package](../284%20Sonora%20Monitor%20Baffle.maccad)

[Flat pattern](../drawings/284-sonora.svg) · [Edit individual flanges](../../docs/solid-modeling.md#angle-a-partial-flange) · [Drive through MCP](../../docs/mcp.md#automate-edge-flanges)

Recall **Front panel**. In **Model → Parameters…**, increase `fold` from **55° to 80°**. The front leg follows `-fold`. Edit **Sonora • Folded baffle** and choose **Flat**. The blank grows from **152.794 to 154.383 mm** across. Its length stays **236.394 mm**. Switch back to **Folded** to see the row of eight openings turn with the front panel.

On a fresh copy, [unfold just the front](../../docs/solid-modeling.md#unfold-selected-bends). Check all eight front openings in the base plane. **Refold All** restores the original shape.

[Sonora with the perforated front opened flat and the other three walls still formed](../screenshots/284-staged.webp)

Try a [window across the back bend](../../docs/solid-modeling.md#cut-a-window-across-a-bend). Set **Along** to 57 mm, **Width** to 18 mm, **Base** and **Rise** to 9 mm each. The unfolded opening measures 18 × 23.300 mm.

[An opening through Sonora’s rear lip, curved bend and base](../screenshots/284-window.webp)

### 286 Galileo Reflector

[![Galileo’s aluminum truss, blue mirror cell, collimation screws and spider in Photo Studio](../thumbnails/286.jpg)](../screenshots/286-galileo.webp)

**Advanced** · [Model package](../286%20Galileo%20Reflector.maccad)

[Fit the tubular braces](../../docs/skeleton-frames.md#fit-a-saddle-to-a-round-rail) · [Cut list through MCP](../../docs/mcp.md#fit-a-tubular-brace) · [Mirror cell](../screenshots/286-cell.webp) · [Exploded optical train](../screenshots/286-optical-train.webp)

Compare the saved **Saddles** and **Fishmouth** views. The top two braces lift away to expose their curved ends. Change `brace_spread` from **54 mm** to **61 mm** in **Model → Parameters…**. In **Model → Frame Designer…**, select **Optical cage**. Each brace blank grows from **255.73 mm** to **256.88 mm** while the eight rails stay put. This model demonstrates the mechanical frame. The optics are illustrative.

Select **Brace 1 • -1** and choose **Tube Wrap…**. [Print the A4 template](../drawings/286-tube-wrap.pdf) at 100%. The [two end curves](../../docs/skeleton-frames.md#print-a-full-size-tube-wrap) meet at a seam after **43.982 mm**.

Use [Plan Stock…](../../docs/skeleton-frames.md#plan-cuts-from-stock-bars) with **1050 mm** bars, **8 mm** end trim and **2 mm** kerf. Compare the [four-bar plan](../drawings/286-stock-plan.pdf) at the original spread with the five bars needed at 61 mm.

At 61 mm spread, [set `rail_od` to 22 mm](../../docs/skeleton-frames.md#drive-matching-members-from-one-parameter). The 16 saddle cuts follow the smaller rails and the wall drops to 1 mm to keep the bore at 20 mm. Restore 24 mm to fit the original outer sleeves.

| Saddle joint | Lifted tube |
| --- | --- |
| [Aluminum tube fitted around its rail](../screenshots/286-saddles.webp) | [The hollow fishmouth ends separated from their rail](../screenshots/286-fishmouth.webp) |

### 296 Argento Rangefinder

[![Argento mechanical rangefinder with a titanium top plate, black leather and a knurled focus ring](../thumbnails/296.jpg)](../screenshots/296-argento.png)

**Advanced** · [Model package](../296%20Argento%20Rangefinder.maccad)

[Try Argento](../../docs/argento.md)

Recall **Signature** to inspect the raised lettering and compass rose, then **Helicoid** for the 15-start focus thread. Return to Model and set **hood_depth** to **9.5 mm** in **Model → Parameters…**. The front lip extends by 5 mm while the glass stays put. Undo and choose **Run Compound Motion** to see the twelve-leaf iris.

### 358 Argento II

[![Argento II mirrorless camera with a brushed magnesium deck, curved leather palm rest and 50 mm prime lens](../thumbnails/358.jpg)](../screenshots/358-argento-ii.webp)

**Advanced** · [Model package](../358%20Argento%20II.maccad) · [Live Link with MacPoly](../../docs/macpoly.md) · [Watch the 56-second demo](../videos/358-argento-ii.mp4)

1. Recall [Monitor](../screenshots/358-monitor.webp). Return to Model, choose **Model → Compound Motion…** and press **Play**. The screen tips up for a waist-level shot, pauses at 90° and folds back. The hinge pin stays fixed. Stop and reset.
2. Recall **Argento II**. In **Model → Parameters…**, change `shade_depth` from **2.4 mm** to **8.4 mm**. The front lip and its steel band move 6 mm. The name ring and glass stay in place. Undo.
3. Recall [Grip profile](../screenshots/358-grip-profile.webp) to see how the leather curves about 8 mm out from the body. Switch to [Palm rest](../screenshots/358-palm-rest.webp). Choose **Palm rest** under **Sculpt access** in Live Link, raise the center in MacPoly and review the fit in MacCad. The rim and lens mount stay fixed.
4. Recall [Exchange](../screenshots/358-exchange.webp) to see the mount, four glass elements and eleven iris leaves. [Battery](../screenshots/358-battery.webp) shows how the smaller cartridge slides into the body behind the grip.
5. Recall [Dials](../screenshots/358-dials.webp) to read the shutter speeds, distance scale and aperture stops. Switch to [Fifty](../screenshots/358-fifty.webp) for a close view of the coated front element and name ring.

The display uses a modelled landscape. The optics illustrate the assembly and carry no optical performance claim.

### 359 Galileo Ground Glass

[![A raised black leather shade surrounds Galileo’s frosted focusing screen, with brass trim dials and a silver deck](../thumbnails/359.jpg)](../screenshots/359-galileo.webp)

**Advanced** · [Model package](../359%20Galileo%20Ground%20Glass.maccad) · [Photo references](../../docs/photo-references.md) · [Synthetic plan](../references/359-galileo-plate.png) · [Synthetic section](../references/359-galileo-section.png)

Galileo is a bench prototype for a removable camera focusing screen. The model includes a replaceable adapter, a gold depth spacer and four folding shade panels. Both reference images come from the nominal plate dimensions. Camera fit, latch geometry and optical registration still need physical measurements.

1. Open **File → Photo References…**. Choose the XY silhouette, then **Trace → Find Contours**. Look for the outer edge, the 56 × 44 mm opening and four holes 4 mm across. Keep all six contours selected, choose **Plate**, set depth to **2.5 mm** and clearance to **0 mm**, then click **Check** to preview the build without adding a duplicate plate.
2. In **Verify**, select **Adapter plate** and click **Compare**. The [overlay](../screenshots/359-overlay.png) shows about 99.97% overlap at 0.08 mm grid spacing. In **Measure**, compare the image and design readings for **Mount pitch**. Both give 80 mm.
3. In **3D points**, match the upper pair of holes to the two gaps in the XZ section. Pick the same edge in both views, switching with the photo menu, then click **Add 3D Point**. Repeat for each row below. Leave **Close path** off and choose **Check → Create 3D Sketch**. The path climbs the first bore wall, crosses 76 mm of plate and descends the other wall. Undo to remove it.

   | Pick | XY pixel | XZ pixel | Expected XYZ in mm |
   | --- | --- | --- | --- |
   | Left hole, right edge at bottom | 220, 180 | 220, 100 | −38, 30, 0 |
   | Same edge at top | 220, 180 | 220, 75 | −38, 30, 2.5 |
   | Right hole, left edge at top | 980, 180 | 980, 75 | 38, 30, 2.5 |
   | Same edge at bottom | 980, 180 | 980, 100 | 38, 30, 0 |

4. Return to Model. In **Model → Parameters…**, change `screen_lift` from **1 to 1.8 mm** and `plate_thickness` from **2.5 to 3 mm**. The glass and retainer rise 0.8 mm. The underside of the adapter moves down 0.5 mm while the housing stays put. Recall **Service** to see how the stack fits together, then undo the edit.
5. Recall **Fold** and choose **Run Compound Motion**. The side leaves tuck in before the wider front and rear panels close over them. At **180°** the shade is flat. Continue to see it reopen.

[Reticle](../screenshots/359-ground-glass.webp) · [Hinge and trim dial](../screenshots/359-pivot.webp) · [Folded](../screenshots/359-fold.webp) · [Mounting face](../screenshots/359-datum.webp) · [Exploded stack](../screenshots/359-service.webp)

Print the [1:1 A4 template](../drawings/359-template.pdf) at actual size. Check the 50 mm scale bar before matching the outline to a physical part.

[Adapter shop drawing](../drawings/359-plate.pdf) · [Assembly, section and parts list](../drawings/359-assembly.pdf) · [Presentation sheet](../drawings/359-service.pdf)

### 360 Forma Camera Rig

[![Forma in Photo Studio](../thumbnails/360.jpg)](../screenshots/360-forma.webp)

**Advanced** · [Model package](../360%20Forma%20Camera%20Rig.maccad) · [Scan Studio](../../docs/scan-studio.md) · [Synthetic dock scan](../references/360-shoe.obj)

Lift Forma by the top handle and look down through the open bridge. You can see the controls on [Argento](#296-argento-rangefinder) and reach the shutter without removing the cage. The grip has a flared walnut shoulder, a machined flat for the mounting plate and a lever beside the hub. The removable lid and stepped foam insert fit the complete rig.

| Carry handle | Operator’s view |
| --- | --- |
| [![Cross-drilled handle and open bridge](../screenshots/360-carry.webp)](../screenshots/360-carry.webp) | [![Dock layout on the back of the rig](../screenshots/360-monitor.webp)](../screenshots/360-monitor.webp) |

1. Recall **Dock** to see the four bolts. In **Model → Parameters…**, increase `shoe_thickness` from **6 to 8 mm**. The bottom face of **Dock shoe** drops 2 mm while its mounting face stays at Z = −8 mm. Recall **Walnut** and increase `grip_offset` from **27 to 35 mm**. The extension tube grows and carries the grip 8 mm outboard. Recall **Carry** and raise `handle_lift` from **0 to 12 mm**. The neck grows taller while the bridge stays fixed. Undo the changes.
2. In **File → Scan Studio…**, open [360-shoe.obj](../references/360-shoe.obj) at **1 mm per unit**. Compare the synthetic side walls with **Dock shoe**. Expect a 60 × 38 mm footprint with R4 corners and four Ø4 mm bores on 44 × 24 mm centers. The scan omits the two planar faces. Use the [scan exercise](../../docs/scan-studio.md) to reconstruct the part in a separate document.
3. Recall **Monitor** and choose **Run Compound Motion**. The auxiliary screen faces the photographer and shows a fixed drawing of the shoe. Argento shoots film and supplies no video feed. At **180°**, the display has tipped 22° and the hatch has slid 32 mm to reveal the cell. Return to **0°** and close the motion preview.
4. In **Product Configurations**, apply **Packed** and recall **In transit**. Look for the grip and monitor finger recesses, the deeper pocket for the handle, and the three film cans. Apply **Closed** and recall **Closed**. Both halves meet on the gasket and the four feet line up. Use the configurations for these two positions. The lid lifts off, so the intermediate values of `lid_seated` have no physical meaning.
5. Return to **Ready** and recall **Service** to separate the accessories and see how the bolts pass through the floor and bridge into the uprights.

| Packed | Closed |
| --- | --- |
| [![Open travel case](../screenshots/360-in-transit.webp)](../screenshots/360-in-transit.webp) | [![Assembled case on four feet](../screenshots/360-closed.webp)](../screenshots/360-closed.webp) |

[Dock](../screenshots/360-dock.webp) · [Walnut grip](../screenshots/360-walnut.webp) · [Service](../screenshots/360-service.webp)

With the home settings, the hood lip has **6.1 mm** of room to the plane of the nearest foam tips. The checks cover the accessories against the camera, two motion samples and both case positions. They exclude internal camera decoration. Threads, latch retention, foam compression and impact protection need physical validation.

### 361 Forma Fit Study

[![Brass shoe in its blue receiver](../thumbnails/361.jpg)](../screenshots/361-fit.png)

**Intermediate** · [Model package](../361%20Forma%20Fit%20Study.maccad) · [Scan Studio](../../docs/scan-studio.md)

The brass insert and blue receiver come from the same [synthetic scan](../references/360-shoe.obj) of Forma’s shoe. The reference is embedded. Open **File → Scan Studio… → Fit**. Check **Dock shoe** and then **Receiver**. The insert follows the measured points. The receiver touches the underside and leaves clearance around the walls. Select **Links** to see how the measured Z span drives the insert.

For a separate curved cover exercise use the [first grip scan](../references/360-grip.xyz) and [second scan](../references/360-grip-second.ply) in a new document. [Align the observations](../../docs/scan-studio.md#align-two-scans) and make a small coupon before committing to the full cover.

### 362 Bronica ETR

[![Bronica ETR with a 75 mm lens and Speed Grip](../thumbnails/362.jpg)](../screenshots/362-bronica.webp)

**Advanced** · [Model package](../362%20Bronica%20ETR.maccad) · [Scan Studio](../../docs/scan-studio.md#measure-a-bronica-etr) · [Projected hood contour](../references/362-hood.xyz)

Start in **Portrait** and recall **Darkroom** for warm light on the focusing ring. Apply **Field kit** and recall **System** to separate the prism, rubber eyecup, magazine, grip, lens and hood from the mirror box.

| Field kit | System |
| --- | --- |
| [![Camera with its rectangular shade](../screenshots/362-field.webp)](../screenshots/362-field.webp) | [![Six modules in exploded view](../screenshots/362-system.webp)](../screenshots/362-system.webp) |

1. With **Field kit** active, recall **Field**. Change `shade_depth` from **42.34 mm** to **47.34 mm**. The front rim moves forward 5 mm. Its mounting collar stays fixed.
2. In **File → Scan Studio… → Links**, preview the saved links and choose **Update All** to return to the caliper reading. In **Fit**, compare **Throat mask** with the 73 embedded points.
3. Apply **Body** and recall **Gate** to see the offset rear opening. Return to **Portrait** for the motion study. Watch the mirror lift as the magazine pulls away.
4. Apply **Finder**. Recall **Shoulder**, **Eyepiece** and **Underside** to inspect the roof, the rectangular viewing window and the runners alongside the glass.
5. Recall **Remove cup** to see how the rubber eyecup sits on the eyepiece. Recall [**Rear window**](../screenshots/362-rear-window.webp) and switch between **Finder** and **Bare finder**. The glass stays in place.

[![Rubber eyecup withdrawn from the fixed rectangular eyepiece](../screenshots/362-remove-cup.webp)](../screenshots/362-remove-cup.webp)

| [Shoulder](../screenshots/362-shoulder.webp) | [Eyepiece](../screenshots/362-eyepiece.webp) | [Underside](../screenshots/362-underside.webp) |
| --- | --- | --- |
| ![Prism profile](../screenshots/362-shoulder.webp) | ![Rubber eyecup](../screenshots/362-eyepiece.webp) | ![Guide rails and entrance glass](../screenshots/362-underside.webp) |

[Gate](../screenshots/362-gate.webp) · [Prism](../screenshots/362-prism.webp) · [Darkroom](../screenshots/362-darkroom.webp)

Ten measurements constrain the interfaces. The remaining geometry and motion illustrate the camera's construction. Check the actual hardware before making a mating part.

### 370 Carrello

[![Argento mounted on Carrello’s motorized camera slider](../thumbnails/370.jpg)](../screenshots/370-carrello.png)

**Advanced** · [Model package](../370%20Carrello.maccad) · [DC motor schematic](../exchange/370-motor.elab) · [Experience guide](../../docs/carrello.md)

Recall **Carrello**, choose **Model → Experience…** and press **Run**. Switch to **Lens** as the head turns. The pointer stays in frame through the 12-second shot. Select **Travel**, open **Setup** and try **0.40 mm/turn**. Apply it to the preview. The carriage now falls short of its switch while the pan motor completes its original move.

### 373 Mirino Camera Tracker

[![373 Mirino Camera Tracker](../thumbnails/373.jpg)](../screenshots/373-mirino.png)

**Advanced** · [Model package](../373%20Mirino%20Camera%20Tracker.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Before 2.7 s, change the first pan target from 12 to 5°/s in Setup. Watch the slower sweep in the rate trace.

### 376 Cardano

[![376 Cardano](../thumbnails/376.jpg)](../screenshots/376-cardano.png)

**Advanced** · [Model package](../376%20Cardano.maccad) · [Experience guide](../../docs/cardano.md) · [Build notes](../../docs/cardano-builds.md)

Recall Cardano and run Experience. Switch to Lens and pause. Compare the rigid and stabilized views at the same time.

### 379 Vela Monitor Arm

[![379 Vela Monitor Arm](../thumbnails/379.jpg)](../screenshots/379-vela.png)

**Advanced** · [Model package](../379%20Vela%20Monitor%20Arm.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Set the Shoulder spring rate to 0 in Setup → Motion & loads and calculate again. Compare the increase in peak drive torque.

### 382 Braccio

[![382 Braccio](../thumbnails/382.jpg)](../screenshots/382-braccio.png)

**Advanced** · [Model package](../382%20Braccio.maccad) · [Machine Loads guide](../../docs/braccio.md) · [Build notes](../../docs/braccio.md#bench-projects)

Open Machine Loads. On Tilt add 6 kg, calculate and jump to the first overload. Balance the crane and compare the elevation torque.

### 383 Galileo Observatory Mount

[![383 Galileo Observatory Mount](../thumbnails/383.jpg)](../screenshots/383-galileo-mount.png)

**Advanced** · [Model package](../383%20Galileo%20Observatory%20Mount.maccad) · [Engineering guide](../../docs/galileo-mount.md) · [Base drawing](../drawings/383-observatory-base.pdf)

Compare the four sizes in **Model → Concept Studio**. Preview **Expedition**. The counterweight shrinks from 112 to 84 mm and the dew shield shortens from 72 to 52 mm.

### 385 Bronica Field Kit

[![Blue slip cap and amber fit gauge](../thumbnails/385.jpg)](../screenshots/385-bronica-field-kit.png)

**Intermediate** · [Model package](../385%20Bronica%20Field%20Kit.maccad) · [Field Fit exercise](../../docs/field-fit.md) · [Editable script](../scripts/385-bronica-field-kit.py)

In the gallery, choose **Open copy in Script Studio**, review the recipe and click **Preview**. Increase **Clearance per side** from 0.35 to 0.50 mm. Both openings grow by 0.30 mm in width and height. In **File → Scan Studio → Field Fit**, try a 0.35 mm gap, 10 mm depth and 8 mm inside radius. The ring marks about 0.75 mm of overlap on the modeled hood. Try the suggested radius. Select **Test gauge** and open **Print Studio** under **Suggested**. Check for **Test gauge only** before printing. The corners and seating depth are provisional. [Walk through the workspace](../../docs/getting-started.md#find-commands-by-task).
