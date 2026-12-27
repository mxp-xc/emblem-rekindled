# 战后经验、升级与转职成长汇总面板（接入 PixelSurface、PixelRowButton 与 PixelTokens）。
# 闲置时零 _process 开销，支持触摸拖拽滚动、键盘/滚轮切换角色与转职新装备图标预览。
extends Control

signal confirmed

const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")

const STAT_LABELS: Array[String] = ["最大HP", "力量", "技巧", "速度", "魔力", "防御", "幸运", "移动"]
const STAT_KEYS: Array[String] = [
	"maxHp", "strength", "skill", "speed", "magic", "defense", "luck", "move"
]

var selected_index: int = 0
var panel: PanelContainer
var _rows: Array = []
var _buttons: Array[Button] = []
var _assets: RefCounted = null
var _heading: Label
var _details: Label
var _equipment: HBoxContainer
var _attributes: GridContainer
var _scroll: ScrollContainer
var _list: VBoxContainer
var _body: VBoxContainer
var _confirm: Button
var _area: Rect2 = Rect2()
var _active: bool = false
var _px_scale: int = 3
var _touch_id: int = -1
var _touch_start: Vector2 = Vector2.ZERO
var _touch_scroll: int = 0
var _touch_bar: bool = false
var _touch_dragged: bool = false


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	set_process(false)
	panel = PanelContainer.new()
	panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(20.0, 18.0))
	add_child(panel)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 8)
	panel.add_child(column)
	_heading = _make_label("成长结算", PixelTokens.TEXT_GOLD)
	column.add_child(_heading)
	_scroll = ScrollContainer.new()
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	column.add_child(_scroll)
	_body = VBoxContainer.new()
	_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_theme_constant_override("separation", 8)
	_scroll.add_child(_body)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 4)
	_body.add_child(_list)
	_details = _make_label("", PixelTokens.TEXT_GOLD)
	_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_body.add_child(_details)
	_equipment = HBoxContainer.new()
	_equipment.name = "PromotionEquipment"
	_equipment.add_theme_constant_override("separation", 8)
	_body.add_child(_equipment)
	_attributes = GridContainer.new()
	_attributes.columns = 2
	_attributes.add_theme_constant_override("h_separation", 12)
	_attributes.add_theme_constant_override("v_separation", 4)
	_body.add_child(_attributes)
	for _index: int in range(8):
		_attributes.add_child(_make_label("", PixelTokens.TEXT_SECONDARY))
	_confirm = Button.new()
	_confirm.name = "GrowthConfirm"
	_confirm.text = "确定"
	_confirm.custom_minimum_size.y = PixelTokens.MIN_TOUCH_PX
	_confirm.pressed.connect(confirm)
	column.add_child(_confirm)
	_body.minimum_size_changed.connect(_layout.call_deferred)
	resized.connect(_layout)
	hide()


# 绑定共享 UiAssets 供行按钮焦点光标与角饰绘制使用。
func bind_assets(assets: RefCounted) -> void:
	_assets = assets
	for btn: Button in _buttons:
		if btn.has_method("bind_assets"):
			btn.bind_assets(_assets)
	queue_redraw()


