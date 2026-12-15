# MacCad

**Make Beautiful Things**

MacCad is open-source parametric CAD for the Mac. Sketch a part, set a machine in motion and turn the same model into a dimensioned shop drawing or a studio render. Geometry, saved views and drawings live together in one editable file.

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)** · [What’s new in 0.11.0](docs/whats-new.md#maccad-0110) · [Explore 239 editable models](Examples/README.md)

<a href="Examples/videos/218-aurelia.mp4">
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/218-aurelia.png">
    <img src="Examples/videos/218-aurelia.gif" width="880" alt="Aurelia Chronograph in MacCad. A red sweep hand crosses two cobalt dials while the brass wheel train and balance move beneath it.">
  </picture>
</a>

**Six seconds. One revolution. 389 editable solids.** Open the [Aurelia Chronograph](Examples/README.md#218-aurelia-chronograph), recall **Nocturne** and choose **Play Drive**. [Halve the balance speed](docs/assembly-motion.md#synchronize-independent-tracks) without changing the sweep hand, engrave your initials or [watch the mechanism in HD](Examples/videos/218-aurelia.mp4).

## Turn a STEP file into an editable part

[![Proxima spindle with turned bearing seats, cooling ribs and a tapered nose in MacCad Photo Studio](Examples/screenshots/231-proxima.png)](Examples/README.md#231-proxima-spindle)

Open the [Proxima STEP file](Examples/exchange/231-proxima.step) and choose [**Model → Recover Turning…**](docs/solid-modeling.md#recover-a-turned-part-from-step). MacCad rebuilds the profile and checks the solid against the original. Change one diameter from 66 to 67 mm and all three cooling ribs grow together. [Explore the section](Examples/studies/231-proxima.html) or [read the four-sheet turning drawing](Examples/drawings/231-proxima-turning.pdf).

## See how it fits together

| [Watch Hyperion run](Examples/videos/229-hyperion.mp4) | [Watch Janus come apart](Examples/videos/230-janus.mp4) |
| --- | --- |
| [![Five brass planet gears around the Hyperion sun gear](Examples/screenshots/229-hyperion.png)](Examples/README.md#229-hyperion-planetary-drive) | [![Janus captive brass slide with a red cross key and steel keeper](Examples/screenshots/230-janus.png)](Examples/README.md#230-janus-captive-slide) |
| [Drive the carrier](docs/assembly-motion.md#drive-a-planet-carrier). Watch each planet spin twice backward as it makes one orbit. | [Run Design Checks](docs/assembly-motion.md#review-design-checks). A key can fit perfectly when assembled and still trap the slide at the exit. |

[Drag a face](docs/solid-modeling.md#edit-a-face-on-the-model), [section an engine](docs/inspection-and-exchange.md#inspect-the-same-part-three-ways) or [unfold a sheet metal hinge](docs/whats-new.md#roll-a-hinge-and-check-its-blank). Take the result to the shop with [associative drawings](docs/shop-drawings.md), flat DXF, STEP or STL.

## AI automation with MCP

Connect your AI client to MacCad’s [built-in local MCP server](docs/mcp.md#connect-a-client). Try this on a copy of [Janus](Examples/README.md#230-janus-captive-slide) with a 14.4 mm key.

> Run the saved withdrawal check at both tolerance limits. Show me where the key jams. Find the smallest change in 0.1 mm steps that lets the slide come out. Preview it and wait for me to approve.

The widest key measures **14.55 mm** at a **14.5 mm** opening. [Compare the 14.3 mm repair](Examples/studies/230-janus.html) or [follow the MCP walkthrough](docs/mcp.md#find-the-smallest-permitted-repair).

MacCad can also [design a reducer from a ratio](docs/mcp.md#design-a-gear-train-from-a-ratio), [compare supplier revisions](docs/mcp.md#match-a-revised-step-plate) and [design an adapter that fits both bolt circles](docs/mcp.md#design-an-adapter-between-two-bolt-circles).

**In development** · [Drive the 472-body Atlas Rotary Indexer](Examples/README.md#238-atlas-rotary-indexer) and [resize its servo through MCP](docs/mechanical-design.md#resize-the-atlas-servo). Check the fit and withdrawal path before regenerating the shop drawings.

## Get started

1. On an **Apple Silicon Mac running macOS 15 or later**, unzip the [Apple-notarized app](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip) and move it to Applications. [Release notes](https://github.com/dshills/MacCad/releases/latest) · [Checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)
2. Choose **Help → Start MacCad Tutorial** or [open an example](docs/getting-started.md#open-an-example). [Download the 234 models for 0.11.0](https://github.com/dshills/MacCad/archive/refs/tags/v0.11.0.zip) and open the **Examples** folder.

## Guides

| Task | Guides |
| --- | --- |
| <a name="build-an-editable-bracket"></a>Start | [First part](docs/getting-started.md) · [Tabs and themes](docs/getting-started.md#choose-tabs-and-a-theme) · [Example gallery](Examples/README.md) |
| Design | [Sketching](docs/sketching.md) · [Solid modeling](docs/solid-modeling.md) · [Gears](docs/solid-modeling.md#build-a-spur-gear) · [Mechanical design](docs/mechanical-design.md) · [Sheet metal](docs/solid-modeling.md#fold-and-unfold-sheet-metal) |
| <a name="model-inspect-and-exchange"></a>Test | [Assemblies and motion](docs/assembly-motion.md) · [Move a joint](docs/assembly-motion.md#move-a-joint-by-hand) · [Inspection and exchange](docs/inspection-and-exchange.md) |
| Present | [Photo Studio](docs/inspection-and-exchange.md#photo-studio) · [Exploded views](docs/inspection-and-exchange.md#exploded-views) · [Shop drawings](docs/shop-drawings.md) · [Assembly drawings](docs/shop-drawings.md#draw-an-assembly) |
| <a name="build-and-test"></a><a name="release-qualification"></a>Develop | [MCP automation](docs/mcp.md) · [Design studies](docs/mcp.md#design-experiments) · [Build and test](docs/development.md) · [Specification](SPEC.md) · [Plan](PLAN.md) · [MIT license](LICENSE) |
