# 源码导航

先在人工源码中定位，再按 manifest 进入对应生成资源。分层依赖与护栏规则见 `docs/CODING_STANDARDS.md`。

| 目的 | 入口 |
| --- | --- |
| 公共领域枚举、常量、校验、相机 | `game/core/`（`domain_enums.gd`、`domain_constants.gd`、`schema_checks.gd`、`viewport_camera.gd`） |
| 战局聚合根、现代寻路、AI 与世界规则 | `game/gameplay/battle_session.gd`、`battle_snapshot_codec.gd`、`battle_map.gd`、`pathfinder.gd`、`tactical_ai.gd`、`world_session.gd` |
| 原子 JSON 持久化、存档摘要与设置 | `game/persistence/`（`atomic_json_file.gd`、`save_store.gd`、`settings_store.gd`） |
| 像素战棋 UI 设计系统与共享控件原语 | `game/ui/`（`pixel_tokens.gd`、`ui_assets.gd`、`pixel_theme.gd`、`navigable_view.gd`、`layout/`、`primitives/`、`feedback/`、`exchange_screen.gd`） |
| 应用壳、章节目录与流程协调器 | `game/app/main.gd`、`shell_wiring.gd`、`diagnostic_snapshot.gd`、`game/app/catalog/`（含 `battle_projector.gd`）、`game/app/coordinators/`、`game/app/playtest_probe.gd` |
| 战场棋盘、范围高亮、HUD 与行动菜单 | `game/features/tactical_map/`（`tactical_map.gd`、`map_hud.gd`、`unit_menu.gd`、`item_actions.gd`、`target_selection.gd`、`unit_information.gd`） |
| 世界大地图与整备商店界面 | `game/features/world/`（`world_map_screen.gd`、`world_map_canvas.gd`、`inventory_screen.gd`、`inventory_transactions.gd`） |
| 标题、档槽、指挥官与系统菜单 | `game/features/menus/`（`title_screen.gd`、`save_slot_screen.gd`、`commander_screen.gd`、`game_menu.gd`） |
| 序章、过场叙事、路线选择与章末统计 | `game/features/dialogue/cutscene_player.gd` |
| 独立战斗运行时模拟、舞台与行动反馈 | `game/features/battle/`（`battle_simulator.gd`、`battle_scene_view.gd`、`map_presentation_director.gd`、`action_feedback.gd`、`growth_summary.gd`） |
| 章节注册与内容入口 | `game/content/chapters.json`、`game/content/chapter_1/chapter.json` |
| 黑盒行为测试与公共夹具 | `game/tests/test_*.gd`、`game/tests/support/` |
| 工具命令与架构护栏 | `uv run er --help`、`uv run er check arch`、`uv run er workspace --help` |
| 工具 CLI 与业务模块 | `tools/emblem_dev/cli.py` 组装 `commands/` 薄 CLI 入口；共用能力位于 `checks/`、`content/`（含 `native_sampler.py`）、`qa/`（含 `web_bridge.py`）、`delivery.py`、`workspace.py` |
| 工具配套资源与行为测试 | `tools/resources/content/`（Java）、`godot/`、`web/`；`tests/tools/`；共用路径见 `tools/emblem_dev/paths.py` |
| 跨关公共 Android QA、fixture/case 接入 | `uv run er qa android`，保护契约见 `docs/agents/verification.md` |
| Web 真实输入与完整存储保护 | `tools/resources/web/chapter_web_harness.js`、`chapter_storage_api.js`、`chapter_storage_codec.js`；证据服务入口 `uv run er qa web-bridge` |

路径以实际目录为准；找不到时先列出目标目录，避免猜测文件名。
素材路径从 `chapter.json` 的对应 manifest 追踪；生成 JSON/图片不是默认搜索范围。
扩关、改图或修改资源清理前，阅读 `docs/development.md` 的“章内共享图片与改图”；
公共图片归章级 `shared` 所有，生命周期分桶图集归 `generated/atlas` 所有，瓦片集归 `generated/tileset.json` 所有，共享逻辑从 `tools/emblem_dev/content/assets.py` 进入。
扩展关卡配置、队伍部署或章级表现库时，阅读 `docs/design/chapter-content.md`；
其中区分选定设计与已落地行为，实施状态以关联 issue 为准。

新增跨关平台 case 或维护公共驱动时，从上述 `tools/emblem_dev/qa/` 与 `tools/resources/web/` 入口复用能力；
关卡差异由显式选择的 case 模块及 `fixtures.json` / `manifest.json` 提供。
Android case 模块导出 `CASES`（名称到接收 flow 的函数），可选导出继承公共 `Flow` 的同名类；
CLI 只加载测试人员指定的可信模块。批次使用新的输出目录，证据、视频与截图继续存 `temp/`。
Web 存储 API 的 `preserveStorage` 要求 `stop` 回调在备份前和恢复前停止游戏写入，
同时保留当前 origin 的存储 API 可用；`persistBackup` 必须将完整快照写入新的
`backup.json` 并从证据服务读回其内容，验证一致后才进入 `run`，退出时恢复并核对原记录。
这三个 Web 模块可以按相对路径导入。harness 的浏览器操作契约见
`docs/agents/verification.md`；具体客户端的接口映射由执行环境提供。
公共入口不依赖 `temp/code/` 的历史脚本，旧批次作为证据保留。

```sh
rg --files game/core game/gameplay game/persistence game/ui game/features game/app -g '*.gd'
rg -n 'symbol' game/app game/gameplay game/features game/ui -g '*.gd'
```

搜索大型生成文件或 minified JS 时用 `uv run er source-context <file> <needle>` 输出有限字符片段，
而不是输出整行。需要完整分析产物时保存到临时文件，向会话只返回结论与定位。
Web 资源位于 `build/web/<buildId>/`，以 `build/web/build-info.json` 中的 `buildId` 定位。
