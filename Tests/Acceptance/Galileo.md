# Galileo Observatory Mount

Open an editable copy of example 383. Repeat each exercise through MCP.

| ID | Exercise |
| --- | --- |
| HIST-26 | Compare four options, preview one and undo an applied option. |
| UI-38 | Inspect Design, Check, Make and Document. Match tools with the MCP catalog. |
| HIST-27 | Edit a dimension, inspect its origin, pin a requirement and check undo. |
| MOD-168 | Compare the base PDF to the solid, change the pilot bore and export the discrepancy. |
| UI-39 | Inspect the requirements and edit the design. Check that old passes expire. |
| HIST-28 | Compare revisions at matched framing. Save a branch and restore a copy. |

## Local v0.55 verification

Run `Scripts/test-maccad.sh` with `TEST_RUNNER_MACCAD_GALILEO_CAPTURE=1` for native panel captures. The integrated Debug run passed 2,423 tests with seven opt-in skips and zero failures. The local Xcode installation reused the existing compiled Metal library with `EXCLUDED_SOURCE_FILE_NAMES=Viewport.metal`. No shader sources changed.

Run `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-galileo-mount.py --macpoly /Applications/MacPoly.app/Contents/Helpers/macpoly` after building. Omit the MacPoly option for the core exercise, or use `--poses` for the extra static checks alone.

- HIST-26 compared the baseline and four configurations. Expedition and Survey passed. Deep sky failed size and Meridian failed mass. Refinement yielded 44.2, 49.4, 54.6 and 59.8 mm. Preview cancellation, apply and undo passed.
- UI-38 checked the four groups, constrained discovery, selected pier rim and native menu destinations. The offline gallery copy included the original model, PDF and motor schematic.
- HIST-27 and HIST-28 checked origin, notes, matched images, measured loss of material, a parent and branch, and the restored copy’s independent identity.
- MOD-168 and UI-39 matched five callouts from selectable PDF text. The pilot edit invalidated the comparison. Rechecking at 72.5 mm produced four passes and one mismatch. Missing saved design checks remained unchecked.
- The authored pose and four sampled drive inputs (90°, 180°, 270°, 359°) had no overlapping solids. Each sample covered 105,570 pairs. These are separate static checks. The controller and drive ratios are illustrative.
- MacPoly loaded 460 parts and 97 motion frames and rendered a studio image. The separate [ELab experiment](../../docs/galileo-motor.md) measured 1,206.13877 rpm and 0.315913 A at 200 ms in both apps. The 8°, 4° and unpowered controller trials passed.
- Forcing Vision OCR on the same sheet recovered four candidates on this Mac. All four remained unchecked pending confirmation. Use the PDF text layer for the five-callout exercise.

## Concept Studio follow-up · HIST-26

- In the native sheet, select Survey, orbit right, refine it, then choose Back. The returned card, selected dimensions and camera matched the prior capture pixel for pixel. Checked the dark 1080 × 760 and light 810 × 570 layouts offscreen.
- Compare Galileo over headless MCP with Cinema, Gallery and Precision lighting. Four rendered views had identical model measurements and check outcomes. Expedition led by volume and mass. Survey led by footprint. The document revision stayed unchanged.
- Compare First Plate and Fabrica with and without images. Four eligible designs and no mass ranking are expected when physical density is missing. Check that the image budget test retains all four recipes and removes all panel indices.
