# Script Studio

Build a family of lathes from one Python file. Stretch the bed, move the carriage and switch the enclosure finish while the headstock stays put. **Model → Script Studio…** gives you the drawing controls, source and preview together.

![Fabrica in MacCad’s Script Studio](screenshots/fabrica-script-studio.png)

**Python on your Mac.** Script Studio uses an [installed Python 3.9 or newer](python-api.md#use-the-native-application-from-trusted-python). The menu under the title shows detected interpreters. Switching versions clears the current preview. You can open and edit the saved solids without Python.

## Give Fabrica more room between centers

1. Open a copy of [384 Fabrica](../Examples/384%20Fabrica.maccad). Choose **Model → Script Studio…**, review the saved source and click **Preview** (⌘Return). Opening a model never runs its script.
2. Keep **Size** at **Toolroom**. Under **Parameters**, enter **900** in **Between centers (mm)** and press Return. With **Live** on, MacCad rebuilds after a brief pause. Turn it off to edit several controls before choosing **Preview**.
3. Select **Split**. Drag across the preview to uncover the proposed model on the right. Compared with the original 710 mm machine, the right end of the bed and the tailstock move 190 mm along the spindle. The carriage follows by 58.9 mm. The chuck face stays fixed.
4. Scroll down in **Parameters** and choose **Pacific** for the cobalt panels and cyan trim. **Log** shows the working dimensions printed by the script. **Reset** restores the source defaults.
5. Choose **Apply** to make one undoable change, then save the model to keep the generator and its settings. Use **Close** to leave the document alone.

Starting from an empty document? Choose **Scripts → Fabrica** and **Preview** to build the [bundled source](../Examples/scripts/384-fabrica.py). Apply once, then reopen Script Studio to compare variants against that first model. **Current** and **Split** appear when the preview includes a picture of the existing geometry.

## Turn a few lines into a tool

Try **Scripts → Spacer** in a new document. Preview it, change the diameter from 42 to 50 mm and set the material to turned brass. The 18 mm bore stays fixed, so the wall grows from 12 to 16 mm.

```python
from maccad import *

title("Spacer")
diameter = parameter("diameter", 42, 32, 60, 1)
height = parameter("height", 15, 6, 40, 1)
metal = choice("metal", ["turnedSteel", "turnedBrass"], 0)

show(Cylinder(diameter, height, bore=18, material=metal))
```

A `parameter` supplies a default, minimum, maximum and slider step. A `choice` supplies labels and a zero-based default index. Editing the source clears control overrides. Change the defaults in the code if you want a new tool to start at your preferred size. **Scripts → Drive gear** shows how to expose numeric function arguments with `@feature`.

**Save Tool…** keeps the source in this Mac’s **Scripts** menu. Use a unique name of 1–64 characters without slashes, colons or control characters. The library holds 64 tools of up to 128 KiB each. To remove a saved tool, choose **Scripts → Remove Tool**. **Export Python File…** and **Open Python File…** share UTF-8 source. Review a loaded script and press **Preview** to start it.

A document remembers one active generator. Edit its current source or controls to rebuild the features it owns. Loading and applying a different tool starts a new generator and leaves the earlier geometry as ordinary features. Save your tool before switching if you want to reuse it.

## Find a problem

- Type `Bol` and click **Complete** to finish `BoltCircle`. Place the caret on a call for a signature below the editor. Tab inserts four spaces.
- Click a line number or **Pause Here**, then choose **Preview**. The marked statement has yet to run. **Step** advances the preview, and **Continue** runs to the end. Click the marker again to remove it. Only a complete, current preview enables **Apply**.
- Click the line number next to a diagnostic to return to the problem. Open **Log** for output and generated feature links. If the source or document changes, preview again.

## Record manual work

Choose **Record Macro**. Sketch a rectangle and extrude it. Reopen Script Studio in the same document and click **Stop Recording**. The original edits are already in your model. Save the generated source as a tool, load it in a new document, edit the extrusion distance and preview the result there.

Recording uses [Modeling Workflows](mcp.md#record-and-reuse-a-workflow). Check any warning before replaying. External references, library insertion and snapshot merges cannot be translated. Steps referring to pre-existing geometry may need the same objects in the destination.

## Export a batch

Choose **Batch… → Select Models…** and pick up to 32 saved MacCad packages. Select **Report**, **STEP**, **STL**, **PDF** or **PNG**, choose a destination folder outside the packages and click **Run Batch**. Check the result for each input. Batch uses the saved models independently of the Python editor. Each run creates its own output folder and preserves the inputs.

## Automation

Script Studio accepts the bounded modeling subset described in the [Python API guide](python-api.md). The [MCP guide](mcp.md) covers connecting an agent. In `maccad_script_studio`, load **Fabrica** with `action: "load"` in a new document. Use `action: "preview"` with `values: [{"name":"centers","value":900}]` and `includeImage: true` to see the longer machine. Supply the current document revision on each call. Use only the completed preview’s `reviewID` with `action: "apply"`, or choose `action: "cancel"` to discard it.
