# 世界大地图队伍物品整备界面（角色背包浏览、据点商店买卖、队伍仓库存取与双人交换）。
# 职责：消费 WorldController 注入的 view_meta（商品库存、出售折价、装备兼容性），零 gameplay/ 与
# 跨功能依赖；支持 8 人正式队伍横向无截断滚动与选中居中，集成 PixelRowButton、PixelSoftkeyBar 与确认弹窗。
extends Control

signal closed
signal command_requested(operation: String, details: Dictionary)

const Constants = preload("res://core/domain_constants.gd")
const InventoryTransactions = preload("res://features/world/inventory_transactions.gd")
const ExchangeScreen = preload("res://ui/exchange_screen.gd")
const ItemDetails = preload("res://ui/item_details.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelConfirmModal = preload("res://ui/primitives/pixel_confirm_modal.gd")
const PixelRowButton = preload("res://ui/primitives/pixel_row_button.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

var page: String = "overview"
var stage: String = "tabs"

var _content: Dictionary = {}
var _assets: UiAssets
var _progress: Dictionary = {}
var _view_meta: Dictionary = {}
var _safe_area: Rect2 = Rect2()
var _safe_box: SafeViewportBox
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
var _operations_surface: PixelSurface
var _operation_rows: VBoxContainer
var _footer: ItemDetails
var _exchange: ExchangeScreen
var _softkeys: PixelSoftkeyBar
var _confirm_modal: PixelConfirmModal
var _notice_surface: PixelSurface
var _notice_label: Label


# 初始化世界整备控件树，或换关时原地重绑共享贴图、物品详情表与双人交换视图。
func setup(content: Dictionary, shared_assets: UiAssets = null) -> void:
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
	_safe_box = SafeViewportBox.new()
	_safe_box.landscape_adaptive = false
	_safe_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_safe_box)
	_build_ui(content)
	resized.connect(_layout)
	_operations.minimum_size_changed.connect(_layout)
	hide()


# 更新系统移动安全区并同步内部安全区容器、确认框与整体排布。
func set_safe_area(area: Rect2) -> void:
	if _safe_area != area:
		_safe_area = area
		_sync_safe_box()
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
		btn.icon = InventoryTransactions.resolve_member_icon(_content, _assets, uid)
		btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
		btn.expand_icon = true
		btn.focus_mode = Control.FOCUS_NONE
		btn.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		btn.pressed.connect(_party_pressed.bind(idx))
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
	_party.add_theme_constant_override("separation", 12)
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
	var op_margin := MarginContainer.new()
	op_margin.name = "OpMargin"
	_operations.add_child(op_margin)
	_operation_rows = VBoxContainer.new()
	_operation_rows.add_theme_constant_override("separation", 6)
	op_margin.add_child(_operation_rows)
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


func _party_pressed(index: int) -> void:
	if stage in ["confirm", "notice"] or not _pending.is_empty():
		return
	if page == "partner" and index != _source_index:
		_index = index
		_partner_id = int(_progress["party"][_index]["id"])
		page = "exchange"
		stage = "tabs"
		_render()
	if page == "overview":
		if index != _index:
			_index = index
			_item_index = 0
		else:
			_operation_index = 0
			page = "operations"
		_render()
	elif page in ["warehouse", "shop"] and index != _index:
		_index = index
		_item_index = 0
		_click_selected = -1
		if stage == "items" and _tab_items(_tab).is_empty():
			stage = "tabs"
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
	return InventoryTransactions.tab_items(
		page, index, _progress, _index, _view_meta, _shop_special
	)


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
	var cmp: Dictionary = InventoryTransactions.preview_comparison(
		_view_meta, int(_progress["party"][_index]["id"]), _items[index]
	)
	_footer.present(_items[index], cmp["derived"], false, cmp["baseline"])
	if page == "shop" and stage == "items":
		var val: int = (
			int(_items[index]["price"])
			if _tab == 0
			else InventoryTransactions.sale_price_for(_view_meta, _items[index])
		)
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
	var req: Dictionary = InventoryTransactions.build_transaction_request(
		page, _tab, _items[index], _progress, _index, _view_meta, _shop_special, _assets
	)
	_pending_details = req["details"]
	if not req["ok"]:
		_show_notice(str(req["error"]))
		return
	if page == "warehouse":
		stage = "confirm"
		_commit_pending_transaction()
		return
	stage = "confirm"
	_render()
	_confirm_modal.present(str(req["prompt"]), "整备确认", "确认", "取消", false)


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
	_notice_label.text = InventoryTransactions.notice_text(code)
	_notice_remaining = 31.0 * _tick_seconds
	_notice_surface.show()
	_render()


func _render() -> void:
	if _progress.is_empty() or _progress.get("party", []).is_empty():
		return
	var owner: Dictionary = _progress["party"][_index]
	var show_header: bool = page in ["overview", "operations", "partner"]
	_heading.visible = show_header
	_header_icon.visible = show_header
	_party_scroll.visible = show_header or page in ["warehouse", "shop"]
	var source_member: Dictionary = (
		_progress["party"][_source_index] if _source_index >= 0 else owner
	)
	var header_tabs: Dictionary = InventoryTransactions.header_and_tabs(
		page, owner, source_member, _progress, _shop_special
	)
	if show_header and _index < _party.get_child_count():
		_header_icon.texture = (_party.get_child(_index) as Button).icon
		_heading.text = str(header_tabs["heading"])
	for btn_idx: int in range(_party.get_child_count()):
		var p_btn := _party.get_child(btn_idx) as Button
		p_btn.disabled = (
			page == "operations" or page == "exchange" or (page == "partner" and btn_idx == _source_index)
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
		_exchange.present(
			_progress["party"][_source_index],
			InventoryTransactions.find_partner(_progress, _partner_id)
		)
	_footer.hide()
	_notice_surface.visible = stage == "notice"
	_softkeys.visible = page != "exchange" and stage != "confirm"
	_softkeys.configure_primary("确认", stage != "notice", stage != "notice")
	_softkeys.configure_back("返回", true, true)
	var tab_labels: Array = header_tabs["tabs"]
	if not str(tab_labels[0]).is_empty():
		(_tabs.get_child(0) as Button).text = str(tab_labels[0])
		(_tabs.get_child(1) as Button).text = str(tab_labels[1])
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
	for idx: int in range(_items.size()):
		var vm: Dictionary = InventoryTransactions.item_row_model(
			page, _tab, owner, owner_bag, _items[idx], _progress, _view_meta, _assets
		)
		var row := PixelRowButton.new()
		row.name = "Item_%d" % idx
		row.bind_assets(_assets)
		row.set_px_scale(_px_scale)
		row.reserve_icon_slot = true
		row.configure(
			str(vm["title"]),
			str(vm["rightText"]),
			_assets.item_icon(int(vm["templateId"])),
			stage not in ["confirm", "notice"]
		)
		row.set_value(str(vm["rightText"]), vm["rightColor"])
		row.set_equipped(bool(vm["equipped"]))
		row.focus_entered.connect(_select_item.bind(idx))
		row.pressed.connect(_shop_select.bind(idx) if page == "shop" else _ask.bind(idx))
		_rows.add_child(row)
	_item_index = mini(_item_index, maxi(0, _items.size() - 1))
	if not _items.is_empty() and page not in ["operations", "exchange"]:
		_select_item(_item_index)


func _sync_safe_box() -> SafeViewportBox:
	var local_safe: Rect2 = (
		Rect2(_safe_area.position - position, _safe_area.size)
		if _safe_area.has_area()
		else Rect2(Vector2.ZERO, size)
	)
	_safe_box.set_safe_area(local_safe)
	return _safe_box


func _safe_bounds() -> Rect2:
	return (
		_sync_safe_box().effective_safe_area() if _safe_box != null else Rect2(Vector2.ZERO, size)
	)


func _portrait_canvas() -> Rect2:
	return _sync_safe_box().content_area() if _safe_box != null else Rect2(Vector2.ZERO, size)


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
	var party_h: float = maxf(80.0, float(30 * u))
	var in_trade_tab: bool = page in ["warehouse", "shop"]
	var party_y: float = float(2 * u) if in_trade_tab else head_h + float(2 * u)
	_party_scroll.position = area.position + Vector2(float(4 * u), party_y)
	_party_scroll.size = Vector2(maxf(48.0, area.size.x - float(8 * u)), party_h)
	var tab_h: float = minf(maxf(PixelTokens.MIN_TOUCH_PX, float(18 * u)), area.size.y * 0.14)
	_tabs.position = Vector2(area.position.x, _party_scroll.position.y + party_h + float(2 * u))
	_tabs.size = Vector2(area.size.x, tab_h)
	var body_sz: int = PixelTokens.font_size("body", u)
	InventoryTransactions.style_party_and_tabs(
		_party, _tabs, page, _index, _source_index, _tab, area.size.x, tab_h, u, body_sz
	)
	var shop_h: float = maxf(24.0, float(18 * u))
	var shop_pos := Vector2(area.position.x, _tabs.position.y + tab_h + float(u))
	_shop_rect = Rect2(shop_pos, Vector2(area.size.x, shop_h))
	_gold.position = _shop_rect.position + Vector2(float(6 * u), 0.0)
	_gold.size = Vector2(area.size.x * 0.5 - float(8 * u), shop_h)
	_gold.add_theme_font_size_override("font_size", body_sz)
	_price.position = _shop_rect.position + Vector2(area.size.x * 0.5, 0.0)
	_price.size = Vector2(area.size.x * 0.5 - float(6 * u), shop_h)
	_price.add_theme_font_size_override("font_size", body_sz)
	var min_bar: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u))
	_softkeys.size = Vector2(area.size.x, minf(min_bar, area.size.y * 0.16))
	_softkeys.position = Vector2(area.position.x, area.end.y - _softkeys.size.y)
	_footer.size = Vector2(area.size.x, maxf(44.0, 45.0 * factor))
	_footer.position = Vector2(area.position.x, _softkeys.position.y - _footer.size.y)
	var list_top: float = _party_scroll.position.y + party_h + float(2 * u)
	list_top = _shop_rect.end.y + float(2 * u) if page == "shop" else list_top
	list_top = _tabs.position.y + tab_h + float(2 * u) if page == "warehouse" else list_top
	var pad_x := float(4 * u)
	var list_h: float = maxf(0.0, _footer.position.y - float(2 * u) - list_top)
	_scroll.position = Vector2(area.position.x + pad_x, list_top)
	_scroll.size = Vector2(maxf(32.0, area.size.x - pad_x * 2.0), list_h)
	for r: Node in _rows.get_children() + _operation_rows.get_children():
		if r.has_method("set_px_scale"):
			r.set_px_scale(u)
	var op_pad: int = maxi(12, 6 * u)
	_operations.add_theme_stylebox_override("panel", PixelTheme.empty_box(0.0, 0.0))
	for side: String in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		_operations.get_node("OpMargin").add_theme_constant_override(side, op_pad)
	var op_w: float = maxf(96.0, minf(float(124 * u), area.size.x - float(16 * u)))
	_operations.size = Vector2(op_w, _operations.get_combined_minimum_size().y)
	_operations.position = area.get_center() - _operations.size * 0.5
	_notice_surface.size = Vector2(maxf(96.0, area.size.x - float(16 * u)), maxf(float(44 * u), 56.0))
	_notice_surface.position = area.get_center() - _notice_surface.size * 0.5
	_notice_label.position = Vector2(float(6 * u), float(4 * u))
	_notice_label.size = _notice_surface.size - Vector2(float(12 * u), float(8 * u))
	_notice_label.add_theme_font_size_override("font_size", body_sz)
	queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)
	var area: Rect2 = _portrait_canvas()
	if not area.has_area():
		return
	draw_rect(area, PixelTokens.BG_SURFACE if page == "warehouse" else PixelTokens.BG_DEEP)
	if _heading != null and _heading.visible and _header_rect.has_area():
		var hr: Rect2 = _header_rect
		draw_rect(hr, PixelTokens.BG_HEADER)
		draw_rect(Rect2(hr.position.x, hr.end.y - 1.0, hr.size.x, 1.0), PixelTokens.BORDER_METAL)
	if page == "shop" and _shop_rect.has_area():
		var sr: Rect2 = _shop_rect
		var scol := Color(PixelTokens.BORDER_METAL, 0.5)
		draw_rect(sr, PixelTokens.BG_HEADER)
		draw_rect(Rect2(sr.position.x, sr.end.y - 1.0, sr.size.x, 1.0), scol)


static func _add_label(parent: Node, align: HorizontalAlignment, col: Color) -> Label:
	var label := Label.new()
	label.horizontal_alignment = align
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", col)
	label.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	parent.add_child(label)
	return label
