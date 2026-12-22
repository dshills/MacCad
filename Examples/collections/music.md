# Mechanical music

[All examples](../README.md) · [Find by task](../by-task.md)

Tune a belt drive, time the hammers and play a mechanical score.

| Model | Model | Model |
| --- | --- | --- |
| [266 Orfeo Music Box](#266-orfeo-music-box) | [332 Fortuna Flywheel](#332-fortuna-flywheel) | [333 Ruggiero Belt Drive](#333-ruggiero-belt-drive) |
| [334 Campanella](#334-campanella) | [335 Armonia](#335-armonia) | [336 Orfeo II](#336-orfeo-ii) |
| [337 Bellagio](#337-bellagio) |

### 266 Orfeo Music Box

[![Orfeo’s pinned brass drum above the steel comb, with a hand crank and a lacquered case](../thumbnails/266.jpg)](../screenshots/266-orfeo.webp)

**Advanced** · [Model package](../266%20Orfeo%20Music%20Box.maccad)

[Tines view](../screenshots/266-tines.webp) · [Program the barrel](../../docs/solid-modeling.md#program-a-wrapped-pattern) · [Edit through MCP](../../docs/mcp.md#program-a-wrapped-pattern)

Recall **Orfeo** on a copy. Return to Model, select the final **Wrap** and choose **Model → Wrap on Cylinder or Cone… → Pattern**. Choose **Restore all** and change **Phase per row** from **9° to 0°**. Preview and apply. The 70 staggered pins become 120 pins in straight ranks. This is an editable mechanical study, with no audio playback.

## The Sound of Mechanics

Choose **Mechanical Music** in the Example Gallery. [Watch Bellagio play](../videos/337-bellagio.mp4) or use the six studies below to change the machine.

### 332 Fortuna Flywheel

[![332 Fortuna Flywheel](../thumbnails/332.jpg)](../screenshots/332-fortuna.png)

**Advanced** · [Model package](../332%20Fortuna%20Flywheel.maccad)

Open **Model → Connected Drive… → Dynamics**. Choose **Calculate** and scrub to 2 s. Choose **Done**, then increase `weight_diameter` from 10 to 18 mm in **Model → Parameters…**. Repeat the study. The great wheel slows from about 160 to 150 rpm at cutoff.

[Guide](../../docs/dynamic-drive.md)

### 333 Ruggiero Belt Drive

[![333 Ruggiero Belt Drive](../thumbnails/333.jpg)](../screenshots/333-ruggiero.png)

**Advanced** · [Model package](../333%20Ruggiero%20Belt%20Drive.maccad)

Recall **Tensioner**. In **Model → Flexible Motion…**, reduce the stroke amplitude from 6 to 3 mm and update. Scrub **Model → Compound Motion…** to 90°. The idler center rises from 52.54 to 57.50 mm above the axle line while the belt stays 460.63 mm long.

[Guide](../../docs/flexible-motion.md)

### 334 Campanella

[![334 Campanella](../thumbnails/334.jpg)](../screenshots/334-campanella.png)

**Advanced** · [Model package](../334%20Campanella.maccad)

Recall **Movement**. Open **Model → Mechanical Score…** and click the leftmost pin in the first column to remove it. Choose **Replace pins**. Press **Play** in **Compound Motion**. The first hammer now stays raised on the opening beat.

[Guide](../../docs/mechanical-score.md)

### 335 Armonia

[![335 Armonia](../thumbnails/335.jpg)](../screenshots/335-armonia.png)

**Advanced** · [Model package](../335%20Armonia.maccad)

Choose **Model → Mechanical Acoustics…**, **Clamped tine**, **Steel** and **Tine A4**. Choose **Strike**. Close the panel and shorten `span_a4` to 40.632 mm in **Model → Parameters…**. Measure and strike again. The estimate rises from A4 at 440 Hz to B4 at about 493.88 Hz.

[Listen](../../docs/assets/335-armonia.wav) · [Guide](../../docs/mechanical-acoustics.md)

### 336 Orfeo II

[![336 Orfeo II](../thumbnails/336.jpg)](../screenshots/336-orfeo-ii.png)

**Advanced** · [Model package](../336%20Orfeo%20II.maccad)

Choose **Model → Mechanical Score…**. Change the tempo from 120 to 105 bpm and choose **Replace pins**. The 32-step cylinder takes 9.14 seconds per revolution instead of 8. Export a MIDI file to try the same pattern on a new instrument.

[Guide](../../docs/mechanical-score.md)

### 337 Bellagio

[![337 Bellagio](../thumbnails/337.jpg)](../screenshots/337-bellagio.png)

**Advanced** · [Model package](../337%20Bellagio.maccad)

Recall **Ivories**. Choose **Model → Mechanical Score…** and remove the bottom lit pin in the first column. Set **105 bpm** and choose **Replace pins**. The treble still plays on the first beat. The missing bass note removes one pin and one circulating ball. A full revolution now lasts 18.29 seconds.

[Watch and listen](../videos/337-bellagio.mp4) · [MIDI](../../docs/assets/337-bellagio.mid) · [Guide](../../docs/mechanical-score.md)
