# Galileo · Drive the polar axis

[MacCad](../README.md) · [Open Galileo](../Examples/383%20Galileo%20Observatory%20Mount.maccad) · [ELab motor schematic](../Examples/exchange/383-motor.elab) · [Concept Studio](concept-studio.md)

Follow one motor from a 12 V schematic to an eight-degree slew of the telescope. MacCad includes the controller and the mechanical load. You can play the complete move without installing ELab.

## Watch the worm

1. Open a copy of **383 Galileo Observatory Mount** from **Help → Example Gallery**. Recall **Polar train** under Saved Views.
2. Choose **Model → Experience…** and press **Run**. Watch the worm turn against the wheel. At six seconds the right ascension axis has reached **+8°** and the worm has turned **−480°**. Switch **Control** between **On** and **Off** at the same instant to compare the move with an unpowered motor.
3. Rewind, choose **Setup → Control** and change **Initial target** from 8° to 4°. Choose **Apply to preview**, close Setup and replay. The worm now turns **−240°**. Choose **Done** to discard your trial.

One turn of the motor drives a 30:1 gearhead. A single-start worm drives the 60-tooth wheel, giving **0.2° per motor turn**. MacCad models this overall reduction with a follower for the worm. The gearhead is an assumed ratio. This single-axis test holds declination and the counterweight slide fixed.

## Exchange the drive with ELab

1. Reopen **Experience…**. In **Setup → Control**, turn off **Feedback control** and choose **Apply to preview**. This makes a constant-voltage test available. The comparison switch on the main panel instead removes drive power.
2. Under **Drive**, choose **Read ELab…** and open [383-motor.elab](../Examples/exchange/383-motor.elab). Check **12 V** and **0.2°/turn**. The schematic contains one unlocked brushed DC motor connected directly to a grounded supply.
3. Choose **Export load…**, select the same schematic as the template and save to a new filename. Open that new project in ELab. Run **200 ms** from rest. Expect about **1,206.14 rpm** and **0.31591 A** at the motor. **Done** in MacCad discards the constant-voltage preview.

The exported circuit carries the extra inertia and viscous damping reflected through the reduction. The feedback controller, gearing, stops and motion remain in MacCad. Do not import the loaded result back into the same rig, which would count the mechanical load twice.

## Reproduce the check through MCP

Use the document handle and current revision for each call. The saved drive is **axis 0** in the Experience program. It drives **joint 1** (right ascension), with **joint 0** following at −60 times that angle.

- Call `maccad_experience` with `{"action":"simulate","samples":601}`. The 8° controller uses proportional gain 18, derivative gain 0.6, no integral gain and a 12 V ceiling. The simulation draws about **1.44 A** at peak and **7.29 J** over six seconds.
- To inspect both traces, use `maccad_experience_control` with `{"action":"compare","samples":601}`. For the 4° trial, copy the program from `maccad_experience` with action `inspect`, edit `axes[0].control.target` and pass the draft to `simulate`.
- On a disposable copy, use `maccad_experience` with action `configure` and a program without the control field. Call `maccad_experience_bench` with action `importMotor`, `axis: 0`, `travel: 0.2` and the absolute schematic path. Call it again with action `exportLoad`, the original `templatePath` and a new `.elab` path. Simulate a 0.2-second draft to compare motor speed and winding current.

The [verification script](../Scripts/galileo-motor.py) runs these checks on a temporary copy. From the repository root, use `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/galileo-motor.py`. Add `--agent /absolute/path/to/elab-agent --elab /absolute/path/to/ELab` to run the exported schematic in an independent ELab session.

## What the numbers mean

The script calls `maccad_machine_loads` twice with the same coupled move at different durations. Comparing the torques at the same quarter point cancels gravity and isolates inertia. For the original geometry this gives **0.97833 kg·m²** about the polar axis, including the geared worm. The saved drive uses that value and assumes **0.3 N·m·s/rad** of damping.

This is a balanced, idealized drive study. It omits gravity imbalance, backlash, gear losses, thermal limits and wind. Recalculate the inertia after changing the geometry. The numbers are simulated, with no physical motor rating or tracking accuracy implied.
