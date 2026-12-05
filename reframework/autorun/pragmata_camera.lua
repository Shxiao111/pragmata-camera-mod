-- PRAGMATA Camera Mod (REFramework Lua)
-- Open the REFramework menu (Insert) -> Script Generated UI -> "PRAGMATA Camera".
-- Hotkeys: F6 toggle mod, F7 toggle free camera.
-- Free camera: I/K forward/back, J/L left/right, U/O down/up, arrow keys look, Z/C roll, Shift fast, Ctrl slow.

local MOD = "PRAGMATA Camera"
local CFG_FILE = "pragmata_camera_config.json"
local REQUEST_FILE = "pragmata_camera_selftest_request.json"
local RESULT_FILE = "pragmata_camera_selftest.json"

local VK = { SHIFT = 0x10, CTRL = 0x11, LEFT = 0x25, UP = 0x26, RIGHT = 0x27, DOWN = 0x28,
    C = 0x43, I = 0x49, J = 0x4A, K = 0x4B, L = 0x4C, O = 0x4F, U = 0x55, Z = 0x5A, F6 = 0x75, F7 = 0x76 }

local DEFAULTS = {
    enabled = true,
    fov_mode = 1,            -- 1 = add offset to game FOV, 2 = absolute FOV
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
    restore_after_render = true, -- undo our changes after each frame so the game's camera logic never sees them
    apply_entry = 1,         -- index into ENTRIES below
    fx_dof = true, fx_motion_blur = true, fx_lens_flare = true, fx_lens_distortion = true, fx_fog = true,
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
function M.fov(game_fov, cfg)
    local v = cfg.fov_mode == 2 and cfg.fov_absolute or game_fov + cfg.fov_offset
    return M.clamp(v, 1.0, 170.0)
end

---------------------------------------------------------------- config
local cfg = {}
local function reset_cfg() for k, v in pairs(DEFAULTS) do cfg[k] = v end end
reset_cfg()
do
    local loaded = json.load_file(CFG_FILE)
    if type(loaded) == "table" then
        for k, v in pairs(loaded) do
            if DEFAULTS[k] ~= nil and type(v) == type(DEFAULTS[k]) then cfg[k] = v end
        end
    end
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
    frames = 0, restores = 0, errors = 0, last_error = nil,
}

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

local app_td, app_obj
local function app_call(name, ...)
    app_td = app_td or sdk.find_type_definition("via.Application")
    app_obj = app_obj or sdk.get_native_singleton("via.Application")
    if not (app_td and app_obj) then return nil end
    return sdk.call_native_func(app_obj, app_td, name, ...)
end
local function update_game_speed()
    local want = cfg.game_speed
    if state.freecam and cfg.freecam_freeze then want = 0.0 end
    want = math.max(want, 0.001) -- GlobalSpeed 0 makes game scripts throw DivideByZeroException
    if want ~= state.applied_speed then
        local ok, err = pcall(app_call, "set_GlobalSpeed", want)
        if ok then state.applied_speed = want else state.last_error = tostring(err) end
    end
end

local function to_q(r) return { w = r.w, x = r.x, y = r.y, z = r.z } end
local function key(vk) return reframework:is_key_down(vk) end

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
    state.saved = { cam = cam, tr = tr, pos = pos, rot = rot, fov = fov, near = near, far = far, go = go, fx = {} }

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
-- The game re-applies render settings after lateUpdate, so effects are switched off as late as possible.
re.on_pre_application_entry("BeginRendering", guarded(function()
    local s = state.saved
    if s and #s.fx == 0 then disable_effects(s.go, s.fx); state.fx_disabled = #s.fx end
end))
re.on_application_entry("EndRendering", guarded(restore))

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
            local cy, cp = M.yaw_pitch(to_q(rot))
            r.camera = { fov = fov, pos = { pos.x, pos.y, pos.z }, yaw = cy, pitch = cp, near = n, far = f }
        end)
        check("camera.no_errors", ok, ok and "" or tostring(err))
    end
    local ok, spd = pcall(app_call, "get_GlobalSpeed")
    check("app.global_speed", ok and type(spd) == "number", tostring(spd))
    r.runtime = { fx_disabled = state.fx_disabled, frames_applied = state.frames, restores = state.restores, errors = state.errors,
        last_error = state.last_error, status = state.status, freecam = state.freecam }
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
local function set_freecam(on)
    state.freecam = on
    state.free = nil
end

local frame_no, last_request_id, pending = 0, nil, nil
re.on_frame(function()
    frame_no = frame_no + 1
    if pressed(VK.F6) then cfg.enabled = not cfg.enabled; dirty = true end
    if pressed(VK.F7) then set_freecam(not state.freecam) end
    update_game_speed()

    -- External test hook: a request file can override settings, then a report is written a few frames later.
    if frame_no % 30 == 0 and not pending then
        local req = json.load_file(REQUEST_FILE)
        if type(req) == "table" and req.id and req.id ~= last_request_id then
            last_request_id = req.id
            if type(req.apply) == "table" then
                for k, v in pairs(req.apply) do if DEFAULTS[k] ~= nil then cfg[k] = v end end
            end
            if req.freecam ~= nil then set_freecam(req.freecam) end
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

re.on_draw_ui(function()
    if not imgui.tree_node(MOD) then return end
    chk("Enabled (F6)", "enabled")
    local c, v = imgui.checkbox("Free camera (F7)", state.freecam); if c then set_freecam(v) end
    imgui.text("Status: " .. state.status)
    if state.last_error then imgui.text("Last error: " .. state.last_error) end

    if imgui.tree_node("Field of view") then
        local cc, mode = imgui.combo("FOV mode", cfg.fov_mode, { "Offset from game", "Absolute" })
        if cc then cfg.fov_mode = mode; dirty = true end
        if cfg.fov_mode == 2 then sld("FOV", "fov_absolute", 10, 150, "%.1f deg")
        else sld("FOV offset", "fov_offset", -60, 60, "%+.1f deg") end
        reset_btn("Reset FOV", { "fov_mode", "fov_offset", "fov_absolute" })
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
    if imgui.tree_node("Free camera / time") then
        sld("Move speed", "free_speed", 0.5, 50, "%.1f m/s")
        sld("Turn speed", "free_turn", 10, 360, "%.0f deg/s")
        sld("Shift multiplier", "free_fast", 1, 20, "x%.1f")
        chk("Pause game while free camera is on", "freecam_freeze")
        sld("Game speed", "game_speed", 0.0, 2.0, "x%.2f")
        imgui.text("Keys: I/K fwd/back  J/L left/right  U/O down/up  arrows look  Z/C roll  Shift fast  Ctrl slow")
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
    if imgui.button("Reset all") then reset_cfg(); set_freecam(false); dirty = true end
    imgui.tree_pop()
end)

return M
