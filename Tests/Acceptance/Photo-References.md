# Galileo Ground Glass and calibrated photo references

Use a local 0.47.0 Debug build, a disposable document and the [Galileo exercise](../../Examples/collections/products.md#359-galileo-ground-glass). The example has 740 features and 311 visible bodies. Its synthetic XY silhouette and XZ section come from nominal dimensions. Nothing here qualifies a physical camera, a particular printer or optical registration.

```sh
app="$PWD/.build/DerivedData/Build/Products/Debug/MacCad.app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-photo-tools.py "$app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-galileo-back.py "$app" --poses
```

The MCP exercises require a runnable local app. The second script accepts separate output folders via `--renders` and `--drawings` to check the exported images and PDFs. Both scripts preserve the original package.

## MOD-129 and MOD-132 · Calibration and measurements

Run `PhotoReferenceTests`. Reopen an embedded reference after removing the external source. Check four-corner rectification, an angled two-pin scale and a rotated coplanar sketch. The raster must keep the upper and lower edges distinct. The underlay should disappear on an offset plane. Reject an incomplete image.

The headless exercise verifies that the 80 mm caliper and photographic readings agree. An 81 mm observation with 0.1 mm uncertainty marks the whole group in conflict and removes its preferred value. Removing the discrepant observation and recalibrating the photo changes only the estimate. Undo restores agreement.

## MOD-130 and MOD-133 · Profiles and fitted solid operations

Run `PhotoTraceTests` with the same [plate](../../Examples/references/359-galileo-plate.png) used in the gallery. Expect two rounded rectangles and four bores. Verify reversed contrast and exclude incomplete boundaries. Check rotated noisy stock and editable freeform geometry. For a fitted case, verify wall and clearance offsets, volume including the floor, save, reopen and undo.

Over MCP, preview each of `sketch`, `plate`, `ring`, `caseShell`, `pocket` and `adapter`, then apply and undo. The preview must leave the revision and feature list unchanged. Each solid operation must produce one body. The automated checks use the same two tools in the reduced spatial catalog as in the full catalog.

## MOD-131 · Registered views

Match four pairs of pixels across the XY plan and XZ section as described in the [MCP guide](../../docs/mcp.md#trace-and-verify-a-photograph). Verify the points at X = ±38 mm, Y = 30 mm, Z = 0 and 2.5 mm. The new 3D sketch should have a 76 mm bridge and 2.5 mm legs. Inconsistent landmarks must block creation. Check the preview, editable stations, undo and stale revision handling.

## MOD-134 · Projection and printable proof

Run `PhotoVerificationTests`. An off-axis circular profile on YZ must respond correctly to a 1 mm translation. Matching an opposing hole should report about 80 mm of displacement. Check missing and extra areas, duplicate selection rejection, A4 bounds, tile count and oversized output rejection.

The adapter comparison at 1,200 samples gave **99.966%** intersection over union, **0.0151 mm** RMS and **0.08 mm** maximum edge difference on a **0.08 mm** grid. Compare the PNG from MCP image content with the exported bytes. Verify the [full-scale template](../../Examples/drawings/359-template.pdf) and its 50 mm bar before using a physical print. A projection cannot verify hidden geometry.

A 2 mm reference translation gave 2.042 mm maximum displacement on a 0.0817 mm grid, with about 269 mm² each of extra and missing material. Undo reproduced the original PNG byte for byte.

## MOD-130 and MOD-134 · Local performance check

Add `--benchmark` to the photo tools command above. It prints first-call times and warm medians in order on a disposable Galileo document. Compare follows analyze, then PNG reuses the comparison. Plate preview still evaluates the proposed geometry. Times include MCP transport and do not gate acceptance.

Measured locally on the same Mac, comparing `a37f6810` with `ba3ae37a`. The ad hoc Debug app reused the existing Metal library. Values are milliseconds.

| Headless MCP operation | First before | First after | Warm before | Warm after |
| --- | ---: | ---: | ---: | ---: |
| Analyze the XY reference | 415 | 99 | 415 | 0.28 |
| Compare adapter after analyze | 1,540 | 185 | 1,559 | 1.44 |
| Request comparison with PNG | 2,329 | 15 | 2,340 | 14.57 |
| Preview plate | 522 | 108 | 520 | 107 |

Warm medians use five repeats for analyze and compare, three for PNG and preview. Opening the example took about 2.8 seconds in both runs. Opacity edits stayed around 98 ms.

A separate optimized Swift probe used Release libraries and one warm-up followed by seven uncached runs per operation. It timed the computation alone, excluding MCP, cache hits and PNG encoding.

| Operation | Before (ms) | After (ms) |
| --- | ---: | ---: |
| Trace six profiles | 5.83 | 2.66 |
| Compare adapter at 600 samples | 5.84 | 1.94 |
| Compare adapter at 1,200 samples | 22.41 | 4.87 |
| Compare adapter at 2,400 samples | 94.98 | 15.35 |
| Compare all 311 bodies at 1,200 samples | 58.06 | 41.81 |
| Draw adapter overlay | 730.30 | 5.03 |
| Generate adapter template | 6.24 | 1.70 |

Compared with the original implementation, 1,540 generated masks gave identical ordered contours. Across 72 variations of scale, position, selection and resolution, all summary fields, extra and missing spans and 114,452 edge classifications matched. These checks cover the sampled silhouette. Antialiasing at joins can change when combining line segments. The template shrank from 61,991 to 24,621 bytes.

## Galileo assembly

Change `screen_lift` from 1 to 1.8 mm and `plate_thickness` from 2.5 to 3 mm. Confirm that the glass and retainer rise 0.8 mm, the mounting face drops 0.5 mm and the carrier stays fixed. The rested assembly, adjusted stack and four sampled folding poses (36°, 72°, 123.5° and 180°) each passed 48,205 body-pair checks with no overlaps. This is a discrete pose check. The assembly drawing reports sampled quality across 18 sheets.
