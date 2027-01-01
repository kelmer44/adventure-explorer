-- Room composites for Sierra SCI games (SCI0, SCI1 and SCI1.1).
--
-- A room's sprites are placed by its script, so run the room object's init the
-- way a first visit would (every global zero) with a small PMachine, and note
-- which objects it puts on screen, where, and with which view/loop/cel.
-- System classes are not interpreted: the handful of messages that matter
-- (init, posn, setLoop, hide, ...) are handled natively and the rest ignored.
-- Formats and semantics follow ScummVM engines/sci/engine.

local M = {}

local MAGIC = 0x1234
local floor = math.floor

local function u8(d, p) return d:byte(p + 1) or 0 end            -- p is 0-based
local function u16(d, p)
    local a, b = d:byte(p + 1, p + 2)
    if not b then return 0 end
    return a + b * 256
end
local function s16(v)
    v = v % 65536
    return v >= 32768 and v - 65536 or v
end
local function cstring(d, p)
    local e = d:find("\0", p + 1, true)
    return e and d:sub(p + 1, e - 1) or ""
end

local function bitop(a, b, f)
    a, b = a % 65536, b % 65536
    local r, m = 0, 1
    while a > 0 or b > 0 do
        if f(a % 2, b % 2) then r = r + m end
        a, b, m = floor(a / 2), floor(b / 2), m * 2
    end
    return r
end
local function band(a, b) return bitop(a, b, function(x, y) return x == 1 and y == 1 end) end
local function bor(a, b) return bitop(a, b, function(x, y) return x == 1 or y == 1 end) end
local function bxor(a, b) return bitop(a, b, function(x, y) return x ~= y end) end

-- ============================================================================
-- Scripts, objects, classes
-- ============================================================================

