# Drive dynamics · Let a flywheel coast

[MacCad](../README.md) · [Connected Drive](connected-drive.md) · [Assembly motion](assembly-motion.md) · [MCP](mcp.md)

[![Fortuna’s great wheel and eight flyweights](../Examples/screenshots/332-fortuna.png)](../Examples/332%20Fortuna%20Flywheel.maccad)

Turn the 54-tooth great wheel. The 18-tooth pinion spins the opposite way, three times as fast. What happens when you let go of the handle?

## Run the flywheel

1. Open **Help → Example Gallery** and choose **332 Fortuna**. Recall **Weights** in Saved Views. One of the eight steel weights carries an ivory cap to mark the wheel angle.
2. Choose **Model → Connected Drive… → Dynamics**. Leave the motor at **0.1 Nm** and **Switch off at** at **2 s**. Choose **Calculate**, then **Play**.
3. Watch the speed trace. The train speeds up under power and coasts when power cuts out. Use **Slow** for one-eighth speed. Drag the slider to replay any instant. The cards report each shaft’s rpm and signed torque. Hover over a card to see shaft inertia and the count of bodies using the default density.
4. Choose **Done** and open **Model → Parameters…**. Increase `weight_diameter` from **10 to 18 mm**. Preview, apply and repeat the run. All eight weights grow. At cut-off the flywheel speed falls from about 160 to 150 rpm. The crank slows from about 53 to 50 rpm.
5. Try **1 Nm** of resistance per output. The motor stalls at rest. Then try **0 Nm** resistance, **0 Nm** dry friction, **0** viscous drag and **50 rpm** initial speed. Set **Switch off at** to **0**. Scrubbing through time should show constant speed and stored energy.

**Static** returns to Connected Drive’s default steady-speed study. **Done** closes both modes. These settings belong to the preview. Parameter and density changes are saved with the model.

![Eight steel flyweights in Fortuna’s Weights view](screenshots/332-weights.png)

![Fortuna accelerating, followed by the coast after motor cutoff](screenshots/332-drive.png)

## Read the results

Each rotating shaft uses solid volumes and saved densities, with a configurable default of 7,850 kg/m³ when density is missing. Changing the visual finish alone leaves mass unchanged. MacCad estimates how mass is distributed around the shaft by integrating over each triangulated body. If the mesh volume disagrees with the solid volume by more than 5%, the study stops. This check catches poorly resolved shapes but does not bound the error in inertia. Use **Additional inertia** for a chuck or wheel absent from the model. The **Load override** replaces the resistance on just the selected shaft.

Each shaft’s inertia contributes to the input multiplied by the square of its speed ratio. On Fortuna, adding 0.001 kg·m² at the flywheel adds **0.009 kg·m²** at the crank. Resistance and dry friction scale with absolute speed ratio. Viscous drag scales with its square.

A signed motor torque acts until the cut-off time. Negative torque can brake an initially positive speed, then accelerate the train in reverse if enough torque remains to overcome friction. A resisting load alone cannot reverse a stopped train. At rest, **stalled** means the energized motor cannot start the train. A stationary shaft transmits no power. Static reaction torques are not resolved.

The model assumes rigid, fixed-axis rotors with one independent speed. Gear play, impact, translation, varying leverage, gravity, motor speed limits and strength are outside this study. Only the rotating solids assigned to the shafts count toward inertia. Avoid overlapping solids in those groups. Use [Connected Drive](connected-drive.md) for gear losses and backlash.

## Time a run through MCP

Use `maccad_dynamic_drive` in the `motion` catalog. Insert the current document handle and revision.

```json
{
  "document":"ID", "revision":1, "action":"analyze",
  "motorNM":0.1, "motorSeconds":2, "duration":6,
  "startRPM":0, "loadNM":0.002, "dragNM":0.001, "dampingNMS":0.001,
  "seconds":2, "samples":61
}
```

- `analyze` leaves the viewport alone. Read `inertiaKgM2`, `rotors`, `sample` and per-shaft `readings`. The optional `trace` spans the full duration, including both endpoints. The selected `seconds` controls the reported pose and readings. It defaults to the end for analysis and the start for `show`.
- Use `show` with the same settings to display the study. Use `seek` with `seconds` to scrub, `play` with optional `slow`, then `pause`, `inspect` or `close`. Request `detail` for world transforms. Negative `motorNM` or `startRPM` reverses direction.
- `sample.momentumNMS` is generalized momentum at the crank. Each `readings` entry gives signed momentum around that shaft’s own axis. Initial energy plus motor work equals current energy plus output work plus frictional losses.
- Try `"overrides":[{"joint":1,"addedKgM2":0.001,"loadNM":0.003}]`. Use zero-based compound joint numbers. Supply zero additional inertia to change load alone.
- Set `densityKgM3` to change the fallback, or `declared` to use saved ratios in joint order. For a geometry-derived train, use a single path of nominal spur meshes from the input to each shaft.

[Repeat the geometry, velocity, energy, overload and save checks on a disposable copy](../Scripts/verify-fortuna.py).
