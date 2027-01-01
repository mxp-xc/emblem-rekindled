# 战场武器/法杖选择、地图瞄准、修理物品/传送落点二级选择与战前预测统一视图。
# 改用共享设计系统 res://ui/combat_hud.gd 与 res://ui/item_details.gd（零跨 feature 耦合），
# 接入 PixelSurface、PixelRowButton、PixelSoftkeyBar（>=48dp 热区）、NavigableView 与 UiAssets，
# 并公开 confirm_current() 供 TacticalController 直接调用。
extends Control

signal intent(kind: String, details: Dictionary)

const CombatHud = preload("res://ui/combat_hud.gd")
const ItemDetails = preload("res://ui/item_details.gd")
const MapForecast = preload("res://features/tactical_map/map_attack_forecast.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const UNAVAILABLE_TEXTS: Dictionary = {
	"ROUND_UNAVAILABLE": "本回合不可使用",
	"NO_ATTACK_TARGETS": "没有可攻击的目标",
	"MAP_EFFECT_UNAVAILABLE": "地图效果尚未就绪",
	"INVALID_MAP_ATTACK_RULE": "地图攻击配置无效",
}

var page: String = "items"
var action_kind: String = "attack"
var target_id: int = -1
var quick_forecast: bool = false

var _content: Dictionary = {}
var _assets: RefCounted = null
var _safe_box: Control = null
var _items: Array = []
var _targets: Array = []
var _panel: PanelContainer = null
var _surface: Control = null
var _rows: VBoxContainer = null
var _repair_rows: VBoxContainer = null
var _repair_items: Array = []
var _repair_index: int = 0
var _destination: Vector2i = Vector2i.ZERO
var _footer: Control = null
var _hud: Control = null
var _map_forecast: Control = null
var _unavailable_card: PanelContainer = null
var _unavailable: Label = null
var _softkeys: Control = null
var _confirm: Button = null
var _back: Button = null
var _item_index: int = 0
var _left_side: bool = true
var _confirmed: bool = false
var _can_switch_weapon: bool = false
var _px_scale: int = 3


# 初始化或原地重绑目标选择与预报组件树，复用共享 UiAssets 消除重复加载界面贴图。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_content = content
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _panel != null:
		_surface.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
		_map_forecast.setup(content, _assets)
		if _hud.resized.is_connected(_hud.queue_redraw):
			_hud.resized.disconnect(_hud.queue_redraw)
		_hud.setup(content)
		var idx: int = _footer.get_index()
		remove_child(_footer)
		_footer.queue_free()
		_footer = ItemDetails.new()
		_footer.name = "ItemDetails"
		add_child(_footer)
		move_child(_footer, idx)
		_footer.setup(content)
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
	_panel.name = "ItemSelectionPanel"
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
	_rows.add_theme_constant_override("separation", PixelTokens.SPACE_SM)
	panel_margin.add_child(_rows)
	_repair_rows = VBoxContainer.new()
	_repair_rows.add_theme_constant_override("separation", PixelTokens.SPACE_SM)
	_repair_rows.hide()
	panel_margin.add_child(_repair_rows)
	_footer = ItemDetails.new()
	_footer.name = "ItemDetails"
	add_child(_footer)
	_footer.setup(content)
	_hud = CombatHud.new()
	_hud.name = "CombatHud"
	add_child(_hud)
	_hud.setup(content)
	_map_forecast = MapForecast.new()
	_map_forecast.name = "MapAttackForecast"
	add_child(_map_forecast)
	_map_forecast.setup(content, _assets)
	_unavailable_card = PanelContainer.new()
	_unavailable_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_unavailable_card)
	_unavailable = Label.new()
	_unavailable.name = "UnavailableReason"
	_unavailable.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_unavailable.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_unavailable.add_theme_color_override("font_color", PixelTokens.TEXT_WARNING)
	_unavailable.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	_unavailable.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_unavailable_card.add_child(_unavailable)
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.primary_button.focus_mode = Control.FOCUS_NONE
	_softkeys.back_button.focus_mode = Control.FOCUS_NONE
	_softkeys.primary_pressed.connect(confirm_current)
	_softkeys.secondary_pressed.connect(_on_switch_weapon_pressed)
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	_confirm = _softkeys.primary_button
	_back = _softkeys.back_button
	resized.connect(_layout)
	_panel.minimum_size_changed.connect(_layout)
	hide()


