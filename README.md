# PRAGMATA Camera Mod

English | [简体中文](README_CN.md)

Camera / photo mode for PRAGMATA, implemented as a Lua script for [REFramework](https://github.com/praydog/REFramework).

## Installation
1. Place REFramework's `dinput8.dll` into the game directory.
2. Copy `reframework/autorun/pragmata_camera.lua` from this repository into `<game directory>/reframework/autorun/`.
3. Launch the game and press `Insert` → Script Generated UI → **PRAGMATA Camera**.

## Features
- Lens: FOV (offset / absolute / focal length in mm, full-frame equivalent), aperture (f-number), and focus distance; aperture and focus require Depth of field to be enabled in the game's graphics settings
- Camera position and rotation offsets, Dutch angle (roll), and near / far clip planes
- Free camera with game pause and game speed control
- Hide HUD; automatically hides the HUD while in free camera. If a menu disappears as well, add its name pattern to `HUD_KEEP` in the script
- Hide characters: scans nearby animated objects to hide individually, or hides the nearest character (usually the player) with one hotkey
- In-game viewfinder: appears automatically when entering the free camera, allowing adjustments to focal length, aperture (1/3 stop per step), focus distance, exposure EV, roll, move speed, game speed, guide, frame, pause toggle, and presets. Modified values are marked with `*`. When exiting the free camera, focal length, aperture, focus, EV, roll, game speed, and pause revert to the game's values; move speed, guide, and frame are preserved.
- Composition guides: Thirds, Golden ratio, Diagonals, Center (crosshair), Grid 4x4; aspect ratio frames: 2.39:1, 1.85:1, 16:9, 4:3, 1:1, 4:5, 9:16; center level
- Camera presets: 10 slots storing focal length / FOV, aperture, focus, exposure and other render parameters, position and rotation offsets, roll, clip planes, and post effects toggles (excluding camera position). Inside the free camera, presets save and load the free camera's roll. In the viewfinder, select PRESET and press Enter to open the slot list (each row shows a focal length / aperture / EV summary), PgUp / PgDn to pick a slot, F1 to save, F2 to load, F3 to clear, and Enter to return; presets can also be saved, loaded, and deleted in the Camera presets menu
- Post effects toggles (Depth of field, Motion blur, Lens flare, Lens distortion, Fog)
- Render parameters editor: directly adjust float and boolean properties on camera post-processing components (such as DoF focus distance and exposure); overridden values are marked with `*`
  - Depth of field parameters only take effect when Depth of field is enabled in the game's graphics settings (`DepthOfField=ON` in `config.ini`)
  - The parameter list is reflected directly from the components, so some toggles are not read by the renderer (for example `ToneMapping.TonemapEnable`) and having no effect is normal

All changes take effect only for the current rendered frame and are restored immediately afterward, so the game's own camera logic never sees them.

## Hotkeys
| Key | Action |
|---|---|
| F6 | Toggle mod |
| F7 | Free camera |
| F8 | Hide HUD |
| F9 | Hide the nearest character ahead of the camera (usually the player); shows all if any are already hidden. Hidden states reset automatically on scene change |
| F10 | Pause game |
| Enter | Open / close the preset list when PRESET is selected in the viewfinder |
| F1 / F2 / F3 | In the preset list: save / load / clear the selected slot (does nothing when the list is closed) |
| F5 | Show / hide the entire viewfinder in free camera (opens automatically on entering free camera and closes on exit; does nothing in normal view) |
| F12 | Shutter (Steam screenshot key). While held and for ~10 frames afterward, viewfinder text and guide lines hide automatically while aspect ratio black bars remain, so screenshots match the chosen aspect ratio (crop extra black bars manually) |
| PageUp / PageDown | Select previous / next item in the panel; select slot in the preset list |
| Mouse wheel, = / - | Adjust current item; hold Shift for ×5 coarse adjustment, hold Ctrl for ×0.2 fine adjustment |
| Backspace | Reset current item to the game's value |
| I / K, J / L, U / O | Free camera: forward / back, left / right, down / up |
| Mouse / Arrow keys, Z / C | Look, roll (mouse look is paused while the REFramework menu is open; sensitivity and invert Y are in Free camera / time) |
| Shift / Ctrl | Speed up / slow down |

## Testing
- Offline test (Lua 5.4, run from the repository root): `lua tests/offline_test.lua`
- In-game self-test: mod menu → Advanced → Run self-test; results are written to `reframework/data/pragmata_camera_selftest.json`
