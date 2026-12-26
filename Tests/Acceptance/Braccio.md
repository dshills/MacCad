# Machine Loads and Braccio

[Plan](../../specs/proposals/v0.53.0-braccio.md) · [Contract](../../specs/requirements/modeling.md#machine-loads)

Use RigDynamicsTests for analytical force, inertia, Coriolis, gyroscopic moment, spring, beam, search and lift-off checks. The examples use synthetic physical properties and loads. No prototype has been tested.

## Reproduction

Run the hosted suite. For an offscreen workspace capture set `TEST_RUNNER_MACCAD_BRACCIO_SHOTS` to an absolute output folder and select RigDynamicsTests. The ordinary test uses Corto. The capture variant uses the full crane.

After a Debug build, run the six studies on disposable copies.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-braccio.py --gallery
```

## Evidence

| Requirement | Check |
| --- | --- |
| MOD-156 | The off-center bore test checks the study’s centroid, mass and inertia against analytical geometry and the independent metrology path. On five development fixtures the maximum difference between those paths in peak effort was below 6 × 10⁻¹¹ N or N·m. The full crane’s original slow integration was stopped before completion and is excluded from that comparison. |
| MOD-157 | A rotating slide at mid-travel recovers the centripetal and Coriolis components and the gyroscopic torque from a non-diagonal inertia tensor. The quarter-time sample checks the axial inertial torque. |
| MOD-158 | A stationary 2 kg point at 1 m produces 19.62 N·m magnitude. Spring cancellation preserves bearing force. Vela peaked at 3.34 N·m assisted and 9.34 N·m unassisted. |
| MOD-159 | Changing Corto’s carriage material reduces its measured mass without editing the original. All six examples supply densities. The presets and effective densities are illustrative. |
| MOD-160 | Corto previewed 153 candidates. Albero lowered peak shaft bearing force to 20.74 N. Braccio’s 225 candidates included a 21.68 N·m solution with zero extra mass, a −225 mm slide and a +10 mm X pivot offset. Constraining the offset to zero selected −250 mm and 23.24 N·m. A 0.1 N·m limit rejected every fixed-pivot trial. |
| MOD-161 | The tests detect lift-off and excess beam deflection. Terna’s elbow crossed a 7 N·m limit at 1 kg and returned to 5.78 N·m with 0.5 kg. Braccio’s 6 kg payload raised peak elevation demand from 29.47 to 100.79 N·m. The panel and MCP show the overload at the corresponding pose. Save, reopen, clear and undo were exercised on copies of Corto and Braccio. |

On the local M4 Pro Debug build, the first 121-sample study of the 2,111-body crane took about 18–21 s including mass integration. With those geometric moments cached, a payload change took about 0.03 s and the 225-trial search about 0.7 s. These are observations through the headless MCP client, not release performance guarantees.

The integrated Debug run on the M4 Pro passed 2,398 tests with five opt-in skips and zero failures. The separate offscreen crane capture run passed 23 focused checks. Both `verify-braccio.py --gallery` and `verify-cardano.py --gallery` passed against the integrated build. The 381-model catalog validated and regenerating all twelve lesson manifests reproduced the saved data. These are local development checks.
