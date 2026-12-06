# True Minimap Colours (UCP3 Module)

By Monsterfish. Paints the ground on the minimap and in map previews in the colours of the
ground pictures the game has loaded, texture packs included, instead of the game's fixed
colour table. Every option starts at the game's look; the
[Recommended](../true-minimap-colours-recommended/) plugin switches the colours on.

- **Ground colours**: when the game redraws the whole minimap (map start, editor load,
  rotation), each kind of ground gets the average colour of its ground pictures, from this
  map or from all maps played. Which pictures each kind used is kept in the module's user
  data folder (`colours.lua`); an older `ucp/true-minimap-colours.lua` is read once.
- **Map previews**: previews in the load, save and map lists are recoloured to match; a
  preview saved with the colours on carries their set number in palette entry 255.
- **Shading**: brightness, height brightness, hill shading and the game's slope shading and
  speckles can be set; raised ground can keep its own colour instead of the game's sand.

A game-code match missing at startup turns off only the feature that needs it and logs an
ERROR naming it. Unit dot size is a Full Minimap option.
