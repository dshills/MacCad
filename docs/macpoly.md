# Sculpt the grip of Argento II

![Argento II, a rangefinder-style mirrorless camera with a curved leather grip and removable 50 mm lens](../Examples/screenshots/358-argento-ii.webp)

Explore the [numbered dials](../Examples/screenshots/358-dials.webp) and [50 mm prime](../Examples/screenshots/358-fifty.webp) on this 793-part camera. Give the [Argento II](../Examples/collections/products.md#358-argento-ii) palm rest a little more depth, try a teal magnesium deck and watch the screen tilt. Keep the lens mount, controls and panel edges exactly where they belong.

[Watch the 56-second walkthrough](../Examples/videos/358-argento-ii.mp4) to see the grip, finish and shade changes in both apps.

You can open and edit Argento II in **MacCad 0.54.0** alone. To sculpt the grip across apps, install MacPoly separately and check for **File → MacCad Live Link…**. This walkthrough was tested with MacPoly 9.6.0. The two apps share a local file. You can keep working in MacCad while the MacPoly panel watches for updates.

## Connect the camera

1. In MacCad, open **Help → Example Gallery**, search for **358** and open a copy of **Argento II**.
2. Choose **File → MacPoly Live Link**. Select **Palm rest** under **Sculpt access** and enable **Include saved motion**. Leaving **Protect all geometry** selected allows finish changes only.
3. Click **Create Link**. Save `Argento II.cadlink` beside the document. Click **Done** to return to modeling. Keep the document open.
4. In MacPoly, start with an empty scene. Choose **File → MacCad Live Link** and select the link. Turn on **Watch for new revisions** and keep the panel open for automatic refresh.
5. Choose **Play Motion** to see the rear monitor swing out. Pause at two seconds. The glass is now at 90° to the camera back.

![The rear screen and its hinge](../Examples/screenshots/358-monitor.webp)

## Try a new shape

1. In MacPoly, select **Palm rest**, set the sculpt offset to **1.5 mm** and click **Apply Sculpt**. The center rises smoothly. A zero offset restores the original. For an asymmetric grip, switch to **Four corners**. Try 0.5 and 1 mm at the bottom, 2 and 2.5 mm at the top. These values blend smoothly toward the center and fade to zero at the rim.
2. Choose **Magnesium deck**. Try a teal color with **0.67 metallic** and **0.32 roughness**. Click **Apply Finish**.
3. Back in MacCad, change the `shade_depth` parameter from **2.4 to 8.4 mm**. The lens shade extends 6 mm. Watch the scene update in MacPoly, retaining both the grip and the finish. If watching is off, use **Refresh**.
4. In MacPoly, choose **Save Return for Review**. Use a new filename ending in `.cadreturn`.
5. In MacCad, reopen **File → MacPoly Live Link**, choose **Review Return**, then select that file. Compare **Current** and **Proposed**. Check the error readout before choosing **Apply Changes**. You can discard the review or undo both edits together.
6. Save the MacCad copy. After the next refresh the new solid becomes the baseline in MacPoly. The offset goes back to zero because the extra depth is now part of the CAD surface.

![MacCad compares the proposed teal deck and grip with the original](screenshots/live-link-review.png)

The preview shows the uniform 1.5 mm lift. With the four-corner settings above, the largest change was 1.58 mm across 445 sampled points. Recall [Grip profile](../Examples/screenshots/358-grip-profile.webp) before and after applying the edit to see the change against the original 8 mm curve. Switch to [Palm rest](../Examples/screenshots/358-palm-rest.webp) to check that the edges stayed in place.

## What stays editable

MacCad sends visible bodies in their assembled positions. Each body keeps its ID across ordinary parameter edits. The clip samples the saved motor or compound mechanism. An animation in the viewer does not change the CAD rest pose.

MacPoly can return one finish per body. The apps share sRGB color, metallic response, roughness and opacity. MacCad stores a custom finish with 8-bit color channels and a minimum roughness and opacity of 0.01. Applying it replaces the body preset. Per-face finishes, procedural grain, decals, textures, lighting and camera rigs stay in their own apps.

For sculpting, select one independent, curved, untrimmed bicubic Surface with a constant depth and no drives, cage or offsets. The grip uses four editable interior height controls. The twelve controls along the rim stay fixed. The back follows the front to preserve axial depth. Direct changes to the back, sides or other parts are rejected. A displacement can reach 5 mm along the panel normal.

Maximum and root mean square error compare the reconstructed surface with the returned front samples in millimeters. The default maximum is 0.25 mm. A successful fit checks the rebuild and those samples. Run [Engineering Review](engineering-review.md) to check nearby clearances.

![MacPoly path-traced view with the teal deck](screenshots/argento-ii-macpoly.png)

The MacPoly render above uses the four-corner grip, the teal deck and the original 2.4 mm shade. To get this angle in a fresh linked scene, choose **Studio Preview → Landscape** in MacPoly. Try **Side View** to compare lens depths. If you reopen the staged scene, use **Render Preview** to keep its lighting. To reproduce both renders, run [the two-server exercise](mcp.md#link-argento-ii-to-macpoly) with the evidence option.

## Continue tomorrow

Save each document in its own app. Reopen the same MacCad design, choose the sculpt access and motion settings you want this time and click **Resume Link**. Select the original link file. MacCad checks its document ID and publishes a fresh revision. In the saved MacPoly project, choose that snapshot again and refresh. If you only want to view the CAD geometry, leave all sculpt access off.

## Recover an interrupted edit

- **The model has changed.** Refresh in MacPoly, check the edits against the new geometry and save a fresh return. A return belongs to exactly one published revision.
- **The sculpt no longer fits.** Preserve a copy of the artistic scene. Resolve the changed topology or reset the local adjustment before refreshing. MacCad will not guess a new attachment.
- **The link file was replaced.** Disconnect and choose a new file. Avoid sharing one destination between two documents.
- **You want to stop sharing.** Choose **Disconnect** or close the MacCad document. The files remain on disk. Share them only with people who should see the geometry.

[Run the same exercise through two MCP servers](mcp.md#link-argento-ii-to-macpoly) · [Gallery](../Examples/README.md) · [User’s guide](user-guide.md)
