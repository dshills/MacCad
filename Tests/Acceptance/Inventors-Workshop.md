# The Inventor’s Workshop · local 0.36.0 checks

[Requirements](../../specs/requirements/modeling.md) · [Gallery](../../Examples/README.md#the-inventors-workshop) · [MCP walkthrough](../../docs/mcp.md#invent-a-writing-machine)

Checked on the development Mac with disposable documents. The integrated hosted run passed 2,141 tests in about 65 seconds, with seven opt-in skips and zero failures. Xcode could not compile Metal locally. This run excluded the unchanged Viewport.metal source and used its compiled 0.35.0 library. Swift changes to Studio and the app were rebuilt. This is a development check, not a clean release build.

| Requirement | Check and observed result |
| --- | --- |
| MOD-72 | [Galileo and Fibonacci](../../docs/inverse-design.md) matched independent playback at 145 positions each, including 12 and 24 rpm and reverse. Peak errors were under 0.001 mm and 0.728 mm respectively. A narrow pulse between frames blocked an out-of-tolerance build. |
| MOD-73 | [Piccolo](../../docs/drive-playground.md) had 181 active bodies. Independent distance checks confirmed 74 roller samples within 0.001 mm of tangency. A low return force and high speed produced separation. |
| MOD-74 | [Stella, Calligrafia and Scrivano](../../docs/writing-machine.md) reopened with 442, 498 and 560 solids. At seven phases on each, the nib matched the compound pose. A 0.2 mm radial edit in a test cam changed X by the lever gain times 0.2 mm with unchanged lift. Native Studio PNGs showed upright ink. The Scrivano movie exported 384 frames. |
| MOD-75 | Piccolo’s ratchet held 60° after a 74° pull and return. The escapement stepped 30°, zero clutch capacity slipped and a 4 mm travel stop blocked the handle before 45°. The medallion edit measured 10 mm after reopening. |
| MOD-76 | [Riccio](../../docs/construction-planner.md) checked eight bearing parts and a six-part sleeve alternative. A blocked insertion prevented building. Inspected eight assembly steps, STEP, shopping list and four drawing/STL pairs. The nine-spoke edit survived reopening with a clean overlap check. |
| MOD-77 | At 14 N per output and 2 N·m maximum, the 48 mm butterfly failed all three choices. The 40 mm version passed with 1.873 N·m at rank one. Verified four Ø3.4 mm holes in the compact base and eight ink strokes on reopen. Replaced the art with CAD in each gallery instrument, retained cam IDs, rejected stale updates and checked undo, redo and reopening. |

## Reproduce

Build the development app and set `app` to its MacCad executable. Set `stock` to a new directory under a local scratch folder. The scripts use temporary documents and isolated app preferences.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-inverse-design.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-piccolo.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-construction.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-writing-machine.py "$app" --stock "$stock"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-writing-machine.py "$app"
```

The gallery models demonstrate idealized mechanisms. The rotor chain prescribes synchronized inputs, the pen assumes direct lever transfer and the roller study models a forward sweep at constant speed. Hardware insertion checks cover axial pulls. Physical builds, loads, tool access, printer performance and safety remain unverified.
