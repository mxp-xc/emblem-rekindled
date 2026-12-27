# 战场角色三页资料界面（攻击数据 / 战斗力数据 / 装备物品 + 底部物品说明栏）。
# 全面接入共享 res://ui/item_details.gd、PixelSurface、PixelTabStrip（3 页圆点指示 + >=48dp 左右翻页）、
# PixelRowButton（金色 E 已装备徽标 + 敌方掉落物 TEXT_POSITIVE 绿色高亮）、PixelHpBar、PixelSoftkeyBar 与 UiAssets。
extends Control

signal closed

const DomainEnums = preload("res://core/domain_enums.gd")
const ItemDetails = preload("res://ui/item_details.gd")
const NavigableView = preload("res://ui/navigable_view.gd")
const PixelHpBar = preload("res://ui/primitives/pixel_hp_bar.gd")
const PixelSoftkeyBar = preload("res://ui/primitives/pixel_softkey_bar.gd")
const PixelSurface = preload("res://ui/primitives/pixel_surface.gd")
const PixelTabStrip = preload("res://ui/primitives/pixel_tab_strip.gd")
const PixelTheme = preload("res://ui/pixel_theme.gd")
const PixelTokens = preload("res://ui/pixel_tokens.gd")
const SafeViewportBox = preload("res://ui/layout/safe_viewport_box.gd")
const UiAssets = preload("res://ui/ui_assets.gd")

const SWIPE_THRESHOLD_PX: float = 60.0

var page: int = 0
var detail_visible: bool = false
var body: VBoxContainer = null
var detail: Control = null

var _assets: RefCounted = null
var _safe_box: Control = null
var _header_surface: Control = null
var _header_overlay: Control = null
var _tab_strip: Control = null
var _body_frame: PanelContainer = null
var _body_surface: Control = null
var _softkeys: Control = null
var _hp_bar: Control = null
var _portrait: TextureRect = null
var _identity: Label = null
var _health: Label = null
var _level: Label = null
var _experience: Label = null
var _actor: Dictionary = {}
var _combat: Dictionary = {}
var _interface: Dictionary = {}
var _items: Dictionary = {}
var _attribute_icons: Dictionary = {}
var _pointer: int = -2
var _origin: Vector2 = Vector2.ZERO
var _swiped: bool = false
var _return_focus: Control = null
var _px_scale: int = 3


# 初始化或原地重绑角色三页详情界面与共享 UiAssets 缓存（换关不重建节点骨架）。
func setup(data: Dictionary, shared_assets: RefCounted = null) -> void:
	_interface = data["interface"]
	_items.clear()
	for definition: Dictionary in data["rules"]["itemTemplates"]:
		_items[int(definition["id"])] = definition
	_attribute_icons.clear()
	for attr: Variant in _interface.get("attributes", []):
		if attr is Dictionary and attr.has("id") and attr.has("icon"):
			_attribute_icons[str(attr["id"])] = str(attr["icon"])
	_assets = shared_assets if shared_assets != null else UiAssets.new()
	if shared_assets == null:
		_assets.bind_content(data)
	if _body_frame != null:
		_header_surface.bind_assets(_assets)
		_body_surface.bind_assets(_assets)
		_tab_strip.bind_assets(_assets)
		_softkeys.bind_assets(_assets)
		_sync_page_titles()
		var idx: int = detail.get_index()
		remove_child(detail)
		detail.queue_free()
		detail = ItemDetails.new()
		detail.name = "ItemDetails"
		add_child(detail)
		move_child(detail, idx)
		detail.setup(data)
		detail.visible = detail_visible
		_layout()
		return
	name = "UnitInformation"
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_safe_box = SafeViewportBox.new()
	_safe_box.landscape_adaptive = false
	_safe_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_safe_box)
	_header_surface = _create_surface("HeaderSurface", "header", self)
	_portrait = TextureRect.new()
	_portrait.name = "Portrait"
	_portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_portrait.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_portrait)
	_header_overlay = Control.new()
	_header_overlay.name = "HeaderOverlay"
	_header_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_header_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_header_overlay.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_header_overlay.draw.connect(_draw_header_overlay)
	add_child(_header_overlay)
	_identity = _make_label("", PixelTokens.TEXT_FOCUS)
	_health = _make_label("", PixelTokens.TEXT_PRIMARY)
	_level = _make_label("", PixelTokens.TEXT_GOLD)
	_experience = _make_label("", PixelTokens.TEXT_SECONDARY)
	for lbl: Label in [_identity, _health, _level, _experience]:
		add_child(lbl)
	_hp_bar = PixelHpBar.new()
	add_child(_hp_bar)
	_tab_strip = PixelTabStrip.new()
	_tab_strip.bind_assets(_assets)
	_sync_page_titles()
	_tab_strip.page_changed.connect(show_page)
	add_child(_tab_strip)
	_body_frame = PanelContainer.new()
	add_child(_body_frame)
	_body_surface = _create_surface("BodySurface", "inset", _body_frame)
	body = VBoxContainer.new()
	body.name = "Body"
	body.add_theme_constant_override("separation", PixelTokens.SPACE_XS)
	_body_frame.add_child(body)
	detail = ItemDetails.new()
	detail.name = "ItemDetails"
	add_child(detail)
	detail.setup(data)
	detail.hide()
	_softkeys = PixelSoftkeyBar.new()
	_softkeys.bind_assets(_assets)
	_softkeys.primary_button.focus_mode = Control.FOCUS_NONE
	_softkeys.back_button.focus_mode = Control.FOCUS_NONE
	_softkeys.configure_primary("说明", false, false)
	_softkeys.configure_back("返回", true, true)
	_softkeys.primary_pressed.connect(func() -> void: detail.cycle())
	_softkeys.back_pressed.connect(go_back)
	add_child(_softkeys)
	resized.connect(_on_resized)
	hide()


