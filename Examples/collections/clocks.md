# Clocks and instruments

[All examples](../README.md) · [Find by task](../by-task.md)

Trace a tourbillon, set a regulator or drive an orrery.

| Model | Model | Model |
| --- | --- | --- |
| [42 Carina Index Dial](#42-carina-index-dial) | [66 Circinus Rotary Dial](#66-circinus-rotary-dial) | [72 Solstice Shadow Clock](#72-solstice-shadow-clock) |
| [105 Castor Twin Dial](#105-castor-twin-dial) | [132 Carina Helical Dial](#132-carina-helical-dial) | [168 Kitalpha Regulator](#168-kitalpha-regulator) |
| [214 Saros Orrery](#214-saros-orrery) | [215 Saros Crank](#215-saros-crank) | [218 Aurelia Chronograph](#218-aurelia-chronograph) |
| [220 Saros Contact Stop](#220-saros-contact-stop) | [227 Saros Gallery](#227-saros-gallery) | [244 Tourbillon](#244-tourbillon) |
| [247 Regent Automatic](#247-regent-automatic) | [257 Verona Dial](#257-verona-dial) | [282 Astronomical Regulator](#282-astronomical-regulator) |
| [295 Breguet Astronomical Clock](#295-breguet-astronomical-clock) | [297 Sestante Tuning Dial](#297-sestante-tuning-dial) |

### 42 Carina Index Dial

[![Carina brass index dial and six by six sensor mask](../thumbnails/42.jpg)](../screenshots/42-carina-dial.webp)

**Intermediate**

[Sketch patterns](../../docs/sketching.md#repeat-curves-in-a-sketch) · [Pattern edits through MCP](../../docs/mcp.md#repeat-curves-in-a-saved-sketch)

| 48 divisions · 5 mm pitch | 60 divisions · 4 mm pitch |
| --- | --- |
| [Carina brass index dial and six by six sensor mask](../screenshots/42-carina-dial.webp) | [Finer divisions and a tighter centered grid](../screenshots/42-carina-fine.webp) |

1. Edit **Index windows** to see how four lines drive a full circular sketch pattern. In **Reader apertures**, one circle drives the rectangular grid. Each sketch cuts through its own plate.
2. In **Parameters**, change `divisions` from **48** to **60** and `grid_pitch` from **5 mm** to **4 mm**. The brass disc loses another **748.8 mm³**. The 36 holes stay centered because the first hole’s X and Y coordinates both use `-2.5 * grid_pitch`.
3. Measure the center spacing between the first and last holes in one row. It drops from **25 mm** to **20 mm**. Undo once to recover the wider spacing and 48 slots.

#### Inspect the solved dial

On a copy of [Carina](../42%20Carina%20Index%20Dial.maccad), [inspect the solved sketches](../../docs/mcp.md#inspect-a-solved-sketch) before and after the changes above. In **Index windows**, the number of lines increases from **192** to **240**. Only four are source lines. In **Reader apertures**, the source circle’s world center moves from **(−12.5, −12.5, 6)** to **(−10, −10, 6) mm**. Inspect that circle’s fixed center to see how `grid_pitch` drives both coordinates.

#### Angle the index windows

[Carina with 48 slanted windows on the brass disc](../screenshots/42-carina-twisted.webp)

On a fresh copy of [Carina](../42%20Carina%20Index%20Dial.maccad), edit **Index windows**. Select all four lines of the original slot on the positive X axis. Apply each operation to those source lines only.

1. **Move** by **+0.5 mm** in X and **0 mm** in Y.
2. [Rotate](../../docs/sketching.md#rotate-curves-in-a-sketch) **35°** around **(47, 0) mm**. [Scale](../../docs/sketching.md#scale-curves-in-a-sketch) by **1.2** about that same pivot.
3. Finish the sketch. The disc now has 48 slanted **15.6 × 2.88 mm** slots. Change `divisions` to **60** and check that the extra slots keep the new angle. [Repeat through MCP](../../docs/mcp.md#transform-sketch-curves).

### 66 Circinus Rotary Dial

[![Perforated blue rotor inside a circular aluminum bezel](../thumbnails/66.jpg)](../screenshots/66-circinus-zero.webp)

**Advanced** · [Model package](../66%20Circinus%20Rotary%20Dial.maccad)

[Check motion](../../docs/solid-modeling.md#connect-bodies-and-check-motion) · [MCP](../../docs/mcp.md#check-assembly-travel)

| Dial at 0° | Dial at 60° |
| --- | --- |
| [Perforated blue rotor inside a circular aluminum bezel](../screenshots/66-circinus-zero.webp) | [Brass needle and blue rotor turned sixty degrees](../screenshots/66-circinus-sixty.webp) |

Open **Model → Assembly Motion…**. Set **Dial** to **360°**, enter **0.19 mm** for **Minimum gap**, and choose **Bezel** under **Gap against**. Run **Adaptive → Check Travel** to verify all 16 intervals. Try **0.21 mm**. The rotor falls short by 0.01 mm at the start. Preview **60°** to watch the linked needle move while the minute marks stay fixed.

### 72 Solstice Shadow Clock

[![Crisp shadows from the raised wheel on the dial](../thumbnails/72.jpg)](../screenshots/72-solstice-hard.webp)

**Advanced** · [Model package](../72%20Solstice%20Shadow%20Clock.maccad)

[Photo Studio](../../docs/inspection-and-exchange.md#photo-studio) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| 0% softness | 175% softness · Fine |
| --- | --- |
| [Crisp shadows from the raised wheel on the dial](../screenshots/72-solstice-hard.webp) | [Soft spoke shadows on the same dial](../screenshots/72-solstice-soft.webp) |

On a Mac with Studio ray tracing, recall **Hard shadows** and then **Soft shadows** in **Saved Views**. Watch the spoke shadows spread across the silver dial. Change **Shadow Softness** to **75%** for a sharper outline and try **Fast** and **Fine** at the same zoom.

### 105 Castor Twin Dial

[![Blue and orange encoder scales punched into a folded deck](../thumbnails/105.jpg)](../screenshots/105-castor-compact.webp)

**Intermediate** · [Model package](../105%20Castor%20Twin%20Dial.maccad)

[Dimension a punch from an edge](../../docs/solid-modeling.md#dimension-a-punch-from-an-edge) · [MCP](../../docs/mcp.md#reference-punch-edges)

| 200 mm deck | 240 mm deck |
| --- | --- |
| [Blue and orange encoder scales punched into a folded deck](../screenshots/105-castor-compact.webp) | [Wider panel with the same margin at each dial](../screenshots/105-castor-wide.webp) |

Change `deck_width` from **200 to 240 mm** and `tool_radius` from **5 to 15 mm**. The blue dial moves 40 mm with the far edge. Each shaft stays 50 mm from its nearest side and keeps 1 mm radial clearance. Edit **Dial deck → Punches…** to compare the **From** settings for the two 24-slot scales.

### 132 Carina Helical Dial

[![A brass pointer and blue rotor at a quarter turn](../thumbnails/132.jpg)](../screenshots/132-carina.webp)

**Advanced** · [Model package](../132%20Carina%20Helical%20Dial.maccad)

[Helical joints and travel checks](../../docs/assembly-motion.md#turn-and-lift-the-carina-dial)

| 90° · 3 mm rise | 180° · 6 mm rise |
| --- | --- |
| [A brass pointer and blue rotor at a quarter turn](../screenshots/132-carina.webp) | [A low viewing angle reveals the raised rotor](../screenshots/132-lift.webp) |

Open **Model → Assembly Motion…** and select **Dial lift**. Change the angle from **90° to 180°** and preview. The rotor turns another 90° and rises 3 mm. Select **Adaptive → Check Travel** to see axial offsets along the path.

### 168 Kitalpha Regulator

[![Green enamel ring around five exposed gears with gold indices and a red sweep hand](../thumbnails/168.jpg)](../screenshots/168-kitalpha.webp)

**Advanced** · [Model package](../168%20Kitalpha%20Regulator.maccad)

[Body finishes](../../docs/solid-modeling.md#solid-appearance) · [Photo Studio](../../docs/inspection-and-exchange.md#photo-studio) · [MCP](../../docs/mcp.md#compare-body-finishes)

| Racing Enamel | Anodized Blue |
| --- | --- |
| [Green enamel ring around five exposed gears with gold indices and a red sweep hand](../screenshots/168-kitalpha.webp) | [The same regulator with a blue chapter ring and green bridge inlays](../screenshots/168-kitalpha-blue.webp) |

1. Open a copy and recall **Saved Views → Emerald dial**. Compare the polished gold center wheel with the satin bronze wheels above and below it.
2. Return to the model and select **Chapter ring** in the body list. In **Appearance**, choose **Anodized Blue**. Recall **Emerald dial**. Only the ring beneath the minute marks changes color.
3. Try the **Crown detail** view to see the brushed titanium case and the fluted crown. **Chapter ring** gives a nearly straight-on view of all 60 minute marks.

### 214 Saros Orrery

[![Saros in Photo Studio with a gold Sun, cobalt Earth and pearl Moon over an open brass gear train](../thumbnails/214.jpg)](../screenshots/214-saros-orrery.png)

**Advanced** · [Model package](../214%20Saros%20Orrery.maccad)

[Watch one Earth year in HD](../videos/saros-orbit.mp4) · [Drive the mechanism](../../docs/assembly-motion.md#turn-the-crank-on-saros) · [Control it with MCP](../../docs/mcp.md#turn-the-saros-crank)

[Saros in Photo Studio with a gold Sun, cobalt Earth and pearl Moon over an open brass gear train](../screenshots/214-saros-orrery.png) · [View details](../videos/saros-orbit.mp4)

Open a copy. Choose **Play Drive → Hand Crank** and pick **Time machine** from the camera menu. Rewind, then drag the cyan ring clockwise through **120°**. At **2 s** Earth has traveled a quarter of its orbit and the Moon has circled Earth just over three times. Press **Play** to finish the year in the remaining six seconds.

| [Lunar carriage](../screenshots/214-saros-lunar.webp) | [Clockwork](../screenshots/214-saros-clockwork.webp) | [Suspended](../screenshots/214-saros-suspended.webp) |
| --- | --- | --- |
| [Earth and its moving lunar bridge](../screenshots/214-saros-lunar.webp) | [Pierced crank and the stack of pinions](../screenshots/214-saros-clockwork.webp) | [Exploded view separating the four planet trains](../screenshots/214-saros-suspended.webp) |

Choose **Done**, then recall **Suspended** from **Saved Views** to separate the gear trains. In **Model → Parameters…**, change `earth_spokes` from **8** to **6**, preview and apply. The Earth wheel loses two spokes while its 36 teeth and eight-second year stay the same. Return to **Observatory** for the assembled portrait.

| [Through the shafts](../screenshots/214-saros-section.webp) | [Blueprint cutaway](../screenshots/214-saros-blueprint.png) |
| --- | --- |
| [Front section through the concentric shafts and their pinions](../screenshots/214-saros-section.webp) | [Saros in a split Blueprint view with the central stack exposed](../screenshots/214-saros-blueprint.png) |

To see how the shafts fit together, recall **Anatomy** in Model. Choose **Inspect → Section**, select **XZ** and set the offset to **0 mm**. Keep the positive Y side. For the split view, start from **Time machine**, make the same cut and move the Blueprint divider just left of the Sun.

### 215 Saros Crank

[![Brass crank and red grip on the Saros gear stack](../thumbnails/215.jpg)](../screenshots/215-saros-crank.webp)

**Intermediate** · [Model package](../215%20Saros%20Crank.maccad)

[Smart Joints](../../docs/assembly-motion.md#smart-joints) · [See the joint inspector](../../docs/screenshots/saros-smart-joint.png)

| [At rest](../screenshots/215-saros-crank.webp) | [Quarter turn](../screenshots/215-saros-quarter-turn.webp) |
| --- | --- |
| [Brass crank and red grip on the Saros gear stack](../screenshots/215-saros-crank.webp) | [Crank after a 90 degree swing](../screenshots/215-saros-quarter-turn.webp) |

[The Saros crank swings through 90 degrees and back while the gear stack stays still](../videos/saros-move-joint.gif) · [View details](../screenshots/215-saros-move-joint.webp)

For a hands-on test, choose **Model → Move Joint**, then **View → Swing plane** in the inspector. Drag the ring to **90°** or enter **90** and press Return. Five parts move and the grip sweeps a quarter circle. Try **Cycle** at **0.5×**, then **Pause** to check the stopped position. [Learn how to keep or undo a pose](../../docs/assembly-motion.md#move-a-joint-by-hand). Choose **Cancel** before trying the joint editor below.

Recall **Crank travel**. In **Model → Assembly Motion…**, choose **Crank swing**, change **Angle** from **0°** to **90°** and preview. The handle and all four grip parts swing about the 9 mm bore. The gear stack stays still. Expand **Suggested joints** to see how MacCad found the pivot away from the center of the pierced arm.

[Measure the swept space](../../docs/mcp.md#measure-the-space-a-mechanism-needs) from **−90°** to **90°**. Add **3 mm** on each side. The guard needs about **79.29 mm** along Y. Checking only the two ends would miss **18.36 mm** of swing.

[Saros half turn with intermediate positions and guard dimensions](../screenshots/215-saros-envelope.webp)

### 218 Aurelia Chronograph

[![Aurelia’s engraved brass dial, twin cobalt counters and exposed wheel train](../thumbnails/218.jpg)](../screenshots/218-aurelia.png)

**Advanced** · [Model package](../218%20Aurelia%20Chronograph.maccad)

[Six-second movie](../videos/218-aurelia.mp4) · [Studio comparison](../screenshots/218-aurelia-comparison.webp) · [MCP walkthrough](../../docs/mcp.md#automate-the-aurelia-chronograph)

[Aurelia’s engraved brass dial, twin cobalt counters and exposed wheel train](../screenshots/218-aurelia.png) · [View details](../videos/218-aurelia.mp4)

Recall **Nocturne** and choose **Play Drive**. Watch the red sweep hand make one turn while the balance at six o’clock rocks twelve times. Stop playback, open **Model → Motor Drive…**, select **Balance rim** and change **Cycles** from **12** to **6**. Save the drive and play again. The balance now swings at half speed while the sweep hand takes the same six seconds. The gear ratios and [independent tracks](../../docs/assembly-motion.md#synchronize-independent-tracks) choreograph the motion. Spring forces and escapement impacts are outside the study.

Select **Engrave** at the end of the timeline. Choose **Edit Engraving…**, replace **AURELIA** with **MC-218**, then **Check Fit** and **Engrave**. The [inscription](../../docs/solid-modeling.md#engrave-a-planar-face) changes on the brass plate below the star. In **Photo Studio → Shot List & Compare…**, select **Nocturne** and **Porcelain light** and choose **Compare Two**. Drag the divider across the brushed metal, then [export both shots](../../docs/inspection-and-exchange.md#compare-and-export-studio-shots).

### 220 Saros Contact Stop

[![Saros crank with a slim garnet trip pin in the path of its brass handle](../thumbnails/220.jpg)](../screenshots/220-saros-contact-stop.webp)

**Intermediate** · [Model package](../220%20Saros%20Contact%20Stop.maccad)

[Stop at contact](../../docs/assembly-motion.md#stop-at-contact) · [MCP](../../docs/mcp.md#enforce-contact-stops)

Choose **Model → Move Joint**, turn on **Stop at contact** and enter **180°**. The handle would fit at the endpoint, but it encounters the red pin along the way. Expect a stop at **46.6°** with about **0.009 mm** remaining between **Knurled handle** and **Trip pin**. Drag back to **20°**, then press **Cycle** to meet the pin again. Choose **Cancel** to return to the starting pose.

### 227 Saros Gallery

[![The Saros crank inside a graduated cobalt frame with brass grille bars and red inlays](../thumbnails/227.jpg)](../screenshots/227-saros-gallery.webp)

**Advanced** · [Model package](../227%20Saros%20Gallery.maccad)

[Full-turn motion map](../screenshots/227-saros-motion.webp) · [Check the rails through MCP](../../docs/mcp.md#measure-the-space-a-mechanism-needs) · [Requirements](../requirements/227-saros.json)

Recall **Gallery • Drive** to look through the grille or **Gallery • Crown** to look down on the gears. The frame surrounds the five moving bodies of [Saros Crank](#215-saros-crank). Its 98 mm square opening leaves at least 3 mm between the moving parts and each rail over a full turn.

On a copy, change `clear_opening` from **98 to 96 mm** in **Model → Parameters…**. Both rails extend inward by 1 mm on each side. At **148°** the handle’s knurled edge passes just **2.757 mm** from the upper rail. Undo the change to restore the original gap.

[MacCad’s section through the handle and upper rail at 148 degrees with the narrow gap magnified](../screenshots/227-saros-limit.webp)

[Probe the gear stack](../../docs/mcp.md#look-through-an-assembly) from **Top** at `x = 0.54`, `y = 0.48`. Look for four 4.8 mm pinions separated by 4.2 mm gaps. The bottom pinion sits 3.5 mm above the plinth.

[Mars, Earth, Venus and Mercury pinions measured through Saros Gallery](../screenshots/227-saros-probe.webp)

### 244 Tourbillon

[![Tourbillon in Midnight with a gold cage, blue balance spring, open bridges and ruby pivots](../thumbnails/244.jpg)](../screenshots/244-tourbillon.webp)

**Advanced** · [Model package](../244%20Tourbillon.maccad)

[Watch the ten-second film](../videos/244-tourbillon.mp4) · [Check the motion](../../docs/assembly-motion.md#run-the-tourbillon)

[Tourbillon in Midnight with a gold cage, blue balance spring, open bridges and ruby pivots](../screenshots/244-tourbillon.webp) · [View details](../videos/244-tourbillon.mp4)

Open a copy in MacCad 0.14.0 or later. Recall **Playback** and choose **Motion → Play Drive**. Switch to **Midnight** for a ray-traced still. The carriage makes one turn while the escape pinion spins twice. Look through the wheel from **Dial** or lower the camera with **Flight**. **Openwork** reveals the back.

| Dial | Flight |
| --- | --- |
| [The cage and four driven wheels from above](../screenshots/244-dial.webp) | [Side view of the balance, bridge and twin hands](../screenshots/244-flight.webp) |

**Try a tighter clearance requirement.** In **Motion → Edit Motor Drive → Stages**, choose **Continuous** and watch **Minutes · lancet**. Check **0.03 mm**, then **0.15 mm**. The first clears. The second flags **Hours · roundel** at the start, with **0.07 mm** between them. The hands have a gap even though the larger requirement fails.

### 247 Regent Automatic

[![Regent automatic screw machine with emerald standards, a brass headstock, two camshafts and a linked six-station turret](../thumbnails/247.jpg)](../screenshots/247-regent.png)

**Advanced** · [Model package](../247%20Regent%20Automatic.maccad) · Linked sources [Imperial Turret](machine-tools.md#245-imperial-turret)

[Watch the cycle and cutaway](../videos/247-regent.mp4) · [Inspect the motion](../../docs/assembly-motion.md#run-regent)

[Regent automatic screw machine with emerald standards, a brass headstock, two camshafts and a linked six-station turret](../screenshots/247-regent.png) · [View details](../videos/247-regent.mp4)

Recall **Regent** and choose **Motion → Play Drive**. The four collet fingers open, the bar advances 22 mm, the spindle accelerates and Imperial indexes one station. Watch the cutoff slide, the falling part and the right-hand counter drum at the end.

[Simulate the belt](../../docs/drive-engineering.md#simulate-a-belt-driven-spindle) with **Quill · ground spindle** and a 25 mm pitch radius. Raise pretension from 10 to 25 N. The belt stays taut, and peak bearing A load rises from 13.60 to 31.11 N. [View the graph](../screenshots/247-rotor.png).

Choose **Edit Drive → Simulate**, open **Motor load and requirements**, lower available torque from **1.5** to **0.4 N·m** and press Play. The drive stalls against **0.42 N·m** of load. Restore **1.5** or close without saving. [Explore the linked turret](machine-tools.md#245-imperial-turret).

| Feed from the headstock | Plan view |
| --- | --- |
| [Regent seen from the headstock](../screenshots/247-feed.webp) | [Regent camshafts and slides from above](../screenshots/247-plan.webp) |

### 257 Verona Dial

[![Verona’s raised brass lettering and engraved emerald scale](../thumbnails/257.jpg)](../screenshots/257-verona.webp)

**Intermediate** · [Model package](../257%20Verona%20Dial.maccad)

[Wrap on a cylinder](../../docs/solid-modeling.md#wrap-on-a-cylinder) · [Edit through MCP](../../docs/mcp.md#wrap-on-a-cylinder)

Edit the first of the two **Wrap** features at the end of the history. Switch **Emboss** to **Deboss**, change **Depth** from **0.65** to **0.35 mm**, then choose **Preview** and **Apply**. The letters sink into the brass. The 71 recessed scale marks on the green band stay put.

### 282 Astronomical Regulator

[![Roman numerals around a pierced brass train and lunar dial](../thumbnails/282.jpg)](../screenshots/282-celestial.png)

**Advanced** · [Model package](../282%20Astronomical%20Regulator.maccad)

[Read the dials](../../docs/astronomical-regulator.md) · [Use MCP](../../docs/mcp.md#run-the-astronomical-regulator)

Recall **Celestial**, choose **Run Compound Motion** and watch the red hand tick. Pause and reset. Set **Days** to 59 and then 60 to see February 29 give way to March 1. Choose **Done**. In **Gridiron**, apply **Marine** in Product Configurations. The pendulum bob rises 80 mm and the selected brass parts turn silver.

[Complete regulator in its walnut case](../screenshots/282-regulator.png)

### 295 Breguet Astronomical Clock

[![Walnut and gilt astronomical table clock with an open dial, tourbillon and planetary display](../thumbnails/295.jpg)](../screenshots/295-breguet.webp)

**Advanced** · [Model package](../295%20Breguet%20Astronomical%20Clock.maccad)

[Model lighting](../../docs/inspection-and-exchange.md#light-the-model-as-you-edit)

Open **Saved Views → Chapter**. Return to **Model** and choose **View → Model Lighting → Midnight**. The brass reflects the light and the crystal reveals the gear train. Switch to **Classic** to see the original edges.

Select **Observatoire** in Product Configurations. Look for seven spokes instead of five, a mahogany base and a 22 mm rise in the planetary display. Restore **Versailles**, then choose **Model → Compound Motion…** and press **Play**. Watch the seconds pointer and the small balance at six o’clock. The lunar and planetary motions are illustrative.

**[Live Preview · One part in 955](../../docs/mcp.md#live-preview)** · MacCad 0.32.0

[A numbered pin on the ivory chapter ring](../screenshots/295-live-pointer.png)

Ask your AI to open a copy, recall **Chapter** and highlight **Chapter ring 5**. Choose **Point**, pin the ivory band beneath XII and ask for turned brass in your AI app. Compare **Before** and **After**, accept, then undo. Only the selected band changes. The hands, lettering and other ten chapter rings keep their finishes.

For a design discussion, [circle the moon dial](../screenshots/295-live-area.png) and ask your AI app, “How could we make this easier to read?” Look for **Area only**. No part is selected until you pin one.

[Watch the 18-second film](../videos/295-breguet.mp4) · [Compare three finishes](../../docs/project-engineering.md#compare-design-options) · [Check seven gear pairs](../../docs/assembly-motion.md#check-the-breguet-gear-train)

Choose **File → Export Animation… → Showreel**. Set **Two turns** and **Long holds**. Watch the hands continue to advance while the camera lingers on a detail. To inspect the movement one part at a time, [export an interactive 3D view](../../docs/inspection-and-exchange.md#share-an-interactive-3d-view).

[Chapter in Midnight lighting in the editable viewport](../screenshots/295-midnight.webp)

### 297 Sestante Tuning Dial

[![Sestante tuning dial with a sculpted housing and graduated scale](../thumbnails/297.jpg)](../screenshots/297-sestante.png)

**Advanced** · [Model package](../297%20Sestante%20Tuning%20Dial.maccad)

[Shape the housing and cut the scale](../../docs/industrial-design.md)

Select the final **Wrap** and choose **Edit Feature**. Change **Major every** from **5** to **10**, then preview and apply. The dial keeps all sixty cuts, with six full-length graduations.
