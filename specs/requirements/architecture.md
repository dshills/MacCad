[← Specification index](../../SPEC.md)

# 9. Implementation constraints

The product behavior contract is in Sections 1–8 and 10. The implementation constraints here are project engineering decisions, inspected separately in the build dependency manifest, app target settings, and geometry worker tests. The release gates require both reviews.

| Component | Responsibility and boundary |
| --- | --- |
| Document and command layer | Swift owns document packages, feature records, stable identifiers, units, command validation, transactions, recovery, and user-visible errors. It is the only publisher of new document revisions. |
| Sketch solver | Dedicated native library receives typed sketch data and emits coordinates, constraint status, and residuals. The app shall choose a solver with redistribution terms compatible with PLAT-03. Version 1 sketch data shall use the application schema independently of the chosen library. |
| Geometry bridge | A narrow C-compatible or Objective-C++ interface shall expose operation requests, errors, and opaque shape handles. OCCT C++ types shall remain behind the bridge. The bridge shall expose topology validity, operation provenance, mass properties, geometry payload I/O, and exchange services. Handle ownership must be explicit and release must run on the geometry worker. |
| Rendering and picking | MetalKit consumes immutable vertex/index buffers and a pick table tagged by document generation. Reuse buffers while geometry and display-mesh parameters are unchanged. Default viewport tessellation shall use 0.1 mm linear and 0.25 rad angular deflection. |
| File I/O | A testable I/O layer coordinates package access, verifies manifests and digests, and stages atomic replacements. Imported geometry and derived OCCT caches are separately identified. |

**ARCH-01.** Use SwiftUI and AppKit for document windows and controls and MetalKit for the viewport. Use Open CASCADE Technology (OCCT) 8.0.2 for boundary representation (B-rep), modeling operations, tessellation, and STEP exchange. Pin OCCT to the `V8_0_2` source tag and record its source commit in packaging metadata. Build required OCCT toolkits for arm64 with a macOS 15.0 deployment target. The release dependency list shall identify bundled libraries and licenses. Use the same pinned kernel build for the application and release acceptance suite.

**ARCH-02.** The application shall make zero network requests during the acceptance workflow. Imported document data shall be treated as untrusted. Bound parsing input size, validate finite numeric results, and verify package payload paths and digests before handing them to the kernel. Local diagnostic events shall contain command, phase, and error code, without document names, filesystem paths, or geometry by default.

**ARCH-03.** The app shall contain a document/command test entry point independent of viewport rendering. It shall accept native and STEP fixtures and expose feature states, body identities, selected mass properties, and exchange results for repeatable assertions.

MCP shall operate in the application instance launched by the client, using the app’s geometry, validation, history, and coordinated file operations. Address windows by session handles and require the current document revision for model mutations. Keep MCP inactive during ordinary launch. The MCP process shall open zero listening sockets and make zero network requests. Document data sent to the invoking client is limited to tool results. Expose Studio settings, saved views, local PNG export, sampled joint and drive travel, and use of the current axis-aligned section in a shop drawing through MCP.

**ARCH-04.** Run geometry work off the main thread and serialize all OCCT model and exchange calls on the geometry worker in 1.0. Each job shall consume a frozen revision and produce an immutable candidate result. The main document transaction path shall be its sole publisher.

## Component contracts

| Interface | Request | Result |
| --- | --- | --- |
| Sketch solve | Frozen document revision, the sketch entities and constraints in FILE-01, previous solved coordinates, and an optional drag target consisting of point reference and two-dimensional coordinates. Geometry and angles use GEO-01 units. | Status from SK-08, solved entities for accepted results, maximum linear and angular residuals, and a list of implicated constraint or entity IDs when available. A canceled request yields cancellation without solved entities. |
| Solid evaluation | Frozen document revision, operation and parameter record in Section 7, and the resolved sketch data and borrowed body handles specified by each input role. Subshape arguments carry their type and resolved provenance key. | Successful result contains one owned shape handle per output solid, mass properties in document storage units, and a provenance table keyed by input role and subshape. Tables include explicit deleted and ambiguous status. Failure contains one MOD-07 error code, a message, and the affected input roles where known. |
| Inspect / tessellate | Borrowed shape handle, with metric and subshape selector for inspection or positive deflection values for tessellation. | An inspection yields a scalar and its dimensional unit or a typed unsupported-selection error. Tessellation yields owned arrays of positions, normals, triangle indices, and per-triangle face keys, plus indexed display polylines keyed by edge. Failure uses MOD-07 status. |
| Exchange / payload codec | STEP read takes coordinated file access by the app. STEP write takes borrowed handles with resolved names, colors, and placements and a staging destination. Native B-rep decode takes verified bytes. Encode takes borrowed shape handles. | Read returns owned handles and import metadata or a parse error. Write returns staged-file success or a typed failure. Decode returns one owned shape handle or a corrupt/unsupported payload error. Encode returns owned bytes or a typed failure. The document layer decides whether to commit partial imports or replace destination files. |

**ARCH-05.** Caller ownership is explicit. A request borrows input handles until the job and any underlying kernel call complete. The caller keeps those handles alive for that duration. The bridge owns intermediates and frees them on failure or cancellation. A successful synchronous bridge call on the geometry worker transfers each returned owned handle and buffer to its receiver. The receiver shall enqueue exactly one worker-side release per owned shape handle, including unused results for obsolete revisions. Copied CPU buffers are immutable after publication and are retained until consumers finish. Published shapes are immutable while referenced. Geometry changes require a new result handle. Identifiers and user-facing error strings shall have app-owned storage.

**ARCH-06.** For profile subshapes derive provenance from the generating sketch entity keys and geometric roles. For modified results use OCCT Generated and Modified history and resolved inputs to apply the persistent-reference behavior in HIST-04. For an imported shape, decode the verified, world-transformed B-rep payload using the pinned OCCT version. For each selectable subshape type, call `TopExp::MapShapes` with the decoded solid and that type, and use the index in its one-based indexed shape map minus one as the stored ordinal. Compute the mapping from the serialized payload using the same decode path when assigning keys at import and at reopen.

# Build boundaries and ownership

Carried over from the 1.0 implementation plan. These boundaries and invariants still describe the current targets.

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
