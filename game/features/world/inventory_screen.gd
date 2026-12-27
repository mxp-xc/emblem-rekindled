# 世界大地图队伍物品整备界面（角色背包浏览、据点商店买卖、队伍仓库存取与双人交换）。
# 职责：消费 WorldController 注入的 view_meta（商品库存、出售折价、装备兼容性），零 gameplay/ 与
# 跨功能依赖；支持 8 人正式队伍横向无截断滚动与选中居中，集成 PixelRowButton、PixelSoftkeyBar 与确认弹窗。
extends Control

signal closed
signal command_requested(operation: String, details: Dictionary)

const Constants = preload("res://core/domain_constants.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")
const ItemDetails = preload("res://ui/item_details.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelConfirmModal = preload("res://ui/primitives/pixel_confirm_modal.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const NOTICE_TEXTS: Dictionary = {
	"WAREHOUSE_FULL": "仓库已满",
	"INVENTORY_FULL": "人物携带已满",
	"INSUFFICIENT_GOLD": "你的钱不够。",
	"PURCHASE_TO_WAREHOUSE": "人物携带已满\n存入仓库",
	"SAVE_FAILED": "保存未完成，物品和资金未改变，请重试。",
}

var page: String = "overview"
var stage: String = "tabs"

var _content: Dictionary = {}
var _assets: RefCounted
var _progress: Dictionary = {}
var _view_meta: Dictionary = {}
var _safe_area: Rect2 = Rect2()
var _header_rect: Rect2 = Rect2()
var _shop_rect: Rect2 = Rect2()
var _px_scale: int = 3
var _tick_seconds: float = float(Constants.TICK_MILLIS) / 1000.0
var _index: int = 0
var _tab: int = 0
var _item_index: int = 0
var _click_selected: int = -1
var _operation_index: int = 0
var _shop_special: bool = false
var _source_index: int = -1
var _partner_id: int = -1
var _finish_page: String = "operations"
var _items: Array = []
var _pending: String = ""
var _pending_details: Dictionary = {}
var _notice_remaining: float = 0.0
var _return_stage: String = "tabs"
var _heading: Label
var _header_icon: TextureRect
var _party_scroll: ScrollContainer
var _party: HBoxContainer
var _tabs: HBoxContainer
var _gold: Label
var _price: Label
var _scroll: ScrollContainer
var _rows: VBoxContainer
var _operations: PanelContainer
var _operations_surface: Control
var _operation_rows: VBoxContainer
var _footer: Control
var _exchange: Control
var _softkeys: Control
var _confirm_modal: Control
var _notice_surface: Control
var _notice_label: Label


# 初始化世界整备控件树，或换关时原地重绑共享贴图、物品详情表与双人交换视图。
func setup(content: Dictionary, shared_assets: RefCounted = null) -> void:
	_content = content
	var timing: Dictionary = (
		content.get("timing", {}) if content.get("timing") is Dictionary else {}
	)
	_tick_seconds = maxf(0.001, float(timing.get("tickMillis", Constants.TICK_MILLIS)) / 1000.0)
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(content)
	if _heading != null:
		_operations_surface.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
		_confirm_modal.bind_assets(_assets)
		_notice_surface.bind_assets(_assets)
		for child: Node in _operation_rows.get_children():
			if child.has_method("bind_assets"):
				child.bind_assets(_assets)
		var was_vis: bool = _footer.visible
		remove_child(_footer)
		_footer.queue_free()
		_footer = ItemDetails.new()
		add_child(_footer)
		_footer.setup(content)
		_footer.visible = was_vis
		_exchange.setup(content, _assets)
		for top_node: Control in [_exchange, _softkeys, _confirm_modal, _notice_surface]:
			move_child(top_node, get_child_count() - 1)
		_layout()
		return
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_build_ui(content)
	resized.connect(_layout)
	_operations.minimum_size_changed.connect(_layout)
	hide()


# 更新系统移动安全区并同步内部确认框与整体排布。
func set_safe_area(area: Rect2) -> void:
	if _safe_area != area:
		_safe_area = area
		if _confirm_modal != null:
			_confirm_modal.set_safe_area(_safe_bounds())
		_layout()


