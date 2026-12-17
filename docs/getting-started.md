# Getting started with MacCad

[MacCad README](../README.md) · [User’s guide](user-guide.md) · [Visual tour](whats-new.md) · [Adaptive workspace](#navigate-the-adaptive-workspace) · [Example gallery](../Examples/README.md)

## Install MacCad

1. On an Apple Silicon Mac with macOS 15 or later, [download MacCad.zip](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip). The app is signed and notarized. The [release page](https://github.com/dshills/MacCad/releases/latest) includes checksums and release notes.
2. Double-click the ZIP in Finder and drag **MacCad.app** to **Applications**. Open it from there. To keep it in the Dock, Control-click its running icon and choose **Options → Keep in Dock**.
3. For a guided first part, choose **Help → Start MacCad Tutorial**. For a ready-made design, follow the example below. You can also start with a [plate or box template](#start-from-a-part-template).

## Open an example

Start with **Almach Twin Helix**. One dimension changes the silhouette of both windings. The copper and silver tubes keep the same bore and height as they flare outward.

| 32 mm crown | 108 mm crown |
| --- | --- |
| ![Copper and silver tubes taper inward around a central spindle](../Examples/screenshots/163-almach.webp) | ![The same tubes flare outward above the blue base](../Examples/screenshots/163-almach-flared.webp) |

The example models come separately. From [Releases](https://github.com/dshills/MacCad/releases), download the source ZIP for the version shown in **MacCad → About MacCad**. Unzip it and open **Examples**. If you have the checkout, use its **Examples** folder. The [0.19.0 project ZIP](https://github.com/dshills/MacCad/archive/refs/tags/v0.19.0.zip) includes 274 examples. [Lighten Maranello’s rear wing](user-guide.md#lighten-maranellos-rear-wing) or [trim a blade on Lesmo](solid-modeling.md#trim-a-blade-at-an-intersection). [Tune Ascari’s suspension](user-guide.md#tune-ascaris-steering), [route Bellini’s copper pipes](../Examples/README.md#258-bellini-espresso-machine) or [reshape Imola’s wing](user-guide.md#reshape-a-racing-wing).

1. In Finder, select **163 Almach Twin Helix.maccad** and press **⌘D**. Keep the whole package together. In MacCad, choose **File → Open** and select the duplicate.
2. Choose **Model → Parameters…**. Set `crown` to **80 mm** and choose **Preview**. The tubes now wind around a cylinder. Choose **Apply**.
3. Repeat with **108 mm**. Compare the shape with the image on the right. [See how the tube length changes](whats-new.md#wind-a-spring-or-tube).
4. Press **⌘Z** to return to the cylinder, or **⌘S** to keep the current shape in your copy. The original model remains available for another run.

**Run a machine.** Open a copy of **247 Regent Automatic.maccad**, recall **Regent** in **Saved Views** and choose **Motion → Play Drive**. Watch the turret turn one station and the counter advance. [Try a smaller motor](assembly-motion.md#run-regent) and see why the machine stalls.

**Check an assembly.** Open a duplicate of [230 Janus](../Examples/README.md#230-janus-captive-slide) and choose [Model → Design Checks…](assembly-motion.md#review-design-checks). Select **Withdraw slide** to see how the key, pin and slide come out. To start with a supplier’s file, open [Proxima STEP](../Examples/exchange/231-proxima.step) using **File → Open STEP…** and follow [Recover Turning](solid-modeling.md#recover-a-turned-part-from-step).

If Finder shows a folder containing `manifest.json`, open the enclosing `.maccad` package from MacCad. If an older app rejects a newer feature, use the [matching release](https://github.com/dshills/MacCad/releases) or [build the same revision](development.md#build-and-test). Keep a copy before saving changes for use with older versions.

### Light the twin helix

Choose **Studio** in the title bar or **Views → Photo Studio** in the Solid toolbar, then **Preset → Showcase**. Rotate the light and watch the bright bands travel along the windings. Try an angle where the highlights separate the two tubes as they cross.

Use **Saved Views** to keep the composition. Choose **File → Export Viewport PNG…** to share the image. [Explore Photo Studio lighting and materials](inspection-and-exchange.md#photo-studio)

## Navigate the adaptive workspace

Open a copy of [Monarch Open Drive](../Examples/README.md#209-monarch-open-drive). Use the navigator on the left to find the chuck, then follow the carriage through a complete stroke.

![Monarch with the three jaw chuck selected in the navigator and Isolate, Zoom To and Measure beside the chuck](screenshots/workspace-monarch.png)

1. In **Assembly**, select **Three jaw chuck**. Its edges light up in the model. Click **Zoom To** to frame the chuck without hiding nearby parts. Click **Isolate** to hide everything else, then **Exit Isolation** to return. Press **⌘0** to fit the whole lathe.
2. Expand the chuck to see its solids. Use **Bodies** to select individual solids across the model or **History** to find the operations that made them. Press **⌘F** to filter the list. **⌘K** searches for commands.
3. Click **Play Drive**, choose **Power feed** at the upper left and watch the carriage travel **24 mm**. Click **Done** to restore the assembled pose. [Try slow motion or export a movie](assembly-motion.md#run-a-motor-drive).

The title bar keeps the four main destinations together. In 0.7.0, use the **Views** menu in the Solid toolbar for inspection, Studio and drawings.

| Choose | Try it |
| --- | --- |
| **Model** | Return to the assembled, shaded model. Use **Sketch** to pick a plane or **Modify** to change a solid. |
| **Inspect** | Choose **Measure** or combine [Section and Blueprint](inspection-and-exchange.md#blueprint-and-section) to see inside a part. |
| **Studio** | [Position the lights](inspection-and-exchange.md#photo-studio) and save the camera and lighting together. |
| **Drawing** | Open a [shop drawing](shop-drawings.md#create-a-shop-drawing), an exploded assembly drawing or a parts list. |

**Where did the inspector go?** Select a body or feature. Wide windows show its details on the right. MacCad puts them below the navigator in narrow windows. Active editors take priority.

### Find a part in a compact window

Open [Saros Crank](../Examples/README.md#215-saros-crank) and narrow the window. Recall **Swing plane** to look straight down the crankshaft.

![Saros Crank in a 790-point window with Handle foot outlined and the current selection unchanged](screenshots/workspace-compact-search.png)

1. Press **⌘F** to reveal the navigator and type `handle`. Use **↑** and **↓** to move the outline through the matching parts. Press **↓** twice from the search field to highlight **Handle foot**. The model selection stays put until you press **Return**.
2. **Inspector** opens on the left. Switch back to **Navigator** to resume the same search or click the clear button in the search field. **⌃⌘S** hides or restores the navigator.
3. Choose **Move Joint** in the toolbar to turn the crank. **Motion** gives you the other playback options. **Views** holds saved cameras and projection controls.

**No Assembly tab?** It appears for models with named components. A model like [Denebola](solid-modeling.md#make-a-spoked-gear) opens with **Bodies** and **History**. For an imported STEP assembly, look for **By Assembly** in **Bodies**.

## Choose tabs and a theme

Open **MacCad → Settings…** (⌘,). **Workspace** controls how models open. **Appearance** controls the theme. MacCad remembers both choices across launches. **Restore Defaults** returns to **Follow macOS preferences** and **System**.

![The Appearance and Workspace settings show three opening modes and ten previews of the same flange in different themes.](screenshots/workspace-themes.png)

### Work with multiple models

Drag the divider to adjust the navigator or Photo Studio sidebar. On wider windows, extra space goes to the model. The Parameters, Product Configurations and Manufacturing Checks editors can use more room for their fields.

When you quit, MacCad remembers the front model window’s size and position for the first window next time. Closing the last window saves its position too. If you disconnect a display, MacCad fits the window onto an available screen.

Under **Workspace**, choose one default for models you create or open.

- **Open in a new tab** keeps models together in one window.
- **Open in a separate window** lets you arrange models side by side or on different displays.
- **Follow macOS preferences** uses your Mac’s tab setting. The text below this choice shows the current system preference.

Changing the default leaves existing windows in place. To bring them together now, click **Merge Open Windows into Tabs**. This one-time action keeps your default and each model’s feature history, camera, selection and unsaved changes.

| To do this | Use |
| --- | --- |
| Create a blank model using your preference | **File → New** (⌘N) |
| Open a blank tab or a separate window just this time | **File → New Tab** (⌘T) or **File → New Window** (⇧⌘N) |
| Switch to the next or previous tab | Control-Tab or Control-Shift-Tab |
| Compare two models side by side | **Window → Move Tab to New Window**, then arrange the windows |
| Bring separate models together | **Window → Merge All Windows** |

Try **File → New from Template → Mounting Plate**, then **File → New Tab**. Switch back to the plate with Control-Tab. Press ⌘W to close the active tab.

### Preview a theme

Select a thumbnail to apply its colors immediately to open workspaces. Try **Titanium** for amber dimensions on charcoal, **Parchment** for warm paper, or **High Contrast** for yellow highlights on black. The picker also offers **Graphite**, **Midnight**, **Carbon**, **Blueprint**, **Nord**, **Copper** and **Alabaster**. Choose **System** to follow macOS, or fix the appearance to **Light** or **Dark**.

The **Blueprint** palette changes workspace colors. To inspect a model in the actual Blueprint view, use **Views → Blueprint**. Workspace themes leave saved material finishes, Studio lighting, drawing sheets and exported images unchanged.

## Compare and restore designs

**Try two keys in one slide.** Save the original [Janus](../Examples/README.md#230-janus-captive-slide) as a snapshot, change `key_width` to 14.4 mm, select the original, enable **Branch from selection** and save the wider key with a reason. Undo the edit. Select the wider key to see the changed solid and the withdrawal warning.

![Janus geometry and withdrawal check](../Examples/screenshots/230-janus-branches.webp)

Choose **Preview Branch Merge** to combine independent edits since the parent. The receiving model keeps its requirements and locks. The wider key fails the saved withdrawal check. Repeat at 14.3 mm to get a passing preview. Overlapping edits to one feature require a decision. Restore a copy to resolve them or bring over just a compatible parameter. [Replay the same exercise through MCP](mcp.md#replay-and-merge-a-branch).

To record an alternative, select the baseline in **Design History**, enter a name and design decision, then enable **Branch from selection**. **Save Branch** captures your current design and records the selected snapshot as its parent. To reuse just a few dimensions, choose the source snapshot, open **Recover dimensions**, select up to 16 changed formulas and choose **Preview Merge**. Review the result before applying. Locked, linked and incompatible parameters stay out of this menu. Use **Restore as Copy** to work on the entire alternative independently.

Use **File → Design History…** to keep a version you can return to after saving, closing or changing the model. Try a shorter throw on [Mirzam Slotted Crank](../Examples/README.md#224-mirzam-slotted-crank) and keep both designs.

1. Open a disposable copy of Mirzam. Finish any active edit. Choose **File → Design History…**, enter **Long throw** and click **Save Snapshot**, then **Done**.
2. Choose **Model → Move Joint → Crank throw**. Set **U** to **−14 mm** and choose **Apply**. Save the working copy and reopen it.
3. Return to **Design History** and select **Long throw**. The left image shows the snapshot. The right shows the current design. Both use the same framing and lighting. Select **Split** and drag the divider across the slot. Eight bodies moved 28 mm toward the pivot. Total volume stayed the same.
4. Choose **Restore as Copy**. The new untitled design has the original **14 mm** throw and its own document ID. Save it under another name. The open working copy keeps its **−14 mm** setting and its history.

[![MacCad Design History comparing the grip position and listing eight bodies that moved 28 mm](../Examples/screenshots/224-mirzam-history.webp)](../Examples/screenshots/224-mirzam-history.webp)

**What gets saved?** A snapshot captures the editable model at that moment, including applied edits you have yet to save, imported solids, configurations, joints, saved views and drawing settings. Snapshot names can repeat. The list shows the revision and capture time. Capturing leaves the document’s save state and Undo history alone.

**Where does it live?** MacCad keeps each complete snapshot in its local Application Support folder under `MacCad/DesignHistory-v1`, keyed by document ID. Renaming a file or copying it in Finder preserves that ID and shares the history on this Mac. **Save a Copy** and **Restore as Copy** create independent IDs. Save an untitled source before closing it so you can reopen its history. Moving the model to another Mac leaves the snapshots behind. **Delete…** permanently removes the selected snapshot after confirmation.

**How to read the comparison.** Images use visible solids. The body list and summed volume include hidden solids. MacCad matches body IDs and compares assembled display meshes, volume and body settings. A changed tessellation can appear as a shape change. For a manufacturing decision, [measure the geometry](inspection-and-exchange.md#measure-and-check-interference) and review any rebuild warnings. Use the [snapshot tools over MCP](mcp.md#compare-and-restore-design-snapshots) to retrieve the same report and both images.

## Start a named part

On a blank model, choose **Start Named Part…** in the inspector. You can also use the workspace **Model** menu or Command Search. Enter a name, choose **Choose Plane**, then pick **Top (XY)**, **Front (XZ)**, **Side (YZ)**, or a supported planar face in the viewport. The plane choice creates the component and opens its **Sketch 1**. Cancel at the plane picker to leave the project as it was. After leaving the sketch, one document **Undo** removes the initial component and empty sketch together when that creation is the most recent edit.

Draw a closed outline and choose **Finish Sketch**. Check the extrusion preview, enter its depth, and choose **Apply**. The solid belongs to the named component. Starting on another component's face keeps the face link and makes a separate solid. The link follows edits to the support face and its component's saved placement. For a body posed by an assembly relationship, choose a datum or pick a face at its authored position.

## Start from a part template

Choose **File → New from Template** and select a starting part. Each template opens in a new unsaved document with editable sketches and solid features. **File → New** opens a blank part.

| Template | Starting dimensions | Parameters |
| --- | --- | --- |
| Parametric Box | Centered 80 × 50 mm base, extruded 20 mm | `width`, `height`, `depth` |
| Mounting Plate | Centered 80 × 50 × 5 mm plate with four Ø3.2 mm through holes, 10 mm from the adjoining edges | `plate_width`, `plate_height`, `plate_thickness`, `hole_diameter`, `hole_offset_x`, `hole_offset_y` |
| [Stepped Shaft](solid-modeling.md#start-a-stepped-shaft-or-bearing-cartridge) | Ø40 mm journal, 16 mm bore and a tapered nose | `journal_diameter`, `journal_length`, `bore_diameter`, `taper_length` |
| [Bearing Cartridge](solid-modeling.md#start-a-stepped-shaft-or-bearing-cartridge) | Shaft with two races, 16 rollers and a 240° housing | `journal_diameter`, `roller_diameter`, `seat_clearance`, `running_gap`, `coverage` |
| [Shaft Hardware](solid-modeling.md#fit-a-seal-retaining-ring-and-locknut) | Shaft with a lip seal, retaining ring and locknut blank | `drive_length`, `ring_gap`, `slot_width`, `seal_clearance` |
| [Change Gear Train](solid-modeling.md#drive-a-change-gear-train) | Three spur gears with timing marks and a 2:1 reduction | `input_angle`, `gear_module`, `input_teeth`, `idler_teeth`, `output_teeth` |
| [Precision Shaft](solid-modeling.md#turn-a-precision-shaft) | Configurable taper, Ø40 mm bearing seat, brass snap ring, runout and external thread | `taper_ratio`, `seat_length`, `groove_depth`, `runout_width`, `thread_pitch` |
| [Straight Knurl](solid-modeling.md#make-a-knurled-grip) | Bored brass grip with 48 axial grooves | `flutes`, `grip_length`, `knurl_height` |
| [Diamond Knurl](solid-modeling.md#make-a-knurled-grip) | Steel grip with five interleaved rows of raised teeth | `flank_draft`, `root_diameter`, `grip_length` |

Open **Model → Parameters…**, enter the dimensions, then choose **Preview** and **Apply**. On the mounting plate, the centers follow the outline and offsets, and the Hole feature drills through the current thickness. For example, set `plate_width` to `100 mm` and `hole_offset_x` to `15 mm` to move the two columns to X = ±35 mm. Use **File → Save** to keep the editable `.maccad` part.

## Start the visual tutorial

Choose **Help → Start MacCad Tutorial**. MacCad opens a new practice document with an illustrated guide above the live workspace. Follow the steps using the regular tools or use the guide’s action buttons to create the sketch, extrude the plate, and inspect the opening in Blueprint and Section. **Exit Tutorial** hides the guide and leaves the document open. Use **File → Save** to keep the practice part.

## Build an editable bracket

![Illustration of a bracket passing from a pencil sketch to an editable CAD model](illustrations/bracket-handoff.png)

1. Open the **Sketch** menu and choose **New Sketch on XY**. In 0.7.0, select XY beside **New Sketch** and click that button. In **Precision tools**, add a 60 × 40 mm dimensioned rectangle and a 10 mm **Centered Circle**. This creates a construction diagonal and constrains the hole center to its midpoint. Finish the sketch.
2. Choose **Extrude**, preview 8 mm, and apply. The inspector should show one solid and approximately 18,571.681 mm³.
3. Select the sketch in **History** and choose **Edit Feature**. Click the width dimension on the sketch or edit it under **Driving dimensions**. Set it to 65 mm and apply the dimension. Finish the sketch. The viewport updates and the volume becomes approximately 20,171.681 mm³. Undo and redo switch between the committed widths.
4. Use **File → Save** and reopen the `.maccad` package. The reopened file still has an editable, dimensioned sketch and the original body identity. If an upstream change removes a selected fillet edge, the inspector offers **Keep Edit** or **Cancel Change** and lets you replace the reference explicitly.

![Fully constrained bracket sketch with a centered circle, dimension annotations, and editable driving dimensions](screenshots/driving-sketch.jpg)

## Try a finished design

Choose a project from the [example gallery by task](../Examples/README.md#find-an-example-by-task) and [open a copy](#open-an-example). Each exercise includes a result you can check.

- **Make a change you can measure.** Open [Polaris](../Examples/README.md#124-polaris-sensor-dome). In **Model → Parameters…**, change `skin` from **2 to 5 mm**, then **Preview → Apply**. Open **Views → Section** at **Y = 0 mm**. The inside diameter falls from 68 to 62 mm while the outside stays at 72 mm.
- **Explore without editing.** Open [Alcyone](../Examples/README.md#aim-the-camera-on-alcyone) and recall **Low three-quarter** and **Underside** from **Saved Views**. Both show the same twelve ducts from different angles.

Continue with the [visual tour](whats-new.md), [sketching](sketching.md), [solid modeling](solid-modeling.md), or [inspection and file exchange](inspection-and-exchange.md).
