# Argento · a mechanical rangefinder

[MacCad](../README.md) · [Watch the 16-second film](../Examples/videos/296-cinema.mp4) · [Editable camera](../Examples/296%20Argento%20Rangefinder.maccad) · [Example gallery](../Examples/collections/products.md#296-argento-rangefinder) · [MCP](mcp.md)

![Argento with a brushed titanium shell, black leather and a black lens barrel](../Examples/screenshots/296-argento.png)

Open **296 Argento Rangefinder** in **Help → Example Gallery**. Recall **Argento** in **Saved Views** for the photograph above. Choose **Couture** for a warmer light from the opposite side. **Portrait** places you on the optical axis. **Atelier** separates the lens and film transport.

| Signature | Calibre |
| --- | --- |
| ![Raised script, compass rose and saddle stitches](../Examples/screenshots/296-signature.webp) | ![Graduated brass scale, ruby index and fluted focus collar](../Examples/screenshots/296-calibre.webp) |

Recall **Signature** to see how the maker’s mark is built. Return to Model, find **Maker flourish** in the navigator and hide it. The curved underline disappears while the script stays put. Show it again. The lettering, compass rose and dial marks are individual solids.

Switch to **Calibre**, open **Run Compound Motion** and scrub from **0°** to **70°**. Follow the red index as it rotates past the fixed scale. The front optical cell moves forward while the camera body stays still.

![The camera separated along its optical axis with the winding mechanism lifted above the shell](../Examples/screenshots/296-atelier.webp)

## Take a picture in ten seconds

Recall **Optics**, choose **Run Compound Motion** and set the speed to **6 rpm**. Press **Play** to watch a full cycle. Pause and use **Cycle stops** to compare the positions below. The angles are positions on the master drive.

| Drive | What to look for |
| --- | --- |
| 0° | The 12 iris blades frame a 21 mm opening. |
| 70° | The focus ring has turned 72° and the optical cell has advanced 6 mm. |
| 145° | The iris has closed to 2.625 mm across the flats. |
| 170° | The red release has dropped 1.9 mm and the six shutter leaves cover the optical axis. |
| 185° | The shutter opens for the exposure. The aperture stays small. |
| 200° | The shutter closes again. |
| 306° | The winding lever reaches the end of its stroke. |
| 320° | The three winding gears complete a turn. The idler turns opposite its neighbors. |
| 360° | The camera is back in its starting pose. |

| Wide open · f/2 | Exposure · f/16 |
| --- | --- |
| ![Wide aperture viewed along the lens axis](../Examples/screenshots/296-optics.webp) | ![Twelve leaves narrowing the aperture around the center](../Examples/screenshots/296-stopped-down.webp) |

The three plano-convex elements have measured gaps of 0.0267, 0.0343 and 0.0366 mm to their seats in the model. The 42 mm marking gives the nominal focal length. Divide 42 by the f-number to reproduce the two target openings. The example illustrates mechanical travel with timed joints. It does not simulate film exposure, prescribe a corrected optical system or establish manufacturing tolerances.

## Inspect the film transport

Recall **Atelier** and look behind the front casting. The sprocket drum meets the flat film strip tangentially. The two tooth rows straddle the strip where perforated margins would run. The strip stays still. The spools, gears, lever and ratchet follow timed tracks, so the model does not simulate film tension, tooth engagement with perforations or a spring-loaded pawl.

The verification command below includes `--cycle` to repeat the clearance checks. At home, MacCad checked 93,560 pairs involving 80 selected parts against the assembly. Then it checked those parts against one another and 47 nearby bodies at 27 drive positions, including intermediate shutter and winding positions. No positive overlap was detected in those checks.

| Pair | Measured clearance |
| --- | --- |
| Adjacent iris leaves and adjacent shutter leaves at home | 0.04 mm between layers |
| Rear iris leaf to front shutter leaf at home | 4.24 mm |
| Release stem to liner at home | 0.20 mm |
| Winding lever to counter hub at home | 0.233 mm |
| Film to guide and pressure shoe at home | 0.13 mm and 0.23 mm |
| Sprocket drum to film and spindle to gear bore | 0 mm at home, intentional contact |
| Two winding gear meshes | 0.0376 mm minimum across sampled positions |

These checks cover selected parts and positions. They cannot exclude contact between samples or elsewhere in the assembly.

## Extend the hood without moving the glass

Choose **Done** and recall **Helicoid**. Trace one gold thread on the inner sleeve. Fifteen starts at a 2 mm pitch give a 30 mm lead. One fifth of a revolution therefore produces the 6 mm focus stroke.

![Gold thread starts on the focus sleeve with the black collar separated](../Examples/screenshots/296-helicoid.webp)

1. Recall **Argento** to bring the assembly back together. Return to Model.
2. Choose **Model → Parameters…** and change `hood_depth` from **4.5 mm** to **9.5 mm**. Preview and apply.
3. Inspect the front of the lens from the side. The hood grows by 5 mm and the dark lip and all three concentric inlays move with it. The glass and the lettered name ring stay put.
4. Press **⌘Z** to restore the original length.

## Pick a finish

Press **⌘K**, open **Product Configurations** and compare **Notte** and **Cognac**. Apply one and recall **Argento** for the same framing. The maker's mark changes to ivory against the dark shell. To restore the original titanium finish, apply the **Argento** configuration. The three configurations also restore the 4.5 mm hood.

| Notte · black anodized metal and black leather | Cognac · brushed bronze and brown leather |
| --- | --- |
| ![Notte in the Argento Studio composition](../Examples/screenshots/296-notte.webp) | ![Cognac in the same Studio composition](../Examples/screenshots/296-cognac.webp) |

## Direct the camera through MCP

Open a disposable copy in [Live Preview](mcp.md#live-preview). Try asking your agent to “Show Argento looking straight through the lens. Pause before and during the exposure and show me which leaves move.”

1. List `maccad_saved_view` entries. Recall **Optics** by `viewID`.
2. Call `maccad_compound_motion` with the current `document`, `revision`, `action: "show"`, `angleDegrees: 170` and `detail: true`. Repeat at 185°. Compare **Shutter blade 1** and **Iris blade 1**. Only the shutter should turn between these two stops.
3. At each stop call `maccad_export_image` with `subject: "studio"`, `resolution: "hd"` and a new absolute PNG path. Finish with `maccad_compound_motion` and `action: "close"`.
4. To change finishes, use `maccad_list_configurations`, then `maccad_preview_configuration` with the chosen `configurationID`. Review before applying.

## Reshoot the film

Start with the [ten camera cues](../Examples/videos/296-cinema.json). Supply the JSON fields to `maccad_export_animation` along with the open camera's `document`, current `revision`, `mode: "timeline"` and a new absolute MP4 path. To see more of the gold threads, change `explodedPercent` in the third cue from **48** to **65**. Preview the effect with `proofFrame` and a PNG path before exporting the movie.

The [verification script](../Scripts/verify-argento.py) works on a copy. It measures the iris edges using the actual blade profiles and their reported transforms, checks the shutter and gear clearances, reopens each configuration, and tests the hood edit and undo. Use the [generator](../Scripts/argento.py) with a new output directory to recreate all 1,210 bodies and 2,420 features.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-argento.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app --cycle --renders .build/argento-views
```
