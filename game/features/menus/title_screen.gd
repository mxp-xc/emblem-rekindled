# 游戏主标题界面（开场滚屏序章、动态双帧徽标、五项循环标题选择器与提示条）。
# 职责：承载首次启动自动序章、主视觉插画与五项主入口切换；所有元素严格约束在移动安全区内，
# 统一消费 UiAssets、PrologueView、PixelSurface 与 PixelTokens，支持切章/回标题原地幂等重绑。
extends Control

signal new_game
signal load_game
signal continue_game
signal resume_suspend
signal settings_requested
signal help_requested
signal interacted

const Constants = preload("res://core/domain_constants.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const PrologueView = preload("res://ui/prologue_view.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const PROMPT_TEXT: String = "点击或按键开始"
const ENTRY_LABELS: Array[String] = ["开始游戏", "读取进度", "读取存档", "游戏设置", "游戏帮助"]

var prologue: Control
var splash: Texture2D
var options: Control
var load_button: Button
var suspend_button: Button
var message: Label

var _assets: RefCounted
var _selector_surface: Control
var _buttons: Array[Button] = []
var _logos: Array[Texture2D] = []
var _selected: int = 0
var _ticks: int = 0
var _elapsed: float = 0.0
var _tick_seconds: float = float(Constants.TICK_MILLIS) / 1000.0
var _has_temporary_progress: bool = false
var _has_suspend: bool = false
var _is_error_notice: bool = false
var _safe_area: Rect2 = Rect2()
var _px_scale: int = 3


# 初始化标题控件树，或换关时原地重绑贴图缓存与时钟配置（重绑不重播开场序章）。
func setup(
	data: Dictionary, has_temporary_progress: bool, shared_assets: RefCounted = null
) -> void:
	var timing: Variant = data.get("timing", {})
	var tick_ms: int = (
		int(timing.get("tickMillis", Constants.TICK_MILLIS))
		if timing is Dictionary
		else Constants.TICK_MILLIS
	)
	_tick_seconds = maxf(0.001, float(tick_ms) / 1000.0)
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	_bind_visual_assets()
	if options != null:
		_selector_surface.bind_assets(_assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_selector_surface = PixelSurface.new()
	_selector_surface.set_variant("window")
	_selector_surface.set_show_corners(true)
	_selector_surface.set_show_shadow(true)
	_selector_surface.bind_assets(_assets)
	_selector_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_selector_surface)
	options = Control.new()
	options.name = "Options"
	options.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(options)
	for idx: int in range(ENTRY_LABELS.size()):
		var button := Button.new()
		button.text = ENTRY_LABELS[idx]
		button.focus_mode = Control.FOCUS_NONE
		button.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		button.pressed.connect(_activate_entry.bind(idx))
		button.mouse_entered.connect(_select_entry.bind(idx))
		options.add_child(button)
		_buttons.append(button)
	load_button = _buttons[2]
	suspend_button = Button.new()
	suspend_button.name = "ResumeSuspend"
	suspend_button.text = "继续上次战局"
	suspend_button.focus_mode = Control.FOCUS_NONE
	suspend_button.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	suspend_button.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	suspend_button.pressed.connect(
		func() -> void:
			interacted.emit()
			resume_suspend.emit()
	)
	suspend_button.mouse_entered.connect(_select_entry.bind(-1))
	suspend_button.hide()
	add_child(suspend_button)
	message = Label.new()
	message.name = "PromptMessage"
	message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	message.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	message.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	message.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(message)
	prologue = PrologueView.new()
	prologue.name = "TitlePrologue"
	add_child(prologue)
	prologue.setup(data, _assets, true)
	prologue.set_safe_area(_effective_safe_area())
	prologue.completed.connect(prologue.hide)
	visibility_changed.connect(_on_visibility_changed)
	gui_input.connect(_handle_touch)
	resized.connect(_layout)
	refresh_continue(has_temporary_progress)
	_layout()


# 更新系统移动安全区，使主视觉、徽标、五项按钮条与序章滚屏全部收敛于安全区内。
func set_safe_area(area: Rect2) -> void:
	if _safe_area == area:
		return
	_safe_area = area
	if prologue != null and prologue.has_method("set_safe_area"):
		prologue.set_safe_area(_effective_safe_area())
	_layout()


# 按是否存在独立中断续玩槽刷新快捷续玩按钮可见性。
func refresh_suspend(available: bool) -> void:
	_has_suspend = available
	if suspend_button != null:
		suspend_button.visible = _has_suspend and options != null and options.visible
	_layout()


# 按是否存在中断战局存档刷新默认选中项，并重置回“点击或按键开始”折叠态。
func refresh_continue(has_temporary_progress: bool) -> void:
	_has_temporary_progress = has_temporary_progress
	_selected = 1 if _has_temporary_progress else 0
	if _buttons.size() > 1:
		_buttons[1].disabled = not _has_temporary_progress
	if options != null:
		options.hide()
	_is_error_notice = false
	if message != null:
		message.text = PROMPT_TEXT
	_refresh()


# 在标题页显示异常提示（如读档损坏或首关资源不可读），保持当前选项栏可见供玩家改选。
func show_message(text: String) -> void:
	if message == null:
		return
	_is_error_notice = not text.is_empty()
	message.text = text if _is_error_notice else PROMPT_TEXT
	message.visible = _is_error_notice or not options.visible
	_apply_styles()
	_layout()


# 切换折叠提示态与五项主菜单展开态（序章播放期间禁用返回跳过）。
func go_back() -> void:
	if prologue != null and not prologue.visible:
		if not options.visible:
			_selected = 1 if _has_temporary_progress else 0
		options.visible = not options.visible
		_is_error_notice = false
		_refresh()


# 处理标题键盘输入：序章回车跳过、任意键展开选择器、左右步进及确认触发。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if prologue.visible:
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			prologue.skip()
			interacted.emit()
	elif not options.visible:
		_selected = 1 if _has_temporary_progress else 0
		_is_error_notice = false
		options.show()
		_refresh()
		interacted.emit()
	elif event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]:
		var step_dir: int = -1 if event.keycode in [KEY_LEFT, KEY_UP] else 1
		_change(step_dir)
	elif event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		_activate()
	return true


