# Compare revisions

Try a cobalt finish on the [Galileo Observatory Mount](../Examples/383%20Galileo%20Observatory%20Mount.maccad). Compare it with the white original, keep both versions and tell an agent which dimensions matter.

![Galileo's white and cobalt finishes in Design History, with the session timeline and split view](screenshots/galileo-history.png)

## Keep the footprint, change the finish

1. Open a working copy of Galileo. Select **Pier barrel**. Choose **File → Design History… → Changes**, then **Keep Intent**. Choose the barrel under **For**, enter “Keep the pier diameter and the bolt pattern,” and choose **Add Note**. Close the popover and choose **Done**.
2. With the barrel selected, choose **Appearance → Cobalt Metallic** in the inspector. In the illustration, the other white shells also received the same finish through MCP.
3. Reopen **Changes**. **From** starts at the previous available revision and **To** at the current one. Move the **Split** divider across the pier or choose **Side by Side**. Look for **Finish** in the body changes and a volume difference of **0 mm³**. Both views share a camera. Hidden bodies count in the totals but stay hidden in the images.
4. Choose **Save From…**, name the original **White pier** and save it. In **Snapshots**, select **White pier**, enter **Cobalt pier**, enable **Branch from selection** and choose **Save Branch**. Return to **Changes** to compare the two named versions in either order.
5. To edit the white version independently, choose it under **From** and click **Restore From as Copy**. Save the new untitled document under another name. The cobalt model stays open and unchanged.

The session list identifies manual and MCP edits, including Undo and Redo. Choosing a row changes **From** without moving the Undo cursor. Undo itself creates a new revision. A new edit after Undo drops the redo path. A **Summary only** row has lost its editable state. Save important revisions as [local snapshots](getting-started.md#compare-and-restore-designs) before closing the document.

**Keep Intent** notes last for this open session. They can cover the whole design, a selected body or feature, or a named parameter. A renamed parameter keeps its note. If the original target disappears, the note shows **missing** even if another part takes its name. Notes are advisory. Use a parameter lock to enforce a dimension.

## Follow along through MCP

Send the open window’s `document` handle on each call. Use the latest live `revision` from `maccad_changes` for every other operation below, even when inspecting older versions.

| Tool | How to use it |
| --- | --- |
| `maccad_changes` | First read without a cursor. Then pass the returned `sessionID` and last live revision as `sinceRevision`. Read `selection` and `preservationNotes` every time, even if `changes` is empty. |
| `maccad_preserve_intent` | Supply `action: "add"` and `note`. Optionally specify a `body` ID, `feature` ID or `parameter` name. Use `action: "remove"` with `noteID` to remove an MCP note. Only the user can remove a manual note. |
| `maccad_compare_revisions` | Supply one of `fromRevision` or `fromSnapshotID`. Optionally give `toRevision` or `toSnapshotID`. The default destination is the current design. Set `includeImages: true` for matched PNGs in From, To order when both have visible solids. In `comparison`, `snapshot` means From and `current` means To. |
| `maccad_save_revision` | Choose a `sourceRevision` from `availableRevisions` and a `name`. To branch, include the parent snapshot’s `parentID` and optionally a `rationale`. Use the returned `snapshotID` with `maccad_restore_snapshot_copy` to open the independent model. |

The journal returns up to 128 recent commits to the model, oldest first, with up to 40 changed parameter, body and feature records per commit. A `truncated` entry omits some records. When `gap` is true, the cursor predates the available history. Refresh the model with `maccad_get_model` before deciding what to edit. After reopening a document, start a fresh cursor. A stale session ID is rejected. Selection changes and edits to the 32 session notes (300 characters each) do not advance the model revision.

[More MCP workflows](mcp.md) · [Getting started](getting-started.md)