# 更新系统安全区边界，确保战前预测顶底面板与底部软键避开异形屏遮挡。
func set_safe_area(area: Rect2) -> void:
	if _safe_box != null:
		_safe_box.set_safe_area(area)
	if _hud != null:
		_hud.set_safe_area(area)
	_layout()


# 打开候选武器或法杖列表（保留 Weapon_<tid> 与 Staff_<idx> 节点命名及不可用原因展示）。
func present(items: Array, action: String = "attack", left_side: bool = true) -> void:
	_items = items
	action_kind = action
	_left_side = left_side
	_item_index = 0
	target_id = -1
	_targets = []
	_confirmed = false
	_clear_container(_rows)
	for index: int in range(_items.size()):
		var entry: Dictionary = _items[index]
		var held: Dictionary = entry["item"]
		var tid: int = int(held["templateId"])
		var available: bool = bool(entry.get("available", true))
		var node_name: String = "Staff_%d" % index if action_kind == "heal" else "Weapon_%d" % tid
		var btn: Button = _create_item_row(node_name, held, available)
		btn.focus_entered.connect(_select_item.bind(index))
		btn.pressed.connect(_choose_item.bind(index))
		_rows.add_child(btn)
	_show_items()
	show()
	NavigableView.focus_index(_rows.get_children(), 0)
	_select_item(0)


# 进入地图目标选择态（透传棋盘点击，默认高亮首个候选目标）。
func show_targets(targets: Array) -> void:
	_targets = targets
	page = "targets"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.hide()
	_footer.hide()
	_hud.hide()
	_map_forecast.hide()
	_unavailable_card.hide()
	_confirmed = false
	_softkeys.configure_primary("确认", true, true)
	_softkeys.configure_secondary("", false, false)
	_softkeys.configure_back("返回", true, true)
	if not _targets.is_empty():
		_highlight(int(_targets[0]["id"]))
	_layout()


# 进入修理之杖二级目标持有物品列表态（保留 RepairItem_<idx> 语义节点名）。
func show_repair_items(items: Array) -> void:
	_repair_items = items
	_repair_index = 0
	page = "repair_items"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_confirmed = false
	_rows.hide()
	_repair_rows.show()
	_panel.show()
	_footer.visible = not items.is_empty()
	_hud.hide()
	_map_forecast.hide()
	_unavailable.text = "没有持有物品"
	_unavailable_card.visible = items.is_empty()
	_softkeys.configure_primary("修理", true, not items.is_empty())
	_softkeys.configure_back("返回", true, true)
	_clear_container(_repair_rows)
	for index: int in range(items.size()):
		var btn: Button = _create_item_row("RepairItem_%d" % index, items[index], true)
		btn.focus_entered.connect(_select_repair.bind(index))
		btn.pressed.connect(_confirm_repair.bind(index))
		_repair_rows.add_child(btn)
	if not items.is_empty():
		NavigableView.focus_index(_repair_rows.get_children(), 0)
		_select_repair(0)
	_layout()


# 进入传送之杖落点选择态，按当前选中格合法性同步确认键可用状态。
func show_destination(cell: Vector2i, valid: bool) -> void:
	page = "destination"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_confirmed = false
	_panel.hide()
	_footer.hide()
	_hud.hide()
	_map_forecast.hide()
	_unavailable_card.hide()
	_softkeys.configure_back("返回", true, true)
	select_destination(cell, valid)
	_layout()


# 更新传送候选落点坐标与确认软键启用态。
func select_destination(cell: Vector2i, valid: bool) -> void:
	if page != "destination" or _confirmed:
		return
	_destination = cell
	_softkeys.configure_primary("传送", true, valid)


# 在地图瞄准页选中指定单位 ID 并发出 target_selected 意图。
func select_target(id: int) -> void:
	if page != "targets":
		return
	for target: Dictionary in _targets:
		if int(target["id"]) == id:
			_highlight(id)
			intent.emit(
				"target_selected",
				{"target": id, "item": _items[_item_index]["item"]["id"], "action": action_kind}
			)
			return


# 打开常规单挑攻击战前预测 HUD，接管全屏输入直至确认或返回（支持原地切换武器与一步直达返回）。
func show_forecast(
	preview: Dictionary, can_switch_weapon: bool = false, quick_mode: bool = false
) -> void:
	page = "forecast"
	_confirmed = false
	_can_switch_weapon = can_switch_weapon
	quick_forecast = quick_mode
	_map_forecast.hide()
	_panel.hide()
	_footer.hide()
	_unavailable_card.hide()
	_hud.present(preview, false)
	_hud.show()
	_softkeys.configure_primary("确认开战", true, true)
	_softkeys.configure_secondary("换武器", can_switch_weapon, can_switch_weapon)
	_softkeys.configure_back("返回", true, true)
	mouse_filter = Control.MOUSE_FILTER_STOP
	show()
	_layout()


