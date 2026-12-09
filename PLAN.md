# MacCad 1.0 implementation plan

Implement the product contract in [SPEC.md](SPEC.md), starting from the documentation-only repository. The first end-to-end slice is a native document window that displays an OCCT solid and exchanges it as STEP. The second is an editable bracket that survives an upstream dimension change, reference repair, Undo and Redo, and save and reopen. Build the remaining commands and file workflows on those paths.

This plan is based on specification SHA-256 `b06c44b7b683401f11f3d5354a5fda437a65fbb6b5c5ac8bbe367e57af48d443`. Paths below are implementation deliverables. Use the specification's algorithms, tolerances, limits, and acceptance criteria as the contract. If the implementation exposes a conflict in that contract, record the affected requirement and a reproducible fixture, resolve the specification change with the project owner, and update the plan and fixture expectation together.

## Work sequence and ownership

The owner column names a responsibility. One implementer can carry several responsibilities. A task starts when its listed predecessors have met their exit checks. Tasks touching separate targets or fixture families can proceed concurrently after their shared interfaces are established.

| Task | Milestone | Owner | Depends on | Deliverable |
| --- | --- | --- | --- | --- |
| P01 | M1 | Build and release | — | Xcode targets, pinned OCCT build, local package staging, and baseline test command |
| P02 | M1 | Geometry | P01 | C-compatible bridge, serialized worker, and box/mesh/STEP integration tests |
| P03 | M1 | macOS interface | P02 | Native document window and MetalKit solid view |
| P04 | M2 | Document model | P02 | Typed feature records, transaction coordinator, history evaluator, and headless driver |
| P05 | M2 | Sketch | P04 | Independent numerical solver, sketch sessions, and analytic profiles |
| P06 | M2 | Geometry | P05 | Extrude, Cut, Fillet, stable body identity, and persistent reference resolution |
| P07 | M2 | Persistence | P04 | Version 1 package codec and atomic single-document save/open |
| P08 | M2 | macOS interface and verification | P03, P06, P07 | Editable bracket through the normal native application workflow |
| P09 | M3 | Geometry | P08 | Revolve, complete Extrude modes, Boolean, Chamfer, and rigid Transform |
| P10 | M3 | Persistence | P08 | Coordinated multi-process writes, session recovery, and conflict workflows |
| P11 | M3 | Exchange | P08, P09, P10 | XDE STEP import/export and binary STL export through native file panels |
| P12 | M3 | macOS interface | P08, P09, P10, P11 | Complete menus, selection, model inspection, visibility, keyboard operation, and file feedback |
| P13 | M3 | Verification | P09, P10, P11, P12 | Cross-layer regression tests, native limits, and fixed performance fixtures |
| P14 | M4 | Verification and performance | P13 | Release-build measurements and product acceptance evidence |
| P15 | M4 | Build and release | P13 | Production signing, notarization, license evidence, and clean-Mac installer |
| P16 | M4 | Release owner | P14, P15 | Signed release acceptance, offline and accessibility validation, and publication decision |

The first integration path is P01 → P02 → P04 → P05 → P06 → P08. P03 and P07 can finish while the sketch or modeling work proceeds. After P08, keep P09 and P10 independently testable. P11 starts after both are accepted because export uses the coordinated replacement path delivered by P10. P14 measures the optimized build and P16 repeats the required timing and correctness gates on the exact signed candidate before release.

## UI and UX workstream

UI/UX is a major implementation workstream owned by the macOS interface responsibility. Budget it separately from kernel and persistence work. Review the interaction design before wiring each milestone's UI, then exercise the implemented flow in the native app. Include viewport space, window resizing, menus, focus and keyboard navigation, visible progress and recovery, and accessibility in the review. Track usability findings with a reproduction and the task that owns the fix.

| Milestone | UI/UX work | Exit evidence |
| --- | --- | --- |
| M1 · P03 | Establish the document workspace, navigator and inspector locations, native file panels, camera controls, and interaction hints. Give the viewport enough room at the starting window size and verify the empty-window state. | Observe the solid in the running app. Export it via the save panel and reopen it via the open panel. Compare both viewport and inspector results and check that a second window has independent camera state. |
| M2 · P08 | Design and review the editable bracket flow, including sketch entry and exit, dimension fields, selection order, preview versus commit, and the transition from a failed reference to an explicit repair. | Complete the bracket workflow using the normal controls. Inspect keyboard focus, Cancel, invalid inputs, Undo/Redo, and Keep Edit or Cancel with a blocked fillet. |
| M3 · P12, P13 | Review discoverability of modeling commands, visibility and picking, save conflicts, recovery, and import/export errors. Test keyboard access and VoiceOver while implementing these flows. | Record the AT-12 run, the measurements and selection checks, and the conflict, recovery, and cancellation exercises. Assign and resolve issues that prevent the specified workflows. |
| M4 · P14, P16 | Review perceived responsiveness on reference hardware and retest the keyboard, VoiceOver, and offline workflows on the signed candidate. | Retain the viewport and interaction timing evidence and the signed-candidate AT-10 and AT-12 results in the release record. |

## Architecture and build boundaries

Use a checked-in `MacCad.xcodeproj` with shared schemes and one production build graph. Use CMake for OCCT. Set the deployment target to macOS 15.0 and build app, bridge, native solver, and bundled dependencies for arm64. Keep development scripts in `Scripts/`, dependency versions and checksums in `Dependencies/`, and XCTest targets, failure fixtures, and acceptance tools in `Tests/`.

