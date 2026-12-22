# Mechanical Score · Build a machine that plays

[MacCad](../README.md) · [Watch Bellagio with sound](../Examples/videos/337-bellagio.mp4) · [Download its MIDI file](assets/337-bellagio.mid) · [Drive it through MCP](mcp.md#program-a-mechanical-instrument)

[![Bellagio in Photo Studio](../Examples/screenshots/337-bellagio.png)](../Examples/337%20Bellagio.maccad)

One turn of Bellagio’s cylinder plays eight bars. Each pin trips a gate early enough for its marble to reach the tuned bar on the beat. The model, sound and movie use the same strike times.

## Take out the first bass note

1. Open **Help → Example Gallery → Mechanical Music → 337 Bellagio**. Recall **Ivories**. Choose **Model → Compound Motion…**, turn on **Sound** and press **Play**. The opening chord has two notes. Choose **Done**.
2. Choose **Model → Mechanical Score…**. Look down the first column and click the lower of the two lit pins, C4. Leave E5 in place. Choose **Listen / Stop** to hear the change before rebuilding.
3. Change the tempo from **120** to **105 bpm**. One turn takes 18.29 seconds. **Check solids** rebuilds a trial copy. Choose **Replace pins** to keep the change. One marble and its pin disappear. The case and all twenty bars stay in place.
4. Play again. A single treble note opens the piece. Choose **Done** and undo once to restore the original instrument.

![Bellagio’s 64-step cylinder in the score editor](screenshots/337-score.png)

## Make your own cylinder

Start a blank part and choose **Model → Mechanical Score…**. Pick a voice, choose the length and click cells to add or remove pins. The numbers count quarter-note beats. Each column lasts one eighth note. **Velocity** applies to new pins. Gold pins are stronger accents. **Clear** removes the pattern but keeps the rows. Try placing pins at successive numbered columns, then choose **Build instrument**.

| Try | What moves | What to change |
| --- | --- | --- |
| [Campanella](../Examples/334%20Campanella.maccad) | A pin trips a hammer, which swings down to a bronze ring and resets. | In **Movement**, remove the first E5 strike and watch that hammer. |
| [Orfeo II](../Examples/336%20Orfeo%20II.maccad) | A pin passes a feeler and releases a steel tine. | Set 105 bpm. The 32 steps now take 9.14 seconds. |
| [Bellagio](../Examples/337%20Bellagio.maccad) | A marble falls, rebounds and returns along a guided circuit. | Increase rebound from 0.40 to 0.50. With the same 68 mm drop, the bounce height above contact increases from 10.88 to 17 mm. |

Choose **Import MIDI…** to set up a new key set. Use a constant-tempo Standard MIDI file in format 0 or 1 with metrical timing, up to 1 MiB. Import rounds note starts to eighths and pads the loop to whole groups of eight. Different tracks can play together. Note lengths and controller changes do not drive pins. On the cylinder, strikes land halfway through each cell. **Export → MIDI file…** writes the pattern on the eighth-note grid.

Use 8–96 steps, 36–210 bpm, 2–60 seconds, up to 192 pins and 20 distinct pitches from MIDI 48 to 96. An installed instrument keeps its original voice, key set and drop. To change these, build in a new document. If a follower has too little time to reset, spread the notes apart. Check the last and first notes together because the cylinder wraps.

## Watch, listen and export

Use **Sound** and **Mute** in Compound Motion. During audible playback the audio clock drives the pose. **Export → WAV audio…** in Mechanical Score saves a single turn of the current pattern.

Choose **File → Export Animation…** with **Compound motion** or **Showreel**. Use automatic duration and one turn for the programmed tempo. Leave **Include mechanical score** selected for synchronized AAC. A different movie duration retimes the strikes while preserving pitch. Choose a stationary drive or clear the checkbox for a silent movie. The supplied Bellagio film uses four saved views and returns to the opening shot.

## What the checks mean

The pin gap is measured at the root of the pins in each lane. Bellagio also reports a conservative surface gap between 8 mm balls in the same lane. It splits a revolution at every release, impact, rebound and rail change for both balls. It bounds the curved motion between those instants. A separate [assembly interference check](assembly-motion.md) is needed for other parts of the machine.

Pin contact uses a round follower envelope. The hammer has a prescribed swing and return. The marble uses constant gravity through its first flight and bounce, then follows a driven return path. Ball travel follows the programmed barrel phase even when scrubbing or running a drive study at another speed. The lift estimate assumes steel spheres and excludes drivetrain losses. The case, guides and decorative wheels are idealized. For a load-dependent shaft study, try [Fortuna](dynamic-drive.md).

Pitches use nominal steel tines, bronze rings or maple bars, independent of decorative finishes. Sound uses synthesized modes. To measure a separately edited body or compare materials, use [Mechanical Acoustics](mechanical-acoustics.md). The installed score retains its authored tuning.