# 展示本轮经验/升级/转职结算行列表，默认高亮首位升级或转职角色。
func present(rows: Array) -> void:
	_touch_id = -1
	_rows = rows.duplicate(true)
	for child: Node in _list.get_children():
		_list.remove_child(child)
		child.queue_free()
	_buttons.clear()
	selected_index = 0
	var found_upgrade: bool = false
	for index: int in range(_rows.size()):
		var row: Dictionary = _rows[index]
		var upgraded: bool = (
			int(row["levelAfter"]) > int(row["levelBefore"]) or row.has("promotion")
		)
		if upgraded and not found_upgrade:
			selected_index = index
			found_upgrade = true
		var button := PixelRowButton.new()
		button.name = "GrowthUnit_%d" % int(row["unit"])
		button.bind_assets(_assets)
		button.set_px_scale(_px_scale)
		button.tooltip_text = str(row["name"])
		var level_str: String = (
			"Lv.%d→%d" % [int(row["levelBefore"]), int(row["levelAfter"])]
			if int(row["levelAfter"]) > int(row["levelBefore"])
			else "Lv.%d" % int(row["levelAfter"])
		)
		var increments: Array = row["increments"]
		var count: int = increments.filter(func(v: int) -> bool: return v > 0).size()
		var growth_tag: String = "EXP +%d" % int(row["amount"])
		if row.has("promotion"):
			growth_tag = "转职"
		elif upgraded:
			growth_tag = (
				"全属性+1" if increments.all(func(v: int) -> bool: return v == 1) else "%d项提升" % count
			)
		button.configure("%s  %s" % [str(row["name"]), level_str], growth_tag, null, true)
		button.set_value(
			growth_tag, PixelTokens.TEXT_GOLD if upgraded else PixelTokens.TEXT_SECONDARY
		)
		button.pressed.connect(_select.bind(index))
		button.focus_entered.connect(_select.bind(index))
		_list.add_child(button)
		_buttons.append(button)
	_active = true
	show()
	_select(selected_index)
	_layout()
	if not _buttons.is_empty():
		_buttons[selected_index].grab_focus()
		await get_tree().process_frame
		if _active and selected_index < _buttons.size():
			_scroll.ensure_control_visible(_buttons[selected_index])


# 确认关闭成长面板并发出 confirmed 信号。
func confirm() -> void:
	if not _active or not is_visible_in_tree():
		return
	_active = false
	_touch_id = -1
	hide()
	confirmed.emit()


# 处理确认键与上下键切换结算角色。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if event.is_action_pressed("ui_accept"):
		confirm()
		return true
	if event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	return false


# 滚轮切换角色列表或滚动详情内容。
func handle_wheel(direction: int, point: Vector2 = Vector2.INF) -> void:
	if _scroll.get_global_rect().has_point(point) and not _list.get_global_rect().has_point(point):
		_scroll.scroll_vertical += direction * 48
		return
	if not _buttons.is_empty():
		NavigableView.focus_index(_buttons, posmod(selected_index + direction, _buttons.size()))


# 更新安全显示区域并重新居中布局面板。
func set_content_area(area: Rect2) -> void:
	if area != _area:
		_touch_id = -1
	_area = area
	_layout()


func _select(index: int) -> void:
	if index < 0 or index >= _rows.size():
		return
	selected_index = index
	var row: Dictionary = _rows[index]
	var upgraded: bool = int(row["levelAfter"]) > int(row["levelBefore"]) or row.has("promotion")
	var exp_text: String = (
		"经验 %d→%d (+%d)"
		% [int(row["experienceBefore"]), int(row["experienceAfter"]), int(row["amount"])]
	)
	_details.text = "%s · %s · %s" % [str(row["name"]), exp_text, "升级详情" if upgraded else "本次未升级"]
	if row.has("promotion"):
		_details.text = (
			"%s · 转职\n%s→%s"
			% [str(row["name"]), str(row["classBeforeName"]), str(row["classAfterName"])]
		)
		if not str(row.get("newEquipment", "")).is_empty():
			_details.text += "\n新增装备：" + str(row["newEquipment"])
	for child: Node in _equipment.get_children():
		_equipment.remove_child(child)
		child.queue_free()
	var icons: Array = row.get("newEquipmentIcons", [])
	_equipment.visible = not icons.is_empty()
	for icon: Dictionary in icons:
		var image := TextureRect.new()
		image.name = "Equipment_" + str(icon["id"])
		image.texture = load(str(icon["texture"]))
		image.custom_minimum_size = Vector2(32, 32)
		image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		image.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		image.tooltip_text = str(icon["name"])
		_equipment.add_child(image)
	_attributes.visible = upgraded
	for pos: int in range(8):
		var label: Label = _attributes.get_child(pos)
		var inc: int = int(row["increments"][pos])
		label.text = (
			"%s  %d → %d%s"
			% [
				STAT_LABELS[pos],
				int(row["before"][pos]),
				int(row["after"][pos]),
				" (+%d)" % inc if inc > 0 else "",
			]
		)
		if row.has("promotion"):
			var promo_inc: int = int(row["promotion"]["increments"][STAT_KEYS[pos]])
			if promo_inc > 0:
				label.text += "\n转职 +%d" % promo_inc
		label.add_theme_color_override(
			"font_color", PixelTokens.TEXT_GOLD if inc > 0 else PixelTokens.TEXT_MUTED
		)
	_layout()