| Target or area | Lives in | Boundary |
| --- | --- | --- |
| MacCad app | `Sources/MacCadApp/` | AppKit document/window lifecycle and native menus and file panels. SwiftUI inspector and navigator. MetalKit viewport. Owns the display of command and file errors. |
| Document and commands | `Sources/MacCadCore/` | Swift value types and `@MainActor` document transaction coordinator. Owns the feature graph, revision history, prepared candidates, identities, units, command availability, and selection eligibility. Exposes a command driver to XCTest and the acceptance harness. |
| Package and recovery | `Sources/MacCadPersistence/` | Swift wire codec, generation-aware coordinated I/O, file staging, cache validation, and per-session recovery journal. Accepts immutable document data and asks the geometry service to encode or decode verified payloads. Returns an outcome for the document coordinator to publish. |
| Sketch solver | `Sources/MacCadSketch/` | Native Swift library with Accelerate numerical primitives. Owns parameterization, residuals, rank diagnostics, and solve deadlines. Exchanges typed sketch values with the document layer. |
| Geometry bridge and worker | `Sources/MacCadGeometry/` | C-compatible public headers, C++ OCCT implementation, and Swift queue adapter. The bridge links the staged OCCT shared libraries. Public Swift-facing values contain opaque handles, structured errors, and app-owned provenance and buffers. |
| Acceptance tools | `Tests/MacCadHarness/`, `Tests/Fixtures/` | Headless commands call the same coordinator and geometry service. App-hosted tests exercise real menus, file dialogs, and viewports. Fixture generators use the same pinned OCCT build and stay out of the distributable app. |

AppKit can hand a document window a loaded package or ask it to save through the common coordinator. Route explicit Save, Save a Copy, Close, Revert, and the recovery timer through the transaction policy in P07/P10. Use an AppKit document/window adapter that leaves writes under that policy, so a framework autosave or close callback cannot overwrite a dirty document or bypass a conflict. File URLs, selection, and camera state stay outside the undoable model snapshot. UI and tests use the same command availability rules.

Keep all runtime services local. The app has no account, telemetry, update-checking, or network dependency. Native file commands use user-selected files and the acceptance fixtures run from local storage.

### State and ownership invariants

- Identify modeling work by editing session, committed revision, and command request generation. Retire a superseded request immediately in the UI and enqueue any cleanup on the worker. The main document coordinator is the sole publisher of revisions. Distinguish document revision from a viewport pick generation and from a frozen export's independent job identity.
- Keep OCCT operations and shape release on one serial native worker across documents. Swift copies results or receives an owned wrapper whose final release schedules exactly one native release. Retain borrowed shapes across queued and in-flight work. Keep snapshots and undo entries alive until their outstanding borrowers finish.
- Keep durable geometry authoritative in feature records and required imported B-rep payloads. Track current active body versions independently of visibility or display caches. Treat the native manifest, its source generation, the editing session recovery entry, and session-local revision as separate values.
- Keep UI and package operations responsive during a noninterruptible kernel call. A cancel flag prevents publication and presentation is reset promptly. For export, check cancellation before the coordinated replacement. Once replacement succeeds, surface success even if a cancellation arrives. Save, viewport publication, recovery, and export have distinct completion states.

## Phase 1 — Native geometry and packaging

### P01 — Bootstrap Xcode, dependencies, and validation

1. Create app, core, persistence, sketch, bridge, and XCTest targets with shared schemes. Set arm64 and macOS 15.0 in a shared build configuration. Wire the empty app shell and a Debug smoke test into the Mac build command. Add ignore rules for staged dependencies, CMake work directories, and DerivedData.
2. Resolve the upstream `V8_0_2` tag to its commit during setup. Record the commit, source artifact digest, CMake flags, compiler version, deployment target, installed dynamic libraries, required OCCT data resources, and third-party licenses. Build and stage only required modeling, meshing, B-rep persistence, and XDE toolkits and the dependencies their build needs.
3. Link the bridge against the staged libraries. Embed the runtime dependency closure and OCCT resources in the app bundle. Use app-relative runtime paths, initialize resource discovery from the bundle, and inspect dependencies with `otool -L`. Run with an empty third-party library search environment. Use local development signing for the M1 build.
4. Record the OCCT redistribution route and the release evidence required by PLAT-03. Confirm the solver will use an application-owned native library and the OS-supplied Accelerate framework. Record the source of any numerical code or dependency added during implementation. Bring signing and distribution questions to the release owner during this phase.

**Acceptance.** A clean workspace with the pinned source archive and Xcode builds the arm64 app and runs the smoke test. A staged copy launches without developer-package library paths. The dependency and notice inventory can be regenerated from recorded build inputs.

### P02 — Bridge and geometry worker

1. Define the C module map and request/result structs for box creation, solid validation, tessellation, measurements, B-rep payload encode/decode, and STEP round-trip smoke. Add structured status codes, array counts, and ownership and release functions. Catch OCCT and C++ exceptions inside the bridge and translate per MOD-07.
2. Wrap the native calls on the serial worker. Establish an explicit borrow of request handles and a transfer of successful result handles and buffers. Discard and release stale results in the worker path. Expose fault injection through the test adapter for delayed completion, error, truncation, and release counting.
3. Validate emitted box volume and bounds. Generate Metal-ready positions, normals and indices, face keys and edge polylines. Exercise a STEP write/read and a B-rep encode/decode with the pinned library and bundled resources. Test action after worker drain and zero outstanding temporary allocations.

**Acceptance.** The bridge makes a closed solid with the expected mass properties, emits a valid draw packet, and round-trips a STEP box with an unchanged solid count and volume. Success, failure, cancellation, and obsolete-generation cases free each owned handle once.

### P03 — Native window and viewport smoke

