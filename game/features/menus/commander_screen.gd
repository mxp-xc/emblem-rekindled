# 友军指挥官与双项战术方针实时配置抽屉。
# 职责：提供暗石板底部半透明三行配置抽屉（指挥官人选、指令1 跟随/自动、指令2 防御/攻击），
# 修改即实时生效，底部仅保留单一主按钮（完成/开始战斗），无需老式确认/取消双软键。
extends Control

signal confirmed(configuration: Dictionary)
signal draft_changed(configuration: Dictionary)

const Enums = preload("res://core/domain_enums.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelStepper = preload("res://ui/primitives/pixel_stepper.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const ROW_TITLES: Array[String] = ["指挥官", "指令1", "指令2"]
const ROW_HINTS: Array[String] = ["统率友军核心角色", "跟随靠近 / 自动索敌", "原地防御 / 主动攻击"]

var draft: Dictionary = {}

var _initial: Dictionary = {}
var _assets: RefCounted
var _candidates: Array = []
var _main_surface: Control
var _heading: Label
var _subtitle: Label
var _portrait: TextureRect
var _row_cards: Array[Button] = []
var _labels: Array[Label] = []
var _hint_labels: Array[Label] = []
var _steppers: Array[Control] = []
var _confirm_button: Button
var _dismiss_on_scrim: bool = true
var _row: int = 0
var _safe_area: Rect2 = Rect2()
var _px_scale: int = 3


# 初始化三行指挥官配置界面控件树，或换章时原地重绑共享 UiAssets。
func setup(data: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	if _main_surface != null:
		_main_surface.bind_assets(_assets)
		for stepper: Control in _steppers:
			stepper.bind_assets(_assets)
		_refresh()
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_main_surface = PixelSurface.new()
	_main_surface.set_variant("window")
	_main_surface.set_show_shadow(false)
	_main_surface.bind_assets(_assets)
	add_child(_main_surface)
	_portrait = TextureRect.new()
	_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_portrait)
	_heading = Label.new()
	_heading.text = "指挥官配置"
	_heading.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_heading.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_heading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_heading)
	_subtitle = Label.new()
	_subtitle.text = "点击左右箭头即时生效"
	_subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_subtitle.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_subtitle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_subtitle)
	for index: int in range(3):
		var card := Button.new()
		card.name = "CommanderRow_%d" % index
		card.focus_mode = Control.FOCUS_NONE
		card.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		card.pressed.connect(_select_row.bind(index))
		card.mouse_entered.connect(_select_row.bind(index))
		add_child(card)
		_row_cards.append(card)
		var title_lbl := Label.new()
		title_lbl.text = ROW_TITLES[index]
		title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		title_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		card.add_child(title_lbl)
		_labels.append(title_lbl)
		var hint_lbl := Label.new()
		hint_lbl.text = ROW_HINTS[index]
		hint_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		hint_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		card.add_child(hint_lbl)
		_hint_labels.append(hint_lbl)
		var stepper := PixelStepper.new()
		stepper.name = "RowStepper_%d" % index
		stepper.focus_mode = Control.FOCUS_NONE
		stepper.prev_button.focus_mode = Control.FOCUS_NONE
		stepper.next_button.focus_mode = Control.FOCUS_NONE
		stepper.bind_assets(_assets)
		stepper.stepped.connect(func(dir: int) -> void: change(index, dir))
		add_child(stepper)
		_steppers.append(stepper)
	_confirm_button = Button.new()
	_confirm_button.name = "Confirm"
	_confirm_button.text = "完成"
	_confirm_button.focus_mode = Control.FOCUS_NONE
	_confirm_button.pressed.connect(commit)
	add_child(_confirm_button)
	gui_input.connect(_on_scrim_input)
	resized.connect(_layout)
	hide()


# 更新系统移动安全区并重排三行配置面板。
func set_safe_area(area: Rect2) -> void:
	if _safe_area == area:
		return
	_safe_area = area
	_layout()


