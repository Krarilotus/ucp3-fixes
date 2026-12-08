-- True Minimap Colours
--
-- The game paints the minimap from one fixed colour table (OpenSHC MiniMapDefinedData, VAN
-- 0xB39364): renderMinimapTileColors (VAN 0x4B58D0) sorts every tile into a kind of ground by its
-- logic flags (sea, ford, river, boulders, rocks, pebbles, sand, beach, grass, thick scrub, scrub,
-- iron, marsh/oil, stony earth, earth), picks one of 4 or 8 speckle variants of that kind with the
-- tile's random layer, darkens or lightens it by the tile's light level and stores the word in
-- the minimap cache. Every minimap picture - the in-game minimap, Full Minimap's big map, the
-- preview stored in a saved map or game - comes out of that table.
--
-- This module rewrites the table from the real ground pictures:
--
--   * Every tile's ground picture is in the GfxLayer (TileMapState +0x52480): a global frame
--     number. Its pixels are at [TextureRenderCore +0x78] + offsets[frame], 512 bytes of tile
--     diamond (256 pixels) and, when the frame header's byte +0xC is set, a TGX part above it
--     (cliff faces, rocks), all already in the screen's pixel format. Texture mods that replace
--     pictures in memory are read as they are.
--   * When the game redraws the whole minimap (setTileColorsDependingOnMapSize(0, 100): map
--     start, editor load, rotation) a small asm filter calls lua, which averages the pictures of
--     every kind of ground over the map (only frames of the ground .gm1 files count, buildings
--     and walls on top are skipped) and writes the new colours into the table before the game
--     draws with it.
--   * Which pictures each kind of ground used is remembered in the module's user data folder, so
--     the colours of all maps can be computed again from the loaded pictures in the next game.
--   * Saved previews are 8 bit pictures with a 256 colour palette (555). convertLoadedMinimapColors
--     (VAN 0x4B6320) gets a hook right before it reads the palette: every palette colour that is a
--     colour the game's table can produce is swapped for the matching new colour.
--
-- Each AOB below matches once in Crusader 1.41 and once in Extreme 1.41.

local M = {}

local SAVE_FILE = "colours.lua"
-- read once when the user data folder has no colours yet
local OLD_SAVE_FILE = "ucp/true-minimap-colours.lua"

local AOB = {
  -- renderMinimapTileColors: the tile's logic layer, logic2 layer, random layer, height
  layers = "8B 14 8D ? ? ? ? F6 C2 30 0F BE 99 ? ? ? ? 0F BF 04 4D ? ? ? ? 0F B6 B1 ? ? ? ? "
    .. "0F B6 89 ? ? ? ? 74",
  -- ... the pixel format (0x565 or 0x555)
  pixfmt = "81 3D ? ? ? ? 65 05 00 00 89 44 24 24 75",
  -- setMapPropertyDependingOnMapSize and, 0x40 later, setTileColorsDependingOnMapSize, which
  -- calls renderMinimapTileColors
  pair = "81 3D ? ? ? ? C8 00 00 00 8B 44 24 08 8B 54 24 04 50 52 7E 0E 6A 01 6A 02 6A 04 E8 "
    .. "? ? ? ? C2 08 00 6A 02 6A 04 6A 04 E8 ? ? ? ? C2 08 00 CC CC CC CC CC CC CC CC CC CC CC "
    .. "CC CC CC 81 3D ? ? ? ? C8 00 00 00 8B 44 24 08 8B 54 24 04 50 52 7E 0E 6A 01 6A 02 6A 04 E8",
  -- renderMap: movzx eax, word [ebp*2 + GfxLayer] / add eax, [edx*4 + anim] / mov [image], eax
  gfx = "0F B7 04 6D ? ? ? ? 03 04 95 ? ? ? ? A3",
  -- transformTilesetToRGB565: image offsets, image headers (+0xC), image sizes
  img = "8B 04 B5 ? ? ? ? 57 8D 3C B5 ? ? ? ? 50 E8 ? ? ? ? 8B D6 C1 E2 04 80 BA ? ? ? ? 00 74 ? "
    .. "8B 04 B5 ? ? ? ? 8B 51 78",
  -- a tile draw: mov eax, [edx*4 + offsets-4] / add eax, [TextureRenderCore+0x78]
  data = "8B 04 95 ? ? ? ? 03 05 ? ? ? ? 8B 4C 24 18 8B 54 24 14 50 51",
  -- farmland: mov ecx, [first frame of gm 14] / lea eax,[ecx+esi] / movzx ecx, word [GfxLayer]
  first = "8B 0D ? ? ? ? 8D 04 31 0F B7 0C 55",
  -- convertLoadedMinimapColors: lea esi,[ebx+0x4E244] / mov ecx,0x80 / lea edi,[esp+0x14] / rep movsd
  preview = "8D B3 44 E2 04 00 B9 80 00 00 00 8D 7C 24 14 F3 A5",
  -- renderMinimapTileColors, after the colour is picked: cmp ecx,2 (light level 100 %) /
  -- mov [esp+0x78],eax / je skip / cmp [esp+0x10],0 (555?) / mov edi,[ecx*4 + table] / movzx ecx,ax
  light = "83 F9 02 89 44 24 78 0F 84 ? ? ? ? 83 7C 24 10 00 8B 3C 8D ? ? ? ? 0F B7 C8",
  -- ... "higher than 16: sand colour": cmp esi,0x10 / jg sand / test bl,2 / jne / test dl,8
  high = "83 FE 10 0F 8F ? ? ? ? F6 C3 02 75 ? F6 C2 08",
  -- generateMinimapImage (saving a preview): the 256 colour palette loop; +0x1D cmp ebx,0x100 /
  -- jge full, +0x25 add the colour, +0x37 full: index 0, +0x3B next pixel
  palette = "0F B7 0E 23 4C 24 14 33 C0 85 DB 7E 10 0F B7 7C 44 18 3B CF 74 1C 83 C0 01 3B C3 7C F0 "
    .. "81 FB 00 01 00 00 7D 12 66 89 4C 5C 18 88 1C 2A 83 C3 01 EB 09 88 04 2A EB 04 C6 04 2A 00 "
    .. "83 C2 01",
}