1. Add the AppKit document and window adapter, SwiftUI navigator and inspector shell, and MetalKit draw surface. Open a built-in smoke scene via the test driver. Render the OCCT mesh, including indexed faces and a separate edge pass.
2. Implement the camera model, orthographic isometric default, orthographic/perspective switch, standard orientations, pan, zoom, orbit, and Fit All. Host a viewport from immutable draw packets and retain GPU resources through command-buffer completion. Use empty geometry to verify origin and datums are renderable.
3. Add app launch and draw smoke tests and record the native-window and STEP round-trip evidence together for M1. Confirm two empty document windows have independent view state.

**Acceptance for Phase 1.** A native MacCad window on Apple Silicon displays the OCCT solid through MetalKit. Bridge STEP exchange, package staging and bundled loading are verified. Redistribution and solver dependency decisions are recorded for M1.

## Phase 2 — Editable part

### P04 — Typed document and candidate transactions

1. Define canonical document, editing session, body, feature, and sketch IDs. Model `(bodyId, producerFeatureId)` as a body version. Implement validated feature inputs, reader versus consumer roles, shape ownership, active body selection, and feature evaluation states. Preserve independent branches, consumed historical versions, and explicit missing or ambiguous references.
2. Implement immutable committed snapshots and candidate evaluation. Classify failed edited features separately from downstream failures. Implement Keep Edit, Cancel, suppression, and deletion with retained dangling inputs. Use supplied or fake geometry operations to test these rules before actual modeling ops arrive.
3. Add a per-window undo stack of at least 100 committed transactions with a monotonic revision. Disable history navigation during transactions specified in HIST-06. Retire stale preview or command requests and keep candidate results out of save snapshots. Implement the headless command driver and make it produce feature state, body ID, geometry and exchange summaries.
4. Define a shared numeric parser and formatter for locale-aware entries, finite values, storage units and angle conversion. Keep native user input separate from canonical JSON encoding. Test thresholds and display conversions against GEO-01 through GEO-03.
5. Implement a shared local diagnostic event type with allowlisted command, phase, and stable error-code fields. Route solver, geometry, package, and exchange failures through it as those operations land. Keep user-facing detail on a separate path. The diagnostic sink shall receive no document names, filesystem paths, geometry, raw input, or free-form kernel messages by default.

**Acceptance.** Driver tests demonstrate Valid, Suppressed, Failed, and Blocked states, active-target conflicts, independent-branch recompute, transaction rollback, Undo and Redo, and out-of-order preview delivery. The mocked operations use the same request and result contract as the bridge.

### P05 — Sketch editor, numerical solver, and profiles

1. Implement analytic line, rectangle, circle, and three-point arc creation, construction flag, stable endpoint and center roles, selection and incident-constraint deletion. Project planar support into the specified frame with GEO-04's normal and fallback. Keep accepted and draft sketch coordinates in separate session values. In P08 the app adapter captures and restores the previous camera and selection at the transitions defined by SK-01 and SK-12.
2. Parameterize lines and circles directly and use center, radius, start angle, and sweep for arcs. Implement residual/Jacobian evaluation for each SK-05 constraint, with length and angular scaling. Use a damped least-squares iteration and a rank-revealing factorization at the accepted solution. Use preceding solved coordinates, normalized residual tolerances, an injectable monotonic deadline, and deterministic input ordering. Treat a drag as a temporary target, keep the last valid coordinates on rejection, and preserve redundancy and conflicting constraint information for user feedback.
3. Validate snapping by screen points, geometry by millimeters, and projection/frame behavior independently. For solid profiles, join analytic edges within the spec tolerance, require degree two at each endpoint, check intersections and touching, and classify loop containment parity. Pass ordered validated wires and generating sketch IDs to the bridge.
4. Run solver corpus tests on unconstrained, underconstrained, fully constrained, redundant, inconsistent, and nonconvergent cases. Cover large and small supported dimensions, wraparound angles, midpoint/diagonal construction, coincident and separate concentric loops, and profile failures. Assert an open profile remains editable and can finish as a sketch. P08 exercises saving and reopening such a sketch with the P07 codec.

**Acceptance.** AT-04 passes on the native solver. A rectangle and circle with driving dimensions and construction references solve within SK-11 tolerances and form an analytic profile with a hole. Failed updates leave the accepted sketch intact.

### P06 — First production modeling commands and stable references

1. Build Extrude New Body, Extrude Cut, and constant-radius edge Fillet with typed bridge calls. Validate input roles, closed solid topology, finite positive mass properties, world-coordinate bounds, cut effect threshold, and result cardinality. Publish all requested fillet edges together. Preserve typed error and inspector input on failure.
2. Add an operation provenance adapter using profile contributors and the OCCT history APIs required by ARCH-06. Construct producer-local keys with the canonical role names and encoding in Section 7. Match unique output provenance to existing body UUIDs. Mark ambiguous or deleted edge references unavailable and offer explicit reference replacement instead of guessing from geometry or display order.
3. Build stable mapping fixtures for integer dimension edits, geometric splits and merges, ambiguous keys, suppressed or missing producers, deleted outputs returning, and invalid fillet radius. Check stable canonical key encoding and replay from in-memory feature records. P08 exercises on-disk persistence of the same cases through the P07 codec.

**Acceptance.** Direct geometry and candidate tests produce the bracket's expected volume, preserve body UUID when a reference maps unambiguously, and report a blocked downstream fillet when the referenced edge disappears. A canceled or rejected candidate contributes no history or geometry.

### P07 — Version 1 package codec and atomic save/open

