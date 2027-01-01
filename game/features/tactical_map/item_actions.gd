# 战场角色持有物品操作界面（使用 / 装备 / 丢弃 三级菜单 + 底部详情预览 + 模态二次确认）。
# 全面接入共享 res://ui/item_details.gd、PixelSurface、PixelRowButton、PixelSoftkeyBar、
# PixelConfirmModal、NavigableView 与 UiAssets，保留全部节点语义名与单击预览/再次点击确认契约。
extends Control

signal intent(kind: String, details: Dictionary)

const Details = preload("res://ui/item_details.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelConfirmModal = preload("res://ui/primitives/pixel_confirm_modal.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const OPERATION_ORDER: Array[String] = ["use", "equip", "discard"]
const NAMES: Dictionary = {"use": "使用", "equip": "装备", "discard": "丢弃"}

var page: String = "operations"
var operation: String = ""

var _assets: RefCounted = null
var _safe_box: Control = null
var _options: Dictionary = {}
var _information: Dictionary = {}
var _panel: PanelContainer = null
var _surface: Control = null
var _rows: VBoxContainer = null
var _details: Control = null
var _softkeys: Control = null
var _confirm_modal: Control = null
var _confirm: Button = null
var _back: Button = null
var _selected: Dictionary = {}
var _click_selected: String = ""
var _px_scale: int = 3


# 初始化或原地重绑物品操作界面与共享 UiAssets 缓存（换关不销毁重建主面板子树）。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _panel != null:
		_surface.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
		_confirm_modal.bind_assets(_assets)
		_rebind_details(content)
		for child: Node in _rows.get_children():
			if child.has_method("bind_assets"):
				child.bind_assets(_assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_safe_box = SafeViewportBox.new()
	_safe_box.landscape_adaptive = false
	_safe_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_safe_box)
	_panel = PanelContainer.new()
	_panel.name = "OperationPanel"
	add_child(_panel)
	_surface = PixelSurface.new()
	_surface.name = "Surface"
	_surface.set_variant("window")
	_surface.set_show_corners(true)
	_surface.set_show_shadow(true)
	_surface.bind_assets(_assets)
	_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_surface)
	var panel_margin := MarginContainer.new()
	panel_margin.name = "PanelMargin"
	_panel.add_child(panel_margin)
	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	_rows.add_theme_constant_override("separation", PixelTokens.SPACE_SM)
	panel_margin.add_child(_rows)
	_details = Details.new()
	_details.name = "ItemDetails"
	add_child(_details)
	_details.setup(content)
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.name = "SoftkeyBar"
	_softkeys.bind_assets(_assets)
	_softkeys.primary_button.focus_mode = Control.FOCUS_NONE
	_softkeys.back_button.focus_mode = Control.FOCUS_NONE
	_softkeys.configure_primary("确认", false, false)
	_softkeys.configure_back("返回", true, true)
	_softkeys.primary_pressed.connect(_on_primary_softkey)
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	_confirm_modal = PixelConfirmModal.new()
	_confirm_modal.name = "ConfirmModal"
	_confirm_modal.bind_assets(_assets)
	_confirm_modal.confirmed.connect(_on_modal_confirmed)
	_confirm_modal.cancelled.connect(go_back)
	add_child(_confirm_modal)
	_confirm = _confirm_modal.confirm_button
	_back = _softkeys.back_button
	resized.connect(_layout)
	_panel.minimum_size_changed.connect(_layout)
	hide()


# 更新系统安全区边界并同步刷新模态确认框与列表布局。
func set_safe_area(area: Rect2) -> void:
	if _safe_box != null:
		_safe_box.set_safe_area(area)
	if _confirm_modal != null:
		_confirm_modal.set_safe_area(area)
	_layout()


# 打开物品操作首层菜单（使用/装备/丢弃）。
func present(options: Dictionary, information: Dictionary) -> void:
	_options = options
	_information = information
	page = "operations"
	operation = ""
	_selected = {}
	_click_selected = ""
	show()
	_render()


# 在装备或丢弃提交后按最新可用项原地刷新列表；若已无任何可操作物品则自动关闭。
func refresh(options: Dictionary, information: Dictionary) -> void:
	_options = options
	_information = information
	if options.is_empty():
		_confirm_modal.hide()
		hide()
		intent.emit("closed", {})
		return
	page = "items" if _options.has(operation) else "operations"
	_render()


