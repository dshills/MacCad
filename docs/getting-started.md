# Getting started with MacCad

[MacCad README](../README.md)

## Build an editable bracket

1. Choose the XY datum and click **New Sketch** beside the datum picker. In **Precision tools**, add a 60 × 40 mm dimensioned rectangle and a 10 mm **Centered Circle**. This creates a construction diagonal and constrains the hole center to its midpoint. Finish the sketch.
2. Choose **Extrude**, preview 8 mm, and apply. The inspector should show one solid and approximately 18,571.681 mm³.
3. Select the sketch in the feature navigator and choose **Edit Feature**. Click the width dimension on the sketch or edit it under **Driving dimensions**. Set it to 65 mm and apply the dimension. Finish the sketch. The viewport updates and the volume becomes approximately 20,171.681 mm³. Undo and redo switch between the committed widths.
4. Use **File → Save** and reopen the `.maccad` package. The reopened file still has an editable, dimensioned sketch and the original body identity. If an upstream change removes a selected fillet edge, the inspector offers **Keep Edit** or **Cancel Change** and lets you replace the reference explicitly.

![Fully constrained bracket sketch with a centered circle, dimension annotations, and editable driving dimensions](screenshots/driving-sketch.jpg)

Continue with [sketching](sketching.md), [solid modeling](solid-modeling.md), or [inspection and file exchange](inspection-and-exchange.md).