# 一步直达战前预报入口：直接设定目标并展示单挑预报。
func present_quick_forecast(
	target: Dictionary, preview: Dictionary, can_switch_weapon: bool
) -> void:
	action_kind = "attack"
	target_id = int(target["id"])
	_targets = [target]
	show_forecast(preview, can_switch_weapon, true)


# 打开地图范围魔法战前预报面板，接管全屏指针输入避免空白区误点底层棋盘。
func show_map_forecast(preview: Dictionary) -> void:
	page = "map_forecast"
	target_id = int(preview["primary"])
	_confirmed = false
	_panel.hide()
	_footer.hide()
	_hud.hide()
	_unavailable_card.hide()
	_map_forecast.present(preview)
	_softkeys.configure_primary("施放", true, true)
	_softkeys.configure_back("返回", true, true)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_layout()


# 确认当前子页面的选中项（由软键 Confirm、回车/空格或传送落点再次点击统一调用，防重入单次提交）。
func confirm_current() -> void:
	match page:
		"items":
			_choose_item(_item_index)
		"repair_items":
			_confirm_repair(_repair_index)
		"destination":
			if not _confirmed and not _confirm.disabled:
				_confirmed = true
				_confirm.disabled = true
				var item_id: String = str(_items[_item_index]["item"]["id"])
				var payload := {"target": target_id, "item": item_id, "cell": _destination}
				intent.emit("teleport_confirmed", payload)
		"targets":
			select_target(target_id)
		"forecast":
			if not _confirmed:
				_confirmed = true
				_confirm.disabled = true
				intent.emit("attack_confirmed", {"target": target_id})
		"map_forecast":
			if not _confirmed:
				_confirmed = true
				_confirm.disabled = true
				intent.emit("map_attack_confirmed", {"target": target_id})


# 按当前所在子页逐层安全回退，恢复上级选中目标或武器焦点且不消耗耐久与随机数。
func go_back() -> void:
	match page:
		"repair_items", "destination":
			var previous_target: int = target_id
			show_targets(_targets)
			_highlight(previous_target)
			intent.emit("secondary_cancelled", {"target": previous_target})
		"map_forecast":
			_map_forecast.hide()
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			if target_id < 0:
				intent.emit("target_cancelled", {})
				_show_items()
				NavigableView.focus_index(_rows.get_children(), _item_index)
			else:
				page = "targets"
				_softkeys.configure_primary("确认", true, true)
				_highlight(target_id)
		"forecast":
			_hud.hide()
			_softkeys.configure_secondary("", false, false)
			mouse_filter = Control.MOUSE_FILTER_IGNORE
			if quick_forecast:
				quick_forecast = false
				hide()
				intent.emit("quick_forecast_cancelled", {})
				return
			if _targets.size() <= 1 and _items.size() <= 1:
				hide()
				intent.emit("closed", {})
				return
			page = "targets"
			_softkeys.configure_primary("确认", true, true)
			_highlight(target_id)
		"targets":
			if _items.size() <= 1:
				hide()
				intent.emit("closed", {})
				return
			intent.emit("target_cancelled", {})
			_show_items()
			NavigableView.focus_index(_rows.get_children(), _item_index)
		_:
			hide()
			intent.emit("closed", {})
	_layout()


# 处理键盘方向导航、物品说明翻页、传送格微调与确认热键。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		confirm_current()
		return true
	if page in ["items", "repair_items"]:
		if event.keycode in [KEY_LEFT, KEY_RIGHT]:
			_footer.cycle()
			return true
		if event.keycode in [KEY_UP, KEY_DOWN]:
			handle_wheel(-1 if event.keycode == KEY_UP else 1)
			return true
		return false
	if page == "destination" and event.keycode in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT]:
		var dirs := {
			KEY_UP: Vector2i.UP,
			KEY_DOWN: Vector2i.DOWN,
			KEY_LEFT: Vector2i.LEFT,
			KEY_RIGHT: Vector2i.RIGHT,
		}
		intent.emit("destination_highlight", {"cell": _destination + dirs[event.keycode]})
		return true
	if page == "forecast" and _can_switch_weapon and event.keycode in [KEY_LEFT, KEY_RIGHT]:
		intent.emit(
			"switch_forecast_weapon",
			{"target": target_id, "direction": -1 if event.keycode == KEY_LEFT else 1}
		)
		return true
	if event.keycode in [KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT]:
		handle_wheel(-1 if event.keycode in [KEY_UP, KEY_LEFT] else 1)
		return true
	return false


