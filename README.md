<h1 align="center">MacCad · Make Beautiful Things</h1>

<p align="center">
  <a href="docs/assets/maccad-showcase.mp4">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/assets/maccad-showcase.jpg">
      <img width="100%" src="docs/assets/maccad-showcase.webp" alt="Watch a Bronica ETR come apart in MacCad. The prism lifts, the rubber eyecup slides off and the reflex mirror swings up.">
    </picture>
  </a>
</p>

<p align="center">
  <strong><a href="docs/assets/maccad-showcase.mp4">Watch the Bronica ETR film with sound</a></strong> &nbsp; · &nbsp; 40 seconds &nbsp; · &nbsp; 1080p MP4
</p>

<p align="center">
  <strong><a href="https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip">Download MacCad</a></strong> &nbsp; · &nbsp;
  <a href="docs/user-guide.md">User’s guide</a> &nbsp; · &nbsp;
  <a href="Examples/README.md">392 editable examples</a> &nbsp; · &nbsp;
  <a href="docs/mcp.md#connect-a-client">Connect your AI</a> &nbsp; · &nbsp;
  <a href="docs/whats-new.md#maccad-0600">What’s new in 0.60.0</a> &nbsp; · &nbsp;
  <a href="CHANGELOG.md">Changelog</a>
</p>

**MacCad is free, open-source parametric CAD for macOS.** Shape a hull, cut a gear or build a five-axis mill. Drive the assembly, check what clears and take the same model into a dimensioned shop drawing. Work by hand or ask your AI to try a change through the built-in MCP server.

## Will it turn on the first print?

[![Scatto’s planetary gearbox pulled apart to show the crank, gear train, carrier and output shaft](Examples/screenshots/392-scatto-exploded.png)](docs/scatto.md)

[Build Scatto](docs/scatto.md). Turn the crank, follow the three planets around the sun and swap the gear cassette to change the reduction from 4:1 to 3.5:1.

**Try 10,000 fits before you print the gears.** In [Print Reliability](docs/print-reliability.md), replay a tight fit and see what happens when you take 0.08 mm off the pin diameter. Start with practice data or [measure your own printer](docs/print-bench.md).

Machining instead? [Put Veloce through Virtual Production](docs/virtual-production.md). Watch a rotating spindle lose clearance and find the change that recovers it.

## From a camera to a part you can print