func _on_resized() -> void:
	_pointer = -2
	_swiped = false
	_layout()


# 更新系统安全区边界并重新排布角色头卡、分页条、属性/装备区与底部软键栏。
func set_safe_area(area: Rect2) -> void:
	if _safe_box != null:
		_safe_box.set_safe_area(area)
	_layout()


# 展示指定角色的基础头卡信息（肖像、职业、平滑血条、等级经验、武器熟练图标）并默认切至第 2 页战斗力数据。
func present(actor: Dictionary, combat: Dictionary, portrait: Texture2D) -> void:
	var vp: Viewport = get_viewport()
	_return_focus = vp.gui_get_focus_owner() if vp != null else null
	_actor = actor
	_combat = combat
	_portrait.texture = portrait
	_identity.text = "%s %s" % [str(actor["name"]), str(actor["className"])]
	_health.text = "体力%d/%d" % [int(actor["hp"]), int(actor["maxHp"])]
	_hp_bar.set_hp(int(actor["hp"]), int(actor["maxHp"]), false)
	_level.text = "Lv.%d" % int(actor["level"])
	_experience.text = str(int(actor["experience"]))
	var is_enemy: bool = int(actor.get("faction", 0)) == DomainEnums.Faction.ENEMY
	_header_surface.set_variant("danger" if is_enemy else "header")
	_pointer = -2
	_swiped = false
	show_page(1)
	show()
	_layout()
	_focus_page_if_needed()


# 切换到指定资料页（0=攻击数据，1=战斗力数据，2=装备物品），并自动收起底部物品说明条。
func show_page(index: int) -> void:
	page = posmod(index, 3)
	detail_visible = false
	detail.hide()
	_softkeys.configure_primary("说明", false, false)
	_tab_strip.set_current_page(page, false)
	for child: Node in body.get_children():
		body.remove_child(child)
		child.queue_free()
	if page < 2:
		var attributes: Array = _interface["unitInformation"]["pages"][page]["attributes"]
		for stat_idx: int in range(attributes.size()):
			var stat: String = str(attributes[stat_idx])
			var key: String = {"resistance": "magic", "movement": "move"}.get(stat, stat)
			var val: Variant = (
				_combat["avoid" if stat == "evasion" else stat]
				if page == 0
				else _combat["basic"][key]
			)
			body.add_child(_build_stat_row(stat, str(val), stat_idx % 2 == 1))
	else:
		var equipped_id: String = str(_actor.get("equippedInstanceId", ""))
		var is_enemy: bool = int(_actor.get("faction", 0)) == DomainEnums.Faction.ENEMY
		var drop_tid: int = int(_actor.get("dropTemplateId", 0))
		for held: Dictionary in _actor.get("inventory", []):
			var tid: int = int(held["templateId"])
			var row_btn := _EquipmentRow.new()
			row_btn.name = "Item_" + str(tid)
			row_btn.set_meta("instance_id", held["id"])
			row_btn.bind_assets(_assets)
			row_btn.set_px_scale(_px_scale)
			row_btn.reserve_icon_slot = true
			var item_name: String = (
				str(_items[tid]["name"])
				if _items.has(tid)
				else _extract_item_name(_assets.item_meta(tid))
			)
			var dur: int = int(held.get("durability", 0))
			var dur_str: String = "-" if dur <= 0 else str(dur)
			row_btn.configure(item_name, dur_str, _assets.item_icon(tid), true)
			row_btn.set_equipped(not equipped_id.is_empty() and str(held["id"]) == equipped_id)
			row_btn.set_drop_highlight(is_enemy and drop_tid > 0 and tid == drop_tid)
			row_btn.pressed.connect(show_item.bind(held))
			body.add_child(row_btn)
		if _actor.get("inventory", []).is_empty():
			var empty_lbl: Label = _make_label("背包为空", PixelTokens.TEXT_MUTED)
			empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			empty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
			body.add_child(empty_lbl)
	_layout()
	_focus_page_if_needed()


