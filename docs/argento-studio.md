# Light, finish and compare Argento

[MacCad](../README.md) · [Open Argento](../Examples/296%20Argento%20Rangefinder.maccad) · [Run the mechanism](argento.md) · [Film it](cinema.md)

## Light the camera

Open a copy of **296 Argento Rangefinder**, recall **Argento** and return to Model. Choose **View → Model Lighting → Realism**. On supported Macs, wait for the view to settle. The GPU averages twelve passes of reflected and indirect light. Orbit to interrupt refinement. MacCad simplifies the lighting during motion and starts a fresh average at the new angle. Pause a mechanism to refine that pose without returning it to its home position. Macs without ray tracing from render shaders use Midnight lighting.

In **Photo Studio**, choose **Path Trace**. Raise the exposure if the barrel looks too dark. At rest **Path samples** controls the number of passes, from 1 to 64. Choose **Off** for direct preview lighting. The **Interactive** preset keeps the faster single pass. Use the same settings on [Breguet](../Examples/collections/clocks.md#295-breguet-astronomical-clock) to see light through the crystal.

Glass and Acrylic trace transmission through closed, air-spaced bodies when ray tracing is on. They use refractive indices of 1.52 and 1.49. The renderer follows up to fourteen interfaces including total internal reflection. A ray that leaves the assembly without striking a solid falls back to the translucent surface. Open shells, nested liquids, overlapping lenses and optical measurements are outside this approximation. The geometry and optical prescription remain unchanged.

## Finish a part or one face

![MacCad’s Material Library with Brushed Titanium selected](screenshots/material-library.png)

1. Select **Top shell** in the navigator. Choose **Material Library…** and search for bronze. Select **Brushed Bronze** and apply. The library uses the same Studio shader as the document.
2. Select a single face with a persistent reference. Use **Finish Selected Face…** to add a contrasting opaque coating. Choose **Use Body Finish** to remove it. If the face disappears in a rebuild, MacCad skips the missing reference.
3. Choose **Custom Finish…** to try a wood grain at 35°, reduce the reflectivity, or adjust opacity. Transparency applies to the whole solid. Grain, reflections and face coatings affect appearance. They leave the part's mass and dimensions alone.
4. Save a copy, reopen it and compare the Studio photograph. A face coating affects the visible surface. Reflections from other parts still use the underlying body material.

## Explore alternatives

![Argento’s original finish with Midnight, Glacier and Ember in matched views](screenshots/argento-options.png)

Open **Model → Compare Finishes…**. Choose **hood_depth** in **Vary** and enter **4.5**, **7** and **9.5**. Click **Compare**. Drag the comparison or use the rotation buttons to turn all the views together. Change the lighting to Cinema. The plate uses the same framing for every candidate.

Choose the longest hood, change its **Finish** menu to **Glacier** and preview it. Look at the lip and check that the glass stays in place. Review the plan, apply it and undo once. Saved design checks run on candidate geometry and again before the combined plan is ready. For two visible bodies enable **Check pair** to require separation. Add named gap requirements for specific pairs in larger assemblies through MCP. Clearance checks concern the selected pairs and poses.

## Recreate the comparison through MCP

Call `maccad_design_options` with the current document and revision. Read the body IDs first. Replace `TOP` with the ID of **Top shell**.

```json
{
  "alternatives": [
    {"name": "Deep", "dimensions": [{"name": "hood_depth", "value": 9.5}]},
    {"name": "Warm", "finishes": [{"bodies": ["TOP"], "appearance": "brushedBronze"}]}
  ]
}
```

Use the same document and revision with the returned review ID.

```json
{
  "reviewID": "REVIEW",
  "yawDegrees": 22,
  "pitchDegrees": 5,
  "branches": [
    {"name": "Special", "dimensionsFrom": "Deep", "finishesFrom": "Warm", "onlyBodies": ["TOP"]}
  ]
}
```

Each call returns a fresh review ID. Keep the returned **recipes** to replay as **alternatives**. Reuse the latest ID and provide just the new angles to change the view. A branch can override individual dimensions and append disjoint finish rules. Failed options cannot supply edits. Use the latest ID and **name** with the original revision to stage a plan. Check **plan_status** and **review_changes** before **apply_plan**. Protected review still requires the user's local approval for edits.

For a repeatable local check, run `python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-design-branches.py` from the repository after building the Debug app.
