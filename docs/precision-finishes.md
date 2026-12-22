# Precision finishes · Two dials in miniature

[MacCad](../README.md) · [Body and face finishes](solid-modeling.md) · [MCP guide](mcp.md)

## Belladonna · A pocket watch with a hinged cover

[![Belladonna’s recessed flower and ruby](../Examples/screenshots/327-belladonna.png)](../Examples/327%20Belladonna.maccad)

1. In **Help → Example Gallery**, open **327 Belladonna**. Recall **Petals** from Saved Views. The cover has 16 petal pockets, each cut 0.64 mm deep, with recessed enamel, fine gold veins and a central ruby.
2. Open **Model → Parameters…**, change `ruby_diameter` from **6.5 to 5 mm**, preview and apply. The dark ring around the ruby grows wider.
3. In the body list select **Ruby table**. Under **Appearance**, choose **Precision → Hairline Silver**. Turn the light in Photo Studio. The new table reflects a narrow strip of light. Try **Custom Finish… → Surface → Satin**. Set **Grain direction** to **36°** and increase the grain size for longer visible striations.
4. Recall **Hinge** and run **Compound Motion** to **150°**. The lid swings away to reveal the hands. The dial and the opening sequence share one input for this display study.

![Close-up of the recessed petals](screenshots/327-petals.png)

![Hinge at a 150° crank angle, with the cover open 108°](screenshots/327-hinge.png)

## Venezia · An enamel wind rose

[![Venezia, a compass rose on walnut](../Examples/screenshots/329-venezia.png)](../Examples/329%20Venezia.maccad)

Open **329 Venezia**, recall **Sunrise** and change `sun_diameter` from **12.5 to 10 mm**. The engraved center shrinks inside its rim. Try **Precision → Hairline Silver** on **Solar face**. Switch the large **Lagoon enamel** disc from **Midnight Glaze** to **Emerald Glaze**. Both finishes let the engraved backing show under a smooth top reflection. Recall **Marquetry** to examine the varnished case.

![View across the enamel and center of the wind rose](screenshots/329-sunrise.png)

![An enamel star, brushed steel and polished walnut at close range](screenshots/329-marquetry.png)

## Choose a finish

Select the body first, then choose **Material Library** or **Appearance**. To finish only a single face, select it and choose **Finish Selected Face…**. Use **Custom Finish…** to tune **Surface**, color, grain size, metallic response and roughness.

| Precision preset | Custom surface | Look for |
| --- | --- | --- |
| Satin Steel | Satin | A directional reflection across the brushed grain |
| Hairline Silver | Hairline | Narrower tool marks, broken by occasional scratches |
| Engine Turned Gold | Guilloche | Curved cuts catching light on a dial |
| Emerald Glaze, Midnight Glaze | Glaze | Light passing into a colored layer, reflecting from the patterned backing and meeting a clear highlight |
| Piano Walnut | Lacquer | Undulating wood grain beneath smooth varnish |

Rotate **Grain direction** on Satin, Hairline and Lacquer. Grain size runs from 0.25× to 8×. Very fine marks fade when they become too small to resolve. Use **Photo Studio** with reflections on and move the key light around the part to see the changing highlights.

The glaze simulates a translucent coating over a built-in reflective backing. The complete finish is opaque at its default setting. Reduce **Opacity** on a custom body finish for visibility through the entire solid. These finishes change shading only. They do not change model dimensions, mass, STL geometry or cut depth. The petal pockets on Belladonna are separate solid modeling operations. The watch is an illustrative motion study. No working escapement or mechanical clearance is implied.

## Apply finishes through MCP

Use `maccad_set_body` with the current document handle, revision and body ID. This example changes the ruby or sun to a brushed cool silver. Replace the IDs and revision before sending it.

```json
{
  "document":"ID", "revision":1, "body":"BODY_ID",
  "customFinish":{
    "hex":"#B5BCC6", "texture":"satin", "grainAngleDegrees":36,
    "grainScale":1.8, "roughness":0.32, "metallic":0.93
  }
}
```

Choose a preset instead by replacing `customFinish` with `"appearance":"hairlineSilver"`. The other preset IDs are `satinSteel`, `engineTurnedGold`, `emeraldGlaze`, `midnightGlaze` and `pianoWalnut`. The additional custom texture IDs are `hairline`, `guilloche`, `glaze` and `lacquer`. Read the result in `maccad_get_model` under `manifest.bodies`. Recall the saved view with `maccad_saved_view` and use `maccad_export_image` with `subject:"studio"`.

[Generate both studies and verify size, color, grain direction, undo and reopening on copies](../Scripts/verify-precision-finishes.py).
