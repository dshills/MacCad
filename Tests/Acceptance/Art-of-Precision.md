# The Art of Precision · local 0.37.0 checks

[Requirements](../../specs/requirements/modeling.md) · [Gallery](../../Examples/README.md#the-art-of-precision) · [Guide](../../docs/rose-engine.md)

Build 40, December 2026. The integrated background Xcode run passed 2,148 tests with 7 opt-in skips, 0 failures, in 83.6 seconds of test time. The skips cover two Breguet checks, three interruption and native driver checks, the GPU benchmark and the simulation workspace walkthrough. The Metal library was compiled from the working source with Apple’s standalone Metal tools before running the suite with the Metal source excluded from Xcode compilation. The three new panels were also rendered in offscreen native windows.

| Requirement | Observed locally |
| --- | --- |
| MOD-78 | On 284-body Torino, 120 rpm in drove −10 rpm out. At 3 N·m output resistance the ideal input needed 0.25 N·m. Reversal held the needle through the backlash. The reduced input limit stopped the crank at 2.919°. Slow reverse, pause, a 16 mm handle and reopening passed. |
| MOD-79 | Mandolina (155 solids) and Arabesque (147) accepted 12 to 16 lobes. The checks also covered grooves, relief, knurl, an offset XZ support, rejected breakout, undo, redo and reopen. |
| MOD-80 | All six stock designs passed native preview. Crown used four lobes and a 3× ratio. A 20 mm stock limit, a 0.001 N·m torque limit and seven petals at 2× were rejected. The independent dial reopened as one solid. |
| MOD-81 | On Fiorentina (691 bodies) the kernel removed 18.239168 mm³, matching the polygonal sweep within 0.0001 mm³. Seven drive positions included reverse and fractional angles. Signed triangle volumes matched progressive loss within 0.000001 mm³ relative to the tessellated blank. MacCad exported [432 frames at 24 fps](../../Examples/videos/331-fiorentina.mp4) at 1920 × 1080. |
| MOD-82 | Belladonna (390 solids) and Venezia (331) reopened with the modified 5 mm ruby and 10 mm sun. Preset and custom grain edits survived. The Studio material tests checked distinct rendering and direction. |
| MOD-83 | The full stdio catalog returned 288 unique tools, including all three additions, and six new presets in the body schema. On a copy, the eight-petal 2× drive and 0.35 mm depth retained both body IDs. Stale edits failed. Undo, redo, reopen and a depth-only edit retained the intended design. |

## Reproduce

Set `app` to a local MacCad executable. Choose a fresh `stock` directory and an output folder for `renders`. Use disposable copies for all edits.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-torino.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-ornamental-geometry.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-precision-finishes.py "$app"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-fiorentina.py "$app" --stock "$stock"
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-fiorentina.py "$app" --renders "$renders" --movie
```

To build a fresh lathe around the seven-body stock, run `python3 Scripts/with-maccad-scratch.py python3 Scripts/fiorentina.py "$stock/Machine.maccad" "$output"` with a new destination and use `--source "$output"` for the last check.

These checks cover the geometry, imposed motion and steady-speed load estimates. They do not qualify a physical lathe, prove interference-free travel of decorative fittings or validate cutting forces. No release signing or publication was performed.
