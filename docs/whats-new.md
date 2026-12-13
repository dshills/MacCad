# What’s new in MacCad

[README](../README.md) · [All 164 examples](../Examples/README.md) · [MCP guide](mcp.md)

These exercises use the models and app from the same [source checkout](development.md#build-and-test). The packaged release may be older. Duplicate the entire `.maccad` package in Finder and open the copy with **File → Open**. To change a named dimension, choose **Model → Parameters…**, edit the value, then **Preview → Apply**.

[Sheet metal](#roll-a-hinge-and-check-its-blank) · [Loft and Shell](#change-a-passage-while-keeping-its-connections-fixed) · [Motion](#catch-a-tight-spot-between-sampled-positions) · [Variants](#compare-two-versions-of-a-part) · [Studio](#save-the-shot-and-reproduce-it) · [MCP](#automate-the-same-checks)

## Change spacing along a winding

[Variable pitch](solid-modeling.md#vary-the-pitch-of-a-coil) lets the turns of a spring or tube tighten or spread out. On [Diphda Spring Strut](../Examples/README.md#164-diphda-spring-strut), move the tight turns from the bottom to the top without moving either end.

## Wind a tapered spring or tube

[Helical Coil](solid-modeling.md#taper-a-coil) accepts a second mean diameter for a conical winding. Change the end diameter on [Almach Twin Helix](../Examples/README.md#163-almach-twin-helix) to go from a narrowing coil through a cylinder to a flared pair of tubes.

## Orient rounded ports

[Angled Rounded Rectangle](sketching.md#rotate-a-rounded-rectangle) gives a rounded outline an editable direction. Compare the two rows of openings on [Avior Port Rotor](../Examples/README.md#162-avior-port-rotor) as you adjust their direction and corner radius.

## Turn a rectangle around its center or corner

[Angled Rectangle](sketching.md#rotate-a-rectangle-about-its-anchor) keeps the anchor fixed as its width edge turns. In [Mirfak Vane Cascade](../Examples/README.md#161-mirfak-vane-cascade), one named angle turns forty vanes in two opposing rows.

## Fit a splined shaft into a sleeve

[Dimensioned Splined Shaft](sketching.md#sketch-a-splined-shaft-or-bore) creates a straight-sided shaft or the matching bore profile. In [Sargas Spline Coupling](../Examples/README.md#160-sargas-spline-coupling), widen all twelve teeth and their recesses with one edit.

## Match a gear and rack

[Pressure Angle](solid-modeling.md#match-pressure-angles) changes the tooth flanks on a pinion, ring gear or rack. In [Hadar Index Drive](../Examples/README.md#159-hadar-index-drive), adjust both parts with one angle and compare their base pitches and measured gap.

## Fit a key between a shaft and a hub

[Dimensioned Keyway](sketching.md#sketch-a-keyed-shaft-or-bore) creates an editable shaft keyseat or a profile for cutting the matching bore. In [Regor Keyed Hub](../Examples/README.md#158-regor-keyed-hub), widen the key without losing the gaps on either side.

## Recheck gear clearances

MacCad speeds up the first measurement for complex parallel extrusions when it can verify the closest points on both finished parts. It also reuses recent measurements for unchanged solids. Try [two gap thresholds on Ankaa](inspection-and-exchange.md#compare-groups-of-bodies).

## Add internal gears to a planetary drive

[Internal spur gears](solid-modeling.md#build-an-internal-ring-gear) have inward-facing teeth and a separate rim thickness. In [Ankaa Planetary Drive](../Examples/README.md#157-ankaa-planetary-drive), rotate the sun to move three planets and the ring, or thicken the rim without changing the tooth geometry.

## Drive a curved guide with dimensions

[Dimensioned Arc](sketching.md#sketch-a-dimensioned-arc) gives a sketch arc an editable center, radius, start angle and sweep. In [Suhail Travel Gauge](../Examples/README.md#156-suhail-travel-gauge), one named angle extends the rail and redistributes its markers.

## Sweep through a U-turn in one arc

[Sweep](solid-modeling.md#sweep-around-a-half-turn-or-longer-bend) accepts semicircles and longer arcs in either direction. Try [Elnath Cooling Plate](../Examples/README.md#155-elnath-cooling-plate) to shorten three concentric pipes by the same distance along different radii.

## Control the distance between copies

[Fixed Pitch](solid-modeling.md#set-a-fixed-pitch) lets you set both the number of positions and the distance along the path between them. Try [Electra Contact Rotor](../Examples/README.md#154-electra-contact-rotor) to change the opening between the last and first contacts on a ring.

## Carry a pattern around bends and closed loops

[Connected Curves](solid-modeling.md#follow-connected-curves) spaces a Path Pattern across as many as 16 curves. In [Bellatrix Indexing Loop](../Examples/README.md#153-bellatrix-indexing-loop), change the number of shoes on an oval track and watch the pivots and collars move with them.

## Space copies along a sketch curve

[Path Pattern](solid-modeling.md#pattern-a-body-along-a-sketch-curve) places copies at equal distances along a line, arc, circle or spline. In [Alhena S-Curve Conveyor](../Examples/README.md#152-alhena-s-curve-conveyor) one parameter changes the slats, treads and both sets of collars together.

## Pattern bodies along a helix

[Helical Body Pattern](solid-modeling.md#pattern-bodies-along-a-helix) turns each copy through a signed angle and moves it along the pattern axis. In [Antares Helical Rotor](../Examples/README.md#151-antares-helical-rotor) change the twist across 21 vanes without changing the stack height.

## Wind tubing around a core

Choose [Hollow Tube](solid-modeling.md#wind-a-hollow-tube) in **Helical Coil** to wind an open tube with a dimensioned wall. In [Arcturus Counterflow Coil](../Examples/README.md#150-arcturus-counterflow-coil) two nested tubes share a wall thickness. Change both bores without changing the gap between the coils.

## Wind a helical coil

[Helical Coil](solid-modeling.md#wind-a-helical-coil) creates solid round wire with editable pitch, fractional turns, winding direction and starting angle. Open [Capella Spring Press](../Examples/README.md#149-capella-spring-press) to move a crosshead by 21 mm while two opposite-hand springs change pitch together.

## Make matching D shafts and bores

[Dimensioned D Shaft](sketching.md#sketch-a-d-shaft-or-matching-bore) creates a circular profile with one flat or two opposing flats. Open [Aldebaran Twin Coupler](../Examples/README.md#148-aldebaran-twin-coupler) to deepen both cuts and keep 0.25 mm clearance at all four mating bores.

## Sketch a curved adjustment slot

[Dimensioned Arc Slot](sketching.md#sketch-a-dimensioned-arc-slot) draws two concentric arcs and rounds the ends. Change a single parameter in [Algol Timing Plate](../Examples/README.md#147-algol-timing-plate) to lengthen twelve curved slots without moving their starting rollers.

## Keep the bore or exterior fixed on a sweep

[Wall Side](solid-modeling.md#choose-which-side-of-the-sweep-section-grows) controls where a swept wall grows. [Aries Return Bend](../Examples/README.md#146-aries-return-bend) puts three nested pipes on the same bend so you can compare all three choices with one edit.

## Control both ends of a revolve

[Two Sides Revolve](solid-modeling.md#set-independent-angles-on-a-revolve) accepts different angles on either side of the sketch. Narrow the opening of [Dubhe Cutaway Motor](../Examples/README.md#145-dubhe-cutaway-motor) while holding one side of the housing fixed.

## Drive two racks with one pinion

[Gear Rack](solid-modeling.md#build-a-gear-rack) creates an editable row of teeth with a backing plate. Open [Mintaka Opposed Racks](../Examples/README.md#144-mintaka-opposed-racks) and change the stroke to send the two racks in opposite directions.

## Adjust gear clearance and phase

[Tooth Thinning and Phase](solid-modeling.md#set-tooth-clearance-and-phase) let you set backlash at the pitch circles and align the teeth. Use two parameters in [Procyon Satellite Gears](../Examples/README.md#143-procyon-satellite-gears) to turn three satellites with the central gear and compare the closest gaps.

## Model a spur gear

[Spur Gear](solid-modeling.md#build-a-spur-gear) makes the tooth count, module, face width and bore editable. Change one named width in [Mizar Spur Drive](../Examples/README.md#142-mizar-spur-drive) to widen both gears while keeping the shafts in place.

## Center a partial turn

[Symmetric Revolve](solid-modeling.md#center-a-revolve-on-the-sketch) keeps the sketch midway between the two ends. In [Deneb Segmented Chuck](../Examples/README.md#141-deneb-segmented-chuck), change the angle to widen all six shoes evenly around their locators.

## Hold a bore or outside dimension fixed

[Wall Side](solid-modeling.md#choose-which-side-of-the-path-gets-material) controls where a thin wall grows in Extrude, Cut and Revolve. In [Elara Heat Exchanger](../Examples/README.md#140-elara-heat-exchanger), the feed tubes grow outward and the jackets grow inward. A single parameter adjusts all six passages.

## Turn an open path into a hollow part

[Thin Revolve](solid-modeling.md#revolve-a-thin-wall) turns a single sketch path into a wall of editable thickness. In [Altair Rolled Bellmouth](../Examples/README.md#139-altair-rolled-bellmouth), one open sketch shapes the throat, flare and rolled lip. Use Section to see how the inlet fits inside its collar.

## Shape a grip with several radii

[Variable Radius](solid-modeling.md#vary-the-radius-at-several-stations) now supports up to eight stations along an open tangent path. In [Lyra Contour Grip](../Examples/README.md#138-lyra-contour-grip), one parameter drives three broad curves on each edge. Change it to flatten the grip while keeping the ends fixed.

## Shape a spherical retainer

[Thicken Face](solid-modeling.md#thicken-a-spherical-face) now follows the radius of a dome, a band or a complete sphere. In [Aquila Spherical Rotor](../Examples/README.md#137-aquila-spherical-rotor), widen the copper retainer around a hollow rotor. The rim angle stays fixed as both diameters change.

## Fit a seal between two parts

Use [Two Sides](solid-modeling.md#set-independent-wall-distances) in **Thicken Face** to control the bore and outside diameter separately. In [Callisto Seal Cartridge](../Examples/README.md#136-callisto-seal-cartridge), adjust the seal until it clears the rotor by 0.75 mm and the seat by 0.50 mm.

## Change a spring’s gauge while keeping its center fixed

Open [Oberon Spring Fixture](../Examples/README.md#135-oberon-spring-fixture) and change `leaf_gauge` from 2 to 5 mm. The new [Symmetric direction](solid-modeling.md#center-a-wall-on-a-surface) in **Thicken Face** adds 1.5 mm on each side of every curved leaf. The six centers stay 10 mm apart.

## Turn a loft wall into 18 curved vanes

Open [Tethys Vane Wheel](../Examples/README.md#134-tethys-vane-wheel) in the latest source build. One spline bends a loft, [Thicken Face](solid-modeling.md#thicken-a-freeform-face) retains its curved side and a circular pattern repeats the resulting vane. Triple `vane_wall` to see the passages narrow around the hub.

## Try the 0.5.0 workspace

Open **MacCad → Settings…** to [choose a theme and how models open](getting-started.md#choose-tabs-and-a-theme). Try **Open in a new tab**, then open the three models below. Control-Tab cycles through them. Use **Window → Move Tab to New Window** to compare two side by side.

| [Vega · variable fillet](../Examples/README.md#131-vega-contour-rail) | [Carina · helical joint](../Examples/README.md#132-carina-helical-dial) | [Vela · surface thickening](../Examples/README.md#133-vela-sleeve-carrier) |
| --- | --- | --- |
| ![Rail with a variable radius](../Examples/screenshots/131-vega.png) | ![Blue dial and brass pointer](../Examples/screenshots/132-carina.png) | ![Six sleeves in a rounded tray](../Examples/screenshots/133-vela.png) |

In **Blueprint**, zoom in on the rims of Vega’s three holes to inspect the finer linework. On a large assembly, **Isolate Selection** and **Exit Isolation** can reuse Metal buffers for hidden parts. The renderer limits these spare buffers to 32 MiB per viewport.

## Roll a hinge and check its blank

| 240° curl | 300° curl |
| --- | --- |
| [![Cut through the blue hinge leaf and hollow spindle with a wide opening](../Examples/screenshots/130-calypso-section.png)](../Examples/screenshots/130-calypso-section.png) | [![The same cut with the return leg closer to the flat leaf](../Examples/screenshots/130-calypso-wrapped.png)](../Examples/screenshots/130-calypso-wrapped.png) |

1. Open [Calypso Hinge](../Examples/130%20Calypso%20Hinge.maccad). Choose **Views → Section** and cut at **Y = 54 mm**.
2. Change `wrap_angle` from **240° to 300°**. The tail wraps farther around the spindle. Measure **Hinge leaf** against **Hollow spindle**. The radial clearance stays **1.5 mm**.
3. Edit **Rolled knuckle** and open **Blank Layout…**. Select the bend. The open arc shrinks from **120° to 60°** while the blank grows from **147.832 to 163.540 mm**.

For a parallel return, use an [open hem](solid-modeling.md#fold-an-open-hem). For a [curl](solid-modeling.md#roll-a-sheet-edge-into-a-curl), continue past 180° up to 359° in either direction. Leave room for the straight tail. The editor checks the two adjacent legs for contact.

Use [punch grids and rings](solid-modeling.md#repeat-a-punch-in-a-grid), [edge notches](solid-modeling.md#cut-edge-notches) and [corner clips](solid-modeling.md#clip-a-sheet-corner) to finish the blank. Export [DXF](solid-modeling.md#fold-and-unfold-sheet-metal) or [SVG](solid-modeling.md#inspect-the-blank-layout) for the outline, and CSV for [bends](solid-modeling.md#read-a-bend-table) and [punches](solid-modeling.md#export-punch-coordinates). These exports describe the sheet feature before later machining.

## Change a passage while keeping its connections fixed

| [Canopus · two guide rails](../Examples/README.md#129-canopus-offset-manifold) | [Adhara · two shell openings](../Examples/README.md#127-adhara-spherical-coupling) |
| --- | --- |
| [![Six curved ducts with trapezoidal ports and copper trim](../Examples/screenshots/129-canopus-wide.png)](../Examples/129%20Canopus%20Offset%20Manifold.maccad) | [![Section through the spherical sleeve and two flanges](../Examples/screenshots/127-adhara-section.png)](../Examples/127%20Adhara%20Spherical%20Coupling.maccad) |

**Change the outside profile.** In Canopus, change `flare` from **12 to −12 mm**. At **Z = 45 mm**, choose one duct under **Body areas** in Section. Its cut material drops from **294 to 150 mm²**. The two guides move the sides while both flanges stay fixed. Use [paired guides](solid-modeling.md#guide-a-trapezoid-with-two-splines) to vary width, [chain splines](solid-modeling.md#join-cubic-guides-at-section-rims) for several bends, or [sweep a polygon](solid-modeling.md#sweep-a-polygonal-tube) to carry a constant section along a route.

**Change the inside profile.** In Adhara, change `skin` from **2 to 5 mm**. Cut at **Y = 0** and measure the two spherical faces. The outer diameter stays **80 mm** while the inner diameter drops from **76 to 70 mm**. [General Offset](solid-modeling.md#shell-a-solid-with-general-offset) also lets you preserve the inside fit, create a sealed cavity or open a curved wall.

**Inspect the cut.** In [Section](inspection-and-exchange.md#blueprint-and-section), expand **Area centroid** or **Second moments of area**. Select one body to see its own values. Try [Antares](../Examples/README.md#watch-the-principal-axes-turn) to see how the principal axes rotate as the five ducts move. The centroid marker and axes can appear in the exported viewport PNG.

## Catch a tight spot between sampled positions

Open [Acrux Incline Gauge](../Examples/README.md#128-acrux-incline-gauge) and choose **Model → Assembly Motion…**. Set **Climb** to **74 mm**, **Gap against** to **Reference bush**, and **Minimum gap** to **0.13 mm**.

| Check Travel mode | What to look for |
| --- | --- |
| Quick | All five sampled positions pass. The sleeve passes closest to the bush between two of them. |
| Adaptive | The sample at **42.37 mm** shows a **0.125 mm** gap. The parts come too close without overlapping. |
| Adaptive at **0.125 mm** | The full stroke clears. |

An **unresolved** interval still needs investigation. See [how to interpret travel checks](solid-modeling.md#interpret-a-travel-check). For a stationary assembly, [compare groups of bodies](inspection-and-exchange.md#compare-groups-of-bodies) in Measure.

## Compare two versions of a part

Open [Atlas Radial Cooler](../Examples/README.md#25-atlas-radial-cooler). Press **Command-K** and choose **Product Configurations**. Compare **Tower** and **Low profile**, then preview the shorter cooler. It has 16 fins instead of 32. The mounting flange and its eight holes stay fixed.

Choose **Export STL Archive…** for meshes of both variants or [export a fabrication package](solid-modeling.md#export-one-configuration-for-fabrication) for one. The latter includes the editable model, STEP, meshes, a drawing and a parts list. Both exports leave the current configuration in place.

For an individual pattern, try [Libra](../Examples/README.md#leave-two-sockets-empty). Clear two positions to leave their sockets vacant while keeping the original pitch. **Restore All** brings the connectors back.

## Save the shot and reproduce it

| [Alcyone · camera position](../Examples/README.md#aim-the-camera-on-alcyone) | [Mirach · shadows in a reflection](../Examples/README.md#121-mirach-shadow-theater) |
| --- | --- |
| [![View up through the lower ring of the Alcyone jet crown](../Examples/screenshots/125-alcyone-under.png)](../Examples/screenshots/125-alcyone-under.png) | [![Projected dots spell CAD in the polished base](../Examples/screenshots/121-mirach-lit.png)](../Examples/screenshots/121-mirach-lit.png) |

In **Views → Photo Studio**, recall **Low three-quarter** on Alcyone. Set **Camera Angles** to **−118° azimuth** and **−42° elevation**. Choose **Fill HD Frame** and compare the result with **Underside** in [Saved Views](inspection-and-exchange.md#save-a-camera-view).

On Macs with Metal ray tracing support, recall **Unshaded reflection** on Mirach and enable **Shadows in Reflections**. Look for **CAD** in the steel base. You can also [match custom finishes across bodies](solid-modeling.md#match-a-finish-across-bodies), [adjust softbox highlights and reflection depth](inspection-and-exchange.md#reflections-and-shadows), [tint each light](inspection-and-exchange.md#filter-each-studio-light) and [bounce color between parts](inspection-and-exchange.md#bounce-color-between-parts).

## Automate the same checks

With a [connected MCP client](mcp.md#connect-a-client), open a copy of Acrux and try this request.

> Check Climb from the saved position to 74 mm against Reference bush. Compare Quick and Adaptive at a 0.13 mm minimum. Report the first observed violation and the smallest sampled gap separately. Repeat Adaptive at 0.125 mm. Leave the saved position unchanged.

See the [travel result fields](mcp.md#check-assembly-travel) or try a [reviewable modeling plan](mcp.md#preview-and-apply-a-modeling-plan). You can also [compare product configurations](mcp.md#compare-and-switch-product-configurations), [export a fabrication package](mcp.md#export-configuration-archives) and [render a Studio image](mcp.md#render-a-native-studio-image).
