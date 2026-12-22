# The Mechanical Toymaker

[MacCad](../README.md) · [Watch all eight toys move (16 s)](../Examples/videos/toymaker.mp4) · [Example gallery](../Examples/README.md) · [Make a carousel for Luna](toy-workshop.md) · [Fantasia](fantasia.md)

A quarter turn makes Freddie hop. Another brings him back to the pond. Eight editable studies show how a pair of links, a cam or a gear train can give a character its own way of moving.

Open **Help → Example Gallery** and search for the number. Work on a copy. In **Saved Views**, choose the toy’s name for the scene below, **Front row** for the silhouette or **Behind the scenes** to see the other side. Choose **Run Compound Motion**, pause, then scrub **Drive**. Close playback before editing **Parameters**.

**These are digital models for an adult to demonstrate.** The colored solids include overlapping decoration, exposed joints, small parts and pinch points. Some movements use programmed tracks or hinges without mechanical actuators. No physical toy has been built or safety tested. Keep the activity on screen with children.

## 308 · Freddie the Frog

[![Freddie over a lily pond with his knees folded](../Examples/screenshots/308-freddie-the-frog.png)](../Examples/308%20Freddie%20the%20Frog.maccad)

Watch the green shins rotate in opposite directions. The upper links cancel the sideways travel so the crown stays level. At **90°** the crown has risen about **10.4 mm**. Compare **270°** to see the knees spread wide. Change `pin_diameter` from **4.4 to 5.2 mm** and look at the brass pivot just above the pond.

## 309 · Bella Butterfly

[![Bella with four brightly colored wing panels and eye spots](../Examples/screenshots/309-bella-butterfly.png)](../Examples/309%20Bella%20Butterfly.maccad)

At **90°** the two wing hinges have turned **22°** in opposite directions, raising both tips. At **270°** both tips dip. The wheel and wings share a clock, with each hinge programmed separately. Reduce `pupil_diameter` from **9.6 to 9 mm** to reveal more color around the dark centers of the four wing spots.

## 310 · Dino Walk

[![A green dinosaur on paired walking linkages](../Examples/screenshots/310-dino-walk.png)](../Examples/310%20Dino%20Walk.maccad)

Each side has a chassis, three cranks and two couplers. Each red bar stays level as the crank pins orbit. Compare **0°** and **180°**. The near boots rise **12 mm** and the far pair drop the same distance. The dinosaur steps in place. Reduce `knee_diameter` from **8 to 7 mm** to shrink the dark discs above the green legs.

## 311 · Peekaboo Bunny

[![A rabbit with a red bow popping out of a plum top hat](../Examples/screenshots/311-peekaboo-bunny.png)](../Examples/311%20Peekaboo%20Bunny.maccad)

Hide the **Top hat** body in the browser. The eccentric wheel carries a pin **12.5 mm** off center. Its horizontal slot lets the pin travel sideways while the follower rises and falls. Compare **90°** to **270°** for **25 mm** of vertical travel. Increase `stem_diameter` from **10 to 13 mm** to thicken the stem under the rabbit.

## 312 · Ellie Elephant

[![Ellie wears a red fez above a curling blue trunk](../Examples/screenshots/312-ellie-elephant.png)](../Examples/312%20Ellie%20Elephant.maccad)

At **90°** each joint in the trunk bends **12°** relative to its parent. Five bends add up to **60°** at the tip. Follow the brass pins back to the head as Ellie waves her ears. Reduce `medallion_diameter` from **16 to 14 mm** to shrink the gold pendant beneath her chin.

## 313 · Little Locomotive

[![A teal steam engine with three red driving wheels and a blue connecting rod](../Examples/screenshots/313-little-locomotive.png)](../Examples/313%20Little%20Locomotive.maccad)

The long blue rod stays parallel to the rails as three wheel pins turn together. The front pin also slides in a vertical slot, pushing the piston rod horizontally. At **90°** and **270°** the rods have traded positions, moving **12 mm** each. Widen `lamp_diameter` from **16 to 18 mm** to give the headlamp a larger cream lens.

## 314 · Ocean Adventure

[![Three swimming fish above a blue wave with brass portholes](../Examples/screenshots/314-ocean-adventure.png)](../Examples/314%20Ocean%20Adventure.maccad)

The fish ride three tracks sampled at **15°** intervals, with **120°** between neighbors. At **90°** the orange fish has risen **7 mm**. Watch the tails complete two beats per turn. The tracks interpolate between samples. They do not enforce continuous pin contact. Increase `glass_diameter` from **8 to 9 mm** to widen all nine dark portholes.

## 315 · Grandpa’s Carousel

[![Six pastel ponies under a striped red and cream canopy](../Examples/screenshots/315-grandpas-carousel.png)](../Examples/315%20Grandpa%E2%80%99s%20Carousel.maccad)

Pause at **45°**. Three horses have risen **9 mm** and the other three have descended **9 mm**. At **135°** they trade places. Hide **Platform**, **Balustrade** and **Parquet** to inspect the planetary set. The fixed 54-tooth ring and 18-tooth sun give four sun turns per platform revolution. The horse lifts are independent programmed slides. Increase `cap_diameter` from **16 to 19 mm** to broaden the gold cap beneath the roof beacon.

## Try the same exercise through MCP

Use the [MCP guide](mcp.md#connect-a-client) to connect the full catalog. Open a copy of **315**, then call `maccad_compound_motion` with the document and current revision.

```json
{"document":"ID","revision":1,"action":"show","angleDegrees":45,"detail":true}
```

Match the six **Pony** body IDs to their transforms. The Z translations alternate **+9** and **−9 mm**. Call the same tool with `action: "close"` before using `maccad_set_parameters` for the cap edit.

[The verification script](../Scripts/verify-toymaker.py) opens disposable copies, recalls the three views, checks six poses including cycle closure, measures the edited diameters and reopens every model. Run it with the current development build. [The generator](../Scripts/toymaker.py) writes fresh packages to a directory of your choice.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-toymaker.py
```

## Record your own show

[The Toymaker film](../Examples/videos/toymaker.mp4) gives each study two seconds in its saved Studio view. Watch for the horse poles at the end. A half-turn of the platform completes one full bounce.

Use [the film script](../Scripts/toymaker-film.py) with FFmpeg and ffprobe installed to record the set again. MacCad renders the eight 1080p shots. FFmpeg joins the H.264 streams without re-encoding. Choose a fresh output path.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/toymaker-film.py .build/my-toys.mp4
```
