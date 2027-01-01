# 应用顶层装配壳（AppShell，星型协调器拓扑）。
# 负责持久界面树装配、强类型协调器注入、换关原地重绑（不销毁重建 17 棵子树）、
# 高层开战与胜负切换编排、共享 UiAssets/主题与安全区管理，以及 DiagnosticSnapshot 只读接缝。
extends Control

const BuildIdentity = preload("res://app/build_identity.gd")
const DiagnosticSnapshot = preload("res://app/diagnostic_snapshot.gd")
const ShellWiring = preload("res://app/shell_wiring.gd")
const ChapterRegistry = preload("res://app/catalog/chapter_registry.gd")
const ChapterSession = preload("res://app/catalog/chapter_session.gd")
const BattleStageBinder = preload("res://app/catalog/battle_stage_binder.gd")
const BattleDirector = preload("res://app/coordinators/battle_director.gd")
const TacticalController = preload("res://app/coordinators/tactical_controller.gd")
const UiInputRouter = preload("res://app/coordinators/ui_input_router.gd")
const WorldController = preload("res://app/coordinators/world_controller.gd")
const PlaytestProbe = preload("res://app/playtest_probe.gd")
const Enums = preload("res://core/domain_enums.gd")
const ViewportCamera = preload("res://core/viewport_camera.gd")
const BattleSession = preload("res://gameplay/battle_session.gd")
const SaveStore = preload("res://persistence/save_store.gd")
const SettingsStore = preload("res://persistence/settings_store.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")
const FloatingNumber = preload("res://ui/feedback/floating_number.gd")
const PhaseBanner = preload("res://ui/feedback/phase_banner.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")
const ActionFeedback = preload("res://features/battle/action_feedback.gd")
const BattleSceneView = preload("res://features/battle/battle_scene_view.gd")
const MapPresentationDirector = preload("res://features/battle/map_presentation_director.gd")
const CutscenePlayer = preload("res://features/dialogue/cutscene_player.gd")
const CommanderScreen = preload("res://features/menus/commander_screen.gd")
const GameMenu = preload("res://features/menus/game_menu.gd")
const SaveSlotScreen = preload("res://features/menus/save_slot_screen.gd")
const TitleScreen = preload("res://features/menus/title_screen.gd")
const BattleStatusBar = preload("res://features/tactical_map/battle_status_bar.gd")
const ItemActions = preload("res://features/tactical_map/item_actions.gd")
const MapHud = preload("res://features/tactical_map/map_hud.gd")
const TacticalMap = preload("res://features/tactical_map/tactical_map.gd")
const TargetSelection = preload("res://features/tactical_map/target_selection.gd")
const UnitInformation = preload("res://features/tactical_map/unit_information.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const WorldInventoryScreen = preload("res://features/world/inventory_screen.gd")
const WorldMapScreen = preload("res://features/world/world_map_screen.gd")

var content: Dictionary = {}
var battle: BattleSession
var battle_stage_binder: BattleStageBinder
var save_store: SaveStore = SaveStore.new()
var settings_store: SettingsStore = SettingsStore.new()
var ui_assets: UiAssets = UiAssets.new()
var settings: Dictionary = {"volume": 0.45, "music_enabled": false}
var busy: bool = false
var battle_field_active: bool = false
var music_started: bool = false

# 协调器实例（星型拓扑，仅由 AppShell 持有并编排）
var input_router: UiInputRouter
var tactical: TacticalController
var battle_director: BattleDirector
var world: WorldController

# 持久化表现层节点（换关仅原地重绑数据，不销毁重建）
var map: TacticalMap
var map_hud: MapHud
var battle_status_bar: BattleStatusBar
var menu_button: Button
var unit_panel: UnitMenu
var unit_information: UnitInformation
var item_actions: ItemActions
var exchange_screen: ExchangeScreen
var target_selection: TargetSelection
var battle_view: BattleSceneView
var action_feedback: ActionFeedback
var map_presenter: MapPresentationDirector
var phase_banner: PhaseBanner
var floating_number: FloatingNumber
var title_screen: TitleScreen
var world_map_screen: WorldMapScreen
var cutscene_player: CutscenePlayer
var opening_commander: CommanderScreen
var save_slots: SaveSlotScreen
var world_inventory_screen: WorldInventoryScreen
var menu_layer: GameMenu
var player := AudioStreamPlayer.new()

var _safe_area: Rect2 = Rect2()
var _overlay_area: Rect2 = Rect2()
var _full_screen_menu: bool = false
var _application_paused: bool = false
var _assist_env_override: bool = false
var _px_scale: int = 3
var _theme_builder: PixelTheme = PixelTheme.new()
var _last_suspend_sig: String = ""


func _ready() -> void:
	Engine.time_scale = 1.0
	BuildIdentity.publish()
	_apply_fallback_theme()
	var chapter_path: String = ChapterRegistry.default_chapter_path()
	var loaded: Dictionary = ChapterSession.new().open(chapter_path)
	if not loaded["ok"]:
		push_error(str(loaded["error"]))
		var err_lbl := Label.new()
		err_lbl.text = "关卡资源无法加载\n请检查游戏文件后重试。"
		err_lbl.add_theme_font_size_override("font_size", 28)
		err_lbl.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
		add_child(err_lbl)
		return
	content = loaded["content"]
	battle = loaded["battle"]
	ui_assets.bind_content(content)
	battle_stage_binder = BattleStageBinder.new(content, battle.battle_map)
	_assist_env_override = SettingsStore.is_assist_env_enabled()
	var restored: Dictionary = settings_store.read()
	if restored["ok"]:
		settings = restored["settings"]
	_refresh_theme()
	_build_interface()
	_setup_audio()
	if not restored["ok"]:
		_report_storage_error(restored)
		set_menu_visible(true)
	resized.connect(layout_all)
	show_title()
	layout_all()
	_setup_probe()


func _process(delta: float) -> void:
	if world != null:
		world.tick(delta, _application_paused)


func _input(event: InputEvent) -> void:
	if input_router != null:
		input_router.handle_input(event)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST and is_node_ready():
		input_router.handle_system_back()
	elif what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_application_paused = true
		player.stream_paused = true
	elif what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_application_paused = false
		if music_started and bool(settings["music_enabled"]) and player.stream_paused:
			player.stream_paused = false


# 切关或读档时原地重绑持久 UI 树与核心会话（同步重绑全部协调器引用，零陈旧状态）。
func adopt_content(next_content: Dictionary, next_battle: BattleSession = null) -> void:
	tactical.reset_selection()
	input_router.reset()
	content = next_content
	battle = next_battle if next_battle != null else BattleSession.new(content, Callable(), false)
	ui_assets.bind_content(content)
	battle_stage_binder.rebind(content, battle.battle_map)
	_rebind_coordinators()
	_refresh_theme()
	apply_assistance()
	_rebind_interface()
	sync_map_state()
	layout_all()
	_update_music_button()


# 统一锁定或解锁战场交互（收口 busy、菜单按钮、地图选择与选中状态清理）。
func set_battlefield_locked(locked: bool, reset_selection: bool = false) -> void:
	busy = locked
	menu_button.disabled = locked
	map.selection_enabled = not locked
	if locked:
		tactical.choosing_destination = false
		if reset_selection:
			map.cancel_gesture()
			tactical.reset_selection()
	sync_battle_status()


# 统一编排新开局、推进下一关与世界遭遇战的开场切换、镜头准备与开场剧情。
func enter_battle_opening(
	opened: Dictionary, initial_zoom: bool = false, play_new_game_intro: bool = false
) -> bool:
	adopt_content(opened["content"], opened["battle"])
	busy = true
	battle_field_active = true
	title_screen.hide()
	world_map_screen.leave_world()
	map_hud.hide()
	battle_status_bar.hide()
	menu_button.hide()
	map.selected = Vector2i(-1, -1)
	map.set_movement_field({})
	map.set_units(battle.snapshot()["units"])
	map.clear_presentation()
	map.prepare_opening(content["story"]["initialBattlePresentation"])
	input_router.sync_map_occlusion()
	if initial_zoom:
		var fill_height: float = (
			map.view.viewport_size.y / (float(ViewportCamera.TILE_PIXELS) * map.view.grid_size.y)
		)
		map.set_zoom(maxf(3.0, fill_height))
	if play_new_game_intro:
		await cutscene_player.play(content["story"]["sequences"]["newGame"])
	change_music("music")
	return await battle_director.play_opening()


# 战局胜利结算后的唯一收口：累计游玩时长、播放章末评定并切换至世界大地图。
func handle_battle_outcome(completed: Dictionary, encounter: bool) -> void:
	save_store.clear_suspend()
	var progress: Dictionary = completed["progress"].duplicate(true)
	var minutes: int = world.play_minutes()
	if minutes >= 0:
		progress["elapsedMinutes"] = minutes
	if progress.get("chapterCompleted", false) and not encounter:
		battle_field_active = false
		input_router.sync_map_occlusion()
		await world.present_chapter_result(progress, true)
	if encounter:
		var previous: Dictionary = ChapterSession.new().completed_content(
			content["entry"]["chapterPath"], progress
		)
		if not previous["ok"]:
			push_error(str(previous))
			await cutscene_player.show_notice("遭遇战结算无法加载世界，原存档已保留。", "回到标题")
			show_title()
			return
		adopt_content(previous["content"])
	await world.show_completed_progress(progress, not encounter)


# 将最新地图瓦片状态（如开箱变化）同步到 TacticalMap 与 MapHud。
func sync_map_state() -> void:
	var state: Dictionary = battle.map_state()
	map.set_map_state(state)
	map_hud.set_map_state(state)


# 判断当前是否已解锁辅助模式（持久化开关或调试环境 EMBLEM_ASSIST 覆盖任一生效）。
func is_assistance_unlocked() -> bool:
	return bool(settings.get("assist_unlocked", false)) or _assist_env_override


# 将玩家辅助选项（经验共享/升级全属性/无限行动）应用至当前战局会话；未解锁时全部停用。
func apply_assistance() -> void:
	var unlocked: bool = is_assistance_unlocked()
	battle.share_experience = unlocked and bool(settings.get("share_experience", false))
	battle.full_growth = unlocked and bool(settings.get("full_growth", false))
	battle.infinite_action = unlocked and bool(settings.get("infinite_action", false))
	if battle.infinite_action and map != null and battle_field_active:
		map.set_units(battle.snapshot()["units"])


# 切换背景音乐曲目（兼容 AudioStreamMP3 与 AudioStreamOggVorbis 循环设置）。
func change_music(kind: String) -> void:
	var stream: AudioStream = load(str(content["entry"][kind]))
	if player.stream == stream:
		return
	var should_loop: bool = kind not in ["victoryMusic", "defeatMusic"]
	if stream is AudioStreamMP3 or stream is AudioStreamOggVorbis:
		stream.loop = should_loop
	player.stream = stream
	if music_started and bool(settings["music_enabled"]):
		player.play()


# 首次用户手势后解锁并播放背景音乐（满足浏览器自动播放策略）。
func unlock_music() -> void:
	if not bool(settings["music_enabled"]):
		return
	if player.stream_paused:
		player.stream_paused = false
	if not player.playing:
		player.play()
	music_started = true
	_update_music_button()


# 切换回标题界面，重置世界状态并隐藏底层战场与所有浮层。
func show_title() -> void:
	busy = true
	battle_field_active = false
	_last_suspend_sig = ""
	world.clear_world_state()
	world_map_screen.leave_world()
	for screen: Control in [
		cutscene_player,
		opening_commander,
		map_hud,
		battle_status_bar,
		menu_button,
		unit_panel,
		unit_information,
		item_actions,
		exchange_screen,
		target_selection,
		save_slots,
		world_inventory_screen
	]:
		screen.hide()
	title_screen.refresh_continue(save_store.has_save())
	title_screen.refresh_suspend(save_store.has_suspend())
	title_screen.show()
	input_router.sync_map_occlusion()
	change_music("titleMusic")
	layout_overlays(true)


# 从标题页开启全新战役，播放开场序章、首关剧情并进入玩家首回合。
func start_new_game() -> void:
	if not title_screen.visible or title_screen.prologue.visible:
		return
	var first: Dictionary = ChapterSession.new().open(
		content["entry"]["chapterPath"], "", {"new": true}
	)
	if not first["ok"]:
		push_error(str(first["error"]))
		title_screen.show_message("首关资源无法读取，当前记录已保留。")
		return
	unlock_music()
	world.clear_world_state()
	world.set_played_seconds(0.0)
	if not await enter_battle_opening(first, true, true):
		return
	resume_battle(battle)


# 标题页继续进度快捷入口（转发至 WorldController 读档水合）。
func load_game() -> void:
	await world.load_continue_game()


# 切入可操作的玩家战局态，聚焦主角并恢复战场 HUD 与菜单按钮。
func resume_battle(restored_battle: BattleSession) -> void:
	battle = restored_battle
	battle_stage_binder.rebind(content, battle.battle_map)
	_rebind_coordinators()
	sync_map_state()
	apply_assistance()
	tactical.reset_selection()
	set_battlefield_locked(false, false)
	battle_field_active = true
	for screen: Control in [
		title_screen,
		cutscene_player,
		opening_commander,
		menu_layer,
		unit_panel,
		unit_information,
		item_actions,
		exchange_screen,
		target_selection,
		save_slots,
		world_inventory_screen
	]:
		screen.hide()
	world_map_screen.leave_world()
	map.clear_presentation()
	map.set_movement_field({})
	map.selected = Vector2i(-1, -1)
	map.set_units(battle.snapshot()["units"])
	input_router.sync_map_occlusion()
	var hero_id: int = map.focus_hero(false)
	var hero: Dictionary = battle.unit(hero_id)
	if not hero.is_empty():
		map_hud.present(Vector2i(int(hero["x"]), int(hero["y"])), hero)
	map_hud.show()
	menu_button.show()
	sync_battle_status()
	change_music("music")
	layout_overlays(true)


# 打开或关闭系统主菜单/设置浮层。
func set_menu_visible(value: bool) -> void:
	map.cancel_gesture()
	unit_panel.hide()
	if value:
		var view_settings: Dictionary = {}
		if battle_field_active and not title_screen.visible and not world_map_screen.visible:
			var minimum: float = map.view.minimum_zoom()
			view_settings = {
				"minimum": minimum, "maximum": maxf(6.0, minimum), "value": map.view.zoom
			}
		menu_layer.present(
			not busy and battle.can_save(),
			title_screen.visible,
			battle.command_configuration(),
			view_settings,
			save_store.has_save()
		)
	else:
		menu_layer.hide()
	unlock_music()
	layout_all()


# 响应视口尺寸与移动安全区变更，统一刷新安全区、像素主题倍率与所有界面排布。
func layout_all() -> void:
	if map == null or title_screen == null or save_slots == null or world_inventory_screen == null:
		return
	var safe := Rect2(Vector2.ZERO, size)
	if OS.has_feature("android") or OS.has_feature("ios"):
		var area := DisplayServer.get_display_safe_area()
		var screen := Vector2(DisplayServer.screen_get_size())
		if screen.x > 0.0 and screen.y > 0.0:
			safe = Rect2(Vector2(area.position) * size / screen, Vector2(area.size) * size / screen)
	if _safe_area != safe:
		input_router.cancel_pressed_pointers()
	_safe_area = safe
	var next_scale: int = PixelTokens.integer_scale(safe)
	if next_scale != _px_scale:
		_px_scale = next_scale
		_refresh_theme()
	title_screen.set_safe_area(safe)
	save_slots.set_safe_area(safe)
	world_map_screen.set_safe_area(safe)
	world_inventory_screen.set_safe_area(safe)
	world_inventory_screen.position = safe.position
	world_inventory_screen.size = safe.size
	phase_banner.set_safe_area(safe)
	opening_commander.set_safe_area(safe)
	var hud_h: float = maxf(52.0, 45.0 * minf(safe.size.x / 240.0, safe.size.y / 320.0))
	var bottom_bleed: float = maxf(0.0, size.y - safe.end.y)
	map_hud.set_bottom_bleed(bottom_bleed)
	map_hud.size = Vector2(safe.size.x, hud_h + bottom_bleed)
	map_hud.position = Vector2(safe.position.x, safe.end.y - hud_h)
	var bar_h: float = BattleStatusBar.preferred_height(safe)
	var play_top: float = (safe.position.y + bar_h) if battle_field_active else 0.0
	var play_h: float = maxf(1.0, ((safe.end.y - hud_h) if map_hud.visible else size.y) - play_top)
	map.set_play_area(Rect2(Vector2(safe.position.x, play_top), Vector2(safe.size.x, play_h)))
	var btn_h: float = maxf(PixelTokens.MIN_TOUCH_PX, bar_h - 4.0)
	menu_button.add_theme_font_size_override("font_size", PixelTokens.font_size("body", _px_scale))
	menu_button.add_theme_constant_override("icon_max_width", 22)
	menu_button.size = Vector2(maxf(98.0, menu_button.get_combined_minimum_size().x + 12.0), btn_h)
	menu_button.position.y = safe.position.y + floorf((bar_h - btn_h) * 0.5)
	layout_overlays(true)


# 将叠加浮层与棋盘实际渲染内容区域对齐（含单位操作菜单贴靠）。
func layout_overlays(force: bool = false) -> void:
	if cutscene_player == null or menu_layer == null:
		return
	var safe: Rect2 = _safe_area if _safe_area.has_area() else Rect2(Vector2.ZERO, size)
	var rendered: Rect2 = map.content_rect()
	if not rendered.has_area():
		rendered = safe
	var area := Rect2(rendered.position.x, safe.position.y, rendered.size.x, safe.size.y)
	var full_screen: bool = title_screen.visible or world_map_screen.visible
	if tactical.selected_unit >= 0:
		var actor: Dictionary = battle.unit(tactical.selected_unit)
		if not actor.is_empty():
			unit_panel.place_near(
				Rect2(
					map.view.screen_at(Vector2(int(actor["x"]), int(actor["y"]))),
					Vector2.ONE * ViewportCamera.TILE_PIXELS * map.view.zoom
				),
				rendered.grow(-8.0)
			)
	if not force and area == _overlay_area and full_screen == _full_screen_menu:
		return
	_overlay_area = area
	_full_screen_menu = full_screen
	map_hud.position.x = area.position.x
	map_hud.size.x = area.size.x
	battle_status_bar.set_content_area(area, BattleStatusBar.preferred_height(safe), safe.position.y)
	menu_button.position.x = area.end.x - menu_button.size.x - 8.0
	for screen: Control in [
		unit_information, item_actions, exchange_screen, target_selection, battle_view
	]:
		screen.position = area.position
		screen.size = area.size
	cutscene_player.set_battle_area(area, safe)
	action_feedback.set_content_area(area)
	map_presenter.set_content_area(area)
	menu_layer.set_safe_rect(safe if full_screen else area)


# 解析单位头像或地图精灵紧包围盒图标（统一经 UiAssets 与 PixelTheme 零 GPU 回读缓存）。
func resolve_unit_portrait(actor: Dictionary) -> Texture2D:
	var uid: int = int(actor["id"])
	var tex: Texture2D = ui_assets.portrait_for_unit(uid, battle.commander_id)
	if tex != null:
		return tex
	var anim: Dictionary = content["mapAnimations"]["units"].get(str(uid), {})
	if not anim.is_empty() and not anim["frames"].is_empty():
		return PixelTheme.sprite_icon(load(str(anim["frames"][0]["texture"])))
	return null


# 同步战场顶部状态胶囊（回合/未行动数/警戒区状态），并按需同步独立中断续玩槽。
func sync_battle_status() -> void:
	if battle_status_bar == null or battle == null or tactical == null:
		return
	var modal: bool = target_selection.visible or item_actions.visible or exchange_screen.visible
	var active: bool = battle_field_active and not busy and map_hud.visible and not modal
	battle_status_bar.visible = active
	menu_button.visible = active
	map_hud.set_danger_active(tactical.danger_zone_enabled, active)
	if not active:
		return
	tactical.refresh_danger_zone(false)
	var readiness: Dictionary = battle.turns.readiness()
	battle_status_bar.present(readiness)
	if world == null or not battle.can_save():
		return
	var snap_hash: int = JSON.stringify(battle.snapshot()["units"]).hash()
	var cfg: Dictionary = battle.command_configuration()
	var sig: String = (
		"%s:%d:%d:%d:%d:%d"
		% [
			str(content.get("entry", {}).get("chapterPath", "")),
			int(readiness.get("round", 0)),
			battle.phase,
			snap_hash,
			int(cfg.get("commander", -1)),
			int(cfg.get("policy", 0)),
		]
	)
	if sig != _last_suspend_sig:
		_last_suspend_sig = sig
		var bname: String = str(content.get("story", {}).get("battleName", {}).get("text", ""))
		var saved: Dictionary = save_store.write_suspend(battle, bname, world.play_minutes())
		if not saved.get("ok", false):
			push_error("Suspend save failed: " + str(saved))


# 在棋盘上实时预览指挥官战旗与受增益友军的阵线联结（空字典时清空）。
func preview_commander_overlay(cfg: Dictionary) -> void:
	if map == null or battle == null:
		return
	var overlay: Dictionary = (
		battle.turns.commander_preview(int(cfg["commander"]), int(cfg.get("policy", 0)))
		if cfg.has("commander")
		else {}
	)
	map.set_danger_zone(null, null, overlay)


# 返回当前关卡逻辑帧时长（秒）。
func get_tick_seconds() -> float:
	return float(content["timing"]["tickMillis"]) / 1000.0


# 公开只读诊断快照接缝（委托 DiagnosticSnapshot.capture，零私有字段穿透）。
func diagnostic_snapshot() -> Dictionary:
	return DiagnosticSnapshot.capture(self)


func _apply_fallback_theme() -> void:
	theme = Theme.new()
	theme.default_font = PixelTheme.FONT
	theme.default_font_size = 24
	theme.set_color("font_color", "Label", PixelTokens.TEXT_PRIMARY)
	theme.set_color("font_color", "Button", PixelTokens.TEXT_PRIMARY)


func _refresh_theme() -> void:
	if not content.is_empty():
		theme = _theme_builder.create(content["interface"], "", _px_scale)


func _build_interface() -> void:
	apply_assistance()
	_build_battlefield_nodes()
	_build_overlay_nodes()
	ShellWiring.build_coordinators(self)
	ShellWiring.connect_signals(self, _on_menu_intent)
	_rebind_coordinators()
	_rebind_interface()


func _mount(node: Control, node_name: String = "") -> Control:
	if not node_name.is_empty():
		node.name = node_name
	add_child(node)
	return node


func _build_battlefield_nodes() -> void:
	map = _mount(TacticalMap.new(), "TacticalMap") as TacticalMap
	map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	map_hud = _mount(MapHud.new(), "MapHud") as MapHud
	battle_status_bar = _mount(BattleStatusBar.new(), "BattleStatusBar") as BattleStatusBar
	menu_button = _mount(Button.new()) as Button
	menu_button.text = "设置"
	menu_button.focus_mode = Control.FOCUS_NONE
	menu_button.flat = true
	menu_button.icon_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	menu_button.icon = load("res://ui/icons/settings.svg")
	menu_button.expand_icon = false
	menu_button.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	menu_button.add_theme_constant_override("h_separation", 6)
	for st: String in ["normal", "hover", "pressed", "focus"]:
		menu_button.add_theme_stylebox_override(st, PixelTheme.empty_box(8.0, 4.0))
	unit_panel = _mount(UnitMenu.new(), "UnitStatus") as UnitMenu
	unit_information = _mount(UnitInformation.new()) as UnitInformation
	item_actions = _mount(ItemActions.new(), "ItemActions") as ItemActions
	exchange_screen = _mount(ExchangeScreen.new(), "ExchangeScreen") as ExchangeScreen
	target_selection = _mount(TargetSelection.new(), "TargetSelection") as TargetSelection
	battle_view = _mount(BattleSceneView.new(), "BattleView") as BattleSceneView
	action_feedback = _mount(ActionFeedback.new(), "ActionFeedback") as ActionFeedback
	map_presenter = _mount(MapPresentationDirector.new(), "MapPresentationDirector")
	floating_number = _mount(FloatingNumber.new(), "FloatingNumber") as FloatingNumber
	phase_banner = _mount(PhaseBanner.new(), "PhaseBanner") as PhaseBanner


func _build_overlay_nodes() -> void:
	title_screen = _mount(TitleScreen.new(), "TitleScreen") as TitleScreen
	world_map_screen = _mount(WorldMapScreen.new(), "WorldMapScreen") as WorldMapScreen
	cutscene_player = _mount(CutscenePlayer.new(), "CutscenePlayer") as CutscenePlayer
	opening_commander = _mount(CommanderScreen.new(), "OpeningCommander") as CommanderScreen
	menu_layer = _mount(GameMenu.new()) as GameMenu
	save_slots = _mount(SaveSlotScreen.new(), "SaveSlots") as SaveSlotScreen
	world_inventory_screen = _mount(WorldInventoryScreen.new(), "WorldInventory")
	for screen: Control in [
		world_inventory_screen,
		unit_information,
		item_actions,
		exchange_screen,
		target_selection,
		battle_view
	]:
		screen.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)