func _on_switch_weapon_pressed() -> void:
	if page == "forecast" and _can_switch_weapon:
		intent.emit("switch_forecast_weapon", {"target": target_id, "direction": 1})


# 处理滚轮在武器/修理列表、地图目标或范围魔法预报滚动区之间的步进。
func handle_wheel(direction: int) -> void:
	if page == "items" and not _items.is_empty():
		_item_index = posmod(_item_index + direction, _items.size())
		NavigableView.focus_index(_rows.get_children(), _item_index)
	elif page == "repair_items" and not _repair_items.is_empty():
		_repair_index = posmod(_repair_index + direction, _repair_items.size())
		NavigableView.focus_index(_repair_rows.get_children(), _repair_index)
	elif page == "targets" and not _targets.is_empty():
		var index: int = 0
		for candidate: int in range(_targets.size()):
			if int(_targets[candidate]["id"]) == target_id:
				index = candidate
		_highlight(int(_targets[posmod(index + direction, _targets.size())]["id"]))
	elif page == "map_forecast":
		_map_forecast.scroll_targets(direction)


func _confirm_current() -> void:
	confirm_current()


func _create_item_row(node_name: String, held: Dictionary, available: bool) -> Button:
	var tid: int = int(held["templateId"])
	var base_name: String = _extract_item_name(_assets.item_meta(tid))
	var title: String = base_name if available else "%s · 不可用" % base_name
	var dur_str: String = str(int(held["durability"]))
	var button := PixelRowButton.new()
	button.name = node_name
	button.bind_assets(_assets)
	button.set_px_scale(_px_scale)
	button.reserve_icon_slot = true
	button.configure(title, dur_str, _assets.item_icon(tid), true)
	button.set_value(dur_str, PixelTokens.TEXT_GOLD if available else PixelTokens.TEXT_MUTED)
	return button


func _select_item(index: int) -> void:
	if index < 0 or index >= _items.size():
		return
	_item_index = index
	var entry: Dictionary = _items[index]
	var available: bool = bool(entry.get("available", true))
	_footer.present(entry["item"], entry.get("information", {}))
	_unavailable.text = str(UNAVAILABLE_TEXTS.get(str(entry.get("reason", "")), "当前不可使用"))
	_unavailable_card.visible = not available
	if page == "items":
		_softkeys.configure_primary("确认", action_kind == "heal", available)
	_layout()


func _choose_item(index: int) -> void:
	if index < 0 or index >= _items.size():
		return
	_item_index = index
	if not bool(_items[index].get("available", true)):
		_select_item(index)
		return
	intent.emit("item_selected", {"item": _items[index]["item"]["id"], "action": action_kind})


func _select_repair(index: int) -> void:
	if index >= 0 and index < _repair_items.size():
		_repair_index = index
		_footer.present(_repair_items[index])


func _confirm_repair(index: int) -> void:
	if page != "repair_items" or _confirmed or index < 0 or index >= _repair_items.size():
		return
	_confirmed = true
	_confirm.disabled = true
	var payload := {
		"target": target_id,
		"item": _items[_item_index]["item"]["id"],
		"targetItem": _repair_items[index]["id"],
	}
	intent.emit("repair_confirmed", payload)


func _highlight(id: int) -> void:
	target_id = id
	intent.emit("target_highlight", {"target": id, "action": action_kind})


func _show_items() -> void:
	page = "items"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.show()
	_rows.show()
	_repair_rows.hide()
	_footer.show()
	_hud.hide()
	_map_forecast.hide()
	var can_use: bool = (
		_item_index >= 0
		and _item_index < _items.size()
		and bool(_items[_item_index].get("available", true))
	)
	_softkeys.configure_primary("确认", action_kind == "heal", can_use)
	_softkeys.configure_back("返回", true, true)
	_select_item(_item_index)
	_layout()