-- The kinds of ground in the order renderMinimapTileColors tests them, with their place in the
-- colour table (pairs of words: 555, 565) and their number of speckle variants.
local KINDS = {
  { key = "sea", offset = 0x24, variants = 8 },
  { key = "ford", offset = 0x54, variants = 4 },
  { key = "river", offset = 0x44, variants = 4 },
  { key = "boulders", offset = 0x84, variants = 8 },
  { key = "rocks", offset = 0xA4, variants = 4 },
  { key = "pebbles", offset = 0xB4, variants = 4 },
  { key = "sand", offset = 0x154, variants = 4 },
  { key = "beach", offset = 0xD4, variants = 4 },
  { key = "grass", offset = 0x184, variants = 4 },
  { key = "thick_scrub", offset = 0x174, variants = 4 },
  { key = "scrub", offset = 0x164, variants = 4 },
  { key = "iron", offset = 0xE4, variants = 4 },
  { key = "marsh", offset = 0xF4, variants = 4 },
  { key = "stony_earth", offset = 0x124, variants = 8 },
  { key = "earth", offset = 0x104, variants = 8 },
  -- not in the table: earth and stony earth above height 16, which the normal game paints in the
  -- sand colours - the colour old previews get for their sand colours
  { key = "raised_ground", like = 7 },
}
local KIND_SAND = 7
local KIND_RAISED = #KINDS
local KIND_EARTH = 15

-- the ground .gm1 files (OpenSHC GmID): tile_land8, tile_sea8, tile_cliffs, tile_land3,
-- tile_land_macros, tile_rocks8, tile_land_and_stones, tile_sea_new_01
local GROUND_GMS = { 2, 5, 9, 12, 55, 56, 60, 166 }
local GM_SLOTS = 240

local TILES = 80400
local CHUNK = 4020          -- tiles read at once (80400 / 20)
local MIN_TILES = 25        -- fewer tiles of a kind on a map: use the learned colour
local USAGE_LIMIT = 4000000 -- counts are halved above this, so new maps still matter
local HEIGHT_TOP = 200      -- the height at which the full height brightness is reached
local SHADE_MAX = 45        -- hill shading: at most this many percent lighter or darker
local SAVE_VERSION = 2

local A = {}                -- addresses
local S = {                 -- settings; these values draw the game's own minimap
  colours = false,          -- ground colours from the ground pictures
  perMap = false,
  previews = false,
  speckles = 100,           -- percent of the game's light/dark speckles kept
  slopeDark = 100,          -- percent of the game's darkening on shaded slopes kept
  highOwn = false,          -- raised ground keeps its own kind (the game makes it all sand)
  heightBoost = 0,          -- percent brighter at HEIGHT_TOP
  brightness = 100,         -- percent, all ground
  hill = 0,                 -- hill shading strength, percent
}

local vanilla = {}          -- [kind] = { [variant] = { w555, w565 } }
local scales = {}           -- the eight light level factors (percent)
local usage = {}            -- [kind key] = { [gm * 65536 + picture] = tiles }
local frames = {}           -- [frame] = { offset, r, g, b } or false (not a ground picture)
local framesFormat = nil
local learned = nil         -- [kind] = { r, g, b } from usage, nil = recompute
local previewMap = nil      -- [stored old colour] = new 555, nil = rebuild
local meanHeight = 0        -- the average ground height over all maps scanned (for previews)
local heightTiles = 0
local HEIGHT_WEIGHT_CAP = 400000
-- Colour sets: every set of colours the minimap was drawn with gets a number, which a preview
-- saved with it carries in palette entry 255 (0x8000 | number, never used by a pixel). With the
-- pictures that map used, a tagged preview is redrawn from the pictures loaded now.
local sets = {}             -- [id] = { b = brightness, h = height boost, s = speckles %, d = slope dark %,
                            --          c = { [kind] = {r,g,b} }, u = { [kind] = {[key] = tiles} } }
local setOrder = {}         -- ids, oldest first
local nextSet = 1
local currentSet = 0
local lastSignature = nil
local setMaps = {}          -- [id] = inverse map, this game
local SET_KEEP = 150
local SET_FRAMES = 24       -- pictures kept per kind and set
local meanRaised = 0        -- the same for raised ground only
local raisedTiles = 0
local store = nil           -- the user data interface, once the colours are loaded

local function u32(address)
  return core.readInteger(address) & 0xFFFFFFFF
end

-- [name] = address, or false when the AOB is missing
local found = {}

-- Resolves `names`; returns the first missing one.
local function missing(names)
  for _, name in ipairs(names) do
    if found[name] == nil then
      local ok, address = pcall(core.AOBScan, AOB[name])
      found[name] = ok and address or false
    end
    if not found[name] then return name end
  end
  return nil
end

-- Whether every AOB of `feature` was found; logs an ERROR naming the feature otherwise.
local function resolve(feature, names)
  local name = missing(names)
  if name then
    log(ERROR, string.format("%s is off: game code '%s' not found", feature, name))
    return false
  end
  return true
end

---------------------------------------------------------------------------------------------
-- colours
---------------------------------------------------------------------------------------------

local function clamp(v)
  v = math.floor(v + 0.5)
  if v < 0 then return 0 end
  if v > 255 then return 255 end
  return v
end

local function from555(w)
  return ((w >> 10) & 31) * 255 / 31, ((w >> 5) & 31) * 255 / 31, (w & 31) * 255 / 31
end

local function to555(r, g, b)
  return ((clamp(r) >> 3) << 10) | ((clamp(g) >> 3) << 5) | (clamp(b) >> 3)
end

local function to565(r, g, b)
  return ((clamp(r) >> 3) << 11) | ((clamp(g) >> 2) << 5) | (clamp(b) >> 3)
end

-- the game's light level step on a 555 word (renderMinimapTileColors, 555 branch)
local function scale555(w, factor)
  local r = ((w & 0x7C00) * factor) // 100
  if r > 0x7C00 then r = 0x7C00 end
  local g = ((w & 0x3E0) * factor) // 100
  if g > 0x3E0 then g = 0x3E0 end
  local b = ((w & 0x1F) * factor) // 100
  if b > 0x1F then b = 0x1F end
  return (r & 0x7C00) | (g & 0x3E0) | (b & 0x1F)
end

