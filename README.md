# MacCad

MacCad is open-source parametric mechanical CAD for Apple Silicon Macs running macOS 15 or later. Use it to design brackets, fixtures, enclosures, and turned parts. If a prototype needs a thicker wall or a wider bolt circle, change the dimension and rebuild the part from its editable feature history.

![A stepped aluminum bearing housing with two bolt circles and a steel spindle with a hex drive in the MacCad solid viewport](docs/screenshots/spindle-cartridge.png)

*[Spindle cartridge](Examples/16%20Spindle%20Cartridge.maccad) with counterbored mounting holes and a modeled M24 × 2 thread.*

| Blueprint section | Associative shop drawing |
| --- | --- |
| ![The spindle cartridge split between shaded solids and a hatched section through the housing and threaded shaft](docs/screenshots/spindle-cartridge-section.png) | ![Bearing housing shop drawing with orthographic views, a hatched section, dimensions, two hole callouts, and an isometric inset](docs/screenshots/spindle-cartridge-drawing.png) |

## What you can do

- **Design parts you can revise.** Start with constrained sketches, use named parameters to drive dimensions, and add features such as shells, tapered cuts, bolt circles, and modeled internal or external threads.
- **Check how parts fit.** Use Blueprint and Section to see inside a model. Measure wall thickness and check clearance or interference between bodies, including solids from an imported STEP assembly.
- **Prepare parts for fabrication.** Create PDF shop drawings with orthographic views, sections, and hole callouts that update with the model. Export AP242 STEP for CAD exchange or binary STL for slicing.
- **Learn or automate.** Start the visual tutorial from Help, open an editable example, or connect a local MCP client to create, edit, inspect, and export models.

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
| [Example models](Examples/README.md) | Open native MacCad documents, from a first extrusion to modeled threads and a 100-body assembly |
| [Sketching](docs/sketching.md) | Sketch planes, constraints, dimensions, and curve editing |
| [Solid modeling](docs/solid-modeling.md) | Parameters, modeling commands, body appearances, and feature history |
| <a name="model-inspect-and-exchange"></a>[Inspection and file exchange](docs/inspection-and-exchange.md) | View controls, Blueprint, Section, measurements, STEP, and STL |
| <a name="create-a-shop-drawing"></a>[Shop drawings](docs/shop-drawings.md) | Associative PDF sheets, sections, hole callouts, and print settings |
| [MCP control](docs/mcp.md) | Connect a local MCP client to MacCad for modeling, inspection, and export |
| <a name="release-qualification"></a>[Development and release](docs/development.md) | Build dependencies, testing, scratch cleanup, and release qualification |

[Product specification](SPEC.md) · [Implementation plan](PLAN.md) · [MIT license](LICENSE)
