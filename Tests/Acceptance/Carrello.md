# Carrello and Corsa · local 0.51 preview

[Proposal](../../specs/proposals/v0.51.0-carrello.md) · [Walkthrough](../../docs/carrello.md) · [Verification catalog](../../specs/verification.md)

Use the shared Debug build. The MCP walkthrough opens copies under the scratch folder and checks the original documents after closing each one.

```sh
Scripts/test-maccad.sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-carrello.py --gallery
```

To check the circuit independently, add `--agent /absolute/path/to/elab-agent --elab /absolute/path/to/ELab`. The script imports ELab’s own reference MCP client. Add `--movies /new/folder` to render both full 288-frame movies. For a native workspace capture, set `TEST_RUNNER_MACCAD_EXPERIENCE_SHOT` to a new absolute PNG path and run the focused ExperienceTests.

| ID | Repeatable checks |
| --- | --- |
| MOD-147 | Corsa transfers 90 mm/s at 0.712 s. Zero restitution gives both sleds 45 mm/s. Voltage changes between ticks and changes to the sampling rate preserve the final state and energy. Reject duplicate axes, invalid commands and self-followers. |
| MOD-148 | Open both models through the bundled catalog and through the development host. Change voltage while playing, inspect the draft, then close. Verify pose restoration and unchanged source files. Carrello trips travel and pan independently near 11.390 and 11.476 s. A 600 mm lead fails the reach check. Reject disconnected wiring and existing output paths. |
| MOD-149 | Of three trial reductions only 0.65 mm/turn meets 580 mm, 2 A and $40. Check the synthetic 40 mm/s observation through undo, redo and save. Render frames 0, 144 and 287 from both viewpoints. Inspect the rotating wheel and both sides of the move. |

## Local observations

- Xcode passed 2,381 tests with five opt-in skips. Both examples opened with no rebuild issues. The catalog validated 369 models in 22 collections.
- In a 200 ms run from rest, MacCad predicted **4,772.916 rpm** and the ELab agent reported **4,772.925 rpm**. The armature currents differed by less than 0.0001 A. This compares two software models at one operating point.
- The 12-second carriage run moved from −296 mm to +292.942 mm with a sampled minimum of 35.94 mm excess lead length. Both native Full HD H.264 takes contain 288 frames at 24 fps. The mounted view followed the wheel throughout the move.

The simulation covers the declared contacts and loads. Physical testing, full assembly collision certification and optical validation are outside these checks.

## MOD-147–149 performance check

Compared with `e0e573dd` on the same Mac. Decode Carrello’s saved Compound Motion once, then call `experience.simulate(in:samples:)` at each count below. Each Release measurement is the median of six warm run medians, alternating builds. Each run excludes one warmup and times seven calls. Encoding is outside the timed interval.

| Carrello samples | Baseline | Optimized |
| ---: | ---: | ---: |
| 241 | 18.05 ms | 0.50 ms |
| 721 | 51.97 ms | 0.87 ms |
| 3,601 | 258.31 ms | 3.18 ms |

Sorted JSON matched byte for byte for every run and a 360-interval travel study. The lead follows one mounted endpoint. Drawing the complete assembly still requires every body transform. Computing all poses for 241 frames took 17.58 / 18.24 ms and 17.41 / 17.14 ms on a second pass with fixed Swift hashing. No consistent gain there.

Through headless Debug MCP, a 241-sample simulation took 107 / 28 ms and five travel trials took 488 / 110 ms. Showing an already computed preview at fraction 0.51 took 251 / 0.91 ms. These are five-call medians after one warmup, including the round trip. All response fingerprints matched. The preview reuses results only for the same evaluation and program. The full hosted suite passed 2,383 tests with five opt-in skips after cleanup.

## MOD-147–148 full assembly poses

Compare with `6a176eb0` using the same Release settings. Simulate 241 Carrello frames once before timing. Use all 1,460 driven bodies in sorted ID order. Alternate four runs per build, each with one warmup and seven measured passes. The table shows the median of the four run medians in milliseconds for the complete sequence.

| CPU work | Baseline | Shared joint frames |
| --- | ---: | ---: |
| Produce a frame, read its count and one body | 17.66 | 0.21 |
| Return a full dictionary through the existing pose API | 17.85 | 4.15 |
| Produce a frame and read every body's translation and angle | 33.90 | 21.59 |
| Prepare drawing inputs including offsets and rotations | 110.58 | 33.66 |

The last row exercises the viewport's CPU preparation loops with no extra placement offsets. GPU drawing, video encoding and simulation time are excluded. Large rigid assemblies share a body-to-joint index. Independently animated payloads, flexible rigs and scores retain per-body transforms.

Compared all 834,964 transforms in ID order, including 31 inputs per rig across 56 gallery models and the 241-frame Carrello run. Every component matched bit for bit. Both 288-frame MCP movie exports matched the earlier decoded frames pixel for pixel. The hosted suite passed 2,384 tests with five opt-in skips. Regression tests cover edited copies, serialization, frozen and live PNG snapshots and closing playback.

