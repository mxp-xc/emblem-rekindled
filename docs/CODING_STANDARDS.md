# 编码与架构规范

本文档定义《纹章传说：重燃》的目录分层、依赖方向、强类型契约、UI 设计系统边界及自动化架构护栏。所有护栏规则由 `uv run er check arch`（自动并入 `uv run er check lint`）机械校验。

## 1. 分层与单向依赖边界（`ARCH-01`）

```text
game/
├── core/          无框架公共契约：领域枚举、常量、统一 JSON 校验、只读视图/结果契约
├── gameplay/      纯内存核心领域：战局与世界规则、现代寻路/AI、部署绑定、成长晋升
├── persistence/   纯存储适配：原子 JSON 读写、跨章存档编解码与摘要头、设备偏好设置
├── ui/            像素战棋设计系统：Tokens、共享贴图缓存、整数倍率 Theme、公共控件原语
├── features/      按功能聚合的表现层（tactical_map / battle / dialogue / world / menus）
└── app/           应用装配与流程协调（catalog 资源加载、coordinators 控制器、诊断探针）
```

严格单向依赖矩阵（禁止反向依赖与跨功能横向耦合）：

| 所在层 | 允许依赖 | 严格禁止 |
| --- | --- | --- |
| `game/core/` | 仅 `game/core/` | 任何上层目录、`Node`/`Control`/`SceneTree`、`FileAccess`/`DirAccess`/`ResourceLoader` |
| `game/gameplay/` | `game/core/`、`game/gameplay/` | `app/`、`features/`、`ui/`、`persistence/`、`tests/`、`Node`/`Control`、文件与资源 IO |
| `game/persistence/` | `game/core/`、`game/gameplay/`、`game/persistence/` | `app/`、`features/`、`ui/`、`tests/` |
| `game/ui/` | `game/core/`、`game/ui/` | `app/`、`features/`、`gameplay/`、`persistence/`、`tests/` |
| `game/features/<domain>/` | `game/core/`、`game/ui/`、同域 `game/features/<domain>/` | `app/`、`gameplay/`、`persistence/`、`tests/`、其他 `game/features/<other>/` |
| `game/app/catalog/` | `game/core/`、`game/gameplay/`、`game/app/catalog/` | `features/`、`ui/`、`tests/` |
| `game/app/coordinators/` | 同 `app/`（仅通过强类型 `Config` 注入依赖） | `preload("res://app/main.gd")`、兄弟协调器 `preload("res://app/coordinators/...")`、`_shell.` 穿透 |
| `game/app/` | `core/`、`gameplay/`、`persistence/`、`ui/`、`features/`、`app/` | `tests/` |

额外依赖约束（同属 `ARCH-01`）：
- 生产 GDScript 禁止声明顶层 `class_name`，所有跨文件依赖必须通过显式 `preload("res://...")` 声明，避免绕过静态分层扫描。
- 协调器层采用以 `AppShell`（`game/app/main.gd` + `game/app/shell_wiring.gd`）为中心的星型拓扑；跨协调器异步流通过强类型 `Config` 中的 `Callable`（如 `await callback.call(...)`）由 `AppShell` 编排，禁止双向持有或兄弟互调。

## 2. Python 工具链分层边界（`ARCH-02`）

- `tools/emblem_dev/paths.py`、`process.py` 为底层公共区，不反向依赖 `commands/`、`checks/`、`content/`、`qa/`、`delivery.py`、`workspace.py`。
- `checks/`、`content/`、`qa/`、`delivery.py`、`workspace.py` 不反向依赖 `commands/` 或 `cli.py`。
- `commands/` 只负责薄 CLI 参数解析与调用下层模块：单文件 ≤ 150 行、禁止定义 `class`、禁止 `commands` 间互相导入（`qa.py` 挂载子命令组除外）、禁止直接导入 `zipfile`/`gzip`/`hashlib`/`http`/`tempfile`/`shutil`。

## 3. 强类型、状态模型与错误处理底线

- **强类型 GDScript**：所有变量、参数与返回值声明显式类型；核心领域状态（阵营、回合阶段、行动状态、单位来源、AI 策略、物品效果标签）使用 `game/core/domain_enums.gd` 强类型枚举与常量，禁止散落魔法数字与未封装位掩码。
- **单一数据源校验**：JSON 数值与网格校验统一调用 `game/core/schema_checks.gd`，禁止在各文件复制 `_integer` 等校验函数；内容契约校验在投影前执行，返回结构化错误路径，且不在校验期同步 `load()` 纹理。
- **原子持久化**：`user://` 写入统一经 `game/persistence/atomic_json_file.gd` 完成临时文件写入、`flush()` 与 `rename_absolute()`，失败保留原记录。
- **结构化错误码契约（`ARCH-07`）**：所有失败结果字典（`{"ok": false, "error": ...}` 与 `SchemaChecks.failure(...)`）必须使用稳定的 `UPPER_SNAKE_CASE` 机器错误码，禁止将动态文本或中文提示拼接进 `error` 字段；面向玩家的中文提示统一在界面层按错误码映射。
- **无枚举膨胀原则**：凡可由规则或着色器运行时计算的资产（瓦片地图、地形移动代价、已行动置灰、战斗死亡爆点烟雾、无引用孤儿帧），一律运行时计算，不在生成目录预烘焙穷举。

## 4. 界面与设计系统边界（`ARCH-06`）

- 全游戏视觉样式统一消费 `game/ui/pixel_tokens.gd`、`game/ui/ui_assets.gd` 与按整数倍率 `px_scale` 缓存的 `game/ui/pixel_theme.gd`。
- `ARCH-06` 机械禁止：在 `game/ui/` 之外直接 `preload/load` `res://ui/fonts/`、在 `ui/pixel_tokens.gd` 之外硬编码 `Color("...")` 字面量、在 `ui/pixel_theme.gd` 之外直接 `StyleBoxEmpty.new()`、在 `UiAssets`/`PixelTheme`/`app/catalog/` 之外直接读取 `interface["textures"]`。
- 所有全屏与浮层界面必须接入 `SafeViewportBox` 安全区布局与 `NavigableView` 统一导航协议；独立触控按钮最小热区不低于 44–48dp，正文对比度满足 WCAG AA（≥ 4.5:1）。
- 演出时钟与重绘遵循脏帧原则：仅当逻辑 tick 推进、相机移动或交互状态变化时调用 `queue_redraw()`；不透明全屏界面覆盖时隐藏底层 `TacticalMap` 停止无效绘制。

## 5. 测试 Seam 与体积护栏（`ARCH-03` / `ARCH-04` / `ARCH-05`）

- **测试仅经公开接缝（`ARCH-03`）**：`game/tests/` 禁止跨对象访问 `._*` 私有字段/方法，禁止使用 `get("_*")`、`set("_*", ...)`、`call("_*")` 穿透私有实现。
- **禁止体积豁免（`ARCH-04`）**：`gdlintrc` 强制 `max-file-lines: 800`；生产脚本禁止使用 `# gdlint: disable=max-file-lines` 或 `max-public-methods`；模块应高内聚深化，单文件保持在可维护规模内。
- **资源与 UID 完整（`ARCH-05`）**：禁止孤儿 `.uid`/`.import` 文件；所有生产 `.gd` 脚本必须有配对 `.uid`。
- **代码注释约定**：新增文件开头简述职责与使用约定；新增类、公共函数/方法注明职责与调用约定；新增枚举成员注明取值与业务含义；重大逻辑变更上方说明动机。
