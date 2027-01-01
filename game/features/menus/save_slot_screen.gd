# 四槽位世界进度存/读档管理界面。
# 职责：消费 WorldController.describe_save_slots() 毫秒级摘要记录，以像素档案卡片呈现进度详情，
# 集成 PixelStepper 档槽切换、四槽快捷标签、PixelConfirmModal 覆盖确认与 PixelSoftkeyBar 大热区软键栏。
extends Control

signal accepted(slot: int)
signal back_requested

const Constants = preload("res://core/domain_constants.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelConfirmModal = preload("res://ui/primitives/pixel_confirm_modal.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelStepper = preload("res://ui/primitives/pixel_stepper.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const SLOT_COUNT: int = Constants.SAVE_SLOT_COUNT

var slot: int = 0
var page: String = "slots"
var selector_rect: Rect2 = Rect2()
var detail_rect: Rect2 = Rect2()

var _assets: RefCounted
var _mode: String = "load"
var _records: Array[Dictionary] = []
var _notice: String = ""
var _safe_area: Rect2 = Rect2()
var _px_scale: int = 3
var _header_surface: Control
var _heading: Label
var _slot_tabs: Array[Button] = []
var _stepper: Control
var _card_surface: Control
var _badge_label: Label
var _duration_label: Label
var _location_label: Label
var _party_label: Label
var _details: Label
var _softkeys: Control
var _confirm_modal: Control


# 初始化四槽位档案控件树，或换章时原地重绑共享 UiAssets。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _header_surface != null:
		_header_surface.bind_assets(_assets)
		_stepper.bind_assets(_assets)
		_card_surface.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
		_confirm_modal.bind_assets(_assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_header_surface = PixelSurface.new()
	_header_surface.set_variant("header")
	_header_surface.set_show_corners(true)
	_header_surface.bind_assets(_assets)
	add_child(_header_surface)
	_heading = _make_label(HORIZONTAL_ALIGNMENT_CENTER)
	_header_surface.add_child(_heading)
	for idx: int in range(SLOT_COUNT):
		var tab := Button.new()
		tab.name = "SlotTab_%d" % idx
		tab.text = "#%d" % (idx + 1)
		tab.focus_mode = Control.FOCUS_NONE
		tab.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		tab.pressed.connect(_select_slot.bind(idx))
		NavigableView.connect_hover_focus(tab)
		add_child(tab)
		_slot_tabs.append(tab)
	_stepper = PixelStepper.new()
	_stepper.name = "SlotStepper"
	_stepper.focus_mode = Control.FOCUS_NONE
	_stepper.prev_button.focus_mode = Control.FOCUS_NONE
	_stepper.next_button.focus_mode = Control.FOCUS_NONE
	_stepper.bind_assets(_assets)
	_stepper.stepped.connect(change)
	add_child(_stepper)
	_card_surface = PixelSurface.new()
	_card_surface.set_variant("card")
	_card_surface.set_show_corners(true)
	_card_surface.set_show_shadow(true)
	_card_surface.bind_assets(_assets)
	_card_surface.mouse_filter = Control.MOUSE_FILTER_STOP
	_card_surface.gui_input.connect(_on_card_input)
	add_child(_card_surface)
	_badge_label = _make_label(HORIZONTAL_ALIGNMENT_LEFT)
	_card_surface.add_child(_badge_label)
	_duration_label = _make_label(HORIZONTAL_ALIGNMENT_RIGHT)
	_card_surface.add_child(_duration_label)
	_location_label = _make_label(HORIZONTAL_ALIGNMENT_LEFT)
	_card_surface.add_child(_location_label)
	_party_label = _make_label(HORIZONTAL_ALIGNMENT_LEFT)
	_card_surface.add_child(_party_label)
	_details = _make_label(HORIZONTAL_ALIGNMENT_CENTER)
	_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_card_surface.add_child(_details)
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.primary_button.focus_mode = Control.FOCUS_NONE
	_softkeys.back_button.focus_mode = Control.FOCUS_NONE
	_softkeys.primary_pressed.connect(_accept)
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	_confirm_modal = PixelConfirmModal.new()
	_confirm_modal.bind_assets(_assets)
	_confirm_modal.confirmed.connect(_on_overwrite_confirmed)
	_confirm_modal.cancelled.connect(_on_overwrite_cancelled)
	add_child(_confirm_modal)
	resized.connect(_layout)
	hide()


# 更新系统移动安全区并同步内部弹窗安全区与重排。
func set_safe_area(area: Rect2) -> void:
	if _safe_area == area:
		return
	_safe_area = area
	if _confirm_modal != null:
		_confirm_modal.set_safe_area(_effective_safe_area())
	_layout()


# 以指定模式（"save" | "load"）和四槽位摘要记录打开存/读档界面，默认聚焦槽位 0。
func present(mode: String, records: Array[Dictionary]) -> void:
	assert(mode in ["save", "load"] and records.size() == SLOT_COUNT)
	_mode = mode
	slot = 0
	refresh(records)
	show()


# 刷新四槽位记录数据并回到槽位浏览态。
func refresh(records: Array[Dictionary]) -> void:
	_records = records.duplicate(true)
	page = "slots"
	_notice = ""
	if _confirm_modal != null:
		_confirm_modal.hide()
	_render()


# 在当前选中槽位卡片上展示可恢复错误提示（保持当前槽位不跳转）。
func show_error(message: String) -> void:
	page = "slots"
	_notice = message
	if _confirm_modal != null:
		_confirm_modal.hide()
	_render()


# 按方向（-1 上一槽 / +1 下一槽）循环切换当前选中存档槽位。
func change(direction: int) -> void:
	if page != "slots":
		return
	slot = posmod(slot + (1 if direction >= 0 else -1), SLOT_COUNT)
	_notice = ""
	_render()


# 取消覆盖确认弹窗或关闭存读档界面并发出 back_requested。
func go_back() -> void:
	if page == "overwrite":
		page = "slots"
		_confirm_modal.hide()
		_render()
	else:
		hide()
		back_requested.emit()


# 处理槽位切换与确认键；覆盖确认态下支持左右切换确认/取消按钮。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if page == "overwrite":
		if event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]:
			_confirm_modal.step_focus(-1 if event.keycode in [KEY_LEFT, KEY_UP] else 1)
			return true
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			if not _confirm_modal.activate_focused():
				_on_overwrite_confirmed()
			return true
		return false
	match event.keycode:
		KEY_LEFT, KEY_RIGHT:
			change(-1 if event.keycode == KEY_LEFT else 1)
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			_accept()
		KEY_UP, KEY_DOWN:
			pass
		_:
			return false
	return true


# 滚轮步进当前存档槽位（覆盖确认弹窗开启时仅在弹窗按钮间切换焦点，不切槽位）。
func handle_wheel(direction: int) -> void:
	if page == "overwrite":
		_confirm_modal.step_focus(direction)
		return
	change(direction)


func _select_slot(target_slot: int) -> void:
	if page != "slots" or target_slot < 0 or target_slot >= SLOT_COUNT:
		return
	slot = target_slot
	_notice = ""
	_render()


func _on_card_input(event: InputEvent) -> void:
	if page != "slots":
		return
	var clicked: bool = (
		event is InputEventMouseButton
		and not event.pressed
		and not event.canceled
		and event.button_index == MOUSE_BUTTON_LEFT
	)
	var tapped: bool = event is InputEventScreenTouch and not event.pressed and not event.canceled
	if clicked or tapped:
		_accept()


func _accept() -> void:
	if _records.is_empty():
		return
	if page == "overwrite":
		_on_overwrite_confirmed()
		return
	var status: String = str(_records[slot].get("status", "empty"))
	if _mode == "save" and status != "empty":
		page = "overwrite"
		_render()
		_confirm_modal.present("确定覆盖存档 %d 的原有记录吗？" % (slot + 1), "覆盖存档确认", "确认覆盖", "取消", false)
	elif _mode == "save" or status != "empty":
		accepted.emit(slot)


func _on_overwrite_confirmed() -> void:
	page = "slots"
	_confirm_modal.hide()
	_render()
	accepted.emit(slot)


func _on_overwrite_cancelled() -> void:
	page = "slots"
	_render()


func _render() -> void:
	if _heading == null:
		return
	_heading.text = "记录存档" if _mode == "save" else "读取存档"
	_stepper.set_value_text("存档 %d/%d" % [slot + 1, SLOT_COUNT], true, true)
	var rec: Dictionary = _records[slot] if slot < _records.size() else {"status": "empty"}
	var status: String = str(rec.get("status", "empty"))
	for idx: int in range(_slot_tabs.size()):
		var tab_rec: Dictionary = _records[idx] if idx < _records.size() else {"status": "empty"}
		var occupied: bool = str(tab_rec.get("status", "empty")) == "world"
		var damaged: bool = str(tab_rec.get("status", "empty")) == "invalid"
		var tag: String = "★" if occupied else ("!" if damaged else "空")
		_slot_tabs[idx].text = "%d·%s" % [idx + 1, tag]
	var can_confirm: bool = _mode == "save" or status != "empty"
	_softkeys.configure_primary("记录" if _mode == "save" else "读取", page == "slots", can_confirm)
	_softkeys.configure_back("返回", page == "slots", true)
	if not _notice.is_empty():
		_card_surface.set_variant("danger")
		_set_structured_card_visible(false)
		_details.text = _notice
		_details.add_theme_color_override("font_color", PixelTokens.TEXT_WARNING)
	elif status == "empty":
		_card_surface.set_variant("inset")
		_set_structured_card_visible(false)
		_details.text = "(空)\n尚无世界进度记录"
		_details.add_theme_color_override("font_color", PixelTokens.TEXT_MUTED)
	elif status == "world":
		_card_surface.set_variant("card")
		_populate_world_card(rec)
	else:
		_card_surface.set_variant("danger")
		_set_structured_card_visible(false)
		_details.text = "存档无法读取，原记录已保留。"
		_details.add_theme_color_override("font_color", PixelTokens.TEXT_DANGER)
	var show_slots: bool = page == "slots"
	_header_surface.visible = show_slots
	_stepper.visible = show_slots
	_card_surface.visible = show_slots
	_softkeys.hide()
	for tab_btn: Button in _slot_tabs:
		tab_btn.visible = show_slots
	_layout()


func _populate_world_card(rec: Dictionary) -> void:
	var summary: Variant = rec.get("summary", {})
	var has_summary: bool = summary is Dictionary and not summary.is_empty()
	var step_label: String = str(rec.get("stepLabel", ""))
	var loc_name: String = str(rec.get("locationName", ""))
	var duration: String = str(rec.get("duration", ""))
	if not has_summary and step_label.is_empty():
		_set_structured_card_visible(false)
		_details.text = str(rec.get("description", ""))
		_details.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
		return
	var completed: bool = (
		bool(summary.get("chapterCompleted", false)) if has_summary else step_label == "通关"
	)
	_badge_label.text = ("★ 通关档案" if completed else "◆ %s" % step_label)
	_badge_label.add_theme_color_override(
		"font_color", PixelTokens.TEXT_GOLD if completed else PixelTokens.TEXT_FOCUS
	)
	_duration_label.text = "时长 %s" % (duration if not duration.is_empty() else "—:—")
	_duration_label.add_theme_color_override("font_color", PixelTokens.TEXT_SECONDARY)
	_location_label.text = loc_name if not loc_name.is_empty() else "未知据点"
	_location_label.add_theme_color_override("font_color", PixelTokens.TEXT_PRIMARY)
	if has_summary:
		var leader: String = str(summary.get("leaderName", ""))
		var level: int = int(summary.get("leaderLevel", 1))
		var party_cnt: int = int(summary.get("partyCount", 0))
		var gold: int = int(summary.get("gold", 0))
		var leader_part: String = "%s Lv.%d  ·  " % [leader, level] if not leader.is_empty() else ""
		_party_label.text = "%s队伍 %d人  ·  资金 %dG" % [leader_part, party_cnt, gold]
	else:
		_party_label.text = ""
	_party_label.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	_details.text = str(rec.get("description", "%s\n%s\n%s" % [step_label, loc_name, duration]))
	_set_structured_card_visible(true)
	_details.hide()


func _set_structured_card_visible(enabled: bool) -> void:
	_badge_label.visible = enabled
	_duration_label.visible = enabled
	_location_label.visible = enabled
	_party_label.visible = enabled
	_details.visible = not enabled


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


func _apply_tab_styles(u: int) -> void:
	var cap_sz: int = PixelTokens.font_size("caption", u)
	var b_w: int = maxi(1, u / 2)
	for idx: int in range(_slot_tabs.size()):
		var btn: Button = _slot_tabs[idx]
		var active: bool = idx == slot
		btn.add_theme_font_size_override("font_size", cap_sz)
		var bg: Color = PixelTokens.ROW_SELECTED if active else PixelTokens.BG_ELEVATED
		var border: Color = PixelTokens.BORDER_GOLD if active else PixelTokens.BORDER_METAL
		var box := StyleBoxFlat.new()
		box.bg_color = bg
		box.border_color = border
		box.set_border_width_all(maxi(2, u - 1) if active else b_w)
		box.set_corner_radius_all(0)
		box.anti_aliasing = false
		btn.add_theme_stylebox_override("normal", box)
		btn.add_theme_stylebox_override("hover", box)
		btn.add_theme_stylebox_override("pressed", box)
		btn.add_theme_stylebox_override("focus", box)
		btn.add_theme_color_override(
			"font_color", PixelTokens.TEXT_FOCUS if active else PixelTokens.TEXT_SECONDARY
		)


func _layout() -> void:
	if _header_surface == null:
		return
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	_header_surface.set_px_scale(u)
	_stepper.set_px_scale(u)
	_card_surface.set_px_scale(u)
	_softkeys.set_px_scale(u)
	_confirm_modal.set_safe_area(_effective_safe_area())
	_apply_tab_styles(u)
	var pad_x: float = float(PixelTokens.SPACE_SM * u)
	var gap_y: float = float(PixelTokens.SPACE_SM * u)
	var content_w: float = maxf(64.0, area.size.x - pad_x * 2.0)
	var header_h: float = maxf(float(26 * u), minf(PixelTokens.MIN_TOUCH_PX, area.size.y * 0.14))
	_header_surface.position = area.position + Vector2(pad_x, gap_y)
	_header_surface.size = Vector2(content_w, header_h)
	_heading.position = Vector2.ZERO
	_heading.size = _header_surface.size
	_heading.add_theme_font_size_override("font_size", PixelTokens.font_size("heading", u))
	_heading.add_theme_color_override("font_color", PixelTokens.TEXT_GOLD)
	var bar_h: float = minf(
		maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u)), area.size.y * 0.18
	)
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	var tabs_y: float = _header_surface.position.y + header_h + gap_y
	var tab_h: float = maxf(44.0, float(18 * u))
	var tab_gap: float = float(PixelTokens.SPACE_XS * u)
	var tab_w: float = (content_w - tab_gap * float(SLOT_COUNT - 1)) / float(SLOT_COUNT)
	for idx: int in range(_slot_tabs.size()):
		_slot_tabs[idx].position = Vector2(
			area.position.x + pad_x + float(idx) * (tab_w + tab_gap), tabs_y
		)
		_slot_tabs[idx].size = Vector2(maxf(16.0, tab_w), tab_h)
	var step_y: float = tabs_y + tab_h + gap_y
	var step_h: float = minf(maxf(PixelTokens.MIN_TOUCH_PX, float(17 * u)), area.size.y * 0.16)
	selector_rect = Rect2(Vector2(area.position.x + pad_x, step_y), Vector2(content_w, step_h))
	_stepper.position = selector_rect.position
	_stepper.size = selector_rect.size
	var card_y: float = selector_rect.end.y + gap_y
	var avail_card_h: float = maxf(float(48 * u), area.end.y - gap_y - card_y)
	var card_h: float = minf(avail_card_h, maxf(180.0, float(118 * u)))
	detail_rect = Rect2(Vector2(area.position.x + pad_x, card_y), Vector2(content_w, card_h))
	_card_surface.position = detail_rect.position
	_card_surface.size = detail_rect.size
	var inner: Rect2 = _card_surface.content_rect().grow(-maxf(14.0, float(6 * u)))
	var row_h: float = maxf(14.0, inner.size.y * 0.24)
	_badge_label.position = inner.position
	_badge_label.size = Vector2(inner.size.x * 0.58, row_h)
	_badge_label.add_theme_font_size_override("font_size", PixelTokens.font_size("body", u))
	_duration_label.position = Vector2(inner.position.x + inner.size.x * 0.58, inner.position.y)
	_duration_label.size = Vector2(inner.size.x * 0.42, row_h)
	_duration_label.add_theme_font_size_override("font_size", PixelTokens.font_size("label", u))
	_location_label.position = Vector2(inner.position.x, inner.position.y + row_h + float(u))
	_location_label.size = Vector2(inner.size.x, row_h * 1.15)
	_location_label.add_theme_font_size_override("font_size", PixelTokens.font_size("heading", u))
	_party_label.position = Vector2(inner.position.x, inner.end.y - row_h)
	_party_label.size = Vector2(inner.size.x, row_h)
	_party_label.add_theme_font_size_override("font_size", PixelTokens.font_size("label", u))
	_details.position = inner.position
	_details.size = inner.size
	_details.add_theme_font_size_override("font_size", PixelTokens.font_size("body", u))
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BORDER_OUTER)
	var area: Rect2 = _portrait_canvas()
	if area.has_area():
		PixelSurface.draw_surface(self, area, "window", _px_scale, _assets, false, false, 0)


static func _make_label(align: HorizontalAlignment) -> Label:
	var label := Label.new()
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	return label
