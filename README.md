# PRAGMATA Camera Mod

PRAGMATA 的相机 / 拍照模式，基于 [REFramework](https://github.com/praydog/REFramework) 的 Lua 脚本。

## 安装
1. 把 REFramework 的 `dinput8.dll` 放到游戏目录。
2. 把本仓库的 `reframework/autorun/pragmata_camera.lua` 复制到游戏目录下的 `reframework/autorun/`。
3. 进游戏按 `Insert` → Script Generated UI → **PRAGMATA Camera**。

## 功能
- 视角 FOV（偏移 / 绝对值）、相机位置与旋转偏移、荷兰角、近 / 远裁剪面
- 自由相机，可暂停游戏、调游戏速度
- 隐藏 HUD；自由相机下自动隐藏 HUD。黑屏淡入淡出、系统对话框（`ui0xxx`）和菜单（`ui5xxx`，如暂停菜单）不会被隐藏；如果某个菜单也跟着消失了，把它的名字模式加进脚本里的 `HUD_KEEP`
- 隐藏角色：扫描附近带动画的对象，可逐个勾选隐藏，或一键隐藏最近的角色（通常是主角）。网格用 Enabled 关闭，发丝头发（`via.render.Strands`）不认 Enabled，改用透明度 0 隐藏
- 保存机位：最多 10 个自由相机视角，可随时跳回
- 后处理开关（景深、动态模糊、镜头光晕、镜头畸变、雾）
- 渲染参数编辑：直接调相机后处理组件的浮点和布尔参数（如景深对焦距离、曝光），带 `*` 的是被覆盖的值
  - 景深参数只在游戏图形设置里开了"景深"时才有效果（`config.ini` 里 `DepthOfField=ON`）
  - 参数是从组件反射出来的全量列表，个别开关渲染器并不读（例如 `ToneMapping.TonemapEnable`），改了没反应属正常

所有改动只在渲染这一帧内生效，渲染完立即还原，游戏自身的相机逻辑看不到这些改动。

## 热键
| 键 | 作用 |
|---|---|
| F6 | 开关 mod |
| F7 | 自由相机 |
| F8 | 隐藏 HUD |
| F9 | 隐藏镜头前最近的角色（通常是主角）；已有隐藏时改为全部显示。切换场景后隐藏会自动失效 |
| F10 | 暂停游戏 |
| I / K、J / L、U / O | 自由相机 前后、左右、下上 |
| 方向键、Z / C | 视角、翻滚 |
| Shift / Ctrl | 加速 / 减速 |

## 测试
- 离线测试（Lua 5.4，在仓库根目录运行）：`lua tests/offline_test.lua`
- 游戏内自检：mod 菜单 → Advanced → Run self-test，结果写在 `reframework/data/pragmata_camera_selftest.json`
