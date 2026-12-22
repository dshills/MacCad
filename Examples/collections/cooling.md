# Cooling and tubing

[All examples](../README.md) · [Find by task](../by-task.md)

Route coils and design cooling plates, heat sinks and tube banks.

| Model | Model | Model |
| --- | --- | --- |
| [25 Atlas Radial Cooler](#25-atlas-radial-cooler) | [39 Orion Heat Exchanger](#39-orion-heat-exchanger) | [47 Phoenix Folded Heat Sink](#47-phoenix-folded-heat-sink) |
| [51 Mira Busbar Bridge](#51-mira-busbar-bridge) | [70 Octans Thermal Bridge](#70-octans-thermal-bridge) | [88 Reticulum Ribbon Cooler](#88-reticulum-ribbon-cooler) |
| [102 Fomalhaut Fan Deck](#102-fomalhaut-fan-deck) | [103 Lupus Dual Choke](#103-lupus-dual-choke) | [106 Serpens Recuperator](#106-serpens-recuperator) |
| [108 Corona Tube Bank](#108-corona-tube-bank) | [140 Elara Heat Exchanger](#140-elara-heat-exchanger) | [150 Arcturus Counterflow Coil](#150-arcturus-counterflow-coil) |
| [155 Elnath Cooling Plate](#155-elnath-cooling-plate) | [198 Acamar Cooling Bridge](#198-acamar-cooling-bridge) | [267 Volta Induction Coil](#267-volta-induction-coil) |

### 25 Atlas Radial Cooler

[![Tall radial fins around the copper hub](../thumbnails/25.jpg)](../screenshots/25-atlas-tower.webp)

**Intermediate** · [Model package](../25%20Atlas%20Radial%20Cooler.maccad)

[Compare product configurations](../../docs/solid-modeling.md#compare-product-configurations) · [Create a third variant through MCP](../../docs/mcp.md#compare-and-switch-product-configurations)

| Tower · 32 fins, 36 mm tall | Low profile · 16 fins, 12 mm tall |
| --- | --- |
| [Tall radial fins around the copper hub](../screenshots/25-atlas-tower.webp) | [Short fins with wider gaps on the same mounting flange](../screenshots/25-atlas-low-profile.webp) |

The blue fin is the source of the circular pattern. Two parameters control the design. `fin_count` changes the spacing around the hub, and `fin_height` drives the fins, copper hub and steel sleeve together.

1. Open a copy, press **Command-K** and choose **Product Configurations**. Select **Tower** and **Low profile**, then choose **Compare**.
2. Choose **Preview** on **Low profile**. The fin count drops from 32 to 16 and overall height falls from 46 to 22 mm. The 116 mm flange and all eight mounting holes stay in place.
3. Choose **Apply** to switch to the shorter cooler. **Undo** restores the tower in one step.

**Export without switching designs.** Compare both configurations again and choose **Export STL Archive…**. The ZIP contains 56 meshes, 36 for Tower and 20 for Low profile. Preview **Low profile**, set **Drawing Body** to **Mounting flange** and choose **Export Fabrication Package…**. Cancel the comparison. Open the extracted `project.maccad` to see the short cooler alongside the original tower. [Fabrication guide](../../docs/solid-modeling.md#export-one-configuration-for-fabrication) · [Export through MCP](../../docs/mcp.md#export-configuration-archives)

### 39 Orion Heat Exchanger

[![Orion with three levels of copper returns, aluminum fins and brass ferrules](../thumbnails/39.jpg)](../screenshots/39-orion-filled.webp)

**Intermediate** · [Model package](../39%20Orion%20Heat%20Exchanger.maccad)

[Sweep a tube](../../docs/solid-modeling.md#sweep-a-solid-tube-or-duct) · [Sweep through MCP](../../docs/mcp.md#sweep-a-section-along-a-route)

1. Select **Continuous coil** in History. One 8 mm diameter section follows six straight runs and ten quarter-circle bends. A pattern stacks three circuits through fifteen pierced fins.
2. Choose **Top** and section at **Z = 36 mm**, keeping the lower side. Trace the passage from one ferrule to the other.
3. Change `tube_wall` from **1 mm** to **2 mm**. The bore shrinks from 6 to 4 mm on all three levels. The outer diameter stays fixed, so each circuit still clears the first fin by **0.1 mm**.

| 1 mm wall | 2 mm wall |
| --- | --- |
| [Section following the 6 mm passage around five returns](../screenshots/39-orion-thin.webp) | [Section through the narrower 4 mm passage](../screenshots/39-orion-thick.webp) |

#### Frame Orion in Photo Studio

In **Saved Views**, recall **Coil bank HD**. Choose **Fit** for the wider view, then **Fill HD Frame** to move closer. Both keep the same viewing direction. Switch to perspective or cut a section and use the button again to frame the visible portion. [Studio controls](../../docs/inspection-and-exchange.md#photo-studio) · [Frame through MCP](../../docs/mcp.md#render-a-native-studio-image)

| Fit | Perspective at 91% | Top section at 88% |
| --- | --- | --- |
| [Original isometric view](../screenshots/39-orion-exchanger.webp) | [Perspective close-up of the return bends](../screenshots/39-orion-perspective.webp) | [Section framed to show the full serpentine passage](../screenshots/39-orion-framed-section.webp) |

### 47 Phoenix Folded Heat Sink

[![Four low copper fins above a silver spreader and blue carrier](../thumbnails/47.jpg)](../screenshots/47-phoenix-low.webp)

**Intermediate** · [Model package](../47%20Phoenix%20Folded%20Heat%20Sink.maccad)

[Sheet metal](../../docs/solid-modeling.md#fold-and-unfold-sheet-metal) · [Bend table](../../docs/solid-modeling.md#read-a-bend-table) · [CSV](../drawings/phoenix-bends.csv) · [Flat DXF](../drawings/phoenix-bends.dxf) · [MCP](../../docs/mcp.md#inspect-and-export-bend-stations)

| 22 mm straight walls | 34 mm straight walls |
| --- | --- |
| [Four low copper fins above a silver spreader and blue carrier](../screenshots/47-phoenix-low.webp) | [Four taller copper fins on the same mounting hardware](../screenshots/47-phoenix-tall.webp) |

1. In History, edit **Copper fins**. A single strip bends 16 times. Its original blank measures **296.255 × 72 mm**. Open **Bend Table…** and check the last center at **286.747 mm**. Cancel the editor.
2. On a copy, change `fin_wall` from **22 mm** to **34 mm** in Parameters. The four fins grow from **27 mm** to **39 mm** above the spreader. The mounting holes and hardware stay put.
3. Edit **Copper fins** again. The new blank measures **392.255 × 72 mm**. Each of the eight vertical walls uses 12 mm more copper. In **Bend Table…** the last center has moved to **382.747 mm** while the first stays at **9.508 mm**. Choose **Export Flat DXF… → Outline and Bend Lines…** to see eight up bends and eight down bends.

### 51 Mira Busbar Bridge

[![Five copper straps arch over the cooling fins](../thumbnails/51.jpg)](../screenshots/51-mira-high.webp)

**Intermediate** · [Model package](../51%20Mira%20Busbar%20Bridge.maccad)

[Rounded guide rails](../../docs/solid-modeling.md#guide-a-rounded-loft) · [Loft through MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| High arch · 36 mm | Low arch · 18 mm |
| --- | --- |
| [Five copper straps arch over the cooling fins](../screenshots/51-mira-high.webp) | [Lower arches with the clamps in their original positions](../screenshots/51-mira-low.webp) |

On a copy, change `arch_height` from 36 to 18 mm in **Model → Parameters…**. The five rounded straps drop together while their ten ends stay fixed. Inspect a YZ section at X = 60 mm. The middle strap center drops from Z = 60 to 42 mm and the two outside centers from 36 to 18 mm. All five keep a 12 × 6 mm profile with 2.4 mm corner radii.

Try [appearance inheritance](../../docs/solid-modeling.md#solid-appearance) on another copy. Split **Strap 3** on the YZ plane with a 60 mm offset and keep both halves. Both start in copper. Select one half and change **Appearance** to **Brass**. Reopen the saved copy to see the two independent finishes.

### 70 Octans Thermal Bridge

[![Four copper ducts with narrow waists](../thumbnails/70.jpg)](../screenshots/70-octans-narrow.webp)

**Advanced** · [Model package](../70%20Octans%20Thermal%20Bridge.maccad)

[Rounded lofts with two guides](../../docs/solid-modeling.md#shape-a-rounded-duct-with-two-guides) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 18 mm midpoint | 46 mm midpoint |
| --- | --- |
| [Four copper ducts with narrow waists](../screenshots/70-octans-narrow.webp) | [Four broadened ducts with the same blue outlets](../screenshots/70-octans-wide.webp) |

Change `mid_width` from **18 mm** to **46 mm**. All four ducts widen between the same collars. Set **Section** to **Z = 57 mm** to see the openings grow from **14 × 23 mm** to **42 × 23 mm** with unchanged 5 mm inside corners.

### 88 Reticulum Ribbon Cooler

[![Five narrow copper passages arch over the cooling fins](../thumbnails/88.jpg)](../screenshots/88-reticulum-narrow.webp)

**Intermediate** · [Model package](../88%20Reticulum%20Ribbon%20Cooler.maccad)

[Round ports and rounded ducts](../../docs/solid-modeling.md#flatten-a-duct-between-round-ports) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 16 mm ribbons | 34 mm ribbons |
| --- | --- |
| [Five narrow copper passages arch over the cooling fins](../screenshots/88-reticulum-narrow.webp) | [Broader copper passages connect the same round ports](../screenshots/88-reticulum-wide.webp) |

Set **Parameters → ribbon_width** to **34 mm**. The copper arches broaden, leaving 6 mm between neighbors at the midpoint. The round connections at either end stay fixed. Inspect the **X = 60 mm** section to see the 2 mm walls and rounded corners.

### 102 Fomalhaut Fan Deck

[![Twin fans on the folded cover beside its punched aluminum blank](../thumbnails/102.jpg)](../screenshots/102-fomalhaut-deck.webp)

**Intermediate** · [Model package](../102%20Fomalhaut%20Fan%20Deck.maccad)

[Use a bend deduction](../../docs/solid-modeling.md#use-a-bend-deduction) · [MCP](../../docs/mcp.md#apply-a-bend-deduction)

Change **Parameters → deduct** from **3.5 mm** to **4.5 mm**. The four deductions shorten **Developed blank** from **258 to 254 mm**. The last mounting holes move 4 mm toward the start of the blank. The folded deck keeps both fans in place.

### 103 Lupus Dual Choke

[![Two copper coils under a blue cover with tight bends](../thumbnails/103.jpg)](../screenshots/103-lupus-tight.webp)

**Intermediate** · [Model package](../103%20Lupus%20Dual%20Choke.maccad)

[Dimension outside legs](../../docs/solid-modeling.md#dimension-outside-legs) · [MCP](../../docs/mcp.md#use-outside-leg-dimensions)

| 4 mm inside radius | 20 mm inside radius |
| --- | --- |
| [Two copper coils under a blue cover with tight bends](../screenshots/103-lupus-tight.webp) | [Broad return bends on the same coil assembly](../screenshots/103-lupus-wide.webp) |

Change **Parameters → tool_radius** from **4 mm** to **20 mm**. The rear corners round over while the **Wrap** stays **112 × 84 × 70 mm**. The clearance between **Stud** and **Wrap** stays **0.5 mm**. Open the bend table to see the developed length fall from **229.205 to 215.471 mm**.

### 106 Serpens Recuperator

[![Twelve orange double bends between machined end plates](../thumbnails/106.jpg)](../screenshots/106-serpens-extended.webp)

**Advanced** · [Model package](../106%20Serpens%20Recuperator.maccad)

[Join cubic guides at section rims](../../docs/solid-modeling.md#join-cubic-guides-at-section-rims) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 80 mm reach | 56 mm reach |
| --- | --- |
| [Twelve orange double bends between machined end plates](../screenshots/106-serpens-extended.webp) | [Shorter bends drawn in around the cooling fins](../screenshots/106-serpens-compact.webp) |

Set `reach` from **80 to 56 mm**. Both bends on each of the twelve tubes draw inward. The two end plates stay fixed. Section at **Z = 18 mm** to see the tube centers move from a 66 mm radius to 54 mm with a 1.5 mm wall.

Recall **Lagoon** in Saved Views. Under [Custom Gradient](../../docs/inspection-and-exchange.md#set-a-custom-gradient), change **Gradient angle** from **32° to −90°**. The lighter end moves to the left. The copper reflections stay in place.

| Lagoon at 32° | Lagoon at −90° |
| --- | --- |
| [Serpens on a diagonal blue gradient](../screenshots/106-serpens-lagoon.webp) | [Serpens with a horizontal gradient fading to navy at the right](../screenshots/106-serpens-left.webp) |

### 108 Corona Tube Bank

[![Twelve nested returns and the fin stack](../thumbnails/108.jpg)](../screenshots/108-corona-returns.webp)

**Intermediate** · [Model package](../108%20Corona%20Tube%20Bank.maccad)

[Sweep a polygonal tube](../../docs/solid-modeling.md#sweep-a-polygonal-tube) · [MCP](../../docs/mcp.md#sweep-a-section-along-a-route)

| Nested returns · 1.25 mm wall | Front · 3 mm wall |
| --- | --- |
| [Twelve nested returns and the fin stack](../screenshots/108-corona-returns.webp) | [Twenty-four hexagonal and octagonal openings through polished collars](../screenshots/108-corona-bores.webp) |

Choose **Front** and change `tube_wall` from 1.25 to 3 mm. The opening in each tube shrinks from 11.5 to 8 mm across the flats while the outer flats stay 14 mm apart. Use **Section** through a bend to follow the opening around the return.

### 140 Elara Heat Exchanger

[![Six copper feed tubes inside ribbed teal jackets](../thumbnails/140.jpg)](../screenshots/140-elara.webp)

**Intermediate** · [Model package](../140%20Elara%20Heat%20Exchanger.maccad)

[Wall Side](../../docs/solid-modeling.md#choose-which-side-of-the-path-gets-material) · [MCP](../../docs/mcp.md#extrude-a-thin-wall-or-cut-a-slot-pattern)

| 2 mm walls and 7 mm passages | 5 mm walls and 1 mm passages |
| --- | --- |
| [Six copper feed tubes inside ribbed teal jackets](../screenshots/140-elara.webp) | [Thicker tubes with narrow passages between the feed tubes and jackets](../screenshots/140-elara-thick.webp) |

1. Open a copy. **Fixed bore** revolves a vertical line with **Wall Side → Right**. **Fixed envelope** extrudes a circle with **Wall Side → Inside**.
2. In **Model → Parameters…**, change `tube_wall` from **2 to 5 mm**. Each copper feed tube grows outward by 3 mm while its jacket grows inward by 3 mm.
3. Inspect the six pairs from above. Each radial gap narrows from **7 to 1 mm**. The feed bore stays at **Ø14 mm** and the jacket stays at **Ø36 mm**. The exercise checks geometry and clearance only.

### 150 Arcturus Counterflow Coil

[![Nested copper and blue tubing with four open ends](../thumbnails/150.jpg)](../screenshots/150-arcturus.webp)

**Advanced** · [Model package](../150%20Arcturus%20Counterflow%20Coil.maccad)

[Hollow Tube](../../docs/solid-modeling.md#wind-a-hollow-tube) · [MCP](../../docs/mcp.md#wind-a-hollow-tube)

| 1.25 mm walls | 3.5 mm walls |
| --- | --- |
| [Nested copper and blue tubing with four open ends](../screenshots/150-arcturus.webp) | [The same tubes with thicker walls and smaller openings](../screenshots/150-arcturus-thick.webp) |

1. Open a copy and choose **Front**. Follow the copper tube around the blue return tube. The two coils wind in opposite directions.
2. In **Model → Parameters…**, change `tube_wall` from **1.25 mm to 3.5 mm**. The four visible openings shrink from 9.5 mm to 5 mm across. The tubing keeps its 12 mm outside diameter.
3. Check the clearance between **Copper jacket** and **Return tube**. The closest surfaces remain **4 mm** apart.

### 155 Elnath Cooling Plate

[![Three pipes curving around a bearing on a round plate](../thumbnails/155.jpg)](../screenshots/155-elnath.webp)

**Intermediate** · [Model package](../155%20Elnath%20Cooling%20Plate.maccad)

[Long bends](../../docs/solid-modeling.md#sweep-around-a-half-turn-or-longer-bend) · [MCP](../../docs/mcp.md#sweep-a-section-along-a-route)

| 6 mm inlet trim | 54 mm inlet trim |
| --- | --- |
| [Three pipes curving around a bearing on a round plate](../screenshots/155-elnath.webp) | [Three trimmed pipes with a wider opening and the same fixed collars](../screenshots/155-elnath-open.webp) |

1. Open a copy and choose **Top**. Each pipe follows a single **300°** arc. The three outlets line up, while the inlets start 6 mm along the arcs.
2. In **Model → Parameters…**, change `inlet_trim` from **6 mm to 54 mm**. Each pipe shortens by **48 mm**. The silver bands and the far ends stay fixed.
3. Compare the openings. The inner inlet moves about **65.5°** around its 42 mm radius, while the outer one moves only **35.3°** around its 78 mm radius.

### 198 Acamar Cooling Bridge

[![Acamar cooling bridge with thirteen aluminum fins and garnet inlays](../thumbnails/198.jpg)](../screenshots/198-acamar.webp)

**Intermediate** · [Model package](../198%20Acamar%20Cooling%20Bridge.maccad)

[Angle a linear feature repeat](../../docs/solid-modeling.md#angle-a-linear-feature-repeat) · [MCP](../../docs/mcp.md#angle-a-linear-feature-repeat)

| +16° | −16° |
| --- | --- |
| [The fin row rises to the right](../screenshots/198-acamar-16.webp) | [The fin row falls to the right](../screenshots/198-acamar-reverse.webp) |

Open a copy and recall **Fins**. In **Model → Parameters…**, set `slope` to **0°** and choose **Preview**. The thirteen fins line up across the bridge. Change it to **−16°**, then **Preview** and **Apply**. The row now falls to the right. The middle fin stays centered and each red inlay follows its pocket. Recall **Bridge** for the angled view.

### 267 Volta Induction Coil

[![Volta's continuous hollow copper winding around a ceramic core](../thumbnails/267.jpg)](../screenshots/267-volta.webp)

**Advanced** · [Model package](../267%20Volta%20Induction%20Coil.maccad)

[3D sketch view](../screenshots/267-route.png) · [Drive a winding](../../docs/sketching.md#drive-a-winding-from-a-single-station) · [Run with MCP](../../docs/mcp.md#drive-a-linked-3d-station)

On a copy, edit **Winding**. Change station 1 from **46, −46, 16** to **49, −49, 16**. The next 20 stations follow and the tube grows from **1,590.05 to 1,709.81 mm**. Open **Tube layout** and click the third station to see where the roll changes. Apply and recall **Coil** to see all five turns from above.
