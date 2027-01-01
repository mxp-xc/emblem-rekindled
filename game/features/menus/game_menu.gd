# 战局与标题共用系统主菜单浮层（回合结束、胜利条件、存档、指挥官、设置、速率与辅助功能）。
# 职责：使用 PixelTokens.BG_SCRIM 遮罩、PixelSurface 五层金属边框、PixelRowButton 行按钮与
# NavigableView 统一导航协议；内置 300ms + 松手双触发音量保存防抖，支持换关原地幂等重绑文案。
extends ColorRect

signal intent(kind: String, details: Dictionary)

const CommanderScreen = preload("res://features/menus/commander_screen.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const GAME_SPEEDS: Array[int] = [1, 2, 4, 8, 16, 32]
const VOLUME_DEBOUNCE_SEC: float = 0.3
const ASSIST_UNLOCK_TAPS: int = 7
const ASSIST_UNLOCK_HINT_START: int = 4
const ASSIST_UNLOCK_WINDOW_MSEC: int = 3000

var page: String = "main"
var panel: PanelContainer

var _assets: RefCounted
var _surface: Control
var _scroll: ScrollContainer
var _column: VBoxContainer
var _pages: Dictionary = {}
var _row_buttons: Array[Button] = []
var _headings: Array[Label] = []
var _body_labels: Array[Label] = []
var _save: Button
var _load: Button
var _return_title: Button
var _end_turn: Button
var _commander_button: Button
var _commander: Control
var _configuration: Dictionary = {}
var _music: Button
var _volume: HSlider
var _battle_anim: Button
var _turn_pace: Button
var _speed: Button
var _map_controls: VBoxContainer
var _zoom: HSlider
var _assistance_entry: Button
var _restore_actions: Button
var _assisted_victory: Button
var _disable_assistance: Button
var _settings_disable_assistance: Button
var _version_button: Button
var _assistance_buttons: Dictionary = {}
var _assistance_unlocked: bool = false
var _version_tap_count: int = 0
var _version_last_tap_msec: int = 0
var _objective_body: Label
var _help_body: Label
var _notice_panel: PanelContainer
var _notice: Label
var _notice_remaining: float = 0.0
var _volume_debounce_remaining: float = 0.0
var _pending_volume: float = 0.45
var _volume_dirty: bool = false
var _title_context: bool = false
var _safe: Rect2 = Rect2()
var _px_scale: int = 3
var _slider_touches: Dictionary = {}
var _page_focus: Dictionary = {}


# 初始化系统菜单各子页与控件，或换关时原地重绑共享贴图、胜利条件与帮助说明。
func setup(data: Dictionary, settings: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	if panel != null:
		_rebind_existing(data, settings)
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	color = PixelTokens.BG_SCRIM
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	panel = PanelContainer.new()
	panel.name = "MenuPanel"
	add_child(panel)
	_surface = PixelSurface.new()
	_surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_surface.set_variant("window")
	_surface.set_show_corners(true)
	_surface.set_show_shadow(true)
	_surface.bind_assets(_assets)
	panel.add_child(_surface)
	var panel_margin := MarginContainer.new()
	panel_margin.name = "PanelMargin"
	panel.add_child(panel_margin)
	_scroll = ScrollContainer.new()
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel_margin.add_child(_scroll)
	_column = VBoxContainer.new()
	_column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_column.add_theme_constant_override("separation", 6)
	_scroll.add_child(_column)
	_build_main_page()
	_build_settings_page(settings)
	_build_speed_page()
	_build_assistance_page(settings)
	_build_confirm_victory_page()
	_build_info_pages(data)
	_notice_panel = PanelContainer.new()
	_notice_panel.name = "NoticePanel"
	_notice_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_notice_panel)
	_notice = _label("", false)
	_notice.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_notice.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_notice.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	_notice_panel.add_child(_notice)
	_notice_panel.hide()
	panel.minimum_size_changed.connect(_layout)
	resized.connect(_layout)
	visibility_changed.connect(_on_visibility_changed)
	_commander = CommanderScreen.new()
	add_child(_commander)
	_commander.setup(data, _assets)
	_commander.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	_commander.confirmed.connect(
		func(configuration: Dictionary) -> void: intent.emit("commander_commit", configuration)
	)
	_commander.draft_changed.connect(
		func(configuration: Dictionary) -> void: intent.emit("commander_preview", configuration)
	)
	_apply_scale_styles()
	show_page("main")
	hide()


# 打开菜单并按当前上下文（标题页 vs 战场、能否存档、镜头缩放范围、是否存在可读进度）刷新可用项。
func present(
	can_save: bool,
	at_title: bool,
	configuration: Dictionary,
	view_settings: Dictionary = {},
	can_load: bool = false
) -> void:
	_title_context = at_title
	_map_controls.visible = not at_title and not view_settings.is_empty()
	if _map_controls.visible:
		_zoom.set_block_signals(true)
		_zoom.min_value = float(view_settings["minimum"])
		_zoom.max_value = float(view_settings["maximum"])
		_zoom.value = float(view_settings["value"])
		_zoom.set_block_signals(false)
	_configuration = configuration
	_save.disabled = not can_save
	_load.disabled = at_title or not can_save or not can_load
	_return_title.disabled = not can_save
	_end_turn.disabled = not can_save
	_commander_button.disabled = not can_save
	_restore_actions.disabled = at_title or not can_save
	_assisted_victory.disabled = at_title or not can_save
	show()
	show_page("settings" if at_title else "main")


# 同步菜单内“读取进度”按钮是否可用（如战局中刚保存进度后立即启用）。
func set_load_available(available: bool) -> void:
	if _load != null:
		_load.disabled = _title_context or _save.disabled or not available


# 切换至指定菜单子页（main / settings / speed / assistance / confirm_victory /
# objective / help / commander），保存上一页焦点并自动聚焦目标页首个可用控件。
func show_page(value: String) -> void:
	if not _assistance_unlocked and value in ["assistance", "confirm_victory"]:
		return
	_flush_volume_commit()
	_version_tap_count = 0
	var viewport: Viewport = get_viewport()
	var focused: Control = viewport.gui_get_focus_owner() if viewport != null else null
	if _pages.has(page) and focused != null and _pages[page].is_ancestor_of(focused):
		_page_focus[page] = focused
	page = value
	_slider_touches.clear()
	if _notice_panel != null:
		_notice_panel.hide()
	_notice_remaining = 0.0
	if _commander != null:
		if page == "commander":
			_commander.present(_configuration)
		else:
			_commander.hide()
	color = PixelTokens.TRANSPARENT if page == "commander" else PixelTokens.BG_SCRIM
	panel.visible = page != "commander"
	for key: String in _pages:
		_pages[key].visible = key == value
	if _scroll != null:
		_scroll.scroll_vertical = 0
	_layout()
	var previous: Control = _page_focus.get(value)
	if (
		previous != null
		and previous.is_visible_in_tree()
		and not (previous is BaseButton and previous.disabled)
	):
		previous.grab_focus()
		return
	if _pages.has(value):
		NavigableView.grab_first_enabled(
			_pages[value].find_children("*", "BaseButton", true, false)
		)


# 按层级栈逐级回退菜单子页；已在根页时返回 false 交由宿主关闭菜单浮层。
func go_back() -> bool:
	_flush_volume_commit()
	if page == "confirm_victory":
		show_page("assistance")
	elif page == "assistance":
		show_page("main")
	elif page == "speed":
		show_page("settings")
	elif page == "commander":
		_commander.commit()
	elif page != "main" and not _title_context:
		show_page("main")
	else:
		return false
	return true


# 处理键盘导航：指挥官页委托 CommanderScreen，其余子页由 NavigableView 循环上下焦点。
func handle_key(event: InputEventKey) -> bool:
	if page == "commander":
		return _commander.handle_key(event)
	if not event.pressed or event.echo:
		return false
	if event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	return false


# 滚轮在当前子页所有可交互按钮间循环步进焦点。
func handle_wheel(direction: int) -> void:
	if page == "commander":
		_commander.handle_wheel(direction)
		return
	if not _pages.has(page):
		return
	var rows: Array = _pages[page].find_children("*", "BaseButton", true, false)
	NavigableView.step_buttons(rows, direction)


# 同步音乐开关按钮文案（开 / 点按播放 / 关）。
func set_music_state(enabled: bool, started: bool) -> void:
	if _music == null:
		return
	var val: String = ("开" if started else "点按播放") if enabled else "关"
	var col: Color = PixelTokens.TEXT_POSITIVE if enabled else PixelTokens.TEXT_MUTED
	if _music.has_method("configure"):
		_music.configure("音乐", val, null, not _music.disabled)
		_music.set_value(val, col)
	else:
		_music.text = "音乐 · " + val


# 同步当前会话运行速率按钮文案。
func set_game_speed(value: float) -> void:
	if _speed == null:
		return
	var val: String = "%d×" % int(value)
	if _speed.has_method("configure"):
		_speed.configure("游戏速率", val, null, not _speed.disabled)
	else:
		_speed.text = "游戏速率 · " + val


# 同步持久化辅助功能开关（经验共享、升级全属性、无限行动）的选中状态。
func set_assistance(settings: Dictionary) -> void:
	for key: String in _assistance_buttons:
		var btn: BaseButton = _assistance_buttons[key]
		var on: bool = bool(settings.get(key, false))
		btn.set_pressed_no_signal(on)
		if btn.has_method("set_value"):
			btn.set_value(
				"开" if on else "关", PixelTokens.TEXT_POSITIVE if on else PixelTokens.TEXT_MUTED
			)


# 同步辅助功能解锁状态：未解锁时隐藏战场主菜单与设置页关闭入口，并在当前处于辅助子页时安全退回。
func set_assistance_unlocked(unlocked: bool) -> void:
	_assistance_unlocked = unlocked
	if _assistance_entry != null:
		_assistance_entry.visible = unlocked
	if _settings_disable_assistance != null:
		_settings_disable_assistance.visible = unlocked
	if not unlocked:
		_version_tap_count = 0
		if page in ["assistance", "confirm_victory"]:
			show_page("settings" if _title_context else "main")
	_layout()


# 更新设置页展示的构建版本号（兼作隐藏连点解锁辅助功能的触发行）。
func set_build_id(build_id: String) -> void:
	if _version_button != null:
		var display_id: String = build_id if not build_id.is_empty() else "development"
		if _version_button.has_method("configure"):
			_version_button.configure("版本", display_id)
		else:
			_version_button.text = "版本 · %s" % display_id


# 显示独立悬浮操作提示或错误文案（transient=true 时 2 秒后自动消隐），不改变主菜单高度。
func set_notice(message_text: String, transient: bool = false) -> void:
	_notice.text = message_text
	var has_msg: bool = not message_text.is_empty()
	_notice.visible = has_msg
	_notice_panel.visible = has_msg
	_notice_remaining = 2.0 if transient and has_msg else 0.0
	_layout()


# 更新菜单允许占据的安全区/棋盘叠加矩形并重排居中面板。
func set_safe_rect(value: Rect2) -> void:
	if _safe == value:
		return
	_safe = value
	if _commander != null:
		_commander.set_safe_area(_safe)
	_layout()


func _process(delta: float) -> void:
	var real_delta: float = delta / maxf(1.0, Engine.time_scale)
	if _volume_dirty:
		_volume_debounce_remaining -= real_delta
		if _volume_debounce_remaining <= 0.0:
			_flush_volume_commit()
	if _notice_remaining > 0.0:
		_notice_remaining -= delta
		if _notice_remaining <= 0.0:
			set_notice("")


func _on_visibility_changed() -> void:
	if not visible:
		_flush_volume_commit()


func _rebind_existing(data: Dictionary, settings: Dictionary) -> void:
	_surface.bind_assets(_assets)
	for row: Button in _row_buttons:
		if row.has_method("bind_assets"):
			row.bind_assets(_assets)
	_commander.setup(data, _assets)
	if _volume != null and settings.has("volume"):
		_volume.set_block_signals(true)
		_volume.value = float(settings["volume"])
		_volume.set_block_signals(false)
		_pending_volume = _volume.value
	set_assistance(settings)
	if _objective_body != null:
		_objective_body.text = str(data["story"]["objective"]["text"])
	if _help_body != null:
		_help_body.text = "\n\n".join(data["controls"]["opening"])
	_layout()


func _build_main_page() -> void:
	var main: VBoxContainer = _page(_column, "main")
	_end_turn = _button("结束回合", "end_turn")
	main.add_child(_end_turn)
	main.add_child(_button("胜利条件", "objective"))
	_commander_button = _button("指挥官配置", "commander")
	main.add_child(_commander_button)
	var sep := ColorRect.new()
	sep.color = Color(PixelTokens.BORDER_METAL, 0.35)
	sep.custom_minimum_size = Vector2(0.0, 2.0)
	main.add_child(sep)
	_save = _button("保存进度", "save")
	main.add_child(_save)
	_load = _button("读取进度", "load")
	_load.name = "LoadProgress"
	main.add_child(_load)
	main.add_child(_button("游戏设置", "settings"))
	_assistance_entry = _button("辅助功能", "assistance")
	_assistance_entry.name = "AssistanceEntry"
	_assistance_entry.visible = _assistance_unlocked
	main.add_child(_assistance_entry)
	main.add_child(_button("游戏帮助", "help"))
	var sep2 := ColorRect.new()
	sep2.color = Color(PixelTokens.BORDER_METAL, 0.35)
	sep2.custom_minimum_size = Vector2(0.0, 2.0)
	main.add_child(sep2)
	_return_title = _button("回主菜单", "return_title")
	main.add_child(_return_title)


func _build_settings_page(settings: Dictionary) -> void:
	var options_box: VBoxContainer = _page(_column, "settings")
	_music = _button("音乐", "music")
	options_box.add_child(_music)
	options_box.add_child(_label("音量"))
	_volume = HSlider.new()
	_volume.name = "Volume"
	_volume.min_value = 0.0
	_volume.max_value = 1.0
	_volume.step = 0.05
	_volume.value = float(settings.get("volume", 0.45))
	_pending_volume = _volume.value
	_volume.custom_minimum_size.y = PixelTokens.MIN_TOUCH_PX
	_volume.gui_input.connect(_on_volume_gui_input)
	_volume.value_changed.connect(_on_volume_changed)
	_volume.drag_ended.connect(func(_changed: bool) -> void: _flush_volume_commit())
	options_box.add_child(_volume)
	_map_controls = VBoxContainer.new()
	_map_controls.add_theme_constant_override("separation", 4)
	options_box.add_child(_map_controls)
	_map_controls.add_child(_label("地图缩放"))
	_zoom = HSlider.new()
	_zoom.name = "MapZoom"
	_zoom.step = 0.1
	_zoom.scrollable = false
	_zoom.custom_minimum_size.y = PixelTokens.MIN_TOUCH_PX
	_zoom.gui_input.connect(_touch_slider.bind(_zoom))
	_zoom.value_changed.connect(func(value: float) -> void: intent.emit("zoom", {"value": value}))
	_map_controls.add_child(_zoom)
	_map_controls.add_child(_button("自适应缩放", "fit_map"))
	_map_controls.add_child(_button("查看全图", "overview"))
	_battle_anim = _button("", "battle_anim_cycle")
	_battle_anim.name = "BattleAnimMode"
	options_box.add_child(_battle_anim)
	set_battle_anim_mode(str(settings.get("battle_animation_mode", "full")))
	_turn_pace = _button("", "turn_pace_toggle")
	_turn_pace.name = "TurnPace"
	options_box.add_child(_turn_pace)
	set_turn_pace(bool(settings.get("fast_enemy_turn", false)))
	_speed = _button("", "speed")
	_speed.name = "GameSpeed"
	options_box.add_child(_speed)
	set_game_speed(Engine.time_scale)
	_version_button = _button("版本", "version_tap")
	_version_button.name = "VersionRow"
	set_build_id("development")
	options_box.add_child(_version_button)
	_settings_disable_assistance = _button("关闭辅助功能", "disable_assistance")
	_settings_disable_assistance.name = "SettingsDisableAssistance"
	_settings_disable_assistance.visible = _assistance_unlocked
	options_box.add_child(_settings_disable_assistance)
	options_box.add_child(_button("返回", "back"))


# 更新战斗演出模式按钮显示（完整 / 智能精简 / 仅地图快演）。
func set_battle_anim_mode(mode: String) -> void:
	if _battle_anim == null:
		return
	var labels := {"full": "完整", "smart": "智能精简", "map": "仅地图快演"}
	var val: String = str(labels.get(mode, "完整"))
	if _battle_anim.has_method("configure"):
		_battle_anim.configure("战斗演出", val, null, not _battle_anim.disabled)
	else:
		_battle_anim.text = "战斗演出：" + val


# 更新敌友回合演出节奏按钮显示（标准 / 疾行）。
func set_turn_pace(fast: bool) -> void:
	if _turn_pace == null:
		return
	var val: String = "疾行" if fast else "标准"
	if _turn_pace.has_method("configure"):
		_turn_pace.configure("回合节奏", val, null, not _turn_pace.disabled)
		_turn_pace.set_value(val, PixelTokens.TEXT_GOLD if fast else PixelTokens.TEXT_SECONDARY)
	else:
		_turn_pace.text = "回合节奏：" + val


func _build_speed_page() -> void:
	var speed_options: VBoxContainer = _page(_column, "speed")
	speed_options.add_child(_label("游戏速率", true))
	speed_options.add_child(_label("仅本次运行生效，重启恢复1×。"))
	for rate: int in GAME_SPEEDS:
		var choice: Button = _button(
			"1×（正常）" if rate == 1 else "%d×" % rate, "game_speed", {"value": rate}
		)
		choice.name = "Speed_%d" % rate
		speed_options.add_child(choice)
	speed_options.add_child(_button("返回", "back"))


func _build_assistance_page(settings: Dictionary) -> void:
	var assistance: VBoxContainer = _page(_column, "assistance")
	assistance.add_child(_label("辅助功能", true))
	for option: Array in [
		["经验共享", "share_experience"],
		["升级全属性", "full_growth"],
		["无限行动", "infinite_action"],
	]:
		var toggle: Button = _button(option[0], "assistance_toggle", {"key": option[1]}, true)
		toggle.name = option[1]
		_assistance_buttons[option[1]] = toggle
		assistance.add_child(toggle)
	set_assistance(settings)
	_restore_actions = _button("恢复行动", "restore_actions")
	_restore_actions.name = "RestoreActions"
	assistance.add_child(_restore_actions)
	_assisted_victory = _button("直接通关", "confirm_victory")
	_assisted_victory.name = "AssistedVictory"
	assistance.add_child(_assisted_victory)
	_disable_assistance = _button("关闭辅助功能", "disable_assistance")
	_disable_assistance.name = "DisableAssistance"
	assistance.add_child(_disable_assistance)
	assistance.add_child(_button("返回", "back"))


func _build_confirm_victory_page() -> void:
	var confirmation: VBoxContainer = _page(_column, "confirm_victory")
	confirmation.add_child(_label("确定直接通关当前关卡？", true))
	confirmation.add_child(_label("将进入胜利剧情与路线选择。"))
	confirmation.add_child(_button("确认通关", "assisted_victory"))
	confirmation.add_child(_button("取消", "back"))


func _build_info_pages(data: Dictionary) -> void:
	var objective: VBoxContainer = _page(_column, "objective")
	objective.add_child(_label("胜利条件", true))
	_objective_body = _label(str(data["story"]["objective"]["text"]))
	objective.add_child(_objective_body)
	objective.add_child(_button("返回", "back"))
	var help: VBoxContainer = _page(_column, "help")
	help.add_child(_label("游戏帮助", true))
	_help_body = _label("\n\n".join(data["controls"]["opening"]))
	help.add_child(_help_body)
	help.add_child(_button("返回", "back"))


func _on_volume_changed(value: float) -> void:
	_pending_volume = value
	_volume_dirty = true
	_volume_debounce_remaining = VOLUME_DEBOUNCE_SEC
	intent.emit("volume", {"value": value, "commit": false})


func _on_volume_gui_input(event: InputEvent) -> void:
	_touch_slider(event, _volume)
	if event is InputEventScreenTouch and not event.pressed:
		_flush_volume_commit()
	elif (
		event is InputEventMouseButton
		and event.button_index == MOUSE_BUTTON_LEFT
		and not event.pressed
	):
		_flush_volume_commit()


func _flush_volume_commit() -> void:
	if not _volume_dirty:
		return
	_volume_dirty = false
	_volume_debounce_remaining = 0.0
	intent.emit("volume", {"value": _pending_volume, "commit": true})


func _touch_slider(event: InputEvent, slider: HSlider) -> void:
	if event is InputEventScreenTouch:
		if not event.pressed:
			if _slider_touches.get(slider, -1) == event.index:
				_slider_touches.erase(slider)
			return
		if not _slider_touches.has(slider):
			_slider_touches[slider] = event.index
	elif not event is InputEventScreenDrag:
		return
	if _slider_touches.get(slider, -1) != event.index:
		return
	var grabber: Texture2D = slider.get_theme_icon("grabber")
	var inset: float = (grabber.get_width() * 0.5) if grabber != null else 8.0
	slider.ratio = clampf(
		(event.position.x - inset) / maxf(1.0, slider.size.x - inset * 2.0), 0.0, 1.0
	)
	slider.accept_event()


func _apply_scale_styles() -> void:
	var u: int = maxi(1, _px_scale)
	_surface.set_px_scale(u)
	var pad_x: int = maxi(16, 8 * u)
	var pad_y: int = maxi(14, 7 * u)
	panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(0.0, 0.0))
	var pm: MarginContainer = panel.get_node_or_null("PanelMargin") as MarginContainer
	if pm != null:
		pm.add_theme_constant_override("margin_left", pad_x)
		pm.add_theme_constant_override("margin_right", pad_x)
		pm.add_theme_constant_override("margin_top", pad_y)
		pm.add_theme_constant_override("margin_bottom", pad_y)
	if _notice_panel != null:
		var toast := StyleBoxFlat.new()
		toast.bg_color = Color(PixelTokens.BG_DEEP, 0.92)
		toast.border_color = Color(PixelTokens.BORDER_GOLD, 0.45)
		toast.set_border_width_all(1)
		toast.set_corner_radius_all(maxi(2, u))
		toast.content_margin_left = float(10 * u)
		toast.content_margin_right = float(10 * u)
		toast.content_margin_top = float(6 * u)
		toast.content_margin_bottom = float(6 * u)
		_notice_panel.add_theme_stylebox_override("panel", toast)
	var head_sz: int = PixelTokens.font_size("heading", u)
	var body_sz: int = PixelTokens.font_size("body", u)
	for h_lbl: Label in _headings:
		h_lbl.add_theme_font_size_override("font_size", head_sz)
	for b_lbl: Label in _body_labels:
		b_lbl.add_theme_font_size_override("font_size", body_sz)
	for row: Button in _row_buttons:
		if row.has_method("set_px_scale"):
			row.set_px_scale(u)
		else:
			row.add_theme_font_size_override("font_size", body_sz)
			row.custom_minimum_size.y = maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))