## ARCH-01, MOD-147–148 · Carrello rendering

Compare local Release builds against `33570a95` on the M4 Pro. Open a fresh copy of example 370 through headless MCP and recall its first saved view. Export `experience` and `mounted` using `export_animation` at 24 fps. Each take covers 288 frames at 1920 × 1080. Run baseline/candidate/candidate/baseline, then reverse that order. Each launch renders both cameras twice in opposite orders, giving eight takes per camera per build.

Use temporary completion handlers on the movie command buffer. GPU time is Metal’s `gpuEndTime - gpuStartTime`. CPU time covers entry to `enqueueMovieFrame` through encoding, and completion time runs from that entry to the GPU completion handler. These intervals overlap across frames. Skip the first 12 frames of each take and report the median of the eight per-take statistics. The last row includes every frame, startup within the export call, H.264 encoding and writing the file. Other system activity varied during the run.

| Metric | Bench before | Bench after | On board before | On board after |
| --- | ---: | ---: | ---: | ---: |
| Median GPU | 4.33 ms | 3.47 ms | 2.38 ms | 2.18 ms |
| 95th percentile GPU | 6.14 ms | 5.35 ms | 5.36 ms | 4.44 ms |
| Median CPU encoding | 3.30 ms | 2.37 ms | 3.23 ms | 1.82 ms |
| Median frame completion | 8.20 ms | 6.10 ms | 6.55 ms | 4.36 ms |
| Entire 12-second export | 1.85 s | 1.83 s | 1.83 s | 1.38 s |

Carrello has 1,733 distinct meshes. Packing uses 35.1 MiB for surfaces, feature lines and indices. The first on-board frame submitted 226 bodies to the camera instead of 1,476. Offscreen bodies still cast shadows. The 26% and 34% reductions in median frame completion time apply to these two camera sequences. Bench export wall time was effectively unchanged.

For fidelity, export `proofFrame` 0 through 287 for both cameras at 24 fps on both Release builds. All 576 PNGs matched byte for byte. A separate hosted comparison ran both sequences continuously with independent renderers and compared the raw pixels from individual draws with the optimized path. All 576 matched. The last pair of H.264 exports decoded identically for the bench and differed in 24 on-board frames. Repeated exports of the baseline alone also differed in groups of 24 frames, so use the lossless checks for renderer comparisons. The permanent AssemblyGPU tests cover pivot rotation with translation, glass, moving shadows and ambient occlusion.

## ARCH-01, MOD-147–148 · Studio lighting and material shading

Use `0f9ec232` as the baseline for this second Release pass. Keep the same 1,733 bodies, camera selection, frame count, resolution, effects, and timing intervals as above. Smooth finishes bypass procedural texturing in assembly batches. Decals stay on the individual path. The ambient occlusion pass checks neighbor depth directly because its preceding pass writes normals and depth together. The gallery, shadow and occlusion passes reuse exact scene bounds. Each rotating body that can change an extreme still gets a full vertex scan.

For the first eight takes per camera and build, repeat the launch order above. For the paired runs, keep two isolated headless MCP hosts open on separate copies of Carrello. Warm up each camera on both builds, then alternate which build renders the same movie first. Only one host renders at a time. Reverse the order of the two cameras every two rounds. Compare the per-take statistics after skipping the first 12 frames. Retain all frames when timing the export call.

The table pools the first eight takes and two sets of twelve warm pairs for each view, 32 measured movies per build per view. A separate interrupted set was excluded in full and restarted with fresh hosts after Metal reported a GPU recovery on the baseline. Background load varied during the measurements. Times are medians of the per-take statistics.

| Metric | Bench before | Bench after | On board before | On board after |
| --- | ---: | ---: | ---: | ---: |
| Median GPU | 3.66 ms | 2.93 ms | 2.14 ms | 2.11 ms |
| 95th percentile GPU | 5.74 ms | 4.68 ms | 4.74 ms | 4.80 ms |
| Median CPU encoding | 2.56 ms | 1.61 ms | 1.98 ms | 1.03 ms |
| Median frame completion | 6.53 ms | 4.82 ms | 4.52 ms | 3.47 ms |
| Entire 12-second export | 1.63 s | 1.43 s | 1.35 s | 1.35 s |

In the warm pairs, the bench frame finished faster in 24 of 24 comparisons and the on-board frame in 20 of 24. The on-board GPU time was lower in only 13 of 24 pairs. The consistent on-board benefit came from preparing the scene. Export times were load-sensitive. Both exports were slower in the first eight takes, while the warm pairs showed a faster bench export and little change on board.

All 576 full-resolution proof PNGs matched the baseline byte for byte, including both complete camera sequences. Expanding the blur and occlusion loops at compile time changed four of 26 trial images, so the original loops remain. The full hosted suite passed 2,384 tests with five opt-in skips. The headless gallery, motion and ELab checks also passed.