# 打开整备主视图，构建 8 人兼容横向滚动头像栏并绑定库存/折价/装备权限元数据。
func present(progress: Dictionary, view_meta: Dictionary = {}) -> void:
	_progress = progress.duplicate(true)
	_view_meta = view_meta.duplicate(true)
	_click_selected = -1
	_index = 0
	_operation_index = 0
	page = "overview"
	stage = "tabs"
	_pending = ""
	_pending_details = {}
	_source_index = -1
	_confirm_modal.hide()
	_notice_surface.hide()
	for child: Node in _party.get_children():
		_party.remove_child(child)
		child.queue_free()
	var party: Array = _progress.get("party", [])
	for idx: int in range(party.size()):
		var member: Dictionary = party[idx]
		var uid: int = int(member["id"])
		var btn := Button.new()
		btn.name = "Party_%d" % uid
		btn.tooltip_text = str(member.get("name", ""))
		btn.icon = _resolve_member_icon(uid)
		btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		btn.expand_icon = true
		btn.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		btn.pressed.connect(_party_pressed.bind(idx))
		btn.focus_entered.connect(_preview_actor.bind(idx))
		NavigableView.connect_hover_focus(btn)
		_party.add_child(btn)
	show()
	_render()


# 接收 WorldController 执行完整备命令后的权威进度与最新 view_meta，刷新页面或提示异常。
func complete(result: Dictionary, progress: Dictionary, view_meta: Dictionary = {}) -> void:
	var operation: String = _pending
	_pending = ""
	if not view_meta.is_empty():
		_view_meta = view_meta.duplicate(true)
	_confirm_modal.hide()
	if not bool(result.get("ok", false)):
		stage = "items" if stage == "confirm" else stage
		_show_notice(str(result.get("error", "")))
		return
	_progress = progress.duplicate(true)
	_click_selected = -1
	if operation == "open_shop":
		page = "shop"
		_shop_special = bool(result.get("special", false))
		_tab = 0
		_item_index = 0
		stage = "tabs"
	elif operation == "finish":
		page = _finish_page
		stage = "tabs"
	else:
		stage = "tabs" if page == "exchange" else "items"
		if _tab_items(_tab).is_empty():
			_tab = 1 - _tab
			stage = "tabs"
	_render()
	if str(result.get("destination", "")) == "warehouse":
		_show_notice("PURCHASE_TO_WAREHOUSE")


# 处理整备界面键盘导航：头像左右切换、标签/列表切换、物品属性翻页与弹窗确认。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo or not _pending.is_empty():
		return false
	if stage == "notice":
		return true
	if page == "exchange":
		return _exchange.handle_key(event)
	if stage == "confirm":
		if event.keycode in [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN]:
			_confirm_modal.step_focus(-1 if event.keycode in [KEY_LEFT, KEY_UP] else 1)
		elif event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			if not _confirm_modal.activate_focused():
				_commit_pending_transaction()
		return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
		_accept()
		return true
	if page in ["overview", "partner"] and event.keycode in [KEY_LEFT, KEY_RIGHT]:
		handle_wheel(-1 if event.keycode == KEY_LEFT else 1)
		return true
	if page == "operations" and event.keycode in [KEY_UP, KEY_DOWN]:
		handle_wheel(-1 if event.keycode == KEY_UP else 1)
		return true
	if page in ["warehouse", "shop"]:
		if stage == "tabs" and event.keycode in [KEY_LEFT, KEY_RIGHT]:
			handle_wheel(-1 if event.keycode == KEY_LEFT else 1)
			return true
		if stage == "items" and event.keycode in [KEY_UP, KEY_DOWN]:
			handle_wheel(-1 if event.keycode == KEY_UP else 1)
			return true
		if stage == "items" and event.keycode in [KEY_LEFT, KEY_RIGHT]:
			_footer.cycle()
			return true
	return false


# 滚轮在角色头像、双人交换、商店/仓库标签或物品列表与操作菜单间循环步进。
func handle_wheel(direction: int) -> void:
	if not _pending.is_empty() or stage == "notice":
		return
	if stage == "confirm":
		_confirm_modal.step_focus(direction)
		return
	var step: int = 1 if direction >= 0 else -1
	match page:
		"exchange":
			_exchange.handle_wheel(step)
		"overview", "partner":
			var count: int = _progress["party"].size()
			if count > 0:
				_index = posmod(_index + step, count)
				if page == "partner" and _index == _source_index and count > 1:
					_index = posmod(_index + step, count)
				_item_index = 0
				_render()
		"warehouse", "shop":
			if stage == "tabs":
				_change_tab(1 - _tab)
			elif stage == "items" and not _items.is_empty():
				_item_index = posmod(_item_index + step, _items.size())
				NavigableView.focus_index(_rows.get_children(), _item_index)
				_click_selected = _item_index
		"operations":
			NavigableView.step_buttons(_operation_rows.get_children(), step)


