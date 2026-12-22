# The Sound of Mechanics · local 0.38.0 checks

[Requirements](../../specs/requirements/modeling.md) · [Gallery](../../Examples/README.md#the-sound-of-mechanics) · [MCP exercise](../../docs/mcp.md#program-a-mechanical-instrument)

Build 41, December 2026. Development checks used the shared Debug build with Apple’s standalone Metal compiler for Viewport.metal and background test hosts. The integrated Xcode run passed 2,162 tests with seven opt-in skips and zero failures in 67.0 seconds of test time. Skips were two Breguet exercises, file interruption, exchange cancellation, responsiveness, the assembly GPU benchmark and a local simulation workspace. These checks cover the local development build.

| Requirement | Observed locally |
| --- | --- |
| MOD-84 | Fortuna’s eight 10 mm weights gave 159.80 rpm opposite the crank after two powered seconds. Reopening at 18 mm gave 150.12 rpm. Checked reflected inertia, energy, power cutoff, coast, stoppage, seeking and overload. |
| MOD-85 | Ruggiero’s belt measured 460.634 mm. At 90° reducing stroke from 6 to 3 mm raised the idler to 57.504 mm and gave 17.119 N tension. The home assembly passed the static interference check over 201,295 pairs. Verified chain, spring and bending tine rebuilds in separate documents. |
| MOD-86 | Verified pin contact by distance, strike time, rebound apex, follower timing under Connected Drive and loop closure. A dense numerical check agreed with the continuous clearance bound. Bellagio’s tightest pair was C4 across zero-based steps 62 and 0, with at least 7.59 mm between their surfaces. The bound covers balls in one lane, excluding the rest of the assembly. |
| MOD-87 | Measured Armonia’s fifteen tines, ring and free bar. Changing a 43.048 mm steel tine to 40.632 mm took its estimated pitch from 440 to 493.883 Hz. Verified a six-second, sixteen-strike WAV, reversible geometry edits and reopen. |
| MOD-88 | Campanella, Orfeo II and Bellagio reopened with 16, 24 and 112 pins respectively. Checked all 37 resonator pitches against the rebuilt solids, three poses per instrument, MIDI round trips, invalid input, 105 bpm edits, retained key and pin IDs, undo, redo and reopening. |
| MOD-89 | The local stdio catalog returned 292 distinct tools. Checked all four additions in the motion group. Exported Bellagio through MCP at 30 and 24 fps. The [supplied film](../../Examples/videos/337-bellagio.mp4) has 384 H.264 frames at 1920 × 1080 and 48 kHz mono AAC. Both streams span 16 s. Three five-second windows of decoded audio had zero-offset correlation above 0.9999 with the PCM master. Built the four-note guide example and confirmed its 12 fps movie had AAC by default and only H.264 when muted. Checked playback seek, trace and inspect, including stale requests and blocked edits while active. No loudspeaker audition was performed. |

## Local optimization review

These are medians of five runs in the same hosted Debug configuration on one Mac, starting at `e9437045`. Motion measurements time the model calculations for one revolution at one-degree increments. They exclude rendering and document loading. The report time is per call in batches of ten.

| Measurement | Before | After |
| --- | ---: | ---: |
| Bellagio clearance and score report | 242.97 ms | 2.45 ms |
| Bellagio, 360 poses | 656.94 ms | 167.03 ms |
| Ruggiero, 360 poses | 315.64 ms | 129.46 ms |
| Bellagio, synthesize 16 seconds of PCM | 479.66 ms | 103.00 ms |

Bellagio’s pose components matched at six decimal places and the WAV matched byte for byte. With the new belt solver, all 30 combinations of five lift heights and six strokes agreed on feasibility. Across 1,564,920 accepted station comparisons the largest center shift was below 0.0000000001 mm. The regression cases cover hammer return across the loop, 36 and 210 bpm MIDI round trips and a custom feature inserted in the generated instrument.

Gallery resource bytes fell from 95,706,237 to 26,880,503. Using MCP to copy all 337 examples produced 337 original manifests and 559 original BRep payloads, each byte-identical. The thumbnail files and index also matched. Opened 9, 247, 333 and 337 directly from the compressed gallery with no rebuild issues. Only bundled examples use compression. Working documents keep the native package format.

For a gallery build with an empty output folder, populating the compression cache added about 0.83 seconds locally. The median of three subsequent gallery builds fell from 0.74 to 0.16 seconds. These figures exclude the rest of the Xcode build.

## Repeat on disposable copies

Run `Scripts/test-maccad.sh` with the local Xcode toolchain. For the hosted suites use DynamicDriveTests, ConnectedDriveTests, FlexibleMotionTests, MechanicalAcousticsTests, MechanicalScoreTests and LearningGalleryTests. For the native exercises run each command at the repository root with the built MacCad executable as the last argument.

```sh
app="$PWD/.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad"
for study in fortuna ruggiero armonia bellagio
do
    MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py python3 "Scripts/verify-$study.py" "$app" || exit 1
done
```

For fresh media append `--renders /absolute/path/to/new-folder --movie` to the Bellagio command. Compare `337.wav` with the movie’s decoded track. The test generates MIDI and WAV on disposable copies even without media output. To regenerate the three instrument cores pass `--stock` with a new folder, then run `Scripts/bellagio.py` through the scratch wrapper with the stock folder and a fresh destination. Use `--source` to verify that set before replacing any examples.
