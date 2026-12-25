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