1. Define schema-first wire types independently of in-memory handles. Implement strict manifest parsing and structural validation including duplicate keys, unknown types, identity definitions, and dependency ordering. Encode canonical provenance values using Section 7's explicit escaping and sorting. Use golden manifest fixtures and native strict-reader tests for valid dangling references and disabled features.
2. Implement bounded manifest and package scanning, safe package-relative paths, payload SHA-256 and byte counts for verified B-rep data, and cache identity validation. Keep optional cache failures on the recompute route and required payload failures on the normal open refusal route. Tests spy on bridge invocation so invalid payloads are rejected before decode.
3. Use a frozen committed snapshot and stage a full package on the destination volume. Validate required entries and coordinate atomic replacement. Capture the written revision so an edit racing a save remains dirty. Implement package registration, open, and normal Save for the M2 slice. Provide the generation and staging hooks for P10 and the separate export commit hook for P11.

**Acceptance.** Package golden files round-trip features, identities, visibility, sketch settings, and references. The test driver reopens the saved bracket without relying on computed caches. Pre-replacement failures preserve an existing package and leave the current document usable.

### P08 — Assemble the editable bracket workflow

1. Connect Sketch, Extrude, Cut, and Fillet to the native inspector, viewport and navigator. Start sketches on a datum or planar face, offer the appropriate pick types, show pending and invalid previews without committing, and use the same failure states and reference replacement from P04/P06.
2. Extend viewport picks to the support face and edge types required by the bracket, tagged by the published generation. Integrate Undo/Redo and command cancellation. Wire a real menu-driven Save/Open flow and a headless equivalent that exercises the same command layer.
3. Run the exact AT-01 bracket including the diagonal-based hole, resize, volume, Undo/Redo, and reopen. Also save and reopen an editable sketch with an open profile. Run AT-02 with both unambiguous and removed edge cases, independent branch behavior, and Replace Reference. Rerun AT-04 against the integrated sketch pathway.

**Acceptance for Phase 2.** AT-01, AT-02, and AT-04 pass and the user can complete the editable bracket in the Mac app. Package IDs and key replay survive open, and committed history remains consistent after invalid or canceled edits.

## Phase 3 — Complete command and file workflows

### P09 — Remaining operations

1. Implement normal, reverse, and symmetric Extrude and all specified New Body, Join, and Cut modes. Add signed Revolve with its construction-axis and crossing checks. Add Boolean Union/Cut, constant-distance Chamfer, and world-space rigid transform with the specified XYZ order. Reuse the same closed-solid, quantitative change, bounds, result cardinality, and typed failure checks.
2. Apply target identity and uniform-color inheritance, including Union with different source colors. Extend the provenance adapter for all mode-specific roles and shape-source mappings, and surface references only when key correspondence is unique. Validate body visibility resolution against version consumption.
3. Add operation cases for multiple disjoint New Body outputs, target splits, contact-only joins, full-turn revolutions, axis contact, no-effect cuts, valid and invalid chamfers, transform effects on support planes, and deleting or suppressing a consumed body producer.

**Acceptance.** Geometry portions of AT-03 pass with the original committed revision intact on all failed creates. Body colors, mass properties, and identity agree for successfully modified targets.

### P10 — Coordinated writes, session recovery, and conflicts

1. Complete the coordinated read and compare-before-replace path for the observed file generation. Route exceptions through the common error table. Implement Duplicate, Revert, Close prompt sequencing, Reload, and Save a Copy with new identity, destination rebinding, and correct dirty state. Coordinate one editable window per file identity in the app process and test simultaneous independent processes.
2. Keep snapshots in a local recovery store with an atomically updated editing-session catalog. Persist or clear entries only through the serial persistence operation for that session. Use a monotonic timer and capture immutable revision data. Check a session epoch and revision watermark at publication, so a concurrent Revert, successful Save, Reload, rebind, or Discard cannot resurrect a snapshot. Write recovery data and an entry before replacing its prior valid pair.
3. Detect ended editing sessions using an OS-released session lock held for the window lifetime. On relaunch enumerate live catalog entries for ended sessions, verify their packages, and label changed or unknown file generations as potentially divergent irrespective of revision number. Restore a dirty copy with a fresh ID, retain the original recovery source until its copy is saved or discarded, and include required import payloads.
4. Add a cross-process harness capable of pausing at staging, immediately before replacement, after replacement, and at catalog publication. Inject no-space or denied writes without altering production behavior. Test save during a valid preview, relocation, concurrent later commit and save, stale job invalidation, and recovery timer retries with a controlled clock.

**Acceptance.** The AT-07 and AT-13 file behavior passes. A staged or canceled write cannot leave a partial destination. Recovery across two editing sessions never compares their revision counters and never offers a successfully discarded snapshot again.

### P11 — STEP and STL exchange

1. Implement XDE Part 21 decode, import source units and transforms, repeated instance traversal, body-level color resolution, required B-rep payload encoding, and canonical subshape keys from the pinned decode path. Validate the 250 MiB input limit and reject nonfinite decoded coordinates, unit conversions, transforms, and mass properties before publication. Verify output solids and package limits before committing. Record skip categories, identifiable names, and counts. Test partial import confirmation and atomic Undo as one transaction.
2. Implement AP242 millimeter export using the frozen scope, names, and uniform colors. Implement binary STL with the prescribed linear/angular mesh deltas, world-space orientation, little-endian triangle records, and numeric millimeter units. Use evaluated geometry and document destinations supplied through native panels.
3. Stage output on the destination volume. Share coordinated replacement semantics with P07/P10 and keep a distinct export request lifecycle from current document edits. Surface completion path, cancellation, and invalid or empty scopes, including confirmation when Failed or Blocked features affect the frozen revision.

**Acceptance.** AT-05 and AT-06 pass including repeated placements, inch scale, partial imported data, target color through STEP reimport, STL cube bounds and orientation, and byte-identical original destination after pre-replacement cancellation.

