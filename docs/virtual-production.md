# Virtual Production · Veloce

**Local preview for 0.59** · [Editable spindle](../Examples/386%20Veloce%20High-Speed%20CNC%20Spindle%20Cartridge.maccad) · [Drawing the stack](precision-inspection.md#predict-endplay-from-actual-faces) · [MCP](#run-it-through-mcp)

![Veloce with the bearing pair and spindle exposed](../Examples/screenshots/386-veloce.png)

For printed assemblies, [study Scatto with measurements from your own printer](print-reliability.md).

Veloce’s two 24 mm spacers are nominally identical. One can vary by 15 µm, the other by 5 µm. How many pairs will stay within 10 µm of each other? What happens if you also need the nose deflector to clear its gland by 20 µm?

## Find a bad build

1. Open **Help → Example Gallery**, search for **Veloce** and save a copy. Choose **Model → Virtual Production…** or press **⌘K** and type *virtual production*. Start with **Matched spacers**. Use **Bearing seat** later to see the four-term calculation.
2. Leave **Builds** at 10,000, **Seed** at 29 and **Precision** at 0. Click **Run production**. The accepted band spans −0.010 to +0.010 mm. The total permitted range spans −0.020 to +0.020 mm, so worst case fails. This remains true even if every simulated unit passes.
3. Choose **Below minimum** or **Above maximum**. The white marker locates the selected build in the cold distribution. The diagram exaggerates the second face offset for each dimension. Switch to **1×** for actual scale. Enter a unit number and click **Replay** to revisit a particular outcome. The solids stay unchanged.
4. Choose **Export PNG…** to share the current view. **Export recipe…** stores the stack, settings, any readings and motion request in a local JSON file. **Import recipe…** reuses those settings against the current geometry. The original body and face IDs must still resolve. A recipe with readings contains shop data.

![Unit 2 falls just below the lower limit. The diagram highlights the two measured faces at 100×.](screenshots/veloce-production.png)

To study another model, choose **Edit face pairs in Stack…**. Add a dimension across parallel planes for each length. Use **Add** for available space and **Subtract** for occupied lengths. All pairs must share a measurement axis. Analyze, name and save the stack to keep it in the document, then choose **Virtual Production…**. See [Precision Inspection](precision-inspection.md#predict-endplay-from-actual-faces) for shared processes and linear stiffness.

## Watch a clearance disappear

Turn on **Check motion clearance**. Verify **Nose deflector** and **Labyrinth gland**, 9 positions across the saved motor cycle and a 0.020 mm minimum. The nominal gap is 0.025 mm. A spacer difference of −0.007 mm passes the spacer check but leaves only 0.018 mm clearance under this assumed load path.

The kernel measures the selected pair at each pose. The simulation adds the signed change from nominal stack length to every gap. Use this model only when a longer stack opens the gap one for one. The calculation does not rebuild the assembly or solve contact for every sample. Nominal overlap fails the check. Positions between samples are unchecked.

Try **Model → Script Studio…** on a copy. Change **Deflector gap** to 0.050 mm, preview and apply. Repeat the same study. With seed 29, the extra clearance recovers all 1,423 motion rejects. The spacer limits themselves have not changed. Check sealing requirements separately before changing a real gland.

| Study on the same 10,000 builds | Passed | Rejected by spacer limits | Additional clearance rejects |
| --- | ---: | ---: | ---: |
| Spacer limits alone | 9,422 | 578 | — |
| 25 µm nominal gap, 20 µm required | 7,999 | 578 | 1,423 |
| 50 µm nominal gap, 20 µm required | 9,422 | 578 | 0 |

For a thermal experiment, set the temperature change to 50 °C. Expand each term under **Variation** and enter 12 ppm/°C on one 24 mm spacer and 0 on the other. This deliberately extreme contrast adds about 0.0144 mm of differential growth. Switch **At ΔT** on to see it. Each trial checks both endpoints under linear free expansion. Enter coefficients appropriate to your materials. Preload uses only the specified linear stiffness.

Each build counts once, by its first failure. The original dimensional limits come first, then the temperature change, then motion clearance. The histogram, mean and standard deviation describe the original temperature. A high percentage here describes modeled assembly yield. It cannot establish operating life or safe speed. The 12 rpm drive is for inspection. The bearing elements illustrate the arrangement without simulating rolling dynamics.

## Use measurements from the shop

For a stand-alone experiment, turn off motion and set the temperature change to zero. Import a UTF-8 CSV with named columns. Use **signed deviations in millimeters**. Subtract the nominal dimension from each reading first. Each row represents one matched assembly.

```csv
Outer,Inner
0.003,0.003
-0.002,-0.002
0.002,0.002
```

Assign the columns to the matching spacers. Both lengths vary, but each pair cancels exactly. Replace one outer deviation with 0.016 and rerun. About a third of the synthetic pairs should now fail. These three rows illustrate the method only. Record many representative builds before interpreting a shop study.

The simulation draws whole rows with replacement. This preserves skew, bias and correlation within the readings. Synthetic terms continue to use their own model. Normal limits represent ±3σ with tails. Uniform and symmetric triangular draws stay inside their limits. A shared process uses the same standardized draw for each member. Remove that grouping before assigning measurements. Measured terms stay fixed during optimization.

## Compare alternatives

Clear the CSV. Start again with **Matched spacers** on the 0.050 mm version. Set the temperature change to zero and keep the nine-position clearance check. Expand **Inner spacer** and choose **Lock dimension**. Give **Outer spacer** a **Cost weight** of 3. Turn on **Optimize tolerances**, set **Target yield** to 99% and leave **Max shift** at zero. Run again and choose **Plan 1**.

With the outer spacer at ±7.5 µm and the inner at ±5 µm, 9,994 of 10,000 new builds passed. The plan meets the statistical target at a relative precision cost of 1.75×. Yet an outer spacer at its high limit and an inner at its low limit differ by 12.5 µm. If every in-spec pair must fit, look for **Worst case passes** as well.

- Each adjustable half-range can be scaled by ¼, ½, ¾, 1, 1¼, 1½ or 2. The search compares common scales and individual changes in two passes. A nonzero **Max shift** also permits one nominal correction. These are candidates, with no guarantee of a global optimum.
- Relative precision cost is the sum of each term’s weight divided by its scale, divided by the original sum of weights. A higher weight penalizes tightening. This comparison excludes the cost of a nominal change. It is not a supplier quote.
- Three or fewer finalists use fresh draws, sharing a validation seed for comparisons. A target is supported only when the lower confidence bound reaches it. Review the proposed limits in **Stack** before saving under a new name. A nominal shift requires an explicit edit to the model.
- With **Precision** above zero, the run checks the interval half-width in percentage points after 1,000 builds, at successive doublings and at the build limit. The 95% binomial bounds use a Chernoff bound per tail, dividing the error budget across all planned checks and across finalists. A fixed lot checks once. Zero observed failures still leaves uncertainty. These bounds cover simulation noise under the chosen input model, not uncertainty about the actual manufacturing process.

## Run it through MCP

Use `maccad_stack_analysis` with document and revision to list saved chains. Call `maccad_production_run` with the same handles and these additional arguments.

```json
{
  "name": "Matched spacers",
  "samples": 10000,
  "seed": 29,
  "processes": [{"weight": 3}, {"locked": true}],
  "targetYield": 99,
  "optimize": true,
  "image": true
}
```

Each entry in `processes` corresponds to one ordered term. You may supply explicit `terms` and `targetMM` instead of a name. Use `report.baseline.examples` to choose a 1-based `replay`, or set `option` to a returned plan number for its image. Use `hot` and `exaggeration` for the display. Pass `measurementsCSV` as text with per-term `column` names. Other controls include `triangular`, `ppmPerC`, `temperatureChangeC`, `precisionPP` and `shiftLimitMM`.

For Veloce, look up the two body IDs and send `motion` with `bodyIDs`, `start: 0`, `end: 1`, `samples: 9`, `minimumClearanceMM: 0.020`. For a joint supply `motionID` and the appropriate `axis` and endpoints from `maccad_list_motions`. Pass `report.motion.criticalInspection` with document and revision to `maccad_inspect_clearance` to revisit the nominal pose.

Set `includeRecipe` to true to receive `recipeJSON`. Save the returned string as UTF-8 text and use **Import recipe…** in the workspace. To go the other way, pass the contents of the exported file as `recipeJSON` with the document and revision. Omit all other study settings. You can still request images and replay a unit. Share a recipe only if you intend to share the measurements it contains.

Analysis is read-only. Use the selected plan’s `proposedTerms` with `maccad_tolerance_studies` and a new name after review. Check `change.shiftMM` first. A nonzero shift belongs in the model itself. [Run the disposable verification](../Scripts/verify-production.py) for a complete stdio example.