The [Bronica ETR in the film](Examples/collections/products.md#362-bronica-etr) started with photos and ten caliper readings. Open the matching **Field Kit** and make a cap for its lens hood.

[![The Bronica Field Kit with a blue slip cap and an amber test gauge](Examples/screenshots/385-bronica-field-kit.png)](docs/field-fit.md)

**Press ⌘K and type what you want to do.** Search for *Python* to change the clearance on both parts. Find *Field Fit* to see where the cap catches. Select the amber gauge and MacCad suggests printing just that piece. Measure it before you spend the filament on the blue cap.

[Open the Bronica Field Kit](Examples/collections/products.md#385-bronica-field-kit) · [Try the new workspace](docs/getting-started.md#find-commands-by-task) · [Check the fit through MCP](docs/mcp.md#scan-studio)

## One script, a family of lathes

[![Fabrica in Pacific blue with the bed extended to 900 mm](docs/screenshots/fabrica-pacific.png)](docs/fabrica.md)

Give [Fabrica](docs/fabrica.md) another **190 mm** between centers. The tailstock travels the full distance, the carriage moves **58.9 mm** and the chuck stays exactly where it was. Open **Script Studio** to see the Python that makes the lathe work. Change a rule, drag the split preview across the machine and apply the whole change in one step.

[Record your own tool](docs/script-studio.md#record-manual-work) · [Build with Python](docs/python-api.md) · [Run a batch through MCP](docs/mcp.md#script-studio)

## Which telescope would you take into the field?

[![Galileo Observatory Mount in Concept Studio, with two eligible designs and two over their limits](docs/screenshots/galileo-concepts.png)](docs/concept-studio.md)

**Expedition** is lighter. **Survey** takes up less room. Orbit four working designs together, see which ones miss the brief and refine your favorite. [Open Galileo](docs/galileo-mount.md) to check the mounting drawing and [drive the telescope](docs/galileo-motor.md).

[Watch Argento II take shape in MacPoly](Examples/videos/358-argento-ii.mp4) · [Try Live Link](docs/macpoly.md) · [Balance a cinema crane](docs/braccio.md)

## Tempesta in motion

[![Watch the Tempesta film. The red and ivory electric superbike under Nightfall lighting.](Examples/screenshots/366-nightfall.webp)](docs/assets/tempesta-film.mp4)

**[Watch the 40-second film with sound](docs/assets/tempesta-film.mp4)** · 1080p

Follow the fork through 48 mm of travel. Watch the fairings lift and the brake discs slide off the wheels. Then [open the same superbike](docs/tempesta.md), [direct your own shot](docs/cinema.md#film-tempesta) or [build a working desktop suspension](docs/tempesta-workshop.md#suspension-demonstrator).

## From a photograph to a fitted part

[![Galileo Ground Glass with its folding shade and focusing screen](Examples/screenshots/359-galileo.webp)](docs/photo-references.md)

**Photo References** lets you design around something you already own. Start with Galileo’s camera back. Trace the adapter plate, find its four mounting holes and turn the opening into an editable ring. Add 0.25 mm of clearance on each side, then print a full-size template to check against the hardware.

[Try Galileo in two minutes](docs/photo-references.md#try-galileo-in-two-minutes) · [See the plate drawing](Examples/drawings/359-plate.pdf) · [Trace it through MCP](docs/mcp.md#trace-and-verify-a-photograph)

## Pick a model and make it yours

<table>
  <tr>
    <td width="50%" valign="top">
      <a href="Examples/collections/transport.md#338-falco"><img src="Examples/screenshots/338-falco.png" alt="Falco drone with four carbon arms and a gimbal camera"></a>
      <br><strong>Falco · Folding drone</strong><br>
      <a href="Examples/videos/338-falco.mp4">Watch the arms fold</a>. Add 12 mm to each rotor’s radius in the <a href="docs/assembly-motion.md#rotor-clearance">clearance check</a> and the gap shrinks from 25 mm to 1 mm. Then <a href="docs/digital-factory.md#check-the-falco-pro-pivot">take apart the Falco Pro hinge</a>.
    </td>
    <td width="50%" valign="top">
      <a href="Examples/collections/products.md#296-argento-rangefinder"><img src="Examples/screenshots/296-notte.webp" alt="Argento rangefinder in black leather with gold lens markings"></a>
      <br><strong>Argento · Rangefinder camera</strong><br>
      <a href="Examples/videos/296-cinema.mp4">Look inside the lens</a>. Turn a <a href="docs/digital-factory.md#make-the-argento-shade">close-focus shade on Vettore</a>, fit it to the camera and follow it through focus.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <a href="Examples/collections/transport.md#273-maranello-grand-prix"><img src="Examples/screenshots/273-maranello.webp" alt="Red Maranello Grand Prix car with a carbon halo and swept front wing"></a>
      <br><strong>Maranello · Grand Prix car</strong><br>
      <a href="docs/assets/maranello-film.mp4">Watch the film</a>. Lift the bodywork, cycle the front suspension or <a href="docs/user-guide.md#lighten-maranellos-rear-wing">lighten the rear wing</a>.
    </td>
    <td valign="top">
      <a href="Examples/collections/transport.md#278-portofino-runabout"><img src="Examples/screenshots/278-portofino.png" alt="Portofino runabout with a polished mahogany deck and exposed V12"></a>
      <br><strong>Portofino · V12 runabout</strong><br>
      <a href="docs/portofino.md">Widen the hull by 40 mm</a>. The deck and windscreen follow while the dashboard instruments keep their size.
    </td>
  </tr>
  <tr>
    <td valign="top">
      <a href="Examples/collections/machine-tools.md#339-torricelli"><img src="Examples/screenshots/339-torricelli.png" alt="Torricelli precision lathe with a digital readout, steel billet and geared headstock"></a>
      <br><strong>Torricelli · Precision lathe</strong><br>
      <a href="docs/toolroom.md">Take the handwheels</a>. Shift gears, engage the half-nut and watch a 40 mm blank become a stepped, threaded shaft.
    </td>
    <td valign="top">
      <a href="Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center"><img src="Examples/screenshots/294-galvani.webp" alt="Galvani machining center with a tool carousel and tilting rotary table"></a>
      <br><strong>Galvani · Five-axis machining center</strong><br>
      <a href="docs/assembly-motion.md#drive-a-five-axis-machining-center">Tilt the table</a>, inspect the impeller fixture and explore the <a href="Examples/drawings/294-assembly.pdf">84-sheet drawing set</a>.
    </td>
  </tr>
</table>

All six models come with [MacCad 0.60.0](https://github.com/dshills/MacCad/releases/tag/v0.60.0). Choose **Help → Example Gallery** to open an editable copy or [browse the collections online](https://maccad.org/examples/).

## Give your AI a CAD workbench

Open **MacCad → Settings → Agents**. Watch a live preview, review edits before they land or let the agent work headlessly. A badge on connected windows shows which client is driving.

> Can we make Maranello’s rear wing spar lighter? Compare 25 sizes under two separate loads, 500 N down and 250 N sideways. Show me how much each one bends before changing the car.

In the [Maranello study](docs/mcp.md#optimize-maranello-under-load), 17 designs met both limits. One saved **121.5 g** and reduced peak deflection from **0.347 to 0.330 mm**. The margin against yielding also fell. [See the tradeoff](docs/user-guide.md#lighten-maranellos-rear-wing) before you choose.

MacCad’s **Model Context Protocol (MCP)** server runs locally. [Connect your AI client](docs/mcp.md#connect-a-client) and run studies offscreen, follow along in [Live Preview](docs/mcp.md#live-preview) or [share the editor](docs/mcp.md#choose-how-maccad-appears).

## Make your first part

[Download the signed, notarized app](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip) for **Apple silicon with macOS 15 or later**. Unzip it, drag MacCad to Applications and choose **Help → Start MacCad Tutorial**.

[Guided tour](docs/getting-started.md#explore-at-your-own-pace) · [Modeling workspace](docs/getting-started.md#navigate-the-adaptive-workspace) · [Release notes](https://github.com/dshills/MacCad/releases/latest) · [Checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)

## Guides

| Task | Start here |
| --- | --- |
| <a name="build-an-editable-bracket"></a>**Model** | [Sketching](docs/sketching.md) · [Trace a photograph](docs/photo-references.md) · [Solids and threads](docs/solid-modeling.md) · [Surfaces](docs/professional-surfaces.md) · [Direct editing](docs/solid-modeling.md#edit-a-face-on-the-model) |
| **Program a model** | [Program the Fabrica lathe](docs/fabrica.md) · [Script Studio](docs/script-studio.md) · [Python API](docs/python-api.md) · [Automate with MCP](docs/mcp.md#script-studio) |
| **Compare designs** | [Galileo](docs/galileo-mount.md) · [Concept Studio](docs/concept-studio.md) · [Toolbox](docs/engineering-toolbox.md) · [Verify a drawing](docs/drawing-verification.md) · [Compare revisions](docs/revision-history.md) · [Run the drive](docs/galileo-motor.md) |
| **Machine Loads** | [Balance Braccio](docs/braccio.md) · [Five bench projects](docs/braccio.md#bench-projects) · [Machine Loads in MCP](docs/braccio.md#run-the-study-through-mcp) |
| **Control** | [Cardano stabilization](docs/cardano.md) · [Five bench builds](docs/cardano-builds.md) · [Tune a motor through MCP](docs/cardano.md#run-it-through-mcp) |
| **Workshop** | [Carrello camera slider](docs/carrello.md) · [Officina](docs/officina.md) · [Physics Playground](docs/playground.md) · [My Workshop](docs/workshop.md) · [Build Books](docs/build-books.md) |
| **Build** | [Browse standard parts](docs/engineering-library.md) · [Fit fasteners](docs/solid-modeling.md#place-fasteners-through-plates) · [Price and resize Banco](Examples/collections/hardware.md#356-banco) |
| <a name="model-inspect-and-exchange"></a>**Engineer** | [Review a battery change](docs/engineering-review.md) · [Mechanical design](docs/mechanical-design.md) · [Gears](docs/advanced-gears.md) · [Joints and motion](docs/assembly-motion.md) · [Structural analysis](docs/inspection-and-exchange.md#solve-a-static-load) |
| **Make** | [Shop drawings](docs/shop-drawings.md) · [Sheet metal](docs/solid-modeling.md#fold-and-unfold-sheet-metal) · [3D printing](docs/print-studio.md) · [Inspection and exchange](docs/inspection-and-exchange.md) |
| **Present** | [MacPoly Live Link](docs/macpoly.md) · [Photo Studio](docs/inspection-and-exchange.md#photo-studio) · [Exploded views](docs/inspection-and-exchange.md#exploded-views) · [Cinema Timeline](docs/cinema.md) |
| **Automate** | [Digital Factory](docs/digital-factory.md) · [Robot Cell](docs/robot-cell.md) · [MCP guide](docs/mcp.md) · [Design studies](docs/mcp.md#design-experiments) · [Check edits before applying](docs/mcp.md#require-a-design-check-before-applying-edits) |
| <a name="build-and-test"></a><a name="release-qualification"></a>**Develop** | [Build and test](docs/development.md) · [Specification](SPEC.md) · [Roadmap](PLAN.md) · [MIT license](LICENSE) |