# 按整备状态栈逐层回退（提示条 -> 确认弹窗 -> 物品列表 -> 标签 -> 操作项 -> 概览 -> 关闭）。
func go_back() -> void:
	if not _pending.is_empty():
		return
	if stage == "notice":
		_notice_surface.hide()
		stage = _return_stage
	elif stage == "confirm":
		_confirm_modal.hide()
		stage = "items"
	elif page in ["warehouse", "shop"]:
		if stage == "items":
			stage = "tabs"
		else:
			_finish_page = "operations"
			_pending = "finish"
			command_requested.emit("finish", {"unit": _progress["party"][_index]["id"]})
			return
	elif page == "exchange":
		_exchange.go_back()
		return
	elif page == "partner":
		_index = _source_index
		_source_index = -1
		page = "operations"
	elif page == "operations":
		page = "overview"
	else:
		hide()
		closed.emit()
		return
	_render()


func _process(delta: float) -> void:
	if visible and stage == "notice":
		_notice_remaining -= delta
		if _notice_remaining <= 0.0:
			_notice_surface.hide()
			stage = _return_stage
			_render()


func _build_ui(content: Dictionary) -> void:
	_header_icon = TextureRect.new()
	_header_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_header_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_header_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_header_icon)
	_heading = _add_label(self, HORIZONTAL_ALIGNMENT_LEFT, PixelTokens.TEXT_GOLD)
	_party_scroll = ScrollContainer.new()
	_party_scroll.name = "PartyScroll"
	_party_scroll.follow_focus = true
	_party_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_party_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	add_child(_party_scroll)
	_party = HBoxContainer.new()
	_party.add_theme_constant_override("separation", 4)
	_party_scroll.add_child(_party)
	_tabs = HBoxContainer.new()
	_tabs.add_theme_constant_override("separation", 2)
	add_child(_tabs)
	for idx: int in range(2):
		var tab := Button.new()
		tab.name = "Tab_%d" % idx
		tab.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		tab.pressed.connect(_change_tab.bind(idx))
		NavigableView.connect_hover_focus(tab)
		_tabs.add_child(tab)
	_gold = _add_label(self, HORIZONTAL_ALIGNMENT_LEFT, PixelTokens.TEXT_GOLD)
	_price = _add_label(self, HORIZONTAL_ALIGNMENT_RIGHT, PixelTokens.TEXT_FOCUS)
	_scroll = ScrollContainer.new()
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(_scroll)
	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 2)
	_scroll.add_child(_rows)
	_operations = PanelContainer.new()
	add_child(_operations)
	_operations_surface = PixelSurface.new()
	_operations_surface.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_operations_surface.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_operations_surface.set_show_corners(true)
	_operations_surface.set_show_shadow(true)
	_operations_surface.bind_assets(_assets)
	_operations.add_child(_operations_surface)
	_operation_rows = VBoxContainer.new()
	_operation_rows.add_theme_constant_override("separation", 4)
	_operations.add_child(_operation_rows)
	for entry: Array in [["Shop", "商店"], ["Warehouse", "仓库"], ["Trade", "交换"]]:
		var row := PixelRowButton.new()
		row.name = str(entry[0])
		row.bind_assets(_assets)
		row.configure(str(entry[1]))
		row.pressed.connect(_open_operation.bind(str(entry[0]).to_lower()))
		_operation_rows.add_child(row)
	_footer = ItemDetails.new()
	add_child(_footer)
	_footer.setup(content)
	_exchange = ExchangeScreen.new()
	_exchange.name = "WorldExchange"
	add_child(_exchange)
	_exchange.setup(content, _assets)
	_exchange.intent.connect(_exchange_intent)
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.primary_button.focus_mode = Control.FOCUS_NONE
	_softkeys.back_button.focus_mode = Control.FOCUS_NONE
	_softkeys.primary_pressed.connect(_accept)
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	_confirm_modal = PixelConfirmModal.new()
	_confirm_modal.bind_assets(_assets)
	_confirm_modal.confirmed.connect(_commit_pending_transaction)
	_confirm_modal.cancelled.connect(
		func() -> void:
			if stage == "confirm":
				stage = "items"
				_render()
	)
	add_child(_confirm_modal)
	_notice_surface = PixelSurface.new()
	_notice_surface.set_variant("danger")
	_notice_surface.set_show_corners(true)
	_notice_surface.set_show_shadow(true)
	_notice_surface.bind_assets(_assets)
	add_child(_notice_surface)
	_notice_surface.hide()
	_notice_label = _add_label(_notice_surface, HORIZONTAL_ALIGNMENT_CENTER, PixelTokens.TEXT_FOCUS)
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART


