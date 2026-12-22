# Materials and lighting

[All examples](../README.md) · [Find by task](../by-task.md)

Move the light, adjust reflections and compare finishes.

| Model | Model | Model |
| --- | --- | --- |
| [60 Iris Reflection Bench](#60-iris-reflection-bench) | [89 Mensa Prism Bank](#89-mensa-prism-bank) | [94 Caph Light Wells](#94-caph-light-wells) |
| [121 Mirach Shadow Theater](#121-mirach-shadow-theater) | [177 Syrma Trim Rotor](#177-syrma-trim-rotor) |

### 60 Iris Reflection Bench

[![Front view with a plain lower mirror](../thumbnails/60.jpg)](../screenshots/60-iris-one.webp)

**Advanced** · [Model package](../60%20Iris%20Reflection%20Bench.maccad)

[Photo Studio](../../docs/inspection-and-exchange.md#photo-studio) · [Isometric setup](../screenshots/60-iris-bench.webp)

| One bounce | Two bounces |
| --- | --- |
| [Front view with a plain lower mirror](../screenshots/60-iris-one.webp) | [Four colored rings reflected through both steel mirrors](../screenshots/60-iris-two.webp) |

Open **Saved Views → Bench** to see the target behind the upper mirror. Recall **One bounce**, then **Two bounces**. The camera stays fixed. The lower mirror now shows all four target rings via the upper mirror. In **Photo Studio**, switch back to **1 Bounce** to hide the rings again. This exercise requires Metal ray tracing from render shaders.

### 89 Mensa Prism Bank

[![Sixteen narrow brass passages below the upper flange](../thumbnails/89.jpg)](../screenshots/89-mensa-narrow.webp)

**Intermediate** · [Model package](../89%20Mensa%20Prism%20Bank.maccad)

[Guided polygon lofts](../../docs/solid-modeling.md#guide-a-polygon-loft) · [MCP](../../docs/mcp.md#loft-along-a-guide-and-shell-a-solid)

| 7 mm radius | 14 mm radius |
| --- | --- |
| [Sixteen narrow brass passages below the upper flange](../screenshots/89-mensa-narrow.webp) | [Wider hexagonal passages between the same flanges](../screenshots/89-mensa-wide.webp) |

Change **Parameters → prism_radius** from **7 mm** to **14 mm**. At **Z = 45 mm**, each hexagon doubles in width toward the left. Its right vertex stays on the guide, and both ends still line up with their ports.

### 94 Caph Light Wells

[![Pale samples seated in copper and blue wells](../thumbnails/94.jpg)](../screenshots/94-caph-direct.webp)

**Advanced** · [Model package](../94%20Caph%20Light%20Wells.maccad)

[Bounce color between parts](../../docs/inspection-and-exchange.md#bounce-color-between-parts) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| Direct light | Color bounce |
| --- | --- |
| [Pale samples seated in copper and blue wells](../screenshots/94-caph-direct.webp) | [Warm and cool light on the pale samples](../screenshots/94-caph-bounce.webp) |

On a Mac with ray tracing, recall **Direct light** in **Saved Views**. Raise **Color Bounce** to **100%**, or recall **Color bounce**. Look at the pale rings around the brass inserts. Their tint changes with the surrounding metal.

### 121 Mirach Shadow Theater

[![A perforated mask above a plain reflection of the screen](../thumbnails/121.jpg)](../screenshots/121-mirach-plain.webp)

**Intermediate** · [Model package](../121%20Mirach%20Shadow%20Theater.maccad)

[Shadows in reflections](../../docs/inspection-and-exchange.md#reflections-and-shadows) · [MCP](../../docs/mcp.md#render-a-native-studio-image)

| Unshaded reflection | Projected letters |
| --- | --- |
| [A perforated mask above a plain reflection of the screen](../screenshots/121-mirach-plain.webp) | [The 49 points of light spell CAD in the lower mirror](../screenshots/121-mirach-lit.webp) |

On a Mac with Studio ray tracing, recall **Unshaded reflection**. In **Photo Studio**, turn on **Shadows in Reflections** or recall **Projected letters**. Light passes through 49 holes in the mask onto a screen at the back. The polished steel base shows **CAD** in dots. Look at the A in the mask to see how the model accounts for the mirror.

### 177 Syrma Trim Rotor

[![A vented rotor with seven blue inserts and one heavier red insert on a gold-trimmed rim](../thumbnails/177.jpg)](../screenshots/177-syrma.webp)

**Advanced** · [Model package](../177%20Syrma%20Trim%20Rotor.maccad)

[Saved densities](../../docs/inspection-and-exchange.md#measure-with-saved-densities) · [MCP](../../docs/mcp.md#measure-with-saved-densities)

**Try the [turned finishes](../../docs/solid-modeling.md#solid-appearance).** In the body inspector set **Web** to **Turned Steel**, **Collar** to **Turned Brass** and **Arbor** to **Turned Aluminum**. Recall **Trim station**, choose **Preset → Gallery**, enable ray tracing and set **Light Rotation** to **−24°**. Rotate the lights and watch the highlights sweep around the shaft while the circular tool marks stay in place.

[Syrma in Photo Studio with steel tool marks around the web and a bright brass collar](../screenshots/177-syrma-turned.webp)

**Check the balance with saved densities.**

1. Open a copy and recall **Trim station**. All eight inserts have the same shape. The red one has a higher saved density.
2. Choose **Measure → Mass Properties**, **Scope → Visible** and **Density → Saved**. With all **35** bodies visible, the rotor weighs **0.602230 kg**. Its center of mass is **0.954 mm** off the shaft axis in +X.
3. Under **Edit body**, choose **Trim insert**. Change **7800** to **2700 kg/m³** and choose **Save**. The rotor loses **11.049 g** and X and Y return to zero within rounding. The red finish stays in place. Use **⌘Z** to compare.
