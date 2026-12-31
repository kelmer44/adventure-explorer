-- ============================================================================
-- Adventure Explorer - Engine Script: Hollywood Monsters (Pendulo Studios, 1997)
-- ============================================================================
-- Resource file format (cross-checked against ScummVM's in-progress
-- "hollywood" engine, PR scummvm/scummvm#7868):
--   RESOURCE.000     : Shared UI data (options/menu framebuffer, inventory
--                       pages, object palette) + 16 resident sound effects.
--                       1-byte header, then a 100-entry offset/size table.
--   RESOURCE.003     : Walk data & actor overlays (scene-indexed, XOR-encrypted)
--   RESOURCE.004     : Monolithic voice-speech archive shared by all chapters
--                       (4000-entry sequential cue table; PCM encoding is
--                       language-dependent - see SPEECH_ES/IT constants).
--   RESOURCE.A00–I18 : Chapter scene files (A=Ch1..I=Ch9)
--   RESOURCE.S01–S09 : Per-chapter ambient/SFX "sound bank" (not speech;
--                       1000-entry sequential cue table, 8-bit unsigned PCM).
--   RESOURCE.M01–M09 : Per-chapter music cue archive (100-entry sequential
--                       cue table, 16-bit signed LE PCM).
--
-- Scene resource file layout (RESOURCE.Xxx):
--   Bytes 0–159  : Offset table (40 × uint32le, byte offsets within file)
--   Bytes 160–319: Size table   (40 × uint32le, byte sizes of each chunk)
--   Then the chunks. Playable rooms (chapters A–H) start the same way (see
--   ScummVM's PlayableScene::load):
--     0: Background (raw 8bpp, 1024-byte stride)
--     1: Palette (768 bytes = 256 × 3, VGA 6-bit RGB 0–63)
--     2: Region map, RLE (walkable areas and depth)
--     3: Palette remap tables
--     4: Path tables and other metadata
--     5+: Whatever that room draws, in an order of its own: foreground layers
--         (block lists), animations (strip sprites), more palettes and
--         backgrounds.
--   Chapter I holds the intro, cutscenes and credits: any chunk may be any of
--   those, so each one is recognised by its content.
--
-- Strip sprite chunk: a table of 14-byte frame descriptors, then every frame's
--   spans (see read_animation_frames). The frame count is not stored.
-- Block list chunk: u16 count; per run u16 x, u16 y, u16 length, pixels.
--
-- Screen: 640×480 @ 8bpp with 1024-byte pitch (384 bytes padding per scanline)
-- Palette: VGA 6-bit (values 0–63, multiply by 4 for 8-bit)
-- Region map RLE: 3-byte records (fill_byte, run_length_u16le)
-- ============================================================================

local engine = {}
engine.name        = "Hollywood Monsters"
engine.id          = "hollywoodmonsters"
engine.description = "Hollywood Monsters (1997, Pendulo Studios, DOS)"
engine.version     = "1.0"

-- ── Binary helpers ───────────────────────────────────────────────

local function u8(data, pos)   return data:byte(pos) end

local function u16le(data, pos)
    return data:byte(pos) + data:byte(pos + 1) * 256
end

local function u32le(data, pos)
    return data:byte(pos)
         + data:byte(pos + 1) * 256
         + data:byte(pos + 2) * 65536
         + data:byte(pos + 3) * 16777216
end
local function s16le(val)
    if val >= 32768 then
        return val - 65536
    end
    return val
end

local function s16_from_low16(val)
    local low = val % 65536
    if low >= 32768 then
        return low - 65536
    end
    return low
end

local function s16_from_high16(val)
    local high = math.floor(val / 65536)
    if high >= 32768 then
        return high - 65536
    end
    return high
end



-- ── Constants ────────────────────────────────────────────────────

local STRIDE       = 1024   -- VESA mode pitch (bytes per scanline)
local SCREEN_W     = 640
local SCREEN_H     = 480
local FB_SIZE      = STRIDE * SCREEN_H   -- 491,520 bytes
local TABLE_SIZE   = 160    -- 40 × uint32le = offset/size table
local TABLE_ENTRIES = 40
local PALETTE_SIZE = 768    -- 256 × 3 bytes
local ENTRIES_PER_VARIANT = 6  -- how far from a picture its palette is looked for

-- RESOURCE.Sxx "sound bank 0" (per-chapter ambient/SFX archive, not voice
-- speech - see ScummVM's SoundBank0Player). Sequential [off[i], off[i+1])
-- cue pairs, 8-bit unsigned PCM @ 11025 Hz.
local SOUNDBANK_CUE_ENTRIES = 1000
local SOUNDBANK_CUE_TABLE_SIZE = SOUNDBANK_CUE_ENTRIES * 4  -- 4000 bytes
local SOUNDBANK_SAMPLE_RATE = 11025

-- RESOURCE.004: monolithic voice-speech archive shared by all chapters, one
-- cue table for the whole game (see ScummVM's SpeechPlayer). PCM encoding
-- differs by localized release; both interpretations are exposed since the
-- game files alone don't unambiguously identify the language.
local SPEECH004_CUE_ENTRIES = 4000
local SPEECH004_CUE_TABLE_SIZE = SPEECH004_CUE_ENTRIES * 4  -- 16000 bytes
local SPEECH004_ENTRIES_PER_GROUP = 200
local SPEECH_ES_SAMPLE_RATE = 22050  -- Spanish: 8-bit unsigned
local SPEECH_IT_SAMPLE_RATE = 11025  -- Italian: 16-bit signed LE

-- RESOURCE.M0x: per-chapter music cue archive (see ScummVM's MusicPlayer).
-- Sequential [off[i], off[i+1]) cue pairs, 16-bit signed LE PCM @ 11025 Hz.
local MUSIC_CUE_ENTRIES = 100
local MUSIC_CUE_TABLE_SIZE = MUSIC_CUE_ENTRIES * 4  -- 400 bytes
local MUSIC_SAMPLE_RATE = 11025

-- RESOURCE.000 has its own 1-byte header before its offset/size table (100
-- entries instead of 40), holding shared UI resources and 16 resident sound
-- effects (see ScummVM's Resource000FallbackEntry / kResidentSoundResourceEntries).
local R000_HEADER_SIZE     = 1
local R000_TABLE_ENTRIES   = 100
local R000_TABLE_SIZE      = R000_TABLE_ENTRIES * 4  -- 400 bytes
local R000_ENTRY_OPTIONS_FB      = 0x2a  -- main menu / options framebuffer
local R000_ENTRY_INVENTORY_PAGES = 0x2b  -- inventory page framebuffer(s)
local R000_ENTRY_OBJECT_PALETTE  = 0x31  -- 32-color inventory item palette
local R000_OBJECT_PALETTE_COLORS = 32
local RESIDENT_SOUND_ENTRIES = {
    0x55, 0x56, 0x57, 0x58, 0x55, 0x59, 0x55, 0x5a,
    0x5b, 0x5c, 0x5d, 0x5e, 0x5f, 0x60, 0x61, 0x62
}
local RESIDENT_SOUND_RATE = 11025  -- 16-bit signed LE

-- ── Chapter definitions ──────────────────────────────────────────
-- Each chapter maps a letter to a range of scene numbers (e.g. A00–A09)

local CHAPTERS = {
    { letter = "A", name = "Chapter A (CD 1)",   first = 0,  last = 9  },
    { letter = "B", name = "Chapter B (CD 2)",   first = 0,  last = 11 },
    { letter = "C", name = "Chapter C (CD 3)",   first = 0,  last = 11 },
    { letter = "D", name = "Chapter D (CD 4)",   first = 0,  last = 11 },
    { letter = "E", name = "Chapter E (CD 5)",   first = 0,  last = 13 },
    { letter = "F", name = "Chapter F (CD 6)",   first = 0,  last = 10 },
    { letter = "G", name = "Chapter G (CD 7)",   first = 1,  last = 10 },
    { letter = "H", name = "Chapter H (CD 8)",   first = 0,  last = 2  },
    { letter = "I", name = "Intro and Cutscenes (I)",  first = 0,  last = 18 },
}

-- ── File helpers ─────────────────────────────────────────────────

-- Try to find a file case-insensitively
local function find_file(game_path, name)
    local path = game_path .. "/" .. name
    if file_exists(path) then return path end
    path = game_path .. "/" .. name:upper()
    if file_exists(path) then return path end
    path = game_path .. "/" .. name:lower()
    if file_exists(path) then return path end
    return nil
end

-- Format scene number with leading zero (e.g. "A01", "B11")
local function scene_filename(letter, num)
    return string.format("RESOURCE.%s%02d", letter, num)
end

-- ── Read offset and size tables from a scene resource file ───────

local function read_scene_tables(f)
    local raw = file_read(f, 0, TABLE_SIZE * 2)
    if not raw or #raw < TABLE_SIZE * 2 then return nil, nil end

    local offsets = {}
    local sizes   = {}
    for i = 0, TABLE_ENTRIES - 1 do
        offsets[i] = u32le(raw, i * 4 + 1)
        sizes[i]   = u32le(raw, TABLE_SIZE + i * 4 + 1)
    end
    return offsets, sizes
end

-- ── Read RESOURCE.000's offset/size table ─────────────────────────
-- Same layout as read_scene_tables, but with a 1-byte header and 100
-- entries (400-byte tables) instead of 40.

local function read_r000_tables(f)
    local raw = file_read(f, R000_HEADER_SIZE, R000_TABLE_SIZE * 2)
    if not raw or #raw < R000_TABLE_SIZE * 2 then return nil, nil end

    local offsets = {}
    local sizes   = {}
    for i = 0, R000_TABLE_ENTRIES - 1 do
        offsets[i] = u32le(raw, i * 4 + 1)
        sizes[i]   = u32le(raw, R000_TABLE_SIZE + i * 4 + 1)
    end
    return offsets, sizes
end

-- ── Palette reader (from scene resource) ─────────────────────────
-- The palette entry index varies per scene: it can be entry 1, 2, etc.
-- Find it by searching for an entry with exactly 768 bytes (full palette)
-- or a partial palette (<= 768 bytes, divisible by 3).

local function find_palette_in_entries(offsets, sizes, base_idx)
    base_idx = base_idx or 0
    -- First: look for exact 768-byte palette
    for i = base_idx + 1, base_idx + ENTRIES_PER_VARIANT - 1 do
        if i < TABLE_ENTRIES and offsets[i] and offsets[i] > 0
           and sizes[i] and sizes[i] == PALETTE_SIZE then
            return i
        end
    end
    -- Second: partial palette (multiple of 3, <= 768, > 0)
    for i = base_idx + 1, base_idx + ENTRIES_PER_VARIANT - 1 do
        if i < TABLE_ENTRIES and offsets[i] and offsets[i] > 0
           and sizes[i] and sizes[i] > 0
           and sizes[i] < PALETTE_SIZE and sizes[i] % 3 == 0 then
            return i
        end
    end
    return nil
end

local function read_palette_from_entry(f, offsets, sizes, entry_idx)
    local pal_offset = offsets[entry_idx]
    local pal_size = sizes[entry_idx]
    if pal_size > PALETTE_SIZE then pal_size = PALETTE_SIZE end

    local pal_raw = file_read(f, pal_offset, pal_size)
    if not pal_raw or #pal_raw < 3 then return nil end

    local palette = {}
    for i = 0, 255 do
        if i * 3 + 3 <= #pal_raw then
            -- VGA 6-bit to 8-bit: multiply by 4, clamp to 255
            palette[i * 3 + 1] = math.min(pal_raw:byte(i * 3 + 1) * 4, 255)
            palette[i * 3 + 2] = math.min(pal_raw:byte(i * 3 + 2) * 4, 255)
            palette[i * 3 + 3] = math.min(pal_raw:byte(i * 3 + 3) * 4, 255)
        else
            palette[i * 3 + 1] = 0
            palette[i * 3 + 2] = 0
            palette[i * 3 + 3] = 0
        end
    end
    return palette
end

local function read_palette_from_scene(f, offsets, sizes)
    local pal_idx = find_palette_in_entries(offsets, sizes, 0)
    if pal_idx then
        return read_palette_from_entry(f, offsets, sizes, pal_idx)
    end
    -- Fallback: grayscale palette
    local palette = {}
    for i = 0, 255 do
        palette[i * 3 + 1] = i
        palette[i * 3 + 2] = i
        palette[i * 3 + 3] = i
    end
    return palette
end

-- ── Background loader (from scene resource, block 0) ─────────────
-- Background is stored as raw 8bpp with 1024-byte stride.
-- Height varies per scene (typically 480, but can be 320, 400, 940, etc.)
-- Scrolling scenes use more than 640 columns of the 1024-byte stride.
-- We extract the full stride and return actual dimensions.

-- Decodes any raw 8bpp/1024-stride framebuffer blob (autocrops horizontal
-- padding). Reused for scene backgrounds, scene overlay layers, and the
-- shared RESOURCE.000 UI framebuffers (options menu, inventory pages).
local function decode_framebuffer_blob(raw)
    if not raw or #raw < STRIDE then return nil, 0, 0 end

    local actual_h = math.floor(#raw / STRIDE)
    if actual_h == 0 then return nil, 0, 0 end

    -- Scan all rows to find the used column range (auto-crop horizontal padding)
    local min_col = STRIDE - 1
    local max_col = 0
    for row = 0, actual_h - 1 do
        local row_start = row * STRIDE
        for col = 0, STRIDE - 1 do
            local pos = row_start + col + 1
            if pos <= #raw and raw:byte(pos) ~= 0 then
                if col < min_col then min_col = col end
                if col > max_col then max_col = col end
            end
        end
    end

    -- If entire image is zeros, default to standard screen width
    if max_col < min_col then
        min_col = 0
        max_col = SCREEN_W - 1
    end

    local img_w = max_col - min_col + 1
    local pixels = {}
    local n = 0
    for row = 0, actual_h - 1 do
        local row_start = row * STRIDE
        for col = min_col, max_col do
            n = n + 1
            local pos = row_start + col + 1
            if pos <= #raw then
                pixels[n] = raw:byte(pos)
            else
                pixels[n] = 0
            end
        end
    end

    return pixels, actual_h, img_w
end

local function load_bg_pixels(f, offsets, sizes)
    local bg_offset = offsets[0]
    local bg_size   = sizes[0]
    if bg_size == 0 or bg_size < STRIDE then return nil, 0, 0 end

    local raw = file_read(f, bg_offset, bg_size)
    return decode_framebuffer_blob(raw)
end

-- ── Sequential cue-table helpers ──────────────────────────────────
-- Music (RESOURCE.M0x), speech (RESOURCE.004) and the sound bank
-- (RESOURCE.Sxx) all share the same simple layout: entry_count × u32le
-- offsets, where cue N spans [offsets[N], offsets[N+1]). This matches
-- ScummVM's MusicPlayer/SpeechPlayer/SoundBank0Player::read*Span().

local function read_cue_offsets(f, entry_count, byte_offset)
    byte_offset = byte_offset or 0
    local raw = file_read(f, byte_offset, entry_count * 4)
    if not raw or #raw < entry_count * 4 then return nil end
    local offs = {}
    for i = 0, entry_count - 1 do
        offs[i] = u32le(raw, i * 4 + 1)
    end
    return offs
end

local function cue_span(offsets, cue_idx, file_size_bytes)
    local start_off = offsets[cue_idx]
    local end_off   = offsets[cue_idx + 1]
    if not start_off or not end_off then return nil, nil end
    if start_off >= end_off or end_off > file_size_bytes then return nil, nil end
    return start_off, end_off - start_off
end

-- ── Strip sprite descriptors ───────────────────────────────────────
-- 14 bytes each: u32 offset of the frame's spans (from the end of the table),
-- packed x/width, packed first/last row, u16 span count. Each span is
-- {u16 x, u16 y, u8 length, pixels} (ScummVM's drawStripSpriteFrame).
local FRAME_DESCRIPTOR_SIZE = 14

-- ── Protagonist actor banks (RESOURCE.000) ───────────────────────
-- Ron and Sue are not part of any scene: each has a bank of 14 consecutive
-- segments in RESOURCE.000 (ScummVM's loadResource000ActorBank). Segments 1-6
-- are the run streams of six facings, segment 7 holds 13 descriptors of 28
-- bytes per facing (cel 0 standing, 1-12 walking); the rest are shadows. Actor
-- colours start at 0xD0 and come from a separate 48-colour, 6-bit palette.
local ACTOR_FIRST_COLOR  = 0xD0
local ACTOR_PALETTE_SIZE = 0x90
local ACTOR_DESCRIPTOR   = 28
local ACTOR_CELS         = 13
local ACTORS = {
    { key = "ron", name = "Ron", bank = 0x00, palette = 0xCC },
    { key = "sue", name = "Sue", bank = 0xD0, palette = 0x108 },
}
local ACTOR_FACINGS = {
    { key = "front",      name = "Front",      index = 3 },
    { key = "left",       name = "Left",       index = 4 },
    { key = "right",      name = "Right",      index = 2 },
    { key = "back",       name = "Back",       index = 0 },
    { key = "back_left",  name = "Back Left",  index = 5 },
    { key = "back_right", name = "Back Right", index = 1 },
}

local function find_by_key(list, key)
    for _, item in ipairs(list) do
        if item.key == key then return item end
    end
end

-- Returns one facing's cels as palette-indexed frames on a shared canvas,
-- aligned on their anchor (the feet) so the walk does not jitter.
local function load_actor(game_path, mode, actor_key, facing_key)
    local actor, facing = find_by_key(ACTORS, actor_key), find_by_key(ACTOR_FACINGS, facing_key)
    local path = find_file(game_path, "RESOURCE.000")
    if not actor or not facing or not path then return nil end

    local f = file_open(path)
    if not f then return nil end
    local offsets = file_read(f, R000_HEADER_SIZE, R000_TABLE_SIZE)
    local sizes = file_read(f, R000_HEADER_SIZE + R000_TABLE_SIZE, R000_TABLE_SIZE)
    if not offsets or not sizes then file_close(f) return nil end

    local position = u32le(offsets, actor.bank + 1)
    local run_offset, descriptors_offset
    for segment = 0, 6 do
        if segment == facing.index then run_offset = position end
        if segment == 6 then descriptors_offset = position end
        position = position + u32le(sizes, actor.bank + segment * 4 + 1)
    end
    local runs = file_read(f, run_offset, u32le(sizes, actor.bank + facing.index * 4 + 1))
    local descriptors = file_read(f, descriptors_offset, u32le(sizes, actor.bank + 6 * 4 + 1))
    local colors = file_read(f, u32le(offsets, actor.palette + 1), ACTOR_PALETTE_SIZE)
    file_close(f)
    if not runs or not descriptors or not colors then return nil end

    local palette = {}
    for i = 1, 768 do palette[i] = 0 end
    for i = 1, #colors do
        palette[ACTOR_FIRST_COLOR * 3 + i] = math.min(255, colors:byte(i) * 4)
    end

    local first_cel, last_cel = 0, 0
    if mode == "walk" then first_cel, last_cel = 1, ACTOR_CELS - 1 end

    local cels = {}
    local left, top, right, bottom = 0, 0, 0, 0
    for cel = first_cel, last_cel do
        local base = (facing.index * ACTOR_CELS + cel) * ACTOR_DESCRIPTOR
        if base + ACTOR_DESCRIPTOR > #descriptors then break end
        local entry = {
            anchor_x = s16le(u16le(descriptors, base + 13)),
            anchor_y = s16le(u16le(descriptors, base + 17)),
            runs = {},
        }
        local cursor = u32le(descriptors, base + 1) + 1
        for _ = 1, u32le(descriptors, base + 5) do
            if cursor + 2 > #runs then break end
            local x, y, count = runs:byte(cursor, cursor + 2)
            cursor = cursor + 3
            if count > 0 then
                entry.runs[#entry.runs + 1] = { x = x - entry.anchor_x, y = y - entry.anchor_y,
                                                count = count, data = cursor }
                local run = entry.runs[#entry.runs]
                left, top = math.min(left, run.x), math.min(top, run.y)
                right, bottom = math.max(right, run.x + count), math.max(bottom, run.y + 1)
            end
            cursor = cursor + count
        end
        cels[#cels + 1] = entry
    end

    local width, height = right - left, bottom - top
    if #cels == 0 or width <= 0 or height <= 0 then return nil end

    local frames = {}
    for n, cel in ipairs(cels) do
        local pixels = {}
        for i = 1, width * height do pixels[i] = 0 end
        for _, run in ipairs(cel.runs) do
            local row = (run.y - top) * width + run.x - left
            for k = 0, run.count - 1 do
                pixels[row + k + 1] = runs:byte(run.data + k) or 0
            end
        end
        frames[n] = image_create_indexed(width, height, pixels, palette, 0)
    end

    local doing = mode == "walk" and "walking" or "standing"
    local description = string.format("%s %s, %s - %dx%d",
        actor.name, doing, facing.name:lower(), width, height)
    if mode ~= "walk" then
        return { type = "image", image = frames[1], description = description }
    end
    return { type = "animation", animation = animation_create(frames, 80),
             image = frames[1], frames = frames, description = description }
end

local function swatch_image(palette, description)
    -- Render 16×16 grid of colored cells
    local CELL, GRID = 16, 16
    local SIZE = CELL * GRID

    local rgb = {}
    local n = 0
    for py = 0, SIZE - 1 do
        for px = 0, SIZE - 1 do
            local ci = math.floor(py / CELL) * GRID + math.floor(px / CELL)
            n = n + 1; rgb[n] = palette[ci * 3 + 1]
            n = n + 1; rgb[n] = palette[ci * 3 + 2]
            n = n + 1; rgb[n] = palette[ci * 3 + 3]
        end
    end

    local img = image_create_rgb(SIZE, SIZE, rgb)
    return {
        type = "image",
        image = img,
        description = description
    }
end

local function load_palette_image(raw, what)
    local palette = {}
    for i = 1, PALETTE_SIZE do palette[i] = math.min((raw:byte(i) or 0) * 4, 255) end
    return swatch_image(palette, what .. " - palette")
end

-- ── Chunks, recognised by content ──────────────────────────────────

local PICTURE_MIN = STRIDE * 200
local NARROW_PICTURE = 640 * 400   -- the one picture stored without the 1024 stride
local TITLE_SCENE = "I12"
local TITLE_VIEW_Y = 0x1cc         -- where ScummVM's Scene9120 first looks at it
local TITLE_LAYER_ROWS = 10        -- and how far below that view it draws the billboard

local function scene_path(game_path, scene_id)
    return find_file(game_path, scene_filename(scene_id:sub(1, 1), tonumber(scene_id:sub(2))))
end

-- The offset/size table, or nil for the few files that are not chunk archives.
local function read_chunk_table(f)
    local offsets, sizes = read_scene_tables(f)
    if not offsets then return nil end
    local length = file_size(f)
    if offsets[0] ~= TABLE_SIZE * 2 then return nil end
    for i = 0, TABLE_ENTRIES - 1 do
        if sizes[i] > 0 and offsets[i] + sizes[i] > length then return nil end
    end
    return offsets, sizes
end

-- The frames of a strip sprite chunk, each a list of runs. The frame count is not
-- stored: it is the one whose last frame ends where the chunk does.
local function read_animation_frames(raw)
    local descriptors, previous = {}, 0
    while (#descriptors + 1) * FRAME_DESCRIPTOR_SIZE <= #raw do
        local base = #descriptors * FRAME_DESCRIPTOR_SIZE
        local start, spans = u32le(raw, base + 1), u16le(raw, base + 13)
        if start < previous or start > #raw or spans > 30000 then break end
        descriptors[#descriptors + 1] = { start = start, spans = spans }
        previous = start
    end

    local function walk(count, descriptor)
        local at, runs = count * FRAME_DESCRIPTOR_SIZE + descriptor.start + 1, {}
        for _ = 1, descriptor.spans do
            if at + 4 > #raw then return nil end
            local x, y, length = u16le(raw, at), u16le(raw, at + 2), raw:byte(at + 4)
            at = at + 5
            if x >= STRIDE or y >= 1024 or at + length - 1 > #raw then return nil end
            runs[#runs + 1] = { x, y, length, at }
            at = at + length
        end
        return runs, at - 1
    end

    for count = #descriptors, 1, -1 do
        local runs, ends = walk(count, descriptors[count])
        if runs and ends == #raw then
            local frames = {}
            for i = 1, count do
                frames[i] = walk(count, descriptors[i])
                if not frames[i] then return nil end
            end
            return frames
        end
    end
    return nil
end

-- A strip sprite chunk: 14-byte descriptors, then every frame's spans.
local function looks_like_animation(f, offset, size)
    if size < 2 * FRAME_DESCRIPTOR_SIZE then return false end
    local head = file_read(f, offset, 2 * FRAME_DESCRIPTOR_SIZE)
    local first, second = u32le(head, 1), u32le(head, 15)
    if u16le(head, 13) + u16le(head, 27) == 0 then return false end   -- black picture rows
    local spans = u16le(head, 13)
    if first ~= 0 or spans > 30000 then return false end
    -- the second descriptor's offset is the length of the first frame; a single frame has none
    local follows = second < size and u16le(head, 27) <= 30000
    local length = follows and second or size - FRAME_DESCRIPTOR_SIZE
    if length < spans * 5 or length > spans * 260 then return false end
    if follows and size % STRIDE ~= 0 then return true end
    -- a single frame, or a size a picture could have: walk the whole chunk
    return read_animation_frames(file_read(f, offset, size)) ~= nil
end

-- A block list: a count, then positioned runs. Only the first few are checked here.
local function looks_like_layer(f, offset, size)
    if size < 9 then return false end
    local count = u16le(file_read(f, offset, 2), 1)
    if count == 0 or count * 7 + 2 > size then return false end
    local at = 2
    for _ = 1, math.min(count, 6) do
        if at + 6 > size then return false end
        local head = file_read(f, offset + at, 6)
        local x, y, length = u16le(head, 1), u16le(head, 3), u16le(head, 5)
        if x >= STRIDE or y >= 1024 or length == 0 or length > STRIDE then return false end
        at = at + 6 + length
    end
    return at <= size
end

local function chunk_kind(f, offset, size)
    if size == 0 then return nil end
    if size == PALETTE_SIZE then return "palette" end
    if looks_like_animation(f, offset, size) then return "animation" end
    if looks_like_layer(f, offset, size) then return "layer" end
    if size == NARROW_PICTURE or (size >= PICTURE_MIN and size % STRIDE == 0) then return "picture" end
    return nil
end

local function grey_palette()
    local palette = {}
    for i = 0, 255 do
        palette[i * 3 + 1], palette[i * 3 + 2], palette[i * 3 + 3] = i, i, i
    end
    return palette
end

-- The colours a chunk is shown with: the last palette stored before it, else the first one.
local function palette_for_chunk(f, offsets, sizes, chunk)
    local found
    for i = 0, TABLE_ENTRIES - 1 do
        if sizes[i] == PALETTE_SIZE then
            if i < chunk or not found then found = i end
            if i >= chunk then break end
        end
    end
    return found and read_palette_from_entry(f, offsets, sizes, found) or grey_palette()
end

-- Every run of a block list as {x, y, length, position of its pixels}, or nil.
local function read_layer_runs(raw)
    local runs, at = {}, 3
    for _ = 1, u16le(raw, 1) do
        if at + 5 > #raw then return nil end
        local x, y, length = u16le(raw, at), u16le(raw, at + 2), u16le(raw, at + 4)
        at = at + 6
        if x >= STRIDE or y >= 1024 or at + length - 1 > #raw then return nil end
        runs[#runs + 1] = { x, y, length, at }
        at = at + length
    end
    return runs
end

-- Draws each list of runs on a canvas shared by all of them, so frames stay aligned.
local function render_runs(raw, lists, palette)
    local left, top, right, bottom = STRIDE, 1024, 0, 0
    for _, runs in ipairs(lists) do
        for _, run in ipairs(runs) do
            left, top = math.min(left, run[1]), math.min(top, run[2])
            right, bottom = math.max(right, run[1] + run[3]), math.max(bottom, run[2] + 1)
        end
    end
    local width, height = right - left, bottom - top
    if width <= 0 or height <= 0 then return nil end

    -- The game draws every byte of a run, black included, so only what no run covers is
    -- transparent: mark that with an index the chunk does not use.
    local used = {}
    for _, runs in ipairs(lists) do
        for _, run in ipairs(runs) do
            for k = 0, run[3] - 1 do used[raw:byte(run[4] + k)] = true end
        end
    end
    local clear = 0
    while clear < 255 and used[clear] do clear = clear + 1 end

    local images = {}
    for n, runs in ipairs(lists) do
        local pixels = {}
        for i = 1, width * height do pixels[i] = clear end
        for _, run in ipairs(runs) do
            local row = (run[2] - top) * width + run[1] - left
            for k = 0, run[3] - 1 do pixels[row + k + 1] = raw:byte(run[4] + k) end
        end
        images[n] = image_create_indexed(width, height, pixels, palette, clear)
    end
    return images, width, height, left, top
end

function load_chunk(game_path, scene_id, chunk)
    local path = scene_path(game_path, scene_id)
    local f = path and file_open(path)
    if not f then return nil end
    local offsets, sizes = read_chunk_table(f)
    local kind = offsets and chunk < TABLE_ENTRIES and chunk_kind(f, offsets[chunk], sizes[chunk])
    if not kind then file_close(f) return nil end
    local raw = file_read(f, offsets[chunk], sizes[chunk])
    local palette = palette_for_chunk(f, offsets, sizes, chunk)
    file_close(f)

    local what = string.format("Scene %s chunk %d", scene_id, chunk)
    if kind == "palette" then
        return load_palette_image(raw, what)
    end

    if kind == "picture" then
        local pixels, height, width
        if #raw == NARROW_PICTURE then
            pixels, height, width = { raw:byte(1, 0) }, 400, 640
            for i = 1, #raw do pixels[i] = raw:byte(i) end
        else
            pixels, height, width = decode_framebuffer_blob(raw)
        end
        return { type = "image", image = image_create_indexed(width, height, pixels, palette),
                 description = string.format("%s - %dx%d picture", what, width, height) }
    end

    local lists
    if kind == "layer" then
        local runs = read_layer_runs(raw)
        lists = runs and { runs }
    else
        lists = read_animation_frames(raw)
    end
    local images, width, height, left, top
    if lists then images, width, height, left, top = render_runs(raw, lists, palette) end
    if not images then
        return { type = "text", text = what .. " - could not be decoded" }
    end
    local description = string.format("%s - %dx%d %s at %d,%d", what, width, height, kind, left, top)
    if #images == 1 then
        return { type = "image", image = images[1], description = description }
    end
    return { type = "animation", animation = animation_create(images, 100), image = images[1],
             frames = images, description = description .. string.format(", %d frames", #images) }
end

function load_region_map(game_path, scene_id)
    local path = scene_path(game_path, scene_id)
    local f = path and file_open(path)
    if not f then return nil end
    local offsets, sizes = read_chunk_table(f)
    if not offsets or sizes[2] == 0 then file_close(f) return nil end
    local raw = file_read(f, offsets[2], sizes[2])
    local height = math.floor(sizes[0] / STRIDE)
    file_close(f)

    local bytes, n = {}, 0
    for at = 1, #raw - 2, 3 do
        local value = raw:byte(at)
        for _ = 1, math.min(u16le(raw, at + 1), STRIDE * height - n) do
            n = n + 1
            bytes[n] = string.char(value)
        end
    end
    while n < STRIDE * height do
        n = n + 1
        bytes[n] = "\0"
    end
    local pixels, rows, width = decode_framebuffer_blob(table.concat(bytes, "", 1, STRIDE * height))
    local shades = {}
    for i = 0, 255 do
        local v = (i * 37) % 256
        shades[i * 3 + 1], shades[i * 3 + 2], shades[i * 3 + 3] = v, v, v
    end
    return { type = "image", image = image_create_indexed(width, rows, pixels, shades),
             description = string.format("Scene %s region map - %dx%d, one shade per region", scene_id, width, rows) }
end

-- ── Title screen ─────────────────────────────────────────────────
-- The billboard of the opening: a tall picture, with the lettering and monsters
-- added as block lists (chunks 2-7) when the spotlights come on.

function load_title(game_path, view_only)
    local path = scene_path(game_path, TITLE_SCENE)
    local f = path and file_open(path)
    if not f then return nil end
    local offsets, sizes = read_chunk_table(f)
    if not offsets then file_close(f) return nil end
    local base = file_read(f, offsets[0], sizes[0])
    local palette = read_palette_from_entry(f, offsets, sizes, 1)
    local height = math.floor(#base / STRIDE)

    local pixels = {}
    for y = 0, height - 1 do
        for x = 0, SCREEN_W - 1 do
            pixels[y * SCREEN_W + x + 1] = base:byte(y * STRIDE + x + 1)
        end
    end
    for chunk = 2, 7 do
        local raw = file_read(f, offsets[chunk], sizes[chunk])
        for _, run in ipairs(read_layer_runs(raw) or {}) do
            local y = run[2] + TITLE_VIEW_Y + TITLE_LAYER_ROWS
            for k = 0, run[3] - 1 do
                if run[1] + k < SCREEN_W and y < height then
                    pixels[y * SCREEN_W + run[1] + k + 1] = raw:byte(run[4] + k)
                end
            end
        end
    end
    file_close(f)

    if view_only then
        local view = {}
        for i = 1, SCREEN_W * SCREEN_H do view[i] = pixels[TITLE_VIEW_Y * SCREEN_W + i] or 0 end
        pixels, height = view, SCREEN_H
    end
    return { type = "image", image = image_create_indexed(SCREEN_W, height, pixels, palette),
             description = string.format("Title %s - %dx%d", view_only and "screen" or "picture, whole", SCREEN_W, height) }
end

-- ── Detection ────────────────────────────────────────────────────

function engine.detect(game_path)
    -- Hollywood Monsters: must have RESOURCE.000 and at least one chapter file
    local has_main = find_file(game_path, "RESOURCE.000") ~= nil
    local has_chapter = find_file(game_path, "RESOURCE.A00") ~= nil
                     or find_file(game_path, "RESOURCE.B00") ~= nil
    local has_r003 = find_file(game_path, "RESOURCE.003") ~= nil

    return has_main and has_chapter and has_r003
end

-- ── Resource tree ────────────────────────────────────────────────

function engine.get_resources(game_path)
    local resources = {}

    for _, chapter in ipairs(CHAPTERS) do
        local chapter_node = {
            id       = "chapter_" .. chapter.letter,
            name     = chapter.name,
            type     = "category",
            children = {}
        }

        local has_scenes = false

        for scene_num = chapter.first, chapter.last do
            local fname = scene_filename(chapter.letter, scene_num)
            local fpath = find_file(game_path, fname)

            if fpath then
                has_scenes = true
                local scene_id = string.format("%s%02d", chapter.letter, scene_num)
                local scene_children = {}
                local vf = file_open(fpath)
                if vf then
                    local vo, vs = read_chunk_table(vf)
                    if vo then
                        local room = chapter.letter ~= "I"
                        local function add(id, name, kind)
                            scene_children[#scene_children + 1] = { id = id, name = name, type = kind }
                        end
                        local first = 0
                        if room then
                            add("bg_" .. scene_id, "Background", "image")
                            add("pal_" .. scene_id, "Palette", "palette")
                            if vs[2] > 0 then add("regions_" .. scene_id, "Region Map", "image") end
                            first = 5
                        end
                        local names = { picture = "Picture", animation = "Animation",
                                        layer = "Layer", palette = "Palette" }
                        for chunk = first, TABLE_ENTRIES - 1 do
                            local kind = chunk_kind(vf, vo[chunk], vs[chunk])
                            if kind and not (kind == "palette" and not room) then
                                add(string.format("chunk_%s_%d", scene_id, chunk),
                                    string.format("%s %d", names[kind], chunk),
                                    kind == "palette" and "palette" or kind == "animation" and "animation" or "image")
                            end
                        end
                    end
                    file_close(vf)
                end

                chapter_node.children[#chapter_node.children + 1] = {
                    id       = "scene_" .. scene_id,
                    name     = string.format("Scene %s%02d", chapter.letter, scene_num),
                    type     = "category",
                    children = scene_children
                }
            end
        end

        -- files that are not chunk archives have nothing to list
        local listed = {}
        for _, node in ipairs(chapter_node.children) do
            if #node.children > 0 then listed[#listed + 1] = node end
        end
        chapter_node.children = listed

        if has_scenes then
            resources[#resources + 1] = chapter_node
        end
    end

    -- Add sound bank categories (RESOURCE.Sxx - ambient/SFX, not speech)
    for ch_idx, chapter in ipairs(CHAPTERS) do
        local sb_fname = string.format("RESOURCE.S%02d", ch_idx)
        local sb_path = find_file(game_path, sb_fname)
        if sb_path then
            local sf = file_open(sb_path)
            if sf then
                local sf_size = file_size(sf)
                local offs = read_cue_offsets(sf, SOUNDBANK_CUE_ENTRIES)
                file_close(sf)

                if offs then
                    local sb_children = {}
                    for cue = 0, SOUNDBANK_CUE_ENTRIES - 2 do
                        local _, size = cue_span(offs, cue, sf_size)
                        if size and size > 1 then
                            sb_children[#sb_children + 1] = {
                                id   = string.format("soundbank_%d_%d", ch_idx, cue),
                                name = string.format("Clip %d", cue),
                                type = "sound"
                            }
                        end
                    end
                    if #sb_children > 0 then
                        resources[#resources + 1] = {
                            id   = "soundbank_ch_" .. chapter.letter,
                            name = string.format("Sound Bank %s (%d clips)", chapter.name, #sb_children),
                            type = "category",
                            children = sb_children
                        }
                    end
                end
            end
        end
    end

    -- Add music categories (RESOURCE.M0x)
    for ch_idx, chapter in ipairs(CHAPTERS) do
        local mfname = string.format("RESOURCE.M%02d", ch_idx)
        local mpath = find_file(game_path, mfname)
        if mpath then
            local mf = file_open(mpath)
            if mf then
                local mf_size = file_size(mf)
                local offs = read_cue_offsets(mf, MUSIC_CUE_ENTRIES)
                file_close(mf)

                if offs then
                    local music_children = {}
                    for cue = 0, MUSIC_CUE_ENTRIES - 2 do
                        local _, size = cue_span(offs, cue, mf_size)
                        if size and size > 1 then
                            music_children[#music_children + 1] = {
                                id   = string.format("music_%d_%d", ch_idx, cue),
                                name = string.format("Cue %d", cue),
                                type = "sound"
                            }
                        end
                    end
                    if #music_children > 0 then
                        resources[#resources + 1] = {
                            id   = "music_ch_" .. chapter.letter,
                            name = string.format("Music %s (%d cues)", chapter.name, #music_children),
                            type = "category",
                            children = music_children
                        }
                    end
                end
            end
        end
    end

    -- Add speech categories (RESOURCE.004 - monolithic voice archive).
    -- The PCM encoding is language-dependent and can't be told apart from the
    -- game files alone, so both known encodings are exposed side by side.
    local speech004_path = find_file(game_path, "RESOURCE.004")
    if speech004_path then
        local sf = file_open(speech004_path)
        if sf then
            local sf_size = file_size(sf)
            local offs = read_cue_offsets(sf, SPEECH004_CUE_ENTRIES)
            file_close(sf)

            if offs then
                local valid_cues = {}
                for cue = 0, SPEECH004_CUE_ENTRIES - 2 do
                    local _, size = cue_span(offs, cue, sf_size)
                    if size and size > 1 then
                        valid_cues[#valid_cues + 1] = cue
                    end
                end

                if #valid_cues > 0 then
                    local variants = {
                        { key = "es8",  label = "Spanish, 8-bit unsigned @ 22050 Hz" },
                        { key = "it16", label = "Italian, 16-bit signed @ 11025 Hz" },
                    }
                    for _, variant in ipairs(variants) do
                        local groups = {}
                        for gstart = 1, #valid_cues, SPEECH004_ENTRIES_PER_GROUP do
                            local gend = math.min(gstart + SPEECH004_ENTRIES_PER_GROUP - 1, #valid_cues)
                            local group_children = {}
                            for k = gstart, gend do
                                local cue = valid_cues[k]
                                group_children[#group_children + 1] = {
                                    id   = string.format("speech004_%s_%d", variant.key, cue),
                                    name = string.format("Clip %d", cue),
                                    type = "sound"
                                }
                            end
                            groups[#groups + 1] = {
                                id       = string.format("speech004grp_%s_%d", variant.key, gstart),
                                name     = string.format("Clips %d–%d", valid_cues[gstart], valid_cues[gend]),
                                type     = "category",
                                children = group_children
                            }
                        end
                        resources[#resources + 1] = {
                            id       = "speech004_cat_" .. variant.key,
                            name     = string.format("Speech (%s, %d clips)", variant.label, #valid_cues),
                            type     = "category",
                            children = groups
                        }
                    end
                end
            end
        end
    end

    -- Add shared RESOURCE.000 UI resources and resident sound effects
    local r000_path = find_file(game_path, "RESOURCE.000")
    if r000_path then
        local rf = file_open(r000_path)
        if rf then
            local ro, rs = read_r000_tables(rf)
            file_close(rf)

            if ro and rs then
                local main_children = {}

                if ro[R000_ENTRY_OPTIONS_FB] and ro[R000_ENTRY_OPTIONS_FB] > 0
                   and rs[R000_ENTRY_OPTIONS_FB] and rs[R000_ENTRY_OPTIONS_FB] % STRIDE == 0
                   and rs[R000_ENTRY_OPTIONS_FB] >= STRIDE then
                    main_children[#main_children + 1] = {
                        id = "r000_optionsfb", name = "Options Menu Background", type = "image"
                    }
                end

                if ro[R000_ENTRY_INVENTORY_PAGES] and ro[R000_ENTRY_INVENTORY_PAGES] > 0
                   and rs[R000_ENTRY_INVENTORY_PAGES] and rs[R000_ENTRY_INVENTORY_PAGES] % STRIDE == 0
                   and rs[R000_ENTRY_INVENTORY_PAGES] >= STRIDE then
                    main_children[#main_children + 1] = {
                        id = "r000_invpages", name = "Inventory Pages", type = "image"
                    }
                end

                if ro[R000_ENTRY_OBJECT_PALETTE] and ro[R000_ENTRY_OBJECT_PALETTE] > 0
                   and rs[R000_ENTRY_OBJECT_PALETTE] and rs[R000_ENTRY_OBJECT_PALETTE] > 0 then
                    main_children[#main_children + 1] = {
                        id = "r000_objpal", name = "Object Palette", type = "palette"
                    }
                end

                local sfx_children = {}
                for effect_id = 1, #RESIDENT_SOUND_ENTRIES do
                    local entry = RESIDENT_SOUND_ENTRIES[effect_id]
                    if ro[entry] and ro[entry] > 0 and rs[entry] and rs[entry] > 1 then
                        sfx_children[#sfx_children + 1] = {
                            id = "r000_sfx_" .. effect_id,
                            name = string.format("Effect %d", effect_id),
                            type = "sound"
                        }
                    end
                end
                if #sfx_children > 0 then
                    main_children[#main_children + 1] = {
                        id = "r000_sfx_cat",
                        name = string.format("Resident Sound Effects (%d)", #sfx_children),
                        type = "category",
                        children = sfx_children
                    }
                end

                if #main_children > 0 then
                    resources[#resources + 1] = {
                        id = "r000_cat", name = "Main Data (RESOURCE.000)",
                        type = "category", children = main_children
                    }
                end
            end
        end
    end

    if find_file(game_path, "RESOURCE.000") then
        local characters = { id = "characters", name = "Characters", type = "category", children = {} }
        for _, actor in ipairs(ACTORS) do
            local node = { id = "characters_" .. actor.key, name = actor.name,
                           type = "category", children = {} }
            for _, mode in ipairs({ { "stand", "Standing", "image" }, { "walk", "Walking", "animation" } }) do
                for _, facing in ipairs(ACTOR_FACINGS) do
                    node.children[#node.children + 1] = {
                        id = string.format("actor_%s_%s_%s", mode[1], actor.key, facing.key),
                        name = string.format("%s %s", mode[2], facing.name),
                        type = mode[3]
                    }
                end
            end
            characters.children[#characters.children + 1] = node
        end
        table.insert(resources, 1, characters)
    end

    if scene_path(game_path, TITLE_SCENE) then
        table.insert(resources, 1, { id = "title", name = "Title", type = "category", children = {
            { id = "title_screen", name = "Title Screen", type = "image" },
            { id = "title_picture", name = "Whole Title Picture", type = "image" },
        } })
    end

    return resources
end

-- ── Resource dispatcher ──────────────────────────────────────────

function engine.load_resource(game_path, resource_id, palette_id)
    -- Protagonists: actor_stand_ron_front, actor_walk_sue_back_left
    local mode, actor, facing = resource_id:match("^actor_(%a+)_(%a+)_([%a_]+)$")
    if mode then
        return load_actor(game_path, mode, actor, facing)
    end

    -- Background: bg_A00, bg_B05, etc.
    if resource_id:match("^bg_%u%d%d$") then
        return load_background(game_path, resource_id:sub(4), palette_id)
    end

    -- Palette: pal_A00, etc.
    if resource_id:match("^pal_%u%d%d$") then
        return load_palette_swatch(game_path, resource_id:sub(5))
    end

    if resource_id:match("^regions_%u%d%d$") then
        return load_region_map(game_path, resource_id:sub(9))
    end

    local chunk_scene, chunk = resource_id:match("^chunk_(%u%d%d)_(%d+)$")
    if chunk_scene then
        return load_chunk(game_path, chunk_scene, tonumber(chunk))
    end

    if resource_id == "title_screen" or resource_id == "title_picture" then
        return load_title(game_path, resource_id == "title_screen")
    end

    -- Sound bank clip: soundbank_1_42
    local sb_ch, sb_clip = resource_id:match("^soundbank_(%d+)_(%d+)$")
    if sb_ch and sb_clip then
        return load_soundbank_clip(game_path, tonumber(sb_ch), tonumber(sb_clip))
    end

    -- Music cue: music_1_13
    local mus_ch, mus_cue = resource_id:match("^music_(%d+)_(%d+)$")
    if mus_ch and mus_cue then
        return load_music_cue(game_path, tonumber(mus_ch), tonumber(mus_cue))
    end

    -- Speech clip (RESOURCE.004): speech004_es8_123, speech004_it16_123
    local sp_variant, sp_cue = resource_id:match("^speech004_(%a+%d*)_(%d+)$")
    if sp_variant and sp_cue then
        return load_speech004_clip(game_path, sp_variant, tonumber(sp_cue))
    end

    -- RESOURCE.000 shared UI resources
    if resource_id == "r000_optionsfb" then
        return load_r000_framebuffer(game_path, R000_ENTRY_OPTIONS_FB, "Options Menu Background")
    end
    if resource_id == "r000_invpages" then
        return load_r000_framebuffer(game_path, R000_ENTRY_INVENTORY_PAGES, "Inventory Pages")
    end
    if resource_id == "r000_objpal" then
        return load_r000_object_palette(game_path)
    end

    -- Resident sound effect: r000_sfx_3
    local sfx_id = resource_id:match("^r000_sfx_(%d+)$")
    if sfx_id then
        return load_r000_resident_sfx(game_path, tonumber(sfx_id))
    end

    return nil
end


-- ── Background loader ─────────────────────────────────────────────

function load_background(game_path, scene_id, palette_id)
    local letter = scene_id:sub(1, 1)
    local num    = tonumber(scene_id:sub(2))
    local fname  = scene_filename(letter, num)
    local fpath  = find_file(game_path, fname)
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local offsets, sizes = read_scene_tables(f)
    if not offsets or not sizes or sizes[0] == 0 then
        file_close(f)
        return nil
    end

    local pixels, actual_h, img_w = load_bg_pixels(f, offsets, sizes)

    -- If a palette override is specified, use it
    local palette
    if palette_id and palette_id:match("^pal_%u%d%d$") then
        local pal_scene = palette_id:sub(5)
        local pal_letter = pal_scene:sub(1, 1)
        local pal_num    = tonumber(pal_scene:sub(2))
        local pal_fname  = scene_filename(pal_letter, pal_num)
        local pal_fpath  = find_file(game_path, pal_fname)
        if pal_fpath then
            local pf = file_open(pal_fpath)
            if pf then
                local po, ps = read_scene_tables(pf)
                if po and ps then
                    palette = read_palette_from_scene(pf, po, ps)
                end
                file_close(pf)
            end
        end
    end

    -- Default: read palette from same scene
    if not palette then
        palette = read_palette_from_scene(f, offsets, sizes)
    end

    file_close(f)

    if not pixels or not palette then return nil end

    local img = image_create_indexed(img_w, actual_h, pixels, palette)
    return {
        type = "image",
        image = img,
        description = string.format(
            "Scene %s background - %dx%d, 256 colors (VGA 6-bit)",
            scene_id, img_w, actual_h
        )
    }
end

-- ── Palette swatch ────────────────────────────────────────────────

function load_palette_swatch(game_path, scene_id)
    local letter = scene_id:sub(1, 1)
    local num    = tonumber(scene_id:sub(2))
    local fname  = scene_filename(letter, num)
    local fpath  = find_file(game_path, fname)
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local offsets, sizes = read_scene_tables(f)
    local palette = read_palette_from_scene(f, offsets, sizes)
    file_close(f)

    if not palette then return nil end

    return swatch_image(palette, string.format("Scene %s palette - 256 colors (VGA 6-bit ×4)", scene_id))
end

-- ── Sound bank support (RESOURCE.Sxx) ──────────────────────────────
-- Per-chapter ambient/SFX archive (ScummVM's SoundBank0Player), not voice
-- speech. 1000-entry sequential cue table, 8-bit unsigned PCM @ 11025 Hz.

function load_soundbank_clip(game_path, chapter_idx, clip_idx)
    local fname = string.format("RESOURCE.S%02d", chapter_idx)
    local fpath = find_file(game_path, fname)
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local fsize = file_size(f)
    local offs = read_cue_offsets(f, SOUNDBANK_CUE_ENTRIES)
    if not offs then file_close(f); return nil end

    local clip_off, clip_size = cue_span(offs, clip_idx, fsize)
    if not clip_off or clip_size <= 1 then
        file_close(f)
        return { type = "text", text = string.format("Empty sound bank clip %d", clip_idx) }
    end

    local pcm_data = file_read(f, clip_off, clip_size)
    file_close(f)
    if not pcm_data or #pcm_data < 2 then return nil end

    local snd = sound_create_pcm(SOUNDBANK_SAMPLE_RATE, 8, 1, false, pcm_data)
    local duration_ms = math.floor(clip_size * 1000 / SOUNDBANK_SAMPLE_RATE)
    return {
        type = "sound",
        sound = snd,
        description = string.format(
            "Sound bank clip %d (chapter %d) - %d bytes, %d ms @ %d Hz, 8-bit unsigned PCM",
            clip_idx, chapter_idx, clip_size, duration_ms, SOUNDBANK_SAMPLE_RATE
        )
    }
end

-- ── Music support (RESOURCE.M0x) ───────────────────────────────────
-- Per-chapter music cue archive (ScummVM's MusicPlayer). 100-entry
-- sequential cue table, 16-bit signed little-endian PCM @ 11025 Hz.

function load_music_cue(game_path, chapter_idx, cue_idx)
    local fname = string.format("RESOURCE.M%02d", chapter_idx)
    local fpath = find_file(game_path, fname)
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local fsize = file_size(f)
    local offs = read_cue_offsets(f, MUSIC_CUE_ENTRIES)
    if not offs then file_close(f); return nil end

    local cue_off, cue_size = cue_span(offs, cue_idx, fsize)
    if not cue_off or cue_size <= 1 then
        file_close(f)
        return { type = "text", text = string.format("Empty music cue %d", cue_idx) }
    end

    local pcm_data = file_read(f, cue_off, cue_size)
    file_close(f)
    if not pcm_data or #pcm_data < 2 then return nil end
    if #pcm_data % 2 == 1 then pcm_data = pcm_data:sub(1, #pcm_data - 1) end

    local snd = sound_create_pcm(MUSIC_SAMPLE_RATE, 16, 1, true, pcm_data)
    local duration_ms = math.floor(#pcm_data * 1000 / (MUSIC_SAMPLE_RATE * 2))
    return {
        type = "sound",
        sound = snd,
        description = string.format(
            "Music cue %d (chapter %d) - %d bytes, %d ms @ %d Hz, 16-bit signed PCM",
            cue_idx, chapter_idx, #pcm_data, duration_ms, MUSIC_SAMPLE_RATE
        )
    }
end

-- ── Speech support (RESOURCE.004) ───────────────────────────────────
-- Monolithic voice-speech archive shared across all chapters (ScummVM's
-- SpeechPlayer). 4000-entry sequential cue table; PCM encoding depends on
-- the localized release, so both known encodings are offered:
--   es8  = Spanish, 8-bit unsigned PCM  @ 22050 Hz
--   it16 = Italian, 16-bit signed LE PCM @ 11025 Hz

function load_speech004_clip(game_path, variant, cue_idx)
    local fpath = find_file(game_path, "RESOURCE.004")
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local fsize = file_size(f)
    local offs = read_cue_offsets(f, SPEECH004_CUE_ENTRIES)
    if not offs then file_close(f); return nil end

    local cue_off, cue_size = cue_span(offs, cue_idx, fsize)
    if not cue_off or cue_size <= 1 then
        file_close(f)
        return { type = "text", text = string.format("Empty speech clip %d", cue_idx) }
    end

    local pcm_data = file_read(f, cue_off, cue_size)
    file_close(f)
    if not pcm_data or #pcm_data < 1 then return nil end

    if variant == "it16" then
        if #pcm_data % 2 == 1 then pcm_data = pcm_data:sub(1, #pcm_data - 1) end
        if #pcm_data < 2 then return nil end
        local snd = sound_create_pcm(SPEECH_IT_SAMPLE_RATE, 16, 1, true, pcm_data)
        local duration_ms = math.floor(#pcm_data * 1000 / (SPEECH_IT_SAMPLE_RATE * 2))
        return {
            type = "sound",
            sound = snd,
            description = string.format(
                "Speech clip %d (Italian) - %d bytes, %d ms @ %d Hz, 16-bit signed PCM",
                cue_idx, #pcm_data, duration_ms, SPEECH_IT_SAMPLE_RATE
            )
        }
    end

    local snd = sound_create_pcm(SPEECH_ES_SAMPLE_RATE, 8, 1, false, pcm_data)
    local duration_ms = math.floor(#pcm_data * 1000 / SPEECH_ES_SAMPLE_RATE)
    return {
        type = "sound",
        sound = snd,
        description = string.format(
            "Speech clip %d (Spanish) - %d bytes, %d ms @ %d Hz, 8-bit unsigned PCM",
            cue_idx, #pcm_data, duration_ms, SPEECH_ES_SAMPLE_RATE
        )
    }
end

-- ── RESOURCE.000 shared UI resources ───────────────────────────────

function load_r000_framebuffer(game_path, entry_idx, label)
    local fpath = find_file(game_path, "RESOURCE.000")
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local offsets, sizes = read_r000_tables(f)
    if not offsets or not sizes or not offsets[entry_idx] or offsets[entry_idx] == 0
       or not sizes[entry_idx] or sizes[entry_idx] == 0 then
        file_close(f)
        return nil
    end

    local raw = file_read(f, offsets[entry_idx], sizes[entry_idx])

    -- Prefer a full 768-byte VGA palette entry anywhere in the table; fall
    -- back to the small 32-color object palette, then plain grayscale.
    local palette
    for i = 0, R000_TABLE_ENTRIES - 1 do
        if offsets[i] and offsets[i] > 0 and sizes[i] == PALETTE_SIZE then
            palette = read_palette_from_entry(f, offsets, sizes, i)
            break
        end
    end
    if not palette and offsets[R000_ENTRY_OBJECT_PALETTE] and offsets[R000_ENTRY_OBJECT_PALETTE] > 0
       and sizes[R000_ENTRY_OBJECT_PALETTE] and sizes[R000_ENTRY_OBJECT_PALETTE] > 0 then
        palette = read_palette_from_entry(f, offsets, sizes, R000_ENTRY_OBJECT_PALETTE)
    end
    file_close(f)

    if not raw then return nil end
    if not palette then
        palette = {}
        for i = 0, 255 do
            palette[i * 3 + 1] = i; palette[i * 3 + 2] = i; palette[i * 3 + 3] = i
        end
    end

    local pixels, h, w = decode_framebuffer_blob(raw)
    if not pixels then return nil end

    local img = image_create_indexed(w, h, pixels, palette)
    return {
        type = "image",
        image = img,
        description = string.format("%s - %dx%d, 256 colors", label, w, h)
    }
end

function load_r000_object_palette(game_path)
    local fpath = find_file(game_path, "RESOURCE.000")
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local offsets, sizes = read_r000_tables(f)
    if not offsets or not sizes or not offsets[R000_ENTRY_OBJECT_PALETTE]
       or offsets[R000_ENTRY_OBJECT_PALETTE] == 0 then
        file_close(f)
        return nil
    end

    local pal_size = sizes[R000_ENTRY_OBJECT_PALETTE]
    local pal_raw = file_read(f, offsets[R000_ENTRY_OBJECT_PALETTE], pal_size)
    file_close(f)
    if not pal_raw or #pal_raw < 3 then return nil end

    local num_colors = math.min(math.floor(#pal_raw / 3), R000_OBJECT_PALETTE_COLORS)
    local CELL, GRID = 32, 8
    local W, H = CELL * GRID, CELL * math.ceil(num_colors / GRID)

    local rgb = {}
    local n = 0
    for py = 0, H - 1 do
        for px = 0, W - 1 do
            local ci = math.floor(py / CELL) * GRID + math.floor(px / CELL)
            local r, g, b = 0, 0, 0
            if ci < num_colors then
                r = math.min(pal_raw:byte(ci * 3 + 1) * 4, 255)
                g = math.min(pal_raw:byte(ci * 3 + 2) * 4, 255)
                b = math.min(pal_raw:byte(ci * 3 + 3) * 4, 255)
            end
            n = n + 1; rgb[n] = r
            n = n + 1; rgb[n] = g
            n = n + 1; rgb[n] = b
        end
    end

    local img = image_create_rgb(W, H, rgb)
    return {
        type = "image",
        image = img,
        description = string.format("Object palette - %d colors (VGA 6-bit ×4)", num_colors)
    }
end

function load_r000_resident_sfx(game_path, effect_id)
    if effect_id < 1 or effect_id > #RESIDENT_SOUND_ENTRIES then return nil end
    local fpath = find_file(game_path, "RESOURCE.000")
    if not fpath then return nil end

    local f = file_open(fpath)
    if not f then return nil end

    local offsets, sizes = read_r000_tables(f)
    local entry = RESIDENT_SOUND_ENTRIES[effect_id]
    if not offsets or not sizes or not offsets[entry] or offsets[entry] == 0
       or not sizes[entry] or sizes[entry] < 2 then
        file_close(f)
        return nil
    end

    local pcm_data = file_read(f, offsets[entry], sizes[entry])
    file_close(f)
    if not pcm_data or #pcm_data < 2 then return nil end
    if #pcm_data % 2 == 1 then pcm_data = pcm_data:sub(1, #pcm_data - 1) end

    local snd = sound_create_pcm(RESIDENT_SOUND_RATE, 16, 1, true, pcm_data)
    local duration_ms = math.floor(#pcm_data * 1000 / (RESIDENT_SOUND_RATE * 2))
    return {
        type = "sound",
        sound = snd,
        description = string.format(
            "Resident sound effect %d - %d bytes, %d ms @ %d Hz, 16-bit signed PCM",
            effect_id, #pcm_data, duration_ms, RESIDENT_SOUND_RATE
        )
    }
end

return engine