func _resolve_member_icon(unit_id: int) -> Texture2D:
	var anim: Variant = _content.get("mapAnimations", {}).get("units", {}).get(str(unit_id), {})
	if anim is Dictionary and anim.get("frames") is Array and not anim["frames"].is_empty():
		var raw := str(anim["frames"][0].get("texture", ""))
		var entry: Dictionary = (
			_content.get("entry", {}) if _content.get("entry") is Dictionary else {}
		)
		var base := str(entry.get("spriteDirectory", entry.get("resourceDirectory", "")))
		var path: String = (
			raw
			if raw.begins_with("res://")
			else ("res://" + raw.trim_prefix("/") if base.is_empty() else base.path_join(raw))
		)
		if ResourceLoader.exists(path):
			return PixelTheme.sprite_icon(load(path) as Texture2D)
	return _assets.portrait_for_unit(unit_id)


func _can_member_equip(member: Dictionary, held: Dictionary) -> bool:
	var equip_map: Variant = _view_meta.get("canEquip", {})
	var uid_key := str(int(member["id"]))
	if equip_map is Dictionary and equip_map.get(uid_key) is Dictionary:
		var item_key: String = (
			str(held["id"]) if held.has("id") else "tpl:%d" % int(held["templateId"])
		)
		if equip_map[uid_key].has(item_key):
			return bool(equip_map[uid_key][item_key])
	var meta: Dictionary = _assets.item_meta(int(held["templateId"]))
	return (int(member.get("equipMask", 0)) & int(meta.get("categoryMask", 0))) != 0


func _sale_price_for(held: Dictionary) -> int:
	var prices: Variant = _view_meta.get("salePrices", {})
	var item_id := str(held.get("id", ""))
	if prices is Dictionary and prices.has(item_id):
		return int(prices[item_id])
	var dur: int = int(held.get("durability", 0))
	if dur <= 0:
		return 1
	var meta: Dictionary = _assets.item_meta(int(held["templateId"]))
	var half: int = floori(float(meta.get("price", 0)) * 0.5)
	var max_dur: int = int(meta.get("defaultDurability", 0))
	return half if max_dur <= 0 else floori(float(half) * float(dur) / float(max_dur))


func _preflight_error(operation: String, item: Dictionary) -> String:
	var bag_full: bool = _progress["party"][_index]["inventory"].size() >= Constants.BAG_CAPACITY
	var wh_full: bool = _progress["warehouse"].size() >= Constants.WAREHOUSE_CAPACITY
	if operation == "take" and bag_full:
		return "INVENTORY_FULL"
	if operation == "deposit" and wh_full:
		return "WAREHOUSE_FULL"
	if operation == "buy":
		if int(_progress.get("gold", 0)) < int(item.get("price", 0)):
			return "INSUFFICIENT_GOLD"
		if bag_full and wh_full:
			return "WAREHOUSE_FULL"
	return ""


func _preview_actor(index: int) -> void:
	var valid_page: bool = (
		page in ["overview", "partner"] and not (page == "partner" and index == _source_index)
	)
	if (
		stage not in ["confirm", "notice"]
		and _pending.is_empty()
		and valid_page
		and index != _index
	):
		_index = index
		_item_index = 0
		_render()


func _party_pressed(index: int) -> void:
	if stage in ["confirm", "notice"] or not _pending.is_empty():
		return
	if page == "partner" and index != _source_index:
		_index = index
		_partner_id = int(_progress["party"][_index]["id"])
		page = "exchange"
		stage = "tabs"
		_render()
	elif page == "overview":
		_index = index
		_operation_index = 0
		page = "operations"
		_render()


func _open_operation(kind: String) -> void:
	if stage in ["confirm", "notice"] or not _pending.is_empty():
		return
	_operation_index = maxi(0, ["shop", "warehouse", "trade"].find(kind))
	var owner: Dictionary = _progress["party"][_index]
	if kind == "shop":
		_pending = "open_shop"
		command_requested.emit("open_shop", {"unit": owner["id"]})
	elif kind == "trade" and _progress["party"].size() >= 2:
		_source_index = _index
		_index = posmod(_index + 1, _progress["party"].size())
		page = "partner"
		stage = "tabs"
		_render()
	elif (
		kind == "warehouse"
		and not (owner["inventory"].is_empty() and _progress["warehouse"].is_empty())
	):
		page = "warehouse"
		stage = "tabs"
		_tab = 1 if _progress["warehouse"].is_empty() else 0
		_item_index = 0
		_render()


