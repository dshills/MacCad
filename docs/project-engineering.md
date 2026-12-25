# Index a gear and review a linked project

[MacCad](../README.md) · [Open the Universal Dividing Head](../Examples/283%20Universal%20Dividing%20Head.maccad) · [Run the MCP workflow](mcp.md#review-a-project-with-mcp)

![The dividing head with a 37-tooth workpiece and a matching tailstock](../Examples/screenshots/283-universal-dividing-head.png)

## Set up the dividing head

Open **283 Universal Dividing Head**. Recall **Between centers** to see the scroll chuck holding the work arbor and the live center supporting the other end. **Service** separates the worm, wheel and spindle. **Attachments** shows the slotted faceplate, collet and drive dog.

1. Recall **Thirty seven**. Choose **Model → Drive Engineering… → Dividing Head**. Set the ratio to **40**, divisions to **37**, and circles to **27, 33, 37, 39**. The four editable circular Hole patterns contain 136 holes.
2. The crank needs 40/37 turns per cut. That means **one full turn plus three spaces** on the 37-hole circle. Count four pin positions including both ends. Advance to cut 13 to see the move wrap from 37 to 3.
3. Close the calculator. Choose **Run Compound Motion**, then **Reset** to pause at the start. Enter **37** in **Divisions** and select **Next cut**. The spindle advances by 360/37 degrees, about 9.72973°. The crank moves three spaces past its starting point. **Previous** steps back. Play at low speed to watch the full crank rotation.
4. Reset before exploring the other axes. **Steer** tilts this rig from horizontal at 0° to vertical at 90°. **Pitch** translates the tailstock quill by −0.5 mm per input degree. Try −12° for a 6 mm retraction. **Done** exits the preview.
5. Choose **Model → Engineering Project… → Configuration → Long drawbar**. Review the proposed spindle and apply. Its left end moves from X = −124 to −144 mm. The gear train stays in place. **Roll Back…** stages a return to the prior geometry. Use **Apply Project** to accept.

| Count spaces | See inside |
| --- | --- |
| ![Sector diagram showing three spaces](screenshots/dividing-head-index.png) | ![Exploded head, spindle and workpiece](../Examples/screenshots/283-service.png) |

The example uses a prescribed motion rig. It illustrates indexing and setup. The calculator checks ratios independently of the model. It does not move the sectors, verify gear mounting, retract the pin or test for collisions. The tailstock and loose tooling stay on the bench when the head tilts. [Compare equivalent circles or plan differential indexing](drive-engineering.md#index-a-universal-dividing-head).

## Change a source and all its occurrences together

Work on disposable copies of [245 Imperial Turret](../Examples/245%20Imperial%20Turret.maccad) and [246 Imperial Cartridge](../Examples/246%20Imperial%20Cartridge.maccad). Open both in the same MacCad instance. Use the original packages or Finder copies so their saved document identities still match.

1. In the turret, choose **Model → Engineering Project…**. The left column shows build order. Choose the cartridge and follow **Used by** to find its parent. If you see a missing or duplicate source, open the missing member or close the extra copy and reload.
2. Choose the cartridge again. Select **cap_height**, enter **7.6 mm | 8.6 mm** and click **Preview**. MacCad tries both without editing either document. It checks the saved requirements and ranks passing changes by the sum of the root assembly’s solid volumes. Overlapping solids count separately. Volume is not mass.
3. The 7.6 mm choice wins. Inspect the two assembly images and expand the turret row. All six cap screws should rise **2 mm**. Use the optional clearance field to check the whole root at its current pose. Empty skips that extra check. A value of zero still checks for overlaps.
4. Expand the changed assembly in the preview. Choose **Material…** on a cap screw to see the original and proposed body with its added volume. The comparison uses assembled coordinates, so movement can appear as both added and removed material. Choose **Apply Project**. The source and the turret advance together. If either changes while you review, reload and preview again. Existing drawing layouts remain associated. Reopen the drawing and export a new PDF to replace a previously exported sheet.
5. For a consistent reversal, choose **Roll Back…** in the same unchanged root and review the reverse proposal. Ordinary Undo remains specific to one document. The latest project transaction is reversible while all participating documents stay open and unchanged.

To change every matching independent parameter, enable **Match this parameter across designs**. The name and parameter kind must match. A locked target must be changed at its source. To refresh stale links after an ordinary source edit, preview with an empty formula.

[Edit the cartridge in context](assembly-motion.md#edit-a-cartridge-in-context) to see neighboring geometry. [Drill a stack](assembly-motion.md#drill-one-axis-through-linked-designs) to add coaxial through-holes in source coordinates. [Repair lost references](assembly-motion.md#repair-lost-solid-references) to map a replacement explicitly.

## Test a change against physical limits

![Engineering Project showing Chertan as the source of the Kraz adapter](screenshots/engineering-project.png)

Open copies of **233 Chertan Fixture Plate** and **234 Kraz Adapter**. In the adapter’s project sheet, select the fixture and change **pitch_diameter_1** from 78 mm to **76 mm**. The solids can rebuild but both saved pin checks fail. Try **77.8 mm**. The adapter’s linked **front_pitch** follows, and both designs pass. Inspect the change before applying. A saved requirement is only as comprehensive as the checks you authored.

## Keep a local branch

- **Save… → Checkpoint…** writes the current state to a new `.maccadproject` directory. Give the branch a name and keep the directory together. It contains a project index and a native `.maccad` package for each member. All sources must be open, rebuilt and current.
- Save **baseline** before a change and **tall caps** after it. **Compare…** reads a checkpoint of the same project, previews the differences and offers a checked restore. A changed membership or incompatible dependency order requires opening that project separately.
- **File → Open Project…** loads clean working copies from the directory. Close other copies of its members first. Checkpoints are independent snapshots. They do not track subsequent edits or merge branches automatically.
- Applying a proposal only changes open documents. Save them individually or make another checkpoint. Closing a project without saving loses unsaved work. A checkpoint preserves the original document IDs and revisions. It supports up to 128 documents.

## Open only the assembly

Keep an Imperial checkpoint from the exercise above. Close the two original documents, then choose **File → Open Lightweight Project…** and select the checkpoint folder. The turret opens using its accepted cartridge solids. MacCad leaves the source packages on disk. Motion, inspection and drawing views use the complete root model.

1. Open **Model → Engineering Project…**. Expand **Assembly detail and display cost**. Review the ten largest meshes by triangle count. These counts describe display geometry, not rebuild time.
2. Enter **30 mm**. Compare the new body and triangle counts and choose **Simplify**. This temporarily isolates bodies whose longest bounding-box side is at least 30 mm. Exit isolation or choose **Full Detail** to return. The parts list and saved geometry retain the small screws.
3. Choose **Resolve Source** and the cartridge, or **All Sources** for a deeper assembly. MacCad checks identity, revision and dependencies before rebuilding each requested source. Use **Reload Dependencies** after a manual open. Resolve the complete graph before a shared edit or export.

Lightweight mode defers the source documents, not individual solids inside the root. The index describes the saved checkpoint. Opening the root alone cannot verify the contents of deferred files. Keep each checkpoint intact and close duplicate working copies before resolving a source.

## Issue the drawings with the model

On a copy of [First Plate](../Examples/01%20First%20Plate.maccad), open a shop drawing, choose **Save Layout** and close the drawing. In **Model → Engineering Project…**, name the branch **Rev A**. Choose **Save… → Issue Workshop Package…** and a new folder ending in `.maccadproject`.

Open the folder in Finder. **Workshop** contains the parts list and both PDF and DXF for that saved layout. A saved assembly layout generates a multi-sheet PDF. In a linked project each source gets its own parts list if it has solids. File names use stable design IDs and revisions. Match them to names in `project.json` and to deliverables in `Workshop/index.json`. Drawing DXF exports the drawing page, not a sheet-metal flat pattern. Turning schedules and hole tables are PDF-only.

Change `plate_thickness` from **8 mm** to **12 mm**, then choose **Compare…** and select Rev A. The preview shows the proposed return to 8 mm, its volume and quantity changes and sheets to review. Close without applying to retain 12 mm. Issue **Rev B** to a fresh folder. Both revisions remain independently reopenable. MacCad leaves the earlier folder untouched.

The operation verifies current links, rebuilds, saved design requirements and drawing issues before the folder becomes available. A missing reference, incomplete parts list, unsupported drawing or concurrent model change can block the entire issue. Only saved drawing layouts are included. A changed body or layout flags drawings for review. The review does not monitor previously exported files or certify manufacturing compliance.

## Optimize linked parameters

Open copies of **245 Imperial Turret** and **246 Imperial Cartridge**. In the turret’s **Engineering Project**, select the cartridge and expand **Optimize linked parameters**.

1. Select `stop_gap`, enter **0.45 mm | 0.5 mm**, then choose **Add Choices**.
2. Select `cap_height`, enter **7.6 mm | 8.6 mm**, then add that row too.
3. Minimize **Bodies changed** and click **Optimize**. Inspect the four trials and the winning preview. Each trial starts from the same accepted design, checks the saved requirements and optionally checks root clearance. An unchanged trial cannot win. **Done** discards the proposed changes. **Apply Project** changes all affected documents together.

Choose **Volume** for the sum of root solid volumes, or **Mass** if every root body has a saved density. **Bodies changed** counts changed root occurrences, including metadata and pose changes. Ties retain input order. A search can include six parameters, twelve choices per parameter and 64 combinations in total. It explores discrete choices. It cannot infer conditions you did not specify, such as acceptable stress or interference between motion samples.

## Run the Leonardo grinder

![Helical tool, wheel face and feed nozzle](../Examples/screenshots/289-tool-point.webp)

In **Help → Example Gallery**, select **289 Leonardo Precision Tool Grinder** and choose **Save Project…**. In the saved folder, open both the [grinder](../Examples/289%20Leonardo%20Precision%20Tool%20Grinder.maccad) and its [wheel spindle](../Examples/291%20Leonardo%20Wheel%20Spindle.maccad) in the same MacCad instance. The grinder can open on its own with the last accepted cartridge.

1. Recall **Tool point**. Choose **Run Compound Motion**. Turn the drive through 30°. Set **Steer** to 90° to advance the table by 18 mm, rotating the cutter about 12.1°. **Pitch** at 40° turns the cross-feed dial and advances the saddle by 2 mm. Reset and exit. This is a prescribed kinematic demonstration with clearance at the cutter, not a grinding or safety simulation.
2. In **Model → Engineering Project…**, select the spindle, choose `bearing_width` and enter **22 mm**. Preview the change in both documents. The two bearing packs gain 4 mm each, taking up the same amount in their companion bushes. The spindle envelope stays fixed. Choose **Apply Project**. Save both documents together as a new checkpoint.
3. Return to the grinder. In **Drawing → Assembly Drawing…**, compare **A–A** through the work arbor, **C–C** through the wheel spindle and **E–E** across the workhead. The [original package](../Examples/drawings/289-leonardo-grinder.pdf) uses sampled general views and solid sections. The component register lists 18 mm race widths and 16 mm bushes. Close the drawing. In **Model → Engineering Project…**, choose **Save… → Issue Workshop Package…** and compare the last page with [the revised register](../Examples/drawings/289-leonardo-revised.pdf#page=86). Look for 22 and 12 mm in the **Size Y** column of rows 1622 and 1623.
4. Return to **Engineering Project** and expand **Assembly detail and display cost**. Set **15 mm** and choose **Simplify**. The canvas keeps 382 of the 1,631 bodies in the original design. The parts list still includes every visible and hidden component.

For automation use [the native MCP exercise](../Scripts/verify-grinder.py). It checks all 1,329,265 pairs at rest before and after the bearing change, three input changes, the linked race and bush lengths and the edited cartridge. Add `--drawings` followed by a destination folder to export both PDFs and check the revised parts lists. Use `--poses` to check four additional combinations. The script reads the joint transforms through MCP and places the moving groups in temporary copies. Each copy goes through the same assembly check.

| Drive | Steer | Pitch |
| ---: | ---: | ---: |
| 30° | 90° | 40° |
| 45° | −90° | −40° |
| 80° | −180° | 45° |
| 120° | 180° | −65° |

All four poses clear in the supplied grinder. The check samples specific positions. It cannot rule out interference between them.

## Find and adopt a saved revision

Keep multiple checkpoints side by side in one folder. Open the current project and choose **Model → Engineering Project…**. Select a source and choose **Find Revisions…**. Pick the containing folder. Expand **Saved revisions and where used** to see the branches, dates, saved revisions and assemblies that depended on this design, even when those projects are closed.

For example, keep Imperial’s original cartridge and the taller revision. In the taller turret, select the cartridge and preview adoption of the original. Check the six screws in the parent assembly. **Apply Project** restores the source design and rebuilds its dependents against your current project. Other branches stay untouched. Use **Roll Back…** to reverse the transaction before further edits.

MacCad reads the immediate project indexes in the folder, up to 256 at a time. It skips links and reports unreadable indexes. Older projects can identify a saved design without recording its consumers. An issue icon means a Workshop index is present. It does not verify those output files. Adoption requires the same design identity and direct dependencies. You can preview a revision from another parent project if those conditions hold.

## Run the Stradivari tool changer

[![The double-ended arm exchanges a reamer and face mill, then returns them](../Examples/screenshots/292-cycle.gif)](../Examples/292%20Stradivari%20Automatic%20Tool%20Changer.maccad)

Open **292 Stradivari Automatic Tool Changer** from **Help → Example Gallery**. Recall **Twenty four** to look down the indexer, then **Exchange** for a close view of the grippers. Choose **Run Compound Motion** and pause. Pick **Station 3**. The magazine indexes the reamer into the left gripper and returns the drive to the start of the cycle. Each of the 24 pockets has its own holder. Selecting a station starts a fresh demonstration.

| Cycle stop | What to look for |
| --- | --- |
| 0° → 15° | The pneumatic release strokes 7 mm before withdrawal. |
| 20° → 60° | Both holders descend 200 mm. The other 23 remain in the magazine. |
| 60° → 120° | The arm turns half a revolution while the slide dwells. |
| 120° → 180° | Both tools seat and the drawbar returns. The reamer is in the spindle. |
| 180° → 360° | The sequence repeats to restore the original tools. |

Choose **Play** to run continuously. Use a negative speed for reverse playback. **Done** returns to the assembled model. Recall **Service** to separate the spring stack, drawbar, bearings and arm. The [A3 drawing set](../Examples/drawings/292-stradivari.pdf) starts with the assembled views. Sheets 2–4 cut through the changer at Y = 65, the spindle at X = 285 and the magazine at Z = 417 mm. The component register follows.

### Find a passing edit

In **Model → Engineering Project…**, select **gauge** on Stradivari and enter **42 mm**. Choose **Find passing edit**. The saved width checks on the spindle and first magazine tapers each allow 37–40 mm. MacCad checks the original 38 mm, reports both failures at 42 mm and suggests **40 mm**. Inspect the comparison. Enter **39 mm** instead and preview. The 25 tool tapers, 25 necks, 24 sockets, 24 liners and spindle receiver change together. Apply and save a copy.

Repeat with the [Chertan and Kraz pitch exercise](#test-a-change-against-physical-limits). Select the source plate and enter **76 mm**. The linked checks lead to a **77.5 mm** proposal. Review both documents before applying. This search samples the path from one numeric value to another. A passing sample can miss an intervening failure or a better value elsewhere. The checks cover only the authored conditions and any requested clearance. Stradivari is a kinematic concept model. Its checks do not certify contact dynamics, tool retention or machining tolerances.

## Build a shared component array

![Murano pin tips](../Examples/screenshots/293-contacts.webp)

1. Open a copy of **01 First Plate**. Choose **Model → Engineering Project… → Shared component array** and select the plate.
2. For a matrix, enter **3** columns and **2** rows with X and Y pitches of **83** and **55 mm**. For a ring instead, enable **Around Z**, choose **6** stations and center **−120, 0 mm**. The source counts as one position.
3. Choose **Preview Array** and inspect the placements before applying. Change `plate_thickness` to **12 mm**. The six placements share the changed geometry. Each copy has its own component identity and placement.

Before creating the array, open **File → Parts List… → Purchasing…** and assign the plate a purchase price of **$12.50**. After applying the array, reopen Purchasing and check that six plates cost **$75**. Each station copies the seed’s face finishes and purchasing details. For a purchased assembly with several solids, select all its members to count one purchase per station. If you repeat only some members, those new solids appear as unassigned so you can price them separately.

Save the array and insert the entire model into another design as a reusable part. The inserted stations share their copied source. Editing that source changes the inserted array and leaves the original file alone. MacCad transfers face finishes when it can match a persistent face name or verify the same face geometry in the copy. Check the finishes on curved faces, because an unmatched one is left out.

Open [293 Murano](../Examples/293%20Murano%20Contact%20Array.maccad) to try a 100 × 100 field at 4 mm pitch. **Assembly detail and display cost** reports 10,000 components and one solid definition. Set **Minimum size** to **0** and **Show repeated components** to **1 in 10**. Choose **Simplify** to display the seed plus 1,000 repeated pins. **Full Detail** restores all occurrences. The display filter preserves the document and leaves unrelated parts above the size threshold visible.

The component ceiling is 10,000 including the root. Each array uses active bodies from a single component. A rotary seed must be untilted about world Z. Studio PNG can capture up to 10,000 solids. Assembly drawings and exchange formats have [separate budgets](inspection-and-exchange.md#share-a-large-assembly-as-a-step-set). See [MCP controls and examples](mcp.md#verify-a-tool-change).

## Compare design options

Open **295 Breguet Astronomical Clock** on a disposable copy. Compare a mahogany case and copper trim with lighter oak and polished chrome before committing to a finish.

![Breguet in its original brass and ivory alongside Midnight, Glacier and Ember with the same Studio lighting](screenshots/breguet-finishes.png)

1. Choose **Model → Compare Finishes…**. The sheet places the original alongside **Midnight**, **Glacier** and **Ember**. Each view shares the same camera, framing and lighting. Switch from **Gallery** to **Cinema** to check reflections on the dial and columns.
2. Choose **Preview Glacier**. Look for pale oak on the plinth and polished chrome where the clock had turned brass. Review the change in the workspace. **Cancel** restores the original. **Apply Plan** keeps the entire palette as one edit. Press **⌘Z** to undo it.
3. To change geometry and finishes together, ask an MCP client to compare a seven-spoke wheel and mahogany case with the original. Send the following to `maccad_design_options`, adding the active `document` and numeric `revision`.

```json
{
  "alternatives": [{
    "name": "Seven spokes",
    "dimensions": [{"name": "wheel_spokes", "value": 7}],
    "finishes": [
      {"from": "walnut", "appearance": "mahogany"},
      {"from": "turnedBrass", "appearance": "polishedChrome"}
    ]
  }]
}
```

Use the returned `reviewID`, the same document and revision, and `name: "Seven spokes"` in a second call. MacCad rebuilds the eligible choice and repeats the checks. Poll `maccad_plan_status` until ready. Review the changes, then use `maccad_apply_plan` or `maccad_cancel_plan`. To preview another option after canceling, compare again. A new comparison replaces the old review, and editing the design invalidates its results.

Each option can set up to eight independent, unlocked drivers in millimeters, degrees or unitless values. Finish selectors use the **original** active bodies, including hidden bodies. Give a source preset in `from` or an array of explicit body IDs in `bodies`. A body can match only once per option. The automatic palettes also group repeated polished custom finishes by color and metallic response. They leave transparent covers, rubber and one-off custom accents alone. Finishes control appearance, so changing brass to chrome leaves the assigned density unchanged.

The report measures visible assembled bodies. A missing density prevents a mass total. Saved requirements run on the original and every rebuilt option. Extra `requirements` add to them. Failed options remain available for comparison but cannot be previewed. **Rebuilt** means geometry rebuilt without a saved or supplied check. It gives no assurance of clearance or strength.