func _layout() -> void:
	if panel == null:
		return
	var safe: Rect2 = _safe if _safe.has_area() else Rect2(Vector2.ZERO, size)
	if not safe.has_area():
		return
	var next_scale: int = PixelTokens.integer_scale(safe)
	if next_scale != _px_scale:
		_px_scale = next_scale
		_apply_scale_styles()
	if _commander != null:
		_commander.position = safe.position
		_commander.size = safe.size
		_commander.set_safe_area(safe)
	var u: int = maxi(1, _px_scale)
	var margin_x: float = float(8 * u)
	var margin_y: float = float(8 * u)
	var desired_w: float = float(116 * u) if page == "main" else float(196 * u)
	var max_w: float = maxf(96.0, safe.size.x - margin_x * 2.0)
	var panel_w: float = minf(desired_w, max_w)
	var pad_x: float = float(maxi(16, 8 * u))
	var pad_y: float = float(maxi(14, 7 * u))
	var col_w: float = maxf(48.0, panel_w - pad_x * 2.0)
	_column.custom_minimum_size.x = col_w
	for lbl: Label in _headings + _body_labels:
		var active: bool = lbl.get_parent() != null and (lbl.get_parent() as Control).visible
		lbl.custom_minimum_size.x = col_w if active else 0.0
		if active:
			lbl.size.x = col_w
	var active_page: VBoxContainer = _pages.get(page) as VBoxContainer
	var body_h: float = _measure_vbox_height(active_page, col_w)
	var content_h: float = body_h + pad_y * 2.0
	var max_h: float = maxf(72.0, safe.size.y - margin_y * 2.0)
	var panel_h: float = minf(content_h, max_h)
	panel.custom_minimum_size = Vector2.ZERO
	panel.size = Vector2(panel_w, panel_h)
	panel.position = safe.get_center() - panel.size * 0.5
	if _notice_panel != null and _notice_panel.visible:
		var notice_pad_x: float = float(20 * u)
		var notice_pad_y: float = float(12 * u)
		var notice_w: float = minf(maxf(panel_w, float(132 * u)), max_w)
		_notice.size.x = maxf(48.0, notice_w - notice_pad_x)
		var notice_h: float = _notice.get_combined_minimum_size().y + notice_pad_y
		_notice_panel.size = Vector2(notice_w, notice_h)
		var gap_y: float = float(6 * u)
		var desired_y: float = panel.position.y - notice_h - gap_y
		if desired_y < safe.position.y + margin_y:
			desired_y = minf(
				panel.position.y + panel.size.y + gap_y, safe.end.y - margin_y - notice_h
			)
		_notice_panel.position = Vector2(safe.get_center().x - notice_w * 0.5, desired_y)


