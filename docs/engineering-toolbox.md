# Engineering Toolbox

Start with a part and a question. Which checks can I run on this bearing seat? How do I turn this assembly into a drawing? **Model → Engineering Toolbox…** suggests a starting point from your selection and shows what each command produces.

![Engineering Toolbox showing Precision Inspection for the selected Galileo pier barrel](screenshots/galileo-toolbox.png)

## Inspect Galileo’s pier

1. Open [Galileo Observatory Mount](../Examples/383%20Galileo%20Observatory%20Mount.maccad). Select **Pier barrel** in the navigator, then open **Model → Engineering Toolbox…**.
2. Look for **Body · Pier barrel** and **Precision Inspection** under **Check**. The detail pane shows the original menu path, what the tool does and corresponding MCP commands.
3. Choose **Open Precision Inspection**. Review the circular rims and find the nominal **148 mm** outside diameter on the barrel. A nominal value describes the model. Measured results require inspection readings.
4. Return to the toolbox and search **clearance**. Open **Engineering Review** to investigate how parts meet. To try a different finish while preserving the geometry, follow [Compare revisions](revision-history.md).

| Group | What you can do |
| --- | --- |
| **Design** | Sketch, edit dimensions, explore alternatives, trace dependencies or fit fasteners. |
| **Check** | Open **Engineering Dashboard**, inspect interference, investigate fits or run a structural study. |
| **Make** | Screen machining limits, check a printer’s build volume or exchange STEP solids. |
| **Document** | Prepare a shop drawing, verify PDF callouts, export a parts list or compare revisions. |

Search spans all four groups. Try **PDF**, **bearing** or **3MF**. Select a group to clear the search. Commands marked **Needs setup** explain the missing prerequisite when selected. Enable **Ready only** to hide them. Ready means the command can open. Run its checks before relying on a design.

## Discover tools through MCP

Call `maccad_engineering_toolbox` with the open `document` handle. Optional filters include `group` (`design`, `check`, `make` or `document`), `search` and `readyOnly`. For example, select the barrel and pass the following arguments after replacing the handle.

```json
{"document":"<handle>","group":"check","search":"tolerance","readyOnly":true}
```

Look up the returned `recommended` ID in `entries`. Each entry includes its native menu, output, prerequisites, readiness and corresponding `tools`. The tool list follows the active MCP catalog. Restricted catalogs can omit operations or entire workflows. This read leaves the model and selection unchanged. Invoke a listed tool separately with its own arguments. For example, send the returned `revision` and selected `body` with the handle to `maccad_precision` to inspect rims.

[Using MCP](mcp.md) · [Getting started](getting-started.md)
