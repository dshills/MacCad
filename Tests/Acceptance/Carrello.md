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