# 滚轮在已展开的五项标题入口间循环步进（不跳过序章、不自动展开折叠态）。
func handle_wheel(direction: int) -> void:
	if not prologue.visible and options.visible:
		_change(direction)


# 推进一帧标题演出时钟：驱动序章滚屏与双帧动态徽标交替（仅状态变化帧重绘）。
func tick() -> void:
	_ticks += 1
	if prologue != null and prologue.visible:
		prologue.tick()
	if _ticks % 2 == 0 or (not options.visible and _ticks % 6 == 0):
		queue_redraw()


func _process(delta: float) -> void:
	if not visible:
		_elapsed = 0.0
		return
	_elapsed += delta
	while _elapsed >= _tick_seconds:
		_elapsed -= _tick_seconds
		tick()


func _on_visibility_changed() -> void:
	if not visible and prologue != null:
		prologue.hide()


func _bind_visual_assets() -> void:
	splash = _assets.story_image("splash")
	_logos.clear()
	for key: String in ["title_00", "title_01"]:
		var tex: Texture2D = _assets.story_image(key)
		if tex != null:
			_logos.append(tex)


func _effective_safe_area() -> Rect2:
	var full := Rect2(Vector2.ZERO, size)
	if not _safe_area.has_area():
		return full
	var local := Rect2(_safe_area.position - position, _safe_area.size)
	if not full.has_area():
		return local
	var clipped: Rect2 = local.intersection(full)
	return clipped if clipped.has_area() else full


func _portrait_canvas() -> Rect2:
	var safe: Rect2 = _effective_safe_area()
	var width: float = minf(safe.size.x, safe.size.y * 0.75)
	return Rect2(
		Vector2(safe.position.x + (safe.size.x - width) * 0.5, safe.position.y),
		Vector2(width, safe.size.y)
	)


func _change(direction: int) -> void:
	var min_idx: int = -1 if _has_suspend else 0
	var span: int = _buttons.size() - min_idx
	_selected = min_idx + posmod(_selected - min_idx + (1 if direction >= 0 else -1), span)
	_is_error_notice = false
	_refresh()
	interacted.emit()


func _refresh() -> void:
	for index: int in range(_buttons.size()):
		_buttons[index].visible = true
	_selector_surface.visible = options.visible
	if not _is_error_notice:
		message.text = PROMPT_TEXT
	message.visible = _is_error_notice or not options.visible
	if _is_error_notice:
		message.modulate.a = 1.0
	_apply_styles()
	_layout()


func _select_entry(index: int) -> void:
	if _selected == index:
		return
	_selected = index
	_apply_styles()


func _activate_entry(index: int) -> void:
	_selected = index
	_activate()


func _activate() -> void:
	interacted.emit()
	if _selected == -1 and _has_suspend:
		resume_suspend.emit()
		return
	if _selected < 0 or _selected >= _buttons.size() or _buttons[_selected].disabled:
		return
	match _selected:
		0:
			new_game.emit()
		1:
			continue_game.emit()
		2:
			load_game.emit()
		3:
			settings_requested.emit()
		4:
			help_requested.emit()


