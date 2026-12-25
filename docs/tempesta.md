# Tempesta · Electric superbike

[Watch the film with sound](assets/tempesta-film.mp4) · [Open the model](../Examples/366%20Tempesta.maccad) · [Build a desk project](tempesta-workshop.md) · [Run through MCP](mcp.md#measure-tempesta-through-mcp)

[![Tempesta in Track trim with the gold fork, fairing and drilled front discs](../Examples/screenshots/366-tempesta.png)](assets/tempesta-film.mp4)

## Follow the film

The [40-second film](assets/tempesta-film.mp4) shows the bike in motion. Use **Help → Example Gallery** in MacCad 0.50 and open **366 Tempesta** to try each shot.

| Time | On screen | Try it in MacCad |
| --- | --- | --- |
| 0:06 | The fork compresses 48 mm. | Recall **Caliper**. Set [Drive to 90°](#bank-into-a-turn). |
| 0:10 | The rear shock shortens by 14.2 mm. | Measure the two shock mounts and choose **Shortest** to see the 145° pose. |
| 0:16 | The fairings separate, then the camera rises over the chassis. | Close motion and recall **Bodywork**. [Change the spacing in Cinema Timeline](cinema.md#film-tempesta). |
| 0:30 | A narrow highlight travels along the red bodywork. | Recall **Nightfall** in Saved Views and compare it with **Paddock**. |

The film uses a separate layout with wider spacing and independent brake discs. The editable example keeps its compact **Bodywork** layout. The film’s travel readouts, titles and soundtrack were added in editing.

## Explore the model

Open **366** in **Track** trim. The full motorcycle has a 1,440 mm wheelbase and 1,363 active bodies. Start with **Tempesta** in Saved Views. Switch to **Profile** to follow the sweep of the fairing from the front duct to the carbon keel. The number 49, lettering and tire markings are editable geometry.

[![Side profile of the red and ivory Tempesta with bronze split-spoke wheels](../Examples/screenshots/366-profile.webp)](../Examples/screenshots/366-profile.webp)

Choose **Nightfall** for a high three-quarter view with a narrow reflection along the tail. Compare **Apex** from low over the front wheel and **Belt drive** from the other side.

![Tempesta under a narrow studio light](../Examples/screenshots/366-nightfall.webp)

## Bank into a turn

1. In the complete **Track** configuration, choose **Model → Compound Motion…**. Pause playback and choose **Reset**.
2. Move **Drive** to **90°**. Watch the fork shorten by 48 mm. Set **Pitch** to **−22°** and **Steer** to **3°**. Tempesta uses the pitch input to roll the chassis about its longitudinal axis.
3. Reset. Choose **Stroke** to measure the distance between two points through one turn. Choose the frames below and enter the coordinates in the assembled, resting model. Leave the limits blank, choose **72 steps**, then **Measure**.

| Study | A frame and point in mm | B frame and point in mm | Shortest pose | Stroke |
| --- | --- | --- | --- | --- |
| Front fork | Steering (524.7664, 0, 743.5018) | Fork compression (720, 0, 305) | 90° | 48.00 mm |
| Rear shock | Chassis lean (−143, 0, 749) | Swingarm (−315, 0, 450) | 145° | 14.16 mm |

Click **Shortest** to inspect that pose. For the front fork, enter **440** in **Min mm** and measure again. The first sample below the limit occurs at **70°**. Increase the steps to refine the reading. The chart samples one drive revolution at the current steering and pitch. It can miss an excursion between samples. Stroke measures separation and does not calculate loads or damping.

![Belt, swingarm and gold rear shock seen from the rear quarter](../Examples/screenshots/366-belt.webp)

## Take the covers off

Close motion. Recall **Bodywork** to pull the panels away from the bike. Return to **Tempesta** before changing configurations.

![Bodywork raised and separated from the frame](../Examples/screenshots/366-bodywork.webp)

Press **Command-K** and open **Product Configurations**. Select **Powertrain** alone and choose **Compare**, then **Preview**. Recall **Service** to inspect the battery modules, orange leads and radiator. **Pit lane** retains the seat and tank cover with the side panels removed. Restore **Track** for the complete motion rig. Applying a saved configuration restores its parameter values, so save your edits first.

![Service view of the electric powertrain](../Examples/screenshots/366-service.webp)

## Refine the crown

Start with **Cockpit** to inspect the hatch and tank shoulder.

![Charge hatch, carbon coaming and lever guards](../Examples/screenshots/366-cockpit.webp)

Recall **Crown** to read the reflections as zebra stripes. Edit **Tank crown** and [fair the surface](professional-surfaces.md#fair-the-crown-of-tempesta) with **Tangent · G1**, **Both**, **8 passes** and a **0.5 mm** limit. Nine of the 49 poles move. The outer two bands stay fixed. Check the curvature readout and preview the result before applying.

![Zebra inspection across the upper cover](../Examples/screenshots/366-crown.webp)

Undo the fairing edit and set the length parameter `tank_rise` to **12 mm**. The center control point rises by 12 mm. The surface interpolates the control net, so the cover moves less. The charge hatch follows the approximate local lift. Reset to **0 mm** to restore the original. Try `screen_lift` separately to change the windscreen arch.

## Estimate the hose cut

Recall **Caliper**. Edit **Front brake hose** and inspect its [cut plan](sketching.md#plan-a-hose-or-cable-cut). The modeled run measures **338.20 mm**. Add **25 mm** of slack and round up to **5 mm** increments for a **365 mm** cut. The saved **420 mm** stock leaves **55 mm**. Preview **360 mm** to see the shortage, then cancel.

![Detail of the front hose, caliper and drilled disc](../Examples/screenshots/366-caliper.webp)

Tempesta is a styling and kinematic study. Panel joins, the flexible lines and the suspension animation are illustrative. The hose plan covers the modeled route only. Assembly clearances, dynamic line stretch and road use have not been validated. For fabrication exercises use the [three separate workbench projects](tempesta-workshop.md).