### P12 — Native UI completion and accessibility

1. Integrate all model operations, file commands, and measurements into the native menus and inspector using P04 eligibility and P10/P11 file results. Fill out body and sketch visibility edits, feature-state icons and text, simple rename, navigator seeding, command-specific picks, selection toggles, and keyboard cancellation. Hidden bodies remain eligible where the spec permits an explicit selection.
2. Complete the selection hit order for sketch points and curves, vertices, edges, faces, datum planes, and bodies. Apply logical-point thresholds, front depth, stable tie ordering, and generation validation. Implement the keyboard-accessible feature, body, and subshape list. Compute length, area, volume, and point distance through the bridge with correct display unit powers.
3. Bind native and SwiftUI accessibility values, errors, enabled states, labels and focus handling. Add automated menu and accessibility-tree checks and exercise the full AT-12 VoiceOver path manually on the test Mac.

**Acceptance.** Every normal command entry point uses the same transaction and error policy as the driver. Selection and visibility fixtures satisfy UI-04/UI-05/UI-08. The AT-12 sequence is executable by keyboard and VoiceOver without relying on color.

### P13 — Integrated fixtures and fault coverage

1. Build the specified bracket, AP242, STL, independent-body and failure fixtures without a renderer where possible. Check in the three exact performance assets from SPEC.md Section 11 and their SHA-256 manifest in `Tests/Fixtures/Performance/`. Assert the feature count, instance count, face count, and orbit triangles against the spec before recording digests.
2. Add process and test-driver integration for P01–P12, including launch, multiple windows, responsiveness, cancellation, pathological native payload limits, incompatible caches, and error banners and labels. Cover parser byte/count boundaries using sparse or bounded fixtures plus checks that invalid input never reaches the shape decoder.
3. Record each acceptance case, execution entry point, fixture version and digest, expected measurements, and failure artifacts in `Tests/Acceptance/`. Run AT-01 through AT-08 and AT-12 through AT-14 on the integrated build. Preserve passing minimal probes from earlier phases for isolation.
4. Capture the default local diagnostic sink during deliberately failing sketch, geometry, native-file, and STEP operations. Assert the emitted command, phase, and stable error code for each path. Seed fixture names, file paths, model values, and kernel messages with recognizable markers and assert that none appear in the diagnostic events.

**Acceptance for Phase 3.** AT-03, AT-05 through AT-08, AT-13, and AT-14 pass end to end, the Phase 2 cases still pass, and every performance fixture exists with a verified digest. Record the manual AT-12 run and any device-dependent issues before release qualification.

## Phase 4 — Release candidate

### P14 — Performance and reliability qualification

1. Use an Apple M2 Mac with 16 GB of memory and macOS 15.x, on AC power with local storage, to follow the exact warm-up, timing, and viewport procedure in Section 11. Record OS build, hardware, application commit, OCCT digest, and fixture digests.
2. Add local performance measurements for document load, solver, recompute, tessellation, import, and viewport publication. Keep the timing records free of document content and local file paths, and keep the ARCH-02 error-event contract from P04. Use the viewport's presented-frame timestamps for orbit. Repeat the small input responsiveness probe while the worker is busy. Preserve the worst-of-five timings and per-run p95 frame result.
3. When a target is missed, isolate worker time, package I/O, UI publication, or GPU presentation with Instruments and command-driver timing. Improve only the hot path. Recheck analytic output, provenance, cancellation, and fixture digests after performance changes.

**Acceptance.** AT-09 and AT-10 meet spec thresholds with frozen fixtures and reproducible evidence. Hand off the passing measurements and code revision to P16 for exact signed-candidate recheck.

### P15 — Production packaging and redistribution

1. Verify the committed dependency manifest, notices and license evidence against the full embedded app. Resolve the documented OCCT model before packaging for distribution and retain the applicable distribution records. Inspect architecture, embedded OCCT resources, dynamic library runtime paths, entitlements, and dependency closure.
2. Use the release owner's authorized Developer ID identity, signing access, and notarization channel. Sign nested code and app, notarize the distributable artifact, staple, and validate the result with Apple tooling. Store release credentials outside the repository and record only non-secret certificate metadata and artifact hashes.
3. Package the same optimized build and test-harness-compatible configuration used for acceptance. Capture the staged artifact checksum and notarization result, and verify install and launch on a clean Apple Silicon Mac without dependency managers or development tools.

**Acceptance.** The installer and signed binary are traceable to the pinned source and license inventory. If licensing, signing, notarization, or the clean environment is unavailable, keep the candidate and evidence internal until that release prerequisite is met.

### P16 — Acceptance and handoff

1. Freeze the candidate digest and run AT-01 through AT-14 against the production configuration. Use the headless driver for deterministic geometry and persistence, hosted app tests for actual command/UI behavior, and documented hands-on results for VoiceOver, exact-hardware timing, and offline installation.
2. Run AT-11 both with networking disabled and with process-level monitoring enabled on the clean test Mac. Capture zero application-initiated connections, signature validation, bundled-library execution, and applicable redistribution evidence. Retest AT-09 and AT-10 on the exact signed candidate, using the approved fixed fixtures and the Section 11 procedure.
3. For each failure, attach the requirement and acceptance IDs, fixture revision, and actionable evidence. Fix the problem and rerun its direct and dependent cases. Approve release only once the exact candidate has all 14 passing cases plus the architecture and redistribution checks. The release owner publishes the approved artifact.

**Acceptance for Phase 4.** The release record contains the signed and notarized artifact digest, fixture digest manifest, exact-candidate AT-01 through AT-14 results, access and offline evidence, and the dependency and redistribution inventory.

## Verification traceability

### Modeling workspace

