# Galvani · Tool retention and workholding

[MOD-96](../../specs/requirements/modeling.md) · [Machine 294](../../Examples/collections/machine-tools.md#294-galvani-five-axis-machining-center) · [Five-axis motion](../../docs/assembly-motion.md#drive-a-five-axis-machining-center) · [MCP](../../docs/mcp.md#solve-and-check-five-axis-travel)

![Face mill above the stud-clamped impeller](../../Examples/screenshots/294-work.webp)

## Repeat on a copy

Recall **Fixture**. In **Measure → Interference**, choose **Locating sleeve** and **Forging 1**. The bore leaves 0.02 mm radial clearance. The two arc inserts locate the cylindrical boss on the raised fixture shoulder. The draw stud, head and washer seat the workpiece axially. With **Linear drives**, follow the spindle clamp to the carriage and the three sets of captive shoes. The large air gaps between the copper forcers and stationary magnetic tracks are distinct from the much smaller bearing clearances.

1. Open a disposable copy with MCP. Resolve the two body IDs by name using `maccad_get_model`. Use `maccad_measure` with `kind="clearance"`, the sleeve as `body` and the forging as `otherBody`.
2. In `maccad_inspect_clearance` provide the revision, the same ordered `bodyIDs` pair and `translationMM=[0.03,0,0]`. The offset consumes the available gap. Expect **overlap**. This temporary inspection leaves the document unchanged.
3. Use `maccad_compound_motion` with `action="show"` and `detail=true`. At 6° the first collet hook has moved 4 mm out and 3 mm down. At 60° it has returned. The second release is visible at 90°. At 221° the hook follows the head through XYZ travel. Close the preview.
4. Run `maccad_five_axis` with `action="sweep"` and no body filters for the saved axis program. For a negative control, move the cutter from X 450, Z 35 to X 450, Z −100 with Y, A and C at zero. Against the impeller and vise, expect **blocked**.

## Recorded on the local 0.43.0 development build

| Check | Result |
| --- | --- |
| Open and rebuild | 1,587 active bodies, 3,174 features, no rebuild issues |
| Linear bearings | Twelve shoes and 24 return keepers at 0.04 mm, three motor gaps at 0.8 mm |
| Spindle | The T00 taper seats on the 24 mm band at the nominal 38 mm gauge. All four hooks touch the pull stud and all four fingers meet the drawbar. No volume overlap in these pairs. |
| Table and fixture | A and C journal checks at 0.04 mm. Both arc inserts and all 15 vane roots seat with zero gap and zero overlap. |
| Perturbations | Offsetting the sleeve by 0.03 mm caused about 1.86 mm³ of overlap. Offsetting the first X shoe by 0.05 mm toward the rail caused 9 mm³. |
| Static assembly | All 704,613 pairs involving 534 selected head, tooling, trunnion, platter, fixture and impeller bodies passed at home. The search used 1,354 solid probes. |
| Program | All 12 segments clear, 112 exact checks. The scoped cutter check also cleared 0.5 mm. The deliberate plunge was blocked. |
| Family | Production changed from 38 to 39 mm. Service inherited 39 mm and Large taper retained 40 mm. Undo restored all three. |
| Native drawings | [84 A3 sheets](../../Examples/drawings/294-assembly.pdf), three sections, no reported issues. [Exploded presentation](../../Examples/drawings/294-exploded.pdf) exported successfully. |

The static check excludes pairs wholly outside its selection. The five-axis check parks independent channels including the doors and transfer arm. The collet test checks named poses only. These checks do not establish clamping force, spring preload, machining loads, tolerance stacks, control behavior or clearance during every tool exchange. The nominal taper fit was measured on the Production model. Other family rows were checked for dimensional inheritance.

## Reproduce

Run from the repository root with the current Debug app. The verifier uses an isolated host and a disposable document. The optional gallery export hides the doors on that copy.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-galvani.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app \
  "$PWD/.build/galvani-check" --drawings --whole --gallery
```

To regenerate the model, run `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/galvani.py .build/galvani-new` with a fresh destination. Pass the resulting package to the verifier with `--source`.