# 在第 3 页装备列表中展开指定持有物品的底部说明栏，并以琥珀锁定框高亮当前检视行。
func show_item(held: Dictionary) -> void:
	if page != 2:
		show_page(2)
	for child: Node in body.get_children():
		if child is Button and child.has_method("set_locked"):
			child.call("set_locked", str(child.get_meta("instance_id", "")) == str(held["id"]))
	detail_visible = true
	detail.show()
	detail.present(held, {}, true)
	_softkeys.configure_primary("翻页", true, true)
	_layout()


# 先收起底部物品说明栏；若未展开说明栏则关闭角色资料界面并恢复进入前焦点。
func go_back() -> void:
	if detail_visible:
		detail_visible = false
		detail.hide()
		_softkeys.configure_primary("说明", false, false)
		for child: Node in body.get_children():
			if child is Button and child.has_method("set_locked"):
				child.call("set_locked", false)
		_layout()
	else:
		hide()
		_pointer = -2
		_swiped = false
		if is_instance_valid(_return_focus) and _return_focus.is_visible_in_tree():
			_return_focus.grab_focus()
		_return_focus = null
		closed.emit()


# 处理左右方向键切换页签/说明分页，以及装备页上下聚焦与回车查看物品说明。
func handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if event.keycode in [KEY_LEFT, KEY_RIGHT]:
		if detail_visible:
			detail.cycle()
		else:
			show_page(page + (-1 if event.keycode == KEY_LEFT else 1))
		return true
	if page == 2:
		if event.keycode in [KEY_UP, KEY_DOWN]:
			NavigableView.step_buttons(body.get_children(), -1 if event.keycode == KEY_UP else 1)
			return true
		if event.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE]:
			if detail_visible:
				detail.cycle()
				return true
			return NavigableView.activate_focused(body.get_children())
	return false


# 处理滚轮在未展开物品详情时切换三页属性标签。
func handle_wheel(direction: int) -> void:
	if not detail_visible:
		show_page(page + direction)


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if (event is InputEventScreenTouch or event is InputEventMouseButton) and event.canceled:
		_pointer = -2
		_swiped = false
		return
	if event is InputEventScreenTouch:
		if event.pressed and _pointer == -2:
			_pointer = event.index
			_origin = event.position
			_swiped = false
		elif not event.pressed and event.index == _pointer:
			_end_pointer(event.position)
	elif event is InputEventScreenDrag and event.index == _pointer:
		_track_pointer(event.position)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_pointer = -1
			_origin = event.position
			_swiped = false
		elif _pointer == -1:
			_end_pointer(event.position)
	elif event is InputEventMouseMotion and _pointer == -1:
		_track_pointer(event.position)


func _track_pointer(point: Vector2) -> void:
	var delta: Vector2 = point - _origin
	if absf(delta.x) >= SWIPE_THRESHOLD_PX and absf(delta.x) > absf(delta.y) * 1.4:
		_swiped = true
	if _swiped:
		get_viewport().set_input_as_handled()


func _end_pointer(point: Vector2) -> void:
	_track_pointer(point)
	_pointer = -2
	if _swiped:
		show_page(page + (1 if point.x < _origin.x else -1))
		get_viewport().set_input_as_handled()


