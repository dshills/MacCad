# Fiorentina · Carve a dial from a turning cam

[MacCad](../README.md) · [Watch one turn](../Examples/videos/331-fiorentina.mp4) · [Drive it through MCP](mcp.md#turn-a-rose-engine) · [Connected Drive](connected-drive.md)

[![Fiorentina with the handwheel on the left and diamond comb at the right](../Examples/screenshots/331-fiorentina.png)](../Examples/331%20Fiorentina%20Rose%20Engine.maccad)

## Watch the petals appear

1. In **Help → Example Gallery**, choose **Precision Art** and open **331 Fiorentina**. In Saved Views recall **Master**. The brass cam has four lobes. The steel finger to its right stays still. The headstock slides sideways as the cam turns.
2. Recall **Diamond** and open **Model → Compound Motion…**. At 0° the center is blank. Move to 15°. The spindle has shifted 6.6 mm and the tips have reached the first valley. The crank turns the spindle once for every three turns of the cam. Four lobes times three turns produce twelve petals.
3. At 180° half the pattern has been cut. At 360° the finished solid takes over. Scrub back to replay the cut or use negative angles to start in reverse. **Done** returns to the saved finished part.

| Start | Half a turn | Finished solid |
| --- | --- | --- |
| ![Blank](screenshots/331-0.png) | ![Six petals](screenshots/331-180.png) | ![Twelve petals](screenshots/331-diamond.png) |

**Try a heavier load.** Close Compound Motion and open **Model → Connected Drive…**. In Setup change **Resistance per output** from 0.05 to 1 N·m. At the default 2 N·m input limit the speed-increasing drive stops under load. Restore 0.05 to turn it again. The dial and cam stay registered. Any free play belongs upstream.

## Change the cut

Choose **Model → Rose Engine…**. Set **Cam speed** to **2× spindle**, **8 petals** and **Cut depth** to **0.35 mm**. Select the first ranked card. **Check solid** builds a temporary result. Choose **Replace cartridge** to change the machine. Recall **Diamond** to see eight petals. Undo once for twelve. A replacement keeps the dial and cam body identities. It regenerates the original profiles, so keep a copy of any hand edits to those profiles.

![Six Rose Engine proposals with their cam ratios and torque estimates](screenshots/rose-panel.png)

In a **new document**, try six variations on your own dial. Set the blank diameter, the number of tracks, their radial swing and the width of each tip. **Automatic** tries whole ratios compatible with the petal count. Rank the designs by compactness, accuracy, torque or a balanced score. Check the selected card for warnings. For example, a 20 mm cam stock limit rules out all six standard cams. Increase it to 110 mm for the original options.

- **Build drive** creates the dial, master rosette, crank arbor, saddle, spindle, cutter and reading finger. This is the working core of Fiorentina. The case, fittings and saved cameras belong to the gallery model.
- **Dial only** creates an independent solid with a bore and editable cutting sketch. Use this for a different case or a larger blank.
- For the matching ornamental stock and dial finishes, see [Ornamental Geometry](ornamental-geometry.md) and [Precision finishes](precision-finishes.md).

![Rear view of the brass master cam, rocking arm and belt](screenshots/331-master.png)

## What the measurements mean

The reader intersects the faceted master profile at the current drive angle. MacCad derives groove vertices from the same profile and checks the volume removed by the native solid cut. Between vertices a straight segment approximates the tool path. Tip error is sampled at segment midpoints. Width is measured radially. A 38 mm blank with a 3 mm bore, three tracks and the standard Crown design loses about **18.239 mm³**.

Playback reconstructs the swept stock from zero to the current angle. Scrubbing backward can restore stock. Saving, STEP and mesh export use the finished model. The display stock assumes the original dial geometry. Use the Rose Engine editor to keep the cartridge synchronized.

The design screen estimates ideal torque from a force at the reader and at the outer tip. Connected Drive instead models specified shaft resistance, drag, efficiency and free play. Neither predicts cutting forces from material properties. The gallery fixture fits the 38 mm cartridge. Check clearances if you change the size. Its belt spans show the home routing and its speed ratio is imposed by the rig. The model omits belt stretch, impact, spindle flex and chip formation. Use this example as a kinematic study. It does not generate machine instructions.