local function scale565(w, factor)
  local r = ((w & 0xF800) * factor) // 100
  if r > 0xF800 then r = 0xF800 end
  local g = ((w & 0x7E0) * factor) // 100
  if g > 0x7E0 then g = 0x7E0 end
  local b = ((w & 0x1F) * factor) // 100
  if b > 0x1F then b = 0x1F end
  return (r & 0xF800) | (g & 0x7E0) | (b & 0x1F)
end

-- What generateMinimapImage stores for a screen colour: the low bit(s) of each channel dropped
-- (mask 0xF79E in 555, 0xFBDE in 565), a 565 colour then turned into 555.
local function stored555(w) return w & 0x779E end
local function stored565(w)
  w = w & 0xFBDE
  return ((w >> 1) & 0x7FE0) | (w & 0x1F)
end

-- The new words of a kind for a colour: the game's speckles kept around it, or flat.
-- the game's light factor (50..120 %) with only `dark` percent of its darkening kept
local function adjFactor(f, dark)
  if f >= 100 then return f end
  return 100 - ((100 - f) * dark) // 100
end

local function variantWords(kind, r, g, b, speckles)
  if speckles == nil then speckles = S.speckles end
  local keep = speckles / 100
  local list = vanilla[kind]
  local mr, mg, mb = 0, 0, 0
  for _, v in ipairs(list) do
    local vr, vg, vb = from555(v[1])
    mr, mg, mb = mr + vr, mg + vg, mb + vb
  end
  local n = #list
  mr, mg, mb = mr / n, mg / n, mb / n
  local out = {}
  for i, v in ipairs(list) do
    local nr, ng, nb = r, g, b
    if keep > 0 then
      local vr, vg, vb = from555(v[1])
      nr, ng, nb = r + (vr - mr) * keep, g + (vg - mg) * keep, b + (vb - mb) * keep
    end
    out[i] = { to555(nr, ng, nb), to565(nr, ng, nb) }
  end
  return out
end