func _rebind_coordinators() -> void:
	tactical.rebind(content, battle)
	battle_director.rebind(content, battle)
	world.rebind(content, battle)


func _rebind_interface() -> void:
	map.setup(content, ui_assets)
	map.set_units(battle.snapshot()["units"])
	map_hud.setup(content, "", ui_assets)
	unit_panel.setup(content, ui_assets)
	unit_information.setup(content, ui_assets)
	item_actions.setup(content, ui_assets)
	exchange_screen.setup(content, ui_assets)
	target_selection.setup(content, ui_assets)
	battle_view.setup(content, battle_stage_binder, ui_assets)
	action_feedback.setup(content, map, map_hud, ui_assets)
	map_presenter.setup(content, map, map_hud, ui_assets)
	phase_banner.bind_assets(ui_assets)
	title_screen.setup(content, save_store.has_save(), ui_assets)
	world_map_screen.setup(content, ui_assets)
	opening_commander.setup(content, ui_assets)
	cutscene_player.setup(content, map, _run_opening_commander_modal, ui_assets)
	menu_layer.setup(content, settings, ui_assets)
	menu_layer.set_build_id(str(BuildIdentity.current().get("buildId", "development")))
	menu_layer.set_assistance_unlocked(is_assistance_unlocked())
	world_map_screen.set_assistance_unlocked(is_assistance_unlocked())
	save_slots.setup(content, ui_assets)
	world_inventory_screen.setup(content, ui_assets)
	for screen: Control in [
		world_inventory_screen,
		unit_information,
		item_actions,
		exchange_screen,
		target_selection,
		battle_view,
	]:
		screen.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)


