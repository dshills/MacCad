# Curves and surfaces

[All examples](../README.md) · [Find by task](../by-task.md)

Shape a transition, loft a canopy and inspect surface continuity.

| Model | Model | Model |
| --- | --- | --- |
| [59 Draco Bellmouth Array](#59-draco-bellmouth-array) | [76 Hadar Air Scoop](#76-hadar-air-scoop) | [86 Caelum Wind Crown](#86-caelum-wind-crown) |
| [87 Volans Diverter](#87-volans-diverter) | [90 Sculptor Jet Ring](#90-sculptor-jet-ring) | [99 Pollux Flow Cell](#99-pollux-flow-cell) |
| [131 Vega Contour Rail](#131-vega-contour-rail) | [138 Lyra Contour Grip](#138-lyra-contour-grip) | [139 Altair Rolled Bellmouth](#139-altair-rolled-bellmouth) |
| [146 Aries Return Bend](#146-aries-return-bend) | [163 Almach Twin Helix](#163-almach-twin-helix) | [180 Thalassa Twist Column](#180-thalassa-twist-column) |
| [185 Zaurak Flow Bridge](#185-zaurak-flow-bridge) | [193 Sabik Venturi](#193-sabik-venturi) | [253 Lira Spatial Routes](#253-lira-spatial-routes) |
| [255 Maris Continuity Study](#255-maris-continuity-study) | [256 Siena Diffuser](#256-siena-diffuser) | [260 Ondine Wave Panel](#260-ondine-wave-panel) |
| [262 Torino Crown](#262-torino-crown) | [288 Volta Nozzle](#288-volta-nozzle) |

### 59 Draco Bellmouth Array

[![Ten copper ducts bow outward between a blue manifold and polished rounded inlets](../thumbnails/59.jpg)](../screenshots/59-draco-flared.webp)

**Advanced** · [Model package](../59%20Draco%20Bellmouth%20Array.maccad)

[Guide a rounded rectangle to a circle](../../docs/solid-modeling.md#guide-a-rounded-rectangle-to-a-circle) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Outward bow | Inward bow |
| --- | --- |
| [Ten copper ducts bow outward between a blue manifold and polished rounded inlets](../screenshots/59-draco-flared.webp) | [The same ten ducts curve toward the hub with both ends fixed](../screenshots/59-draco-drawn.webp) |

On a copy, change `rail_bow` from **24 mm** to **−14 mm**. The ten copper ducts bend inward while the round throats and rounded rectangular inlets stay put. Cut an XY section at **Z = 42 mm**. The duct centers move from an **81 mm** circle radius to **52.5 mm**. The total wall area stays at **1,376.814 mm²**.

### 76 Hadar Air Scoop

[![Narrow air scoop below a rectangular grille](../thumbnails/76.jpg)](../screenshots/76-hadar-narrow.webp)

**Intermediate** · [Model package](../76%20Hadar%20Air%20Scoop.maccad)

[Paired transition guides](../../docs/solid-modeling.md#control-a-sharp-transition-with-paired-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 44 mm midpoint | 100 mm midpoint |
| --- | --- |
| [Narrow air scoop below a rectangular grille](../screenshots/76-hadar-narrow.webp) | [Wider air scoop on the same circular flange](../screenshots/76-hadar-wide.webp) |

Change `mid_width` from **44 mm** to **100 mm**. Inspect **Section** at **Z = 54 mm**. The section widens by **28 mm** on each side. The grille and circular mounting flange stay fixed.

### 86 Caelum Wind Crown

[![Eight copper ducts with narrow waists on two blue decks](../thumbnails/86.jpg)](../screenshots/86-caelum-narrow.webp)

**Intermediate** · [Model package](../86%20Caelum%20Wind%20Crown.maccad)

[Multi-section loft](../../docs/solid-modeling.md#guide-a-loft-through-several-circles) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 8 mm waist radius | 16 mm waist radius |
| --- | --- |
| [Eight copper ducts with narrow waists on two blue decks](../screenshots/86-caelum-narrow.webp) | [The same five-section ducts with wider centers](../screenshots/86-caelum-wide.webp) |

Edit **Parameters → waist** from **8 mm** to **16 mm**. All eight copper pipes widen halfway up while following the same outer curve. Cut a section at **Z = 60 mm**. The bore grows from 12 to 28 mm across, and the walls stay 2 mm thick.

### 87 Volans Diverter

[![Five narrow aluminum ducts between blue flanges](../thumbnails/87.jpg)](../screenshots/87-volans-narrow.webp)

**Intermediate** · [Model package](../87%20Volans%20Diverter.maccad)

[Guided rectangular lofts](../../docs/solid-modeling.md#route-an-s-duct-through-four-sections) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 12 mm neck | 36 mm neck |
| --- | --- |
| [Five narrow aluminum ducts between blue flanges](../screenshots/87-volans-narrow.webp) | [Wider aluminum S bends on the same flanges](../screenshots/87-volans-wide.webp) |

Set **Parameters → neck** to **36 mm**. All five ducts widen at both intermediate rectangles while the end openings stay fixed. Measure a section at **Z = 54 mm**. Each inner opening grows from 8 to 32 mm wide and remains 20 mm deep.

### 90 Sculptor Jet Ring

[![Eight slim silver vanes around a blue core](../thumbnails/90.jpg)](../screenshots/90-sculptor-narrow.webp)

**Intermediate** · [Model package](../90%20Sculptor%20Jet%20Ring.maccad)

[Guided profile transitions](../../docs/solid-modeling.md#bend-a-rectangular-to-round-transition) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 10 mm vanes | 36 mm vanes |
| --- | --- |
| [Eight slim silver vanes around a blue core](../screenshots/90-sculptor-narrow.webp) | [Eight broad vanes meeting the same circular ports](../screenshots/90-sculptor-wide.webp) |

Change **Parameters → vane_width** to **36 mm**. Move a Z section from the circular ports into the middle of the ring. At **60 mm**, each vane has a rectangular opening of **12 × 32 mm**. The eight ports stay round.

### 99 Pollux Flow Cell

[![Narrow orange and blue passages around the finned core](../thumbnails/99.jpg)](../screenshots/99-pollux-narrow.webp)

**Intermediate** · [Model package](../99%20Pollux%20Flow%20Cell.maccad)

[Carry two guides through intermediate sections](../../docs/solid-modeling.md#carry-two-guides-through-intermediate-sections) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| −5 mm swell | 12 mm swell |
| --- | --- |
| [Narrow orange and blue passages around the finned core](../screenshots/99-pollux-narrow.webp) | [Broad round chambers joining the same rectangular ports](../screenshots/99-pollux-wide.webp) |

Change **Parameters → swell** from **−5 mm** to **12 mm**. The orange and blue passages widen while their rectangular ports stay fixed. Section at **Z = 48 mm**. The outside diameter of each passage grows from **12.75 to 51 mm** with a constant 2 mm wall at that plane.

#### Straighten one Pollux passage

[Edit an existing loft through MCP](../../docs/mcp.md#edit-an-existing-loft)

[Straight orange duct beside the curved blue passage](../screenshots/99-pollux-bypass.webp)

On a fresh copy, edit **Feed duct**. Remove the guide and keep only **Feed inlet** and **Feed outlet** as sections. Keep the 2 mm wall. The orange duct straightens and the blue return keeps its narrow throat.

### 131 Vega Contour Rail

[![A variable fillet centered on the long front edge](../thumbnails/131.jpg)](../screenshots/131-vega.webp)

**Beginner** · [Model package](../131%20Vega%20Contour%20Rail.maccad)

[Add a middle radius](../../docs/solid-modeling.md#add-a-middle-radius)

| 50% along the edge | 35% along the edge |
| --- | --- |
| [A variable fillet centered on the long front edge](../screenshots/131-vega.webp) | [The broadest portion of the blend shifts to the left](../screenshots/131-shifted.webp) |

Choose **Crowned rail → Edit Feature**, change **Position (%)** from **50 to 35** and preview the result. The 14 mm radius moves from 60 to 42 mm along the rail. The end radii stay at 2 and 4 mm.

### 138 Lyra Contour Grip

[![Three deep curves on both edges of the blue grip](../thumbnails/138.jpg)](../screenshots/138-lyra.webp)

**Intermediate** · [Model package](../138%20Lyra%20Contour%20Grip.maccad)

[Vary the radius at several stations](../../docs/solid-modeling.md#vary-the-radius-at-several-stations) · [MCP](../../docs/mcp.md#vary-the-radius-at-several-stations)

| 14 mm radii | 5 mm radii |
| --- | --- |
| [Three deep curves on both edges of the blue grip](../screenshots/138-lyra.webp) | [Shallower curves leave more material along both upper edges](../screenshots/138-lyra-low.webp) |

1. On a copy, edit **Finger contours**. The five station positions are **18%, 34%, 50%, 66% and 82%** along the 192 mm edge. **Palm contours** shapes the opposite edge.
2. In **Model → Parameters…**, change `grip_radius` from **14 to 5 mm**. Preview and apply. All three broad curves on each edge become shallower. Both ends and the two smaller radii stay at **3 mm**.
3. To compare the material left in the handle, inspect **Grip**. Its volume increases from about **207,875 to 213,681 mm³**.

### 139 Altair Rolled Bellmouth

[![Copper inlet with a rolled lip on a blue flange](../thumbnails/139.jpg)](../screenshots/139-altair.webp)

**Intermediate** · [Model package](../139%20Altair%20Rolled%20Bellmouth.maccad)

[Revolve a thin wall](../../docs/solid-modeling.md#revolve-a-thin-wall) · [MCP](../../docs/mcp.md#revolve-a-thin-wall)

| 2 mm wall | Section through the 6 mm wall |
| --- | --- |
| [Copper inlet with a rolled lip on a blue flange](../screenshots/139-altair.webp) | [Section through the rolled lip, collar, outlet and mounting holes](../screenshots/139-altair-section.webp) |

1. Open a copy. Inspect **Rolled lip path**, the single open sketch that **Bellmouth** turns 360° about **Sketch Y**.
2. In **Model → Parameters…**, change `lip_wall` from **2 to 6 mm** and apply. The inlet grows by 2 mm on each side of the sketch.
3. Set **Section** to **Y = 0 mm**. The throat inside diameter shrinks from **46 to 42 mm**. At the straight neck, the radial clearance to **Guide collar** drops from **3 to 1 mm**.

### 146 Aries Return Bend

[![Copper, silver and blue pipes nested inside a return bend](../thumbnails/146.jpg)](../screenshots/146-aries.webp)

**Intermediate** · [Model package](../146%20Aries%20Return%20Bend.maccad)

[Sweep wall placement](../../docs/solid-modeling.md#choose-which-side-of-the-sweep-section-grows) · [MCP](../../docs/mcp.md#sweep-a-section-along-a-route)

| 1.5 mm walls | 3.5 mm walls |
| --- | --- |
| [Copper, silver and blue pipes nested inside a return bend](../screenshots/146-aries.webp) | [Thicker walls reduce the gaps between the three nested pipes](../screenshots/146-aries-thick.webp) |

1. Open a copy. Inspect **Copper feed**, **Silver return** and **Blue jacket**. They use **Outward**, **Centered** and **Inward** respectively.
2. In **Model → Parameters…**, change `wall` from **1.5 to 3.5 mm**. The copper bore stays at **Ø10 mm**, the silver wall stays centered on **Ø22 mm**, and the blue exterior stays at **Ø34 mm**.
3. Inspect a cross section just inside a clamp. The radial gap on each side of the silver pipe drops from **3.75 to 0.75 mm**.

### 163 Almach Twin Helix

[![Silver and copper tubes narrow toward the central guide](../thumbnails/163.jpg)](../screenshots/163-almach.webp)

**Intermediate**

[Tapered coils](../../docs/solid-modeling.md#taper-a-coil) · [MCP](../../docs/mcp.md#taper-a-coil)

| 32 mm end diameter | 108 mm end diameter |
| --- | --- |
| [Silver and copper tubes narrow toward the central guide](../screenshots/163-almach.webp) | [Flared tubes open outward above the blue base](../screenshots/163-almach-flared.webp) |

1. Open a copy and choose **Model → Parameters…**. The two hollow tubes start **180°** apart on an **80 mm** mean diameter.
2. Change `crown` from **32 mm to 80 mm**. Both tubes become cylindrical. Change it to **108 mm** and the windings flare outward.
3. Inspect **Copper winding**. Each tube still has **four turns**, a **26 mm** pitch, a **104 mm** rise and a **6.2 mm** bore. The tube length grows from **712.30 mm** to **1,185.93 mm**.

#### Arrange the windings for printing

On the original **32 mm** version, select just **Copper winding** and **Silver winding**. Choose **File → Export STL or 3MF → 3MF → Arrange on plate**. Set **200 × 110 × 125 mm**, a **5 mm** margin and a **5 mm** gap. Allow quarter turns. The two coils sit side by side, each about **112.83 mm** tall with its lowest point at Z = 0. [Check the layout](../../docs/inspection-and-exchange.md#arrange-parts-on-one-build-plate) before choosing supports in your slicer.

#### Move the shadow on Almach

| Light from left · −30° | Light from right · 150° |
| --- | --- |
| [Copper and silver coils lit from the left, casting a shadow to the right](../screenshots/163-almach-light-left.webp) | [Highlights on the right of the coils and a soft shadow to the left of the blue foot](../screenshots/163-almach-light-right.webp) |

Open the [twin helix](../163%20Almach%20Twin%20Helix.maccad) and recall **Light from left** in **Saved Views**. In [Photo Studio](../../docs/inspection-and-exchange.md#reflections-and-shadows), drag **Light Rotation** from **−30°** to **150°** or recall **Light from right**. Watch the highlight travel across the copper tube. The broad shadow moves to the opposite side while a thin dark edge stays under the foot.

### 180 Thalassa Twist Column

[![Blue central spire twisting a quarter turn between two silver columns on a gold-trimmed base](../thumbnails/180.jpg)](../screenshots/180-thalassa.webp)

**Advanced** · [Model package](../180%20Thalassa%20Twist%20Column.maccad)

[Twist a polygon loft](../../docs/solid-modeling.md#twist-a-polygon-loft) · [MCP](../../docs/mcp.md#twist-a-polygon-loft)

| 18° per span | 8° per span |
| --- | --- |
| [Blue central spire twisting a quarter turn between two silver columns on a gold-trimmed base](../screenshots/180-thalassa.webp) | [The same three open columns with straighter walls and matching rotated rims](../screenshots/180-thalassa-8.webp) |

1. Open a copy and recall **Colonnade**. Follow one corner of the blue **Spire** from base to rim. It turns **90°** over five spans. The two shorter columns twist in the opposite direction.
2. In **Model → Parameters…**, set `turn` to **8 deg** and choose **Preview → Apply**. The center now turns **40°**. The dark lips and gold rims follow the openings.
3. Measure the **Spire** body alone. Its volume rises from **114,495 mm³** to **116,016 mm³** as the walls straighten. The openings stay the same size.

### 185 Zaurak Flow Bridge

[![Eight brass transition ducts bow around a finned core between blue flanges](../thumbnails/185.jpg)](../screenshots/185-zaurak.webp)

**Advanced** · [Model package](../185%20Zaurak%20Flow%20Bridge.maccad)

[Guide a polygon to a circle](../../docs/solid-modeling.md#guide-a-polygon-to-a-circle) · [MCP](../../docs/mcp.md#guide-a-polygon-to-a-circle)

| 28 mm guide offset | 8 mm guide offset |
| --- | --- |
| [Eight brass transition ducts bow around a finned core between blue flanges](../screenshots/185-zaurak.webp) | [The same ducts drawn inward without moving the ports](../screenshots/185-zaurak-slim.webp) |

1. Open a copy and recall **Flow**. Follow **Bridge** from the lower hexagonal opening to the round upper port. Its XZ sketch, **Flow guide**, drives the bend.
2. Choose **Model → Parameters…**, change `bow` from **28 mm** to **8 mm**, then **Preview → Apply**. The circular pattern brings all eight ducts inward together.
3. Inspect **Section** at **Z = 42 mm**. Each duct center moves from **67 mm** to **52 mm** off the axis. Both end centers stay **46 mm** off the axis.
4. Select **Bridge** alone. Choose **File → Export STL or 3MF → STL** and save one **Standard** and one **Fine** mesh. Compare the round outlet in a slicer. At **8 mm**, our export produced 3,252 triangles on Standard and 15,940 on Fine. The volume difference from the solid fell from 0.264% to 0.055%. [Choose STL mesh quality](../../docs/inspection-and-exchange.md#choose-stl-mesh-quality) · [Export through MCP](../../docs/mcp.md#choose-stl-mesh-quality)

### 193 Sabik Venturi

[![Sabik’s brass transition with a narrow waist](../thumbnails/193.jpg)](../screenshots/193-sabik.webp)

**Intermediate** · [Model package](../193%20Sabik%20Venturi.maccad)

[Paired loft guides](../../docs/solid-modeling.md#control-a-polygon-to-circle-loft-with-two-guides) · [MCP](../../docs/mcp.md#control-a-polygon-to-circle-loft-with-two-guides)

| 20 mm outside span | 32 mm outside span |
| --- | --- |
| [Sabik’s brass transition with a narrow waist](../screenshots/193-sabik.webp) | [Sabik’s wider passage between the same flanges](../screenshots/193-sabik-wide.webp) |

Open a copy and recall **Throat**. In **Model → Parameters…**, change `pinch` from **16 mm** to **8 mm**, then **Preview** and **Apply**. Both guides move outward. In **Section** at **Z = 46 mm**, the inside opening across X grows from **16 mm** to **28 mm**. The hexagonal inlet and circular outlet stay fixed.

### 253 Lira Spatial Routes

[![A hollow copper pipe, a twisted gold vane and a blue transition loft with two guide rails](../thumbnails/253.jpg)](../screenshots/253-lira.webp)

**Beginner** · [Model package](../253%20Lira%20Spatial%20Routes.maccad)

[Draw a 3D sketch](../../docs/sketching.md#draw-a-3d-sketch) · [Sweep and loft](../../docs/solid-modeling.md#sweep-a-profile-along-a-3d-sketch)

Recall **Flow** and return to Model. In History, select **Supply · 3D route** and choose **Edit Feature**. Set station 4 to **[52, 24, 57] mm** and apply. The copper elbow moves while both ends stay put. Edit **Twist vane** and reduce **Twist** from **125° to 60°**. The gold vane unwinds. The blue **Riser** keeps its [two rails and tilted sections](../../docs/solid-modeling.md#loft-between-tilted-sections).

### 255 Maris Continuity Study

[![Garnet G0, gold G1 and cobalt G2 surface joins](../thumbnails/255.jpg)](../screenshots/255-maris.png)

**Advanced** · [Model package](../255%20Maris%20Continuity%20Study.maccad)

[Compare curvature](../../docs/solid-modeling.md#compare-curvature-across-a-join) · [Compare through MCP](../../docs/mcp.md#surface-design-through-mcp)

Edit the first Surface and compare **G0**, **G1** and **G2** at V = 0.5. The red ribbon starts with a **49.44°** corner. At G1 the angle drops to zero. At G2 the curvature jump also reaches zero.

### 256 Siena Diffuser

[![Siena in turned brass with eight curved slots, two rings of water ports and a raised hub](../thumbnails/256.jpg)](../screenshots/256-siena.webp)

**Beginner** · [Model package](../256%20Siena%20Diffuser.maccad)

[Rework a STEP solid](../../docs/inspection-and-exchange.md#rework-a-step-solid) · [Edit faces with MCP](../../docs/mcp.md#inspect-an-stl-and-rework-a-step-plate)

Recall **Siena** on a copy. Select **Move Face → Edit Feature** and change **Offset** from **1.5 to 3 mm**. Preview and apply. The rim rises from 7.5 to 9 mm. **Replace Face** keeps the hub 2 mm above the rim, so its top rises from 9.5 to 11 mm. **Delete and Heal** keeps the eight redundant holes between slots closed.

### 260 Ondine Wave Panel

[![Ondine’s green enamel waves, gold tracers and dark underside](../thumbnails/260.jpg)](../screenshots/260-ondine.png)

**Advanced** · [Model package](../260%20Ondine%20Wave%20Panel.maccad)

[Refine a patch grid](../../docs/solid-modeling.md#sculpt-a-panel-from-boundary-curves) · [Probe both directions through MCP](../../docs/mcp.md#surface-design-through-mcp)

Recall **Swell** on a copy. Edit the first **Surface**. Beside **V rows**, click **Split all**, then **Preview**. The three rows become six, and the volume stays at **145,152 mm³**. Change **U + V end** from **9 to 13 mm** and preview again. Midpoint depth rises from **6 to 7 mm** and the volume reaches **169,344 mm³**. Undo after applying to keep the separate trim pieces aligned.

### 262 Torino Crown

[![Torino’s tapered brass crown with repeated reliefs and a garnet cap](../thumbnails/262.jpg)](../screenshots/262-torino.webp)

**Intermediate** · [Model package](../262%20Torino%20Crown.maccad)

[Place a pattern on a taper](../../docs/solid-modeling.md#wrap-on-a-taper) · [Edit through MCP](../../docs/mcp.md#wrap-on-a-taper)

Choose the final **Wrap** feature and open **Model → Wrap on Cylinder or Cone…**. Change **Pattern → Copies per row** from **18** to **12**. Choose **Preview** and **Apply**. The brass motifs spread from 20° to 30° apart and now line up with the twelve studs. The lettering on the blue band stays put.

### 288 Volta Nozzle

[![Volta with a partial steel liner, copper channels and an exposed nozzle throat](../thumbnails/288.jpg)](../screenshots/288-volta.webp)

**Advanced** · [Model package](../288%20Volta%20Nozzle.maccad)

[Form a rolled sheet](../../docs/solid-modeling.md#develop-a-rolled-cylinder-or-cone) · [Change the sweep through MCP](../../docs/mcp.md#develop-rolled-stock) · [Exploded view](../screenshots/288-service.webp) · [Throat](../screenshots/288-throat.webp)

Recall **Seam** in Saved Views. Change `skin_sweep` from **275°** to **360°** in **Model → Parameters…**. The liner closes behind the copper lines. Edit **Expansion liner** in History. The outer arc of the flat pattern grows from **579.938** to **759.192 mm**. This 497-body model illustrates sheet development and assembly clearances. The plumbing is illustrative.

| [Cutaway · PDF](../drawings/288-liner-275.pdf) · [DXF](../drawings/288-liner-275.dxf) | [Full roll · PDF](../drawings/288-liner-360.pdf) · [DXF](../drawings/288-liner-360.dxf) |
| --- | --- |
| [The opening at the roll seam](../screenshots/288-seam.webp) | [The closed roll in the original assembly](../screenshots/288-closed.webp) |
