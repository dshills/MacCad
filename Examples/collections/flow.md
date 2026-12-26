# Flow and rotating parts

[All examples](../README.md) · [Find by task](../by-task.md)

Study impellers, diffusers, manifolds and air passages.

| Model | Model | Model |
| --- | --- | --- |
| [34 Helios Impeller](#34-helios-impeller) | [49 Antares Air Manifold](#49-antares-air-manifold) | [53 Fornax Intake Bank](#53-fornax-intake-bank) |
| [56 Hydra Flow Straightener](#56-hydra-flow-straightener) | [63 Carillon Flow Bench](#63-carillon-flow-bench) | [64 Auriga Air Crown](#64-auriga-air-crown) |
| [75 Cetus Twin Intake](#75-cetus-twin-intake) | [85 Nashira Diffuser](#85-nashira-diffuser) | [104 Sirius Impeller](#104-sirius-impeller) |
| [115 Izar Radial Diffuser](#115-izar-radial-diffuser) | [116 Bellatrix Return Manifold](#116-bellatrix-return-manifold) | [118 Nereid Jet Bank](#118-nereid-jet-bank) |
| [125 Alcyone Jet Crown](#125-alcyone-jet-crown) | [129 Canopus Offset Manifold](#129-canopus-offset-manifold) | [134 Tethys Vane Wheel](#134-tethys-vane-wheel) |
| [137 Aquila Spherical Rotor](#137-aquila-spherical-rotor) | [151 Antares Helical Rotor](#151-antares-helical-rotor) | [161 Mirfak Vane Cascade](#161-mirfak-vane-cascade) |
| [162 Avior Port Rotor](#162-avior-port-rotor) | [192 Wezen Valve Cover](#192-wezen-valve-cover) | [263 Vento Impeller](#263-vento-impeller) |

### 34 Helios Impeller

[![Twelve curved aluminum vanes around a brass hub in a blue carrier](../thumbnails/34.jpg)](../screenshots/34-helios-impeller.webp)

**Intermediate** · [Model package](../34%20Helios%20Impeller.maccad)

[Repeat a machining feature](../../docs/solid-modeling.md#repeat-an-existing-machining-feature) · [Automate a repeat](../../docs/mcp.md#repeat-a-machining-feature)

| 12 vanes · 30° apart | 18 vanes · 20° apart |
| --- | --- |
| [Twelve curved aluminum vanes around a brass hub in a blue carrier](../screenshots/34-helios-impeller.webp) | [Eighteen vanes on the same wheel with the carrier ports and hub pockets unchanged](../screenshots/34-helios-eighteen.webp) |

1. In a copy, inspect **Radial vanes**. It repeats **Curved vane**, one spline profile joined to the rotor.
2. In **Parameters**, change `vane_count` from **12** to **18** and apply. The wheel gains six vanes and **5,998.2 mm³** of aluminum. The vanes stay part of one rotor.
3. Check the other two repeats. **Carrier ports** keeps 16 counterbored holes in the blue ring and **Hub recesses** keeps eight pockets in the brass flange.

### 49 Antares Air Manifold

[![Five copper and blue ducts curve in alternating directions](../thumbnails/49.jpg)](../screenshots/49-antares-wide.webp)

**Intermediate** · [Model package](../49%20Antares%20Air%20Manifold.maccad)

[Rectangular guide rail](../../docs/solid-modeling.md#guide-a-rectangular-loft) · [Loft through MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Original · 40 mm bow | Compact · 16 mm bow |
| --- | --- |
| [Five copper and blue ducts curve in alternating directions](../screenshots/49-antares-wide.webp) | [The same ducts tucked between the mounting flanges](../screenshots/49-antares-compact.webp) |

On a copy, open **Model → Parameters…** and change `rail_bow` from 40 to 16 mm. Preview and apply. The five ducts draw inward while the ports stay seated. Take an XY section at Z = 42 mm. The centers move from 30 to 12 mm on either side of X = 0. Each duct keeps its 1.5 mm walls and 75 mm² of material at that section.

#### Compare the two layouts at mid-height

In **Inspect → Section**, set Z to 42 mm and expand **Second moments of area**. With no body focused, compare the original 40 mm bow and the 16 mm bow. [Read the measurements](../../docs/inspection-and-exchange.md#blueprint-and-section) or [inspect them through MCP](../../docs/mcp.md#measure-section-areas).

| Cut at Z = 42 mm | Area (mm²) | Minimum (mm⁴) | Maximum (mm⁴) | Polar (mm⁴) |
| --- | ---: | ---: | ---: | ---: |
| Five ducts · original | 375 | 248,356.25 | 338,456.25 | 586,812.50 |
| Five ducts · compact | 375 | 66,296.25 | 248,356.25 | 314,652.50 |
| One duct · either layout | 75 | 1,071.25 | 2,891.25 | 3,962.50 |

Choose one **Airway** under **Body areas**. Its section stays the same in both layouts. The combined values change because the ducts move closer to the common centroid.

#### Watch the principal axes turn

| 40 mm bow | 16 mm bow |
| --- | --- |
| [The minimum axis runs across the wide layout](../screenshots/49-antares-axes-wide.webp) | [The minimum axis turns a quarter turn in the compact layout](../screenshots/49-antares-axes-compact.webp) |

For the views above, hide everything except **Airway 1** through **Airway 5**. Choose **Top**, fit the visible bodies, and section at Z = 42 mm. Use **Flip Section** if needed to keep the lower half. Turn on **Second moments of area → Show principal axes**. With all five ducts included, the solid cyan line runs along X at `rail_bow` = 40 mm and along Y at 16 mm. The dashed gold line shows the maximum moment. Select a single airway to compare its own axes with those of the group.

### 53 Fornax Intake Bank

[![Four copper intake runners leading to steel collars](../thumbnails/53.jpg)](../screenshots/53-fornax-forward.webp)

**Advanced** · [Model package](../53%20Fornax%20Intake%20Bank.maccad)

[Rectangular to round transitions](../../docs/solid-modeling.md#bend-a-rectangular-to-round-transition) · [Loft through MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Outlets at X = 36 mm | Outlets at X = −18 mm |
| --- | --- |
| [Four copper intake runners leading to steel collars](../screenshots/53-fornax-forward.webp) | [Runners curve back across the mounting flange](../screenshots/53-fornax-return.webp) |

On a copy, change `outlet_shift` from **36 mm** to **−18 mm** under **Model → Parameters…**. The four circular mouths and their collars move left by 54 mm. The rectangular ports stay bolted in place. Inspect an XY section at Z = 45 mm. The four centers move from X = 18 to −9 mm and the combined cut area stays 742.140 mm².

#### Check all four runners

Open [Measure → Interference → Check Groups…](../../docs/inspection-and-exchange.md#compare-groups-of-bodies). Filter for **Runner** and click **Assign to A**. Replace the filter with **Socket**, click **Assign to B**, then repeat for **Washer** in B. Enter **3 mm** for the minimum gap and click **Check Pairs**. You can also [run this check with MCP](../../docs/mcp.md#check-clearances-between-groups). Check the four runners against all six sockets and six washers. Runner 1 and Socket 4, and Runner 4 and Socket 6, fall short at **2.470 mm** each. Change `outlet_shift` to **−18 mm**. All 48 pairs should pass with a minimum of **3.321 mm**.

### 56 Hydra Flow Straightener

[![Thin copper honeycomb secured between aluminum flanges](../thumbnails/56.jpg)](../screenshots/56-hydra-light.webp)

**Advanced** · [Model package](../56%20Hydra%20Flow%20Straightener.maccad)

[Open both ends with Shell](../../docs/solid-modeling.md#open-several-faces-with-one-shell) · [MCP](../../docs/mcp.md#shell-through-several-openings)

| 0.55 mm walls | 1.35 mm walls |
| --- | --- |
| [Thin copper honeycomb secured between aluminum flanges](../screenshots/56-hydra-light.webp) | [Same 61 hexagonal cells with thicker walls](../screenshots/56-hydra-heavy.webp) |

Edit **Through shell 5** to see both end faces selected. Cancel the edit. On a copy, change `foil` from **0.55 mm** to **1.35 mm**. All nine patterned columns rebuild. The openings shrink from **10.9 mm** to **9.3 mm** across the flats. Take an XY section at Z = 9 mm to see the 61 through passages. Their combined internal area drops from **6,276.44** to **4,569.05 mm²**, excluding the space outside the honeycomb.

### 63 Carillon Flow Bench

[![Four copper tubes with narrow throats between two plates](../thumbnails/63.jpg)](../screenshots/63-carillon-narrow.webp)

**Intermediate** · [Model package](../63%20Carillon%20Flow%20Bench.maccad)

[Paired loft guides](../../docs/solid-modeling.md#vary-a-round-loft-with-paired-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Narrow center | Expanded center |
| --- | --- |
| [Four copper tubes with narrow throats between two plates](../screenshots/63-carillon-narrow.webp) | [Four bowed copper tubes with wider middle sections in the same frame](../screenshots/63-carillon-wide.webp) |

Change `throat_radius` from **7 mm** to **22 mm**. All four tubes expand in the middle while their 32 mm ends stay seated. Inspect **Section** at **Z = 45 mm**. Each bore grows from 10 to 40 mm across. The wall stays 2 mm thick in this plane. Open **Paired guides** to see the two splines driving the shape.

### 64 Auriga Air Crown

[![Ten slim rectangular ducts surrounding a copper heat sink](../thumbnails/64.jpg)](../screenshots/64-auriga-narrow.webp)

**Advanced** · [Model package](../64%20Auriga%20Air%20Crown.maccad)

[Variable-width ducts](../../docs/solid-modeling.md#vary-a-rectangular-duct-with-paired-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Narrow ducts | Expanded ducts |
| --- | --- |
| [Ten slim rectangular ducts surrounding a copper heat sink](../screenshots/64-auriga-narrow.webp) | [Widened aluminum ducts beneath the same blue and brass openings](../screenshots/64-auriga-wide.webp) |

Set `mid_width` to **48 mm** instead of **12 mm**. The ten aluminum ducts widen around the copper fins while their blue collars stay put. Cut at **Z = 42 mm**. Each passage grows from 8 × 17 mm to 44 × 17 mm. Inspect **Diffuser guides** to see the two curves that control the width.

### 75 Cetus Twin Intake

[![Twin copper tubes connecting a flat mounting plate to circular outlets](../thumbnails/75.jpg)](../screenshots/75-cetus-narrow.webp)

**Intermediate** · [Model package](../75%20Cetus%20Twin%20Intake.maccad)

[Paired transition guides](../../docs/solid-modeling.md#control-a-rounded-transition-with-paired-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 32 mm midpoint | 64 mm midpoint |
| --- | --- |
| [Twin copper tubes connecting a flat mounting plate to circular outlets](../screenshots/75-cetus-narrow.webp) | [Wider copper tubes with unchanged flanges and outlets](../screenshots/75-cetus-wide.webp) |

Change `mid_width` from **32 mm** to **64 mm**. Both mirrored intakes widen while their collars stay fixed. Use **Section** at **Z = 48 mm** to see the openings grow from **28 × 37 mm** to **60 × 37 mm**.

### 85 Nashira Diffuser

[![Grid of aluminum and plastic blocks with short-range shading](../thumbnails/85.jpg)](../screenshots/85-nashira-short.webp)

**Advanced** · [Model package](../85%20Nashira%20Diffuser.maccad)

[Photo Studio](../../docs/inspection-and-exchange.md#photo-studio) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| 1 mm radius | 45 mm radius |
| --- | --- |
| [Grid of aluminum and plastic blocks with short-range shading](../screenshots/85-nashira-short.webp) | [Deeper shading between tall cells at a 45 mm radius](../screenshots/85-nashira-deep.webp) |

On a Mac with ray tracing, recall **Short reach** in **Saved Views**. Change **Occlusion Radius** from **1 mm** to **45 mm**, or recall **Deep wells**. Look at the aluminum steps below the taller plastic blocks. More of the surrounding walls block light in the recesses.

### 104 Sirius Impeller

[![Silver vanes and orange trim on a blue impeller under three lights](../thumbnails/104.jpg)](../screenshots/104-sirius-balanced.webp)

**Advanced**

[Balance three lights](../../docs/inspection-and-exchange.md#balance-three-lights) · [MCP](../../docs/mcp.md#balance-studio-lights)

| Balanced | Edge light |
| --- | --- |
| [Silver vanes and orange trim on a blue impeller under three lights](../screenshots/104-sirius-balanced.webp) | [Darker vane faces and highlights along the impeller edges](../screenshots/104-sirius-edge.webp) |

Recall **Balanced** from Saved Views. In **Photo Studio → Light Levels** set **Key** to **15%**, **Fill** to **55%** and **Rim** to **300%**. Compare with **Edge light**. The faces of the 20 swept vanes darken while the edges catch the light. **Reset Light Levels** restores the balanced look without moving the camera.

Try [Manufacturing Checks](../../docs/solid-modeling.md#run-manufacturing-checks) with **CNC**. The report should complete without interference. The 16 studs pass through the casing, rim trim and base with 0.5 mm of radial clearance.

See the guides for [solid modeling](../../docs/solid-modeling.md), [shop drawings](../../docs/shop-drawings.md), and [inspection and file exchange](../../docs/inspection-and-exchange.md).

#### Filter the impeller lights

| Fire and ice | Ultraviolet |
| --- | --- |
| [Copper highlights and blue reflections on Sirius](../screenshots/104-sirius-duo.webp) | [Blue key, pink fill and cyan edge light on Sirius](../screenshots/104-sirius-violet.webp) |

Recall **Fire and ice** in [Sirius](../104%20Sirius%20Impeller.maccad). Choose **Light Levels → Clear Color Filters** to return to the balanced lighting without moving the camera. Recall **Ultraviolet** to see the same metal surfaces under blue, pink and cyan lights. [Filter each Studio light](../../docs/inspection-and-exchange.md#filter-each-studio-light) · [MCP](../../docs/mcp.md#filter-studio-lights)

### 115 Izar Radial Diffuser

[![Ten swept orange ducts around a brass-lined hub](../thumbnails/115.jpg)](../screenshots/115-izar-volute.webp)

**Intermediate** · [Model package](../115%20Izar%20Radial%20Diffuser.maccad)

[Sweep a polygonal tube](../../docs/solid-modeling.md#sweep-a-polygonal-tube) · [MCP](../../docs/mcp.md#sweep-a-section-along-a-route)

| 1.25 mm walls | 2.75 mm walls |
| --- | --- |
| [Ten swept orange ducts around a brass-lined hub](../screenshots/115-izar-volute.webp) | [Thicker walls at each trapezoidal outlet](../screenshots/115-izar-passages.webp) |

Change `duct_wall` from **1.25 to 2.75 mm**. Look at the two outlets facing you. The opening between each pair of upright walls shrinks from **7.5 to 4.5 mm**. All ten passages retain the same sloping roof and 75° bend. Select **Curved duct** to check its new volume of **6,888.31 mm³**.

### 116 Bellatrix Return Manifold

[![Seven teal return ducts arch around a finned feed tube](../thumbnails/116.jpg)](../screenshots/116-bellatrix-arch.webp)

**Intermediate** · [Model package](../116%20Bellatrix%20Return%20Manifold.maccad)

[Guide a polygon loft](../../docs/solid-modeling.md#guide-a-polygon-loft) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 1.5 mm walls | 4 mm walls from above |
| --- | --- |
| [Seven teal return ducts arch around a finned feed tube](../screenshots/116-bellatrix-arch.webp) | [Seven eight-sided mouths with thicker rims around the feed](../screenshots/116-bellatrix-rims.webp) |

Change `duct_wall` from **1.5 to 4 mm**. In **Top**, inspect the clipped corners of the seven mouths. The opening across the shorter dimension narrows from 29 to 24 mm. In **Section**, cut at **Z = 48 mm**. The wall area of each duct grows from 153.21 to 375.43 mm² while its center stays 83 mm from the shaft axis.

### 118 Nereid Jet Bank

[![Two banks of narrow copper and teal ducts on either side of the center bridge](../thumbnails/118.jpg)](../screenshots/118-nereid-throat.webp)

**Intermediate** · [Model package](../118%20Nereid%20Jet%20Bank.maccad)

[Paired guides on clipped rectangles](../../docs/solid-modeling.md#vary-the-width-of-a-clipped-rectangle) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 16 mm waist | 52 mm waist |
| --- | --- |
| [Two banks of narrow copper and teal ducts on either side of the center bridge](../screenshots/118-nereid-throat.webp) | [The ten ducts flare outward while their inlet and outlet rims stay fixed](../screenshots/118-nereid-plenum.webp) |

Change `waist` from **16 to 52 mm**. The ten ducts widen around the center bridge while both ends stay fixed. Open **Section** at **Z = 48 mm**. The area of metal in each duct grows from **139.31 to 283.31 mm²**. The four clipped corners and the 2 mm wall are easiest to see on the wider section.

### 125 Alcyone Jet Crown

[![Twelve curved copper ducts swell between blue port rings](../thumbnails/125.jpg)](../screenshots/125-alcyone-wide.webp)

**Intermediate** · [Model package](../125%20Alcyone%20Jet%20Crown.maccad)

[Stretch a pointed hexagon with two guides](../../docs/solid-modeling.md#stretch-a-pointed-hexagon-with-two-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Flare 12 mm | Flare −8 mm |
| --- | --- |
| [Twelve curved copper ducts swell between blue port rings](../screenshots/125-alcyone-wide.webp) | [The paired rails pull the middle of each duct inward](../screenshots/125-alcyone-narrow.webp) |

Change `flare` from **12 to −8 mm**. At **Z = 40 mm**, the distance between the tips of each hexagon shrinks from **58 to 28 mm**. The two end plates and their ports stay fixed. In **Section**, check that each duct’s wall area falls from **177 to 87 mm²**.

#### Aim the camera on Alcyone

| Low three-quarter | Underside |
| --- | --- |
| [Low view across the copper ducts](../screenshots/125-alcyone-low.webp) | [Looking up at the underside of the lower port ring](../screenshots/125-alcyone-under.webp) |

Recall **Low three-quarter** in [Photo Studio](../../docs/inspection-and-exchange.md#photo-studio). In **Camera Angles**, change **Azimuth** from **−67.5° to −118°** and **Elevation** from **14° to −42°**. The lower port ring comes into view from below. Choose **Fill HD Frame**, then recall **Underside** to compare. [Set the angles over MCP](../../docs/mcp.md#set-exact-camera-angles).

### 129 Canopus Offset Manifold

[![Wide turquoise ducts and six trapezoidal ports with copper trim](../thumbnails/129.jpg)](../screenshots/129-canopus-wide.webp)

**Advanced** · [Model package](../129%20Canopus%20Offset%20Manifold.maccad)

[Guide a trapezoid with two splines](../../docs/solid-modeling.md#guide-a-trapezoid-with-two-splines) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| Flare 12 mm | Flare −12 mm |
| --- | --- |
| [Wide turquoise ducts and six trapezoidal ports with copper trim](../screenshots/129-canopus-wide.webp) | [The same ducts with narrow waists and fixed flanges](../screenshots/129-canopus-narrow.webp) |

Change `flare` from **12 to −12 mm**. Both flanges stay put. In **Section** at **Z = 45 mm**, check that the material area in each duct drops from **294 to 150 mm²**. The 2 mm wall follows the sloped side of each trapezoid.

### 134 Tethys Vane Wheel

[![Eighteen curved copper vanes around a stepped hub](../thumbnails/134.jpg)](../screenshots/134-tethys.webp)

**Intermediate** · [Model package](../134%20Tethys%20Vane%20Wheel.maccad)

[Thicken a freeform face](../../docs/solid-modeling.md#thicken-a-freeform-face) · [MCP face selection](../../docs/mcp.md#thicken-one-surface-or-round-an-outer-shell)

| 1.6 mm vanes | 4.8 mm vanes |
| --- | --- |
| [Eighteen curved copper vanes around a stepped hub](../screenshots/134-tethys.webp) | [The same rotor with thicker vanes and narrower passages](../screenshots/134-tethys-thick.webp) |

In **Model → Parameters…**, change `vane_wall` from **1.6 mm to 4.8 mm**. Preview the wheel from above. The gaps between all 18 vanes narrow while the hub and mounting plate stay fixed. Each vane grows from **3,054.66 to 9,163.97 mm³**. To see how the pattern starts, edit **Vane skin** and inspect the selected curved wall of **Guided blank**.

### 137 Aquila Spherical Rotor

[![A thin copper band surrounds a teal rotor in a blue mounting frame](../thumbnails/137.jpg)](../screenshots/137-aquila.webp)

**Intermediate** · [Model package](../137%20Aquila%20Spherical%20Rotor.maccad)

[Thicken a spherical face](../../docs/solid-modeling.md#thicken-a-spherical-face) · [MCP](../../docs/mcp.md#thicken-one-surface-or-round-an-outer-shell)

| 4 mm retainer wall | 16 mm retainer wall |
| --- | --- |
| [A thin copper band surrounds a teal rotor in a blue mounting frame](../screenshots/137-aquila.webp) | [A wider copper band leaves a smaller gap around the same rotor](../screenshots/137-aquila-wide.webp) |

1. Open a copy and set **Section** to **Y = 0 mm**. The teal **Orb** is a complete sphere with a 2 mm wall. The copper **Retainer** is a spherical band with angled rims.
2. In **Model → Parameters…**, change `band_wall` from **4 to 16 mm** and apply. Both rims widen. The clearance to the rotor falls from **8 to 2 mm**.
3. Edit **Radial lips** to see the **Symmetric** setting. The original 40 mm radius stays midway between the two skins. This example checks the fit in a fixed position.

### 151 Antares Helical Rotor

[![Slotted metal vanes stacked around a central shaft](../thumbnails/151.jpg)](../screenshots/151-antares.webp)

**Intermediate** · [Model package](../151%20Antares%20Helical%20Rotor.maccad)

[Helical Body Pattern](../../docs/solid-modeling.md#pattern-bodies-along-a-helix) · [MCP](../../docs/mcp.md#pattern-a-body-along-a-helix)

| 12° per step | 27° per step |
| --- | --- |
| [Slotted metal vanes stacked around a central shaft](../screenshots/151-antares.webp) | [The same stack of vanes through a turn and a half](../screenshots/151-antares-twist.webp) |

1. Open a copy and edit **Twisted rotor**. The 21 vanes include the starting vane, so there are 20 steps. Each vane is 3 mm thick and each spacer is 1 mm thick.
2. In **Model → Parameters…**, change `index_angle` from **12° to 27°**. Total rotation grows from 240° to 540°, a turn and a half.
3. Inspect the stack from the front. The vane spacing stays at **4 mm** and the top vane still starts **80 mm** above the first.

### 161 Mirfak Vane Cascade

[![Two rows of vanes close to radial on the dark blue bed](../thumbnails/161.jpg)](../screenshots/161-mirfak.webp)

**Advanced** · [Model package](../161%20Mirfak%20Vane%20Cascade.maccad)

[Angled Rectangle](../../docs/sketching.md#rotate-a-rectangle-about-its-anchor) · [MCP](../../docs/mcp.md#rotate-a-rectangle-about-its-anchor)

| 18° inner row | 66° inner row |
| --- | --- |
| [Two rows of vanes close to radial on the dark blue bed](../screenshots/161-mirfak.webp) | [Gold inner vanes and blue outer vanes tilted in opposite directions](../screenshots/161-mirfak-turned.webp) |

1. Open a copy in **Top** view. Find the gold inner vane and blue outer vane on the right, along +X.
2. In **Model → Parameters…**, change `vane_angle` from **18° to 66°**. The 16 inner vanes turn counterclockwise. The 24 outer vanes turn clockwise as their source angle changes from **162° to 114°**.
3. Open the **Inner vane profile** sketch. The center stays **33 mm** from the axis. The vane remains **18 × 2 mm**. Its horizontal span drops from **17.74 mm** to **9.15 mm**.

### 162 Avior Port Rotor

[![The outer ports reveal a copper track beneath a silver rotor](../thumbnails/162.jpg)](../screenshots/162-avior.webp)

**Intermediate** · [Model package](../162%20Avior%20Port%20Rotor.maccad)

[Angled Rounded Rectangle](../../docs/sketching.md#rotate-a-rounded-rectangle) · [MCP](../../docs/mcp.md#rotate-a-rectangle-about-its-anchor)

| 15° with 1 mm corners | 65° with 4 mm corners |
| --- | --- |
| [The outer ports reveal a copper track beneath a silver rotor](../screenshots/162-avior.webp) | [The outer and inner ports turn in opposite directions and the corners round over](../screenshots/162-avior-turned.webp) |

1. Open a copy and choose **Top**. The twelve large ports show copper. The twelve small ports show blue.
2. In **Model → Parameters…**, change `port_angle` from **15° to 65°** and `corner_radius` from **1 mm to 4 mm**.
3. The outer ports turn one way and the inner ports turn the other. The outer openings remain **24 × 10 mm** with **4 mm** corners. The inner openings remain **12 × 6 mm** with **2 mm** corners.
4. Inspect **Port rotor** alone. Its volume increases from about **101,684 mm³** to **103,423 mm³**. Larger corners remove less material.

### 192 Wezen Valve Cover

[![Wezen with the four central screws close to the raised cover](../thumbnails/192.jpg)](../screenshots/192-wezen.webp)

**Intermediate** · [Model package](../192%20Wezen%20Valve%20Cover.maccad)

[Sketch Point Pattern](../../docs/solid-modeling.md#pattern-a-body-at-sketch-points) · [MCP](../../docs/mcp.md#pattern-a-body-at-sketch-points)

| Center rows 52 mm apart | Center rows 64 mm apart |
| --- | --- |
| [Wezen with the four central screws close to the raised cover](../screenshots/192-wezen.webp) | [The four central screws shifted toward the perimeter](../screenshots/192-wezen-32.webp) |

Open a copy and recall **Cover**. In **Model → Parameters…**, change `spread` from **26 mm** to **32 mm**, then **Preview** and **Apply**. The four screws beside the middle two wells move outward by **6 mm** each, along with their counterbores. The other twelve stay put. Inspect **Gasket centers** to see how one sketch drives both **Cover bolt holes** and **Gasket screw set**.

### 263 Vento Impeller

[![Vento impeller with twelve swept blades around a machined hub](../thumbnails/263.jpg)](../screenshots/263-vento.webp)

**Advanced** · [Model package](../263%20Vento%20Impeller.maccad)

[Crown view](../screenshots/263-crown.webp) · [Vary the blade section](../../docs/solid-modeling.md#vary-the-chord-and-twist-of-a-blade) · [Run through MCP](../../docs/mcp.md#adjust-a-blade-at-an-intermediate-section)

Recall **Vento** or **Crown** on a copy, then return to Model. All twelve blades share the **Blade section** sketch. To change just one, edit **Blade 01** in History. Under **Intermediate sections**, reduce **Scale** at fraction **0.26** from **2.15** to **1.45**. Preview and apply. The blade narrows near the hub and its volume drops from **3,676.79 to 2,754.48 mm³**. The other eleven blades keep their shape.
