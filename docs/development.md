# Development and release

[MacCad README](../README.md) · [Install a release](getting-started.md#install-maccad) · [Connect MCP](mcp.md#connect-a-client)

## Build and test

The full runner also checks the Python API and regenerates Fabrica in memory to compare with the gallery model. After building the app, exercise the installed interpreter paths, disposable model edits, parameter study and batch exports with `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-fabrica.py .build/DerivedData/Build/Products/Debug/MacCad.app`. See [the Script Studio checklist](../Tests/Acceptance/Fabrica.md).

Run these commands from the repository root.

Install Xcode with the macOS and Metal toolchains, CMake, and Ninja. The Xcode project is checked in. XcodeGen is needed only to regenerate it after changing `project.yml`.

```sh
Scripts/build-occt.sh
Scripts/test-maccad.sh
open .build/DerivedData/Build/Products/Debug/MacCad.app
```

The first build downloads the pinned OCCT 8.0.2 source archive from GitHub and verifies its SHA-256 against `Dependencies/occt.env`. Later builds reuse the verified archive. Set `MACCAD_BUILD_JOBS` to control Ninja parallelism. The app bundle includes the OCCT libraries, runtime resources, build inventory, and notices.

MacCad applies three patches to the original OCCT sources. They guard a failed cast in the surface adaptor, accelerate spline evaluation and index intersection vertices during duplicate removal. After changing a patch, run `Scripts/build-occt.sh --ensure` before building in Xcode. The embed step checks all three digests. The release script saves the patches beside the source archive.

After a native walkthrough, quit the MacCad instance opened for that test with **Command-Q**. Resolve any save prompt for the test document and verify the instance exited before starting another walkthrough.

The OCCT surface adaptor regression runs every time. The script reuses its compiled probe when the compiler, preprocessed source (including OCCT and SDK headers), build inventory, test script and checkout path match. Focused background tests and release candidates skip generating Xcode editor indexes in their dedicated build directories.

The test script reuses one DerivedData directory and prunes disposable build artifacts older than seven days or above a 2 GiB cache budget. The cleanup preserves current builds, Dock pins, running apps, saved models, and installed OCCT files. Run `python3 Scripts/prune-build-cache.py --dry-run` to preview cleanup, or omit `--dry-run` to run it on its own.

A full run schedules each hosted test once. Xcode gives each worker its own MacCad process and assigns entire test classes to workers. Several windows can therefore show similar fixtures. The script runs the full suite offscreen by default. Use `MACCAD_BACKGROUND_TESTS=0` to see the hosted windows. The default worker count depends on the Mac.

| Hardware | Workers |
| --- | ---: |
| At least 48 GB RAM and 10 performance cores | 10 |
| Otherwise, at least 32 GB RAM and 6 performance cores | Half the performance cores, rounded down, up to 5 |
| Smaller or unrecognized hardware | 2 |

Pass `-parallel-testing-worker-count 2` to limit resource use while modeling, or `-parallel-testing-enabled NO` to reproduce a failure serially. Runs filtered with `-only-testing` use the Xcode scheme settings unless you supply parallelism flags.

For focused tests that do not present their own windows, opt into the Debug host’s background mode.

```sh
MACCAD_BACKGROUND_TESTS=1 Scripts/test-maccad.sh -only-testing:MacCadTests/SurfaceShellTests
```

Focused background runs reuse `.build/DerivedData-Background`. This keeps the normal Debug app available from the Dock while Xcode rebuilds and signs the test host. Xcode tracks the geometry bridge in the **Embed OCCT and geometry bridge** phase so that incremental changes to the embedded library trigger signing.

To check a model against saved measurements, [run the design verification command](mcp.md#run-saved-checks-from-terminal). It uses the local MCP server and exits with a status suitable for a build script.

To run the [MCP harness](mcp.md#verify-a-build) against that background host, set the flag again on the harness command. A variable prefixed to the previous test command applies only to that invocation.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Tests/MacCadHarness/check-mcp.py \
  .build/DerivedData-Background/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

The background MCP harness runs independent groups in up to four isolated processes. Each gets its own scratch directory, preferences and document handles. Use `--workers 1` to reproduce a problem in a single long-lived session. The separate studies catalog and command-line checks still run. Leave the flag unset to exercise the interactive workspace in one process.

On a visible desktop, check that two Dock-style launches reuse a single editor while a headless agent keeps its own document. This test opens and closes a disposable copy of the app.

```sh
python3 Scripts/with-maccad-scratch.py python3 Tests/MacCadHarness/check-dock-reopen.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app
```

For everyday automation, choose [Headless or Preview](mcp.md#choose-how-maccad-appears). For testing, `MACCAD_BACKGROUND_TESTS=1` keeps MCP documents offscreen in Debug and Release. Studio and viewport images still render. Commands that require window focus or a drawing window are unavailable. The flag has no effect on a normal Release launch. The interactive observation drivers still require the normal host.

The [Tourbillon clearance checks](assembly-motion.md#check-the-hand-gap), [Antikythera sweeps](assembly-motion.md#repeat-the-antikythera-motion-checks) and the [MCP harness](mcp.md#verify-a-build) are distinct from the hosted suite. Run each once per candidate. To compare two runs, keep the same configuration and hardware, warm the build cache, then time the command with `/usr/bin/time -p`. Compare test names and outcomes in the Xcode result bundles, including opt-in skips. A fresh build also measures compilation.

Tests launched from Xcode, `Scripts/test-maccad.sh`, and `Scripts/check-file-transactions.sh` put their temporary fixtures in a fresh directory under `.build/test-scratch`. The file transaction driver also puts its logs and Xcode results there. On failure, it prints the last 40 lines of each driver log before cleanup. The runner removes scratch at the end of the test run or when the test host exits. A later run removes abandoned scratch directories after 24 hours if their locks have been released. Wrap standalone probes too, and reuse `.build/scratch-module-cache` for Swift compiler modules.

```sh
python3 Scripts/with-maccad-scratch.py /bin/bash -c '
    swiftc -module-cache-path "$PWD/.build/scratch-module-cache" "$1" -o "$TMPDIR/probe" &&
    "$TMPDIR/probe"
' maccad-probe path/to/probe.swift
```

See [AGENTS.md](../AGENTS.md) for the development build and parallel focused-test workflow.

## Assembly geometry performance

Use a focused background test to build the app. Then run the benchmark on an idle Mac.

```sh
MACCAD_BACKGROUND_TESTS=1 Scripts/test-maccad.sh -only-testing:MacCadTests/MotorDriveTests
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Scripts/benchmark-assembly.py \
  .build/DerivedData-Background/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

The benchmark opens disposable copies of five assemblies. Each row gives the example number, operation, elapsed seconds and a fingerprint of the full MCP result. File loading is outside the timer. Compare the first pose, two different positions and a return to the first pose. The two bounds rows measure the full drive envelope with individual member bounds. Repeated queries must agree. Compare fingerprints across builds before comparing times, including the existing overlaps on Aurelia.

On December 15, 2026, one run on an M4 Pro in Debug took **49.27 s at `8ef81f8` and 19.21 s with batched geometry**. All 30 fingerprints matched. These are summed MCP query times across Atlas, Hyperion, Aurelia, Monarch and Mintaka. The table separates the repeated envelope query because it can reuse the previous angular samples.

| Work across five models | Before | After |
| --- | ---: | ---: |
| First assembly pose | 9.75 s | 5.49 s |
| Three more poses per assembly | 29.28 s | 11.24 s |
| First drive envelope | 5.11 s | 2.44 s |
| Repeated drive envelope | 5.13 s | 0.044 s |

## Assembly viewport performance

### Compare Imperial collision screening

To benchmark broad-phase pair selection, use the Metal rendering command below with `TEST_RUNNER_MACCAD_COLLISION_REPORT="$PWD/.build/imperial-collision.json"` in place of `TEST_RUNNER_MACCAD_GPU_REPORT`. The test opens a copy of [Imperial Turret](../Examples/245%20Imperial%20Turret.maccad), checks both overlap and a 0.25 mm gap, then compares the exact pair sequence against the CPU scan. The report gives the median of 21 warm runs including Metal upload, synchronization, readback and CPU rechecks. Loading the assembly and running OCCT are outside this timer.

For large scans the Metal kernel packs possible neighbors into one bit per pair. It rounds each bound outward and conservatively includes contacts. MacCad evaluates the original double-precision predicate, joint exceptions and per-body clearances in the original survey order. This keeps the same probe budget and exact geometry tests. Small scans or unavailable Metal resources use the CPU scan.

The December 15, 2026 M4 Pro run compared the same 79,401 potential pairs in Debug and testable Release. The benchmark forces both routes and waits for the GPU to finish. These are pair selection timings only.

| Imperial, 399 bodies | CPU | Metal with CPU rechecks | Matching ordered pairs |
| --- | ---: | ---: | ---: |
| Release overlap | 0.145 ms | 0.531 ms | 1,847 |
| Release 0.25 mm gap | 0.191 ms | 0.512 ms | 3,267 |
| Debug overlap | 8.377 ms | 0.811 ms | 1,847 |
| Debug 0.25 mm gap | 38.917 ms | 2.431 ms | 3,267 |

Release keeps Imperial on the CPU. It considers Metal starting at 400,000 potential overlap comparisons or 300,000 clearance comparisons. These cutoffs are estimates. The precise crossover on larger assemblies remains unmeasured. Debug uses 65,536 comparisons.

GPU load also matters. A concurrent HD path trace pushed the unbounded Debug overlap scan to 13.99 ms against 9.53 ms on the CPU. Interactive scans now fall back to the CPU after waiting 1 ms for overlap or 3 ms for clearance. They skip Metal for the next half second. Run throughput comparisons separately from Studio renders.

### Benchmark Metal rendering

The offscreen benchmark opens disposable copies of the [Monarch lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe), [Aurelia chronograph](../Examples/collections/clocks.md#218-aurelia-chronograph) and [Regent Automatic](../Examples/collections/clocks.md#247-regent-automatic). Run it with the Mac idle. This command uses a local, testable Release build. Its signing options apply only to the test host.

```sh
Scripts/build-occt.sh --ensure
TEST_RUNNER_MACCAD_GPU_REPORT="$PWD/.build/assembly-gpu.json" TEST_RUNNER_MACCAD_BACKGROUND_TESTS=1 \
  python3 Scripts/with-maccad-scratch.py xcodebuild test \
  -project MacCad.xcodeproj -scheme MacCad -configuration Release \
  -destination platform=macOS,arch=arm64 -derivedDataPath "$PWD/.build/DerivedData-Background" \
  ENABLE_TESTABILITY=YES SWIFT_COMPILATION_MODE=incremental CODE_SIGN_IDENTITY=- ENABLE_HARDENED_RUNTIME=NO COMPILER_INDEX_STORE_ENABLE=NO \
  -only-testing:MacCadTests/AssemblyGPU
```

Each run warms up twice per view and records eleven completed captures in milliseconds. Compare medians across runs on the same Mac. The timer includes image creation through GPU completion and the handoff to Core Graphics. Model opening, initial mesh upload, image hashing, PDF layout and file encoding are outside the interval.

- **Presentation** renders a 2200 × 2200 isometric view and finds visible leader targets. The GPU ranks interior pixels ahead of silhouette edges and sends back one 32-bit value per body. The CPU scan provides the reference result.
- **Shaded** orbits the full-detail assembly at 1920 × 1080. **Studio** rotates all parts together under Gallery lights with ground shadows at the same resolution. These controlled motions isolate rendering from the joint solver.
- **First export frame** (`exportMS`) keeps the original renderer alive and creates a second renderer for each 1920 × 1080 shaded capture. This timer includes renderer creation, mesh setup, rendering, GPU completion and readback. It excludes document opening and PNG encoding. Discard one warm-up and compare seven samples. Every capture must match the final shaded frame even though the original renderer has since rotated the parts for Studio.
- **Verification** compares image hashes in Presentation, Shaded and Studio order. The first hash includes the projected leader coordinates. Check `gpuAnchors` and `batchFrames` for use of the accelerated paths.

For repeated components, set `TEST_RUNNER_MACCAD_INSTANCE_REPORT="$PWD/.build/assembly-instances.json"` alongside `TEST_RUNNER_MACCAD_GPU_REPORT`. This adds a side-by-side 1080p run of moving rings at the current assembly body limit. Two renderers alternate order, each warming up twice and measuring sixteen captures with the same offsets. Every frame must match pixel for pixel. Compare medians of `originalMS` and `instancedMS`. A positive `packedFrames` means the original path fit the packed copy in memory.

When at least eight bodies share meshes in long adjacent runs, Metal draws each run directly from the original buffers. Each occurrence keeps its own transform and finish. For more varied assemblies with at least 64 bodies, Metal can pack consecutive parts into a surface draw and a feature-edge draw. The default budget is 24 MiB. For 512 or more bodies on devices with a recommended Metal working set of at least 8 GiB, the limit rises to 48 MiB. Larger meshes can still use a shared transform and finish table with their original buffers.

The renderer transforms each rotating part’s bounding sphere about its pivot before testing the camera bounds. It preserves draw order, keeps navigation and full-detail meshes separate and caches unchanged tables during camera movement. Studio reuses assembly buffers for ambient occlusion and ground shadows. The shadow pass includes offscreen parts that can cast shadows into the view. For an uncut scene, the gallery lights, shadow receiver and ambient occlusion share one set of exact scene bounds. A rotating part whose bounding sphere fits inside the running bounds needs no vertex scan. Its geometry still contributes to the image. Glass sorting and section filters retain per-part bounds. Section cuts retain individual draws for these passes. Captures with suitable row alignment share their Metal buffer with Core Graphics.

To benchmark camera motion, replace `TEST_RUNNER_MACCAD_GPU_REPORT` with `TEST_RUNNER_MACCAD_ORBIT_REPORT="$PWD/.build/assembly-orbit.json"`. The test compares paired 1920 × 1080 Metal captures in alternating order on copies of Monarch, Aurelia and Maranello, plus a grid of 10,000 repeated display instances of one machined block. The grid measures renderer capacity only. Native document and collision limits remain unchanged. Each case discards four warm-ups and compares the median of 16 timed frames, including Metal completion and pixel readback. Every pair must agree pixel for pixel. Both paths use the same geometry. The baseline disables table reuse and uses the former individual draws for reduced navigation and repeated scenes above the collision limit. `reduced` records whether the navigation mesh was available. These offscreen captures exclude document loading, mesh preparation and display synchronization.

On December 20, 2026, the M4 Pro returned these Debug medians over three orbit runs, 48 timed frames per path and scene. All 240 frame pairs, including warm-ups, matched byte for byte.

| Shaded orbit | Visible bodies or instances | Triangles | Prior draw path | Cached draw path | Time saved |
| --- | ---: | ---: | ---: | ---: | ---: |
| Repeated blocks | 10,000 | 120,000 | 28.64 ms | 10.68 ms | 63% |
| Monarch | 567 | 80,763 | 3.20 ms | 2.24 ms | 30% |
| Aurelia | 389 | 81,178 | 2.54 ms | 1.75 ms | 31% |
| Maranello | 895 | 2,972,260 | 8.39 ms | 7.48 ms | 11% |

On December 14, 2026, a 20-core GPU M4 Pro produced these median capture times. Each cell compares 33 timed samples on the original renderer at `afb92f6` with 33 on the accelerated renderer, across three optimized runs per build. Both used the same full-detail meshes, camera sequence and neutral material settings.

| Model | Shaded orbit | Studio rotation | Presentation with leaders |
| --- | ---: | ---: | ---: |
| Monarch, 567 visible bodies | 2.67 → 1.40 ms | 3.18 → 2.13 ms | 18.67 → 10.51 ms |
| Aurelia, 389 visible bodies | 2.53 → 1.17 ms | 2.83 → 1.29 ms | 17.16 → 6.48 ms |

The final frame hashes matched for every view and run, including 416 visible leader positions on Monarch and 376 on Aurelia. These measurements cover warm offscreen rendering. Interactive frame rates also depend on the display, event handling, scene updates and any active simulation.

#### Shared Metal resources

On December 15, 2026, the same benchmark on an M4 Pro compared the renderer at `da4bbec` with shared Metal resources. Both builds used the expanded test above. Each entry reports median elapsed milliseconds across one baseline run and three optimized runs. For example, the first export column compares 7 baseline samples with 21 optimized samples.

| Model | First export frame | Presentation with leaders | Shaded orbit | Studio rotation |
| --- | ---: | ---: | ---: | ---: |
| Monarch, 567 bodies | 9.20 → 3.13 | 7.63 → 3.11 | 1.51 → 1.20 | 1.84 → 1.94 |
| Aurelia, 389 bodies | 9.06 → 2.55 | 6.99 → 2.48 | 1.07 → 0.97 | 1.48 → 1.54 |
| Regent, 659 bodies | 19.60 → 3.83 | 8.53 → 3.93 | 2.39 → 1.47 | 2.94 → 2.73 |

The nine final image hashes matched in all three runs, including all 1,258 visible leader coordinates. Studio rotation took slightly longer on Monarch and Aurelia. Test Studio separately before extrapolating the export gains to animation.

Renderers reuse immutable pipelines on the same device. An open model can lend its local-coordinate buffers and a completed assembly batch in the same mesh order. Each renderer retains its own camera, poses, materials and output textures. Weak references let the last owner release the geometry. Packed lines need 16 bytes per vertex instead of 48, which brings Regent under the existing 24 MiB budget. On Apple GPUs the transient Presentation depth and multisample targets use tile memory. The resolved image and picking data remain available for readback.

### Opening, navigation and selection

To measure the cost of opening repeated parts, make ten XY layers at 10 mm intervals. On each layer, extrude a Ø6 mm circle by 4 mm and pattern it into a 10 × 10 grid at 10 mm pitch. Use a running background MCP host per build. Warm each host by opening and closing the saved package once. Alternate five opens per build, timing each `maccad_open_document` request through its response. Verify 1,000 bodies and close the document outside the timed interval.

On an M4 Pro with 64 GB of memory, median warm Debug open time for this fixture went from 1.649 s to 0.453 s with mesh reuse for translated copies. This measures a repeated cylinder pattern. The [Monarch lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) exercises a different mix of solids, placements and finishes.

The [Saros Orrery](../Examples/collections/clocks.md#214-saros-orrery) has 638 copies across 22 circular patterns. MacCad resolves each pattern once and reuses the source triangles when OCCT confirms that all face, edge and vertex ordinals match. In three local Debug opens per build on disposable copies, median model load time fell from 10.89 s to 9.77 s (about 10%). All six opens produced 787 bodies and 175,062 display triangles. These timings exclude drawing the first frame.

For joint edits, check the changed branch and a stationary neighbor. MacCad reuses a placed solid only when the original solid and solved placement still match. In a local Debug comparison with 24 sliders and one changed position, the incremental solver reused 23 placements. Across seven alternating pairs after warm-up, median placement time fell from 42.66 ms to 2.13 ms. This comparison isolated placement reuse before the additional optimization for moving meshes. It excludes collision checks, file access and drawing time.

[Adaptive Detail](inspection-and-exchange.md#navigate-the-viewport) prepares a second set of display buffers for camera movement. In the same Saros scene, the moving view used 154,994 triangles compared with 175,062 at rest. The count describes geometry before frustum culling. To check an orbit or zoom change, run the camera tests below. They compare Metal pixels after settling, check translated copies and verify that a PNG snapshot uses the full mesh.

```sh
Scripts/test-maccad.sh \
  -only-testing:MacCadTests/AssemblyMotionTests/testIncrementalMotionRebuildsOnlyChangedPlacementsAndResizedSolids \
  -only-testing:MacCadTests/PhaseOneTests/testCameraDetailSharesTranslatedBuffersAndRestoresExactPixels \
  -only-testing:MacCadTests/PhaseOneTests/testCameraDetailSettlesAndPreservesCloseUpForExport
```

When comparing **Isolate Selection** with **Exit Isolation**, repeat the cycle without editing the model. During isolation the viewport can retain up to 256 hidden meshes within a 32 MiB buffer budget. Restoring the view can reuse those Metal buffers. For a separate test of geometry reuse, run [Ankaa’s six clearance checks](whats-new.md#check-a-planetary-drive) twice with different thresholds, then change the position and measure again.

Run the same focused tests on a warm Debug build before and after changing selection or drawing code.

```sh
Scripts/test-maccad.sh \
  -only-testing:MacCadTests/PhaseTwoTests/testPickingTheAssemblyFixtureAndADenseSolid \
  -only-testing:MacCadTests/PhaseOneTests/testZoomedAssemblyCullsOffscreenOccurrencesWithoutChangingMetalPixels
```

The first test logs median times for picking, updating a single selection, and selecting the entire imported feature on the 100-plate STEP fixture. The update measurements cover CPU preparation of viewport state and exclude GPU presentation. Compare timings on the same Mac under similar load. The second test zooms into two ends of a 100-occurrence assembly and compares the rendered pixels with an isolated part. It checks how many bodies reach the main Metal draw pass. Studio shadows and ambient occlusion can still use offscreen geometry.

One local Apple Silicon Debug comparison on December 12, 2026 recorded the following medians. Both runs used the same fixture and timed calls to `DrawableViewport.update` after the initial mesh upload. The selection action, file loading, compilation and frame presentation were outside the timed interval.

| Selection | Samples per run | Baseline `b95d6da` | With shared focus lookup |
| --- | ---: | ---: | ---: |
| One plate | 24 | 0.833 ms | 0.512 ms |
| Imported feature with 100 plates | 12 | 23.111 ms | 0.736 ms |

The baseline included the added timing loop. The updated run also included concurrent workspace changes. These single-run results indicate the scale of the improvement for this model. They are unsuitable as release thresholds or estimates of end-to-end latency.

For preview coalescing, run `PhaseThreeTests/testLivePreviewCoalescesDraftsAndCannotApplyAnObsoleteSolid` and `PhaseThreeTests/testParameterScrubStartsProposedPreviewAndCommitsLatestLinkedValue`. They check kernel work counts and reuse of an already verified solid when a drag reverses.

## Measure Field Fit

Use the same build configuration and machine for both runs. Run the following against each app with no other builds running.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-field-fit.py /path/to/MacCad.app
```

Each JSON line reports nine timed headless MCP calls after one warm-up. Compare the `evidence` arrays first. They contain the center, sample count, envelope, opening, axis order and end spread for every request. Compare median times for the Bronica Field Kit, a changing crop of a reproducible 300,000-point scan, and changes to the gap and radius with a fixed crop. These timings include request handling and exclude scan import, image export and the panel’s typing delay.

## Measure assembly and model queries

Use the same configuration and machine for both builds. Preserve the earlier app outside DerivedData. Run `Scripts/benchmark-assembly.py` with the executable inside each app, and `Scripts/benchmark-rebuild.py` with the two bundles. Close competing builds while measuring.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-assembly.py /path/to/MacCad.app/Contents/MacOS/MacCad
python3 Scripts/with-maccad-scratch.py python3 Scripts/benchmark-rebuild.py Before.app After.app --runs 3 --models 273 204 218
```

The 0.26.0 pass compared Debug builds on an M4 Pro against `36c22f92`. Alternate which build runs first. In each run, sum the first three distinct poses for each assembly. Exclude the repeated pose and envelope queries. Compare the median of three sums per build. The complete 15-pose sweep fell from 10.83 to 7.15 seconds. All 30 result fingerprints per run matched, including repeats and envelopes.

| Assembly | Before | After |
| --- | ---: | ---: |
| Atlas | 4.406 s | 4.032 s |
| Hyperion | 4.298 s | 1.565 s |
| Aurelia | 1.313 s | 0.962 s |
| Monarch | 0.212 s | 0.210 s |
| Mintaka | 0.581 s | 0.342 s |

Repeated `maccad_get_model` reads fell from 40.84 to 30.86 ms for Maranello, 18.29 to 10.88 ms for Monarch and 11.63 to 7.95 ms for Aurelia. The benchmark verifies the manifest, feature states, body summaries and group restrictions. Median opening times were within 2.4% of baseline. Treat these figures as workload-specific observations.

## Release qualification

The hosted tests use the Debug app. The Release candidate retains Hardened Runtime and uses one signing team for the app and all bundled libraries. Build a runnable internal candidate with an authorized Apple Development identity.

```sh
MACCAD_DEVELOPMENT_ID="Apple Development: Your Name (TEAMID)" Scripts/release-candidate.sh
Scripts/qualify-release.sh /path/to/MacCad.app
```

The first script reports the internal candidate directory. It contains the application, its archive, the build and dependency inventory, the corresponding OCCT source archive, and SHA-256 checksums. The staged executable omits local symbols. Keep its matching `MacCad.app.dSYM` beside the candidate for crash reports. The script checks that their UUIDs match before signing. The second script records launch, part recompute, assembly import, cancel acknowledgment, and presented-frame timings against the fixed fixtures.

Use `--observational` before the app path for displayed-frame timings on a different Mac. To work while it runs, use `Scripts/qualify-release.sh --background /path/to/MacCad.app`. The app leaves a small click-through corner visible without taking focus. Background reports use Metal command completion (`commandCompletion`) for the launch, recompute, import and orbit measurements. Display presentation can happen later. Only the standard foreground check on the reference setup qualifies a release.

The distribution path uses the release owner's Developer ID Application identity and notarization profile. Before distribution, retain the OCCT redistribution record with the candidate and complete the reference-hardware and clean-Mac checks. [Phase 4 release evidence](../Tests/Acceptance/Phase-4.md) · [OCCT distribution guidance](https://github.com/Open-Cascade-SAS/OCCT/discussions/1748)

## Refresh the illustrated guide

After changing a workflow, check the same task in the [user’s guide](user-guide.md), the detailed guide, the example collection and the offline help in `LearningHelp.swift`. Check the tutorial and tour steps when they use the same controls. Capture a disposable document in the native app. Add new offline illustrations to `Scripts/embed-help-media.sh` and run `LearningHelpTests` to check the bundled images.

Keep the **Workspace** lessons after Cardano in the website print selection. Include adaptive navigation and compact search, preview correction, Blueprint and Section, Photo Studio, shop drawings, power feed and motion commands, and Save or Export. Keep the Bronica cover. Regenerate the PDF with the release label, then update the printed page references in `user-guide.md` and `whats-new.md` from the final lesson starts. Check the contents links and compare the website PDF checksum with `output/pdf/MacCad-Users-Guide.pdf`.

## Website gallery handoff

The [public gallery](https://maccad.org/examples/) ships from a separate MacCad-Website snapshot. Publishing the app on GitHub leaves that snapshot unchanged.

1. Coordinate with **Mac CAD Marketing** for each public release. Include the published tag, commit, model and collection counts, and the names and IDs of new or revised examples.
2. Ask Marketing to refresh the gallery and check its guide links against the same tag, build and test the site, and confirm the production deployment. In MacCad-Website, use `npm run examples:sync -- TAG` and `npm run guide:sync -- TAG`. Keep the catalog, preview images and model ZIPs together.
3. Run `python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-published-gallery.py TAG` in MacCad. This compares every live model ID and collection with the tag and checks the newest example’s download, including linked models. Pass extra IDs after the tag to select specific examples instead.
4. Open [the gallery in verification mode](https://maccad.org/examples/?verify=1) to check search, collection filters, the featured example and its guide links without adding visitor downloads. Record the live example URL and website commit with the release results. Report any pending site work separately.

[Phase 3 acceptance evidence](../Tests/Acceptance/Phase-3.md)

[Product specification](../SPEC.md) · [Implementation plan](../PLAN.md)
