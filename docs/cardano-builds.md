# Cardano · Five bench builds and a camera stabilizer

[MacCad](../README.md) · [Experience and MCP](cardano.md) · [Shop drawings](shop-drawings.md) · [Print Studio](print-studio.md)

Make a carriage stop at a mark, a table stay level or a pointer return to zero after a load change. Each project isolates one design decision in Cardano. **Passo** is a good starting point with a straightedge and one encoder. **Quiete** needs no motor controller.

| Build | Change one thing | Watch |
| --- | --- | --- |
| [371 Livella](#371-livella) | Switch control off | The tray follows the base |
| [372 Passo](#372-passo) | Change the target from +54 to +30 mm | The commanded move shrinks from 108 to 84 mm |
| [373 Mirino](#373-mirino) | Slow the initial pan from 12 to 5°/s | Less of the chart passes through the lens before reversal |
| [374 Bilancia](#374-bilancia) | Increase the torque from 0.14 to 0.18 N·m | More holding current is needed |
| [375 Quiete](#375-quiete) | Change 8 Hz to 3.6 Hz | The payload moves more near resonance |
| [376 Cardano](#376-cardano) | Compare the two mounts at one instant | The sight moves relative to the picture frame |

## Prepare the first article

1. Open an editable copy in **Help → Example Gallery**. Recall the first saved view for the assembled mechanism or **Assembly** for the exploded layout. For the camera rigs, the large distant panel is the target. Recall **Lens** to face it.
2. Choose **Model → Experience**. Record the original run before changing a parameter. Save experiments to a separate document. See [how to compare runs and import measurements](cardano.md).
3. Close playback. Select a named part such as **Foundation**, **Slide** or **Slotted arm** and create a [shop drawing](shop-drawings.md#create-a-shop-drawing). Use an end view or a section to check cross holes. Export each custom solid separately. Use a scale print or a small clearance coupon to test hardware fits before making the full part.
4. Start with an unpowered mock-up. Fit the real bearings, shafts, fasteners and motor pilots to the measured parts. Transfer screw patterns from the hardware. Move through the intended range by hand and check the attachments, cable slack and stops. Repeat the checks under a representative dummy load before installing a camera.

All stock sizes below are in millimeters. Width and depth lie along X and Y. Z is up. Dimensions of a plate are measured from its center unless noted. The five benches share an 8 mm foundation with four Ø4.5 through holes, 13 mm in from each adjacent edge. Allow four M4 fixings, four feet, suitable attachment hardware and the sensors for the chosen build.

The files are editable prototype layouts. Visible screw heads, motor cans, electronics, wiring, indicators and bearing interfaces include simplified envelopes. Add the retention holes, threads, fit allowances and connectors for your parts. Where surfaces overlap within a module, treat its outer shape as the space reservation. A virtual motor is an equivalent torque model. The voltage limit, controller gains, load estimates and simulated readings are starting points for experiments. Select and verify the actual drivers, supplies and hardware separately. No physical test readings are supplied here.

## 371 Livella

[Open the leveling platform](../Examples/371%20Livella%20Leveling%20Platform.maccad) · [Leveling platform](../Examples/screenshots/371-livella.png)

Make a two-axis fixture that keeps a small work surface level.

- Cut a 258 × 178 foundation, two 12 × 52 × 89 uprights, a 192 × 144 × 16 cross frame with a 168 × 116 rounded window, and a 144 × 96 × 14 tray.
- Use two rotary drives, four Ø10 journals, bushings or bearings sized for the housings, two shaft encoders and a two-axis level sensor. The 10.2 mm model bores allow clearance around the illustrated shafts. Adapt the housings to your bearings.
- Set the uprights on X = ±111. Align both pivot axes at Z = 76 above the underside of the foundation. Fit the tray on the Y journals first, then fit the cross frame on the X journals. Keep the two shafts perpendicular. The tray has seven columns and four rows of Ø4.5 holes on a 20 mm pitch.

**Check the build.** Place a small level on the tray away from the central marker. Tip the support slowly by hand. With the output held level, the encoder must move opposite the support angle. Simulate the 9° pitch and 12° roll inputs and compare the tray reading with each encoder. Use the measured payload inertia when changing the fixture.

## 372 Passo

[Open the cable carriage](../Examples/372%20Passo%20Linear%20Carriage.maccad) · [Carriage](../Examples/screenshots/372-passo.png)

Build a 108 mm positioning test with one driven drum and a free idler.

- Cut a 246 × 102 foundation and two 15 × 74 × 35 supports. Set the support centers 200 mm apart. Fit two parallel Ø8 × 215 guide rods with centers 52 mm apart, 28 mm above the foundation underside. The four tall feet leave room for the motor below the plate.
- Use a 44 × 74 × 7 slide, two Ø8 bore bushings in carriers, two Ø5 spindles, matched drums, low-stretch cord, a tensioning mount, one encoder motor and two end sensors. Keep the carriage clamp on the negative Y run. The opposite strand passes freely underneath the slide.
- Feed the cord through the end windows. For equal diameters the nominal closed path length is twice the shaft spacing plus π times the pitch diameter. At 16 mm that is **450.27 mm**. Allow extra for termination and tension adjustment. The model shows pitch envelopes, straight runs and clamp position. Cut the grooves for the actual cord so its centerline follows the pitch diameter.

**Try a transmission change.** In Parameters set `drum_diameter` to 14 or 18 mm. Both drums and the two cable centerlines change together. The simulated drive has a separate **travel per turn**. Set it to match the new diameter. Update both rotary follower gains in the advanced program if you want the witness marks to agree. Retension the physical drive after a swap.

| Pitch diameter | Travel per turn | Follower gain, °/mm | Nominal loop |
| ---: | ---: | ---: | ---: |
| 14 | 43.9823 | 8.18511 | 443.98 |
| 16 | 50.2655 | 7.16197 | 450.27 |
| 18 | 56.5487 | 6.36620 | 456.55 |

**Check the build.** Set the center as zero. Verify unobstructed travel between −68 and +68 mm, then mark the origin and turn the drum once from center. Compare the actual displacement with the table. Measure at several positions to separate constant scale error from slip. The modeled carriage and payload total 0.42 kg. The proximity threshold is 15 mm from either stop.

## 373 Mirino

[Open the camera tracker](../Examples/373%20Mirino%20Camera%20Tracker.maccad) · [Pan and tilt head](../Examples/screenshots/373-mirino.png)

Combine a velocity-controlled pan drive with a position-controlled tilt drive.

- Use a 148 × 122 foundation, a 128 × 30 × 8 fork base and two 10 × 30 × 54 cheeks on centers 110 mm apart. The Ø8.1 cheek bores take the illustrated Ø8 trunnions. The four Ø3.4 flange holes are on a 20 × 18 pattern.
- Add a pair of rotary drives with encoders, a support bearing and an 80 × 39 × 50 dummy camera body. Leave room for the lens, control button and cables. Balance the pitch axis before coupling its drive.
- Set the vertical shaft at the foundation center. The tilt axis is 92 mm above the foundation underside. Center a target approximately 1.3 m ahead of the pivot. A straight line, a center cross and a few vertical marks are sufficient.

**Check the build.** Follow the rate trace as pan reverses at 2.7 s and requests zero speed at 5.4 s. Tilt steps to +7°, −6° and 0°. The head follows a programmed scan. The target is a visual reference for framing. No image-recognition system is required.

## 374 Bilancia

[Open the balancing arm](../Examples/374%20Bilancia%20Balancing%20Arm.maccad) · [Balance and pointer](../Examples/screenshots/374-bilancia.png)

Use a known lever arm to relate a change in mass to torque and current.

- Cut a 288 × 106 foundation, a 91 × 86 × 7 spine and two 48 × 10 × 85 brackets. Fit a Ø10 pivot at Z = 79 through the bracket centers on Y = ±29.
- Make two 116 × 24 × 8 arms. Each has a 94 × 6.5 slot centered 76 mm from the pivot. Fit a hub, rotary actuator with encoder, pointer, two M6 clamps and two stacks of trim weights. Place the stacks 98 mm either side of the pivot.
- Match the two mass moments on the unpowered pivot. The different finishes distinguish the sides. Weigh the finished parts and slide the stacks to bring the pointer to zero before coupling the motor.

**Check the build.** The simulated pulse runs from 1 to 3.5 seconds. An extra 146 g at 98 mm produces about **0.14 N·m** at horizontal and adds about **0.0014 kg·m²**. These are the two program entries. For a physical comparison use a secured test mass and separate unloaded and loaded runs. Compare the settled current at zero angle. The simulated torque is a constant pulse, so large angular departures will differ from a hanging weight.

## 375 Quiete

[Open the isolation bench](../Examples/375%20Quiete%20Isolation%20Bench.maccad) · [Suspension](../Examples/screenshots/375-quiete.png)

Measure how vibration gets through a passive suspension.

- Cut a 210 × 154 foundation and a 180 × 124 × 10 deck. Place four Ø8 guides on a 152 × 96 rectangle. Fit bushings to the four Ø12.1 deck holes. Fit the payload using the 76 × 56 pattern of Ø4.5 holes.
- Use four matched compression springs, guides, retainers, a damper and a payload block. Adjust the **complete suspended mass** to 1 kg. Place one motion sensor on the base and another on the payload.
- The model uses 125 N/m per spring, 500 N/m total, and 5 N·s/m total damping. At rest, gravity compresses the set by 19.62 mm. A spring at the illustrated 46 mm installed height therefore needs about 65.62 mm free length for this load. Check the supplier’s rate, usable travel, coil clearance and guide fit.

**Check the build.** Weigh the deck and measure the actual sag. Divide its weight in newtons by sag in meters to estimate the combined stiffness. Small free oscillations should be near 3.56 Hz for the nominal mass and rate. In Experience compare base and payload after the starting transient, first at 8 Hz then near 3.6 Hz. Use the measured acceleration or relative travel when comparing against the model. The displayed coils show the installed shape. Their individual turns stay rigid during playback.

**Practice correlation.** Import [the synthetic Quiete trace](../Examples/exchange/375-quiete-synthetic.csv). The reference calculation uses 8 N·s/m damping and the saved model uses 5. Compare the initial prediction with a damping fit. A lower residual here tests the calculation. Record a real trace to characterize a prototype.

## 376 Cardano

[Open Cardano](../Examples/376%20Cardano.maccad) · [Control and measurement guide](cardano.md)

The handheld concept brings the other lessons together. The lens center is the common pivot at **(2, 0, 32) mm**. The operator frame pitches about X, rolls about Y and turns about Z. The gimbal applies pan, roll and tilt in the reverse order. Each motor compensates for one matching disturbance. Angular error remaining on any axis changes the final picture.

Use **Assembly** to identify the power grip, outriggers, yaw stator, boom, roll bridge, camera tray and Argento payload. Set the camera balance on the removable shoe first. Balance the roll bridge next, then the complete pan assembly. Confirm cable and hand clearance throughout the intended motion with a dummy camera. The model does not infer those limits from the drive program.

For a reproducible comparison, recall **Cardano**, run Experience and switch to **Lens**. Compare the same instant with stabilization on and off. Save the base motion, all three gains for each axis, payload inertia and the time window with any result you report. The painted target is part of the editable scene. Its sight is fixed to the target, so compare the sight with the image center.