-- colours: [kind] = { r, g, b } or nil (= the game's own colours)
local function applyTable(colours)
  for kind, info in ipairs(KINDS) do
    if info.offset then
      local c = colours[kind]
      local words = c and variantWords(kind, c[1], c[2], c[3]) or vanilla[kind]
      for i, w in ipairs(words) do
        local at = A.table + info.offset + (i - 1) * 4
        core.writeSmallInteger(at, w[1])
        core.writeSmallInteger(at + 2, w[2])
      end
    end
  end
end

---------------------------------------------------------------------------------------------
-- ground pictures
---------------------------------------------------------------------------------------------

-- The first frame of every gm and, for the ground gms, the frame range they own.
local function groundRanges()
  local firsts = {}
  for g = 0, GM_SLOTS - 1 do firsts[g] = u32(A.first + g * 4) end
  local ranges = {}
  for _, g in ipairs(GROUND_GMS) do
    local s = firsts[g]
    if s > 0 then
      local e = s + 4096
      for h = 0, GM_SLOTS - 1 do
        local x = firsts[h]
        if x > s and x < e then e = x end
      end
      ranges[#ranges + 1] = { s, e, g }
    end
  end
  return ranges, firsts
end

local function pixelSum(w, is565, acc)
  if is565 then
    acc[1] = acc[1] + ((w >> 11) & 31) * 255 / 31
    acc[2] = acc[2] + ((w >> 5) & 63) * 255 / 63
  else
    acc[1] = acc[1] + ((w >> 10) & 31) * 255 / 31
    acc[2] = acc[2] + ((w >> 5) & 31) * 255 / 31
  end
  acc[3] = acc[3] + (w & 31) * 255 / 31
end

-- The average colour of one tile picture: the diamond and the TGX part above it.
-- Returns { offset, r, g, b } or false.
local function frameColour(f, is565, dataBase)
  local offset = u32(A.offs + f * 4)
  local known = frames[f]
  if known ~= nil and (known == false or known[1] == offset) then return known end
  local header = A.hdr + f * 16
  if (core.readSmallInteger(header) & 0xFFFF) ~= 30 then
    frames[f] = false
    return false
  end
  local base = dataBase + offset
  local acc = { 0, 0, 0 }
  local count = 256
  local px = core.readBytes(base, 512)
  for i = 1, 512, 2 do
    pixelSum((px[i] & 0xFF) | ((px[i + 1] & 0xFF) << 8), is565, acc)
  end
  if (core.readByte(header + 0xC) & 0xFF) ~= 0 then
    local size = u32(A.sizes + f * 4) - 512
    if size > 0 and size < 0x100000 then
      local t = core.readBytes(base + 512, size)
      local i = 1
      while i <= size do
        local b = t[i] & 0xFF
        local kind, len = b >> 5, (b & 0x1F) + 1
        i = i + 1
        if kind == 0 then
          for _ = 1, len do
            if i + 1 > size then break end
            pixelSum((t[i] & 0xFF) | ((t[i + 1] & 0xFF) << 8), is565, acc)
            i = i + 2
          end
          count = count + len
        elseif kind == 2 then
          if i + 1 > size then break end
          local w = (t[i] & 0xFF) | ((t[i + 1] & 0xFF) << 8)
          i = i + 2
          for _ = 1, len do pixelSum(w, is565, acc) end
          count = count + len
        elseif kind ~= 1 and kind ~= 4 then
          break
        end
      end
    end
  end
  local result = { offset, acc[1] / count, acc[2] / count, acc[3] / count }
  frames[f] = result
  return result
end

local function pictureState()
  local is565 = (u32(A.pixfmt) == 0x565)
  if framesFormat ~= is565 then
    frames, framesFormat, learned, previewMap, setMaps = {}, is565, nil, nil, {}
  end
  return is565, u32(A.dataptr)
end

-- The kind of ground of a tile, exactly like renderMinimapTileColors (nil = black border).
local function classify(b0, b1, b2, b3, l2, h)
  if b0 & 0x30 ~= 0 then return nil end
  if b0 & 0x01 ~= 0 then return 1 end          -- sea
  if b2 & 0x20 ~= 0 then return 2 end          -- ford 0x200000
  if b2 & 0x10 ~= 0 then return 3 end          -- river 0x100000
  if b2 & 0x02 ~= 0 then return 4 end          -- boulders 0x20000
  if b0 & 0x80 ~= 0 then return 5 end          -- rocks
  if b2 & 0x04 ~= 0 then return 6 end          -- pebbles 0x40000
  if l2 & 0x40 ~= 0 then return 7 end          -- driven sand
  if l2 & 0x20 ~= 0 then return 8 end          -- beach
  local plain = b1 & 0x80 ~= 0                 -- 0x8000
  if plain and l2 & 0x10 ~= 0 then return 9 end
  if plain and l2 & 0x80 ~= 0 then return 10 end
  if plain and l2 & 0x01 ~= 0 then return 11 end
  if b2 & 0x08 ~= 0 then return 12 end         -- iron 0x80000
  if b3 & 0xA0 ~= 0 then return 13 end         -- marsh 0x20000000, oil 0x80000000
  if h > 16 and not S.highOwn then return KIND_SAND end -- the game: high ground is sand
  if l2 & 0x02 ~= 0 or b0 & 0x08 ~= 0 then return 14 end
  return 15
end

---------------------------------------------------------------------------------------------
-- learned colours (all maps)
---------------------------------------------------------------------------------------------

local function readUsage(text)
  local chunk = load(text, "saved colours", "t", {})
  local okRun, data = pcall(chunk or function() return nil end)
  if not okRun or type(data) ~= "table" or type(data.usage) ~= "table" then
    log(WARNING, "could not read the saved colours, starting fresh")
    return
  end
  -- files of another version or raised-ground setting count raised ground as sand
  local dropSand = (data.version ~= SAVE_VERSION or data.highOwn ~= S.highOwn)
  if type(data.meanHeight) == "number" and type(data.heightTiles) == "number" then
    meanHeight, heightTiles = data.meanHeight, data.heightTiles
  end
  if type(data.meanRaised) == "number" and type(data.raisedTiles) == "number" then
    meanRaised, raisedTiles = data.meanRaised, data.raisedTiles
  end
  if type(data.sets) == "table" then
    local ids = {}
    for id, set in pairs(data.sets) do
      if type(id) == "number" and type(set) == "table" and type(set.c) == "table" then
        local sp = set.s
        if sp == true then sp = 100 elseif sp == false or sp == nil then sp = 0 end
        sets[id] = { b = tonumber(set.b) or 100, h = tonumber(set.h) or 0, s = tonumber(sp) or 100,
          d = tonumber(set.d) or 100, k = tonumber(set.k) or 0,
          c = set.c, u = type(set.u) == "table" and set.u or nil, t = tonumber(set.t) or 0 }
        ids[#ids + 1] = id
      end
    end
    table.sort(ids, function(x, y) return sets[x].t < sets[y].t end)
    setOrder = ids
    if type(data.nextSet) == "number" then nextSet = data.nextSet end
  end
  for _, info in ipairs(KINDS) do
    local u = data.usage[info.key]
    if dropSand and info.key == "sand" then u = nil end
    if type(u) == "table" then
      local clean = {}
      for k, v in pairs(u) do
        if type(k) == "number" and type(v) == "number" and v > 0 then clean[k] = v end
      end
      usage[info.key] = clean
    end
  end
end

-- Loads the saved colours once the framework's user data is available (after afterInit).
local function loadUsage()
  if store then return true end
  store = userdata.interface()
  if not store then return false end
  local file = store:open(SAVE_FILE, "rb")
  if not file then
    local ok, old = pcall(io.open, OLD_SAVE_FILE, "rb")
    file = ok and old or nil
  end
  if file then
    local text = file:read("*a")
    file:close()
    readUsage(text)
  end
  return true
end

local function saveUsage()
  local lines = { "-- true-minimap-colours: which ground pictures each kind of ground used, over all maps",
    "-- (key = gm * 65536 + picture). Delete this file to forget them.", "return {",
    "  version = " .. SAVE_VERSION .. ",", "  highOwn = " .. tostring(S.highOwn) .. ",", "  meanHeight = " .. string.format("%.2f", meanHeight) .. ",",
    "  heightTiles = " .. math.floor(heightTiles) .. ",",
    "  meanRaised = " .. string.format("%.2f", meanRaised) .. ",",
    "  raisedTiles = " .. math.floor(raisedTiles) .. ",", "  usage = {" }
  for _, info in ipairs(KINDS) do
    local u = usage[info.key]
    if u and next(u) then
      local keys = {}
      for k in pairs(u) do keys[#keys + 1] = k end
      table.sort(keys)
      local parts = {}
      for _, k in ipairs(keys) do parts[#parts + 1] = string.format("[%d]=%d", k, u[k]) end
      lines[#lines + 1] = "    " .. info.key .. " = { " .. table.concat(parts, ", ") .. " },"
    end
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "  nextSet = " .. nextSet .. ","
  lines[#lines + 1] = "  sets = {"
  for age, id in ipairs(setOrder) do
    local set = sets[id]
    local cs, us = {}, {}
    for kind = 1, #KINDS do
      local c = set.c[kind]
      if type(c) == "table" then
        cs[#cs + 1] = string.format("[%d]={%.1f,%.1f,%.1f}", kind, c[1], c[2], c[3])
      end
      local u = set.u and set.u[kind]
      if type(u) == "table" then
        local parts = {}
        for k, n in pairs(u) do parts[#parts + 1] = string.format("[%d]=%d", k, n) end
        us[#us + 1] = string.format("[%d]={%s}", kind, table.concat(parts, ","))
      end
    end
    lines[#lines + 1] = string.format(
      "    [%d] = { t = %d, b = %d, h = %d, s = %d, d = %d, k = %d, c = { %s }, u = %s },",
      id, age, set.b, set.h, set.s, set.d, set.k, table.concat(cs, ", "),
      set.u and ("{ " .. table.concat(us, ", ") .. " }") or "nil")
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "}"
  local file = store:open(SAVE_FILE, "wb")
  if not file then
    log(WARNING, "could not write the saved colours")
    return
  end
  file:write(table.concat(lines, "\n"), "\n")
  file:close()
end

-- The colour of every kind from the pictures all maps used, read from the pictures loaded now.
local function learnedColours()
  if learned then return learned end
  local is565, dataBase = pictureState()
  if dataBase == 0 then return {} end
  local _, firsts = groundRanges()
  local out = {}
  for kind, info in ipairs(KINDS) do
    local u = usage[info.key]
    if u then
      local r, g, b, n = 0, 0, 0, 0
      for key, tiles in pairs(u) do
        local gm, picture = key >> 16, key & 0xFFFF
        local first = firsts[gm]
        if first and first > 0 then
          local c = frameColour(first + picture, is565, dataBase)
          if c then
            r, g, b, n = r + c[2] * tiles, g + c[3] * tiles, b + c[4] * tiles, n + tiles
          end
        end
      end
      if n > 0 then out[kind] = { r / n, g / n, b / n } end
    end
  end
  learned = out
  return out
end

---------------------------------------------------------------------------------------------
-- the whole-map scan (map start)
---------------------------------------------------------------------------------------------

-- The colours just put in the table get a set number (the same as last time if nothing changed),
-- which the save hook writes into every preview saved from now on.
local function registerSet(colours, used, tilesOf)
  local parts = { S.brightness, S.heightBoost, S.speckles, S.slopeDark, S.hill }
  for kind = 1, #KINDS do
    local c = colours[kind]
    parts[#parts + 1] = c and string.format("%d,%d,%d", clamp(c[1]), clamp(c[2]), clamp(c[3])) or "-"
  end
  local signature = table.concat(parts, ";")
  if signature == lastSignature and sets[currentSet] then return false end
  lastSignature = signature
  local id = nextSet
  nextSet = nextSet % 0x7FFF + 1
  local u = nil
  if S.perMap then
    u = {}
    for kind = 1, #KINDS do
      if tilesOf[kind] >= MIN_TILES then
        local keys = {}
        for k in pairs(used[kind]) do keys[#keys + 1] = k end
        table.sort(keys, function(x, y) return used[kind][x] > used[kind][y] end)
        local top = {}
        for i = 1, math.min(#keys, SET_FRAMES) do top[keys[i]] = used[kind][keys[i]] end
        u[kind] = top
      end
    end
  end
  local copy = {}
  for kind, c in pairs(colours) do copy[kind] = { c[1], c[2], c[3] } end
  if sets[id] then
    for i, old in ipairs(setOrder) do if old == id then table.remove(setOrder, i); break end end
  end
  sets[id] = { b = S.brightness, h = S.heightBoost, s = S.speckles, d = S.slopeDark, k = S.hill,
    c = copy, u = u }
  setOrder[#setOrder + 1] = id
  while #setOrder > SET_KEEP do
    sets[table.remove(setOrder, 1)] = nil
  end
  currentSet = id
  core.writeInteger(A.setId, id)
  return true
end

local function scanMap()
  if not loadUsage() then return end
  local is565, dataBase = pictureState()
  if dataBase == 0 then return end
  local ranges = groundRanges()
  local sums, tilesOf, used = {}, {}, {}
  local heightSum, heightCount = 0, 0
  local raisedSum, raisedCount = 0, 0
  for kind = 1, #KINDS do sums[kind], tilesOf[kind], used[kind] = { 0, 0, 0 }, 0, {} end

  local rangeCount = #ranges
  local keyOf = {}  -- [frame] = gm * 65536 + picture, or false
  local colourOf = {} -- [frame] = frameColour result, for this scan
  for start = 0, TILES - 1, CHUNK do
    local gfx = core.readBytes(A.gfx + start * 2, CHUNK * 2)
    local l1 = core.readBytes(A.logic + start * 4, CHUNK * 4)
    local l2 = core.readBytes(A.logic2 + start, CHUNK)
    local hh = core.readBytes(A.height + start, CHUNK)
    for k = 0, CHUNK - 1 do
      local f = (gfx[2 * k + 1] & 0xFF) | ((gfx[2 * k + 2] & 0xFF) << 8)
      if f ~= 0 then
        local key = keyOf[f]
        if key == nil then
          key = false
          for r = 1, rangeCount do
            local range = ranges[r]
            if f >= range[1] and f < range[2] then
              key = range[3] * 65536 + (f - range[1])
              break
            end
          end
          keyOf[f] = key
        end
        if key then
          local q = 4 * k
          local kind = classify(l1[q + 1] & 0xFF, l1[q + 2] & 0xFF, l1[q + 3] & 0xFF,
            l1[q + 4] & 0xFF, l2[k + 1] & 0xFF, hh[k + 1] & 0xFF)
          if kind then
            local c = colourOf[f]
            if c == nil then
              c = frameColour(f, is565, dataBase)
              colourOf[f] = c
            end
            if c then
              local s = sums[kind]
              s[1], s[2], s[3] = s[1] + c[2], s[2] + c[3], s[3] + c[4]
              tilesOf[kind] = tilesOf[kind] + 1
              local h = hh[k + 1] & 0xFF
              local ch = h < HEIGHT_TOP and h or HEIGHT_TOP
              heightSum = heightSum + ch
              heightCount = heightCount + 1
              if h > 16 and kind >= 14 then
                local r = sums[KIND_RAISED]
                r[1], r[2], r[3] = r[1] + c[2], r[2] + c[3], r[3] + c[4]
                tilesOf[KIND_RAISED] = tilesOf[KIND_RAISED] + 1
                local ru = used[KIND_RAISED]
                ru[key] = (ru[key] or 0) + 1
                raisedSum, raisedCount = raisedSum + ch, raisedCount + 1
              end
              local u = used[kind]
              u[key] = (u[key] or 0) + 1
            end
          end
        end
      end
    end
  end

  -- remember what this map used
  local any = false
  for kind, info in ipairs(KINDS) do
    if tilesOf[kind] > 0 then
      any = true
      local u = usage[info.key] or {}
      local total = 0
      for key, n in pairs(used[kind]) do
        u[key] = (u[key] or 0) + n
      end
      for _, n in pairs(u) do total = total + n end
      if total > USAGE_LIMIT then
        for key, n in pairs(u) do
          local half = n // 2
          u[key] = half > 0 and half or nil
        end
      end
      usage[info.key] = u
    end
  end
  if not any then return end
  if heightCount > 0 then
    local w = math.min(heightTiles, HEIGHT_WEIGHT_CAP)
    meanHeight = (meanHeight * w + heightSum) / (w + heightCount)
    heightTiles = w + heightCount
  end
  if raisedCount > 0 then
    local w = math.min(raisedTiles, HEIGHT_WEIGHT_CAP)
    meanRaised = (meanRaised * w + raisedSum) / (w + raisedCount)
    raisedTiles = w + raisedCount
  end
  learned, previewMap = nil, nil

  local colours = {}
  local global = learnedColours()
  local parts = {}
  for kind, info in ipairs(KINDS) do
    local n = tilesOf[kind]
    if S.perMap and n >= MIN_TILES then
      local s = sums[kind]
      colours[kind] = { s[1] / n, s[2] / n, s[3] / n }
    else
      colours[kind] = global[kind]
    end
    local c = colours[kind]
    if c then
      parts[#parts + 1] = string.format("%s #%02X%02X%02X (%d)", info.key, clamp(c[1]), clamp(c[2]),
        clamp(c[3]), n)
    end
  end
  applyTable(colours)
  registerSet(colours, used, tilesOf)
  saveUsage()
  log(INFO, "minimap colours (set " .. currentSet .. ") - " .. table.concat(parts, ", "))
end

---------------------------------------------------------------------------------------------
-- previews
---------------------------------------------------------------------------------------------

local function buildPreviewMap()
  local global = learnedColours()
  local map = {}
  -- the live minimap's brightness, with the height boost of the average ground height (a saved
  -- preview has no heights)
  local light = S.brightness + math.floor(meanHeight * S.heightBoost / HEIGHT_TOP + 0.5)
  local lightRaised = S.brightness + math.floor(meanRaised * S.heightBoost / HEIGHT_TOP + 0.5)
  -- what each kind's old colours turn into
  local plan = {}
  for kind, info in ipairs(KINDS) do
    if info.offset then
      local c, l = global[kind], light
      -- in a preview saved by the normal game the sand colours are mostly raised ground
      if kind == KIND_SAND and S.highOwn then
        local raised = global[KIND_RAISED] or global[KIND_EARTH]
        if raised then c, l = raised, (raisedTiles > 0 and lightRaised or light) end
      end
      if c then plan[#plan + 1] = { kind = kind, words = variantWords(kind, c[1], c[2], c[3]), light = l } end
    end
  end
  -- Saved colours lose their low bits, so several light levels of different speckles can end
  -- up as the same stored colour: the light levels closest to 100 % (the most common) go first.
  local factors = {}
  for _, f in ipairs(scales) do factors[#factors + 1] = f end
  table.sort(factors, function(x, y) return math.abs(x - 100) < math.abs(y - 100) end)
  for _, factor in ipairs(factors) do
    for _, p in ipairs(plan) do
      for i, v in ipairs(vanilla[p.kind]) do
        local new = scale555(p.words[i][1], adjFactor(factor, S.slopeDark) * p.light // 100)
        local k555, k565 = stored555(scale555(v[1], factor)), stored565(scale565(v[2], factor))
        if map[k555] == nil then map[k555] = new end
        if map[k565] == nil then map[k565] = new end
      end
    end
  end
  previewMap = map
  return map
end

-- Old previews: every pixel whose colour came after the 256 palette colours were taken was saved
-- as index 0. After the first pixel that got index 255, an index 0 is such a lost pixel: it takes
-- the colour of the pixel above it (already repaired) or, failing that, its neighbour.
local PREVIEW_SIZE = 200
local function repairOverflow(state)
  local at = state + 0x4E444
  local count = PREVIEW_SIZE * PREVIEW_SIZE
  local px = core.readBytes(at, count)
  local start = nil
  for i = 1, count do
    px[i] = px[i] & 0xFF
    if start == nil and px[i] == 255 then start = i end
  end
  if start == nil then return 0 end
  local fixed = 0
  for i = start + 1, count do
    if px[i] == 0 then
      local x = (i - 1) % PREVIEW_SIZE
      local v = nil
      if i > PREVIEW_SIZE and px[i - PREVIEW_SIZE] ~= 0 then v = px[i - PREVIEW_SIZE]
      elseif x > 0 and px[i - 1] ~= 0 then v = px[i - 1]
      else
        for j = i + 1, i + PREVIEW_SIZE - 1 - x do
          if px[j] ~= 0 then v = px[j]; break end
        end
      end
      if v then px[i] = v; fixed = fixed + 1 end
    end
  end
  if fixed > 0 then core.writeBytes(at, px) end
  return fixed
end

-- A tagged preview: every colour the set could produce (all speckles, light levels and heights)
-- -> the same speckle, light level and height drawn with the pictures loaded now.
local function setMap(id)
  if setMaps[id] then return setMaps[id] end
  local set = sets[id]
  if not set then return nil end
  local is565, dataBase = pictureState()
  local global = learnedColours()
  local _, firsts = groundRanges()
  local plan = {}
  for kind, info in ipairs(KINDS) do
    local old = set.c[kind]
    if info.offset and type(old) == "table" then
      local now = global[kind]
      local u = set.u and set.u[kind]
      if type(u) == "table" then
        local r, g, b, n = 0, 0, 0, 0
        for key, tiles in pairs(u) do
          local first = firsts[key >> 16]
          if first and first > 0 then
            local c = frameColour(first + (key & 0xFFFF), is565, dataBase)
            if c then r, g, b, n = r + c[2] * tiles, g + c[3] * tiles, b + c[4] * tiles, n + tiles end
          end
        end
        if n > 0 then now = { r / n, g / n, b / n } end
      end
      if now then
        plan[#plan + 1] = { kind = kind, from = variantWords(kind, old[1], old[2], old[3], set.s),
          to = variantWords(kind, now[1], now[2], now[3]) }
      end
    end
  end
  -- every light the set could give a tile: light factor x T / 100, T = brightness + height boost
  -- + hill shading; drawn now with the same factor and boost/shading, today's brightness.
  -- The most common (factor 100 %, T near the brightness) go first.
  local steps = {}
  local low = set.b - (set.k > 0 and SHADE_MAX or 0)
  local high = set.b + set.h + (set.k > 0 and SHADE_MAX or 0)
  if low < 10 then low = 10 end
  for _, factor in ipairs(scales) do
    for t = low, high do
      local now = t - set.b + S.brightness
      if now < 10 then now = 10 end
      steps[#steps + 1] = { factor = factor, t = t,
        from = adjFactor(factor, set.d) * t // 100,
        to = adjFactor(factor, S.slopeDark) * now // 100 }
    end
  end
  table.sort(steps, function(x, y)
    local dx, dy = math.abs(x.factor - 100), math.abs(y.factor - 100)
    if dx ~= dy then return dx < dy end
    return math.abs(x.t - set.b) < math.abs(y.t - set.b)
  end)
  local map = {}
  for _, st in ipairs(steps) do
    for _, p in ipairs(plan) do
      for i, w in ipairs(p.from) do
        local new = scale555(p.to[i][1], st.to)
        local k555, k565 = stored555(scale555(w[1], st.from)), stored565(scale565(w[2], st.from))
        if map[k555] == nil then map[k555] = new end
        if map[k565] == nil then map[k565] = new end
      end
    end
  end
  setMaps[id] = map
  return map
end

local function recolourPalette(state)
  if not loadUsage() then return end
  local palette = state + 0x4E244
  local _, dataBase = pictureState()
  local marker = core.readSmallInteger(palette + 255 * 2) & 0xFFFF
  if marker & 0x8000 ~= 0 and (marker & 0x7FFF) ~= 0 then
    -- saved by this module: redraw from that set's pictures, as they look now
    if dataBase == 0 then return end
    local map = setMap(marker & 0x7FFF)
    if not map then return end
    for i = 0, 254 do
      local at = palette + i * 2
      local w = core.readSmallInteger(at) & 0xFFFF
      local new = map[w]
      if new ~= nil and new ~= w then core.writeSmallInteger(at, new) end
    end
    return
  end
  pcall(repairOverflow, state)
  if dataBase == 0 then return end
  local map = previewMap or buildPreviewMap()
  if next(map) == nil then return end
  for i = 0, 255 do
    local at = palette + i * 2
    local w = core.readSmallInteger(at) & 0xFFFF
    local new = map[w]
    if new ~= nil and new ~= w then core.writeSmallInteger(at, new) end
  end
end

---------------------------------------------------------------------------------------------
-- enable
---------------------------------------------------------------------------------------------

local HOOK_REDRAW = [[
  cmp dword [esp + 4], 0
  jne tmc_orig
  cmp dword [esp + 8], 0x64
  jne tmc_orig
  call PAD
tmc_orig:
  cmp dword [MAPSIZE], 0xC8
  jmp RESUME
]]

-- Replaces "cmp ecx,2 / mov [esp+0x78],eax / je skip / cmp [esp+0x10],0 / mov edi,[factors+ecx*4]":
-- every tile is scaled (the 100 % level too) by its light factor x (brightness + height boost +
-- hill shading) / 100. esi still holds the tile's height, [esp+0x28] points at the tile's entry in
-- the minimap's tile list: the entry before it is the pixel to the left, 401 entries back (a 200
-- and a 201 row) the pixel two rows above. Ground rising towards the top left is lit, falling shaded.
-- Ends with the cmp the next jne reads.
local HOOK_LIGHT = [[
  mov [esp + 0x78], eax
  mov edi, [ecx*4 + FACTORS]
  push eax
  push edx
  push ebx
  mov eax, esi
  cmp eax, HEIGHT_TOP
  jbe tmc_low
  mov eax, HEIGHT_TOP
tmc_low:
  imul eax, eax, HEIGHT_BOOST
  xor edx, edx
  mov ecx, HEIGHT_TOP
  div ecx
  add eax, BRIGHTNESS
  mov ebx, eax
  mov ecx, [esp + 0x28 + 12]
  mov eax, [ecx - 4]
  cmp eax, TILES
  jae tmc_left_own
  movzx edx, byte [eax + HEIGHTS]
  jmp tmc_left_done
tmc_left_own:
  mov edx, esi
tmc_left_done:
  mov eax, [ecx - 401*4]
  cmp eax, TILES
  jae tmc_up_own
  movzx eax, byte [eax + HEIGHTS]
  jmp tmc_up_done
tmc_up_own:
  mov eax, esi
tmc_up_done:
  add edx, eax
  mov eax, esi
  add eax, eax
  sub eax, edx
  imul eax, eax, HILL
  cdq
  mov ecx, 40
  idiv ecx
  cmp eax, SHADE_MAX
  jle tmc_s1
  mov eax, SHADE_MAX
tmc_s1:
  mov ecx, eax
  neg ecx
  cmp ecx, SHADE_MAX
  jle tmc_s2
  xor eax, eax
  sub eax, SHADE_MAX
tmc_s2:
  add ebx, eax
  cmp ebx, 10
  jge tmc_s3
  mov ebx, 10
tmc_s3:
  mov eax, ebx
  imul eax, edi
  xor edx, edx
  mov ecx, 100
  div ecx
  mov edi, eax
  pop ebx
  pop edx
  pop eax
  cmp dword [esp + 0x10], 0
  jmp RESUME
]]

-- Saving a preview: once the 256 palette colours are taken the game gives every further colour
-- index 0 (often a dark corner colour). This takes the nearest palette colour instead. Only 255
-- colours are used: entry 255 carries the colour set number (0x8000 | set).
-- ecx = the pixel's colour (screen format, low bits masked), [esp+0x18] the palette, edx pixel,
-- ebp the index buffer. Replaces "cmp ebx,0x100 / jge full".
local HOOK_PALETTE = [[
  mov eax, [SETID]
  or eax, 0x8000
  mov [esp + 0x18 + 0x1FE], ax
  cmp ebx, 0xFF
  jl ADD_NEW
  push ebx
  push ebp
  push esi
  push edx
  mov eax, ecx
  cmp dword [PIXFMT], 0x565
  jne tmc_t555
  shr eax, 1
  and eax, 0x7FE0
  and ecx, 0x1F
  or eax, ecx
tmc_t555:
  mov ecx, eax
  shr ecx, 10
  and ecx, 31
  mov [SCRATCH], ecx
  mov ecx, eax
  shr ecx, 5
  and ecx, 31
  mov [SCRATCH + 4], ecx
  and eax, 31
  mov [SCRATCH + 8], eax
  mov ebp, 0x7FFFFFFF
  xor edi, edi
  xor edx, edx
tmc_next:
  movzx eax, word [esp + edx*2 + 0x28]
  cmp dword [PIXFMT], 0x565
  jne tmc_c555
  mov ecx, eax
  shr eax, 1
  and eax, 0x7FE0
  and ecx, 0x1F
  or eax, ecx
tmc_c555:
  mov ecx, eax
  shr ecx, 10
  and ecx, 31
  sub ecx, [SCRATCH]
  imul ecx, ecx
  lea ebx, [ecx + ecx*2]
  mov ecx, eax
  shr ecx, 5
  and ecx, 31
  sub ecx, [SCRATCH + 4]
  imul ecx, ecx
  lea ebx, [ebx + ecx*4]
  mov ecx, eax
  and ecx, 31
  sub ecx, [SCRATCH + 8]
  imul ecx, ecx
  lea ebx, [ebx + ecx*2]
  cmp ebx, ebp
  jae tmc_worse
  mov ebp, ebx
  mov edi, edx
tmc_worse:
  add edx, 1
  cmp edx, 0xFF
  jl tmc_next
  mov eax, edi
  pop edx
  pop esi
  pop ebp
  pop ebx
  mov [edx + ebp], al
  jmp DONE
]]

local HOOK_PREVIEW = [[
  call PAD
  lea esi, [ebx + 0x4E244]
  ret
]]

local function readSettings(config)
  config = config or {}
  local function flag(name, default)
    local v = config[name]
    if v == nil then return default end
    return v == true or v == "true"
  end
  S.colours = flag("colours", false)
  S.perMap = flag("per_map", false)
  S.previews = flag("previews", false)
  S.highOwn = flag("high_ground_own", false)
  local function num(name, default, lo, hi)
    local v = tonumber(config[name])
    if v == nil then v = default end
    v = math.floor(v)
    if v < lo then v = lo end
    if v > hi then v = hi end
    return v
  end
  S.heightBoost = num("height_brightness", 0, 0, 150)
  S.brightness = num("brightness", 100, 50, 200)
  S.speckles = num("speckles", 100, 0, 100)
  S.slopeDark = num("slope_shading", 100, 0, 100)
  S.hill = num("hill_shading", 0, 0, 300)
end

-- The colour table and the game's own colours in it.
local function readTable()
  A.table = u32(found.light + 21)
  for i = 0, 7 do scales[i + 1] = core.readInteger(A.table + i * 4) end
  for kind, info in ipairs(KINDS) do
    if info.offset then
      local list = {}
      for v = 1, info.variants do
        local at = A.table + info.offset + (v - 1) * 4
        list[v] = { core.readSmallInteger(at) & 0xFFFF, core.readSmallInteger(at + 2) & 0xFFFF }
      end
      vanilla[kind] = list
    end
  end
  for kind, info in ipairs(KINDS) do
    if info.like then vanilla[kind] = vanilla[info.like] end
  end
end

local function enableColours()
  A.logic = u32(found.layers + 3)
  A.logic2 = u32(found.layers + 13)
  A.height = u32(found.layers + 28)
  A.pixfmt = u32(found.pixfmt + 2)
  A.gfx = u32(found.gfx + 4)
  A.offs = u32(found.img + 3)
  A.hdr = u32(found.img + 0x1C) - 0xC
  A.sizes = u32(found.img + 0x26)
  A.dataptr = u32(found.data + 9)
  A.first = u32(found.first + 2) - 14 * 4
  local redrawAt = found.pair + 0x40
  A.mapsize = u32(redrawAt + 2)

  -- whole minimap redraw: lua scan, then the game's own code
  local redrawPad = utils.createLuaFunctionWrapper(function(registers)
    local ok, err = pcall(scanMap)
    if not ok then log(WARNING, tostring(err)) end
    return registers
  end)
  local redraw = core.allocateAssembly(HOOK_REDRAW, { PAD = redrawPad, MAPSIZE = A.mapsize,
    RESUME = redrawAt + 10 })
  core.writeCode(redrawAt, { core.jmpTo(redraw), 0x90, 0x90, 0x90, 0x90, 0x90 })

  -- saving a preview: nearest palette colour once all 256 are taken, instead of index 0
  local paletteLoop = found.palette
  local scratch = core.allocate(16, true)
  A.setId = scratch + 12
  local paletteHook = core.allocateAssembly(HOOK_PALETTE, { PIXFMT = A.pixfmt, SCRATCH = scratch,
    SETID = A.setId, ADD_NEW = paletteLoop + 0x25, DONE = paletteLoop + 0x3B })
  core.writeCode(paletteLoop + 0x1D, { core.jmpTo(paletteHook), 0x90, 0x90, 0x90 })
end

local function enablePreviews()
  -- saved previews: recolour the palette before the game reads it
  local previewPad = utils.createLuaFunctionWrapper(function(registers)
    local ok, err = pcall(recolourPalette, registers.EBX)
    if not ok then log(WARNING, tostring(err)) end
    return registers
  end)
  local previewHook = core.allocateAssembly(HOOK_PREVIEW, { PAD = previewPad })
  core.writeCode(found.preview, { core.callTo(previewHook), 0x90 })
end

-- brightness by height (and overall), on every minimap tile
local function enableShading()
  local light = found.light
  -- the light factors with the slope darkening cut down
  local factors = core.allocate(32, true)
  for i = 1, 8 do core.writeInteger(factors + (i - 1) * 4, adjFactor(scales[i], S.slopeDark)) end
  local lightHook = core.allocateAssembly(HOOK_LIGHT, { FACTORS = factors,
    HEIGHT_TOP = HEIGHT_TOP, HEIGHT_BOOST = S.heightBoost, BRIGHTNESS = S.brightness,
    TILES = TILES, HEIGHTS = u32(found.layers + 28), HILL = S.hill, SHADE_MAX = SHADE_MAX,
    RESUME = light + 25 })
  local code = { core.jmpTo(lightHook) }
  for _ = 1, 20 do code[#code + 1] = 0x90 end
  core.writeCode(light, code)
end

function M:enable(config)
  readSettings(config)
  local shading = S.heightBoost ~= 0 or S.brightness ~= 100 or S.slopeDark ~= 100 or S.hill ~= 0

  if S.highOwn then
    if resolve("Raised ground keeps its own colour", { "high" }) then
      -- the "higher than 16: sand" jump is removed
      core.writeCode(found.high + 3, { 0x90, 0x90, 0x90, 0x90, 0x90, 0x90 })
    else
      S.highOwn = false
    end
  end

  if shading and resolve("Minimap brightness and shading", { "light", "layers" }) then
    readTable()
    enableShading()
  end

  if S.colours and resolve("Ground colours from the ground pictures",
      { "light", "layers", "pixfmt", "pair", "gfx", "img", "data", "first", "palette" }) then
    if not A.table then readTable() end
    enableColours()
    if S.previews and resolve("Recolour map previews", { "preview" }) then enablePreviews() end
  end
end

function M:disable() end

return M
