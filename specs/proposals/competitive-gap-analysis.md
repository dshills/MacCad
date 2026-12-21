# MacCad vs. SolidCraft and MitCad

**Product and engineering review · December 14, 2026 · MacCad local main a3f3f31**

## The decision

**Prioritize the places where a designer has to leave MacCad.** A machinist can already model a spindle, check fits, move an assembly and issue detailed drawings. A designer receiving a mesh, adapting a supplier enclosure, making a four-sided folded tray, or sending a multicolor job to a slicer encounters much earlier limits.

- **SolidCraft is the closer benchmark for completing everyday workflows.** Study its edge flanges, plastic details, contact sets, mesh handling, browser access and print handoff. Its own documentation disagrees about how much is available in the interface.
- **MitCad sets the stronger breadth target.** Its standout advantage is carrying design intent across file boundaries. Its manufacturing, surface, project and rendering tools also extend well beyond conventional solid modeling. Individual importers and the renderer have important qualifications.
- **MacCad has a coherent specialty worth protecting.** Parameterized mechanical parts, motion, manufacturing checks, verified exports, drawing updates and carefully lit presentations belong in one native Mac workflow. Build on that continuity. A feature-count race would obscure it.

**Recommended first release:** verified 3MF with local slicer handoff, a contact stop for Move Joint, and Studio batch photography. Give each an independent owner. Start sheet-metal topology work next. If most users make sheet products instead of printed parts, put the four-sided tray first.

## Scope and confidence

I compared the committed development tree at **a3f3f319336df39ba68ed5694f752954863d0b4b** with the public product pages, command catalogs and upstream guides available on the review date. Local main was four commits ahead of the tracked 0.8.0 release point. The comparison credits those commits, including interactive motion and assembly drawing packages. Uncommitted MCP changes are excluded. The public guides are moving targets and can describe newer code than packaged installers.

This is a documentation, code and test-coverage review. I did not run competitor builds, rerun MacCad's suite or benchmark speed, accuracy, reliability or ease of use. **Gap** means I found a documented competitor workflow and no corresponding end-to-end MacCad workflow. **Partial** means the result is possible in a narrower setting or through extra modeling. **Comparable** means similar user outcomes, without claiming identical geometry support. **Protect** marks a concrete MacCad advantage to preserve, without claiming exclusivity. **Catalog** means a command listing alone is weaker evidence than a worked example. A blank in public evidence is not proof of absence.

