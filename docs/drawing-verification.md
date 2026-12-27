# Check Galileo against a dimensioned PDF

Find a half-millimeter change in the telescope mount before the base goes to the shop. MacCad compares the dimensions on an independent drawing with measurements of the current model. You can inspect the source and export a separate report without changing the drawing or the design.

![Galileo’s base drawing in MacCad with callouts highlighted beside the measured spans and diameters](screenshots/galileo-verification.png)

## Try the base plate

1. Open a copy of [383 Galileo Observatory Mount](../Examples/383%20Galileo%20Observatory%20Mount.maccad). Download the [observatory base reference PDF](../Examples/drawings/383-observatory-base.pdf).
2. Choose **File → Verify Drawing…** and select **Observatory base** under **Body**. Choose **Open PDF…** and select the reference sheet. Leave **Scan with OCR** off for this drawing.
3. Check the five results. The three overall spans measure **260 × 230 × 22 mm**. The center register measures **Ø72 mm**. The last diameter check covers **four Ø11 mm** mounting holes. Select any row to highlight its source.
4. Click **Done**. In **Model → Parameters…**, change `pilot_diameter` from **72** to **72.5 mm**. Reopen the comparison with the same sheet and body. The center diameter now exceeds the **72.05 mm** upper limit by **0.45 mm**. The other four checks should still pass.
5. Choose **Export Report…** and use a new PDF name. The report records the model revision, source fingerprint, limits, comparison values and assignments. Undo the edit to restore the original fit.

## Review the evidence

A green check means the measured value is within the displayed limits. A red cross identifies a mismatch. An amber question mark marks an unchecked line. Select an unchecked row and choose a compatible measurement, or leave it unassigned. If a tolerance appears only in a general note, enter the applicable symmetric allowance in **± mm** and choose **Set tolerance**. **Reset** restores that row's original interpretation. Changing the body or reopening the PDF clears manual assignments.

- **Dimensions** come from complete text lines. Examples include `X 260 ±0.20`, `Ø25 +0.03/-0.01` and `4 x Ø11 ±0.10`. An explicit inch suffix such as `in` converts the line to millimeters. Unmarked values are read as mm. Confirm the sheet's units before relying on any result.
- **Geometry** uses the body's assembled position. X, Y and Z mean overall extents along world axes. A labeled center diameter uses a complete Z-axis circular rim at the XY bounding-box center. A counted diameter checks the same number of off-center XY locations, each with a single rim diameter. Opposite rims on one axis count once. The displayed group value is the one farthest from the middle of the tolerance interval. Review the assigned geometry, particularly on rotated parts and parts with bosses.
- **Scans** use local text recognition instead of the PDF text layer. Turn on **Scan with OCR** for image-only drawings. Compare each reading to the original before assigning its measurement. Leave misread numbers unchecked. Small or rotated labels can be missed. If the tolerance symbol is unclear, check the original and enter the tolerance only after confirming its meaning.
- **Scope** covers recognized lines only. Check omitted dimensions, hole locations, corner radii, general notes, geometric tolerances and physical fit separately. Passing these rows does not certify a manufactured part. The reader accepts unlocked PDFs permitting extraction, up to 32 MiB, 24 pages, 100,000 characters per page and 256 recognized rows.

## Run the same comparison through MCP

Use `maccad_verify_drawing` in the drawings or studies toolset. Supply the active document handle, revision, body ID and an absolute PDF path. Set `scan` to `true` for a scan. The response contains source page and bounds, extracted text, limits, measurement IDs and values, per-row results, counts and the pages with no recognized dimensions.

Review the source before providing manual bindings. Repeat the call with the returned `sourceSHA256`, the same model revision, body, path and scan mode. Match each one-based `row` to a returned `measurement` ID. Use `none` to unassign a row. Supply `toleranceMM` only for a missing tolerance.

```json
{
  "document": "<open document handle>",
  "revision": 1,
  "body": "<observatory base ID>",
  "path": "/absolute/path/383-observatory-base.pdf",
  "sourceSHA256": "<digest from the first comparison>",
  "bindings": [{"row": 1, "measurement": "x"}],
  "reportPath": "/absolute/path/base-review.pdf"
}
```

Choose a different `reportPath` from the drawing. Set `overwrite` only to replace a previous report. Omit `reportPath` for a read-only comparison. See the [MCP guide](mcp.md) for client setup.