func _measure_vbox_height(box: VBoxContainer, width: float) -> float:
	if box == null:
		return _column.get_combined_minimum_size().y
	var sep: float = float(box.get_theme_constant("separation"))
	var total: float = 0.0
	var count: int = 0
	for child: Node in box.get_children():
		if not (child is Control) or not (child as Control).visible:
			continue
		var ctrl := child as Control
		var h: float = 0.0
		if ctrl is VBoxContainer:
			h = _measure_vbox_height(ctrl as VBoxContainer, width)
		elif ctrl is Label:
			var lbl := ctrl as Label
			var fsz: int = lbl.get_theme_font_size("font_size")
			var sz: Vector2 = PixelTheme.FONT.get_multiline_string_size(
				lbl.text, lbl.horizontal_alignment, width, fsz
			)
			h = maxf(float(fsz) + 6.0, sz.y + 6.0)
		else:
			h = ctrl.get_combined_minimum_size().y
		total += h
		count += 1
	return total + float(maxi(0, count - 1)) * sep


func _page(parent: VBoxContainer, key: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	parent.add_child(box)
	_pages[key] = box
	return box


func _button(
	label_text: String, kind: String, details: Dictionary = {}, toggle: bool = false
) -> Button:
	var row := PixelRowButton.new()
	row.bind_assets(_assets)
	row.set_px_scale(_px_scale)
	row.toggle_mode = toggle
	row.configure(label_text, "关" if toggle else "")
	if toggle:
		row.set_value("关", PixelTokens.TEXT_MUTED)
	row.pressed.connect(
		func() -> void:
			if toggle:
				var on: bool = row.button_pressed
				row.set_value(
					"开" if on else "关", PixelTokens.TEXT_POSITIVE if on else PixelTokens.TEXT_MUTED
				)
			_choose(kind, details.merged({"value": row.button_pressed}) if toggle else details)
	)
	_row_buttons.append(row)
	return row


func _on_version_tap() -> void:
	if _assistance_unlocked:
		return
	var now_msec: int = Time.get_ticks_msec()
	if _version_tap_count > 0 and now_msec - _version_last_tap_msec > ASSIST_UNLOCK_WINDOW_MSEC:
		_version_tap_count = 0
	_version_last_tap_msec = now_msec
	_version_tap_count += 1
	if _version_tap_count >= ASSIST_UNLOCK_TAPS:
		_version_tap_count = 0
		intent.emit("unlock_assistance", {})
	elif _version_tap_count >= ASSIST_UNLOCK_HINT_START:
		var remaining: int = ASSIST_UNLOCK_TAPS - _version_tap_count
		set_notice("再点击 %d 次开启辅助功能。" % remaining, true)


func _choose(kind: String, details: Dictionary) -> void:
	if kind == "version_tap":
		_on_version_tap()
		return
	if (
		not _assistance_unlocked
		and kind in ["assistance", "confirm_victory", "restore_actions", "disable_assistance"]
	):
		return
	if _title_context and kind in ["assistance", "confirm_victory", "restore_actions"]:
		return
	if (
		kind
		in ["settings", "objective", "help", "commander", "assistance", "confirm_victory", "speed"]
	):
		show_page(kind)
	elif kind == "back":
		if not go_back():
			intent.emit("close", {})
	else:
		intent.emit(kind, details)


func _label(label_text: String, heading: bool = false) -> Label:
	var label := Label.new()
	label.text = label_text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_color_override(
		"font_color", PixelTokens.TEXT_GOLD if heading else PixelTokens.TEXT_PRIMARY
	)
	label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	if heading:
		_headings.append(label)
	else:
		_body_labels.append(label)
	return label