# 按 confirm -> items -> operations -> closed 顺序逐级回退。
func go_back() -> void:
	match page:
		"confirm":
			page = "items"
		"items":
			page = "operations"
		_:
			_confirm_modal.hide()
			hide()
			intent.emit("closed", {})
			return
	_render()


# 处理键盘方向导航、详情切页与确认提交。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if page == "operations":
		if event.keycode in [KEY_UP, KEY_DOWN]:
			handle_wheel(-1 if event.keycode == KEY_UP else 1)
			return true
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			return NavigableView.activate_focused(_rows.get_children())
		return false
	if page == "items":
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			if not _selected.is_empty():
				_ask(_selected)
			return true
		if event.keycode in [KEY_LEFT, KEY_RIGHT]:
			_details.cycle()
			return true
		if event.keycode in [KEY_UP, KEY_DOWN]:
			handle_wheel(-1 if event.keycode == KEY_UP else 1)
			return true
		return false
	if page == "confirm":
		if event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]:
			_confirm_modal.step_focus(-1 if event.keycode in [KEY_LEFT, KEY_UP] else 1)
			return true
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			if _confirm_modal.cancel_button.has_focus():
				go_back()
			else:
				_accept()
			return true
	return false


# 处理鼠标滚轮在操作项或持有物品行之间步进焦点（确认弹窗期间保持静止防误触）。
func handle_wheel(direction: int) -> void:
	if page == "confirm" or _rows == null:
		return
	NavigableView.step_buttons(_rows.get_children(), direction)
	if page == "items":
		_click_selected = str(_selected.get("id", ""))


func _rebind_details(content: Dictionary) -> void:
	var idx: int = _details.get_index()
	remove_child(_details)
	_details.queue_free()
	_details = Details.new()
	_details.name = "ItemDetails"
	add_child(_details)
	move_child(_details, idx)
	_details.setup(content)


func _render() -> void:
	for child: Node in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	var confirming: bool = page == "confirm"
	_panel.visible = not confirming
	_details.visible = page == "items"
	_softkeys.visible = not confirming
	if page == "operations":
		_softkeys.configure_primary("选择", false, false)
		_softkeys.configure_back("返回", true, true)
		for kind: String in OPERATION_ORDER:
			if _options.has(kind):
				var op_btn: Button = _create_row(str(NAMES[kind]), "", null)
				op_btn.name = kind.capitalize()
				op_btn.pressed.connect(_choose_operation.bind(kind))
				_rows.add_child(op_btn)
		_confirm_modal.hide()
		NavigableView.grab_first_enabled(_rows.get_children())
	elif page == "items":
		_softkeys.configure_primary("确认", true, true)
		_softkeys.configure_back("返回", true, true)
		var target_btn: Button = null
		for held: Dictionary in _options.get(operation, []):
			var tid: int = int(held["templateId"])
			var meta: Dictionary = _assets.item_meta(tid)
			var title: String = _extract_item_name(meta)
			var dur: int = int(held.get("durability", 0))
			var dur_str: String = "-" if dur <= 0 else str(dur)
			var item_btn: Button = _create_row(title, dur_str, _assets.item_icon(tid))
			item_btn.name = "Item_" + str(tid)
			item_btn.reserve_icon_slot = true
			item_btn.focus_entered.connect(_select.bind(held))
			item_btn.pressed.connect(_item_pressed.bind(held))
			_rows.add_child(item_btn)
			if str(held["id"]) == str(_selected.get("id", "")):
				target_btn = item_btn
		_confirm_modal.hide()
		if target_btn == null and _rows.get_child_count() > 0:
			target_btn = _rows.get_child(0) as Button
		if target_btn != null:
			if target_btn.is_inside_tree():
				target_btn.grab_focus()
			var list: Array = _options.get(operation, [])
			var focus_idx: int = target_btn.get_index()
			if focus_idx >= 0 and focus_idx < list.size():
				_select(list[focus_idx])
	else:
		var tid: int = int(_selected.get("templateId", 0))
		var item_name: String = _extract_item_name(_assets.item_meta(tid))
		var op_label: String = str(NAMES.get(operation, ""))
		_confirm_modal.present(
			"确认要%s%s吗？" % [op_label, item_name],
			"%s确认" % op_label,
			"确认",
			"取消",
			operation == "discard"
		)
		if operation != "discard" and _confirm_modal.confirm_button.is_inside_tree():
			_confirm_modal.confirm_button.grab_focus()
	_layout()