func _exchange_intent(kind: String, details: Dictionary) -> void:
	if stage == "notice" or not _pending.is_empty():
		return
	if kind == "trade":
		_pending = "trade"
		command_requested.emit("trade", details)
	elif kind == "closed":
		_finish_page = "partner"
		_pending = "finish"
		command_requested.emit(
			"finish", {"unit": _progress["party"][_source_index]["id"], "partner": _partner_id}
		)


func _tab_items(index: int) -> Array:
	if page == "warehouse":
		return _progress["warehouse"] if index == 0 else _progress["party"][_index]["inventory"]
	if page == "shop" and index == 0:
		var stock: Variant = _view_meta.get(
			"shopStockSpecial" if _shop_special else "shopStockNormal", []
		)
		return stock if stock is Array else []
	return _progress["party"][_index]["inventory"]


func _change_tab(index: int) -> void:
	if (
		stage not in ["confirm", "notice"]
		and _pending.is_empty()
		and not _tab_items(index).is_empty()
	):
		_tab = index
		_item_index = 0
		_click_selected = -1
		stage = "tabs"
		_render()


func _shop_select(index: int) -> void:
	if stage in ["confirm", "notice"] or not _pending.is_empty():
		return
	if stage == "items" and _click_selected == index:
		_ask(index)
	else:
		stage = "items"
		_item_index = index
		_click_selected = index
		_render()


func _select_item(index: int) -> void:
	if stage in ["confirm", "notice"] or index < 0 or index >= _items.size():
		return
	if _item_index != index:
		_click_selected = -1
	_item_index = index
	_footer.present(_items[index])
	if page == "shop" and stage == "items":
		var val: int = int(_items[index]["price"]) if _tab == 0 else _sale_price_for(_items[index])
		_price.text = "单价 %dG" % val


func _ask(index: int) -> void:
	if stage in ["confirm", "notice"] or not _pending.is_empty():
		return
	if page not in ["warehouse", "shop"]:
		_select_item(index)
		return
	stage = "items"
	_select_item(index)
	_click_selected = index
	var op: String = (
		("take" if _tab == 0 else "deposit")
		if page == "warehouse"
		else ("buy" if _tab == 0 else "sell")
	)
	_pending_details = {"unit": _progress["party"][_index]["id"]}
	if op == "buy":
		_pending_details["template"] = int(_items[index]["templateId"])
		_pending_details["special"] = _shop_special
	else:
		_pending_details["item"] = _items[index]["id"]
	var preflight: String = _preflight_error(op, _items[index])
	if not preflight.is_empty():
		_show_notice(preflight)
		return
	var meta: Dictionary = _assets.item_meta(int(_items[index]["templateId"]))
	var item_name := str(meta.get("name", {}).get("text", meta.get("name", "")))
	var prompt: String
	if page == "warehouse":
		prompt = "确认要%s%s吗？" % ["取出" if _tab == 0 else "放回仓库：", item_name]
	elif _tab == 0:
		prompt = "%s %d金，确认购买吗？" % [item_name, int(_items[index]["price"])]
	else:
		prompt = "确认要卖出%s（%d金）吗？" % [item_name, _sale_price_for(_items[index])]
	stage = "confirm"
	_render()
	_confirm_modal.present(prompt, "整备确认", "确认", "取消", false)


func _accept() -> void:
	if not _pending.is_empty() or stage == "notice":
		return
	if stage == "confirm":
		_commit_pending_transaction()
	elif page == "overview":
		page = "operations"
		_render()
	elif page == "partner":
		_partner_id = int(_progress["party"][_index]["id"])
		page = "exchange"
		stage = "tabs"
		_render()
	elif page == "operations":
		if not NavigableView.activate_focused(_operation_rows.get_children()):
			_operation_rows.get_child(_operation_index).pressed.emit()
	elif page in ["warehouse", "shop"] and not _items.is_empty():
		if stage == "tabs":
			stage = "items"
			_render()
		else:
			_ask(_item_index)


func _commit_pending_transaction() -> void:
	if stage == "confirm":
		var op: String = (
			("take" if _tab == 0 else "deposit")
			if page == "warehouse"
			else ("buy" if _tab == 0 else "sell")
		)
		_pending = op
		command_requested.emit(op, _pending_details)


