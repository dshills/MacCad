# Make a carousel for Luna

[MacCad](../README.md) · [Choose a toy](toy-collection.md) · [Grandpa’s Carousel](../Examples/315%20Grandpa%E2%80%99s%20Carousel.maccad) · [Print Studio](print-studio.md)

Let someone pick the colors, then reveal their name as the horses start to move. Luna’s carousel has pink stripes, a lilac crown and a violet plaque with gold lettering. All six horses keep their gallop.

![Native MacCad Studio view of the LUNA plaque and pink carousel](screenshots/toy-luna.png)

## Ask your AI

Give a coding agent access to your local MacCad checkout and an installed MacCad 0.35 build. Try this request.

> Use MacCad’s [personalize-toy.py](../Scripts/personalize-toy.py) to make a lilac copy of Grandpa’s Carousel, example 315. Engrave LUNA. Keep it local, show me the picture and tell me which print warnings you found.

The script starts its own local [MCP session](mcp.md#connect-a-client). It works on a disposable copy, checks the engraving before cutting, saves the new project, reopens it and moves the mechanism to 45° to check that the plaque stays put. It reads the example from the checkout. The original stays unchanged.

## Run it yourself

From the repository root, choose a new destination for each variation.

```sh
python3 Scripts/with-maccad-scratch.py python3 Scripts/personalize-toy.py \
  /Applications/MacCad.app --toy 315 --name LUNA --palette lilac \
  --out "$HOME/Downloads/Luna Carousel"
```

- **Choose a model.** Try any [toy numbered 308–315](toy-collection.md). Try `--toy 311 --name Zoë --palette orchard` to see the bunny with an engraved dotted ë.
- **Choose a palette.** Use `lilac` for rose and lavender, `ocean` for turquoise and navy, or `orchard` for orange and leaf green. Existing cream highlights and gold trim stay in place.
- **Choose a name.** Use up to ten characters. Quote names with spaces. Avenir Next Bold outlines that touch can trigger a retry in Menlo Bold. Try a shorter name or initials if the letters are too detailed or the font lacks a glyph.

Open **Keepsake.png** to see the native Studio render. Open **Keepsake.maccad**, recall the first saved view and run **Compound Motion**. Pause at 45° and watch how the horses alternate high and low. The plaque remains in front. To change the lettering in MacCad, close playback, select **Lettering** and choose [**Edit Engraving…**](solid-modeling.md#engrave-a-planar-face). New faces may need their gold finish reapplied. Rerun the script for another fully painted version.

## Print just the plaque

The [toy collection](toy-collection.md) consists of digital motion studies for an adult to demonstrate on screen. The script sends **only the separate nameplate** to Print Studio. The plate measures 76 × 18 × 3 mm with two 4.2 mm holes spaced 64 mm apart. The text is recessed 0.8 mm. The gold finish appears in the model and image. The 3MF contains geometry for a single part.

Read **Nameplate.json** for the bed layout and inspection findings. With LUNA, a 0.4 mm nozzle triggered a thin-wall warning near the lettering. Select **Nameplate** in the project and open **File → Print Studio**. Choose the selection, set **−Y up** to put the letters on top and inspect the details for your printer. Use **Save plate…** to export after review.

On a clean review, the script writes **Nameplate.3mf** and checks its mesh and placement. Warnings pause that export. After reviewing them, you can repeat the command with `--accept-warnings` and a new output folder. Blocking findings still prevent export. The LUNA export contained 904 triangles. No physical print or child-safety testing has been performed.
