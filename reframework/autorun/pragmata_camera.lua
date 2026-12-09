-- PRAGMATA Camera Mod (REFramework Lua)
-- Open the REFramework menu (Insert) -> Script Generated UI -> "PRAGMATA Camera".
-- Hotkeys: F6 toggle mod, F7 toggle free camera, F8 hide HUD, F9 hide nearest character / show all, F10 pause.
-- Camera presets: in the viewfinder select PRESET and press Enter; PgUp/PgDn slot, F1 save, F2 load, F3 clear, Enter back.
-- Free camera: I/K forward/back, J/L left/right, U/O down/up, mouse / arrow keys look, Z/C roll, Shift fast, Ctrl slow.
-- Photo overlay (viewfinder): shown in the free camera, F5 toggles it there, hidden while F12 (Steam screenshot) is held; PgUp/PgDn select, mouse wheel or +/- adjust, Backspace reset.

local MOD = "PRAGMATA Camera"
local CFG_FILE = "pragmata_camera_config.json"
local REQUEST_FILE = "pragmata_camera_selftest_request.json"
local RESULT_FILE = "pragmata_camera_selftest.json"

local VK = { BACK = 0x08, ENTER = 0x0D, SHIFT = 0x10, CTRL = 0x11, PRIOR = 0x21, NEXT = 0x22, LEFT = 0x25, UP = 0x26, RIGHT = 0x27, DOWN = 0x28,
    C = 0x43, I = 0x49, J = 0x4A, K = 0x4B, L = 0x4C, O = 0x4F, U = 0x55, Z = 0x5A,
    F1 = 0x70, F2 = 0x71, F3 = 0x72, F5 = 0x74, F6 = 0x75, F7 = 0x76, F8 = 0x77, F9 = 0x78, F10 = 0x79, F12 = 0x7B, PLUS = 0xBB, MINUS = 0xBD }
local MAX_PRESETS = 10

local DEFAULTS = {
    enabled = true,
    fov_mode = 1,            -- 1 = add offset to game FOV, 2 = absolute FOV, 3 = focal length
    focal_mm = 35.0,
    fov_offset = 0.0,
    fov_absolute = 70.0,
    offset_x = 0.0,          -- metres, camera-local: right
    offset_y = 0.0,          -- up
    offset_z = 0.0,          -- forward (negative = pull back)
    pitch = 0.0, yaw = 0.0, roll = 0.0, -- degrees, added to game rotation
    near_override = false, near_clip = 0.1,
    far_override = false, far_clip = 2000.0,
    game_speed = 1.0,
    freecam_freeze = false,  -- pause game while free camera is on
    free_speed = 5.0,        -- m/s
    free_turn = 90.0,        -- deg/s
    free_fast = 4.0,
    mouse_look = true,       -- free camera follows the mouse (paused while the REFramework menu is open)
    mouse_sens = 0.1,        -- degrees per mouse unit
    mouse_invert_y = false,
    restore_after_render = true, -- undo our changes after each frame so the game's camera logic never sees them
    apply_entry = 1,         -- index into ENTRIES below
    fx_dof = true, fx_motion_blur = true, fx_lens_flare = true, fx_lens_distortion = true, fx_fog = true,
    hide_hud = false,        -- F8
    freecam_hide_hud = true, -- hide HUD automatically while free camera is on
    char_radius = 30.0,      -- metres around the game camera scanned for characters
    presets = {},            -- saved camera parameters: { ["1"] = { focal_mm = 50, ..., fx_params = {...} } }, string keys keep it a JSON object
    fx_params = {},          -- render parameter overrides: { ["via.render.X"] = { Prop = value } }
    guide = 1,               -- index into M.GUIDES
    frame = 1,               -- index into M.FRAMES
}

-- Camera components probed for the parameter editor (missing types are skipped).
local PARAM_TYPES = {
    "via.render.DepthOfField", "via.render.ToneMapping", "via.render.ColorCorrect", "via.render.Bloom",
    "via.render.MotionBlur", "via.render.FakeLensflare", "via.render.PolynomialLens", "via.render.Fog",
    "via.render.FilmGrain", "via.render.ChromaticAberration", "via.render.LensDistortion",
}

-- Post effects living on MainCamera; unchecked = disabled while the mod is active.
local EFFECTS = {
    { key = "fx_dof", type = "via.render.DepthOfField", label = "Depth of field" },
    { key = "fx_motion_blur", type = "via.render.MotionBlur", label = "Motion blur" },
    { key = "fx_lens_flare", type = "via.render.FakeLensflare", label = "Lens flare" },
    { key = "fx_lens_distortion", type = "via.render.PolynomialLens", label = "Lens distortion" },
    { key = "fx_fog", type = "via.render.Fog", label = "Fog" },
}

---------------------------------------------------------------- math (pure, testable)
local M = {}
function M.qmul(a, b)
    return {
        w = a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        x = a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y = a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z = a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    }
end
function M.qaxis(ax, ay, az, deg)
    local h = math.rad(deg) * 0.5
    local s = math.sin(h)
    return { w = math.cos(h), x = ax * s, y = ay * s, z = az * s }
end
function M.qrot(q, v) -- rotate vector v by unit quaternion q
    local tx = 2 * (q.y * v.z - q.z * v.y)
    local ty = 2 * (q.z * v.x - q.x * v.z)
    local tz = 2 * (q.x * v.y - q.y * v.x)
    return {
        x = v.x + q.w * tx + (q.y * tz - q.z * ty),
        y = v.y + q.w * ty + (q.z * tx - q.x * tz),
        z = v.z + q.w * tz + (q.x * ty - q.y * tx),
    }
end
-- RE Engine: Y up, camera looks down -Z, +X right.
function M.qeuler(yaw, pitch, roll)
    return M.qmul(M.qmul(M.qaxis(0, 1, 0, yaw), M.qaxis(1, 0, 0, pitch)), M.qaxis(0, 0, 1, roll))
end
function M.yaw_pitch(q)
    local f = M.qrot(q, { x = 0, y = 0, z = -1 })
    return math.deg(math.atan(-f.x, -f.z)), math.deg(math.asin(math.max(-1, math.min(1, f.y))))
end
function M.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
-- Final FOV from game FOV and settings.
-- shortcut: assumes via.Camera FOV is vertical and a full-frame sensor (24 mm tall); check against the self-test if focal lengths look off.
function M.focal_to_fov(mm) return math.deg(2 * math.atan(12 / mm)) end
function M.fov_to_focal(fov) return 12 / math.tan(math.rad(fov) / 2) end
function M.fov(game_fov, cfg)
    local v = (cfg.fov_mode == 2 and cfg.fov_absolute) or (cfg.fov_mode == 3 and M.focal_to_fov(cfg.focal_mm))
        or game_fov + cfg.fov_offset
    return M.clamp(v, 1.0, 170.0)
end
-- Photo overlay: composition guides, aspect masks, panel value stepping.
M.GUIDES = { "Off", "Thirds", "Golden ratio", "Diagonals", "Center", "Grid 4x4" }
M.FRAMES = { { "Off" }, { "2.39:1", 2.39 }, { "1.85:1", 1.85 }, { "16:9", 16 / 9 }, { "4:3", 4 / 3 }, { "1:1", 1 }, { "4:5", 0.8 }, { "9:16", 9 / 16 } }
-- Picture area x, y, w, h inside a w x h screen for an aspect ratio (nil = whole screen).
function M.frame_rect(w, h, ratio)
    if not ratio then return 0, 0, w, h end
    if w / h > ratio then local fw = h * ratio; return (w - fw) / 2, 0, fw, h end
    local fh = w / ratio
    return 0, (h - fh) / 2, w, fh
