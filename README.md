# MacCad

**[Download MacCad for macOS](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip)**

The Apple-notarized app requires an Apple Silicon Mac running macOS 15 or later. Unzip the download and move `MacCad.app` to Applications. [Release notes](https://github.com/dshills/MacCad/releases/latest) · [SHA-256 checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)

MacCad is open-source parametric mechanical CAD for macOS. Sketch a part, build an assembly, and check how it moves. When a prototype needs a thicker wall or a wider bolt circle, change the dimension and rebuild from the editable feature history.

**[Explore what’s new](docs/whats-new.md)** · [Browse 157 editable examples](Examples/README.md) · [Start the in-app tutorial](docs/getting-started.md#start-the-visual-tutorial)

The guides and examples follow the source tree. For features newer than the packaged release, [build MacCad from the same checkout](#build-and-test).

[![Solstice R9 in MacCad Photo Studio, with nine finned cylinders, paired copper pipes and a brass cam ring around a cobalt blue crankcase](docs/screenshots/solstice-r9.png)](docs/screenshots/solstice-r9.png)

**Solstice R9** is a nine-cylinder radial engine study built in MacCad. Pull the cylinders away to reveal the pistons, slice through the cooling fins, or change one dimension to thicken all 18 copper pipes. All three images come from the same [editable model](Examples/20%20Solstice%20R9.maccad). [Try the saved views →](Examples/README.md#20-solstice-r9)

| Exploded view in Photo Studio | Blueprint section through the pistons |
| --- | --- |
| [![Nine cylinders spread around the pistons, with the flange, cam ring and spindle separated along the shaft axis](docs/screenshots/solstice-exploded.png)](docs/screenshots/solstice-exploded.png) | [![Shaded engine on the left and a hatched cut through the pistons, connecting rods and cooling fins on the right](docs/screenshots/solstice-blueprint-section.png)](docs/screenshots/solstice-blueprint-section.png) |

## What you can do

- **Shape a part.** Drive constrained sketches with named parameters. Route a [duct with two guide rails](Examples/README.md#129-canopus-offset-manifold), hollow a curved solid, or model internal and external threads.
- **Develop sheet metal.** Fold, punch, notch, hem, and [curl a sheet around a spindle](Examples/README.md#130-calypso-hinge). Export flat DXF or SVG outlines and CSV bend and punch schedules.
- **Check an assembly.** Connect hinges, sliders, and screw drives. [Check clearance between positions](Examples/README.md#128-acrux-incline-gauge), then inspect the tight spot in Section or Blueprint.
- **Show how it works.** Apply custom finishes, then save camera angles and lighting in Photo Studio. On supported Macs, [trace reflections and shadows](Examples/README.md#121-mirach-shadow-theater).
- **Share the design.** Create shop drawings that update with the model, export exploded assembly PDFs, or send AP242 STEP and binary STL files to other tools.

## AI automation with MCP

MacCad’s local Model Context Protocol (MCP) server lets an AI client edit sketches and features, compare configurations, check motion, and export drawings and Studio images. [Preview a modeling plan](docs/mcp.md#preview-and-apply-a-modeling-plan) before applying it in the native app.

For example, ask your AI client to change the spindle cartridge’s mounting pitch circle from 88 to 90 mm, check the fit between the spindle and housing, and export an updated drawing. Edits appear in the native MacCad window, where you can review them, undo them, or continue by hand. [Follow the verified spindle cartridge walkthrough](docs/mcp.md#spindle-cartridge-walkthrough).

## Build and test

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. Run these commands from the repository root.

~~~sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
~~~

## Guides

| Guide | What it covers |
| --- | --- |
| <a name="build-an-editable-bracket"></a>[Getting started](docs/getting-started.md) | [Choose tabs and a theme](docs/getting-started.md#choose-tabs-and-a-theme), start the tutorial, or build your first bracket |
| [Example models](Examples/README.md) | Open a model, change a dimension, and compare the result with native screenshots |
| [Sketching](docs/sketching.md) | Sketch planes, constraints, dimensions, and curve editing |
| [Solid modeling](docs/solid-modeling.md) | [Shell methods](docs/solid-modeling.md#shell-an-enclosure), [guided lofts](docs/solid-modeling.md#loft-between-sketches), sweeps, patterns, and feature history |
| [Sheet metal](docs/solid-modeling.md#fold-and-unfold-sheet-metal) | Bend allowances, open hems, curls, punch patterns, and flat blanks |
| [Assemblies and motion](docs/assembly-motion.md) | [Joint orientation](docs/solid-modeling.md#connect-bodies-and-check-motion), helical joints, screw drives, adaptive travel checks, and [product configurations](docs/solid-modeling.md#compare-product-configurations) |
| <a name="model-inspect-and-exchange"></a>[Inspection and file exchange](docs/inspection-and-exchange.md) | Blueprint, section properties, clearance groups, [Photo Studio](docs/inspection-and-exchange.md#photo-studio), STEP, and STL |
| [Exploded views](docs/inspection-and-exchange.md#exploded-views) | Group and separate assembly bodies, save the layout, and export Engineering or Presentation PDFs |
| <a name="create-a-shop-drawing"></a>[Shop drawings](docs/shop-drawings.md) | Associative PDF sheets, sections, hole callouts, and print settings |
| [MCP control](docs/mcp.md) | Connect a local MCP client to MacCad for modeling, inspection, and export |
| <a name="release-qualification"></a>[Development and release](docs/development.md) | Build dependencies, testing, scratch cleanup, and release qualification |

[Product specification](SPEC.md) · [Implementation plan](PLAN.md) · [MIT license](LICENSE)
