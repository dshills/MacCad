# Engineering Library and Banco

Use a local Debug build. Run the hosted suite with `Scripts/test-maccad.sh`. Run the following checks from the repository root. They use temporary homes or models. To run the long catalog exercise concurrently, supply `--shard 1 2` and `--shard 2 2` to two independent processes.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-standard-parts.py --all
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-fasteners.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-procurement.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-banco.py --poses
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
```

## MOD-117 and MOD-118 · Library

- In File → Part Library, switch between My Parts and Standard Parts. Search for an M6 socket screw, turn the preview, change the length, choose brass and star it. Inspect Favorites and Recently Used. Verify the existing capture and pack paths under My Parts.
- `StandardPartsTests` checks shelf persistence, catalog fields, bounded recipe sizes, brass material and density, native thread geometry, and single-unit bearing and chain counts. The catalog script uses the kernel to preview, apply, read purchasing and undo each advertised combination of stock code and detail at default dimensions. Measure custom sizes separately.
- Review [the captured browser](../../docs/screenshots/standard-parts.png). House dimensions are nominal. Confirm the actual supplier part, allowances and fit independently.

## MOD-119 · Through fastening

Follow [Place fasteners](../../docs/solid-modeling.md#place-fasteners-through-plates). In `FastenerPlacementTests`, exercise blind holes, stepped bores, two touching plates, pattern matching, length overrides, washer interference and linked placement after changing thickness. Run the MCP exercise with the documented plate. Expect two M6 × 12 mm screws, two nuts and no washer in the counterbores. A washer overlapping a wall must stop application. Verify stale revision rejection, undo, redo and reopen.

## MOD-120 and MOD-121 · Sourcing and automation

`ProcurementTests` exercises mixed codes, group conflicts, hidden bodies, invalid fields, spreadsheet quoting and cut sizes. The MCP exercise creates two casters and one 725 mm extrusion, prices both casters at $35.25 each, rejects a stale edit, reopens, then compares the buy and cut CSVs. Check that unknown prices stay blank. The stock script additionally verifies that separate finishes generate separate lines. Drawing references are flat item numbers. A balloon can show a stock code only if its members agree.

## MOD-122 · Banco

Use [the cabinet exercise](../../docs/engineering-library.md) with a copy of example 356. The verification script compares the saved model with the generator, reads the gallery image through MCP, checks catalog membership by code and counts quantities after multi-solid grouping. Reopen after every configuration change. Compare the returned Workshop model with its initial dimensions.

| Configuration | Active bodies | Catalog units / total | Six long rails | Runners | Resting pairs checked |
| --- | ---: | ---: | ---: | ---: | ---: |
| Workshop | 913 | 433 / 529 | 1,120 mm | 10 | 416,328 |
| Garage | 943 | 441 / 544 | 870 mm | 12 | 444,153 |
| Long bench | 913 | 433 / 529 | 1,420 mm | 10 | 416,328 |

Workshop has 428 buy, 84 cut and 17 make units. Compare the [assembly drawing](../../Examples/drawings/356-banco.pdf), [exploded sheet](../../Examples/drawings/356-banco-presentation.pdf) and CSVs with the current model. To regenerate the artwork in a scratch location, pass existing output directories to `--drawings` and `--renders`. These options replace matching outputs.

With `--poses`, the script applies the mechanism transforms to disposable solids at 18°, 110°, 187°, 218°, 257°, 292° and 314°. No overlaps were reported at these samples or in the three resting configurations. At 360° the transforms return home. Motion between samples, working loads, stability and supplier dimensions remain unverified. Garage's extra drawer stays in place during motion and explosion.

## Local verification · December 23, 2026

The integrated Debug run passed 2,232 hosted tests with zero failures. The five opt-in skips were the file interruption, exchange cancellation and responsiveness drivers, the simulation workspace on a local copy and the assembly GPU benchmark. The run reused the existing compiled Metal library for the unchanged shader. Both catalog partitions passed 284 of 284 combinations each, covering 254 entries across 12 categories and including 80 modeled thread variants. Fastener and procurement exercises passed. Banco's four casters priced at $35.25 each produced $141.00, and undo restored the original rows. The native gallery, 48-sheet A3 PDF, one-page Presentation PDF and 59 CSV rows were checked locally.

## Banco performance pass

The local Debug builds at `d4baa742` and `8e23baf1` ran on the same development Mac. Each trial started a fresh headless MCP host with a disposable document. Three trials per build alternated which build ran first. These are wall-clock medians in milliseconds, including transport. Each configuration timing covers preview through apply. Repeat reads use eight queries per trial.

| Operation | Before (ms) | After (ms) | Time saved |
| --- | ---: | ---: | ---: |
| Open Workshop | 4,774.90 | 3,777.84 | 20.9% |
| Apply Garage | 3,955.50 | 2,678.19 | 32.3% |
| Apply Long bench | 3,904.59 | 2,669.79 | 31.6% |
| Return to Workshop | 3,896.78 | 2,757.37 | 29.2% |
| Save and reopen | 5,257.10 | 4,146.45 | 21.1% |
| Search for M6 socket screws | 1.01 | 0.64 | 36.6% |
| First purchasing report | 19.74 | 19.00 | 3.7% |
| Repeat purchasing report | 17.83 | 1.21 | 93.2% |
| First parts list | 20.80 | 22.09 | -6.2% |
| Repeat parts list | 21.17 | 3.50 | 83.5% |

Run `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Before.app After.app --models 356` with two app bundles. The benchmark checks matching manifests, feature states, group restrictions, body summaries, catalog results, inventory and purchasing rows. All comparisons passed across three configuration changes and a save and reopen. The first parts list took 1.29 ms longer. Subsequent reads reused the report until the document changed.

One additional pair each for Torricelli and Falco Pro matched on model data. Open times were within 1.4% of baseline in those single checks. The measurements cover model evaluation and MCP in Debug builds. Interactive frame rate and release performance remain unmeasured.

The final hosted run passed 2,234 tests, with zero failures and the same five opt-in skips. Two new checks cover independent cutter failures and invalidation of cached inventory after metadata edits and undo.

## Local review · December 24, 2026

Run the model comparison on fresh copies of Banco and Falco Pro in isolated Debug hosts.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Before.app After.app --models 356 355 --runs 3
```

