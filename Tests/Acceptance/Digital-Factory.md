# Vettore · Digital Factory

[Modeling contract](../../specs/requirements/modeling.md) · [Guide](../../docs/digital-factory.md) · [Examples 347–354](../../Examples/collections/factory.md)

Run the hosted FactoryStockTests, FactoryProgramTests, FactoryCollisionTests, FactorySessionTests and LearningGalleryTests. To capture the native controls, set the test process environment variable `MACCAD_FACTORY_CAPTURE` to an existing folder. Run the native host on disposable copies.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-factory.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --renders .build/factory43
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-argento-shade.py
```

The first host checks discovery and the gallery images for 294, 339, 352, 353 and 354. The motion host checks that the source manifests are unchanged after every exercise. Inspect the native images for the pocket floor, four open holes, clear bore, threaded lip and gauge position.

| Requirement | Acceptance |
| --- | --- |
| MOD-103 | Rewind a partially milled pocket to a full block. At 96 sectors expect about 45,494.42 mm³ removed on 349 and 33,386.51 mm³ on both 352 and 353. Require identical finished binary STL files from the two barrel programs. Reject open surfaces. |
| MOD-104 | Find the obstacle between clear end poses and reject an incomplete search as unresolved. Check all seven rigs. With the saved allowances 347, 348, 350 and 351 clear. Expect raw stock contact at 0.55 s on 349, 1.65 s on 352 and 6.41 s on parallel 353. Override 347 with an empty allowance list and verify all three contacts at clamp. |
| MOD-105 | Change a 60 mm billet to 56 mm for 12 mm of jaw travel, and an 80 mm block to 72 mm for 16 mm of vise travel. Reject a 90 mm blank in the 80 mm chuck. Check the gripped world position after the loader transfer. |
| MOD-106 | Verify 67 operations on Vettore. Compare 41.69 s serial with 38.49 s parallel. Confirm continuity at transfer in 350, stop at a missing input, supply it, resume and rewind. Compare cutting progress with the actual axis between unequal station completions. |
| MOD-107 | In 349 deliberately reduce reach, radius and access, and request more material than available. Require all four issue codes. In 351, check all six readings on the 60 mm billet. At 59 mm only the four radial readings fail. |
| MOD-108 | Rank a shorter valid program above the original and keep an infeasible alternative out of first place. Verify preview isolation, edits, stale revision rejection, reopen, clear and undo. Test play, pause, seek, signals, close, contacts, collision, export, inspect, study and compare. |
| MOD-109 | Remove the Ø46 pilot opening and require a bore issue. Check the finished volume of 24,890.03 mm³, shoulder stations and helical flank phase on the exported mesh. |
| MOD-110 | Require 37 passing connections in 352 and 49 in 353. Increase the required contact on all three counterspindle pads to 6 mm. Each reports only 5.5 mm. Move the whole sensor station 10 mm. The reading changes from 4.60 to 14.60 mm and fails. |

## Follow the part to the camera

Use the detailed MCP inspection of 353 to reconstruct 354. Require the camera package to agree with the saved result and the two stock exports to match the [distributed mesh](../../Examples/drawings/354-argento-shade.stl) byte for byte. The [setup sheets](../../Examples/drawings/354-argento-shade.pdf) are supplemental drawings. The camera uses annular thread detail, while the mesh carries the lead.

Check all 3,621 pairs involving the sleeve, shoulder pilot and split band for overlap. Lift the sleeve 1 mm to isolate the radial clearance. Changing the pilot from Ø47.90 to Ø47.80 increases clearance from 0.05 to 0.10 mm. Reopen, measure again and then verify interference at Ø48.10. Test the hood edit and six focus poses, including 6 mm of travel. Leave the source examples untouched.

See also [Galvani tool retention](Galvani.md) and [Torricelli cartridge removal](Torricelli.md).

## Extended sweep

The first cutter contact ends the default sweep. To check the rest of the programmed motion, run the optional extended test. Allow several minutes for exact solid probes.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-factory.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad \
  --models 352 353 --deep
```

The extended run temporarily exempts the original, uncut stock against the modeled insert components, boring tooling, three counterspindle pads and, on 353, the outfeed shoes. The pads and shoes are checked separately against the changing turned lands at the specified operations. Machine-to-machine checks keep their saved scope. Each call has a 65,536-probe budget. If necessary, subdivide and require both halves to clear, including their shared endpoint.

The standard run also checks 36 Vettore insert fastener, shim and boring bar solids against two simplified stock shapes with no pair exemptions. Test the beginning, midpoint and end of each cut. Use the faced tube (Ø60 × 48 mm) for Face and a Ø54.8 × 48 mm cylinder for the other six cuts, both with a Ø46 opening. These 21 poses check space around the retained part. They omit the oversize strip during turning and do not represent the changing cut front or prove continuous tool clearance.

Check **Lift turn** for the jaw shoulder against the insert and **Park turret** for the boring insert against the ram. The inverse-datum regression requires a full spindle turn to collide before the compensating joint while the downstream branch remains stationary. A clear result covers only the specified rigid solids, motion, allowances and clearance. Cutting forces, controller behavior, adhesive strength and image coverage require separate validation.