func _choose_operation(kind: String) -> void:
	operation = kind
	_selected = {}
	_click_selected = ""
	page = "items"
	_render()


func _select(held: Dictionary) -> void:
	if str(_selected.get("id", "")) != str(held["id"]):
		_click_selected = ""
	_selected = held
	var derived: Dictionary = _information.get(held["id"], {}) if operation == "equip" else {}
	_details.present(held, derived)


func _item_pressed(held: Dictionary) -> void:
	if page != "items":
		return
	if _click_selected == str(held["id"]):
		_ask(held)
	else:
		_select(held)
		_click_selected = str(held["id"])


func _ask(held: Dictionary) -> void:
	if held.is_empty():
		return
	_selected = held
	_click_selected = str(held["id"])
	if operation == "equip":
		intent.emit("equip", {"item": _selected["id"]})
		return
	page = "confirm"
	_render()


func _on_primary_softkey() -> void:
	if page == "confirm":
		_accept()
	elif page == "items" and not _selected.is_empty():
		_ask(_selected)
	elif page == "operations":
		NavigableView.activate_focused(_rows.get_children())


func _on_modal_confirmed() -> void:
	_accept()
	if visible and page == "confirm":
		_confirm_modal.show()


func _accept() -> void:
	if page == "confirm" and not _selected.is_empty():
		intent.emit(operation, {"item": _selected["id"]})


func _layout() -> void:
	if _panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var area: Rect2 = (
		_safe_box.content_area()
		if _safe_box != null and _safe_box.content_area().has_area()
		else PixelTheme.portrait_area(size)
	)
	_px_scale = PixelTokens.integer_scale(area)
	var factor: float = maxf(1.0, area.size.x / PixelTokens.NATIVE_WIDTH)
	_surface.set_px_scale(_px_scale)
	_softkeys.set_px_scale(_px_scale)
	var margin: int = maxi(12, 5 * _px_scale)
	_panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(0.0, 0.0))
	var pm: MarginContainer = _panel.get_node_or_null("PanelMargin") as MarginContainer
	if pm != null:
		pm.add_theme_constant_override("margin_left", margin)
		pm.add_theme_constant_override("margin_right", margin)
		pm.add_theme_constant_override("margin_top", margin)
		pm.add_theme_constant_override("margin_bottom", margin)
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * _px_scale))
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	var details_h: float = 45.0 * factor
	_details.position = Vector2(area.position.x, _softkeys.position.y - details_h)
	_details.size = Vector2(area.size.x, details_h)
	var bottom_limit: float = _details.position.y if page == "items" else _softkeys.position.y
	var usable_h: float = maxf(96.0, bottom_limit - area.position.y - float(8 * _px_scale))
	var row_count: int = maxi(1, _rows.get_child_count())
	var max_rows_h: float = maxf(36.0, usable_h - float(margin * 2 + row_count * 2))
	var row_h: float = minf(
		maxf(PixelTokens.MIN_TOUCH_PX, float(17 * _px_scale)),
		maxf(34.0, floorf(max_rows_h / float(row_count)))
	)
	var target_panel_w: float = minf(
		maxf(160.0, area.size.x - float(12 * _px_scale)),
		float((118 if page == "items" else 84) * _px_scale)
	)
	var row_w: float = maxf(120.0, target_panel_w - float(margin * 2))
	for child: Node in _rows.get_children():
		if child is Control:
			if child.has_method("set_px_scale"):
				child.call("set_px_scale", _px_scale)
			(child as Control).custom_minimum_size = Vector2(row_w, row_h)
	_panel.size = Vector2(target_panel_w, _panel.get_combined_minimum_size().y)
	var center_zone := Rect2(
		area.position, Vector2(area.size.x, maxf(_panel.size.y, bottom_limit - area.position.y))
	)
	_panel.position = Vector2(
		center_zone.get_center().x - _panel.size.x * 0.5,
		maxf(area.position.y + 4.0, center_zone.get_center().y - _panel.size.y * 0.5)
	)


func _create_row(title: String, right_val: String, icon_tex: Texture2D) -> Button:
	var row := PixelRowButton.new()
	row.bind_assets(_assets)
	row.set_px_scale(_px_scale)
	row.configure(title, right_val, icon_tex, true)
	return row


static func _extract_item_name(meta: Dictionary) -> String:
	var raw_name: Variant = meta.get("name", "")
	if raw_name is Dictionary:
		return str(raw_name.get("text", ""))
	return str(raw_name)
