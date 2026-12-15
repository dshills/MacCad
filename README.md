<h1 align="center">MacCad · Make Beautiful Things</h1>

<table>
  <tr>
    <td width="67%" rowspan="2">
      <a href="Examples/videos/245-imperial.mp4">
        <picture>
          <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/245-imperial-turret.png">
          <img width="100%" src="docs/assets/maccad-imperial.gif" alt="Imperial indexes the lathe turret by 60°, cuts away the toolholders to reveal the drive, then lifts the assembly apart.">
        </picture>
      </a>
    </td>
    <td width="33%"><a href="Examples/screenshots/245-imperial-exploded.png"><img width="100%" src="Examples/screenshots/245-imperial-exploded.png" alt="Imperial exploded view with six cartridges lifted above the carrier and brass Geneva wheel."></a></td>
  </tr>
  <tr>
    <td><a href="Examples/screenshots/245-imperial-cutaway.png"><img width="100%" src="Examples/screenshots/245-imperial-cutaway.png" alt="Imperial cutaway showing the sectioned toolholders, translucent carrier and reduction gears."></a></td>
  </tr>
</table>

<p align="center">
  <strong><a href="Examples/README.md#245-imperial-turret">Imperial</a></strong> · <a href="Examples/videos/245-imperial.mp4">1080p film</a> ·
  <a href="Examples/screenshots/245-imperial-exploded.png">Exploded view</a> ·
  <a href="Examples/screenshots/245-imperial-cutaway.png">Cutaway</a>
</p>

<p align="center">
  <strong><a href="https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip">Download&nbsp;MacCad</a></strong> &nbsp; · &nbsp;
  <a href="docs/mcp.md#connect-a-client">Connect&nbsp;your&nbsp;AI</a> &nbsp; · &nbsp;
  <a href="Examples/README.md">252&nbsp;editable&nbsp;models</a> &nbsp; · &nbsp;
  <a href="docs/whats-new.md#maccad-0150">What’s&nbsp;new</a>
</p>

**MacCad is free, open-source parametric CAD for macOS.** Design a watch movement, a toolroom lathe or a machine nobody’s built yet. Drag a face yourself, then ask your AI to fit the parts around it. You share one editable model, one native Mac window and one undo history.

## One cartridge, six stations

