# MacCad

**Make Beautiful Things**

MacCad is open-source parametric CAD for the Mac. Sketch a part, set a machine in motion and turn the same model into a dimensioned shop drawing or a studio render. Geometry, saved views and drawings live together in one editable file.

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)** · [What’s new in 0.10.0](docs/whats-new.md#maccad-0100) · [Explore 228 editable models](Examples/README.md)

<a href="Examples/videos/218-aurelia.mp4">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/218-aurelia.png">
    <img src="Examples/videos/218-aurelia.gif" width="880" alt="Aurelia Chronograph in MacCad. A red sweep hand crosses two cobalt dials while the brass wheel train and balance move beneath it.">
  </picture>
</a>

**Six seconds. One revolution. 389 editable solids.** Open the [Aurelia Chronograph](Examples/README.md#218-aurelia-chronograph), recall **Nocturne** and choose **Play Drive**. [Halve the balance speed](docs/assembly-motion.md#synchronize-independent-tracks) without changing the sweep hand, engrave your initials or [watch the mechanism in HD](Examples/videos/218-aurelia.mp4).

## Change one dimension

[Drag a face or double-click a bore](docs/solid-modeling.md#edit-a-face-on-the-model) and compare the rebuilt part with a translucent copy of the original.

| [Denebola in Photo Studio](Examples/README.md#213-denebola-spoked-drive) | [Eight-spoke preview in the adaptive workspace](docs/solid-modeling.md#compare-six-and-eight-spokes) |
| --- | --- |
| [![Six-spoke brass wheel between turned steel and cobalt gears](Examples/screenshots/213-denebola-spoked-drive.png)](Examples/screenshots/213-denebola-spoked-drive.png) | [![MacCad showing the proposed eight-spoke wheel and the live gear inspector](docs/screenshots/workspace-denebola.png)](docs/screenshots/workspace-denebola.png) |

**Six spokes or eight?** Switch between **Current** and **Proposed** before committing to a design. The teeth, keyway and neighboring gears stay put. The [adaptive workspace](docs/getting-started.md#navigate-the-adaptive-workspace) brings the editor alongside the model and clears the window for [full-width playback](docs/assembly-motion.md#follow-the-power-feed).

## From the studio to the shop

| [Take apart a bearing in Photo Studio](Examples/videos/spica-exploded.mp4) | [Inspect a turned shaft](Examples/drawings/monarch-turning.pdf) |
| --- | --- |
| [![Spica's roller bearing under HDR lighting](Examples/screenshots/210-spica-bearing-showcase.png)](Examples/README.md#210-spica-bearing-showcase) | [![Machined shaft with a split retaining ring](Examples/screenshots/206-monarch-precision-shaft.png)](Examples/README.md#206-monarch-precision-shaft) |
| [Orbit the separated parts](Examples/videos/spica-turntable.mp4) and bring the rollers into focus. | Change a taper, [check a fit](docs/shop-drawings.md#try-a-standard-fit-or-a-tolerance-stack) or [dimension a journal](docs/shop-drawings.md#dimension-a-shaft-and-mark-its-inspection-requirements). |

[![Kitalpha Regulator in MacCad Photo Studio, with five exposed gears, polished gold minute marks and a red sweep hand on an emerald dial](Examples/screenshots/168-kitalpha.png)](Examples/README.md#168-kitalpha-regulator)

**Make the dial yours.** Open [Kitalpha Regulator](Examples/README.md#168-kitalpha-regulator) and recall **Saved Views → Emerald dial**. Change the chapter ring from Racing Enamel to Anodized Blue. The same light now falls across a different finish, right down to the gaps between the 60 minute marks.

## See how it fits together

Turn the [Saros Orrery](Examples/README.md#214-saros-orrery) through [one Earth year](Examples/videos/saros-orbit.mp4), take apart the [Solstice R9 radial engine](Examples/README.md#20-solstice-r9) or [slice through its 249 solids](docs/inspection-and-exchange.md#inspect-the-same-part-three-ways).

| Pull the cylinders away from the pistons | Cut through the engine in Blueprint |
| --- | --- |
| [![Exploded radial engine with the pistons exposed and cam ring lifted off the shaft](docs/screenshots/solstice-exploded.png)](docs/inspection-and-exchange.md#exploded-views) | [![Shaded cylinders beside a hatched section through the pistons and connecting rods](docs/screenshots/solstice-blueprint-section.png)](docs/inspection-and-exchange.md#blueprint-and-section) |

**Check the fit before you cut.** [Drive a screw lift](Examples/README.md#try-the-meridian-screw-lift), [find a tight spot between positions](docs/whats-new.md#catch-a-tight-spot-between-sampled-positions), or [compare two configurations](docs/whats-new.md#compare-two-versions-of-a-part).

**Take it to the shop.** [Unfold a rolled hinge](docs/whats-new.md#roll-a-hinge-and-check-its-blank) into a flat DXF, export STEP or STL, or make [shop drawings](docs/shop-drawings.md) that update as you edit. Look inside [Riverton’s 228-part spindle](Examples/drawings/199-riverton-assembly.pdf) or see [Cyclone exploded](Examples/drawings/cyclone-presentation.pdf).

**New in 0.10.0** · [Compare design snapshots](docs/getting-started.md#compare-and-restore-designs), [nest seven trays on one sheet](docs/solid-modeling.md#nest-blanks-on-stock), [share a branded assembly in 3D](docs/inspection-and-exchange.md#put-a-decal-on-capella) or [send an entire lathe as verified STEP files](docs/inspection-and-exchange.md#share-a-large-assembly-as-a-step-set).

## AI automation with MCP

Connect your AI client to MacCad’s built-in local [MCP server](docs/mcp.md#connect-a-client). Try this on the [spindle cartridge](docs/mcp.md#spindle-cartridge-walkthrough).

> Widen the mounting bolt circle from 88 to 90 mm. Check the spindle clearance before and after, then export the updated shop drawing.

The spindle kept **1.00 mm** of clearance. [Inspect the resulting PDF](docs/assets/spindle-cartridge-shop-drawing-90-mm.pdf), [try the edit by hand](docs/shop-drawings.md#update-a-bolt-circle-on-a-saved-sheet), or [preview an AI modeling plan](docs/mcp.md#preview-and-apply-a-modeling-plan) before applying it.

**In the development build**, ask your AI client to [find the lightest bronze liner that still fits](docs/mcp.md#choose-a-bore-that-passes-at-the-limits). MacCad rebuilds each candidate at the tolerance limits and shows why each one passed or failed.

## Get started

1. On an **Apple Silicon Mac running macOS 15 or later**, unzip the [Apple-notarized app](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip) and move it to Applications. [Release notes](https://github.com/dshills/MacCad/releases/latest) · [Checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)
2. Choose **Help → Start MacCad Tutorial** or [open an example](docs/getting-started.md#open-an-example). [Download the 224 models for 0.10.0](https://github.com/dshills/MacCad/archive/refs/tags/v0.10.0.zip) and open the **Examples** folder.

## Guides

| Task | Guides |
| --- | --- |
| <a name="build-an-editable-bracket"></a>Start | [First part](docs/getting-started.md) · [Tabs and themes](docs/getting-started.md#choose-tabs-and-a-theme) · [Example gallery](Examples/README.md) |
| Design | [Sketching](docs/sketching.md) · [Solid modeling](docs/solid-modeling.md) · [Gears](docs/solid-modeling.md#build-a-spur-gear) · [Sheet metal](docs/solid-modeling.md#fold-and-unfold-sheet-metal) |
| <a name="model-inspect-and-exchange"></a>Test | [Assemblies and motion](docs/assembly-motion.md) · [Move a joint](docs/assembly-motion.md#move-a-joint-by-hand) · [Inspection and exchange](docs/inspection-and-exchange.md) |
| Present | [Photo Studio](docs/inspection-and-exchange.md#photo-studio) · [Exploded views](docs/inspection-and-exchange.md#exploded-views) · [Shop drawings](docs/shop-drawings.md) · [Assembly drawings](docs/shop-drawings.md#draw-an-assembly) |
| <a name="build-and-test"></a><a name="release-qualification"></a>Develop | [MCP automation](docs/mcp.md) · [Build and test](docs/development.md) · [Specification](SPEC.md) · [Plan](PLAN.md) · [MIT license](LICENSE) |
