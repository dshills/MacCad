# MacCad changelog

[Download the latest release](https://github.com/dshills/MacCad/releases/latest) · [Illustrated walkthroughs](docs/whats-new.md) · [Earlier releases](https://github.com/dshills/MacCad/releases)

Dates follow the local release tags. The backfill starts with 0.38.0 and covers changes documented in the release notes and tagged commits.

## [0.60.0](https://github.com/dshills/MacCad/releases/tag/v0.60.0) · 2027-01-01

This release includes the Virtual Production work developed under 0.59.0.

### Added

- [Print Reliability](docs/print-reliability.md) records a printer fingerprint from gauge readings, imports CSV data and keeps physical fit results by setup and print direction. Run seeded virtual prints, replay a tight or loose fit and compare six orientations.
- Preview a local pin, bore or clearance adjustment in Script Studio. Replan after an edit to check the rebuilt solids.
- [Virtual Production](docs/virtual-production.md) combines measured faces, paired shop readings, thermal changes and sampled motion clearances. Replay a rejected unit and compare costed alternatives.
- [Scatto](docs/scatto.md), [five print bench projects](docs/print-bench.md) and Veloce bring the gallery to 392 editable examples. The print guides link to 14 3MF plates.
- MCP supports printer measurements, fit studies, production recipes, replay and correction previews. Python recipes can create internal gears, adjust tooth thinning and build a matching lead screw nut.

### Fixed

- Opening MacCad from the Dock or Finder while a headless MCP session is running now opens a visible editor without interrupting the session.

## [0.58.0](https://github.com/dshills/MacCad/releases/tag/v0.58.0) · 2026-12-28

### Added

- [Find Command](docs/getting-started.md#find-commands-by-task) searches native tools by name or task, explains prerequisites and links to offline Help. Browse Design, Assemble, Analyze, Manufacture and Present with **⌘K**.
- The navigator suggests actions for the selected geometry or saved study. Gallery exercises can open a working copy in the relevant studio.
- [Field Fit](docs/field-fit.md) can read the applied Bronica kit dimensions and send a proposed correction to Script Studio for explicit preview and application. The fit check reports sampled depth and flags a single-plane check.
- [Locate hole](docs/shop-drawings.md) offers missing edge offsets in the shop drawing preview. Save or Export also offers Print Studio for mesh work.
- [MCP Help](docs/mcp.md#learn-with-maccad) can report matching commands, availability and suggested actions for a document, including in headless mode.

### Fixed

- Print Studio respects the initial body selection and separates the current plate’s findings from whole-job estimates.
- The gallery reports two finished parts for the Bronica Field Kit instead of 41 construction records.
- Studio commands stay with the originating document as search closes. Compact toolbars keep motion and modeling commands legible as the window changes size.

## [0.57.0](https://github.com/dshills/MacCad/releases/tag/v0.57.0) · 2026-12-28

### Added

- [Field Fit](docs/field-fit.md) in Scan Studio builds a short gauge and a matching cap for a rectangular rim. Record printed openings by process and apply independent X and Y corrections.
- [Photo capture and calibration](docs/field-fit.md#begin-with-photographs) turn overlapping local photographs into a sparse point cloud. Set scale with a known span and orient the seating plane with a third point.
- [Bronica Field Kit](Examples/collections/products.md#385-bronica-field-kit) brings the gallery to 385 models in 22 collections. Export a floor-aligned USDZ with **Export for iPhone AR…** or keep the original coordinates with standard USDZ export.
- [MCP](docs/mcp.md#scan-studio) exposes capture, calibration, sample coordinates, clearance checks, print trials, editable solids and tabletop export.

### Fit checks

- Field Fit detects a corner that binds even when both outside spans fit. It marks the limiting point, shows the nearest inside wall and suggests a smaller radius when possible. A shallow scan prompts another measurement.

### Performance

- Repeated gap and radius edits reuse the seating band. In a [headless Debug benchmark](docs/development.md#measure-field-fit) on 300,000 points, median request time fell from 756 ms to 0.37 ms for repeat edits and from 729 ms to 144 ms for a new crop, compared with the first development build of Field Fit.

## [0.56.0](https://github.com/dshills/MacCad/releases/tag/v0.56.0) · 2026-12-27

This release includes the engineering workspace developed for 0.55. The previous public release was 0.54.0.

### Added

- [Script Studio](docs/script-studio.md) and the [Python API](docs/python-api.md) let you record tools, preview generated geometry, rebuild script-owned features and export variants through MCP. Use an installed Python 3.9 or later. Saved models open without running code.
- [Concept Studio](docs/concept-studio.md) compares four alternatives with the original. Rank by volume, mass or footprint, rotate all five views together, refine a passing design and apply it with a single undo.
- The [Engineering Toolbox](docs/engineering-toolbox.md), engineering dashboard, [drawing verification](docs/drawing-verification.md) and [revision history](docs/revision-history.md) connect model changes to their checks. MCP clients can follow manual edits, preserve design intent and compare revisions.
- [Fabrica](docs/fabrica.md) and the [Galileo Observatory Mount](docs/galileo-mount.md) bring the gallery to 384 editable examples in 22 collections.

### Fixed

- Lighting changes keep the selected concept. The comparison now reports missing images separately from failed checks when a large model exceeds the image budget.
- Changing a script interpreter clears the prior preview. Regenerating script-owned features preserves unrelated history.

### Performance

- Accelerated mass and inertia calculations for round stock and prismatic solids, tight circular joins, lead-screw fits and fixture checks.
- Sped up removal planning and large linkage solves. Small solver systems use direct calculations to avoid the overhead of matrix operations.

## [0.54.0](https://github.com/dshills/MacCad/releases/tag/v0.54.0) · 2026-12-26

### Added

- [MacPoly Live Link](docs/macpoly.md) shares visible parts and saved motion through a local file. Compare a sculpted panel and new finishes with the original, then apply both in one undoable edit. Try [Argento II](Examples/collections/products.md#358-argento-ii) in the apps or [through MCP](docs/mcp.md#link-argento-ii-to-macpoly).
- [Settings → Agents](docs/mcp.md#connect-a-client) helps configure MCP clients for Headless, Live Preview, Review and Interactive sessions. Connected windows show the client’s reported name.
- The gallery now includes 382 editable examples in 22 collections. Offline Help covers Live Link and agent setup.

## [0.53.0](https://github.com/dshills/MacCad/releases/tag/v0.53.0) · 2026-12-26

### Added

- [Machine Loads](docs/braccio.md) calculates coupled reactions, drive effort and mechanical power for simultaneous hinge and slide moves from the evaluated solids and material settings. Inspect sampled support margin, bearing load, stress and flex.
- Search counterweight travel, ballast and pivot positions. Compare drafts, jump to the first issue and preview a result before applying it through the workspace or MCP.
- Braccio and five bench projects bring the gallery to 381 models.
- Start Hole, Sketch on Face or Engrave Text from command search and pick the face in the viewport or from a list.

### Changed

- The [adaptive workspace](docs/getting-started.md#navigate-the-adaptive-workspace) keeps the relevant tools close while you model, inspect, light a scene or play motion. Command search also takes you to drawing review and PDF export.

### Fixed

- Compact windows keep viewport controls in reach. Correct a preview without starting over.

## [0.52.0](https://github.com/dshills/MacCad/releases/tag/v0.52.0) · 2026-12-25

### Added

- [Cardano and five workshop projects](docs/cardano-builds.md) bring the gallery to 375 editable examples. Compare a stabilized Argento camera with a rigid mount.
- [Experience](docs/cardano.md) adds position and speed control, live targets, simulated sensor readings, moving bases, timed loads, drive tuning and measured trace comparison. Export both camera views together with synchronized instrumentation.
- [MCP](docs/cardano.md#run-it-through-mcp) can replay both runs, compare controller and motor choices, fit damping from a CSV and preview results before saving.

### Fixed

- Mounted views now follow camera roll as well as the direction of the lens.
- Corrected passive suspension damping and the direction of drum motion during playback.

## [0.51.0](https://github.com/dshills/MacCad/releases/tag/v0.51.0) · 2026-12-25

### Added

- [Experience](docs/carrello.md) runs several axes together with voltage cues, cutoff switches, paired carriage impacts, instrument readings and saved calibration. Compare travel, current, energy and cost through MCP.
- Import a supported ELab DC motor and return a copy with the mechanical load. Export synchronized external and mounted camera shots from the same saved run.
- The [Corsa impact bench](Examples/collections/mechanisms.md#369-corsa-impact-bench) and [Carrello camera slider](Examples/collections/products.md#370-carrello) bring the gallery to 369 editable examples.

### Performance

- Reuse preview results and calculate cable travel from the moving endpoint. A 241-sample Carrello simulation took 0.50 ms, down from 18.05 ms on the test Mac.
- Share rigid transforms across assembly parts, skip off-camera geometry while retaining its shadows and batch Studio lighting passes. In the [final rendering comparison](Tests/Acceptance/Carrello.md), median frame time fell 26% on the bench and 23% on board. All 576 proof images matched the baseline.

## [0.50.0](https://github.com/dshills/MacCad/releases/tag/v0.50.0) · 2026-12-25

This release includes the Tempesta work developed for 0.49 and the Officina workshop.

### Added

- [Physics Playground](docs/playground.md) with interactive release, gravity, springs, damping, linked rotors, travel checks and energy traces.
- [My Workshop](docs/workshop.md) saves local printer, tool, stock and hardware profiles. Project briefs check edits against available supplies, size, mass and budget limits.
- [Build Books](docs/build-books.md) turn assembly groups into illustrated steps with templates, shopping and cut lists, and a manufacturing ZIP with STEP geometry.
- [Design comparisons](docs/officina.md#compare-five-wheels) show the original and up to five alternatives with matched views, cost, print time, mass and optional structural estimates. Combine passing dimensions and finishes in a preview.
- [MCP workflows](docs/officina.md#run-it-through-mcp) for repeatable motion tests, workshop and project checks, design comparisons and book exports.
- [Officina and the desktop flywheel](docs/officina.md) with two editable models, print plates, practice STEP parts and illustrated assembly books.
- [Curvature fairing](docs/professional-surfaces.md#fair-the-crown-of-tempesta) with protected boundaries, directional passes, a displacement limit and a before-and-after report.
- [Hose and cable cut plans](docs/sketching.md#plan-a-hose-or-cable-cut) with fitting lengths, bend checks, stock, slack, rounding and CSV output.
- [Stroke measurement](docs/tempesta.md#bank-into-a-turn) with sampled extrema and optional travel limits. All three tools support [MCP](docs/mcp.md#measure-tempesta-through-mcp).
- [Tempesta](docs/tempesta.md) with a [40-second film](docs/assets/tempesta-film.mp4) and an [editable Cinema Timeline](docs/cinema.md#film-tempesta).
- [Three bench projects](docs/tempesta-workshop.md) with six print plates, a machining sample in STEP and five drawing PDFs.

### Fixed

- When a structural grid misses a thin connection, the comparison keeps the other measurements visible and blocks preview of the unresolved choice. Grid resolution is adjustable in both the app and MCP.
- Large single-configuration previews have their own mesh budget. Switching Tempesta back to its full bodywork now fits without raising the combined limit for comparing multiple variants.

## [0.48.0](https://github.com/dshills/MacCad/releases/tag/v0.48.0) · 2026-12-25

### Added

- [Scan Studio](docs/scan-studio.md) imports, cleans and registers mesh and point observations. Recover supported plates, cylinders and curved surfaces as editable features.
- Link measured spans and photo readings to length parameters. Preview updates, check sampled clearance along an insertion and apply measured gap corrections to a prototype. [MCP workflow](docs/mcp.md#scan-studio).
- [Bronica ETR](Examples/collections/products.md#362-bronica-etr) connects ten measurements to an editable camera. Inspect the detachable rubber eyecup, lift the finder and compare a photo trace with the hood.
- [Forma Camera Rig](Examples/collections/products.md#360-forma-camera-rig) and [Forma Fit Study](Examples/collections/products.md#361-forma-fit-study) demonstrate the mounting interface from the complete assembly down to a two-body fit check. Explore the drilled cage, adjust the side grip, then switch between the open and closed travel case to check the lens clearance.

## [0.47.0](https://github.com/dshills/MacCad/releases/tag/v0.47.0) · 2026-12-24

### Added

- [Photo References](docs/photo-references.md) calibrates embedded images, traces editable profiles, matches landmarks across views and flags conflicting measurements.
- Create fitted plates, rings, cases, pockets and adapters. Compare the projected solid with the reference and export an annotated PNG or tiled 1:1 PDF. The [MCP walkthrough](docs/mcp.md#trace-and-verify-a-photograph) covers both new tools.
- [Galileo Ground Glass](Examples/collections/products.md#359-galileo-ground-glass) includes a folding shade, adjustable screen, two calibrated reference images and four printable drawings.

### Improved

- **Move Bodies** prepares the checklist in one pass through an isolated assembly. A move inside a placed component retains the shared rotation pivot in local coordinates when it fits the supported range.
- The navigator reuses component, finish and visibility matches while searching large assemblies. Repeated viewport updates skip unchanged sketches and body filters. Export preparation reuses the current model while honoring new selections.
- Photo tracing uses Accelerate for contrast and edge detection. Repeated comparisons reuse the last matching trace and projection. Long straight edges produce smaller 1:1 templates.

### Fixed

- Inserting a shared component array into another design preserves its station placements and shared geometry. New arrays carry face finishes and count complete purchased groups once per station.
- **Preserve assembly tree** keeps intermediate components when exporting nested parts to STEP.
- Component isolation includes nested 3D sketch paths. Hiding the last visible descendant or an isolated component’s parent restores the previous view.
- Photo proofs respect temporary hiding and isolation. Changing the visible selection invalidates the old proof.
- Perspective picks outside the modeling workspace now explain why they cannot be measured. Tightening the landmark tolerance rechecks the whole 3D path.
- Mirrored photo templates preserve orientation. Restoring a snapshot retains its photo records.
- [Cutter access](docs/precision-inspection.md#plan-a-propeller-setup) distinguishes a ball touching a cylindrical wall from an unresolved mesh overlap. Uncertain samples no longer count toward coverage.
- Cancelling a queued MCP tool call within a batch prevents that edit while preserving the other replies.
- An export to a new file preserves a competing writer’s file. On volumes without exclusive rename or hard links, the export fails safely.

## [0.46.0](https://github.com/dshills/MacCad/releases/tag/v0.46.0) · 2026-12-24

### Added

- [Engineering Review](docs/engineering-review.md) isolates solid overlaps, traces editable dimensions and records intentional overlaps with reasons. A live badge checks the effect of previewed changes on other parts.
- [Saved face stacks](docs/precision-inspection.md#compare-matched-races-and-save-a-stack) track design edits and model shared variation. Manufacturing Checks now flags more thin walls, shallow floors, blocked approaches and empty fastener seats.
- [Service Route](docs/assembly-motion.md#check-a-service-route) checks staged removal and installation of rigid groups. MCP can inspect a blocked leg, export an illustrated route or record an installation movie.
- [Falco Pro II](Examples/collections/transport.md#357-falco-pro-ii) includes three rotor sizes, a removable battery, folding arms and shop drawings. [Verify the fit through MCP](docs/mcp.md#review-a-battery-change) before changing the model.

### Fixes

- Dense assembly checks now process potential collisions in batches so overlapping bounds cannot fill memory with millions of candidate pairs. Checks still report when they reach the solid probe limit.
- Purchasing subtotals now use the quoted line totals, avoiding rounding drift from adding the same unit price many times.

### Performance

- Bring [Falco Pro’s full collision check](Tests/Acceptance/Engineering-Library.md#full-falco-pro-collision-check--mod-33) down from 2.81 to 1.92 seconds on an M4 Pro. Large assemblies now start expensive intersections earlier and hold fewer geometry copies in memory.
- Reduce first collision check time for Falco Pro’s six curved skins by 32% in Release. The geometry kernel reuses spline calculations within each surface patch and keeps the same intersection tolerances.
- Speed up the first assembly collision check for curved skins, hardware in slotted rails and through holes, flush stock, spokes, angled collars and shafts fitted through sleeves. [Cold-check benchmarks](Tests/Acceptance/Engineering-Library.md#first-assembly-check) cover Banco and Falco Pro.
- Reuse complete assembly checks at the saved pose until the model changes. Selected parts and motor positions still get independent checks.
- Share inventory work between the parts list and purchasing reports, and apply bulk body changes in one update.

## [0.45.0](https://github.com/dshills/MacCad/releases/tag/v0.45.0) · 2026-12-23

### Features

- Browse [254 standard parts](docs/engineering-library.md) alongside your saved designs. Search by size or code, turn the preview, choose a finish and save favorites.
- [Fit fasteners](docs/solid-modeling.md#place-fasteners-through-plates) to a clearance hole or matching pattern. Preview the grip, washers, nuts and potential overlaps before applying.
- Record buy, cut and make decisions. Count a multi-body purchase once, price hardware, identify stock on exploded parts lists and export separate CSVs. Drive the same operations through [MCP](docs/mcp.md#find-and-place-standard-parts).
- Resize [Banco](Examples/collections/hardware.md#356-banco) between three shop layouts. Rectangular stock sections can now follow width and height formulas.

### Performance

- Build independent stock, unattached socket screws and disjoint cuts in parallel when opening a model or applying edits. [Banco timings](Tests/Acceptance/Engineering-Library.md#banco-performance-pass) include all three sizes.
- Reuse inventory and purchasing reports until the document changes. Search the indexed parts catalog without rebuilding the searchable text for every entry.

## [0.44.0](https://github.com/dshills/MacCad/releases/tag/v0.44.0) · 2026-12-22

### Features

- Open [Falco Pro](Examples/collections/transport.md#355-falco-pro) to inspect a folding drone arm, explore its service sequence and follow the assembly and four part drawings.
- Measure pin and sleeve engagement and radial clearance in the assembly. Include diameter tolerances, eccentricity and position error. Compare a proposed bore before editing the part.
- Check turned walls down to the thread root, screen cutter access and look for interference with the stock remaining at selected times.
- Add editable pins, spacers, O-rings and retaining rings in Mechanical Design.
- [Review a change through MCP](docs/mcp.md#review-a-falco-pro-design-change) to identify affected machining operations, workholding, drawings and inspection targets.

### Bug fixes

- Replace Face now reports a consumed guide after a history reorder, matching a fresh open.
- Cancelling an open discards the pending document. The native reader also rejects duplicate field names with equivalent Unicode spellings.
- Failed mesh uploads preserve the visible pose. Refreshing a model keeps active comparison geometry available to other windows.
- Corrected false cutter hits at block corners and pilot holes, partial grip measurements and the feasible bore limits shown by fit checks.

### Performance

- Reuse validation for unchanged manifests without external payloads. The save path still reads the on-disk bytes and checks for conflicting changes.
- Reuse unchanged viewport uploads, assembled visibility lists, stock contact results and journal measurements. Skip redundant reference checks during edits.
- In [local M4 Pro Debug comparisons](Tests/Acceptance/Digital-Factory.md#local-regression-pass-on-falco-pro-and-torricelli), saving a new revision took 35% less time on Falco Pro and 36% less on Torricelli. Refreshing unchanged Torricelli display meshes fell from 6.06 to 0.85 ms. These are operation timings, not frame rates.

## [0.43.0](https://github.com/dshills/MacCad/releases/tag/v0.43.0) · 2026-12-22

### Features

- Added [Digital Factory](docs/digital-factory.md) with reversible material removal, spindle transfers, workholding, gauging, cycle comparisons, simulated stock STL export and MCP controls.
- Added eight factory examples. Vettore turns an Argento lens shade. Torricelli and Galvani gained editable tooling and fixtures.

### Bug fixes

- Kept cutter progress aligned across split moves. Repaired small cutter facets after STL rounding and rejected inaccessible bores in hollow stock.

### Performance

- Skipped machine-motion intervals already proven clear and bounded the search for contact.

## [0.42.0](https://github.com/dshills/MacCad/releases/tag/v0.42.0) · 2026-12-22

### Features

- Added [Robot Cell](docs/robot-cell.md), six-axis pose solving, path planning, moving service lines, reversible handoffs and MCP playback. Seven examples include Volta and a lathe loader.

### Bug fixes

- Distinguished singular poses from structural constraints. Reported collapsed service-line spans without aborting playback and guarded against stale setup references.

## [0.41.0](https://github.com/dshills/MacCad/releases/tag/v0.41.0) · 2026-12-22

### Features

- Organized 339 editable examples into 20 searchable collections shared by the offline gallery and MCP.

### Bug fixes

- Split Blueprint checks visibility independently in each pane. Closing a comparison releases its unused GPU buffers.

### Performance

- Prepared dense assembly uploads in parallel and shared geometry between windows.

## [0.40.0](https://github.com/dshills/MacCad/releases/tag/v0.40.0) · 2026-12-22

### Features

- Added [Torricelli and Machine Controls](docs/toolroom.md) with selectable transmissions, synchronized jaws, backlash, spindle-driven cutting, digital readouts and fixture clearance checks. Exposed setup and playback through MCP.

### Bug fixes

- Aligned turning transitions before clipping the thread mesh so the cut follows the spindle phase.

## [0.39.0](https://github.com/dshills/MacCad/releases/tag/v0.39.0) · 2026-12-22

### Features

- Added the folding Falco drone and [Rotor Clearance](docs/assembly-motion.md#rotor-clearance). Check spinning discs or parked blades through Compound Motion and MCP.

## [0.38.0](https://github.com/dshills/MacCad/releases/tag/v0.38.0) · 2026-12-22

### Features

- Added [Mechanical Score](docs/mechanical-score.md), Bellagio and five companion studies. Simulate torque-driven shafts and export motion with synchronized audio.

### Bug fixes

- Reset playback when seeking, preserved 36 BPM MIDI timing and required hammers to reset between strikes. Protected edited cartridges from stale updates.

### Performance

- Accelerated mechanical sweeps and audio processing. Compressed offline examples at build time and restored each model on demand.
