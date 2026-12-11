# MacCad

MacCad is native parametric mechanical CAD for Apple Silicon Macs running macOS 15 or later. Create constrained sketches and editable solid parts, inspect them in Blueprint and Section, and export PDF sheets from associative shop drawings. MacCad opens STEP assemblies and exports AP242 STEP and binary STL.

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

## Screenshots

| Steel flange | Aluminum bracket |
| --- | --- |
| ![MacCad Solid viewport showing a six-hole countersunk flange with the Steel appearance selected](docs/screenshots/steel-flange.png) | ![MacCad Solid viewport showing a rectangular mounting bracket with the Aluminum appearance selected](docs/screenshots/aluminum-bracket.png) |

![Associative bolt-circle shop drawing with orthographic views, a hatched section, and a hole callout](docs/screenshots/bolt-circle-shop-drawing.jpg)

[Product specification](SPEC.md) · [Implementation plan](PLAN.md) · [MIT license](LICENSE)
