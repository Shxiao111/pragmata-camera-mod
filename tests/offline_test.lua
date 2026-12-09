-- Offline test: runs pragmata_camera.lua against a fake REFramework API.
-- Run from the repo root with Lua 5.4:  lua tests/offline_test.lua
local SCRIPT = SCRIPT_PATH or "reframework/autorun/pragmata_camera.lua"

---------------------------------------------------------------- fake engine objects
local function obj(t, methods)
    t.m = methods
    function t:call(name, ...)
        local f = self.m[name]
        assert(f, "unexpected call " .. name)
        return f(self, ...)
    end
    function t:get_address() return self.addr end
    function t:get_type_definition() return { get_full_name = function() return "fake" end } end
    return t
end
local next_addr = 0
local function transform(pos, parent)
    next_addr = next_addr + 1
    local tr = obj({ pos = pos, rot = { w = 1, x = 0, y = 0, z = 0 }, parent = parent, children = {}, addr = next_addr }, {
        get_Position = function(s) return s.pos end, set_Position = function(s, p) s.pos = p end,
        get_Rotation = function(s) return s.rot end, set_Rotation = function(s, r) s.rot = r end,
        get_Parent = function(s) return s.parent end,
        get_Child = function(s) return s.children[1] end,
        get_Next = function(s)
            local sib = s.parent and s.parent.children or {}
            for i, c in ipairs(sib) do if c == s then return sib[i + 1] end end
        end,
        get_GameObject = function(s) return s.go end,
    })
    if parent then parent.children[#parent.children + 1] = tr end
    return tr
end
local function gameobject(name, tr)
    local go = obj({ name = name, tr = tr, comps = {} }, {
        get_Transform = function(s) return s.tr end, get_Name = function(s) return s.name end,
        ["getComponent(System.Type)"] = function(s, t) return s.comps[t] end,
    })
    tr.go = go
    return go
end
local function component(go, tname, extra)
    local c = obj({ enabled = true, vals = {} }, {
        get_Enabled = function(s) return s.enabled end, set_Enabled = function(s, v) s.enabled = v end,
        get_GameObject = function() return go end,
    })
    for k, f in pairs(extra or {}) do c.m[k] = f end
    go.comps[tname] = c
    return c
end

-- Camera at origin looking down -Z.
local cam_tr = transform({ x = 0, y = 0, z = 0 })
local cam_go = gameobject("MainCamera", cam_tr)
local camera = component(cam_go, "via.Camera", {
    get_FOV = function(s) return s.fov end, set_FOV = function(s, v) s.fov = v end,
    get_NearClipPlane = function() return 0.1 end, set_NearClipPlane = function() end,
    get_FarClipPlane = function() return 1000 end, set_FarClipPlane = function() end,
})
camera.fov = 60
local fog = component(cam_go, "via.render.Fog")
local dof = component(cam_go, "via.render.DepthOfField")
dof.vals.FocusDistance, dof.vals.Enabled, dof.vals.NearBlur, dof.vals.FNumber = 2.0, true, true, 4.0

-- Player 3 m ahead (motion on root and on a child: must dedupe), NPC 5 m behind, far NPC out of radius.
local pl_tr = transform({ x = 0, y = 0, z = -3 })
local pl_go = gameobject("pl0000", pl_tr)
local body_tr = transform({ x = 0, y = 0, z = -3 }, pl_tr)
local body_go = gameobject("body", body_tr)
local body_mesh = component(body_go, "via.render.Mesh")
local hair_tr = transform({ x = 0, y = 1, z = -3 }, pl_tr)
local hair_mesh = component(gameobject("hair", hair_tr), "via.render.Strands", { -- strand hair: hidden via Opacity, as in game
    get_Opacity = function(s) return s.opacity end, set_Opacity = function(s, v) s.opacity = v end })
hair_mesh.opacity = 0.8
local npc_tr = transform({ x = 0, y = 0, z = 5 })
local npc_mesh = component(gameobject("npc", npc_tr), "via.render.Mesh")
local far_tr = transform({ x = 500, y = 0, z = 0 })
gameobject("far", far_tr)
local motions = {
    component(pl_go, "via.motion.Motion"), component(body_go, "via.motion.Motion"),
    component(npc_tr.go, "via.motion.Motion"), component(far_tr.go, "via.motion.Motion"),
}

---------------------------------------------------------------- fake REFramework API
local function method(name, nparams, ret, fn) return {
    get_name = function() return name end, get_num_params = function() return nparams end,
    get_return_type = function() return { get_full_name = function() return ret end } end,
    call = function(_, o, ...) return fn(o, ...) end,
} end
local function prop_methods(list) -- list of {name, ret, has_setter}
    local ms = {}
    for _, p in ipairs(list) do
        ms[#ms + 1] = method("get_" .. p[1], 0, p[2], function(o) return o.vals[p[1]] end)
        if p[3] then ms[#ms + 1] = method("set_" .. p[1], 1, "System.Void", function(o, v) o.vals[p[1]] = v end) end
    end
    ms[#ms + 1] = method("get_Mode", 0, "System.Int32", function() return 0 end) -- ints are skipped
    return ms
end
local hooks, entries, pre_entries, gui_cb, frame_cbs, ui_cb, reset_cb, save_cb = {}, {}, {}, nil, {}, nil, nil, nil
local app = { speed = 1.0 }
local TYPES = {
    ["via.render.DepthOfField"] = prop_methods({ { "FocusDistance", "System.Single", true }, { "FNumber", "System.Single", true }, { "Enabled", "System.Boolean", true },
        { "NearBlur", "System.Boolean", true }, { "ReadOnly", "System.Single", false } }),
    ["via.render.Fog"] = prop_methods({}),
    ["via.render.Mesh"] = { method("set_Enabled", 1, "System.Void", function() end) },
    ["via.render.Strands"] = { method("set_Opacity", 1, "System.Void", function() end) },
    ["app.CameraBlender"] = { method("lateUpdate", 0, "System.Void", function() end) },
    ["app.PlayerCommandUpdater"] = { method("isTriggerWeapon", 1, "System.Boolean", function() end), method("isInhibit", 1, "System.Boolean", function() end) },
}
local function typedef(name)
    local ms = TYPES[name]
    if not ms then return nil end
    return {
        get_methods = function() return ms end,
        get_method = function(_, n) for _, m in ipairs(ms) do if m.get_name() == n then return m end end end,
        get_full_name = function() return name end,
    }
end
local KNOWN = { ["via.render.Mesh"] = 1, ["via.motion.Motion"] = 1, ["via.render.Fog"] = 1, ["via.render.DepthOfField"] = 1,
    ["via.render.MotionBlur"] = 1 }
local saved_cfg, selftest
local request_file = { id = 1, overlay = 1 } -- leftover from an earlier session
local config_file = { enabled = true, fx_fog = false, fx_params = { ["via.render.DepthOfField"] = { FocusDistance = 5.0 },
    ["app.Bad"] = { X = 1 } }, presets = { ["1"] = { fov_mode = 3, focal_mm = 85, fov_offset = "bad",
    fx_params = { ["via.render.DepthOfField"] = { FocusDistance = 7.0 } } }, ["12"] = { focal_mm = 20 } } }
local keys_down = {}
local hook_of = {}
local imgui_click = {}

json = {
    load_file = function(f)
        if f == "pragmata_camera_config.json" then return config_file end
        if f == "pragmata_camera_selftest_request.json" then return request_file end
    end,
    dump_file = function(f, t) if f == "pragmata_camera_config.json" then saved_cfg = t else selftest = t end end,
}
log = { info = function() end }
local ui_open = false
reframework = { is_key_down = function(_, vk) return keys_down[vk] == true end, is_drawing_ui = function() return ui_open end }
local mouse = obj({ dx = 0, dy = 0, wheel = 0 }, { get_DeltaPosition = function(s) return { x = s.dx, y = s.dy } end,
    get_WheelDelta = function(s) return s.wheel end })
function mouse:get_type_definition() return { get_full_name = function() return "via.hid.MouseDeviceWin" end,
    get_name = function() return "MouseDeviceWin" end, get_parent_type = function() end,
    get_methods = function() return { method("get_DeltaPosition", 0, "via.Point", function() end) } end } end
Vector3f = { new = function(x, y, z) return { x = x, y = y, z = z } end }
Quaternion = { new = function(w, x, y, z) return { w = w, x = x, y = y, z = z } end }
local scene = obj({}, { ["findComponents(System.Type)"] = function(_, t)
    assert(t == "via.motion.Motion")
    return { get_elements = function() return motions end }
end })
sdk = {
    get_primary_camera = function() return camera end,
    find_type_definition = function(n)
        if n == "via.Application" or n == "via.SceneManager" or n == "via.hid.Mouse" then return {} end
        return typedef(n)
    end,
    typeof = function(n) return (KNOWN[n] or TYPES[n]) and n or nil end,
    get_native_singleton = function(n) return n end,
    call_native_func = function(o, _, name, v)
        if o == "via.SceneManager" and name == "get_CurrentScene" then return scene end
        if name == "set_GlobalSpeed" then app.speed = v return end
        if name == "get_GlobalSpeed" then return app.speed end
        if name == "get_Device" then return mouse end
    end,
    hook = function(m, pre, post) hooks[#hooks + 1] = post; hook_of[m.get_name()] = post end,
    to_ptr = function(v) return { ptr = v } end,
}
re = {
    on_pre_application_entry = function(n, f) pre_entries[n] = pre_entries[n] or {}; table.insert(pre_entries[n], f) end,
    on_application_entry = function(n, f) entries[n] = entries[n] or {}; table.insert(entries[n], f) end,
    on_pre_gui_draw_element = function(f) gui_cb = f end,
    on_frame = function(f) frame_cbs[#frame_cbs + 1] = f end,
    on_draw_ui = function(f) ui_cb = f end,
    on_config_save = function(f) save_cb = f end,
    on_script_reset = function(f) reset_cb = f end,
}
imgui = {
    tree_node = function() return true end, tree_pop = function() end, text = function() end, same_line = function() end,
    checkbox = function(_, v) return false, v end, slider_float = function(_, v) return false, v end,
    drag_float = function(_, v) return false, v end, combo = function(_, v) return false, v end,
    button = function(label) if imgui_click[label] then imgui_click[label] = nil return true end return false end,
    get_display_size = function() return { x = 1920, y = 1080 } end,
    load_font = function(_, size) return size end, push_font = function() end, pop_font = function() end,
    calc_text_size = function(t) return { x = #t * 8, y = 16 } end,
}
local drawn = { line = 0, filled_rect = 0, text = {} }
draw = {
    line = function() drawn.line = drawn.line + 1 end,
    filled_rect = function() drawn.filled_rect = drawn.filled_rect + 1 end,
    text = function(t) drawn.text[#drawn.text + 1] = t end,
}

---------------------------------------------------------------- helpers
local fails, count = 0, 0
local function check(name, ok, detail)
    count = count + 1
    if not ok then fails = fails + 1; print("FAIL " .. name .. (detail and ("  " .. tostring(detail)) or "")) end
end
local function near(a, b) return math.abs(a - b) < 1e-4 end
local function run_all(list) for _, f in ipairs(list or {}) do f() end end
local function frame()
    run_all(frame_cbs)
    hooks[1]()                               -- app.CameraBlender.lateUpdate post-hook (apply)
    run_all(pre_entries.BeginRendering)
    local during = { fog = fog.enabled, focus = dof.vals.FocusDistance, fov = camera.fov, z = cam_tr.pos.z }
    run_all(entries.EndRendering)            -- restore
    return during
end
local function press(vk) keys_down[vk] = true; frame(); keys_down[vk] = nil; frame() end

---------------------------------------------------------------- tests
local M = dofile(SCRIPT)

-- pure helpers
local y, p = M.yaw_pitch(M.qeuler(30, -20, 10))
check("yaw_pitch", near(y, 30) and near(p, -20), y .. " " .. p)
local ps = M.sanitize_presets({ ["2"] = { focal_mm = 50, roll = 0 / 0, fx_dof = "yes", fx_fog = false, fx_params = { ["app.X"] = { A = 1 } } },
    ["11"] = { focal_mm = 50 }, ["3"] = "x", [1] = { focal_mm = 50 } })
check("presets.sanitize", ps["2"].focal_mm == 50 and ps["2"].roll == nil and ps["2"].fx_dof == nil and ps["2"].fx_fog == false
    and next(ps["2"].fx_params) == nil and ps["11"] == nil and ps["3"] == nil and ps["1"] == nil)
check("presets.nontable", next(M.sanitize_presets(nil)) == nil)
check("presets.summary", M.preset_summary({ fov_mode = 3, focal_mm = 85, roll = 0,
    fx_params = { ["via.render.DepthOfField"] = { FNumber = 2, FocusDistance = 3.5 }, ["via.render.ToneMapping"] = { EV = 0.3 } } }) == "85mm f/2.0 3.50m EV+0.3"
    and M.preset_summary({ fov_mode = 1, fov_offset = 0, roll = 5 }) == "game FOV roll+5" and M.preset_summary(nil) == "-")
local sp = M.sanitize_params({ ["via.render.Fog"] = { A = 1, B = "x", C = true, D = 0 / 0 }, ["app.X"] = { A = 1 }, ["via.render.Empty"] = {} })
check("params.sanitize", sp["via.render.Fog"].A == 1 and sp["via.render.Fog"].C == true and sp["via.render.Fog"].B == nil
    and sp["via.render.Fog"].D == nil and sp["app.X"] == nil and sp["via.render.Empty"] == nil)
local pl = M.prop_list({ { name = "get_B", nparams = 0, ret = "System.Single" }, { name = "get_A", nparams = 0, ret = "System.Boolean" },
    { name = "get_Enabled", nparams = 0, ret = "System.Boolean" }, { name = "get_C", nparams = 1, ret = "System.Single" },
    { name = "get_D", nparams = 0, ret = "System.Int32" }, { name = "get_E", nparams = 0, ret = "System.Single" } },
    function(n) return n ~= "set_E" end)
check("prop_list", #pl == 2 and pl[1].name == "A" and pl[1].kind == "bool" and pl[2].name == "B" and pl[2].kind == "float")
check("pick_nearest", M.pick_nearest({ { dist = 0.1, ahead = true }, { dist = 2, ahead = false }, { dist = 3, ahead = true } }) == 3)
check("focal.50mm", math.abs(M.focal_to_fov(50) - 26.99) < 0.01 and near(M.fov_to_focal(M.focal_to_fov(85)), 85))
check("focal.mode", near(M.fov(60, { fov_mode = 3, focal_mm = 50 }), M.focal_to_fov(50)))
check("pick_nearest.none", M.pick_nearest({ { dist = 2, ahead = false } }) == nil)

-- a request file left from an earlier session must not open the viewfinder at startup
for _ = 1, 31 do frame() end
check("request.leftover_ignored", #drawn.text == 0, #drawn.text)
request_file = nil

-- frame cycle: overrides during render, game values restored after
local d = frame()
check("fx.disabled_during_render", d.fog == false)
check("fx.restored", fog.enabled == true)
check("params.applied_during_render", d.focus == 5.0, d.focus)
check("params.restored", dof.vals.FocusDistance == 2.0, dof.vals.FocusDistance)
check("fov.restored", camera.fov == 60)

-- HUD
check("hud.shown", gui_cb({}, {}) == true)
press(0x77) -- F8
check("hud.hidden", gui_cb({}, {}) == false)
local function gui(name) local g = gameobject(name, transform({ x = 0, y = 0, z = 0 })); return obj({}, { get_GameObject = function() return g end }) end
check("hud.hud_element_hidden", gui_cb(gui("ui2120Gui"), {}) == false)
check("hud.pause_menu_kept", gui_cb(gui("ui5000Gui"), {}) == true)
check("hud.fade_kept", gui_cb(gui("BlackFade_HighLayer"), {}) == true)
check("hud.dialog_kept", gui_cb(gui("ui0092Gui"), {}) == true)
press(0x77)
check("hud.shown_again", gui_cb({}, {}) == true)

-- characters: F9 hides the nearest one ahead (player), not the NPC behind
press(0x78)
check("chars.player_hidden", body_mesh.enabled == false and hair_mesh.opacity == 0 and hair_mesh.enabled == true)
check("chars.npc_visible", npc_mesh.enabled == true)
body_mesh.enabled = true -- game turns a mesh back on
frame()
check("chars.reenforced", body_mesh.enabled == false)
press(0x78)
check("chars.shown", body_mesh.enabled == true and hair_mesh.opacity == 0.8)
-- scene change: the hidden player leaves the scene, a new one appears; F9 hides the new one instead of "show all"
press(0x78)
local old_motions = motions
local pl2_tr = transform({ x = 0, y = 0, z = -3 })
local pl2_go = gameobject("pl0000", pl2_tr)
local pl2_mesh = component(pl2_go, "via.render.Mesh")
motions = { component(pl2_go, "via.motion.Motion") }
press(0x78)
check("chars.hide_after_scene_change", pl2_mesh.enabled == false)
press(0x78)
check("chars.shown_after_scene_change", pl2_mesh.enabled == true)
motions = old_motions; body_mesh.enabled = true; hair_mesh.opacity = 0.8 -- back to a fresh scene

-- free camera hides HUD, moves, saves and restores a view
press(0x76) -- F7
check("freecam.hud_hidden", gui_cb({}, {}) == false)
keys_down[0x49] = true -- I: forward
for _ = 1, 5 do frame() end
keys_down[0x49] = nil
-- mouse look: right/down turns right/down; ignored while the REFramework menu is open
local function view_yaw_pitch() return M.yaw_pitch(cam_tr.rot) end
cam_tr.rot = { w = 1, x = 0, y = 0, z = 0 }
local function mouse_frame(dx, dy)
    mouse.dx, mouse.dy = dx, dy
    hooks[1](); local yw, pt = view_yaw_pitch(); run_all(entries.EndRendering)
    mouse.dx, mouse.dy = 0, 0
    return yw, pt
end
local y0, p0 = mouse_frame(0, 0)
local y1, p1 = mouse_frame(100, 50)
check("mouse.look", near(y1, y0 - 10) and near(p1, p0 - 5), string.format("%.2f %.2f -> %.2f %.2f", y0, p0, y1, p1))
ui_open = true
local y2 = mouse_frame(100, 0)
ui_open = false
check("mouse.ignored_with_menu", near(y2, y1), y2)
ui_cb()
save_cb()
check("presets.loaded_from_file", saved_cfg.presets["1"].focal_mm == 85 and saved_cfg.presets["1"].fov_offset == nil
    and saved_cfg.presets["12"] == nil)
check("params.bad_type_dropped", saved_cfg.fx_params["app.Bad"] == nil)
press(0x76) -- freecam off
press(0x76) -- and on again
local n0 = #drawn.text
frame()
check("overlay.opens_with_freecam", #drawn.text > n0)
keys_down[0x7B] = true -- F12 held: Steam screenshot
n0 = #drawn.text
frame()
keys_down[0x7B] = nil
check("overlay.hidden_for_shutter", #drawn.text == n0)
press(0x22) -- PgDn -> Aperture: change it inside the free camera, it must be gone after leaving
mouse.wheel = 120; frame(); mouse.wheel = 0
save_cb()
check("session.aperture_set", saved_cfg.fx_params["via.render.DepthOfField"].FNumber ~= nil)
press(0x21) -- PgUp back to Focal
check("input.passes_without_wheel", hook_of.isTriggerWeapon(true) == true)
mouse.wheel = 120
check("input.blocked_with_panel", hook_of.isTriggerWeapon(true) ~= true and hook_of.isInhibit == nil)
mouse.wheel = 0
press(0x76) -- freecam off closes the viewfinder
for _ = 1, 12 do frame() end
n0 = #drawn.text
frame()
check("overlay.closes_with_freecam", #drawn.text == n0)
save_cb()
check("session.reset_on_exit", saved_cfg.fx_params["via.render.DepthOfField"] == nil) -- aperture and focus back to the game's
check("camera.restored_after_freecam", cam_tr.pos.z == 0)

-- in-game self-test runs against the fake engine
imgui_click["Run self-test"] = true
ui_cb()
local failed = {}
for _, c in ipairs(selftest and selftest.checks or {}) do if not c.ok then failed[#failed + 1] = c.name .. ":" .. tostring(c.detail) end end
check("selftest.pass", selftest and selftest.pass, table.concat(failed, " "))

-- photo overlay: pure helpers
local fx, fy, fw, fh = M.frame_rect(1920, 1080, 2.39)
check("frame.letterbox", fx == 0 and fw == 1920 and near(fh, 1920 / 2.39) and near(fy, (1080 - fh) / 2))
fx, fy, fw, fh = M.frame_rect(1920, 1080, 9 / 16)
check("frame.pillarbox", fy == 0 and fh == 1080 and near(fw, 607.5) and near(fx, (1920 - 607.5) / 2))
check("frame.off", select(3, M.frame_rect(1920, 1080, nil)) == 1920)
local gl = M.guide_lines(2, 0, 0, 900, 600)
check("guide.thirds", #gl == 4 and near(gl[1][1], 300) and near(gl[2][2], 200), #gl)
check("guide.golden", #M.guide_lines(3, 0, 0, 100, 100) == 4 and near(M.guide_lines(3, 0, 0, 100, 100)[1][1], 38.1966))
check("guide.counts", #M.guide_lines(1, 0, 0, 1, 1) == 0 and #M.guide_lines(4, 0, 0, 1, 1) == 2 and #M.guide_lines(6, 0, 0, 1, 1) == 6)
check("step.mul_clamp", M.step_value({ kind = "mul", step = 2, lo = 1, hi = 10 }, 8, 1) == 10 and M.step_value({ kind = "mul", step = 2, lo = 1, hi = 10 }, 0, 1) == 2)
check("step.add", near(M.step_value({ kind = "add", step = 0.1, lo = -1, hi = 1 }, 0, -3), -0.3))
check("step.enum_wraps", M.step_value({ kind = "enum", n = 6 }, 6, 1) == 1 and M.step_value({ kind = "enum", n = 6 }, 1, -0.2) == 6)
check("step.bool", M.step_value({ kind = "bool" }, false, 1) == true)
check("dial.pos", near(M.dial_pos({ kind = "mul", lo = 1, hi = 100 }, 10), 0.5) and M.dial_pos({ kind = "add", lo = -10, hi = 10 }, 20) == 1
    and M.dial_pos({ kind = "mul", lo = 1, hi = 100 }, 0) == 0)
check("wheel.ticks", M.wheel_ticks(120) == 1 and M.wheel_ticks(-240) == -2 and M.wheel_ticks(1) == 1 and M.wheel_ticks(0) == 0 and M.wheel_ticks(nil) == 0)

-- photo overlay: the free camera shows the panel, PgDn selects Aperture, wheel steps 1/3 stop, Backspace resets
local DOF_T = "via.render.DepthOfField"
local function wheel(v) mouse.wheel = v; frame(); mouse.wheel = 0 end
wheel(120)
save_cb()
check("overlay.off_ignores_wheel", saved_cfg.fx_params[DOF_T] == nil)
local n_gc = #drawn.text
press(0x74) -- F5 outside the free camera: nothing
check("overlay.f5_needs_freecam", #drawn.text == n_gc)
press(0x76) -- F7: free camera opens the viewfinder
local shown = table.concat(drawn.text, "\n")
check("overlay.panel_drawn", shown:find("\nf/4.0\n", 1, true) ~= nil and shown:find("APERTURE", 1, true) ~= nil and drawn.line > 0, shown)
press(0x22) -- PgDn -> Aperture
wheel(120)
save_cb()
check("overlay.wheel_aperture", near(saved_cfg.fx_params[DOF_T].FNumber, 4 * 2 ^ (1 / 6)), saved_cfg.fx_params[DOF_T].FNumber)
press(0x08) -- Backspace
save_cb()
check("overlay.reset", saved_cfg.fx_params[DOF_T] == nil)
press(0x74) -- F5 hides the viewfinder
local n_f5 = #drawn.text
frame()
check("overlay.f5_hides", #drawn.text == n_f5)
press(0x74) -- F5 shows it again
press(0x76) -- leaving the free camera closes it
local n_text = #drawn.text
frame()
check("overlay.off", #drawn.text == n_text)
mouse.wheel = 120
check("input.free_without_panel", hook_of.isTriggerWeapon(true) == true)
mouse.wheel = 0

-- pause and script reset
press(0x79) -- F10
check("pause.speed", app.speed < 0.01, app.speed)
press(0x78) -- hide player again
reset_cb()
check("reset.shows_chars", body_mesh.enabled == true)
check("reset.speed", app.speed == 1.0)

-- camera presets: PRESET + Enter opens the list; PgUp/PgDn slot, F1 save, F2 load, F3 clear, Enter back
local function drawn_since(n, str) for i = n + 1, #drawn.text do if drawn.text[i] == str then return true end end return false end
press(0x76) -- F7: viewfinder on
local n_p = #drawn.text
press(0x71) -- F2 outside the list: nothing
check("presets.f_key_needs_list", not drawn_since(n_p, "Camera preset 1 loaded"))
press(0x21); press(0x21) -- Aperture -> Focal -> wraps to PRESET
press(0x0D) -- Enter: list open
check("presets.list_drawn", drawn_since(#drawn.text - 40, "> 1  85mm 7.00m") and drawn_since(#drawn.text - 40, "  2  -"))
n_p = #drawn.text
press(0x71) -- F2: load slot 1
d = frame()
check("presets.load_applies", near(d.fov, M.focal_to_fov(85)) and d.focus == 7.0, d.fov .. " " .. tostring(d.focus))
check("presets.toast", drawn_since(n_p, "Camera preset 1 loaded"))
press(0x22) -- slot 2
press(0x70) -- F1: save
save_cb()
check("presets.save", saved_cfg.presets["2"].focal_mm == 85 and saved_cfg.presets["2"].fov_mode == 3
    and saved_cfg.presets["2"].fx_params["via.render.DepthOfField"].FocusDistance == 7.0)
press(0x22) -- slot 3
press(0x71) -- F2: empty
d = frame()
check("presets.empty_slot", near(d.fov, M.focal_to_fov(85)))
press(0x21) -- slot 2
press(0x72) -- F3: clear
save_cb()
check("presets.clear", saved_cfg.presets["2"] == nil and saved_cfg.presets["1"] ~= nil)
press(0x0D) -- Enter: back to the main panel, F keys do nothing again
n_p = #drawn.text
press(0x71)
check("presets.list_closed", not drawn_since(n_p, "Camera preset 1 loaded") and not drawn_since(n_p, "PRESETS"))

print(string.format("%d/%d checks passed", count - fails, count))
if fails > 0 then os.exit(1) end
