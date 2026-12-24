# Engineering review and Falco Pro II

Use a Debug build and disposable documents. The [user exercise](../../docs/engineering-review.md) and [MCP walkthrough](../../docs/mcp.md#review-a-battery-change) describe the same rail collision.

```sh
app="$PWD/.build/DerivedData/Build/Products/Debug/MacCad.app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-engineering-review.py "$app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-stack-analysis.py "$app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-manufacturing-checks.py "$app"
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-falco-pro-ii.py "$app" --poses
```

## MOD-123 and MOD-124 · Review and live checks

- Run `InterferenceReviewTests`. Verify an instance moved to the opposite face needs review even when volume and IDs stay the same. Check that a second pair remains open after the first approval, and that Undo restores the decision. The raw survey retains both hits.
- On a disposable [Falco Pro II](../../Examples/collections/transport.md#357-falco-pro-ii), compare `pack_width` at 38 and 40 mm. The two 345.6 mm³ overlaps must agree in the incremental and full checks. Inspect the shared material and the upstream driver in the [native review](../../docs/screenshots/falco-pro-ii-review.png). In Parameters, preview the edit and inspect the badge before applying.
- On the development M4 Pro in Debug, five temporary width changes produced a **31.98 ms median** for collision comparison after rebuild. One changed solid needed three probes on the proposed pose. The median synchronous MCP round trip was **116.06 ms**. The original full-pose scan was **664.06 ms**. The round trip includes the parameter rebuild and IPC. These measurements exclude display latency, the UI debounce and optional driver tracing on incremental requests. This is a local case study.

## MOD-125 · Tolerance stacks

`EngineeringReviewTests` and the Leonardo exercise check that shared variation may cancel while worst-case limits still fail. Independent 18 mm races with deviations of ±0.015 mm and ±0.005 mm yield ±0.020 mm in the worst case. At seed 29, 94.22% of 10,000 modeled samples met ±0.010 mm. With revised tolerances and the shared process, check σ ≈ 0.001667 mm. Reopen, edit the bearing width to 22 mm, remeasure both races and undo. The estimates depend on the specified process assumptions.

## MOD-126 · Removal and installation

`RemovalPlannerTests` checks a turn that clears its first leg, hits an obstacle on the second, then passes with the blocker removed. [Falco service](../../docs/assembly-motion.md#check-a-service-route) catches the release tab between 1.699 and 1.707 mm along +Y. Lift all seven latch bodies along +Z before extracting the 18-body cartridge. Verify installation reverses the group order, directions and offsets. A straight swept solid does not simulate unscrewing, wiring or elastomer compression.

## MOD-127 · Manufacturing

Check a 0.5 mm blind floor, an obstructed tool approach, thin walls and missing fasteners with `EngineeringReviewTests` and `ManufacturingChecksTests`. Raising the enclosure threshold to 4 mm flags a 3 mm shell. Suppress **Slide far** in Alphecca. A temporary station change from 22 to 38 mm must move the vacant M6 seat in the proposed report alone. Undo restores coverage. Scope includes supported single-stock holes and native socket-head hardware. Review custom screws, holders, fixtures and multiple-stock cuts separately.

## MOD-128 · MCP and the flagship

- Use the review script to page through two rail pairs, inspect a temporary separation, reject a stale revision, persist an approval, invalidate it on a new width and undo revocation. Call `repair_design` on the 40 mm copy, inspect the verified 38 mm row, preview, apply and check zero physical overlaps.
- The model contains 636 active bodies, with 201,930 pairs in the deployed scan. The native envelope test covers 124 rotating solids for each of three blade radii, 86, 92 and 98 mm. It bounds deployed rotation by solid intersection. The parked checks use 5° fold intervals for the rotors and 15° intervals for the assembly. At 90° fold, a deliberately misindexed 56° drive produces overlaps. Keep the blades parked during folding. These are rigid geometry checks, independent of flight loads and manufacturing qualification.
- Verify the [assembly sheets](../../Examples/drawings/357-assembly.pdf) and [exploded service plate](../../Examples/drawings/357-service.pdf). To regenerate drawings outside the checkout, pass `--drawings` with a temporary output directory to the flagship script.

## Local verification · December 24, 2026

- Shared Debug Xcode cache, background hosted tests, unchanged cached Metal library. The local SDK lacked the Metal compiler, so the command excluded `Viewport.metal` from compilation. No shader source changed.
- All 20 focused tests passed, including an equal-volume approval invalidation case. Offscreen captures exercised the native review and service editor. The catalog validated 357 models in 22 collections.
- Integrated run after updating the offline gallery expectation for the third folding drone, **2,251 passed, 0 failed, 5 skipped**. The skipped cases were the three Phase Three external drivers, the opt-in local machine simulation and the assembly render benchmark. Xcode result duration was 84.25 s.
- The four MCP scripts above ran against isolated local hosts on disposable copies. The width comparison was rerun after adding driver tracing. The clamp script also checked the manufacturing results before and after changing the station.