The locking pin drops, the crank turns the turret **60°** and the pin seats in the next hole. [Imperial](Examples/README.md#245-imperial-turret) packs **399 bodies** into a working lathe turret. [Edit one cartridge](docs/assembly-motion.md#link-all-six-imperial-cartridges) and preview the change at all six stations before you apply it.

[Try Imperial in MacCad 0.15.0](docs/whats-new.md#maccad-0150). Open **245 Imperial Turret** and choose **Motion → Play Drive**. Recall **Mechanism** to see the Geneva wheel under the carrier.

**In the development build** · [Watch Regent](Examples/videos/247-regent.mp4) feed a brass bar, index Imperial and drop the finished part. [Inspect its motion](docs/assembly-motion.md#run-regent) or [ask your AI to design a six-station indexer](docs/mcp.md#design-an-indexer-from-requirements) and compare the alternatives.

<a name="ai-automation-with-mcp"></a>

## Give your AI a CAD workbench

MacCad runs a **Model Context Protocol (MCP)** server locally, right inside the app. With [228 tools in the development build](docs/mcp.md#load-a-smaller-tool-catalog), your AI client can [pick a face from a picture](docs/mcp.md#pick-a-face-from-a-picture), [design a gear train from a ratio](docs/mcp.md#design-a-gear-train-from-a-ratio) and [find the smallest change that frees a jammed part](docs/mcp.md#find-the-smallest-permitted-repair). Preview the result in 3D before you apply it.

Through [MCP](docs/mcp.md#refresh-the-imperial-through-mcp), your AI can also [compare designs under load](docs/mechanical-design.md#rank-designs-across-operating-conditions), [simulate stock removal](docs/solid-modeling.md#simulate-stock-removal) and [direct a Studio movie](docs/inspection-and-exchange.md#animate-the-camera-and-exploded-groups).

**[Atlas Rotary Indexer](Examples/README.md#238-atlas-rotary-indexer)** &nbsp; [Watch it run](Examples/videos/238-atlas-drive.mp4) · [Take it apart](Examples/videos/238-atlas-exploded.mp4) · [Exploded drawing](Examples/drawings/238-atlas-exploded.pdf)

> Fit a larger servo to Atlas. Give it a 60 mm flange, a 48 mm mounting pitch and a 16 mm shaft. Keep the spindle centerline. Can I still get the motor out? Show me before you apply the change.

**The motor slides straight out.** MacCad verified a **106.8 mm** removal path on a copy of Atlas. Both radial gaps in the coupling held at **0.03 mm**, and none of the 111,156 body pairs overlapped in the assembled position. The same MCP session applied the change and exported **28 updated drawing sheets**.

[Original PDF](Examples/drawings/238-atlas-assembly.pdf) · [Revised PDF](Examples/drawings/238-atlas-servo-change.pdf) · [Follow the redesign](docs/mechanical-design.md#resize-the-atlas-servo) · [Run the MCP script](Scripts/atlas-servo.py)

## From a sketch to a toolroom lathe

Revolve a constrained sketch into a shaft. Cut a thread, fit the bearings and mesh the gears. With [Monarch Open Drive](Examples/README.md#209-monarch-open-drive), you can [watch three spindle turns advance the carriage 24 mm](Examples/videos/monarch-power-feed.mp4).

[![Monarch Open Drive in MacCad’s modeling workspace with the three-jaw chuck selected in the assembly tree](docs/screenshots/workspace-monarch.png)](Examples/README.md#209-monarch-open-drive)

Change the stock from **32 to 40 mm** on the [Toolroom Lathe](Examples/README.md#204-monarch-toolroom-lathe). Each jaw opens 4 mm and the live center retracts 32 mm. Follow a balloon on the [exploded drawing](Examples/drawings/monarch-parts-list.pdf) to its entry in the parts list.

The same model drives [associative shop drawings](docs/shop-drawings.md), [section views](docs/inspection-and-exchange.md#blueprint-and-section) and [Photo Studio](docs/inspection-and-exchange.md#photo-studio) renders with ray-traced reflections. Export STEP for a supplier, STL for a printer or a flat DXF for a [folded sheet-metal part](docs/solid-modeling.md#fold-and-unfold-sheet-metal).

## Which one would you build?

[Open any of these models](docs/getting-started.md#open-an-example) in the current release. Every gear, shaft and spoke is yours to change.

<table>
  <tr>
    <th width="50%" align="left"><a href="Examples/README.md#218-aurelia-chronograph">Aurelia · Chronograph</a></th>
    <th width="50%" align="left"><a href="Examples/README.md#214-saros-orrery">Saros · Mechanical solar system</a></th>
  </tr>
  <tr>
    <td><a href="Examples/videos/218-aurelia.mp4">
      <picture>
        <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/218-aurelia.png">
        <img width="100%" src="docs/assets/218-aurelia.gif" alt="Aurelia’s red sweep hand circles the cobalt dials as the balance rocks below.">
      </picture>
    </a></td>
    <td><a href="Examples/videos/saros-orbit.mp4">
      <picture>
        <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/214-saros-orrery.png">
        <img width="100%" src="docs/assets/saros-orbit.gif" alt="Saros carries Earth around the gold Sun while the Moon circles Earth.">
      </picture>
    </a></td>
  </tr>
  <tr>
    <td><a href="Examples/videos/218-aurelia.mp4">Watch the six-second sweep</a>. Halve the balance speed or engrave your initials on the brass plate.</td>
    <td><a href="docs/assembly-motion.md#turn-the-crank-on-saros">Turn the crank</a> through a year in eight seconds. <a href="Examples/screenshots/214-saros-blueprint.png">Cut through the gear stack</a>.</td>
  </tr>
  <tr>
    <td><a name="turn-a-step-file-into-an-editable-part"></a><strong><a href="Examples/README.md#231-proxima-spindle">Proxima · Spindle</a></strong></td>
    <td><a name="see-how-it-fits-together"></a><strong><a href="Examples/README.md#229-hyperion-planetary-drive">Hyperion · Planetary drive</a></strong></td>
  </tr>
  <tr>
    <td><a href="Examples/drawings/231-proxima-turning.pdf"><img width="100%" src="Examples/screenshots/231-proxima.png" alt="Proxima’s turned steel spindle with a tapered nose and three cooling ribs."></a></td>
    <td><a href="Examples/videos/229-hyperion.mp4">
      <picture>
        <source media="(prefers-reduced-motion: reduce)" srcset="Examples/screenshots/229-hyperion.png">
        <img width="100%" src="docs/assets/229-hyperion.gif" alt="Five brass planet gears spin as they orbit Hyperion’s steel sun gear.">
      </picture>
    </a></td>
  </tr>
  <tr>
    <td><a href="docs/mcp.md#recover-an-editable-turning-from-step">Recover the profile from STEP</a>, resize all three ribs together and <a href="Examples/drawings/231-proxima-turning.pdf">print the turning schedule</a>.</td>
    <td><a href="Examples/videos/229-hyperion.mp4">Drive the carrier</a>. Each planet spins twice backward in one orbit. <a href="docs/mcp.md#design-a-planetary-reducer">Design your own reducer</a>.</td>
  </tr>
</table>

<a name="get-started"></a>

## Make your first part

[Download the signed, notarized app](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip) for **Apple silicon with macOS 15 or later**. Unzip it, drag MacCad to Applications and choose **Help → Start MacCad Tutorial**. [Tabs and themes](docs/getting-started.md#choose-tabs-and-a-theme) · [Release notes](https://github.com/dshills/MacCad/releases/latest) · [Checksums](https://github.com/dshills/MacCad/releases/latest/download/SHA256SUMS)

**[Download all 246 examples for v0.15.0](https://github.com/dshills/MacCad/archive/refs/tags/v0.15.0.zip)** · Unzip the repository and open **Examples**. Start with [Atlas](docs/mechanical-design.md#try-the-mechanism) or [build your first bracket](docs/getting-started.md#build-an-editable-bracket).

## Guides

| Task | Start here |
| --- | --- |
| <a name="build-an-editable-bracket"></a>**Model** | [First part](docs/getting-started.md) · [Sketching](docs/sketching.md) · [Solid modeling](docs/solid-modeling.md) · [Direct editing](docs/solid-modeling.md#edit-a-face-on-the-model) · [Guided lofts](docs/solid-modeling.md#loft-between-sketches) · [Threads](docs/solid-modeling.md#model-a-thread) |
| <a name="model-inspect-and-exchange"></a>**Engineer** | [Mechanical design](docs/mechanical-design.md) · [Gears](docs/solid-modeling.md#build-a-spur-gear) · [Joints and motion](docs/assembly-motion.md) · [Tolerances](docs/mcp.md#size-the-tolerances) · [Inspection and exchange](docs/inspection-and-exchange.md) |
| **Automate** | [MCP guide](docs/mcp.md) · [Design studies](docs/mcp.md#design-experiments) · [Compare revisions](docs/mcp.md#match-a-revised-step-plate) · [Check a design before applying](docs/mcp.md#require-a-design-check-before-applying-edits) |
| **Present** | [Photo Studio](docs/inspection-and-exchange.md#photo-studio) · [Blueprint and section](docs/inspection-and-exchange.md#blueprint-and-section) · [Exploded views](docs/inspection-and-exchange.md#exploded-views) · [Shop drawings](docs/shop-drawings.md) · [Movies](docs/assembly-motion.md#export-a-movie) |
| <a name="build-and-test"></a><a name="release-qualification"></a>**Develop** | [Build and test](docs/development.md) · [Specification](SPEC.md) · [Plan](PLAN.md) · [MIT license](LICENSE) |
