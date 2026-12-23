[MacCad](../README.md) · [Torricelli](../Examples/collections/machine-tools.md#339-torricelli) · [Control it with MCP](mcp.md#operate-a-toolroom-lathe)

# Turn a stepped shaft on Torricelli

![Torricelli precision lathe](../Examples/screenshots/339-torricelli.png)

Open **Help → Example Gallery** and search for **339 Torricelli**. In **Model**, choose **Machine Controls** above the canvas or **Model → Compound Motion…**. **Done** closes the rehearsal and restores the saved assembly. **Reset** stays in the controls and returns every selector, slide and jaw to its starting position.

Try switching from **Toolroom** to **Insert** in Photo Studio. On Macs with ray tracing, the lathe appears first with a fast lighting preview. Pause to see the reflections and contact shadows settle. You can keep orbiting or choose another view before the lighting finishes. PNG exports use the saved lighting even during preview.

## Read the headstock

Recall **Gearbox** to see the three levers. The top left changes spindle range, the top right selects feed and the bottom lever selects the thread. Read the plate from top to bottom for each selector. **R** is the spindle ratio, **F** is feed in mm per revolution, **M** is metric pitch in mm and **TPI** is threads per inch. The plate shows the original settings. After changing **Setup**, use the controls for the current values.

![Torricelli gearbox with range and feed levers, thread chart and oil level](screenshots/torricelli-gearbox.png)

Recall **Chuck** for the stepped jaws and hinged hood or **Toolroom** to see the cross slide, quill and tool rack together. The steady rest is stowed between the pedestals. The lamp, brake treadle and hood are modeled details with fixed positions.

## Follow the power

1. Recall the **Transmission** view before opening the controls. Choose **Cutaway** to uncover the gear train.
2. With **Low** selected, click **+1 turn**. One input revolution gives half a spindle revolution. Switch to **Direct** and repeat. The spindle now reads 1.5 revolutions. **High** gives two revolutions for each subsequent input turn.
3. Select **General** feed and engage **Feed**. With **Direct** selected, eight input turns move the carriage 2 mm. Choose **Cross** to feed the cross slide instead. **Free** releases both handwheels.
4. Choose **Half-nut** and **20 TPI**. Each spindle revolution now advances the carriage 1.27 mm. Try **Metric 1.5** for 1.5 mm. Reverse the drive and watch the screw take up the play before the carriage moves.
5. Set **Input RPM**, then **Run drive**. Disengaging the clutch or selecting neutral leaves the input turning. **Pause** holds the current pose. Travel stops at the last accepted move when the next one would exceed a limit.

You can also click a selector or lever on the machine to move it one detent. Selections affect subsequent motion. They leave the previous shaft angles intact.

![All three gear pairs in the Transmission cutaway](screenshots/torricelli-transmission.png)

## Feel the backlash

Recall **Apron**. In **Handwheels**, select **Carriage**. Drag the wheel horizontally, hold **Shift** for fine travel, or click once for a quarter turn. Dragging 160 points gives one revolution at normal speed. On a narrow window, scroll each control row horizontally.

After **Reset**, choose **+1 turn** for 4 mm of travel. **Zero DRO** sets a relative origin in the control strip. Choose **−1 div** three times. Each division is 0.04 mm. The first two take up play. On the third, the slide moves 0.02 mm back. The drive blocks handwheel input to a powered slide until you disengage it.

The physical display has separate machine coordinates. **X** shows diameter, beginning at 44 mm. Moving the cross slide inward 1 mm reduces X by 2 mm. **Z** starts at 185 mm and decreases as the carriage approaches the chuck. The compound and tailstock quill have their own wheels, limits and relative zeros.

## Change the workholding

Recall **Turning** and choose **Chuck**. On **Scroll**, set 2 mm radial offset to move all three jaws outward together. Switch to **Independent** and set only jaw 2 to 2 mm. Try **Collet** for a synchronized grip. Changing the assembly resets the offsets. **Home** returns the selected jaw or synchronized set to its original seat. These are geometric constraints. The preview does not calculate clamping force or move the billet to match an off-center grip.

## Set the T16 cutting edge on center

[![Torricelli's T16 cartridge with three clamp screws and two recessed mounting bolts](../Examples/screenshots/339-t16.png)](../Examples/drawings/339-t16-cartridge.pdf)

Recall **T16**. The blue carrier bolts to the tool post. A shim supports the removable shank, three grub screws press against it, and a recessed lock holds the carbide insert against the ground step. Recall **Seat** for the chipbreaker and retaining screw.

Open the [six-sheet T16 drawing packet](../Examples/drawings/339-t16-cartridge.pdf). Sheets 1–3 give machining dimensions, tolerance targets and a blank inspection record for this prototype. Sheets 4–6 are native MacCad part drawings. The insert has a custom profile. Thread envelopes represent the mating sizes. Check the actual fasteners and insert before using the drawings.

1. Close Machine Controls with **Done**. In **Parameters**, change `tool_shim` from 1 to 1.25 mm. The slot floor is 17 mm below center. The shim, 12.5 mm seat height and 3.5 mm insert now add up to 17.25 mm. The cutting edge and all three screws rise 0.25 mm. The carrier stays fixed.
2. Restore `tool_shim` to 1 mm. Set `clamp_lift` to 1 mm to raise the screws and jam nuts. Then set `tool_pull` to 32 mm. The shank, shim, insert and lock clear the open side of the carrier. The nearest gap from shim to carrier is 10.5 mm.
3. Set `tool_pull` back to 0, then `clamp_lift` back to 0. The turning rehearsal uses a fixed nominal tip. Restore the original setup before running it.

![A 32 mm withdrawal leaves the shank and insert together beside the carrier](screenshots/torricelli-released.png)

**Try the same change through MCP.** With the full catalog, use `maccad_design_brief` with `query` set to `T16` and `limit` set to 20 to find the three components whose names start with T16. Pass the 13 body IDs to `maccad_check_assembly` with the current revision. Include `"variation":[{"name":"tool_shim","value":3.1}]` to see the holder overlap the carrier by about 105 mm³ without editing the part. Replace this variation with `[{"name":"clamp_lift","value":1},{"name":"tool_pull","value":32}]` to check the withdrawn pose. A clear pose covers that position only.

On a copy, use `maccad_set_parameters` with the current document and revision and these parameters to see the withdrawal.

```json
{"parameters":[
  {"name":"tool_shim","kind":"length","formula":{"text":"1 mm","lengthUnit":"mm"}},
  {"name":"clamp_lift","kind":"length","formula":{"text":"1 mm","lengthUnit":"mm"}},
  {"name":"tool_pull","kind":"length","formula":{"text":"32 mm","lengthUnit":"mm"}}
]}
```

Use `maccad_measure` with `kind: "clearance"` for the shim and carrier. Use [shop drawing export](mcp.md#export-a-shop-drawing) on **Tool holder**, **T16 carrier** and **Carbide insert** to regenerate individual projections after edits. The separate machining notes and inspection form describe the nominal design.

## Watch a cut

Recall **Turning**. In **Drive** select **General** and **Metric 1.5**, then **Turning → Run cut**. The cycle advances, feeds in, turns and retracts on each pass. The selected feed and pitch determine shaft rotation. The duration changes playback speed. Try these positions with the stock slider.

| Position | What to look for |
| --- | --- |
| 0% | Full 40 mm diameter blank |
| 33% | A 115 mm long land at 34 mm diameter |
| 67% | A second 65 mm land at 28 mm diameter |
| 92% | Helical groove advancing toward the shoulder |
| 100% | A 45 mm threaded section, 750 spindle revolutions in total |

![Helical groove and insert in the native Insert view](screenshots/torricelli-insert.png)

Use **Hand controls** to return to the manual pose. Try **20 TPI** and compare the thread spacing. The programmed path positions the carriage and cross slide absolutely, parks the compound, and retains the chosen chuck, jaw offsets and quill. The stock is a reversible display mesh with a geometric V-groove. The solid, history and exported CAD geometry are unchanged. Use a viewport PNG to share the rehearsal.

## Design your own shaft

Choose **Done**, then **Setup… → Turning passes**. The lengths run from the free end. Enter diameters in the panel. Try 26 mm on pass 2 and a thread length of 0. Choose **Apply** and **Preview Turning**. The second land finishes at 26 mm with no threaded section. Close the preview and choose **Edit → Undo** to restore the original program.

**Transmission** changes the kinematic ratios and pitches. **Slides** sets travel limits, handwheel pitch, play and divisions. Edit a feed or thread name to match a changed value. These settings change motion relationships. Model the corresponding physical gears and graduations separately. Use [MCP](mcp.md#operate-a-toolroom-lathe) to bind a different joint tree, body groups or readouts.

## Check the holder against the fixtures

On the original setup, choose **Check travel**, leave 24 intervals, enter a 2 mm gap and choose **Check travel** in the popover. MacCad adds pass transitions for 34 distinct poses. Change the required gap to 15 mm. The first shortfall is between the carbide insert and live center, about 13.86 mm apart. Choose **Show first conflict** to move to that pose.

A shortfall means the requested gap was missed. An overlap means the solids intersect. An incomplete check leaves some pairs unresolved. The check covers the configured tool group against the selected fixture bodies, including the chuck hood and active workholding. It omits the stock, internal fits and motion between samples. This is a design rehearsal. It produces no controller instructions and cannot establish machine safety.