func _run_opening_commander_modal(configuration: Dictionary) -> Dictionary:
	opening_commander.present(configuration, "开始战斗", false)
	var chosen: Dictionary = await opening_commander.confirmed
	opening_commander.hide()
	return chosen


func _setup_audio() -> void:
	var stream: AudioStream = load(str(content["entry"]["titleMusic"]))
	if stream is AudioStreamMP3 or stream is AudioStreamOggVorbis:
		stream.loop = true
	player.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	player.stream = stream
	player.volume_linear = float(settings["volume"])
	add_child(player)
	if not OS.has_feature("web") and bool(settings["music_enabled"]):
		unlock_music()
	_update_music_button()


func _setup_probe() -> void:
	var probe := PlaytestProbe.new()
	add_child(probe)
	var diagnostic: Dictionary = probe.setup(self)
	if not diagnostic["ok"]:
		push_warning(str(diagnostic["error"]))
	if not diagnostic.get("enabled", false):
		probe.queue_free()


func _on_menu_intent(kind: String, details: Dictionary) -> void:
	match kind:
		"end_turn":
			await battle_director.end_turn()
		"close":
			set_menu_visible(false)
		"save":
			world.save_battle()
		"load":
			await world.load_saved_progress()
		"return_title":
			menu_layer.hide()
			show_title()
		"music":
			_toggle_music()
		"battle_anim_cycle":
			var modes: Array[String] = SettingsStore.BATTLE_ANIM_MODES
			var idx: int = modes.find(str(settings.get("battle_animation_mode", "full")))
			var next_mode: String = modes[(idx + 1) % modes.size()]
			settings["battle_animation_mode"] = next_mode
			menu_layer.set_battle_anim_mode(next_mode)
			_save_settings()
		"turn_pace_toggle":
			settings["fast_enemy_turn"] = not bool(settings.get("fast_enemy_turn", false))
			menu_layer.set_turn_pace(bool(settings["fast_enemy_turn"]))
			_save_settings()
		"volume":
			settings["volume"] = float(details["value"])
			player.volume_linear = float(details["value"])
			if bool(details.get("commit", true)):
				_save_settings()
		"game_speed":
			if menu_layer.page == "speed" and details.get("value") in GameMenu.GAME_SPEEDS:
				Engine.time_scale = float(details["value"])
				menu_layer.set_game_speed(Engine.time_scale)
				menu_layer.show_page("settings")
		"unlock_assistance":
			_set_assistance_unlocked(true)
		"disable_assistance":
			_set_assistance_unlocked(false)
		"assistance_toggle":
			_toggle_assistance(details)
		"restore_actions":
			_handle_restore_actions()
		"overview":
			map.show_overview()
			set_menu_visible(false)
		"fit_map":
			map.fit_to_viewport()
			set_menu_visible(false)
		"zoom":
			map.set_zoom(float(details["value"]))
		"assisted_victory":
			await _handle_assisted_victory()
		"commander_preview":
			preview_commander_overlay(details)
		"commander_commit":
			preview_commander_overlay({})
			var policy: int = int(details["policy"])
			var res: Dictionary = battle.configure_commander(
				int(details["commander"]),
				(policy & Enums.CommandPolicy.FOLLOW) != 0,
				(policy & Enums.CommandPolicy.DEFEND) != 0
			)
			if res["ok"]:
				sync_battle_status()
				set_menu_visible(true)
			else:
				push_error("Commander configuration failed: " + str(res))


