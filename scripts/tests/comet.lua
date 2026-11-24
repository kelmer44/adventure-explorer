-- lua scripts/tests/comet.lua [Shadow of the Comet CD game directory]
-- Without an argument only the synthetic NAR regression tests run.
local engine = dofile('scripts/engines/comet/engine.lua')

local function u32(n) return string.char(n % 256, n // 256 % 256, n // 65536 % 256, n // 16777216 % 256) end
local function voc(flag)
    -- flag byte replaces 'C'; 8-bit PCM block of 4 samples at 11 kHz (divisor 0xA6)
    return string.char(flag) .. 'reative Voice File\26\26\0\10\1\41\17' ..
        '\1' .. string.char(6, 0, 0) .. string.char(0xA6, 0) .. 'abcd' .. '\0'
end

local files = {}
local function mock(blob)
    files = { ['g/D07.NAR'] = blob }
end
function file_open(p) return files[p] and { data = files[p] } or nil end
function file_close() end
function file_size(f) return #f.data end
function file_read(f, o, n) return f.data:sub(o + 1, o + n) end
function file_exists(p) return files[p] ~= nil end
function list_files() local t = {} for k in pairs(files) do t[#t + 1] = k:match('[^/]+$') end return t end
function log_warn() end

-- Slot 0 empty, non-ascending offsets, an empty slot and a trailing clip
local table_size = 6 * 4
local c1, c2, c3 = voc(0), voc(1), voc(2)
local o_c3 = table_size
local o_c1 = o_c3 + #c3
local o_c2 = o_c1 + #c1
mock(u32(0) .. u32(o_c1) .. u32(o_c2) .. u32(0) .. u32(o_c3) .. u32(0) .. c3 .. c1 .. c2)
local tree = engine.get_resources('g')
local cat
for _, c in ipairs(tree) do if c.id == 'nar_D07.NAR' then cat = c end end
assert(cat, 'NAR category missing')
assert(#cat.children == 3, 'expected 3 clips, got ' .. #cat.children)
assert(cat.children[1].id == 'nar_D07.NAR_1' and cat.children[1].type == 'sound')
assert(cat.children[3].id == 'nar_D07.NAR_4')
assert(cat.name:find('Module 7'), cat.name)
assert(cat.children[2].name:find('(' .. #c2 .. 'B)', 1, true), cat.children[2].name)

local created
function sound_create_pcm(rate, bits, ch, signed, pcm) created = { rate, bits, #pcm } return 'snd' end
for _, id in ipairs({ 'nar_D07.NAR_1', 'nar_D07.NAR_2', 'nar_D07.NAR_4' }) do
    local r = engine.load_resource('g', id)
    assert(r.type == 'sound' and r.sound == 'snd', id .. ' -> ' .. tostring(r.type) .. ' ' .. tostring(r.text))
    assert(created[2] == 8 and created[3] == 4, 'pcm length ' .. created[3])
end
local missing = engine.load_resource('g', 'nar_D07.NAR_3')
assert(missing.type == 'text')
files['g/R00.CC4'] = 'x'
files['root/SHADOW/R00.CC4'] = 'x'
assert(engine.detect('g') and engine.detect('root') and not engine.detect('nope'))
print('Comet NAR parsing regressions passed')

if not arg[1] then return end
local dir = arg[1]
function file_open(p) local h = io.open(p, 'rb') return h end
function file_exists(p) local h = io.open(p, 'rb') if not h then return false end h:close() return true end
function file_size(h) return h:seek('end') end
function file_read(h, o, n) assert(h:seek('set', o)) return h:read(n) end
function file_close(h) h:close() end
function list_files(d)
    local t = {}
    local p = io.popen('ls "' .. d .. '"')
    for l in p:lines() do t[#t + 1] = l end
    p:close()
    return t
end
local sounds, nars, failed = 0, 0, 0
function sound_create_pcm(rate, bits, ch, signed, pcm)
    assert(rate >= 4000 and rate <= 48000 and #pcm > 0, 'bad sound')
    sounds = sounds + 1
    return 'snd'
end
assert(engine.detect(dir), 'not detected: ' .. dir)
local tree2 = engine.get_resources(dir)
for _, c in ipairs(tree2) do
    if c.id:match('^nar_') then
        nars = nars + 1
        for _, ch in ipairs(c.children) do
            local r = engine.load_resource(dir, ch.id)
            if r.type ~= 'sound' then failed = failed + 1 print('FAIL', ch.id, r.text) end
        end
        print(c.name)
    end
end
print(string.format('%d NAR files, %d clips decoded, %d failures', nars, sounds, failed))
assert(failed == 0)
