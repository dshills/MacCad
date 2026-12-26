# Cardano and the five feedback benches · 0.52 preview

[Plan](../../specs/proposals/v0.52.0-cardano.md) · [Operator guide](../../docs/cardano.md) · [Workshop notes](../../docs/cardano-builds.md)

Use the hosted ExperienceTests, ExperienceStudyTests, ExperiencePanelTests, CompoundMotionTests and LearningGalleryTests. The optional environment variable `TEST_RUNNER_MACCAD_CARDANO_SHOTS` selects the full camera for the panel test and names an absolute directory for the native, compact and mounted captures. The normal panel test uses a small disposable Corsa rig.

Run the following after a Debug build. All six source manifests must stay byte-identical. To retain MP4 and PNG proofs, append `--output` and a new absolute directory.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-cardano.py --gallery
```

| Check | Evidence from the local run |
| --- | --- |
| MOD-150 | Passo tracked a shortened move and Mirino changed its commanded angular rate from 12 to 5°/s. Tests exercise integral saturation, direction reversal and variable sample spacing. |
| MOD-151 | The six rigs returned simulated joint feedback through MCP. Native tests exercised the current sample, control switch, draft retarget, cancel and restoration. |
| MOD-152 | Bilancia responded to a larger torque pulse. Quiete moved more at 3.6 Hz than at 8 Hz. Livella and Cardano reduced tracking error on each controlled joint. |
| MOD-153 | Across 48 Passo trials including 14 and 18 mm pitch diameters, the selected candidate reduced RMS error from 16.47 to 15.25 mm. Zero allowable current rejected all choices. Undo restored the program. |
| MOD-154 | An independent continuous 1 kg, 500 N/m suspension at 8 N·s/m supplied 401 synthetic samples. Starting at 5, the fitted value was 8.004 N·s/m. RMS residual fell from 0.1305 to 0.00018 mm. Save and reopen preserved the fit. |
| MOD-155 | The 1,773-body Cardano ran without stop events. The 481-sample movie comparison reported 12.08° rigid and 1.33° stabilized RMS angle from rest. Both runs start tilted. Decode the [native movie](../../docs/assets/cardano-comparison.mp4) as 192 full HD frames at 24 fps. Inspect the moving horizon, time and graph cursor. |

The measurements describe axis simulations and synthetic observations. No physical prototype or electrical protection system was tested.