func _toggle_music() -> void:
	settings["music_enabled"] = not bool(settings["music_enabled"])
	if bool(settings["music_enabled"]):
		unlock_music()
	else:
		player.stream_paused = true
	_update_music_button()
	_save_settings()


func _commit_settings_patch(patch: Dictionary) -> bool:
	var updated: Dictionary = settings.merged(patch, true)
	var saved: Dictionary = settings_store.write(updated)
	if not saved["ok"]:
		_report_storage_error(saved)
		return false
	settings = updated
	return true


func _set_assistance_unlocked(unlocked: bool) -> void:
	if is_assistance_unlocked() == unlocked:
		return
	if not _commit_settings_patch(SettingsStore.assistance_unlock_patch(unlocked)):
		return
	if not unlocked:
		_assist_env_override = false
	apply_assistance()
	menu_layer.set_assistance(settings)
	menu_layer.set_assistance_unlocked(unlocked)
	world_map_screen.set_assistance_unlocked(unlocked)
	menu_layer.set_notice("已开启辅助功能。" if unlocked else "已关闭辅助功能。", true)


func _can_run_battle_assistance(expected_page: String) -> bool:
	var in_battle: bool = battle_field_active and world.world_progress.is_empty()
	var idle: bool = not busy and not title_screen.visible and not cutscene_player.visible
	return is_assistance_unlocked() and idle and in_battle and menu_layer.page == expected_page


