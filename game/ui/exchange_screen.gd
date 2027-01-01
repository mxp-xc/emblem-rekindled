# 双方角色背包物品交换共享界面组件（同时供战局相邻交易与世界整备交易复用）。
# 位于 game/ui/ 层以彻底消除 world -> tactical_map 跨功能依赖，使用 DomainConstants.BAG_CAPACITY、
# PixelRowButton 琥珀锁定源项高亮、PixelSoftkeyBar 与 NavigableView 统一导航协议。
extends Control

signal intent(kind: String, details: Dictionary)

const Constants = preload("res://core/domain_constants.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var page: String = "targets"
var source_locked: bool = false
var target_id: int = -1
var _targets: Array = []
var _parties: Array = []
var _active_owner: int = 0
var _source_owner: int = -1
var _source_item: String = ""
var _headers: Array[Button] = []
var _lists: Array[VBoxContainer] = []
var _softkeys: Control
var _assets: RefCounted
var _px_scale: int = 3


# 初始化双方背包标题栏、列表容器与底部软键栏，支持换关原地重绑资产与数据。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _softkeys != null:
		_softkeys.bind_assets(_assets)
		for list: VBoxContainer in _lists:
			for child: Node in list.get_children():
				if child.has_method("bind_assets"):
					child.bind_assets(_assets)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	for owner: int in range(2):
		var header := Button.new()
		header.name = "OwnerHeader_%d" % owner
		header.focus_mode = Control.FOCUS_NONE
		var empty := PixelTheme.empty_box()
		for st: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			header.add_theme_stylebox_override(st, empty)
		header.pressed.connect(_focus_owner.bind(owner))
		_headers.append(header)
		add_child(header)
		var list := VBoxContainer.new()
		list.name = "OwnerList_%d" % owner
		list.add_theme_constant_override("separation", 2)
		_lists.append(list)
		add_child(list)
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.configure_primary("确认", false, false)
	_softkeys.configure_back("返回", true, true)
	_softkeys.primary_pressed.connect(_quick_transfer_to_empty)
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	resized.connect(_layout)
	hide()


# 进入战局地图相邻交易目标选择态，将棋盘点击透传给 TacticalMap。
func choose_partner(targets: Array) -> void:
	_targets = targets
	page = "targets"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	for owner: int in range(2):
		_headers[owner].hide()
		_lists[owner].hide()
	_softkeys.configure_primary("选择", false, false)
	_softkeys.configure_back("返回", true, true)
	if not targets.is_empty():
		_highlight(int(targets[0]["id"]))
	show()
	_layout()


# 确认选中指定交易对象 ID（由地图点击或键盘确认触发）。
func select_target(id: int) -> void:
	if page != "targets":
		return
	for target: Dictionary in _targets:
		if int(target["id"]) == id:
			target_id = id
			intent.emit("partner_selected", {"target": id})
			return


# 打开双方背包交换主界面并刷新物品行与源项锁定状态。
func present(actor: Dictionary, partner: Dictionary) -> void:
	_parties = [actor, partner]
	page = "inventories"
	mouse_filter = Control.MOUSE_FILTER_STOP
	source_locked = false
	_source_owner = -1
	_source_item = ""
	_active_owner = 0
	_softkeys.configure_primary("交换", false, false)
	_softkeys.configure_back("返回", true, true)
	show()
	_render_inventories()


# 取消已锁定的源物品或退出交换界面并发出 closed 意图。
func go_back() -> void:
	if page == "inventories" and source_locked:
		_active_owner = _source_owner
		source_locked = false
		_source_item = ""
		_render_inventories()
	else:
		hide()
		intent.emit("closed", {})


# 处理方向键切栏、确认键与目标步进快捷键。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if page == "targets":
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			select_target(target_id)
			return true
		if event.keycode in [KEY_UP, KEY_LEFT, KEY_DOWN, KEY_RIGHT] and not _targets.is_empty():
			handle_wheel(-1 if event.keycode in [KEY_UP, KEY_LEFT] else 1)
			return true
	elif event.keycode in [KEY_LEFT, KEY_RIGHT]:
		_focus_owner(1 - _active_owner)
		return true
	elif event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	return false


# 滚轮步进交易目标或当前活跃背包列表中的物品行。
func handle_wheel(direction: int) -> void:
	if page == "targets":
		if _targets.is_empty():
			return
		var index: int = 0
		for candidate: int in range(_targets.size()):
			if int(_targets[candidate]["id"]) == target_id:
				index = candidate
		_highlight(int(_targets[posmod(index + direction, _targets.size())]["id"]))
		return
	NavigableView.step_buttons(_lists[_active_owner].get_children(), direction)


func _highlight(id: int) -> void:
	target_id = id
	intent.emit("target_highlight", {"target": id})


func _focus_owner(owner: int) -> void:
	if source_locked and owner == _source_owner:
		return
	_active_owner = owner
	_update_headers()
	var empty_row: Node = _lists[owner].get_node_or_null("TransferHere")
	if source_locked and empty_row is Control:
		empty_row.grab_focus()
	elif _lists[owner].get_child_count() > 0:
		NavigableView.grab_first_enabled(_lists[owner].get_children())


func _render_inventories() -> void:
	for owner: int in range(2):
		_headers[owner].show()
		_lists[owner].show()
		for child: Node in _lists[owner].get_children():
			_lists[owner].remove_child(child)
			child.queue_free()
		var party_member: Dictionary = _parties[owner]
		var equipped_id: String = str(party_member.get("equippedInstanceId", ""))
		if (
			source_locked
			and owner != _source_owner
			and party_member["inventory"].size() < Constants.BAG_CAPACITY
		):
			var empty_row: Button = _create_row(owner, "", "（放入空位）", "", null, false, false)
			empty_row.name = "TransferHere"
			_lists[owner].add_child(empty_row)
		for held: Dictionary in party_member["inventory"]:
			var tid: int = int(held["templateId"])
			var meta: Dictionary = _assets.item_meta(tid)
			var title: String = str(meta.get("name", {}).get("text", meta.get("name", "")))
			var dur: int = int(held.get("durability", 0))
			var row: Button = _create_row(
				owner,
				str(held["id"]),
				title,
				"-" if dur <= 0 else str(dur),
				_assets.item_icon(tid),
				str(held["id"]) == equipped_id,
				source_locked and owner == _source_owner and str(held["id"]) == _source_item
			)
			row.name = "Owner%d_Item%d" % [owner, tid]
			if source_locked and owner == _source_owner:
				row.focus_mode = Control.FOCUS_NONE
			_lists[owner].add_child(row)
	var can_quick: bool = (
		source_locked
		and _source_owner >= 0
		and _parties[1 - _source_owner]["inventory"].size() < Constants.BAG_CAPACITY
	)
	_softkeys.configure_primary("移入空位" if can_quick else "交换", can_quick, can_quick)
	_focus_owner(_active_owner)
	_layout()


func _quick_transfer_to_empty() -> void:
	if (
		not source_locked
		or _source_owner < 0
		or _parties[1 - _source_owner]["inventory"].size() >= Constants.BAG_CAPACITY
	):
		return
	_choose_item(1 - _source_owner, "")


func _create_row(
	owner: int,
	item_id: String,
	title: String,
	durability: String,
	icon_tex: Texture2D,
	is_equipped: bool,
	is_locked: bool
) -> Button:
	var row := PixelRowButton.new()
	row.bind_assets(_assets)
	row.set_px_scale(_px_scale)
	row.reserve_icon_slot = true
	row.configure(title, durability, icon_tex, true)
	row.set_equipped(is_equipped)
	row.set_locked(is_locked)
	row.focus_entered.connect(_row_focused.bind(owner))
	row.pressed.connect(_choose_item.bind(owner, item_id))
	return row


func _row_focused(owner: int) -> void:
	_active_owner = owner
	_update_headers()


func _update_headers() -> void:
	for owner: int in range(2):
		if owner >= _parties.size():
			continue
		var prefix: String = "▶ " if owner == _active_owner else ""
		_headers[owner].text = prefix + str(_parties[owner]["name"])
		var col: Color = (
			PixelTokens.TEXT_GOLD if owner == _active_owner else PixelTokens.TEXT_SECONDARY
		)
		_headers[owner].add_theme_color_override("font_color", col)
		_headers[owner].add_theme_color_override("font_hover_color", PixelTokens.TEXT_FOCUS)
	queue_redraw()


func _choose_item(owner: int, item_id: String) -> void:
	if not source_locked:
		if item_id.is_empty():
			return
		source_locked = true
		_source_owner = owner
		_source_item = item_id
		_active_owner = 1 - owner
		_render_inventories()
	elif owner != _source_owner:
		(
			intent
			. emit(
				"trade",
				{
					"item": _source_item,
					"exchange": item_id,
					"unit": _parties[_source_owner]["id"],
					"partner": _parties[owner]["id"],
				}
			)
		)


func _layout() -> void:
	if _softkeys == null:
		return
	var area: Rect2 = PixelTheme.portrait_area(size)
	_px_scale = PixelTokens.integer_scale(area)
	_softkeys.set_px_scale(_px_scale)
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * _px_scale))
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	var header_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(18 * _px_scale))
	var pad_x: float = float(PixelTokens.SPACE_MD * _px_scale)
	var list_h: float = maxf(0.0, (area.size.y - bar_h - header_h - float(6 * _px_scale)) * 0.5)
	var head_font: int = PixelTokens.font_size("heading", _px_scale)
	for owner: int in range(2):
		_headers[owner].position = area.position + Vector2(owner * area.size.x * 0.5, 0.0)
		_headers[owner].size = Vector2(area.size.x * 0.5, header_h)
		_headers[owner].add_theme_font_size_override("font_size", head_font)
		_lists[owner].position = (
			area.position
			+ Vector2(
				pad_x, header_h + float(3 * _px_scale) + owner * (list_h + float(3 * _px_scale))
			)
		)
		_lists[owner].size = Vector2(maxf(0.0, area.size.x - pad_x * 2.0), list_h)
		var row_count: int = maxi(1, _lists[owner].get_child_count())
		var row_h: float = minf(
			maxf(PixelTokens.MIN_TOUCH_PX, float(17 * _px_scale)),
			maxf(32.0, (list_h - float(row_count * 2)) / float(maxi(5, row_count)))
		)
		for row: Control in _lists[owner].get_children():
			if row.has_method("set_px_scale"):
				row.set_px_scale(_px_scale)
			row.custom_minimum_size = Vector2(_lists[owner].size.x, row_h)
	queue_redraw()


func _draw() -> void:
	if page != "inventories":
		return
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
	var area: Rect2 = PixelTheme.portrait_area(size)
	PixelSurface.draw_surface(self, area, "window", _px_scale, _assets, false, false, 0)
	var header_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(18 * _px_scale))
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * _px_scale))
	draw_rect(Rect2(area.position, Vector2(area.size.x, header_h)), PixelTokens.BG_HEADER)
	var active_tab := Rect2(
		area.position + Vector2(_active_owner * area.size.x * 0.5, header_h - float(_px_scale)),
		Vector2(area.size.x * 0.5, float(_px_scale))
	)
	draw_rect(active_tab, PixelTokens.BORDER_GOLD)
	var mid_y: float = area.position.y + header_h + (area.size.y - bar_h - header_h) * 0.5
	draw_rect(
		Rect2(
			area.position.x + float(5 * _px_scale),
			mid_y,
			area.size.x - float(10 * _px_scale),
			float(maxi(1, _px_scale))
		),
		PixelTokens.BORDER_METAL
	)