func _show_notice(code: String) -> void:
	_return_stage = stage
	stage = "notice"
	_notice_surface.set_variant("header" if code == "PURCHASE_TO_WAREHOUSE" else "danger")
	_notice_label.text = str(NOTICE_TEXTS.get(code, "操作未完成，请重试。"))
	_notice_remaining = 31.0 * _tick_seconds
	_notice_surface.show()
	_render()


func _render() -> void:
	if _progress.is_empty() or _progress.get("party", []).is_empty():
		return
	var owner: Dictionary = _progress["party"][_index]
	var show_party: bool = page in ["overview", "operations", "partner"]
	_heading.visible = show_party
	_header_icon.visible = show_party
	_party_scroll.visible = show_party
	if show_party and _index < _party.get_child_count():
		_header_icon.texture = (_party.get_child(_index) as Button).icon
		if page == "partner":
			_heading.text = "%s ↔ %s" % [_progress["party"][_source_index]["name"], owner["name"]]
		else:
			_heading.text = (
				"%s (%d/%d)" % [owner["name"], owner["inventory"].size(), Constants.BAG_CAPACITY]
			)
	for btn_idx: int in range(_party.get_child_count()):
		var p_btn := _party.get_child(btn_idx) as Button
		p_btn.disabled = (
			page not in ["overview", "partner"] or (page == "partner" and btn_idx == _source_index)
		)
	_operations.visible = page == "operations"
	for op_btn: Button in _operation_rows.get_children():
		op_btn.disabled = stage in ["confirm", "notice"]
	_tabs.visible = page in ["warehouse", "shop"]
	_gold.visible = page == "shop"
	_price.visible = page == "shop"
	_gold.text = "持有 %dG" % int(_progress.get("gold", 0))
	if stage == "tabs":
		_price.text = ""
	_scroll.visible = page not in ["operations", "exchange"]
	_exchange.visible = page == "exchange"
	if page == "exchange" and stage != "notice":
		var partner: Dictionary = {}
		for member: Dictionary in _progress["party"]:
			if int(member["id"]) == _partner_id:
				partner = member
				break
		_exchange.present(_progress["party"][_source_index], partner)
	_footer.hide()
	_notice_surface.visible = stage == "notice"
	_softkeys.visible = page != "exchange" and stage != "confirm"
	_softkeys.configure_primary("确认", stage != "notice", stage != "notice")
	_softkeys.configure_back("返回", true, true)
	if page == "warehouse":
		(_tabs.get_child(0) as Button).text = (
			"仓库 (%d/%d)" % [_progress["warehouse"].size(), Constants.WAREHOUSE_CAPACITY]
		)
		(_tabs.get_child(1) as Button).text = (
			"%s (%d/%d)" % [owner["name"], owner["inventory"].size(), Constants.BAG_CAPACITY]
		)
	elif page == "shop":
		(_tabs.get_child(0) as Button).text = "隐藏商店" if _shop_special else "购买商品"
		(_tabs.get_child(1) as Button).text = "卖出持有"
	_rebuild_item_rows(owner)
	_layout()
	if stage in ["confirm", "notice"]:
		return
	if page == "operations":
		NavigableView.focus_index(_operation_rows.get_children(), _operation_index)
	elif page in ["warehouse", "shop"] and stage == "tabs":
		NavigableView.focus_index(_tabs.get_children(), _tab)
	elif page in ["overview", "partner"] and _index < _party.get_child_count():
		var active_member := _party.get_child(_index) as Button
		if active_member.is_inside_tree() and not active_member.disabled:
			active_member.grab_focus()
		_party_scroll.call_deferred("ensure_control_visible", active_member)
	elif page in ["warehouse", "shop"] and not _items.is_empty():
		NavigableView.focus_index(_rows.get_children(), _item_index)


