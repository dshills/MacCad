# Falco · Rotor Clearance

**MOD-90** · [Modeling contract](../../specs/requirements/modeling.md) · [Native exercise](../../docs/assembly-motion.md#rotor-clearance) · [MCP](../../docs/mcp.md#check-a-folding-rotor-assembly)

## Local checks

- The bundled example rebuilt 379 bodies from 758 features. Four driven joints gave six pair comparisons. The closest deployed pair measured 24.998 mm between cylindrical envelopes. At a 2 mm requirement, adding 11.499 mm to every radius reaches the threshold.
- The steering check bracketed the first threshold between 23.4949° and 23.4957°. The synthetic test crosses an obstruction with both endpoints clear and checks both scan directions. It also covers stacked rotors and a proposed radius increase.
- With Drive at zero, the parked solid check passed for Steer 0° through 90° in 15° steps. All 61 parked positions in the [native animation](../../Examples/videos/338-falco.mp4) also passed at steering angles of 45° × (1 − cos(πi/60)) for i = 0…60. At Steer 90° and Drive 20° it found two overlaps, each approximately 0.64 mm³. At Drive 40°, 55° and 60° the kernel found overlaps but did not resolve every pair of aft foils. Those checks are incomplete.
- The MCP check matched the observed rotor pivots against MacCad's actual playback transforms. The outer camera race follows a sinusoidal disturbance and the inner race counter-rotates. Verified three combinations of tilt, steering and drive.
- Changing the linked radius from 96 to 108 mm reduced the measured gap to 1.115 mm. Undo restored the clear state. Applied Carbon and Corsa and reopened both. The original example stayed unchanged.

These results cover the selected shaft groups. The continuous bound applies to the display-mesh envelopes. Discrete solid checks cannot certify unsampled angles or the fit of parts within a single group.

## Repeat

Run `CompoundMotionTests` and `LearningGalleryTests` in the hosted suite. Run the following at the repository root with the current Debug build.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-falco.py
```

To export the saved views and alternative finishes, add `--renders` followed by an empty output directory. To regenerate the editable example, run `Scripts/falco.py` with Python and the path to a new package named `338 Falco.maccad`.