-- host.read(type, number) returns a resource's bytes; host.sci11 picks the
-- script format.
function M.open(host)
    local game = { host = host, scripts = {}, selectors = {}, sel = {}, class_script = {} }

    local names = host.read(6, 997)
    if not names then return nil end
    for i = 0, u16(names, 0) do
        local off = u16(names, 2 + i * 2)
        local name = names:sub(off + 3, off + 2 + u16(names, off))
        game.selectors[i] = name
        if game.sel[name] == nil then game.sel[name] = i end
    end

    local classes = host.read(6, 996)
    if not classes then return nil end
    for i = 0, floor(#classes / 4) - 1 do
        game.class_script[i] = u16(classes, i * 4 + 2)
    end
    return game
end

local function add_object(script, addr, vals, sel_ids, methods, name_at)
    local sci11 = script.sci11
    local o = {
        script = script, addr = addr, vals = vals, sel_ids = sel_ids,
        methods = methods,
        species = vals[sci11 and 5 or 0], super = vals[sci11 and 6 or 1],
    }
    o.isclass = (vals[sci11 and 7 or 2] or 0) >= 32768
    o.name = name_at(vals[sci11 and 8 or 3] or 0)
    script.objects[addr] = o
    script.list[#script.list + 1] = o
end

local function parse_sci11(script, code, heap)
    local function name_at(p) return cstring(heap, p) end
    local nlocals = u16(heap, 2)
    for i = 0, nlocals - 1 do script.locals[i] = s16(u16(heap, 4 + i * 2)) end
    local p = 4 + nlocals * 2
    while p + 18 <= #heap and u16(heap, p) == MAGIC do
        local n = u16(heap, p + 2)
        if n < 9 then break end
        local vals = {}
        for i = 0, n - 1 do vals[i] = u16(heap, p + i * 2) end
        local sel_ids
        if vals[7] >= 32768 then
            sel_ids = {}
            for i = 0, n - 1 do sel_ids[i] = u16(code, vals[2] + i * 2) end
        end
        local methods, mp = {}, vals[3]
        for i = 0, u16(code, mp) - 1 do
            methods[u16(code, mp + 2 + i * 4)] = u16(code, mp + 4 + i * 4)
        end
        add_object(script, p, vals, sel_ids, methods, name_at)
        p = p + n * 2
    end
    for i = 0, u16(code, 6) - 1 do script.exports[i] = u16(code, 8 + i * 2) end
end

local function parse_sci0(script, code)
    local function name_at(p) return cstring(code, p) end
    -- SCI0 early scripts start with a locals count
    local p = (u16(code, 0) > 16 or u16(code, 2) < 4) and 2 or 0
    while p + 4 <= #code do
        local kind, size = u16(code, p), u16(code, p + 2)
        if kind == 0 or size < 4 then break end
        if (kind == 1 or kind == 6) and size >= 12 then
            local at = p + 12
            local n = u16(code, at - 2)
            local vals = {}
            for i = 0, n - 1 do vals[i] = u16(code, at + i * 2) end
            local sel_ids
            if kind == 6 then
                sel_ids = {}
                for i = 0, n - 1 do sel_ids[i] = u16(code, at + (n + i) * 2) end
            end
            local methods, mp = {}, at + u16(code, at - 4) - 2
            local count = u16(code, mp)
            for i = 0, count - 1 do
                methods[u16(code, mp + 2 + i * 2)] = u16(code, mp + 2 + (count + 1 + i) * 2)
            end
            add_object(script, at, vals, sel_ids, methods, name_at)
        elseif kind == 7 then
            for i = 0, u16(code, p + 4) - 1 do script.exports[i] = u16(code, p + 6 + i * 2) end
        elseif kind == 10 then
            for i = 0, floor((size - 4) / 2) - 1 do script.locals[i] = s16(u16(code, p + 4 + i * 2)) end
        end
        p = p + size
    end
end

local function load_script(game, num)
    local s = game.scripts[num]
    if s ~= nil then return s or nil end
    game.scripts[num] = false
    local code = game.host.read(2, num)
    if not code then return nil end
    local sci11 = game.host.sci11
    s = { num = num, code = code, sci11 = sci11, objects = {}, list = {}, exports = {}, locals = {} }
    if sci11 then
        local heap = game.host.read(17, num)
        if not heap then return nil end
        parse_sci11(s, code, heap)
    else
        parse_sci0(s, code)
    end
    game.scripts[num] = s
    return s
end

local function class_of(game, num)
    local sn = game.class_script[num]
    if not sn then return nil end
    local s = load_script(game, sn)
    if not s then return nil end
    for _, o in ipairs(s.list) do
        if o.isclass and o.species == num then return o end
    end
    return nil
end

local function superclass(game, o)
    if o.parent == nil then
        o.parent = (o.super and o.super ~= 65535 and class_of(game, o.super)) or false
    end
    return o.parent or nil
end

local function kind_of(game, o, names)
    local depth = 0
    while o and depth < 16 do
        if names[o.name] then return true end
        o, depth = superclass(game, o), depth + 1
    end
    return false
end

local function prop_index(game, o, sel)
    if not o.index then
        local cls, depth = o, 0
        while cls and not cls.sel_ids and depth < 8 do
            cls, depth = superclass(game, cls), depth + 1
        end
        o.index = {}
        if cls and cls.sel_ids then
            for i, id in pairs(cls.sel_ids) do o.index[id] = i end
        end
    end
    return o.index[sel]
end

local function find_method(game, o, sel)
    local depth = 0
    while o and depth < 16 do
        if o.methods[sel] then return o.methods[sel], o end
        o, depth = superclass(game, o), depth + 1
    end
    return nil
end

-- ============================================================================
-- Running a room
-- ============================================================================

local function num(v)
    if type(v) == "table" then return 1 end
    return v or 0
end

local Run = {}
Run.__index = Run

function Run:get(o, name)
    local sel = self.game.sel[name]
    local i = sel and prop_index(self.game, o, sel)
    if not i then return nil end
    local s = self.state[o]
    if s and s[i] ~= nil then return s[i] end
    local v = o.vals[i]
    return v and s16(v)
end

function Run:set(o, i, v)
    local s = self.state[o]
    if not s then s = {}; self.state[o] = s end
    s[i] = v
end

function Run:put(o, name, v)
    local sel = self.game.sel[name]
    local i = sel and prop_index(self.game, o, sel)
    if i then self:set(o, i, v) end
end

function Run:flags(o)
    local f = self.seen[o]
    if not f then f = {}; self.seen[o] = f; self.order[#self.order + 1] = o end
    return f
end

function Run:locals_of(script)
    local l = self.locals[script]
    if not l then
        l = {}
        for i, v in pairs(script.locals) do l[i] = v end
        self.locals[script] = l
    end
    return l
end

-- Messages with an effect on what is on screen. Arguments are 1-based.
local NATIVE = {
    init = function(r, o, a) local f = r:flags(o); f.inited, f.removed = true, false end,
    addToPic = function(r, o) r:flags(o).inited = true end,
    dispose = function(r, o) r:flags(o).removed = true end,
    delete = function(r, o) r:flags(o).removed = true end,
    hide = function(r, o) r:flags(o).hidden = true end,
    show = function(r, o) r:flags(o).hidden = false end,
    posn = function(r, o, a)
        if #a >= 2 then r:flags(o).placed = true; r:put(o, "x", a[1]); r:put(o, "y", a[2]) end
        if a[3] then r:put(o, "z", a[3]) end
    end,
    setLoop = function(r, o, a)
        if type(a[1]) == "number" and a[1] >= 0 then r:put(o, "loop", a[1]) end
    end,
    setCel = function(r, o, a)
        if type(a[1]) == "number" and a[1] >= 0 then r:put(o, "cel", a[1]) end
    end,
    setPri = function(r, o, a)
        if type(a[1]) == "number" and a[1] >= 0 then
            r:flags(o).priority = a[1]
            r:put(o, "priority", a[1])
        end
    end,
    drawPic = function(r, o, a)
        if type(a[1]) == "number" and a[1] > 0 then r.picture = a[1] end
    end,
}

-- A state script runs its first state as soon as it is attached.
NATIVE.setScript = function(r, o, a)
    local s = a[1]
    if type(s) ~= "table" or s.script ~= r.script or r.started[s] then return end
    r.started[s] = true
    local client = r.game.sel.client
    local i = client and prop_index(r.game, s, client)
    if i then r:set(s, i, o) end
    local own = r.game.sel.init and s.methods[r.game.sel.init]
    if own then r:call(s.script, own, s, {}) end
    local cs = r.game.sel.changeState
    local code = cs and s.methods[cs]
    if code then
        r:put(s, "state", 0)
        r:call(s.script, code, s, { 0 })
    end
end

-- Send one message. Only the room script's own code is interpreted.
function Run:message(target, sel, args)
    if type(target) ~= "table" then return 0 end
    local i = prop_index(self.game, target, sel)
    if i then
        if #args == 0 then
            local s = self.state[target]
            if s and s[i] ~= nil then return s[i] end
            return s16(target.vals[i] or 0)
        end
        self:set(target, i, args[1])
        local name = self.game.selectors[sel]
        if name == "x" or name == "y" then self:flags(target).placed = true end
        return args[1]
    end
    local name = self.game.selectors[sel]
    local native = NATIVE[name]
    if native then native(self, target, args) end
    local code, owner = find_method(self.game, target, sel)
    if code and owner.script == self.script and name ~= "dispose" then
        return self:call(owner.script, code, target, args)
    end
    return target
end

function Run:export(script_num, index)
    local s = load_script(self.game, script_num)
    if not s then return 0 end
    local v = s.exports[index]
    return v and s.objects[v] or 0
end

function Run:kernel(id, args)
    if id == 2 then                                   -- ScriptID
        return self:export(num(args[1]), num(args[2]))
    elseif id == 4 then                               -- Clone
        local src = args[1]
        if type(src) ~= "table" then return 0 end
        local copy = {}
        for k, v in pairs(src) do copy[k] = v end
        copy.isclass = false
        copy.clone = true
        local s = {}
        for k, v in pairs(self.state[src] or {}) do s[k] = v end
        self.state[copy] = s
        return copy
    elseif id == 6 then                               -- IsObject
        return type(args[1]) == "table" and 1 or 0
    elseif id == 8 then                               -- DrawPic
        if type(args[1]) == "number" and args[1] > 0 then self.picture = args[1] end
    end
    return 0
end

-- Interpret the code at `pc` of a script. args are the parameters after argc.
function Run:call(script, pc, self_obj, args)
    if self.depth >= 12 then return 0 end
    self.depth = self.depth + 1
    local code = script.code
    local params = { [0] = #args }
    for i, v in ipairs(args) do params[i] = v end
    local temps, stack, sp = {}, {}, 0
    local acc, prev, rest = 0, 0, 0
    local globals, locals = self.globals, self:locals_of(script)

    local function push(v) sp = sp + 1; stack[sp] = v end
    local function pop()
        if sp < 1 then return 0 end
        local v = stack[sp]
        sp = sp - 1
        return v
    end

    while self.steps > 0 and pc >= 0 and pc < #code do
        self.steps = self.steps - 1
        local ext = u8(code, pc)
        local op, byte = floor(ext / 2), ext % 2 == 1
        pc = pc + 1

        local function B() local v = u8(code, pc); pc = pc + 1; return v end
        -- unsigned / signed operand whose width the opcode's low bit gives
        local function U()
            if byte then return B() end
            local v = u16(code, pc); pc = pc + 2; return v
        end
        local function S()
            if byte then local v = B(); return v >= 128 and v - 256 or v end
            local v = s16(u16(code, pc)); pc = pc + 2; return v
        end

        -- Pop a parameter frame of `words` entries (plus &rest): argc, args...
        local function frame(words)
            local n = words + rest
            rest = 0
            local base = sp - n
            if base < 1 then base = 1 end
            local list = {}
            local argc = num(stack[base])
            for i = base + 1, sp do list[#list + 1] = stack[i] end
            while #list > 0 and #list > argc + n do list[#list] = nil end
            sp = base - 1
            return list
        end

        local function send(target, bytes)
            local n = floor(bytes / 2) + rest
            rest = 0
            local base = sp - n
            if base < 0 then base = 0 end
            local msg = {}
            for i = base + 1, sp do msg[#msg + 1] = stack[i] end
            sp = base
            local p, result = 1, acc
            while p + 1 <= #msg do
                local sel, argc = num(msg[p]), num(msg[p + 1])
                -- a bad count means the stack is not what we think; stop
                if argc < 0 or argc > #msg then break end
                local a = {}
                for k = 1, argc do a[k] = msg[p + 1 + k] end
                p = p + 2 + argc
                result = self:message(target, sel, a)
            end
            return result
        end

        if op <= 22 then
            if op == 0 then acc = s16(65535 - num(acc) % 65536)
            elseif op == 11 then acc = s16(-num(acc))
            elseif op == 12 then acc = num(acc) == 0 and 1 or 0
            elseif op >= 13 then
                local b, a = acc, pop()
                prev = acc
                local x, y = num(a), num(b)
                if op >= 19 then x, y = x % 65536, y % 65536 end
                local r
                if op == 13 then r = a == b
                elseif op == 14 then r = a ~= b
                elseif op == 15 or op == 19 then r = x > y
                elseif op == 16 or op == 20 then r = x >= y
                elseif op == 17 or op == 21 then r = x < y
                else r = x <= y end
                acc = r and 1 or 0
            else
                local b, a = num(acc), num(pop())
                local r = 0
                if op == 1 then r = a + b
                elseif op == 2 then r = a - b
                elseif op == 3 then r = a * b
                elseif op == 4 then r = b ~= 0 and (a / b >= 0 and floor(a / b) or -floor(-a / b)) or 0
                elseif op == 5 then r = b ~= 0 and a % math.abs(b) or 0
                elseif op == 6 then r = floor((a % 65536) / 2 ^ (b % 16))
                elseif op == 7 then r = (a % 65536) * 2 ^ (b % 16)
                elseif op == 8 then r = bxor(a, b)
                elseif op == 9 then r = band(a, b)
                elseif op == 10 then r = bor(a, b) end
                acc = s16(r)
            end
        elseif op == 23 then local d = S(); if num(acc) ~= 0 then pc = pc + d end
        elseif op == 24 then local d = S(); if num(acc) == 0 then pc = pc + d end
        elseif op == 25 then local d = S(); pc = pc + d
        elseif op == 26 then acc = S()
        elseif op == 27 then push(acc)
        elseif op == 28 then push(S())
        elseif op == 29 then pop()
        elseif op == 30 then push(stack[sp] or 0)
        elseif op == 31 then local n = U(); for i = 0, n - 1 do temps[i] = 0 end
        elseif op == 32 then                          -- call (local procedure)
            local d = S()
            local bytes = B()
            local to = pc + d
            local a = frame(floor(bytes / 2) + 1)
            acc = self:call(script, to, self_obj, a)
        elseif op == 33 then                          -- callk
            local id = U()
            local bytes = B()
            acc = self:kernel(id, frame(floor(bytes / 2) + 1))
        elseif op == 34 then                          -- callb (system script 0)
            U()
            local bytes = B()
            frame(floor(bytes / 2) + 1)
            acc = 0
        elseif op == 35 then                          -- calle
            local sn, index = U(), U()
            local bytes = B()
            local a = frame(floor(bytes / 2) + 1)
            local to = sn == script.num and script.exports[index]
            acc = to and self:call(script, to, self_obj, a) or 0
        elseif op == 36 then break                    -- ret
        elseif op == 37 then acc = send(acc, B())
        elseif op == 40 then local n = U(); acc = class_of(self.game, n) or 0
        elseif op == 42 then acc = send(self_obj, B())
        elseif op == 43 then                          -- super
            local n = U()
            local bytes = B()
            local cls = class_of(self.game, n)
            -- only a superclass defined in the room script has code we follow
            if cls and cls.script == self.script then send(cls, bytes) else send(0, bytes) end
        elseif op == 44 then                          -- &rest
            local from = U()
            for i = from, params[0] do push(params[i]); rest = rest + 1 end
        elseif op == 45 then U(); U(); acc = 0        -- lea
        elseif op == 46 then acc = self_obj
        elseif op == 48 then push(prev)
        elseif op >= 49 and op <= 56 then
            local i = floor(U() / 2)
            local function read()
                if type(self_obj) ~= "table" then return 0 end
                local s = self.state[self_obj]
                if s and s[i] ~= nil then return s[i] end
                return s16(self_obj.vals[i] or 0)
            end
            local function write(v)
                if type(self_obj) == "table" then self:set(self_obj, i, v) end
            end
            if op == 49 then acc = read()
            elseif op == 50 then write(acc)
            elseif op == 51 then push(read())
            elseif op == 52 then write(pop())
            else
                local v = s16(num(read()) + ((op == 53 or op == 55) and 1 or -1))
                write(v)
                if op <= 54 then acc = v else push(v) end
            end
        elseif op == 57 or op == 58 then              -- lofsa / lofss
            local v = U()
            -- absolute in SCI1 late and SCI1.1, relative before that
            local o = script.objects[v] or (not script.sci11 and script.objects[(pc + v) % 65536])
            local r = o or v
            if op == 57 then acc = r else push(r) end
        elseif op == 59 then push(0)
        elseif op == 60 then push(1)
        elseif op == 61 then push(2)
        elseif op == 62 then
            if byte then                              -- debug "file name" opcode
                local e = code:find("\0", pc + 1, true)
                pc = e or #code
            else push(self_obj) end
        elseif op == 63 then pc = pc + 2              -- debug line number
        elseif op >= 64 then
            local kind = op % 4                       -- global, local, temp, param
            local mode = floor(op / 4) % 4            -- load, load to stack, ...
            local indexed = op % 16 >= 8
            local group = floor((op - 64) / 16)       -- 0 load, 1 store, 2 inc, 3 dec
            local n = U()
            if indexed then n = n + num(acc) end
            local store = kind == 0 and globals or kind == 1 and locals or kind == 2 and temps or params
            local to_stack = (op % 8) >= 4
            if group == 0 then
                local v = store[n] or 0
                if to_stack then push(v) else acc = v end
            elseif group == 1 then
                if to_stack then store[n] = pop()
                elseif indexed then acc = pop(); store[n] = acc
                else store[n] = acc end
            else
                local v = s16(num(store[n]) + (group == 2 and 1 or -1))
                store[n] = v
                if to_stack then push(v) else acc = v end
            end
        end
    end
    self.depth = self.depth - 1
    return acc
end

-- The room object of a script: its first export, if that has a picture.
function M.room(game, script_num)
    local s = load_script(game, script_num)
    if not s or script_num == 0 then return nil end
    local o = s.exports[0] and s.objects[s.exports[0]]
    local sel = game.sel.picture
    if not o or o.isclass or not sel or not prop_index(game, o, sel) then return nil end
    local pic = s16(o.vals[prop_index(game, o, sel)] or 0)
    return o, s, pic
end

local function find_ego(game)
    local s = load_script(game, 0)
    if not s then return nil end
    for _, o in ipairs(s.list) do
        if not o.isclass and kind_of(game, o, { Ego = true }) then return o end
    end
    return nil
end

local NOT_SCENERY = {
    Talker = true, Narrator = true, Messager = true, Sound = true,
    InvI = true, InvItem = true, IconItem = true, IconI = true, ControlIcon = true,
    DIcon = true, DText = true, DButton = true, DEdit = true, DSelector = true,
    Cursor = true,
}

-- Runs the room and returns its picture number and the sprites, back to front:
-- { name, view, loop, cel, x, y, z, visible }
function M.sprites(game, script_num)
    local room, script, picture = M.room(game, script_num)
    if not room then return nil end
    local run = setmetatable({
        game = game, script = script, state = {}, seen = {}, order = {}, started = {},
        locals = {}, globals = {}, depth = 0, steps = 30000, picture = nil,
    }, Run)

    local main = load_script(game, 0)
    if main then
        for i, v in pairs(main.locals) do run.globals[i] = v end
    end
    local ego = find_ego(game)
    run.globals[0] = ego or 0
    run.globals[2] = room

    local init = game.sel.init and room.methods[game.sel.init]
    if init then run:call(script, init, room, {}) end

    picture = run.picture or picture
    local sel = game.sel.picture
    local set = run.state[room] and run.state[room][prop_index(game, room, sel)]
    if type(set) == "number" and set > 0 and not run.picture then picture = set end

    local candidates, listed = {}, {}
    local function consider(o)
        if listed[o] or o.isclass then return end
        listed[o] = true
        local view = run:get(o, "view")
        if type(view) ~= "number" or view < 0 or view == 65535 then return end
        local f = run.seen[o] or {}
        -- an object that the room neither starts nor gives a position is not
        -- really part of the scene
        local x, y = num(run:get(o, "x")), num(run:get(o, "y"))
        if not f.inited and not f.placed and x == 0 and y == 0 then return end
        if o == ego and not (f.inited and f.placed and view > 0) then return end
        if kind_of(game, o, NOT_SCENERY) then return end
        local signal = num(run:get(o, "signal")) % 65536
        local y_pri = math.max(0, math.min(14, floor((y - 42) / 10.5) + 1))
        local fixed = f.priority or (floor(signal / 16) % 2 == 1 and run:get(o, "priority"))
        candidates[#candidates + 1] = {
            name = o.name ~= "" and o.name or ("object " .. o.addr),
            view = view, loop = num(run:get(o, "loop")), cel = num(run:get(o, "cel")),
            x = x, y = y, z = num(run:get(o, "z")),
            priority = type(fixed) == "number" and fixed >= 0 and fixed or y_pri,
            -- signal bit 3 = hidden
            visible = f.inited == true and not f.removed and not f.hidden
                and floor(signal / 8) % 2 == 0,
            order = #candidates,
        }
    end
    for _, o in ipairs(script.list) do consider(o) end
    for _, o in ipairs(run.order) do
        if o.clone or o == ego then consider(o) end
    end
    table.sort(candidates, function(a, b)
        if a.priority ~= b.priority then return a.priority < b.priority end
        if a.y ~= b.y then return a.y < b.y end
        return a.order < b.order
    end)
    return picture, candidates
end

return M