The table shows median MCP round trips in milliseconds from three alternating pairs against `e293f357`. Each repeat measurement uses the median of ten assembly checks or eight order requests in the same host. The parts list follows procurement. The comparison covered the assembly and report caching changes before the final subtotal and batch metadata edits.

| Operation | Before | After |
| --- | ---: | ---: |
| Banco first assembly check | 1,794.76 | 1,804.19 |
| Banco repeat assembly check | 25.74 | 0.99 |
| Falco Pro first assembly check | 16,512.74 | 15,923.47 |
| Falco Pro repeat assembly check | 11.93 | 0.80 |
| Banco first order | 20.52 | 16.93 |
| Banco repeat order | 1.30 | 0.67 |
| Banco parts list after order | 23.06 | 8.84 |

All compared response fingerprints matched, including the first and repeated checks on both assemblies. The improvement applies to unchanged models. Initial geometry checks remain expensive. These measurements do not establish a rendering or release-build speedup.

The integrated Debug run passed 2,237 hosted tests with zero failures and the same five opt-in skips. The existing Metal library was reused because the shaders were unchanged. The new checks cover the exact probe limit, a collision beyond a batch of clear rings, selection and snapshot isolation, metadata undo and redo, and bulk pricing and density updates.

The MOD-117–122 headless checks passed for 48 sampled catalog variants, M6 fastener placement, grouped procurement and both CSV scopes. Banco reported no overlaps in Workshop, Garage, Long bench or the seven sampled motion poses. These are discrete checks and do not establish clearance between samples.

A final pair after all changes matched the original model and report fingerprints again. Repeat checks went from 27.70 to 2.06 ms on Banco and 11.61 to 1.18 ms on Falco Pro. Banco's parts list after procurement went from 28.00 to 10.53 ms. Opening Banco took 8.4% longer in this pair, compared with 1.8% faster in the earlier three pairs. The opening times were too variable to establish a gain.

## First assembly check

