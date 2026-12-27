# 应用顶层装配壳（AppShell，替代原 2193 行巨石 main.gd）。
# 负责持久界面树装配、换关原地数据重绑（不销毁重建 17 棵子树）、共享 UiAssets 与整数倍率主题管理、
# 安全区传播、音频循环管理以及向 PlaytestProbe 暴露只读 diagnostic_snapshot() 公开接缝。
extends Control

const BuildIdentity = preload("res://app/build_identity.gd")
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
const ItemActions = preload("res://features/tactical_map/item_actions.gd")
const MapHud = preload("res://features/tactical_map/map_hud.gd")
const TacticalMap = preload("res://features/tactical_map/tactical_map.gd")
const TargetSelection = preload("res://features/tactical_map/target_selection.gd")
const UnitInformation = preload("res://features/tactical_map/unit_information.gd")
const UnitMenu = preload("res://features/tactical_map/unit_menu.gd")
const WorldInventoryScreen = preload("res://features/world/inventory_screen.gd")
const WorldMapScreen = preload("res://features/world/world_map_screen.gd")

var content: Dictionary = {}
var battle: RefCounted
var battle_stage_binder: RefCounted
var save_store: RefCounted = SaveStore.new()
var settings_store: RefCounted = SettingsStore.new()
var ui_assets: RefCounted = UiAssets.new()
var settings: Dictionary = {"volume": 0.45, "music_enabled": false}
var busy: bool = false
var battle_field_active: bool = false
var music_started: bool = false

# 协调器实例
var input_router: RefCounted
var tactical: RefCounted
var battle_director: RefCounted
var world: RefCounted

# 持久化表现层节点（换关仅原地重绑数据，不销毁重建）
var map: Control
var map_hud: Control
var menu_button: Button
var unit_panel: PanelContainer
var unit_information: Control
var item_actions: Control
var exchange_screen: Control
var target_selection: Control
var battle_view: Control
var action_feedback: Control
var map_presenter: Control
var phase_banner: Control
var floating_number: Control
var title_screen: Control
var world_map_screen: Control
var cutscene_player: Control
var opening_commander: Control
var save_slots: Control
var world_inventory_screen: Control
var menu_layer: ColorRect
var player := AudioStreamPlayer.new()

var _safe_area: Rect2 = Rect2()
var _overlay_area: Rect2 = Rect2()
var _full_screen_menu: bool = false
var _application_paused: bool = false
var _px_scale: int = 3
var _theme_builder: RefCounted = PixelTheme.new()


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
	input_router = UiInputRouter.new(self)
	tactical = TacticalController.new(self)
	battle_director = BattleDirector.new(self)
	world = WorldController.new(self)
	world.rebind_rules(content["rules"])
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


# 切关或读档时原地重绑持久 UI 树与核心会话（彻底取代旧版暴力销毁重建 17 棵子树）。
func adopt_content(next_content: Dictionary, next_battle: RefCounted = null) -> void:
	tactical.reset_selection()
	input_router.reset()
	content = next_content
	battle = next_battle if next_battle != null else BattleSession.new(content, Callable(), false)
	ui_assets.bind_content(content)
	battle_stage_binder.rebind(content, battle.battle_map)
	world.rebind_rules(content["rules"])
	_refresh_theme()
	apply_assistance()
	_rebind_interface()
	sync_map_state()
	layout_all()
	_update_music_button()


# 将最新地图瓦片状态（如开箱变化）同步到 TacticalMap 与 MapHud。
func sync_map_state() -> void:
	var state: Dictionary = battle.map_state()
	map.set_map_state(state)
	map_hud.set_map_state(state)


# 将玩家辅助选项（经验共享/升级全属性）应用至当前战局会话。
func apply_assistance() -> void:
	battle.share_experience = bool(settings.get("share_experience", false))
	battle.full_growth = bool(settings.get("full_growth", false))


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
	world.clear_world_state()
	world_map_screen.leave_world()
	cutscene_player.hide()
	opening_commander.hide()
	map_hud.hide()
	menu_button.hide()
	unit_panel.hide()
	unit_information.hide()
	item_actions.hide()
	exchange_screen.hide()
	target_selection.hide()
	save_slots.hide()
	world_inventory_screen.hide()
	title_screen.refresh_continue(save_store.has_save())
	title_screen.show()
	input_router.sync_map_occlusion()
	change_music("titleMusic")
	layout_overlays(true)