# 载入当前可用指挥官候选与策略草稿，聚焦首行并呈现底部半透明军令抽屉。
func present(
	configuration: Dictionary, confirm_label: String = "完成", dismiss_on_scrim: bool = true
) -> void:
	_initial = configuration.duplicate(true)
	draft = configuration.duplicate(true)
	_dismiss_on_scrim = dismiss_on_scrim
	if _confirm_button != null:
		_confirm_button.text = confirm_label
	_row = 0
	var raw_candidates: Variant = draft.get("candidates", [])
	_candidates = raw_candidates if raw_candidates is Array else []
	_refresh()
	show()
	_layout()
	draft_changed.emit(draft.duplicate(true))


# 在指定行（0=指挥官，1=跟随/自动，2=防御/攻击）按方向步进草稿值。
func change(row: int, direction: int) -> void:
	_row = clampi(row, 0, 2)
	var delta_step: int = 1 if direction >= 0 else -1
	if _row == 0 and not _candidates.is_empty():
		var index: int = 0
		for candidate_idx: int in range(_candidates.size()):
			if int(_candidates[candidate_idx]["id"]) == int(draft.get("commander", -1)):
				index = candidate_idx
				break
		index = posmod(index + delta_step, _candidates.size())
		draft["commander"] = int(_candidates[index]["id"])
	elif _row == 1:
		draft["policy"] = int(draft.get("policy", 0)) ^ Enums.CommandPolicy.FOLLOW
	elif _row == 2:
		draft["policy"] = int(draft.get("policy", 0)) ^ Enums.CommandPolicy.DEFEND
	_refresh()
	draft_changed.emit(draft.duplicate(true))


# 提交当前指挥官与策略配置副本并发出 confirmed 信号。
func commit() -> void:
	draft_changed.emit({})
	confirmed.emit(draft.duplicate(true))


# 响应全局返回键/系统返回：即时保留当前配置并关闭抽屉。
func go_back() -> void:
	commit()


func _on_scrim_input(event: InputEvent) -> void:
	if not _dismiss_on_scrim or _main_surface == null:
		return
	var pos := Vector2(-1.0, -1.0)
	if (
		event is InputEventMouseButton
		and not event.pressed
		and not event.canceled
		and event.button_index == MOUSE_BUTTON_LEFT
	):
		pos = event.position
	elif event is InputEventScreenTouch and not event.pressed and not event.canceled:
		pos = event.position
	if pos.x >= 0.0 and not Rect2(_main_surface.position, _main_surface.size).has_point(pos):
		commit()
		get_viewport().set_input_as_handled()


# 处理上下切行、左右切换配置值，回车/空格直接确认提交。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	if event.keycode in [KEY_LEFT, KEY_RIGHT]:
		change(_row, -1 if event.keycode == KEY_LEFT else 1)
		return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		commit()
		return true
	return false


# 滚轮在三行配置项间循环移动高亮焦点行。
func handle_wheel(direction: int) -> void:
	_row = posmod(_row + (1 if direction >= 0 else -1), 3)
	_refresh()


func _select_row(index: int) -> void:
	var clamped: int = clampi(index, 0, 2)
	if _row == clamped:
		return
	_row = clamped
	_refresh()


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
	var u: int = maxi(1, PixelTokens.integer_scale(safe))
	var pad_y: float = maxf(14.0, float(6 * u))
	var gap_y: float = maxf(10.0, float(4 * u))
	var header_h: float = maxf(66.0, float(30 * u))
	var row_h: float = maxf(66.0, float(26 * u))
	var btn_h: float = maxf(52.0, float(18 * u))
	var needed_h: float = pad_y * 2.0 + header_h + row_h * 3.0 + gap_y * 4.0 + btn_h
	var drawer_h: float = clampf(maxf(safe.size.y * 0.48, needed_h), 320.0, safe.size.y * 0.78)
	return Rect2(
		Vector2(safe.position.x + (safe.size.x - width) * 0.5, safe.end.y - drawer_h),
		Vector2(width, drawer_h)
	)