Use two Debug bundles, one built from `15a1239d` and the other with the kernel changes. Run from the repository root.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Before.app After.app --assembly-only --models 355 356 --runs 3
```

Each trial opens a disposable model in a new headless process. The clock starts immediately before the first MCP `check_assembly` call and stops when the report arrives. The measurement excludes opening the model and verifying the results. When the display limit hides overlaps, the script divides the body list and requests smaller reports until it can compare every pair and its volume. A mismatched report or incomplete check fails the comparison.

Local medians from three alternating pairs on December 24, 2026 follow. All report and overlap fingerprints matched in all runs.

| Model | Body pairs | Solid probes | Overlaps | Before | After | Time saved |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Falco Pro | 103,740 | 842 | 300 | 16.775 s | 6.757 s | 59.7% |
| Banco | 416,328 | 1,728 | 0 | 1.869 s | 0.828 s | 55.7% |

Falco Pro still has 300 positive overlap volumes. This benchmark checks detection accuracy against the baseline. Banco has no reported overlaps at the saved pose. Neither measurement covers continuous motion.

The kernel checks straight trimmed edges and circular boundaries on planar and cylindrical faces before asking OCCT for a full intersection. Rounded station coordinates can leave a minute difference between the axes of two nominally coaxial collars. The round-stock shortcut requires a shared end center, an axis difference of at most one nanoradian from parallel or antiparallel, and a tilt displacement within 5% of OCCT's linear confusion tolerance. Distance measurements keep their existing path.

The focused run passed 41 tests, including angled collars, tilted and offset stock, a press fit and 0.001 mm penetration. The full hosted run passed 2,239 tests with zero failures and the same five opt-in skips. Both runs reused the existing compiled Metal library for the unchanged shader.

### Curved skins and socket screws · MOD-33 and MOD-119

On December 24, 2026, we repeated the command above with `48adbb9d` as the baseline and both apps built in Debug on the same M4 Pro. Each number is the median of three first checks with the order of the builds alternating. The baseline was measured again for this comparison.

| Model | Before | After | Time saved |
| --- | ---: | ---: | ---: |
| Falco Pro | 6,906 ms | 4,687 ms | 32.1% |
| Banco | 775 ms | 567 ms | 26.9% |

All six paired trials returned matching reports, including the 300 Falco Pro overlaps and their volumes. A separate comparison on Falco (351 overlaps), Argento Lens Barrel (191) and Volta (845) also matched every pair and volume. All five checks completed without kernel issues.

For a spline face, MacCad bounds each patch using the control points on a refined copy. It drops an edge or face from consideration only when its bounding box misses every patch. OCCT still evaluates the original geometry and handles containment. For an intact socket screw, MacCad can verify that the head stays outside a straight plate and the shank clears a circular through hole. Blind holes, stepped bores and uncertain fits still go through the ordinary checks.

The hosted suite passed 2,241 tests with zero failures and five opt-in skips, reusing the compiled Metal library for the unchanged shader. The regression tests compare a translated loft against independent clearance calculations and distinguish 0.001 mm of shank clearance from 0.001 mm of interference. They also cover a rotated screw, a sunken head and a blind hole.

### Release geometry comparison · MOD-33 and MOD-119

On December 24, 2026, we compared the Release geometry library at `c4e9f27b` with the optimized library in copies of the same arm64 Release app on an M4 Pro. Both local copies used ad hoc signatures and the cached viewport shader. The headless test does no rendering. We ran the following command twice, alternating the order within each group and retaining all eight pairs. Times cover the first check after opening each disposable document.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Before.app After.app --assembly-only --models 355 356 --runs 4
```

| Model | Before median (range) | After median (range) | Median time saved | Faster trials |
| --- | ---: | ---: | ---: | ---: |
| Falco Pro | 4,431 ms (4,198–4,610) | 3,684 ms (3,596–5,074) | 16.9% | 6 of 8 |
| Banco | 517 ms (505–527) | 136 ms (132–139) | 73.8% | 8 of 8 |

All report and volume fingerprints matched. Falco Pro retained 842 probes and 300 overlaps. Banco retained 1,728 probes and zero overlaps. Separate paired checks also matched all 351 overlaps on Falco, 191 on Argento Lens Barrel and 845 on Volta. These comparisons verify the saved poses only.

For curved skins, the solver projects all control points in a spline patch onto a common axis and compares that interval with an enclosure of the opposing edge or face. For spokes it checks whether the vertices of a polyhedron all fit in a bore or all lie beyond a tangent plane. For slotted rails it reuses a verified cross section within the batch, then tests the projected box against every boundary before classifying the region. Nearly parallel cylinders start early in the worker queue and retain the same intersection calculation.

Host load varied during the comparisons. Falco Pro opening time rose from 2.31 to 2.62 seconds in the collision trials. In eight further alternating pairs that only opened the model, the median changed from 2.46 to 2.37 seconds. The slowdown did not reproduce in isolation. The table excludes opening time throughout.

The full hosted suite passed 2,243 tests with zero failures and five opt-in skips. Regression cases include an angled louver crossing a translated spline, corners touching a bore, a plate crossing a rim with all corners outside, an insert surrounded by solid stock, a screw head catching a slot lip and 0.001 mm of shank interference.

### Curved surface intersections · MOD-33

