# MacCad

**Make Beautiful Things**

MacCad is open-source parametric CAD for the Mac. Shape a part from a sketch, check its fit in an assembly, and light it in Photo Studio. Your model, saved views and shop drawings live in one editable file.

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)** · [What’s new in 0.5.0](docs/whats-new.md) · [Explore 164 editable models](Examples/README.md)

[![Solstice R9 in MacCad Photo Studio. Nine finned cylinders and paired copper pipes surround a cobalt crankcase and brass cam ring.](docs/screenshots/solstice-r9.png)](docs/screenshots/solstice-r9.png)

**Recreate this view.** Open [Solstice R9](Examples/README.md#20-solstice-r9) and choose **Saved Views → 10 · Brass and cobalt**. MacCad restores the camera, softbox lighting and midnight backdrop. Explore [all three views](docs/inspection-and-exchange.md#inspect-the-same-part-three-ways) of the same 249 solids, then change `tube_wall` from 1.4 to 1.8 mm to thicken all 18 copper pipes.

| Pull the cylinders away from the pistons | Cut through the engine in Blueprint |
| --- | --- |
| [![Exploded radial engine with the pistons exposed and cam ring lifted off the shaft](docs/screenshots/solstice-exploded.png)](docs/inspection-and-exchange.md#exploded-views) | [![Shaded cylinders beside a hatched section through the pistons and connecting rods](docs/screenshots/solstice-blueprint-section.png)](docs/inspection-and-exchange.md#blueprint-and-section) |

## What would you change first?

| [Ankaa planetary drive](Examples/README.md#157-ankaa-planetary-drive) | [Almach twin helix](Examples/README.md#163-almach-twin-helix) | [Bellatrix indexing loop](Examples/README.md#153-bellatrix-indexing-loop) |
| --- | --- | --- |
| [![Three silver planets between a brass sun and a blue internal gear](Examples/screenshots/157-ankaa.png)](docs/whats-new.md#check-a-planetary-drive) | [![Two hollow tubes winding around a common spindle](Examples/screenshots/163-almach.png)](docs/whats-new.md#wind-a-spring-or-tube) | [![Shoes with copper collars following an oval track](Examples/screenshots/153-bellatrix.png)](docs/whats-new.md#space-parts-along-a-route) |
| Turn the sun 30°. See how far the ring turns and check six gear meshes. | Flare both tubes outward while keeping the same bore and rise. | Add twelve shoes. Their collars and pivots follow them around every bend. |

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
