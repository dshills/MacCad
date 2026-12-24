# Will the larger battery fit?

[MacCad](../README.md) · [Open Falco Pro II](../Examples/collections/transport.md#357-falco-pro-ii) · [Automate this exercise](mcp.md#review-a-battery-change)

![Falco Pro II with its battery, latch, rails and camera](../Examples/screenshots/357-battery.png)

The case is 38 mm wide. The guides are 39 mm apart. Try a 40 mm pack on a copy of **357 Falco Pro II** and find out where the extra material goes.

## Compare without editing

1. Open **Model → Engineering Review…**. The original deployed assembly has no solid overlaps. Hidden bodies participate.
2. Under **Try a dimension**, choose `pack_width`, enter **40** and click **Compare**. The comparison changes only a temporary copy. Lengths use mm and angles use degrees.
3. Click either battery rail in the results. Each rail shares **345.6 mm³** of material with the case. The red region shows the shared material. Search for a body name to narrow the list.
4. Click **Reset**. Both overlaps disappear. Try the same change in the parameter editor and preview it. Click the badge in the viewport to see which changed bodies introduced overlaps before deciding whether to apply.

![Engineering Review showing the two rail collisions](screenshots/falco-pro-ii-review.png)

The viewport checks pairs involving changed solids, including dependent parts. A clear badge says nothing about unrelated pairs. The full review checks one assembled position. A probe limit or an unresolved solid leaves the result incomplete. Touching counts as zero shared volume. To check a running gap, measure clearance or use [Design Checks](mcp.md#find-interference-across-an-assembly).

## Record intentional overlaps

On the **current** model, select an overlap, choose its intent, enter the engineering reason and choose **Approve overlap**. Save the document. You can update an approval, revoke it from the footer or use Undo. The comparison preview has no approval controls.

A label such as **small** or **substantial** describes the fraction of the smaller solid occupied by the intersection. It cannot determine whether a press fit is acceptable. Approved pairs still count in physical checks. A changed shape, placement, measured volume or regenerated mesh can put a pair back in **Recheck**. Drive poses always require an independent check. Use copies with older versions of MacCad that cannot read these new document fields.

## Check the rest of the design

- **Can a technician change the pack?** Pull the cartridge before releasing the latch. It travels about 1.7 mm before the tab blocks it. [Lift the latch first and reverse the verified path for installation](assembly-motion.md#check-a-service-route).
- **Can it fold?** The [rotor clearance exercise](assembly-motion.md#rotor-clearance) explains why the blades must be parked before folding. Keep the motor off during the fold.
- **Will the bearing stack close?** [Compare independent and matched races](precision-inspection.md#compare-matched-races-and-save-a-stack) on Leonardo. Save the face references and inspect the worst case alongside estimated yield after resizing.
- **What should the shop check?** [Run Manufacturing Checks](solid-modeling.md#run-manufacturing-checks) on the rounded enclosure and Alphecca clamp. Change the wall threshold or suppress a bolt. Review the reported location and proposed next step before modifying stock.