func _create_surface(node_name: String, surface_variant: String, host: Node) -> Control:
	var surf := PixelSurface.new()
	surf.name = node_name
	surf.set_variant(surface_variant)
	surf.set_show_corners(false)
	surf.set_show_shadow(false)
	surf.bind_assets(_assets)
	surf.mouse_filter = Control.MOUSE_FILTER_IGNORE
	host.add_child(surf)
	return surf


func _sync_page_titles() -> void:
	var titles := PackedStringArray()
	for entry: Dictionary in _interface.get("unitInformation", {}).get("pages", []):
		titles.append(str(entry.get("title", "")))
	if titles.is_empty():
		titles = PackedStringArray(["攻击数据", "战斗力数据", "装备物品"])
	_tab_strip.set_pages(titles, clampi(page, 0, titles.size() - 1))


func _build_stat_row(stat_key: String, val_str: String, alt_bg: bool) -> PanelContainer:
	var card := PanelContainer.new()
	card.set_meta("alt_bg", alt_bg)
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", PixelTokens.SPACE_SM)
	card.add_child(row)
	var icon_key: String = str(_attribute_icons.get(stat_key, ""))
	var icon_tex: Texture2D = _assets.texture(icon_key) if not icon_key.is_empty() else null
	if icon_tex != null:
		var icon_rect := TextureRect.new()
		icon_rect.texture = icon_tex
		icon_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(icon_rect)
	var label_dict: Dictionary = _interface.get("labels", {}).get(stat_key, {})
	var title_lbl: Label = _make_label(str(label_dict.get("text", stat_key)), PixelTokens.TEXT_GOLD)
	title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(title_lbl)
	var num_lbl: Label = _make_label(val_str, PixelTokens.TEXT_PRIMARY)
	num_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	num_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	num_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(num_lbl)
	return card


func _focus_page_if_needed() -> void:
	if not is_visible_in_tree():
		return
	var vp: Viewport = get_viewport()
	var focused: Control = vp.gui_get_focus_owner() if vp != null else null
	if page == 2:
		var active: Array[BaseButton] = NavigableView.navigable_buttons(body.get_children())
		if not active.is_empty() and (focused == null or not body.is_ancestor_of(focused)):
			active[0].grab_focus()
			return
	if focused == null or (focused != self and not is_ancestor_of(focused)):
		if _tab_strip.next_button.is_inside_tree():
			_tab_strip.next_button.grab_focus()


func _effective_area() -> Rect2:
	var safe: Rect2 = _safe_box.content_area() if _safe_box != null else Rect2()
	return safe if safe.has_area() else PixelTheme.portrait_area(size)


