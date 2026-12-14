# MacCad

**Make Beautiful Things**

MacCad is open-source parametric CAD for the Mac. Sketch a part, drive an assembly with a single dimension, and see how the light catches a machined edge. Your geometry, saved views and shop drawings live in one editable file.

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)** · [What’s new in 0.7.0](docs/whats-new.md) · [Explore 210 editable models](Examples/README.md)

<a href="Examples/videos/monarch-power-feed.mp4">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/209-monarch-open-drive.png">
    <img src="Examples/videos/monarch-power-feed.gif" width="960" alt="Monarch running in MacCad, followed by a close-up of its three meshing change gears">
  </picture>
</a>

**One motor. 597 editable solids.** Watch the gears turn, the chuck spin and the carriage advance. Open [Monarch Open Drive](Examples/README.md#209-monarch-open-drive) and click **Play Drive**. Double the RPM, [check for collisions](docs/assembly-motion.md#check-for-collisions) or [watch the full machine in HD](Examples/videos/monarch-power-feed.mp4).

| [Take apart a bearing in Photo Studio](Examples/videos/spica-exploded.mp4) | [Inspect a turned shaft](Examples/drawings/monarch-turning.pdf) |
| --- | --- |
| [![Spica's roller bearing under HDR lighting](Examples/screenshots/210-spica-bearing-showcase.png)](Examples/README.md#210-spica-bearing-showcase) | [![Machined shaft with a split retaining ring](Examples/screenshots/206-monarch-precision-shaft.png)](Examples/README.md#206-monarch-precision-shaft) |
| [Orbit the separated parts](Examples/videos/spica-turntable.mp4) and bring the rollers into focus. | Change a taper, [check a fit](docs/shop-drawings.md#try-a-standard-fit-or-a-tolerance-stack) or [dimension a journal](docs/shop-drawings.md#dimension-a-shaft-and-mark-its-inspection-requirements). |

[![Kitalpha Regulator in MacCad Photo Studio, with five exposed gears, polished gold minute marks and a red sweep hand on an emerald dial](Examples/screenshots/168-kitalpha.png)](Examples/README.md#168-kitalpha-regulator)

**Make the dial yours.** Open [Kitalpha Regulator](Examples/README.md#168-kitalpha-regulator) and recall **Saved Views → Emerald dial**. Change the chapter ring from Racing Enamel to Anodized Blue. The same light now falls across a different finish, right down to the gaps between the 60 minute marks.

## Change one dimension

| [Rotanev Herringbone Drive](Examples/README.md#182-rotanev-herringbone-drive) | [Zaurak Flow Bridge](Examples/README.md#185-zaurak-flow-bridge) | [Acamar Cooling Bridge](Examples/README.md#198-acamar-cooling-bridge) |
| --- | --- | --- |
| [![Brass herringbone wheel meshing with two steel pinions](Examples/screenshots/182-rotanev.png)](Examples/README.md#182-rotanev-herringbone-drive) | [![Eight curved brass ducts between blue flanges](Examples/screenshots/185-zaurak.png)](Examples/README.md#185-zaurak-flow-bridge) | [![Thirteen aluminum cooling fins with garnet inlays](Examples/screenshots/198-acamar.png)](Examples/README.md#198-acamar-cooling-bridge) |
| Reverse `helix` from 28° to −28°. All three gears change handedness at once. | Reduce `bow` from 28 to 8 mm. Eight ducts pull inward while the ports stay put. | Change `slope` from 16° to −16°. Each inlay follows its pocket across the bridge. |

## See how it fits together

Take apart the [Solstice R9 radial engine](Examples/README.md#20-solstice-r9) or [slice through its 249 solids](docs/inspection-and-exchange.md#inspect-the-same-part-three-ways).

| Pull the cylinders away from the pistons | Cut through the engine in Blueprint |
| --- | --- |
| [![Exploded radial engine with the pistons exposed and cam ring lifted off the shaft](docs/screenshots/solstice-exploded.png)](docs/inspection-and-exchange.md#exploded-views) | [![Shaded cylinders beside a hatched section through the pistons and connecting rods](docs/screenshots/solstice-blueprint-section.png)](docs/inspection-and-exchange.md#blueprint-and-section) |

**Check the fit before you cut.** [Drive a screw lift](Examples/README.md#try-the-meridian-screw-lift), [find a tight spot between positions](docs/whats-new.md#catch-a-tight-spot-between-sampled-positions), or [compare two configurations](docs/whats-new.md#compare-two-versions-of-a-part).

**Take it to the shop.** [Unfold a rolled hinge](docs/whats-new.md#roll-a-hinge-and-check-its-blank) into a flat DXF, export STEP or STL, or make [shop drawings](docs/shop-drawings.md) that update as you edit. See the [Cyclone exploded assembly PDF](Examples/drawings/cyclone-presentation.pdf).

## AI automation with MCP

Connect your AI client to MacCad’s built-in local [MCP server](docs/mcp.md#connect-a-client). Try this on the [spindle cartridge](docs/mcp.md#spindle-cartridge-walkthrough).

> Widen the mounting bolt circle from 88 to 90 mm. Check the spindle clearance before and after, then export the updated shop drawing.

The spindle kept **1.00 mm** of clearance. [Inspect the resulting PDF](docs/assets/spindle-cartridge-shop-drawing-90-mm.pdf), [try the edit by hand](docs/shop-drawings.md#update-a-bolt-circle-on-a-saved-sheet), or [preview an AI modeling plan](docs/mcp.md#preview-and-apply-a-modeling-plan) before applying it.

## Get started

1. On an **Apple Silicon Mac running macOS 15 or later**, unzip the [Apple-notarized app](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip) and move it to Applications. [Release notes](https://github.com/dshills/MacCad/releases/latest) · [Checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)
2. Choose **Help → Start MacCad Tutorial** or [open an example](docs/getting-started.md#open-an-example) and change a dimension.

## Guides

| Task | Guides |
| --- | --- |
| <a name="build-an-editable-bracket"></a>Start | [First part](docs/getting-started.md) · [Tabs and themes](docs/getting-started.md#choose-tabs-and-a-theme) · [Example gallery](Examples/README.md) |
| Design | [Sketching](docs/sketching.md) · [Solid modeling](docs/solid-modeling.md) · [Sheet metal](docs/solid-modeling.md#fold-and-unfold-sheet-metal) |
| <a name="model-inspect-and-exchange"></a>Test | [Assemblies and motion](docs/assembly-motion.md) · [Inspection and exchange](docs/inspection-and-exchange.md) |
| Present | [Photo Studio](docs/inspection-and-exchange.md#photo-studio) · [Exploded views](docs/inspection-and-exchange.md#exploded-views) · [Shop drawings](docs/shop-drawings.md) |
| <a name="build-and-test"></a><a name="release-qualification"></a>Develop | [MCP automation](docs/mcp.md) · [Build and test](docs/development.md) · [Specification](SPEC.md) · [Plan](PLAN.md) · [MIT license](LICENSE) |
