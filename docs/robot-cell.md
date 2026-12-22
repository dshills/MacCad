# Robot Cell

[MacCad](../README.md) · [Seven editable examples](../Examples/collections/robotics.md) · [Control through MCP](mcp.md#rehearse-a-robot-cell)

Follow a billet from the feed conveyor, through the machine door and on to the inspection station. Then change the motion and see where the arm runs out of room. Robot Cell is available in MacCad 0.42.0 and later.

[![Volta six-axis robot, conveyor, machine and inspection station](../Examples/screenshots/346-volta-industrial-robotics-cell.png)](../Examples/346%20Volta%20Industrial%20Robotics%20Cell.maccad)

[Watch the 22.4-second cycle at double speed](../Examples/videos/346-volta.mp4)

## Watch a handoff

1. In **Help → Example Gallery**, search for **Volta** and open a copy of example 346. Choose **Model → Robot Cell…** or click **Robot Cell** above the model.
2. Click **Play cycle**. Under **Guides**, set playback speed to **0.25×** for a close look at the fingers.
3. Pause and drag the timeline. At 1.5 s the wrist owns the billet. At 6.3 s the billet stays on the machine nest as the wrist moves away. At 9.8 s the door has closed. By 20.3 s the part rests between the inspection sensors.
4. Scrub backward across a release. The part follows the same path back onto the tool. **Done** returns the solids to their authored positions. The preview never bakes a pose into the model.

![Robot Cell timeline while the gripper carries the billet through the aperture](screenshots/robot-controls.png)

## Find the clearance limit

In **Jog**, set **Minimum gap** to **5 mm**. Click **Check** to sample the stored cycle at 128 times. Volta's closest modeled gap is about 9 mm. Repeat at **10 mm** and choose **First shortfall** to see which link needs attention. Red includes contact at the requested margin. Orange and yellow show decreasing proximity to that limit.

Pause the cycle. Use **Guides → Show reach** to see a cloud of sampled tool positions. Drag the tool target in the plane of the screen, or enter XYZ in **Jog** and choose **Plan**. Use **Hold tool orientation** to keep the target rotation fixed at the destination. Try a different starting pose with the joint sliders if the solver cannot find a solution.

**Play move** follows the proposed direct move or detour. Drag the slider to inspect it. The rewind button restores the saved cycle. Manual jogging and planning are temporary. For a permanent change, edit the joint values in **Setup… → Sequence**.

## Teach your own assembly

Open a solid model and choose **Model → Robot Cell…**. An unconfigured model opens directly in Setup. In a configured model, click **Setup…** to edit it.

| Page | What to enter |
| --- | --- |
| Arm | Add joints from the base to the tool. Choose rotation or linear travel, set each pivot, axis, limits and link radius, and assign bodies. Enter the tool center point (TCP). Use the coordinates of the assembly at zero, in mm and degrees. |
| Slides | Add independent travel for fingers, pallets and doors. Parent a finger to the last arm link so it rides with the wrist. Leave a door on ground. |
| Workpieces | Choose the solids and center of each load. A pickup tolerance checks the distance from that center to the TCP at wrist pickup. Assign each moving body only once. |
| Keepouts | Add named boxes around the fixed machine geometry. A link radius thickens the segment between adjacent pivots, or the final pivot and the TCP. |
| Cables & hoses | Attach both ends and any clamps to ground, a link or a slide. Set radius, minimum bend radius, slack and clearance. Copy relevant boxes into the line's own keepouts. |
| Sequence | Set the duration, joint and slide targets for each step. Optionally wait for a signal at the start, send a signal at the end, or hand a workpiece to a new carrier. Release it to ground to keep its world pose. |

**Check** in Setup validates the draft. **Apply & Preview** changes the document. Save the document to keep the setup. **Check** in playback evaluates motion over time.

Try a gate in [341 Cartesian Gantry](../Examples/collections/robotics.md#341-cartesian-gantry). Make the first step wait for `door`. Apply the setup and play. The program holds at zero until you click **Send door** and resume. Use **Guides → Reset external signals** to repeat. Signals stay set once sent. Seeking rebuilds the sequence from home using the current external inputs.

## Size a cable

![Cable route in Setup with a start point on ground and the end on a moving terminal](screenshots/robot-routing.png)

Open [343 Cable Drag Chain](../Examples/collections/robotics.md#343-cable-drag-chain). Scrub to 1.8 s. The terminal moves while the cable changes shape around the block. The chain plates illustrate the carrier. Only the terminal and cable move.

With **Fixed cut length** off, playback estimates one length for the cycle. **Check** reports a suggested length from its samples. Try a fixed 200 mm length and look for the first warning. Increase it and check again. A longer cable may need more space for a service loop.

## What the study covers

The planner checks link capsules against the specified fixed boxes along joint-space moves. It searches a limited set of detours. A failed search can still have a solution from another starting pose. The reach cloud samples joint travel and does not filter out obstructions.

The cycle and line checks sample time and can miss brief events. Moving fingers, doors, payloads, self-contact and exact solid surfaces need separate inspection. The spindle stroke demonstrates timing without cutting stock. This is a CAD rehearsal with no controller output or machine-safety certification.
