# Astronomical Regulator

[MacCad](../README.md) · [Editable clock](../Examples/282%20Astronomical%20Regulator.maccad) · [MCP controls](mcp.md#run-the-astronomical-regulator)

[![Lapis chapter ring, brass train and lunar register rendered in MacCad](../Examples/screenshots/282-celestial.png)](../Examples/screenshots/282-celestial.png)

Open **282 Astronomical Regulator** in **Help → Example Gallery** with MacCad 0.24.0. On a copy, recall **Dial** to look through the hands at the pierced wheels. **Celestial** brings the jeweled pivots into the light. **Regulator** frames the walnut longcase.

## Watch a beat

Choose **Run Compound Motion** or **Model → Compound Motion…**. Leave the speed at **6 rpm**. The drive advances 36° per second. The pendulum swings through ±4° every two seconds, the anchor rocks in the opposite direction and the seconds hand advances in 6° steps. Pause and move **Drive** from 0° to 17°, then 19°. The pendulum moves first. The hand advances when the drive crosses 18°.

The first three wheel and pinion pairs are **60/12**, **48/12** and **36/12**. Together they multiply the minute arbor’s speed by 60. Try **Escapement** for a closer look. The motion preview drives the joints by prescribed ratios, oscillations and steps. It does not calculate gravity, energy losses, tooth contact or the running accuracy of a mechanical clock.

## Find leap day

Pause and choose **Reset**. Set **Days** to **59** and **Years** to **0**. The readout shows February 29, 2000. Advance to **60**. The left hand returns to day 1 and the right hand advances to March. Reset, advance **Years** to **1** and try **59** days again. The date is already March 1.

| Position | What to watch |
| --- | --- |
| Above the hands | The crescent travels around the sun once per mean lunar month of 29.530588853 days. It marks lunar age. |
| Left and right | Day of the month and month of the year. Both count clockwise from the top. |
| Small central register | Position in the four-year cycle. The calendar separately observes the Gregorian century rule. |
| Lower register | The approximate equation of time in minutes. Positive values point toward the plus sign. |

The almanac starts at midnight UTC on January 1, 2000. The main hands start at a separate display pose near 10:10. The day and year controls advance the registers independently of the time hands. Lunar age and the equation of time are illustrative approximations.

## Raise the pendulum

Choose **Done**, recall **Gridiron** and open **Product Configurations**. Compare **Observatory** with **Marine**. Apply Marine. The suspension stays put, the bob rises 80 mm and the chosen brass parts change to turned aluminum. In the [design table](solid-modeling.md#edit-a-design-table), change the Marine value of `pendulum_drop` from 900 to 940 mm to bring the bob halfway back. The demonstration keeps the same beat when the length changes.

[![Brass bob with a compass rose and ruby center](screenshots/regulator-gridiron.png)](screenshots/regulator-gridiron.png)

Recall **Orrery** to separate the hands, registers, chapter ring and train along the depth of the case. Use **Dial** to bring them back together.

[![Exploded regulator in MacCad Photo Studio](screenshots/regulator-exploded.png)](screenshots/regulator-exploded.png)

The [model generator](../Scripts/regulator.py) creates native sketches in space, lofts, gears, transformations, saved views and motion joints. The [verification script](../Scripts/verify-regulator.py) checks the movement and reopens a disposable Marine variant.
