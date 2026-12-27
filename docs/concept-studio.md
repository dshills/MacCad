# Concept Studio · Choose a telescope for the field

[MacCad](../README.md) · [Galileo Observatory Mount](../Examples/383%20Galileo%20Observatory%20Mount.maccad) · [Drive the mount](galileo-motor.md) · [MCP setup](mcp.md)

What would you change for a portable telescope? Compare a smaller counterweight, a narrower pier and a shorter dew shield at a common scale. Open a **copy** of Galileo and choose **Model → Concept Studio…**. Each card shows a proposed design. **Original** stays beside them at the same scale. The percentage on each card compares its current ranking measure with the original.

![Galileo in Concept Studio with four matched views and the original mount](screenshots/galileo-concepts.png)

Use **Orbit** to turn or tilt all five views together. Reset the view with the circular arrow. In a narrow window, use the **Orbit** menu. Changing the lighting or viewing angle keeps your selection and reuses the rebuilt models.

A star marks the best eligible result for **Rank by**. A tie has no star. The checkmark in a circle marks your selection. An orange warning names the first failed check. Select the card to see the full list. On Galileo, **Deep sky** exceeds the size limit and **Meridian** exceeds the mass limit.

Try **Least mass**, then **Smallest footprint**. Expedition is lighter, but Survey takes up less room on the bench. The star moves to Survey while your selection stays put. The footprint uses the model’s XY plane, so orbiting the view leaves the ranking unchanged.

## Try a shorter shield

1. Compare **Expedition** and **Meridian**. Select either card to see the original and proposed dimensions side by side. Turn off **Vary finishes** to isolate differences in shape.
2. Choose **Expedition** and click **Refine Selection**. Set **Vary** to `shield_length`, **And** to **None** and **Spread** to **±15%**. The 52 mm shield becomes four alternatives of **44.2**, **49.4**, **54.6** and **59.8 mm**. The other Expedition dimensions stay fixed.
3. Choose **Concept 1** for the shortest shield. Click **Preview Concept** to inspect the rebuilt model. **Apply** accepts the edits together. **Edit → Undo** restores the original dimensions and finishes in one step. Cancel the preview to leave your model untouched.

Each refined card lists the dimensions being varied. **Back** (⌘[) returns to your previous set and selection, keeping the current view. **Start Over** resets the study. Only passing cards can be refined or previewed. Preview rebuilds the choice and runs the checks again.

## Compare your own design

- **Saved sizes** uses four distinct numeric configurations when available. The dimensions become editable proposals. The saved configurations stay intact. Configurations with product switches, linked or locked overrides, more than eight overrides or names over 28 characters are excluded.
- **Automatic** explores the first two unlocked numeric drivers, or the only one available. Pick your own under **Vary** and **And**. Two drivers give four low/high combinations. One driver gives the two extremes and two intermediate values. Whole-number counts step in integers. Derived expressions follow their inputs.
- **No drivers?** Compare finishes on supported material groups, or add a named parameter and use it in a feature dimension. Changing the finish preserves the assigned physical density.
- **Rank by** compares visible assembled bodies. Volume sums the solids, including any overlaps. Mass needs a density for every visible body. Footprint uses the axis-aligned XY bounding rectangle. The smallest eligible result leads each ranking. A ranking alone tells you nothing about strength or balance.

Saved design checks and workshop limits still apply. For a custom mix of dimensions and finishes see [Compare design options](project-engineering.md#compare-design-options).

## Run the same study over MCP

Use `maccad_concept_studio` with the current `document` and `revision` on **every** call. Add the fields below to that pair. A comparison returns recipes, measured alternatives, a ranked list of eligible names and a matched PNG. Set `includeImage` to `false` for numerical work. If the matched set exceeds six million displayed vertices, `imageIssue` explains why the PNG was omitted. All four alternatives still run through the same checks.

1. Inspect `{"action":"drivers"}` to see available parameter names, units, values and usable configurations.
2. Compare `{"action":"compare","rankBy":"volume","palettes":false}`. Keep the returned `reviewID`. Optional `requirements` add checks to the saved ones. For custom comparisons, supply one or two names in `drivers`, a `spreadPercent` from 1 to 50 and optional `preset`, `yawDegrees` and `pitchDegrees` for all views.
3. Refine the passing Expedition recipe with the following fields. Refinement carries its dimensions, finish and checks forward. Use the **new** review ID from this response.

```json
{
  "action": "refine",
  "reviewID": "<comparison ID>",
  "name": "Expedition",
  "drivers": ["shield_length"],
  "spreadPercent": 15
}
```

4. Confirm that **Concept 1** is eligible and shows `shield_length` of 44.2. Stage `{"action":"preview","reviewID":"<refinement ID>","name":"Concept 1"}`. Poll `maccad_plan_status` until ready. Inspect `maccad_review_changes`, then use the plan ID with `maccad_apply_plan` or `maccad_cancel_plan`.

Use `eligibleCount` to count passing alternatives. The `ranking` array only includes those with a score. For instance, a model with missing densities can have four eligible alternatives and an empty mass ranking. The optional `leader` names the best result when its displayed score is unique.

The ranking key is `volume` (mm³), `mass` (g) or `footprint` (mm²). A score delta is relative to the original model. A new options comparison replaces the previous review for that document. If the model changes, compare again.
