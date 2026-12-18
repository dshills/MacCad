# Shape Portofino’s mahogany deck

[MacCad](../README.md) · [Editable Portofino](../Examples/278%20Portofino%20Runabout.maccad) · [Surface construction](professional-surfaces.md) · [MCP walkthrough](mcp.md#fair-a-deck-through-mcp)

[![Portofino from the bow](../Examples/screenshots/278-portofino.png)](../Examples/screenshots/278-portofino.png)

**278 Portofino Runabout** is a 1,800 mm long study of a 1950s wooden speedboat. It has a paneled NURBS hull, inlaid deck, wraparound windscreen and two sculpted headrests. The open engine bay reveals twelve intake stacks. The boat is a design example. Its panels, fittings and motion illustrate modeling techniques. It has no buoyancy, structural or seaworthiness validation.

## Try a different crown

Choose **Help → Example Gallery**, search for **Portofino** and choose **Open a Copy**. The narrow raised panel ahead of the windscreen is called **Foredeck crown**.

1. Open **Model → Shape Study…**. Select **Foredeck crown**. Leave **Move along** at **Z**, choose **Curvature variation**, set **Variants** to **5** and **Travel** to **4 mm**.
2. Choose **Find shapes**. The first accepted row has the lowest score for this objective. Select another row to compare. Switch to **XZ** to see the vertical profile. The white lines show the original surface and cyan shows the proposal. Toggle **Original** to isolate the proposal.
3. Choose **Apply shape**. The history feature stays editable. Undo restores the old net. To try a locked point, enter **13** in **Lock poles** and repeat. Pole 13 is column 3, row 3 on this five-row net.
4. In **Model → Parameters…**, change **beam** from **540 to 580 mm**. Preview and apply. Each driven Y coordinate scales by 580/540. The hull widens with the deck, frames and glass. The crown keeps its new Z profile. Wheel diameter, engine and seats keep their sizes.

On the supplied boat, trial **4** ranked first. The change is easiest to see in side view. The height of the wall’s bounding box decreases by about 3.65 mm. At the default density the wall uses about 1.43 g less material.

| Foredeck crown | Original | Trial 4 |
| --- | ---: | ---: |
| Sampled curvature variation (1/mm) | 0.003704 | 0.002810 |
| Peak sampled bend (1/mm) | 0.02979 | 0.02441 |
| Material volume (mm³) | 81,914 | 79,707 |
| Wall mass (g) | 53.24 | 51.81 |

**Drive this axis from a length** links all coordinates along the chosen component axis to a positive named length. **Pivot** sets the stationary coordinate in mm. Linking replaces formulas for that axis. **Detach** removes those links at the current size. Detach all driven axes before adding rows or columns to the net.

## Read the study

Start with an independent NURBS wall of at least 3 × 3 poles. The study keeps its perimeter, knots and weights, all formula-driven coordinates and any extra locked poles. Count poles from one, down each column. Separate their numbers with spaces or commas.

Each trial smooths neighboring interior coordinates and varies the crown along one axis. Travel bounds the displacement of **each pole**. MacCad builds each distinct wall with the solid kernel. Choose from 1 to 12 candidates. Results depend on the starting net and the trial count. A search can return no acceptable shape.

| Objective | What gets compared |
| --- | --- |
| Curvature variation | Root mean square change in maximum absolute principal curvature between neighbors on a 17 × 17 grid. Lower values mean more even bending. |
| Total area | Surface area of the closed wall including both sides and its rim. |
| Mass | Material volume times the entered uniform density. The default 650 kg/m³ is an illustrative value. |
| Volume loss | Larger wall material volume ranks first. This measures material, separate from the capacity of a hull. |

Set a minimum material volume, a size change limit on all three bounding dimensions, or a maximum sampled bend to exclude unwanted shapes. Zero disables a limit. A rejected row explains why it cannot be applied. Curvature samples can miss narrow peaks. Check sections and reflections before accepting a panel. The search evaluates one feature at a time. Apply rebuilds the dependent model.

## Walk around the boat

[![Steering wheel, gauges and stitched headrests](../Examples/screenshots/278-pilot.png)](../Examples/screenshots/278-pilot.png)

Recall **Pilot** to inspect the enamel faces, needles and polished wheel. Choose **Run Compound Motion** and pause. Set **Steer** to 25° and inspect the rudder in **Transom**. The wheel rotates 25° and the rudder turns 6° the other way. Set **Drive** to 30° to turn the crankshaft 60° and the propeller 30°. These are driven poses, without a fluid simulation.

[![The V12 engine with two banks of intakes](../Examples/screenshots/278-v12.png)](../Examples/screenshots/278-v12.png)

Recall **V12** for the finned cam covers or **Deck** to see the bookmatched planks. Try the Marine finishes on a copy. Change the wood, chrome, leather or bronze, then compare the reflections in Photo Studio.

[![Exploded deck, fittings, frames and hull](../Examples/screenshots/278-boatyard.png)](../Examples/screenshots/278-boatyard.png)

**Boatyard** lifts the deck and separates the engine, glass, cabin, planking and underwater hardware. Recall **Portofino** to return to the assembled view. **Riviera** shows the stern and running gear.

[Generate a fresh package](../Scripts/portofino.py) or [run the native verification](../Scripts/verify-portofino.py) from a development checkout. Verification edits a disposable copy, checks the drive angles, compares and applies a crown, relinks the beam, saves and reopens the result.
