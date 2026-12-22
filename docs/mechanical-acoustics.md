# Mechanical Acoustics · Tune Armonia

[MacCad](../README.md) · [Armonia model](../Examples/335%20Armonia.maccad) · [Listen to the six-second phrase](assets/335-armonia.wav) · [MCP guide](mcp.md)

[![Armonia’s steel comb and bronze rim on a walnut sound box](../Examples/screenshots/335-armonia.png)](../Examples/335%20Armonia.maccad)

Fifteen steel tines span two octaves. Each has its own editable length. The [sample recording](assets/335-armonia.wav) plays a rising phrase followed by a chord. MacCad measured the modeled tines to generate all sixteen strikes.

## Hear a shorter tine

1. Open **Help → Example Gallery**, search for **335 Armonia** and recall **Comb** in Saved Views. Find the red jewel above the fourth tine from the left.
2. Choose **Model → Mechanical Acoustics…**. Select **Clamped tine**, **Steel** and **Tine A4**. Leave **Held by clamp** at 0 mm. Only the free portion of the tine is modeled as this body. Choose **Strike** to hear 440 Hz.
3. Enter **493.883** in **Target (Hz)**. Choose **Hear target** to compare the higher note. The recommended free span is about **40.632 mm**. **Try dimensions** copies that number into a manual estimate, leaving the part unchanged.
4. Close the sheet. In **Model → Parameters…**, change `span_a4` from about **43.048** to **40.632 mm**. Preview and apply. Select **Tine A4** in Mechanical Acoustics again. The new estimate reads **493.88 Hz**, near B4. Undo after closing the sheet to restore A4.

![The red marker above Tine A4](screenshots/335-comb.png)

## Choose the mounting

![Estimate for a manual 40 mm free span with the target length for A4](screenshots/335-panel.png)

| Mounting | Manual dimensions | Measuring a body |
| --- | --- | --- |
| Free bar | Length and bending thickness | Longest and thinnest dimensions of a rectangular blank |
| Clamped tine | Free length and bending thickness | Longest length less the portion inside the clamp, and the thinnest section |
| Bell rim | Mean diameter and radial wall thickness | Outer diameter and axial height from the bounds of a round ring, then inner diameter from its volume |

Try **Bell rim**, **Bronze** and **Bronze rim** on Armonia. The mean diameter is 46.8 mm and the wall is 1.2 mm. Change the material to hear how it affects the predicted pitch. The material in this sheet is separate from the appearance of the body.

Use single, uniform, axis-aligned solids in their original modeling coordinates. The geometry checks screen for suitable stock but cannot identify every cut, rotated part or compound shape. For irregular parts choose **Manual** and estimate an equivalent section. The length or mean diameter must be at least ten times the thickness.

**Save WAV…** writes a four-second strike at 48 kHz in 16-bit mono PCM. Audio supports fundamentals from 20 to 16,000 Hz. Higher modes at 20 kHz and above are omitted.

## Reproduce the experiment through MCP

Use the `motion` or `studio` catalog. Read the document handle, revision and body IDs from the current model. Call `maccad_acoustics` with `action` set to `analyze` to inspect a resonator or `tune` to calculate a new length.

```json
{
  "document":"ID", "revision":1, "action":"tune",
  "kind":"tine", "material":"steel", "body":"A4-BODY-ID",
  "targetHz":493.883
}
```

The response includes `frequencyHz`, `note`, `modesHz`, `tunedLengthMM`, `changeMM` and `tunedHz`. To make the edit, pass the complete parameter list to `maccad_set_parameters` with only `span_a4` changed. Analyze the same body at the new revision. For a manual estimate replace `body` with `lengthMM` and `thicknessMM`. Use `clampMM` only with a tine body.

Send `export` with an absolute WAV path. A single resonator at the top level produces one strike. For a phrase, put each resonator inside `notes`. Replace the illustrative path and IDs before sending.

```json
{
  "document":"ID", "revision":1, "action":"export",
  "path":"/absolute/path/Armonia.wav", "duration":4,
  "notes":[
    {"seconds":0, "kind":"tine", "material":"steel", "body":"A4-BODY-ID"},
    {"seconds":0.5, "kind":"bar", "lengthMM":100, "thicknessMM":1},
    {"seconds":1, "kind":"bell", "material":"bronze", "body":"RIM-ID", "strength":0.5}
  ]
}
```

Exports are silent on the host. Use up to 2,048 strikes within a clip of 0.01 to 60 seconds. Equal timestamps form a chord. Strength ranges from 0 to 1. An existing destination requires explicit `overwrite: true`. The [verification script](../Scripts/verify-armonia.py) exercises the complete phrase, compares pitches, edits the disposable copy and reopens it.

## What the estimates cover

The bar and tine calculations use the first three flexural modes of a uniform rectangular beam. For a fixed thickness and material, halving the span quadruples the fundamental. **Bell rim** uses four in-plane modes of a thin circular ring. It does not model a bell shell. The five material presets use nominal stiffness and density. The audio sums damped oscillators with an illustrative impact envelope. Actual pitch and decay also depend on mounting stiffness, shape, coupling to the case and the surrounding air. Check a physical prototype before cutting final stock.
