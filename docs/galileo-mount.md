# Galileo Observatory Mount

[Open the editable mount](../Examples/383%20Galileo%20Observatory%20Mount.maccad) · [Get the base drawing](../Examples/drawings/383-observatory-base.pdf) · [Run the motor experiment](galileo-motor.md)

![Galileo’s refractor, polar and declination stages, counterweight slide and controller in MacCad](../Examples/screenshots/383-galileo-mount.png)

Can you fit this telescope in a **720 × 580 × 720 mm** enclosure and keep the assembly below **42 kg**? In the v0.55 development build, open **Help → Example Gallery**, search for **383** and choose **Save Project…**. Open the saved model. The base drawing and ELab schematic are beside it in the new folder. The older Galileo reflector is a separate project.

## Compare four designs

Open **Model → Concept Studio**. Turn off **Vary finishes** to keep the surface treatments the same. Rank by mass. The workshop brief covers the whole assembly, including hidden parts. With everything visible, the original weighs an estimated **40.32 kg** and measures **709 × 536 × 678.6 mm**.

| Configuration | Estimated mass | What to investigate |
| --- | ---: | --- |
| Expedition | 36.88 kg | Shorter shade, lighter counterweight and a 78 mm objective |
| Survey | 37.96 kg | Shortest shade and smallest objective |
| Deep sky | 41.31 kg | The 130 mm shade puts the depth 2.4 mm over the limit |
| Meridian | 43.30 kg | The 132 mm counterweight and larger pier exceed the mass budget |

[Refine Expedition](concept-studio.md#try-a-shorter-shield) to **44.2 mm** of shade. Preview the complete assembly, apply it, then undo to return to the original before the following checks. Mass uses assigned densities. These comparisons say nothing about the optical quality or balance of a particular combination.

## Review the design

Select **Pier barrel** and open the [Engineering Toolbox](engineering-toolbox.md) to inspect the 148 mm outside diameter. Then open **Model → Engineering Dashboard**. Read the mass, assembled size and tooling checks. **My Workshop** sets those limits. **Design Checks** holds separate engineering requirements. An empty set stays unchecked.

![Engineering Dashboard in MacCad](screenshots/galileo-dashboard.png)

Enable **Include static interference** for an all-body check at the authored position. The example contains 460 active bodies. A complete check covers 105,570 unique pairs, including pairs eliminated before a solid probe. This check does not sweep the moving mechanism.

[Compare the base PDF](drawing-verification.md) with **Observatory base**. The dashboard records the most recent comparison in this session with the PDF digest. Change `pilot_diameter` from 72 to 72.5 mm and reopen the dashboard. The drawing row becomes **Stale**. Check the same PDF again and the row flags one discrepancy. Select **File → Design History → Changes** to [compare, branch or restore](revision-history.md).

The drawing result covers the recognized callouts on the selected body at comparison time. Reopen the PDF if the file changes. The dashboard never watches external files. A missing requirement, incomplete check or stale drawing keeps the overall result in review unless a failure takes priority.

## Put the axes in motion

![The worm drives and focus assembly in MacCad’s Polar train view](screenshots/galileo-polar-drive.png)

Recall **Polar train** for the worm drive or **Assembly** for the exploded groups. [Run the controller](galileo-motor.md) to move only the polar axis. In **Machine Loads**, simulate the separate six-second coupled move. Right ascension rotates 8°, declination rotates 16° and the balance carriage moves 30 mm. Each worm follows its wheel at 60:1. These are prescribed motions and model envelopes. The example omits internal wiring, detailed bearings and gearhead internals. It is a design study, not a certified telescope drive or a fabrication drawing set.

## Inspect the other side in MacPoly

Start a [Live Link](macpoly.md) with motion enabled. In MacPoly, load the link into an empty scene and choose **Studio Preview → Landscape**. The exported sequence contains 97 frames and moves the telescope, drive train and ballast. This is the coupled motion, separate from the controller experiment. Check the rear polar scope and the focusing knobs from this angle.

![The same Galileo mount from behind in MacPoly Studio Preview](screenshots/galileo-macpoly.png)

## Run the review through MCP

Use `maccad_examples` with `{"action":"copy","example":383,"directory":"/absolute/directory"}` to get the model, PDF and schematic. Pass the returned path to `maccad_open_document`. Pass the working document handle and current revision where required. Use the full catalog for the complete exercise.

| Step | MCP operation |
| --- | --- |
| Find an action | `maccad_engineering_toolbox` with `group` set to `check` and optional `search` or `readyOnly` |
| Choose a variant | [Compare, refine and preview](concept-studio.md) with `maccad_concept_studio`, then review and apply the plan |
| Protect intent | [Read changes and pin a note](revision-history.md) using `maccad_changes` and `maccad_preserve_intent` |
| Evaluate | `maccad_engineering_dashboard` with `interference` set to true. Inspect each row’s state, detail and follow-up tool |
| Recheck the drawing | [Run verification](drawing-verification.md) with `maccad_verify_drawing`. Save a separate report and reread the dashboard |
| Keep alternatives | `maccad_save_revision`, `maccad_compare_revisions` and `maccad_restore_snapshot_copy` |
| Move and present | `maccad_experience`, `maccad_machine_loads` or [MacPoly Live Link](macpoly.md) with `motion` set to true |

[The headless exercise](../Scripts/verify-galileo-mount.py) runs the design review on disposable copies. From the repository root after a Debug build, run `python3 Scripts/with-maccad-scratch.py python3 -B Scripts/verify-galileo-mount.py`.

Add `--poses` to check four additional positions on disposable geometry. To include the motion transfer and studio render, use `--macpoly /Applications/MacPoly.app/Contents/Helpers/macpoly` instead. Both exercises leave the source model alone.
