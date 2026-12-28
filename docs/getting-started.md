# Getting started with MacCad

[MacCad README](../README.md) · [User’s guide](user-guide.md) · [Visual tour](whats-new.md) · [Adaptive workspace](#navigate-the-adaptive-workspace) · [Example gallery](../Examples/README.md)

## Install MacCad

1. On an Apple Silicon Mac with macOS 15 or later, [download MacCad.zip](https://github.com/dshills/MacCad/releases/latest/download/MacCad.zip). The app is signed and notarized. The [release page](https://github.com/dshills/MacCad/releases/latest) includes checksums and release notes.
2. Double-click the ZIP in Finder and drag **MacCad.app** to **Applications**. Open it from there. To keep it in the Dock, Control-click its running icon and choose **Options → Keep in Dock**.
3. For a guided first part, choose **Help → Start MacCad Tutorial**. For a ready-made design, follow the example below. You can also start with a [plate or box template](#start-from-a-part-template).

**Installing a local release?** Use the supplied MacCad.zip in place of the public download. Save your work and quit MacCad before replacing the app in **Applications**. Open that copy and compare **MacCad → About MacCad** with the version you downloaded. If the Dock opens another copy, remove that icon and keep the running one.

Choose **Help → Example Gallery**, search for **296** and open [Argento](argento.md). Recall **Signature** in Saved Views, return to **Model** and choose **View → Model Lighting → Realism**. On supported hardware, let the image settle after you orbit. The raised strokes and stitches are individual solids. [Try the other finishes](argento-studio.md).

## Explore at your own pace

Open **Help → Welcome to MacCad**. A new installation offers this window once on an ordinary launch. Press **Esc**, click **Done** or choose **Start Designing** to go straight to your work. Turn on **Show on launch** if you want to see it again at startup.

[![MacCad welcome window offering a tour, a first part or an example alongside the Maranello formula car](screenshots/learning-welcome.png)](screenshots/learning-welcome.png)

### Start a new design

Choose **File → New**. Select **Top (XY)** for a plate, **Front (XZ)** for a side profile or **Side (YZ)** for an end profile. Choose **Rectangle** and drag between opposite corners. Once you have geometry, the toolbar offers editing tools. Choose **Finish & Model** to preview the thickness of a closed profile. To save the sketch for later, choose **Finish Sketch**.

To explore an existing design, choose **Denebola → Open Copy**. Select the center wheel and choose **Edit Gear**. Change the number of spokes to 8 and inspect the preview. Cancel to leave the wheel as it was. **Browse All** opens the example gallery.

Choose **Blank Workspace** to go straight to the navigator and set the document units. **Find Command** (⌘K) searches tools, while the field below it searches your design. Use the arrow keys to browse commands, Return to run one and Esc to close.

[![MacCad start page with three sketch planes and an editable Denebola gear train](screenshots/design-start.png)](screenshots/design-start.png)

### Try a detour

1. Choose **Help → Guided Tours** and start **Make your first part**. Start a sketch, then try drawing a circle instead of a rectangle. A closed circle can become a disk.
2. Choose **Follow** to jump to extrusion, or open **Explore** and choose any step. **Return to step** takes you back without reversing the sketch. Try adding a smaller circle inside the first to make a ring.
3. Use the ordinary tools or the guide’s action button. **Next** advances after the requested change in the first lesson. **Skip** moves past an optional step. In the model tours, use **Next** when you have finished inspecting the result.
4. **Pause** collapses the guide. The **×** or **Esc** hides it and keeps your geometry. If you have a dialog open, finish that dialog first. Open **Help → Guided Tours → Resume** to rejoin the same open practice window. **Start Over** opens a fresh copy.

[![In the spindle cartridge lesson, opening Section early offers a detour to Measure the fit](screenshots/learning-exploration.png)](screenshots/learning-exploration.png)

In the spindle lesson, try opening **Section** before selecting a body. Choose **Follow · Measure the fit** to jump to the cutaway exercise. Choose **Return to step 1** to go back. Both actions leave the section plane in place.

MacCad remembers your step between launches. Save the design with **⌘S** to keep edits. After the practice window closes, resuming starts at the saved step on a new copy. The guide can offer earlier actions if the new copy needs them. It never replays your edits automatically.

[See all eight tours](screenshots/learning-tours.png)

| Tour | Try this |
| --- | --- |
| First part | Change a closed profile, extrude it and inspect the cut in Section. |
| Denebola | Set `arms` to 8 and inspect the meshing teeth. |
| Ascari | Cycle the suspension and compare the two dampers at +25 mm. |
| Regent | Scrub the feed drive and try a torque limit that stalls it. |
| Lesmo | Preview the other side of a trim on Blade 1. |
| Maranello | Compare wing spar displacement at 500 N and 1,000 N. |
| Imperial | Index the turret, try metallic reflections and export a Studio image. |
| Spindle | [Ask an MCP client](mcp.md#learn-with-maccad) to check the fit before and after a bolt-circle edit. |

### Find commands by task

In the **0.58 development build**, press **⌘K** or choose **Find Command**. Start typing a task or pick **Tools** in the navigator to browse one area. Picking an area filters commands and keeps the current camera and selection.

![Find Command showing the five studios and their menu locations](screenshots/command-center-studios.png)

| Area | Try it |
| --- | --- |
| Design | Find **Python** to open Script Studio, or **Concept Studio** to compare designs on [Galileo](galileo-mount.md). |
| Assemble | Choose a part in [Falco](../Examples/338%20Falco.maccad) and search for **Assembly Constraints**. |
| Analyze | Find **Field Fit** to go straight to the rim check. Try **Measure** after selecting two faces. |
| Manufacture | Use **Print Studio** for a gauge or **Shop Drawing** for a plate. |
| Present | Find **Photo Studio** for lighting or **iPhone AR** to inspect a model at scale. |

Select **All** to search across areas. Use **↑** and **↓** to choose an available command, **Return** to run it and **Esc** to dismiss. If a tool needs a different selection, read the condition on its row. During sketch editing the list stays on sketch tools. Finish the sketch to return to the other areas.

**Try the whole path.** Open **Help → Example Gallery → 385 Bronica Field Kit → Open copy in Script Studio**. Review the Python source and select **Preview**. Set **Clearance per side** to **0.50 mm**, review both parts and choose **Apply**. Close the sheet and search for **Field Fit**. Select **Use kit values**. Expect a proposal with a **0.50 mm** gap and a **10 mm** seat. The proposed dimensions come from the last applied recipe. Check any later manual edits separately.

Select **Test gauge** in the navigator. Under **Suggested**, open **Print Studio**. Verify **Test gauge only** before saving a plate. [Understand the fit check](field-fit.md) · [Plan the print](print-studio.md#print-just-the-gauge)

### Find help while you work

Press **F1** (or **fn F1** on a keyboard that controls brightness) for the current tool. The **?** buttons in inspectors also open illustrated instructions. Try [**Help → MacCad Help Center**](screenshots/learning-help.png) and search for *hollow out a solid* to find Shell, or *shortcuts* to see keyboard controls. The articles and images work offline.

Open [**Help → Example Gallery**](screenshots/example-collections.png). Choose a [collection](../Examples/README.md#browse-by-collection), level or feature, then choose a thumbnail. Try **Machine tools** and search for **metal lathe** to find Torricelli. Enter **#339** to go straight to its card. **Reset** clears the filters and keeps your search. **Teach Me** opens a tour where available or a short exercise beside the model. **Open a Copy** opens an untitled editable document. **Save Project…** creates a new folder with the model and its linked sources. Use this for assemblies such as Regent when you want to edit a source and refresh its parent.

## Open an example

Start with **Almach Twin Helix**. One dimension changes the silhouette of both windings. The copper and silver tubes keep the same bore and height as they flare outward.

| 32 mm crown | 108 mm crown |
| --- | --- |
| ![Copper and silver tubes taper inward around a central spindle](../Examples/screenshots/163-almach.webp) | ![The same tubes flare outward above the blue base](../Examples/screenshots/163-almach-flared.webp) |

Search for **Almach** in **Help → Example Gallery**. Earlier builds use the **Examples** folder in the matching [project archive](https://github.com/dshills/MacCad/releases).

1. Choose **Open a Copy**. With a downloaded example, duplicate **163 Almach Twin Helix.maccad** in Finder with **⌘D** and open the duplicate in MacCad.
2. Choose **Model → Parameters…**. Set `crown` to **80 mm** and choose **Preview**. The tubes now wind around a cylinder. Choose **Apply**.
3. Repeat with **108 mm**. Compare the shape with the image on the right. [See how the tube length changes](whats-new.md#wind-a-spring-or-tube).
4. Press **⌘Z** to return to the cylinder, or **⌘S** to keep the current shape in your copy. The original model remains available for another run.

**Run a machine.** Open a copy of **247 Regent Automatic.maccad**, recall **Regent** in **Saved Views** and choose **Motion → Play Drive**. Watch the turret turn one station and the counter advance. [Try a smaller motor](assembly-motion.md#run-regent) and see why the machine stalls.

**Check an assembly.** Open a duplicate of [230 Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) and choose [Model → Design Checks…](assembly-motion.md#review-design-checks). Select **Withdraw slide** to see how the key, pin and slide come out. To start with a supplier’s file, open [Proxima STEP](../Examples/exchange/231-proxima.step) using **File → Open STEP…** and follow [Recover Turning](solid-modeling.md#recover-a-turned-part-from-step).

If Finder shows a folder containing `manifest.json`, open the enclosing `.maccad` package from MacCad. If an older app rejects a newer feature, use the [matching release](https://github.com/dshills/MacCad/releases) or [build the same revision](development.md#build-and-test). Keep a copy before saving changes for use with older versions.

### Light the twin helix

Choose **Studio** in the title bar, then **Preset → Showcase** in the inspector. Rotate the light and watch the bright bands travel along the windings. Try an angle where the highlights separate the two tubes as they cross.

Use **Saved Views** to keep the composition. Choose **File → Export Viewport PNG…** to share the image. [Explore Photo Studio lighting and materials](inspection-and-exchange.md#photo-studio)

## Navigate the adaptive workspace

Open a copy of [Monarch Open Drive](../Examples/collections/lathe.md#209-monarch-open-drive). Use the navigator on the left to find the chuck, then follow the carriage through a complete stroke.

![Monarch with the three jaw chuck selected in the navigator and Isolate, Zoom To and Measure beside the chuck](screenshots/workspace-monarch.png)

1. In **Assembly**, select **Three jaw chuck**. A leader connects the chuck to its actions. Click **Zoom To** to frame the chuck without hiding nearby parts. Click **Isolate** to hide everything else, then **Exit Isolation** to return. Press **⌘0** to fit the whole lathe.
2. Expand the chuck to see its solids. Use **Bodies** to select individual solids across the model or **History** to find the operations that made them. Press **⌘F** to filter the list. **⌘K** searches for commands.
3. Click **Play Drive**, choose **Power feed** at the upper left and watch the carriage travel **24 mm**. Click **Done** to restore the assembled pose. [Try slow motion or export a movie](assembly-motion.md#run-a-motor-drive).

The title bar keeps four destinations together. The toolbar below it changes with the task. Finish or cancel a draft to see the modeling tools again.

| Choose | Try it |
| --- | --- |
| **Model** | Return to the assembled, shaded model. Use **Sketch** to pick a plane or **Modify** to change a solid. |
| **Inspect** | Choose **Measure** or combine [Section and Blueprint](inspection-and-exchange.md#blueprint-and-section) to see inside a part. |
| **Studio** | [Position the lights](inspection-and-exchange.md#photo-studio) and save the camera and lighting together. |
| **Drawing** | Open a [shop drawing](shop-drawings.md#create-a-shop-drawing), an exploded assembly drawing or a parts list. |

**Try a command before selecting anything.** Open **First Plate** in the gallery. Press **⌘K**, type `hole` and press **Return**. Click the plate where you want to drill, or choose **Top · +Z** in the list and press **Use Face**. Press **Esc** while picking to return to your previous selection. [Check the exit on the underside](solid-modeling.md#drill-a-hole-or-bolt-circle).

![The top face of First Plate highlighted before choosing Use Face](screenshots/workspace-pick-face.png)

**Where is the tool I need?** Open **Modify**. Use **Shape** for cuts and lofts, **Detail** for threads and fillets, **Move & Pattern** for copies, or **Mechanical Parts** for gears and screws. Below those are **Components**, **Assembly & Motion**, **Analysis** and **Manufacturing**. If you know the tool name, press **⌘K** and type it.

**Where did the inspector go?** Select a body or feature. Wide windows show its details on the right. In narrow windows, switch between **Navigator** and **Inspector** on the left. Active editors take priority.

### Find a part in a compact window

Open [Saros Crank](../Examples/collections/clocks.md#215-saros-crank) and narrow the window. Recall **Swing plane** to look straight down the crankshaft.

![Saros Crank in a 790-point window with Handle foot outlined and the current selection unchanged](screenshots/workspace-compact-search.png)

1. Press **⌘F** to reveal the navigator and type `handle`. Use **↑** and **↓** to move the outline through the matching parts. Press **↓** twice from the search field to highlight **Handle foot**. The model selection stays put until you press **Return**.
2. After you press **Return**, **Inspector** opens on the left. Switch back to **Navigator** to resume the same search or click the clear button in the search field. **⌃⌘S** hides or restores the navigator.
3. Choose **Move Joint** in the toolbar to turn the crank. **Motion** gives you the other playback options. **Views** holds saved cameras and projection controls.

**No Assembly tab?** It appears for models with named components. A model like [Denebola](solid-modeling.md#make-a-spoked-gear) opens with **Bodies** and **History**. For an imported STEP assembly, look for **By Assembly** in **Bodies**.

## Choose tabs and a theme

Open **MacCad → Settings…** (⌘,). **Workspace** controls how models open. **Appearance** controls the theme. MacCad remembers both choices across launches. **Restore Defaults** returns to **Follow macOS preferences** and **System**.

![The Appearance and Workspace settings show three opening modes and ten previews of the same flange in different themes.](screenshots/workspace-themes.png)

### Work with multiple models

Drag the divider to adjust the navigator or the Photo Studio inspector. On wider windows, extra space goes to the model. The Parameters, Product Configurations and Manufacturing Checks editors can use more room for their fields.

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

The **Blueprint** palette changes workspace colors. To inspect a model in the actual Blueprint view, use **Inspect → Blueprint**. Workspace themes leave saved material finishes, Studio lighting, drawing sheets and exported images unchanged.

## Compare and restore designs

**Try two keys in one slide.** Save the original [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) as a snapshot, change `key_width` to 14.4 mm, select the original, enable **Branch from selection** and save the wider key with a reason. Undo the edit. Select the wider key to see the changed solid and the withdrawal warning.

![Janus geometry and withdrawal check](../Examples/screenshots/230-janus-branches.webp)

Choose **Preview Branch Merge** to combine independent edits since the parent. The receiving model keeps its requirements and locks. The wider key fails the saved withdrawal check. Repeat at 14.3 mm to get a passing preview. Overlapping edits to one feature require a decision. Restore a copy to resolve them or bring over just a compatible parameter. [Replay the same exercise through MCP](mcp.md#replay-and-merge-a-branch).

To record an alternative, select the baseline in **Design History**, enter a name and design decision, then enable **Branch from selection**. **Save Branch** captures your current design and records the selected snapshot as its parent. To reuse just a few dimensions, choose the source snapshot, open **Recover dimensions**, select up to 16 changed formulas and choose **Preview Merge**. Review the result before applying. Locked, linked and incompatible parameters stay out of this menu. Use **Restore as Copy** to work on the entire alternative independently.

Use **File → Design History…** to keep a version you can return to after saving, closing or changing the model. Try a shorter throw on [Mirzam Slotted Crank](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank) and keep both designs.

1. Open a disposable copy of Mirzam. Finish any active edit. Choose **File → Design History…**, enter **Long throw** and click **Save Snapshot**, then **Done**.
2. Choose **Model → Move Joint → Crank throw**. Set **U** to **−14 mm** and choose **Apply**. Save the working copy and reopen it.
3. Return to **Design History** and select **Long throw**. The left image shows the snapshot. The right shows the current design. Both use the same framing and lighting. Select **Split** and drag the divider across the slot. Eight bodies moved 28 mm toward the pivot. Total volume stayed the same.
4. Choose **Restore as Copy**. The new untitled design has the original **14 mm** throw and its own document ID. Save it under another name. The open working copy keeps its **−14 mm** setting and its history.

[![MacCad Design History comparing the grip position and listing eight bodies that moved 28 mm](../Examples/screenshots/224-mirzam-history.webp)](../Examples/screenshots/224-mirzam-history.webp)

**What gets saved?** A snapshot captures the editable model at that moment, including applied edits you have yet to save, imported solids, configurations, joints, saved views and drawing settings. Snapshot names can repeat. The list shows the revision and capture time. Capturing leaves the document’s save state and Undo history alone.

**Where does it live?** MacCad keeps each complete snapshot in its local Application Support folder under `MacCad/DesignHistory-v1`, keyed by document ID. Renaming a file or copying it in Finder preserves that ID and shares the history on this Mac. **Save a Copy** and **Restore as Copy** create independent IDs. Save an untitled source before closing it so you can reopen its history. Moving the model to another Mac leaves the snapshots behind. **Delete…** permanently removes the selected snapshot after confirmation.

**How to read the comparison.** Images use visible solids. The body list and summed volume include hidden solids. MacCad matches body IDs and compares assembled display meshes, volume and body settings. A changed tessellation can appear as a shape change. For a manufacturing decision, [measure the geometry](inspection-and-exchange.md#measure-and-check-interference) and review any rebuild warnings. Use the [snapshot tools over MCP](mcp.md#compare-and-restore-design-snapshots) to retrieve the same report and both images.

## Start a named part

On a new document, choose **Start Named Part…** on the start page or in the blank workspace inspector. You can also use the workspace **Model** menu or Command Search. Enter a name, choose **Choose Plane**, then pick **Top (XY)**, **Front (XZ)**, **Side (YZ)**, or a supported planar face in the viewport. The plane choice creates the component and opens its **Sketch 1**. Cancel at the plane picker to leave the project as it was. After leaving the sketch, one document **Undo** removes the initial component and empty sketch together when that creation is the most recent edit.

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

1. Choose **Top (XY)** on the start page or **Sketch → New Sketch on XY** in the workspace. In **Precision tools**, add a 60 × 40 mm dimensioned rectangle and a 10 mm **Centered Circle**. This creates a construction diagonal and constrains the hole center to its midpoint. Finish the sketch.
2. Choose **Extrude**, preview 8 mm, and apply. The inspector should show one solid and approximately 18,571.681 mm³.
3. Select the sketch in **History** and choose **Edit Feature**. Click the width dimension on the sketch or edit it under **Driving dimensions**. Set it to 65 mm and apply the dimension. Finish the sketch. The viewport updates and the volume becomes approximately 20,171.681 mm³. Undo and redo switch between the committed widths.
4. Use **File → Save** and reopen the `.maccad` package. The reopened file still has an editable, dimensioned sketch and the original body identity. If an upstream change removes a selected fillet edge, the inspector offers **Keep Edit** or **Cancel Change** and lets you replace the reference explicitly.

To try a change without keeping it, edit the extrusion in **History** and preview **14 mm**. Enter **−2 mm** for the distance. The toolbar offers **Edit Distance**. The last good shape stays on screen, the depth handle disappears and **Apply** is unavailable. Choose **Edit Distance**, enter **12 mm** and wait for the handle to return. Choose **Cancel** to keep the original 8 mm bracket.

![Fully constrained bracket sketch with a centered circle, dimension annotations, and editable driving dimensions](screenshots/driving-sketch.jpg)

## Try a finished design

Choose a project from the [example gallery by task](../Examples/by-task.md#find-an-example-by-task) and [open a copy](#open-an-example). Each exercise includes a result you can check.

- **Make a change you can measure.** Open [Polaris](../Examples/collections/products.md#124-polaris-sensor-dome). In **Model → Parameters…**, change `skin` from **2 to 5 mm**, then **Preview → Apply**. Open **Inspect → Section** at **Y = 0 mm**. The inside diameter falls from 68 to 62 mm while the outside stays at 72 mm.
- **Explore without editing.** Open [Alcyone](../Examples/collections/flow.md#aim-the-camera-on-alcyone) and recall **Low three-quarter** and **Underside** from **Saved Views**. Both show the same twelve ducts from different angles.

Continue with the [visual tour](whats-new.md), [sketching](sketching.md), [solid modeling](solid-modeling.md), or [inspection and file exchange](inspection-and-exchange.md).