func _layout() -> void:
	if _panel == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var safe_area: Rect2 = _safe_box.content_area() if _safe_box != null else Rect2()
	var area: Rect2 = safe_area if safe_area.has_area() else PixelTheme.portrait_area(size)
	_px_scale = PixelTokens.integer_scale(area)
	var factor: float = maxf(1.0, area.size.x / PixelTokens.NATIVE_WIDTH)
	_surface.set_px_scale(_px_scale)
	_softkeys.set_px_scale(_px_scale)
	var icon_px: int = maxi(10 * _px_scale, ceili(10.0 * factor))
	_confirm.add_theme_constant_override("icon_max_width", icon_px)
	_back.add_theme_constant_override("icon_max_width", icon_px)
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * _px_scale))
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	_hud.bottom_inset = bar_h
	_hud.queue_redraw()
	_map_forecast.position = area.position
	_map_forecast.size = Vector2(
		area.size.x, maxf(80.0, _softkeys.position.y - area.position.y - 4.0)
	)
	var footer_h: float = 45.0 * factor
	_footer.position = Vector2(area.position.x, _softkeys.position.y - footer_h)
	_footer.size = Vector2(area.size.x, footer_h)
	var warn_box := StyleBoxFlat.new()
	warn_box.bg_color = PixelTokens.BG_HEADER
	warn_box.border_color = PixelTokens.BORDER_GOLD
	warn_box.set_border_width_all(maxi(1, _px_scale / 2))
	warn_box.content_margin_left = 4 * _px_scale
	warn_box.content_margin_right = 4 * _px_scale
	warn_box.content_margin_top = 2 * _px_scale
	warn_box.content_margin_bottom = 2 * _px_scale
	_unavailable_card.add_theme_stylebox_override("panel", warn_box)
	_unavailable.add_theme_font_size_override(
		"font_size", PixelTokens.font_size("label", _px_scale)
	)
	var warn_h: float = float(16 * _px_scale)
	var warn_y: float = (_footer.position.y if _footer.visible else _softkeys.position.y) - 4.0
	_unavailable_card.position = Vector2(area.position.x + float(6 * _px_scale), warn_y - warn_h)
	_unavailable_card.size = Vector2(maxf(64.0, area.size.x - float(12 * _px_scale)), warn_h)
	var margin: int = maxi(12, 5 * _px_scale)
	_panel.add_theme_stylebox_override("panel", PixelTheme.empty_box(0.0, 0.0))
	var pm: MarginContainer = _panel.get_node_or_null("PanelMargin") as MarginContainer
	if pm != null:
		pm.add_theme_constant_override("margin_left", margin)
		pm.add_theme_constant_override("margin_right", margin)
		pm.add_theme_constant_override("margin_top", margin)
		pm.add_theme_constant_override("margin_bottom", margin)
	var active_box: VBoxContainer = _repair_rows if _repair_rows.visible else _rows
	var top_y: float = area.position.y + (10.0 * factor if action_kind == "heal" else 4.0)
	var bot_y: float = _unavailable_card.position.y - 4.0 if _unavailable_card.visible else warn_y
	var usable_h: float = maxf(80.0, bot_y - top_y)
	var count: int = maxi(1, active_box.get_child_count())
	var row_h: float = minf(
		maxf(PixelTokens.MIN_TOUCH_PX, float(17 * _px_scale)),
		maxf(32.0, floorf(maxf(36.0, usable_h - float(margin * 2 + count * 2)) / float(count)))
	)
	var panel_w: float = minf(
		maxf(160.0, area.size.x - float(10 * _px_scale)), float(118 * _px_scale)
	)
	var row_w: float = maxf(120.0, panel_w - float(margin * 2))
	for list_box: VBoxContainer in [_rows, _repair_rows]:
		for child: Node in list_box.get_children():
			if child is Control:
				if child.has_method("set_px_scale"):
					child.call("set_px_scale", _px_scale)
				(child as Control).custom_minimum_size = Vector2(row_w, row_h)
	_panel.size = Vector2(panel_w, _panel.get_combined_minimum_size().y)
	if action_kind == "heal" and page == "items":
		var x_pos: float = area.position.x + 4.0 if _left_side else area.end.x - _panel.size.x - 4.0
		_panel.position = Vector2(x_pos, top_y)
	else:
		_panel.position = Vector2(
			area.get_center().x - _panel.size.x * 0.5,
			maxf(top_y, top_y + (usable_h - _panel.size.y) * 0.5)
		)


static func _clear_container(container: Node) -> void:
	for child: Node in container.get_children():
		container.remove_child(child)
		child.queue_free()


static func _extract_item_name(meta: Dictionary) -> String:
	var raw_name: Variant = meta.get("name", "")
	return str(raw_name.get("text", "")) if raw_name is Dictionary else str(raw_name)