SolidCraft's [introduction](https://docs.solidcraft.io/) describes drawings and surfaces as deferred. Its [product page](https://solidcraft.io/features/) describes drawing exports and its [command index](https://docs.solidcraft.io/dev/features.html) mixes commands with planned entries. I treat workflows backed by the dedicated guides more confidently. MitCad's [repository](https://github.com/mitcad/Mitcad) flags incomplete loft combinations and history-free direct editing, and calls its Cycles integration a prototype.

## 1. Modeling and design intent

Evidence: [SolidCraft features](https://solidcraft.io/features/), [command catalog](https://docs.solidcraft.io/dev/features.html), [MitCad sketches](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#sketches), [surfaces](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#surface-modeling), [parameters](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#configurations), MacCad [sketching](../../docs/sketching.md) and [solid modeling](../../docs/solid-modeling.md).

| Workflow | SolidCraft | MitCad | MacCad and verdict |
|---|---|---|---|
| Constrained sketches | Dimensional and geometric solver, construction geometry | Driving dimensions, snapping, automated constraints | **Comparable.** Solver feedback, remaining freedom, curve editing, projected references and repair. Assess difficult underconstrained sketches with a shared corpus. |
| Reusable sketch content | Text and equation curves documented | Blocks, typography, QR, equation curves and spatial sketches | **Gap.** Strong planar profiles, splines, DXF and mechanical shapes. Add linked blocks and editable text outlines first. |
| Nonplanar design | Equation curves and surface commands cataloged | Curves on faces, 3D sketches and intersection curves | **Partial.** Angled, offset, mid and path-normal planes plus guided lofts handle many routes. Arbitrary spatial routing and curved-face authoring remain distinct tasks. |
| Primary solids | History, extrude, revolve, shell, sweep, loft, patterns, boolean operations | Broad equivalent toolset, with reported loft exceptions | **Comparable.** MacCad goes deep on paired guides, twisted transitions, multi-target cuts, variable fillets and shell options. Test topology changes before asserting a kernel advantage. |
| Editing someone else's part | Imported base geometry accepts new features | Move Face, Delete Face, Press Pull and repair features within history | **Partial.** MacCad's new face handles edit a known driving feature. A STEP plate has no original driving dimensions. Add local face offsets and removal with healing for supported imported solids. |
| Surface construction | Patch/stitch family in catalog, availability uncertain | Separate surfaces, patch, stitch, thicken, midsurface | **Partial.** General offset and thickening selected faces cover wall creation. No comparable open-surface construction and sewing workflow found. |
| Plastic enclosures | Dedicated boss, rib and snap features | Boss, lip, groove, rest, snap and web tools | **Gap in authoring.** Shell, draft, joins, fittings and holes can produce much of the same geometry manually. A wall-aware boss and rib should rebuild when wall thickness changes. |
| Engraving and branding | Text and emboss in catalog | Emboss, wrapping, font and code tools | **Gap.** Start with text on a planar face for part numbers. Preserve editable strings, track missing fonts and preview invalid outlines. Cylindrical wrap comes later. |
| Configured products | Stored design variants | Option tables, compatibility rules and part designations | **Partial.** MacCad compares up to eight variants and exports a selected fabrication ZIP. Add exclusions, suppression choices and stable part numbers, then batch the valid rows. |
| Mechanical components | General modeling and assembly tools | Dedicated gears, drives, bearings and shaft features | **Protect.** MacCad ties gears, racks, leadscrews, bearings, fasteners and fits to editable dimensions, checks and drive examples. Compare a whole gearbox rather than counting generators. |
| Reference failures | Timeline edits and suppression | Timeline search, feature edits and diagnostics | **Protect.** MacCad's before/after overlay, dependency trace, repair and explicit Apply are useful safeguards. Carry them through imports and joint repairs. |

## 2. Mechanisms, motion and drawings

Evidence: [SolidCraft joints](https://docs.solidcraft.io/guide/assemblies.html) and [drawing claims](https://solidcraft.io/features/), MitCad [assembly tools](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#components-and-assemblies), [contact sets](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#motion-studies-and-contact-sets) and [drawings](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#drawings), MacCad [motion](../../docs/assembly-motion.md) and [drawings](../../docs/shop-drawings.md).

| Workflow | SolidCraft | MitCad | MacCad and verdict |
|---|---|---|---|
| Joint placement | Multiple geometry picks and as-built relations | Joint origins, constraints and component dragging | **Comparable for common fits.** Smart Joints seat fasteners, locate bores and mesh gears. Preserve visual suggestions and numeric placement. |
| Degrees of freedom | Cylindrical, pin-slot, planar and ball in addition to common joints | Multi-axis joints and flexible subassemblies | **Gap.** MacCad documents fixed, hinge, slider, helical and screw drive. A helical joint couples rotation to translation. A cylindrical joint must permit independent motion. Start with pin-slot and cylindrical. |
| Interactive contact | Contact sets constrain movement | Saved contact groups stop crossing during drag | **High-value partial.** Move Joint cycles and checks when paused. Check Travel can refine intervals. A current pose check cannot guarantee that a thin stop was never crossed. Add live contact limiting with an explicit unresolved state. |
| Timed sequences | Keyed joint values and linked motion | Studies, links, saved positions and contact | **Partial.** Motor Drive, coordinated transmissions, interactive poses and MP4 are substantial. Add synchronized tracks for independent actions such as unclamp, lift, rotate and reclamp. |
| Inspection | Interference and nearest-neighbor clearances | Measurement, section analysis and physical properties | **Protect.** MacCad exposes exact selected-edge checks, group clearances, density, assembly mass and adaptive travel checks. Distinguish sampled motion from a verified interval. None of this establishes a force simulation. |
| Single-part detailing | Advertises auxiliary and projected views, tables and templates | Drawing view hierarchy, annotations, vector and CAD outputs | **Partial.** MacCad has associative dimensions, sections, verified hole callouts, PDF/SVG/DXF, turning schedules and shaft-specific GD&T. Add a true-size auxiliary view for an inclined face and reusable company layouts. |
| Assembly sheets | Drawing and balloon workflows advertised | Parent-linked views, sections, details and balloons | **Partial.** MacCad's saved assembly package has one principal-plane cut and one optional detail. Its register and history paginate. Allow several independent cuts and details in the same document with stable view IDs. |
| Assembly instructions | BOM, exploded commands and balloons | Exploded arrangements and drawing tools | **Protect.** MacCad includes saved exploded groups, guides, engineering and presentation outputs, parts-list balloons and density-aware lists. Reuse item identities on ordinary assembly sheets. |

**Why the distinction matters:** Capella already issues a five-page package and Riverton demonstrates 16 sheets. Page count is a poor measure of drawing flexibility. The practical test is whether the designer can add a second cutting plane, retain both on reopen and issue them together after a pose change.

## 3. Fabrication and exchange

Evidence: [SolidCraft formats](https://solidcraft.io/features/), [sheet metal](https://docs.solidcraft.io/guide/sheet-metal.html) and [plastic tools](https://docs.solidcraft.io/guide/plastic.html), MitCad [formats](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#file-formats), [import behavior](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#f3d-import), [CNC](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#cnc-machining) and [sheet metal](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#sheet-metal), MacCad [exports](../../docs/inspection-and-exchange.md) and [sheet development](../../docs/solid-modeling.md#fold-and-unfold-sheet-metal).

| Workflow | SolidCraft | MitCad | MacCad and verdict |
|---|---|---|---|
| STEP | Import/export, components and colors | Geometry plus assembly structure options | **Protect.** MacCad verifies AP242 by reading it back, comparing positions, volume, area, names and supported colors. Its verification limits include 256 bodies, 64 MiB and 60 seconds. Test assembly hierarchy separately from geometric accuracy. |
| Legacy and vendor interchange | IGES solids and sewn surfaces | IGES, BRep, DWG, Rhino, BIM and further specialist readers | **Gap.** Prioritize IGES import only with real customer files. Distinguish closed solids, open shells, curves and unhandled entities in the receipt. A CAD kernel's format support alone does not deliver an app workflow. |
| Editable foreign history | STEP and IGES act as base geometry | Replays supported features from Fusion, FreeCAD, Inventor and SolidCraft designs. Fusion replay can substitute a base body at an unsupported step | **Large strategic gap.** MacCad reuses native parts and imports STEP. Start with a transparent mapping report for one open format. Never call frozen geometry editable history. |
| Mesh intake | STL, OBJ, 3MF and glTF, measurement and closed-mesh conversion | Mesh repair, alignment, cuts, conversion and reverse-engineering tools | **Gap.** MacCad's verified STL is outbound. Add reference meshes with explicit units, scale, placement, section, measurement and manifold reporting. Keep facets separate from precision solids. |
| Printing | 3MF handoff to installed slicers | Multiple slicer integrations and print settings | **Gap with a short path.** Build on MacCad's per-body ZIP, separate shells, union and mesh verification. Preserve identities and color resources in 3MF. Check recipient support for material assignments separately. |
| Sharing outside CAD | Browser CAD and glTF | Web viewer, glTF and USDZ | **Gap.** Native PNG, PDF and MP4 are effective fixed presentations. Give a reviewer a rotatable GLB and Apple Quick Look USDZ. Bake transforms and document approximation of procedural finishes. |
| Robotics | URDF export advertised | URDF with conversions for complex joints | **Gap, specialized.** Support a fixed/hinge/slider tree first if robotics users emerge. Reject unsupported closed loops explicitly. |
| Sheet topology | Sketch base, contour and selected-edge flanges | Edge and lofted flanges, conversion, rolls, corner seams and reliefs | **Major partial.** MacCad starts from a constant-width strip. Hems, curls, individual bend data, complex punches and blank output are valuable. Independently bending all four sides of a tray requires a different topology. |
| Flat output | DXF layers and bend tables | Flat patterns, bend order and laser workflows | **Comparable for supported stock.** MacCad has DXF, SVG blank, bend CSV and punch CSV. Add relief validation, persistent bend IDs and order when geometry expands. |
| CAM and nesting | Flat output verified in documentation. General CAM status unclear | Milling, turning, postprocessing, laser and nesting workflows documented | **Gap.** MacCad's FDM/CNC/laser checks screen designs. They do not generate toolpaths. Start with sheet nesting and external CAM handoff. Treat machine posts and simulation as a separate validation project. |

**Scale implication:** the 597-solid Monarch demonstration exceeds the documented 256-body verification ceiling if selected in full. This compares two documented counts. It does not establish an unverified export failure. A useful enhancement is preflight with partitioning by component and a manifest that preserves placement and identity.

## 4. Presentation, product workflow and automation

Evidence: [SolidCraft catalog](https://docs.solidcraft.io/dev/features.html), [automation](https://docs.solidcraft.io/), [platforms](https://solidcraft.io/), [MitCad rendering](https://github.com/mitcad/Mitcad/blob/main/docs/rendering.md), [projects](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#files-and-projects), [scripting](https://github.com/mitcad/Mitcad/blob/main/docs/user-guide.md#scripts-and-macros), MacCad [Studio](../../docs/inspection-and-exchange.md#photo-studio) and [MCP](../../docs/mcp.md).

| Workflow | SolidCraft | MitCad | MacCad and verdict |
|---|---|---|---|
| Lighting and rendering | Catalog lists HDR environments, shots, batch and comparison | Cycles prototype, denoising, lights, textures and render workspace | **Distinct strengths.** MacCad rasterizes the primary view, traces shadows and up to two reflection bounces, and offers ambient occlusion, color bounce, Gallery panels and 4× coverage. No measured quality winner. Add calibrated HDR lighting and matching exposure before another renderer. |
| Materials | Clearcoat and appearance resources in catalog | Materials, textures, image references and decals | **Partial.** Turned metals, pearl, metallic lacquer, nylon and custom finishes are strong. Add independent face overrides, directional grain, decal anchoring and real-world texture scale. Keep density independent. |
| Repeatable imagery | Render batches and comparison commands listed | Render Image and turntable animation | **Partial.** MacCad saves camera and Studio state, exports HD/4K PNG and mechanism movies. Add a shot list across variants, transparent backgrounds, turntables and a comparison divider. An MCP loop could prototype the batch interaction. |
| Sharing and revisions | Browser editing, workshop and network-share guidance | Project versions, shared projects and edit locks | **Gap.** MacCad coordinates saves and recovery. Drawing revision notes do not preserve old geometry. Start with named local snapshots, restore-as-copy and model comparison. Consider hosted collaboration only with demonstrated demand. |
| Extensibility | Common command architecture, CLI, MCP and plugin documentation | Model API, scripts, CLI and assistant integration | **Partial.** MacCad's local MCP drives the native window with revision checks, preview, Apply and Undo. Compare command-by-command coverage and reproducible headless jobs. Built-in chat is outside the stated product goal. |
| Platform | Desktop and browser advertised | Windows, Linux and Apple Silicon Mac | **Deliberate boundary.** Preserve native Mac interaction. Let non-Mac users review via exported models and drawings before considering another editor. |

## 5. Recommended implementation sequence

Priority is a judgment for editable mechanical parts, Mac-native presentation and fabrication handoff. Effort is relative. **S** reuses a working pipeline, **M** adds a bounded subsystem, **L** changes persistent geometry or solver behavior, **XL** needs a sustained compatibility or manufacturing program. No calendar estimates are implied.

| Order | Deliverable and effort | Acceptance gate |
|---|---|---|
| 1A | Verified 3MF and local slicer · M | Export Syrma with its 35 bodies. Read back millimeters, transforms, printable shells, names and color mapping. Reopen in two slicers. Cancel before handoff, handle a missing app and preserve any existing destination. |
| 1B | Contact-limited Move Joint · L | Add a narrow stop to Saros Crank so both endpoints clear it. Forward and reverse drag must stop before crossing, even in one large pointer movement. Show the limiting pair and minimum gap. Refuse to certify an unresolved interval. Cancel restores the pose. |
| 1C | Studio shot list · S–M | Render Syrma, Merak and a configured part at identical saved framing. Compare batch output with single exports, including transparency and material retention. Cancel mid-batch without changing the open view. |
| 2A | Edge-based sheet flanges · L | Start with a rectangular blank, fold four independently selected edges, add corner relief and a hole referenced to a flange. Edit thickness, verify developed size and bend IDs, export DXF/CSV and compare against an independently calculated blank. |
| 2B | Flexible drawing sets · M–L | Extend Capella to two sections and two details plus one true-size inclined view. Move the joint and hide a referenced component. Update valid sheets and flag the broken view before export. Reopen with layout and numbering intact. |
| 2C | Editable text and mounting details · M–L | Mark a housing with a configurable part number. Place a boss array with ribs and pilot holes. Change the wall and pitch. Detect accidental breakthrough and handle unavailable fonts without silently changing the lettering. |
| 3A | Mesh references, then local STEP edits · L | Open a unitless STL with an explicit scale and inspect an open edge. Independently import a STEP plate, move a planar end and remove one hole with healing. Reject unsupported neighborhoods without changing the original. |
| 3B | HDR environments, decals, GLB/USDZ · M–L | Compare matte nylon, turned steel and clearcoat under identical illumination. Reopen a branded assembly in Quick Look and a web viewer. Verify placement, color, scale and a documented fallback for procedural finishes. |
| 3C | Richer joints and variant rules · L | Test a slotted crank, a free cylindrical sleeve and an invalid product option. Verify independent travel limits, deterministic rebuild and explicit rejection of invalid combinations. |
| Research | Foreign history, CAM, shared projects · XL each | Obtain representative files before committing. For imports count recovered editable features, frozen steps, broken references and successful upstream edits separately. For CAM require a narrow machine/tool scope and independent verification. |

**Execution guidance.** Run 1A, 1B and 1C in parallel across exchange, motion and Studio. Keep one owner for shared document schema, MCP registration and project integration. Every new edit should support preview, cancel, one-step Undo, save/reopen and a native example. Read-only inspections and exports should preserve document state. Keep existing STEP and STL validation as regression gates.

## 6. How to validate this ranking

Use the same geometry and revision in each product. Record completion, manual workarounds, saved editability, warnings, elapsed time and independently inspected exports. Identify the installed version and OS. Keep **unsupported**, **failed**, **partial** and **unverified** separate.

1. **Supplier handoff.** Import the same assembly STEP with coincident repeated occurrences. Change one local face, drill a hole, re-export and compare occurrence count, transforms, mass and units.
2. **Reducer.** Use Cyclone for exploded instructions, per-part visibility and a revised hole pattern. Use a native mechanism fixture for joints because STEP cannot be assumed to preserve joint intent.
3. **Tray.** Require four orthogonal flanges, reliefs, a flange-local punch and a thickness change. Compare actual developed lengths and layer semantics.
4. **Motion.** Use the thin stop described above. Repeat at different drag speeds and revisit after a parent edit. Separate collision detection from physically simulated contact.
5. **Drawing release.** Use Capella for multiple independent cuts and revision changes. Compare sheet count, associativity, hidden-line quality, printed scale and stale-reference handling.
6. **Studio.** Match camera, model, resolution and illumination on Aster, Merak and Syrma. Measure interactive frame time and export time separately. Inspect silhouette aliasing, bore shading, highlight clipping and finish stability across zoom levels.

### Local evidence index

[Release notes](../../docs/whats-new.md) · [Examples and exercises](../../Examples/README.md) · [Interactive motion tests](../../Tests/MacCadTests/InteractiveMotionTests.swift) · [Assembly drawing tests](../../Tests/MacCadTests/AssemblyDrawingTests.swift) · [STEP checks](../../Tests/MacCadTests/VerifiedSTEPExchangeTests.swift) · [Studio checks](../../Tests/MacCadTests/StudioRenderTests.swift) · [MCP workflow harness](../../Tests/MacCadHarness/check-mcp.py)

The local links open the working checkout, which may advance beyond the reviewed revision. Test sources document intended behavior and coverage. The proposed gates above are future comparative tests.