The Lathe guide informs the Sketch and Solid workspaces within the part-modeling scope in SPEC.md. Check both the native interaction and the underlying model state for each workflow.

| Workflow | Verification |
| --- | --- |
| Sketch ledger | Click a dimension on the canvas, edit it in the ledger, and confirm the solved annotation updates. Scrub a driving value and verify the downstream part rebuilds only after finishing the sketch. Verify the remaining degrees of freedom against the solver rank. |
| Sketch relations | Shift-click two curves and choose Tangent in the canvas Constrain menu. Verify contact, the relation glyph, and the degree-of-freedom change. Open the menu again and check duplicate filtering. Add a driving length at its measured value or edit the value in the popover. Check the same choices from the ledger and verify external tangency, internal tangency, and concentricity on the solver fixtures. |
| Sketch drawing and rapid edits | Start a rectangle within eight points of the origin. Confirm the snap leaves two degrees of freedom, then drag the opposite corner and verify the anchored corner stays fixed. Finish and preview an extrusion. In the hosted test, queue dimension changes, an entity edit, and a drag before Finish Sketch. Check that the final revision includes each edit and that canceling a session clears its queued work. |
| Sketch cancellation | Draw a constrained rectangle and begin another curve. Press Escape and confirm the unfinished curve clears while the rectangle stays editable. Dismiss a driving dimension popover and a pending trim with Escape, then finish the sketch and extrude it. Verify Escape during a pending rebuild leaves the draft open. |
| Sketch Trim | Highlight a dimensioned line overhang. Choose Keep Span and verify the original dimension, then trim the overhang and release that dimension. Trim a circle against a diameter line, preserving its radius and center. Finish the sketch, preview both solids, check the total and per-body volumes, apply, then exercise Undo, Redo, and reopen. Hosted checks cover bounded intersections, clockwise arcs, a circle across its parameter seam, and retained endpoint references. |
| Invalid profiles | Preview Extrude with an open profile. Confirm the relevant curve is highlighted, Edit Profile opens the sketch, and closing the loop allows the same geometry to extrude. |
| Analytic arc precision | Extrude a closed profile with a shallow 2,000 mm radius arc. Verify the original radius on its circular edges and cylindrical surface in STEP, then reopen and verify the solid geometry. Exercise clockwise and counterclockwise profiles and arcs that cross the circle's parameter seam. |
| Invalid dimensions and selections | Enter an invalid Hole diameter after a valid preview. Verify the marked field, visible prior preview and disabled Apply, then correct the diameter and check that the new preview enables Apply. Preview Fillet without edges and confirm the selection list is marked. Reject a sketch width and verify its original dimension and geometry stay visible while the attempted edit is diagnosed. |
| Face reference repair | Suppress the feature that provided the support for a sketch and a Hole. Use Replace Reference to choose a planar face from the earlier history. Retain local dimensions, check the preview drills inward on the opposite face, and verify Undo, Redo, and native-file replay. |
| Sweep end-face continuity | Edit the stock sketch to add and remove an opening beside a downstream Hole. Check the original body and support keys, the applied volume, and replay of the edited native package. Verify a partial Revolve retains its two end faces across an inner-loop edit. A full turn blocks the end-face references, and returning to a partial sweep restores them. Replacing the outer-loop entities must require reference repair. |
| Sweep Result edits | Edit a committed Extrude and Revolve from New Body to Join. Compare Current and Proposed, cancel once, then keep the edit and check the target volume and affected features. Change to Cut and reopen. Restore New Body and check the original body ID, name, visibility, and dependent features. |
| Edge reference repair | Change the stock height so one of two fillet edges disappears. Verify the body is marked as upstream geometry and its label opens the blocked feature. In Replace Reference, choose an edge from the current stock and verify that the other fillet edge stays selected. Apply once and use Undo to restore the blocked feature and the upstream label. |
| Downstream review | On the 25-feature plate, suppress the base sketch. Compare Current and Proposed, scroll through all 13 affected features, and verify Cancel Change and Keep Edit stay in view. Cancel suppression, delete the base sketch through review, and Undo once to restore the solid. In the hosted test, save a copy during review and confirm it contains the committed revision while the open window retains the pending choice. |
| Edge finish failure | Select a cylindrical rim and its seam in Fillet or Chamfer. Verify the entire preview fails, the seam is marked, and the original solid stays intact. Remove the seam, apply the rim, and Undo once. Check typed results for a cut that removes no material, erases the target, or splits it. |
| Solid viewport | Compare shaded and Blueprint linework while dragging the divider and selecting a face. Switch into and out of Sketch and check that the comparison stays set. Scrub stock thickness and watch the uncommitted preview update during the drag. Delay a kernel job, enter several new values, and verify that only the latest queued input is evaluated and that Apply commits precisely that result. Verify a regenerated through-hole pattern and one undo step after Apply. |
| Viewport navigation | Compare the projections of equal X, Y and Z segments in Isometric. Choose Top and Bottom from the orientation cube, toggle the feature trail with Tab, and use Command-0 to fit an active sketch. Zoom around a sketch corner and check that it stays at the cursor. Cancel the sketch and verify that the prior solid view and undo state return. |
| Projection transitions | Switch the Solid viewport between Orthographic and Perspective while inspecting the bracket. Measure the same face in each projection, and compare the section and Blueprint views. Verify focus-plane framing, cursor zoom at several depths, a distinct intermediate frame rendered by Metal, and pick occlusion at an intermediate projection. |
| Sketch and Solid workspaces | Select a finished sketch and open it with Command-1. Change a width and zoom in. Use Command-2 to inspect the committed solid, then return to Sketch and check the draft width and framing. Use the toolbar switch for the same transition. Finish the draft, check the recomputed solid, and Undo once. |
| Precise viewport selection | With only planar faces accepted, click within eight points outside a plate's silhouette and verify that the point lands on the face boundary. Verify the one-point edge and face tie and confirm that foreground bodies and section caps occlude other picks. |
| Sketch inputs in the solid viewport | Select a visible sketch outline and verify the feature inspector follows it. Switch to another profile by clicking its outline during Extrude. In Revolve, click the second construction axis and check the resulting volume. Check sketch occlusion behind a solid in both projections and start a sketch on XZ from the datum picker. |
| Sketch plane placement | Open Pick Sketch Plane and click the YZ datum in the Solid viewport. Finish a profile, extrude it along +X, and reopen to verify the datum and solid. Pick a face in front of a datum and confirm the sketch uses that face. Check the eight-point radius, edge-on outlines, depth priority, and camera restoration after cancel. |
| Planar faces on a full-turn Revolve | Pick both ends of a revolved ring and confirm that Sketch on Face and Hole require a single face. Start a sketch on one end, cancel, and drill a Ø2 mm through hole. Verify the cut volume and reopen to check that the face reference and editable Hole parameters replay. |
| Large-model viewport selection | Pick plate centers in the 100-body STEP fixture and points across a densely tessellated revolved solid. Compare median pick times on the same machine and build configuration. Run silhouette cases in orthographic and perspective, and retain the existing occlusion and measurement checks. |
| Viewport buffer reuse | Change the selected body and Boolean roles in the 100-body STEP fixture. Verify that the same geometry buffers are kept and that hiding a body uploads the changed geometry. Compare viewport update times on the same build configuration. Verify preview tint, imported body colors and Blueprint colors in Metal. Select a face that overlaps another body at the same depth and verify that the foreground body covers the hidden part of its highlight. |
| Preview of changed and removed bodies | Move one visible body and check its amber result against the existing stock in shaded and Blueprint views. Move a hidden body and check its preview, then apply and inspect its saved visibility. Preview a Boolean that consumes one body and verify the removal count. Hosted checks compare Metal pixels, detect edits that keep the same body IDs, and verify buffer reuse on Apply. |
| Inspect applied results | Start Move / Rotate with one body selected, change the target to a hidden body, and Apply. Check the named result, volume, and target of the next command. Edit an extrusion with two output bodies alongside independent stock. Verify both result outlines and volumes, a target choice for the next Move / Rotate, and the restored dimensions after Undo. Check inspector focus from both the navigator and the feature trail. |
| Body selection | Assign the target and tool of a Boolean Cut directly on overlapping solids. Reject an attempt to assign the same body to both roles. Verify that the committed cut consumes the chosen tool, retains the chosen target's identity and preserves unrelated hidden bodies. Reopen the feature and verify the original operands return for editing. Check that a section cap can select its owning body while face selection leaves the cap unselectable. |
| Exact measurement | Measure the edge, face, and volume of a 25.4 mm cube and verify 1 in, 1 in², and 1 in³. Measure a diagonal across two bodies, check the witness line and signed axis deltas, and change units with the two vertices still selected. Switch measurement types during an in-flight OCCT query and verify that the obsolete result cannot replace the current reading. |
| Hole placement | Select a counterbore seat and enter center coordinates in its opening. Verify that Preview marks both center fields. Move the center onto the seat, apply, and reopen. Reopen a patterned Hole after changing the upstream stock thickness or rotating its support face. Verify that the outlines follow the recomputed face. Use Pick Center on Face to set the circular orbit independently of the seed hole. Switch to inches and verify the rectangular default remains 15 mm in storage units. Compare the guides with the finished cut and Undo the placement. |
| Export body scope | Hide all three bodies and open the STEP dialog without a selection. Check that an empty scope disables Choose File. Use the checklist to export two named bodies, then reopen and verify the excluded body is absent. Check the same scope in STL, including millimeter units, and verify that edits after scope selection cannot change the frozen solids in the export. |
| Section inspection | Move a cut plane through a patterned bracket and verify its hole interiors open through the hatched section. Shift the divider to compare with the uncut side, flip the section, and enter an exact offset. Check the B-rep section area for a bored plate and confirm view changes preserve the saved revision and picking matches the visible side. |
| Command and feature navigation | Open Command-K and press Return with an empty query. The palette stays open until a command is selected explicitly or matched by a query. Search for “bevel” and press Return to open Chamfer. Escape dismisses the palette or cancels the command. Select a contributing feature from the viewport trail and verify that the inspector opens that feature. |