On December 24, 2026, we timed the first assembly check in fresh, headless arm64 Release processes on an M4 Pro. We used disposable copies of Falco Pro at its saved pose and alternated which build ran first. Each app used the same Release host and cached viewport shader with local ad hoc signing. The baseline used the geometry library from `e52f6eda` and the two affected OCCT libraries rebuilt with the same Apple Clang version as the candidate.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Baseline.app Final.app --assembly-only --models 355 --runs 6 --body-names Keel Waist Seam Canopy Intake 'Intake · 2'
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Baseline.app Final.app --assembly-only --models 355 --runs 8
```

| Falco Pro scope | Before median (range) | After median (range) | Time saved | Faster trials |
| --- | ---: | ---: | ---: | ---: |
| Pairs involving the six skins | 2,147 ms (1,960–2,247) | 1,453 ms (1,373–1,498) | 32.3% | 6 of 6 |
| Full assembly | 3,608 ms (3,424–3,672) | 2,915 ms (2,807–3,012) | 19.2% | 8 of 8 |

Times exclude opening and fetching additional results beyond the MCP display limit. The first row measures all checks involving any selected body, including checks against the rest of the model. Both builds returned identical reports and overlap volumes for the selected bodies (2,715 pairs, 130 solid probes, 100 overlaps) and the full assembly (103,740 pairs, 842 probes, 300 overlaps).

The kernel now uses OCCT’s fixed-width polynomial evaluator through 32 coefficients per row. Within one evaluation grid it can reuse surface coefficients while both parameters remain in the cached knot spans. MacCad also tests vertices against conservative bounds for each spline patch before asking OCCT for an exact intersection. Tolerances and the original surfaces stay unchanged.

A separate before-and-after comparison produced bit-identical results for 3,513,300 double values. It exercised polynomial widths 15–34 and degrees 1–25, plus positions and derivatives through second order on 160 spline grids, including rational surfaces and samples immediately on either side of a knot.

Checks of the saved poses also matched every pair and volume on Falco (351 overlaps), Argento Lens Barrel (191), Volta (845) and Banco (0). One Banco comparison during the test build took longer. In four isolated alternating pairs with `--models 356`, its median went from 127.44 to 123.30 ms with the same 1,728 probes.

The hosted suite passed 2,243 tests with zero failures and five opt-in skips. The new cases check point contact and 0.01 mm penetration against independent clearance calculations. The standalone kernel regression compares a rational grid with pointwise evaluation across a knot in both directions.

### Full Falco Pro collision check · MOD-33

On December 24, 2026, we compared local arm64 Release builds before (`aeac125d`) and after this change on an M4 Pro. Both used the same compiler, ad hoc signatures and the existing shader library. Each headless process opened a disposable copy of the saved pose and ran `check_assembly` once before any other collision queries. We alternated which build ran first. The timings exclude opening the document and fetching results beyond the display limit. Other projects were active on the machine.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/benchmark-rebuild.py Before.app Final.app --assembly-only --models 355 --volume-roundoff --runs 8
```

| First full check | Median | Range | Under 2 seconds |
| --- | ---: | ---: | ---: |
| Before | 2,813 ms | 2,787–3,103 ms | 0 of 8 |
| After | 1,923 ms | 1,892–1,974 ms | 8 of 8 |

The median fell by 890 ms (31.6%). Opening time was 2.21 seconds before and 2.19 seconds after.

Each check covered 103,740 pairs, ran 842 solid probes and identified the same 300 overlaps without issues. The benchmark checks every pair, including the 200 hits beyond the MCP display limit. It compares exact output by default. The optional `--volume-roundoff` permits only positive volumes within both eight units of last place and 10⁻¹⁰ mm³. It keeps pair identity, report metadata and displayed order exact. For Falco Pro, 260 volumes matched exactly. The remaining 40 were cooling slots cut by the motor bell caps and differed by at most 1.39 × 10⁻¹⁶ mm³.

The solver starts expensive pairs early and prepares private geometry as workers become free. A batch can now include 1,024 pairs with at most 14 pairs of copies in flight. For straight extrusions entirely inside the radial boundary of solid round stock, a transverse cut preserves the cross section. The solver multiplies the verified volume by the fraction between the cap planes. Uncertain bounds, stepped sections, bores in the round stock and cuts close to contact keep the ordinary Boolean path.

The OCCT patch indexes the linked list of intersection vertices while removing duplicates. In a separate comparison on 256 synthetic lines, all 9,670 output vertices matched the unmodified algorithm in count, order, parameter and boundary membership. Independent clearance tests cover a through hole, a blind recess, a side cut, contact and 0.001 mm of penetration.

Across Falco Pro, Falco, Volta, Argento Lens Barrel and Banco, all 1,687 positive pairs matched. A single slower Banco check during the hosted run did not recur in four alternating pairs afterward. Banco’s median check fell from 134.75 to 117.30 ms, while its median opening time rose from 3.26 to 3.43 seconds. The full hosted suite passed 2,244 tests with five opt-in skips and zero failures.