end
-- Guide segments { x1, y1, x2, y2 } inside the picture area.
function M.guide_lines(kind, x, y, w, h)
    local name, out = M.GUIDES[kind], {}
    local g = (3 - math.sqrt(5)) / 2 -- 1 - 1/phi
    local cuts = (name == "Thirds" and { 1 / 3, 2 / 3 }) or (name == "Golden ratio" and { g, 1 - g })
        or (name == "Grid 4x4" and { 0.25, 0.5, 0.75 })
    if cuts then
        for _, t in ipairs(cuts) do
            out[#out + 1] = { x + w * t, y, x + w * t, y + h }
            out[#out + 1] = { x, y + h * t, x + w, y + h * t }
        end
    elseif name == "Diagonals" then
        out = { { x, y, x + w, y + h }, { x + w, y, x, y + h } }
    elseif name == "Center" then
        local cx, cy, r = x + w / 2, y + h / 2, math.min(w, h) * 0.05
        out = { { cx - r, cy, cx + r, cy }, { cx, cy - r, cx, cy + r } }
    end
    return out
end
-- New value of a panel item after `ticks` wheel notches (fractional with the fine modifier).
-- item.kind: "mul" (v * step^ticks), "add" (v + step*ticks), "enum" (1..n, wraps), "bool".
function M.step_value(it, v, ticks)
    if it.kind == "bool" then return not v end
    if it.kind == "enum" then return (v - 1 + (ticks > 0 and 1 or -1)) % it.n + 1 end
    v = M.clamp(v, it.lo, it.hi) -- a mul step can't leave 0
    return M.clamp(it.kind == "mul" and v * it.step ^ ticks or v + it.step * ticks, it.lo, it.hi)
end
-- 0..1 position of a value on its range for the dial (log scale for multiplicative items).
function M.dial_pos(it, v)
    local p = it.kind == "mul" and math.log(math.max(v, 1e-9) / it.lo) / math.log(it.hi / it.lo) or (v - it.lo) / (it.hi - it.lo)
    return M.clamp(p, 0, 1)
end
-- Wheel delta to whole notches: 120 per notch on Windows, but accept 1-per-notch devices too.
function M.wheel_ticks(wd)
    if not wd or wd == 0 then return 0 end
    local n = math.abs(wd) >= 60 and math.floor(math.abs(wd) / 120 + 0.5) or 1
    return wd > 0 and n or -n
end

-- Config tables come from a user-editable file: keep only well-formed entries.
-- Camera parameters a preset stores (plus fx_params: aperture, focus, exposure and the other render overrides).
local PRESET_KEYS = { "fov_mode", "focal_mm", "fov_offset", "fov_absolute", "offset_x", "offset_y", "offset_z", "pitch", "yaw", "roll",
    "near_override", "near_clip", "far_override", "far_clip", "fx_dof", "fx_motion_blur", "fx_lens_flare", "fx_lens_distortion", "fx_fog" }
function M.sanitize_presets(t)
    local out = {}
    if type(t) ~= "table" then return out end
    for i = 1, MAX_PRESETS do
        local p = t[tostring(i)]
        if type(p) == "table" then
            local c = { fx_params = M.sanitize_params(p.fx_params) }
            for _, k in ipairs(PRESET_KEYS) do
                local v = p[k]
                if type(v) == type(DEFAULTS[k]) and v == v then c[k] = v end -- v == v rejects NaN
            end
            out[tostring(i)] = c
        end
    end
    return out
end
-- One-line description of a preset for the slot list: "85mm f/2.0 3.50m EV+0.3".
function M.preset_summary(p)
    if not p then return "-" end
    local fx, out = p.fx_params or {}, {}
    if p.fov_mode == 3 then out[1] = string.format("%.0fmm", p.focal_mm)
    elseif p.fov_mode == 2 then out[1] = string.format("%.0fmm", M.fov_to_focal(p.fov_absolute))
    else out[1] = (p.fov_offset or 0) == 0 and "game FOV" or string.format("FOV%+.0f", p.fov_offset) end
    local dof, tone = fx["via.render.DepthOfField"] or {}, fx["via.render.ToneMapping"] or {}
    if dof.FNumber then out[#out + 1] = string.format("f/%.1f", dof.FNumber) end
    if dof.FocusDistance then out[#out + 1] = string.format("%.2fm", dof.FocusDistance) end
    if tone.EV then out[#out + 1] = string.format("EV%+.1f", tone.EV) end
    if (p.roll or 0) ~= 0 then out[#out + 1] = string.format("roll%+.0f", p.roll) end
    return table.concat(out, " ")
end
function M.sanitize_params(t)
    local out = {}
    if type(t) ~= "table" then return out end
    for tname, props in pairs(t) do
        if type(tname) == "string" and tname:match("^via%.render%.") and type(props) == "table" then
            local p = {}
            for k, v in pairs(props) do
                local tv = type(v)
                if type(k) == "string" and ((tv == "number" and v == v) or tv == "boolean") then p[k] = v end
            end
            if next(p) then out[tname] = p end
        end
    end
    return out
end
-- Editable properties of a type: getter "get_X" (no params, float/bool) with a matching "set_X".
-- methods: list of { name, nparams, ret }; has_setter(name) -> bool.
local PROP_KINDS = { ["System.Single"] = "float", ["System.Boolean"] = "bool" }
function M.prop_list(methods, has_setter)
    local out = {}
    for _, m in ipairs(methods) do
        local prop = m.name:match("^get_(.+)$")
        local kind = PROP_KINDS[m.ret]
        if prop and kind and m.nparams == 0 and prop ~= "Enabled" and has_setter("set_" .. prop) then
            out[#out + 1] = { name = prop, kind = kind }
        end
    end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end
-- First entry (list sorted by distance) in front of the view and not inside the camera.
function M.pick_nearest(list)
    for i, e in ipairs(list) do
        if e.ahead and e.dist > 0.3 then return i end
    end
    return nil
end

---------------------------------------------------------------- config
local cfg = {}
local function reset_cfg()
    for k, v in pairs(DEFAULTS) do cfg[k] = v end
    cfg.presets, cfg.fx_params = {}, {} -- fresh tables, never alias DEFAULTS
end
reset_cfg()
do
    local loaded = json.load_file(CFG_FILE)
    if type(loaded) == "table" then
        for k, v in pairs(loaded) do
            if DEFAULTS[k] ~= nil and type(v) == type(DEFAULTS[k]) then cfg[k] = v end
        end
    end
    cfg.presets = M.sanitize_presets(cfg.presets)
    cfg.fx_params = M.sanitize_params(cfg.fx_params)
end
local dirty, last_save = false, 0
local function save_cfg() json.dump_file(CFG_FILE, cfg); dirty = false; last_save = os.clock() end

---------------------------------------------------------------- game access
local state = {
    status = "waiting for camera",
    freecam = false,
    free = nil,          -- {x,y,z,yaw,pitch,roll}
    saved = nil,         -- values to restore after render
    last_time = nil,
    applied_speed = nil,
    paused = false,      -- F10
    frames = 0, restores = 0, errors = 0, last_error = nil,
}

local function to_q(r) return { w = r.w, x = r.x, y = r.y, z = r.z } end
local function get_camera()
    local cam = sdk.get_primary_camera()
    if not cam then return nil end
    local go = cam:call("get_GameObject")
    local tr = go and go:call("get_Transform")
    if not tr then return nil end
    return cam, tr, go
end

local function disable_effects(go, out)
    for _, e in ipairs(EFFECTS) do
        if not cfg[e.key] then
            e.typeof = e.typeof or sdk.typeof(e.type)
            local comp = e.typeof and go:call("getComponent(System.Type)", e.typeof)
            if comp and comp:call("get_Enabled") then
                comp:call("set_Enabled", false)
                out[#out + 1] = comp
            end
        end
    end
end

-- Render parameter editor: reflected float/bool properties of camera components.
local ptypes = {} -- type name -> { td, rt, props = { {name, kind, get, set} } } or false when missing
local function param_type(tname)
    if ptypes[tname] == nil then
        local td = sdk.find_type_definition(tname)
        local rt = td and sdk.typeof(tname)
        if not rt then ptypes[tname] = false; return false end
        local methods = {}
        for _, m in ipairs(td:get_methods()) do
            local ret = m:get_return_type()
            methods[#methods + 1] = { name = m:get_name(), nparams = m:get_num_params(), ret = ret and ret:get_full_name() or "" }
        end
        local props = M.prop_list(methods, function(n) return td:get_method(n) ~= nil end)
        for _, p in ipairs(props) do p.get, p.set = td:get_method("get_" .. p.name), td:get_method("set_" .. p.name) end
        ptypes[tname] = { td = td, rt = rt, props = props, by_name = {} }
        for _, p in ipairs(props) do ptypes[tname].by_name[p.name] = p end
    end
    return ptypes[tname]
end
local function param_comp(go, tname)
    local t = param_type(tname)
    return t and go:call("getComponent(System.Type)", t.rt), t
end
-- The game re-applies render settings every frame, so overrides are set before rendering and undone after.
local function apply_params(go, out)
    for tname, props in pairs(cfg.fx_params) do
        local comp, t = param_comp(go, tname)
        if comp then
            for name, v in pairs(props) do
                local p = t.by_name[name]
                if p then
                    out[#out + 1] = { comp = comp, set = p.set, old = p.get:call(comp) }
                    p.set:call(comp, v)
                    state.param_check = tname .. "." .. name .. " want " .. tostring(v) .. " got " .. tostring(p.get:call(comp))
                end
            end
        end
    end
end

-- Character hiding: roots of everything with a via.motion.Motion (animated) near the game camera.
local chars = { list = {}, hidden = {} } -- hidden: root address -> { name, meshes, off = {index -> original value} }
local scene_td, motion_t, render_ts
-- How each renderable is hidden. Strand hair ignores Enabled (checked in game), but Opacity 0 hides it.
local HIDERS = {
    { type = "via.render.Mesh", get = "get_Enabled", set = "set_Enabled", off = false },
    { type = "via.render.Strands", get = "get_Opacity", set = "set_Opacity", off = 0.0 },
}
local function get_scene()
    scene_td = scene_td or sdk.find_type_definition("via.SceneManager")
    local sm = sdk.get_native_singleton("via.SceneManager")
    return sm and scene_td and sdk.call_native_func(sm, scene_td, "get_CurrentScene")
end
local function root_of(tr)
    local p = tr:call("get_Parent")
    while p do tr = p; p = tr:call("get_Parent") end
    return tr
end
local function collect_meshes(tr, out, budget)
    if not render_ts then
        render_ts = {}
        for _, h in ipairs(HIDERS) do
            local td = sdk.find_type_definition(h.type)
            if td and td:get_method(h.set) then render_ts[#render_ts + 1] = { t = sdk.typeof(h.type), h = h } end
        end
    end
    local stack = { tr }
    while #stack > 0 and budget > 0 do -- shortcut: 4096-node cap so a huge root can't stall a frame
        local t = table.remove(stack)
        budget = budget - 1
        local go = t:call("get_GameObject")
        for _, rt in ipairs(render_ts) do
            local m = go:call("getComponent(System.Type)", rt.t)
            if m then out[#out + 1] = { c = m, h = rt.h } end
        end
        local c = t:call("get_Child")
        while c do stack[#stack + 1] = c; c = c:call("get_Next") end
    end
    return out
end
local function game_view()
    -- shortcut: reads the live camera; with "restore after render" off this is the modded view, not the game's.
    local cam, tr = get_camera()
    if not cam then return nil end
    local p = tr:call("get_Position")
    return { x = p.x, y = p.y, z = p.z, fwd = M.qrot(to_q(tr:call("get_Rotation")), { x = 0, y = 0, z = -1 }) }
end
local function scan_characters()
    local view, scene = game_view(), get_scene()
    if not (view and scene) then chars.list = {}; return 0 end
    motion_t = motion_t or sdk.typeof("via.motion.Motion")
    local arr = motion_t and scene:call("findComponents(System.Type)", motion_t)
    local seen, list = {}, {}
    local _, cam_tr = get_camera()
    if cam_tr then seen[root_of(cam_tr):get_address()] = true end -- the camera rig itself (CameraBlender) is animated too
    for _, m in ipairs(arr and arr:get_elements() or {}) do
        local go = m:call("get_GameObject")
        local tr = go and root_of(go:call("get_Transform"))
        local key = tr and tr:get_address()
        if key and not seen[key] then
            seen[key] = true
            local p = tr:call("get_Position")
            local d = { x = p.x - view.x, y = p.y - view.y, z = p.z - view.z }
            local dist = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            local meshes = dist <= cfg.char_radius and collect_meshes(tr, {}, 4096)
            if meshes and #meshes > 0 then -- skip invisible rigs (e.g. CameraBlender)
                -- 1 m slack: a third-person camera sits over the player, whose root (feet) was 0.5 m behind the view plane in game.
                local fd = d.x * view.fwd.x + d.y * view.fwd.y + d.z * view.fwd.z
                list[#list + 1] = { key = key, tr = tr, name = tr:call("get_GameObject"):call("get_Name") or "?", dist = dist,
                    meshes = meshes, fd = fd, ahead = fd > -1.0 }
            end
        end
    end
    -- Forget hidden objects that left the scene (area change, return to title): calls on them still succeed, so
    -- enforce_hidden can't notice, and a stale entry would make F9 "show all" instead of hiding.
    if arr then for k in pairs(chars.hidden) do if not seen[k] then chars.hidden[k] = nil end end end
    table.sort(list, function(a, b) return a.dist < b.dist end)
    chars.list = list
    return #list
end
local function hide_char(e)
    if chars.hidden[e.key] then return end
    chars.hidden[e.key] = { name = e.name, meshes = e.meshes, off = {} }
end
local function show_char(key)
    local h = chars.hidden[key]
    chars.hidden[key] = nil
    if not h then return end
    pcall(function() for i, v in pairs(h.off) do local m = h.meshes[i]; m.c:call(m.h.set, v) end end)
end
local function show_all() for k in pairs(chars.hidden) do show_char(k) end end
-- Re-applied every frame: the game may switch meshes back on (LOD, equipment changes).
local function enforce_hidden()
    for k, h in pairs(chars.hidden) do
        local ok = pcall(function()
            for i, m in ipairs(h.meshes) do
                local v = m.c:call(m.h.get)
                if v ~= m.h.off then h.off[i] = v; m.c:call(m.h.set, m.h.off) end
            end
        end)
        if not ok then chars.hidden[k] = nil end -- object destroyed (area change): forget it
    end
end

local app_td, app_obj
local function app_call(name, ...)
    app_td = app_td or sdk.find_type_definition("via.Application")
    app_obj = app_obj or sdk.get_native_singleton("via.Application")
    if not (app_td and app_obj) then return nil end
    return sdk.call_native_func(app_obj, app_td, name, ...)
end
-- GlobalSpeed alone leaves some motion running (characters creep, GPU cloth such as cables keeps swaying):
-- a full freeze also stops the scene's time scale and the GPU cloth controllers.
-- Native physics with a freeze/pause flag: GPU cloth, chains (cables, straps, hair cards), GPU strand hair (Diana).
local FREEZE_FLAGS = { { "via.dynamics.GpuCloth", "Freeze", true }, { "via.motion.Chain", "FreezePose", true },
    { "via.dynamics.GpuStrandsDynamics", "PauseSimulation", true } }
-- Game controllers that drive a simulation time scale of their own (Diana's hair has a dedicated one).
local TIME_CTRLS = { "app.GpuClothController", "app.Ch05000StrandsController" }
local frozen -- { scene, ctrls = {comp}, flags = {{comp, prop, val, was}}, ts } while applied
local function components(sc, tname)
    local t = sdk.find_type_definition(tname) and sdk.typeof(tname)
    local arr = t and sc:call("findComponents(System.Type)", t)
    return arr and arr:get_elements() or {}
end
local function apply_freeze(on)
    if on and not frozen then
        local sc = get_scene()
        if not sc then return end
        local ok, ts = pcall(sc.call, sc, "get_TimeScale")
        frozen = { scene = sc, ctrls = {}, flags = {}, ts = ok and tonumber(ts) or 1.0 }
        for _, tname in ipairs(TIME_CTRLS) do
            for _, c in ipairs(components(sc, tname)) do frozen.ctrls[#frozen.ctrls + 1] = c end
        end
        for _, f in ipairs(FREEZE_FLAGS) do
            for _, c in ipairs(components(sc, f[1])) do
                local got, was = pcall(c.call, c, "get_" .. f[2])
                if got and was ~= nil then frozen.flags[#frozen.flags + 1] = { c, f[2], f[3], was } end
            end
        end
    end
    if on and frozen then
        -- Every frame: the controllers re-apply their own time scale / flags in lateUpdate.
        pcall(frozen.scene.call, frozen.scene, "set_TimeScale", 0.001) -- not 0, same divide-by-zero risk as GlobalSpeed
        for _, c in ipairs(frozen.ctrls) do pcall(c.call, c, "setTimeScale", 0.0) end
        for _, e in ipairs(frozen.flags) do pcall(e[1].call, e[1], "set_" .. e[2], e[3]) end
    elseif not on and frozen then
        pcall(frozen.scene.call, frozen.scene, "set_TimeScale", frozen.ts)
        for _, c in ipairs(frozen.ctrls) do pcall(c.call, c, "setTimeScale", 1.0) end
        for _, e in ipairs(frozen.flags) do pcall(e[1].call, e[1], "set_" .. e[2], e[4]) end
        frozen = nil
    end
end
local function update_game_speed()
    local want = cfg.game_speed
    if state.paused or (state.freecam and cfg.freecam_freeze) then want = 0.0 end
    apply_freeze(want == 0.0)
    want = math.max(want, 0.001) -- GlobalSpeed 0 makes game scripts throw DivideByZeroException
    if want ~= state.applied_speed then
        local ok, err = pcall(app_call, "set_GlobalSpeed", want)
        if ok then state.applied_speed = want else state.last_error = tostring(err) end
    end
end

local function key(vk) return reframework:is_key_down(vk) end
-- Per-frame mouse movement from the engine's HID layer (still reported while the game hides the cursor).
local mouse_td
local function mouse_device()
    mouse_td = mouse_td or sdk.find_type_definition("via.hid.Mouse")
    local m = sdk.get_native_singleton("via.hid.Mouse")
    return m and mouse_td and sdk.call_native_func(m, mouse_td, "get_Device")
end
-- x, y of a vector-like engine value (Vector2f, or a ValueType such as via.Point), nil if unreadable.
local function xy(v)
    for _, f in ipairs({ function() return v.x, v.y end, function() return v:get_field("x"), v:get_field("y") end }) do
        local ok, x, y = pcall(f)
        if ok and tonumber(x) then return tonumber(x), tonumber(y) or 0 end
    end
end
local function mouse_delta()
    local dev = mouse_device()
    local d = dev and dev:call("get_DeltaPosition")
    if not d then return 0, 0 end
    local x, y = xy(d)
    return x or 0, y or 0
end
-- What the mouse API looks like in this game, for the self-test report.
local function mouse_report()
    local dev = mouse_device()
    if not dev then return "no via.hid.Mouse device (td " .. tostring(mouse_td ~= nil) .. ")" end
    local td, names = dev:get_type_definition(), {}
    local out = { "device " .. td:get_full_name() }
    while td do
        for _, m in ipairs(td:get_methods()) do
            local n = m:get_name()
            if n:find("Delta") or n:find("Pos") or n:find("Wheel") then
                local r = m:get_return_type()
                names[#names + 1] = td:get_name() .. "." .. n .. ":" .. (r and r:get_full_name() or "?")
            end
        end
        td = td:get_parent_type()
    end
    out[#out + 1] = table.concat(names, " ")
    local ok, d = pcall(function() return dev:call("get_DeltaPosition") end)
    out[#out + 1] = "get_DeltaPosition -> " .. (ok and (type(d) .. " " .. tostring(d)) or ("error " .. tostring(d)))
    if ok and d then out[#out + 1] = "xy " .. tostring(xy(d)) end
    out[#out + 1] = "wheel " .. tostring(dev:call("get_WheelDelta"))
    return table.concat(out, " | ")
end

local function update_free(dt, base_pos, base_rot)
    local f = state.free
    if not f then
        local yaw, pitch = M.yaw_pitch(to_q(base_rot))
        f = { x = base_pos.x, y = base_pos.y, z = base_pos.z, yaw = yaw, pitch = pitch, roll = 0.0 }
        state.free = f
    end
    local speed = cfg.free_speed * dt
    if key(VK.SHIFT) then speed = speed * cfg.free_fast end
    if key(VK.CTRL) then speed = speed * 0.25 end
    local turn = cfg.free_turn * dt
    if key(VK.LEFT) then f.yaw = f.yaw + turn end
    if key(VK.RIGHT) then f.yaw = f.yaw - turn end
    if key(VK.UP) then f.pitch = f.pitch + turn end
    if key(VK.DOWN) then f.pitch = f.pitch - turn end
    if key(VK.Z) then f.roll = f.roll + turn end
    if key(VK.C) then f.roll = f.roll - turn end
    if cfg.mouse_look and not reframework:is_drawing_ui() then
        local ok, mx, my = pcall(mouse_delta)
        if ok then
            f.yaw = f.yaw - mx * cfg.mouse_sens
            f.pitch = f.pitch + (cfg.mouse_invert_y and my or -my) * cfg.mouse_sens
        else
            cfg.mouse_look = false -- don't fail every frame; the error is shown in the menu
            state.last_error = "mouse look: " .. tostring(mx)
        end
    end
    f.pitch = M.clamp(f.pitch, -89.0, 89.0)
    local mv = { x = 0, y = 0, z = 0 }
    if key(VK.I) then mv.z = mv.z - 1 end
    if key(VK.K) then mv.z = mv.z + 1 end
    if key(VK.J) then mv.x = mv.x - 1 end
    if key(VK.L) then mv.x = mv.x + 1 end
    if key(VK.O) then mv.y = mv.y + 1 end
    if key(VK.U) then mv.y = mv.y - 1 end
    local q = M.qeuler(f.yaw, f.pitch, f.roll)
    local w = M.qrot(q, mv)
    f.x, f.y, f.z = f.x + w.x * speed, f.y + w.y * speed, f.z + w.z * speed
    return { x = f.x, y = f.y, z = f.z }, q
end

local function restore()
    local s = state.saved
    state.saved = nil
    if not (s and cfg.restore_after_render) then return end
    s.tr:call("set_Position", s.pos)
    s.tr:call("set_Rotation", s.rot)
    s.cam:call("set_FOV", s.fov)
    s.cam:call("set_NearClipPlane", s.near)
    s.cam:call("set_FarClipPlane", s.far)
    for _, comp in ipairs(s.fx) do comp:call("set_Enabled", true) end
    for i = #s.params, 1, -1 do local p = s.params[i]; p.set:call(p.comp, p.old) end
    state.restores = state.restores + 1
end

local function apply()
    if state.saved then restore() end -- never save our own modified values as the "original"
    state.saved = nil
    if not (cfg.enabled or state.freecam) then state.status = "disabled"; return end
    local cam, tr, go = get_camera()
    if not cam then state.status = "no primary camera"; return end

    local now = os.clock()
    local dt = state.last_time and M.clamp(now - state.last_time, 0.0, 0.1) or 0.0
    state.last_time = now

    local pos, rot = tr:call("get_Position"), tr:call("get_Rotation")
    local fov, near, far = cam:call("get_FOV"), cam:call("get_NearClipPlane"), cam:call("get_FarClipPlane")
    state.saved = { cam = cam, tr = tr, pos = pos, rot = rot, fov = fov, near = near, far = far, go = go, fx = {}, params = {} }

    local new_pos, new_q
    if state.freecam then
        new_pos, new_q = update_free(dt, pos, rot)
    else
        local q = to_q(rot)
        local off = M.qrot(q, { x = cfg.offset_x, y = cfg.offset_y, z = -cfg.offset_z })
        new_pos = { x = pos.x + off.x, y = pos.y + off.y, z = pos.z + off.z }
        new_q = M.qmul(q, M.qeuler(cfg.yaw, cfg.pitch, cfg.roll))
    end
    tr:call("set_Position", Vector3f.new(new_pos.x, new_pos.y, new_pos.z))
    tr:call("set_Rotation", Quaternion.new(new_q.w, new_q.x, new_q.y, new_q.z))
    cam:call("set_FOV", M.fov(fov, cfg))
    state.game_fov = fov
    if cfg.near_override then cam:call("set_NearClipPlane", cfg.near_clip) end
    if cfg.far_override then cam:call("set_FarClipPlane", cfg.far_clip) end
    state.frames = state.frames + 1
    state.status = string.format("active  game FOV %.1f -> %.1f", fov, M.fov(fov, cfg))
end

local function guarded(fn)
    return function()
        local ok, err = pcall(fn)
        if not ok then
            state.errors = state.errors + 1
            state.last_error = tostring(err)
            state.saved = nil
            if state.errors <= 5 then log.info("[" .. MOD .. "] " .. state.last_error) end
        end
    end
end

-- Where in the frame to apply. Restore always happens after EndRendering (before next frame's game update).
-- The game writes MainCamera in app.CameraBlender.lateUpdate, so "hook" (right after it) is the default.
local ENTRIES = {
    { "hook", "app.CameraBlender", "lateUpdate" },
    { "pre", "PrepareRendering" }, { "pre", "LockScene" }, { "post", "UpdateConstraintsEnd" },
    { "post", "LateUpdateBehavior" }, { "pre", "BeginRendering" },
}
local ENTRY_LABELS = {}
local guarded_apply = guarded(apply)
for i, e in ipairs(ENTRIES) do
    ENTRY_LABELS[i] = e[1] .. " " .. e[2] .. (e[3] and ("." .. e[3]) or "")
    local fn = function() if cfg.apply_entry == i then guarded_apply() end end
    if e[1] == "hook" then
        local td = sdk.find_type_definition(e[2])
        local m = td and td:get_method(e[3])
        if m then
            sdk.hook(m, nil, function(retval) fn(); return retval end)
        else
            ENTRY_LABELS[i] = ENTRY_LABELS[i] .. " (missing)"
            log.info("[" .. MOD .. "] hook target not found: " .. e[2] .. "." .. e[3])
        end
    else
        local register = e[1] == "pre" and re.on_pre_application_entry or re.on_application_entry
        register(e[2], fn)
    end
end
-- The game re-applies render settings after lateUpdate, so effects are changed as late as possible.
re.on_pre_application_entry("BeginRendering", guarded(function()
    local s = state.saved
    if not s or s.fx_done then return end
    s.fx_done = true
    disable_effects(s.go, s.fx)
    apply_params(s.go, s.params)
    state.fx_disabled, state.params_applied = #s.fx, #s.params
end))
re.on_application_entry("EndRendering", guarded(restore))

-- HUD: skip drawing GUI elements. The callback must return a boolean (false = don't draw).
local function hud_hidden() return cfg.hide_hud or (state.freecam and cfg.freecam_hide_hud) end
local hud_supported = re.on_pre_gui_draw_element ~= nil
if hud_supported then
    -- GUIs left visible while the HUD is hidden: screen fades, system UI (ui0xxx: confirm dialogs, cursor)
    -- and menus (ui5000Gui is the pause menu). The gameplay HUD seen in game is ui2xxx.
    -- shortcut: names seen in game; add patterns here if another menu disappears.
    local HUD_KEEP = { "Fade", "^ui0", "^ui5" }
    re.on_pre_gui_draw_element(function(element, context)
        if not hud_hidden() then return true end
        local ok, name = pcall(function() return element:call("get_GameObject"):call("get_Name") end)
        if ok and name then
            for _, pat in ipairs(HUD_KEEP) do if name:find(pat) then return true end end
        end
        state.gui_blocked = (state.gui_blocked or 0) + 1
        return false
    end)
else
    log.info("[" .. MOD .. "] re.on_pre_gui_draw_element missing: update REFramework to hide the HUD")
end

-- Leave the game as we found it when scripts are reloaded.
re.on_script_reset(function()
    show_all()
    apply_freeze(false)
    if state.applied_speed and state.applied_speed ~= 1.0 then pcall(app_call, "set_GlobalSpeed", 1.0) end
end)

---------------------------------------------------------------- self-test (in-game API checks)
local function near_eq(a, b, eps) return math.abs(a - b) <= (eps or 1e-3) end

local function self_test(request)
    local r = { id = request and request.id or 0, time = os.time(), checks = {}, pass = true }
    local function check(name, ok, detail)
        r.checks[#r.checks + 1] = { name = name, ok = ok and true or false, detail = detail }
        if not ok then r.pass = false end
    end
    local q = M.qeuler(30, -20, 10)
    local y, p = M.yaw_pitch(q)
    check("math.yaw_pitch", near_eq(y, 30) and near_eq(p, -20), string.format("%.3f %.3f", y, p))

    local cam, tr = get_camera()
    check("camera.found", cam ~= nil, cam and cam:get_type_definition():get_full_name() or "nil")
    if cam then
        local ok, err = pcall(function()
            local fov = cam:call("get_FOV")
            cam:call("set_FOV", fov + 10)
            local back = cam:call("get_FOV")
            cam:call("set_FOV", fov)
            check("camera.fov_rw", near_eq(back, fov + 10), string.format("%.2f -> %.2f", fov, back))

            local pos = tr:call("get_Position")
            tr:call("set_Position", Vector3f.new(pos.x, pos.y + 1, pos.z))
            local p2 = tr:call("get_Position")
            tr:call("set_Position", pos)
            check("transform.pos_rw", near_eq(p2.y, pos.y + 1), string.format("y %.3f -> %.3f", pos.y, p2.y))

            local rot = tr:call("get_Rotation")
            local nq = M.qmul(to_q(rot), M.qaxis(0, 1, 0, 10))
            tr:call("set_Rotation", Quaternion.new(nq.w, nq.x, nq.y, nq.z))
            local r2 = tr:call("get_Rotation")
            tr:call("set_Rotation", rot)
            local dot = math.abs(nq.w * r2.w + nq.x * r2.x + nq.y * r2.y + nq.z * r2.z)
            check("transform.rot_rw", near_eq(dot, 1, 1e-3), string.format("dot %.5f", dot))

            local n, f = cam:call("get_NearClipPlane"), cam:call("get_FarClipPlane")
            check("camera.clip_read", n and f and f > n, string.format("near %.3f far %.1f", n or -1, f or -1))
            local found = {}
            for _, e in ipairs(EFFECTS) do
                local comp = cam:call("get_GameObject"):call("getComponent(System.Type)", sdk.typeof(e.type))
                found[#found + 1] = e.type .. "=" .. (comp and tostring(comp:call("get_Enabled")) or "missing")
            end
            check("effects.found", true, table.concat(found, " "))
            local params = {}
            for _, tname in ipairs(PARAM_TYPES) do
                local comp, t = param_comp(cam:call("get_GameObject"), tname)
                if comp then
                    params[#params + 1] = tname .. "=" .. #t.props
                    r.param_props = r.param_props or {}
                    local names = {}
                    for i, p in ipairs(t.props) do names[i] = p.name end
                    r.param_props[tname] = table.concat(names, " ")
                end
            end
            check("params.found", #params > 0, table.concat(params, " "))
            local cy, cp = M.yaw_pitch(to_q(rot))
            r.camera = { fov = fov, pos = { pos.x, pos.y, pos.z }, yaw = cy, pitch = cp, near = n, far = f }
        end)
        check("camera.no_errors", ok, ok and "" or tostring(err))
    end
    local ok, spd = pcall(app_call, "get_GlobalSpeed")
    check("app.global_speed", ok and type(spd) == "number", tostring(spd))
    check("hud.callback", hud_supported, "re.on_pre_gui_draw_element")
    local mok, rep = pcall(mouse_report)
    check("mouse.api", mok, tostring(rep))
    local dok, ds = pcall(function() return imgui.get_display_size() end)
    check("overlay.api", draw ~= nil and draw.line ~= nil and dok and ds ~= nil, dok and ds and (tostring(ds.x) .. "x" .. tostring(ds.y)) or tostring(ds))
    local sok, n = pcall(scan_characters)
    local names = {}
    for i = 1, math.min(10, #chars.list) do
        local e = chars.list[i]
        names[i] = string.format("%s@%.1fm/%d/fd%.2f", e.name, e.dist, #e.meshes, e.fd)
    end
    check("chars.scan", sok, sok and (n .. ": " .. table.concat(names, " ")) or tostring(n))
    -- Optional round trip: hide the nearest object that has meshes, then show it again.
    if request and request.hide_test then
        local hok, detail = pcall(function()
            for _, e in ipairs(chars.list) do
                if not chars.hidden[e.key] then
                    hide_char(e); enforce_hidden()
                    local h, off = chars.hidden[e.key], 0
                    for _, m in ipairs(h.meshes) do if m.c:call(m.h.get) == m.h.off then off = off + 1 end end
                    local turned = 0
                    for _ in pairs(h.off) do turned = turned + 1 end
                    show_char(e.key)
                    local back = 0
                    for i, v in pairs(h.off) do if h.meshes[i].c:call(h.meshes[i].h.get) == v then back = back + 1 end end
                    assert(off == #h.meshes and back == turned, string.format("off %d/%d restored %d/%d", off, #h.meshes, back, turned))
                    return string.format("%s: %d meshes hidden and restored", e.name, #h.meshes)
                end
            end
            return "nothing in range"
        end)
        check("chars.hide_roundtrip", hok, tostring(detail))
    end
    r.runtime = { fx_disabled = state.fx_disabled, params_applied = state.params_applied, frames_applied = state.frames, restores = state.restores, errors = state.errors,
        last_error = state.last_error, status = state.status, freecam = state.freecam, hud_hidden = hud_hidden(),
        gui_blocked = state.gui_blocked or 0, mouse_max = state.mouse_max, param_check = state.param_check, hidden_count = (function()
            local n = 0; for _ in pairs(chars.hidden) do n = n + 1 end; return n end)() }
    json.dump_file(RESULT_FILE, r)
    log.info("[" .. MOD .. "] self-test " .. (r.pass and "PASS" or "FAIL"))
    return r
end

---------------------------------------------------------------- per-frame: hotkeys, requests, autosave
local prev_keys = {}
local function pressed(vk)
    local down = key(vk)
    local was = prev_keys[vk]
    prev_keys[vk] = down
    return down and not was
end
local reset_photo_params -- set once the photo panel exists
local function set_freecam(on)
    if not on and state.freecam and reset_photo_params then reset_photo_params() end -- before state.free goes: roll resets there
    if on ~= state.freecam then state.overlay = on and 1 or 0 end -- the viewfinder belongs to the free camera
    state.freecam = on
    state.free = nil
    state.preset_menu = false
end
local function toggle_nearest()
    scan_characters()
    if next(chars.hidden) then show_all(); return end
    local i = M.pick_nearest(chars.list)
    if i then hide_char(chars.list[i]) end
end

-- A request already on disk at load is a leftover from an earlier session: only requests written after this are run.
local frame_no, last_request_id, pending = 0, (json.load_file(REQUEST_FILE) or {}).id, nil
re.on_frame(function()
    frame_no = frame_no + 1
    if pressed(VK.F6) then cfg.enabled = not cfg.enabled; dirty = true end
    if pressed(VK.F7) then set_freecam(not state.freecam) end
    if pressed(VK.F8) then cfg.hide_hud = not cfg.hide_hud; dirty = true end
    if pressed(VK.F9) then guarded(toggle_nearest)() end
    if pressed(VK.F10) then state.paused = not state.paused end
    update_game_speed()
    enforce_hidden()
    local mok, mx, my = pcall(mouse_delta)
    if mok then
        state.mouse = { x = mx, y = my }
        local mm = state.mouse_max or { x = 0, y = 0 }
        state.mouse_max = { x = math.max(mm.x, math.abs(mx)), y = math.max(mm.y, math.abs(my)) }
    end

    -- External test hook: a request file can override settings, then a report is written a few frames later.
    if frame_no % 30 == 0 and not pending then
        local req = json.load_file(REQUEST_FILE)
        if type(req) == "table" and req.id and req.id ~= last_request_id then
            last_request_id = req.id
            if type(req.apply) == "table" then
                for k, v in pairs(req.apply) do if DEFAULTS[k] ~= nil then cfg[k] = v end end
                cfg.presets = M.sanitize_presets(cfg.presets)
                cfg.fx_params = M.sanitize_params(cfg.fx_params)
            end
            if req.freecam ~= nil then set_freecam(req.freecam) end
            if type(req.overlay) == "number" then state.overlay = req.overlay end
            pending = { req = req, at = frame_no + 60 }
        end
    end
    if pending and frame_no >= pending.at then self_test(pending.req); pending = nil end

    if dirty and os.clock() - last_save > 1.0 then save_cfg() end
end)
re.on_config_save(save_cfg)

---------------------------------------------------------------- UI
local function chk(label, k)
    local c, v = imgui.checkbox(label, cfg[k]); if c then cfg[k] = v; dirty = true end
end
local function sld(label, k, lo, hi, fmt)
    local c, v = imgui.slider_float(label, cfg[k], lo, hi, fmt or "%.2f"); if c then cfg[k] = v; dirty = true end
end
local function reset_btn(label, keys)
    if imgui.button(label) then for _, k in ipairs(keys) do cfg[k] = DEFAULTS[k] end; dirty = true end
end

local function set_override(tname, name, v)
    cfg.fx_params[tname] = cfg.fx_params[tname] or {}
    cfg.fx_params[tname][name] = v
    dirty = true
    return cfg.fx_params[tname]
end
-- Slider for one depth-of-field property: shows the game's value until moved, then overrides it.
local DOF = "via.render.DepthOfField"
local function dof_slider(prop, label, lo, hi, fmt)
    local cam = get_camera()
    if not cam then return end
    local comp, t = param_comp(cam:call("get_GameObject"), DOF)
    local p = comp and t.by_name[prop]
    if not p then imgui.text(label .. ": not available"); return end
    local ov = cfg.fx_params[DOF] and cfg.fx_params[DOF][prop]
    local cur = ov ~= nil and ov or tonumber(p.get:call(comp)) or lo
    local c, v = imgui.slider_float(label .. (ov ~= nil and " *" or "") .. "###lens" .. prop, cur, lo, hi, fmt)
    if c then set_override(DOF, prop, v) end
end

-- Shows the game's value until edited; an edited value is an override (marked *), applied while the mod is active.
local function draw_params()
    imgui.text("Overrides apply while the mod is enabled or the free camera is on.")
    local cam = get_camera()
    if not cam then imgui.text("No camera."); return end
    local go = cam:call("get_GameObject")
    for _, tname in ipairs(PARAM_TYPES) do
        local comp, t = param_comp(go, tname)
        if comp and #t.props > 0 then
            local ov = cfg.fx_params[tname]
            if imgui.tree_node(tname:sub(12) .. (ov and " *" or "") .. "###" .. tname) then -- ### keeps the ID stable
                for _, p in ipairs(t.props) do
                    local cur = ov and ov[p.name]
                    if cur == nil then cur = p.get:call(comp) end
                    local label = p.name .. ((ov and ov[p.name] ~= nil) and " *" or "") .. "###" .. tname .. p.name
                    local c, v
                    if p.kind == "bool" then c, v = imgui.checkbox(label, cur == true)
                    else
                        cur = tonumber(cur) or 0.0
                        c, v = imgui.drag_float(label, cur, math.max(math.abs(cur) * 0.01, 0.001), -1e6, 1e6, "%.4f")
                    end
                    if c then ov = set_override(tname, p.name, v) end
                end
                if ov and imgui.button("Reset " .. tname:sub(12)) then cfg.fx_params[tname] = nil; dirty = true end
                imgui.tree_pop()
            end
        end
    end
end

---------------------------------------------------------------- photo overlay (drawn in game, works with the menu closed)
local TONE = "via.render.ToneMapping"
-- Current value of a render parameter (our override, else the game's) and whether it is overridden.
local function param_value(tname, prop)
    local ov = cfg.fx_params[tname] and cfg.fx_params[tname][prop]
    if ov ~= nil then return ov, true end
    local cam = get_camera()
    if not cam then return nil, false end
    local comp, t = param_comp(cam:call("get_GameObject"), tname)
    local p = comp and t.by_name[prop]
    return p and tonumber(p.get:call(comp)) or nil, false
end
local function clear_override(tname, prop)
    local t = cfg.fx_params[tname]
    if not t then return end
    t[prop] = nil
    if not next(t) then cfg.fx_params[tname] = nil end
    dirty = true
end
local function param_item(label, tname, prop, kind, step, lo, hi, fmt)
    return { label = label, kind = kind, step = step, lo = lo, hi = hi, fmt = fmt,
        get = function() return param_value(tname, prop) end,
        set = function(v) set_override(tname, prop, v) end,
        reset = function() clear_override(tname, prop) end }
end
local function cfg_item(label, k, kind, step, lo, hi, fmt, names)
    return { label = label, kind = kind, step = step, lo = lo, hi = hi, fmt = fmt, names = names, n = names and #names,
        get = function() return cfg[k], cfg[k] ~= DEFAULTS[k] end,
        set = function(v) cfg[k] = v; dirty = true end,
        reset = function() cfg[k] = DEFAULTS[k]; dirty = true end }
end
local function frame_names() local t = {}; for i, f in ipairs(M.FRAMES) do t[i] = f[1] end; return t end
local function roll_target() return state.freecam and state.free or nil end -- free camera has its own roll
-- Camera presets. In the free camera the roll is the free camera's own (as in the viewfinder), not the game-camera offset.
local toast_msg, toast_until = nil, 0
local function toast(s) toast_msg, toast_until = s, os.clock() + 2; log.info("[" .. MOD .. "] " .. s) end
local function save_preset(i)
    local p = { fx_params = M.sanitize_params(cfg.fx_params) } -- sanitize doubles as a deep copy
    for _, k in ipairs(PRESET_KEYS) do p[k] = cfg[k] end
    local f = roll_target(); if f then p.roll = f.roll end
    cfg.presets[tostring(i)] = p
    dirty = true
    toast("Camera preset " .. i .. " saved")
end
local function load_preset(i)
    local p = cfg.presets[tostring(i)]
    if not p then toast("Camera preset " .. i .. " is empty"); return end
    local f = roll_target()
    for _, k in ipairs(PRESET_KEYS) do
        local v = p[k]
        if v == nil then v = DEFAULTS[k] end
        if k == "roll" and f then f.roll = v else cfg[k] = v end
    end
    cfg.fx_params = M.sanitize_params(p.fx_params)
    dirty = true
    toast("Camera preset " .. i .. " loaded" .. ((cfg.enabled or state.freecam) and "" or " (mod is off: F6 / F7)"))
end

local function clear_preset(i)
    if not cfg.presets[tostring(i)] then toast("Camera preset " .. i .. " is empty"); return end
    cfg.presets[tostring(i)] = nil
    dirty = true
    toast("Camera preset " .. i .. " cleared")
end
local function preset_count() local n = 0; for _ in pairs(cfg.presets) do n = n + 1 end; return n end
local PANEL = {
    { label = "Focal length", kind = "mul", step = 1.05, lo = 10, hi = 400, fmt = "%.0fmm",
        get = function()
            if cfg.fov_mode == 3 then return cfg.focal_mm, true end
            return state.game_fov and M.fov_to_focal(M.fov(state.game_fov, cfg)), cfg.fov_mode ~= 1 or cfg.fov_offset ~= 0
        end,
        set = function(v) cfg.fov_mode, cfg.focal_mm = 3, v; dirty = true end,
        reset = function() for _, k in ipairs({ "fov_mode", "fov_offset", "fov_absolute", "focal_mm" }) do cfg[k] = DEFAULTS[k] end; dirty = true end },
    param_item("Aperture", DOF, "FNumber", "mul", 2 ^ (1 / 6), 0.7, 32, "f/%.1f"), -- one step = 1/3 stop
    param_item("Focus distance", DOF, "FocusDistance", "mul", 1.05, 0.1, 1000, "%.2fm"),
    param_item("Exposure EV", TONE, "EV", "add", 0.1, -10, 10, "%+.1f"),
    { label = "Roll", kind = "add", step = 1, lo = -180, hi = 180, fmt = "%+.1f",
        get = function() local f = roll_target(); local r = f and f.roll or cfg.roll; return r, r ~= 0 end,
        set = function(v) local f = roll_target(); if f then f.roll = v else cfg.roll = v; dirty = true end end,
        reset = function() local f = roll_target(); if f then f.roll = 0 else cfg.roll = 0; dirty = true end end },
    cfg_item("Move speed", "free_speed", "mul", 1.1, 0.5, 50, "%.1fm/s"),
    cfg_item("Game speed", "game_speed", "add", 0.05, 0, 2, "x%.2f"),
    cfg_item("Guide", "guide", "enum", nil, nil, nil, nil, M.GUIDES),
    cfg_item("Frame", "frame", "enum", nil, nil, nil, nil, frame_names()),
    { label = "Pause", kind = "bool", get = function() return state.paused, state.paused end,
        set = function(v) state.paused = v end, reset = function() state.paused = false end },
    -- Enter opens the preset list (handle_panel_keys); the wheel and Backspace do nothing here
    { label = "Presets", kind = "menu", fmt = "%s", get = function() return preset_count() .. "/" .. MAX_PRESETS, false end },
}
-- Short names for the viewfinder; the first LENS_N items form the big readout row, the rest the settings row.
local SHORT, LENS_N = { "FOCAL", "APERTURE", "FOCUS", "EV", "ROLL", "MOVE", "TIME", "GUIDE", "FRAME", "PAUSE", "PRESET" }, 5
for i, it in ipairs(PANEL) do it.short = SHORT[i] or it.label:upper() end
state.overlay, state.sel = 0, 1 -- overlay: 0 off, 1 panel + guides, 2 guides only
state.preset_menu, state.preset_sel = false, 1 -- preset list open in the viewfinder, selected slot
-- Shot settings are per free-camera session: lens, exposure, roll, game speed and pause go back to the game's values on exit.
-- Move speed, guide and frame are preferences and stay.
local SESSION = { FOCAL = true, APERTURE = true, FOCUS = true, EV = true, ROLL = true, TIME = true, PAUSE = true }
reset_photo_params = function() for _, it in ipairs(PANEL) do if SESSION[it.short] then it.reset() end end end
-- While the panel reads the wheel and keys, the player's command checks (isDown*, isTrigger*, isRelease*) see nothing
-- pressed, so the wheel no longer switches weapons. Real-time input, so this also works while paused.
-- Only while the wheel turns: it adjusts the panel instead of switching weapons; other input (WASD...) passes.
local function input_blocked()
    if state.overlay ~= 1 or reframework:is_drawing_ui() then return false end
    local dev = mouse_device()
    return M.wheel_ticks(tonumber(dev and dev:call("get_WheelDelta"))) ~= 0
end
do
    local td = sdk.find_type_definition("app.PlayerCommandUpdater")
    for _, m in ipairs(td and td:get_methods() or {}) do
        if m:get_name():match("^is[DTR]") then
            sdk.hook(m, nil, function(retval) if input_blocked() then return sdk.to_ptr(0) end return retval end)
        end
    end
end

local function value_text(it, v)
    if v == nil then return "n/a" end
    if it.kind == "bool" then return v and "ON" or "OFF" end
    if it.kind == "enum" then return it.names[v] or "?" end
    return string.format(it.fmt, v)
end
local function handle_panel_keys()
    local enter = pressed(VK.ENTER)
    if state.preset_menu then
        if pressed(VK.NEXT) then state.preset_sel = state.preset_sel % MAX_PRESETS + 1 end
        if pressed(VK.PRIOR) then state.preset_sel = (state.preset_sel - 2) % MAX_PRESETS + 1 end
        if pressed(VK.F1) then save_preset(state.preset_sel) end
        if pressed(VK.F2) then load_preset(state.preset_sel) end
        if pressed(VK.F3) then clear_preset(state.preset_sel) end
        if enter then state.preset_menu = false end
        return
    end
    if pressed(VK.NEXT) then state.sel = state.sel % #PANEL + 1 end
    if pressed(VK.PRIOR) then state.sel = (state.sel - 2) % #PANEL + 1 end
    local dev = mouse_device()
    local ticks = M.wheel_ticks(tonumber(dev and dev:call("get_WheelDelta")))
    if pressed(VK.PLUS) then ticks = ticks + 1 end
    if pressed(VK.MINUS) then ticks = ticks - 1 end
    local it = PANEL[state.sel]
    if it.kind == "menu" then state.preset_menu = enter; return end
    if pressed(VK.BACK) then it.reset(); return end
    if ticks == 0 then return end
    local v = it.get()
    if v == nil then return end -- e.g. depth of field off in the game's settings
    if key(VK.SHIFT) then ticks = ticks * 5 elseif key(VK.CTRL) then ticks = ticks * 0.2 end
    it.set(M.step_value(it, v, ticks))
end

local WHITE, DIM, GUIDE_C, BLACK, SHADOW, ACCENT, GREEN, RED = -- ABGR
    0xFFFFFFFF, 0xA0FFFFFF, 0x90FFFFFF, 0xFF000000, 0xB0000000, 0xFF2EB8FF, 0xFF7CE07C, 0xFF5A5AFF
local fonts -- { big, small }; nil until loaded, false entries when load_font is unavailable
local function text(str, x, y, col, font)
    if font then imgui.push_font(font) end
    draw.text(str, x + 2, y + 2, SHADOW) -- no background box: a drop shadow keeps text readable on bright scenes
    draw.text(str, x, y, col)
    if font then imgui.pop_font() end
end
local function text_w(str, font)
    if font then imgui.push_font(font) end
    local tw = imgui.calc_text_size(str).x
    if font then imgui.pop_font() end
    return tw
end
local rect = function(...) draw.filled_rect(...) end
-- Viewfinder corner brackets of arm length `arm` and thickness `t`.
local function brackets(x, y, w, h, arm, t, col)
    for _, c in ipairs({ { x, y, 1, 1 }, { x + w, y, -1, 1 }, { x, y + h, 1, -1 }, { x + w, y + h, -1, -1 } }) do
        local cx, cy, sx, sy = c[1], c[2], c[3], c[4]
        rect(sx > 0 and cx or cx - arm, sy > 0 and cy or cy - t, arm, t, col)
        rect(sx > 0 and cx or cx - t, sy > 0 and cy or cy - arm, t, arm, col)
    end
end
-- Draws `items` ({ str, col, font }) left to right from x, returns the end x.
local function run(items, x, y, gap)
    for _, it in ipairs(items) do text(it[1], x, y, it[2], it[3]); x = x + text_w(it[1], it[3]) + gap end
    return x
end

local function draw_viewfinder(x, y, fw, fh, h)
    -- The default ImGui font is ~13 px: load fonts sized for the screen (18 / 13 px at 1080p). nil path = default font.
    local S = math.floor(18 * h / 1080 + 0.5)
    if fonts == nil then fonts = { imgui.load_font(nil, S) or false, imgui.load_font(nil, math.floor(S * 0.72 + 0.5)) or false } end
    local big, small = fonts[1] or nil, fonts[2] or nil
    local sh = S * 0.72 -- small text height
    local m = math.min(fw, fh)
    local t = math.max(2, math.floor(h / 540)) -- stroke width
    local inset, pad = m * 0.03, S * 0.6
    brackets(x + inset, y + inset, fw - inset * 2, fh - inset * 2, m * 0.05, t, DIM)

    -- top bar: record dot + mode + status tags on the left, key hint on the right
    local ty, lx = y + inset + pad, x + inset + pad
    rect(lx, ty + sh * 0.2, sh * 0.6, sh * 0.6, RED)
    local tags = { { "PHOTO MODE", WHITE, small }, { state.freecam and "FREE CAM" or "GAME CAM", DIM, small } }
    if state.paused then tags[#tags + 1] = { "PAUSED", ACCENT, small } end
    if M.FRAMES[cfg.frame] and M.FRAMES[cfg.frame][2] then tags[#tags + 1] = { M.FRAMES[cfg.frame][1], DIM, small } end
    if not (cfg.enabled or state.freecam) then tags[#tags + 1] = { "MOD OFF - F6 / F7", RED, small } end
    run(tags, lx + sh, ty, S)
    local hint = (state.preset_menu and "PgUp/Dn slot   F1 save   F2 load   F3 clear   Enter back")
        or (PANEL[state.sel].kind == "menu" and "Enter presets   PgUp/Dn select   F5 hide")
        or "F12 shutter   PgUp/Dn select   Wheel adjust   Bksp reset   F5 hide"
    text(hint, x + fw - inset - pad - text_w(hint, small), ty, DIM, small)

    -- bottom bar: big lens readout (label over value), settings chips below
    local items = {}
    for i, it in ipairs(PANEL) do
        local v, changed = it.get()
        items[i] = { it = it, v = v, val = value_text(it, v), changed = changed, sel = i == state.sel }
    end
    local bottom = y + fh - math.max(inset, h * 0.05)
    local chip_y = bottom - pad - sh
    local val_y = chip_y - pad * 1.6 - S
    local lab_y = val_y - sh * 1.15

    local gap, total = S * 1.8, 0
    for i = 1, LENS_N do
        local e = items[i]
        e.w = math.max(text_w(e.val, big), text_w(e.it.short, small))
        total = total + e.w + (i > 1 and gap or 0)
    end
    local cx = x + (fw - total) / 2
    for i = 1, LENS_N do
        local e = items[i]
        text(e.it.short, cx, lab_y, e.sel and ACCENT or DIM, small)
        if e.changed then rect(cx + text_w(e.it.short, small) + sh * 0.3, lab_y + sh * 0.35, sh * 0.3, sh * 0.3, ACCENT) end
        text(e.val, cx, val_y, e.sel and ACCENT or WHITE, big)
        if e.sel then rect(cx, val_y + S * 1.15, e.w, t, ACCENT) end
        cx = cx + e.w + gap
    end

    local cgap = S * 1.3
    total = 0
    for i = LENS_N + 1, #items do
        local e = items[i]
        e.lw = text_w(e.it.short .. " ", small)
        e.w = e.lw + text_w(e.val, small)
        total = total + e.w + (i > LENS_N + 1 and cgap or 0)
    end
    cx = x + (fw - total) / 2
    for i = LENS_N + 1, #items do
        local e = items[i]
        text(e.it.short, cx, chip_y, e.sel and ACCENT or DIM, small)
        text(e.val, cx + e.lw, chip_y, e.sel and ACCENT or (e.changed and WHITE or DIM), small)
        if e.sel then rect(cx, chip_y + sh * 1.15, e.w, t, ACCENT) end
        cx = cx + e.w + cgap
    end

    -- dial above the bar: where the selected value sits in its range
    local e = items[state.sel]
    if e and e.v ~= nil and (e.it.kind == "mul" or e.it.kind == "add") then
        local dw = fw * 0.28
        local dx, dy = x + (fw - dw) / 2, lab_y - pad - S * 0.6
        for k = 0, 20 do
            local th = k % 5 == 0 and S * 0.5 or S * 0.25
            rect(dx + dw * k / 20 - t / 2, dy - th, t, th, DIM)
        end
        rect(dx, dy, dw, t, DIM)
        local px = dx + dw * M.dial_pos(e.it, e.v)
        rect(px - t, dy - S * 0.75, t * 2, S * 0.75 + t * 3, ACCENT)
    end

    -- preset list on the left
    if state.preset_menu then
        local px, py, row = x + inset + pad * 2, y + fh * 0.18, sh * 1.6
        text("PRESETS", px, py, WHITE, small)
        for i = 1, MAX_PRESETS do
            local p, sel = cfg.presets[tostring(i)], i == state.preset_sel
            local ry = py + row * (i + 0.5)
            text(string.format("%s%2d  %s", sel and ">" or " ", i, M.preset_summary(p)), px, ry, sel and ACCENT or (p and WHITE or DIM), small)
        end
    end
end

-- Black bars outside the chosen aspect ratio; returns the picture area. Also drawn during the shutter so screenshots get the crop.
local function draw_masks()
    local ds = imgui.get_display_size()
    local w, h = ds.x, ds.y
    local x, y, fw, fh = M.frame_rect(w, h, M.FRAMES[cfg.frame] and M.FRAMES[cfg.frame][2])
    if fw < w then rect(0, 0, x, h, BLACK); rect(x + fw, 0, w - x - fw, h, BLACK) end
    if fh < h then rect(0, 0, w, y, BLACK); rect(0, y + fh, w, h - y - fh, BLACK) end
    return x, y, fw, fh, h
end
local function draw_overlay()
    local x, y, fw, fh, h = draw_masks()
    for _, l in ipairs(M.guide_lines(cfg.guide, x, y, fw, fh)) do draw.line(l[1], l[2], l[3], l[4], GUIDE_C) end
    -- Level: the horizon tilt that the current roll puts on screen; green when level.
    local f = roll_target()
    local roll = f and f.roll or cfg.roll
    local cx, cy, r = x + fw / 2, y + fh / 2, math.min(fw, fh) * 0.08
    local dx, dy = math.cos(math.rad(roll)) * r, math.sin(math.rad(roll)) * r
    draw.line(cx - r * 1.3, cy, cx - r, cy, GUIDE_C); draw.line(cx + r, cy, cx + r * 1.3, cy, GUIDE_C)
    draw.line(cx - dx, cy - dy, cx + dx, cy + dy, math.abs(roll) < 0.5 and GREEN or WHITE)
    if state.overlay == 1 then draw_viewfinder(x, y, fw, fh, h) end
end

local guarded_draw, guarded_keys, guarded_masks = guarded(draw_overlay), guarded(handle_panel_keys), guarded(draw_masks)
local shutter = 0 -- frames the overlay stays hidden after the screenshot key
re.on_frame(function()
    if pressed(VK.F5) and state.freecam then state.overlay = state.overlay > 0 and 0 or 1 end -- the viewfinder belongs to the free camera
    -- Steam's F12 grabs the frame with our drawing in it: hide while held and a few frames after.
    if key(VK.F12) then shutter = 10 elseif shutter > 0 then shutter = shutter - 1 end
    if shutter == 0 and os.clock() < toast_until then -- top centre, clear of the viewfinder's corner tags
        local ds = imgui.get_display_size()
        text(toast_msg, (ds.x - text_w(toast_msg)) / 2, ds.y * 0.12, WHITE)
    end
    if state.overlay == 1 and not reframework:is_drawing_ui() then guarded_keys() end
    if state.overlay > 0 then if shutter == 0 then guarded_draw() else guarded_masks() end end
end)

re.on_draw_ui(function()
    if not imgui.tree_node(MOD) then return end
    chk("Enabled (F6)", "enabled")
    local c, v = imgui.checkbox("Free camera (F7)", state.freecam); if c then set_freecam(v) end
    imgui.text("Status: " .. state.status)
    if state.last_error then imgui.text("Last error: " .. state.last_error) end

    if imgui.tree_node("Lens (FOV / focal length / aperture / focus)") then
        local cc, mode = imgui.combo("FOV mode", cfg.fov_mode, { "Offset from game", "Absolute", "Focal length" })
        if cc then cfg.fov_mode = mode; dirty = true end
        if cfg.fov_mode == 2 then sld("FOV", "fov_absolute", 10, 150, "%.1f deg")
        elseif cfg.fov_mode == 3 then sld("Focal length", "focal_mm", 10, 400, "%.0f mm")
        else sld("FOV offset", "fov_offset", -60, 60, "%+.1f deg") end
        if state.game_fov then
            imgui.text(string.format("Game: %.1f deg = %.0f mm", state.game_fov, M.fov_to_focal(state.game_fov)))
        end
        reset_btn("Reset FOV", { "fov_mode", "fov_offset", "fov_absolute", "focal_mm" })
        imgui.text("Aperture / focus need Depth of field on in the game's graphics settings.")
        if not (cfg.enabled or state.freecam) then imgui.text("!! Mod is off: press F6 (Enabled) or F7 (Free camera) or these sliders do nothing.") end
        dof_slider("FNumber", "Aperture", 0.7, 32, "f/%.1f")
        dof_slider("FocusDistance", "Focus distance", 0.1, 100, "%.2f m")
        if cfg.fx_params[DOF] and imgui.button("Reset aperture / focus") then
            cfg.fx_params[DOF].FNumber, cfg.fx_params[DOF].FocusDistance = nil, nil
            if not next(cfg.fx_params[DOF]) then cfg.fx_params[DOF] = nil end
            dirty = true
        end
        imgui.tree_pop()
    end
    if imgui.tree_node("Position offset (camera-local)") then
        sld("Right / Left", "offset_x", -5, 5, "%+.2f m")
        sld("Up / Down", "offset_y", -5, 5, "%+.2f m")
        sld("Forward / Back", "offset_z", -10, 10, "%+.2f m")
        reset_btn("Reset position", { "offset_x", "offset_y", "offset_z" })
        imgui.tree_pop()
    end
    if imgui.tree_node("Rotation offset") then
        sld("Pitch", "pitch", -90, 90, "%+.1f deg")
        sld("Yaw", "yaw", -180, 180, "%+.1f deg")
        sld("Roll (dutch angle)", "roll", -180, 180, "%+.1f deg")
        reset_btn("Reset rotation", { "pitch", "yaw", "roll" })
        imgui.tree_pop()
    end
    if imgui.tree_node("Clip planes") then
        chk("Override near clip", "near_override")
        if cfg.near_override then sld("Near clip", "near_clip", 0.01, 2.0, "%.3f m") end
        chk("Override far clip", "far_override")
        if cfg.far_override then sld("Far clip", "far_clip", 50, 20000, "%.0f m") end
        imgui.tree_pop()
    end
    if imgui.tree_node("Post effects") then
        for _, e in ipairs(EFFECTS) do chk(e.label, e.key) end
        imgui.tree_pop()
    end
    if imgui.tree_node("Render parameters") then draw_params() imgui.tree_pop() end
    if imgui.tree_node("Photo overlay (F5)") then
        local oc, ov = imgui.combo("Overlay", state.overlay + 1, { "Off", "Panel + guides", "Guides only" })
        if oc then state.overlay = ov - 1 end
        local gc, gv = imgui.combo("Guide", cfg.guide, M.GUIDES); if gc then cfg.guide = gv; dirty = true end
        local fc, fv = imgui.combo("Frame", cfg.frame, frame_names()); if fc then cfg.frame = fv; dirty = true end
        imgui.text("Shown in the free camera, F5 toggles it there, hidden while F12 is held. PgUp/PgDn select, mouse wheel or +/- adjust")
        imgui.text("(hold Shift x5, Ctrl x0.2), Backspace resets the selected item to the game's value.")
        imgui.tree_pop()
    end
    if imgui.tree_node("Hide HUD / characters") then
        if not hud_supported then imgui.text("HUD hiding needs a newer REFramework (re.on_pre_gui_draw_element).") end
        chk("Hide HUD (F8)", "hide_hud")
        chk("Hide HUD while free camera is on", "freecam_hide_hud")
        sld("Scan radius", "char_radius", 2, 200, "%.0f m")
        if imgui.button("Scan nearby characters") then guarded(scan_characters)() end
        imgui.same_line()
        if imgui.button("Hide nearest (F9)") then guarded(toggle_nearest)() end
        imgui.same_line()
        if imgui.button("Show all") then show_all() end
        for i, e in ipairs(chars.list) do
            local hc, hv = imgui.checkbox(string.format("%s  %.1f m%s##char%d", e.name, e.dist, e.ahead and "" or " (behind)", i),
                chars.hidden[e.key] ~= nil)
            if hc then if hv then guarded(function() hide_char(e) end)() else show_char(e.key) end end
        end
        for k, h in pairs(chars.hidden) do
            local listed = false
            for _, e in ipairs(chars.list) do if e.key == k then listed = true end end
            if not listed then imgui.text("hidden: " .. h.name) end
        end
        imgui.tree_pop()
    end
    if imgui.tree_node("Free camera / time") then
        sld("Move speed", "free_speed", 0.5, 50, "%.1f m/s")
        sld("Turn speed", "free_turn", 10, 360, "%.0f deg/s")
        sld("Shift multiplier", "free_fast", 1, 20, "x%.1f")
        chk("Mouse look", "mouse_look")
        imgui.text("Mouse look works only in Free camera (F7) with this menu closed (Insert).")
        sld("Mouse sensitivity", "mouse_sens", 0.01, 1.0, "%.2f")
        chk("Invert mouse Y", "mouse_invert_y")
        if state.mouse then
            imgui.text(string.format("Mouse delta %.2f, %.2f  (max %.2f, %.2f)", state.mouse.x, state.mouse.y, state.mouse_max.x, state.mouse_max.y))
        end
        chk("Pause game while free camera is on", "freecam_freeze")
        local pc, pv = imgui.checkbox("Pause game (F10)", state.paused); if pc then state.paused = pv end
        sld("Game speed", "game_speed", 0.0, 2.0, "x%.2f")
        imgui.text("Keys: I/K fwd/back  J/L left/right  U/O down/up  mouse/arrows look  Z/C roll  Shift fast  Ctrl slow")
        imgui.tree_pop()
    end
    if imgui.tree_node("Camera presets") then
        imgui.text("Saves lens, aperture / focus, exposure, offsets, roll, clip planes, post effects and render parameters.")
        imgui.text("In the viewfinder: select PRESET, Enter opens the list. PgUp/PgDn slot, F1 save, F2 load, F3 clear, Enter back.")
        for i = 1, MAX_PRESETS do
            local has = cfg.presets[tostring(i)] ~= nil
            if imgui.button("Save##preset" .. i) then save_preset(i) end
            if has then
                imgui.same_line(); if imgui.button("Load##preset" .. i) then load_preset(i) end
                imgui.same_line(); if imgui.button("Delete##preset" .. i) then clear_preset(i) end
            end
            imgui.same_line(); imgui.text("Preset " .. i .. "  " .. M.preset_summary(cfg.presets[tostring(i)]))
        end
        imgui.tree_pop()
    end
    if imgui.tree_node("Advanced") then
        chk("Restore game camera after each frame", "restore_after_render")
        local ec, ev = imgui.combo("Apply at", cfg.apply_entry, ENTRY_LABELS)
        if ec then cfg.apply_entry = ev; dirty = true end
        imgui.text(string.format("frames %d  restores %d  errors %d", state.frames, state.restores, state.errors))
        if imgui.button("Run self-test") then self_test(nil) end
        imgui.tree_pop()
    end
    if imgui.button("Save") then save_cfg() end
    imgui.same_line()
    if imgui.button("Reset all") then
        local presets = cfg.presets -- presets survive a settings reset
        reset_cfg(); cfg.presets = presets
        set_freecam(false); state.paused = false; show_all(); dirty = true
    end
    imgui.tree_pop()
end)

return M
