# Tempesta · 0.49.0 acceptance

[Proposal](../../specs/proposals/v0.49.0-tempesta.md) · [Motorcycle](../../docs/tempesta.md) · [Workshop](../../docs/tempesta-workshop.md) · [MCP](../../docs/mcp.md#measure-tempesta-through-mcp)

Run the hosted suite with `Scripts/test-maccad.sh`. Use the resulting Debug app in the shared DerivedData folder for these headless probes. The scripts edit disposable documents.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/example-catalog.py
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-tempesta.py
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-tempesta-workshop.py
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-spatial-examples.py .build/DerivedData/Build/Products/Debug/MacCad.app 259
```

| Requirement | Evidence on the local Debug build |
| --- | --- |
| MOD-141 | SurfaceQuiltTests and Tempesta's 7 × 7 tank crown. Eight G1 passes moved nine poles. The two border bands and driven heights stayed fixed. RMS curvature variation dropped from 0.0036898 to 0.0036678 per mm. Peak sampled displacement was 0.309 mm. Preview left the source unchanged, apply matched preview and undo restored it. A 12 mm rise moved the center pole by 12 mm. |
| MOD-142 | SpatialSketchTests and the 338.20 mm front hose. The 365 mm cut leaves 55 mm on the original stock. Check a 5 mm shortage in preview and after reopening. Restore the plan. On Savona, change a bend and verify clearing the stock plan persists. |
| MOD-143 | CompoundMotionTests and two mount pairs. Check 48 mm fork stroke while upright and banked. Test the 440 mm minimum and inspect the first failing sample at 70°. Compare the 14.163 mm rear stroke against the independently rotated swingarm mount. Reject identical frames and excess samples. |
| MOD-38 | ModelConfigurationTests cover separate budgets for single and multiple variants. Reopen Powertrain, Pit lane and Track after applying each plan to the same copy. Check 1,097, 1,199 and 1,363 active bodies with no rebuild issues. |

## Gallery and fabrication checks

- List `Tempesta` with `maccad_examples`. Verify four hits, a thumbnail and a byte-identical copy of each manifest (363–366). Check the native Studio views including Crown, Bodywork and Service.
- On 363, export four individual plates and a drawing package. Check the assembled solid pairs at rest and at drive phases 75° and 150°. Reopen the 4 mm rim drill edit.
- On 364, round-trip the STEP sample. Change the pivot bore to 8 mm and verify H05 updates in the drawing.
- On 365, export two plates and the drawing package. Compare the original and 88 mm jaw settings. All six plates had one bed each with no Print Studio findings. The sampled desktop assemblies reported no overlaps.

These checks cover model edits, geometry and generated files. No physical builds, load tests, full-bike collision certification or unsampled motion guarantees are implied.
