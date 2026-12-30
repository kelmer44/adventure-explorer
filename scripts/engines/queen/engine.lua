-- ============================================================================
-- Adventure Explorer - Engine Script: Flight of the Amazon Queen
-- ============================================================================
-- Interactive Binary Illusions / Renegade, 1995. DOS/Amiga.
--
-- All resources in a single bundle: queen.1 (original) or queen.1c (rebuilt).
-- queen.1c starts with a 13-byte QTBL header:
--   4 magic "QTBL" + 6 version string + 2 padding + 1 compression type
-- Then uint16 BE entry count, followed by entries (21 bytes each):
--   12 filename (null-padded) + 1 bundle + 4 BE offset + 4 BE size
--
-- Resource types by extension:
--   .PCX  Room backgrounds (standard PCX, 8-bit indexed, RLE)
--   .BBK  Sprite banks ("Bob Banks" - animation frames)
--   .ACT  Actor sprite banks (same format as BBK)
--   .SB   Speech/sound banks
--   .SAM  Sound samples
--   .DOG  Dialog data
--   .CUT  Cutaway scene data
--   .LUM  Dynamic lighting deltas
--   .MSK  Lighting masks
--   .CRD  Credits text
--   .JAS  Main game data
--
-- PCX format: standard 128-byte header, RLE compressed, 256-color palette
--   at end (0x0C marker + 768 bytes). Dimensions 320x200 or 640x200.
--
-- BBK/ACT format (DOS):
--   uint16 LE frame count
--   Per frame: uint16 LE width, height, xhotspot, yhotspot
--              then width*height raw 8-bit pixels (index 0 = transparent)
--   Hotspots are the draw anchor: a bank animates correctly when every frame
--   is aligned on its hotspot. Sprite pixels are drawn with the room's PCX
--   palette; palette index 0 is a transparent mask in the game's blit.
-- ============================================================================

local engine = {}
engine.name        = "Flight of the Amazon Queen"
engine.id          = "queen"
engine.description = "Flight of the Amazon Queen (1995, IBI/Renegade)"
engine.version     = "1.0"

-- ============================================================================
-- Binary helpers
-- ============================================================================

local function u8(data, pos)
    return data:byte(pos)
end

local function u16le(data, pos)
    return data:byte(pos) + data:byte(pos + 1) * 256
end

local function u16be(data, pos)
    return data:byte(pos) * 256 + data:byte(pos + 1)
end

local function u32be(data, pos)
    return data:byte(pos) * 16777216 + data:byte(pos + 1) * 65536
         + data:byte(pos + 2) * 256 + data:byte(pos + 3)
end

-- ============================================================================
-- Resource table parser
-- ============================================================================

local QTBL_HEADER_SIZE = 13    -- 4 magic + 6 version + 2 pad + 1 compression
local ENTRY_COUNT_SIZE = 2     -- uint16 BE
local ENTRY_SIZE       = 21    -- 12 name + 1 bundle + 4 offset + 4 size

local function find_datafile(game_path)
    for _, name in ipairs({"queen.1c", "queen.1", "QUEEN.1C", "QUEEN.1"}) do
        local path = game_path .. "/" .. name
        if file_exists(path) then return path end
    end
    return nil
end

local function parse_resource_table(game_path)
    local path = find_datafile(game_path)
    if not path then return nil end

    local fh = file_open(path)
    if not fh then return nil end

    -- Read header
    local header = file_read(fh, 0, QTBL_HEADER_SIZE)
    if not header or #header < QTBL_HEADER_SIZE then
        file_close(fh)
        return nil
    end

    local magic = header:sub(1, 4)
    if magic ~= "QTBL" then
        -- Original queen.1 without embedded table - not supported yet
        file_close(fh)
        log_warn("Original queen.1 format not supported (no QTBL header). Use queen.1c instead.")
        return nil
    end

    local version = header:sub(5, 10)
    local compression = u8(header, 13)

    -- Read entry count
    local count_data = file_read(fh, QTBL_HEADER_SIZE, ENTRY_COUNT_SIZE)
    if not count_data or #count_data < 2 then
        file_close(fh)
        return nil
    end
    local entry_count = u16be(count_data, 1)

    -- Read all entries
    local table_start = QTBL_HEADER_SIZE + ENTRY_COUNT_SIZE
    local table_size = entry_count * ENTRY_SIZE
    local table_data = file_read(fh, table_start, table_size)
    file_close(fh)

    if not table_data or #table_data < table_size then
        return nil
    end

    local entries = {}
    for i = 0, entry_count - 1 do
        local base = i * ENTRY_SIZE + 1
        -- Extract null-terminated filename from 12-byte field
        local raw_name = table_data:sub(base, base + 11)
        local null_pos = raw_name:find("\0")
        local name = null_pos and raw_name:sub(1, null_pos - 1) or raw_name
        local bundle = u8(table_data, base + 12)
        local offset = u32be(table_data, base + 13)
        local size   = u32be(table_data, base + 17)

        entries[#entries + 1] = {
            name   = name,
            bundle = bundle,
            offset = offset,
            size   = size
        }
    end

    return {
        path        = path,
        version     = version,
        compression = compression,
        entries     = entries
    }