# 从标题页开启全新战役，播放开场序章、首关剧情并进入玩家首回合。
func start_new_game() -> void:
	if not title_screen.visible or title_screen.prologue.visible:
		return
	var first: Dictionary = ChapterSession.new().open(
		content["entry"]["chapterPath"], "", {"new": true}, Callable(), world.deployment_context()
	)
	if not first["ok"]:
		push_error(str(first["error"]))
		title_screen.show_message("首关资源无法读取，当前记录已保留。")
		return
	adopt_content(first["content"], first["battle"])
	unlock_music()
	world.clear_world_state()
	world.set_played_seconds(0.0)
	title_screen.hide()
	battle_field_active = true
	map.selected = Vector2i(-1, -1)
	map.set_movement_field({})
	map.set_units(battle.snapshot()["units"])
	map.clear_presentation()
	map.prepare_opening(content["story"]["initialBattlePresentation"])
	input_router.sync_map_occlusion()
	var fill_height: float = (
		map.view.viewport_size.y / (float(ViewportCamera.TILE_PIXELS) * map.view.grid_size.y)
	)
	map.set_zoom(maxf(3.0, fill_height))
	busy = true
	await cutscene_player.play(content["story"]["sequences"]["newGame"])
	if not await battle_director.play_opening():
		return
	resume_battle(battle)


# 标题页继续进度快捷入口（转发至 WorldController 读档水合）。
func load_game() -> void:
	await world.load_continue_game()


# 切入可操作的玩家战局态，聚焦主角并恢复战场 HUD 与菜单按钮。
func resume_battle(restored_battle: RefCounted) -> void:
	battle = restored_battle
	battle_stage_binder.rebind(content, battle.battle_map)
	sync_map_state()
	apply_assistance()
	tactical.reset_selection()
	busy = false
	battle_field_active = true
	menu_button.disabled = false
	map.selection_enabled = true
	title_screen.hide()
	world_map_screen.leave_world()
	cutscene_player.hide()
	opening_commander.hide()
	menu_layer.hide()
	unit_panel.hide()
	unit_information.hide()
	item_actions.hide()
	exchange_screen.hide()
	target_selection.hide()
	save_slots.hide()
	world_inventory_screen.hide()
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
			view_settings
		)
	else:
		menu_layer.hide()
	unlock_music()
	layout_all()


# 响应视口尺寸与移动安全区变更，统一刷新安全区、像素主题倍率与所有界面排布。
func layout_all() -> void:
	if (
		map == null
		or title_screen == null
		or save_slots == null
		or world_map_screen == null
		or world_inventory_screen == null
	):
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
	map_hud.size = Vector2(safe.size.x, hud_h)
	map_hud.position = Vector2(safe.position.x, safe.end.y - hud_h)
	var footer: float = hud_h if map_hud.visible else 0.0
	map.set_play_area(Rect2(safe.position, Vector2(safe.size.x, safe.size.y - footer)))
	menu_button.add_theme_constant_override("icon_max_width", roundi(minf(40.0, hud_h * 0.5)))
	menu_button.size = Vector2.ONE * clampf(hud_h - 4.0, PixelTokens.MIN_TOUCH_PX, 64.0)
	menu_button.position.y = safe.end.y - menu_button.size.y - 2.0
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
	menu_button.position.x = area.end.x - menu_button.size.x - 4.0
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


# 返回当前关卡逻辑帧时长（秒）。
func get_tick_seconds() -> float:
	return float(content["timing"]["tickMillis"]) / 1000.0