func _layout() -> void:
	if _body_frame == null or size.x <= 0.0 or size.y <= 0.0:
		return
	var area: Rect2 = _effective_area()
	_px_scale = PixelTokens.integer_scale(area)
	var u: int = maxi(1, _px_scale)
	var factor: float = maxf(1.0, area.size.x / PixelTokens.NATIVE_WIDTH)
	for ctrl: Control in [_header_surface, _body_surface, _tab_strip, _hp_bar, _softkeys]:
		ctrl.call("set_px_scale", u)
	var header_h: float = 54.0 * factor
	var tab_h: float = maxf(PixelTokens.MIN_TOUCH_PX, float(19 * u))
	var bar_h: float = maxf(PixelTokens.SOFTKEY_BAR_MIN_HEIGHT, float(18 * u))
	var detail_h: float = 45.0 * factor if detail_visible else 0.0
	_header_surface.position = area.position
	_header_surface.size = Vector2(area.size.x, header_h)
	var border_in: float = float(PixelSurface.BORDER_LAYERS * u)
	var portrait_sz: float = maxf(24.0, header_h - border_in * 2.0)
	_portrait.position = area.position + Vector2(border_in + float(3 * u), border_in)
	_portrait.size = Vector2(portrait_sz, portrait_sz)
	var info_x: float = _portrait.position.x + portrait_sz + 5.0 * factor
	var body_font: int = PixelTokens.font_size("body", u)
	var label_font: int = PixelTokens.font_size("label", u)
	var num_font: int = PixelTokens.font_size("number", u)
	_identity.add_theme_font_size_override("font_size", body_font)
	for lbl: Label in [_health, _level, _experience]:
		lbl.add_theme_font_size_override("font_size", label_font)
	_identity.position = Vector2(info_x, area.position.y + 5.0 * factor)
	_health.position = Vector2(info_x, area.position.y + 19.0 * factor)
	_hp_bar.position = Vector2(info_x, area.position.y + 30.0 * factor)
	var bar_w: float = minf(78.0 * factor, maxf(36.0, area.end.x - info_x - 56.0 * factor))
	_hp_bar.size = Vector2(bar_w, 4.5 * factor)
	_level.position = Vector2(info_x, area.position.y + 36.0 * factor)
	var exp_x: float = area.end.x - border_in - 28.0 * factor
	_experience.position = Vector2(exp_x, area.position.y + 19.0 * factor)
	_tab_strip.position = area.position + Vector2(0.0, header_h)
	_tab_strip.size = Vector2(area.size.x, tab_h)
	_softkeys.position = Vector2(area.position.x, area.end.y - bar_h)
	_softkeys.size = Vector2(area.size.x, bar_h)
	detail.position = Vector2(area.position.x, _softkeys.position.y - detail_h)
	detail.size = Vector2(area.size.x, detail_h)
	var body_top: float = _tab_strip.position.y + tab_h
	var body_bot: float = detail.position.y if detail_visible else _softkeys.position.y
	_body_frame.position = Vector2(area.position.x, body_top)
	_body_frame.size = Vector2(area.size.x, maxf(48.0, body_bot - body_top))
	var mx: int = (PixelSurface.BORDER_LAYERS + 2) * u
	var my: int = (PixelSurface.BORDER_LAYERS + 1) * u
	var body_box := StyleBoxFlat.new()
	body_box.bg_color = Color.TRANSPARENT
	body_box.content_margin_left = mx
	body_box.content_margin_right = mx
	body_box.content_margin_top = my
	body_box.content_margin_bottom = my
	_body_frame.add_theme_stylebox_override("panel", body_box)
	var count: int = maxi(1, body.get_child_count())
	var inner_w: float = maxf(64.0, _body_frame.size.x - float(mx * 2))
	var inner_h: float = maxf(32.0, _body_frame.size.y - float(my * 2 + maxi(0, count - 1) * 2))
	var max_row_h: float = floorf(inner_h / float(count))
	for child: Node in body.get_children():
		if page < 2 and child is PanelContainer:
			var alt: bool = bool(child.get_meta("alt_bg", false))
			var row_box := StyleBoxFlat.new()
			row_box.bg_color = PixelTokens.BG_ELEVATED if alt else PixelTokens.BG_SURFACE
			row_box.border_color = PixelTokens.BORDER_METAL
			row_box.border_width_bottom = 1
			row_box.content_margin_left = 4 * u
			row_box.content_margin_right = 4 * u
			row_box.content_margin_top = u
			row_box.content_margin_bottom = u
			(child as PanelContainer).add_theme_stylebox_override("panel", row_box)
			(child as Control).custom_minimum_size = Vector2(
				inner_w, clampf(max_row_h, 20.0, float(18 * u))
			)
			for sub: Node in child.find_children("*", "*", true, false):
				if sub is TextureRect:
					(sub as TextureRect).custom_minimum_size = Vector2(float(10 * u), float(10 * u))
				elif sub is Label:
					(sub as Label).add_theme_font_size_override("font_size", num_font)
		elif child is Control:
			if child.has_method("set_px_scale"):
				child.call("set_px_scale", u)
			var row_h: float = minf(
				maxf(PixelTokens.MIN_TOUCH_PX, float(16 * u)), maxf(24.0, max_row_h)
			)
			(child as Control).custom_minimum_size = Vector2(inner_w, row_h)
			if child is Label:
				(child as Label).add_theme_font_size_override("font_size", body_font)
	queue_redraw()
	_header_overlay.queue_redraw()


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), PixelTokens.BG_DEEP)


