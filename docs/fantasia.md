# Fantasia · Conduct a clockwork forest

[MacCad](../README.md) · [Open the model](../Examples/316%20Fantasia.maccad) · [Watch the film](../Examples/videos/316-fantasia.mp4) · [All eight companion toys](toy-collection.md)

[![The fox, owl and bunny above the seven gears of Fantasia](../Examples/screenshots/316-fantasia.png)](../Examples/videos/316-fantasia.mp4)

The fox jumps for a butterfly. A rabbit rises from a basket. The woodpecker waits for both before tapping the clock. Change one line in the timing chart and the rabbit can surprise the fox.

## Give the bunny a head start

1. In **Help → Example Gallery**, search for **316**. Open a copy and choose **Model → Motion Sequence…**. Press Play, then pause. Drag along any row to turn the crank. All 22 joints share one playhead.
2. Select **12 · Bunny**. At 90° the bunny is 16 mm above its starting point. Change **Lift mm** to **20**, press Tab and choose **Stage timing**. MacCad jumps to the top of the rise. The bunny clears the rim by another 4 mm.
3. Leave **Start** at 0° for the head start, or try 30° to let the fox move first. With a 90° rise, 80° hold and 120° return, the delayed bunny reaches the top at 120° and is back in its basket at 320°.
4. Select **Fox leap**. Try start 0°, rise 90°, hold 20°, return 120° and lift 18 mm. Stage again. Scrub through 90–120° to compare the two peaks.
5. **Revert joint** restores just that row. **Discard** drops all staged edits. **Save sequence** makes the whole performance one undoable change. Save the document to keep it.

![Bunny in the basket with its carrot, waiting for the next cue](screenshots/316-peekaboo.png)

For a geometry change, close playback and open **Model → Parameters…**. Change `foot_diameter` from 24 to 28 mm and preview the four feet under the base. The timing stays intact.

## Look closer

| Saved view | What to look for |
| --- | --- |
| [Foxglove](screenshots/316-foxglove.png) | The fox and the butterfly above its paw |
| [Peekaboo](screenshots/316-peekaboo.png) | The moving ears against the fixed basket |
| [Starlight](screenshots/316-starlight.png) | The owl between the sun and moon |
| [Workshop](screenshots/316-workshop.png) | Seven 18-tooth gears with alternating rotation |
| [Layers](screenshots/316-layers.png) | The exploded scenery, figures and base |

![The exploded forest with the rear arch separated from the garden](screenshots/316-layers.png)

Recall **Fantasia** for the full scene. The [native film](../Examples/videos/316-fantasia.mp4) follows four turns in 16 seconds. To repeat the checks on a disposable copy, use the [MCP exercise](../Scripts/verify-fantasia.py) with a local MacCad executable and an optional `--renders` directory.

## What the handle controls

The seven modeled gears use signed rotation ratios. The figures use prescribed lifts, swings and rotations. The model demonstrates choreography, with no complete transmission between the gears and the figures. Decorative solids can overlap. Keep this an adult-led, on-screen activity. The model has no physical build or child-safety validation.

[Explore the timing graph](motion-designer.md#read-a-motion-sequence) · [Cut a working cam profile](cam-designer.md) · [Give an AI the same controls](mcp.md#design-and-time-a-mechanism)