func _refresh() -> void:
	if _steppers.is_empty():
		return
	var cmd_id: int = int(draft.get("commander", -1))
	var cmd_name: String = "—"
	for candidate: Dictionary in _candidates:
		if int(candidate["id"]) == cmd_id:
			cmd_name = str(candidate["name"])
			break
	var policy: int = int(draft.get("policy", 0))
	var can_cycle_cmd: bool = _candidates.size() > 1
	_steppers[0].set_value_text(cmd_name, can_cycle_cmd, can_cycle_cmd)
	_steppers[1].set_value_text(
		"跟随" if (policy & Enums.CommandPolicy.FOLLOW) != 0 else "自动", true, true
	)
	_steppers[2].set_value_text(
		"防御" if (policy & Enums.CommandPolicy.DEFEND) != 0 else "攻击", true, true
	)
	if _assets != null and cmd_id >= 0:
		_portrait.texture = _assets.portrait_for_unit(cmd_id, cmd_id)
		_portrait.visible = _portrait.texture != null
	else:
		_portrait.hide()
	_apply_row_styles()
	queue_redraw()


func _apply_row_styles() -> void:
	var u: int = maxi(1, _px_scale)
	var body_sz: int = PixelTokens.font_size("body", u)
	var label_sz: int = PixelTokens.font_size("label", u)
	for row_idx: int in range(_row_cards.size()):
		var focused: bool = row_idx == _row
		var card: Button = _row_cards[row_idx]
		var box := StyleBoxFlat.new()
		box.bg_color = PixelTokens.ROW_SELECTED if focused else Color(PixelTokens.BG_ELEVATED, 0.35)
		box.border_color = PixelTokens.BORDER_METAL
		box.set_border_width_all(1 if focused else 0)
		box.set_corner_radius_all(0)
		box.anti_aliasing = false
		card.add_theme_stylebox_override("normal", box)
		card.add_theme_stylebox_override("hover", box)
		card.add_theme_stylebox_override("pressed", box)
		card.add_theme_stylebox_override("focus", box)
		_labels[row_idx].add_theme_font_size_override("font_size", body_sz)
		_labels[row_idx].add_theme_color_override(
			"font_color", PixelTokens.TEXT_FOCUS if focused else PixelTokens.TEXT_PRIMARY
		)
		_labels[row_idx].add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
		_hint_labels[row_idx].add_theme_font_size_override("font_size", label_sz)
		_hint_labels[row_idx].add_theme_color_override(
			"font_color", PixelTokens.TEXT_GOLD if focused else PixelTokens.TEXT_SECONDARY
		)
		_hint_labels[row_idx].add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	if _confirm_button != null:
		var c_box := StyleBoxFlat.new()
		c_box.bg_color = PixelTokens.ROW_SELECTED
		c_box.border_color = PixelTokens.BORDER_GOLD
		c_box.set_border_width_all(1)
		c_box.set_corner_radius_all(0)
		c_box.anti_aliasing = false
		var c_hov: StyleBoxFlat = c_box.duplicate()
		c_hov.bg_color = PixelTokens.ROW_HOVER
		_confirm_button.add_theme_font_size_override("font_size", body_sz)
		_confirm_button.add_theme_stylebox_override("normal", c_box)
		_confirm_button.add_theme_stylebox_override("hover", c_hov)
		_confirm_button.add_theme_stylebox_override("pressed", c_hov)
		_confirm_button.add_theme_stylebox_override("focus", c_hov)
		_confirm_button.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
		_confirm_button.add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)