func _rebuild_item_rows(owner: Dictionary) -> void:
	_items = _tab_items(_tab)
	for child: Node in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	var owner_bag: bool = (
		page in ["overview", "operations", "partner"]
		or (page in ["warehouse", "shop"] and _tab == 1)
	)
	var equipped_id: String = str(owner.get("equippedInstanceId", "")) if owner_bag else ""
	for idx: int in range(_items.size()):
		var held: Dictionary = _items[idx]
		var tid: int = int(held["templateId"])
		var meta: Dictionary = _assets.item_meta(tid)
		var item_name := str(meta.get("name", {}).get("text", meta.get("name", "")))
		var equip_ok: bool = tid >= 60 or _can_member_equip(owner, held)
		var title_str: String = item_name if equip_ok else "%s (不可装)" % item_name
		var dur: int = int(held.get("durability", 0))
		var dur_str: String = "-" if dur <= 0 else str(dur)
		var right_str: String = dur_str
		var right_col: Color = PixelTokens.TEXT_GOLD if equip_ok else PixelTokens.TEXT_MUTED
		if page == "shop":
			var price_val: int = int(held["price"]) if _tab == 0 else _sale_price_for(held)
			right_str = "%s · %dG" % [dur_str, price_val]
			if _tab == 0 and int(_progress.get("gold", 0)) < price_val:
				right_col = PixelTokens.TEXT_DANGER
		var row := PixelRowButton.new()
		row.name = "Item_%d" % idx
		row.bind_assets(_assets)
		row.set_px_scale(_px_scale)
		row.reserve_icon_slot = true
		row.configure(
			title_str, right_str, _assets.item_icon(tid), stage not in ["confirm", "notice"]
		)
		row.set_value(right_str, right_col)
		row.set_equipped(
			owner_bag and not equipped_id.is_empty() and str(held.get("id", "")) == equipped_id
		)
		row.focus_entered.connect(_select_item.bind(idx))
		row.pressed.connect(_shop_select.bind(idx) if page == "shop" else _ask.bind(idx))
		_rows.add_child(row)
	_item_index = mini(_item_index, maxi(0, _items.size() - 1))
	if not _items.is_empty() and page not in ["operations", "exchange"]:
		_select_item(_item_index)


func _safe_bounds() -> Rect2:
	var full := Rect2(Vector2.ZERO, size)
	if not _safe_area.has_area() or not full.has_area():
		return full if full.has_area() else _safe_area
	var clipped: Rect2 = Rect2(_safe_area.position - position, _safe_area.size).intersection(full)
	return clipped if clipped.has_area() else full


func _portrait_canvas() -> Rect2:
	var safe: Rect2 = _safe_bounds()
	var width: float = minf(safe.size.x, safe.size.y * 0.75)
	return Rect2(
		Vector2(safe.position.x + (safe.size.x - width) * 0.5, safe.position.y),
		Vector2(width, safe.size.y)
	)