func _handle_touch(event: InputEvent) -> void:
	var released_touch: bool = (
		event is InputEventScreenTouch and not event.pressed and not event.canceled
	)
	var released_click: bool = (
		event is InputEventMouseButton
		and not event.pressed
		and not event.canceled
		and event.button_index == MOUSE_BUTTON_LEFT
	)
	if not released_touch and not released_click:
		return
	if prologue.visible:
		prologue.skip()
		interacted.emit()
	elif not options.visible:
		_selected = 1 if _has_temporary_progress else 0
		_is_error_notice = false
		options.show()
		_refresh()
		interacted.emit()


func _apply_styles() -> void:
	if options == null:
		return
	var u: int = maxi(1, _px_scale)
	var border_w: int = maxi(1, u / 2)
	var entry_font: int = PixelTokens.font_size("heading", u)
	var msg_font: int = PixelTokens.font_size("body", u)
	var normal_box: StyleBoxFlat = _flat_box(
		PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1), 3 * u, u
	)
	var hover_box: StyleBoxFlat = _flat_box(
		PixelTokens.ROW_HOVER, PixelTokens.TEXT_FOCUS, maxi(2, u - 1), 3 * u, u
	)
	var pressed_box: StyleBoxFlat = _flat_box(
		PixelTokens.ROW_PRESSED, PixelTokens.BORDER_GOLD, maxi(2, u - 1), 3 * u, u
	)
	var disabled_box: StyleBoxFlat = _flat_box(
		PixelTokens.BG_SURFACE, PixelTokens.BORDER_OUTER, border_w, 3 * u, u
	)
	var idle_box: StyleBoxFlat = _flat_box(
		Color(PixelTokens.BG_SURFACE, 0.85), PixelTokens.BORDER_METAL, 1, 3 * u, u
	)
	for idx: int in range(_buttons.size()):
		var btn: Button = _buttons[idx]
		var is_sel: bool = idx == _selected
		btn.add_theme_font_size_override("font_size", msg_font)
		btn.add_theme_stylebox_override("normal", normal_box if is_sel else idle_box)
		btn.add_theme_stylebox_override("hover", hover_box)
		btn.add_theme_stylebox_override("focus", hover_box)
		btn.add_theme_stylebox_override("pressed", pressed_box)
		btn.add_theme_stylebox_override("disabled", disabled_box)
		btn.add_theme_color_override(
			"font_color", PixelTokens.TEXT_FOCUS if is_sel else PixelTokens.TEXT_PRIMARY
		)
		btn.add_theme_color_override("font_hover_color", PixelTokens.TEXT_GOLD)
		btn.add_theme_color_override("font_pressed_color", PixelTokens.TEXT_GOLD)
		btn.add_theme_color_override("font_disabled_color", PixelTokens.TEXT_MUTED)
	if suspend_button != null:
		var suspend_sel: bool = _selected == -1
		var suspend_box: StyleBoxFlat = _flat_box(
			PixelTokens.BG_ELEVATED, PixelTokens.BORDER_GOLD, 1, 3 * u, u
		)
		suspend_button.add_theme_font_size_override("font_size", msg_font)
		suspend_button.add_theme_stylebox_override("normal", normal_box if suspend_sel else suspend_box)
		suspend_button.add_theme_stylebox_override("hover", hover_box)
		suspend_button.add_theme_stylebox_override("focus", hover_box)
		suspend_button.add_theme_stylebox_override("pressed", pressed_box)
		suspend_button.add_theme_color_override(
			"font_color", PixelTokens.TEXT_FOCUS if suspend_sel else PixelTokens.TEXT_GOLD
		)
		suspend_button.add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)
		suspend_button.add_theme_color_override("font_pressed_color", PixelTokens.TEXT_FOCUS)
	message.add_theme_font_size_override("font_size", msg_font)
	message.add_theme_color_override(
		"font_color", PixelTokens.TEXT_WARNING if _is_error_notice else PixelTokens.TEXT_GOLD
	)
	message.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)