func _toggle_assistance(details: Dictionary) -> void:
	var key: Variant = details.get("key")
	if not is_assistance_unlocked() or menu_layer.page != "assistance":
		return
	if key not in ["share_experience", "full_growth", "infinite_action"]:
		return
	if _commit_settings_patch({key: details["value"]}):
		apply_assistance()
	menu_layer.set_assistance(settings)


func _handle_restore_actions() -> void:
	if not _can_run_battle_assistance("assistance"):
		return
	var result: Dictionary = battle.turns.restore_actions_with_assistance()
	if not result["ok"] or result["units"].is_empty():
		menu_layer.set_notice("请完成当前行动后重试。" if not result["ok"] else "当前没有待机角色。", true)
		return
	tactical.reset_selection()
	map.set_units(battle.snapshot()["units"])
	sync_battle_status()
	set_menu_visible(false)


func _handle_assisted_victory() -> void:
	if not _can_run_battle_assistance("confirm_victory"):
		return
	var result: Dictionary = battle.turns.win_with_assistance()
	if not result["ok"]:
		menu_layer.show_page("assistance")
		menu_layer.set_notice("请完成当前行动后重试。")
		return
	tactical.cancel_selection()
	await battle_director.finish_outcome()


func _update_music_button() -> void:
	menu_layer.set_music_state(bool(settings["music_enabled"]), music_started)


func _save_settings() -> void:
	var saved: Dictionary = settings_store.write(settings)
	if not saved["ok"]:
		_report_storage_error(saved)
	else:
		menu_layer.set_notice("")


func _report_storage_error(result: Dictionary) -> void:
	push_error(str(result["error"]))
	menu_layer.set_notice("设置存取失败，请检查可用存储。")
