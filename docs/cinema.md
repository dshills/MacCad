# Cinema Timeline

Show the sweep of a watch train, slow down to study the tourbillon and pull back as the plates separate. MacCad renders each pose from the editable solids. The timeline leaves the saved cameras, assembly and motor untouched.

[MacCad](../README.md) · [Motion](assembly-motion.md) · [Photo Studio](inspection-and-exchange.md) · [MCP](mcp.md)

[Film from a moving camera](carrello.md#take-the-shot) to export the same 12 seconds from the bench and through the lens.

[Film two camera mounts in sync](cardano.md#take-the-comparison-shot). Open Cardano and choose **File → Export Animation… → Experience · compare control** for an eight-second split screen.

## Film Tempesta

[Watch the 40-second film](assets/tempesta-film.mp4) · [Download the 12-second practice timeline](../Examples/videos/366-cinema.json) · [Explore Tempesta](tempesta.md)

Try one continuous camera move on the superbike. The shot starts in **Nightfall**, closes in on the fork, pulls back as the panels separate and returns to the opening view. The six keys use the saved cameras and exploded layout in example **366**.

1. Save `366-cinema.json` from the link above. In MacCad, open **Help → Example Gallery → 366 Tempesta**. Keep the complete **Track** configuration.
2. Choose **File → Cinema Timeline**, then **Timeline → Open JSON**. Select the downloaded file. Scrub from **2 to 4 seconds**. The camera holds on **Caliper** while **Drive cycle** advances from 0 to 0.25, compressing the fork by 48 mm.
3. Select **key 5**, the **Bodywork** view at **9 seconds**. Change **Explode** from **80%** to **45%**. The fairing stays closer to the chassis and the tank rises less. The saved view in the model keeps its original spacing.
4. Choose **Save Frame** to compare the result with the images below. Use **Timeline → Save JSON** to keep the edit, then **Export Movie** for the 12-second MP4.

| Original · 80% | Edited · 45% |
| --- | --- |
| ![Tank raised clear of the shock and fairings pulled away](screenshots/tempesta-explode-80.webp) | ![Same camera with the tank and fairings closer to the frame](screenshots/tempesta-explode-45.webp) |

To [replay through MCP](#replay-through-mcp), use `proofFrame: 215` for the frame nearest key 5 at 24 fps. Set `timeline.keys[4].explodedPercent` to `45` and request a second PNG at a new path.

## Direct the Argento camera

![Argento in the native Cinema Timeline editor with camera keys, drive, build and section tracks](screenshots/cinema-timeline.png)

[Watch the native 16-second loop](../Examples/videos/296-cinema.mp4) · [Download the editable timeline](../Examples/videos/296-cinema.json)

Open [Argento](../Examples/296%20Argento%20Rangefinder.maccad), choose **File → Cinema Timeline** and select **Timeline → Open JSON**. Load `296-cinema.json`. The first key uses **Cinema**, a separate lighting setup for animation. Recall **Argento** for the ray-traced still. The shot moves from the leather case into the exposed helicoid, follows the iris closing and rises over the release before revealing the complete assembly. The camera then retraces its path.

Select **key 3** and set **Explode** from 48% to 65%. Scrub to 1.84 seconds and watch the optical cell move farther away from the housing. Save a frame or export the modified loop. The saved Helicoid view in the model keeps its original spacing.

## Film Breguet

1. Open a copy of [Breguet](../Examples/collections/clocks.md#295-breguet-astronomical-clock). Choose **File → Cinema Timeline**. The first shot uses the first saved Studio view. Without saved views, the editor starts with the current camera and a moving light.
2. Select the **Chapter** key using the diamond or the **Key** menu. Set **Drive cycle** to 0.20 and **To next** to **Linear**. Select **Tourbillon** and set **Drive cycle** to 0.22. The train now moves only 2% of its cycle on this leg. Use **Time** on an interior key to give the move more screen time.
3. Scrub halfway from Chapter to Tourbillon. Choose **Add key** to copy the preceding camera and overrides at the playhead. Pick the Tourbillon camera for this key too. Set **Drive cycle** to 0.21. Give the two Tourbillon keys different focus offsets and try ƒ/2. The detail shifts through focus while the camera holds. Positive focus travels toward the lens.
4. Select **Atelier** and check that **Explode** is 100%. Select **Return loop** to travel back through the sequence without repeating either end frame. The displayed duration includes the return. The diamonds describe the outward journey.
5. Choose **Save Frame** for an HD PNG. **Timeline → Save JSON** preserves the editable cues separately. **Export Movie** renders a 1920 × 1080 H.264 MP4. Dense sections can preview more slowly than playback speed. The exported file uses the selected frame rate.

## Direct the shot

The first and last keys anchor the take. To delete a middle key, select it and click the trash can. The inspector controls the selected diamond. The scrubber previews any frame. The reset arrow removes an override.

| Control | What changes |
| --- | --- |
| Camera | The saved framing, lens, light direction, dome orientation, exposure, focus and explosion travel together. The first shot supplies the overall Studio treatment. Camera moves ease in and out. |
| To next | **Auto** eases the lighting and effects while the drive advances steadily. **Smooth** eases the drive too. **Linear** keeps drive and effects steady. **Cut** freezes the current pose until the next key. |
| Drive cycle | 0 through 1 maps to the entire saved motor motion or to **Compound turns** on the first compound input. Set matching values for a pause or decreasing values for reverse. A compound mechanism takes precedence over a motor. |
| Section | Choose the global axis and retained side. At 0% the section is off. At 50% it crosses the midpoint of the assembled bounding box. Caps follow the current motion and explosion. |
| Build | Reveal complete visible bodies. At 0% the first body remains as a base. At 100% all bodies are present. Under **Parts**, find a body and click **+** to put it first. Repeat in reveal order. Remaining bodies follow assembly order. The eye toggles glass for the entire movie. |
| Explode | Use the saved layout. Specify separate percentages on two keys to open or close the assembly. |

## Replay through MCP

The JSON file contains the options for `maccad_export_animation`. Add the document, revision, `mode` set to `timeline` and an absolute output path. Use the same model so the body and camera IDs still resolve. For a still, supply a zero-based `proofFrame` and a PNG path. Omit `proofFrame` for an MP4.

Try this sidecar in **Timeline → Open JSON** with a model in Studio, or pass the fields to MCP. It sweeps the light and exposes the middle of the assembly, then returns to the exterior.

```json
{
  "seconds": 6,
  "fps": 24,
  "timeline": {
    "returnLoop": true,
    "sectionAxis": "y",
    "keepPositive": true,
    "keys": [
      {"fraction": 0, "lightRotation": -40, "sectionPercent": 0},
      {"fraction": 0.6, "lightRotation": 15, "sectionPercent": 30},
      {"fraction": 1, "lightRotation": 55, "sectionPercent": 50}
    ]
  }
}
```

Supply 2–64 keys at increasing fractions from 0 to 1, at least one frame apart. Use 0.25–60 seconds and 12, 24 or 30 fps. Each key can also specify `viewID`, `curve`, `driveFraction`, `buildPercent`, `explodedPercent`, `focusOffsetMM`, `aperture` and `exposure`. Put optional `buildOrder` body IDs in `timeline`. Put `ghostBodyIDs` and `driveTurns` alongside `seconds`. Include `driveTurns` only for compound rigs.