func _layout() -> void:
	if _main_surface == null:
		return
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(_effective_safe_area())
	var u: int = maxi(1, _px_scale)
	_main_surface.set_px_scale(u)
	for stepper: Control in _steppers:
		stepper.set_px_scale(u)
	_apply_row_styles()
	_main_surface.position = area.position
	_main_surface.size = area.size
	var pad_x: float = maxf(14.0, float(6 * u))
	var pad_y: float = maxf(14.0, float(6 * u))
	var gap_y: float = maxf(10.0, float(4 * u))
	var inner_w: float = maxf(64.0, area.size.x - pad_x * 2.0)
	var btn_h: float = maxf(52.0, float(18 * u))
	_confirm_button.position = Vector2(area.position.x + pad_x, area.end.y - btn_h - pad_y)
	_confirm_button.size = Vector2(inner_w, btn_h)
	_heading.add_theme_font_size_override("font_size", PixelTokens.font_size("heading", u))
	_heading.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	_subtitle.visible = true
	_subtitle.add_theme_font_size_override("font_size", PixelTokens.font_size("label", u))
	_subtitle.add_theme_color_override("font_color", PixelTokens.TEXT_SECONDARY)
	var head_line_h: float = maxf(30.0, _heading.get_combined_minimum_size().y)
	var sub_line_h: float = maxf(24.0, _subtitle.get_combined_minimum_size().y)
	var header_h: float = maxf(64.0, head_line_h + sub_line_h + 6.0)
	var head_pos := area.position + Vector2(pad_x, pad_y)
	var face_sz: float = maxf(0.0, minf(56.0, header_h - 4.0))
	if _portrait.visible and inner_w > face_sz * 2.6:
		_portrait.position = head_pos + Vector2(0.0, (header_h - face_sz) * 0.5)
		_portrait.size = Vector2(face_sz, face_sz)
	else:
		_portrait.size = Vector2.ZERO
	var title_left: float = (
		_portrait.position.x + _portrait.size.x + maxf(10.0, float(4 * u))
		if _portrait.size.x > 0.0
		else head_pos.x
	)
	var title_w: float = maxf(24.0, area.position.x + pad_x + inner_w - title_left)
	_heading.position = Vector2(title_left, head_pos.y)
	_heading.size = Vector2(title_w, head_line_h)
	_subtitle.position = Vector2(title_left, head_pos.y + head_line_h + 4.0)
	_subtitle.size = Vector2(title_w, sub_line_h)
	var rows_top: float = head_pos.y + header_h + gap_y
	var rows_avail_h: float = maxf(120.0, _confirm_button.position.y - gap_y - rows_top)
	var row_h: float = clampf((rows_avail_h - gap_y * 2.0) / 3.0, 52.0, float(44 * u))
	var total_rows_h: float = row_h * 3.0 + gap_y * 2.0
	var start_y: float = rows_top + maxf(0.0, (rows_avail_h - total_rows_h) * 0.5)
	for row_idx: int in range(3):
		var y: float = start_y + float(row_idx) * (row_h + gap_y)
		var card: Button = _row_cards[row_idx]
		card.position = Vector2(area.position.x + pad_x, y)
		card.size = Vector2(inner_w, row_h)
		var stepper_w: float = clampf(inner_w * 0.52, float(64 * u), inner_w - float(38 * u))
		var stepper_h: float = minf(maxf(PixelTokens.MIN_TOUCH_PX, float(18 * u)), row_h - 8.0)
		var stepper: Control = _steppers[row_idx]
		stepper.position = Vector2(
			card.position.x + inner_w - stepper_w - float(3 * u), y + (row_h - stepper_h) * 0.5
		)
		stepper.size = Vector2(stepper_w, stepper_h)
		var text_left: float = maxf(12.0, float(6 * u))
		var text_w: float = maxf(24.0, inner_w - stepper_w - text_left - float(5 * u))
		var show_hint: bool = row_h >= 54.0
		_labels[row_idx].position = Vector2(text_left, 4.0)
		_labels[row_idx].size = Vector2(text_w, (row_h - 8.0) * (0.52 if show_hint else 1.0))
		_hint_labels[row_idx].visible = show_hint
		_hint_labels[row_idx].position = Vector2(text_left, 4.0 + (row_h - 8.0) * 0.50)
		_hint_labels[row_idx].size = Vector2(text_w, (row_h - 8.0) * 0.48)
	queue_redraw()


func _draw() -> void:
	if _row >= 0 and _row < _row_cards.size():
		var u: int = maxi(1, _px_scale)
		var card: Button = _row_cards[_row]
		var indicator := Rect2(
			card.position + Vector2(float(2 * u), float(3 * u)),
			Vector2(float(2 * u), maxf(4.0, card.size.y - float(6 * u)))
		)
		draw_rect(indicator, PixelTokens.TEXT_GOLD)