end

-- ============================================================================
-- PCX decoder (8-bit, RLE)
-- ============================================================================

local function decode_pcx(data)
    if not data or #data < 129 then return nil end

    local bpp      = u8(data, 4)
    local xmin     = u16le(data, 5)
    local ymin     = u16le(data, 7)
    local xmax     = u16le(data, 9)
    local ymax     = u16le(data, 11)
    local nplanes  = u8(data, 66)
    local bytespl  = u16le(data, 67)

    local width  = xmax - xmin + 1
    local height = ymax - ymin + 1

    if width <= 0 or height <= 0 or width > 1024 or height > 512 then
        return nil
    end

    -- Decode RLE pixel data starting after 128-byte header
    local pixels = {}
    local pos = 129
    local total = bytespl * nplanes * height
    local n = 0

    while n < total and pos <= #data do
        local b = data:byte(pos)
        pos = pos + 1
        if b >= 192 then
            local count = b - 192
            local value = (pos <= #data) and data:byte(pos) or 0
            pos = pos + 1
            for _ = 1, count do
                n = n + 1
                pixels[n] = value
            end
        else
            n = n + 1
            pixels[n] = b
        end
    end

    -- For single-plane 8bpp, pixels are direct palette indices
    -- Trim to actual image dimensions (bytespl may be padded)
    if bytespl > width then
        local trimmed = {}
        local idx = 0
        for row = 0, height - 1 do
            for col = 0, width - 1 do
                idx = idx + 1
                trimmed[idx] = pixels[row * bytespl + col + 1] or 0
            end
        end
        pixels = trimmed
    end

    -- Read 256-color palette from end of data (0x0C marker + 768 bytes)
    local palette = {}
    for i = 0, 767 do palette[i + 1] = 0 end

    -- Standard PCX: the last 768 bytes are the palette, preceded by a 0x0C
    -- marker (so the marker sits at offset #data-768).
    if #data >= 769 then
        local pal_offset = #data - 768
        local marker = data:byte(pal_offset)
        if marker == 0x0C then
            for i = 0, 255 do
                palette[i * 3 + 1] = data:byte(pal_offset + 1 + i * 3) or 0
                palette[i * 3 + 2] = data:byte(pal_offset + 2 + i * 3) or 0
                palette[i * 3 + 3] = data:byte(pal_offset + 3 + i * 3) or 0
            end
        end
    end

    return {
        width   = width,
        height  = height,
        pixels  = pixels,
        palette = palette
    }
end

-- ============================================================================
-- BBK/ACT sprite bank decoder
-- ============================================================================

local function decode_sprite_bank(data)
    if not data or #data < 2 then return nil end

    local frame_count = u16le(data, 1)
    if frame_count <= 0 or frame_count > 5000 then return nil end

    local frames = {}
    local pos = 3  -- after 2-byte frame count

    for i = 1, frame_count do
        if pos + 8 > #data + 1 then break end

        local w  = u16le(data, pos)
        local h  = u16le(data, pos + 2)
        local xh = u16le(data, pos + 4)
        local yh = u16le(data, pos + 6)
        pos = pos + 8

        local pixel_count = w * h
        if w > 0 and h > 0 and pos + pixel_count - 1 <= #data then
            local pixels = {}
            for p = 1, pixel_count do
                pixels[p] = data:byte(pos + p - 1)
            end
            frames[#frames + 1] = {
                index   = i - 1,
                width   = w,
                height  = h,
                xhotspot = xh,
                yhotspot = yh,
                pixels  = pixels
            }
        end
        pos = pos + pixel_count
    end

    return frames
end

-- ============================================================================
-- Palette helpers
-- ============================================================================

local TRANSPARENT = { 255, 0, 255 }

local function grayscale_palette()
    local pal = {}
    for i = 0, 255 do
        pal[i * 3 + 1] = i; pal[i * 3 + 2] = i; pal[i * 3 + 3] = i
    end
    return pal
end

-- Read the 256-color palette embedded in a PCX resource.
local function load_pcx_palette(rt, entry)
    if not entry then return nil end
    local fh = file_open(rt.path)
    if not fh then return nil end
    local data = file_read(fh, entry.offset, entry.size)
    file_close(fh)
    local pcx = decode_pcx(data)
    if not pcx then return nil end
    return pcx.palette
end

-- Sprite rendering palette: index 0 is the transparency mask in bob blits,
-- rendered as magenta so the masked areas stay visible against the art.
local function sprite_palette(pal)
    local p = {}
    for i = 1, 768 do p[i] = (pal and pal[i]) or 0 end
    p[1], p[2], p[3] = TRANSPARENT[1], TRANSPARENT[2], TRANSPARENT[3]
    return p
end

local function palette_swatch(pal, desc)
    local CELL, GRID = 16, 16
    local SIZE = CELL * GRID
    local rgb, n = {}, 0
    for py = 0, SIZE - 1 do
        for px = 0, SIZE - 1 do
            local ci = math.floor(py / CELL) * GRID + math.floor(px / CELL)
            rgb[n + 1] = pal[ci * 3 + 1]
            rgb[n + 2] = pal[ci * 3 + 2]
            rgb[n + 3] = pal[ci * 3 + 3]
            n = n + 3
        end
    end
    return { type = "image", image = image_create_rgb(SIZE, SIZE, rgb), description = desc }
end

-- Find a resource entry by exact name
local function find_entry(entries, name)
    for _, entry in ipairs(entries) do
        if entry.name == name then return entry end
    end
    return nil
end

-- ============================================================================
-- Sprite bank loaders
-- ============================================================================

local function read_bank(rt, entry)
    local fh = file_open(rt.path)
    if not fh then return nil end
    local data = file_read(fh, entry.offset, entry.size)
    file_close(fh)
    return data
end

local function decode_bank(rt, bank_file)
    local entry = find_entry(rt.entries, bank_file)
    if not entry then return nil end
    local data = read_bank(rt, entry)
    if not data then return nil end
    return decode_sprite_bank(data)
end

-- Best palette for a sprite bank: explicit choice, matching room PCX,
-- the UI panel palette, then any room palette.
local function palette_for_bank(rt, bank_file, palette_id)
    if palette_id then
        local pname = palette_id:match("^pal_(.+)$")
        local e = pname and find_entry(rt.entries, pname)
        if e then
            local pal = load_pcx_palette(rt, e)
            if pal then return pal end
        end
    end
    local base = bank_file:match("^(.-)%.")
    if base then
        for _, guess in ipairs({ base .. ".PCX", base:sub(1, -2) .. ".PCX" }) do
            local e = find_entry(rt.entries, guess)
            if e then
                local pal = load_pcx_palette(rt, e)
                if pal then return pal end
            end
        end
    end
    local panel = find_entry(rt.entries, "PANEL.PCX")
    if panel then
        local pal = load_pcx_palette(rt, panel)
        if pal then return pal end
    end
    for _, e in ipairs(rt.entries) do
        if e.name:upper():match("%.PCX$") then
            local pal = load_pcx_palette(rt, e)
            if pal then return pal end
        end
    end
    return grayscale_palette()
end

-- Whole-bank animated preview: every frame aligned on its hotspot so the
-- animation does not jump. Returns an animation (or a single image).
local function load_sprite_bank(rt, bank_file, palette_id)
    local frames = decode_bank(rt, bank_file)
    if not frames or #frames == 0 then return nil end

    -- Some rarely-drawn frames carry junk hotspot values; clamp them so the
    -- aligned canvas stays sane and those frames just draw at the origin.
    local function hot(v)
        return (v and v < 2048) and v or 0
    end

    local minX, minY, maxX, maxY
    for _, f in ipairs(frames) do
        local x0, y0 = -hot(f.xhotspot), -hot(f.yhotspot)
        local x1, y1 = x0 + f.width, y0 + f.height
        if not minX then
            minX, minY, maxX, maxY = x0, y0, x1, y1
        else
            if x0 < minX then minX = x0 end
            if y0 < minY then minY = y0 end
            if x1 > maxX then maxX = x1 end
            if y1 > maxY then maxY = y1 end
        end
    end
    local cw = maxX - minX
    local ch = maxY - minY
    if cw <= 0 or ch <= 0 or cw > 4096 or ch > 4096 or cw * ch > 4000000 then
        return nil
    end

    local pal = sprite_palette(palette_for_bank(rt, bank_file, palette_id))
    local handles = {}
    for _, f in ipairs(frames) do
        local out = {}
        for i = 1, cw * ch do out[i] = 0 end
        local dx = -hot(f.xhotspot) - minX + 1
        local dy = -hot(f.yhotspot) - minY + 1
        for y = 0, f.height - 1 do
            local dst = (y + dy - 1) * cw + dx
            local src = y * f.width
            for x = 0, f.width - 1 do
                out[dst + x] = f.pixels[src + x + 1]
            end
        end
        handles[#handles + 1] = image_create_indexed(cw, ch, out, pal)
    end

    local desc = string.format("%s - %d frame(s), %dx%d", bank_file, #frames, cw, ch)
    if #handles == 1 then
        return { type = "image", image = handles[1], description = desc }
    end
    return {
        type = "animation", animation = animation_create(handles, 120),
        delay_ms = 120, description = desc
    }
end

local function load_sprite_frame(rt, bank_file, frame_idx, palette_id)
    local frames = decode_bank(rt, bank_file)
    if not frames then return nil end
    local frame
    for _, f in ipairs(frames) do
        if f.index == frame_idx then frame = f break end
    end
    if not frame then return nil end

    local pal = sprite_palette(palette_for_bank(rt, bank_file, palette_id))
    local img = image_create_indexed(frame.width, frame.height, frame.pixels, pal)
    return {
        type = "image", image = img,
        description = string.format("%s Frame %d: %dx%d hotspot=(%d,%d)",
            bank_file, frame_idx, frame.width, frame.height,
            frame.xhotspot, frame.yhotspot)
    }
end

-- ============================================================================
-- Detection
-- ============================================================================

-- ============================================================================
-- Room composites (ScummVM Logic::setupRoom, Graphics::setupRoomFurniture and
-- setupRoomObjects): the room as first entered, from QUEEN.JAS.
-- ============================================================================

local function read_named(rt, name)
    local entry = find_entry(rt.entries, name:upper())
    return entry and read_bank(rt, entry)
end

local jas_cache = {}

local function parse_jas(rt)
    if jas_cache[rt.path] ~= nil then return jas_cache[rt.path] or nil end
    jas_cache[rt.path] = false
    local d, text = read_named(rt, "QUEEN.JAS"), read_named(rt, "QUEEN2.JAS")
    if not d or not text then return nil end
    local pos = 21
    local function u()
        local v = u16be(d, pos); pos = pos + 2; return v
    end
    local function s()
        local v = u(); return v >= 32768 and v - 65536 or v
    end
    local j = { objects = {}, room_data = {}, graphics = {}, areas = {}, furniture = {}, actors = {}, anims = {} }
    j.rooms = u()
    local names, objects, descriptions = u(), u(), u()
    for i = 1, objects do
        local o = { name = s(), x = u(), y = u() }
        u(); u()
        o.room = u(); u()
        o.image = s()
        j.objects[i] = o
    end
    for i = 1, j.rooms + 1 do j.room_data[i] = u() end
    j.room_data[j.rooms + 1] = objects
    for _ = 1, j.rooms do u() end
    local items = u()
    pos = pos + items * 10
    for i = 1, u() do j.graphics[i] = { x = u(), y = u(), first = s(), last = s(), speed = u() } end
    for r = 1, j.rooms do
        u()
        j.areas[r] = {}
        for a = 1, s() do
            u()
            j.areas[r][a] = { x1 = s(), y1 = s(), x2 = s(), y2 = s(), bottom = u(), top = u() }
            u()
        end
    end
    pos = pos + objects * 8
    pos = pos + u() * 6
    pos = pos + u() * 8
    for _, size in ipairs({ 20, 6, 6, 6, 8 }) do
        local n = u()
        pos = pos + math.max(n, 1) * size
    end
    u()
    for i = 1, u() do j.furniture[i] = { room = s(), object = s() } end
    local actors = u()
    local anim_count, name_count = u(), u()
    u()
    for i = 1, actors do
        local a = { room = s(), bob = s(), name = u(), slot = s(), value = s() }
        u()
        a.frame, a.x, a.y = u(), u(), u()
        u()
        a.bank, a.file = u(), u()
        j.actors[i] = a
    end
    for i = 1, u() do j.anims[i] = { key = s(), frame = s(), speed = u() } end

    -- QUEEN2.JAS: descriptions, object names, room names, 12 verbs, Joe's
    -- replies, actor animations, actor names, actor banks, one per line.
    local lines = {}
    for line in text:gmatch("([^\n]*)\n") do lines[#lines + 1] = (line:gsub("\r", "")) end
    local room_base = descriptions + names
    j.room_names, j.actor_files, j.object_names = {}, {}, {}
    for r = 1, j.rooms do j.room_names[r] = lines[room_base + r] end
    for i = 1, names do j.object_names[i] = lines[descriptions + i] end
    local files = room_base + j.rooms + 12 + 40 + anim_count + name_count
    for i = 1, #lines - files do j.actor_files[i] = lines[files + i] end
    jas_cache[rt.path] = j
    return j
end

-- Frames of a PC sprite bank, numbered from 1 as the game does.
local function bank_frames(data)
    local frames, pos = {}, 3
    if not data or #data < 2 then return frames end
    for i = 1, u16le(data, 1) do
        if pos + 7 > #data then break end
        local f = { w = u16le(data, pos), h = u16le(data, pos + 2),
            xh = u16le(data, pos + 4), yh = u16le(data, pos + 6), at = pos + 8, data = data }
        pos = f.at + f.w * f.h
        if pos <= #data + 1 then frames[i] = f end
    end
    return frames
end

-- Rooms whose picture uses all 256 colours (Display::getNumColorsForRoom).
local FULL_COLOUR_ROOMS = {}
for room = 114, 125 do FULL_COLOUR_ROOMS[room] = true end

local function composite(rt, number, palette_id)
    local j = parse_jas(rt)
    local name = j and j.room_names[number]
    if not name or name == "" then return nil end
    local pcx = decode_pcx(read_named(rt, name .. ".PCX"))
    if not pcx then return nil end
    local pal = pcx.palette
    local override = palette_id and palette_id:match("^pal_(.+)$")
    local entry = override and find_entry(rt.entries, override)
    pal = entry and load_pcx_palette(rt, entry) or pal

    -- The panel and characters share colours 144-255 (Display::palSetPanel),
    -- except in the rooms that use all 256 colours themselves.
    local panel = find_entry(rt.entries, "PANEL.PCX")
    panel = panel and load_pcx_palette(rt, panel)
    if panel and not FULL_COLOUR_ROOMS[number] then
        local merged = {}
        for i = 1, 768 do merged[i] = i > 144 * 3 and panel[i] or pal[i] end
        pal = merged
    end
    local layers = { { name = "Background", group = "Background", x = 0, y = 0,
        image = image_create_indexed(pcx.width, pcx.height, pcx.pixels, pal) } }
    local room_bank = bank_frames(read_named(rt, name .. ".BBK"))
    local first_object = (j.room_data[number] or 0) + 1
    local last_object = j.room_data[number + 1] or 0

    local draws = {}
    -- frame placed with its hotspot at (x, y), optionally shrunk or mirrored.
    local function add(frame, x, y, slot, label, group, visible, scale, flip, paste)
        if not frame or frame.w == 0 or frame.h == 0 then return end
        scale = scale or 100
        local w = math.max(math.floor((frame.w * scale + 50) / 100), 1)
        local h = math.max(math.floor((frame.h * scale + 50) / 100), 1)
        local px = {}
        for ty = 0, h - 1 do
            local sy = math.min(math.floor(ty * 100 / scale), frame.h - 1)
            for tx = 0, w - 1 do
                local sx = math.min(math.floor(tx * 100 / scale), frame.w - 1)
                if flip then sx = frame.w - 1 - sx end
                px[ty * w + tx + 1] = frame.data:byte(frame.at + sy * frame.w + sx)
            end
        end
        local left, top = x, y
        if not paste then
            local xh = flip and frame.w - frame.xh or frame.xh
            left = x - math.floor(xh * scale / 100)
            top = y - math.floor(frame.yh * scale / 100)
        end
        draws[#draws + 1] = { paste = paste and 0 or 1, y = y, slot = slot, x = left, top = top,
            label = label, group = group, visible = visible, image = image_create_indexed(w, h, px, pal, 0) }
    end

    -- A graphic record: static frame, frame range, or animation list.
    local function add_graphic(id, slot, label, visible)
        local g = j.graphics[id]
        if not g then return end
        local frame, flip = g.first, false
        if g.first < 0 then
            frame = nil
            for _, a in ipairs(j.anims) do
                if a.key == g.first then
                    local f = a.frame > 500 and a.frame - 500 or a.frame
                    frame, flip = math.abs(f), f < 0
                    break
                end
            end
        end
        add(frame and room_bank[frame], g.x, g.y, slot, label,
            visible and "Objects (at game start)" or "Objects (hidden)", visible, 100, flip)
    end

    local function paste_down(id, label, visible)
        local g = j.graphics[id]
        if g then
            add(room_bank[g.first], g.x, g.y, #draws, label,
                visible and "Scenery (at game start)" or "Scenery (hidden)", visible, 100, false, true)
        end
    end

    local static, animated = 20, 5
    for _, f in ipairs(j.furniture) do
        if f.room == number then
            if f.object > 5000 then
                paste_down(f.object - 5000, "Furniture " .. (f.object - 5000), true)
            elseif f.object > 0 and j.graphics[f.object] then
                local slot
                if j.graphics[f.object].last == 0 then slot, static = static, static + 1
                else slot, animated = animated, animated + 1 end
                add_graphic(f.object, slot, "Furniture " .. f.object, true)
            end
        end
    end

    local person = 0
    for i = first_object, last_object do
        local o = j.objects[i]
        local label = string.format("Object %d", i)
        if o.name ~= 0 then
            local text = j.object_names[math.abs(o.name)]
            if text and text ~= "" then label = string.format("%s (%d)", text, i) end
        end
        if o.image == -3 or o.image == -4 then
            person = person + 1
            for _, a in ipairs(j.actors) do
                -- Every game variable is still zero at the start.
                if a.room == number and a.bob == person and a.value == 0 then
                    local bank = room_bank
                    if a.file ~= 0 and j.actor_files[a.file] then
                        bank = bank_frames(read_named(rt, j.actor_files[a.file]))
                    end
                    local scale = 100
                    for _, area in ipairs(j.areas[number] or {}) do
                        if a.x >= area.x1 and a.x <= area.x2 and a.y >= area.y1 and a.y <= area.y2 then
                            local dy = area.y2 - area.y1
                            if dy ~= 0 then
                                local step = math.floor((a.y - area.y1) * 100 / dy)
                                scale = math.floor(step * (area.top - area.bottom) / 100) + area.bottom
                            end
                            if scale == 0 then scale = 100 end
                            break
                        end
                    end
                    local visible = o.name > 0
                    add(bank[a.frame], a.x, a.y, a.bob, label,
                        visible and "Characters (at game start)" or "Characters (hidden)", visible, scale)
                    break
                end
            end
        elseif o.image > 5000 then
            paste_down(o.image - 5000, label, o.name > 0)
        elseif o.image > 0 and j.graphics[o.image] then
            local slot
            if j.graphics[o.image].first >= 0 and j.graphics[o.image].last == 0 then slot, static = static, static + 1
            else slot, animated = animated, animated + 1 end
            add_graphic(o.image, slot, label, o.name > 0)
        end
    end

    -- Paste-downs belong to the backdrop; sprites are drawn by baseline.
    table.sort(draws, function(a, b)
        if a.paste ~= b.paste then return a.paste < b.paste end
        if a.paste == 1 and a.y ~= b.y then return a.y < b.y end
        return a.slot < b.slot
    end)
    local shown = 0
    for _, d in ipairs(draws) do
        if d.visible then shown = shown + 1 end
        layers[#layers + 1] = { name = d.label, group = d.group, visible = d.visible,
            x = d.x, y = d.top, image = d.image }
    end
    return { type = "composite", width = pcx.width, height = pcx.height, layers = layers,
        description = string.format("Room %d %s — composite, %d of %d sprite(s) shown at game start",
            number, name, shown, #draws) }
end

local function composite_nodes(rt)
    local j = parse_jas(rt)
    local out = {}
    for r = 1, j and j.rooms or 0 do
        local name = j.room_names[r]
        if name and name ~= "" and find_entry(rt.entries, name:upper() .. ".PCX") then
            out[#out + 1] = { id = "comp_" .. r, type = "composite",
                name = string.format("Room %d %s — Composite", r, name) }
        end
    end
    return out
end


function engine.detect(game_path)
    return find_datafile(game_path) ~= nil
end

-- ============================================================================
-- Resource tree
-- ============================================================================

function engine.get_resources(game_path)
    local rt = parse_resource_table(game_path)
    if not rt then return {} end

    -- Categorize entries by extension
    local backgrounds = {}
    local sprite_banks = {}
    local actor_banks = {}
    local cutaways = {}
    local dialogs = {}
    local sounds = {}
    local lighting = {}
    local other = {}

    for _, entry in ipairs(rt.entries) do
        local name_upper = entry.name:upper()
        local ext = ""
        local dot = name_upper:find("%.[^%.]*$")
        if dot then ext = name_upper:sub(dot) end

        if ext == ".PCX" or ext == ".LBM" then
            backgrounds[#backgrounds + 1] = entry
        elseif ext == ".BBK" then
            sprite_banks[#sprite_banks + 1] = entry
        elseif ext == ".ACT" then
            actor_banks[#actor_banks + 1] = entry
        elseif ext == ".CUT" then
            cutaways[#cutaways + 1] = entry
        elseif ext == ".DOG" then
            dialogs[#dialogs + 1] = entry
        elseif ext == ".SB" or ext == ".SAM" then
            sounds[#sounds + 1] = entry
        elseif ext == ".LUM" or ext == ".MSK" then
            lighting[#lighting + 1] = entry
        elseif ext == ".JAS" or ext == ".CRD" or ext == ".RAW" or ext == ".RL" or ext == ".MUS" then
            other[#other + 1] = entry
        end
    end

    local resources = {}

    -- Backgrounds
    if #backgrounds > 0 then
        local bg_children = {}
        for _, entry in ipairs(backgrounds) do
            local base = entry.name:match("^(.-)%.")  or entry.name
            bg_children[#bg_children + 1] = {
                id   = "bg_" .. entry.name,
                name = base,
                type = "image"
            }
        end
        resources[#resources + 1] = {
            id       = "backgrounds",
            name     = "Backgrounds (" .. #backgrounds .. ")",
            type     = "category",
            children = bg_children
        }
    end

    local composites = composite_nodes(rt)
    if #composites > 0 then
        resources[#resources + 1] = { id = "composites", type = "category", children = composites,
            name = "Room Composites (" .. #composites .. ")" }
    end

    -- Sprite banks (BBK)
    local bank_index = {}
    if #sprite_banks > 0 then
        local bbk_children = {}
        for _, entry in ipairs(sprite_banks) do
            local base = entry.name:match("^(.-)%.") or entry.name
            local node = {
                id   = "bbk_" .. entry.name,
                name = base,
                type = "category",
                children = {}  -- filled on load
            }
            bank_index[node.id] = node
            bbk_children[#bbk_children + 1] = node
        end
        resources[#resources + 1] = {
            id       = "sprite_banks",
            name     = "Sprite Banks (" .. #sprite_banks .. ")",
            type     = "category",
            children = bbk_children
        }
    end

    -- Actor banks (ACT)
    if #actor_banks > 0 then
        local act_children = {}
        for _, entry in ipairs(actor_banks) do
            local base = entry.name:match("^(.-)%.") or entry.name
            local node = {
                id   = "act_" .. entry.name,
                name = base,
                type = "category",
                children = {}
            }
            bank_index[node.id] = node
            act_children[#act_children + 1] = node
        end
        resources[#resources + 1] = {
            id       = "actor_banks",
            name     = "Actor Banks (" .. #actor_banks .. ")",
            type     = "category",
            children = act_children
        }
    end

    -- Now populate bank children: an animated preview then the single frames
    local fh = file_open(rt.path)
    if fh then
        for _, entry in ipairs(rt.entries) do
            local name_upper = entry.name:upper()
            local is_bbk = name_upper:match("%.BBK$")
            local is_act = name_upper:match("%.ACT$")
            if (is_bbk or is_act) then
                local prefix = is_bbk and "bbk_" or "act_"
                local node = bank_index[prefix .. entry.name]
                if node then
                    local header_data = file_read(fh, entry.offset, 2)
                    local nframes = header_data and #header_data >= 2 and u16le(header_data, 1) or 0
                    if nframes > 0 and nframes <= 5000 then
                        local base = entry.name:match("^(.-)%.") or entry.name
                        local child = {
                            { id   = prefix .. entry.name,
                              name = "Play animation",
                              type = "animation" }
                        }
                        for fr = 0, nframes - 1 do
                            child[#child + 1] = {
                                id   = prefix .. entry.name .. "_f" .. fr,
                                name = "Frame " .. fr,
                                type = "image"
                            }
                        end
                        node.children = child
                        node.name = base .. " (" .. nframes .. " frames)"
                    end
                end
            end
        end
        file_close(fh)
    end

    -- Palettes (every room/UI PCX exposes its 256-color palette)
    local pal_children = {}
    for _, entry in ipairs(rt.entries) do
        if entry.name:upper():match("%.PCX$") then
            local base = entry.name:match("^(.-)%.") or entry.name
            pal_children[#pal_children + 1] = {
                id   = "pal_" .. entry.name,
                name = base .. " palette",
                type = "palette"
            }
        end
    end
    if #pal_children > 0 then
        resources[#resources + 1] = {
            id       = "palettes",
            name     = "Palettes (" .. #pal_children .. ")",
            type     = "category",
            children = pal_children
        }
    end

    -- Cutaways
    if #cutaways > 0 then
        local cut_children = {}
        for _, entry in ipairs(cutaways) do
            local base = entry.name:match("^(.-)%.") or entry.name
            cut_children[#cut_children + 1] = {
                id   = "cut_" .. entry.name,
                name = base,
                type = "data"
            }
        end
        resources[#resources + 1] = {
            id       = "cutaways",
            name     = "Cutaway Scenes (" .. #cutaways .. ")",
            type     = "category",
            children = cut_children
        }
    end

    -- Dialogs
    if #dialogs > 0 then
        local dog_children = {}
        for _, entry in ipairs(dialogs) do
            local base = entry.name:match("^(.-)%.") or entry.name
            dog_children[#dog_children + 1] = {
                id   = "dog_" .. entry.name,
                name = base,
                type = "data"
            }
        end
        resources[#resources + 1] = {
            id       = "dialogs",
            name     = "Dialogs (" .. #dialogs .. ")",
            type     = "category",
            children = dog_children
        }
    end

    -- Lighting
    if #lighting > 0 then
        local light_children = {}
        for _, entry in ipairs(lighting) do
            light_children[#light_children + 1] = {
                id   = "light_" .. entry.name,
                name = entry.name,
                type = "data"
            }
        end
        resources[#resources + 1] = {
            id       = "lighting",
            name     = "Lighting (" .. #lighting .. ")",
            type     = "category",
            children = light_children
        }
    end

    return resources
end

-- ============================================================================
-- Resource loader
-- ============================================================================

-- Find entry for a resource from the table by resource_id pattern
local function resolve_entry(rt, resource_id)
    -- bg_FILENAME.PCX -> FILENAME.PCX
    -- bbk_FILENAME.BBK -> FILENAME.BBK
    -- act_FILENAME.ACT -> FILENAME.ACT
    -- bbk_FILENAME.BBK_fN -> FILENAME.BBK (frame N)
    -- act_FILENAME.ACT_fN -> FILENAME.ACT (frame N)
    local filename = resource_id:match("^bg_(.+)$")
                  or resource_id:match("^bbk_(.-)_f%d+$")
                  or resource_id:match("^act_(.-)_f%d+$")
                  or resource_id:match("^bbk_(.+)$")
                  or resource_id:match("^act_(.+)$")
    if not filename then return nil end
    return find_entry(rt.entries, filename)
end

function engine.load_resource(game_path, resource_id, palette_id)
    local room = resource_id:match("^comp_(%d+)$")
    if room then
        local table_of_files = parse_resource_table(game_path)
        return table_of_files and composite(table_of_files, tonumber(room), palette_id)
    end
    local rt = parse_resource_table(game_path)
    if not rt then return nil end

    -- Background image (PCX)
    if resource_id:match("^bg_") then
        local entry = resolve_entry(rt, resource_id)
        if not entry then return nil end

        local fh = file_open(rt.path)
        if not fh then return nil end
        local data = file_read(fh, entry.offset, entry.size)
        file_close(fh)

        local pcx = decode_pcx(data)
        if not pcx then return nil end

        local img = image_create_indexed(pcx.width, pcx.height, pcx.pixels, pcx.palette)
        local base = entry.name:match("^(.-)%.") or entry.name
        return {
            type        = "image",
            image       = img,
            description = base .. " (" .. pcx.width .. "x" .. pcx.height .. ")"
        }
    end

    -- Palette swatch (room / UI PCX palette)
    if resource_id:match("^pal_") then
        local filename = resource_id:match("^pal_(.+)$")
        local entry = find_entry(rt.entries, filename)
        if not entry then return nil end
        local pal = load_pcx_palette(rt, entry)
        if not pal then return nil end
        return palette_swatch(pal, filename .. " palette")
    end

    -- Sprite bank animation or single frame (BBK / ACT)
    if resource_id:match("^bbk_") or resource_id:match("^act_") then
        local bank_file, frame_str = resource_id:match("^[ba][bc][kt]_(.+)_f(%d+)$")
        if bank_file then
            return load_sprite_frame(rt, bank_file, tonumber(frame_str), palette_id)
        end
        bank_file = resource_id:match("^[ba][bc][kt]_(.+)$")
        if bank_file then
            return load_sprite_bank(rt, bank_file, palette_id)
        end
    end

    return nil
end

-- Default palette companions: a sprite bank matches its room PCX palette.
function engine.default_palette(game_path, resource_id)
    local rt = parse_resource_table(game_path)
    if not rt then return nil end
    if not (resource_id:match("^bbk_") or resource_id:match("^act_")) then return nil end
    local name = resource_id:match("^[ba][bc][kt]_(.+)$")
    if not name then return nil end
    name = name:gsub("_f%d+$", "")
    local base = name:match("^(.-)%.")
    if base then
        for _, guess in ipairs({ base .. ".PCX", base:sub(1, -2) .. ".PCX" }) do
            if find_entry(rt.entries, guess) then return "pal_" .. guess end
        end
    end
    if find_entry(rt.entries, "PANEL.PCX") then return "pal_PANEL.PCX" end
    return nil
end

return engine