# 公开只读诊断快照接缝（供 PlaytestProbe 零私有字段穿透采样）。
func diagnostic_snapshot() -> Dictionary:
	var controls: Array = []
	var title_entries: Array[String] = []
	for control: Node in title_screen.options.get_children():
		if control is Button and not control.text.is_empty():
			title_entries.append(control.text)
	for control: Node in find_children("*", "Control", true, false):
		if not control.is_visible_in_tree() or not (control is Button or control is HSlider):
			continue
		var rect: Rect2 = control.get_global_rect()
		var row: Dictionary = {
			"name": "Menu" if control == menu_button else str(control.name),
			"path": str(get_path_to(control)),
			"rect": [rect.position.x, rect.position.y, rect.size.x, rect.size.y],
		}
		if control is Button:
			row["text"] = control.text
			row["enabled"] = not control.disabled
		else:
			row["value"] = control.value
		controls.append(row)
	var viewport: Vector2 = get_viewport_rect().size
	var window: Vector2i = DisplayServer.window_get_size()
	var view: RefCounted = map.view
	var world_nodes: Array = (
		world_map_screen.diagnostic_world_nodes() if world_map_screen.world_active else []
	)
	var sel: int = tactical.selected_unit
	return {
		"ok": true,
		"speed": Engine.time_scale,
		"build": BuildIdentity.current(),
		"busy": busy,
		"ready": not busy and battle_field_active and battle.can_save(),
		"snapshot":
		{
			"version": 1,
			"chapterId": content["entry"]["id"],
			"battleId": content["entry"]["battleId"],
			"state": battle.snapshot(),
		},
		"world": world.world_progress.duplicate(true),
		"worldEncounter": world.active_encounter_marker(),
		"worldNodes": world_nodes,
		"itemOptions": battle.support.item_options(sel) if sel >= 0 else {},
		"ui":
		{
			"title": title_screen.visible,
			"prologue": title_screen.prologue.visible,
			"titleOptions": title_screen.options.visible,
			"titleEntries": title_entries,
			"story": cutscene_player.visible or world_map_screen.visible,
			"dialogue": cutscene_player.dialogue.visible,
			"commander":
			(
				opening_commander.is_visible_in_tree()
				or (menu_layer.visible and menu_layer.page == "commander")
			),
			"feedback":
			action_feedback.current_step.get("kind", "") if action_feedback.visible else "",
			"worldReady":
			(
				world_map_screen.visible
				and world_map_screen.world_active
				and world_map_screen.world_ready
			),
			"menu": menu_layer.visible,
			"menuPage": menu_layer.page,
			"unitMenu": unit_panel.visible,
			"selectedUnit": sel,
			"choices": cutscene_player.choices.visible or world_map_screen.is_menu_open(),
			"battle": battle_view.playing,
		},
		"map":
		{
			"zoom": view.zoom,
			"center": [view.center.x, view.center.y],
			"origin": [view.viewport_origin.x, view.viewport_origin.y],
			"size": [view.viewport_size.x, view.viewport_size.y],
		},
		"viewport": [viewport.x, viewport.y],
		"window": [window.x, window.y],
		"controls": controls,
	}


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
	_rebind_interface()
	_connect_occlusion_hooks()


func _build_battlefield_nodes() -> void:
	map = TacticalMap.new()
	map.name = "TacticalMap"
	map.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	map.cell_selected.connect(tactical.on_cell_selected)
	map.empty_clicked.connect(func() -> void: unit_panel.hide())
	map.cell_double_clicked.connect(tactical.on_cell_double_clicked)
	map.cell_hovered.connect(tactical.on_hover_cell)
	map.interacted.connect(unlock_music)
	map.view_changed.connect(layout_overlays)
	add_child(map)
	map_hud = MapHud.new()
	map_hud.name = "MapHud"
	map_hud.visibility_changed.connect(layout_all)
	add_child(map_hud)
	menu_button = Button.new()
	menu_button.pressed.connect(func() -> void: set_menu_visible(true))
	menu_button.tooltip_text = "菜单与设置"
	menu_button.focus_mode = Control.FOCUS_NONE
	menu_button.icon = load("res://ui/icons/settings.svg")
	menu_button.expand_icon = true
	add_child(menu_button)
	unit_panel = UnitMenu.new()
	unit_panel.name = "UnitStatus"
	unit_panel.minimum_size_changed.connect(layout_all)
	unit_panel.intent.connect(tactical.on_unit_intent)
	add_child(unit_panel)
	unit_information = UnitInformation.new()
	unit_information.closed.connect(input_router.sync_map_occlusion)
	add_child(unit_information)
	item_actions = ItemActions.new()
	item_actions.name = "ItemActions"
	item_actions.intent.connect(tactical.on_item_intent)
	add_child(item_actions)
	exchange_screen = ExchangeScreen.new()
	exchange_screen.name = "ExchangeScreen"
	exchange_screen.intent.connect(tactical.on_exchange_intent)
	add_child(exchange_screen)
	target_selection = TargetSelection.new()
	target_selection.name = "TargetSelection"
	target_selection.intent.connect(tactical.on_targeting_intent)
	add_child(target_selection)
	battle_view = BattleSceneView.new()
	battle_view.name = "BattleView"
	add_child(battle_view)
	action_feedback = ActionFeedback.new()
	action_feedback.name = "ActionFeedback"
	add_child(action_feedback)
	map_presenter = MapPresentationDirector.new()
	map_presenter.name = "MapPresentationDirector"
	add_child(map_presenter)
	floating_number = FloatingNumber.new()
	floating_number.name = "FloatingNumber"
	add_child(floating_number)
	phase_banner = PhaseBanner.new()
	phase_banner.name = "PhaseBanner"
	add_child(phase_banner)