### Local verification · build 46

The hosted suite passed 2,214 tests with seven skips. The Debug build used the standalone Metal compiler for the viewport library. Native MCP produced matching 305,584-byte STLs from 352 and 353. The saved programs register first contact between the honed edge and blank at 1.65 s and 6.41 s respectively.

| Extended sweep | Time covered | Exact probes | Extra original-stock pairs excluded |
| --- | ---: | ---: | ---: |
| 352 Argento Lens Barrel | 23.64 s | 15,031 | 68 |
| 353 Vettore | 38.49 s | 15,150 | 70 |

## Falco Pro · MOD-111 through MOD-116

Use the [hinge exercise](../../docs/digital-factory.md#check-the-falco-pro-pivot) with **355 Falco Pro**. Run the hosted FactoryProgramTests, FactoryCollisionTests, FactorySessionTests, MechanismCatalogTests, ManufacturingChecksTests and LearningGalleryTests. Set `TEST_RUNNER_MACCAD_FACTORY_CAPTURE` to an existing absolute folder to inspect the CNC panel offscreen.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-falco-pro.py --output .build/falco-check
```

| Requirement | Evidence on disposable copies |
| --- | --- |
| MOD-111 | Reject a 0.9 mm thread-root wall at a 1 mm limit. Reject the 2.9 mm spacer wall at 3 mm. Keep the approach, reach and inside corner checks. |
| MOD-112 | Sample 0, 2, 4, 6 and 8 seconds. The blank intersects the port fore sleeve at only the first two samples. Check a milled slot and rewind in the hosted tests. |
| MOD-113 | Measure all four assemblies at 11.9 mm engagement. Verify 0.01–0.05 mm radial clearance and the undersized bore failure. Include a nonzero axis offset and infeasible size budget. |
| MOD-114 | Build and cancel one native plan each for FP8, FS8, OR8 and RC8. |
| MOD-115 | Increasing the pin to 8.01 mm leaves the fit acceptable but invalidates the Ø8.00 finishing operation. Check workholding, PMI, assembly and part drawing flags. Accept a complete split rim at the carrier seat and reject a semicircle. |
| MOD-116 | Confirm a temporary variation leaves the revision unchanged, apply the tight bore on a copy, review the proposed correction, restore and reopen. Inspect all five PDFs and the local-frame STL exports. |

Verify seven parked rotor positions, all pairs involving the pivot hardware and motor/skid screws, and the carrier displacement ratio at 4 and 5.2 N. This scope excludes full-aircraft certification, continuous blade clearance and machine-specific fixture or tool-motion verification.

### Regression checks for changing stock

- **MOD-107/109** · Run a Ø2 mm cutter along a diagonal outside a block corner and through the center of a Ø4 mm pilot. Both should report a miss. A sweep crossing the wall must remain valid.
- **MOD-110** · Stop a grip check one second into a two-second pass. Reverse the cutting direction. The same pad must report 0 mm and 1 mm of engagement respectively.
- **MOD-112** · Check a stationary pad at several times, then withdraw it. Preserve every hit time while reusing the unchanged measurement. In a rotated tube, check the exact requested radial gap. Compare hits, distances and overlap volumes independently of the number of kernel probes.
- **MOD-113** · Submit different limits for the same pin and sleeve in one review. Check the exact feasible boundary and an infeasible case in the same batch.

For a repeatable comparison on 355, use a fresh headless MCP host for each build, open a disposable copy and warm each request once. Run `factory` with `action=stockContacts` on all hardware from 0 to 8 seconds at five samples and zero clearance. The local Debug comparison against `e610385e` returned the same 23 hits with 38 instead of 180 exact probes. Median request time across three alternating runs fell from 858 to 136 ms. These timings cover sampled checks on this machine only.

### Local regression pass on Falco Pro and Torricelli

December 22, 2026 · M4 Pro · Debug · baseline `1065b67e`. These timings describe individual operations on disposable copies. They exclude document launch and GPU frame time.

| Median time in ms | Falco Pro (355) | Torricelli (339) |
| --- | ---: | ---: |
| Save a new revision | 295 → 191 | 583 → 373 |
| Save the same revision again | 330 → 81 | 709 → 150 |
| Refresh unchanged display meshes | 1.66 → 0.50 | 6.06 → 0.85 |

- **FILE-02, FILE-03, FILE-07** · For each persistence implementation, load a scratch copy, increment only the revision before each save, pass the previous generation and compare the final reopened manifest for equality. Run old, new, new, old with one warmup and five samples per run. Check cancellation and duplicate Unicode keys in `testOpenProfileSaveAndStrictPackageRejection`. Run `Scripts/check-file-transactions.sh` for interrupted writes and concurrent saves.
- **UI-03** · For the two hosted timings, warm up once, then take five samples of saving the same package with its current generation and calling `setMeshes` on the same renderer with the same ordered occurrences. Compare captures before and after a rejected upload in `testAssemblyBatchPreservesMaterialsMotionAndFallbacks`.
- **HIST-02, HIST-09** · In `testMoveStepAndReplaceWithLinkedPlane`, move a guide edit ahead of Replace Face. Incremental and cold evaluation must both block the consumed guide.
