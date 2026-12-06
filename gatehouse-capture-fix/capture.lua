-- Gatehouse occupancy already uses the native tile unit list and troop values.
-- Exclude a unit once native death starts, as the game's living-unit census does.
-- A lord has native troop value 0, so a gatehouse holding only an enemy lord
-- goes to its builder. A lord counts with the smallest native troop value.
local pattern = "69 F6 90 04 00 00 66 83 BE ? ? ? ? 00 74 54 " ..
  "0F BF 86 ? ? ? ? 0F BF BE ? ? ? ? 50 B9 ? ? ? ? E8 ? ? ? ? " ..
  "8B 1D ? ? ? ? 01 44 BC 38"
local LORD = 55 -- Native unit type of a lord.
local LORD_VALUE = 1 -- Native troop value of a ladderman, the smallest one.

local function prepare()
  local ok, block = pcall(core.AOBScan, pattern)
  if not ok then error("native occupancy check: not found", 0) end
  local site = block + 6
  local original = core.readBytes(site, 10)
  assert(original[1] == 0x66 and original[2] == 0x83 and original[3] == 0xBE
      and original[8] == 0 and original[9] == 0x74,
    "gatehouse-capture-fix: occupied native occupancy check")
  local selectable = core.readInteger(site + 3)
  local dying = selectable - 4 -- Native Unit fields 0x2A4 and 0x2A0.
  local skip = site + 10 + original[10]
  assert(original[10] == 0x54 and core.readByte(skip) == 0x0F,
    "gatehouse-capture-fix: unsupported gatehouse branch")
  local unitType = core.readInteger(block + 0x13)
  local count = block + 0x29 -- mov ebx, [building]; add [esp+owner*4+0x38], eax
  local counted = core.readBytes(count, 10)
  local applied = false
  return function()
    if applied then return end
    for i, byte in ipairs(original) do
      assert(core.readByte(site + i - 1) == byte,
        "gatehouse-capture-fix: occupancy check changed after preflight")
    end
    for i, byte in ipairs(counted) do
      assert(core.readByte(count + i - 1) == byte,
        "gatehouse-capture-fix: occupant count changed after preflight")
    end
    -- Preserve the original selectable test and its branch. A dying unit takes
    -- the same skip branch, so no troop value or owner presence is recorded.
    core.insertCode(site, 8, {
      0x66, 0x83, 0xBE, core.itob(dying), 0,
      0x0F, 0x85, core.relTo(skip, -4),
      {table.unpack(original, 1, 8)},
    })
    -- A lord's troop value goes to the lord's own player, like any occupant's.
    core.insertCode(count, 10, {
      0x66, 0x83, 0xBE, core.itob(unitType), LORD,
      0x75, 0x05,
      0xB8, core.itob(LORD_VALUE),
      {table.unpack(counted)},
    })
    applied = true
  end
end

return {prepare = prepare}