func _layout() -> void:
	if options == null:
		return
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	var factor: float = maxf(0.5, area.size.x / PixelTokens.NATIVE_WIDTH)
	_selector_surface.set_px_scale(u)
	_apply_styles()
	var touch_floor: float = minf(PixelTokens.MIN_TOUCH_PX, area.size.y * 0.12)
	var row_h: float = maxf(maxf(52.0, touch_floor), 18.0 * factor)
	var gap: float = maxf(8.0, float(PixelTokens.SPACE_SM * u))
	var bar_w: float = clampf(168.0 * factor, 180.0, maxf(96.0, area.size.x - 24.0 * factor))
	var row_count: int = _buttons.size() + (1 if _has_suspend else 0)
	var list_h: float = float(row_count) * row_h + float(maxi(0, row_count - 1)) * gap
	var pad_outer: float = maxf(14.0, float(6 * u))
	var min_y: float = area.position.y + pad_outer
	var max_y: float = maxf(min_y, area.end.y - list_h - pad_outer)
	var list_y: float = clampf(area.get_center().y - list_h * 0.5, min_y, max_y)
	var start_x: float = area.get_center().x - bar_w * 0.5
	var y_off: float = 0.0
	if suspend_button != null:
		suspend_button.visible = _has_suspend and options.visible
		if _has_suspend:
			suspend_button.custom_minimum_size = Vector2(bar_w, row_h)
			suspend_button.position = Vector2(start_x, list_y)
			suspend_button.size = Vector2(bar_w, row_h)
			y_off = row_h + gap
	options.position = Vector2(start_x, list_y + y_off)
	options.size = Vector2(bar_w, list_h - y_off)
	_selector_surface.position = Vector2(start_x - pad_outer, list_y - pad_outer)
	_selector_surface.size = Vector2(bar_w + pad_outer * 2.0, list_h + pad_outer * 2.0)
	_selector_surface.visible = options.visible
	for idx: int in range(_buttons.size()):
		_buttons[idx].custom_minimum_size = Vector2(bar_w, row_h)
		_buttons[idx].position = Vector2(0.0, float(idx) * (row_h + gap))
		_buttons[idx].size = Vector2(bar_w, row_h)
	var msg_h: float = maxf(28.0, 22.0 * factor)
	var prompt_y: float = area.position.y + area.size.y * 0.5 + 62.0 * factor
	var msg_y: float = (
		maxf(area.position.y + float(4 * u), _selector_surface.position.y - msg_h - float(4 * u))
		if options.visible
		else minf(area.end.y - msg_h - float(14 * u), prompt_y)
	)
	message.position = Vector2(area.position.x + float(6 * u), msg_y)
	message.size = Vector2(maxf(24.0, area.size.x - float(12 * u)), msg_h)
	if prologue != null:
		prologue.set_safe_area(_effective_safe_area())
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BORDER_OUTER)
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	draw_rect(area, PixelTokens.BG_DEEP)
	var u: int = maxi(1, _px_scale)
	var factor: float = maxf(0.5, area.size.x / PixelTokens.NATIVE_WIDTH)
	var center := Vector2(area.get_center().x, area.position.y + area.size.y * 0.44)
	if splash != null:
		var splash_size: Vector2 = Vector2(240.0, 172.0) * factor
		var splash_pos := Vector2(
			center.x - splash_size.x * 0.5,
			maxf(area.position.y + float(4 * u), center.y - 86.0 * factor)
		)
		var splash_rect := Rect2(splash_pos, splash_size)
		draw_rect(splash_rect.grow(float(2 * u)), PixelTokens.BORDER_OUTER)
		draw_rect(splash_rect.grow(float(u)), PixelTokens.BORDER_METAL)
		draw_texture_rect(splash, splash_rect, false)
	if not _logos.is_empty():
		var logo_tex: Texture2D = _logos[(_ticks / 2) % _logos.size()]
		var logo_size: Vector2 = Vector2(188.0, 43.0) * factor
		var logo_pos := Vector2(center.x - logo_size.x * 0.5, center.y - 21.0 * factor)
		draw_texture_rect(logo_tex, Rect2(logo_pos, logo_size), false)
	if options != null and options.visible:
		draw_rect(area, Color(PixelTokens.BG_DEEP, 0.58))
	if message != null and message.visible:
		if _is_error_notice:
			message.modulate.a = 1.0
			var pill_w: float = minf(
				area.size.x - float(16 * u), maxf(132.0 * factor, message.size.x * 0.78)
			)
			var pill_rect := Rect2(
				Vector2(area.get_center().x - pill_w * 0.5, message.position.y - float(2 * u)),
				Vector2(pill_w, message.size.y + float(4 * u))
			)
			PixelSurface.draw_surface(self, pill_rect, "danger", u, _assets, false, true, 0)
		else:
			var ribbon_w: float = minf(area.size.x, 180.0 * factor)
			var ribbon_rect := Rect2(
				Vector2(area.get_center().x - ribbon_w * 0.5, message.position.y - float(2 * u)),
				Vector2(ribbon_w, message.size.y + float(4 * u))
			)
			draw_rect(ribbon_rect, Color(PixelTokens.BG_DEEP, 0.52))
			var line_col := Color(PixelTokens.BORDER_GOLD, 0.45)
			draw_rect(Rect2(ribbon_rect.position, Vector2(ribbon_w, 1.0)), line_col)
			draw_rect(
				Rect2(ribbon_rect.position.x, ribbon_rect.end.y - 1.0, ribbon_w, 1.0), line_col
			)
			var pulse: float = 0.72 + 0.28 * absf(sin(float(_ticks) * 0.35))
			message.modulate.a = pulse


static func _flat_box(
	bg: Color, border: Color, border_w: int, pad_x: int, pad_y: int
) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	box.content_margin_left = pad_x
	box.content_margin_right = pad_x
	box.content_margin_top = pad_y
	box.content_margin_bottom = pad_y
	return box
