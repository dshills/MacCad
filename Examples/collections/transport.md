# Road, sea and air

[All examples](../README.md) · [Find by task](../by-task.md)

Fold a drone, load a suspension and explore a mahogany runabout.

| Model | Model | Model |
| --- | --- | --- |
| [169 Merak Fairing](#169-merak-fairing) | [184 Matar Intake](#184-matar-intake) | [254 Zephyr Canopy](#254-zephyr-canopy) |
| [259 Savona Intercooler](#259-savona-intercooler) | [264 Monza Aerofoil](#264-monza-aerofoil) | [268 Scirocco Vector Nozzle](#268-scirocco-vector-nozzle) |
| [269 Imola Front Wing](#269-imola-front-wing) | [270 Ascari Front Suspension](#270-ascari-front-suspension) | [272 Mugello Rear Wing](#272-mugello-rear-wing) |
| [273 Maranello Grand Prix](#273-maranello-grand-prix) | [274 Lesmo Aero Cascade](#274-lesmo-aero-cascade) | [275 Nautilus Azimuth Thruster](#275-nautilus-azimuth-thruster) |
| [276 Leonardo Ornithopter](#276-leonardo-ornithopter) | [278 Portofino Runabout](#278-portofino-runabout) | [279 Seabird Canopy](#279-seabird-canopy) |
| [280 Levante Propeller](#280-levante-propeller) | [281 Brezza Fairing](#281-brezza-fairing) | [285 Rivoli Tachometer](#285-rivoli-tachometer) |
| [290 Lucca Oil Sump](#290-lucca-oil-sump) | [338 Falco](#338-falco) | [355 Falco Pro](#355-falco-pro) |
| [357 Falco Pro II](#357-falco-pro-ii) | [366 Tempesta](#366-tempesta) | |

### 169 Merak Fairing

[![Red intake fairing with metal vanes and a dark mounting flange](../thumbnails/169.jpg)](../screenshots/169-merak.webp)

**Intermediate** · [Model package](../169%20Merak%20Fairing.maccad)

[Zebra Stripes](../../docs/inspection-and-exchange.md#inspect-zebra-stripes) · [Paired guide curves](../../docs/solid-modeling.md#shape-a-rounded-duct-with-two-guides) · [MCP](../../docs/mcp.md#inspect-zebra-stripes)

| Candy red | Inspect crown · 45° | Horizontal bands · 0° |
| --- | --- | --- |
| [Red intake fairing with metal vanes and a dark mounting flange](../screenshots/169-merak.webp) | [Reflected bands following the crown of the fairing](../screenshots/169-merak-stripes.webp) | [The same surface with the reflected bands rotated to zero degrees](../screenshots/169-merak-horizontal.webp) |

1. Open a copy and recall **Saved Views → Candy red**. Two spline guides shape the 2.3 mm wall between the front and rear openings.
2. Recall **Inspect crown**. Follow one of the 24 bands over the curved shoulder. Compare its path with the abrupt change where the separate mounting flange begins.
3. In Photo Studio, change **Stripe Angle** from **45°** to **0°**. A broad light region appears across the crown. Choose **Normal** to return to the red finish with the same framing.

**Try [clearcoat paint](../../docs/solid-modeling.md#solid-appearance).** Select **Fairing** and change **Appearance** to **Cobalt Metallic**. Recall **Candy red** to reuse its camera. In Photo Studio choose **Preset → Gallery**, turn on ray tracing and set **Light Rotation** to **−40°**. Choose **Wide** for **Softbox Shape**, **95%** for **Softbox Size** and **45°** for **Softbox Lift**. Look for a broad reflection across the crown and a narrow streak along the shoulder. Change the finish to **Pearl White** to see the warm face shift toward blue at grazing angles.

[Merak in Cobalt Metallic reflecting a wide softbox above the intake](../screenshots/169-merak-cobalt.webp)

### 184 Matar Intake

[![Seven aluminum intakes with hexagonal brass rims and circular throats](../thumbnails/184.jpg)](../screenshots/184-matar.webp)

**Advanced** · [Model package](../184%20Matar%20Intake.maccad)

[Loft from a polygon to a circle](../../docs/solid-modeling.md#loft-from-a-polygon-to-a-circle) · [MCP](../../docs/mcp.md#loft-from-a-polygon-to-a-circle)

| 1.5 mm walls | 3 mm walls |
| --- | --- |
| [Seven aluminum intakes with hexagonal brass rims and circular throats](../screenshots/184-matar.webp) | [Thicker walls and narrower openings on both rows of intakes](../screenshots/184-matar-thick.webp) |

1. Open a copy and recall **Intake**. Each horn starts with two circles and ends in an offset hexagon. The brass lip follows the inside flats.
2. Choose **Model → Parameters…**, change `wall` from **1.5 mm** to **3 mm**, then **Preview → Apply**. The seven openings narrow from **40 mm** to **37 mm** across the flats. The outside stays fixed.
3. In **Section**, cut across the necks at **Z = 16 mm**. The round openings shrink from **21 mm** to **18 mm** in diameter.

### 254 Zephyr Canopy

[![Cobalt canopy with a gold lining and four pinstripes](../thumbnails/254.jpg)](../screenshots/254-zephyr.png)

**Advanced** · [Model package](../254%20Zephyr%20Canopy.maccad)

[Sculpt a panel](../../docs/solid-modeling.md#sculpt-a-panel-from-boundary-curves) · [Build through MCP](../../docs/mcp.md#surface-design-through-mcp)

Edit the first Surface. Change the U start from **0.04** to **−0.04** and preview. The blue skin extends **13.44 mm** to the left while the gold lining stays fixed.

### 259 Savona Intercooler

[![Two serpentine tubes passing through the bored fins of a blue intercooler](../thumbnails/259.jpg)](../screenshots/259-savona.webp)

**Advanced** · [Model package](../259%20Savona%20Intercooler.maccad)

[Dimension a tube route](../../docs/sketching.md#dimension-a-tube-route) · [Read a bend schedule through MCP](../../docs/mcp.md#inspect-a-bent-tube)

Recall **Bends**, then return to Model. In History edit **Primary route**. Pick station 2, change its bend radius from **11** to **13 mm** and expand **Bend schedule**. The centerline shortens from **965.673** to **964.814 mm**. Apply. Only the copper inlet turn changes. The gold secondary loop stays closed.

### 264 Monza Aerofoil

[![Three sculpted foils on the Monza wing](../thumbnails/264.jpg)](../screenshots/264-monza.webp)

**Advanced** · [Model package](../264%20Monza%20Aerofoil.maccad)

[Surface map](../screenshots/264-map.png) · [Move a pole](../../docs/solid-modeling.md#shape-a-freeform-wing) · [Sculpt and inspect](../../docs/solid-modeling.md#sculpt-a-surface-and-inspect-its-bends) · [Run with MCP](../../docs/mcp.md#sculpt-and-scan-a-panel-through-mcp)

Recall **Monza** on a copy and return to Model. Edit the first **Surface**, choose **Map & Sculpt** and set **U 0.24**, **V 0.46**, **Lift −6 mm** and **Spread 11, 10 mm**. Lock **Tangent** and enable only **Mirror U**. Click **Sculpt**, then **Preview** and **Apply**. The two shoulders of the main plane drop by 6 mm. Its mounting edges and their slopes stay fixed.

### 268 Scirocco Vector Nozzle

[![Sixteen cubic petals and hollow cooling ducts on the Scirocco nozzle](../thumbnails/268.jpg)](../screenshots/268-scirocco.webp)

**Advanced** · [Model package](../268%20Scirocco%20Vector%20Nozzle.maccad)

[Intake view](../screenshots/268-intake.webp) · [Shape a petal](../../docs/solid-modeling.md#shape-a-nozzle-with-cubic-spans) · [Adjust the jacket](../../docs/solid-modeling.md#flatten-and-shift-a-duct) · [Run with MCP](../../docs/mcp.md#control-a-cubic-loft-and-swept-duct)

Recall **Scirocco** and return to Model. Edit **Petal 01** and increase **Start normal** from **0.48** to **0.94**. Its skirt stays straighter near the flange. Now edit **Jacket 01**. Under **Section height and offset**, change the independent end height scale from **1.14** to **1.9**. The duct outlet grows from **3.42 to 5.70 mm** high without growing wider. Preview and apply each change on a copy.

### 269 Imola Front Wing

[![Imola No. 27 with four swept elements, vented endplates and silver flap stays](../thumbnails/269.jpg)](../screenshots/269-imola.webp)

**Advanced** · [Model package](../269%20Imola%20Front%20Wing.maccad)

[Grid](../screenshots/269-grid.webp) · [Apex](../screenshots/269-apex.webp) · [Freeform cage](../screenshots/269-freeform.png) · [Flap stay](../screenshots/269-constraints.png) · [Run with MCP](../../docs/mcp.md#solve-and-release-a-flap-stay)

Recall **Imola** on a copy and return to Model. In History, edit the first **Surface**. In [Freeform](../../docs/solid-modeling.md#shape-a-freeform-wing), reduce **Sweep** from **32 to 22 mm** and apply. Both tips shift 10 mm along the chord. The center stays put and the gold leading edge follows the panel.

Edit **Stay 01**. In [Constraints](../../docs/sketching.md#solve-a-3d-sketch), change **#1 Distance** from **18 to 20 mm**. Both chords lengthen together. The middle station rises about 2 mm while the two ends remain pinned to separate elements.

## Engineering in motion

### 270 Ascari Front Suspension

[![No. 27 on slicks with outboard brakes, carbon wishbones and inboard dampers](../thumbnails/270.jpg)](../screenshots/270-ascari.webp)

**Advanced** · [Model package](../270%20Ascari%20Front%20Suspension.maccad)

[Chicane](../screenshots/270-chicane.webp) · [Parabolica](../screenshots/270-parabolica.webp) · [Paddock exploded](../screenshots/270-paddock.webp) · [Compare setups with MCP](../../docs/mcp.md#study-bump-steer-through-mcp)

Recall **Ascari** on a copy, then return to Model. Choose **Model → Suspension Study**. Press **Cycle** and watch the two red springs move in opposite directions. Pause and reset. With **Rack** at zero, drag the [travel graph](../../docs/assembly-motion.md#measure-bump-steer-on-ascari) to **+25 mm**. Both dampers compress about **14.46 mm**. In **Search**, compare 49 positions. The first candidate reduces peak toe change from **0.191°** to **0.069°** over those samples.

For a closer look at the [carbon weave](../../docs/solid-modeling.md#finish-the-ascari-chassis), recall **Chicane**. **Parabolica** looks down on the steering linkage. **Paddock** separates the slicks, wheels, calipers and wing.

### 272 Mugello Rear Wing

[![Mugello's red return flap above a carbon wing with vented endplates](../thumbnails/272.jpg)](../screenshots/272-mugello.webp)

**Advanced** · [Model package](../272%20Mugello%20Rear%20Wing.maccad)

[Podium](../screenshots/272-podium.webp) · [Zebra reflections](../screenshots/272-zebra.png) · [Run with MCP](../../docs/mcp.md#inspect-and-adjust-mugello)

Recall **Mugello** on a copy and return to Model. In History, edit **Overhanging flap**. In [Freeform](../../docs/solid-modeling.md#shape-an-overhanging-wing), select column **2**, row **3**. Turn on **Zebra** and set **Z** to **174 mm** and **Weight** to **1.25**. The stripes bend toward that pole. Preview and apply. The center of the flap rises about **2.59 mm**. The decorative bands are separate bodies.

### 273 Maranello Grand Prix

[![Maranello No. 27 in red, black and gold with a carbon halo, undercut sidepods and swept front wing](../thumbnails/273.jpg)](../screenshots/273-maranello.webp)

**Advanced** · [Model package](../273%20Maranello%20Grand%20Prix.maccad)

[Scuderia overhead](../screenshots/273-scuderia.webp) · [Rettifilo profile](../screenshots/273-rettifilo.webp) · [Monza rear](../screenshots/273-monza.webp) · [Officina exploded](../screenshots/273-officina.webp) · [Run the study with MCP](../../docs/mcp.md#optimize-maranello-under-load)

Recall **Maranello** on a copy, then **Officina** to lift the bodywork away from the floor. Return to Model. In **Model → Suspension Study**, center the rack and set both front wheels to **+25 mm**. The [front roll center](../../docs/assembly-motion.md#read-roll-center-wheel-rate-and-anti-dive) drops to about **38 mm** above the tire patches. Try the [continuous clearance check](../../docs/assembly-motion.md#check-the-gap-between-suspension-poses) between the right slick and the front wing. The rear suspension is fixed in this study.

Reset and close the study. In **Model → Structural Study**, filter for **spar** and choose **DRS spar**. [Clamp the low X end](../../docs/inspection-and-exchange.md#solve-a-static-load) and load the other end downward with **500 N** at **24 divisions**. Double the load to see tip displacement rise from **0.347 to 0.694 mm**. Then [compare 25 sizes](../../docs/inspection-and-exchange.md#optimize-the-drs-spar) under two loads and preview a lighter spar.

### 274 Lesmo Aero Cascade

[![Lesmo's three trimmed blades, gold edging and vented endplates](../thumbnails/274.jpg)](../screenshots/274-lesmo.webp)

**Advanced** · [Model package](../274%20Lesmo%20Aero%20Cascade.maccad)

[Cascade close-up](../screenshots/274-cascade.webp) · [Try the operations through MCP](../../docs/solid-modeling.md#repeat-in-mcp)

Recall **Cascade** on a copy. In Model, edit **Blade 1** in History. Under **Freeform → Kept region**, move the probe to **U 0.50, V 0.05** and choose **Keep at probe → Preview**. The blade switches to the [opposite side of the intersection](../../docs/solid-modeling.md#trim-a-blade-at-an-intersection), reducing volume from about **22,652 to 10,082 mm³**. Cancel, then try [blending two different rims](../../docs/solid-modeling.md#blend-across-different-axes) on the splitter.

### 275 Nautilus Azimuth Thruster

[![Nautilus with a five-blade bronze propeller, split navy gearbox and copper oil lines](../thumbnails/275.jpg)](../screenshots/275-nautilus.png)

**Advanced** · [Model package](../275%20Nautilus%20Azimuth%20Thruster.maccad)

[Propeller](../screenshots/275-propeller.png) · [Spiral pair](../screenshots/275-spiral.png) · [Planetary stage](../screenshots/275-planetary.png) · [Drive study](../../docs/drive-engineering.md) · [Precision inspection](../../docs/precision-inspection.md)

Choose **Run Compound Motion**. Set **Speed** to **6 rpm**, **Steer** to **90°** and **Pitch** to **−45°**. The lower pod swings around the vertical shaft while all five blades twist together. Pause, drag **Drive**, then choose **Done**. Recall **Sun gear** in Studio to see the four planets beneath the lifted crown.

Choose **Model → Drive Engineering…** and increase pair preload from **250 N** to **1,000 N**. The lighter bearing regains about **262 N** of axial contact. In **Model → Precision Inspection…**, check **Hub race 3**, then compare indexed and tilted cutter access to **Blade 1 · swept foil**. [Repeat through MCP](../../docs/nautilus.md).

### 276 Leonardo Ornithopter

[![Leonardo’s cambered linen wings, timber frame and exposed brass flywheel](../thumbnails/276.jpg)](../screenshots/276-leonardo.png)

**Advanced** · [Model package](../276%20Leonardo%20Ornithopter.maccad)

[Fly the mechanism](../../docs/leonardo.md) · [Linkage studies](../../docs/linkage-studies.md) · [Frames](../../docs/skeleton-frames.md) · [Flexible components](../../docs/flexible-components.md)

Recall **Pilot** to see the cradle and hand controls. In **Pedals**, choose **Run Linkage**. The level treadles make three turns per wingbeat. Pause and scrub to **180°**. The rudder turns 8°, the crosshead drops 52 mm, both wrists fold and the return springs extend. In **Results**, compare **90°** and **270°**. The crosshead returns to the same height, but the two outer wings turn **25°** on the upstroke. Choose **Done**. On a copy, change **wing_span** from **1360 to 1440 mm**. Both tips move out by 40 mm and the linen follows the longer frame. Recall **Planform** to compare the outline.

### 278 Portofino Runabout

[![Portofino in Studio with a polished mahogany deck, cream seats and exposed V12](../thumbnails/278.jpg)](../screenshots/278-portofino.png)

**Advanced** · [Model package](../278%20Portofino%20Runabout.maccad)

[Shape the deck](../../docs/portofino.md)

Open a copy. In **Model → Shape Study…** choose **Foredeck crown**, use **Z** with **4 mm** travel and choose **Find shapes**. Compare the first result in **XZ** and apply. In **Model → Parameters…**, change **beam** from **540 to 580 mm**. The deck, hull and windscreen widen together. The instrument diameters stay fixed. Recall **Boatyard** to see the frames.

### 279 Seabird Canopy

[![Seabird’s matched panels and brass rails](../thumbnails/279.jpg)](../screenshots/279-seabird.png)

**Advanced** · [Model package](../279%20Seabird%20Canopy.maccad)

[Match a rim](../../docs/professional-surfaces.md)

On a copy, edit **West sail** in History. Choose column **4**, row **2** and raise Z from **79** to **82 mm**. Preview and apply. Open **East sail** and inspect column **1**, row **2**. It follows to **82 mm** and two neighboring rows bend to preserve G2 curvature. The brass rails are fixed references.

On another copy, [add a sheet linked to both outer bows](../../docs/professional-surfaces.md#add-a-liner-under-seabird). Raise row 2 at each linked rim from 36 to 38 mm. Both edges of the liner follow.

[Silver liner under Seabird](../../docs/screenshots/seabird-liner.png) · [View details](../../docs/professional-surfaces.md#add-a-liner-under-seabird)

### 280 Levante Propeller

[![Bronze propeller with twin sculpted blades and a turned hub](../thumbnails/280.jpg)](../screenshots/280-levante.png)

**Advanced** · [Model package](../280%20Levante%20Propeller.maccad)

[Sculpt a propeller](../../docs/sculpt.md)

Edit **Starboard blade** in History. Under **Twist** change **34°** to **12°**, then choose **Check solid**. The tip flattens while the opposite blade retains its pitch. Apply, then recall **Pitch** to compare the two profiles.

### 281 Brezza Fairing

[![Reconstructed curved fairing](../thumbnails/281.jpg)](../screenshots/281-brezza.png)

**Advanced** · [Model package](../281%20Brezza%20Fairing.maccad)

[Reconstruct from STL](../../docs/reverse-engineering.md)

On a copy, edit the Surface in History. Increase depth from **3 to 5 mm**. The top face stays put while the back drops 2 mm. Compare its section against the original [scan](../../docs/assets/brezza.stl).

### 285 Rivoli Tachometer

[![Rivoli in Photo Studio with a brass bezel, red needle and digital counter](../thumbnails/285.jpg)](../screenshots/285-redline.webp)

**Advanced** · [Model package](../285%20Rivoli%20Tachometer.maccad)

[Fit a lip and groove](../../docs/solid-modeling.md#fit-a-lip-and-groove) · [Drive the fit through MCP](../../docs/mcp.md#match-two-enclosure-rims)

Recall **Redline** for the assembled instrument. Switch to **Locating lip** to separate the cover and four screws. In **Model → Parameters…**, change `lip_width` from 1.4 to 1.8 mm. The blue case gains a wider lip. On the underside of the garnet cover, the groove widens from 1.8 to 2.2 mm, keeping 0.2 mm clearance on each side.

| Locating lip | Groove |
| --- | --- |
| [Blue enclosure with its locating lip and ribbed bosses](../screenshots/285-locating-lip.webp) | [Underside of the cover showing a matching groove and screw holes](../screenshots/285-groove.webp) |

To try [3MF plate layout](../../docs/inspection-and-exchange.md#arrange-parts-on-one-build-plate), select only **Instrument case** and **Dial cover**. Both fit on a 220 × 220 mm plate. Review the orientation and supports before printing.

### 290 Lucca Oil Sump

[![Teal casting with two copper strainers](../thumbnails/290.jpg)](../screenshots/290-lucca.webp)

**Advanced** · [Model package](../290%20Lucca%20Oil%20Sump.maccad)

[Lift out both strainers](../screenshots/290-lift.webp) · [Independent walls](../../docs/solid-modeling.md#give-each-wall-its-own-thickness) · [Face Blend](../../docs/solid-modeling.md#blend-two-adjacent-faces)

Recall **Port wall** and change `port_wall` from **12 mm** to **16 mm**. The rear wall grows 4 mm inward, adding 16,992 mm³ of metal. The outer footprint stays fixed and the strainers still clear. Recall **Lift out** or edit the last **Face Blend** from 6 mm to 5 mm to sharpen one exterior corner.

Try a [curvature blend](../../docs/solid-modeling.md#ease-a-blend-into-two-flat-walls) on the left inside edge, then add [six evenly spaced ribs](../../docs/solid-modeling.md#reinforce-a-corner-with-ribs) at the rear. Reduce the count to four and check the new spacing.

## Folding mechanisms

### 338 Falco

[![338 Falco](../thumbnails/338.jpg)](../screenshots/338-falco.png)

**Advanced** · [Model package](../338%20Falco.maccad)

Recall **Plan**. Choose **Model → Compound Motion… → Rotor Clearance**. Leave the gap at 2 mm and scan to 90°. Choose **Show** to see where the first spinning pair loses its margin. Choose **Home**, close the panel and try **Pitch** to tilt the camera.

[Watch the fold](../videos/338-falco.mp4) · [Guide](../../docs/assembly-motion.md#rotor-clearance)

### 355 Falco Pro

[![Cobalt folding quadcopter with carbon booms and three-axis camera](../thumbnails/355.jpg)](../screenshots/355-falco-pro.png)

**Advanced** · [Model package](../355%20Falco%20Pro.maccad) · [Pivot close-up](../screenshots/355-pivot.png) · [Service view](../screenshots/355-service.png) · [Assembly sheet](../drawings/355-assembly.pdf)

Recall **Pivot**. Open **Model → Manufacturing Checks → CNC → Pin and sleeve fit**. Choose **Port fore FP8 pin** and **Port fore sleeve**. With the default limits, measure 0.01 to 0.05 mm radial clearance. Close the panel, change `sleeve_bore` to 8.02 mm and measure again. The tight end now interferes by 0.01 mm. Restore 8.06 mm.

Open **Digital Factory** to watch the journal and retaining groove appear. The [workshop exercise](../../docs/digital-factory.md#check-the-falco-pro-pivot) follows a change from the drone to the machine. Print individual sheets for the [pin](../drawings/355-pin.pdf), [sleeve](../drawings/355-sleeve.pdf), [thrust spacer](../drawings/355-spacer.pdf) and [carrier](../drawings/355-carrier.pdf).

### 357 Falco Pro II

[![Teal folding drone with vented motor bells and a gimbal camera](../thumbnails/357.jpg)](../screenshots/357-falco-pro-ii.png)

**Advanced** · [Model package](../357%20Falco%20Pro%20II.maccad)

[Vented outrunner](../screenshots/357-powertrain.png) · [Gimbal and stereo vision](../screenshots/357-trunnion.png) · [Battery bay](../screenshots/357-battery.png) · [Parked blades](../screenshots/357-transit.png) · [Exploded assembly](../screenshots/357-service.png)

**Will a larger pack fit?** Recall **Battery bay**. Open **Model → Engineering Review…**, choose `pack_width`, enter **40** and click **Compare**. The rails are 39 mm apart. The wider case cuts 0.5 mm into each one, displacing **345.6 mm³** per rail. Inspect either section. Click **Reset** to see the original 38 mm pack clear both sides. The comparison leaves the model unchanged.

**Can you remove it?** Follow the [Service Route exercise](../../docs/assembly-motion.md#check-a-service-route). Pull the 18-piece **Battery cartridge** along +Y and the latch blocks it after about 1.7 mm. Put **Pack latch** first, lifting it along +Z, then retry. Compare the reverse installation sequence with the [service plate](../drawings/357-service.pdf).

**Why park the blades?** Spin the rotors only in the deployed position, with **Steer** at zero. For the fold, recall **Transit**, open **Model → Compound Motion…** and keep **Drive** at zero. In [Rotor Clearance](../../docs/assembly-motion.md#rotor-clearance) scan to **90°** with **2 mm** clearance. The spinning envelopes lose that margin just past **63.41°** of steering. At **End**, **Check solids** finds the parked blades clear. The controls have no interlock. To inspect an invalid pose, set a static **Drive** angle of **56°** at that fold and recheck. Blades overlap. Choose **Home** before playing motion.

**Check the hinge.** Recall **Pivot**. Compare the [pin](../drawings/357-pin.pdf), [sleeve](../drawings/357-sleeve.pdf), [spacer](../drawings/357-spacer.pdf) and [carrier](../drawings/357-carrier.pdf) with the [assembly section and parts list](../drawings/357-assembly.pdf). Use the [pin and sleeve exercise](../../docs/digital-factory.md#check-the-falco-pro-pivot) above. A 0.04 mm reduction in `sleeve_bore` changes all four worst-case fits from 0.01 mm clearance to 0.01 mm interference.

**What does the check cover?** In the deployed position, [MCP verification](../../Scripts/verify-falco-pro-ii.py) surrounds each shaft, bell, hub and blade set with concentric cylinders. It compares the solids inside with the volumes of all 124 moving parts and checks that no other parts or neighboring envelopes intrude. This bounds a complete turn in the original design, **Glacier** and **Circuit**.

The fold check is sampled. It checks parked rotors every 5° on the original design. With `--poses` it also checks every solid at 15° fold intervals and two deployed drive positions with camera tilt. The study assumes rigid parts. Flight loads, blade flex and manufacturing qualification remain outside its scope.

### 366 Tempesta

[![Red electric superbike with a gold fork, drilled rotors and number 49 on the fairing](../thumbnails/366.jpg)](../screenshots/366-tempesta.png)

**Advanced** · [Model package](../366%20Tempesta.maccad) · [Watch the film](../../docs/assets/tempesta-film.mp4) · [Ride and edit Tempesta](../../docs/tempesta.md) · [Edit the timeline](../../docs/cinema.md#film-tempesta) · [Nightfall](../screenshots/366-nightfall.webp) · [Profile](../screenshots/366-profile.webp) · [Three bench projects](../../docs/tempesta-workshop.md)

Open **Model → Compound Motion…** and pause. Set the drive angle to **90°** to compress the fork **48 mm**. Set **Pitch** to **−22°** and **Steer** to **3°** to bank into a turn. Reset, close motion and recall **Bodywork** to lift the covers.