func _draw_header_overlay() -> void:
	if _assets == null or _header_surface == null or _header_overlay == null:
		return
	var area: Rect2 = _effective_area()
	var factor: float = maxf(1.0, area.size.x / PixelTokens.NATIVE_WIDTH)
	var u: int = maxi(1, _px_scale)
	var border_in: float = float(PixelSurface.BORDER_LAYERS * u)
	if _portrait != null and _portrait.size.x > 0.0:
		var stripe_col: Color = PixelTokens.faction_color(int(_actor.get("faction", 0)))
		var stripe_pos := Vector2(area.position.x + border_in, _portrait.position.y)
		_header_overlay.draw_rect(
			Rect2(stripe_pos, Vector2(float(2 * u), _portrait.size.y)), stripe_col
		)
		_header_overlay.draw_rect(
			_portrait.get_rect().grow(1.0), PixelTokens.BORDER_GOLD, false, 1.0
		)
	var exp_tex: Texture2D = _assets.texture("experience")
	if exp_tex != null and _experience != null:
		var exp_pos := Vector2(
			_experience.position.x - 16.0 * factor, area.position.y + 21.0 * factor
		)
		_header_overlay.draw_texture_rect(
			exp_tex, Rect2(exp_pos, Vector2(14.0, 9.0) * factor), false
		)
	if _level != null:
		var icon_x: float = _level.position.x + 34.0 * factor
		var equip_mask: int = int(_actor.get("equipMask", 0))
		for mask_key: String in _interface.get("equipMaskIcons", {}):
			var bit: int = int(mask_key)
			if (bit & equip_mask) != 0:
				var icon_tex: Texture2D = _assets.equip_mask_icon(bit)
				if icon_tex != null:
					var pos := Vector2(icon_x, area.position.y + 36.0 * factor)
					_header_overlay.draw_texture_rect(
						icon_tex, Rect2(pos, Vector2(11.0, 11.0) * factor), false
					)
					icon_x += 13.0 * factor


func _make_label(label_text: String, col: Color) -> Label:
	var lbl := Label.new()
	lbl.text = label_text
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lbl.add_theme_color_override("font_color", col)
	lbl.add_theme_color_override("font_shadow_color", PixelTokens.TEXT_SHADOW)
	return lbl


static func _extract_item_name(meta: Dictionary) -> String:
	var raw_name: Variant = meta.get("name", "")
	return str(raw_name.get("text", "")) if raw_name is Dictionary else str(raw_name)


# 扩展标准 PixelRowButton，支持敌方掉落物品名称的语义正绿（PixelTokens.TEXT_POSITIVE）高亮绘制。
class _EquipmentRow:
	extends "res://ui/primitives/pixel_row_button.gd"

	var drop_highlight: bool = false

	# 启用或关闭敌方掉落物品标题绿色高亮。
	func set_drop_highlight(enabled: bool) -> void:
		if drop_highlight != enabled:
			drop_highlight = enabled
			queue_redraw()

	func _draw() -> void:
		if not drop_highlight:
			super._draw()
			return
		var saved_title: String = title_text
		var saved_text: String = text
		title_text = ""
		text = ""
		super._draw()
		title_text = saved_title
		text = saved_text
		if saved_title.is_empty():
			return
		var u: int = maxi(1, px_scale)
		var focused: bool = has_focus() and not disabled
		var sink_y: float = PRESS_SINK_PX if (is_pressed() and not disabled) else 0.0
		var icon_pad: float = float(19 * u) if (row_icon != null or reserve_icon_slot) else 0.0
		var left_x: float = (float(16 * u) if focused else float(4 * u)) + icon_pad
		var right_edge: float = size.x - float(5 * u) - (float(12 * u) if equipped else 0.0)
		var num_sz: int = PixelTokens.font_size("number", u)
		if not value_text.is_empty():
			var digit_w: float = ceilf(FONT.get_string_size("8", 0, -1, num_sz).x) + 1.0
			right_edge -= float(value_text.length()) * digit_w + float(4 * u)
		var avail_w: float = maxf(0.0, right_edge - left_x)
		if avail_w <= 4.0:
			return
		var bsz: int = PixelTokens.font_size("body", u)
		var ty: float = (size.y + FONT.get_ascent(bsz) - FONT.get_descent(bsz)) * 0.5 + sink_y
		var hi: bool = focused or (is_hovered() and not disabled)
		var col: Color = (
			PixelTokens.TEXT_POSITIVE.lightened(0.2) if hi else PixelTokens.TEXT_POSITIVE
		)
		draw_string(
			FONT,
			Vector2(left_x + 1.0, ty + 1.0),
			saved_title,
			0,
			avail_w,
			bsz,
			PixelTokens.TEXT_SHADOW
		)
		draw_string(FONT, Vector2(left_x, ty), saved_title, 0, avail_w, bsz, col)