### Requirement families

| Spec requirements | Implementation | Verification evidence |
| --- | --- | --- |
| PLAT-01, PLAT-02, PLAT-03, SCOPE-01, SCOPE-02 | P01, P03, P04, P11, P15, P16 | Native architecture and signed dependencies, documents with independent bodies, native/STEP/STL format scope, AT-11 |
| UI-01, UI-02, UI-03, UI-04, UI-05, UI-06, UI-07, UI-08, UI-09, UI-10 | P03, P08, P10, P12 | Menu and selection state, native windows and camera, visibility and measurement tests, section geometry and viewport checks, AT-08, AT-12, AT-13 |
| GEO-01, GEO-02, GEO-03, GEO-04, GEO-05 | P02, P04, P05, P06, P09, P12 | Units, supported envelope, face-frame tests, shape mass properties and mesh derivation, AT-01, AT-03, AT-06 |
| SK-01, SK-02, SK-03, SK-04, SK-05, SK-06, SK-07, SK-08, SK-09, SK-10, SK-11, SK-12 | P05, P08 | Sketch corpus, selection and construction tests, AT-01, AT-04 |
| MOD-01, MOD-02, MOD-03, MOD-04, MOD-05, MOD-06, MOD-07, MOD-08, MOD-09, MOD-10 | P02, P06, P09, P11 | Command modes and failure threshold fixtures, blind and through holes with counterbores and countersinks, patterned hole replay, AT-01, AT-02, AT-03, AT-05 |
| HIST-01, HIST-02, HIST-03, HIST-04, HIST-05, HIST-06, HIST-07, HIST-08 | P04, P06, P07, P08, P09, P12 | Candidate and identity tests, key replay, worker publication and cancellation, AT-01, AT-02, AT-08, AT-13 |
| FILE-01, FILE-02, FILE-03, FILE-04, FILE-05, FILE-06, FILE-07, FILE-08 | P07, P10, P13 | Manifest and integrity cases, recovery across runs, native limits, AT-01, AT-07, AT-13, AT-14 |
| XCHG-01, XCHG-02, XCHG-03, XCHG-04, XCHG-05, XCHG-06 | P02, P11, P12 | XDE and binary STL fixtures, cancellation, AT-05, AT-06, AT-09, AT-11 |
| ARCH-01, ARCH-02, ARCH-03, ARCH-04, ARCH-05, ARCH-06 | P01, P02, P04, P06, P07, P11, P13, P15, P16 | Build inventory, worker ownership tests, driver and pinned reference replay, default diagnostic fields and privacy assertions, AT-02, AT-08, AT-11, AT-14 |

