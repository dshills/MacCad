# Build a lathe

[All examples](../README.md) · [Find by task](../by-task.md)

Assemble Monarch from its bed and bearings to the final change gears.

| Model | Model | Model |
| --- | --- | --- |
| [200 Monarch Pin Bed](#200-monarch-pin-bed) | [201 Monarch Stepped Shaft](#201-monarch-stepped-shaft) | [202 Monarch Bearing Cartridge](#202-monarch-bearing-cartridge) |
| [203 Monarch Shaft Hardware](#203-monarch-shaft-hardware) | [204 Monarch Toolroom Lathe](#204-monarch-toolroom-lathe) | [205 Monarch Change Gear Train](#205-monarch-change-gear-train) |
| [206 Monarch Precision Shaft](#206-monarch-precision-shaft) | [207 Monarch Straight Knurl](#207-monarch-straight-knurl) | [208 Monarch Diamond Knurl](#208-monarch-diamond-knurl) |
| [209 Monarch Open Drive](#209-monarch-open-drive) |

## Project Monarch

Use MacCad 0.7.0 or later for these ten models. Duplicate a package before editing it. You can also start fresh from **File → New from Template** for the three shaft examples and the change gears.

### 200 Monarch Pin Bed

[![Ten banks of steel, brass and dark pins form a stepped cradle](../thumbnails/200.jpg)](../screenshots/200-monarch-pin-bed.webp)

**Advanced** · [Model package](../200%20Monarch%20Pin%20Bed.maccad)

[1,000-pin Presentation PDF](../drawings/monarch-1000-presentation.pdf) · [Body patterns](../../docs/solid-modeling.md#pattern-a-solid) · [Viewport performance](../../docs/development.md#assembly-viewport-performance)

Recall **Tooling bed**. Ten rectangular patterns each carry 100 pins. Change `lift` from **24 mm** to **12 mm**. The tallest pins drop from 34 mm to 22 mm and the cradle becomes shallower. In **Exploded View**, play the layout to separate all ten banks.

### 201 Monarch Stepped Shaft

[![Turned steel shaft with tapered nose, flange, relieved shoulders and hollow journal](../thumbnails/201.jpg)](../screenshots/201-monarch-stepped-shaft.webp)

**Beginner** · [Model package](../201%20Monarch%20Stepped%20Shaft.maccad)

[Six-sheet PDF](../drawings/monarch-turning.pdf) · [Turning schedules](../../docs/shop-drawings.md#draw-a-turning-schedule)

Before editing, open **Shop Drawing → Check Shaft Fit…**. Use the Ø40 rim at X = 40 mm for the shaft and enter a 40 mm bore with deviations of 0 and +0.025 mm. The [fit check](../../docs/shop-drawings.md#check-a-shaft-and-bore-fit) should report a transition fit with diametral clearance from −0.010 to +0.045 mm.

Recall **Journal**. Set `journal_diameter` to **44 mm** and `journal_length` to **53 mm**. Open **Shop Drawing** for **Stepped shaft**. On page 2 the shoulder moves to X = 53 mm, with limits of 43.98 and 44.01 mm. On page 5, find [datum A, circularity and the finish mark](../../docs/shop-drawings.md#dimension-a-shaft-and-mark-its-inspection-requirements) on the resized journal. Try a [standard fit or tolerance stack](../../docs/shop-drawings.md#try-a-standard-fit-or-a-tolerance-stack).

### 202 Monarch Bearing Cartridge

[![Blue cutaway cartridge revealing rollers, turned brass cage and steel races](../thumbnails/202.jpg)](../screenshots/202-monarch-cartridge.webp)

**Intermediate** · [Model package](../202%20Monarch%20Bearing%20Cartridge.maccad)

[Bearing parameters](../../docs/solid-modeling.md#start-a-stepped-shaft-or-bearing-cartridge)

Recall **Journal**. Change `journal_diameter` from **40 mm** to **46 mm** and watch the races and 16 rollers move outward. Set `coverage` to **360°** to close the sleeve and outer race. Restore **240°** to see inside.

### 203 Monarch Shaft Hardware

[![Bronze seal carrier and slotted brass locknut on a steel shaft](../thumbnails/203.jpg)](../screenshots/203-monarch-hardware.webp)

**Intermediate** · [Model package](../203%20Monarch%20Shaft%20Hardware.maccad)

[Seal, ring and locknut](../../docs/solid-modeling.md#fit-a-seal-retaining-ring-and-locknut)

Change `drive_length` from **40 mm** to **56 mm**. The retaining ring and locknut shift 16 mm along the shaft while the seal stays in place. Change `ring_gap` from **32°** to **48°** to widen the opening in the red ring. The locknut is an unthreaded blank.

### 204 Monarch Toolroom Lathe

[![Monarch with a geared feed selector, compound rest, three-jaw chuck and live center](../thumbnails/204.jpg)](../screenshots/204-monarch-lathe.webp)

**Advanced** · [Model package](../204%20Monarch%20Toolroom%20Lathe.maccad)

[Watch the 11-second breakdown](../videos/monarch-motion.mp4) · [Presentation PDF](../drawings/monarch-presentation.pdf) · [Engineering PDF](../drawings/monarch-engineering.pdf) · [Exploded views](../../docs/inspection-and-exchange.md#exploded-views)

1. Recall **Toolroom** for the full machine. Try **Operator**, **Drive** and **Headstock** to inspect the controls, spindle and slide arrangement.
2. Return to Model. In **Product Configurations**, compare **32 mm stock** and **40 mm stock**. Preview the larger size. The grip grows by 8 mm in diameter, all three jaws open by 4 mm and the quill nose and live center retract by 32 mm. Apply or cancel the preview.
3. Press **Command-F**, search for `three jaw chuck` and isolate the result. Look for the stepped jaws and recessed socket details. Choose **Exit** to restore the whole machine.
4. In **Views → Edit Exploded Layout…**, press **Play**. Pause halfway and drag the slider to inspect the cross slide, compound and tool post. Choose **Drawing…** for a sheet at full separation.

[Monarch from the drive end, showing the rear spindle cover and graduated handwheels](../screenshots/204-monarch-drive.webp)

5. Close the exploded view and open **Model → Motor Drive…**. Press **Play**. The spindle turns three times while the carriage advances **24 mm**. Close the preview to restore the starting position.
6. In **Views → Exploded Assembly Drawing…**, select **Parts List**. [Match a balloon](../../docs/shop-drawings.md#match-balloons-to-the-parts-list) to its row in the [36-page PDF](../drawings/monarch-parts-list.pdf).

**Find parts through MCP**

[Open the lathe in compact mode](../../docs/mcp.md#find-parts-in-a-large-assembly) and search for `spindle` in volume order. Five matches include the headstock casting through its feature name. Change the search to `Feed spindle` to narrow the results. Check the body ID before measuring.

**Send the complete lathe as STEP**

Open **File → Export STEP…**. Switch from **Choose Bodies** with just one part checked to **All Visible**. Check **Include body manifest in a STEP ZIP**. The planned ZIP shows three files with **256, 256 and 55 bodies**. Choose **Verify STEP Set → Save STEP ZIP…**. [Import the three files](../../docs/inspection-and-exchange.md#share-a-large-assembly-as-a-step-set) into one blank document to see all 567 bodies line up again. [Try the MCP workflow](../../docs/mcp.md#export-a-verified-step-set).

[MacCad previews the three STEP files and manifest for the complete lathe](../screenshots/204-monarch-step-set.webp)

The 11-second video uses MacCad viewport frames captured through MCP and encoded with FFmpeg. It plays the layout forward, orbits the separated groups and brings them back together. In the editor, drag the slider left to reassemble.

The 567 solids form a visual assembly study. The controls and gearbox exterior illustrate the machine layout. The model does not simulate the internal gear train, powered cutting or a scroll mechanism. The example dimensions and tolerances are for practicing CAD.

### 205 Monarch Change Gear Train

[![Brass input, turned steel idler and bronze output wheels with red timing marks](../thumbnails/205.jpg)](../screenshots/205-monarch-change-gears.webp)

**Advanced** · [Model package](../205%20Monarch%20Change%20Gear%20Train.maccad)

[Drive a change gear train](../../docs/solid-modeling.md#drive-a-change-gear-train)

On a fresh copy, choose **Model → Motor Drive…**. Play two revolutions in six seconds. Try the [same motion at 12.5% through MCP](../../docs/mcp.md#run-a-motor-and-export-a-movie) to compare with the parameter edit below. Close the preview.

Recall **Timing marks**. The three red dots start at twelve o’clock. Return to **Model** and set `input_angle` to **90°**. Recall the same view. The small wheel turns 90° counterclockwise, the idler turns 60° clockwise and the large wheel turns 45° counterclockwise.

Change `gear_module` from **2 mm** to **2.5 mm**. The two shaft spacings increase from 50 and 70 mm to 62.5 and 87.5 mm. The timing marks keep their angles.

On fresh copies of **205** and **233 Chertan**, [drive the fixture from both shafts](../../docs/assembly-motion.md#size-a-fixture-from-an-assembly). Changing the module from 2 to 2.5 mm and refreshing grows the plate from 180 to 210 mm. In a new design, [project the output shaft](../../docs/assembly-motion.md#project-a-shaft-into-a-second-design) with 0.5 mm radial clearance. The same change moves the pilot from X60 to X75 and increases its diameter from 12 to 14.75 mm.

[MacCad showing the projected shaft profile](../../docs/screenshots/context-shaft-projection.png) · [View details](../../docs/assembly-motion.md#project-a-shaft-into-a-second-design)

### 206 Monarch Precision Shaft

[![Precision shaft with a shoulder, split retaining ring and threaded end](../thumbnails/206.jpg)](../screenshots/206-monarch-precision-shaft.webp)

**Beginner** · [Model package](../206%20Monarch%20Precision%20Shaft.maccad)

[Tapers, reliefs and snap grooves](../../docs/solid-modeling.md#turn-a-precision-shaft)

Set `seat_length` to **30 mm**. The groove and snap ring shift 6 mm toward the drive end. In **Product Configurations**, apply **Taper 7:24**. The nose steepens while the longer seat stays in place.

### 207 Monarch Straight Knurl

[![Straight grooves along a turned grip](../thumbnails/207.jpg)](../screenshots/207-monarch-straight-knurl.webp)

**Beginner** · [Model package](../207%20Monarch%20Straight%20Knurl.maccad)

[Make a knurled grip](../../docs/solid-modeling.md#make-a-knurled-grip)

Set `flutes` to **54** and `grip_length` to **24 mm**. Recall **Machined**. Six more grooves fit around the hub and the grip extends 4 mm.

### 208 Monarch Diamond Knurl

[![Staggered diamond teeth between turned collars](../thumbnails/208.jpg)](../screenshots/208-monarch-diamond-knurl.webp)

**Advanced** · [Model package](../208%20Monarch%20Diamond%20Knurl.maccad)

[Make a knurled grip](../../docs/solid-modeling.md#make-a-knurled-grip)

Set `knurl_height` to **2 mm** and `grip_length` to **24 mm**. Recall **Machined**. The five staggered rows spread along the hub and all 100 teeth have wider tops.

To reuse these parts, [import the eight-part library](../../docs/solid-modeling.md#import-the-monarch-mechanical-parts) from [Monarch Mechanical Parts](../Monarch%20Mechanical%20Parts.maccadlib) with **File → Part Library… → Library Pack → Import Library Pack…**.

### 209 Monarch Open Drive

[![Monarch with the change gears exposed on the headstock](../thumbnails/209.jpg)](../screenshots/209-monarch-open-drive.webp)

**Advanced** · [Model package](../209%20Monarch%20Open%20Drive.maccad)

[Power feed movie](../videos/monarch-power-feed.mp4) · [Set up a drive](../../docs/assembly-motion.md#run-a-motor-drive)

Recall **Power feed** or **Gear quadrant** in **Saved Views**, then click **Play Drive**. Pause and drag the slider to follow the carriage. At **30 RPM** the idler runs at −20 RPM and the last gear at 15 RPM.

In the [adaptive workspace](../../docs/assembly-motion.md#follow-the-power-feed), switch cameras during playback and try **0.5×**. To change the motor itself, choose **Edit Drive**. In 0.7.0, use the Motor Drive panel. Set **60 RPM** and press **Play**. The same 24 mm of travel now takes three seconds. Choose **Save Drive** to keep the speed.
