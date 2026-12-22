# Gears and transmissions

[All examples](../README.md) · [Find by task](../by-task.md)

Mesh opposing racks, helical pairs and planetary gear trains.

| Model | Model | Model |
| --- | --- | --- |
| [17 Cyclone Reducer](#17-cyclone-reducer) | [142 Mizar Spur Drive](#142-mizar-spur-drive) | [143 Procyon Satellite Gears](#143-procyon-satellite-gears) |
| [144 Mintaka Opposed Racks](#144-mintaka-opposed-racks) | [157 Ankaa Planetary Drive](#157-ankaa-planetary-drive) | [165 Menkent Twin Pinion](#165-menkent-twin-pinion) |
| [171 Rasalas Rack Slide](#171-rasalas-rack-slide) | [174 Algedi Belt Drive](#174-algedi-belt-drive) | [181 Mirzam Helical Drive](#181-mirzam-helical-drive) |
| [182 Rotanev Herringbone Drive](#182-rotanev-herringbone-drive) | [183 Kochab Rack Drive](#183-kochab-rack-drive) | [195 Dabih Planetary Drive](#195-dabih-planetary-drive) |
| [211 Alphard Keyed Gear](#211-alphard-keyed-gear) | [212 Thuban Hub Drive](#212-thuban-hub-drive) | [213 Denebola Spoked Drive](#213-denebola-spoked-drive) |
| [216 Alhena Gear Cluster](#216-alhena-gear-cluster) | [228 Alrescha Reduction Drive](#228-alrescha-reduction-drive) | [229 Hyperion Planetary Drive](#229-hyperion-planetary-drive) |
| [241 Antikythera Precision Gearbox](#241-antikythera-precision-gearbox) | [242 Lyra Lightweight Reducer](#242-lyra-lightweight-reducer) | [243 Talos Reverted Drive](#243-talos-reverted-drive) |
| [249 Argus Transmissions](#249-argus-transmissions) |

### 17 Cyclone Reducer

[![Cyclone Reducer in MacCad](../thumbnails/17.jpg)](../screenshots/17-cyclone-reducer.webp)

**Advanced** · [Model package](../17%20Cyclone%20Reducer.maccad)

Requires a MacCad build with Exploded View support. Choose **View → Show Exploded View** to see the six saved groups. Open **File → Exploded Assembly Drawing…**, choose **Presentation** or **Engineering**, then choose **Export PDF…**. Section the assembled model through **XZ** at **Y = 0** to see both eccentric races. [Presentation PDF](../drawings/cyclone-presentation.pdf) · [Engineering PDF](../drawings/cyclone-engineering.pdf) · [Four-sheet drawing set](../drawings/cyclone-drawing-set.pdf)

### 142 Mizar Spur Drive

[![Gold pinion and blue wheel on two stepped shafts](../thumbnails/142.jpg)](../screenshots/142-mizar.webp)

**Intermediate** · [Model package](../142%20Mizar%20Spur%20Drive.maccad)

[Build a spur gear](../../docs/solid-modeling.md#build-a-spur-gear) · [MCP](../../docs/mcp.md#create-and-edit-a-spur-gear)

| 8 mm face width | 14 mm face width |
| --- | --- |
| [Gold pinion and blue wheel on two stepped shafts](../screenshots/142-mizar.webp) | [Wider teeth reach up toward the black collars](../screenshots/142-mizar-wide.webp) |

1. Open a copy and edit **Input pinion**. Compare its 20 teeth and 40 mm pitch diameter with the 32 teeth and 64 mm pitch diameter of **Output wheel**.
2. In **Model → Parameters…**, change `face_width` from **8 to 14 mm**. Both gears grow toward the collars. The two rings of counterbored holes follow the top faces.
3. Check the clearance between the gears. The nearest tooth gap stays about **0.069 mm** in this position. The example shows a fixed pose.

### 143 Procyon Satellite Gears

[![Three teal satellite gears around a bronze central gear](../thumbnails/143.jpg)](../screenshots/143-procyon.webp)

**Intermediate** · [Model package](../143%20Procyon%20Satellite%20Gears.maccad)

[Tooth clearance and phase](../../docs/solid-modeling.md#set-tooth-clearance-and-phase) · [MCP](../../docs/mcp.md#fit-two-spur-gears)

| Sun at 0° | Sun at 15° |
| --- | --- |
| [Three teal satellite gears around a bronze central gear](../screenshots/143-procyon.webp) | [Central pockets turn counterclockwise and the three smaller patterns turn clockwise](../screenshots/143-procyon-turned.webp) |

1. Open a copy and look down from **Top**. Find the six pockets in the central gear and the three in each satellite.
2. In **Model → Parameters…**, change `sun_angle` from **0° to 15°** and `flank_trim` from **0.1 to 0.45 mm**. Preview and apply together.
3. The sun advances 15°. Each satellite turns 30° clockwise about its fixed shaft. Check the sun against each satellite. The closest gaps grow from **0.094 to 0.423 mm** in these two poses.

### 144 Mintaka Opposed Racks

[![Gold pinion between two blue racks on a dark carriage](../thumbnails/144.jpg)](../screenshots/144-mintaka.webp)

**Advanced** · [Model package](../144%20Mintaka%20Opposed%20Racks.maccad)

Open [Motor Drive](../../docs/assembly-motion.md#run-a-motor-drive) on a fresh copy and drag to the end. The pinion turns 45° and the racks move **18.85 mm** each in opposite directions.

[Build a gear rack](../../docs/solid-modeling.md#build-a-gear-rack) · [MCP](../../docs/mcp.md#create-and-edit-a-gear-rack)

| Centered | 20 mm stroke |
| --- | --- |
| [Gold pinion between two blue racks on a dark carriage](../screenshots/144-mintaka.webp) | [Front rack extended to the right and rear rack to the left](../screenshots/144-mintaka-extended.webp) |

1. Open a copy and choose **Top**. The two racks start with their ends aligned.
2. In **Model → Parameters…**, change `stroke` from **0 to 20 mm**. The front rack slides 20 mm right. The rear rack slides 20 mm left. The 24-tooth pinion turns about **47.75°** counterclockwise.
3. Try **−20 mm**. The racks trade places along their guides. The pinion clears both racks by about **0.113 mm** in all three positions.

On a fresh copy, [build an open-top case](../../docs/mechanical-design.md#build-the-case-in-maccad). Choose **Motion → Edit Motor Drive → Space**. Measure with a **1 mm** gap, set **Wall** to **4 mm**, then select **Preview Case → Apply Plan**. The case measures **173.363 × 96 × 35 mm**. Leave **Keep fit check** selected to monitor the rack travel after edits.

[Mintaka fitted to a new open-top case](../screenshots/144-mintaka-guard.webp)

### 157 Ankaa Planetary Drive

[![Three silver planets between a copper sun and a blue internally toothed ring](../thumbnails/157.jpg)](../screenshots/157-ankaa.webp)

**Intermediate** · [Model package](../157%20Ankaa%20Planetary%20Drive.maccad)

[Internal ring gear](../../docs/solid-modeling.md#build-an-internal-ring-gear) · [MCP](../../docs/mcp.md#create-an-internal-ring-gear)

| 9 mm rim, sun at 0° | 13 mm rim, sun at 30° |
| --- | --- |
| [Three silver planets between a copper sun and a blue internally toothed ring](../screenshots/157-ankaa.webp) | [The gears turned on fixed axes with extra material outside the ring](../screenshots/157-ankaa-wide.webp) |

1. Open a copy and choose **Top**. The blue ring has 54 teeth. The sun and each of the three planets have 18 teeth.
2. In **Model → Parameters…**, change `sun_angle` from **0° to 30°**. Watch the pockets. Each planet rotates 30° clockwise on its own pin and the ring rotates 10° clockwise. Parameter formulas set the angles with the carrier held still.
3. Change `rim_stock` from **9 mm to 13 mm**. The outside diameter grows from **131 mm to 139 mm**. The 108 mm pitch diameter and all three pin locations stay fixed.

### 165 Menkent Twin Pinion

[![Two gold pinions driving a teal wheel on a bearing bridge](../thumbnails/165.jpg)](../screenshots/165-menkent.webp)

**Intermediate** · [Model package](../165%20Menkent%20Twin%20Pinion.maccad)

[Profile shift](../../docs/solid-modeling.md#shift-an-external-gear-profile) · [MCP](../../docs/mcp.md#shift-a-pinion-profile)

| Opposite shifts of ±0.30 | ±0.45 after a 45° turn |
| --- | --- |
| [Two gold pinions driving a teal wheel on a bearing bridge](../screenshots/165-menkent.webp) | [Top view of both gear meshes with the same shaft spacing](../screenshots/165-menkent-shifted.webp) |

1. On a copy, inspect **Left pinion**. Its 12 teeth have a **24 mm** pitch diameter and a **29.2 mm** tip diameter.
2. In **Model → Parameters…**, change `pinion_shift` from **0.30** to **0.45**. The pinion tips grow to **29.8 mm** and the 36-tooth wheel gets smaller. Each shaft stays **48 mm** from the center.
3. Set `drive_angle` to **45°**. Both pinions turn 45° and the wheel turns 15° the other way. Use **Measure → Interference** between **Center wheel** and each pinion. Expect about **0.047 mm** of clearance at both the starting and final positions.

### 171 Rasalas Rack Slide

[![A bronze pinion driving a titanium rack with a short mounting slot](../thumbnails/171.jpg)](../screenshots/171-rasalas.webp)

**Intermediate** · [Model package](../171%20Rasalas%20Rack%20Slide.maccad)

[Mounting extensions](../../docs/solid-modeling.md#extend-a-gear-rack) · [MCP](../../docs/mcp.md#extend-a-gear-rack)

| 26 mm right extension | 42 mm right extension |
| --- | --- |
| [A bronze pinion driving a titanium rack with a short mounting slot](../screenshots/171-rasalas.webp) | [The right mounting slot grows while the left round hole stays put](../screenshots/171-rasalas-extended.webp) |

1. Open a copy and recall **Rack and pinion**. Find the round hole at the left end and the slot on the right.
2. In **Model → Parameters…**, change `right_pad` from **26 mm** to **42 mm**. The rack and the slot grow 16 mm to the right. The left end stays at **−68.265 mm**. Check **Travel rack** against **Drive pinion** for about **0.075 mm** clearance in both positions.
3. Set `stroke` to **6 mm**. Now both ends move 6 mm to the right, the screw seats follow, and the pinion turns about **14.32°**.

### 174 Algedi Belt Drive

[![A black belt wrapped around a large bronze drive pulley and a smaller titanium pulley](../thumbnails/174.jpg)](../screenshots/174-algedi.webp)

**Advanced** · [Model package](../174%20Algedi%20Belt%20Drive.maccad)

Open [Motor Drive](../../docs/assembly-motion.md#run-a-motor-drive). Select stage 2 and change **Open belt** to **Crossed belt**. The small pulley changes from +37.78 to −37.78 RPM. The belt sketch stays put. If you change either radius below, update the corresponding pitch diameter in the drive.

[Dimensioned Belt Path](../../docs/sketching.md#sketch-a-belt-path) · [MCP](../../docs/mcp.md#sketch-a-belt-path)

| Larger driver | Equal pulleys | Larger follower |
| --- | --- | --- |
| [A black belt wrapped around a large bronze drive pulley and a smaller titanium pulley](../screenshots/174-algedi.webp) | [The two belt runs become parallel at equal radii](../screenshots/174-algedi-equal.webp) | [The longer contact arc moves to the right pulley](../screenshots/174-algedi-reversed.webp) |

1. Open a copy and recall **Belt line**. The bronze pulley has a **34 mm** radius and the titanium pulley an **18 mm** radius. Edit **Belt outline** to see a contact length of **373.829 mm**. Close the sketch.
2. In **Model → Parameters…**, set `spacing` to **116 mm** and choose **Preview → Apply**. The right carriage slides out 12 mm and the contact length increases to **397.573 mm**.
3. Set `driver` to **18 mm**. With equal radii, the straight runs become parallel and each pulley carries half a turn. The contact length is **345.097 mm**.
4. Set `follower` to **30 mm** and `gauge` to **4 mm**. The longer arc moves to the right and the belt thickens outward. Check **Belt** against each pulley for zero gap and zero overlap.

### 181 Mirzam Helical Drive

[![A brass pinion and steel wheel with helical teeth mounted on a cobalt gearbox](../thumbnails/181.jpg)](../screenshots/181-mirzam.webp)

**Intermediate** · [Model package](../181%20Mirzam%20Helical%20Drive.maccad)

[Helical gears](../../docs/solid-modeling.md#mesh-two-helical-gears) · [MCP](../../docs/mcp.md#mesh-two-helical-gears)

| Opposite 20° helices | Straight teeth |
| --- | --- |
| [A brass pinion and steel wheel with helical teeth mounted on a cobalt gearbox](../screenshots/181-mirzam.webp) | [The same two gears with straight teeth and unchanged shaft spacing](../screenshots/181-mirzam-straight.webp) |

1. Open a copy and recall **Gearbox**. The brass **Pinion** has 20 teeth. Its right-hand helix meshes with a left-hand helix on the 30-tooth steel **Wheel**.
2. Check clearance between **Pinion** and **Wheel** in this pose. Expect about **0.124 mm** with zero overlap.
3. In **Model → Parameters…**, change `helix` from **20 deg** to **0 deg** and choose **Preview → Apply**. Both gears straighten. Their centers stay **50 mm** apart and clearance in this pose becomes about **0.132 mm**.

### 182 Rotanev Herringbone Drive

[![Brass herringbone wheel meshing with two steel pinions on a garnet base](../thumbnails/182.jpg)](../screenshots/182-rotanev.webp)

**Advanced** · [Model package](../182%20Rotanev%20Herringbone%20Drive.maccad)

[Herringbone gears](../../docs/solid-modeling.md#make-a-herringbone-gear) · [MCP](../../docs/mcp.md#make-a-herringbone-gear)

| First half at +28° on the center wheel | First half at −28° |
| --- | --- |
| [Brass herringbone wheel meshing with two steel pinions on a garnet base](../screenshots/182-rotanev.webp) | [All three chevrons reversed while their end faces stay aligned](../screenshots/182-rotanev-reverse.webp) |

1. Open a copy and recall **Chevron**. Look at the front of **Center**, the brass 24-tooth wheel. Each tooth changes direction halfway across its **26 mm** width.
2. Open **Model → Parameters…**. Change `helix` from **28 deg** to **−28 deg** and choose **Preview → Apply**. The two 18-tooth steel pinions reverse along with the wheel. The top and bottom of each tooth stay put.
3. Measure clearance between **Center** and **West**. In both saved and reversed positions, expect approximately **0.118 mm** with zero overlap.

### 183 Kochab Rack Drive

[![Two steel pinions engaging a brass herringbone rack on a cobalt base](../thumbnails/183.jpg)](../screenshots/183-kochab.webp)

**Advanced** · [Model package](../183%20Kochab%20Rack%20Drive.maccad)

[Helical racks](../../docs/solid-modeling.md#mesh-a-helical-rack) · [MCP](../../docs/mcp.md#mesh-a-helical-rack)

| 24° herringbone | Straight teeth |
| --- | --- |
| [Two steel pinions engaging a brass herringbone rack on a cobalt base](../screenshots/183-kochab.webp) | [The same mechanism with a shorter brass backing and straight teeth](../screenshots/183-kochab-straight.webp) |

1. Open a copy and recall **Chevron**. Follow a tooth across the brass **Rack**. It shifts **4.452 mm** along +X at mid-width and returns to its starting position.
2. In **Model → Parameters…**, change `helix` from **24 deg** to **0 deg** and choose **Preview → Apply**. The rack and both pinions straighten together. Recall **Front guides** to see where the right end of the backing retracts by **4.452 mm**.
3. Measure clearance between **Rack** and either **West** or **East**. Expect **0.121 mm** at 24° and **0.132 mm** at 0°, with zero overlap in both positions.

### 195 Dabih Planetary Drive

[![Dabih with a blue herringbone ring, brass sun and three steel planets](../thumbnails/195.jpg)](../screenshots/195-dabih.webp)

**Intermediate** · [Model package](../195%20Dabih%20Planetary%20Drive.maccad)

[Helical ring gear](../../docs/solid-modeling.md#build-a-helical-ring-gear) · [MCP](../../docs/mcp.md#build-a-helical-ring-gear)

| +25° on the ring | −25° on the ring |
| --- | --- |
| [The brass sun and blue ring turn opposite ways at the middle](../screenshots/195-dabih-25.webp) | [The same teeth reverse their lean while the end faces stay aligned](../screenshots/195-dabih-reverse.webp) |

Open a copy and recall **Teeth**. In **Model → Parameters…**, change `helix` from **25°** to **−25°**, then **Preview** and **Apply**. Follow one blue tooth halfway down the inside wall. Its bend reverses, while its ends stay put. Check **Ring** against **Planet** for about **0.116 mm** clearance in either pose. Recall **Drive** for the full assembly.

## Keyed drives

### 211 Alphard Keyed Gear

[![Turned brass herringbone gear with a straight keyway in its central bore](../thumbnails/211.jpg)](../screenshots/211-alphard-keyed-gear.webp)

**Intermediate** · [Model package](../211%20Alphard%20Keyed%20Gear.maccad)

[Cut a bore keyway](../../docs/solid-modeling.md#cut-a-bore-keyway) · [Build the blank with MCP](../../docs/mcp.md#cut-a-bore-keyway)

Use MacCad 0.8.0 or later for examples 211–213. Recall **Keyway**. In **Model → Parameters…**, change `key_angle` from **55 deg** to **145 deg**, then preview and apply. The slot rotates a quarter turn while the teeth and balancing holes stay put. Increase `key_depth` from **3 mm** to **4 mm** to cut another 108 mm³ from the hub. Recall **Tooth detail** to inspect the change of helix direction.

### 212 Thuban Hub Drive

[![Thuban’s steel helical pinion with a raised keyed hub beside the brass driven wheel](../thumbnails/212.jpg)](../screenshots/212-thuban-hub-drive.webp)

**Intermediate** · [Model package](../212%20Thuban%20Hub%20Drive.maccad)

[Extend a gear hub](../../docs/solid-modeling.md#extend-a-gear-hub) · [Build the pinion blank with MCP](../../docs/mcp.md#extend-a-gear-hub)

Open the drive and recall **Hub shoulders**. In **Model → Parameters…**, change `reach` from **12 mm** to **6 mm**, then preview and apply. The steel hub now stands level with the brass hub. Set `back` from **3 mm** to **0 mm** to make the pinion flush underneath. Its overall width drops from the original 31 mm to 22 mm while the teeth remain 16 mm wide. Recall **Raised pinion** to see the keyways.

### 213 Denebola Spoked Drive

[![Denebola’s six-spoke brass wheel between a turned steel pinion and a cobalt output gear](../thumbnails/213.jpg)](../screenshots/213-denebola-spoked-drive.webp)

**Intermediate** · [Model package](../213%20Denebola%20Spoked%20Drive.maccad)

[Make a spoked gear](../../docs/solid-modeling.md#make-a-spoked-gear) · [Build the center wheel with MCP](../../docs/mcp.md#make-a-spoked-gear)

Open the drive and recall **Open web**. [Compare six and eight spokes](../../docs/solid-modeling.md#compare-six-and-eight-spokes) in **Edit Gear**, then choose **Cancel** to preserve the formula.

In **Model → Parameters…**, change `arms` from **6** to **8**, then preview and apply. Only the brass wheel gains two spokes. Change `clocking` from **18 deg** to **40.5 deg** to move a spoke into the middle of the previous opening. Watch the keyway and the teeth as you apply the change. Both stay in place.

**Compare four wheels at once.** Recall **Open web** on a fresh copy and [ask MCP for a Studio comparison](../../docs/mcp.md#compare-designs-in-photo-studio). Try `arms` values 4, 8 and 10 alongside the original six. Check that the four-spoke version ranks first for minimum volume and that the two outer gears stay put.

[Denebola Study showing the same drive with four different brass wheels](../screenshots/213-denebola-study.webp)

**Point at the part.** [Pick from a top view with MCP](../../docs/mcp.md#pick-a-face-from-a-picture) and measure the face under marker 2. Look for **293.926 mm²** on the brass center wheel. Use marker 3 to select the output bore edge.

[Three native visual picks on Denebola’s input, hub and output bore](../screenshots/213-denebola-picks.webp)

### 216 Alhena Gear Cluster

[![Alhena with a 28-tooth output wheel](../thumbnails/216.jpg)](../screenshots/216-alhena.webp)

**Intermediate** · [Model package](../216%20Alhena%20Gear%20Cluster.maccad)

[Gear Mesh](../../docs/assembly-motion.md#smart-joints)

| [28 teeth](../screenshots/216-alhena.webp) | [34 teeth](../screenshots/216-alhena-34.webp) |
| --- | --- |
| [Alhena with a 28-tooth output wheel](../screenshots/216-alhena.webp) | [The enlarged output wheel moves out to maintain pitch contact](../screenshots/216-alhena-34.webp) |

Recall **Pitch circles**. In **Model → Parameters…**, change `output_teeth` from **28** to **34** and apply. The output wheel moves 6 mm farther from the central wheel, increasing center distance from **72 to 78 mm**. MacCad turns the teeth into the new gaps. Recall **Tooth contact** for a closer look.

### 228 Alrescha Reduction Drive

[![Two stacked gear pairs, ruby caps and a cobalt perimeter on Alrescha](../thumbnails/228.jpg)](../screenshots/228-alrescha.webp)

**Advanced** · [Model package](../228%20Alrescha%20Reduction%20Drive.maccad)

[Watch the six-second movie](../videos/228-alrescha.mp4) · [Build the gear train through MCP](../../docs/mcp.md#design-a-gear-train-from-a-ratio)

Recall **Reduction** and choose **Play Drive**. The input makes **six turns** in six seconds. The steel wheel and its pinion turn twice in reverse. The brass output wheel turns once in the input direction. Recall **Stack** to see the two levels.

On a copy, change `arms` from **6 to 9** in **Model → Parameters…**. Only the brass output wheel gains spokes. Its volume grows from **15,815 to 17,316 mm³**. Both meshes retain their **54 mm** centers and the drive keeps its **6:1** reduction.

[The brass output wheel after increasing its spoke count to nine](../screenshots/228-alrescha-nine.webp)

[Check the moving gear teeth](../../docs/mcp.md#check-a-running-gear-mesh) with the [two gear checks](../requirements/228-alrescha.json). The output pair has about **0.07047 mm** of clearance. For a [tolerance study](../../docs/mcp.md#choose-a-tooth-thickness-that-survives-variation), try `pinion_trim` at **0.080 mm** with the [trim requirement](../requirements/228-alrescha-trim.json). The nominal size passes, but the high corner exceeds the allowed gap. **0.070 mm** passes all sampled positions at both limits.

[Alrescha output gears and the measured gap between two teeth at 39.375 degrees of input rotation](../screenshots/228-alrescha-clearance.webp)

### 229 Hyperion Planetary Drive

[![Five brass planets orbiting Hyperion’s silver sun inside a blue chapter ring](../thumbnails/229.jpg)](../screenshots/229-hyperion.png)

**Advanced** · [Model package](../229%20Hyperion%20Planetary%20Drive.maccad)

[Six-second movie](../videos/229-hyperion.mp4) · [Motor controls](../../docs/assembly-motion.md#drive-a-planet-carrier) · [Build through MCP](../../docs/mcp.md#design-a-planetary-reducer) · [Trace one planet](../../docs/mechanical-design.md#plot-the-path-of-a-planet-gear)

[Five brass planets orbiting Hyperion’s silver sun inside a blue chapter ring](../screenshots/229-hyperion.png) · [View details](../videos/229-hyperion.mp4)

Try [Export Animation](../../docs/assembly-motion.md#export-a-movie) from Gallery in the isometric view. Choose **Section sweep** to see the rotating teeth cut in gold, then **Cinematic orbit** to watch the reflections move across the rim.

Open a copy, recall **Orbit** and choose **Play Drive**. Watch a white dot on a brass gear. Each planet spins twice backwards as the carrier makes one forward turn. The outer ring stays still.

Choose **Edit Drive** and change **RPM** from **40** to **20**. The four input turns take **12 seconds**. At 25% the first planet has moved a quarter of the way around the dial and turned half a revolution backwards. Set **−40 RPM** to reverse the whole train.

Choose **Motion → Edit Motor Drive → Clearance**. The saved [planet-to-plate check](../../docs/mcp.md#check-clearance-between-motor-positions) shows a fixed **4 mm** separation along Z. The first planet stays above the plate even as it orbits and spins. Change **Min mm** from **3.9** to **4.1** and choose **Check Full Drive**. The two measured positions both miss the new minimum.

[See the native clearance inspector](../../docs/screenshots/hyperion-plate-gap.png) · [Add a second check for the planet carrier](../../docs/assembly-motion.md#keep-more-than-one-drive-check)

Run the [two tooth checks](../requirements/229-hyperion.json) through MCP. Each checks five positions on one pitch of the first planet, first against the sun and then against the ring. Both smallest sampled gaps are about **0.094 mm**.

### 241 Antikythera Precision Gearbox

[![Cobalt and brass Antikythera gearbox with three silver helical planets visible under the inspection glass](../thumbnails/241.jpg)](../screenshots/241-antikythera.webp)

**Advanced** · [Model package](../241%20Antikythera%20Precision%20Gearbox.maccad)

[Watch one output revolution](../videos/241-antikythera.mp4) · [Cinematic cutaway](../videos/241-antikythera-cutaway.mp4) · [Motion checks](../studies/241-antikythera-motion.json) · [Six-sheet assembly drawing](../drawings/241-antikythera-assembly.pdf) · [Exploded presentation](../drawings/241-antikythera-presentation.pdf) · [Patent figure](../drawings/241-antikythera-figure.pdf)

[Cobalt and brass Antikythera gearbox with three silver helical planets visible under the inspection glass](../screenshots/241-antikythera.webp) · [View details](../videos/241-antikythera.mp4)

[Try the patina finish](../../docs/solid-modeling.md#custom-surface-textures). On a copy, select **Windowed barrel · oil galleries**, set **Custom Finish → Surface** to **Oxidized** and raise grain size to **3.5×**. Watch the oxide patches widen while the machined edge stays sharp.

[Native Gallery render of Antikythera with an oxidized copper barrel and a teal anodized bezel](../screenshots/241-patina.webp)

**Two stages, four ratios.** The [compound search](../../docs/mcp.md#generate-a-two-stage-helical-reducer) selected 18/15/48 and 22/14/50 teeth for a 12:1 drive. Follow the input quill through the window to the first sun. The first carrier drives the second sun through the intermediate sleeve. The 75 editable bodies include oil passages, two sets of rollers, a clutch collar and removable covers.

On a copy, choose **Motion → Edit Motor Drive**. Select **Output Carrier**, then change **Link** from **Planet carrier** to **Carrier · Direct drive**. At 90 rpm input, the output changes from **7.5** to **24.55 rpm**. Lock the input carrier too for **90 rpm**. Restore both to **Planet carrier** before playing the original eight-second cycle. [See the four settings](../../docs/assembly-motion.md#shift-a-planetary-drive).

Choose **Model → Design Checks** to inspect the assembled position. For the movie, choose Gallery and use [Cinematic cutaway](../../docs/assembly-motion.md#export-a-movie). The four clutch settings each passed 60 sampled positions across one output revolution. Intermediate positions remain unverified. This is a kinematic concept model. The clutch states assume perfect engagement. The assembly drawing illustrates the design and omits machining tolerances, preload and lubrication specifications.

### 242 Lyra Lightweight Reducer

[![Lyra’s helical sun and three planets inside the brass ring](../thumbnails/242.jpg)](../screenshots/242-lyra.webp)

**Advanced** · [Model package](../242%20Lyra%20Lightweight%20Reducer.maccad)

[Three-sheet assembly drawing](../drawings/242-lyra.pdf) · [Generate the alternatives](../../docs/mcp.md#rank-a-gearbox-by-weight)

[Lyra’s helical sun and three planets inside the brass ring](../screenshots/242-lyra.webp) · [View details](../drawings/242-lyra.pdf)

Lyra is the lightest of three generated 12∶1 gear sets. Its 12 parts weigh an estimated **383.2 g** using the assigned densities. The comparison covers gears and carriers. The housing, pins, shafts and bearings are separate design work.

On a copy choose **Motion → Edit Motor Drive**. Lower the input from 90 to **60 rpm**. The output carrier now turns at **5 rpm**, completing one revolution in **12 seconds**. Choose **Model → Design Checks** to run the fit, package and mass checks.

### 243 Talos Reverted Drive

[![Talos with two brass wheels and steel pinions on parallel axes](../thumbnails/243.jpg)](../screenshots/243-talos.webp)

**Advanced** · [Model package](../243%20Talos%20Reverted%20Drive.maccad)

[Assembly drawing](../drawings/243-talos.pdf) · [Generate this design](../../docs/mcp.md#rank-a-gearbox-by-weight)

[Talos with two brass wheels and steel pinions on parallel axes](../screenshots/243-talos.webp) · [View details](../drawings/243-talos.pdf)

A two-pattern limit produces two identical 18/54 stages. The steel pinions and brass wheels weigh an estimated **657.2 g** after cutting, down from **725.6 g** of annular blanks. Shafts and bearings are outside the study.

On a copy choose **Motion → Edit Motor Drive** and reduce input from 90 to **45 rpm**. The output on the original axis now turns at **5 rpm** in the input direction. One output revolution takes **12 seconds**. Choose **Model → Design Checks** to verify package size, mass and the six assembled pairs.

### 249 Argus Transmissions

[![Bevel gears, belt, chain, joints and take-up bracket](../thumbnails/249.jpg)](../screenshots/249-argus.webp)

**Advanced** · [Model package](../249%20Argus%20Transmissions.maccad)

[Insert a mechanism](../../docs/mechanical-design.md#insert-a-mechanism)

Recall **On the bench**. Change `takeup_position` from **32** to **42 mm** in **Model → Parameters…**. The brass idler and axle slide 10 mm toward the end of the blue slot.
