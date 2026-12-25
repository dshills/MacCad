# From a photograph to a fitted part

[MacCad](../README.md) · [Galileo Ground Glass](../Examples/collections/products.md#359-galileo-ground-glass) · [MCP walkthrough](mcp.md#trace-and-verify-a-photograph)

Make a replacement plate, a fitted sleeve or a pocket for an existing object. **File → Photo References…** keeps the source, its scale and the dimensions you measured together in your MacCad document.

[![Galileo’s folding hood and removable focusing screen](../Examples/screenshots/359-galileo.webp)](../Examples/collections/products.md#359-galileo-ground-glass)

## Try Galileo in two minutes

1. Open **Help → Example Gallery**, search for **Galileo Ground Glass** and open a copy. Choose **File → Photo References…** and select the **Adapter plate** silhouette.
2. Choose **Trace → Find Contours**. Look for a 96 × 76 mm rounded plate, a 56 × 44 mm aperture and four circles. The image fit gives about 4.02 mm on holes designed at 4 mm. Check a real bore with a gauge before choosing a drill.
3. Keep all six contours. In **Verify** choose **Adapter plate** and click **Compare**. Expect about 99.97% overlap on this synthetic image. Inspect the [outline overlay](../Examples/screenshots/359-overlay.png) and the [full-size PDF](../Examples/drawings/359-template.pdf).
4. In **Measure**, find **Mount pitch**. The photographic estimate and the design reading agree at 80 mm. Record another reading under the same name using **Caliper**, 81 mm and ±0.05 mm to see a conflict. Remove the test reading using its trash button.

![The Verify panel with the adapter plate over the source silhouette](screenshots/galileo-verify.png)

Both Galileo images are synthetic. They demonstrate calibration and projection against known dimensions. A physical camera still needs measurements of its mounting interface, retaining hardware and focus plane.

## Calibrate your own image

Place a ruler or rectangular target in the same plane as the part. Leave a contrasting border around every edge. Aim squarely at the surface and keep reflections and shadows off the background. In a new document, choose **File → Photo References… → Add Photo…**. Select a PNG, JPEG or HEIC file.

| In Calibrate | What to do |
| --- | --- |
| Plane | Choose XY for a plan view, XZ for a front view or YZ for a side view. The first letter runs right and the second runs up. |
| Two pins | Pick the ends of a known span, going in the positive horizontal direction. Enter the length in millimeters. This also corrects rotation. |
| Four corners | Pick the corners of a known rectangle clockwise from the upper left. Enter its width and height. MacCad rectifies perspective on that plane. |
| Full Image | Use the image edges as the pins if you know the exact physical extent of the entire image. |
| First pin | Enter the world coordinates of pin 1. For a centered 120 × 96 mm XY image at Z = 0, enter **−60, 48, 0**. |
| Opacity | Choose how strongly the photo appears behind a coplanar sketch. A four-corner underlay shows the calibrated rectangle. |

Click **Save Reference**. Zoom in for precise picks. If a perspective pick falls beyond the calibrated plane, move the pin closer to the part or retake the photo more squarely. Placing another pin after a complete set starts a new set. The photo travels with the document. Its stored pixel dimensions can differ from those of the original phone image. MacCad reads single images up to 40 MiB and 64 megapixels, orients them and limits the longest side to 4,096 pixels. Each stored image must fit in 5 MiB, with up to 12 images totaling 16 MiB per document.

## Trace and build

In **Trace**, choose dark or light foreground. Click two opposite corners to restrict the search, leaving space around the object. **Find Contours** finds closed boundaries and openings. A contour cut by the crop edge is skipped. For a busy image, raise minimum area, try a manual threshold or crop more tightly. The detector samples up to 1,600 pixels on the long side of the search area and fits up to 64 large candidates.

Click a cyan edge or use its checkbox. Check the size and fitting error. Fit tolerance controls simplification and shape recognition. **Fit smooth curves** permits cubic segments along freeform profiles. Circles and rectangles become dimensioned sketch geometry. Free outlines keep connected endpoints. Use the assembly root when a component has a nonidentity placement.

| Create | Selection and result |
| --- | --- |
| Sketch | Keep the selected curves as editable sketch geometry. |
| Plate | Select one exterior and its openings. Clearance expands only the exterior. |
| Ring | Select one opening. Clearance expands the opening, then wall thickness sets the outer rim. |
| Fitted case | Select one outline. Build a cavity with a matching wall and a floor beneath it. |
| Pocket | Select one outline. Recess it in a rectangular blank with a border and floor. |
| Adapter | Select the exterior and openings. Wall expands the perimeter and clearance expands the openings. |

**Check** evaluates the proposed features without saving them. **Create** adds the sketch and any extrusion or cut as one undo step. Depth sets the plate or ring thickness, or the cavity depth above the floor. Offsets are per side. For a simple test, select only Galileo’s aperture, choose **Ring**, set clearance to **0.25 mm**, wall to **2 mm** and depth to **3 mm**. Check, create, then close the panel and isolate the new body. The nominal 56 × 44 mm opening grows to about 56.5 × 44.5 mm. Undo after inspecting it.

A traced sketch is an editable snapshot. Changing photo calibration recalculates photo readings. Existing CAD features retain their dimensions until you edit or retrace them. To drive sketches or features with a calibrated length, [link the reading to a parameter in Scan Studio](scan-studio.md#keep-measurements-connected) and preview the updates after recalibrating.

## Register orthogonal views

Save two or three calibrated views of the same object on different planes. In **3D points**, mark one landmark in each view. If a shared datum is displaced, open **Align current pin to world (mm)** and move the reference to the known position before collecting the path. One shared point adjusts translation. Each photo still needs its own scale and orientation.

For Galileo, use the [XY view](../Examples/references/359-galileo-plate.png) and [XZ section](../Examples/references/359-galileo-section.png) at Y = 30 mm. Match the inner wall of the upper-left bore with its lower edge in section. Choose **Add 3D Point**. Repeat for its upper edge, then for the upper and lower edges of the right bore’s inner wall. The open path should rise 2.5 mm, cross 76 mm and descend 2.5 mm. Use **Check → Create 3D Sketch** to keep the result.

Repeated coordinates are averaged. The largest residual measures how far the reconstructed point projects from the marks. If it is too large, recheck the pins and plane choices. **Allowed error** applies to every point already in the path. Lowering it can block creation until you correct the affected points. The calculation assumes orthogonal views. It cannot recover hidden surfaces or correct parallax from objects at different depths in a perspective photograph.

## Check a fit

Use the same dimension name to compare photo, known and caliper readings. Give each photo measurement positive uncertainty in millimeters. When all ranges intersect, MacCad prefers caliper, then known, then photo readings. A conflict leaves the group without a preferred reading. Remove linked photo readings before deleting their reference.

In **Verify**, compare the selected traced profiles against a visible body or the union of visible bodies. Hide or isolate parts before comparing to exclude them from the template. Compare again after changing visibility. Cyan shows the trace. Projected model edges are green within the selected tolerance and orange beyond it. Pink shading marks extra material on the model. Blue shading marks material missing from the model. Overlap is the shared area divided by the combined area. Maximum and RMS edge differences sample both directions on a physical grid, including through openings. Small gaps can disappear at the grid spacing. Hidden depths and blind pockets require a section or direct measurement.

To see both colors, use a copy of Galileo. Change the XY reference’s first pin X coordinate from −60 to −58 mm, save the reference and find contours again. Compare **Adapter plate**. Expect about 89.27% overlap and a 2 mm shift. Close the panel and undo to restore calibration.

![A 2 mm reference shift highlights the opposite edges of the plate, aperture and bores](screenshots/galileo-offset.png)

**Overlay…** saves the annotated PNG. **1:1 PDF…** prints the projected body outline on up to 48 A4 sheets with 10 mm overlap. Select actual size, turn off fit-to-page scaling and verify the 50 mm bar before joining tiles at their registration marks. Use the [dimensioned shop drawing](../Examples/drawings/359-plate.pdf) for design dimensions.