### Acceptance matrix

| ID | First complete validation | Execution and expected evidence |
| --- | --- | --- |
| AT-01 | P08 | Bracket via command driver and native workflow. Record analytic volume, feature and body IDs, dimension edit, Undo/Redo, and reopened state. |
| AT-02 | P08 | History fixtures including lost fillet edge, stable edit, independent body, confirmation and replacement. Record resulting feature states and keys. |
| AT-03 | P13 | Headless and app action coverage for all operations, validity and operation effects. Assert zero commits on failed creates. |
| AT-04 | P08 | Exact sketch status cases and integrated editing. Record residuals, accepted geometry, and canceled edits. |
| AT-05 | P11 | AP242 fixtures for embedded instances, names, color, measurements, inch units, partial input, and Undo. Record parsed metadata and geometry comparisons. |
| AT-06 | P11 | Parse binary STL cube, check orientation and millimeter bounds, compare original destination bytes after cancel. |
| AT-07 | P10 | File failure injection, process interruption, corrupt input, competing edits, dirty-state/recovery transitions, copy and reload. Compare package digests and user-visible state. |
| AT-08 | P13 | Two native windows and delayed OCCT worker calls. Record obsolete generation rejection, editing responsiveness, and isolated undo. |
| AT-09 | P14 | Reference hardware, fixed plate and STEP fixtures. Record the worst launch, clean recompute, and import timing. |
| AT-10 | P14 | Built-in display procedure, fixed orbit asset, native input acknowledgment during recompute. Record p95 interval and response times. |
| AT-11 | P16 | Clean supported Mac, candidate signature, offline execution and monitored online repeat. Record network, library, installation, and notice evidence. |
| AT-12 | P12 | VoiceOver and keyboard exercise on real application, high-contrast and state checks. Record manual evidence and rerun on the signed release. |
| AT-13 | P10 | Save while preview remains active, verify committed revision across processes, exercise Close choices and failure. |
| AT-14 | P13 | Manifest, per-payload, total payload and count bounds, over-limit cache fallback, verified predecode rejection. |

P16 reruns every row on the signed candidate. Begin with a local `xcodebuild` command wired in P01 and add only the scheme's available suites to that command as they land. The acceptance script and signed-candidate log record the exact invocation, fixture digests, execution dates, and results. Headless correctness and package checks run on every Mac build. Timing, hardware-specific, notarization, and VoiceOver checks run on release candidates under the conditions in SPEC.md.

## Risks and release decisions

| Risk | Early test and response | Release impact |
| --- | --- | --- |
| OCCT packages correctly on a development Mac and fails on a clean one | P01 checks arm64, dynamic library closure and resources without package-manager search paths. P15 repeats on a clean deployment target and verifies signing and notarization. | M4 requires both clean execution and verified redistribution. |
| Solver misclassifies redundancies or jumps solution branches | P05 builds a small corpus for directed angle, rank deficiency, conflicting constraints, and incremental dragging. Use analytic residual tests and deterministic timeouts. | M2 depends on AT-04 and the editable diagonal-centered bracket. |
| Topology references silently retarget after recompute or replay | P06 exercises changed, deleted and ambiguous edges and serializes/reopens the same feature graphs. Block unresolved selections and require repair. | M2 depends on AT-02 and stable replay. |
| File staging or recovery publishes stale state | P07/P10 include stage fault injection, generation checks, two sessions, and publication fencing. Exercise clean and failed Save a Copy and Reload, crash and cancellation boundaries. | M3 depends on consistent on-disk and in-memory state. |
| Serialized OCCT work queues make the app feel blocked | P02/P04 measure cancel acknowledgement under a deliberately delayed job. P13/P14 separate kernel, I/O, and presentation timings on the actual acceptance workload. | P16 requires AT-08 through AT-10 to pass without changing fixture complexity. |
| STEP support varies across tools and imported assemblies | P11 validates supported instance transforms, colors, inches, and partial geometry before exposing file UI. Use handcrafted fixtures plus publicly licensed representative STEP samples. | Release claims match supported format fields and measured round-trip results. |
| Required signing access, hardware, or license route is missing | P01 identifies the required owner and evidence. P14/P15 schedule reference access and verify the production credentials on an internal candidate. | Build and test development work continue. Publication requires the missing evidence. |