func _input(event: InputEvent) -> void:
	if not _active or not is_visible_in_tree():
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			if _touch_id != -1 or not _scroll.get_global_rect().has_point(event.position):
				return
			_touch_id = event.index
			_touch_start = event.position
			_touch_scroll = _scroll.scroll_vertical
			var bar: VScrollBar = _scroll.get_v_scroll_bar()
			_touch_bar = (
				bar.is_visible_in_tree() and bar.get_global_rect().has_point(event.position)
			)
			_touch_dragged = false
		elif event.index == _touch_id:
			_touch_id = -1
			if (
				not event.canceled
				and not _touch_dragged
				and not _touch_bar
				and event.position.distance_to(_touch_start) <= 8.0
			):
				for button: Button in _buttons:
					if button.get_global_rect().has_point(event.position):
						button.grab_focus()
						break
		else:
			return
	elif event is InputEventScreenDrag and event.index == _touch_id:
		var delta: Vector2 = event.position - _touch_start
		_touch_dragged = _touch_dragged or delta.length() > 8.0
		if _touch_dragged:
			if _touch_bar:
				var bar: VScrollBar = _scroll.get_v_scroll_bar()
				_scroll.scroll_vertical = (
					_touch_scroll
					+ roundi(delta.y * (bar.max_value - bar.min_value) / maxf(1.0, bar.size.y))
				)
			else:
				_scroll.scroll_vertical = _touch_scroll - roundi(delta.y)
	else:
		return
	get_viewport().set_input_as_handled()


func _layout() -> void:
	if panel == null:
		return
	var area: Rect2 = _area if _area.has_area() else Rect2(Vector2.ZERO, size)
	_px_scale = PixelTokens.integer_scale(area)
	var width: float = minf(640.0, maxf(240.0, area.size.x - 32.0))
	var heading_sz: int = PixelTokens.font_size("heading", _px_scale)
	var body_sz: int = PixelTokens.font_size("body", _px_scale)
	_heading.add_theme_font_size_override("font_size", heading_sz)
	_details.add_theme_font_size_override("font_size", body_sz)
	_attributes.columns = 2 if width >= 360.0 else 1
	for child: Node in _attributes.get_children():
		if child is Label:
			child.add_theme_font_size_override("font_size", body_sz)
	for btn: Button in _buttons:
		if btn.has_method("set_px_scale"):
			btn.set_px_scale(_px_scale)
	_confirm.add_theme_font_size_override("font_size", PixelTokens.font_size("label", _px_scale))
	var height: float = (
		panel.get_combined_minimum_size().y
		- _scroll.get_combined_minimum_size().y
		+ _body.get_combined_minimum_size().y
	)
	panel.size = Vector2(width, minf(height, maxf(160.0, area.size.y - 32.0)))
	panel.position = area.get_center() - panel.size * 0.5
	queue_redraw()


func _draw() -> void:
	if not visible or panel == null:
		return
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_SCRIM)
	PixelSurface.draw_surface(self, panel.get_rect(), "window", _px_scale, _assets, true, true, 0)


func _make_label(value: String, color: Color) -> Label:
	var label := Label.new()
	label.text = value
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color", color)
	return label