func _layout() -> void:
	if _heading == null:
		return
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	var factor: float = maxf(0.5, area.size.x / PixelTokens.NATIVE_WIDTH)
	_operations_surface.set_px_scale(u)
	_softkeys.set_px_scale(u)
	_notice_surface.set_px_scale(u)
	_confirm_modal.set_safe_area(_safe_bounds())
	var head_h: float = maxf(32.0, 32.0 * factor)
	_header_rect = Rect2(area.position, Vector2(area.size.x, head_h))
	var icon_sz: float = maxf(20.0, head_h - float(8 * u))
	_header_icon.position = area.position + Vector2(float(6 * u), (head_h - icon_sz) * 0.5)
	_header_icon.size = Vector2(icon_sz, icon_sz)
	_heading.position = Vector2(_header_icon.position.x + icon_sz + float(4 * u), area.position.y)
	_heading.size = Vector2(maxf(24.0, area.end.x - _heading.position.x - float(6 * u)), head_h)
	_heading.add_theme_font_size_override("font_size", PixelTokens.font_size("heading", u))
	var party_h: float = maxf(PixelTokens.MIN_TOUCH_PX + float(4 * u), float(20 * u))
	_party_scroll.position = area.position + Vector2(float(4 * u), head_h + float(2 * u))
	_party_scroll.size = Vector2(maxf(48.0, area.size.x - float(8 * u)), party_h)
	var party_sz := Vector2(
		maxf(PixelTokens.MIN_TOUCH_PX, float(18 * u)), maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u))
	)
	var hi_box := _flat_box(PixelTokens.ROW_SELECTED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
	var lock_box := _flat_box(PixelTokens.ROW_LOCKED, PixelTokens.BORDER_GOLD, maxi(2, u - 1))
	var norm_box := _flat_box(PixelTokens.BG_ELEVATED, PixelTokens.BORDER_METAL, maxi(1, u / 2))
	for idx: int in range(_party.get_child_count()):
		var btn := _party.get_child(idx) as Button
		btn.custom_minimum_size = party_sz
		btn.add_theme_constant_override("icon_max_width", 12 * u)
		var p_box: StyleBoxFlat = (
			lock_box
			if (page == "partner" and idx == _source_index)
			else (hi_box if idx == _index else norm_box)
		)
		for st: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			btn.add_theme_stylebox_override(st, p_box)
	var tab_h: float = minf(maxf(PixelTokens.MIN_TOUCH_PX, float(18 * u)), area.size.y * 0.14)
	_tabs.position = area.position
	_tabs.size = Vector2(area.size.x, tab_h)
	var body_sz: int = PixelTokens.font_size("body", u)
	for t_idx: int in range(_tabs.get_child_count()):
		var tab_btn := _tabs.get_child(t_idx) as Button
		tab_btn.custom_minimum_size = Vector2(maxf(48.0, (area.size.x - 2.0) * 0.5), tab_h)
		tab_btn.add_theme_font_size_override("font_size", body_sz)
		for st: String in ["normal", "hover", "pressed", "focus", "disabled"]:
			tab_btn.add_theme_stylebox_override(st, hi_box if t_idx == _tab else norm_box)
		tab_btn.add_theme_color_override(
			"font_color", PixelTokens.TEXT_FOCUS if t_idx == _tab else PixelTokens.TEXT_SECONDARY
		)
	var shop_h: float = maxf(24.0, float(18 * u))
	_shop_rect = Rect2(area.position + Vector2(0.0, tab_h + float(u)), Vector2(area.size.x, shop_h))
	_gold.position = _shop_rect.position + Vector2(float(6 * u), 0.0)
	_gold.size = Vector2(area.size.x * 0.5 - float(8 * u), shop_h)
	_gold.add_theme_font_size_override("font_size", body_sz)
	_price.position = _shop_rect.position + Vector2(area.size.x * 0.5, 0.0)
	_price.size = Vector2(area.size.x * 0.5 - float(6 * u), shop_h)
	_price.add_theme_font_size_override("font_size", body_sz)
	var bar_h: float = minf(
		maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u)), area.size.y * 0.16
	)
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	var footer_h: float = maxf(44.0, 45.0 * factor)
	_footer.position = Vector2(area.position.x, _softkeys.position.y - footer_h)
	_footer.size = Vector2(area.size.x, footer_h)
	var list_top: float = _party_scroll.position.y + party_h + float(2 * u)
	if page == "shop":
		list_top = _shop_rect.end.y + float(2 * u)
	elif page == "warehouse":
		list_top = area.position.y + tab_h + float(2 * u)
	var pad_x := float(4 * u)
	_scroll.position = Vector2(area.position.x + pad_x, list_top)
	_scroll.size = Vector2(
		maxf(32.0, area.size.x - pad_x * 2.0),
		maxf(0.0, _footer.position.y - float(2 * u) - list_top)
	)
	for row: Node in _rows.get_children():
		if row.has_method("set_px_scale"):
			row.set_px_scale(u)
	var op_pad := float(7 * u)
	_operations.add_theme_stylebox_override("panel", PixelTheme.empty_box(op_pad, op_pad))
	for op_row: Node in _operation_rows.get_children():
		if op_row.has_method("set_px_scale"):
			op_row.set_px_scale(u)
	_operations.size = Vector2(
		maxf(96.0, minf(float(124 * u), area.size.x - float(16 * u))),
		_operations.get_combined_minimum_size().y
	)
	_operations.position = area.get_center() - _operations.size * 0.5
	_notice_surface.size = Vector2(
		maxf(96.0, area.size.x - float(16 * u)), maxf(float(44 * u), 56.0)
	)
	_notice_surface.position = area.get_center() - _notice_surface.size * 0.5
	_notice_label.position = Vector2(float(6 * u), float(4 * u))
	_notice_label.size = _notice_surface.size - Vector2(float(12 * u), float(8 * u))
	_notice_label.add_theme_font_size_override("font_size", body_sz)
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BORDER_OUTER)
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	PixelSurface.draw_surface(
		self, area, "card" if page == "warehouse" else "window", _px_scale, _assets
	)
	if _heading != null and _heading.visible and _header_rect.has_area():
		PixelSurface.draw_surface(self, _header_rect, "header", _px_scale, _assets)
	if page == "shop" and _shop_rect.has_area():
		PixelSurface.draw_surface(self, _shop_rect, "inset", _px_scale, _assets)


static func _add_label(parent: Node, align: HorizontalAlignment, col: Color) -> Label:
	var label := Label.new()
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", col)
	label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	parent.add_child(label)
	return label


static func _flat_box(bg: Color, border: Color, border_w: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_w)
	box.set_corner_radius_all(0)
	box.anti_aliasing = false
	return box
