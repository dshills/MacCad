# My Workshop

[MacCad](../README.md) · [Open Officina Flywheel](../Examples/367%20Officina%20Flywheel.maccad) · [Print Studio](print-studio.md) · [Design Checks](assembly-motion.md#review-design-checks) · [MCP](#check-a-design-through-mcp)

Can you build a flywheel with the hardware in your drawer? A workshop brief pairs a project goal with limits for the finished assembly and a copy of your equipment and supplies. Try the change below before ordering parts.

[![Officina Flywheel with a perforated rotor and an M6 axle](../Examples/screenshots/367-officina.png)](../Examples/367%20Officina%20Flywheel.maccad)

## Find the missing washer

1. Open **Help → Example Gallery → 367 Officina Flywheel**. Choose **Model → My Workshop**. The **Design brief** sets a mass limit of 165 g and a parts budget of USD 5. The six bodies weigh about **139.4 g** at the saved solid densities and total **USD 3.72** at the example prices. At 8 mm³/s the two PLA solids represent **3.52 hours** of continuous extrusion.
2. In **Inventory**, change the quantity beside `M6-W` from **2** to **1**. The **Hardware** check identifies the shortage. Choose **Apply Brief** to keep the change in the document.
3. With automatic design checks on, open the **Workshop** status in the inspector to see why the design falls outside the limits. Choose **Edit → Undo**. The two washers are available again.
4. Reopen **My Workshop**. In **Equipment**, set the usable printer volume to **80 × 80 × 80 mm**. The 100 × 88 mm plinth no longer fits in any right-angle orientation. The wheel still fits. Choose **Cancel** to keep the original printer.

## Keep several workshops

In **Equipment**, turn on **Attach**, name the workshop and list available tools, one per line. Enter usable build dimensions after subtracting your printer margins, average extrusion flow, machining capability and saw kerf. In **Inventory**, enable just the categories you want to check. Enter a material per line. For hardware and bar stock, use the same codes as **Purchasing & Cut List**.

Choose **Local Presets → Save Equipment & Inventory** to reuse that setup in other projects. This immediately saves a preset on this Mac. Choosing a preset copies it into the draft. **Apply Brief** includes the attached profile and inventory in the document, visible to anyone you share it with. Save the document to keep it. Later changes to a preset leave existing documents alone.

Use **Clear Brief** to remove the project requirements and attached copy together. The local preset and separate Design Checks stay in place.

## Read the checks

A pass covers the checks you set. **Needs review** means evidence is missing or a stock layout is unresolved. **Outside limits** identifies a mismatch. The project goal is a label for people and AI clients. Set measurable limits explicitly.

| Check | What MacCad tests |
| --- | --- |
| Mass and size | All active bodies, including hidden parts, in the assembled pose. Set densities for every part. Size follows world X, Y and Z. |
| Budget | All quoted line prices in USD, including make and cut items. A group of bought solids counts once. Partial pricing can prove an overrun but cannot prove the project is within budget. |
| Printer | Each made or unassigned part’s bounding box against the usable printer volume with right-angle turns. Extrusion hours use solid volume divided by flow. Review actual placement, supports and infill in [Print Studio](print-studio.md) and a slicer. |
| Tools and tolerance | Required tool names against the attached list, and workshop capability against the requested ± tolerance. Check actual fits and machining results separately. |
| Materials and hardware | Purchasing material for made and cut items, plus quantities for bought items by code. Names and codes ignore case. An enabled, empty category means nothing is available. |
| Cut stock | Length and rectangular section against matching bar stock. The longer section edge can swap places with the shorter edge. MacCad fits the longest pieces first with one kerf between cuts. If another arrangement might work, review the layout. |

For moving clearances, removal and parameter limits, add [saved design checks](assembly-motion.md#review-design-checks). A workshop pass alone cannot establish structural safety or manufacturing readiness.

## Check a design through MCP

Use the [MCP connection guide](mcp.md#connect-a-client). Replace `<document>` and the revision number with the current values. Request `maccad_design_brief` with `{"document":"<document>","workshop":true}`. The response includes the saved `workshop` when present and a `buildability` report for all active bodies, independent of the body search filter.

For a quick experiment, send this to **`maccad_check_buildability`**. This proposed brief temporarily replaces all saved workshop limits for this check.

```json
{
  "document": "<document>",
  "revision": 1,
  "brief": {
    "title": "Flywheel on a compact printer",
    "budgetUSD": 3,
    "printMadeParts": true,
    "profile": {
      "name": "Compact bench",
      "printerMM": [80, 80, 80],
      "flowMM3S": 8,
      "hardware": [
        {"code": "M6-N", "quantity": 1},
        {"code": "M6-25", "quantity": 1},
        {"code": "M6-W", "quantity": 1}
      ]
    }
  }
}
```

Inspect `buildability.checks` for the budget, printer and hardware failures. Each entry includes a state, explanation and relevant body IDs where available. Omit `brief` to check the saved one. Add `planId` for a ready proposal or `studyID` and `index` for a study row.

- **`maccad_set_design_brief`** takes the same document, revision and brief with `"action":"replace"`. Use `"action":"clear"` without a brief to remove it. Each change is undoable. Use the returned revision for the next check.
- **`maccad_workshop`** takes a document and `action`. Use `list` for preset names, `get` or `delete` with a `name`, or `save` with a `profile` object. Replacing a local preset requires `"overwrite":true`. To use a preset with either brief tool, pass `profileName` instead of embedding `brief.profile`.
- For bar stock, a profile might include `"stock":[{"code":"AL20","quantity":2,"sizeMM":[600,20,10]}],"kerfMM":2`. The dimensions are length, width and thickness in millimetres. Match `AL20` to the part’s cut procurement code.
