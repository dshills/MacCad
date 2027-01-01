# MacCad MCP control

[MacCad README](../README.md) · [Visual tour](whats-new.md) · [Spindle cartridge walkthrough](#spindle-cartridge-walkthrough)

An MCP client can build and edit solids, inspect geometry, change the viewport and export files. Choose whether to work together in the editor, watch a live preview or keep the desktop clear. Each connection launches its own copy of MacCad with its own documents and undo history.

**Build with Python.** [Use Script Studio](#script-studio) to review a generated model, compare sizes and export a batch through MCP.

**Compare designs.** [Review Galileo through MCP](galileo-mount.md#run-the-review-through-mcp). Read manual edits, preserve a requirement, compare four designs and return a measured drawing report.

**Work across two apps.** [Link Argento II to MacPoly](#link-argento-ii-to-macpoly). Adjust the palm rest and finish, extend the shade and check the returned surface before applying it.

**From a design brief to a Build Book.** [Run Officina through MCP](officina.md#run-it-through-mcp) to test motion, check a workshop brief, compare designs and export a manufacturing package.

Use [Machine Loads](braccio.md#run-the-study-through-mcp) with `maccad_machine_loads` to inspect the joint tree, simulate the move, compare ballast and pivot choices, preview a pose and save a study.

**Closed-loop control.** [Test Cardano and tune Passo](cardano.md#run-it-through-mcp) with `maccad_experience_control`. Compare synchronized traces, rank motor and transmission choices, fit a measured CSV and export a split-screen movie.

[Operate Carrello through MCP](carrello.md#run-it-through-mcp), change the voltage mid-shot, test reductions, import an ELab motor and export the view from the camera.

**Run a virtual production lot.** In the v0.59 preview, [use `maccad_production_run` on Veloce](virtual-production.md#run-it-through-mcp) to compare measured processes, replay a failure and test proposed changes on fresh builds.

## Connect a client

[Install MacCad](getting-started.md#install-maccad) in Applications. The app includes the server. Open **MacCad → Settings… → Agents** and choose [how MacCad appears](#choose-how-maccad-appears). Start with **Live Preview** to watch the model take shape, or choose **Review** to approve edits yourself. The choice applies when you set up or update a client. If your build predates the Agents pane, use [manual setup](#manual-setup).

| Client | What to do in Agents |
| --- | --- |
| Antigravity or Claude Desktop | Click **Connect…** and confirm the destination. Use **Update…** to change the command and arguments for an existing entry. |
| Codex or Claude Code | Click **Copy Command** and run it in Terminal with the client’s CLI installed. |
| Cursor | Click **Add in Cursor…** and confirm in Cursor. |
| Another agent | Click **Copy Settings**. If you already have servers, merge just the `maccad` entry into `mcpServers`. |

MacCad uses the executable shown in Settings. If you move the app, repeat setup from its new location. Direct setup keeps the other servers and saves the old file beside the original with a `.before-maccad` suffix. **Configured** means the file matches the selected mode.

Click **Copy Test Prompt**, restart the client and paste the prompt into a new chat. Expect the session mode and a count of open documents. Zero is normal. In [Antigravity](https://antigravity.google/docs/mcp/), check **Plugins → Installed → MCP Servers** for the server status.

Try asking **“Use MacCad to make a 60 × 40 × 5 mm plate with a centered 8 mm through hole. Show me the plate, then widen the hole to 12 mm.”** In Review, accept the proposals in MacCad. The plate should stay the same size.

### Manual setup

For earlier builds or manual setup, add a local **stdio** server named `maccad`. Set the command to the executable inside the app and pass `--mcp` for the standard editor. For clients that accept an `mcpServers` configuration, use this entry.

```json
{
  "mcpServers": {
    "maccad": {
      "command": "/Applications/MacCad.app/Contents/MacOS/MacCad",
      "args": ["--mcp"]
    }
  }
}
```

Reconnect the client and ask it to list the open MacCad documents using `maccad_list_documents`. An empty list is normal on first launch. If a model is open in another copy of MacCad, open a duplicate through the client. For a [development build](development.md#build-and-test), replace the command with the absolute path to `.build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad` in your checkout.

MacCad implements the [MCP stdio transport](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports). The server runs locally and requires no port or account. Use a client you trust with your designs. It can read model data and request edits, saves and exports. File tools take explicit absolute local paths. Save As and export require `overwrite: true` to replace an existing destination. Save to the document's own path uses MacCad's normal file conflict checks.

### Choose how MacCad appears

**Want MacCad to stay out of the way?** Choose **MacCad → Settings… → Agents → Headless**, update the client and reconnect. Click **Copy Test Prompt** and paste it into the client. The reply should say `headless`. Ask for an exported image to check progress without opening a window.

You can still click MacCad in the Dock to work in a separate editor. Your agent keeps running in the background. To inspect its work, ask it to save a copy and open that copy in your editor.

**Who is connected?** Look for the MCP badge in the title bar of an editor, drawing or Live Preview. It shows the name supplied by the connected client, or **Unknown client** if the client sends no usable name. Hover over a shortened name to read it. The badge identifies the connection. Check the preview controls for edit permissions. Disconnecting removes the badge from any editor left open.

For manual setup, set the server’s `args` before connecting. Save a profile for each way you want to work. Live Preview and pointing below require MacCad 0.32.0 or later.

| Mode | Server arguments | What you see |
|---|---|---|
| Headless | `["--mcp", "--mcp-mode", "headless"]` | MacCad keeps the desktop clear. Ask for a PNG or PDF when you want a progress check. |
| [Live Preview](#live-preview) | `["--mcp", "--mcp-mode", "preview"]` | Watch the build without taking keyboard focus. Choose **Point** when you want to guide a change. |
| Review | `["--mcp", "--mcp-mode", "preview", "--mcp-review"]` | Inspect proposed edits in Live Preview and approve them yourself. The test prompt reports `preview` for this mode. |
| Interactive | `["--mcp"]` or `["--mcp", "--mcp-mode", "interactive"]` | You and the agent can both edit in the full workspace. Refresh the revision after either of you changes the model. |

![Breguet in Live Preview with the Point button and revision counter](screenshots/mcp-preview.png)

**Read only** describes your view. The agent can still edit and save. Close a passive panel to stop watching. To require approval from the first edit, append `"--mcp-review"` to the Preview arguments. This replaces the retired `--mcp-mode collaborate` profile. The old argument fails with migration instructions so an old approval requirement cannot silently disappear.

The mode stays fixed until you reconnect. Headless and Preview reject window commands such as bringing the editor to the front or opening a drawing window. Export the drawing instead. To check the session, call `maccad_list_documents` with `{"compact":true,"includePresentation":true}`. The response adds `mode` and the number of open `previews`. Append `"--mcp-tools", "studio"` to any of the argument lists to limit the catalog.

Save the model before disconnecting. If a Headless or Preview connection ends with unsaved edits, MacCad keeps the last committed model for recovery on a normal launch. Unapplied proposals are excluded. Use separate copies when running two sessions on the same design.

### Load a smaller tool catalog

Leave `args` as `["--mcp"]` to load the full catalog. For [structural checks and load optimization](#optimize-maranello-under-load), choose either `studies` or `motion`. Use `motion` to include [assembly constraints](#solve-a-closed-mechanism) and [suspension studies](#study-bump-steer-through-mcp) in the same session. Change the arguments and reconnect.

```json
{"args":["--mcp","--mcp-tools","studies"]}
```

| Catalog | Use it to |
| --- | --- |
| `spatial` | [Calibrate photos and trace profiles](#trace-and-verify-a-photograph), drive master sketches and frames, route flexible components, sweep, loft, sculpt and analyze surfaces, edit faces, wrap lettering and render the result |
| `studies` | Open and review projects, find a driving dimension, run experiments, measure fit, preview edits, review changes, save and export results |
| `inspect` | Open an existing model, pick geometry, trace dependencies, measure and check clearances |
| `studio` | Compare finishes, set lighting and saved views, render images and export motion or interactive 3D |
| `drawings` | Prepare shop sheets, exploded drawings, parts lists and sheet metal output |
| `scripting` | [Script Studio](#script-studio), installed Python interpreters, model checks, compound motion and exports |
| `printing` | Plan multi-plate 3MF exports, inspect risks, save printer settings, generate gauges and preview maker operations |
| `plate` | Rebuild drilled STEP stock, match a revision, fit a bolt circle or design an adapter |
| `turning` | Import a STEP turning, reconstruct an editable shaft, check fits and export a drawing |
| `motion` | Synthesize crank-rockers, drive linkages, inspect loads and flexible components, study suspension, design indexers and gear trains, simulate drives under load, check travel and export animation |

To combine the studies and Studio tools, use `["--mcp","--mcp-tools","studies,studio"]`. Each command appears once. A focused session accepts only listed tools and limits the commands inside `maccad_preview_plan` to that same catalog. Misspelled or empty names stop startup. To use the full range of CAD operations, reconnect with `["--mcp"]`.

These presets control the tools offered to the client. They do not isolate files or restrict native window controls. Some include edits, saves and exports. Use a trusted client and explicit paths.

## Live Preview

**MacCad 0.32.0** · Try [Breguet](../Examples/collections/clocks.md#295-breguet-astronomical-clock) with its 955 bodies. Keep voice and conversation in your AI app.

1. Connect with `["--mcp", "--mcp-mode", "preview"]`. Ask the agent to open a disposable copy of Breguet and recall **Chapter**.
2. Ask **“Which ring carries the Roman numerals? Highlight it and bring it closer.”** The agent can frame **Chapter ring 5** and return to the previous view. The temporary color leaves the model, selection and normal exports alone.
3. If the highlight is right, ask for a **preview** of turned brass. Compare **Before** and **After**. In ordinary automation the agent can apply or cancel the plan. Newly built or changed bodies briefly light up in small groups.
4. To correct the agent or require approval, choose **Point** before asking for the change. Pin the ivory band beneath XII, then say **“Make this turned brass”** in your AI app. **Read by AI client** appears when the client fetches the mark. It is a receipt for the mark, not confirmation of an edit.
5. Compare the brass with the ivory. Check the numeral contrast, then **Accept** or **Dismiss**. **Undo last change** restores the prior finish. For a lighting comparison, ask for a cooler light without a pin.

| The AI highlights a possible target | You confirm the part |
| --- | --- |
| ![Chapter ring 5 highlighted in mint](screenshots/live-preview-highlight.png) | ![A numbered pin on the ivory chapter ring](../Examples/screenshots/295-live-pointer.png) |

**What the client sees.** A confirmed pointer shares the part identity, body bounds in mm, finish and frozen view with the connected client. It can also request the marked image. Only confirmed parts are eligible for a change. The pointer supplies context when you speak in chat. Pointing alone does not start a conversation or change the model.

### Mark the part you mean

- **Pin** confirms a visible face, edge or body. The first mark freezes the view and pose. Click again to replace the target. Shift-click or turn on **Add** to keep several. **Clear** withdraws the current pointer. Requests from your client keep their original evidence.
- **Circle** means **in this area**. Draw a loop around the moon dial and ask your AI app, “How could we make this area easier to read?” The amber loop shares the view and selects nothing. If the client suggests a part, look for a question mark. Choose **Pin this part** or **No**. To target a specific part, open **Choose parts** and click its name or use **Pin** directly. Only numbered parts count. Click a selected name again to remove it. The list samples visible geometry and can miss small parts.
- **Arrow** suggests parts at its ends. Confirm the names you mean. Ask for measurements or dimension changes in your AI app and include units.
- **Check fit** on two distinct bodies. The result measures nominal clearance and interference at the pinned pose. A proposed two-body edit also reports the candidate result. Overlap fails the check. Without tolerances a noninterfering pair has an **unavailable** fit verdict. Verify limits separately with the shaft and bore tools.
- In an **Interactive** MCP session, select geometry in the editor and choose **Model → Pin Selection for Agent**. **Model → Live Preview…** opens the review controls without pinning. Compare changes in the editor.
- The **Finishes** palette compares swatches locally on the pinned bodies. Click **Apply** for one undoable change. Choose **Done**, then use **… → Adjust lighting…** and drag Warmth or Exposure. The reset arrow restores the original rig.
- **Done** clears your mark and returns to the live model. **Clear** lets you point again. Replacing or clearing a mark prevents the client from starting a fresh request with the old pin.

| Your circle selects zero parts | The client suggests the lunar pin |
| --- | --- |
| ![The circle marks a region without selecting its parts](../Examples/screenshots/295-live-area.png) | ![A question mark over a candidate with No and Pin this part actions](screenshots/live-preview-suggestion.png) |

### Choose who can edit

**Point** switches this document to protected **Review**. Finishing a mark or closing the panel keeps that protection. After closing all requests, choose **Follow** and confirm to go back to ordinary automation. This option is unavailable when launched with `--mcp-review`. A client can inspect, reply and prepare a proposal. Only **Accept** in MacCad commits that proposal. **Observe** permits inspection and replies. **Autonomous** adds independent edits on explicitly granted parts. Pin the parts, choose **Allow confirmed pinned parts** and select individual operations. Open requests reserve their targets. To include another affected body, confirm it in a new request.

**Pause** cancels pending proposals and stops agent edits. Reads, acknowledgments and replies still work. Resume locally and request a fresh preview. Closing a protected panel also pauses edits. Reopen it from the Model menu in Interactive or ask the client to open the same saved document again in Preview. Use **… → Save a Copy…** before disconnecting. The request history ends with the connection.

### Client workflow

Use `maccad_live_preview` in Preview or Interactive. Ask for `status` first. The response reports the revision, highlighted bodies, framing, comparison, pointer status and whether the active mark was read. A highlight never creates an authorized pin. Use the body ID returned by the model, not the example name.

```json
{"document":"<document>","action":"focus","revision":1,"bodies":["<bodyID>"],"includeImage":true}
```

- `highlight` keeps the camera steady. `focus` frames 1–16 visible bodies. Both require the current revision. `fit` frames the whole model. Use `orientation` such as `"Front"` with fit or focus. `restore` returns to the original camera. `clear` removes the highlight. Motion respects Reduce Motion and `animated:false`.
- After reading an area, call `suggest` with the exact `areaID` and the one-based `candidate` position in `candidateNames`. A question mark appears on that part. The result still has zero targets. Wait for the designer to pin it, then read the new pointer.
- `before` and `after` show either side of a ready plan or lighting proposal. `includeImage:true` returns a PNG of the live model including highlights. Use `maccad_get_pointer` for frozen marks instead.
- In ordinary Preview (`permission: "follow"`) use `maccad_preview_plan`, wait for ready, compare and then apply or cancel. For protected requests follow the table below. Only the designer can create a pin, change permissions or accept a protected proposal.

Run these tools with the document handle returned by `maccad_open_document`. Copy IDs verbatim. A pin or request belongs to one document in one session.

| Tool | When to use it |
|---|---|
| `maccad_get_pointer` | Read before interpreting “here”, “this” or “these”. Use `includeImage: true` for the marked PNG. With `state: "area"`, discuss the loop only. The optional candidate names are hints. There are no targets or pin ID. Ask for explicit pins before editing. With `pointing`, use only numbered targets. With `empty`, ask the designer to point. Never infer targets from an earlier pin. |
| `maccad_request_for_view` | Start a view-only request with `text` and `operationID`. No pin is needed. This scope cannot authorize body changes. |
| `maccad_request_progress` | After acknowledgment, pass `requestID` and a short `text` update while working. |
| `maccad_list_requests` | Read permissions, pause state, revision and queue. For changes, pass the last returned cursor as `after`. |
| `maccad_request_from_selection` | For an instruction given in chat, pass the designer’s `pinID`, `text` and a unique `operationID`. Optional `dimension` takes `value`, `unit` and optional `current`. Use `supersedes` for an open request being corrected. |
| `maccad_get_request` | Supply `requestID` and optionally `includeImage: true` for an annotated PNG while the frame is retained. Closed requests keep metadata. |
| `maccad_acknowledge_request` | Mark the request Seen once the client has read it. Reading alone leaves it Queued. |
| `maccad_check_request_fit` | Read nominal clearance and overlap on a two-body request. |
| `maccad_reply_to_request` | Record the answer with `requestID`, `text` and `operationID`. Give the actual answer in your AI client. MacCad displays the status and leaves the model unchanged. |
| `maccad_propose_for_request` | Give the current `revision`, `requestID`, `operationID` and either plan steps or a lighting preset. Wait for local approval. |
| `maccad_run_autonomous` | Give the current `revision` and independent `steps` within the local grant. Check the resulting body IDs and revision. |

For the dial, pass this argument shape to `maccad_propose_for_request`. Replace the placeholders and revision with the values from the queue and confirmed target. Use a new operation ID for a new proposal. Reuse the same ID and payload to retry delivery.

```json
{
  "document": "<document>",
  "requestID": "<requestID>",
  "operationID": "dial-finish-1",
  "revision": 1,
  "steps": [
    {"command": "maccad_set_body", "arguments": {"body": "<bodyID>", "appearance": "turnedBrass"}}
  ]
}
```

In the full catalog, steps support `maccad_set_body`, `maccad_move_body`, `maccad_scale_body`, `maccad_set_extrusion_depth`, `maccad_edit_parameter` (set) and `maccad_edit_feature` (replace). For a gear, replace the gear feature with the desired face width and check the mating parts before accepting. For lighting, acknowledge a view request and send `"warmth": -40` in place of `steps`. Warmth ranges from −100 to +100 and `exposureEV` from −2 to +2. Alternatively send a lighting preset such as `"lighting": "amber"`. Submit one proposal at a time. After a revision change, read the queue again and rebuild the preview if the request is still valid. Direct writes, saved workflows and `maccad_apply_plan` cannot approve a request.

Tools-only clients can check `pendingRequests` after a call. Clients with resource subscriptions can subscribe to `maccad://collaborate/requests` and refresh on `notifications/resources/updated`. The resource reports queue summaries. Read the request for details. A notification does not guarantee that an idle agent will wake up.

## Operate a toolroom lathe

Open an editable copy of [Torricelli](../Examples/339%20Torricelli.maccad) with the full catalog, `--mcp-tools motion` or `--mcp-tools turning`. [The manual guide](toolroom.md) shows the corresponding controls and saved views. Each line below is one `maccad_toolroom` call. Add the open `document` handle and its current `revision` to each.

```jsonl
{"action":"inspect","detail":true}
{"action":"reset"}
{"action":"control","commands":[{"gear":1,"engagement":"thread","turns":1}]}
{"action":"control","commands":[{"engagement":"free"},{"wheel":"cross","wheelTurns":0.5},{"zero":"cross"}]}
{"action":"control","commands":[{"chuck":"independent","jaw":2,"openingMM":2}]}
{"action":"reset"}
{"action":"control","commands":[{"gear":1,"feed":1,"thread":0}]}
{"action":"check","samples":24,"clearanceMM":2}
{"action":"check","samples":24,"clearanceMM":15}
{"action":"cut","fraction":0.92}
{"action":"cut","fraction":1}
{"action":"manual"}
{"action":"close"}
```

The first move changes the two physical `readings` to 44 and 183.5 mm. A half-turn on the cross wheel reduces the first reading to 42 mm. Zeroing changes the relative `machine.axes` reading only. Selector indices begin at zero. Independent jaw numbers begin at one. A failed command rejects the whole batch.

- For a physical control, find a channel in `setup.bindings`, look up its joint by index in `joints` and pass a visible body from that joint as `bodyID` to `operate`. Include `wheelTurns` for a drag. Omit it for a click.
- Use `control` with `cutaway:true` in **Transmission** to expose the gears. `play` takes input `rpm`. `pause` freezes the pose. `inspect` returns the selected ratios, shaft turns, axes, hidden bodies and any `stopReason`. Request `detail:true` for world transforms and the full saved definition.
- The two checks return `clearance`. Expect 34 poses with no 2 mm violation, then a shortfall at 15 mm. Inspect `complete`, `issues` and `firstConflict`. Pass its `fraction` to `cut` to inspect that pose. Checks exclude stock, internal fits, inactive chucks and motion between samples.
- The final `cut` reports 750 spindle revolutions and a 45 mm thread. For playback set `play:true` and `seconds:16` on `cut`. Pause before using `maccad_export_image` with `subject:"viewport"` and an absolute PNG path. `manual` restores your prior hand settings. `close` restores the document view.

### Configure a drive

Author the joint tree first with `maccad_compound_motion`. Close playback before changing the setup. For an existing machine, take `setup`, `turning` and `readout` from a detailed inspection. Send all three back with `action:"save"` and `preview:true` to check a replacement. Omitted optional sections are removed. To try a plain shaft, set `turning.threadLength` to zero and the last step's `radius` to 13 mm. Apply with `preview:false`, read the returned revision and run the cut again. The final diameter is 26 mm. Only `save` and `clear` change history. Save the document to persist them.

A binding maps a joint to turns, travel in mm, or a selector detent. Its optional gain scales that quantity. Set each feed or thread row with either `mmPerTurn` or `tpi`. Turning uses the selected rows in place of the profile’s nominal feed and pitch. Position cylindrical stock along +X, with the tool at center height approaching from −Y. Use distinct body IDs for stock, moving tool group and obstacles. Supply 1–16 steps, each shorter and smaller in radius than its predecessor. Set the optional physical display rows with seven body IDs per digit in a–g order. The [live verification script](../Scripts/verify-torricelli.py) exercises both catalogs and leaves the original example unchanged.

## Program a mechanical instrument

> Open a copy of Bellagio. Check the clearance between marbles through a full turn. Take out the opening bass note, keep the treble, slow it to 105 bpm and export a movie with sound. Leave the original untouched.

Use the `motion` and `studio` tool groups. On a copy of [337 Bellagio](../Examples/337%20Bellagio.maccad), call `maccad_mechanical_score` with the current document handle and revision on each request.

1. Send `inspect` to read `program`, `report` and the body IDs in `cartridge`. Expect 112 notes, 20 rows and a 16-second cycle. `report.ballClearance` gives the smallest same-lane surface separation bound in millimeters, with the pitch and both zero-based steps. It is absent when no balls share a lane.
2. Send `compare` to try 80%, 100% and 120% of the proposed tempo. Each trial reports feasibility and the estimate or the rejection reason. Use `analyze` with a single proposed set of inputs to see strike speed, pitch, pin spacing, lift work and nominal starting time. These calls leave the revision unchanged.
3. Copy `program.notes` and remove just the entry with step 0 and pitch 60. Send the remaining array as `notes` with `bpm` set to 105. Use `preview` first, then `update` at the unchanged revision. Expect 111 pins and 111 circulating balls. Keep the returned revision. Updating requires an idle model.
4. Send `trace` with `timeSeconds` set to 0. Read the first event’s `strikeSeconds`, then trace that instant. The center of the falling ball reaches Z = 80 mm. Use `play` to start or seek. Sound is opt-in for live MCP playback. Pause or close with `maccad_compound_motion`.
5. Send `wav` and `midi` with separate absolute output paths. For a scored MP4 use `maccad_export_animation` with `mode` set to `compound`, `driveTurns` set to 1 and `sound` set to true. Omit `seconds` to use the score’s duration. For a moving camera choose `showreel` with saved view IDs. The supplied movie follows Bellagio, Cylinder, Cascade, Ivories and Bellagio.

To start from a blank document, try this request with the handle and revision from `maccad_new_document`. Use `build` in place of `preview` to commit the solids.

```json
{
  "document": "ID", "revision": 0, "action": "preview",
  "voice": "comb", "steps": 8, "bpm": 100,
  "notes": [
    {"step": 0, "pitch": 60, "velocity": 108},
    {"step": 2, "pitch": 64, "velocity": 76},
    {"step": 4, "pitch": 67, "velocity": 86},
    {"step": 6, "pitch": 72, "velocity": 102}
  ]
}
```

Use `marble`, `hammer` or `comb` for the voice. Instead of `notes` and `steps`, send `midiBase64` with a [constant-tempo MIDI file](assets/337-bellagio.mid). See [Mechanical Score](mechanical-score.md) for limits and physical assumptions.

For studies outside the instrument, use [`maccad_dynamic_drive`](dynamic-drive.md#time-a-run-through-mcp) for inertia, loads and coasting, [`maccad_flexible_motion`](flexible-motion.md#drive-it-through-mcp) for flexible drive geometry and [`maccad_acoustics`](mechanical-acoustics.md#reproduce-the-experiment-through-mcp) to measure, tune and audition resonators.

## Turn a rose engine

> Design six ways to cut a 12-petal pattern on a 38 mm dial. Show me the options before building. Keep the cam under 65 mm. Measure the actual cut and give me a view at half a turn.

Use the `motion` and `studio` tool groups. Start with `maccad_new_document` for a seven-body drive, or open a disposable copy of [331 Fiorentina](../Examples/331%20Fiorentina%20Rose%20Engine.maccad) for the complete lathe. Substitute the document handle and current revision on each call. Send this to `maccad_rose_engine`.

```json
{
  "document":"ID", "revision":0, "action":"compare",
  "diameterMM":38, "petals":12, "gearing":0, "lanes":3,
  "amplitudeMM":3.3, "widthMM":0.35, "depthMM":0.25,
  "loadN":6, "torqueLimitNm":2, "stockLimitMM":65,
  "pressureLimit":55, "objective":"balanced"
}
```

1. **Choose.** Read the PNG and the six ranked `candidates`. Only Crown fits that stock limit. It uses a 62.6 mm master with four lobes at 3× spindle speed. `analyze` returns numbers without the picture. To favor minimum diameter, torque or sampled tip error, change `objective` to `compact`, `torque` or `accuracy`. Use a 110 mm stock limit to see the other five standard cams pass. Each candidate lists its warnings. Top-level `feasible` refers to the selected rank.
2. **Check.** Repeat the same design inputs with `action` set to `preview` and `rank` set to 1. The native solid check reports about 18.239 mm³ removed and 3,362.900 mm³ remaining. The revision stays unchanged. Never commit a rejected design.
3. **Build.** Repeat with `build` for a new machine, `dial` for a standalone dial or `update` on an existing drive. Read the new revision and `result.dialID`. On a saved machine, `inspect` returns the pattern and body IDs. Use `trace` with `degrees` set to 180 for three centerlines in dial-local millimeters and about 9.120 mm³ removed. These two actions take no design inputs.
4. **Watch.** Recall **Diamond** on Fiorentina via `maccad_saved_view`. Use `maccad_compound_motion` with `action` set to `show` and `angleDegrees` set to 180. Call `maccad_export_image` with `subject` set to `studio` and an absolute PNG path. Close the motion session. For a movie, use `maccad_export_animation` in `showreel` mode with saved camera IDs and one drive turn.
5. **Change.** Preview and update the machine with `petals` set to 8, `gearing` to 2 and `depthMM` to 0.35. The dial and cam IDs stay the same. A depth-only update preserves the installed style. Supplying petals without gearing lets the solver choose a compatible ratio. Save and reopen the copy before exporting final geometry.

For loads and reversal, use [Connected Drive](connected-drive.md#run-the-study-through-mcp). Use [Ornamental Geometry](ornamental-geometry.md#drive-the-editor-through-mcp) for independent patterned solids and [Precision finishes](precision-finishes.md) to change surfaces. The [Fiorentina verification script](../Scripts/verify-fiorentina.py) exercises the workflow against a running MCP server.

## Invent a writing machine

Ask your agent to design a hand-cranked butterfly plotter for a 220 mm square bed, with M3 mounting, a 14 N resisting load per output and a 2 N·m torque ceiling. Allow a smaller drawing if the initial 48 mm design fails. Start with a new empty document and the `motion` and `studio` tool groups.

Send `maccad_writing_machine` the handle and revision from `maccad_new_document`. With no drawing input, the tool uses a butterfly.

```json
{
  "document":"ID", "revision":0, "action":"analyze",
  "widthMM":48, "samples":360, "compactM3":true,
  "bedMM":220, "forceN":14, "torqueLimitNm":2, "pressureLimit":75
}
```

1. Read all three `candidates`. At 48 mm even the lowest estimated peak exceeds 2 N·m. Keep all other limits fixed and try `widthMM:40`. With the default pressure ranking the first choice needs about 1.87 N·m and 220 mm of bed. `chordErrorMM` compares each cam edge midpoint with linear travel between endpoints. It does not measure total artwork error.
2. Repeat the 40 mm request with `action:"preview"` and `rank:1`. Check `feasible` and the unchanged revision. Repeat with `action:"build"`. Only build a candidate without warnings. The compact base adds four Ø3.4 mm clearance holes. The bed check covers individual discs and the base with margins. Verify the actual plate layout separately in [Print Studio](#plan-a-print-in-print-studio).
3. At the returned revision call the same tool with just the document, revision, `action:"trace"` and `degrees:360`. Inspect `point`, `penDown`, `nibID`, `camIDs` and the eight paths in `ink`. Add `path` set to an absolute writable SVG filename for a vector copy. The output is measured on the rebuilt profiles. Compare at 120° with `maccad_compound_motion` using `action:"show"`, `angleDegrees:120` and `detail:true`. Add the nib translation to [0, −102, 18] mm. Finish with `action:"close"`.
4. For a new drawing, supply exactly one of `text`, `svg` or `strokes`. Cartesian strokes look like `[[[0,0],[8,12],[16,0]],[[4,6],[12,6]]]`. SVG supports the [plain path subset](writing-machine.md#start-with-a-blank-document). Omit `compactM3` when replacing a cartridge. On a copy of Scrivano try `{"document":"ID","revision":1,"action":"preview","text":"CAD","widthMM":40}` with the current revision, then change the action to `update`. Trace again. The three body IDs stay fixed and the pen writes CAD.
5. For a native still, recall the **Signature** saved view on Scrivano. Show 360° with `maccad_compound_motion`, export a Studio image with `maccad_export_image`, then close playback. `maccad_export_animation` carries progressive ink through a compound movie or showreel.

The [repeatable stdio exercise](../Scripts/verify-writing-machine.py) uses `--stock` with a fresh directory to run the design search and save three plain instruments. Without that flag it checks disposable gallery copies. The [case generator](../Scripts/scrivano.py) accepts the stock and output directories as positional arguments.

| Related study | Tool | Recipe |
| --- | --- | --- |
| Timed paths and geared arms | `maccad_motion_designer` | [Set arrival angles and compare four mechanisms](inverse-design.md#reproduce-a-timed-stroke-over-mcp) |
| Contact, loads, crank and drive devices | `maccad_drive_playground` | [Inspect a ratchet and the reached pose](drive-playground.md#use-the-same-controls-through-mcp) |
| Seat selection, axle fit and illustrated kits | `maccad_construction_planner` | [Check an axle](construction-planner.md#mcp) |

## Design and time a mechanism

Use the full catalog or launch with `--mcp-tools motion,studio,printing` for design, playback, imaging and plate planning. Replace each document handle and revision with the current values. Each example uses a separate document.

### Fit a path

In a blank part call `maccad_motion_designer` with a stroke or an ordered loop in millimetres.

```json
{
  "document": "ID", "revision": 0, "plane": "XY", "rpm": 12, "samples": 72,
  "path": [[-36,0],[-29,9],[-13,15],[7,16],[27,11],[36,1],[30,-6],[14,-10],[-9,-13],[-27,-10]],
  "families": ["sixBar","fourBar","crankSlider"], "maxErrorMM": 1.5, "detailRank": 1
}
```

Compare `candidates` by `maxErrorMM`, `rmsErrorMM`, `spanMM` and `minTransmissionDegrees`. If no design fits, inspect `diagnostics`. Keep all inputs and add `"buildRank":1,"preview":true` for a dry run. Confirm `withinTolerance` before repeating with `preview:false`. Call `maccad_linkage` at the new revision and compare its trace to the detailed frames. Finish with `previewStep:-1` to close playback. Use [Print Studio](#plan-a-print-in-print-studio) to review individual parts. [Reproduce the three family checks](../Scripts/verify-motion-designer.py).

### Generate a cam

In a second blank document send `maccad_design_cam` the action `analyze` and `"tracks":[{"kind":"disk"},{"kind":"groove","delay":60}]`. Inspect `withinLimits`, then repeat with `preview` and finally `build`. [Doppio](cam-designer.md#drive-it-through-mcp) shows how to revise the second track and measure clearance. Cam tracks and mechanism ranks start at **one**.

### Direct Fantasia

Open a copy of [Fantasia](fantasia.md). Call `maccad_motion_sequence` with `action:"inspect"` and no cues. Find **Bunny** and **Fox leap** in the returned joints. Sequence joint indices start at **zero**. In the supplied model, use this preview.

```json
{
  "document": "ID", "revision": 0, "action": "preview",
  "joint": 11, "steps": 120, "rpm": 6,
  "cues": [
    {"joint": 11, "start": 30, "rise": 90, "hold": 80, "fall": 120, "travel": 20},
    {"joint": 10, "start": 0, "rise": 90, "hold": 20, "fall": 120, "travel": 18}
  ]
}
```

Compare `study.samples[40].point[2]` with `study.anchor[2]`. At 120° the difference should be 20 mm. To follow another point, supply an attached `bodyID` and a rest `point` in world mm. The sampled bounds and finite differences can miss rapid movement. Repeat with `action:"save"` to commit both cues. Inspect the new revision with `maccad_compound_motion` at `angleDegrees:120`, then close playback. The [stdio exercise](../Scripts/verify-fantasia.py) also tests stale revisions, undo, redo and reopening.

[Personalize a toy and review an engraved nameplate](toy-workshop.md) · [Make a movie](cinema.md)

## Link Argento II to MacPoly

Use the full MacCad server or the `studio`, `spatial` or `motion` catalog. Start `macpoly mcp --all-tools` separately. Call `scene_new` with `template: "empty"` in that new session. Keep both sessions open. The client directs each step and supplies local absolute paths accessible to both processes.

1. Open a copy of [358 Argento II](../Examples/collections/products.md#358-argento-ii). Call `maccad_macpoly` with `document` and `action: "status"`. Find **Palm rest** in `sculptBodies`. Supply the document handle and current numeric CAD `revision` for each subsequent MacCad action.
2. Call `maccad_macpoly` with `action: "connect"`, `path` ending in `.cadlink`, `sculptBody` set to that ID and `motion: true`. Expect 793 visible parts and 97 frames. The clip defaults to 24 fps and the saved motor duration or four seconds for a compound drive. Set `seconds` from 0.25 to 60, `fps` to 12, 24 or 30, and `turns` for compound drives only. Use up to 20 turns in either direction.
3. Call MacPoly’s `cad_link_load` with the same path. Use `cad_link_status` to find IDs by name. Set `cad_link_sculpt` on the palm ID with `amountMM: 1.5`. For an asymmetric grip pass `controlsMM: [0.5, 1, 2, 2.5]` instead of `amountMM`. The four values run from lower left to lower right, then upper left to upper right, in panel coordinates. Set `cad_link_finish` on **Magnesium deck** with `color: [0.14, 0.51, 0.56]`, `metallic: 0.67` and `roughness: 0.32`.
4. In MacCad, set `shade_depth` to 8.4 mm. Poll the MacCad link status until `current` is true and `linkRevision` changes. The string `linkRevision` identifies a snapshot. It differs from the numeric CAD revision. Check `issue` if publication stops. Use `action: "refresh"` for a manual update. In MacPoly call `cad_link_refresh` with the same path. Confirm both local edits survived.
5. Call `cad_link_return` with a new absolute `.cadreturn` path. Pass it to `maccad_macpoly` with `action: "review"` and `toleranceMM: 0.25`. Check `changedParts`, `finishCount` and `fit`. If acceptable, call `action: "apply"` with the returned `reviewToken`. Otherwise use `action: "discard"`. The token approves only the reviewed payload.
6. Wait for the updated link, refresh in MacPoly, then use `action: "disconnect"` in MacCad. Save both projects separately. To reconnect the same document later, use `action: "resume"` with the link path and a fresh choice of sculpt body and motion settings. Use `cad_link_refresh` in the saved MacPoly scene.

To stage the linked camera in MacPoly, call `cad_link_studio` with `view: "hero"`, `"square"` or `"profile"`. Save the scene with `scene_save` and use `render_frame` for the image. Studio lighting stays in the MacPoly project.

[See the native controls and limits](macpoly.md). To reproduce this check from the repository on temporary copies, run the following with the local MacPoly CLI path.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-macpoly.py /Applications/MacPoly.app/Contents/Helpers/macpoly
```

Add `--evidence /absolute/new/folder` to save the two editable **Teal** projects, a matching link, before and after snapshots, the reviewed return and both native renders. The exercise also checks that a stale return cannot change the CAD document.

## Build and photograph Argento

Follow the [camera exercise](argento.md) or [combine checked design alternatives](argento-studio.md#recreate-the-comparison-through-mcp). Try [sculpted covers, graduations and knurling](industrial-design.md) on Sestante. Use [Cinema Timeline](cinema.md) to export synchronized shots from either project.

- Send `maccad_set_view` with `modelLighting: "realism"` for progressive model lighting. For Studio, call `maccad_studio` with `action: "show"`, `preset: "pathTrace"` and `settings: {"pathSamples": 12}`. On a visible stationary viewport, `viewportSamples` counts encoded refinement passes. A headless client can render the same Studio settings to a PNG with `maccad_export_image`.
- Use `maccad_studio` with `action: "materials"`, optional `materialQuery: "leather"` and `includeImage: true` for a labeled material sheet. Pass an appearance identifier such as `blackLeather` to `maccad_set_body`.
- To coat a face, obtain the current persistent reference with `maccad_get_topology`. Add `faceReference` to the body edit with one opaque finish. To restore the body finish, provide the reference and `clearFaceFinish: true` without a finish. Read `faceFinishes` on the matching manifest body. The current revision is required.
- Custom finishes accept `opacity` from 0.01 to 1 and `reflectivity` from 0 to 1. The additional texture names are `leather`, `rubber`, `ceramic`, `enamel` and `wood`. Wood accepts `grainAngleDegrees` from −180 to 180 and `grainScale` from 0.25 to 8.

## Measure Tempesta through MCP

Use the full tool catalog. Call `maccad_examples` with `{"action":"open","example":366}` to work on a copy of [Tempesta](tempesta.md). Supply the document ID and current revision with each model request below. Refresh the revision after edits. [The runnable exercise](../Scripts/verify-tempesta.py) includes preview, apply, undo and reopen checks.

1. Call `maccad_compound_motion` with `{"action":"inspect"}` in Track trim. Find the zero-based indices of **Chassis lean** and **Swingarm**. The supplied bike uses 0 and 3.
2. Send the following arguments to the same tool, adding `document` and `revision`. The points are assembled positions in mm. Omit a joint to tie that point to the fixed frame.

```json
{
  "action": "checkTravel",
  "mountA": {"joint": 0, "pointMM": [-143, 0, 749]},
  "mountB": {"joint": 3, "pointMM": [-315, 0, 450]},
  "travelSteps": 72,
  "steeringDegrees": 0,
  "pitchDegrees": 0,
  "minMM": 335
}
```

3. Read `travel.strokeMM` (about **14.16**), `shortest`, `longest` and `firstOutside`. With a 335 mm minimum, the first failing sample is **334.71 mm at 95°**. Inspect the shortest pose with `{"action":"show","angleDegrees":145}`. Use `{"action":"close"}` before editing. The check samples 4–360 intervals over one drive revolution, including both endpoints, on rigid compound rigs. It excludes flexible motion, machine and score rigs.
4. Resolve **Tank crown** by name in `maccad_get_model`. Call `maccad_surface` with its `featureID`, `preview:true` and `"fair":{"hold":"G1","direction":"both","iterations":8,"maxDeviationMM":0.5}`. Compare the before and after RMS values in `fairing`, the maximum pole movement and the sampled deviation. Repeat with `preview:false` to apply.
5. Get **Front brake hose** by feature ID with `maccad_spatial_loft`. Inspect `linePlan` and `linePlanCSV`. Copy `design.lineStock`, change only `stockMM` to 360 and pass it as `lineStock` with `preview:true`. Expect a 365 mm cut and −5 mm remaining. [Route settings and warnings](sketching.md#plan-a-hose-or-cable-cut) explain the rounding.
6. List variants with `maccad_list_configurations`. Pass a single `configurationID` to `maccad_preview_configuration`, wait for the ready plan and apply it. **Powertrain** has 1,097 active bodies, **Pit lane** 1,199 and **Track** 1,363. Use `maccad_saved_view` to recall **Service** in Powertrain, then `maccad_export_image` with `subject:"studio"` to capture it.

To film the full bike, restore **Track**. Use [Tempesta’s six camera keys](../Examples/videos/366-cinema.json) with [`maccad_export_animation`](cinema.md#replay-through-mcp). [Compare two exploded frames](cinema.md#film-tempesta) before rendering the whole take.

For plates, sheet exports, the lever bore change and the adjustable phone mount, follow [the workshop MCP exercise](tempesta-workshop.md#run-the-workshop-through-mcp).

## Check a folding rotor assembly

Open an editable copy of [338 Falco](../Examples/338%20Falco.maccad) in MacCad 0.39.0 or later. Use the full catalog or `--mcp-tools motion`. Call `maccad_compound_motion` with the document ID and its current revision.

```json
{
  "document": "<document ID>",
  "revision": 1,
  "action": "checkRotors",
  "clearanceMM": 2,
  "steeringDegrees": 0,
  "endSteeringDegrees": 90
}
```

- `rotorCheck.current` lists disc centers, measured radii, heights, and every pair in order of increasing separation. The gap is signed. Zero means touching, negative means intersecting envelopes. A pass requires **more** than the requested gap. `extraRadiusMM` gives the uniform radial increase to reach the threshold. A negative value means the envelopes need to shrink. A missing value means axial separation alone exceeds the target.
- Try `growthMM: 12` to extend every radius virtually. Set `blade_radius` to 108 mm with `maccad_set_parameters` to rebuild the real swept blades, then check again with zero growth. The results differ slightly because the tip also sweeps sideways.
- `rotorCheck.sweep.status` is `clear`, `limit` or `unresolved`. Only `clear` covers the full requested interval. Stop at `clearThroughDegrees` if present. `limitingPose` is the other end of the bracket. Its closest pair may still be clear if the bracket is unresolved.
- Omit `endSteeringDegrees` and set `checkSolids: true`, `angleDegrees: 0`, `steeringDegrees: 90` and `growthMM: 0` to check parked solids. Examine `parked.complete`, `parked.passed` and `parked.overlaps`. Repeat at 20° of drive. Both fore blades now overlap rear tips. This tests positive volume at one pose. It does not enforce the envelope gap.
- The check leaves the model and playhead alone. Steering, pitch and parked drive angle default to the current pose or zero. Clearance and growth default to zero. Use `inspect` to list joints and optional `rotorIndices` to select 2–16 zero-based indices. For example, `[4, 8]` selects Falco’s port pair. To move the viewport use `show`, then `close` before editing.

[Geometry assumptions and native controls](assembly-motion.md#rotor-clearance)

## Photograph and test Breguet

Open a copy of [295 Breguet](../Examples/collections/clocks.md#295-breguet-astronomical-clock) with the full catalog or `studio`. Pass the open `document` and its current `revision` for edits, reviews and exports. Refresh the revision after applying or undoing an edit.

1. **Light the dial.** List `maccad_saved_view` entries, recall **Chapter** by `viewID`, then call `maccad_studio` with `action: "model"`. Set `modelLighting: "midnight"` and `modelEdges: false` with `maccad_set_view`. Capture `maccad_export_image` with `subject: "viewport"`. Compare [automatic, daylight, midnight, amber and classic lighting](inspection-and-exchange.md#light-the-model-as-you-edit).
2. **Compare alternatives.** Call `maccad_design_options` with `includeImage: true`. Compare the PNG and the checks. A second call with the returned `reviewID` and `name: "Glacier"` previews that finish. Poll `maccad_plan_status`, then apply or cancel the plan. [Change spoke count and finish together](project-engineering.md#compare-design-options).
3. **Check the movement.** Call `maccad_compound_motion` with `action: "checkGears"`. Inspect the seven `gearCheck.pairs`, their issues and any skipped or unpaired gears. To inspect the sky without advancing the hands, use `action: "show"`, `angleDegrees: 0`, `steeringDegrees: 90` and `pitchDegrees: 20`. Finish with `action: "close"`. [Read the limits of the gear check](assembly-motion.md#check-the-breguet-gear-train).
4. **Film the clock.** Give `maccad_export_animation` a new absolute MP4 `path`, `mode: "showreel"`, `seconds: 18`, `fps: 24`, `holdPercent: 26` and `driveTurns: 2`. For the [example film](../Examples/videos/295-breguet.mp4), [the script](../Scripts/film-breguet.py) orders seven `viewIDs` and sets `viewFractions: [0, 0.17, 0.34, 0.48, 0.62, 0.83, 1]`. Use one increasing fraction per view, at least one frame apart. Omit both arrays for the saved Studio views in order. Holds span 0–80% of each leg. Use `mode: "compound"` to hold the current camera. Both modes accept −20 to 20 turns with a compound rig.
5. **Share a model.** Use `maccad_export_model` with `format: "html"` and a new absolute HTML `path`. Open the [self-contained 3D view](inspection-and-exchange.md#share-an-interactive-3d-view) locally.

For a face edit, use the full or `spatial` catalog with [06 Modular Pin Fixture](solid-modeling.md#align-a-depth-to-a-neighboring-face). List `maccad_edit_face` targets with `operation: "alignDepth"`, preview the 22 mm `alignmentFace`, then apply at the same revision.

## Verify a tool change

Open a disposable copy of [292 Stradivari](../Examples/292%20Stradivari%20Automatic%20Tool%20Changer.maccad). Include its open `document` and current `revision` in the following requests.

With `detail: true`, each body transform reports three rotation angles in radians. Apply rotations about world X, then Y, then Z. For an inclined shaft, compose those rotations to recover the physical turn. Taking the length of the three angles gives the wrong result.

1. Call `maccad_compound_motion` with `action: "inspect"` to read the saved rig. Use `action: "show"`, `steeringDegrees: -30`, `angleDegrees: 60` and `detail: true`. Station 3 on screen corresponds to zero-based station 2. Its holder and the spindle tool move −200 mm in Z. The other 23 remain at their axial positions.
2. Set `angleDegrees` to 120 to inspect the exchange, 180 for the seated tool and 360 for home. Use `action: "close"` before modeling. The [native exercise](../Scripts/verify-stradivari.py) checks every station, previews saving the rig, and supports `--drawings` to generate the layout and PDF in an empty output directory.
3. For a custom rig, `action: "save"` accepts a joint’s `track` as 2–32 increasing `{"phase":0,"value":0}` keys. The dot product of the joint ratios and drive, steer and pitch controls supplies phase in degrees. Use a final phase of 360 with zero slide displacement or whole rotary turns. Values ease between keys and repeat in either direction. Equal adjacent values hold a dwell. Omit swing, indicator and step on that joint.
4. A payload can have `pickup: {"station":2,"transfer":1}`. Its parent is an indexed carrier with a step dividing 360°. At minus two steps, the payload follows joint 1 after the index transformation. Other payloads stay on the carrier. Use parent-first joint order and zero-based joint indices. These transforms describe commanded motion.

### Search for a passing revision

Call `maccad_project` on the assembled model with the following fields.

```json
{
  "action": "regress",
  "changes": [{"parameter": "gauge", "formula": {"text": "42 mm", "lengthUnit": "mm"}}],
  "refinements": 4
}
```

Check **both** flags. `targetPassed: false` reports that 42 mm failed. `ready: true` means the returned `changes` propose a passing edit, here 40 mm. Read `regression.trials` for applied fractions, values, failed checks, changed root body count, root volume delta and downstream sheets to review. Input values are in model units (mm, radians or scalar). Each trial starts on the original design graph. Failure triggers quarter-step probes toward the baseline, then 0–8 bisections of the adjacent interval. Sampling can miss other feasible regions.

Specify one unlocked numeric parameter. It belongs to the root unless the change names a source `designID`. Add `minimumMM` to check root clearance or `images: true` for the proposed comparison. Only call `apply` with the returned `proposalID` after reviewing the actual formula. A change to any participating document invalidates the proposal. Use `cancel` to discard it. [Exercise the linked case](../Scripts/verify-project-regression.py) with Chertan and Kraz.

### Open and simplify repeated components

- Call `maccad_open_project` with `mode: "catalog"` to find source identities. Use `mode: "lightweight"` with optional `designIDs` to open only the root and selected source documents. Other documents remain deferred until `maccad_project` resolves them.
- To array a plate, supply `action: "array"` and `grid: {"name":"Plate","bodies":["<body ID>"],"columns":3,"rows":2,"columnMM":83,"rowMM":55}`. Replace the placeholder with the actual ID. For six stations around world Z set columns to 6, rows to 1 and include `centerMM: [-120,0,0]`. Review and apply the proposal. A grid includes the seed. All seeds must belong to one component.
- On [Murano](../Examples/293%20Murano%20Contact%20Array.maccad), `action: "performance"` reports 10,000 components, one definition and 9,999 shared occurrences. Use `action: "simplify", "minimumSizeMM": 0, "every": 10` to keep the seed and one in ten repeated placements. `action: "fullDetail"` clears the temporary isolation. [Run the benchmark](../Scripts/verify-murano.py) with `--saved` and a disposable output directory.

### Geometry repair, solids and inspection

- [Recover a support](assembly-motion.md#recover-a-support-after-resizing) with `maccad_edit_assembly_link`. Inspect `repairCandidates`, then preview `repair` with `autoMatch: true` and review the proposed references. Ambiguous choices need explicit selection. For native features inspect `maccad_reference_repair` targets by body ID before applying a fresh preview.
- Use `maccad_edit_face` for [tapered curvature blends](solid-modeling.md#ease-a-blend-into-two-flat-walls) or [crossing replacement planes](solid-modeling.md#match-a-crossing-guide-plane). Use `maccad_shell` for [closed shells with individual wall sizes](solid-modeling.md#make-a-sealed-cavity).
- Use `maccad_precision` for face and rim identifiers. `maccad_manufacturing_definition` supports preview, save, list, inspect, remove and export of [associative manufacturing definitions](precision-inspection.md#attach-tolerances-to-a-bore). Inspect with `image: true` for a 3D view or `mateID` for the [virtual clearance check](precision-inspection.md#check-a-spindle-fit). The semantic export is MacCad PMI JSON, separate from STEP geometry.

## Review a project with MCP

Use the full catalog, or `studies` for project review. [Open Imperial and its cartridge](project-engineering.md#change-a-source-and-all-its-occurrences-together) in one session. Work on Finder copies of the two packages to preserve their saved link identities.

1. Call `maccad_project` on the turret with its open `document` handle, current `revision` and `action: "inspect"`. Results are in source-first order. Each row includes the session handle, persistent `designID`, revision, occurrences, feature dependencies, parameters, configurations, drawing count and `whereUsed`. Keep exactly one copy of each member open.
2. Save the baseline with `action: "checkpoint"`, `branch: "original"` and an absolute, unused `path` ending in `.maccadproject`. Checkpoints include the native files. A stale link must be refreshed first.
3. Add the root handle and revision to this request. Each independent trial starts from the same geometry. A change without a `designID` targets every matching parameter. To address one member, include its persistent ID. A configuration change takes `designID` and `configurationID` together.

```json
{
  "action": "rank",
  "images": true,
  "alternatives": [
    {"name":"tall","changes":[{"parameter":"cap_height","formula":{"text":"8.6 mm","lengthUnit":"mm"}}]},
    {"name":"short","changes":[{"parameter":"cap_height","formula":{"text":"7.6 mm","lengthUnit":"mm"}}]}
  ]
}
```

4. Read `ranking`, `issues`, `ready` and the before/after comparisons in `members`. Open the image pairs indicated by zero-based `images` indices. The short variant has less total assembled volume. All six caps rise 2 mm from the original. Up to 12 alternatives are supported. Saved checks always run. Add `minimumMM` for a static root clearance check. The selection rule does not account for density, cost or unmodeled loads.
5. A single proposal uses `action: "preview"` and `changes`. Omit changes to refresh stale links. A passing proposal with edits has a `proposalID`. Only the last staged proposal is kept. Pass that ID to `apply` or `cancel` with the same root document and revision. After apply, use the returned member revisions. No member is saved automatically.
6. Use `rollback` to preview the last transaction in reverse or `restore` with a checkpoint path to compare a branch. Both require a new apply. Use `maccad_open_project` with only the absolute directory path to start a fresh session from a checkpoint. Save new checkpoints separately.

**Open selectively.** On `maccad_open_project`, pass the checkpoint `path` and `mode: "catalog"` to read only its index or `mode: "lightweight"` to open the root. The latter returns a `document` and deferred design IDs. Call `maccad_project` on that handle and revision with `action: "resolve"` and one deferred `designID`, or omit it to resolve the rest. Inspect the graph after all sources are open. On any root, use `action: "performance"` with `minimumSizeMM: 30` for counts, retained IDs and the ten most detailed meshes. `simplify` with the same size isolates the retained bodies and `fullDetail` exits isolation. [Try this with Imperial](project-engineering.md#open-only-the-assembly).

**Issue a complete local checkpoint.** Use `maccad_project` with `action: "issue"`, a `branch` label, the root handle and revision, and a fresh absolute `path` ending in `.maccadproject`. The result’s `issue.files` lists the Workshop files, design IDs, revisions and byte counts. Use `inspect` for direct `whereUsed` and transitive `allConsumers`. Previews include `delta.parts` with quantity and volume differences, `delta.complete` for parts-list coverage, and `delta.reviewSheets` for affected saved drawing layouts. [Issue the drawings with the model](project-engineering.md#issue-the-drawings-with-the-model).

**Optimize a parameter grid.** Send the root handle and revision with this `maccad_project` request. It [evaluates four independent designs](project-engineering.md#optimize-linked-parameters). Add `designID` to an axis to restrict it to one source. Otherwise the axis applies to matching parameters throughout the graph.

```json
{
  "action": "optimize",
  "objective": "fewestChanges",
  "axes": [
    {"parameter":"stop_gap","formulas":[{"text":"0.45 mm","lengthUnit":"mm"},{"text":"0.5 mm","lengthUnit":"mm"}]},
    {"parameter":"cap_height","formulas":[{"text":"7.6 mm","lengthUnit":"mm"},{"text":"8.6 mm","lengthUnit":"mm"}]}
  ]
}
```

Choose `volume` (default, mm³), `mass` (kg, complete densities required) or `fewestChanges`. Review `ranking`, `changes`, `members` and `issues`. Request `images: true` for the winning preview. Only apply the returned `proposalID` after reviewing the result. Use `cancel` to discard it.

**Find a source across closed projects.** Call `maccad_project` with `action: "history"`, the current document and revision, a stable `designID` and the absolute containing `folder`. Read each row’s `usedBy`, `indexed`, `branch` and file URL in `location`. Check `invalid` for unreadable entries. To [adopt just that source](project-engineering.md#find-and-adopt-a-saved-revision), use `action: "adopt"`, `designID` and the decoded absolute checkpoint `path` in the open root project. Review all impacts before applying.

**Inspect a proposed material change.** While a proposal is ready, call `maccad_project` on its root with `action: "material"`, the current `revision`, `proposalID`, changed member’s `designID` and a `body` ID that exists in both states. Set `images: true` for a Studio comparison sheet. The response includes added, removed and retained volumes in mm³. The two directional differences must reconcile with the common volume. Translations count as changes in assembled coordinates. A change in any open member invalidates the comparison.

**Commission the grinder.** Follow [the two-document exercise](project-engineering.md#run-the-leonardo-grinder) or run [verify-grinder.py](../Scripts/verify-grinder.py) with the MacCad executable, `--poses` and `--drawings` followed by a destination directory. It opens disposable copies, tests the drives, widens the bearings, checks the assembled machine again and issues the revised drawing.

| Task | MCP commands |
| --- | --- |
| [Repair shared inputs](assembly-motion.md#repair-several-native-references-together) | Use `audit`, `targets` and `batch` on `maccad_reference_repair` before applying the reviewed proposal. |
| [Reuse a branch of a model](solid-modeling.md#save-a-reusable-feature-group) | Pass `featureIDs` to `maccad_save_library_part`. |
| [Set local wall thickness](solid-modeling.md#give-each-wall-its-own-thickness) | Set `walls` in `maccad_shell` or `maccad_edit_shell`. |
| [Blend or reinforce a corner](solid-modeling.md#reinforce-a-corner-with-ribs) | Preview `faceBlend`, `curvatureBlend` or `ribs` in `maccad_edit_face`. |
| [Draft a split wall](solid-modeling.md#draft-both-sides-of-a-parting-line) | Pass `partingDepth` and optional `partingDepthFormula` to `maccad_draft_faces`. |
| [Revise the drawing](shop-drawings.md#resolve-hidden-edges-across-components) | Read the existing layout with `maccad_assembly_drawing` before previewing changes to projection, sections, dimensions or revision clouds. |

**Divide a gear.** Open [283 Universal Dividing Head](project-engineering.md). Call `maccad_drive_engineering` with `{"action":"index","divisions":37,"circles":[27,33,37,39],"step":0,"image":true}`. Expect one turn and three spaces. Send `{"action":"index","divisions":37,"station":1,"detail":true}` to `maccad_compound_motion` with the document handle and revision. The stationary plate stays fixed while the spindle advances 9.72973°. Use `station: 37` to complete the revolution. Close the preview with `action: "close"`. Inspect the project's configurations, preview **Long drawbar** and confirm a 20 mm extension before applying.

| Task | Tool and example |
| --- | --- |
| Project, extrude or refresh geometry while editing a linked source | [`maccad_edit_assembly_link` on Imperial](assembly-motion.md#edit-a-cartridge-in-context) |
| Drill aligned holes in multiple documents | [`maccad_project` with `action: "drill"`](assembly-motion.md#drill-one-axis-through-linked-designs) |
| Compare STEP replacement candidates and explicitly remap supports | [`maccad_edit_assembly_link` with `repairCandidates` and `repair`](assembly-motion.md#repair-lost-solid-references) |
| Inspect degrees of freedom, isolate conflicts and dimension a sketch | [`maccad_get_sketch` and `maccad_edit_sketch_geometry`](sketching.md#fully-define-a-sketch) |
| Preview and analyze a rotor with belt tension and bearing reactions | [`maccad_motor` on Regent](drive-engineering.md#automate-the-spindle-study) |

## Run the Astronomical Regulator

Use MacCad 0.24.0 with the full `--mcp` catalog. Open a copy of [282 Astronomical Regulator](astronomical-regulator.md). Read `document` and the current revision from the session. Supply both on every `maccad_compound_motion` request.

1. Send `{"action":"inspect"}` to read the saved joint tree. Send `{"action":"play","rpm":6}`. The pendulum takes two seconds to complete a swing. The sweep advances 6° once per second.
2. Send `{"action":"show","angleDegrees":0,"steeringDegrees":59,"pitchDegrees":0,"detail":true}`. Read `almanac` for February 29, 2000, lunar age in days and the approximate equation of time in minutes. Change `steeringDegrees` to 60 to see March 1. Compare the transforms by body ID.
3. Send `{"action":"close"}`. Use `maccad_list_configurations`, then `maccad_preview_configuration` with the Marine ID. Wait for a ready plan and apply it. Check Bob 1’s Z center. It moves from −1140 to −1060 mm.
4. Recall **Celestial** or **Orrery** by passing `action: "recall"` and the saved `viewID` to `maccad_saved_view`. Call `maccad_export_image` with `subject: "studio"`, `resolution: "hd"` and an absolute PNG path.

When authoring a joint tree with `action: "save"`, keep the existing parent-first order. Add one of these optional fields to a joint.

| Field | Meaning |
| --- | --- |
| `swing` | Sinusoidal amplitude in degrees or millimeters. Ratios produce the phase in degrees. A ratio of 5 and an amplitude of 4 give the regulator’s pendulum. |
| `stepDegrees` | Round a continuous rotary joint to the nearest increment. Use 6 for the sweep. |
| `indicator` | Choose `day`, `month`, `leap`, `moon` or `equation` on a rotary joint with zero ratios. Time is January 1, 2000 UTC plus the pitch input in calendar years, steering in days and drive in 36° per second. |

[Run the disposable clock check](../Scripts/verify-regulator.py) to verify these transforms and the saved variant.

### Precision engineering tools

| Exercise | What to send |
| --- | --- |
| [Project a shaft or drive a fixture](assembly-motion.md#drive-the-links-through-mcp) | Use `maccad_edit_dimension_links` with a source document and its revision. Choose `action: "link"` with geometry bindings or `action: "project"` with a circle or rectangle. Check the preview before applying. |
| [Full-round end](solid-modeling.md#round-a-complete-end) | Use authored face selectors from `maccad_get_topology`. Call `maccad_edit_face` with `operation: "fullRound"`, the end as `support` and the adjacent top as `tangentFace`. Thickness sets the radius. |
| [Link several surface rims](professional-surfaces.md#add-a-liner-under-seabird) | Pass `matches` to `maccad_surface`. Each of up to four entries has `featureID`, `edge`, `sourceEdge`, `continuity` and optional `reverse`. This replaces the links. Inspect each corresponding `seamReports` entry. |
| [Edit an imported part](reverse-engineering.md#recognize-machining-features) | Call `maccad_recognize_features` with `body` and optional `kind`. Use a returned selector to preview an edit. Rescan after applying it. |
| [Design tables](solid-modeling.md#edit-a-design-table) | Send `rows` to `maccad_edit_configuration`. Each row needs `name` and `values`. For example, use `[{"parameter":"plate_thickness","formula":{"text":"12 mm","lengthUnit":"mm"}}]` for values. Add a `configurationID` to update an existing row. Apply the plan and use `maccad_compare_configurations` to rebuild the variants. |
| [Thermal bending and vibration](inspection-and-exchange.md#bend-a-bonded-plate-with-heat) | On First Plate use `maccad_structural` with the body ID and the study below. Inspect the comparison before interpreting the map. Choose `field: "mode"` and `vibration: true` to request the first frequency. |

Design table `options` is an array of objects. Each needs a `kind`, target ID in `target` and string `value`. Use `feature` or `component` with `on` or `off`, or use `finish` or `density` with a body and either a preset like `turnedBrass` or a density like `"8500"` in kg/m³. Omit options to preserve existing choices. An empty array clears them. [Run the design table exercise](../Scripts/verify-table.py).

```json
{
  "axis": "x", "fixed": "min", "forceN": [0,0,0],
  "element": "tetra4", "material": "aluminum", "temperatureChangeC": 20,
  "layerMaterial": "steel", "layerAxis": "z", "layerFraction": 0.5,
  "divisions": 16, "refine": true, "field": "displacement", "image": true
}
```

## Fair a deck through MCP

Use MacCad 0.23.0 with `--mcp` or `--mcp --mcp-tools spatial,studio`. Open a **copy** of [Portofino](portofino.md). Read the document ID and current revision and look up the **Foredeck crown** feature ID in `maccad_get_model`.

> Keep the edges of Portofino’s foredeck crown fixed. Try five shapes with up to 4 mm of vertical travel. Compare curvature variation, material volume and mass. Show me the best accepted shape before making changes.

1. Call `maccad_shape_study` with `document`, `revision`, `featureID` and the fields below. The study builds independent wall solids. `report.rankedIndices` lists accepted trial numbers in order. `report.trials` includes rejected candidates and reasons.
2. Repeat with the same settings and the first ranked number as `trialIndex`. This previews a full model rebuild and returns the proposed `design`. An empty ranking means no trial qualified.
3. To accept the preview, repeat with `preview:false`. Read the new revision before the next edit. Use `maccad_edit_parameter` with `action:"set"` to change `beam` to `580 mm`, poll `maccad_plan_status`, then apply the ready plan. Save the copy and reopen it.

```json
{"goal":"fairness","axis":"z","count":5,"travelMM":4,"densityKgM3":650}
```

Use `goal` values `fairness`, `mass`, `area` or `volume` (maximum wall material). Set `minVolumeMM3`, `maxExtentChangeMM`, `maximumBendPerMM` or one-based `fixedPoles` for constraints. For a separate linking operation supply `axis:"y"`, `driveParameter:"beam"` and optionally `centerMM`. Remove formulas for that axis with `detach:true`. Link and detach also preview by default. On the supplied crown, the five trials rank `4, 2, 1, 3, 5`. [Compare the measured results](portofino.md#try-a-different-crown). To repeat the full exercise with an isolated document, use the [verification script](../Scripts/verify-portofino.py) from a development checkout. Omit `--focused` to test the full catalog.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-portofino.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad --focused
```

| Next operation | Tool and working example |
| --- | --- |
| Make sheets, match a rim, measure a seam, trim or sew | [`maccad_surface` on Seabird](professional-surfaces.md) |
| Move cage elements or stack deformations | [`maccad_sculpt` on Levante](sculpt.md) |
| Recognize primitives, extract sections, fit or compare a surface | [`maccad_reverse_engineer` on Brezza](reverse-engineering.md) |

## Drive Leonardo through MCP

Use MacCad 0.22.0 with the full catalog or `--mcp-tools motion,spatial,studio`. Give each modeling call the current `document` and `revision`. Use an editable copy of [Leonardo](leonardo.md). To start a guided practice copy, call `maccad_tour` with `{"action":"start","tour":"leonardo"}`.

1. Inspect the rigid groups and saved drive with `maccad_assembly_mechanism`. Call `maccad_linkage` with `{"previewStep":0}`. Verify `complete` and check all 121 frames. Inspect `frames[30].dynamics` for the 90° point. Request `includeReactions:true` for per-joint results at every frame. [Load model and units](linkage-studies.md).
2. Set `previewStep` to **60**. Read `maccad_flexible_components` with `{"displayed":true}`. The **Port return** spring measures **96 mm** at this point and **44 mm** at the start. [Edit the linen and cable routing](flexible-components.md).
3. Use `maccad_linkage` with `{"play":true}` to animate, `{"play":false}` to pause and `{"previewStep":-1}` to leave playback. End the preview before editing.
4. Read `maccad_frame` for all 164 members and `cutListCSV`. Preview `wing_span` at **1440 mm** with `maccad_edit_parameter`, poll `maccad_plan_status`, inspect and apply with `maccad_apply_plan`. Refresh the revision. Check that the frame IDs still match. [Author the master with maccad_sketch_3d](skeleton-frames.md#replay-through-mcp).

### Compare the two wing pitches

The third and fourth entries of Leonardo’s `study.drivers` use a [return cam](linkage-studies.md#give-a-hinge-a-rise-return-and-dwell). This is the starboard entry.

```json
{"constraint":18,"ratio":1,"cam":{"startDegrees":180,"durationDegrees":180,"liftDegrees":-25}}
```

For a study with cams, `frames[].driverDegrees` lists relative hinge angles in driver order. At `previewStep: 30` both pitch angles are zero. At step **90**, the third and fourth angles are **−25°** and **+25°**. To compare, copy the entire returned `study`, set `cam.liftDegrees` to 0 for constraints 18 and 19 and send it with `previewStep: 90`. Close with `previewStep: -1` to leave the saved setup intact.

For the pedal and steering exercise, request `includePoses: true` and read the poses in mechanism group order. At step **40** the **Pedal crank** has made a full turn while the flywheel has turned 120°. The **Port treadle** and **Starboard treadle** rotate back relative to the crank so they stay level. The last driver, **#23**, steers the tiller. Check that **Rudder** follows it to **8°** at step **60**. For straight travel, preview a copy of the study with only the tiller lift set to zero.

On a disposable copy, send `applyStep: 90` using the saved study. Read the updated revision, then call `maccad_linkage` again. The applied pose is now step 0. MacCad shifts the saved cam starts to continue the same cycle when the applied drives match the saved drives. If changing the drivers at the same time, include `saveStudy: true` to store the new ones.

For inverse design, create a blank part with `maccad_new_document`. Pass its ID and revision to `maccad_synthesize_linkage` with the following fields.

```json
{
  "strokeDegrees": 65, "groundMM": 150, "maxCrankMM": 100,
  "minTransmissionDegrees": 28, "resistingNM": 4, "clearanceMM": 2,
  "objective": "torque"
}
```

Compare up to three candidates. Alternatives for `objective` are `compact` and `transmission`. An empty list means no sampled design meets the limits. Repeat the same search with `"buildRank":1, "preview":true`, then omit `preview` to commit the eight bodies and rigid groups in one edit. Run `maccad_linkage` at the new revision. The default 72 intervals sample about **64.965°** of the **65°** theoretical swing. The ranking uses a constant resisting moment. The generated linkage starts unloaded. [Assumptions and limits](leonardo.md#design-a-linkage-from-its-stroke).

[Repeat the native workflow](../Scripts/verify-leonardo.py) or [verify the span and reopen](../Scripts/verify-frames.py) with `--leonardo`.

## Learn with MacCad

All catalogs include three learning tools. The **inspect** catalog limits these tools to reading the articles, examples, tours and progress. Use the full catalog to run every modeling, drawing and export operation referenced in a tour.

1. Call `maccad_help` with `{"action":"search","query":"hollow out a solid"}`, then `{"action":"read","article":"shell","image":true}`. The response includes steps, recovery tips and a PNG. For the current tool, use `{"action":"context","document":"<id>"}`.
2. Call `maccad_examples` with `{"action":"list"}` to discover collection IDs, tags and featured models. Use `query` with a name, a keyword such as `folding drone` or an exact model number such as `#338`. Combine filters with `{"action":"list","collection":"transport","query":"Maranello","difficulty":"Advanced","tag":"Suspension"}`. Page through results with `offset` and `limit`. Use `{"action":"read","example":273,"image":true}` to inspect the exercise. **open** and **teach** take a numeric `example` and return a new practice document in `model.id`. **copy** takes an existing absolute `directory` and writes a new project folder including linked designs.
3. Call `maccad_tour` with `{"action":"list"}`, then `{"action":"read","tour":"spindle"}` to see each step’s instructions, suggested tools and prompts. Use `{"action":"start","tour":"spindle"}` to get a fresh practice window. Follow [the verified spindle workflow](#spindle-cartridge-walkthrough) in this document.
4. Send `{"action":"status","document":"<model.id>"}`. Read `status.hint`, `articleID` and `suggestedStep`. A suggestion never changes the document. **follow** takes the suggested detour. To explore any other step, send **jump** with a one-based `step`. Use **back** to return to `returnStep`. **next**, **skip**, **restart**, **pause**, **resume** and **exit** control the guide. Use `{"action":"resume","tour":"spindle"}` to find an existing session or reopen the saved step on a clean example.
5. To run one offered action, send **perform** with the document and current numeric `revision`. Poll **status** after a preview or rebuild. When `status.useToolsDirectly` is true, use `status.tools` to edit parameters or surfaces, configure a drive, solve a structural study or export drawings and images with explicit paths. These steps need inputs that a person would normally enter in a panel. Check the results with the user before applying edits. **exit** hides the guide and leaves the window open. Save edits separately.

Send `maccad_help` the request `{"action":"search","document":"<model.id>","query":"Field Fit"}`. Adding a document returns `suggested` next actions, `commandCount` and up to 20 matching native `commands` alongside the articles. Each entry lists the task area and current availability, with a menu location or missing prerequisite when available. Search works headlessly and never runs a command.

Read `maccad_help` with `{"action":"read","article":"pick-face","image":true}` to show how [interactive face selection](solid-modeling.md#drill-a-hole-or-bolt-circle) works for Hole, Sketch on Face and Engrave Text. The same article opens with F1 while the picker is active. Automated modeling calls still need explicit references. They do not wait for a click.

To display the native welcome window, call `maccad_help` with `{"action":"show","page":"welcome"}`. Other pages are `help`, `gallery` and `tours`. Use **preferences** to read or set `showOnLaunch`, and **close** to dismiss the window. An MCP session never displays the welcome screen automatically.

## Engineer a marine drive

Use the [Nautilus walkthrough](nautilus.md#repeat-through-mcp) with the full catalog. Four read-only tools are also available in every focused catalog.

| Tool | Exercise |
| --- | --- |
| `maccad_gear_drive` | [Generate a bevel pair, differential or worm drive](advanced-gears.md#generate-a-placed-drive-through-mcp). Use the motion or full catalog to preview and apply the plan. |
| `maccad_drive_engineering` | [Compare preload, bearing life and shaft options](drive-engineering.md) at a specified speed and torque. |
| `maccad_precision` | [Check a bore](precision-inspection.md) against a datum frame with measurements you supply. |
| `maccad_cutter_access` | [Compare indexed and tilted approaches](precision-inspection.md#plan-a-propeller-setup) on a selected part or face. |

The full, motion and studio catalogs also include `maccad_compound_motion`. Read and save joint definitions, play or pause a drive, or render an exact pose with independent steering and pitch.

## Design experiments

Use [MacCad 0.22.0](https://github.com/dshills/MacCad/releases) and the [matching examples](https://github.com/dshills/MacCad/archive/refs/tags/v0.22.0.zip). Unzip the examples to open the interactive HTML studies in your browser. Start with a copy of the model and keep the original open separately if needed.

| Ask your client to… | Try it on |
| --- | --- |
| [Change six stations with one edit](#refresh-the-imperial-through-mcp) | Imperial turret and cartridge |
| [Rank shaft sizes under cold and hot loads](mechanical-design.md#rank-designs-across-operating-conditions) | Achernar spindle |
| [Simulate turning or milling](solid-modeling.md#simulate-through-mcp) | Proxima spindle and Chertan plate |
| [Fit a stepped coupling to two shafts](#fit-a-coupling-to-two-shafts) | Atlas input stage |
| [Refresh a supplier’s dimensions with a fixture check](#refresh-linked-dimensions) | Kraz and Chertan |
| [Bridge two incompatible bolt circles](#design-an-adapter-between-two-bolt-circles) | Kraz’s turned brass adapter |
| [Match a supplier revision and check the old fixture](#match-a-revised-step-plate) | Two revisions of Chertan |
| [Recover two drill layouts and a bolt circle](#recover-a-drilled-plate-from-step) | Chertan’s fixture plate |
| [Recover a family from several STEP sizes](#recover-a-family-from-step-samples) | Shaula’s independent bearing seats |
| [Rebuild a STEP turning as an editable part](#recover-an-editable-turning-from-step) | Proxima’s hollow spindle |
| [Find the smallest permitted repair](#find-the-smallest-permitted-repair) | Janus’s captive cross key |
| [Find interference across an assembly](#find-interference-across-an-assembly) | Achernar’s spindle and liner |
| [Design a planetary reducer](#design-a-planetary-reducer) | Hyperion’s five orbiting gears |
| [Build a gear train from a speed ratio](#design-a-gear-train-from-a-ratio) and [check the moving teeth](#check-a-running-gear-mesh) | Alrescha’s coaxial reducer |
| [Find parts by name](#find-parts-in-a-large-assembly), [pick from a picture](#pick-a-face-from-a-picture) or [measure hidden walls](#look-through-an-assembly) | Monarch, Denebola or Riverton |
| [Discover which input changes a measurement](#find-the-dimension-that-controls-a-gap) and [keep both fits in spec](#reuse-design-requirements) | Spica’s roller clearance |
| [Compare variations](#run-a-design-study) and [render the candidates](#compare-designs-in-photo-studio) | Mirzam or Denebola |
| [Solve for a balance point](#balance-a-mechanism-with-goal-seek) or [compare two goals](#trade-balance-against-inertia) | Wasat’s sliding weights |
| [Solve for mass and inertia together](#solve-for-mass-and-inertia-together) and [see the cuts](#see-what-material-changed) | Porrima’s drilled flywheel rim |
| [Size a guard for a moving assembly](#measure-the-space-a-mechanism-needs) | Saros or Mirzam |
| [Size a pin for a full turn](#rank-designs-through-a-full-turn) and [test the diameter limits](#check-motion-at-manufacturing-limits) | Sextans’ rotating gauge |
| [Size the tolerances](#size-the-tolerances) or [choose a bore](#choose-a-bore-that-passes-at-the-limits) | Achernar’s bronze liner |
| [Review and limit the proposed edit](#review-a-proposal-and-limit-its-scope) or [export an offline comparison](#share-an-interactive-study) | Achernar or Wasat |

## Recover a drilled plate from STEP

> Rebuild this imported plate in a fresh document. Keep the corner margins fixed, widen the blank to 200 mm and move the twelve countersinks onto an 84 mm circle at 12°. Verify the circle and the material change before saving.

[![Chertan’s 39 holes in Photo Studio](../Examples/screenshots/233-chertan.webp)](../Examples/collections/fixtures.md#233-chertan-fixture-plate)

You can also inspect the groups in [Model → Recover Plate…](solid-modeling.md#recover-a-drilled-plate-from-step).

1. Import [Chertan STEP](../Examples/exchange/233-chertan.step) into a new document with `maccad_import_step`. Use its document ID, revision and body ID with `maccad_recognize_plate`. The report gives a **180 × 120 × 16 mm** blank, seven groups, and one 12-hole circle at **78 mm** and **15°**. Positions are relative to the recovered lower corner. Use `originMM`, `xAxis`, `yAxis` and `normal` to locate them on a rotated source.
2. Call `maccad_recover_plate` with the same identifiers. You can skip recognition if you only need the editable copy. Both tools build the actual recipe, align it to the source and check the volume and both solid differences. Recovery opens a new unsaved preview only after those checks pass. Use the returned **id** as the document for `maccad_plan_status`. When ready, call `maccad_apply_plan` with the returned `planId`, or cancel with `maccad_cancel_plan`.
3. On the copy, set `pitch_diameter_1` to `84 mm`, `phase_1` to `12 deg` and `blank_width` to `200 mm` using three `maccad_edit_parameter` steps in a single `maccad_preview_plan`. Review and apply. Run recognition using the new body ID and revision. Expect twelve holes on the new centered circle and a volume increase of **38,400 mm³**. The two changes to the bolt circle alone preserve the volume.
4. Compare with the [editable example](../Examples/collections/fixtures.md#233-chertan-fixture-plate) or save the new document under its own name. To customize the reconstruction first, request `includeSteps: true` from recognition, then preview those steps in an empty document.

**Review the inferred relationships.** Equal coordinates share rows or columns. Mirrored ones follow opposite edges and centerlines stay centered. Set `linkMargins: false` for independent coordinates from the origin. A complete group of at least five equally spaced holes around the blank center gets pitch and phase controls. Set `inferCircles: false` to keep that group on linear coordinates. The solid comparison verifies the starting shape. Only the designer can confirm the intended relationships.

Choose rectangular stock with up to 64 parallel, through or flat-bottom blind holes normal to the same pair of faces. Each can have one counterbore or countersink. The stock, layouts and hole groups must fit in 16 modeling steps and 128 named parameters. Side holes, pockets and edge treatments can prevent recovery. The copy starts on XY and extrudes along +Z.

### Find a bolt circle that clears both faces

> Move Chertan’s twelve countersinks to an 88 mm circle. Find every rotation that leaves 2 mm of material in plan view. Show me what limits it and check the best angle on a preview.

Call `maccad_fit_bolt_circle` on the [Chertan example](../Examples/collections/fixtures.md#233-chertan-fixture-plate) with the current document, revision and body. Set `diameterMM` to **88**, `phaseDegrees` to **0** and `minimumWebMM` to **2**. If more than one centered circle is present, use the `circle` number from `maccad_recognize_plate`.

| Result | What to check |
| --- | --- |
| `actual` | The original 78 mm pattern leaves 5.25 mm at the center recess. |
| `requested` | At 0° on the wider circle, the projected cuts overlap by 3.25 mm. |
| `windowsDegrees` | Each 30° repeat allows about 13.9654° to 16.0346°. Use the full precision returned for boundary checks. |
| `best` | A 15° angle leaves 2.659 mm next to the 18 mm countersinks on the underside. |
| `nearest` | The smallest rotation from the request to a passing angle, including across the repeat boundary. |

On the recovered copy, send `bestStepsForRecoveredCopy` to `maccad_preview_plan`. These steps use the generated parameter names. Check the names before reusing them on a different document. Call the fit tool again with the live revision, the ready `planId`, the body and `minimumWebMM`. Omit diameter and phase to measure the preview itself in `actual`. Try **4 mm** on that preview. No angle works and the tool returns no edit steps. Cancel or apply the preview after review.

**Include variation in the fit.** On the 88 mm proposal, set `diameterToleranceMM` to **0.5** and `phaseToleranceDegrees` to **0.5**. These are symmetric ± bounds on the whole pattern. At 15°, `best.nominalWebMM` is **2.659 mm**. The smallest gap anywhere in the band, `best.webMM`, is **2.200 mm**. The usable nominal rotations narrow to about **14.6892°–15.3108°**. Increase the angular tolerance to **±1°** and even the best rotation leaves only **1.879 mm**.

The fit tool considers the continuous diameter and rotation ranges, including intermediate diameters. Look for `atDiameterMM` and `phaseDriftDegrees` in `limiting`. The `actual` result always measures the current nominal geometry. The tolerance calculation keeps the cut diameters, stock and fixed positions unchanged. Independent positional errors on individual holes are outside this check.

[Open the interactive Chertan study](../Examples/studies/233-chertan.html) locally in a browser. Drag the pattern, use the arrow keys on the slider or choose **Best clearance**. **Original 3D** shows the model before the edit. **Copy request** asks a client to verify the selected rotation. To make your own study, call `maccad_export_bolt_circle` on the live body with the nominal diameter, phase, minimum web and a new absolute `.html` path. The file contains the layout and a MacCad render. It works offline.

[![Interactive plate study with the closest pair highlighted](screenshots/chertan-fit.png)](../Examples/studies/233-chertan.html)

The solver checks the moving holes against each other, fixed holes and the four stock edges. It uses the largest projected diameter at each location, including both faces. This conservative check can reject holes whose recesses occupy different depths. It does not assess the spacing between unrelated fixed holes, material strength or manufacturing tolerances.

### Protect a mounting pattern with a pin fixture

> The plate can change, but it still has to fit the existing dial. Preserve the twelve pin positions and enough solid material around each hole. Show me any failure before applying an edit.

[Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) carries two saved fixtures. Run **Model → Design Checks…** or call `maccad_verify_design` with `requirements: "saved"`. The first fixture has twelve 5 mm pins. The second checks four blind holes on the underside. Check both on a copy with the [command-line verifier](../Scripts/verify-design.py) or review the [fixture coordinates](../Examples/requirements/233-chertan.json).

1. On the original size, preview a change to `hole_4_diameter`. Use **4.8 mm** to obstruct the pins, **6.5 mm** to remove required surrounding stock or **5.8 mm** for a passing fit.
2. Call `maccad_verify_design` with the ready `planId`, live revision and `requirements: "saved"`. A failed row includes `fixture.failures`. For each pin, `overlapMM3` is material in the way and `missingLandMM3` is material needed around it. Zero gap can mean contact, including a pin tip resting on a blind floor.
3. Pass `requirements: "saved"` again to `maccad_apply_plan` to enforce the checks. A failed check leaves the plan open and the model unchanged. The same requirements work in studies and repair searches.

**Inspect a failure.** Preview `pitch_diameter_1` at **79 mm** and request `includeFailureImage: true` on verification. For the first pin, about **12.19 mm³** of the plate occupies the pin and **13.26 mm³** is missing from its land. Gold and blue show the reference volumes. Red isolates the obstruction and copper isolates missing stock.

[![Chertan’s pin, land and two solid differences at 79 mm](../Examples/screenshots/233-chertan-pins.webp)](../Examples/screenshots/233-chertan-pins.webp)

To examine another pin, use the returned `fixtureInspection` with `maccad_inspect_fixture`, the same document, revision and preview or study identifiers. Change `pin` to a one-based index. Keep the supplied `variation` and any `configurationID` from `failureImage` to replay a failed tolerance limit or saved size. You can also supply the `fixture` from a saved requirement and a pin number directly. A passing pin shows just the two reference volumes.

**To capture your own fixture**, run `maccad_recognize_plate` and select the appropriate `group` from the returned list. Call `maccad_capture_fixture` with that group, the document, revision, body and a name. For Chertan’s group 4, use `pinDiameterMM: 5`, `landInsideDiameterMM: 6` and `landWidthMM: 1.5`. This requires a clear Ø5 mm cylinder and a solid annulus from Ø6 to Ø9 mm along the straight bore. The annulus starts below any counterbore or countersink. Review the returned `requirement` and `passed` result. Use `maccad_get_requirements` and include any checks you want to keep when replacing the list with `maccad_set_requirements`. Save the document to persist them.

Pins are fixed in assembly coordinates from the entry face to the original floor or exit. Moving the plate relative to the fixture can fail. The check covers the specified cylinders and lands in one body. It does not test a longer insertion path, other bodies, or screw head seating. Use up to 64 pins per fixture and 128 across checks and tolerance corners, including study rows.

### Match a revised STEP plate

> A supplier sent two revisions. For each one, find the edits that reproduce it on our editable plate, show me the material changes, and tell me whether the original fixture still fits. Leave both reference files alone.

Start with a separate copy of [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate) for each comparison. Import [revision B](../Examples/exchange/233-chertan-b.step) or [revision C](../Examples/exchange/233-chertan-c.step) into another document with `maccad_import_step`. Use the `plate` catalog or the full server.

1. Call `maccad_match_plate` on the editable document with its `revision` and `body`. Supply a `target` object with the other document’s `document`, `revision` and `body`.
2. Inspect `changes` for proposed values in millimeters and degrees. Wait for `maccad_plan_status` to return **ready** and read `results[0]`. MacCad aligns the rebuilt plate to the target for the comparison. It accepts a match only when the volumes agree and both `extraMM3` and `missingMM3` are zero. This compares shapes independently of their placement. The target stays unchanged. If the shapes already match, the tool returns **unchanged** without opening a plan.
3. Use `maccad_material_difference` with the editable body and `planId` to compare the proposal to your original. Run `maccad_verify_design` with the same plan, `requirements: "saved"` and `includeFailureImage: true`. Repeat the requirements on `maccad_apply_plan` to enforce the fixture, or discard the proposal with `maccad_cancel_plan`.

| Reference | Inferred edits | Fixture result |
| --- | --- | --- |
| B | Corner bores Ø9 → 9.5 mm, dial bores Ø5.5 → 5.8 mm, center bore Ø45 → 46 mm | Both checks pass. About 1,588.67 mm³ is removed. |
| C | Pitch diameter 78 → 84 mm and phase 15° → 12° | The dial pins fail. About 3,857.734 mm³ is removed and the same amount added, leaving total volume unchanged. |

[![Revision C removes and adds twelve equal-volume regions at different positions](../Examples/screenshots/233-chertan-revision.webp)](../Examples/screenshots/233-chertan-revision.webp)

Match one fully rebuilt editable plate using its recovered parameter names and the same `linkMargins` and `inferCircles` settings. The matching tool expects corresponding groups, sides and driver order. A reoriented plate with reversed axes, new holes, a group that splits, renamed drivers or changed formulas can prevent a match. Locked and dependent dimensions stay protected. For a structural revision, recover the reference as a separate model.

## Refresh linked dimensions

> Update Kraz to match the new front pattern on Chertan. Preserve the back pattern. Reject the update if either fixture fails.

Open copies of [Chertan and Kraz](assembly-motion.md#link-dimensions-between-designs). In the `plate` or `studies` catalog, call `maccad_list_dimension_links` on Kraz. Each target reports the last accepted value, its source document and parameter identities, and the dependent parameters and features. With the source open, compare `proposedValue` and `value`. If several open copies share an identity, choose the intended handle explicitly.

1. With `maccad_edit_parameter`, preview Chertan’s `pitch_diameter_1` at **78.2 mm**. Apply it and read its new revision.
2. Call `maccad_edit_dimension_links` with Kraz’s document and revision, `action: "refresh"` and `source` containing Chertan’s open `document` and `revision`. Omit `targets` to refresh all links from this source. If the result is **unchanged**, there is no plan to apply.
3. Wait for `maccad_plan_status` to be **ready**. Inspect `maccad_review_changes`, then use `maccad_verify_design` on the preview with `requirements: "saved"`. Pass the same checks to `maccad_apply_plan`. Changing or closing the source invalidates Apply. Undo reverses the group together.
4. Repeat at **80 mm**. Only **Front mounting pattern** fails. Use `maccad_inspect_fixture` to locate the obstruction and `maccad_cancel_plan` to leave Kraz unchanged.

For a new connection, use `action: "link"` on an independent target with a source handle and revision and up to 64 bindings. For example, `"bindings":[{"target":"bore","source":"journal","factor":1,"offset":0.06}]` adds 0.06 mm to the journal diameter. Length offsets use mm, angles use degrees. Use `"relink"` to explicitly replace a lost source. Use `"detach"` with `"targets":["bore"]` and no source to make the last value independent. Links track parameter identities through renames. Deleting and recreating the same name cannot silently redirect a link.

For configurable gears, belts, cams, actuators and bearings, [insert a mechanism](mechanical-design.md#insert-a-mechanism) with `dimensions` from the catalog. Read `metrics`, `trace` and `parameters` before previewing. Use [machining and inspection planning](solid-modeling.md#plan-machining-and-inspection) for stock, tooling, sequences and dimensioned setup packets.

## Fit a coupling to two shafts

[Resize the Atlas servo](mechanical-design.md#resize-the-atlas-servo) to try a worm motor, three fit checks, a 23-body withdrawal and a drawing update on a copy. Use `maccad_design_motion_enclosure` to [build around a moving branch](mechanical-design.md#build-an-enclosure-around-a-motion). For a [complete motor drive](mechanical-design.md#build-the-case-through-mcp), use `motor: true` with optional `checkName` to keep a cavity check linked to the generated body.

For a turned part, [plot nominal shaft stress](mechanical-design.md#read-a-shaft-stress-map) against the actual stepped profile. Call `maccad_assembly_lens` to [reveal components, gaps, drive paths, dependencies and assembly order](mechanical-design.md#see-inside-an-assembly). Use `maccad_engineering` for [mechanical estimates and their assumptions](mechanical-design.md#estimate-a-mechanism). For bearing seats, see [Fit a bearing through MCP](mechanical-design.md#fit-a-bearing-through-mcp) for `maccad_mechanical_catalog` and `maccad_insert_mechanical_part`.

> Join these opposed 14 and 18 mm journals with a turned sleeve. Keep 0.03 mm radial clearance, allow 16 mm engagement on each side and check the rest of the assembly before applying.

Use the `motion` catalog. [Atlas Input Coupling](../Examples/collections/hardware.md#235-atlas-input-coupling) shows the completed stack. To generate the blank, start with just the two shafts. Atlas uses a 4 mm gap between the ends. The tool works in assembled coordinates, including on tilted axes.

1. Call `maccad_get_topology` on each body with `kind: "edge"` and `filter: {"curve":"circle"}`. Select a full outer circular edge at each facing end. Use the two returned selectors as `first` and `second`.
2. Call `maccad_design_coupling` with the open document and revision, the two selectors, `engagementMM: 16`, `radialClearanceMM: 0.03` and `wallMM: 5`. To drive a bore from a named shaft diameter, add `diameterParameter` to that selector. Otherwise the measured size becomes a new independent dimension. Optional `prefix` defaults to `coupling`.
3. Check the proposed **36 mm** length, **28.06 mm** outside diameter and **14.06 / 18.06 mm** bores. Repeat with `preview: true`. A **ready** plan means MacCad measured both gaps on the new solid and found no overlap with the other assembled bodies, including hidden parts. Review the proposal and use `maccad_apply_plan` or `maccad_cancel_plan`.

The profile includes end chamfers and a central relief. The captured axis and end spacing describe the current pose. Recheck after moving either shaft. The blank still needs an appropriate way to retain the shafts and transmit torque.

## Design an adapter between two bolt circles

> Can we keep the original mounting holes and use revision C? Design a 12 mm thick adapter. Tell me how far the other part needs to turn, and keep both patterns as checks.

[![Kraz with the two mounting patterns interleaved](../Examples/screenshots/234-kraz.webp)](../Examples/collections/hardware.md#234-kraz-adapter)

Open [Chertan](../Examples/233%20Chertan%20Fixture%20Plate.maccad) and import [revision C](../Examples/exchange/233-chertan-c.step) into a separate document with `maccad_import_step`. In the `plate` catalog, call `maccad_design_adapter` with the first document’s `document`, `revision` and `body`. Supply the second set of identifiers in `other`. When there are multiple patterns, use the one-based `circle` number from `maccad_recognize_plate` on the corresponding side.

| Argument | Value for Kraz |
| --- | --- |
| `outsideDiameterMM`, `boreDiameterMM`, `thicknessMM` | 100, 52, 12 |
| `minimumWebMM` | 2 |
| `frontCounterbore` | `{"diameterMM":10.5,"depthMM":5.5}` |
| `clocking` | First `"fixed"`, then `"maximizeGap"` |

1. With the recovered X and Y axes aligned, the two sets of twelve Ø5.5 mm drills sit on Ø78 mm at 15° and Ø84 mm at 12°. The fixed pattern overlaps by **4.327 mm**. No preview is created.
2. If the mating part is free to turn, `"maximizeGap"` suggests **−12°**, setting the back phase to 0° and leaving **2.983 mm** of projected material. Read `backPhaseWindowsDegrees` for all usable back phases, about 0°–1.464° and 28.536°–30° in each 30° repeat. Adding the same `backCounterbore` leaves only 0.483 mm at best, so omit it for Kraz.
3. To build the part, repeat the feasible request with `preview: true` and `preservePatterns: {"radialAllowanceMM":0.25,"landWidthMM":1.5}`. MacCad checks for one solid with the expected volume (57,773.89 mm³) and tests 24 Ø5 mm pins with Ø6 to Ø9 mm annular lands. Use the **new** document `id` and `planId` with `maccad_plan_status`. Once ready, run `maccad_apply_plan` with `requirements: "saved"`, then save under a new name. The [example](../Examples/collections/hardware.md#234-kraz-adapter) adds a turned brass finish and three Studio views.

The ring inherits drill sizes. Specify recesses separately. Web clearance uses the largest projected cut on either face. Check available rotation, seating, hardware access and strength for the real assembly. The two source documents stay unchanged. The saved gauges retain the chosen alignment even after both sources close.

## Recover an editable turning from STEP

> Read the Proxima spindle from STEP. Rebuild it in a fresh document as a constrained turning. Check the result against the imported solid. Increase all three cooling ribs to 67 mm without changing the adjacent chamfer. Show me the added material before applying.

Start with the [STEP file](../Examples/exchange/231-proxima.step). In the app, try [Model → Recover Turning…](solid-modeling.md#recover-a-turned-part-from-step). Compare your result with the [editable model](../Examples/collections/machine-tools.md#231-proxima-spindle) and [four-sheet drawing](../Examples/drawings/231-proxima-turning.pdf). Use the full server or launch MacCad with `--mcp --mcp-tools turning`.

1. Create an empty document with `maccad_new_document`. Pass its handle, revision and the absolute STEP path to `maccad_import_step`. Read the returned revision and body ID.
2. Call `maccad_recover_turning` with those values. MacCad intersects the solid with a radial plane, revolves that section, compares the volumes and checks for leftover material in both directions.

```json
{
  "document": "<import document>",
  "revision": 1,
  "body": "<solid ID>",
  "linkEqualLands": true
}
```

3. Expect 60 segments and 67 parameters. Use the **new** `id` as `document` from here on. Poll `maccad_plan_status` with `compact: true` until the matching `planId` is ready. Omit `compact` for step results and bodies. Inspect the preview, a constrained XZ sketch revolved about +X starting at zero.
4. Apply with `maccad_apply_plan` using the new handle and `planId`. Read the new body ID with `maccad_design_brief`. To abandon a preview, use `maccad_cancel_plan` and close the empty document. Both paths leave the import unchanged.
5. Call `maccad_recognize_turning` on each body to compare their ordered segment coordinates. Each `fromMM` and `toMM` pair gives **axial station and diameter**. The origin and unit axis describe the source placement. The example has a volume of **198,738.20 mm³**. Its 36 positive stations plus the origin give 37 entries in the [turning schedule](shop-drawings.md#draw-a-turning-schedule).
6. In the recovered document, preview `land_diameter_7` at **67 mm** using `maccad_edit_parameter`. Call [`maccad_material_difference`](#see-what-material-changed) on the proposed spindle. Expect **three added regions**, **936.19 mm³** added and no cuts. The chamfer beginning at X = 23 mm stays at 66 mm. Cancel the plan or apply it and save to a new path.

**To inspect or customize the recipe first**, use read-only `maccad_recognize_turning` on the import with `includeSteps: true`. Look for `verified: true`. Send the returned `steps` to `maccad_preview_plan` in a **new empty document**. The first step replaces the parameter list. Use the same review and apply steps above.

A **land** is a cylindrical portion of the outside surface. Equal outer lands share a diameter by default. Equal cylindrical bores share their own diameter. Corners stay independent. Set `linkEqualLands: false` to give each continuous cylindrical run its own diameter. The segment fields `fromDiameter`, `toDiameter`, `fromStation` and `toStation` name the proposed parameters. Zero coordinates are fixed. These are inferred relationships. Review them before editing.

Choose a single coaxial turning with a simple closed half section of 3–64 straight segments. Cylinders, shoulders, straight tapers, chamfers and straight-sided grooves work. Fillet arcs, threads, cross holes, flats, keyways and other non-rotational details are outside this tool’s scope. The recipe reconstructs shape. Original assembly placement, feature history, finishes, tolerances and design intent need separate review.

### Recover a family from STEP samples

> Compare three mandrels. Show which equal diameters need independent controls. Recover one editable part with three configurations, then check each size against its STEP source before saving.

Import [Standard](../Examples/exchange/232-shaula-standard.step), [Extended](../Examples/exchange/232-shaula-extended.step) and [Heavy](../Examples/exchange/232-shaula-heavy.step) into separate empty documents. Keep all three open. Call `maccad_recover_turning` with their current handles, revisions and body IDs.

```json
{
  "document": "<standard handle>",
  "revision": 1,
  "body": "<standard solid>",
  "baseName": "Standard",
  "inferOffsets": true,
  "variants": [
    {"document": "<extended handle>", "revision": 1, "body": "<extended solid>", "name": "Extended"},
    {"document": "<heavy handle>", "revision": 1, "body": "<heavy solid>", "name": "Heavy"}
  ]
}
```

The base has four Ø24 runs. Compare the two ends across all three sizes and a different pattern emerges.

| Configuration | Length | Front pair · `land_diameter_1` | Rear pair · `land_diameter_8` |
| --- | ---: | ---: | ---: |
| Standard | 96 mm | 24 mm | 24 mm |
| Extended | 114 mm | 24 mm | 20 mm |
| Heavy | 96 mm | 28 mm | 24 mm |

- Read `splitDiameters` to see which single-sample groups split. Each configuration’s `changesMM` gives its **new values** relative to the base. The recovered Shaula model has 58 parameters. Use `maccad_list_parameters` in that copy for the actual driver names. Recognizing Standard alone would group all four runs again.
- Use the **new** document ID and matching plan ID to review and apply the family in one undoable operation. The base size stays active. Read `maccad_list_configurations`, then pass the saved IDs to `maccad_compare_configurations`. Check each row’s body size and volume against its import.
- For a profile check, use `maccad_preview_configuration` and apply each size in the copy. Call `maccad_recognize_turning` with `linkEqualLands: false` on the copy and its source. Compare the 55 segment endpoints. Return to Standard before saving. [Try the finished family](../Examples/collections/machine-tools.md#232-shaula-mandrel-family).

Supply 1–4 variants with distinct names and shapes. The base name defaults to **Original**. The ordered stations, shoulders, cylindrical runs and taper directions must correspond. When a part faces the opposite way, confirm the orientation and set `reverseAxis: true` on that variant. Compare its section from the other end. MacCad links matching outer runs or matching bore runs only when they agree in every sample. Set `linkEqualLands: false` to keep each run independent. Check the proposed links against the intended fit.

**Teach MacCad which dimensions move together.** The optional `inferOffsets` setting requires variants. It links adjacent axial positions that move together by a nonzero amount and preserve their spacing across every sample. The rightmost station drives each group. A taper tip can also follow an adjacent land or bore when the diameter difference stays constant as the size changes. Stationary groups remain independent.

Read `inferredFormulas` before applying. Shaula returns eight formulas. Six hold the tail together, including `station_29 = station_35 - 26 mm`. Two preserve the chamfers, including `corner_diameter_8 = land_diameter_8 - 2 mm`. From Standard, preview **108 mm** for `station_35`. The shoulder at 67 mm stays fixed. The last seven positions become **82, 91, 94, 95, 97, 107 and 108 mm**. The net volume increase is **2,450.442 mm³**. A constant offset in the samples may be coincidental. Omit `inferOffsets` to keep the stations and corners independently editable.

### Check every saved configuration before applying

> Does every mandrel fit a 110 mm fixture with a Ø24 rear seat? Show the first mismatched surface. Preserve the current parameters, Standard and Heavy. Adjust only Extended and rerun the original checks before applying.

Use a copy of [Shaula](../Examples/collections/machine-tools.md#232-shaula-mandrel-family) and the [fixture requirements](../Examples/requirements/232-shaula-fixture.json). The fixture is an exercise. Its limits are deliberately narrower than the family. The probe references the example’s body ID. Capture a new [line probe](#preserve-a-passage-through-an-edit) for a newly recovered copy.

1. Send the file’s `requirements` array to `maccad_verify_design` with the document, revision, `configurations: "all"` and `includeFailureImage: true`. The active part passes. The overall result fails. **Extended** is 114 mm long, and the line at X = 64 mm sees a 2 mm inward shift on each side of the rear seat.
2. Read `maccad_list_configurations`. Use `maccad_edit_configuration` on Extended with two `overrides`. Use the returned `parameterID` for `station_35` with `formula: {"text":"108 mm","lengthUnit":"mm"}` and the ID for `land_diameter_8` with the value **24 mm**.
3. Wait for the plan to be ready. Verify again with the same checks, `configurations: "all"` and `planId`. Expect every size to pass. Repeat the requirements and configuration selection on `maccad_apply_plan`. A failure leaves the preview open for inspection or cancellation.

[![MacCad probe through Extended with the failed rear surface marked](../Examples/screenshots/232-shaula-seat.webp)](../Examples/screenshots/232-shaula-seat.webp)

`primaryPassed` covers the current model, plan or study row. `passed` also requires all requested saved sizes to pass. Each entry in `configurations` identifies a size and any failed checks or rebuild error. Use `requirements: "saved"` for checks stored with the document. Omit `configurations` for the primary model alone. A plan that repairs a particular size always includes that size as well. The selection `"all"` uses the candidate’s saved sizes. To require particular configurations to still exist, supply their IDs as an array instead. Missing IDs, duplicates and empty selections fail.

To replay a failed inspection, include its `configurationID` along with the original document, revision and any plan or study reference. A single `configurationID` also works with world-coordinate probes, clearance inspections, assembly and drive checks, motion ranges, motion envelopes, travel reports and removal checks. MacCad rebuilds the chosen size privately before applying any temporary variation.

Run this from the unzipped repository with MacCad in Applications. Expect exit code **1** on the unmodified family. The PNG destination must be new.

```sh
python3 Scripts/verify-design.py --app /Applications/MacCad.app 'Examples/232 Shaula Mandrel Family.maccad' \
  Examples/requirements/232-shaula-fixture.json --all-configurations --failure-image Shaula.png
```

### Repair one saved size

> Fit Extended to the same fixture without changing the active model or any other size. Shorten the part by at most 6 mm. Increase the diameter of the rear seats by at most 4 mm. Use 2 mm increments. Show the smallest passing edit.

Use the same [fixture checks](../Examples/requirements/232-shaula-fixture.json) on [Shaula](../Examples/collections/machine-tools.md#232-shaula-mandrel-family). Include their `requirements` array with the document, revision and these fields on `maccad_repair_design`. Get the configuration ID from `maccad_list_configurations`.

```json
{
  "configurationID": "<Extended ID>",
  "drivers": [
    {"name": "station_35", "step": 2, "decrease": 3, "increase": 0},
    {"name": "land_diameter_8", "step": 2, "decrease": 0, "increase": 2}
  ]
}
```

1. Poll `maccad_study_status` with `studyID`. Row zero is **Extended**, 114 mm long with Ø20 seats. Without the configuration ID, the active Standard model would already pass. The search tests the allowed grid in order of total steps. It needs **four steps** to reach 110 mm and Ø24.
2. Inspect the first `rankedIndices` entry with `maccad_render_study` or [open the offline comparison](../Examples/studies/232-shaula-repair.html). Choose **Compare with baseline**. The tail retracts 4 mm and the end chamfer follows the seat. `allowedBodyIDs` and `materialLimits` compare edits to the original Extended solid.
3. Use `maccad_preview_study` with the chosen index. The plan changes two saved overrides. The active viewport still shows Standard. Choose **Compare Size…** in the inspector to review Extended with a movable divider. Read `maccad_plan_status` for the configuration name, edits and verified measurements. Check the plan ID with `maccad_verify_design` and `configurations: "all"`. Repeat those requirements and the configuration selection on `maccad_apply_plan`.
4. Save a copy and compare the three configurations. Only Extended changes. The active dimensions, Standard and Heavy stay intact.

**Inspect the stock change.** Use `maccad_review_changes` or `maccad_material_difference` on either the study row or the ready plan. A repair automatically compares the selected configuration before and after. Shaula adds **3,073.525 mm³** and removes **1,132.021 mm³** in three regions each. The net increase alone hides the cuts.

[![MacCad comparison of Extended, with removed material in red and added material in blue](../Examples/screenshots/232-shaula-material.webp)](../Examples/screenshots/232-shaula-material.webp)

For an ordinary plan that edits a saved configuration, pass its `configurationID` on the two comparison tools. At Apply, repeat the requirements and include that ID in `configurations`. Body and material limits then cover the active design and each requested size. A configuration repair always includes its target in these checks. Comparing stock requires the same configuration to exist on both sides.

Start from a size that rebuilds. Each driver must be captured in the selected configuration, unlocked and independent. A search that reaches its trial limit only describes the rows it checked.

### Explore a turning in a browser

Use the [Proxima setup sheet](../Examples/studies/231-proxima-setup.html) for a worked inspection. Open the downloaded HTML locally.

### Plan and inspect a milled plate

1. On [Chertan](../Examples/collections/fixtures.md#233-chertan-fixture-plate), send `document`, `revision`, the plate `body` and `readings:[]` to `maccad_recognize_plate`. The optional `shop` report includes the sample `machine`, `operations`, setup order, warnings, removed volume and inspectable `dimensions`. These measurements use the recovered top-view axes even on the underside.
2. Return the complete `machine` object with `fluteMM:1` to see the 13 depth warnings. Restore `fluteMM:18`. Enter actual shop values for travel, stock, cutter diameter, flute length, reach, holder diameter, countersink diameter and included angle, and the two jaw dimensions. [Review the assumptions](solid-modeling.md#plan-a-mill-setup).
3. Add `readings:[{"dimension":"thickness","actualMM":16.01,"lowerMM":-0.02,"upperMM":0.02}]`. The result includes the signed deviation and verdict. Try 16.03 mm for a failure.
4. Send those inputs and an absolute `.html` path to `maccad_export_mill`. Choose a fresh file or explicitly set `overwrite:true`. The [printable sheet](../Examples/studies/233-chertan-mill.html) includes playback, coordinates and inspection results. Both tools work in the `plate` toolset.

### Record a turning inspection

For the [standalone animated setup sheet](../Examples/studies/231-proxima-lathe.html), use `maccad_export_turning` with `setupOnly:true` and the same machine, readings and output arguments. Omit that flag to export the dimension explorer.

Send `readings: []` to `maccad_recognize_turning` with the current document, revision and body. Review `shop.machine`, adjust its seven dimensions in millimeters, then pass it back as `machine`. Inspect the ordered section edges in `shop.operations`, the global `warnings` and the assumptions in `scope`. The shop report always uses the original geometry. Browser edits affect the interactive section only.

For Proxima’s 66 mm ribs, send the following field on recognition or `maccad_export_turning`. The first reading passes and the second exceeds the upper deviation by 0.01 mm. Use the same `linkEqualLands` setting when reusing dimension names. The HTML includes the measurements and can be printed offline.

```json
{
  "readings": [
    {"dimension":"land_diameter_7","actualMM":66.01,"lowerMM":-0.02,"upperMM":0.02},
    {"dimension":"land_diameter_7","actualMM":66.03,"lowerMM":-0.02,"upperMM":0.02}
  ]
}
```

### Edit a section offline

[Download Proxima’s interactive section](../Examples/studies/231-proxima.html) and open it locally in a browser. Choose **Outer land 7** in the dimension list. Change **Try mm** from 66 to 67. The amber highlights track all three ribs. The dashed outline traces the source. The estimated net volume grows by **936.195 mm³**.

Select **Copy request** and paste into the MCP client that has the recovered model open. If the browser blocks clipboard access, copy the selected text manually. The request asks for a fresh native preview. The offline page never edits the document.

To create another explorer, call `maccad_export_turning` with the document, revision and body ID plus an absolute `path` ending in `.html`. Optional `focusParameter` selects the first dimension. For Proxima, use `"focusParameter": "land_diameter_7"`. Keep `linkEqualLands` consistent with the recovery recipe. The file embeds the section, dimensions and a Studio image of the original body. It works without a network connection.

You can pick a feature in the section or use **Outer lands**, **Bores**, **Stations** and **Corners** to reach narrow features. Try one dimension at a time. The diagram checks station order and section crossings. It calculates the volume by summing cylinders and tapered sections and subtracting the bore. MacCad still needs to solve the sketch, rebuild the solid and check the fit.

## Design an indexer from requirements

Load the [motion catalog](#load-a-smaller-tool-catalog). [Lyra](../Examples/collections/mechanisms.md#251-lyra-indexer) starts with a design request.

> Give me three six-station mechanisms with a 0.4-second index window. Fit the assembly within 150 mm and leave at least 0.1 mm on each side of the roller. Favor the smallest midpoint angle error.

Call `maccad_design_indexer` without a document.

```json
{
  "intent": {"positions": 6, "indexSeconds": 0.4, "envelopeMM": 150, "minimumPlayMM": 0.1},
  "objective": "precision",
  "rank": 1
}
```

[![Five feasible roller sizes, housing spans and angular errors from the native comparison export](../Examples/screenshots/251-alternatives.webp)](../Examples/screenshots/251-alternatives.webp)

The search evaluates straight-slot external Geneva mechanisms with five roller sizes and center distances in 0.5 mm increments. It keeps at most one candidate per roller size. `precision` minimizes angular lag halfway through the index. `compact` minimizes span and `roller` favors a larger roller. Each alternative includes 61 angles. Add an absolute PNG `path` to export the comparison. An unavailable rank returns a reason without modeling steps.

1. Read `reason` and `alternatives`. Lyra’s first rank uses a **62 mm** center distance, **31 mm** throw, **3.6 mm** roller and **3.8 mm** slots. Its nominal span is **149.38 mm**. At 50 rpm the index window spans the middle third of the 1.2-second cycle. The midpoint lags the nominal 30° by about **0.185°**.
2. Use `maccad_new_document`, then `maccad_preview_plan` with that handle, revision and the returned `steps`. Poll `maccad_plan_status` until ready. Inspect the candidate and use `maccad_apply_plan` with its plan ID. Repeat with ranks 2 and 3 in separate new documents.
3. Run `maccad_motor` with `action: "check"` and `samples: 61`. All three examples completed all 61 poses without sampled overlaps. Side play is the clearance on **each side of a centered roller**. During engagement one side comes into contact. A whole-assembly minimum gap of 0.1 mm would reject the intended drive contact.
4. Save and reopen. Read `maccad_motor` with `action: "status"`. The saved `drive.intent` travels with the model. Copy the drive, change `rpm` to 25 and pass the copy to `action: "resolve"`. Only the 0.4-second window fails. The reported 0.8 seconds, event fraction and suggested correction explain why. To accept a revision, use `action: "save"` with the current revision. Resolve and analyze leave the document unchanged.

The span check measures the largest rest-pose bounding-box dimension of the assembly. The index window runs from geometric entry through seating. Use the separate swept-space and clearance tools for moving envelopes. The optimizer covers this family of indexers and does not size bearings or certify loads.

## Run Regent through MCP

Open a disposable copy of [247 Regent Automatic](../Examples/collections/clocks.md#247-regent-automatic). Use `maccad_motor` with its document handle. Read `drive.stages` from `status` instead of copying body IDs across documents.

| Action | Arguments and observations |
| --- | --- |
| `analyze` | Pass `bodyID` from the index stage’s `contact.wheel`. Choose 3–601 `samples` and optionally an absolute PNG `path`. Each row in `graph.samples` gives time, displacement, velocity, input rpm, torque, force, phase and the slot gap while engaged. |
| `show` | Set `fraction` to 0.5, `trailBody` to the wheel ID and `ghosts` to true. Use an empty string to clear the trail. `fraction` measures elapsed time. `progress` measures input travel after acceleration. |
| `step` | Use `frames: 12` and `fps: 24` to advance half a second, or −12 frames to return. `play` accepts a `rate` of 0.05–4. Pause or close before editing. |
| `resolve` | Supply a copy of `drive` with `load.torqueNm` set to 0.4. `stalled` becomes true against 0.42 N·m resistance. Restore 1.5 and change `intent.indexSeconds` to 3 to fail only the timing check. |
| `check` | Inspect each sampled pose and its issue count. `sweep` tests continuous travel with bounds. A contact or unresolved interval needs separate review. |

**Building the drive.** Use `load` with `torqueNm`, `resistanceNm` and `inertiaKgM2` referred to the crank. Put the roller on the motor and the slotted wheel on a `rotateTrack` stage with `contact: {roller, wheel, slots}` instead of keys. A separate `rotateTrack` accepts `independentRPM` in place of keys or `transmission: {backlashDegrees, ratchetTeeth}` alongside one cycle of rotation keys. Use zero teeth to disable the pawl.

On a `slideTrack`, pass an earlier rotating disk ID as `eccentric` instead of keys for a perpendicular flat tappet. With keys, add `slider` with `massKg`, `stiffnessNPerMM`, `dampingNsPerM`, `frictionN`, `gravityMPerS2`, `lowerMM` and `upperMM` for spring response. X and Y slides accept an additional Z key track in `crossTravel`. The [motion guide](assembly-motion.md#run-regent) explains the assumptions. Use `maccad_export_animation` in `motor` or `cinematicCutaway` mode with `ghostBodyIDs` for the film.

Run [the Regent verification script](../Scripts/verify-regent.py) with the local executable. It uses temporary copies, checks the 399 linked bodies, both cam lifts, stock transfer, counter, saved targets, stall and sampled poses.

## Design a gear train from a ratio

> Build a 6:1 reduction with coaxial input and output, 54 mm between shafts and no gear larger than 84 mm. Show me the alternatives, check the fit, then run it at 60 RPM.

[![Alrescha’s stacked steel and brass gears](../Examples/screenshots/228-alrescha.webp)](../Examples/videos/228-alrescha.mp4)

**Search.** Send this to `maccad_design_gear_train` in the full or `motion` catalog. No open document is needed.

```json
{
  "layout": "reverted", "reduction": 6, "moduleMM": 1.5,
  "centerDistanceMM": 54, "maxOutsideDiameterMM": 84,
  "faceWidthMM": 7, "stageGapMM": 1.6, "boreDiameterMM": 8,
  "motorRPM": 60
}
```

**Compare.** Two exact solutions fit. The first puts an **18/54** pair below a **24/48** pair. Their reductions multiply to **3 × 2 = 6**. Set `rank` to **2** to reverse the stage order. The four gear blanks fit within **133.5 × 84 × 15.6 mm**. Try `maxWidthMM: 132` and look for `ratioMiss`. MacCad shows nearby alternatives and withholds construction steps.

**Build.** Call `maccad_new_document`. Give its ID and revision to `maccad_preview_plan` with the returned `steps` from a `matched` result. Review `maccad_plan_status` when ready. The last step checks all six pairs of solids. The smallest initial gap is about **0.07047 mm**. The motor step shows ratios **1, −⅓, ⅙**. Apply the plan with `maccad_apply_plan` for one undoable edit. Call `maccad_motor` with `action: "play"`, then `"close"` to return to the saved pose.

**Customize.** The steps create editable gears and Gear Mesh constraints. [Alrescha](../Examples/collections/gears.md#228-alrescha-reduction-drive) adds [spoke windows](#make-a-spoked-gear), shafts, a case and details attached to the rotating stages. Open the [native movie](../Examples/videos/228-alrescha.mp4) or edit the example and [export another](#run-a-motor-and-export-a-movie).

| Setting | How to choose |
| --- | --- |
| `layout` | `pair` gives a single reversing stage. `inline` places two stages along +X. `reverted` folds the second stage back onto the input axis. Both two-stage layouts keep the input direction. |
| `reduction` | Input speed divided by output speed. Each stage uses a wheel at least as large as its pinion. The search validates native external gears at 20° with zero profile shift. |
| `moduleMM`, `faceWidthMM` | Shared by every gear. Bore defaults to zero and tooth thinning to 5% of the module per gear. Set `toothThinningMM` to adjust. The two-stage axial gap defaults to 1 mm. |
| Packaging | `centerDistanceMM` fixes each pair’s shaft spacing. `maxOutsideDiameterMM` limits each tip circle. `maxWidthMM` limits the full X span. Candidate `sizeMM` gives X, Y and Z including full tip circles. |
| `maxErrorPercent`, `rank` | The default asks for an exact ratio. Review signed percentage error before relaxing it. Up to ten options are ranked by absolute error, then smallest maximum diameter and width. Only accepted ranks return steps. |
| `motorRPM` | Optional signed input speed. The drive runs for one output turn. A second pinion rides with the first wheel and drives the output. Omit this field to leave the motor unchanged. |

For a custom plan, `maccad_motor` accepts `action: "save"` and `drive` as a step, including earlier body aliases. A saved drive replaces any existing drive when the plan is applied. Preview clearances cover the initial pose of the generated gears. Inspect other parts, [sample motion](#run-a-motor-and-export-a-movie) and check the tooth geometry and tolerances separately.

## Design a planetary reducer

> Build a 4:1 planetary drive with five equally spaced planets and a stationary ring. Keep its outside diameter under 142 mm. Show me the tooth counts and check the starting fit before applying anything.

Call `maccad_design_planetary`. No document is needed for the search. The `motion` catalog includes the search and all commands used by its plan.

```json
{
  "reduction": 4,
  "planetCount": 5,
  "moduleMM": 2,
  "faceWidthMM": 8,
  "boreDiameterMM": 10,
  "rimThicknessMM": 8,
  "maxOutsideDiameterMM": 142,
  "motorRPM": 40
}
```

The matching layout has a **20-tooth sun**, five **20-tooth planets**, a **60-tooth internal ring** and a **40 mm orbit radius**. The ring measures **141 mm** across. MacCad checks planet spacing and whether the sun and ring can both mesh at every station. The sun drives the carrier at one quarter speed.

Open a new document. Pass the returned `steps` to `maccad_preview_plan`. Wait for `maccad_plan_status` to finish. The last step checks all **28 pairs** of the eight solids. Inspect the small gaps, then apply with `maccad_apply_plan`. The result includes the gears and carrier plate. Add pins, bearings and a housing to take it toward [Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive).

- Supply `reduction`, `moduleMM` and `faceWidthMM`. Choose 2–5 planets, default 3. Optional `centerDistanceMM` fixes the orbit radius. The default rim is three modules thick. The sun, planets and plate share a bore diameter, default zero. Positive tooth thinning defaults to 5% of the module.
- Review `candidates` in order of absolute ratio error, then outside diameter. `maxErrorPercent` defaults to zero. Only a matching `rank` returns plan steps. Lowering the diameter limit above to **136 mm** gives `noLayout`.
- Include `motorRPM` to save a drive for one carrier turn. For a custom drive, add a `carrier` stage with the plate as `body`, the sun as `driver` and the stationary ring as `fixedRing`. Each `planet` stage uses its gear as `body` and the carrier body as `driver`. Give all stages the same `axis`. MacCad calculates the centers and spin for both links. [See the motor controls](assembly-motion.md#drive-a-planet-carrier).

On a copy of Hyperion, run [these requirements](../Examples/requirements/229-hyperion.json) with `maccad_verify_design`. For the individual checks, pass either `drive` object to `maccad_check_drive` with the document and revision. A tooth pitch in the moving carrier frame takes **1/60** of the run. Replay the returned `inspection` with `maccad_inspect_clearance` to see the gap at that position.

[![Satellite 1 against the ring at 12 degrees of sun rotation](screenshots/hyperion-ring.png)](screenshots/hyperion-ring.png)

### Generate a two-stage helical reducer

Run [compound-reducer.py](../Scripts/compound-reducer.py) with the path to the MacCad 0.22.0 executable. It lists up to ten alternatives. Add `--rank 1 --output /tmp/Reducer.maccad` with an unused path to build one. The sample requests **12:1**, a 20 mm shaft and 6 mm pins. At 1.6 mm module, 25° pressure angle and 12° sun helix, the first compact candidate uses 18/15/48 and 22/14/50 teeth (sun/planet/ring). Its largest ring is **93.6 mm** across. At 90 rpm the final carrier turns at **7.5 rpm**.

To compare alternatives side by side, give the script a new folder name. From the root of a Debug checkout, run

```sh
python3 Scripts/compound-reducer.py /Applications/MacCad.app/Contents/MacOS/MacCad \
  --reduction 12 --shaft 20 --diameter 120 --module 1.6 --planets 3 --compare ~/Desktop/Reducers
```

Open **Reducers/index.html**. The script builds up to three distinct gear sets, skipping reversed stage orders. Each card shows a native render, the estimated blank volume, the volume of the finished solids and an assembly check at the starting position. Open each named package in MacCad to play its drive. Compare the same request with `--objective stock` in a fresh folder. The search inputs and measurements are also saved in **comparison.json**.

[![Three editable reducers with 93.6, 96.8 and 100 mm rings](screenshots/compound-reducers.png)](screenshots/compound-reducers.png)

In this run **rank 1** fits the smallest housing. If you can spare **3.2 mm** of extra diameter, **rank 3** uses **6.2%** less estimated blank stock and has **6.7%** less finished solid volume. All three drives deliver 7.5 rpm and pass all 66 body-pair checks at the starting position.

Set `twoStage:true` in `maccad_design_planetary`. Choose `objective` of `compact` for outside diameter, `stock` for calculated annular blank volume before tooth cutting, or `workshop` for distinct gear patterns. All candidates meet the requested ratio tolerance. The search uses the same module and planet count for both stages. `pinDiameterMM` sets planet and carrier pin holes separately from the shaft. Set `pressureAngleDegrees` and `helixAngleDegrees` on either a single or compound drive. Ring and planet helices oppose the sun.

Run `inputSteps` then `outputSteps` as separate previews in one fresh document. Inspect each clearance result before applying. With `motorRPM`, substitute the corresponding plan result’s `bodyID` for each stage-qualified alias in `motorTemplate`. The second sun rotates with the first carrier. The script saves the drive and checks its ratio. Check physical supports, load limits and full travel separately.

### Rank a gearbox by weight

[Lyra](../Examples/collections/gears.md#242-lyra-lightweight-reducer) needs a 20 mm shaft and room for a 96.8 mm ring. To build it with two alternatives, run the following with MacCad 0.22.0 and a fresh destination.

```sh
python3 Scripts/compound-reducer.py /Applications/MacCad.app/Contents/MacOS/MacCad \
  --objective mass --mill-travel 66 --blank-grams 650 --patterns 6 --compare ~/Desktop/Light
```

[![Three mass-ranked 12 to 1 gear sets and their envelope and part checks](screenshots/planetary-mass.png)](screenshots/planetary-mass.png)

The MCP search uses `twoStage: true`, `objective: "mass"`, `maxMillTravelMM: 66`, `maxBlankMassGrams: 650` and `maxGearPatterns: 6`. The lathe diameter limit applies to each ring. The mill travel limit covers the carrier’s pin circle plus one pin diameter. Gear patterns count distinct tooth counts per role. Try `--helix 0` for straight teeth. Check cutter availability, holding, approach and load ratings separately.

The search ranks estimated annular blanks. It assigns 7,850 kg/m³ to steel suns, 8,500 to brass rings and 2,700 to aluminum planets and carriers. The comparison sorts the resulting shortlist by finished solid mass. Model numbers retain their original search ranks. This run gave **383.2, 410.1 and 442.6 g**. The smallest gear set by diameter is 26.9 g heavier than Lyra. Each package includes saved static interference, mass and envelope checks. Its companion PDF shows the assembly. The drawing omits production tolerances.

For external spur gears, try `--layout reverted --reduction 9 --module 2 --shaft 12 --width 190 --output ~/Desktop/External.maccad`. The generator uses `maccad_design_gear_train` to build two coaxial 18/54 stages, six clear pairs, an output of 10 rpm and a **184 mm** overall span. At 180 mm available width there is no exact match. Use `--layout inline` to separate the input and output axes or `--layout pair --reduction 2` to reverse the output with one stage.

For [Talos](../Examples/collections/gears.md#243-talos-reverted-drive) run `python3 Scripts/compound-reducer.py /Applications/MacCad.app/Contents/MacOS/MacCad --layout reverted --objective mass --patterns 2 --blank-grams 730 --reduction 9 --module 1.5 --shaft 8 --face-width 7 --output ~/Desktop/Talos.maccad`. The four blanks total **725.65 g**. Reducing the budget to 725 g removes the match.

The `pair`, `inline` and `reverted` layouts accept `objective` values `compact`, `mass`, `stock` and `workshop` through `maccad_design_gear_train`. Ratio error comes first. Use `maxGearPatterns` from 2 to 4 and `maxBlankMassGrams` to reject designs before ranking. Pattern counts distinguish the steel pinions from the brass wheels. The returned steps set densities on the bodies.

## Review a battery change

> Can we fit a 40 mm battery in Falco Pro II? Show me the affected parts and try a smaller size if it clashes. Keep the original unchanged.

Open a copy of [357 Falco Pro II](../Examples/collections/transport.md#357-falco-pro-ii). Pass its document handle and revision with each check. [Engineering Review](engineering-review.md) uses the same solid geometry in the app.

1. Call `maccad_engineering_review` with the current revision. Expect `scope: "all"`, `complete: true` and `physicalClear: true` for the deployed assembly.
2. Add these fields to try a wider battery. The variation is temporary.

```json
{
  "variation": [{"name": "pack_width", "value": 40}],
  "affectedOnly": true,
  "includeDrivers": true
}
```

3. Both rail pairs appear under `added`. Each shares **345.6 mm³** with the battery case. The `drivers` list traces editable parameters upstream of each pair. Call `maccad_inspect_clearance` using the finding’s `inspectClearance` arguments to see the red shared solid. Add `trialSeparation.translationMM` to those arguments for a temporary bounds-based move of the first part. This isolates just the pair and ignores attachment constraints.
4. Repeat the 40 mm trial with `affectedOnly: false`. Check `comparisonComplete`, `before`, `added` and `resolved`. Use `variation` at **38 mm** to confirm the original fit. A ready `planId`, saved `configurationID` or measured `studyID` with `index` can also supply the comparison.
5. If the **current** model already has the oversized battery, ask `maccad_repair_design` to test a permitted reduction. These fields bound the search to the original and one smaller size.

```json
{
  "requirements": [{"name": "No interference", "assembly": {}}],
  "drivers": [{"name": "pack_width", "step": 2, "decrease": 1, "increase": 0}],
  "maxTrials": 2
}
```

Poll `maccad_study_status` and use the first verified `rankedIndices` entry with `maccad_engineering_review`. At **38 mm**, both pairs move to `resolved`. Use `maccad_preview_study` for the chosen row, then cancel or apply its plan. The [executable walkthrough](../Scripts/verify-engineering-review.py) tests this on a disposable copy, including save, reopen, undo and approval expiry.

### Read the results

- Use `bodyIDs` to inspect every pair involving selected bodies. Use `motorFraction` for one saved drive position. These controls apply to the current model. Comparisons can instead use `affectedOnly` to check changed solids against all neighbors. `collisionMilliseconds` times comparison and collision work after rebuilding.
- Only a complete, all-body, physically clear result covers the entire pose. `reviewed` permits approved overlaps. `openCount` includes expired decisions. `classification` reports overlap volume relative to the smaller body. Below 0.1% is small, 0.1% to below 25% is local, and 25% or more is substantial until 99.9999% is enclosed.
- Use `offset` and `limit` (1–100, default 25) to page findings. Follow `nextOffset`. Driver tracing defaults on except during incremental checks. It identifies possible controls without assuming which direction will clear the pair.
- To document intentional contact, use `maccad_set_interference` with the current revision, two `bodyIDs`, `action: "approve"`, `intent` (`pressFit`, `bonded`, `cosmetic` or `other`) and a nonempty `reason` up to 512 UTF-8 bytes. Only positive overlaps in the current assembled pose qualify. For `action: "revoke"`, omit intent and reason. Save to persist. An approval never hides a physical collision from `maccad_check_assembly`.
- Add `process` (`cnc`, `fdm` or `laser`) for the full default manufacturing screen, or `includeStacks: true` for saved tolerance studies. Comparisons also return `beforeManufacturing` and `beforeStacks` respectively. Inspect their completeness and unresolved references separately. Use the saved pose for both. [Set custom manufacturing limits](#review-manufacturing-corrections) with `maccad_manufacturing_checks`. Use `positions`, `pointsMM` and `nextStep` on relevant seat findings.
- Use `maccad_tolerance_studies` to save or remove a named stack. Call `maccad_stack_analysis` with just the revision and document to list studies or add `name` to measure one. [Compare matched races](precision-inspection.md#compare-matched-races-and-save-a-stack) shows how shared processes affect yield.
- Use `maccad_plan_removal` with the cartridge’s `bodyIDs` and up to nine `serviceSteps`. Each has a world `direction` such as `"+z"`, optional group `bodyIDs` and optional `distanceMM`. Omitting the distance takes that group fully out. For Falco, exit the latch along +Z, then the target along +Y. Check `checkedSteps`, `firstHit` on blocked moves, and `installation` on success. Only `localized: true` gives a bracket within 0.01 mm. Use `includeImage` with `page` for three moves per image. Pass the same route as `removal` to `maccad_export_animation` with `mode: "removal"` and `sequence` set to `remove`, `install` or `roundTrip`. See [the service exercise](assembly-motion.md#check-a-service-route).

## Find interference across an assembly

> Check the entire spindle, including hidden parts. Try a 39 mm bore without changing the saved design. Show which two parts collide and the volume they share.

Call `maccad_check_assembly` with the document and revision. It checks every active solid at the assembled position. On [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle), the supplied **40.06 mm** bore clears all **13,530 pairs**.

1. Repeat with `variation: [{"name":"bore","value":39}]`. One pair now shares about **5,211.90 mm³**. The bronze liner extends into the journal.
2. Pass the fields in `overlaps[0].inspection` to `maccad_inspect_clearance` with the document and revision. Keep any `planId` or study selection. The inspection includes the same temporary variation.
3. Try **40 mm**. The faces touch. This check allows contact. Use [a clearance requirement](#reuse-design-requirements) when you need a positive running gap.

[![The spindle assembled, the journal and liner separately, and their common volume in red](../Examples/screenshots/225-achernar-interference.webp)](../Examples/screenshots/225-achernar-interference.webp)

- **Scope** — Add `bodyIDs` to check every pair involving at least one of those bodies, including unselected neighbors. Use `motorFraction` to pose a saved drive at a single instant. The result covers that pose only.
- **Evidence** — Read `scopePairCount` for the number of pairs in scope and `solidProbes` for the ones that needed a solid intersection test after bounding checks. `overlaps` lists the largest volumes first. The default `limit` of 12, adjustable from 1 to 100, limits returned details. Counts cover the full scan unless `complete` is false. Kernel errors or exceeding 4,096 solid probes prevent a pass. Narrow the scope and investigate any issues.
- **Before applying** — Use [this requirement](../Examples/requirements/no-interference.json) on `maccad_verify_design`, `maccad_design_study` or `maccad_apply_plan`. An empty `assembly` checks all active parts. Add `bodyIDs` or `motorFraction` inside it for a narrower check. Allow up to eight assembly checks across all rows and tolerance corners. Use `includeFailureImage: true` on verification to see the largest overlap in the first failed check.

## Plan a removal sequence

> Can I remove the brass slide without taking off the bridge? You may set the pin and the red key aside. Check a 15 mm key too. Leave the document unchanged.

Open [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide). Resolve the first three names with `maccad_design_brief`. Call `maccad_plan_removal` with the document, revision and these fields from the supplied model.

```json
{
  "bodyIDs": ["28b76a5d-cb9d-47ec-8e60-16db4d9ad7c5"],
  "removableBodyIDs": ["b3aec38b-9d89-43f8-8e18-87bd32df0a0b", "5a348dd3-3d75-4a1f-9c68-c57583ca11bc"]
}
```

| Order | Part | World direction | Travel |
| --- | --- | --- | --- |
| 1 | Cross key | −Y | 49 mm |
| 2 | Keeper pin | +Z | 28.7 mm |
| 3 | Captive slide | +X | 82 mm |

Repeat with `variation: [{"name":"key_width","value":15}]`. Both widths pass [the assembled interference check](#find-interference-across-an-assembly). The wider key hits both **Throat** bodies when it moves toward −Y. Find them in `initialPaths` under the key’s `blockedBy` list, then match the IDs to `obstacles`. Each direction lists the first 12 blockers and 12 unverified obstacles by ID with total counts, before any parts move.

- **Scope** — Choose 1–1,000 target bodies to pull together and up to eight other bodies to set aside individually. All active solids count, including hidden obstacles. Each step moves beyond the original assembly bounds by `offsetMM` (default 2). Assume free space outside. Optional `directions` such as `["+x","-x"]` restrict only the final pull. The other parts can leave along any of the six world directions. A ready `planId` or a study row works too.
- **Result** — Only `clear` supplies verified steps. MacCad minimizes the number of pulls and then the total travel among verified routes. `blocked` rules out those straight pulls with the allowed parts. `unresolved` means a possible route still needs verification. Unsupported sweeps, kernel errors and the 1,024 pair probe limit can leave paths unverified.
- **Limits** — MacCad checks a moving solid against stationary obstacles over the entire translation. It allows contact. A sampled collision can prove a blockage. Samples alone never establish a clear path. Check the starting assembly separately for existing interference, including between members of a rigid group. Joints, threaded engagement, tools, lifting forces, rotations and bent paths are outside this check.

### Discover which parts must move

> Pull the brass slide to the right. You may set aside at most two parts. Work out which ones, in order.

Omit `removableBodyIDs`. Keep the slide in `bodyIDs` and use `"directions":["+x"], "discoverUpTo":2`. MacCad tests the obstacles it encounters along the route. It finds the red key and the pin without a list of candidate parts. A budget of **1** fails. Try these variations on a copy.

| Key width | Other parts allowed | Fixed bodies | Result for a +X exit |
| --- | --- | --- | --- |
| 14 mm | 2 | None | Key, then pin |
| 15 mm | 2 | None | Blocked |
| 15 mm | 3 | None | Foot and bed leave downward, then the pin drops out |
| 15 mm | 4 | Foot and Lapped bed | Back stop and key leave toward +Y, then the pin lifts |

Set `fixedBodyIDs` to the IDs of parts that must stay. Specify the exit direction when it matters. With every direction open, even the original slide can leave through the bottom after removing the foot and bed. These are geometric possibilities. Protect mounting hardware and any parts that must stay supported.

Discovery accepts **1–8** prerequisites. It explores at most **32** individual candidates and **256** combinations per search. Read `candidatesTested`, `searchLimited` and `probeLimitReached`. A returned sequence passes its own checks even when a limit prevents ruling out a better sequence. With no verified route, a search cutoff gives `unresolved`. To investigate further, supply explicit candidates or narrow the directions. On success, `initialPaths` includes the selected prerequisites. On failure it shows up to eight tested candidates.

### Find where a pull stops

> If I widen the red key to 14.55 mm, how far can I pull it before the guide lips catch? Show me one of the two gaps just before it stops.

On [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide), send the document and revision with these fields to `maccad_inspect_pull`.

```json
{
  "bodyID": "5a348dd3-3d75-4a1f-9c68-c57583ca11bc",
  "direction": "-y",
  "variation": [{"name":"key_width","value":14.55}],
  "resolutionMM": 0.001,
  "includeImage": true
}
```

Both guide lips obstruct the key after about **3.0045 mm**. Omit the variation and the 14 mm key travels the full **49 mm**. Change the target to the brass slide in **+X**. The pin limits travel to about **0.14 mm**.

[![The key approaching a guide lip and a magnified section through their remaining gap](../Examples/screenshots/230-janus-stop.webp)](../Examples/screenshots/230-janus-stop.webp)

- **Read the bounds** — `clearThroughMM` measures a verified clear sweep. `hitByMM` confirms an obstruction somewhere along that much travel, even if the final position is clear. Only `localized: true` puts the onset inside the requested interval or confirms an initial overlap. The default resolution is 0.01 mm. Contact without overlapping material is allowed.
- **Read the image** — For a localized stop, `inspection` replays one pair in `maccad_inspect_clearance`. It shifts the first body by `translationMM` and isolates the pair. The image shows the gap at `illustratedTravelMM`, up to 0.2 mm before the lower bound. The travel interval and the distance between the surfaces are different measurements.
- **Change the setup** — `setAsideBodyIDs` assumes up to eight parts are already out of the way. It does not check how they got there. Use [removal planning](#plan-a-removal-sequence) for that. You can trace a ready plan or a study row as well as the original design.
- **Diagnose a failed limit** — If the nominal route passes and a tolerance limit blocks it, look for `pullInspection` on the failing corner. The replay follows the first identifiable blocked single-body step, with the earlier parts set aside. Use `includeFailureImage: true` on `maccad_verify_design` to request a section and the measured `pullTrace`.

### Make an assembly or removal movie

[Watch Janus come apart and go back together](../Examples/videos/230-janus.mp4). Open a copy, recall **Cross key** and send these fields with the document, revision and an absolute output path ending in `.mp4` to `maccad_export_animation`.

```json
{
  "mode": "removal",
  "sequence": "roundTrip",
  "removal": {
    "bodyIDs": ["28b76a5d-cb9d-47ec-8e60-16db4d9ad7c5"],
    "directions": ["+x"],
    "discoverUpTo": 2
  }
}
```

MacCad computes a fresh sequence on the current model, including hidden parts, and uses the same camera for every step. The orthographic view uses the current Studio settings or Gallery lighting. The lower strip shows the step, part, world direction and distance. Each extracted part leaves the scene before the next pull. A blocked or unresolved route stops the export.

Choose `remove` for just the pulls (default) or `install` to reverse their order and direction. The 1080p movie defaults to 24 fps and two seconds per step. For Janus the round trip takes 12 seconds. Set `seconds` to change the total time, allowing at least half a second per move and up to 60 seconds overall. This export leaves saved drives, layouts and visibility unchanged.

### Keep a part removable after an edit

Add `includeImage: true` to the removal request. For the sheet below, use `cameraAngles: {"azimuth":-58,"elevation":43}`. MacCad shows the start and up to three verified pulls per page. Each part disappears after its step. Request `page` 2 or 3 for longer sequences. A blocked or unverified route has no sequence image.

[![Native Studio panels showing the key, pin and brass slide coming out in order](../Examples/screenshots/230-janus-sequence.webp)](../Examples/screenshots/230-janus-sequence.webp)

1. Load [Janus’s requirement](../Examples/requirements/230-janus.json) into `maccad_verify_design`. It checks the nominal key width and both ±0.15 mm limits. The same parts may be set aside at each width. The path can differ at each limit.
2. Pass the same `requirements` array to `maccad_design_study`. Use `axes: [{"name":"key_width","values":[14.3,14.4]}]`, `objective: "volumeMM3"` and `direction: "maximize"`. Select the red key in `bodyIDs`.
3. Both nominal sizes pass. At **14.55 mm**, the larger design fails. Only **14.3 mm** qualifies. Preview index 0 and supply the requirements again to `maccad_apply_plan` to enforce them before changing the model.

Up to eight removal and assembly checks may run in total across rows, nominal sizes and tolerance corners. The [Terminal verifier](#run-saved-checks-from-terminal) also prints each pull.

## Check a running gear mesh

> Check both pairs in Alrescha at nine positions over a tooth pitch. Show me the smallest sampled gap and the input angle where you found it. Leave the model unchanged.

Open [228 Alrescha Reduction Drive](../Examples/collections/gears.md#228-alrescha-reduction-drive). Use `maccad_design_brief` to find the **Stage 2 pinion** and **Stage 2 wheel**. Send their IDs to `maccad_check_drive` with the open document and current revision.

```json
{
  "bodyIDs": ["a7ff8d53-d953-4dd4-a167-a57d883e7d9c", "8969591d-608f-4fe3-8f58-e77c7660d489"],
  "oneTooth": true,
  "samples": 9,
  "minimumClearanceMM": 0.070,
  "maximumClearanceMM": 0.071
}
```

The 48-tooth output wheel advances one tooth while the input turns **45°**. The smallest gap in this run was **0.07047 mm** at **39.375°**. A second pose gives nearly the same gap at **5.625°**. Send the returned `inspection` fields to `maccad_inspect_clearance` with the same document and revision. It isolates the pair at that `motorFraction`, cuts through the closest points and magnifies the gap. For an upper-limit failure it selects the widest sample.

[![The native clearance sheet with the output gears, a section and a magnified tooth gap](../Examples/screenshots/228-alrescha-clearance.webp)](../Examples/screenshots/228-alrescha-clearance.webp)

**Why one tooth?** Nine positions across the whole drive are six output teeth apart. They all measure the same phase. MacCad warns when a step advances a whole number of tooth pitches. Use `oneTooth` on two directly meshed native gears, or choose `startFraction` and `endFraction` between 0 and 1 for any pair with at least one motor-driven body. A one-tooth scan can start later in the drive if there is enough travel left. Use 2–61 samples including both endpoints. Three or more give an interior measurement.

Only the selected poses and pair are checked. Contact and overlap fail. A passing set cannot rule out collisions between samples or elsewhere in the assembly. Use `maccad_motor` with `action: "check"` for whole-assembly overlap samples. For a pending edit supply `planId`, or inspect a study with `studyID` and `index`. Keep those fields and any `cornerIndex` or `variation` when replaying a measurement.

**Keep the fit through edits.** Reuse the [two gear checks](../Examples/requirements/228-alrescha.json) in `maccad_verify_design`, `maccad_design_study` or `maccad_apply_plan`. Each named `drive` check can include deviations for up to two parameters alongside `drive`. Allow up to 64 total positions including all rows and tolerance corners. Set `includeSamples` to false in verification for a summary.

### Check a continuous drive

Try the [Tourbillon hand clearance](assembly-motion.md#check-the-hand-gap) on a copy of example 244. Ask your client to run this check with the [motion catalog](#load-a-smaller-tool-catalog).

> Watch Minutes · lancet over the entire drive. Check a minimum gap of 0.03 mm, then 0.15 mm, using 512 pair probes for each sweep. Report the scope and status of each check. For a blocked interval, identify the other part and its measured gap. Leave the model unchanged.

The first sweep clears. The second reports **Hours · roundel** at **0.07 mm**. The hands have space between them, but less than you requested. If a sweep returns **unresolved**, increase the probe budget before drawing a conclusion.

Call `maccad_motor` with the open document ID, current revision and the fields below. Supply an optional `drive` to test an alternative. Omit `bodyID` for the whole assembly or supply one moving body or follower ID to check that part against every other body. Confirm `sweep.scope` is `assembly` or `body` as intended. The saved drive and preview stay unchanged.

```json
{
  "action": "sweep",
  "minimumMM": 0,
  "probeBudget": 4096
}
```

`minimumMM` defaults to 0 and accepts 0–1,000 mm. `probeBudget` defaults to 4,096 and accepts 1–16,384 pair measurements. Read `sweep.status` before proceeding.

- `clear` covers all intervals of the drive, including hidden bodies. [Running gap rules](assembly-motion.md#check-for-collisions) apply.
- `blocked` reports a measured violation. The first event lies within `interval.startSeconds` and `interval.endSeconds`. The `witness` gives body IDs, fraction, time, distance and overlap. On a saved drive use `action: "show"` with `witness.fraction` to inspect it. If a diagnostic reports incomplete refinement, an earlier violation may involve a different pair.
- `unresolved` gives the remaining interval and diagnostic. Use a larger budget if necessary. Never accept this result as a pass.

On [Pyxis](../Examples/collections/inspection.md#91-pyxis-corner-gauge), include `"bodyID": "d532fb79-59e2-42a2-bcda-0054a95ffd22"` for the orbit pin. A `minimumMM` of 0.10 clears the full turn. At 0.13 the pin enters the forbidden gap near 1.635 seconds. Omitting `bodyID` also tests the intended contact at the wheel support, which blocks the assembly check at the initial pose.

### Check clearance between motor positions

Open [Pyxis Corner Gauge](../Examples/collections/inspection.md#91-pyxis-corner-gauge). Run `maccad_verify_design` with `requirements: "saved"` to check the pin against the stop for a full turn. The 0.10 mm minimum clears. To challenge the mechanism, call `maccad_check_drive` with the document, revision and these fields.

```json
{
  "bodyIDs": ["d532fb79-59e2-42a2-bcda-0054a95ffd22", "b09ec313-e81b-4b6a-a772-fd604308804b"],
  "minimumClearanceMM": 0.13,
  "adaptive": true,
  "samples": 61
}
```

[![Magnified gap between the pin and the corner of the stop](../Examples/screenshots/91-pyxis-clearance.webp)](../Examples/screenshots/91-pyxis-clearance.webp)

Nine evenly spaced measurements miss the close pass. The adaptive check finds a 0.12532 mm gap at 98.4375°. Replay the returned `inspection` in `maccad_inspect_clearance` with `detailWidthMM: 1` to see it. The minimum sampled gap is a measurement at a particular position. The actual minimum can be smaller.

Adaptive mode treats `samples` as a budget of 2–61 measurements, including both ends. MacCad bounds how far any point on each body can travel, accounting for rotation, translation, orbit and repeating tracks. It divides intervals whose endpoint gaps and travel bounds leave room for a violation. Read `driveStatus` and `passed` together.

| Result | Meaning |
| --- | --- |
| `clear` | Every interval of this pair meets the limits within the model’s geometric precision. |
| `violation` | At least one measured position has contact, overlap or an out-of-range gap. |
| `unresolved` | Measured positions pass but travel in one or more intervals remains uncertain. Retry `firstUnresolved` with its start and end fractions or increase the budget. |

Only `clear` passes an adaptive `drive` requirement in design checks, studies and plan approval. A true `samplesPassed` alone is insufficient. The 64-position requirement budget counts the requested maximum, including tolerance corners. Whole-assembly motor checks remain sampled.

An adaptive result can include `fixedSeparation`. Its `minimumMM` is the separation of the two solid bounds along the reported world axis. Neither stage changes its coordinates along that axis. Rotation and a planet’s orbit preserve their axial coordinates. A translating rack preserves its two transverse coordinates. This gives a lower limit over the whole drive, even when the motor makes many turns. A maximum clearance still needs an independent bound.

Open [Hyperion](../Examples/collections/gears.md#229-hyperion-planetary-drive) and pass the `drive` fields from `maccad_get_requirements` to `maccad_check_drive` with the document and revision. The first planet stays at least **4 mm** above the back plate. The saved **3.9 mm** check clears in two measurements. Set `minimumClearanceMM` to **4.1** to see a violation.

For [Achernar’s running journal](assembly-motion.md#check-a-spindle-journal-through-two-turns), use the saved `drive` fields with `maccad_check_drive`. The `axialSymmetry` result identifies the body and axis that keep the gap constant. For pure rotation around one fixed axis, either body can supply that symmetry. Both gap limits then hold over the turn. An offset pivot, orbit or sliding stage can invalidate this shortcut. Try `variation: [{"name":"journal","value":40.04}]` to see the lower limit fail without changing the document.

#### Check an eccentric shaft

On a disposable copy of Achernar, read the drive with `maccad_motor` using `action: "status"`. Keep its body IDs and followers. Set the first stage’s `pivot` to `[0,0.005,0]` and the drive’s `turns` to **32**. Save the drive on that copy with `action: "save"` and the current revision. Use the returned revision for the next check.

Call `maccad_check_drive` with the saved running-journal rule. For a turned part rotating about a displaced parallel axis against one stationary part, `eccentricity.offsetMM` gives the center offset. The gap can change by no more than the diameter of the center’s circular path, **0.010 mm** here. The measured gap at 180° is **0.020 mm**. Both the 0.015 mm minimum and the 0.045 mm maximum hold throughout the run.

Try a Y offset of **0.010 mm** instead. Nine evenly spaced positions across 32 turns repeat the starting pose. With `adaptive: true` and at least three measurements, MacCad visits the first opposite position on a full turn. It finds a **0.010 mm** gap at input 180°, just 1/64 of the way through. Pass the returned `inspection` to `maccad_inspect_clearance` with `detailWidthMM: 0.18` to enlarge the gap. The opposite position is a measurement. The continuous bound determines whether the rest of the path is clear.

### Export a drive clearance PDF

Use `maccad_export_drive_pdf` with the pair and limits from `maccad_check_drive`, the document, revision and an absolute local `.pdf` path. A saved check exposes those fields in its `drive` object via `maccad_get_requirements`. Add a descriptive `title`. Pass `overwrite: true` only when replacing an existing file.

The exporter defaults to adaptive checking. With `adaptive: false`, a run with passing measurements is labeled **Samples only**. Read `driveStatus`, `limitingSample`, `sampleCount`, `unresolvedCount` and `sectionIncluded` in the receipt. A file can document a violation. Export success alone says nothing about fit.

For the [Achernar report](../Examples/drawings/225-achernar-clearance.pdf), use its saved running-journal check. To compare a proposed bore, include `variation: [{"name":"bore","value":40.10}]` and choose a second filename. A ready `planId` or a measured `studyID` with `index` and optional `cornerIndex` can supply the geometry instead. See [the printed sheet](assembly-motion.md#export-a-drive-clearance-pdf) for the legend.

### Choose a tooth thickness that survives variation

Alrescha’s `pinion_trim` controls the total pitch-circle thickness removed from each tooth on the output pinion. Try a different specification with the [trim requirement](../Examples/requirements/228-alrescha-trim.json). It checks five positions across one pitch at nominal trim and at both ends of a **±0.005 mm** tolerance. The allowed gap is **0.065–0.075 mm**.

1. Call `maccad_design_study` with `axes: [{"name":"pinion_trim","values":[0.060,0.070,0.075,0.080]}]`, the 24-tooth pinion as the only entry in `bodyIDs`, `objective: "volumeMM3"` and `direction: "maximize"`. Include the file’s `requirements` array. This asks for the most remaining material among the four options.
2. Read `maccad_study_status`. Rows **1** and **2** pass all three sizes. Row **0** is too tight. Row **3** passes at nominal size, but its high corner reaches **0.07518 mm**. To see why, call `maccad_verify_design` on row **3** with the same requirements and `includeFailureImage: true`.
3. Preview row **1** with `maccad_preview_study`. The **0.070 mm** trim leaves about **6,599.51 mm³** in the pinion. Pass the trim requirements to `maccad_apply_plan` and restrict `allowedBodyIDs` to that pinion. The checks run again before the edit applies. Undo to return to the supplied **0.075 mm** setting.

## Find parts in a large assembly

> Open Monarch. Find the three largest spindle-related parts by volume, show their component names and tell me which ones have an assigned density. Leave the lathe unchanged.

Pass `compact: true` to `maccad_open_document` with the absolute path of [204 Monarch Toolroom Lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe). You get a document handle, revision, counts and rebuild warnings. Use the same option with `maccad_list_documents` to find an already open model.

Call `maccad_design_brief` with the returned `id` as `document`.

```json
{"document":"DOCUMENT_ID","query":"spindle","order":"largest","limit":3}
```

Search matches a substring of a body name, component name, generating feature name, their IDs or the appearance preset. Keep the search and order fixed across pages. Send `nextOffset` as `offset` with the same `revision`. The default page holds eight matches and the maximum is 50. Omit `order` to use document order.

- `counts` describes the whole design. `scope` covers all matching assembled bodies, including hidden ones unless you set `visibleOnly: true`. No matches means no scope.
- Bounds use assembled millimeters. Summed volumes count overlaps twice. Mass in grams requires saved densities for every match. Inspect `rebuildIssues` before relying on totals.
- Pass an item’s `id` to [check clearances](#check-clearances-between-groups) or [trace dependencies](#trace-dependencies). Use `maccad_get_model` for the complete native manifest.

### Check fit and drawing impact before applying a plan

Open a disposable copy of [Atlas Bearing Cartridge](../Examples/collections/hardware.md#236-atlas-bearing-cartridge) and save an assembly drawing. Call `maccad_design_brief` with the current `revision`, `diagnostics: true` and `minimumWallMM: 0.1`. The report should show two checked journals. Read the first sketch with `maccad_get_model` and locate its 20 mm radius constraint. Preview a change to 17.5 mm with `maccad_edit_sketch_geometry`. Send the ready `planId` with the same brief request. The unchanged design is the reference for a plan. Without a plan MacCad compares against the last available undo entry.

Look for two `journal` findings, both listing **6207** as a nominal bore match. The housing size, bearing type and load capacity need separate review. `drawingReview` identifies associated layouts to revisit. Cancel the plan and repeat the original brief to confirm the journals fit again.

To try a repair on the disposable copy, apply the 35 mm change and read a fresh brief with diagnostics. The `journals` array identifies the measured components, shafts and diameters. For a directly editable journal, pass one entry’s `journalEdits[].steps` to `maccad_preview_plan` at that entry’s revision. Review the ready plan using another brief. Atlas returns 40, 39.98 and 39.96 mm trials. All three bring both seats within the default nominal range. Use `maccad_verify_design` for saved checks when present and verify the engineering fit separately. Cancel each trial before starting another. A pending preview never offers nested edits.

The screen covers all bodies even when the brief is filtered. It uses the dimensions of fitted parts, unmodified extrusion stock and shells, plus coaxial journals through recognized catalog parts at the bore midpoint. Keep the catalog body names intact. Defaults are 1 mm for `minimumWallMM` and 0.05 mm for `nominalToleranceMM` on diameter. Use saved requirements for precise acceptance limits and interference checks for the rest of the assembly.

## Pick a face from a picture

Open [Denebola](../Examples/collections/gears.md#213-denebola-spoked-drive). Ask your MCP client to “show the drive from above, identify the input pinion, measure the top face of the brass hub, and select the edge at the output bore.”

1. Call `maccad_visual_pick` with the document, current revision and `orientation: "Top"`. The response contains a 1280 × 720 Studio PNG and a `frameID`. Omit orientation to use the current camera direction. Both options fit the assembled model in orthographic projection. Supply `bodyIDs` to show just those parts, including hidden ones.
2. Call the same tool with the returned token and the following points. Coordinates are fractions of the **original image** from its top-left corner. The extra legend in the response is outside the image used for picking.

```json
{
  "document": "<document>", "revision": 4, "frameID": "<frame>",
  "points": [
    {"x": 0.19, "y": 0.50, "kind": "body"},
    {"x": 0.50, "y": 0.50, "kind": "face"},
    {"x": 0.80, "y": 0.46, "kind": "edge"}
  ]
}
```

[![Denebola with a numbered pin on the steel input pinion, a brass hub face and the cobalt wheel’s bore edge](../Examples/screenshots/213-denebola-picks.webp)](../Examples/screenshots/213-denebola-picks.webp)

3. Inspect `picks` in request order. Pass the second pick’s `selection.body` and `selection.reference` to `maccad_measure` with `kind: "area"`. The face measures about **293.926 mm²**. To highlight the third pick, send its `selection` fields and document handle to `maccad_select`. The visual picker itself leaves the live camera and selection unchanged.

Send one to eight points. Faces are the default. Edges and vertices snap within eight pixels of the original image. A miss returns `hit: false`. A face without a reusable reference has a body ID and a reason, with no `selection`. When present, `meshPointMM` is an approximate point on the display mesh. Use the returned reference with the measurement tools for precise values.

You can reuse the same frame after rotating the view. A new capture in that document replaces it. Capture again after an edit or reopen. Set `includeImage: false` with points for a data-only response.

### Identify three faces on Breguet

Recall **Chapter** on [Breguet](#photograph-and-test-breguet), then capture a fresh `maccad_visual_pick` frame without an orientation override. Use the frame’s own coordinates. The picker fits the entire clock, so the live preview may have a different crop. Send the following `points` with the document, revision and returned `frameID`.

```json
[{"x":0.5,"y":0.12},{"x":0.3525,"y":0.52},{"x":0.6025,"y":0.5267}]
```

![MacCad identifies the gold Sun, a column and the ivory chapter ring among 955 bodies](screenshots/breguet-visual-pick.png)

Compare the numbered pins with the intended parts before proposing an edit. Ask for the material of pin 3. The result identifies **Chapter ring 5** and its **Ceramic Ivory** finish.

## Look through an assembly

> Point at the hollow spindle. What is under the housing, and how thick are the walls on each side of the bore?

On [199 Riverton](../Examples/collections/machine-tools.md#199-riverton-lathe-spindle), capture a [visual pick](#pick-a-face-from-a-picture) with `orientation: "Top"`. Use the full model in its original configuration. Send this to `maccad_probe_stack` in the `inspect`, `studies` or `studio` catalog.

```json
{
  "document": "<document>",
  "revision": 1,
  "frameID": "<frame>",
  "x": 0.46,
  "y": 0.50
}
```

[![Riverton spindle with a line through both walls, the oil thrower and the jacket](../Examples/screenshots/199-riverton-probe.webp)](../Examples/screenshots/199-riverton-probe.webp)

Use the actual document revision. The line crosses **11 mm** of spindle, a **36 mm** bore and the opposite **11 mm** wall. Two **0.05 mm** gaps separate the oil thrower from the spindle. Change `y` to **0.48**. The line now cuts a shorter chord of about **34.77 mm** through the same bore.

- Read `layers` in order from the camera. Each span has the body ID, name, distances from the probe start and two world XYZ points. A hollow part can appear more than once. Equal colors identify the same body on small stacks. The chart lists up to 11 intervals. Use the data for longer stacks.
- `materialMM` counts filled length once, even where bodies overlap. `overlapMM` measures length shared by at least two solids. `internalGaps` omits empty space before the first and after the last layer. For a full clearance or overlap check, use `maccad_check_clearances` on the pair.
- To repeat a measurement on another design, replace the frame and pixel with the returned `fromMM`, `toMM` and `bodyIDs`. Add a ready `planId`, a study row or a [variation](#replay-a-failed-clearance-check). A world segment alone checks visible bodies. Supplying explicit IDs includes hidden parts.
- The kernel intersects the line with the assembled solids. A segment can begin or end in material. Move the probe slightly if it runs along a boundary. Use `includeImage: false` for measurements only.

For a precise world probe on [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle), select **Bronze liner** and **Spindle journal** with `bodyIDs`. Probe from `[0, 0, 31]` to `[0, 0, -31]`. The gaps are **0.030, 22 and 0.030 mm**. Add `"variation": [{"name": "bore", "value": 40.08}]`. The outer gaps grow to **0.040 mm** while the 22 mm passage stays unchanged.

### Preserve a passage through an edit

> Change the liner, keep the spindle axis clear and reject any change that shifts a measured surface by more than 0.005 mm.

Open [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle). Send the [two line checks](../Examples/requirements/225-achernar-stack.json) to `maccad_verify_design` with the document and revision. The first checks that the entire line down the spindle axis is empty. The second checks the radial entry and exit of each wall, including both sides of the hollow journal.

1. Preview a `bore` of **40.08 mm**. Verify the ready `planId` with the same requirements and `includeFailureImage: true`. The axis remains clear. Each inside surface of the liner moves **0.010 mm**. The arrow marks a largest shift.
2. Try applying with those requirements. The failed check blocks the change. Cancel the plan and try **40.07 mm**. The surfaces move **0.005 mm**, right at the limit.
3. For an automatic choice, run `maccad_design_study` on the original with the same requirements, `axes: [{"name":"bore","values":[40.06,40.07,40.08]}]`, `objective: "volumeMM3"`, `direction: "minimize"` and the journal and liner IDs in `bodyIDs`. Only rows **1 and 0** qualify, in that order.

[![A probe through the liner and spindle with the shifted boundary marked in red](../Examples/screenshots/225-achernar-stack.webp)](../Examples/screenshots/225-achernar-stack.webp)

**Capture a check.** Add `toleranceMM` to a pixel or world probe. Save its returned `requirement` under a distinct name. For a clear passage, probe the empty line with `toleranceMM: 0` and confirm `expected` is empty. This checks the line alone. A larger object can still hit the walls.

**Choose the scope.** A world probe with `allBodies: true` includes hidden solids. A saved stack without `bodyIDs` checks every assembled body, including new ones. With `bodyIDs`, only those bodies count. Keep the same order of crossings along the line and stay within tolerance at every entry and exit. Boundary comparisons allow 0.0000001 mm for numerical precision.

**Replay a failure.** Pass the saved `stack` fields or `failureImage.stackInspection` to `maccad_probe_stack` with the same source. Read `comparison` for the largest shift and `problems` for changes to the number or order of spans. To test manufacturing limits, add `deviations` alongside `stack` for one to four inputs. Keep the combined number of probes across rows and corners at or below 32.

### Check a passage diameter

Ask your client to “check whether a 19 mm round-ended gauge fits through Achernar, then try 20 mm and show me what stops it.” Open [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle) and send these fields with the document and revision to `maccad_probe_stack`.

```json
{"fromMM":[-55,0,0],"toMM":[82,0,0],"allBodies":true,"diameterMM":19}
```

The **19.4 mm** lapped bore leaves **0.2 mm** per side. At **20 mm** the gauge is **0.3 mm** too large per side. Move both Y coordinates to **0.3 mm** and the largest diameter on that shifted line drops to **18.8 mm**.

[![A 20 mm gauge falls short by 0.3 mm per side at the lapped bore](../Examples/screenshots/225-achernar-passage.webp)](../Examples/screenshots/225-achernar-passage.webp)

- With `diameterMM`, the tool measures the shortest distance from the finite segment to the selected solids. It returns `passage` in place of layer counts. The ends are hemispheres centered on the two points. Allow room for them beyond the endpoints.
- Read `limitingDiameterMM`, `radialMarginMM` and the pair `axisPointMM` and `bodyPointMM` for one limiting location. Both `clear` and `touching` pass within 0.0000001 mm radial precision. `tooNarrow` and `blocked` fail. For **0.1 mm** running clearance per side on a 19 mm part, check **19.2 mm**. This checks geometry along the specified segment only.
- Reuse the [returned requirement](../Examples/requirements/225-achernar-passage.json) in `maccad_verify_design`, `maccad_design_study` or `maccad_apply_plan`. Keep `expected` empty and `toleranceMM` at zero. To test a size range, put `deviations` alongside `stack`.

### Find a better axis

> The 19 mm gauge misses the center. Find a parallel path within 1 mm and save the selected line as a requirement.

Send the following fields to `maccad_probe_stack` on [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle). The original line admits only **18.4 mm**.

```json
{"fromMM":[-55,0.3,-0.4],"toMM":[82,0.3,-0.4],"allBodies":true,"diameterMM":19,"searchRadiusMM":1}
```

MacCad moves both ends by **[0, −0.3, 0.4] mm**, recovering **19.4 mm**. Reduce `searchRadiusMM` to **0.2**. The best path now admits **18.8 mm** and the gauge fails. The model stays unchanged.

[![The selected path gains one millimeter of available diameter from a half-millimeter shift](../Examples/screenshots/225-achernar-alignment.webp)](../Examples/screenshots/225-achernar-alignment.webp)

- Search keeps the direction and length fixed. Each measured point on a solid limits the available radius everywhere in the perpendicular search disk. MacCad uses these points to choose up to 24 probes. It checks each proposed line against the solids.
- Compare `alignment.initialPassage` with `passage`. Read `alignment.offsetMM` for the XYZ correction. If `alignment.converged` is true, the best measured diameter is within **0.001 mm** of `alignment.diameterUpperBoundMM`. Otherwise the measured path still has a fit result, but another path may be better.
- The returned `requirement` checks the selected coordinates on later revisions. The verifier keeps that position fixed. To search again, use the original coordinates from `alignment.originalFromMM` and `alignment.originalToMM` with `diameterMM` and `searchRadiusMM` on a new probe.

## Find the dimension that controls a gap

> Find which dimension sets the first roller’s clearance on Spica. Bring the gap to 0.075 mm without changing the shaft fit. Show me both measurements and wait before applying.

Open a copy of [210 Spica Bearing Showcase](../Examples/collections/hardware.md#210-spica-bearing-showcase). Use `maccad_design_brief` to find **Roller**, **Inner race** and **Stepped shaft**. Match the exact roller name because the bearing contains several.

1. Send these arguments to `maccad_probe_drivers`. Use the current revision and substitute the first two body IDs.

```json
{
  "document": "<document>", "revision": 12, "objective": "gapMM",
  "bodyIDs": ["<roller>", "<race>"], "clearancePair": ["<roller>", "<race>"],
  "stepMM": 0.01
}
```

2. Poll `maccad_study_status` with the document, returned `studyID` and `includeRows: false`. At completion, inspect `baseline` and `effects`. Spica has nine unlocked independent lengths. The 18 samples move each one down and up by 0.01 mm while keeping the other drivers fixed. **running_gap** takes the gap from **0.060 mm** to **0.050 and 0.070 mm**. Repeat with the shaft and inner race. **seat_clearance** controls their **0.040 mm** gap.
3. Using the roller and race again, replace `stepMM` with `"parameter":"running_gap", "lower":0.05, "upper":0.1, "target":0.075, "tolerance":0.00001` and call `maccad_goal_seek`. Poll the new study and preview the first ranked row with `maccad_preview_study`.
4. Wait for the plan to be ready, then use its `planId` with [clearance inspection](#see-a-measured-gap-in-section) on each pair. Expect **0.075 mm** on the roller and **0.040 mm** on the shaft. [Review the affected bodies](#review-a-proposal-and-limit-its-scope) before applying. One dimension changes many components. Cancel the plan to leave the example unchanged.

For selected drivers, replace `stepMM` with `"probes":[{"name":"running_gap","step":0.01},{"name":"coverage","step":5}]`. Supply 1–16 distinct unlocked independent parameters with positive steps in mm, degrees or unitless numbers. Automatic probing skips non-length, locked and formula-linked inputs.

Effects are sorted by the largest absolute measured change at the chosen steps. `slope` is the signed output difference divided by the input span. Read both changes because they can have the same sign. Incomplete pairs have no slope. Request status again with rows included to inspect the failed indices. Probe results describe a local sample. A tiny or zero change does not establish independence over a wider range. Only a subsequent design study or goal seek can propose an edit.

## Reuse design requirements

> Check the bearing against the same requirements before and after the proposed change. Show me every failed check. Only apply the change if both fits pass.

Use the [Spica requirements file](../Examples/requirements/210-spica.json) on a copy of [Spica](../Examples/collections/hardware.md#210-spica-bearing-showcase). Have the client read the JSON and send its `requirements` array with each call. The IDs refer to the bodies in this model.

1. Call `maccad_verify_design` with `document`, `revision` and `requirements`. The initial **0.060 mm** roller clearance fails. The shaft seat passes at **0.040 mm**. Inspect `failed` for names and `results` for measurements, tolerance cases and errors.
2. [Solve for 0.075 mm](#find-the-dimension-that-controls-a-gap). Repeat the verification with the winning `studyID` and `index`, then replace both fields with the ready `planId`. The roller now measures **0.071 and 0.079 mm** at the two specified limits. Both fall inside **0.070–0.080 mm**. The shaft fit stays unchanged.
3. Send `document`, `planId` and the same `requirements` to `maccad_apply_plan`. MacCad reruns the checks against the preview. The first failure blocks application and identifies the requirement. The plan stays available for inspection. Save the successful edit, reopen the copy and run step 1 again with its new document handle and revision.

Keep the JSON with the project. The model does not store these checks or enforce them on edits that omit `requirements`. Supply 1–16 uniquely named checks. Choose a [line to preserve](#preserve-a-passage-through-an-edit), a [space to stay inside](#reserve-space-for-moving-parts), a [travel range](#require-a-clear-motion-path) or the [same limits as a design check](#require-a-design-check-before-applying-edits), with its own body IDs, clearance pair and optional deviations. Budget up to 32 tolerance corners total. Missed measurements fail the affected entry. Use explicit `bodyIDs` for a fixed measurement group across visibility changes.

### Carry design checks with the model

> Open Janus and tell me what the designer wanted to protect. Run the saved checks, then compare key widths of 14.3 and 14.4 mm. Apply only a width that passes at both tolerance limits.

[Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) carries a copy of its [withdrawal check](../Examples/requirements/230-janus.json). [Review the results in Model → Design Checks](assembly-motion.md#review-design-checks) or use a fresh MCP session. Look at `savedRequirementCount` in `maccad_design_brief` and read `maccad_get_requirements` with the document handle. The returned fields describe the model. Only the checks you request will run.

1. Send `"requirements":"saved"` with the document and revision to `maccad_verify_design`. You can also verify a ready plan or a study row.
2. Use the same field in [a key width study](#keep-a-part-removable-after-an-edit) to exclude the 14.4 mm option. Preview the winning row. Include `"requirements":"saved"` on `maccad_apply_plan` to check the candidate again just before committing the edit.
3. To store your own checks, call `maccad_set_requirements` with the current revision, `action: "replace"` and a complete `requirements` list. Check `passed` and `failed`. A valid requirement may describe an unmet target. Replacement and clearing each support Undo. Use `action: "clear"` without a list to remove the set.
4. Use `maccad_save_document` to write the edited document. Reopen it and read back the checks. A named tolerance follows a renamed parameter. Deleting the parameter breaks the reference even if another parameter takes its name. Replace or clear stale checks explicitly.

MacCad 0.11.0 stores up to 16 named checks within 64 KiB. Earlier apps can reject a document containing this new field. Use a copy for older releases. Passing an explicit list uses that list for one call and leaves stored checks intact. The interactive workspace monitors saved checks after edits unless paused. The headless server runs them on request. Use the saved checks explicitly on apply to enforce them.

To run the checks from Terminal, omit the second file argument. [More verifier options](#run-saved-checks-from-terminal)

```sh
python3 Scripts/verify-design.py --app /Applications/MacCad.app "Examples/230 Janus Captive Slide.maccad"
```

### Find the smallest permitted repair

> The cross key fits, but the slide can get trapped. Reduce only the key width in 0.1 mm steps. Keep the widest key that passes all saved checks. Show me what would change before applying it.

On a **copy** of [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide), set `key_width` to **14.4 mm**. The nominal key comes out. At the high limit of **14.55 mm** it catches the guide lips. Run `maccad_verify_design` with `requirements: "saved"` and `includeFailureImage: true` to [locate the obstruction](#find-where-a-pull-stops).

Send the current document and revision to `maccad_repair_design` with these fields.

```json
{
  "requirements": "saved",
  "drivers": [
    {"name": "key_width", "step": 0.1, "decrease": 3, "increase": 0}
  ]
}
```

1. Poll `maccad_study_status` with the returned `studyID`. Row 0 is the unchanged design. Row 1 reduces the key to **14.3 mm** and passes at **14.15**, **14.3** and **14.45 mm**. Inspect `edits` and `rankedIndices` even when requesting a compact report with `includeRows: false`.
2. [Compare the results offline](../Examples/studies/230-janus.html) or send `indices: [1]` to `maccad_render_study`. The baseline is included automatically. Use `maccad_material_difference` on **Cross key** to isolate the removed strips.
3. Send `index: 1` to `maccad_preview_study`. Wait for a ready plan. Check `maccad_review_changes`, then apply with `requirements: "saved"` and just the key’s ID in `allowedBodyIDs`. Undo restores the 14.4 mm input. The search itself leaves the model unchanged.

Use one to three unlocked, independent parameters. Set each positive step in millimeters, degrees or unitless numbers. Each direction allows 0–16 increments and defaults to one. MacCad tries the fewest total increments first. Ties favor fewer edited parameters, then larger changes to earlier drivers, then decreases. Set each step to the increment that matters in your shop.

For up to three passing edits, add `"maxSolutions": 3` to the request above. Janus returns 14.3, 14.2 and 14.1 mm. Each entry in `solutions` contains its own `index` and `edits`. Send the returned indices to `maccad_render_study` to see them alongside the original. Select any passing index for preview.

Reaching the requested number of solutions (default one) gives `verifiedEdit`. If the current model passes, expect `alreadyPasses` with no proposed edit. `trialLimit` leaves combinations untested. `exhausted` means the search ran out of combinations. Both limits can leave a shorter list of valid solutions. Check `failedIndices` for rebuild errors and each row for check errors before drawing conclusions. This search covers the permitted increments only. A failed evaluation cannot certify a fit.

`maxTrials` includes the baseline and defaults to 16 (range 2–32). The study budgets can lower it. Janus uses three removal checks per row. The budget of eight assembly or removal checks per requested solution allows two rows by default and eight with three solutions. The same tool accepts an explicit [requirements list](#reuse-design-requirements) instead of `"saved"`.

### Repair a fit while protecting one component

> The bronze liner is finished. Give the spindle 0.040 mm nominal radial clearance, within 0.001 mm. Try a 0.02 mm change to either diameter. Only the spindle journal may be machined.

Open [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle) and pass the [repair request](../Examples/limits/225-achernar-repair.json) to `maccad_repair_design` with the document and revision. [Open the offline comparison](../Examples/studies/225-achernar-repair.html) to inspect the same results.

| Row | Bore | Journal | Radial gap | Result |
| --- | ---: | ---: | ---: | --- |
| 0 | 40.06 mm | 40 mm | 0.030 mm | Too tight for this exercise |
| 1 | 40.08 mm | 40 mm | 0.040 mm | Removes 105.74 mm³ from the protected liner |
| 2 | 40.06 mm | 39.98 mm | 0.040 mm | Removes 131.91 mm³ from the journal only |

Inspect row 1 in `maccad_study_status`. Its gap check passes, but `withinBodyScope` and `withinMaterialLimits` are both false. Row 2 is the first permitted repair. Preview that row and inspect `materialChecks`. To accept the edit, repeat the request’s `allowedBodyIDs`, `materialLimits` and `requirements` on `maccad_apply_plan`. Omit `drivers` on apply.

Both repair searches and `maccad_design_study` recheck [body scope](#review-a-proposal-and-limit-its-scope) and [material limits](#restrict-cuts-to-permitted-zones) on the nominal preview. Up to 32 body comparisons are available across the rows. The example targets nominal clearance. Use a separate [manufacturing limits check](#test-manufacturing-limits-on-the-assembled-model) for dimensional variation.

### Measure the space a mechanism needs

> Follow the Saros crank through a half turn and allow 3 mm on each side. Show me where the handle goes beyond its end positions.

Open [215 Saros Crank](../Examples/collections/clocks.md#215-saros-crank) and find **Crank swing** with `maccad_list_motions`. Pass the document and revision to `maccad_motion_envelope` with these fields.

```json
{
  "motionID": "<Crank swing ID>",
  "unit": "rad",
  "start": -1.5707963267948966,
  "target": 1.5707963267948966,
  "clearanceMM": 3,
  "projection": "xy"
}
```

[![Saros crank and its projected half turn](../Examples/screenshots/215-saros-envelope.webp)](../Examples/screenshots/215-saros-envelope.webp)

Compare the Y spans in `endpoints.sizeMM` (**54.93 mm**) and `sweptBounds.sizeMM` (**73.29 mm**). The end positions miss over 18 mm of travel. The rectangular `guardInterior` adds the requested clearance on each side. Its inside spans are about **91.70 × 79.29 × 26.80 mm**. Use the full-precision `minimumMM`, `maximumMM`, `centerMM` and `sizeMM` arrays in world X, Y, Z order for construction.

- The map shows the selected model pose in Studio and a sequence of projected positions. Teal marks the start, amber the end, and the dashed box the guard interior. Choose `xy`, `xz` or `yz`, or omit `projection` for the largest projected box. Set `includeImage: false` for numbers only.
- All followers of the selected axis count, including hidden bodies. To isolate one part, pass its ID in `bodyIDs`. Use `axis` for a secondary coordinate. Omit `start` to begin at the saved position. You can also inspect a ready plan, a study row or a [temporary variation](#replay-a-failed-clearance-check).
- Straight slides need only the two end positions. Rotation uses solid bounds at 64 intervals by default and includes a curvature allowance between samples. Read `members[].curvatureAllowanceMM` for the extra distance on each side. Use 1–128 `intervals` to trade precision for speed. For multiple turns, the first and last revolutions bound intermediate rotations and linear advance. At most 4,096 rotated bounds can be evaluated per call.
- The envelope describes a single requested stroke with the other coordinates fixed. It includes positions past a collision. Use [a separate travel check](#check-assembly-travel) and check proposed walls against stationary parts.

For a complete turn, use `start: -3.141592653589793` and `target: 3.141592653589793`. The five moving bodies need **97.68 × 97.68 × 26.80 mm** with the 3 mm margin. [227 Saros Gallery](../Examples/collections/clocks.md#227-saros-gallery) rounds this up to a **98 mm** square opening between Z = 47 and 74 mm.

[![Saros Gallery and the full crank path inside the proposed frame](../Examples/screenshots/227-saros-motion.webp)](../Examples/screenshots/227-saros-motion.webp)

Open a copy of **227**. Pass the [two rail checks](../Examples/requirements/227-saros.json) to `maccad_verify_design` with the document and revision. Both pass. Preview changing `clear_opening` to **96 mm** with `maccad_edit_parameter`. Repeat the checks with the ready `planId`, `includeFailureImage: true` and `includeSamples: false`. At 148°, the handle comes within **2.757 mm** of the upper rail. The lower rail check is unresolved. Passing the same `requirements` to `maccad_apply_plan` blocks the edit. Cancel the plan to keep the original.

Try [Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank) with **Crank throw**, `unit: "mm"`, `start: -14`, `target: 14` and the same clearance. Its eight moving bodies need an interior **58 × 30 × 60.5 mm**.

### Reserve space for moving parts

> The grip has to stay inside the access window, with 3 mm to spare at every position. Show which part breaks that rule and exclude the design from the shortlist.

Open a copy of [224 Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank). The [saved requirement](../Examples/requirements/224-mirzam.json) selects the free sleeve and both cuffs. The shaft and stop screw extend through the window, so checking the entire assembly would answer a different question.

1. Send `requirements` to `maccad_verify_design` on the original document. The top cuff leaves **1 mm** beyond the required 3 mm.
2. Run the [four-option study](#run-a-design-study) and preview row **2**. Verify its ready `planId` with the same requirement and `includeFailureImage: true`. The long grip puts the upper cuff **5 mm** beyond the allowed limit. In the map, the solid rectangle marks the window. The dashed rectangle includes the clearance.
3. Pass the requirement to `maccad_apply_plan` to see the refusal. Cancel the plan. Repeat the study with `requirements` in the study request. Only rows **0 and 1** qualify.

[![MacCad shows the upper cuff exceeding the reserved space on the positive Z side](../Examples/screenshots/224-mirzam-limit.webp)](../Examples/screenshots/224-mirzam-limit.webp)

To test a different window, pass the fields inside `envelope` directly to `maccad_motion_envelope` with the document and revision. Set `inside.minimumMM` and `inside.maximumMM` to world XYZ corners. Raise the top Z limit from **66 to 72 mm** to give the long grip the same extra 1 mm. For a known failure, replay `failureImage.envelopeInspection` on the same source.

Read `fit.faceMarginsMM` for all six faces. `slackMM` is the smallest margin after clearance and the curvature allowance. `body` and `limitingFace` identify the limiting bound.

- **contained** passes. The padded path fits.
- **outside** means at least one sampled pose with clearance extends past a face. `sampledSlackMM` gives the worst measured margin.
- **unresolved** means the curvature allowance reaches beyond the box even though the sampled poses fit. Increase `intervals` up to 128 and check again. An unresolved result blocks application.

Use `travel` separately to check physical interference. Both types of motion requirement need explicit `start`, `target` and `unit`. Each can include one or two [toleranced inputs](#check-motion-at-manufacturing-limits). They share the limits of four ranges and eight checks including corners.

### Run a machining cycle

Use `maccad_factory` in the full, `motion`, `turning` or `studies` catalog in 0.43.0 or later. For fit, stock and change reviews in 0.44.0, see [Falco Pro](#review-a-falco-pro-design-change). Open a disposable copy of [353 Vettore](../Examples/collections/factory.md#353-vettore-twin-spindle-turn-mill). Give the client a goal like this.

> Show me the threaded barrel. Compare the programmed cycle with running every step in sequence. Tell me the earliest uncut stock contact. Leave the program unchanged.

Add the document ID and current revision to each call. Times are seconds, dimensions are millimetres and volumes are cubic millimetres.

| Action | Arguments and results |
| --- | --- |
| `inspect` | Pass `detail:true` to read the complete `setup` and scheduled `slots`. Check for `setupError` after removing geometry. Each slot has an index, station, start and end. |
| `study` | Read the process issues, corrections, required signals, probe deviations, tool changes, grip and volume method. Pass an optional draft `setup` for a what-if check. |
| `compare` | Send up to 12 complete programs as `candidates`. Choose `time`, `waste` or `toolChanges` as the goal. The recommended index is zero-based and absent if no option passes. Compare equivalent results and run collision separately. |
| `contacts` | List contacts at `seconds`. Supply `selected` body IDs to restrict to contacts involving those bodies. Check for an incomplete-search reason. |
| `collision` | Sweep a time range with optional `from` and `to`, or the full program. For exact pairs pass `pairs` with `first` and `second` body IDs. Read `status`, `hit`, `clearThroughSeconds`, `timeToleranceSeconds` and any `reason`. |
| `seek`, `signal` | Move to `seconds`. A missing input stops the clock. Replace external inputs with `signals`, including an empty array to reset. |
| `play`, `pause`, `close` | Play at `speed` from 0.1 to 4, pause in place or leave the preview. Inspect to read time, operations, centers, carriers, slides, signals and current volumes. |
| `export` | Write the current workpiece to an absolute `.stl` path in its stock frame. To replace an existing file, include `overwrite:true`. Use `maccad_export_image` with `subject:"viewport"` for a picture of the complete machine. |
| `save`, `clear` | Close playback first. Save a complete `setup` or remove it. Try `preview:true` before applying and use the resulting revision for subsequent calls. Save the document to persist it. |

**Check the actual machine.** Use `setup.blank.insideDiameter` for a round tube. Supplying an inside diameter at least as large as the outside diameter fails validation. A boring pass needs a suitable coaxial opening through its depth. Run `study` on the saved program and again after removing the pilot in a draft. Look for `pilot` in `study.issues`.

An operation can carry an `interfaces` array. Each row has `kind`, `first` (body ID) and `tolerance` in mm. A `support` or `drive` row takes a `second` body. A `grip` or `seat` row takes an outward world `normal` and positive `engagement` in mm. Use up to 256 rows per setup. For example, copy Vettore's **Sub clamp** and set each grip row's engagement to 6. Check the three failed `study.connections` against the measured 5.5 mm. `compare` ranks this draft behind the saved setup. These endpoint checks run independently of collision allowances.

Set `probe.sensor` to the ID of a flat-faced sensor and `direction` to the home world direction. Keep `start` for the local-ray fallback when detaching the sensor. The body supplies the origin for attached measurements. Read `study.readings` for pass, measured distance and deviation. [Check the pilot fit](digital-factory.md#make-the-argento-shade) with `maccad_measure` using `kind:"clearance"`, `body` and `otherBody`. The [editable shade verification](../Scripts/verify-argento-shade.py) demonstrates parameter edits, interference checks, focus and restoration.

**Carry Vettore's profile into Argento.** In 353, call `maccad_factory` with `action:"inspect", detail:true`. Save the structured result containing `setup` as `vettore.json`. From the repository root, run the following with a fresh output path.

```sh
python3 Scripts/with-maccad-scratch.py python3 -B Scripts/argento_shade.py \
  --inspect vettore.json "Argento study.maccad"
```

Open the new package with `maccad_open_document`. This example generator reads the named cylindrical passes and whole-turn thread of the AS-48 program. The editable revolve represents the thread as rings. Export the stock through `maccad_factory` for the helical mesh. Recheck the pilot, band and shoulder after changing a dimension.

For a concrete comparison, duplicate the returned setup and set every operation’s `parallel` to false in the copy. Send the two setups to `compare` with goal `time`. Vettore takes 38.49 s versus 41.69 s in series. Recall **Tooling** before preview, then send these action fields in order.

```json
{"action":"seek","seconds":20.85}
```

```json
{"action":"collision","from":0,"to":10,"budget":16384}
```

```json
{"action":"close"}
```

The sweep uses the original uncut solids, including hidden bodies. Both contact actions accept a draft setup, `clearanceMM`, `budget` (1–65536) and `allowed` pairs. Omitting `allowed` uses the saved intentional contacts. An empty list checks those pairs too. A cutter touching the billet is an expected first contact. Treat unresolved intervals as unchecked.

When building a setup, give `body` the stock body ID. Use `blank.length` with either `diameter` or both `width` and `depth`. Set the base center in `origin`, local Z in `axis` and local X in `radial`. Each operation has a name, station, duration in `seconds` and optional zero-based Robot Cell `motion`. Fixture slides also use zero-based indices. Cuts use local three-component points. Lathe paths use radius, zero and axial position. See [Program your own part](digital-factory.md#program-your-own-part) for the motion and tool conventions. Pass `resolution` from 12 to 256 sectors to seek, study or compare.

[Run the seven example checks](../Tests/Acceptance/Digital-Factory.md) for a reproducible native MCP exercise.

### Rehearse a robot cell

In MacCad 0.42.0 and later, use the full catalog or the `motion` tool group. In the full catalog, list `maccad_examples` with `action:"list", collection:"robotics"` and open an editable copy with `action:"open", example:346`. For the motion group, open a disposable copy by path. Read the document ID and current revision before calling `maccad_robot_cell`. Every action requires both.

Try this request with [Volta](robot-cell.md).

> Solve for a level gripper over the feed billet at [635, 0, 540] mm. Check how close the links come to the fixed machine boxes over the saved cycle. Compare 5 and 10 mm margins. Export a picture of the transfer at 4.2 seconds and leave the document unchanged.

Use the following arguments with `maccad_robot_cell`, adding `document` and `revision` to each object.

```json
[
  {"action":"inspect","detail":true},
  {"action":"inverse","point":[635,0,540],"orientation":[0,0,0]},
  {"action":"check","samples":128,"clearanceMM":5},
  {"action":"check","samples":128,"clearanceMM":10},
  {"action":"seek","seconds":4.2}
]
```

Read `pose.values` from the solve. The second study reports `firstViolationSeconds`. Inspect the corresponding sample for the joint and obstacle. After seeking, call `maccad_export_image` with the document, `subject:"viewport"`, `resolution:"hd"` and an absolute PNG path. Finish with `action:"close"` on the robot tool.

| Task | Actions and inputs |
| --- | --- |
| Query | `inspect` with `detail:true` returns the editable setup. `forward` accepts joint `values`. `inverse` accepts a `point`, optional fixed XYZ angles in degrees and starting `seed`. `reach` accepts 1–4096 samples. These solves also work with a supplied `arm`. |
| Plan | `plan` to a point or joint values with optional `seed`, `obstacles`, `clearanceMM` and 1–256 samples per segment. Reuse `path.waypoints` as sequence targets if desired. `showPlan` previews a path from the current pose using saved boxes. `scrub` accepts `progress` from 0 to 1. `playPath` animates it. |
| Operate | `jog` joint values or slide distances. `seek` to seconds in the saved cycle, `play` at 0.1–4× speed, `pause` or `close`. `signal` replaces external `signals` with a list of names. Use an empty list to reset. `display` sets `overlays`, `showReach` and `toolLocked`. |
| Diagnose | `inspect` includes per-link clearances, carriers, workpiece centers, route reports and any waiting signal. `route` checks an independent cable or hose. `check` samples the stored program 2–256 times. Check both `study.waiting` and the first violation before treating a run as complete. The [study limits](robot-cell.md#what-the-study-covers) apply to MCP too. |
| Author | Close the preview. Edit the returned `setup`, then `save` with `preview:true` to validate. Repeat without preview to replace the setup. `clear` removes it. Both operations are undoable. Save the document separately to persist it. |

Use assembly coordinates at zero travel. Each entry of `links` lists the moving body IDs for that joint. A slide's optional `parent` is a zero-based link index. Carrier indices count links first and slides second. Use −1 for ground. Each route needs a carrier per anchor, including clamps. Each step needs all joint `values` and `slides` in setup order. A step can `waitFor` a signal at its start, `emit` one at its end and transfer a zero-based `load` to a `carrier` at completion.

### Require a clear motion path

> Keep the pin at least 0.120 mm from the ground stop over a full turn. Would it also clear 0.130 mm? Show me the closest measured gap without moving the wheel.

Open a copy of [83 Sextans Limit Gauge](../Examples/collections/inspection.md#83-sextans-limit-gauge). Send the [full-turn requirements](../Examples/requirements/83-sextans.json) to `maccad_verify_design` with the current document and revision. The first check should pass. In a second request, change `minimumClearanceMM` to **0.130**.

1. Read `results[0].travel`. The first sampled shortfall is near **122.61°**. The smallest recorded gap below the requested limit is **0.125 mm** at **123.37°**. The first violation and the smallest measured gap can occur at different positions.
2. Copy `smallestSampledShortfall.bodyIDs` and `smallestSampledShortfall.pose` into `maccad_inspect_clearance`. Include the document, revision and the same minimum. Keep any plan or study selection. MacCad solves that position privately and cuts a section through the closest points.
3. Preview **Index wheel** at π radians with `maccad_set_motion`. Add the ready `planId` to your verification. Both checks give the same results because the specified path starts at zero. Use `requirements` on `maccad_apply_plan` to enforce the full path before applying.

[![Sextans at the measured clearance shortfall](../Examples/screenshots/83-sextans-clearance.webp)](../Examples/screenshots/83-sextans-clearance.webp)

A travel entry has its own name and a `travel` object. Set `motionID`, `start`, `target` and `unit` using [the motion’s coordinates](#check-assembly-travel). You can specify a secondary `axis`, minimum clearance and a body for that clearance. Use up to four ranges per request. Only a complete adaptive check with every interval clear passes. The smallest sampled shortfall excludes overlaps and can be absent. It is not a continuous minimum.

### Share a motion study

> Make me a file I can scrub through on the shop floor. Show where the orbit pin first comes too close to the stop, and where the sampled gap is smallest.

Save [the Sextans motion study](../Examples/studies/83-sextans.html) locally and open it in a browser. Choose **Near minimum** and switch between **First violation** and **Smallest gap**. Click a plotted point, use the arrow keys or drag the slider. Each step shows a Studio render of a measured position. The steps are closer together near a possible violation.

[![Sextans gap measurements near 123 degrees](../Examples/screenshots/83-sextans-travel.webp)](../Examples/studies/83-sextans.html)

To make your own with `maccad_export_travel` in the `motion` or `studies` catalog, use the current `document` and `revision`.

1. Copy the fields inside `requirements[0].travel` from [the saved check](../Examples/requirements/83-sextans.json) into the request. Set `minimumClearanceMM` to **0.13**.
2. Add `bodyIDs` for **Orbit pin** and **Ground stop** and an absolute `path` ending in `.html`. Choose the camera before export. Optionally supply a `title` and Studio `preset`. Set `overwrite` to true only to replace an existing file.
3. Repeat with a different path and the ready `planId` for a **5.95 mm** pin, or a `studyID` and `index` from [the pin study](#rank-designs-through-a-full-turn). At **123.37°** the measured gap grows from **0.125** to **0.150 mm**.

The badge and **First violation** cover the assembly travel check, including interference with other bodies. The graph and **Smallest gap** refer to the two selected bodies. At least one must move and the pair must include any specified clearance body. Lines join samples for orientation. They cannot establish the gap between samples. The exported file works offline and stays fixed when the model changes.

### Show the first failed fit

> Check the roller and shaft against the saved limits. If a fit fails, show me the section, the measured gap and the requirement that failed.

Open [Spica](../Examples/collections/hardware.md#210-spica-bearing-showcase) and pass [both bearing checks](../Examples/requirements/210-spica.json) to `maccad_verify_design` with `includeFailureImage: true`. The roller misses the **0.070–0.080 mm** range. The shaft passes. The returned PNG shows the original **0.060 mm** gap.

[![Spica running clearance below the requested minimum](../Examples/screenshots/210-spica-failure.webp)](../Examples/screenshots/210-spica-failure.webp)

MacCad looks for an assembly overlap, a failed stack, a failed envelope or a positive gap outside its limits in requirement order, checking nominal size before its tolerance corners. Read `failureImage.requirement`, optional `failureImage.cornerIndex` and `failureImage.inspection`. For another magnification, send the inspection fields to `maccad_inspect_clearance` with the same source and a new `detailWidthMM`. When there is no suitable gap or the section cannot be rendered, read `imageUnavailable` and the numerical results. A passing design returns no failure image.

For motion checks, set `includeSamples: false` to keep counts, verdicts, the first violation and the tightest sampled shortfall while omitting the arrays of poses and intervals. This changes only the returned detail. The same adaptive checks run. With [Sextans at its diameter limits](#check-motion-at-manufacturing-limits) the first failed fit is corner **1**, at **6.02 mm**.

### Run saved checks from Terminal

Use [verify-design.py](../Scripts/verify-design.py) from the root of the [unzipped repository](https://github.com/dshills/MacCad/releases) with Python 3 and MacCad installed in Applications. It starts the local app with the `inspect` catalog, opens a disposable copy, calls `maccad_verify_design` and removes the copy after the host closes.

```sh
python3 Scripts/verify-design.py --app /Applications/MacCad.app 'Examples/225 Achernar Spindle.maccad' Examples/requirements/225-achernar.json
```

Expect **PASS** with a 0.030 mm nominal gap and four corners between 0.020 and 0.040 mm. For a failing case, run the new roller specification against the original Spica model.

```sh
python3 Scripts/verify-design.py --app /Applications/MacCad.app 'Examples/210 Spica Bearing Showcase.maccad' Examples/requirements/210-spica.json --failure-image Spica.png --json
```

Read `failed` to see **Roller running clearance** and open **Spica.png** to see the section. The shaft still passes. A client can repeat this check on a saved design after solving the fit.

The optional `--failure-image` needs a new PNG path outside any model package. The first failed stack, envelope or measurable gap can produce a PNG. A passing design produces none.

Use `--app /path/to/MacCad.app` for another build. The default is `.build/DerivedData/Build/Products/Debug/MacCad.app`. Exit code **0** means all checks passed, **1** means one or more checks failed, and **2** means the command could not run the checks. With `--json`, read the complete report on standard output and diagnostics on standard error.

## Run a design study

> On a copy of Mirzam, try both grips with both cases. Find the largest material volume that fits a 76.5 mm overall height. Explain every combination you ruled out. Show me the winning geometry before applying it.

Call `maccad_design_study` on [224 Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank). Use the open document handle and revision. Each trial starts from that same revision. The study can run while the client does other work.

```json
{
  "document": "DOCUMENT_ID",
  "revision": 1,
  "axes": [
    {"name": "long_grip", "values": [0, 1]},
    {"name": "shallow_case", "values": [0, 1]}
  ],
  "objective": "volumeMM3",
  "direction": "maximize",
  "constraints": [{"metric": "heightMM", "maximum": 76.5}]
}
```

1. Poll `maccad_study_status` with `document` and `studyID`. Check `state` and `current`. A new run replaces the previous report in that window. To stop a run, call `maccad_cancel_study` with the same IDs.
2. When complete, read `baseline` and `rows`. Values follow the input axis order, with the last axis varying fastest. A rejected row has measurements outside the specified bounds or a clearance conflict. A failed row has a rule, rebuild or measurement error. Only feasible rows appear in `rankedIndices`, best first, with ties in input order.
3. For Mirzam the ranking is **2, 0, 1**. Row 2 uses the long grip and deep case, about **70,774 mm³**. Row 3 fails the rule that excludes the long grip from the shallow case. The case option changes headroom without changing the modeled volume.
4. Send `document`, the original `revision`, `studyID` and `index: 2` to `maccad_preview_study`. Poll `maccad_plan_status` until ready. Check the rebuilt measurements in `results[0].metrics`. Use `maccad_cancel_plan` to discard the preview or `maccad_apply_plan` with its `planId` to keep both changes in one Undo step. The grip is now **22 mm** with **25 mm** headroom. Save separately. Start a fresh study after an edit.

### Choose measurements

- Use one to three independent unlocked parameters and up to 32 combinations. Supply lengths in millimeters, angles in degrees and unitless numbers directly. Vary a driving parameter to preserve formulas linked to it.
- Choose `minimize` (default), `maximize` or `target` with a numeric `target` for the smallest absolute difference. The winner is best among the tested values. A discrete grid does not establish an optimum between samples.
- Use `widthMM`, `depthMM` and `heightMM` for world X, Y and Z spans. `volumeMM3` sums assembled bodies, including any overlap. `massGrams` requires a saved physical density on each measured body. Supply `bodyIDs` for a specific group or leave it out for all visible bodies. Use one inclusive minimum and/or maximum per constrained metric.
- Supply `clearancePair` with two distinct body IDs to measure `gapMM` between those solids at their assembled pose, independently of the measurement group. Contact and overlap disqualify a row. Other pairs and travel paths need [separate checks](#check-clearances-between-groups).

### Optimize hundreds of variations

Open [First Plate](../Examples/01%20First%20Plate.maccad) on a disposable copy. Find the smallest volume that still gives a **6.25 mm** plate. In **Model → Design Checks… → Optimize…** choose `plate_thickness`, bounds **6.25** and **12**, **Volume**, **Minimize** and **256** trials. Use **Preview best** to inspect the result, then cancel or apply it. The panel uses visible geometry and can enforce the model’s saved checks.

Through MCP you can let the search cross the limit and watch the infeasible results get rejected. Call `maccad_design_study` with the document handle, revision and these fields.

```json
{
  "axes": [{"name":"plate_thickness","values":[4,12]}],
  "objective": "volumeMM3",
  "direction": "minimize",
  "constraints": [{"metric":"heightMM","minimum":6.25}],
  "searchTrials": 256
}
```

Poll `maccad_study_status` with the returned `studyID`, document and `includeRows:false`. Wait for `state:"completed"` with `current:true`. Inspect `best.values`, `best.metrics` and `feasibleCount`. Use `offset` and `limit` to page through measured rows. Indices stay zero-based across pages. Send `best.index` as `index` to `maccad_preview_study`. The preview rebuilds and rechecks the winning parameters against the original revision. No candidate edits the model until you apply the plan. Cancel an active search with `maccad_cancel_study`.

With `searchTrials`, each of one to three unlocked inputs takes exactly two increasing bounds. The search evaluates 8–512 points, including all corners. It interleaves a repeatable spread across the ranges with progressively finer samples around the best feasible row. Results describe the tested points only. If no row passes, there is no `best`. The larger search budget accepts up to 512 assembly or removal checks, 512 travel checks, 4,096 drive positions and 2,048 tolerance corners in total. These checks can dominate runtime. Start small. Omit `searchTrials` for the original explicit grid of up to 32 combinations.

## Rank designs through a full turn

> Which of the four pin diameters keeps the most steel and clears the ground stop by at least 0.130 mm all the way around? Show the best passing choice and the next size up.

1. On [Sextans](../Examples/collections/inspection.md#83-sextans-limit-gauge), find **Orbit pin** with `maccad_design_brief`. Load [the full-turn check](../Examples/requirements/83-sextans.json) and increase its minimum to **0.130 mm** for this exercise.
2. Send `maccad_design_study` the following fields plus `document`, `revision` and the edited `requirements` array. The pin’s length is fixed, so maximizing its volume favors larger diameters.

```json
{
  "axes": [{"name": "pin_diameter", "values": [5.9, 5.95, 6, 6.05]}],
  "bodyIDs": ["<orbit-pin-id>"],
  "objective": "volumeMM3",
  "direction": "maximize"
}
```

3. Read `maccad_study_status`. Expect `rankedIndices: [1, 0]`. Row 1 has a **5.95 mm** pin. Both larger pins miss the requirement. Inspect `rows[2].requirements[0].smallestSampledShortfall`.
4. [Inspect the gap](#require-a-clear-motion-path) using the same `pose` and `bodyIDs` from that shortfall on both study rows. Pass the study ID, each index, the 0.130 mm minimum and `detailWidthMM: 0.75` to match the scale. Expect **0.150 mm** on row 1 and **0.125 mm** on row 2 at 123.37°.
5. Preview row 1. The preview rechecks every requirement before it becomes ready. Apply with `allowedBodyIDs` limited to the orbit pin. Undo restores the original **6.00 mm** diameter.

| Original 6.00 mm pin | Selected 5.95 mm pin |
| --- | --- |
| [![Original pin with 0.125 mm clearance](../Examples/screenshots/83-sextans-clearance.webp)](../Examples/screenshots/83-sextans-clearance.webp) | [![Selected pin with 0.150 mm clearance](../Examples/screenshots/83-sextans-ranked.webp)](../Examples/screenshots/83-sextans-ranked.webp) |

Each candidate runs the named checks independently of the objective’s measurement group. Use at most eight motion checks and 32 tolerance corners across the grid. Each requirement has its own dimensions and tolerances. A travel check without deviations tests the candidate’s nominal geometry. To check one of the study’s top-level tolerance corners separately, pass its `cornerIndex` with the study row to `maccad_check_travel`.

### Check motion at manufacturing limits

> Both pin sizes clear in CAD. Which can I turn to ±0.02 mm and still keep 0.130 mm clearance over a full rotation?

Start with the **6.00 mm** pin in Sextans. Run `maccad_verify_design` with [the diameter limit check](../Examples/requirements/83-sextans-limits.json). Its **0.120 mm** requirement passes at nominal size. The **6.02 mm** pin reaches **0.115 mm** at **123.37°**, so the complete check fails. Look at `results[0].nominalPassed` and `results[0].corners[1].travel.smallestSampledShortfall`. The [Terminal command](#run-saved-checks-from-terminal) prints both endpoints and exits with code 1 for this example.

1. Raise the minimum to **0.130 mm** in your request. Repeat the [pin study](#rank-designs-through-a-full-turn) with values **5.95** and **5.98**. Keep `deviations` next to `travel` inside the named requirement.
2. Both nominal pins pass. The 5.95 mm pin clears at **5.93** and **5.97 mm**. The 5.98 mm pin fails at **6.00 mm** with a measured gap of **0.125 mm**. [Open the saved comparison](../Examples/studies/83-sextans-limits.html) and choose **01** to see the failed check.
3. Preview row 0 and pass the same requirements to `maccad_apply_plan`. MacCad blocks the edit if any corner fails to rebuild or any interval remains unresolved. Undo restores the original diameter.

[![Sextans pin sizes compared after checking both endpoints](../Examples/screenshots/83-sextans-limits.webp)](../Examples/studies/83-sextans-limits.html)

Supply one or two unlocked parameters with signed deviations. Each travel requirement runs once at nominal size and at both endpoints or all four endpoint combinations. Two rows with one toleranced input cost six travel checks. Use at most four ranges and eight motion checks per request or study. The 32-corner budget includes these endpoints. These samples do not guarantee clearance at intermediate sizes.

### Replay a failed clearance check

> Show me the gap when the pin is at its upper diameter limit. Compare it with the nominal pin at exactly the same wheel angle. Leave the document unchanged.

1. Run [the diameter limit check](../Examples/requirements/83-sextans-limits.json) on Sextans. Copy all fields of `results[0].corners[1].inspection` into `maccad_inspect_clearance`. Include the same document, revision and any plan or study selection. Set `detailWidthMM` to **0.75** to keep the magnification constant.
2. Inspect the **6.02 mm** pin at **123.37°**. The gap is **0.115 mm**, below the **0.120 mm** limit. Repeat without `variation` to see **0.125 mm** at the original **6.00 mm** diameter.
3. To replay the full turn, combine the original `travel` fields with `inspection.variation` in `maccad_check_travel`. For [an offline report](#share-a-motion-study), use `maccad_export_travel` with the same request plus `inspection.bodyIDs` and a new absolute HTML path.

[![Upper diameter pin at 123.37 degrees, showing the measured clearance](../Examples/screenshots/83-sextans-upper-limit.webp)](../Examples/screenshots/83-sextans-upper-limit.webp)

A variation temporarily sets up to five independent unlocked drivers. Use absolute values, such as `[{"name":"pin_diameter","value":6.02}]`, in millimeters, degrees or unitless numbers. MacCad rebuilds the selected revision, pending plan or measured study row with these values before positioning the assembly. It leaves the document, Undo history and pending proposal alone. For a failing study row, find the replay fields in `rows[i].requirements[j].corners[k].inspection`. A missing measurement or overlap alone cannot supply a positive gap for a magnified section.

## Compare designs in Photo Studio

Try [Denebola](../Examples/collections/gears.md#213-denebola-spoked-drive). Ask your client to “show the original gear train alongside four, eight and ten spokes and rank by least material.” Recall **Open web** with `maccad_saved_view` to set the camera angle.

1. Call `maccad_design_study` with the current document and revision, `objective: "volumeMM3"` and `axes: [{"name":"arms","values":[4,8,10]}]`. Poll `maccad_study_status` until complete.
2. Call `maccad_render_study` with the document, revision, returned `studyID` and `indices: [0,1,2]`. The image arrives as a PNG content block. The structured `panels` array gives the unrounded inputs and measurements in reading order.

[![Native comparison of Denebola’s original six spokes and the four, eight and ten spoke variants](../Examples/screenshots/213-denebola-study.webp)](../Examples/screenshots/213-denebola-study.webp)

The four-spoke variant uses about **2,146 mm³** less material than the six-spoke baseline. The study measures volume. Check strength separately before choosing a production design.

- Choose two to four panels in total. The current design comes first unless you send `includeBaseline: false`. Use distinct zero-based row indices. Rejected or out-of-tolerance rows can be pictured for diagnosis. Failed rebuilds have no image.
- MacCad fits all visible assembled bodies together at one camera angle and scale. A `bodyIDs` measurement scope leaves surrounding parts visible. Set `preset` to `gallery` (default), `showcase`, `precision`, `workshop` or `classic`. The live camera and document stay untouched.
- Use the same tool after [goal seek](#balance-a-mechanism-with-goal-seek) with just the winning index to compare before and after. To make a change, preview the row separately.

## Balance a mechanism with goal seek

Open a fresh copy of [Wasat](../Examples/collections/mechanisms.md#176-wasat-balance-beam). Ask your MCP client to balance **just the two weights** about X = 0. The blue weight stays at −84 mm. The red one is heavier, so it must move closer to the pivot.

1. Find **Left weight** and **Right weight** with `maccad_design_brief`. Use `maccad_set_body` with `body` and `densityKgM3` to assign 2700 to the left weight and 4500 to the right. Pass the current revision each time.
2. Call `maccad_goal_seek` with the latest revision and the two IDs in place of the placeholders.

```json
{
  "document": "<document>", "revision": 13,
  "parameter": "slider", "lower": 40, "upper": 84,
  "bodyIDs": ["<left>", "<right>"],
  "objective": "centerXMM", "target": 0, "tolerance": 0.001
}
```

3. Poll `maccad_study_status` with the document and returned `studyID`. Check for `state: "completed"`, `current: true` and `termination: "converged"`. The baseline is **+21 mm**. In 11 trials the slider reaches **50.3984375 mm**, within 0.002 mm of the theoretical position (84 × 2700 ÷ 4500). The measured center is **−0.000977 mm**.
4. Preview the first ranked index with `maccad_preview_study`, [review and apply the plan](#run-a-design-study), then use `maccad_measure` with `kind: "mass"`, the same `bodyIDs` and `useBodyDensities: true`. Check `centroidMM[0]` against the tolerance. Save the copy and recall **Balance**.

### Choose a target

Both study tools accept the [measurements above](#choose-measurements). With saved densities you can also target the center of mass (`centerXMM`, `centerYMM`, `centerZMM`) and diagonal moments of inertia (`inertiaXXKgM2`, `inertiaYYKgM2`, `inertiaZZKgM2`). Tolerance is an absolute difference in the **output** units.

Use one continuous driver and choose bounds that put the measured outcome on opposite sides of the target. MacCad bisects that interval. It stops on the first measurement within tolerance, a failed trial, a precision limit or the trial budget (`maxTrials` from 2 through 32, default 24, including endpoints). A completed search may have **no winner**. For `unbracketed`, inspect the endpoints and change the range. For `constraintConflict`, inspect the row’s problems. For discrete choices or multiple possible roots, [sample a grid](#run-a-design-study) first.

## Solve for mass and inertia together

> Make the Porrima wheel weigh 1,800 g with an X inertia of 0.011 kg·m². Change only the rim. Show me a before and after, and check the other parts before applying.

Open a copy of [226 Porrima Inertia Wheel](../Examples/collections/hardware.md#226-porrima-inertia-wheel). Recall **Balance** and find **Inertia rim** with `maccad_design_brief`. Measure the **whole visible wheel** by omitting `bodyIDs`. The two inputs control only the brass rim. Send this to `maccad_solve_pair` with the document handle and current revision.

```json
{
  "document": "<document>", "revision": 17,
  "drivers": [
    {"name": "rim_od", "lower": 170, "upper": 210},
    {"name": "rim_width", "lower": 10, "upper": 24}
  ],
  "targets": [
    {"metric": "massGrams", "target": 1800, "tolerance": 0.01},
    {"metric": "inertiaXXKgM2", "target": 0.011, "tolerance": 0.0000001}
  ]
}
```

1. Poll `maccad_study_status`. Wait for `state: "completed"` and `termination: "converged"`. Read the first `rankedIndices` entry. The example converged in 12 trials at approximately **194.8116 mm** diameter and **13.10873 mm** axial width. The heavier, thinner rim puts more of the mass farther from the axis.
2. Call `maccad_render_study` with that index in `indices`. Preview it with `maccad_preview_study`. The plan rebuilds the selected dimensions and checks both goals again.
3. Once the plan is ready, call `maccad_review_changes` with `allowedBodyIDs` containing only the rim ID. Expect one changed body. Use the same list on `maccad_apply_plan` to keep the check in force. Undo restores both original values.
4. Use `maccad_measure` with `kind: "mass"`, the wheel’s visible body IDs and `useBodyDensities: true`. Expect `massKg` near 1.8 and `inertiaDiagonalKgM2[0]` near 0.011. Inertia is measured about the center of mass along the world X axis.

The two unlocked drivers must start within their bounds. The two metrics must be distinct and share a measurement scope. Use positive absolute tolerances in the respective output units. Each row’s `normalizedErrors` contains the signed differences divided by their tolerances in target order. Both magnitudes must be at most 1 and any additional `constraints` must pass.

The solver probes both inputs locally, measures a proposed step and reduces it if the larger normalized error does not improve. The default budget is 24 rebuild trials, adjustable with `maxTrials` from 3 through 32. This local search can miss solutions elsewhere.

| Termination | What to do |
| --- | --- |
| `alreadySatisfied` | The current model meets both targets. No edit is needed. |
| `singular` | The two drivers do not give independent control near this point. [Probe other dimensions](#find-the-dimension-that-controls-a-gap). |
| `invalidTrial`, `constraintConflict` | Inspect the failed rebuild or constraint and adjust the inputs or requirements. |
| `stalled`, `precisionLimit`, `trialLimit` | Check the bounds, starting design and tolerances. Inspect the measured rows before retrying. |

## See what material changed

> Could I machine the proposed rim from the one I have? Show the material I would need to remove and where I would need more stock.

Before applying the [Porrima plan](#solve-for-mass-and-inertia-together), call `maccad_material_difference` with the current document, revision, the ready `planId` and the ID of **Inertia rim** in `body`. Keep **Balance** as the camera.

[![The original and proposed rims above the two removed red rings and the added blue band](../Examples/screenshots/226-porrima-difference.webp)](../Examples/screenshots/226-porrima-difference.webp)

The extra **42,166 mm³** around the circumference extends past the original stock. The existing rim is too small. The two red rings also show **25,227 mm³** removed from the faces. Reporting only the **16,939 mm³** net increase would hide that second operation.

- Use `studyID` and `index` in place of `planId` to inspect a measured trial. Add `cornerIndex` for a measured tolerance case.
- The body must exist in both designs. MacCad intersects the two solids to check the retained volume against both cuts. The result includes volumes in mm³, solid counts and bounds in mm for nonempty changes. Set `includeImage: false` for numbers only. If rendering fails, check `imageUnavailable`.
- The comparison measures occupied space at the assembled positions. Moving a part can produce equal added and removed volumes. For a stock check, align the two versions first. Zero added volume alone does not verify machining access.

## Trade balance against inertia

> Which positions put the weights close to balance while keeping inertia low? Show me the choices where improving one costs something on the other. Leave the beam as it is.

Use [Wasat](../Examples/collections/mechanisms.md#176-wasat-balance-beam) with the two densities from [goal seek](#balance-a-mechanism-with-goal-seek). Recall **Balance**. Pass the current revision and both weight IDs to `maccad_design_study`.

```json
{
  "document": "<document>", "revision": 13,
  "axes": [{"name": "slider", "values": [40, 42, 44, 46, 48, 50.4, 52, 55, 58, 60]}],
  "bodyIDs": ["<left>", "<right>"],
  "objective": "centerXMM", "direction": "target", "target": 0,
  "tradeoff": {"metric": "inertiaZZKgM2", "direction": "minimize"}
}
```

Poll `maccad_study_status` and look for `frontierIndices`. On this grid, positions from **40 to 50.4 mm** form the Pareto frontier. Bringing the red weight inward reduces the pair’s Z inertia about its center of mass but moves that center away from the pivot. At **55 mm**, both balance and inertia are worse than at **50.4 mm**.

Call `maccad_render_study` with the returned study ID, `indices: [0, 3, 5]` and `includeBaseline: false`. The plot shows every feasible sample. The rings identify the pictured rows.

- `rankedIndices` sorts all feasible rows by the primary objective, then the second goal and finally row index. Either goal can minimize, maximize or target a value. The two metrics must be different. Target plots show absolute error. The measurements in each row keep their original signs.
- `frontierIndices` keeps the rows for which no other feasible sample does as well on both goals and strictly better on at least one. Equal choices stay on the list. Each feasible row’s `dominatedBy` lists the frontier alternatives that beat it.
- Constraints and optional tolerance checks still apply first. The comparison uses nominal values, applies no weights and only covers the sampled designs. Preview any feasible row with `maccad_preview_study`.

## Share an interactive study

Ask your client to “make an offline comparison of the Wasat balance positions, including the original design and one position that loses on both goals.” Finish the [two-goal study](#trade-balance-against-inertia) and call `maccad_export_study` before starting another study or changing the document.

```json
{
  "document": "<document>", "revision": 13, "studyID": "<study>",
  "path": "/absolute/path/Wasat.html", "title": "Wasat · Balance and inertia",
  "indices": [0, 2, 3, 4, 5, 7], "preset": "gallery"
}
```

Open the saved HTML in a browser with JavaScript enabled. Everything runs offline. To try the exported examples, open [Wasat](../Examples/studies/176-wasat.html) or [Achernar](../Examples/studies/225-achernar.html) from your local checkout. On GitHub, download the HTML first.

1. Select **Row 5** for the balanced position. Click **Compare with baseline** and drag the vertical divider to see where the red weight moved. Use the slider below the picture or its arrow keys to step between the included rows.
2. On the plot, select **7**. The picture and measurements follow your selection. The study names the rows that improve on this choice. The numbers refer to the full study, even if the export includes only a subset.
3. Try the [Achernar bore study](#choose-a-bore-that-passes-at-the-limits) with indices `[0, 1, 2, 3, 4]`. Choose row 4 and inspect the failed clearance in the table beneath the image.

Choose 1–12 distinct measured rows. MacCad adds the baseline, frames the visible assembly at a common scale and embeds Studio images, input names, body labels and measured results. The file contains no editable solids. To keep an alternative, preview and apply its nominal row in MacCad. Use an absolute local `.html` path and pass `overwrite: true` only when replacing an existing file.

## Require a design check before applying edits

Set a measurable acceptance condition for a plan. Try this on [Wasat](../Examples/collections/mechanisms.md#176-wasat-balance-beam) with the two densities from [goal seek](#balance-a-mechanism-with-goal-seek). Ask the client to keep the two weights under **130 g** and their center within **±0.001 mm** of the pivot.

Call `maccad_preview_plan` with the current document and revision. Supply these `steps`, replacing the body IDs.

```json
[
  {
    "command": "maccad_edit_parameter",
    "arguments": {
      "action": "set", "name": "slider",
      "formula": {"text": "51 mm", "lengthUnit": "mm"}
    }
  },
  {
    "command": "maccad_check_design",
    "arguments": {
      "bodyIDs": ["<left>", "<right>"],
      "constraints": [
        {"metric": "centerXMM", "minimum": -0.001, "maximum": 0.001},
        {"metric": "massGrams", "maximum": 130}
      ]
    }
  }
]
```

Poll `maccad_plan_status`. At **51 mm**, the center misses by **+0.375 mm**. The plan fails at the second step and cannot be applied. The live document stays unchanged. Try **50.4 mm** instead. Inspect the last result for `passed: true` and check `metrics` before applying or canceling.

- A check evaluates the model **at that step**. Place it after every edit it should cover. Use aliases such as `$plate.bodyID` for bodies created earlier in the same plan. To allow review of a failing result, explicitly set `requirePass: false`.
- For a standalone report, send `maccad_check_design` the same arguments plus `document` and `revision`. Read `passed` and `metrics.problems`. Use `requirePass: true` to return an error on a missed limit.
- Supply one to six distinct [measurement intervals](#choose-measurements). Bounds are inclusive. Explicit IDs include hidden bodies. Omitting them measures the visible assembly. Supply `clearancePair` for `gapMM`. Contact or overlap always fails that pair. Checks belong to this request and do not persist in the model.

## Test manufacturing limits on the assembled model

Open a copy of [225 Achernar Spindle](../Examples/collections/machine-tools.md#225-achernar-spindle). Ask the client to “check that journal and bore tolerances of ±0.02 mm keep the radial gap between 0.015 and 0.045 mm, then try ±0.01 mm.” These limits are for the exercise.

Use `maccad_design_brief` to find **Spindle journal** and **Bronze liner**. Send their body IDs and the current revision to `maccad_tolerance_study`.

```json
{
  "document": "<document>", "revision": 17,
  "deviations": [
    {"name": "journal", "lower": -0.02, "upper": 0.02},
    {"name": "bore", "lower": -0.02, "upper": 0.02}
  ],
  "objective": "gapMM",
  "bodyIDs": ["<journal>", "<liner>"],
  "clearancePair": ["<journal>", "<liner>"],
  "constraints": [{"metric": "gapMM", "minimum": 0.015, "maximum": 0.045}]
}
```

Poll `maccad_study_status` with the document and returned `studyID`. Inspect `baseline`, `rows` and `corners`. The nominal Ø40.000 mm journal in the Ø40.060 mm bore leaves a **0.030 mm radial gap**.

| Deviation on both diameters | Minimum gap | Maximum gap | Result |
| --- | ---: | ---: | --- |
| ±0.020 mm | 0.010 mm | 0.050 mm | Rows 1 and 2 exceed the allowed range |
| ±0.010 mm | 0.020 mm | 0.040 mm | Nominal and all four corners pass |

The last input changes fastest. Row 2 combines the largest journal and smallest bore. Row 1 does the opposite. Compare the gaps with `maccad_shaft_fit` using the same nominal diameters and signed deviations. For concentric cylinders with positive clearance, the radial gap is half the diametral clearance.

- Supply 1–5 unlocked independent inputs. Lower and upper deviations are signed offsets from the current values in mm, degrees or unitless numbers. Zero on one side is allowed.
- MacCad rebuilds the endpoint combinations and checks the nominal model. `corners.effects` gives the smallest and largest change in the objective when just one driver moves from its low limit to its high limit. A negative change means the measurement decreased.
- `complete` means every corner could be measured. Rejected measurements count toward the range. A failed rebuild omits the range and identifies `failedIndices`. Check `allSamplesPassed` for the nominal and all sampled limits together.
- Nonlinear models can have extremes between corners. [Sample interior values](#run-a-design-study) where needed. Tolerance cases are diagnostic. Use [a design study](#run-a-design-study) for nominal edits.

## Size the tolerances

> How far can we loosen the journal and bore tolerances together in 0.001 mm increments? Keep the radial gap between 0.015 and 0.045 mm. What happens if we enlarge the bore to 40.08 mm?

1. Open a copy of [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle). Load the [budget inputs](../Examples/requirements/225-achernar-budget.json) into the client. Add `document` and `revision` to the object and send it to `maccad_tolerance_budget`.
2. Preview the `bore` parameter at **40.08 mm**. Repeat with the ready `planId`. You can also inspect a study row using `studyID` and `index`.
3. Compare the `passing` and `failing` corners. The bore edit consumes two thirds of the available tolerance on each diameter.

| Bore | Nominal gap | Passing band on each diameter | Gap at limits | Next band that fails |
| --- | --- | --- | --- | --- |
| 40.06 mm | 0.030 mm | ±0.015 mm | 0.015–0.045 mm | ±0.016 mm |
| 40.08 mm | 0.040 mm | ±0.005 mm | 0.035–0.045 mm | ±0.006 mm |

4. Pass the original `requirements` array to [verify_design](#reuse-design-requirements) with the new plan. It should fail. Repeat with the second array to see it pass. Only accept those tighter limits if you can hold them. Cancel the plan to keep the original.

Each `increments` entry gives signed lower and upper deviations for one step, in the driver’s units. MacCad scales them all by the same integer. With one or two drivers `maxMultiple` can be 1–255, with three up to 15, with four up to 3. At most 32 corners are checked across the search.

- `bracketed` gives a passing multiple and its failing neighbor. `atLimit` means the largest requested multiple passed.
- `nominalFailed`, `firstStepFailed` and `inconclusive` return no requirements. Inspect nominal problems, failed corners or unresolved rebuilds before retrying.
- The search assumes a wider band stays infeasible once it fails. It skips some multiples and tests endpoints only. For nonlinear behavior, sample intermediate values separately.

## Choose a bore that passes at the limits

> Use the least bronze that still keeps the radial clearance between 0.015 and 0.045 mm. Both diameters can vary by ±0.010 mm. Show me the best candidate and why you ruled out the next size up.

On [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle), use the IDs from the previous exercise. Give `maccad_design_study` only the liner in `bodyIDs` so the volume belongs to that part. Use both bodies in `clearancePair`.

```json
{
  "document": "<document>", "revision": 17,
  "axes": [{"name": "bore", "values": [40.04, 40.05, 40.06, 40.07, 40.08]}],
  "objective": "volumeMM3", "direction": "minimize",
  "bodyIDs": ["<liner>"], "clearancePair": ["<journal>", "<liner>"],
  "constraints": [{"metric": "gapMM", "minimum": 0.015, "maximum": 0.045}],
  "deviations": [
    {"name": "journal", "lower": -0.01, "upper": 0.01},
    {"name": "bore", "lower": -0.01, "upper": 0.01}
  ]
}
```

All five nominal gaps pass. With deviations, `maccad_study_status` should rank rows **3, 2, 1**. Row 3 uses a **40.07 mm** bore and clears by **0.025–0.045 mm** at the four corners. Row 4 saves more bronze but reaches **0.050 mm** with a 39.99 mm journal and a 40.09 mm bore. Check `rows[4].corners[1]` for those dimensions in `cornerAxes` order.

Use `maccad_render_study` with `indices: [0, 3, 4]` to compare. The baseline shows nominal measurements only. Preview row 3 with `maccad_preview_study` to rebuild and repeat the four checks. Review the changes and cancel the plan to keep the original spindle.

Deviations need at least one constraint. Each row is ranked by its nominal objective only if the nominal and every sampled corner pass. A failed corner rebuild also disqualifies a row. Allow at most 32 corners in total, counting each row once per endpoint combination. Check interior values separately for nonlinear behavior.

### Inspect a rejected corner

Before previewing an edit, recall **Headstock** and send the following arguments to `maccad_inspect_clearance` using the completed study ID.

```json
{
  "document": "<document>", "revision": 17,
  "studyID": "<study>", "index": 4, "cornerIndex": 1,
  "bodyIDs": ["<journal>", "<liner>"],
  "minimumClearanceMM": 0.015, "maximumClearanceMM": 0.045,
  "detailWidthMM": 0.18
}
```

The upper and lower bounds apply to the **nearest gap** between the two bodies. Row 4, corner 1 should return `aboveMaximum`. Keep the corner and switch to row 3. At the inclusive upper limit of 0.045 mm the status should be `clear`.

Omit `cornerIndex` to inspect the nominal row. You can use the same study, row and corner in `maccad_review_changes` to see both changed bodies. Only measured corners are available. A corner can be inspected even when it fails a constraint. Preview and apply always use the nominal candidate.

## See a measured gap in section

On [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle), recall **Headstock**. Find the body IDs for **Spindle journal** and **Bronze liner** with `maccad_design_brief`. Call `maccad_inspect_clearance` with those IDs in that order and a deliberately tight minimum.

```json
{
  "document": "<document>", "revision": 17,
  "bodyIDs": ["<journal>", "<liner>"], "minimumClearanceMM": 0.035
}
```

[![Native clearance sheet locating the 0.030 mm radial gap at the end of the bronze liner](../Examples/screenshots/225-achernar-clearance.webp)](../Examples/screenshots/225-achernar-clearance.webp)

The gap is **0.030 mm**, so the status is `belowMinimum`. Try **0.025 mm** for `clear`. The image block shows the assembly, the section through the measured pair and a detail **0.180 mm across**. The white circle locates one closest pair. Concentric surfaces can have many equally close points.

Use `distanceMM`, `firstPointMM` and `secondPointMM` from the structured response for calculations. These come from the solid geometry. The section uses display meshes and magnifies both directions equally. The sheet uses the current camera angle, includes explicitly selected hidden bodies, and leaves the document and view unchanged.

For overlap, inspect the shared material in red alongside both parts. For contact, read `status` and `imageUnavailable`. A numeric result without an image is also possible when the cut cannot resolve both edges. For larger groups, [check clearances](#check-clearances-between-groups) first, then inspect the pair of interest.

## Review a proposal and limit its scope

Ask your client to “let me inspect the tightest tolerance case, then propose a 40.08 mm bore and show me everything it changes.” On [Achernar](../Examples/collections/machine-tools.md#225-achernar-spindle), use the journal and liner IDs from the [fit exercise](#test-manufacturing-limits-on-the-assembled-model).

1. After testing ±0.020 mm, send the original document and revision, `studyID` and `index` from `corners.minimumIndex` to `maccad_review_changes`. Expect the journal and liner to change. Send the same four fields plus their `bodyIDs` to `maccad_inspect_clearance` for a magnified **0.010 mm** gap. You can inspect a rejected row without proposing it as an edit.
2. Start a new `maccad_edit_parameter` preview with `action: "set"`, `name: "bore"` and `formula: {"text":"40.08 mm","lengthUnit":"mm"}`. Poll `maccad_plan_status` until ready. Use its `planId` in place of the study ID and index.
3. Call `maccad_review_changes` with this request. Use the live document revision.

```json
{
  "document": "<document>", "revision": 17, "planId": "<ready plan>",
  "allowedBodyIDs": ["<liner>"], "includeImages": true
}
```

4. Inspect `changes`, `sections` and `diagnostics`. Only **Bronze liner** should change and `withinBodyScope` should be true. The optional image blocks show visible bodies before and after at one scale. Use `maccad_inspect_clearance` with the same plan ID and both body IDs to see the proposed **0.040 mm** gap.
5. To keep the edit, send `document`, `planId` and `allowedBodyIDs: ["<liner>"]` to `maccad_apply_plan`. Passing only the journal ID blocks application and leaves the plan ready to review. Use `maccad_cancel_plan` to discard it.

For a visual comparison, send `detailWidthMM: 0.18` and `minimumClearanceMM: 0.015` to both inspections. MacCad accepts a detail width between 3 and 20 times the measured gap. Without it the tool spans six times the gap.

| Tight corner of the original design | Nominal preview with a larger bore |
| --- | --- |
| [![Rejected study row at 0.010 mm](../Examples/screenshots/225-achernar-tight.webp)](../Examples/screenshots/225-achernar-tight.webp) | [![Uncommitted preview at 0.040 mm](../Examples/screenshots/225-achernar-proposed.webp)](../Examples/screenshots/225-achernar-proposed.webp) |

The preview checks the proposed nominal dimensions. The same ±0.020 mm deviations around that new design would allow **0.060 mm** at the loose end, exceeding the original upper bound. Recheck both limits before accepting a design.

The body list applies to the call that supplies it. Repeat it on apply to enforce the limit. The comparison includes hidden bodies and detects additions, removals, changes in display geometry or placement, finish, name, visibility and density. Use IDs from either the live or proposed model. An empty list allows no detected body changes. The list does not restrict changes to document settings, parameters, drawings or feature history. Review those in `sections` and use [design checks](#require-a-design-check-before-applying-edits) for numeric requirements.

### Restrict cuts to permitted zones

> Trim the red key on Janus by 0.05 mm on each side. Leave the holes and center slot alone. Take off at most 11 mm³, add nothing and check that the slide still comes out.

Open a fresh copy of [Janus](../Examples/collections/mechanisms.md#230-janus-captive-slide) and preview a change from **14 to 13.9 mm** for `key_width`. Use the [example limits](../Examples/limits/230-janus-trim.json) or substitute the **Cross key** ID below. The boxes describe the allowed cuts in assembled XYZ coordinates. Each strip curves around a 2.4 mm corner radius, so its box reaches 2.45 mm inward from the original straight edge.

```json
{
  "allowedBodyIDs": ["<key>"],
  "materialLimits": [{
    "body": "<key>",
    "maximumAddedMM3": 0,
    "maximumRemovedMM3": 11,
    "zones": [
      {"minimumMM": [-7, -21, 26.2], "maximumMM": [-4.55, 17, 29]},
      {"minimumMM": [4.55, -21, 26.2], "maximumMM": [7, 17, 29]}
    ]
  }]
}
```

1. Include both fields when calling `maccad_review_changes` with the document, revision and ready `planId`. Check `withinBodyScope`, `withinMaterialLimits` and the individual `materialChecks`. The two removed strips total **10.64 mm³**. Inspect the strips with `maccad_material_difference`.
2. Repeat both fields on `maccad_apply_plan` with the document, plan ID and `requirements: "saved"` to enforce the cut limits and [verify withdrawal](#carry-design-checks-with-the-model). Rejected plans stay ready for inspection or cancellation.
3. From the original dimensions, try **13.8 mm**. Both cuts extend beyond their boxes and remove too much stock. At **14.1 mm**, the plan adds material. Both edits affect only the allowed body and fail the material checks.

[![MacCad comparison of the original key, trimmed key and two removed strips](../Examples/screenshots/230-janus-trim.webp)](../Examples/screenshots/230-janus-trim.webp)

The limits apply to the listed bodies only. Supply `allowedBodyIDs` separately to restrict other changes. Choose up to eight bodies present in both designs. For each, set a volume cap, one to eight boxes, or both. Additions and removals are measured separately, including changes caused by moving a body. Each connected solid’s bounds must fit entirely within one box. Above 64 solids in either direction, MacCad checks the combined bounds for that direction. A cut spanning adjacent boxes can therefore fail even if their union covers it. A geometry comparison error blocks a guarded apply.

## Check tolerance corners inside a plan

To check a proposed nominal change before applying it, add `deviations` to the final `maccad_check_design` step. MacCad rebuilds each corner from the proposed dimensions. The preview retains only the nominal edit.

Use the [Achernar spindle](../Examples/collections/machine-tools.md#225-achernar-spindle). Pass the current revision, document and these steps to `maccad_preview_plan` after substituting the two body IDs.

```json
[
  {
    "command": "maccad_edit_parameter",
    "arguments": {
      "action": "set", "name": "bore",
      "formula": {"text": "40.08 mm", "lengthUnit": "mm"}
    }
  },
  {
    "command": "maccad_check_design",
    "arguments": {
      "bodyIDs": ["<journal>", "<liner>"],
      "clearancePair": ["<journal>", "<liner>"],
      "constraints": [{"metric": "gapMM", "minimum": 0.015, "maximum": 0.045}],
      "deviations": [
        {"name": "journal", "lower": -0.02, "upper": 0.02},
        {"name": "bore", "lower": -0.02, "upper": 0.02}
      ]
    }
  }
]
```

The nominal **0.040 mm** gap meets both limits, yet the plan fails. At corner 1, the journal shrinks to **39.98 mm** and the bore grows to **40.10 mm**. The radial gap reaches **0.060 mm**.

Change the nominal bore to **40.07 mm** and both deviations to **±0.010 mm**. The plan should become ready with a nominal **0.035 mm** gap. Read `results[1].corners` to see the four cases, including one at exactly **0.045 mm**. Review the nominal change and cancel the preview to leave the example untouched.

Use `requirePass: false` for an advisory report of all cases, including failed rebuilds. A direct `maccad_check_design` call can run the same check against the current design. In either report, `passed` includes the nominal and every corner. The plan budget is 32 corners across all checks. As with [tolerance studies](#test-manufacturing-limits-on-the-assembled-model), intermediate values may also need testing.

## Try a coil edit

[Duplicate 164 Diphda Spring Strut](getting-started.md#open-an-example) and give your client the absolute path to the copy. Try this request.

> Open my copy of Diphda. Show the current spring spacing. Preview a change to start_spacing of 21 mm. Tell me what happens to the other end and the distance between the end centers. Wait for me to review the preview before applying or saving.

The spring starts at **7 mm** per turn. Its end pitch follows `28 mm - start_spacing`. Reversing those pitches keeps the average at **14 mm** and the rise at **84 mm** across six turns. [Compare the two shapes](../Examples/collections/hardware.md#164-diphda-spring-strut).

To reproduce the preview with tool calls, open the copy with `maccad_open_document` and pass its `id` as `document` to `maccad_get_model`. Use the returned `document.revision` as `revision` in `maccad_preview_plan`. Send this array as `steps`.

```json
[
  {"command":"maccad_edit_parameter","arguments":{"action":"set","name":"start_spacing","formula":{"text":"21 mm","lengthUnit":"mm"}}},
  {"command":"maccad_list_parameters","arguments":{}}
]
```

Poll `maccad_plan_status` with the document ID. When the status is `ready`, find `start_spacing` in the second result’s `items` and check that `valueMM` is 21. Review the shape in MacCad. Send the document ID and `planId` to `maccad_cancel_plan` to discard the preview or `maccad_apply_plan` to keep the edit. Saving is separate. See [how to define a new variable-pitch coil](#vary-coil-pitch).

## Find a workflow

The tools available to a client come from the executable it starts. Use `tools/list` to check the input schemas. If a tool is missing, check the app path and reconnect after updating.

| Task | Create or change | Verify or export |
| --- | --- | --- |
| Drive dimensions | [Parameter edits](#edit-a-single-parameter), [formula functions](#use-formula-functions) | [Trace dependencies](#trace-dependencies) |
| Fit a transmission | [Belt paths](#sketch-a-belt-path), [spur gears](#create-and-edit-a-spur-gear), [helical gears](#mesh-two-helical-gears), [herringbone gears](#make-a-herringbone-gear), [helical rings](#build-a-helical-ring-gear), [profile shift](#shift-a-pinion-profile), [racks](#create-and-edit-a-gear-rack), [rack extensions](#extend-a-gear-rack), [pressure angle](#match-the-pressure-angle) | [Pair placement](#fit-two-spur-gears), [group clearances](#check-clearances-between-groups) |
| Shape an external gear | [Bore keyway](#cut-a-bore-keyway), [integral hub](#extend-a-gear-hub), [spoked web](#make-a-spoked-gear) | [Compare a feature](#compare-a-feature), [measure clearance](#check-clearances-between-groups) |
| Match a shaft and bore | [D profiles](#sketch-a-d-shaft-or-double-d-bore), [keyways](#sketch-a-keyed-shaft-and-matching-hub), [straight splines](#sketch-a-splined-shaft-or-bore) | [Profile dimensions](#inspect-a-solved-sketch), [measurements](#measure-trimmed-geometry) |
| Wind wire, tube or strip | [Helical coil](#create-and-edit-a-helical-coil), [tube](#wind-a-hollow-tube), [strip](#wind-a-rectangular-strip), [taper](#taper-a-coil), [pitch](#vary-coil-pitch) | [Preview a change](#try-a-coil-edit), [compare the feature](#compare-a-feature) |
| Repeat parts on a route | [Helical pattern](#pattern-a-body-along-a-helix), [path pattern](#copy-a-body-along-a-sketch-curve), [connected curves](#follow-connected-sketch-curves) | [Fixed pitch and seam gap](#set-a-fixed-pitch) |
| Shape walls and edges | [Surface thickening](#thicken-one-surface-or-round-an-outer-shell), [thin revolutions](#revolve-a-thin-wall), [fillet stations](#vary-the-radius-at-several-stations) | [Draft analysis](#inspect-draft-angles), [section measurements](#measure-section-areas) |
| Revise a sketch | [Dimensioned profiles](#build-dimensioned-profiles), [curve edits](#edit-a-saved-sketch), [projected edges](#project-a-single-edge) | [Solved geometry](#inspect-a-solved-sketch), [dependencies](#trace-dependencies), [before and after](#compare-a-feature) |
| Shape a solid | [Sweeps](#sweep-a-section-along-a-route), [polygon-to-circle lofts](#loft-from-a-polygon-to-a-circle), [twisted lofts](#twist-a-polygon-loft), [loft edits](#edit-an-existing-loft), [shells](#edit-an-existing-shell), [patterns](#pattern-cutters-cut-a-plate-and-split-the-result) | [Section areas and moments](#measure-section-areas), [trimmed geometry](#measure-trimmed-geometry) |
| Develop sheet metal | [Bends and punches](#edit-a-saved-sheet), [keyholes](#punch-a-keyhole), [hems](#make-an-open-hem), [curls](#roll-an-edge-around-a-shaft) | [Flat DXF](#sheet-metal-and-flat-dxf), [SVG](#export-the-developed-blank-as-svg), [bend and punch CSV](#inspect-and-export-bend-stations) |
| Assemble parts | [Standard parts](#find-and-place-standard-parts), [purchasing](#prepare-a-purchasing-list), [Part Library](#reuse-a-part-library-component), [joints](#define-and-edit-assembly-joints), [screw drives](#build-and-connect-a-screw-drive) | [Assembly mass](#measure-assembly-mass), [saved densities](#measure-with-saved-densities), [group clearances](#check-clearances-between-groups), [travel](#check-assembly-travel), [parts list](#inspect-and-export-a-parts-list) |
| Prepare variants | [Product configurations](#compare-and-switch-product-configurations), [manufacturing corrections](#review-manufacturing-corrections) | [Fabrication packages](#export-configuration-archives), [shop drawings](#export-a-shop-drawing) |
| Present a design | [Body finishes](#compare-body-finishes), [camera angles](#set-exact-camera-angles), [highlights](#shape-studio-highlights), [light filters](#filter-studio-lights) | [Zebra stripes](#inspect-zebra-stripes), [Studio PNG](#render-a-native-studio-image), [exploded PDF](#edit-an-exploded-layout-and-export-a-pdf) |

## Work with documents and geometry

1. Call `maccad_new_document` or `maccad_open_document`. Pass the returned `id` as `document` to later tools. Use `maccad_list_documents` to find windows opened by hand in the same instance.
2. Call `maccad_get_model` for the current revision, feature records, body versions, named parameters, and saved drawing layouts. Pass `document.revision` from that result as `revision` to model-editing tools. Refresh the model after applying a change or receiving a stale revision error.
3. Use `maccad_create_sketch` for a dimensioned rectangle or circle, or `maccad_create_sketch_geometry` for editable curves, points, and constraints. Use `maccad_extrude` for a solid, join, or cut and `maccad_fillet` or `maccad_chamfer` to finish persistent edges. The generic `maccad_edit_feature` can edit saved [native feature records](../specs/requirements/file-format.md).
4. Use `maccad_get_topology` to find persistent face, edge, and vertex references and their producing feature version. Pass those references to a feature input, measurement, or selection. Use `maccad_set_view` for orientation, projection, fit, Blueprint, and Section.
5. Save the editable package with `maccad_save_document`. Use `maccad_import_step` and `maccad_export_model` for solids, [export verified STL files](#export-verified-stl-files) for printing, or use `maccad_shop_drawing` for PDF, SVG, DXF, and drawing layouts.

### Preserve the STEP assembly tree

Use `maccad_export_model` with `"format":"step"`, `"preserveAssembly":true` and an absolute `.step` or `.stp` path. Add `bodies` for an explicit selection. The selected bodies must include at least one native component group or imported STEP branch. Omit the option for a flat body list. It applies to a single file.

The receipt includes `assemblyPaths` in export order. Each array lists the parent products of one occurrence. A loose body has an empty path. With [Gemini](../Examples/collections/mechanisms.md#24-gemini-twin-screws), compare the left and right branches and the test stand, then use `maccad_import_step` in a fresh document and inspect `instanceNames` on the imported solids. [Replay the round trip](../Scripts/verify-step-tree.py). Add `--galvani` to verify that a single selected **Transfer quill** keeps its full parent path `["Root","Arm drive","Exchange arm"]` through export, import and reopening.

For STEP, `maccad_export_model` reads each generated file back and verifies each selected occurrence before publishing it. One STEP file supports up to 2,048 bodies and 192 MiB. Use a [verified STEP set](#export-a-verified-step-set) for smaller files and a body manifest. Each ZIP member contains at most 256 bodies. For a legacy solid handoff choose `format: "iges"` with a .igs or .iges path, up to 256 solids and 64 MiB. Call `maccad_import_step` on the IGES path to bring back geometry and placement. [See the limits on sewing and metadata](inspection-and-exchange.md#exchange-solids-with-iges).

Pass the `revision` from `maccad_get_model` to export the same model you inspected. The receipt includes the exported revision. List each body ID once. If the document changes or closes during export, MacCad leaves the destination untouched.

If a feature or assembly relationship fails, both `maccad_export_model` and `maccad_export_print` stop before writing. Check the reported problems first. A failed drive can leave solids at their original positions. To export an unaffected part, supply its ID in `bodies`, the current `revision` and `allowPartial: true` on the write request. The receipt lists the unresolved `problems`. For separate shells, the usual inspection and warning review still apply.

### Export a verified STEP set

Open [Monarch](../Examples/collections/lathe.md#204-monarch-toolroom-lathe) and pass its `document` handle to both tools.

1. Call `maccad_plan_step_export`. Omit `bodies` for all visible bodies or supply distinct active body IDs. Check `problems`, `revision`, `limitPerFile` and each file’s `bodyIDs`. The original lathe yields three groups of 256, 256 and 55. Planning leaves the filesystem untouched. Geometry verification runs during export.
2. Call `maccad_export_model` with `format` set to `stepZip`, the returned `revision`, the same body selection and an absolute `.zip` path. The default protects existing files. Set `overwrite` to true to replace an earlier set. A stale revision or failed verification leaves the destination unchanged.
3. Compare the receipt’s `files` with the plan. Read `manifest.json` from the ZIP, check each file’s `sha256` against its uncompressed bytes and match imported names to `files[].bodies[].stepName`. To [reassemble in MacCad](inspection-and-exchange.md#share-a-large-assembly-as-a-step-set), call `maccad_import_step` for each extracted file in one empty document, passing the latest revision each time.

### Compare and restore design snapshots

#### Replay and merge a branch

Run [the Janus exercise](../Scripts/branch-janus.py) with `python3 Scripts/branch-janus.py /Applications/MacCad.app/Contents/MacOS/MacCad`. It gives a disposable copy a new identity, tries two branches and deletes its temporary snapshots.

1. Capture a parent, then preview a parameter edit. Capture the ready plan with `parentID`, `planId`, `rationale` and `saveReplay: true`. The parent must match the starting model. Replay is opt-in because step arguments can include local paths and design data.
2. List with `regression: true`, the current `revision` and optionally a distinct set of `snapshotIDs`. The live requirements run on the current model and each selected snapshot. Check each row’s `regression.passed` and error details. The 14.3 mm key passes. The 14.4 mm key binds at the upper limit.
3. Compare with `includeReplay: true`, restore `replay.parentID` as a copy and preview `replay.steps` there. Verify the preview again. The local recording preserves the modeling commands, not external files or chat history. Keep referenced inputs available. Review steps before replaying them.
4. Call `maccad_merge_snapshot` with the document, current revision and branch `snapshotID`. Wait for a ready plan and review it before applying. The three-way merge keeps a local pin finish alongside the passing key edit. A conflicting record, failed rebuild or failing receiving check blocks the plan. Keep the parent available for merging.

For an alternative that leaves the live geometry untouched, capture a baseline and preview the change. Pass the ready `planId` to `maccad_capture_snapshot` with a new `name`, the live `revision`, the baseline snapshot ID as `parentID` and a one-line `rationale`. Cancel the plan. The branch remains available in Design History. Compare it with the current design, choose entries in `parameterChanges` and send their `step` objects to `maccad_preview_plan` at the reviewed revision. Only compatible, unlocked parameters with matching identities are offered. A formula uses current dependency values. Verify the preview and pass `requirements: "saved"` on apply when the design carries checks. Deleting the parent leaves the child intact.

Use these tools directly on a working copy of [Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank). See [Design History](getting-started.md#compare-and-restore-designs) for storage and comparison limits. Pass the open window’s `document` handle to every call. Include the current `revision` on every snapshot tool except the list.

1. Call `maccad_capture_snapshot` with `name: "Long throw"`. Keep the returned `snapshotID`. Capture saves the current applied model locally without changing its revision.
2. Set **Crank throw** to **−14 mm** with [the motion tools](#define-and-edit-assembly-joints) and apply the plan. Use `maccad_list_snapshots` to get the current revision and the saved entries, newest first. After a reopen, use the new window handle.
3. Call `maccad_compare_snapshot` with `snapshotID` and optionally `includeImages: true`. Inspect `comparison.diagnostics` before using the totals. The report includes `snapshot` and `current` summaries, changed design `sections` and per-body `changes`. Mirzam has eight moved bodies, each with `translationMM` approximately `[-28, 0, 0]`. When both states have visible solids, `imageFrames` identifies the two PNGs in snapshot and current order. Omit images for a numeric report.
4. Call `maccad_restore_snapshot_copy` with the same snapshot ID. The returned `id` is a new document handle. Use that handle with `maccad_save_document` and a fresh absolute .maccad path. The original window keeps the shorter throw.
5. To permanently remove a snapshot, call `maccad_delete_snapshot` on the source document with the exact `snapshotID` and `confirm: true`. The restored copy remains independent.

### Inspect an STL and rework a STEP plate

Use the [Chara exchange files](../Examples/collections/inspection.md#223-chara-selector-plate). Supply the current document ID in each call and the current revision on every edit.

1. Call `maccad_inspect_stl` with the absolute `path` to `Chara-open.stl`, `mmPerUnit: 1`, `openEdge: 1` and `sectionZMM: 5`. Expect 6,275 triangles and three open edges. The first edge measures 92.542 mm. Read the intersection length in `sectionLengthMM` and the segment count in `sectionSegments`. A shared edge on the plane counts once. Coplanar patches contribute their boundaries. Optional `translationMM` is an array of three numbers. The measurement is read-only.
2. Import `Chara.step` with `maccad_import_step`. Call `maccad_get_topology` with the body ID, `kind: "face"`, `space: "authored"`, `expectedCount: 1` and the filter below. The proximity filter uses the measured center of the face.

```json
{"surface":"plane","nearPointMM":[0,0,10],"withinMM":0.001}
```

3. Pass the returned `selector` as `support` to `maccad_edit_face` with `operation: "move"`, `distance: 2` and `preview: true`. Check `volumeChangeMM3`. Repeat without preview to commit and retain the returned move `featureID`.
4. Read topology again on the new body version. Filter for `surface: "cylinder"` near `[0,0,6]` with the same tolerance. Pass that selector to `maccad_edit_face` with `operation: "heal"` and no distance. The center bore adds 339.292 mm³ when filled.
5. To revise the move, call `maccad_edit_face` with the saved move `featureID` and `distance: 4`, omitting `support` and `operation`. Read `maccad_get_model` for the final body after downstream edits. The edit receipt describes the solid at the edited feature.

On a copy of [Siena](../Examples/collections/surface.md#256-siena-diffuser), get the **Move Face** feature ID, then call `maccad_edit_face` with that `featureID`, `distance: 3`, the document ID and revision. Verify the rim and hub with authored plane filters near `[0,0,9]` and `[0,0,11]`. Both should return one face after all downstream operations.

Use fresh authored selectors for each new `maccad_edit_face`. Preview with `preview: true` before committing.

- For `operation: "replace"`, supply the target plane as `support` and the guide plane as `replacement`. Optional `distance` offsets the guide along its outward normal in mm. Revise the feature later with just its `featureID` and new `distance` alongside the document and revision.
- For `operation: "remove"`, supply the first face as `support` and optionally 1–31 distinct selectors in `additionalFaces` on the same body. Omit `distance`. Removing Siena’s eight original redundant bore walls in one edit restores 196.350 mm³.

For [Counterbore.step](../Examples/exchange/Counterbore.step), get an authored cylindrical face near **[10, 10, 2]** or **[10, 10, 8]**. Pass its selector as `support` with `operation: "remove"`, `connectedBore: true` and `preview: true`. Omit `additionalFaces`. Either cylinder should give `facesRemoved` of **3** and `volumeChangeMM3` near **678.584**. The same option follows a blind bore to its flat bottom.

For a bore or boss, pass an authored cylinder selector as `support` to `maccad_edit_face` with `operation: "diameter"` and either `diameter` or `radius` in millimeters. For a plane, use `operation: "tilt"` with `angleDegrees`, optional `headingDegrees` and optional `pivotOffset` in millimeters. See [face editing](inspection-and-exchange.md#rework-a-step-solid) for the hinge convention. Check `preview: true` first. Both edits require the current document and revision.

On a copy of [Ferrara](../Examples/collections/inspection.md#261-ferrara-angle-fixture), use `maccad_get_model` to find the second **Change Diameter** and **Tilt Face** feature IDs. Revise the bore with its `featureID` and `diameter: 24`, omitting `operation` and `support`. Refresh the revision, then supply the tilt’s `featureID` and `angleDegrees: 9`. The unchanged heading and pivot offset remain **0°** and **−14 mm**. Verify the bore with `maccad_measure_geometry` in diameter mode using a fresh cylindrical face selector centered near `[-22,0,11.5]`.

### Reposition a counterbore

To change [Como](../Examples/collections/fixtures.md#265-como-index-plate) on a disposable copy, read the **Bore Layout** feature ID from `maccad_get_model`. Call `maccad_edit_face` with only `document`, `revision` and that `featureID` to inspect its `layout`. Add `copies: 12` and `preview: true`, check the volume and repeat without preview. The existing pivot, offset and full sweep stay in effect.

To create a layout, pass `operation: "boreLayout"` with an authored `support` selector from `maccad_get_topology` for one cylindrical bore wall. The tool finds its connected steps and floor automatically. Choose one of these argument sets, following the [placement conventions](inspection-and-exchange.md#lay-out-a-bore).

- Move the entire bore with `"offsetMM": [2,-3,0]`.
- Make three total positions along X with `"copies": 3, "pitchMM": [16,0,0]`.
- Make a half circle through five positions with `"copies": 5, "pivotMM": [30,20,0], "sweepDegrees": -180`.

When editing an existing array, sending a new pitch switches to linear placement. Sending a sweep switches to circular placement. Set `copies: 1` and a nonzero offset to move a single bore instead.

### Choose STL mesh quality

Use `maccad_export_model` with `format: "stl"`. Choose `standard` for a smaller binary mesh or `fine` to smooth curved surfaces. The setting applies to one export. Omitting `stlQuality` selects Standard, even after a Fine export.

| `stlQuality` | `linearDeflectionMM` | `angularDeflectionRadians` |
| --- | ---: | ---: |
| `standard` | 0.1 | 0.25 |
| `fine` | 0.025 | 0.125 |

1. Open a copy of [Zaurak Flow Bridge](../Examples/collections/surface.md#185-zaurak-flow-bridge). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to set `bow` to **8 mm** and apply the plan.
2. Call `maccad_get_model` and find **Bridge** under `manifest.bodies`. Substitute its ID, the document handle and an absolute output path in this direct `maccad_export_model` call.

```json
{"document":"DOCUMENT_ID","format":"stl","bodies":["BRIDGE_ID"],"stlQuality":"fine","path":"/Users/you/Documents/Zaurak-fine.stl"}
```

3. Check that the receipt reports `bodies: 1`, the output path and the three Fine values above. Export again to a different path without `stlQuality`. Compare the bend and round outlet in a mesh viewer. Fine uses more triangles on these curves.

Omit `bodies` to export all visible bodies together. Use `overwrite: true` to replace an existing file. For STEP, omit `stlQuality`. MacCad rejects this option for STEP and rejects unknown quality names before writing. See [STL export in MacCad](inspection-and-exchange.md#choose-stl-mesh-quality) for the same settings in the app.

### Plan a print in Print Studio

**Local preview · v0.60** · [Study Scatto through MCP](print-reliability.md#run-it-through-mcp). Use `maccad_printer_fingerprint` for local measurements and outcomes. Pass a plan’s review ID to `maccad_print_reliability` for six directions, a fit replay and proposed Script Studio inputs.

Open a copy of **06 Modular Pin Fixture** with the full catalog or `--mcp-tools printing`. Every example below uses `maccad_print_studio`. Use the document handle and current revision returned by the client. [Printer choices, gauges and inspection limits](print-studio.md) are shared with the app.

1. Ask for `action: "profiles"` with the document handle. Choose a preset by exact name, or pass both `savedPrinter` and `savedMaterial`. An optional partial `profile` overrides those defaults. Measurements are millimeters, density is g/cm³, price is dollars per kg and overhang is measured in degrees above horizontal.
2. Run a plan. Expect 13 separate parts. A different plate, nozzle or subset of body IDs can change the result.

```json
{"document":"ID","revision":13,"action":"plan","orientation":"upright",
 "profile":{"width":118,"depth":160,"height":80,"margin":5,"gap":3,"nozzle":0.4,"layer":0.2}}
```

3. Inspect `blocked`, `report.findings`, `report.placements` and `report.plateCount`. Resolve blocking conditions first. Page 0 holds oversize bodies. Use one-based plates for output. Request an image with `action: "render"`, the same revision, document, `reviewID` and `plate`. Set `top:true` for plan view, `focus` to a body ID on the plate and `inspect:false` for the material view.
4. Write the reviewed geometry. Include `acknowledgeWarnings:true` only after reviewing the findings. Omit `plate` and use a .zip destination for the full kit. Use a fresh destination or explicitly request `overwrite:true`.

```json
{"document":"ID","revision":13,"action":"write","reviewID":"REVIEW_ID","plate":1,
 "path":"/Users/you/Documents/Fixture.3mf"}
```

A new plan replaces the review. A model change invalidates it. To plan subsets, pass `bodies` as an array of unique body IDs. Use `automatic` for low support, `compact` for smaller footprints or one of `upright`, `inverted`, `right`, `left`, `front` and `back` for +Z, −Z, +X, −X, +Y and −Y up. The optional `orientations` object maps individual body IDs to those choices. Set `assembled:true` instead of individual overrides to keep a print-in-place group intact. Use `loadAxis` 0, 1 or 2 to screen a pull along model X, Y or Z.

Choose `action:"calibration"` in place of plan to get a fresh gauge review for a profile. Record the trial results with `action:"saveProfile"`, `profile.name`, `profile.material` and the measured fields. The same name and material require explicit overwrite. Remove an entry with `action:"removeProfile"` and the two saved names. Reuse those two names with [maccad_maker_tools](maker-tools.md#run-through-mcp) to size connectors. A suggestion returns steps. Preview and review them before applying one undoable edit.

### Export verified STL files

Use `maccad_export_print` for the [print export options in MacCad](inspection-and-exchange.md#export-bodies-for-printing). MacCad checks the finished mesh and reports its triangle count and volume. Choose a `mode` based on how the slicer should treat the parts.

| Mode | Destination | Result |
| --- | --- | --- |
| `perBody` (default) | One body uses `.stl`, multiple bodies use `.zip` | Each body gets a separate STL in its assembly position. |
| `separateShells` | `.stl` | One file keeps each mesh intact. Overlapping material counts toward both volumes. Inspect multiple bodies first. |
| `3mf` | `.3mf` | One millimeter package with a named object for each body, its assembled position and a display color. Inspect multiple bodies first. |
| `nativeUnion` | `.stl` | MacCad fuses connected solids before meshing. Disconnected solids stay separate. Select up to 64 bodies. |

Open a copy of [Zaurak Flow Bridge](../Examples/collections/surface.md#185-zaurak-flow-bridge) and apply the [8 mm `bow` edit](#guide-a-polygon-to-a-circle). Find **Bridge** and **Body 77** under `manifest.bodies` in `maccad_get_model`. Substitute their IDs, the document handle, the current revision in place of `12`, and writable absolute paths in these calls.

First export the two ducts as separate files. Omit `bodies` to use all visible bodies, or pass distinct active IDs to include hidden parts. The [mesh quality](#choose-stl-mesh-quality) defaults to `standard`. Replacing an existing file requires `overwrite: true`.

```json
{"document":"DOCUMENT_ID","revision":12,"action":"write","bodies":["BRIDGE_ID","SECOND_ID"],
 "stlQuality":"fine","path":"/Users/you/Documents/Zaurak-ducts.zip"}
```

Check `fileCount: 2` and open the ZIP. The receipt includes `revision`, `path`, `bodyIDs`, `mode`, `stlQuality`, and totals for `triangleCount` and `volumeMM3`.

To put both ducts in one STL as separate shells, inspect the pair first. This call writes no files.

```json
{"document":"DOCUMENT_ID","revision":12,"action":"inspect","bodies":["BRIDGE_ID","SECOND_ID"]}
```

Read `findingCount`, `omittedChecks` and `needsAcknowledgment`. Each entry in `sample` names the `first` and `second` bodies and the `finding`. Check for contact, overlap, containment or an unverified pair. Omitted checks mean some nearby pairs were skipped. If `needsAcknowledgment` is true, review the warnings and add `acknowledgeWarnings: true` only if you accept them.

Pass the returned `reviewID` even when there are no warnings. A new inspection replaces the previous review for this document. Inspect again after changing the selection or editing the model.

```json
{"document":"DOCUMENT_ID","revision":12,"action":"write","bodies":["BRIDGE_ID","SECOND_ID"],
 "mode":"separateShells","reviewID":"REVIEW_ID","stlQuality":"fine","path":"/Users/you/Documents/Zaurak-shells.stl"}
```

Expect `fileCount: 1` and the same total triangle count as the ZIP. Use `reviewID` and `acknowledgeWarnings` only for multiple bodies in `separateShells` or `3mf` mode.

#### Export a 3MF assembly

Open [06 Modular Pin Fixture](../Examples/06%20Modular%20Pin%20Fixture.maccad) and set `column_pitch` to `25 mm`. Call `maccad_export_print` twice with the new revision. Omit `bodies` on both calls for all visible parts.

```json
{"document":"DOCUMENT_ID","revision":13,"action":"inspect"}
```

Review the result as above. If the selection is clear, use its `reviewID` in the write request.

```json
{"document":"DOCUMENT_ID","revision":13,"action":"write","mode":"3mf",
 "reviewID":"REVIEW_ID","path":"/Users/you/Documents/Fixture.3mf"}
```

Expect one file, 13 body IDs and [four columns of pins at 25 mm pitch](inspection-and-exchange.md#send-a-fixture-to-a-slicer). Each object's `partnumber` is the MacCad body ID. For one body, pass its ID in `bodies` and omit the review. The file contains no machine instructions.

#### Preview a build plate

To separate the same 13 objects, use `maccad_export_print` with `action: "layout"`. Supply build dimensions in millimeters. The optional `margin` defaults to 5 mm, `gap` to 3 mm and `allowRotation` to true.

```json
{"document":"DOCUMENT_ID","revision":13,"action":"layout",
 "plate":{"width":118,"depth":160,"height":80,"margin":5,"gap":3,"allowRotation":true}}
```

Check `placements` for each `bodyID`. The `minimumMM` and `sizeMM` arrays describe an XYZ bounding box on the plate. `rotationDegrees` is the turn around Z. The base turns 90° to fit. No file is written.

```json
{"document":"DOCUMENT_ID","revision":13,"action":"write","mode":"3mf",
 "plate":{"width":118,"depth":160,"height":80,"margin":5,"gap":3,"allowRotation":true},
 "path":"/Users/you/Documents/Fixture-plate.3mf"}
```

Use the same revision, selection and `plate` for the write. The separated layout checks spacing directly. Omit `reviewID` and `acknowledgeWarnings` here. Compare the returned placements with the preview. Remove `plate` to keep assembled positions and use the assembly shell check instead.

### Compare a feature

Use `maccad_compare_feature` with the document handle and a `featureID` from `maccad_get_model`. The two snapshots show authored solids immediately before and after that step, excluding later operations and assembly poses. Each reports body count, solid count and total volume in mm³. The result lists added, changed and removed body IDs separately. A rigid move can change a body without changing its volume.

Set `includeImages: true` on a direct call to receive matching 192 × 192 PNGs as MCP image blocks after the text. `imageFrames` lists their order. An empty stage has no image. The changed bodies appear in cyan. If geometry exceeds the native thumbnail limits, omit images to get numeric results. Use numeric comparisons inside a modeling plan.

On [Lyra](../Examples/collections/panels.md#compare-the-radial-cut), compare **Radial slots**. Expect `volumeChangeMM3` of approximately −3,763.2. Increase the slot count and width as shown in the exercise and compare the same feature again. The blank stays the same and the cut removes 8,870.4 mm³.

### Edit a single parameter

Use `maccad_list_parameters` to read each definition’s name, stored ID, formula, kind and lock state. Evaluated values appear as `valueMM`, `valueDegrees` or `value` for a unitless number. A missing source appears in `missingLinks`. Parameters in older documents may have only a name.

Call `maccad_edit_parameter` with the document, current revision and one action. Review the resulting plan before applying. You can also combine actions as steps in a single plan.

| Action | Arguments |
| --- | --- |
| `create` | Unique `name`, `kind` of `length`, `angle` or `number`, and `formula` with `text` and `lengthUnit` |
| `set` | Existing `name` or `parameterID` and a new `formula` |
| `rename` | Existing selector and `newName`. Formulas follow the same parameter identity. |
| `lock`, `unlock` | Existing selector. A locked formula can still depend on other dimensions. |
| `delete` | Existing selector. Check dependencies first. The plan rejects edits that break enabled features. |
| `repair` | Retired `missingID` and the replacement `parameterID`. A new parameter with the same name has a different identity. |

On a fresh [Spindle Cartridge](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16) copy, pass these steps to `maccad_preview_plan`. The name changes once. The next steps refer to the returned ID.

```json
[
  {"command":"maccad_edit_parameter","as":"renamed","arguments":{"action":"rename","name":"mounting_pcd","newName":"mount_circle"}},
  {"command":"maccad_edit_parameter","arguments":{"action":"set","parameterID":"$renamed.parameterID","formula":{"text":"90 mm","lengthUnit":"mm"}}},
  {"command":"maccad_edit_parameter","arguments":{"action":"lock","parameterID":"$renamed.parameterID"}},
  {"command":"maccad_trace_dependencies","arguments":{"root":{"parameterID":"$renamed.parameterID"},"direction":"outputs"}}
]
```

### Use formula functions

Use functions in parameter definitions or directly in sketch and feature formulas. To see an angle drive several parts, open a copy of [Alula Scissor Lift](../Examples/collections/mechanisms.md#175-alula-scissor-lift). For a smaller test, send the following steps to `maccad_preview_plan` in an empty document. The block shows the horizontal reach and vertical rise of an 80 mm arm.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"arm","kind":"length","formula":{"text":"80 mm","lengthUnit":"mm"}},
    {"name":"tilt","kind":"angle","formula":{"text":"30 deg","lengthUnit":"mm"}},
    {"name":"rise","kind":"length","formula":{"text":"arm * sin(tilt)","lengthUnit":"mm"}},
    {"name":"reach","kind":"length","formula":{"text":"sqrt(arm * arm - rise * rise)","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"base","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"envelope","shape":"rectangle","x":0,"y":0,"width":"arm * cos(tilt)","height":20}
    ]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$base","distance":1,"distanceFormula":"abs(-rise)"}},
  {"command":"maccad_list_parameters","arguments":{}}
]
```

The final result reports `rise` of 40 mm and `reach` of about 69.282 mm. The body should measure 69.282 × 20 × 40 mm. Apply the plan, then [set the angle](#edit-a-single-parameter) `tilt` to `45 deg`. Both reach and rise become about 56.569 mm. Renaming `tilt` updates references inside the function calls.

| Functions | Input and result |
| --- | --- |
| `sin`, `cos`, `tan` | Supply an angle or a bare literal in degrees. The result is unitless. For a length, use `80 mm * sin(30)`. Define a named angle with `kind: "angle"`. |
| `asin`, `acos`, `atan` | Supply a unitless value or a ratio such as `atan(rise / reach)`. Read the angle in `valueDegrees`. The inputs to `asin` and `acos` must be between −1 and 1 inclusive. |
| `sqrt` | Supply a nonnegative value with even powers of each unit. For example, `sqrt(reach * reach + rise * rise)` gives a length. |
| `abs` | Return the magnitude with the original units. For example, `abs(-5 mm)` gives 5 mm. |

Use lowercase names and parentheses. Expressions such as `sqrt(arm)` and `tan(90)` fail validation. A failed preview leaves the committed model unchanged, including edits earlier in the plan.

### Trace dependencies

Use `maccad_trace_dependencies` to follow inputs upstream or affected outputs downstream. It reads committed history directly, or the proposed model when included as a step in `maccad_preview_plan`. For the [spindle cartridge](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16), pass these arguments after opening a copy.

```json
{"document":"<window handle>","root":{"parameter":"mounting_pcd"},"direction":"outputs"}
```

Expect four results. The bolt circle is one step away. Its hole dimension leads to the housing drawing in two steps. The retainer bolt circle and final housing are two and three steps away respectively. Reuse the drawing’s `selector` as the next `root` with `direction: "inputs"` to verify the reverse path.

- Choose one root key. Use `parameter` for a name or `parameterID` for its stored ID. Use `feature`, `body`, `entity`, `joint`, `screwDrive` or `configuration` with the corresponding ID. A drawing takes its body ID in `drawing`. A live sketch entity leads to its owning sketch.
- Each item reports its status, shortest `distance`, predecessor in `via` and the relationship labels for that step. Follow returned selectors to inspect missing or suppressed records. `returnsToRoot` flags a cycle through the starting node.
- Pages start at `offset: 0` and default to 50 results. Set `limit` from 1 to 100. Compare revisions before combining pages.

### Repair a native reference

Use `maccad_reference_repair` to open and control MacCad's native repair editor. The tool handles face-supported, midplane, and angled sketches, Hole entry faces, and one edge of a Fillet or Chamfer. Other edge slots must already resolve. Keep the returned `repairId` for that open editor.

1. Send `action: "open"` with `document`, the current `revision`, and `featureID`. For an edge treatment, include a zero-based `edgeSlot` when choosing among retained edges. MacCad returns `choices` and their `total`. Use `action: "status"` with `offset` and `limit` to page choices. The default page has up to 50 entries and the maximum is 100.
2. Send `action: "select"` with `document`, `repairId`, and the replacement choices. Use `choiceId` for a single face, datum, or treatment edge. Follow the construction-plane steps below for midplane and angled sketches. Face choices include the earlier `bodyID`, `featureID`, and persistent `reference`. Datum choices include their plane. Poll `status` if MacCad is still checking the selection.
3. Send `action: "preview"` with `document` and `repairId`. `status` returns `working` while the native preview runs, `failed` with a diagnostic on error, or `ready` with the `proofId` and verified `bodies`. The preview appears in the native window.
4. Send `action: "apply"` with `document`, `repairId`, and the current `proofId` to commit one Undo edit. Changing or reselecting a choice retires its earlier proof. Use `action: "cancel"` with `repairId` to discard the editor and preview.

For `kind: "midplane"`, send `choiceIds: [firstFace, secondFace]` in the saved support order. The native check requires separated, parallel faces. For `kind: "angled"`, send `choiceIds: [face]` and poll `status` for the verified straight edges on that face. Each hinge choice identifies its parent as `faceChoiceId`. Then send `choiceIds: [face, hinge]` and wait for that pair to resolve before Preview. Construction status reports the two ordered selections and uses `null` where a slot is unresolved.

For `kind: "holeEntry"`, choices come from the stock before the Hole feature. Match both `bodyID` and `featureID`. A recognized extrusion cap includes `extrusionCap` (`start` or `end`). On [Counterbored Mounting Plate](../Examples/collections/start.md#reverse-the-counterbores-on-example-02), open **Four Counterbored Holes**, select the `start` cap and preview. All four seats move to the underside. The drafted hole's entry must be a planar face. Holes driven directly from a sketch plane have no entry face to replace.

For a **To Face** Hole or extrusion, open with `referenceRole: "endFace"` to replace the stop. A Hole defaults to `entryFace` when the role is omitted. End-face choices omit the existing stop and any stock added after this feature. Selecting a candidate does not guarantee it lies in the feature's path. Use Preview to verify the result.

On [Lumen Depth Fixture](../Examples/collections/fixtures.md#31-lumen-depth-fixture), open **Eight stepped bores** with `referenceRole: "endFace"`. Find **High stop** by body ID and select its `end` extrusion cap. Preview and apply with the current proof. The 2 mm allowance moves with the stop, which puts the bore floors at Z = 16 mm. Undo restores the original stop and Z = 6 mm floors.

### Preview and apply a modeling plan

Use `maccad_preview_plan` to evaluate a sequence of edits against the current document revision. MacCad checks each intermediate rebuild and opens **Review Modeling Plan** in the native inspector. The tool returns a `planId` while the preview is preparing. Poll `maccad_plan_status` for progress, the failing step if a rebuild fails, or the verified body IDs, bounds, solid counts, and volumes when the plan is ready.

```json
{
  "document": "window-id",
  "revision": 0,
  "label": "Build a 30 × 20 × 4 mm plate",
  "steps": [
    {"command": "maccad_create_sketch", "as": "outline",
     "arguments": {"plane": "XY", "shape": "rectangle", "width": 30, "height": 20}},
    {"command": "maccad_extrude", "as": "plate",
     "arguments": {"sketch": "$outline", "distance": 4}},
    {"command": "maccad_set_body",
     "arguments": {"body": "$plate.bodyID", "name": "Mounting Plate", "appearance": "aluminum"}}
  ]
}
```

Use **Current** and **Proposed** to compare the model in the native viewport. Click **Apply Plan** or call `maccad_apply_plan` with the matching `document` and `planId`. One Undo reverses the whole plan. Use **Cancel**, Escape, or `maccad_cancel_plan` to discard it. Changes to the accepted model or selection invalidate the preview. Saving during review saves the accepted model.

Plans allow the sketch, extrusion, feature, parameter, body metadata, sketch visibility, component, joint, assembly motion, product configuration, and units tools. Put named result aliases in `as` and refer to earlier IDs with `$outline`, or specify a named field such as `$plate.bodyID`. Use `{"$result":{"step":1,"path":["bodies",0,"id"]}}` to reference a typed value by zero-based step number and field path. The preview owns the document, revision, and commit settings for every step. MacCad stops on the first invalid edit. A plan can use up to 256 KiB of JSON, 100 total steps, and 16 edits while active solids exist. Preview preparation has a 90-second deadline.

### Insert before an existing feature

Use `beforeFeatureID` on a step of `maccad_preview_plan` to insert a new feature into history. Put the ID next to `command` and `arguments`. Each step sees the model immediately before that feature, including any steps just inserted at the same point. You can also use the ID on topology, planar face and sketch region discovery steps. Historical topology uses authored coordinates.

On a fresh copy of [Pulsar](../Examples/collections/fixtures.md#machine-all-six-sleeves-at-once), substitute the feature ID of **Contact sleeve 2** and the body ID of **Contact sleeve** in this `steps` array.

~~~json
[
  {"command":"maccad_create_sketch","as":"register","beforeFeatureID":"<first link>",
   "arguments":{"plane":"XY","offset":15,"shape":"circle","origin":[-44,-21],"radius":6}},
  {"command":"maccad_extrude","beforeFeatureID":"<first link>","continueBodyHistory":true,
   "arguments":{"mode":"cut","target":"<sleeve body>","sketch":"$register","distance":5}}
]
~~~

The default `continueBodyHistory: true` redirects linked instances, fitted parts and the next consuming operation to updated stock where supported. The receipt names that consumer as `continuedFeatureID` when present. Setting this option to false keeps later references unchanged. If this leaves a missing stock version, the plan fails without changing the document. Review the rebuilt bodies before applying. Undo removes the inserted steps together.

### Find geometry created earlier in a plan

Run `maccad_get_sketch`, `maccad_get_sketch_regions`, `maccad_get_topology`, `maccad_get_planar_face`, `maccad_list_components`, `maccad_list_joints`, `maccad_list_screw_drives`, `maccad_list_motions`, `maccad_list_configurations`, `maccad_compare_configurations` and `maccad_measure_geometry` as read-only plan steps. They see the successful steps before them. A normal tool call reads the committed document. Discovery steps count toward the total step limit and take no edit or Undo slot. Use `expectedCount` on a region or topology query to fail the plan if the full match count differs, even when `limit` only returns the first page.

For topology, pass the current body ID and optionally pin its producing `featureID`. Filter edges by `curve`, or faces by `surface` and `extrusionCap`. A positive `radiusMM` selects circular edges within ±0.000001 mm of that radius. Use it to distinguish [concentric rims](#seat-a-fastener). To match by position, give `nearPointMM: [x, y, z]` and a positive `withinMM`. The distance is to the exact edge or face centroid or vertex position. Coordinates default to the assembled model. Set `space: "authored"` to use the body’s component frame. A topology result exposes the ordered page of `references` and a `selector` with `body`, `featureID`, and `reference` for each item.

After extruding a 20 × 12 × 8 mm block under the alias `stock`, the following steps find its top front edge and use the top cap as the primary Chamfer face.

```json
[
  {"command": "maccad_get_topology", "as": "edge",
   "arguments": {"body": "$stock.bodyID", "featureID": "$stock.featureID", "kind": "edge",
                 "filter": {"curve": "line", "nearPointMM": [10, 0, 8], "withinMM": 0.00001},
                 "expectedCount": 1}},
  {"command": "maccad_get_planar_face", "as": "cap",
   "arguments": {"body": "$stock.bodyID", "featureID": "$stock.featureID", "cap": "end"}},
  {"command": "maccad_chamfer",
   "arguments": {"target": "$edge.body", "featureID": "$edge.featureID", "edges": "$edge.references",
                 "face": "$cap.selector", "distance": 3, "otherDistance": 1}}
]
```

A region query can feed `$regions.items.0.reference` to an Extrude or Pocket as `profileRegion`. Use a count check to guard the number of bounded regions before selecting by index.

### Inspect a solved sketch

Use `maccad_get_sketch` for the current solution or include it after an edit in a proposed plan. Read `status`, `degreesOfFreedom`, `entityCount`, `constraintCount` and the assembled `frame`. Set `expectedDegreesOfFreedom` to fail the preview if a step leaves the sketch freer or more constrained than intended.

Try [Carina](../Examples/collections/clocks.md#inspect-the-solved-dial). Get the **Reader apertures** sketch ID from `maccad_get_model`, then call `maccad_get_sketch` with these arguments.

```json
{"document":"<document>","sketch":"<Reader apertures>","limit":50,"expectedDegreesOfFreedom":1}
```

Find the circle with `linkedOutput` set to false. Its center appears in both `localMM.center` and `worldMM.center`. Pass that circle's ID as `entity` with `list` set to `constraints` to see the fixed center’s solved value and both formulas. Change `grid_pitch` from 5 to 4 mm and check that each coordinate moves from −12.5 to −10 mm in the sketch plane.

- The default `entities` list reports construction status, projected sources when present, control points for splines, and `lengthMM` for lines, arcs and circles. Angles are in degrees.
- The `constraints` list reports the ordered references, values and driving formulas. Filter by `entity` to read only its relations, or omit that field for the full list.
- The `patterns` list reports linked rectangular and circular patterns, their source and copy IDs, and the `layout` for editing each pattern. Filter by `entity` with a source or copy ID. A rectangular pattern also reports the [solved grid angle](#rotate-a-rectangular-sketch-pattern).
- All three lists use a zero-based `offset`, `limit` of 1–100 (default 25) and the filtered `total`. Page through **Index windows** with offsets 0, 100 and 200 at limit 100 after increasing `divisions` to 60.

### Author a constrained sketch

Call `maccad_create_sketch_geometry` with the current revision to preview a finished, editable sketch. In a multi-step plan, add the command under an alias and omit the step's revision. Choose one support type. Use `plane` (`XY`, `XZ` or `YZ`), a planar face as `support`, a [midplane or angled plane](#sketch-between-faces-or-around-a-hinge), or [three vertices](#sketch-through-three-vertices). On a face, coordinates use the exact local frame from `maccad_get_planar_face`. Use a signed `offset` in millimeters, optionally driven by `offsetFormula`.

| Entity `type` | Required geometry fields |
| --- | --- |
| `point` | `position` |
| `line` | `start`, `end` |
| `circle` | `center`, `radius` |
| `arc` | `center`, `radius`, `startAngleDegrees`, `sweepDegrees` |
| `spline` | `start`, `control1`, `control2`, `end` |

Give each entity a unique local `id` and set `construction: true` for guides. Coordinates are `[x, y]` in millimeters. An optional `constraints` array gives each constraint an `id`, native `type`, and ordered `references`. A reference can name an alias and the whole `entity`, its `point`, `start`, `end`, `center`, `control1`, or `control2`, as supported by the curve. Use `{"role":"origin"}` for the sketch origin. For example, `{"id":"boreSize","type":"radius","references":[{"entity":"bore","role":"entity"}],"value":2,"formula":"bore_radius"}` drives a circular entity's radius from a named parameter.

Lengths use millimeters and angle constraints use degrees. Omit a dimension's `value` to seed it from the supplied geometry. Use `formula` for a scalar dimension and `xFormula` or `yFormula` for a Fix Point coordinate. MacCad checks reference compatibility and solves the sketch during Preview. The receipt maps aliases to saved IDs in `entityIDs` and `constraintIDs`. A later plan step can pass `$outline.entityIDs.bore` to Hole or pass `$outline` to Extrude.

### Build dimensioned profiles

Use the `profiles` array in `maccad_create_sketch_geometry` for standard profiles with native driving constraints. Each profile needs an `id` unique within the call, a `shape` and local `x` and `y` coordinates. Use numbers in millimeters and degrees or formula strings. Supply `entities: []` if the entire sketch consists of profiles. For an existing sketch, pass one profile in an `addProfile` edit to `maccad_edit_sketch_geometry`.

| Shape | Location and dimensions |
| --- | --- |
| [`rectangle`](#rotate-a-rectangle-about-its-anchor) | Use `width` and `height`. The default `anchor` is `lowerLeft`. Choose `center` for a fixed center. Optional `angleDegrees` sets the width direction. |
| `circle` | Place the center at `x`, `y`. Supply exactly one of `radius` and `diameter`. Both create a radius constraint. |
| [`arc`](#drive-a-guide-arc-with-dimensions) | Locate the center at `x`, `y`. Supply `radius` or `diameter`, plus `startAngleDegrees` and `sweepDegrees`. |
| [`roundedRectangle`](#rotate-a-rectangle-about-its-anchor) | Use the same `anchor` and optional `angleDegrees` as a rectangle. Supply overall `width`, `height` and corner `radius`. |
| [`dogboneRectangle`](#cut-a-dogbone-pocket) | Locate the nominal `lowerLeft` corner (default) or `center`. Supply the tab's `width`, `height` and a `cutterDiameter` for the four corner reliefs. |
| [`tBoneRectangle`](#cut-a-t-bone-pocket) | Use the same nominal anchors, `width`, `height` and `cutterDiameter`. Choose `axis` of `horizontal` (default) for left and right reliefs or `vertical` for top and bottom reliefs. |
| `slot` | Locate the first cap center and specify overall `width` and `centerDistance`. Use `axis` of `horizontal` (default) or `vertical`, or specify `angleDegrees` counterclockwise from +X, strictly between 0 and 360. |
| [`belt`](#sketch-a-belt-path) | Locate the first pulley center. Set `firstRadius`, `secondRadius`, `centerDistance` and the `side` toward the second pulley. The default is `right`. |
| [`keyhole`](#sketch-a-keyhole-slot) | Locate the head center. Set its `radius` or `diameter`, neck `width` and `centerDistance` to the rounded end. Choose `side` from `top` (default), `right`, `bottom` or `left`. |
| `arcSlot` | Locate the center of the circular path. Supply `pathRadius`, either `width` or cap `radius`, and both `startAngleDegrees` and `sweepDegrees`. |
| `shaft` | Locate the circle center. Enter `radius` or `diameter` and the center-to-flat distance `flatOffset`. Choose `flat` from `top` (default), `right`, `bottom` or `left`. Set `doubleFlat` to `true` for two opposing flats. |
| [`keyway`](#sketch-a-keyed-shaft-and-matching-hub) | Locate the circle center. Enter `radius` or `diameter`, the key `width`, and the center-to-floor `offset`. Choose a `side` (`top` by default, `right`, `bottom` or `left`) or [set an angle](#turn-a-keyway). |
| [`splinedShaft`](#sketch-a-splined-shaft-or-bore) | Locate the shaft center. Enter `rootRadius`, `tipRadius`, the straight tooth `width` and a fixed integer `teeth` from 4 to 16. Add [`angleDegrees`](#turn-a-splined-shaft) to turn the first tooth. |
| [`regularPolygon`](#clock-a-regular-polygon) | Locate the center. Supply `sides` from 3 to 16 and either `diameter` through the vertices or `inscribedDiameter` for the tangent circle. Choose a fixed `orientation` or drive the first vertex with `angleDegrees`. |

For a small plate using the same tools as [Corvus](../Examples/collections/fixtures.md#46-corvus-radial-fixture), add the current document and revision to these arguments.

```json
{
  "plane":"XY",
  "entities":[],
  "profiles":[
    {"id":"plate","shape":"roundedRectangle","anchor":"center","x":0,"y":0,"width":96,"height":50,"radius":6},
    {"id":"track","shape":"slot","x":-24,"y":-5,"width":6,"centerDistance":18,"angleDegrees":30},
    {"id":"socket","shape":"regularPolygon","x":24,"y":0,"sides":6,"inscribedDiameter":12}
  ]
}
```

Inspect `profiles.<id>` in the preview for `edgeIDs`, `constructionIDs` and driving `constraintIDs`. The `anchor` constraint controls X and Y. For slots, the driving radius is half the width. For polygons, it is the circumradius. Use `maccad_get_sketch` with `expectedDegreesOfFreedom: 0` to verify the solution, then extrude by 5 mm. In Corvus, changing `slot_width` updates all six cap radii.

To make the center window and two bores from [Norma](../Examples/collections/fixtures.md#77-norma-gauge-plate), define a length named `gauge_size` at 18 mm. Include these profiles inside the plate's outer contour.

```json
[
  {"id":"window","shape":"rectangle","anchor":"center","x":0,"y":0,"width":"gauge_size + 6 mm","height":24},
  {"id":"left","shape":"circle","x":-53,"y":0,"diameter":"gauge_size"},
  {"id":"right","shape":"circle","x":53,"y":0,"diameter":"gauge_size"}
]
```

Set `gauge_size` to 36 mm with `maccad_set_parameters`. Inspect the constraints returned by `maccad_get_sketch` using the IDs from the original receipt. The window width becomes 42 mm, and each bore radius becomes 18 mm. In the complete example, the bushings and frame follow the same parameter.

#### Clock a regular polygon

On a copy of [Lesath Index Socket](../Examples/collections/fixtures.md#179-lesath-index-socket), use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `clocking` from 15° to 45°. Apply the ready plan. The hex socket turns 30° about its center and keeps the same distance across the flats.

To build a smaller dial, send these steps to `maccad_preview_plan` in an empty document. The opening measures 12 mm across the flats.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"clocking","kind":"angle","formula":{"text":"15 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"dial","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"rim","shape":"circle","x":3,"y":-4,"radius":16},
      {"id":"hex","shape":"regularPolygon","x":3,"y":-4,"sides":6,
       "inscribedDiameter":12,"angleDegrees":"clocking"}
    ]}},
  {"command":"maccad_get_sketch","arguments":{
    "sketch":"$dial","entity":"$dial.profiles.hex.edgeIDs.0","expectedDegreesOfFreedom":0}},
  {"command":"maccad_extrude","arguments":{"sketch":"$dial","distance":5}}
]
```

Read `items[0].localMM.start` in the sketch inspection step to locate the first vertex. Its angle runs counterclockwise from local +X. Supply a number or angle formula strictly between 0° and 360°. For fixed placement, omit `angleDegrees` and choose `orientation: "vertexRight"` for 0° or `"flatBottom"` for a horizontal lower edge. Omitting both gives a flat bottom.

After applying, you can replace the formula with a fixed 300° angle. In `maccad_edit_sketch_geometry`, use a `setDimension` edit with the `profiles.hex.constraintIDs.angle` ID from the creation receipt, `field: "scalar"` and `value: 300`. To add a clocked polygon to an existing sketch, send its profile in an `addProfile` edit.

#### Rotate a rectangle about its anchor

Pass these steps to `maccad_preview_plan` to make a plate with a rectangular opening. The plate rotates around its center at [3, −4] mm. The opening starts at the same point and extends 10 mm along a bearing of 300°, then 4 mm perpendicular to the left.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"bearing","kind":"angle","formula":{"text":"30 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"outline","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"plate","shape":"rectangle","x":3,"y":-4,"anchor":"center",
       "width":40,"height":32,"angleDegrees":"bearing"},
      {"id":"window","shape":"rectangle","x":3,"y":-4,"width":10,"height":4,"angleDegrees":300}
    ]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$outline","distance":5}}
]
```

Measure `angleDegrees` counterclockwise from sketch +X, strictly between 0° and 360°. Use 300° for −60°. Omit the field to keep the rectangle axis-aligned. With the default `lowerLeft` anchor, the original corner stays fixed even when rotation makes it the rightmost point. A `center` anchor keeps the center fixed.

After applying, change `bearing` to 225° with `maccad_set_parameters`. The plate turns while the opening stays in place. To turn the opening separately, use `setDimension` with its `profiles.window.constraintIDs.angle` ID, `"field":"scalar"` and `"value":120`. To add another angled rectangle to a saved sketch, pass its profile to `addProfile`.

For **rounded rectangles**, `lowerLeft` locates the corner where the two straight edges would meet before rounding. The angle controls the width direction. Leave at least 0.001 mm of straight edge between neighboring arcs on every side.

To compare both anchors, define an angle named `bearing` at 30° and a length named `corner_size` at 3 mm. Use these profiles together on a new sketch.

```json
[
  {"id":"centered","shape":"roundedRectangle","anchor":"center","x":-36,"y":4,
   "width":32,"height":20,"radius":"corner_size","angleDegrees":"bearing"},
  {"id":"corner","shape":"roundedRectangle","anchor":"lowerLeft","x":36,"y":-4,
   "width":32,"height":20,"radius":"corner_size","angleDegrees":"bearing"}
]
```

Change `bearing` to 225° and `corner_size` to 5 mm. The left profile turns around its center at [−36, 4] mm. The right profile swings around the fixed corner at [36, −4] mm. Both keep their 32 × 20 mm overall dimensions along the rotated axes and gain larger corner arcs. The receipt exposes the `radius` and `angle` drivers alongside `anchor`, `width` and `height` in each profile’s `constraintIDs`.

#### Cut a dogbone pocket

Use [dogbone reliefs](sketching.md#cut-a-dogbone-pocket) to let a square-cornered tab sit in a pocket cut with a round tool. On a copy of [Talitha Tab Fixture](../Examples/collections/fixtures.md#188-talitha-tab-fixture), change `cutter_diameter` from 4 mm to 8 mm with [`maccad_edit_parameter`](#edit-a-single-parameter). Apply the ready plan. The four reliefs grow from 2 mm to 4 mm radius while the nominal opening stays **24 × 16 mm**.

In an empty document, pass these steps to `maccad_preview_plan` to cut two pockets 6 mm deep into the underside of a 10 mm plate. The left pocket uses a center anchor. The right one uses the lower-left corner of the nominal rectangle.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"cutter_diameter","kind":"length","formula":{"text":"4 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch","as":"stock","arguments":{
    "plane":"XY","shape":"rectangle","origin":[-40,-20],"width":80,"height":40}},
  {"command":"maccad_extrude","as":"plate","arguments":{"sketch":"$stock","distance":10}},
  {"command":"maccad_create_sketch_geometry","as":"pockets","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"left","shape":"dogboneRectangle","x":-18,"y":0,"anchor":"center",
       "width":24,"height":16,"cutterDiameter":"cutter_diameter"}]}},
  {"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$pockets","edits":[
    {"type":"addProfile","profile":{"id":"right","shape":"dogboneRectangle","x":6,"y":-8,
     "anchor":"lowerLeft","width":24,"height":16,"cutterDiameter":"cutter_diameter"}}]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$pockets","target":"$plate.bodyID","mode":"cut","distance":6}}
]
```

Apply the plan and repeat the diameter change. Check `bodies[0].volumeMM3` in each applied result. The plate volume drops from **27,282.41 mm³** to **26,953.63 mm³**. The straight portion of each 16 mm side shortens from 10.34 mm to 4.69 mm.

Keep both nominal dimensions at least `sqrt(2) × cutterDiameter + 0.001 mm` so a straight segment remains between neighboring semicircles. Each relief passes through the nominal corner and extends beyond the rectangle. The profile is axis-aligned. Omit `angleDegrees` and supply `cutterDiameter` as a length or formula.

The receipt stores the **radius** driver alongside `anchor`, `width` and `height`. To give the left pocket a 6 mm cutter independently, use `profiles.left.constraintIDs.radius` in a [`setDimension` edit](#edit-a-saved-sketch) with `field: "scalar"` and `value: 3`.

#### Cut a T-bone pocket

Use [T-bone reliefs](sketching.md#cut-a-t-bone-pocket) to keep two opposite edges straight for the full length of a tab. In a copy of [Saiph Mortise Plate](../Examples/collections/fixtures.md#194-saiph-mortise-plate), change `cutter` from 4 mm to 6 mm with [`maccad_edit_parameter`](#edit-a-single-parameter). The reliefs reach 3 mm beyond the nominal rectangle while the tab dimensions stay fixed.

To compare both directions in a new document, pass these steps to `maccad_preview_plan`. Both pockets use a 24 × 16 mm tab and a shared cutter diameter.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"cutter","kind":"length","formula":{"text":"4 mm","lengthUnit":"mm"}}]}},
  {"command":"maccad_create_sketch","as":"stock","arguments":{
    "plane":"XY","shape":"rectangle","origin":[-40,-20],"width":80,"height":40}},
  {"command":"maccad_extrude","as":"plate","arguments":{"sketch":"$stock","distance":10}},
  {"command":"maccad_create_sketch_geometry","as":"pockets","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"left","shape":"tBoneRectangle","x":-18,"y":0,"anchor":"center",
       "width":24,"height":16,"cutterDiameter":"cutter"}]}},
  {"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$pockets","edits":[
    {"type":"addProfile","profile":{"id":"right","shape":"tBoneRectangle","x":6,"y":-8,
     "anchor":"lowerLeft","axis":"vertical","width":24,"height":16,"cutterDiameter":"cutter"}}]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$pockets","target":"$plate.bodyID","mode":"cut","distance":6}}
]
```

Apply the plan and increase `cutter` to 6 mm. The left pocket grows from 28 to 30 mm overall width. The right pocket grows from 20 to 22 mm overall height. The remaining plate volume drops from **27,090.41 mm³** to **26,713.42 mm³**.

For horizontal reliefs, allow at least `2 × cutterDiameter + 0.001 mm` of height and one cutter diameter of width. Swap the limits for vertical reliefs. The receipt records `axis` and the four driving constraints. To give the left pocket its own 5 mm cutter, use `profiles.left.constraintIDs.radius` in a [`setDimension` edit](#edit-a-saved-sketch) with `field: "scalar"` and `value: 2.5`.

#### Drive a guide arc with dimensions

Use `shape: "arc"` in `profiles` to create one fully constrained open curve. The center coordinates, radius or diameter, starting angle from local +X and counterclockwise sweep all accept formulas. Both angles must be strictly between 0° and 360°. Use 330° for a start direction of −30°. For an unconstrained arc with a signed sweep or a 0° start, use `type: "arc"` in `entities`.

Pass these steps to `maccad_preview_plan` to sweep a tube along a semicircle. The guide starts at [4, −23, 0] mm and ends at [4, 17, 0] mm.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"guide_diameter","kind":"length","formula":{"text":"40 mm","lengthUnit":"mm"}},
    {"name":"turn","kind":"angle","formula":{"text":"180 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"route","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"bend","shape":"arc","x":4,"y":-3,"diameter":"guide_diameter",
       "startAngleDegrees":270,"sweepDegrees":"turn"}
    ]}},
  {"command":"maccad_create_sketch_geometry","as":"tube","arguments":{
    "pathNormal":{"path":"$route","segment":"$route.profiles.bend.arc","position":"start"},
    "entities":[{"id":"rim","type":"circle","center":[0,0],"radius":2}]}},
  {"command":"maccad_sweep","arguments":{
    "section":"$tube","path":"$route","startSegment":"$route.profiles.bend.arc","wallThickness":0.5}}
]
```

Change `turn` to 190° and `guide_diameter` to 42 mm with `maccad_set_parameters`. The same tube now follows a 21 mm radius past the half turn. Its centerline grows from about 62.83 to 69.64 mm.

`$route.profiles.bend.arc` and `$route.profiles.bend.edgeIDs.0` identify the same curve. Use that ID as `entity` in [Path Pattern](#copy-a-body-along-a-sketch-curve) or as the segment in [Sweep](#sweep-a-section-along-a-route). The construction lines are listed separately in `constructionIDs`. Use the `anchor`, `radius`, `startAngle` and `sweep` IDs under `profiles.bend.constraintIDs` to inspect or edit individual dimensions. An `addProfile` sketch edit returns the same fields.

#### Sketch a belt path

Use `shape: "belt"` to draw a closed, uncrossed path around two pulleys. Two straight runs meet the contact arcs tangentially. These `maccad_preview_plan` steps build a belt 2 mm thick and 6 mm wide. For a complete drive, open [Algedi Belt Drive](../Examples/collections/gears.md#174-algedi-belt-drive).

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"spacing","kind":"length","formula":{"text":"60 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"path","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"drive","shape":"belt","x":0,"y":0,"firstRadius":18,"secondRadius":10,
       "centerDistance":"spacing","side":"right"}
    ]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$path","distance":6,
    "thinWallThickness":2,"thinWallPlacement":"outside"}}
]
```

The first pulley center is at (0, 0) mm and the second at (60, 0) mm. Use `side` of `right`, `left`, `top` or `bottom` to locate the second center along local +X, −X, +Y or −Y. Both radii, the two coordinates and the center distance accept length formulas. Leave at least 0.001 mm between pulley rims.

Check `profiles.drive.pathLengthMM` in the sketch result. It measures about 209.033 mm along the pulley contact surface. [Thin Wall Outside](#extrude-a-thin-wall-or-cut-a-slot-pattern) adds the belt stock outward from that path, keeping the inner face on the pulleys.

Increase `spacing` to 64 mm after applying the plan. Read the solved sketch with `maccad_get_sketch` and sum `lengthMM` for the four IDs in `profiles.drive.edgeIDs`. The contact path grows to about 216.966 mm. Exclude the construction centerline. To edit a radius directly, pass `profiles.drive.constraintIDs.firstRadius` or `secondRadius` as the constraint ID in a scalar `setDimension` edit.

#### Sketch a keyhole slot

Use `keyhole` for a mounting slot with a round entry and a narrower neck. This plan cuts two openings in a 60 × 40 × 3 mm panel. The first slot points up and the second points right. Try the steps in an empty document or open [Phecda Keyhole Panel](../Examples/collections/panels.md#172-phecda-keyhole-panel) to inspect a complete example.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"slide","kind":"length","formula":{"text":"12 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"panel","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"plate","shape":"rectangle","anchor":"center","x":0,"y":0,"width":60,"height":40},
      {"id":"mount","shape":"keyhole","x":-12,"y":-5,"diameter":10,"width":4,"centerDistance":"slide"}
    ]}},
  {"command":"maccad_edit_sketch_geometry","as":"second","arguments":{
    "sketch":"$panel","edits":[{"type":"addProfile","profile":{
      "id":"across","shape":"keyhole","x":8,"y":0,"radius":5,"width":4,"centerDistance":12,"side":"right"}
    }]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$panel","distance":3}}
]
```

The `x` and `y` coordinates locate the head center. Measure `centerDistance` to the center of the round end, which has radius `width / 2`. The first end center is at (−12, 7) mm. Increase `slide` to 14 mm to move it to (−12, 9) mm. The longer opening removes another 24 mm³ of stock.

Use a neck width of at least 0.002 mm and at least 0.001 mm less than the head diameter. Set the center distance at least 0.001 mm beyond the head radius. All five lengths accept formulas.

The first sketch step returns `profiles.mount`. Its `edgeIDs` identify the first wall, end arc, return wall and head arc in order. The `constructionIDs` identify the centerline and end diameter. Under `constraintIDs`, use `anchor` to edit `x` or `y` and the scalar IDs `radius`, `width` or `centerDistance` to resize the slot. The head always uses a radius constraint, even when created with `diameter`.

To lengthen only the second slot, insert this step before Extrude. For an existing sketch, substitute the saved sketch and constraint IDs for the plan references.

```json
{"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$panel","edits":[
  {"type":"setDimension","constraint":"$second.profiles.across.constraintIDs.centerDistance","field":"scalar","value":14}
]}}
```

#### Sketch an arc slot

Pass this profile in `maccad_create_sketch_geometry` or use it as the `profile` of an `addProfile` edit. The centerline starts at 330° (equivalent to −30°), crosses +X and ends at 90°. Both angles are counterclockwise and must be strictly between 0° and 360°.

```json
{"id":"track","shape":"arcSlot","x":3,"y":-2,"pathRadius":20,"width":6,"startAngleDegrees":330,"sweepDegrees":120}
```

The inner and outer arcs have radii of 17 and 23 mm. Two semicircles of radius 3 mm close the ends. Supply `"radius":3` in place of `"width":6` to dimension a cap directly. Keep the cap radius smaller than the path radius. For sweeps over 180°, leave enough space between the caps to avoid contact or overlap.

All six dimensions accept formulas. For example, define a length named `gap` and set `"width":"gap"`. Changing `gap` from 6 to 8 mm grows each cap radius from 3 to 4 mm while the centerline stays fixed. Use `profiles.track.constraintIDs` to look up `anchor`, `pathRadius`, `radius`, `startAngle` and `sweep` in `maccad_get_sketch`.

#### Sketch a D shaft or double-D bore

Use these arguments in `maccad_create_sketch_geometry` with the document and revision. Extruding the sketch produces a D-shaped hub with a double-D bore. To cut the double-D opening into an existing extruded hub, add the bore profile to its original sketch using `addProfile`.

```json
{
  "plane":"XY",
  "entities":[],
  "profiles":[
    {"id":"hub","shape":"shaft","x":2,"y":-3,"radius":12,"flat":"top","flatOffset":9},
    {"id":"bore","shape":"shaft","x":2,"y":-3,"diameter":12,"flat":"left","flatOffset":4,"doubleFlat":true}
  ]
}
```

The hub's flat lies 9 mm above its center. The bore's two vertical flats are 8 mm apart. Keep `flatOffset` at least 0.001 mm from both the center and the circular rim. For a single flat, the distance across the section perpendicular to the flat equals the radius plus the offset. For two opposing flats it equals twice the offset.

To control the bore with named lengths, use `"diameter":"shaft_diameter","flatOffset":"across_flats / 2"`. Changing `across_flats` from 8 to 9 mm moves each flat 0.5 mm away from the center. The center coordinates also accept formulas. Look up the `anchor`, `radius` and `flatOffset` drivers under `profiles.bore.constraintIDs`.

#### Sketch a keyed shaft and matching hub

Use these arguments in `maccad_create_sketch_geometry` to draw two parts side by side. Extrude the sketch 8 mm. The first profile makes a 20 mm shaft with a recessed seat. The profile inside the hub cuts a 20 mm bore with a slot projecting into the hub. When the axes and slots line up, the two floors leave space for a 6 × 6 mm key.

```json
{
  "plane":"XY",
  "entities":[],
  "profiles":[
    {"id":"seat","shape":"keyway","x":0,"y":0,"diameter":20,"width":6,"offset":7},
    {"id":"hub","shape":"circle","x":32,"y":0,"radius":16},
    {"id":"bore","shape":"keyway","x":32,"y":0,"radius":10,"width":6,"offset":13}
  ]
}
```

Measure `offset` from the circle center toward the chosen side. With radius `r` and width `w`, the slot walls meet the circle at a distance of `sqrt(r² − (w/2)²)` along that direction. For a shaft, place the floor at least 0.001 mm closer to the center than this distance. For a bore, extend it at least 0.001 mm beyond the radius. Keep the width and offset positive and leave at least 0.001 mm between the width and the diameter.

To drive both parts with named lengths, set `shaft_diameter` to 20 mm, `key_width` to 6 mm and `seat_depth` to 3 mm. Give both profiles `"diameter":"shaft_diameter"` and `"width":"key_width"`, removing the bore's `radius`. Use `"offset":"shaft_diameter / 2 - seat_depth"` for the shaft and `"offset":"shaft_diameter / 2 + seat_depth"` for the bore. Changing `seat_depth` to 3.5 mm increases the space between the floors to 7 mm. These dimensions are nominal and include no allowance for fit.

For an existing hub, add the bore to its sketch with an `addProfile` edit. The receipt lists `anchor`, `radius`, `width` and `offset` under `profiles.bore.constraintIDs`. Use these IDs with `setDimension` to edit the profile.

#### Turn a keyway

Open a copy of [Celaeno Keyed Rotor](../Examples/collections/hardware.md#187-celaeno-keyed-rotor). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `key_angle` from 25° to 115° and apply the ready plan. The shaft seat and hub slot turn a quarter revolution together.

For a [custom keyway angle](sketching.md#turn-a-keyway), omit `side` and set `angleDegrees` to a number or formula strictly between 0° and 360°. Measure counterclockwise from sketch +X toward the floor midpoint. To point along +X, use `"side":"right"` alone.

To link the two profiles in the preceding example, pass these steps to `maccad_preview_plan` in an empty document.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"key_angle","kind":"angle","formula":{"text":"25 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"parts","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"seat","shape":"keyway","x":0,"y":0,"diameter":20,"width":6,"offset":7,"angleDegrees":"key_angle"},
      {"id":"hub","shape":"circle","x":32,"y":0,"radius":16},
      {"id":"bore","shape":"keyway","x":32,"y":0,"radius":10,"width":6,"offset":13,"angleDegrees":"key_angle"}]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$parts","distance":8}}
]
```

Apply the plan and set `key_angle` to 115°. Call [`maccad_get_sketch`](#inspect-a-solved-sketch) with the second step's `featureID` as `sketch`. The second edge in each keyway's `edgeIDs` is the floor. Average its `localMM.start` and `localMM.end` coordinates. Expect **[−2.958, 6.344] mm** for the shaft and **[26.506, 11.782] mm** for the hub.

To turn only the hub slot, use `profiles.bore.constraintIDs.angle` in a [`setDimension` edit](#edit-a-saved-sketch) with `field: "scalar"` and `value: 295`. This puts the slot on the opposite side and leaves the shaft at 115°. Set `formula: "key_angle"` on the bore angle to link the parts again.

#### Sketch a splined shaft or bore

Pass these arguments to `maccad_create_sketch_geometry` and extrude the sketch 8 mm. The shaft has eight evenly spaced teeth, a 24 mm root diameter and a 30 mm tip diameter. The first tooth points along +X. Each tooth has parallel flanks 4 mm apart, a circular tip and a circular root between neighboring teeth.

```json
{
  "plane":"XY",
  "entities":[],
  "profiles":[
    {"id":"drive","shape":"splinedShaft","x":0,"y":0,
     "rootRadius":12,"tipRadius":15,"width":4,"teeth":8}
  ]
}
```

For a matching bore, use the same profile as a cutter or add it inside the hub's original sketch with an `addProfile` edit. Identical profiles give a nominal fit with zero clearance.

Keep `tipRadius` at least 0.001 mm above `rootRadius`. To prevent neighboring teeth from touching, choose a width from 0.001 mm through `2 × rootRadius × sin(π / teeth) − 0.001` mm. For the example above the upper limit is about 9.18 mm.

All five lengths accept formulas, including the center coordinates. For example, define `tooth_width` as 4 mm and use `"width":"tooth_width"`. Increasing it to 5 mm moves both flanks of each tooth outward by 0.5 mm and preserves the root and tip diameters. The receipt reports the fixed count in `profiles.drive.teeth` and the driver IDs under `profiles.drive.constraintIDs` as `anchor`, `rootRadius`, `tipRadius`, `width` and optionally `angle`. Use these IDs with `setDimension`. To change the tooth count, create a new profile.

#### Turn a splined shaft

Open a copy of [Alzirr Indexed Coupling](../Examples/collections/hardware.md#186-alzirr-indexed-coupling). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `clocking` from 12° to 32° and apply the ready plan. The shaft and socket turn 20° together. Each tooth stays aligned with its opening.

Use [`angleDegrees`](sketching.md#turn-a-splined-shaft) to set the first tooth's centerline counterclockwise from sketch +X. Enter a number or angle formula strictly between 0° and 360°. Omit the field to point the first tooth along +X.

For a nominal fit with zero clearance, pass these steps to `maccad_preview_plan` in an empty document. The second sketch places the same spline inside a 40 mm circle to form the socket.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"clocking","kind":"angle","formula":{"text":"12 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"shaft","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"drive","shape":"splinedShaft","x":0,"y":0,"rootRadius":12,"tipRadius":15,"width":4,"teeth":8,"angleDegrees":"clocking"}]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$shaft","distance":8}},
  {"command":"maccad_create_sketch_geometry","as":"socket","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"rim","shape":"circle","x":0,"y":0,"radius":20},
      {"id":"drive","shape":"splinedShaft","x":0,"y":0,"rootRadius":12,"tipRadius":15,"width":4,"teeth":8,"angleDegrees":"clocking"}]}},
  {"command":"maccad_extrude","arguments":{"sketch":"$socket","distance":8}}
]
```

Apply the plan and change `clocking` to 32°. To check either sketch, call [`maccad_get_sketch`](#inspect-a-solved-sketch) with its `featureID` as `sketch` and `profiles.drive.edgeIDs[1]` as `entity`. For this tip arc, `startAngleDegrees + sweepDegrees / 2` gives the first tooth's direction. The other seven teeth follow at 45° intervals.

To turn only the shaft, pass its `profiles.drive.constraintIDs.angle` to [`maccad_edit_sketch_geometry`](#edit-a-saved-sketch) in a `setDimension` edit with `field: "scalar"` and `value: 347`. This replaces the shaft's formula with a fixed angle one tooth pitch behind 32°. The socket still follows `clocking`.

### Edit a saved sketch

Call `maccad_edit_sketch_geometry` with the current revision, a finished `sketch` ID, and an ordered `edits` list. Use the stable IDs in the sketch's native record from `maccad_get_model` or the receipts from a previous plan step. Each edit uses a `type`. Apply commits the sketch and all affected solids in one Undo step. Canceling a preview leaves the document unchanged.

| Edit type | Fields |
| --- | --- |
| `setDimension` | `constraint`, `field` (`scalar`, `x`, or `y`), and `value`, `formula`, or both |
| `setConstruction` | `entity`, `construction` |
| `addConstraint` | `definition` with the same fields as a new sketch constraint. Use stable entity IDs in its references. |
| `removeConstraint` | `constraint` |
| `deleteEntities` | `entities`, an array of stable entity IDs |
| `projectFaceBoundary` | `face`, with optional `construction` |
| `replaceFaceBoundary` | `face` and all projected `entities` in the matching boundary |
| `detachProjections` | `entities`, the projected IDs to make independent |

Absolute dimensions use millimeters or degrees. A literal replaces the formula on that field. A formula by itself uses the accepted value as its initial value. Changing one coordinate of Fix Point preserves the other coordinate and its formula. Relations use the native reference rules and protect projection anchors. Deleting geometry follows the sketch's native dependency cascade. Each cascade reports deleted entity, constraint, outline, pattern, and mirror IDs in `deletions`.

Use `maccad_plan_status` to review the downstream geometry before Apply. Invalid relations and broken downstream features fail the preview at the edit that caused them. The sketch keeps its feature ID and support. A new constraint's local alias maps to its saved ID in `constraintIDs`.

### Resize an existing rectangle

To [enlarge the pocket in Face-Offset Fixture](../Examples/collections/start.md#enlarge-the-pocket-on-example-13), find **Pocket Profile** with `maccad_get_model`. Pass this edit alone in `edits` to `maccad_edit_sketch_geometry` with the document, revision and sketch ID.

```json
[{"type":"resizeRectangle","widthMM":21,"heightMM":26}]
```

Supply both dimensions in millimeters. If several rectangles qualify, include `entity` with one edge ID from `maccad_get_sketch`. The preview reports `rectangleResize.beforeMM`, `afterMM`, the four `edgeIDs` and `changedLengthIDs`. Check the rebuilt body before applying. The command preserves fixed anchors and refuses to overwrite named parameter links. For linked dimensions, change the parameter directly. Use four whole, axis-aligned lines without nested or shared boundaries.

### Copy constrained sketch geometry

Use `copyGeometry` as the only edit in a `maccad_edit_sketch_geometry` step. Give the destination sketch ID in `sketch`, supply the selected source entity IDs, and use `translationMM` for an XY shift in local sketch coordinates. Omit `sourceSketch` to copy within the destination. Supply another solved sketch in the same document to transfer a profile across planes. This uses the desktop paste rules without accessing the system clipboard.

For [First Plate](../Examples/collections/start.md#copy-a-parameter-driven-bore-on-example-01), start with the constrained bore from step 1 of the exercise. Read the circle ID with `maccad_get_sketch`. Use this edit to place a second bore 36 mm to its right.

```json
{"type":"copyGeometry","entities":["<circle ID>"],"translationMM":[36,0]}
```

The preview’s `copy` object maps original IDs to new IDs in `entityIDs`, `constraintIDs` and `outlineIDs`. Inspect `formulaCount`, `omittedConstraints` and the detached projection, pattern, mirror and offset counts. Only constraints internal to the selection travel with it. A complete outline offset keeps its link. Coordinate formulas include the new displacement. The copied curves have their own identities and can share named parameters with the originals.

Apply the plan. Repeat with both circle IDs and `translationMM` of `[0,20]`. Check the four bores after changing the plate thickness. A coincident duplicate fails during preview.

### Repeat curves in a saved sketch

Use `maccad_edit_sketch_geometry` to add a linked pattern. Select whole source curves. Counts include the original. Each layout field accepts a number or a formula string. Lengths are in millimeters and sweeps are in degrees. For a full turn, MacCad spaces the copies evenly. On a partial turn, the last copy sits at the end of the sweep.

These edits reproduce [Carina](../Examples/collections/clocks.md#42-carina-index-dial) on two separate sketches. Create the named parameters first. Use the aliases returned by your sketch creation steps.

```json
[
  {"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$slots","edits":[{"type":"circularPattern","entities":["$slots.entityIDs.l0","$slots.entityIDs.l1","$slots.entityIDs.l2","$slots.entityIDs.l3"],"layout":{"instances":"divisions","centerX":0,"centerY":0,"sweep":360}}]}},
  {"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$ports","edits":[{"type":"rectangularPattern","entities":["$ports.entityIDs.port"],"layout":{"columns":6,"rows":6,"columnSpacing":"grid_pitch","rowSpacing":"grid_pitch"}}]}}
]
```

Inspect `patterns` in the result. Each pattern includes `patternID`, `type`, `layout`, `sourceIDs` and ordered `copyIDs`. To change a layout, use its `patternID` in place of `entities`. Copy the returned `layout` and change the desired fields to keep formulas on the others. The [rectangular grid angle](#rotate-a-rectangular-sketch-pattern) is optional. Use `detachPattern` with `patternID` to keep the curves as independent geometry, or `removePattern` to keep only the sources. Review the rebuilt solids before Apply.

### Rotate a rectangular sketch pattern

Open a copy of [Rukbat Vent Panel](../Examples/collections/panels.md#196-rukbat-vent-panel). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `slant` from 15° to −15°. The [grid](sketching.md#rotate-a-rectangular-sketch-pattern) tilts the other way. The original stays put and every vent keeps its orientation.

In an empty document, pass these steps to `maccad_preview_plan`. A positive `layout.angleDegrees` turns both spacing directions counterclockwise from the sketch axes. The negative row spacing places the second row below the first in the rotated grid.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"slant","kind":"angle","formula":{"text":"15 deg","lengthUnit":"mm"}}]}},
  {"command":"maccad_create_sketch_geometry","as":"vents","arguments":{"plane":"XY","entities":[
    {"id":"bar","type":"line","start":[2,3],"end":[5,3]}]}},
  {"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$vents","edits":[
    {"type":"rectangularPattern","entities":["$vents.entityIDs.bar"],
     "layout":{"columns":2,"rows":2,"columnSpacing":10,"rowSpacing":-8,"angleDegrees":"slant"}}]}}
]
```

Apply the plan and call `maccad_get_sketch` with the sketch ID and `list: "patterns"`. The first item's `angleDegrees` is **15** and `layout.angleDegrees` is **"slant"**. Use its first `copyIDs` entry as `entity` with `list: "entities"`. The copy starts near [11.659, 5.588] mm and stays horizontal. Change `slant` to 0° and then −15°. Its start moves through [12, 3] to [11.659, 0.412] mm.

Use a number from −360 to 360 degrees or an angle formula. Omitting `angleDegrees` on creation gives an unrotated grid. On a `patternID` edit, supplying just `columns`, `rows`, `columnSpacing` and `rowSpacing` preserves the current angle and its formula. Pass a numeric `angleDegrees: 0` to remove the binding and straighten the grid.

### Mirror sketch curves

Use `mirror` in `maccad_edit_sketch_geometry` with a straight line as `axis` and distinct source `entities` from the same sketch. Leave the axis out of the sources. This step reflects one opening across a construction line.

```json
{"command":"maccad_edit_sketch_geometry","as":"pair","arguments":{"sketch":"$ports","edits":[{"type":"mirror","axis":"$ports.entityIDs.axis","entities":["$ports.entityIDs.throat"]}]}}
```

The default linked mirror follows the original curves and axis. Inspect `mirrors` for `mirrorID`, `axis`, ordered `sourceIDs` and corresponding `copyIDs`. To change the axis, use `replaceMirrorAxis` with `mirrorID` and the new `axis`. The reflected entities keep their IDs. Use `removeMirror` with the ID to drop the copies.

- **Detach a link.** Use `detachMirror` with `mirrorID` to keep the reflected geometry at its current dimensions. Try the two bore sizes in [Gemini](../Examples/collections/fixtures.md#43-gemini-port-bridge).
- **Copy constraints at creation.** Set `linked: false` on `mirror` to create independent curves with compatible constraints and formulas. Include every curve needed by those constraints. A copied named radius still follows that parameter. Inspect `independentMirrors` for maps from original to copied entity and constraint IDs.

### Offset a closed sketch outline

Use `offsetOutline` in `maccad_edit_sketch_geometry`. Select one `entity` on the closed boundary. Supply a positive `distance` in mm or as a length expression. Use `outward: false` for an inset. The following step creates the inner boundary of the [Gemini rim](../Examples/collections/fixtures.md#widen-the-perimeter-rim) before extrusion.

```json
{"command":"maccad_edit_sketch_geometry","as":"edge","arguments":{"sketch":"$lip","edits":[{"type":"offsetOutline","entity":"$lip.entityIDs.seg0","distance":"rim_width","outward":false}]}}
```

The default link follows its source and the named dimension. Read `outlines` for the `outlineID`, direction, distance, seed entity and corresponding source and copy IDs.

- Use `editOutline` with `outlineID`, `distance` and `outward` to replace the offset while retaining curve IDs. A collapsed boundary fails preview.
- Use `detachOutline` with `outlineID` to release the copied curves. Use `removeOutline` to delete them and review the dependent geometry in `deletions`.
- Set `linked: false` at creation to get independent copies. A circle can carry compatible radius, center and distance formulas. For independent line and arc boundaries use a distance without parameter names. See `independentOutlines` for the new curve IDs.

### Transform sketch curves

Use `translate`, `rotate` and `scale` in `maccad_edit_sketch_geometry`. Select whole curves by ID. Use coordinates in the local sketch plane, millimeters for length and degrees for rotation. The default pivot is the sketch origin. Edits run in order. This plan step uses the source IDs from a circular pattern receipt to reshape all [Carina windows](../Examples/collections/clocks.md#angle-the-index-windows).

```json
{"command":"maccad_edit_sketch_geometry","arguments":{"sketch":"$slots","edits":[
  {"type":"translate","entities":"$windows.patterns.0.sourceIDs","translationMM":[0.5,0]},
  {"type":"rotate","entities":"$windows.patterns.0.sourceIDs","angleDegrees":35,"pivotMM":[47,0]},
  {"type":"scale","entities":"$windows.patterns.0.sourceIDs","factor":1.2,"pivotMM":[47,0]}
]}}
```

Here `$slots` is the source sketch and `$windows` is the result of adding its circular pattern. For a saved sketch, take the IDs from its pattern’s `sourceIDs`. The original IDs survive a transform. Compatible dimensions and formulas follow the changed geometry. Linked offsets keep their authored distances. Select the complete source boundary of an offset and release projections before moving them. If a constraint prevents a move, review that constraint before trying again.

### Round or bevel a sketch corner

Choose two straight profile lines meeting at a corner. Use their ordered IDs in `entities`. A fillet takes a `radius`. For a chamfer, specify `firstSetback` along the first line and optionally `secondSetback` along the second line. Omitting the second uses equal setbacks. Each field accepts millimeters or a length expression.

For [First Plate](../Examples/collections/start.md#finish-opposite-corners-on-example-01), use the four line IDs in **Dimensioned Rectangle** from `maccad_get_model`. Call `maccad_edit_sketch_geometry` with the live document, revision, sketch ID and these edits.

```json
[
  {"type":"filletCorner","entities":["<top>","<left>"],"radius":12},
  {"type":"chamferCorner","entities":["<bottom>","<right>"],"firstSetback":15,"secondSetback":8}
]
```

Review `corners` in the preview. Each entry lists the new `entityID`, the ordered source lines, the two `removedSpansMM`, the new driving `constraintIDs` and any `releasedConstraints` with their formulas. Use the returned dimension IDs for subsequent `setDimension` edits.

Changing the outer boundary can give a New Body extrusion a new identity. Check the sketch edit’s `inactiveBodyIDs` and `newBodyIDs` before referencing that body again. A later step in the same plan can use `$corners.newBodyIDs.0` if the step has alias `corners` and produced one new body. Review the rebuilt solid and apply or cancel.

### Trim and extend sketch curves

In [Vesper Inlay Gauge](../Examples/collections/inspection.md#44-vesper-inlay-gauge), find **Inlay layout** with `maccad_get_model`. Pass its sketch ID, current revision, document and these ordered `edits` to `maccad_edit_sketch_geometry`. Substitute the bottom and top line IDs from the sketch.

```json
[
  {"type":"trim","entity":"<bottom>","nearMM":[53,-23]},
  {"type":"extend","entity":"<top>","endpoint":"end"}
]
```

`trim` removes the span containing the selected point in sketch coordinates. It works on lines, arcs, circles and splines. `extend` follows a line or arc from its `start` or `end` to the first unambiguous boundary. Linked and projected curves can serve as boundaries.

Inspect `spanEdits` before applying. Each entry reports the removed or added curve in `spanMM`, surviving `retainedIDs`, accepted `joints` and any `releasedConstraints` with their formulas. Cancel to preserve the original. In Vesper, both changes span 10 mm and create coincident endpoints. Extrude the repaired profile 3 mm as a new body, then use `maccad_measure` with `kind` set to `clearance` against each locator. Expect 1 mm and zero overlap.

### Add a missing closing edge

For [Argo Transfer Link](../Examples/collections/hardware.md#45-argo-transfer-link), pass the ID of **Transfer link** with the current document and revision to `maccad_edit_sketch_geometry`. Use `"edits":[{"type":"closeGap"}]` as a separate step. MacCad finds two open ends on one continuous line or arc chain, skips construction geometry and checks that a straight closure makes a single region and a valid solid.

Review `closingEdge.startMM` and `closingEdge.endMM`. In Argo these are (−32, −12) and (32, −12) in either order. The receipt gives the new line's `entityID` and both coincident `constraintIDs`. To extrude in the same preview, name the edit step `fixed` and use `"sketch":"$fixed"` with `"distance":6` in the following `maccad_extrude` step. Apply or cancel both changes together.

### Add geometry to a saved sketch

Use `addGeometry` in `maccad_edit_sketch_geometry` to add points, lines, circles, arcs or splines to the existing sketch. Each entry in `geometry` uses the same fields as an entity in `maccad_create_sketch_geometry`, including optional `construction`. Give each new entity a unique alias. Later `addConstraint` edits in this call can mix these aliases with persistent IDs from the original sketch.

After [closing and extruding the Argo link](../Examples/collections/hardware.md#45-argo-transfer-link), read the two arc IDs from **Transfer link** with `maccad_get_model`. Replace the placeholders in this `edits` array. Identify each arc by its center.

```json
[
  {"type":"addGeometry","geometry":[
    {"id":"left","type":"circle","center":[-32,0],"radius":5},
    {"id":"right","type":"circle","center":[32,0],"radius":5}
  ]},
  {"type":"addConstraint","definition":{"id":"leftAxis","type":"concentric","references":[{"entity":"left","role":"entity"},{"entity":"<left arc>","role":"entity"}]}},
  {"type":"addConstraint","definition":{"id":"rightAxis","type":"concentric","references":[{"entity":"right","role":"entity"},{"entity":"<right arc>","role":"entity"}]}},
  {"type":"addConstraint","definition":{"id":"pair","type":"equalRadius","references":[{"entity":"left","role":"entity"},{"entity":"right","role":"entity"}]}},
  {"type":"addConstraint","definition":{"id":"size","type":"radius","references":[{"entity":"left","role":"entity"}]}}
]
```

The preview maps aliases to persistent IDs in `entityIDs` and `constraintIDs`. Check the rebuilt link volume of **10,987.858 mm³**. After Apply, use the returned `constraintIDs.size` in a `setDimension` edit with `field` set to `scalar` and `value` set to 6. Both bores enlarge together and the volume falls to **10,573.168 mm³**. [See the result](../Examples/collections/hardware.md#bore-both-ends-of-the-link).

### Project a single edge

To [move the opening in Argo](../Examples/collections/hardware.md#move-one-opening-between-bearing-seats), first close the link and extrude its blank. Read each seat's circular edges with `maccad_get_topology` using `kind` set to `edge`, `filter` set to `{"curve":"circle"}` and `beforeFeatureID` set to the **Transfer link** sketch ID. Choose the 5 mm radius rim with center Z = 20 mm on each seat. Use the returned historical `selector` as `edge` in `maccad_edit_sketch_geometry`.

```json
{"type":"projectEdge","id":"bore","edge":{"body":"<Seat 1>","featureID":"<writer>","reference":"<rim>"},"construction":false}
```

The preview returns `entityIDs.bore`. Apply, refresh the revision, then use that same ID with the other rim.

```json
{"type":"replaceEdge","entity":"<bore ID>","edge":{"body":"<Seat 2>","featureID":"<writer>","reference":"<rim>"}}
```

A replacement preserves the projected entity ID. Use `construction: true` when adding a guide. A subsequent `addConstraint` in the same call can refer to the new alias alongside an editable curve. To stop following the source, pass the projected ID in `entities` to `detachProjections`.

### Project and repair a face boundary

Use `maccad_create_sketch_geometry` with a plane or support, a `boundaryFace` selector and `entities: []` to start a sketch from a parallel face with its openings. To add the same geometry to an existing sketch use `projectFaceBoundary` with `face` in `maccad_edit_sketch_geometry`. Review the plan's `projectedEntityIDs`. A saved sketch also records these IDs in its inputs with `role: "projection"` and `entityId`.

On [Eclipse](../Examples/collections/products.md#30-eclipse-aperture-stack), use the ID of **Upper linked outline** as `sketch`. Send a `replaceFaceBoundary` edit with all 25 projected IDs in `entities` and the **Base aperture plate** body's `start` cap as `face`. The order of the IDs is immaterial. Check the preview before Apply. Missing curves, extra openings, duplicate links and changes to the projected outline fail before the model changes.

Send `detachProjections` with the same IDs to release the whole outline in one plan. After Apply the guide's [parameter exercise](sketching.md#replace-or-detach-a-linked-boundary) leaves the upper aperture unchanged.

### Trace and verify a photograph

Use the full catalog or `--mcp --mcp-mode headless --mcp-tools spatial`. Call `maccad_examples` with `{"action":"open","example":359}` for a copy of [Galileo Ground Glass](photo-references.md). Include the open `document` in every document call. Supply the latest numeric `revision` on every trace call and every reference edit, including previews. The examples below show action arguments only.

1. Call `maccad_photo_reference` with `{"action":"status"}`. Read the XY and XZ reference IDs, the calibration pins and the resolved **Mount pitch** readings. Pass `referenceID` and `includeImage:true` for the oriented bitmap. Prefer status for a compact summary. The full native manifest returned by `maccad_get_model` includes embedded photo data.
2. Call `maccad_photo_trace` with `{"action":"analyze","referenceID":"XY_ID","includePoints":true}`. The first two loops are rounded rectangles, followed by four bores. Use the returned zero-based indices and repeat the same settings on subsequent calls. Use `threshold` in 0–1 or omit it for automatic contrast. Use `dark:false` for a bright part, `minimumPixel` and `maximumPixel` for a crop, `minimumAreaMM2` to filter noise, `toleranceMM` to change the fit or `smooth:true` for spline fitting.
3. Preview a fitted ring using the aperture as the opening. Use `maccad_photo_trace` with the arguments below. The response lists the evaluated features. To commit, repeat with `preview:false`. One undo removes the entire operation.

```json
{"action":"create","preview":true,"referenceID":"XY_ID","indices":[1],"mode":"ring","clearanceMM":0.25,"wallMM":2,"depthMM":3}
```

Other modes are `sketch`, `plate`, `caseShell`, `pocket` and `adapter`. Shells and pockets also accept `floorMM`. See [how selection and clearance work](photo-references.md#trace-and-build).

4. For the original **Adapter plate**, use its body ID from the open model. Call `maccad_photo_trace` with the following arguments. Expect about 0.99966 overlap at 0.08 mm grid spacing. Use `action:"overlay"` and a new absolute PNG `path`, or `action:"template"` and a new absolute PDF `path`. Both exports return the comparison. Omit `bodyIDs` to project every visible body. Temporary hiding and isolation apply to previews and exports. Explicitly selecting a hidden body returns an error. Keep the same trace settings, visible selection and resolution across calls to reuse the comparison. Change `edgeToleranceMM` to recolor the overlay without recalculating distances.

```json
{"action":"compare","referenceID":"XY_ID","bodyIDs":["ADAPTER_BODY_ID"],"resolution":1200,"edgeToleranceMM":0.3,"includeImage":true}
```

5. Reconstruct one point on the inner wall of the upper-left hole with `maccad_photo_reference`. The result is [−38, 30, 2.5] mm. For `action:"wire"`, pass `stations` as an array of sample arrays. Use the four pixel pairs below, preview the open path and inspect each residual. The default `maximumErrorMM` is 0.5. Repeat with `preview:false` to create the editable 3D sketch. Use `closed:true` for closed paths.

```json
{"action":"landmark","samples":[{"referenceID":"XY_ID","pixel":[220,180]},{"referenceID":"XZ_ID","pixel":[220,75]}]}
```

| XY pixel | XZ pixel | Expected world point in mm |
| --- | --- | --- |
| 220, 180 | 220, 100 | −38, 30, 0 |
| 220, 180 | 220, 75 | −38, 30, 2.5 |
| 980, 180 | 980, 75 | 38, 30, 2.5 |
| 980, 180 | 980, 100 | 38, 30, 0 |

For a new image use `maccad_photo_reference` with `action:"inspect"` and its absolute `path`. Work in the returned upright pixel size with the origin at the top left. Here is an import for the [synthetic target](../Examples/references/359-galileo-plate.png).

```json
{"action":"import","path":"/absolute/path/359-galileo-plate.png","name":"Adapter","plane":"XY","points":[[0,0],[1200,0],[1200,960],[0,960]],"widthMM":120,"heightMM":96,"originMM":[-60,48,0]}
```

For a two-pin scale use only the first two points and omit `heightMM`. Use `update` with `referenceID` to change calibration, `opacity` or `visible`, `map` with `points` to obtain world coordinates, or `align` with `pixel` and `originMM` to move a datum.

Use `measure` with a common `name`, `source:"photo"`, `referenceID`, two pixel `points` and positive `uncertaintyMM`. For a `known` or `caliper` reading supply `valueMM` and `uncertaintyMM` without image picks. Inspect `resolved` for conflicts. Use `removeMeasurement` with `measurementID` before `remove` with the linked `referenceID`.

The [headless exercise](../Scripts/verify-photo-tools.py) covers all six creation modes. The [Galileo exercise](../Scripts/verify-galileo-back.py) checks the paired views, mechanism and exports.

### Build a spatial sweep

Use the full catalog or launch MacCad 0.22.0 with `--mcp --mcp-tools spatial`. Call `maccad_new_document`. Supply the open `document` and current `revision` alongside the fields in each example. These are individual tool calls. To check a result first, add `preview: true`. A preview leaves the revision unchanged. Use the committed response’s revision for the next edit.

Call `maccad_sketch_3d` with the [Lira supply route](../Examples/collections/surface.md#253-lira-spatial-routes).

```json
{
  "name": "Supply · 3D route",
  "smooth": true,
  "stations": [
    {"point":[0,0,0]}, {"point":[25,0,0],"relation":"x","length":25},
    {"point":[51,0,18]}, {"point":[52,18,55]}, {"point":[58,49,76]},
    {"point":[89,72,80]}, {"point":[126,72,80]}
  ]
}
```

Read `stationsMM` and `sampledLengthMM`. A station accepts an XYZ `point`, optional Hermite `tangent` and an incoming chord `length` in millimeters. The `relation` values are `free`, `x`, `y`, `z`, `xy`, `xz`, `yz`, `parallel`, `perpendicular` and `angle`. To replace one station, send the same `featureID`, a one-based `stationNumber` and the full replacement `station`. To replace the route, send the complete station list and settings.

Call `maccad_spatial_loft` with the returned sketch feature ID in place of `PATH_ID`.

```json
{"name":"Water pipe","sources":["PATH_ID"],"profile":"circle","width":10,"wall":1.1}
```

Expect a `bodyID`, a separate sweep `featureID` and about **6,592 mm³** in `volumeMM3`. Use the body ID with `maccad_set_body` to give it the `copper` appearance. Supply the sweep ID alone with document and revision to read its design and sources. Add individual values to change them. Switching profile resets the profile settings. Replacing the sketch instead rebuilds the dependent tube.

- For a vane, use `profile: "rectangle"`, `width: 17`, `height: 5`, `endScale: 0.65` and `twistDegrees: 125`. For a custom section use `profile: "polygon"` and a `polygon` array of XY pairs. Optional `up` is the initial transverse vector in XYZ.
- For a [guided loft](solid-modeling.md#loft-between-tilted-sections), create matching planar sections with `closed: true` and `smooth: false`. Set `profile: "sections"`, list section IDs first in `sources`, append up to eight smooth rail IDs and specify `railCount`. Leave `ruled` off when using rails. Without rails, `matchCorners: true` aligns the seam and matches unequal vertex counts by splitting edges.

### Adjust a blade at an intermediate section

On a copy of [Vento](../Examples/collections/flow.md#263-vento-impeller), get the **Blade 01** ID from `maccad_get_model`. Call `maccad_spatial_loft` with `document`, `revision` and `featureID`. In `design.controls`, change the first scale from **2.15** to **1.45**. Send the entire updated array alongside the same three fields. Compare the returned volume and repeat without preview to commit.

```json
{
  "preview": true,
  "controls": [
    {"fraction": 0.26, "scale": 1.45, "twistDegrees": 12},
    {"fraction": 0.68, "scale": 1.94, "twistDegrees": 35}
  ]
}
```

Use `controls: []` to remove intermediate sections. For a new blade choose `profile: "sketch"` and put the open path ID first in `sources`, followed by a closed straight-sided profile ID. Set `up` to an XYZ direction and `fixedUp: true` to hold its projection. Use `clearUp: true` to return to automatic orientation. The `ellipse` profile takes major and minor diameters in `width` and `height`. To make a hollow rectangular duct, set `profile: "rectangle"` with positive `wall`.

### Replay the modeling exercises

From the repository root, run the [example check](../Scripts/verify-spatial-examples.py) against the installed app. It edits disposable copies of examples 259–269, checks the geometry and verifies that edits and body IDs survive saving and reopening. Append individual numbers such as `259 263` to run a subset.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-spatial-examples.py /Applications/MacCad.app/Contents/MacOS/MacCad
```

### Inspect a bent tube

On a copy of [Savona](../Examples/collections/transport.md#259-savona-intercooler), find **Primary route** in the manifest. Use `maccad_sketch_3d` with just `document`, `revision` and the sketch `featureID` to inspect its current definition. `sketch.stations` contains the editable inputs. `stationsMM` gives the solved intersections. For a straight-leg path, `schedule.lengthMM` gives the sum of tangent runs and circular arcs. `schedule.legs` includes endpoints, lengths, and the bend center and normal when present.

1. Copy the second item in `sketch.stations`. Change only its `bendRadius` to **13**. Pass the resulting object as `station` and specify `stationNumber: 2`. Preview, check the new centerline length of **964.814 mm**, then apply without the preview flag.
2. For related dimensions, use `reference` to select an earlier leg by the one-based station number at its end. Omit it for the preceding leg. Use `equalLength: true` in place of `length`. For a driven turn use `relation: "angle"` and `angleDegrees` strictly between 0 and 180.
3. To make a new tube from an unconsumed route, call `maccad_spatial_loft` with `profile: "pipe"`, `sources` containing the route ID, `width: 12` and `wall: 1.2`. Use `smooth: false` on the route and set `bendRadius` at each turn. An open run gets annular end faces. A closed circuit has an internal cavity.

### Drive a linked 3D station

In [Volta](../Examples/collections/cooling.md#267-volta-induction-coil), inspect **Winding** with `maccad_sketch_3d`. Station 2 has these fields.

```json
{"point":[0,0,4],"link":{"kind":"rotate","source":1,"axis":"z","degrees":90},"bendRadius":31}
```

A link uses earlier, one-based stations. `point` adds a translation in millimeters after the construction. Choose one of four kinds.

| Kind | Required link fields | Placement |
|---|---|---|
| `offset` | `source` | Start at the solved source. |
| `between` | `source`, `pivot`, `fraction` | Interpolate between two stations from 0 to 1. |
| `mirror` | `source`, `axis` | Reflect in the plane normal to `x`, `y` or `z`. |
| `rotate` | `source`, `axis`, `degrees` | Turn by up to ±360° around the axis. |

For mirror and rotate, add `pivot` to place the construction through an earlier station instead of the origin. A linked point can carry a tangent or bend radius but cannot also constrain its incoming chord.

Pass `stationNumber: 1` and `station: {"point":[49,-49,16]}` with the feature ID and `preview: true`. Check `stationsMM` ends at **49, −49, 96** and `schedule.lengthMM` is **1,709.809**. Inspect `layout.rows`, `layout.tailMM` and `layoutCSV` for the [tube layout](sketching.md#drive-a-winding-from-a-single-station). A sharp turn without a radius suppresses the layout.

To insert before a station, send `stationAction: "insert"`, `stationNumber` and a complete `station`. Use the count plus one to append. For deletion use `stationAction: "remove"` and omit `station`. MacCad updates later reference numbers and rejects removal of a referenced point. Preview first to catch broken downstream sections.

### Control a cubic loft and swept duct

On a copy of [Scirocco](../Examples/collections/transport.md#268-scirocco-vector-nozzle), inspect **Petal 01** with `maccad_spatial_loft` using `document`, `revision` and `featureID`. Add `startNormal: 0.94` and `preview: true`. Expect **5,302.20 mm³**. Apply without preview. Use the resulting revision and the **Jacket 01** feature ID to preview `endHeightScale: 1.9`. Expect **1,388.93 mm³**.

- For `profile: "sections"`, set `cubic: true` and leave `ruled` off. With no rails use `startNormal` and `endNormal` from 0 to 3. Zero selects automatic derivatives. With rails, leave both at zero and edit each rail's tangents to shape its exact cubic edge.
- For variable sweeps, set `ease: true` to blend the controls. Add `heightScale` to a noncircular control or `endHeightScale` to override the uniform scale along section Y. Send `clearEndHeight: true` to relink the outlet. `offset: [x,y]` inside each control and `endOffset: [x,y]` shift the section in its twisted frame in millimeters. Supply the full `controls` array when editing intermediate sections.

### Reshape Bellini through MCP

Open a copy of [Bellini](../Examples/collections/products.md#258-bellini-espresso-machine) with `maccad_open_document`. Read `manifest.features` from `maccad_get_model`.

1. Find **Walnut grip · Spine**. Pass its ID as `featureID` to `maccad_sketch_3d` with these five station points in order, each in a `point` object as above. Use **[64, −99, 138]**, **[89, −99, 138]**, **[121, −99, 145]**, **[143, −99, 138]**, **[153, −99, 138]**. The third Z coordinate was **138**. Preview should report about **91.044 mm** of sampled length. Repeat without preview.
2. Check the rebuilt handle with `maccad_spatial_loft`. Supply the **Walnut grip** feature ID, spine ID in `sources`, `profile: "circle"`, `width: 23.6`, `endScale: 1.19` and `preview: true`. Expect about **47,872 mm³**.
3. Pass the **Wrap** feature ID, `mode: "deboss"` and `depth: 0.55` to `maccad_wrap`. The new inscription removes about **278.817 mm³** relative to the blank collar. Save the copy with `maccad_save_document`.
4. Recall **Officina** with `maccad_saved_view` and its view ID. Use `maccad_export_image` with `subject: "studio"` and an absolute PNG path. For the [transparent study](../Examples/screenshots/258-vetro.webp), return to Model, use `maccad_set_body` on **Jacket** with both fairing IDs in `additionalBodies` and `appearance: "glass"`. Show Cinema at −36° azimuth, 18° elevation and `settings.explodedPercent` of zero.

### Surface design through MCP

Call `maccad_surface` with `document`, its current `revision` and the fields below to preview a two-span panel. Repeat with `preview: false` to apply.

```json
{
  "preview": true,
  "atV": 0.5,
  "design": {
    "width": 135, "height": 27, "depth": 4,
    "continuity": "G2",
    "trimU": [0,1], "trimV": [0,1],
    "patches": [
      {"heights": [0,2,2,0, 8,10,10,8, 24,26,26,24, 26,28,28,26]},
      {"heights": [26,28,28,26, 4,6,6,4, 0,2,2,0, 2,4,4,2]}
    ]
  }
}
```

Heights run through each column from low to high V before advancing in U. Set `fill: true` on a patch for a boundary fill. Optional `origin`, `axisU` and `axisV` default to the origin, X and Y. For an existing Surface, pass its `featureID` and revision without a design to read the current definition and resolved heights. Choose a normalized `atV` within the trim interval and 4–128 `steps` per span. Read the comb samples in `section.spans`. Each entry in `section.seams` reports `gapMM`, `turnDegrees` and `curvatureJumpPerMM`. Send the edited design with the same feature ID to replace the panel.

Try the first **Surface** in [Maris](../Examples/collections/surface.md#255-maris-continuity-study). Keep `atV` at 0.5. Change `design.continuity` from `G0` to `G1` and then `G2` in two previews. The tangent angle falls from 49.44° to zero in the first preview. The curvature difference falls from 0.02082 mm⁻¹ to zero in the second. [Read the curvature comb](solid-modeling.md#compare-curvature-across-a-join).

For a grid, set `design.rows` from 1 to 8 and supply up to eight patches per row, advancing U before V. Each patch still lists four columns of four heights. Optional `seamsU` and `seamsV` arrays override `continuity` along the corresponding direction. Supply one G0, G1 or G2 string per internal boundary. A four-column, three-row panel has three U joins and two V joins. For a tapered back, set `depth` at the start corner and `endDepths` to the three depths at (1,0), (0,1) and (1,1).

Read [Ondine](../Examples/collections/surface.md#260-ondine-wave-panel) with `maccad_surface` using the first Surface’s `featureID`, `document`, `revision`, `atU: 0.5` and `atV: 0.5`. The response includes `section` along U, `crossSection` along V, and `probe` at their intersection. For each seam compare `normalTurnDegrees` and `curvatureJumpPerMM`. The probe gives `positionMM`, `normal`, `depthMM`, `minimumCurvaturePerMM`, `maximumCurvaturePerMM` and `gaussianPerMM2`. Leave out `design` and `subdivide` for a read-only call.

Repeat with `subdivide: "V"` and `preview: true`. The 12 patches become 24 without changing the measured volume. Repeat without preview to commit. To change the taper on a copy, send the returned `design` with `endDepths: [5,7,13]` and the new revision. Omit `subdivide` this time. Midpoint depth rises from 6 to 7 mm.

### Edit freeform poles and wing planform

On [Imola](../Examples/collections/transport.md#269-imola-front-wing), pass the first Surface feature ID, document and revision to `maccad_surface`. Add these fields to preview a 10 mm sweep reduction.

```json
{"wing":{"sweepMM":22,"riseMM":9,"tipScale":0.72,"twistDegrees":-8,"symmetric":true},"preview":true}
```

Supply a complete `wing` object on creation in `design.wing` or patch an existing feature with top-level `wing`. Use `clearWing: true` alone with the feature ID to remove the modifier. With `symmetric: false`, U=0 remains fixed. With `true`, U=0.5 remains fixed. Tip scale ranges from 0.01 to 10 and twist must be strictly between −90° and 90°.

On a copy of [Monza](../Examples/collections/transport.md#264-monza-aerofoil), preview the following edit to its first Surface. Compare `probe.positionMM` in component coordinates with the last entry of `resolvedPolesMM` in the local frame. Expect **[133,13,30.5]** and **[269,57,4.5]** respectively. Repeat without preview to apply.

```json
{"atU":1,"atV":1,"pole":{"patch":32,"column":4,"row":4,"deltaMM":[-3,-1,1.5]},"preview":true}
```

Patch, column and row start at 1. A pole delta moves an independent control along local U, V and the working-frame normal. It applies after optional subdivision and before sculpting. For multiple edits supply a replacement design. Each patch accepts `offsets`, an array of 16 `[U,V]` displacements in the same order as `heights`. `resolvedHeights` gives the seam-resolved camber before wing deformation. `resolvedPolesMM` includes all deformations. [Inspect the wing in the workspace](solid-modeling.md#shape-a-freeform-wing).

### Inspect and adjust Mugello

Open a copy of [Mugello](../Examples/collections/transport.md#272-mugello-rear-wing) and call `maccad_surface` with the document, current revision and **Overhanging flap** feature ID. Include these fields to preview the change.

```json
{
  "pole": {"patch": 1, "column": 2, "row": 3, "deltaMM": [0, 0, 15], "weight": 1.25},
  "zebra": "3D",
  "preview": true
}
```

The midpoint probe Z rises from **149.593 to 152.180 mm**. Repeat with `preview: false` to apply. Use `zebra: "3D"` or `"Plan"` for a 73 × 73 reflection grid in `zebraValues` (U fastest, stripe threshold 0.5). Send `projectMM: [[0, 60, 180]]` for closest-point probes in `projected`. Set `intersect` to another NURBS feature ID for `intersectionCurvesMM`, one sampled path per intersecting edge. Set `steps` to 4–128.

To preview Mugello’s center strip, use **Left plane** as `featureID` and pass `join: {"kind":"curvature","featureID":"<Right plane ID>","reach":0.3287671232876712}` and `preview: true`. Expected volume is **19,569.93 mm³**. Applying a `stitch`, `tangent` or `curvature` join creates a new [independent surface](solid-modeling.md#shape-an-overhanging-wing). This example already contains the bridge.

To create a NURBS wall, send `design` with `depth` and a `cage` instead of Bézier patches. Specify `degreeU`, `degreeV` (1–7), `columns` and `poles` as component XYZ millimeters, V varying fastest. Each axis takes 2–32 poles, more than its degree. Optional `weights` run from 0.0001 to 10,000. Optional `knotsU` and `knotsV` are expanded clamped vectors from 0 to 1 with interior multiplicity below the degree. Omit for open uniform knots. Set `design.trimU` and `design.trimV` inside 0–1. To refine the cage without moving the surface, use `insertKnot: {"axis":"U","value":0.4}` or `subdivide: "V"` on a degree 2–7 axis.

To preview a longer return lip on the unchanged **Overhanging flap**, pass `extend: {"edge":"vEnd","fraction":0.1}` and `preview: true`. Choose `uStart`, `uEnd`, `vStart` or `vEnd`. The edge must be untrimmed. The fraction accepts 0.001–1 of the adjacent knot span. The existing span stays exact. At this V-end extension, compare the old midpoint with `atU: 0.5`, `atV: 0.45454545454545453` on the new domain. The flap volume rises from **122,211.58 to 136,846.45 mm³**. Reduce the fraction if the extension would invalidate a weight.

### Trim and blend Lesmo

Use `maccad_surface` in the full or spatial catalog on [Lesmo](../Examples/collections/transport.md#274-lesmo-aero-cascade). Preview the other half of **Blade 1** with `keepUV: [0.5,0.05]`. Use `intersect` to inspect the crossing and `trimBy` to store a snapshot of the cutting face. For a curvature bridge between different axes, specify `join.fromEdge`, `toEdge`, `reach` and `endReach`. See [the complete arguments and expected volumes](solid-modeling.md#repeat-in-mcp).

### Solve and release a flap stay

On a copy of [Imola](../Examples/collections/transport.md#269-imola-front-wing), [reduce the sweep](#edit-freeform-poles-and-wing-planform) to 22 mm and apply. Inspect **Stay 01** with `maccad_sketch_3d` using its `featureID`, `document` and the new `revision`. Add the following fields to change the distance without modifying the file.

```json
{"constraintNumber":1,"constraint":{"kind":"distance","stations":[1,2],"value":20},"preview":true}
```

Compare `solution.points` to the original `stationsMM`. Expect station 2 to rise from about 44.47 to 46.50 mm in Z. The first and last stations stay fixed. Both chords measure 20 mm and `solution.degreesOfFreedom` stays zero. Repeat without `preview` to apply. Use the returned revision for subsequent calls.

Preview releasing that dimension with `{"constraintAction":"remove","constraintNumber":1,"preview":true}`. The current pose stays put and motion becomes possible. After applying the removal, try `{"drag":{"station":2,"to":[-119,1,45]},"preview":true}`. The target is a request. Read the solved position to see where the remaining constraints allowed the point to go.

Use `constraints` for a complete list or `[]` to clear it. To edit one row, use `constraintAction` of `append`, `replace` (default) or `remove`. Omit `constraintNumber` for append and omit `constraint` for remove. Station and row numbers start at 1. Use up to 64 stations and 128 explicit constraints.

| `kind` | `stations` | Data |
|---|---|---|
| `fixed` | A | `point` in component mm or `pin` with an earlier surface feature ID in `source`, normalized `u`, `v` and signed normal `offset` in mm |
| `fixX`, `fixY`, `fixZ` | A | Coordinate in `value` |
| `distance`, `deltaX`, `deltaY`, `deltaZ` | A, B | Positive chord length or signed axis displacement B − A in `value` |
| `coincident` | A, B | Two nonadjacent points |
| `midpoint`, `pointOnLine` | A, B, C | Place A midway between B and C or on their line |
| `equalLength`, `parallel`, `perpendicular`, `angle` | A, B, C, D | Compare AB with CD. Only `angle` needs `value`, strictly between 0 and 180 degrees |
| `coplanar` | A, B, C, D | Place D in the plane of A, B and C |

`solution.rank` counts independent scalar conditions at the current pose. `mobility` lists the number of free directions per station. `redundant` lists row numbers that contribute no independent condition. `maxResidual` is the largest scaled equation error, including length-scaled angular terms. If constraints conflict, inspect the numbered rows in the error. [See the editor](sketching.md#solve-a-3d-sketch).

### Sculpt and scan a panel through MCP

On a copy of [Monza](../Examples/collections/transport.md#264-monza-aerofoil), find the first Surface feature in the manifest. Supply its `featureID`, `document` and `revision` to `maccad_surface` with these fields.

```json
{
  "atU": 0.24, "atV": 0.46,
  "map": "bend", "intervals": 8,
  "sculpt": {"liftMM": -6, "spreadMM": [11, 10], "border": "tangent", "mirrorU": true},
  "preview": true
}
```

Compare `probe.positionMM` and `analysis.maximumBendPerMM` with a read-only call omitting `sculpt` and `preview`. Repeat the preview request without `preview` to apply. The operation uses the center of the trimmed panel when U and V are omitted. If combined with `subdivide`, the brush runs after subdivision. The border choices are `free`, `position` (default) and `tangent`. Both `mirrorU` and `mirrorV` default to false.

Map choices are `bend` (larger absolute principal curvature in /mm), `gaussian` (/mm²), `slope` (degrees) and `lift` (mm). Use 2–24 intervals per patch axis, default 8. Each `analysis.values` entry holds one patch’s grid with U varying fastest, sampled including both ends, so 8 intervals produce 81 values per patch. `minimum`, `maximum`, `maximumSlopeDegrees` and `maximumBendPerMM` include the value, normalized U and V and one-based patch number. `analysis.joins` gives the sampled peak normal turn and maximum change in either sorted principal curvature for each internal boundary. These are sampled extrema of analytic derivatives.

### Wrap on a cylinder

Use `maccad_get_topology` with `kind: "face"`, `space: "authored"` and `filter: {"surface":"cylinder"}`. Pass the outside wall’s returned `selector` as `support` to `maccad_wrap`. Supply the current `document` and `revision` on every call. Preview with `preview: true` and check `volumeChangeMM3` before repeating without the preview flag.

Choose one source. Supply `text` with optional `font` and `height`, an earlier closed `sketch` ID, or `loops` of developed `[x, y]` points in millimeters. Omit the repeated closing vertex. The source sketch stays linked. Text keeps its resolved contours in the file. Use `angle` around the cylinder (default −90°), `offset` in mm from mid-height and `rotation` in degrees on the developed surface. The `mode` is `emboss` or `deboss` and `depth` is positive in mm.

On a copy of [Verona Dial](../Examples/257%20Verona%20Dial.maccad), find the first **Wrap** feature. Pass its `featureID` in place of `support`, plus `mode: "deboss"` and `depth: 0.35`. Omit the source to preserve **VERONA**. The preview should report about **−35.976 mm³** relative to the unmarked ring. The original 0.65 mm emboss added **68.058 mm³**. [See the placement controls](solid-modeling.md#wrap-on-a-cylinder).

### Wrap on a taper

Use `maccad_get_topology` with `kind: "face"`, `space: "authored"` and `filter: {"surface":"cone"}`. Pass the outside face’s `selector` as `support` to `maccad_wrap`. Use the same source options as a cylindrical wrap. Choose `normalDepth: true` for perpendicular relief on a taper. The default measures radially. Width follows the circumference at the axial `offset`, and height follows the slant.

Set `zeroReference` to `automatic`, `x`, `y` or `z` and use `reverseAxis` to change the positive direction. Choose `scale` from 0.001 to 1,000, `mirrored` for horizontal reflection and `alignment` from `origin`, `left`, `center` or `right`. The original outline stays editable. Set `copies` from 1 to 120 for a full circular pattern. The result includes `pitchDegrees` and the total `volumeChangeMM3`.

Open a copy of [Torino Crown](../Examples/262%20Torino%20Crown.maccad). Call `maccad_wrap` with the current `document`, `revision`, the final **Wrap** feature’s `featureID`, `copies: 12` and `preview: true`. Check the **30°** pitch, **237.026 mm³** volume increase and unchanged revision, then repeat without the preview flag. Saving and reopening retains the twelve copies. [See placement controls](solid-modeling.md#wrap-on-a-taper).

### Program a wrapped pattern

Read the final **Wrap** in [Orfeo](../Examples/collections/music.md#266-orfeo-music-box) with `maccad_wrap`, passing just `document`, `revision` and `featureID`. The result reports 70 placed pins in `instanceCount`, with 50 cell numbers in `omitted`. Reading leaves the revision unchanged.

Add `omitted: []`, `rowPhase: 0` and `preview: true`. Expect **120** pins, a **30°** pitch and **836.677 mm³** added to the blank barrel. Repeat without preview to apply. Save and reopen the copy to inspect the straight ranks.

- Set `copies` around the wall and `rows` along it. Limit their product to 120. For partial arcs, supply a signed `pitchDegrees`. Send `fullTurn: true` without a pitch to return to even spacing.
- Set `rowStep` for signed axial spacing in millimeters centered on `offset`. Set `rowPhase` for angular advance and `rowRotation` for progressive outline rotation, both in degrees per row. Use `stagger: true` for a half-pitch shift on even-numbered rows.
- Supply the complete `omitted` array when changing empty positions. Cells count from 1 around each row, then along the axis. Keep at least one occupied cell. [See pattern placement](solid-modeling.md#program-a-wrapped-pattern).

### Round or bevel solid edges

Use `maccad_get_topology` with `kind: "edge"` on the target body and copy the persistent keys into `edges` in selection order. Pass the body ID as `target` and include its producing `featureID` to require that version. The preview keeps the target body ID. Call `maccad_fillet` or `maccad_chamfer` with the current revision, or include the commands in a modeling plan. Use the native plan status, Apply, and Cancel tools.

- **Fillet.** Use `radius` in millimeters for a constant roundover. Add `endRadius` for a variable radius on one open tangent contour. Supply one seed edge and optionally both persistent endpoints as `startVertex` and `endVertex` to set the direction of the radius change. Omit both to use the native contour orientation.
- **Chamfer.** Use `distance` in millimeters for an equal-distance bevel. Add `otherDistance` or `angleDegrees` and a same-body planar `face` selector for an unequal-distance or distance-angle bevel. The selected face is the reference for the primary distance.

The optional `formulas` object binds active fields by name, such as `{"radius":"roundover"}` or `{"distance":"bevel","angleDegrees":"bevel_angle"}`. Keep numeric fields as the initial values. A named-parameter edit rebuilds the accepted treatment.

#### Place a middle radius along a fillet

To reproduce the [Vega fillet](solid-modeling.md#add-a-middle-radius), select the long front edge of the unrounded rail. Include these dimensions with the document, revision, target and one edge reference in `maccad_fillet`.

```json
{"radius": 2, "middleRadius": 14, "middlePercent": 50, "endRadius": 4}
```

The optional `middleRadius` requires `endRadius`. The position `middlePercent` defaults to 50 and accepts a number from 1 to 99 measured along the full contour from `startVertex`. Supply both vertex references to control the direction. Use `formulas.middleRadius` for a named length and `formulas.middlePercent` for a named number. Supply only the two end radii for a linear taper.

#### Vary the radius at several stations

For a fillet that swells, narrows and swells again, give `maccad_fillet` one to eight interior `stations` and an `endRadius`. Omit `middleRadius`, `middlePercent` and their formulas. Each station needs a radius in millimeters and a percentage of the full path from the start. Percentages must increase strictly from one row to the next and stay within 1–99.

```json
{
  "radius": 2,
  "endRadius": 4,
  "stations": [
    {"radius": 8, "percent": 25},
    {"radius": 5, "percent": 55, "formulas": {"radius": "neck", "percent": "neck_position"}},
    {"radius": 10, "percent": 80}
  ]
}
```

Define `neck` as a length and `neck_position` as a unitless number before running this example, or omit the row's `formulas` to use the numeric values. Changing `neck_position` from 55 to 65 moves the narrow section toward the end while the peaks stay at 25% and 80%.

### Sketch on a face and cut a pocket

Use `maccad_get_topology` with `kind: "face"` to find persistent planar faces on an active body. Call `maccad_get_planar_face` with the body and `reference` to read the exact origin, outward normal, X and Y directions, and trimmed-face centroid in the body's authored coordinates. For a fixed-depth New Body extrusion, `cap: "start"` or `cap: "end"` selects its corresponding planar cap. Include `featureID` when you want to require the same active body version.

Pass a face selector as `support` to `maccad_create_face_sketch`. It places a dimensioned rectangle or circle at the face centroid by default. Supply an `origin` in local sketch millimeters for a different location. The origin locates the rectangle's lower-left corner or the circle's center. The authored sketch keeps its face reference as stock dimensions change.

On an existing stock body, use these steps with `maccad_preview_plan`. Substitute your current body ID and revision.

```json
{
  "document": "window-id",
  "revision": 2,
  "label": "Pocket the top face",
  "steps": [
    {"command": "maccad_create_face_sketch", "as": "outline",
     "arguments": {"support": {"body": "body-id", "cap": "end"}, "shape": "circle", "radius": 3}},
    {"command": "maccad_pocket",
     "arguments": {"sketch": "$outline", "target": "body-id", "distance": 6}}
  ]
}
```

The pocket cuts inward from the sketch support. It verifies that the target remains one solid and that its exact volume decreases. Use `throughAll: true` for a through cut or `distance` for a blind depth. On a sketch with more than one closed contour, `profileCurves` can select the authored contour entities. Use `maccad_set_extrusion_depth` to change a pocket or extrusion to a fixed depth, keeping the feature and body IDs. Add `distanceFormula` to drive a fixed depth from named parameters.

### Extrude a thin wall or cut a slot pattern

Set `thinWallThickness` on `maccad_extrude` for a wall along one connected path of lines and tangent arcs, or a single circle. Enter the full width in mm. Omit draft angle, profile regions and contour selections for a thin wall.

Both `maccad_extrude` and `maccad_revolve` accept `thinWallPlacement` with `thinWallThickness` for New Body, Join and Cut.

| Placement | Path | Result at 2 mm thickness |
| --- | --- | --- |
| `centered` (default) | Open or closed | 1 mm on each side |
| `inside` | Closed loop or circle | A 5 mm radius circle gives radii of 3 and 5 mm |
| `outside` | Closed loop or circle | A 5 mm radius circle gives radii of 5 and 7 mm |
| `left` or `right` | Open | 2 mm on the chosen side, looking along the anchor curve from start to end in sketch coordinates |

For `left` and `right`, MacCad chooses and saves a direction anchor on the path. To choose the direction yourself, pass a sketch curve ID as `thinWallAnchor`, for example `"$path.entityIDs.rail"` in a plan. Omit the anchor for all other placements.

For a Join or Cut, pass a rectangular or circular `pattern` to repeat the tool within the extrusion. Counts include the seed. In [Lyra](../Examples/collections/panels.md#40-lyra-radial-grille), this plan step cuts all the slots at once. The centerline sketch lies on the upper face. Define the length `slot_width` and number `slot_count` first.

```json
{"command":"maccad_extrude","arguments":{"sketch":"$line","mode":"cut","target":"$blank.bodyID","direction":"reverse","termination":{"type":"throughAll"},"thinWallThickness":1.2,"pattern":{"type":"circular","count":28,"center":[0,0],"sweepDegrees":360},"formulas":{"thinWallThickness":"slot_width","instances":"slot_count"}}}
```

Use `distanceFormula` for fixed depth. The `formulas` object accepts active dimensions only. Other keys include `startOffset`, `endOffset`, `reverseDepth` and `draftAngle`. For rectangular patterns use `columns`, `rows`, `columnSpacing`, `rowSpacing` or [`gridAngle`](#rotate-a-rectangular-solid-pattern). For circular patterns use `instances`, `patternCenterX`, `patternCenterY` or `sweep`.

### Draft a polygon

To [draft a polygon](solid-modeling.md#taper-an-extrusion-or-cut), use one convex loop of 3 to 16 lines. The [Spica](../Examples/collections/machine-tools.md#109-spica-segment-chuck) jaws use this plan step with a trapezoid sketch and a named angle of 9°. A negative angle widens the end.

```json
{"command":"maccad_extrude","arguments":{"sketch":"$jaw","distance":18,"draftAngle":9,"formulas":{"draftAngle":"pull"},"name":"Jaw taper"}}
```

### Scope an extrusion or terminate it at a face

Use `target` for a single Join or Cut target. Use `targets` for an ordered list of 2–64 distinct bodies with Fixed Depth Join, Fixed Depth Cut, or Through All Cut. The first target owns the result of a Join. A Cut keeps each target's body ID. Set `termination: {"type": "throughAll"}` in place of a fixed `distance` to cut the full selected stock.

For To Face, use a face selector in `termination`, for example `{"type":"toFace","face":{"body":"stop-body-id","cap":"start"},"endOffset":1,"requiresEndFaceCoverage":true}`. Face coverage requires the trimmed face to contain the projected profile, including clearance from openings. A positive end offset stops short of the face in millimeters. The end plane follows its supporting face after upstream edits. A plan can refer to an extrusion created earlier using a selector such as `{"body":"$stock.bodyID","cap":"end"}`.

Call `maccad_get_sketch_regions` with a solved sketch ID to discover regions formed by lines, circles, and arcs, along with their exact sketch-plane areas and local bounds. Pass the chosen item's `reference` object as `profileRegion` to `maccad_extrude` or `maccad_pocket` to use that region. The reference follows its source curves and junctions when dimensions change. Read the regions again if a topology edit removes the selected boundary.

### Sketch between faces or around a hinge

Use `maccad_create_sketch_geometry` with one of these supports. Omit `componentID` because the sketch inherits the component of its supporting geometry.

- **Midplane** takes `midplane` as an ordered pair of planar face selectors. Both faces must be in one component on parallel, distinct planes. The first face sets the normal. An optional `offset` shifts the sketch from the midpoint.
- **Angled plane** takes `angled` with `face`, `hinge`, signed `angleDegrees` (−180 to 180) and optional `angleFormula`. Use `maccad_get_planar_face` with `hinges: {}` to list straight edges. Pass the returned face `selector` and one `hinges.items[].selector` from the same body version. The directed edge from `startMM` to `endMM` sets local +X and the positive rotation axis. For a longer list, pass `hinges: {"offset": 50, "limit": 50}`. Pages can contain up to 100 entries.

In [Solstice](../Examples/collections/panels.md#35-solstice-louver-bank), request the end cap of **Floating frame** with hinges enabled. Its 24 edges include four around each of the five louver openings. The five front edges carry the blades. Change the post height and blade angle as described in the example. If a support disappears, use [reference repair](#repair-a-native-reference).

### Sketch through three vertices

Call `maccad_get_topology` with `kind: "vertex"` and `space: "authored"`. Pass three `items[].selector` objects as `vertices` in `maccad_create_sketch_geometry`, in the order **origin**, **+X direction**, **+Y side**. Omit `plane`, `support` and `componentID`. Each selector must include the body ID, producing feature ID and persistent reference. Choose noncollinear vertices in a single component. Sketch coordinates and plane offsets are local millimeters.

To change the angle in [Altair Tilt Table](../Examples/collections/machine-tools.md#33-altair-tilt-table), read the sketch ID of **Tilting grid**. Use that ID as `beforeFeatureID` on each topology query to inspect earlier stock, even if later operations changed it. Historical queries use authored coordinates. Set `expectedCount: 1` and filter by `nearPointMM` and `withinMM: 0.001`.

| Slot | Body | Point in mm |
| --- | --- | --- |
| Origin | Front datum | `[-52,-18,0]` |
| +X direction | Front datum | `[52,-18,0]` |
| +Y side | Left high reference | `[-50,22,30]` |

Call `maccad_replace_vertex_plane` with `document`, `revision`, `sketch` and the three ordered `vertices`. Check the preview with `maccad_plan_status`. The index table's maximum Z changes from 18.8 to 34 mm with unchanged volume. Apply or cancel the plan. The edit keeps the sketch ID, dimensions, offset and projected links.

### Create and edit a spur gear

Call `maccad_spur_gear` with the document and current revision, or include this step in `maccad_preview_plan`. It creates a 24-tooth gear centered on the local XY origin. The first tooth points along +X and the face extends 8 mm along +Z.

```json
{"command":"maccad_spur_gear","as":"pinion",
 "arguments":{"teeth":24,"module":2,"faceWidth":8,"boreDiameter":10,"name":"Drive pinion"}}
```

Review `maccad_plan_status` before applying. This gear has a 48 mm pitch diameter, a 43 mm root diameter and a 52 mm outside diameter. Later steps can use `$pinion.bodyID`, `$pinion.featureID` and the resolved `$pinion.pitchDiameterMM`, `$pinion.rootDiameterMM` and `$pinion.outsideDiameterMM` values.

For external teeth, omit `rimThickness` and choose 12–60 whole teeth, a module of 0.5–5 mm and a face width of 0.1–1,000 mm. At the default 20° pressure angle, gears with fewer than 18 teeth require a [positive profile shift](#shift-a-pinion-profile). Omit `boreDiameter` or use zero for a solid center. A through bore must be at least 0.002 mm in diameter and leave 0.1 mm of material radially below the tooth roots. The preview reports `style: "external"` and `maximumBoreDiameterMM`, which is 42.8 mm here.

The `formulas` object accepts `teeth` as a unitless whole number, `module`, `faceWidth`, `boreDiameter` or `rimThickness` and `toothThinning` as lengths, and `phaseDegrees`, `pressureAngleDegrees` and `helixAngleDegrees` as angles. Supply numeric values for required inputs. For example, define a length named `shaft_diameter` and add `"formulas":{"boreDiameter":"shaft_diameter"}` to the arguments. Changing that length from 10 to 12 mm enlarges the bore while preserving the tooth profile.

To edit the gear in place, pass the saved feature ID as `replace`, supply the full definition and omit `componentID`. Resend the formulas you want to keep or pass `"formulas":{}` to clear them. Apply keeps the feature and body IDs.

#### Cut a bore keyway

Use MacCad 0.8.0 or later for the keyway, hub and spoke fields below. Check the executable path in your [client configuration](#connect-a-client) if the tool schema lacks these fields.

This plan step creates the gear blank for [Alphard](../Examples/collections/gears.md#211-alphard-keyed-gear). Its teeth follow a double helix while the slot runs straight through the full 18 mm face.

```json
{"command":"maccad_spur_gear","as":"gear",
 "arguments":{"teeth":36,"module":2,"faceWidth":18,"boreDiameter":22,
              "helixAngleDegrees":32,"herringbone":true,
              "keywayWidth":6,"keywayDepth":3,"keywayAngleDegrees":55}}
```

Supply `keywayWidth` and `keywayDepth` together for an external gear with a bore. Both are lengths in mm. Depth starts at the bore radius. The optional `keywayAngleDegrees` defaults to zero along local +X and turns toward +Y independently of tooth phase. All three accept `formulas`. See [dimension limits](solid-modeling.md#cut-a-bore-keyway).

Check `keywayWidthMM`, `keywayDepthMM` and `keywayAngleDegrees` in the ready plan. On a copy of Alphard, set `key_angle` to `145 deg` with [`maccad_edit_parameter`](#edit-a-single-parameter) and apply. The slot turns a quarter turn. To restore a plain bore, replace the gear with the keyway fields and their formulas omitted.

#### Extend a gear hub

Use this step to make the steel pinion blank from [Thuban Hub Drive](../Examples/collections/gears.md#212-thuban-hub-drive).

```json
{"command":"maccad_spur_gear","as":"pinion",
 "arguments":{"teeth":22,"module":2.5,"faceWidth":16,"helixAngleDegrees":24,
              "toothThinning":0.15,"boreDiameter":14,"hubDiameter":26,
              "hubStart":3,"hubEnd":12,"keywayWidth":4,"keywayDepth":2,"keywayAngleDegrees":60}}
```

For an external gear, supply `hubDiameter` and at least one positive extension. `hubStart` projects toward −Z and `hubEnd` toward +Z. An omitted side stays flush. All three lengths accept `formulas`. See [hub dimensions](solid-modeling.md#extend-a-gear-hub) for limits.

Check `hubDiameterMM`, `hubStartMM`, `hubEndMM` and `overallWidthMM` in the preview. The overall width is 31 mm here. `faceWidthMM` remains 16 mm and sets the tooth twist. With a hub, `maximumBoreDiameterMM` accounts for the hub wall. The keyway corners must also clear that wall.

#### Make a spoked gear

This plan step makes the center gear of [Denebola Spoked Drive](../Examples/collections/gears.md#213-denebola-spoked-drive) before the circular grooves are cut.

```json
{"command":"maccad_spur_gear","as":"wheel",
 "arguments":{"teeth":44,"module":2,"faceWidth":10,"helixAngleDegrees":22,
              "toothThinning":0.12,"boreDiameter":12,"hubDiameter":23,"hubEnd":5,
              "keywayWidth":4,"keywayDepth":2,"keywayAngleDegrees":55,
              "spokeCount":6,"spokeWidth":5,"windowInnerDiameter":31,
              "windowOuterDiameter":72,"windowCornerRadius":2.4,"spokeAngleDegrees":18}}
```

For external gears, supply the whole `spokeCount` (3–16) and all four lengths together. The two diameters bound the openings. `spokeAngleDegrees` defaults to zero and rotates the web independently of the teeth. All six inputs support `formulas`. See [spoke dimensions](solid-modeling.md#make-a-spoked-gear).

Check `spokeCount`, `spokeWidthMM`, `windowInnerDiameterMM`, `windowOuterDiameterMM`, `windowCornerRadiusMM` and `spokeAngleDegrees` in the ready plan. To try a different web on a copy of Denebola, set `arms` to `8` with [`maccad_edit_parameter`](#edit-a-single-parameter), review the preview and apply. This keeps the expression on the wheel. [Compare the same edit in the inspector](solid-modeling.md#compare-six-and-eight-spokes).

#### Mesh two helical gears

Open a copy of [Mirzam Helical Drive](../Examples/collections/gears.md#181-mirzam-helical-drive). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `helix` from 20° to 0° and apply the ready plan. Both gears now have straight teeth. Restore 20° to see the teeth lean in opposite directions. Pitch diameters and shaft spacing stay fixed.

To build a pair in an empty document, send these steps to `maccad_preview_plan`. The gears have a transverse module of 2 mm and transverse pressure angle of 20°. Their axes are 40 mm apart. The mate's 9° phase places a gap opposite the first tooth at Z = 0.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"helix","kind":"angle","formula":{"text":"20 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_spur_gear","as":"drive","arguments":{
    "teeth":20,"module":2,"faceWidth":8,"boreDiameter":8,"toothThinning":0.1,
    "formulas":{"helixAngleDegrees":"helix"}}},
  {"command":"maccad_spur_gear","as":"mate","arguments":{
    "teeth":20,"module":2,"faceWidth":8,"boreDiameter":8,"toothThinning":0.1,"phaseDegrees":9,
    "formulas":{"helixAngleDegrees":"-helix"}}},
  {"command":"maccad_move_body","arguments":{"body":"$mate.bodyID","translationMM":[40,0,0]}}
]
```

Read each gear's `helixAngleDegrees` at the pitch circle. Positive angles give right-hand teeth that turn counterclockwise as Z increases, viewed from +Z. Negative angles give left-hand teeth. With +Z axes aligned, use opposite signs of the same angle on two external gears. Use the same signed angle on [an internal ring and its planet](#build-a-helical-ring-gear).

The preview reports `faceTwistDegrees`, the signed rotation from one end of the tooth to the other. Here the drive turns +8.342° and its mate turns −8.342° across 8 mm. Keep the helix within ±45° and the total twist within ±90°. The preview's `maximumHelixAngleDegrees` accounts for both limits at the current width and pitch diameter.

After applying, look up each feature in `maccad_get_model`. The native `parameters.helixAngle` uses radians and defaults to zero when absent. To set a fixed angle, [replace the gear](#create-and-edit-a-spur-gear) with its full definition, a numeric `helixAngleDegrees` and the formulas you want to keep. Use `"formulas":{}` to clear all bindings.

#### Make a herringbone gear

Open a copy of [Rotanev Herringbone Drive](../Examples/collections/gears.md#182-rotanev-herringbone-drive). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `helix` from 28° to −28°. Apply the ready plan. The chevrons reverse direction while the teeth at both end faces stay in place.

To build a single wheel, send these steps to `maccad_preview_plan` in an empty document. Set `herringbone: true` on an external gear or an [internal ring](#build-a-helical-ring-gear). The two halves meet at the center of the face width without a gap.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"helix","kind":"angle","formula":{"text":"28 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_spur_gear","arguments":{
    "teeth":20,"module":2,"faceWidth":40,"boreDiameter":8,"phaseDegrees":4,
    "herringbone":true,"formulas":{"helixAngleDegrees":"helix"}}}
]
```

Here the first tooth starts at 4°. The preview reports `centerTwistDegrees` of about +30.465°, so the tooth reaches 34.465° at Z = 20 mm. It returns to 4° at Z = 40 mm, giving `faceTwistDegrees` of zero. The ±90° twist limit applies to each half separately. At a 0° helix the teeth run straight while the saved herringbone setting remains available.

To switch to a [single helix](#mesh-two-helical-gears), call `maccad_spur_gear` with the saved feature ID as `replace`, the full definition including any formulas to keep, and `herringbone: false` (the default). Check `maximumHelixAngleDegrees` again. For this wheel it drops from 45° to about 38.146° because the twist now spans the full face width.

#### Shift a pinion profile

For an external gear, `profileShift` is a unitless coefficient from −0.5 to 0.5. It defaults to zero. A positive value moves the roots and tips outward and thickens the teeth at the pitch circle. The pitch diameter stays fixed. Omit this field and its formula on an internal ring.

Pass these steps to `maccad_preview_plan` in a new document to build a 12-tooth pinion. The numeric inputs must form a valid gear before the plan evaluates formulas. At 20°, a coefficient of 0.30 clears the undercut check for 12 teeth.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"pinion_shift","kind":"number","formula":{"text":"0.30","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_spur_gear","as":"pinion","arguments":{
    "teeth":12,"module":2,"faceWidth":8,"boreDiameter":8,"toothThinning":0.05,
    "profileShift":0.30,"formulas":{"profileShift":"pinion_shift"}}}
]
```

Read `profileShift` for the resolved coefficient and `profileShiftMM` for its product with the module. Here the radial shift is 0.60 mm. Check `rootDiameterMM` (20.2), `pitchDiameterMM` (24) and `tipDiameterMM` (29.2). Apply the plan, then set `pinion_shift` to **0.45**. The root and tip diameters grow to 20.8 and 29.8 mm. Use `maccad_get_topology` with `kind: "edge"` and `filter: {"curve":"circle"}` to check the new radii.

In [Menkent Twin Pinion](../Examples/collections/gears.md#165-menkent-twin-pinion), change `pinion_shift` on a copy and compare the positive shift on the two pinions with the negative shift on their mating wheel. [Measure the gaps](#check-clearances-between-groups) after each change.

#### Create an internal ring gear

Supply `rimThickness` to cut inward-facing teeth. Measure this thickness radially from the tooth roots to the outside of the ring. Choose 34–60 teeth and a rim of 0.1–1,000 mm. The module, face width, tooth thinning and phase use the same conventions as an external gear. Omit `boreDiameter` or supply zero. A bore formula is unavailable on a ring.

Pass these steps to `maccad_preview_plan`. The first tooth center is 5° clockwise from +X. Include a numeric `rimThickness` to enable the ring when using `formulas.rimThickness`.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"ring_wall","kind":"length","formula":{"text":"3 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_spur_gear","as":"ring","arguments":{
    "teeth":36,"module":2,"faceWidth":8,"rimThickness":3,
    "toothThinning":0.1,"phaseDegrees":-5,"formulas":{"rimThickness":"ring_wall"}}}
]
```

The preview reports `style: "internal"` and `rimThicknessMM: 3`. Read the diameters from the inside out.

| Preview field | Diameter | Location |
| --- | --- | --- |
| `tipDiameterMM` | 68 mm | Opening between opposite tooth tips |
| `pitchDiameterMM` | 72 mm | Pitch circle |
| `rootDiameterMM` | 77 mm | Bottom of the tooth spaces |
| `outsideDiameterMM` | 83 mm | Outside of the rim |

Change `ring_wall` to 5 mm with `maccad_set_parameters`. The outside diameter grows to 87 mm while the tooth dimensions stay fixed. To switch the same feature to external teeth, send its `featureID` as `replace`, omit `rimThickness` and drop the rim formula. For example, use `"formulas":{}` and `"boreDiameter":10` for a 10 mm bore.

#### Build a helical ring gear

Open a copy of [Dabih Planetary Drive](../Examples/collections/gears.md#195-dabih-planetary-drive). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `helix` from 25° to −25°. The chevrons reverse throughout the drive while the teeth at both end faces stay in place.

To build the gears in a new document, send these steps to `maccad_preview_plan`. With all +Z axes aligned, use the **same signed angle** on the [ring and planet](solid-modeling.md#build-a-helical-ring-gear) and the opposite angle on the sun. Match the transverse module and pressure angle. Align the midplanes of all three herringbone gears.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"helix","kind":"angle","formula":{"text":"25 deg","lengthUnit":"mm"}}]}},
  {"command":"maccad_spur_gear","as":"ring","arguments":{
    "teeth":54,"module":2,"faceWidth":20,"rimThickness":10.5,"toothThinning":0.14,
    "herringbone":true,"formulas":{"helixAngleDegrees":"helix"}}},
  {"command":"maccad_spur_gear","as":"planet","arguments":{
    "teeth":18,"module":2,"faceWidth":20,"boreDiameter":9,"toothThinning":0.14,"phaseDegrees":10,
    "herringbone":true,"formulas":{"helixAngleDegrees":"helix"}}},
  {"command":"maccad_move_body","arguments":{"body":"$planet.bodyID","translationMM":[36,0,0]}},
  {"command":"maccad_spur_gear","as":"sun","arguments":{
    "teeth":18,"module":2,"faceWidth":20,"boreDiameter":10,"toothThinning":0.14,
    "herringbone":true,"formulas":{"helixAngleDegrees":"-helix"}}}
]
```

The ring's pitch diameter is 108 mm. Both smaller gears have a 36 mm pitch diameter. Moving the planet 36 mm along X puts it in contact with both pitch circles. Its 10° phase places a gap opposite each mating tooth at Z = 0.

Check `centerTwistDegrees` at Z = 10 mm. Expect about **+4.948°** on the ring, **+14.843°** on the planet and **−14.843°** on the sun. All three report zero `faceTwistDegrees`. Apply the plan and reverse `helix` to reverse the signs.

For single helices, set `herringbone: false` on all three gears. The ring turns about 9.895° across its full width at a 25° helix. Check `maximumHelixAngleDegrees` for each gear. Keep `rimThickness` on the ring and omit `boreDiameter`, `profileShift` and their formulas.

#### Match the pressure angle

Use the same module and `pressureAngleDegrees` for mating gears and racks. The default is 20°. Enter a number from 14.5 to 25 or bind `formulas.pressureAngleDegrees` to a shared angle as in the [rack and pinion example](#create-and-edit-a-gear-rack). The preview reports the resolved `pressureAngleDegrees` and `basePitchMM`, calculated as π × module × cos(pressure angle). Changing this angle reshapes the tooth flanks while keeping pitch diameter and circular pitch fixed.

Smaller angles require more teeth or more positive shift. For tooth count `z`, pressure angle `α` and external profile shift coefficient `x`, use these limits when choosing a starting size.

| Profile | Tooth count | Angle constraint | Example |
| --- | --- | --- | --- |
| External gear | 12–60 | z × sin²(α) ≥ 2 × (1 − x) | With zero shift, use at least 32 teeth at 14.5° or 18 teeth at 20°. |
| Internal gear | 34–60 | z × (1 − cos(α)) > 2 | At 15°, use 59 or 60 teeth. At 14.5°, no supported ring fits. |
| Rack | 2–120 | Full 14.5°–25° range | Match the pinion angle. |

Preview also checks that gear tooth tips, root arcs and any radial root extensions measure at least 0.001 mm. If a span is too short, adjust the tooth count, pressure angle or thinning before applying.

#### Fit two spur gears

Use `toothThinning` to reduce the total tooth thickness along the pitch circle in millimeters. Both flanks share the reduction equally. The range is zero to one quarter of the module. Set `phaseDegrees` from −360° to +360° to turn the first tooth from +X. Positive angles turn counterclockwise about +Z. Both settings default to zero.

In a new document, pass these steps to `maccad_preview_plan`. Two identical 24-tooth gears sit 48 mm apart. The second gear turns half a tooth pitch (7.5°) so its gap faces the first gear's tooth.

```json
[
  {"command":"maccad_spur_gear","as":"drive",
   "arguments":{"teeth":24,"module":2,"faceWidth":8,"boreDiameter":10,"toothThinning":0.1}},
  {"command":"maccad_spur_gear","as":"mate",
   "arguments":{"teeth":24,"module":2,"faceWidth":8,"boreDiameter":10,"toothThinning":0.1,"phaseDegrees":7.5}},
  {"command":"maccad_move_body","arguments":{"body":"$mate.bodyID","translationMM":[48,0,0]}},
  {"command":"maccad_check_clearances","arguments":{"bodyIDs":["$drive.bodyID","$mate.bodyID"]}}
]
```

Each gear reports `toothThinningMM`, `phaseDegrees` and `pitchToothThicknessMM`. Here the pitch thickness is π − 0.1 ≈ 3.0416 mm per tooth. The two reductions give 0.2 mm of nominal circumferential backlash at the pitch circles. The [clearance check](#check-clearances-between-groups) measures the closest gap in this pose. The 20° model uses fitted involute flanks and simple roots. Verify tooth clearance through rotation, root geometry and tolerances independently before manufacture.

### Create and edit a gear rack

Call `maccad_gear_rack` with the document and current revision, or use it in `maccad_preview_plan`. The rack runs along X with its pitch line at Y = 0, teeth pointing toward +Y and face width extending along +Z. The signed `travel` sets the X midpoint of the toothed span at Z = 0. With an even tooth count a gap sits at that midpoint.

This plan places a 24-tooth pinion over a 16-tooth rack. Both use module 2 and share a 25° [pressure angle](#match-the-pressure-angle). The pinion center sits one pitch radius (24 mm) above the rack's pitch line.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"mesh_angle","kind":"angle","formula":{"text":"25 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_gear_rack","as":"rack",
   "arguments":{"teeth":16,"module":2,"faceWidth":8,"baseThickness":4,"toothThinning":0.1,
                "formulas":{"pressureAngleDegrees":"mesh_angle"}}},
  {"command":"maccad_spur_gear","as":"pinion",
   "arguments":{"teeth":24,"module":2,"faceWidth":8,"boreDiameter":10,"toothThinning":0.1,
                "formulas":{"pressureAngleDegrees":"mesh_angle"}}},
  {"command":"maccad_move_body","arguments":{"body":"$pinion.bodyID","translationMM":[0,24,0]}},
  {"command":"maccad_check_clearances","arguments":{"bodyIDs":["$rack.bodyID","$pinion.bodyID"]}}
]
```

In the rack's result, `circularPitchMM` is π × module, about 6.2832 mm. The rack spans 16 pitches, so `lengthMM` is about 100.531 mm. The 4 mm base extends below the tooth roots at Y = −2.5 mm, giving an `overallHeightMM` of 8.5 mm. Each tooth measures about 3.0416 mm at the pitch line (`pitchToothThicknessMM`).

Both previews report `basePitchMM` of about 5.6945 mm. Change `mesh_angle` to 20° using `maccad_set_parameters`. The base pitch increases to about 5.9043 mm on both parts while the pinion stays at the same center distance.

Choose 2–120 whole teeth, a module of 0.5–5 mm and a `faceWidth` and `baseThickness` of 0.1–1,000 mm each. Optional `travel` accepts −10,000 to 10,000 mm. Optional `toothThinning` reduces the total thickness per tooth by up to one quarter of the module. Both default to zero. The `formulas` object accepts all rack dimensions, including [mounting extensions](#extend-a-gear-rack). Use a unitless number for `teeth`, angles for `pressureAngleDegrees` and [`helixAngleDegrees`](#mesh-a-helical-rack), and lengths for the others.

To try another position, set the rack's `travel` to 6.283185307 mm and the pinion's `phaseDegrees` to 15. This advances each by one tooth. These are independent settings. For an in-place edit, pass the saved rack feature ID as `replace`, omit `componentID` and resend the full definition. Keep any desired formulas or explicitly clear them with `"formulas":{}`.

#### Mesh a helical rack

Open a copy of [Kochab Rack Drive](../Examples/collections/gears.md#183-kochab-rack-drive). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to set `helix` from 24° to 0°. Apply the ready plan. The chevrons straighten and the backing shortens as the extra stock for the angled teeth disappears.

With the pinion on the rack's +Y side and both +Z axes aligned, use the **same signed helix angle** for the rack and pinion. Match their transverse module and pressure angle. For a [herringbone pinion](#make-a-herringbone-gear), set `herringbone: true` on both parts and align the centers of their face widths.

To inspect the rack alone, pass these steps to `maccad_preview_plan` in an empty document.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"helix","kind":"angle","formula":{"text":"24 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_gear_rack","arguments":{
    "teeth":9,"module":2,"faceWidth":12,"baseThickness":4,"travel":4,
    "leftExtension":6,"rightExtension":10,"herringbone":true,
    "formulas":{"helixAngleDegrees":"helix"}}}
]
```

The angle runs from +Z toward +X and accepts −45° to +45°. In this example `spanShiftMM` is 6 × tan(24°), about +2.671 mm. The middle tooth starts at X = 4 mm, reaches X = 6.671 mm halfway across, and returns to X = 4 mm at Z = 12 mm. The backing grows to the right. Including both mounting extensions, `lengthMM` is about 75.220 mm. At 0° it drops to 72.549 mm.

For a single helix, set `herringbone: false` (the default). The shift then spans the whole face width. Try `helixAngleDegrees: -24` with `"formulas":{}` in a replacement. The teeth shift about 5.343 mm toward −X, so `leftEndMM` moves left while `rightEndMM` stays at its straight-rack coordinate. The tooth count and `toothedLengthMM` stay fixed.

#### Extend a gear rack

Use `leftExtension` and `rightExtension` to leave flat stock for mounting holes beyond the teeth. Each adds 0–1,000 mm of base along −X or +X, respectively. Both default to zero. The teeth at Z = 0 stay centered at `travel` even when one end is longer.

Try these steps in an empty document. The middle tooth sits at X = 4 mm.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"mount_pad","kind":"length","formula":{"text":"8 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_gear_rack","as":"rack","arguments":{
    "teeth":9,"module":2,"faceWidth":8,"baseThickness":4,"travel":4,
    "rightExtension":14,"formulas":{"leftExtension":"mount_pad"}}}
]
```

The preview reports `leftExtensionMM` of 8 and `rightExtensionMM` of 14. The teeth span nine pitches, so `toothedLengthMM` is about 56.549 mm and the overall `lengthMM` is about 78.549 mm. The signed X limits are `leftEndMM` ≈ −32.274 and `rightEndMM` ≈ 46.274.

After applying, change `mount_pad` to 18 mm. Only the left end moves, adding 10 × 4 × 8 = 320 mm³ of stock. To remove the extensions with `replace`, resend the full rack definition, omit both extension inputs and clear their formulas. Try the editable [Rasalas Rack Slide](../Examples/collections/gears.md#171-rasalas-rack-slide) to see the mounting stock on a finished part.

### Create and edit a helical coil

Call `maccad_helical_coil` with the document and revision, or pass this step to `maccad_preview_plan`. It winds 2 mm round wire around the Z axis for 3¼ turns. The first end is centered at [10, 0, 0] mm. The last end is centered at [0, 10, 16.25] mm.

```json
{"command":"maccad_helical_coil","as":"coil",
 "arguments":{"meanDiameter":20,"wireDiameter":2,"pitch":5,"turns":3.25,"hand":"right","phaseDegrees":0}}
```

The **mean diameter** runs through the center of the wire. This coil has an 18 mm inner diameter and a 22 mm outer diameter. Each turn advances 5 mm along +Z. Both ends are cut perpendicular to the wire path, so `overallHeightMM` (about 18.244 mm) includes more than `riseMM` (16.25 mm). The centerline length `wireLengthMM` is about 204.849 mm.

| Argument | Accepted values |
| --- | --- |
| `meanDiameter` | Starting diameter measured through the wire centerline, 2–500 mm |
| [`endMeanDiameter`](#taper-a-coil) | Optional final centerline diameter, 2–500 mm. Omit for a cylindrical coil. |
| `wireDiameter` | Outside diameter of the wire or tube, or radial strip width, 0.2–50 mm and at most half the smaller mean diameter |
| `wallThickness` | For tubing only, use 0.01 mm through `wireDiameter / 2 − 0.01` mm. |
| [`stripThickness`](#wind-a-rectangular-strip) | For rectangular strip only, use 0.2–50 mm and at most half the mean diameter. |
| `pitch` | Starting axial advance, 0.25–500 mm per turn |
| [`endPitch`](#vary-coil-pitch) | Optional final axial advance, 0.25–500 mm per turn. Omit for constant pitch. |
| `turns` | 0.25–40, including fractions |
| `hand` | `right` (default) winds counterclockwise viewed from +Z as the wire rises. `left` winds clockwise. |
| `phaseDegrees` | −360° to +360° from +X, positive counterclockwise. Defaults to zero. |

Keep the rise within 10,000 mm and leave clearance between adjacent turns. A pitch just above the wire diameter can still allow contact. Review the preview before applying.

Use `formulas` for any numeric field. For example, define the unitless parameter `winding` and add `"formulas":{"turns":"winding"}` to the arguments. Changing `winding` from 3.25 to 3.5 moves the last center to [−10, 0, 17.5] mm. Use lengths for the diameters, wall and pitch, and an angle for `phaseDegrees`.

To edit in place, pass the saved coil feature ID as `replace`, omit `componentID` and send the complete definition. Resend the formulas you want to keep or clear them with `"formulas":{}`. The feature and body IDs stay the same.

#### Wind a hollow tube

To use 2 mm tubing on the same path, add a 0.25 mm wall. Try this plan in an empty document. A wall formula needs a numeric `wallThickness` to enable the tube.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"tube_wall","kind":"length","formula":{"text":"0.25 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_helical_coil","as":"coil",
   "arguments":{"meanDiameter":20,"wireDiameter":2,"pitch":5,"turns":3.25,
                "wallThickness":0.25,"formulas":{"wallThickness":"tube_wall"}}}
]
```

The coil result reports `section: "hollowTube"`, `wallThicknessMM: 0.25` and `tubeInnerDiameterMM: 1.5`. Increase `tube_wall` to 0.5 mm to narrow the bore to 1 mm. The space inside the winding (`innerDiameterMM`) stays at 18 mm and the coil's outside diameter stays at 22 mm. To return to `section: "solidWire"`, omit `wallThickness` on replacement and send `"formulas":{}` to remove the wall formula.

#### Wind a rectangular strip

For a flat spring, supply `stripThickness` and use `wireDiameter` as the radial width of the strip. Width points outward from the axis. Thickness runs across the other side of the rectangle, perpendicular to both the width and the helical path. Use a constant diameter and pitch. Omit `wallThickness`, `endMeanDiameter` and `endPitch`.

Try these plan steps in an empty document. The 6 mm wide strip advances 4 mm per turn. The formula sets its thickness to 1.25 mm. Include a numeric `stripThickness` even when binding a formula.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"gauge","kind":"length","formula":{"text":"1.25 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_helical_coil","as":"spring","arguments":{
    "meanDiameter":30,"wireDiameter":6,"stripThickness":1,"pitch":4,"turns":1.25,
    "formulas":{"stripThickness":"gauge"}}}
]
```

Check for `section: "rectangularStrip"`, `stripWidthMM: 6`, `stripThicknessMM: 1.25`, `riseMM: 5` and `innerDiameterMM: 24`. The tilted outer corners make `outerDiameterMM` slightly larger than 36 mm. Increase `gauge` to 1.5 mm to thicken the strip while keeping the same centerline. The volume increases by 20%.

To switch back to round wire, replace the feature with the same mean diameter, pitch and turns, set `wireDiameter` to 2, omit `stripThickness` and send `"formulas":{}`. For a complete model, open [Hamal Strip Spring](../Examples/collections/hardware.md#167-hamal-strip-spring).

#### Taper a coil

Supply `endMeanDiameter` to vary the centerline diameter linearly along a winding of solid wire or hollow tubing. This plan winds 2 mm tubing from a 20 mm mean diameter down to 12 mm over 1¼ turns. Include a numeric `endMeanDiameter` when binding its formula.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"end_size","kind":"length","formula":{"text":"12 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_helical_coil","as":"coil","arguments":{
    "meanDiameter":20,"endMeanDiameter":12,"wireDiameter":2,"wallThickness":0.25,
    "pitch":5,"turns":1.25,"formulas":{"endMeanDiameter":"end_size"}
  }}
]
```

The preview reports `meanDiameterMM` of 20 and `endMeanDiameterMM` of 12. Change `end_size` to 28 mm with `maccad_set_parameters`. The winding now flares outward. Its first center stays at [10, 0, 0] mm, and its last center moves from [0, 6, 6.25] to [0, 14, 6.25] mm. The rise stays at 6.25 mm. The centerline length and overall height account for the changing diameter.

On a taper, use `innerDiameterMM` and `outerDiameterMM` as conservative limits for a coaxial shaft and housing. The inner limit is the smaller mean diameter minus the stock OD. The outer limit is the larger mean diameter plus the stock OD. In this example the limits change from 10 and 22 mm to 18 and 30 mm. The tube bore, `tubeInnerDiameterMM`, stays at 1.5 mm.

For solid wire, omit `wallThickness`. To return to a cylindrical winding on replacement, omit `endMeanDiameter` and remove its formula.

#### Vary coil pitch

Supply `endPitch` to change the local axial advance linearly over the turns. A larger final pitch spreads the turns out toward the top. A smaller value brings them closer together. You can vary the pitch on cylindrical or tapered coils, with solid wire or tubing.

This plan winds a tapered tube with a starting pitch of 5 mm per turn and a final pitch of 13 mm per turn. Include a numeric `endPitch` when using `formulas.endPitch`.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"exit_pitch","kind":"length","formula":{"text":"13 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_helical_coil","as":"coil","arguments":{
    "meanDiameter":20,"endMeanDiameter":12,"wireDiameter":2,"wallThickness":0.25,
    "pitch":5,"endPitch":13,"turns":1.25,"formulas":{"endPitch":"exit_pitch"}
  }}
]
```

The preview reports `pitchMM` of 5, `endPitchMM` of 13 and `averagePitchMM` of 9. Multiply the average by 1.25 turns to get `riseMM` of 11.25 mm. Change `exit_pitch` to 3 mm with `maccad_set_parameters`. The rise drops to 5 mm, moving the final center from [0, 6, 11.25] to [0, 6, 5] mm. The end diameter and wall thickness stay fixed.

MacCad checks turn clearance using the smaller pitch. For a steep change over a short winding, keep `abs(endPitch − pitch) / (4π² × turns)` at or below the smaller mean radius. Increase the turn count or reduce the pitch change if you exceed that limit.

Equal pitches keep the end dimension available for later edits. To use a single pitch again, omit `endPitch` when replacing the feature and remove the corresponding formula. Include the taper and wall dimensions if you want to keep them.

### Match fasteners and holes

Call `maccad_hardware_catalog` without a document to read all 16 sizes, or filter by `series` (`metricCoarse`, `unc`, `unf`) or `size`. Each row gives the nominal diameter, pitch, clearance and tap-drill diameters, head diameter and height, [matching counterbore](#fit-a-socket-head), socket width across flats and socket depth in millimeters. A catalog query can also run inside a modeling plan.

Use the returned `size` key with `maccad_socket_head_fastener`, a Hole `preset` or a Thread. This example creates one blank on the XY plane. The underside of its head sits at Z = 0 and the shank extends along −Z.

~~~json
[
  {"command":"maccad_hardware_catalog","as":"stock","arguments":{"size":"1/4-20"}},
  {"command":"maccad_socket_head_fastener","as":"blank",
   "arguments":{"size":"$stock.items.0.size","length":12.7,"name":"Half-inch grip"}}
]
~~~

Supply `length` in mm, optionally with `lengthFormula`. To change a saved blank's size or length, pass its feature ID as `replace` and omit `componentID`. Resend the formula to keep it. A literal length alone replaces the formula. Apply or cancel the plan after reviewing `size`, `lengthMM` and `bodyID`. The smooth blank supports clearance checks. Use [Thread](#model-a-thread-from-a-cylindrical-wall) to add helical geometry.

In [Vela](../Examples/collections/hardware.md#37-vela-hardware-rail), change `grip` to 24 mm and compare the measured gaps with half the difference between `clearanceMM` and `nominalDiameterMM`.

#### Fit a socket head

Open a copy of [Marfik Clamp](../Examples/collections/fixtures.md#190-marfik-clamp). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `lift` from 0 mm to 12 mm and apply the ready plan. One M6 fastener rises to reveal the counterbore. The other three stay flush. Reset `lift` to 0 mm to seat the head between Z = 11 mm and Z = 17 mm.

Pass `{"size":"m6"}` to `maccad_hardware_catalog`. The [socket-head clearance preset](solid-modeling.md#fit-a-socket-head) links three dimensions to the selected size.

| Catalog field | M6 | Purpose |
| --- | ---: | --- |
| `clearanceMM` | 6.6 mm | Through diameter for the 6 mm shank |
| `socketHeadCounterboreDiameterMM` | 10.6 mm | Seat diameter for the 10 mm head |
| `socketHeadCounterboreDepthMM` | 6 mm | Seat depth equal to the head height |

Both the head and shank have **0.3 mm radial clearance**. Use `preset: {"size":"m6","kind":"socketHeadClearance"}` with `maccad_hole`. Omit `diameter`, `entrance` and their formulas. To control the seat separately, use `kind: "clearance"` with a custom `entrance`.

In an empty document, pass these steps to `maccad_preview_plan`. The plate spans Z = −4 to 6 mm, so the seat floor lies at Z = 0 where the fastener blank starts. The center hole uses the plate face. The right hole uses [sketch-plane capture](#drill-seats-from-a-sketch-plane). The left point stays undrilled.

```json
[
  {"command":"maccad_create_sketch","as":"outline","arguments":{
    "plane":"XY","shape":"rectangle","origin":[-24,-12],"width":48,"height":24,"offset":-4}},
  {"command":"maccad_extrude","as":"plate","arguments":{"sketch":"$outline","distance":10}},
  {"command":"maccad_hole","arguments":{
    "placement":{"type":"face","origin":"faceCentroid","face":{"body":"$plate.bodyID","cap":"end"},"center":[0,0]},
    "preset":{"size":"m6","kind":"socketHeadClearance"},"depth":{"type":"throughAll"}}},
  {"command":"maccad_create_sketch_geometry","as":"layout","arguments":{"plane":"XY","offset":6,"entities":[
    {"id":"right","type":"point","position":[14,0]},{"id":"left","type":"point","position":[-14,0]}]}},
  {"command":"maccad_hole","arguments":{
    "placement":{"type":"sketchPlane","sketch":"$layout","direction":"reverse","centers":["$layout.entityIDs.right"]},
    "captureTargets":true,"preset":{"size":"m6","kind":"socketHeadClearance"},"depth":{"type":"throughAll"}}},
  {"command":"maccad_socket_head_fastener","arguments":{"size":"m6","length":28}}
]
```

Apply the plan. Call `maccad_measure` with `kind: "clearance"`, the plate ID as `body` and the fastener ID as `otherBody`. Expect zero `distanceMM` at the seat floor and zero `overlapMM3`. The minimum distance measures the face contact. The radial clearance is half the difference between each opening and its matching fastener diameter.

#### Seat a fastener

In a copy of [Alphecca Sliding Clamp](../Examples/collections/fixtures.md#191-alphecca-sliding-clamp), change `station` from 22 mm to 38 mm with [`maccad_edit_parameter`](#edit-a-single-parameter). Both M6 screws on the red slide follow their counterbores by 16 mm. The [seat](solid-modeling.md#seat-a-fastener) stores an edge reference, so the original search coordinates only matter when you choose the rim.

To try this on the plate from [Fit a socket head](#fit-a-socket-head), insert these two steps at the end of that plan before previewing it. The right counterbore has two concentric circular edges at [14, 0, 0] mm. Select the inner one by its 3.3 mm radius. `expectedCount` stops the plan if the selection is ambiguous.

```json
[
  {"command":"maccad_get_topology","as":"rim","arguments":{
    "body":"$plate.bodyID","space":"authored","kind":"edge","expectedCount":1,
    "filter":{"curve":"circle","radiusMM":3.3,"nearPointMM":[14,0,0],"withinMM":0.001}}},
  {"command":"maccad_socket_head_fastener","arguments":{
    "size":"m6","length":28,"seat":"$rim.items.0.selector","twistDegrees":15}}
]
```

Choose a full circular edge adjoining a planar face. A new bolt inherits the support's component unless you supply `componentID`. Review `seat`, `gapMM`, `twistDegrees` and `flip` in the result. A positive `gap` lifts the head in millimeters. `twistDegrees` rotates the socket about the seat normal. `flip: true` reverses the bolt. For a driven seat, pass `"formulas":{"gap":"lift","twist":"clocking"}` with length and angle parameters.

To edit, pass `replace` with the fastener feature ID, `size` and `length`. Resend `lengthFormula` to keep it. Omitted seat settings persist. A literal offset replaces that offset's formula, and an explicit `formulas` object replaces both offset bindings. Use `formulas: {}` to clear both. To move the bolt to another hole, query topology with `beforeFeatureID` set to the fastener ID and pass the new selector as `seat`. To return the bolt to its local origin, send `detach: true` and omit all seat settings.

#### Place fasteners through plates

Use the first five steps of [Fit a socket head](#fit-a-socket-head) in a blank document, omitting the last screw step. Apply the plate and holes. Read the current revision, then call `maccad_get_topology` with `{"kind":"edge","space":"authored","filter":{"radiusMM":3.3,"nearPointMM":[0,0,0],"withinMM":0.001},"expectedCount":1}` on the plate to find the central seat floor. Send its `items[0].selector` to `maccad_place_fasteners` with the following arguments, replacing the placeholders and revision.

```json
{
  "document": "<document>",
  "revision": 1,
  "seat": {"body":"<body>", "featureID":"<featureID>", "reference":"<reference>"},
  "size": "m6",
  "nut": true,
  "washer": false,
  "matching": true,
  "preview": false
}
```

Expect two seats, 4 mm of measured grip below each counterbore, 0.30 mm of radial clearance and a suggested 12 mm screw. The Ø12 mm washer would overlap the Ø10.6 mm recess. For plain holes, use `washer: true` to add a washer under the head. Omit `size` to use the nearest clearance preset, or select an entry from `sizes` explicitly. `gripMM` allows additional thickness. `lengthMM` overrides the length below the head.

Set `preview: true` to build a checked plan. Poll `maccad_plan_status` for the document until the same `planId` is ready, then pass that ID to `maccad_apply_plan` or `maccad_cancel_plan`. Read `maccad_procurement` after applying for the purchased hardware. The [placement guide](solid-modeling.md#place-fasteners-through-plates) explains stack detection and the nominal geometry limits.

### Model a thread from a cylindrical wall

1. Call `maccad_get_topology` with the body ID, `kind: "face"`, `space: "authored"` and `filter: {"surface":"cylinder"}`. Pass a face's `selector` as `wall` to `maccad_get_thread_rims`. Both queries work in a modeling plan.
2. Inspect `isInternal`, `stockDiameterMM`, `availableLengthMM`, `centerMM` and the `inward` direction. `matchingSizes` compares the stock diameter with catalog drill or shaft sizes. The native preview checks the selected entry, runout and remaining material.
3. Call `maccad_thread` with the document, revision, chosen rim's `selector` as `support` and `length` in mm. Use a catalog `size` such as `m10` or `1/4-20`, or specify both `nominalDiameter` and `pitch` in mm. Review and apply or cancel the plan.

Catalog and left-hand threads have entry relief. For custom right-hand threads, include `startOffset` (even zero) for relief or omit it to start at the rim. Formula keys are `length`, `startOffset` with relief, and `nominalDiameter` and `pitch` with custom sizes. See [thread length and runout](solid-modeling.md#model-a-thread).

To reverse [both threads in example 10](../Examples/collections/start.md#reverse-the-metric-thread-pair), pass each saved thread's feature ID as `beforeFeatureID` on both queries. Match the saved rim reference. Create two `maccad_thread` steps with their respective `support`, `replace` set to the original thread feature ID, `size: "m10"`, `hand: "left"`, `length: 4.5`, `startOffset: 0.5` and `formulas: {"length":"engagement"}`. Apply both changes together. To clear existing formulas during replacement, explicitly pass `formulas: {}`.

### Fit a part around a source body

`maccad_fitted_part` builds a separate solid around the source's local rectangular bounds. Choose `enclosure` for an open top, `bracket` for a floor and back, or `sleeve` for two open ends. Send the document and revision with the source body ID, optionally pinning its version with `featureID`.

~~~json
{
  "source": "<heat sink body ID>",
  "kind": "enclosure",
  "clearance": 1,
  "thickness": 2,
  "formulas": {"clearance": "fit_gap", "thickness": "wall"}
}
~~~

Omit formulas for literal millimeters. Check the resolved `fit`, `bodyID` and `targetVersions` in the ready plan, then apply or cancel. To edit a saved fit, pass its feature ID as `replace` and provide the new source, shape and dimensions. Include formulas you want to retain, or pass `formulas: {}` to clear them.

New fits follow the source pose by default. Set `followsSource: false` to hold the current placement while still updating dimensions. An edited fit keeps the previous follow setting unless you change it.

Try the [Kepler Fit Kit](../Examples/collections/hardware.md#36-kepler-fit-kit). After changing the parameters, call `maccad_measure` with `kind: "clearance"`, `body` and `otherBody` for each matched pair. Expect `distanceMM` of 3 and `overlapMM3` of 0.

### Repeat a machining feature

`maccad_repeat_feature` creates an associative repeat from a single-center Hole (except To Face), a fixed-depth Extrude Cut or a single-stock fixed-depth Extrude Join. Use the source **feature** ID. The native evaluator follows the stock through intervening edits and rigid moves. Changing the original machining dimensions updates its copies.

For a new circular repeat like **Radial vanes** in [Helios](../Examples/collections/flow.md#34-helios-impeller), supply the current document and revision with these arguments.

~~~json
{
  "source": "<Curved vane feature ID>",
  "arrangement": "circular",
  "center": [0, 0],
  "count": 12,
  "sweepDegrees": 360,
  "formulas": {"count": "vane_count"}
}
~~~

For `linearX` or `linearY`, supply signed `spacing` in mm and an optional [`angleDegrees`](#angle-a-linear-feature-repeat). Dimensions use the source plane. Count includes the original and ranges from 2 to 32. All arrangements accept `formulas.count`. Lines also accept `spacing` and `gridAngle` formulas. Circles accept `centerX`, `centerY` and `sweep` formulas.

Inspect `targetVersions` and `changes` in the ready plan. Each change lists a body ID, the affected `copyIndices` starting at 1 (the original is 0), and signed `volumeChangeMM3`. Pass the plan ID to Apply or Cancel. To replace a saved layout, pass its feature ID as `replace` and supply the complete new layout for the same stock and operation. Include all formulas to keep, or `formulas: {}` to clear them.

Helios already contains the repeat. On a copy, use `maccad_set_parameters` to change `vane_count` to 18. The rotor should gain 5,998.2 mm³ and keep its ID.

### Angle a linear feature repeat

Use `maccad_repeat_feature` to run a row of holes, pockets or bosses at an angle. Set the top-level `angleDegrees` from −360° to 360° or bind `formulas.gridAngle` to an angle parameter. The default is 0°. Positive angles turn counterclockwise from the source plane's +X axis for `linearX` or +Y axis for `linearY`. Negative spacing reverses the direction. Each copy keeps the seed's orientation.

For a fixed-depth pocket on an XY sketch with a named `slope` parameter, supply the document and revision with these arguments.

```json
{
  "source": "<Pocket cut feature ID>",
  "arrangement": "linearY",
  "count": 3,
  "spacing": 6,
  "formulas": {"gridAngle": "slope"}
}
```

At `16 deg`, the last pocket lands 3.31 mm left and 11.54 mm above the source. Check `arrangement`, `spacingMM` and `gridAngleDegrees` in the preview result. To fix the direction, replace `formulas` with `"angleDegrees":16` when creating the repeat. For a circular repeat use `sweepDegrees` and omit both linear angle inputs.

On a copy of [Acamar Cooling Bridge](../Examples/collections/cooling.md#198-acamar-cooling-bridge), use `maccad_set_parameters` to change `slope` from `16 deg` to `-16 deg`. The row tilts the other way around the middle fin. The seed sketches also use `slope` to keep the array centered. See [Angle a linear feature repeat](solid-modeling.md#angle-a-linear-feature-repeat) for the editor controls.

### Capture intersecting stock

For a new fixed-depth Extrude Join or Cut, Through All Cut, Revolve Join or Cut, or sketch-plane Hole, set `captureTargets: true` and omit `target`, `targets` and `preview`. MacCad opens a modeling plan. A Join can name a captured `primaryTarget` to keep its body ID.

To update an existing operation, open a copy of [Strata Drill Stack](../Examples/collections/fixtures.md#32-strata-drill-stack) and read the feature ID of **Eight guide holes** from `maccad_get_model`. Call `maccad_capture_targets` with `document`, `revision` and that `featureID`. MacCad tests for positive overlap with stock in the same component at that step, including hidden bodies. A saved Join keeps its primary when it still overlaps unless you choose a different `primaryTarget`.

Review `results[0].targetVersions` in `maccad_plan_status` when ready. Strata should list the bottom, center and upper plates in order. The carrier came later and stays solid. Pass the plan ID to `maccad_apply_plan` or `maccad_cancel_plan`. Apply saves explicit target versions, so later edits never silently add stock. Recapturing an unchanged list reports a failed plan without adding an Undo step.

### Exchange sketch DXF

Call `maccad_import_sketch_dxf` with the current `revision`, an absolute `path`, and `plane` set to `XY`, `XZ`, or `YZ`. Omit `units` or use `file` to read declared insertion units. For an explicit override use `mm`, `cm`, `m`, `in`, or `ft`. The optional `name` labels the sketch.

The command opens a native modeling-plan preview. Read `maccad_plan_status`, then pass its plan ID to `maccad_apply_plan` or `maccad_cancel_plan`. Apply creates an editable sketch in one Undo step. A multi-step plan can import the DXF under an alias and use that alias as the sketch for a later Extrude. [Preview and apply a modeling plan](#preview-and-apply-a-modeling-plan)

To export, call `maccad_export_sketch_dxf` with the current `revision`, the finished `sketch` ID, an absolute `path`, and output `units`. Omit the profile fields to export complete sketch contours, pass `profileCurves` for a subset of complete contours, or pass `profileRegion` from `maccad_get_sketch_regions` to export one bounded region with its openings. The file has full-scale analytic lines, arcs, and circles in the sketch's local coordinates. Set `overwrite: true` to replace an existing destination.

### Mirror a body

Use `maccad_body_mirror` with a document, revision, target body ID and either a datum `plane` or a planar `face` selector. Pin the input version with `featureID`. The signed `offset` in mm moves the plane along its normal. A formula in `offsetFormula` can reference a named dimension. The reflected geometry moves twice as far as the plane.

In [Aquila](../Examples/collections/fixtures.md#38-aquila-bridge-clamp), these plan steps follow machining the right wing. Bind `wing.bodyID` to its body and define the length `opening` first.

```json
[
  {"command":"maccad_body_mirror","as":"fixed","arguments":{"target":"$wing.bodyID","plane":"YZ","result":"joinSource"}},
  {"command":"maccad_body_mirror","as":"moving","arguments":{"target":"$fixed.bodyID","featureID":"$fixed.featureID","plane":"XZ","offsetFormula":"opening / 2"}}
]
```

`joinSource` keeps the target ID and requires connected halves that add material. The default `newBody` returns a separate solid as both `bodyID` and `copyBodyIDs.0`. Check the proposed bodies, then apply or cancel. To edit a mirror, pass its feature ID as `replace`, the original target, a plane or face at that history step, and the desired offset. Keep the result mode. Resend an existing formula or pass an explicit number to discard it.

### Pattern cutters, cut a plate and split the result

`maccad_body_pattern`, `maccad_boolean` and `maccad_split_body` each start a native preview. Pass the document, revision and target body ID. Optionally pin the target's current `featureID`. Review the proposed geometry with `maccad_plan_status`, then apply or cancel the plan. Use `maccad_preview_plan` to combine the operations into one Undo step.

Set `keepOrientation: true` on `maccad_body_pattern` alongside the circular `pattern` object to [keep the copies parallel](solid-modeling.md#keep-circular-copies-parallel). The source bounds center travels around the specified axis. The default is false. For [Libra](../Examples/collections/fixtures.md#107-libra-socket-carousel), the source connector is centered at (74, 0) mm on XY.

```json
{"plane":"XY","keepOrientation":true,"pattern":{"type":"circular","center":[0,0],"count":8,"sweepDegrees":360}}
```

To edit the existing [Libra](../Examples/collections/fixtures.md#107-libra-socket-carousel) fixture, open a copy and read the **Connector orbit** feature ID from `maccad_get_model`. Call `maccad_edit_body_pattern` with the document, revision, `featureID` and `keepOrientation: false`. Inspect the preview with `maccad_plan_status`. The result includes `copyBodyIDs`, `keepOrientation`, `result` and `inputVersions`. Apply and repeat with `keepOrientation: true` to line up the slots again.

- Leave out `pattern` to keep the current layout and formula bindings. Use `formulas` to change specific bindings, such as `{"columnSpacing":"14 mm"}` on a grid.
- Use `omittedPositions` on either body pattern command to [skip copies](solid-modeling.md#skip-body-copies). Try `[{"instance":3},{"instance":7}]` on Libra. For grids use `[{"row":2,"column":3}]`. Addresses start at one. Keep the source and at least one copy. Receipts return `omittedPositions` including any gaps outside the current count. Send `[]` to restore all copies.
- A complete replacement `pattern` resets the omissions and dimension bindings. Supply new ones in the same call if needed. Switching to a rectangular layout clears Keep Orientation.
- Set `result` to `newBody` or `joinSource` to change how the copies are combined. The original source and support stay in place. Review downstream changes before applying.

In a new document, pass these `steps` to `maccad_preview_plan`. The plate is 24 × 12 × 8 mm. A row of three 4 mm cutters drills the stock. Splitting at X = 8 mm leaves one hole on the negative side and two on the positive side.

```json
[
  {"command":"maccad_create_sketch","as":"outline","arguments":{"plane":"XY","shape":"rectangle","width":24,"height":12}},
  {"command":"maccad_extrude","as":"plate","arguments":{"sketch":"$outline","distance":8}},
  {"command":"maccad_create_sketch","as":"circle","arguments":{"plane":"XY","shape":"circle","origin":[4,6],"radius":2}},
  {"command":"maccad_extrude","as":"tool","arguments":{"sketch":"$circle","distance":10}},
  {"command":"maccad_body_pattern","as":"row","arguments":{"target":"$tool.bodyID","plane":"XY","pattern":{"type":"rectangular","columns":3,"rows":1,"columnSpacing":8}}},
  {"command":"maccad_boolean","as":"drilled","arguments":{"target":"$plate.bodyID","operation":"cut","tools":["$tool.bodyID","$row.copyBodyIDs.0","$row.copyBodyIDs.1"]}},
  {"command":"maccad_split_body","as":"halves","arguments":{"target":"$drilled.bodyID","featureID":"$drilled.featureID","plane":"YZ","offset":8}},
  {"command":"maccad_set_body","arguments":{"body":"$halves.positiveBodyID","name":"Two holes"}}
]
```

New bodies from a pattern, mirror or split start with the source appearance and [saved density](#measure-with-saved-densities). Set these on the source with `maccad_set_body` before copying it. To give one copy its own finish or density, use its returned ID in a second `maccad_set_body` step. Changing a preset leaves the original STEP color intact.

- **Body Pattern** takes one datum `plane` or a planar `face` selector. Counts include the source. For a circular pattern use `{"type":"circular","count":6,"center":[0,0],"sweepDegrees":360}`. The default `newBody` result returns only the new copies in `copyBodyIDs`. Choose `joinSource` for overlapping copies. The optional `formulas` object accepts `columns`, `rows`, `columnSpacing`, `rowSpacing`, `gridAngle` for grids or `instances`, `patternCenterX`, `patternCenterY`, `sweep` for circles.
- **Boolean** accepts `union`, `cut` or `intersect` and 1–32 distinct tool body IDs. The target retains its ID. Set `keepTools` to true to preserve the tools.
- **Split Body** takes one `plane`, `face` or earlier `sketch` ID. The signed `offset` follows the support normal in millimeters and defaults to zero. Use `offsetFormula` for a named length. Set `result` to `both` (default), `keepPositive` or `keepNegative`. Only retained sides have a `negativeBodyID` or `positiveBodyID`. The negative half keeps the target ID.

### Rotate a rectangular solid pattern

Use `pattern.angleDegrees` to set the grid direction for Body Pattern, a face Hole with one center, or a patterned Extrude or Revolve in Join or Cut mode. The angle runs from −360° to 360° and defaults to zero. Positive angles turn the steps counterclockwise in the support plane. The seed stays put and each copy keeps its orientation. On Revolve, the top-level `angleDegrees` still sets the sweep.

To drive the grid with a parameter, use `formulas.gridAngle`. Pass these steps to `maccad_preview_plan` in a new document. The four tabs stay parallel. At 20°, the second column starts 11.28 mm to the right and 4.10 mm above the seed.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[{"name":"rake","kind":"angle","formula":{"text":"20 deg","lengthUnit":"mm"}}]}},
  {"command":"maccad_create_sketch","as":"tab","arguments":{"plane":"XY","shape":"rectangle","origin":[0,0],"width":3,"height":2}},
  {"command":"maccad_extrude","as":"source","arguments":{"sketch":"$tab","distance":4}},
  {"command":"maccad_body_pattern","arguments":{"target":"$source.bodyID","plane":"XY",
    "pattern":{"type":"rectangular","columns":2,"rows":2,"columnSpacing":12,"rowSpacing":-8},"formulas":{"gridAngle":"rake"}}}
]
```

Check `gridAngleDegrees` in the preview step result. For a fixed direction, remove `formulas` and put `"angleDegrees":20` inside `pattern`. To change only the binding on a saved Body Pattern, send `maccad_edit_body_pattern` with the document, revision, feature ID and `formulas`. Leave out `pattern` to keep skipped positions and other bindings.

Try a copy of [Furud Index Plate](../Examples/collections/fixtures.md#197-furud-index-plate). Change `rake` from `20 deg` to `-20 deg` with `maccad_set_parameters`. The column direction now slopes down from the seed. See [Rotate a rectangular solid pattern](solid-modeling.md#rotate-a-rectangular-solid-pattern) for the corresponding editor controls.

### Pattern a body along a helix

Use `type: "helical"` on `maccad_body_pattern` or `maccad_edit_body_pattern` to rotate and advance a solid at each position. These `maccad_preview_plan` steps place 21 tabs around the Z axis. The source is position 1 at a radius of 10 mm. After 20 steps, the last tab has turned 240° and risen 80 mm.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"index_angle","kind":"angle","formula":{"text":"12 deg","lengthUnit":"mm"}},
    {"name":"spacing","kind":"length","formula":{"text":"4 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch","as":"tab","arguments":{
    "plane":"XY","shape":"rectangle","origin":[8,-1],"width":4,"height":2}},
  {"command":"maccad_extrude","as":"source","arguments":{"sketch":"$tab","distance":2}},
  {"command":"maccad_body_pattern","as":"stairs","arguments":{
    "target":"$source.bodyID","plane":"XY",
    "pattern":{"type":"helical","center":[0,0],"count":21,"angleStepDegrees":12,"axialStep":4},
    "formulas":{"angleStepDegrees":"index_angle","axialStep":"spacing"}}}
]
```

Choose one datum plane or planar face. The axis passes through `center` in that support's coordinates. A positive angle turns counterclockwise viewed from the positive normal, and a positive axial step advances along that normal. Reverse either sign independently. Each angular step can reach ±360° with a minimum magnitude of 0.000001 radians. Each axial step has a magnitude of 0.001–100,000 mm. The count includes the source and ranges from 2 to 100. The preview reports the resolved `center`, `count`, `angleStepDegrees` and `axialStep`.

Try `maccad_edit_body_pattern` with the saved feature ID and `"formulas":{"axialStep":"-spacing"}`. The tabs now descend while retaining their angular spacing. Add `"keepOrientation":true` to keep the tabs parallel, or `"omittedPositions":[{"instance":3}]` to skip the third position without shifting later copies. Use `"result":"joinSource"` when the copies overlap to form a single connected solid.

The helical formula keys are `instances`, `patternCenterX`, `patternCenterY`, `angleStepDegrees` and `axialStep`. To return to a circular pattern, supply a complete circular layout with a total `sweepDegrees` and use `sweep` for its angle formula. Helical steps apply only to Body Pattern.

### Create open frame sections

On [Brunel](skeleton-frames.md#choose-a-structural-section), call `maccad_frame` with the open document and current revision. The 13 rows include `iBeam`, `channel`, `angle` and `tee` profiles. Read the `source` of the Runway row to identify the master sketch. The runway uses the following member dimensions.

```json
{"from":1,"to":2,"profile":"iBeam","width":76,"height":94,"wall":6,"flangeThickness":9}
```

To edit the member, include its `featureID` in that object and pass it in the `members` array with the master `source` and `preview: true`. The web uses `wall`. Omitting `flangeThickness` gives the flanges the web thickness. Width and height are outside dimensions in mm. The path passes through the bounds center. Use `rollDegrees` to turn the profile around its axis.

### Make a gusset plate

Call `maccad_gusset` in the spatial or motion catalog with `document` and `revision`. On [Brunel](skeleton-frames.md#add-a-gusset-plate), find **East web plate** in `gussets`. To preview an edit, include its `source` and `featureID` with the following fields.

```json
{
  "preview": true,
  "plate": {
    "corner": 18, "armA": 6, "armB": 17,
    "legA": 128, "legB": 112, "thickness": 9,
    "insetB": 3.5, "relief": 12, "tipClip": 8, "holeDiameter": 30
  }
}
```

Omit `featureID` only to create a new plate. Omitted optional dimensions default to zero, including `offset` and `insetA`. Compare `layout.edgeClearanceMM`, `areaMM2`, `volumeMM3` and `polygon`. Repeat without preview to apply. For DXF export, make a separate read with the latest revision, saved feature ID and absolute `path` ending in `.dxf`. Use `overwrite: true` to replace an existing file. The profile is local to the plate with X along arm A.

### Fit a tubular brace

Use `maccad_frame` in the spatial catalog with the current `document` and `revision`. Read the cut list on [Galileo](skeleton-frames.md#fit-a-saddle-to-a-round-rail) and locate **Brace 1 • -1**. Send that row’s `source` and a `members` array. Include the row’s `featureID` to update it. Start with `preview: true`.

```json
{"from":5,"to":6,"profile":"circle","width":14,"wall":1.5,
 "startSaddle":1,"startStock":24,"endSaddle":3,"endStock":24}
```

The saddle station lies on the through axis. Stock is the full rail outside diameter in mm. Choose one joint per end. Set `startGap` or `endGap` for axial shortening. Read `cut.start.saddleAxis`, `cut.end.saddleAxis`, `cut.blankMM` and `cutListCSV`. Repeat without preview to commit. Compare the brace and each rail with `maccad_measure` in clearance mode at the assembled pose.

### Drive frame dimensions

To link a through tube to its cuts, define a length parameter `rail_od`. Include `"formulas":{"width":"rail_od"}` on the rail row of `maccad_frame`. Add `"formulas":{"startStock":"rail_od","endStock":"rail_od"}` on a brace with two saddle joints. [Try it on Galileo](skeleton-frames.md#drive-matching-members-from-one-parameter).

Each row still takes the regular member definition. Formulas override the numeric fields. Valid keys are `width`, `height`, `wall`, `flangeThickness`, `rollDegrees`, `startGap`, `endGap`, `startStock` and `endStock` where the profile and joint support them. Roll uses degrees, other values use mm. Read the returned `formulas` alongside `member`. Omit `formulas` on edit to retain existing links, send a complete object to replace them, or send `{}` to use only numeric values.

### Export a tube wrap

In the full or spatial catalog, read `maccad_frame`. Choose a round member and pass its `featureID` with `revision`, `document` and an absolute `path` to `maccad_export_tube_pattern`. Use `.pdf` for [full-size tiled pages](skeleton-frames.md#print-a-full-size-tube-wrap), `.svg` for one outline in millimeters or `.csv` for sampled wrap coordinates. Set `overwrite: true` only to replace an existing file.

For PDF, `paperSize` accepts `A4` (default), `A3`, `Letter` or `Tabloid`. The result includes `columns`, `rows` and `pages`. Up to 64 pages fit in one template. Check `widthAxis` for seam orientation and `blankMM` and `wrapMM` for the stock dimensions. The template follows the member before downstream machining.

### Plan frame stock

With the full, spatial or motion catalog, call `maccad_frame_stock` with `document`, `revision` and these [Galileo settings](skeleton-frames.md#plan-cuts-from-stock-bars).

```json
{"stockMM":1050,"kerfMM":2,"trimMM":8,"reuseMM":100,"copies":1}
```

Add a sketch `source` from `maccad_frame` to restrict the order. Omit it to include all enabled members. For export, add an absolute `path` ending in `.pdf` or `.csv`. To replace a file, include `overwrite: true`. Defaults are 2 mm kerf, 5 mm trim at each end, 100 mm recovery threshold and one set. Use up to three decimal places and 1–100 sets with at most 2,048 blanks in total.

Compare `barCount` with `plan.lowerBound` and check `plan.minimumProven`. Each bar’s one-based `group` identifies a section in `plan.sections`. Each cut carries its member feature ID, copy number and absolute start and stop in mm. Recompute after changing the model. The plan leaves the document untouched.

### Pattern a body at sketch points

In [Wezen Valve Cover](../Examples/collections/flow.md#192-wezen-valve-cover), change `spread` from 26 mm to 32 mm with [`maccad_edit_parameter`](#edit-a-single-parameter). The holes and M4 screws follow the same irregular layout. To build a similar assembly, use the same sketch entity IDs for the Hole centers and for `maccad_point_pattern`. Put the center of the [seated fastener](#seat-a-fastener) first.

Try these steps in a new document with `maccad_preview_plan`. The first point marks the source screw at [0, 0]. The two copies use the centers of a circle and an arc.

```json
[
  {"command":"maccad_socket_head_fastener","as":"seed","arguments":{"size":"m4","length":16}},
  {"command":"maccad_create_sketch_geometry","as":"layout","arguments":{"plane":"XY","entities":[
    {"id":"datum","type":"point","position":[0,0]},
    {"id":"ring","type":"circle","center":[26,15],"radius":2},
    {"id":"bend","type":"arc","center":[2,19],"radius":1,"startAngleDegrees":0,"sweepDegrees":90}]}},
  {"command":"maccad_point_pattern","as":"screws","arguments":{
    "target":"$seed.bodyID","sketch":"$layout",
    "centers":["$layout.entityIDs.datum","$layout.entityIDs.ring","$layout.entityIDs.bend"]}}
]
```

Choose 2–100 distinct center positions on one solved sketch. The first center is a reference. The source stays put and each copy moves by the vector from that first center to its own center. Any source offset and orientation carry through. See [Sketch Point Pattern](solid-modeling.md#pattern-a-body-at-sketch-points) for the interactive workflow.

By default, `result: "newBody"` gives separate linked copies. The result's `count` includes the source. `copyBodyIDs` starts at the second center, so `$screws.copyBodyIDs.0` identifies the screw on the circle. Use `result: "joinSource"` for overlapping solids that form one connected body with the source ID.

To edit, send `replace` with the pattern's `featureID` and the fields you want to change. Reorder the last two entries in `centers` and the returned copy IDs swap order while each screw keeps its identity. Keep the original source. To switch sketches, supply both `sketch` and `centers` from a sketch available before the pattern in history.

### Copy a body along a sketch curve

Use `maccad_path_pattern` to place copies along a line, arc, cubic spline, circle or [connected route](#follow-connected-sketch-curves). Pass the source body ID as `target`, a solved sketch ID as `sketch` and a `count` from 2 to 100 including the source. If the sketch has multiple eligible curves, pass the desired `entity` ID from `maccad_get_sketch` or a sketch creation receipt. Construction curves and isolated points are ineligible.

In a new document, preview these steps to arrange tabs around a semicircle. The first tab is centered at (10, 0) mm. Position 3 would be at (0, 10) mm. Skipping it leaves an opening there and keeps the last tab at (−10, 0) mm.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"stations","kind":"number","formula":{"text":"5","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch","as":"tab","arguments":{
    "plane":"XY","shape":"rectangle","origin":[8,-1],"width":4,"height":2}},
  {"command":"maccad_extrude","as":"seed","arguments":{"sketch":"$tab","distance":2}},
  {"command":"maccad_create_sketch_geometry","as":"track","arguments":{"plane":"XY","entities":[
    {"id":"rim","type":"arc","center":[0,0],"radius":10,"startAngleDegrees":0,"sweepDegrees":180}
  ]}},
  {"command":"maccad_path_pattern","as":"tabs","arguments":{
    "target":"$seed.bodyID","sketch":"$track","entity":"$track.entityIDs.rim",
    "count":5,"formulas":{"count":"stations"},"omittedInstances":[3]}}
]
```

The source stays in place. Copies rotate by the change in tangent and carry the source's offset from the starting point. Set `keepOrientation: true` to translate each copy without rotation. By default, the pattern fits the entire path and includes both endpoints on open curves. Choose [fixed pitch](#set-a-fixed-pitch) for a specific interval or [variable pitch](#vary-path-pattern-pitch) to spread copies out or bring them closer together. With `reverse: true` the reference point moves to the other end, so an offset source can produce a different layout. Circles start at local +X, proceed counterclockwise by default or clockwise when reversed, and skip the duplicate endpoint.

The default `newBody` result returns `copyBodyIDs` in travel order, excluding the source and omitted positions. Use `joinSource` for overlapping copies that form a connected solid. Omissions use unique one-based indices from 2 through 100. Keep at least one copy active. A skipped position beyond the current count stays reserved if the count grows.

To restore the missing tab and keep all five tabs parallel, call `maccad_path_pattern` with the document, current revision, `replace` set to the pattern's `featureID`, `omittedInstances: []` and `keepOrientation: true`. Omitted fields retain their values. To change spacing, edit the unitless `stations` parameter or supply a new `formulas.count` expression. A literal `count` with no formula removes the binding. A replacement keeps the source body and can use another sketch available before the pattern in history.

#### Follow connected sketch curves

Set `connected: true` to trace 2–16 lines, arcs or cubic splines joined end to end in one sketch. Choose an end curve of an open chain as `entity`. On a closed loop, choose the curve whose start should mark position 1. The route must have no branches.

Replace the last two steps of the tab example above with these steps to follow a 90° bend between two straight runs.

```json
[
  {"command":"maccad_create_sketch_geometry","as":"track","arguments":{"plane":"XY","entities":[
    {"id":"lead","type":"line","start":[10,0],"end":[18,0]},
    {"id":"bend","type":"arc","center":[18,8],"radius":8,"startAngleDegrees":-90,"sweepDegrees":90},
    {"id":"exit","type":"line","start":[26,8],"end":[26,16]}
  ]}},
  {"command":"maccad_path_pattern","as":"tabs","arguments":{
    "target":"$seed.bodyID","sketch":"$track","entity":"$track.entityIDs.lead",
    "connected":true,"count":5,"formulas":{"count":"stations"},"omittedInstances":[2]}}
]
```

The preview reports the three saved curve IDs in `segments`, `connected: true`, `closed: false` and a `pathLengthMM` of about 28.566. Spacing uses the full route length. With position 2 omitted, the first copy is at position 3, halfway around the bend and rotated 45°. The last tab is centered at (26, 16) mm and rotated 90°.

Use `reverse: true` to traverse the whole route backward. A closed loop keeps its start and places the source at the seam. The `segments` list stays in the original order.

On a `replace` call, omit `connected` to keep the saved curve IDs. If you extend the sketch, send `connected: true` to retrace the route and include the extension. Send `connected: false` to use the first curve alone. When switching to a different sketch or starting curve on a connected pattern, specify which behavior to use.

#### Set a fixed pitch

Supply `count` and `pitch` to space positions a fixed distance apart along the curve. Try replacing the last step of the connected example with this one.

```json
{"command":"maccad_path_pattern","as":"tabs","arguments":{
  "target":"$seed.bodyID","sketch":"$track","entity":"$track.entityIDs.lead",
  "connected":true,"count":5,"pitch":6,"formulas":{"count":"stations"}}}
```

The five positions lie 0, 6, 12, 18 and 24 mm along the 28.566 mm route. The preview reports `fit: false`, `pitchMM: 6` and `spacingMM: 6`. Set `reverse: true` to measure from the other end. The pitch must be at least 0.001 mm. The last position, even if omitted, must fit within the open path or leave at least 0.001 mm before a closed path repeats.

To drive the pitch from a length parameter named `spacing`, include `"formulas":{"pitch":"spacing"}` on a `replace` call. Supply a numeric `pitch` as well when first enabling fixed spacing. Editing only `count` preserves the pitch and its formula. Editing only `pitch` preserves the count and its formula. A numeric value replaces its own binding unless you resend that formula. An empty `formulas` object clears both bindings.

Send `fit: true` without a pitch or pitch formula to return to fitted spacing. This clears the saved pitch and its binding. The preview always reports the effective `spacingMM`. In fit mode it equals `pathLengthMM / (count − 1)` on an open route or `pathLengthMM / count` on a loop.

#### Vary Path Pattern pitch

To spread the tabs farther apart around the bend, replace the final step of the [connected route](#follow-connected-sketch-curves) example with this step.

```json
{"command":"maccad_path_pattern","as":"tabs","arguments":{
  "target":"$seed.bodyID","sketch":"$track","entity":"$track.entityIDs.lead",
  "connected":true,"count":5,"pitch":5,"endPitch":8,"omittedInstances":[3]}}
```

The four intervals increase linearly from 5 to 8 mm in steps of 1 mm. The positions fall at 0, 5, 11, 18 and 26 mm along the route. Omitting position 3 leaves the 11 mm spot empty. The preview reports `spacingMM` and `pitchMM` of 5, `endPitchMM` of 8 and `travelMM` of 26. Swap the two pitches to tighten the spacing toward the end.

Use at least three positions and set both pitches to at least 0.001 mm. Total travel equals `(count − 1) × (pitch + endPitch) / 2`, even when you skip the last position. On a closed route the remaining length forms the gap back to the source. Leave at least 0.001 mm for that gap.

To drive the final interval from a length parameter, add `"formulas":{"endPitch":"exit_pitch"}` after defining `exit_pitch`. On a `replace` call, omit `endPitch` to keep its value and formula, send `endPitch: null` to return to the starting pitch throughout, or send `fit: true` to clear both pitches and their bindings. Try the editable [Tarazed Spacing Track](../Examples/collections/fixtures.md#166-tarazed-spacing-track).

### Sweep a section along a route

These `maccad_preview_plan` steps build a hollow elbow. The section starts 4 mm along the first line. The connected sweep follows the remaining 16 mm of that line and a quarter turn. Inspect the returned `segments` before Apply.

```json
[
  {"command":"maccad_create_sketch_geometry","as":"route","arguments":{"plane":"XY","entities":[{"id":"run","type":"line","start":[0,0],"end":[20,0]},{"id":"bend","type":"arc","center":[20,10],"radius":10,"startAngleDegrees":-90,"sweepDegrees":90}]}},
  {"command":"maccad_create_sketch_geometry","as":"section","arguments":{"pathNormal":{"path":"$route","segment":"$route.entityIDs.run","position":"distanceFromStart","distance":4},"entities":[{"id":"outside","type":"circle","center":[0,0],"radius":3}]}},
  {"command":"maccad_sweep","arguments":{"section":"$section","path":"$route","startSegment":"$route.entityIDs.run","wallThickness":1}}
]
```

- For an open line, arc or spline use `start`, `end`, `distanceFromStart` or `distanceFromEnd`. For a circle use `start`, `quarterTurn`, `halfTurn`, `threeQuarterTurn` or `customAngle` with `angleDegrees`. Add `formula` to drive a distance or custom angle.
- Center a circle, rectangle, rounded rectangle or convex polygon (3–16 sides) at the section origin. Use `startSegment` to trace up to 16 connected segments, including a closed loop from an interior station. Alternatively pass an ordered `segments` array to limit the sweep. For a single segment, pass just its ID in the array.
- Omit `wallThickness` for solid stock. For a hollow sweep, supply the total `wallThickness` in millimeters and optionally bind it with `wallFormula`. The default `newBody` creates an independent solid. Use `mode` of `join` or `cut` with one `target` and an optional input `featureID`. To redefine a sweep, send its ID as `replace` and a complete definition with the original mode, target and component.

Set `wallPlacement` on a hollow sweep to choose which dimension stays fixed as the wall changes. All four section shapes support these placements. The last two columns show the elbow above with its 3 mm sketch radius and 1 mm wall.

| `wallPlacement` | What the sketch defines | Inner radius | Outer radius |
| --- | --- | --- | --- |
| `inward` (default) | Exterior | 2 mm | 3 mm |
| `centered` | Middle of the wall | 2.5 mm | 3.5 mm |
| `outward` | Opening | 3 mm | 4 mm |

For a duct with a fixed 12 × 8 mm opening, sketch that rectangle and add `"wallPlacement":"outward","wallThickness":2` to the Sweep arguments. The exterior measures 16 × 12 mm. Increasing the wall to 3 mm gives an 18 × 14 mm exterior. Check the resolved `wallPlacement`, `wallThickness`, `inwardThickness` and `outwardThickness` in the step result. Include the placement and any wall formula again when replacing the sweep.

For a hexagonal opening like [Corona](../Examples/collections/cooling.md#108-corona-tube-bank), use this `profiles` array in the path-normal section sketch and set `entities` to `[]`. Set `wallThickness` to 1.25 for 11.5 mm across the inside flats.

```json
[{"id":"rim","shape":"regularPolygon","x":0,"y":0,"inscribedDiameter":14,"sides":6,"orientation":"flatBottom"}]
```

For unequal sides, use a closed chain of `line` entities. The average of the corners must be on the route. These steps reproduce a single [Izar](../Examples/collections/flow.md#115-izar-radial-diffuser) duct. Its XZ corners average to (36, 0), matching the start of the XY bend.

```json
[
  {"command":"maccad_create_sketch_geometry","as":"route","arguments":{"plane":"XY","entities":[{"id":"bend","type":"arc","center":[80,0],"radius":44,"startAngleDegrees":180,"sweepDegrees":-75}]}},
  {"command":"maccad_create_sketch_geometry","as":"section","arguments":{"plane":"XZ","entities":[{"id":"floor","type":"line","start":[31,-8],"end":[41,-8]},{"id":"short","type":"line","start":[41,-8],"end":[41,3]},{"id":"roof","type":"line","start":[41,3],"end":[31,13]},{"id":"tall","type":"line","start":[31,13],"end":[31,-8]}]}},
  {"command":"maccad_sweep","arguments":{"section":"$section","path":"$route","startSegment":"$route.entityIDs.bend","wallThickness":1.25}}
]
```

Expect a volume of **3,670.48 mm³**. Set `wallThickness` to 2.75 for **6,888.31 mm³** with the same exterior.

See [Orion](../Examples/collections/cooling.md#39-orion-heat-exchanger) for a full 16-segment route and two measured tube sizes.

#### Sweep a return bend or a major arc

Use a single `arc` entity with signed `sweepDegrees` for a 180° return or a turn past 180°. Positive angles turn counterclockwise in the sketch plane and negative angles turn clockwise. The arc must be at least 0.001 mm long and turn less than 360° in either direction. Leave clearance between the ends and make the bend radius larger than the section's inward reach. Use a `circle` for a full loop. To control the turn with a named angle, [create a dimensioned guide arc](#drive-a-guide-arc-with-dimensions).

To make a U-shaped return, replace the elbow example's route entities with this array. Both lines meet the semicircle tangentially. Keep `startSegment` on `run` to trace all three curves.

```json
[
  {"id":"run","type":"line","start":[0,0],"end":[20,0]},
  {"id":"bend","type":"arc","center":[20,10],"radius":10,"startAngleDegrees":-90,"sweepDegrees":180},
  {"id":"out","type":"line","start":[20,20],"end":[0,20]}
]
```

For a 270° tube, pass these steps to `maccad_preview_plan`. The section has a 6 mm outside diameter and a 1 mm wall. Expect about 1,110.33 mm³ of material and an end face centered at [60, −15, 0] mm.

```json
[
  {"command":"maccad_create_sketch_geometry","as":"route","arguments":{"plane":"XY","entities":[
    {"id":"arc","type":"arc","center":[60,0],"radius":15,"startAngleDegrees":0,"sweepDegrees":270}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"tube","arguments":{
    "pathNormal":{"path":"$route","segment":"$route.entityIDs.arc","position":"start"},
    "entities":[{"id":"outside","type":"circle","center":[0,0],"radius":3}]}},
  {"command":"maccad_sweep","arguments":{
    "section":"$tube","path":"$route","segments":["$route.entityIDs.arc"],"wallThickness":1}}
]
```

To reverse the turn after applying the plan, retrieve the route sketch from `maccad_get_model` and copy its full feature record. The native arc stores `sweep` in **radians**. Change the arc's `sweep` in `parameters.entities` to `-4.71238898038469` for −270°. Send the edited record to `maccad_edit_feature` with `action: "replace"`, the route sketch's `featureID` and the current revision. Keep all IDs unchanged. The end face moves to [60, 15, 0] mm while the volume stays the same. Use `maccad_get_topology` with `kind: "face"` and `"filter":{"surface":"plane","nearPointMM":[60,15,0],"withinMM":0.001}` to find it.

### Draft faces before Shell

Open a copy of the [rounded enclosure](../Examples/collections/start.md#taper-the-walls-on-example-04). Read `maccad_get_model` and find the body ID, the **Enclosure Blank** feature ID and the **Open-Top Shell** feature ID.

1. Call `maccad_get_draft_walls` with `beforeFeatureID` set to the Shell feature and `neutral` set to the blank's `body`, `featureID` and `cap: "start"`. Expect four planar walls and four cylindrical corners.
2. In `maccad_preview_plan`, use this step after substituting the three IDs. The insertion point belongs on the step. Keep the default continuation so Shell rebuilds on the tapered blank.

```json
{"command":"maccad_draft_faces","beforeFeatureID":"SHELL_ID","arguments":{"neutral":{"body":"BODY_ID","featureID":"BLANK_ID","cap":"start"},"allWalls":true,"angleDegrees":8}}
```

3. Review, apply and measure the floor and side wall. The **4 mm** floor and **3 mm** wall remain independent.

For a selection, omit `allWalls` and pass `walls` as distinct reference strings from the discovery result. Positive angles narrow the solid away from the neutral face. Negative angles widen it. Use a nonzero angle up to 30° in magnitude. Supply `angleFormula` alongside `angleDegrees` for a named angle. To replace a saved draft, inspect its input with `beforeFeatureID`, then pass its ID as `replace` with the complete new definition, including any formula to keep.

### Loft from a polygon to a circle

Open a copy of [Matar Intake](../Examples/collections/transport.md#184-matar-intake). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to increase `wall` from 1.5 mm to 3 mm and apply the ready plan. The hexagonal mouths and round throats narrow while their outside dimensions stay fixed.

To build one transition, pass these steps to `maccad_preview_plan` in an empty document. The hexagon measures 24 mm across the flats. The two circles put the outlet 8 mm off center and keep the last 30 mm of the duct straight.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"wall","kind":"length","formula":{"text":"1.5 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"mouth","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":24}]}},
  {"command":"maccad_create_sketch","as":"throat","arguments":{
    "plane":"XY","offset":30,"shape":"circle","radius":9,"origin":[8,0]}},
  {"command":"maccad_create_sketch","as":"outlet","arguments":{
    "plane":"XY","offset":60,"shape":"circle","radius":9,"origin":[8,0]}},
  {"command":"maccad_loft","arguments":{"sections":["$mouth","$throat","$outlet"]}}
]
```

Apply the solid loft. Pass the last step's `featureID` and `wallThickness: "wall"` to [`maccad_edit_loft`](#edit-an-existing-loft). Apply the edit to open both ends. The opening measures **21 mm across the flats** and **15 mm in diameter** at the outlet. Save and reopen the model, then increase `wall` to 3 mm. The openings shrink to **18 mm** and **12 mm** respectively.

Use two to eight ordered sketches on parallel planes. Circles can appear anywhere in the sequence. Align all regular polygons and keep the same side count throughout. [Loft accepts 3–32 sides](solid-modeling.md#loft-from-a-polygon-to-a-circle) and the `regularPolygon` sketch tool creates 3–16. Omit `guideRail` for straight spans, [add one guide](#guide-a-polygon-to-a-circle) to bend a duct or [use two guides](#control-a-polygon-to-circle-loft-with-two-guides) to vary the opening. Squares follow the existing [rectangle-to-circle rules](solid-modeling.md#bend-a-rectangular-to-round-transition).

### Guide a polygon to a circle

Open a copy of [Zaurak Flow Bridge](../Examples/collections/surface.md#185-zaurak-flow-bridge). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to reduce `bow` from 28 mm to 8 mm and apply the ready plan. The guide pulls the bend closer to the centerline while the two ends stay in place.

To try one duct in an empty document, pass these steps to `maccad_preview_plan`. The 30° angle puts a flat on the right of the hexagon. The XZ guide connects the middle of that flat to the rightmost point of the outlet circle. Both spline controls use the same length parameter.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"bow","kind":"length","formula":{"text":"28 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"mouth","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":24,"angleDegrees":30}]}},
  {"command":"maccad_create_sketch","as":"outlet","arguments":{
    "plane":"XY","offset":60,"shape":"circle","radius":12}},
  {"command":"maccad_create_sketch_geometry","as":"rail","arguments":{
    "plane":"XZ","entities":[
      {"id":"guide","type":"spline","start":[12,0],"control1":[40,20],"control2":[40,40],"end":[12,60]}],
    "constraints":[
      {"id":"lower","type":"fixPoint","references":[{"entity":"guide","role":"control1"}],"xFormula":"12 mm + bow"},
      {"id":"upper","type":"fixPoint","references":[{"entity":"guide","role":"control2"}],"xFormula":"12 mm + bow"}]}},
  {"command":"maccad_loft","arguments":{"sections":["$mouth","$outlet"],"guideRail":"$rail","wallThickness":2}}
]
```

Apply the plan and call [`maccad_measure_section`](#measure-section-areas) with `section: {"axis":"z","offset":30}`. Expect `centroidMM` near **[21, 0, 30]**. Reduce `bow` to 8 mm and measure at the new revision. The centroid moves to **[6, 0, 30]** and `sumAreaMM2` stays the same.

For [a guided polygon-to-circle loft](solid-modeling.md#guide-a-polygon-to-a-circle), use one cubic spline or one connected chain in a single sketch. Pass through the section planes in order and place each junction on a section rim. For an off-center attachment, project the point on the circular arc onto its chord. Its fraction along the chord must match the fraction along the corresponding flat. In the example, ending at **[−12, 60]** hits the opposite arc and fails.

To remove the bend, pass the loft's `featureID` and `removeGuide: true` to [`maccad_edit_loft`](#edit-an-existing-loft).

### Control a polygon-to-circle loft with two guides

Open a copy of [Sabik Venturi](../Examples/collections/surface.md#193-sabik-venturi). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to reduce `pinch` from 16 mm to 8 mm. The outside width between the guides at Z = 46 mm grows from **20 mm to 32 mm**. Both ends stay fixed.

Put both cubic splines or both connected chains in one sketch and pass its ID as `guideRail`. Use [aligned regular polygons with an even number of sides from 6 to 32](solid-modeling.md#control-a-polygon-to-circle-loft-with-two-guides). Connect opposite flat midpoints to the matching ends of a circle diameter at every station. Match the two control heights across each pair. Either rail can run backward. Squares use the [rectangle rules](solid-modeling.md#control-a-sharp-transition-with-paired-guides).

To build the duct alone, send these steps to `maccad_preview_plan` in an empty document. The right guide starts on the hexagon. The left guide starts on the circle.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"pinch","kind":"length","formula":{"text":"16 mm","lengthUnit":"mm"}}]}},
  {"command":"maccad_create_sketch_geometry","as":"mouth","arguments":{
    "plane":"XY","entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":44,"angleDegrees":30}]}},
  {"command":"maccad_create_sketch","as":"outlet","arguments":{
    "plane":"XY","offset":92,"shape":"circle","radius":22}},
  {"command":"maccad_create_sketch_geometry","as":"rails","arguments":{
    "plane":"XZ","entities":[
      {"id":"right","type":"spline","start":[22,0],"control1":[6,28],"control2":[6,64],"end":[22,92]},
      {"id":"left","type":"spline","start":[-22,92],"control1":[-6,64],"control2":[-6,28],"end":[-22,0]}],
    "constraints":[
      {"id":"rightcontrol1","type":"fixPoint","references":[{"entity":"right","role":"control1"}],"xFormula":"22 mm - pinch"},
      {"id":"rightcontrol2","type":"fixPoint","references":[{"entity":"right","role":"control2"}],"xFormula":"22 mm - pinch"},
      {"id":"leftcontrol1","type":"fixPoint","references":[{"entity":"left","role":"control1"}],"xFormula":"pinch - 22 mm"},
      {"id":"leftcontrol2","type":"fixPoint","references":[{"entity":"left","role":"control2"}],"xFormula":"pinch - 22 mm"}]}},
  {"command":"maccad_loft","arguments":{"sections":["$mouth","$outlet"],"guideRail":"$rails","wallThickness":2}}
]
```

Apply the plan and call [`maccad_measure_section`](#measure-section-areas) with `section: {"axis":"z","offset":46}`. The 2 mm wall contributes about **119.10 mm²** to `sumAreaMM2`. Reduce `pinch` to 8 mm and measure again at the new revision. Expect **198.50 mm²**. An 11 mm wall fits the two ends at the original setting but closes the throat, so preview rejects that edit.

### Twist a polygon loft

Open a copy of [Thalassa Twist Column](../Examples/collections/surface.md#180-thalassa-twist-column). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to change `turn` from 18° to 8° and apply the ready plan. Each hexagonal span now turns 8°, leaving the walls straighter between sections.

For a smaller example, pass the following steps to `maccad_preview_plan` in an empty document. The three [regular polygons](#clock-a-regular-polygon) measure 24 mm across the flats. Their first vertices sit at 10°, 28° and 46°.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"turn","kind":"angle","formula":{"text":"18 deg","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch_geometry","as":"base","arguments":{
    "plane":"XY","offset":0,"entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":24,"angleDegrees":10}]}},
  {"command":"maccad_create_sketch_geometry","as":"mid","arguments":{
    "plane":"XY","offset":30,"entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":24,"angleDegrees":"10 deg + turn"}]}},
  {"command":"maccad_create_sketch_geometry","as":"top","arguments":{
    "plane":"XY","offset":60,"entities":[],"profiles":[
      {"id":"rim","shape":"regularPolygon","x":0,"y":0,"sides":6,"inscribedDiameter":24,"angleDegrees":"10 deg + 2 * turn"}]}},
  {"command":"maccad_loft","arguments":{"sections":["$base","$mid","$top"]}}
]
```

Expect about 29,441.55 mm³ in `bodies[0].volumeMM3`. Apply the plan and pass the last step's `featureID` to [`maccad_edit_loft`](#edit-an-existing-loft) with `wallThickness: 2`. The open duct has about 8,996.03 mm³ of material. Apply that edit, reduce `turn` to 8° and measure again. Volume rises to about 9,115.56 mm³ as the spans straighten.

Use two to eight ordered sections on parallel planes, all with the same side count from 3 to 16, including squares. Omit `guideRail`. Each span pairs vertices by the smallest angular change. With these end sections alone, the closest match turns **−24°**. The middle section makes the intended **+36°** turn in two steps. Keep each step below 180° divided by the side count. At exactly 30° for a hexagon, two matches are equally close and the loft fails. Add an intermediate sketch to specify the direction.

### Loft along a guide and shell a solid

Call `maccad_loft` with the document, revision and an ordered `sections` array of two to eight sketch IDs. For one guide, set `guideRail` to a sketch ID containing one cubic spline or a connected chain of cubics. Join the rims of [two to eight circles](solid-modeling.md#guide-a-loft-through-several-circles) in the same radial direction. For [aligned sharp rectangles](solid-modeling.md#guide-a-rectangular-loft) or [matching convex polygons](solid-modeling.md#guide-a-polygon-loft), connect corresponding corners or equal edge fractions. For [two to eight rounded rectangles](solid-modeling.md#guide-a-rounded-loft), use corresponding straight side fractions or matching arc angles. [Mira](../Examples/collections/cooling.md#51-mira-busbar-bridge) uses YZ profiles and XZ splines. For a [sharp rectangle and a circle](solid-modeling.md#bend-a-rectangular-to-round-transition), match a side midpoint to its arc midpoint as in [Fornax](../Examples/collections/flow.md#53-fornax-intake-bank). For a [rounded rectangle and a circle](solid-modeling.md#guide-a-rounded-rectangle-to-a-circle), join the right side midpoint to the rightmost circle point or match a corner radius direction. [Draco](../Examples/collections/surface.md#59-draco-bellmouth-array) uses `guideRail` and `wallThickness` with a reversed spline. [Capella](../Examples/collections/products.md#50-capella-acoustic-crown) repeats a hollow, guided hexagon with `maccad_body_pattern`. In [Antares](../Examples/collections/flow.md#49-antares-air-manifold), set `rail_bow` to 16 mm and use `maccad_measure_section` at Z = 42 mm to check five duct centers at X = ±12 mm. Omit `wallThickness` for a solid. Use `mode` of `join` or `cut` with one `target` body ID to change an existing body.

```json
{"sections":["<inlet sketch ID>","<outlet sketch ID>"],"guideRail":"<spline sketch ID>","wallThickness":1,"preview":true}
```

In [Bellatrix](../Examples/collections/flow.md#116-bellatrix-return-manifold), **Throat** and **Mouth** each have eight straight edges. Pass their sketch IDs as `sections`, **Outer arch** as `guideRail` and `"duct_wall"` as `wallThickness`. A convex outline with unequal sides accepts one guide. For two guides, use [two parallel flats that cross the perpendicular bisector of the guide chord](solid-modeling.md#guide-a-trapezoid-with-two-splines). The opposite ends can have different slopes. Corresponding edges must be parallel. The two sketches can use opposite winding. Check `maccad_measure_section` at Z = 48 mm. At 1.5 mm thickness, each duct has a wall area of 153.213 mm² and a center 83 mm from the axis. Without the guide the center lies 57.5 mm from the axis.

For the [Caelum](../Examples/collections/surface.md#86-caelum-wind-crown) duct, pass the five section IDs in height order and the **Outer path** sketch ID as `guideRail`. Use `wallThickness` of 2. At Z = 60 mm, `maccad_measure_section` reports 87.965 mm² per pipe for `waist` of 8 mm and 188.496 mm² at 16 mm. Changing only the radius would disconnect the rim. The center formula keeps the outer edge on the guide.

For [Volans](../Examples/collections/surface.md#87-volans-diverter), pass the **Inlet**, **Forward step**, **Return step** and **Outlet** sketch IDs in that order, with **Outer edge** as `guideRail`. Use `wallThickness` of 2. All four right edge midpoints must lie on the spline. Change `neck` from 12 mm to 36 mm and measure the section at Z = 54 mm. Each wall section grows from 128 to 224 mm².

In [Reticulum](../Examples/collections/cooling.md#88-reticulum-ribbon-cooler), use **Left port**, **Rounded entry**, **Rounded exit** and **Right port** as `sections`, with **Arch guide** as `guideRail` and `wallThickness` of 2. Change `ribbon_width` from 16 mm to 34 mm. Section at X = 60 mm and check the five tube centroids remain at Z = 23.25 mm.

For [Mensa](../Examples/collections/studio.md#89-mensa-prism-bank), use the **Intake**, **Middle hexagon** and **Outlet** sketch IDs in `sections`, **Vertex guide** as `guideRail` and 1.5 for `wallThickness`. Set `prism_radius` to 14 mm and call `maccad_measure_section` at Z = 45 mm. The first channel’s centroid moves from X = 15 to 8 mm. Its right vertex stays at X = 22 mm.

In [Sculptor](../Examples/collections/surface.md#90-sculptor-jet-ring), pass **Entry**, **Lower vane**, **Upper vane** and **Exit** in order by sketch ID. Set `guideRail` to the **Outer crest** ID and `wallThickness` to 2. Change `vane_width` from 10 to 36 mm and measure at Z = 60 mm. All eight wall sections grow from 88 to 192 mm² while their centers stay 66.25 mm from the Z axis.

For [chained guides](solid-modeling.md#join-cubic-guides-at-section-rims), supply all spline segments in the same sketch. Pass its ID as `guideRail` to `maccad_loft` or `maccad_edit_loft`. Each junction must be on a section rim. On [Serpens](../Examples/collections/cooling.md#106-serpens-recuperator), use **Twin wave rails**, the five section IDs from **Inlet** through **Outlet**, and `wallThickness` of 1.5. At Z = 18 mm, `maccad_measure_section` reports 12 tube sections of approximately 82.467 mm² each. Set `reach` to 56 mm to move their centers from 66 mm to 54 mm off the axis.

For an [asymmetric duct](solid-modeling.md#guide-a-trapezoid-with-two-splines), pass two cubic splines as one `guideRail` sketch. Join matching points on the left and right ends, keeping the two flats parallel to the line between the guide endpoints. In [Canopus](../Examples/collections/flow.md#129-canopus-offset-manifold), set `flare` to −12 mm and call `maccad_measure_section` with `section: {"axis":"z","offset":45}`. Each of the six ducts has an area of 150 mm².

On [Alcyone](../Examples/collections/flow.md#125-alcyone-jet-crown), use the two hexagon sketches **Inlet** and **Outlet** as `sections`, **Tip rails** as `guideRail` and 1.5 for `wallThickness`. The two splines join opposite tips. Check the twelve walls using `maccad_measure_section` at Z = 40 mm. With `flare` set to 12 mm, each area is 177 mm². At −8 mm each is 87 mm². Their centers stay 66.5 mm from the Z axis.

For [clipped rectangles](solid-modeling.md#vary-the-width-of-a-clipped-rectangle), construct each section with eight lines, including four matching corner cuts. Pass two splines through opposite flat midpoints in one `guideRail` sketch. In [Nereid](../Examples/collections/flow.md#118-nereid-jet-bank), change `waist` from 16 to 52 mm with `maccad_set_parameters`. At the returned revision, call `maccad_measure_section` at Z = 48 mm on **Copper jet**. Expect 283.31 mm² of material, centered at X = 53 mm.

For [paired guides across two to eight sections](solid-modeling.md#carry-two-guides-through-intermediate-sections), pass one `guideRail` ID for a sketch containing both cubic splines. Use opposite rim points on circles or [matching regular polygons](solid-modeling.md#shape-a-polygon-with-two-guides). When [mixing regular polygons and circles](#control-a-polygon-to-circle-loft-with-two-guides), use opposite flat midpoints and matching diameter ends. Alternatively use [two sharp rectangles](solid-modeling.md#vary-a-rectangular-duct-with-paired-guides) or [two rounded rectangles](solid-modeling.md#shape-a-rounded-duct-with-two-guides) with opposite side midpoints as in [Auriga](../Examples/collections/flow.md#64-auriga-air-crown). For a [sharp](solid-modeling.md#control-a-sharp-transition-with-paired-guides) or [rounded](solid-modeling.md#control-a-rounded-transition-with-paired-guides) rectangle transitioning to a circle, connect opposite straight-side midpoints to opposite ends of the corresponding diameter. The spline control heights must match. In [Octans](../Examples/collections/cooling.md#70-octans-thermal-bridge), change `mid_width` to 46 mm and use `maccad_measure_section` at Z = 57 mm. Each tube cuts about 255.40 mm² of material. In [Carillon](../Examples/collections/flow.md#63-carillon-flow-bench), use `maccad_measure_section` at Z = 45 mm with the four tube body IDs to check the midpoint areas.

On [Pollux](../Examples/collections/surface.md#99-pollux-flow-cell), the **Feed** loft uses the four sketch IDs for **Feed inlet**, **Feed lower throat**, **Feed upper throat** and **Feed outlet** in that order. Both splines belong to **Feed guide pair**. The wall is 2 mm. Set `swell` to 12 mm with `maccad_set_parameters` and check **Feed** and **Return** in `maccad_measure_section` at Z = 48 mm. Each contributes 307.876 mm² of wall area.

### Edit an existing loft

Use `maccad_edit_loft` with the current `document`, `revision` and Loft `featureID`. Omitted settings stay in place. Choose sketches earlier in the history. The edit preserves the feature, target version, mode and output identity, then rebuilds dependent features.

- Use `sections` for the entire new sequence of two to eight distinct sketch IDs.
- Pass `guideRail` for a new sketch containing one or two guides, or `removeGuide: true` to remove the existing guide.
- Set `wallThickness` in millimeters or supply a length expression such as `"wall + 0.5 mm"`. The creation tool accepts the same forms. Use `solid: true` to remove the wall and its binding.

Try [straightening one passage on Pollux](../Examples/collections/surface.md#straighten-one-pollux-passage). Get the three feature IDs from `maccad_get_model` and substitute them into this plan step.

```json
{"command":"maccad_edit_loft","arguments":{"featureID":"<Feed duct>","sections":["<Feed inlet>","<Feed outlet>"],"removeGuide":true}}
```

When calling the tool directly, it starts a preview. Poll `maccad_plan_status` until ready, then inspect `results[0]` for the new sections, mode, solid flag, guide and thickness. Apply with `maccad_apply_plan` or discard with `maccad_cancel_plan`. After applying, measure a Z section at 48 mm. The orange wall area is 222.832 mm². The blue wall area stays 67.544 mm².

Call `maccad_shell` with the document, revision and the following fields to offset inward from one planar opening. Get the opening reference from `maccad_get_topology`. For an extrusion you can replace `reference` with `"cap":"end"`. The default `enclosure` method allows a separate `floorThickness`. The `offset` method uses the same thickness throughout. Set `method: "outward"` to grow walls away from the original solid and preserve the cavity. Both uniform methods accept multiple openings and wall formulas.

```json
{"opening":{"body":"<body ID>","reference":"<planar face key>"},"thickness":2,"method":"offset","preview":true}
```

Both tools accept lengths in millimeters. A direct call with `preview: true` returns the evaluated bodies without changing the document. Repeat with `preview: false` to apply. Both also work in a modeling plan, where the plan handles review and application.

### Give a polygonal cell a separate floor

With a 3–16 sided convex prism as `$cell`, choose the start or end cap and bind the wall and floor separately. For [Apis](../Examples/collections/panels.md#110-apis-honeycomb-cassette), define length parameters `web` and `sole` first.

```json
{"command":"maccad_shell","arguments":{"opening":{"body":"$cell.bodyID","cap":"end"},"method":"enclosure","thickness":1.5,"floorThickness":3,"formulas":{"thickness":"web","floorThickness":"sole"}}}
```

To follow a [uniform polygon taper](solid-modeling.md#keep-a-normal-wall-on-a-tapered-polygon), set `draftAngle` on the preceding extrusion. The same shell step works on either cap. In [Pleiades](../Examples/collections/products.md#111-pleiades-optical-array), change the angle parameter `pull` from `-12 deg` to `6 deg` and compare the seven Z = 40 mm sections with `maccad_measure_section`.

### Thicken one surface or round an outer shell

For **Thicken Face**, pass one persistent face selector from `maccad_get_topology` as `opening` to `maccad_shell`. The face’s trimmed boundaries define a replacement solid. Omit `additionalOpenings` and `floorThickness`.

| Method | Where the material goes |
| --- | --- |
| `thickenInward` | Toward the source material |
| `thickenOutward` | Away from the source material |
| `thickenSymmetric` | Half the total thickness on each side of the selected surface |
| `thickenTwoSided` | `thickness` toward the source material and `outwardThickness` away from it |

For the outside face of a solid cylinder with a 20 mm radius, this 3 mm symmetric preview produces a sleeve with a 37 mm bore and a 43 mm outside diameter. Supply the document handle and current revision.

```json
{"opening":{"body":"<body ID>","reference":"<cylinder face key>"},"method":"thickenSymmetric","thickness":3,"preview":true}
```

On the same face, use `thickenTwoSided` to place 1 mm inside and 2 mm outside. The total wall stays 3 mm thick. The bore grows to 38 mm and the outside diameter grows to 44 mm.

```json
{"opening":{"body":"<body ID>","reference":"<cylinder face key>"},"method":"thickenTwoSided","thickness":1,"outwardThickness":2,"preview":true}
```

Both distances must be positive. To drive them from named length parameters, keep both numeric fields on `maccad_shell` and add `"formulas":{"thickness":"liner","outwardThickness":"jacket"}`. For a bore face, the outward direction points into the bore.

For Bézier and B-spline faces, query `maccad_get_topology` with `filter.surface` set to `freeform`. On [Tethys](../Examples/collections/flow.md#134-tethys-vane-wheel), take the original vane body ID and the **Vane skin** feature ID from `maccad_get_model`. Add the document handle to this query. The centroid filter selects the bowed face on the original loft.

```json
{"body":"<vane body ID>","kind":"face","space":"authored","beforeFeatureID":"<Vane skin feature ID>","filter":{"surface":"freeform","nearPointMM":[0,-43,21],"withinMM":0.01},"expectedCount":1}
```

Pass the returned item's `selector` as `opening` when creating a feature or as the sole entry in `openings` when editing one. Freeform faces support all four thickening methods. To center an existing one-sided wall, call `maccad_edit_shell` with its `featureID` and `"method":"thickenSymmetric"`. Omit `openings` and `thickness` to preserve the selected face and total thickness, including any linked formula.

For a shell with rounded convex corners, use `roundedOutward` and one or more openings. The blend radius follows the wall thickness. Supply the document handle and current revision with either example. Use `maccad_edit_shell` to revise the thickness or direction, supplying `openings` when changing the source faces.

```json
{"opening":{"body":"<body ID>","cap":"end"},"method":"roundedOutward","thickness":4,"preview":true}
```

### Edit an existing shell

Call `maccad_edit_shell` with the current `document`, `revision` and Shell `featureID`. Supply only the settings you want to change. The original stock and output keep their identities.

- Set `thickness` or an enclosure's `floorThickness` in millimeters or with a length expression. Use `linkFloor: true` to return to a shared wall and floor.
- When switching to `thickenTwoSided`, supply `outwardThickness` in millimeters or as a length expression. The current `thickness` becomes the inward distance unless you override it. Later edits can change either side alone. Switching away drops the outward distance and its formula. To preserve the combined thickness when switching to `thickenSymmetric`, set `thickness` to the sum of the two distances.
- Choose `enclosure` for one planar opening or `offset` and `outward` for uniform walls. Switching to a uniform method removes a separate floor. Switching to `sealedInward` or `sealedOutward` also clears all openings.
- Pass `openings` to replace the entire list, including the first opening. Use `maccad_get_topology` on the original body with `beforeFeatureID` set to the Shell ID. Select up to 16 distinct faces for General Offset. Supply a new opening when leaving a sealed method.

Try [keeping the outside taper on Indus](../Examples/collections/mechanisms.md#keep-the-outside-taper-on-indus). Look up the **Roller** body and **Open the taper** feature, then request faces with `"filter":{"surface":"cylinder"}` and `"expectedCount":1` before that feature. Use the returned selector in this plan step.

```json
{"command":"maccad_edit_shell","arguments":{"featureID":"<Open the taper>","openings":[{"body":"<Roller>","featureID":"<stock feature>","reference":"<bore face>"}]}}
```

A direct call starts a preview. Poll `maccad_plan_status` until ready and check the method, openings and thickness in `results[0]`. Use `maccad_apply_plan` to keep the edit or `maccad_cancel_plan` to discard it.

### Match two enclosure rims

Open a disposable copy of [Rivoli](../Examples/collections/transport.md#285-rivoli-tachometer). Find **Instrument case • Lip** and **Dial cover • Groove** in the feature list returned by `maccad_get_model`. To change both rims, preview `maccad_edit_parameter` with `action: "set"`, `name: "lip_width"` and `formula: {"text":"1.8 mm","lengthUnit":"mm"}`. Wait for `maccad_plan_status` to return ready before applying. The case gains 417.98 mm³ and the cover loses 470.23 mm³. The larger change includes the extra groove depth.

To build the same fit, use the following arguments with `maccad_shell` on the mating caps of two straight extrusions. Set the document and current revision on each request. Define length parameters `lip_width` and `lip_height` at 1.4 and 2.4 mm first.

```json
{"opening":{"body":"CASE_ID","cap":"end"},"thickness":4,"floorThickness":3,
 "rim":{"kind":"lip","width":1.4,"height":2.4},
 "formulas":{"rimWidth":"lip_width","rimHeight":"lip_height"}}
```

```json
{"opening":{"body":"COVER_ID","cap":"start"},"thickness":4,"floorThickness":3,
 "rim":{"kind":"groove","width":1.4,"height":2.4,"clearance":0.2,"endClearance":0.3},
 "formulas":{"rimWidth":"lip_width","rimHeight":"lip_height"}}
```

The groove includes clearance on both sides and at the tip. Inspect the plan's `rimSpanMM`, `rimExtentMM` and `rimShoulderMM`. Expect 1.8, 2.7 and 1.1 mm for the original groove. Use `maccad_measure` with `kind: "clearance"`, `body` and `otherBody` to check the two halves. The shoulders should touch without overlap.

To adjust just one dimension, preview `maccad_edit_shell` with the Shell `featureID` and any of `rimWidth`, `rimHeight`, `rimClearance` or `rimEndClearance` as numbers or length expressions. Replacing the whole `rim` clears its old expressions. Omit it to retain them or set `removeRim: true` to remove the rim. The groove alone accepts clearance fields. [Check the fit visually](solid-modeling.md#fit-a-lip-and-groove).

### Automate mounting bosses

To reproduce the [Errai layout](solid-modeling.md#add-mounting-bosses), include this `mounts` object with `maccad_shell` on a 112 × 76 × 22 mm rounded blank. Set `thickness` to 2 and choose the end cap as `opening`. All lengths are in millimeters.

```json
{"mounts":{"columns":3,"rows":2,"pitchX":40,"pitchY":48,"diameter":10,"height":14,"ribLength":4,"pilotDiameter":3.2,"pilotDepth":12}}
```

On a copy of [Errai](../Examples/collections/products.md#222-errai-control-housing), find the Shell ID with `maccad_get_model`. Pass the current document and revision with these arguments to `maccad_edit_shell`.

```json
{"featureID":"<Shell ID>","thickness":3,"pitchX":36}
```

Poll `maccad_plan_status`. When ready, check `results[0]` for six bosses, `ribThicknessMM` of 1.8 and `pilotFloorRemainingMM` of 5. Apply with `maccad_apply_plan` or discard with `maccad_cancel_plan`.

Omit `mounts` to preserve the layout. On edit, top-level `pitchX` and `pitchY` accept numbers or length expressions for repeated axes. On creation use `formulas.pitchX` or `formulas.pitchY` for bindings. A complete replacement layout clears previous pitch expressions. Use `removeMounts: true` to clear the array. Only Enclosure supports mounting bosses.

### Shell through several openings

For `maccad_shell` with `method: "offset"` or `method: "outward"`, pass up to 15 more planar, cylindrical or conical face selectors in `additionalOpenings`. Choose distinct faces on the same current body. The following plan arguments turn an extrusion with alias `blank` into an open tube. Define the length parameter `foil` first.

```json
{
  "method":"offset",
  "opening":{"body":"$blank.bodyID","cap":"end"},
  "additionalOpenings":[{"body":"$blank.bodyID","cap":"start"}],
  "thickness":0.55,
  "formulas":{"thickness":"foil"}
}
```

Omit `formulas` for fixed dimensions. For the single-opening `enclosure` method, you can also bind `floorThickness` when a numeric floor thickness is enabled. Inspect [Hydra](../Examples/collections/flow.md#56-hydra-flow-straightener) to see patterned through shells. In [Borealis](../Examples/collections/inspection.md#57-borealis-gauge-carousel), set `jacket` to 3 mm and use `maccad_measure` with `kind: "clearance"` on **Sleeve 1** and **Gauge 1**. The outward walls preserve the 0.25 mm gap.

### Open a cylinder with Shell

Use `maccad_get_topology` with `kind: "face"` and `filter: {"surface":"cylinder"}`. To distinguish concentric surfaces, measure each with `maccad_measure_geometry`, `mode: "diameter"` and a single face selection. For [Eridanus](../Examples/collections/hardware.md#93-eridanus-bobbin-rack), choose the Ø48 mm selector. Pass it as `opening` to `maccad_shell` with `method: "offset"`, `thickness: 2` and `formulas: {"thickness":"reel_wall"}`. The default `enclosure` method requires a planar opening.

At Z = 24 mm the wall section measures 113.097 mm². Set `reel_wall` to 6 mm and repeat the measurement. Each of the six sections grows to 414.690 mm².

### Open a cone with Shell

On tapered stock, call `maccad_get_topology` with `kind: "face"` and `filter: {"surface":"cone"}`. Conical faces now appear as `cone` in place of `other`. Pass the desired item's `selector` as `opening` to `maccad_shell` with `method: "offset"` or `"outward"`. For a single tapered ring with a straight bore, expect one conical face before the operation and two shorter conical faces afterward.

On [Indus](../Examples/collections/mechanisms.md#96-indus-tension-rollers), measure a Z section at 30 mm. Each roller contributes 138.230 mm² at `web` = 2 mm and 593.761 mm² at 7 mm. Check the individual roller entries because the section also passes through three pins.

### Thicken a spherical face

For a dome, a spherical band or a full sphere, call `maccad_get_topology` with `space: "authored"`, `kind: "face"` and `filter: {"surface":"sphere"}`. Pass the spherical face's `selector` as the single `opening` to [Thicken Face](#thicken-one-surface-or-round-an-outer-shell). All four directions are available. On the outside of a solid hemisphere with a 20 mm radius, this preview gives an 18 mm inside radius and a 23 mm outside radius.

```json
{"opening":{"body":"<body ID>","reference":"<sphere face key>"},"method":"thickenTwoSided","thickness":2,"outwardThickness":3,"preview":true}
```

To edit an existing Shell, find its original spherical face using `beforeFeatureID` and pass the selector in `openings` to `maccad_edit_shell`. For General Offset, select the planar ends as described below.

### Shell a spherical sleeve

For a solid spherical segment with two parallel ends, pass one planar selector as `opening` and the other in `additionalOpenings` to `maccad_shell`. Use `method: "offset"` to hold the outside and `"outward"` to hold the cavity. On [Adhara](../Examples/collections/hardware.md#127-adhara-spherical-coupling), set `skin` to 5 mm and measure the outer spherical face with `mode: "wallThickness"` at `pointMM: [40,0,0]`. The wall is 5 mm thick and the inner face has diameter 70 mm.

### Measure a spherical cap

Use the flat base of a solid dome as `opening` in `maccad_shell`. Choose `method: "offset"` to keep the outside or `"outward"` to keep the cavity. Use `maccad_get_topology` with `kind: "face"` and `filter: {"surface":"sphere"}` on the result. For each face, pass one selection to `maccad_measure_geometry` in `diameter` mode.

On [Polaris](../Examples/collections/products.md#124-polaris-sensor-dome), **Canopy** has spherical faces of diameter 72 and 68 mm. Use `mode: "wallThickness"` and `pointMM: [21.6, 0, 28.8]` on the outside. The reading is 2 mm. Set `skin` to 5 mm, refresh the two selectors and repeat. The inside is now Ø62 mm. Measure from `[18.6, 0, 24.8]` on the inside for the reverse span.

### Open an elbow with Shell

For a single hollow circular bend under 180°, query `maccad_get_topology` with `kind: "face"` and `filter: {"surface":"torus"}`. Before shelling there are two toroidal faces. Use the outer face selector as the sole `opening` of `maccad_shell` with `method: "offset"` to retain the bore. Use the inside face to retain the outside curve. The method `outward` builds beyond the retained surfaces.

In [Zosma](../Examples/collections/hardware.md#120-zosma-return-coupling), query **Return** after shelling. Four toroidal faces remain, including two short collar bands. Call `maccad_measure_geometry` with `mode: "wallThickness"`, one face selection and `pointMM: [38.183766, 15.816234, 10]`. The two long faces each return 2 mm. A collar ends before that point and reports a trim edge. Set `jacket` to 5 mm, refresh the selectors and repeat with Z = 13 mm. Expect 5 mm.

### Shell a closed solid

For a sealed cavity, supply a body ID in `maccad_shell` and omit `opening`, `additionalOpenings` and `floorThickness`. Use `sealedInward` to keep the outside size or `sealedOutward` to preserve the inside fit. This plan step assumes a previous solid named `blank` and a length parameter named `skin`.

```json
{
  "command": "maccad_shell",
  "arguments": {
    "body": "$blank.bodyID",
    "method": "sealedInward",
    "thickness": 2,
    "formulas": {"thickness": "skin"}
  }
}
```

In [Delphinus](../Examples/collections/inspection.md#68-delphinus-float-gauge), call `maccad_measure_section` with the **Float chamber** ID in `bodyIDs` and `"section":{"axis":"y","offset":0}`. Changing `skin` from 2 to 5 mm increases the cut material area from 592 to 1,360 mm².

### Revolve and drill holes

`maccad_revolve` and `maccad_hole` open a native modeling-plan preview. Call either with the current `revision`, or put both in `maccad_preview_plan` and pass body and feature aliases between steps. Use `maccad_plan_status` to review the geometry. Apply commits the complete plan in one Undo step. Each step reports `targetVersions` in authored stock order.

- For Revolve, pass the solved `sketch`, signed `angleDegrees`, and `axis`. Use `{"type":"sketchX"}`, `{"type":"sketchY"}`, `{"type":"constructionLine","entity":"curve-id"}`, or `{"type":"referenceEdge","edge":{"body":"body-id","reference":"persistent-edge-key"}}`. Add `angleFormula` for a named angle. Use `profileCurves` or `profileRegion` to select part of a sketch.
- For Revolve Join or Cut, pass `target` or ordered `targets`. Alternatively, set `captureTargets: true` to find exact overlap with authored stock in the current component. A captured Join can name `primaryTarget` to keep that body's identity.
- For a sketch-plane Hole, pass `placement` with `type: "sketchPlane"`, the layout `sketch`, and ordered `centers` as point, circle, or arc entity IDs. Use `direction: "normal"` or `"reverse"`, and pass ordered `targets` or set `captureTargets: true`. Choose Blind or Through All drilling and optionally [add a counterbore or countersink](#drill-seats-from-a-sketch-plane).
- For a face Hole, pass `placement` with `type: "face"`, a planar `face` selector, and one placement method. Use `center: [x, y]`, a `layout` object with `sketch` and `centers`, or a `pitchCircle` with `diameter` and `seedAngleDegrees` on a circular pattern. The center uses the frame from `maccad_get_planar_face`. Set `origin: "faceCentroid"` for centroid-relative coordinates. For stacked stock, use ordered `additionalTargets`.

Specify Hole `diameter` in millimeters or a catalog `preset` with `size` and `kind`. For Blind, use `depth: {"type":"blind","distance":8}` and add `drillPointAngleDegrees` for a pointed tip. Use `{"type":"throughAll"}` for Through All. On a single face-based stock body, use `{"type":"toFace","face":{...}}` and optional `endOffset`. Both placements accept a counterbore with `diameter` and `depth`, or a countersink with `diameter` and `angleDegrees`, in the `entrance` object. The [`socketHeadClearance` preset](#fit-a-socket-head) supplies its own counterbore. `formulas` binds enabled numeric Hole fields, such as `diameter` or `blindDepth`, to named parameters or expressions.

For Revolve Join, Revolve Cut, or patterned face holes, pass a rectangular `pattern` with `columns`, `rows`, spacings in millimeters and an optional [`angleDegrees`](#rotate-a-rectangular-solid-pattern), or a circular pattern with `count`, `center`, and signed `sweepDegrees`. Set `type` to `"rectangular"` or `"circular"`. For face holes, `omittedPositions` accepts one-based row and column pairs or circular instance numbers.

#### Drill seats from a sketch plane

Open a copy of [Sulafat Lens Mount](../Examples/collections/products.md#189-sulafat-lens-mount). Use [`maccad_edit_parameter`](#edit-a-single-parameter) to increase `seat_diameter` from 10 mm to 13 mm. Apply the ready plan. Both entrances widen while the shafts stay at Ø6 mm. The counterbore stays 4 mm deep. The 90° countersink grows from 2 mm to 3.5 mm deep.

For a smaller test, pass these steps to `maccad_preview_plan` in an empty document. Two 6 mm plates sit 3 mm apart. The layout lies on the upper surface at Z = 15 mm. Both tools advance toward −Z.

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"seat_diameter","kind":"length","formula":{"text":"10 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_create_sketch","as":"base","arguments":{"plane":"XY","shape":"rectangle","width":48,"height":24}},
  {"command":"maccad_extrude","as":"lower","arguments":{"sketch":"$base","distance":6}},
  {"command":"maccad_create_sketch","as":"lid","arguments":{"plane":"XY","shape":"rectangle","width":48,"height":24,"offset":9}},
  {"command":"maccad_extrude","as":"upper","arguments":{"sketch":"$lid","distance":6}},
  {"command":"maccad_create_sketch_geometry","as":"layout","arguments":{"plane":"XY","offset":15,"entities":[
    {"id":"left","type":"point","position":[12,12]},{"id":"right","type":"point","position":[36,12]}]}},
  {"command":"maccad_hole","arguments":{
    "placement":{"type":"sketchPlane","sketch":"$layout","direction":"reverse","centers":["$layout.entityIDs.left"]},
    "captureTargets":true,"diameter":6,"depth":{"type":"throughAll"},
    "entrance":{"type":"counterbore","diameter":10,"depth":4},"formulas":{"entranceDiameter":"seat_diameter"}}},
  {"command":"maccad_hole","arguments":{
    "placement":{"type":"sketchPlane","sketch":"$layout","direction":"reverse","centers":["$layout.entityIDs.right"]},
    "targets":["$upper.bodyID"],"diameter":6,"depth":{"type":"throughAll"},
    "entrance":{"type":"countersink","diameter":10,"angleDegrees":90},"formulas":{"entranceDiameter":"seat_diameter"}}}
]
```

Review `targetVersions` for both Hole steps. The left hole captures both plates. The right hole cuts only the upper plate. Apply the plan, then pass the final step's `featureID` to [`maccad_capture_targets`](#capture-intersecting-stock) with the current revision. Apply the two-body preview. The lower plate now has two plain Ø6 mm holes. Increasing `seat_diameter` to 13 mm changes only the upper plate.

Each [sketch-plane drill](solid-modeling.md#drill-from-a-sketch-plane) starts once at the layout. Air gaps count toward the entrance and blind depths. For example, starting a 90° Ø10 mm countersink 1 mm above the stock makes an Ø8 mm opening. A 5 mm blind depth then reaches 4 mm into the plate. Keep the blind depth at least 0.001 mm beyond the seat. Use `formulas.entranceDepth` for counterbore depth and `formulas.entranceAngle` for the countersink's included angle.

#### Center a revolve on the sketch

Set `"symmetric":true` on `maccad_revolve` to split the total signed angle equally across the sketch plane. For example, `{"axis":{"type":"sketchY"},"angleDegrees":120,"symmetric":true}` sweeps from −60° to +60°. Changing the angle to −120° swaps the start and end faces and covers the same sector. A named `angleFormula` also sets the total angle.

Omit `symmetric` or set it to `false` to start at the sketch and sweep the entire angle in one direction. Full turns of ±360° keep the seam at the sketch in either mode.

#### Set two independent revolve angles

For Two Sides, supply a signed `angleDegrees` and a positive `reverseAngleDegrees`. MacCad sweeps the second angle in the opposite direction from the sketch. Omit `symmetric` or set it to `false`. Each sweep must be at least 0.000001 radians (about 0.0000573°), and the absolute forward angle plus the reverse angle must fit within 360°.

These steps in `maccad_preview_plan` make a 120° sector that runs from −30° to +90° about the Z axis.

```json
[
  {"command":"maccad_create_sketch","as":"section",
   "arguments":{"plane":"XZ","shape":"rectangle","origin":[9,0],"width":2,"height":8}},
  {"command":"maccad_revolve",
   "arguments":{"sketch":"$section","axis":{"type":"sketchY"},"angleDegrees":90,"reverseAngleDegrees":30}}
]
```

For named angles, keep both numeric values and add `"angleFormula":"main_angle","formulas":{"reverseAngle":"return_angle"}` to the Revolve arguments. Setting `main_angle` to −90° and `return_angle` to 45° changes the sector to 135°, from +45° to −90°. Omit both `reverseAngleDegrees` and `formulas.reverseAngle` for a one-sided or symmetric revolve.

#### Revolve a thin wall

Set `thinWallThickness` on `maccad_revolve` for a wall along one open or closed chain of lines and tangent arcs, or one circle. Use the whole path and omit `profileCurves` and `profileRegion`. Keep the widened profile clear of the axis. Signed angles, axis choices and Join or Cut target selection work as above.

Pass these steps to `maccad_preview_plan` to make an 8 mm tall sleeve with a 9 mm inner radius and an 11 mm outer radius.

```json
[
  {"command":"maccad_create_sketch_geometry","as":"path",
   "arguments":{"plane":"XZ","entities":[{"id":"rail","type":"line","start":[10,0],"end":[10,8]}]}},
  {"command":"maccad_revolve",
   "arguments":{"sketch":"$path","axis":{"type":"sketchY"},"angleDegrees":360,"thinWallThickness":2}}
]
```

For [one-sided placement](#extrude-a-thin-wall-or-cut-a-slot-pattern), add `"thinWallPlacement":"left","thinWallAnchor":"$path.entityIDs.rail"` to the Revolve arguments. The rail runs upward, so left puts the wall toward the axis at radii of 8 and 10 mm. Right gives 10 and 12 mm. Reversing the sweep angle leaves the wall on the chosen side.

To drive the centered wall with a named length, define `wall` and add `"formulas":{"thinWallThickness":"wall"}` to the Revolve arguments. Changing `wall` from 2 to 4 mm moves the radii to 8 and 12 mm. Use `angleFormula` for the sweep angle. Patterned Join and Cut also accept the [Extrude pattern formula keys](#extrude-a-thin-wall-or-cut-a-slot-pattern).

### Record and reuse a workflow

1. Choose **Model → Modeling Workflows…** or find **Modeling Workflows** with Command-K. Click **Record Workflow** and work in the model. The inspector shows the recording count and opens the workflow panel when clicked.
2. Finish the sketch and apply the modeling features you want to repeat. The recorder captures supported accepted changes to sketches, features, named parameters, body properties, sketch visibility, and document units. Changes to selection, camera, or an uncommitted tool preview stay outside the recording.
3. Click **Stop Recording**, name the workflow, and click **Save Recording**. Use **Workflow Actions → Make Input Adjustable…** to choose a step and a text, number, or on/off argument. For example, pick an Extrude step and search for `distance`, then name that input `thickness`. The recorded value becomes the default.
4. Open the destination document, choose the workflow, and enter any new values. Click **Preview Workflow**, compare **Current** and **Proposed**, and then **Apply Plan** or **Cancel**. A failed step leaves the destination unchanged. One Undo reverses an applied workflow.

References to objects created earlier in the recording follow the new feature and body IDs. References to existing objects carry their original IDs. To reuse one in another part, make its ID an adjustable input. MacCad reports missing references at the failing step. Undo or Redo ends the active recording and keeps the captured steps for review. Reloading or replacing a document clears that window's unsaved recording.

Saved workflows live in the local MacCad application-support folder. Use **Export Workflow…** to share or back up a versioned JSON file. **Import…** adds it under a fresh library ID. The library holds up to 30 workflows, 32 adjustable inputs per workflow, and 256 KiB of stored JSON. The existing plan limits also apply to replay.

MCP clients can use `maccad_start_workflow_recording`, `maccad_stop_workflow_recording`, and `maccad_save_workflow_recording` with a document handle. `maccad_list_workflows` returns the saved workflow objects. `maccad_configure_workflow_input` takes a `workflowId`, zero-based `step`, `path` of argument keys, and input `name`. Pass the chosen IDs, current revision, and typed `values` to `maccad_preview_workflow`, then use the existing plan status, Apply, and Cancel tools. Use `maccad_import_workflow` and `maccad_export_workflow` with absolute local JSON paths. Replacing a saved workflow or JSON export through MCP requires `overwrite: true`.

### Example native feature edit

This tool call appends a 2 mm shell. Read the document revision and use the active body's ID, the feature version, and an opening face reference from `maccad_get_topology`. Rectangular extrusions mark their start and end caps in the face results.

```json
{
  "document": "window-id",
  "revision": 2,
  "action": "append",
  "feature": {
    "type": "shell",
    "name": "Open-top shell",
    "inputs": [
      {"role": "target", "kind": "body", "bodyId": "body-id", "featureId": "feature-id"},
      {"role": "support", "kind": "subshape", "bodyId": "body-id", "featureId": "feature-id",
       "subshapeType": "face", "provenanceKey": "opening-face-reference"}
    ],
    "parameters": {"thickness": 2}
  }
}
```

For a replacement, start with a feature from `maccad_get_model`, keep its IDs and references, and change the relevant values. Use the same native units as the manifest. Dimensions are millimeters and angles are radians in raw feature records. The convenience extrusion tool's `draftAngle` uses degrees. Set `preview: true` to evaluate the proposed geometry and read its body bounds and volumes before applying an edit. Downstream failures leave the model unchanged by default. Set `allowDownstreamProblems: true` for a feature edit when you intend to repair its dependents afterward.

The native `loft` and `hollowLoft` feature records also accept regular polygons on parallel sketch planes. Aligned sections can use 3–32 sides and [transition to circles](#loft-from-a-polygon-to-a-circle). For [twisted sections](#twist-a-polygon-loft), use matching regular polygons with 3–16 sides and omit guides. See [Loft between sketches](solid-modeling.md#loft-between-sketches).

### Create and place components

Open a copy of [21 Orion Index Table](../Examples/collections/machine-tools.md#21-orion-index-table) and call `maccad_list_components` with the document ID. Each entry gives an `id`, name, root flag, active `bodyIDs`, `translationMM` and `rotationDegrees`. Select **Index arm** by name and pass its `id` as `componentID`.

1. Call `maccad_place_component` with `document`, the listed `revision`, `componentID` and `"rotationDegrees": [0, 0, 90]`. Omitting `translationMM` keeps the arm 19 mm above the origin.
2. Poll `maccad_plan_status` until ready. Compare the five bodies in the step result with the complete assembly in the plan. The handle center moves from XY (54, 0) to (0, 54) mm. The eight solids in **Fixed table** stay put.
3. Call `maccad_apply_plan` or `maccad_cancel_plan` with the document and matching `planId`. After Apply, use `maccad_save_document` to keep the placement on disk.

Both triples are absolute. MacCad rotates around the authored origin in X, Y, Z order before translating in world coordinates. Supply at least one complete triple. For a component driven by a joint, use [assembly motion](#preview-and-save-an-assembly-position) to adjust that relationship.

To build a component from scratch, use the following `steps` in `maccad_preview_plan`. Apply once to keep the entire bracket, or cancel to discard it.

```json
[
  {"command":"maccad_create_component","as":"bracket","arguments":{"name":"Bracket"}},
  {"command":"maccad_create_sketch","as":"pad","arguments":{"componentID":"$bracket","plane":"XY","shape":"rectangle","width":20,"height":6}},
  {"command":"maccad_extrude","arguments":{"sketch":"$pad","distance":4}},
  {"command":"maccad_place_component","arguments":{"componentID":"$bracket","translationMM":[30,0,8],"rotationDegrees":[0,0,90]}}
]
```

Use `maccad_rename_component` with `componentID` and `name` to rename a component. The create, rename and placement tools also work individually with a document and revision. Each starts a reviewable plan. You can target `"root"` even before the root has a saved ID. Refresh the list after the first component edit. Datum sketches, including `maccad_create_sketch_geometry` and `maccad_import_sketch_dxf`, accept an explicit `componentID`. Face sketches inherit their support's component.

### Align components to geometry

Use `maccad_align_component` to position a component from two pieces of geometry. It saves a static placement. For a mechanism that needs to move through a range, see [assembly motion](#check-assembly-travel).

Try a copy of the [Kestrel Rail Vise](../Examples/collections/machine-tools.md#22-kestrel-rail-vise). To set the opening to 12 mm, ask your MCP client to follow these steps.

1. Call `maccad_list_components` and keep the **Sliding jaw** ID and document revision. Find the body IDs for **Sliding brass liner** and **Fixed brass liner** in `maccad_get_model` under `manifest.bodies`.
2. Call `maccad_get_topology` on each liner with `kind: "face"`, `space: "assembled"` and `expectedCount: 1`. Use the filter `{"surface":"plane","nearPointMM":[19,0,34],"withinMM":0.001}` for the sliding liner. For the fixed liner, change the point to `[-37,0,34]`.
3. Call `maccad_align_component` with `document`, `revision`, the sliding jaw's `componentID`, `kind: "face"` and `gapMM: 12`. Pass the sliding result's `items[0].selector` as `source` and the fixed result's selector as `destination`. Each selector includes the body, feature version and persistent reference.
4. Poll `maccad_plan_status`. When ready, the step should report `translationMM: [-25,0,0]` and seven moving bodies. The two inside faces are now at X = −25 and −37 mm. Use `maccad_apply_plan` or `maccad_cancel_plan` with the matching `planId`.

| `kind` | Placement | Options |
| --- | --- | --- |
| `face` | Oppose planar face normals and keep the position along the destination plane. | `gapMM` defaults to zero. Positive values offset along the destination's outward normal. Set `flip` to true to match normals. |
| `edge` | Align straight edges at their midpoints. | Set `flip` to true to reverse the direction. |
| `vertex` | Bring two corners together while preserving rotation. | Omit `gapMM` and `flip`. |

For a multi-step plan, query the geometry after any step that changes a body's shape or placement. Pass each complete selector by alias, such as `"$moving.items.0.selector"`. MacCad verifies the alignment after rebuilding both bodies. It does not check clearance against the rest of the assembly.

### Insert editable history from another model

Call `maccad_insert_reusable_part` with the destination `document`, its current `revision`, and the source package's absolute `.maccad` `path`. Pass `sourceComponent` to copy a complete component, including unused sketches. Get its ID from the source manifest returned by `maccad_get_model`. For a source with an implicit Root, use its manifest's `documentId`. Alternatively, pass a `bodies` array of distinct active source IDs for a self-contained solid group or `body` for a single solid. Omit selection to copy the full model and its assembly relationships.

Use `preview: true` to inspect `insertedBodies` before committing a change. Component insertion also returns `insertedComponents` and `insertedSketches`. Read the destination model after applying to get its final copied IDs and conflict-free parameter names.

### Find and place standard parts

Use the full or `motion` tool set for the [Engineering Library](engineering-library.md). Start with `maccad_standard_parts` and `{"query":"M6 socket"}`. No document is required. A result describes a nominal part, its code, fields, supported detail levels and finishes. Filter by `category` or `code`. Use `offset` and `limit` (1–100) to page through the catalog. To manage the local shelf send `{"code":"CAST100","favorite":true}`, query `{"shelf":"favorites"}` or `{"shelf":"recent"}`, or send `{"clearRecent":true}`. Use `favorite:false` to unstar a code.

In a blank document, call `maccad_insert_standard_part` with the current handle and revision. For a 725 mm rail along Y use these arguments.

```json
{
  "document": "<document>",
  "revision": 0,
  "code": "T40",
  "dimensions": {"lengthMM": 725},
  "centerMM": [0, 0, 0],
  "axis": "y",
  "detail": "detailed",
  "prefix": "bench",
  "preview": true
}
```

Poll `maccad_plan_status` for this document. Check the returned plan ID and the preview geometry, then use `maccad_apply_plan` or `maccad_cancel_plan`. Use a unique prefix for each insertion. Try two more placements at X = 150 and 300 with code `CAST100`, axis `z` and no dimension overrides. For plate hardware use [Place fasteners](#place-fasteners-through-plates). The library chooses `samePurchase: true` on `maccad_body_pattern` for the internal balls of a grouped bearing and on `maccad_point_pattern` for a chain’s rollers. Omit it when making separate units.

### Prepare a purchasing list

Read `maccad_procurement`. In the exercise above expect one 725 mm length of T40 and two casters. Check `complete`, `incompleteReasons`, `unassignedQuantity` and `unpricedPurchases`. Each row links its `memberIDs` to the flat drawing numbers in `items`. The separate `maccad_parts_list` groups by design and includes `procurementCode` when every member shares a code.

- To price the two casters, copy the row's entire `part`, add `"unitPrice":35.25`, then call `maccad_set_procurement` with the document, current `revision`, `firstMember` equal to the first entry in `memberIDs` and the new object as `procurement`. It replaces the row's details, preserving each purchase group. Expect `pricedSubtotalUSD` of 70.50 in this exercise. Use `clear:true` instead of `procurement` to remove the decisions.
- For one body, pass `procurement` or `clearProcurement:true` to `maccad_set_body`. Supply a `code` and `source` of `make`, `buy` or `cut`. Only cut stock takes a required `lengthAxis` of `x`, `y` or `z`. Optional fields are `description`, `material`, `finish`, `manufacturer`, `partNumber`, `supplierURL` (HTTPS) and `unitPrice` (USD). For multiple solids bought together, use the same unique `group` and identical purchasing fields on those solids only. Read the list again before export.
- Export with `maccad_export_procurement_csv` using document, current `revision`, absolute `.csv` `path` and `scope` of `buy`, `cut`, `make`, `unassigned` or `all`. Empty selections and incomplete reports are rejected. Set `overwrite:true` only to replace an existing file.

### Reuse a Part Library component

To start with the [eight Monarch mechanical parts](solid-modeling.md#import-the-monarch-mechanical-parts), call `maccad_preview_library_import` with the absolute path to [Monarch Mechanical Parts.maccadlib](../Examples/Monarch%20Mechanical%20Parts.maccadlib) in `path`. Review the names, then pass `importID` to `maccad_apply_library_import`. Choose **Diamond Knurl** from the returned `parts`. Pass its `id` as `partID` to `maccad_insert_library_part` with a blank document's `document` and `revision`. Apply the ready plan. Set `grip_length` to **24 mm** and check that the active solid's `maximumMM` ends at Z = **31 mm**. To save this variation, use `maccad_save_library_part` with its component ID to retain the consumed tooth arrays.

Use a copy of [26 Vega Roller Carousel](../Examples/collections/mechanisms.md#26-vega-roller-carousel) to fill its last socket. The library belongs to the local MacCad installation. Saving a library copy leaves the source document and its revision unchanged.

1. Call `maccad_list_components` with the open `document`. Find **Guide roller** and keep its `id` and the response's `revision`.
2. Call `maccad_save_library_part` with `document`, `revision`, `componentID` set to that ID, and `name` set to `Vega spare`. The returned `id` identifies the library copy. You can find it again with `maccad_list_library_parts` and optional `search`. Names can repeat, so use IDs to distinguish copies.
3. Call `maccad_insert_library_part` with the destination `document`, its current `revision`, and the saved copy's ID as `partID`. Leave `originMM` at its default of `[0, 0, 0]`. This places the roller's authored origin at the empty socket while preserving its rotation.
4. Read `maccad_plan_status` until ready. The first result contains `insertedComponents`, `insertedSketches` and seven `insertedBodies`. The locating pin spans Z = −5.5 to 0 mm. The proposed assembly has 49 solids. Pass `document` and `planId` to `maccad_apply_plan` or `maccad_cancel_plan`.

To save a group of solids, supply `bodies` with distinct active body IDs instead of `componentID`. Include all dependencies and both ends of internal assembly relationships. The first saved body in source order anchors the group. A component capture also preserves unused sketches and can contain only sketches.

You can repeat `maccad_insert_library_part` in a [modeling plan](#preview-and-apply-a-modeling-plan) at different world XYZ coordinates in millimeters. Each placement receives independent editable history. One Undo removes the entire batch. Library management happens outside the plan and document Undo.

#### Manage and transfer saved parts

| Task | MCP call |
| --- | --- |
| Rename a copy | `maccad_rename_library_part` with `partID` and `name`. |
| Remove a copy | `maccad_remove_library_part` with `partID` and its current name as `confirmName`. Previously inserted parts remain independent. |
| Export a single native model | `maccad_export_library_part` with `partID` and a new absolute `.maccad` path in `path`. |
| Back up the whole library | `maccad_export_library_pack` with a new absolute `.maccadlib` path in `path`. |
| Import a pack | Call `maccad_preview_library_import` with `path`. Review `names` and `duplicateNames`, then pass `importID` to `maccad_apply_library_import` or `maccad_cancel_library_import`. Each imported entry receives a fresh ID. |

Only the latest successful pack preview is available. Apply uses the reviewed contents even if the file subsequently changes. Exports leave existing files untouched.

If a listing reports damage, export the readable copies first. To remove one damaged row, use `maccad_remove_damaged_library_part` with its latest `id` as `damagedID` and its exact `label` as `confirmLabel`. List again after each change. **Reset permanently deletes all copies, including readable ones.** Only a library needing recovery offers a `recoveryID`. The last-resort `maccad_reset_library` call requires that current ID and `confirmDeleteAll: true`.

### Export a dimensioned assembly

Open a copy of [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). Call `maccad_assembly_drawing` with its `document` and `action` set to `status`. The result includes the current `revision`, whether a layout is `saved` and the complete `layout`.

1. Copy the returned layout, set `offsets.height` to `4` and append an entry such as `{"code":"D","date":"2026-12-14","author":"QA","change":"Move height dimension for inspection"}` to `revisions`. Keep the saved `detailBodyID`, `additionalSections` and `auxiliary`.
2. Send `action` set to `save` with the complete replacement `layout` and current `revision`. Check `sheets`, `cutPositionMM` and `cutBodyIDs` in the result. Use `maccad_save_document` to persist the changed model.
3. Send `action` set to `export` with the new `revision` and an absolute `.pdf` path in `path`. Existing files require `overwrite` set to `true`. The PDF uses the saved [assembly layout](shop-drawings.md#draw-an-assembly) or the defaults when the model has none.

For a new layout, `axis` is the section normal (`x`, `y` or `z`) and `fraction` runs from 0 to 1 across the visible bodies. Defaults are `y` and 0.5. Supply `stationMM` on the main layout or any additional section to fix the world coordinate along that axis. It takes precedence over `fraction`. To restore relative placement remove `stationMM` and supply the desired fraction. Omit `detailBodyID` to leave out Detail B. The optional title fields are `title`, `organization`, `number`, `drawnBy` and `checkedBy`. Each of `width`, `height`, `depth`, `positionX`, `positionY`, `detailWidth` and `detailHeight` in `offsets` accepts −6 to +6 paper mm. Send `clear` with the current revision to remove the saved layout.

MacCad accepts up to twelve `additionalSections` after A–A. Each requires an `axis` and a unique `id` from `C E G I K M O Q S U W Y`. The following letter identifies the optional detail. Keep IDs when reordering or moving cuts. The array order controls the sheet order. Use optional `fraction`, `detailBodyID` and local `offsets` for `positionX`, `positionY`, `detailWidth` and `detailHeight`. For example, the second cut in the current Capella package is

```json
{"id":"C","axis":"x","fraction":0.5,"detailBodyID":"ad291a8f-e928-4a6c-99c5-b3cdbe921be1","offsets":{"detailWidth":2}}
```

Send the entire proposed layout with `action` set to `preview` and the current revision. Check `issues` before saving. The model and returned saved `layout` stay unchanged. Preview, save and export return `sections` with each `id`, one-based `sheet`, `cutPositionMM`, `cutBodyIDs` and, when requested, `detailID`, `detailSheet` and `detailBodyID`. Capella’s Detail D should be on sheet 5. A missing or oversized detail prevents saving and exporting the layout. Remove a section by omitting its entry from a replacement layout.

#### Check an offset cut and issue a revision

On a copy of Capella, send a complete replacement layout with `action` set to `preview`. This minimal example drops the old details to keep the crossing clear.

```json
{
  "quality": "exact", "hiddenEdges": true, "projection": "firstAngle",
  "axis": "y", "stationMM": 0, "jog": {"splitMM": 0, "stationMM": 8},
  "clouds": "capture"
}
```

The west screw stays in section A–A while the east screw leaves it. [Exact visibility](shop-drawings.md#resolve-hidden-edges-across-components) operates on placed solids. The sampled default handles larger assemblies, up to 2,048 visible bodies within its drawing budget. Use `hiddenEdges` only with exact visibility. The default projection is `thirdAngle`.

Add up to twelve [face dimensions](shop-drawings.md#dimension-parallel-faces-across-components) under `faceDimensions`. Each entry needs `first` and `second`, each with `bodyID` and `face` like an auxiliary view. Look for `distanceMM` or an `issue` in the returned entries.

Save the layout and move the index ring 2 mm. Preview with the saved layout, retaining `clouds` set to `keep`. Inspect `clouds.changedBodyIDs` and `clouds.hiddenOrRemovedBodyIDs`. The [revision clouds](shop-drawings.md#compare-revisions-and-share-a-drawing-style) flag changes to bounds, volume and sampled edges. Use `capture` to reset or `off` to clear. To match this drawing’s conventions in another model, merge the `template` object returned by status into the other model’s layout. Its own number, cuts, revision history and references stay intact.

#### Add a true-shape auxiliary view

For [Capella’s socket flat](shop-drawings.md#show-an-inclined-face-at-true-shape), read `layout.auxiliary` from `maccad_assembly_drawing` with `action` set to `status`. Pass the complete layout to `preview` at the same revision. The top-level `auxiliary` result should report sheet 6 and `sizeMM` close to `[2.886751, 3]`. The vector `normal` and face centroid `centerMM` use assembled coordinates.

To change the view, call `maccad_get_topology` with the body ID, `space` set to `authored` and `kind` set to `face`. Choose a plane and set `layout.auxiliary.bodyID` to the component ID and `layout.auxiliary.face` to the face’s persistent `reference`. Preview and check `issues`, then save the replacement layout and export with its new revision. A hidden component or stale face leaves a repair message in `auxiliary.issue` and blocks export. Omit `auxiliary` from the replacement layout to remove this view.

### Edit an exploded layout and export a PDF

Open a copy of [27 Vega Exploded Assembly](../Examples/collections/mechanisms.md#27-vega-exploded-assembly). Use `maccad_exploded_view` with the open `document` and the following actions.

1. **status** returns the current `revision`, saved `groups` and assembled bodies with their display offsets and bounds in millimeters. Use **show** to display the saved offsets and **model** to return to the assembly before editing. The model's solids stay in their assembled positions.
2. **preview** takes the revision and a complete replacement `groups` array. Copy all nine saved groups and change only `distanceMM` for **Spindle and collar** from 110 to 140. Check the returned `proposedGroups` and the extra 30 mm of Z offset on both bodies.
3. **apply** takes the returned `previewID` and saves the reviewed layout in one undoable edit. **cancel** takes the same ID and discards the draft. A manual edit invalidates the ID. Inspect the native editor before starting another preview.
4. To [link balloons to parts](shop-drawings.md#match-balloons-to-the-parts-list), call `maccad_export_exploded_pdf` with `style` set to `partsList`. Match each balloon against `rows[].item` in `maccad_parts_list` at the same revision. Up to 16 designs appear per sheet.
5. Call `maccad_export_exploded_pdf` with `document`, the new `revision`, an absolute PDF `path` and `style` set to `engineering` or `presentation`. The first produces vector outlines and the second produces a dark shaded sheet with an assembled inset. Set `overwrite` to true only when replacing an existing file. Save the document separately to keep the layout.

Each group contains a `name`, distinct active `bodyIDs`, a nonzero XYZ `direction` and a `distanceMM` from 0 to 100,000. MacCad normalizes the direction. Preserve the `id` of each existing group and omit it for a new one. Each body can appear once across the 64 groups and 1,000 assigned bodies allowed. Ungrouped bodies stay put. Preview an empty array to remove the layout.

For a half-open view, pass `action: "show"` with `fraction: 0.5`. Use **play** to continue toward 1, **pause** to hold the current frame and **status** to read `playing`, `fraction` and the interpolated offsets. Playing from 1 starts again at 0. The saved geometry, revision, layout distances and exported PDF stay unchanged.

To reproduce the opening movement in the [Monarch clip](../Examples/videos/monarch-motion.mp4), open a copy of [the lathe](../Examples/collections/lathe.md#204-monarch-toolroom-lathe). Include its document ID in each request.

1. Call `maccad_exploded_view` with `action: "show"` and `fraction: 0`. Call `maccad_set_view` with `cameraAngles: {"azimuth": -70, "elevation": 20}` and `fit: "all"`. The frame includes all 15 groups at both ends of their travel.
2. For frames 0 through 72, call **show** with the frame number divided by 72. After each call, use `maccad_export_image` with `subject: "viewport"`, `resolution: "hd"` and a distinct absolute PNG path. Setting the fraction explicitly keeps the motion independent of export speed.
3. Return to **model**. To make a movie, encode the frames externally at 24 frames per second.

### Isolate matching bodies

Open [Riverton Lathe Spindle](../Examples/199%20Riverton%20Lathe%20Spindle.maccad) and call `maccad_navigator` with the document ID, `action: "search"` and `query: "front roller pair"`. The 78 matches come from the saved exploded group. You can also search by body name, component, finish or saved visibility. Add `activeComponentOnly: true` for the current component or `byAssembly: true` to include STEP branch names.

To reproduce the [compact navigator exercise](getting-started.md#find-a-part-in-a-compact-window), search for `handle` in Saros Crank. Match the returned body IDs to **Handle foot** in `maccad_get_model`. Call `maccad_select` with the document and that `body` ID. The search alone leaves the selection unchanged.

Inspect `bodyIDs` for all matches and `isolatableBodyIDs` for those available to show. Repeat the query with `action: "isolate"` and the returned `revision`. Check `visibleBodyIDs`, then use `maccad_export_image` with `subject: "viewport"` to capture the bearings. Call `maccad_navigator` with just the document ID and `action: "restore"` to return to the original framing. Isolation leaves saved visibility and the revision unchanged.

### Compare body finishes

To give a solid a lasting finish, call `maccad_set_body` with `document`, its current `revision`, a `body` ID and an `appearance`. Use the exact preset name from the table or `default` to clear the override.

| Look | `appearance` |
| --- | --- |
| Cool metals | `steel`, `polishedSteel`, `aluminum`, `brushedAluminum`, `brushedTitanium`, `castIron` |
| Warm metals | `brass`, `copper`, `satinBronze`, `polishedGold` |
| Turned metals (Z spindle) | `turnedAluminum`, `turnedSteel`, `turnedBrass` |
| Clearcoat paint | `cobaltMetallic`, `garnetMetallic`, `pearlWhite` |
| Anodized finishes | `anodizedBlue`, `anodizedBlack`, `anodizedRed` |
| Ceramic and enamel | `ceramicIvory`, `racingEnamel` (glossy deep green) |
| Plastics and rubber | `plastic`, `texturedNylon` (graphite), `rubber` |

Try [Kitalpha Regulator](../Examples/collections/clocks.md#168-kitalpha-regulator) on a copy. Open it with `maccad_open_document`, then pick two visible bodies from `maccad_get_model` under `manifest.bodies`. [Export a Studio image](#render-a-native-studio-image), then substitute the body IDs in these `maccad_preview_plan` steps.

```json
[
  {"command":"maccad_set_body","arguments":{"body":"<first ID>","appearance":"racingEnamel"}},
  {"command":"maccad_set_body","arguments":{"body":"<second ID>","appearance":"polishedGold"}}
]
```

When the plan is ready, check `results[].appearance` for the proposed finishes. Apply it and export another PNG at the same camera angle and lighting. Compare the green and gold against the first image. Save the document to keep the finishes.

For a custom finish, omit `appearance` and send `customFinish` with an opaque sRGB `hex`, `metallic` from 0 to 1 and `roughness` from 0.01 to 1. This plan step changes the [Pictor selector](../Examples/collections/inspection.md#95-pictor-sample-dial) to gold. Substitute the body ID for `Selector` from `maccad_get_model`.

```json
{"command":"maccad_set_body","arguments":{"body":"<selector ID>","customFinish":{"hex":"#FFA811","metallic":0.9,"roughness":0.27}}}
```

Read the applied finish in `manifest.bodies[].appearance`. A custom finish returns the three fields together and a preset returns its name. Default appears as `"default"` in the plan step and omits the field in the manifest.

Add `texture` to `customFinish` for `brushed`, `turned`, `textured`, `metallicFlake`, `polished`, `anodized` or `oxidized`. With a texture, optional `grainScale` ranges from 0.25 to 8 and defaults to 1. Omit both fields for smooth shading. For the [Antikythera barrel](../Examples/screenshots/241-patina.webp), use `{"hex":"#BF7947","metallic":0.88,"roughness":0.35,"texture":"oxidized","grainScale":3.5}`. Check the saved values in `manifest.bodies[].appearance` after reopening.

For the [Motorsport finishes](solid-modeling.md#finish-the-ascari-chassis), use `carbonTwill`, `slickRubber`, `anodizedTitanium`, `forgedMagnesium`, `auroraPearl`, `milledAluminum` or `rossoMetallic`. Custom textures also accept `pearl`, `twill` and `milled`. The last two take `grainAngleDegrees` from −180 to 180. Ascari’s chassis uses this custom finish.

```json
{"customFinish":{"hex":"#343C47","metallic":0.48,"roughness":0.38,"texture":"twill","grainScale":1.5,"grainAngleDegrees":30}}
```

To finish a group in one edit, provide the first `body` and up to 255 distinct `additionalBodies`. Only the first body receives optional `name` or `visible` changes. Choose one of `appearance`, `customFinish` or `copyAppearanceFrom`. The latter copies another active body's setting once, including Default. It leaves an imported body's original color on that body.

```json
{"command":"maccad_set_body","arguments":{"body":"<Sample 01 ID>","additionalBodies":["<Sample 02 ID>","<Sample 03 ID>"],"copyAppearanceFrom":"<Selector ID>"}}
```

Use [Pictor](../Examples/collections/inspection.md#match-the-pictor-samples) and include the remaining nine sample IDs to match the full dial. A repeated or unavailable target rejects the entire edit.

### Automate the Aurelia chronograph

Open a disposable copy of [218 Aurelia Chronograph](../Examples/collections/clocks.md#218-aurelia-chronograph) with `maccad_open_document`. Supply the returned document ID and current revision for edits and exports. Refresh the revision after each committed change.

1. Read `maccad_get_model`. Find the **Engrave** feature in `manifest.features`. Call `maccad_engrave` with its ID as `engravingID`, `text` set to `MC-218` and `preview` set to true. Inspect `removedMM3` and submit again with preview off. A new engraving takes `support` with the body ID and planar face reference from `maccad_get_topology` instead of an engraving ID. Supply a PostScript `font` name, `height`, `depth`, `offsetX`, `offsetY` in mm and `angle` in degrees as needed. The returned sketch and cut IDs survive lettering edits.
2. Read `maccad_motor` with action `status`. In its drive, find the `rotateTrack` stage for **Balance rim** and change `track.cycles` to 6. Send the complete drive with action `resolve`, then `save`. Use `show` at fraction 0.08333333 for the first maximum and `close` to return. Check 30 samples with action `check`. These are individual poses. A continuous clearance guarantee requires a separate analysis.
3. List views with `maccad_saved_view`. Send the IDs of **Nocturne** and **Porcelain light** to `maccad_studio_batch`. The example request uses placeholders for the IDs and revision.

```json
{
  "document": "DOCUMENT_ID",
  "revision": 2,
  "viewIDs": ["NOCTURNE_ID", "PORCELAIN_ID"],
  "resolution": "hd",
  "divider": 0.53,
  "path": "/absolute/path/Aurelia.zip"
}
```

The ZIP contains individual PNGs and a JSON list of file names, view IDs and configuration IDs. A divider between 0 and 1 adds a split PNG of exactly two shots. The first image occupies the left fraction. Omit the divider for other batch sizes. Optional `configurationIDs` selects up to eight saved variants. A batch can contain 32 images across all variants. Use `uhd` for 4K and `overwrite: true` only when replacing a previous archive.

To run a cancellable batch, add `background: true` to the request. Pass the returned `jobID` and the same document ID to `maccad_studio_batch_job` with action `status` or `cancel`. Wait for `completed`, `canceled` or `failed` before starting another batch. A canceled batch preserves any earlier ZIP.

Recall **Nocturne** and call `maccad_export_animation` with mode `motor`, 24 fps, 6 seconds and an absolute MP4 path to [recreate the study](../Examples/videos/218-aurelia.mp4). Save the edited document with `maccad_save_document` and reopen it to check the text and track values.

### Share a branded assembly

Use a copy of [Capella Bearing Carrier](../Examples/collections/hardware.md#217-capella-bearing-carrier). Pass the open document handle to each tool. Use `maccad_saved_view` with action `list`, then action `recall` with the `viewID` for **Capella • North light**. Call `maccad_studio` with action `status`. Check `settings.matchEnvironment`, the linear `environmentGain` multiplier and the top-level `decal`. The status omits the image bytes.

For [Capella in Cinema](inspection-and-exchange.md#shoot-capella-in-cinema), call `maccad_studio` after recalling the shot.

~~~json
{
  "document": "<window handle>",
  "action": "show",
  "preset": "cinema",
  "cameraAngles": { "azimuth": -54, "elevation": 38 },
  "projection": "Perspective",
  "frameFill": 0.87,
  "decal": { "finish": "foil", "opacity": 95 },
  "settings": {
    "exposure": 0.2, "rayTracing": true, "reflectionDepth": 2,
    "reflectionQuality": "fine", "reflectionShadows": true,
    "shadowQuality": "fine", "occlusionRadiusMM": 6, "colorBounce": 40
  }
}
~~~

If `rayTracingSupported` is false, omit the `settings` object for a faster preview. Set `settings.environment` to `atelier` on its own to try the warm strip lights without changing the rest of the rig. Set `settings.filmStrength` from 0 to 100 percent for the film curve. Decal finishes are `inherit` (the body finish), `matte`, `enamel` and `foil`. Opacity ranges from 0 to 100 percent. Changing only the finish or opacity keeps the original PNG and its placement.

Move the artwork to the other side with `maccad_studio`.

~~~json
{
  "document": "<window handle>",
  "action": "show",
  "decal": { "offsetY": 22, "angle": 180 }
}
~~~

To place new artwork, use `maccad_get_topology` on **Carrier** with `kind: "face"`, `filter: {"surface":"plane","nearPointMM":[0,0,10],"withinMM":0.02}` and `expectedCount: 1`. Use the returned face reference and the body ID in this `maccad_studio` request. Omit `environmentPath` to keep the recalled panorama.

~~~json
{
  "document": "<window handle>",
  "action": "show",
  "environmentPath": "/absolute/path/studio.hdr",
  "settings": { "matchEnvironment": true, "environmentIntensity": 46 },
  "decal": {
    "body": "<carrier ID>", "reference": "<face reference>",
    "path": "/absolute/path/brand.png", "widthMM": 18,
    "offsetX": 0, "offsetY": -22, "angle": 0
  }
}
~~~

Offsets are millimeters and angles are degrees. Send `removeDecal: true` to clear the image or recall the original shot to restore it. Save a variation with `maccad_saved_view` action `save`, a name and the current revision. Save the document to keep it between sessions.

While Studio is active, call `maccad_export_model` with `format: "glb"` and an absolute `.glb` path. Repeat with `format: "usdz"` and a `.usdz` path. Each receipt should report nine bodies on Capella. Specify `bodies` to restrict the export, `revision` to guard against stale edits and `overwrite: true` only when replacing an existing file. See [what review viewers reproduce](inspection-and-exchange.md#share-a-3d-review).

### Render a native Studio image

Call `maccad_studio` with `action: "show"` to open Photo Studio in the chosen document. The following arguments apply the Showcase preset, adjust the reflected highlights and fit the housing to an isometric view.

~~~json
{
  "document": "<window handle>",
  "action": "show",
  "preset": "showcase",
  "orientation": "Isometric",
  "projection": "Orthographic",
  "frameFill": 0.88,
  "settings": {"lightRotation": 25, "reflections": 80, "exposure": 0.1}
}
~~~

Set `frameFill` to a fraction from 0.50 through 0.96 to center visible geometry in the 16∶9 frame. A value of 0.88 matches **Fill HD Frame** in [Photo Studio](inspection-and-exchange.md#photo-studio). This enables `framesForHD` and preserves the current angle if you omit `orientation`. Call it again after changing geometry or projection. Save the resulting camera with `maccad_saved_view` to recall the same composition. See [Orion](../Examples/collections/cooling.md#frame-orion-in-photo-studio).

For product photography, pass `"preset": "gallery"` to `maccad_studio` with `"action": "show"`. To keep the current background and exposure, pass `"settings": {"lightRig": "gallery"}` instead. Adjust `lightRotation` to move the panel reflection across the part.

Presets are `showcase`, `gallery`, `cinema`, `precision`, `workshop` and `classic`. Omit the preset to build on the current lighting. The `settings` object accepts any combination of `lightRig`, `finish`, `backdrop`, `gradientStart`, `gradientEnd`, `gradientAngle`, `keyIntensity`, `fillIntensity`, `rimIntensity`, `keyFilter`, `fillFilter`, `rimFilter`, `lightRotation` (−180 to 180 degrees), `reflections` (0 to 100 percent), `exposure` (−2 to 2 EV), `showsModelEdges`, `showsGroundShadow`, `showsAmbientOcclusion`, `occlusionRadiusMM` (0 to 100), `colorBounce` (0 to 100 percent), `rayTracing`, `reflectionDepth` (1 or 2), `reflectionShadows`, `reflectionQuality` (`mirror`, `standard` or `fine`), `shadowSoftness` (0 to 200 percent), `shadowQuality` (`fast`, `standard` or `fine`), `framesForHD` and `transparentPNG`. Set `framesForHD` to true to compose and save a 16∶9 view that matches HD and UHD output across window sizes. The tool schema lists the exact finish, lighting and backdrop choices. A saved body finish takes precedence over the session finish.

For direct shadows and reflections, check `rayTracingSupported` in the `maccad_studio` result. When true, call the tool again with the same document, `action: "show"` and `settings: {"rayTracing": true, "reflectionDepth": 2}`. Use `1` for a single reflection (the default) or `2` to follow another reflection at the next metallic surface. Set `reflections` above zero. Try recalling the two front views in [Iris](../Examples/collections/studio.md#60-iris-reflection-bench). This affects the preview and exported Studio PNG. A new preset turns tracing off unless overridden in the same call. Setting `reflections` to 0 retains the traced shadows. Unsupported Macs reject requests to enable tracing.

On [Nashira](../Examples/collections/flow.md#85-nashira-diffuser), recall **Short reach**, then call `maccad_studio` with `action: "show"` and `settings: {"rayTracing":true,"showsAmbientOcclusion":true,"occlusionRadiusMM":45}`. Export on either side of this change. A positive radius uses nearby model surfaces to shade recesses. At zero or with tracing off, Ambient Occlusion uses the screen-space pass. Turning off `showsAmbientOcclusion` disables both.

In [Caph](../Examples/collections/studio.md#94-caph-light-wells), recall **Direct light**. Export a Studio image, then pass `settings: {"colorBounce":100}` to `maccad_studio` with `action: "show"` and export again. The saved camera uses traced ambient occlusion with a 35 mm radius. Setting `colorBounce` to zero restores the original lighting.

To see shadows in a polished surface, use `maccad_saved_view` to recall **Unshaded reflection** on [Mirach](../Examples/collections/studio.md#121-mirach-shadow-theater). Pass `action: "show"` and `settings: {"reflectionShadows":true}` to `maccad_studio`. Export a Studio image. The lower mirror now shows the projected letters. This option needs ray tracing and a nonzero reflections level.

To compare finishes, recall **Mirror rays** on [Arcturus](../Examples/collections/products.md#81-arcturus-tone-bank) and export a Studio PNG. Call `maccad_studio` with `action: "show"` and `settings: {"reflectionQuality":"fine"}`. Export again to a different file. The copper reflections soften on the brushed plate. The sharp default (`mirror`) uses one ray. Use `standard` for 8 rays or `fine` for 32 per reflecting pixel.

To compare shadows, recall **Hard shadows** on [Solstice](../Examples/collections/clocks.md#72-solstice-shadow-clock), export the view, then call `maccad_studio` with `action: "show"` and `settings: {"rayTracing":true,"shadowSoftness":175,"shadowQuality":"fine"}`. Export again. Both saved views use the same camera. At 0% each light casts a hard shadow regardless of quality.

Call `maccad_export_image` with the same `document`, `subject: "studio"`, `resolution: "hd"` and an absolute local `path` ending in `.png`. Use `viewport` (default), `hd` (1920 × 1080) or `uhd` (3840 × 2160) for resolution. Set `overwrite: true` to replace a file. Other subjects are `viewport` for the current solid view, `selectedPart` for a focused body and `sketch` for a solved sketch. Omit resolution for a sketch.

Use `maccad_studio` with only `document` and `action: "status"` to read the session settings or `action: "model"` to return to modeling. These calls preserve the model revision.

### Inspect zebra stripes

Use zebra stripes to see how a reflection flows across adjacent faces. On a copy of [Merak Fairing](../Examples/collections/transport.md#169-merak-fairing), pass these arguments to `maccad_studio`. Reflected light and dark bands replace the surface lighting across all body finishes. The saved materials stay intact.

```json
{
  "document": "<window handle>",
  "action": "show",
  "orientation": "Isometric",
  "projection": "Orthographic",
  "frameFill": 0.88,
  "settings": {"zebraStripes": true, "zebraAngle": 0, "zebraCount": 16}
}
```

Follow one stripe across a seam. A sudden step or kink is a reason to inspect that join more closely. Repeat the call with just the document, `action: "show"` and `"settings":{"zebraAngle":45,"zebraCount":24}` to check the same join from a different stripe direction. This is a visual check. It cannot certify continuity.

The angle ranges from −180° to 180°, with 0° horizontal. Use a whole count from 4 to 64. Higher counts make the bands narrower. The defaults are 0° and 16 bands with inspection off.

[Export a Studio PNG](#render-a-native-studio-image) to share the inspection, or [save the camera](#save-and-recall-a-camera) and the document to recall the stripe settings later. Send `"settings":{"zebraStripes":false}` with `action: "show"` to restore the original lighting.

### Inspect draft angles

Use Draft Analysis to find shallow walls before changing a taper. Open [Ascella Draft Gauge](../Examples/collections/inspection.md#170-ascella-draft-gauge) and send these arguments to `maccad_studio`.

```json
{
  "document": "<window handle>",
  "action": "show",
  "orientation": "Isometric",
  "projection": "Orthographic",
  "frameFill": 0.88,
  "settings": {"draftAnalysis": true, "draftDirection": "+Z", "draftAngle": 3}
}
```

The colors show signed draft from the surface normal relative to the selected world axis. A wall parallel to the pull has zero draft. Rotating the camera keeps the pull direction fixed.

| Color | Meaning at a 3° threshold |
| --- | --- |
| Teal | Positive draft of +3° or more |
| Amber | Low draft between −3° and +3° |
| Coral | Negative draft of −3° or less |

Repeat the call with the same document, `action: "show"` and `"settings":{"draftAngle":6}`. The +4° wall on **Boss 2** changes from teal to amber. Send `"settings":{"draftDirection":"-Z"}` to reverse the pull. Teal and coral swap while amber stays amber. Use any of `+X`, `-X`, `+Y`, `-Y`, `+Z` or `-Z` and a threshold from 0.1° to 30°. The defaults are +Z and 3°.

Enabling Draft Analysis turns off [zebra stripes](#inspect-zebra-stripes) and vice versa. A request that enables both fails. [Save the view](#save-and-recall-a-camera) to recall the inspection later, or [export a Studio PNG](#render-a-native-studio-image). Send `"settings":{"draftAnalysis":false}` to restore the original lighting.

The colors are a visual check of local slope. They cannot establish whether a part clears a mold. To change the actual shape, edit the extrusion or [draft the faces](#draft-faces-before-shell).

### Set exact camera angles

Pass these fields with the document ID to `maccad_studio` to match the camera in [Alcyone’s low three-quarter view](../Examples/collections/flow.md#aim-the-camera-on-alcyone). Recall the [saved view](#save-and-recall-a-camera) to restore its lighting and backdrop too.

```json
{"action":"show","cameraAngles":{"azimuth":-67.5,"elevation":14},"projection":"Perspective","frameFill":0.88}
```

Both angles are in degrees. Azimuth runs from −180 to 180, starting at +X and turning toward +Y. Elevation runs from −90 to 90 above the XY plane. Front is (−90, 0). At either pole, azimuth still controls the rotation of the image.

`maccad_set_view` accepts `"adaptiveDetail": true` (the default) or `false`. Read back `adaptiveDetail` from the result. This is the [Views → Adaptive Detail](inspection-and-exchange.md#navigate-the-viewport) choice for the current window. It leaves the document revision unchanged. A viewport export never uses the temporary camera-motion mesh.

Use the same `cameraAngles` object in `maccad_set_view` with optional `"fit":"all"`. Choose just one of `orientation`, `cameraAngles` or `lookAtSection: true`. Read back `cameraAngles` from the view result or from Studio’s `status` action. Allow for floating-point rounding.

### Light and focus an exploded assembly

Open [Spica Bearing Showcase](../Examples/210%20Spica%20Bearing%20Showcase.maccad). Pass these arguments to `maccad_studio`, then call `maccad_export_image` with `subject: "studio"` and `resolution: "hd"`.

~~~json
{
  "document": "<window handle>",
  "action": "show",
  "preset": "gallery",
  "projection": "Perspective",
  "cameraAngles": { "azimuth": -114, "elevation": 19 },
  "frameFill": 0.9,
  "settings": {
    "explodedPercent": 86,
    "environment": "atrium",
    "environmentIntensity": 45,
    "environmentRotation": 37,
    "focalLengthMM": 78,
    "depthOfField": true,
    "aperture": 2.8,
    "focusOffsetMM": 20
  }
}
~~~

Use `explodedPercent` from 0 to 100 with a saved exploded layout. Try `foundry`, `coast` or `off` for the environment. To import a panorama, pass an absolute local `environmentPath` to the show action outside `settings`, and omit `environment` or set it to `imported`. Check `hasImportedEnvironment` in the reply. A saved view embeds the lighting probe. Set `appearance` on `maccad_set_body` to `glass`, `acrylic`, `castIron`, `knurledSteel` or `knurledBrass` to try the corresponding finishes.

### Set the Studio gradient

Pass these `settings` to `maccad_studio` with `action` set to `show` to match the [Serpens](../Examples/collections/cooling.md#106-serpens-recuperator) backdrop.

```json
{"backdrop":"customGradient","gradientStart":"#0A1A39","gradientEnd":"#83B7BE","gradientAngle":32}
```

Colors use six hexadecimal sRGB digits after the #. Set the angle between −180° and 180°. Zero runs down the screen, 90° runs right and −90° runs left. Omit a field to retain it during edits. A saved Studio view includes both colors and the angle.

### Shape Studio highlights

Pass `softboxShape` in `maccad_studio` settings. Choose `tall` (default), `strip`, `square` or `wide`. The choice affects the reflected key and fill lights, including in ray-traced views. Saved Studio views retain it. Older views use `tall`.

Set `softboxSize` from 25 to 200 percent and `softboxLift` from −45° to 105°. The defaults are 100 and 0. These settings affect the reflection cards without turning the lights. After recalling **Edge highlights** on [Polaris](../Examples/collections/products.md#move-the-reflections-on-polaris), pass `action: "show"` and `settings: {"softboxLift":85,"softboxSize":135}` to `maccad_studio` to match **Crown highlights**. The existing camera, light rotation and backdrop stay in place.

Recall **Tall softbox** on [Aster](../Examples/collections/machine-tools.md#compare-the-softboxes-on-aster). Send the following fields with its document ID to narrow the highlight without moving the camera.

```json
{"action":"show","settings":{"softboxShape":"strip"}}
```

### Balance Studio lights

Pass `keyIntensity`, `fillIntensity` and `rimIntensity` in `settings` to `maccad_studio`. Each accepts 0 to 300 percent. Omit the preset to keep current settings for any sources you leave out. A preset restores all three to 100% before applying overrides. Saved views created before these controls use 100% on each source.

Recall **Balanced** on [Sirius](../Examples/collections/flow.md#104-sirius-impeller) and supply these arguments along with `document` to match **Edge light**.

```json
{"action":"show","settings":{"keyIntensity":15,"fillIntensity":55,"rimIntensity":300}}
```

### Filter Studio lights

Use an sRGB `#RRGGBB` string for each [light filter](inspection-and-exchange.md#filter-each-studio-light). Recall **Balanced** in [Sirius](../Examples/collections/flow.md#filter-the-impeller-lights), then pass these arguments with the document ID to `maccad_studio` for **Fire and ice**.

```json
{"action":"show","settings":{"keyFilter":"#FFC88C","fillFilter":"#40CAFF","rimFilter":"#FF843C"}}
```

Omit the preset to change one filter while keeping the others. Set a filter to `#FFFFFF` to clear it. Use `maccad_saved_view` to save or recall the filters with the camera and lighting.

### Export a sketch or part by ID

Use `sourceID` and the current `revision` with `maccad_export_image` to export a solved sketch or one active body while leaving the selection and camera alone. With no ID, MacCad uses the current selection. A supplied revision also protects viewport and Studio exports against a stale model.

1. Open [Eclipse Aperture Stack](../Examples/collections/products.md#30-eclipse-aperture-stack). From `maccad_get_model`, read the IDs of the **Upper linked outline** feature and the **Upper aperture plate** body. Select **Base aperture plate** with `maccad_select`.
2. Show Studio with the Showcase preset, Isometric orientation and Midnight backdrop. Call `maccad_export_image` with the document handle, revision, `subject: "sketch"`, the sketch feature ID as `sourceID` and an absolute PNG path. Leave out `resolution`. The 1800 × 1320 image shows the projected curves.
3. Change the path and use `subject: "selectedPart"`, the upper body ID as `sourceID` and `resolution: "hd"`. The isolated silver plate fills its own frame and uses the active lighting. Check the returned `sourceID` and read the model again. The base is still selected.

### Save and recall a camera

Call `maccad_saved_view` with `document`, `action: "save"`, a unique `name` and the current `revision`. Saving in Studio stores lighting and image settings with the camera. Save the document to keep the result after closing it.

Use `action: "list"` to read `views`. Pass an entry’s `id` as `viewID` to `action: "recall"` to restore it. To capture the current composition in an existing view, use `action: "update"`. The `update`, `rename` and `delete` actions require both `viewID` and the latest `revision`. Include the new `name` for `rename`.

### Solve a closed mechanism

On a copy of [Rivola](../Examples/collections/mechanisms.md#271-rivola-four-bar), call `maccad_assembly_mechanism` with the document ID and current revision. Read the first body ID in the **Crank** group. Pass the same document and revision with these fields, substituting that ID.

```json
{"drag":{"body":"CRANK_BODY_ID","point":[-30,12,19],"to":[-66,24,19]},"preview":true}
```

The point belongs to the left floating pin in the original assembly. The solution should report one degree of freedom, mobility `[1,1,1]` and `dragPoint` near `[-66,24,19]`. The opposite floating pin moves to `[66,24,19]`. Remove `preview` to apply. The returned mechanism stores each solved pose as XYZ translation in mm and a unit quaternion in XYZW order. Every anchor and drag handle uses the original assembly coordinates. The drag destination is in the current world frame.

To replace the graph, supply `mechanism` with `groups` and `constraints`. Each group has a `name`, a list of `bodies` and an optional `pose`. Each constraint has a `kind` and two anchors, `a` and `b`. An anchor has a `point`, a member `body` (omit for ground) and when needed an `axis`. Use `spherical`, `fixed`, `hinge`, `universal`, `parallel`, `slider`, `distance` or `offset`. Hinge, universal and parallel need axes at both ends. Slider and offset use the first axis. Distance takes a positive `value`, offset a signed `value`, both in mm. Supply `constraintNumber` (starting at 1) and `constraint` to replace one row. Use `clear: true` to remove the entire graph and restore original placements. Preview before applying changes. The limit is 32 moving groups and 128 constraints. [See the editor](assembly-motion.md#close-a-four-bar-linkage).

### Optimize Maranello under load

Open a copy of [273 Maranello Grand Prix](../Examples/collections/transport.md#273-maranello-grand-prix) with the full, motion or studies catalog. In `maccad_get_model`, find **DRS spar** in `manifest.bodies`. First [run a static case](inspection-and-exchange.md#reproduce-the-load-through-mcp) with `maccad_structural`, also available in inspect. Use `field: "displacement"` and `image: true` for a PNG. The full-load tip displacement should be about **0.347 mm**.

Call `maccad_optimize_loads` with `document`, the current `revision`, the spar ID in `body` and these fields.

```json
{
  "drivers": [
    {"name":"spar_width","low":30,"high":50,"steps":5},
    {"name":"spar_height","low":22.5,"high":37.5,"steps":5}
  ],
  "axis":"x", "fixed":"min", "material":"aluminum", "divisions":24,
  "loadsN":[[0,0,-500],[0,250,0]],
  "minSafetyFactor":2, "maxDeflectionMM":0.5, "massWeight":0.8, "image":true
}
```

The first call leaves the model unchanged and returns a comparison PNG alongside `baseline` and ranked `rows`. Each `reading.cases` follows load order. Expect 17 feasible sizes and `bestIndex` equal to **3**, the **30 × 33.75 mm** row. This is the row’s original grid ID. Use `pareto` for the [mass and stiffness tradeoff](inspection-and-exchange.md#optimize-the-drs-spar). Inspect `problem` on rejected rows. If none qualify, there is no `bestIndex`.

To try that size, repeat the request with `previewIndex: 3`. MacCad reruns the search and starts a modeling plan to check the chosen edit. Poll `maccad_plan_status` until ready and verify the returned `planId` and changes. Call `maccad_apply_plan` with that ID and `allowedBodyIDs` containing only the spar ID. Use the new revision for another static check. The spar now occupies **243,000 mm³**. [Run the complete exercise](../Scripts/verify-maranello.py) on a temporary copy.

Use one or two different length parameters with 2–9 steps each and one to four nonzero force vectors. Choose aluminum, titanium or steel and 6–28 grid divisions. Check [the mesh limitations](inspection-and-exchange.md#read-the-map) before comparing designs.

### Study bump steer through MCP

Open a copy of [Ascari](../Examples/collections/transport.md#270-ascari-front-suspension). Use `maccad_suspension` in the full or motion catalog with `document`, the current `revision` and `action: "inspect"`. The response includes study points, settings and body assignments. Use `defaults` for a fresh starting setup.

- Use `pose` with `positive: 25`, `negative: -25`, `rack: 20` (mm) and optional `speed` in mm/s. Read both corners and the per-body transforms. To measure an exact posed gap and overlap volume, add `pair` with two active body IDs.
- Use `show` to preview a pose on the saved study, `play` to cycle opposing travel and `close` to return to neutral. Changes in the inspector should be saved or reverted before remote playback.
- Use `sweep` with `travel: 25`, `rack: 0` and `count: 21`. The graph spans −25 to +25 mm of simultaneous travel. With `pair`, use at most 41 samples and inspect `pairClearance.worst`. A zero gap can indicate contact or overlap. Read `overlapMM3` to distinguish them. A sweep only reports the positions tested.

For [roll center and wheel rate](assembly-motion.md#read-roll-center-wheel-rate-and-anti-dive), read `geometry` in a pose or `axleGeometry` in a sweep. To [check between keys](assembly-motion.md#check-the-gap-between-suspension-poses), use `action: "continuous"`, a solid pair, `clearanceMM` and a probe `budget`. Treat `unresolved` as incomplete.

Preview a rack placement search by adding these fields to the document and revision.

```json
{"action":"optimize","travel":25,"rack":0,"count":21,"rangeY":15,"rangeZ":15,"divisions":7,"keep":5,"setup":{"minimumGap":3}}
```

Compare `search.baseline` with `search.best`, `unreachable` and `clearanceRejected`. Each candidate changes the rack’s neutral Y and Z coordinates, recomputes the neutral tie-rod length and minimizes the larger wheel’s peak absolute toe change. The gap constraint is between the tire cylinder, chassis side planes and optional keep-out sphere. It excludes other solids. The default Ascari search evaluates 49 candidates, improving the sampled peak from 0.191° to 0.069° at rack [196,117,310].

To preview that rack, use `{"action":"save","points":{"rack":[196,117,310]},"preview":true}`. Repeat without preview to commit. Points and setup are patches. Supplying `bindings` replaces the full assignment list. Each entry has `side` of 1 or −1, a `member` and a list of `bodies`. Each body can appear once. Use `clearObstacle: true` to remove the sphere or `action: "clear"` to remove the study. With a split tie rod use `tieRod` for the inner sleeve and `tieRodOuter` for the outer end. Read `tieRodLengthChangeMM` to check the length difference. Hardpoint changes do not resize the neutral solids. After remodeling them, send `rebase: true` with `save` to reset their reference points. [Read the measurement conventions](assembly-motion.md#measure-bump-steer-on-ascari).

Use `trails: true` with `show` or `play` to draw the wheel, steering and damper paths. For each position, `sweep` returns both corners including `wheelCenter`, `steeringArm`, `rockerInput` and `damperEye`.

#### Compare steering and spring changes together

On an unchanged copy of Ascari, pass the following fields with the document and revision to `maccad_suspension`. The call leaves the document untouched.

```json
{
  "action": "compare",
  "travel": 25,
  "count": 21,
  "comparison": {
    "racks": [-10, 0, 10],
    "candidates": [
      {"name": "Lower rack", "points": {"rack": [196, 117, 310]}},
      {"name": "Too stiff", "springNPerMM": 5000}
    ],
    "goals": [
      {"metric": "toeChangeDegrees", "target": 0, "scale": 0.1},
      {"metric": "wheelForceN", "maximum": 2500}
    ]
  }
}
```

Each of up to 32 candidates inherits the saved study. Override any hardpoints, `preloadN`, `springNPerMM` or `dampingNsPerMM`. Use 1–7 rack translations, 3–101 odd samples per sweep and optional `speed` in mm/s. For each rack translation the toe change is relative to that setup’s ride height at the same steering position.

Read `ranked` for the original **Baseline** and the proposed setups. Each row reports limits over both wheels at all sampled positions. A failed solve, tire envelope shortfall or goal limit violation disqualifies a setup. **Too stiff** exceeds the wheel force limit. For each target the score uses the worst absolute deviation divided by its scale. Scores add, with the lowest total first. You can also set goals on `camberDegrees`, `casterDegrees`, `compressionMM`, `motionRatio` and `tireGapMM`. Apply a candidate separately with `save` and the same changes under `points` and `setup`.

Run [verify-ascari.py](../Scripts/verify-ascari.py) from the repository to exercise the flap hinge, suspension, five exact solid measurements, ranking, cowl edit and persistence on a temporary copy.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-ascari.py .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

### Suggest assembly joints

MacCad can [find Smart Joints](assembly-motion.md#smart-joints) from two body IDs. Call `maccad_suggest_joints` with `document`, `parentBody` (fixed) and `childBody` (moving). Use a moving body without a placement relationship. This read-only call returns the document revision and ranked `items`.

1. Inspect each candidate’s `arguments.kind`, `freeMotions` and `travelMM`. Gear meshes include `pitchDistanceMM`. A shaft fit includes `shaftRadiusMM`, `boreRadiusMM`, `radialClearanceMM` and `seatCenterMM`. Check the seat coordinates when holes share a diameter.
2. Copy the chosen `arguments` into `maccad_create_joint` and add `document`, the returned `revision` and a unique `name`. Keep both selectors intact, including any nested `rim` reference, `offsetMM` and `phase` in radians. Use `gearMesh`, `fastener` and `tangent` with their matching proposals. To allow slide on a suggested shaft hinge, set `kind` to `concentric`. For opposed planar faces you can change `fixed` to `coincident`, `parallel` or `distance`.
3. Wait for the preview plan to be ready and inspect the result. Apply with `maccad_apply_plan` or cancel it. Read `maccad_list_joints` again and check `degreesOfFreedom`, `freeMotions` and any `diagnostic`.

Try this plan step on a copy of [Capella](../Examples/collections/hardware.md#217-capella-bearing-carrier). Substitute the ID of **Index lift** from `maccad_list_joints`. A distance uses a signed `position` in millimeters. The thin ring’s lower face rises from Z = 10 to Z = 12 mm. The screw heads stay seated.

```json
{"command":"maccad_edit_joint","arguments":{"jointID":"<Index lift>","position":2}}
```

### Drive a cam and check a spring

On [Mirzam](assembly-motion.md#drive-a-cam-follower), read the **Grip lift** ID with `maccad_list_joints`. Substitute it in these steps of a `maccad_preview_plan`. The first step lifts the sleeve to 3.6 mm. The second releases the cam and balances the spring against an axial load at the upper stop.

```json
[
  {"command":"maccad_edit_joint","arguments":{
    "jointID":"<Grip lift>",
    "cam":{"riseDegrees":120,"highDwellDegrees":60,"returnDegrees":120},
    "spring":{"rateNPerMM":5,"neutralMM":1.2},"camDegrees":60}},
  {"command":"maccad_edit_joint","arguments":{"jointID":"<Grip lift>","loadN":30}}
]
```

Check the second result for `position` 6 mm, `springForceN` −24, `springEnergyJ` 0.0576 and `stopReactionN` −6. Apply or cancel the plan. Both create and edit accept these profiles on `slider`, `cylindrical` and `pinSlot`. Set at most one of `position`, `camDegrees` or `loadN`. Use `removeCam` or `removeSpring` on edit to remove a saved profile. On the primary slide, `maccad_joint_playback` with `action: "cycle"` runs the saved profile and `status` reports the cam angle and spring readings.

### Define and edit assembly joints

Use `maccad_list_joints` to read the revision and all saved joints and geometric constraints. Each record has an `id`, name, kind and two face selectors. Moving joints also report position, limits and units. Check any `diagnostic` before reusing a saved anchor. For shaft and nut pairs, see [screw drives](#build-and-connect-a-screw-drive).

**Create a joint.** For each body, call `maccad_get_topology` with `kind: "face"`, `space: "authored"` and a planar face filter. Use the returned `items[i].selector` objects as `parent` and `child`. Use the authored faces even when a joint has already moved one body. Pass both selectors, a `name`, a `kind`, the document and its revision to `maccad_create_joint`. For the face-center joints below, the face centers coincide and their normals oppose at zero. The parent normal defines the positive axis except for planar and pin-slot travel, which follows the parent edge. MacCad saves an outer edge on each face to preserve its orientation.

| Kind | Position and limits | Default range |
| --- | --- | --- |
| `fixed` | Omit position and limits | Locked at zero |
| `hinge` | Radians | −π to π |
| `slider` | Millimeters | −10 to 10 mm |
| `cylindrical` | Axial slide in mm, independent `spin` in radians | −10 to 10 mm |
| `pinSlot` | U in mm, independent `spin` in radians | −10 to 10 mm |
| `planar` | U in mm, independent `v` in mm and `spin` in radians | −10 to 10 mm |
| `ball` | Yaw in radians, independent `pitch` and `roll` in radians | −π to π |
| [`helical`](assembly-motion.md#drive-a-helical-joint-with-mcp) | Radians and signed `leadMMPerTurn` | 0 to 2π |

**Edit a joint.** Call `maccad_edit_joint` with `jointID` and the fields to change. You can rename it, replace either face, or set `minimum`, `maximum` and `position`. Changing `kind` resets the position to zero and uses the new default range unless you supply other values. The joint keeps its ID. For moving joints, use this same ID as `motionID` for [travel checks](#check-assembly-travel).

**Set independent axes.** Both create and edit accept `axes`. For each supported axis set any of `position`, `minimum` and `maximum`. Omitted fields retain their prior values on the same kind. New axes start at zero with limits of ±π radians or ±10 mm. Read `primaryAxis`, `axes` and `axisUnits` in `maccad_list_joints` or `maccad_list_motions`. Omit `axis` to drive the primary coordinate. For a secondary coordinate pass `spin`, `v`, `pitch` or `roll` to `maccad_set_motion`, `maccad_check_travel` or the `open` action of `maccad_joint_playback`. Use radians for spin, pitch and roll, and millimeters for V. Each request holds the other coordinates fixed.

On [Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank), read the ID of **Grip lift** with `maccad_list_motions`. Call `maccad_check_travel` with the document, revision, that `motionID`, `axis: "spin"` and `target: 1.5707963267948966`. Check the reported intervals before staging the same arguments with `maccad_set_motion`. The axial position stays at 2 mm. Use `stopAtContact: true` on the motion plan to require a clear path.

For **Crank throw**, use `axis: "spin"` and `target: -0.7853981633974483` (−45°). Expect `clear` for all eight intervals. Preview the guarded move and cancel it. Repeat `maccad_check_travel` with `minimumClearanceMM: 0.01` and the joint’s `parentBodyID` as `clearanceBodyID`. Expect `belowMinimum` with **Throw shoe** and **Slotted crank** in the first sample’s `shortfalls`. The shoe touches the arm throughout the turn.

On [Lacerta](../Examples/collections/products.md#219-lacerta-optical-stage), use the ID of **Traverse slot** in this plan step to slide left 26 mm and square the saddle. Preview and review the pose before applying. [See the axis conventions](assembly-motion.md#move-independent-axes).

```json
{"command":"maccad_edit_joint","arguments":{"jointID":"<Traverse slot>","position":-13,"axes":{"spin":{"position":0}}}}
```

**Choose the zero orientation.** Call `maccad_get_joint_edges` with `document` and an authored planar `face` selector. The first item is the automatic choice. Each item supplies a persistent `reference`, the displayed `ordinal` and an authored unit `direction`. Pass the references as `parentEdge` and `childEdge` to `maccad_create_joint` or `maccad_edit_joint`. A reference must belong to the outer boundary of its own face. An omitted edge stays attached to an unchanged face. Use `"auto"` to choose again.

On [Hydrus](../Examples/collections/products.md#101-hydrus-vision-head), find **Aim camera** in `maccad_list_joints`. Read its `child` face with `maccad_get_joint_edges`. Use the reference for edge 21, pointing along +Y, in this plan step.

```json
{"command":"maccad_edit_joint","arguments":{"jointID":"<Aim camera>","childEdge":"<edge 21 reference>"}}
```

The aperture now reaches **Y = −81.1 mm**. Inspect the affected bodies before applying. After saving and reopening, `maccad_list_joints` returns the selected `childEdge` and unchanged `parentEdge`.

**Try a linked move.** Open a copy of [Lyra Transfer Arm](../Examples/collections/mechanisms.md#23-lyra-transfer-arm). In the original package, **Elbow sweep** is the third joint and **Pickup stroke** is the ninth. Confirm their names with `maccad_list_joints` first. Run these steps in one `maccad_preview_plan` using the current revision.

```json
[
  {"command":"maccad_list_joints","as":"arm","arguments":{}},
  {"command":"maccad_edit_joint","arguments":{"jointID":"$arm.joints.2.id","position":-0.6108652381980153}},
  {"command":"maccad_edit_joint","arguments":{"jointID":"$arm.joints.8.id","maximum":18,"position":18}}
]
```

The angle is −35°. The vacuum pad's center drops from 23.5 mm to 9.5 mm above the base plane. For other documents or reordered joints, select the IDs by name. When creating a joint in the same plan, its result alias resolves to the new ID.

**Remove or detach.** Call `maccad_remove_joint` with the document, revision, `jointID` and an explicit `keepPose`. Use `true` to preserve a verified pose as an editable Move / Rotate feature. Use `false` to restore the child's authored placement.

Each joint edit opens a reviewable plan. Poll `maccad_plan_status` and inspect the affected bodies. Apply or cancel the matching plan. A valid joint can still intersect other parts, so check travel separately.

### Build and connect a screw drive

Start with an empty document and pass these steps to `maccad_preview_plan` with the document ID and current revision. The example builds a right-hand trapezoidal shaft, cuts the matching internal thread in a new nut and couples them at a quarter turn.

```json
[
  {"command":"maccad_lead_screw","as":"shaft","arguments":{"family":"trapezoidal","nominalDiameter":6,"pitch":1,"starts":1,"hand":"right","length":7}},
  {"command":"maccad_matching_nut","as":"nut","arguments":{"shaftBodyID":"$shaft.bodyID","featureID":"$shaft.featureID","length":5,"radialClearance":0.05}},
  {"command":"maccad_create_screw_drive","as":"feed","arguments":{"name":"Feed","shaftBodyID":"$shaft.bodyID","nutBodyID":"$nut.bodyID","angle":1.5707963267948966}},
  {"command":"maccad_list_screw_drives","arguments":{}}
]
```

Poll `maccad_plan_status`. The nut starts at a neutral position of 1 mm. A quarter turn on this right-hand thread moves it toward the shaft origin, so the final `nutPositionMM` should be **0.75 mm**. Apply or cancel the plan after review. One Undo removes the entire applied plan.

- **Model the hardware.** Dimensions are millimeters. Choose `trapezoidal` or `acme`, one to four starts and `left` or `right` hand. Use `componentID` to place the shaft in a named component. Create the nut from the original shaft output before adding Move / Rotate features. It inherits the shaft's component and thread profile.
- **Discover pairs.** Call `maccad_list_screw_drives` with the document ID. Each entry in `availablePairs` gives two compatible body IDs, the thread hand, pitch, lead, neutral nut position, maximum travel and angle limits. Use those IDs together. A pair already controlled by another relationship is unavailable. The `drives` array includes saved definitions and any diagnostics.
- **Connect or edit.** Use `maccad_create_screw_drive` with both body IDs and a name. The optional `angle` is absolute in radians and defaults to zero. To rename or turn a saved drive, pass its `id` as `driveID` to `maccad_edit_screw_drive`. To change hardware, list pairs with that `driveID` and pass both replacement IDs together. The drive keeps its ID. Use it as `motionID` for [travel checks](#check-assembly-travel).
- **Remove or detach.** Use `maccad_remove_screw_drive` with `driveID` and an explicit `keepPose`. Choose `false` to restore the authored positions or `true` to preserve the verified poses as two editable Move / Rotate features. The latter returns `shaftMoveID` and `nutMoveID`.

Each edit is also available individually with `document` and `revision` and opens a reviewable plan. To compare opposite thread hands, open a copy of [Gemini Twin Screws](../Examples/collections/mechanisms.md#24-gemini-twin-screws). Set **Left feed** and **Right feed** to `angle: 9.42477796076938` (540°) in one plan. Check the proposed nut positions of 28 mm and 4 mm before applying.

### Set configuration rules

On [Mirzam](../Examples/collections/mechanisms.md#224-mirzam-slotted-crank), call `maccad_list_configurations` for the revision, existing `rules` and stable parameter IDs in the overrides. Use `maccad_set_configuration_rules` to preview replacing the entire list. These are the two rules in the example.

~~~json
{
  "document": "<window handle>",
  "revision": 12,
  "rules": [
    {"left": "<long_grip ID>", "relation": "excludes", "right": "<shallow_case ID>"},
    {"left": "<grip_height ID>", "relation": "lessThan", "right": "<headroom ID>"}
  ]
}
~~~

Substitute the current revision and IDs. The plan step reports `incompatible` rows before Apply. An unchanged rules list has no edit to stage. To try a change, keep only the second rule. Use `maccad_cancel_plan` to discard the preview or `maccad_apply_plan` to save the list. An empty array clears all rules. The other relations are `requires` and `atMost`. See [option checks](solid-modeling.md#check-product-options) for units and flag values.

Run `maccad_compare_configurations` after editing a variant. A rule failure returns a row diagnostic and blocks `maccad_preview_configuration` and exports containing that row.

### Compare and switch product configurations

Open a copy of [25 Atlas Radial Cooler](../Examples/collections/cooling.md#25-atlas-radial-cooler). Call `maccad_list_configurations` with `document` to read the current `revision`, saved IDs and parameter overrides.

1. Call `maccad_compare_configurations` with `document`, `revision` and `configurationIDs` in Tower, Low profile order. Each of the one to eight distinct IDs gets a row with either assembled bodies or a `diagnostic`. The live model stays unchanged.
2. Expect 36 bodies for Tower and 20 for Low profile. Compare the blue **Cooling fin** by ID. Its `sizeMM` along Z drops from 36 to 12. The flange stays 116 mm across. Each body also reports `minimumMM`, `maximumMM`, `solidCount` and `volumeMM3`.
3. Call `maccad_preview_configuration` with `document`, `revision` and the Low profile ID as `configurationID`. This rebuilds the selected variant. Check `maccad_plan_status` for a ready preview, then pass `document` and `planId` to `maccad_apply_plan` or `maccad_cancel_plan`. Apply accepts the previewed solids in one undoable edit.

To try a third size, send these steps to `maccad_preview_plan` with the latest revision. The example captures the current unlocked formulas, edits the new variant and previews it in one plan. The two original configurations stay available.

```json
[
  {"command":"maccad_capture_configuration","as":"medium","arguments":{"name":"Medium"}},
  {"command":"maccad_edit_configuration","arguments":{"configurationID":"$medium","overrides":[
    {"parameterID":"$medium.overrides.0.parameterID","formula":{"text":"24 mm","lengthUnit":"mm"}},
    {"parameterID":"$medium.overrides.1.parameterID","formula":{"text":"24","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_preview_configuration","arguments":{"configurationID":"$medium"}}
]
```

The proposed cooler has 24 fins, each 24 mm tall. The indices above follow Atlas's parameter order. In another document, match `parameterName` to `parameterID` before editing. Omitted overrides keep their formulas. A name-only edit renames the variant.

To replace a saved set with all current unlocked formulas, pass its `configurationID` and a `name` to `maccad_capture_configuration`. To delete a saved set while keeping the current geometry, use `maccad_remove_configuration` with its ID. Like edits, these calls require `document` and `revision` and return a plan for review. Saving formulas can succeed even when a solid cannot rebuild. Compare before switching to catch errors.

### Export configuration archives

Both exports rebuild saved configurations without applying them. Include `document`, the current `revision` and an absolute `.zip` destination in `path`. Existing files require `overwrite: true`. The native export shows progress and supports Cancel. A failed rebuild, canceled export or changed document stops publication.

On a copy of [Atlas](../Examples/collections/cooling.md#25-atlas-radial-cooler), start with Tower active and use the IDs from the comparison above.

1. Call `maccad_export_configuration_stl_archive` with `configurationIDs` in Tower, Low profile order. The response gives `stlCount: 56`. The ZIP manifest lists 36 meshes for Tower and 20 for Low profile, including any hidden parts in their assembly positions.
2. Call `maccad_export_configuration_fabrication_package` with the Low profile `configurationID`, the **Mounting flange** body ID from that row as `drawingBodyID` and a different path. For a single solid, omit `drawingBodyID` to draw it automatically.
3. Extract the [fabrication package](solid-modeling.md#export-one-configuration-for-fabrication) and open `project.maccad`. The exported cooler has 16 fins and 20 solids. The original still has 32 fins and 36 solids. Check the flange section in `drawing.svg` and match the IDs in `manifest.json` with the STEP, STL and CSV entries.

### Run a motor and export a movie

Use `mode:"cinematicCutaway"` on `maccad_export_animation` for a motor-driven section with a camera arc, shifting focus and moving reflections. Add `ghostBodyIDs` with distinct visible body IDs to temporarily render covers as glass in any movie except removal. For a verified installation, use [a removal movie](#make-an-assembly-or-removal-movie) with `sequence:"install"`.

Open a disposable copy of [Monarch Change Gear Train](../Examples/collections/lathe.md#205-monarch-change-gear-train) with `maccad_open_document`. Use its ID for `document` in each call.

1. Call `maccad_motor` with `action: "status"`. The saved drive makes two turns at 20 RPM. The three `stages` have ratios 1, −⅔ and ½ turns per input turn.
2. Use `action: "show", fraction: 0.125`. The wheels rotate +90°, −60° and +45°. Use `play`, `pause` and `close` to return to the starting pose. Previewing leaves the revision unchanged.
3. Copy the returned `drive` object and change `rpm` to 40. Send it with `action: "resolve"` to verify a three-second duration. Send the same object with `action: "save"` and the current `revision`. Retain the new revision. Use `maccad_save_document` to persist the change.
4. Use `action: "check", samples: 9`. Inspect each entry in `checks` for `complete`, `issueCount` and `overlaps`. The check stops at the first overlap or incomplete result. It samples discrete positions, so it can miss contacts between them.
5. With the preview closed, call `maccad_export_animation` using the current revision and an absolute output path. Replace the sample ID, revision and path below. Three seconds at 24 fps produces 72 frames.

```json
{"document":"DOCUMENT_ID","revision":42,"mode":"motor","path":"/Users/me/Movies/gears.mp4","fps":24}
```

For a new study, supply `drive` with signed `rpm` (magnitude 0.1–3000), positive `turns` (0.001–1000) and up to 100 ordered `stages`. Each stage needs a `body` ID, `axis` (`x`, `y`, `z`) and `kind`. Start with `motor`. Later stages specify an earlier rotary body as `driver` and use `gear`, `belt`, `crossedBelt`, `rack`, `feed` or [`orbit`](#turn-the-saros-crank). A feed requires `feedMM` per driver turn. Supply `diameterMM` for non-gear wheels when the link needs pitch. Optional fields include `followers` (additional body IDs), `reverse` and a world-space rotary `pivot` in mm. Use `remove` with the current revision to delete the study.

Choose `cinematic` for a Studio orbit with a moving softbox and focus pull. Choose `cutaway` to sweep a section through the assembled solids while a saved motor runs. Start from above for a horizontal cut or look straight at a side for a vertical cut. Each frame rebuilds the section caps, so try a short preview at 12 fps first. Other movie modes include `motor`, `turntable` and `exploded`. The last requires a saved exploded layout. Optional `seconds` (0.25–60) overrides playback time for this export only. Use 12, 24 or 30 for `fps`. Existing files require explicit `overwrite: true`. [See the native results](assembly-motion.md#export-a-movie).

### Synchronize independent tracks

For an oscillating balance wheel, append this stage after the motor in the `drive.stages` array sent to `maccad_motor`. Replace the body ID with a free wheel and set the world-space pivot. Use `resolve` to validate the drive, then `save` with the current revision.

```json
{
  "body": "BALANCE_BODY_ID",
  "kind": "rotateTrack",
  "axis": "z",
  "pivot": [0, 0, 0],
  "track": {
    "cycles": 2,
    "curve": "smooth",
    "keys": [
      {"fraction": 0, "value": 0},
      {"fraction": 0.5, "value": 60},
      {"fraction": 1, "value": 0}
    ]
  }
}
```

Use `show` with `fraction` 0.25 for the first swing. The stage reports `value` 60 in `degrees`. At 0.5 the wheel returns to zero while the motor is halfway through its study. Use `slideTrack` for a linear offset in mm and omit `pivot`. Neither track takes a `driver`. Both support `followers` and `reverse`.

Use 2–128 keys with strictly increasing fractions from 0 to 1. Start at zero offset. Choose `linear` for constant velocity between keys or `smooth` to ease into each position. Choose 1–1,000 cycles. Repeated cycles must end at the starting pose, including whole turns. [Try the same sequence in Motor Drive](assembly-motion.md#synchronize-independent-tracks).

### Turn the Saros crank

Open a disposable copy of [Saros](../Examples/collections/clocks.md#214-saros-orrery). From the starting pose, send this to `maccad_motor` with the open document ID.

```json
{"document":"DOCUMENT_ID","action":"turn","angleDegrees":-120}
```

The input turns clockwise about +Z. The response reports `fraction` 0.25 and `durationSeconds` 8. The lunar stage’s `currentPivot` is approximately [−30.41, −99.46, 0] mm, a quarter orbit from its original `pivot`. Its `spinRadians` is approximately 21.002. A turn is relative to the current preview, pauses playback and stops at either limit. Send +120 to rewind or use `action: "show", fraction: 0.25` for an absolute position. Finish with `action: "close"`.

For a compound shaft, put the pinions in the stage’s `followers` and use each native gear ID as the `driver` of its own branch. For a moving pivot, add a final `orbit` stage with a parallel axis and a fixed-axis driver. Supply `spinTurns` from 0 to 100000, measured relative to the fixed model per carrier turn. Zero holds orientation. One turns with the carrier. The stage’s `reverse` flag reverses spin while the pivot continues to follow its carrier.

### Preview a joint interactively

Open a copy of [Saros Crank](../Examples/collections/clocks.md#215-saros-crank). Use `maccad_list_motions` to read the model revision and the ID of **Crank swing**.

1. Call `maccad_joint_playback` with the `document`, `revision`, `motionID` and `action` set to `open`. Keep the returned `sessionID`.
2. Send the same document and revision with the session ID and `action` set to `show`. A `target` of 1.5707963267948966 radians turns the crank 90°. Sliders use millimeters.
3. Read `status` until `checking` is false. Check `complete`, `overlaps` and any `issue`. The live position and moving body IDs describe the preview. The model revision stays unchanged.
4. Use `cycle` with `speed` set to 0.25, 0.5, 1 or 2. Use `pause` to check the stopped pose. During playback there is no collision report for the swept path.
5. Record the desired position and send `close` to restore the model. To keep the change, [check travel](#check-assembly-travel) and preview that position with `maccad_set_motion`, then apply its plan.

### Enforce contact stops

Open `maccad_joint_playback` with `stopAtContact` set to `true`. Request a target with `show`. Poll `status` until `checking` is false, then read the actual `position`. During the first sweep in each direction, `checkingPath` is true and the preview remains at its previous pose. A blocked motion reports `stoppedBy` as `observedOverlap` or `unresolved`. For an observed overlap, inspect `limitingBodyIDs` and, when available, `gapAtStopMM` at the retained pose. Cycling also pauses at either boundary.

Close the session before committing. Pass `stopAtContact: true` to `maccad_set_motion` to require verified travel to the **exact** target. The plan fails if the path crosses an overlap or an unresolved interval. Inspect the result before calling `maccad_apply_plan`.

### Check assembly travel

Call `maccad_list_motions` with the document ID. Choose a saved moving joint or screw drive by name and keep its `motionID` and the returned `revision`. Each entry reports the current `position`, `unit` and connected body IDs. Check for a `diagnostic` before using the `minimum` and `maximum` limits. For a resolved screw drive, `leadMM` is the travel per turn and `nutPositionMM` is measured from the shaft origin. Fixed joints have no travel and are omitted.

Call `maccad_check_travel` with `document`, `revision`, `motionID` (the saved joint or drive ID) and `target` (an absolute position using the primary `unit` or the selected secondary axis’s `axisUnits` from `maccad_list_motions`). The check starts at the saved pose by default. Supply an absolute `start` to check a fixed range. Set `unit` to `mm` or `rad` to reject a mismatch. For a proposed design, add the ready `planId` or `studyID` and `index` with an optional `cornerIndex`. The check leaves the assembly unchanged. Adaptive sampling is enabled by default. Set `adaptive: false` for the five-position check.

Optionally set `minimumClearanceMM` to a nonnegative distance, including when the target is an angle. Zero (the default) permits contact. Positive values flag contact and gaps below the threshold for pairs involving a moving body. In [Ara](../Examples/collections/inspection.md#61-ara-clearance-tower), use `target: 106` and `minimumClearanceMM: 1`. Expect `belowMinimum` near 40.084 mm, with `firstSampledOverlap` null.

Pass an active `clearanceBodyID` with a positive minimum to restrict the gap test to pairs involving that body and at least one moving part. Every moving pair still participates in volume checks. The result echoes the ID or null for all pairs. For the same Ara stroke, use the **Plinth** ID from `maccad_get_model` to verify a 1 mm gap from the base alone.

Check `travelStatus` before accepting motion.

| Status | Meaning |
| --- | --- |
| `clear` | Adaptive verified every interval against the requested gap, or against positive volume overlap at zero. |
| `belowMinimum` | A sampled gap fell short. Inspect `shortfalls` for both body IDs and `distanceMM`. An observed overlap takes precedence. |
| `observedOverlap` | A pose had positive shared volume. Check `firstSampledOverlap` and the body pair. |
| `unresolved` | No violation was observed, but the check could not rule one out throughout travel. Try a shorter range. |
| `sampledOnly` | Quick tested five positions. Check the samples for overlaps and shortfalls. The intervals remain unchecked. |

Read `samples` in travel order. Each sample includes a position, `overlaps` with volumes in mm³, `shortfalls` with gaps in mm and any issues that prevented verification. `firstSampledViolation` includes both kinds of failure and is null if neither occurred. `firstSampledOverlap` gives the first position where overlap was observed, or null. `samplesComplete` describes verification of the sampled positions only.

For a slider, Adaptive can check a continuous extrusion along the travel axis against a fixed obstacle. In [Tucana](../Examples/collections/machine-tools.md#65-tucana-linear-stage) use `target: 106` and `minimumClearanceMM: 0.1`. Expect five poses and four verified intervals. At 0.11 mm, expect a shortfall at 6 mm. Quick checks the same five starting poses without verifying the intervals.

For a full turn of [Circinus](../Examples/collections/clocks.md#66-circinus-rotary-dial), set `target` to the maximum from `maccad_list_motions` and `clearanceBodyID` to the Bezel ID. A 0.19 mm threshold clears the turn. A 0.21 mm threshold fails at zero. Both use millimeters for the gap and radians for the returned joint positions.

On [Horologium](../Examples/collections/mechanisms.md#71-horologium-pin-indexer), pass the **Stop pin** body ID as `clearanceBodyID` and the maximum position of **Index wheel** as `target`. Run `maccad_check_travel` with `minimumClearanceMM` of 0.24 and then 0.26. The second check returns `belowMinimum` with no overlap. Inspect the sample at 0.65222954 radians (37.37°) for the 0.25 mm gap. The first sampled violation occurs earlier.

In [Sextans](../Examples/collections/inspection.md#83-sextans-limit-gauge), use **Ground stop** as the clearance target. At a full turn, 0.12 mm clears and 0.13 mm reports `belowMinimum`. Find the sample at 2.15321270 radians (123.37°). Use `maccad_set_motion` and apply the preview at that position. Measure **Orbit pin** to **Ground stop** for a gap of 0.125 mm.

In the [drilled Sextans](../Examples/collections/inspection.md#84-sextans-drilled-bezel), use **Plinth** for `clearanceBodyID` in `maccad_check_travel`. At a full turn, `minimumClearanceMM` of 0.24 clears the perforated ring and 0.26 reports a shortfall. Switch the target to **Ground stop** and check 0.12 mm. The closest stop pose is at 112.37° on this version.

For a tube moving sideways, open [Umbra](../Examples/collections/inspection.md#122-umbra-bore-gauge). Call `maccad_check_travel` for **Scan** with `target: 62`, `clearanceBodyID` set to the ID of **Hollow probe** and `minimumClearanceMM: 0.2`. The four intervals should all read `clear`. With a 0.21 mm requirement, expect `belowMinimum` at 30 mm without any overlap.

On the same stroke, select **Outboard probe** instead. At `minimumClearanceMM: 0.13`, `adaptive: false` yields five samples with no shortfalls. With Adaptive enabled, expect `belowMinimum` and a first sampled violation around 41.718 mm. The sample at 42.37 mm contains a 0.125 mm gap. Run again with that minimum to confirm `clear`.

For [Acrux](../Examples/collections/inspection.md#128-acrux-incline-gauge), use **Climb**, `target: 74` and the **Reference bush** ID as `clearanceBodyID`. With `minimumClearanceMM: 0.13`, the five Quick poses miss the shortfall. Adaptive returns `belowMinimum`. Look for the 0.125 mm reading at position 42.37. Repeat at `minimumClearanceMM: 0.125` to verify `clear`. Use `maccad_set_motion` at 42.37 and `maccad_measure` with `kind: "clearance"` on **Travelling sleeve** and **Reference bush** to see both rim points.

For a polygon slide, open [Aludra](../Examples/collections/machine-tools.md#114-aludra-precision-slide). Call `maccad_check_travel` for **Traverse** with `target: 125`, the **Datum rail** ID as `clearanceBodyID` and `minimumClearanceMM: 0.125`. Expect `clear` across four intervals. At `0.13` expect `belowMinimum` at 25 mm and no sampled overlap. Use `maccad_measure` with `kind: "clearance"` between **Hex shoe** and **Datum rail** to check the gap at either end.

To check a tapered shoe, use `maccad_edit_feature` to replace **Hex shoe** with a copy of its feature record with `parameters.draftAngle` set to `0.2792526803190927` (16° in radians). Repeat the travel checks at the new revision. The top narrows while the base still sets the same 0.125 mm gap.

For a sideways pass, open [Centauri](../Examples/collections/inspection.md#100-centauri-comparator). Call `maccad_check_travel` for **Scan** with `target: 132`, `minimumClearanceMM: 0.21` and the **Gauge shoe** body ID as `clearanceBodyID`. Quick (`adaptive: false`) returns `sampledOnly`. Adaptive returns `belowMinimum` and includes a sample at 62.37 mm. Setting the minimum to 0.19 mm returns `clear`.

In [Pyxis](../Examples/collections/inspection.md#91-pyxis-corner-gauge), use **Radius stop** as the `clearanceBodyID` and turn **Index wheel** through 2π radians with `maccad_check_travel`. The 0.12 mm check includes an extra sample at 1.716880385 radians (98.37°). Apply that pose via `maccad_set_motion` and measure the gap from **Orbit pin** to **Radius stop**. The first shortfall with a 0.13 mm minimum occurs just before the closest approach.

For an internal gap, try [Antlia](../Examples/collections/hardware.md#80-antlia-offset-race) with the **Offset race** ID as `clearanceBodyID` and **Index wheel** at its maximum. With `minimumClearanceMM` of 0.24 the full turn clears. At 0.26 the result is `belowMinimum`. Inspect the additional pose at 2.57209172 radians (147.37°). Use `maccad_measure` between **Orbit pin** and **Offset race** at that position to read the 0.25 mm gap.

Adaptive returns one entry per consecutive pair of samples in `intervals`, with `from`, `to` and `status`. A status of `observedOverlap` means at least one endpoint had an overlap. Other intervals can still be unresolved. Quick sets `sampledOnly` to true and returns an empty interval list. See [assembly motion](solid-modeling.md#connect-bodies-and-check-motion) for the assumptions behind interval verification.

### Preview and save an assembly position

1. Open a copy of [18 Meridian Screw Lift](../Examples/collections/mechanisms.md#try-the-meridian-screw-lift). Find its screw drive with `maccad_list_motions`. The saved angle is −2π radians. Use `target: 0` for one full turn and confirm it falls within the listed limits. The nut should move from 30 mm to 20 mm along the shaft.
2. Call `maccad_check_travel` with that absolute target. Review the [travel status](#check-assembly-travel) before proceeding. Position previews validate the mechanism’s limits and leave collision checking to this separate tool.
3. Pass the same `document`, `revision`, `motionID` and `target` to `maccad_set_motion`. Poll `maccad_plan_status` until ready. Compare the proposed pose with the current pose in MacCad. The step reports `previousPosition`, `position`, `unit`, the affected `bodies` including followers, and the screw’s proposed `nutPositionMM`.
4. Use `maccad_cancel_plan` to discard the move or `maccad_apply_plan` with the matching `planId` to accept it. Call `maccad_save_document` to persist the new position. Reopen the copy and verify it with `maccad_list_motions`.

For linked movements, put several `maccad_set_motion` steps in one `maccad_preview_plan`. A later `maccad_list_motions` step sees the staged positions. A separate call still reads the committed pose until Apply. One Undo restores all the previous positions together.

### Read a hole table

On [example 16](../Examples/collections/start.md#trace-the-bolt-circle-on-example-16), read the saved layout for the housing. Add this field to that layout and pass it as `settings` to `maccad_shop_drawing` with `document`, `body` and `action: "holeTable"`.

```json
{"holeTable":{"view":"top","datum":"center","order":"tag"}}
```

Check for 14 rows. H01 has `xMM:44`, `yMM:0`, `entryMM:12`, `cut.diameterMM:6.6` and `cut.counterboreDepthMM:5`. Rows without `cut` report only a verified opening. To measure from H01, set `datum` to `hole` and copy that row’s complete `center` into `reference`. H05 should now read X −88 mm. Remove `reference` when changing back to `center`.

- Choose `top`, `front` or `right` for the view. Other origins are `lowerLeft` (default), `lowerRight`, `upperLeft` and `upperRight`.
- Use `tag`, `xThenY`, `yThenX` or `diameter` for row order. Preserve the returned `settings.holeTable.anchors` array, including slots for `reservedTags`. Removing the array renumbers the map.
- Send the returned complete `settings` with `action: "saveLayout"` and the current `revision`. Save the document. After a parameter edit, repeat `holeTable` without settings to read updated rows and save the layout again to pin any new tags.
- Use `action: "export"` with an absolute `.csv` path for the table alone, or `.pdf` for the [drawing and tagged maps](shop-drawings.md#locate-holes-from-one-origin). CSV lengths are always in mm. Set `overwrite:true` only to replace a file intentionally.

### Compare hole readings

Use `maccad_shop_drawing` with `document`, `revision`, `body` and the same hole table settings for both calls.

1. Send `action: "inspectionTemplate"`. Read `templateCSV` or supply an absolute `.csv` output `path`. Use the returned settings on the next call. If you save the layout first, generate the template after saving so its revision matches.
2. Keep each tag and the nominal fields. Fill columns E–J with measured X and Y, measured entry diameter, diametrical position limit and absolute minimum and maximum entry diameters. Use mm. Leave unknown measurements or limits blank. See the [practice data and report](shop-drawings.md#check-a-first-article-against-the-hole-table).
3. Send `action: "inspectHoles"` and the complete CSV **text** as `readingsCSV` (UTF-8, up to 4 MB). Add an absolute `.pdf` output `path` for the report. Use `overwrite: true` to replace an existing output.

For [rotated fixture readings](shop-drawings.md#align-a-rotated-fixture), pass both `fixtureOrigin: "H01"` and `fixtureDirection: "H02"` with `inspectHoles`. Read `alignment.rotationDegrees`, `translationXMM` and `translationYMM` for the counterclockwise rotation followed by translation. Check `measuredSpacingMM` against `nominalSpacingMM`. The signed `spacingErrorMM` is measured minus nominal. Rows keep raw `measuredXMM` and `measuredYMM` alongside `alignedXMM` and `alignedYMM`. Both `reference` rows have pending positions and no position error. Entry size failures still count.

The result groups tag outcomes into `within`, `outside` and `pending` counts. Inspect each row’s `positionErrorMM`, `position` and `entry` separately. A row can have one outside reading and one pending check. Position error is twice the Euclidean distance in the projected plane. Duplicate or missing tags, stale revisions, changed nominal values and incompatible origins stop the comparison.

### Read ordinate dimensions

In the same `maccad_shop_drawing` request, set `settings.holeTable.ordinates` to `x`, `y` or `both`. Omit it to keep just the tagged maps.

```json
{"holeTable":{"view":"top","datum":"center","order":"tag","ordinates":"both"}}
```

With `action: "holeTable"`, read `ordinateSheets` in PDF order. Each axis lists signed `valueMM` coordinates and the `tags` at that position. A zero can have an empty list when no center lies on that datum axis. The Spindle Cartridge housing produces nine X and seven Y positions. The outer X coordinate changes from 44 to 45 mm when `mounting_pcd` grows to 90 mm. The CSV still contains one row per hole.

Use the returned complete `settings` with `saveLayout` or export a [dimensioned PDF](shop-drawings.md#dimension-aligned-holes-from-a-datum). SVG and DXF contain the main sheet only.

### Export a shop drawing

Call `maccad_shop_drawing` with `action: "export"`, the active solid's ID as `body`, and an absolute `path` ending in `.pdf`, `.svg`, or `.dxf`. Omit `settings` to use the saved drawing layout, or pass a complete layout with the same `bodyId`. Set `useCurrentSection: true` on `show`, `saveLayout`, or `export` to copy the current viewport section onto the drawing. The section must be aligned to a world axis and pass inside the body’s bounds. All three formats use the current verified sheet. The tool returns the destination and model revision. Set `overwrite: true` to replace an existing file. See the [shop drawing guide](shop-drawings.md) for format details.

For a [turning schedule](shop-drawings.md#draw-a-turning-schedule), call `maccad_shop_drawing` with `action: "turningSchedule"`, `body` and a saved layout or complete `settings` containing `bodyId`, `sectionFraction: 0.5` and `turningAxis: "x"`, `"y"` or `"z"`. The response includes `datumMM` and ordered `stations` with world `coordinateMM`, `fromDatumMM` and `rims`. Each rim gives its `diameterMM` and a `reference` when unique.

To specify an upper deviation of 0.01 mm and a lower deviation of 0.02 mm, set `settings.turningTolerances` to `{"<rim reference>":{"upper":0.01,"lower":0.02}}`. Substitute the actual reference for the placeholder. Call `turningSchedule` with that layout to read `minimumMM` and `maximumMM`. Use `saveLayout` with the current revision to keep the limits, then `export` to include all station sheets in a PDF. SVG and DXF export sheet 1.

For [dimensioned shaft profiles](shop-drawings.md#dimension-a-shaft-and-mark-its-inspection-requirements), set `settings.shaftDimensions` to `true` to include all stations. With it off, only rims with geometric callouts or finishes add profile sheets. In the existing X-axis layout for Monarch Stepped Shaft, add these fields using the actual S10 rim references from `turningSchedule`.

```json
{
  "shaftDimensions": true,
  "rimCallouts": {
    "<40 mm rim reference>": {"datum":"A", "control":"circularity", "toleranceMM":0.01, "raMicrometers":0.8},
    "<34 mm rim reference>": {"control":"circularRunout", "toleranceMM":0.02, "relativeTo":"A", "raMicrometers":1.6}
  }
}
```

Each referenced rim returns its settings as `callout` in `turningSchedule`. Use unique uppercase datum letters, a positive `toleranceMM` with either control and a reference only for `circularRunout`.

Use the read-only `maccad_shaft_fit` without a document to [compare shaft and bore limits](shop-drawings.md#check-a-shaft-and-bore-fit). Supply **signed** deviations in millimeters. Omitted deviations default to zero. When copying a rim from `turningSchedule`, negate its positive lower magnitude.

```json
{
  "shaft": {"diameterMM": 40, "lowerMM": -0.02, "upperMM": 0.01},
  "bore": {"diameterMM": 40, "lowerMM": 0, "upperMM": 0.025}
}
```

This returns `fit` of `transition`, `minimumClearanceMM` of −0.01 and `maximumClearanceMM` of +0.045, plus the two diameter ranges. Negative clearance indicates interference. Other fit values are `clearance`, `interference` and `lineToLine`.

For the [standard fits and stack exercise](shop-drawings.md#try-a-standard-fit-or-a-tolerance-stack), use either of these read-only tools without a document.

- `maccad_iso_fit` accepts `{"diameterMM":40,"pair":"H7/g6"}` and returns the same fit fields as `maccad_shaft_fit`. Supported pairs are `H7/g6`, `H7/h6`, `H7/k6`, `H7/p6` through 120 mm.
- `maccad_tolerance_stack` takes 2–32 `terms` with signed deviations in mm. A missing deviation defaults to zero. The following check returns `nominalMM` of 0.10 and a range from `minimumMM` 0.04 to `maximumMM` 0.14.

```json
{
  "terms": [
    {"direction":"add","nominalMM":50,"lowerMM":-0.05,"upperMM":0.02},
    {"direction":"subtract","nominalMM":30,"upperMM":0.01},
    {"direction":"subtract","nominalMM":19.9,"lowerMM":-0.02}
  ]
}
```

## Develop rolled stock

With the spatial catalog, use `maccad_sketch_3d` to place stations at `[0,0,0]` and `[0,0,180]`. Give `maccad_rolled_sheet` the open document, revision and these fields, replacing `AXIS` with the sketch feature ID.

```json
{
  "source":"AXIS",
  "name":"Expansion liner",
  "preview":true,
  "sheet":{"from":1,"to":2,"startDiameter":240,"endDiameter":88,
           "thickness":2,"kFactor":0.45,"sweepDegrees":275,"seamDegrees":0}
}
```

Inspect `development.slantMM`, `startLengthMM`, `endLengthMM` and `sectorDegrees`. Repeat without preview to commit. To link sweep to an existing angle parameter, add `"formulas":{"sweepDegrees":"skin_sweep"}` at the top level. The same map accepts diameters, thickness, K-factor and seam angle. On replacement, include `featureID`, `source` and the full sheet. Omit formulas to keep them or pass an empty object to remove them.

On a copy of [Volta](solid-modeling.md#develop-a-rolled-cylinder-or-cone), look up **Expansion liner**. Call the tool with its `featureID`, document and revision. Supply an absolute `path` ending in `.dxf` or `.pdf` to export. Change `skin_sweep` to **360 deg** with `maccad_edit_parameter`, apply and export again at the new revision. The large arc increases to **759.192 mm**. [Replay the native checks](../Scripts/verify-volta.py).

## Sheet metal and flat DXF

Call `maccad_sheet_metal` with the document and revision plus the following fields for a channel. Lengths are in millimeters. Runs are the straight portions between bend tangencies. Negative angles reverse the bend.

```json
{"width":60,"thickness":1.5,"insideRadius":2,"kFactor":0.42,"runs":[20,50,20],"bendDegrees":[90,90],"flat":false}
```

Each dimension accepts a number or a formula string. Runs and angles may mix both. With length parameter `span` and angle parameter `turn`, try the following stepped bracket in a document or a plan.

```json
{"width":"2 * span","thickness":2,"insideRadius":3,"kFactor":0.4,"runs":[10,"span","span / 2"],"bendDegrees":["turn","-turn"]}
```

Changing `span` from 30 to 40 mm and `turn` from 60° to 90° produces an **81.938 × 80 mm** blank. Export again after editing to get the new bend locations. The [Phoenix example](../Examples/collections/cooling.md#47-phoenix-folded-heat-sink) uses formulas for all 16 bends.

Use `preview: true` to check the shape, `flatLength`, `width`, `allowances` and `bendCenters` before applying. Set `flat` to true for a developed blank. To change a saved form, [preview a sheet edit](#edit-a-saved-sheet) with `flat` set to the desired state.

For a full-scale blank, pass the returned `feature.id` as `featureID` to `maccad_export_flat_dxf` with the document, current revision and absolute `.dxf` path. Set `includeBends` to true to add centerlines on separate BEND_UP and BEND_DOWN layers. The default is a CUT outline only. Export uses the sheet feature before any later machining. See [Sheet Metal](solid-modeling.md#fold-and-unfold-sheet-metal).

### Nest and export sheet blanks

Open the original [Grus tray](../Examples/collections/products.md#221-grus-instrument-tray). Call `maccad_nest_sheet` with the document, current `revision`, sheet metal `featureID` and these arguments in millimeters.

```json
{
  "stockWidthMM": 600, "stockHeightMM": 350,
  "marginMM": 10, "gapMM": 4, "allowRotation": true
}
```

Expect `quantity` 7, `blankAreaMM2` about 18100.44 and `utilizationPercent` about 60.33. Omit `allowRotation` to keep every blank aligned and fit six. Omit `quantity` to fill up to the returned `limit` of 64, or request an exact count from 1 to 64. An oversized batch fails without exporting a partial layout.

Each entry in `placements` gives its `number`, lower-left envelope corner `originMM` and envelope dimensions `sizeMM`. To place a point from the flat DXF, rotate it about the blank origin by `rotationDegrees` (0 or 90 counterclockwise), then add `translationMM`. Coordinates start at the lower-left corner of the stock.

Call `maccad_export_nested_dxf` with the same arguments and an absolute `.dxf` file `path`. Set `includeBends` to true for bend layers alongside CUT. Both `includeBends` and `overwrite` default to false. The tools use the saved sheet feature before later machining and leave the document unchanged. See [Nest blanks on stock](solid-modeling.md#nest-blanks-on-stock) for layout limits and layer names.

### Automate edge flanges

Create a simplified [Grus tray](solid-modeling.md#fold-an-instrument-tray) with `maccad_sheet_metal`. Add the current document and revision to these arguments. Each selected edge defaults to a 90° upward bend. Use a single tangent run and no strip bends. Supply numbers or formulas for each wall dimension. Wall hole locations and diameters take numbers in millimeters.

```json
{
  "width": 76, "runs": [128], "bendDegrees": [],
  "thickness": 1.6, "insideRadius": 2, "kFactor": 0.42,
  "flanges": [
    {"edge":"front","height":18,"relief":1.6,"holes":[{"along":22,"rise":9,"diameter":9}]},
    {"edge":"right","height":21,"relief":1.6},
    {"edge":"back","height":26,"relief":1.6},
    {"edge":"left","height":21,"relief":1.6}
  ]
}
```

Read `maccad_get_sheet_metal` with the returned `feature.id` as `featureID`. The base width is `width`. The developed size is `flatLength` × `blankWidth`. Each `flangeLayout` row carries the stable edge ID, bend centerline endpoints, allowance and hole centers measured from the lower left of the blank. The strip arrays describe parallel strip bends only.

Pass `featureID`, the current revision, `thickness: 2` and `flat: true` to `maccad_edit_sheet_metal`. Review the plan and apply it with `maccad_apply_plan`. Expect **178.922 × 128.922 mm** with all four edge IDs preserved. To change one wall, pass `flangeEdits` with an `edge` and the fields to change. Sending the whole `flanges` array replaces all walls and their bindings. Omission preserves the set and `[]` clears it.

For [Sonora](solid-modeling.md#angle-a-partial-flange), use `maccad_edit_parameter` to set `fold` to `80 deg`. Apply the plan. The front angle expression `-fold` now evaluates to −80°. Send `flat:true` to `maccad_edit_sheet_metal`, apply the plan and reread the feature. Expect `blankWidth` near 154.383 mm and `flatLength` near 236.394 mm. Send `flat:false` in a second edit to refold the part.

To drive just the front relief, pass `"flangeEdits":[{"edge":"front","endRelief":"panel_height / 2"}]` in another edit. After applying, set `panel_height` to **26 mm**. The front relief becomes 13 mm. Both sides and the front change height, and the rear stays 20 mm. Use `useStartRelief:true`, `useDefaultRadius:true` or `useDefaultKFactor:true` on an edge to remove the corresponding override. Omitted fields retain their bindings. To replace only a wall’s openings, include its complete numeric `holes` array in the edit.

The signed `degrees` field accepts 1 through 179 in magnitude. Positive bends go up. Optional `endRelief` defaults to the starting `relief`. Optional `insideRadius` and `kFactor` follow the sheet when omitted. `height` and each hole’s `rise` run along the straight leg. Read effective values in `flangeLayout`. The bend CSV separates direction from the angle magnitude and lists both end reliefs. Sonora has two BEND_DOWN lines and two BEND_UP lines.

For a [partially unfolded shape](solid-modeling.md#unfold-selected-bends), use `flat:false` with `unfoldedEdges:["front"]` on Sonora or `unfoldedBends:[1]` on a strip. Bend numbers start at 1. Each list replaces the current selection. An empty list refolds everything. These fields work on both creation and edit. Check them with `maccad_get_sheet_metal`. The `flat:true` setting temporarily shows the whole blank and preserves the selection.

To [cut through a bend](solid-modeling.md#cut-a-window-across-a-bend), send the following edit to `maccad_edit_sheet_metal` with a fresh Sonora document, current revision and featureID. The complete `windows` array replaces the openings on that edge. The numeric dimensions are millimeters.

```json
{"flangeEdits":[{"edge":"back","windows":[{"along":57,"width":18,"baseDepth":9,"rise":9}]}]}
```

Apply the plan. The back row in `flangeLayout` now has one `flatWindows` entry with `center` and `size` in blank coordinates. Expect an 18 × 23.300 mm opening. Check the feature using `unfoldedEdges:["back"]`. To remove the opening without losing the round holes, send `windows:[]` on the back edge.

Export the Grus sample with `maccad_export_flat_dxf` or `maccad_export_flat_svg` and `includeBends: true` for four BEND_UP lines. Use `maccad_export_bend_csv` and `maccad_export_punch_csv` for the bend and hole positions. Each export needs the latest revision, document, featureID and an absolute output path.

### Make an open hem

Pass 180 or −180 in `bendDegrees` to reverse a run. The outside setback for a return equals the inside radius plus thickness. Each return row from `maccad_get_sheet_metal` includes `openHemGap` in mm. A negative `deduction` is valid for an open hem when the implied K-factor lies between zero and one.

For the [Maia rack](../Examples/collections/fixtures.md#126-maia-cassette-rack) before punching, use the following stock with `return_radius` set to 3.5 mm.

```json
{"width":94,"thickness":2,"insideRadius":"return_radius","kFactor":0.5,"runs":[90,90,90,90],"bendDegrees":[180,-180,180]}
```

Change the parameter to 6 mm. Expect `openHemGap` of 12 mm, `outsideSetback` of 8 mm and `allowance` of 21.991149 mm per return. Check the three signed angles in `maccad_export_bend_csv`.

### Roll an edge around a shaft

Pass a signed turn with magnitude greater than 180° and at most 359° to `maccad_sheet_metal`. These arguments reproduce the [Calypso hinge](../Examples/collections/mechanisms.md#130-calypso-hinge) before punching.

```json
{"width":108,"thickness":2,"insideRadius":14,"kFactor":0.5,"runs":[80,5],"bendDegrees":[240]}
```

Use `maccad_edit_sheet_metal` with `bendEdits: [{"bend":1,"degrees":300}]` on that strip, or set `wrap_angle` to 300° in the editable example. After applying, read `maccad_get_sheet_metal`. The bend reports `curlOpeningDegrees` of 60, `outsideSetback` of 16 mm and `allowance` of 78.539816 mm. The blank length is 163.539816 mm. The opening angle excludes the straight tail. An edit that brings the two adjacent legs into contact fails even for a flat blank.

### Override bend radii

Use `insideRadius` for the default and optional `bendRadii` for individual overrides. Number bends from 1. Each index can appear once. With a length parameter named `shoulder`, the following arguments reproduce the [Deneb saddle](../Examples/collections/fixtures.md#55-deneb-twin-pipe-saddle) before piercing it.

```json
{
  "width":72,"thickness":2,"insideRadius":3,"kFactor":0.42,
  "runs":[22,"29 mm - shoulder","106 mm - 2 * shoulder","29 mm - shoulder",22],
  "bendDegrees":[90,-90,-90,90],
  "bendRadii":[{"bend":2,"insideRadius":"shoulder"},{"bend":3,"insideRadius":"shoulder"}]
}
```

Read `bends[].insideRadius` and `bends[].usesDefaultRadius` with `maccad_get_sheet_metal`. In `maccad_edit_sheet_metal`, use `bendEdits` to update an angle, a radius or both. To clear a radius binding, send `{"bend":2,"useDefaultRadius":true}` in the array. Review the new stations and blank length before applying.

### Override bend K-factors

Use `kFactor` for the default and `bendKFactors` for exceptions. In [Electra](../Examples/collections/fixtures.md#73-electra-relay-bracket), the two shoulder bends share a unitless parameter.

```json
{"kFactor":0.4,"bendKFactors":[{"bend":2,"kFactor":"neutral"},{"bend":3,"kFactor":"neutral"}]}
```

Set `bendEdits` to `[{"bend":2,"kFactor":0.35},{"bend":3,"useDefaultKFactor":true}]` with `maccad_edit_sheet_metal`. Inspect `bends[].kFactor`, `bends[].usesDefaultKFactor` and `flatLength` with `maccad_get_sheet_metal` after applying. A radius override can coexist with a K-factor override on the same bend.

### Use outside leg dimensions

Set `runBasis` to `outside` in `maccad_sheet_metal` to enter outside leg lengths. The default is `tangent`. These inputs describe the [Lupus wrap](../Examples/collections/cooling.md#103-lupus-dual-choke) before punches.

```json
{"width":112,"thickness":2,"insideRadius":4,"kFactor":0.42,"runBasis":"outside","runs":[84,70,84],"bendDegrees":[90,90]}
```

Call `maccad_get_sheet_metal` to compare `runs` (entered lengths), `tangentRuns` (straight material) and `outsideLengths` (legs to outside corners). Here the straight lengths are 78, 58 and 78 mm. At a 20 mm radius they become 62, 26 and 62 mm. The default punch references are the start tangent and Y = 0.

In `maccad_edit_sheet_metal`, changing `runBasis` reinterprets existing numbers and formulas. To preserve a shape when changing methods, supply the corresponding lengths or formulas in the same request using `runEdits`.

### Apply a bend deduction

Use `bendDeductions` in `maccad_sheet_metal` for stock measured to outside corners. Supply one row per override with a one-based bend number and a deduction in mm or a length expression.

```json
{"bendDeductions":[{"bend":1,"deduction":"deduct"},{"bend":2,"deduction":3.5}]}
```

Read `usesDeduction`, `outsideSetback`, `deduction`, `allowance` and the effective `kFactor` from each bend in `maccad_get_sheet_metal`. Setback and deduction are reported in mm for every bend, including bends driven by K or allowance. The CSV appends `OutsideSetback_mm` and `Deduction_mm`.

On [Fomalhaut](../Examples/collections/cooling.md#102-fomalhaut-fan-deck), set the shared length parameter `deduct` to 4.5 mm. Both sheet features should return `flatLength` of 254 mm. Use `maccad_edit_sheet_metal` with `"bendEdits":[{"bend":1,"useDefaultKFactor":true}]` on one feature to release its first bend from the parameter.

### Use measured bend allowances

Supply one-based `bendAllowances` in `maccad_sheet_metal` to specify developed lengths for individual bends. In [Alhena](../Examples/collections/products.md#92-alhena-control-pod), the folded and flat features both use these settings.

```json
{"bendAllowances":[{"bend":2,"allowance":"die_allowance"},{"bend":3,"allowance":"die_allowance"}]}
```

In `maccad_edit_sheet_metal`, send `bendEdits` with one of `allowance`, `deduction`, `kFactor` or `useDefaultKFactor: true` per row. Each replaces the previous choice. An explicit radius remains in effect. After applying, use `maccad_get_sheet_metal` to inspect `usesAllowance`, the effective `kFactor` and `allowance` in mm. An edit that would put the neutral axis outside the stock fails validation.

### Export the developed blank as SVG

Call `maccad_export_flat_svg` with the sheet’s `document`, `revision`, `featureID` and an absolute `.svg` path. The exported SVG uses physical millimeter dimensions. The CUT group follows the perimeter through edge notches and corner clips. It includes active holes, slots, windows and hexagons. Skipped pattern positions leave no cut. Set `includeBends: true` to add dashed centerlines in BEND_UP and BEND_DOWN groups. Set `overwrite: true` only to replace a file.

SVG measures Y from the top. Subtract each circle’s `cy` from the sheet width to compare it with a DXF Y coordinate. See [Cygnus’s developed blank](../Examples/drawings/cygnus-blank.svg).

### Punch straight runs

Add a `punches` array to `maccad_sheet_metal` or its plan step. Each entry uses a one-based `run`, an `along` distance, an `across` distance and a `diameter`. By default they measure from the starting tangent and Y = 0. The three lengths take numbers in mm or expressions. For the bracket above with `span` set to 40 mm, try these holes.

```json
{"punches":[{"run":1,"along":5,"across":"span","diameter":4},{"run":2,"along":"span / 2","across":15,"diameter":5}]}
```

Inspect `punches` with `maccad_get_sheet_metal`. Each entry includes its persistent ID, evaluated dimensions and `flatCenter` as [X, Y] in millimeters. The exported CUT circles use those centers whether the solid is folded or flat. See the [Cygnus example](../Examples/collections/panels.md#48-cygnus-vent-bridge).

For a slot, add `kind` of `slotAlong` or `slotAcross` and a positive `centerDistance` between end centers. The existing `diameter` sets the width. Coordinates locate the midpoint. In the [Lynx tray](../Examples/collections/products.md#52-lynx-instrument-tray), punch 25 uses the following definition.

```json
{"run":3,"along":6,"across":50,"diameter":"vent_width","kind":"slotAcross","centerDistance":"floor_span"}
```

For a saved slot, update just `centerDistance` by ID with `maccad_edit_sheet_metal`. Changing its `kind` to `round` removes the span formula and keeps the diameter, center and ID. Omit `centerDistance` for round holes.

### Punch a keyhole

Use `kind: "keyhole"` on a straight run. The `along` and `across` dimensions locate the center of the large opening. Set `diameter` for the head, `neckWidth` for the narrow slot, and `centerDistance` from head center to round end center. At zero rotation the slot points along the run. At 90° it points across the sheet toward +Y.

Try these steps in `maccad_preview_plan` in an empty document, or inspect the [Gacrux Mounting Rail](../Examples/collections/fixtures.md#173-gacrux-mounting-rail).

```json
[
  {"command":"maccad_set_parameters","arguments":{"parameters":[
    {"name":"slide","kind":"length","formula":{"text":"12 mm","lengthUnit":"mm"}}
  ]}},
  {"command":"maccad_sheet_metal","as":"rail","arguments":{
    "width":80,"thickness":2,"insideRadius":2,"kFactor":0.5,"runs":[120,12],"bendDegrees":[90],
    "punches":[{"kind":"keyhole","run":1,"along":25,"across":20,"diameter":10,
      "neckWidth":"slide / 3","centerDistance":"slide","rotationDegrees":30,
      "grid":{"columns":2,"rows":1,"alongPitch":60}}]}},
  {"command":"maccad_get_sheet_metal","arguments":{"featureID":"$rail.featureID"}}
]
```

In the last result, check `punches` for two 4 mm necks and `flatCenter` values of [25, 20] and [85, 20] mm. To widen both necks to 6 mm, apply the plan and send `maccad_edit_sheet_metal` the current document, revision, feature ID and the following edit using the pattern's `seedID`.

```json
{"punchEdits":[{"action":"update","id":"<seedID>","neckWidth":"slide / 2"}]}
```

Keep the neck at least 0.02 mm wide and at least 0.02 mm narrower than the head. Set the center distance at least 0.01 mm beyond the head radius. Omit `windowWidth` and `windowLength`. For a [ring](#repeat-sheet-punches), use `rotateCopies: true` to turn each neck with the pattern.

In the punch CSV, `Radius_mm` gives the head radius, `Width_mm` the neck width and `Length_mm` the full distance from the back of the head to the tip of the rounded end. To make the same opening in a regular solid, [sketch a keyhole slot](#sketch-a-keyhole-slot).

### Punch rounded windows

Set `kind` to `window`. Give `windowLength` along the run, `windowWidth` across the sheet and `diameter` for the four corner arcs. The first two dimensions include the corners. Omit `centerDistance`. Use `along` and `across` for the center of the opening. The following row matches punch 37 on [Rigel](../Examples/collections/panels.md#54-rigel-inverter-shield).

```json
{"kind":"window","run":3,"along":46,"across":34,"diameter":"corner_dia","windowLength":"aperture","windowWidth":"port_width"}
```

Use `maccad_get_sheet_metal` to read the punch ID and flat center. In `maccad_edit_sheet_metal`, pass an update in `punchEdits` with that ID and the dimensions to change. A change from slot to window requires both overall dimensions. Changing back to a slot requires its center distance. MacCad removes bindings that no longer apply.

### Hexagonal sheet punches

For `maccad_sheet_metal` or `maccad_edit_sheet_metal`, set `kind` to `hexagon`. Use `diameter` for the distance across opposite flats and `rotationDegrees` for the angle of a corner relative to the run. Omit window and slot dimensions. [Scorpius](../Examples/collections/panels.md#113-scorpius-fan-guard) uses this grid with `vent_flats` set to 16 mm.

```json
{"run":1,"along":19.5,"across":15.44039956,"kind":"hexagon","diameter":"vent_flats","rotationDegrees":30,"grid":{"columns":7,"rows":8,"alongPitch":18,"acrossPitch":15.58845727,"rowOffset":9}}
```

### Square sheet windows

Use `diameter: 0` for [square corners](solid-modeling.md#punch-square-corners) on a `window`. The [Lyric](../Examples/collections/products.md#112-lyric-pad-controller) controller uses the following punch with `corner_dia` set to 0 mm. Set that parameter to 8 mm to round the entire grid. Compare the CUT layer with `maccad_export_flat_dxf`.

```json
{"kind":"window","run":1,"along":14,"across":14,"windowLength":15,"windowWidth":15,"diameter":"corner_dia","grid":{"columns":8,"rows":6,"alongPitch":18,"acrossPitch":18}}
```

### Cut notches along a sheet edge

Use `kind: "notch"` and `across: 0`. Set `diameter` to 0 for square corners, to the corner diameter for a rounded recess, or to `windowLength` for a U-slot. Set `acrossFrom` to `near` or `far`. The opening is centered at `along`. Set its length along the edge with `windowLength` and depth into the sheet with `windowWidth`. Omit rotation. A single unrotated row can have a signed pitch and skipped columns.

For a V-notch set `kind: "vNotch"`, `across: 0` and `diameter: 0`. Use `windowLength` for the mouth and `windowWidth` for depth. The near row in [Regulus](../Examples/collections/mechanisms.md#119-regulus-timing-rack) uses the following seed with `notch_depth` set to 7 mm.

```json
{"run":1,"along":18,"across":0,"kind":"vNotch","diameter":0,"windowLength":14,"windowWidth":"notch_depth","grid":{"columns":11,"rows":1,"alongPitch":18}}
```

To notch the two free ends, use `endNotch` or `endVNotch` with `along: 0`. Reference `start` on run 1 or `end` on the last run. The mouth is centered at `across`. Length runs across the sheet and width cuts toward the bend. Use a single column with a signed row pitch, zero grid angle and no stagger. For a V, use diameter zero.

These two seeds form the twelve R5 slots on [Merope](../Examples/collections/hardware.md#123-merope-roller-cradle). Set `notch_depth` to 15 mm on a three-run sheet 206 mm wide.

```json
[
  {"run":1,"alongFrom":"start","along":0,"across":18,"kind":"endNotch","diameter":10,"windowLength":10,"windowWidth":"notch_depth","grid":{"columns":1,"rows":6,"acrossPitch":34}},
  {"run":3,"alongFrom":"end","along":0,"across":18,"kind":"endNotch","diameter":10,"windowLength":10,"windowWidth":"notch_depth","grid":{"columns":1,"rows":6,"acrossPitch":34}}
]
```

Use `cornerClip` to trim a single free corner. Set `along`, `across` and `diameter` to zero and omit patterns. The two references choose the corner. The following entry in `punchEdits` adds a clip on the far corner of the last run of a three-run strip. Set `cutback` to 6 mm before adding the clip.

```json
{"action":"add","run":3,"kind":"cornerClip","alongFrom":"end","acrossFrom":"far","along":0,"across":0,"diameter":0,"windowLength":12,"windowWidth":"cutback"}
```

The original corner is the clip’s `flatCenter`. The diagonal joins points 12 mm across the sheet and 6 mm along the run from that corner. [Merope](../Examples/collections/hardware.md#trim-the-corners-on-merope) uses the same parameter at all four corners.

For the square version of the far edge on [Aurora](../Examples/collections/fixtures.md#117-aurora-cable-comb), use the following punch with `notch_depth` defined as 18 mm.

```json
{"run":1,"along":14,"across":0,"acrossFrom":"far","kind":"notch","diameter":0,"windowLength":12,"windowWidth":"notch_depth","grid":{"columns":8,"rows":1,"alongPitch":20}}
```

`maccad_get_sheet_metal` reports the mouth midpoint in `flatCenter`. Each far-edge Y follows the sheet width. Edit the pattern with `maccad_edit_sheet_metal` using its seed ID. Both flat exports include each notch in the perimeter. In Aurora, set the named length `corner_diameter` to 12 mm. Both rows now use R6 semicircles. The DXF contains 16 notch arcs and 22 arcs from enclosed slots.

### Reference punch edges

Set `alongFrom` to `start`, `end`, `outsideStart` or `outsideEnd` and `acrossFrom` to `near` or `far` on a punch or a `punchEdits` row. The defaults are `start` and `near`. Changing a reference reinterprets the existing values and formulas for the opening and any ring center. Pitch signs and angles continue to use sheet axes.

This is the far shaft on [Castor](../Examples/collections/clocks.md#105-castor-twin-dial).

```json
{"run":3,"along":68,"alongFrom":"outsideStart","across":50,"acrossFrom":"far","diameter":22}
```

In `maccad_get_sheet_metal`, the returned `along`, `across` and ring center describe physical locations from the starting tangent and Y = 0. A seed with alternate references also includes `input` with the reference names, evaluated dimensions and any `centerAlong` and `centerAcross`. Use those values for edits, or omit a dimension to preserve its formula.

### Repeat sheet punches

Add a `grid` to a punch in `maccad_sheet_metal` or to an add or update row in `maccad_edit_sheet_metal`. Counts include the first opening. Set `alongPitch` for multiple columns and `acrossPitch` for multiple rows. Omit pitch on an axis with count 1. A negative `alongPitch` steps toward the start of the run. A negative `acrossPitch` steps toward Y = 0. Zero is invalid on a repeated axis. All copies must fit the run and the 64-opening sheet limit.

In [Crux](../Examples/collections/products.md#97-crux-signal-panel), the far corner starts at (132, 132) mm on run 3. The last cell is reserved for the dial. At 18 mm pitch the second opening moves from (118, 132) to (114, 132) mm. Read the table in `maccad_get_sheet_metal` to compare IDs before and after.

```json
{"run":3,"along":132,"across":132,"diameter":11,"grid":{"columns":4,"rows":4,"alongPitch":"-pitch","acrossPitch":"-pitch"},"skip":[16]}
```

Set `grid.angleDegrees` to a signed angle or formula. It rotates the grid axes around the first punch, including any stagger. The seed's `rotationDegrees` still controls the direction of slots and windows. In [Lepus](../Examples/collections/panels.md#98-lepus-matrix-vent), `bank` starts at 45 degrees.

```json
{"kind":"slotAlong","run":1,"along":80,"across":23,"diameter":6,"centerDistance":6,"grid":{"columns":7,"rows":7,"alongPitch":13.5,"acrossPitch":13.5,"angleDegrees":"bank"}}
```

Use `maccad_get_sheet_metal` to read the effective angle on the first row. A zero angle is omitted. Punch IDs and skipped positions follow grid indices as the angle changes.

For two or more rows, set `rowOffset` to a signed length or formula. It shifts only even-numbered rows along the run. The [Lyra amplifier](../Examples/collections/products.md#62-lyra-amplifier) uses `{"columns":8,"rows":7,"alongPitch":18,"acrossPitch":16,"rowOffset":"stagger"}` with a 9 mm parameter. Set it to 0 mm to align the vents. Replacing the grid without `rowOffset` removes its binding.

This row drives one side of [Pavo](../Examples/collections/products.md#58-pavo-patch-bay). Define `vent_pitch` as a 7 mm length first.

```json
{
  "run":2, "kind":"slotAcross", "along":"16 mm - vent_pitch / 2", "across":8.5,
  "diameter":4, "centerDistance":7,
  "grid":{"columns":2,"rows":8,"alongPitch":"vent_pitch","acrossPitch":13}
}
```

`maccad_get_sheet_metal` returns each opening with its own ID and flat center. Grid members include `seedID` and one-based `column` and `row`. The first also includes the evaluated `grid`. For edits, pass the seed ID as `id`. Omit `grid` to keep its values and formulas. To resize, replace the whole grid including its pitches. Use `{"columns":1,"rows":1}` to keep just the first opening, or remove the seed to delete all members.

Set `rotationDegrees` on a slot or window to [turn it](solid-modeling.md#turn-a-slot-or-window) about its center. Use a signed number from −360 to 360 or an angle expression. This is independent of the ring sweep. When editing a seed, omitted rotation keeps the formula. Set it to zero to remove the turn. Changing the kind to `round` drops the angle and its formula.

For a [circular pattern](solid-modeling.md#repeat-a-punch-in-a-ring), provide `ring` in place of `grid`. The count includes the seed. The following punch makes the outer row on [Selene](../Examples/collections/panels.md#67-selene-fan-guard) with `outer_radius` set to 55 mm.

```json
{"run":3,"along":"72 mm + outer_radius","across":72,"diameter":10,
 "ring":{"count":24,"centerAlong":72,"centerAcross":72}}
```

Set `rotateCopies` to true in `ring` to [turn slots and windows with the sweep](solid-modeling.md#rotate-slots-and-windows-around-a-ring). Omit it for parallel copies. For example, the [Dorado](../Examples/collections/panels.md#78-dorado-rotor-screen) screen places this slot on run 3. Define `vent_span` as a length of 12 mm first.

```json
{"run":3,"along":103,"across":72,"kind":"slotAlong","diameter":5.5,"centerDistance":"vent_span",
 "ring":{"count":16,"centerAlong":72,"centerAcross":72,"rotateCopies":true}}
```

Inspect `rotationDegrees` on each copy in `maccad_get_sheet_metal`. An omitted angle means zero. The slot above turns 22.5° per copy.

Each ring member has a `seedID` and a one-based `instance`. The seed includes the evaluated `ring`. Use an optional signed `sweepDegrees` in `ring`. Positive rotation runs from along toward across. Omit the field for a full positive turn. Both ±360° space the punches evenly without repeating the first. A nonzero shorter sweep includes both ends. In [Lacerta](../Examples/collections/products.md#69-lacerta-monitor-console), the first dial uses `"ring":{"count":19,"centerAlong":42,"centerAcross":48,"sweepDegrees":"dial_arc"}`. Set the angle parameter to `-270 deg` or `-180 deg` and inspect the 19 flat centers. A new `ring` or `grid` replaces the entire prior pattern. Omit both to keep it. Send `"grid":{"columns":1,"rows":1}` to retain a single opening.

### Omit individual punches

Add `skip` to the punch alongside `grid` or `ring`. Positions start at 1 and the first punch is required. For a grid, use `(row - 1) × columns + column`. For a ring, count in sweep order. Supply distinct positions from 2 to the total. Up to 64 positions per pattern and 64 active cuts per sheet are supported.

On [Cursa](../Examples/collections/products.md#82-cursa-control-grille), read `maccad_get_sheet_metal` and find the row with `ring.count` equal to 12. Its `skip` list is `[3,6,9,12]`. To restore those slots, pass the following edit with the current document, revision and feature ID to `maccad_edit_sheet_metal`. Review and apply the plan.

```json
{"punchEdits":[{"action":"update","id":"<ring seedID>","skip":[]}]}
```

An edit that omits `grid`, `ring` and `skip` keeps the current selection. Replacing the pattern clears omissions unless you also supply `skip`. Only active openings appear in the result. Surviving IDs, row and column numbers and ring instance numbers keep their original positions.

### Edit a saved sheet

Call `maccad_edit_sheet_metal` with the current `document`, `revision`, `featureID` and only the fields that should change. A new formula replaces the existing link on that field. A number fixes the dimension. Omitted fields retain their values or formulas.

| Field | Change |
| --- | --- |
| `flat` | `true` unfolds the strip. `false` folds it. |
| `width`, `thickness`, `insideRadius`, `kFactor` | Change one or more stock dimensions. |
| `runEdits` | Set existing lengths with entries like `{"run":2,"length":"span / 2"}`. |
| `bendEdits` | Set signed angles, [inside radii](#override-bend-radii) or both. An angle-only edit looks like `{"bend":1,"degrees":-60}`. |
| `punchEdits` | Use `action` of `add` with a complete punch, `update` with its ID and changed values, or `remove` with just its ID. |

Use one-based run and bend numbers and edit each row or punch at most once per call. Query `maccad_plan_status` until the plan is ready. Review the resulting blank, bend positions and punch coordinates before calling `maccad_apply_plan` or `maccad_cancel_plan`. In a longer plan, use a subsequent `maccad_get_sheet_metal` step to inspect the staged result. An independent read always sees the committed model.

Try [Cygnus](../Examples/collections/panels.md#48-cygnus-vent-bridge) on a fresh copy. Inspect **Vent bridge** with `maccad_get_sheet_metal`. Find the punch on run 3 with `along` 24 and `across` 56. Use its ID in this edit.

```json
{"punchEdits":[{"action":"update","id":"<punch UUID>","diameter":"vent_diameter + 4 mm"}]}
```

Apply the plan. The center vent grows from 8 to 12 mm and the folded cover volume falls to **28,942.177 mm³**. Preview `{"flat":true}` and cancel. Set `vent_diameter` to **9 mm**. The center now measures **13 mm**, the other 34 vents measure **9 mm**, and all four mounting holes remain **7 mm**.

### Inspect and export bend stations

Use `maccad_get_sheet_metal` with `document` and `featureID` to inspect the current sheet. The result includes the revision, dimensions, straight runs and a `bends` array in strip order. Each one-based row reports `direction`, signed `degrees`, `insideRadius`, `usesDefaultRadius`, `start`, `center`, `end` and `allowance`. A 180° return adds `openHemGap` in millimeters. A larger turn adds `curlOpeningDegrees`, the angular opening before accounting for the straight tail. Stations are millimeters from the first edge of the flat blank, including for a folded model.

Pass the same revision, document and feature ID with an absolute `.csv` path to `maccad_export_punch_csv` for the [punch schedule](solid-modeling.md#export-punch-coordinates). The receipt includes `punchCount`. Match each `PunchID` to its `id` in `maccad_get_sheet_metal`. Use `overwrite: true` to replace an existing file. The tool requires at least one opening.

Pass that revision, document, feature ID and an absolute `.csv` path to `maccad_export_bend_csv`. Specify `overwrite: true` only to replace an existing file. A straight strip returns an empty bend list and has no table to export. Compare [Phoenix’s table](../Examples/drawings/phoenix-bends.csv) with its [flat DXF](../Examples/drawings/phoenix-bends.dxf).

## Align a section to a face

Call `maccad_set_view` with a `section` object. Supply its `offset` in mm with either a world `axis` (`x`, `y` or `z`) or a planar `face`. For a face, use a selector from `maccad_get_topology` in assembled space, or identify the start or end cap of an extrusion. The offset runs inward from the face in the current assembly pose. Changing the selection leaves the plane in place.

For [Altair](../Examples/collections/machine-tools.md#inspect-the-tilted-plate-at-mid-thickness), substitute the live document and body IDs. This example looks straight at the middle of the tilted plate.

```json
{"document":"<document>","projection":"Orthographic","section":{"face":{"body":"<Index table>","cap":"end"},"offset":2.5},"lookAtSection":true,"fit":"all"}
```

Read the resulting `section.originMM`, `normal`, `offset` and `keepPositive`. Set `keepPositive: false` inside the section to flip the kept side. Use either `lookAtSection` or a named orientation. For a split comparison, keep the existing cut and send `orientation: "Isometric"`, `blueprintSplit: 0.5` and `fit: "all"`. Pass `section: null` to clear it. Oblique sections can be exported as viewport PNGs. Shop drawing sections require a world axis.

## Measure assembly mass

Open a copy of [Wasat Balance Beam](../Examples/collections/mechanisms.md#176-wasat-balance-beam). Use `maccad_measure` to weigh all 34 visible bodies at a uniform density of 2,700 kg/m³. Add the optional `revision` from `maccad_get_model` to reject a stale request.

```json
{"document":"<document>","kind":"mass","visible":true,"densityKgM3":2700}
```

Choose exactly one scope. `visible:true` respects hiding and isolation. `bodyIDs` accepts a nonempty list of distinct active IDs, including hidden bodies. Use `body` for one solid. Each solid contributes its full volume and area in the assembled pose. Overlaps and shared faces count once per solid. Appearance presets have no effect on density.

To track just the two counterweights, use the `maccad_get_model` response to select their 16 body IDs. Both group scopes return `revision`, `bodyCount` and `bodyIDs`.

```python
weights = [b["id"] for b in model["manifest"]["bodies"] if b["name"].startswith(("Left ", "Right "))]
request = dict(document=model["document"]["id"], revision=model["document"]["revision"],
               kind="mass", bodyIDs=weights, densityKgM3=2700)
```

At the original `slider` setting of 84 mm, the counterweights balance at X = 0. Use [`maccad_edit_parameter`](#edit-a-single-parameter) with `action: "set"`, `name: "slider"` and `formula: {"text":"40 mm","lengthUnit":"mm"}`. Apply the ready plan and repeat both measurements with the new revision. The counterweights' `centroidMM` moves to X = −22 mm. The full assembly's center shifts less because the supporting structure stays fixed. Both masses stay constant.

With uniform density, every scope returns `volumeMM3`, `surfaceAreaMM2`, `centroidMM`, `inertiaDiagonalMM5` and `inertiaOffDiagonalMM5`. Supply a positive `densityKgM3` to also get `massKg`, `inertiaDiagonalKgM2` and `inertiaOffDiagonalKgM2`. The inertia tensor uses world axes through the combined centroid. Diagonal entries are XX, YY, ZZ and signed off-diagonal entries are XY, XZ, YZ.

### Measure with saved densities

Balance the [Syrma Trim Rotor](../Examples/collections/studio.md#177-syrma-trim-rotor) by changing one insert's density. Open a copy and call `maccad_get_model`. Find **Trim insert** under `manifest.bodies` and check its saved `densityKgM3` of 7800. Call `maccad_measure` with the rotor fully visible.

```json
{"document":"<document>","kind":"mass","visible":true,"useBodyDensities":true}
```

Record `massKg` and the first two coordinates of `centroidMM`. The heavier insert pulls the center of mass off the shaft axis. Send the following arguments to `maccad_set_body` using the insert's ID and the current document revision.

```python
insert = next(b for b in model["manifest"]["bodies"] if b["name"] == "Trim insert")
request = dict(document=model["document"]["id"], revision=model["document"]["revision"],
               body=insert["id"], densityKgM3=2700)
```

Repeat the measurement. Mass drops and X and Y return to approximately zero. The insert keeps its appearance and dimensions. Save the copy with `maccad_save_document` to keep the new balance.

For any [measurement scope](#measure-assembly-mass), `useBodyDensities:true` requires a positive density on every included body. If a density is missing, the error identifies a body to update. Use `maccad_set_body` once per body to assign `densityKgM3` or remove it with `clearDensity:true`. Copying a finish or setting `additionalBodies` leaves each body's density alone.

Saved-density results include volume and surface area, the mass-weighted center, mass and the two `KgM2` arrays about that center. They omit the geometric `MM5` arrays. To compare with a uniform material, replace `useBodyDensities` with `densityKgM3` in the measurement request. This leaves saved densities unchanged.

## Check clearances between groups

Use `maccad_check_clearances` to test one assembled position. Read the current revision and active IDs from `maccad_get_model`. Supply two or more IDs in `bodyIDs` to check every unordered pair. Supply a second list in `againstBodyIDs` to check only pairs across the two groups. Each body can appear once. Explicit IDs include hidden bodies. Split larger jobs into batches of at most 256 pairs.

Try [Fornax](../Examples/collections/flow.md#check-all-four-runners). Resolve these names in the manifest to body IDs. Keep the washers and sockets in the same group so their intended contact stays out of the report.

```python
ids = {b["name"]: b["id"] for b in model["manifest"]["bodies"]}
fit = {
    "bodyIDs": [ids[f"Runner {i}"] for i in range(1, 5)],
    "againstBodyIDs": [ids[f"{kind} {i}"] for kind in ("Socket", "Washer") for i in range(1, 7)],
    "minimumClearanceMM": 3,
}
```

Pass `fit` with the document and revision to the tool. Read `passed`, `issueCount`, `minimumDistanceMM` and the 48 `items`, closest first. Each item reports `bodyID`, `otherBodyID`, `distanceMM`, `overlapMM3` and one of four statuses.

| Status | Interpretation |
| --- | --- |
| `overlap` | Shared solid volume. The largest overlap comes first. |
| `contact` | Zero gap within kernel tolerance. |
| `belowMinimum` | Positive gap smaller than the requested minimum. |
| `clear` | Positive gap that meets the minimum, which defaults to zero. |

The check preserves the measured distance. At a positive gap equal to the threshold, it allows for floating-point rounding in the closest-point coordinates. Contact and overlap still fail.

Except for overlap, each item also gives a closest pair of world points in `firstPointMM` and `secondPointMM`. Distances use the assembled solids, independent of camera, section and exploded display. This checks a single position. Check the motion separately for travel between positions.

To enforce the gap during a proposed edit, pass these steps to `maccad_preview_plan`.

```python
steps = [
    {"command": "maccad_set_parameters", "arguments": {"parameters": [
        {"name": "outlet_shift", "kind": "length", "formula": {"text": "-18 mm", "lengthUnit": "mm"}}
    ]}},
    {"command": "maccad_check_clearances", "arguments": {**fit, "requireClear": True}},
]
```

The minimum rises from 2.470 mm to 3.321 mm. Put the check after the last geometry or placement change. With `requireClear`, a failed pair stops the preview before Apply and leaves the live model intact. Omit that flag to review all pairs even when some fail.

## Measure section areas

Call `maccad_measure_section` with the current document and revision. With Section open, omit `section` to read the visible cut. Supply a `section` to measure a different plane without moving the camera or changing the displayed cut. Explicit planes include all active assembled bodies by default, even hidden ones. Pass a distinct list of `bodyIDs` to scope either measurement.

For [Altair](../Examples/collections/machine-tools.md#inspect-the-tilted-plate-at-mid-thickness), use the **Index table** body ID twice. Change `offset` to **1**, **2.5** or **4** mm. The area stays **3,712.425 mm²** at each depth.

```json
{"document":"<document>","revision":4,"bodyIDs":["<Index table>"],"section":{"face":{"body":"<Index table>","cap":"end"},"offset":2.5}}
```

Read `centroidMM` on each item for its area centroid in world [X, Y, Z] millimeters. The top-level `centroidMM` weights these points by cut area and is `null` when there is no cut. Overlapping bodies contribute separately. At 2.5 mm on Altair, expect [0, 5.3, 9.4] for the table alone. [Move a bore in First Plate](../Examples/collections/start.md#find-the-section-centroid-on-example-01) to see how an opening changes the centroid.

Read `secondMomentsMM4` at the top level for the combined cut, or on an item for that body's cut. Both give `minimum` and `maximum` principal moments and their sum `polar`, in mm⁴. The unit vectors `u` and `v` give the in-plane axes in world coordinates. The centroidal tensor entries `uu` and `vv` are moments about those axes. The signed off-diagonal `uv` is −∫xy dA, with x and y measured along u and v from the centroid. Empty or unresolved cuts return `null` for the moments. For [Antares](../Examples/collections/flow.md#compare-the-two-layouts-at-mid-height), request `"section":{"axis":"z","offset":42}` before and after reducing `rail_bow` to 16 mm. The combined polar moment falls from 586,812.5 to 314,652.5 mm⁴.

Read `secondMomentsMM4.principalAxes.minimum` and `.maximum` as world-space unit vectors through `centroidMM`. The sign of each vector is arbitrary. When the principal moments are indistinguishable (difference at most 10⁻⁹ of their sum), `principalAxes` is null. Use `maccad_set_view` with `markSectionAxes: true` to show the minimum in solid cyan and maximum in dashed gold on the cut and in viewport PNGs. The axes follow `sectionBody`. See [Antares](../Examples/collections/flow.md#watch-the-principal-axes-turn).

To mark the centroid in the viewport, call `maccad_set_view` with `"markSectionCentroid":true` and an active section. Set `sectionBody` to one visible body’s ID to focus its cut, or pass `null` to mark the combined centroid. The focus affects the display. Use `bodyIDs` to restrict the numerical measurement separately. Export with `maccad_export_image` and `"subject":"viewport"`. Set `markSectionCentroid` to false or close Section to remove the marker.

Read `bodyCount` for the number considered. Each entry in `items` identifies a cut body, its feature version, `areaMM2` and `perimeterMM`. The `sumPerimeterMM` total includes openings and separate pieces. If a boundary cannot be measured, that body’s perimeter and the total length are `null`. See the [flange exercise](../Examples/collections/start.md#measure-the-countersinks-on-example-03). A plane that misses all material returns an empty list and zero. The `sumAreaMM2` total adds each body’s area separately, including any overlaps. In a modeling plan, always pass an explicit plane. Use a prior step’s body ID to measure a proposed solid before Apply.

## Move bodies together

Use `maccad_move_bodies` to preview one rigid motion for two or more solids. Read the current `document.bodies` from `maccad_get_model`. For each target, pass its `id` as `body` and its current `featureID`. Check `groupMoveRestrictedIDs` first. For bodies involved in a joint, drive or following fit, edit the placement relationship.

For [Rigel](../Examples/collections/fixtures.md#move-the-sleeve-and-cap-together), use the bushing and cap. Replace the placeholders with their live IDs and pass the document and revision when calling directly.

```json
{"command":"maccad_move_bodies","as":"lift","arguments":{"targets":[{"body":"<bushing>","featureID":"<bushing version>"},{"body":"<cap>","featureID":"<cap version>"}],"rotationDegrees":[0,0,60],"translationMM":[0,0,30]}}
```

Rotation uses world X, Y, Z order about the origin or a shared `pivotMM` point. Translation follows rotation. Review `bodies` and `moves` in target order. A later step can use `$lift.moves.0.featureID` to inspect the first placement. Apply creates one editable Move / Rotate per target with a single Undo for the plan. A stale, duplicated or restricted target blocks the whole move.

## Align two bodies

Use `maccad_align_body` to keep two solids aligned as their upstream geometry changes. Pass the current document and revision, a `kind`, and `moving` and `fixed` selectors from different bodies. The moving body keeps its ID. The fixed solid stays in place.

- With `planarFace`, use a planar face selector or a body and extrusion cap. The two centroids align.
- With `circularEdge`, use `maccad_get_topology` with `kind: "edge"` and `filter: {"curve":"circle"}`. Inspect the center, radius and `normal` before selecting the rims. The two axes align. For earlier stock, pass `beforeFeatureID` and inspect authored coordinates.

Normals are opposed by default. Set `relation: "same"` to match them. The signed `gapMM` and `twistDegrees` follow the fixed normal. Use `formulas.gap` and `formulas.twist` for named dimensions. This plan step aligns the two faces in [Rigel](../Examples/collections/fixtures.md#41-rigel-index-fixture) using prior topology results.

```json
{"command":"maccad_align_body","arguments":{"kind":"planarFace","moving":"$underside.items.0.selector","fixed":"$seat.items.0.selector","formulas":{"gap":"cap_lift","twist":"clocking"}}}
```

Review the proposed bodies and the applied transform in the moving component’s coordinates. The receipt gives a quaternion in `rotationXYZW` and a translation in `translationMM`. Apply or cancel. To edit an alignment, pass its feature ID as `replace`, keep its moving body and resubmit the complete definition. Resend saved formulas or use an empty `formulas` object to clear them.

## Move, rotate or scale a body

Use `maccad_move_body` or `maccad_scale_body` with the current document and revision, a `body` ID and an optional producing `featureID`. Both keep the body ID. Choose `pivot` of `origin` (default), `centroid` or `custom`. A custom pivot requires `pivotMM` in authored XYZ coordinates. Inspect `pivotMM` in the preview receipt to check the resolved point before applying.

- Move / Rotate takes `rotationDegrees` in XYZ order, followed by `translationMM`. Omitted triples default to zero. The transform acts on the input shape at that step.
- Scale Body takes a positive `factor` other than 1 and scales uniformly. Doubling the factor doubles lengths and multiplies volume by eight.

Use `formulas` for `factor`, `rotationX`, `translationZ` or other active axis fields. A custom pivot enables `pivotX`, `pivotY` and `pivotZ`. To edit a matching feature, supply its ID in `replace`, the complete new operation and the formulas to keep. Use `formulas: {}` to remove existing formulas.

Try the [oversized Vela blank](../Examples/collections/hardware.md#check-an-oversized-blank-and-move-it-clear). Reuse `pivot: "custom"` and `pivotMM: [50,-12,0]` on both steps. Set `factor: 1.05`, then use `rotationDegrees: [0,90,0]` and `translationMM: [0,0,26]`. The final X bounds should be 33.2 and 60.5 mm.

## Place and separate linked instances

`maccad_linked_instance` previews a linked copy of an active `body`. Include the document and revision. Pin the source version with `featureID` if needed. The copy defaults to the source component. Specify `componentID` to place it in another component. Review the new `bodyID`, link `featureID` and source `targetVersions` in the ready plan before applying.

- Enter XYZ triples for `rotationDegrees` and `translationMM`. The default `pivot` is `origin`. Use `centroid` for the center of the solid or `custom` with an XYZ `pivotMM` point. Optional `formulas` take keys like `rotationZ`, `translationX` and `pivotY`.
- To change the full placement, pass the link feature ID as `replace` and the original source body as `body`. Omit `componentID`. Omitted rotation and translation default to zero. Resend formulas you want to keep or explicitly clear them with `formulas: {}`.

To give one occurrence its own history, call `maccad_make_independent` with the link's `featureID`, document and revision. Inspect `copiedFeatureIDs`, `copiedParameters` and the retained `bodyID` in `maccad_plan_status`. Cancel leaves the relationship intact. Apply creates the independent history as one Undo action. A source with unsupported external dependencies stays linked.

Try [Pulsar's locating pin](../Examples/collections/fixtures.md#turn-one-sleeve-into-a-locating-pin). After detaching **Contact sleeve 6**, use the copied extrusion ID with `maccad_set_extrusion_depth` and `distance: 31`. Rename the body with `maccad_set_body`. Look for five grouped sleeves and one pin in `maccad_parts_list`.

## Inspect and export a parts list

Call `maccad_parts_list` with the document handle. Each row groups [linked instances](solid-modeling.md#place-a-linked-instance) and [sketch point pattern copies](#pattern-a-body-at-sketch-points) of one design version. Use `memberIDs` to find the occurrences in the model. The row identifies its source with `sourceBodyID` and `sourceFeatureID`. Hidden bodies contribute to quantity, volume and mass.

On [Pulsar Socket Bank](../Examples/collections/fixtures.md#29-pulsar-socket-bank), expect 26 parts across six rows. Hide **Socket barrel 6** with `maccad_set_body` and `visible: false`, then read the list again. **Socket barrel** shows `quantity: 6` and `hiddenQuantity: 1`.

To check the effect of a heavier sleeve, open a copy of [Zaniah Gauge Set](../Examples/collections/inspection.md#178-zaniah-gauge-set). Compare `maccad_parts_list` with the [original CSV](../Examples/drawings/zaniah-parts.csv). **Gauge sleeve** groups eight bodies at 2,700 kg/m³. Each weighs about 0.009619 kg, giving a row total of 0.076951 kg.

Find **Sleeve 8** in the `maccad_get_model` response and use these arguments with `maccad_set_body`.

```python
sleeve = next(b for b in model["manifest"]["bodies"] if b["name"] == "Sleeve 8")
request = dict(document=model["document"]["id"], revision=model["document"]["revision"],
               body=sleeve["id"], densityKgM3=7800)
```

Read the list again. The eight sleeves still share one row. Its `totalMassKg` rises to about 0.095121 kg and `hasMixedDensities` becomes true. The shared `densityKgM3` and `unitMassKg` are now null. To verify that row independently, call [`maccad_measure`](#measure-with-saved-densities) with `kind: "mass"`, `useBodyDensities: true` and its `memberIDs` as `bodyIDs`.

Check `complete` and `incompleteReasons` for model issues. Check `missingDensityCount` separately on both rows and the whole list. If a sleeve lacks a saved density, its row total and the overall `totalMassKg` are null. Assign the missing density and read the list again to get the total mass.

To export a complete, nonempty list, send `maccad_export_parts_list_csv` the document handle, the report's `revision` and an absolute `.csv` path in `path`. An existing destination requires `overwrite: true`. When `hasDensities` is true, the CSV adds `density_kg_m3`, `unit_mass_kg`, `total_mass_kg` and `missing_density_count`. Unavailable values are blank. The native [Parts List](shop-drawings.md#parts-list) writer protects spreadsheet cells that could be interpreted as formulas. Reading and exporting leave Undo history intact.

## Review a Falco Pro design change

Open a disposable copy of [355 Falco Pro](../Examples/collections/transport.md#355-falco-pro) in MacCad 0.44.0 or later. The [workshop guide](digital-factory.md#check-the-falco-pro-pivot) explains the fits. The [host exercise](../Scripts/verify-falco-pro.py) runs all four pins, saves a correction and checks it again after reopening.

Get the document handle and current revision from `maccad_get_model`. Find **Port fore FP8 pin** and **Port fore sleeve** by name in `manifest.bodies`. Supply their IDs, the document handle and the live revision to `maccad_manufacturing_checks`. The following is the argument fragment after those lookups. These two body IDs belong to example 355.

```json
{
  "action": "review",
  "process": "cnc",
  "fitOnly": true,
  "fits": [{
    "pin": "909bce09-b2ad-52d8-b59e-3094ad682a54",
    "sleeve": "bea2fb9c-7f4f-54f7-bd06-625d27986af1",
    "pinToleranceMM": 0.01,
    "boreToleranceMM": 0.01,
    "positionMM": 0.01,
    "minimumEngagementMM": 11,
    "maximumPlayMM": 0.06
  }],
  "variation": [{"name":"sleeve_bore","value":8.02}]
}
```

- **Inspect** without `variation` for the baseline. With the fragment above, compare `baselineFits` and `fits`. The tight side falls to −0.01 mm. Read the issues and `suggestedBoreMM`. Four sleeves appear in `impact`. No revision changes.
- **Propose** 8.06 mm and verify it using the same call. Use `planId` to review a prepared edit, or `configurationID` for a stored configuration. If the candidate introduced a new pair there may be no baseline. A full review without `fitOnly` includes the process report. Read its scope and incomplete reasons. A fit-only result covers the specified pairs, rebuild status and any saved diameter checks.
- **Check downstream work** with `pin_diameter` at 8.01 mm. Inspect `designIssues` and each changed body's operations, workholding flag, drawing flags and inspection names. These are review prompts. Export fresh sheets after an edit. External files are never rewritten by review.
- **Commit deliberately** with the normal preview/apply workflow or `maccad_set_parameters`. The latter replaces the entire parameter table. Preserve `blade_radius` and `pin_diameter` when editing the bore. Reread the revision and run the baseline check after committing.

Use `maccad_factory` with `action: "stockContacts"`, `revision` and `seconds`, or supply `from: 0`, `to: 8`, `samples: 5`. Restrict `selected` to the sleeve ID for the example. Overlap with the stock falls from about 739 mm³ at 0 s to 103 mm³ at 2 s and clears by the 4 s sample. Check `stockContacts.sampledSeconds`, `hits` and `threadedEnvelope`. Threads use the full crest and events between samples can be missed. Omit `selected` to include all other active bodies.

In a factory setup, use `blank.minimumWallMM` for turned hollow stock and `operations[].verifyEndDiameter` to check a design rim. For a turn, bore or groove, the end X is the radius. For a mill or drill, the cutter radius and endpoint define the circle. The endpoint check requires a complete matching rim in the target body at the stock datum. Clear the option for roughing or a raw blank. Run `study` to see the issues before saving.

Find `FP8`, `FS8`, `RC8` and `OR8` with `maccad_mechanical_catalog`. Preview an insertion with `maccad_insert_mechanical_part`, specifying `code`, `part: "detailed"`, `axis: "z"`, `centerMM`, a unique `prefix` and `preview: true`. Wait for the plan to become ready, then apply or cancel it.


## Review manufacturing corrections

Use `maccad_manufacturing_checks` on an open document. The [native checks](solid-modeling.md#run-manufacturing-checks) include hidden solids. Start on a copy of [Nova Inspection Gauge](../Examples/collections/inspection.md#28-nova-inspection-gauge).

1. Send `action: "run"` with the current `revision`, `process: "cnc"` and `toolDiameterMM: 9`. Other processes are `fdm` (optional `overhangDegrees`) and `laser`. All accept `minimumWallMM` and `minimumClearanceMM`.
2. Read `report.scope`, `complete`, `incompleteReasons` and `findings`. A complete check still has limits. For example, through-hole reach needs manual review. Use the units attached to each measurement and threshold. FDM reports overhang area in square millimeters against an angle in degrees.
3. Match `kind: "holeDiameter"` and the **Left pitch circle** feature ID. Pass the returned `reportID` and the finding's `id` as `findingID` to `select`, `fit` or `feature`. For a finding with a `correction`, send `preview` with the same IDs. Compare the original report with `proposed`, which checks the rebuilt geometry. The left pattern's 6 mm diameter warning clears. Other patterns still need review.
4. Use `reportID` and the returned `previewID` with `current` and `proposed` to switch views. Only `apply` with the proposal visible commits the change. All eight left holes become 9 mm in one Undo step. Check the returned revision before editing further.

Use `status` to recover the open session and `cancel` with its `sessionID` to discard a preview. Rerunning the check invalidates older report and preview IDs.

## Measure trimmed geometry

Call `maccad_measure_geometry` with `document`, `revision`, `mode` and ordered `selections`. Each pick pairs the `kind` from `maccad_get_topology` with one returned item's complete `selector`. A circular face and its rim can share a reference, so retain the kind. Use assembled topology and query again after an edit.

| Mode | What to select | Result |
| --- | --- | --- |
| `distance` | Any two distinct faces, edges or vertices, including mixed pairs | Minimum distance on the trimmed geometry |
| `centerDistance` | Two circular edges | Distance between the supporting circle centers |
| `angle` | Two planar faces or two straight edges | `angleDegrees` between outward normals or the smaller angle between lines. Faces also return `supplementDegrees`. |
| `diameter` | One circular rim, cylindrical wall or spherical wall | `diameterMM` |
| `wallThickness` | One face and a separate `pointMM` on it | First material span along the inward normal |
| `wallMap` | One planar or cylindrical face | Sampled normal thickness, counts and minimum witness points |
| `pitchCircle` | At least three coplanar circular rims | `diameterMM`, `centerMM`, `normal`, rim `centersMM` and `maximumDeviationMM` |

Distance and thickness readings include `distanceMM`, both endpoints (`firstPointMM` and `secondPointMM`) and the signed world vector `deltaMM`. These queries leave selections and document history alone.

For a [wall map](inspection-and-exchange.md#find-thin-walls-across-a-face), filter the planar faces on example 14 by `nearPointMM: [41, 29, 0]` and `withinMM: 0.001`. Use the returned face selector in `selections` and pass `mode: "wallMap"`, `resolution: 96` and `minimumWallMM: 2.5`. The long side accepts 8–96 cells (default 48). The default threshold is 2 mm. Cylinders unroll along the circumference. `pitchMM` gives column and row spacing. The minimum sample's `firstPointMM` works as a `pointMM` for a single wall reading.

Read `sampledMinimumMM`, `sampledMaximumMM` and `belowLimit` together with `measured`, `outside` and `unresolved`. The scan measures the first material interval at each grid center. Smaller features can fall between centers. After raising `hole_floor` from 2 to 3 mm, refresh the selector and scan again. The minimum rises to 3 mm.

To save the result outside a plan, call `maccad_export_wall_map` with `document`, `revision`, one face `selector`, the same resolution and threshold, and an absolute `path` ending in `.png` or `.csv`. Use `overwrite: true` to replace an existing file. CSV rows start at the lower left, numbered from one. Coordinates are assembled millimeters. Unmeasured cells leave thickness and exit coordinates blank.

On [Nova Inspection Gauge](../Examples/collections/inspection.md#28-nova-inspection-gauge), look up the **Left gauge disc** and **Right gauge disc** body IDs. For each, query `kind: "face"` with a `surface: "plane"` filter, `withinMM: 0.001` and `nearPointMM` at [−36, 0, 10] or [36, 0, 10] respectively. Measuring between these two faces gives 8 mm. After reducing the left extrusion to 8 mm, refresh its face at [−36, 0, 8]. The distance becomes 8.246211 mm.

The same tool works inside a [modeling plan](#preview-and-apply-a-modeling-plan). After topology steps named `left` and `right` that each match one face, include this read-only step.

```json
{"command":"maccad_measure_geometry","arguments":{"mode":"distance","selections":[
  {"kind":"face","selector":"$left.items.0.selector"},
  {"kind":"face","selector":"$right.items.0.selector"}
]}}
```

## Measure sketch points

Call `maccad_measure_sketch_points` with `first` and `second`. Each accepts a `sketch` feature ID and a `point` entity ID from `maccad_get_model`. The sketches must be visible and solved. The result includes `distanceMM`, `firstPointMM`, `secondPointMM`, and signed `deltaMM` in world axes.

## Spindle cartridge walkthrough

Copy the entire [Spindle Cartridge example](../Examples/16%20Spindle%20Cartridge.maccad) to a local working folder. Give your MCP client the absolute path to that copy and a new absolute path for the PDF. This keeps the original example at 88 mm.

> Open my copy of the spindle cartridge. Measure the minimum clearance and overlap between the aluminum bearing housing and the steel threaded spindle. Change the flange mounting bolt circle from 88 mm to 90 mm, then repeat the fit check. Save the edited copy and export the housing’s saved shop drawing as a PDF.

1. Open the copy with `maccad_open_document`. Use `maccad_get_model` to get the document revision, the named parameters, and the IDs for **Aluminum Bearing Housing** and **Steel Threaded Spindle**.
2. Call `maccad_measure` with `kind: "clearance"`, the housing ID as `body`, and the spindle ID as `otherBody`. Record `distanceMM` and `overlapMM3`.
3. [Trace the affected outputs](#trace-dependencies) of `mounting_pcd`. In the parameter list, change `mounting_pcd` from `88 mm` to `90 mm`. Use [a single parameter edit](#edit-a-single-parameter) with action `set`, preview and apply it. Keep `thread_length` at `15 mm`. Read the model again to check that both bodies are present and all nine features are valid.
4. Repeat the clearance measurement with the same body IDs. The verified run measured **1.00 mm minimum clearance** and **0 mm³ overlap** both before and after the change.
5. Save the working copy with `maccad_save_document`. Call `maccad_shop_drawing` with `action: "export"`, the housing ID as `body`, and the PDF path. Omit `settings` to use the housing’s saved layout. The verified A3 sheet shows **PCD Ø90 mm** in the flange hole callout and **90 mm** between opposite mounting-hole centers. [View the updated shop drawing PDF](assets/spindle-cartridge-shop-drawing-90-mm.pdf).

## Verify a build

Use the command below for an interactive run. For [offscreen checks](development.md#build-and-test) with MacCad 0.14.0 or later, prefix it with `MACCAD_BACKGROUND_TESTS=1`. The harness schedules each group once and prints its elapsed time. Append `--workers 1` to keep all modeling steps in one host or choose two to four background workers. The benchmark always uses one host.

The harness checks native sketch, isolated body, viewport and Studio PNGs, selection preservation, overwrite protection and saved view recall after reopening. To also check adaptive screw travel, position previews, Undo and persistence on a disposable copy of Meridian, prefix the command with `MACCAD_CHECK_MERIDIAN=1`. The additional native solid checks can take tens of seconds.

```sh
python3 Scripts/with-maccad-scratch.py python3 Tests/MacCadHarness/check-mcp.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad
```

The harness previews, cancels, applies, undoes, and reopens a multi-step modeling plan. It also edits a named dimension, checks an exact measurement, and exercises solid and drawing exchange through MCP. It exports a sampled threaded drawing at the current model revision and a pocket drawing as PDF, SVG, and DXF. It verifies that a suppressed pocket blocks all three exports and preserves the existing files even when overwrite is allowed.

### Benchmark example documents

Run the harness with `--benchmark` to time four native examples independently of the correctness checks.

~~~sh
python3 Scripts/with-maccad-scratch.py python3 -B Tests/MacCadHarness/check-mcp.py \
  .build/DerivedData/Build/Products/Debug/MacCad.app/Contents/MacOS/MacCad --benchmark
~~~

The benchmark opens disposable copies of Aster, Cyclone, Meridian and the 100-body STEP assembly in one MacCad process. Each JSON line reports the body count and elapsed milliseconds from sending each MCP request through reading its response.

- `openMS` measures one native document open, excluding app launch and copying.
- `selectMedianMS` measures the median of five body selections. The harness clears the selection between samples.
- `viewMedianMS` measures the median of five orientation changes with Fit All. These two medians include transport and command handling. The viewport may still be drawing when a response arrives.
- `pngHDMS` measures one native 1920 × 1080 isometric viewport export through file replacement. The harness verifies the PNG dimensions separately.

Use the same hardware and build configuration for comparisons. File and renderer caches can affect individual runs. The scratch wrapper removes copies and images after the process closes.

## Start from a part template

Call `maccad_new_document` with an optional `template` matching the **File → New from Template** menu. Choose `Parametric Box`, `Mounting Plate`, `Stepped Shaft`, `Bearing Cartridge`, [`Shaft Hardware`](solid-modeling.md#fit-a-seal-retaining-ring-and-locknut), [`Change Gear Train`](solid-modeling.md#drive-a-change-gear-train), [`Precision Shaft`](solid-modeling.md#turn-a-precision-shaft), [`Straight Knurl` or `Diamond Knurl`](solid-modeling.md#make-a-knurled-grip). Omit the argument to start with a blank part.

1. Send `{"template":"Bearing Cartridge"}` to `maccad_new_document`. The response contains the new unsaved document's `id`, `revision` and 38 solids.
2. Use the returned `id` as `document` in `maccad_get_model`. Read `manifest.bodies` for the IDs of **Stepped shaft**, **Inner race**, **Roller** and **Outer race**.
3. Preview a parameter edit for `journal_diameter` at **46 mm** and `seat_clearance` at **0.08 mm**. Apply the ready plan. Call `maccad_measure` with `kind` set to `clearance` and the shaft and inner race IDs as `body` and `otherBody`. Expect `distanceMM` close to **0.08** and `overlapMM3` equal to **0**. The roller should still have **0.06 mm** clearance to each race.
4. Save to a new `.maccad` path with `maccad_save_document`. Reopen it to continue the [shaft and bearing exercise](solid-modeling.md#start-a-stepped-shaft-or-bearing-cartridge).

### Machine a grip or shaft through MCP

- Send `{"template":"Straight Knurl"}` to `maccad_new_document`. Set `flutes` to `54` and `grip_length` to `24 mm` with [a modeling plan](#preview-and-apply-a-modeling-plan). In `Diamond Knurl`, adjust `knurl_height` and `flank_draft` instead of `flutes`. Both templates finish with one active body. Read `document.bodies` in `maccad_get_model` for active solids. The manifest also records the diamond tools consumed by the five joins.
- Start `Precision Shaft` and set `seat_length` to `30 mm`. Call `maccad_list_configurations` with the document ID. Pass the ID of **Taper 7:24** as `configurationID` to `maccad_preview_configuration` with the document ID and current revision. Apply the ready plan. Only the taper changes. Measure the clearance between **Precision shaft** and **Snap ring** to check the **0.1 mm** gap.

## Refresh the Imperial through MCP

Use MacCad 0.22.0 and its matching examples for the contact-driven turret. Open disposable copies of [the turret and its cartridge](assembly-motion.md#link-all-six-imperial-cartridges) with `maccad_open_document`. Keep both open. The document handles below are session specific.

1. Call `maccad_list_assembly_links` on the turret. Keep the six `items`, their feature IDs, body IDs and placements. Each item reports `current`, `changed`, `closed` or `ambiguous`. On the cartridge, `parents` lists open designs that use it.
2. Read the cartridge manifest using `maccad_get_model`. Change the formula text of `cap_height` to `7.6 mm`, preserving the other definitions. Pass the complete parameter array to `maccad_set_parameters` with the cartridge handle and revision. Save it. Read the links again.
3. Call `maccad_edit_assembly_link` with the turret handle, its current revision and the new `source` object returned for the cartridge. Omit `featureID` to include all six occurrences.

```json
{
  "document": "<turret handle>",
  "revision": 64,
  "action": "refresh",
  "source": {"document": "<cartridge handle>", "revision": 15},
  "minimumMM": 0
}
```

4. Poll `maccad_plan_status` on the turret until the matching `planId` is ready. Inspect `results[0]` for `featureIDs`, `affectedFeatures`, `affectedBodies`, `shopSheets`, `reviewAssemblyDrawing` and `reviewManufacturing`. Require both `clearanceComplete` and `clearancePassed` for a clear result. Review `overlaps` and `shortfalls` when present. Use `maccad_review_changes` with `includeImages: true` for matching views.
5. Use `maccad_apply_plan` or `maccad_cancel_plan` with the turret handle and plan ID. A changed or closed source invalidates acceptance. Recheck the drive with `maccad_motor` using `action: "check"` and `samples: 61`. Inspect every sampled pose. Intervals between samples remain unchecked.
6. Call `maccad_export_assembly_project` with the turret handle, new revision and an absolute ZIP path. Both editable packages travel together. One `maccad_history` undo on the turret restores all six previous heads.

Use `action: "refreshParents"` on the source to start separate plans in every changed open parent. Supply only the source document handle, revision and optional clearance. Review each entry in `plans` using its own `document` and `planId`. Work outward through nested designs. No files are opened or saved by a refresh.

| Other `maccad_edit_assembly_link` actions | Arguments in addition to the receiving document and revision |
| --- | --- |
| `insert` | `source`, unique `name`, optional XYZ arrays `translationMM` and `rotationDegrees`. The six Imperial seats use [0, 0, 48] and Z rotations in steps of 60°. |
| `replace` | `featureID` and compatible `source`. Match multi-body parts by unique names or [review a changed set of solids](assembly-motion.md#repair-a-changed-set-of-solids). |
| `detach` | `featureID` only. Keep the snapshot and remove its source relationship. |

Run the [verification script](../Scripts/verify-imperial.py) from the root of the unzipped repository. Adjust the app path if you installed MacCad elsewhere.

```sh
MACCAD_BACKGROUND_TESTS=1 python3 Scripts/with-maccad-scratch.py \
  python3 Scripts/verify-imperial.py /Applications/MacCad.app/Contents/MacOS/MacCad
```

### Other Machine Builder workflows

- [Inspect a loaded transmission](mechanical-design.md#inspect-a-loaded-transmission) with `maccad_engineering`, `calculation: "transmission"` and `diagramFraction`. [Rank journal sizes](mechanical-design.md#rank-designs-across-operating-conditions) by passing `operatingCases` to `maccad_check_design` and `maccad_design_study`.
- [Scrub turning and milling](solid-modeling.md#simulate-through-mcp) with `maccad_simulate_stock`. Check stock, time, cost and contact warnings at the requested fraction.
- [Present a bearing](inspection-and-exchange.md#illustrate-and-present-a-bearing) with `maccad_set_body` finishes `groundSteel`, `amberGrease` and `frostedGlass`. Use the `interactive` and `illustration` presets with `maccad_studio`. In a visible document use `present`, `nextSlide`, `previousSlide` and `endPresentation`.
- [Animate an assembly](inspection-and-exchange.md#animate-the-camera-and-exploded-groups). Use `maccad_export_animation` with mode `stagedExplosion` for ordered separation and return or `storyboard` with optional `viewIDs` for travel through saved Studio views.

## Solve and check five-axis travel

For the other 0.29.0 tools, [nest a component](assembly-motion.md#build-a-subassembly) with `maccad_nest_component`, [export configuration drawings](#rebuild-product-families) with `maccad_export_configuration_drawings`, or [measure a tolerance stack](precision-inspection.md#predict-endplay-from-actual-faces) with `maccad_stack_analysis`.

Open a disposable [Galvani](../Examples/294%20Galvani%20Five-Axis%20Machining%20Center.maccad) and use its current revision on every `maccad_five_axis` call. The tool is also available in the motion and studio catalogs.

1. Call `inspect` to read the setup and tool center. To create a setup, first save a [compound rig](assembly-motion.md#set-up-a-machine) and pass `save` with `setup` and `preview: true`. The `axes` array gives five zero-based joint indices in X, Y, Z, A, C order. Repeat without preview to commit a single undoable change. Use `clear` to remove just the machine setup.
2. Call `forward` with `position` set to `{"x":476,"y":-34,"z":-14,"a":16,"c":85}`. Read `solution.workPoint` and `solution.workDirection` (unit vector toward the spindle). Pass those two fields to `inverse`. Inspect the alternatives, singularity and overtravel axes. Out-of-range solutions are diagnostics only.
3. Use `search` with the same point and direction, `seed` set to `{"x":450,"y":0,"z":35,"a":0,"c":0}`, and `gapMM` set to 0.5. For the cutter exercise, take `moving` from **Spindle tool** and `against` from **Impeller** plus **Low profile vise** in the manifest's exploded groups. Each list contains body IDs. Search checks straight moves in joint space in order of normalized travel cost. Only a clear trial can return `selected`. Pass its position to `show` and use `maccad_compound_motion` with `close` to restore the model.
4. Use `sweep` with those same lists and gap to check the saved axis path. A single entry in `positions` checks a static pose. Multiple entries check every intervening joint-linear move. Leave both lists out to compare different moving groups with one another and with stationary parts. Rigid pairs within a group are excluded. Touching counts as blocked, including intended contact.

5. Use `envelope` with `image: true` for top and front projections. Supply optional `positions` and `moving` to limit the path or bodies. The result includes `envelope.minimum` and `maximum` in mm, `occupiedCells`, and `upperVolumeMM3`. The 64 × 64 × 64 grid stores each Z column as a hexadecimal string at `columns[y * 64 + x]`. Bit zero starts at minimum Z. These cells bound the motion conservatively. Use `sweep` for a clearance verdict.

The sweep report bounds the swept region with a conservative box. Interval bounds reject separated solids before exact distances are needed. In unresolved intervals the solver subdivides using a bound on the maximum point travel. **Blocked** identifies a witness pair. **Inconclusive** means a limit was reached and clearance remains unproven. The report covers the listed bodies and the axis path with other channels parked. Use `Scripts/verify-galvani.py` to repeat the positive and negative controls.

## Rebuild product families

Read `maccad_list_configurations`. On Galvani, use `maccad_edit_configuration` with a `rows` array. Each entry has a name, an optional existing `configurationID`, and `values` (parameter name and formula). The optional `family` object holds `parentID`, an `inherited` array of parameter IDs, a unique `partNumber` and a string dictionary of `properties`. Omit the object to preserve it. An empty object detaches the row and clears family metadata.

A row's `options` replace its local choices. Each contains `target`, `kind` and a string `value`. For a component or feature, `if:` followed by a Number parameter ID reads its 0/1 value. Use `jointPosition` with a joint ID and degrees or mm, `patternCount` with a pattern feature ID and an integer, or `substitute` with an original component ID and a replacement component ID as the value. See the [design table exercise](solid-modeling.md#derive-a-family-of-assemblies).

Check the plan and apply it. Pass up to eight IDs to `maccad_compare_configurations` and review each diagnostic. Use `maccad_export_configuration_drawings` with the ordered `configurationIDs` and an absolute ZIP path. The manifest links each rebuilt variant to its drawings and bill of materials. The active configuration stays put.

### Scan Studio

**Field Fit.** [Try the Bronica gauge](field-fit.md). For each command below include the document ID and current revision. Edits default to preview. Repeat with `preview:false` to commit. Photo capture recomputes on each request.

- Check `status.objectCaptureAvailable`. Use `action:"photos"` with an absolute folder `path` and optional `masking:false`. Request `status` with `startPoint:0, pointCount:1000` to page through the positions. Units are provisional until calibration.
- Use `action:"calibrate",spanMM:95.37,picks:[12,28,41]` with your own zero-based landmarks and reading. Supply two picks for distance only or three for the XY frame. Omit picks and specify `axis:"x"` for the full X extent.
- On an unchanged copy of the Bronica recipe, use `action:"measureRim",useKitValues:true` to start with the applied kit dimensions. Explicit fields such as `clearanceMM:0.50` override them. Review the returned `scriptValues` or correct the issue in `scriptNotice`. This check does not run the script or change geometry. Use the script preview to inspect changes before applying them.
- On example 385 try `action:"measureRim",widthMM:95.37,heightMM:81.08,clearanceMM:0.35`. Optional `regionMinMM` and `regionMaxMM` restrict the bounds. The `rim` report includes questions, dimensions and correction values.
- Add `depthMM:10,cornerMM:8` to reproduce a corner collision despite matching spans. Read `rim.clearance.minimumMM` (negative means overlap), `pointMM` and the nearest inside edge `wallPointMM` in scan coordinates, `samples`, `observedDepthMM` and `condition` (`interference`, `uncertain`, `tight` or `clear`). To recover the nominal gap, repeat the request with `cornerMM` set to `maxRadiusForGapMM` when supplied. If absent, check the caliper sizes and selected region. `includeImage:true` marks the limiting point. This checks the CAD opening against sampled points over the full seat. The separate trial verdict covers the measured spans of the last print.
- Use `recordRim` with the same settings, `profile:"ETR PETG flat",designedMM:[96.07,81.78],actualMM:[95.87,81.68]`. Repeat `measureRim` with the profile and `useCorrection:true`. The expected opening is 96.27 × 81.88 mm. Use `clearRim` with the same profile to remove its history.
- Use `fieldGauge` or `fieldCap` with the same dimensions plus `cornerMM:3,depthMM:10,couponFraction:0.3,wallMM:2.4,floorMM:2.4`. Preview first. Commit in a separate study to avoid overlapping the existing cap.
- For an AR copy use `maccad_export_model` with `format:"usdz",tabletop:true`, an absolute output path ending in .usdz and optional `bodies`. The lowest vertex of the assembly rests on the ground.

Use `maccad_scan_studio` in the complete or `spatial` toolset. Start with `action: "status"` and the current document ID. The result lists the embedded scan, visible bodies, reading IDs, saved links and trial history. For every other action send the current `revision`. Edits preview by default. Send `preview: false` to commit and read the returned revision before the next operation.

In a new document, use the [Forma shoe](../Examples/references/360-shoe.obj) to create a test ring. These are tool arguments. Replace the path, document ID and revisions with the actual values. The first call replaces the current scan.

```json
{"document":"<id>","revision":0,"action":"load","path":"/absolute/360-shoe.obj","scale":1,"preview":false}
{"document":"<id>","revision":1,"action":"recognize","axis":"z","toleranceMM":0.2}
{"document":"<id>","revision":1,"action":"coupon","candidate":1,"depthMM":6,"couponFraction":0.25,"clearanceMM":0.25,"wallMM":2,"includeImage":true}
```

Confirm the first candidate is the 60 × 38 mm plate with four holes. Repeat the coupon call with `preview: false`. Pass its returned body ID to `maccad_export_model` as the only member of `bodies`, with `format: "stl"`, an absolute output path and the current revision. Select only the coupon so the original model is excluded.

| Goal | Actions and arguments |
| --- | --- |
| Inspect or clean | `load` from STL, OBJ, PLY or XYZ. `clean` applies `scale`, `noiseRadiusMM` and `minNeighbors` before `voxelMM`. `remove` drops the scan. |
| Combine observations | Load [the grip](../Examples/references/360-grip.xyz). Use `merge` with the [second file](../Examples/references/360-grip-second.ply), `sourceMM: [[10,5,14],[30,5,13],[10,25,9]]` and `fixedMM: [[0,0,12],[20,0,11],[0,20,7]]`. Inspect `alignmentRMSMM` before applying. |
| Recover native geometry | `recognize` accepts optional `regionMinMM` and `regionMaxMM`. Select a candidate with `canCreate` and repeat all fit settings with `reconstruct`, the one-based `candidate` and `depthMM`. |
| Fit new geometry | Use `sleeve` or `pocket` on a plate or cylinder. Add `floorMM` for a pocket. Use `cover` for an axial offset from a bicubic surface. Pass `wallMM` and per-side `clearanceMM`. |
| Link dimensions | `link` creates or replaces a length `parameter` from a scan `axis` or a photo `measurementID` plus `offsetMM`. Use that name in a feature formula. Preview `refresh` to examine `changesMM`, `featureNames` and rebuilt `bodyIDs`. Include a parameter name to refresh one link. `unlink` by name or `parameterID` retains its current value. |
| Check fit | `fit` uses a visible `bodyID`, `toleranceMM`, `uncertaintyMM`, `insertionMM` (initial offset) and `steps` (1–128). Request `includeSamples` for coordinates and distances or `includeImage` for the native plot. Limit work with `sampleLimit` (default 10,000, maximum 40,000 and 500,000 sample-station pairs). Inspect `signed`, `patches`, `path` and `worstMM`. |
| Correct a prototype | `record` takes positive `targetMM` and `measuredMM` for one gap. Set `useCorrection: true` on a new design or coupon to add the last target minus the reading to the clearance. `resetTrials` clears this study’s measurements. |

Read the [measurement limits](scan-studio.md#interpret-the-fit) before treating a sampled result as evidence of fit. Run `python3 Scripts/with-maccad-scratch.py python3 Scripts/verify-scan-studio.py` against a local Debug build to exercise all six stages in disposable documents.
## Script Studio

Start a full session or use `--mcp-mode headless --mcp-tools scripting`. Every `maccad_script_studio` call requires the document handle and current revision. Read [the Python API](python-api.md) for source syntax. [Fabrica](fabrica.md) is a ready-made exercise.

1. Open a disposable copy of example 384 with `maccad_open_document`. Call `document` to read its saved generator. For a new, empty document use `load` with `name` set to `Fabrica`.
2. Send this preview, replacing the document handle and revision with the ones just returned.

```json
{
  "document": "<handle>",
  "revision": 1,
  "action": "preview",
  "values": [{"name": "centers", "value": 900}, {"name": "finish", "value": 2}],
  "includeImage": true
}
```

3. Inspect the two images, log and change report. A blank starting document yields one image. When `canApply` is true, use `action` set to `apply` with just the document, revision and returned `reviewID`. Use `cancel` to discard it. Check the new revision with `maccad_check_assembly` and save the model separately.
4. Try `study` with `driver` set to `centers` and `samples` set to `[600,710,900]`. Compare valid summaries by volume. The study leaves the document unchanged. Preview the chosen value again to obtain a fresh review.

| Action | How to use it |
| --- | --- |
| `status`, `list` | Read detected interpreters, available tools, controls, log and review state. |
| `interpreter` | Set `python` to one of the returned `interpreters` paths for this session. Preview again to see `pythonVersion`. Scripts cannot supply their own executable. |
| `document`, `load` | Reset to the document generator or load a named tool for insertion. Read the returned source before previewing. |
| `preview` | Optionally send new `source` or a replacement list of numeric `values`. Choice indexes start at zero. Supply `stopLine` to inspect a partial result. Review `errorLine`, `status` and the feature ID to source line map. A partial run cannot be applied. |
| `install`, `remove` | Manage a named tool in the local library. Install uses the current source or supplied `source`. Replacing one needs explicit `replace` set to true. |
| `record`, `stop` | Surround supported native edits with these calls. Update the revision after each edit. Stop returns editable Python. Review warnings before replaying in a fresh project. |
| `batch` | Supply 1–32 absolute `files` paths to saved packages, an existing `destination` directory and `formats` chosen from `step`, `stl`, `pdf`, `png` and `report`. Read each result and output path. Export success is separate from the report’s interference verdict. |

Use [the headless verification script](../Scripts/verify-fabrica.py) for a complete example.
