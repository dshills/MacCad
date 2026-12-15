# Mechanical design

[MacCad](../README.md) · [MCP connection](mcp.md#connect-a-client) · [Fit a coupling](mcp.md#fit-a-coupling-to-two-shafts)

## Build a bearing cartridge

[Atlas Bearing Cartridge](../Examples/README.md#236-atlas-bearing-cartridge) carries a hollow spindle on two opposed bearings. Open a copy in the development build, recall **Front bearing** and change `front_wall` from 7 to 8 mm. The larger carrier cuts into its neighbors. Run the assembly interference check to locate six intersections. Undo to restore the original fit.

[![Native Atlas cartridge](../Examples/screenshots/236-atlas-cartridge.png)](../Examples/236%20Atlas%20Bearing%20Cartridge.maccad)

### Fit a bearing through MCP

1. In the development build, use the full or `motion` tool catalog. Call `maccad_mechanical_catalog` with `{"boreMM":40,"query":"angular"}`. Inspect mounting limits, single-bearing ratings and the manufacturer link.
2. Start with a 40 mm cylindrical journal at least 27 mm long. From `maccad_get_topology` copy the selector for the full circular outside edge at one end. Pass it as `shaftEnd` to `maccad_insert_mechanical_part` with `document`, `revision`, `code:"7208BW"`, `insetMM:9` and `part:"detailed"`. The center is 18 mm in from that end. Alternatively, supply `centerMM` and `axis` (x, y or z) directly. Placement captures the current position.
3. Inspect the report. Repeat with `preview:true`, wait for `maccad_plan_status` to become ready, then call `maccad_apply_plan`. Each insert checks for intersections with existing bodies, including hidden ones.
4. Use the new revision and same placement with `part:"housing"`, `wallMM:7`, `radialClearanceMM:0.02` and `prefix:"front"`. Inspect the 80.04 mm seat. The shoulder faces the negative axis. Set `reverse:true` to swap ends. Preview and apply again. The carrier wall, gap, bearing OD and depth are editable in **Model → Parameters…**.

Use `envelope` (default) for a single solid or tilted shaft. Use `detailed` on a principal axis to see separate rings and rolling elements. The angled shoulders indicate orientation. Ball size, count, internal profiles and mass are illustrative. Use the envelope for obstruction checks where the missing cage would matter. Check fits, lubrication, preload and load sharing separately.

### Bearing sources

NSK nominal bore × outside diameter × width in mm. Each record also returns minimum shaft abutment diameter, maximum housing abutment diameter and maximum fillet radius. Check the linked drawing for additional restrictions, including maximum shaft abutment where specified.

| NSK designations | Dimensions |
| --- | --- |
| [6200](https://www.nsk.com/engineering/6200-apn.html) | 10 × 30 × 9 |
| [6202](https://www.nsk.com/engineering/6202-apn.html) | 15 × 35 × 11 |
| [6203](https://www.nsk.com/engineering/6203-apn.html) | 17 × 40 × 12 |
| [6204](https://www.nsk.com/engineering/6204-apn.html) | 20 × 47 × 14 |
| [6205](https://www.nsk.com/engineering/6205-apn.html) | 25 × 52 × 15 |
| [6207](https://www.nsk.com/engineering/6207-apn.html) | 35 × 72 × 17 |
| [6208](https://www.nsk.com/engineering/6208-apn.html) | 40 × 80 × 18 |
| [7208BW](https://www.nsk.com/engineering/7208bw-apn.html) | 40 × 80 × 18 |
