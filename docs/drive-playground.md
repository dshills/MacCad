# Drive Playground · Turn the handle by hand

[MacCad](../README.md) · [Cam Designer](cam-designer.md) · [Timing tracks](motion-designer.md#read-a-motion-sequence) · [MCP](mcp.md)

[![Piccolo with a butterfly on the tip of its trunk](../Examples/screenshots/321-piccolo.png)](../Examples/321%20Piccolo%20Walking%20Elephant.maccad)

Piccolo marches in place. Two disk cams lift front and rear pairs of feet in turn. Follow the little brass handle under the stage. Each disk has a different outline at the same shaft angle.

## Try a quarter turn

![Drive Playground dial, contact readout and torque trace](screenshots/playground.png)

1. Open **Help → Example Gallery**, search for **321** and open a copy. Choose **Model → Drive Playground…** or search for **Drive Playground** with Command-K.
2. Drag the yellow handle around the dial or focus the slider and use the arrow keys. Cyan marks the shaft. Watch the mint contact mark between the roller and the cam. The mint path in the model tracks the selected roller center on its outboard face. Choose **Follower 1** at 80°. Its lift reads about **7.96 mm**. At 260° follower 2 takes its turn.
3. Choose **Play** and **Slow motion**. The display slows down without changing the rpm used to calculate forces. Pause to read shaft torque, lift, spring load and contact force. The vertical cursor marks the current position on the torque chart.
4. Open **Loads**, set **Slide stop** to **4 mm**, and choose **Apply and reset**. Advance the handle. The shaft stops just before the first sample that would exceed 4 mm. The red band marks the unreachable range. Restore the limit to 150 mm.
5. Choose **Done**. Under **Model → Parameters…**, increase `medallion_diameter` from 8.2 to 10 mm. The gold circle behind the jewel on Piccolo’s hat grows wider. Recall **Butterfly** in Saved Views for a closer look.

![Piccolo’s hat, embossed star and butterfly](screenshots/piccolo-butterfly.png)

## See a roller leave the cam

![Close-up of the two roller followers above the disk cams](screenshots/piccolo-cams.png)

Start again on a fresh copy. Set **Speed** to 600 rpm, **Mass per slide** to 0.5 kg, **Preload** to 0 N and **Spring** to 0.01 N/mm. Apply the settings. Look for orange intervals and select a **lost contact** entry in **Events**. The follower can keep rising as the cam slows. The roller turns red when detached. Compare with a slower input or a stiffer return spring.

Try [317 Doppio](../Examples/317%20Doppio%20Camshaft.maccad) for a constrained roller. With preload and spring at zero and gravity at −9.81 m/s², the outer wall of the blue groove catches its roller while the open disk cannot pull its follower back.

## Change the input

The drive selector changes the connection between the handle and the assembly. Each change starts a fresh sweep. **Reset** returns the handle and mechanism to the start with your current settings. **Done** restores the saved model and discards temporary settings.

| Drive | Try it |
| --- | --- |
| Crank | Turn directly or scrub backwards to inspect earlier positions. |
| Ratchet | With 12 teeth, move from 0° to 74° and back. The pawl holds the shaft at 60°. Pull again to advance another stroke. |
| Clutch | Clear **Engaged** to disconnect. Engage it and reduce the torque limit to see where it slips. |
| Escapement | With 12 teeth the pallet releases one 30° step each time the handle advances across a tooth boundary. |
| Spring | In **Loads**, set wind and torsional stiffness. Press Play to let the spring unwind. When its available torque falls below demand, wind it further or reduce the load. |

## What the study measures

- On supported Cam Designer stacks, the solver finds the roller center by following the normal offset of each cubic wall until it meets the slide axis. It ignores prescribed lift keys. The disk allowance of 0.04 mm and groove allowance of 0.18 mm are real clearances. A preloaded roller at rest therefore sits slightly below its nominal center.
- At each half degree the solver estimates the follower acceleration at the selected constant speed. Slide mass, gravity toward the shaft, dry slide friction and a compression spring determine the force needed from the wall. A wall can push but cannot pull. During separation the study integrates free travel until the next contact and omits impact forces and roller spin.
- The shaft torque combines external resisting torque with the work of the followers. The spring drive caps available torque by the remaining wind in radians times its torsional stiffness. The chart compares one forward sweep against torque and travel limits. Scrubbing in reverse revisits forward samples. These estimates exclude shaft acceleration, bearing losses and arbitrary collisions.
- The input devices are idealized connections. Other supported compound rigs retain their authored motion and use only the supplied external torque. Use the dedicated controls for calendar, machine and writing rigs.

Piccolo is a digital display model. The decorative parts can intersect. The driver and return springs are study inputs. No physical build, walking balance or toy safety testing is implied.

## Use the same controls through MCP

Use `maccad_drive_playground` in the full catalog or the `motion` group. Replace the document handle and current revision.

```json
{
  "document": "ID", "revision": 1, "action": "show",
  "device": "ratchet", "teeth": 12, "handleDegrees": [74, 0],
  "massKG": 0.12, "springNPerMM": 0.3, "preloadN": 1.5,
  "rpm": 40, "torqueLimitNM": 0.5, "detail": true
}
```

Check `pose.degrees` for 60, then inspect `pose.followers`, `peakTorqueNM`, `events` and the optional `firstStop`. Select the roller with the one-based `follower` argument. With detail enabled, `trace` follows that roller up to any travel or torque stop, `samples` includes hypothetical positions beyond a stop and `transforms` describes the reached pose. Use `inspect` or `close` without drive settings. Each `show` starts at zero and replays the supplied absolute handle positions. Use `analyze` for a fresh sweep without moving the preview. The [verification script](../Scripts/verify-piccolo.py) exercises the model on a disposable copy.
