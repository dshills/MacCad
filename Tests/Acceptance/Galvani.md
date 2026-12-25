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

## Nested STEP and viewport isolation · local 0.47.0

[HIST-15](../../specs/requirements/feature-history.md) · [XCHG-04](../../specs/requirements/exchange-and-drawings.md)

Run against a local app bundle. Both commands use temporary copies and an isolated home.

```sh
app="$PWD/.build/DerivedData/Build/Products/Debug/MacCad.app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-step-tree.py "$app" --galvani
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-navigator.py "$app"
```

- Select only **Transfer quill** and preserve the assembly tree. The MCP receipt must list **Root → Arm drive → Exchange arm**. Import, save and reopen the STEP result. The path ends in **Transfer quill** under those three ancestors. The original exporter skipped **Arm drive**.
- Check the component eye controls on a parent with a single populated child. Hiding the last child while isolated restores the previous view. Isolating that child reveals its ancestors. Hiding a parent exits isolation of its child. An isolated branch with only a 3D route displays the path.
- Run the navigator benchmark on both builds using the same unmodified examples. Compare the result fingerprints, which cover the entire responses for 23 queries, including saved visibility and isolatable IDs. The script then isolates the visible steel matches and verifies the restored view's body list.

The changing-query time is the median across 23 different queries, each measured over three rounds. The repeated time is the median of 11 calls for `steel visible` after a warm-up. Both include local MCP transport. Timing is diagnostic and has no pass threshold.

On this Mac, the headless Debug benchmark compared changing queries at `f33eaca5` and `a901d4f8` to separate matching work from the earlier snapshot cache. The repeated search measurements compare the start of the audit (`9e9ed949`) and the final implementation (`a901d4f8`) in a second run with the same query and 11 repeats. All times are milliseconds. The original and final builds agreed on the ordered matches, isolation eligibility and restored visible bodies for the repeated search.

| Model | Changing before → after | Repeated before → after | Steel matches | Changing-query fingerprint |
| --- | ---: | ---: | ---: | --- |
| Galvani | 16.52 → 9.36 | 19.38 → 3.90 | 585 | `32ce433601fcf7d0` |
| Torricelli | 20.58 → 11.74 | 21.14 → 3.38 | 394 | `5e76bebfd7c27276` |
| Falco Pro II | 7.12 → 4.79 | 7.66 → 1.64 | 182 | `0fe35686bbabc749` |

An offscreen native probe on Torricelli also timed 11 warm reads of the same document. Median time to collect the visible planar sketches fell from 11.24 to 0.10 ms. Reusing the list of 1,911 exportable bodies took 0.005 ms compared with 52.72 ms to rebuild the list. This measures window preparation only. STEP translation, file verification and disk writes run separately.

## Move Bodies and shared arrays · local 0.47.0

**MOD-64**. Open disposable copies of Galvani, Torricelli and Falco Pro II. In document order, isolate the component of the first active body that belongs to a named component and has no placement restriction. Construct a Move Bodies request and count eligible choices. Repeat after leaving isolation. The native Debug probe warmed each state once and measured the median of three requests. Timings include eligibility checks and labels, excluding drawing the window and geometry preview.

| Model | Eligible in isolation | Before (ms) | After (ms) |
| --- | ---: | ---: | ---: |
| Galvani | 86 | 8,116.67 | 10.52 |
| Torricelli | 6 | 9,929.78 | 13.19 |
| Falco Pro II | 3 | 1,357.72 | 3.87 |

The isolated and full counts agreed between `efc08504` and the code in `fb85b02c`. The full assemblies offered 1,587, 1,745 and 636 choices respectively. `NativeComponentTests.testGroupMoveAcrossRootAndRotatedComponent` checks world bounds, volume, the saved local pivot and translation, undo, redo and reopen. `BodyGroupMoveTests` rejects stale or newly hidden choices before starting a preview.

**MOD-120**. Run `Scripts/verify-project-regression.py` through the scratch wrapper with a development app path. Price the seed at $12.50, preview a six-position ring and resize the plate. Preview and insert the saved array in a new model. The six positions must match the preview. Undo, redo and reopen. Check five shared occurrences, six ordered parts and a $75 subtotal. The hosted two-solid test also checks a hidden member, a partial purchase, a face finish and independent family IDs.

**Native insertion timing.** On a disposable First Plate, build a 10 × 10 array with 83 × 55 mm pitches. Time `prepareNativeInsertion` into an empty history, including verification. Compare each assembled minimum XYZ with its source in document order and check 99 shared occurrences. Before the repair, replay failed on Grid 2. The first working version (`58149820`) took 347.57 ms. Batched replay (`f7fe8fec`) took 79.23 ms. Both are medians of three Debug runs after one warm-up. A 40 × 25 array took 589.29 ms across three runs including the first. All positions agreed and 999 occurrences shared one definition. Timings exclude initial source creation, saving and viewport rendering.

**UI-34 and MOD-120.** On a copy of 03 Steel Bolt-Circle Flange, set the body to anodized blue and its upper planar face to brass. Use six rotary stations around (−86, 0, 0) mm. Insert the saved array into a new document, save and reopen. The native Realism viewport and MCP manifest confirmed all six brass tops and blue sides. The hosted test resolves each saved key through the same aliases the viewport uses and checks it against the top plane.

The full local Xcode suite ran in the background with 10 workers. It passed 2,265 tests with 7 opt-in checks skipped and no failures. The Metal compiler was unavailable, so the runs used the existing compiled library for the unchanged viewport shader.