func _build_overlay_nodes() -> void:
	title_screen = TitleScreen.new()
	title_screen.name = "TitleScreen"
	title_screen.new_game.connect(start_new_game)
	title_screen.continue_game.connect(load_game)
	title_screen.load_game.connect(func() -> void: world.open_save_slots("load"))
	title_screen.settings_requested.connect(func() -> void: set_menu_visible(true))
	title_screen.help_requested.connect(
		func() -> void:
			set_menu_visible(true)
			menu_layer.show_page("help")
	)
	title_screen.interacted.connect(unlock_music)
	add_child(title_screen)
	world_map_screen = WorldMapScreen.new()
	world_map_screen.name = "WorldMapScreen"
	world_map_screen.music_requested.connect(change_music)
	world_map_screen.world_action_requested.connect(world.on_world_action)
	world_map_screen.world_node_requested.connect(world.on_world_node)
	add_child(world_map_screen)
	cutscene_player = CutscenePlayer.new()
	cutscene_player.name = "CutscenePlayer"
	cutscene_player.music_requested.connect(change_music)
	cutscene_player.opaque_state_changed.connect(input_router.sync_map_occlusion)
	cutscene_player.visibility_changed.connect(
		func() -> void:
			if cutscene_player.visible:
				menu_button.hide()
			elif not busy and battle_field_active:
				menu_button.show()
			input_router.sync_map_occlusion()
	)
	add_child(cutscene_player)
	opening_commander = CommanderScreen.new()
	opening_commander.name = "OpeningCommander"
	add_child(opening_commander)
	menu_layer = GameMenu.new()
	menu_layer.intent.connect(_on_menu_intent)
	add_child(menu_layer)
	save_slots = SaveSlotScreen.new()
	save_slots.name = "SaveSlots"
	save_slots.accepted.connect(world.accept_save_slot)
	save_slots.back_requested.connect(input_router.sync_map_occlusion)
	add_child(save_slots)
	world_inventory_screen = WorldInventoryScreen.new()
	world_inventory_screen.name = "WorldInventory"
	world_inventory_screen.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	world_inventory_screen.command_requested.connect(world.on_world_inventory_command)
	world_inventory_screen.closed.connect(input_router.sync_map_occlusion)
	add_child(world_inventory_screen)
	for screen: Control in [
		unit_information, item_actions, exchange_screen, target_selection, battle_view
	]:
		screen.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)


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


func _connect_occlusion_hooks() -> void:
	for screen: Control in [
		title_screen,
		world_map_screen,
		world_inventory_screen,
		save_slots,
		battle_view,
		opening_commander,
	]:
		screen.visibility_changed.connect(input_router.sync_map_occlusion)


func _run_opening_commander_modal(configuration: Dictionary) -> Dictionary:
	opening_commander.present(configuration)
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
		"return_title":
			menu_layer.hide()
			show_title()
		"music":
			_toggle_music()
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
		"assistance_toggle":
			_toggle_assistance(details)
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
		"commander_commit":
			var policy: int = int(details["policy"])
			var res: Dictionary = battle.configure_commander(
				int(details["commander"]),
				(policy & Enums.CommandPolicy.FOLLOW) != 0,
				(policy & Enums.CommandPolicy.DEFEND) != 0
			)
			if res["ok"]:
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


func _toggle_assistance(details: Dictionary) -> void:
	if (
		menu_layer.page != "assistance"
		or details.get("key") not in ["share_experience", "full_growth"]
	):
		return
	var updated: Dictionary = settings.merged({details["key"]: details["value"]}, true)
	var saved: Dictionary = settings_store.write(updated)
	if saved["ok"]:
		settings = updated
		apply_assistance()
	else:
		_report_storage_error(saved)
	menu_layer.set_assistance(settings)


func _handle_assisted_victory() -> void:
	if (
		busy
		or title_screen.visible
		or cutscene_player.visible
		or not battle_field_active
		or not world.world_progress.is_empty()
		or menu_layer.page != "confirm_victory"
	):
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
