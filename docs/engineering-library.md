# Build a workshop cabinet from standard parts

[Open Banco](../Examples/356%20Banco.maccad) · [Assembly PDF](../Examples/drawings/356-banco.pdf) · [Exploded PDF](../Examples/drawings/356-banco-presentation.pdf) · [MCP workflow](mcp.md#find-and-place-standard-parts)

[![Banco with a drawer extended on telescoping slides](../Examples/screenshots/356-banco-motion.png)](../Examples/screenshots/356-banco.png)

How much hardware would you need if the bench had to fit a narrower garage? Start with a copy of **356 Banco** from **Help → Example Gallery**. The maple worktop stands 900 mm high on a 600 mm deep cabinet. A hinged extension opens on the left.

## Fit the bench to the room

1. Choose **File → Parts List… → Purchasing…**. In **Cut**, find the six long T40 rails. In **Buy**, find the SLIDE450 runners. Leave the panel open.
2. In [Product Configurations](solid-modeling.md#compare-product-configurations), preview **Garage**. Apply the change. Check the shorter worktop and count the drawers. The order updates with the committed geometry.
3. Select **Long bench**, then return to **Workshop**. Use the same three presets when comparing drawings. The cabinet width excludes the extension.

| Configuration | Width | Drawers | Long T40 rails | Drawer slides |
| --- | ---: | ---: | ---: | ---: |
| Workshop | 1,200 mm | 5 | 6 × 1,120 mm | 10 |
| Garage | 950 mm | 6 | 6 × 870 mm | 12 |
| Long bench | 1,500 mm | 5 | 6 × 1,420 mm | 10 |

[Play the mechanism](assembly-motion.md#find-the-motion-commands) in Workshop. Scrub to **110°** to follow the nested slide on the upper drawer, **218°** for the door and **314°** for the folding leaf. The sixth tray in Garage stays seated during playback. The pivots assume the supplied depth, work height and wheel size. Recheck them after changing those dimensions.

Recall the saved **Hardware** camera to inspect a caster and leveling foot. Use **Wall** for the tool rack or **Leaf** for the side brace. Switch to [Exploded View](inspection-and-exchange.md#exploded-views) for the 18 service groups. The optional sixth Garage tray stays seated here too.

[![Banco service layout with the drawer bank, cabinet, hardware and tool wall separated](../Examples/screenshots/356-banco-service.png)](../Examples/screenshots/356-banco-service.png)

## Add a component to your own design

Choose **File → Part Library…**. **My Parts** holds your saved designs. In **Standard Parts**, search by name, code or size. Star a part to pin it. **Recently Used** includes canceled previews. Both shelves recall the catalog entry, so check its settings for each placement.

![The native library with an adjustable socket-head screw](screenshots/standard-parts.png)

- Try the [725 mm rail and caster exercise](mechanical-design.md#build-with-the-part-library). Drag the preview to turn it. Use the axis and placement dimensions to position the part, then **Preview in Model** and **Apply Plan**.
- Choose **Lightweight** to check space, **Detailed** to inspect features such as bearing internals, or **Manufacturing** where offered for a modeled thread. Check the available length, pitch, runout and chosen finish before relying on a fit.
- Already have a clearance hole? Select its circular entry edge and use **Model → Place Fasteners…**. For a counterbore, choose the small rim on the floor. Check the measured grip, radial clearance and projection. [Try two M6 seats](solid-modeling.md#place-fasteners-through-plates) with matching hardware in one preview. The seats follow the rims. Recheck the length, engagement and access for tools after edits.

![Fastener placement on a 12 mm plate](screenshots/place-fasteners.png)

## Decide what to buy, cut and make

**Parts List** counts solids and links them to exploded drawing item numbers. **Purchasing** counts physical units. A caster can contain many solids and still appear as one purchase. In Workshop, 433 of the 529 units have standard catalog codes. Banco uses detailed native geometry for its installation, with catalog codes for sourcing. Review interfaces before substituting an item.

| Workshop list | Units | What to check |
| --- | ---: | --- |
| [Buy](../Examples/drawings/356-banco-buy.csv) | 428 | Compare hardware with a vendor drawing and add the supplier’s part number. |
| [Cut](../Examples/drawings/356-banco-cut.csv) | 84 | Check the stock section, finished length, grain direction and machining allowance. |
| [Make](../Examples/drawings/356-banco-make.csv) | 17 | Review fabricated details against the assembly and mating hardware. |

Select a row and choose **Edit…**. Set a source, code, description, material, finish, manufacturer, part number, HTTPS supplier link or price in USD. Changes affect the entire row. To try a budget, price four CAST100 casters at $35.25 each. The subtotal rises by $141.00. Undo to restore the blank prices.

![Purchasing and cut list in MacCad](screenshots/banco-purchasing.png)

Choose a filter and **Export CSV…**. The priced subtotal covers the entire model. Hidden active parts still count. Check **Unassigned** and the unpriced count before using a subtotal. A blank mass means density information is incomplete. To update a purchased variant after editing its dimensions, review the saved description and part number.

For a cut item, choose the length axis in the authored model. MacCad measures the axis-aligned bounding box before assembly motion. Use straight, axis-aligned stock for this list. Rotated pieces and bent paths need separate layout checks. Allow for kerf and trimming. The nominal catalog and assembly drawings leave load ratings, tolerances, mounting details and electrical design for verification against the actual hardware.
