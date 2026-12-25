# Reconstruct a fairing from an STL

[MacCad](../README.md) · [Brezza Fairing](../Examples/281%20Brezza%20Fairing.maccad) · [Inspect a mesh](inspection-and-exchange.md) · [Edit surfaces](solid-modeling.md) · [MCP setup](mcp.md#connect-a-client)

[![Brezza’s reconstructed blue shell with four swept rails](../Examples/screenshots/281-brezza.png)](../Examples/screenshots/281-brezza.png)

Brezza starts as a single open skin. MacCad fits a curved panel to the scan and follows four sections with swept metal trim. The result has five editable solids. Open example **281** on a copy and edit the **Surface** in History. Increase **Depth** from **3 to 5 mm**. The upper surface stays put, so the extra 2 mm appears on the back. The trim follows independent 3D sketches.

For a saved scan, a multi-view registration or a fitted receiver, see [Scan Studio](scan-studio.md). Use the STL workflow below for section curves and the original single-surface comparison.

## Rebuild the shell

1. Download the [sample STL](assets/brezza.stl) or use the file under `docs/assets` in a checkout. It is a synthetic scan of a fairing in millimeters.
2. In a blank document choose **File → Inspect STL Reference…**. Select the STL, set **Scale** to **1**, leave X, Y and Z at zero and choose **Inspect**. For inch coordinates use **25.4**. MacCad applies any translation in millimeters after scaling.
3. Choose **Reverse Engineer… → Patch**. View from **+Z**, set **Wall** to **3 mm** and choose **Analyze**. The color map compares the proposed upper surface to the scan. Orange sits above the scan, blue below it and green near zero. On Brezza, all 625 rays should hit. Expect about **0.0184 mm** root mean square (RMS) error and **0.0439 mm** peak absolute difference.
4. Choose **Create Surface**. The editable bicubic panel has sixteen controls. Change a height in History, then reopen the same STL with the same settings and choose **Compare** in Reverse Engineer. Pick the Surface and **Analyze** to see where the edit moved it away from the scan.

The patch spans the projected bounding rectangle. The fit samples a 25 × 25 grid, picking the highest intersection along the chosen axis at each location. MacCad requires hits on at least 75% of the grid and enough independent positions to determine the patch. Dark cells have no sample. The panel spans openings, so split complex objects into separate skins before importing. The error is signed distance **along the selected axis** at sampled locations. A low error can miss a narrow bump, an undercut or the back of a closed part. Compare requires the same untrimmed footprint and orientation in the active component.

## Recover a rail

Inspect the STL again. In **Reverse Engineer… → Section**, choose normal **Y** and cut at **−54 mm**. Set **10 stations**, turn on **Smooth spline** and choose **Analyze**. Gold is the interpolated path and cyan is the mesh cut. Choose **Create 3D Sketch**, then sweep a circular profile of diameter **3.2 mm** along the path. Repeat at **54 mm**. The two inner rails use **±47 mm** and **1.3 mm** diameter.

Sections use planes normal to X, Y or Z. The longest contour is number 1. Move the plane a little if the cut branches. MacCad spaces stations by distance along the cut, closes looped paths, and fits a cubic Hermite spline through the stations. Clear **Smooth spline** for straight segments. Inspect sharp corners for rounding or overshoot. Each sketch is a snapshot. Replacing the STL leaves the model unchanged.

## Measure a simple shape

Choose **Recognize → Analyze** for a ranked list of plane, sphere, cylinder and cone candidates on the complete reference. For a shaft with two diameters, turn on **Isolate a region** and set the XYZ minimum and maximum around one cylindrical section. Watch the gold box and leave the shoulders outside it. Choose **Analyze** and check the number of included facets. A triangle contributes only when all three vertices lie inside or on the box. Enlarge it if no complete triangle fits. **Full bounds** restores the original box.

For practice, use Brezza at its original scale and position. Set X to **−60 … 60**, Y to **−30 … 30** and Z to **−100 … 100 mm**. The box should include **288 facets** and **169 vertices**. The curved fairing is a poor match for a simple primitive. Compare the top fit’s RMS error to the reconstructed patch.

Curved fits require at least eight vertices. For a cylinder or cone the origin lies on the estimated axis, and the radius applies at that point. The cone axis points toward the wider end. Measurements from the plane use its normal. The routine tries the coordinate axes and directions inferred from triangle normals. It omits cap-only points from axial fits and uses up to 8,192 vertices per candidate. A low RMS can describe several surfaces on a sparse mesh. Check the peak error and dimensions before using a candidate. Recognition reports measurements only.

## Repeat through MCP

Use the full or **spatial** catalog. Call `maccad_reverse_engineer` with the current `document`, `revision`, absolute STL `path` and `mmPerUnit`. For Brezza use these fields for a preview.

```json
{"action":"patch","mmPerUnit":1,"axis":"z","depthMM":3,"preview":true}
```

Inspect `design`, `deviation` and `gridMM`. Grid values run across U first. Null means no sample. For **+Z**, U runs along X and V along Y. Use `preview:false` to add a feature and retain its `featureID`. Supply the returned revision with your next edit.

| Action | Additional fields | Result |
| --- | --- | --- |
| `compare` | `axis:"z"`, `featureID` from the patch | Deviation from the current surface |
| `section` | `axis:"y"`, `offsetMM:-54`, `contour:1`, `stations:10`, `smooth:true` | Contour count, length, sketch and sampled points |
| `recognize` | Optionally supply both `regionMinMM:[-60,-30,-100]` and `regionMaxMM:[60,30,100]` | Ranked `fits`, residuals, `fittedFacets` and `fittedVertices` |

Patch and section preview by default. Compare and recognize leave the document unchanged. Supply `translationMM` as three values if needed. Region coordinates refer to the translated, scaled mesh. The existing STL limits of 100,000 facets and 32 MB apply.

From a checkout run [verify-scan.py](../Scripts/verify-scan.py) with the path to the MacCad executable. It rebuilds the shell and rail sweeps in a temporary document, reopens a copy of the example and checks both the wall edit and the change in deviation after moving one control.

## Recognize machining features

Open **02 Counterbored Mounting Plate** on a copy. Export STEP, import it into a blank design and select the imported solid. In the body inspector choose **Recognize Features… → Bore**. The four 2.6 mm radius walls and four 5 mm radius seats form two families. Select a smaller bore, then use **Change Diameter** to make it **5.6 mm**. Only that hole grows. Its counterbore stays 10 mm across. Save and reopen to check the edit in history.

Recognition examines the original solid before assembly placement. A complete cylinder suggests a bore or a boss, a short cylindrical arc or torus suggests a round, a cone suggests a taper and a plane with rising outer walls suggests a recessed floor. Taper radius is measured midway along the axis. Depth is the axial extent or estimated adjacent wall rise. Family numbers group the same type, radius, depth, angle and oriented axis within the scan. They describe dimensions, not machining order. A trimmed or split wall can be absent or ambiguous. Inspect the highlighted face before applying an edit.

Through MCP, pass the body ID and optional `kind` to `maccad_recognize_features`. Page with `offset` and `limit` (up to 500). Use a result’s `selector` as `support` with `maccad_edit_face`, current revision, `operation: "diameter"`, `diameter: 5.6` and `preview: true`. Review the result, repeat without preview and rescan before another edit. Detection accepts up to 32,000 faces per solid. The [executable check](../Scripts/verify-recognition.py) uses a disposable STEP file.
