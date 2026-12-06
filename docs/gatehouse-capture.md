# Gatehouse Capture Fix

Gatehouse control now depends on living occupants, and a lord counts for its
own player. The original gatehouse occupancy loop used a unit's selectable flag
to add its troop value, even after the unit started dying. The game's own
living-unit census also checks the native dying flag. This module adds that
check to the existing occupancy loop.

The loop adds each enemy occupant's native troop value for its player; the
player with the highest sum takes the gatehouse, and the builder wins when every
sum is 0. A lord's native troop value is 0, so without the module a gatehouse
holding only an enemy lord goes back to its builder, even with none of the
builder's troops on it.
The module gives a lord the smallest native troop value (1, a ladderman's), so
the lord takes or holds the gatehouse for its own player; any other troops
still outweigh or tie it. A lord of the builder's team keeps the native path
and still takes the gatehouse back. Native tile lists, troop values, teams and
capture handling remain in charge.

The **Correct gatehouse control** switch heads the module's own Customizations
section, is on once the module is selected, and needs a restart when changed.
No save or map data is added. The module is optional; maps remain usable
without it, although gatehouse control follows the original rules when it is off.

Read-only static and isolated machine-code checks passed on the two locally
available 1.41 executables (SHC and Extreme). Gameplay, save/load, replay and
other supported distribution/language variants still need acceptance. Players
own multiplayer testing.

Suggested single-player test:

- [ ] Place opposing living troops on a gatehouse and check normal control.
- [ ] Kill the last defender while an attacker remains; the corpse must not keep control.
- [ ] Kill the last attacker while a defender remains; the corpse must not take control.
- [ ] Repeat with an assassin and a unit with a long death animation.
- [ ] Capture an enemy gatehouse, move your troops off and your lord on; it must stay yours.
- [ ] Then move the builder's lord on with no other troops; the builder must take it back.
- [ ] Save and load during the death animation, then repeat with the switch off.

## Release notes

- **0.2.0:** The fix is off by default. After updating, switch it on in Customizations
  unless you saved it on.
- **0.2.2:** A lord counts for its own player. The switch is on by default and heads
  the module's own section.
- **0.2.3:** The switch sits under Bugfixes → Gates and capture.
