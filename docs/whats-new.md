# What’s new in MacCad

[MacCad README](../README.md) · [Changelog](../CHANGELOG.md) · [0.60.0](#maccad-0600) · [0.58.0](#maccad-0580) · [0.57.0](#maccad-0570) · [0.56.0](#maccad-0560) · [0.54.0](#maccad-0540) · [0.53.0](#maccad-0530) · [0.52.0](#maccad-0520) · [0.51.0](#maccad-0510) · [0.50.0](#maccad-0500) · [0.48.0](#maccad-0480) · [0.47.0](#maccad-0470) · [0.46.0](#maccad-0460) · [0.45.0](#maccad-0450) · [0.44.0](#maccad-0440) · [0.43.0](#maccad-0430) · [0.42.0](#maccad-0420) · [0.41.0](#maccad-0410) · [0.40.0](#maccad-0400) · [0.39.0](#maccad-0390) · [0.38.0](#maccad-0380) · [0.37.0](#maccad-0370) · [0.36.0](#maccad-0360) · [0.35.0](#maccad-0350) · [0.34.0](#maccad-0340) · [0.33.0](#maccad-0330) · [0.32.0](#maccad-0320) · [0.31.0](#maccad-0310) · [0.30.0](#maccad-0300) · [0.29.0](#maccad-0290) · [0.28.0](#maccad-0280) · [0.27.0](#maccad-0270) · [0.26.0](#maccad-0260) · [0.25.0](#maccad-0250) · [0.24.0](#maccad-0240) · [0.23.0](#maccad-0230) · [0.22.0](#maccad-0220) · [0.21.0](#maccad-0210) · [0.20.0](#maccad-0200) · [0.19.0](#maccad-0190) · [0.18.0](#maccad-0180) · [0.17.0](#maccad-0170) · [0.16.0](#maccad-0160) · [0.15.0](#maccad-0150) · [0.14.0](#maccad-0140) · [0.13.0](#maccad-0130) · [0.12.0](#maccad-0120) · [0.11.0](#maccad-0110) · [0.10.0](#maccad-0100) · [0.9.0](#maccad-090) · [0.8.0](#maccad-080) · [0.7.0](#maccad-070) · [0.6.0](#maccad-060) · [All examples](../Examples/README.md)

## MacCad 0.60.0

**Build 63** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.60.0) · [Build Scatto](scatto.md) · [Study a spindle](virtual-production.md) · [Print the four new lessons](../output/pdf/MacCad-Users-Guide.pdf#page=362)

### Find the fit that stops the gearbox

[![Scatto with a hand crank and three planetary gears](../Examples/screenshots/392-scatto.png)](scatto.md)

1. In **Help → Example Gallery**, open **392 Scatto Planetary Gearbox**. Choose **File → Print Studio… → Print Reliability…**. Select **Planet 1** and **Carrier**.
2. Use **As modeled (+Z)** and enable **Practice · synthetic readings**. Choose **Run virtual prints**. Replay unit 3 to see how a 0.50 mm gap falls below 0.38 mm.
3. [Review the 8.92 mm pin](print-reliability.md) in Script Studio. After applying the change to a copy, replan and measure again. The gap grows to 0.54 mm. All 10,000 practice fits now pass. Test a physical sample before committing to the full print.

[Five smaller projects](print-bench.md) start with a calibration plate. Measure the frame, pin, bore and first-layer spread to build a fingerprint for your printer. Try the vise, ratchet, iris lens cap or tool organizer. The six new printable projects include 14 downloadable 3MF plates.

### Check a batch of machined parts

Open **386 Veloce High-Speed CNC Spindle Cartridge** and choose **Model → Virtual Production…**. Run **Matched spacers**, then [add the moving deflector](virtual-production.md#watch-a-clearance-disappear). The practice lot has 578 spacer rejects. A further 1,423 builds miss the sampled clearance requirement. Increase the deflector gap from 0.025 to 0.050 mm to see which rejects disappear.

Use [MCP for Virtual Production](virtual-production.md#run-it-through-mcp) or [run a print study](print-reliability.md#run-it-through-mcp) in a headless session. Clicking MacCad in the Dock opens a separate workspace while that session keeps running.

## MacCad 0.58.0

**Build 62** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.58.0) · [Try the workspace](getting-started.md#find-commands-by-task) · [Search through MCP](mcp.md#learn-with-maccad) · [Print the two new lessons](../output/pdf/MacCad-Users-Guide.pdf#page=359)

Press **⌘K** and type *studio*. See all five studios together, with their menu locations. Use the arrow keys and Return to open one. To browse by task, choose **Tools** in the navigator and pick **Design**, **Assemble**, **Analyze**, **Manufacture** or **Present**. Your camera and selection stay in place.

[![Find Command showing studio tools and a prerequisite for exporting a Studio PNG](screenshots/command-center-studios.png)](getting-started.md#find-commands-by-task)

### Try a change that travels with the model

1. In **Help → Example Gallery**, find **385 Bronica Field Kit**. Choose **Open copy in Script Studio**. Review the recipe, choose **Preview**, set **Clearance per side** to **0.50 mm** and apply it.
2. Close the sheet, press **⌘K** and type *Field Fit*. Choose **Use kit values**. The proposed opening is **96.37 × 82.08 mm**. A **10 mm** seat includes both planes of the modeled rim. [Check the corners](field-fit.md#catch-a-corner-that-binds) before relying on those spans.
3. Select **Test gauge**. Under **Suggested**, open [Print Studio](print-studio.md#print-just-the-gauge). The plan now starts with just the gauge. Measure the printed part to check the real fit.

For a drawing exercise, add a through-hole to **01 First Plate**. Open a [shop drawing](shop-drawings.md) and try **Locate hole** to place the missing edge dimensions. Check the preview before saving the layout.

## MacCad 0.57.0

**Build 61** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.57.0) · [Field Fit](field-fit.md) · [MCP walkthrough](mcp.md#scan-studio)

Open **Help → Example Gallery → 385 Bronica Field Kit**. The camera hood measured 95.37 × 81.08 mm. Give it 0.35 mm of room on each side, then try an 8 mm inside corner in **File → Scan Studio → Field Fit**. The width and height still work, but the corner overlaps the modeled rim by 0.75 mm.

[![Field Fit marking the corner with the least clearance](screenshots/bronica-field-fit.png)](field-fit.md#catch-a-corner-that-binds)

Choose **Use 5.350 mm radius** to restore the requested gap on the reference. The hood’s corner shape and seating depth are estimates. Print the short gauge first. Record its actual opening and MacCad can compensate independently for width and height on the next print.

[Start with your own photographs](field-fit.md#begin-with-photographs) and calibrate a known span. The photos stay on your Mac. The document stores the resulting point cloud. Choose **File → Export for iPhone AR…** to see the model at scale in Quick Look.

## MacCad 0.56.0

**Build 60** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.56.0) · [Python API](python-api.md) · [Run scripts over MCP](mcp.md#script-studio) · [Print the nine new lessons](../output/pdf/MacCad-Users-Guide.pdf#page=327)

**Stretch a lathe.** In **Help → Example Gallery**, open **384 Fabrica**. Choose **Model → Script Studio…**, click **Preview** and change **Between centers** from 710 to 900 mm. In **Split**, line up the headstock and drag the divider to see what moved. Follow [the Fabrica exercise](fabrica.md) to change the rule that positions the tool.

[![Fabrica source, controls and preview in Script Studio](screenshots/fabrica-script-studio.png)](script-studio.md)

**Make a reusable tool.** [Record a modeling operation](script-studio.md#record-manual-work), edit its Python source and compare variants before committing to a size. Script Studio uses [Python 3.9 or newer installed on your Mac](python-api.md#use-the-native-application-from-trusted-python). You can open saved solids without Python. Opening a document never runs its script.

**Pack an observatory.** Open **383 Galileo Observatory Mount** and choose **Model → Concept Studio…**. Rank by mass, then footprint. The star moves from Expedition to Survey. Orbit the five views together and [refine a single dimension](concept-studio.md). Use **Back** to recover your earlier selection. Preview a passing design, then apply it in one undoable step.

[![Compare Galileo sizes against the original](screenshots/galileo-concepts.png)](galileo-mount.md)

**Follow the evidence.** Find the next operation in the [Engineering Toolbox](engineering-toolbox.md). [Compare the base drawing](drawing-verification.md) to the solid, change the pilot bore and recheck it. [Compare revisions](revision-history.md) or restore an independent copy. The [Galileo MCP walkthrough](galileo-mount.md#run-the-review-through-mcp) shows how to follow the same edits with an agent.

**Faster geometry checks.** MacCad can calculate mass properties directly for round stock and constant-section prisms. Removal checks can prove a collision without constructing the intersection solid. Ambiguous cases still use the full solid calculation.

## MacCad 0.54.0

**Build 59** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.54.0) · [Watch Argento II](../Examples/videos/358-argento-ii.mp4) · [Run both apps through MCP](mcp.md#link-argento-ii-to-macpoly) · [Print pages 323–326](../output/pdf/MacCad-Users-Guide.pdf#page=323)

**Shape the grip of a camera.** Open **Help → Example Gallery** and search for **358**. Tilt the display on [Argento II](../Examples/collections/products.md#358-argento-ii) or change `shade_depth` from 2.4 to 8.4 mm. The hood moves 6 mm while the optics stay in place.

[![Review the proposed grip and teal deck in MacCad](screenshots/live-link-review.png)](macpoly.md)

**Take the camera into MacPoly.** Choose **File → MacPoly Live Link…** and give sculpt access to **Palm rest**. Try a 1.5 mm lift and a teal deck. Compare the proposed shape against the original and check the surface error in MacCad. Apply both changes together or discard them. [Follow the Live Link walkthrough](macpoly.md) with a separate installation of MacPoly.

**Choose how your agent works.** Open [Settings → Agents](mcp.md#connect-a-client), select a mode and reconnect your client. Headless keeps your desktop clear. Live Preview lets you watch, Review asks for approval and Interactive lets you edit alongside the agent. A title bar badge shows the name the connected MCP client reports.

## MacCad 0.53.0

**Build 56** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.53.0) · [Braccio](braccio.md) · [Five bench projects](braccio.md#bench-projects) · [Machine Loads in MCP](braccio.md#run-the-study-through-mcp)

**Balance a cinema crane.** Add 6 kg to the camera on Braccio. Choose **Model → Machine Loads…** and jump to the first overloaded pose. The crane stays upright, but the elevation drive exceeds its 50 N·m limit. Keep the pivot fixed and move the counterweight 250 mm back. Peak torque drops from 100.79 to 23.24 N·m. Compare the bearing loads before saving the study. These sampled results help compare designs and do not certify a physical build.

**Try the adaptive workspace.** Tools change as you move between modeling, inspection, Studio and motion. In a narrow window, use command search to reach drawing review and PDF export.

[Find a command](getting-started.md#navigate-the-adaptive-workspace), [correct a preview](solid-modeling.md#preview-and-apply) or [review a drawing](shop-drawings.md#create-a-shop-drawing). On **First Plate**, press **⌘K** and run **Hole**. Click the surface to place the center, or select **Top · +Z** and press **Use Face**. Try the same picker with **Sketch on Face** and **Engrave Text**.

## MacCad 0.52.0

**Build 55** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.52.0) · [Cardano guide](cardano.md) · [Five bench projects](cardano-builds.md) · [Print pages 290–299](../output/pdf/MacCad-Users-Guide.pdf#page=290)

### Cardano · Hold the horizon

Open **Help → Example Gallery → 376 Cardano**. Run **Model → Experience…**, switch to **Lens** and pause at 3.2 seconds. Switch **Control** off and on. The handles stay at the same angle while the horizon changes.

[![Cardano with control off and on](screenshots/cardano-comparison.png)](assets/cardano-comparison.mp4)

[Watch the eight-second comparison](assets/cardano-comparison.mp4). During the simulated move, the camera’s RMS rotation fell from 12.08° on a rigid mount to 1.33° with feedback. Export both runs together from **File → Export Animation…**.

- **Set a target.** Command a position or speed during playback. Follow the encoder, current and torque traces to see how the motor responds.
- **Load the mechanism.** Add a moving support, torque pulse or payload. Try the five bench projects, from a leveling platform to a vibration isolator.
- **Choose a drive.** Compare motors and reductions under a current limit, or fit damping to a recorded CSV. [Run the studies through MCP](cardano.md#run-it-through-mcp) and preview a candidate before saving.

These experiments use simulated sensors and specified drive parameters. The included Quiete CSV is synthetic. Check the hardware separately before building.

## MacCad 0.51.0

**Build 54** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.51.0) · [Print the Carrello lesson on pages 285–289](../output/pdf/MacCad-Users-Guide.pdf#page=285)

### Carrello · One move, two cameras

Open **370 Carrello** from **Help → Example Gallery**, choose **Experience** and press **Run**. Watch the head follow the wheel as the sled travels down the rail. Switch to **Lens** to see the orange pointer turn from the moving camera. [Export both angles](carrello.md#take-the-shot) for a synchronized pair of 12-second movies.

[![Carrello playing in the Experience workspace](screenshots/carrello-experience.png)](carrello.md)

- **Tune the drive.** Set a 580 mm travel target and a 2 A peak current limit. [Compare five reductions](carrello.md#compare-reductions), try a passing setup and check the trace as the travel switch cuts power.
- **Bring in measurements.** [Import an ELab motor](carrello.md#exchange-a-motor-with-elab) and send back a copy with the load. [Calibrate the model](carrello.md#calibrate-from-a-measurement) against a measured run.
- **Explore an impact.** Open [369 Corsa Impact Bench](carrello.md#try-the-impact-bench) and follow both carriages through contact. The gallery now includes 369 models in 22 collections.
- **Automate the experiment.** [Use MCP](carrello.md#run-it-through-mcp) to change a cue, compare trials and render the shot from either camera.

### Faster simulation and playback

On the M4 Pro, the Carrello simulation at 241 samples went from 18.05 ms to 0.50 ms. In the final rendering comparison, median frame completion fell from 6.53 to 4.82 ms on the bench and from 4.52 to 3.47 ms on board. All 576 proof frames matched byte for byte. [See the benchmarks and their limits](../Tests/Acceptance/Carrello.md).

## MacCad 0.50.0

**Build 53** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.50.0) · [Print the Tempesta lessons on pages 259–269](../output/pdf/MacCad-Users-Guide.pdf#page=259) · [Print the Officina lessons on pages 270–284](../output/pdf/MacCad-Users-Guide.pdf#page=270)

### Officina · Spin it, weigh it, build it

[![Officina with six stations on the workbench](../Examples/screenshots/368-officina.png)](officina.md)

Open **368 Officina** in **Help → Example Gallery**. Choose **Model → Physics Playground** and release the lathe spindle. Watch the idler turn backwards, change damping and compare the coast times. Try the same experiment [through MCP](officina.md#run-it-through-mcp).

1. Switch to **367 Officina Flywheel**. In [My Workshop](workshop.md), remove one M6 washer from inventory. Read the shortage, then restore the washer.
2. Set a **140 g** limit. [Compare five wheels](officina.md#compare-five-wheels) with the same camera and lighting. The two smallest hole sizes leave too much material. Check each estimate before choosing a design.
3. [Make a Build Book](build-books.md) for the chosen revision. Export the illustrated assembly sequence, parts list, full-size template and STEP model. Check the template scale before cutting.

[Open the sample book](../Examples/drawings/367-build-book.pdf) · [Get the original manufacturing kit](../Examples/exchange/367-officina.zip) · [See the six practice parts](officina.md#parts-to-study-at-the-bench)

### Tempesta · From a surface to a superbike

[![Watch the Tempesta film with the bike in its low front view](../Examples/screenshots/366-apex.webp)](assets/tempesta-film.mp4)

[Watch Tempesta in motion](assets/tempesta-film.mp4) · [Follow the film in MacCad](tempesta.md#follow-the-film) · [Edit the camera move](cinema.md#film-tempesta)

- [Fair the tank crown](professional-surfaces.md#fair-the-crown-of-tempesta) while holding its rim and limiting pole movement to 0.5 mm.
- [Plan the front brake hose](tempesta.md#estimate-the-hose-cut). Check how slack and rounding turn a 338.20 mm route into a 365 mm cut.
- [Measure the rear shock](tempesta.md#bank-into-a-turn). Inspect the shortest pose and see when the mounts cross a limit.

[Build a bench project](tempesta-workshop.md) · [Replay the design checks with MCP](mcp.md#measure-tempesta-through-mcp)

## MacCad 0.48.0

**Scan Studio and Bronica ETR** · Build 51 · December 2026 · [Print the workshop on pages 252–258](../output/pdf/MacCad-Users-Guide.pdf#page=252)

[![Exploded Bronica ETR with the finder and rubber eyecup separated](../Examples/screenshots/362-system.webp)](../Examples/collections/products.md#362-bronica-etr)

Start with **362 Bronica ETR**. Apply **Finder** and recall **Rear window**. Switch to **Bare finder** to remove the rubber cup without moving the glass. Apply **Field kit** to [change the hood and restore the measured depth](scan-studio.md#measure-a-bronica-etr).

To practice with a synthetic scan, try Forma.

1. Open **360 Forma Camera Rig** from the Example Gallery. Recall **Dock** and change `shoe_thickness` from 6 to 8 mm. Reset it before checking against the [reference mesh](../Examples/references/360-shoe.obj). Try the **Packed** and **Closed** configurations to see how the operator display, carry handle and lens fit in the case.
2. Open **361 Forma Fit Study**. In **File → Scan Studio…**, [compare the insert with the receiver](scan-studio.md#try-the-fit-in-two-minutes). Look for contact under the shoe and clearance along its sides.
3. [Register two observations](scan-studio.md#align-two-scans), preview a fitted cover and try a small section first. The [MCP workflow](mcp.md#scan-studio) uses the same scans and geometry operations.

## MacCad 0.47.0

**Photo References and Galileo Ground Glass** · Build 50 · December 2026

[![Galileo camera back with the shade opened over the focusing screen](../Examples/screenshots/359-galileo.webp)](../Examples/collections/products.md#359-galileo-ground-glass)

Choose **Help → Example Gallery → 359 Galileo Ground Glass**. Open **File → Photo References…** and choose the adapter silhouette. Click **Trace → Find Contours** to find the plate, its aperture and four holes. Select just the aperture and [make a fitted ring](photo-references.md#trace-and-build). A 0.25 mm clearance on each side takes the opening from 56 × 44 mm to about 56.5 × 44.5 mm.

- [Calibrate a photo](photo-references.md#calibrate-your-own-image) with one known length or the four corners of a rectangle. Match points across two perpendicular views to create an editable 3D sketch.
- [Compare measurements](photo-references.md#check-a-fit) from images, drawings and calipers. Try recording 81 mm for Galileo’s 80 mm mount pitch and inspect the conflict.
- Compare a projected solid with the trace. Inspect missing and extra material in the overlay, or [print the template](../Examples/drawings/359-template.pdf) at actual size and check its 50 mm scale bar. Galileo uses synthetic references. Measure a real camera’s mount and focusing plane before making hardware.
- [Repeat the workflow through MCP](mcp.md#trace-and-verify-a-photograph). Preview the proposed part, check the contours and export the proof on a disposable copy.

Large assemblies respond faster when filtering the navigator and choosing bodies to move. Nested STEP exports retain their parent components. [Cutter access](precision-inspection.md#plan-a-propeller-setup) marks uncertain contacts in violet and excludes them from suggested setups.

## MacCad 0.46.0

**Engineering Review and Falco Pro II** · Build 49 · December 2026

[![Falco Pro II separated into service groups](../Examples/screenshots/357-service.png)](../Examples/drawings/357-service.pdf)

Open **Help → Example Gallery → 357 Falco Pro II**. In **Model → Engineering Review…**, choose `pack_width`, enter **40** and click **Compare**. Inspect the red volume at either rail, then reset to the original 38 mm case. [Follow the review](engineering-review.md) or [ask your MCP client to find and test a correction](mcp.md#review-a-battery-change).

- **While editing**, click the preview badge to see which changed parts created or cleared an overlap. Record an intentional fit with a reason. Changes to the geometry can reopen it for review.
- **At the bench**, [release the latch and remove the battery](assembly-motion.md#check-a-service-route). Reverse the verified moves for installation. Compare the [assembly section and parts list](../Examples/drawings/357-assembly.pdf) with the [individual drawings](../Examples/collections/transport.md#357-falco-pro-ii).
- **Before machining**, [save a tolerance stack](precision-inspection.md#compare-matched-races-and-save-a-stack) and see how a shared setup changes estimated yield. [Check cutter access, remaining wall thickness and empty screw seats](solid-modeling.md#try-the-checks-on-two-parts).

With the arms deployed, use **Compound Motion** to turn the blades. Park the blades at **Drive 0°** before folding the arms. The model lets you explore conflicting positions. [See what the motion checks cover](../Tests/Acceptance/Engineering-Review.md#mod-128--mcp-and-the-flagship).

## MacCad 0.45.0

**Engineering Library and Banco** · Build 48 · December 2026

[![Banco separated into service groups](../Examples/screenshots/356-banco-service.png)](../Examples/drawings/356-banco-presentation.pdf)

Choose **Help → Example Gallery** and open **356 Banco**. Under **File → Parts List… → Purchasing…**, find the six long T40 rails and the ten drawer slides. [Switch from Workshop to Garage](engineering-library.md#fit-the-bench-to-the-room). Each rail loses 250 mm, and the extra drawer adds two slides. Export **Cut** and **Buy** separately to take one list to the saw and the other to your supplier.

In **File → Part Library…**, search **Standard Parts** for an M6 socket screw. Turn the preview, change the finish and star the screw. Your saved designs are still in **My Parts**. For a plate with holes, [place matching fasteners](solid-modeling.md#place-fasteners-through-plates) and check grip and clearance before applying.

[Use the library through MCP](mcp.md#find-and-place-standard-parts) or [compare rebuild times](../Tests/Acceptance/Engineering-Library.md#banco-performance-pass). Catalog dimensions are nominal. Verify tolerances and ratings against the parts you plan to buy.

## MacCad 0.44.0

**Designed to be built** · Build 47 · December 2026

[![Falco Pro with its folding arm hardware exposed](../Examples/screenshots/355-service.png)](../Examples/drawings/355-assembly.pdf)

Open **Help → Example Gallery**, search for **355 Falco Pro** and recall **Pivot**. [Measure the pin and sleeve](digital-factory.md#measure-the-fit-before-changing-a-part). Change `sleeve_bore` from 8.06 to 8.02 mm. Under the exercise’s tolerances, minimum radial clearance falls from +0.01 to −0.01 mm. Restore the bore before continuing.

[Check the remaining stock](digital-factory.md#catch-an-outdated-operation) before and after turning. Change the pin diameter instead and find the finishing pass that still targets the old dimension. [Review the change through MCP](mcp.md#review-a-falco-pro-design-change) or [follow the service sequence](digital-factory.md#follow-the-service-sequence) with the part drawings.

[See fixes and performance measurements](../CHANGELOG.md) for document saves, model history and large assemblies.

## MacCad 0.43.0

**Digital Factory** · Build 46 · December 2026

[Follow Vettore](digital-factory.md) as it grips a tube, turns an Argento shade, hands it between spindles and checks it at the gauge. Scrub back through the cuts, export the stock or compare the 38.49-second program with the same operations in series.

[Eight editable examples](../Examples/collections/factory.md) cover automatic workholding, milling and turning, probe checks, synchronized operations, solid collisions and process comparisons. The [MCP walkthrough](mcp.md#run-a-machining-cycle) uses the same programs and units as the workspace.

[Fit the shade on Argento](digital-factory.md#make-the-argento-shade) and check its clearance while focusing. Explore the [removable tool cartridge on Torricelli](toolroom.md#set-the-t16-cutting-edge-on-center) and the [new Galvani fixture](../Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center).

## MacCad 0.42.0

**Robot Cell** · Build 45 · December 2026

[![Volta Industrial Robotics Cell](../Examples/thumbnails/346.jpg)](robot-cell.md)

Open **Help → Example Gallery**, search for **Volta** and click **Robot Cell → Play cycle**. Watch the gripper deliver a billet through the machine door and retrieve it for inspection. Pause, drag the tool to plan a move, then compare the [5 and 10 mm clearance checks](robot-cell.md#find-the-clearance-limit).

The [seven robotics examples](../Examples/collections/robotics.md) cover joint limits, service loops, signal gates and workpiece transfers. Use [MCP](mcp.md#rehearse-a-robot-cell) to edit setups, rehearse paths, read diagnostics and capture poses.

## MacCad 0.41.0

**Example Gallery and faster assembly previews** · Build 44 · December 2026

[![The offline gallery with Torricelli, Argento, Falco, Maranello, Portofino and Galvani](screenshots/example-collections.png)](../Examples/README.md)

Open **Help → Example Gallery**, choose **Machine tools** and search for **metal lathe**. Open a copy of [Torricelli](toolroom.md) and recall **Chuck**. Orbit the model, then pause to let Photo Studio refine the reflections.

- **Explore 339 editable models** in [20 collections](../Examples/README.md#browse-by-collection). Browse offline or [download a single design](https://maccad.org/examples/) with its linked sources.
- **Search by number or subject.** Try `#339`, `folding drone` or `camera`. [MCP](mcp.md#learn-with-maccad) exposes the same collection IDs, featured models and filters through `maccad_examples`.
- **Work with dense assemblies.** MacCad prepares independent meshes in parallel, reuses shared geometry across windows and releases comparison buffers when you close the comparison. Split Blueprint checks visibility separately in each pane.

## MacCad 0.40.0

**Torricelli and Machine Controls** · Build 43 · December 2026

[![Torricelli precision lathe with a geared headstock and live readouts](../Examples/screenshots/339-torricelli.png)](toolroom.md)

Open **Help → Example Gallery** and choose [339 Torricelli](../Examples/collections/machine-tools.md#339-torricelli). Recall **Transmission** and turn on **Machine Controls → Cutaway**. Watch the three gear pairs turn, switch ranges and engage the half-nut. Each new selection picks up from the current shaft angles.

- **Workholding and travel.** Switch between a scroll chuck, an independent four-jaw chuck and a collet. Drag a handwheel on the machine or advance one division at a time. Reverse the wheel to see backlash before the slide moves.
- **Turning.** [Turn a stepped shaft](toolroom.md#watch-a-cut) from a 40 mm blank. Edit the passes and thread length, scrub the cut, then return to the untouched blank. The preview generates no controller code.
- **Clearance.** [Check the tool and holder](toolroom.md#check-the-holder-against-the-fixtures) against the active fixtures and jump to the first shortfall. The survey checks sampled positions and pass transitions. Travel between samples remains unverified.
- **MCP.** [Run the same exercise](mcp.md#operate-a-toolroom-lathe) with `maccad_toolroom` in the full, motion or turning catalog. Inspect the live readouts, change the setup and export the current viewport.

Keep a copy of a project before saving machine settings. Older versions may not preserve the new data.

## MacCad 0.39.0

**Falco and Rotor Clearance** · Build 42 · December 2026

[![Falco with its four carbon arms extended](../Examples/screenshots/338-falco.png)](../Examples/videos/338-falco.mp4)

[Fold Falco’s arms](../Examples/collections/transport.md#338-falco) and see why the propellers need to stop in the right position. The editable drone has 379 bodies, four driven rotors and a tilting camera.

- **Check spinning rotors.** In [Rotor Clearance](assembly-motion.md#rotor-clearance), add 12 mm to each radius without editing the blades. The deployed gap falls from about 25 mm to 1 mm. Reset the radius and scan the fold to find where the gap reaches 2 mm.
- **Check parked blades.** With the arms fully folded, compare the actual solids at 0° and 20° of drive. The first pose clears. The second has two overlaps. A solid check covers one pose at a time.
- **Automate the comparison.** [Run the same checks through MCP](mcp.md#check-a-folding-rotor-assembly), edit the linked blade radius and repeat on the rebuilt model.

## MacCad 0.38.0

**The Sound of Mechanics** · Build 41 · December 2026

[![Bellagio, a marble instrument playing a brass cylinder](../Examples/screenshots/337-bellagio.png)](../Examples/videos/337-bellagio.mp4)

- [Drive Dynamics](dynamic-drive.md) estimates shaft inertia from solid geometry, then runs the train under torque, load and friction. Try cutting the power to Fortuna.
- [Flexible Motion](flexible-motion.md) solves an idler position as the axle moves. Build belts, chains, springs and bending tines.
- [Pin contact](mechanical-score.md#what-the-checks-mean) trips hammers, plucks tines or releases marbles. Check follower reset and same-lane ball clearance across the loop.
- [Mechanical Acoustics](mechanical-acoustics.md) estimates pitch, compares materials and suggests a dimension for a target frequency.
- [Mechanical Score](mechanical-score.md) turns MIDI or a hand-edited grid into pins and tuned solids. Preserve the surrounding assembly when editing a pattern.
- [Program a mechanical instrument through MCP](mcp.md#program-a-mechanical-instrument), compare tempos and export a synchronized movie. Find examples 332–337 under **Mechanical Music** in the [gallery](../Examples/collections/music.md#the-sound-of-mechanics).

## MacCad 0.37.0

**The Art of Precision** · Build 40 · December 2026

[![Fiorentina engraving a dial](screenshots/331-180.png)](../Examples/videos/331-fiorentina.mp4)

- Compare six [rose engine designs](rose-engine.md) for one dial. Select by stock size, torque or accuracy, then cut a standalone dial or build a working drive.
- [Follow the crank](connected-drive.md) across several shafts. Reverse through free play and see where an overloaded train stops.
- [Generate ornaments](ornamental-geometry.md) on a blank or a planar face. Edit a rosette, engraved bands, relief, lace or a face knurl.
- Watch the three grooves grow on [Fiorentina](../Examples/collections/art.md#331-fiorentina-rose-engine) and measure the lost volume. Replay the cut in Studio or export a showreel.
- Add [emerald and midnight glazes, satin steel, hairline silver, piano walnut or engine-turned gold](precision-finishes.md).
- [Run the experiments through MCP](mcp.md#turn-a-rose-engine), including a visual comparison sheet. In the offline Example Gallery choose **Precision Art** for models 326–331.

## MacCad 0.36.0

**The Inventor’s Workshop** · Build 39 · December 2026

[![A brass hand drawing a butterfly on ivory paper](screenshots/324-signature.png)](../Examples/videos/324-scrivano.mp4)

- **Start with a path.** [Motion Designer](inverse-design.md) compares four mechanism families. Set arrival angles, rank for fabrication and inspect the largest miss. Try Galileo and Fibonacci.
- **Study the load.** Follow [Piccolo’s rollers](drive-playground.md) as they separate from the cams. Adjust speed, gravity, spring return, mass and friction.
- **Make a machine write.** [Scrivano](writing-machine.md) traces a butterfly. Stella connects stars and Calligrafia writes a name. Change the artwork to recut all three cams and export the resulting ink.
- **Turn the handle.** [Drive Playground](drive-playground.md#change-the-input) lets you try a spring, ratchet, clutch or escapement, see torque limits and stop at a travel limit.
- **Plan the assembly.** [Construction Planner](construction-planner.md) checks bearing seats and insertion order. Export illustrations, parts, STEP, SVG and STL from a checked axle plan.
- **Set a design challenge.** [Use MCP](mcp.md#invent-a-writing-machine) to compare three solutions under a torque and printer constraint, try a smaller drawing, rebuild and measure the result.

Find all seven models under **Help → Example Gallery → Inventor**. They are editable digital studies. The load estimates and geometric checks have not been validated on physical machines.

## MacCad 0.35.0

**Build 38** · [Meet Fantasia](fantasia.md) · [Watch the collection](../Examples/videos/toymaker.mp4) · [MCP](mcp.md#design-and-time-a-mechanism)

[![The forest clock, owl and butterflies in Fantasia](screenshots/316-starlight.png)](../Examples/videos/316-fantasia.mp4)

- **Draw a movement.** [Motion Designer](motion-designer.md) compares slider-crank, four-bar and six-bar designs, plots the miss and builds the selected linkage in a blank part.
- **Make the profile.** [Cam Designer](cam-designer.md) turns roller travel into a disk or a face groove. Change the delay and watch both the profile and the follower change.
- **Time a whole scene.** [Motion Sequence](fantasia.md) lets you stage multiple edits, follow a point through space and see when it moves fastest. The three new tools also work over MCP.
- **Explore the Toymaker gallery.** Open 308–315 for the [eight companion toys](toy-collection.md), then [personalize one](toy-workshop.md). Try 316 for the forest, 317 for the camshaft and 318 for the tracing linkage. These digital studies have no physical toy safety validation.

## MacCad 0.34.0

**Build 37** · [Installation](getting-started.md#install-maccad) · [Print Studio](print-studio.md) · [Maker Tools](maker-tools.md) · [MCP](mcp.md#plan-a-print-in-print-studio)

Open **Help → Example Gallery** and filter by **3D printing**. Try [Cascata](cascata.md) or [nine smaller builds](printable-examples.md). The editable examples are offline. Download their 3MF plates separately and review supports and hardware in your slicer before committing filament.

Open **File → Print Studio** to compare bed orientations, highlight risks, inspect moving gaps and export a numbered multi-plate kit. Calibrate your own fit settings and use them to split a part, add a magnet seat or create a captured hinge.

## MacCad 0.33.0

**Build 36** · [Installation](getting-started.md#install-maccad) · [Print guide · Argento, page 225](../output/pdf/MacCad-Users-Guide.pdf#page=225)

[![Argento’s focus scale and hood in the Calibre view](../Examples/screenshots/296-calibre.webp)](../Examples/videos/296-cinema.mp4)

Open **296 Argento** or **297 Sestante** in **Help → Example Gallery**. Both models work offline. The [editable Cinema timeline](../Examples/videos/296-cinema.json) is a separate file that you can open from the timeline editor.

[Open Argento](argento.md) · [Play the native film](../Examples/videos/296-cinema.mp4) · [Run through MCP](mcp.md#build-and-photograph-argento)

- Let [Realism](argento-studio.md) refine a still view, inspect glass and try finishes on individual faces.
- [Compare three alternatives](argento-studio.md#explore-alternatives) with the original. Turn the entire set together and combine one design’s dimensions with another’s finish.
- [Shape a fitted housing](industrial-design.md) and machine a graduated dial with physical cuts and raised grip details.
- [Direct a movie](cinema.md) with camera, focus, mechanism, cutaway and construction cues. Reopen the separate timeline recipe to change the shot.

## MacCad 0.32.0

**Build 35** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.32.0) · [Print guide · Live Preview, page 242](../output/pdf/MacCad-Users-Guide.pdf#page=242) · [Try Live Preview on Breguet](mcp.md#live-preview)

Watch your AI build in a read-only window. Ask it to highlight a part, move closer and compare finishes. Choose **Point** to correct a target or request local approval. A circle marks an area for discussion. Only a confirmed pin identifies an edit target. Speak or type in your AI app.

## MacCad 0.31.0

**Build 34** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.31.0) · [Print guide · Breguet, page 203](../output/pdf/MacCad-Users-Guide.pdf#page=203) · [Watch Breguet](../Examples/videos/295-breguet.mp4) · [Try the editable clock](../Examples/collections/clocks.md#295-breguet-astronomical-clock) · [Follow along with MCP](mcp.md#photograph-and-test-breguet)

[![The dial, hands and balance of the astronomical clock under Midnight light](../Examples/screenshots/295-midnight.webp)](../Examples/videos/295-breguet.mp4)

1. **Light a model while editing.** Recall **Chapter**, return to Model and try [Midnight](inspection-and-exchange.md#light-the-model-as-you-edit). Turn on edges to pick out the profiles of the teeth.
2. **Snap a depth.** On the modular pin fixture, [drag the base flush with the pin tops](solid-modeling.md#align-a-depth-to-a-neighboring-face). Hold Option to move freely.
3. **Try a different finish.** Compare the clock in [three palettes](project-engineering.md#compare-design-options). Preview chrome and pale oak. Apply and undo the whole change once.
4. **Show the movement.** Make a [showreel](inspection-and-exchange.md#film-a-moving-mechanism) with a moving tourbillon or [give someone a 3D view](inspection-and-exchange.md#share-an-interactive-3d-view) to explore offline.
5. **Check the gear train.** Inspect [seven pairs](assembly-motion.md#check-the-breguet-gear-train) for spacing, tooth alignment and relative speed. Follow the drive from the center wheel to the carriage.
6. **Choose how your agent works.** [Start an MCP session](mcp.md#choose-how-maccad-appears) in Headless, Preview or Interactive mode. Watch the camera move from the dial to the tourbillon in Preview. The gold lock applies to the viewing panel. The agent can still edit and save.

Large assemblies reuse GPU data when a single part moves. Finish comparisons share the model geometry across views, and movie export can render the next frame while encoding the last one.

## MacCad 0.30.0

**Build 33** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.30.0) · [Print guide · face editing, page 17](../output/pdf/MacCad-Users-Guide.pdf#page=17)

[![Select the mounting plate’s top face to reveal Edit Depth, Sketch, Hole and Move Face](screenshots/direct-depth.png)](solid-modeling.md#edit-a-face-on-the-model)

- **Start with a plane or a model.** [File → New](getting-started.md#start-a-new-design) shows the drawing planes alongside Denebola, Portofino and Galvani. Choose a plane to see labeled drawing tools. More tools appear after you draw.
- **Find the right command.** Use **Find Command** (⌘K) to search tools. Use **⌘F** to find an item in your design. Selecting a part keeps the navigator’s visibility controls in reach when the inspector opens.
- **Preview linked edits.** [Select a counterbore](solid-modeling.md#edit-a-face-on-the-model) and change its diameter from 10 to 14 mm. Watch all four seats widen. Turn off **Live preview** to control when a large design rebuilds.
- **Change an imported solid.** Choose **Move Face** on a plane or **Resize Face** on a cylinder. The face editor compares the original outline in cyan with the proposed outline in gold and reports the volume change.
- **Jog Galvani at rest.** [Choose Jog Axes](assembly-motion.md#drive-a-five-axis-machining-center) to reach the five controls directly. Manual jogging now keeps your cycle position and playback speed for when you press Play.

## MacCad 0.29.0

**Build 32** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.29.0) · [Print guide · Galvani, page 172](../output/pdf/MacCad-Users-Guide.pdf#page=172) · [Galvani](../Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center) · [83-sheet drawing set](../Examples/drawings/294-assembly.pdf)

[![Galvani, with the doors hidden to show the tool changer and five-axis mechanism](../Examples/screenshots/294-galvani.webp)](assembly-motion.md#drive-a-five-axis-machining-center)

- **Move a subassembly.** [Nest two Imperial cartridges](assembly-motion.md#build-a-subassembly), move their parent and check that the other four stay put. [Match a drawing balloon to its parts-list item](shop-drawings.md#trace-a-balloon-to-a-subassembly).
- **Build a product family.** [Change Galvani’s Production gauge to 39 mm](solid-modeling.md#derive-a-family-of-assemblies). Service follows and Large taper stays at 40 mm. [Export drawings and bills of materials](shop-drawings.md#export-a-drawing-set-for-multiple-configurations) for the variants.
- **Shape a corner.** [Blend three edges](solid-modeling.md#round-a-three-edge-corner) with different radii and setbacks. Set individual curved wall thicknesses or adjust radial clearance between coaxial faces.
- **Predict bearing play.** [Compare two races](precision-inspection.md#predict-endplay-from-actual-faces). Find the largest contributor to variation and test whether tighter limits bring both extremes inside the target.
- **Exchange inspection data.** [Reopen a STEP AP242 plate](inspection-and-exchange.md#exchange-tolerances-with-step-ap242). Verify the bore limits, position tolerance and datums. Editable readback covers MacCad’s supported PMI definitions.
- **Drive five axes.** [Jog Galvani](assembly-motion.md#drive-a-five-axis-machining-center) or [use MCP to find a second approach](mcp.md#solve-and-check-five-axis-travel). Travel maps the programmed motion. Check Clearance tests the axis moves with auxiliary drives parked. The simulation excludes tool exchange during the check and does not generate machining code.

## MacCad 0.28.0

**Build 31** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.28.0) · [Print guide · Stradivari, page 135](../output/pdf/MacCad-Users-Guide.pdf#page=135) · [Run the tool changer](project-engineering.md#run-the-stradivari-tool-changer) · [Open its 70-sheet drawing set](../Examples/drawings/292-stradivari.pdf) · [Control it with MCP](mcp.md#verify-a-tool-change)

[![Stradivari’s 24-pocket rotary magazine](../Examples/screenshots/292-carousel.webp)](../Examples/collections/machine-tools.md#292-stradivari-automatic-tool-changer)

- **Repair a changed reference.** [Resize a linked plate](assembly-motion.md#recover-a-support-after-resizing), review match confidence and recover the seat for a through-hole.
- **Shape a housing.** [Taper a curvature blend](solid-modeling.md#ease-a-blend-into-two-flat-walls), [set a sealed cavity’s floor thickness](solid-modeling.md#make-a-sealed-cavity) or [follow a tilted face](solid-modeling.md#match-a-crossing-guide-plane).
- **Repeat a part.** [Inspect 10,000 gold pins](project-engineering.md#build-a-shared-component-array) and simplify the view without changing the assembly.
- **Check a fit.** [Attach manufacturing information](precision-inspection.md#attach-tolerances-to-a-bore) to a live bore. Change its diameter, inspect the position tolerance and export semantic JSON.
- **Exchange a machine.** [Bring back IGES solids](inspection-and-exchange.md#exchange-solids-with-iges), open legacy DXF polylines or [verify one STEP file](inspection-and-exchange.md#verify-a-step-export) with up to 2,048 bodies.
- **Test a proposed edit.** Ask for [42 mm on a 40 mm gauge family](project-engineering.md#find-a-passing-edit). Review the failed checks and a tested alternative before committing the change.

## MacCad 0.27.0

**Build 30** · [Download MacCad](https://github.com/dshills/MacCad/releases/tag/v0.27.0) · [Print guide · Leonardo, page 133](../output/pdf/MacCad-Users-Guide.pdf#page=133) · [Open the Leonardo Precision Tool Grinder](../Examples/collections/machine-tools.md#289-leonardo-precision-tool-grinder) · [Follow the bearing change](project-engineering.md#run-the-leonardo-grinder)

[![The helical cutter, workhead and shielded wheel on Leonardo](../Examples/screenshots/289-leonardo-grinder.webp)](../Examples/drawings/289-leonardo-grinder.pdf)

- **Repair a design.** [Review a changed set of solids](assembly-motion.md#repair-a-changed-set-of-solids) when a supplier splits or combines parts. [Repair several features together](assembly-motion.md#repair-several-native-references-together) and undo the change in one step.
- **Navigate a large machine.** [Open just the assembly](project-engineering.md#open-only-the-assembly), load a source when you need it and hide fine detail temporarily. On Leonardo a 15 mm cutoff leaves 382 of 1,631 bodies on screen. [See the Metal benchmarks](development.md#assembly-viewport-performance).
- **Draw what matters.** Resolve [hidden edges across parts](shop-drawings.md#resolve-hidden-edges-across-components), [dimension two faces](shop-drawings.md#dimension-parallel-faces-across-components), [step a cut](shop-drawings.md#step-a-section-through-two-stations), [align a radial section](shop-drawings.md#align-a-radial-section-through-a-bolt-circle), [shorten or revolve a section](shop-drawings.md#shorten-a-section-or-revolve-it-in-place) and [mark revisions](shop-drawings.md#compare-revisions-and-share-a-drawing-style).
- **Build a family of parts.** Give Lucca a [thicker floor](solid-modeling.md#give-each-wall-its-own-thickness) and [ribs](solid-modeling.md#reinforce-a-corner-with-ribs). Try a [curvature blend](solid-modeling.md#ease-a-blend-into-two-flat-walls), [draft around a parting line](solid-modeling.md#draft-both-sides-of-a-parting-line) or [reuse a feature group](solid-modeling.md#save-a-reusable-feature-group).
- **Track a change.** [Find which saved assemblies use a source](project-engineering.md#find-and-adopt-a-saved-revision), preview a revision and [issue the model and drawings together](project-engineering.md#issue-the-drawings-with-the-model).
- **Give an AI measurable choices.** [Search up to 64 combinations](project-engineering.md#optimize-linked-parameters), reject trials that fail saved requirements and [inspect the material added or removed](mcp.md#review-a-project-with-mcp) before applying the proposal.

## MacCad 0.26.0

**From model to workshop** · [Print guide · frame design, page 46](../output/pdf/MacCad-Users-Guide.pdf#page=46) · [Five workshop projects](../Examples/highlights.md#in-the-workshop--0260) · [Download MacCad](https://github.com/dshills/MacCad/releases/latest)

[![The blue mirror cell and open truss of the Galileo reflector](../Examples/screenshots/286-galileo.webp)](skeleton-frames.md#fit-a-saddle-to-a-round-rail)

- **Cut a telescope frame.** Widen [Galileo’s braces](../Examples/collections/products.md#286-galileo-reflector) by 7 mm. The saddle cuts follow the rails. [Print a tube wrap](skeleton-frames.md#print-a-full-size-tube-wrap) and find out [when you need another bar](skeleton-frames.md#plan-cuts-from-stock-bars).
- **Brace a shop crane.** Choose a [rolled section](skeleton-frames.md#choose-a-structural-section) for Brunel and [cut a gusset](skeleton-frames.md#add-a-gusset-plate) that follows its frame.
- **Form sheet stock.** On Sonora, [change a flange angle](solid-modeling.md#angle-a-partial-flange), unfold one bend and [carry a window across it](solid-modeling.md#cut-a-window-across-a-bend). On Volta, [unroll a tapered liner](solid-modeling.md#develop-a-rolled-cylinder-or-cone) to an exact arc pattern.
- **Fit a cover.** [Adjust the lip and groove](solid-modeling.md#fit-a-lip-and-groove) on the Rivoli tachometer. [Map wall thickness](inspection-and-exchange.md#find-thin-walls-across-a-face) to look for thin spots.
- **Inspect a machined part.** [Tag the holes](shop-drawings.md#locate-holes-from-one-origin), print ordinate dimensions and [compare readings with the drawing](shop-drawings.md#check-a-first-article-against-the-hole-table).
- **Hand off the model.** [Preserve subassemblies in STEP](inspection-and-exchange.md#keep-components-in-one-step-file) or [lay out separate parts on a 3MF print bed](inspection-and-exchange.md#arrange-parts-on-one-build-plate).

In [timed assembly checks](development.md#measure-assembly-and-model-queries), 15 poses took 34% less time across five models. Repeated model reads through MCP took 24–41% less time. Open a fresh copy of the [counterbore grid](shop-drawings.md#align-a-rotated-fixture) to try the new two-hole inspection alignment.

## MacCad 0.25.0

**Project engineering** · [Print guide · the Universal Dividing Head, page 129](../output/pdf/MacCad-Users-Guide.pdf#page=129) · [Universal Dividing Head](project-engineering.md) · [Project automation](mcp.md#review-a-project-with-mcp)

[![The dividing head with its worm, spindle and scroll chuck separated](../Examples/screenshots/283-service.png)](project-engineering.md)

- [Edit in context](assembly-motion.md#edit-a-cartridge-in-context). Isolate one Imperial cartridge against its neighbors, project a boundary and extrude to a stop. Refresh the saved references after a move.
- [Repair a supplier replacement](assembly-motion.md#repair-lost-solid-references). Review ranked solids and reassign a hole or sketch to a new planar support.
- [Fully define a sketch](sketching.md#fully-define-a-sketch). Find free handles and inspect conflicts before applying dimensions.
- [Check a drive under load](drive-engineering.md#simulate-a-belt-driven-spindle). Change Regent’s pretension to compare belt slack and bearing reactions.
- [Save a project branch](project-engineering.md#keep-a-local-branch). Capture linked packages together and preview a restore.
- [Compare alternatives through MCP](mcp.md#review-a-project-with-mcp). Review changes, run saved requirements and apply a passing design across the project.

## MacCad 0.24.0

**Precision engineering** · [Print guide · the Astronomical Regulator, page 200](../output/pdf/MacCad-Users-Guide.pdf#page=200) · [Astronomical Regulator](astronomical-regulator.md) · [Run it through MCP](mcp.md#run-the-astronomical-regulator)

[![The regulator’s chapter ring, hands and registers lifted off the movement](screenshots/regulator-exploded.png)](astronomical-regulator.md)

Open **282 Astronomical Regulator**. In **Run Compound Motion**, use **6 rpm** for a one-second tick. Pause, reset, then set Days to 59 and 60 to watch the date pass through leap day. Recall **Orrery** to separate the movement.

1. [Design around an assembly](assembly-motion.md#size-a-fixture-from-an-assembly). Make one design follow another’s measured geometry. Project a circular rim or rectangular envelope, keep local clearance and refresh when the source changes.
2. [Make a full round](solid-modeling.md#round-a-complete-end). Pick the end and tangent face of a rectangular plate. Change its thickness to drive the blend.
3. [Link up to four surface rims](professional-surfaces.md#add-a-liner-under-seabird). Use independent G0, G1 and G2 constraints with refinement for compatible control nets.
4. [Recognize machining features](reverse-engineering.md#recognize-machining-features). Group bore, boss, floor, taper and round candidates by their measured geometry, then select a face to edit.
5. [Edit product families](solid-modeling.md#edit-a-design-table). Compare formulas, feature and component states, finishes and density across variants.
6. [Check structural behavior](inspection-and-exchange.md#bend-a-bonded-plate-with-heat). Compare two mesh resolutions, choose tetrahedra, bend a bonded two-material plate with heat and visualize its first vibration mode.

This release also updates geometry evaluation, assembly checks, rendering and MCP performance. It fixes evaluation cache isolation, MCP revision tracking and reverse stepping.

## MacCad 0.23.0

**Surface and shape design** · [Portofino Runabout](portofino.md) · [Automate the study](mcp.md#fair-a-deck-through-mcp)

[![Portofino from astern](../Examples/screenshots/278-riviera.png)](portofino.md)

Open **278 Portofino** from the Example Gallery. Choose **Run Compound Motion**, pause and turn the wheel. Recall **Pilot** for the dials and **Transom** for the rudder. Five new Marine finishes bring out the deck grain, stitched seats and metalwork.

- Build [independent surface sheets](professional-surfaces.md) from sections or four boundary curves. Trim, untrim or sew a closed set into a solid.
- Link a compatible rim with position, tangent or curvature continuity. Edit **279 Seabird** and check the seam in zebra stripes.
- Shape a [subdivision cage](sculpt.md) with mirrored moves, falloff, creases and control loops.
- Stack seven deformations on a cage or a linked faceted copy. Reduce the twist of one blade on **280 Levante**.
- [Fit geometry to an STL](reverse-engineering.md), recover a section or build a patch and inspect its deviation on **281 Brezza**.
- Compare alternative NURBS walls in [Shape Study](portofino.md). Lock points or drive an axis from a parameter. The spatial MCP catalog covers all six workflows.

## MacCad 0.22.0

**Leonardo Ornithopter** · [Watch the film](assets/leonardo-film.mp4) · [Explore the mechanism](leonardo.md) · [Drive it through MCP](mcp.md#drive-leonardo-through-mcp)

Choose **Help → Guided Tours → Leonardo · Spread the wings**. Recall **Pedals** and start **Run Linkage**. Follow three turns of the pedals through the miter gears to one complete wingbeat. Compare **90°** with **270°** to see the outer wings tilt **25°** on the return stroke.

[![The folding wings seen from above](../Examples/screenshots/276-planform.png)](leonardo.md)

- [Drive closed linkages](linkage-studies.md) from one or more synchronized hinges. Give a hinge a timed [rise and return](linkage-studies.md#give-a-hinge-a-rise-return-and-dwell). Track a point through a cycle, find limits and inspect input torque, energy and support reactions.
- [Drive a master sketch](skeleton-frames.md) with named dimensions. Pin other routes to it, place structural members and export miter and butt cuts.
- [Route a cable or belt](flexible-components.md), measure a spring and stretch a cambered panel between moving supports.
- [Synthesize a crank-rocker](leonardo.md#design-a-linkage-from-its-stroke) from travel and loading requirements. Inspect the resulting eight solids in [Vinci](../Examples/collections/mechanisms.md#277-vinci-rocker).
- Recall **Feathers** in Leonardo to inspect the linen. Try Walnut, Oak, Aged Brass, Leather and Woven Linen in the **Workshop** finishes.
- Open any of **277 editable examples** from the gallery. The [MCP server](mcp.md#connect-a-client) offers **248 tools**, including linkage synthesis, playback, frames and flexible components.

## MacCad 0.21.0

**Nautilus Azimuth Thruster** · [Steer Nautilus](nautilus.md) · [Repeat through MCP](mcp.md#engineer-a-marine-drive)

![Nautilus with the upper gearbox lifted away](../Examples/screenshots/275-planetary.png)

- [Build right-angle gear sets](advanced-gears.md) with straight or spiral teeth, signed worm starts and fixed-carrier differentials.
- [Trace torque, power loss and backlash](drive-engineering.md) through a transmission. Compare shaft deflection, bearing preload and estimated rating life. Rank candidate designs under load, strength, mass and cost limits.
- [Inspect a circular feature](precision-inspection.md) with a datum frame and supplied readings. Check tool reach on a sampled mesh before choosing setups.
- In example 275, steer the lower pod independently while all five blades change pitch together. Recall **Drydock** to separate the housings and blades.

## MacCad 0.20.0

**Guided tours and contextual help** · Included in 0.21.0 · [Try a detour](getting-started.md#try-a-detour) · [Follow a tour over MCP](mcp.md#learn-with-maccad)

[![The offline gallery features Maranello, Imperial, Bellini and Aurelia above the introductory models](screenshots/learning-gallery.png)](screenshots/learning-gallery.png)

Choose **Help → Guided Tours** to work through eight real designs and workflows. Start with a sketch, tune a race car or light the Imperial turret. When you explore a different tool, the guide can suggest a matching step. Press Esc to keep the design and hide the guide.

All 275 bundled examples in 0.21.0 include a thumbnail and exercise in the app. **F1** opens illustrated help for your current work. Search, practice copies, saved progress and tour controls are also available to MCP clients.

## MacCad 0.19.0

**Maranello Grand Prix** · [Explore the car](../Examples/collections/transport.md#273-maranello-grand-prix) · [Lighten the rear wing](user-guide.md#lighten-maranellos-rear-wing) · [Run the comparison through MCP](mcp.md#optimize-maranello-under-load)

[![Maranello from above, showing the cockpit, wheel positions and aerodynamic surfaces](../Examples/screenshots/273-scuderia.webp)](../Examples/screenshots/273-maranello.webp)

- **Structural analysis** maps stress, displacement and yield factor on a single clamped solid. [Apply a 500 N load](inspection-and-exchange.md#solve-a-static-load) to Maranello’s DRS spar and inspect the deformed shape.
- **Optimize Under Load** compares rebuilt designs across independent load cases. [Compare 25 spar sizes](inspection-and-exchange.md#optimize-the-drs-spar), preview a lighter option and export the chart.
- **Suspension** shows [roll center, wheel rate and anti-dive](assembly-motion.md#read-roll-center-wheel-rate-and-anti-dive). [Check the gap between poses](assembly-motion.md#check-the-gap-between-suspension-poses) to investigate a close pass between the tire and front wing.
- **Freeform modeling** lets you [trim a NURBS blade on Lesmo](solid-modeling.md#trim-a-blade-at-an-intersection) and [blend rims across different axes](solid-modeling.md#blend-across-different-axes).
- **Large assemblies** build independent lofts in parallel and reuse drawing projections. [Export Maranello’s 47-sheet assembly drawing](shop-drawings.md#draw-an-assembly) with all 895 bodies visible.
- **MCP** adds `maccad_structural` and `maccad_optimize_loads`, bringing the full catalog to 236 tools. Both are also available in the [motion and studies catalogs](mcp.md#load-a-smaller-tool-catalog).

## MacCad 0.18.0

**Ascari No. 27** · [Tune the steering](user-guide.md#tune-ascaris-steering) · [Three new models](../Examples/collections/transport.md#270-ascari-front-suspension) · [Repeat the study through MCP](mcp.md#study-bump-steer-through-mcp)

[![Ascari in the Paddock view with the slicks, rims and brakes separated](../Examples/screenshots/270-paddock.webp)](../Examples/collections/transport.md#270-ascari-front-suspension)

Open a copy of **270 Ascari Front Suspension**. Choose **Model → Suspension Study** and press **Cycle**. Pause and reset, then drag one wheel. Follow the pushrod to the rocker and watch how far the damper moves. Compare 49 steering rack positions to reduce bump steer.

- **Assembly constraints** solve closed loops. [Drag Rivola’s bridge](assembly-motion.md#close-a-four-bar-linkage) and see how four hinges leave one degree of freedom.
- **Freeform surfaces** support weighted NURBS control points, rim extensions and curvature blends. [Change Mugello’s flap](solid-modeling.md#shape-an-overhanging-wing) and inspect the bend with zebra stripes.
- **Photo Studio** adds directional carbon twill, slick rubber and machined finishes. [Rotate the weave on Ascari](solid-modeling.md#finish-the-ascari-chassis) or recall **Chicane** to see it under low light.
- **Large assemblies** build independent solids in parallel when opening. Suspension searches reuse intermediate calculations. Mirrored keep-out spheres now work from either side of the chassis.
- **MCP** offers 234 tools. The [motion catalog](mcp.md#load-a-smaller-tool-catalog) includes assembly constraints and suspension studies. Large model responses skip redundant encoding, and numeric options enforce their declared bounds.

## MacCad 0.17.0

**Freeform surfaces and 3D constraints** · [Try the wing](user-guide.md#reshape-a-racing-wing) · [17 new examples](../Examples/collections/surface.md#253-lira-spatial-routes) · [Spatial MCP tools](mcp.md#reshape-bellini-through-mcp)

[![Imola’s swept front wing and vented endplates](../Examples/screenshots/269-apex.webp)](../Examples/collections/transport.md#269-imola-front-wing)

Reduce the sweep of [Imola](../Examples/collections/transport.md#269-imola-front-wing) from 32 to 22 mm. The gold leading edge stays attached and four silver stays adjust to the new geometry. Then change a single stay dimension and watch both chords lengthen.

- **3D sketches** use [16 constraint types](sketching.md#solve-a-3d-sketch). Drag a station, check its remaining freedom and trace conflicting dimensions to numbered rows. Pin points to earlier surfaces.
- **Freeform surfaces** let you [move control points](solid-modeling.md#shape-a-freeform-wing), taper a tip or twist a wing. Inspect the curvature across seams. The cage protects against folds over the working plane.
- **Routes and lofts** let you [measure bend allowances on Savona](sketching.md#dimension-a-tube-route), vary sections through a sweep and [shape a nozzle with cubic spans](solid-modeling.md#shape-a-nozzle-with-cubic-spans).

[![Bellini separated into its ten groups in the Officina view](../Examples/screenshots/258-officina.webp)](../Examples/collections/products.md#258-bellini-espresso-machine)

- **Direct editing** lets you [repair a STEP solid](inspection-and-exchange.md#rework-a-step-solid), tilt a planar face or [relocate a connected bore pattern](../Examples/collections/fixtures.md#265-como-index-plate).
- **Wraps** follow cylinders and tapered walls. [Try a crown](../Examples/collections/surface.md#262-torino-crown) or [program a music box](../Examples/collections/music.md#266-orfeo-music-box) with an editable pattern.
- **MCP** offers 232 tools. Choose the [spatial catalog](mcp.md#load-a-smaller-tool-catalog) to work with routes, surfaces, sweeps, wraps and face edits. [Run the Bellini exercise](mcp.md#reshape-bellini-through-mcp) on a copy.

## MacCad 0.16.0

**Mechanical Simulator** · [Download MacCad 0.16.0](https://github.com/dshills/MacCad/releases/download/v0.16.0/MacCad.zip) · [Get all 252 editable examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.16.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

[![Regent Automatic feeds brass stock, indexes its turret and reveals the mechanism under transparent covers](../Examples/screenshots/247-regent.png)](../Examples/videos/247-regent.mp4)

**Can a smaller motor run this machine?** [Watch Regent Automatic](../Examples/videos/247-regent.mp4), then open a copy of **247 Regent Automatic**. Recall **Regent** in **Saved Views** and choose **Motion → Play Drive**. The bar advances 22 mm, the six-station turret turns 60° and the counter ticks up. The 659-body machine includes a saved copy of the linked Imperial turret, so you can run Regent on its own.

In **Motion → Edit Motor Drive → Simulate**, trace the six-slot star. Step through the instant the roller touches a slot, then open **Motor load and requirements**. Lower the available torque from **1.5 to 0.4 N·m**. The drive stalls against **0.42 N·m** of resistance. Restore 1.5 and [inspect the motion graphs](assembly-motion.md#read-the-instruments) or [repeat the experiment through MCP](mcp.md#run-regent-through-mcp).

| [Look inside the headstock](assets/maccad-regent-cutaway.png) | [Inspect contact at half time](assembly-motion.md#run-regent) |
| --- | --- |
| ![Regent with transparent covers over the spindle and turret](assets/maccad-regent-cutaway.png) | ![Regent's roller at the slot wall beside the motor graphs](../Examples/screenshots/247-simulation.png) |

### Five more machines to try

- [Solara Actuators](../Examples/collections/mechanisms.md#248-solara-actuators), [Argus Transmissions](../Examples/collections/gears.md#249-argus-transmissions) and [Celeste Indexers](../Examples/collections/mechanisms.md#250-celeste-indexers) demonstrate [16 editable mechanisms](mechanical-design.md#insert-a-mechanism). Change Celeste’s cam lift from 10 to 16 mm and the roller moves 3 mm outward.
- [Lyra Indexer](../Examples/collections/mechanisms.md#251-lyra-indexer) stores its timing requirement. Halve the speed to 25 rpm and the index takes 0.8 seconds, twice the target. Click the failed check to inspect the mechanism. [Ask your AI to compare three designs](mcp.md#design-an-indexer-from-requirements) using the new indexer tool in the 228-tool MCP catalog.
- [Vesta Spring Bench](assembly-motion.md#tune-a-spring-follower) has two independent motors and a spring-loaded carriage. Raise the stiffness from 2 to 3 N/mm. At the stop, the force climbs from 20 to 30 N at the same deflection.

### Take a part to the shop or the studio

[Plan machining and inspection](solid-modeling.md#plan-machining-and-inspection) for a turned spindle or drilled plate. Size the blank, review the suggested cut order and check tool reach. Compare your setup with the [Proxima turning packet](../Examples/drawings/231-proxima-setup.pdf) or [Chertan milling packet](../Examples/drawings/233-chertan-setup.pdf).

[Path trace the Imperial cartridge](inspection-and-exchange.md#trace-a-machined-cartridge) to compare Oil Film, Engraved Brass, Fly-Cut Aluminum and Worn Steel. The image refines over successive passes. Cinematic cutaways keep long assemblies in frame throughout the orbit. Large collision searches can use Metal to narrow the list of pairs for geometry checks.

Keep copies for older MacCad versions. The motion models cover constrained mechanisms. Regent transfers a pre-modeled part, and its sampled checks leave the intervals between poses untested. Verify machining paths and workholding separately before cutting stock.

## MacCad 0.15.0

**Machine Builder** · [Download MacCad 0.15.0](https://github.com/dshills/MacCad/releases/download/v0.15.0/MacCad.zip) · [Get all 246 editable examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.15.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

[![Six Imperial cartridges lifted above the slotted wheel and reduction gears](../Examples/screenshots/245-imperial-exploded.webp)](../Examples/videos/245-imperial.mp4)

[Watch Imperial index, open in section and come apart](../Examples/videos/245-imperial.mp4). Open **245 Imperial Turret** and choose **Motion → Play Drive**. Pause at five seconds. The pin has retracted 7.6 mm and the dial has turned halfway to the next station. Recall **Mechanism** to see the 12 exploded groups.

### Change six toolholders with one edit

Open a copy of **246 Imperial Cartridge** alongside the turret. In **Model → Parameters…**, increase `cap_height` from **5.6 mm** to **7.6 mm** and apply. In the turret choose **Model → Linked Assemblies…**, select **Cartridge 1** and preview a refresh of all occurrences. Six heads rise 2 mm. Check the clearance and affected parts, then apply. One Undo restores all six.

[Follow the linked assembly guide](assembly-motion.md#link-all-six-imperial-cartridges) or [repeat the exercise through MCP](mcp.md#refresh-the-imperial-through-mcp). The turret keeps its last accepted solids when the source is closed. To share the editable designs, open the current dependencies and choose **Package Project…**.

### Check the design and present the mechanism

- [Load a transmission](mechanical-design.md#inspect-a-loaded-transmission). Watch the shaft bend, inspect the bearing reactions and check the clearance left after heating.
- [Compare five journal sizes](mechanical-design.md#rank-designs-across-operating-conditions). A 40.02 mm shaft leaves only 8.54 µm at operating temperature. Find a size that meets the 10 µm target and compare its material cost.
- [Simulate stock removal](solid-modeling.md#simulate-stock-removal). Step through the 12 bores on Chertan or increase the chuck grip on Proxima until the insert enters the jaw envelope.
- [Present the Spica bearing](inspection-and-exchange.md#illustrate-and-present-a-bearing). Compare Ground Steel, Amber Grease and Frosted Glass under Interactive lighting. Switch to Illustration for ink contours, then [animate the camera or exploded groups](inspection-and-exchange.md#animate-the-camera-and-exploded-groups).

Repeated components share geometry during rebuilds and rendering. This release also fixes a race when creating the part library lock and improves cancellation of drawing previews.

Keep a copy for older versions. The load study uses a two-stage analytical model. Stock simulation estimates material removal and tool clearances. Verify machine paths separately. Imperial’s 61 sampled poses leave the intervals between poses unchecked.

## MacCad 0.14.0

**The Tourbillon** · [Download MacCad 0.14.0](https://github.com/dshills/MacCad/releases/download/v0.14.0/MacCad.zip) · [Get all 244 editable examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.14.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

[![The Tourbillon’s gold cage and blue balance spring under the bridge](../Examples/screenshots/244-flight.webp)](../Examples/videos/244-tourbillon.mp4)

[Watch the ten-second film](../Examples/videos/244-tourbillon.mp4), then open a copy of [244 Tourbillon](../Examples/collections/clocks.md#244-tourbillon). Recall **Playback** and choose **Motion → Play Drive**. Pause at five seconds. The cage has turned halfway around the dial and the escape pinion has already spun once. [Follow the movement](assembly-motion.md#run-the-tourbillon) or [film it in Cinema](assembly-motion.md#film-the-movement).

### How much clearance is enough?

[Check the minute hand](assembly-motion.md#check-the-hand-gap) through a full revolution. It clears a **0.03 mm** requirement. Ask for **0.15 mm** and MacCad shows where the hands come too close. The gap at the start is **0.07 mm**.

A continuous check can narrow down a violation between sampled poses. Its result applies to the selected scope. An unresolved interval still needs investigation. [Run the same check through MCP](mcp.md#check-a-continuous-drive).

### Four more things to try

- [Drive Mirzam’s cam follower](assembly-motion.md#drive-a-cam-follower). Watch the spring force change with the lift. Then [start Porrima’s flywheel](mechanical-design.md#simulate-a-motor-start) and see how load affects the motor’s speed.
- [Search up to 512 design variations](mcp.md#optimize-hundreds-of-variations). Minimize the volume of First Plate while keeping it at least 6.25 mm thick. Preview the winning dimensions before applying them.
- [Estimate a batch of Chertan plates](solid-modeling.md#estimate-the-cost-of-a-batch). Compare tooling and per-part costs for one plate and ten. Review tool access and actual shop rates before quoting the job.
- [Light Capella in Cinema](inspection-and-exchange.md#shoot-capella-in-cinema). Compare the reflection on the metal with the finish on its printed decal, then adjust the lighting on your own model.

Keep a copy before saving a project you need to reopen in an earlier version. The Tourbillon demonstrates kinematic motion. It does not simulate spring flexure or predict timekeeping accuracy.

## MacCad 0.13.0

**The Design Engineer** · [Download MacCad 0.13.0](https://github.com/dshills/MacCad/releases/download/v0.13.0/MacCad.zip) · [Get all 243 editable examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.13.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

[![Antikythera with an oxidized barrel and anodized bezel](../Examples/screenshots/241-patina.webp)](../Examples/videos/241-antikythera-cutaway.mp4)

**[Watch the Antikythera cutaway](../Examples/videos/241-antikythera-cutaway.mp4)**. MacCad generated the two-stage reducer design through MCP. The [75-body gearbox](../Examples/collections/gears.md#241-antikythera-precision-gearbox) has four clutch settings. At 90 rpm the output turns once in eight seconds in low gear. Lock both stages for direct drive. [Review all four sampled runs](assembly-motion.md#repeat-the-antikythera-motion-checks).

Use version 0.13.0 for the new clutch settings and design studies. Keep a copy of older projects before saving changes if you need to reopen them in a previous version.

- **Find problems as you edit.** [Change the Atlas spindle](assembly-motion.md#review-design-advisories) to see which seats and drawing views need attention. [Compare three repairs](mcp.md#find-the-smallest-permitted-repair) when a Janus withdrawal check fails.
- **Generate a drive from requirements.** [Compare alternatives by weight and tooling](mcp.md#rank-a-gearbox-by-weight). Open [Lyra](../Examples/collections/gears.md#242-lyra-lightweight-reducer) for a helical planetary drive or [Talos](../Examples/collections/gears.md#243-talos-reverted-drive) for a reverted train with just two gear patterns.
- **Take a part to the shop.** Try the [mill](solid-modeling.md#plan-a-mill-setup) and [lathe](solid-modeling.md#plan-a-lathe-setup) panels. Play the cuts, inspect tool access and save an illustrated setup sheet with actual measurements.
- **Show what happens inside.** [Customize surface grain](solid-modeling.md#custom-surface-textures), [ghost the housing or animate installation](assembly-motion.md#export-a-movie), and [draw a patent figure](shop-drawings.md#export-an-exploded-assembly-drawing). [Map stress on Proxima](mechanical-design.md#read-a-shaft-stress-map) or [estimate an operating fit, rotor response or gear contact](mechanical-design.md#estimate-a-mechanism).
- **Explore alternatives without losing the original.** [Save a branch](getting-started.md#compare-and-restore-designs) with a decision note. [Replay the steps and compare regression checks](mcp.md#replay-and-merge-a-branch) before accepting a dimension or previewing a three-way merge.

## MacCad 0.12.0

[Download MacCad 0.12.0](https://github.com/dshills/MacCad/releases/download/v0.12.0/MacCad.zip) · [Get all 240 editable examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.12.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

### Intelligent assemblies

[![Atlas Rotary Indexer with its servo, worm drive and slotted table](../Examples/screenshots/238-atlas.webp)](../Examples/videos/238-atlas-exploded.mp4)

[Run the 472-body Atlas Rotary Indexer](../Examples/collections/machine-tools.md#238-atlas-rotary-indexer), [resize the servo through MCP](mechanical-design.md#resize-the-atlas-servo) and compare the fixed sections in both PDFs. [Pyxis](../Examples/collections/products.md#239-pyxis-motion-enclosure) shows how to turn a motion envelope into an editable enclosure.

[Look through an assembly](mechanical-design.md#see-inside-an-assembly) to reveal interior parts, measure nearby gaps, animate the drive path, trace a parameter or plan installation.

[Choose a component and estimate its performance](mechanical-design.md). Try [Dione’s twin-screw slide](../Examples/collections/fixtures.md#237-dione-linear-stage) at two lift heights, then calculate the pulley spacing for a longer belt.

[Build an editable bearing cartridge](mechanical-design.md#build-a-bearing-cartridge) with a pair of opposed bearings and dimensioned carriers. Try the new [Atlas cartridge](../Examples/collections/hardware.md#236-atlas-bearing-cartridge).

[Fit a stepped coupling to two shafts](mcp.md#fit-a-coupling-to-two-shafts). [Atlas Input Coupling](../Examples/collections/hardware.md#235-atlas-input-coupling) demonstrates two independently driven bores, a center relief and saved checks for both running gaps.

[Link selected dimensions between documents](assembly-motion.md#link-dimensions-between-designs). Change a supplier’s bolt circle in Chertan and preview the changes in Kraz. [Refresh through MCP](mcp.md#refresh-linked-dimensions) to verify the proposed geometry against both mounting fixtures before accepting it.

[Measure the space a drive needs](assembly-motion.md#check-how-much-space-the-drive-needs) in [Mintaka](../Examples/collections/products.md#240-mintaka-travel-case). Check the moving racks against the inside of their case. [Export a clearance PDF](assembly-motion.md#export-a-drive-clearance-pdf) to share where two parts come closest.

Assembly checks now run independent calculations in parallel and reuse measurements for unchanged geometry. The [five-model benchmark](development.md#assembly-geometry-performance) took 19.21 seconds on an M4 Pro, down from 49.27 seconds in the earlier Debug build.

Keep a copy before saving changes if you also use an older version. Earlier releases may reject documents with linked dimensions, worm drives or new clearance checks.

## MacCad 0.11.0

[Download MacCad 0.11.0](https://github.com/dshills/MacCad/releases/download/v0.11.0/MacCad.zip) · [Get all 234 matching examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.11.0.zip) · [Connect an MCP client](mcp.md#connect-a-client)

Start with a supplier’s STEP file, turn the geometry into editable features and test your changes against the parts that have to fit. **Model → Recover Turning…**, **Recover Plate…** and **Design Checks…** work directly in MacCad. A connected MCP client can also search for designs, compare alternatives and preview a repair.

### Try the ten new examples

| Open a copy of | What to try |
| --- | --- |
| [225 Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle) · [226 Porrima](../Examples/collections/hardware.md#226-porrima-inertia-wheel) | Check a spindle fit at its limits or size a flywheel for two targets. |
| [227 Saros Gallery](../Examples/collections/clocks.md#227-saros-gallery) · [228 Alrescha](../Examples/collections/gears.md#228-alrescha-reduction-drive) | Measure space for a moving handle or inspect two teeth during rotation. |
| [229 Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive) · [230 Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) | Reverse a planetary drive or see why a key traps a slide. |
| [231 Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle) · [232 Shaula](../Examples/collections/machine-tools.md#232-shaula-mandrel-family) | Recover a spindle or compare three sizes of one mandrel. |
| [233 Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) · [234 Kraz](../Examples/collections/hardware.md#234-kraz-adapter) | Check a revised bolt circle or test an adapter against both mounting patterns. |

Open the HTML studies from the unzipped **Examples/studies** folder in a browser. Keep an older copy of any model you need to reopen in a previous release, especially before saving design checks or a planetary drive.

### Recover a part and adapt it to another

[Design an adapter between two bolt circles](mcp.md#design-an-adapter-between-two-bolt-circles). MacCad reads both parts, finds a rotation with room for the fasteners and builds an editable ring. [Kraz](../Examples/collections/hardware.md#234-kraz-adapter) keeps both patterns as independent checks for future edits.

[Compare supplier revisions](mcp.md#match-a-revised-step-plate). MacCad can infer editable changes from another STEP plate, prove the proposed geometry matches and check it against the original fixture.

[Recover a two-sided plate from STEP](solid-modeling.md#recover-a-drilled-plate-from-step) from the Model menu or [through MCP](mcp.md#recover-a-drilled-plate-from-step). [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) turns 39 holes into seven editable Hole features. Resize or rotate the twelve countersinks together with two parameters. [Try the layout in your browser](../Examples/studies/233-chertan.html) or [solve for the best angle in MacCad](mcp.md#find-a-bolt-circle-that-clears-both-faces). [Save a pin fixture](mcp.md#protect-a-mounting-pattern-with-a-pin-fixture) to catch lost mounting material or holes that no longer align.

[Recover three STEP files as one editable family](mcp.md#recover-a-family-from-step-samples). [Shaula](../Examples/collections/machine-tools.md#232-shaula-mandrel-family) starts with four identical bearing seats. Two more sizes reveal which pair needs its own dimension. Change one length and the whole tail moves with it. Switch between all three in **Model → Product Configurations…**. [Test every size against one fixture](mcp.md#check-every-saved-configuration-before-applying) and [repair only the failing configuration](mcp.md#repair-one-saved-size).

[![The three recovered Shaula mandrels](../Examples/screenshots/232-shaula.webp)](../Examples/collections/machine-tools.md#232-shaula-mandrel-family)

[Recover an editable spindle from STEP](solid-modeling.md#recover-a-turned-part-from-step) from the Model menu or [in one MCP call](mcp.md#recover-an-editable-turning-from-step). MacCad checks a reconstructed profile against the source solid. [Open Proxima](../Examples/collections/machine-tools.md#231-proxima-spindle) or [explore its section offline](../Examples/studies/231-proxima.html) and grow three ribs with one parameter. The [turning schedule](../Examples/drawings/231-proxima-turning.pdf) shows all 37 stations.

[![Proxima’s spindle in Photo Studio](../Examples/screenshots/231-proxima.png)](../Examples/collections/machine-tools.md#231-proxima-spindle)

### Check assembly and service access

[Can you take Janus apart?](../Examples/collections/mechanisms.md#230-janus-captive-slide) [Watch a key, a keeper pin and a brass slide](../Examples/videos/230-janus.mp4) come out in order and slide back into place. [Ask MCP for the sequence](mcp.md#plan-a-removal-sequence), then widen the key to see a design that fits when assembled but traps the slide.

[Review tolerance limits in Model → Design Checks](assembly-motion.md#review-design-checks). [Save the design checks inside a model](mcp.md#carry-design-checks-with-the-model). Open Janus in a new session and run its withdrawal test without a separate file. Use the same checks to rank edits and protect the final change. [Find the smallest permitted repair](mcp.md#find-the-smallest-permitted-repair) and [review the result offline](../Examples/studies/230-janus.html).

[Protect the finished liner](mcp.md#repair-a-fit-while-protecting-one-component) during a fit repair or [restrict a cut to two edge zones](mcp.md#restrict-cuts-to-permitted-zones). MacCad checks the material removed and added in each proposal.

### Design a transmission and inspect its motion

[Watch Hyperion’s five planets](../Examples/videos/229-hyperion.mp4) turn inside a fixed ring. Select a gear and [open the motor editor](assembly-motion.md#drive-a-planet-carrier) to see its speed. The new carrier and planet links calculate the orbit and spin from the gear sizes. [Build the transmission through MCP](mcp.md#design-a-planetary-reducer) from a target ratio and housing diameter.

[![Five orbiting planets in Hyperion](../Examples/screenshots/229-hyperion.png)](../Examples/collections/gears.md#229-hyperion-planetary-drive)

[Build a reducer from a target ratio](mcp.md#design-a-gear-train-from-a-ratio). MacCad finds gear counts that fit the shaft spacing, aligns both meshes and checks the starting clearances. Include the motor in the same preview. [Open Alrescha](../Examples/collections/gears.md#228-alrescha-reduction-drive) or watch six input turns become one output turn.

[![Alrescha’s four gears and jeweled bearing caps](../Examples/screenshots/228-alrescha.webp)](../Examples/videos/228-alrescha.mp4)

[Check a moving gear mesh](mcp.md#check-a-running-gear-mesh). Sample a single tooth pitch, jump to the tightest gap and inspect a section through the two teeth. [Choose a tooth thickness](mcp.md#choose-a-tooth-thickness-that-survives-variation) that keeps the sampled gaps in range at both tolerance limits. The motor editor and MCP now skip redundant checks for rigidly connected parts after a clear pose.

[![Alrescha output gear clearance measured during rotation](../Examples/screenshots/228-alrescha-clearance.webp)](mcp.md#check-a-running-gear-mesh)

[Find collisions throughout an assembly](mcp.md#find-interference-across-an-assembly), including hidden parts. Inspect the shared material in red and reject a proposed edit if it introduces interference.

[Probe a spindle from a picture](mcp.md#look-through-an-assembly). Choose a point on Riverton and see both walls of the hollow spindle, the bore and the gaps behind the housing. [Save the line as a check](mcp.md#preserve-a-passage-through-an-edit) to keep a hidden passage clear and catch shifted walls before applying an edit. [Try a round gauge](mcp.md#check-a-passage-diameter) to measure how much room remains on each side and locate the tightest point. If it misses, [find a better axis](mcp.md#find-a-better-axis) and keep the adjusted position for later checks.

[![Riverton’s spindle walls and bore measured from a Studio image](../Examples/screenshots/199-riverton-probe.webp)](mcp.md#look-through-an-assembly)

### Compare proposed designs through MCP

[Give Porrima a target mass and moment of inertia](mcp.md#solve-for-mass-and-inertia-together). MacCad varies both dimensions of the brass rim, measures the entire assembly and checks both goals before applying. Unchanged solids reuse their geometric mass properties across trials. [See exactly what changed](mcp.md#see-what-material-changed) with separate views of material removed and added.

[![The original Porrima flywheel beside the solved rim](../Examples/screenshots/226-porrima-solved.webp)](../Examples/collections/hardware.md#226-porrima-inertia-wheel)

[Find the dimension that controls Spica’s roller clearance](mcp.md#find-the-dimension-that-controls-a-gap). Measure each input’s effect, solve for the required gap and check the adjacent shaft fit on the proposed assembly. [Reuse both requirements](mcp.md#reuse-design-requirements) to block an edit or check a saved copy.

[Compare four Mirzam variants](mcp.md#run-a-design-study) in one request. Vary up to three named dimensions, check fit, rank the valid results and preview a candidate before applying it as a single undoable edit.

[Compare Denebola’s wheels in Photo Studio](mcp.md#compare-designs-in-photo-studio). See up to four alternatives together at the same scale with their measured results in one PNG.

[Balance two unequal weights](mcp.md#balance-a-mechanism-with-goal-seek) by asking for a center of mass. Goal seek finds a driving dimension within your specified tolerance and shows every trial.

[Require an MCP plan to meet design limits](mcp.md#require-a-design-check-before-applying-edits). Check dimensions, mass, balance, inertia or clearance after the proposed edits. A missed limit stops the plan before it changes the document.

### Check the limits before applying an edit

[Check manufacturing limits on the Achernar spindle](mcp.md#test-manufacturing-limits-on-the-assembled-model). Vary up to five inputs and find which limit combinations leave too little or too much clearance. [Size the tolerances in shop increments](mcp.md#size-the-tolerances) and compare the passing band with the next rejected size.

[Check a full stroke against a proposed edit](mcp.md#require-a-clear-motion-path). On Sextans, find where the gap first falls short and inspect the smallest measured shortfall in a native section without moving the saved wheel. [Rank four pin diameters](mcp.md#rank-designs-through-a-full-turn) and pick the largest that clears the stop through the entire rotation.

[Measure the space a mechanism needs](mcp.md#measure-the-space-a-mechanism-needs). Fit a frame around [Saros Gallery](../Examples/collections/clocks.md#227-saros-gallery). Shrink the opening by 2 mm and see exactly where the handle comes too close to the upper rail. Before modeling a case, [reserve a window for Mirzam’s grip](mcp.md#reserve-space-for-moving-parts) and rule out designs that exceed it.

[Ask for a section of a failed fit](mcp.md#show-the-first-failed-fit) in the verification response. See the measured gap, the two bodies and the tolerance case. Save the PNG from Terminal with `--failure-image` or omit the travel samples for a shorter MCP response.

[Check travel at manufacturing limits](mcp.md#check-motion-at-manufacturing-limits). The 5.98 mm Sextans pin clears at its nominal size but fails at the upper limit. The study, offline comparison and command-line check show which diameter caused the shortfall.

[Share an offline motion study](mcp.md#share-a-motion-study). Step through the measured positions in Sextans, zoom in on the gap graph and see why a pin that clears at the end of travel still fails partway around the wheel.

[Zoom in on a measured clearance](mcp.md#see-a-measured-gap-in-section). A native sheet places the assembly, the cut through both parts and an enlarged view of the gap together.

[Inspect a study row or a pending plan](mcp.md#review-a-proposal-and-limit-its-scope) before editing. Compare changed bodies and limit an MCP apply to the intended parts.

[Check tolerances inside a plan](mcp.md#check-tolerance-corners-inside-a-plan) to catch a proposed fit that passes at nominal size and fails at a manufacturing limit.

[Pick from a native Studio image](mcp.md#pick-a-face-from-a-picture). Ask for a body, face, edge or vertex at a point and use its reference to select or measure the geometry.

Choose the [smallest liner by volume](mcp.md#choose-a-bore-that-passes-at-the-limits) that satisfies the gap limits on every sampled corner. Zoom in on [the loose case](mcp.md#inspect-a-rejected-corner) to see why the next size fails.

[Compare balance against inertia](mcp.md#trade-balance-against-inertia) on Wasat. MacCad plots the measured choices and identifies the ones where improving either goal would cost you on the other.

[![Wasat balance and inertia study](../Examples/screenshots/176-wasat-frontier.webp)](../Examples/screenshots/176-wasat-frontier.webp)

[Share a study as a single offline page](mcp.md#share-an-interactive-study). Pick a point on the tradeoff plot, drag a divider between two Studio views and read the measurements for each design.

[Find a spindle inside Monarch](mcp.md#find-parts-in-a-large-assembly) or a balance in Aurelia. Ask for the largest matches first and inspect their bounds, finish and mass without loading the full feature history into your client.

## MacCad 0.10.0

[Download MacCad 0.10.0](https://github.com/dshills/MacCad/releases/download/v0.10.0/MacCad.zip) · [Get the 224 matching examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.10.0.zip)

Open **218 Aurelia Chronograph**, recall **Nocturne** and choose **Play Drive**. The red hand completes one turn while the balance rocks twelve times. In **Model → Motor Drive…**, select **Balance rim**, change **Cycles** to **6** and save. Play it again to see which parts keep the same speed.

[![Aurelia’s exposed movement and twin cobalt counters](../Examples/screenshots/218-aurelia.png)](../Examples/videos/218-aurelia.mp4)

### Mechanical intelligence

[Watch the Aurelia Chronograph](../Examples/videos/218-aurelia.mp4) or [open its editable model](../Examples/collections/clocks.md#218-aurelia-chronograph). One six-second clock drives the mesh ratios, balance, pallet fork and hands. Change a [timed track](assembly-motion.md#synchronize-independent-tracks), [engrave your own mark](solid-modeling.md#engrave-a-planar-face) and [compare two lighting setups](inspection-and-exchange.md#compare-and-export-studio-shots). The [MCP walkthrough](mcp.md#automate-the-aurelia-chronograph) performs the same edits and exports.

- [Lacerta](../Examples/collections/products.md#219-lacerta-optical-stage) demonstrates cylindrical, planar, pin-slot and ball joints.
- [Saros](../Examples/collections/clocks.md#220-saros-contact-stop) stops a crank at a slim pin even when its requested endpoint is clear.
- [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier) now includes two independent assembly sections, enlarged details and a [true-shape auxiliary view](shop-drawings.md#show-an-inclined-face-at-true-shape) in its [eight-sheet PDF](../Examples/drawings/217-capella-assembly.pdf).

### Independent joint motion and product rules

[Move the Mirzam crank](assembly-motion.md#move-the-mirzam-crank) along its slot, turn the sleeve at a fixed lift and swing the arm around its pivot. Check travel on the selected axis. [Compare the two grip heights](solid-modeling.md#check-product-options) and see why the longer one needs a deeper case. Both [axis control](mcp.md#define-and-edit-assembly-joints) and [compatibility rules](mcp.md#set-configuration-rules) are available through MCP.

### Design History

[Save a named snapshot](getting-started.md#compare-and-restore-designs), shorten Mirzam’s crank throw and compare both assemblies side by side. Drag the split across the grip, inspect the eight bodies that moved and restore the long throw as a separate editable design. [Use the same workflow through MCP](mcp.md#compare-and-restore-design-snapshots).

### Sheet metal

[Grus Instrument Tray](../Examples/collections/products.md#221-grus-instrument-tray) folds four walls from one sheet. [Change the stock thickness](solid-modeling.md#fold-an-instrument-tray) and inspect how the 57 openings and four bend lines move on the developed blank. [Automate the same edit and exports with MCP](mcp.md#automate-edge-flanges).

### Sheet nesting

[Fit seven Grus trays](../Examples/collections/products.md#221-grus-instrument-tray) on a sheet that holds six with the grain locked. [Nest Blanks](solid-modeling.md#nest-blanks-on-stock) previews margins, spacing and net material use. Export a full-scale DXF with optional bend layers from the editor or [through MCP](mcp.md#nest-and-export-sheet-blanks).

### Enclosures

[Errai Control Housing](../Examples/collections/products.md#222-errai-control-housing) has six ribbed posts around an engraved part number. [Adjust the grid and pilot holes](solid-modeling.md#add-mounting-bosses) in **Shell → Enclosure** or [preview the edit through MCP](mcp.md#automate-mounting-bosses). MacCad checks for wall intersections and shows how much material remains under each pilot.

### Supplier geometry

[Chara Selector Plate](../Examples/collections/inspection.md#223-chara-selector-plate) starts as an imported STEP solid. [Move its top face and heal the center bore](inspection-and-exchange.md#rework-a-step-solid), then [inspect the companion STL](inspection-and-exchange.md#inspect-an-stl-reference) for a missing triangle. Both workflows are available [through MCP](mcp.md#inspect-an-stl-and-rework-a-step-plate).

### Studio and 3D review

[Capella in north light](../Examples/collections/hardware.md#217-capella-bearing-carrier) puts a white and gold logo on cobalt clearcoat beside turned steel and matte nylon. [Match HDR brightness and move the decal](inspection-and-exchange.md#put-a-decal-on-capella), then share the assembly as [USDZ or GLB](inspection-and-exchange.md#share-a-3d-review). The [MCP workflow](mcp.md#share-a-branded-assembly) can produce both from one saved shot.

### Faster assembly rendering

Orbit [Monarch](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) or preview [Aurelia](../Examples/collections/clocks.md#218-aurelia-chronograph) in Photo Studio. Metal groups eligible parts into fewer draws and finds visible callout positions for Presentation sheets. Acceleration is automatic. [See the before and after timings](development.md#benchmark-metal-rendering).

### Large assembly STEP export

[Send the entire Monarch lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) in one ZIP. [Plan a STEP set](inspection-and-exchange.md#share-a-large-assembly-as-a-step-set), verify each file and match every imported part to its MacCad body ID. [Automate the handoff through MCP](mcp.md#export-a-verified-step-set).

### Fixes and compatibility

STL sections count shared edges once and omit diagonals inside flat patches. Studio shot lists stop when a rebuild fails or a visible decal loses its face. Keep a copy of older designs before saving edits that use new features.

## MacCad 0.9.0

[Install MacCad](getting-started.md#install-maccad) and [download the 217 examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.9.0.zip). Open a copy of **214 Saros Orrery**, choose **Play Drive → Hand Crank** and switch to the **Time machine** camera. Watch the Moon circle Earth as the planets travel around the Sun.

[![The Saros Orrery in MacCad](../Examples/screenshots/214-saros-orrery.png)](../Examples/videos/saros-orbit.mp4)

### Try the four new assemblies

| Open a copy | Try this |
| --- | --- |
| [214 Saros Orrery](../Examples/collections/clocks.md#214-saros-orrery) | [Follow the gears](assembly-motion.md#turn-the-crank-on-saros) from the hand crank to the lunar arm. |
| [215 Saros Crank](../Examples/collections/clocks.md#215-saros-crank) | Choose **Model → Move Joint**, select **Crank swing** and [drag the red grip](assembly-motion.md#move-a-joint-by-hand) through a quarter turn. The gear stack stays put. |
| [216 Alhena Gear Cluster](../Examples/collections/gears.md#216-alhena-gear-cluster) | Change `output_teeth` from 28 to 34. MacCad uses [Smart Joints](assembly-motion.md#smart-joints) to move the output wheel 6 mm and align its teeth. |
| [217 Capella Bearing Carrier](../Examples/collections/hardware.md#217-capella-bearing-carrier) | Choose **Drawing → Assembly Drawing…** and [follow the east screw](shop-drawings.md#draw-an-assembly) through the section and enlarged detail. Compare the [five-sheet PDF from 0.9.0](https://github.com/dshills/MacCad/blob/v0.9.0/Examples/drawings/217-capella-assembly.pdf). |

### Edit a face and preview the result

Open **02 Counterbored Mounting Plate**. [Drag the top face](solid-modeling.md#edit-a-face-on-the-model) from 10 to 17 mm. Compare the original and proposed solids before applying the edit. You can also double-click supported cylindrical faces and fillets to edit their dimensions.

[![Face edit with the original geometry overlaid on the proposed depth](screenshots/direct-preview.png)](solid-modeling.md#edit-a-face-on-the-model)

Large assemblies reuse unchanged geometry during edits. [Adaptive Detail](inspection-and-exchange.md) reduces viewport work while you move the camera. The [MCP guide](mcp.md) covers joint suggestions, movement, direct edits and drawing exports. Keep copies of documents you need to open in earlier releases.

## MacCad 0.8.0

[Install MacCad 0.8.0](getting-started.md#install-maccad) and [download the matching examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.8.0.zip). Try the adaptive workspace on Monarch, then open models 211–213 to explore the new gear tools. Keep a copy of any project you need to reopen in an older release.

### Follow a part from selection to motion

Open a copy of [209 Monarch Open Drive](../Examples/collections/lathe.md#209-monarch-open-drive). Find one component among 597 solids, then watch the whole machine run.

| [Select the chuck](getting-started.md#navigate-the-adaptive-workspace) | [Follow the carriage](assembly-motion.md#run-a-motor-drive) |
| --- | --- |
| [![Monarch with the chuck outlined and actions beside it](screenshots/workspace-monarch.png)](screenshots/workspace-monarch.png) | [![Full-window playback paused at 2.4 seconds](screenshots/workspace-playback.png)](screenshots/workspace-playback.png) |
| Choose **Assembly → Three jaw chuck**. Click **Isolate** to inspect the jaws, then **Exit Isolation** to bring the lathe back. | Click **Play Drive**, choose **Power feed** and pause at **2.4 s**. The carriage has moved **9.6 mm**. Try **0.5×** to study the motion at half speed. |

Choose **Done** to return to the model. Use **Inspect** to cut a [section](inspection-and-exchange.md#blueprint-and-section), **Studio** to [light the assembly](inspection-and-exchange.md#photo-studio), or **Drawing** to [open a sheet or parts list](shop-drawings.md#choose-an-output).

### Design a gear around its shaft

Use a copy of each model. In **Model → Parameters…**, change the named value, then choose **Preview** and **Apply**.

| [211 · Alphard](../Examples/collections/gears.md#211-alphard-keyed-gear) | [212 · Thuban](../Examples/collections/gears.md#212-thuban-hub-drive) | [213 · Denebola](../Examples/collections/gears.md#213-denebola-spoked-drive) |
| --- | --- | --- |
| ![Keyway cut through a herringbone gear](../Examples/screenshots/211-alphard-keyed-gear.webp) | ![Raised steel pinion hub beside a brass wheel](../Examples/screenshots/212-thuban-hub-drive.webp) | ![Brass wheel with six spokes](../Examples/screenshots/213-denebola-spoked-drive.webp) |
| Change `key_angle` from **55° to 145°**. The [keyway](solid-modeling.md#cut-a-bore-keyway) turns a quarter turn while the teeth stay put. | Reduce `reach` from **12 to 6 mm**. The [two hubs](solid-modeling.md#extend-a-gear-hub) sit level and the pinion teeth stay 16 mm wide. | Change `arms` from **6 to 8**. Only the brass wheel gains [two spokes](solid-modeling.md#make-a-spoked-gear). |

To compare the designs from the same angle, start from the original Denebola and [switch between Current and Proposed](solid-modeling.md#make-a-spoked-gear). You can also [build the wheel through MCP](mcp.md#make-a-spoked-gear).

### Motion and export fixes

- Motor movies exported from Model account for rotating parts as well as linear travel when framing the shot.
- A change in body visibility during an MCP STL export stops the outdated export and preserves the existing destination file.
- [Parts list CSV exports](shop-drawings.md#parts-list) now allow up to 4 MiB for large assemblies with individual part IDs and mass data.

## MacCad 0.7.0

[Download the 0.7.0 examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.7.0.zip) and unzip the archive. Open a copy of **Examples/209 Monarch Open Drive.maccad**. Click **Play Drive** beside **Saved Views** and watch three turns of the spindle advance the carriage 24 mm.

[![Monarch in the MacCad workspace with Play Drive beside Saved Views](screenshots/monarch-motion-controls.png)](assembly-motion.md#run-a-motor-drive)

### Try the 12 new models

- **Run the lathe.** Set Monarch to 60 RPM and press Play again. The same move takes three seconds. [Check the motion for collisions](assembly-motion.md#check-for-collisions), [export a movie](assembly-motion.md#export-a-movie) or [automate the run through MCP](mcp.md#run-a-motor-and-export-a-movie).
- **Build a spindle.** Explore the [228-solid Riverton](../Examples/collections/machine-tools.md#199-riverton-lathe-spindle), then [change the nose taper and bearing seat](solid-modeling.md#turn-a-precision-shaft) or [machine a knurled grip](solid-modeling.md#make-a-knurled-grip). [Import eight mechanical parts](solid-modeling.md#import-the-monarch-mechanical-parts) to use in your own models.
- **Prepare drawings.** [Dimension a shaft](shop-drawings.md#dimension-a-shaft-and-mark-its-inspection-requirements), mark circularity, runout and surface finish, or [check a fit and stack up tolerances](shop-drawings.md#try-a-standard-fit-or-a-tolerance-stack). Follow item balloons across the [36-page lathe parts list](../Examples/drawings/monarch-parts-list.pdf).
- **Light an assembly.** Recall **Unpacked** in [Spica](../Examples/collections/hardware.md#210-spica-bearing-showcase). [Rotate the HDR lighting](inspection-and-exchange.md#photograph-an-exploded-assembly), adjust focus and bring the bearing back together. Try glass, acrylic, cast iron and knurled finishes.
- **Make room for the model.** Expand the window to give the viewport more space while the sidebar stays compact. MacCad remembers the window size and position between launches.

## MacCad 0.6.0

Open any of the 34 new models in [the 0.6.0 example set](https://github.com/dshills/MacCad/archive/refs/tags/v0.6.0.zip). Try reversing the teeth inside a planetary gearbox, steering a loft with two guides or moving a whole row of cooling fins with one angle.

| [Dabih · Herringbone gears](../Examples/collections/gears.md#195-dabih-planetary-drive) | [Sabik · Paired guides](../Examples/collections/surface.md#193-sabik-venturi) | [Furud · Angled patterns](../Examples/collections/fixtures.md#197-furud-index-plate) |
| --- | --- | --- |
| ![Three planets inside a blue herringbone ring](../Examples/screenshots/195-dabih.webp) | ![A narrow brass throat meeting a round flange](../Examples/screenshots/193-sabik.webp) | ![A sloping grid of twelve level indicators](../Examples/screenshots/197-furud.webp) |

**Before you edit**, duplicate the entire `.maccad` package in Finder. Open the copy with **File → Open**. For a named value, choose **Model → Parameters…**, change the value, then **Preview → Apply**. For a feature name, select it in the navigator and choose **Edit Feature**. Use **⌘Z** to compare the result with the original. Each project link leads to the model, its screenshots and a longer exercise.

The [Twin Helix](../Examples/collections/surface.md#163-almach-twin-helix) also shows a fix for gaps in the mesh on tightly wound coils. Try [Fine STL](inspection-and-exchange.md#choose-stl-mesh-quality) to export smoother curves.

## Explore the new models

### Drives, finishes and inspection

- [Menkent Twin Pinion](../Examples/collections/gears.md#165-menkent-twin-pinion) uses opposite [profile shifts](solid-modeling.md#shift-an-external-gear-profile) to fit two 12-tooth pinions alongside a 36-tooth wheel. Turn the drive and measure the gaps without moving the shafts.
- [Tarazed Spacing Track](../Examples/collections/fixtures.md#166-tarazed-spacing-track) uses [variable path pattern pitch](solid-modeling.md#vary-path-pattern-pitch). Reverse the spacing of 17 carriers around a U-turn while both ends stay in place.
- [Hamal Strip Spring](../Examples/collections/hardware.md#167-hamal-strip-spring) winds [rectangular stock](solid-modeling.md#wind-a-rectangular-strip) around a guide. Change the gauge, measure the gap under the retainer and compare the saved Studio view.
- [Kitalpha Regulator](../Examples/collections/clocks.md#168-kitalpha-regulator) combines [eight new finishes](solid-modeling.md#solid-appearance) on one dial. Recall its three Studio views to compare the brushed case, enamel ring and polished gears.
- [Merak Fairing](../Examples/collections/transport.md#169-merak-fairing) pairs a Studio portrait with [Zebra Stripes](inspection-and-exchange.md#inspect-zebra-stripes). Rotate the bands to inspect changes in surface direction along the fairing.
- [Ascella Draft Gauge](../Examples/collections/inspection.md#170-ascella-draft-gauge) shows five tapered bosses in [Draft Analysis](inspection-and-exchange.md#inspect-draft-angles). Change the pull direction, then edit a shallow wall and recheck it.
- [Rasalas Rack Slide](../Examples/collections/gears.md#171-rasalas-rack-slide) has independent [mounting extensions](solid-modeling.md#extend-a-gear-rack). Lengthen a slotted pad while preserving the pitch and position of the teeth.

### Sketches, sheet metal and mass properties

- [Phecda Keyhole Panel](../Examples/collections/panels.md#172-phecda-keyhole-panel) uses [dimensioned keyhole slots](sketching.md#sketch-a-keyhole-slot). Slide the screws into the necks, then narrow the slots and check the fit.
- [Gacrux Mounting Rail](../Examples/collections/fixtures.md#173-gacrux-mounting-rail) carries [keyhole punches](solid-modeling.md#punch-a-keyhole) from a folded sheet to the DXF, SVG and punch schedule. Change six slots together without moving their entries.
- [Algedi Belt Drive](../Examples/collections/gears.md#174-algedi-belt-drive) uses a [tangent belt path](sketching.md#sketch-a-belt-path). Slide the carriage and swap pulley sizes to see the wrap and contact length change.
- [Alula Scissor Lift](../Examples/collections/mechanisms.md#175-alula-scissor-lift) turns one angle into horizontal and vertical travel. Try [eight new formula functions](solid-modeling.md#drive-a-mechanism-with-formulas) and copy examples from the Parameters editor.
- [Wasat Balance Beam](../Examples/collections/mechanisms.md#176-wasat-balance-beam) demonstrates [assembly mass properties](inspection-and-exchange.md#measure-assembly-mass). Move a weight and track the combined centroid and inertia.
- [Syrma Trim Rotor](../Examples/collections/studio.md#177-syrma-trim-rotor) uses [saved densities](inspection-and-exchange.md#measure-with-saved-densities) to calculate a mixed-material assembly’s center of mass. Change a single insert and keep its finish.
- [Zaniah Gauge Set](../Examples/collections/inspection.md#178-zaniah-gauge-set) shows how one heavier sleeve changes the [parts list and CSV](shop-drawings.md#weigh-a-parts-list) while the eight linked sleeves stay on one row.

### Tooth profiles, lofts and printing

- [Lesath Index Socket](../Examples/collections/fixtures.md#179-lesath-index-socket) links the [vertex angles](sketching.md#set-the-first-vertex-angle) of a hex driver, socket and gold inlay to one parameter. Turn the assembly and check the gap between flats.
- [Thalassa Twist Column](../Examples/collections/surface.md#180-thalassa-twist-column) winds a hollow hexagonal loft through 90°. [Change the turn between sections](solid-modeling.md#twist-a-polygon-loft) to straighten three columns together.
- [Mirzam Helical Drive](../Examples/collections/gears.md#181-mirzam-helical-drive) pairs brass and steel gears on parallel shafts. [Set the helix angle](solid-modeling.md#mesh-two-helical-gears) to zero to compare their fit with straight teeth.
- [Rotanev Herringbone Drive](../Examples/collections/gears.md#182-rotanev-herringbone-drive) reverses the [chevrons on three gears](solid-modeling.md#make-a-herringbone-gear) while the teeth at both ends stay in position.
- Match a [helical rack](solid-modeling.md#mesh-a-helical-rack) to two pinions in [Kochab](../Examples/collections/gears.md#183-kochab-rack-drive). One angle straightens all three sets of teeth and shortens the backing.
- Flare a [round neck into a hexagonal mouth](solid-modeling.md#loft-from-a-polygon-to-a-circle). Change one wall thickness across seven offset horns in [Matar Intake](../Examples/collections/transport.md#184-matar-intake).
- Use a [spline to bend a hexagon into a circular port](solid-modeling.md#guide-a-polygon-to-a-circle). Adjust the sweep of all eight brass ducts in [Zaurak](../Examples/collections/surface.md#185-zaurak-flow-bridge) without moving the ports.
- [Fine STL](inspection-and-exchange.md#choose-stl-mesh-quality) adds detail to round ports and curved walls. Compare the two mesh settings on one duct in [Zaurak](../Examples/collections/surface.md#185-zaurak-flow-bridge).
- [Verified printing through MCP](mcp.md#export-verified-stl-files) supports per-body ZIPs, separate shells and native union. Inspect a body pair and check the triangle count and volume after export.

### Machining and hardware

- Set the [first tooth angle](sketching.md#turn-a-splined-shaft) on a splined shaft. In [Alzirr](../Examples/collections/hardware.md#186-alzirr-indexed-coupling), the shaft and two sockets follow the same angle parameter.
- Rotate a [keyway](sketching.md#turn-a-keyway) to a precise angle. In [Celaeno](../Examples/collections/hardware.md#187-celaeno-keyed-rotor), the shaft slot, hub recess and key share a single parameter.
- Size a [Dogbone Pocket](sketching.md#cut-a-dogbone-pocket) for a square tab and preview how far the cutter extends beyond the straight walls. The [Talitha fixture](../Examples/collections/fixtures.md#188-talitha-tab-fixture) fits three brass tabs in six patterned pockets.
- Drill [counterbores and countersinks from a sketch plane](solid-modeling.md#drill-from-a-sketch-plane) across multiple bodies in [Sulafat Lens Mount](../Examples/collections/products.md#189-sulafat-lens-mount). Each drawing reports the opening at that plate, including where the seat ends flush with the surface.
- Size a [flush socket-head seat](solid-modeling.md#fit-a-socket-head) from the hardware catalog. Try lifting the front screw in [Marfik](../Examples/collections/fixtures.md#190-marfik-clamp). Rear plate drawings can now identify entries on both sides of a split surface.
- [Seat a socket-head fastener](solid-modeling.md#seat-a-fastener) on a circular edge. The screw follows the rim as the model changes. Try moving the jaw in [Alphecca](../Examples/collections/fixtures.md#191-alphecca-sliding-clamp).
- Place screws or other solids with [Sketch Point Pattern](solid-modeling.md#pattern-a-body-at-sketch-points). In [Wezen](../Examples/collections/flow.md#192-wezen-valve-cover), one sketch drives both the counterbores and the screws.
- [Control a polygon-to-circle loft with two guides](solid-modeling.md#control-a-polygon-to-circle-loft-with-two-guides). Adjust the width of [Sabik’s throat](../Examples/collections/surface.md#193-sabik-venturi) without moving either flange.
- Choose [T-bone reliefs](sketching.md#cut-a-t-bone-pocket) along X or Y to protect the webs between adjacent slots. Compare the two layouts on [Saiph](../Examples/collections/fixtures.md#194-saiph-mortise-plate).

### Ring gears and angled patterns

- Cut [helical or herringbone teeth inside a ring](solid-modeling.md#build-a-helical-ring-gear). In [Dabih](../Examples/collections/gears.md#195-dabih-planetary-drive), one parameter reverses all five gears’ chevrons.
- [Rotate a rectangular sketch pattern](sketching.md#rotate-a-rectangular-sketch-pattern) while keeping the copies parallel. One angle tilts [Rukbat’s two vent banks](../Examples/collections/panels.md#196-rukbat-vent-panel) in opposite directions.
- [Rotate rectangular solid patterns](solid-modeling.md#rotate-a-rectangular-solid-pattern) for holes, extrusions, revolutions and bodies. [Furud](../Examples/collections/fixtures.md#197-furud-index-plate) keeps twelve controls aligned with their bores as the rows change slope.
- [Angle a linear feature repeat](solid-modeling.md#angle-a-linear-feature-repeat) to turn a row of existing holes, pockets, or bosses. [Acamar](../Examples/collections/cooling.md#198-acamar-cooling-bridge) pairs each raised fin with a matching recessed inlay.

## Keep exploring the 0.5.0 models

[Gear trains](#check-a-planetary-drive) · [Shaft fits](#fit-a-shaft-to-a-hub) · [Coils](#wind-a-spring-or-tube) · [Patterns](#space-parts-along-a-route) · [Sketch profiles](#steer-a-cut-with-an-angle) · [Walls and fillets](#shape-a-wall-or-a-grip) · [Workspace and motion](#try-the-050-workspace)

## Check a planetary drive

| [Ankaa · internal ring gear](../Examples/collections/gears.md#157-ankaa-planetary-drive) | [Hadar · rack and pinion](../Examples/collections/mechanisms.md#159-hadar-index-drive) |
| --- | --- |
| ![Three silver planets between an orange sun and a blue annulus](../Examples/screenshots/157-ankaa.webp) | ![A pinion meshing with a straight rack at a 25° pressure angle](../Examples/screenshots/159-hadar-steep.webp) |

1. Open **157 Ankaa Planetary Drive** in **Top** view. Before turning anything, open **Measure → Interference → Check Groups…**. Put **Sun** and **Annulus** in A and **Planet 1**, **Planet 2** and **Planet 3** in B.
2. Set **Minimum gap** to **0.11 mm** and click **Check Pairs**. All six pairs pass. Repeat at **0.12 mm**. All six fall short, even though the teeth do not overlap. Select a result and use **Fit Pair** to see the gap of about **0.113 mm**. [Read the two reports](inspection-and-exchange.md#read-a-clearance-report-on-ankaa)
3. Close the check and change `sun_angle` from **0° to 30°**. Follow the pockets in the gears. The planets turn 30° clockwise on fixed pins and the ring turns 10° clockwise. Formulas set this pose. A clearance result applies only to the position you measured.
4. Increase `rim_stock` from **9 to 13 mm**. The [ring gear](solid-modeling.md#build-an-internal-ring-gear) grows from Ø131 to Ø139 mm outside. The pitch diameter stays at 108 mm.

| Try another drive | Change | What to check |
| --- | --- | --- |
| [142 Mizar](../Examples/collections/gears.md#142-mizar-spur-drive) | `face_width` from 8 to 14 mm | Both [spur gears](solid-modeling.md#build-a-spur-gear) grow toward the collars. The counterbores follow their faces. |
| [143 Procyon](../Examples/collections/gears.md#143-procyon-satellite-gears) | Set `sun_angle` to 15° and `flank_trim` to 0.45 mm together | The satellites turn 30° clockwise. [Tooth thinning and phase](solid-modeling.md#set-tooth-clearance-and-phase) bring the closest gap to about 0.423 mm. |
| [144 Mintaka](../Examples/collections/gears.md#144-mintaka-opposed-racks) | Set `stroke` to 20 mm, then −20 mm | The [two racks](solid-modeling.md#build-a-gear-rack) slide in opposite directions and the pinion reverses. |
| [159 Hadar](../Examples/collections/mechanisms.md#159-hadar-index-drive) | Raise `mesh_angle` from 14.5° to 25° | The [shared pressure angle](solid-modeling.md#match-pressure-angles) brings both base pitches to 5.6945 mm. The pinion pitch diameter stays at 64 mm. |

## Fit a shaft to a hub

Choose a profile in **Sketch → Precision tools**. **Extrude** the shaft profile and **Cut** the matching profile into a hub. To check the saved examples, use **Top** view, then select the named bodies in **Measure → Interference**. These are modeled gaps in the displayed pose.

| Profile | Edit the example | Check the fit |
| --- | --- | --- |
| [One or two flats](sketching.md#sketch-a-d-shaft-or-matching-bore) | [148 Aldebaran](../Examples/collections/hardware.md#148-aldebaran-twin-coupler) · Set `flat_offset` to 6 mm | Hide the shafts to see the sockets follow the flats. Each keeps 0.25 mm clearance. |
| [Keyway](sketching.md#sketch-a-keyed-shaft-or-bore) | [158 Regor](../Examples/collections/hardware.md#158-regor-keyed-hub) · Set `key_width` to 14 mm | Compare **Parallel key** with **Slotted shaft** and **Keyed bushing**. The gaps are 0.10 and 0.15 mm. |
| [Straight-sided spline](sketching.md#sketch-a-splined-shaft-or-bore) | [160 Sargas](../Examples/collections/hardware.md#160-sargas-spline-coupling) · Set `tooth_width` to 8 mm | The twelve recesses widen to 8.24 mm. **Drive spline** and **Broached sleeve** remain 0.12 mm apart. |

## Wind a spring or tube

| [163 Almach · 32 mm end diameter](../Examples/collections/surface.md#163-almach-twin-helix) | Same pair of tubes · 108 mm end diameter |
| --- | --- |
| ![Silver and copper tubes narrow toward the top of a spindle](../Examples/screenshots/163-almach.webp) | ![The same tubes flare outward above the base](../Examples/screenshots/163-almach-flared.webp) |

1. In **Almach Twin Helix**, change `crown` from **32 to 80 mm**. Both [tapered coils](solid-modeling.md#taper-a-coil) become cylindrical because the two end diameters now match.
2. Change it again to **108 mm**. Edit **Copper winding**. The tube length has grown from the original 712.30 mm to 1,185.93 mm. The bore is still 6.2 mm and the four turns still rise 104 mm.
3. To change the bore alone, open [150 Arcturus](../Examples/collections/cooling.md#150-arcturus-counterflow-coil). Increase `tube_wall` from **1.25 to 3.5 mm**. The [hollow tubes](solid-modeling.md#wind-a-hollow-tube) keep their 12 mm outside diameters and 4 mm gap. Each bore shrinks to 5 mm.

**Change the spacing.** In [164 Diphda](../Examples/collections/hardware.md#164-diphda-spring-strut), set `start_spacing` to **14 mm** for evenly spaced turns, then **21 mm** to move the tight turns to the cap. The end pitch uses `28 mm - start_spacing`. The [average pitch](solid-modeling.md#vary-the-pitch-of-a-coil) stays at 14 mm, so six turns still span 84 mm between end centers.

**Change the height.** In [149 Capella](../Examples/collections/mechanisms.md#149-capella-spring-press), lower `winding_pitch` from **10 to 6.5 mm**. Both [constant-pitch springs](solid-modeling.md#wind-a-helical-coil) shorten by 21 mm. Measure **Punch** against **Die insert** to check the remaining 2 mm. The model links the dimensions by formula. It does not predict spring force.

## Space parts along a route

| [153 Bellatrix · 20 shoes](../Examples/collections/mechanisms.md#153-bellatrix-indexing-loop) | 32 shoes on the same path |
| --- | --- |
| ![Twenty shoes and pivots on two straights and four quarter arcs](../Examples/screenshots/153-bellatrix.webp) | ![Twelve additional shoes evenly distributed around the same loop](../Examples/screenshots/153-bellatrix-close.webp) |

In **Bellatrix Indexing Loop**, edit **Shoes around loop**. Check **Spacing on Path**, then cancel. Raise `shoe_count` from **20 to 32** and inspect the same feature. Spacing drops from **23.57 to 14.73 mm**. The collars and pivots turn with the shoes through each bend. [Connected Curves](solid-modeling.md#follow-connected-curves) can follow 2 to 16 curves in one sketch.

| Keep this fixed | Try this edit | Result |
| --- | --- | --- |
| Endpoints of a [spline path](solid-modeling.md#pattern-a-body-along-a-sketch-curve) | [152 Alhena](../Examples/collections/mechanisms.md#152-alhena-s-curve-conveyor) · Raise `slat_count` from 11 to 17 | **Follow Tangent** turns the slats through the S bend. The first and last slats stay put. |
| Number of positions with [Fixed Pitch](solid-modeling.md#set-a-fixed-pitch) | [154 Electra](../Examples/collections/mechanisms.md#154-electra-contact-rotor) · Raise `contact_pitch` from 13 to 17 mm | **Seam Gap** falls from 129.99 to 53.99 mm along the circle. This measures center spacing. |
| Height of a [helical pattern](solid-modeling.md#pattern-bodies-along-a-helix) | [151 Antares](../Examples/collections/flow.md#151-antares-helical-rotor) · Raise `index_angle` from 12° to 27° | Twenty steps turn the 21 vanes through 540°. The top vane still starts 80 mm above the first. |
| Outlets of three [300° sweeps](solid-modeling.md#sweep-around-a-half-turn-or-longer-bend) | [155 Elnath](../Examples/collections/cooling.md#155-elnath-cooling-plate) · Raise `inlet_trim` from 6 to 54 mm | All three pipes shorten by 48 mm. The inlet on the smallest radius moves through the largest angle. |

## Steer a cut with an angle

| [162 Avior · 15° ports, 1 mm corners](../Examples/collections/flow.md#162-avior-port-rotor) | 65° ports, 4 mm corners on the outer ring |
| --- | --- |
| ![Two rings of narrow rounded openings reveal copper and blue inserts](../Examples/screenshots/162-avior.webp) | ![The outer openings turn toward the rim and the inner openings turn the other way](../Examples/screenshots/162-avior-turned.webp) |

In **Avior Port Rotor**, choose **Top**. Set `port_angle` to **65°** and `corner_radius` to **4 mm** together. The two rows turn in opposite directions. The [rounded rectangles](sketching.md#rotate-a-rounded-rectangle) on the outside still measure 24 × 10 mm. Inspect **Port rotor** alone. Its volume increases from about 101,684 to 103,423 mm³ because larger corners remove less material.

- **Rotate a straight edge.** In [161 Mirfak](../Examples/collections/flow.md#161-mirfak-vane-cascade), change `vane_angle` from **18° to 66°**. The 16 inner and 24 outer vanes turn in opposite directions. Edit **Inner vane profile** to see the [anchored rectangle](sketching.md#rotate-a-rectangle-about-its-anchor) still centered 33 mm from the axis.
- **Extend a curved opening.** In [147 Algol](../Examples/collections/fixtures.md#147-algol-timing-plate), change `track_arc` from **16° to 44°**. Twelve [arc slots](sketching.md#sketch-a-dimensioned-arc-slot) lengthen around the plate. The rollers stay at their starting ends.
- **Extend a guide.** In [156 Suhail](../Examples/collections/inspection.md#156-suhail-travel-gauge), change `travel` from **135° to 255°**. A single [dimensioned arc](sketching.md#sketch-a-dimensioned-arc) drives the rail and all 13 shoes. Their angular spacing rises from 11.25° to 21.25°.

## Shape a wall or a grip

| [145 Dubhe · 50° reverse angle](../Examples/collections/mechanisms.md#145-dubhe-cutaway-motor) | 170° reverse angle |
| --- | --- |
| ![A half-open motor guard exposes the copper coils](../Examples/screenshots/145-dubhe.webp) | ![The longer guard leaves a narrow opening at the front](../Examples/screenshots/145-dubhe-closed.webp) |

Edit **Guard sleeve** in **Dubhe Cutaway Motor**. Choose **Show Inputs** to see the [two revolve angles](solid-modeling.md#set-independent-angles-on-a-revolve), then cancel. Change `return_arc` from **50° to 170°**. The forward side stays at 130°, leaving a 60° opening. For equal growth on both sides, open [141 Deneb](../Examples/collections/machine-tools.md#141-deneb-segmented-chuck) and raise `shoe_arc` from **36° to 54°**. Each [symmetric revolve](solid-modeling.md#center-a-revolve-on-the-sketch) gains 9° at each end.

### Choose where the material goes

| Start with | Change | Inspect the result |
| --- | --- | --- |
| [133 Vela](../Examples/collections/hardware.md#133-vela-sleeve-carrier) · [Thicken Face](solid-modeling.md#thicken-a-face) | Edit **Sleeve 1 skin** to 6 mm. Set **Roll outside corners** to 7 mm. | The bore narrows to Ø20 mm. The [rounded tray](solid-modeling.md#round-the-corners-of-an-outward-shell) grows to 134 mm wide around a 120 mm cavity. |
| [134 Tethys](../Examples/collections/flow.md#134-tethys-vane-wheel) · [Freeform face](solid-modeling.md#thicken-a-freeform-face) | Triple `vane_wall` to 4.8 mm | Inspect **Vane skin** to see how one loft face shapes all 18 vanes. |
| [135 Oberon](../Examples/collections/hardware.md#135-oberon-spring-fixture) · [Symmetric](solid-modeling.md#center-a-wall-on-a-surface) | Raise `leaf_gauge` from 2 to 5 mm | Cut at X = 0 in **Inspect → Section**. Select **Centered spring** in **Body areas**. Its centroid stays at Z = 24 mm. |
| [136 Callisto](../Examples/collections/hardware.md#136-callisto-seal-cartridge) · [Two Sides](solid-modeling.md#set-independent-wall-distances) | Set `bore_stock` to 7.25 mm, then `rim_stock` to 9.5 mm | The inner gap reaches 0.75 mm first. The second edit reduces the outer gap to 0.50 mm without changing the bore. |
| [137 Aquila](../Examples/collections/flow.md#137-aquila-spherical-rotor) · [Spherical face](solid-modeling.md#thicken-a-spherical-face) | Raise `band_wall` from 4 to 16 mm | Cut at Y = 0. The retainer grows both ways and the gap to the rotor drops to 2 mm. |
| [139 Altair](../Examples/collections/surface.md#139-altair-rolled-bellmouth) · [Thin Revolve](solid-modeling.md#revolve-a-thin-wall) | Raise `lip_wall` from 2 to 6 mm | Cut at Y = 0. The throat narrows from Ø46 to Ø42 mm. |
| [140 Elara](../Examples/collections/cooling.md#140-elara-heat-exchanger) · [Extrude and Revolve wall sides](solid-modeling.md#choose-which-side-of-the-path-gets-material) | Raise `tube_wall` from 2 to 5 mm | The feed grows outward and the jacket grows inward. All six radial gaps shrink to 1 mm. |
| [146 Aries](../Examples/collections/surface.md#146-aries-return-bend) · [Sweep wall sides](solid-modeling.md#choose-which-side-of-the-sweep-section-grows) | Raise `wall` from 1.5 to 3.5 mm | Cut just inside a clamp. Check for 0.75 mm on either side of the middle pipe. |

### Vary the radius along an edge

In [131 Vega](../Examples/collections/surface.md#131-vega-contour-rail), edit **Crowned rail**. Change **Position (%)** from **50 to 35**. The [14 mm radius](solid-modeling.md#add-a-middle-radius) moves 18 mm along the edge while the end radii stay fixed.

In [138 Lyra](../Examples/collections/surface.md#138-lyra-contour-grip), edit **Finger contours** to inspect five [fillet stations](solid-modeling.md#vary-the-radius-at-several-stations). Cancel and reduce `grip_radius` from **14 to 5 mm**. The three broad curves on each side become shallower. The small radii stay at 3 mm. You can place up to eight intermediate stations on an edge.

## Try the 0.5.0 workspace

1. Open **MacCad → Settings… → Workspace** and choose **Open in a new tab**. Open Vega and [132 Carina](../Examples/collections/clocks.md#132-carina-helical-dial). Use Control-Tab to switch between them or **Window → Move Tab to New Window** to compare them side by side.
2. Under **Appearance**, [try the ten theme previews](getting-started.md#choose-tabs-and-a-theme). The Blueprint theme changes workspace colors. For a drawing alongside the shaded part, choose **Inspect → Blueprint** in Vega. Zoom in on a hole and pause for the [finer outlines](inspection-and-exchange.md#inspect-small-features-in-blueprint).
3. Switch to Carina. Under **Model → Assembly Motion…**, choose **Dial lift**, set **Angle** to **180°** and preview. The pointer turns another quarter turn and rises 3 mm. Choose **Adaptive → Check Travel**, then expand **Sampled Positions** to see how a [helical joint](assembly-motion.md#turn-and-lift-the-carina-dial) converts each angle into lift.

| Carina · 90° and 3 mm lift | 180° and 6 mm lift |
| --- | --- |
| ![Brass pointer on the blue rotor at its starting angle](../Examples/screenshots/132-carina.webp) | ![A low view shows the rotor lifted above the bezel](../Examples/screenshots/132-lift.webp) |

**Repeat a project with AI.** [Connect an MCP client to the installed app](mcp.md#connect-a-client). Try the [Diphda pitch change](mcp.md#try-a-coil-edit) on a duplicate. You can also [build an internal gear](mcp.md#create-an-internal-ring-gear) or [check Carina’s travel](assembly-motion.md#drive-a-helical-joint-with-mcp).

## More projects from earlier releases

[Fold a hinge](#roll-a-hinge-and-check-its-blank) · [Shape a duct](#change-a-passage-while-keeping-its-connections-fixed) · [Check travel](#catch-a-tight-spot-between-sampled-positions) · [Compare variants](#compare-two-versions-of-a-part) · [Light a scene](#save-the-shot-and-reproduce-it) · [Automate checks](#automate-the-same-checks)

## Roll a hinge and check its blank

| 240° curl | 300° curl |
| --- | --- |
| [![Cut through the blue hinge leaf and hollow spindle with a wide opening](../Examples/screenshots/130-calypso-section.webp)](../Examples/screenshots/130-calypso-section.webp) | [![The same cut with the return leg closer to the flat leaf](../Examples/screenshots/130-calypso-wrapped.webp)](../Examples/screenshots/130-calypso-wrapped.webp) |

1. Open [Calypso Hinge](../Examples/130%20Calypso%20Hinge.maccad). Choose **Inspect → Section** and cut at **Y = 54 mm**.
2. Change `wrap_angle` from **240° to 300°**. The tail wraps farther around the spindle. Measure **Hinge leaf** against **Hollow spindle**. The radial clearance stays **1.5 mm**.
3. Edit **Rolled knuckle** and open **Blank Layout…**. Select the bend. The open arc shrinks from **120° to 60°** while the blank grows from **147.832 to 163.540 mm**.

For a parallel return, use an [open hem](solid-modeling.md#fold-an-open-hem). For a [curl](solid-modeling.md#roll-a-sheet-edge-into-a-curl), continue past 180° up to 359° in either direction. Leave room for the straight tail. The editor checks the two adjacent legs for contact.

Use [punch grids and rings](solid-modeling.md#repeat-a-punch-in-a-grid), [edge notches](solid-modeling.md#cut-edge-notches) and [corner clips](solid-modeling.md#clip-a-sheet-corner) to finish the blank. Export [DXF](solid-modeling.md#fold-and-unfold-sheet-metal) or [SVG](solid-modeling.md#inspect-the-blank-layout) for the outline, and CSV for [bends](solid-modeling.md#read-a-bend-table) and [punches](solid-modeling.md#export-punch-coordinates). These exports describe the sheet feature before later machining.

## Change a passage while keeping its connections fixed

| [Canopus · two guide rails](../Examples/collections/flow.md#129-canopus-offset-manifold) | [Adhara · two shell openings](../Examples/collections/hardware.md#127-adhara-spherical-coupling) |
| --- | --- |
| [![Six curved ducts with trapezoidal ports and copper trim](../Examples/screenshots/129-canopus-wide.webp)](../Examples/129%20Canopus%20Offset%20Manifold.maccad) | [![Section through the spherical sleeve and two flanges](../Examples/screenshots/127-adhara-section.webp)](../Examples/127%20Adhara%20Spherical%20Coupling.maccad) |

**Change the outside profile.** In Canopus, change `flare` from **12 to −12 mm**. At **Z = 45 mm**, choose one duct under **Body areas** in Section. Its cut material drops from **294 to 150 mm²**. The two guides move the sides while both flanges stay fixed. Use [paired guides](solid-modeling.md#guide-a-trapezoid-with-two-splines) to vary width, [chain splines](solid-modeling.md#join-cubic-guides-at-section-rims) for several bends, or [sweep a polygon](solid-modeling.md#sweep-a-polygonal-tube) to carry a constant section along a route.

**Change the inside profile.** In Adhara, change `skin` from **2 to 5 mm**. Cut at **Y = 0** and measure the two spherical faces. The outer diameter stays **80 mm** while the inner diameter drops from **76 to 70 mm**. [General Offset](solid-modeling.md#shell-a-solid-with-general-offset) also lets you preserve the inside fit, create a sealed cavity or open a curved wall.

**Inspect the cut.** In [Section](inspection-and-exchange.md#blueprint-and-section), expand **Area centroid** or **Second moments of area**. Select one body to see its own values. Try [Antares](../Examples/collections/flow.md#watch-the-principal-axes-turn) to see how the principal axes rotate as the five ducts move. The centroid marker and axes can appear in the exported viewport PNG.

## Catch a tight spot between sampled positions

Open [Acrux Incline Gauge](../Examples/collections/inspection.md#128-acrux-incline-gauge) and choose **Model → Assembly Motion…**. Set **Climb** to **74 mm**, **Gap against** to **Reference bush**, and **Minimum gap** to **0.13 mm**.

| Check Travel mode | What to look for |
| --- | --- |
| Quick | All five sampled positions pass. The sleeve passes closest to the bush between two of them. |
| Adaptive | The sample at **42.37 mm** shows a **0.125 mm** gap. The parts come too close without overlapping. |
| Adaptive at **0.125 mm** | The full stroke clears. |

An **unresolved** interval still needs investigation. See [how to interpret travel checks](solid-modeling.md#interpret-a-travel-check). For a stationary assembly, [compare groups of bodies](inspection-and-exchange.md#compare-groups-of-bodies) in Measure.

## Compare two versions of a part

Open [Atlas Radial Cooler](../Examples/collections/cooling.md#25-atlas-radial-cooler). Press **Command-K** and choose **Product Configurations**. Compare **Tower** and **Low profile**, then preview the shorter cooler. It has 16 fins instead of 32. The mounting flange and its eight holes stay fixed.

Choose **Export STL Archive…** for meshes of both variants or [export a fabrication package](solid-modeling.md#export-one-configuration-for-fabrication) for one. The latter includes the editable model, STEP, meshes, a drawing and a parts list. Both exports leave the current configuration in place.

For an individual pattern, try [Libra](../Examples/collections/fixtures.md#leave-two-sockets-empty). Clear two positions to leave their sockets vacant while keeping the original pitch. **Restore All** brings the connectors back.

## Save the shot and reproduce it

| [Alcyone · camera position](../Examples/collections/flow.md#aim-the-camera-on-alcyone) | [Mirach · shadows in a reflection](../Examples/collections/studio.md#121-mirach-shadow-theater) |
| --- | --- |
| [![View up through the lower ring of the Alcyone jet crown](../Examples/screenshots/125-alcyone-under.webp)](../Examples/screenshots/125-alcyone-under.webp) | [![Projected dots spell CAD in the polished base](../Examples/screenshots/121-mirach-lit.webp)](../Examples/screenshots/121-mirach-lit.webp) |

In **Views → Photo Studio**, recall **Low three-quarter** on Alcyone. Set **Camera Angles** to **−118° azimuth** and **−42° elevation**. Choose **Fill HD Frame** and compare the result with **Underside** in [Saved Views](inspection-and-exchange.md#save-a-camera-view).

On Macs with Metal ray tracing support, recall **Unshaded reflection** on Mirach and enable **Shadows in Reflections**. Look for **CAD** in the steel base. You can also [match custom finishes across bodies](solid-modeling.md#match-a-finish-across-bodies), [adjust softbox highlights and reflection depth](inspection-and-exchange.md#reflections-and-shadows), [tint each light](inspection-and-exchange.md#filter-each-studio-light) and [bounce color between parts](inspection-and-exchange.md#bounce-color-between-parts).

## Automate the same checks

With a [connected MCP client](mcp.md#connect-a-client), open a copy of Acrux and try this request.

> Check Climb from the saved position to 74 mm against Reference bush. Compare Quick and Adaptive at a 0.13 mm minimum. Report the first observed violation and the smallest sampled gap separately. Repeat Adaptive at 0.125 mm. Leave the saved position unchanged.

See the [travel result fields](mcp.md#check-assembly-travel) or try a [reviewable modeling plan](mcp.md#preview-and-apply-a-modeling-plan). You can also [compare product configurations](mcp.md#compare-and-switch-product-configurations), [export a fabrication package](mcp.md#export-configuration-archives) and [render a Studio image](mcp.md#render-a-native-studio-image).
