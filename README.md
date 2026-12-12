# MacCad

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)**

The Apple-notarized app requires an Apple Silicon Mac running macOS 15 or later. Unzip the download and move `MacCad.app` to Applications. [Release notes](https://github.com/dshills/MacCad/releases/latest) · [SHA-256 checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)

MacCad is open-source parametric mechanical CAD. Use it to design brackets, fixtures, enclosures, and turned parts. If a prototype needs a thicker wall or a wider bolt circle, change the dimension and rebuild the part from its editable feature history.

[![Solstice R9 in MacCad Photo Studio, with nine finned cylinders, paired copper pipes and a brass cam ring around a cobalt blue crankcase](docs/screenshots/solstice-r9.png)](docs/screenshots/solstice-r9.png)

**Solstice R9** is a nine-cylinder radial engine study built in MacCad. Pull the cylinders away to reveal the pistons, slice through the cooling fins, or change one dimension to thicken all 18 copper pipes. All three images come from the same [editable model](Examples/20%20Solstice%20R9.maccad). [Try the saved views →](Examples/README.md#20-solstice-r9)

| Exploded view in Photo Studio | Blueprint section through the pistons |
| --- | --- |
| [![Nine cylinders spread around the pistons, with the flange, cam ring and spindle separated along the shaft axis](docs/screenshots/solstice-exploded.png)](docs/screenshots/solstice-exploded.png) | [![Shaded engine on the left and a hatched cut through the pistons, connecting rods and cooling fins on the right](docs/screenshots/solstice-blueprint-section.png)](docs/screenshots/solstice-blueprint-section.png) |

## What you can do

- **Design parts you can revise.** Start with constrained sketches, use named parameters to drive dimensions, and add features such as shells, tapered cuts, bolt circles, and modeled internal or external threads.
- **Check how parts fit.** Use Blueprint and Section to see inside a model. Measure wall thickness and check clearance or interference between bodies, including solids from an imported STEP assembly.
- **Prepare parts for fabrication.** Create PDF shop drawings with orthographic views, sections, and hole callouts that update with the model. Export AP242 STEP for CAD exchange or binary STL for slicing.
- **Learn by doing.** Start the visual tutorial from Help or open an editable example to see how its features were built.

## AI automation with MCP

MacCad includes a local Model Context Protocol (MCP) server that lets an AI client automate the CAD workflow from sketch to shop drawing. Create a model or import STEP geometry, build and revise parametric features, check dimensions and clearances, then save the editable `.maccad` file and export PDF, STEP, or STL.

For example, ask your AI client to change the spindle cartridge’s mounting pitch circle from 88 to 90 mm, check the fit between the spindle and housing, and export an updated drawing. Edits appear in the native MacCad window, where you can review them, undo them, or continue by hand. [Follow the verified spindle cartridge walkthrough](docs/mcp.md#spindle-cartridge-walkthrough).

## Build and test

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. From the repository root, run:

~~~sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
~~~

## Guides

| Guide | What it covers |
| --- | --- |
| <a name="build-an-editable-bracket"></a>[Getting started](docs/getting-started.md) | Start the in-app tutorial from Help or build and save your first bracket |
| [Example models](Examples/README.md) | Open editable models from a first extrusion to the Cyclone reducer and the 249-solid Solstice R9 |
| [Sketching](docs/sketching.md) | Sketch planes, constraints, dimensions, and curve editing |
| [Solid modeling](docs/solid-modeling.md) | Parameters, [sheet metal and flat DXF](docs/solid-modeling.md#fold-and-unfold-sheet-metal), shells, guided lofts, and feature history |
| <a name="model-inspect-and-exchange"></a>[Inspection and file exchange](docs/inspection-and-exchange.md) | Blueprint, Section, ray tracing in Photo Studio, measurements, STEP, and STL |
| [Exploded views](docs/inspection-and-exchange.md#exploded-views) | Group and separate assembly bodies, save the layout, and export Engineering or Presentation PDFs |
| <a name="create-a-shop-drawing"></a>[Shop drawings](docs/shop-drawings.md) | Associative PDF sheets, sections, hole callouts, and print settings |
| [MCP control](docs/mcp.md) | Connect a local MCP client to MacCad for modeling, inspection, and export |
| <a name="release-qualification"></a>[Development and release](docs/development.md) | Build dependencies, testing, scratch cleanup, and release qualification |

[Product specification](SPEC.md) · [Implementation plan](PLAN.md) · [MIT license](LICENSE)
